import 'dart:typed_data';

import 'unicode_properties.dart';

part 'bidi_brackets.g.dart';

/// The base direction of a paragraph.
enum WritingDirection {
  /// Left to right.
  ltr,

  /// Right to left.
  rtl,
}

/// A contiguous UTF-16 range with one resolved line level.
final class BidiRun {
  const BidiRun._(this.start, this.end, this.level);

  /// The inclusive offset relative to the analyzed paragraph.
  final int start;

  /// The exclusive offset relative to the analyzed paragraph.
  final int end;

  /// The resolved level after L1, odd for right to left.
  final int level;
}

/// One paragraph resolved by UAX #9, Unicode 18.0.0.
///
/// All result indices are UTF-16 offsets relative to the analyzed slice.
/// Paragraph resolution stops at I2. Line methods apply L1 and L2 without
/// changing [levels]. Characters removed by X9 are omitted from line results.
final class BidiParagraph {
  BidiParagraph._(
    this.level,
    this._codePoints,
    this._offsets,
    this._originalTypes,
    this._scalarLevels,
    Uint8List codeUnitLevels,
  ) : levels = codeUnitLevels.asUnmodifiableView();

  /// Resolves the paragraph in the half-open [start], [end] range of [text].
  ///
  /// A null [direction] selects P2 and P3, defaulting to left to right.
  /// The caller splits paragraphs at B characters, keeping each B at the
  /// end of its paragraph. Empty paragraphs are accepted. Invalid ranges,
  /// including boundaries within surrogate pairs, throw [RangeError].
  /// A B character before the end of the slice throws [ArgumentError].
  factory BidiParagraph.analyze(
    String text, {
    int start = 0,
    int? end,
    WritingDirection? direction,
  }) {
    final stop = RangeError.checkValidRange(start, end, text.length);
    _checkBoundary(text, start);
    _checkBoundary(text, stop);
    final codePoints = <int>[];
    final offsets = <int>[];
    final original = <BidiClass>[];
    var simple = true;
    for (var i = start; i < stop;) {
      offsets.add(i - start);
      var cp = text.codeUnitAt(i++);
      if (_highSurrogate(cp) && i < stop) {
        final low = text.codeUnitAt(i);
        if (_lowSurrogate(low)) {
          cp = 0x10000 + (cp - 0xd800) * 0x400 + low - 0xdc00;
          i++;
        }
      }
      final type = UnicodeProperties.bidiClass(cp);
      if (type == _b && i != stop) {
        throw ArgumentError('The range contains more than one paragraph');
      }
      codePoints.add(cp);
      original.add(type);
      if (simple && _complex(type)) simple = false;
    }
    offsets.add(stop - start);
    // With no right-to-left, Arabic number or explicit formatting character
    // in a left-to-right paragraph, every character resolves to level 0.
    if (simple && direction != WritingDirection.rtl) {
      return BidiParagraph._(
        0,
        codePoints,
        offsets,
        original,
        Uint8List(codePoints.length),
        Uint8List(stop - start),
      );
    }
    final resolver = _Resolver(codePoints, original);
    final base = switch (direction) {
      WritingDirection.ltr => 0,
      WritingDirection.rtl => 1,
      null => resolver.firstStrong(0, original.length),
    };
    resolver.resolve(base);
    final units = Uint8List(stop - start);
    for (var i = 0; i < codePoints.length; i++) {
      units.fillRange(offsets[i], offsets[i + 1], resolver.levels[i]);
    }
    return BidiParagraph._(
      base,
      codePoints,
      offsets,
      original,
      resolver.levels,
      units,
    );
  }

  /// The paragraph embedding level, zero or one.
  final int level;

  /// Unmodifiable levels after I2, one per paragraph UTF-16 code unit.
  ///
  /// Both halves of a surrogate pair have the same level. Levels of X9
  /// characters are retained for indexing but have no ordering significance.
  final Uint8List levels;

  final List<int> _codePoints;
  final List<int> _offsets;
  final List<BidiClass> _originalTypes;
  final Uint8List _scalarLevels;

