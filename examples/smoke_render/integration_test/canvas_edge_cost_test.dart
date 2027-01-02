// Measures the overlay canvas's edge smoothing on a real device, saving
// canvas_edge_cost.json and the coverage captures to build/smoke/.
//
// The coverage half captures at the display's own resolution, where a
// dropped or doubled edge sample shows, and compares hard, smoothed and
// multisampled edges against the raster lane. The cost half runs a full
// screen overlay free of the test's pumping, with and without multisampling,
// and reports frame rate, CPU time and the time each submission took to
// finish on the GPU. The load runs draw retained lists of growing size with
// frame pacing off, so the frame rate that is left is what the GPU can do. A
// last pair of runs draws the same rectangles as one instanced draw and as
// one draw each, for the cost of a draw.
//
// Not part of the smoke matrix. Run in profile mode on a phone:
//
//   flutter drive --profile --flavor vulkan \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/canvas_edge_cost_test.dart \
//     -d <device> --enable-impeller --enable-flutter-gpu
//
// Each cost run prints `CANVAS_COST mem <name>` and holds its scene for a few
// seconds, so a host script can sample the app's graphics memory then.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' hide RenderView;
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/frame_transients.dart'
    show rendererSubmissions;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _white = Rgba.fromArgb32(0xFFFFFFFF);
const _black = Rgba.fromArgb32(0xFF000000);

// Seconds a cost run warms up, measures, and holds for a memory sample.
const _warmUp = Duration(milliseconds: 1500);
const _measure = Duration(seconds: 4);
const _memoryHold = Duration(seconds: 3);

// Submission times by id, and how long each took to complete, for the run
// being measured.
final Map<int, int> _submittedAt = {};
final List<int> _completionMicros = [];
final Stopwatch _clock = Stopwatch()..start();

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('edge smoothing on this device', (tester) async {
    binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
    await tester.pumpWidget(const SizedBox.expand());
    await tester.pump();
    await tester.runAsync(() => Scene.preload(canvas: true));

    rendererSubmissions.addBeforeSubmitListener(
      (id) => _submittedAt[id] = _clock.elapsedMicroseconds,
    );
    rendererSubmissions.addCompletionListener(() {
      final now = _clock.elapsedMicroseconds;
      final through = rendererSubmissions.completedThrough;
      _submittedAt.removeWhere((id, at) {
        if (id > through) return false;
        _completionMicros.add(now - at);
        return true;
      });
    });

    final view = tester.view;
    final ratio = view.devicePixelRatio;
    final logical = view.physicalSize / ratio;
    final report = <String, Object?>{
      'device_pixel_ratio': ratio,
      'physical_size': [view.physicalSize.width, view.physicalSize.height],
      'refresh_rate': view.display.refreshRate,
    };
    final files = <String, Object?>{};

    report['coverage'] = await _coverage(tester, logical, ratio, files);

    final cost = <String, Object?>{};
    report['cost'] = cost;
    final dense = _Shapes(logical, 38);
    final sparse = _Shapes(logical, 96);
    const modes = [
      (name: 'msaa_hard', msaa: true, smooth: false),
      (name: 'one_hard', msaa: false, smooth: false),
      (name: 'one_smooth', msaa: false, smooth: true),
      (name: 'msaa_smooth', msaa: true, smooth: true),
    ];
    Future<void> run(
      String name,
      bool msaa,
      void Function(DrawList2D list) draw, {
      bool retained = false,
      bool memory = false,
      bool paced = true,
    }) async {
      cost[name] = await _cost(
        tester,
        name,
        logical,
        msaa: msaa,
        retained: retained,
        memory: memory,
        paced: paced,
        draw: draw,
      );
      // ignore: avoid_print
      print('CANVAS_COST result $name ${jsonEncode(cost[name])}');
    }

    await run('empty_msaa', true, (_) {}, memory: true);
    await run('empty_one', false, (_) {}, memory: true);
    for (final mode in modes) {
      await run(
        'ui_${mode.name}',
        mode.msaa,
        (list) => sparse.draw(list, smooth: mode.smooth),
      );
    }
    for (final mode in modes) {
      await run(
        'dense_${mode.name}',
        mode.msaa,
        (list) => dense.draw(list, smooth: mode.smooth),
        memory: true,
      );
    }
    for (final mode in modes) {
      await run(
        'dense_retained_${mode.name}',
        mode.msaa,
        (list) => dense.draw(list, smooth: mode.smooth),
        retained: true,
      );
    }
    // Retained lists of two and four times the shapes, always encoded.
    for (final cell in const [38.0, 27.0, 19.0]) {
      final shapes = _Shapes(logical, cell);
      for (final mode in modes) {
        await run(
          'load_${shapes.columns * shapes.rows * 3}_${mode.name}',
          mode.msaa,
          (list) => shapes.draw(list, smooth: mode.smooth),
          retained: true,
          paced: false,
        );
      }
    }
    await run('rects_one_draw', false, (list) => _rects(list, logical, false));
    await run('rects_draw_each', false, (list) => _rects(list, logical, true));

    files['canvas_edge_cost.json'] = base64Encode(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(report)),
    );
    binding.reportData = files;
  });
}

