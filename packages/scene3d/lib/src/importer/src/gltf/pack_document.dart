import 'dart:convert';
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import '../../../workers/decode_task.dart';
import 'bounds_baker.dart';
import 'meshopt_decoder.dart';
import 'parser.dart';
import 'primitive_packer.dart';
import 'types.dart';

/// A mesh primitive packed for a node without a skin and for one with.
/// The two are the same object when the primitive packs one way only.
typedef PackedPrimitiveVariants = ({
  PackedPrimitive unskinned,
  PackedPrimitive skinned,
});

/// Every mesh of a document packed into the engine's vertex layout.
class PackedGltfDocument {
  PackedGltfDocument({required this.primitives, required this.skinnedBounds});

  /// Indexed `[mesh][primitive]`, null for a primitive that is not a
  /// triangle list.
  final List<List<PackedPrimitiveVariants?>> primitives;

  /// The pose bounds of each skinned node's triangle primitives, by node
  /// index, in the node's space.
  final Map<int, List<Aabb3?>> skinnedBounds;
}

/// The pose bounds of each skinned node's triangle primitives, keyed by glTF
/// node index, in the node's space (see [bakeSkinnedNodeBounds]).
Map<int, List<Aabb3?>> skinnedPoseBounds(
  GltfDocument doc,
  Uint8List bufferData,
) => {
  for (final MapEntry(key: node, value: boxes) in bakeSkinnedNodeBounds(
    doc,
    bufferData,
  ).entries)
    node: [
      for (final box in boxes)
        box == null
            ? null
            : Aabb3.minMax(
                Vector3(box.minX, box.minY, box.minZ),
                Vector3(box.maxX, box.maxY, box.maxZ),
              ),
    ],
};

/// Packs every triangle primitive of [doc], decoding Draco data on the way,
/// and bakes the pose bounds of its skinned nodes.
///
/// Pure data work with no GPU, which is what lets it run off the main
/// thread. [doc]'s meshopt views must already be decoded.
PackedGltfDocument packGltfDocument(GltfDocument doc, Uint8List bufferData) {
  final skinnedMeshes = <int>{};
  final unskinnedMeshes = <int>{};
  for (final node in doc.nodes) {
    final mesh = node.mesh;
    if (mesh == null) continue;
    final unskinned = node.skin == null || node.instancing != null;
    (unskinned ? unskinnedMeshes : skinnedMeshes).add(mesh);
  }

  PackedPrimitiveVariants pack(int meshIndex, GltfMeshPrimitive primitive) {
    PackedPrimitive run(bool includeSkinning) => packGltfPrimitive(
      primitive: primitive,
      accessors: doc.accessors,
      bufferViews: doc.bufferViews,
      bufferData: bufferData,
      includeSkinning: includeSkinning,
    );
    final carriesSkinning =
        primitive.attributes.containsKey('JOINTS_0') &&
        primitive.attributes.containsKey('WEIGHTS_0');
    if (carriesSkinning && skinnedMeshes.contains(meshIndex)) {
      final skinned = run(true);
      if (!unskinnedMeshes.contains(meshIndex)) {
        return (unskinned: skinned, skinned: skinned);
      }
      return (unskinned: run(false), skinned: skinned);
    }
    final unskinned = run(false);
    return (unskinned: unskinned, skinned: unskinned);
  }

  for (final mesh in doc.meshes) {
    validateMorphTargetConsistency(mesh);
  }
  return PackedGltfDocument(
    primitives: [
      for (var meshIndex = 0; meshIndex < doc.meshes.length; meshIndex++)
        [
          for (final p in doc.meshes[meshIndex].primitives)
            if (p.mode != 4) null else pack(meshIndex, p),
        ],
    ],
    skinnedBounds: skinnedPoseBounds(doc, bufferData),
  );
}

/// What [GltfPackTask] is given, a document as it is stored.
typedef GltfPackRequest = ({
  /// The document's JSON, UTF-8 encoded.
  Uint8List json,

  /// The one buffer its views read from.
  Uint8List bufferData,
});

/// What [GltfPackTask] returns.
typedef GltfPackResult = ({
  PackedGltfDocument packed,

  /// The buffer with meshopt views decoded and appended, and those views'
  /// new places in it, or null when the document compressed nothing.
  ({Uint8List bufferData, List<GltfBufferView> bufferViews})? decoded,
});

/// Parses a document, decodes its meshopt and Draco data and packs its
/// meshes, the whole of an import's pure data work in one step.
///
/// It starts from the stored JSON and not from a parsed document, since a
/// worker is handed bytes, and parsing there costs the main thread nothing.
class GltfPackTask extends DecodeTask<GltfPackRequest, GltfPackResult> {
  const GltfPackTask();

  @override
  String get name => 'gltfPack';

