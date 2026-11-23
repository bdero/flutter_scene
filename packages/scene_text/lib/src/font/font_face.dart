import 'dart:typed_data';

import 'cff.dart';
import 'cmap.dart';
import 'font_data.dart';
import 'glyf.dart';
import 'kerning.dart';
import 'outline.dart';

/// A face's vertical metrics in font units, y up (the descender is
/// negative).
final class FontMetrics {
  const FontMetrics({
    required this.ascender,
    required this.descender,
    required this.lineGap,
    required this.capHeight,
    required this.xHeight,
    required this.underlinePosition,
    required this.underlineThickness,
    required this.strikeoutPosition,
    required this.strikeoutThickness,
  });

  final double ascender;
  final double descender;
  final double lineGap;
  final double capHeight;
  final double xHeight;
  final double underlinePosition;
  final double underlineThickness;
  final double strikeoutPosition;
  final double strikeoutThickness;
}

/// One face of an OpenType or TrueType font: its names, metrics, character
/// map, advances, kerning and glyph outlines.
///
/// Parsing reads only the table directory and the small tables; outlines are
/// decoded on first request and cached.
final class FontFace {
  FontFace._(this._tables, this.index) {
    final head = _required('head');
    unitsPerEm = head.u16(18);
    if (unitsPerEm < 16 || unitsPerEm > 16384) {
      throw FontFormatException('unitsPerEm $unitsPerEm out of range');
    }
    final macStyle = head.u16(44);
    final maxp = _required('maxp');
    glyphCount = maxp.u16(4);

    final hhea = _required('hhea');
    final hmtx = _required('hmtx');
    final metricCount = hhea.u16(34);
    if (metricCount == 0 || metricCount > glyphCount) {
      throw const FontFormatException('bad numberOfHMetrics');
    }
    _advances = Uint16List(glyphCount);
    for (var g = 0; g < glyphCount; g++) {
      _advances[g] = hmtx.u16((g < metricCount ? g : metricCount - 1) * 4);
    }

    final os2 = _table('OS/2');
    final post = _table('post');
    weight = os2 == null ? (macStyle & 1 != 0 ? 700 : 400) : os2.u16(4);
    final selection = os2?.u16(62) ?? 0;
    italic = os2 == null ? macStyle & 2 != 0 : selection & 1 != 0;

    double ascender = hhea.i16(4).toDouble();
    double descender = hhea.i16(6).toDouble();
    double lineGap = hhea.i16(8).toDouble();
    final useTypo = selection & 0x80 != 0;
    if (os2 != null &&
        os2.length >= 78 &&
        (useTypo || (ascender == 0 && descender == 0))) {
      ascender = os2.i16(68).toDouble();
      descender = os2.i16(70).toDouble();
      lineGap = os2.i16(72).toDouble();
    }
    final hasHeights = os2 != null && os2.u16(0) >= 2 && os2.length >= 90;
    metrics = FontMetrics(
      ascender: ascender,
      descender: descender,
      lineGap: lineGap,
      capHeight: hasHeights ? os2.i16(88).toDouble() : ascender * 0.7,
      xHeight: hasHeights ? os2.i16(86).toDouble() : ascender * 0.5,
      underlinePosition: post == null
          ? -unitsPerEm * 0.1
          : post.i16(8).toDouble(),
      underlineThickness: post == null
          ? unitsPerEm * 0.05
          : post.i16(10).toDouble(),
      strikeoutPosition: os2 == null ? ascender * 0.3 : os2.i16(28).toDouble(),
      strikeoutThickness: os2 == null
          ? unitsPerEm * 0.05
          : os2.i16(26).toDouble(),
    );

    final name = _table('name');
    familyName =
        (name == null ? null : _name(name, 16) ?? _name(name, 1)) ?? '';
    styleName = (name == null ? null : _name(name, 17) ?? _name(name, 2)) ?? '';

    final cmap = _table('cmap');
    _cmap = cmap == null ? null : CharacterMap.parse(cmap);

    final glyf = _table('glyf');
    final loca = _table('loca');
    if (glyf != null && loca != null) {
      _glyf = GlyfTable(
        glyf,
        loca,
        longOffsets: head.i16(50) == 1,
        numGlyphs: glyphCount,
      );
    } else {
      final cff2 = _table('CFF2');
      final cff = cff2 ?? _table('CFF ');
      if (cff != null) {
        _cff = CffTable(cff, cff2: cff2 != null, numGlyphs: glyphCount);
      }
    }
  }

  /// The faces in a font file: one for a plain font, or each face of a
  /// collection.
  static int countIn(Uint8List bytes) {
    final data = FontBytes(ByteData.sublistView(bytes));
    return data.u32(0) == tagOf('ttcf') ? data.u32(8) : 1;
  }

