import 'dart:math' as math;
import 'dart:typed_data';

import '../font/font_data.dart';
import '../font/font_face.dart';
import 'glyph_painter.dart';

typedef _Extents = ({
  double xBearing,
  double yBearing,
  double width,
  double height,
});

/// Reads the OpenType sbix, CBLC and CBDT bitmap tables.
final class BitmapTables {
  /// Reads bitmap table directories for [face].
  BitmapTables(this.face);

  /// The face whose bitmap tables are read.
  final FontFace face;

  late final FontBytes? _sbix = _table('sbix');
  late final FontBytes? _cblc = _table('CBLC');
  late final FontBytes? _cbdt = _table('CBDT');
  late final List<_SbixStrike> _sbixStrikes = _readSbix();
  late final List<_CbdtStrike> _cbdtStrikes = _readCblc();
  final Float32List _float = Float32List(1);

  FontBytes? _table(String tag) {
    final bytes = face.tableBytes(tag);
    return bytes == null ? null : FontBytes(bytes);
  }

  double _f32(double value) => (_float[0] = value, _float[0]).$2;

  _Extents _scale(_Extents extents, int ppemX, int ppemY) {
    final scaleX = _f32(face.unitsPerEm / ppemX);
    final scaleY = _f32(face.unitsPerEm / ppemY);
    double scaled(double value, double scale) =>
        _f32(_f32(value * scale) + 0.5).floorToDouble();
    return (
      xBearing: scaled(extents.xBearing, scaleX),
      yBearing: scaled(extents.yBearing, scaleY),
      width: scaled(extents.width, scaleX),
      height: scaled(extents.height, scaleY),
    );
  }

  /// Whether a PNG image for [glyph] occurs in any bitmap strike.
  bool hasGlyph(int glyph) {
    if (glyph < 0 || glyph >= face.glyphCount) return false;
    for (final strike in _sbixStrikes) {
      if (_sbixGlyph(strike, glyph) != null) return true;
    }
    for (final strike in _cbdtStrikes) {
      if (_cbdtGlyph(strike, glyph) != null) return true;
    }
    return false;
  }

  /// The selected sbix PNG with its pixel dimensions and scaled extents.
  GlyphImage? sbixImage(int glyph, int ppem) {
    if (glyph < 0 || glyph >= face.glyphCount) return null;
    final strike = _choose(_sbixStrikes, ppem, (s) => s.ppem);
    if (strike == null) return null;
    final image = _sbixGlyph(strike, glyph);
    if (image == null) return null;
    return GlyphImage(
      format: 'png ',
      width: image.width,
      height: image.height,
      bytes: image.bytes,
      slant: 0,
      extents: _scale(image.extents, strike.ppem, strike.ppem),
    );
  }

  /// The selected CBDT PNG in the paint stream's supported formats.
  GlyphImage? cbdtImage(int glyph, int ppem) {
    if (glyph < 0 || glyph >= face.glyphCount) return null;
    final strike = _choose(
      _cbdtStrikes,
      ppem,
      (s) => math.max(s.ppemX, s.ppemY),
    );
    if (strike == null) return null;
    final index = strike.indexOf(glyph);
    if (index == null || (index.format != 1 && index.format != 3)) {
      return null;
    }
    // The paint stream requires metrics in the image record.
    if (index.imageFormat != 17 && index.imageFormat != 18) return null;
    final image = _cbdtGlyph(strike, glyph);
    if (image == null) return null;
    final sbix = sbixImage(glyph, ppem);
    return GlyphImage(
      format: 'png ',
      width: image.width,
      height: image.height,
      bytes: image.bytes,
      slant: 0,
      extents:
          sbix?.extents ?? _scale(image.extents, strike.ppemX, strike.ppemY),
    );
  }

  List<_SbixStrike> _readSbix() {
    final data = _sbix;
    if (data == null) return const [];
    try {
      data.check(0, 8);
      if (data.u16(0) < 1) return const [];
      final count = data.u32(4);
      data.check(8, count * 4);
      final strikes = <_SbixStrike>[];
      for (var i = 0; i < count; i++) {
        final offset = data.u32(8 + i * 4);
        if (offset == 0) {
          strikes.add(const _SbixStrike(0, 0));
          continue;
        }
        try {
          data.check(offset, 4 + (face.glyphCount + 1) * 4);
          strikes.add(_SbixStrike(offset, data.u16(offset)));
        } on FontFormatException {
          strikes.add(const _SbixStrike(0, 0));
        }
      }
      return strikes;
    } on FontFormatException {
      return const [];
    }
  }

