import '../font/font_data.dart';
import '../font/font_face.dart';
import '../opentype/gdef.dart';
import '../opentype/gpos.dart';
import '../opentype/gsub.dart';
import '../opentype/kern_table.dart';
import '../opentype/layout_common.dart';
import '../unicode/unicode_properties.dart';

final _wordByWord = Expando<bool>();

/// Whether text in [face] shapes the same word by word as in one run, when
/// it is split after spaces at grapheme boundaries.
///
/// True when the space glyph, and anything a single substitution turns it
/// into, cannot reach across a word boundary: it starts no pair, kern pair
/// or cursive attachment, takes part in no ligature or contextual rule, and
/// no lookup that could match across it skips it. Anything this cannot
/// prove, such as class-based legacy kerning, answers false.
bool canShapeWordByWord(FontFace face) =>
    _wordByWord[face] ??= _spaceIsInert(face);

/// Makes [canShapeWordByWord] false for [face] from now on, for a face
/// found to behave differently word by word while shaping.
void disableWordByWord(FontFace face) => _wordByWord[face] = false;

// Arabic letters and presentation forms, from which shaping builds its own
// ligature lookups when a font has no GSUB.
const _arabicFallbackRanges = [
  (0x0600, 0x06ff),
  (0x0750, 0x077f),
  (0x08a0, 0x08ff),
  (0xfb50, 0xfdff),
  (0xfe70, 0xfeff),
];

bool _spaceIsInert(FontFace face) {
  final space = face.glyphOf(0x20);
  if (space == 0) return false;
  // A space glyph shared with Arabic letters would join the lookups shaping
  // synthesizes for them.
  for (final (first, last) in _arabicFallbackRanges) {
    for (var cp = first; cp <= last; cp++) {
      if (face.glyphOf(cp) == space) return false;
    }
  }
  try {
    final gsub = gsubTableOf(face);
    final gpos = gposTableOf(face);
    final spaces = _spaceClosure(space, gsub);
    final spaceClasses = {
      for (final glyph in spaces)
        gdefTableOf(face)?.glyphClassDef?.classOf(glyph) ?? 0,
    };
    bool reaches(int flag, List<LayoutSubtable?> subtables) {
      for (final subtable in subtables) {
        if (subtable == null || _local(subtable)) continue;
        if (_skipsSpace(flag, spaceClasses)) return true;
        if (_reaches(subtable, spaces)) return true;
      }
      return false;
    }

    if (gsub != null) {
      for (var i = 0; i < gsub.lookupCount; i++) {
        final lookup = gsub.lookup(i);
        if (lookup != null && reaches(lookup.flag, lookup.subtables)) {
          return false;
        }
      }
    }
    if (gpos != null) {
      for (var i = 0; i < gpos.lookupCount; i++) {
        final lookup = gpos.lookup(i);
        if (lookup != null && reaches(lookup.flag, lookup.subtables)) {
          return false;
        }
      }
    }
    final kern = kernTableOf(face);
    if (kern != null) {
      for (final subtable in kern.subtables) {
        final data = subtable?.data;
        if (data == null) continue;
        if (data is! KernPairs) return false;
        for (final pair in data.pairs) {
          if (spaces.contains(pair.left)) return false;
        }
      }
    }
  } on FontFormatException {
    return false;
  }
  return true;
}

// The space glyph and every glyph single, multiple or alternate
// substitutions can turn it into.
Set<int> _spaceClosure(int space, GsubTable? gsub) {
  final glyphs = {space};
  if (gsub == null) return glyphs;
  var grew = true;
  while (grew) {
    grew = false;
    for (var i = 0; i < gsub.lookupCount; i++) {
      final lookup = gsub.lookup(i);
      if (lookup == null) continue;
      for (final subtable in lookup.subtables) {
        final outputs = switch (subtable) {
          SingleSubstitution s => _singleOutputs(s, glyphs),
          MultipleSubstitution s => _listOutputs(
            s.coverage,
            s.sequences,
            glyphs,
          ),
          AlternateSubstitution s => _listOutputs(
            s.coverage,
            s.alternateSets,
            glyphs,
          ),
          _ => const <int>[],
        };
        for (final glyph in outputs) {
          if (glyphs.add(glyph)) grew = true;
        }
      }
    }
  }
  return glyphs;
}

Iterable<int> _singleOutputs(SingleSubstitution s, Set<int> glyphs) sync* {
  for (final glyph in glyphs.toList()) {
    final index = s.coverage?.indexOf(glyph) ?? -1;
    if (index < 0) continue;
    final delta = s.deltaGlyphId;
    if (delta != null) {
      yield (glyph + delta) & 0xffff;
    } else if (index < s.substitutes.length) {
      yield s.substitutes[index];
    }
  }
}

Iterable<int> _listOutputs(
  Coverage? coverage,
  List<List<int>?> lists,
  Set<int> glyphs,
) sync* {
  for (final glyph in glyphs.toList()) {
    final index = coverage?.indexOf(glyph) ?? -1;
    if (index < 0 || index >= lists.length) continue;
    yield* lists[index] ?? const <int>[];
  }
}

// Single-glyph lookups and mark attachment act inside a word: a piece
// never starts with a mark.
bool _local(LayoutSubtable subtable) =>
    subtable is SingleSubstitution ||
    subtable is MultipleSubstitution ||
    subtable is AlternateSubstitution ||
    subtable is SinglePositioning ||
    subtable is MarkBasePositioning ||
    subtable is MarkLigaturePositioning ||
    subtable is MarkMarkPositioning;

