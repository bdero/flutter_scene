import '../../font/font_data.dart';
import '../../opentype/kern_table.dart';
import 'buffer.dart';
import 'font.dart';

/// Applies legacy pair kerning in visual glyph order.
void positionKern(
  ShapingFont font,
  ShapingBuffer buffer, {
  int kernMask = 0xffffffff,
}) {
  final table = kernTableOf(font.face);
  if (table == null || kernMask == 0) return;
  final reverse = buffer.direction.isBackward;
  if (reverse) buffer.reverse();
  buffer.unsafeToConcat(0, buffer.info.length);
  var seenCrossStream = false;
  for (var tableIndex = 0; tableIndex < table.subtables.length; tableIndex++) {
    final subtable = table.subtables[tableIndex];
    if (subtable == null ||
        subtable.horizontal != buffer.direction.isHorizontal ||
        subtable.variation) {
      continue;
    }
    final data = subtable.data;
    if (data == null) continue;
    if (subtable.crossStream && !seenCrossStream) {
      seenCrossStream = true;
      for (final pos in buffer.pos) {
        pos.attachType = 2;
        pos.attachChain = buffer.direction.isForward ? -1 : 1;
      }
    }
    if (data is KernStateMachine) {
      final bytes = font.face.tableBytes('kern');
      if (bytes != null) {
        final machine = _stateMachineAt(FontBytes(bytes), tableIndex);
        if (machine != null) {
          _applyStateMachine(
            machine,
            font,
            buffer,
            kernMask,
            subtable.crossStream,
          );
        }
      }
      continue;
    }
    int adjustment(int left, int right) => switch (data) {
      KernPairs() => data.adjustment(left, right),
      KernClasses() => data.adjustment(left, right),
      KernIndexes() => data.adjustment(left, right),
      _ => 0,
    };
    for (var i = 0; i < buffer.info.length; i++) {
      final first = buffer.info[i];
      if (first.mask & kernMask == 0 || first.isMark) continue;
      var j = i + 1;
      while (j < buffer.info.length &&
          (buffer.info[j].isMark || buffer.info[j].isDefaultIgnorable)) {
        j++;
      }
      if (j == buffer.info.length) break;
      final second = buffer.info[j];
      if (second.mask & kernMask == 0) {
        i = j - 1;
        continue;
      }
      final raw = adjustment(first.glyph, second.glyph);
      if (raw == 0) {
        i = j - 1;
        continue;
      }
      final horizontal = buffer.direction.isHorizontal;
      final value = horizontal ? font.emScaleX(raw) : font.emScaleY(raw);
      final firstPos = buffer.pos[i], secondPos = buffer.pos[j];
      if (subtable.crossStream) {
        if (horizontal) {
          secondPos.yOffset = value;
        } else {
          secondPos.xOffset = value;
        }
      } else {
        final kern1 = (value / 2).floor(), kern2 = value - (value / 2).floor();
        if (horizontal) {
          firstPos.xAdvance += kern1;
          secondPos.xAdvance += kern2;
          secondPos.xOffset += kern2;
        } else {
          firstPos.yAdvance += kern1;
          secondPos.yAdvance += kern2;
          secondPos.yOffset += kern2;
        }
      }
      buffer.unsafeToBreak(i, j + 1);
      i = j - 1;
    }
  }
  if (reverse) buffer.reverse();
}

FontBytes? _stateMachineAt(FontBytes table, int index) {
  try {
    final apple = table.u16(0) == 1;
    var offset = apple ? 8 : 4;
    final header = apple ? 8 : 6;
    for (var i = 0; i <= index && offset + header <= table.length; i++) {
      final length = apple ? table.u32(offset) : table.u16(offset + 2);
      if (length < header || offset + length > table.length) return null;
      if (i == index) return table.sub(offset + header, length - header);
      offset += length;
    }
  } on FontFormatException {
    return null;
  }
  return null;
}

