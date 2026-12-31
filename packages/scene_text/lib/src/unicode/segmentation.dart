import 'unicode_properties.dart';

/// Default extended grapheme boundaries in the independent range [start, end).
///
/// Offsets are UTF-16 code units. The range endpoints are always included,
/// including an endpoint that splits a surrogate pair.
Iterable<int> graphemeBoundaries(String text, [int start = 0, int? end]) sync* {
  final limit = RangeError.checkValidRange(start, end, text.length);
  // GB1.
  yield start;
  if (start == limit) return;
  final state = _GraphemeState();
  for (var offset = start; offset < limit;) {
    final cp = _codePointAt(text, offset, limit);
    if (state.add(cp) && offset != start) yield offset;
    offset += cp > 0xffff ? 2 : 1;
  }
  // GB2.
  yield limit;
}

/// The first grapheme boundary strictly after [index], or the text end.
///
/// Reads only neighboring clusters and the context their rules require.
int nextGraphemeBoundary(String text, int index) {
  RangeError.checkValueInInterval(index, 0, text.length, 'index');
  if (index == text.length) return index;
  var offset = index;
  if (_splitsSurrogate(text, offset)) offset--;
  offset += _codePointAt(text, offset, text.length) > 0xffff ? 2 : 1;
  while (offset < text.length && !_graphemeBoundaryAt(text, offset)) {
    offset += _codePointAt(text, offset, text.length) > 0xffff ? 2 : 1;
  }
  return offset;
}

/// The first grapheme boundary strictly before [index], or zero.
///
/// Reads only neighboring clusters and the context their rules require.
int previousGraphemeBoundary(String text, int index) {
  RangeError.checkValueInInterval(index, 0, text.length, 'index');
  if (index == 0) return 0;
  var offset = _previousOffset(text, index);
  while (offset > 0 && !_graphemeBoundaryAt(text, offset)) {
    offset = _previousOffset(text, offset);
  }
  return offset;
}

bool _graphemeControl(GraphemeBreak value) =>
    value == GraphemeBreak.control ||
    value == GraphemeBreak.cr ||
    value == GraphemeBreak.lf;

bool? _graphemePair(GraphemeBreak left, GraphemeBreak right) {
  // GB3.
  if (left == GraphemeBreak.cr && right == GraphemeBreak.lf) return false;
  // GB4, GB5.
  if (_graphemeControl(left) || _graphemeControl(right)) return true;
  // GB6.
  if (left == GraphemeBreak.l &&
      (right == GraphemeBreak.l ||
          right == GraphemeBreak.v ||
          right == GraphemeBreak.lv ||
          right == GraphemeBreak.lvt)) {
    return false;
  }
  // GB7.
  if ((left == GraphemeBreak.lv || left == GraphemeBreak.v) &&
      (right == GraphemeBreak.v || right == GraphemeBreak.t)) {
    return false;
  }
  // GB8.
  if ((left == GraphemeBreak.lvt || left == GraphemeBreak.t) &&
      right == GraphemeBreak.t) {
    return false;
  }
  // GB9.
  if (right == GraphemeBreak.extend || right == GraphemeBreak.zwj) return false;
  // GB9a.
  if (right == GraphemeBreak.spacingMark) return false;
  // GB9b.
  if (left == GraphemeBreak.prepend) return false;
  return null;
}

final class _GraphemeState {
  GraphemeBreak _previous = GraphemeBreak.other;
  bool _linker = false;
  bool _pictographicExtend = false;
  bool _pictographicZwj = false;
  int _regionalCount = 0;

  bool add(int cp) {
    final current = UnicodeProperties.graphemeBreak(cp);
    final conjunct = UnicodeProperties.indicConjunctBreak(cp);
    final pictographic = UnicodeProperties.isExtendedPictographic(cp);
    final pair = _graphemePair(_previous, current);
    // GB9c, Unicode 18 permits a linker without a preceding consonant.
    final conjunctJoin = _linker && conjunct == IndicConjunctBreak.consonant;
    // GB11.
    final emojiJoin = _pictographicZwj && pictographic;
    // GB12, GB13.
    final regionalJoin =
        current == GraphemeBreak.regionalIndicator && _regionalCount.isOdd;
    // GB999.
    final boundary = pair ?? !(conjunctJoin || emojiJoin || regionalJoin);
    if (conjunct != IndicConjunctBreak.extend) {
      _linker = conjunct == IndicConjunctBreak.linker;
    }
    _pictographicZwj = current == GraphemeBreak.zwj && _pictographicExtend;
    if (current != GraphemeBreak.extend) {
      _pictographicExtend = pictographic;
    }
    _regionalCount = current == GraphemeBreak.regionalIndicator
        ? _regionalCount + 1
        : 0;
    _previous = current;
    return boundary;
  }
}

