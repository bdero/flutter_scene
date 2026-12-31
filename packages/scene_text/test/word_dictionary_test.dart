import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:scene_text/dictionaries/burmese.dart';
import 'package:scene_text/dictionaries/khmer.dart';
import 'package:scene_text/dictionaries/lao.dart';
import 'package:scene_text/dictionaries/thai.dart';
import 'package:scene_text/src/dictionaries/burmese_words.g.dart';
import 'package:scene_text/src/dictionaries/khmer_words.g.dart';
import 'package:scene_text/src/dictionaries/lao_words.g.dart';
import 'package:scene_text/src/dictionaries/thai_words.g.dart';
import 'package:scene_text/src/unicode/line_break.dart';
import 'package:scene_text/src/unicode/unicode_properties.dart';
import 'package:scene_text/src/unicode/word_dictionary.dart';
import 'package:test/test.dart';

// The pieces [dictionaries] cut [text] into.
List<String> _pieces(String text, List<WordDictionary> dictionaries) {
  final pieces = <String>[];
  var from = 0;
  for (final at in [
    ...dictionaryBreaks(text, 0, text.length, dictionaries),
    text.length,
  ]) {
    pieces.add(text.substring(from, at));
    from = at;
  }
  return pieces;
}

List<int> _indices(
  String text, [
  List<WordDictionary> dictionaries = const [],
]) => [for (final o in lineBreaks(text, 0, null, dictionaries)) o.index];

Set<int> _set(List<(int, int)> ranges) => {
  for (final (first, last) in ranges)
    for (var cp = first; cp <= last; cp++) cp,
};

// Per script, the characters a word may not start with, the ones it may
// not start after, and the killers, listed from the code charts rather
// than from the properties the implementation reads.
final _scripts = [
  (
    name: 'Thai',
    dictionary: thaiDictionary,
    letters: [(0xe01, 0xe3a), (0xe40, 0xe4e)],
    // Marks, the vowels SARA A, AA, AM and LAKKHANGYAO, PAIYANNOI and
    // MAI YAMOK.
    noStart: _set([(0xe2f, 0xe3a), (0xe45, 0xe4e)]),
    // The vowels written ahead of their consonant.
    noEnd: _set([(0xe40, 0xe44)]),
    killers: {0xe3a, 0xe4c, 0xe4e},
  ),
  (
    name: 'Lao',
    dictionary: laoDictionary,
    letters:
        [(0xe81, 0xe82), (0xe84, 0xe84), (0xe86, 0xe8a), (0xe8c, 0xea3)] +
        [(0xea5, 0xea5), (0xea7, 0xebd), (0xec0, 0xec4), (0xec6, 0xec6)] +
        [(0xec8, 0xece), (0xedc, 0xedf)],
    noStart: _set([(0xeaf, 0xebd), (0xec6, 0xece)]),
    noEnd: _set([(0xec0, 0xec4)]),
    killers: {0xeba, 0xecc},
  ),
  (
    name: 'Khmer',
    dictionary: khmerDictionary,
    letters: [(0x1780, 0x17d3), (0x17d7, 0x17d7), (0x17dc, 0x17dd)],
    // Vowel signs and marks, COENG, LEK TOO and ATTHACAN.
    noStart: _set([(0x17b4, 0x17d3), (0x17d7, 0x17d7), (0x17dd, 0x17dd)]),
    // COENG.
    noEnd: {0x17d2},
    killers: {0x17cd, 0x17d1},
  ),
  (
    name: 'Burmese',
    dictionary: burmeseDictionary,
    letters: [(0x1000, 0x103f), (0x1050, 0x108f), (0x109a, 0x109f)],
    noStart: _set([(0x102b, 0x103e), (0x1056, 0x1059), (0x105e, 0x1060)])
        .union(_set([(0x1062, 0x1064), (0x1067, 0x106d), (0x1071, 0x1074)]))
        .union(_set([(0x1082, 0x108d), (0x108f, 0x108f), (0x109a, 0x109d)])),
    // VIRAMA.
    noEnd: {0x1039},
    killers: {0x103a},
  ),
];