void _applyStateMachine(
  FontBytes machine,
  ShapingFont font,
  ShapingBuffer buffer,
  int kernMask,
  bool crossStream,
) {
  try {
    // OpenType 1.9.1, kern table, format 1 state table.
    final stateSize = machine.u16(0), classOffset = machine.u16(2);
    final stateOffset = machine.u16(4), entryOffset = machine.u16(6);
    if (stateSize < 4 || stateOffset > entryOffset) return;
    machine.check(stateOffset, entryOffset - stateOffset);
    final stateCount = (entryOffset - stateOffset) ~/ stateSize;
    final firstGlyph = machine.u16(classOffset);
    final classCount = machine.u16(classOffset + 2);
    machine.check(classOffset + 4, classCount);
    (int, int) entry(int state, int klass) {
      if (state < 0 || state >= stateCount || klass >= stateSize) return (0, 0);
      final index = machine.u8(stateOffset + state * stateSize + klass);
      final offset = entryOffset + index * 4;
      final nextState = (machine.u16(offset) - stateOffset) ~/ stateSize;
      return (nextState, machine.u16(offset + 2));
    }

    var state = 0, index = 0;
    final stack = <int>[];
    while (index <= buffer.info.length && buffer.maxOps-- > 0) {
      var klass = 0;
      if (index < buffer.info.length) {
        final glyph = buffer.info[index].glyph;
        final classIndex = glyph - firstGlyph;
        klass = glyph == 0xffff ? 2 : 1;
        if (classIndex >= 0 && classIndex < classCount) {
          klass = machine.u8(classOffset + 4 + classIndex);
        }
      }
      final current = entry(state, klass), initial = entry(0, klass);
      final flags = current.$2, nextState = current.$1;
      final actionable = flags & 0x3fff != 0;
      final safe =
          !actionable &&
          (state == 0 ||
              flags & 0x4000 != 0 && nextState == 0 ||
              initial.$2 & 0x3fff == 0 &&
                  nextState == initial.$1 &&
                  flags & 0x4000 == initial.$2 & 0x4000) &&
          entry(state, 0).$2 & 0x3fff == 0;
      if (!safe && index != 0 && index < buffer.info.length) {
        buffer.unsafeToBreak(index - 1, index + 1);
      }
      if (flags & 0x8000 != 0) {
        if (stack.length < 8) {
          stack.add(index);
        } else {
          stack.clear();
        }
      }
      if (actionable && stack.isNotEmpty) {
        var action = flags & 0x3fff;
        machine.check(action, stack.length * 2);
        var last = false;
        while (!last && stack.isNotEmpty) {
          final glyphIndex = stack.removeLast();
          var value = machine.i16(action);
          action += 2;
          if (glyphIndex >= buffer.pos.length) continue;
          last = value.isOdd;
          value &= ~1;
          final pos = buffer.pos[glyphIndex];
          if (crossStream) {
            if (value == -0x8000) {
              pos.attachChain = 0;
              pos.attachType = 0;
              if (buffer.direction.isHorizontal) {
                pos.yOffset = 0;
              } else {
                pos.xOffset = 0;
              }
            } else if (pos.attachType != 0) {
              if (buffer.direction.isHorizontal) {
                pos.yOffset += font.emScaleY(value);
              } else {
                pos.xOffset += font.emScaleX(value);
              }
            }
          } else if (buffer.info[glyphIndex].mask & kernMask != 0) {
            if (buffer.direction.isHorizontal) {
              final scaled = font.emScaleX(value);
              pos.xAdvance += scaled;
              pos.xOffset += scaled;
            } else {
              final scaled = font.emScaleY(value);
              pos.yAdvance += scaled;
              pos.yOffset += scaled;
            }
          }
        }
      }
      state = nextState;
      if (index == buffer.info.length) break;
      if (flags & 0x4000 == 0) index++;
    }
  } on FontFormatException {
    // Ignore a truncated optional state machine.
  }
}
