library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

import '../tool/paint_trace.dart';
import 'support/color_fixtures.dart';

void main() {
  group('portable reference paint streams', () {
    for (final fixture in colorPaintFixtures) {
      test(fixture.name, () {
        final face = FontFace.parse(fixture.bytes).instance(fixture.variations);
        _expectTrace(
          paintTrace(
            face,
            palette: fixture.palette,
            foreground: fixture.foreground,
            ppem: fixture.ppem,
          ),
          fixture.golden,
        );
      });
    }
  });

  test('CPAL versions retain both palettes as ARGB', () {
    for (final name in ['colrv0', 'colrv1']) {
      final face = _face(name);
      expect(face.colorPalettes, [
        [0xffff2040, 0x8020bfff, 0xbf40ff20],
        [0xbf0040ff, 0xffff8000, 0x80bf20ff],
      ]);
      expect(() => face.colorPalettes.add([]), throwsUnsupportedError);
      expect(() => face.colorPalettes.first[0] = 0, throwsUnsupportedError);
    }
    expect(_face('sbix').colorPalettes, isEmpty);
    expect(_face('cbdt').colorPalettes, isEmpty);
  });

  test('paint metadata retains palette references and unrounded alpha', () {
    final face = _face('colrv1');
    final sink = _RecordingPainter();
    face.paintGlyph(4, sink);
    final normal = sink.colors.single;
    expect(normal.argb, 0x5020bfff);
    expect(normal.paletteIndex, 1);
    expect(normal.foreground, isFalse);
    expect(normal.alpha, 0.625);
    sink.clear();
    face.instance({'wght': 900}).paintGlyph(4, sink, palette: 1);
    final variable = sink.colors.single;
    expect(variable.argb, 0xbfff8000);
    expect(variable.paletteIndex, 1);
    expect(variable.alpha, 0.75);
    sink.clear();
    face.paintGlyph(67, sink, foreground: 0x80123456);
    final foreground = sink.colors.single;
    expect(foreground.argb, 0x30123456);
    expect(foreground.foreground, isTrue);
    expect(foreground.paletteIndex, isNull);
    expect(foreground.alpha, 0.375);
    expect(sink.stack, isEmpty);
  });

  test('gradient stops preserve their stored order and foreground', () {
    final sink = _RecordingPainter();
    _face('colrv1').paintGlyph(5, sink, foreground: 0x80123456);
    final line = sink.lines.single;
    expect(line.extend, ExtendMode.repeat);
    expect(line.stops.map((stop) => stop.offset), [0.75, 0, 0.75, 1]);
    expect(line.stops.map((stop) => stop.color.paletteIndex), [1, 0, null, 2]);
    expect(line.stops[2].color.alpha, 0.625);
    expect(line.stops[2].color.argb, 0x50123456);
    expect(() => line.stops.clear(), throwsUnsupportedError);
    expect(sink.stack, isEmpty);
  });

  test('outline fallback retains the requested foreground', () {
    final face = _face('colrv1');
    expect(face.isColorGlyph(0), isFalse);
    expect(face.isColorGlyph(2), isTrue);
    expect(face.isColorGlyph(-1), isFalse);
    expect(face.isColorGlyph(face.glyphCount), isFalse);
    final sink = _RecordingPainter();
    face.paintGlyph(0, sink, foreground: 0x7f314159);
    expect(sink.clippedGlyphs, [0]);
    expect(sink.colors.single.argb, 0x7f314159);
    expect(sink.colors.single.alpha, 1);
    expect(sink.colors.single.foreground, isTrue);
    expect(sink.stack, isEmpty);
  });

  test('SVG data is ignored by the paint path', () {
    final bytes = base64Decode(colorFontBase64['scene_text_color_colrv1.ttf']!);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < data.getUint16(4); i++) {
      final at = 12 + i * 16;
      if (String.fromCharCodes(bytes.sublist(at, at + 4)) == 'COLR') {
        bytes.setRange(at, at + 4, 'SVG '.codeUnits);
      }
    }
    final face = FontFace.parse(bytes);
    final sink = _RecordingPainter();
    expect(face.hasTable('SVG '), isTrue);
    expect(face.isColorGlyph(2), isFalse);
    face.paintGlyph(2, sink, foreground: 0xff314159);
    expect(sink.clippedGlyphs, [2]);
    expect(sink.colors.single.argb, 0xff314159);
    expect(sink.colors.single.foreground, isTrue);
    expect(sink.stack, isEmpty);
  });

  test('corrupted color tables neither throw nor unbalance the stream', () {
    final random = math.Random(504);
    final seeds = colorFontBase64.values.map(base64Decode).toList();
    final ranges = seeds.map(_colorTables).toList();
    final sink = _RecordingPainter(record: false);
    var painted = 0;
    for (var trial = 0; trial < 2000; trial++) {
      final source = trial % seeds.length;
      final bytes = Uint8List.fromList(seeds[source]);
      final tables = ranges[source];
      for (var edit = 0; edit < 1 + random.nextInt(8); edit++) {
        final table = tables[random.nextInt(tables.length)];
        bytes[table.offset + random.nextInt(table.length)] = random.nextInt(
          256,
        );
      }
      if (trial % 7 == 0) {
        final table = tables[random.nextInt(tables.length)];
        ByteData.sublistView(
          bytes,
        ).setUint32(table.directory + 12, random.nextInt(table.length + 1));
      }
      final face = FontFace.parse(bytes).instance({'wght': 650});
      face.colorPalettes;
      for (var glyph = 0; glyph < face.glyphCount; glyph++) {
        face.isColorGlyph(glyph);
        face.paintGlyph(
          glyph,
          sink,
          palette: trial % 3,
          foreground: 0x80123456,
          ppem: [0, 16, 20, 64, 109, 160][trial % 6],
        );
        if (sink.stack.isNotEmpty) {
          fail('unbalanced stack at trial $trial glyph $glyph');
        }
        painted++;
      }
    }
    expect(painted, 44000);
  });
}

