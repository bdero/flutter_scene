// Dictionary word boundaries for scripts written without spaces between
// words. Unicode gives their letters the line break class SA and leaves
// breaking inside a run of them to a dictionary (UAX #14, rule LB1).

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'unicode_properties.dart';

/// The words of one script written without spaces, which let lines break
/// between the words of an unspaced phrase.
///
/// Unicode line breaking alone keeps a whole phrase of Thai, Lao, Khmer or
/// Burmese on one line. A style's `wordDictionaries` add a break opportunity
/// at each word boundary found here, and never take one away.
///
/// A run of the script's letters is split into the dictionary words that
/// leave the fewest characters uncovered, then into the fewest pieces. Text
/// no word covers stays whole and is never cut inside a syllable.
///
/// `package:scene_text/dictionaries/` has a library each for Thai, Lao,
/// Khmer and Burmese. An app can also build one from its own word list.
// TODO(text-dictionary-frequency): equally short segmentations tie toward
// the longest first word. Word frequencies would rank them better, though
// the bundled lists carry none.
// TODO(text-dictionary-joiners): a zero width joiner or non-joiner ends a
// run, so words spelled with one never match and are left out of the
// bundled lists.
// TODO(text-dictionary-extra-words): only the first dictionary of a script
// is consulted, so an app cannot add its own words to a bundled list. Let a
// run be matched against every dictionary of its script.
final class WordDictionary {
  /// Builds a dictionary of [words] in [script].
  ///
  /// A word with a character outside the script's unspaced letters can
  /// never match and is ignored.
  factory WordDictionary(UnicodeScript script, Iterable<String> words) {
    final automaton = _Automaton.fromWords(script, words);
    return WordDictionary._(script, () => automaton);
  }

  WordDictionary._(this.script, this._load);

  /// The script whose runs this dictionary splits.
  final UnicodeScript script;

  final _Automaton Function() _load;

  // Built when text of the script first appears.
  late final _Automaton _automaton = _load();

  /// The number of words.
  int get length => _automaton.words;

  /// Whether [word] is in the dictionary.
  bool contains(String word) {
    final automaton = _automaton;
    var state = automaton.root;
    var ends = false;
    for (final rune in word.runes) {
      if (state == 0) return false;
      final edge = automaton.edge(state, automaton.symbol(rune));
      if (edge < 0) return false;
      ends = edge & _endBit != 0;
      state = edge >> _targetShift;
    }
    return ends;
  }

  bool _covers(int codePoint) =>
      UnicodeProperties.script(codePoint) == script &&
      UnicodeProperties.lineBreak(codePoint) == LineBreakClass.complexContext;
}

/// The UTF-16 offsets in [start], [end] where [dictionaries] find a word
/// boundary, in ascending order.
///
/// Each maximal run of one dictionary's letters is split on its own, by
/// the first dictionary that covers its letters. Offsets fall strictly
/// inside a run, or between two runs that touch.
List<int> dictionaryBreaks(
  String text,
  int start,
  int end,
  List<WordDictionary> dictionaries,
) {
  final breaks = <int>[];
  if (dictionaries.isEmpty) return breaks;
  // Where the run before ended, and its last code point.
  var previousEnd = -1, previous = 0;
  for (var i = start; i < end;) {
    final codePoint = _codePointAt(text, i, end);
    final size = codePoint > 0xffff ? 2 : 1;
    final dictionary = _covering(dictionaries, codePoint);
    if (dictionary == null) {
      i += size;
      continue;
    }
    // A change of script between two runs ends a word.
    if (i == previousEnd && _mayStart(codePoint) && !_holdsNext(previous)) {
      breaks.add(i);
    }
    previous = codePoint;
    var runEnd = i + size;
    while (runEnd < end) {
      final next = _codePointAt(text, runEnd, end);
      if (!dictionary._covers(next)) break;
      previous = next;
      runEnd += next > 0xffff ? 2 : 1;
    }
    segmentRun(dictionary, text, i, runEnd, breaks);
    i = previousEnd = runEnd;
  }
  return breaks;
}

