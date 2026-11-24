part of 'ot_layout.dart';

typedef _Matcher = bool Function(int glyph, int value);

bool _matchGlyph(int glyph, int value) => glyph == value;
_Matcher _matchClass(ClassDef? classes) =>
    (glyph, value) => (classes?.classOf(glyph) ?? 0) == value;
_Matcher _matchCoverage(List<Coverage?> coverages) =>
    (glyph, value) =>
        value >= 0 &&
        value < coverages.length &&
        (coverages[value]?.indexOf(glyph) ?? -1) >= 0;
List<int> _indices(int start, int end) => [for (var i = start; i < end; i++) i];

final class _OtApplyContext {
  _OtApplyContext(this.font, this.buffer, this.positioning)
    : gdef = _gdefFor(font),
      hasNonzeroCoords = font.normalizedCoords.any((value) => value != 0);

  final ShapingFont font;
  final ShapingBuffer buffer;
  final bool positioning;
  final GdefTable? gdef;
  final bool hasNonzeroCoords;
  OtMapLookup descriptor = const OtMapLookup(0, 1);
  int lookupProps = 0;
  int? markFilteringSet;
  int idx = 0;
  int nestingLevel = 0;
  int randomState = 1;
  int lastBase = -1;
  int lastBaseUntil = 0;
  // TODO(text-shaper-speed): Reuse match arrays across lookup recursion.
  List<int> matchPositions = [];
  int matchEnd = 0;

  bool checkGlyphProperty(GlyphInfo info, [int? flags]) {
    final props = flags ?? lookupProps;
    if (info.glyphProps & props & 14 != 0) return false;
    if (info.glyphProps & _markGlyph == 0) return true;
    if (props & LookupFlags.useMarkFilteringSet != 0) {
      final sets = gdef?.markGlyphSets;
      final set = markFilteringSet;
      return sets != null &&
          set != null &&
          set < sets.length &&
          (sets[set]?.indexOf(info.glyph) ?? -1) >= 0;
    }
    return props & 0xff00 == 0 || props & 0xff00 == info.glyphProps & 0xff00;
  }

  int maySkip(GlyphInfo info, bool context, [int? flags]) {
    if (!checkGlyphProperty(info, flags)) return 2;
    final ignoreZwnj = positioning || (context && descriptor.autoZwnj);
    final ignoreZwj = context || descriptor.autoZwj;
    if (info.isDefaultIgnorable &&
        (ignoreZwnj || !info.isZwnj) &&
        (ignoreZwj || !info.isZwj) &&
        (positioning || !info.isHidden)) {
      return 1;
    }
    return 0;
  }

  /// Returns a match or the boundary where the search failed.
  (bool, int) next(
    int from,
    int step, {
    bool context = false,
    _Matcher? match,
    int value = 0,
    int? flags,
  }) {
    final info = buffer.info;
    for (var at = from + step; at >= 0 && at < info.length; at += step) {
      if (--buffer.maxOps < 0) return (false, step > 0 ? info.length : 0);
      final glyph = info[at];
      final skip = maySkip(glyph, context, flags);
      if (skip == 2) continue;
      final syllable = info[idx].syllable;
      final maskMatches =
          (context || glyph.mask & descriptor.mask != 0) &&
          (positioning ||
              !descriptor.perSyllable ||
              syllable == 0 ||
              glyph.syllable == syllable);
      if (maskMatches && (match?.call(glyph.glyph, value) ?? skip == 0)) {
        return (true, at);
      }
      if (skip == 0) return (false, step > 0 ? at + 1 : math.max(1, at) - 1);
    }
    return (false, step > 0 ? info.length : 0);
  }

  void setGlyphClass(
    GlyphInfo info,
    int glyph, {
    int classGuess = 0,
    bool ligature = false,
    bool component = false,
  }) {
    var props = info.glyphProps | _substituted;
    if (ligature) props = (props | _ligated) & ~_multiplied;
    if (component) props |= _multiplied;
    if (gdef?.glyphClassDef != null) {
      props = props & _preserve | _glyphProps(gdef, glyph);
    } else if (classGuess != 0) {
      props = props & _preserve | classGuess;
    }
    info.glyphProps = props;
    info.glyph = glyph;
  }