bool _graphemeBoundaryAt(String text, int index) {
  final leftOffset = _previousOffset(text, index);
  final left = UnicodeProperties.graphemeBreak(
    _codePointAt(text, leftOffset, text.length),
  );
  final cp = _codePointAt(text, index, text.length);
  final right = UnicodeProperties.graphemeBreak(cp);
  final pair = _graphemePair(left, right);
  if (pair != null) return pair;
  // GB9c.
  if (UnicodeProperties.indicConjunctBreak(cp) ==
      IndicConjunctBreak.consonant) {
    var offset = index;
    while (offset > 0) {
      offset = _previousOffset(text, offset);
      final conjunct = UnicodeProperties.indicConjunctBreak(
        _codePointAt(text, offset, text.length),
      );
      if (conjunct == IndicConjunctBreak.linker) return false;
      if (conjunct != IndicConjunctBreak.extend) break;
    }
  }
  // GB11.
  if (left == GraphemeBreak.zwj &&
      UnicodeProperties.isExtendedPictographic(cp)) {
    var offset = leftOffset;
    while (offset > 0) {
      offset = _previousOffset(text, offset);
      final previous = _codePointAt(text, offset, text.length);
      if (UnicodeProperties.isExtendedPictographic(previous)) return false;
      if (UnicodeProperties.graphemeBreak(previous) != GraphemeBreak.extend) {
        break;
      }
    }
  }
  // GB12, GB13.
  if (left == GraphemeBreak.regionalIndicator &&
      right == GraphemeBreak.regionalIndicator) {
    var count = 0;
    var offset = index;
    while (offset > 0) {
      offset = _previousOffset(text, offset);
      if (UnicodeProperties.graphemeBreak(
            _codePointAt(text, offset, text.length),
          ) !=
          GraphemeBreak.regionalIndicator) {
        break;
      }
      count++;
    }
    if (count.isOdd) return false;
  }
  // GB999.
  return true;
}

/// Default word boundaries in the independent range [start, end).
///
/// Offsets are UTF-16 code units and include both range endpoints.
// TODO(text-dictionary-word-boundaries): the default rules put a boundary
// after every letter of a script written without spaces, so selecting a
// Thai, Lao, Khmer or Burmese word selects one letter. Take word
// dictionaries as lineBreaks does and keep, inside their runs, only the
// boundaries dictionaryBreaks returns. TextLayout would pass the ones its
// styles carry.
Iterable<int> wordBoundaries(String text, [int start = 0, int? end]) sync* {
  final limit = RangeError.checkValidRange(start, end, text.length);
  // WB1.
  yield start;
  if (start == limit) return;
  final scalars = _Scalars(text, start, limit);
  final classes = [
    for (final cp in scalars.values) UnicodeProperties.wordBreak(cp),
  ];
  final next = List<int>.filled(classes.length + 1, classes.length);
  for (var i = classes.length - 1; i >= 0; i--) {
    next[i] = _wordIgnored(classes[i]) ? next[i + 1] : i;
  }
  var previous = WordBreak.other;
  var beforePrevious = WordBreak.other;
  var regionalCount = 0;
  for (var i = 0; i < classes.length; i++) {
    final current = classes[i];
    if (i > 0) {
      final after = next[i + 1];
      final following = after == classes.length
          ? WordBreak.other
          : classes[after];
      if (_wordBoundary(
        classes[i - 1],
        current,
        beforePrevious,
        previous,
        following,
        regionalCount,
        scalars.values[i],
      )) {
        yield scalars.offsets[i];
      }
    }
    if (!_wordIgnored(current)) {
      beforePrevious = previous;
      previous = current;
      regionalCount = current == WordBreak.regionalIndicator
          ? regionalCount + 1
          : 0;
    }
  }
  // TODO(text-dictionary-breaks): Refine complex-context SA words with a dictionary.
  // WB2.
  yield limit;
}

bool _wordIgnored(WordBreak value) =>
    value == WordBreak.extend ||
    value == WordBreak.format ||
    value == WordBreak.zwj;

bool _wordNewline(WordBreak value) =>
    value == WordBreak.cr ||
    value == WordBreak.lf ||
    value == WordBreak.newline;

