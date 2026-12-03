// The first text slice's demo: one paragraph through Scene's text lanes
// under zoom, rotation and perspective, beside Flutter's own rendering of
// the same font bytes; its outlines stroked; and its glyphs extruded into a
// lit mesh under a custom .fmat.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene/scene.dart';
import 'package:scene_world_3d/src/canvas/canvas_renderer.dart';
import 'package:scene_world_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_world_3d/src/canvas/path_contours.dart';
import 'package:flutter_scene_3d/src/canvas/scene_canvas.dart';
import 'package:scene_world_3d/src/canvas/stroke_paths.dart';
import 'package:scene_world_3d/src/text/text_geometry.dart';
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart' as vm;
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/canvas_types.dart';
import 'package:flutter_scene/canvas.dart' show CanvasRendererRendering;

const double _paragraphSize = 16;
const double _paragraphWidth = 300;

// The paragraph in spans, two of them decorated.
const List<(String, bool, bool)> _demoSpans = [
  ('Sphinx of black quartz, ', false, false),
  ('judge my vow', true, false),
  ('. The five boxing wizards jump ', false, false),
  ('quickly', false, true),
  ('. Pack my box with five dozen liquor jugs!', false, false),
];

TextLayout _demoLayout(FontCollection fonts) => TextLayout(fonts, [
  for (final (text, underline, strike) in _demoSpans)
    StyledText(
      text,
      TextRunStyle(
        size: _paragraphSize,
        color: 0xffeef2ff,
        underline: underline,
        strikethrough: strike,
      ),
    ),
], maxWidth: _paragraphWidth);

ui.Paragraph _demoParagraph(String family) {
  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(fontFamily: family, fontSize: _paragraphSize),
  );
  for (final (text, underline, strike) in _demoSpans) {
    builder
      ..pushStyle(
        ui.TextStyle(
          color: const Color(0xffeef2ff),
          decoration: underline
              ? ui.TextDecoration.underline
              : (strike ? ui.TextDecoration.lineThrough : null),
        ),
      )
      ..addText(text)
      ..pop();
  }
  return builder.build()
    ..layout(const ui.ParagraphConstraints(width: _paragraphWidth));
}

/// The extruded word in a lit scene, and the node that turns it.
Future<(Scene, Node)> _demoScene(
  FontCollection fonts,
  String boldFamily,
) async {
  final face = await loadFmatMaterial('assets/extruded_text.fmat');
  final word = TextLayout(fonts, [
    StyledText(
      'Scene',
      TextRunStyle(family: boldFamily, size: 64, weight: 700),
    ),
  ]);
  final walls = PhysicallyBasedMaterial()
    ..baseColorFactor = vm.Vector4(0.08, 0.09, 0.12, 1)
    ..metallicFactor = 0.2
    ..roughnessFactor = 0.45;
  // Depth is in mesh units, a fifth of the cap height here.
  final mesh = TextGeometry.extrude(
    word,
    depth: 0.22,
    scale: 0.02,
    material: face,
    sideMaterial: walls,
    bevel: const TextBevel.round(0.035, segments: 4),
  );
  final w = word.width * 0.02, h = word.height * 0.02;
  // The mesh faces +z with +x to its right, toward the camera.
  final turn = Node()
    ..add(
      Node(
        mesh: mesh,
        localTransform: vm.Matrix4.translationValues(-w / 2, h / 2, 0.11),
      ),
    );
  final scene = Scene()
    ..add(turn)
    ..directionalLight = DirectionalLight(
      direction: vm.Vector3(-0.4, -0.6, 1),
      intensity: 4,
    );
  return (scene, turn);
}

vm.Matrix4 _turn(double t) =>
    vm.Matrix4.rotationY(-math.sin(t * 0.7) * 0.7)
      ..rotateX(-math.sin(t * 0.43) * 0.25);

