import 'dart:math' as math;
import 'dart:typed_data';

import '../../font/font_data.dart';
import '../../font/font_face.dart';
import '../../font/glyf.dart';
import '../../font/gvar.dart';
import '../../font/variations.dart';
import '../../opentype/layout_common.dart';
import '../../opentype/vertical_metrics.dart';
import 'harfbuzz.dart';
import 'font_nominal.dart';

final _floatLane = Float32List(1);

/// Rounds an intermediate to a single precision float.
double shapingFloat32(num value) {
  _floatLane[0] = value.toDouble();
  return _floatLane[0];
}

/// Rounds a single precision value, with ties toward positive infinity.
int shapingRound(num value) =>
    shapingFloat32(shapingFloat32(value) + 0.5).floor();

final _fontData = Expando<_FontData>();

/// Scaled font functions used by the shaping plan.
final class ShapingFont {
  /// Uses the face's units per em as both initial scales.
  ShapingFont(this.face)
    : xScale = face.unitsPerEm,
      yScale = face.unitsPerEm,
      normalizedCoords = List.unmodifiable(face.normalizedCoordinates),
      _data = _fontData[face] ??= _FontData(face);

  /// The immutable font instance.
  final FontFace face;

  /// The number of output units in a horizontal em.
  int xScale;

  /// The number of output units in a vertical em.
  int yScale;

  /// The horizontal pixel size for device corrections.
  int xPpem = 0;

  /// The vertical pixel size for device corrections.
  int yPpem = 0;

  /// The point size, with zero meaning unspecified.
  double ptem = 0;

  /// Normalized coordinates quantized to F2DOT14.
  final List<double> normalizedCoords;
  final _FontData _data;
  final _advanceGlyphs = Uint32List(256);
  final _advanceValues = List<int>.filled(256, 0);
  int _advanceScale = 0;

  /// The normalized coordinates used by variation stores.
  List<double> get varCoords => normalizedCoords;

  /// Converts an integer horizontal font distance to output units.
  int emScaleX(num value) => _emScale(value, xScale);

  /// Converts an integer vertical font distance to output units.
  int emScaleY(num value) => _emScale(value, yScale);

  int _emScale(num value, int scale) {
    if (value is! int) return _emScalef(value, scale);
    if (scale == face.unitsPerEm &&
        value >= -0x7fffffff &&
        value <= 0x7fffffff) {
      return value;
    }
    final multiplier = (scale * 65536 / face.unitsPerEm).truncate();
    return ((value * multiplier + 32768) / 65536).floor();
  }

  /// Converts a fractional horizontal font distance to output units.
  int emScalefX(num value) => _emScalef(value, xScale);

  /// Converts a fractional vertical font distance to output units.
  int emScalefY(num value) => _emScalef(value, yScale);

  int _emScalef(num value, int scale) => shapingRound(
    shapingFloat32(value) * shapingFloat32(scale / face.unitsPerEm),
  );

  /// Converts a horizontal distance without integer rounding.
  double emFscaleX(num value) => shapingFloat32(
    shapingFloat32(value) * shapingFloat32(xScale / face.unitsPerEm),
  );

  /// Converts a vertical distance without integer rounding.
  double emFscaleY(num value) => shapingFloat32(
    shapingFloat32(value) * shapingFloat32(yScale / face.unitsPerEm),
  );

  /// Resolves a nominal character, retaining whether it was found.
  (int, bool) nominalGlyph(int codePoint, [int notFound = 0]) {
    final glyph = glyphOf(codePoint);
    return glyph == 0 ? (notFound, false) : (glyph, true);
  }

  /// Whether the character has a nominal glyph.
  bool hasGlyph(int codePoint) => glyphOf(codePoint) != 0;

  /// The nominal glyph, returning zero when unmapped.
  int glyphOf(int codePoint) {
    if (codePoint < 0 || codePoint > 0x10ffff) return 0;
    final slot = (codePoint ^ (codePoint >> 8)) & 255, key = codePoint + 1;
    if (_data.nominalKeys[slot] == key) return _data.nominalGlyphs[slot];
    final glyph = _data.nominalMap.glyphOf(codePoint);
    _data.nominalKeys[slot] = key;
    _data.nominalGlyphs[slot] = glyph;
    return glyph;
  }

  /// The scaled horizontal advance.
  int glyphHAdvance(int glyph) {
    if (glyph < 0 || glyph >= face.glyphCount) return 0;
    if (_advanceScale != xScale) {
      _advanceScale = xScale;
      _advanceGlyphs.fillRange(0, _advanceGlyphs.length, 0);
    }
    final slot = glyph & 255, key = glyph + 1;
    if (_advanceGlyphs[slot] == key) return _advanceValues[slot];
    final value = _glyphHAdvance(glyph);
    _advanceGlyphs[slot] = key;
    _advanceValues[slot] = value;
    return value;
  }

