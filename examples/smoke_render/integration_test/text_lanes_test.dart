// Proves the text lanes draw what their CPU references compute, on whatever
// backend runs it: the curve lane against its shader's CPU mirror (and, where
// the footprint is aligned to the font, against exact area), and the atlas
// lane against an exact-area raster placed with the same pixel snapping, and
// every COLR color glyph of the fonts under assets/fonts/color/ against the
// color shader's CPU mirror. The fonts are the synthetic ones scene_text
// tests with; another COLR font dropped into assets/fonts/color/ is checked
// too, drawing the text of a .txt file of the same name beside it when there
// is one (emoji sequences, say) instead of every color glyph in its cmap.
//
// Not part of the smoke matrix. Run on macOS:
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/text_lanes_test.dart \
//     -d macos --enable-impeller --enable-flutter-gpu
//
// The web, Android and Linux lanes take the same target with the device and
// flags notes/ci/local_smoke_render_matrix.md gives for smoke_test.dart.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugPrint, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/canvas_renderer.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/draw_list_2d.dart';
import 'package:flutter_scene/scene.dart' show Scene;
// ignore: implementation_imports
import 'package:scene_world_3d/src/text/area_coverage.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/text/bitmap_glyphs.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/text/color_coverage.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/text/color_glyphs.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/text/glyph_atlas.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/text/glyph_curves.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/text/glyph_raster.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:scene_text/scene_text.dart';
// ignore: implementation_imports
import 'package:flutter_scene/scene.dart' show RectToRect2D;
import 'package:flutter_scene/canvas.dart' show CanvasRendererRendering;

final DrawList2D _list = DrawList2D();
final CanvasRenderer _renderer = CanvasRenderer();
final CanvasRenderer _singleSample = CanvasRenderer(msaa: false);

// Runs only the tests whose names contain this, for iterating on one case:
// `--dart-define=TEXT_LANES_ONLY=skewed`.
const String _only = String.fromEnvironment('TEXT_LANES_ONLY');

