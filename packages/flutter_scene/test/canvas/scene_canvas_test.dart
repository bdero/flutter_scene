import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_scene_3d/src/canvas/scene_canvas.dart';
import 'package:flutter_test/flutter_test.dart';

const int _size = 96;

// One random frame of canvas calls, replayable onto any canvas.
typedef _Script = void Function(ui.Canvas canvas);

_Script _randomScript(int seed) {
  final random = math.Random(seed);
  final ops = <void Function(ui.Canvas)>[];
  var depth = 0;
  double coord() => random.nextDouble() * _size;
  ui.Color color() => ui.Color.fromARGB(
    128 + random.nextInt(128),
    random.nextInt(256),
    random.nextInt(256),
    random.nextInt(256),
  );
  for (var i = 0; i < 40; i++) {
    switch (random.nextInt(12)) {
      case 0:
        ops.add((c) => c.save());
        depth++;
      case 1:
        if (depth > 0) {
          ops.add((c) => c.restore());
          depth--;
        }
      case 2:
        final dx = coord() / 4 - _size / 8, dy = coord() / 4 - _size / 8;
        ops.add((c) => c.translate(dx, dy));
      case 3:
        final r = (random.nextDouble() - 0.5) * 0.6;
        ops.add((c) => c.rotate(r));
      case 4:
        final sx = 0.7 + random.nextDouble() * 0.6;
        ops.add((c) => c.scale(sx));
      case 5:
        final rect = ui.Rect.fromLTWH(coord(), coord(), coord(), coord());
        ops.add((c) => c.clipRect(rect));
      case 6:
        final rrect = ui.RRect.fromRectAndRadius(
          ui.Rect.fromLTWH(coord() / 2, coord() / 2, coord(), coord()),
          const ui.Radius.circular(8),
        );
        ops.add((c) => c.clipRRect(rrect));
      case 7:
        final bounds = ui.Rect.fromLTWH(0, 0, coord() + 10, coord() + 10);
        final alpha = 100 + random.nextInt(155);
        ops.add(
          (c) => c.saveLayer(
            bounds,
            ui.Paint()..color = ui.Color.fromARGB(alpha, 0, 0, 0),
          ),
        );
        depth++;
      case 8:
        final center = ui.Offset(coord(), coord());
        final radius = 4 + random.nextDouble() * 20;
        final paint = ui.Paint()..color = color();
        ops.add((c) => c.drawCircle(center, radius, paint));
      case 9:
        final p1 = ui.Offset(coord(), coord());
        final p2 = ui.Offset(coord(), coord());
        final paint = ui.Paint()
          ..color = color()
          ..strokeWidth = 3;
        ops.add((c) => c.drawLine(p1, p2, paint));
      default:
        final rect = ui.Rect.fromLTWH(
          coord(),
          coord(),
          coord() / 2,
          coord() / 2,
        );
        final paint = ui.Paint()..color = color();
        ops.add((c) => c.drawRect(rect, paint));
    }
  }
  return (canvas) {
    for (final op in ops) {
      op(canvas);
    }
  };
}

Future<Uint8List> _render(void Function(ui.Canvas canvas) paint) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xFF202020), ui.BlendMode.src);
  paint(canvas);
  final image = await recorder.endRecording().toImage(_size, _size);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

void main() {
  testWidgets('fallback draws match drawing directly', (tester) async {
    await tester.runAsync(() async {
      final adapter = SceneCanvas();
      for (var seed = 0; seed < 500; seed++) {
        final script = _randomScript(seed);
        // Start from a non-identity state, as a widget's canvas would be.
        final actual = await _render((canvas) {
          canvas
            ..save()
            ..translate(3, 2);
          adapter.begin(canvas, const ui.Size(_size - 3.0, _size - 2.0));
          script(adapter);
          adapter.end();
          canvas.restore();
        });
        final reference = await _render((canvas) {
          canvas
            ..save()
            ..translate(3, 2);
          script(canvas);
          canvas.restore();
        });
        expect(actual.length, reference.length);
        var worst = 0;
        var differing = 0;
        for (var i = 0; i < actual.length; i++) {
          final difference = (actual[i] - reference[i]).abs();
          worst = math.max(worst, difference);
          if (difference > 2) differing++;
        }
        // Transforms reach the wrapped canvas as one composed delta rather
        // than step by step, so a few antialiased edge pixels may round
        // differently. A sync or ordering bug moves whole shapes, which is
        // hundreds of channels.
        expect(differing, lessThanOrEqualTo(48), reason: 'seed $seed');
        expect(worst, lessThanOrEqualTo(32), reason: 'seed $seed');
      }
    });
    // Flutter's web canvas shades a layer differently when a transform
    // follows the layer's last draw, so the reference itself moves there.
    // TODO(scene-canvas-web-parity): reduce that to a Flutter issue and
    // compare on web once it is fixed.
  }, skip: kIsWeb);

  test('state queries track the mirrored stack', () {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final adapter = SceneCanvas()..begin(canvas, const ui.Size(100, 100));
    expect(adapter.getSaveCount(), 1);
    adapter
      ..save()
      ..translate(10, 20)
      ..scale(2)
      ..clipRect(const ui.Rect.fromLTWH(0, 0, 10, 10));
    expect(adapter.getSaveCount(), 2);
    final m = adapter.getTransform();
    expect([m[0], m[5], m[12], m[13]], [2, 2, 10, 20]);
    expect(adapter.getLocalClipBounds(), const ui.Rect.fromLTWH(0, 0, 10, 10));
    expect(
      adapter.getDestinationClipBounds(),
      const ui.Rect.fromLTWH(10, 20, 20, 20),
    );
    adapter.restoreToCount(1);
    expect(adapter.getSaveCount(), 1);
    expect(adapter.getTransform()[12], 0);
    adapter.end();
    // No GPU in unit tests, so everything fell back.
    expect(adapter.stats.gpuCalls, 0);
    recorder.endRecording().dispose();
  });
}