// A grid of cells over the screen, each with a disc, a star and a stroked
// polyline that ends in a curve.
class _Shapes {
  _Shapes(this.logical, this.cell)
    : columns = (logical.width / cell).floor(),
      rows = (logical.height / cell).floor() {
    final s = cell;
    final r = 0.26 * s, k = 0.5522847498 * r, cx = 0.3 * s, cy = 0.3 * s;
    disc
      ..moveTo(cx + r, cy)
      ..cubicTo(cx + r, cy + k, cx + k, cy + r, cx, cy + r)
      ..cubicTo(cx - k, cy + r, cx - r, cy + k, cx - r, cy)
      ..cubicTo(cx - r, cy - k, cx - k, cy - r, cx, cy - r)
      ..cubicTo(cx + k, cy - r, cx + r, cy - k, cx + r, cy)
      ..close();
    for (var i = 0; i < 10; i++) {
      final radius = (i.isEven ? 0.27 : 0.12) * s;
      final angle = i * math.pi / 5 + 0.2;
      final x = 0.71 * s + radius * math.cos(angle);
      final y = 0.33 * s + radius * math.sin(angle);
      i == 0 ? star.moveTo(x, y) : star.lineTo(x, y);
    }
    star.close();
    line
      ..moveTo(0.06 * s, 0.66 * s)
      ..lineTo(0.2 * s, 0.92 * s)
      ..lineTo(0.3 * s, 0.64 * s)
      ..lineTo(0.45 * s, 0.9 * s)
      ..cubicTo(0.6 * s, 1.05 * s, 0.7 * s, 0.5 * s, 0.94 * s, 0.84 * s);
  }

  final Size logical;
  final double cell;
  final int columns, rows;
  final CanvasPath disc = CanvasPath();
  final CanvasPath star = CanvasPath();
  final CanvasPath line = CanvasPath();

  void draw(DrawList2D list, {required bool smooth}) {
    final left = -columns * cell / 2, top = -rows * cell / 2;
    for (var row = 0; row < rows; row++) {
      for (var column = 0; column < columns; column++) {
        final i = row * columns + column;
        // Every third cell is see-through.
        final alpha = i % 3 == 0 ? 0xB0000000 : 0xFF000000;
        Rgba color(int salt) =>
            Rgba.fromArgb32(alpha | ((i + salt) * 2654435761) & 0xFFFFFF);
        list
          ..save()
          ..translate(left + column * cell, top + row * cell)
          ..drawCanvasPath(disc, color(1), smoothEdges: smooth)
          ..drawCanvasPath(star, color(2), smoothEdges: smooth)
          ..drawCanvasPath(
            line,
            color(3),
            strokeWidth: 3,
            join: StrokeJoin2D.round,
            cap: StrokeCap2D.round,
            smoothEdges: smooth,
          )
          ..restore();
      }
    }
  }
}

