/// Build-time emitter: parsed glTF -> an `.fscene` document and its `.fsceneb`
/// binary package.
///
/// Builds a [SceneDocument] from a parsed glTF document, then packages it as
/// a `.fsceneb` container. Geometry uses the runtime importer's shared packer
/// with native coordinate baking enabled.
///
/// Pure Dart (no `dart:ui` / Flutter GPU), so it runs in the build-hook
/// isolate. Ids are derived deterministically from the binary chunk, so
/// re-importing the same asset yields an identical document.
///
/// Geometry bounds: unskinned primitives carry their rest AABB; skinned
/// primitives carry the offline-baked pose-union AABB (the union of every
/// animated pose's extent), the only sound cull bound once joints move. A
/// skinned primitive whose pose union could not be computed carries no
/// bounds, and the realizer leaves it unbounded (always visible).
library;

import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:vector_math/vector_math.dart';

import 'package:scene/scene.dart';

import '../../../geometry/interleaved_layout.dart';
import '../../../texture/basisu/basis_ktx2.dart';
import '../../../texture/block_alignment.dart';
import '../../../texture/ktx2/ktx2.dart';
import '../../../texture/ktx2_image.dart';
import '../../../texture/mipmap.dart';
import '../../texture_roles.dart';
import '../gltf/accessor.dart';
import '../gltf/animation_pointer.dart';
import '../gltf/bounds_baker.dart';
import '../gltf/instancing.dart';
import '../gltf/keyframe_values.dart';
import '../../gltf_light_units.dart';
import '../gltf/primitive_packer.dart';
import '../gltf/types.dart';
import 'physics_emitter.dart';

/// Converts a parsed glTF document (plus its binary buffer) into `.fsceneb`
/// container bytes.
Uint8List emitFsceneb(
  GltfDocument doc,
  Uint8List bufferData, {
  bool compressTextures = false,
  bool alignForCompression = false,
}) => writeFsceneb(
  buildSceneDocument(
    doc,
    bufferData,
    compressTextures: compressTextures,
    alignForCompression: alignForCompression,
  ),
);

