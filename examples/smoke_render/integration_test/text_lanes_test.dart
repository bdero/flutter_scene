// Proves the text lanes draw what their CPU references compute, on whatever
// backend runs it: the curve lane against its shader's CPU mirror (and, where
// the footprint is aligned to the font, against exact area), and the atlas
// lane against an exact-area raster placed with the same pixel snapping. The
// fonts are the synthetic TrueType and CFF fonts scene_text tests with.
//
// Not part of the smoke matrix. Run on macOS:
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/text_lanes_test.dart \
//     -d macos --enable-impeller --enable-flutter-gpu
//
// The web, Android and Linux lanes take the same target with the device and
// flags notes/ci/local_smoke_render_matrix.md gives for smoke_test.dart.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/canvas/canvas_renderer.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/canvas/draw_list_2d.dart';
import 'package:flutter_scene/scene.dart' show Scene;
// ignore: implementation_imports
import 'package:flutter_scene/src/text/area_coverage.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/text/glyph_atlas.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/text/glyph_curves.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/text/glyph_raster.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:scene_text/scene_text.dart';

final DrawList2D _list = DrawList2D();
final CanvasRenderer _renderer = CanvasRenderer();
final CanvasRenderer _singleSample = CanvasRenderer(msaa: false);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final fonts = <(String, String, String)>[
    ('truetype', 'assets/fonts/scene_text_test.ttf', 'AVATo TVA o∘'),
    ('cff', 'assets/fonts/scene_text_cff.otf', '!#&()*,-./0125'),
  ];
  // (a, b, c, d) and an offset, mapping layout units to pixels.
  const transforms = <String, List<double>>{
    'offset': [1, 0, 0, 1, 3.3, 2.7],
    'stretched': [1.7, 0, 0, 0.8, 1.5, 3.25],
    'rotated': [0.955336, 0.295520, -0.295520, 0.955336, 40.2, 5.1],
  };

  setUpAll(Scene.initializeStaticResources);

  for (final (name, asset, text) in fonts) {
    for (final size in [11.0, 24.0, 72.0]) {
      testWidgets('$name curves at $size px match the mirror', (tester) async {
        final layout = await _layout(asset, text, size);
        for (final entry in transforms.entries) {
          final m = List.of(entry.value);
          final (image, w, h) =
              await tester.runAsync(() => _render(layout, TextLane.curves, m))
                  as (Uint8List, int, int);
          final mirror = _mirror(layout, m, w, h);
          // The same draw single sampled, which separates the coverage math
          // from how a backend shades multisampled edges.
          final (single, _, _) =
              await tester.runAsync(
                    () => _render(
                      layout,
                      TextLane.curves,
                      List.of(entry.value),
                      msaa: false,
                    ),
                  )
                  as (Uint8List, int, int);
          var singleVsMirror = 0, worst = 0, over2 = 0;
          for (var p = 0; p < w * h; p++) {
            final d = ((mirror[p] * 255).round() - single[p * 4 + 3]).abs();
            if (d > 2) over2++;
            if (d > singleVsMirror) {
              singleVsMirror = d;
              worst = p;
            }
          }
          if (singleVsMirror > 2) {
            // The worst pixel's row neighborhood, GPU over mirror.
            final wx = worst % w, wy = worst ~/ w;
            final gpuRow = [
              for (var x = math.max(0, wx - 4); x < math.min(w, wx + 5); x++)
                single[(wy * w + x) * 4 + 3],
            ];
            final mirrorRow = [
              for (var x = math.max(0, wx - 4); x < math.min(w, wx + 5); x++)
                (mirror[wy * w + x] * 255).round(),
            ];
            debugPrint(
              'TEXT_LANES worst ($wx, $wy) of ${w}x$h over2=$over2 '
              'gpu $gpuRow mirror $mirrorRow',
            );
          }
          final exact = _exact(layout, m, w, h, snapped: false);
          var vsMirror = 0, vsExact = 0;
          for (var p = 0; p < w * h; p++) {
            final actual = image[p * 4 + 3];
            vsMirror = math.max(
              vsMirror,
              ((mirror[p] * 255).round() - actual).abs(),
            );
            vsExact = math.max(
              vsExact,
              ((exact[p] * 255).round() - actual).abs(),
            );
          }
          debugPrint(
            'TEXT_LANES $name ${size.toInt()}px curves ${entry.key} '
            'gpu_vs_mirror=$vsMirror gpu_vs_exact=$vsExact '
            'single_sample_vs_mirror=$singleVsMirror '
            'msaa=${_renderer.multisampled}',
          );
          expect(vsMirror, lessThanOrEqualTo(2), reason: entry.key);
          // The font-aligned footprint is exact only without rotation.
          if (entry.key != 'rotated') {
            expect(vsExact, lessThanOrEqualTo(3), reason: entry.key);
          }
        }
      });
    }
    for (final size in [11.0, 16.0]) {
      testWidgets('$name atlas at $size px matches exact area', (tester) async {
        final layout = await _layout(asset, text, size);
        final m = <double>[1, 0, 0, 1, 3.3, 2.7];
        final (image, w, h) =
            await tester.runAsync(() => _render(layout, TextLane.atlas, m))
                as (Uint8List, int, int);
        final exact = _exact(layout, m, w, h, snapped: true);
        var worst = 0;
        for (var p = 0; p < w * h; p++) {
          worst = math.max(
            worst,
            ((exact[p] * 255).round() - image[p * 4 + 3]).abs(),
          );
        }
        debugPrint(
          'TEXT_LANES $name ${size.toInt()}px atlas gpu_vs_exact=$worst',
        );
        expect(worst, lessThanOrEqualTo(2));
      });
    }
  }
}

