part of 'ot_layout.dart';

const _attachMark = 1;
const _attachCursive = 2;

/// Resolves attachment chains after advances and origin offsets are final.
void positionFinish(ShapingFont font, ShapingBuffer buffer) {
  final pos = buffer.pos;
  final direction = buffer.direction;
  void applyAttachment(int i, int j, int type) {
    if (type & _attachCursive != 0) {
      if (direction.isHorizontal) {
        pos[i].yOffset += pos[j].yOffset;
      } else {
        pos[i].xOffset += pos[j].xOffset;
      }
      return;
    }
    if (direction.isHorizontal) {
      pos[i].xOffset += pos[j].xOffset;
    } else {
      pos[i].yOffset += pos[j].yOffset;
    }
    if (j < i) {
      if (direction.isForward) {
        for (var k = j; k < i; k++) {
          pos[i].xOffset -= pos[k].xAdvance;
          pos[i].yOffset -= pos[k].yAdvance;
        }
      } else {
        for (var k = j + 1; k <= i; k++) {
          pos[i].xOffset += pos[k].xAdvance;
          pos[i].yOffset += pos[k].yAdvance;
        }
      }
    } else if (direction.isForward) {
      for (var k = i; k < j; k++) {
        pos[i].xOffset += pos[k].xAdvance;
        pos[i].yOffset += pos[k].yAdvance;
      }
    } else {
      for (var k = i + 1; k <= j; k++) {
        pos[i].xOffset -= pos[k].xAdvance;
        pos[i].yOffset -= pos[k].yAdvance;
      }
    }
  }

  void propagate(int at) {
    final pending = <(int, int, int)>[];
    while (pos[at].attachChain != 0) {
      final chain = pos[at].attachChain, type = pos[at].attachType;
      pos[at].attachChain = 0;
      final parent = at + chain;
      if (parent < 0 || parent >= pos.length) break;
      pending.add((at, parent, type));
      at = parent;
    }
    for (var i = pending.length - 1; i >= 0; i--) {
      final attachment = pending[i];
      applyAttachment(attachment.$1, attachment.$2, attachment.$3);
    }
  }

  if (direction.isForward) {
    for (var i = 0; i < pos.length; i++) {
      if (pos[i].attachChain != 0) propagate(i);
    }
  } else {
    for (var i = pos.length - 1; i >= 0; i--) {
      if (pos[i].attachChain != 0) propagate(i);
    }
  }
}

extension _GposApply on _OtApplyContext {
  bool applyGPOS(LayoutSubtable table) {
    if (idx < 0 || idx >= buffer.info.length || idx >= buffer.pos.length) {
      return false;
    }
    final glyph = buffer.info[idx].glyph;
    switch (table) {
      case SinglePositioning():
        final index = table.coverage?.indexOf(glyph) ?? -1;
        final valueIndex = table.format == 1 ? 0 : index;
        if (index < 0 || valueIndex >= table.values.length) return false;
        applyGPOSValueRecord(table.values[valueIndex], buffer.pos[idx]);
        idx++;
        return true;
      case PairPositioning1():
        final index = table.coverage?.indexOf(glyph) ?? -1;
        if (index < 0 || index >= table.pairSets.length) return false;
        final second = next(idx, 1);
        if (second < 0) {
          buffer.unsafeToConcat(idx, -second - 1);
          return false;
        }
        if (table.pairSets[index] == null) return false;
        final record = table.record(index, buffer.info[second].glyph);
        if (record != null) {
          applyPair(record.value1, record.value2, second, table.valueFormat2);
          return true;
        }
        buffer.unsafeToConcat(idx, second + 1);
        return false;
      case PairPositioning2():
        if ((table.coverage?.indexOf(glyph) ?? -1) < 0) return false;
        final second = next(idx, 1);
        if (second < 0) {
          buffer.unsafeToConcat(idx, -second - 1);
          return false;
        }
        final class1 = table.classDef1?.classOf(glyph) ?? 0;
        final class2 = table.classDef2?.classOf(buffer.info[second].glyph) ?? 0;
        final record = table.record(class1, class2);
        if (record == null) return false;
        applyPair(record.value1, record.value2, second, table.valueFormat2);
        return true;
      case CursivePositioning():
        return applyGPOSCursive(table);
      case MarkBasePositioning():
        return applyGPOSMarkToBase(table);
      case MarkLigaturePositioning():
        return applyGPOSMarkToLigature(table);
      case MarkMarkPositioning():
        return applyGPOSMarkToMark(table);
      case ContextSubtable():
        return applyContext(table);
      case ChainedContextSubtable():
        return applyChainedContext(table);
    }
    return false;
  }