  /// Returns the line's runs in visual order after L1 and L2.
  ///
  /// [lineStart] and [lineEnd] are paragraph-relative UTF-16 boundaries.
  /// X9 characters leave gaps between ranges. Within each odd-level run,
  /// code points are displayed in reverse logical order. L3 mark placement
  /// remains the responsibility of shaping and layout.
  List<BidiRun> lineRuns(int lineStart, int lineEnd) {
    RangeError.checkValidRange(lineStart, lineEnd, levels.length);
    final first = _boundaryIndex(lineStart);
    final stop = _boundaryIndex(lineEnd);
    final lineLevels = _scalarLevels.sublist(first, stop);

    // L1 uses original types and ignores characters removed by X9.
    void resetBefore(int end) {
      for (var i = end - 1; i >= first; i--) {
        final type = _originalTypes[i];
        if (_removed(type)) continue;
        if (!_l1Space(type)) break;
        lineLevels[i - first] = level;
      }
    }

    for (var i = first; i < stop; i++) {
      final type = _originalTypes[i];
      if (type == _b || type == _s) {
        lineLevels[i - first] = level;
        resetBefore(i);
      }
    }
    resetBefore(stop);

    final runs = <BidiRun>[];
    var maximum = 0;
    var minimumOdd = 127;
    for (var i = first; i < stop; i++) {
      if (_removed(_originalTypes[i])) continue;
      final current = lineLevels[i - first];
      if (current > maximum) maximum = current;
      if (current.isOdd && current < minimumOdd) minimumOdd = current;
      if (runs.isNotEmpty &&
          runs.last.level == current &&
          runs.last.end == _offsets[i]) {
        final previous = runs.removeLast();
        runs.add(BidiRun._(previous.start, _offsets[i + 1], current));
      } else {
        runs.add(BidiRun._(_offsets[i], _offsets[i + 1], current));
      }
    }
    // L2 can reverse runs because every code point in a run has one level.
    for (var threshold = maximum; threshold >= minimumOdd; threshold--) {
      for (var i = 0; i < runs.length;) {
        if (runs[i].level < threshold) {
          i++;
          continue;
        }
        final begin = i++;
        while (i < runs.length && runs[i].level >= threshold) {
          i++;
        }
        for (var a = begin, b = i - 1; a < b; a++, b--) {
          final temporary = runs[a];
          runs[a] = runs[b];
          runs[b] = temporary;
        }
      }
    }
    return runs;
  }

  /// Maps visual UTF-16 positions to paragraph-relative logical offsets.
  ///
  /// X9 characters are omitted. Surrogate pairs retain their internal
  /// high-surrogate, low-surrogate order, including within right-to-left runs.
  Int32List visualOrder(int lineStart, int lineEnd) {
    final runs = lineRuns(lineStart, lineEnd);
    var count = 0;
    for (final run in runs) {
      count += run.end - run.start;
    }
    final result = Int32List(count);
    var position = 0;
    for (final run in runs) {
      if (run.level.isEven) {
        for (var i = run.start; i < run.end; i++) {
          result[position++] = i;
        }
      } else {
        final first = _boundaryIndex(run.start);
        for (var i = _boundaryIndex(run.end) - 1; i >= first; i--) {
          for (var unit = _offsets[i]; unit < _offsets[i + 1]; unit++) {
            result[position++] = unit;
          }
        }
      }
    }
    return result;
  }

  /// Whether L4 requires a mirrored glyph at paragraph-relative [index].
  ///
  /// Either code unit of a surrogate pair gives the same result. A true
  /// result may require a font glyph variant without an encoded counterpart.
  bool mirrored(int index) {
    RangeError.checkValidIndex(index, levels, 'index');
    if (levels[index].isEven) return false;
    var scalar = _lowerBound(_offsets, index);
    if (_offsets[scalar] != index) scalar--;
    final cp = _codePoints[scalar];
    return UnicodeProperties.mirroringGlyph(cp) != cp ||
        _bidiMirroredWithoutGlyph.contains(cp);
  }

  int _boundaryIndex(int offset) {
    final i = _lowerBound(_offsets, offset);
    if (_offsets[i] != offset) {
      throw RangeError('A line boundary splits a surrogate pair');
    }
    return i;
  }
}

