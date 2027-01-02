import 'dart:typed_data';

import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/component_schema.dart';
import 'package:scene_3d/src/fscene/realize/property_read.dart';
import 'package:scene_3d/src/fscene/realize/resource_origin.dart';
import 'package:scene_3d/src/fscene/realize/views.dart';
import 'package:scene_3d/src/render_texture.dart';
import 'package:scene_3d/src/terrain/terrain_component.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:scene_3d/src/terrain/terrain_palette.dart';
import 'package:scene_3d/src/texture/texture2d.dart';
import 'package:scene_core/src/base/foundation.dart' show debugPrint;
import 'package:scene/scene.dart';

const _layerFields = [
  ComponentPropertyDef(
    'name',
    ComponentPropertyKind.string,
    defaultValue: StringValue(''),
    doc: 'A display name for the layer.',
  ),
  ComponentPropertyDef(
    'color',
    ComponentPropertyKind.color,
    defaultValue: ColorValue(1, 1, 1, 1),
    doc: 'Multiplied with the albedo texture.',
  ),
  ComponentPropertyDef(
    'albedoTexture',
    ComponentPropertyKind.resourceRef,
    resourceKind: 'texture',
    doc: 'The surface color.',
  ),
  ComponentPropertyDef(
    'normalTexture',
    ComponentPropertyKind.resourceRef,
    resourceKind: 'texture',
    doc: 'A tangent-space normal map.',
  ),
  ComponentPropertyDef(
    'occlusionRoughnessTexture',
    ComponentPropertyKind.resourceRef,
    resourceKind: 'texture',
    doc: 'Ambient occlusion in red and roughness in green.',
  ),
  ComponentPropertyDef(
    'heightInAlbedoAlpha',
    ComponentPropertyKind.boolean,
    defaultValue: BoolValue(false),
    doc:
        'Whether the albedo alpha is a height, so taller texels win where '
        'layers meet.',
  ),
  ComponentPropertyDef(
    'wallProjection',
    ComponentPropertyKind.boolean,
    defaultValue: BoolValue(false),
    doc: 'Whether steep ground takes the textures from the side.',
  ),
  ComponentPropertyDef(
    'tiling',
    ComponentPropertyKind.number,
    defaultValue: DoubleValue(0.25),
    doc: 'Texture repeats per unit.',
  ),
  ComponentPropertyDef(
    'roughness',
    ComponentPropertyKind.number,
    defaultValue: DoubleValue(1),
    doc: 'Perceptual roughness.',
  ),
  ComponentPropertyDef(
    'metallic',
    ComponentPropertyKind.number,
    defaultValue: DoubleValue(0),
    doc: 'Metalness.',
  ),
  ComponentPropertyDef(
    'normalScale',
    ComponentPropertyKind.number,
    defaultValue: DoubleValue(1),
    doc: 'The strength of the normal map.',
  ),
];

