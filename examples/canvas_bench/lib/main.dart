// 2D canvas benchmark. Draws thousands of rotating sprites from one atlas
// four ways and prints UI and raster frame times for each:
//
// - canvas_rect: save, transform, drawImageRect, restore per sprite, the way
//   a sprite drawn on its own renders.
// - canvas_atlas: one drawRawAtlas for all sprites, the way a sprite batch
//   renders.
// - scene_rect: the same per-sprite calls on a DrawList2D.
// - scene_atlas: one DrawList2D.drawAtlas for all sprites.
// - adapter_rect: canvas_rect's unchanged calls through a SceneCanvas.
// - canvas_mixed and adapter_mixed: canvas_rect plus a text label every 1000
//   sprites, directly and through a SceneCanvas.
//
// Before benchmarking it renders fixed scenes through Flutter's canvas and
// through Scene's renderer (DrawList2D, SceneCanvas, and a 3D scene drawn
// into a SceneCanvas) and prints how far the images differ.
//
// Run in profile mode for representative numbers:
//   flutter run -d macos --profile --enable-flutter-gpu
// The run ends by printing CANVAS_BENCH_JSON and exiting, unless started
// with --dart-define=CANVAS_BENCH_STAY=true. CANVAS_BENCH_MODES picks modes
// by name, comma separated, CANVAS_BENCH_PARITY=false skips the parity
// checks, and CANVAS_BENCH_WRAP_ATLAS=false uploads the atlas as a copy
// rather than wrapping the image's own texture.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene/scene.dart'
    show
        CuboidGeometry,
        Mesh,
        Node,
        PerspectiveCamera,
        Scene,
        SceneCanvasRendering,
        UnlitMaterial;
// ignore: implementation_imports
import 'package:flutter_scene_3d/src/flutter/image_helpers.dart'
    show gpuTextureFromImage;
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/canvas_renderer.dart';
import 'package:flutter_scene/canvas.dart'
    show
        BlendMode2D,
        CanvasGradient,
        RRectToRRect2D,
        StrokeCap2D,
        StrokeJoin2D,
        TileMode2D;
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/draw_list_2d.dart';
// ignore: implementation_imports
import 'package:flutter_scene_3d/src/canvas/scene_canvas.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene_svg/flutter_scene_svg.dart';
import 'package:flutter_scene_svg/svg_parser.dart' show compileSvg;
import 'package:vector_graphics/vector_graphics.dart' show vg;
import 'package:vector_math/vector_math.dart' show Vector2, Vector3, Vector4;

import 'svg_parity.dart';
import 'package:flutter_scene/scene.dart' show Rect2D, RectToRect2D;
import 'package:scene_core/src/base/geometry.dart' show Rgba;
import 'package:flutter_scene/scene.dart' show ColorToRgba;
import 'package:flutter_scene/canvas.dart'
    show CanvasRendererRendering, DrawList2DPaths;

const bool _stay = bool.fromEnvironment('CANVAS_BENCH_STAY');
const String _counts = String.fromEnvironment(
  'CANVAS_BENCH_COUNTS',
  defaultValue: '1000,10000,50000',
);
const String _modes = String.fromEnvironment('CANVAS_BENCH_MODES');
const bool _wrapAtlas = bool.fromEnvironment(
  'CANVAS_BENCH_WRAP_ATLAS',
  defaultValue: true,
);
const bool _parity = bool.fromEnvironment(
  'CANVAS_BENCH_PARITY',
  defaultValue: true,
);
// Parity scenes to run, comma separated, or empty for all.
const String _parityOnly = String.fromEnvironment('CANVAS_BENCH_PARITY_ONLY');
// Drawings to compare as the svg_file0, svg_file1, ... scenes, comma
// separated: SVG sources, or drawings already compiled to the vector
// graphics format.
const String _svgFile = String.fromEnvironment('CANVAS_BENCH_SVG_FILE');
const int _warmupFrames = 60;
const int _measuredFrames = 180;

const int _cell = 64;
const int _grid = 8;
const double _spriteSize = 32;

enum Mode {
  canvasRect,
  canvasAtlas,
  sceneRect,
  sceneAtlas,
  adapterRect,
  canvasMixed,
  adapterMixed,
}

String _modeName(Mode mode) => switch (mode) {
  Mode.canvasRect => 'canvas_rect',
  Mode.canvasAtlas => 'canvas_atlas',
  Mode.sceneRect => 'scene_rect',
  Mode.sceneAtlas => 'scene_atlas',
  Mode.adapterRect => 'adapter_rect',
  Mode.canvasMixed => 'canvas_mixed',
  Mode.adapterMixed => 'adapter_mixed',
};

/// The atlas as both a `dart:ui` image and a GPU texture.
class Atlas {
  Atlas(this.image, this.texture, this.premultiplied);
  final ui.Image image;
  final gpu.Texture texture;
  final bool premultiplied;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Scene.preload(physicalMaterials: false, canvas: true);
  final image = await _buildAtlasImage();
  // Wrap the image's own texture when the backend allows it (no copy, and
  // premultiplied like every Flutter image); otherwise upload straight alpha.
  final wrapped = _wrapAtlas ? gpu.gpuHost.imageToTexture(image) : null;
  final atlas = wrapped != null
      ? Atlas(image, wrapped, true)
      : Atlas(image, await gpuTextureFromImage(image), false);
  debugPrint(
    'CANVAS_BENCH atlas ${image.width}x${image.height} '
    '${wrapped != null ? 'wrapped (premultiplied)' : 'uploaded (straight)'}',
  );
  if (_parity) {
    // Parity checks the GPU lanes, so even the smallest segment takes them
    // rather than being drawn by Flutter.
    final minimum = SceneCanvas.minimumSegmentRecords;
    SceneCanvas.minimumSegmentRecords = 0;
    await _parityChecks(atlas);
    SceneCanvas.minimumSegmentRecords = minimum;
  }
  runApp(BenchApp(atlas: atlas));
}

Future<ui.Image> _buildAtlasImage() {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final random = math.Random(7);
  for (var row = 0; row < _grid; row++) {
    for (var col = 0; col < _grid; col++) {
      final center = Offset(
        (col + 0.5) * _cell.toDouble(),
        (row + 0.5) * _cell.toDouble(),
      );
      final hue = (row * _grid + col) * 360.0 / (_grid * _grid);
      final color = HSVColor.fromAHSV(1, hue, 0.7, 1).toColor();
      // A soft-edged disc, so blending and premultiplication both show.
      canvas.drawCircle(
        center,
        _cell * 0.45,
        Paint()
          ..shader = ui.Gradient.radial(
            center,
            _cell * 0.45,
            [color, color.withValues(alpha: 0)],
            [0.6, 1.0],
          ),
      );
      // An asymmetric mark, so flips and rotations show.
      canvas.drawRect(
        Rect.fromLTWH(
          center.dx - 4,
          center.dy - _cell * 0.3,
          8 + random.nextInt(8).toDouble(),
          _cell * 0.3,
        ),
        Paint()..color = const Color(0xFF202020),
      );
    }
  }
  return recorder.endRecording().toImage(_cell * _grid, _cell * _grid);
}

/// Sprite positions and motion, shared by every mode.
class Sprites {
  Sprites(this.count, Size area)
    : x = Float32List(count),
      y = Float32List(count),
      vx = Float32List(count),
      vy = Float32List(count),
      angle = Float32List(count),
      spin = Float32List(count),
      scale = Float32List(count),
      cell = Int32List(count),
      transforms = Float32List(count * 4),
      rects = Float32List(count * 4) {
    final random = math.Random(1);
    for (var i = 0; i < count; i++) {
      x[i] = random.nextDouble() * area.width;
      y[i] = random.nextDouble() * area.height;
      final heading = random.nextDouble() * math.pi * 2;
      final speed = 40 + random.nextDouble() * 160;
      vx[i] = math.cos(heading) * speed;
      vy[i] = math.sin(heading) * speed;
      angle[i] = random.nextDouble() * math.pi * 2;
      spin[i] = (random.nextDouble() - 0.5) * 4;
      scale[i] = 0.6 + random.nextDouble() * 0.8;
      cell[i] = random.nextInt(_grid * _grid);
    }
  }

  final int count;
  final Float32List x, y, vx, vy, angle, spin, scale;
  final Int32List cell;
  // drawRawAtlas inputs, refreshed by [step].
  final Float32List transforms, rects;

  void step(double dt, Size area) {
    for (var i = 0; i < count; i++) {
      var px = x[i] + vx[i] * dt;
      var py = y[i] + vy[i] * dt;
      if (px < 0 || px > area.width) {
        vx[i] = -vx[i];
        px = px.clamp(0, area.width);
      }
      if (py < 0 || py > area.height) {
        vy[i] = -vy[i];
        py = py.clamp(0, area.height);
      }
      x[i] = px;
      y[i] = py;
      angle[i] += spin[i] * dt;
      // RSTransform anchored at the sprite's center.
      final s = scale[i] * _spriteSize / _cell;
      final scos = math.cos(angle[i]) * s;
      final ssin = math.sin(angle[i]) * s;
      const half = _cell / 2;
      final o = i * 4;
      transforms[o] = scos;
      transforms[o + 1] = ssin;
      transforms[o + 2] = px - scos * half + ssin * half;
      transforms[o + 3] = py - ssin * half - scos * half;
      final c = cell[i];
      final left = (c % _grid) * _cell.toDouble();
      final top = (c ~/ _grid) * _cell.toDouble();
      rects[o] = left;
      rects[o + 1] = top;
      rects[o + 2] = left + _cell;
      rects[o + 3] = top + _cell;
    }
  }
}

final Float64List _matrix = Float64List(16)..[15] = 1;

// Writes translate(x, y) * rotate(angle) * scale(s) into [_matrix], the
// transform a positioned sprite applies before rendering.
Float64List _spriteMatrix(double x, double y, double angle, double s) {
  final c = math.cos(angle) * s;
  final sn = math.sin(angle) * s;
  _matrix
    ..[0] = c
    ..[1] = sn
    ..[4] = -sn
    ..[5] = c
    ..[10] = 1
    ..[12] = x
    ..[13] = y;
  return _matrix;
}

final Paint _spritePaint = Paint()..filterQuality = FilterQuality.low;
const Rect _spriteDst = Rect.fromLTWH(
  -_spriteSize / 2,
  -_spriteSize / 2,
  _spriteSize,
  _spriteSize,
);

Rect _cellRect(int cell) => Rect.fromLTWH(
  (cell % _grid) * _cell.toDouble(),
  (cell ~/ _grid) * _cell.toDouble(),
  _cell.toDouble(),
  _cell.toDouble(),
);

final DrawList2D _list = DrawList2D(initialCapacity: 1024);
final CanvasRenderer _renderer = CanvasRenderer();
final SceneCanvas _adapter = SceneCanvas();

