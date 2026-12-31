import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart'
    show Color, FontWeight, Offset, Size, TextPainter, TextSpan, TextStyle;
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'game.dart';

/// What each quality tier means for this game, all in one place.
///
/// Nothing here changes play. Low is a look of its own, a screen print of flat
/// inks with its shadows drawn as shapes, and it lights no pixel and renders no
/// shadow map to get there.
class Look {
  Look(this.tier);

  final RenderQualityTier tier;

  bool get isPrint => tier == RenderQualityTier.low;
  double get pixelRatio => tier.pick(low: 1.5, medium: 2, high: 3);

  // What the engine draws.
  int get shadowMap => tier.pick(low: 512, medium: 1024, high: 2048);
  double get shadowBlur => tier.pick(low: 0, medium: 0.08, high: 0.22);
  double get occlusion => tier.pick(low: 0, medium: 0.9, high: 1.25);
  double get bloom => tier.pick(low: 0, medium: 0.16, high: 0.22);
  double get tiltShift => tier.pick(low: 0, medium: 0, high: 1);
  double get grain => tier.pick(low: 0, medium: 0.012, high: 0.012);
  double get vignette => tier.pick(low: 0, medium: 0.08, high: 0.12);
  int get skyFace => tier.pick(low: 32, medium: 64, high: 128);

  // What the game adds.
  int get reflections => tier.pick(low: 4, medium: 14, high: 26);
  int get clouds => tier.pick(low: 0, medium: 5, high: 7);
  int get glints => tier.pick(low: 0, medium: 14, high: 34);
  int get motes => tier.pick(low: 0, medium: 18, high: 46);
  int get stars => tier.pick(low: 45, medium: 110, high: 230);
  int get ripples => tier.pick(low: 1, medium: 2, high: 4);
  int get droplets => tier.pick(low: 4, medium: 8, high: 14);
  int get rays => tier.pick(low: 12, medium: 20, high: 28);

  AntiAliasingMode get antiAliasing => tier.pick(
    low: AntiAliasingMode.fxaa,
    medium: AntiAliasingMode.smaa,
    high: Scene.isAntiAliasingModeSupported(AntiAliasingMode.msaa)
        ? AntiAliasingMode.msaa
        : AntiAliasingMode.smaa,
  );
  DirectionalShadowFilter get shadowFilter => tier.pick(
    low: DirectionalShadowFilter.bilinearPcf,
    medium: DirectionalShadowFilter.bilinearPcf,
    high: DirectionalShadowFilter.pcss,
  );
}

/// Slabs from one dawn to the next.
const double slabsPerDay = 72;

final _dawnSun = Vector3(-0.5, 0.78, 1), _lowSun = Vector3(1, 0.42, 0.02);
final _highSun = Vector3(-0.2, 1.2, 1), _noonSun = Vector3(0.35, 2.1, 0.8);
final _goldSun = Vector3(1, 0.72, 0.35), _moon = Vector3(-0.62, 1.05, 0.72);

/// The day, as the time, the strength of the sun or moon, of the sky's own
/// light and of the night, the color of the light and of ink, and where the
/// light comes from. The sun and the moon trade places while neither is
/// shining, so the light changes sides without a cut.
final _hours = [
  (0.0, 5.0, 0.62, 0.0, 0xFFE6CC, 0x4B3D55, _dawnSun),
  (0.17, 5.0, 0.68, 0.0, 0xFFF3E0, 0x2C4658, _highSun),
  (0.34, 5.2, 0.7, 0.0, 0xFFFBEE, 0x1C4254, _noonSun),
  (0.52, 5.2, 0.62, 0.0, 0xFFD3A0, 0x542A36, _goldSun),
  (0.67, 3.4, 1.25, 0.25, 0xFFB09C, 0xFBE4E0, _lowSun),
  (0.735, 0.0, 2.3, 0.7, 0xFFB09C, 0xEFE0EC, _lowSun),
  (0.736, 0.0, 2.3, 0.7, 0xD2DEFF, 0xEFE0EC, _moon),
  (0.82, 4.4, 3.4, 1.0, 0xD2DEFF, 0xDCE6FF, _moon),
  (0.91, 4.0, 3.0, 1.0, 0xD2DEFF, 0xDCE6FF, _moon),
  (0.958, 0.0, 0.8, 0.45, 0xD2DEFF, 0xF6ECF2, _moon),
  (0.959, 0.0, 0.8, 0.45, 0xFFE6CC, 0xF6ECF2, _dawnSun),
];

/// The sky at each of those hours, from the foot of the frame, which is water,
/// to the top of it.
const List<List<int>> _skies = [
  [0xBFBAD6, 0xDCC5CE, 0xF8D8C0, 0xEBD2D6, 0xC6C8E6],
  [0x9CC3CE, 0xBBD9DB, 0xEEF1E0, 0xCFE4EA, 0x9FC8E2],
  [0x6FB3B8, 0x9ED2CC, 0xE3F0DC, 0xA9D8E4, 0x72B2DC],
  [0xB08A92, 0xDB9F86, 0xFFCF8C, 0xF4B78E, 0xC596A4],
  [0x4A4272, 0x77588C, 0xDE8E92, 0x9468A2, 0x484484],
  [0x2B2C58, 0x413F78, 0x8C6294, 0x4E4482, 0x282A5E],
  [0x2B2C58, 0x413F78, 0x8C6294, 0x4E4482, 0x282A5E],
  [0x141C3E, 0x1F2D58, 0x3A4E82, 0x253463, 0x0F1738],
  [0x1A2146, 0x2A3562, 0x50588E, 0x303A6C, 0x141B40],
  [0x54547E, 0x86789E, 0xD0A2B0, 0x968CBA, 0x666AA0],
  [0x54547E, 0x86789E, 0xD0A2B0, 0x968CBA, 0x666AA0],
];

Vector3 _linear(int color) => Color(0xFF000000 | color).toLinearRgb();

/// One moment of the day, blended from the hours on either side of it.
class _Hour {
  _Hour(double days) : at = days - days.floor() {
    var i = _hours.length - 1;
    while (_hours[i].$1 > at) {
      i--;
    }
    final j = (i + 1) % _hours.length;
    final a = _hours[i], b = _hours[j];
    final t = Ease.inOutSine((at - a.$1) / ((j == 0 ? 1 : b.$1) - a.$1));
    double mix(double from, double to) => from + (to - from) * t;
    Vector3 blend(Vector3 from, Vector3 to) => from + (to - from) * t;
    power = mix(a.$2, b.$2);
    ambient = mix(a.$3, b.$3);
    night = mix(a.$4, b.$4);
    light = blend(_linear(a.$5), _linear(b.$5));
    ink = blend(_linear(a.$6), _linear(b.$6));
    toLight = blend(a.$7, b.$7)..normalize();
    sky = [
      for (var c = 0; c < 5; c++)
        blend(_linear(_skies[i][c]), _linear(_skies[j][c])),
    ];
  }

  /// The time as a fraction of a day that starts at dawn.
  final double at;
  late final double power, ambient, night;
  late final Vector3 light, ink, toLight;
  late final List<Vector3> sky;

  /// A color between the foot (0) and the top (1) of the frame.
  Vector3 skyAt(double up, {required bool isPrint}) {
    if (isPrint) {
      // Two flat inks, with only as much of a blend as a wide roller leaves.
      return sky[1] + (sky[3] - sky[1]) * smoothstep(0.45, 0.72, up);
    }
    final place = saturate(up) * 4;
    final i = min(place.floor(), 3);
    final t = place - i;
    Vector3 stop(int at) => sky[at.clamp(0, 4)];
    // A cubic B-spline, since blending the stops pair by pair would leave a
    // visible crease at each one.
    return (stop(i - 1) * pow(1 - t, 3).toDouble() +
            stop(i) * (4 - 6 * t * t + 3 * t * t * t) +
            stop(i + 1) * (1 + 3 * t + 3 * t * t - 3 * t * t * t) +
            stop(i + 2) * (t * t * t)) /
        6;
  }
}

/// Stone colors from the bottom of the cairn up, four slabs apart, so the walk
/// through them takes one day and suits the light it is seen in.
final List<Vector3> _stoneColors = [
  for (final color in const [
    0xDCD0BC, 0xD0AF99, 0xC59C9A, // dawn, sand and clay
    0xA596A9, 0x8E9BAA, 0x94A9A6, // morning, heather and slate
    0xB4BDAA, 0xCFCBB8, 0xD6C6A8, // noon, sage and limestone
    0xD2B399, 0xC49C8C, 0xB08E8E, // golden hour, terracotta and rust
    0xA48FA0, 0x9C93AE, 0x9FA6C0, // dusk, plum and indigo
    0xB2BDD2, 0xCAD0DC, 0xDAD4D2, // night, moonstone and pearl
  ])
    _linear(color),
];

Vector3 _stoneColor(int index) {
  final place = index / 4;
  final from = _stoneColors[place.floor() % _stoneColors.length];
  final to = _stoneColors[place.ceil() % _stoneColors.length];
  final color = from + (to - from) * (place - place.floor());
  return color * (1 + 0.09 * _quirk(index, 2.4));
}

/// A fixed oddity between -1 and 1 for slab [index], one per [seed].
double _quirk(int index, double seed) => sin(index * seed + seed);
double _yawOf(int index) => index < 3 ? 0 : 0.022 * _quirk(index, 7.3);

/// The type set into the scene. The system font, painted once to a texture.
class Lettering {
  Lettering._(this._texture, this._glyphs);

  final Texture2D _texture;
  final Map<String, Rect2D> _glyphs;

  static const List<String> _words = ['STONES PLACED', 'BEST', 'A NEW BEST'];