  int _glyphHAdvance(int glyph) {
    try {
      if (!_data.hasVariations) return emScaleX(face.advanceOf(glyph).round());
      final store = face.horizontalVariationStore;
      if (store != null) {
        final index =
            _data.advanceMap?.index(glyph) ?? (outer: 0, inner: glyph);
        final delta = shapingRound(
          variationDelta(store, index.outer, index.inner),
        );
        return emScaleX(
          math.max(0, _data.defaultFace.advanceOf(glyph).round() + delta),
        );
      }
      final glyf = _data.glyf, gvar = _data.gvar;
      if (glyf != null && gvar != null) {
        final delta = glyf.advanceDelta(glyph, gvar, _data.coordinates);
        return emScaleX(
          shapingRound(_data.defaultFace.advanceOf(glyph) + delta),
        );
      }
      return emScaleX(face.advanceOf(glyph).round());
    } on FontFormatException {
      return 0;
    }
  }

  /// The scaled vertical advance, negative for downward progression.
  int getGlyphVAdvance(int glyph) {
    if (glyph < 0 || glyph >= face.glyphCount) return 0;
    final vertical = _data.vertical;
    final base = vertical?.vmtx?.advanceOf(glyph);
    if (base != null) {
      if (_data.hasVariations && vertical?.vvar == null && _data.gvar != null) {
        try {
          final phantoms = _data.verticalPhantoms(glyph);
          return emScaleY(
            -math.max(0, shapingRound(phantoms.$1 - phantoms.$2)),
          );
        } on FontFormatException {
          return emScaleY(-face.unitsPerEm);
        }
      }
      final delta = vertical?.vvar?.advanceDelta(glyph, normalizedCoords) ?? 0;
      return emScaleY(-math.max(0, base + shapingRound(delta)));
    }
    final extents = fontHExtentsWithFallback();
    return -(extents.$1 - extents.$2);
  }

  /// The glyph's advance along [direction].
  (int, int) glyphAdvanceForDirection(int glyph, ShapingDirection direction) =>
      direction.isHorizontal
      ? (glyphHAdvance(glyph), 0)
      : (0, getGlyphVAdvance(glyph));

  /// The font's horizontal ascender, descender, and line gap.
  (int, int, int) fontHExtentsWithFallback() => (
    emScaleY(face.metrics.ascender.round()),
    emScaleY(face.metrics.descender.round()),
    emScaleY(face.metrics.lineGap.round()),
  );

  /// The glyph's origin for a horizontal or vertical run.
  (int, int) getGlyphOriginForDirection(
    int glyph,
    ShapingDirection direction,
  ) => direction.isHorizontal ? (0, 0) : getGlyphVOriginWithFallback(glyph);

  /// The horizontal origin, at the baseline and pen position.
  (int, int) getGlyphHOriginWithFallback(int glyph) => (0, 0);

  /// The vertical origin from VORG, vertical bearings, or centered extents.
  (int, int) getGlyphVOriginWithFallback(int glyph) {
    final x = glyphHAdvance(glyph) ~/ 2;
    final vertical = _data.vertical;
    final origin = vertical?.vorg?.originOf(glyph);
    if (origin != null) {
      final delta =
          vertical?.vvar?.verticalOriginDelta(glyph, normalizedCoords) ?? 0;
      return (x, emScalefY(origin + delta));
    }
    try {
      final bearing = vertical?.vmtx?.topSideBearingOf(glyph);
      if (face.hasTable('glyf') && bearing != null) {
        return (x, emScalefY(_data.verticalPhantoms(glyph).$1));
      }
    } on FontFormatException {
      // Use the font extents when the optional outline is malformed.
    }
    final extents = glyphExtentsForPositioning(glyph);
    final metrics = fontHExtentsWithFallback();
    return (
      x,
      extents == null
          ? metrics.$1
          : extents.$2 + ((metrics.$1 - metrics.$2 + extents.$4) / 2).floor(),
    );
  }

  /// Subtracts the run's glyph origin from a point.
  (int, int) subtractGlyphOriginForDirection(
    int glyph,
    ShapingDirection direction,
    int x,
    int y,
  ) {
    final origin = getGlyphOriginForDirection(glyph, direction);
    return (x - origin.$1, y - origin.$2);
  }

