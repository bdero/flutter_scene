import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'harfbuzz.dart';
import 'unicode.dart';

/// Maps script-specific classes onto geometric fallback positions.
int recategorizeCombiningClass(int u, int klass) {
  if (klass >= 200) return klass;
  if (u & ~0xff == 0x0e00) {
    if (klass == 0) {
      klass = switch (u) {
        0x0e31 ||
        0x0e34 ||
        0x0e35 ||
        0x0e36 ||
        0x0e37 ||
        0x0e47 ||
        0x0e4c ||
        0x0e4d ||
        0x0e4e => 232,
        0x0eb1 ||
        0x0eb4 ||
        0x0eb5 ||
        0x0eb6 ||
        0x0eb7 ||
        0x0ebb ||
        0x0ecc ||
        0x0ecd => 230,
        0x0ebc => 220,
        _ => klass,
      };
    } else if (u == 0x0e3a) {
      klass = 222;
    }
  }
  return switch (klass) {
    15 || 16 || 17 || 18 || 19 || 20 || 21 || 22 || 23 || 24 || 25 => 220,
    13 => 214,
    10 => 232,
    11 || 14 => 228,
    26 || 27 || 28 || 29 || 31 || 32 || 34 || 35 || 36 => 230,
    30 || 33 => 220,
    3 => 222,
    107 => 232,
    118 || 129 || 131 => 220,
    122 || 132 => 230,
    _ => klass,
  };
}

/// Converts nonspacing marks to fallback geometric classes.
void fallbackMarkPositionRecategorizeMarks(ShapingBuffer buffer) {
  for (final info in buffer.info) {
    if (info.generalCategory == GeneralCategory.nonspacingMark) {
      info.modifiedCombiningClass = recategorizeCombiningClass(
        info.codepoint,
        info.modifiedCombiningClass,
      );
    }
  }
}

/// Removes mark advances, optionally preserving their absolute positions.
void zeroMarkAdvances(
  ShapingBuffer buffer,
  int start,
  int end,
  bool adjustOffsetsWhenZeroing,
) {
  for (var i = start; i < end; i++) {
    if (buffer.info[i].generalCategory != GeneralCategory.nonspacingMark) {
      continue;
    }
    final pos = buffer.pos[i];
    if (adjustOffsetsWhenZeroing) {
      pos.xOffset -= pos.xAdvance;
      pos.yOffset -= pos.yAdvance;
    }
    pos.xAdvance = 0;
    pos.yAdvance = 0;
  }
}

final class _GlyphExtents {
  _GlyphExtents(this.xBearing, this.yBearing, this.width, this.height);
  factory _GlyphExtents.fromRecord((int, int, int, int) value) =>
      _GlyphExtents(value.$1, value.$2, value.$3, value.$4);
  int xBearing, yBearing, width, height;
  _GlyphExtents copy() => _GlyphExtents(xBearing, yBearing, width, height);
}