  _Bitmap? _sbixGlyph(_SbixStrike strike, int glyph) {
    if (strike.ppem == 0) return null;
    final data = _sbix!;
    for (var retry = 0; retry <= 8; retry++) {
      if (glyph >= face.glyphCount) return null;
      final array = strike.offset + 4 + glyph * 4;
      final start = data.u32(array), end = data.u32(array + 4);
      if (end <= start || end - start <= 8) return null;
      if (end > data.length - strike.offset) return null;
      final record = data.sub(strike.offset + start, end - start);
      if (record.u32(4) == tagOf('dupe')) {
        if (record.length < 10) return null;
        glyph = record.u16(8);
        continue;
      }
      if (record.u32(4) != tagOf('png ')) return null;
      final png = record.from(8);
      // OpenType sbix, PNG IHDR dimensions. A short header has zero bounds.
      final width = png.length < 29 ? 0 : png.u32(16);
      final height = png.length < 29 ? 0 : png.u32(20);
      if (width >= 65536 || height >= 65536) return null;
      return _Bitmap(width, height, Uint8List.sublistView(png.data), (
        xBearing: record.i16(0).toDouble(),
        yBearing: (height + record.i16(2)).toDouble(),
        width: width.toDouble(),
        height: -height.toDouble(),
      ));
    }
    return null;
  }

  List<_CbdtStrike> _readCblc() {
    final data = _cblc, images = _cbdt;
    if (data == null || images == null) return const [];
    try {
      data.check(0, 8);
      images.check(0, 4);
      if ((data.u16(0) != 2 && data.u16(0) != 3) ||
          (images.u16(0) != 2 && images.u16(0) != 3)) {
        return const [];
      }
      final count = data.u32(4);
      data.check(8, count * 48);
      final strikes = <_CbdtStrike>[];
      for (var i = 0; i < count; i++) {
        final offset = 8 + i * 48;
        final base = data.u32(offset);
        final indexCount = data.u32(offset + 8);
        final indices = <_CbdtIndex>[];
        try {
          data.check(base, indexCount * 8);
          for (var j = 0; j < indexCount; j++) {
            final entry = base + j * 8;
            final first = data.u16(entry), last = data.u16(entry + 2);
            if (first > last) {
              throw const FontFormatException('invalid bitmap glyph range');
            }
            final relativeOffset = data.u32(entry + 4);
            if (relativeOffset == 0) continue;
            try {
              final subtable = base + relativeOffset;
              data.check(subtable, 8);
              final format = data.u16(subtable);
              final glyphCount = last - first + 1;
              _Extents? metrics;
              var entryCount = glyphCount;
              switch (format) {
                case 1:
                  data.check(subtable + 8, (glyphCount + 1) * 4);
                case 2:
                  data.check(subtable, 20);
                  metrics = _metrics(data, subtable + 12);
                case 3:
                  data.check(subtable + 8, (glyphCount + 1) * 2);
                case 4:
                  entryCount = data.u32(subtable + 8);
                  data.check(subtable + 12, (entryCount + 1) * 4);
                case 5:
                  data.check(subtable, 24);
                  metrics = _metrics(data, subtable + 12);
                  entryCount = data.u32(subtable + 20);
                  data.check(subtable + 24, entryCount * 2);
              }
              indices.add(
                _CbdtIndex(
                  first,
                  last,
                  subtable,
                  format,
                  data.u16(subtable + 2),
                  data.u32(subtable + 4),
                  entryCount,
                  metrics,
                ),
              );
            } on FontFormatException {
              // Invalid offset targets are absent.
            }
          }
        } on FontFormatException {
          indices.clear();
        }
        strikes.add(
          _CbdtStrike(data.u8(offset + 44), data.u8(offset + 45), indices),
        );
      }
      return strikes;
    } on FontFormatException {
      return const [];
    }
  }

