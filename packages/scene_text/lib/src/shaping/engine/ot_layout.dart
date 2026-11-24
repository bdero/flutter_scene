import 'dart:math' as math;
import 'dart:typed_data';

import '../../opentype/gdef.dart';
import '../../opentype/gpos.dart';
import '../../opentype/gsub.dart';
import '../../opentype/layout_common.dart';
import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'glyph.dart';
import 'harfbuzz.dart';
import 'set_digest.dart';

part 'ot_layout_gsub.dart';
part 'ot_layout_gsub_would.dart';
part 'ot_layout_gpos.dart';
part 'ot_layout_gsubgpos.dart';

/// An ordered lookup and the feature mask selecting its input glyphs.
final class OtMapLookup {
  /// Creates a lookup application.
  const OtMapLookup(
    this.index,
    this.mask, {
    this.autoZwj = true,
    this.autoZwnj = true,
    this.random = false,
    this.perSyllable = false,
    this.shift = 0,
  });

  /// Index in the table's lookup list.
  final int index;

  /// Feature bits required on input glyphs.
  final int mask;

  /// Whether joiners are skipped while matching input.
  final bool autoZwj;

  /// Whether nonjoiners are skipped while matching context.
  final bool autoZwnj;

  /// Whether the maximum alternate value selects randomly.
  final bool random;

  /// Whether substitution matches stay within one syllable.
  final bool perSyllable;

  /// The least significant bit of the feature mask.
  final int shift;
}

const _baseGlyph = 2;
const _ligatureGlyph = 4;
const _markGlyph = 8;
const _substituted = 0x10;
const _ligated = 0x20;
const _multiplied = 0x40;
const _preserve = _substituted | _ligated | _multiplied;
const _maxContextLength = 64;
const _maxNestingLevel = 6;

final _layoutCaches = Expando<_LayoutCache>();

_LayoutCache _layoutCacheFor(ShapingFont font) =>
    _layoutCaches[font.face] ??= _LayoutCache(font);

final class _LayoutCache {
  _LayoutCache(ShapingFont font) : gdef = _readGlyphDefinition(font);
  _LayoutCache._(this.gdef);

  final GdefTable? gdef;
  final _accelerators = Map<Object, _LookupAccelerator>.identity();
  final _classMatchers = Map<ClassDef, _Matcher>.identity();
  final _coverageMatchers = Map<List<Coverage?>, _Matcher>.identity();
  final _validLigatureSets = Map<List<Ligature?>, bool>.identity();
  final _synthesizedLookups = Expando<_LayoutCache>();

  _LayoutCache synthesizedLookup(GsubLookup lookup) =>
      _synthesizedLookups[lookup] ??= _LayoutCache._(gdef);

  _LookupAccelerator acceleratorFor(
    Object lookup,
    List<LayoutSubtable?> subtables,
  ) => _accelerators[lookup] ??= _LookupAccelerator(subtables);

  _Matcher matchClass(ClassDef? classes) => classes == null
      ? _matchClassZero
      : _classMatchers[classes] ??= _Matcher(1, classes);

  _Matcher matchCoverage(List<Coverage?> coverages) =>
      _coverageMatchers[coverages] ??= _Matcher(2, null, coverages);

  bool validLigatures(List<Ligature?> ligatures) =>
      _validLigatureSets[ligatures] ??= !ligatures.any(
        (ligature) => ligature == null,
      );
}

final class _LookupAccelerator {
  _LookupAccelerator(List<LayoutSubtable?> tables) {
    for (final table in tables) {
      if (table == null) continue;
      final coverage = switch (table) {
        SingleSubstitution() => table.coverage,
        MultipleSubstitution() => table.coverage,
        AlternateSubstitution() => table.coverage,
        LigatureSubstitution() => table.coverage,
        ReverseChainedSingleSubstitution() => table.coverage,
        SinglePositioning() => table.coverage,
        PairPositioning1() => table.coverage,
        PairPositioning2() => table.coverage,
        CursivePositioning() => table.coverage,
        MarkBasePositioning() => table.markCoverage,
        MarkLigaturePositioning() => table.markCoverage,
        MarkMarkPositioning() => table.mark1Coverage,
        ContextSubtable() => table.coverage,
        ChainedContextSubtable() => table.coverage,
        _ => null,
      };
      if (coverage == null || coverage.ranges.isEmpty) continue;
      final subDigest = SetDigest();
      for (final range in coverage.ranges) {
        subDigest.addRange(range.first, range.last);
      }
      subtables.add(table);
      digests.add(subDigest);
      digest.union(subDigest);
    }
  }

