@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/font/cff.dart';
import 'package:scene_text/src/font/font_data.dart' show FontBytes;
import 'package:test/test.dart';

import 'support/text_sink.dart';

const _fixtures = [
  'scene_text_cff',
  'scene_text_cff2',
  'scene_text_cid0',
  'scene_text_cid3',
  'scene_text_cff2_fd0',
  'scene_text_cff2_fd3',
  'scene_text_cff2_fd4',
  'scene_text_cff2_blend',
];

const _systemFonts = [
  ('/System/Library/Fonts/Supplemental/STIXGeneral.otf', 0),
  ('/System/Library/Fonts/Supplemental/STIXGeneralBol.otf', 0),
  ('/System/Library/Fonts/Supplemental/STIXTwoMath.otf', 0),
  ('/System/Library/Fonts/Supplemental/NotoSansJavanese-Regular.otf', 0),
  ('/System/Library/Fonts/LastResort.otf', 0),
  ('/System/Library/Fonts/Kohinoor.ttc', 0),
  ('/System/Library/Fonts/Kohinoor.ttc', 1),
  ('/System/Library/Fonts/Hiragino Sans GB.ttc', 0),
  ('/System/Library/Fonts/Hiragino Sans GB.ttc', 2),
  ('/System/Library/Fonts/AppleSDGothicNeo.ttc', 0),
  ('/System/Library/Fonts/ZitherIndia.otf', 0),
  ('/System/Library/Fonts/ZitherIndiaNarrow.otf', 0),
];