bool _wordLetter(WordBreak value) =>
    value == WordBreak.aLetter || value == WordBreak.hebrewLetter;

bool _wordMidLetter(WordBreak value) =>
    value == WordBreak.midLetter ||
    value == WordBreak.midNumLet ||
    value == WordBreak.singleQuote;

bool _wordMidNumber(WordBreak value) =>
    value == WordBreak.midNum ||
    value == WordBreak.midNumLet ||
    value == WordBreak.singleQuote;

bool _wordExtensible(WordBreak value) =>
    _wordLetter(value) ||
    value == WordBreak.numeric ||
    value == WordBreak.katakana;

bool _wordBoundary(
  WordBreak adjacent,
  WordBreak right,
  WordBreak beforeLeft,
  WordBreak left,
  WordBreak afterRight,
  int regionalCount,
  int cp,
) {
  // WB3.
  if (adjacent == WordBreak.cr && right == WordBreak.lf) return false;
  // WB3a, WB3b.
  if (_wordNewline(adjacent) || _wordNewline(right)) return true;
  // WB3c.
  if (adjacent == WordBreak.zwj &&
      UnicodeProperties.isExtendedPictographic(cp)) {
    return false;
  }
  // WB3d.
  if (adjacent == WordBreak.wSegSpace && right == WordBreak.wSegSpace) {
    return false;
  }
  // WB4. Subsequent rules use neighbors with ignored classes removed.
  if (_wordIgnored(right)) return false;
  // WB5.
  if (_wordLetter(left) && _wordLetter(right)) return false;
  // WB6.
  if (_wordLetter(left) && _wordMidLetter(right) && _wordLetter(afterRight)) {
    return false;
  }
  // WB7.
  if (_wordLetter(beforeLeft) && _wordMidLetter(left) && _wordLetter(right)) {
    return false;
  }
  // WB7a.
  if (left == WordBreak.hebrewLetter && right == WordBreak.singleQuote) {
    return false;
  }
  // WB7b.
  if (left == WordBreak.hebrewLetter &&
      right == WordBreak.doubleQuote &&
      afterRight == WordBreak.hebrewLetter) {
    return false;
  }
  // WB7c.
  if (beforeLeft == WordBreak.hebrewLetter &&
      left == WordBreak.doubleQuote &&
      right == WordBreak.hebrewLetter) {
    return false;
  }
  // WB8.
  if (left == WordBreak.numeric && right == WordBreak.numeric) return false;
  // WB9.
  if (_wordLetter(left) && right == WordBreak.numeric) return false;
  // WB10.
  if (left == WordBreak.numeric && _wordLetter(right)) return false;
  // WB11.
  if (beforeLeft == WordBreak.numeric &&
      _wordMidNumber(left) &&
      right == WordBreak.numeric) {
    return false;
  }
  // WB12.
  if (left == WordBreak.numeric &&
      _wordMidNumber(right) &&
      afterRight == WordBreak.numeric) {
    return false;
  }
  // WB13.
  if (left == WordBreak.katakana && right == WordBreak.katakana) return false;
  // WB13a.
  if ((_wordExtensible(left) || left == WordBreak.extendNumLet) &&
      right == WordBreak.extendNumLet) {
    return false;
  }
  // WB13b.
  if (left == WordBreak.extendNumLet && _wordExtensible(right)) return false;
  // WB15, WB16.
  if (left == WordBreak.regionalIndicator &&
      right == WordBreak.regionalIndicator &&
      regionalCount.isOdd) {
    return false;
  }
  // WB999.
  return true;
}