  final SetDigest digest = SetDigest();
  final List<LayoutSubtable> subtables = [];
  final List<SetDigest> digests = [];

  bool applyGsub(_OtApplyContext context, int glyph) {
    if (subtables.length == 1) return context.applyGSUB(subtables[0]);
    for (var i = 0; i < subtables.length; i++) {
      if (digests[i].mayHave(glyph) && context.applyGSUB(subtables[i])) {
        return true;
      }
    }
    return false;
  }

  bool applyGpos(_OtApplyContext context, int glyph) {
    if (subtables.length == 1) return context.applyGPOS(subtables[0]);
    for (var i = 0; i < subtables.length; i++) {
      if (digests[i].mayHave(glyph) && context.applyGPOS(subtables[i])) {
        return true;
      }
    }
    return false;
  }
}

int _glyphProps(GdefTable? gdef, int glyph) {
  final klass = gdef?.glyphClassDef?.classOf(glyph) ?? 0;
  return (klass >= 1 && klass <= 3 ? 1 << klass : 0) |
      (klass == 3 ? ((gdef?.markAttachClassDef?.classOf(glyph) ?? 0) << 8) : 0);
}

/// Initializes glyph classes before substitution.
void layoutSubstituteStart(ShapingFont font, ShapingBuffer buffer) {
  final gdef = _gdefFor(font);
  for (final info in buffer.info) {
    info.ligProps = 0;
    info.glyphProps = gdef?.glyphClassDef == null
        ? (info.generalCategory == GeneralCategory.nonspacingMark &&
                  !info.isDefaultIgnorable
              ? _markGlyph
              : _baseGlyph)
        : _glyphProps(gdef, info.glyph);
  }
}

/// Applies an ordered substitution stage.
void applyGsub(
  ShapingFont font,
  ShapingBuffer buffer,
  List<OtMapLookup> lookups,
) {
  if (lookups.isEmpty || buffer.info.isEmpty) return;
  final table = gsubTableOf(font.face);
  if (table == null) return;
  final c = _OtApplyContext(font, buffer, false);
  for (final descriptor in lookups) {
    if (buffer.maxOps <= 0) break;
    final lookup = table.lookup(descriptor.index);
    if (lookup == null) continue;
    _applyGsubLookup(c, lookup, descriptor);
  }
}

/// Applies a synthesized substitution lookup with the standard matcher.
void applyGsubLookup(
  ShapingFont font,
  ShapingBuffer buffer,
  GsubLookup lookup,
  OtMapLookup descriptor,
) {
  if (buffer.info.isEmpty) return;
  final cache = _layoutCacheFor(font).synthesizedLookup(lookup);
  _applyGsubLookup(
    _OtApplyContext._(font, buffer, false, cache),
    lookup,
    descriptor,
  );
}

void _applyGsubLookup(
  _OtApplyContext c,
  GsubLookup lookup,
  OtMapLookup descriptor,
) {
  final buffer = c.buffer;
  if (buffer.maxOps <= 0) return;
  final accelerator = c.cache.acceleratorFor(lookup, lookup.subtables);
  if (!accelerator.digest.mayIntersects(buffer.digest)) {
    final count = buffer.info.length > buffer.maxLen ? 1 : buffer.info.length;
    buffer.maxOps = math.max(0, buffer.maxOps - count);
    return;
  }
  c.descriptor = descriptor;
  c.lookupProps = lookup.flag;
  c.markFilteringSet = lookup.markFilteringSet;
  final checkProperties = lookup.flag & 0xff1e != 0;
  final reverse = lookup.type == 8;
  c.idx = reverse ? buffer.info.length - 1 : 0;
  // TODO(text-shaper-speed): Specialize apply loops by lookup type to reduce dispatch.
  while (c.idx >= 0 && c.idx < buffer.info.length && buffer.maxOps > 0) {
    final old = c.idx;
    final info = buffer.info[old];
    var applied = false;
    if (info.mask & descriptor.mask != 0 &&
        accelerator.digest.mayHave(info.glyph) &&
        (!checkProperties || c.checkGlyphProperty(info))) {
      applied = accelerator.applyGsub(c, info.glyph);
    }
    buffer.maxOps--;
    if (reverse) {
      c.idx = old - 1;
    } else if (!applied) {
      c.idx = old + 1;
    }
    if (buffer.info.length > buffer.maxLen) return;
  }
}