  bool matchInput(List<int> input, _Matcher match) {
    matchPositions = [idx];
    matchEnd = idx + 1;
    if (input.length + 1 > _maxContextLength) return false;
    final first = buffer.info[idx];
    final firstID = _ligID(first), firstComp = _ligComp(first);
    var at = idx;
    for (final value in input) {
      final result = next(at, 1, match: match, value: value);
      if (!result.$1) {
        matchEnd = result.$2;
        return false;
      }
      at = result.$2;
      final current = buffer.info[at];
      final id = _ligID(current), comp = _ligComp(current);
      if (firstID != 0 && firstComp != 0) {
        if (firstID != id || firstComp != comp) {
          var base = idx - 1;
          while (base >= 0 &&
              _ligID(buffer.info[base]) == firstID &&
              _ligComp(buffer.info[base]) != 0) {
            base--;
          }
          if (base < 0 ||
              _ligID(buffer.info[base]) != firstID ||
              maySkip(buffer.info[base], false) != 2) {
            matchEnd = 0;
            return false;
          }
        }
      } else if (id != 0 && comp != 0 && id != firstID) {
        matchEnd = 0;
        return false;
      }
      matchPositions.add(at);
    }
    matchEnd = at + 1;
    return true;
  }

  (bool, int) matchBacktrack(List<int> values, _Matcher match) {
    var at = idx;
    for (final value in values) {
      final result = next(at, -1, context: true, match: match, value: value);
      if (!result.$1) return result;
      at = result.$2;
    }
    return (true, at);
  }

  (bool, int) matchLookahead(List<int> values, _Matcher match, int from) {
    var at = from - 1;
    for (final value in values) {
      final result = next(at, 1, context: true, match: match, value: value);
      if (!result.$1) return result;
      at = result.$2;
    }
    return (true, at + 1);
  }

  bool recurse(int lookupIndex) {
    if (nestingLevel >= _maxNestingLevel ||
        --buffer.maxOps < 0 ||
        idx >= buffer.info.length) {
      return false;
    }
    final savedProps = lookupProps, savedSet = markFilteringSet;
    final savedPositions = matchPositions, savedEnd = matchEnd;
    nestingLevel++;
    var applied = false;
    try {
      if (positioning) {
        final lookup = gposTableOf(font.face)?.lookup(lookupIndex);
        if (lookup == null) return false;
        lookupProps = lookup.flag;
        markFilteringSet = lookup.markFilteringSet;
        for (final sub in lookup.subtables) {
          if (sub != null && applyGPOS(sub)) {
            applied = true;
            break;
          }
        }
      } else {
        final lookup = gsubTableOf(font.face)?.lookup(lookupIndex);
        if (lookup == null) return false;
        lookupProps = lookup.flag;
        markFilteringSet = lookup.markFilteringSet;
        for (final sub in lookup.subtables) {
          if (sub != null && applyGSUB(sub)) {
            applied = true;
            break;
          }
        }
      }
      return applied;
    } finally {
      nestingLevel--;
      lookupProps = savedProps;
      markFilteringSet = savedSet;
      matchPositions = savedPositions;
      matchEnd = savedEnd;
    }
  }

  void applyLookup(List<SequenceLookupRecord> records) {
    var end = matchEnd;
    var positions = matchPositions;
    for (final record in records) {
      final sequence = record.sequenceIndex;
      if (sequence >= positions.length) continue;
      final originalLength = buffer.info.length;
      final at = positions[sequence];
      if (at >= originalLength || buffer.maxOps <= 0) continue;
      idx = at;
      if (!recurse(record.lookupListIndex)) continue;
      var delta = buffer.info.length - originalLength;
      if (delta == 0) continue;
      end += delta;
      if (end < at) {
        delta += at - end;
        end = at;
      }
      var nextIndex = sequence + 1;
      if (delta > 0) {
        if (positions.length + delta > _maxContextLength) break;
        positions.insertAll(nextIndex, [
          for (var j = 0; j < delta; j++) at + j + 1,
        ]);
        nextIndex += delta;
      } else {
        delta = math.max(delta, nextIndex - positions.length);
        positions.removeRange(nextIndex, nextIndex - delta);
      }
      for (var j = nextIndex; j < positions.length; j++) {
        positions[j] += delta;
      }
      matchPositions = positions;
    }
    idx = end.clamp(0, buffer.info.length);
  }