final PerspectiveCamera _camera = PerspectiveCamera(
  position: vm.Vector3(0, 0.3, 4.2),
  target: vm.Vector3(0, 0, 0),
);

/// Renders each panel offscreen at moments through the animation and
/// writes PNGs to [dir], for checking the demo without a display.
Future<void> captureDemo({
  required FontCollection fonts,
  required String flutterFamily,
  required String boldFamily,
  required String dir,
}) async {
  final layout = _demoLayout(fonts);
  final paragraph = _demoParagraph(flutterFamily);
  final time = ValueNotifier<double>(0);
  final painters = {
    'lanes': _ParagraphPainter(time, layout, paragraph, compat: false),
    'compat': _ParagraphPainter(time, layout, paragraph, compat: true),
    'outline': _OutlinePainter(time, layout),
  };
  const size = Size(640, 400);
  Future<void> write(String name, void Function(Canvas) draw) async {
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder));
    final image = await recorder.endRecording().toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    debugPrint('TEXT_LAB capture $dir/$name.png');
  }

  for (final t in [0.5, 4.0, 11.5, 15.0, 21.5]) {
    time.value = t;
    for (final entry in painters.entries) {
      // Several draws at the same moment, so the router settles as it would
      // over frames.
      for (var k = 0; k < DrawList2D.atlasSettleDraws; k++) {
        final recorder = ui.PictureRecorder();
        entry.value.paint(Canvas(recorder), size);
        recorder.endRecording().dispose();
      }
      await write('${entry.key}_t$t', (canvas) {
        canvas.drawColor(const Color(0xff11131a), BlendMode.src);
        entry.value.paint(canvas, size);
      });
    }
  }
  final (scene, turn) = await _demoScene(fonts, boldFamily);
  await Scene.preload(canvas: true);
  for (final t in [0.0, 2.2]) {
    turn.localTransform = _turn(t);
    // A few renders, so assets that load on first use are in.
    for (var k = 0; k < 4; k++) {
      final recorder = ui.PictureRecorder();
      scene.render(
        _camera,
        Canvas(recorder),
        viewport: Offset.zero & size,
        pixelRatio: 1,
      );
      recorder.endRecording().dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await write('extruded_t$t', (canvas) {
      canvas.drawColor(const Color(0xff11131a), BlendMode.src);
      scene.render(
        _camera,
        canvas,
        viewport: Offset.zero & size,
        pixelRatio: 1,
      );
    });
  }
}

/// The demo, given the font both stacks draw with.
class TextDemo extends StatefulWidget {
  const TextDemo({
    super.key,
    required this.fonts,
    required this.flutterFamily,
    required this.boldFamily,
  });

  final FontCollection fonts;

  /// The family the same font bytes are registered under with Flutter.
  final String flutterFamily;

  /// The family of the extruded word.
  final String boldFamily;

  @override
  State<TextDemo> createState() => _TextDemoState();
}