  static Future<Lettering> paint() async {
    const size = 150.0, small = 72.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final glyphs = <String, Rect2D>{};
    var x = 4.0, y = 4.0;
    for (final text in [...'0123456789CAIRN'.split(''), ..._words]) {
      final isWord = text.length > 1;
      final fontSize = isWord ? small : size;
      final painter = TextPainter(
        textDirection: ui.TextDirection.ltr,
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: const Color(0xFFFFFFFF),
            fontSize: fontSize,
            fontWeight: isWord ? FontWeight.w400 : FontWeight.w300,
            letterSpacing: isWord ? 14 : 0,
          ),
        ),
      )..layout();
      if (x + painter.width > 1016) (x, y) = (4, y + size);
      painter.paint(canvas, Offset(x, y));
      // Capitals and digits have no descenders, so a glyph is the box from the
      // cap height down to the baseline.
      final base =
          y +
          painter.computeDistanceToActualBaseline(ui.TextBaseline.alphabetic);
      final cap = base - fontSize * 0.735;
      glyphs[text] = Rect2D.fromLTRB(x, cap, x + painter.width, base + 1);
      x += painter.width + 8;
      painter.dispose();
    }
    final image = await recorder.endRecording().toImage(1024, 1024);
    final texture = await Texture2D.fromImage(image);
    image.dispose();
    return Lettering._(texture, glyphs);
  }

  double widthOf(String glyph, double height) {
    final box = _glyphs[glyph]!;
    return height * box.width / box.height;
  }

  /// Draws the part of [glyph] between [from] and [to], fractions of its height
  /// from the top, with its foot at [y] and its middle at [x].
  void draw(
    DrawList2D list,
    String glyph,
    double x,
    double y,
    double height,
    Rgba color, {
    double from = 0,
    double to = 1,
  }) {
    if (to <= from || color.a <= 0) return;
    final box = _glyphs[glyph]!;
    final half = widthOf(glyph, height) / 2;
    list.drawTextureRect(
      _texture.gpuTexture,
      Rect2D.fromLTRB(
        box.left,
        box.top + box.height * from,
        box.right,
        box.top + box.height * to,
      ),
      Rect2D.fromLTRB(
        x - half,
        y - height * (1 - from),
        x + half,
        y - height * (1 - to),
      ),
      color: color,
      filter: CanvasFilter.mipmapped,
    );
  }
}

/// A row of letters standing on the water. Each rises out of it on its own.
class _Cards {
  _Cards(int count) : rise = List.filled(count, 0);

  /// How far each card has come up, 1 when it stands on the surface.
  List<double> rise;
  List<String> glyphs = const [];
  double height = 1;
  double gap = 0;

  /// Where the row stands, right of and away from the cairn as seen on screen.
  double right = 0, away = 0;
  bool get isUp => rise.any((value) => value > 0.001);

  void each(Lettering type, void Function(String glyph, double x, double r) f) {
    // Digits share one width, so a counting number does not jitter.
    double widthOf(String glyph) => glyph == ' '
        ? height * 0.3
        : type.widthOf('0123456789'.contains(glyph) ? '0' : glyph, height);
    var x = -gap * (glyphs.length - 1) / 2;
    for (final glyph in glyphs) {
      x -= widthOf(glyph) / 2;
    }
    for (var i = 0; i < glyphs.length; i++) {
      final width = widthOf(glyphs[i]);
      final isShown = rise[i] > 0.001 && glyphs[i] != ' ';
      if (isShown) f(glyphs[i], x + width / 2, rise[i]);
      x += width + gap;
    }
  }
}

const double _elevation = 35 * pi / 180;
final double _cosE = cos(_elevation), _sinE = sin(_elevation);
const double _cameraDistance = 60;

/// A flat layer standing in the scene, hidden by whatever is in front of it. It
/// draws in world units, x to the right and y down.
///
/// With a [key], it draws again only when the key changes, and costs nothing
/// while it does not.
final class _Layer extends Node {
  _Layer(
    String name,
    void Function(DrawList2D list) draw, {
    this.key,
    bool isLight = true,
  }) : _canvas = CanvasLayer(space: CanvasSpace.world, sceneReferred: isLight),
       _list = DrawList2DComponent(
         onDraw: draw,
         pixelsPerUnit: 1,
         retained: key != null,
       ),
       super(name: name) {
    addComponent(_canvas);
    add(Node2D()..addComponent(_list));
  }

  final Object? Function()? key;
  final DrawList2DComponent _list;
  final CanvasLayer _canvas;
  Object? _drawn;

  /// Whether colors are light in the scene, or ink kept exactly as given. Ink
  /// costs a full-screen pass of its own.
  set isLight(bool value) => _canvas.sceneReferred = value;

  void refresh() {
    final now = key?.call();
    if (now == null || now == _drawn) return;
    _drawn = now;
    _list.invalidate();
  }
}

/// Everything on screen but the menus. Reads the [Game] each frame and never
/// changes it.
class World {
  World(this.game, this.type) {
    _buildStage();
    scene.renderQuality
      ..adaptive = true
      ..changes.addListener(_onQualityChanged);
    _applyLook();
    update(0);
  }

  final Game game;
  final Lettering type;
  final Scene scene = Scene();

  /// The logical size of the view, which decides how the cairn is framed.
  Size viewSize = const Size(1280, 800);

  /// Leaves out shake, sway, slow motion and the closing orbit.
  bool reducedMotion = false;

  /// Eases the camera back while a menu is open.
  bool isPaused = false;

  /// Whether to show the marker that teaches the timing.
  bool showHint = false;

  /// The best score before this run, which stands on the gauge as a flag.
  int bestToBeat = 0;

  /// Called as a stone lands, or as a miss leaves the hand.
  void Function(Drop drop)? onImpact;

  Look look = Look(RenderQualitySettings.platformDefaultTier);
  _Hour _hour = _Hour(0);
  double _day = 0, _paintedDay = -1, _bakedDay = 0, _sinceBake = 0;

  /// The text color that suits the hour, and a sheet of its sky for menus.
  Color get ink => _inkAt(1).toColor();
  Color get paper => _ink(_hour.sky[3], 1).toColor();

  final Node _camera = Node(name: 'Camera');
  final OrthographicProjection _lens = OrthographicProjection(far: 170);
  final DirectionalLight _sun = DirectionalLight(
    shadowCascadeCount: 1,
    // The stones touch, so without these a seam would shadow itself in steps.
    shadowNormalBias: 0.05,
    shadowDepthBias: 0.06,
  );
  final GradientSkySource _skyLight = GradientSkySource(sunSharpness: 60);
  final ShadowCatcherMaterial _catcher = ShadowCatcherMaterial(aoStrength: 0);
  late final Node _waterShadow = Node(
    name: 'WaterShadow',
    mesh: Mesh(PlaneGeometry(width: 90, depth: 90), _catcher),
  );
  late final MeshGeometry _backdropMesh = _buildBackdrop();
  late final Node _backdrop = _still(
    'Backdrop',
    Mesh(_backdropMesh, UnlitMaterial()),
  )..position = Vector3(0, 0, -160);

  late final Texture2D _grain = _buildGrain();
  final List<PhysicallyBasedMaterial> _stones = [];
  late final PhysicallyBasedMaterial _stone = _buildStone();
  late final PhysicallyBasedMaterial _baseStone = _buildStone()
    ..setBaseColor(const Color(0xFFB5ADAE).toRgba());

  // The printed look inks each side of the stones in one flat tone.
  final List<UnlitMaterial> _inks = [for (final _ in _sides) UnlitMaterial()];
  final List<UnlitMaterial> _baseInks = [UnlitMaterial(), UnlitMaterial()];
  final UnlitMaterial _mirror = UnlitMaterial()..alphaMode = AlphaMode.blend;
  final UnlitMaterial _baseMirror = UnlitMaterial()
    ..alphaMode = AlphaMode.blend;

  /// Holds what sways together, the cairn and all that rides on it.
  final Node _stack = Node(name: 'Stack');
  final Node _cairn = Node(name: 'Cairn');
  late final Node _reflection = _still('Reflection', null);
  late final List<Node> _base = _buildBase();
  late final _Stone _top = _Stone('TopSlab', _buildStone());
  late final _Stone _sliding = _Stone('SlidingSlab', _stone);
  late final List<_Offcut> _offcuts = [
    for (var i = 0; i < 6; i++)
      _Offcut(_Stone('Offcut$i', _buildStone()..alphaMode = AlphaMode.blend)),
  ];
  int _nextOffcut = 0;

  // Whatever has no key moves on its own and draws every frame.
  late final _Layer _starLayer = _Layer('Stars', _drawStars);
  late final _Layer _sky = _Layer('Sky', _drawSky);
  late final _Layer _air = _Layer('Air', _drawAir);
  late final _Layer _water = _Layer('Water', _drawWater);
  late final _Layer _shade = _Layer('Shade', _drawShade, key: _shadeKey);
  late final _Layer _seam = _Layer('Seam', _drawSeam);
  late final _Layer _face = _Layer('Face', _drawFace);
  late final _Layer _spray = _Layer('Spray', _drawSpray);
  // Ink, so these skip exposure and tone mapping where that pass is affordable.
  late final _Layer _gauge = _Layer(
    'Gauge',
    _drawGauge,
    key: _gaugeKey,
    isLight: false,
  );
  final _Cards _title = _Cards(5)..glyphs = 'CAIRN'.split('');
  final List<_Cards> _summary = [_Cards(1), _Cards(1), _Cards(6)];
  late final List<_Cards> _rows = [_title, ..._summary];
  late final List<_Layer> _cardLayers = [
    for (final row in _rows)
      _Layer(
        'Cards',
        (list) => _drawCards(list, row),
        key: () => (Object.hashAll(row.rise), row.height, _count, _paintedDay),
        isLight: false,
      ),
  ];
  late final List<_Layer> _layers = [
    _starLayer, _sky, _air, _water, _shade, _seam, _face, _spray, _gauge, //
    ..._cardLayers,
  ];

  int _shownSlabs = 0;
  Slab? _shownTop;

  Phase? _shownPhase;
  Drop? _shownDrop;
  double _time = 0, _phaseTime = 0;

  /// Plays the opening again from its first frame.
  void replayOpening() => _shownPhase = null;

  void update(double dt) {
    _time += dt;
    _phaseTime += dt;
    _followGame();
    _motion.update(dt);
    _moveStones(dt);
    _moveCamera(dt);
    _paintHour();
    _moveMarks(dt);
    _adoptLook(dt);
    for (final layer in _layers) {
      layer.refresh();
    }
  }

  // --- Building ---

  static Node _still(String name, Mesh? mesh) =>
      Node(name: name, mesh: mesh)..shadowCastingMode = ShadowCastingMode.off;

