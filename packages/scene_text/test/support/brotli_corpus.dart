import 'dart:typed_data';

/// 32 bit xorshift, the same on the VM and the web.
final class CorpusRandom {
  CorpusRandom(int seed) : _state = seed;

  int _state;

  int next() {
    var x = _state;
    x ^= (x << 13) & 0xffffffff;
    x ^= x >>> 17;
    x ^= (x << 5) & 0xffffffff;
    return _state = x;
  }

  int below(int bound) => next() % bound;
}

/// CRC-32 as RFC 7932 Appendix C defines it.
int crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    var c = (crc ^ byte) & 0xff;
    for (var k = 0; k < 8; k++) {
      c = c & 1 != 0 ? (0xedb88320 ^ (c >>> 1)) : c >>> 1;
    }
    crc = (c ^ (crc >>> 8)) & 0xffffffff;
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// One encoder setting a source is compressed with.
typedef BrotliSetting = ({int quality, int window});

/// File name of the fixture for [source] at [setting].
String brotliFixtureName(String source, BrotliSetting setting) =>
    '$source.q${setting.quality}.w${setting.window}.br';

const _qualities = [0, 1, 5, 9, 11];
const _windows = [10, 16, 22, 24];

final List<BrotliSetting> _everySetting = [
  for (final quality in _qualities)
    for (final window in _windows) (quality: quality, window: window),
];

/// The settings each source is committed at under test/brotli. The font
/// source is test/fonts/scene_text_layout.ttf, the rest come from
/// [brotliSource].
final Map<String, List<BrotliSetting>> brotliFixtures = {
  'empty': [(quality: 0, window: 10), (quality: 11, window: 24)],
  'one': [
    (quality: 0, window: 16),
    (quality: 5, window: 10),
    (quality: 11, window: 22),
  ],
  'text': _everySetting,
  'repeat': _everySetting,
  'font': _everySetting,
  'random': [
    (quality: 0, window: 16),
    (quality: 1, window: 22),
    (quality: 5, window: 10),
    (quality: 9, window: 24),
    (quality: 11, window: 16),
  ],
  'mixed': [
    (quality: 0, window: 22),
    (quality: 1, window: 24),
    (quality: 5, window: 16),
    (quality: 9, window: 22),
    (quality: 11, window: 24),
  ],
};

/// The fixtures small enough to embed for the web test.
final Map<String, List<BrotliSetting>> brotliWebFixtures = {
  'empty': brotliFixtures['empty']!,
  'one': brotliFixtures['one']!,
  'text': [
    for (final setting in _everySetting)
      if (setting.window == 10 || setting.window == 22) setting,
  ],
  'repeat': brotliFixtures['random']!,
  'random': [(quality: 1, window: 22), (quality: 11, window: 16)],
  'mixed': [(quality: 5, window: 16), (quality: 11, window: 24)],
};

/// The bytes of a generated source.
Uint8List brotliSource(String name) => switch (name) {
  'empty' => Uint8List(0),
  'one' => Uint8List.fromList([0x41]),
  'text' => Uint8List.fromList(_text.codeUnits),
  'random' => _random(3000, 7),
  'repeat' => _repeat(),
  'mixed' => _mixed(),
  _ => throw ArgumentError.value(name, 'name'),
};

Uint8List _random(int length, int seed) {
  final random = CorpusRandom(seed);
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = random.next() >>> 11 & 0xff;
  }
  return bytes;
}

/// Short periods, long runs and a far repeat, 400,000 bytes.
Uint8List _repeat() {
  final bytes = Uint8List(400000);
  const pattern = 'abcabcabd';
  for (var i = 0; i < 150000; i++) {
    bytes[i] = pattern.codeUnitAt(i % pattern.length);
  }
  for (var i = 200000; i < 300000; i++) {
    bytes[i] = i ~/ 5000;
  }
  bytes.setRange(300000, 400000, bytes, 100000);
  return bytes;
}

