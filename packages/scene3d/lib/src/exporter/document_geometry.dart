import 'dart:typed_data';

import 'package:scene/scene.dart';

import '../geometry/interleaved_layout.dart';
import '../geometry/primitives.dart';
import '../importer/constants.dart';

/// Thrown when a document cannot be written to an interchange format.
/// {@category Assets and loading}
class SceneExportException implements Exception {
  /// Creates an exception carrying [message].
  const SceneExportException(this.message);

  /// What could not be exported, and how to fix it where there is a fix.
  final String message;

  @override
  String toString() => 'SceneExportException: $message';
}

/// The vertex and index data of one geometry resource, split into one array
/// per attribute.
class DocumentGeometry {
  DocumentGeometry({
    required this.vertexCount,
    required this.positions,
    required this.normals,
    required this.texCoords,
    required this.texCoords1,
    required this.colors,
    required this.tangents,
    required this.topology,
    this.joints,
    this.weights,
    this.indices,
    this.indices32Bit = false,
    this.morphTargets,
    this.morphDeltas,
  });

  final int vertexCount;
  final Float32List positions;
  final Float32List normals;
  final Float32List texCoords;
  final Float32List texCoords1;
  final Float32List colors;
  final Float32List tangents;

  /// Joint indices as floats, four per vertex, or null when unskinned.
  final Float32List? joints;

  /// Joint weights, four per vertex, or null when unskinned.
  final Float32List? weights;

  /// The index list, or null for a non-indexed geometry.
  final Uint32List? indices;

  /// Whether the document stores [indices] at 32 bits.
  final bool indices32Bit;

  /// The geometry's topology name, `triangle` unless stated.
  final String topology;

  final MorphTargetsSpec? morphTargets;

  /// The morph delta slabs, positions, then normals, then tangents, each
  /// `targetCount * vertexCount * 3` floats and present as [morphTargets]
  /// says.
  final Float32List? morphDeltas;
}

/// Reads [resource]'s payloads, or builds its procedural shape, into
/// per-attribute arrays.
///
/// Throws a [SceneExportException] for a geometry stored in a coordinate
/// convention older than the current format, which this reader does not
/// convert.
DocumentGeometry readDocumentGeometry(
  SceneDocument document,
  GeometryResource resource,
) {
  if (resource.legacyLeftHanded ||
      resource.legacyWinding ||
      document.formatVersion < 6) {
    throw SceneExportException(
      'Geometry ${resource.id.toToken()} is stored in a legacy coordinate '
      'convention. Import its source again, or load and save the document '
      'with the current engine, then export.',
    );
  }
  final procedural = resource.procedural;
  if (procedural != null) return _proceduralGeometry(procedural);

  final vertexId = resource.vertices;
  final payload = vertexId == null ? null : document.payload(vertexId);
  final bytes = payload?.bytes;
  if (payload == null || bytes == null) {
    throw SceneExportException(
      'Geometry ${resource.id.toToken()} has no loaded vertex payload. Read '
      'the document with its payloads before exporting.',
    );
  }
  final layout = payload.layout;
  final Float32List? interleaved;
  UnskinnedAttributeStreams? streams;
  var skinned = false;
  final int vertexCount;
  if (layout == InterleavedLayoutAdapter.unskinnedSoaLayout) {
    vertexCount = bytes.length ~/ kUnskinnedPerVertexSize;
    streams = InterleavedLayoutAdapter.sliceUnskinnedStreams(
      bytes,
      vertexCount,
    );
    interleaved = null;
  } else if (layout == InterleavedLayoutAdapter.unskinnedInterleavedLayout) {
    vertexCount = bytes.length ~/ kUnskinnedPerVertexSize;
    interleaved = _floats(bytes);
  } else if (layout == InterleavedLayoutAdapter.skinnedLayout) {
    vertexCount = bytes.length ~/ kSkinnedPerVertexSize;
    interleaved = _floats(bytes);
    skinned = true;
  } else if (layout == 'unskinned_soa') {
    vertexCount =
        bytes.length ~/ InterleavedLayoutAdapter.legacyUnskinnedVertexBytes;
    streams = InterleavedLayoutAdapter.upgradeLegacyUnskinnedSoa(
      bytes,
      vertexCount,
    );
    interleaved = null;
  } else if (layout == 'skinned') {
    vertexCount =
        bytes.length ~/ InterleavedLayoutAdapter.legacySkinnedVertexBytes;
    interleaved = _floats(
      InterleavedLayoutAdapter.upgradeLegacySkinnedInterleaved(
        ByteData.sublistView(bytes),
        vertexCount,
      ),
    );
    skinned = true;
  } else if (layout == 'unskinned' || layout == null) {
    vertexCount =
        bytes.length ~/ InterleavedLayoutAdapter.legacyUnskinnedVertexBytes;
    interleaved = _floats(
      InterleavedLayoutAdapter.upgradeLegacyUnskinnedInterleaved(
        ByteData.sublistView(bytes),
        vertexCount,
      ),
    );
  } else {
    throw SceneExportException(
      'Geometry ${resource.id.toToken()} uses unknown vertex layout '
      '"$layout".',
    );
  }

  final Float32List positions;
  final Float32List normals;
  final Float32List texCoords;
  final Float32List texCoords1;
  final Float32List colors;
  final Float32List tangents;
  Float32List? joints;
  Float32List? weights;
  if (streams != null) {
    positions = _floats(streams.position);
    normals = _floats(streams.normal);
    texCoords = _floats(streams.texCoord);
    texCoords1 = _floats(streams.texCoord1);
    colors = _floats(streams.color);
    tangents = _floats(streams.tangent);
  } else {
    final source = interleaved!;
    final stride =
        (skinned ? kSkinnedPerVertexSize : kUnskinnedPerVertexSize) ~/ 4;
    positions = Float32List(vertexCount * 3);
    normals = Float32List(vertexCount * 3);
    texCoords = Float32List(vertexCount * 2);
    texCoords1 = Float32List(vertexCount * 2);
    colors = Float32List(vertexCount * 4);
    tangents = Float32List(vertexCount * 4);
    if (skinned) {
      joints = Float32List(vertexCount * 4);
      weights = Float32List(vertexCount * 4);
    }
    for (var v = 0; v < vertexCount; v++) {
      final o = v * stride;
      for (var c = 0; c < 3; c++) {
        positions[v * 3 + c] = source[o + c];
        normals[v * 3 + c] = source[o + 3 + c];
      }
      for (var c = 0; c < 2; c++) {
        texCoords[v * 2 + c] = source[o + 6 + c];
        texCoords1[v * 2 + c] = source[o + 8 + c];
      }
      for (var c = 0; c < 4; c++) {
        colors[v * 4 + c] = source[o + 10 + c];
        tangents[v * 4 + c] = source[o + 14 + c];
      }
      if (skinned) {
        for (var c = 0; c < 4; c++) {
          joints![v * 4 + c] = source[o + 18 + c];
          weights![v * 4 + c] = source[o + 22 + c];
        }
      }
    }
  }

  Uint32List? indices;
  var indices32Bit = false;
  final indexId = resource.indices;
  if (indexId != null) {
    final indexPayload = document.payload(indexId);
    final indexBytes = indexPayload?.bytes;
    if (indexPayload == null || indexBytes == null) {
      throw SceneExportException(
        'Geometry ${resource.id.toToken()} has no loaded index payload.',
      );
    }
    indices32Bit = indexPayload.format == 'uint32';
    final data = ByteData.sublistView(indexBytes);
    final width = indices32Bit ? 4 : 2;
    indices = Uint32List(indexBytes.length ~/ width);
    for (var i = 0; i < indices.length; i++) {
      indices[i] = indices32Bit
          ? data.getUint32(i * 4, Endian.little)
          : data.getUint16(i * 2, Endian.little);
    }
  }

  final morph = resource.morphTargets;
  Float32List? deltas;
  if (morph != null) {
    final deltaBytes = document.payload(morph.deltas)?.bytes;
    if (deltaBytes == null) {
      throw SceneExportException(
        'Geometry ${resource.id.toToken()} has no loaded morph payload.',
      );
    }
    deltas = _floats(deltaBytes);
  }

  return DocumentGeometry(
    vertexCount: vertexCount,
    positions: positions,
    normals: normals,
    texCoords: texCoords,
    texCoords1: texCoords1,
    colors: colors,
    tangents: tangents,
    joints: joints,
    weights: weights,
    indices: indices,
    indices32Bit: indices32Bit,
    topology: resource.topology,
    morphTargets: morph,
    morphDeltas: deltas,
  );
}