// 600 small rectangles, in one blend mode so they draw together, or
// alternating between two so each takes a draw of its own.
void _rects(DrawList2D list, Size logical, bool drawEach) {
  const columns = 20, rows = 30, size = 10.0;
  final stepX = logical.width / columns, stepY = logical.height / rows;
  for (var i = 0; i < columns * rows; i++) {
    if (drawEach) {
      list.blendMode = i.isEven ? BlendMode2D.srcOver : BlendMode2D.plus;
    }
    list.drawRect(
      Rect2D.fromLTWH(
        -logical.width / 2 + (i % columns) * stepX,
        -logical.height / 2 + (i ~/ columns) * stepY,
        size,
        size,
      ),
      Rgba.fromArgb32(0x60000000 | (i * 2654435761) & 0xFFFFFF),
    );
  }
  list.blendMode = BlendMode2D.srcOver;
}

Scene _scene({
  required bool msaa,
  required void Function(DrawList2D list) draw,
  bool retained = false,
  bool paced = true,
  void Function(int runs, int records)? onRuns,
}) {
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..toneMapping = ToneMappingMode.linear
    ..antiAliasingMode = AntiAliasingMode.none
    ..canvasMultisampling = msaa;
  if (!paced) scene.maxGpuFramesInFlight = 0;
  scene.renderStats.historyLength = 1200;
  scene.add(Node2D()..addComponent(Camera2D()));
  scene.add(
    Node2D()..addComponent(
      DrawList2DComponent(
        pixelsPerUnit: 100,
        retained: retained,
        onDraw: (list) {
          list.drawRect(
            const Rect2D.fromLTWH(-2000, -2000, 4000, 4000),
            _black,
          );
          draw(list);
          onRuns?.call(list.runCount, list.length);
        },
      ),
    ),
  );
  return scene;
}

Future<void> _settleGpu(WidgetTester tester) => tester.runAsync(() async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (rendererSubmissions.framesInFlight > 0 &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
});

double _median(List<num> values) {
  if (values.isEmpty) return double.nan;
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2].toDouble();
}

double _percentile(List<num> values, double p) {
  if (values.isEmpty) return double.nan;
  final sorted = [...values]..sort();
  return sorted[math.min(sorted.length - 1, (sorted.length * p).floor())]
      .toDouble();
}

// Null for a median of nothing, which JSON has no number for.
double? _round(double value) =>
    value.isFinite ? (value * 1000).roundToDouble() / 1000 : null;