Future<TextLayout> _layout(String asset, String text, double size) async {
  final bytes = (await rootBundle.load(asset)).buffer.asUint8List();
  final fonts = FontCollection()..add(bytes);
  return TextLayout(fonts, [
    StyledText(text, TextRunStyle(size: size, color: 0xffffffff)),
  ]);
}

// Renders [layout] white on transparent at one pixel per layer unit and
// returns its RGBA pixels and size.
Future<(Uint8List, int, int)> _render(
  TextLayout layout,
  TextLane lane,
  List<double> m, {
  bool msaa = true,
}) async {
  // Size the image to the glyphs' ink, which can reach past the layout box,
  // and move it inside with a margin, so nothing is clipped.
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final outline in layout.outlines()) {
    if (outline.isEmpty) continue;
    final b = outline.controlBounds;
    for (final (x, y) in [
      (b.left, b.bottom),
      (b.right, b.bottom),
      (b.left, b.top),
      (b.right, b.top),
    ]) {
      final px = m[0] * x + m[2] * y + m[4], py = m[1] * x + m[3] * y + m[5];
      minX = math.min(minX, px);
      minY = math.min(minY, py);
      maxX = math.max(maxX, px);
      maxY = math.max(maxY, py);
    }
  }
  m[4] += 6 - minX.floorToDouble();
  m[5] += 6 - minY.floorToDouble();
  final w = (maxX - minX).ceil() + 12, h = (maxY - minY).ceil() + 12;
  // Exact-area coverage, which the references compute, so no text gamma.
  _list
    ..reset()
    ..devicePixelRatio = 1
    ..textContrast = 0
    ..textGamma = 1
    ..transform(m[0], m[1], m[2], m[3], m[4], m[5])
    ..drawText(layout, lane: lane);
  final recorder = ui.PictureRecorder();
  (msaa ? _renderer : _singleSample).render(
    _list.records,
    ui.Canvas(recorder),
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    pixelRatio: 1,
  );
  final image = await recorder.endRecording().toImage(w, h);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return (bytes!.buffer.asUint8List(), w, h);
}

// The curve lane's coverage by its CPU mirror, glyph by glyph, source over.
Float32List _mirror(TextLayout layout, List<double> m, int width, int height) {
  final out = Float32List(width * height);
  for (final run in layout.runs) {
    final s = run.scale;
    final a00 = m[0] * s, a10 = m[1] * s, a01 = -m[2] * s, a11 = -m[3] * s;
    final det = a00 * a11 - a01 * a10;
    final i00 = a11 / det, i01 = -a01 / det, i10 = -a10 / det, i11 = a00 / det;
    final boxX = math.sqrt(i00 * i00 + i01 * i01);
    final boxY = math.sqrt(i10 * i10 + i11 * i11);
    for (var g = 0; g < run.length; g++) {
      final encoded = encodeGlyphCurves(
        run.face.outline(run.glyphs[g]),
        unitsPerEm: run.face.unitsPerEm,
      );
      if (encoded == null) continue;
      final px = run.positions[g * 2], py = run.positions[g * 2 + 1];
      final ox = m[0] * px + m[2] * py + m[4];
      final oy = m[1] * px + m[3] * py + m[5];
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final dx = x + 0.5 - ox, dy = y + 0.5 - oy;
          final fx = i00 * dx + i01 * dy, fy = i10 * dx + i11 * dy;
          if (fx < encoded.xMin - 2 * boxX || fx > encoded.xMax + 2 * boxX) {
            continue;
          }
          if (fy < encoded.yMin - 2 * boxY || fy > encoded.yMax + 2 * boxY) {
            continue;
          }
          final c = areaCoverage(encoded.texels, fx, fy, boxX, boxY);
          final p = y * width + x;
          out[p] = out[p] + c * (1 - out[p]);
        }
      }
    }
  }
  return out;
}

// Exact-area coverage of each glyph, placed as drawText places it (snapped
// to the atlas grid when [snapped]), source over.
Float32List _exact(
  TextLayout layout,
  List<double> m,
  int width,
  int height, {
  required bool snapped,
}) {
  final out = Float32List(width * height);
  for (final run in layout.runs) {
    for (var i = 0; i < run.length; i++) {
      final px = run.positions[i * 2], py = run.positions[i * 2 + 1];
      final ox = m[0] * px + m[2] * py + m[4];
      final oy = m[1] * px + m[3] * py + m[5];
      final outline = run.face.outline(run.glyphs[i]);
      GlyphOutline placed;
      if (snapped) {
        var ix = ox.floor();
        var phase = ((ox - ix) * kAtlasPhases).floor();
        if (phase >= kAtlasPhases) {
          ix++;
          phase = 0;
        }
        final s =
            ((run.style.size * m[0] * 4).round() / 4) / run.face.unitsPerEm;
        placed = outline.transformed(
          s,
          0,
          0,
          s,
          ix + phase / kAtlasPhases,
          -oy.roundToDouble(),
        );
      } else {
        final s = run.scale;
        placed = outline.transformed(
          m[0] * s,
          -m[1] * s,
          -m[2] * s,
          m[3] * s,
          ox,
          -oy,
        );
      }
      final raster = CoverageRaster(width, height, tolerance: 0.002);
      placed.replay(raster);
      final coverage = raster.coverage();
      for (var p = 0; p < out.length; p++) {
        out[p] = out[p] + coverage[p] * (1 - out[p]);
      }
    }
  }
  return out;
}