final ui.Paragraph _label = () {
  final builder = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 12))
    ..pushStyle(ui.TextStyle(color: const Color(0xFFFFFFFF)))
    ..addText('sprite');
  return builder.build()..layout(const ui.ParagraphConstraints(width: 80));
}();

/// Draws the sprites with [mode] into [canvas] over [area].
void paintSprites(
  Mode mode,
  Sprites sprites,
  Atlas atlas,
  Canvas canvas,
  Rect area, {
  double? pixelRatio,
}) {
  switch (mode) {
    case Mode.canvasRect:
      for (var i = 0; i < sprites.count; i++) {
        canvas
          ..save()
          ..transform(
            _spriteMatrix(
              sprites.x[i],
              sprites.y[i],
              sprites.angle[i],
              sprites.scale[i],
            ),
          )
          ..drawImageRect(
            atlas.image,
            _cellRect(sprites.cell[i]),
            _spriteDst,
            _spritePaint,
          )
          ..restore();
      }
    case Mode.canvasAtlas:
      canvas.drawRawAtlas(
        atlas.image,
        sprites.transforms,
        sprites.rects,
        null,
        null,
        null,
        _spritePaint,
      );
    case Mode.sceneRect:
      _list.reset();
      for (var i = 0; i < sprites.count; i++) {
        final m = _spriteMatrix(
          sprites.x[i],
          sprites.y[i],
          sprites.angle[i],
          sprites.scale[i],
        );
        _list
          ..save()
          ..transform(m[0], m[1], m[4], m[5], m[12], m[13])
          ..drawTextureRect(
            atlas.texture,
            _cellRect(sprites.cell[i]).toRect2D(),
            _spriteDst.toRect2D(),
            premultiplied: atlas.premultiplied,
          )
          ..restore();
      }
      // ignore: invalid_use_of_internal_member
      _renderer.render(_list, canvas, area, pixelRatio: pixelRatio);
    case Mode.sceneAtlas:
      _list
        ..reset()
        ..drawAtlas(
          atlas.texture,
          sprites.transforms,
          sprites.rects,
          premultiplied: atlas.premultiplied,
        );
      // ignore: invalid_use_of_internal_member
      _renderer.render(_list, canvas, area, pixelRatio: pixelRatio);
    case Mode.adapterRect:
      _adapter.begin(canvas, area.size, pixelRatio: pixelRatio);
      paintSprites(Mode.canvasRect, sprites, atlas, _adapter, area);
      _adapter.end();
    case Mode.canvasMixed:
      _paintMixedSprites(sprites, atlas, canvas);
    case Mode.adapterMixed:
      _adapter.begin(canvas, area.size, pixelRatio: pixelRatio);
      _paintMixedSprites(sprites, atlas, _adapter);
      _adapter.end();
  }
}

// canvas_rect with a text label beside every thousandth sprite.
void _paintMixedSprites(Sprites sprites, Atlas atlas, Canvas canvas) {
  for (var i = 0; i < sprites.count; i++) {
    canvas
      ..save()
      ..transform(
        _spriteMatrix(
          sprites.x[i],
          sprites.y[i],
          sprites.angle[i],
          sprites.scale[i],
        ),
      )
      ..drawImageRect(
        atlas.image,
        _cellRect(sprites.cell[i]),
        _spriteDst,
        _spritePaint,
      )
      ..restore();
    if (i % 1000 == 999) {
      canvas.drawParagraph(_label, Offset(sprites.x[i] + 12, sprites.y[i]));
    }
  }
}

const Size _paritySize = Size(256, 256);

// A gradient both canvases can draw.
class _Gradient {
  const _Gradient.linear(this.a, this.b, this.colors, [this.stops, this.tile])
    : radius = null;
  const _Gradient.radial(
    this.a,
    double this.radius,
    this.colors, [
    this.stops,
    this.tile,
  ]) : b = a;

  final Offset a;
  final Offset b;
  final double? radius;
  final List<Color> colors;
  final List<double>? stops;
  final TileMode? tile;

  ui.Shader toShader() => radius == null
      ? ui.Gradient.linear(a, b, colors, stops, tile ?? TileMode.clamp)
      : ui.Gradient.radial(a, radius!, colors, stops, tile ?? TileMode.clamp);

  CanvasGradient toCanvasGradient() => radius == null
      ? CanvasGradient.linear(
          Vector2(a.dx, a.dy),
          Vector2(b.dx, b.dy),
          [for (final c in colors) c.toRgba()],
          stops: stops,
          tileMode: TileMode2D.values[(tile ?? TileMode.clamp).index],
        )
      : CanvasGradient.radial(
          Vector2(a.dx, a.dy),
          radius!,
          [for (final c in colors) c.toRgba()],
          stops: stops,
          tileMode: TileMode2D.values[(tile ?? TileMode.clamp).index],
        );
}

// Shape (a Rect, an RRect, or a circle's center and radius), gradient, and
// opacity.
const List<(Object, _Gradient, double)> _gradientCases = [
  (
    Rect.fromLTWH(8, 8, 112, 56),
    _Gradient.linear(Offset(8, 8), Offset(120, 8), [
      Color(0xFFFF0000),
      Color(0xFF0000FF),
    ]),
    1,
  ),
  (
    Rect.fromLTWH(136, 8, 112, 56),
    _Gradient.linear(
      Offset(160, 20),
      Offset(200, 50),
      [Color(0xFFFFCC00), Color(0x0000FF88), Color(0xFF8800FF)],
      [0, 0.3, 1],
      TileMode.mirror,
    ),
    1,
  ),
  (
    Rect.fromLTWH(8, 80, 112, 56),
    _Gradient.linear(
      Offset(30, 80),
      Offset(60, 80),
      [Color(0xFF00FF00), Color(0xFFFF00FF)],
      null,
      TileMode.repeated,
    ),
    0.6,
  ),
  (
    (Offset(192, 108), 36.0),
    _Gradient.radial(
      Offset(184, 100),
      40,
      [Color(0xFFFFFFFF), Color(0xFFFF6600), Color(0xFF330000)],
      [0, 0.5, 1],
    ),
    1,
  ),
  (
    RRect.fromLTRBXY(8, 152, 120, 248, 16, 16),
    _Gradient.radial(
      Offset(64, 200),
      30,
      [Color(0xFF00CCFF), Color(0xFF002244)],
      null,
      TileMode.decal,
    ),
    1,
  ),
  (
    Rect.fromLTWH(136, 152, 112, 96),
    _Gradient.radial(
      Offset(192, 200),
      12,
      [Color(0xFFFFFF00), Color(0xFF0044FF)],
      [0.2, 0.8],
      TileMode.mirror,
    ),
    0.8,
  ),
];

// Some drivers (Mali on Vulkan, at least) now and then read a picture back
// blank or stale, so a capture counts once two in a row agree.
Future<ByteData> _capture(void Function(Canvas canvas) draw) async {
  ByteData? previous;
  for (var attempt = 1; attempt <= 5; attempt++) {
    final bytes = await _captureOnce(draw);
    if (previous != null && _sameBytes(previous, bytes)) {
      if (attempt > 2) {
        debugPrint('CANVAS_BENCH capture agreed after $attempt readbacks');
      }
      return bytes;
    }
    previous = bytes;
  }
  debugPrint('CANVAS_BENCH capture never agreed in 5 readbacks');
  return previous!;
}

bool _sameBytes(ByteData a, ByteData b) {
  final x = a.buffer.asUint8List(a.offsetInBytes, a.lengthInBytes);
  final y = b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes);
  if (x.length != y.length) return false;
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

Future<ByteData> _captureOnce(void Function(Canvas canvas) draw) async {
  final recorder = ui.PictureRecorder();
  draw(Canvas(recorder));
  final image = await recorder.endRecording().toImage(
    _paritySize.width.toInt(),
    _paritySize.height.toInt(),
  );
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!;
}

Future<ui.Image> _decode(ByteData bytes) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    bytes.buffer.asUint8List(),
    _paritySize.width.toInt(),
    _paritySize.height.toInt(),
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

// Renders [reference] and [candidate], prints how far they differ, and writes
// both images and their difference to the app's temporary directory.
Future<void> _compare(
  String name,
  void Function(Canvas canvas) reference,
  void Function(Canvas canvas) candidate, {
  String Function()? note,
}) async {
  if (_parityOnly.isNotEmpty && !_parityOnly.split(',').contains(name)) {
    return;
  }
  final a = (await _capture(reference)).buffer.asUint8List();
  final candidateBytes = await _capture(candidate);
  final b = candidateBytes.buffer.asUint8List();
  var maxDiff = 0;
  var sum = 0;
  var over8 = 0;
  var over32 = 0;
  final diff = Uint8List(a.length);
  for (var p = 0; p < a.length; p += 4) {
    var pixelMax = 0;
    for (var ch = 0; ch < 4; ch++) {
      pixelMax = math.max(pixelMax, (a[p + ch] - b[p + ch]).abs());
    }
    sum += pixelMax;
    maxDiff = math.max(maxDiff, pixelMax);
    if (pixelMax > 8) over8++;
    if (pixelMax > 32) over32++;
    final v = math.min(255, pixelMax * 4);
    diff[p] = v;
    diff[p + 1] = v;
    diff[p + 2] = v;
    diff[p + 3] = 255;
  }
  final pixels = a.length ~/ 4;
  debugPrint(
    'CANVAS_BENCH parity $name max_diff=$maxDiff '
    'mean_diff=${(sum / pixels).toStringAsFixed(3)} '
    'over8=$over8 over32=$over32 of $pixels'
    '${note == null ? '' : ' ${note()}'}',
  );
  final dir = Directory('${Directory.systemTemp.path}/canvas_bench_parity')
    ..createSync(recursive: true);
  for (final (suffix, bytes) in [
    ('reference', ByteData.sublistView(a)),
    ('scene', candidateBytes),
    ('diff', ByteData.sublistView(diff)),
  ]) {
    final image = await _decode(bytes);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File(
      '${dir.path}/${name}_$suffix.png',
    ).writeAsBytesSync(png!.buffer.asUint8List());
  }
}

// Draws the compiled drawing [bytes] fitted to the parity area, through
// vector_graphics (what flutter_svg renders with) and through SvgDrawing.
Future<void> _compareSvg(String name, Uint8List bytes) async {
  if (_parityOnly.isNotEmpty && !_parityOnly.split(',').contains(name)) {
    return;
  }
  const background = Color(0xFF2A2F3A);
  final info = await vg.loadPicture(SvgBytes(bytes), null);
  final drawing = await SvgDrawing.decode(bytes);
  final fit = math.min(
    _paritySize.width / info.size.width,
    _paritySize.height / info.size.height,
  );
  await _compare(
    name,
    (canvas) {
      canvas
        ..drawColor(background, BlendMode.src)
        ..save()
        ..scale(fit)
        ..drawPicture(info.picture)
        ..restore();
    },
    (canvas) {
      _list
        ..reset()
        ..layerPixelRatio = 1
        ..save()
        ..scale(fit, fit);
      drawing.draw(_list);
      _list.restore();
      _renderer.render(
        _list,
        canvas,
        Offset.zero & _paritySize,
        pixelRatio: 1,
        clearColor: background.toRgba(),
      );
    },
    note: () =>
        'records=${_list.length} runs=${_list.runCount}'
        '${drawing.unsupported.isEmpty ? '' : ' unsupported=${drawing.unsupported}'}',
  );
  info.picture.dispose();
}

