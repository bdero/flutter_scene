import 'dart:typed_data';

import '../font/font_data.dart';
import '../font/font_face.dart';
import '../font/variations.dart';
import 'variation_store.dart';

final _vheaCache = Expando<_Cached<VerticalHeader>>();
final _vmtxCache = Expando<_Cached<VerticalMetricTable>>();
final _vorgCache = Expando<_Cached<VerticalOriginTable>>();
final _vvarCache = Expando<_Cached<VerticalVariationTable>>();
final _faceCache = Expando<_Cached<VerticalMetrics>>();

T? _guard<T>(T Function() read) {
  try {
    return read();
  } on FontFormatException {
    return null;
  }
}

T? _table<T>(
  FontFace face,
  String tag,
  Expando<_Cached<T>> cache,
  T Function(FontBytes) parse,
) {
  final bytes = face.tableBytes(tag);
  if (bytes == null) return null;
  final cached = cache[bytes];
  if (cached != null) return cached.value;
  final value = _guard(() => parse(FontBytes(bytes)));
  cache[bytes] = _Cached(value);
  return value;
}

/// The available vertical tables evaluated at [face]'s coordinates.
VerticalMetrics? verticalMetricsOf(FontFace face) {
  final cached = _faceCache[face];
  if (cached != null) return cached.value;
  final vhea = _table(face, 'vhea', _vheaCache, VerticalHeader._read);
  final vmtx = vhea == null
      ? null
      : _table(
          face,
          'vmtx',
          _vmtxCache,
          (data) => VerticalMetricTable._read(
            data,
            vhea.longMetricCount,
            face.glyphCount,
          ),
        );
  final vorg = _table(face, 'VORG', _vorgCache, VerticalOriginTable._read);
  final vvar = _table(
    face,
    'VVAR',
    _vvarCache,
    (data) => VerticalVariationTable._read(data, face.axes.length),
  );
  final value = vhea == null && vmtx == null && vorg == null && vvar == null
      ? null
      : VerticalMetrics._(
          vhea,
          vmtx,
          vorg,
          vvar,
          face.normalizedCoordinates,
          face.glyphCount,
        );
  _faceCache[face] = _Cached(value);
  return value;
}

final class _Cached<T> {
  const _Cached(this.value);
  final T? value;
}

/// Optional vertical metrics and unrounded instance adjustments.
final class VerticalMetrics {
  VerticalMetrics._(
    this.vhea,
    this.vmtx,
    this.vorg,
    this.vvar,
    this._coordinates,
    this._glyphCount,
  );

  /// The vertical header, or null when absent or malformed.
  final VerticalHeader? vhea;

  /// The vertical advances and top side bearings, or null when absent.
  final VerticalMetricTable? vmtx;

  /// The vertical origins, or null when absent.
  final VerticalOriginTable? vorg;

  /// The variation store and mappings, or null when absent.
  final VerticalVariationTable? vvar;
  final List<double> _coordinates;
  final int _glyphCount;

  /// The vertical ascender from vhea.
  int? get ascender => vhea?.ascender;

  /// The vertical descender from vhea.
  int? get descender => vhea?.descender;

  /// The vertical line gap from vhea.
  int? get lineGap => vhea?.lineGap;

  /// The number of full advance and bearing records.
  int? get longMetricCount => vhea?.longMetricCount;

  /// The vertical advance at this instance, or null when unavailable.
  double? advanceOf(int glyph) {
    if (glyph < 0 || glyph >= _glyphCount) return null;
    final value = vmtx?.advanceOf(glyph);
    return value == null ? null : value + (advanceDelta(glyph) ?? 0);
  }

  /// The top side bearing at this instance, or null when unavailable.
  double? topSideBearingOf(int glyph) {
    if (glyph < 0 || glyph >= _glyphCount) return null;
    final value = vmtx?.topSideBearingOf(glyph);
    return value == null ? null : value + (topSideBearingDelta(glyph) ?? 0);
  }

  /// The vertical origin at this instance, or null without VORG.
  double? verticalOriginOf(int glyph) {
    if (glyph < 0 || glyph >= _glyphCount) return null;
    final value = vorg?.originOf(glyph);
    return value == null ? null : value + (verticalOriginDelta(glyph) ?? 0);
  }

  /// The advance delta, or null without VVAR.
  double? advanceDelta(int glyph) => vvar?.advanceDelta(glyph, _coordinates);

  /// The top side bearing delta, or null without VVAR.
  double? topSideBearingDelta(int glyph) =>
      vvar?.topSideBearingDelta(glyph, _coordinates);

  /// The vertical origin delta, or null without VVAR.
  double? verticalOriginDelta(int glyph) =>
      vvar?.verticalOriginDelta(glyph, _coordinates);
}

/// The fields needed from the vertical header.
final class VerticalHeader {
  VerticalHeader._(
    this.ascender,
    this.descender,
    this.lineGap,
    this.longMetricCount,
  );

  static VerticalHeader _read(FontBytes data) {
    // OpenType 1.9.1, vhea table.
    data.check(0, 36);
    final version = data.u32(0);
    if ((version != 0x00010000 && version != 0x00011000) ||
        data.i16(32) != 0 ||
        data.u16(34) == 0) {
      throw const FontFormatException('invalid vhea header');
    }
    return VerticalHeader._(
      data.i16(4),
      data.i16(6),
      data.i16(8),
      data.u16(34),
    );
  }