  /// Bounds as x bearing, y bearing, width, and signed height.
  (int, int, int, int)? glyphExtents(int glyph) {
    if (_data.hasColorExtents(glyph)) {
      throw ShapingNotSupported('extents color');
    }
    return glyphExtentsForPositioning(glyph);
  }

  /// Outline bounds used when positioning marks and vertical origins.
  (int, int, int, int)? glyphExtentsForPositioning(int glyph) {
    if (glyph < 0 || glyph >= face.glyphCount) return null;
    try {
      final unscaled = _data.extents(glyph);
      if (unscaled == null) return null;
      final x1 = emFscaleX(unscaled.$1), y1 = emFscaleY(unscaled.$2);
      final x2 = shapingFloat32(x1 + emFscaleX(unscaled.$3));
      final y2 = shapingFloat32(y1 + emFscaleY(unscaled.$4));
      return (
        x1.floor(),
        y1.floor(),
        x2.ceil() - x1.floor(),
        y2.ceil() - y1.floor(),
      );
    } on FontFormatException {
      return null;
    }
  }

  /// A scaled TrueType contour point, without implied on-curve points.
  (int, int)? getGlyphContourPoint(int glyph, int point) {
    try {
      final points = _data.points(glyph);
      if (points == null || point < 0 || point >= points.length) return null;
      final shift = _data.leftShift(glyph, points);
      return (
        emScalefX(shapingFloat32(points.x[point] + shift)),
        emScalefY(points.y[point]),
      );
    } on FontFormatException {
      return null;
    }
  }

  /// A contour point measured from the origin for [direction].
  (int, int)? getGlyphContourPointForOrigin(
    int glyph,
    int point,
    ShapingDirection direction,
  ) {
    final value = getGlyphContourPoint(glyph, point);
    return value == null
        ? null
        : subtractGlyphOriginForDirection(glyph, direction, value.$1, value.$2);
  }

  /// A store delta with single precision scalar and accumulation rounding.
  double variationDelta(ItemVariationStore? store, int outer, int inner) {
    if (store == null || normalizedCoords.length != store.axisCount) return 0;
    // The coordinates never change, so each delta is computed once.
    final cache = _deltas[store] ??= {};
    final key = outer * 0x10000 + inner;
    return cache[key] ??= _variationDelta(store, outer, inner);
  }

  final Map<ItemVariationStore, Map<int, double>> _deltas = Map.identity();
  final Map<ItemVariationStore, Float64List> _scalars = Map.identity();

  double _variationDelta(ItemVariationStore store, int outer, int inner) {
    try {
      // TODO(text-shaper-variation-scalars): expose per-axis float32 rounding
      // in ItemVariationStore.scalars before evaluating multi-axis regions.
      final scalars = _scalars[store] ??= store.scalars(normalizedCoords);
      final indexes = store.regionIndexes(outer);
      final basis = Float64List(scalars.length);
      var delta = 0.0;
      for (final region in indexes.toSet()) {
        basis[region] = 1;
        final value = store.deltaForScalars(outer, inner, basis);
        basis[region] = 0;
        delta = shapingFloat32(
          delta + shapingFloat32(value * shapingFloat32(scalars[region])),
        );
      }
      return delta;
    } on FontFormatException {
      return 0;
    }
  }

  /// A horizontal device or variation correction.
  int getXDelta(ItemVariationStore? store, DeviceTable? device) =>
      _deviceDelta(store, device, xPpem, xScale, true);

  /// A vertical device or variation correction.
  int getYDelta(ItemVariationStore? store, DeviceTable? device) =>
      _deviceDelta(store, device, yPpem, yScale, false);

  int _deviceDelta(
    ItemVariationStore? store,
    DeviceTable? device,
    int ppem,
    int scale,
    bool horizontal,
  ) {
    if (device is VariationDevice) {
      final delta = variationDelta(store, device.outerIndex, device.innerIndex);
      return horizontal ? emScalefX(delta) : emScalefY(delta);
    }
    if (device is HintingDevice && ppem != 0) {
      final index = ppem - device.startSize;
      if (index >= 0 && index < device.values.length) {
        return device.values[index] * scale ~/ ppem;
      }
    }
    return 0;
  }
}

final class _FontData {
  _FontData(this.face);
  final FontFace face;
  late final nominalMap = ShapingNominalMap(face);
  final nominalKeys = Uint32List(256);
  final nominalGlyphs = List<int>.filled(256, 0);
  late final coordinates = face.normalizedCoordinates;
  late final hasVariations = coordinates.any((value) => value != 0);
  late final defaultFace = hasVariations ? face.instance({}) : face;
  late final vertical = verticalMetricsOf(face);
  final Map<int, (int, int, int, int)?> _extents = {};
  // TODO(text-shaper-speed): reuse point storage between contour and metric queries.
  final Map<int, GlyfPoints?> _points = {};
  final Map<int, (double, double)> _verticalPhantoms = {};