  void _buildStage() {
    scene.directionalLight = _sun;
    _camera
      ..addComponent(CameraComponent(projection: _lens, activateOnMount: true))
      ..addAll([_backdrop, _starLayer, _sky, _air]);
    _starLayer.position = Vector3(0, 0, -159);
    _sky.position = Vector3(0, 0, -158);
    _air.position = Vector3(0, 0, -_cameraDistance + 5);
    // These lie flat, facing straight up.
    for (final layer in [_water, _shade, _seam, _face]) {
      layer.rotation = Quaternion.axisAngle(Vector3(1, 0, 0), -pi / 2);
    }
    _water.position = Vector3(0, 0.014, 0);
    _shade.position = Vector3(0, 0.008, 0);
    _stack.addAll([_cairn, _top.node, _sliding.node, _seam, _face]);
    _stack.addAll([_base[0], _base[1]]);
    scene.addAll([_camera, _stack, _base[2], _reflection, _waterShadow]);
    scene.addAll([_water, _shade, _gauge, _spray, ..._cardLayers]);
    scene.addAll([for (final offcut in _offcuts) offcut.stone.node]);
  }

  // Two courses give the round base a softened rim. The third is the lower one
  // again, seen in the water.
  List<Node> _buildBase() => [
    for (final (y, height, radius, rim) in const [
      (0.125, 0.25, 2.78, 2.74),
      (0.285, 0.07, 2.74, 2.64),
      (-0.16, 0.32, 2.7, 2.78),
    ])
      Node(
        name: 'Base',
        mesh: Mesh(
          CylinderGeometry(
            bottomRadius: radius,
            topRadius: rim,
            height: height,
            radialSegments: 64,
            bottomCap: false,
            topCap: y > 0.2,
          ),
          _baseMirror,
        ),
      )..position = Vector3(0, y, 0),
  ];

  PhysicallyBasedMaterial _buildStone() {
    final material = PhysicallyBasedMaterial(baseColorTexture: _grain)
      ..metallicFactor = 0
      ..roughnessFactor = 0.78;
    _stones.add(material);
    return material;
  }

  /// One mesh for [slabs], each with its place in the cairn. A null center
  /// stands it at the origin for a node to move.
  Mesh _meshOf(Iterable<(Slab, int)> slabs, Material stone, {bool at = true}) {
    final isPrint = look.isPrint;
    final builders = [
      for (var i = 0; i < (isPrint ? _sides.length : 1); i++)
        GeometryBuilder(deduplicate: false),
    ];
    for (final (slab, i) in slabs) {
      final center = at ? Vector3(slab.x, slab.middle, slab.z) : Vector3.zero();
      final yaw = at ? _yawOf(i) : 0.0;
      isPrint
          ? _addPrint(builders, slab, i, center, yaw)
          : _addSlab(builders[0], slab, i, center, yaw);
    }
    return Mesh.primitives(
      primitives: [
        for (final (i, builder) in builders.indexed)
          MeshPrimitive(builder.build(), isPrint ? _inks[i] : stone),
      ],
    );
  }

  /// Rebuilds the mesh of [stone] when [slab] is not the one it already shows.
  void _show(_Stone stone, Slab slab, int index) {
    final shape = (slab.width, slab.height, slab.depth, index, look.isPrint);
    if (shape == stone.shape) return;
    stone.shape = shape;
    stone.node.mesh = _meshOf([(slab, index)], stone.material, at: false);
  }

  void _rebuildCairn() {
    final slabs = game.slabs;
    // In play the foot of a tall cairn is far below the frame. The ending
    // brings all of it back.
    final isWhole = game.phase != Phase.playing || slabs.length < _inFrame;
    final from = isWhole ? 0 : slabs.length - _inFrame;
    _cairn.mesh = _meshOf([
      for (var i = from; i < slabs.length - 1; i++) (slabs[i], i),
    ], _stone);
    _show(_top, game.top, slabs.length - 1);
    _isWhole = from == 0;
    if (!_isWhole) return;
    final mirror = GeometryBuilder(deduplicate: false);
    // Deepest first, so nearer stones blend over the ones behind them.
    for (var i = min(slabs.length, look.reflections) - 1; i >= 0; i--) {
      _addReflection(mirror, slabs[i], i);
    }
    _reflection.mesh = Mesh(mirror.build(), _mirror);
  }

  static const int _inFrame = 42;
  bool _isWhole = true;

  // --- Quality ---

  bool _lookIsStale = false;
  double _sinceLook = 1, _sinceStale = 0, _tilt = 0;

  void _onQualityChanged() =>
      _lookIsStale = scene.renderQuality.effectiveTier != look.tier;

  // Swaps the look at a calm moment, just after a stone lands or outside a run,
  // where a change of shadow does not catch the eye. A device that is struggling
  // cannot wait for the player long, though.
  void _adoptLook(double dt) {
    _sinceLook = min(1, _sinceLook + dt / 0.6);
    final isCalm = game.phase != Phase.playing || _sinceImpact < 0.1;
    _sinceStale = _lookIsStale ? _sinceStale + dt : 0;
    if (_lookIsStale && (isCalm || _sinceStale > 0.8)) _applyLook();
    // The strengths ease over, so what the new look adds fades in.
    final polish = Ease.inOutSine(_sinceLook), night = _hour.night;
    scene.ambientOcclusion.intensity = look.occlusion * polish;
    scene.postProcess
      ..bloom.intensity = look.bloom * (1 + 0.6 * night) * polish
      ..vignette.intensity = look.vignette * polish;
    final open = game.phase == Phase.title ? 0.25 : 1.0;
    _tilt = damp(_tilt, look.tiltShift * open, 0.35, dt);
    // Stars should stay points, so the lens closes down after dark.
    scene.depthOfField.blurScale = _tilt * 2.2 * (1 - 0.8 * night);
  }

  void _applyLook() {
    _lookIsStale = false;
    _sinceLook = 0;
    look = Look(scene.renderQuality.effectiveTier);
    final isPrint = look.isPrint;
    scene.renderQuality.maxPixelRatio = look.pixelRatio;
    scene.antiAliasingMode = look.antiAliasing;
    _sun
      ..castsShadow = !isPrint
      ..shadowMapResolution = look.shadowMap
      ..shadowSoftness = look.shadowBlur
      ..shadowFilter = look.shadowFilter
      ..angularRadius = 0.02;
    scene.ambientOcclusion
      ..enabled = look.occlusion > 0
      ..method = look.tier == RenderQualityTier.high
          ? AmbientOcclusionMethod.groundTruth
          : AmbientOcclusionMethod.obscurance
      ..radius = 0.5;
    scene.postProcess
      ..bloom.enabled = look.bloom > 0
      ..bloom.threshold = 1.05
      ..vignette.enabled = look.vignette > 0
      // Just enough noise to keep the pale gradients from banding.
      ..filmGrain.enabled = look.grain > 0
      ..filmGrain.intensity = look.grain;
    scene.depthOfField
      ..enabled = look.tiltShift > 0
      ..focusDistance = _cameraDistance
      ..focusRange = 5
      ..fStop = 1.4;
    // Flat inks take no light, so the print has no use for a baked sky.
    scene.skyEnvironment = isPrint
        ? null
        : SkyEnvironment(
            _skyLight,
            faceResolution: look.skyFace,
            equirectWidth: look.skyFace * 4,
          );
    for (final layer in [_gauge, ..._cardLayers]) {
      layer.isLight = isPrint;
    }
    _waterShadow.visible = !isPrint;
    _air.visible = look.motes > 0;
    for (var i = 0; i < 2; i++) {
      _base[i].mesh!.primitives.first.material = isPrint
          ? _baseInks[i]
          : _baseStone;
    }
    _shownTop = null;
    _paintedDay = -1;
  }

  // --- The hour ---

  void _paintHour() {
    if ((_day - _paintedDay).abs() < 0.0004) return;
    _paintedDay = _day;
    _hour = _Hour(_day);
    final Vector3 light = _hour.light, foot = _hour.sky[1];
    final power = _hour.power;
    _sun
      ..color = light
      ..intensity = power;
    scene.environmentIntensity = _hour.ambient;
    _catcher
      ..shadowColor = const Rgba(0.25, 0.18, 0.34)
      ..shadowIntensity = 0.4 * min(1, power / 4);
    _mirror.baseColorFactor = _shaded(light, min(1, 0.35 + 0.16 * power));
    _baseMirror.baseColorFactor = _shaded(foot, 0.4)..w = 0.42;
    _skyLight
      ..zenithColor = _hour.sky[4]
      ..horizonColor = _hour.sky[2]
      ..groundColor = _hour.sky[0]
      ..sunDirection = _hour.toLight
      ..sunColor = light * (0.4 * power);
    _inkSides();
    final colors = Float32List(_backdropRows * 2 * 4);
    for (var i = 0; i < _backdropRows * 2; i++) {
      final up = (i ~/ 2) / (_backdropRows - 1);
      // A little brighter on the side the sun is on.
      final glow = look.isPrint ? 1.0 : (i.isEven ? 1.04 : 0.97);
      final color = _hour.skyAt(up, isPrint: look.isPrint);
      colors.setAll(i * 4, _shaded(color, glow).storage);
    }
    _backdropMesh.updateColors(colors);
  }

  // The light on each side, worked out once here instead of for every pixel.
  void _inkSides() {
    if (!look.isPrint) return;
    final toLight = _toLight;
    final around = (_hour.sky[2] + _hour.sky[4]) * (0.36 * _hour.ambient);
    Vector4 tone(int side) {
      final lit = max(0.0, _sides[side].dot(toLight)) * _hour.power * 0.24;
      return _shaded(around + _hour.light * lit, 1);
    }

    for (var side = 0; side < _sides.length; side++) {
      _inks[side].baseColorFactor = tone(side);
    }
    for (final (i, side) in const [3, 0].indexed) {
      final color = tone(side)..multiply(Vector4(0.56, 0.52, 0.55, 1));
      _baseInks[i].baseColorFactor = color;
    }
  }

  // The light turns with the closing orbit, as if the cairn stood on a
  // turntable, so the side in view is always the lit one.
  Vector3 get _toLight => Matrix3.rotationY(_turn).transformed(_hour.toLight);

  static Rgba _ink(Vector3 linear, double alpha) {
    double encode(double v) => pow(max(0, v), 1 / 2.2).toDouble();
    return Rgba(
      encode(linear.x),
      encode(linear.y),
      encode(linear.z),
      saturate(alpha),
    );
  }