/// Builds an `.fscene` [SceneDocument] from a parsed glTF document.
///
/// Spatial data is converted to native scene coordinates during emission.
///
/// When [compressTextures] is set, images are stored as mipped, supercompressed
/// KTX2 block payloads (`format: 'ktx2'`) instead of raw `rgba8`, shrinking the
/// container; the realizer transcodes or decodes them at load. An image that is
/// not block aligned is stored uncompressed, or resampled up to alignment when
/// [alignForCompression] is also set.
SceneDocument buildSceneDocument(
  GltfDocument doc,
  Uint8List bufferData, {
  bool compressTextures = false,
  bool alignForCompression = false,
}) {
  // The document id stays content-derived, so distinct imports get distinct
  // ids, but local ids are minted from a fixed session: a node's id then
  // depends only on its position in the glTF, not on the buffer bytes. So
  // re-importing an edited model keeps the same ids for nodes whose position is
  // unchanged, and prefab overrides keyed by those ids survive the re-import
  // (the editor's linked-asset import relies on this).
  final document = SceneDocument(
    documentId: DocumentId.generate(Random(_seedFrom(bufferData))),
    allocator: IdAllocator(session: _kImporterIdSession),
  );
  document.generator = 'flutter_scene glTF importer';

  // Pre-mint a stable id per glTF node so child/joint/animation-target
  // references resolve regardless of the build order below.
  final nodeIds = [for (var i = 0; i < doc.nodes.length; i++) document.newId()];

  // Textures, then materials (which reference textures), then mesh geometry
  // (which references materials).
  // TODO(gltf-sampler): glTF samplers are dropped here, so offline-imported
  // textures always repeat. Carry wrap and filter modes on the texture
  // resource and apply them at realize, as the runtime importer's
  // gltfSamplerOptions does.
  final textureContents = gltfTextureContents(doc);
  final textureIds = [
    for (var i = 0; i < doc.textures.length; i++)
      _buildTexture(
        document,
        doc.textures[i],
        doc,
        bufferData,
        compressTextures: compressTextures,
        alignForCompression: alignForCompression,
        content: textureContents[i],
      ),
  ];
  // A specular-glossiness material's roughness texture, built once per
  // glossiness texture and factor.
  final roughnessIds = <(int, double), LocalId?>{};
  LocalId? roughnessFor(GltfMaterialGlossiness glossiness) =>
      roughnessIds.putIfAbsent(
        (glossiness.texture.index, glossiness.factor),
        () => _buildGlossinessRoughness(
          document,
          glossiness,
          doc,
          bufferData,
          compressTextures: compressTextures,
          alignForCompression: alignForCompression,
        ),
      );
  final materialIds = [
    for (final material in doc.materials)
      _buildMaterial(document, material, textureIds, roughnessFor),
  ];

  LocalId? defaultMaterialId;
  LocalId materialFor(int? index) {
    if (index != null && index >= 0 && index < materialIds.length) {
      return materialIds[index];
    }
    return defaultMaterialId ??= document
        .addResource(
          MaterialResource(document.newId(), type: 'physicallyBased'),
        )
        .id;
  }

  // Pose-union analysis for skinned culling, plus which nodes use each mesh
  // (geometry resources are shared per mesh, so a mesh used by a skinned
  // node carries pose-union bounds rather than rest bounds).
  final poseUnions = bakeSkinnedNodeBounds(doc, bufferData);
  final skinnedUsers = <int, List<int>>{};
  final unskinnedUse = <int>{};
  for (var i = 0; i < doc.nodes.length; i++) {
    final node = doc.nodes[i];
    final mesh = renderedMesh(node);
    if (mesh == null) continue;
    // Instances draw the unskinned geometry.
    if (node.skin != null && node.instancing == null) {
      skinnedUsers.putIfAbsent(mesh, () => []).add(i);
    } else {
      unskinnedUse.add(mesh);
    }
  }

  // Geometry resources per mesh primitive, shared across the nodes that
  // reference the same mesh.
  final meshPairs = <(int, bool), List<(LocalId, LocalId)>>{};
  final collisionOnly = collisionOnlyMeshes(doc);
  for (var meshIndex = 0; meshIndex < doc.meshes.length; meshIndex++) {
    if (collisionOnly.contains(meshIndex)) continue;
    validateMorphTargetConsistency(doc.meshes[meshIndex]);
    List<(LocalId, LocalId)> buildPairs(bool skinned) {
      final pairs = <(LocalId, LocalId)>[];
      var primIndex = 0;
      final mesh = doc.meshes[meshIndex];
      for (final primitive in mesh.primitives) {
        if (primitive.mode != 4) continue; // triangles only
        final bounds = _primitiveBounds(
          primitive,
          doc,
          primIndex,
          skinnedUsers: skinned ? skinnedUsers[meshIndex] : null,
          alsoUsedUnskinned: false,
          poseUnions: poseUnions,
        );
        final geometryId = _buildGeometry(
          document,
          primitive,
          doc,
          bufferData,
          bounds: bounds,
          includeSkinning: skinned,
          morphTargetNames: mesh.targetNames,
          defaultMorphWeights: mesh.weights,
        );
        pairs.add((geometryId, materialFor(primitive.material)));
        primIndex++;
      }
      return pairs;
    }

    final hasSkinnedUsers = skinnedUsers[meshIndex]?.isNotEmpty ?? false;
    if (unskinnedUse.contains(meshIndex) || !hasSkinnedUsers) {
      meshPairs[(meshIndex, false)] = buildPairs(false);
    }
    if (hasSkinnedUsers) {
      meshPairs[(meshIndex, true)] = buildPairs(true);
    }
  }

  // Skins (joints reference nodes by id; inverse-bind matrices ride in a
  // payload chunk).
  final skinIds = [
    for (final skin in doc.skins)
      _buildSkin(document, skin, doc, bufferData, nodeIds),
  ];

  // Nodes.
  for (var i = 0; i < doc.nodes.length; i++) {
    final node = doc.nodes[i];
    final components = <ComponentSpec>[];
    final mesh = renderedMesh(node);
    if (mesh != null && mesh < doc.meshes.length) {
      final instancing = node.instancing;
      final instances = instancing == null
          ? null
          : readGltfInstanceMatrices(
              instancing,
              doc.accessors,
              doc.bufferViews,
              bufferData,
            );
      if (instances != null && instances.isNotEmpty) {
        // One payload of transforms, shared by a component per primitive.
        final payload = _floatPayload(
          document,
          instances,
          PayloadEncoding.matrices,
        );
        for (final (geometryId, materialId)
            in meshPairs[(mesh, false)] ?? const <(LocalId, LocalId)>[]) {
          components.add(
            ComponentSpec(
              'instancedMesh',
              properties: {
                'geometry': ResourceRefValue(geometryId),
                'material': ResourceRefValue(materialId),
                'instances': StringValue(payload.toToken()),
              },
            ),
          );
        }
      }
      final pairs = instances != null && instances.isNotEmpty
          ? const <(LocalId, LocalId)>[]
          : meshPairs[(mesh, node.skin != null)] ?? const [];
      if (pairs.isNotEmpty) {
        // node.weights overrides the mesh's default morph weights for this
        // instance; it rides the mesh component rather than the shared
        // geometry resource.
        components.add(_meshComponent(pairs, morphWeights: node.weights));
      }
    }
    final lightIndex = node.light;
    if (lightIndex != null &&
        lightIndex >= 0 &&
        lightIndex < doc.lights.length) {
      final component = _lightComponent(doc.lights[lightIndex]);
      if (component != null) components.add(component);
    }
    document.addNode(
      NodeSpec(
        id: nodeIds[i],
        name: resolveGltfNodeName(node.name, i),
        transform: _transform(node),
        children: [
          for (final c in node.children)
            if (c >= 0 && c < nodeIds.length) nodeIds[c],
        ],
        components: components,
        skin: (node.skin != null && node.skin! < skinIds.length)
            ? skinIds[node.skin!]
            : null,
        visible: node.visible,
      ),
    );
  }

  // Roots from the default scene.
  final sceneIndex = doc.scene ?? (doc.scenes.isNotEmpty ? 0 : -1);
  if (sceneIndex >= 0 && sceneIndex < doc.scenes.length) {
    for (final root in doc.scenes[sceneIndex].nodes) {
      if (root >= 0 && root < nodeIds.length) document.roots.add(nodeIds[root]);
    }
  }

  // TODO(ibl-fsceneb): serialize the default scene's EXT_lights_image_based
  // light (doc.imageBasedLights) as an environment component here.

  // KHR_materials_variants: attach a materialsVariants component to each
  // document root whose subtree has variant-mapped primitives. Bindings
  // reference nodes and their mesh primitive index (triangle primitives
  // only, matching the emitted mesh); the mapped materials are already in
  // the resource pool ([materialIds] covers every source material).
  if (doc.materialsVariants.isNotEmpty &&
      sceneIndex >= 0 &&
      sceneIndex < doc.scenes.length) {
    _emitMaterialsVariants(
      document,
      doc,
      sceneRoots: doc.scenes[sceneIndex].nodes,
      nodeIds: nodeIds,
      materialIds: materialIds,
    );
  }

  // Animations become clip resources (one keyframe timeline/value payload
  // per track). A player component on the first root lists them, so
  // attachment is explicit and the imported model drops in ready to play
  // (autoplay stays off).
  final clipIds = <LocalId>[];
  for (final animation in doc.animations) {
    final clipId = _buildAnimation(
      document,
      animation,
      doc,
      bufferData,
      nodeIds,
    );
    if (clipId != null) clipIds.add(clipId);
  }
  if (clipIds.isNotEmpty && document.roots.isNotEmpty) {
    document.nodes[document.roots.first]?.components.add(
      ComponentSpec(
        'animationPlayer',
        properties: {
          'clips': ListValue([for (final id in clipIds) ResourceRefValue(id)]),
        },
      ),
    );
  }

  emitPhysics(document, doc, bufferData, nodeIds);

  // `-split<N>` node-name hints split level-spanning meshes into grid-cell
  // children; running here makes the split reapply on every re-import.
  applyMeshSplitHints(document);

  return document;
}