// Whether a lookup's flags skip glyphs of the space's class, so it could
// match across a space.
bool _skipsSpace(int flag, Set<int> classes) =>
    (classes.contains(1) && flag & LookupFlags.ignoreBaseGlyphs != 0) ||
    (classes.contains(2) && flag & LookupFlags.ignoreLigatures != 0) ||
    (classes.contains(3) && flag & LookupFlags.ignoreMarks != 0);

bool _covers(Coverage? coverage, Set<int> glyphs) {
  if (coverage == null) return false;
  for (final glyph in glyphs) {
    if (coverage.indexOf(glyph) >= 0) return true;
  }
  return false;
}

bool _anyIn(List<int> values, Set<int> wanted) {
  for (final value in values) {
    if (wanted.contains(value)) return true;
  }
  return false;
}

// Whether a multiple-glyph subtable can put a space glyph in a sequence
// that reaches past it.
bool _reaches(LayoutSubtable subtable, Set<int> spaces) {
  switch (subtable) {
    case LigatureSubstitution s:
      if (_covers(s.coverage, spaces)) return true;
      for (final set in s.ligatureSets) {
        for (final ligature in set ?? const <Ligature?>[]) {
          if (ligature != null && _anyIn(ligature.components, spaces)) {
            return true;
          }
        }
      }
      return false;
    case ReverseChainedSingleSubstitution s:
      return _covers(s.coverage, spaces) ||
          s.backtrackCoverages.any((c) => _covers(c, spaces)) ||
          s.lookaheadCoverages.any((c) => _covers(c, spaces));
    case PairPositioning1 s:
      return _covers(s.coverage, spaces);
    case PairPositioning2 s:
      return _covers(s.coverage, spaces);
    case CursivePositioning s:
      return _covers(s.coverage, spaces);
    case ContextSubtable s:
      return _contextReaches(s, spaces);
    case ChainedContextSubtable s:
      return _chainedReaches(s, spaces);
    default:
      // A subtable type this check does not know might reach.
      return true;
  }
}

bool _contextReaches(ContextSubtable s, Set<int> spaces) {
  switch (s.format) {
    case 1:
      if (_covers(s.coverage, spaces)) return true;
      for (final set in s.ruleSets) {
        for (final rule in set ?? const <SequenceRule?>[]) {
          if (rule != null && _anyIn(rule.input, spaces)) return true;
        }
      }
      return false;
    case 2:
      if (_covers(s.coverage, spaces)) return true;
      final classes = {for (final g in spaces) s.classDef?.classOf(g) ?? 0};
      for (final set in s.ruleSets) {
        for (final rule in set ?? const <SequenceRule?>[]) {
          if (rule != null && _anyIn(rule.input, classes)) return true;
        }
      }
      return false;
    default:
      return s.coverages.any((c) => _covers(c, spaces));
  }
}

bool _chainedReaches(ChainedContextSubtable s, Set<int> spaces) {
  switch (s.format) {
    case 1:
      if (_covers(s.coverage, spaces)) return true;
      for (final set in s.ruleSets) {
        for (final rule in set ?? const <ChainedSequenceRule?>[]) {
          if (rule == null) continue;
          if (_anyIn(rule.backtrack, spaces) ||
              _anyIn(rule.input, spaces) ||
              _anyIn(rule.lookahead, spaces)) {
            return true;
          }
        }
      }
      return false;
    case 2:
      if (_covers(s.coverage, spaces)) return true;
      Set<int> classesOf(ClassDef? classDef) => {
        for (final g in spaces) classDef?.classOf(g) ?? 0,
      };
      final backtrack = classesOf(s.backtrackClassDef);
      final input = classesOf(s.inputClassDef);
      final lookahead = classesOf(s.lookaheadClassDef);
      for (final set in s.ruleSets) {
        for (final rule in set ?? const <ChainedSequenceRule?>[]) {
          if (rule == null) continue;
          if (_anyIn(rule.backtrack, backtrack) ||
              _anyIn(rule.input, input) ||
              _anyIn(rule.lookahead, lookahead)) {
            return true;
          }
        }
      }
      return false;
    default:
      return s.backtrackCoverages.any((c) => _covers(c, spaces)) ||
          s.inputCoverages.any((c) => _covers(c, spaces)) ||
          s.lookaheadCoverages.any((c) => _covers(c, spaces));
  }
}

/// Where [canShapeWordByWord] lets a run split: after each run of spaces,
/// at a grapheme boundary, as UTF-16 indices from [start] to [end]
/// inclusive.
List<int> wordCuts(String text, int start, int end) {
  final cuts = [start];
  for (var i = start + 1; i < end; i++) {
    if (text.codeUnitAt(i - 1) != 0x20 || text.codeUnitAt(i) == 0x20) {
      continue;
    }
    var cp = text.codeUnitAt(i);
    if (cp >= 0xd800 && cp < 0xdc00 && i + 1 < end) {
      final low = text.codeUnitAt(i + 1);
      if (low >= 0xdc00 && low < 0xe000) {
        cp = 0x10000 + (cp - 0xd800) * 0x400 + (low - 0xdc00);
      }
    }
    final kind = UnicodeProperties.graphemeBreak(cp);
    if (kind == GraphemeBreak.extend ||
        kind == GraphemeBreak.zwj ||
        kind == GraphemeBreak.spacingMark) {
      continue;
    }
    cuts.add(i);
  }
  cuts.add(end);
  return cuts;
}