  @override
  GltfPackResult run(GltfPackRequest message) {
    final parsed = parseGltfJson(
      jsonDecode(utf8.decode(message.json)) as Map<String, Object?>,
    );
    final gltf = decodeMeshoptBufferViews(parsed, message.bufferData);
    final changed = !identical(gltf.bufferData, message.bufferData);
    return (
      packed: packGltfDocument(gltf.doc, gltf.bufferData),
      decoded: changed
          ? (bufferData: gltf.bufferData, bufferViews: gltf.doc.bufferViews)
          : null,
    );
  }

  @override
  Object? encodeMessage(GltfPackRequest message) => {
    'json': tightBytes(message.json),
    'buffer': tightBytes(message.bufferData),
  };

  @override
  GltfPackRequest decodeMessage(Object? wire) {
    final map = wire as Map<String, Object?>;
    return (json: wireBytes(map['json']), bufferData: wireBytes(map['buffer']));
  }

  @override
  Object? encodeResult(GltfPackResult result) {
    // A primitive that packs one way is sent once and named twice.
    final unique = <PackedPrimitive>[];
    final indexOf = Map<PackedPrimitive, int>.identity();
    int index(PackedPrimitive primitive) => indexOf.putIfAbsent(primitive, () {
      unique.add(primitive);
      return unique.length - 1;
    });
    final meshes = [
      for (final mesh in result.packed.primitives)
        [
          for (final variants in mesh)
            variants == null
                ? null
                : [index(variants.unskinned), index(variants.skinned)],
        ],
    ];
    final decoded = result.decoded;
    return {
      'meshes': meshes,
      'primitives': [for (final primitive in unique) _encode(primitive)],
      'bounds': {
        for (final entry in result.packed.skinnedBounds.entries)
          '${entry.key}': [
            for (final box in entry.value)
              box == null
                  ? null
                  : Float32List.fromList([
                      ...box.min.storage,
                      ...box.max.storage,
                    ]),
          ],
      },
      if (decoded != null) ...{
        'buffer': decoded.bufferData,
        'views': [
          for (final view in decoded.bufferViews)
            [view.byteOffset, view.byteLength, view.byteStride ?? -1],
        ],
      },
    };
  }

  @override
  GltfPackResult decodeResult(Object? wire) {
    final map = wire as Map<String, Object?>;
    final unique = [
      for (final primitive in map['primitives'] as List) _decode(primitive),
    ];
    final views = map['views'] as List?;
    return (
      packed: PackedGltfDocument(
        primitives: [
          for (final mesh in map['meshes'] as List)
            [
              for (final variants in mesh as List)
                variants == null
                    ? null
                    : (
                        unskinned: unique[wireInt((variants as List)[0])],
                        skinned: unique[wireInt(variants[1])],
                      ),
            ],
        ],
        skinnedBounds: {
          for (final entry in (map['bounds'] as Map<String, Object?>).entries)
            int.parse(entry.key): [
              for (final box in entry.value as List)
                box == null ? null : _box(wireFloats(box)),
            ],
        },
      ),
      decoded: views == null
          ? null
          : (
              bufferData: wireBytes(map['buffer']),
              bufferViews: [
                for (final view in views)
                  GltfBufferView(
                    buffer: 0,
                    byteOffset: wireInt((view as List)[0]),
                    byteLength: wireInt(view[1]),
                    byteStride: wireInt(view[2]) < 0 ? null : wireInt(view[2]),
                  ),
              ],
            ),
    );
  }

  static Aabb3 _box(Float32List values) => Aabb3.minMax(
    Vector3(values[0], values[1], values[2]),
    Vector3(values[3], values[4], values[5]),
  );

  static Object? _encode(PackedPrimitive primitive) {
    final morph = primitive.morphTargets;
    return {
      'vertices': primitive.vertexBytes,
      'vertexCount': primitive.vertexCount,
      'indices': primitive.indexBytes,
      'indexCount': primitive.indexCount,
      'indices32': primitive.indices32Bit,
      'skinned': primitive.isSkinned,
      if (morph != null)
        'morph': {
          'targets': morph.targetCount,
          'vertexCount': morph.vertexCount,
          'positions': morph.positionDeltas,
          'normals': morph.normalDeltas,
          'tangents': morph.tangentDeltas,
        },
    };
  }

  static PackedPrimitive _decode(Object? wire) {
    final map = wire as Map<String, Object?>;
    final morph = map['morph'] as Map<String, Object?>?;
    return PackedPrimitive(
      vertexBytes: wireBytes(map['vertices']),
      vertexCount: wireInt(map['vertexCount']),
      indexBytes: wireBytes(map['indices']),
      indexCount: wireInt(map['indexCount']),
      indices32Bit: map['indices32'] as bool,
      isSkinned: map['skinned'] as bool,
      morphTargets: morph == null
          ? null
          : PackedMorphTargets(
              targetCount: wireInt(morph['targets']),
              vertexCount: wireInt(morph['vertexCount']),
              positionDeltas: wireFloats(morph['positions']),
              normalDeltas: morph['normals'] == null
                  ? null
                  : wireFloats(morph['normals']),
              tangentDeltas: morph['tangents'] == null
                  ? null
                  : wireFloats(morph['tangents']),
            ),
    );
  }
}