// A small checkerboard PNG, base64, for the embedded image scene.
Future<String> _checkerPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      canvas.drawRect(
        Rect.fromLTWH(x.toDouble(), y.toDouble(), 1, 1),
        Paint()
          ..color = (x + y).isEven
              ? const Color(0xFFFF8040)
              : const Color(0x8040C0FF),
      );
    }
  }
  final image = await recorder.endRecording().toImage(8, 8);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return base64Encode(png!.buffer.asUint8List());
}

Future<void> _parityChecks(Atlas atlas) async {
  final sprites = Sprites(48, _paritySize)..step(0, _paritySize);

  // SVG drawings, SvgDrawing against Flutter's SVG rendering.
  for (final (name, svg) in [
    ('svg_shapes', svgShapes),
    ('svg_gradients', svgGradients),
    ('svg_layers', svgLayers),
    ('svg_image', svgImage(await _checkerPng())),
  ]) {
    await _compareSvg(name, compileSvg(svg, debugName: name));
  }
  // Files, compiled when they are SVG source, each its own scene.
  for (final (i, path)
      in _svgFile.split(',').where((p) => p.isNotEmpty).indexed) {
    final file = File(path);
    final bytes = path.endsWith('.svg')
        ? compileSvg(file.readAsStringSync(), debugName: path)
        : file.readAsBytesSync();
    await _compareSvg('svg_file$i', bytes);
  }

  // DrawList2D against the same calls on Flutter's canvas.
  await _compare(
    'draw_list',
    (canvas) {
      canvas.drawColor(const Color(0xFF334455), BlendMode.src);
      paintSprites(
        Mode.canvasRect,
        sprites,
        atlas,
        canvas,
        Offset.zero & _paritySize,
      );
      canvas.drawRect(
        const Rect.fromLTWH(20, 20, 60, 30),
        Paint()..color = const Color(0x80FFCC00),
      );
      canvas
        ..save()
        ..clipRect(const Rect.fromLTWH(128, 128, 100, 100))
        ..drawRect(
          const Rect.fromLTWH(100, 100, 200, 200),
          Paint()
            ..color = const Color(0xFF3060FF)
            ..blendMode = BlendMode.plus,
        )
        ..restore();
    },
    (canvas) {
      canvas.drawColor(const Color(0xFF334455), BlendMode.src);
      _list.reset();
      for (var i = 0; i < sprites.count; i++) {
        final m = _spriteMatrix(
          sprites.x[i],
          sprites.y[i],
          sprites.angle[i],
          sprites.scale[i],
        );
        _list
          ..save()
          ..transform(m[0], m[1], m[4], m[5], m[12], m[13])
          ..drawTextureRect(
            atlas.texture,
            _cellRect(sprites.cell[i]).toRect2D(),
            _spriteDst.toRect2D(),
            premultiplied: atlas.premultiplied,
          )
          ..restore();
      }
      _list
        ..drawRect(
          const Rect2D.fromLTWH(20, 20, 60, 30),
          const Rgba.fromArgb32(0x80FFCC00),
        )
        ..save()
        ..clipRect(const Rect2D.fromLTWH(128, 128, 100, 100))
        ..blendMode = BlendMode2D.plus
        ..drawRect(
          const Rect2D.fromLTWH(100, 100, 200, 200),
          const Rgba.fromArgb32(0xFF3060FF),
        )
        ..restore();
      // Destination-reading blends see only the renderer's own target, so
      // the background has to be in it.
      _renderer.render(
        _list,
        canvas,
        Offset.zero & _paritySize,
        pixelRatio: 1,
        clearColor: const Rgba.fromArgb32(0xFF334455),
      );
    },
  );

  // Gradient fills, DrawList2D against dart:ui gradient shaders.
  await _compare(
    'gradients',
    (canvas) {
      canvas.drawColor(const Color(0xFF334455), BlendMode.src);
      for (final (shape, gradient, opacity) in _gradientCases) {
        final paint = Paint()
          ..color = Color.fromARGB((opacity * 255).round(), 0, 0, 0)
          ..shader = gradient.toShader();
        switch (shape) {
          case final Rect r:
            canvas.drawRect(r, paint);
          case final RRect r:
            canvas.drawRRect(r, paint);
          case (final Offset c, final double radius):
            canvas.drawCircle(c, radius, paint);
        }
      }
    },
    (canvas) {
      _list.reset();
      for (final (shape, gradient, opacity) in _gradientCases) {
        final color = Color.fromARGB((opacity * 255).round(), 255, 255, 255);
        final g = gradient.toCanvasGradient();
        switch (shape) {
          case final Rect r:
            _list.drawRect(r.toRect2D(), color.toRgba(), gradient: g);
          case final RRect r:
            _list.drawRRect(r.toRRect2D(), color.toRgba(), gradient: g);
          case (final Offset c, final double radius):
            _list.drawCircle(
              Vector2(c.dx, c.dy),
              radius,
              color.toRgba(),
              gradient: g,
            );
        }
      }
      _renderer.render(
        _list,
        canvas,
        Offset.zero & _paritySize,
        pixelRatio: 1,
        clearColor: const Rgba.fromArgb32(0xFF334455),
      );
    },
  );

  // DrawList2D paths, filled and stroked, against Flutter's own drawPath.
  {
    final paths = _benchPaths();
    await _compare(
      'draw_list_paths',
      (canvas) {
        canvas.drawColor(const Color(0xFF2A2F3A), BlendMode.src);
        for (final (path, paint) in paths) {
          canvas.drawPath(path, paint);
        }
      },
      (canvas) {
        _list.reset();
        for (final (path, paint) in paths) {
          _list.drawPath(
            path,
            paint.color.toRgba(),
            strokeWidth: paint.style == PaintingStyle.stroke
                ? paint.strokeWidth
                : null,
            join: StrokeJoin2D.values[paint.strokeJoin.index],
            cap: StrokeCap2D.values[paint.strokeCap.index],
            miterLimit: 4,
          );
        }
        _renderer.render(
          _list,
          canvas,
          Offset.zero & _paritySize,
          pixelRatio: 1,
          clearColor: const Rgba.fromArgb32(0xFF2A2F3A),
        );
      },
    );
    // The same paths from the raster atlas: exact area coverage, which
    // differs from the engine's four samples along edges.
    await _compare(
      'draw_list_paths_raster',
      (canvas) {
        canvas.drawColor(const Color(0xFF2A2F3A), BlendMode.src);
        for (final (path, paint) in paths) {
          canvas.drawPath(path, paint);
        }
      },
      (canvas) {
        _list.reset();
        for (final (path, paint) in paths) {
          _list.drawPath(
            path,
            paint.color.toRgba(),
            strokeWidth: paint.style == PaintingStyle.stroke
                ? paint.strokeWidth
                : null,
            join: StrokeJoin2D.values[paint.strokeJoin.index],
            cap: StrokeCap2D.values[paint.strokeCap.index],
            miterLimit: 4,
            raster: true,
          );
        }
        _renderer.render(
          _list,
          canvas,
          Offset.zero & _paritySize,
          pixelRatio: 1,
          clearColor: const Rgba.fromArgb32(0xFF2A2F3A),
        );
      },
    );
  }

  // The raster lane accumulated on the GPU against the CPU accumulator: the
  // same exact area coverage, so they should agree but for rounding.
  {
    final paths = _benchPaths();
    void rasterPaths(Canvas canvas, {required bool gpu}) {
      DrawList2D.rasterizeOnGpu = gpu;
      _list.reset();
      for (final (path, paint) in paths) {
        _list.drawPath(
          path,
          paint.color.toRgba(),
          strokeWidth: paint.style == PaintingStyle.stroke
              ? paint.strokeWidth
              : null,
          join: StrokeJoin2D.values[paint.strokeJoin.index],
          cap: StrokeCap2D.values[paint.strokeCap.index],
          raster: true,
        );
      }
      _renderer.render(
        _list,
        canvas,
        Offset.zero & _paritySize,
        pixelRatio: 1,
        clearColor: const Rgba.fromArgb32(0xFF2A2F3A),
      );
      DrawList2D.rasterizeOnGpu = true;
    }

    await _compare(
      'raster_gpu_vs_cpu',
      (canvas) => rasterPaths(canvas, gpu: false),
      (canvas) => rasterPaths(canvas, gpu: true),
    );

    // New paths rasterized on the CPU into pages already uploaded, half a
    // frame before the rest, so each lands through its own region copy.
    paths
      ..clear()
      ..addAll(_benchPaths());
    final all = [...paths];
    await _compare(
      'raster_cpu_regions',
      (canvas) => rasterPaths(canvas, gpu: true),
      (canvas) {
        paths
          ..clear()
          ..addAll(all.take(all.length ~/ 2));
        // Each render uploads what it rasterized before drawing.
        rasterPaths(canvas, gpu: false);
        paths
          ..clear()
          ..addAll(all);
        rasterPaths(canvas, gpu: false);
      },
    );
  }

  // A curved path whose geometry changes every frame: its recoveries never
  // finish, and after a few frames the adapter stops spending its budget on
  // them.
  for (var frame = 0; frame < 10; frame++) {
    // Sixty cubics around a wobbling circle, new every frame.
    final wobble = Path()..moveTo(228, 128);
    for (var i = 1; i <= 60; i++) {
      final a = i * 2 * math.pi / 60, b = (i - 0.5) * 2 * math.pi / 60;
      final r = 100 + 8 * math.sin(i * 0.7 + frame);
      wobble.cubicTo(
        128 + (r + 12) * math.cos(b - 0.02),
        128 + (r + 12) * math.sin(b - 0.02),
        128 + (r - 12) * math.cos(b + 0.02),
        128 + (r - 12) * math.sin(b + 0.02),
        128 + r * math.cos(a),
        128 + r * math.sin(a),
      );
    }
    wobble.close();
    final recorder = ui.PictureRecorder();
    _adapter.begin(Canvas(recorder), _paritySize, pixelRatio: 1);
    _adapter.drawPath(wobble, Paint()..color = const Color(0xFFF0E68C));
    _adapter.end();
    recorder.endRecording().dispose();
    final stats = _adapter.stats;
    debugPrint(
      'CANVAS_BENCH churn frame=$frame '
      'path_recovery_us=${stats.pathRecoveryMicros} '
      'paths_abandoned=${stats.pathsAbandoned} '
      'fallbacks=${stats.fallbackCalls}',
    );
  }

  // A frame mixing GPU and fallback calls, through a SceneCanvas. One frame
  // first, so the label's cached rasterization is ready, as it is from a
  // game's second frame on.
  await _capture((canvas) {
    _adapter.begin(canvas, _paritySize, pixelRatio: 1);
    _paintMixedScene(_adapter, sprites, atlas);
    _adapter.end();
  });
  await Future<void>.delayed(const Duration(milliseconds: 50));
  await _compare(
    'adapter',
    (canvas) => _paintMixedScene(canvas, sprites, atlas),
    (canvas) {
      _adapter.begin(canvas, _paritySize, pixelRatio: 1);
      _paintMixedScene(_adapter, sprites, atlas);
      _adapter.end();
    },
    note: () => '(${_adapter.stats})',
  );

  // One paragraph at whole and fractional offsets, through a warm adapter,
  // to check cached text lands where direct text does.
  for (final offset in const [
    Offset(10, 10),
    Offset(10.25, 10.5),
    Offset(10.6, 10.13),
  ]) {
    void paintText(Canvas canvas) => canvas.drawParagraph(_label, offset);
    void throughAdapter(Canvas canvas) {
      _adapter.begin(canvas, _paritySize, pixelRatio: 1);
      paintText(_adapter);
      _adapter.end();
    }

    // Moved text waits two still frames before it is rasterized again.
    for (var frame = 0; frame < 3; frame++) {
      await _capture(throughAdapter);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    await _compare(
      'text_${offset.dx}_${offset.dy}',
      paintText,
      throughAdapter,
      note: () => '(${_adapter.stats})',
    );
  }

  // One paragraph drawn at two offsets in a frame, as a text component
  // sharing a laid-out paragraph does.
  {
    void paintText(Canvas canvas) => canvas
      ..drawParagraph(_label, const Offset(20.3, 30.6))
      ..drawParagraph(_label, const Offset(120.7, 80.2));
    void throughAdapter(Canvas canvas) {
      _adapter.begin(canvas, _paritySize, pixelRatio: 1);
      paintText(_adapter);
      _adapter.end();
    }

    for (var frame = 0; frame < 4; frame++) {
      await _capture(throughAdapter);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    await _compare(
      'text_two_offsets',
      paintText,
      throughAdapter,
      note: () => '(${_adapter.stats})',
    );
  }

  // Shapes through a SceneCanvas, which draws them analytically when the
  // engine uses signed distance shapes.
  await SceneCanvas.probeEngineShapes();
  for (final (name, paint) in [
    ('shapes', _paintShapes),
    ('superellipses', _paintSuperellipses),
    ('clips', _paintClips),
    (
      'shapes_scaled',
      (Canvas c) {
        c
          ..translate(30, 20)
          ..rotate(0.35)
          ..scale(1.7, 1.3);
        _paintShapes(c);
      },
    ),
  ]) {
    await _compare(
      name,
      paint,
      (canvas) {
        _adapter.begin(canvas, _paritySize, pixelRatio: 1);
        paint(_adapter);
        _adapter.end();
      },
      note: () =>
          '(engine shapes ${SceneCanvas.engineShapeMode}, ${_adapter.stats})',
    );
  }

  // Blend modes that read the destination, drawn on the GPU in the first
  // segment because the frame declares its backdrop.
  {
    const backdrop = Color(0xFF334455);
    await _compare(
      'blends',
      (canvas) {
        canvas.drawColor(backdrop, BlendMode.src);
        _paintBlends(canvas);
      },
      (canvas) {
        canvas.drawColor(backdrop, BlendMode.src);
        _adapter.begin(canvas, _paritySize, pixelRatio: 1, backdrop: backdrop);
        _paintBlends(_adapter);
        _adapter.end();
      },
      note: () => '(${_adapter.stats})',
    );
  }

  // Path fills through a SceneCanvas, triangulated into multisampled
  // segments when the engine fills paths under MSAA, then the calls drawn
  // through other lanes.
  for (final (name, paint) in [
    ('calls', _paintCalls(atlas.image)),
    ('arcs', _paintArcs),
    ('paths', _paintPaths),
    (
      'paths_scaled',
      (Canvas c) {
        c
          ..translate(40, 10)
          ..rotate(0.4)
          ..scale(1.3, 0.8);
        _paintPaths(c);
      },
    ),
  ]) {
    // The first frame recovers each path's corners within a time budget;
    // later frames reuse them.
    for (var frame = 0; frame < 3; frame++) {
      await _capture((canvas) {
        _adapter.begin(canvas, _paritySize, pixelRatio: 1);
        paint(_adapter);
        _adapter.end();
      });
      debugPrint('CANVAS_BENCH $name warm frame $frame (${_adapter.stats})');
    }
    await _compare(
      name,
      paint,
      (canvas) {
        _adapter.begin(canvas, _paritySize, pixelRatio: 1);
        paint(_adapter);
        _adapter.end();
      },
      note: () =>
          '(engine paths ${SceneCanvas.enginePathMode}, ${_adapter.stats})',
    );
  }

  // Polygon path strokes through a SceneCanvas, the engine's stroke strip
  // drawn into multisampled segments.
  for (final (name, paint) in [
    ('strokes', _paintStrokes),
    (
      'strokes_scaled',
      (Canvas c) {
        c
          ..translate(30, -20)
          ..rotate(0.3)
          ..scale(1.2, 0.85);
        _paintStrokes(c);
      },
    ),
  ]) {
    for (var frame = 0; frame < 3; frame++) {
      await _capture((canvas) {
        _adapter.begin(canvas, _paritySize, pixelRatio: 1);
        paint(_adapter);
        _adapter.end();
      });
    }
    await _compare(
      name,
      paint,
      (canvas) {
        _adapter.begin(canvas, _paritySize, pixelRatio: 1);
        paint(_adapter);
        _adapter.end();
      },
      note: () =>
          '(engine paths ${SceneCanvas.enginePathMode}, ${_adapter.stats})',
    );
  }

  // Curved path fills and strokes, recovered from path metrics and drawn
  // the way the engine tessellates them.
  for (final (name, paint) in [
    ('curves', _paintCurves),
    (
      'curves_scaled',
      (Canvas c) {
        c
          ..translate(20, -10)
          ..rotate(0.25)
          ..scale(1.15, 0.9);
        _paintCurves(c);
      },
    ),
  ]) {
    // Recovering curves costs more than corners, so the time budget spreads
    // it over more frames.
    for (var frame = 0; frame < 12; frame++) {
      await _capture((canvas) {
        _adapter.begin(canvas, _paritySize, pixelRatio: 1);
        paint(_adapter);
        _adapter.end();
      });
      debugPrint('CANVAS_BENCH $name warm frame $frame (${_adapter.stats})');
    }
    await _compare(
      name,
      paint,
      (canvas) {
        _adapter.begin(canvas, _paritySize, pixelRatio: 1);
        paint(_adapter);
        _adapter.end();
      },
      note: () =>
          '(engine paths ${SceneCanvas.enginePathMode}, ${_adapter.stats})',
    );
  }

  // A 3D scene rendered into the canvas, the way flame_3d_component draws.
  final scene = Scene();
  scene.add(
    Node(
      mesh: Mesh(
        CuboidGeometry(Vector3(1, 1, 1), debugColors: true),
        UnlitMaterial()..baseColorFactor = Vector4(1, 1, 1, 1),
      ),
    ),
  );
  final camera = PerspectiveCamera(
    position: Vector3(1.6, 1.4, 2.4),
    target: Vector3.zero(),
  );
  const viewport = Rect.fromLTWH(40, 60, 160, 120);
  void paint3d(Canvas canvas) {
    canvas.drawColor(const Color(0xFF334455), BlendMode.srcOver);
    scene.render(camera, canvas, viewport: viewport, pixelRatio: 1);
    canvas.drawRect(
      const Rect.fromLTWH(30, 150, 60, 60),
      Paint()..color = const Color(0xC0FF8000),
    );
  }

  await _compare('scene_3d', paint3d, (canvas) {
    _adapter.begin(canvas, _paritySize, pixelRatio: 1);
    paint3d(_adapter);
    _adapter.end();
  }, note: () => '(${_adapter.stats})');
  debugPrint(
    'CANVAS_BENCH parity images in '
    '${Directory.systemTemp.path}/canvas_bench_parity',
  );
}

// GPU-capable calls interleaved with fallbacks: text over sprites, a circle
// off to the side, a translucent layer, a rotated clip, an opaque rotated
// image, and antialiased rects on and off the pixel grid.
void _paintMixedScene(Canvas canvas, Sprites sprites, Atlas atlas) {
  canvas.drawColor(const Color(0xFF334455), BlendMode.srcOver);
  for (var i = 0; i < 24; i++) {
    _drawSprite(canvas, sprites, atlas, i);
  }
  canvas.drawParagraph(_label, const Offset(90, 100));
  for (var i = 24; i < 36; i++) {
    _drawSprite(canvas, sprites, atlas, i);
  }
  canvas.drawCircle(
    const Offset(230, 30),
    16,
    Paint()..color = const Color(0xFFFFFFFF),
  );
  canvas
    ..saveLayer(
      const Rect.fromLTWH(10, 180, 90, 60),
      Paint()..color = const Color(0x80000000),
    )
    ..drawRect(
      const Rect.fromLTWH(10, 180, 90, 60),
      Paint()..color = const Color(0xFF00FF80),
    )
    ..drawImageRect(
      atlas.image,
      _cellRect(5),
      const Rect.fromLTWH(30, 185, 50, 50),
      _spritePaint,
    )
    ..restore();
  canvas
    ..save()
    ..translate(180, 190)
    ..rotate(0.4)
    ..clipRect(const Rect.fromLTWH(-30, -30, 60, 60));
  for (var i = 36; i < 42; i++) {
    _drawSprite(canvas, sprites, atlas, i);
  }
  canvas
    ..restore()
    ..save()
    ..translate(128, 40)
    ..rotate(0.3)
    ..drawImageRect(
      atlas.image,
      const Rect.fromLTWH(0, 0, 512, 512),
      const Rect.fromLTWH(-20, -20, 40, 40),
      _spritePaint,
    )
    ..restore();
  canvas
    ..drawRect(
      const Rect.fromLTWH(200, 100, 40, 20),
      Paint()..color = const Color(0xFFFF2050),
    )
    ..drawRect(
      const Rect.fromLTWH(200.5, 130.25, 40, 20),
      Paint()..color = const Color(0xFF20FF50),
    );
  for (var i = 42; i < 48; i++) {
    _drawSprite(canvas, sprites, atlas, i);
  }
}

// Fills and strokes of every analytic shape at fractional positions and
// sizes, light and dark, opaque and translucent, with every join and cap.
void _paintShapes(Canvas c) {
  c.drawColor(const Color(0xFF2A2F3A), BlendMode.srcOver);
  Paint fill(Color color) => Paint()..color = color;
  Paint stroke(Color color, double width, {StrokeJoin? join, StrokeCap? cap}) =>
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeJoin = join ?? StrokeJoin.miter
        ..strokeCap = cap ?? StrokeCap.butt;
  const light = Color(0xFFF0E68C);
  const dark = Color(0xFF203050);
  const glass = Color(0x8040C0FF);

  // Circles.
  c
    ..drawCircle(const Offset(20.3, 18.7), 9.6, fill(light))
    ..drawCircle(const Offset(44.5, 18.25), 7.3, fill(glass))
    ..drawCircle(const Offset(63.2, 17.9), 0.45, fill(light))
    ..drawCircle(const Offset(80.4, 18.6), 8.2, stroke(light, 0))
    ..drawCircle(const Offset(102.7, 18.1), 8.4, stroke(dark, 2.5))
    ..drawCircle(const Offset(125.1, 18.5), 7.9, stroke(glass, 6));

  // Ovals.
  c
    ..drawOval(const Rect.fromLTWH(140.3, 8.6, 30.2, 16.7), fill(light))
    ..drawOval(const Rect.fromLTWH(176.5, 6.2, 14.4, 25.1), stroke(dark, 3))
    ..drawOval(const Rect.fromLTWH(196.7, 9.4, 40.3, 12.2), stroke(light, 0));

  // Rects, fractional and stroked with each join.
  c
    ..drawRect(const Rect.fromLTWH(8.3, 42.6, 24.7, 13.2), fill(light))
    ..drawRect(const Rect.fromLTWH(38.5, 42.25, 20.0, 0.35), fill(light))
    ..drawRect(const Rect.fromLTWH(38.5, 47.6, 0.2, 9.0), fill(light))
    ..drawRect(
      const Rect.fromLTWH(66.4, 42.7, 22.3, 14.1),
      stroke(light, 3.2, join: StrokeJoin.miter),
    )
    ..drawRect(
      const Rect.fromLTWH(96.6, 42.3, 22.3, 14.1),
      stroke(glass, 4.6, join: StrokeJoin.bevel),
    )
    ..drawRect(
      const Rect.fromLTWH(126.2, 42.8, 22.3, 14.1),
      stroke(dark, 5.0, join: StrokeJoin.round),
    )
    ..drawRect(const Rect.fromLTWH(156.7, 42.4, 22.3, 14.1), stroke(light, 0))
    ..save()
    ..translate(205, 50)
    ..rotate(0.5)
    ..drawRect(const Rect.fromLTWH(-12, -7, 24, 14), fill(glass))
    ..restore();

  // Rounded rects with uniform and mixed circular corners.
  c
    ..drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(8.6, 70.3, 40.2, 22.6),
        const Radius.circular(6.5),
      ),
      fill(light),
    )
    ..drawRRect(
      RRect.fromLTRBAndCorners(
        56.3,
        70.7,
        98.6,
        93.1,
        topLeft: const Radius.circular(2),
        topRight: const Radius.circular(9.5),
        bottomRight: const Radius.circular(0.5),
        bottomLeft: const Radius.circular(14),
      ),
      fill(glass),
    )
    ..drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(106.4, 70.6, 40.3, 22.2),
        const Radius.circular(8),
      ),
      stroke(dark, 3.5),
    )
    ..drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(154.2, 70.4, 40.3, 22.2),
        const Radius.circular(30),
      ),
      stroke(light, 0),
    );

  // Lines with each cap, hairlines, and a dot.
  var y = 108.3;
  for (final cap in StrokeCap.values) {
    c
      ..drawLine(
        Offset(10.2, y),
        Offset(70.6, y + 9.4),
        stroke(light, 4.5, cap: cap),
      )
      ..drawLine(
        Offset(80.3, y + 4.1),
        Offset(140.8, y + 4.6),
        stroke(glass, 1, cap: cap),
      )
      ..drawLine(
        Offset(150.4, y),
        Offset(210.1, y + 12.7),
        stroke(dark, 0, cap: cap),
      )
      ..drawLine(
        Offset(222.6, y + 5),
        Offset(222.6, y + 5),
        stroke(light, 7, cap: cap),
      )
      // Thinner than a pixel, so it widens to one before its caps round.
      ..drawLine(
        Offset(232.4, y + 1.3),
        Offset(250.7, y + 14.2),
        stroke(light, 0.4, cap: cap),
      );
    y += 22;
  }
}

