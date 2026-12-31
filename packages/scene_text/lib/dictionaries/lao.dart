/// Lao words for line breaking. They add about 110 KB to an app that
/// uses them and nothing to one that does not.
library;

import '../src/dictionaries/lao_words.g.dart';
import '../src/unicode/unicode_properties.dart';
import '../src/unicode/word_dictionary.dart';

/// Lao words, for `TextRunStyle.wordDictionaries`.
///
/// The words are unpacked the first time Lao text is laid out. They come
/// from the Unicode Consortium's ICU word lists, under the licenses in the
/// package's `THIRD_PARTY_NOTICES.md`.
final WordDictionary laoDictionary = unpackWordDictionary(
  UnicodeScript.lao,
  laoWords,
  checksum: laoWordsChecksum,
);