void check(String name, WidgetTesterCallback body) {
  if (_only.isNotEmpty && !name.contains(_only)) return;
  testWidgets(name, body);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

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

  setUpAll(() async {
    await Scene.preload(physicalMaterials: false, canvas: true);
    await _chooseReadback();
  });

  for (final (name, asset, text) in fonts) {
    for (final size in [11.0, 24.0, 72.0]) {
      check('$name curves at $size px match the mirror', (tester) async {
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
      check('$name atlas at $size px matches exact area', (tester) async {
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

  for (final entry in {
    ...transforms,
    'skewed': const <double>[1, 0.1, 0.35, 1, 2.2, 1.6],
  }.entries) {
    check('color glyphs ${entry.key} match the mirror', (tester) async {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final listed = manifest.listAssets().toSet();
      final assets =
          listed
              .where(
                (a) =>
                    a.startsWith('assets/fonts/color/') &&
                    !a.split('/').last.startsWith('.') &&
                    !a.endsWith('.txt'),
              )
              .toList()
            ..sort();
      expect(assets, isNotEmpty);
      for (final asset in assets) {
        final sidecar = '${asset.substring(0, asset.lastIndexOf('.'))}.txt';
        final layout = await _colorLayout(
          asset,
          listed.contains(sidecar)
              ? await rootBundle.loadString(sidecar)
              : null,
        );
        if (layout == null) continue;
        final name = '${asset.split('/').last.split('.').first} ${entry.key}';
        final key = 'text_color_${name.replaceAll(' ', '_')}';
        binding.reportData ??= {};
        final check =
            await tester.runAsync(() async {
                  try {
                    return await _colorCheck(layout, List.of(entry.value));
                  } catch (e, s) {
                    // The web driver collapses exceptions, so keep it whole.
                    binding.reportData!['$key.error.txt'] = base64Encode(
                      utf8.encode('$e\n$s'),
                    );
                    rethrow;
                  }
                })
                as _ColorCheck;
        final line =
            'TEXT_LANES color $name ${check.summary} '
            'msaa=${_renderer.multisampled} backend=$_backend '
            'direct_readback=$_readsTargetDirectly';
        debugPrint(line);
        binding.reportData!['$key.png'] = base64Encode(check.png);
        binding.reportData!['$key.txt'] = base64Encode(utf8.encode(line));
        expect(check.beyond, 0, reason: line);
      }
    });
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
    _list,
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

// [sample] in the font at [asset], or every color glyph in its cmap when
// there is no sample, on one layout; null when there is nothing to draw.
Future<TextLayout?> _colorLayout(String asset, String? sample) async {
  final bytes = (await rootBundle.load(asset)).buffer.asUint8List();
  final fonts = FontCollection()..add(bytes);
  final face = fonts.faces.first;
  final text = StringBuffer(sample?.trim() ?? '');
  for (final (first, last) in const [
    (0x20, 0x7e),
    (0x2000, 0x2bff),
    (0xe000, 0xf8ff),
    (0x1f000, 0x1faff),
    (0xf0000, 0xf0fff),
  ]) {
    if (sample != null) break;
    for (var cp = first; cp <= last; cp++) {
      final glyph = face.glyphOf(cp);
      if (glyph != 0 && face.isColorGlyph(glyph)) text.writeCharCode(cp);
    }
  }
  if (text.isEmpty) return null;
  return TextLayout(fonts, [
    StyledText(text.toString(), const TextRunStyle(size: 40, color: _ink)),
  ], maxWidth: 640);
}

// Whether color checks read the canvas target itself. Drawing it into a
// picture and reading that is lossy on Apple GPUs (compressed offscreen
// targets) and on Android (a few levels on colorful pixels), but GLES
// engines before flutter/flutter#195927 read a GPU image on a thread that
// misses its latest draws, so GLES still goes through a picture.
// TODO(gles-readback): read the target directly everywhere once the
// supported floor carries flutter/flutter#195927.
bool _readsTargetDirectly = false;

// Whether the readback requantizes colors, so a color check allows four
// levels rather than two: the picture path on Android.
bool _readbackRequantizes = false;

Future<void> _chooseReadback() async {
  if (kIsWeb) return;
  switch (defaultTargetPlatform) {
    case TargetPlatform.macOS || TargetPlatform.iOS:
      _readsTargetDirectly = true;
    case TargetPlatform.android:
      final backend =
          await const MethodChannel(
            'dev.bdero.smoke_render/android_manifest',
          ).invokeMethod<String>(
            'getApplicationMetadataValue',
            'io.flutter.embedding.android.ImpellerBackend',
          );
      _readsTargetDirectly = backend == 'vulkan';
      _readbackRequantizes = !_readsTargetDirectly;
    default:
      break;
  }
}

// The backend the test runs on, as far as the build says.
final String _backend = kIsWeb
    ? (const bool.fromEnvironment('flutter_scene.webgpu') ? 'webgpu' : 'webgl2')
    : defaultTargetPlatform.name;

// The text color, which paints the foreground layers.
const int _ink = 0xff3366cc;
const Rgba _foreground = Rgba(0x33 / 255, 0x66 / 255, 0xcc / 255, 1);

final class _ColorCheck {
  _ColorCheck(this.summary, this.max, this.beyond, this.png);
  final String summary;
  final int max;
  final int beyond;

  /// GPU, mirror and their difference times 16, top to bottom, over white.
  final Uint8List png;
}

// Draws [layout]'s color glyphs under [m] and compares every channel of
// every pixel with the mirror.
Future<_ColorCheck> _colorCheck(TextLayout layout, List<double> m) async {
  // Each glyph's paint at a layer point, with the error a backend may add
  // there, and its layer bounds; then the image sized to the ink with a
  // margin.
  final placed =
      <
        (
          (Rgba, double) Function(double, double),
          (double, double, double, double),
        )
      >[];
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  void place(
    (Rgba, double) Function(double, double) at,
    List<(double, double)> corners,
  ) {
    var x0 = double.infinity, y0 = double.infinity;
    var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
    for (final (x, y) in corners) {
      x0 = math.min(x0, x);
      y0 = math.min(y0, y);
      x1 = math.max(x1, x);
      y1 = math.max(y1, y);
    }
    minX = math.min(minX, x0);
    minY = math.min(minY, y0);
    maxX = math.max(maxX, x1);
    maxY = math.max(maxY, y1);
    placed.add((at, (x0, y0, x1, y1)));
  }

  for (final run in layout.runs) {
    final s = run.scale;
    final a00 = m[0] * s, a10 = m[1] * s, a01 = -m[2] * s, a11 = -m[3] * s;
    final det = a00 * a11 - a01 * a10;
    final i00 = a11 / det, i01 = -a01 / det, i10 = -a10 / det, i11 = a00 / det;
    final boxW = math.sqrt(i00 * i00 + i01 * i01);
    final boxH = math.sqrt(i10 * i10 + i11 * i11);
    // The device pixels per em a bitmap is chosen for, as drawText does.
    final ppem =
        run.style.size *
        math.max(
          math.sqrt(m[0] * m[0] + m[1] * m[1]),
          math.sqrt(m[2] * m[2] + m[3] * m[3]),
        );
    for (var i = 0; i < run.length; i++) {
      final px = run.positions[i * 2], py = run.positions[i * 2 + 1];
      final ox = m[0] * px + m[2] * py, oy = m[1] * px + m[3] * py;
      (double, double) layer(double fx, double fy) =>
          (ox + a00 * fx + a01 * fy, oy + a10 * fx + a11 * fy);
      final program = encodeColorGlyph(run.face, run.glyphs[i]);
      if (program != null) {
        if (program.isEmpty) continue;
        place(
          (x, y) => (
            colorCoverage(
              program.texels,
              i00 * (x - ox) + i01 * (y - oy),
              i10 * (x - ox) + i11 * (y - oy),
              boxW,
              boxH,
              _foreground,
            ),
            0,
          ),
          [
            layer(program.xMin, program.yMin),
            layer(program.xMax, program.yMin),
            layer(program.xMin, program.yMax),
            layer(program.xMax, program.yMax),
          ],
        );
        continue;
      }
      final image = bitmapImageOf(run.face, run.glyphs[i], ppem);
      final pixels = image?.decode();
      if (image == null || pixels == null) continue;
      final level = bitmapLevelFor(image, run.face.unitsPerEm, ppem);
      final (w, h, rgba) = bitmapLevel(pixels, level);
      final e = image.extents;
      // The quad over the image's box, and its inverse.
      final (qx, qy) = layer(e.xBearing, e.yBearing);
      final exX = a00 * e.width, exY = a10 * e.width;
      final eyX = a01 * e.height, eyY = a11 * e.height;
      final qd = exX * eyY - eyX * exY;
      double texel(int x, int y, int c) => x < 0 || y < 0 || x >= w || y >= h
          ? 0
          : rgba[(y * w + x) * 4 + c] / 255;
      place(
        (x, y) {
          final dx = x - qx, dy = y - qy;
          final u = (eyY * dx - eyX * dy) / qd;
          final v = (exX * dy - exY * dx) / qd;
          // The quad shades pixels whose centers it covers.
          if (u < 0 || u > 1 || v < 0 || v > 1) return (Rgba.transparent, 0);
          // Bilinear at texel coordinates (tx, ty), channel c.
          double bilinear(double tx, double ty, int c) {
            final x0 = tx.floor(), y0 = ty.floor();
            final fx = tx - x0, fy = ty - y0;
            return (texel(x0, y0, c) * (1 - fx) + texel(x0 + 1, y0, c) * fx) *
                    (1 - fy) +
                (texel(x0, y0 + 1, c) * (1 - fx) +
                        texel(x0 + 1, y0 + 1, c) * fx) *
                    fy;
          }

          final tx = u * w - 0.5, ty = v * h - 0.5;
          final color = Rgba(
            bilinear(tx, ty, 0),
            bilinear(tx, ty, 1),
            bilinear(tx, ty, 2),
            bilinear(tx, ty, 3),
          );
          // Vulkan lets a backend place a bilinear sample to a sixteenth of
          // a texel (subTexelPrecisionBits of four), so the allowance is how
          // far the color moves within that; SwiftShader takes it.
          var allowed = 0.0;
          for (final (dx, dy) in const [
            (-1, -1),
            (0, -1),
            (1, -1),
            (-1, 0),
            (1, 0),
            (-1, 1),
            (0, 1),
            (1, 1),
          ]) {
            for (var c = 0; c < 4; c++) {
              final moved = bilinear(tx + dx / 16, ty + dy / 16, c);
              final base = [color.r, color.g, color.b, color.a][c];
              allowed = math.max(allowed, (moved - base).abs());
            }
          }
          return (color, allowed);
        },
        [
          (qx, qy),
          (qx + exX, qy + exY),
          (qx + eyX, qy + eyY),
          (qx + exX + eyX, qy + exY + eyY),
        ],
      );
    }
  }
  final shiftX = m[4] + 6 - (minX + m[4]).floorToDouble();
  final shiftY = m[5] + 6 - (minY + m[5]).floorToDouble();
  final width = (maxX - minX).ceil() + 12, height = (maxY - minY).ceil() + 12;
  _list
    ..reset()
    ..devicePixelRatio = 1
    ..transform(m[0], m[1], m[2], m[3], shiftX, shiftY)
    ..drawText(layout);
  final watch = Stopwatch()..start();
  final bytes = await _renderTarget(_renderer, width, height);
  final renderMs = watch.elapsedMilliseconds;
  // The same draw single sampled, which separates the paint math from how a
  // backend shades multisampled pixels.
  final single = await _renderTarget(_singleSample, width, height);

  // The mirror, glyph by glyph, composited source over as the GPU blends.
  final mirror = Float64List(width * height * 4);
  // The error each pixel may carry from how its backend filters.
  final slack = Float64List(width * height);
  for (final (at, bounds) in placed) {
    final yEnd = math.min(height, (bounds.$4 + shiftY).ceil() + 1);
    final xEnd = math.min(width, (bounds.$3 + shiftX).ceil() + 1);
    for (var y = math.max(0, (bounds.$2 + shiftY).floor() - 1); y < yEnd; y++) {
      for (
        var x = math.max(0, (bounds.$1 + shiftX).floor() - 1);
        x < xEnd;
        x++
      ) {
        final (c, allowed) = at(x + 0.5 - shiftX, y + 0.5 - shiftY);
        slack[y * width + x] = math.max(slack[y * width + x], allowed);
        final p = (y * width + x) * 4;
        final k = 1 - c.a;
        mirror[p] = c.r + mirror[p] * k;
        mirror[p + 1] = c.g + mirror[p + 1] * k;
        mirror[p + 2] = c.b + mirror[p + 2] * k;
        mirror[p + 3] = c.a + mirror[p + 3] * k;
      }
    }
  }
  // The mirror at one point, every glyph composited.
  Rgba mirrorAt(double x, double y) {
    var color = Rgba.transparent;
    for (final (at, _) in placed) {
      final (c, _) = at(x - shiftX, y - shiftY);
      color = c + color * (1 - c.a);
    }
    return color;
  }

  int differenceFrom(Uint8List gpu, List<double> rgba, int p) {
    var pixel = 0;
    for (var k = 0; k < 4; k++) {
      pixel = math.max(pixel, ((rgba[k] * 255).round() - gpu[p * 4 + k]).abs());
    }
    return pixel;
  }

  // A pixel centered on a color discontinuity (a repeating gradient's seam)
  // falls either side of it in single and double precision; one that
  // matches once nudged a thousandth of a pixel is counted as a seam.
  // Two levels of rounding, or four through a readback that requantizes.
  final tolerance = _readbackRequantizes ? 4 : 2;
  ({int max, int beyond, int seams, int worst}) compare(Uint8List gpu) {
    var maxDiff = 0, beyond = 0, seams = 0, worstPixel = 0, worstExcess = 0;
    for (var p = 0; p < width * height; p++) {
      final pixel = differenceFrom(
        gpu,
        Float64List.sublistView(mirror, p * 4, p * 4 + 4),
        p,
      );
      if (pixel <= tolerance + (slack[p] * 255).floor()) {
        maxDiff = math.max(maxDiff, pixel);
        continue;
      }
      final x = p % width + 0.5, y = p ~/ width + 0.5;
      var seam = false;
      for (final (jx, jy) in const [
        (-1e-3, 0.0),
        (1e-3, 0.0),
        (0.0, -1e-3),
        (0.0, 1e-3),
      ]) {
        final c = mirrorAt(x + jx, y + jy);
        if (differenceFrom(gpu, [c.r, c.g, c.b, c.a], p) <= 2) seam = true;
      }
      if (seam) {
        seams++;
        continue;
      }
      beyond++;
      maxDiff = math.max(maxDiff, pixel);
      final excess = pixel - tolerance - (slack[p] * 255).floor();
      if (excess > worstExcess) {
        worstExcess = excess;
        worstPixel = p;
      }
    }
    return (max: maxDiff, beyond: beyond, seams: seams, worst: worstPixel);
  }

  final msaa = compare(bytes);
  final singleResult = compare(single);
  final maxDiff = msaa.max, beyond = msaa.beyond, seams = msaa.seams;
  final worstPixel = msaa.worst;
  var inked = 0;
  var sum = 0.0;
  for (var p = 0; p < width * height; p++) {
    for (var k = 0; k < 4; k++) {
      sum += ((mirror[p * 4 + k] * 255).round() - bytes[p * 4 + k]).abs();
    }
    if (bytes[p * 4 + 3] > 0 || mirror[p * 4 + 3] > 0) inked++;
  }
  final mean = inked == 0 ? 0.0 : sum / (inked * 4);

  final n = width * height;
  final panels = Uint8List(n * 3 * 4);
  for (var p = 0; p < n; p++) {
    for (var k = 0; k < 3; k++) {
      panels[p * 4 + k] = 255 - bytes[p * 4 + 3] + bytes[p * 4 + k];
      final mv = ((mirror[p * 4 + k] + 1 - mirror[p * 4 + 3]) * 255).round();
      panels[(n + p) * 4 + k] = mv.clamp(0, 255);
      final d = ((mirror[p * 4 + k] * 255).round() - bytes[p * 4 + k]).abs();
      panels[(2 * n + p) * 4 + k] = (255 - d * 16).clamp(0, 255);
    }
    for (var panel = 0; panel < 3; panel++) {
      panels[(panel * n + p) * 4 + 3] = 255;
    }
  }
  final image = await _decode(panels, width, height * 3);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final worst = beyond == 0
      ? ''
      : ' worst at ${worstPixel % width},${worstPixel ~/ width} gpu '
            '${bytes.sublist(worstPixel * 4, worstPixel * 4 + 4)} mirror '
            '${[for (var k = 0; k < 4; k++) (mirror[worstPixel * 4 + k] * 255).round()]} '
            'allowed ${tolerance + (slack[worstPixel] * 255).floor()}';
  return _ColorCheck(
    'glyphs=${placed.length} ${width}x$height render ${renderMs}ms '
    'gpu_vs_mirror max=$maxDiff '
    'mean_inked=${mean.toStringAsFixed(3)} beyond_tolerance=$beyond seams=$seams '
    'of $inked inked$worst single_sample max=${singleResult.max} '
    'beyond_tolerance=${singleResult.beyond}',
    maxDiff,
    beyond,
    png!.buffer.asUint8List(),
  );
}

// Renders [_list] through [renderer] into a target [width] by [height] and
// reads it back, from the target itself where [_readsTargetDirectly] and
// otherwise through a picture.
Future<Uint8List> _renderTarget(
  CanvasRenderer renderer,
  int width,
  int height,
) async {
  final area = ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  if (_readsTargetDirectly) {
    // ignore: invalid_use_of_internal_member
    renderer.beginFrame();
    // ignore: invalid_use_of_internal_member
    final segment = renderer.renderSegment(
      // ignore: invalid_use_of_internal_member
      _list.records,
      area.toRect2D(),
      pixelRatio: 1,
    );
    // ignore: invalid_use_of_internal_member
    renderer.endFrame();
    final data = await (segment!.image as ui.Image).toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    return data!.buffer.asUint8List();
  }
  final recorder = ui.PictureRecorder();
  renderer.render(_list, ui.Canvas(recorder), area, pixelRatio: 1);
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<ui.Image> _decode(Uint8List bytes, int width, int height) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    bytes,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}
