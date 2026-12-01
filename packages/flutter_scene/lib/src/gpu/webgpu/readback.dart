part of 'webgpu_backend.dart';

/// Reads [length] bytes of [buffer] back from the GPU, from [offset].
Future<Uint8List> webGpuReadBuffer(
  DeviceBuffer buffer, {
  int offset = 0,
  required int length,
}) async {
  if (offset < 0 || (offset & 3) != 0) {
    throw ArgumentError.value(
      offset,
      'offset',
      'must be non-negative and 4-byte aligned',
    );
  }
  if (length <= 0) {
    throw ArgumentError.value(length, 'length', 'must be positive');
  }
  final source = buffer as _WebGpuDeviceBuffer;
  if (offset + length > source.sizeInBytes) {
    throw RangeError(
      'Read [$offset, ${offset + length}) exceeds buffer size '
      '${source.sizeInBytes}.',
    );
  }
  final context = source._context;
  final device = context.device.device;
  final staging = context.acquireReadbackStaging(length);
  final encoder = device.createCommandEncoder()
    ..copyBufferToBuffer(
      source.buffer,
      offset,
      staging.buffer,
      0,
      _align4(length),
    );
  context.flushPendingSubmits(trailing: encoder.finish());
  return _mapAndCopy(context, staging, length);
}

/// Reads one [mipLevel] and [slice] of [texture] back from the GPU, rows
/// packed tightly.
Future<Uint8List> webGpuReadTexture(
  Texture texture, {
  int mipLevel = 0,
  int slice = 0,
}) async {
  final source = texture as _WebGpuTexture;
  final context = source._context;
  final device = context.device.device;
  final format = source._format;
  final block = format.blockSize;
  final blocksX =
      (source._mipExtent(source.width, mipLevel) + block - 1) ~/ block;
  final blocksY =
      (source._mipExtent(source.height, mipLevel) + block - 1) ~/ block;
  final rowBytes = blocksX * format.bytesPerBlock;
  // copyTextureToBuffer needs 256-byte row pitch.
  final pitch = (rowBytes + 255) & ~255;
  final staging = context.acquireReadbackStaging(pitch * blocksY);
  final encoder = device.createCommandEncoder()
    ..copyTextureToBuffer(
      _obj({
        'texture': source.texture,
        'mipLevel': mipLevel,
        'origin': [0, 0, slice],
      }),
      _obj({
        'buffer': staging.buffer,
        'bytesPerRow': pitch,
        'rowsPerImage': blocksY,
      }),
      _arr([blocksX * block, blocksY * block, 1]),
    );
  context.flushPendingSubmits(trailing: encoder.finish());
  final padded = await _mapAndCopy(context, staging, pitch * blocksY);
  final packed = Uint8List(rowBytes * blocksY);
  for (var row = 0; row < blocksY; row++) {
    packed.setRange(row * rowBytes, (row + 1) * rowBytes, padded, row * pitch);
  }
  return packed;
}

Future<Uint8List> _mapAndCopy(
  _WebGpuContext context,
  ({GPUBuffer buffer, int size}) staging,
  int length,
) async {
  var mapped = false;
  try {
    await staging.buffer.mapAsync(1).toDart;
    mapped = true;
    final bytes = Uint8List.fromList(
      staging.buffer.getMappedRange().toDart.asUint8List(0, length),
    );
    staging.buffer.unmap();
    mapped = false;
    context.releaseReadbackStaging(staging);
    return bytes;
  } catch (_) {
    if (mapped) {
      try {
        staging.buffer.unmap();
      } catch (_) {}
    }
    staging.buffer.destroy();
    rethrow;
  }
}