/// Applies an ordered positioning stage.
void applyGpos(
  ShapingFont font,
  ShapingBuffer buffer,
  List<OtMapLookup> lookups,
) {
  if (lookups.isEmpty || buffer.info.isEmpty) return;
  final table = gposTableOf(font.face);
  if (table == null) return;
  final c = _OtApplyContext(font, buffer, true);
  for (final descriptor in lookups) {
    if (buffer.maxOps <= 0) break;
    final lookup = table.lookup(descriptor.index);
    if (lookup == null) continue;
    final accelerator = c.cache.acceleratorFor(lookup, lookup.subtables);
    if (!accelerator.digest.mayIntersects(buffer.digest)) {
      buffer.maxOps = math.max(0, buffer.maxOps - buffer.info.length);
      continue;
    }
    c.descriptor = descriptor;
    c.lookupProps = lookup.flag;
    c.markFilteringSet = lookup.markFilteringSet;
    final checkProperties = lookup.flag & 0xff1e != 0;
    c.idx = 0;
    while (c.idx < buffer.info.length && buffer.maxOps > 0) {
      final old = c.idx;
      final info = buffer.info[old];
      var applied = false;
      if (info.mask & descriptor.mask != 0 &&
          accelerator.digest.mayHave(info.glyph) &&
          (!checkProperties || c.checkGlyphProperty(info))) {
        applied = accelerator.applyGpos(c, info.glyph);
      }
      buffer.maxOps--;
      if (!applied || c.idx <= old) c.idx = old + 1;
    }
  }
}

int _ligID(GlyphInfo info) => info.ligProps >> 5;
int _ligComp(GlyphInfo info) =>
    info.ligProps & 0x10 != 0 ? 0 : info.ligProps & 15;
int _ligNumComps(GlyphInfo info) =>
    info.glyphProps & _ligatureGlyph != 0 && info.ligProps & 0x10 != 0
    ? info.ligProps & 15
    : 1;
int _ligNumCompsInLigation(GlyphInfo info) =>
    info.glyphProps & _multiplied != 0 && _ligComp(info) != 0
    ? 0
    : _ligNumComps(info);
void _setLigMark(GlyphInfo info, int id, int comp) =>
    info.ligProps = id << 5 | comp & 15;

final _floatScratch = Float32List(1);
double _float32(num value) {
  _floatScratch[0] = value.toDouble();
  return _floatScratch[0];
}

int _roundFloat(double value) => shapingRound(value);

GdefTable? _gdefFor(ShapingFont font) => _layoutCacheFor(font).gdef;

GdefTable? _readGlyphDefinition(ShapingFont font) {
  final face = font.face;
  final key = (
    face.tableBytes('GDEF')?.lengthInBytes ?? 0,
    face.tableBytes('GSUB')?.lengthInBytes ?? 0,
    face.tableBytes('GPOS')?.lengthInBytes ?? 0,
  );
  return _invalidGlyphClasses.contains(key) ? null : gdefTableOf(face);
}

// Legacy class assignments that incorrectly suppress spacing glyphs.
const _invalidGlyphClasses = <(int, int, int)>{
  (442, 2874, 42038),
  (430, 2874, 40662),
  (442, 2874, 39116),
  (430, 2874, 39374),
  (490, 3046, 41638),
  (478, 3046, 41902),
  (898, 12554, 46470),
  (910, 12566, 47732),
  (928, 23298, 59332),
  (940, 23310, 60732),
  (964, 23836, 60072),
  (976, 23832, 61456),
  (994, 24474, 60336),
  (1006, 24470, 61740),
  (1006, 24576, 61346),
  (1018, 24572, 62828),
  (1006, 24576, 61352),
  (1018, 24572, 62834),
  (832, 7324, 47162),
  (844, 7302, 45474),
  (180, 13054, 7254),
  (192, 12638, 7254),
  (192, 12690, 7254),
  (188, 248, 3852),
  (188, 264, 3426),
  (1058, 47032, 11818),
  (1046, 47030, 12600),
  (1058, 71796, 16770),
  (1046, 71790, 17862),
  (1046, 71788, 17112),
  (1058, 71794, 17514),
  (1330, 109904, 57938),
  (1330, 109904, 58972),
  (1004, 59092, 14836),
  (588, 5078, 14418),
  (588, 5078, 14238),
  (894, 17162, 33960),
  (894, 17154, 34472),
  (816, 7868, 17052),
  (816, 7868, 17138),
};