  Rgba _inkAt(double alpha) => _ink(_hour.ink, alpha);

  /// Warm light by day, and brighter against the dark.
  Rgba _glow(double alpha, [double strength = 1]) {
    final power = strength * (1.12 + 0.3 * _hour.night);
    return Rgba(power, power * 0.93, power * 0.8, saturate(alpha));
  }

  // --- Following the game ---

  void _followGame() {
    if (game.phase != _shownPhase) {
      final isFirst = _shownPhase == null;
      _shownPhase = game.phase;
      _phaseTime = 0;
      switch (game.phase) {
        case Phase.title:
          _raiseTitle(isFirst: isFirst);
        case Phase.playing:
          _beginRun();
        case Phase.over:
          _finishRun();
          _rebuildCairn();
      }
    }
    final drop = game.lastDrop;
    final isNew = drop != null && drop != _shownDrop;
    final steps = game.slabs.length - _shownSlabs;
    if (!identical(game.top, _shownTop)) {
      _shownTop = game.top;
      _shownSlabs = game.slabs.length;
      _rebuildCairn();
    }
    final isOne = steps == 1 || steps == 0 && game.phase == Phase.over;
    if (isNew && isOne) {
      _act(drop);
    } else if (isNew || drop == null && steps != 0) {
      _rest();
    }
    _shownDrop = drop;
  }

  void _rest() {
    _motion.remove(_fall);
    _lift = 0;
    _settle = _roll = 1;
    _streak = 0;
    _sinceImpact = 10;
    _shownScore = game.score;
    for (final offcut in _offcuts) {
      offcut.stone.node.visible = false;
    }
  }

  // --- Choreography ---

  // Advanced from update rather than mounted on a node. A mounted component
  // ticks while the frame is being painted, too late for a callback to change
  // a widget, and stones report their landing through one.
  final TimelineComponent _motion = TimelineComponent();
  static final EaseCurve _overshoot = Ease.outBackBy(0.16);

  /// Plays moves given as when they start, how long they take, their curve and
  /// what they move.
  Timeline _play(List<(double, double, EaseCurve, void Function(double))> all) {
    final timeline = Timeline();
    for (final (start, duration, ease, move) in all) {
      timeline.tween(
        start: start,
        duration: duration,
        ease: ease,
        onUpdate: move,
      );
    }
    _motion.play(timeline);
    return timeline;
  }

  Timeline _fall = Timeline(), _cards = Timeline(), _scenery = Timeline();
  Timeline _orbit = Timeline();
  double _arrival = 0, _topArrival = 0;
  double _gaugeUp = 0, _constellation = 0, _count = 0, _turn = 0;

  // The opening. The cairn comes down onto the water, the ring it makes
  // spreads, and the letters stand up out of it one by one.
  void _raiseTitle({required bool isFirst}) {
    _constellation = 0;
    _sinkCards(_summary);
    final gauge = _gaugeUp, from = isFirst ? 9.0 : 0.0;
    final letters = isFirst ? 1.45 : 0.45;
    _scenery = _play([
      (0, 0.5, Ease.inQuad, (t) => _gaugeUp = gauge * (1 - t)),
    ]);
    _cards = _play([
      (0.35, 0.55, Ease.inCubic, (t) => _arrival = from * (1 - t)),
      (0.7, 0.45, Ease.inCubic, (t) => _topArrival = from * (1 - t)),
      for (var i = 0; i < 5; i++)
        (letters + i * 0.09, 0.7, _overshoot, (t) => _title.rise[i] = t),
    ]);
    if (!isFirst) return;
    _ripples.clear();
    _sinceLap = 1;
    _motion.play(
      Timeline()
        ..at(0.9, () {
          _sink.impulse(-1.6);
          _ripples.add(_Ripple(0, 0, 2.9, 4.5, 3.2, 1));
        })
        ..at(1.15, () {
          _squash.impulse(-4.5);
          _sink.impulse(-0.8);
        }),
    );
  }

  void _beginRun() {
    for (final timeline in [_cards, _scenery, _orbit]) {
      _motion.remove(timeline);
    }
    _arrival = _topArrival = _constellation = 0;
    _didPassBest = false;
    _roll = _sweep = 1;
    _shownScore = _rolledFrom = 0;
    _sinkCards(_rows);
    final from = _gaugeUp;
    _scenery = _play([
      (0.25, 1.1, Ease.outExpo, (t) => _gaugeUp = max(from, t)),
    ]);
  }

  void _sinkCards(List<_Cards> rows) => _play([
    for (final row in rows)
      for (final (i, from) in row.rise.indexed)
        (i * 0.035, 0.3, Ease.inBack, (t) => row.rise[i] = from * (1 - t)),
  ]);

  // The ending. The gauge measures the cairn, the count rolls up on cards that
  // stand in the water, and a new best is written in the sky.
  void _finishRun() {
    final [number, caption, record] = _summary;
    number.glyphs = '${game.score}'.split('');
    caption.glyphs = const ['STONES PLACED'];
    record.glyphs = game.isNewBest
        ? const ['A NEW BEST']
        : ['BEST', ' ', ...'${game.best}'.split('')];
    for (final row in _summary) {
      row.rise = List.filled(row.glyphs.length, 0);
    }
    _cards = _play([
      for (final (row, start) in [(number, 1.1), (caption, 1.6), (record, 2.4)])
        for (var i = 0; i < row.glyphs.length; i++)
          (start + i * 0.08, 0.7, _overshoot, (t) => row.rise[i] = t),
      (1.25, 1.3, Ease.outCubic, (t) => _count = game.score * t),
    ]);
    final isBest = game.isNewBest;
    _scenery = _play([
      (0.9, 1.6, Ease.inOutCubic, (t) => _sweep = t),
      (2.2, 2.4, Ease.inOutSine, (t) => _constellation = isBest ? t : 0),
    ]);
    if (reducedMotion) return;
    _orbit = _play([(1.2, 22, Ease.inOutSine, (t) => _turn = 2 * pi * t)]);
  }

  // --- Dropping a stone ---

  double _lift = 0, _settle = 1, _sinceImpact = 10, _sinceSlab = 0;
  int _streak = 0, _slidingFor = 0;
  Drop? _landing;
  final Spring _squash = Spring.withResponse(
    response: 0.26,
    dampingRatio: 0.38,
    value: 1,
  );
  final Spring _sink = Spring.withResponse(response: 0.3, dampingRatio: 0.4);
  final Spring _lean = Spring.withResponse(response: 0.34, dampingRatio: 0.16);
  final Spring _kick = Spring.withResponse(response: 0.4, dampingRatio: 0.5);
  final Wiggle _swayX = Wiggle(seed: 3, frequency: 0.35, amplitude: 0.006);
  final Wiggle _swayZ = Wiggle(seed: 8, frequency: 0.3, amplitude: 0.006);

  // A breath up, a fast fall, then the weight arrives.
  void _act(Drop drop) {
    _motion.remove(_fall);
    _landing = drop;
    if (drop.offcut case final piece?) {
      final offcut = _offcuts[_nextOffcut++ % _offcuts.length];
      _show(offcut.stone, piece, drop.index);
      offcut.begin(drop, piece, isMiss: game.phase == Phase.over);
    }
    if (game.phase == Phase.over) return onImpact?.call(drop);
    _sinceImpact = 10;
    const high = Game.hover + 0.07;
    _fall = _play([
      (0, 0.06, Ease.outQuad, (t) => _lift = Game.hover + 0.07 * t),
      (0.06, 0.09, Ease.inQuad, (t) => _lift = high * (1 - (_settle = t))),
    ]);
    _fall.onComplete = () => _impact(drop);
  }

  void _impact(Drop drop) {
    _sinceImpact = 0;
    _squash.impulse(-4.2);
    _sink.impulse(-0.9);
    if (!reducedMotion) _kick.impulse(-1.5);
    _streak = drop.isPerfect ? game.streak : 0;
    if (drop.offcut case final piece? when !reducedMotion) {
      final cut = drop.alongX ? piece.width : piece.depth;
      _lean.impulse(drop.side * (0.03 + 0.09 * cut));
    }
    _rolledFrom = _shownScore;
    _shownScore = game.score;
    _play([(0, 0.42, Ease.inOutCubic, (t) => _roll = t)]);
    if (bestToBeat > 0 && game.score == bestToBeat + 1) {
      _didPassBest = true;
      _flag.impulse(7);
      _play([(0, 1.3, Ease.inOutCubic, (t) => _sweep = t)]);
    }
    onImpact?.call(drop);
  }

  void _moveStones(double dt) {
    _sinceImpact += dt;
    // A miss hangs for a beat as the slab passes the edge.
    final isMiss = game.phase == Phase.over && !reducedMotion;
    scene.timeScale = isMiss ? 0.28 + 0.72 * Ease.inQuad(_phaseTime / 0.5) : 1;

    final top = game.top, up = Vector3(0, 1, 0);
    // The taller it stands, the more it gives.
    final give = reducedMotion ? 0.0 : min(1.0, top.top / 22);
    final lean = _lean.update(dt) * 0.35;
    final alongX = _landing?.alongX ?? true;
    final roll = (alongX ? -lean : 0) + _swayX.update(dt) * give;
    final pitch = (alongX ? 0 : lean) + _swayZ.update(dt) * give;
    _stack
      ..rotation = Quaternion.euler(0, pitch, roll)
      ..position = up * (_sink.update(dt) + _arrival);

    // A perfect drop slides the last hair into place as it falls.
    final from = _landing?.slab ?? top;
    final slip = _landing?.isPerfect ?? false ? 1 - _settle : 0.0;
    final squash = _squash.update(dt), wide = 1 + (1 - squash) * 0.35;
    _top.node
      ..scale = Vector3(wide, squash, wide)
      ..rotation = Quaternion.axisAngle(
        up,
        _yawOf(game.slabs.length - 1) * _settle,
      )
      ..position = Vector3(
        top.x + (from.x - top.x) * slip,
        top.bottom + top.height / 2 * squash + _lift + _topArrival,
        top.z + (from.z - top.z) * slip,
      );

    final slab = game.sliding;
    _sliding.node.visible = slab != null;
    if (slab != null) {
      _show(_sliding, slab, game.slabs.length);
      _sinceSlab = _slidingFor == game.slabs.length ? _sinceSlab + dt : 0;
      _slidingFor = game.slabs.length;
      // Drops in from a little higher, so it arrives instead of appearing.
      final enter = 0.55 * (1 - Ease.outCubic(_sinceSlab / 0.35));
      _sliding.node.position = Vector3(slab.x, slab.middle + enter, slab.z);
    }
    for (final offcut in _offcuts) {
      if (offcut.update(dt)) _splash(offcut);
    }
    // Nothing is mirrored until there is something to mirror.
    _reflection.visible = _isWhole && _arrival < 0.1;
    _base[2].visible = _arrival < 0.1;
    _seam.position = Vector3(top.x, top.bottom + 0.015, top.z);
    _face.position = Vector3(top.x, top.top + 0.012, top.z);
  }