  GlyfPoints? points(int glyph) => _points.putIfAbsent(
    glyph,
    () => glyf?.points(
      glyph,
      variations: hasVariations ? gvar : null,
      coordinates: coordinates,
    ),
  );

  double leftShift(int glyph, GlyfPoints points) {
    final header = glyphHeader(glyph);
    if (header == null) return 0;
    final hhea = table('hhea'), hmtx = table('hmtx');
    if (hhea == null || hmtx == null) return 0;
    final count = hhea.u16(34);
    final bearing = hmtx.i16(
      glyph < count ? glyph * 4 + 2 : count * 4 + (glyph - count) * 2,
    );
    return shapingFloat32(bearing - header.i16(2) - points.phantomLeftDelta);
  }

  (double, double) verticalPhantoms(int glyph, [int depth = 0]) {
    final cached = _verticalPhantoms[glyph];
    if (cached != null) return cached;
    if (depth > 16) throw const FontFormatException('nested metric components');
    final header = glyphHeader(glyph);
    final origin =
        (header?.i16(8) ?? 0) + (vertical?.vmtx?.topSideBearingOf(glyph) ?? 0);
    final advance = vertical?.vmtx?.advanceOf(glyph) ?? face.unitsPerEm;
    var top = origin.toDouble(), bottom = (origin - advance).toDouble();
    if (!hasVariations || gvar == null) return (top, bottom);
    final xs = <double>[], ys = <double>[];
    var ends = <int>[];
    int? metricsComponent;
    if (header != null && header.i16(0) < 0) {
      var offset = 10;
      for (var count = 0; count < 65536; count++) {
        final flags = header.u16(offset), component = header.u16(offset + 2);
        offset += 4;
        if (flags & 0x0200 != 0) metricsComponent = component;
        if (flags & 1 != 0) {
          xs.add(
            (flags & 2 != 0 ? header.i16(offset) : header.u16(offset))
                .toDouble(),
          );
          ys.add(
            (flags & 2 != 0 ? header.i16(offset + 2) : header.u16(offset + 2))
                .toDouble(),
          );
          offset += 4;
        } else {
          xs.add(
            (flags & 2 != 0 ? header.i8(offset) : header.u8(offset)).toDouble(),
          );
          ys.add(
            (flags & 2 != 0 ? header.i8(offset + 1) : header.u8(offset + 1))
                .toDouble(),
          );
          offset += 2;
        }
        offset += flags & 8 != 0
            ? 2
            : flags & 0x40 != 0
            ? 4
            : flags & 0x80 != 0
            ? 8
            : 0;
        header.check(offset, 0);
        if (flags & 0x20 == 0) break;
      }
    } else {
      final original = glyf?.points(glyph);
      if (original != null) {
        xs.addAll(original.x);
        ys.addAll(original.y);
        ends = original.endPoints;
      }
    }
    final variation = gvar!.apply(glyph, xs, ys, ends, coordinates);
    top = shapingFloat32(top + variation.y[xs.length + 2]);
    bottom = shapingFloat32(bottom + variation.y[xs.length + 3]);
    final result = metricsComponent == null
        ? (top, bottom)
        : verticalPhantoms(metricsComponent, depth + 1);
    return _verticalPhantoms[glyph] = result;
  }

  FontBytes? table(String tag) {
    final bytes = face.tableBytes(tag);
    return bytes == null ? null : FontBytes(bytes);
  }

  late final DeltaSetIndexMap? advanceMap = _readAdvanceMap();
  DeltaSetIndexMap? _readAdvanceMap() {
    try {
      final data = table('HVAR');
      if (data == null || data.u32(8) == 0) return null;
      return DeltaSetIndexMap.parse(data, data.u32(8));
    } on FontFormatException {
      return null;
    }
  }

  late final GlyfTable? glyf = _readGlyf();
  GlyfTable? _readGlyf() {
    try {
      final data = table('glyf'), loca = table('loca'), head = table('head');
      if (data == null || loca == null || head == null) return null;
      return GlyfTable(
        data,
        loca,
        longOffsets: head.i16(50) == 1,
        numGlyphs: face.glyphCount,
      );
    } on FontFormatException {
      return null;
    }
  }