final class _Resolver {
  _Resolver(this.codePoints, this.original)
    : types = List.of(original),
      levels = Uint8List(original.length),
      matchingPdi = Int32List(original.length)
        ..fillRange(0, original.length, -1) {
    final isolates = <int>[];
    for (var i = 0; i < original.length; i++) {
      if (_isolate(original[i])) {
        isolates.add(i);
      } else if (original[i] == _pdi && isolates.isNotEmpty) {
        matchingPdi[isolates.removeLast()] = i;
      }
    }
  }

  final List<int> codePoints;
  final List<BidiClass> original;
  final List<BidiClass> types;
  final Uint8List levels;
  final Int32List matchingPdi;

  int firstStrong(int start, int end) {
    for (var i = start; i < end; i++) {
      final type = original[i];
      if (type == _l) return 0;
      if (type == _r || type == _al) return 1;
      if (_isolate(type)) {
        final match = matchingPdi[i];
        if (match < 0) break;
        i = match;
      }
    }
    return 0;
  }

  void resolve(int base) {
    _explicit(base);
    _sequences(base);
  }

  void _explicit(int base) {
    // X1 through X8. Overflow isolates shield overflow embeddings from PDF.
    final stack = <({int level, BidiClass? override, bool isolate})>[
      (level: base, override: null, isolate: false),
    ];
    var overflowIsolates = 0;
    var overflowEmbeddings = 0;
    var validIsolates = 0;
    for (var i = 0; i < types.length; i++) {
      final type = original[i];
      final status = stack.last;
      levels[i] = status.level;
      if (_embedding(type) || _isolate(type)) {
        final isolate = _isolate(type);
        if (isolate && status.override != null) types[i] = status.override!;
        final right =
            type == _rle ||
            type == _rlo ||
            type == _rli ||
            (type == _fsi &&
                firstStrong(
                      i + 1,
                      matchingPdi[i] < 0 ? types.length : matchingPdi[i],
                    ) ==
                    1);
        final next =
            status.level +
            (right ? 1 + status.level % 2 : 2 - status.level % 2);
        if (next <= 125 && overflowIsolates == 0 && overflowEmbeddings == 0) {
          stack.add((
            level: next,
            override: type == _lro
                ? _l
                : type == _rlo
                ? _r
                : null,
            isolate: isolate,
          ));
          if (isolate) validIsolates++;
        } else if (isolate) {
          overflowIsolates++;
        } else if (overflowIsolates == 0) {
          overflowEmbeddings++;
        }
      } else if (type == _pdi) {
        if (overflowIsolates > 0) {
          overflowIsolates--;
        } else if (validIsolates > 0) {
          overflowEmbeddings = 0;
          while (!stack.last.isolate) {
            stack.removeLast();
          }
          stack.removeLast();
          validIsolates--;
        }
        levels[i] = stack.last.level;
        types[i] = stack.last.override ?? type;
      } else if (type == _pdf) {
        if (overflowIsolates > 0) continue;
        if (overflowEmbeddings > 0) {
          overflowEmbeddings--;
        } else if (stack.length > 1 && !status.isolate) {
          stack.removeLast();
        }
      } else if (type == _b) {
        levels[i] = base;
      } else if (type != _bn) {
        types[i] = status.override ?? type;
      }
    }
  }

  void _sequences(int base) {
    // X9 and X10. Keep explicit levels intact until all boundaries are known.
    final active = <int>[];
    final runs = <({int start, int end})>[];
    final runOf = Int32List(types.length);
    for (var i = 0; i < types.length; i++) {
      if (_removed(original[i])) continue;
      if (active.isEmpty || levels[i] != levels[active.last]) {
        runs.add((start: active.length, end: active.length + 1));
      } else {
        runs[runs.length - 1] = (
          start: runs.last.start,
          end: active.length + 1,
        );
      }
      runOf[i] = runs.length - 1;
      active.add(i);
    }
    final next = Int32List(runs.length)..fillRange(0, runs.length, -1);
    final linked = Uint8List(runs.length);
    for (var r = 0; r < runs.length; r++) {
      final last = active[runs[r].end - 1];
      if (_isolate(original[last]) && matchingPdi[last] >= 0) {
        final target = runOf[matchingPdi[last]];
        next[r] = target;
        linked[target] = 1;
      }
    }
    final explicit = Uint8List.fromList(levels);
    for (var r = 0; r < runs.length; r++) {
      if (linked[r] != 0) continue;
      final sequence = <int>[];
      var lastRun = r;
      for (var current = r; current >= 0; current = next[current]) {
        final run = runs[current];
        sequence.addAll(active.getRange(run.start, run.end));
        lastRun = current;
      }
      final before = runs[r].start == 0
          ? base
          : explicit[active[runs[r].start - 1]];
      final end = runs[lastRun].end;
      final after = end == active.length || _isolate(original[sequence.last])
          ? base
          : explicit[active[end]];
      final embedding = explicit[sequence.first];
      final sos = _direction(embedding > before ? embedding : before);
      final eos = _direction(embedding > after ? embedding : after);
      _implicit(sequence, embedding, sos, eos);
    }
  }