void _positionMark(
  ShapingFont font,
  ShapingBuffer buffer,
  _GlyphExtents baseExtents,
  int i,
  int combiningClass,
) {
  final bounds = font.glyphExtentsForPositioning(buffer.info[i].glyph);
  if (bounds == null) return;
  final markExtents = _GlyphExtents.fromRecord(bounds);
  final yGap = font.yScale ~/ 16;
  final pos = buffer.pos[i];
  pos.xOffset = 0;
  pos.yOffset = 0;

  switch (combiningClass) {
    case 200 || 218 || 228:
      pos.xOffset += baseExtents.xBearing - markExtents.xBearing;
    case 216 || 222 || 232:
      pos.xOffset +=
          baseExtents.xBearing +
          baseExtents.width -
          markExtents.width -
          markExtents.xBearing;
    case 233 || 234:
      if (buffer.direction == ShapingDirection.ltr) {
        pos.xOffset +=
            baseExtents.xBearing +
            baseExtents.width -
            markExtents.width ~/ 2 -
            markExtents.xBearing;
      } else if (buffer.direction == ShapingDirection.rtl) {
        pos.xOffset +=
            baseExtents.xBearing -
            markExtents.width ~/ 2 -
            markExtents.xBearing;
      } else {
        pos.xOffset +=
            baseExtents.xBearing +
            (baseExtents.width - markExtents.width) ~/ 2 -
            markExtents.xBearing;
      }
    default:
      pos.xOffset +=
          baseExtents.xBearing +
          (baseExtents.width - markExtents.width) ~/ 2 -
          markExtents.xBearing;
  }

  if (const [200, 202, 218, 220, 222, 233].contains(combiningClass)) {
    if (combiningClass != 200 && combiningClass != 202) {
      baseExtents.height -= yGap;
    }
    pos.yOffset =
        baseExtents.yBearing + baseExtents.height - markExtents.yBearing;
    if ((yGap > 0) == (pos.yOffset > 0)) {
      baseExtents.height -= pos.yOffset;
      pos.yOffset = 0;
    }
    baseExtents.height += markExtents.height;
  } else if (const [214, 216, 228, 230, 232, 234].contains(combiningClass)) {
    if (combiningClass != 214 && combiningClass != 216) {
      baseExtents.yBearing += yGap;
      baseExtents.height -= yGap;
    }
    pos.yOffset =
        baseExtents.yBearing - (markExtents.yBearing + markExtents.height);
    if ((yGap > 0) != (pos.yOffset > 0)) {
      final correction = -pos.yOffset ~/ 2;
      baseExtents.yBearing += correction;
      baseExtents.height -= correction;
      pos.yOffset += correction;
    }
    baseExtents.yBearing -= markExtents.height;
    baseExtents.height += markExtents.height;
  }
}

void _positionAroundBase(
  ShapingFont font,
  ShapingBuffer buffer,
  int base,
  int end,
  bool adjustOffsetsWhenZeroing,
) {
  buffer.unsafeToBreak(base, end);
  final bounds = font.glyphExtentsForPositioning(buffer.info[base].glyph);
  if (bounds == null) {
    zeroMarkAdvances(buffer, base + 1, end, adjustOffsetsWhenZeroing);
    return;
  }
  final baseExtents = _GlyphExtents.fromRecord(bounds)
    ..yBearing += buffer.pos[base].yOffset
    ..xBearing = 0
    ..width = font.glyphHAdvance(buffer.info[base].glyph);
  final ligID = buffer.info[base].ligID;
  final numLigComponents = buffer.info[base].ligNumComps;
  var xOffset = 0, yOffset = 0;
  if (buffer.direction.isForward) {
    xOffset -= buffer.pos[base].xAdvance;
    yOffset -= buffer.pos[base].yAdvance;
  }
  var componentExtents = baseExtents.copy();
  var lastLigComponent = -1, lastCombiningClass = 255;
  var clusterExtents = baseExtents.copy();
  for (var i = base + 1; i < end; i++) {
    final info = buffer.info[i], pos = buffer.pos[i];
    final thisCombiningClass = info.modifiedCombiningClass;
    if (thisCombiningClass != 0) {
      if (numLigComponents > 1) {
        var thisLigComponent = info.ligComp - 1;
        if (ligID == 0 ||
            ligID != info.ligID ||
            thisLigComponent >= numLigComponents) {
          thisLigComponent = numLigComponents - 1;
        }
        if (lastLigComponent != thisLigComponent) {
          lastLigComponent = thisLigComponent;
          lastCombiningClass = 255;
          componentExtents = baseExtents.copy();
          final direction = buffer.direction.isHorizontal
              ? buffer.direction
              : getHorizontalDirection(buffer.script);
          componentExtents.xBearing +=
              (direction == ShapingDirection.ltr
                  ? thisLigComponent
                  : numLigComponents - 1 - thisLigComponent) *
              componentExtents.width ~/
              numLigComponents;
          componentExtents.width ~/= numLigComponents;
        }
      }
      if (lastCombiningClass != thisCombiningClass) {
        lastCombiningClass = thisCombiningClass;
        clusterExtents = componentExtents.copy();
      }
      _positionMark(font, buffer, clusterExtents, i, thisCombiningClass);
      pos.xAdvance = 0;
      pos.yAdvance = 0;
      pos.xOffset += xOffset;
      pos.yOffset += yOffset;
    } else if (buffer.direction.isForward) {
      xOffset -= pos.xAdvance;
      yOffset -= pos.yAdvance;
    } else {
      xOffset += pos.xAdvance;
      yOffset += pos.yAdvance;
    }
  }
}