// Runs a full screen overlay for [_measure] and reports what it cost.
Future<Map<String, Object?>> _cost(
  WidgetTester tester,
  String name,
  Size logical, {
  required bool msaa,
  required bool retained,
  required bool memory,
  required bool paced,
  required void Function(DrawList2D list) draw,
}) async {
  var runs = 0, records = 0;
  final scene = _scene(
    msaa: msaa,
    retained: retained,
    paced: paced,
    draw: draw,
    onRuns: (count, length) {
      runs = count;
      records = length;
    },
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: SizedBox.expand(child: SceneView(scene)),
    ),
  );
  await tester.pump(_warmUp);

  final timings = <ui.FrameTiming>[];
  void onTimings(List<ui.FrameTiming> batch) => timings.addAll(batch);
  SchedulerBinding.instance.addTimingsCallback(onTimings);
  _completionMicros.clear();
  final rendered = scene.renderStats.frameCount;
  final held = scene.pacedFrameCount;
  final start = _clock.elapsedMicroseconds;
  await tester.pump(_measure);
  final seconds = (_clock.elapsedMicroseconds - start) / 1e6;
  final frames = scene.renderStats.frameCount - rendered;
  final completions = [..._completionMicros];
  SchedulerBinding.instance.removeTimingsCallback(onTimings);

  final history = scene.renderStats.history;
  final recent = history.sublist(math.max(0, history.length - frames));
  // A paced frame updates the scene and records its lists, then presents
  // the last image again without encoding any pass.
  final overlayCpu = <int>[], drawnCpu = <int>[], heldCpu = <int>[];
  for (final frame in recent) {
    var drawn = false;
    for (final view in frame.views) {
      for (final pass in view.passes) {
        if (pass.name != 'CanvasOverlayPass') continue;
        overlayCpu.add(pass.cpuMicros);
        drawn = true;
      }
    }
    (drawn ? drawnCpu : heldCpu).add(frame.cpuMicros);
  }
  final result = <String, Object?>{
    'draws': runs,
    'records': records,
    'flutter_fps': _round(timings.length / seconds),
    'drawn_fps': _round(drawnCpu.length / seconds),
    'held_frames': scene.pacedFrameCount - held,
    'drawn_cpu_ms_median': _round(_median(drawnCpu) / 1000),
    'drawn_cpu_ms_p90': _round(_percentile(drawnCpu, 0.9) / 1000),
    'held_cpu_ms_median': _round(_median(heldCpu) / 1000),
    'overlay_pass_cpu_ms_median': _round(_median(overlayCpu) / 1000),
    'gpu_completion_ms_median': _round(_median(completions) / 1000),
    'gpu_completion_ms_p90': _round(_percentile(completions, 0.9) / 1000),
    'submissions_per_frame': _round(completions.length / math.max(1, frames)),
    'build_ms_median': _round(
      _median([for (final t in timings) t.buildDuration.inMicroseconds]) / 1000,
    ),
    'raster_ms_median': _round(
      _median([for (final t in timings) t.rasterDuration.inMicroseconds]) /
          1000,
    ),
    'raster_ms_p90': _round(
      _percentile([
            for (final t in timings) t.rasterDuration.inMicroseconds,
          ], 0.9) /
          1000,
    ),
    'frame_span_ms_p90': _round(
      _percentile([for (final t in timings) t.totalSpan.inMicroseconds], 0.9) /
          1000,
    ),
  };
  if (memory) {
    // ignore: avoid_print
    print('CANVAS_COST mem $name');
    await tester.pump(_memoryHold);
  }
  await tester.pumpWidget(const SizedBox.expand());
  await tester.pump(const Duration(milliseconds: 200));
  scene.dispose();
  return result;
}

