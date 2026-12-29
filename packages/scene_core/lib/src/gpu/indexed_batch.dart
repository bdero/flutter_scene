import 'dart:typed_data';

import 'api/_gpu.dart';

/// A single mesh or LOD within a shared index buffer, in index units.
typedef IndexedRange = ({int firstIndex, int indexCount});

/// Packs interleaved vertices with a common layout. Local indices are
/// rebased once so direct and indirect draws can share the same bytes,
/// including on backends without base-vertex draws.
final class IndexedGeometryBuilder {
  IndexedGeometryBuilder({required this.vertexStride}) {
    if (vertexStride <= 0 || vertexStride % 4 != 0) {
      throw ArgumentError.value(vertexStride, 'vertexStride');
    }
  }

  /// Bytes per vertex.
  final int vertexStride;
  final _vertices = BytesBuilder();
  final _indices = <int>[];
  final _ranges = <IndexedRange>[];

  /// Copies [vertices] and returns the mesh's stable range ID.
  int add(TypedData vertices, List<int> indices) {
    if (vertices.lengthInBytes == 0 ||
        vertices.lengthInBytes % vertexStride != 0 ||
        indices.isEmpty ||
        indices.length % 3 != 0) {
      throw ArgumentError('Expected whole vertices and nonempty triangles');
    }
    final vertexCount = vertices.lengthInBytes ~/ vertexStride;
    final base = _vertices.length ~/ vertexStride;
    if (base + vertexCount > 0x100000000 ||
        _indices.length + indices.length > 0xffffffff) {
      throw RangeError('Geometry exceeds uint32 addressing');
    }
    for (final index in indices) {
      RangeError.checkValueInInterval(index, 0, vertexCount - 1, 'index');
    }
    _ranges.add((firstIndex: _indices.length, indexCount: indices.length));
    _vertices.add(Uint8List.sublistView(vertices));
    for (final index in indices) {
      _indices.add(base + index);
    }
    return _ranges.length - 1;
  }

  IndexedGeometry build() {
    if (_ranges.isEmpty) throw StateError('Empty geometry');
    return IndexedGeometry._(
      _vertices.toBytes(),
      Uint32List.fromList(_indices),
      List.unmodifiable(_ranges),
    );
  }
}

final class IndexedGeometry {
  IndexedGeometry._(this.vertices, this.indices, this.ranges);
  final Uint8List vertices;
  final Uint32List indices;
  final List<IndexedRange> ranges;

  /// One uvec4 per bucket for indexed_draws.comp. Each bucket has a
  /// disjoint segment of the instance stream, even when empty.
  Uint32List drawTemplates(int instancesPerRange) {
    RangeError.checkValueInInterval(
      instancesPerRange,
      1,
      0xffffffff ~/ ranges.length,
    );
    final words = Uint32List(4 * ranges.length);
    for (final (i, range) in ranges.indexed) {
      words[i * 4] = range.indexCount;
      words[i * 4 + 1] = range.firstIndex;
      words[i * 4 + 2] = i * instancesPerRange;
      words[i * 4 + 3] = instancesPerRange;
    }
    return words;
  }

  /// Upload once. [backend] defaults to the installed device.
  GpuIndexedGeometry upload({GpuBackend? backend}) {
    final context = backend?.context ?? gpuContext;
    final host = backend?.host ?? gpuHost;
    final vertex = _upload(context, vertices);
    try {
      return GpuIndexedGeometry._(
        host,
        vertex,
        _upload(context, indices),
        ranges,
      );
    } catch (_) {
      host.releaseBuffer(vertex.buffer);
      rethrow;
    }
  }
}

BufferView _upload(GpuContext context, TypedData data) {
  final buffer = context.createDeviceBufferWithCopy(ByteData.sublistView(data));
  return BufferView(
    buffer,
    offsetInBytes: 0,
    lengthInBytes: data.lengthInBytes,
  );
}

/// Two buffers shared by every draw, with cached direct-draw subranges.
final class GpuIndexedGeometry {
  GpuIndexedGeometry._(this._host, this.vertices, this.indices, this.ranges);
  final GpuHost _host;
  final BufferView vertices, indices;
  final List<IndexedRange> ranges;
  late final _views = [
    for (final range in ranges)
      BufferView(
        indices.buffer,
        offsetInBytes: range.firstIndex * 4,
        lengthInBytes: range.indexCount * 4,
      ),
  ];

  /// Direct fallback. Bind [vertices] and the instance streams first.
  void draw(RenderPass pass, int range, {int instanceCount = 1}) {
    RangeError.checkNotNegative(instanceCount, 'instanceCount');
    final view = _views[range];
    if (instanceCount == 0) return;
    pass.bindIndexBuffer(view, .int32);
    pass.drawIndexed(ranges[range].indexCount, instanceCount: instanceCount);
  }

  void dispose() {
    _host.releaseBuffer(vertices.buffer);
    _host.releaseBuffer(indices.buffer);
  }
}

/// A dense shader-indexed table. Each material occupies one or more vec4s.
/// Bind [GpuMaterialTable.view] once as a uniform block (respect the device's
/// block size) and pass a row ID per instance or vertex.
final class MaterialTable {
  MaterialTable(this.values, {this.vectorsPerMaterial = 1}) {
    if (vectorsPerMaterial <= 0 ||
        values.isEmpty ||
        values.length % (4 * vectorsPerMaterial) != 0) {
      throw ArgumentError('Expected complete vec4 material rows');
    }
  }

  final Float32List values;
  final int vectorsPerMaterial;
  int get length => values.length ~/ (4 * vectorsPerMaterial);

  GpuMaterialTable upload({GpuBackend? backend}) => GpuMaterialTable._(
    backend?.host ?? gpuHost,
    _upload(backend?.context ?? gpuContext, values),
  );
}

final class GpuMaterialTable {
  GpuMaterialTable._(this._host, this.view);
  final GpuHost _host;
  final BufferView view;
  void dispose() => _host.releaseBuffer(view.buffer);
}
