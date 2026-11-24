part of 'ot_layout.dart';

final class _Matcher {
  const _Matcher(this.kind, [this.classes, this.coverages]);

  final int kind;
  final ClassDef? classes;
  final List<Coverage?>? coverages;

  bool matches(int glyph, int value) {
    if (kind == 0) return glyph == value;
    if (kind == 1) return (classes?.classOf(glyph) ?? 0) == value;
    final coverage = coverages!;
    return value >= 0 &&
        value < coverage.length &&
        (coverage[value]?.indexOf(glyph) ?? -1) >= 0;
  }
}

const _matchGlyph = _Matcher(0);
const _matchClassZero = _Matcher(1);

final _zeroIndices = <int, List<int>>{};
final _oneIndices = <int, List<int>>{};
List<int> _indices(int start, int end) {
  final cache = start == 0 ? _zeroIndices : _oneIndices;
  final cached = cache[end];
  if (cached != null) return cached;
  final values = List<int>.generate(
    math.max(0, end - start),
    (i) => i + start,
    growable: false,
  );
  if (end <= _maxContextLength) cache[end] = values;
  return values;
}

final class _OtApplyContext {
  _OtApplyContext(ShapingFont font, ShapingBuffer buffer, bool positioning)
    : this._(font, buffer, positioning, _layoutCacheFor(font));

  _OtApplyContext._(this.font, this.buffer, this.positioning, this.cache)
    : gdef = cache.gdef,
      xUnitScale = font.xScale == font.face.unitsPerEm,
      yUnitScale = font.yScale == font.face.unitsPerEm,
      hasNonzeroCoords =
          positioning && font.normalizedCoords.any((value) => value != 0) {
    buffer.updateDigest();
  }

  final ShapingFont font;
  final ShapingBuffer buffer;
  final bool positioning;
  final _LayoutCache cache;
  final GdefTable? gdef;
  final bool xUnitScale;
  final bool yUnitScale;
  final bool hasNonzeroCoords;
  OtMapLookup descriptor = const OtMapLookup(0, 1);
  int lookupProps = 0;
  int? markFilteringSet;
  int idx = 0;
  int nestingLevel = 0;
  int randomState = 1;
  int lastBase = -1;
  int lastBaseUntil = 0;
  List<List<int>?>? _matchBuffers;
  List<int> matchPositions = const [];
  int matchCount = 0;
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

  /// Returns a match index, or minus one minus the failure boundary.
  int next(
    int from,
    int step, {
    bool context = false,
    _Matcher? match,
    int value = 0,
    int? flags,
  }) {
    final info = buffer.info;
    final props = flags ?? lookupProps;
    final ignoreZwnj = positioning || (context && descriptor.autoZwnj);
    final ignoreZwj = context || descriptor.autoZwj;
    final mask = descriptor.mask;
    final syllable = !positioning && descriptor.perSyllable
        ? info[idx].syllable
        : 0;
    for (var at = from + step; at >= 0 && at < info.length; at += step) {
      if (--buffer.maxOps < 0) return step > 0 ? -info.length - 1 : -1;
      final glyph = info[at];
      if (glyph.glyphProps & props & 14 != 0) continue;
      if (glyph.glyphProps & _markGlyph != 0 &&
          !checkGlyphProperty(glyph, props)) {
        continue;
      }
      final skip =
          glyph.isDefaultIgnorable &&
          (ignoreZwnj || !glyph.isZwnj) &&
          (ignoreZwj || !glyph.isZwj) &&
          (positioning || !glyph.isHidden);
      final maskMatches =
          (context || glyph.mask & mask != 0) &&
          (syllable == 0 || glyph.syllable == syllable);
      if (maskMatches &&
          (match == null
              ? !skip
              : match.kind == 0
              ? glyph.glyph == value
              : match.matches(glyph.glyph, value))) {
        return at;
      }
      if (!skip) return step > 0 ? -at - 2 : -math.max(1, at);
    }
    return step > 0 ? -info.length - 1 : -1;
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
    buffer.digest.add(glyph);
  }