void main() {
  for (final stem in _fixtures) {
    test('$stem outlines and advances match the reference', () {
      final face = FontFace.parse(
        File('test/fonts/$stem.otf').readAsBytesSync(),
      );
      final golden = File('test/fonts/${stem}_outlines.txt').readAsLinesSync();
      final metrics =
          jsonDecode(File('test/fonts/${stem}_metrics.json').readAsStringSync())
              as Map<String, dynamic>;
      final advances = metrics['advances'] as List<dynamic>;
      expect(face.hasOutlines, isTrue);
      expect(face.glyphCount, golden.length);
      expect(advances.length, face.glyphCount);
      for (var glyph = 0; glyph < face.glyphCount; glyph++) {
        final outline = face.outline(glyph);
        expect('$glyph ${outlineText(outline)}'.trimRight(), golden[glyph]);
        expect(face.advanceOf(glyph), advances[glyph]);
        expect(identical(face.outline(glyph), outline), isTrue);
      }
      expect(face.outline(-1).isEmpty, isTrue);
      expect(face.outline(face.glyphCount).isEmpty, isTrue);
    });
  }

  test('arithmetic, logic, storage and stack operators preserve operands', () {
    final cases = <(List<Object>, double)>[
      ([7, 3, 'add'], 10),
      ([7, 3, 'sub'], 4),
      ([7, 3, 'mul'], 21),
      ([7, 2, 'div'], 3.5),
      ([-7, 'abs'], 7),
      ([7, 'neg'], -7),
      ([9, 'sqrt'], 3),
      ([7, 'dup', 'add'], 14),
      ([7, 3, 'exch', 'sub'], -4),
      ([7, 3, 'drop'], 7),
      ([1, 0, 'and'], 0),
      ([1, 0, 'or'], 1),
      ([0, 'not'], 1),
      ([7, 7, 'eq'], 1),
      ([7, 3, 'eq'], 0),
      ([20, 40, 1, 2, 'ifelse'], 20),
      ([20, 40, 3, 2, 'ifelse'], 40),
      ([7, 31, 'put', 31, 'get'], 7),
      ([7, 3, 1, 'index', 'add', 'add'], 17),
      ([1, 2, 3, 3, 1, 'roll', 'sub', 'sub'], 4),
      ([1, 2, 3, 3, -1, 'roll', 'sub', 'sub'], 0),
    ];
    for (final (expression, expected) in cases) {
      final outline = _draw([
        ...expression,
        0,
        'rmoveto',
        10,
        20,
        'rlineto',
        'endchar',
      ]);
      expect(outline.points, [
        expected,
        0,
        expected + 10,
        20,
      ], reason: '$expression');
    }
  });

  test('random is deterministic and within the Type 2 range', () {
    final program = <Object>['random', 0, 'rmoveto', 'endchar'];
    final first = _draw(program);
    expect(first.points.first, greaterThan(0));
    expect(first.points.first, lessThanOrEqualTo(1));
    expect(_draw(program).points, first.points);
  });

  test('malformed charstrings throw FontFormatException', () {
    final programs = <List<Object>>[
      ['hmoveto', 'endchar'],
      ['vmoveto', 'endchar'],
      [1, 'add', 'endchar'],
      [1, 0, 'div', 'endchar'],
      [-1, 'sqrt', 'endchar'],
      [1, 32, 'put', 'endchar'],
      [-1, 'get', 'endchar'],
      [1, 2, 3, 4, 0, 'roll', 'endchar'],
      [0, 'callsubr', 'endchar'],
      [0, 'callgsubr', 'endchar'],
      [0, 10, 'hintmask'],
      [0, 0, 'rmoveto', 1, 'rlineto', 'endchar'],
      [0, 0, 'rmoveto', 1, 2, 3, 'rrcurveto', 'endchar'],
      [for (var i = 0; i < 49; i++) 0, 'endchar'],
    ];
    for (final program in programs) {
      expect(
        () => _draw(program),
        throwsA(isA<FontFormatException>()),
        reason: '$program',
      );
    }
    expect(
      () => _draw([for (var i = 0; i < 514; i++) 0], cff2: true),
      throwsA(isA<FontFormatException>()),
    );
  });

  test('accepts the full 48 and 513 operand stack limits', () {
    final cff = _draw([
      0,
      0,
      'rmoveto',
      for (var i = 0; i < 48; i++) 0,
      'rlineto',
      'endchar',
    ]);
    expect(cff.verbs.length, 26);
    final cff2 = _draw([
      0,
      0,
      'rmoveto',
      for (var i = 0; i < 513; i++) 0,
      'drop',
      'rlineto',
    ], cff2: true);
    expect(cff2.verbs.length, 258);
  });

  test('local and global biases change at both subroutine thresholds', () {
    for (final (count, bias) in [
      (1239, 107),
      (1240, 1131),
      (33899, 1131),
      (33900, 32768),
    ]) {
      final subrs = List<List<Object>>.filled(count, ['return']);
      subrs[count - 1] = [0, 0, 'rmoveto', 10, 20, 'rlineto', 'return'];
      for (final local in [true, false]) {
        final outline = _draw(
          [count - 1 - bias, local ? 'callsubr' : 'callgsubr', 'endchar'],
          subrs: local ? subrs : [],
          globals: local ? [] : subrs,
        );
        expect(outlineText(outline), 'M 0 0 L 10 20 Z');
      }
    }
  });

  test('subroutine nesting is bounded at ten calls', () {
    final subrs = <List<Object>>[
      for (var i = 0; i < 11; i++) [i - 106, 'callsubr', 'return'],
      ['return'],
    ];
    expect(
      () => _draw([-107, 'callsubr', 'endchar'], subrs: subrs),
      throwsA(isA<FontFormatException>()),
    );
    final allowed = <List<Object>>[
      for (var i = 0; i < 9; i++) [i - 106, 'callsubr', 'return'],
      [0, 0, 'rmoveto', 10, 20, 'rlineto', 'return'],
    ];
    expect(
      outlineText(_draw([-107, 'callsubr', 'endchar'], subrs: allowed)),
      'M 0 0 L 10 20 Z',
    );
  });

  test('INDEX counts and offsets are bounded by their table', () {
    final valid = _table(_encode(['endchar']));
    for (final offset in [4, 5, 6, 7, 8, 9, 10]) {
      final bytes = Uint8List.fromList(valid)..[offset] = 255;
      expect(
        () => CffTable(
          FontBytes(ByteData.sublistView(bytes)),
          cff2: false,
          numGlyphs: 1,
        ),
        throwsA(isA<FontFormatException>()),
        reason: 'offset $offset',
      );
    }
  });

  test('throws only FontFormatException on 2000 corrupted CFF fonts', () {
    final source = File('test/fonts/scene_text_cff.otf').readAsBytesSync();
    final random = math.Random(31337);
    var parsed = 0;
    for (var trial = 0; trial < 2000; trial++) {
      final bytes = Uint8List.fromList(source);
      final edits = 1 + random.nextInt(8);
      for (var k = 0; k < edits; k++) {
        bytes[random.nextInt(bytes.length)] = random.nextInt(256);
      }
      final cut = random.nextInt(10) == 0
          ? Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length))
          : bytes;
      try {
        final face = FontFace.parse(cut);
        for (var glyph = 0; glyph < face.glyphCount; glyph++) {
          face.outline(glyph);
          face.advanceOf(glyph);
        }
        parsed++;
      } on FontFormatException {
        // Corrupt fonts may fail parsing or outline decoding.
      }
    }
    expect(parsed, greaterThan(0));
  });

  for (final (path, index) in _systemFonts) {
    test('decodes every glyph in $path face $index', () {
      final face = FontFace.parse(File(path).readAsBytesSync(), index: index);
      expect(face.hasOutlines, isTrue);
      var cubicGlyphs = 0;
      for (var glyph = 0; glyph < face.glyphCount; glyph++) {
        final outline = face.outline(glyph);
        if (outline.hasCubics) cubicGlyphs++;
        if (outline.isEmpty) continue;
        expect(outline.verbs.first, OutlineVerb.move.index);
        expect(outline.verbs.last, OutlineVerb.close.index);
        expect(outline.points.every((value) => value.isFinite), isTrue);
      }
      expect(cubicGlyphs, greaterThan(0));
    }, skip: File(path).existsSync() ? false : 'System font is absent');
  }
}

