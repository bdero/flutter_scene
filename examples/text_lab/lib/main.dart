// Dev lab for flutter_scene's text lanes. Renders text through each lane
// offscreen, compares every pixel's coverage with an exact-area CPU
// reference (CoverageRaster with fine flattening), prints one TEXT_LAB line
// per check and a TEXT_LAB_JSON summary, writes the images to the temporary
// directory, and exits unless started with --dart-define=TEXT_LAB_STAY=true.
//
// Fonts are read from disk (the app is not sandboxed): Roboto from the
// Flutter SDK cache and Georgia and SF from macOS, or a comma-separated
// TEXT_LAB_FONTS list.
//
//   flutter run -d macos --enable-flutter-gpu

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart' show Scene;
import 'package:flutter_scene/src/canvas/canvas_renderer.dart';
import 'package:flutter_scene/src/canvas/draw_list_2d.dart';
import 'package:flutter_scene/src/text/area_coverage.dart';
import 'package:flutter_scene/src/text/glyph_atlas.dart';
import 'package:flutter_scene/src/text/glyph_curves.dart';
import 'package:flutter_scene/src/text/glyph_raster.dart';
import 'package:scene_text/scene_text.dart';

import 'demo.dart';

const bool _stay = bool.fromEnvironment('TEXT_LAB_STAY');
const bool _demo = bool.fromEnvironment('TEXT_LAB_DEMO');
const bool _capture = bool.fromEnvironment('TEXT_LAB_CAPTURE');
const bool _gamma = bool.fromEnvironment('TEXT_LAB_GAMMA');
const String _fontList = String.fromEnvironment('TEXT_LAB_FONTS');

const String _sample = 'Hamburgefonstiv Quartz & jumps 0123456789';

final DrawList2D _list = DrawList2D();
final CanvasRenderer _renderer = CanvasRenderer();

List<String> _fontPaths() {
  if (_fontList.isNotEmpty) return _fontList.split(',');
  final home = Platform.environment['HOME'] ?? '';
  return [
    '$home/projects/flutter/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    '/System/Library/Fonts/Supplemental/Georgia.ttf',
    '/System/Library/Fonts/SFNS.ttf',
  ].where((p) => File(p).existsSync()).toList();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Scene.initializeStaticResources();
  if (_demo) {
    await _runDemo();
    return;
  }
  if (_gamma) {
    await _gammaTuning();
    exit(0);
  }
  final results = <Map<String, Object>>[];
  _routingCheck();
  await _evictionCheck();
  for (final path in _fontPaths()) {
    final fonts = FontCollection()..add(File(path).readAsBytesSync());
    final name = path.split('/').last.split('.').first;
    results.addAll(await _checks(name, fonts));
  }
  debugPrint('TEXT_LAB_JSON ${jsonEncode(results)}');
  if (!_stay) exit(0);
  runApp(const SizedBox());
}

/// The affine transforms the curve lane is checked under, as (a, b, c, d,
/// tx, ty) mapping (x, y) to (a x + c y + tx, b x + d y + ty).
const Map<String, List<double>> _transforms = {
  'offset': [1, 0, 0, 1, 3.3, 2.7],
  'rotated': [0.955336, 0.295520, -0.295520, 0.955336, 40.2, 5.1],
  'stretched': [1.7, 0, 0, 0.8, 1.5, 3.25],
  'skewed': [1, 0.1, 0.35, 1, 2.2, 1.6],
};

Future<List<Map<String, Object>>> _checks(
  String font,
  FontCollection fonts,
) async {
  final out = <Map<String, Object>>[];
  for (final size in [9.0, 12.0, 16.0, 24.0, 48.0, 96.0]) {
    final layout = TextLayout(fonts, [
      StyledText(_sample, TextRunStyle(size: size, color: 0xffffffff)),
    ]);
    for (final entry in _transforms.entries) {
      out.add(
        await _check(
          '$font ${size.toInt()}px curves ${entry.key}',
          layout,
          TextLane.curves,
          entry.value,
        ),
      );
    }
    if (size <= 24) {
      out.add(
        await _check(
          '$font ${size.toInt()}px atlas',
          layout,
          TextLane.atlas,
          const [1, 0, 0, 1, 3.3, 2.7],
        ),
      );
    }
  }
  return out;
}

