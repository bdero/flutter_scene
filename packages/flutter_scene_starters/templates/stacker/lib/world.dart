import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Color, Size;
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'game.dart';
import 'interface.dart';
import 'menu.dart';
import 'sound.dart';
import 'title.dart';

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
  (0.67, 3.6, 1.7, 0.25, 0xFFB09C, 0xFBE4E0, _lowSun),
  (0.735, 0.0, 4.2, 0.7, 0xFFB09C, 0xEFE0EC, _lowSun),
  (0.736, 0.0, 4.2, 0.7, 0xD2DEFF, 0xEFE0EC, _moon),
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
  return color * (1 + 0.09 * quirk(index, 2.4));
}

double _yawOf(int index) => index < 3 ? 0 : 0.022 * quirk(index, 7.3);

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
    // About how many pixels a unit covers, which is how smooth curves are cut.
    double detail = 128,
  }) : _canvas = CanvasLayer(space: CanvasSpace.world, sceneReferred: isLight),
       _list = DrawList2DComponent(
         onDraw: (list) => draw(list..curveScale = detail),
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
  World(this.game, this.type, this.sound) {
    _buildStage();
    scene.renderQuality.adaptive = true;
    _applyLook();
    update(0);
  }

  final Game game;
  final Lettering type;
  final Sound sound;
  final Scene scene = Scene();

  /// The logical size of the view, which decides how the cairn is framed.
  Size viewSize = const Size(1280, 800);

  /// Pixels of the screen to a logical one.
  double pixelRatio = 1;

  /// Leaves out shake, sway, slow motion and the closing orbit.
  bool reducedMotion = false;

  /// Holds the world's breath. Its time eases to a stop and the sun dims.
  bool isHeld = false;

  /// The part of the view the device keeps for itself, top and bottom.
  double safeTop = 0, safeBottom = 0;

  /// How fast the world's time is passing, 1 when nothing holds it.
  double get flow => 1 - saturate(_hold.value);
  final Spring _hold = Spring.withResponse(response: 0.55);

  /// Whether to show the marker that teaches the timing.
  bool showHint = false;

  /// The best score before this run, which stands on the gauge as a flag.
  int bestToBeat = 0;

  /// Called as a stone lands, or as a miss leaves the hand.
  void Function(Drop drop)? onImpact;

  Look look = Look(RenderQualitySettings.platformDefaultTier);
  _Hour _hour = _Hour(0);
  double _day = 0, _paintedDay = -1, _bakedDay = 0, _sinceBake = 0;

  Tones _tones = Tones(Palette.plum, 0, isPrint: false);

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

  late final PhysicallyBasedMaterial _stone = _buildStone();
  late final PhysicallyBasedMaterial _baseStone = _buildStone()
    ..setBaseColor(const Color(0xFFB5ADAE).toRgba());

  // The printed look inks each side of the stones in one flat tone.
  final List<UnlitMaterial> _inks = [for (final _ in _sides) UnlitMaterial()];
  final List<UnlitMaterial> _baseInks = [UnlitMaterial(), UnlitMaterial()];
  // For what is toned in its own vertex colors.
  final UnlitMaterial _flatInk = UnlitMaterial();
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
      _Offcut(
        _Stone(
          'Offcut$i',
          // It fades as it sinks, and keeps its shadow until then.
          _buildStone()
            ..alphaMode = AlphaMode.blend
            ..castsShadowWhenTranslucent = true,
        ),
      ),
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
  late final _Layer _titleLayer = _Layer(
    'Title',
    _drawTitleImage,
    isLight: false,
  );
  // Drawn in pixels from the middle of the view, far behind the cairn, so the
  // copy of it on the page can take over without a seam.
  late final _Layer _numeralLayer = _Layer(
    'Numeral',
    (list) => numeral.draw(list, _numeralInk, isPage: false),
    isLight: false,
    detail: 2,
  );
  // What is drawn by hand over the view, in pixels from the middle of it. An
  // overlay has the sharpest edges and costs a pass of its own even for the
  // one mark in the corner, so the printed look draws it in the scene, right
  // in front of the camera.
  final Node _hands = Node(name: 'Interface');
  late final _Layer _nearHands = _Layer(
    'NearInterface',
    (list) => _drawHands(list..curveScale = min(pixelRatio, look.pixelRatio)),
  );

  late final List<_Layer> _layers = [
    _starLayer, _sky, _air, _water, _shade, _seam, _face, _spray, _gauge, //
    _titleLayer, _numeralLayer, _nearHands, //
    for (final rig in _menuRigs) ...rig.faces,
  ];

  int _shownSlabs = 0;
  Slab? _shownTop;

  Phase? _shownPhase;
  Drop? _shownDrop;
  double _time = 0, _phaseTime = 0;

  /// Plays the opening again from its first frame.
  void replayOpening() => _shownPhase = null;

  void update(double dt) {
    // Sound keeps to real time through the slow motion of a miss.
    final realTime = dt / scene.timeScale;
    _hold.target = isHeld || _isMisty ? 1 : 0;
    final still = dt * (1 - saturate(_hold.update(dt)));
    _time += still;
    _phaseTime += still;
    _followGame();
    _motion.update(still);
    _moveStones(still);
    _moveCamera(dt);
    _paintHour();
    _moveMarks(still);
    _moveInterface(dt);
    _adoptLook(dt);
    for (final layer in _layers) {
      layer.refresh();
    }
    sound.update(
      realTime,
      isHeld: isHeld,
      flow: flow,
      across: _across(_sliding.node.position),
    );
  }

  /// How far across the view [point] is, from -1 to 1.
  double _across(Vector3 point) {
    final half = _zoom.value * _aspect / 2;
    return ((point - _camera.position).dot(_camera.right) / half).clamp(-1, 1);
  }

  // --- Building ---

  static Node _still(String name, Mesh? mesh) =>
      Node(name: name, mesh: mesh)..shadowCastingMode = ShadowCastingMode.off;

  void _buildStage() {
    scene.directionalLight = _sun;
    _camera
      ..addComponent(CameraComponent(projection: _lens, activateOnMount: true))
      ..addAll([_backdrop, _starLayer, _sky, _numeralLayer, _air]);
    _starLayer.position = Vector3(0, 0, -159);
    _sky.position = Vector3(0, 0, -158);
    _numeralLayer.position = Vector3(0, 0, -157);
    _air.position = Vector3(0, 0, -_cameraDistance + 5);
    // These lie flat, facing straight up.
    for (final layer in [_water, _shade, _seam, _face]) {
      layer.rotation = Quaternion.axisAngle(Vector3(1, 0, 0), -pi / 2);
    }
    _water.position = Vector3(0, 0.014, 0);
    _shade.position = Vector3(0, 0.008, 0);
    _stack.addAll([_cairn, _old, _top.node, _sliding.node, _seam, _face]);
    _stack.addAll([_base[0], _base[1]]);
    scene.addAll([_camera, _stack, _base[2], _reflection, _waterShadow]);
    scene.addAll([_water, _shade, _gauge, _spray, _titleLayer]);
    scene.addAll([for (final rig in _menuRigs) rig.node]);
    _camera.add(_nearHands);
    scene.add(
      _hands
        ..addComponent(CanvasLayer(followFactor: 0))
        ..add(Node2D()..addComponent(DrawList2DComponent(onDraw: _drawHands))),
    );
    Vector3 placeOf(LetterStone stone) =>
        _word.globalTransform.transform3(Vector3(stone.place.x, 0, 0));
    title
      ..onLand = (stone) {
        final at = placeOf(stone);
        // It bounces, too lightly the second time to be heard.
        if (stone.height.velocity < -2) sound.setLetter(_across(at));
        // The dot lands on a letter.
        if (stone.place.y > 0) return;
        _ripples.add(_Ripple(at.x, at.z, 0.1, 0.9, 1.2, 0.6));
      }
      ..onSink = (stone) => sound.sinkLetter(_across(placeOf(stone)));
    _menu.onMove = (move) => sound.moveMenu(move, _menuAcross);
    scene.add(_word..addAll([for (final letter in _letters) letter.node]));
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
    return PhysicallyBasedMaterial(baseColorTexture: _grain)
      ..metallicFactor = 0
      ..roughnessFactor = 0.78;
  }

  /// One mesh for [slabs], each with its place in the cairn. A null center
  /// stands it at the origin for a node to move.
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
    if (slabs.length < _lastSlabs.length) _settleOld(slabs);
    _lastSlabs = [...slabs];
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

  // Every run begins from the same three stones. What stood on them settles
  // down into the top one, as if the water had been at it for years.
  void _settleOld(List<Slab> slabs) {
    final base = slabs.last.top;
    final old = _lastSlabs;
    _old
      ..mesh = _meshOf([
        for (var i = slabs.length; i < old.length; i++)
          (_shifted(old[i], -base), i),
      ], _stone)
      ..position = Vector3(0, base, 0);
    _oldRise = old.last.top / base;
    _rodSlabs = old;
    _oldLeft
      ..snap(1)
      ..target = 0;
  }

  static Slab _shifted(Slab slab, double by) => Slab(
    x: slab.x,
    z: slab.z,
    width: slab.width,
    depth: slab.depth,
    bottom: slab.bottom + by,
    height: slab.height,
  );

  List<Slab> _lastSlabs = const [];
  double _oldRise = 1;
  final Node _old = Node(name: 'OldCairn')..visible = false;
  final Spring _oldLeft = Spring.withResponse(response: 0.5);

  static const int _inFrame = 42;
  bool _isWhole = true;

  // --- Quality ---

  double _sinceStale = 0, _tilt = 0;

  /// How far across the view the mist that hides a change of look has blown.
  double _mist = 1;

  /// How much the sky is painted in flat inks. It turns over with the mist.
  double _flat = 0, _flatFrom = 0;

  bool get _isMisty => _mist > 0 && _mist < 1;

  /// What each look does its own way fades out ahead of the change and back in
  /// after it, so there is nothing to see jump above and below the mist.
  double get _clear =>
      _isMisty ? smoothstep(0.02, 0.36, (_mist - 0.5).abs()) : 1;

  // The look changes at a calm moment, just after a stone lands or outside a
  // run. A device that is struggling cannot wait for the player long, though.
  void _adoptLook(double dt) {
    final next = scene.renderQuality.effectiveTier;
    final isStale = next != look.tier;
    _sinceStale = isStale ? _sinceStale + dt : 0;
    final isCalm = game.phase != Phase.playing || _sinceImpact < 0.1;
    if (isStale && !_isMisty && (isCalm || _sinceStale > 0.8)) {
      _mist = 1e-6;
      _flatFrom = _flat;
    }
    if (_isMisty) {
      final before = _mist;
      _mist = min(1, _mist + dt / 1.7);
      if (before < 0.5 && _mist >= 0.5) _applyLook();
      final to = next == RenderQualityTier.low ? 1.0 : 0.0;
      _flat = _flatFrom + (to - _flatFrom) * smoothstep(0.12, 0.88, _mist);
      _paintBackdrop();
    }
    final night = _hour.night, clear = _clear;
    scene.ambientOcclusion.intensity = look.occlusion * clear;
    scene.postProcess
      ..bloom.intensity = look.bloom * (1 + 0.6 * night) * clear
      ..vignette.intensity = look.vignette * clear
      ..filmGrain.intensity = look.grain * clear;
    _catcher.shadowIntensity = 0.4 * min(1, _hour.power / 4) * clear;
    final open = game.phase == Phase.title ? 0.25 : 1.0;
    _tilt = damp(_tilt, look.tiltShift * open, 0.35, dt);
    // Stars should stay points, so the lens closes down after dark.
    scene.depthOfField.blurScale = _tilt * 2.2 * (1 - 0.8 * night) * clear;
  }

  // Banks of mist in the hour's own colors, blown across the water. They
  // slow as they pass in front of the cairn, and leave the sky above and the
  // water below in view the whole way.
  void _drawMist(DrawList2D list, Tones tones) {
    if (!_isMisty) return;
    final w = viewSize.width, h = viewSize.height, sky = _hour.sky;
    final u = 2 * _mist - 1;
    final pink = mixInk(
      _ink(sky[2], 1),
      Palette.skyPink,
      0.36 * (1 - _hour.night),
    );
    for (final (i, (y, tall, wide, lag, color)) in [
      (-0.13, 0.44, 0.98, 0.1, tones.seen(_ink(sky[3], 1))),
      (0.05, 0.5, 1.06, -0.05, tones.seen(pink)),
      (
        0.22,
        0.42,
        1.0,
        0.04,
        tones.seen(mixInk(_ink(sky[1], 1), _tones.paper, 0.3)),
      ),
      (
        0.42,
        0.3,
        0.62,
        0.0,
        tones.seen(mixInk(_ink(sky[1], 1), _tones.paper, 0.16)),
      ),
    ].indexed) {
      final along = u + lag * (1 - u * u);
      // The lowest is a short one, over the foot of the cairn.
      final aside = i == 3 && !_isTall ? 0.1 * w * (1 - u * u) : 0.0;
      final x =
          aside + w * 1.32 * (0.22 * along + 0.78 * along * along * along);
      final bob = 5 * sin(_mist * 5 + i * 2);
      list
        ..save()
        ..translate(x + lag * w * 0.3, h * (y + (_isTall ? 0.03 : 0)) + bob)
        ..scale(w * wide, h * tall);
      for (final (j, alpha) in const [0.14, 0.2, 0.32].indexed) {
        list.drawCanvasPath(_wisps[i][j], color.withAlpha(alpha));
      }
      list
        ..drawCanvasPath(_banks[i], color)
        ..restore();
    }
  }

  static final List<CanvasPath> _banks = [
    for (var i = 0; i < 4; i++) _addBank(CanvasPath(), i, 1),
  ];

  // The thin edges around each bank, hollow where the bank itself will cover
  // them so nothing is shaded twice.
  static final List<List<CanvasPath>> _wisps = [
    for (var i = 0; i < 4; i++)
      [
        for (final grow in const [1.13, 1.08, 1.04])
          _addBank(
            _addBank(CanvasPath(fillType: PathFillType2D.evenOdd), i, grow),
            i,
            0.97,
          ),
      ],
  ];

  // A long cloud, one unit across, puffed along the top and combed out by the
  // wind along the bottom.
  static CanvasPath _addBank(CanvasPath path, int seed, double size) {
    const puffs = 7;
    double edge(double x) =>
        0.5 * pow(1 - pow((2 * x).abs(), 5), 1 / 3).toDouble();
    path.moveTo(-0.5 * size, 0.05 * size);
    void curve(double a, double b, double c, double d, double x, double y) =>
        path.cubicTo(
          a * size,
          b * size,
          c * size,
          d * size,
          x * size,
          y * size, //
        );
    var from = Vector2(-0.5, 0.05);
    for (var i = 1; i <= puffs; i++) {
      final x = -0.5 + i / puffs;
      final own = 0.86 + 0.14 * quirk(i + seed * 3, 2.3);
      final to = i == puffs ? Vector2(0.5, 0.05) : Vector2(x, -edge(x) * own);
      final rise = 0.13 + 0.04 * quirk(i + seed, 3.1);
      curve(
        from.x + 0.01,
        from.y - rise - (i == 1 ? 0.22 : 0),
        to.x - 0.03,
        to.y - rise - (i == puffs ? 0.22 : 0),
        to.x,
        to.y,
      );
      from = to;
    }
    for (var i = 1; i <= 4; i++) {
      final x = 0.5 - i / 4;
      final to = i == 4 ? Vector2(-0.5, 0.05) : Vector2(x, edge(x) * 0.8);
      curve(
        from.x - 0.02,
        from.y + (i == 1 ? 0.3 : 0.04),
        to.x + 0.12,
        to.y + (i == 4 ? 0.3 : 0.07),
        to.x,
        to.y,
      );
      from = to;
    }
    return path..close();
  }

  void _applyLook() {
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
      ..intensity = look.occlusion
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
    for (final layer in [
      _gauge, _titleLayer, _numeralLayer, //
      for (final rig in _menuRigs) ...rig.faces,
    ]) {
      layer.isLight = isPrint;
    }
    type.isKept = isPrint;
    _hands.visible = !isPrint;
    _nearHands.visible = isPrint;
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
    _catcher.shadowColor = const Rgba(0.25, 0.18, 0.34);
    _mirror.baseColorFactor = _shaded(light, min(1, 0.35 + 0.16 * power));
    _baseMirror.baseColorFactor = _shaded(foot, 0.4)..w = 0.42;
    _skyLight
      ..zenithColor = _hour.sky[4]
      ..horizonColor = _hour.sky[2]
      ..groundColor = _hour.sky[0]
      ..sunDirection = _hour.toLight
      ..sunColor = light * (0.4 * power);
    _tones = Tones(
      _inkAt(1),
      saturate((_hour.night - 0.25) / 0.75),
      isPrint: look.isPrint,
    );
    _inkSides();
    if (!_isMisty) _flat = look.isPrint ? 1 : 0;
    _paintBackdrop();
  }

  void _paintBackdrop() {
    final colors = Float32List(_backdropRows * 2 * 4);
    for (var i = 0; i < _backdropRows * 2; i++) {
      final up = (i ~/ 2) / (_backdropRows - 1);
      // A little brighter on the side the sun is on.
      final glow = 1 + (i.isEven ? 0.04 : -0.03) * (1 - _flat);
      final soft = _hour.skyAt(up, isPrint: false);
      final color = soft + (_hour.skyAt(up, isPrint: true) - soft) * _flat;
      colors.setAll(i * 4, _shaded(color, glow).storage);
    }
    _backdropMesh.updateColors(colors);
  }

  // The light on each side, worked out once here instead of for every pixel.
  // The flat tone of a face that looks toward [out].
  Vector4 _inkFacing(Vector3 out) {
    final around = (_hour.sky[2] + _hour.sky[4]) * (0.36 * _hour.ambient);
    final lit = max(0.0, out.dot(_toLight)) * _hour.power * 0.24;
    return _shaded(around + _hour.light * lit, 1);
  }

  void _inkSides() {
    if (!look.isPrint) return;
    Vector4 tone(int side) => _inkFacing(_sides[side]);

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
    _settle = 1;
    _streak = 0;
    _sinceImpact = 10;
    numeral.show(game.score);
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

  Timeline _fall = Timeline(), _opening = Timeline(), _scenery = Timeline();
  Timeline _orbit = Timeline();
  double _arrival = 0, _topArrival = 0;
  double _gaugeUp = 0, _constellation = 0, _turn = 0;

  // The opening. The cairn comes down onto the water, the ring it makes
  // spreads, and the letters of its name fall in beside one another.
  void _raiseTitle({required bool isFirst}) {
    final gauge = _gaugeUp, sky = _constellation;
    _scenery = _play([
      (0, 0.6, Ease.inOutQuad, (t) => _gaugeUp = gauge * (1 - t)),
      (0, 0.5, Ease.inOutSine, (t) => _constellation = sky * (1 - t)),
    ]);
    page.close();
    title.drop(delay: isFirst ? 1.3 : 0.35);
    prompt.show(_invitation, delay: isFirst ? 2.6 : 1.4);
    if (!isFirst) return;
    _ripples.clear();
    _sinceLap = 1;
    _opening = _play([
      (0.35, 0.55, Ease.inCubic, (t) => _arrival = 9 * (1 - t)),
      (0.7, 0.45, Ease.inCubic, (t) => _topArrival = 9 * (1 - t)),
    ]);
    _motion.play(
      Timeline()
        ..at(0.9, () {
          _sink.impulse(-1.6);
          _ripples.add(_Ripple(0, 0, 2.9, 4.5, 3.2, 1));
          sound.arrive(isTop: false);
        })
        ..at(1.15, () {
          _squash.impulse(-4.5);
          _sink.impulse(-0.8);
          sound.arrive(isTop: true);
        }),
    );
  }

  void _beginRun() {
    for (final timeline in [_opening, _scenery, _orbit]) {
      _motion.remove(timeline);
    }
    _didPassBest = false;
    _sweep = 1;
    // The press that starts a run knocks the name into the water.
    title.knock();
    prompt.hide();
    page.close();
    numeral.show(0);
    final gauge = _gaugeUp, sky = _constellation;
    final arrival = _arrival, topArrival = _topArrival;
    _scenery = _play([
      (0, 0.35, Ease.outCubic, (t) => _arrival = arrival * (1 - t)),
      (0, 0.35, Ease.outCubic, (t) => _topArrival = topArrival * (1 - t)),
      (0, 0.5, Ease.inOutSine, (t) => _constellation = sky * (1 - t)),
      (0.25, 1.1, Ease.outExpo, (t) => _gaugeUp = gauge + (1 - gauge) * t),
    ]);
  }

  // The ending. The rod measures the cairn, the number is carried down onto a
  // page where the run is drawn, and a new best is written in the sky.
  void _finishRun() {
    // Only a run that ended on a miss has a stone to draw falling.
    final missed = game.lastDrop;
    Course course(Slab slab, int i) => (
      x: (slab.x - slab.z) * sqrt1_2,
      width: (slab.width + slab.depth) / 2,
      height: slab.height,
      color: _ink(_stoneColor(i), 1),
    );
    page.open(
      [for (final (i, slab) in game.slabs.indexed) course(slab, i)],
      best: game.best,
      before: bestToBeat,
      isBest: game.isNewBest,
      fallen: missed == null ? null : course(missed.slab, missed.index),
      delay: 0.55,
    );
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
  int _streak = 0, _tallied = 0, _slidingFor = 0;
  final Spring _tally = Spring.withResponse(response: 0.3);
  final Spring _lesson = Spring.withResponse(response: 0.4);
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
    if (_streak > 0) _tallied = _streak;
    if (drop.offcut case final piece? when !reducedMotion) {
      final cut = drop.alongX ? piece.width : piece.depth;
      _lean.impulse(drop.side * (0.03 + 0.09 * cut));
    }
    if (!reducedMotion) {
      _plumb.impulse(drop.side * (drop.isPerfect ? 0.5 : 1.6));
    }
    numeral.show(game.score);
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
    scene.timeScale = isMiss
        ? 0.3 + 0.7 * Ease.inOutQuad(_phaseTime / 0.32)
        : 1;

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
      final grown = _overshoot(_sinceSlab / 0.32);
      _sliding.node
        ..position = Vector3(slab.x, slab.middle + enter, slab.z)
        ..scale = Vector3.all(max(0.01, grown));
    }
    for (final offcut in _offcuts) {
      if (offcut.update(dt)) _splash(offcut);
    }
    final left = max(0.0, _oldLeft.update(dt));
    _old
      ..visible = left > 0.002
      // The last of it draws in to nothing on the stone below.
      ..scale = Vector3(
        smoothstep(0, 0.22, left),
        max(0.004, left),
        smoothstep(0, 0.22, left),
      );
    _reflection.scale = Vector3(1, 1 + (_oldRise - 1) * left, 1);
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

  /// Brings the view back round from the closing orbit.
  final Spring _unwind = Spring.withResponse(response: 0.75);
  final Spring _daySpring = Spring.withResponse(response: 1.5);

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
      height = max(_isTall ? 17 : 9.6, (rise + 2.5) / (_isTall ? 0.34 : 0.72));
      focus = ((rise - 0.7) / 2 + (_isTall ? 0.09 * height : 0)) / _cosE;
      pan = _isTall ? 0 : -height * _aspect * 0.16;
    } else {
      _unwind.target = (_turn / (2 * pi)).roundToDouble() * 2 * pi;
      _turn = _unwind.update(dt);
    }
    if (game.phase == Phase.over) _unwind.snap(_turn);
    if (_zoom.value == 0) {
      _focus.snap(focus);
      _zoom.snap(height * 1.12);
    }
    // Watches a miss for a beat before letting go of the top.
    if (game.phase != Phase.over || _phaseTime > 0.2) {
      if (isHeld) {
        // Makes room for the menu's stones, and on a tall screen for the score
        // over the cairn as well.
        height *= _isTall ? 1.24 : 1.12;
        _isTall
            ? focus -= height * 0.19
            : pan -=
                  height *
                  _aspect *
                  (0.13 + 0.07 * saturate(3.4 - 2 * _aspect));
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
    _daySpring.target = time;
    _day = max(0, _daySpring.update(dt));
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
    for (final layer in [_gauge, _spray, _titleLayer]) {
      layer.rotation = upright;
    }
    _gauge
      // Far enough back to pass behind the sliding slab, and lowered by as
      // much as that raises it on screen, so its marks still meet the stones.
      ..position =
          _place(_isTall ? 2.12 : 2.5, 4.6) - Vector3(0, 4.6 * _sinE / _cosE, 0)
      ..visible = _gaugeUp > 0;
    final height = _zoom.value, width = height * _aspect;
    _starLayer
      ..visible = _hour.night > 0.3
      ..scale = Vector3(width, height, 1);
    // The name stands on the water under a point of the screen, given from the
    // middle as fractions of the view.
    _em = min(height * 0.3, width * 0.27);
    final away = ((_isTall ? -0.22 : -0.31) * height + _focus.value * _cosE);
    _word
      ..position = _place(_pan.value, away / _sinE)
      ..rotation = upright
      ..scale = Vector3.all(_em)
      ..visible = title.isVisible;
    _titleLayer
      ..position = _word.position
      ..visible = title.isVisible;
    _nearHands
      ..position = Vector3(0, 0, -_lens.near - 0.5)
      ..scale = Vector3.all(height / viewSize.height);
    _numeralLayer
      ..scale = Vector3.all(height / viewSize.height)
      ..visible = numeral.alpha.value > 0.004 && numeral.onPage.value < 0.996;
  }

  // --- The interface ---

  late final TitleStones title = TitleStones(type.solid);
  late final Numeral numeral = Numeral(type);
  late final Prompt prompt = Prompt(type);
  late final NotebookPage page = NotebookPage(type);
  final CornerStones corner = CornerStones();

  /// What the device in use calls a press.
  String pressVerb = 'Tap';
  String get _invitation => '$pressVerb to lay the first stone';

  // --- The name, in the cairn's own stone ---

  final Node _word = Node(name: 'Word');
  late final List<_Letter> _letters = [
    for (final stone in title.stones) _Letter(stone, _buildStone),
  ];

  // The same glyphs twice, with fewer points for the printed look.
  late final List<ExtrudedGlyph> _fineGlyphs = title.extrude(tolerance: 0.1);
  late final List<ExtrudedGlyph> _plainGlyphs = title.extrude(tolerance: 0.4);
  double _em = 1;

  // The cairn from its foot up, read from left to right.
  static int _courseOf(int order) => const [0, 3, 6, 8, 11, 8][order];

  void _moveTitle(double dt) {
    title.update(dt);
    if (!title.isVisible) return;
    final yaw = Matrix3.rotationY(_yaw);
    for (final (i, letter) in _letters.indexed) {
      final stone = letter.stone, alpha = saturate(stone.alpha.value);
      letter.node.visible = alpha > 0.004;
      if (!letter.node.visible) continue;
      if (letter.isPrint != look.isPrint) {
        letter
          ..isPrint = look.isPrint
          ..wear((look.isPrint ? _plainGlyphs : _fineGlyphs)[i]);
      }
      letter.node
        ..position = Vector3(
          stone.place.x,
          stone.rise,
          // Set down by hand, so none of them quite share a line.
          0.012 * quirk(stone.order, 3.7),
        )
        ..scale = Vector3(2 - stone.press, stone.press, 1)
        ..rotation =
            Quaternion.axisAngle(Vector3(0, 0, 1), -stone.turn.value) *
            Quaternion.axisAngle(
              Vector3(0, 1, 0),
              0.07 * quirk(stone.order, 1.7),
            );
      final mode = alpha < 0.996 ? AlphaMode.blend : AlphaMode.opaque;
      final color = _stoneColor(_courseOf(stone.order));
      // The word faces away from the sun, so its face is dressed paler, and its
      // edges are worn like the slabs' are.
      for (final (material, shade) in [
        (letter.face, 1.42), (letter.edge, 1.12), (letter.side, 0.95), //
      ]) {
        material
          ..alphaMode = mode
          ..baseColorFactor = (_shaded(color, shade)..w = alpha);
      }
      for (final (ink, facing, shade) in [
        (letter.faceInk, Vector3(-0.25, 0.42, 1), 0.92),
        (letter.edgeInk, Vector3(-0.2, 1, 0.3), 1.1),
        (letter.sideInk, Vector3(-0.2, 1, 0.3), 0.94),
      ]) {
        final tone = _inkFacing(yaw.transformed(facing.normalized()));
        ink
          ..alphaMode = mode
          ..baseColorFactor = (tone
            ..multiply(_shaded(color, shade))
            ..w = alpha);
      }
    }
  }

  void _drawTitleImage(DrawList2D list) => title.drawReflection(
    list,
    _em,
    TitleStones.depth / 2 * _em * _sinE / _cosE,
    (order) => _ink(_stoneColor(_courseOf(order)), 1),
    _tones.pageInk.withAlpha(0.42),
    isKept: look.isPrint,
  );

  Rgba get _numeralInk {
    final bold = saturate(numeral.weight.value);
    final sky = _inkAt(0.32 + 0.24 * bold);
    return mixInk(sky, _tones.pageInk, saturate(numeral.onPage.value));
  }

  /// How far the page has drawn up to make room for the settings.
  final Spring _aside = Spring.withResponse(response: 0.5);

  void _moveInterface(double dt) {
    final w = viewSize.width, h = viewSize.height;
    final isOver = game.phase == Phase.over && _phaseTime > 0.7;
    final digits = '${game.score}'.length;

    _aside.target = isOver && !_isTall && _hasNotes ? 1 : 0;
    final aside = saturate(_aside.update(dt));
    page
      ..digits = digits
      ..width = _isTall ? w * 0.9 : min(w * 0.42, h * 0.72) * (1 - 0.27 * aside)
      ..height = page.width * 0.8
      ..center = _isTall
          ? Vector2(0, safeTop + 86 + page.height / 2 - h / 2)
          : Vector2(-w * 0.255, -h * (0.1 + 0.145 * aside))
      ..update(dt);

    final foot = Vector2(
      // The rod stands close by on a narrow screen.
      _isTall
          ? (digits > 1 ? -w * 0.05 : 0)
          // In a small window it moves over to stay clear of a menu.
          : (isHeld ? max(0, _menuEdge + numeral.width / 2 + 8) : 0),
      _isTall ? h * (isHeld ? -0.27 : -0.18) + safeTop / 2 : h * -0.1,
    );
    final hung = min(h * 0.4, w * (_isTall ? 0.8 : 0.86) / max(2, digits));
    numeral
      ..place.target.setFrom(isOver ? page.numeralPlace(numeral.width) : foot)
      ..size.target = isOver ? page.numeralSize : hung
      ..weight.target = isOver ? 0.6 : min(game.streak, 8) / 8
      ..alpha.target = game.phase == Phase.title ? 0 : 1
      ..onPage.target = isOver ? 1 : 0;
    if (numeral.alpha.value < 0.004) {
      numeral
        ..place.snap(foot)
        ..size.snap(hung);
    }
    numeral.update(dt);
    _moveTitle(dt);

    corner
      ..center = Vector2(w / 2 - 44, safeTop + 44 - h / 2)
      ..update(dt);
    if (game.phase == Phase.title) prompt.show(_invitation);
    prompt
      ..size = min(26, w * 0.062)
      ..center = Vector2(0, h / 2 - safeBottom - 50)
      ..update(dt);
    _moveMenu(dt);
  }

  void _drawHands(DrawList2D list) {
    final tones = look.isPrint ? _tones.inScene(scene.exposure) : _tones;
    page.draw(list, tones, viewSize.height);
    numeral.draw(list, tones.seen(_numeralInk), isPage: true);
    final noteSize = min(25.0, viewSize.width * 0.052);
    for (final rig in _menuRigs) {
      rig.stone.drawNote(list, type, tones, noteSize);
    }
    prompt.draw(list, tones);
    _drawMist(list, tones);
    corner.draw(list, tones);
  }

  // --- The menu, built from the cairn's own stones ---

  /// Whether the last run is written up, and can be left.
  bool get isWritten => page.isWritten;

  final MenuStack _menu = MenuStack();
  late final List<_MenuRig> _menuRigs = [
    for (final stone in _menu.stones) _MenuRig(stone, type, () => _tones),
  ];

  /// The cairn's top stone as the menu was opened, which colors its stones.
  int _menuStone = 0;

  /// Where the menu stands, in pixels from the middle of the view.
  final Spring2 _menuAt = Spring2.withResponse(response: 0.6);
  double get _menuAcross =>
      (_menuAt.target.x * 2 / viewSize.width).clamp(-1, 1);

  /// How far right the menu will reach once it has settled.
  double _menuEdge = double.negativeInfinity;

  /// The stone that has the focus, counting from the top.
  int get menuFocus => _menu.focus;
  set menuFocus(int value) => _menu.focus = value;

  /// Where each stone of the open menu is, in pixels from the view's top left.
  final List<Rect2D> menuPlaces = [];

  /// Builds a menu of [items], or rolls the stones already standing over to
  /// what is new.
  void showMenu(
    List<MenuItem> items, {
    required Arrival arrival,
    int direction = 1,
  }) {
    if (_menu.isHidden) _menuStone = game.slabs.length - 1;
    _menu.show(
      items,
      arrival: arrival,
      lengthOf: (stone, item) => stone.lengthFor(item, type),
      fromBothSides: _isTall,
      direction: direction,
    );
  }

  void hideMenu() => _menu.hide();

  /// The menu stone drawn at a point of the view, in pixels from its top left.
  ///
  /// A ray through the point finds it, so the stone in front wins where two
  /// overlap on screen. A stone still on its way in answers for the place it
  /// is headed, so a press there does not miss.
  int? menuStoneAt(double x, double y) {
    final ray = scene.camera?.screenPointToRay(
      Vector2(x, y),
      Size2D(viewSize.width, viewSize.height),
    );
    int? found;
    var nearest = double.infinity;
    if (ray != null) {
      for (final (i, rig) in _menuRigs.indexed) {
        if (!rig.stone.isWanted || i >= menuPlaces.length) continue;
        final hit = raycastNode(rig.body, ray);
        if (hit == null || hit.distance >= nearest) continue;
        nearest = hit.distance;
        found = i;
      }
    }
    if (found != null) return found;
    final headed = menuPlaces.indexWhere(
      (place) =>
          x >= place.left &&
          x <= place.right &&
          y >= place.top &&
          y <= place.bottom,
    );
    return headed < 0 ? null : headed;
  }

  /// The notch under [x] pixels from the view's left on stone number [index].
  int notchUnder(double x, int index) {
    final place = menuPlaces[index], stone = _menuRigs[index].stone;
    final middle = (place.left + place.right) / 2;
    final unit = (place.right - place.left) / stone.width.value;
    return stone.notchAt((x - middle) / unit, stone.item!.notches.length);
  }

  /// Presses the focused stone, which gives a little under the hand.
  void pressMenu() => _menuRigs[menuFocus].stone.press.impulse(-5);

  /// Whether the settings are out, which have notes penciled to their left.
  bool get _hasNotes => _menuRigs.any((rig) => rig.stone.hasNote);

  void _moveMenu(double dt) {
    final w = viewSize.width, h = viewSize.height;
    final toWorld = _zoom.value / h;
    final unit = max(68.0, min(h * 0.122, w * 0.205));
    final scale = unit * toWorld;
    // Between the cairn and the near plane, clear of both.
    final depth = _cameraDistance - (_cameraDistance - _lens.near) * 0.46;

    final isLow = _menu.arrival == Arrival.raised;
    final side = _isTall
        ? (_hasNotes ? w * 0.115 : 0.0)
        : max(
            isLow ? page.center.x : -w * 0.25,
            _hasNotes ? unit * 1.75 + 124 - w / 2 : -w,
          );
    final level = isLow
        ? h / 2 - safeBottom - 34
        : (_isTall
              ? h * 0.45 - safeBottom
              : unit * MenuStone.thick * _cosE * 2 + 10);
    _menuAt.target.setValues(side, level);
    _menuEdge = _menuRigs.fold(-w, (edge, rig) {
      final MenuStone(:isWanted, :width) = rig.stone;
      return isWanted
          ? max(edge, side + (width.target / 2 + 0.35) * unit)
          : edge;
    });
    if (_menu.isHidden) _menuAt.snap(_menuAt.target);
    final Vector2(:x, y: bottom) = _menuAt.update(dt);
    final right = _camera.right, over = _camera.up, ahead = _camera.forward;
    final up = Vector3(0, 1, 0);
    final foot =
        _camera.position +
        right * (x * toWorld) -
        over * (bottom * toWorld) +
        ahead * depth;

    final tall = unit * _cosE;
    // The stones stand high over the water, so their shadows land well to one
    // side of them. A stone shoved in starts far enough out for its shadow to
    // be out of view too, and so comes in behind it.
    final light = _toLight;
    final top = _menuRigs.fold(0.0, (top, rig) => max(top, rig.stone.middle.y));
    final height = max(0.0, foot.y + (top + MenuStone.thick) * scale);
    final cast = light.dot(right).abs() * height / max(0.05, light.y) / toWorld;
    _menu
      ..isCalm = reducedMotion
      ..shoveReach = (w / 2 + (_isTall ? x.abs() : x) + cast) / unit + 3.6
      ..raiseReach = (h / 2 - bottom) / tall + 4
      ..update(dt);

    menuPlaces.clear();
    var shown = 0.0;
    final near = Vector3(sin(_yaw), 0, cos(_yaw));
    for (final (i, rig) in _menuRigs.indexed) {
      final stone = rig.stone, middle = stone.middle;
      shown = max(shown, saturate(stone.out.value));
      stone.end.setValues(
        x + (middle.x - stone.width.value / 2) * unit,
        bottom - middle.y * tall,
      );
      if (stone.isWanted) {
        // Where it is going to be, so a press lands on a stone still moving.
        final y = bottom - stone.rest * tall;
        final half = Vector2(stone.width.value * unit, MenuStone.thick * tall);
        menuPlaces.add(
          Rect2D.fromLTRB(
            w / 2 + x - half.x / 2,
            h / 2 + y - half.y / 2,
            w / 2 + x + half.x / 2,
            h / 2 + y + half.y / 2,
          ),
        );
      }
      rig.node.visible = stone.isShown;
      if (!stone.isShown) continue;

      final yaw = _yaw + stone.yaw, give = scale * stone.squash;
      rig.node
        ..position =
            foot + (right * middle.x + up * middle.y + near * middle.z) * scale
        ..scale = Vector3(scale, give, give)
        ..rotation =
            Quaternion.axisAngle(up, yaw) *
            Quaternion.axisAngle(Vector3(1, 0, 0), stone.roll);
      rig.facing = Matrix3.rotationY(yaw)
        ..multiply(Matrix3.rotationX(stone.roll));
      _showRig(rig, max(0, _menuStone - i));
    }
    // The sun dims a little and the lens finds the stones in hand.
    scene.exposure = 1 - 0.16 * saturate(_hold.value);
    scene.depthOfField.focusDistance =
        _cameraDistance + (depth - _cameraDistance) * Ease.smooth(shown);
  }

  void _showRig(_MenuRig rig, int index) {
    final shape = (index, look.isPrint);
    final stone = rig.stone;
    if (shape != rig.shape) {
      rig.shape = shape;
      const long = _MenuRig.length;
      if (look.isPrint) {
        final body = rig.printBody = _PrintBlock(
          long,
          MenuStone.thick,
          _stoneColor(index),
        );
        final peg = rig.printPeg = _PrintBlock(
          MenuStone.pegWidth,
          MenuStone.pegSize,
          _stoneColor(40),
        );
        rig.body.mesh = Mesh(body.mesh, _flatInk);
        rig.peg.mesh = Mesh(peg.mesh, _flatInk);
      } else {
        Slab block(double width, double size) => Slab(
          x: 0,
          z: 0,
          width: width,
          depth: size,
          bottom: 0,
          height: size,
        );
        final body = block(long, MenuStone.thick),
            peg = block(MenuStone.pegWidth, MenuStone.pegSize);
        rig.body.mesh = _meshOf([(body, index)], _stone, at: false);
        rig.peg.mesh = _meshOf([(peg, 40)], _stone, at: false);
      }
      rig.color = _ink(_stoneColor(index), 1);
    }
    rig.body.scale = Vector3(stone.width.value / _MenuRig.length, 1, 1);
    if (look.isPrint) {
      // Held up to the light, so they print a little paler than the cairn.
      Vector4 tone(Vector3 out) =>
          _inkFacing(rig.facing.transformed(out))
            ..multiply(Vector4(1.22, 1.22, 1.22, 1));
      rig.printBody!.shade(tone);
      rig.printPeg!.shade(tone);
    }
    final pegOut = max(0.0, stone.pegOut.value);
    rig.peg
      ..visible = pegOut > 0.02
      ..scale = Vector3.all(max(0.02, pegOut))
      ..position = stone.pegPlace;
    for (final (i, face) in rig.faces.indexed) {
      // From this far above, a face is out of sight once it has turned well
      // under or well over the back.
      final turned = (i - stone.turn.value + 0.5) % 4;
      face.visible = turned < 2.15 || turned > 3.85;
    }
  }

  // --- The sky, far behind the cairn ---

  void _drawSky(DrawList2D list) {
    final h = _zoom.value, w = h * _aspect;
    if (h == 0) return;
    _drawClouds(list, w, h, (1 - _hour.night) * _clear);
    // The sun comes down the right side of the frame late in the day, and the
    // moon climbs the left side after it.
    final sun = remap(_hour.at, 0.4, 0.74, 0, 1);
    if (sun > 0 && sun < 1) {
      final center = Vector2(w * 0.29, h * (-0.52 + 0.62 * sun));
      final low = 1 - smoothstep(0.66, 0.73, _hour.at);
      final r = _skyUnit * 0.105;
      _drawDisc(list, center, r, 0xFFFFF2D8, 0xFFFFA866, low);
    }
    final moon = remap(_hour.at, 0.735, 0.97, 0, 1);
    if (moon > 0 && moon < 1) {
      final climb = 0.62 * sin(pi / 2 * min(1, moon * 1.25)) - 0.12 * moon;
      final center = Vector2(w * (0.12 * moon - 0.36), h * (0.12 - climb));
      final r = _skyUnit * 0.075;
      final up =
          smoothstep(0.745, 0.8, _hour.at) *
          (1 - smoothstep(0.92, 0.96, _hour.at));
      _drawDisc(list, center, r, 0xFFF6F8FF, 0xFF99BDFF, up);
      for (final (x, y, size) in [(-0.3, 0.1, 0.26), (0.22, -0.3, 0.17)]) {
        final at = center + Vector2(x, y) * r;
        list.drawCircle(at, r * size, Rgba(0.82, 0.86, 1, 0.45 * up));
      }
    }
    if (_constellation > 0) _drawConstellation(list, w, h);
  }

  void _drawDisc(
    DrawList2D list,
    Vector2 at,
    double r,
    int color,
    int halo,
    double alpha,
  ) {
    final glow = Rgba.fromArgb32(halo);
    if (!look.isPrint) {
      list.drawCircle(
        at,
        r * 3.4,
        Rgba.white,
        gradient: CanvasGradient.radial(at, r * 3.4, [
          for (final share in [0.3, 0.09, 0.0]) glow.withAlpha(share * alpha),
        ]),
      );
    }
    list.drawCircle(at, r, Rgba.fromArgb32(color).withAlpha(alpha));
  }

  // Wisps, thinning out to nothing at both ends.
  void _drawClouds(DrawList2D list, double w, double h, double alpha) {
    for (var i = 0; i < look.clouds; i++) {
      final half = h * (0.14 + 0.06 * quirk(i, 3.1)), span = w + half * 4;
      final drift = _time * h * 0.004 * (1 + 0.5 * quirk(i, 1.7));
      final x = (span * (i * 0.618 % 1) + drift) % span - span / 2;
      final y = h * (-0.44 + 0.055 * i + 0.02 * quirk(i, 5.2));
      final thick = h * (0.007 + 0.003 * quirk(i, 2.2));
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
    list.opacity(_clear);
    final night = saturate((_hour.night - 0.3) / 0.7);
    for (var i = 0; i < look.stars; i++) {
      final x = i * 0.7548776662 % 1 - 0.5, y = i * 0.5698402909 % 1 - 0.5;
      final size = 0.6 + 0.4 * quirk(i, 4.7);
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
    final at = _isTall
        ? Vector2(w * -0.3, h * 0.04)
        : Vector2(w * 0.035, h * -0.32);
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

  // --- The air around the cairn ---

  // Dust in the sun by day, fireflies by night.
  void _drawAir(DrawList2D list) {
    list.opacity(_clear);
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
      final size = 0.024 + 0.012 * quirk(i, 6.1);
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
    sound.splash(offcut.area, _across(at), isWhole: offcut._isMiss);
    _sinceSplash = 0;
    _spray.position = Vector3(at.x, 0.02, at.z);
    _ripples.add(_Ripple(at.x, at.z, 0.15, 1.6 + _splashSize, 1.8, 0.85));
  }

  void _drawWater(DrawList2D list) {
    list.opacity(_clear);
    _castTitle(list);
    _drawGlints(list);
    for (final ripple in _ripples) {
      for (var ring = 0; ring < look.ripples; ring++) {
        final t = (ripple.age - ring * 0.16) / ripple.life, left = 1 - t;
        if (t <= 0 || t >= 1) continue;
        final alpha = ripple.strength * left * left / (1 + ring * 0.7);
        final radius = ripple.start + ripple.reach * Ease.outCubic(t);
        final width = 0.015 + 0.05 * left;
        final color = Rgba(1.06, 1.03, 1, alpha);
        final center = Vector2(ripple.x, ripple.z);
        if (!look.isPrint) {
          list.drawCircle(center, radius, color, strokeWidth: width);
          continue;
        }
        list
          ..save()
          ..translate(center.x, center.y)
          ..drawCanvasPath(
            ringPath(radius, radius, width),
            color,
            smoothEdges: true,
          )
          ..restore();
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
      final wave = sin(_time * (0.5 + 0.2 * quirk(i, 2.3)) + i * 1.7);
      final alpha = 0.26 * max(0.0, wave) * (1 - 0.4 * _hour.night);
      final x = _pan.value + ((i * 0.7548776662 % 1) - 0.5) * w + wave * 0.12;
      final y = (0.06 + (i * 0.5698402909 % 1) * 0.44) * h / _sinE - away;
      final half = (0.42 + 0.25 * quirk(i, 3.7)) * (0.8 + 0.2 * wave);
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
  void _castTitle(DrawList2D list) {
    // Everywhere else the stones cast shadows of their own.
    if (!title.isVisible || !look.isPrint) return;
    final light = _toLight, at = _word.position;
    list
      ..save()
      ..transform(
        cos(_yaw),
        -sin(_yaw),
        light.x / light.y,
        light.z / light.y,
        at.x,
        at.z,
      );
    title.cast(
      list,
      _em,
      Rgba(0.25, 0.18, 0.34, 0.3 * min(1.0, _hour.power / 4)),
    );
    list.restore();
  }

  Object? _shadeKey() =>
      (_shownSlabs, _paintedDay, look.isPrint, _toLight.x, _clear);

  // The printed look has no shadow map. A box casts a six-sided shape on flat
  // water, so these are those shapes, in one darker ink.
  void _drawShade(DrawList2D list) {
    if (!look.isPrint) return;
    list.opacity(_clear);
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

  void _drawSpray(DrawList2D list) {
    final t = _sinceSplash;
    if (t > 1.2) return;
    for (var i = 0; i < look.droplets; i++) {
      final speed = (2.6 + 1.3 * quirk(i, 3.3)) * (0.7 + 0.3 * _splashSize);
      final y = speed * t - 5 * t * t;
      if (y < 0) continue;
      final at = Vector2(quirk(i, 5.9) * (0.3 + 1.1 * t), -y);
      final size = 0.03 + 0.018 * quirk(i, 8.1);
      list.drawCircle(at, size, const Rgba(1.08, 1.06, 1.04, 0.9));
    }
  }

  // --- Around the working stone ---

  // A perfect drop. A ring of light opens from the seam, short rays shoot off
  // it, and the streak gathers as marks along the front edges.
  void _drawSeam(DrawList2D list) {
    final kept = saturate(_tally.value);
    if (kept < 0.004) return;
    final hw = game.top.width / 2, hd = game.top.depth / 2;
    final t = _sinceImpact, left = 1 - saturate(t / 0.75);
    if (left > 0 && _streak > 0) {
      final by = 0.12 + 0.42 * Ease.outExpo(t / 0.7);
      final ring = RRect2D.fromRectAndRadius(
        Rect2D.fromLTRB(-hw - by, -hd - by, hw + by, hd + by),
        0.12 + by * 0.8,
      );
      // A hard line inside two soft ones, which glows even without bloom.
      for (final (width, alpha) in [(0.34, 0.12), (0.17, 0.25), (0.055, 1.0)]) {
        final color = _glow(alpha * left * left, 1.12);
        final wide = width * (0.4 + 0.6 * left);
        if (!look.isPrint) {
          list.drawRRect(ring, color, strokeWidth: wide);
          continue;
        }
        list.drawCanvasPath(
          boxRingPath(hw + by, hd + by, 0.12 + by * 0.8, wide),
          color,
          smoothEdges: true,
        );
      }
      for (var i = 0; i < look.rays; i++) {
        final angle = 2 * pi * (i + 0.5) / look.rays;
        final way = Vector2(cos(angle), sin(angle));
        final edge = min((hw + 0.3) / way.x.abs(), (hd + 0.3) / way.y.abs());
        // The head shoots out and the tail catches up with it.
        final long = i.isEven ? 0.95 : 0.55;
        final since = t - 0.02 * (1 + quirk(i, 3.9));
        final head = edge + Ease.outExpo(since / 0.5) * long;
        final tail = edge + Ease.inOutCubic(since / 0.55) * long;
        if (head - tail < 0.01) continue;
        _stroke(list, way * tail, way * head, _glow(0.95), 0.035);
      }
    }
    // The streak is kept as a tally cut along the edge in front.
    for (var i = 0; i < min(_tallied, 10); i++) {
      final isNewest = i == min(_tallied, 10) - 1;
      final long = isNewest ? _overshoot((t - 0.1) / 0.35) * 0.16 : 0.16;
      final from = Vector2(hw + 0.14, hd - 0.02 - 0.17 * i);
      if (long <= 0) continue;
      _stroke(
        list,
        from,
        from + Vector2(long, 0),
        _glow(0.95 * kept, 1.05),
        0.045,
      );
    }
  }

  // On the top face lies the shadow of the sliding slab, when nothing else
  // casts one, and the lesson for a new player. Two bars close on the edges of
  // the stack as the slab lines up, and light on the beat to press.
  void _drawFace(DrawList2D list) {
    if (game.phase != Phase.playing && _lesson.value < 0.004) return;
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
    final taught = saturate(_lesson.value);
    if (taught < 0.004) return;
    final near = 1 - saturate(offset.abs() / game.reach);
    final beat =
        1 - smoothstep(Game.tolerance, Game.tolerance * 3.2, offset.abs());
    final faint = 0.35 + 0.4 * near;
    final color = _glow((faint + (1 - faint) * beat) * taught, 1 + 0.25 * beat);
    final reach = (alongX ? hw : hd) + 0.16 + 0.35 * offset.abs();
    final half = (alongX ? hd : hw) * (0.55 + 0.45 * near);
    for (final at in [-reach, reach]) {
      final a = alongX ? Vector2(at, -half) : Vector2(-half, at);
      final b = alongX ? Vector2(at, half) : Vector2(half, at);
      _stroke(list, a, b, color, 0.09 + 0.07 * beat);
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
    _moveBest(dt);
    _plumb
      ..target = _swayX.value * 9
      ..update(dt);
    _sinceSplash += dt;
    final isPlaying = game.phase == Phase.playing;
    _tally
      ..target = isPlaying && _streak > 0 ? 1 : 0
      ..update(dt);
    _lesson
      ..target = isPlaying && showHint && _phaseTime > 0.5 ? 1 : 0
      ..update(dt);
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
    (
      _fine(_marker.value),
      _fine(_flag.value),
      _shownSlabs,
      _fine(_bestAt.value),
    ),
    (_fine(_gaugeUp), _fine(_sweep), _fine(_zoom.value), _paintedDay),
    _sinceImpact < 0.6 ? _sinceImpact : 1,
    // The flag and the line it all hangs by are never quite still.
    (_fine(_plumb.value), _bestShown.value > 0.004 ? _fine(_time) : 0),
  );

  /// The height the top has at [score], or a close guess before it is built.
  double _heightAt(int score) => score + 2 < game.slabs.length
      ? game.slabs[score + 2].top
      : game.top.top + (score + 3 - game.slabs.length) * 0.54;

  final Spring _plumb = Spring.withResponse(response: 1.3, dampingRatio: 0.16);

  // A surveyor's rod. The part beside the cairn is painted in bands, one to a
  // stone, and each new stone paints one more.
  // What the rod is painted to. After a run the old paint stays until the arm
  // has come down past it.
  List<Slab> _rodSlabs = const [];

  void _drawGauge(DrawList2D list) {
    final alpha = saturate(_gaugeUp * 2.5);
    // It keeps its size on screen when the camera pulls back.
    final unit = max(9.6, _zoom.value) / 9.6;
    final span = (_marker.value + 2.6 * unit) * _gaugeUp;
    final half = 0.085 * unit, line = 0.028 * unit;
    final ink = _tones.ink.withAlpha(0.9 * alpha);
    final slip = _tones.slip * 0.025 * unit;
    void band(double low, double high, Rgba color) {
      if (high <= low) return;
      list.drawRect(
        Rect2D.fromLTRB(slip - half, slip - high, slip + half, slip - low),
        color.withAlpha(color.a * alpha),
        antiAlias: true,
      );
    }

    final isOld =
        _rodSlabs.length > game.slabs.length &&
        _marker.value > game.top.top + 0.02;
    if (!isOld) _rodSlabs = const [];
    final slabs = isOld ? _rodSlabs : game.slabs;
    final below = _focus.value - _zoom.value;
    band(max(0, below), span, _tones.paper.withAlpha(0.42));
    final every = unit > 2 ? 10 : 5;
    var low = max(0.0, below);
    for (var i = 2; i < slabs.length; i++) {
      final score = i - 2;
      final isNew = !isOld && i == slabs.length - 1;
      final grown = isNew ? Ease.outBack((_sinceImpact - 0.08) / 0.45) : 1.0;
      final from = slabs[i - 1].top;
      final painted = isOld ? min(span, _marker.value) : span;
      if (from >= painted) break;
      final top = min(painted, from + (slabs[i].top - from) * grown);
      if (top > below) {
        band(max(low, from), top, i.isEven ? _tones.red : _tones.paper);
        final isMajor = score > 0 && score % every == 0;
        // No two ticks are cut quite alike.
        final reach = (isMajor ? 0.34 : 0.13 + 0.03 * quirk(i, 2.3)) * unit;
        list.drawLine(
          Vector2(-half * 0.9, -top),
          Vector2(half + reach * saturate(grown), -top + 0.012 * quirk(i, 5.1)),
          ink,
          width: line * (isMajor ? 1.25 : 0.7 + 0.2 * quirk(i, 3.1)),
          cap: StrokeCap2D.round,
        );
        if (isMajor) {
          type.write(
            list,
            '$score',
            half + 0.45 * unit,
            0.1 * unit - top,
            0.36 * unit * (0.7 + 0.3 * saturate(grown)),
            ink.withAlpha(ink.a * saturate(grown)),
            voice: Voice.quiet,
          );
        }
      }
      low = top;
    }
    // The two edges, drawn down the bands a length at a time so they wander.
    final step = 0.9 * unit;
    for (var y = max(0.0, below); y < span; y += step) {
      final n = (y / step).round(), end = min(span, y + step);
      for (final side in [-1.0, 1.0]) {
        list.drawLine(
          Vector2(side * half + 0.008 * unit * quirk(n, 2.1), -y),
          Vector2(side * half + 0.008 * unit * quirk(n + 1, 2.1), -end),
          ink,
          width: line * (1 + 0.25 * quirk(n, side + 2)),
          cap: StrokeCap2D.round,
        );
      }
    }
    _drawBest(list, unit, span, alpha);
    _drawPlumb(list, unit, half, alpha);
    if (_sweep >= 1) return;
    final head = span * _sweep;
    list.drawLine(
      Vector2(0, -max(0.0, head - 2.4 * unit)),
      Vector2(0, -head),
      Palette.sunCream.withAlpha(sin(pi * _sweep) * alpha),
      width: half * 1.6,
      cap: StrokeCap2D.round,
    );
  }

  // The arm that rests on the top stone, with a plumb line hung from it that
  // takes up every sway of the cairn.
  void _drawPlumb(DrawList2D list, double unit, double half, double alpha) {
    final ink = _tones.ink.withAlpha(0.95 * alpha), y = -_marker.value;
    final hook = Vector2(-0.62 * unit, y - 0.05 * unit);
    list
      ..drawRect(
        Rect2D.fromLTRB(
          -half * 1.5,
          y - 0.09 * unit,
          half * 1.5,
          y + 0.09 * unit,
        ),
        ink,
        antiAlias: true,
      )
      ..save()
      ..translate(hook.x, hook.y)
      ..rotate(_plumb.value);
    final long = 1.25 * unit;
    list.drawLine(
      Vector2(0, 0),
      Vector2(0, long),
      ink.withAlpha(0.7 * alpha),
      width: 0.016 * unit,
    );
    list
      ..translate(_tones.slip * 0.015 * unit, long)
      ..scale(unit * 1.5)
      ..drawCanvasPath(_bob, ink, smoothEdges: true)
      ..translate(0, 0.012)
      ..scale(0.74, 0.8)
      ..drawCanvasPath(_bob, _tones.sun.withAlpha(alpha), smoothEdges: true)
      ..restore();
    penStroke(
      list,
      Vector2(-half, y),
      Vector2(-0.68 * unit, y - 0.06 * unit),
      0.075 * unit,
      ink,
      seed: 8,
    );
  }

  static final CanvasPath _bob = CanvasPath()
    ..moveTo(-0.035, -0.02)
    ..lineTo(0.035, -0.02)
    ..cubicTo(0.12, 0.05, 0.1, 0.15, 0, 0.3)
    ..cubicTo(-0.1, 0.15, -0.12, 0.05, -0.035, -0.02)
    ..close();

  // Once passed, the flag rides on top of the run that is beating it, and a
  // first best sends one up from the foot of the rod.
  void _drawBest(DrawList2D list, double unit, double span, double alpha) {
    final y = _bestAt.value;
    // It comes into view as the painted rod nears it.
    final near = alpha * saturate((span + 5 - y) / 2) * _bestShown.value;
    if (near < 0.004) return;
    final up = y + (0.16 + _flag.value * 0.14) * unit;
    final knot = Vector2(0.085 * unit, -up);
    drawFlag(list, knot, 0.62 * unit, _tones, _time * 3, alpha: near);
    type.write(
      list,
      'best',
      // On a narrow screen there is only room for it over the flag.
      (_isTall ? 0.2 : 0.8) * unit,
      (_isTall ? -0.27 : 0.08) * unit - up,
      0.27 * unit,
      _tones.ink.withAlpha(0.85 * near),
      voice: Voice.quiet,
    );
  }

  final Spring _bestAt = Spring.withResponse(response: 0.9, dampingRatio: 0.6);
  final Spring _bestShown = Spring.withResponse(response: 0.5);

  void _moveBest(double dt) {
    final isOver = game.phase == Phase.over && _phaseTime > 1.2;
    final best = isOver ? game.best : bestToBeat;
    _bestAt.target = _didPassBest || isOver && game.isNewBest
        ? game.top.top
        : _heightAt(best);
    _bestShown.target = best > 0 ? 1 : 0;
    if (_bestShown.value < 0.004) _bestAt.snap(0);
    _bestAt.update(dt);
    _bestShown.update(dt);
  }
}

/// A letter of the title in the scene. Its node stands at the middle of the
/// letter's foot, for it to lean and fall over from.
class _Letter {
  _Letter(this.stone, PhysicallyBasedMaterial Function() buildStone)
    : face = buildStone()..castsShadowWhenTranslucent = true,
      edge = buildStone()..castsShadowWhenTranslucent = true,
      side = buildStone()..castsShadowWhenTranslucent = true {
    node.add(
      _solid
        ..position = Vector3(
          -stone.foot.x,
          -stone.foot.y,
          TitleStones.depth / 2,
        ),
    );
  }

  final LetterStone stone;

  // It fades as it comes and goes, and keeps its shadow while it does.
  final PhysicallyBasedMaterial face, edge, side;
  final UnlitMaterial faceInk = UnlitMaterial();
  final UnlitMaterial edgeInk = UnlitMaterial(), sideInk = UnlitMaterial();

  final Node node = Node(name: 'Letter')..visible = false;
  final Node _solid = Node(name: 'Solid');
  bool? isPrint;

  void wear(ExtrudedGlyph glyph) => _solid.mesh = isPrint!
      ? glyph.mesh(
          faceInk,
          bevelMaterial: edgeInk,
          sideMaterial: sideInk,
          backMaterial: sideInk,
        )
      : glyph.mesh(
          face,
          bevelMaterial: edge,
          sideMaterial: side,
          backMaterial: side,
        );
}

/// A box for the printed look that can turn over. Its six sides share one mesh
/// and are toned in place as they come round to the light.
class _PrintBlock {
  _PrintBlock(double length, double size, this.color) {
    final half = Vector3(length, size, size) / 2;
    final positions = <double>[], indices = <int>[];
    for (final out in _outs) {
      final a = Vector3(out.y, out.z, out.x), b = out.cross(a);
      final first = positions.length ~/ 3;
      for (final corner in [-a - b, a - b, a + b, b - a]) {
        positions.addAll(((out + corner)..multiply(half)).storage);
      }
      indices.addAll([
        for (final i in const [0, 1, 2, 0, 2, 3]) first + i,
      ]);
    }
    mesh = MeshGeometry.fromArrays(
      positions: Float32List.fromList(positions),
      colors: Float32List(_outs.length * 4 * 4),
      indices: indices,
      storage: GeometryStorage.updatable,
    );
  }

  static final List<Vector3> _outs = [..._sides, Vector3(0, -1, 0)];

  final Vector3 color;
  late final MeshGeometry mesh;
  final Float32List _colors = Float32List(_outs.length * 4 * 4);

  /// Colors each side by the [tone] of the way it faces.
  void shade(Vector4 Function(Vector3 out) tone) {
    var isChanged = false;
    for (final (side, out) in _outs.indexed) {
      final ink = tone(out)..multiply(_shaded(color, 1));
      final at = side * 16;
      if ((_colors[at] - ink.x).abs() + (_colors[at + 2] - ink.z).abs() <
          1e-4) {
        continue;
      }
      isChanged = true;
      for (var i = 0; i < 4; i++) {
        _colors.setAll(at + i * 4, ink.storage);
      }
    }
    if (isChanged) mesh.updateColors(_colors);
  }
}

/// The nodes that carry one [MenuStone].
class _MenuRig {
  _MenuRig(this.stone, Lettering type, Tones Function() tones) {
    node.addAll([body, peg]);
    for (var i = 0; i < 4; i++) {
      final turn = -i * pi / 2;
      final face = _Layer(
        'Face',
        (list) => stone.draw(list, i, type, tones(), color),
        isLight: false,
      );
      face
        ..rotation = Quaternion.axisAngle(Vector3(1, 0, 0), turn)
        ..position = Matrix3.rotationX(
          turn,
        ).transformed(Vector3(0, 0, MenuStone.thick / 2 + 0.006));
      faces.add(face);
      node.add(face);
    }
  }

  /// How long the body is built, close to every width it is stretched to.
  static const double length = 3.2;

  final MenuStone stone;
  final Node node = Node(name: 'MenuStone');
  final Node body = Node(name: 'Body'), peg = Node(name: 'Peg');
  final List<_Layer> faces = [];

  /// What stands in for the stone in the printed look.
  _PrintBlock? printBody, printPeg;

  /// Which way it is turned, all told.
  Matrix3 facing = Matrix3.identity();

  Rgba color = Palette.chalk;
  Object? shape;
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
  double size = 1, area = 1;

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
    area = slab.width * slab.depth;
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
  final shrink = 0.994 + 0.006 * quirk(index, 1.9);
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