  // --- Camera ---

  double _yaw = pi / 4, _aspect = 1.6;
  final Spring _focus = Spring.withResponse(response: 0.9, dampingRatio: 0.85);
  final Spring _zoom = Spring.withResponse(response: 1);
  final Spring _pan = Spring.withResponse(response: 1.1);

  bool get _isTall => _aspect < 1;

  /// The size to draw the sky's furniture by, held in on a narrow screen.
  double get _skyUnit => _zoom.value * min(1, _aspect * 1.15);

  void _moveCamera(double dt) {
    _aspect = viewSize.width / max(1.0, viewSize.height);
    final top = game.top.top;
    var height = max(9.6, 8.3 / _aspect);
    var focus = max(top - height * 0.02, height * 0.13);
    var pan = 0.0;
    if (game.phase == Phase.title) focus = height * (_isTall ? 0.02 : -0.02);
    if (game.phase == Phase.over) {
      // Pulls back until the whole cairn fits, beside the words on a wide
      // screen and below them on a tall one. Heights on screen shrink by the
      // cosine of the camera's angle, and the round base adds a little.
      final rise = top * _cosE;
      height = max(_isTall ? 15 : 9.6, (rise + 2.5) / (_isTall ? 0.5 : 0.72));
      focus = ((rise - 0.7) / 2 + (_isTall ? 0.06 * height : 0)) / _cosE;
      pan = _isTall ? 0 : -height * _aspect * 0.16;
    } else {
      _turn = dampAngle(_turn, 0, 0.12, dt);
    }
    if (_zoom.value == 0) {
      _focus.snap(focus);
      _zoom.snap(height * 1.12);
    }
    // Watches a miss for a beat before letting go of the top.
    if (game.phase != Phase.over || _phaseTime > 0.35) {
      if (isPaused) {
        // Makes room for the sheet a menu is on.
        height *= 1.12;
        _isTall ? focus -= height * 0.24 : pan -= height * _aspect * 0.13;
      }
      _focus.target = focus;
      _zoom.target = height;
      _pan.target = pan;
    }
    final kick = _kick.update(dt);
    _yaw = pi / 4 + _turn;
    final toCamera = Vector3(sin(_yaw) * _cosE, _sinE, cos(_yaw) * _cosE);
    final target = Vector3(0, _focus.update(dt) + kick * 0.6, 0);
    _camera.lookAtFrom(target + toCamera * _cameraDistance, target);
    _camera.position += _camera.right * _pan.update(dt);
    height = _zoom.update(dt) * (1 + kick * 0.03);
    _backdrop.scale = Vector3(height * _aspect * 1.05, height * 1.05, 1);
    // The shadow map spans the depth between these two, so holding them close
    // around the cairn is what keeps its shadows sharp.
    final reach = max(15.0, height * 0.75);
    _lens
      ..size = OrthographicSize.height(height)
      ..near = _cameraDistance - reach;
    _sun
      ..shadowMaxDistance = _cameraDistance + reach
      ..direction = -_toLight;
    if (_turn != 0) _inkSides();

    // The day turns with the climb, and winds back when a new run begins.
    final time = game.score == 0 ? 0.0 : (game.score + _settle) / slabsPerDay;
    _day = damp(_day, time, 0.4, dt);
    _sinceBake += dt;
    if ((_day - _bakedDay).abs() > 0.003 && _sinceBake > 0.5) {
      _bakedDay = _day;
      _sinceBake = 0;
      scene.skyEnvironment?.invalidate();
    }
    _layOut();
  }

  /// A point on the water, [right] of the cairn and [away] from the camera.
  Vector3 _place(double right, double away) => Vector3(
    cos(_yaw) * right - sin(_yaw) * away,
    0.02,
    -sin(_yaw) * right - cos(_yaw) * away,
  );

  void _layOut() {
    final upright = Quaternion.axisAngle(Vector3(0, 1, 0), _yaw);
    for (final layer in [_gauge, _spray, ..._cardLayers]) {
      layer.rotation = upright;
    }
    _gauge
      // Far enough back to pass behind the sliding slab, and lowered by as
      // much as that raises it on screen, so its marks still meet the stones.
      ..position = _place(2.5, 4.6) - Vector3(0, 4.6 * _sinE / _cosE, 0)
      ..visible = _gaugeUp > 0;
    final height = _zoom.value, width = height * _aspect;
    _starLayer
      ..visible = _hour.night > 0.3
      ..scale = Vector3(width, height, 1);
    final unit = min(height, width * 1.5);
    final x = _isTall ? 0.0 : -0.235, y = _isTall ? 0.33 : -0.02;
    // Each row stands on the water under a point of the screen, given from the
    // middle as fractions of the view.
    for (final (i, (x, y, size, gap)) in [
      (0.0, _isTall ? -0.2 : -0.3, min(height * 0.135, width * 0.115), 0.96),
      (x, y, unit * 0.2, 0.06),
      (x, y - (_isTall ? 0.045 : 0.075), unit * 0.026, 0.0),
      (x, y - (_isTall ? 0.09 : 0.145), unit * 0.036, 0.22),
    ].indexed) {
      _rows[i]
        ..height = size
        ..gap = i == 0 && _isTall ? size * 0.65 : size * gap
        ..right = _pan.value + x * width
        ..away = (y * height + _focus.value * _cosE) / _sinE;
      _cardLayers[i]
        ..position = _place(_rows[i].right, _rows[i].away)
        ..visible = _rows[i].isUp;
    }
  }

  // --- The sky, far behind the cairn ---

  int _shownScore = 0, _rolledFrom = 0;
  double _roll = 1;

  void _drawSky(DrawList2D list) {
    final h = _zoom.value, w = h * _aspect;
    if (h == 0) return;
    _drawClouds(list, w, h, 1 - _hour.night);
    // The sun comes down the right side of the frame late in the day, and the
    // moon climbs the left side after it.
    final sun = remap(_hour.at, 0.4, 0.74, 0, 1);
    if (sun > 0 && sun < 1) {
      final center = Vector2(w * 0.29, h * (-0.52 + 0.62 * sun));
      _drawDisc(list, center, _skyUnit * 0.105, 0xFFFFF2D8, 0xFFFFA866);
    }
    final moon = remap(_hour.at, 0.735, 0.97, 0, 1);
    if (moon > 0 && moon < 1) {
      final climb = 0.62 * sin(pi / 2 * min(1, moon * 1.25)) - 0.12 * moon;
      final center = Vector2(w * (0.12 * moon - 0.36), h * (0.12 - climb));
      final r = _skyUnit * 0.075;
      _drawDisc(list, center, r, 0xFFF6F8FF, 0xFF99BDFF);
      for (final (x, y, size) in [(-0.3, 0.1, 0.26), (0.22, -0.3, 0.17)]) {
        final at = center + Vector2(x, y) * r;
        list.drawCircle(at, r * size, const Rgba(0.82, 0.86, 1, 0.45));
      }
    }
    if (_constellation > 0) _drawConstellation(list, w, h);
    _drawScore(list, w, h);
  }

  void _drawDisc(DrawList2D list, Vector2 at, double r, int color, int halo) {
    final glow = Rgba.fromArgb32(halo);
    if (!look.isPrint) {
      list.drawCircle(
        at,
        r * 3.4,
        Rgba.white,
        gradient: CanvasGradient.radial(at, r * 3.4, [
          for (final alpha in [0.3, 0.09, 0.0]) glow.withAlpha(alpha),
        ]),
      );
    }
    list.drawCircle(at, r, Rgba.fromArgb32(color));
  }

  // Wisps, thinning out to nothing at both ends.
  void _drawClouds(DrawList2D list, double w, double h, double alpha) {
    for (var i = 0; i < look.clouds; i++) {
      final half = h * (0.14 + 0.06 * _quirk(i, 3.1)), span = w + half * 4;
      final drift = _time * h * 0.004 * (1 + 0.5 * _quirk(i, 1.7));
      final x = (span * (i * 0.618 % 1) + drift) % span - span / 2;
      final y = h * (-0.44 + 0.055 * i + 0.02 * _quirk(i, 5.2));
      final thick = h * (0.007 + 0.003 * _quirk(i, 2.2));
      final white = Rgba(1, 1, 1, 0.24 * alpha * (1 - i * 0.09));
      final none = white.withAlpha(0);
      list.drawRRect(
        RRect2D.fromRectAndRadius(
          Rect2D.fromLTRB(x - half, y - thick, x + half, y + thick),
          thick,
        ),
        Rgba.white,
        gradient: CanvasGradient.linear(
          Vector2(x - half, y),
          Vector2(x + half, y),
          [none, white, none],
        ),
      );
    }
  }

  // Drawn across a unit square that is stretched over the frame, so each point
  // is an oval of the opposite stretch.
  void _drawStars(DrawList2D list) {
    final night = saturate((_hour.night - 0.3) / 0.7);
    for (var i = 0; i < look.stars; i++) {
      final x = i * 0.7548776662 % 1 - 0.5, y = i * 0.5698402909 % 1 - 0.5;
      final size = 0.6 + 0.4 * _quirk(i, 4.7);
      final twinkle = 0.62 + 0.38 * sin(_time * (0.5 + size) + i * 2.4);
      // They thin out toward the water.
      final alpha = night * twinkle * (1 - smoothstep(-0.05, 0.3, y));
      final ry = 0.0011 + 0.0014 * size * size, rx = ry / _aspect;
      list.drawOval(
        Rect2D.fromLTRB(x - rx, y - ry, x + rx, y + ry),
        Rgba(1.2, 1.24, 1.35, alpha),
      );
    }
  }