Future<Map<String, Object>> _check(
  String name,
  TextLayout layout,
  TextLane lane,
  List<double> m,
) async {
  // The transformed layout's bounds, padded, at one pixel per layer unit.
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final corner in [
    (0.0, 0.0),
    (layout.width, 0.0),
    (0.0, layout.height),
    (layout.width, layout.height),
  ]) {
    final x = m[0] * corner.$1 + m[2] * corner.$2 + m[4];
    final y = m[1] * corner.$1 + m[3] * corner.$2 + m[5];
    minX = math.min(minX, x);
    minY = math.min(minY, y);
    maxX = math.max(maxX, x);
    maxY = math.max(maxY, y);
  }
  final width = (maxX + 8).ceil(), height = (maxY + 8).ceil();

  final watch = Stopwatch()..start();
  // Exact-area coverage, which the references compute, so no text gamma.
  _list
    ..reset()
    ..devicePixelRatio = 1
    ..textContrast = 0
    ..textGamma = 1
    ..transform(m[0], m[1], m[2], m[3], m[4], m[5])
    ..drawText(layout, lane: lane);
  final recordMicros = watch.elapsedMicroseconds;
  final recorder = ui.PictureRecorder();
  _renderer.render(
    _list.records,
    ui.Canvas(recorder),
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    pixelRatio: 1,
  );
  final image = await recorder.endRecording().toImage(width, height);
  final bytes = (await image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  ))!.buffer.asUint8List();
  image.dispose();

  final reference = _reference(layout, lane, m, width, height);
  var maxDiff = 0, sum = 0, over2 = 0, inked = 0;
  final diff = Uint8List(width * height * 4);
  for (var p = 0; p < width * height; p++) {
    final expected = (reference[p] * 255).round();
    final actual = bytes[p * 4 + 3];
    final d = (expected - actual).abs();
    maxDiff = math.max(maxDiff, d);
    sum += d;
    if (d > 2) over2++;
    if (expected > 0 || actual > 0) inked++;
    diff[p * 4] = actual;
    diff[p * 4 + 1] = math.min(255, d * 16);
    diff[p * 4 + 2] = expected;
    diff[p * 4 + 3] = 255;
  }
  final mean = inked == 0 ? 0.0 : sum / inked;
  // The GPU against the shader's CPU mirror, which separates shader and
  // pipeline faults from the method's own error.
  var mirrorMax = -1;
  var mirrorMean = 0.0;
  if (lane == TextLane.curves) {
    final mirror = _mirror(layout, m, width, height);
    mirrorMax = 0;
    for (var p = 0; p < width * height; p++) {
      mirrorMax = math.max(
        mirrorMax,
        ((mirror[p] * 255).round() - bytes[p * 4 + 3]).abs(),
      );
      mirrorMean += (mirror[p] - reference[p]).abs() * 255;
    }
    mirrorMean /= math.max(inked, 1);
  }
  debugPrint(
    'TEXT_LAB check $name max=$maxDiff mean_inked=${mean.toStringAsFixed(3)} '
    'over2=$over2 of $inked inked, gpu_vs_mirror=$mirrorMax, '
    'mirror_mean=${mirrorMean.toStringAsFixed(3)}, '
    'record ${recordMicros}us, '
    'atlas pages ${GlyphAtlas.instance.pages.length}',
  );
  final dir = Directory('${Directory.systemTemp.path}/text_lab')
    ..createSync(recursive: true);
  final file = '${dir.path}/${name.replaceAll(' ', '_')}.png';
  final diffImage = await _decode(diff, width, height);
  final png = await diffImage.toByteData(format: ui.ImageByteFormat.png);
  diffImage.dispose();
  File(file).writeAsBytesSync(png!.buffer.asUint8List());
  return {
    'name': name,
    'max': maxDiff,
    'mean_inked': mean,
    'over2': over2,
    'inked': inked,
  };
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

