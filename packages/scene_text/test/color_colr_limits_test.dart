library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:test/test.dart';

import 'support/color_fixtures.dart';

void main() {
  test('nested color glyphs consume the 64-paint depth budget', () {
    for (final length in [64, 65]) {
      final paints = List<Uint8List>.generate(length, (i) {
        if (i == length - 1) return _solid();
        return _bytes(3, (b) {
          b.setUint8(0, 11);
          b.setUint16(1, i + 2);
        });
      });
      final face = _face(
        _table(paints, List.generate(length, (i) => (i + 1, i))),
      );
      final painter = _Counter();
      face.paintGlyph(1, painter);
      expect(painter.colors, length == 64 ? 1 : 0);
      expect(painter.transforms, length);
      expect(painter.balance, 0);
    }
  });

  test('shared layer graphs stop at the 16384-edge budget', () {
    final paints = [_layers(0), _layers(255), _solid()];
    final face = _face(
      _table(
        paints,
        [(1, 0)],
        layerPaints: [...List.filled(255, 1), ...List.filled(255, 2)],
      ),
    );
    final painter = _Counter();
    face.paintGlyph(1, painter);
    expect(painter.colors, 16319);
    expect(painter.transforms, 1);
    expect(painter.balance, 0);
  });

  test('a null base paint remains a color glyph with an empty stream', () {
    final face = _face(_table([], [(1, null)], clip: false));
    final painter = _Counter();
    expect(face.isColorGlyph(1), isTrue);
    face.paintGlyph(1, painter);
    expect(painter.colors, 0);
    expect(painter.transforms, 1);
    expect(painter.balance, 0);
  });

  test('duplicate base records use the middle binary-search match', () {
    final face = _face(
      _table([_solid(), _solid(alpha: 8192)], [(1, 0), (1, 1)]),
    );
    final painter = _Counter();
    face.paintGlyph(1, painter);
    expect(painter.alpha, 1);
    expect(painter.balance, 0);
  });
}

Uint8List _bytes(int length, void Function(ByteData) fill) {
  final result = Uint8List(length);
  fill(ByteData.sublistView(result));
  return result;
}

Uint8List _solid({int alpha = 16384}) => _bytes(5, (b) {
  b.setUint8(0, 2);
  b.setUint16(1, 0xffff);
  b.setInt16(3, alpha);
});

Uint8List _layers(int first) => _bytes(6, (b) {
  b.setUint8(0, 1);
  b.setUint8(1, 255);
  b.setUint32(2, first);
});

Uint8List _table(
  List<Uint8List> paints,
  List<(int, int?)> records, {
  List<int> layerPaints = const [],
  bool clip = true,
}) {
  const base = 34;
  final layer = base + 4 + records.length * 6;
  var cursor = layer + (layerPaints.isEmpty ? 0 : 4 + layerPaints.length * 4);
  final offsets = <int>[];
  for (final paint in paints) {
    offsets.add(cursor);
    cursor += paint.length;
  }
  final clipList = cursor;
  return _bytes(cursor + (clip ? 21 : 0), (b) {
    b.setUint16(0, 1);
    b.setUint32(14, base);
    b.setUint32(18, layerPaints.isEmpty ? 0 : layer);
    b.setUint32(22, clip ? clipList : 0);
    b.setUint32(base, records.length);
    for (var i = 0; i < records.length; i++) {
      final record = records[i];
      final at = base + 4 + i * 6;
      b.setUint16(at, record.$1);
      b.setUint32(at + 2, record.$2 == null ? 0 : offsets[record.$2!] - base);
    }
    if (layerPaints.isNotEmpty) {
      b.setUint32(layer, layerPaints.length);
      for (var i = 0; i < layerPaints.length; i++) {
        b.setUint32(layer + 4 + i * 4, offsets[layerPaints[i]] - layer);
      }
    }
    for (var i = 0; i < paints.length; i++) {
      b.buffer.asUint8List().setRange(
        offsets[i],
        offsets[i] + paints[i].length,
        paints[i],
      );
    }
    if (clip) {
      b.setUint8(clipList, 1);
      b.setUint32(clipList + 1, 1);
      b.setUint16(clipList + 5, 1);
      b.setUint16(clipList + 7, 1);
      b.setUint8(clipList + 11, 12);
      b.setUint8(clipList + 12, 1);
      b.setInt16(clipList + 17, 1000);
      b.setInt16(clipList + 19, 1000);
    }
  });
}

FontFace _face(Uint8List colorTable) {
  final source = base64Decode(colorFontBase64['scene_text_color_colrv1.ttf']!);
  final bytes = Uint8List(source.length + colorTable.length)
    ..setAll(0, source)
    ..setAll(source.length, colorTable);
  final read = FontBytes(ByteData.sublistView(bytes));
  final write = ByteData.sublistView(bytes);
  final count = read.u16(4);
  for (var i = 0; i < count; i++) {
    final p = 12 + i * 16;
    if (read.u32(p) != tagOf('COLR')) continue;
    write.setUint32(p + 8, source.length);
    write.setUint32(p + 12, colorTable.length);
    return FontFace.parse(bytes);
  }
  throw StateError('fixture has no color table');
}

final class _Counter implements GlyphPainter {
  var colors = 0;
  var transforms = 0;
  var balance = 0;
  var alpha = 0.0;

  @override
  void paintColor(PaintColor color) {
    colors++;
    alpha = color.alpha;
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
    transforms++;
    balance++;
  }

  @override
  void popTransform() {
    balance--;
  }

  @override
  void pushClipGlyph(int glyph) {
    balance++;
  }

  @override
  void pushClipRectangle(double xMin, double yMin, double xMax, double yMax) {
    balance++;
  }

  @override
  void popClip() {
    balance--;
  }

  @override
  void pushGroup() {
    balance++;
  }

  @override
  void popGroup(CompositeMode mode) {
    balance--;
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
  ) {}
  @override
  void paintRadialGradient(
    ColorLine line,
    double x0,
    double y0,
    double r0,
    double x1,
    double y1,
    double r1,
  ) {}
  @override
  void paintSweepGradient(
    ColorLine line,
    double cx,
    double cy,
    double startAngle,
    double endAngle,
  ) {}
}
