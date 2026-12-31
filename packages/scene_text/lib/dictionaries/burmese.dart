/// Burmese words for line breaking. They add about 160 KB to an app that
/// uses them and nothing to one that does not.
library;

import '../src/dictionaries/burmese_words.g.dart';
import '../src/unicode/unicode_properties.dart';
import '../src/unicode/word_dictionary.dart';

/// Burmese words, for `TextRunStyle.wordDictionaries`.
///
/// The words are unpacked the first time Burmese text is laid out. They come
/// from the Unicode Consortium's ICU word lists, under the licenses in the
/// package's `THIRD_PARTY_NOTICES.md`.
final WordDictionary burmeseDictionary = unpackWordDictionary(
  UnicodeScript.myanmar,
  burmeseWords,
  checksum: burmeseWordsChecksum,
);