// Paths with curves, holes and crossings, filled and stroked, for the draw
// list's own drawPath.
List<(Path, Paint)> _benchPaths() {
  const light = Color(0xFFF0E68C);
  const glass = Color(0x8040C0FF);
  final star = Path();
  for (var i = 0; i < 5; i++) {
    final a = -math.pi / 2 + i * 4 * math.pi / 5;
    final p = Offset(60 + 44 * math.cos(a), 60 + 44 * math.sin(a));
    i == 0 ? star.moveTo(p.dx, p.dy) : star.lineTo(p.dx, p.dy);
  }
  star.close();
  final evenOddStar = star.shift(const Offset(120, 0))
    ..fillType = PathFillType.evenOdd;
  final blob = Path()
    ..moveTo(20.5, 150.2)
    ..cubicTo(40.1, 120.3, 90.7, 125.6, 100.4, 150.8)
    ..quadraticBezierTo(110.2, 190.4, 60.3, 200.1)
    ..conicTo(20.6, 205.2, 20.5, 150.2, 0.7)
    ..close();
  final ring = Path()
    ..fillType = PathFillType.evenOdd
    ..addOval(const Rect.fromLTWH(130.2, 130.4, 80.3, 80.6))
    ..addOval(const Rect.fromLTWH(150.6, 150.1, 40.2, 40.3));
  final wave = Path()
    ..moveTo(12.3, 236.4)
    ..cubicTo(60.2, 200.6, 120.4, 260.1, 240.7, 220.3);
  return [
    (star, Paint()..color = light),
    (evenOddStar, Paint()..color = glass),
    (blob, Paint()..color = light),
    (ring, Paint()..color = glass),
    (
      wave,
      Paint()
        ..color = light
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round,
    ),
    (
      star.shift(const Offset(100, 110)),
      Paint()
        ..color = glass
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeJoin = StrokeJoin.bevel,
    ),
  ];
}

