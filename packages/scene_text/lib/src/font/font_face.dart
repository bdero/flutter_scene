import 'dart:math' as math;
import 'dart:typed_data';

import '../color/color_glyphs.dart';
import '../color/glyph_painter.dart';
import 'cff.dart';
import 'cmap.dart';
import 'font_data.dart';
import 'glyf.dart';
import 'glyph_names.dart';
import 'gvar.dart';
import 'kerning.dart';
import 'outline.dart';
import 'variations.dart';
import 'web_fonts.dart';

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
    // An absent or short head reads as 1000 units per em and no style, and
    // an absent maxp as no glyphs, as the reference shaper treats them.
    var head = _table('head');
    if (head != null && head.length < 54) head = null;
    final upem = head?.u16(18) ?? 1000;
    unitsPerEm = upem < 16 || upem > 16384 ? 1000 : upem;
    final macStyle = head?.u16(44) ?? 0;
    final maxp = _table('maxp');
    glyphCount = maxp != null && maxp.length >= 6 ? maxp.u16(4) : 0;

    final hhea = _table('hhea');
    _readHorizontalMetrics(
      hhea != null && hhea.length >= 36 ? hhea.u16(34) : 0,
      _table('hmtx'),
    );

    final os2 = _table('OS/2');
    final post = _table('post');
    weight = os2 == null ? (macStyle & 1 != 0 ? 700 : 400) : os2.u16(4);
    final selection = os2?.u16(62) ?? 0;
    italic = os2 == null ? macStyle & 2 != 0 : selection & 1 != 0;

    final hasHhea = hhea != null && hhea.length >= 10;
    double ascender = hasHhea ? hhea.i16(4).toDouble() : 0;
    double descender = hasHhea ? hhea.i16(6).toDouble() : 0;
    double lineGap = hasHhea ? hhea.i16(8).toDouble() : 0;
    final useTypo = selection & 0x80 != 0;
    if (os2 != null &&
        os2.length >= 78 &&
        (useTypo || (ascender == 0 && descender == 0))) {
      ascender = os2.i16(68).toDouble();
      descender = os2.i16(70).toDouble();
      lineGap = os2.i16(72).toDouble();
    } else if (!hasHhea) {
      ascender = unitsPerEm * 0.8;
      descender = unitsPerEm * -0.2;
    }
    final hasHeights = os2 != null && os2.u16(0) >= 2 && os2.length >= 90;
    // A zero thickness says nothing, like a missing table.
    final underline = post != null && post.i16(10) > 0;
    final strikeout = os2 != null && os2.i16(26) > 0;
    metrics = FontMetrics(
      ascender: ascender,
      descender: descender,
      lineGap: lineGap,
      capHeight: hasHeights ? os2.i16(88).toDouble() : ascender * 0.7,
      xHeight: hasHeights ? os2.i16(86).toDouble() : ascender * 0.5,
      underlinePosition: underline ? post.i16(8).toDouble() : -unitsPerEm * 0.1,
      underlineThickness: underline
          ? post.i16(10).toDouble()
          : unitsPerEm * 0.05,
      strikeoutPosition: strikeout ? os2.i16(28).toDouble() : ascender * 0.3,
      strikeoutThickness: strikeout
          ? os2.i16(26).toDouble()
          : unitsPerEm * 0.05,
    );
    _defaultMetrics = metrics;

    final name = _table('name');
    // A malformed name table leaves the names empty.
    String? named(int id, int fallback) {
      if (name == null) return null;
      try {
        return _name(name, id) ?? _name(name, fallback);
      } on FontFormatException {
        return null;
      }
    }

    familyName = named(16, 1) ?? '';
    styleName = named(17, 2) ?? '';

    final cmap = _table('cmap');
    _cmap = cmap == null ? null : CharacterMap.parse(cmap);

    final glyf = _tables[tagOf('glyf')];
    final loca = _table('loca');
    if (glyf != null && loca != null) {
      _glyf = GlyfTable(
        glyf,
        loca,
        longOffsets: head?.i16(50) == 1,
        numGlyphs: glyphCount,
      );
    } else {
      final cff2 = _table('CFF2');
      final cff = cff2 ?? _table('CFF ');
      if (cff != null) {
        _cff = _lenient(
          () => CffTable(cff, cff2: cff2 != null, numGlyphs: glyphCount),
        );
      }
    }
    final fvar = _table('fvar');
    _variations = fvar == null
        ? null
        : _lenient(() => VariationTables.parse(fvar, _table('avar')));
    _coordinates = Float64List(axes.length);
    _interpolationCoordinates = Float64List(axes.length);
    final gvar = _table('gvar');
    final hvar = _table('HVAR');
    final mvar = _table('MVAR');
    _gvar = gvar == null || axes.isEmpty
        ? null
        : _lenient(
            () =>
                GvarTable(gvar, axisCount: axes.length, glyphCount: glyphCount),
          );
    _hvar = hvar == null || axes.isEmpty
        ? null
        : _lenient(() => HvarTable.parse(hvar, axisCount: axes.length));
    _mvar = mvar == null || axes.isEmpty
        ? null
        : _lenient(() => MvarTable.parse(mvar, axisCount: axes.length));
  }

  FontFace._instance(FontFace source, Map<String, double> coordinates)
    : _tables = source._tables,
      index = source.index {
    unitsPerEm = source.unitsPerEm;
    glyphCount = source.glyphCount;
    familyName = source.familyName;
    styleName = source.styleName;
    weight = source.weight;
    italic = source.italic;
    _advances = source._advances;
    _leftSideBearings = source._leftSideBearings;
    _cmap = source._cmap;
    _glyf = source._glyf;
    _cff = source._cff;
    _variations = source._variations;
    _gvar = source._gvar;
    _hvar = source._hvar;
    _mvar = source._mvar;
    _defaultMetrics = source._defaultMetrics;
    _coordinates = _variations?.normalize(coordinates) ?? Float64List(0);
    _interpolationCoordinates =
        _variations?.normalizeForInterpolation(coordinates) ?? Float64List(0);
    double delta(String tag) =>
        _mvar?.delta(tag, _interpolationCoordinates) ?? 0;
    final base = _defaultMetrics;
    metrics = FontMetrics(
      ascender: base.ascender + delta('hasc'),
      descender: base.descender + delta('hdsc'),
      lineGap: base.lineGap + delta('hlgp'),
      capHeight: base.capHeight + delta('cpht'),
      xHeight: base.xHeight + delta('xhgt'),
      underlinePosition: base.underlinePosition + delta('undo'),
      underlineThickness: base.underlineThickness + delta('unds'),
      strikeoutPosition: base.strikeoutPosition + delta('stro'),
      strikeoutThickness: base.strikeoutThickness + delta('strs'),
    );
  }

  /// The faces in a font file: one for a plain font, or each face of a
  /// collection or Mac resource-fork suitcase.
  static int countIn(Uint8List bytes) {
    final data = FontBytes(ByteData.sublistView(decodeWebFont(bytes)));
    final magic = data.u32(0);
    if (magic == tagOf('ttcf')) return data.u32(8);
    if (magic == _resourceForkMagic) return _resourceForkFaces(data).length;
    return 1;
  }

  // A resource fork's data offset, which suitcase fonts always set to 256.
  static const _resourceForkMagic = 0x100;

  // The sfnt resources of a Mac resource fork, in stored order.
  //
  // Inside Macintosh: More Macintosh Toolbox, Resource Manager, resource
  // fork format.
  static List<FontBytes> _resourceForkFaces(FontBytes data) {
    data.check(0, 16);
    final dataOffset = data.u32(0);
    final map = data.u32(4);
    data.check(map, 28);
    final typeList = map + data.u16(map + 24);
    final typeCount = data.u16(typeList) + 1;
    data.check(typeList + 2, typeCount * 8);
    for (var i = 0; i < typeCount; i++) {
      final type = typeList + 2 + i * 8;
      if (data.u32(type) != tagOf('sfnt')) continue;
      final count = data.u16(type + 4) + 1;
      final records = typeList + data.u16(type + 6);
      data.check(records, count * 12);
      final faces = <FontBytes>[];
      for (var r = 0; r < count; r++) {
        // Each resource is its length followed by an sfnt.
        final start = dataOffset + data.u24(records + r * 12 + 5);
        faces.add(data.sub(start + 4, data.u32(start)));
      }
      return faces;
    }
    return const [];
  }

  /// Parses face [index] of a TrueType or OpenType font file or collection.
  ///
  /// Throws [FontFormatException] for malformed data or an unsupported
  /// container. WOFF and WOFF2 are decoded before parsing.
  factory FontFace.parse(Uint8List bytes, {int index = 0}) {
    var data = FontBytes(ByteData.sublistView(decodeWebFont(bytes)));
    var offset = 0;
    final magic = data.u32(0);
    if (magic == _resourceForkMagic) {
      final faces = _resourceForkFaces(data);
      if (index < 0 || index >= faces.length) {
        throw RangeError.range(index, 0, faces.length - 1, 'index');
      }
      data = faces[index];
    } else if (magic == tagOf('ttcf')) {
      final count = data.u32(8);
      data.check(12, count * 4);
      if (index < 0 || index >= count) {
        throw RangeError.range(index, 0, count - 1, 'index');
      }
      offset = data.u32(12 + index * 4);
    } else if (index != 0) {
      throw RangeError.range(index, 0, 0, 'index');
    }
    final version = data.u32(offset);
    if (version != 0x00010000 &&
        version != tagOf('true') &&
        version != tagOf('OTTO')) {
      throw FontFormatException(
        'not an sfnt (version 0x${version.toRadixString(16)})',
      );
    }
    final count = data.u16(offset + 4);
    data.check(offset + 12, count * 16);
    final tables = <int, FontBytes>{};
    for (var i = 0; i < count; i++) {
      final r = offset + 12 + i * 16;
      final tag = data.u32(r);
      final start = data.u32(r + 8), length = data.u32(r + 12);
      // A table that runs past the file keeps the bytes that exist, and one
      // starting past it is empty, as the reference reads them.
      final from = math.min(start, data.length);
      tables[tag] = data.sub(from, math.min(length, data.length - from));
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

  /// Variation axes in their font-defined order, empty for static fonts.
  List<VariationAxis> get axes => _variations?.axes ?? const [];

  /// Named variation locations declared by the font.
  List<NamedInstance> get namedInstances =>
      _variations?.namedInstances ?? const [];

  /// The instance's normalized F2DOT14 coordinates in [axes] order.
  ///
  /// The returned copy can be changed without affecting this face.
  Float64List get normalizedCoordinates => Float64List.fromList(_coordinates);

  /// Creates an instance sharing this face's parsed tables.
  ///
  /// Unknown tags are ignored and omitted axes use their defaults. Each
  /// instance has its own outline cache. Reinstancing uses the font defaults,
  /// rather than inheriting this face's current coordinates.
  FontFace instance(Map<String, double> coordinates) =>
      FontFace._instance(this, coordinates);

  /// The horizontal metric variation store, available to package readers.
  ItemVariationStore? get horizontalVariationStore => _hvar?.store;

  /// The global metric variation store, available to package readers.
  ItemVariationStore? get metricVariationStore => _mvar?.store;

  /// Normalized coordinates retaining precision for delta interpolation.
  Float64List get interpolationCoordinates =>
      Float64List.fromList(_interpolationCoordinates);

  late final Uint16List _advances;
  late final Int16List _leftSideBearings;
  late final FontMetrics _defaultMetrics;
  late final VariationTables? _variations;
  late final GvarTable? _gvar;
  late final HvarTable? _hvar;
  late final MvarTable? _mvar;
  late final Float64List _coordinates;
  late final Float64List _interpolationCoordinates;
  CharacterMap? _cmap;
  GlyfTable? _glyf;
  CffTable? _cff;
  final Map<int, GlyphOutline> _outlines = {};
  final Map<int, double> _instanceAdvances = {};
  final Set<int> _overlapping = {};

  /// Whether this reader can decode the face's outlines.
  bool get hasOutlines => _glyf != null || _cff != null;

  /// Whether the face has a table with [tag].
  bool hasTable(String tag) => _tables.containsKey(tagOf(tag));

  /// Whether the face draws color glyphs (`COLR`, `CBDT`, `sbix` or
  /// `SVG `), as emoji fonts do.
  late final bool hasColorGlyphs =
      hasTable('COLR') ||
      hasTable('CBDT') ||
      hasTable('sbix') ||
      hasTable('SVG ');

  /// The raw bytes of the table with [tag], or null.
  ByteData? tableBytes(String tag) => _tables[tagOf(tag)]?.data;

  late final _colorGlyphs = ColorGlyphs(this);

  /// Paints [glyph] as color operations in font units, with y up.
  ///
  /// Missing color data falls back to its outline in [foreground], packed
  /// as ARGB. [ppem] selects a bitmap strike, with zero choosing the largest.
  void paintGlyph(
    int glyph,
    GlyphPainter painter, {
    int palette = 0,
    int foreground = 0xff000000,
    int? ppem,
  }) => _colorGlyphs.paint(glyph, painter, palette, foreground, ppem ?? 0);

  /// Whether [glyph] has supported color layers or a bitmap image.
  bool isColorGlyph(int glyph) => _colorGlyphs.hasGlyph(glyph);

  /// The font's CPAL palettes, with entries packed as ARGB.
  List<List<int>> get colorPalettes => _colorGlyphs.palettes;

  /// The glyph for [codePoint], or 0 (`.notdef`) when the face lacks it.
  int glyphOf(int codePoint) {
    // A direct-mapped cache of recent lookups: code points, then glyphs.
    final cache = _glyphCache;
    final slot = (codePoint ^ (codePoint >> 8)) & 0xff;
    if (cache[slot] == codePoint) return cache[slot + 256];
    final glyph = _cmap?.glyphOf(codePoint) ?? 0;
    cache[slot] = codePoint;
    cache[slot + 256] = glyph;
    return glyph;
  }

  late final Int32List _glyphCache = Int32List(512)..fillRange(0, 256, -1);

  /// The glyph for a Unicode variation sequence, or null when unsupported.
  int? variationGlyphOf(int codePoint, int selector) =>
      _variationMap?.glyphOf(codePoint, selector, glyphOf);

  late final VariationCharacterMap? _variationMap = _table('cmap') == null
      ? null
      : VariationCharacterMap.parse(_table('cmap')!);

  /// The stored post name, then the name-keyed CFF charset name, or null.
  String? glyphName(int glyph) {
    if (glyph < 0 || glyph >= glyphCount) return null;
    // An empty stored name counts as none.
    final post = _postNames?.glyphName(glyph);
    if (post != null && post.isNotEmpty) return post;
    final cff = _cff?.glyphName(glyph);
    return cff == null || cff.isEmpty ? null : cff;
  }

  late final PostGlyphNames? _postNames = _table('post') == null
      ? null
      : PostGlyphNames.parse(_table('post')!);

  /// The horizontal advance of [glyph] in font units.
  double advanceOf(int glyph) {
    if (glyph < 0 || glyph >= glyphCount) return 0;
    return _instanceAdvances.putIfAbsent(glyph, () {
      if (_hvar != null) {
        return _advances[glyph] +
            _hvar.advanceDelta(glyph, _interpolationCoordinates);
      }
      if (_gvar == null || _glyf == null) return _advances[glyph].toDouble();
      final delta = _glyf!.advanceDelta(
        glyph,
        _gvar,
        _interpolationCoordinates,
      );
      return (_advances[glyph] + delta + 0.5).floorToDouble();
    });
  }

  /// The outline of [glyph] in font units, y up, empty for a glyph with no
  /// contours (a space) or one this reader cannot decode.
  GlyphOutline outline(int glyph) {
    final cached = _outlines[glyph];
    if (cached != null) return cached;
    final points = _glyf?.points(
      glyph,
      variations: _gvar,
      coordinates: _interpolationCoordinates,
    );
    var outline = points == null
        ? _cff?.outline(glyph, _interpolationCoordinates) ?? GlyphOutline.empty
        : outlineOfGlyfPoints(points);
    if (_gvar != null && points != null && !_glyf!.isComposite(glyph)) {
      final offset =
          (_leftSideBearings[glyph] -
                  _glyf!.xMin(glyph) -
                  points.phantomLeftDelta +
                  0.5)
              .floorToDouble();
      if (offset != 0) outline = outline.transformed(1, 0, 0, 1, offset, 0);
    }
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

  // An empty table reads as absent, except that an empty glyf with a loca
  // still holds empty glyphs.
  FontBytes? _table(String tag) {
    final table = _tables[tagOf(tag)];
    return table == null || table.length == 0 ? null : table;
  }

  // A malformed optional table reads as absent, as the reference's
  // sanitizer drops it.
  static T? _lenient<T>(T Function() parse) {
    try {
      return parse();
    } on FontFormatException {
      return null;
    }
  }

  // Reads advances and left side bearings as leniently as the reference:
  // records past the table read as zero, and with no metrics table at all
  // every advance is half an em.
  void _readHorizontalMetrics(int longCount, FontBytes? hmtx) {
    var length = hmtx == null ? 0 : hmtx.length - hmtx.length % 2;
    if (longCount > length ~/ 4) longCount = length ~/ 4;
    length -= longCount * 4;
    var bearingCount = math.max(glyphCount, longCount);
    if ((bearingCount - longCount) * 2 > length) {
      bearingCount = longCount + length ~/ 2;
    }
    length -= (bearingCount - longCount) * 2;
    if (longCount == 0) bearingCount = 0;
    final missingAdvance = bearingCount + length ~/ 2 == 0
        ? unitsPerEm ~/ 2
        : 0;
    _advances = Uint16List(glyphCount);
    _leftSideBearings = Int16List(glyphCount);
    for (var g = 0; g < glyphCount; g++) {
      if (g >= bearingCount) {
        _advances[g] = missingAdvance;
        continue;
      }
      _advances[g] = hmtx!.u16(math.min(g, longCount - 1) * 4);
      _leftSideBearings[g] = hmtx.i16(
        g < longCount ? g * 4 + 2 : longCount * 4 + (g - longCount) * 2,
      );
    }
  }

  // The string for [nameId], preferring Windows English, then any Unicode
  // record, then Mac Roman.
  static String? _name(FontBytes name, int nameId) {
    final count = name.u16(2);
    name.check(6, count * 12);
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