LocalId _buildSkin(
  SceneDocument document,
  GltfSkin skin,
  GltfDocument doc,
  Uint8List bufferData,
  List<LocalId> nodeIds,
) {
  final Float32List matrices;
  if (skin.inverseBindMatrices != null) {
    final accessor = doc.accessors[skin.inverseBindMatrices!];
    matrices = readAccessorAsFloat32(accessor, doc.bufferViews, bufferData);
  } else {
    // Spec default: identity per joint, column-major.
    matrices = Float32List(skin.joints.length * 16);
    for (var i = 0; i < skin.joints.length; i++) {
      matrices[i * 16 + 0] = 1.0;
      matrices[i * 16 + 5] = 1.0;
      matrices[i * 16 + 10] = 1.0;
      matrices[i * 16 + 15] = 1.0;
    }
  }
  final payload = _floatPayload(document, matrices, PayloadEncoding.matrices);
  return document
      .addSkin(
        SkinSpec(
          document.newId(),
          joints: [
            for (final j in skin.joints)
              if (j >= 0 && j < nodeIds.length) nodeIds[j],
          ],
          inverseBindMatrices: payload,
          skeleton: (skin.skeleton != null && skin.skeleton! < nodeIds.length)
              ? nodeIds[skin.skeleton!]
              : null,
        ),
      )
      .id;
}

LocalId? _buildAnimation(
  SceneDocument document,
  GltfAnimation animation,
  GltfDocument doc,
  Uint8List bufferData,
  List<LocalId> nodeIds,
) {
  final tracks = <AnimationTrackSpec>[];
  for (final channel in animation.channels) {
    if (channel.pathTargets.isNotEmpty) {
      _buildPathTracks(
        document,
        channel,
        animation,
        doc,
        bufferData,
        nodeIds,
        tracks,
      );
      continue;
    }
    final target = channel.targetNode;
    if (target == null || target < 0 || target >= nodeIds.length) continue;
    if (channel.sampler < 0 || channel.sampler >= animation.samplers.length) {
      continue;
    }
    final property = switch (channel.targetPath) {
      'translation' => AnimationTrackProperties.translation,
      'rotation' => AnimationTrackProperties.rotation,
      'scale' => AnimationTrackProperties.scale,
      'weights' => AnimationTrackProperties.weights,
      _ => null, // unknown target paths
    };
    if (property == null) continue;

    final sampler = animation.samplers[channel.sampler];
    final inputAccessor = doc.accessors[sampler.input];
    final outputAccessor = doc.accessors[sampler.output];
    final times = readAccessorAsFloat32(
      inputAccessor,
      doc.bufferViews,
      bufferData,
    );
    final values = readAccessorAsFloat32(
      outputAccessor,
      doc.bufferViews,
      bufferData,
    );
    final interpolation = _interpolationOf(sampler);
    final cubic = interpolation == AnimationInterpolation.cubicSpline;
    // A weights sampler is a flattened (frame x target) scalar stream; its
    // per-keyframe target count is the output/input length ratio, a third of
    // it for a cubic spline.
    final componentCount = switch (property) {
      AnimationTrackProperties.rotation => 4,
      AnimationTrackProperties.weights =>
        times.isEmpty ? 0 : values.length ~/ (times.length * (cubic ? 3 : 1)),
      _ => 3,
    };
    if (componentCount == 0) continue;
    final gltf = splitGltfKeyframes(
      values,
      componentCount: componentCount,
      cubicSpline: cubic,
    );
    LocalId? payload(Float32List? floats) => floats == null
        ? null
        : _floatPayload(document, floats, PayloadEncoding.floats);

    tracks.add(
      AnimationTrackSpec(
        target: nodeIds[target],
        targetPath: resolveGltfNodeName(doc.nodes[target].name, target),
        property: property,
        data: SampledTrackData(
          timeline: _floatPayload(
            document,
            Float32List.fromList(times),
            PayloadEncoding.floats,
          ),
          keyframes: payload(gltf.values)!,
          interpolation: interpolation,
          inTangents: payload(gltf.inTangents),
          outTangents: payload(gltf.outTangents),
        ),
      ),
    );
  }
  if (tracks.isEmpty) return null;
  return document
      .addResource(
        AnimationClipResource(
          document.newId(),
          name: animation.name ?? '',
          frameRate: _sampleGrid(document, tracks),
          tracks: tracks,
        ),
      )
      .id;
}

// The frame grid the tracks' samples sit on, so a track converted to
// keyframes later lands every key on a frame. Falls back to the default
// grid when the samples fit no common rate.
FrameRate _sampleGrid(SceneDocument document, List<AnimationTrackSpec> tracks) {
  final seen = <LocalId>{};
  final times = <double>[];
  for (final track in tracks) {
    final data = track.data;
    if (data is! SampledTrackData || !seen.add(data.timeline)) continue;
    final bytes = document.payload(data.timeline)?.bytes;
    if (bytes == null) continue;
    times.addAll(
      bytes.buffer.asFloat32List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 4),
    );
  }
  return FrameRate.fitting(times) ?? FrameRate.fps60;
}

// One path track per target node of a KHR_animation_pointer channel, the
// targets sharing the timeline and keyframe payloads.
void _buildPathTracks(
  SceneDocument document,
  GltfAnimationChannel channel,
  GltfAnimation animation,
  GltfDocument doc,
  Uint8List bufferData,
  List<LocalId> nodeIds,
  List<AnimationTrackSpec> out,
) {
  if (channel.sampler < 0 || channel.sampler >= animation.samplers.length) {
    return;
  }
  final sampler = animation.samplers[channel.sampler];
  final interpolation = _interpolationOf(sampler);
  final times = readAccessorAsFloat32(
    doc.accessors[sampler.input],
    doc.bufferViews,
    bufferData,
  );
  final count = channel.pathComponentCount;
  final gltf = splitGltfKeyframes(
    readAccessorAsFloat32(
      doc.accessors[sampler.output],
      doc.bufferViews,
      bufferData,
    ),
    componentCount: count,
    cubicSpline: interpolation == AnimationInterpolation.cubicSpline,
  );
  final values = convertGltfPathKeyframes(channel, doc.lights, gltf.values);
  if (times.isEmpty || values.length != times.length * count) return;
  Float32List? convertTangents(Float32List? tangents) => tangents == null
      ? null
      : convertGltfPathTangents(channel, doc.lights, tangents, gltf.values);
  final inTangents = convertTangents(gltf.inTangents);
  final outTangents = convertTangents(gltf.outTangents);

  final timeline = _floatPayload(
    document,
    Float32List.fromList(times),
    PayloadEncoding.floats,
  );
  LocalId? payload(Float32List? floats) => floats == null
      ? null
      : _floatPayload(document, floats, PayloadEncoding.floats);
  final keyframes = payload(values)!;
  final inTangentsPayload = payload(inTangents);
  final outTangentsPayload = payload(outTangents);
  for (final target in channel.pathTargets) {
    if (target.node < 0 || target.node >= nodeIds.length) continue;
    out.add(
      AnimationTrackSpec(
        target: nodeIds[target.node],
        targetPath: resolveGltfNodeName(
          doc.nodes[target.node].name,
          target.node,
        ),
        property: AnimationTrackProperties.path(target.path),
        data: SampledTrackData(
          timeline: timeline,
          keyframes: keyframes,
          interpolation: interpolation,
          inTangents: inTangentsPayload,
          outTangents: outTangentsPayload,
        ),
      ),
    );
  }
}