// Rects and circles in the blend modes a GPU segment can draw, overlapping
// what came before them.
void _paintBlends(Canvas c) {
  // Every fixed-function mode over a rect: the ones the engine draws
  // circles in with distance fields, then the ones that change what a zero
  // source covers, which it draws on its tessellated polygon, filled and
  // (last row) stroked.
  const modes = [
    BlendMode.screen,
    BlendMode.srcATop,
    BlendMode.dstOut,
    BlendMode.xor,
    BlendMode.plus,
    BlendMode.modulate,
    BlendMode.srcIn,
    BlendMode.clear,
    BlendMode.src,
    BlendMode.dstIn,
    BlendMode.srcOut,
    BlendMode.dstATop,
    BlendMode.modulate,
    BlendMode.srcIn,
    BlendMode.src,
    BlendMode.dstATop,
  ];
  for (var i = 0; i < modes.length; i++) {
    final x = 6.0 + (i % 4) * 62, y = 6.0 + (i ~/ 4) * 62;
    c
      ..drawRect(
        Rect.fromLTWH(x, y, 36, 36),
        Paint()..color = const Color(0xC0E08030),
      )
      ..drawCircle(
        Offset(x + 31.3, y + 31.6),
        17.4,
        Paint()
          ..color = const Color(0xA040A0F0)
          ..blendMode = modes[i]
          ..style = i >= 12 ? PaintingStyle.stroke : PaintingStyle.fill
          ..strokeWidth = 5,
      );
  }
}

// Rounded superellipses with one circular radius, filled and stroked, wide
// and tall, with radii past half their size, thin, and turned.
void _paintSuperellipses(Canvas c) {
  c.drawColor(const Color(0xFF2A2F3A), BlendMode.srcOver);
  const light = Color(0xFFF0E68C);
  const glass = Color(0x8040C0FF);
  RSuperellipse rse(double l, double t, double w, double h, double r) =>
      RSuperellipse.fromRectAndRadius(
        Rect.fromLTWH(l, t, w, h),
        Radius.circular(r),
      );
  final fill = Paint()..color = light;
  final translucent = Paint()..color = glass;
  Paint stroke(double width) => Paint()
    ..color = light
    ..style = PaintingStyle.stroke
    ..strokeWidth = width;
  c
    ..drawRSuperellipse(rse(8.3, 8.6, 110.2, 52.4, 20), fill)
    ..drawRSuperellipse(rse(126.4, 6.2, 60.3, 60.3, 18.7), translucent)
    ..drawRSuperellipse(rse(194.6, 8.1, 52.2, 90.4, 14.3), fill)
    ..drawRSuperellipse(rse(10.2, 72.4, 80.6, 40.2, 40), fill)
    ..drawRSuperellipse(rse(102.3, 76.6, 76.1, 50.3, 9.2), stroke(3))
    ..drawRSuperellipse(rse(12.7, 124.3, 120.4, 60.6, 26.1), stroke(7.5))
    ..drawRSuperellipse(rse(146.2, 112.1, 96.3, 30.5, 6), stroke(0))
    ..drawRSuperellipse(rse(150.4, 150.2, 20.1, 4.3, 2), fill)
    ..save()
    ..translate(90, 220)
    ..rotate(0.35)
    ..scale(1.3, 0.9)
    ..drawRSuperellipse(rse(-50, -22, 100, 44, 16), translucent)
    ..restore()
    // Uneven and elliptical corners, filled and stroked.
    ..drawRSuperellipse(
      RSuperellipse.fromRectAndCorners(
        const Rect.fromLTWH(178.3, 160.2, 70.4, 38.6),
        topRight: const Radius.circular(16),
        bottomRight: const Radius.elliptical(24, 12),
        bottomLeft: const Radius.circular(6),
      ),
      fill,
    )
    ..drawRSuperellipse(
      RSuperellipse.fromRectAndCorners(
        const Rect.fromLTWH(180.2, 204.4, 66.3, 26.1),
        topLeft: const Radius.elliptical(20, 10),
        topRight: const Radius.circular(4),
        bottomRight: const Radius.circular(12),
      ),
      stroke(3),
    )
    ..drawRSuperellipse(
      RSuperellipse.fromRectXY(
        const Rect.fromLTWH(182.6, 236.3, 62.2, 16.4),
        18,
        6,
      ),
      stroke(2),
    )
    ..drawRSuperellipse(
      RSuperellipse.fromRectXY(
        const Rect.fromLTWH(139.2, 158.4, 32.6, 15.3),
        12,
        5,
      ),
      translucent,
    );
}