/// Default sentence boundaries in the independent range [start, end).
///
/// Offsets are UTF-16 code units and include both range endpoints.
Iterable<int> sentenceBoundaries(String text, [int start = 0, int? end]) sync* {
  final limit = RangeError.checkValidRange(start, end, text.length);
  // SB1.
  yield start;
  if (start == limit) return;
  final scalars = _Scalars(text, start, limit);
  final classes = [
    for (final cp in scalars.values) UnicodeProperties.sentenceBreak(cp),
  ];
  // SB8. Cache the unbounded lookahead once, including ignored characters.
  final lowerAhead = List<bool>.filled(classes.length + 1, false);
  for (var i = classes.length - 1; i >= 0; i--) {
    final value = classes[i];
    lowerAhead[i] =
        value == SentenceBreak.lower ||
        (value != SentenceBreak.upper &&
            value != SentenceBreak.oLetter &&
            !_sentenceSeparator(value) &&
            !_sentenceTerm(value) &&
            lowerAhead[i + 1]);
  }
  var previous = SentenceBreak.other;
  var beforePrevious = SentenceBreak.other;
  var term = SentenceBreak.other;
  var closing = false;
  for (var i = 0; i < classes.length; i++) {
    final current = classes[i];
    if (i > 0 &&
        _sentenceBoundary(
          classes[i - 1],
          current,
          beforePrevious,
          previous,
          term,
          closing,
          lowerAhead[i],
        )) {
      yield scalars.offsets[i];
    }
    // SB5. Ignore characters only in the contexts after the early rules.
    if (_sentenceIgnored(current)) continue;
    beforePrevious = previous;
    previous = current;
    if (_sentenceTerm(current)) {
      term = current;
      closing = true;
    } else if (closing && current == SentenceBreak.close) {
      // SATerm Close*.
    } else if (_sentenceTerm(term) && current == SentenceBreak.sp) {
      closing = false;
    } else {
      term = SentenceBreak.other;
      closing = false;
    }
  }
  // SB2.
  yield limit;
}

bool _sentenceIgnored(SentenceBreak value) =>
    value == SentenceBreak.extend || value == SentenceBreak.format;

bool _sentenceSeparator(SentenceBreak value) =>
    value == SentenceBreak.sep ||
    value == SentenceBreak.cr ||
    value == SentenceBreak.lf;

bool _sentenceTerm(SentenceBreak value) =>
    value == SentenceBreak.aTerm || value == SentenceBreak.sTerm;

bool _sentenceBoundary(
  SentenceBreak adjacent,
  SentenceBreak right,
  SentenceBreak beforeLeft,
  SentenceBreak left,
  SentenceBreak term,
  bool closing,
  bool lowerAhead,
) {
  // SB3.
  if (adjacent == SentenceBreak.cr && right == SentenceBreak.lf) return false;
  // SB4. This also covers the optional ParaSep in SB11.
  if (_sentenceSeparator(adjacent)) return true;
  // SB5.
  if (_sentenceIgnored(right)) return false;
  // SB6.
  if (left == SentenceBreak.aTerm && right == SentenceBreak.numeric) {
    return false;
  }
  // SB7.
  if ((beforeLeft == SentenceBreak.upper ||
          beforeLeft == SentenceBreak.lower) &&
      left == SentenceBreak.aTerm &&
      right == SentenceBreak.upper) {
    return false;
  }
  // SB8.
  if (term == SentenceBreak.aTerm && lowerAhead) return false;
  // SB8a.
  if (_sentenceTerm(term) &&
      (right == SentenceBreak.sContinue || _sentenceTerm(right))) {
    return false;
  }
  // SB9.
  if (closing &&
      (right == SentenceBreak.close ||
          right == SentenceBreak.sp ||
          _sentenceSeparator(right))) {
    return false;
  }
  // SB10.
  if (_sentenceTerm(term) &&
      (right == SentenceBreak.sp || _sentenceSeparator(right))) {
    return false;
  }
  // SB11.
  if (_sentenceTerm(term)) return true;
  // SB998.
  return false;
}

final class _Scalars {
  _Scalars(String text, int start, int end) {
    for (var offset = start; offset < end;) {
      final cp = _codePointAt(text, offset, end);
      offsets.add(offset);
      values.add(cp);
      offset += cp > 0xffff ? 2 : 1;
    }
  }

  final List<int> values = [];
  final List<int> offsets = [];
}

int _codePointAt(String text, int offset, int end) {
  final first = text.codeUnitAt(offset);
  if (first >= 0xd800 && first <= 0xdbff && offset + 1 < end) {
    final second = text.codeUnitAt(offset + 1);
    if (second >= 0xdc00 && second <= 0xdfff) {
      return 0x10000 + (first - 0xd800) * 0x400 + second - 0xdc00;
    }
  }
  return first;
}

bool _splitsSurrogate(String text, int offset) {
  if (offset == 0 || offset == text.length) return false;
  final before = text.codeUnitAt(offset - 1);
  final after = text.codeUnitAt(offset);
  return before >= 0xd800 &&
      before <= 0xdbff &&
      after >= 0xdc00 &&
      after <= 0xdfff;
}

int _previousOffset(String text, int offset) {
  final previous = offset - 1;
  return _splitsSurrogate(text, previous) ? previous - 1 : previous;
}