  _Bitmap? _cbdtGlyph(_CbdtStrike strike, int glyph) {
    if (strike.ppemX == 0 || strike.ppemY == 0) return null;
    final index = strike.indexOf(glyph);
    if (index == null) return null;
    final location = index.location(_cblc!, glyph);
    if (location == null) return null;
    final images = _cbdt!;
    final (offset, length) = location;
    if (offset > images.length || length > images.length - offset) {
      return null;
    }
    final header = switch (index.imageFormat) {
      17 => 9,
      18 => 12,
      19 => 4,
      _ => 0,
    };
    if (header == 0 || length < header) return null;
    final metrics = index.imageFormat == 19
        ? index.metrics
        : _metrics(images, offset);
    if (metrics == null) return null;
    final imageLength = images.u32(offset + header - 4);
    final pngOffset = offset + header;
    final pngLength = math.min(imageLength, images.length - pngOffset);
    if (pngLength == 0) return null;
    final png = images.sub(pngOffset, pngLength);
    return _Bitmap(
      metrics.width.toInt(),
      -metrics.height.toInt(),
      Uint8List.sublistView(png.data),
      metrics,
    );
  }

  static _Extents _metrics(FontBytes data, int offset) => (
    xBearing: data.i8(offset + 2).toDouble(),
    yBearing: data.i8(offset + 3).toDouble(),
    width: data.u8(offset + 1).toDouble(),
    height: -data.u8(offset).toDouble(),
  );

  static T? _choose<T>(List<T> strikes, int ppem, int Function(T) size) {
    if (strikes.isEmpty) return null;
    final requested = ppem == 0 ? 1073741824 : ppem;
    var best = strikes.first;
    var bestPpem = size(best);
    for (var i = 1; i < strikes.length; i++) {
      final candidate = strikes[i];
      final candidatePpem = size(candidate);
      if ((requested <= candidatePpem && candidatePpem < bestPpem) ||
          (requested > bestPpem && candidatePpem > bestPpem)) {
        best = candidate;
        bestPpem = candidatePpem;
      }
    }
    return best;
  }
}

final class _Bitmap {
  const _Bitmap(this.width, this.height, this.bytes, this.extents);

  final int width, height;
  final Uint8List bytes;
  final _Extents extents;
}

final class _SbixStrike {
  const _SbixStrike(this.offset, this.ppem);

  final int offset, ppem;
}

final class _CbdtStrike {
  const _CbdtStrike(this.ppemX, this.ppemY, this.indices);

  final int ppemX, ppemY;
  final List<_CbdtIndex> indices;

  _CbdtIndex? indexOf(int glyph) {
    for (final index in indices) {
      if (glyph >= index.first && glyph <= index.last) return index;
    }
    return null;
  }
}

final class _CbdtIndex {
  const _CbdtIndex(
    this.first,
    this.last,
    this.offset,
    this.format,
    this.imageFormat,
    this.imageOffset,
    this.count,
    this.metrics,
  );

  final int first, last, offset, format, imageFormat, imageOffset, count;
  final _Extents? metrics;

  // OpenType CBLC, index subtable formats 1 through 5.
  (int, int)? location(FontBytes data, int glyph) {
    var item = glyph - first;
    int start, end;
    switch (format) {
      case 1:
        start = data.u32(offset + 8 + item * 4);
        end = data.u32(offset + 12 + item * 4);
      case 2:
        final size = data.u32(offset + 8);
        start = size * item;
        end = start + size;
      case 3:
        start = data.u16(offset + 8 + item * 2);
        end = data.u16(offset + 10 + item * 2);
      case 4:
        item = -1;
        for (var i = 0; i < count; i++) {
          if (data.u16(offset + 12 + i * 4) == glyph) {
            item = i;
            break;
          }
        }
        if (item < 0) return null;
        start = data.u16(offset + 14 + item * 4);
        end = data.u16(offset + 18 + item * 4);
      case 5:
        item = -1;
        for (var i = 0; i < count; i++) {
          if (data.u16(offset + 24 + i * 2) == glyph) {
            item = i;
            break;
          }
        }
        if (item < 0) return null;
        final size = data.u32(offset + 8);
        start = size * item;
        end = start + size;
      default:
        return null;
    }
    if (end <= start) return null;
    return ((imageOffset + start) % 4294967296, end - start);
  }
}
