import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' hide Sphere;

import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/fmat/material_registry.dart' show fmatSourcePathOf;
import 'package:scene_3d/src/fscene/realize/fmat_overrides.dart';
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/geometry/interleaved_layout.dart';
import 'package:scene_3d/src/instanced_mesh.dart';
import 'package:scene_3d/src/geometry/mesh_geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/physically_based_material.dart';
import 'package:scene_3d/src/material/triplanar_space.dart';
import 'package:scene_3d/src/material/fmat_material.dart';
import 'package:scene_3d/src/material/unlit_material.dart';
import 'package:scene_3d/src/fscene/realize/animation_codecs.dart';
import 'package:scene_3d/src/fscene/realize/sequence_codec.dart';
import 'package:scene_3d/src/components/camera_component.dart';
import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/components/directional_light_component.dart';
import 'package:scene_3d/src/components/environment_volume_component.dart';
import 'package:scene_3d/src/components/instanced_mesh_component.dart';
import 'package:scene_3d/src/components/irradiance_volume_component.dart';
import 'package:scene_3d/src/components/materials_variants_component.dart';
import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/fscene/realize/node_identity.dart';
import 'package:scene_3d/src/components/point_light_component.dart';
import 'package:scene_3d/src/components/rect_area_light_component.dart';
import 'package:scene_3d/src/components/reflection_probe_component.dart';
import 'package:scene_3d/src/components/spot_light_component.dart';
import 'package:scene_3d/src/environment_settings.dart';
import 'package:scene/scene.dart';
import 'package:scene_3d/src/fscene/realize/views.dart';
import 'package:scene_3d/src/render_texture.dart';
import 'package:scene_3d/src/texture/texture2d.dart' show TextureSource;
import 'package:scene_3d/src/fscene/realize/audio_codecs.dart';
import 'package:scene_3d/src/fscene/realize/physics_codecs.dart';
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/component_schema.dart';
import 'package:scene_3d/src/fscene/realize/declarative_codec.dart';
import 'package:scene_3d/src/fscene/realize/particle_emitter_codec.dart';
import 'package:scene_3d/src/fscene/realize/render_extras_codecs.dart';
import 'package:scene_3d/src/fscene/realize/resource_copy.dart';
import 'package:scene_3d/src/fscene/realize/resource_origin.dart';
import 'package:scene_3d/src/fscene/realize/terrain_codec.dart';
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/mesh.dart';

/// Codecs for components only a host can build (a widget surface, a
/// semantics node), which it adds at startup. They register after the
/// rendering codecs and before the audio ones.
final List<void Function(FsceneComponentRegistry registry)>
hostComponentCodecRegistrars = [];

/// Whether this build keeps only the codecs of meshes, levels of detail,
/// material variants, the directional, point and spot lights and cameras
/// (`--dart-define=flutter_scene.component_codecs=core`).
///
/// A scene document may hold any component, so a script that loads one
/// carries the code of every component the format knows. A web page whose
/// scenes are models and lights sets this to leave the rest (particles,
/// trails, splats, terrain, area lights, probes and volumes, audio, physics)
/// out of its script. A component of a type left out is skipped when a
/// document is realized, with a message naming this switch. Environment
/// resources, which only environment volumes read, are not realized either.
const bool coreComponentCodecsOnly =
    String.fromEnvironment('flutter_scene.component_codecs') == 'core';

/// The component types [coreComponentCodecsOnly] leaves without a codec.
const Set<String> componentTypesBeyondCore = {
  'particleEmitter',
  'meshParticleEmitter',
  'trail',
  'splat',
  'rectAreaLight',
  'reflectionProbe',
  'terrain',
  'environmentVolume',
  'irradianceVolume',
  'audioSource',
  'audioListener',
  'audioEngine',
  'physicsWorld',
  'rigidBody',
  'collider',
  'fixedJoint',
  'sphericalJoint',
  'revoluteJoint',
  'prismaticJoint',
  'genericJoint',
  'characterController',
  'animationPlayer',
  'animationStateMachine',
  'sequenceDirector',
};

/// Registers the component codecs the format ships with (mesh, directional
/// light, camera) into [registry].
void registerBuiltinComponentCodecs(FsceneComponentRegistry registry) {
  if (coreComponentCodecsOnly) {
    registry
      ..register(LodCodec())
      ..register(MeshCodec())
      ..register(MaterialsVariantsCodec())
      ..register(DirectionalLightCodec())
      ..register(PointLightCodec())
      ..register(SpotLightCodec())
      ..register(CameraCodec());
    for (final register in hostComponentCodecRegistrars) {
      register(registry);
    }
    return;
  }
  registry
    // Registered before the mesh codec so serialize claims a particle
    // emitter, trail, LOD, or splat component (all subclass the mesh
    // component) before the mesh codec sees it.
    ..register(ParticleEmitterCodec())
    ..register(MeshParticleEmitterCodec())
    ..register(TrailCodec())
    ..register(LodCodec())
    ..register(SplatCodec())
    ..register(InstancedMeshCodec())
    ..register(MeshCodec())
    ..register(MaterialsVariantsCodec())
    ..register(DirectionalLightCodec())
    ..register(PointLightCodec())
    ..register(RectAreaLightCodec())
    ..register(ReflectionProbeCodec())
    ..register(SpotLightCodec())
    ..register(CameraCodec())
    ..register(TerrainCodec())
    ..register(EnvironmentVolumeCodec())
    ..register(IrradianceVolumeCodec());
  for (final register in hostComponentCodecRegistrars) {
    register(registry);
  }
  registry
    ..register(AudioSourceCodec())
    ..register(AudioListenerCodec())
    ..register(AudioEngineCodec())
    ..register(AnimationPlayerCodec())
    ..register(AnimationStateMachineCodec())
    ..register(SequenceDirectorCodec());
  registerPhysicsComponentCodecs(registry);
}

/// Codec for [EnvironmentVolumeComponent]. Realizes the look from a referenced
/// [EnvironmentResource] (preloaded by the resource realizer, which stamps the
/// realized settings with their origin so serialize can recover the
/// reference) and the region from the local-space shape fields; the node
/// transform places it.
class EnvironmentVolumeCodec
    extends DeclarativeComponentCodec<EnvironmentVolumeComponent> {
  @override
  String get type => 'environmentVolume';

  // The teal the editor's old hard-coded volume overlay used, solid for the
  // region and faint for the blend shell.
  static const _regionColor = GizmoColor(0.204, 0.839, 0.784);
  static const _blendColor = GizmoColor(0.204, 0.839, 0.784, 0.33);

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'environment',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(),
      GizmoWireBox(
        halfExtentsBind: 'extents',
        color: _regionColor,
        when: GizmoCondition('shape', 'box'),
      ),
      GizmoWireBox(
        halfExtentsBind: 'extents',
        inflate: GizmoScalar.bind('blendDistance'),
        color: _blendColor,
        when: GizmoCondition('shape', 'box'),
      ),
      GizmoWireSphere(
        radius: GizmoScalar.bind('radius'),
        color: _regionColor,
        when: GizmoCondition('shape', 'sphere'),
      ),
      GizmoWireSphere(
        radius: GizmoScalar.bind('radius'),
        inflate: GizmoScalar.bind('blendDistance'),
        color: _blendColor,
        when: GizmoCondition('shape', 'sphere'),
      ),
    ]),
  );

  @override
  List<ComponentField<EnvironmentVolumeComponent>> get fields => [
    ComponentField.resourceRef(
      'environment',
      resourceKind: 'environment',
      doc: 'The environment resource this volume blends toward.',
      get: (c, _) => resourceOrigin(c.settings)?.resourceId,
      set: (c, id, context) {
        final settings = context.resources?.environment(id);
        if (settings != null) c.settings = settings;
      },
    ),
    ComponentField.enumString(
      'shape',
      values: EnvironmentVolumeShape.values,
      defaultValue: EnvironmentVolumeShape.box,
      doc: 'Region shape.',
      get: (c) => c.shape,
      set: (c, v) => c.shape = v,
    ),
    ComponentField.vec3(
      'extents',
      defaultValue: () => Vector3.all(5),
      doc: 'Box half-size in the node\'s local space.',
      get: (c) => c.extents,
      set: (c, v) => c.extents = v,
    ),
    ComponentField.number(
      'radius',
      defaultValue: 5.0,
      doc: 'Sphere radius in the node\'s local space.',
      constraints: const [Range.nonNegative()],
      get: (c) => c.radius,
      set: (c, v) => c.radius = v,
    ),
    ComponentField.number(
      'blendDistance',
      defaultValue: 1.0,
      doc: 'Local-space fade band outside the region.',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.blendDistance,
      set: (c, v) => c.blendDistance = v,
    ),
    ComponentField.number(
      'priority',
      defaultValue: 0.0,
      doc: 'Blend order; higher applies on top.',
      get: (c) => c.priority,
      set: (c, v) => c.priority = v,
    ),
    ComponentField.number(
      'weight',
      defaultValue: 1.0,
      doc: 'Master contribution scale.',
      constraints: const [Range(0, 1), SoftRange(0, 1)],
      get: (c) => c.weight,
      set: (c, v) => c.weight = v,
    ),
  ];

  @override
  EnvironmentVolumeComponent create(PropertyReader props) {
    final envId = props.resourceId('environment');
    var settings = envId == null
        ? null
        : props.context.resources?.environment(envId);
    if (settings == null) {
      settings = EnvironmentSettings();
      if (envId != null) {
        // Keep the authored reference on the fallback so a save made while
        // the resource is unavailable does not drop it.
        tagResourceOrigin(settings, props.context.document, envId);
      }
    }
    return EnvironmentVolumeComponent.unmarked(settings: settings);
  }
}