AnimationInterpolation _interpolationOf(GltfAnimationSampler sampler) {
  return switch (sampler.interpolation) {
    'STEP' => AnimationInterpolation.step,
    'CUBICSPLINE' => AnimationInterpolation.cubicSpline,
    _ => AnimationInterpolation.linear,
  };
}

LocalId _floatPayload(
  SceneDocument document,
  Float32List floats,
  PayloadEncoding encoding,
) {
  final bytes = floats.buffer.asUint8List(
    floats.offsetInBytes,
    floats.lengthInBytes,
  );
  return document
      .addPayload(
        PayloadSpec(
          document.newId(),
          encoding: encoding,
          length: bytes.length,
          bytes: bytes,
        ),
      )
      .id;
}

ComponentSpec _meshComponent(
  List<(LocalId, LocalId)> pairs, {
  List<double>? morphWeights,
}) {
  final weights = morphWeights == null
      ? null
      : ListValue([for (final w in morphWeights) DoubleValue(w)]);
  if (pairs.length == 1) {
    return ComponentSpec(
      'mesh',
      properties: {
        'geometry': ResourceRefValue(pairs.first.$1),
        'material': ResourceRefValue(pairs.first.$2),
        if (weights != null) 'morphWeights': weights,
      },
    );
  }
  return ComponentSpec(
    'mesh',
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

ComponentSpec? _lightComponent(GltfPunctualLight light) {
  // The extension carries no shadow metadata, so imported lights keep shadow
  // rendering disabled unless the authored scene overrides the component.
  final properties = <String, PropertyValue>{
    'color': Vec3Value(light.color.clone()),
    'intensity': DoubleValue(gltfLightIntensity(light)),
  };
  switch (light.type) {
    case 'directional':
      properties['castsShadow'] = const BoolValue(false);
      return ComponentSpec('directionalLight', properties: properties);
    case 'point':
      properties['range'] = DoubleValue(light.range ?? 0);
      return ComponentSpec('pointLight', properties: properties);
    case 'spot':
      properties
        ..['direction'] = Vec3Value(Vector3(0, 0, -1))
        ..['range'] = DoubleValue(light.range ?? 0)
        ..['innerConeAngle'] = DoubleValue(light.innerConeAngle)
        ..['outerConeAngle'] = DoubleValue(light.outerConeAngle)
        ..['castsShadow'] = const BoolValue(false);
      return ComponentSpec('spotLight', properties: properties);
  }
  return null;
}

TransformSpec _transform(GltfNode node) {
  if (node.matrix != null) {
    return MatrixTransform(node.matrix!.clone());
  }
  return TrsTransform(
    translation: (node.translation ?? Vector3.zero()).clone(),
    rotation: (node.rotation ?? Quaternion.identity()).clone(),
    scale: (node.scale ?? Vector3(1, 1, 1)).clone(),
  );
}

LocalId _buildGeometry(
  SceneDocument document,
  GltfMeshPrimitive primitive,
  GltfDocument doc,
  Uint8List bufferData, {
  required BoundsSpec? bounds,
  required bool includeSkinning,
  List<String> morphTargetNames = const [],
  List<double> defaultMorphWeights = const [],
}) {
  final packed = packGltfPrimitive(
    primitive: primitive,
    accessors: doc.accessors,
    bufferViews: doc.bufferViews,
    bufferData: bufferData,
    includeSkinning: includeSkinning,
  );
  final morph = packed.morphTargets;
  // Unskinned geometry is stored de-interleaved (structure of arrays) so the
  // realizer uploads each attribute straight to its own GPU buffer with no
  // load-time reshuffle. Skinned geometry stays interleaved, as does morphed
  // geometry (whose realizer stashes the interleaved base for CPU blending).
  final Uint8List vertexBytes;
  final String vertexLayout;
  if (packed.isSkinned) {
    vertexBytes = packed.vertexBytes;
    vertexLayout = InterleavedLayoutAdapter.skinnedLayout;
  } else if (morph != null) {
    vertexBytes = packed.vertexBytes;
    vertexLayout = InterleavedLayoutAdapter.unskinnedInterleavedLayout;
  } else {
    vertexBytes = InterleavedLayoutAdapter.concatUnskinnedStreams(
      InterleavedLayoutAdapter.splitUnskinnedAttributes(
        ByteData.sublistView(packed.vertexBytes),
        packed.vertexCount,
      ),
    );
    vertexLayout = InterleavedLayoutAdapter.unskinnedSoaLayout;
  }
  final vertices = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: PayloadEncoding.vertexBuffer,
      layout: vertexLayout,
      length: vertexBytes.length,
      bytes: vertexBytes,
    ),
  );
  final indices = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: PayloadEncoding.indexBuffer,
      format: packed.indices32Bit ? 'uint32' : 'uint16',
      length: packed.indexBytes.length,
      bytes: packed.indexBytes,
    ),
  );
  MorphTargetsSpec? morphSpec;
  if (morph != null) {
    // Dense GPU-ready delta slabs, concatenated positions/normals/tangents.
    final sections = BytesBuilder(copy: false);
    void addSection(Float32List floats) {
      sections.add(
        floats.buffer.asUint8List(floats.offsetInBytes, floats.lengthInBytes),
      );
    }

    addSection(morph.positionDeltas);
    if (morph.normalDeltas != null) addSection(morph.normalDeltas!);
    if (morph.tangentDeltas != null) addSection(morph.tangentDeltas!);
    final deltaBytes = sections.toBytes();
    final deltas = document.addPayload(
      PayloadSpec(
        document.newId(),
        encoding: PayloadEncoding.floats,
        length: deltaBytes.length,
        bytes: deltaBytes,
      ),
    );
    morphSpec = MorphTargetsSpec(
      deltas: deltas.id,
      targetCount: morph.targetCount,
      hasNormalDeltas: morph.normalDeltas != null,
      hasTangentDeltas: morph.tangentDeltas != null,
      targetNames: morphTargetNames,
      defaultWeights: defaultMorphWeights,
    );
  }
  return document
      .addResource(
        GeometryResource(
          document.newId(),
          vertices: vertices.id,
          indices: indices.id,
          bounds: bounds,
          morphTargets: morphSpec,
        ),
      )
      .id;
}