DocumentGeometry _proceduralGeometry(ProceduralGeometry procedural) {
  final arrays = switch (procedural) {
    CuboidGeometrySpec(:final extents, :final debugColors) => buildCuboidArrays(
      extents,
      debugColors: debugColors,
    ),
    PlaneGeometrySpec(
      :final width,
      :final depth,
      :final segmentsX,
      :final segmentsZ,
    ) =>
      buildPlaneArrays(
        width: width,
        depth: depth,
        segmentsX: segmentsX,
        segmentsZ: segmentsZ,
      ),
    SphereGeometrySpec(:final radius, :final segments, :final rings) =>
      buildSphereArrays(radius: radius, segments: segments, rings: rings),
    TorusGeometrySpec(
      :final radius,
      :final tubeRadius,
      :final radialSegments,
      :final tubularSegments,
    ) =>
      buildTorusArrays(
        radius: radius,
        tubeRadius: tubeRadius,
        radialSegments: radialSegments,
        tubularSegments: tubularSegments,
      ),
    IcosphereGeometrySpec(:final radius, :final subdivisions) =>
      buildIcosphereArrays(radius: radius, subdivisions: subdivisions),
  };
  final vertexCount = arrays.positions.length ~/ 3;
  final streams = InterleavedLayoutAdapter.unskinnedAttributeStreams(
    positions: arrays.positions,
    vertexCount: vertexCount,
    normals:
        arrays.normals ??
        InterleavedLayoutAdapter.generateNormals(
          positions: arrays.positions,
          vertexCount: vertexCount,
          indices: arrays.indices,
        ),
    texCoords: arrays.texCoords,
    colors: arrays.colors,
  );
  return DocumentGeometry(
    vertexCount: vertexCount,
    positions: _floats(streams.position),
    normals: _floats(streams.normal),
    texCoords: _floats(streams.texCoord),
    texCoords1: _floats(streams.texCoord1),
    colors: _floats(streams.color),
    tangents: _floats(streams.tangent),
    indices: Uint32List.fromList(arrays.indices),
    indices32Bit: vertexCount > 0x10000,
    topology: 'triangle',
  );
}

// Little-endian float bytes as an aligned list, copied so the payload's
// offset in its container does not matter.
Float32List _floats(TypedData bytes) {
  final data = ByteData.sublistView(bytes);
  final out = Float32List(data.lengthInBytes ~/ 4);
  for (var i = 0; i < out.length; i++) {
    out[i] = data.getFloat32(i * 4, Endian.little);
  }
  return out;
}