FontFace _face(String kind) => FontFace.parse(
  base64Decode(colorFontBase64['scene_text_color_$kind.ttf']!),
);

void _expectTrace(String actual, String expected) {
  if (actual == expected) return;
  final actualLines = actual.split('\n');
  final expectedLines = expected.split('\n');
  for (var i = 0; i < math.max(actualLines.length, expectedLines.length); i++) {
    final actualLine = i < actualLines.length ? actualLines[i] : '<end>';
    final expectedLine = i < expectedLines.length ? expectedLines[i] : '<end>';
    if (actualLine != expectedLine) {
      fail('line ${i + 1}\nexpected $expectedLine\nactual   $actualLine');
    }
  }
}

List<({int directory, int offset, int length})> _colorTables(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final tables = <({int directory, int offset, int length})>[];
  for (var i = 0; i < data.getUint16(4); i++) {
    final at = 12 + i * 16;
    final tag = String.fromCharCodes(bytes.sublist(at, at + 4));
    if (['CPAL', 'COLR', 'sbix', 'CBLC', 'CBDT'].contains(tag)) {
      tables.add((
        directory: at,
        offset: data.getUint32(at + 8),
        length: data.getUint32(at + 12),
      ));
    }
  }
  return tables;
}

final class _RecordingPainter implements GlyphPainter {
  _RecordingPainter({this.record = true});

  final bool record;
  final stack = <String>[];
  final colors = <PaintColor>[];
  final lines = <ColorLine>[];
  final clippedGlyphs = <int>[];

  void clear() {
    expect(stack, isEmpty);
    colors.clear();
    lines.clear();
    clippedGlyphs.clear();
  }

  void _pop(String type) {
    if (stack.isEmpty || stack.removeLast() != type) {
      fail('unmatched $type');
    }
  }

  @override
  void pushTransform(
    double xx,
    double yx,
    double xy,
    double yy,
    double dx,
    double dy,
  ) {
    stack.add('transform');
  }

  @override
  void popTransform() => _pop('transform');

  @override
  void pushClipGlyph(int glyph) {
    stack.add('clip');
    if (record) clippedGlyphs.add(glyph);
  }

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) {
    stack.add('clip');
  }

  @override
  void popClip() => _pop('clip');

  @override
  void paintColor(PaintColor color) {
    if (record) colors.add(color);
  }

  @override
  void paintImage(GlyphImage image) {}

  @override
  void paintLinearGradient(
    ColorLine line,
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    if (record) lines.add(line);
  }

  @override
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) {
    if (record) lines.add(line);
  }

  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) {
    if (record) lines.add(line);
  }

  @override
  void pushGroup() => stack.add('group');

  @override
  void popGroup(CompositeMode mode) => _pop('group');
}