/// Chooses the cull bounds for one shared mesh primitive.
///
/// A primitive used by skinned nodes carries the union of those nodes' baked
/// pose-union AABBs ([poseUnions], aligned with the mesh's triangle-mode
/// primitive order); when any pose union is missing, the primitive carries no
/// bounds and renders unculled. When the mesh is also referenced by an
/// unskinned node, the rest AABB is unioned in so the shared bound covers
/// both usages. Primitives without skinning attributes (or without skinned
/// users) carry the rest AABB.
BoundsSpec? _primitiveBounds(
  GltfMeshPrimitive primitive,
  GltfDocument doc,
  int primIndex, {
  required List<int>? skinnedUsers,
  required bool alsoUsedUnskinned,
  required Map<int, List<AabbBounds?>> poseUnions,
}) {
  final skinnedPrimitive =
      primitive.attributes.containsKey('JOINTS_0') &&
      primitive.attributes.containsKey('WEIGHTS_0');
  if (!skinnedPrimitive || skinnedUsers == null || skinnedUsers.isEmpty) {
    return _restBounds(primitive, doc);
  }

  final box = AabbBounds.empty();
  for (final nodeIndex in skinnedUsers) {
    final unions = poseUnions[nodeIndex];
    final union = unions != null && primIndex < unions.length
        ? unions[primIndex]
        : null;
    // No computable pose union (no joints, empty influence): leave the
    // primitive unbounded so it is never culled mid-animation.
    if (union == null || union.isEmpty) return null;
    box.expandToBounds(union);
  }
  if (alsoUsedUnskinned) {
    final rest = _restBounds(primitive, doc);
    if (rest == null) return null;
    box.includeMinMax(
      rest.min.x,
      rest.min.y,
      rest.min.z,
      rest.max.x,
      rest.max.y,
      rest.max.z,
    );
  }
  if (box.isEmpty) return null;
  return BoundsSpec(
    min: Vector3(box.minX, box.minY, box.minZ),
    max: Vector3(box.maxX, box.maxY, box.maxZ),
  );
}

BoundsSpec? _restBounds(GltfMeshPrimitive primitive, GltfDocument doc) {
  final index = primitive.attributes['POSITION'];
  if (index == null) return null;
  final accessor = doc.accessors[index];
  final min = accessor.min;
  final max = accessor.max;
  if (min != null && min.length >= 3 && max != null && max.length >= 3) {
    return BoundsSpec(
      min: Vector3(min[0], min[1], min[2]),
      max: Vector3(max[0], max[1], max[2]),
    );
  }
  // No spec-provided bounds; the realizer scans positions on upload.
  return null;
}