GlyphOutline _draw(
  List<Object> program, {
  bool cff2 = false,
  List<List<Object>> subrs = const [],
  List<List<Object>> globals = const [],
}) {
  final bytes = _table(
    _encode(program),
    cff2: cff2,
    subrs: [for (final subr in subrs) _encode(subr)],
    globals: [for (final subr in globals) _encode(subr)],
  );
  return CffTable(
    FontBytes(ByteData.sublistView(bytes)),
    cff2: cff2,
    numGlyphs: 1,
  ).outline(0);
}

const _operators = <String, List<int>>{
  'rmoveto': [21],
  'hmoveto': [22],
  'vmoveto': [4],
  'rlineto': [5],
  'rrcurveto': [8],
  'hintmask': [19],
  'endchar': [14],
  'return': [11],
  'callsubr': [10],
  'callgsubr': [29],
  'and': [12, 3],
  'or': [12, 4],
  'not': [12, 5],
  'abs': [12, 9],
  'add': [12, 10],
  'sub': [12, 11],
  'div': [12, 12],
  'neg': [12, 14],
  'eq': [12, 15],
  'drop': [12, 18],
  'put': [12, 20],
  'get': [12, 21],
  'ifelse': [12, 22],
  'random': [12, 23],
  'mul': [12, 24],
  'sqrt': [12, 26],
  'dup': [12, 27],
  'exch': [12, 28],
  'index': [12, 29],
  'roll': [12, 30],
};

List<int> _encode(List<Object> program) => [
  for (final value in program)
    if (value is int && value >= -107 && value <= 107)
      value + 139
    else if (value is int) ...[
      28,
      (value >> 8) & 255,
      value & 255,
    ] else
      ..._operators[value]!,
];

List<int> _integer(int value) => [
  29,
  (value >> 24) & 255,
  (value >> 16) & 255,
  (value >> 8) & 255,
  value & 255,
];

List<int> _index(List<List<int>> entries, bool cff2) {
  final count = entries.length;
  final countBytes = [
    if (cff2) ...[0, 0],
    count >> 8,
    count & 255,
  ];
  if (entries.isEmpty) return countBytes;
  var offset = 1;
  final offsets = <int>[0, 1];
  for (final entry in entries) {
    offset += entry.length;
    offsets.addAll([offset >> 8, offset & 255]);
  }
  return [...countBytes, 2, ...offsets, for (final entry in entries) ...entry];
}

Uint8List _table(
  List<int> program, {
  bool cff2 = false,
  List<List<int>> subrs = const [],
  List<List<int>> globals = const [],
}) {
  final names = _index([
    [65],
  ], false);
  final strings = _index([], false);
  final global = _index(globals, cff2);
  final chars = _index([program], cff2);
  final private = [141, 19];
  final local = _index(subrs, cff2);
  List<int> top(int charOffset, int extraOffset) => [
    ..._integer(charOffset),
    17,
    if (cff2) ...[
      ..._integer(extraOffset),
      12,
      36,
    ] else if (subrs.isNotEmpty) ...[
      ..._integer(private.length),
      ..._integer(extraOffset),
      18,
    ],
  ];
  final topPlaceholder = top(0, 0);
  final charOffset = cff2
      ? 5 + topPlaceholder.length + global.length
      : 4 +
            names.length +
            _index([topPlaceholder], false).length +
            strings.length +
            global.length;
  final extraOffset = charOffset + chars.length;
  final topDict = top(charOffset, extraOffset);
  if (!cff2) {
    return Uint8List.fromList([
      1,
      0,
      4,
      4,
      ...names,
      ..._index([topDict], false),
      ...strings,
      ...global,
      ...chars,
      if (subrs.isNotEmpty) ...[...private, ...local],
    ]);
  }
  return Uint8List.fromList([
    2,
    0,
    5,
    0,
    topDict.length,
    ...topDict,
    ...global,
    ...chars,
    ..._index([[]], true),
  ]);
}