  bool applyGPOSValueRecord(ValueRecord value, GlyphPosition pos) {
    if (value.format == 0) return false;
    final horizontal = buffer.direction.isHorizontal;
    var applied = false;
    final xPlacement = value.xPlacement, yPlacement = value.yPlacement;
    if (xPlacement != 0) {
      pos.xOffset += xUnitScale ? xPlacement : font.emScaleX(xPlacement);
      applied = true;
    }
    if (yPlacement != 0) {
      pos.yOffset += yUnitScale ? yPlacement : font.emScaleY(yPlacement);
      applied = true;
    }
    if (horizontal) {
      final advance = value.xAdvance;
      if (advance != 0) {
        pos.xAdvance += xUnitScale ? advance : font.emScaleX(advance);
        applied = true;
      }
    } else {
      final advance = value.yAdvance;
      if (advance != 0) {
        pos.yAdvance -= yUnitScale ? advance : font.emScaleY(advance);
        applied = true;
      }
    }
    if (value.format & 0xf0 == 0) return applied;
    final store = gdef?.itemVariationStore;
    if (font.xPpem != 0 || hasNonzeroCoords) {
      if (value.xPlacementDevice != null) {
        pos.xOffset += font.getXDelta(store, value.xPlacementDevice);
        applied = true;
      }
      if (horizontal && value.xAdvanceDevice != null) {
        pos.xAdvance += font.getXDelta(store, value.xAdvanceDevice);
        applied = true;
      }
    }
    if (font.yPpem != 0 || hasNonzeroCoords) {
      if (value.yPlacementDevice != null) {
        pos.yOffset += font.getYDelta(store, value.yPlacementDevice);
        applied = true;
      }
      if (!horizontal && value.yAdvanceDevice != null) {
        pos.yAdvance -= font.getYDelta(store, value.yAdvanceDevice);
        applied = true;
      }
    }
    return applied;
  }

  void applyPair(
    ValueRecord first,
    ValueRecord second,
    int at,
    int secondFormat,
  ) {
    final appliedFirst = applyGPOSValueRecord(first, buffer.pos[idx]);
    final appliedSecond =
        secondFormat != 0 && applyGPOSValueRecord(second, buffer.pos[at]);
    if (appliedFirst || appliedSecond) {
      buffer.unsafeToBreak(idx, at + 1);
    } else {
      buffer.unsafeToConcat(idx, at + 1);
    }
    if (secondFormat != 0) {
      at++;
      buffer.unsafeToBreak(idx, at + 1);
    }
    idx = at;
  }

  (double, double) getAnchor(Anchor anchor, int glyph) {
    var x = font.emFscaleX(anchor.x), y = font.emFscaleY(anchor.y);
    if (anchor.format == 2 && (font.xPpem != 0 || font.yPpem != 0)) {
      final point = font.getGlyphContourPoint(glyph, anchor.pointIndex!);
      if (point != null) {
        if (font.xPpem != 0) x = point.$1.toDouble();
        if (font.yPpem != 0) y = point.$2.toDouble();
      }
    } else if (anchor.format == 3) {
      final store = gdef?.itemVariationStore;
      if (font.xPpem != 0 || hasNonzeroCoords) {
        x = _float32(x + font.getXDelta(store, anchor.xDevice));
      }
      if (font.yPpem != 0 || hasNonzeroCoords) {
        y = _float32(y + font.getYDelta(store, anchor.yDevice));
      }
    }
    return (x, y);
  }

  int resolveCrossOffset(int at) {
    final pos = buffer.pos;
    final horizontal = buffer.direction.isHorizontal;
    var offset = horizontal ? pos[at].yOffset : pos[at].xOffset;
    var count = 0;
    while (pos[at].attachType & _attachCursive != 0 && count++ < pos.length) {
      final chain = pos[at].attachChain;
      if (chain == 0) break;
      final parent = at + chain;
      if (parent < 0 || parent >= pos.length) break;
      at = parent;
      offset += horizontal ? pos[at].yOffset : pos[at].xOffset;
    }
    return offset;
  }