// Exact-area coverage of each glyph placed as the lane places it,
// composited source-over glyph by glyph as the GPU blends them (two glyphs
// partly covering one pixel blend to a + b - ab, not their union a + b).
Float32List _reference(
  TextLayout layout,
  TextLane lane,
  List<double> m,
  int width,
  int height,
) {
  final out = Float32List(width * height);
  for (final run in layout.runs) {
    for (var i = 0; i < run.length; i++) {
      final px = run.positions[i * 2], py = run.positions[i * 2 + 1];
      final ox = m[0] * px + m[2] * py + m[4];
      final oy = m[1] * px + m[3] * py + m[5];
      final outline = run.face.outline(run.glyphs[i]);
      GlyphOutline placed;
      if (lane == TextLane.atlas) {
        // The atlas snaps the origin to a pixel row and a quarter pixel, and
        // sizes to a quarter pixel per em.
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
        // The raster flips y, so feed it pixel y negated.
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

// The curve lane's coverage computed on the CPU by its shader mirror,
// composited source-over glyph by glyph.
Float32List _mirror(TextLayout layout, List<double> m, int width, int height) {
  final out = Float32List(width * height);
  for (final run in layout.runs) {
    final s = run.scale;
    // Font units to pixels, as drawText records them.
    final a00 = m[0] * s, a10 = m[1] * s, a01 = -m[2] * s, a11 = -m[3] * s;
    final det = a00 * a11 - a01 * a10;
    final i00 = a11 / det, i01 = -a01 / det, i10 = -a10 / det, i11 = a00 / det;
    final box = (
      math.sqrt(i00 * i00 + i01 * i01),
      math.sqrt(i10 * i10 + i11 * i11),
    );
    for (var i = 0; i < run.length; i++) {
      final encoded = encodeGlyphCurves(
        run.face.outline(run.glyphs[i]),
        unitsPerEm: run.face.unitsPerEm,
      );
      if (encoded == null) continue;
      final px = run.positions[i * 2], py = run.positions[i * 2 + 1];
      final ox = m[0] * px + m[2] * py + m[4];
      final oy = m[1] * px + m[3] * py + m[5];
      var x0 = double.infinity, y0 = double.infinity;
      var x1 = double.negativeInfinity, y1 = double.negativeInfinity;
      for (final (ex, ey) in [
        (encoded.xMin, encoded.yMin),
        (encoded.xMax, encoded.yMin),
        (encoded.xMin, encoded.yMax),
        (encoded.xMax, encoded.yMax),
      ]) {
        final x = ox + a00 * ex + a01 * ey, y = oy + a10 * ex + a11 * ey;
        x0 = math.min(x0, x);
        y0 = math.min(y0, y);
        x1 = math.max(x1, x);
        y1 = math.max(y1, y);
      }
      for (
        var y = math.max(0, y0.floor() - 1);
        y < math.min(height, y1.ceil() + 1);
        y++
      ) {
        for (
          var x = math.max(0, x0.floor() - 1);
          x < math.min(width, x1.ceil() + 1);
          x++
        ) {
          final dx = x + 0.5 - ox, dy = y + 0.5 - oy;
          final c = areaCoverage(
            encoded.texels,
            i00 * dx + i01 * dy,
            i10 * dx + i11 * dy,
            box.$1,
            box.$2,
          );
          final p = y * width + x;
          out[p] = out[p] + c * (1 - out[p]);
        }
      }
    }
  }
  return out;
}

// The demo draws Roboto through Scene text and, registered with Flutter
// from the same bytes, through Flutter's Paragraph.
Future<void> _runDemo() async {
  final dir =
      '${Platform.environment['HOME']}/projects/flutter/flutter/bin/cache/artifacts/material_fonts';
  final regular = File('$dir/Roboto-Regular.ttf').readAsBytesSync();
  final bold = File('$dir/Roboto-Bold.ttf').readAsBytesSync();
  final fonts = FontCollection()
    ..add(regular, family: 'Roboto')
    ..add(bold, family: 'Roboto', fallback: false);
  await ui.loadFontFromList(regular, fontFamily: 'LabRoboto');
  if (_capture) {
    final out = Directory('${Directory.systemTemp.path}/text_lab_demo')
      ..createSync(recursive: true);
    await captureDemo(
      fonts: fonts,
      flutterFamily: 'LabRoboto',
      boldFamily: 'Roboto',
      dir: out.path,
    );
    exit(0);
  }
  runApp(
    WidgetsApp(
      color: const Color(0xff07080c),
      builder: (context, _) => TextDemo(
        fonts: fonts,
        flutterFamily: 'LabRoboto',
        boldFamily: 'Roboto',
      ),
    ),
  );
}

// A small run and a large one in one layout take different lanes once the
// scale has settled, and both take curves while it animates.
void _routingCheck() {
  final path = _fontPaths().first;
  final fonts = FontCollection()..add(File(path).readAsBytesSync());
  final layout = TextLayout(fonts, [
    const StyledText('small ', TextRunStyle(size: 12)),
    const StyledText('LARGE', TextRunStyle(size: 60)),
  ]);
  final lanes = <String>[];
  void draw(double scale) {
    _list
      ..reset()
      ..devicePixelRatio = 1
      ..scale(scale)
      ..drawText(layout);
    lanes.add(
      '${_list.routedLane(layout, 0)!.name}/${_list.routedLane(layout, 1)!.name}',
    );
  }

  for (var i = 0; i < 10; i++) {
    draw(1);
  }
  final settled = lanes.last;
  lanes.clear();
  for (var i = 0; i < 10; i++) {
    draw(1 + i * 0.05);
  }
  final animating = lanes.toSet().join(',');
  debugPrint(
    'TEXT_LAB routing settled=$settled animating=$animating '
    '(expect atlas/curves then curves/curves)',
  );
}

// Total ink of text against its background: the summed difference in
// luminance from the background, over every pixel.
double _ink(Uint8List rgba, double background) {
  var sum = 0.0;
  for (var p = 0; p < rgba.length; p += 4) {
    final l =
        (0.2126 * rgba[p] + 0.7152 * rgba[p + 1] + 0.0722 * rgba[p + 2]) / 255;
    sum += (l - background).abs();
  }
  return sum;
}

Future<Uint8List> _pixels(void Function(ui.Canvas) draw, int w, int h) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final image = await recorder.endRecording().toImage(w, h);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

// Compares the atlas lane's ink with Flutter's own text from the same font
// bytes, white on black and black on white, across contrast and gamma, and
// prints each pair's ratio, so the defaults can match the platform's look.
Future<void> _gammaTuning() async {
  final dir =
      '${Platform.environment['HOME']}/projects/flutter/flutter/bin/cache/artifacts/material_fonts';
  final bytes = File('$dir/Roboto-Regular.ttf').readAsBytesSync();
  await ui.loadFontFromList(bytes, fontFamily: 'GammaRoboto');
  final fonts = FontCollection()..add(bytes);
  const text = 'Sphinx of black quartz, judge my vow. 0123456789';
  const w = 420, h = 40;
  final results = <String, double>{};
  for (final size in [11.0, 13.0, 16.0]) {
    for (final light in [true, false]) {
      final fg = light ? 0xffffffff : 0xff000000;
      final bg = light ? 0xff000000 : 0xffffffff;
      final background = light ? 0.0 : 1.0;
      final paragraph =
          (ui.ParagraphBuilder(
                  ui.ParagraphStyle(fontFamily: 'GammaRoboto', fontSize: size),
                )
                ..pushStyle(ui.TextStyle(color: ui.Color(fg)))
                ..addText(text))
              .build()
            ..layout(const ui.ParagraphConstraints(width: 1000));
      final reference = _ink(
        await _pixels(
          (c) {
            c.drawColor(ui.Color(bg), ui.BlendMode.src);
            c.drawParagraph(paragraph, const ui.Offset(4, 4));
          },
          w,
          h,
        ),
        background,
      );
      final layout = TextLayout(fonts, [
        StyledText(text, TextRunStyle(size: size, color: fg)),
      ]);
      for (final contrast in [0.0, 0.3, 0.6, 1.0, 1.5]) {
        for (final gamma in [1.0, 1.4, 1.8, 2.2, 2.6, 3.0]) {
          final ink = _ink(
            await _pixels(
              (c) {
                c.drawColor(ui.Color(bg), ui.BlendMode.src);
                _list
                  ..reset()
                  ..devicePixelRatio = 1
                  ..textContrast = contrast
                  ..textGamma = gamma
                  ..drawText(layout, x: 4, y: 4, lane: TextLane.atlas);
                _renderer.render(
                  _list.records,
                  c,
                  const ui.Rect.fromLTWH(0, 0, w + 0.0, h + 0.0),
                  pixelRatio: 1,
                );
              },
              w,
              h,
            ),
            background,
          );
          results['${size.toInt()} ${light ? 'light' : 'dark'} c$contrast g$gamma'] =
              ink / reference;
        }
      }
    }
  }
  // The pair whose worst ratio is nearest one across every case.
  final pairs = <String, double>{};
  results.forEach((key, ratio) {
    final pair = key.split(' ').skip(2).join(' ');
    final error = (math.log(ratio)).abs();
    pairs[pair] = math.max(pairs[pair] ?? 0, error);
  });
  final ranked = pairs.entries.toList()
    ..sort((a, b) => a.value.compareTo(b.value));
  for (final entry in ranked.take(8)) {
    final cases = results.entries
        .where((e) => e.key.endsWith(entry.key))
        .map(
          (e) =>
              '${e.key.split(' ').take(2).join(' ')}=${e.value.toStringAsFixed(3)}',
        )
        .join(' ');
    debugPrint(
      'TEXT_LAB gamma ${entry.key} worst=${math.exp(entry.value).toStringAsFixed(3)}x $cases',
    );
  }
  final identity = results.entries
      .where((e) => e.key.endsWith('c0.0 g1.0'))
      .map(
        (e) =>
            '${e.key.split(' ').take(2).join(' ')}=${e.value.toStringAsFixed(3)}',
      )
      .join(' ');
  debugPrint('TEXT_LAB gamma identity $identity');
}

// With the atlas capped at one page, many sizes over many frames must reuse
// pages rather than grow without bound (pages drawn from within the last
// three frames are not reused, so a few exist), and later checks must still
// draw correctly.
Future<void> _evictionCheck() async {
  final fonts = FontCollection()
    ..add(File(_fontPaths().first).readAsBytesSync());
  GlyphAtlas.maxPages = 1;
  for (var size = 10.0; size < 80; size += 0.5) {
    final layout = TextLayout(fonts, [
      StyledText(
        'The quick brown fox jumps over the lazy dog',
        TextRunStyle(size: size),
      ),
    ]);
    _list
      ..reset()
      ..devicePixelRatio = 1
      ..drawText(layout, lane: TextLane.atlas);
    final recorder = ui.PictureRecorder();
    _renderer.render(
      _list.records,
      ui.Canvas(recorder),
      const ui.Rect.fromLTWH(0, 0, 400, 60),
      pixelRatio: 1,
    );
    recorder.endRecording().dispose();
  }
  debugPrint(
    'TEXT_LAB eviction pages=${GlyphAtlas.instance.pages.length} '
    'evictions=${GlyphAtlas.instance.evictions} (expect evictions > 0 and '
    'at most 4 pages, since pages drawn from within 3 frames are not reused)',
  );
  GlyphAtlas.maxPages = 4;
}
