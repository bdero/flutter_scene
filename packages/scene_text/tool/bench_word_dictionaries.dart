// Times the first use of each bundled word dictionary, which unpacks its
// word list, and reports the memory it then holds and how fast it splits
// its own words joined into one run.
//
// Run with dart run tool/bench_word_dictionaries.dart.
// ignore_for_file: avoid_print

import 'package:scene_text/dictionaries/burmese.dart';
import 'package:scene_text/dictionaries/khmer.dart';
import 'package:scene_text/dictionaries/lao.dart';
import 'package:scene_text/dictionaries/thai.dart';
import 'package:scene_text/src/unicode/word_dictionary.dart';

void main() {
  final dictionaries = {
    'thai': (() => thaiDictionary, 'ภาษาไทยเป็นภาษาราชการของประเทศไทย'),
    'lao': (() => laoDictionary, 'ພາສາລາວເປັນພາສາທາງການຂອງປະເທດລາວ'),
    'khmer': (
      () => khmerDictionary,
      'ភាសាខ្មែរជាភាសាផ្លូវការរបស់ប្រទេសកម្ពុជា',
    ),
    'burmese': (
      () => burmeseDictionary,
      'မြန်မာဘာသာစကားသည်ရုံးသုံးဘာသာစကားဖြစ်သည်',
    ),
  };
  for (final MapEntry(key: name, value: (load, phrase))
      in dictionaries.entries) {
    final watch = Stopwatch()..start();
    final dictionary = load();
    final words = dictionary.length;
    final first = watch.elapsedMicroseconds / 1000;

    final text = phrase * 100;
    const rounds = 50;
    var breaks = 0;
    watch.reset();
    for (var i = 0; i < rounds; i++) {
      breaks = dictionaryBreaks(text, 0, text.length, [dictionary]).length;
    }
    final perCodePoint =
        watch.elapsedMicroseconds * 1000 / (rounds * text.runes.length);
    print(
      '$name $words words, first use ${first.toStringAsFixed(1)} ms, '
      '${unpackedBytes(dictionary)} bytes, '
      '${perCodePoint.toStringAsFixed(0)} ns per code point, '
      '$breaks breaks in ${text.runes.length} code points',
    );
  }
}