/// Codec for `instancedMesh` components, one geometry and material pair drawn
/// once per instance.
///
/// Instance transforms ride the payload pool as column-major matrices, 16
/// floats each, and instance colors as four floats each when any instance
/// has one.
class InstancedMeshCodec extends ComponentCodec {
  @override
  String get type => 'instancedMesh';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    doc: 'One geometry and material drawn once per instance transform.',
    icon: 'mesh',
    properties: propertySchema,
  );

  @override
  List<ComponentPropertyDef> get propertySchema => const [
    ComponentPropertyDef(
      'geometry',
      ComponentPropertyKind.resourceRef,
      doc: 'The geometry resource every instance draws.',
      resourceKind: 'geometry',
    ),
    ComponentPropertyDef(
      'material',
      ComponentPropertyKind.resourceRef,
      doc: 'The material every instance is drawn with.',
      resourceKind: 'material',
    ),
    ComponentPropertyDef(
      'cullInstances',
      ComponentPropertyKind.boolean,
      defaultValue: BoolValue(false),
      doc: 'Whether each instance is frustum culled on its own.',
    ),
    ComponentPropertyDef(
      'sortTransparentInstances',
      ComponentPropertyKind.boolean,
      defaultValue: BoolValue(true),
      doc: 'Whether translucent instances draw back to front.',
    ),
  ];

  @override
  Type get componentType => InstancedMeshComponent;

  @override
  bool claims(Component component) => component is InstancedMeshComponent;

  @override
  Component? realize(ComponentSpec spec, RealizeContext context) {
    final realizer = context.resources;
    if (realizer == null) {
      debugPrint('fscene: instancedMesh skipped (no resource realizer)');
      return null;
    }
    final geometry = spec.properties['geometry'];
    final material = spec.properties['material'];
    if (geometry is! ResourceRefValue || material is! ResourceRefValue) {
      debugPrint('fscene: instancedMesh has no geometry/material references');
      return null;
    }
    final cull = spec.properties['cullInstances'];
    final sort = spec.properties['sortTransparentInstances'];
    final mesh = InstancedMesh(
      geometry: realizer.geometry(geometry.id),
      material: realizer.material(material.id),
      cullInstances: cull is BoolValue && cull.value,
      sortTransparentInstances: sort is! BoolValue || sort.value,
    );
    final transforms = _payloadFloats(context.document, spec, 'instances');
    final colors = _payloadFloats(context.document, spec, 'colors');
    if (transforms != null) {
      final transform = Matrix4.zero();
      final color = Vector4.zero();
      final count = transforms.length ~/ 16;
      final colored = colors != null && colors.length >= count * 4;
      for (var i = 0; i < count; i++) {
        transform.copyFromArray(transforms, i * 16);
        if (colored) {
          color.setValues(
            colors[i * 4],
            colors[i * 4 + 1],
            colors[i * 4 + 2],
            colors[i * 4 + 3],
          );
        }
        mesh.addInstance(transform, color: colored ? color : null);
      }
    }
    return InstancedMeshComponent(mesh);
  }

  @override
  ComponentSpec? serialize(Component component, SerializeContext context) {
    if (component is! InstancedMeshComponent) return null;
    final mesh = component.instancedMesh;
    final resources = MeshCodec();
    final geometryId = resources._serializeResource(mesh.geometry, context);
    final materialId = resources._serializeResource(mesh.material, context);
    if (geometryId == null || materialId == null) {
      debugPrint(
        'fscene: instanced mesh not serialized; its geometry or material '
        'is not recoverable (see the warnings above)',
      );
      return null;
    }
    final count = mesh.instanceCount;
    final transforms = Float32List(count * 16);
    final colors = Float32List(count * 4);
    var colored = false;
    for (var i = 0; i < count; i++) {
      transforms.setAll(i * 16, mesh.instances[i].storage);
      final color = mesh.colors[i];
      colors.setAll(i * 4, color.storage);
      colored =
          colored ||
          color.x != 1 ||
          color.y != 1 ||
          color.z != 1 ||
          color.w != 1;
    }
    StringValue payload(Float32List floats, PayloadEncoding encoding) {
      final bytes = floats.buffer.asUint8List();
      final spec = context.document.addPayload(
        PayloadSpec(
          context.document.newId(),
          encoding: encoding,
          length: bytes.length,
          bytes: bytes,
        ),
      );
      return StringValue(spec.id.toToken());
    }

    // TODO(instanced-mesh-codec): per-instance material attributes
    // (InstancedMesh.setInstanceAttribute) are not written. Add a payload
    // per declared attribute.
    return ComponentSpec(
      type,
      properties: {
        'geometry': ResourceRefValue(geometryId),
        'material': ResourceRefValue(materialId),
        'instances': payload(transforms, PayloadEncoding.matrices),
        if (colored) 'colors': payload(colors, PayloadEncoding.floats),
        if (mesh.cullInstances) 'cullInstances': const BoolValue(true),
        if (!mesh.sortTransparentInstances)
          'sortTransparentInstances': const BoolValue(false),
      },
    );
  }

  // The floats of the payload a property names by id token, copied so the
  // result is aligned whatever the payload's offset in its container.
  Float32List? _payloadFloats(
    SceneDocument document,
    ComponentSpec spec,
    String key,
  ) {
    final token = spec.properties[key];
    if (token is! StringValue) return null;
    final LocalId id;
    try {
      id = LocalId.parse(token.value);
    } on FormatException {
      return null;
    }
    final bytes = document.payload(id)?.bytes;
    if (bytes == null) return null;
    final data = ByteData.sublistView(bytes);
    final out = Float32List(bytes.length ~/ 4);
    for (var i = 0; i < out.length; i++) {
      out[i] = data.getFloat32(i * 4, Endian.little);
    }
    return out;
  }
}

/// Codec for [MeshComponent]. Realizes a mesh from geometry/material resource
/// references through the context's resource realizer, and serializes a mesh
/// back by recovering the resources it was realized from.
///
/// A single primitive is carried as `geometry` and `material` references; a
/// multi-primitive mesh uses a `primitives` list of `{geometry, material}`
/// entries.
class MeshCodec extends ComponentCodec {
  @override
  String get type => 'mesh';

  // The single-primitive form, plus the multi-primitive `primitives` list
  // described as a list of {geometry, material} pairs.
  @override
  List<ComponentPropertyDef> get propertySchema => const [
    ComponentPropertyDef(
      'geometry',
      ComponentPropertyKind.resourceRef,
      doc: 'The geometry resource this mesh draws.',
      resourceKind: 'geometry',
    ),
    ComponentPropertyDef(
      'material',
      ComponentPropertyKind.resourceRef,
      doc: 'The material the geometry is drawn with.',
      resourceKind: 'material',
    ),
    ComponentPropertyDef(
      'primitives',
      ComponentPropertyKind.list,
      doc:
          'Geometry/material pairs for a multi-primitive mesh (replaces the '
          'single geometry/material form when present).',
      itemDef: ComponentPropertyDef(
        'primitive',
        ComponentPropertyKind.object,
        objectFields: [
          ComponentPropertyDef(
            'geometry',
            ComponentPropertyKind.resourceRef,
            resourceKind: 'geometry',
          ),
          ComponentPropertyDef(
            'material',
            ComponentPropertyKind.resourceRef,
            resourceKind: 'material',
          ),
        ],
      ),
    ),
    ComponentPropertyDef(
      'morphWeights',
      ComponentPropertyKind.list,
      doc:
          'Per-instance morph target weights overriding the geometry '
          'defaults, in target order.',
      itemDef: ComponentPropertyDef('weight', ComponentPropertyKind.number),
    ),
  ];

  @override
  Type get componentType => MeshComponent;

  @override
  bool claims(Component component) => component is MeshComponent;

  @override
  Component? realize(ComponentSpec spec, RealizeContext context) {
    final realizer = context.resources;
    if (realizer == null) {
      debugPrint('fscene: mesh component skipped (no resource realizer)');
      return null;
    }
    final pairs = _primitivePairs(spec);
    if (pairs.isEmpty) {
      debugPrint('fscene: mesh component has no geometry/material references');
      return null;
    }
    // TODO(fscene): serialize MeshPrimitive.visible/castsShadow (property
    // defs above, plus the write side in serialize()). Every realized
    // primitive keeps the field defaults for now.
    final component = MeshComponent(
      Mesh.primitives(
        primitives: [
          for (final (geometryId, materialId) in pairs)
            MeshPrimitive(
              realizer.geometry(geometryId),
              realizer.material(materialId),
            ),
        ],
      ),
    );
    final weights = spec.properties['morphWeights'];
    if (weights is ListValue) {
      component.initialMorphWeights = [
        for (final value in weights.values)
          if (value is DoubleValue) value.value,
      ];
    }
    return component;
  }

  @override
  ComponentSpec? serialize(Component component, SerializeContext context) {
    if (component is! MeshComponent) return null;
    final pairs = <(LocalId, LocalId)>[];
    for (final primitive in component.mesh.primitives) {
      final geometryId = _serializeResource(primitive.geometry, context);
      final materialId = _serializeResource(primitive.material, context);
      if (geometryId == null || materialId == null) {
        debugPrint(
          'fscene: mesh primitive not serialized; its geometry or material '
          'is not recoverable (see the warnings above)',
        );
        continue;
      }
      pairs.add((geometryId, materialId));
    }
    if (pairs.isEmpty) return null;
    final weights = _serializedMorphWeights(component);
    if (pairs.length == 1) {
      return ComponentSpec(
        type,
        properties: {
          'geometry': ResourceRefValue(pairs.first.$1),
          'material': ResourceRefValue(pairs.first.$2),
          if (weights != null) 'morphWeights': weights,
        },
      );
    }
    return ComponentSpec(
      type,
      properties: {
        'primitives': ListValue([
          for (final (geometryId, materialId) in pairs)
            MapValue({
              'geometry': ResourceRefValue(geometryId),
              'material': ResourceRefValue(materialId),
            }),
        ]),
        if (weights != null) 'morphWeights': weights,
      },
    );
  }

  // Reads the mesh's primitive references, accepting both the single-primitive
  // shorthand (`geometry`/`material`) and the `primitives` list.
  List<(LocalId, LocalId)> _primitivePairs(ComponentSpec spec) {
    final primitives = spec.properties['primitives'];
    if (primitives is ListValue) {
      final out = <(LocalId, LocalId)>[];
      for (final entry in primitives.values) {
        if (entry is MapValue) {
          final pair = _pair(entry.values);
          if (pair != null) out.add(pair);
        }
      }
      return out;
    }
    final pair = _pair(spec.properties);
    return pair == null ? const [] : [pair];
  }