LocalId _buildMaterial(
  SceneDocument document,
  GltfMaterial material,
  List<LocalId?> textureIds,
  LocalId? Function(GltfMaterialGlossiness glossiness) roughnessFor,
) {
  final pbr = material.pbrMetallicRoughness;
  final base = pbr?.baseColorFactor;
  final properties = <String, PropertyValue>{
    'baseColor': ColorValue(
      _at(base, 0, 1.0),
      _at(base, 1, 1.0),
      _at(base, 2, 1.0),
      _at(base, 3, 1.0),
    ),
    'doubleSided': BoolValue(material.doubleSided),
    'alphaMode': StringValue(material.alphaMode.toLowerCase()),
    'alphaCutoff': DoubleValue(material.alphaCutoff),
  };
  _addTexture(
    properties,
    'baseColorTexture',
    pbr?.baseColorTexture,
    textureIds,
  );

  if (material.unlit) {
    return document
        .addResource(
          MaterialResource(
            document.newId(),
            type: 'unlit',
            name: material.name ?? '',
            properties: properties,
          ),
        )
        .id;
  }

  properties['metallic'] = DoubleValue(pbr?.metallicFactor ?? 0.0);
  properties['roughness'] = DoubleValue(pbr?.roughnessFactor ?? 0.5);
  properties['emissive'] = ColorValue(
    _at(material.emissiveFactor, 0, 0.0),
    _at(material.emissiveFactor, 1, 0.0),
    _at(material.emissiveFactor, 2, 0.0),
    1.0,
  );
  properties['emissiveStrength'] = DoubleValue(material.emissiveStrength);
  properties['occlusionStrength'] = DoubleValue(
    material.occlusionTexture?.strength ?? 1.0,
  );
  if (material.normalTexture?.scale != null) {
    properties['normalScale'] = DoubleValue(material.normalTexture!.scale!);
  }
  _addTexture(
    properties,
    'metallicRoughnessTexture',
    pbr?.metallicRoughnessTexture,
    textureIds,
  );
  final glossiness = material.glossiness;
  final derivedRoughness = glossiness == null ? null : roughnessFor(glossiness);
  if (glossiness != null && derivedRoughness != null) {
    // Reuses the glossiness texture's transform and coordinate set.
    _addTexture(
      properties,
      'metallicRoughnessTexture',
      GltfTextureInfo(
        index: 0,
        texCoord: glossiness.texture.texCoord,
        transform: glossiness.texture.transform,
      ),
      [derivedRoughness],
    );
  } else if (glossiness != null) {
    properties['roughness'] = DoubleValue(
      (1.0 - glossiness.factor).clamp(0.0, 1.0),
    );
  }
  _addTexture(properties, 'normalTexture', material.normalTexture, textureIds);
  _addTexture(
    properties,
    'occlusionTexture',
    material.occlusionTexture,
    textureIds,
  );
  _addTexture(
    properties,
    'emissiveTexture',
    material.emissiveTexture,
    textureIds,
  );

  final anisotropy = material.anisotropy;
  if (anisotropy != null) {
    properties['anisotropy'] = DoubleValue(anisotropy.strength);
    properties['anisotropyRotation'] = DoubleValue(anisotropy.rotation);
    _addTexture(
      properties,
      'anisotropyTexture',
      anisotropy.texture,
      textureIds,
    );
  }
  final clearcoat = material.clearcoat;
  if (clearcoat != null) {
    properties['clearcoat'] = DoubleValue(clearcoat.factor);
    properties['clearcoatRoughness'] = DoubleValue(clearcoat.roughnessFactor);
    _addTexture(properties, 'clearcoatTexture', clearcoat.texture, textureIds);
    _addTexture(
      properties,
      'clearcoatRoughnessTexture',
      clearcoat.roughnessTexture,
      textureIds,
    );
    _addTexture(
      properties,
      'clearcoatNormalTexture',
      clearcoat.normalTexture,
      textureIds,
    );
    if (clearcoat.normalTexture?.scale != null) {
      properties['clearcoatNormalScale'] = Vec2Value(
        Vector2.all(clearcoat.normalTexture!.scale!),
      );
    }
  }
  final diffuseTransmission = material.diffuseTransmission;
  if (diffuseTransmission != null) {
    properties['diffuseTransmission'] = DoubleValue(diffuseTransmission.factor);
    properties['diffuseTransmissionColor'] = _color3(
      diffuseTransmission.colorFactor,
      1.0,
    );
    _addTexture(
      properties,
      'diffuseTransmissionTexture',
      diffuseTransmission.texture,
      textureIds,
    );
    _addTexture(
      properties,
      'diffuseTransmissionColorTexture',
      diffuseTransmission.colorTexture,
      textureIds,
    );
  }
  properties['dispersion'] = DoubleValue(material.dispersion);
  properties['ior'] = DoubleValue(material.ior);
  final iridescence = material.iridescence;
  if (iridescence != null) {
    properties['iridescence'] = DoubleValue(iridescence.factor);
    properties['iridescenceIor'] = DoubleValue(iridescence.ior);
    properties['iridescenceThicknessMinimum'] = DoubleValue(
      iridescence.thicknessMinimum,
    );
    properties['iridescenceThicknessMaximum'] = DoubleValue(
      iridescence.thicknessMaximum,
    );
    _addTexture(
      properties,
      'iridescenceTexture',
      iridescence.texture,
      textureIds,
    );
    _addTexture(
      properties,
      'iridescenceThicknessTexture',
      iridescence.thicknessTexture,
      textureIds,
    );
  }
  final sheen = material.sheen;
  if (sheen != null) {
    properties['sheenColor'] = _color3(sheen.colorFactor, 1.0);
    properties['sheenRoughness'] = DoubleValue(sheen.roughnessFactor);
    _addTexture(
      properties,
      'sheenColorTexture',
      sheen.colorTexture,
      textureIds,
    );
    _addTexture(
      properties,
      'sheenRoughnessTexture',
      sheen.roughnessTexture,
      textureIds,
    );
  }
  final specular = material.specular;
  if (specular != null) {
    properties['specular'] = DoubleValue(specular.factor);
    properties['specularColor'] = _color3(specular.colorFactor, 1.0);
    _addTexture(properties, 'specularTexture', specular.texture, textureIds);
    _addTexture(
      properties,
      'specularColorTexture',
      specular.colorTexture,
      textureIds,
    );
  }
  final transmission = material.transmission;
  if (transmission != null) {
    properties['transmission'] = DoubleValue(transmission.factor);
    _addTexture(
      properties,
      'transmissionTexture',
      transmission.texture,
      textureIds,
    );
  }
  final volume = material.volume;
  if (volume != null) {
    properties['thickness'] = DoubleValue(volume.thicknessFactor);
    // The glTF default is +infinity (no attenuation), which JSON cannot
    // carry; absent means infinity on realize.
    if (volume.attenuationDistance.isFinite) {
      properties['attenuationDistance'] = DoubleValue(
        volume.attenuationDistance,
      );
    }
    properties['attenuationColor'] = _color3(volume.attenuationColor, 1.0);
    _addTexture(
      properties,
      'thicknessTexture',
      volume.thicknessTexture,
      textureIds,
    );
  }

  return document
      .addResource(
        MaterialResource(
          document.newId(),
          type: material.requiresPhysicalMaterial
              ? 'physical'
              : 'physicallyBased',
          name: material.name ?? '',
          properties: properties,
        ),
      )
      .id;
}

void _addTexture(
  Map<String, PropertyValue> properties,
  String key,
  GltfTextureInfo? info,
  List<LocalId?> textureIds,
) {
  if (info == null) return;
  if (info.index < 0 || info.index >= textureIds.length) return;
  final id = textureIds[info.index];
  if (id != null) properties[key] = ResourceRefValue(id);
  final transform = info.transform;
  final texCoord = transform?.texCoord ?? info.texCoord;
  if (transform != null || texCoord != 0) {
    properties['${key}Transform'] = MapValue({
      'offset': Vec2Value(
        Vector2(_at(transform?.offset, 0, 0.0), _at(transform?.offset, 1, 0.0)),
      ),
      'scale': Vec2Value(
        Vector2(_at(transform?.scale, 0, 1.0), _at(transform?.scale, 1, 1.0)),
      ),
      'rotation': DoubleValue(transform?.rotation ?? 0.0),
      'texCoord': IntValue(texCoord),
    });
  }
}

ColorValue _color3(List<double> values, double alpha) => ColorValue(
  _at(values, 0, 1.0),
  _at(values, 1, 1.0),
  _at(values, 2, 1.0),
  alpha,
);

