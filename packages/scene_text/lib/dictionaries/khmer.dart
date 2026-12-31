/// Khmer words for line breaking. They add about 310 KB to an app that
/// uses them and nothing to one that does not.
library;

import '../src/dictionaries/khmer_words.g.dart';
import '../src/unicode/unicode_properties.dart';
import '../src/unicode/word_dictionary.dart';

/// Khmer words, for `TextRunStyle.wordDictionaries`.
///
/// The words are unpacked the first time Khmer text is laid out. They come
/// from the Unicode Consortium's ICU word lists, under the licenses in the
/// package's `THIRD_PARTY_NOTICES.md`.
final WordDictionary khmerDictionary = unpackWordDictionary(
  UnicodeScript.khmer,
  khmerWords,
  checksum: khmerWordsChecksum,
);