  // A small cairn of stars, joined up a line at a time.
  static const List<(double, double)> _figure = [
    (-0.105, 0.09), (0.095, 0.095), (0.062, 0.03), (-0.066, 0.022), //
    (-0.04, -0.04), (0.046, -0.034), (0.006, -0.1), (-0.04, -0.04),
  ];

  void _drawConstellation(DrawList2D list, double w, double h) {
    final at = _isTall ? Vector2(w * -0.3, h * -0.1) : Vector2(0, h * -0.3);
    final size = _skyUnit;
    final points = [for (final (x, y) in _figure) at + Vector2(x, y) * size];
    final color = Rgba(1.2, 1.18, 1.1, 0.5 + 0.35 * _hour.night);
    for (var i = 0; i < points.length; i++) {
      final t = saturate(_constellation * points.length - i);
      if (t <= 0) return;
      final pop = _overshoot(t * 2) * (1 + 0.18 * sin(_time * 2 + i * 1.9));
      if (i < points.length - 1) {
        list.drawCircle(points[i], size * 0.0055 * pop, color);
      }
      if (i == 0) continue;
      final from = points[i - 1];
      list.drawLine(
        from,
        from + (points[i] - from) * Ease.inOutSine(t),
        color.withAlpha(color.a * 0.55),
        width: size * 0.0016,
      );
    }
  }

  // The score, as large as the sky allows. Its digits roll like a counter's,
  // the old one leaving upward as the new one follows it in.
  void _drawScore(DrawList2D list, double w, double h) {
    final fade = switch (game.phase) {
      Phase.title => 0.0,
      Phase.playing => Ease.outCubic((_phaseTime - 0.2) / 0.6),
      Phase.over => 1 - Ease.inOutSine((_phaseTime - 0.3) / 0.7),
    };
    if (fade <= 0) return;
    final digits = '$_shownScore'.split('');
    final old = '$_rolledFrom'.padLeft(digits.length).split('');
    final size = min(h * 0.33, w * 0.78 / max(2, digits.length));
    final advance = type.widthOf('0', size) * 1.06;
    final foot = h * (_isTall ? -0.19 : -0.08);
    final color = _inkAt((0.15 + 0.05 * _hour.night) * fade);
    for (var i = 0; i < digits.length; i++) {
      final x = (i - (digits.length - 1) / 2) * advance;
      final isRolling = old[i] != digits[i] && _roll < 1;
      final roll = isRolling ? _roll : 1.0;
      final y = foot + size * (1 - roll);
      type.draw(list, digits[i], x, y, size, color, to: roll);
      if (!isRolling || old[i] == ' ') continue;
      type.draw(list, old[i], x, y - size, size, color, from: roll);
    }
  }

  // --- The air around the cairn ---

  // Dust in the sun by day, fireflies by night.
  void _drawAir(DrawList2D list) {
    final h = _zoom.value * 1.1, w = h * _aspect, night = _hour.night;
    for (var i = 0; i < look.motes; i++) {
      final x = (i * 0.7548776662 + _time * 0.004) % 1;
      // Rising, the camera leaves them behind, as things in the air should be.
      final y = (i * 0.5698402909 - _time * 0.006 + _focus.value * 0.06) % 1;
      final sway = Vector2(sin(_time * 0.21 + i), cos(_time * 0.17 + i * 2));
      final at = Vector2((x - 0.5) * w, (y - 0.5) * h) + sway * 0.5;
      final edge = smoothstep(0, 0.12, y) * smoothstep(1, 0.88, y);
      final pulse = Ease.inCubic(0.5 + 0.5 * sin(_time * 1.3 + i * 2.1)) * edge;
      final day = (0.2 * edge + 0.3 * pulse) * (1 - night);
      final size = 0.024 + 0.012 * _quirk(i, 6.1);
      list.drawCircle(at, size, Rgba(1.1, 1.05, 0.92, day));
      if (night < 0.05 || i % 3 > 0) continue;
      list
        ..drawCircle(at, 0.2, Rgba(1, 0.86, 0.42, 0.07 * pulse * night))
        ..drawCircle(at, 0.032, Rgba(1.5, 1.3, 0.7, pulse * night));
    }
  }

  // --- On the water ---

  final List<_Ripple> _ripples = [];
  double _sinceLap = 2, _sinceSplash = 10, _splashSize = 1;

  void _splash(_Offcut offcut) {
    final at = offcut.position;
    _splashSize = offcut.size;
    _sinceSplash = 0;
    _spray.position = Vector3(at.x, 0.02, at.z);
    _ripples.add(_Ripple(at.x, at.z, 0.15, 1.6 + _splashSize, 1.8, 0.85));
  }

  void _drawWater(DrawList2D list) {
    _castCards(list);
    _drawGlints(list);
    for (final ripple in _ripples) {
      for (var ring = 0; ring < look.ripples; ring++) {
        final t = (ripple.age - ring * 0.16) / ripple.life, left = 1 - t;
        if (t <= 0 || t >= 1) continue;
        final alpha = ripple.strength * left * left / (1 + ring * 0.7);
        list.drawCircle(
          Vector2(ripple.x, ripple.z),
          ripple.start + ripple.reach * Ease.outCubic(t),
          Rgba(1.06, 1.03, 1, alpha),
          strokeWidth: 0.015 + 0.05 * left,
        );
      }
    }
  }

  // Short strokes of sky lying on the surface, which is what makes it water.
  void _drawGlints(DrawList2D list) {
    list
      ..save()
      ..rotate(-_yaw);
    final h = _zoom.value, w = h * _aspect;
    final away = _focus.value * _cosE / _sinE;
    for (var i = 0; i < look.glints; i++) {
      final wave = sin(_time * (0.5 + 0.2 * _quirk(i, 2.3)) + i * 1.7);
      final alpha = 0.26 * max(0.0, wave) * (1 - 0.4 * _hour.night);
      final x = _pan.value + ((i * 0.7548776662 % 1) - 0.5) * w + wave * 0.12;
      final y = (0.06 + (i * 0.5698402909 % 1) * 0.44) * h / _sinE - away;
      final half = (0.42 + 0.25 * _quirk(i, 3.7)) * (0.8 + 0.2 * wave);
      _stroke(
        list,
        Vector2(x - half, y),
        Vector2(x + half, y),
        Rgba(1.04, 1.02, 1.02, alpha),
        0.035,
      );
    }
    list.restore();
  }

  static void _stroke(
    DrawList2D list,
    Vector2 from,
    Vector2 to,
    Rgba color,
    double width,
  ) => list.drawLine(from, to, color, width: width, cap: StrokeCap2D.round);

  // The letters are flat, so the shadow of one is the letter itself, laid down
  // along the light.
  void _castCards(DrawList2D list) {
    final light = _toLight;
    final color = Rgba(0.25, 0.18, 0.34, 0.3 * min(1.0, _hour.power / 4));
    for (final row in _rows) {
      if (!row.isUp) continue;
      final at = _place(row.right, row.away);
      final (lx, lz) = (light.x / light.y, light.z / light.y);
      list
        ..save()
        ..transform(cos(_yaw), -sin(_yaw), lx, lz, at.x, at.z);
      row.each(type, (glyph, x, rise) {
        final y = -row.height * max(0.0, rise - 1);
        type.draw(list, glyph, x, y, row.height, color, to: min(1, rise));
      });
      list.restore();
    }
  }

  Object? _shadeKey() => (_shownSlabs, _paintedDay, look.isPrint, _toLight.x);

  // The printed look has no shadow map. A box casts a six-sided shape on flat
  // water, so these are those shapes, in one darker ink.
  void _drawShade(DrawList2D list) {
    if (!look.isPrint) return;
    final light = _toLight, foot = _hour.sky[1];
    final slope = Vector2(light.x, light.z) / -light.y;
    final color = _ink(foot * (1 - 0.34 * min(1, _hour.power / 4)), 1);
    final sx = slope.x.sign, sz = slope.y.sign;
    for (final slab in game.slabs) {
      final near = Vector2(slab.x, slab.z) + slope * slab.bottom;
      final far = Vector2(slab.x, slab.z) + slope * slab.top;
      final hw = slab.width / 2 * sx, hd = slab.depth / 2 * sz;
      final path = CanvasPath()..moveTo(near.x - hw, near.y - hd);
      for (final (at, x, z) in [
        (near, hw, -hd), (far, hw, -hd), (far, hw, hd), //
        (far, -hw, hd), (near, -hw, hd),
      ]) {
        path.lineTo(at.x + x, at.y + z);
      }
      list.drawCanvasPath(path..close(), color);
    }
  }

  void _drawCards(DrawList2D list, _Cards row) {
    if (row == _summary[0]) {
      final text = '${_count.round()}'.padLeft(row.glyphs.length, '0');
      row.glyphs = text.split('');
    }
    final size = row.height, strips = look.isPrint ? 2 : 7;
    row.each(type, (glyph, x, rise) {
      // Below the surface there is nothing to see, so a rising card shows only
      // the part that has come up.
      final shown = min(1.0, rise), foot = size * (1 - rise);
      type.draw(list, glyph, x, foot, size, _inkAt(0.95), to: shown);
      list
        ..save()
        ..scale(1, -1);
      for (var i = 0; i < strips; i++) {
        final color = _inkAt(0.3 * pow(1 - (i + 0.5) / strips, 1.6));
        final from = shown * (1 - (i + 1) / strips);
        final to = shown * (1 - i / strips);
        type.draw(list, glyph, x, foot, size, color, from: from, to: to);
      }
      list.restore();
    });
  }

  void _drawSpray(DrawList2D list) {
    final t = _sinceSplash;
    if (t > 1.2) return;
    for (var i = 0; i < look.droplets; i++) {
      final speed = (2.6 + 1.3 * _quirk(i, 3.3)) * (0.7 + 0.3 * _splashSize);
      final y = speed * t - 5 * t * t;
      if (y < 0) continue;
      final at = Vector2(_quirk(i, 5.9) * (0.3 + 1.1 * t), -y);
      final size = 0.03 + 0.018 * _quirk(i, 8.1);
      list.drawCircle(at, size, const Rgba(1.08, 1.06, 1.04, 0.9));
    }
  }

  // --- Around the working stone ---