// Clips the engine draws into its depth under multisampling: a turned rect,
// rounded rects with even and uneven corners, a superellipse, a star path,
// one inside another, a difference rect, and a fallback inside a clip that
// ends one GPU segment so the next draws its clips again.
void _paintClips(Canvas c) {
  c.drawColor(const Color(0xFF2A2F3A), BlendMode.srcOver);
  const light = Color(0xFFF0E68C);
  const glass = Color(0x8040C0FF);
  const warm = Color(0xFFE08030);
  void content(Rect r) {
    c
      ..drawRect(r, Paint()..color = light)
      ..drawCircle(r.center, r.shortestSide * 0.45, Paint()..color = glass)
      ..drawLine(
        r.topLeft,
        r.bottomRight,
        Paint()
          ..color = warm
          ..strokeWidth = 3,
      );
  }

  // A turned rect.
  c
    ..save()
    ..translate(62.3, 58.6)
    ..rotate(0.5)
    ..clipRect(const Rect.fromLTWH(-40.2, -28.4, 80.5, 56.3));
  content(const Rect.fromLTWH(-60, -60, 120, 120));
  // A rounded rect inside it.
  c
    ..clipRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-10.5, -40, 70, 60),
        const Radius.circular(14),
      ),
    )
    ..drawRect(
      const Rect.fromLTWH(-80, -80, 160, 160),
      Paint()..color = const Color(0x80FF4060),
    )
    ..restore();

  // Rounded rects, even then uneven, with a fallback in the second.
  c
    ..save()
    ..clipRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(136.3, 8.6, 104.2, 70.3),
        const Radius.circular(18.5),
      ),
    );
  content(const Rect.fromLTWH(120, 0, 136, 90));
  c
    ..restore()
    ..save()
    ..clipRRect(
      RRect.fromRectAndCorners(
        const Rect.fromLTWH(8.4, 130.2, 104.6, 110.3),
        topLeft: const Radius.circular(34),
        bottomRight: const Radius.elliptical(20, 10),
        topRight: const Radius.circular(6),
      ),
    );
  // Away from the top left, which the next segment draws over: segments
  // composite per pixel where the engine blends per sample, so an edge
  // both draw along would conflate.
  content(const Rect.fromLTWH(56, 176, 64, 70));
  // Color filters fall back, ending the segment.
  c.drawRect(
    const Rect.fromLTWH(40, 160, 40, 40),
    Paint()
      ..color = light
      ..colorFilter = const ColorFilter.mode(
        Color(0xFF30C050),
        BlendMode.srcIn,
      ),
  );
  c
    ..drawCircle(
      const Offset(30, 150),
      30,
      Paint()..color = const Color(0xC0FF4060),
    )
    ..restore();

  // A superellipse and a star, and a difference rect outside both.
  c
    ..save()
    ..clipRSuperellipse(
      RSuperellipse.fromRectAndRadius(
        const Rect.fromLTWH(134.2, 92.4, 110.3, 64.2),
        const Radius.circular(22),
      ),
    );
  content(const Rect.fromLTWH(120, 85, 140, 80));
  c.restore();
  final star = Path();
  for (var i = 0; i < 5; i++) {
    final a = -math.pi / 2 + i * 4 * math.pi / 5;
    final p = Offset(186 + 54 * math.cos(a), 214 + 54 * math.sin(a));
    i == 0 ? star.moveTo(p.dx, p.dy) : star.lineTo(p.dx, p.dy);
  }
  star.close();
  c
    ..save()
    ..clipPath(star);
  content(const Rect.fromLTWH(128, 160, 128, 96));
  c
    ..restore()
    ..save()
    ..clipRect(
      const Rect.fromLTWH(150.3, 190.6, 30.2, 24.4),
      clipOp: ui.ClipOp.difference,
    )
    ..drawRect(
      const Rect.fromLTWH(140, 180, 60, 50),
      Paint()..color = const Color(0x8030C050),
    )
    ..restore();
}

// Arcs filled and stroked the ways the engine draws them: sectors and
// segments of circles and ovals, circular strokes with each cap, a stroke
// wider than its oval, translucent caps that overlap, and angles past a turn.
void _paintArcs(Canvas c) {
  c.drawColor(const Color(0xFF2A2F3A), BlendMode.srcOver);
  const light = Color(0xFFF0E68C);
  const glass = Color(0x8040C0FF);
  Paint stroke(Color color, double width, StrokeCap cap) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = cap;
  c
    ..drawArc(
      const Rect.fromLTWH(8.3, 6.2, 50.4, 50.4),
      0.4,
      2.2,
      true,
      Paint()..color = light,
    )
    ..drawArc(
      const Rect.fromLTWH(66.1, 6.7, 50.6, 50.6),
      -1.1,
      3.6,
      false,
      Paint()..color = glass,
    )
    ..drawArc(
      const Rect.fromLTWH(124.4, 8.1, 70.2, 40.6),
      0.9,
      4.1,
      true,
      Paint()..color = light,
    )
    ..drawArc(
      const Rect.fromLTWH(200.2, 6.6, 50.1, 50.1),
      7.3,
      -2.8,
      false,
      Paint()..color = light,
    );
  var x = 10.3;
  for (final cap in StrokeCap.values) {
    c.drawArc(
      Rect.fromLTWH(x, 70.4, 44.6, 44.6),
      -1.3,
      4.4,
      false,
      stroke(light, 6.5, cap),
    );
    x += 58.1;
  }
  c
    // Translucent caps meeting past half a turn blend once.
    ..drawArc(
      const Rect.fromLTWH(186.4, 72.2, 46.2, 46.2),
      0.2,
      5.9,
      false,
      stroke(glass, 12, StrokeCap.round),
    )
    ..drawArc(
      const Rect.fromLTWH(12.6, 132.3, 46.2, 46.2),
      0.2,
      5.7,
      false,
      stroke(glass, 10, StrokeCap.square),
    )
    // Wider than its oval: a sector of the widened oval.
    ..drawArc(
      const Rect.fromLTWH(84.2, 146.1, 18.4, 18.4),
      0.6,
      2.3,
      false,
      stroke(light, 26, StrokeCap.butt),
    )
    // A whole turn strokes as the oval, and a hairline.
    ..drawArc(
      const Rect.fromLTWH(130.6, 132.4, 46.3, 46.3),
      0.3,
      6.4,
      false,
      stroke(light, 3, StrokeCap.round),
    )
    ..drawArc(
      const Rect.fromLTWH(192.1, 134.2, 50.5, 50.5),
      1.0,
      3.3,
      false,
      stroke(light, 0, StrokeCap.butt),
    )
    // A progress indicator's thin arc and a rotated one.
    ..drawArc(
      const Rect.fromLTWH(14.2, 196.6, 40.4, 40.4),
      -1.5708,
      4.1,
      false,
      stroke(light, 4, StrokeCap.butt),
    )
    ..save()
    ..translate(120, 220)
    ..rotate(0.4)
    ..drawArc(
      const Rect.fromLTWH(-24, -24, 48, 48),
      0.5,
      3.9,
      false,
      stroke(glass, 7, StrokeCap.round),
    )
    ..restore();
}

// Calls the adapter draws through other lanes: nine-patch images, points in
// each mode, double rounded rects, arcs and superellipses.
void Function(Canvas c) _paintCalls(ui.Image image) => (Canvas c) {
  c.drawColor(const Color(0xFF2A2F3A), BlendMode.srcOver);
  const light = Color(0xFFF0E68C);
  const glass = Color(0x8040C0FF);
  final w = image.width.toDouble(), h = image.height.toDouble();
  c
    ..drawImageNine(
      image,
      Rect.fromLTRB(w * 0.3, h * 0.3, w * 0.7, h * 0.7),
      const Rect.fromLTWH(8.3, 6.6, 120.4, 58.2),
      Paint(),
    )
    ..drawImageNine(
      image,
      Rect.fromLTRB(w * 0.3, h * 0.3, w * 0.7, h * 0.7),
      const Rect.fromLTWH(136.1, 10.2, 18.6, 14.3),
      Paint(),
    );
  var y = 78.4;
  for (final cap in [StrokeCap.round, StrokeCap.square]) {
    c.drawPoints(
      ui.PointMode.points,
      [for (var i = 0; i < 6; i++) Offset(12.3 + i * 14.6, y + i * 1.7)],
      Paint()
        ..color = light
        ..strokeWidth = 5.5
        ..strokeCap = cap,
    );
    y += 14;
  }
  c
    ..drawPoints(
      ui.PointMode.lines,
      const [
        Offset(110, 78),
        Offset(160, 96),
        Offset(120, 100),
        Offset(170, 82),
      ],
      Paint()
        ..color = glass
        ..strokeWidth = 3,
    )
    ..drawRawPoints(
      ui.PointMode.polygon,
      Float32List.fromList([180, 80, 200, 100, 220, 78, 240, 101]),
      Paint()
        ..color = light
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    )
    ..drawDRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(10.4, 118.2, 90.3, 54.6),
        const Radius.circular(14),
      ),
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(22.1, 129.7, 52.8, 30.2),
        const Radius.circular(8),
      ),
      Paint()..color = light,
    )
    ..drawArc(
      const Rect.fromLTWH(112.5, 118.3, 60.2, 60.4),
      0.3,
      2.4,
      true,
      Paint()..color = glass,
    )
    ..drawArc(
      const Rect.fromLTWH(182.2, 118.1, 60.6, 50.3),
      -1.2,
      3.9,
      false,
      Paint()
        ..color = light
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    )
    ..drawRSuperellipse(
      RSuperellipse.fromRectAndRadius(
        const Rect.fromLTWH(20.7, 186.3, 110.2, 52.4),
        const Radius.circular(20),
      ),
      Paint()..color = glass,
    );
};

