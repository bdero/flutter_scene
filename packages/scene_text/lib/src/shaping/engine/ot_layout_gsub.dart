part of 'ot_layout.dart';

extension _GsubApply on _OtApplyContext {
  bool applyGSUB(LayoutSubtable table) {
    if (idx < 0 || idx >= buffer.info.length) return false;
    final info = buffer.info[idx];
    final glyph = info.glyph;
    switch (table) {
      case SingleSubstitution():
        final index = table.coverage?.indexOf(glyph) ?? -1;
        if (index < 0) return false;
        final delta = table.deltaGlyphId;
        if (delta == null && index >= table.substitutes.length) return false;
        setGlyphClass(
          info,
          delta == null ? table.substitutes[index] : (glyph + delta) & 0xffff,
        );
        idx++;
        return true;
      case MultipleSubstitution():
        final index = table.coverage?.indexOf(glyph) ?? -1;
        if (index < 0 || index >= table.sequences.length) return false;
        final sequence = table.sequences[index];
        if (sequence == null) return false;
        if (sequence.length == 1) {
          setGlyphClass(info, sequence[0]);
          idx++;
          return true;
        }
        if (sequence.isEmpty) {
          final cluster = info.cluster;
          if ((idx + 1 < buffer.info.length &&
                  cluster == buffer.info[idx + 1].cluster) ||
              (idx > 0 && cluster == buffer.info[idx - 1].cluster)) {
            // The surviving cluster already retains its flags.
          } else if (idx > 0) {
            final previousCluster = buffer.info[idx - 1].cluster;
            if (cluster < previousCluster) {
              for (
                var at = idx - 1;
                at >= 0 && buffer.info[at].cluster == previousCluster;
                at--
              ) {
                buffer.info[at].setCluster(cluster, info.mask);
              }
            }
          } else if (idx + 1 < buffer.info.length) {
            buffer.mergeClusters(idx, idx + 2);
          }
          buffer.info.removeAt(idx);
          return true;
        }
        if (buffer.info.length + sequence.length - 1 > buffer.maxLen) {
          return false;
        }
        final guess = info.glyphProps & _ligatureGlyph != 0 ? _baseGlyph : 0;
        final id = _ligID(info);
        final replacements = <GlyphInfo>[];
        for (var i = 0; i < sequence.length; i++) {
          final replacement = info.copy();
          if (id == 0) _setLigMark(replacement, 0, i);
          setGlyphClass(
            replacement,
            sequence[i],
            classGuess: guess,
            component: true,
          );
          replacements.add(replacement);
        }
        buffer.info.replaceRange(idx, idx + 1, replacements);
        idx += replacements.length;
        return true;
      case AlternateSubstitution():
        final index = table.coverage?.indexOf(glyph) ?? -1;
        if (index < 0 || index >= table.alternateSets.length) return false;
        final alternates = table.alternateSets[index];
        if (alternates == null || alternates.isEmpty) return false;
        var shift = descriptor.shift;
        if (shift == 0 && descriptor.mask != 0) {
          while (shift < 30 && (descriptor.mask & (1 << shift)) == 0) {
            shift++;
          }
        }
        var alternate = (info.mask & descriptor.mask) >>> shift;
        if (alternate == 255 && descriptor.random) {
          buffer.unsafeToBreak(0, buffer.info.length);
          randomState = (randomState * 48271 % 4294967296) % 2147483647;
          alternate = randomState % alternates.length + 1;
        }
        if (alternate == 0 || alternate > alternates.length) return false;
        setGlyphClass(info, alternates[alternate - 1]);
        idx++;
        return true;
      case LigatureSubstitution():
        final index = table.coverage?.indexOf(glyph) ?? -1;
        if (index < 0 || index >= table.ligatureSets.length) return false;
        final ligatures = table.ligatureSets[index];
        if (ligatures == null || !cache.validLigatures(ligatures)) {
          return false;
        }
        final nextAt = idx + 1;
        final immediate =
            nextAt < buffer.info.length &&
                maySkip(buffer.info[nextAt], false) == 0
            ? buffer.info[nextAt].glyph
            : -1;
        for (final ligature in ligatures) {
          if (ligature == null) continue;
          if (ligature.components.isEmpty) {
            setGlyphClass(info, ligature.glyph);
            idx++;
            return true;
          }
          if (immediate >= 0 &&
              ligature.components.length < _maxContextLength &&
              ligature.components[0] != immediate) {
            final end = --buffer.maxOps < 0 ? buffer.info.length : nextAt + 1;
            buffer.unsafeToConcat(idx, end);
            continue;
          }
          if (!matchInput(ligature.components, _matchGlyph)) {
            buffer.unsafeToConcat(idx, matchEnd);
            continue;
          }
          ligateInput(ligature.glyph);
          return true;
        }
        return false;
      case ContextSubtable():
        return applyContext(table);
      case ChainedContextSubtable():
        return applyChainedContext(table);
      case ReverseChainedSingleSubstitution():
        if (nestingLevel != 0) return false;
        final index = table.coverage?.indexOf(glyph) ?? -1;
        if (index < 0 || index >= table.substitutes.length) return false;
        final back = matchBacktrack(
          _indices(0, table.backtrackCoverages.length),
          cache.matchCoverage(table.backtrackCoverages),
        );
        if (!back.$1) return false;
        final ahead = matchLookahead(
          _indices(0, table.lookaheadCoverages.length),
          cache.matchCoverage(table.lookaheadCoverages),
          idx + 1,
        );
        if (!ahead.$1) return false;
        buffer.unsafeToBreak(back.$2, ahead.$2);
        setGlyphClass(info, table.substitutes[index]);
        return true;
    }
    return false;
  }