  // A perfect drop. A ring of light opens from the seam, short rays shoot off
  // it, and the streak gathers as marks along the front edges.
  void _drawSeam(DrawList2D list) {
    if (game.phase != Phase.playing || _streak == 0) return;
    final hw = game.top.width / 2, hd = game.top.depth / 2;
    final t = _sinceImpact, left = 1 - saturate(t / 0.75);
    if (left > 0) {
      final by = 0.12 + 0.42 * Ease.outExpo(t / 0.7);
      final ring = RRect2D.fromRectAndRadius(
        Rect2D.fromLTRB(-hw - by, -hd - by, hw + by, hd + by),
        0.12 + by * 0.8,
      );
      // A hard line inside two soft ones, which glows even without bloom.
      for (final (width, alpha) in [(0.34, 0.12), (0.17, 0.25), (0.055, 1.0)]) {
        final color = _glow(alpha * left * left, 1.12);
        list.drawRRect(ring, color, strokeWidth: width * (0.4 + 0.6 * left));
      }
      for (var i = 0; i < look.rays; i++) {
        final angle = 2 * pi * (i + 0.5) / look.rays;
        final way = Vector2(cos(angle), sin(angle));
        final edge = min((hw + 0.3) / way.x.abs(), (hd + 0.3) / way.y.abs());
        // The head shoots out and the tail catches up with it.
        final long = i.isEven ? 0.95 : 0.55;
        final since = t - 0.02 * (1 + _quirk(i, 3.9));
        final head = edge + Ease.outExpo(since / 0.5) * long;
        final tail = edge + Ease.inOutCubic(since / 0.55) * long;
        if (head - tail < 0.01) continue;
        _stroke(list, way * tail, way * head, _glow(0.95), 0.035);
      }
    }
    // The streak is kept as a tally cut along the edge in front.
    for (var i = 0; i < min(_streak, 10); i++) {
      final isNewest = i == min(_streak, 10) - 1;
      final long = isNewest ? _overshoot((t - 0.1) / 0.35) * 0.16 : 0.16;
      final from = Vector2(hw + 0.14, hd - 0.02 - 0.17 * i);
      if (long <= 0) continue;
      _stroke(list, from, from + Vector2(long, 0), _glow(0.95, 1.05), 0.045);
    }
  }

  // On the top face lies the shadow of the sliding slab, when nothing else
  // casts one, and the lesson for a new player. Two bars close on the edges of
  // the stack as the slab lines up, and light on the beat to press.
  void _drawFace(DrawList2D list) {
    if (game.phase != Phase.playing) return;
    final top = game.top, offset = game.offset;
    final alongX = game.slidesAlongX;
    final hw = top.width / 2, hd = top.depth / 2;
    if (look.isPrint) {
      final slope = _toLight * (-Game.hover / _toLight.y);
      final x = slope.x + (alongX ? offset : 0);
      final z = slope.z + (alongX ? 0 : offset);
      final shadow = Rect2D.fromLTRB(
        max(-hw, x - hw),
        max(-hd, z - hd),
        min(hw, x + hw),
        min(hd, z + hd),
      );
      if (shadow.width > 0 && shadow.height > 0) {
        list.drawRect(shadow, const Rgba(0.1, 0.05, 0.2, 0.3));
      }
    }
    if (!showHint || _phaseTime < 0.5) return;
    final near = 1 - saturate(offset.abs() / game.reach);
    final isTime = offset.abs() < Game.tolerance * 2.2;
    final color = isTime ? _glow(1, 1.25) : _glow(0.35 + 0.5 * near);
    final reach = (alongX ? hw : hd) + 0.16 + 0.35 * offset.abs();
    final half = (alongX ? hd : hw) * (0.55 + 0.45 * near);
    for (final at in [-reach, reach]) {
      final a = alongX ? Vector2(at, -half) : Vector2(-half, at);
      final b = alongX ? Vector2(at, half) : Vector2(half, at);
      _stroke(list, a, b, color, isTime ? 0.16 : 0.09);
    }
  }

  // --- The gauge ---

  final Spring _marker = Spring.withResponse(
    response: 0.55,
    dampingRatio: 0.45,
  );
  final Spring _flag = Spring.withResponse(response: 0.4, dampingRatio: 0.3);
  double _sweep = 1;
  bool _didPassBest = false;

  void _moveMarks(double dt) {
    _marker
      ..target = game.top.top
      ..update(dt);
    _flag.update(dt);
    _sinceSplash += dt;
    _sinceLap += dt;
    if (_sinceLap > 4.2) {
      _sinceLap = 0;
      _ripples.add(_Ripple(0, 0, 2.8, 2.6, 5, 0.35));
    }
    for (final ripple in _ripples) {
      ripple.age += dt;
    }
    _ripples.removeWhere((ripple) => ripple.age > ripple.life * 1.4);
  }

  int _fine(double value) => (value * 400).round();
  Object? _gaugeKey() => (
    (_fine(_marker.value), _fine(_flag.value), _shownSlabs, bestToBeat),
    (_fine(_gaugeUp), _fine(_sweep), _fine(_zoom.value), _paintedDay),
    _sinceImpact < 0.6 ? _sinceImpact : 1,
  );

  /// The height the top has at [score], or a close guess before it is built.
  double _heightAt(int score) => score + 2 < game.slabs.length
      ? game.slabs[score + 2].top
      : game.top.top + (score + 3 - game.slabs.length) * 0.54;

  void _drawGauge(DrawList2D list) {
    final span = (_marker.value + 3.2) * _gaugeUp;
    final alpha = 0.6 * min(1.0, _gaugeUp * 2);
    // Text and strokes keep their size on screen when the camera pulls back.
    final unit = max(9.6, _zoom.value) / 9.6, thin = 0.018 * unit;
    void line(double x, double y, double toX, double toY, double a, double w) =>
        list.drawLine(Vector2(x, -y), Vector2(toX, -toY), _inkAt(a), width: w);

    line(0, 0, 0, span, alpha * 0.7, thin);
    final slabs = game.slabs, every = unit > 2 ? 10 : 5;
    final below = _focus.value - _zoom.value;
    for (var i = 2; i < slabs.length; i++) {
      final y = slabs[i].top, score = i - 2;
      if (y > span) break;
      if (y < below) continue;
      final isMajor = score > 0 && score % every == 0;
      final isNew = i == slabs.length - 1;
      final grown = isNew ? Ease.outBack((_sinceImpact - 0.08) / 0.4) : 1.0;
      line(0, y, (isMajor ? 0.3 : 0.13) * unit * grown, y, alpha, thin);
      if (!isMajor) continue;
      final size = 0.2 * unit;
      var x = 0.42 * unit;
      for (final digit in '$score'.split('')) {
        final width = type.widthOf(digit, size) * 1.04;
        type.draw(
          list,
          digit,
          x + width / 2,
          size / 2 - y,
          size,
          _inkAt(alpha),
        );
        x += width;
      }
    }
    if (bestToBeat > 0) _drawFlag(list, unit, alpha, span);
    final y = _marker.value;
    _drawPennant(list, -0.27 * unit, y, 0.2 * unit, 0.1 * unit, alpha * 1.5);
    if (_sweep >= 1) return;
    final head = span * _sweep;
    final tail = max(0.0, head - 2.4 * unit);
    line(0, tail, 0, head, sin(pi * _sweep), 0.07 * unit);
  }

  // Once passed, the flag rides on top of the run that is beating it.
  void _drawFlag(DrawList2D list, double unit, double alpha, double span) {
    final y = _didPassBest ? _marker.value : _heightAt(bestToBeat);
    if (y > span + 6) return;
    final up = y + (0.24 + _flag.value * 0.12) * unit,
        color = _inkAt(alpha * 1.4);
    list.drawLine(Vector2(0, -y), Vector2(0, -up), color, width: 0.03 * unit);
    _drawPennant(list, 0, up - 0.09 * unit, 0.34 * unit, 0.09 * unit, color.a);
    if (_didPassBest) return;
    final size = 0.13 * unit, x = 0.46 * unit + type.widthOf('BEST', size) / 2;
    type.draw(list, 'BEST', x, 0.16 * unit - up, size, _inkAt(alpha));
  }

  void _drawPennant(
    DrawList2D list,
    double x,
    double y,
    double long,
    double half,
    double alpha,
  ) {
    final path = CanvasPath()
      ..moveTo(x, half - y)
      ..lineTo(x + long, -y)
      ..lineTo(x, -half - y)
      ..close();
    list.drawCanvasPath(path, _inkAt(alpha));
  }
}

class _Ripple {
  _Ripple(this.x, this.z, this.start, this.reach, this.life, this.strength);

  final double x, z, start, reach, life, strength;
  double age = 0;
}

/// A slab with a node of its own, for the few that move.
class _Stone {
  _Stone(String name, this.material) : node = Node(name: name);

  final Node node;
  final PhysicallyBasedMaterial material;
  Object? shape;
}

/// A piece on its way down. It falls with the slab it came from, tips over the
/// edge that no longer holds it, then lets go.
class _Offcut {
  _Offcut(this.stone) {
    stone.node.visible = false;
  }

  final _Stone stone;
  final Vector3 position = Vector3.zero();
  final Vector3 _velocity = Vector3.zero();
  Vector3 _out = Vector3.zero(), _pivot = Vector3.zero();
  double _arm = 0, _rise = 0;
  double _age = 0, _angle = 0, _spin = 0, _sunk = -1;
  bool _isFree = false, _isMiss = false;
  double size = 1;

  static const double _gravity = 15;
  static final Vector3 _up = Vector3(0, 1, 0);

  void begin(Drop drop, Slab slab, {required bool isMiss}) {
    stone
      ..material.baseColorFactor = Vector4(1, 1, 1, 1)
      ..node.visible = true;
    _out = drop.alongX ? Vector3(drop.side, 0, 0) : Vector3(0, 0, drop.side);
    position.setValues(slab.x, slab.middle, slab.z);
    _arm = (drop.alongX ? slab.width : slab.depth) / 2;
    _rise = slab.height / 2;
    size = min(1.6, 0.5 + _arm * 2);
    _pivot = position - _out * _arm - _up * _rise;
    _age = _angle = _spin = 0;
    _sunk = -1;
    _isMiss = isMiss;
    _isFree = isMiss;
    _velocity.setFrom(_out * max(1.3, drop.speed * 0.5));
  }

