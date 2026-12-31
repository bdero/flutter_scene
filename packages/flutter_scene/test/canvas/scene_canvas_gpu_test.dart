// Covers SceneCanvas drawing on the GPU against Flutter's canvas drawing the
// same calls.
//
//   flutter test --enable-impeller --enable-flutter-gpu \
//     test/canvas/scene_canvas_gpu_test.dart
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene/src/canvas/scene_canvas.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene3d/src/render/frame_transients.dart';

import '../support/gpu_available.dart';
import 'support/widget_script.dart';

const int _size = 96;

typedef _Script = void Function(ui.Canvas canvas);

// Waits for the GPU to finish everything submitted so far. flutter_tester
// runs UI and raster work on one thread, where toImage rasterizes at once
// while Flutter GPU work is posted, so a picture rasterized any sooner can
// show its segments as they were before the frame.
Future<void> _submittedWorkLanded() async {
  final submitted = rendererSubmissions.latestSubmission;
  final watch = Stopwatch()..start();
  while (rendererSubmissions.completedThrough < submitted) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      fail('GPU work submitted 10 seconds ago has not completed.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

Future<Uint8List> _pixels(void Function(ui.Canvas canvas) paint) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xFF202020), ui.BlendMode.src);
  paint(canvas);
  final picture = recorder.endRecording();
  await _submittedWorkLanded();
  final image = await picture.toImage(_size, _size);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

// Draws [script] through [adapter] for [frames] frames and returns the last.
Future<Uint8List> _throughAdapter(
  SceneCanvas adapter,
  _Script script, {
  int frames = 1,
}) async {
  late Uint8List last;
  for (var frame = 0; frame < frames; frame++) {
    last = await _pixels((canvas) {
      adapter.begin(
        canvas,
        const ui.Size(_size + 0.0, _size + 0.0),
        pixelRatio: 1,
      );
      script(adapter);
      adapter.end();
    });
  }
  return last;
}

// Channels more than [tolerance] levels apart.
int _differing(Uint8List a, Uint8List b, {int tolerance = 8}) {
  expect(a.length, b.length);
  var count = 0;
  for (var i = 0; i < a.length; i++) {
    if ((a[i] - b[i]).abs() > tolerance) count++;
  }
  return count;
}

// Pixels more than [tolerance] levels apart whose eight neighbors are too:
// an area drawn differently, where a lone row or column of them is an edge
// antialiased differently.
int _areaApart(Uint8List a, Uint8List b, {int tolerance = 24}) {
  expect(a.length, b.length);
  final apart = Uint8List(_size * _size);
  for (var i = 0; i < a.length; i++) {
    if ((a[i] - b[i]).abs() > tolerance) apart[i ~/ 4] = 1;
  }
  var count = 0;
  for (var y = 1; y < _size - 1; y++) {
    for (var x = 1; x < _size - 1; x++) {
      var all = true;
      for (var dy = -1; dy <= 1 && all; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (apart[(y + dy) * _size + x + dx] == 0) {
            all = false;
            break;
          }
        }
      }
      if (all) count++;
    }
  }
  return count;
}

