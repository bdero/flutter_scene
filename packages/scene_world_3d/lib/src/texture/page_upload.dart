// Atlas pages kept on the CPU and copied to their textures a region at a
// time: the whole page once, then only the rects changed since.

import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/frame_transients.dart'
    show rendererSubmissions;

/// What a page of [width] by [height] texels of [bytesPerTexel] bytes
/// changed since its last upload: the whole page at first and after
/// [resend], then the rects [mark]ed since.
@internal
final class PageUpload {
  PageUpload(this.width, this.height, this.bytesPerTexel);

  /// The page's size in texels.
  final int width, height;

  /// The bytes in one texel.
  final int bytesPerTexel;

  final List<(int, int, int, int)> _rects = [];
  bool _whole = true;

  /// Marks the rect at ([x], [y]) [w] by [h] texels changed.
  void mark(int x, int y, int w, int h) {
    if (!_whole && w > 0 && h > 0) _rects.add((x, y, w, h));
  }

  /// Marks the whole page changed, as after emptying it.
  void resend() {
    _whole = true;
    _rects.clear();
  }

  /// The staging bytes the next upload takes, each region starting on four
  /// bytes.
  int get pendingBytes {
    if (_whole) return _aligned(width * height * bytesPerTexel);
    var bytes = 0;
    for (final (_, _, w, h) in _rects) {
      bytes += _aligned(w * h * bytesPerTexel);
    }
    return bytes;
  }

  static int _aligned(int bytes) => (bytes + 3) & ~3;

  /// Copies what changed in [pixels] (rows of [width] texels) into
  /// [staging] from [offset], each region's rows packed tight, and calls
  /// [copy] with where each region's bytes start in [staging], their
  /// length, and where they land on the page. Returns the offset past them.
  int stage(
    Uint8List pixels,
    Uint8List staging,
    int offset,
    void Function(int offset, int length, int x, int y, int width, int height)
    copy,
  ) {
    if (_whole) {
      final length = width * height * bytesPerTexel;
      staging.setRange(offset, offset + length, pixels);
      copy(offset, length, 0, 0, width, height);
      _whole = false;
      _rects.clear();
      return offset + _aligned(length);
    }
    for (final (x, y, w, h) in _rects) {
      final start = offset;
      final rowBytes = w * bytesPerTexel;
      for (var row = y; row < y + h; row++) {
        final from = (row * width + x) * bytesPerTexel;
        staging.setRange(offset, offset + rowBytes, pixels, from);
        offset += rowBytes;
      }
      copy(start, offset - start, x, y, w, h);
      offset = start + _aligned(offset - start);
    }
    _rects.clear();
    return offset;
  }
}

/// Copies each page's changes in [pages] (its upload, its CPU pixels and
/// its texture) to the GPU in one submission. Call before opening a render
/// pass that samples them.
@internal
void uploadPages(List<(PageUpload, Uint8List, gpu.Texture)> pages) {
  var total = 0;
  for (final (upload, _, _) in pages) {
    total += upload.pendingBytes;
  }
  if (total == 0) return;
  final staging = Uint8List(total);
  final copies = <(int, int, gpu.TextureRegion)>[];
  var offset = 0;
  for (final (upload, pixels, texture) in pages) {
    offset = upload.stage(
      pixels,
      staging,
      offset,
      (start, length, x, y, width, height) => copies.add((
        start,
        length,
        gpu.TextureRegion(texture, x: x, y: y, width: width, height: height),
      )),
    );
  }
  // Filled before the copies are encoded, since a backend may run each copy
  // as it encodes.
  final buffer =
      gpu.gpuContext.createDeviceBuffer(gpu.StorageMode.hostVisible, total)
        ..overwrite(ByteData.sublistView(staging))
        ..flush();
  final commands = gpu.gpuContext.createCommandBuffer();
  for (final (start, length, region) in copies) {
    commands.copyBufferToTexture(
      gpu.BufferView(buffer, offsetInBytes: start, lengthInBytes: length),
      region,
    );
  }
  rendererSubmissions.submit(commands);
}