// Polygon path fills that triangulate, and paths that must fall back.
void _paintPaths(Canvas c) {
  c.drawColor(const Color(0xFF2A2F3A), BlendMode.srcOver);
  Paint fill(Color color) => Paint()..color = color;
  const light = Color(0xFFF0E68C);
  const glass = Color(0x8040C0FF);
  Path polygon(List<double> xy) => Path()
    ..addPolygon([
      for (var i = 0; i + 1 < xy.length; i += 2) Offset(xy[i], xy[i + 1]),
    ], true);

  // Convex, concave, and many-sided.
  c
    ..drawPath(polygon([10.3, 8.6, 52.7, 14.2, 40.1, 47.9]), fill(light))
    ..drawPath(
      polygon([
        60.5,
        6.2,
        60.5,
        46.7,
        72.1,
        46.7,
        72.1,
        20.3,
        98.8,
        20.3,
        98.8,
        6.2,
      ]),
      fill(glass),
    )
    ..drawPath(
      polygon([
        for (var i = 0; i < 40; i++) ...[
          130.4 + math.cos(i * math.pi / 20) * 18.7,
          27.3 + math.sin(i * math.pi / 20) * 18.7,
        ],
      ]),
      fill(light),
    )
    // A comb, translucent, built with moveTo and lineTo.
    ..drawPath(
      Path()
        ..moveTo(160.2, 8.1)
        ..lineTo(230.6, 8.1)
        ..lineTo(230.6, 46.4)
        ..lineTo(222.3, 46.4)
        ..lineTo(222.3, 20.7)
        ..lineTo(210.9, 20.7)
        ..lineTo(210.9, 46.4)
        ..lineTo(199.4, 46.4)
        ..lineTo(199.4, 20.7)
        ..lineTo(187.8, 20.7)
        ..lineTo(187.8, 46.4)
        ..lineTo(160.2, 46.4)
        ..close(),
      fill(glass),
    )
    // Slivers thinner than a pixel.
    ..drawPath(polygon([10.2, 60.3, 90.7, 60.6, 90.7, 61.0]), fill(light))
    ..drawPath(polygon([10.4, 66.1, 10.9, 66.1, 50.3, 92.8]), fill(light))
    // Two disjoint contours in one path.
    ..drawPath(
      Path()
        ..addPolygon(const [
          Offset(100.3, 60.2),
          Offset(130.8, 64.4),
          Offset(112.6, 90.1),
        ], true)
        ..addPolygon(const [
          Offset(140.1, 61.7),
          Offset(170.5, 61.7),
          Offset(158.3, 92.6),
        ], true),
      fill(glass),
    );

  // Paths the display list draws as other calls: a filled rect built from
  // lines, a stroked closed rect, a stroked open rect (stays a path), and a
  // two-point line.
  final stroke = Paint()
    ..color = light
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3.5;
  c
    ..drawPath(
      polygon([180.3, 108.6, 230.7, 108.6, 230.7, 124.2, 180.3, 124.2]),
      fill(glass),
    )
    ..drawPath(
      Path()..addRect(const Rect.fromLTWH(10.6, 148.3, 40.4, 20.7)),
      stroke,
    )
    ..drawPath(
      Path()
        ..moveTo(60.4, 148.6)
        ..lineTo(100.7, 148.6)
        ..lineTo(100.7, 169.2)
        ..lineTo(60.4, 169.2),
      stroke,
    )
    ..drawPath(
      Path()
        ..moveTo(110.3, 150.2)
        ..lineTo(170.6, 166.9),
      stroke,
    );

  // Overlapping contours and a pentagram resolve into simple rings before
  // triangulating. The oval path draws as an oval, and the stroked triangle
  // as a stroke strip.
  c
    ..drawPath(
      Path()
        ..addPolygon(const [
          Offset(180.2, 60.4),
          Offset(230.1, 60.4),
          Offset(205.2, 95.7),
        ], true)
        ..addPolygon(const [
          Offset(190.6, 70.3),
          Offset(240.3, 70.3),
          Offset(215.1, 100.4),
        ], true),
      fill(glass),
    )
    ..drawPath(
      polygon([
        for (var i = 0; i < 5; i++) ...[
          40 + math.cos(i * 4 * math.pi / 5 - math.pi / 2) * 18,
          125 + math.sin(i * 4 * math.pi / 5 - math.pi / 2) * 18,
        ],
      ]),
      fill(light),
    )
    ..drawPath(
      Path()..addOval(const Rect.fromLTWH(70.4, 108.3, 40.2, 30.6)),
      fill(light),
    )
    ..drawPath(
      polygon([130.2, 108.4, 170.6, 112.3, 150.1, 140.8]),
      Paint()
        ..color = light
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );

  // Holes: a ring under even-odd, the same ring under nonzero with the hole
  // wound the other way, a ring wound the same way twice under nonzero
  // (solid), and translucent overlapping discs in one path.
  List<Offset> square(double x0, double y0, double x1, double y1) => [
    Offset(x0, y0),
    Offset(x1, y0),
    Offset(x1, y1),
    Offset(x0, y1),
  ];
  c
    ..drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addPolygon(square(10.3, 180.4, 60.6, 230.2), true)
        ..addPolygon(square(24.7, 194.1, 46.2, 216.8), true),
      fill(light),
    )
    ..drawPath(
      Path()
        ..addPolygon(square(70.2, 180.6, 120.5, 230.3), true)
        ..addPolygon(square(84.6, 194.3, 106.1, 216.7).reversed.toList(), true),
      fill(glass),
    )
    ..drawPath(
      Path()
        ..addPolygon(square(130.4, 180.2, 180.1, 230.7), true)
        ..addPolygon(square(144.3, 194.8, 166.2, 216.4), true),
      fill(glass),
    )
    ..drawPath(
      Path()
        ..addPolygon([
          for (var i = 0; i < 32; i++)
            Offset(
              205.3 + math.cos(i * math.pi / 16) * 18.2,
              198.6 + math.sin(i * math.pi / 16) * 18.2,
            ),
        ], true)
        ..addPolygon([
          for (var i = 0; i < 32; i++)
            Offset(
              222.1 + math.cos(i * math.pi / 16) * 18.2,
              218.4 + math.sin(i * math.pi / 16) * 18.2,
            ),
        ], true),
      fill(glass),
    );
}

// Stroked polygon paths: every join and cap, closed and open contours,
// translucent strokes crossing themselves, thin and hairline widths, and
// miter limits.
void _paintCurves(Canvas c) {
  c.drawColor(const Color(0xFF1E2430), BlendMode.srcOver);
  Paint fill(Color color) => Paint()..color = color;
  Paint stroke(
    Color color,
    double width, {
    StrokeJoin join = StrokeJoin.miter,
    StrokeCap cap = StrokeCap.butt,
  }) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeJoin = join
    ..strokeCap = cap;
  Path scaled(Path path, double s, double dx, double dy) => path.transform(
    Float64List.fromList([s, 0, 0, 0, 0, s, 0, 0, 0, 0, 1, 0, dx, dy, 0, 1]),
  );

  // Smoothly joined cubics and cubics with cusps, unit sized and scaled
  // up as a game draws them.
  final head = Path()
    ..moveTo(0, -0.3)
    ..cubicTo(-0.5, -0.3, -0.7, -0.6, -0.7, -1)
    ..cubicTo(-0.7, -1.3, -0.3, -2, 0, -2)
    ..cubicTo(0.3, -2, 0.7, -1.3, 0.7, -1)
    ..cubicTo(0.7, -0.6, 0.5, -0.3, 0, -0.3)
    ..close();
  final body = Path()
    ..moveTo(0, -0.3)
    ..cubicTo(0.2, -0.3, 0.4, -0.2, 0.4, 0.2)
    ..cubicTo(0.4, 0.4, 0.25, 1, 0, 1)
    ..cubicTo(0.6, 1, 0.9, 1.4, 0.9, 1.8)
    ..cubicTo(0.9, 2.6, 0.35, 3.1, 0, 3.1)
    ..cubicTo(-0.35, 3.1, -0.9, 2.6, -0.9, 1.8)
    ..cubicTo(-0.9, 1.4, -0.6, 1, 0, 1)
    ..cubicTo(-0.25, 1, -0.4, 0.4, -0.4, 0.2)
    ..cubicTo(-0.4, -0.2, -0.2, -0.3, 0, -0.3)
    ..close();
  c
    ..drawPath(scaled(head, 22, 30, 50), fill(const Color(0xFFD9534F)))
    ..drawPath(scaled(head, 22, 30, 50), stroke(const Color(0xFF5A1F1D), 1.3))
    ..drawPath(scaled(body, 14, 80, 12), fill(const Color(0xFF5BC0DE)))
    ..drawPath(
      scaled(body, 14, 80, 12),
      stroke(const Color(0xFF1B4F5E), 0.8, join: StrokeJoin.round),
    );

  // Quads, a pie slice of conics and a mixed contour.
  c.drawPath(
    Path()
      ..moveTo(110, 20)
      ..quadraticBezierTo(150, 0, 150, 40)
      ..quadraticBezierTo(150, 70, 120, 60)
      ..close(),
    fill(const Color(0xC0F0AD4E)),
  );
  c.drawPath(
    Path()
      ..moveTo(200, 40)
      ..arcTo(const Rect.fromLTWH(165, 5, 70, 70), -0.4, 2.1, false)
      ..close(),
    fill(const Color(0xFF8E7CC3)),
  );
  c.drawPath(
    Path()
      ..moveTo(160, 90)
      ..lineTo(200, 90)
      ..quadraticBezierTo(240, 90, 240, 120)
      ..conicTo(240, 150, 205, 150, 0.6)
      ..lineTo(175, 140)
      ..cubicTo(150, 130, 150, 110, 160, 90)
      ..close(),
    fill(const Color(0xFF6ABF69)),
  );

  // Ovals and rounded rects, which draw as shapes, and a rotated oval and
  // rounded rect, which draw as paths.
  c
    ..drawPath(
      Path()..addOval(const Rect.fromLTWH(12, 100, 50, 30)),
      fill(const Color(0xA0FFFFFF)),
    )
    ..drawPath(
      Path()..addRRect(
        RRect.fromLTRBR(70, 100, 140, 130, const Radius.circular(9)),
      ),
      stroke(const Color(0xFFFFD54F), 3),
    );
  final rotation = Float64List.fromList([
    0.8, 0.6, 0, 0, -0.6, 0.8, 0, 0, 0, 0, 1, 0, 60, 150, 0, 1, //
  ]);
  c
    ..drawPath(
      (Path()..addOval(const Rect.fromLTWH(-30, -12, 60, 24))).transform(
        rotation,
      ),
      fill(const Color(0xFFE57373)),
    )
    ..drawPath(
      (Path()..addRRect(
            RRect.fromLTRBR(-5, -30, 75, -8, const Radius.circular(6)),
          ))
          .transform(rotation),
      stroke(const Color(0xFF81C784), 2.5, join: StrokeJoin.round),
    )
    // Two concentric ovals in one path stroke as a path.
    ..drawPath(
      Path()
        ..addOval(const Rect.fromLTWH(150, 160, 60, 60))
        ..addOval(const Rect.fromLTWH(160, 170, 40, 40)),
      stroke(const Color(0xFFB0BEC5), 1),
    );

  // Strokes along curves, with wide strokes on tight turns, caps, an arc, a
  // translucent self-crossing loop, and thin and hairline curves.
  c
    ..drawPath(
      Path()
        ..moveTo(15, 180)
        ..cubicTo(40, 140, 70, 230, 100, 185),
      stroke(const Color(0xFFFFB74D), 7, cap: StrokeCap.round),
    )
    ..drawPath(
      Path()
        ..moveTo(110, 240)
        ..quadraticBezierTo(130, 170, 150, 240),
      stroke(const Color(0xFF4DB6AC), 14, join: StrokeJoin.bevel),
    )
    ..drawPath(
      Path()..addArc(const Rect.fromLTWH(20, 200, 70, 50), 0.3, 2.4),
      stroke(const Color(0xFF9575CD), 6, cap: StrokeCap.square),
    )
    ..drawPath(
      Path()
        ..moveTo(170, 235)
        ..cubicTo(260, 180, 140, 170, 230, 245),
      stroke(const Color(0x9040C0FF), 9, cap: StrokeCap.round),
    )
    ..drawPath(
      Path()
        ..moveTo(215, 165)
        ..cubicTo(250, 150, 230, 210, 250, 220)
        ..lineTo(235, 250),
      stroke(const Color(0xFFFFFFFF), 0.5, join: StrokeJoin.miter),
    )
    ..drawPath(
      Path()
        ..moveTo(8, 245)
        ..quadraticBezierTo(60, 215, 105, 250),
      stroke(const Color(0xFFFFFFFF), 0),
    );
}