  void _implicit(
    List<int> sequence,
    int embedding,
    BidiClass sos,
    BidiClass eos,
  ) {
    final t = [for (final i in sequence) types[i]];
    final wasNsm = [for (final type in t) type == _nsm];
    // W1.
    var previous = sos;
    for (var i = 0; i < t.length; i++) {
      if (t[i] == _nsm) {
        t[i] = _isolate(previous) || previous == _pdi ? _on : previous;
      }
      previous = t[i];
    }
    // W2 and W3 preserve AL as context until every EN has been examined.
    var strong = sos;
    for (var i = 0; i < t.length; i++) {
      final type = t[i];
      if (type == _l || type == _r || type == _al) strong = type;
      if (type == _en && strong == _al) t[i] = _an;
      if (type == _al) t[i] = _r;
    }
    // W4.
    for (var i = 1; i + 1 < t.length; i++) {
      final before = t[i - 1], after = t[i + 1];
      if (before == after &&
          ((t[i] == _es && before == _en) ||
              (t[i] == _cs && (before == _en || before == _an)))) {
        t[i] = before;
      }
    }
    // W5.
    for (var i = 0; i < t.length;) {
      if (t[i] != _et) {
        i++;
        continue;
      }
      final start = i++;
      while (i < t.length && t[i] == _et) {
        i++;
      }
      if ((start > 0 && t[start - 1] == _en) || (i < t.length && t[i] == _en)) {
        t.fillRange(start, i, _en);
      }
    }
    // W6 and W7.
    strong = sos;
    for (var i = 0; i < t.length; i++) {
      final type = t[i];
      if (type == _es || type == _et || type == _cs) t[i] = _on;
      if (type == _l || type == _r) strong = type;
      if (type == _en && strong == _l) t[i] = _l;
    }
    _brackets(sequence, t, wasNsm, embedding, sos);
    // N1 and N2.
    previous = sos;
    for (var i = 0; i < t.length;) {
      if (!_neutral(t[i])) {
        previous = _strongType(t[i]);
        i++;
        continue;
      }
      final start = i++;
      while (i < t.length && _neutral(t[i])) {
        i++;
      }
      final after = i == t.length ? eos : _strongType(t[i]);
      t.fillRange(
        start,
        i,
        previous == after ? previous : _direction(embedding),
      );
    }
    // I1 and I2.
    for (var i = 0; i < t.length; i++) {
      final type = t[i];
      levels[sequence[i]] =
          embedding +
          (embedding.isOdd
              ? (type == _r ? 0 : 1)
              : (type == _r
                    ? 1
                    : type == _l
                    ? 0
                    : 2));
    }
  }