  /// Advances the fall, and returns true at the moment it meets the water.
  bool update(double dt) {
    if (!stone.node.visible) return false;
    _age += dt;
    var hit = false;
    if (_sunk >= 0) {
      _sunk += dt;
      _velocity.scale(exp(-6 * dt));
      _spin *= exp(-4 * dt);
      final left = 1 - _sunk / 0.7;
      stone.node.visible = left > 0;
      stone.material.baseColorFactor = Vector4(1, 1, 1, max(0, left));
    } else if (_isFree) {
      _velocity.y -= _gravity * dt;
      if (_isMiss) _spin = min(2.4, _spin + 5 * dt);
      if (position.y < 0.1) {
        hit = true;
        _sunk = 0;
        _velocity.scale(0.22);
      }
    } else {
      // Rides down with the slab for the length of its fall, then tips.
      final fall = Ease.inQuad((_age - 0.06) / 0.09);
      final lift = 0.07 * Ease.outQuad(_age / 0.06) * (1 - fall);
      final drop = Vector3(0, lift - Game.hover * fall, 0);
      if (_age > 0.15) _spin += 26 * dt * (0.3 + sin(_angle));
      _angle += _spin * dt;
      final c = cos(_angle), s = sin(_angle);
      position.setFrom(
        _pivot +
            drop +
            _out * (c * _arm + s * _rise) +
            _up * (c * _rise - s * _arm),
      );
      if (_angle > 0.75) {
        _isFree = true;
        // Enough push to clear the base stone from however low it starts.
        final time = sqrt(2 * max(0.4, position.y) / _gravity);
        final reach = 3.2 - position.dot(_out);
        final push = (reach / time).clamp(1.2, 3.4);
        _velocity.setFrom(_out * push - _up * (_spin * _arm));
      }
    }
    if (_isFree || _sunk >= 0) {
      position.addScaled(_velocity, dt);
      _angle += _spin * dt;
    }
    stone.node
      ..position = position
      ..rotation = Quaternion.axisAngle(_up.cross(_out), _angle);
    return hit;
  }
}

/// Adds a box with chamfered edges. The chamfers are faces of their own, a
/// shade lighter where hands and weather have worn them, so they catch a line
/// of light along every edge.
void _addSlab(
  GeometryBuilder builder,
  Slab slab,
  int index,
  Vector3 center,
  double yaw,
) {
  final shrink = 0.994 + 0.006 * _quirk(index, 1.9);
  final half = Vector3(slab.width * shrink, slab.height, slab.depth * shrink)
    ..scale(0.5);
  final bevel = min(0.06, min(half.x, half.z) / 3);
  final color = _stoneColor(index);
  // Moves the grain so no two neighbors carry the same marks.
  final shift = Vector2(0.37, 0.63) * index.toDouble();
  final turn = Matrix3.rotationY(yaw);

  // The corner of the box on side [sign], pulled in from every face but one.
  Vector3 corner(Vector3 sign, int face) {
    final inset = Vector3.all(bevel)..[face] = 0;
    return (half - inset)..multiply(sign);
  }

  void face(List<Vector3> points, Vector3 normal, double shade) {
    builder.normal(turn.transformed(normal));
    final along = normal.y.abs() > 0.8 ? 1 : (normal.x.abs() > 0.6 ? 0 : 2);
    final ids = [
      for (final point in points)
        (builder
              // Stones darken toward the seam they rest on.
              ..color(_shaded(color, shade * (point.y < 0 ? 0.84 : 1)))
              ..texCoord(
                Vector2(
                          along == 0 ? point.z : point.x,
                          along == 1 ? point.z : point.y,
                        ) *
                        0.3 +
                    shift,
              ))
            .addVertex(center + turn.transformed(point)),
    ];
    final out = turn.transformed(normal);
    if (ids.length == 3) {
      builder.addTriangle(ids[0], ids[1], ids[2], outwardHint: out);
      return;
    }
    builder.addQuad(ids[0], ids[1], ids[2], ids[3], outwardHint: out);
  }

  const signs = [-1.0, 1.0];
  for (var axis = 0; axis < 3; axis++) {
    final a = (axis + 1) % 3, b = (axis + 2) % 3;
    Vector3 at(double x, double y, double z) => Vector3.zero()
      ..[axis] = x
      ..[a] = y
      ..[b] = z;
    for (final side in signs) {
      face(
        [
          corner(at(side, -1, -1), axis),
          corner(at(side, 1, -1), axis),
          corner(at(side, 1, 1), axis),
          corner(at(side, -1, 1), axis),
        ],
        at(side, 0, 0),
        1,
      );
      // The chamfer along each of the four edges running this way.
      for (final other in signs) {
        face(
          [
            corner(at(-1, side, other), a),
            corner(at(1, side, other), a),
            corner(at(1, side, other), b),
            corner(at(-1, side, other), b),
          ],
          at(0, side, other).normalized(),
          1.18,
        );
        final tip = at(side, other, 1), under = at(side, other, -1);
        if (axis > 0) continue;
        for (final sign in [tip, under]) {
          face(
            [corner(sign, 0), corner(sign, 1), corner(sign, 2)],
            sign.normalized(),
            1.18,
          );
        }
      }
    }
  }
}

/// Adds a plain box for the printed look, one mesh per side since each side is
/// one ink. The upper lip of every face is lighter, a drawn highlight standing
/// in for the chamfer.
void _addPrint(
  List<GeometryBuilder> sides,
  Slab slab,
  int index,
  Vector3 center,
  double yaw,
) {
  final color = _stoneColor(index);
  final half = Vector3(slab.width, slab.height, slab.depth) / 2;
  final turn = Matrix3.rotationY(yaw);
  void quad(int side, Vector3 a, Vector3 b, Vector3 c, Vector3 d, double tone) {
    final builder = sides[side]
      ..normal(_sides[side])
      ..color(_shaded(color, tone));
    final ids = [
      for (final p in [a, b, c, d])
        builder.addVertex(center + turn.transformed(p.clone()..multiply(half))),
    ];
    builder.addQuad(ids[0], ids[1], ids[2], ids[3], outwardHint: _sides[side]);
  }

  Vector3 at(double x, double y, double z) => Vector3(x, y, z);
  quad(0, at(-1, 1, -1), at(-1, 1, 1), at(1, 1, 1), at(1, 1, -1), 1);
  for (var side = 1; side < 5; side++) {
    final out = _sides[side], along = Vector3(out.z, 0, -out.x);
    const lip = 0.78;
    for (final (low, high, tone) in [(-1.0, lip, 0.94), (lip, 1.0, 1.28)]) {
      final up = Vector3(0, 1, 0);
      final a = out - along, b = out + along;
      quad(
        side,
        a + up * low,
        b + up * low,
        b + up * high,
        a + up * high,
        tone,
      );
    }
  }
}

final List<Vector3> _sides = [
  Vector3(0, 1, 0),
  Vector3(1, 0, 0),
  Vector3(-1, 0, 0),
  Vector3(0, 0, 1),
  Vector3(0, 0, -1),
];

Vector4 _shaded(Vector3 color, double shade) =>
    Vector4(color.x * shade, color.y * shade, color.z * shade, 1);

/// Adds the four sides of [slab] upside down under the water, fading with
/// depth. Far cheaper than a real mirror, and still water has no detail to give
/// it away.
void _addReflection(GeometryBuilder builder, Slab slab, int index) {
  final color = _stoneColor(index);
  for (final (x, z, light) in const [
    (0.0, 1.0, 1.0),
    (1.0, 0.0, 0.5),
    (0.0, -1.0, 0.42),
    (-1.0, 0.0, 0.7),
  ]) {
    final half = Vector3(slab.width / 2, 0, slab.depth / 2);
    int corner(double along, double y) {
      builder.color(_shaded(color, light)..w = 0.6 * exp(-y / 2.6));
      return builder.addVertex(
        Vector3(
          slab.x + half.x * (x + z.abs() * along),
          -y,
          slab.z + half.z * (z + x.abs() * along),
        ),
      );
    }

    builder.addQuad(
      corner(-1, slab.bottom),
      corner(1, slab.bottom),
      corner(1, slab.top),
      corner(-1, slab.top),
      outwardHint: Vector3(x, 0, z),
    );
  }
}

/// Fine mottling shared by every stone, tileable and nearly white so the vertex
/// colors stay in charge.
Texture2D _buildGrain() {
  const size = 256;
  final random = Random(11);
  final value = List.filled(size * size, 0.93);
  for (final (cells, weight) in [(8, 0.06), (32, 0.05), (128, 0.06)]) {
    final lattice = List.generate(cells * cells, (_) => random.nextDouble());
    double at(int x, int y) => lattice[(y % cells) * cells + x % cells] - 0.5;
    for (var i = 0; i < value.length; i++) {
      final u = i % size * cells / size, v = i ~/ size * cells / size;
      final (x, y) = (u.floor(), v.floor());
      final near = at(x, y) + (at(x + 1, y) - at(x, y)) * (u - x);
      final far = at(x, y + 1) + (at(x + 1, y + 1) - at(x, y + 1)) * (u - x);
      value[i] += weight * (near + (far - near) * (v - y));
    }
  }
  final pixels = Uint8List(size * size * 4);
  for (var i = 0; i < value.length; i++) {
    final tone = (saturate(value[i]) * 255).round();
    pixels.setAll(i * 4, [tone, tone, tone, 255]);
  }
  return Texture2D.fromPixels(pixels, size, size);
}

const int _backdropRows = 49;

/// The sky and the water below it in one sheet, colored again as the day moves.
/// A parallel view sees a single direction of a real sky, which would be one
/// flat color, so this one hangs on the camera.
MeshGeometry _buildBackdrop() {
  final positions = Float32List(_backdropRows * 2 * 3);
  final indices = <int>[];
  for (var row = 0; row < _backdropRows; row++) {
    final y = row / (_backdropRows - 1) - 0.5;
    positions.setRange(row * 6, row * 6 + 6, [-0.5, y, 0, 0.5, y, 0]);
    if (row == 0) continue;
    final v = row * 2;
    indices.addAll([v - 2, v - 1, v + 1, v - 2, v + 1, v]);
  }
  return MeshGeometry.fromArrays(
    positions: positions,
    colors: Float32List(_backdropRows * 2 * 4),
    indices: indices,
    storage: GeometryStorage.updatable,
  );
}