void _paintStrokes(Canvas c) {
  c.drawColor(const Color(0xFF2A2F3A), BlendMode.srcOver);
  const light = Color(0xFFF0E68C);
  const glass = Color(0x8040C0FF);
  Paint stroke(
    Color color,
    double width, {
    StrokeJoin join = StrokeJoin.miter,
    StrokeCap cap = StrokeCap.butt,
    double? miterLimit,
  }) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeJoin = join
      ..strokeCap = cap;
    if (miterLimit != null) paint.strokeMiterLimit = miterLimit;
    return paint;
  }

  Path line(List<double> xy, {bool close = false}) {
    final path = Path()..moveTo(xy[0], xy[1]);
    for (var i = 2; i + 1 < xy.length; i += 2) {
      path.lineTo(xy[i], xy[i + 1]);
    }
    if (close) path.close();
    return path;
  }

  // Zigzags with each join and cap.
  var x = 12.3;
  for (final join in StrokeJoin.values) {
    for (final cap in StrokeCap.values) {
      c.drawPath(
        line([x, 30.2, x + 9.6, 10.4, x + 16.1, 34.7, x + 22.8, 14.9]),
        stroke(light, 4.5, join: join, cap: cap),
      );
      x += 27.1;
    }
  }

  // Closed polygons, a triangle and a concave arrow.
  var cx = 14.6;
  for (final join in StrokeJoin.values) {
    c
      ..drawPath(
        line([cx, 78.3, cx + 22.4, 52.1, cx + 30.9, 80.6], close: true),
        stroke(light, 5, join: join),
      )
      ..drawPath(
        line([
          cx + 40.2, 52.7, cx + 66.1, 66.3, cx + 40.2, 79.8, //
          cx + 48.5, 66.3,
        ], close: true),
        stroke(glass, 3.5, join: join),
      );
    cx += 82.4;
  }

  // Translucent strokes crossing themselves and folding back, which must
  // blend once where they overlap.
  c
    ..drawPath(
      line([12.4, 96.3, 70.8, 128.5, 70.8, 96.3, 12.4, 128.5]),
      stroke(glass, 7, join: StrokeJoin.round, cap: StrokeCap.round),
    )
    ..drawPath(
      line([84.2, 112.6, 140.7, 112.6, 92.3, 116.1]),
      stroke(glass, 8, join: StrokeJoin.round, cap: StrokeCap.square),
    )
    ..drawPath(
      line([150.1, 98.4, 196.6, 98.4, 196.6, 128.2, 150.1, 128.2], close: true),
      stroke(const Color(0x80FF6040), 9, join: StrokeJoin.bevel),
    )
    ..drawPath(
      line([206.3, 96.1, 244.8, 128.9, 244.8, 96.1, 206.3, 128.9]),
      stroke(glass, 5, join: StrokeJoin.miter, cap: StrokeCap.butt),
    );

  // Thin strokes, which widen to a pixel and fade, and a hairline.
  var ty = 142.4;
  for (final width in [0.0, 0.3, 0.7, 1.0, 1.6]) {
    c.drawPath(
      line([10.2, ty, 60.7, ty + 6.3, 110.4, ty + 1.2, 150.9, ty + 9.8]),
      stroke(light, width, join: StrokeJoin.round),
    );
    ty += 9.7;
  }

  // Sharp turns under the default miter limit and a larger one.
  c
    ..drawPath(
      line([170.2, 150.3, 205.6, 158.4, 170.2, 166.5]),
      stroke(light, 5),
    )
    ..drawPath(
      line([170.2, 176.3, 205.6, 184.4, 170.2, 192.5]),
      stroke(light, 5, miterLimit: 12),
    );

  // Two contours in one path, one open and one closed, a reversal with a
  // round join, and collinear points.
  c
    ..drawPath(
      line([14.3, 206.2, 52.6, 218.4, 30.1, 240.7])..addPolygon(const [
        Offset(64.2, 204.6),
        Offset(98.7, 214.3),
        Offset(80.4, 244.1),
      ], true),
      stroke(light, 3, join: StrokeJoin.round, cap: StrokeCap.round),
    )
    ..drawPath(
      line([112.4, 224.3, 168.9, 224.3, 126.2, 224.3]),
      stroke(glass, 10, join: StrokeJoin.round, cap: StrokeCap.butt),
    )
    ..drawPath(
      line([180.2, 206.5, 200.4, 216.6, 220.6, 226.7, 244.1, 206.5]),
      stroke(light, 4, join: StrokeJoin.bevel, cap: StrokeCap.square),
    );
}

void _drawSprite(Canvas canvas, Sprites sprites, Atlas atlas, int i) {
  canvas
    ..save()
    ..transform(
      _spriteMatrix(
        sprites.x[i],
        sprites.y[i],
        sprites.angle[i],
        sprites.scale[i],
      ),
    )
    ..drawImageRect(
      atlas.image,
      _cellRect(sprites.cell[i]),
      _spriteDst,
      _spritePaint,
    )
    ..restore();
}

class BenchApp extends StatefulWidget {
  const BenchApp({super.key, required this.atlas});
  final Atlas atlas;

  @override
  State<BenchApp> createState() => _BenchAppState();
}

class _Phase {
  _Phase(this.mode, this.count);
  final Mode mode;
  final int count;
  final List<int> paintMicros = [];
  final List<int> buildMicros = [];
  final List<int> rasterMicros = [];
}

double _mean(List<int> values) =>
    values.isEmpty ? 0 : values.reduce((a, b) => a + b) / values.length;

double _percentile(List<int> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  return sorted[((sorted.length - 1) * p).round()].toDouble();
}

class _BenchAppState extends State<BenchApp>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final List<_Phase> _phases = [
    for (final count in _counts.split(',').map(int.parse))
      for (final mode in Mode.values)
        if (_modes.isEmpty || _modes.split(',').contains(_modeName(mode)))
          _Phase(mode, count),
  ];
  int _phaseIndex = 0;
  int _frameInPhase = 0;
  Sprites? _sprites;
  Size _area = Size.zero;
  Duration _last = Duration.zero;
  final ValueNotifier<int> _repaint = ValueNotifier(0);
  bool _done = false;
  Timer? _heartbeat;

  _Phase get _phase => _phases[_phaseIndex];

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _ticker = createTicker(_tick)..start();
    // Frames stop while the window is covered; this says whether a stall is
    // that or a hang.
    _heartbeat = Timer.periodic(const Duration(seconds: 5), (_) {
      debugPrint(
        'CANVAS_BENCH heartbeat phase=$_phaseIndex frame=$_frameInPhase '
        'lifecycle=${SchedulerBinding.instance.lifecycleState?.name} '
        'frames_enabled=${SchedulerBinding.instance.framesEnabled}',
      );
    });
  }

  void _onTimings(List<FrameTiming> timings) {
    if (_done || _frameInPhase <= _warmupFrames) return;
    for (final timing in timings) {
      _phase.buildMicros.add(timing.buildDuration.inMicroseconds);
      _phase.rasterMicros.add(timing.rasterDuration.inMicroseconds);
    }
  }

  void _tick(Duration elapsed) {
    if (_done || _area.isEmpty) return;
    final dt = math.min((elapsed - _last).inMicroseconds / 1e6, 1 / 30);
    _last = elapsed;
    _sprites ??= Sprites(_phase.count, _area);
    _sprites!.step(dt, _area);
    _frameInPhase++;
    if (_frameInPhase > _warmupFrames + _measuredFrames) {
      _report(_phase);
      if (_phaseIndex + 1 == _phases.length) {
        _finish();
        return;
      }
      final nextCount = _phases[_phaseIndex + 1].count;
      if (nextCount != _phase.count) _sprites = null;
      _phaseIndex++;
      _frameInPhase = 0;
      _sprites ??= Sprites(_phase.count, _area);
      _sprites!.step(0, _area);
    }
    _repaint.value++;
  }

  void _report(_Phase phase) {
    debugPrint(
      'CANVAS_BENCH mode=${_modeName(phase.mode)} n=${phase.count} '
      'paint_us=${_mean(phase.paintMicros).round()} '
      'build_us=${_mean(phase.buildMicros).round()} '
      'build_p90_us=${_percentile(phase.buildMicros, 0.9).round()} '
      'raster_us=${_mean(phase.rasterMicros).round()} '
      'raster_p90_us=${_percentile(phase.rasterMicros, 0.9).round()} '
      'frames=${phase.rasterMicros.length}'
      '${phase.mode == Mode.adapterRect || phase.mode == Mode.adapterMixed ? ' (${_adapter.stats})' : ''}',
    );
  }

  void _finish() {
    _done = true;
    final json = [
      for (final phase in _phases)
        {
          'mode': _modeName(phase.mode),
          'n': phase.count,
          'paint_us': _mean(phase.paintMicros).round(),
          'build_us': _mean(phase.buildMicros).round(),
          'raster_us': _mean(phase.rasterMicros).round(),
          'raster_p90_us': _percentile(phase.rasterMicros, 0.9).round(),
        },
    ];
    debugPrint('CANVAS_BENCH_JSON ${jsonEncode(json)}');
    if (!_stay) exit(0);
  }

  void _onPainted(int micros) {
    if (_frameInPhase > _warmupFrames && !_done) {
      _phase.paintMicros.add(micros);
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _heartbeat?.cancel();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFF101418),
        child: LayoutBuilder(
          builder: (context, constraints) {
            _area = constraints.biggest;
            return Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _SpritePainter(this),
                    willChange: true,
                  ),
                ),
                Positioned(
                  left: 12,
                  top: 12,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _repaint,
                    builder: (context, _, _) => Text(
                      _done
                          ? 'done'
                          : '${_modeName(_phase.mode)}  n=${_phase.count}',
                      style: const TextStyle(
                        color: Color(0xFFFFFFFF),
                        fontSize: 16,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SpritePainter extends CustomPainter {
  _SpritePainter(this.state) : super(repaint: state._repaint);
  final _BenchAppState state;

  @override
  void paint(Canvas canvas, Size size) {
    final sprites = state._sprites;
    if (sprites == null || state._done) return;
    final watch = Stopwatch()..start();
    paintSprites(
      state._phase.mode,
      sprites,
      state.widget.atlas,
      canvas,
      Offset.zero & size,
    );
    state._onPainted(watch.elapsedMicroseconds);
  }

  @override
  bool shouldRepaint(_SpritePainter oldDelegate) => true;
}