  late final GvarTable? gvar = _readGvar();
  GvarTable? _readGvar() {
    try {
      final data = table('gvar');
      return data == null || face.axes.isEmpty
          ? null
          : GvarTable(
              data,
              axisCount: face.axes.length,
              glyphCount: face.glyphCount,
            );
    } on FontFormatException {
      return null;
    }
  }

  FontBytes? glyphHeader(int glyph) {
    final data = table('glyf'), loca = table('loca'), head = table('head');
    if (data == null ||
        loca == null ||
        head == null ||
        glyph < 0 ||
        glyph >= face.glyphCount) {
      return null;
    }
    final long = head.i16(50) == 1;
    final start = long ? loca.u32(glyph * 4) : loca.u16(glyph * 2) * 2;
    final end = long ? loca.u32(glyph * 4 + 4) : loca.u16(glyph * 2 + 2) * 2;
    return end <= start ? null : data.sub(start, end - start);
  }

  (int, int, int, int)? extents(int glyph) => _extents.putIfAbsent(glyph, () {
    final header = glyphHeader(glyph);
    if (!hasVariations && face.hasTable('glyf')) {
      if (header == null || header.i16(0) == 0) return (0, 0, 0, 0);
      var left = math.min(header.i16(2), header.i16(6));
      final hhea = table('hhea'), hmtx = table('hmtx');
      if (hhea != null && hmtx != null) {
        final count = hhea.u16(34);
        left = hmtx.i16(
          glyph < count ? glyph * 4 + 2 : count * 4 + (glyph - count) * 2,
        );
      }
      return (
        left,
        math.max(header.i16(4), header.i16(8)),
        (header.i16(6) - header.i16(2)).abs(),
        -(header.i16(8) - header.i16(4)).abs(),
      );
    }
    if (face.hasTable('glyf')) {
      final glyphPoints = points(glyph);
      if (glyphPoints == null || glyphPoints.length == 0) return (0, 0, 0, 0);
      final shift = leftShift(glyph, glyphPoints);
      var left = double.infinity, bottom = double.infinity;
      var right = double.negativeInfinity, top = double.negativeInfinity;
      for (var i = 0; i < glyphPoints.length; i++) {
        final x = shapingFloat32(glyphPoints.x[i] + shift),
            y = shapingFloat32(glyphPoints.y[i]);
        left = math.min(left, x);
        bottom = math.min(bottom, y);
        right = math.max(right, x);
        top = math.max(top, y);
      }
      final x = shapingRound(left), y = shapingRound(top);
      return (x, y, shapingRound(right) - x, shapingRound(bottom) - y);
    }
    if (!face.hasOutlines) return null;
    final bounds = face.outline(glyph).controlBounds;
    final left = shapingRound(bounds.left), right = shapingRound(bounds.right);
    final top = shapingRound(bounds.top), bottom = shapingRound(bounds.bottom);
    return (left, top, right - left, bottom - top);
  });

  bool hasColorExtents(int glyph) {
    try {
      final colr = table('COLR');
      if (colr != null) {
        final count = colr.u16(2), offset = colr.u32(4);
        for (var i = 0; i < count && offset + (i + 1) * 6 <= colr.length; i++) {
          if (colr.u16(offset + i * 6) == glyph) return true;
        }
        if (colr.u16(0) >= 1 && colr.length >= 18) {
          final listOffset = colr.u32(14);
          if (listOffset != 0) {
            final list = colr.from(listOffset), count = colr.u32(listOffset);
            for (var i = 0; i < count && 4 + (i + 1) * 6 <= list.length; i++) {
              if (list.u16(4 + i * 6) == glyph) return true;
            }
          }
        }
      }
      final sbix = table('sbix');
      if (sbix != null && glyph >= 0 && glyph < face.glyphCount) {
        final count = sbix.u32(4);
        for (var i = 0; i < count && 8 + (i + 1) * 4 <= sbix.length; i++) {
          final strike = sbix.from(sbix.u32(8 + i * 4));
          if (strike.u32(4 + glyph * 4) < strike.u32(8 + glyph * 4)) {
            return true;
          }
        }
      }
      final cblc = table('CBLC');
      if (cblc != null && face.hasTable('CBDT')) {
        final count = cblc.u32(4);
        for (var i = 0; i < count && 8 + (i + 1) * 48 <= cblc.length; i++) {
          final offset = 8 + i * 48;
          if (glyph >= cblc.u16(offset + 40) &&
              glyph <= cblc.u16(offset + 42)) {
            return true;
          }
        }
      }
    } on FontFormatException {
      return false;
    }
    return false;
  }
}