void _positionCluster(
  ShapingFont font,
  ShapingBuffer buffer,
  int start,
  int end,
  bool adjustOffsetsWhenZeroing,
) {
  if (end - start < 2) return;
  for (var i = start; i < end; i++) {
    if (buffer.info[i].isUnicodeMark) continue;
    var j = i + 1;
    for (; j < end; j++) {
      final info = buffer.info[j];
      if (info.isHidden || info.isDefaultIgnorable) continue;
      if (!info.isUnicodeMark) break;
    }
    _positionAroundBase(font, buffer, i, j, adjustOffsetsWhenZeroing);
    i = j - 1;
  }
}

/// Positions marks geometrically when the font has no mark positioning.
void positionFallback(
  ShapingFont font,
  ShapingBuffer buffer, {
  bool adjustOffsetsWhenZeroing = true,
}) {
  var start = 0;
  for (var i = 1; i < buffer.info.length; i++) {
    final info = buffer.info[i];
    if (!info.isUnicodeMark && !info.isHidden && !info.isDefaultIgnorable) {
      _positionCluster(font, buffer, start, i, adjustOffsetsWhenZeroing);
      start = i;
    }
  }
  _positionCluster(
    font,
    buffer,
    start,
    buffer.info.length,
    adjustOffsetsWhenZeroing,
  );
}

/// Adjusts advances of spaces mapped to a fallback glyph.
void fallbackSpaces(ShapingFont font, ShapingBuffer buffer) {
  final horizontal = buffer.direction.isHorizontal;
  for (var i = 0; i < buffer.info.length; i++) {
    final info = buffer.info[i];
    if (!info.isUnicodeSpace || info.ligated) continue;
    final pos = buffer.pos[i];
    void setAdvance(int x, int y) {
      if (horizontal) {
        pos.xAdvance = x;
      } else {
        pos.yAdvance = y;
      }
    }

    if (buffer.invisibleGlyph != 0 && info.glyph == buffer.invisibleGlyph) {
      setAdvance(font.xScale ~/ 4, -font.yScale ~/ 4);
    }
    final type = info.unicodeSpaceFallbackType;
    switch (type) {
      case spaceEM ||
          spaceEM2 ||
          spaceEM3 ||
          spaceEM4 ||
          spaceEM5 ||
          spaceEM6 ||
          spaceEM16:
        setAdvance(
          (font.xScale + type ~/ 2) ~/ type,
          -((font.yScale + type ~/ 2) ~/ type),
        );
      case space4EM18:
        setAdvance(font.xScale * 4 ~/ 18, -font.yScale * 4 ~/ 18);
      case spaceFigure:
        for (var u = 0x30; u <= 0x39; u++) {
          final glyph = font.glyphOf(u);
          if (glyph == 0) continue;
          setAdvance(font.glyphHAdvance(glyph), font.getGlyphVAdvance(glyph));
          break;
        }
      case spacePunctuation:
        var glyph = font.glyphOf(0x2e);
        if (glyph == 0) glyph = font.glyphOf(0x2c);
        if (glyph != 0) {
          setAdvance(font.glyphHAdvance(glyph), font.getGlyphVAdvance(glyph));
        }
      case spaceNarrow:
        if (horizontal) {
          pos.xAdvance ~/= 2;
        } else {
          pos.yAdvance ~/= 2;
        }
    }
  }
}
