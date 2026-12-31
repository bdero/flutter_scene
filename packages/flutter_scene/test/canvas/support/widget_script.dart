import 'dart:math' as math;
import 'dart:ui' as ui;

/// One frame of canvas calls shaped like what widgets paint, replayable onto
/// any canvas, with a line naming each call.
typedef WidgetScript = ({
  void Function(ui.Canvas canvas) paint,
  List<String> calls,
  List<void Function(ui.Canvas canvas)> ops,
});

/// Whether [call], a line of [WidgetScript.calls], only changes the canvas's
/// state.
bool widgetCallIsState(String call) =>
    call == 'save' ||
    call == 'restore' ||
    call.startsWith('translate') ||
    call.startsWith('rotate') ||
    call.startsWith('scale') ||
    call.startsWith('clip');

ui.Paragraph _paragraph(String text, double width, ui.TextAlign align) {
  final builder =
      ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 12, textAlign: align))
        ..pushStyle(ui.TextStyle(color: const ui.Color(0xFF202030)))
        ..addText(text);
  return builder.build()..layout(ui.ParagraphConstraints(width: width));
}

/// Paragraphs the scripts share, since a paragraph draws on the GPU from the
/// frame after it is first seen.
final List<ui.Paragraph> widgetScriptParagraphs = [
  _paragraph('Title', double.infinity, ui.TextAlign.left),
  _paragraph('Body text', 60, ui.TextAlign.left),
  _paragraph('OK', 40, ui.TextAlign.center),
  _paragraph('', double.infinity, ui.TextAlign.left),
  _paragraph('End', 3000, ui.TextAlign.right),
];