LocalId? _buildTexture(
  SceneDocument document,
  GltfTexture texture,
  GltfDocument doc,
  Uint8List bufferData, {
  bool compressTextures = false,
  bool alignForCompression = false,
  TextureContent content = TextureContent.color,
}) {
  // A KTX2, AVIF or WebP image wins over the fallback source, matching the
  // runtime importer. An embedded image this importer cannot decode (it has
  // no AVIF decoder) gives way to the texture's next source.
  // TODO(avif-offline): decode AVIF here once a pure Dart decoder exists, so
  // a texture with no fallback image survives the cook.
  for (final sourceIndex in texture.imageSources) {
    if (sourceIndex < 0 || sourceIndex >= doc.images.length) continue;
    final id = _buildTextureFromImage(
      document,
      doc,
      bufferData,
      sourceIndex,
      compressTextures: compressTextures,
      alignForCompression: alignForCompression,
      content: content,
    );
    if (id != null) return id;
    sceneLog(
      'fscene: could not decode glTF image $sourceIndex '
      '(${doc.images[sourceIndex].mimeType ?? 'unknown type'})',
    );
  }
  return null;
}

LocalId? _buildTextureFromImage(
  SceneDocument document,
  GltfDocument doc,
  Uint8List bufferData,
  int sourceIndex, {
  required bool compressTextures,
  required bool alignForCompression,
  required TextureContent content,
}) {
  final image = doc.images[sourceIndex];
  if (image.bufferView != null) {
    final view = doc.bufferViews[image.bufferView!];
    final encoded = Uint8List.sublistView(
      bufferData,
      view.byteOffset,
      view.byteOffset + view.byteLength,
    );
    final decoded = _decodeSourceImage(encoded, image.mimeType, sourceIndex);
    if (decoded != null) {
      // sRGB needs no per-role handling here: the engine linearizes sRGB in
      // the fragment shaders (SRGBToLinear on the sampled base color), so
      // every texture uploads as a non-sRGB format regardless of role. The
      // role ([content]) only steers mip downsampling, which must average
      // sRGB color in linear light and renormalize normals. A linear-tagged
      // color source averages directly, as it does at runtime.
      return _storeTexture(
        document,
        decoded.image,
        compressTextures: compressTextures,
        alignForCompression: alignForCompression,
        content: content,
        mipContent: (content == TextureContent.color && !decoded.srgb)
            ? TextureContent.data
            : content,
      );
    }
  }
  if (image.uri != null) {
    // An external image, carried as an asset reference; the async realize
    // path loads it from the asset bundle by this key, so the uri must be a
    // valid bundle asset path.
    return document
        .addResource(
          TextureResource(
            document.newId(),
            asset: AssetRef(image.uri!),
            content: content.name,
          ),
        )
        .id;
  }
  return null;
}

/// Stores [rgba] as an image payload and returns the texture resource over
/// it, block compressed when [compressTextures] and its size allow.
LocalId _storeTexture(
  SceneDocument document,
  img.Image rgba, {
  required bool compressTextures,
  required bool alignForCompression,
  required TextureContent content,
  required TextureContent mipContent,
}) {
  // ASTC 4x4 (the compressed format) requires both dimensions to be a
  // multiple of the 4x4 block size; a non-aligned compressed texture is
  // rejected at GPU load and shows a placeholder. Resample those up to the
  // next multiple when asked, otherwise store them uncompressed.
  var image = rgba;
  var pixels = rgba.getBytes(order: img.ChannelOrder.rgba);
  if (compressTextures && !isBlockAligned(image.width, image.height)) {
    if (alignForCompression) {
      image = resampleToBlockAlignment(image);
      pixels = image.getBytes(order: img.ChannelOrder.rgba);
      sceneLog(
        'fscene: resampled a ${rgba.width}x${rgba.height} texture to '
        '${image.width}x${image.height} to keep it compressed',
      );
    } else {
      sceneLog(
        'fscene: texture ${rgba.width}x${rgba.height} is not a multiple '
        'of 4, storing it uncompressed. Resize it, or pass '
        'alignForCompression to resample it.',
      );
    }
  }
  final compress =
      compressTextures && isBlockAligned(image.width, image.height);
  final bytes = compress
      ? encodeImageToKtx2Bytes(
          pixels,
          image.width,
          image.height,
          generateMips: true,
          content: mipContent,
          supercompress: true,
        )
      : pixels;
  final payload = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: PayloadEncoding.image,
      format: compress ? 'ktx2' : 'rgba8',
      width: image.width,
      height: image.height,
      length: bytes.length,
      bytes: bytes,
    ),
  );
  return document
      .addResource(
        TextureResource(
          document.newId(),
          payload: payload.id,
          content: content.name,
        ),
      )
      .id;
}

/// Builds the metallic-roughness texture a specular-glossiness material
/// needs, from the alpha of its glossiness texture. Returns null when that
/// image is not embedded or cannot be decoded, which leaves the material at
/// its factor roughness.
LocalId? _buildGlossinessRoughness(
  SceneDocument document,
  GltfMaterialGlossiness glossiness,
  GltfDocument doc,
  Uint8List bufferData, {
  required bool compressTextures,
  required bool alignForCompression,
}) {
  final index = glossiness.texture.index;
  if (index < 0 || index >= doc.textures.length) return null;
  for (final sourceIndex in doc.textures[index].imageSources) {
    if (sourceIndex < 0 || sourceIndex >= doc.images.length) continue;
    final image = doc.images[sourceIndex];
    final viewIndex = image.bufferView;
    if (viewIndex == null) continue;
    final view = doc.bufferViews[viewIndex];
    final decoded = _decodeSourceImage(
      Uint8List.sublistView(
        bufferData,
        view.byteOffset,
        view.byteOffset + view.byteLength,
      ),
      image.mimeType,
      sourceIndex,
    );
    if (decoded == null) continue;
    final source = decoded.image;
    return _storeTexture(
      document,
      _rgbaImage(
        glossinessToRoughnessPixels(
          source.getBytes(order: img.ChannelOrder.rgba),
          glossiness.factor,
        ),
        source.width,
        source.height,
      ),
      compressTextures: compressTextures,
      alignForCompression: alignForCompression,
      content: TextureContent.data,
      mipContent: TextureContent.data,
    );
  }
  // TODO(spec-gloss-external): an external glossiness image is not read at
  // cook time, so its material keeps a constant roughness. Resolve it through
  // the import's resource resolver.
  sceneLog(
    'fscene: a specular-glossiness texture is not embedded, so its material '
    'keeps a constant roughness',
  );
  return null;
}