  (LocalId, LocalId)? _pair(Map<String, PropertyValue> props) {
    final geometry = props['geometry'];
    final material = props['material'];
    if (geometry is ResourceRefValue && material is ResourceRefValue) {
      return (geometry.id, material.id);
    }
    return null;
  }

  // The owning node's live morph weights, when they differ from the
  // geometry's defaults; null keeps the component free of the property.
  ListValue? _serializedMorphWeights(MeshComponent component) {
    if (!component.isAttached) return null;
    final node = component.node;
    final live = node.internalMorphWeights;
    final defaults = node.mesh?.morphTargets?.defaultWeights;
    if (live == null || defaults == null) return null;
    var differs = live.length != defaults.length;
    for (var i = 0; !differs && i < live.length; i++) {
      differs = live[i] != defaults[i];
    }
    if (!differs) return null;
    return ListValue([for (final w in live) DoubleValue(w)]);
  }

  // Serializes a live geometry or material into the destination document.
  // Realizer-produced objects are recovered from their origin tags; hand-built
  // ones are re-packed from their retained data: a MeshGeometry's interleaved
  // streams, a parameter material's factor fields, or an fmat material's
  // source path plus assigned parameters. Caller-managed buffers (a raw
  // Geometry with setVertices) are not recoverable.
  LocalId? _serializeResource(Object live, SerializeContext context) {
    final dest = context.document;
    final origin = resourceOrigin(live);
    if (origin != null) {
      return copyResourceInto(dest, origin.document, origin.resourceId);
    }
    final cached = context.serializedResources[live];
    if (cached != null) return cached;
    LocalId? id;
    if (live is MeshGeometry) {
      id = _serializeMeshGeometry(live, dest);
    } else if (live is Geometry) {
      id = _serializeRetainedGeometry(live, dest);
    } else if (live is FmatMaterial) {
      id = _serializeFmat(live, context);
    } else if (live is PhysicallyBasedMaterial) {
      id = _serializePbr(live, context);
    } else if (live is UnlitMaterial) {
      id = _serializeUnlit(live, context);
    }
    if (id != null) context.serializedResources[live] = id;
    return id;
  }

  LocalId? _serializeMeshGeometry(MeshGeometry geometry, SceneDocument dest) {
    // Emit the de-interleaved (structure-of-arrays) vertex payload so the
    // realizer uploads each attribute straight to its GPU buffer.
    final packed = geometry.soaData;
    final vertices = dest.addPayload(
      PayloadSpec(
        dest.newId(),
        encoding: PayloadEncoding.vertexBuffer,
        layout: InterleavedLayoutAdapter.unskinnedSoaLayout,
        length: packed.vertexBytes.length,
        bytes: packed.vertexBytes,
      ),
    );
    LocalId? indices;
    final indexBytes = packed.indexBytes;
    if (indexBytes != null) {
      indices = dest
          .addPayload(
            PayloadSpec(
              dest.newId(),
              encoding: PayloadEncoding.indexBuffer,
              format: packed.indices32Bit ? 'uint32' : 'uint16',
              length: indexBytes.length,
              bytes: indexBytes,
            ),
          )
          .id;
    }
    final bounds = geometry.localBounds;
    return dest
        .addResource(
          GeometryResource(
            dest.newId(),
            vertices: vertices.id,
            indices: indices,
            bounds: bounds == null
                ? null
                : BoundsSpec(min: bounds.min.clone(), max: bounds.max.clone()),
            topology: geometry.primitiveType.name,
          ),
        )
        .id;
  }

  // Geometry uploaded from packed vertex bytes, as the glTF importer does,
  // written back in the layout it was uploaded in.
  LocalId? _serializeRetainedGeometry(Geometry geometry, SceneDocument dest) {
    final retained = geometry.retainedInterleavedData;
    final String layout;
    if (geometry is SkinnedGeometry) {
      layout = InterleavedLayoutAdapter.skinnedLayout;
    } else if (geometry is UnskinnedGeometry) {
      layout = InterleavedLayoutAdapter.unskinnedInterleavedLayout;
    } else {
      return null;
    }
    if (retained == null) {
      debugPrint(
        'fscene: ${geometry.runtimeType} retains no vertex data to serialize',
      );
      return null;
    }
    final vertices = dest.addPayload(
      PayloadSpec(
        dest.newId(),
        encoding: PayloadEncoding.vertexBuffer,
        layout: layout,
        length: retained.vertexBytes.length,
        bytes: retained.vertexBytes,
      ),
    );
    LocalId? indices;
    final indexBytes = retained.indexBytes;
    if (indexBytes != null) {
      indices = dest
          .addPayload(
            PayloadSpec(
              dest.newId(),
              encoding: PayloadEncoding.indexBuffer,
              format: retained.indices32Bit ? 'uint32' : 'uint16',
              length: indexBytes.length,
              bytes: indexBytes,
            ),
          )
          .id;
    }
    MorphTargetsSpec? morphSpec;
    final morph = geometry.morphTargets;
    if (morph != null) {
      final sections = BytesBuilder(copy: false);
      for (final floats in [
        morph.positionDeltas,
        ?morph.normalDeltas,
        ?morph.tangentDeltas,
      ]) {
        sections.add(
          floats.buffer.asUint8List(floats.offsetInBytes, floats.lengthInBytes),
        );
      }
      final deltaBytes = sections.toBytes();
      morphSpec = MorphTargetsSpec(
        deltas: dest
            .addPayload(
              PayloadSpec(
                dest.newId(),
                encoding: PayloadEncoding.floats,
                length: deltaBytes.length,
                bytes: deltaBytes,
              ),
            )
            .id,
        targetCount: morph.targetCount,
        hasNormalDeltas: morph.normalDeltas != null,
        hasTangentDeltas: morph.tangentDeltas != null,
        targetNames: morph.targetNames,
        defaultWeights: morph.defaultWeights,
      );
    }
    // A skinned geometry's bounds cover its poses and are left for the
    // reader to bake again.
    final bounds = geometry is SkinnedGeometry ? null : geometry.localBounds;
    return dest
        .addResource(
          GeometryResource(
            dest.newId(),
            vertices: vertices.id,
            indices: indices,
            bounds: bounds == null
                ? null
                : BoundsSpec(min: bounds.min.clone(), max: bounds.max.clone()),
            topology: geometry.primitiveType.name,
            morphTargets: morphSpec,
          ),
        )
        .id;
  }

  LocalId? _serializeFmat(FmatMaterial m, SerializeContext context) {
    final sourcePath = fmatSourcePathOf(m);
    if (sourcePath == null) {
      debugPrint(
        'fscene: an fmat material with no known source path cannot be '
        'serialized; load materials with loadFmatMaterial',
      );
      return null;
    }
    return context.document
        .addResource(
          MaterialResource(
            context.document.newId(),
            type: 'fmat',
            asset: AssetRef(sourcePath),
            properties: {
              ...serializeFmatParameterOverrides(
                m.parameters,
                resolveTexture: (texture) =>
                    _serializeTexture(texture, context),
              ),
              if (m.depthBias != 0) 'depthBias': DoubleValue(m.depthBias),
              if (m.depthLayer != m.declaredDepthLayer)
                'depthLayer': IntValue(m.depthLayer),
              if (m.renderOrder != m.declaredRenderOrder)
                'renderOrder': DoubleValue(m.renderOrder),
            },
          ),
        )
        .id;
  }

