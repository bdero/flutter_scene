import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;

/// Floats in one quad record.
///
/// A record is 64 bytes, four vec4s read per instance by the canvas vertex
/// shader.
///
/// | floats | meaning |
/// | --- | --- |
/// | 0..3 | the quad's x edge (0, 1) and y edge (2, 3) in layer units |
/// | 4..7 | the origin corner (4, 5), flags (6), unused (7) |
/// | 8..11 | the uv at the origin corner (8, 9) and the opposite one (10, 11) |
/// | 12..15 | premultiplied RGBA multiplied into the texel |
///
/// Sprites, glyphs, solid rects, tiles and particles all lower to it, and
/// everything that varies per quad lives here, so tints and flips never split
/// a run.
const int kQuadRecordFloats = 16;

/// Bytes in one quad record.
const int kQuadRecordBytes = kQuadRecordFloats * 4;

/// Record flag for a solid quad, which ignores its run's texture.
const int kQuadFlagSolid = 1;

/// Record flag for a texture holding straight alpha, which the shader
/// premultiplies after sampling.
const int kQuadFlagStraightAlpha = 2;

/// Record flag for sampling the texture's mip chain rather than its base
/// level.
const int kQuadFlagMipmapped = 4;

/// How a run samples its texture. [nearest] and [linear] read only the base
/// level, as Flutter does for `FilterQuality.none` and `low`; [mipmapped]
/// filters across the mip chain, for `medium` and `high`.
enum CanvasFilter { nearest, linear, mipmapped }

/// The render state shared by consecutive records. A record whose state
/// differs from the previous one starts a new run, and each run is one
/// instanced draw.
final class CanvasRun {
  CanvasRun._();

  /// The texture sampled by the run's records, or null for solid records
  /// only.
  gpu.Texture? texture;

  CanvasFilter filter = CanvasFilter.linear;

  ui.BlendMode blendMode = ui.BlendMode.srcOver;

  /// Whether [scissorLeft] through [scissorBottom] clip the run, in layer
  /// units.
  bool hasScissor = false;
  double scissorLeft = 0;
  double scissorTop = 0;
  double scissorRight = 0;
  double scissorBottom = 0;

  /// The first record of the run.
  int start = 0;

  /// The number of records in the run.
  int count = 0;

  bool _sameState(
    gpu.Texture? texture,
    CanvasFilter filter,
    ui.BlendMode blendMode,
    bool hasScissor,
    double left,
    double top,
    double right,
    double bottom,
  ) {
    if (!identical(texture, this.texture) && texture != null) {
      // A solid run adopts the first texture that joins it, since its records
      // never sample. A textured run accepts solid records the same way.
      if (this.texture != null) return false;
    }
    if (filter != this.filter && texture != null && this.texture != null) {
      return false;
    }
    if (blendMode != this.blendMode || hasScissor != this.hasScissor) {
      return false;
    }
    if (!hasScissor) return true;
    return left == scissorLeft &&
        top == scissorTop &&
        right == scissorRight &&
        bottom == scissorBottom;
  }
}

/// A growable list of quad records in painter order, split into runs of
/// shared render state.
///
/// Storage is reused across [reset]s, so a list rebuilt every frame
/// allocates only when it grows past its largest size so far.
final class QuadRecordList {
  QuadRecordList({int initialCapacity = 256})
    : _data = Float32List(initialCapacity * kQuadRecordFloats);

  Float32List _data;
  int _length = 0;
  final List<CanvasRun> _runs = [];
  int _runCount = 0;

  /// The record storage. Only the first [length] records are meaningful.
  Float32List get data => _data;

  /// The number of records.
  int get length => _length;

  bool get isEmpty => _length == 0;

  /// The number of runs.
  int get runCount => _runCount;

  /// The run at [index], valid until the next [reset].
  CanvasRun run(int index) {
    RangeError.checkValidIndex(index, this, 'index', _runCount);
    return _runs[index];
  }

  /// Bumped on every change, so a consumer holding an upload can tell
  /// whether it is stale.
  int get version => _version;
  int _version = 0;

  /// Empties the list, keeping its storage.
  void reset() {
    _length = 0;
    for (var i = 0; i < _runCount; i++) {
      _runs[i].texture = null;
    }
    _runCount = 0;
    _version++;
  }

  /// Appends one record. Pass a null [texture] with [kQuadFlagSolid] in
  /// [flags] for a solid quad.
  ///
  /// The quad covers `origin + ax * s + ay * t` for `s` and `t` in [0, 1],
  /// with uv `(u0, v0)` at the origin corner and `(u1, v1)` opposite. The
  /// color is straight-alpha RGBA, premultiplied here.
  void add({
    required gpu.Texture? texture,
    required CanvasFilter filter,
    required ui.BlendMode blendMode,
    required bool hasScissor,
    double scissorLeft = 0,
    double scissorTop = 0,
    double scissorRight = 0,
    double scissorBottom = 0,
    required double axX,
    required double axY,
    required double ayX,
    required double ayY,
    required double originX,
    required double originY,
    required double u0,
    required double v0,
    required double u1,
    required double v1,
    required double r,
    required double g,
    required double b,
    required double a,
    int flags = 0,
  }) {
    final run = _runFor(
      texture,
      filter,
      blendMode,
      hasScissor,
      scissorLeft,
      scissorTop,
      scissorRight,
      scissorBottom,
    );
    if (_length * kQuadRecordFloats == _data.length) _grow();
    final d = _data;
    final o = _length * kQuadRecordFloats;
    d[o] = axX;
    d[o + 1] = axY;
    d[o + 2] = ayX;
    d[o + 3] = ayY;
    d[o + 4] = originX;
    d[o + 5] = originY;
    d[o + 6] = flags.toDouble();
    d[o + 7] = 0;
    d[o + 8] = u0;
    d[o + 9] = v0;
    d[o + 10] = u1;
    d[o + 11] = v1;
    d[o + 12] = r * a;
    d[o + 13] = g * a;
    d[o + 14] = b * a;
    d[o + 15] = a;
    _length++;
    run.count++;
    _version++;
  }

  CanvasRun _runFor(
    gpu.Texture? texture,
    CanvasFilter filter,
    ui.BlendMode blendMode,
    bool hasScissor,
    double left,
    double top,
    double right,
    double bottom,
  ) {
    if (_runCount > 0) {
      final last = _runs[_runCount - 1];
      if (last._sameState(
        texture,
        filter,
        blendMode,
        hasScissor,
        left,
        top,
        right,
        bottom,
      )) {
        if (last.texture == null && texture != null) {
          last
            ..texture = texture
            ..filter = filter;
        }
        return last;
      }
    }
    if (_runCount == _runs.length) _runs.add(CanvasRun._());
    final run = _runs[_runCount++]
      ..texture = texture
      ..filter = filter
      ..blendMode = blendMode
      ..hasScissor = hasScissor
      ..scissorLeft = left
      ..scissorTop = top
      ..scissorRight = right
      ..scissorBottom = bottom
      ..start = _length
      ..count = 0;
    return run;
  }

  void _grow() {
    final next = Float32List(_data.length * 2);
    next.setRange(0, _data.length, _data);
    _data = next;
  }
}