void main() {
  group('bundled dictionaries', () {
    // Every piece is checked against the word list, so an expectation
    // cannot drift from what the list holds.
    final phrases = <WordDictionary, List<List<String>>>{
      thaiDictionary: [
        ['ภาษา', 'ไทย', 'เป็น', 'ภาษา', 'ราชการ', 'ของ', 'ประเทศไทย'],
        ['ฉัน', 'กิน', 'ข้าว', 'ที่', 'บ้าน', 'ทุก', 'วัน'],
        ['การ์ตูน', 'ญี่ปุ่น', 'สนุก', 'มาก'],
        ['กรุงเทพฯ', 'เป็น', 'เมือง', 'หลวง'],
        ['สวัสดี', 'ครับ', 'ผม', 'ชื่อ', 'สมชาย'],
      ],
      laoDictionary: [
        ['ພາສາ', 'ລາວ', 'ເປັນ', 'ພາສາ', 'ທາງການ', 'ຂອງ', 'ປະເທດ', 'ລາວ'],
        ['ຂ້ອຍ', 'ຮັກ', 'ເຈົ້າ'],
        ['ສະບາຍດີ', 'ຕອນເຊົ້າ'],
      ],
      khmerDictionary: [
        ['ភាសាខ្មែរ', 'ជា', 'ភាសាផ្លូវការ', 'របស់', 'ប្រទេស', 'កម្ពុជា'],
        ['ខ្ញុំ', 'ស្រឡាញ់', 'អ្នក'],
        ['សួស្តី', 'ពិភពលោក'],
      ],
      burmeseDictionary: [
        ['မြန်မာဘာသာ', 'စကား', 'သည်', 'ရုံးသုံးဘာသာ', 'စကား', 'ဖြစ်သည်'],
        ['ကျွန်တော်', 'ကျောင်း', 'သွား', 'သည်'],
        ['မင်္ဂလာ', 'ပါ'],
      ],
    };
    for (final script in _scripts) {
      final dictionary = script.dictionary;
      test('${script.name} phrases split into their words', () {
        for (final words in phrases[dictionary]!) {
          for (final word in words) {
            expect(dictionary.contains(word), isTrue, reason: word);
          }
          expect(_pieces(words.join(), [dictionary]), words);
        }
      });

      test('${script.name} words are all found and fully covered', () {
        var count = 0;
        String? previous;
        for (final word in dictionaryWords(dictionary)) {
          count++;
          if (previous != null) {
            expect(_compare(previous, word), lessThan(0), reason: word);
          }
          previous = word;
          if (!dictionary.contains(word) ||
              segmentRun(dictionary, word, 0, word.length, []) != 0) {
            fail('$word is not covered');
          }
        }
        expect(count, dictionary.length);
        expect(dictionary.contains(''), isFalse);
      });

      test('${script.name} never splits a syllable of arbitrary text', () {
        final letters = _set(script.letters).toList();
        final random = math.Random(14);
        var boundaries = 0;
        for (var round = 0; round < 3000; round++) {
          final codePoints = [
            for (var i = random.nextInt(30) + 1; i > 0; i--)
              letters[random.nextInt(letters.length)],
          ];
          final text = String.fromCharCodes(codePoints);
          for (final at in dictionaryBreaks(text, 0, text.length, [
            dictionary,
          ])) {
            boundaries++;
            final reason = '${_hex(codePoints)} at $at';
            expect(
              script.noStart,
              isNot(contains(codePoints[at])),
              reason: reason,
            );
            expect(
              script.noEnd,
              isNot(contains(codePoints[at - 1])),
              reason: reason,
            );
            if (at + 1 == codePoints.length) continue;
            expect(
              script.killers,
              isNot(contains(codePoints[at + 1])),
              reason: reason,
            );
          }
        }
        expect(boundaries, greaterThan(1000));
      });
    }

    test('packed word lists match their checksums', () {
      for (final (data, checksum) in [
        (thaiWords, thaiWordsChecksum),
        (laoWords, laoWordsChecksum),
        (khmerWords, khmerWordsChecksum),
        (burmeseWords, burmeseWordsChecksum),
      ]) {
        final bytes = const ZLibDecoder().decodeBytes(base64.decode(data));
        expect(getCrc32(bytes), checksum);
      }
    });

    test('a damaged word list is refused when first used', () {
      final damaged = unpackWordDictionary(
        UnicodeScript.thai,
        thaiWords,
        checksum: thaiWordsChecksum ^ 1,
      );
      expect(() => damaged.contains('ไทย'), throwsStateError);
      expect(_indices('abc def', [damaged]), [4, 7]);
      expect(() => _indices('ไทย', [damaged]), throwsStateError);
    });

    test('the scripts of the four lists do not overlap', () {
      final all = [for (final script in _scripts) script.dictionary];
      const text = 'ภาษาไทยພາສາລາວភាសាខ្មែរမြန်မာဘာသာ';
      expect(_pieces(text, all), [
        'ภาษา',
        'ไทย',
        'ພາສາ',
        'ລາວ',
        'ភាសាខ្មែរ',
        'မြန်မာဘာသာ',
      ]);
      expect(_pieces(text, all.reversed.toList()), _pieces(text, all));
      // Nothing is known about where Thai meets a script with no dictionary.
      expect(_pieces(text, [thaiDictionary, khmerDictionary]), [
        'ภาษา',
        'ไทยພາສາລາວភាសាខ្មែរမြန်မာဘာသာ',
      ]);
      // A mark of another script does not start a word.
      expect(_pieces('ไทย\u0eb1ລາວ', all), ['ไทย\u0eb1', 'ລາວ']);
    });
  });

  group('line breaks', () {
    test('mixed text only gains breaks inside the Thai run', () {
      const thai = 'ฉันกินข้าวที่บ้าน';
      const text = 'Order 66 at $thai.42 now, ok\u0e51\u0e52 $thai';
      final plain = _indices(text);
      final withWords = _indices(text, [thaiDictionary]);
      expect(_indices(text, const []), plain);
      expect(withWords.toSet().containsAll(plain), isTrue);
      final first = text.indexOf(thai), second = text.lastIndexOf(thai);
      // After ฉัน, กิน, ข้าว and ที่ in each copy.
      expect(withWords.toSet().difference(plain.toSet()), {
        for (final run in [first, second])
          for (final offset in [3, 6, 10, 13]) run + offset,
      });
      for (final o in lineBreaks(text, 0, null, [thaiDictionary])) {
        expect(o.mandatory, o.index == text.length);
      }
    });

    test('a dictionary of another script changes nothing', () {
      const text = 'ฉันกินข้าว abc ພາສາລາວ';
      expect(_indices(text, [khmerDictionary]), _indices(text));
      expect(_indices(text, [laoDictionary]), [
        ..._indices(text)..insert(2, 19),
      ]);
    });

    test('a range is split on its own', () {
      const text = 'ฉันกินข้าว';
      expect(_indices(text, [thaiDictionary]), [3, 6, 10]);
      expect(
        [
          for (final o in lineBreaks(text, 3, 10, [thaiDictionary])) o.index,
        ],
        [6, 10],
      );
      // กิ of the cut กิน is no word.
      expect(
        [
          for (final o in lineBreaks(text, 0, 5, [thaiDictionary])) o.index,
        ],
        [3, 5],
      );
    });

    test('no character below the Thai block needs a dictionary', () {
      for (var codePoint = 0; codePoint < 0xe01; codePoint++) {
        expect(
          UnicodeProperties.lineBreak(codePoint),
          isNot(LineBreakClass.complexContext),
        );
      }
      expect(UnicodeProperties.lineBreak(0xe01), LineBreakClass.complexContext);
    });

    test('joiners and spaces end a run', () {
      for (final separator in ['\u200d', '\u200c', '\u2060', '-']) {
        final text = ['ฉันกิน', 'ข้าวที่'].join(separator);
        final breaks = dictionaryBreaks(text, 0, text.length, [thaiDictionary]);
        expect(breaks, [3, 6 + separator.length + 4], reason: separator);
      }
    });
  });

  group('custom dictionaries', () {
    test('holds exactly the words of its script', () {
      final dictionary = WordDictionary(UnicodeScript.thai, [
        'นก',
        'กา',
        'กาน',
        'นกกา',
        'กา',
        '',
        'abc',
        'กา1',
        'ພາສາ',
      ]);
      expect(dictionary.length, 4);
      expect(dictionaryWords(dictionary), ['กา', 'กาน', 'นก', 'นกกา']);
      for (final absent in ['ก', 'กาก', 'นกก', 'abc', 'ພາສາ', 'กานก']) {
        expect(dictionary.contains(absent), isFalse, reason: absent);
      }
    });

    test('words that end alike share their states', () {
      const consonants = 'กขคงจฉชซญดตถทธนบปผฝพฟภมยรลวศษสหฬอฮ';
      String number(int i) => [
        for (var digit = 0; digit < 3; digit++, i ~/= consonants.length)
          consonants[i % consonants.length],
      ].join();
      final words = [for (var i = 0; i < 20000; i++) '${number(i)}การ'];
      final dictionary = WordDictionary(UnicodeScript.thai, words);
      expect(dictionary.length, 20000);
      expect(dictionary.contains(words[12345]), isTrue);
      // A trie would need over 20000 edges of four bytes each.
      expect(unpackedBytes(dictionary), lessThan(2000));
    });

    test('an empty dictionary finds nothing', () {
      final dictionary = WordDictionary(UnicodeScript.thai, const []);
      expect(dictionary.length, 0);
      expect(dictionary.contains('กา'), isFalse);
      expect(_pieces('กาดี', [dictionary]), ['กาดี']);
    });

    test('fewest uncovered characters, then fewest pieces', () {
      final dictionary = WordDictionary(UnicodeScript.thai, [
        'กข',
        'กขค',
        'คง',
        'จฉ',
      ]);
      // กขค would strand ง.
      expect(_pieces('กขคง', [dictionary]), ['กข', 'คง']);
      expect(_pieces('กขคจฉ', [dictionary]), ['กขค', 'จฉ']);
      // An uncovered stretch stays one piece between the words around it.
      expect(_pieces('กขชซฌจฉ', [dictionary]), ['กข', 'ชซฌ', 'จฉ']);
      expect(_pieces('ชซฌ', [dictionary]), ['ชซฌ']);
      expect(segmentRun(dictionary, 'กขชซฌจฉ', 0, 7, []), 3);
    });

    test('Thai and Lao guards', () {
      final thai = [
        WordDictionary(UnicodeScript.thai, ['กา', 'ดี', 'นก']),
      ];
      expect(_pieces('กาดีนก', thai), ['กา', 'ดี', 'นก']);
      // A tone mark after the word belongs to it, so the word is not there.
      expect(_pieces('กา\u0e48ดี', thai), ['กา\u0e48', 'ดี']);
      // SARA E stays with the consonant after it.
      expect(_pieces('กาเดี', thai), ['กา', 'เดี']);
      // SARA A stays with the consonant before it.
      expect(_pieces('นกะดี', thai), ['นกะ', 'ดี']);
      // MAI YAMOK and PAIYANNOI ride with the word before them.
      expect(_pieces('กาๆดี', thai), ['กาๆ', 'ดี']);
      expect(_pieces('กาฯดี', thai), ['กาฯ', 'ดี']);
      expect(segmentRun(thai.single, 'กาๆดี', 0, 5, []), 0);
      // RO RUA under THANTHAKHAT closes the syllable before it.
      expect(_pieces('นกร์ดี', thai), ['นกร์', 'ดี']);
      expect(_pieces('นกริ์ดี', thai), ['นกริ์', 'ดี']);

      final lao = [
        WordDictionary(UnicodeScript.lao, ['ກາ', 'ດີ']),
      ];
      expect(_pieces('ກາດີ', lao), ['ກາ', 'ດີ']);
      expect(_pieces('ກາເດີ', lao), ['ກາ', 'ເດີ']);
      expect(_pieces('ກາໆດີ', lao), ['ກາໆ', 'ດີ']);
      expect(_pieces('ກາຯດີ', lao), ['ກາຯ', 'ດີ']);
      expect(_pieces('ກາະດີ', lao), ['ກາະ', 'ດີ']);
      // CANCELLATION MARK.
      expect(_pieces('ກາດ\u0eccດີ', lao), ['ກາດ\u0ecc', 'ດີ']);
    });

    test('Khmer and Burmese guards', () {
      final khmer = [
        WordDictionary(UnicodeScript.khmer, ['ក', 'ខ']),
      ];
      expect(_pieces('កខក', khmer), ['ក', 'ខ', 'ក']);
      // COENG stacks the consonant after it.
      expect(_pieces('ក\u17d2ខក', khmer), ['ក\u17d2ខ', 'ក']);
      expect(_pieces('ក\u17d2ខ\u17d2ក', khmer), ['ក\u17d2ខ\u17d2ក']);
      // LEK TOO repeats the word before it.
      expect(_pieces('កខ\u17d7ក', khmer), ['ក', 'ខ\u17d7', 'ក']);
      // TOANDAKHIAT silences its consonant, stacked or not.
      expect(_pieces('កខ\u17cdក', khmer), ['កខ\u17cd', 'ក']);
      expect(_pieces('កខ\u17d2ក\u17cdក', khmer), ['កខ\u17d2ក\u17cd', 'ក']);

      final burmese = [
        WordDictionary(UnicodeScript.myanmar, ['က', 'မ']),
      ];
      expect(_pieces('ကမက', burmese), ['က', 'မ', 'က']);
      // VIRAMA stacks the consonant after it.
      expect(_pieces('က\u1039မက', burmese), ['က\u1039မ', 'က']);
      // ASAT makes its consonant the end of the syllable before, with or
      // without a dot below first.
      expect(_pieces('ကမ\u103aက', burmese), ['ကမ\u103a', 'က']);
      expect(_pieces('ကမ\u1037\u103aက', burmese), ['ကမ\u1037\u103a', 'က']);
      // After a vowel sign it spells the vowel, and the syllable is open.
      expect(_pieces('ကမ\u1031\u102c\u103aက', burmese), [
        'က',
        'မ\u1031\u102c\u103a',
        'က',
      ]);
      // A kinzi, NGA ASAT VIRAMA, ties both neighbors together.
      expect(_pieces('ကမ\u103a\u1039ကမ', burmese), ['ကမ\u103a\u1039က', 'မ']);
    });

    test('code points beyond the basic plane keep their offsets', () {
      // Ahom letters, U+11700 and up.
      final dictionary = WordDictionary(UnicodeScript.ahom, [
        '\u{11700}\u{11701}',
        '\u{11702}',
      ]);
      const text = 'a\u{11700}\u{11701}\u{11702}\u{11700}\u{11701}';
      expect(dictionaryBreaks(text, 0, text.length, [dictionary]), [5, 7]);
    });
  });
}

int _compare(String a, String b) {
  final x = a.runes.toList(), y = b.runes.toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    if (x[i] != y[i]) return x[i] - y[i];
  }
  return x.length - y.length;
}

String _hex(List<int> codePoints) =>
    [for (final cp in codePoints) cp.toRadixString(16)].join(' ');