  LocalId? _serializePbr(PhysicallyBasedMaterial m, SerializeContext context) {
    final physical = m.hasPhysicalConfiguration;
    final unusedFeatures = m.unusedFeatureNames;
    final properties = <String, PropertyValue>{
      if (unusedFeatures.isNotEmpty) 'features': StringValue(unusedFeatures),
      'baseColor': _color(m.baseColorFactor),
      'emissive': _color(m.emissiveFactor),
      'emissiveStrength': DoubleValue(m.emissiveStrength),
      'metallic': DoubleValue(m.metallicFactor),
      'roughness': DoubleValue(m.roughnessFactor),
      'occlusionStrength': DoubleValue(m.occlusionStrength),
      'normalScale': DoubleValue(m.normalScale),
      if (m.parallaxScale != 0) ...{
        'parallaxScale': DoubleValue(m.parallaxScale),
        'parallaxMaxSteps': IntValue(m.parallaxMaxSteps),
        if (m.parallaxShadowStrength != 0)
          'parallaxShadowStrength': DoubleValue(m.parallaxShadowStrength),
        if (m.parallaxSilhouette case final silhouette?) ...{
          'parallaxSilhouette': StringValue(
            silhouette.isTiled ? 'tiles' : 'bounds',
          ),
          'parallaxSilhouetteMin': Vec2Value(silhouette.min),
          'parallaxSilhouetteMax': Vec2Value(silhouette.max),
        },
      },
      if (m.triplanarScale != 0) ...{
        'triplanarScale': DoubleValue(m.triplanarScale),
        if (m.triplanarSharpness != 4.0)
          'triplanarSharpness': DoubleValue(m.triplanarSharpness),
        if (m.triplanarSpace != TriplanarSpace.world)
          'triplanarSpace': StringValue(m.triplanarSpace.name),
      },
      'doubleSided': BoolValue(m.doubleSided),
      'alphaMode': StringValue(m.alphaMode.name),
      'alphaCutoff': DoubleValue(m.alphaCutoff),
      if (m.depthBias != 0) 'depthBias': DoubleValue(m.depthBias),
      if (m.depthLayer != 0) 'depthLayer': IntValue(m.depthLayer),
      if (m.renderOrder != 0) 'renderOrder': DoubleValue(m.renderOrder),
      if (physical) ...{
        'specular': DoubleValue(m.specular),
        'specularColor': _color(m.specularColor),
        'ior': DoubleValue(m.ior),
        'clearcoat': DoubleValue(m.clearcoat),
        'clearcoatRoughness': DoubleValue(m.clearcoatRoughness),
        'clearcoatNormalScale': Vec2Value(m.clearcoatNormalScale.clone()),
        'sheenColor': _color(m.sheenColor),
        'sheenRoughness': DoubleValue(m.sheenRoughness),
        'transmission': DoubleValue(m.transmission),
        'diffuseTransmission': DoubleValue(m.diffuseTransmission),
        'diffuseTransmissionColor': _color(m.diffuseTransmissionColor),
        'thickness': DoubleValue(m.thickness),
        // Infinity (no attenuation) cannot encode; absent means infinity.
        if (m.attenuationDistance.isFinite)
          'attenuationDistance': DoubleValue(m.attenuationDistance),
        'attenuationColor': _color(m.attenuationColor),
        'dispersion': DoubleValue(m.dispersion),
        'iridescence': DoubleValue(m.iridescence),
        'iridescenceIor': DoubleValue(m.iridescenceIor),
        'iridescenceThicknessMinimum': DoubleValue(
          m.iridescenceThicknessMinimum,
        ),
        'iridescenceThicknessMaximum': DoubleValue(
          m.iridescenceThicknessMaximum,
        ),
        'anisotropy': DoubleValue(m.anisotropy),
        'anisotropyRotation': DoubleValue(m.anisotropyRotation),
      },
    };
    _textureProperty(
      properties,
      'baseColorTexture',
      m.baseColorTextureSource,
      context,
    );
    _textureTransformProperty(
      properties,
      'baseColorTextureTransform',
      m.baseColorTextureTransform,
      m.baseColorTextureTexCoord,
    );
    _textureProperty(
      properties,
      'metallicRoughnessTexture',
      m.metallicRoughnessTextureSource,
      context,
    );
    _textureTransformProperty(
      properties,
      'metallicRoughnessTextureTransform',
      m.metallicRoughnessTextureTransform,
      m.metallicRoughnessTextureTexCoord,
    );
    _textureProperty(
      properties,
      'normalTexture',
      m.normalTextureSource,
      context,
    );
    _textureTransformProperty(
      properties,
      'normalTextureTransform',
      m.normalTextureTransform,
      m.normalTextureTexCoord,
    );
    _textureProperty(
      properties,
      'occlusionTexture',
      m.occlusionTextureSource,
      context,
    );
    _textureTransformProperty(
      properties,
      'occlusionTextureTransform',
      m.occlusionTextureTransform,
      m.occlusionTextureTexCoord,
    );
    _textureProperty(
      properties,
      'emissiveTexture',
      m.emissiveTextureSource,
      context,
    );
    _textureTransformProperty(
      properties,
      'emissiveTextureTransform',
      m.emissiveTextureTransform,
      m.emissiveTextureTexCoord,
    );
    if (physical) {
      _physicalTextureProperty(
        properties,
        'specularTexture',
        m.specularTexture,
        m.specularTextureTransform,
        m.specularTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'specularColorTexture',
        m.specularColorTexture,
        m.specularColorTextureTransform,
        m.specularColorTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'clearcoatTexture',
        m.clearcoatTexture,
        m.clearcoatTextureTransform,
        m.clearcoatTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'clearcoatRoughnessTexture',
        m.clearcoatRoughnessTexture,
        m.clearcoatRoughnessTextureTransform,
        m.clearcoatRoughnessTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'clearcoatNormalTexture',
        m.clearcoatNormalTexture,
        m.clearcoatNormalTextureTransform,
        m.clearcoatNormalTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'sheenColorTexture',
        m.sheenColorTexture,
        m.sheenColorTextureTransform,
        m.sheenColorTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'sheenRoughnessTexture',
        m.sheenRoughnessTexture,
        m.sheenRoughnessTextureTransform,
        m.sheenRoughnessTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'transmissionTexture',
        m.transmissionTexture,
        m.transmissionTextureTransform,
        m.transmissionTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'diffuseTransmissionTexture',
        m.diffuseTransmissionTexture,
        m.diffuseTransmissionTextureTransform,
        m.diffuseTransmissionTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'diffuseTransmissionColorTexture',
        m.diffuseTransmissionColorTexture,
        m.diffuseTransmissionColorTextureTransform,
        m.diffuseTransmissionColorTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'thicknessTexture',
        m.thicknessTexture,
        m.thicknessTextureTransform,
        m.thicknessTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'iridescenceTexture',
        m.iridescenceTexture,
        m.iridescenceTextureTransform,
        m.iridescenceTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'iridescenceThicknessTexture',
        m.iridescenceThicknessTexture,
        m.iridescenceThicknessTextureTransform,
        m.iridescenceThicknessTextureTexCoord,
        context,
      );
      _physicalTextureProperty(
        properties,
        'anisotropyTexture',
        m.anisotropyTexture,
        m.anisotropyTextureTransform,
        m.anisotropyTextureTexCoord,
        context,
      );
    }
    return context.document
        .addResource(
          MaterialResource(
            context.document.newId(),
            type: physical ? 'physical' : 'physicallyBased',
            name: m.name,
            properties: properties,
          ),
        )
        .id;
  }

  void _physicalTextureProperty(
    Map<String, PropertyValue> properties,
    String key,
    Object? source,
    TextureTransform transform,
    int texCoord,
    SerializeContext context,
  ) {
    _textureProperty(properties, key, source, context);
    _textureTransformProperty(
      properties,
      '${key}Transform',
      transform,
      texCoord,
    );
  }

  LocalId? _serializeUnlit(UnlitMaterial m, SerializeContext context) {
    final properties = <String, PropertyValue>{
      'baseColor': _color(m.baseColorFactor),
      'doubleSided': BoolValue(m.doubleSided),
      if (m.alphaMode != AlphaMode.opaque)
        'alphaMode': StringValue(m.alphaMode.name),
      if (m.depthBias != 0) 'depthBias': DoubleValue(m.depthBias),
      if (m.depthLayer != 0) 'depthLayer': IntValue(m.depthLayer),
      if (m.renderOrder != 0) 'renderOrder': DoubleValue(m.renderOrder),
      if (m.displayReferred) 'displayReferred': BoolValue(true),
    };
    _textureProperty(
      properties,
      'baseColorTexture',
      m.baseColorTextureSource,
      context,
    );
    _textureTransformProperty(
      properties,
      'baseColorTextureTransform',
      m.baseColorTextureTransform,
      m.baseColorTextureTexCoord,
    );
    return context.document
        .addResource(
          MaterialResource(
            context.document.newId(),
            type: 'unlit',
            properties: properties,
          ),
        )
        .id;
  }

  ColorValue _color(Vector4 v) => ColorValue(v.x, v.y, v.z, v.w);

  void _textureTransformProperty(
    Map<String, PropertyValue> properties,
    String key,
    TextureTransform transform,
    int texCoord,
  ) {
    if (transform.isIdentity && texCoord == 0) return;
    properties[key] = MapValue({
      'offset': Vec2Value(transform.offset.clone()),
      'scale': Vec2Value(transform.scale.clone()),
      'rotation': DoubleValue(transform.rotation),
      'texCoord': IntValue(texCoord.clamp(0, 1)),
    });
  }

  // [source] is the slot's raw value: a gpu.Texture, a live RenderTexture
  // (serialized from its live state by id), or null.
  void _textureProperty(
    Map<String, PropertyValue> properties,
    String key,
    Object? source,
    SerializeContext context,
  ) {
    if (source == null) return;
    if (source is RenderTexture) {
      properties[key] = ResourceRefValue(
        serializeRenderTexture(source, context),
      );
      return;
    }
    // A material holds either the GPU texture a scene file realized or a
    // texture source wrapping one, which is what the importers assign.
    final texture = switch (source) {
      final gpu.Texture texture => texture,
      final TextureSource wrapped => wrapped.sampledTexture,
      _ => null,
    };
    final id = texture == null ? null : _serializeTexture(texture, context);
    if (id == null) {
      debugPrint('fscene: material texture "$key" not serialized');
      return;
    }
    properties[key] = ResourceRefValue(id);
  }

  LocalId? _serializeTexture(gpu.Texture texture, SerializeContext context) =>
      serializeTexture(texture, context);
}