ui.Paragraph _paragraph(
  String text, {
  double width = double.infinity,
  ui.TextAlign align = ui.TextAlign.left,
}) {
  final builder =
      ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 14, textAlign: align))
        ..pushStyle(ui.TextStyle(color: const ui.Color(0xFFFFFFFF)))
        ..addText(text);
  return builder.build()..layout(ui.ParagraphConstraints(width: width));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-flutter-gpu.';

  late int savedMinimum;
  late bool savedBias;

  setUpAll(() async {
    savedMinimum = SceneCanvas.minimumSegmentRecords;
    savedBias = SceneCanvas.biasByFrameTimings;
    // Every admitted call goes to the GPU, whatever its segment's size.
    SceneCanvas.minimumSegmentRecords = 0;
    SceneCanvas.biasByFrameTimings = false;
    if (noGpu != null) return;
    await Scene.preload(physicalMaterials: false, canvas: true);
    await SceneCanvas.probeEngineShapes();
  });

  tearDownAll(() {
    SceneCanvas.minimumSegmentRecords = savedMinimum;
    SceneCanvas.biasByFrameTimings = savedBias;
  });

  test(
    'a rounded rect given upside down draws as the engine sorts it',
    () async {
      final fill = ui.Paint()..color = const ui.Color(0xFF40C0FF);
      // Radii stay at their named corners when the rect is sorted.
      final flipped = ui.RRect.fromLTRBAndCorners(
        20,
        80,
        70,
        20,
        topLeft: const ui.Radius.circular(18),
        bottomRight: const ui.Radius.elliptical(6, 12),
      );
      final backward = ui.RRect.fromLTRBXY(90, 4, 74, 16, 3, 3);
      void script(ui.Canvas canvas) {
        canvas
          ..drawRRect(flipped, fill)
          ..drawRRect(backward, fill);
      }

      final adapter = SceneCanvas();
      final actual = await _throughAdapter(adapter, script);
      final reference = await _pixels(script);
      expect(adapter.stats.gpuCalls, 2);
      expect(_differing(actual, reference), lessThanOrEqualTo(48));
    },
    skip: noGpu,
  );

  test('a clip to a rounded rect given upside down clips as the engine '
      'sorts it', () async {
    final fill = ui.Paint()..color = const ui.Color(0xFFFFC040);
    final flipped = ui.RRect.fromLTRBXY(16, 84, 80, 12, 20, 14);
    void script(ui.Canvas canvas) {
      canvas
        ..save()
        ..clipRRect(flipped)
        ..drawRect(const ui.Rect.fromLTWH(0, 0, 96, 96), fill)
        ..restore();
    }

    final adapter = SceneCanvas();
    final actual = await _throughAdapter(adapter, script);
    final reference = await _pixels(script);
    expect(_differing(actual, reference), lessThanOrEqualTo(48));
  }, skip: noGpu);

  test('an empty paragraph draws nothing', () async {
    // Laid out without a width, its longest line is no width at all.
    final empty = _paragraph('');
    expect(empty.width, double.infinity);
    final fill = ui.Paint()..color = const ui.Color(0xFF40FF80);
    void script(ui.Canvas canvas) {
      canvas
        ..drawRect(const ui.Rect.fromLTWH(8, 8, 40, 40), fill)
        ..drawParagraph(empty, const ui.Offset(12, 12))
        ..drawRect(const ui.Rect.fromLTWH(40, 40, 40, 40), fill);
    }

    final adapter = SceneCanvas();
    final actual = await _throughAdapter(adapter, script);
    final reference = await _pixels(script);
    expect(adapter.stats.fallbacksByCall, isEmpty);
    expect(adapter.stats.gpuCalls, 2);
    expect(_differing(actual, reference), 0);
    empty.dispose();
  }, skip: noGpu);

  test('fills drawn over shadow fallbacks keep their order', () async {
    final card = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
    // Ovals, whose shadows the engine keeps.
    const first = ui.Rect.fromLTRB(10, 10, 86, 44);
    const second = ui.Rect.fromLTRB(10, 52, 86, 86);
    void script(ui.Canvas canvas) {
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 96, 96),
        ui.Paint()..color = const ui.Color(0xFFE0E0F0),
      );
      for (final oval in [first, second]) {
        canvas
          ..drawShadow(
            ui.Path()..addOval(oval),
            const ui.Color(0xFF000000),
            6,
            false,
          )
          ..drawOval(oval, card);
      }
    }

    final adapter = SceneCanvas(maxSegments: 64);
    final actual = await _throughAdapter(adapter, script);
    final reference = await _pixels(script);
    expect(adapter.stats.fallbacksByCall, {'drawShadow': 2});
    expect(adapter.stats.gpuCalls, 3);
    // Order, not edges: an oval's edge can differ by a sample of coverage.
    expect(_areaApart(actual, reference), 0);
  }, skip: noGpu);

  test('shadows of rects, round rects and circles draw on the GPU as the '
      'engine draws them', () async {
    expect(SceneCanvas.engineShadowsMatch, isTrue);
    final card = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
    final rect = ui.Path()..addRect(const ui.Rect.fromLTWH(8, 6, 34, 20));
    final round = ui.Path()..addRRect(ui.RRect.fromLTRBXY(52, 6, 90, 30, 7, 7));
    final circle = ui.Path()
      ..addOval(
        ui.Rect.fromCircle(center: const ui.Offset(24, 62), radius: 14),
      );
    final turned = ui.Path()..addRRect(ui.RRect.fromLTRBXY(0, 0, 30, 18, 4, 4));
    void script(ui.Canvas canvas) {
      canvas
        ..drawRect(
          const ui.Rect.fromLTWH(0, 0, 96, 96),
          ui.Paint()..color = const ui.Color(0xFFF4F0FA),
        )
        ..drawShadow(rect, const ui.Color(0xFF000000), 1, false)
        ..drawPath(rect, card)
        ..drawShadow(round, const ui.Color(0xFF203060), 3, false)
        ..drawPath(round, card)
        ..drawShadow(circle, const ui.Color(0xC0000000), 2, true)
        ..drawPath(circle, card)
        ..save()
        ..translate(52, 52)
        ..rotate(0.2)
        ..scale(1.2, 1.1)
        ..drawShadow(turned, const ui.Color(0xFF000000), 1.5, false)
        ..drawPath(turned, card)
        ..restore();
    }

    final adapter = SceneCanvas(maxSegments: 64);
    // On the first frame, since these paths are read at once.
    final actual = await _throughAdapter(adapter, script);
    final reference = await _pixels(script);
    expect(adapter.stats.fallbacksByCall, isEmpty);
    expect(adapter.stats.gpuCalls, 9);
    expect(_differing(actual, reference, tolerance: 3), lessThanOrEqualTo(64));
  }, skip: noGpu);

  test(
    'fills with a blur mask draw on the GPU as the engine draws them',
    () async {
      // A box shadow's blur, from its radius, and one given outright.
      ui.Paint blurred(int color, double sigma) => ui.Paint()
        ..color = ui.Color(color)
        ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, sigma);
      final boxShadow = blurred(0x80000000, 6 * 0.57735 + 0.5);
      final glow = blurred(0xFF3060F0, 2);
      void script(ui.Canvas canvas) {
        canvas
          ..drawRect(
            const ui.Rect.fromLTWH(0, 0, 96, 96),
            ui.Paint()..color = const ui.Color(0xFFF4F0FA),
          )
          ..drawRRect(ui.RRect.fromLTRBXY(10, 10, 60, 40, 8, 8), boxShadow)
          ..drawRect(const ui.Rect.fromLTWH(66, 12, 22, 26), glow)
          ..drawCircle(const ui.Offset(24, 68), 12, boxShadow)
          ..save()
          ..translate(50, 56)
          ..rotate(-0.15)
          ..scale(1.3)
          ..drawRRect(ui.RRect.fromLTRBXY(0, 0, 28, 20, 5, 5), glow)
          ..restore();
      }

      final adapter = SceneCanvas(maxSegments: 64);
      final actual = await _throughAdapter(adapter, script);
      final reference = await _pixels(script);
      expect(adapter.stats.fallbacksByCall, isEmpty);
      expect(adapter.stats.gpuCalls, 5);
      expect(
        _differing(actual, reference, tolerance: 3),
        lessThanOrEqualTo(64),
      );
    },
    skip: noGpu,
  );

  test('a blur mask that cannot be read stays with the engine', () async {
    final rrect = ui.RRect.fromLTRBXY(16, 16, 80, 44, 8, 8);
    void script(ui.Canvas canvas) {
      canvas
        // Neither a tenth nor a box shadow's quarter radius.
        ..drawRRect(
          rrect,
          ui.Paint()
            ..color = const ui.Color(0xFF000000)
            ..maskFilter = const ui.MaskFilter.blur(
              ui.BlurStyle.normal,
              3.14159,
            ),
        )
        ..drawRRect(
          rrect.shift(const ui.Offset(0, 40)),
          ui.Paint()
            ..color = const ui.Color(0xFF000000)
            ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.outer, 3),
        );
    }

    final adapter = SceneCanvas(maxSegments: 64);
    final actual = await _throughAdapter(adapter, script);
    final reference = await _pixels(script);
    expect(adapter.stats.fallbacksByCall, {'drawRRect': 2});
    expect(_differing(actual, reference), 0);
  }, skip: noGpu);

  test(
    'a shadow whose blur has no closed form stays with the engine',
    () async {
      final oval = ui.Path()..addOval(const ui.Rect.fromLTWH(10, 10, 60, 30));
      final corners = ui.Path()
        ..addRRect(
          ui.RRect.fromLTRBAndCorners(
            10,
            50,
            80,
            86,
            topLeft: const ui.Radius.circular(12),
          ),
        );
      void script(ui.Canvas canvas) {
        canvas
          ..drawShadow(oval, const ui.Color(0xFF000000), 2, false)
          ..drawShadow(corners, const ui.Color(0xFF000000), 2, false);
      }

      final adapter = SceneCanvas(maxSegments: 64);
      final actual = await _throughAdapter(adapter, script, frames: 8);
      final reference = await _pixels(script);
      expect(adapter.stats.fallbacksByCall, {'drawShadow': 2});
      expect(_differing(actual, reference), 0);
    },
    skip: noGpu,
  );

  test('a paragraph laid out wider than its text rasterizes only its '
      'lines', () async {
    // Wider than a text raster may be, and its line starts far to the right.
    final wide = _paragraph('wide', width: 4000);
    final centered = _paragraph(
      'centered',
      width: 4000,
      align: ui.TextAlign.center,
    );
    void script(ui.Canvas canvas) {
      canvas
        ..drawParagraph(wide, const ui.Offset(6, 8))
        ..drawParagraph(centered, const ui.Offset(-1960, 40));
    }

    final adapter = SceneCanvas();
    // A raster is drawn from the frame after it is made.
    final actual = await _throughAdapter(adapter, script, frames: 4);
    final reference = await _pixels(script);
    expect(adapter.stats.cachedText, 2);
    expect(adapter.stats.fallbacksByCall, isEmpty);
    expect(_differing(actual, reference), lessThanOrEqualTo(16));
    wide.dispose();
    centered.dispose();
  }, skip: noGpu);

  test('a stroked rect or oval given upside down strokes the same '
      'shape', () async {
    final stroke = ui.Paint()
      ..color = const ui.Color(0xFF10C0A0)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 3;
    void script(ui.Canvas canvas) {
      canvas
        ..drawRect(const ui.Rect.fromLTRB(10, 44, 40, 8), stroke)
        ..drawRect(const ui.Rect.fromLTRB(88, 10, 54, 40), stroke)
        ..drawOval(const ui.Rect.fromLTRB(12, 90, 44, 56), stroke);
    }

    final adapter = SceneCanvas();
    final actual = await _throughAdapter(adapter, script);
    final reference = await _pixels(script);
    expect(adapter.stats.fallbacksByCall, isEmpty);
    expect(_areaApart(actual, reference), 0);
  }, skip: noGpu);

  // Edges may differ by a sample of coverage here and there, where shapes
  // and clips land between pixels, so this holds areas to account.
  // TODO(scene-canvas-fuzz-edges): hold edges too, once clips and shapes at
  // fractional positions antialias as the engine's do.
  test('random widget-shaped frames cover what the same calls cover on '
      'Flutter\'s canvas', () async {
    final adapter = SceneCanvas(maxSegments: 64);
    // More seeds for a longer search.
    const seeds = int.fromEnvironment(
      'SCENE_CANVAS_FUZZ_SEEDS',
      defaultValue: 60,
    );
    for (var seed = 0; seed < seeds; seed++) {
      final script = widgetScript(seed);
      final reference = await _pixels(script.paint);
      // Paths and text take a few frames to reach the GPU.
      final actual = await _throughAdapter(adapter, script.paint, frames: 6);
      expect(
        _areaApart(actual, reference),
        0,
        reason: 'seed $seed\n${script.calls.join('\n')}',
      );
    }
  }, skip: noGpu);

  test('segments survive a shed of render targets', () async {
    final fill = ui.Paint()..color = const ui.Color(0xFFFF8040);
    void script(ui.Canvas canvas) {
      canvas
        ..save()
        ..clipRRect(ui.RRect.fromLTRBXY(8, 8, 88, 88, 16, 16))
        ..drawRect(const ui.Rect.fromLTWH(0, 0, 96, 96), fill)
        ..restore();
    }

    final adapter = SceneCanvas();
    final reference = await _pixels(script);
    expect(
      _differing(await _throughAdapter(adapter, script, frames: 4), reference),
      lessThanOrEqualTo(48),
    );
    Surface.shedTransientRenderTargets();
    expect(
      _differing(await _throughAdapter(adapter, script, frames: 4), reference),
      lessThanOrEqualTo(48),
    );
  }, skip: noGpu);

  // Passes without the renderer keeping a ring per attachment set too. The
  // crash it guards against showed only with widget content, where painting
  // one sample without a clip and then one with a rounded clip through one
  // adapter took flutter_tester down every time.
  test('a segment target draws with and without a stencil clip', () async {
    final fill = ui.Paint()..color = const ui.Color(0xFF8040FF);
    void plain(ui.Canvas canvas) {
      canvas.drawRect(const ui.Rect.fromLTWH(0, 0, 96, 96), fill);
    }

    void clipped(ui.Canvas canvas) {
      canvas
        ..save()
        ..clipRRect(ui.RRect.fromLTRBXY(8, 8, 88, 88, 16, 16))
        ..drawRect(const ui.Rect.fromLTWH(0, 0, 96, 96), fill)
        ..restore();
    }

    final plainReference = await _pixels(plain);
    final clippedReference = await _pixels(clipped);
    // The same segment, at the same size, with and without a stencil.
    final adapter = SceneCanvas();
    for (var round = 0; round < 2; round++) {
      final withoutClip = await _throughAdapter(adapter, plain, frames: 4);
      expect(adapter.stats.gpuCalls, 1);
      expect(_differing(withoutClip, plainReference), 0);
      final withClip = await _throughAdapter(adapter, clipped, frames: 4);
      expect(adapter.stats.gpuCalls, 1);
      expect(_differing(withClip, clippedReference), lessThanOrEqualTo(48));
    }
  }, skip: noGpu);
}