  /// Parses face [index] of a TrueType or OpenType font file or collection.
  ///
  /// Throws [FontFormatException] for malformed data or an unsupported
  /// container (WOFF and WOFF2 need decoding first).
  factory FontFace.parse(Uint8List bytes, {int index = 0}) {
    final data = FontBytes(ByteData.sublistView(bytes));
    var offset = 0;
    final magic = data.u32(0);
    if (magic == tagOf('ttcf')) {
      final count = data.u32(8);
      if (index < 0 || index >= count) {
        throw RangeError.range(index, 0, count - 1, 'index');
      }
      offset = data.u32(12 + index * 4);
    } else if (index != 0) {
      throw RangeError.range(index, 0, 0, 'index');
    }
    final version = data.u32(offset);
    if (version == tagOf('wOFF') || version == tagOf('wOF2')) {
      // TODO(text-woff): decode WOFF (zlib) and WOFF2 (Brotli and the glyf
      // transform) into an sfnt before parsing.
      throw const FontFormatException('WOFF and WOFF2 are not supported yet');
    }
    if (version != 0x00010000 &&
        version != tagOf('true') &&
        version != tagOf('OTTO')) {
      throw FontFormatException(
        'not an sfnt (version 0x${version.toRadixString(16)})',
      );
    }
    final count = data.u16(offset + 4);
    final tables = <int, FontBytes>{};
    for (var i = 0; i < count; i++) {
      final r = offset + 12 + i * 16;
      final tag = data.u32(r);
      final start = data.u32(r + 8), length = data.u32(r + 12);
      if (start + length > data.length) {
        throw FontFormatException('table ${tagName(tag)} runs past the file');
      }
      tables[tag] = data.sub(start, length);
    }
    return FontFace._(tables, index);
  }

  final Map<int, FontBytes> _tables;

  /// The face's index in its file.
  final int index;

  late final int unitsPerEm;
  late final int glyphCount;

  /// The typographic family name, or the legacy family name.
  late final String familyName;

  /// The typographic subfamily (style) name, or the legacy one.
  late final String styleName;

  /// The weight class, 100 to 900.
  late final int weight;

  late final bool italic;

  late final FontMetrics metrics;

  late final Uint16List _advances;
  CharacterMap? _cmap;
  GlyfTable? _glyf;
  CffTable? _cff;
  final Map<int, GlyphOutline> _outlines = {};
  final Set<int> _overlapping = {};

  /// Whether this reader can decode the face's outlines.
  bool get hasOutlines => _glyf != null || _cff != null;

  /// Whether the face has a table with [tag].
  bool hasTable(String tag) => _tables.containsKey(tagOf(tag));

  /// The raw bytes of the table with [tag], or null.
  ByteData? tableBytes(String tag) => _tables[tagOf(tag)]?.data;

  /// The glyph for [codePoint], or 0 (`.notdef`) when the face lacks it.
  int glyphOf(int codePoint) => _cmap?.glyphOf(codePoint) ?? 0;

  /// The horizontal advance of [glyph] in font units.
  double advanceOf(int glyph) =>
      glyph >= 0 && glyph < glyphCount ? _advances[glyph].toDouble() : 0;

  /// The outline of [glyph] in font units, y up, empty for a glyph with no
  /// contours (a space) or one this reader cannot decode.
  GlyphOutline outline(int glyph) {
    final cached = _outlines[glyph];
    if (cached != null) return cached;
    final points = _glyf?.points(glyph);
    final outline = points == null
        ? _cff?.outline(glyph) ?? GlyphOutline.empty
        : outlineOfGlyfPoints(points);
    if (points != null && points.overlaps) _overlapping.add(glyph);
    _outlines[glyph] = outline;
    return outline;
  }

  /// Whether the font marks [glyph]'s contours or components as possibly
  /// overlapping, which nonzero coverage methods must union first.
  bool overlaps(int glyph) {
    outline(glyph);
    return _overlapping.contains(glyph);
  }

  /// Pair kerning for Latin text, or null when the face has none.
  late final PairKerning? kerning = PairKerning.parse(
    gpos: _table('GPOS'),
    kern: _table('kern'),
  );

  FontBytes? _table(String tag) => _tables[tagOf(tag)];

  FontBytes _required(String tag) =>
      _table(tag) ?? (throw FontFormatException('missing $tag table'));

  // The string for [nameId], preferring Windows English, then any Unicode
  // record, then Mac Roman.
  static String? _name(FontBytes name, int nameId) {
    final count = name.u16(2);
    final strings = name.u16(4);
    String? fallback;
    for (var i = 0; i < count; i++) {
      final r = 6 + i * 12;
      if (name.u16(r + 6) != nameId) continue;
      final platform = name.u16(r), encoding = name.u16(r + 2);
      final language = name.u16(r + 4);
      final length = name.u16(r + 8), offset = name.u16(r + 10);
      if (strings + offset + length > name.length) continue;
      final bytes = name.sub(strings + offset, length);
      if (platform == 3 || platform == 0) {
        final units = [for (var k = 0; k + 1 < length; k += 2) bytes.u16(k)];
        final s = String.fromCharCodes(units);
        if (platform == 3 &&
            (encoding == 1 || encoding == 10) &&
            language == 0x409) {
          return s;
        }
        fallback ??= s;
      } else if (platform == 1 && encoding == 0) {
        fallback ??= String.fromCharCodes([
          for (var k = 0; k < length; k++) bytes.u8(k),
        ]);
      }
    }
    return fallback;
  }
}