/// Codec for [DirectionalLightComponent]. The owning node's rotation aims the
/// light along native local -Z, or along a serialized `localDirection` for
/// components created with [DirectionalLightComponent.aimed].
class DirectionalLightCodec
    extends DeclarativeComponentCodec<DirectionalLightComponent> {
  @override
  String get type => 'directionalLight';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'light-sun',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(color: GizmoColor.bind('color')),
      // Travel direction; the node's rotation aims the light along local -Z.
      // TODO(gizmo-aimed): a code-constructed .aimed light travels along
      // localDirection instead; bind it once optional binds exist.
      GizmoArrow(length: GizmoScalar(1.4)),
      // Eight sun rays in the local XY plane, behind the arrow.
      GizmoLines([
        0.30, 0, 0, 0.50, 0, 0, //
        0.21, 0.21, 0, 0.35, 0.35, 0, //
        0, 0.30, 0, 0, 0.50, 0, //
        -0.21, 0.21, 0, -0.35, 0.35, 0, //
        -0.30, 0, 0, -0.50, 0, 0, //
        -0.21, -0.21, 0, -0.35, -0.35, 0, //
        0, -0.30, 0, 0, -0.50, 0, //
        0.21, -0.21, 0, 0.35, -0.35, 0,
      ], visibility: GizmoVisibility.selected),
    ]),
  );

  // Declared in serialize order so serialization matches the format's
  // existing key order. Defaults are the single source for realize fallbacks.
  @override
  List<ComponentField<DirectionalLightComponent>> get fields => [
    ComponentField.vec3(
      'color',
      defaultValue: () => Vector3(1, 1, 1),
      doc: 'Linear RGB light color.',
      constraints: const [RgbColor()],
      get: (c) => c.light.color,
      set: (c, v) => c.light.color = v,
    ),
    ComponentField.number(
      'intensity',
      defaultValue: 3.0,
      doc: 'Light brightness.',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.light.intensity,
      set: (c, v) => c.light.intensity = v,
    ),
    ComponentField.integer(
      'priority',
      defaultValue: 0,
      doc: 'Priority for primary directional-light features.',
      get: (c) => c.light.priority,
      set: (c, v) => c.light.priority = v,
    ),
    ComponentField.boolean(
      'castsShadow',
      defaultValue: false,
      doc: 'Whether this light renders a shadow map.',
      group: 'Shadows',
      get: (c) => c.light.castsShadow,
      set: (c, v) => c.light.castsShadow = v,
    ),
    ComponentField.number(
      'shadowStrength',
      defaultValue: 1.0,
      doc: 'How strongly the shadow darkens receivers; 0 pauses it.',
      group: 'Shadows',
      constraints: const [Range(0, 1), SoftRange(0, 1)],
      get: (c) => c.light.shadowStrength,
      set: (c, v) => c.light.shadowStrength = v,
    ),
    ComponentField.boolean(
      'cacheStaticShadows',
      defaultValue: true,
      doc: 'Whether static shadow casters are cached between frames.',
      group: 'Shadows',
      get: (c) => c.light.cacheStaticShadows,
      set: (c, v) => c.light.cacheStaticShadows = v,
    ),
    ComponentField.number(
      'shadowFadeRange',
      defaultValue: 2.0,
      doc: 'Distance over which shadows fade out.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 20)],
      get: (c) => c.light.shadowFadeRange,
      set: (c, v) => c.light.shadowFadeRange = v,
    ),
    ComponentField.number(
      'shadowSoftness',
      defaultValue: 0.08,
      doc: 'Shadow edge softness.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 0.5)],
      get: (c) => c.light.shadowSoftness,
      set: (c, v) => c.light.shadowSoftness = v,
    ),
    ComponentField.integer(
      'shadowCascadeCount',
      defaultValue: 4,
      doc: 'Number of shadow cascades.',
      group: 'Shadows',
      constraints: const [IntRange(1, 4)],
      get: (c) => c.light.shadowCascadeCount,
      set: (c, v) => c.light.shadowCascadeCount = v,
    ),
    ComponentField.number(
      'shadowMaxDistance',
      defaultValue: 150.0,
      doc: 'Far distance shadows are rendered to.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(10, 500)],
      get: (c) => c.light.shadowMaxDistance,
      set: (c, v) => c.light.shadowMaxDistance = v,
    ),
    ComponentField.number(
      'shadowCascadeSplitLambda',
      defaultValue: 0.6,
      doc: 'Blend between uniform and logarithmic cascade splits.',
      group: 'Shadows',
      constraints: const [Range(0, 1), SoftRange(0, 1)],
      get: (c) => c.light.shadowCascadeSplitLambda,
      set: (c, v) => c.light.shadowCascadeSplitLambda = v,
    ),
    ComponentField.integer(
      'shadowMapResolution',
      defaultValue: 1024,
      doc: 'Shadow map resolution per cascade, in texels.',
      group: 'Shadows',
      constraints: const [IntRange(1, null), PowerOfTwo(min: 128, max: 8192)],
      get: (c) => c.light.shadowMapResolution,
      set: (c, v) => c.light.shadowMapResolution = v,
    ),
    ComponentField.number(
      'shadowDepthBias',
      defaultValue: 0.02,
      doc: 'Depth bias applied when sampling the shadow map.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 0.2), Step(0.001)],
      get: (c) => c.light.shadowDepthBias,
      set: (c, v) => c.light.shadowDepthBias = v,
    ),
    ComponentField.number(
      'shadowNormalBias',
      defaultValue: 0.02,
      doc: 'Normal bias applied when sampling the shadow map.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 0.2), Step(0.001)],
      get: (c) => c.light.shadowNormalBias,
      set: (c, v) => c.light.shadowNormalBias = v,
    ),
    ComponentField.number(
      'shadowAmbientStrength',
      defaultValue: 0.0,
      doc: 'How strongly shadows darken image-based ambient lighting.',
      group: 'Shadows',
      constraints: const [Range(0, 1), SoftRange(0, 1)],
      get: (c) => c.light.shadowAmbientStrength,
      set: (c, v) => c.light.shadowAmbientStrength = v,
    ),
    ComponentField.enumString(
      'shadowFilter',
      values: DirectionalShadowFilter.values,
      defaultValue: DirectionalShadowFilter.rotatedPoisson,
      doc: 'Shadow-map sampling pattern.',
      group: 'Shadows',
      get: (c) => c.light.shadowFilter,
      set: (c, v) => c.light.shadowFilter = v,
    ),
    ComponentField.enumString(
      'shadowCasterFaces',
      values: ShadowCasterFaces.values,
      defaultValue: ShadowCasterFaces.front,
      doc: 'Caster faces rendered into the shadow map.',
      group: 'Shadows',
      get: (c) => c.light.shadowCasterFaces,
      set: (c, v) => c.light.shadowCasterFaces = v,
    ),
    // Constructor-only (DirectionalLightComponent.aimed); absent means the
    // node's rotation aims the light.
    ComponentField(
      const ComponentPropertyDef(
        'localDirection',
        ComponentPropertyKind.vec3,
        doc:
            'Fixed node-local travel direction for aimed lights; absent '
            'aims along the node\'s local -Z.',
      ),
      read: (c, _) {
        final direction = c.localDirection;
        return direction == null ? null : Vec3Value(direction);
      },
    ),
  ];

  @override
  DirectionalLightComponent create(PropertyReader props) {
    final aim = props.value('localDirection');
    final light = DirectionalLight();
    return aim is Vec3Value
        ? DirectionalLightComponent.unmarked(light, localDirection: aim.value)
        : DirectionalLightComponent.unmarked(light);
  }
}

// TODO(fscene-light-profile): scene files drop `PointLight.profile` and
// `SpotLight.profile`, and the editor inspector shows nothing for them. Save a
// profile's angles and intensities once per document, name it from each light
// that uses it, and give the inspector a field that loads an IES file.
/// Codec for [PointLightComponent].
class PointLightCodec extends DeclarativeComponentCodec<PointLightComponent> {
  @override
  String get type => 'pointLight';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'light-point',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(color: GizmoColor.bind('color')),
      // Reach sphere; zero range draws the unbounded warning.
      GizmoWireSphere(
        radius: GizmoScalar.bind('range'),
        visibility: GizmoVisibility.selected,
      ),
    ]),
  );

  @override
  List<ComponentField<PointLightComponent>> get fields => [
    ComponentField.vec3(
      'color',
      defaultValue: () => Vector3(1, 1, 1),
      doc: 'Linear RGB light color.',
      constraints: const [RgbColor()],
      get: (c) => c.light.color,
      set: (c, v) => c.light.color = v,
    ),
    ComponentField.number(
      'intensity',
      defaultValue: 1.0,
      doc: 'Light brightness (radiance at unit distance).',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.light.intensity,
      set: (c, v) => c.light.intensity = v,
    ),
    ComponentField.number(
      'range',
      defaultValue: 0.0,
      doc: 'Distance the light reaches, or 0 for infinite range.',
      constraints: const [Range.nonNegative()],
      get: (c) => c.light.range,
      set: (c, v) => c.light.range = v,
    ),
    ComponentField.number(
      'falloffExponent',
      defaultValue: 2.0,
      doc: 'Distance falloff exponent.',
      constraints: const [Range.nonNegative(), SoftRange(0, 4)],
      get: (c) => c.light.falloffExponent,
      set: (c, v) => c.light.falloffExponent = v,
    ),
    ComponentField.number(
      'radius',
      defaultValue: 0.0,
      doc: 'Emitter radius; glossy reflections widen to its size.',
      constraints: const [Range.nonNegative(), SoftRange(0, 1)],
      get: (c) => c.light.radius,
      set: (c, v) => c.light.radius = v,
    ),
    ComponentField.boolean(
      'castsShadow',
      defaultValue: false,
      doc: 'Whether this light renders shadow cube faces.',
      group: 'Shadows',
      get: (c) => c.light.castsShadow,
      set: (c, v) => c.light.castsShadow = v,
    ),
    ComponentField.boolean(
      'cacheStaticShadows',
      defaultValue: true,
      doc: 'Whether static shadow casters are cached between frames.',
      group: 'Shadows',
      get: (c) => c.light.cacheStaticShadows,
      set: (c, v) => c.light.cacheStaticShadows = v,
    ),
    ComponentField.integer(
      'shadowMapResolution',
      defaultValue: 512,
      doc:
          'Requested shadow map resolution per cube face, in texels. The '
          'shared atlas uses one tile size, so a directional or spot caster '
          'already setting it wins.',
      group: 'Shadows',
      constraints: const [IntRange(1, null), PowerOfTwo(min: 64, max: 4096)],
      get: (c) => c.light.shadowMapResolution,
      set: (c, v) => c.light.shadowMapResolution = v,
    ),
    ComponentField.number(
      'shadowNear',
      defaultValue: 0.1,
      doc: 'Near clip distance of the shadow frustum.',
      group: 'Shadows',
      constraints: const [Range.nonNegative()],
      get: (c) => c.light.shadowNear,
      set: (c, v) => c.light.shadowNear = v,
    ),
    ComponentField.number(
      'shadowDepthBias',
      defaultValue: 0.0,
      doc: 'Depth bias used by shadow sampling.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 0.1), Step(0.001)],
      get: (c) => c.light.shadowDepthBias,
      set: (c, v) => c.light.shadowDepthBias = v,
    ),
    ComponentField.number(
      'shadowNormalBias',
      defaultValue: 0.1,
      doc: 'World-space normal offset used by shadow sampling.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 1), Step(0.01)],
      get: (c) => c.light.shadowNormalBias,
      set: (c, v) => c.light.shadowNormalBias = v,
    ),
    ComponentField.number(
      'shadowSoftness',
      defaultValue: 1.0,
      doc: 'Shadow filter radius, in texels.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 8)],
      get: (c) => c.light.shadowSoftness,
      set: (c, v) => c.light.shadowSoftness = v,
    ),
    ComponentField.enumString(
      'shadowCasterFaces',
      values: ShadowCasterFaces.values,
      defaultValue: ShadowCasterFaces.front,
      doc: 'Caster faces rendered into the shadow map.',
      group: 'Shadows',
      get: (c) => c.light.shadowCasterFaces,
      set: (c, v) => c.light.shadowCasterFaces = v,
    ),
  ];

  @override
  PointLightComponent create(PropertyReader props) =>
      PointLightComponent.unmarked(PointLight());
}