// Captures the smoke test's shapes at the display's resolution and compares
// each way of drawing their edges with the raster lane.
Future<Map<String, Object?>> _coverage(
  WidgetTester tester,
  Size logical,
  double ratio,
  Map<String, Object?> files,
) async {
  final disc = CanvasPath();
  {
    const cx = -129.8, cy = -150.2, r = 40.5, k = 0.5522847498 * r;
    disc
      ..moveTo(cx + r, cy)
      ..cubicTo(cx + r, cy + k, cx + k, cy + r, cx, cy + r)
      ..cubicTo(cx - k, cy + r, cx - r, cy + k, cx - r, cy)
      ..cubicTo(cx - r, cy - k, cx - k, cy - r, cx, cy - r)
      ..cubicTo(cx + k, cy - r, cx + r, cy - k, cx + r, cy)
      ..close();
  }
  final star = CanvasPath(fillType: PathFillType2D.evenOdd);
  for (var i = 0; i < 10; i++) {
    final radius = i.isEven ? 62.0 : 26.0;
    final angle = i * math.pi / 5 + 0.2;
    final x = 20.4 + radius * math.cos(angle);
    final y = -148.6 + radius * math.sin(angle);
    i == 0 ? star.moveTo(x, y) : star.lineTo(x, y);
  }
  star
    ..close()
    ..moveTo(8, -160)
    ..lineTo(34, -156)
    ..lineTo(24, -134)
    ..close();
  final lines = CanvasPath()
    ..moveTo(-100.5, 40.25)
    ..lineTo(-60, 150)
    ..lineTo(-47, 35)
    ..lineTo(-10, 120)
    ..cubicTo(20, 190, 45, -10, 95, 110);
  final loop = CanvasPath()
    ..moveTo(-60, 200)
    ..lineTo(60, 240)
    ..lineTo(60, 200)
    ..lineTo(-60, 240);

  void shapes(DrawList2D list, {required bool smooth, bool raster = false}) {
    list
      ..drawCanvasPath(disc, _white, smoothEdges: smooth, raster: raster)
      ..drawCanvasPath(star, _white, smoothEdges: smooth, raster: raster)
      ..drawCanvasPath(
        lines,
        _white,
        strokeWidth: 9,
        join: StrokeJoin2D.miter,
        cap: StrokeCap2D.round,
        smoothEdges: smooth,
        raster: raster,
      )
      ..drawCanvasPath(
        lines,
        _white,
        strokeWidth: 1.5,
        join: StrokeJoin2D.round,
        smoothEdges: smooth,
        raster: raster,
      );
  }

  final boxWidth = math.min(512.0, logical.width);
  const boxHeight = 512.0;
  var width = 0, height = 0;
  Future<Float64List> capture(
    String name,
    bool msaa,
    void Function(DrawList2D list) draw,
  ) async {
    final scene = _scene(msaa: msaa, draw: draw);
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: boxWidth,
              height: boxHeight,
              child: SceneView(scene),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await _settleGpu(tester);
    await tester.pump(const Duration(milliseconds: 100));
    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: ratio);
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    files['edge_$name.png'] = base64Encode(png.buffer.asUint8List());
    width = image.width;
    height = image.height;
    image.dispose();
    final out = Float64List(width * height);
    for (var i = 0; i < out.length; i++) {
      out[i] = rgba.getUint8(i * 4) / 255;
    }
    await tester.pumpWidget(const SizedBox.expand());
    await tester.pump(const Duration(milliseconds: 100));
    scene.dispose();
    return out;
  }

  final hard = await capture(
    'hard',
    false,
    (list) => shapes(list, smooth: false),
  );
  final soft = await capture(
    'soft',
    false,
    (list) => shapes(list, smooth: true),
  );
  final exact = await capture(
    'raster',
    false,
    (list) => shapes(list, smooth: false, raster: true),
  );
  final msaa = await capture(
    'msaa',
    true,
    (list) => shapes(list, smooth: false),
  );
  final msaaSoft = await capture(
    'msaa_soft',
    true,
    (list) => shapes(list, smooth: true),
  );

  double sum(Float64List a) => a.fold(0.0, (t, v) => t + v);
  Map<String, Object?> against(Float64List a) {
    var error = 0.0, worst = 0.0;
    var partial = 0, far = 0, missing = 0, extra = 0;
    for (var i = 0; i < a.length; i++) {
      final d = (a[i] - exact[i]).abs();
      error += d;
      if (d > worst) worst = d;
      if (d > 0.5) far++;
      if (a[i] > 0.03 && a[i] < 0.97) partial++;
      // Against the hard render, whose samples sit at pixel centers: a pixel
      // whose center is inside but which drew nearly nothing, or the
      // reverse.
      if (hard[i] > 0.5 && a[i] < 0.25) missing++;
      if (hard[i] < 0.5 && a[i] > 0.75) extra++;
    }
    return {
      'error': _round(error),
      'worst_pixel': _round(worst),
      'pixels_off_by_half': far,
      'partial_pixels': partial,
      'inside_but_empty': missing,
      'outside_but_full': extra,
      'area_ratio': _round(sum(a) / sum(exact)),
    };
  }

  final crossed = await capture(
    'crossing',
    false,
    (list) => list.drawCanvasPath(
      loop,
      const Rgba.fromArgb32(0x80FFFFFF),
      strokeWidth: 14,
      smoothEdges: true,
    ),
  );
  double at(double x, double y) =>
      crossed[(height ~/ 2 + (y * ratio).floor()) * width +
          width ~/ 2 +
          (x * ratio).floor()];
  var doubled = 0, drawn = 0;
  for (final v in crossed) {
    if (v > 0.03) drawn++;
    if (v > 0.56) doubled++;
  }

  return {
    'capture': [width, height],
    'hard': against(hard),
    'soft': against(soft),
    'msaa': against(msaa),
    'msaa_soft': against(msaaSoft),
    'raster': against(exact),
    'half_alpha_stroke': {
      'crossing': _round(at(0, 220)),
      'single': _round(at(-30, 210)),
      'pixels_drawn': drawn,
      'pixels_blended_twice': doubled,
    },
  };
}