class _TextDemoState extends State<TextDemo>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _time = ValueNotifier(0);
  late final TextLayout _layout = _demoLayout(widget.fonts);
  late final ui.Paragraph _paragraph = _demoParagraph(widget.flutterFamily);
  Scene? _scene;
  Node? _word;
  String? _error;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) {
      _time.value = elapsed.inMicroseconds / 1e6;
    })..start();
    _buildScene();
  }

  Future<void> _buildScene() async {
    try {
      final (scene, word) = await _demoScene(widget.fonts, widget.boldFamily);
      if (!mounted) return;
      setState(() {
        _scene = scene;
        _word = word;
      });
    } catch (error, stack) {
      debugPrint('TEXT_LAB demo scene failed: $error\n$stack');
      if (mounted) setState(() => _error = '$error');
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  Widget _panel(String title, Widget child) => Expanded(
    child: Container(
      margin: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: const Color(0xff11131a),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(child: child),
          Positioned(
            left: 10,
            top: 8,
            child: Text(
              title,
              style: const TextStyle(color: Color(0xff8890a8), fontSize: 12),
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final painters = (
      lanes: _ParagraphPainter(_time, _layout, _paragraph, compat: false),
      compat: _ParagraphPainter(_time, _layout, _paragraph, compat: true),
      outline: _OutlinePainter(_time, _layout),
    );
    return ColoredBox(
      color: const Color(0xff07080c),
      child: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                _panel(
                  'Scene text (atlas and exact-area curves)',
                  CustomPaint(painter: painters.lanes),
                ),
                _panel(
                  'Flutter Paragraph, same font bytes (compatibility mode)',
                  CustomPaint(painter: painters.compat),
                ),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                _panel(
                  'Glyph outlines as geometry, stroked',
                  CustomPaint(painter: painters.outline),
                ),
                _panel(
                  'Extruded, face under a custom .fmat',
                  _error != null
                      ? Center(
                          child: Text(
                            _error!,
                            style: const TextStyle(color: Color(0xffff6b6b)),
                          ),
                        )
                      : _scene == null
                      ? const SizedBox()
                      : SceneView(
                          _scene!,
                          camera: _camera,
                          onTick: (elapsed, _) => _word!.localTransform = _turn(
                            elapsed.inMicroseconds / 1e6,
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The paragraph's transform at time [t]: a zoom from 8 px per em to a few
/// hundred and back, a rest at a small size, a full turn, then a tilt in
/// perspective. Returns the 2D affine part and an optional perspective
/// transform applied after it.
({double scale, double angle, double tilt, String phase}) _motion(double t) {
  final cycle = t % 24;
  if (cycle < 10) {
    // 8 px per em is half the paragraph's 16; 400 px is 25 times it.
    final u = cycle < 5 ? cycle / 5 : (10 - cycle) / 5;
    final eased = u * u * (3 - 2 * u);
    final scale = 0.5 * math.pow(50, eased).toDouble();
    return (scale: scale, angle: 0, tilt: 0, phase: 'zoom');
  }
  if (cycle < 13) return (scale: 0.75, angle: 0, tilt: 0, phase: 'rest');
  if (cycle < 19) {
    final u = (cycle - 13) / 6;
    return (
      scale: 1.6,
      angle: 2 * math.pi * u * u * (3 - 2 * u),
      tilt: 0,
      phase: 'rotate',
    );
  }
  final u = (cycle - 19) / 5;
  return (
    scale: 1.6,
    angle: 0,
    tilt: math.sin(u * math.pi) * 1.15,
    phase: 'perspective',
  );
}

final DrawList2D _list = DrawList2D();
// One renderer per panel, so each keeps targets of its own size.
final CanvasRenderer _laneRenderer = CanvasRenderer();
final CanvasRenderer _outlineRenderer = CanvasRenderer();
final SceneCanvas _sceneCanvas = SceneCanvas();

class _ParagraphPainter extends CustomPainter {
  _ParagraphPainter(
    this.time,
    this.layout,
    this.paragraph, {
    required this.compat,
  }) : super(repaint: time);

  final ValueNotifier<double> time;
  final TextLayout layout;
  final ui.Paragraph paragraph;
  final bool compat;

  @override
  void paint(Canvas canvas, Size size) {
    final m = _motion(time.value);
    final dpr =
        ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1;
    // Keep the first line's middle at the panel's center while zooming.
    final focusX = _paragraphWidth * 0.32, focusY = _paragraphSize * 0.8;
    final c = math.cos(m.angle), s = math.sin(m.angle);
    final a = c * m.scale, b = s * m.scale;
    final tx = size.width / 2 - (a * focusX - b * focusY);
    final ty = size.height / 2 - (b * focusX + a * focusY);
    // The tilt turns the plane about the panel's horizontal center line,
    // seen from a camera a panel width away.
    vm.Matrix4? perspective;
    if (m.tilt != 0) {
      final cx = size.width / 2, cy = size.height / 2;
      perspective = vm.Matrix4.translationValues(cx, cy, 0)
        ..multiply(vm.Matrix4.identity()..setEntry(3, 2, -1 / size.width))
        ..multiply(vm.Matrix4.rotationX(m.tilt))
        ..multiply(vm.Matrix4.translationValues(-cx, -cy, 0));
    }

    if (compat) {
      _sceneCanvas.begin(canvas, size, pixelRatio: dpr);
      if (perspective != null) {
        _sceneCanvas.transform(Float64List.fromList(perspective.storage));
      }
      _sceneCanvas
        ..transform(
          Float64List.fromList([
            a,
            b,
            0,
            0,
            -b,
            a,
            0,
            0,
            0,
            0,
            1,
            0,
            tx,
            ty,
            0,
            1,
          ]),
        )
        ..drawParagraph(paragraph, Offset.zero);
      _sceneCanvas.end();
      return;
    }

    _list
      ..reset()
      ..devicePixelRatio = dpr
      ..transform(a, b, -b, a, tx, ty)
      // The router reads the list's affine transform only, so text the
      // renderer tilts in perspective takes the curve lane explicitly.
      ..drawText(
        layout,
        lane: perspective != null ? TextLane.curves : TextLane.auto,
      );
    _laneRenderer.render(
      _list,
      canvas,
      Offset.zero & size,
      pixelRatio: dpr,
      transform: perspective,
    );
    final lane = perspective != null
        ? TextLane.curves
        : (_list.routedLane(layout, 0) ?? TextLane.curves);
    final label =
        (ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 11))
              ..pushStyle(ui.TextStyle(color: const Color(0xff9aa3bd)))
              ..addText(
                '${m.phase}  ${(m.scale * _paragraphSize * dpr).toStringAsFixed(1)} px/em  '
                '${lane.name} lane',
              ))
            .build()
          ..layout(ui.ParagraphConstraints(width: size.width));
    canvas.drawParagraph(label, Offset(10, size.height - 22));
  }

  @override
  bool shouldRepaint(covariant _ParagraphPainter old) => false;
}

class _OutlinePainter extends CustomPainter {
  _OutlinePainter(this.time, this.layout) : super(repaint: time);

  final ValueNotifier<double> time;
  final TextLayout layout;
  late final List<List<PathContour>> _contours = [
    for (final outline in layout.outlines()) pathContoursOfOutline(outline),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value;
    final dpr =
        ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1;
    final scale = 2.2 + 0.9 * math.sin(t * 0.5);
    final angle = math.sin(t * 0.3) * 0.12;
    final c = math.cos(angle) * scale, s = math.sin(angle) * scale;
    final cx = _paragraphWidth / 2, cy = layout.height / 2;
    final tx = size.width / 2 - (c * cx - s * cy);
    final ty = size.height / 2 - (s * cx + c * cy);
    _list
      ..reset()
      ..devicePixelRatio = dpr
      ..transform(c, s, -s, c, tx, ty)
      ..drawText(
        layout,
        color: const Rgba.fromArgb32(0x30eef2ff),
        lane: TextLane.curves,
      );
    // A stroke 1.25 device pixels wide, whatever the zoom.
    final width = 1.25 / (scale * dpr);
    for (final contours in _contours) {
      final strip = strokeContours(
        contours,
        width: width,
        join: StrokeJoin2D.round,
        cap: StrokeCap2D.butt,
        miterLimit: 4,
        scale: scale * dpr,
      );
      // ignore: invalid_use_of_internal_member
      _list.drawTriangleStripComponents(strip, 0.55, 0.8, 1, 1);
    }
    _outlineRenderer.render(_list, canvas, Offset.zero & size, pixelRatio: dpr);
  }

  @override
  bool shouldRepaint(covariant _OutlinePainter old) => false;
}