  bool contextApplyLookup(
    List<int> input,
    List<SequenceLookupRecord> records,
    _Matcher match,
  ) {
    if (input.length + 1 > _maxContextLength) return false;
    if (!matchInput(input, match)) {
      buffer.unsafeToConcat(idx, matchEnd);
      return false;
    }
    buffer.unsafeToBreak(idx, matchEnd);
    applyLookup(records);
    return true;
  }

  bool chainContextApplyLookup(
    List<int> backtrack,
    List<int> input,
    List<int> lookahead,
    List<SequenceLookupRecord> records,
    _Matcher backMatch,
    _Matcher inputMatch,
    _Matcher aheadMatch,
  ) {
    if (input.length + 1 > _maxContextLength) return false;
    if (!matchInput(input, inputMatch) || matchEnd == 0) {
      buffer.unsafeToConcat(idx, matchEnd);
      return false;
    }
    final ahead = matchLookahead(lookahead, aheadMatch, matchEnd);
    if (!ahead.$1) {
      buffer.unsafeToConcat(idx, ahead.$2);
      return false;
    }
    final back = matchBacktrack(backtrack, backMatch);
    if (!back.$1) {
      buffer.unsafeToConcat(back.$2, ahead.$2);
      return false;
    }
    buffer.unsafeToBreak(back.$2, ahead.$2);
    applyLookup(records);
    return true;
  }

  bool applyContext(ContextSubtable data) {
    final glyph = buffer.info[idx].glyph;
    var index = data.coverage?.indexOf(glyph) ?? -1;
    if (index < 0) return false;
    if (data.format == 3) {
      if (data.coverages.isEmpty) return false;
      return contextApplyLookup(
        _indices(1, data.coverages.length),
        data.lookupRecords,
        _matchCoverage(data.coverages),
      );
    }
    final match = data.format == 2 ? _matchClass(data.classDef) : _matchGlyph;
    if (data.format == 2) index = data.classDef?.classOf(glyph) ?? 0;
    if (index >= data.ruleSets.length) return false;
    for (final rule in data.ruleSets[index] ?? const <SequenceRule?>[]) {
      if (rule != null &&
          contextApplyLookup(rule.input, rule.lookupRecords, match)) {
        return true;
      }
    }
    return false;
  }

  bool applyChainedContext(ChainedContextSubtable data) {
    final glyph = buffer.info[idx].glyph;
    var index = data.coverage?.indexOf(glyph) ?? -1;
    if (index < 0) return false;
    if (data.format == 3) {
      if (data.inputCoverages.isEmpty) return false;
      return chainContextApplyLookup(
        _indices(0, data.backtrackCoverages.length),
        _indices(1, data.inputCoverages.length),
        _indices(0, data.lookaheadCoverages.length),
        data.lookupRecords,
        _matchCoverage(data.backtrackCoverages),
        _matchCoverage(data.inputCoverages),
        _matchCoverage(data.lookaheadCoverages),
      );
    }
    if (data.format == 2) index = data.inputClassDef?.classOf(glyph) ?? 0;
    if (index >= data.ruleSets.length) return false;
    final back = data.format == 2
        ? _matchClass(data.backtrackClassDef)
        : _matchGlyph;
    final input = data.format == 2
        ? _matchClass(data.inputClassDef)
        : _matchGlyph;
    final ahead = data.format == 2
        ? _matchClass(data.lookaheadClassDef)
        : _matchGlyph;
    for (final rule in data.ruleSets[index] ?? const <ChainedSequenceRule?>[]) {
      if (rule != null &&
          chainContextApplyLookup(
            rule.backtrack,
            rule.input,
            rule.lookahead,
            rule.lookupRecords,
            back,
            input,
            ahead,
          )) {
        return true;
      }
    }
    return false;
  }
}