/// Every word of [dictionary] in code point order, for tests.
Iterable<String> dictionaryWords(WordDictionary dictionary) sync* {
  final automaton = dictionary._automaton;
  if (automaton.root == 0) return;
  // The edge being followed at each depth, and the word spelled so far.
  final path = <int>[automaton.root];
  final word = <int>[];
  while (path.isNotEmpty) {
    final at = path.last;
    if (at < 0) {
      path.removeLast();
      if (word.isNotEmpty) word.removeLast();
      continue;
    }
    final edge = automaton.edges[at];
    path.last = edge & _lastBit != 0 ? -1 : at + 1;
    word.add(automaton.alphabet[edge & _symbolMask]);
    if (edge & _endBit != 0) yield String.fromCharCodes(word);
    final target = edge >> _targetShift;
    if (target == 0) {
      word.removeLast();
    } else {
      path.add(target);
    }
  }
}

/// The bytes [dictionary] holds once unpacked, for benchmarks.
int unpackedBytes(WordDictionary dictionary) {
  final automaton = dictionary._automaton;
  return automaton.edges.lengthInBytes + automaton.alphabet.lengthInBytes;
}

WordDictionary? _covering(List<WordDictionary> dictionaries, int codePoint) {
  // No code point below U+0E01 has line break class SA.
  if (codePoint < 0xe01) return null;
  for (final dictionary in dictionaries) {
    if (dictionary._covers(codePoint)) return dictionary;
  }
  return null;
}

int _codePointAt(String text, int i, int end) {
  final unit = text.codeUnitAt(i);
  if (unit < 0xd800 || unit > 0xdbff || i + 1 >= end) return unit;
  final low = text.codeUnitAt(i + 1);
  if (low < 0xdc00 || low > 0xdfff) return unit;
  return 0x10000 + (unit - 0xd800) * 0x400 + low - 0xdc00;
}

/// Splits the run [start], [end] of [dictionary]'s letters, adding the
/// UTF-16 offsets of its inner word boundaries to [breaks], and returns how
/// many code points no dictionary word covers.
int segmentRun(
  WordDictionary dictionary,
  String text,
  int start,
  int end,
  List<int> breaks,
) {
  final automaton = dictionary._automaton;
  final codePoints = <int>[];
  final offsets = <int>[];
  for (var i = start; i < end;) {
    final codePoint = _codePointAt(text, i, end);
    codePoints.add(codePoint);
    offsets.add(i);
    i += codePoint > 0xffff ? 2 : 1;
  }
  final n = codePoints.length;
  final symbols = Int16List(n);
  // Whether a word may start at each code point, with the run's end last.
  final open = Uint8List(n + 1);
  final myanmar = dictionary.script == UnicodeScript.myanmar;
  for (var i = 0; i < n; i++) {
    symbols[i] = automaton.symbol(codePoints[i]);
    open[i] = i == 0 || _startsSyllable(codePoints, i, myanmar) ? 1 : 0;
  }
  open[n] = 1;

  // A cost is uncovered code points times [weight] plus pieces, so fewer
  // uncovered code points always wins. Both stay exact in a double.
  final weight = n + 1.0;
  // The cheapest split of the text from each code point on, when a piece
  // starts there and when an uncovered piece is already under way.
  final fresh = Float64List(n + 1);
  final within = Float64List(n + 1);
  // Where the piece starting at each code point ends, or zero for an
  // uncovered piece.
  final wordEnd = Int32List(n + 1);
  for (var i = n - 1; i >= 0; i--) {
    final stay = weight + within[i + 1];
    within[i] = stay;
    fresh[i] = double.infinity;
    if (open[i] == 0) continue;
    var best = stay + 1;
    var bestEnd = 0;
    var state = automaton.root;
    for (var k = i; k < n && state != 0; k++) {
      final edge = automaton.edge(state, symbols[k]);
      if (edge < 0) break;
      state = edge >> _targetShift;
      if (edge & _endBit == 0) continue;
      // A repetition or abbreviation sign rides with the word before it.
      var to = k + 1;
      while (to < n && _attaches(codePoints[to])) {
        to++;
      }
      if (open[to] == 0) continue;
      final cost = 1 + fresh[to];
      if (cost > best) continue;
      best = cost;
      bestEnd = to;
    }
    fresh[i] = best;
    wordEnd[i] = bestEnd;
    if (best <= stay) within[i] = best;
  }

  for (var i = 0; i < n;) {
    if (i > 0) breaks.add(offsets[i]);
    if (wordEnd[i] != 0) {
      i = wordEnd[i];
      continue;
    }
    // An uncovered piece runs to the first place closing it costs nothing.
    i++;
    while (i < n && !(open[i] != 0 && fresh[i] <= weight + within[i + 1])) {
      i++;
    }
  }
  return fresh[0] ~/ weight;
}