/// Codec for [TerrainComponent], the sparse-region heightfield terrain.
///
/// The settings, autoshader rule, and layer palette are declared schema
/// properties; each region's height and control samples ride the document's
/// payload pool as packed 32-bit blobs referenced from an undeclared
/// `regions` list, data, not something to hand-edit.
class TerrainCodec extends ComponentCodec {
  @override
  String get type => 'terrain';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    doc: 'A sparse-region heightfield terrain.',
    icon: 'terrain',
    properties: propertySchema,
  );

  @override
  List<ComponentPropertyDef> get propertySchema => const [
    ComponentPropertyDef(
      'regionSize',
      ComponentPropertyKind.number,
      defaultValue: DoubleValue(256),
      doc: 'World extent of each region along X and Z. Fixed at creation.',
    ),
    ComponentPropertyDef(
      'resolution',
      ComponentPropertyKind.integer,
      defaultValue: IntValue(513),
      doc:
          'Samples per region side, a power of two plus one. Fixed at '
          'creation.',
    ),
    ComponentPropertyDef(
      'lodBaseRange',
      ComponentPropertyKind.number,
      defaultValue: DoubleValue(0),
      doc:
          'World range of the finest LOD level; each level doubles it. '
          'Zero derives a default from the sample spacing.',
    ),
    ComponentPropertyDef(
      'generateColliders',
      ComponentPropertyKind.boolean,
      defaultValue: BoolValue(true),
      doc: 'Whether each region carries a static heightfield collider.',
    ),
    ComponentPropertyDef(
      'flatLayer',
      ComponentPropertyKind.integer,
      defaultValue: IntValue(0),
      group: 'Autoshader',
      doc: 'The layer flat unpainted ground takes.',
    ),
    ComponentPropertyDef(
      'steepLayer',
      ComponentPropertyKind.integer,
      defaultValue: IntValue(1),
      group: 'Autoshader',
      doc: 'The layer steep unpainted ground takes.',
    ),
    ComponentPropertyDef(
      'slopeStartDegrees',
      ComponentPropertyKind.number,
      defaultValue: DoubleValue(30),
      group: 'Autoshader',
      doc: 'Slope where the steep layer starts blending in.',
    ),
    ComponentPropertyDef(
      'slopeEndDegrees',
      ComponentPropertyKind.number,
      defaultValue: DoubleValue(55),
      group: 'Autoshader',
      doc: 'Slope where the steep layer fully wins.',
    ),
    ComponentPropertyDef(
      'heightBlend',
      ComponentPropertyKind.number,
      defaultValue: DoubleValue(6),
      doc:
          'How strongly layer heights decide which layer shows where two '
          'meet. Zero cross-fades them.',
    ),
    ComponentPropertyDef(
      'tileSize',
      ComponentPropertyKind.integer,
      defaultValue: IntValue(512),
      doc: 'Texels across each packed layer texture, 64 to 1024.',
    ),
    ComponentPropertyDef(
      'layers',
      ComponentPropertyKind.list,
      itemDef: ComponentPropertyDef(
        'layer',
        ComponentPropertyKind.object,
        objectFields: _layerFields,
      ),
      doc: 'The palette, addressed by index from painted ground.',
    ),
  ];

  @override
  Type get componentType => TerrainComponent;

  @override
  bool claims(Component component) => component is TerrainComponent;

  @override
  Component? realize(ComponentSpec spec, RealizeContext context) {
    final properties = spec.properties;
    final regionSize = readDouble(properties, 'regionSize', 256);
    final resolution = readInt(properties, 'resolution', 513);
    final lodBaseRange = readDouble(properties, 'lodBaseRange', 0);

    final textures = context.resources;
    final layers = <TerrainLayer>[];
    final layersValue = properties['layers'];
    if (layersValue is ListValue) {
      for (final entry in layersValue.values) {
        if (entry is! MapValue) continue;
        final m = entry.values;
        layers.add(
          TerrainLayer(
            name: readString(m, 'name', ''),
            color: readColor(m, 'color'),
            albedoTexture: textures?.textureSource(m['albedoTexture']),
            normalTexture: textures?.textureSource(m['normalTexture']),
            occlusionRoughnessTexture: textures?.textureSource(
              m['occlusionRoughnessTexture'],
            ),
            heightInAlbedoAlpha: readBool(m, 'heightInAlbedoAlpha', false),
            wallProjection: readBool(m, 'wallProjection', false),
            tiling: readDouble(m, 'tiling', 0.25),
            roughness: readDouble(m, 'roughness', 1),
            metallic: readDouble(m, 'metallic', 0),
            normalScale: readDouble(m, 'normalScale', 1),
          ),
        );
      }
    }

    final component = TerrainComponent(
      data: TerrainData(regionSize: regionSize, resolution: resolution),
      palette: TerrainPalette(
        layers: layers,
        heightBlend: readDouble(properties, 'heightBlend', 6),
        tileSize: readInt(properties, 'tileSize', 512),
        autoshader: TerrainAutoshader(
          flatLayer: readInt(properties, 'flatLayer', 0),
          steepLayer: readInt(properties, 'steepLayer', 1),
          slopeStartDegrees: readDouble(properties, 'slopeStartDegrees', 30),
          slopeEndDegrees: readDouble(properties, 'slopeEndDegrees', 55),
        ),
      ),
      lodBaseRange: lodBaseRange > 0 ? lodBaseRange : null,
    );
    component.generateColliders = readBool(
      properties,
      'generateColliders',
      true,
    );

    final regionsValue = properties['regions'];
    if (regionsValue is ListValue) {
      for (final entry in regionsValue.values) {
        if (entry is! MapValue) continue;
        final m = entry.values;
        final heights = _payloadBytes(context.document, m['heights']);
        final control = _payloadBytes(context.document, m['control']);
        if (heights == null || control == null) continue;
        component.data.addRegionFromBytes(
          TerrainRegionCoord(readInt(m, 'x', 0), readInt(m, 'z', 0)),
          heights: heights,
          control: control,
        );
      }
    }
    return component;
  }

  @override
  ComponentSpec? serialize(Component component, SerializeContext context) {
    if (component is! TerrainComponent) return null;
    final autoshader = component.palette.autoshader;
    return ComponentSpec(
      type,
      properties: {
        'regionSize': DoubleValue(component.data.regionSize),
        'resolution': IntValue(component.data.resolution),
        'lodBaseRange': DoubleValue(component.lodBaseRange),
        if (!component.generateColliders)
          'generateColliders': const BoolValue(false),
        'flatLayer': IntValue(autoshader.flatLayer),
        'steepLayer': IntValue(autoshader.steepLayer),
        'slopeStartDegrees': DoubleValue(autoshader.slopeStartDegrees),
        'slopeEndDegrees': DoubleValue(autoshader.slopeEndDegrees),
        if (component.palette.heightBlend != 6)
          'heightBlend': DoubleValue(component.palette.heightBlend),
        if (component.palette.tileSize != 512)
          'tileSize': IntValue(component.palette.tileSize),
        'layers': ListValue([
          for (final layer in component.palette.layers)
            MapValue({
              if (layer.name.isNotEmpty) 'name': StringValue(layer.name),
              'color': ColorValue(
                layer.color.x,
                layer.color.y,
                layer.color.z,
                layer.color.w,
              ),
              ..._textureRef('albedoTexture', layer.albedoTexture, context),
              ..._textureRef('normalTexture', layer.normalTexture, context),
              ..._textureRef(
                'occlusionRoughnessTexture',
                layer.occlusionRoughnessTexture,
                context,
              ),
              if (layer.heightInAlbedoAlpha)
                'heightInAlbedoAlpha': const BoolValue(true),
              if (layer.wallProjection) 'wallProjection': const BoolValue(true),
              'tiling': DoubleValue(layer.tiling),
              'roughness': DoubleValue(layer.roughness),
              'metallic': DoubleValue(layer.metallic),
              if (layer.normalScale != 1)
                'normalScale': DoubleValue(layer.normalScale),
            }),
        ]),
        'regions': ListValue([
          for (final region in component.data.regions)
            MapValue({
              'x': IntValue(region.coord.x),
              'z': IntValue(region.coord.z),
              'heights': _addPayload(
                context.document,
                region.heightsToBytes(),
                PayloadEncoding.floats,
              ),
              'control': _addPayload(
                context.document,
                region.controlToBytes(),
                PayloadEncoding.bytes,
              ),
            }),
        ]),
      },
    );
  }
}

Map<String, PropertyValue> _textureRef(
  String key,
  TextureSource? source,
  SerializeContext context,
) {
  if (source == null) return const {};
  final LocalId? id;
  if (source is RenderTexture) {
    id = serializeRenderTexture(source, context);
  } else {
    final texture = source.sampledTexture;
    id = texture == null ? null : serializeTexture(texture, context);
  }
  if (id == null) {
    debugPrint('fscene: terrain layer texture "$key" not serialized');
    return const {};
  }
  return {key: ResourceRefValue(id)};
}

StringValue _addPayload(
  SceneDocument document,
  Uint8List bytes,
  PayloadEncoding encoding,
) {
  final payload = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: encoding,
      length: bytes.length,
      bytes: bytes,
    ),
  );
  return StringValue(payload.id.toToken());
}

Uint8List? _payloadBytes(SceneDocument document, PropertyValue? token) {
  if (token is! StringValue) return null;
  final LocalId id;
  try {
    id = LocalId.parse(token.value);
  } on FormatException {
    return null;
  }
  return document.payload(id)?.bytes;
}