const _phrases = [
  'The quick brown fox jumps over the lazy dog. ',
  'Information about the following products is available online. ',
  'Please contact the department for more information. ',
  '<div class="content"><a href="http://www.example.com/">Home</a></div>\n',
  'Copyright and other rights are reserved by their respective owners. ',
  'function update(value) { return value + 1; }\n',
  'In the first quarter the company reported international growth. ',
  'There are several different types of government services. ',
  '{"name": "example", "version": 12, "enabled": true}\n',
  'However, the development of the university was important. ',
  'This page was last modified on Thursday. ',
  'SELECT name, value FROM settings WHERE enabled = 1;\n',
];

/// Pages of text, numbers, binary samples, noise and runs, repeated in a
/// shuffled order so an encoder splits blocks, switches context modes and
/// copies from far back, 700,000 bytes.
Uint8List _mixed() {
  final random = CorpusRandom(99);
  final pages = <Uint8List>[];
  var walk = 0;
  for (var page = 0; page < 15; page++) {
    final out = BytesBuilder(copy: false);
    switch (page % 5) {
      case 0:
        for (var i = 0; i < 40; i++) {
          out.add(_phrases[random.below(_phrases.length)].codeUnits);
        }
      case 1:
        for (var i = 0; i < 200; i++) {
          out.add('${page * 1000 + i},${random.below(1000)};'.codeUnits);
        }
      case 2:
        for (var i = 0; i < 800; i++) {
          walk += random.below(9) - 4;
          out
            ..addByte(walk & 0xff)
            ..addByte(walk >> 8 & 0xff);
        }
      case 3:
        out.add(_random(300, 3 + page));
      default:
        out.add(Uint8List(3000)..fillRange(0, 3000, random.below(256)));
    }
    pages.add(out.takeBytes());
  }
  final bytes = Uint8List(700000);
  var at = 0;
  while (at < bytes.length) {
    final page = pages[random.below(pages.length)];
    final count = page.length < bytes.length - at
        ? page.length
        : bytes.length - at;
    bytes.setRange(at, at + count, page);
    at += count;
  }
  return bytes;
}

const _text = '''
<!DOCTYPE html>
<html lang="en">
<head>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
<title>Notes on a small harbour town</title>
<link rel="stylesheet" type="text/css" href="/styles/main.css" />
<script type="text/javascript" src="/scripts/menu.js"></script>
</head>
<body>
<div class="header"><a href="http://www.example.org/">Home</a> | <a href="/about">About this guide</a></div>
<h1>The harbour in winter</h1>
<p>The town sits at the mouth of a slow river, and for most of the year the
weather decides what people do with their days. In the morning the fishing
boats leave before the light, and by the afternoon the market on the square
is full of people who have known each other since they were children.</p>
<p>Visitors often ask whether there is anything to see outside the summer
months. The answer is that there is a great deal, although very little of it
is advertised. The museum is open from Tuesday to Sunday, the library keeps
a collection of charts and letters from the nineteenth century, and the old
customs house has been turned into a restaurant that serves whatever was
landed that day.</p>
<h2>Getting there</h2>
<p>There are three trains a day from the capital, and the journey takes a
little under four hours. Tickets are cheaper when they are bought in advance.
If you are travelling by car, follow the coast road north and allow more time
than the map suggests, because the last section is narrow and the views are
difficult to ignore.</p>
<ul>
<li>By train, about four hours, with a change at the junction.</li>
<li>By bus, about six hours, but the service does not run on public holidays.</li>
<li>By ferry, twice a week between April and October.</li>
</ul>
<h2>Where to stay</h2>
<p>Accommodation is limited, so it is worth making a reservation. Several
families rent rooms above their shops, and the prices include breakfast.
The hotel near the station is comfortable and has been owned by the same
family for three generations. Please note that most businesses do not accept
credit cards, and that the nearest bank is in the next village.</p>
<table border="0" cellspacing="0" cellpadding="4">
<tr><th>Month</th><th>Average temperature</th><th>Days of rain</th></tr>
<tr><td>January</td><td>3</td><td>17</td></tr>
<tr><td>February</td><td>4</td><td>14</td></tr>
<tr><td>March</td><td>7</td><td>15</td></tr>
</table>
<p>For further information, including opening hours and a list of events,
write to the tourist office or telephone during working hours. We would like
to thank everyone who contributed photographs and corrections to this page.</p>
<div class="footer">Copyright 2016. All rights reserved. This document was
last updated on the first of December.</div>
</body>
</html>
''';