/// Codec for [SpotLightComponent].
class SpotLightCodec extends DeclarativeComponentCodec<SpotLightComponent> {
  @override
  String get type => 'spotLight';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'light-spot',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(color: GizmoColor.bind('color')),
      GizmoArrow(axisBind: 'direction', length: GizmoScalar(0.8)),
      // Unranged cones draw a representative reach in the editor.
      GizmoWireCone(
        angle: GizmoScalar.bind('outerConeAngle'),
        range: GizmoScalar.bind('range'),
        axisBind: 'direction',
        visibility: GizmoVisibility.selected,
      ),
      GizmoWireCone(
        angle: GizmoScalar.bind('innerConeAngle'),
        range: GizmoScalar.bind('range'),
        axisBind: 'direction',
        visibility: GizmoVisibility.selected,
        color: GizmoColor(1, 1, 1, 0.35),
      ),
    ]),
  );

  @override
  List<ComponentField<SpotLightComponent>> get fields => [
    ComponentField.vec3(
      'direction',
      defaultValue: () => Vector3(0, -1, 0),
      doc: 'Cone aim in the node\'s local space.',
      constraints: const [Normalized()],
      get: (c) => c.light.direction,
      set: (c, v) => c.light.direction = v,
    ),
    ComponentField.vec3(
      'color',
      defaultValue: () => Vector3(1, 1, 1),
      doc: 'Linear RGB light color.',
      constraints: const [RgbColor()],
      get: (c) => c.light.color,
      set: (c, v) => c.light.color = v,
    ),
    ComponentField.number(
      'intensity',
      defaultValue: 1.0,
      doc: 'Light brightness (radiance at unit distance).',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.light.intensity,
      set: (c, v) => c.light.intensity = v,
    ),
    ComponentField.number(
      'range',
      defaultValue: 0.0,
      doc: 'Distance the light reaches, or 0 for infinite range.',
      constraints: const [Range.nonNegative()],
      get: (c) => c.light.range,
      set: (c, v) => c.light.range = v,
    ),
    ComponentField.number(
      'falloffExponent',
      defaultValue: 2.0,
      doc: 'Distance falloff exponent.',
      constraints: const [Range.nonNegative(), SoftRange(0, 4)],
      get: (c) => c.light.falloffExponent,
      set: (c, v) => c.light.falloffExponent = v,
    ),
    ComponentField.number(
      'radius',
      defaultValue: 0.0,
      doc: 'Emitter radius; glossy reflections widen to its size.',
      constraints: const [Range.nonNegative(), SoftRange(0, 1)],
      get: (c) => c.light.radius,
      set: (c, v) => c.light.radius = v,
    ),
    ComponentField.number(
      'innerConeAngle',
      defaultValue: 0.0,
      doc: 'Half-angle (radians) of the full-brightness inner cone.',
      constraints: const [Range(0, 1.5533430342749532), AngleRadians()],
      get: (c) => c.light.innerConeAngle,
      set: (c, v) => c.light.innerConeAngle = v,
    ),
    ComponentField.number(
      'outerConeAngle',
      defaultValue: 0.7853981633974483,
      doc: 'Half-angle (radians) at which the cone falls to zero.',
      constraints: const [Range(0, 1.5533430342749532), AngleRadians()],
      get: (c) => c.light.outerConeAngle,
      set: (c, v) => c.light.outerConeAngle = v,
    ),
    ComponentField.boolean(
      'castsShadow',
      defaultValue: false,
      doc: 'Whether this light renders a shadow map.',
      group: 'Shadows',
      get: (c) => c.light.castsShadow,
      set: (c, v) => c.light.castsShadow = v,
    ),
    ComponentField.boolean(
      'cacheStaticShadows',
      defaultValue: true,
      doc: 'Whether static shadow casters are cached between frames.',
      group: 'Shadows',
      get: (c) => c.light.cacheStaticShadows,
      set: (c, v) => c.light.cacheStaticShadows = v,
    ),
    ComponentField.integer(
      'shadowMapResolution',
      defaultValue: 1024,
      doc: 'Shadow map resolution, in texels.',
      group: 'Shadows',
      constraints: const [IntRange(1, null), PowerOfTwo(min: 128, max: 8192)],
      get: (c) => c.light.shadowMapResolution,
      set: (c, v) => c.light.shadowMapResolution = v,
    ),
    ComponentField.number(
      'shadowNear',
      defaultValue: 0.1,
      doc: 'Near clip distance of the shadow frustum.',
      group: 'Shadows',
      constraints: const [Range.nonNegative()],
      get: (c) => c.light.shadowNear,
      set: (c, v) => c.light.shadowNear = v,
    ),
    ComponentField.number(
      'shadowDepthBias',
      defaultValue: 0.0,
      doc: 'Depth bias used by shadow sampling.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 0.1), Step(0.001)],
      get: (c) => c.light.shadowDepthBias,
      set: (c, v) => c.light.shadowDepthBias = v,
    ),
    ComponentField.number(
      'shadowNormalBias',
      defaultValue: 0.1,
      doc: 'World-space normal offset used by shadow sampling.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 1), Step(0.01)],
      get: (c) => c.light.shadowNormalBias,
      set: (c, v) => c.light.shadowNormalBias = v,
    ),
    ComponentField.number(
      'shadowSoftness',
      defaultValue: 1.0,
      doc: 'Shadow filter radius, in texels.',
      group: 'Shadows',
      constraints: const [Range.nonNegative(), SoftRange(0, 8)],
      get: (c) => c.light.shadowSoftness,
      set: (c, v) => c.light.shadowSoftness = v,
    ),
    ComponentField.enumString(
      'shadowCasterFaces',
      values: ShadowCasterFaces.values,
      defaultValue: ShadowCasterFaces.front,
      doc: 'Caster faces rendered into the shadow map.',
      group: 'Shadows',
      get: (c) => c.light.shadowCasterFaces,
      set: (c, v) => c.light.shadowCasterFaces = v,
    ),
  ];

  @override
  SpotLightComponent create(PropertyReader props) =>
      SpotLightComponent.unmarked(SpotLight());
}

/// Codec for [CameraComponent], perspective or orthographic; the node transform
/// supplies the view. The projection is a flat set of keys selected by
/// `projection`, so documents written before orthographic existed load
/// unchanged.
class CameraCodec extends DeclarativeComponentCodec<CameraComponent> {
  @override
  String get type => 'camera';