  void ligateInput(int glyph) {
    final start = idx;
    final info = buffer.info;
    final positions = matchPositions;
    final first = info[start];
    buffer.mergeClusters(start, matchEnd);
    var baseLigature = first.glyphProps & _baseGlyph != 0;
    var markLigature = first.glyphProps & _markGlyph != 0;
    var components = _ligNumComps(first);
    for (var i = 1; i < matchCount; i++) {
      final at = positions[i];
      if (info[at].glyphProps & _markGlyph == 0) {
        baseLigature = false;
        markLigature = false;
      }
      components += _ligNumCompsInLigation(info[at]);
    }
    final isLigature = !baseLigature && !markLigature;
    final id = isLigature ? buffer.allocateLigID() : 0;
    var lastID = _ligID(first);
    var lastComponents = _ligNumComps(first);
    var componentsSoFar = lastComponents;
    if (isLigature) {
      first.ligProps = id << 5 | 0x10 | components & 15;
      if (first.generalCategory == GeneralCategory.nonspacingMark) {
        first.setGeneralCategory(GeneralCategory.otherLetter);
      }
    }
    setGlyphClass(
      first,
      glyph,
      classGuess: isLigature ? _ligatureGlyph : 0,
      ligature: true,
    );
    var previous = start;
    for (var i = 1; i < matchCount; i++) {
      final at = positions[i];
      if (isLigature) {
        for (var j = previous + 1; j < at; j++) {
          var component = _ligComp(info[j]);
          if (component == 0) component = lastComponents;
          _setLigMark(
            info[j],
            id,
            componentsSoFar -
                lastComponents +
                math.min(component, lastComponents),
          );
        }
      }
      lastID = _ligID(info[at]);
      lastComponents = _ligNumCompsInLigation(info[at]);
      componentsSoFar += lastComponents;
      previous = at;
    }
    if (!markLigature && lastID != 0) {
      for (var j = matchEnd; j < info.length; j++) {
        if (_ligID(info[j]) != lastID || _ligComp(info[j]) == 0) break;
        _setLigMark(
          info[j],
          id,
          componentsSoFar -
              lastComponents +
              math.min(_ligComp(info[j]), lastComponents),
        );
      }
    }
    for (var j = matchCount - 1; j > 0; j--) {
      info.removeAt(positions[j]);
    }
    idx = matchEnd - matchCount + 1;
  }
}