  bool applyGPOSMarks(
    List<MarkRecord>? marks,
    int markIndex,
    List<Anchor?>? anchors,
    int base,
  ) {
    if (marks == null ||
        markIndex < 0 ||
        markIndex >= marks.length ||
        anchors == null) {
      return false;
    }
    final record = marks[markIndex];
    if (record.classValue >= anchors.length) return false;
    final markAnchor = record.anchor, baseAnchor = anchors[record.classValue];
    if (markAnchor == null || baseAnchor == null) return false;
    final basePoint = getAnchor(baseAnchor, buffer.info[base].glyph);
    final markPoint = getAnchor(markAnchor, buffer.info[idx].glyph);
    buffer.unsafeToBreak(base, idx + 1);
    final pos = buffer.pos[idx];
    final chain = base - idx;
    if (chain < -32768 || chain > 32767) {
      pos.attachChain = 0;
      idx++;
      return true;
    }
    pos.attachChain = chain;
    pos.attachType = _attachMark;
    pos.xOffset = _roundFloat(_float32(basePoint.$1 - markPoint.$1));
    pos.yOffset = _roundFloat(_float32(basePoint.$2 - markPoint.$2));
    if (buffer.direction.isHorizontal) {
      pos.yOffset += resolveCrossOffset(base);
    } else {
      pos.xOffset += resolveCrossOffset(base);
    }
    idx++;
    return true;
  }

  int findBase(Coverage? coverage, {bool ligature = false}) {
    if (lastBaseUntil > idx) {
      lastBaseUntil = 0;
      lastBase = -1;
    }
    for (var at = idx - 1; at >= lastBaseUntil; at--) {
      if (--buffer.maxOps < 0) return -1;
      final info = buffer.info[at];
      if (maySkip(info, false, LookupFlags.ignoreMarks) != 0) continue;
      final accept =
          info.glyphProps & _multiplied == 0 ||
          _ligComp(info) == 0 ||
          (!ligature &&
              (at == 0 ||
                  buffer.info[at - 1].glyphProps & _markGlyph != 0 ||
                  _ligID(info) != _ligID(buffer.info[at - 1]) ||
                  _ligComp(info) != _ligComp(buffer.info[at - 1]) + 1));
      if (accept || (coverage?.indexOf(info.glyph) ?? -1) >= 0) {
        lastBase = at;
        break;
      }
    }
    lastBaseUntil = idx;
    return lastBase;
  }

  bool applyGPOSMarkToBase(MarkBasePositioning data) {
    final mark = data.markCoverage?.indexOf(buffer.info[idx].glyph) ?? -1;
    if (mark < 0) return false;
    final base = findBase(data.baseCoverage);
    if (base < 0) {
      buffer.unsafeToConcat(0, idx + 1);
      return false;
    }
    final index = data.baseCoverage?.indexOf(buffer.info[base].glyph) ?? -1;
    final anchors = data.baseAnchors;
    if (index < 0 || anchors == null || index >= anchors.length) {
      buffer.unsafeToConcat(base, idx + 1);
      return false;
    }
    return applyGPOSMarks(data.marks, mark, anchors[index], base);
  }

  bool applyGPOSMarkToLigature(MarkLigaturePositioning data) {
    final mark = data.markCoverage?.indexOf(buffer.info[idx].glyph) ?? -1;
    if (mark < 0) return false;
    final base = findBase(data.ligatureCoverage, ligature: true);
    if (base < 0) {
      buffer.unsafeToConcat(0, idx + 1);
      return false;
    }
    final index = data.ligatureCoverage?.indexOf(buffer.info[base].glyph) ?? -1;
    final anchors = data.ligatureAnchors;
    if (index < 0 || anchors == null || index >= anchors.length) {
      buffer.unsafeToConcat(base, idx + 1);
      return false;
    }
    final components = anchors[index];
    if (components == null || components.isEmpty) return false;
    final ligID = _ligID(buffer.info[base]), markID = _ligID(buffer.info[idx]);
    final markComp = _ligComp(buffer.info[idx]);
    final component = ligID != 0 && ligID == markID && markComp > 0
        ? math.min(components.length, markComp) - 1
        : components.length - 1;
    return applyGPOSMarks(data.marks, mark, components[component], base);
  }

  bool applyGPOSMarkToMark(MarkMarkPositioning data) {
    final mark = data.mark1Coverage?.indexOf(buffer.info[idx].glyph) ?? -1;
    if (mark < 0) return false;
    final previous = next(idx, -1, flags: lookupProps & ~14);
    if (previous < 0) return false;
    final base = previous;
    if (buffer.info[base].glyphProps & _markGlyph == 0) return false;
    final id1 = _ligID(buffer.info[idx]), id2 = _ligID(buffer.info[base]);
    final comp1 = _ligComp(buffer.info[idx]),
        comp2 = _ligComp(buffer.info[base]);
    if (!(id1 == id2
        ? id1 == 0 || comp1 == comp2
        : (id1 > 0 && comp1 == 0) || (id2 > 0 && comp2 == 0))) {
      return false;
    }
    final index = data.mark2Coverage?.indexOf(buffer.info[base].glyph) ?? -1;
    final anchors = data.mark2Anchors;
    if (index < 0 || anchors == null || index >= anchors.length) return false;
    return applyGPOSMarks(data.marks, mark, anchors[index], base);
  }

