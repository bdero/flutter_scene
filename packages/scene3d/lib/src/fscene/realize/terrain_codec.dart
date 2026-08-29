import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/fscene/realize/component_codec.dart';
import 'package:scene3d/src/fscene/realize/component_schema.dart';
import 'package:scene3d/src/fscene/realize/property_read.dart';
import 'package:scene3d/src/terrain/terrain_component.dart';
import 'package:scene3d/src/terrain/terrain_data.dart';
import 'package:scene3d/src/terrain/terrain_palette.dart';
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
    ComponentPropertyKind.vec4,
    doc: 'The flat color rendered while the layer has no texture.',
  ),
  ComponentPropertyDef(
    'tiling',
    ComponentPropertyKind.number,
    defaultValue: DoubleValue(0.25),
    doc: 'Texture repeats per world unit.',
  ),
  ComponentPropertyDef(
    'roughness',
    ComponentPropertyKind.number,
    defaultValue: DoubleValue(0.95),
    doc: 'Perceptual roughness.',
  ),
  ComponentPropertyDef(
    'metallic',
    ComponentPropertyKind.number,
    defaultValue: DoubleValue(0),
    doc: 'Metalness.',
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

    final layers = <TerrainLayer>[];
    final layersValue = properties['layers'];
    if (layersValue is ListValue) {
      for (final entry in layersValue.values) {
        if (entry is! MapValue) continue;
        final m = entry.values;
        layers.add(
          TerrainLayer(
            name: readString(m, 'name', ''),
            color: _readVec4(m, 'color', Vector4(0.5, 0.5, 0.5, 1.0)),
            tiling: readDouble(m, 'tiling', 0.25),
            roughness: readDouble(m, 'roughness', 0.95),
            metallic: readDouble(m, 'metallic', 0),
          ),
        );
      }
    }

    final component = TerrainComponent(
      data: TerrainData(regionSize: regionSize, resolution: resolution),
      palette: TerrainPalette(
        layers: layers,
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
        'lodBaseRange': DoubleValue(component.lod.baseRange),
        if (!component.generateColliders)
          'generateColliders': const BoolValue(false),
        'flatLayer': IntValue(autoshader.flatLayer),
        'steepLayer': IntValue(autoshader.steepLayer),
        'slopeStartDegrees': DoubleValue(autoshader.slopeStartDegrees),
        'slopeEndDegrees': DoubleValue(autoshader.slopeEndDegrees),
        'layers': ListValue([
          for (final layer in component.palette.layers)
            MapValue({
              if (layer.name.isNotEmpty) 'name': StringValue(layer.name),
              'color': Vec4Value(layer.color.clone()),
              'tiling': DoubleValue(layer.tiling),
              'roughness': DoubleValue(layer.roughness),
              'metallic': DoubleValue(layer.metallic),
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

Vector4 _readVec4(
  Map<String, PropertyValue> props,
  String key,
  Vector4 fallback,
) {
  final value = props[key];
  return value is Vec4Value ? value.value.clone() : fallback;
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