  static const _orthographicSizeModes = [
    'height',
    'width',
    'contain',
    'cover',
    'stretch',
    'pixelsPerUnit',
  ];

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'camera',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(),
      GizmoFrustum(
        fovY: GizmoScalar.bind('fovRadiansY'),
        near: GizmoScalar.bind('near'),
        far: GizmoScalar.bind('far'),
        visibility: GizmoVisibility.selected,
        when: GizmoCondition('projection', 'perspective'),
      ),
      GizmoOrthographicVolume(
        fitBind: 'orthographicSize',
        width: GizmoScalar.bind('orthographicWidth'),
        height: GizmoScalar.bind('orthographicHeight'),
        pixelsPerUnit: GizmoScalar.bind('orthographicPixelsPerUnit'),
        zoom: GizmoScalar.bind('orthographicZoom'),
        near: GizmoScalar.bind('orthographicNear'),
        far: GizmoScalar.bind('orthographicFar'),
        offsetBind: 'orthographicOffset',
        visibility: GizmoVisibility.selected,
        when: GizmoCondition('projection', 'orthographic'),
      ),
    ]),
  );

  @override
  List<ComponentField<CameraComponent>> get fields => [
    // Constructor-only; switching models replaces the projection.
    ComponentField(
      const ComponentPropertyDef(
        'projection',
        ComponentPropertyKind.string,
        defaultValue: StringValue('perspective'),
        doc: 'The projection model.',
        options: ['perspective', 'orthographic'],
      ),
      read: (c, _) => StringValue(
        c.projection is OrthographicProjection ? 'orthographic' : 'perspective',
      ),
    ),
    ComponentField.number(
      'fovRadiansY',
      defaultValue: 45 * degrees2Radians,
      doc: 'Vertical field of view, in radians (perspective).',
      constraints: [
        Range(1 * degrees2Radians, 179 * degrees2Radians),
        const AngleRadians(),
      ],
      get: (c) => switch (c.projection) {
        PerspectiveProjection(:final fovRadiansY) => fovRadiansY,
        _ => 45 * degrees2Radians,
      },
      set: (c, v) {
        final projection = c.projection;
        if (projection is PerspectiveProjection) projection.fovRadiansY = v;
      },
    ),
    ComponentField.number(
      'near',
      defaultValue: 0.1,
      doc: 'Near clip distance (perspective).',
      constraints: const [Range(0.0001, null)],
      get: (c) => switch (c.projection) {
        PerspectiveProjection(:final near) => near,
        _ => 0.1,
      },
      set: (c, v) {
        final projection = c.projection;
        if (projection is PerspectiveProjection) projection.near = v;
      },
    ),
    ComponentField.number(
      'far',
      defaultValue: 1000.0,
      doc:
          'Far clip distance (perspective). Ignored while infiniteFar is '
          'on.',
      constraints: const [Range(0.0001, null)],
      // JSON has no infinity, so an infinite plane rides in infiniteFar.
      get: (c) => switch (c.projection) {
        PerspectiveProjection(:final far) when far.isFinite => far,
        _ => 1000.0,
      },
      set: (c, v) {
        final projection = c.projection;
        if (projection is PerspectiveProjection && projection.far.isFinite) {
          projection.far = v;
        }
      },
    ),
    ComponentField.boolean(
      'infiniteFar',
      defaultValue: false,
      doc:
          'Whether the far plane is at infinity (perspective), so nothing is '
          'ever clipped by distance.',
      get: (c) => switch (c.projection) {
        PerspectiveProjection(:final far) => far == double.infinity,
        _ => false,
      },
      set: (c, v) {
        final projection = c.projection;
        if (projection is! PerspectiveProjection) return;
        if (v) {
          projection.far = double.infinity;
        } else if (!projection.far.isFinite) {
          projection.far = 1000.0;
        }
      },
    ),
    ComponentField.number(
      'orthographicNear',
      defaultValue: 0.0,
      doc:
          'Signed near clip distance (orthographic); negative extends the '
          'volume behind the camera.',
      get: (c) => _orthographic(c)?.near ?? 0.0,
      set: (c, v) => _orthographic(c)?.near = v,
    ),
    ComponentField.number(
      'orthographicFar',
      defaultValue: 1000.0,
      doc: 'Signed far clip distance (orthographic); must exceed the near.',
      get: (c) => _orthographic(c)?.far ?? 1000.0,
      set: (c, v) => _orthographic(c)?.far = v,
    ),
    ComponentField(
      const ComponentPropertyDef(
        'orthographicSize',
        ComponentPropertyKind.string,
        defaultValue: StringValue('height'),
        doc:
            'How the orthographic volume fits the viewport: a fixed height or '
            'width, contain or cover a width and height, stretch to it, or a '
            'fixed number of logical pixels per world unit.',
        options: _orthographicSizeModes,
      ),
      read: (c, _) => StringValue(_sizeMode(_orthographic(c)?.size)),
      write: (c, v, _) {
        if (v is StringValue) _setSize(c, mode: v.value);
      },
    ),
    ComponentField.number(
      'orthographicWidth',
      defaultValue: 10.0,
      doc:
          'Visible width in world units (orthographic width, contain, cover, '
          'and stretch).',
      constraints: const [Range(0.0001, null)],
      get: (c) => _sizeExtents(_orthographic(c)?.size).$1,
      set: (c, v) => _setSize(c, width: v),
    ),
    ComponentField.number(
      'orthographicHeight',
      defaultValue: 10.0,
      doc:
          'Visible height in world units (orthographic height, contain, '
          'cover, and stretch).',
      constraints: const [Range(0.0001, null)],
      get: (c) => _sizeExtents(_orthographic(c)?.size).$2,
      set: (c, v) => _setSize(c, height: v),
    ),
    ComponentField.number(
      'orthographicPixelsPerUnit',
      defaultValue: 32.0,
      doc: 'Logical pixels per world unit (orthographic pixelsPerUnit).',
      constraints: const [Range(0.0001, null)],
      get: (c) => switch (_orthographic(c)?.size) {
        OrthographicPixelsPerUnit(:final pixelsPerUnit) => pixelsPerUnit,
        _ => 32.0,
      },
      set: (c, v) => _setSize(c, pixelsPerUnit: v),
    ),
    ComponentField.number(
      'orthographicZoom',
      defaultValue: 1.0,
      doc: 'Orthographic magnification; the visible size is divided by it.',
      constraints: const [Range(0.0001, null)],
      get: (c) => _orthographic(c)?.zoom ?? 1.0,
      set: (c, v) => _orthographic(c)?.zoom = v,
    ),
    ComponentField.vec2(
      'orthographicOffset',
      defaultValue: Vector2.zero,
      doc: 'Orthographic lens shift in world units along camera right and up.',
      get: (c) => _orthographic(c)?.offset ?? Vector2.zero(),
      set: (c, v) => _orthographic(c)?.offset = v,
    ),
    // Constructor-only; a serialized true restores this camera as the
    // scene's primary on realize.
    ComponentField(
      const ComponentPropertyDef(
        'activateOnMount',
        ComponentPropertyKind.boolean,
        defaultValue: BoolValue(false),
        doc: 'Whether this camera becomes the primary when it mounts.',
      ),
      read: (c, _) => BoolValue(c.active || c.activateOnMount),
    ),
  ];

  static OrthographicProjection? _orthographic(CameraComponent c) =>
      switch (c.projection) {
        OrthographicProjection projection => projection,
        _ => null,
      };

  static String _sizeMode(OrthographicSize? size) => switch (size) {
    OrthographicWidth() => 'width',
    OrthographicContain() => 'contain',
    OrthographicCover() => 'cover',
    OrthographicStretch() => 'stretch',
    OrthographicPixelsPerUnit() => 'pixelsPerUnit',
    OrthographicHeight() || null => 'height',
  };

  // The (width, height) an orthographic size carries. A single-axis mode
  // reports the default for the axis it does not hold.
  static (double, double) _sizeExtents(OrthographicSize? size) =>
      switch (size) {
        OrthographicHeight(:final height) => (10.0, height),
        OrthographicWidth(:final width) => (width, 10.0),
        OrthographicContain(:final width, :final height) => (width, height),
        OrthographicCover(:final width, :final height) => (width, height),
        OrthographicStretch(:final width, :final height) => (width, height),
        OrthographicPixelsPerUnit() || null => (10.0, 10.0),
      };

  static void _setSize(
    CameraComponent c, {
    String? mode,
    double? width,
    double? height,
    double? pixelsPerUnit,
  }) {
    final projection = _orthographic(c);
    if (projection == null) return;
    final (currentWidth, currentHeight) = _sizeExtents(projection.size);
    final w = width ?? currentWidth;
    final h = height ?? currentHeight;
    final ppu =
        pixelsPerUnit ??
        switch (projection.size) {
          OrthographicPixelsPerUnit(:final pixelsPerUnit) => pixelsPerUnit,
          _ => 32.0,
        };
    projection.size = switch (mode ?? _sizeMode(projection.size)) {
      'width' => OrthographicSize.width(w),
      'contain' => OrthographicSize.contain(w, h),
      'cover' => OrthographicSize.cover(w, h),
      'stretch' => OrthographicSize.stretch(w, h),
      'pixelsPerUnit' => OrthographicSize.pixelsPerUnit(ppu),
      _ => OrthographicSize.height(h),
    };
  }

  @override
  bool claims(Component component) =>
      component is CameraComponent &&
      (component.projection is PerspectiveProjection ||
          component.projection is OrthographicProjection);

  @override
  ComponentSpec? serialize(Component component, SerializeContext context) =>
      claims(component) ? super.serialize(component, context) : null;

  @override
  CameraComponent create(PropertyReader props) {
    final CameraProjection projection;
    if (props.string('projection') == 'orthographic') {
      final orthographic = OrthographicProjection(
        zoom: props.number('orthographicZoom'),
        offset: props.vec2('orthographicOffset'),
        near: props.number('orthographicNear'),
        far: props.number('orthographicFar'),
      );
      projection = orthographic;
    } else {
      projection = PerspectiveProjection(
        fovRadiansY: props.number('fovRadiansY'),
        near: props.number('near'),
        far: props.number('far'),
      );
    }
    final component = CameraComponent(
      projection: projection,
      activateOnMount: props.boolean('activateOnMount'),
    );
    if (projection is OrthographicProjection) {
      _setSize(
        component,
        mode: props.string('orthographicSize'),
        width: props.number('orthographicWidth'),
        height: props.number('orthographicHeight'),
        pixelsPerUnit: props.number('orthographicPixelsPerUnit'),
      );
    }
    return component;
  }
}

/// Codec for [MaterialsVariantsComponent] (`KHR_materials_variants`).
///
/// Spec shape:
///
/// ```text
/// variants: [String, ...]                    variant names, in order
/// selected: String                           active variant, absent = default
/// bindings: [{node: NodeRef,                 the node whose mesh is bound
///             primitive: int,                index into the mesh's primitives
///             default: ResourceRef,          the default material
///             materials: {"<variantIndex>": ResourceRef, ...}}, ...]
/// ```
///
/// The default material is serialized explicitly so a document saved while a
/// variant is selected keeps its authored defaults (the mesh's serialized
/// material is the selected one in that case); documents without a `default`
/// entry fall back to the mesh primitive's realized material. The selection
/// itself round-trips through `selected`. Bindings resolve after the whole
/// tree realizes (they reference other nodes' mesh components), through
/// [RealizeContext.afterRealize].
class MaterialsVariantsCodec extends ComponentCodec {
  @override
  String get type => 'materialsVariants';

  // TODO(materials-variants-schema): the nested bindings list is not
  // schema-described (like the mesh codec's multi-primitive form), so the
  // editor inspector cannot edit it; describe it once the schema system
  // grows nested-list support.
  @override
  List<ComponentPropertyDef> get propertySchema => const [];

  // Shares the mesh codec's resource-recovery path (origin tags, hand-built
  // re-packing) for the variant materials.
  static final MeshCodec _resourceSerializer = MeshCodec();

  @override
  bool claims(Component component) => component is MaterialsVariantsComponent;