  /// The vertical ascender in font units.
  final int ascender;

  /// The vertical descender in font units.
  final int descender;

  /// The vertical line gap in font units.
  final int lineGap;

  /// The number of full vertical metric records.
  final int longMetricCount;
}

/// Advances and top side bearings from vmtx.
final class VerticalMetricTable {
  VerticalMetricTable._(this._advances, this._bearings);

  static VerticalMetricTable _read(FontBytes data, int longCount, int glyphs) {
    // OpenType 1.9.1, vmtx table.
    if (longCount > glyphs) {
      throw const FontFormatException('invalid vertical metric count');
    }
    final count = longCount.clamp(0, data.length ~/ 4);
    final trailing = count < longCount
        ? 0
        : (glyphs - longCount).clamp(0, (data.length - count * 4) ~/ 2);
    final advances = Uint16List(count);
    final bearings = Int16List(count + trailing);
    for (var i = 0; i < count; i++) {
      advances[i] = data.u16(i * 4);
      bearings[i] = data.i16(i * 4 + 2);
    }
    for (var i = 0; i < trailing; i++) {
      bearings[count + i] = data.i16(count * 4 + i * 2);
    }
    return VerticalMetricTable._(advances, bearings);
  }

  final Uint16List _advances;
  final Int16List _bearings;

  /// The number of glyph metrics available after truncation.
  int get length => _bearings.length;

  /// The advance, repeating the last full metric for subsequent glyphs.
  int? advanceOf(int glyph) => glyph < 0 || glyph >= length
      ? null
      : _advances[glyph < _advances.length ? glyph : _advances.length - 1];

  /// The stored top side bearing of [glyph].
  int? topSideBearingOf(int glyph) =>
      glyph < 0 || glyph >= length ? null : _bearings[glyph];
}

/// Default and per-glyph vertical origins from VORG.
final class VerticalOriginTable {
  VerticalOriginTable._(this.defaultOrigin, this.origins);

  static VerticalOriginTable _read(FontBytes data) {
    // OpenType 1.9.1, VORG table.
    data.check(0, 8);
    if (data.u32(0) != 0x00010000) {
      throw const FontFormatException('invalid VORG header');
    }
    final count = data.u16(6).clamp(0, (data.length - 8) ~/ 4);
    return VerticalOriginTable._(
      data.i16(4),
      Map.unmodifiable({
        for (var i = 0; i < count; i++)
          data.u16(8 + i * 4): data.i16(10 + i * 4),
      }),
    );
  }

  /// The origin used by glyphs without an explicit record.
  final int defaultOrigin;

  /// Explicit glyph origins in font units.
  final Map<int, int> origins;

  /// The explicit or default vertical origin of [glyph].
  int originOf(int glyph) => origins[glyph] ?? defaultOrigin;
}

/// Vertical metric delta maps and their shared item variation store.
final class VerticalVariationTable {
  VerticalVariationTable._(
    this.store,
    this.advanceMap,
    this.topSideBearingMap,
    this.verticalOriginMap,
    this._implicitAdvance,
  );

  static VerticalVariationTable _read(FontBytes data, int axisCount) {
    // OpenType 1.9.1, VVAR table.
    data.check(0, 24);
    if (data.u32(0) != 0x00010000 || data.u32(4) == 0) {
      throw const FontFormatException('invalid VVAR header');
    }
    var store = _guard(() => layoutVariationStore(data.from(data.u32(4))));
    if (store?.axisCount != axisCount) store = null;
    DeltaSetIndexMap? map(int at) {
      final offset = data.u32(at);
      return offset == 0
          ? null
          : _guard<DeltaSetIndexMap?>(
              () => layoutDeltaSetIndexMap(data.from(offset)),
            );
    }

    return VerticalVariationTable._(
      store,
      map(8),
      map(12),
      map(20),
      data.u32(8) == 0,
    );
  }

  /// The variation store, or null if its offset was malformed.
  final ItemVariationStore? store;

  /// The advance mapping, or null for implicit glyph indexing.
  final DeltaSetIndexMap? advanceMap;

  /// The optional top side bearing mapping.
  final DeltaSetIndexMap? topSideBearingMap;

  /// The optional vertical origin mapping.
  final DeltaSetIndexMap? verticalOriginMap;
  final bool _implicitAdvance;

  double _delta(
    int glyph,
    List<double> coordinates,
    DeltaSetIndexMap? map, {
    bool implicit = false,
  }) {
    if (glyph < 0 || store == null || (map == null && !implicit)) return 0;
    return _guard(() {
          final index = map?.index(glyph) ?? (outer: 0, inner: glyph);
          return store!.delta(index.outer, index.inner, coordinates);
        }) ??
        0;
  }

  /// The advance delta at the normalized [coordinates].
  double advanceDelta(int glyph, List<double> coordinates) =>
      _delta(glyph, coordinates, advanceMap, implicit: _implicitAdvance);

  /// The top side bearing delta at the normalized [coordinates].
  double topSideBearingDelta(int glyph, List<double> coordinates) =>
      _delta(glyph, coordinates, topSideBearingMap);

  /// The vertical origin delta at the normalized [coordinates].
  double verticalOriginDelta(int glyph, List<double> coordinates) =>
      _delta(glyph, coordinates, verticalOriginMap);
}