// Whether a word may start at code point [i] of a run, which it may not
// where that would cut a syllable or strand a sign.
bool _startsSyllable(List<int> codePoints, int i, bool myanmar) =>
    _mayStart(codePoints[i]) &&
    !_holdsNext(codePoints[i - 1]) &&
    // A consonant silenced by a killer closes the syllable before it.
    !_killed(codePoints, i, myanmar);

// Whether [codePoint] can be the first of a syllable.
bool _mayStart(int codePoint) {
  // A combining mark, vowel sign, tone mark or medial belongs to the
  // consonant before it.
  if (_isMark(codePoint)) return false;
  final syllabic = UnicodeProperties.indicSyllabicCategory(codePoint);
  // So does a vowel or medial encoded as a letter, such as Thai SARA AA,
  // unless it is written ahead of its consonant.
  if (syllabic == IndicSyllabicCategory.consonantMedial ||
      (syllabic == IndicSyllabicCategory.vowelDependent &&
          !_writtenAhead(codePoint))) {
    return false;
  }
  // A repetition or abbreviation sign belongs to the word before it.
  return !_attaches(codePoint);
}

// Whether [codePoint] needs the character after it. A vowel written ahead
// of its consonant, such as Thai SARA E, does, and so does a stacker, Khmer
// COENG or Myanmar VIRAMA, which joins the next consonant to the one before.
bool _holdsNext(int codePoint) =>
    _writtenAhead(codePoint) ||
    UnicodeProperties.indicSyllabicCategory(codePoint) ==
        IndicSyllabicCategory.invisibleStacker;

bool _writtenAhead(int codePoint) =>
    UnicodeProperties.indicPositionalCategory(codePoint) ==
    IndicPositionalCategory.visualOrderLeft;

bool _isMark(int codePoint) =>
    switch (UnicodeProperties.generalCategory(codePoint)) {
      GeneralCategory.nonspacingMark ||
      GeneralCategory.spacingMark ||
      GeneralCategory.enclosingMark => true,
      _ => false,
    };

// The modifier letters of these scripts are their repetition marks, such
// as Thai MAI YAMOK and Khmer LEK TOO. Thai PAIYANNOI and Lao ELLIPSIS
// abbreviate the word they follow.
bool _attaches(int codePoint) =>
    codePoint == 0xe2f ||
    codePoint == 0xeaf ||
    UnicodeProperties.generalCategory(codePoint) ==
        GeneralCategory.modifierLetter;

// Whether the consonant at [i] carries a killer among its marks, such as
// Thai THANTHAKHAT or Myanmar ASAT.
bool _killed(List<int> codePoints, int i, bool myanmar) {
  for (var j = i + 1; j < codePoints.length; j++) {
    final codePoint = codePoints[j];
    if (!_isMark(codePoint)) return false;
    // Lao CANCELLATION MARK has no killer category.
    if (codePoint == 0xecc) return true;
    switch (UnicodeProperties.indicSyllabicCategory(codePoint)) {
      case IndicSyllabicCategory.pureKiller ||
          IndicSyllabicCategory.consonantKiller:
        return true;
      case IndicSyllabicCategory.vowelDependent when myanmar:
        // An ASAT after a vowel sign spells the vowel of an open syllable.
        return false;
      case IndicSyllabicCategory.invisibleStacker:
        // The stacked consonant shares the marks that follow.
        j++;
      default:
        break;
    }
  }
  return false;
}

// An edge packs its symbol in bits 0 to 7, whether it is the last edge of
// its state in bit 8, whether a word ends on it in bit 9 and the index of
// its target state's first edge from bit 10, zero for a state with no
// edges. Bit 31 stays clear so every shift is exact when compiled to
// JavaScript.
const int _symbolMask = 0xff;
const int _lastBit = 0x100;
const int _endBit = 0x200;
const int _targetShift = 10;
const int _edgeLimit = 1 << 21;

// A minimal acyclic automaton of a word list. Words that share an ending
// share its states, and a state is the run of edges that starts at its
// index.
final class _Automaton {
  _Automaton(this.alphabet, this.edges, this.root, this.words);