  @override
  Component? realize(ComponentSpec spec, RealizeContext context) {
    final realizer = context.resources;
    if (realizer == null) {
      debugPrint(
        'fscene: materialsVariants component skipped (no resource realizer)',
      );
      return null;
    }
    final variants = <String>[
      for (final value in _stringList(spec.properties['variants'])) value,
    ];
    final rawBindings = spec.properties['bindings'];
    final selectedProp = spec.properties['selected'];
    final selected = selectedProp is StringValue ? selectedProp.value : null;
    final bindings = <MaterialsVariantBinding>[];
    final component = MaterialsVariantsComponent.internal(variants, bindings);
    context.afterRealize.add(() {
      final resolveNode = context.resolveNode;
      if (resolveNode == null) {
        debugPrint(
          'fscene: materialsVariants bindings unresolved (no node resolver)',
        );
        return;
      }
      if (rawBindings is ListValue) {
        for (final entry in rawBindings.values) {
          if (entry is! MapValue) continue;
          final nodeRef = entry.values['node'];
          final primitiveIndex = entry.values['primitive'];
          final materials = entry.values['materials'];
          final defaultRef = entry.values['default'];
          if (nodeRef is! NodeRefValue ||
              primitiveIndex is! IntValue ||
              materials is! MapValue) {
            continue;
          }
          final node = resolveNode(nodeRef.id);
          final mesh = node?.mesh;
          if (node == null ||
              mesh == null ||
              primitiveIndex.value < 0 ||
              primitiveIndex.value >= mesh.primitives.length) {
            debugPrint(
              'fscene: materialsVariants binding dropped (missing node or '
              'primitive ${primitiveIndex.value})',
            );
            continue;
          }
          final materialsByVariant = <int, Material>{};
          final variantIds = <LocalId>{};
          for (final mapping in materials.values.entries) {
            final variantIndex = int.tryParse(mapping.key);
            final ref = mapping.value;
            if (variantIndex == null || ref is! ResourceRefValue) continue;
            variantIds.add(ref.id);
            materialsByVariant[variantIndex] = realizer.material(ref.id);
          }
          // The serialized default keeps authored defaults stable across
          // saves and reloads made while a variant was selected; older
          // documents without one fall back to the realized mesh material.
          // An explicitly assigned mesh material (one that is neither the
          // recorded default nor any variant mapping) wins over the recorded
          // default, so assigning a material to a variants-carrying mesh is
          // not silently reverted; the binding rebases onto it. That
          // includes untagged code-assigned materials, and the id match is
          // document-aware (ids from another document's space, a
          // prefab-realized material, can collide numerically).
          final current = mesh.primitives[primitiveIndex.value].material;
          final currentOrigin = resourceOrigin(current);
          final Material defaultMaterial;
          if (defaultRef is! ResourceRefValue) {
            defaultMaterial = current;
          } else {
            final matchesRecorded =
                currentOrigin != null &&
                identical(currentOrigin.document, context.document) &&
                (currentOrigin.resourceId == defaultRef.id ||
                    variantIds.contains(currentOrigin.resourceId));
            defaultMaterial = matchesRecorded
                ? realizer.material(defaultRef.id)
                : current;
          }
          bindings.add(
            MaterialsVariantBinding(
              node: node,
              primitiveIndex: primitiveIndex.value,
              defaultMaterial: defaultMaterial,
              materialsByVariant: materialsByVariant,
            ),
          );
        }
      }
      if (selected != null && variants.contains(selected)) {
        component.select(selected);
      } else {
        // Bindings may target primitives that currently carry a stale
        // material (a reload while selected); re-apply the defaults.
        component.reapply();
      }
    });
    return component;
  }

  @override
  ComponentSpec? serialize(Component component, SerializeContext context) {
    if (component is! MaterialsVariantsComponent) return null;
    final bindings = <PropertyValue>[];
    for (final binding in component.internalBindings) {
      final nodeId = nodeFsceneId(binding.node);
      if (nodeId == null || binding.resolvePrimitive() == null) {
        debugPrint(
          'fscene: materialsVariants binding not serialized; its node was '
          'not realized from this document',
        );
        continue;
      }
      final materials = <String, PropertyValue>{};
      for (final entry in binding.materialsByVariant.entries) {
        final materialId = _resourceSerializer._serializeResource(
          entry.value,
          context,
        );
        if (materialId == null) continue;
        materials['${entry.key}'] = ResourceRefValue(materialId);
      }
      final defaultId = _resourceSerializer._serializeResource(
        binding.defaultMaterial,
        context,
      );
      bindings.add(
        MapValue({
          'node': NodeRefValue(nodeId),
          'primitive': IntValue(binding.primitiveIndex),
          if (defaultId != null) 'default': ResourceRefValue(defaultId),
          'materials': MapValue(materials),
        }),
      );
    }
    final selected = component.selected;
    return ComponentSpec(
      type,
      properties: {
        'variants': ListValue([
          for (final name in component.variants) StringValue(name),
        ]),
        if (selected != null) 'selected': StringValue(selected),
        'bindings': ListValue(bindings),
      },
    );
  }

  static List<String> _stringList(PropertyValue? value) => [
    if (value is ListValue)
      for (final entry in value.values)
        if (entry is StringValue) entry.value,
  ];
}

/// Codec for [ReflectionProbeComponent]. The captured environment is not
/// persisted; a realized probe re-captures on activation.
class ReflectionProbeCodec
    extends DeclarativeComponentCodec<ReflectionProbeComponent> {
  @override
  String get type => 'reflectionProbe';

  // Violet, distinct from the environment volume's teal.
  static const _boxColor = GizmoColor(0.71, 0.48, 0.95);
  static const _blendColor = GizmoColor(0.71, 0.48, 0.95, 0.33);

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'environment',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(color: _boxColor),
      GizmoWireBox(halfExtentsBind: 'extents', color: _boxColor),
      GizmoWireBox(
        halfExtentsBind: 'extents',
        inflate: GizmoScalar.bind('blendDistance'),
        color: _blendColor,
      ),
    ]),
  );

  @override
  List<ComponentField<ReflectionProbeComponent>> get fields => [
    ComponentField.vec3(
      'extents',
      defaultValue: () => Vector3.all(5),
      doc: 'World-space half-size of the influence and parallax box.',
      get: (c) => c.extents,
      set: (c, v) => c.extents = v,
    ),
    ComponentField.number(
      'blendDistance',
      defaultValue: 1.0,
      doc: 'Fade band outside the box, in world units.',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.blendDistance,
      set: (c, v) => c.blendDistance = v,
    ),
    ComponentField.number(
      'priority',
      defaultValue: 10.0,
      doc: 'Cross-fade order; higher applies on top.',
      get: (c) => c.priority,
      set: (c, v) => c.priority = v,
    ),
    ComponentField.number(
      'weight',
      defaultValue: 1.0,
      doc: 'Master contribution scale.',
      constraints: const [Range(0, 1)],
      get: (c) => c.weight,
      set: (c, v) => c.weight = v,
    ),
    ComponentField.integer(
      'faceResolution',
      defaultValue: 128,
      doc: 'Resolution of each captured cube face, in pixels.',
      constraints: const [IntRange(16, null)],
      get: (c) => c.faceResolution,
      set: (c, v) => c.faceResolution = v,
    ),
    ComponentField.boolean(
      'captureOnActivate',
      defaultValue: true,
      doc: 'Capture automatically before the first rendered frame.',
      get: (c) => c.captureOnActivate,
      set: (c, v) => c.captureOnActivate = v,
    ),
  ];

  @override
  ReflectionProbeComponent create(PropertyReader props) =>
      ReflectionProbeComponent.unmarked();
}

/// Codec for [RectAreaLightComponent].
class RectAreaLightCodec
    extends DeclarativeComponentCodec<RectAreaLightComponent> {
  @override
  String get type => 'rectAreaLight';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'light-area',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(color: GizmoColor.bind('color')),
      // The emitting panel: width along local X, height along local Y,
      // radiating along -Z.
      GizmoWireRect(
        width: GizmoScalar.bind('width'),
        height: GizmoScalar.bind('height'),
      ),
      GizmoArrow(length: GizmoScalar(0.6)),
      // Reach sphere; zero range draws the unbounded warning.
      GizmoWireSphere(
        radius: GizmoScalar.bind('range'),
        visibility: GizmoVisibility.selected,
      ),
    ]),
  );

  @override
  List<ComponentField<RectAreaLightComponent>> get fields => [
    ComponentField.vec3(
      'color',
      defaultValue: () => Vector3(1, 1, 1),
      doc: 'Linear RGB light color.',
      constraints: const [RgbColor()],
      get: (c) => c.light.color,
      set: (c, v) => c.light.color = v,
    ),
    ComponentField.number(
      'intensity',
      defaultValue: 1.0,
      doc: 'Emitted radiance of the panel surface.',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.light.intensity,
      set: (c, v) => c.light.intensity = v,
    ),
    ComponentField.number(
      'width',
      defaultValue: 1.0,
      doc: 'Panel width along the node local X axis.',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.light.width,
      set: (c, v) => c.light.width = v,
    ),
    ComponentField.number(
      'height',
      defaultValue: 1.0,
      doc: 'Panel height along the node local Y axis.',
      constraints: const [Range.nonNegative(), SoftRange(0, 10)],
      get: (c) => c.light.height,
      set: (c, v) => c.light.height = v,
    ),
    ComponentField.number(
      'range',
      defaultValue: 0.0,
      doc: 'Distance the light reaches, or 0 for infinite range.',
      constraints: const [Range.nonNegative()],
      get: (c) => c.light.range,
      set: (c, v) => c.light.range = v,
    ),
  ];

  @override
  RectAreaLightComponent create(PropertyReader props) =>
      RectAreaLightComponent.unmarked(RectAreaLight());
}

/// Codec for [IrradianceVolumeComponent].
class IrradianceVolumeCodec
    extends DeclarativeComponentCodec<IrradianceVolumeComponent> {
  @override
  String get type => 'irradianceVolume';

  static const _boxColor = GizmoColor(0.2, 0.8, 0.6);

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    icon: 'light',
    properties: propertySchema,
    gizmo: const GizmoSpec([
      GizmoIcon(color: _boxColor),
      GizmoWireBox(halfExtentsBind: 'extents', color: _boxColor),
    ]),
  );

  @override
  List<ComponentField<IrradianceVolumeComponent>> get fields => [
    ComponentField.vec3(
      'extents',
      defaultValue: () => Vector3.all(10),
      doc: 'World-space half-size of the irradiance volume box.',
      get: (c) => c.extents,
      set: (c, v) => c.extents = v,
    ),
    ComponentField.vec3(
      'resolution',
      defaultValue: () => Vector3(16, 8, 16),
      doc: 'Probe count along each axis.',
      get: (c) => c.resolution,
      set: (c, v) => c.resolution = v,
    ),
    ComponentField.number(
      'priority',
      defaultValue: 0.0,
      doc: 'Volume selection order; higher applies on top.',
      get: (c) => c.priority,
      set: (c, v) => c.priority = v,
    ),
  ];

  @override
  IrradianceVolumeComponent create(PropertyReader props) =>
      IrradianceVolumeComponent.unmarked();
}
