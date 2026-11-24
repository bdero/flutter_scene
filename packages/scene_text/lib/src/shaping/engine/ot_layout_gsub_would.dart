part of 'ot_layout.dart';

/// Whether a substitution lookup matches exactly the supplied input glyphs.
///
/// With [zeroContext], chained rules must have no backtrack or lookahead.
bool otLayoutLookupWouldSubstitute(
  ShapingFont font,
  int lookupIndex,
  List<int> glyphs,
  bool zeroContext,
) {
  if (glyphs.isEmpty) return false;
  final lookup = gsubTableOf(font.face)?.lookup(lookupIndex);
  if (lookup == null) return false;
  final context = _WouldApplyContext(glyphs, zeroContext);
  for (final table in lookup.subtables) {
    if (table != null && context.wouldApplyGSUB(table)) return true;
  }
  return false;
}

final class _WouldApplyContext {
  _WouldApplyContext(this.glyphs, this.zeroContext);

  final List<int> glyphs;
  final bool zeroContext;

  bool wouldApplyGSUB(LayoutSubtable table) {
    final coverage = switch (table) {
      SingleSubstitution() => table.coverage,
      MultipleSubstitution() => table.coverage,
      AlternateSubstitution() => table.coverage,
      LigatureSubstitution() => table.coverage,
      ContextSubtable() => table.coverage,
      ChainedContextSubtable() => table.coverage,
      ReverseChainedSingleSubstitution() => table.coverage,
      _ => null,
    };
    var index = coverage?.indexOf(glyphs.first) ?? -1;
    if (index < 0) return false;
    switch (table) {
      case SingleSubstitution():
      case MultipleSubstitution():
      case AlternateSubstitution():
      case ReverseChainedSingleSubstitution():
        return glyphs.length == 1;
      case LigatureSubstitution():
        if (index >= table.ligatureSets.length) return false;
        for (final ligature
            in table.ligatureSets[index] ?? const <Ligature?>[]) {
          if (ligature != null &&
              wouldMatchInput(ligature.components, _matchGlyph)) {
            return true;
          }
        }
        return false;
      case ContextSubtable():
        if (table.format == 3) {
          return wouldMatchInput(
            _indices(1, table.coverages.length),
            _matchCoverage(table.coverages),
          );
        }
        final match = table.format == 2
            ? _matchClass(table.classDef)
            : _matchGlyph;
        if (table.format == 2) {
          index = table.classDef?.classOf(glyphs.first) ?? 0;
        }
        if (index >= table.ruleSets.length) return false;
        for (final rule in table.ruleSets[index] ?? const <SequenceRule?>[]) {
          if (rule != null && wouldMatchInput(rule.input, match)) return true;
        }
        return false;
      case ChainedContextSubtable():
        if (table.format == 3) {
          if (zeroContext &&
              (table.backtrackCoverages.isNotEmpty ||
                  table.lookaheadCoverages.isNotEmpty)) {
            return false;
          }
          return wouldMatchInput(
            _indices(1, table.inputCoverages.length),
            _matchCoverage(table.inputCoverages),
          );
        }
        final match = table.format == 2
            ? _matchClass(table.inputClassDef)
            : _matchGlyph;
        if (table.format == 2) {
          index = table.inputClassDef?.classOf(glyphs.first) ?? 0;
        }
        if (index >= table.ruleSets.length) return false;
        for (final rule
            in table.ruleSets[index] ?? const <ChainedSequenceRule?>[]) {
          if (rule == null ||
              zeroContext &&
                  (rule.backtrack.isNotEmpty || rule.lookahead.isNotEmpty)) {
            continue;
          }
          if (wouldMatchInput(rule.input, match)) return true;
        }
        return false;
    }
    return false;
  }

  bool wouldMatchInput(List<int> input, _Matcher match) {
    if (glyphs.length != input.length + 1) return false;
    for (var i = 0; i < input.length; i++) {
      if (!match(glyphs[i + 1], input[i])) return false;
    }
    return true;
  }
}