  factory _Automaton.fromWords(UnicodeScript script, Iterable<String> words) {
    final unique = <String>{};
    final letters = <int>{};
    for (final word in words) {
      final covered = word.runes.every(
        (rune) =>
            UnicodeProperties.script(rune) == script &&
            UnicodeProperties.lineBreak(rune) == LineBreakClass.complexContext,
      );
      if (word.isEmpty || !covered || !unique.add(word)) continue;
      letters.addAll(word.runes);
    }
    final alphabet = Int32List.fromList(letters.toList()..sort());
    if (alphabet.length > _symbolMask + 1) {
      throw ArgumentError('More than 256 distinct characters');
    }
    final symbolOf = {for (var i = 0; i < alphabet.length; i++) alphabet[i]: i};
    final encoded = [
      for (final word in unique)
        Uint8List.fromList([for (final rune in word.runes) symbolOf[rune]!]),
    ]..sort(_compareSymbols);
    final builder = _AutomatonBuilder();
    var previous = Uint8List(0);
    for (final word in encoded) {
      var shared = 0;
      while (shared < previous.length &&
          shared < word.length &&
          previous[shared] == word[shared]) {
        shared++;
      }
      builder.add(word, word.length, shared);
      previous = word;
    }
    return builder.finish(alphabet, encoded.length);
  }

  // Reads the layout that tool/gen_word_dictionaries.dart writes.
  //
  // The alphabet's size and its code points as deltas, then the word count,
  // all as LEB128 integers. Then one byte per word for the symbols it
  // shares with the word before it, one byte per word for the symbols it
  // adds, and every word's added symbols.
  factory _Automaton.unpack(Uint8List bytes) {
    var at = 0;
    int readInteger() {
      var value = 0, scale = 1;
      while (true) {
        final byte = bytes[at++];
        value += (byte & 0x7f) * scale;
        if (byte < 0x80) return value;
        scale *= 128;
      }
    }

    final alphabet = Int32List(readInteger());
    var codePoint = 0;
    for (var i = 0; i < alphabet.length; i++) {
      codePoint += readInteger();
      alphabet[i] = codePoint;
    }
    final count = readInteger();
    final shared = at, added = at + count;
    at += 2 * count;
    final builder = _AutomatonBuilder();
    final word = Uint8List(256);
    for (var i = 0; i < count; i++) {
      final keep = bytes[shared + i];
      final length = keep + bytes[added + i];
      word.setRange(keep, length, bytes, at);
      at += length - keep;
      builder.add(word, length, keep);
    }
    if (at != bytes.length) throw const FormatException('Word list length');
    return builder.finish(alphabet, count);
  }

  // Sorted code points. A symbol is an index into it.
  final Int32List alphabet;
  final Uint32List edges;

  // The index of the first edge of the start state, or zero with no words.
  final int root;
  final int words;

  // The symbol of [codePoint], or -1 when no word uses it.
  int symbol(int codePoint) {
    var low = 0, high = alphabet.length - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      final value = alphabet[middle];
      if (value == codePoint) return middle;
      if (value < codePoint) {
        low = middle + 1;
      } else {
        high = middle - 1;
      }
    }
    return -1;
  }

  // The edge leaving [state] on [symbol], or -1. A state's edges ascend by
  // symbol.
  int edge(int state, int symbol) {
    if (symbol < 0) return -1;
    for (var at = state; ; at++) {
      final edge = edges[at];
      final found = edge & _symbolMask;
      if (found == symbol) return edge;
      if (found > symbol || edge & _lastBit != 0) return -1;
    }
  }

  static int _compareSymbols(Uint8List a, Uint8List b) {
    final shorter = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < shorter; i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }
}

// Builds an [_Automaton] from words in ascending order, each given with
// how many symbols it shares with the word before it.
//
// Only the states along the last word can still gain edges. Adding a word
// closes the ones below the shared prefix, deepest first, and a closed
// state identical to an earlier one is replaced by it, which is what merges
// shared endings.
final class _AutomatonBuilder {
  // Closed states, with index zero kept for the state with no edges.
  Uint32List _edges = Uint32List(1 << 12);
  int _edgeCount = 1;