  void reverseCursiveMinorOffset(int at, int parent, int depth) {
    if (depth > _maxNestingLevel) return;
    final pos = buffer.pos;
    final chain = pos[at].attachChain, type = pos[at].attachType;
    if (chain == 0 || type & _attachCursive == 0) return;
    pos[at].attachChain = 0;
    final other = at + chain;
    if (other < 0 || other >= pos.length || other == parent) return;
    reverseCursiveMinorOffset(other, parent, depth + 1);
    if (buffer.direction.isHorizontal) {
      pos[other].yOffset = -pos[at].yOffset;
    } else {
      pos[other].xOffset = -pos[at].xOffset;
    }
    pos[other].attachChain = -chain;
    pos[other].attachType = type;
  }

  bool applyGPOSCursive(CursivePositioning data) {
    final index = data.coverage?.indexOf(buffer.info[idx].glyph) ?? -1;
    if (index < 0 || index >= data.entries.length) return false;
    final entry = data.entries[index].entryAnchor;
    if (entry == null) return false;
    final previous = next(idx, -1);
    if (previous < 0) {
      buffer.unsafeToConcat(-previous - 1, idx + 1);
      return false;
    }
    final i = previous, j = idx;
    final prevIndex = data.coverage?.indexOf(buffer.info[i].glyph) ?? -1;
    if (prevIndex < 0 || prevIndex >= data.entries.length) {
      buffer.unsafeToConcat(i, j + 1);
      return false;
    }
    final exit = data.entries[prevIndex].exitAnchor;
    if (exit == null) {
      buffer.unsafeToConcat(i, j + 1);
      return false;
    }
    buffer.unsafeToBreak(i, j + 1);
    final exitPoint = getAnchor(exit, buffer.info[i].glyph);
    final entryPoint = getAnchor(entry, buffer.info[j].glyph);
    final pos = buffer.pos;
    int delta;
    switch (buffer.direction) {
      case ShapingDirection.ltr:
        pos[i].xAdvance = _roundFloat(exitPoint.$1) + pos[i].xOffset;
        delta = _roundFloat(entryPoint.$1) + pos[j].xOffset;
        pos[j].xAdvance -= delta;
        pos[j].xOffset -= delta;
      case ShapingDirection.rtl:
        delta = _roundFloat(exitPoint.$1) + pos[i].xOffset;
        pos[i].xAdvance -= delta;
        pos[i].xOffset -= delta;
        pos[j].xAdvance = _roundFloat(entryPoint.$1) + pos[j].xOffset;
      case ShapingDirection.ttb:
        pos[i].yAdvance = _roundFloat(exitPoint.$2) + pos[i].yOffset;
        delta = _roundFloat(entryPoint.$2) + pos[j].yOffset;
        pos[j].yAdvance -= delta;
        pos[j].yOffset -= delta;
      case ShapingDirection.btt:
        delta = _roundFloat(exitPoint.$2) + pos[i].yOffset;
        pos[i].yAdvance -= delta;
        pos[i].yOffset -= delta;
        pos[j].yAdvance = _roundFloat(entryPoint.$2);
      case ShapingDirection.invalid:
        return false;
    }
    var child = i, parent = j;
    var xOffset = _roundFloat(_float32(entryPoint.$1 - exitPoint.$1));
    var yOffset = _roundFloat(_float32(entryPoint.$2 - exitPoint.$2));
    if (lookupProps & LookupFlags.rightToLeft == 0) {
      child = j;
      parent = i;
      xOffset = -xOffset;
      yOffset = -yOffset;
    }
    reverseCursiveMinorOffset(child, parent, 0);
    final chain = parent - child;
    if (chain < -32768 || chain > 32767) {
      pos[child].attachChain = 0;
      idx++;
      return true;
    }
    pos[child].attachChain = chain;
    pos[child].attachType = _attachCursive;
    if (buffer.direction.isHorizontal) {
      pos[child].yOffset = yOffset;
    } else {
      pos[child].xOffset = xOffset;
    }
    if (pos[parent].attachChain == -chain) {
      pos[parent].attachChain = 0;
      if (buffer.direction.isHorizontal) {
        pos[parent].yOffset = 0;
      } else {
        pos[parent].xOffset = 0;
      }
    }
    idx++;
    return true;
  }
}