/// A random frame over a [size] by [size] area from [seed]: the fills,
/// strokes, rounded shapes, clips, shadows and text of buttons, cards and
/// lists, with the degenerate shapes layout produces among them (rects given
/// backward, radii wider than their rect, zero sizes).
WidgetScript widgetScript(int seed, {double size = 96}) {
  final random = math.Random(seed);
  final ops = <void Function(ui.Canvas)>[];
  final calls = <String>[];
  var depth = 0;
  double coord() => (random.nextDouble() * size * 4).roundToDouble() / 4;
  double length() =>
      4 + (random.nextDouble() * size / 2 * 4).roundToDouble() / 4;
  ui.Color color() => ui.Color.fromARGB(
    random.nextInt(4) == 0 ? 96 + random.nextInt(160) : 255,
    random.nextInt(256),
    random.nextInt(256),
    random.nextInt(256),
  );
  ui.Paint paint() {
    final paint = ui.Paint()..color = color();
    if (random.nextInt(4) == 0) {
      paint
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = const [0.0, 1.0, 2.0, 3.5][random.nextInt(4)];
    }
    return paint;
  }

  ui.Rect rect() {
    final left = coord(), top = coord();
    final width = length(), height = length();
    return switch (random.nextInt(14)) {
      // Backward, upside down, and without a size.
      0 => ui.Rect.fromLTRB(left + width, top, left, top + height),
      1 => ui.Rect.fromLTRB(left, top + height, left + width, top),
      2 => ui.Rect.fromLTWH(left, top, 0, height),
      _ => ui.Rect.fromLTWH(left, top, width, height),
    };
  }

  ui.RRect rrect() {
    final r = rect();
    double radius() =>
        const [0.0, 2.0, 4.0, 8.0, 12.0, 60.0][random.nextInt(6)];
    return switch (random.nextInt(5)) {
      0 => ui.RRect.fromRectAndCorners(
        r,
        topLeft: ui.Radius.circular(radius()),
        topRight: ui.Radius.circular(radius()),
        bottomLeft: ui.Radius.circular(radius()),
        bottomRight: ui.Radius.circular(radius()),
      ),
      1 => ui.RRect.fromRectXY(r, radius(), radius()),
      _ => ui.RRect.fromRectAndRadius(r, ui.Radius.circular(radius())),
    };
  }

  void add(String call, void Function(ui.Canvas) op) {
    calls.add(call);
    ops.add(op);
  }

  for (var i = 0; i < 24; i++) {
    switch (random.nextInt(22)) {
      case 0:
        add('save', (c) => c.save());
        depth++;
      case 1:
        if (depth > 0) {
          add('restore', (c) => c.restore());
          depth--;
        }
      case 2:
        final dx = coord() / 4 - size / 8, dy = coord() / 4 - size / 8;
        add('translate($dx, $dy)', (c) => c.translate(dx, dy));
      case 3:
        // Mostly upright, as widgets are.
        if (random.nextInt(3) == 0) {
          final r = (random.nextDouble() - 0.5) * 0.5;
          add('rotate($r)', (c) => c.rotate(r));
        } else {
          final s = const [0.5, 1.25, 1.5, 2.0][random.nextInt(4)];
          add('scale($s)', (c) => c.scale(s));
        }
      case 4:
        final r = rect();
        add('clipRect($r)', (c) => c.clipRect(r));
      case 5:
        final r = rrect();
        add('clipRRect($r)', (c) => c.clipRRect(r));
      case 6 || 7 || 8:
        final r = rect();
        final p = paint();
        add('drawRect($r, $p)', (c) => c.drawRect(r, p));
      case 9 || 10 || 11:
        final r = rrect();
        final p = paint();
        add('drawRRect($r, $p)', (c) => c.drawRRect(r, p));
      case 12:
        // An outer shape in order, so the inner one sits inside it. The
        // engine leaves a stripe in a later ring after one that does not.
        final shape = rrect();
        final box = ui.Rect.fromPoints(
          shape.outerRect.topLeft,
          shape.outerRect.bottomRight,
        );
        final outer = ui.RRect.fromRectAndCorners(
          box,
          topLeft: shape.tlRadius,
          topRight: shape.trRadius,
          bottomLeft: shape.blRadius,
          bottomRight: shape.brRadius,
        );
        final inner = outer.deflate(const [1.0, 2.0, 6.0][random.nextInt(3)]);
        final p = paint();
        add(
          'drawDRRect($outer, $inner, $p)',
          (c) => c.drawDRRect(outer, inner, p),
        );
      case 13:
        final r = rect();
        final p = paint();
        if (random.nextBool()) {
          add('drawOval($r, $p)', (c) => c.drawOval(r, p));
        } else {
          final radius = r.shortestSide.abs() / 2;
          add(
            'drawCircle(${r.center}, $radius, $p)',
            (c) => c.drawCircle(r.center, radius, p),
          );
        }
      case 14:
        final p1 = ui.Offset(coord(), coord());
        final p2 = random.nextInt(8) == 0 ? p1 : ui.Offset(coord(), coord());
        final p = paint()
          ..strokeWidth = const [0.0, 1.0, 3.0][random.nextInt(3)];
        add('drawLine($p1, $p2, $p)', (c) => c.drawLine(p1, p2, p));
      case 15 || 16:
        final r = rrect();
        final path = switch (random.nextInt(4)) {
          0 => (ui.Path()..addRect(r.outerRect)),
          1 => (ui.Path()..addOval(r.outerRect)),
          2 =>
            (ui.Path()
              ..moveTo(r.left, r.top)
              ..lineTo(r.right, r.top)
              ..lineTo(r.center.dx, r.bottom)
              ..close()),
          _ => (ui.Path()..addRRect(r)),
        };
        final p = paint();
        add(
          'drawPath(${path.getBounds()} of $r, $p)',
          (c) => c.drawPath(path, p),
        );
      case 17 || 18:
        final r = rrect();
        final path = switch (random.nextInt(3)) {
          0 => (ui.Path()..addRect(r.outerRect)),
          1 =>
            (ui.Path()..addOval(
              ui.Rect.fromCircle(
                center: r.center,
                radius: r.outerRect.shortestSide.abs() / 2,
              ),
            )),
          _ => (ui.Path()..addRRect(r)),
        };
        final elevation = const [
          0.0,
          1.0,
          2.0,
          3.0,
          6.0,
          12.0,
        ][random.nextInt(6)];
        final shade = random.nextBool() ? const ui.Color(0xFF000000) : color();
        final fill = ui.Paint()..color = color().withValues(alpha: 1);
        add('drawShadow($r, $shade, $elevation) and its fill', (c) {
          c
            ..drawShadow(path, shade, elevation, false)
            ..drawPath(path, fill);
        });
      case 19 || 20:
        final index = random.nextInt(widgetScriptParagraphs.length);
        final offset = index == 4
            ? ui.Offset(coord() - 3000 + 30, coord())
            : ui.Offset(coord(), coord());
        add(
          'drawParagraph(#$index, $offset)',
          (c) => c.drawParagraph(widgetScriptParagraphs[index], offset),
        );
      default:
        final r = rect();
        final p = paint();
        final radius = const [0.0, 4.0, 10.0, 60.0][random.nextInt(4)];
        final shape = ui.RSuperellipse.fromRectAndRadius(
          r,
          ui.Radius.circular(radius),
        );
        add(
          'drawRSuperellipse($r, $radius, $p)',
          (c) => c.drawRSuperellipse(shape, p),
        );
    }
  }
  return (
    paint: (canvas) {
      final count = canvas.getSaveCount();
      for (final op in ops) {
        op(canvas);
      }
      canvas.restoreToCount(count);
    },
    calls: calls,
    ops: ops,
  );
}