  // The edges of the open states, root first, each state's in one stretch.
  // Only the deepest open state gains edges, so the stretches stack.
  Uint32List _open = Uint32List(1 << 10);
  int _openCount = 0;

  // Where each open state's edges start in [_open], by depth.
  final Int32List _starts = Int32List(258);
  int _depth = 0;

  // An open addressing table of closed state indices, zero when free.
  Int32List _table = Int32List(1 << 12);
  int _states = 0;

  /// Adds the first [length] symbols of [word], which shares [shared]
  /// symbols with the word added before it and sorts after it.
  void add(Uint8List word, int length, int shared) {
    final ascends =
        shared < length &&
        (shared == _depth ||
            (shared < _depth &&
                _open[_starts[shared + 1] - 1] & _symbolMask < word[shared]));
    if (length > 255 || !ascends) {
      throw ArgumentError('Words must be distinct, sorted and non-empty');
    }
    while (_depth > shared) {
      _close();
    }
    for (var i = shared; i < length; i++) {
      if (_openCount == _open.length) {
        _open = Uint32List(_open.length * 2)..setRange(0, _openCount, _open);
      }
      _open[_openCount++] = word[i] | (i == length - 1 ? _endBit : 0);
      _starts[++_depth] = _openCount;
    }
  }

  _Automaton finish(Int32List alphabet, int words) {
    while (_depth > 0) {
      _close();
    }
    final root = _intern(0, _openCount);
    return _Automaton(
      alphabet,
      Uint32List.fromList(Uint32List.sublistView(_edges, 0, _edgeCount)),
      root,
      words,
    );
  }

  // Closes the deepest open state and points its parent's last edge at it.
  void _close() {
    final start = _starts[_depth];
    final state = _intern(start, _openCount);
    _openCount = start;
    _depth--;
    _open[start - 1] |= state << _targetShift;
  }

  // The index of a closed state with the open edges [start], [end], adding
  // it when none matches.
  int _intern(int start, int end) {
    if (start == end) return 0;
    _open[end - 1] |= _lastBit;
    final mask = _table.length - 1;
    var slot = _hash(_open, start) & mask;
    for (int state; (state = _table[slot]) != 0; slot = (slot + 1) & mask) {
      var same = true;
      for (var i = start; i < end && same; i++) {
        same = _edges[state + i - start] == _open[i];
      }
      if (same) return state;
    }
    final count = end - start;
    if (_edgeCount + count > _edgeLimit) {
      throw ArgumentError('Too many words for one dictionary');
    }
    if (_edgeCount + count > _edges.length) {
      _edges = Uint32List(_edges.length * 2)..setRange(0, _edgeCount, _edges);
    }
    final state = _edgeCount;
    _edges.setRange(state, state + count, _open, start);
    _edgeCount += count;
    _table[slot] = state;
    if (++_states * 2 > _table.length) _grow();
    return state;
  }

  void _grow() {
    final old = _table;
    _table = Int32List(old.length * 2);
    final mask = _table.length - 1;
    for (final state in old) {
      if (state == 0) continue;
      var slot = _hash(_edges, state) & mask;
      while (_table[slot] != 0) {
        slot = (slot + 1) & mask;
      }
      _table[slot] = state;
    }
  }

  // Hashes the state whose edges start at [at] and end with the last bit.
  // Products stay below 2^53 so the result is the same in JavaScript.
  static int _hash(Uint32List edges, int at) {
    var hash = 0;
    while (true) {
      final edge = edges[at++];
      hash = ((hash ^ (edge & 0x7fff)) * 0x2545f) & 0x3fffffff;
      hash = ((hash ^ (edge >> 15)) * 0x2545f) & 0x3fffffff;
      if (edge & _lastBit != 0) return hash;
    }
  }
}

/// The dictionary of [script] packed in [data] by
/// tool/gen_word_dictionaries.dart, unpacked when its script first appears
/// in text.
///
/// [checksum] is the CRC-32 of the unpacked word list.
WordDictionary unpackWordDictionary(
  UnicodeScript script,
  String data, {
  required int checksum,
}) => WordDictionary._(script, () {
  final bytes = const ZLibDecoder().decodeBytes(base64.decode(data));
  if (getCrc32(bytes) != checksum) {
    throw StateError('The ${script.name} word list is damaged');
  }
  return _Automaton.unpack(bytes);
});