  bool matchInput(List<int> input, _Matcher match) {
    final matchBuffers = _matchBuffers ??= List.filled(
      _maxNestingLevel + 1,
      null,
    );
    matchPositions = matchBuffers[nestingLevel] ??= Uint32List(
      _maxContextLength,
    );
    matchCount = 1;
    matchPositions[0] = idx;
    matchEnd = idx + 1;
    if (input.length + 1 > _maxContextLength) return false;
    final first = buffer.info[idx];
    final firstID = _ligID(first), firstComp = _ligComp(first);
    var at = idx;
    for (var i = 0; i < input.length; i++) {
      final result = next(at, 1, match: match, value: input[i]);
      if (result < 0) {
        matchEnd = -result - 1;
        return false;
      }
      at = result;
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
      matchPositions[matchCount++] = at;
    }
    matchEnd = at + 1;
    return true;
  }

  (bool, int) matchBacktrack(List<int> values, _Matcher match) {
    var at = idx;
    for (final value in values) {
      final result = next(at, -1, context: true, match: match, value: value);
      if (result < 0) return (false, -result - 1);
      at = result;
    }
    return (true, at);
  }

  (bool, int) matchLookahead(List<int> values, _Matcher match, int from) {
    var at = from - 1;
    for (final value in values) {
      final result = next(at, 1, context: true, match: match, value: value);
      if (result < 0) return (false, -result - 1);
      at = result;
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
    final savedCount = matchCount;
    nestingLevel++;
    var applied = false;
    try {
      if (positioning) {
        final lookup = gposTableOf(font.face)?.lookup(lookupIndex);
        if (lookup == null) return false;
        lookupProps = lookup.flag;
        markFilteringSet = lookup.markFilteringSet;
        final accelerator = cache.acceleratorFor(lookup, lookup.subtables);
        final glyph = buffer.info[idx].glyph;
        applied =
            accelerator.digest.mayHave(glyph) &&
            accelerator.applyGpos(this, glyph);
      } else {
        final lookup = gsubTableOf(font.face)?.lookup(lookupIndex);
        if (lookup == null) return false;
        lookupProps = lookup.flag;
        markFilteringSet = lookup.markFilteringSet;
        final accelerator = cache.acceleratorFor(lookup, lookup.subtables);
        final glyph = buffer.info[idx].glyph;
        applied =
            accelerator.digest.mayHave(glyph) &&
            accelerator.applyGsub(this, glyph);
      }
      return applied;
    } finally {
      nestingLevel--;
      lookupProps = savedProps;
      markFilteringSet = savedSet;
      matchPositions = savedPositions;
      matchCount = savedCount;
      matchEnd = savedEnd;
    }
  }

  void applyLookup(List<SequenceLookupRecord> records) {
    var end = matchEnd;
    final positions = matchPositions;
    var count = matchCount;
    for (final record in records) {
      final sequence = record.sequenceIndex;
      if (sequence >= count) continue;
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
        if (count + delta > _maxContextLength) break;
        for (var j = count - 1; j >= nextIndex; j--) {
          positions[j + delta] = positions[j];
        }
        for (var j = 0; j < delta; j++) {
          positions[nextIndex + j] = at + j + 1;
        }
        count += delta;
        nextIndex += delta;
      } else {
        delta = math.max(delta, nextIndex - count);
        for (var j = nextIndex; j < count + delta; j++) {
          positions[j] = positions[j - delta];
        }
        count += delta;
      }
      for (var j = nextIndex; j < count; j++) {
        positions[j] += delta;
      }
      matchPositions = positions;
      matchCount = count;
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
        cache.matchCoverage(data.coverages),
      );
    }
    final match = data.format == 2
        ? cache.matchClass(data.classDef)
        : _matchGlyph;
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
        cache.matchCoverage(data.backtrackCoverages),
        cache.matchCoverage(data.inputCoverages),
        cache.matchCoverage(data.lookaheadCoverages),
      );
    }
    if (data.format == 2) index = data.inputClassDef?.classOf(glyph) ?? 0;
    if (index >= data.ruleSets.length) return false;
    final back = data.format == 2
        ? cache.matchClass(data.backtrackClassDef)
        : _matchGlyph;
    final input = data.format == 2
        ? cache.matchClass(data.inputClassDef)
        : _matchGlyph;
    final ahead = data.format == 2
        ? cache.matchClass(data.lookaheadClassDef)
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