/// A source image decoded to RGBA8, with the transfer function its container
/// declared.
typedef _SourceImage = ({img.Image image, bool srgb});

/// Decodes a glTF image payload to RGBA8. KTX2 payloads (KHR_texture_basisu,
/// detected by magic bytes or mime type) go through the pure-Dart transcoder,
/// everything else through package:image. Returns null when the payload cannot
/// be decoded, which drops just this texture from the cook.
_SourceImage? _decodeSourceImage(
  Uint8List encoded,
  String? mimeType,
  int imageIndex,
) {
  if (looksLikeKtx2(encoded) || mimeType == 'image/ktx2') {
    return _decodeKtx2SourceImage(encoded, imageIndex);
  }
  final decoded = img.decodeImage(encoded);
  if (decoded == null) return null;
  return (
    image: decoded.convert(numChannels: 4, format: img.Format.uint8),
    srgb: true,
  );
}

/// Decodes a KTX2 payload's base level to RGBA8, the same bytes the runtime
/// importer transcodes. Only the base level is kept; the cooking path builds
/// its own mip chain.
_SourceImage? _decodeKtx2SourceImage(Uint8List encoded, int imageIndex) {
  try {
    final texture = readKtx2(encoded);
    if (isInternalKtx2(texture)) {
      final level = decodeKtx2Level(texture);
      return (
        image: _rgbaImage(level.rgba, level.width, level.height),
        srgb: true,
      );
    }
    final standard = decodeStandardKtx2(texture);
    final base = standard.levels.first;
    return (
      image: _rgbaImage(base.pixels, base.width, base.height),
      srgb: standard.srgb,
    );
  } catch (e) {
    sceneLog(
      'fscene: could not decode KTX2 glTF image $imageIndex ($e), '
      'dropping the texture',
    );
    return null;
  }
}

img.Image _rgbaImage(Uint8List rgba, int width, int height) =>
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );

double _at(List<double>? values, int index, double fallback) =>
    (values != null && values.length > index) ? values[index] : fallback;

// A 32-bit FNV-1a hash of [data], used to seed deterministic, content-derived
// document and session ids so re-importing the same asset is reproducible.
// Build-time only (native), so 64-bit int math is fine.
// The fixed local-id session every import uses, so node ids are positional
// (stable across content edits) rather than content-derived. Distinct imports
// are still distinguished by their content-derived document id.
const int _kImporterIdSession = 0x5ce4e5;

int _seedFrom(Uint8List data) {
  var hash = 0x811c9dc5;
  for (final byte in data) {
    hash = (hash ^ byte) & 0xffffffff;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash == 0 ? 1 : hash;
}

/// Emits `KHR_materials_variants` as `materialsVariants` components, one per
/// scene root whose subtree contains variant-mapped primitives, with each
/// component's bindings scoped to that subtree.
void _emitMaterialsVariants(
  SceneDocument document,
  GltfDocument doc, {
  required List<int> sceneRoots,
  required List<LocalId> nodeIds,
  required List<LocalId> materialIds,
}) {
  // Per glTF node, the binding specs for its variant-mapped primitives. The
  // primitive index counts emitted (triangle) primitives so it matches the
  // realized mesh's primitive order.
  final bindingsByNode = <int, List<PropertyValue>>{};
  for (var i = 0; i < doc.nodes.length; i++) {
    final meshIndex = renderedMesh(doc.nodes[i]);
    if (meshIndex == null || meshIndex < 0 || meshIndex >= doc.meshes.length) {
      continue;
    }
    // TODO(gltf-instanced-variants): an instanced node has no mesh component
    // for a binding to reach, so its variant mappings are dropped.
    if (doc.nodes[i].instancing != null) continue;
    var primIndex = 0;
    for (final primitive in doc.meshes[meshIndex].primitives) {
      if (primitive.mode != 4) continue;
      if (primitive.variantMappings.isNotEmpty) {
        final materials = <String, PropertyValue>{
          for (final entry in primitive.variantMappings.entries)
            if (entry.value >= 0 && entry.value < materialIds.length)
              '${entry.key}': ResourceRefValue(materialIds[entry.value]),
        };
        if (materials.isNotEmpty) {
          final defaultIndex = primitive.material;
          bindingsByNode
              .putIfAbsent(i, () => [])
              .add(
                MapValue({
                  'node': NodeRefValue(nodeIds[i]),
                  'primitive': IntValue(primIndex),
                  // The authored default, kept explicit so an editor save
                  // made while a variant is selected does not bake the
                  // selection in as the default.
                  if (defaultIndex != null &&
                      defaultIndex >= 0 &&
                      defaultIndex < materialIds.length)
                    'default': ResourceRefValue(materialIds[defaultIndex]),
                  'materials': MapValue(materials),
                }),
              );
        }
      }
      primIndex++;
    }
  }
  if (bindingsByNode.isEmpty) return;

  document.featuresUsed.add('materialsVariants');
  final variantNames = ListValue([
    for (final name in doc.materialsVariants) StringValue(name),
  ]);
  for (final root in sceneRoots) {
    if (root < 0 || root >= nodeIds.length) continue;
    // Collect the root's subtree (including itself) in the glTF index space.
    final subtree = <int>[root];
    final bindings = <PropertyValue>[];
    for (var i = 0; i < subtree.length; i++) {
      bindings.addAll(bindingsByNode[subtree[i]] ?? const []);
      for (final child in doc.nodes[subtree[i]].children) {
        if (child >= 0 && child < doc.nodes.length) subtree.add(child);
      }
    }
    if (bindings.isEmpty) continue;
    document.nodes[nodeIds[root]]!.components.add(
      ComponentSpec(
        'materialsVariants',
        properties: {'variants': variantNames, 'bindings': ListValue(bindings)},
      ),
    );
  }
}