  void _brackets(
    List<int> sequence,
    List<BidiClass> t,
    List<bool> wasNsm,
    int embedding,
    BidiClass sos,
  ) {
    // BD16. An overflowing bracket stack invalidates the whole pair list.
    final stack = <({int closing, int position})>[];
    final pairs = Int32List(t.length)..fillRange(0, t.length, -1);
    for (var i = 0; i < t.length; i++) {
      if (t[i] != _on) continue;
      final cp = codePoints[sequence[i]];
      final paired = _bidiBracketPairs[cp];
      if (paired == null) continue;
      if (_bidiOpeningBrackets.contains(cp)) {
        if (stack.length == 63) return;
        stack.add((closing: _canonicalBracket(paired), position: i));
      } else {
        final closing = _canonicalBracket(cp);
        for (var j = stack.length - 1; j >= 0; j--) {
          if (stack[j].closing != closing) continue;
          pairs[stack[j].position] = i;
          stack.length = j;
          break;
        }
      }
    }
    // N0, in opening bracket order, including following original NSMs.
    final direction = _direction(embedding);
    for (var open = 0; open < pairs.length; open++) {
      final close = pairs[open];
      if (close < 0) continue;
      BidiClass? resolved;
      var opposite = false;
      for (var i = open + 1; i < close; i++) {
        final strong = _strongType(t[i]);
        if (strong == direction) {
          resolved = direction;
          break;
        }
        if (strong == _l || strong == _r) opposite = true;
      }
      if (resolved == null && opposite) {
        resolved = sos;
        for (var i = open - 1; i >= 0; i--) {
          final strong = _strongType(t[i]);
          if (strong == _l || strong == _r) {
            resolved = strong;
            break;
          }
        }
      }
      if (resolved == null) continue;
      t[open] = t[close] = resolved;
      for (final bracket in [open, close]) {
        for (var i = bracket + 1; i < t.length && wasNsm[i]; i++) {
          t[i] = resolved;
        }
      }
    }
  }
}

int _canonicalBracket(int cp) {
  final decomposition = UnicodeProperties.decompose(cp);
  return decomposition != null && decomposition.$2 == 0 ? decomposition.$1 : cp;
}

int _lowerBound(List<int> values, int value) {
  var low = 0, high = values.length;
  while (low < high) {
    final middle = (low + high) ~/ 2;
    if (values[middle] < value) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low;
}

void _checkBoundary(String text, int offset) {
  if (offset > 0 &&
      offset < text.length &&
      _highSurrogate(text.codeUnitAt(offset - 1)) &&
      _lowSurrogate(text.codeUnitAt(offset))) {
    throw RangeError('A paragraph boundary splits a surrogate pair');
  }
}

bool _highSurrogate(int unit) => unit >= 0xd800 && unit <= 0xdbff;
bool _lowSurrogate(int unit) => unit >= 0xdc00 && unit <= 0xdfff;
bool _embedding(BidiClass type) =>
    type == _lre || type == _rle || type == _lro || type == _rlo;
bool _isolate(BidiClass type) => type == _lri || type == _rli || type == _fsi;
bool _removed(BidiClass type) =>
    _embedding(type) || type == _pdf || type == _bn;
bool _l1Space(BidiClass type) => type == _ws || _isolate(type) || type == _pdi;
bool _neutral(BidiClass type) =>
    _l1Space(type) || type == _b || type == _s || type == _on;
BidiClass _direction(int level) => level.isOdd ? _r : _l;
BidiClass _strongType(BidiClass type) => type == _en || type == _an ? _r : type;

const _l = BidiClass.leftToRight;
const _r = BidiClass.rightToLeft;
const _al = BidiClass.arabicLetter;
const _en = BidiClass.europeanNumber;
const _an = BidiClass.arabicNumber;
const _es = BidiClass.europeanSeparator;
const _et = BidiClass.europeanTerminator;
const _cs = BidiClass.commonSeparator;
const _nsm = BidiClass.nonspacingMark;
const _bn = BidiClass.boundaryNeutral;
const _b = BidiClass.paragraphSeparator;
const _s = BidiClass.segmentSeparator;
const _ws = BidiClass.whiteSpace;
const _on = BidiClass.otherNeutral;
const _lre = BidiClass.leftToRightEmbedding;
const _rle = BidiClass.rightToLeftEmbedding;
const _lro = BidiClass.leftToRightOverride;
const _rlo = BidiClass.rightToLeftOverride;
const _pdf = BidiClass.popDirectionalFormat;
const _lri = BidiClass.leftToRightIsolate;
const _rli = BidiClass.rightToLeftIsolate;
const _fsi = BidiClass.firstStrongIsolate;
const _pdi = BidiClass.popDirectionalIsolate;

bool _complex(BidiClass type) =>
    type == _r ||
    type == _al ||
    type == _an ||
    type == _lre ||
    type == _rle ||
    type == _lro ||
    type == _rlo ||
    type == _pdf ||
    type == _lri ||
    type == _rli ||
    type == _fsi ||
    type == _pdi;
