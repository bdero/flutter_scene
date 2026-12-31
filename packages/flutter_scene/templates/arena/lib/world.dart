import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show TextPainter, TextSpan, TextStyle;
import 'package:flutter/widgets.dart'
    show Color, FontWeight, TextDirection, VoidCallback;
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'game.dart';

/// Every surface color in the game. One warm light and cool stone.
abstract final class Palette {
  static const night = Color(0xFF101830);
  static const haze = Color(0xFF0E1526);
  static const earth = Color(0xFF2A3142);
  static const stone = Color(0xFF8790A3);
  static const darkStone = Color(0xFF5D667A);
  static const bark = Color(0xFF3B4152);
  static const cloak = Color(0xFF5C6A86);
  static const scarf = Color(0xFFB04A20);
  static const shade = Color(0xFF1C2136);
  static const amber = Color(0xFFFF9F42);
  static const moon = Color(0xFF8FB4FF);
}

/// The woodcut's flat tones, each a lit side and a side in the dark. They are
/// what lands on screen, since nothing in that look is lit.
abstract final class Print {
  static const stone = (Color(0xFFB77A42), Color(0xFF26160F));
  static const course = (Color(0xFF8C5A31), Color(0xFF26160F));
  static const standing = (Color(0xFFC48A4E), Color(0xFF131A30));
  static const cloak = (Color(0xFFE3BC86), Color(0xFF2C2F44));
  static const scarf = (Color(0xFFE2602A), Color(0xFF75290F));
  static const shade = (Color(0xFF643A20), Color(0xFF0A0C16));
  static const bark = (Color(0xFF7A5230), Color(0xFF141A2E));
  static const tree = (Color(0xFF1B2440), Color(0xFF1B2440));
  static const earth = Color(0xFF090D1B);
  static const night = Rgba(0.055, 0.08, 0.19, 0.95);
  static const dusk = Rgba(0.09, 0.03, 0.03, 0.34);
}

/// Colors of the small lights, linear and above 1 so that bloom catches them.
abstract final class Glow {
  static final lantern = Vector3(7, 3.4, 1);
  static final bolt = Vector3(7, 2.9, 0.6);
  static final spark = Vector3(4.4, 1.2, 0.16);
  static final ember = Vector3(2.6, 0.46, 0.04);
  static final warmEyes = Vector3(3.2, 1.7, 0.6);
  static final coldEyes = Vector3(0.9, 3, 4.4);
  static final mote = Vector3(1.6, 0.85, 0.35);
}

/// The line work, drawn as light. Channels above 1 glow in the scene, which
/// the woodcut trades for flat color.
class Ink {
  const Ink.glowing()
    : lit = const Rgba(1.75, 1.05, 0.42),
      hot = const Rgba(2.3, 1.7, 1),
      cold = const Rgba(0.62, 1.2, 1.5),
      numeral = const Rgba(1.6, 1.05, 0.5),
      paper = const Rgba(1.12, 0.98, 0.78);

  const Ink.flat()
    : lit = const Rgba(1, 0.87, 0.52),
      hot = const Rgba(1, 0.97, 0.84),
      cold = const Rgba(0.42, 0.82, 1),
      numeral = const Rgba(1, 0.9, 0.62),
      paper = const Rgba(1, 0.9, 0.72);

  final Rgba lit;
  final Rgba hot;
  final Rgba cold;
  final Rgba numeral;
  final Rgba paper;

  static const groove = Rgba(0.015, 0.025, 0.07, 0.55);
  static const shadow = Rgba(0.01, 0.015, 0.05, 0.85);
}

/// What each quality tier means for this game. Nothing here changes how a run
/// plays, how far the lantern reaches or what can be seen coming.
///
/// Low is its own look rather than High with parts missing, a woodcut. It holds
/// no light and no lit material, because on a weak device every lit pixel is
/// dear whatever else is turned off. Everything is a flat tone, and the pool of
/// light, its shadows and its shading are drawn on the floor.
class QualityLook {
  QualityLook(this.tier);

  final RenderQualityTier tier;

  T _pick<T>(T low, T medium, T high) =>
      tier.pick(low: low, medium: medium, high: high);

  late final bool woodcut = _pick(true, false, false);
  late final Ink ink = _pick(
    const Ink.flat(),
    const Ink.glowing(),
    const Ink.glowing(),
  );
  late final double pixelRatio = _pick(1, 1.5, 2);

  late final int shadowSize = _pick(0, 512, 1024);
  late final double shadowSoftness = _pick(0, 1.4, 2.2);

  /// Segments around every turned shape, which the floor and lights follow.
  late final int detail = _pick(7, 12, 20);
  late final int branches = _pick(13 * 6, 40 * 6, 121 * 6);
  late final int emberLights = _pick(0, 0, 12);
  late final double bounce = _pick(0, 1, 1);
  late final bool occlusion = _pick(false, false, true);
  late final double bloom = _pick(0, 0.18, 0.22);
  late final double haze = _pick(0, 0.7, 1);
  late final bool shockwave = _pick(false, true, true);
  late final int motes = _pick(0, 40, 130);
  late final int mist = _pick(0, 7, 16);
  late final int fireflies = _pick(0, 5, 12);
  late final double sparks = _pick(0.5, 1, 1.6);
  late final int strokes = _pick(7, 10, 14);
}

/// Builds the scene and mirrors the game into it every frame.
class World {
  World(this.game);

  final Game game;
  final Scene scene = Scene();

  /// The view in logical pixels, and how much of its top the device covers.
  Size2D view = const Size2D(1280, 800);
  double topInset = 0;

  /// Freezes the scene's own time, and with it everything drawn from it.
  bool paused = false;

  /// Keeps the camera steady and the big moves short, for players who ask
  /// their device for less motion.
  bool calm = false;

  /// Whether to show the ghost touch that teaches the drag.
  bool hinting = false;

  static const double _startReach = 5;
  static const double _floorHeight = 0.115;
  static const double _chain = 0.42;
  static const double _signHeight = 800;
  static final Vector3 _hook = Vector3(0.4, 2.12, 0.46);
  static const String _name = 'LANTERN';

  late final _Glyphs _glyphs;
  late QualityLook _look = QualityLook(scene.renderQuality.effectiveTier);
  final List<_Rune> _runes = [];

  final Node _camera = Node(name: 'Camera');
  final Node _keeper = Node(name: 'Keeper');
  final Node _robe = Node(name: 'Robe');
  final Node _head = Node(name: 'Head');
  final Node _lantern = Node(name: 'Lantern');
  final Node _floor = Node(name: 'Floor');
  late final List<Mesh> _floors;
  late final List<Matrix4> _stonePlaces;
  late final InstancedMesh _flatStones;
  final UnlitMaterial _print = UnlitMaterial();
  final UnlitMaterial _keeperPrint = UnlitMaterial();

  // What only the woodcut shows, and what only the lit looks show.
  final List<Node> _flatOnly = [];
  final List<Node> _litOnly = [];
  final Node _sign = Node(name: 'Sign');
  final Node _lamp = Node(name: 'Lamp');
  late final Node _halo;
  late final PhysicallyBasedMaterial _stone = _matte(null);
  late final _Swarm _shades;
  late final _Swarm _glows;
  final List<PointLight> _smallLights = [];
  final List<Node> _smallLightNodes = [];
  final List<_Spark> _sparks = List.generate(200, (_) => _Spark());
  final List<_Mark> _marks = [];
  final List<double> _threats = List.filled(32, 0);
  final Expando<_ShadeLook> _shadeLooks = Expando();
  final math.Random _random = math.Random();
  final TimelineComponent _show = TimelineComponent();

  // The only shadow caster, since a point light draws six shadow maps.
  final PointLight _light = PointLight(
    color: Palette.amber.toLinearRgb(),
    // Gentler than nature, so it still reaches the standing stones.
    falloffExponent: 1.35,
    radius: 1.5,
    castsShadow: true,
    shadowNormalBias: 0.05,
  );
  // What the stone throws back, so the shadows are dim rather than dead.
  final PointLight _bounce = PointLight(
    color: Palette.scarf.toLinearRgb(),
    falloffExponent: 0.8,
    radius: 1.5,
  );
  // The moon is behind the clearing, so it only draws a cold rim along heads
  // and stone edges.
  final DirectionalLight _moon = DirectionalLight(
    direction: Vector3(0.35, -0.5, 0.8),
    color: Palette.moon.toLinearRgb(),
    intensity: 0.42,
  );
  final DistortionPulse _shock = DistortionPulse(thickness: 0.09);

  // Motion that reacts is on springs.
  final Spring3 _focus = Spring3.withResponse(response: 0.75);
  final Spring _tilt = Spring.withResponse(response: 1.5, value: 34);
  final Spring _zoom = Spring.withResponse(response: 1.6, value: 0.86);
  final Spring2 _swing = Spring2.withResponse(
    response: 1.15,
    dampingRatio: 0.16,
  );
  final Spring2 _trail = Spring2.withResponse(
    response: 0.5,
    dampingRatio: 0.32,
  );
  final Spring _bank = Spring.withResponse(response: 0.4, dampingRatio: 0.5);
  final Spring _nod = Spring.withResponse(response: 0.45, dampingRatio: 0.35);
  final Spring _filled = Spring.withResponse(response: 0.35, dampingRatio: 0.5);
  final CameraShake _shake = CameraShake(
    decayRate: 1.6,
    frequency: 14,
    maxTranslation: Vector3(0.4, 0.4, 0.2),
    maxRotation: Vector3(0.012, 0.012, 0.018),
  );
  final Wiggle _flicker = Wiggle(seed: 4, frequency: 7, amplitude: 0.09);
  final Wiggle _draftX = Wiggle(seed: 5, frequency: 0.5, amplitude: 0.13);
  final Wiggle _draftZ = Wiggle(seed: 6, frequency: 0.4, amplitude: 0.1);

  // Values the timelines and the frame loop share.
  final Vector3 _lanternAt = Vector3(0.4, 1.7, 0.46);
  final Vector3 _hookSpeed = Vector3.zero();
  Vector3 _hookWas = Vector3.zero();
  Phase _shownPhase = Phase.title;
  double _clock = 0;
  double _stride = 0;
  double _yaw = 0.5;
  double _reach = _startReach;
  double _life = 0;
  double _flare = 0;
  double _hitStop = 0;
  double _bloom = 0;
  double _hazeNow = 0;
  double _groove = 0;
  double _waveAge = 10;
  double _ringAge = 10;
  double _ringSize = 5;
  double _closeAge = 10;
  double _hud = 0;
  double _hint = 0;
  double _hintClock = 0;
  final List<double> _flames = List.filled(Game.maxFlames, 0);
  final List<double> _smoke = List.filled(Game.maxFlames, 10);
  int _nextSpark = 0;
  Timeline _growth = Timeline();

  // The word on the title, one brightness a letter, and how far the summary
  // has been written.
  final List<double> _letters = List.filled(_name.length, 0);
  double _sweep = 0;
  double _written = 0;
  double _tally = 0;
  double _signFade = 0;
  double _aspect = 1.6;
  double _run = 0;
  int _runFrom = 0;

  Future<void> load() async {
    await Scene.preload(canvas: true);
    _glyphs = await _Glyphs.paint();
    _buildLook();
    _buildClearing();
    _buildKeeper();
    _buildCrowd();
    _buildDrawings();
    scene.root.addComponent(_show);
    game.onEvent = _onEvent;
    scene.renderQuality
      ..adaptive = true
      ..changes.addListener(_applyQuality);
    _applyQuality();
    update(0);
  }

  /// Whether the title has been written out.
  bool get isTitled => _sweep >= 1;

  /// Whether the last embers have finished the summary.
  bool get isSummed => _written >= 1;

  /// Plays the opening. The lantern catches, swings across, and the word
  /// lights up under it.
  void open() {
    final quick = calm ? 0.4 : 1.0;
    _show.play(
      Timeline(timeScale: 1 / quick)
        ..tween(
          start: 0.2,
          duration: 0.9,
          ease: Ease.outBack,
          onUpdate: (t) => _life = t,
        )
        ..at(0.25, () => _flare = 1.4)
        ..at(0.75, () => _swing.impulse(Vector2(calm ? 0 : 5.2, 0.8)))
        ..tween(
          start: 0.9,
          duration: 1.7,
          ease: Ease.inOutSine,
          onUpdate: (t) => _sweep = t,
        )
        ..stagger(
          _name.length,
          0.2,
          (i, t) => _letters[i] = t,
          start: 1.0,
          duration: 0.8,
          ease: Ease.outExpo,
        )
        ..tween(
          start: 1.2,
          duration: 1.8,
          ease: Ease.outCubic,
          onUpdate: (t) => _groove = t,
        ),
    );
  }

  /// Applies the tier in effect, under a flare of the lantern that covers the
  /// change of look.
  void _applyQuality() {
    final was = _look;
    final look = _look = QualityLook(scene.renderQuality.effectiveTier);
    scene.renderQuality.maxPixelRatio = look.pixelRatio;
    _floor.mesh = _floors[look.tier.index];
    _shades.use(look.tier);
    _glows
      ..use(look.tier)
      ..flat = look.woodcut;
    for (final node in _flatOnly) {
      node.visible = look.woodcut;
    }
    for (final node in _litOnly) {
      node.visible = !look.woodcut;
    }
    for (final (i, node) in _smallLightNodes.indexed) {
      node.visible = i < look.emberLights;
    }
    scene
      ..directionalLight = look.woodcut ? null : _moon
      ..toneMapping = look.woodcut
          ? ToneMappingMode.linear
          : ToneMappingMode.aces
      ..fog.enabled = !look.woodcut
      ..ambientOcclusion.enabled = look.occlusion
      ..postProcess.vignette.enabled = !look.woodcut;
    if (was.woodcut != look.woodcut) _flare = math.max(_flare, 0.5);
    if (look.woodcut) {
      _bloom = _hazeNow = 0;
      return;
    }
    _light
      ..shadowMapResolution = look.shadowSize
      ..shadowSoftness = look.shadowSoftness;
  }

  /// Something drawn with every material the current look leaves out, for the
  /// view to warm up, so that a change of tier never stalls a frame.
  late final List<Node> unseen = [
    for (final mesh in _floors) Node(mesh: mesh),
    ..._shades.spares,
  ];

  static final List<QualityLook> _allLooks = [
    for (final tier in RenderQualityTier.values) QualityLook(tier),
  ];

  // --- Building ---

  void _buildLook() {
    final sky = GradientSkySource(
      zenithColor: Palette.night.toLinearRgb() * 8,
      horizonColor: Palette.night.toLinearRgb() * 5,
      groundColor: Palette.night.toLinearRgb(),
      sunColor: Vector3.zero(),
    );
    scene.environmentSettings = EnvironmentSettings(
      environment: EnvironmentMap.fromSky(sky),
      skybox: Skybox(sky),
      toneMapping: ToneMappingMode.aces,
      bloomEnabled: true,
      fogEnabled: true,
      fogMode: FogMode.linear,
      fogColor: Palette.haze.toLinearRgb(),
      ambientOcclusionMethod: AmbientOcclusionMethod.groundTruth,
      ambientOcclusionRadius: 0.5,
      ambientOcclusionIntensity: 1.2,
      vignetteEnabled: true,
      vignetteIntensity: 0.6,
      vignetteRadius: 0.8,
      vignetteSmoothness: 0.7,
    );
    scene.screenDistortion.pulses.add(_shock);
    final projection = PerspectiveProjection(fovRadiansY: 38 * degrees2Radians);
    _camera.addComponent(
      CameraComponent(activateOnMount: true, projection: projection),
    );
    scene.add(_camera);
  }

  void _buildClearing() {
    final random = math.Random(11);
    final (color, normal) = _stoneTextures(random);
    _stone
      ..baseColorTexture = color
      ..normalTexture = normal
      ..normalScale = 0.75
      ..roughnessFactor = 0.74;
    final earth = DiscGeometry(radius: 60, segments: 48);
    final branch = CylinderGeometry(
      bottomRadius: 0.1,
      topRadius: 0.06,
      radialSegments: 5,
      bottomCap: false,
      topCap: false,
    );
    final branches = _growTrees(random);
    Node trees(Geometry shape, Material material) {
      final mesh = InstancedMesh(geometry: shape, material: material);
      branches.forEach(mesh.addInstance);
      // Trunks come first, so drawing fewer branches only thins the twigs.
      mesh.drawSelector = (_) =>
          MeshDrawSelection(instanceCount: _look.branches);
      return Node(name: 'Trees')
        ..addComponent(InstancedMeshComponent(mesh))
        ..shadowCastingMode = ShadowCastingMode.off;
    }

    // The same stones at three levels of finish, cut from one seed.
    _floors = [
      for (final looks in _allLooks)
        Mesh(
          _flagstones(math.Random(12), looks),
          looks.woodcut ? _print : _stone,
        ),
    ];
    final ground = Matrix4.translationValues(0, -0.16, 0);
    _stonePlaces = _placeStones(random);
    final facing = Vector3(0, 0.25, -1);
    _flatStones = InstancedMesh(
      geometry: _carve(
        _standingStones([Matrix4.identity()], 0),
        Print.standing,
        facing,
      ),
      material: _print,
    );
    _stonePlaces.forEach(_flatStones.addInstance);
    _litOnly.addAll([
      Node(
        name: 'Stones',
        mesh: Mesh(_standingStones(_stonePlaces, 1), _stone),
      ),
      Node(name: 'Earth', mesh: Mesh(earth, _matte(Palette.earth)))
        ..localTransform = ground
        ..shadowCastingMode = ShadowCastingMode.off,
      trees(branch, _matte(Palette.bark)),
    ]);
    _flatOnly.addAll([
      Node(name: 'Flat stones')
        ..addComponent(InstancedMeshComponent(_flatStones)),
      Node(
        name: 'Flat earth',
        mesh: Mesh(earth, UnlitMaterial()..setBaseColor(Print.earth.toRgba())),
      )..localTransform = ground,
      trees(_carve(branch, Print.tree, facing), _print),
    ]);
    scene.addAll([
      _floor..shadowCastingMode = ShadowCastingMode.off,
      ..._litOnly,
      ..._flatOnly,
    ]);
  }

  // The keeper is three pieces that lag one another, a robe that hangs from
  // the neck, a head that nods, and the staff.
  void _buildKeeper() {
    const neck = 0.74;
    // Each piece comes twice, lit and carved for the woodcut. The lantern
    // always hangs ahead and to one side, so the carved light can stay put.
    void part(
      Node on,
      Geometry shape,
      Color color,
      (Color, Color) print, {
      Vector3? at,
      bool casts = true,
    }) {
      final place = at ?? Vector3(0, -neck, 0);
      final lit = Node(mesh: Mesh(shape, _matte(color)))
        ..position = place
        ..shadowCastingMode = casts
            ? ShadowCastingMode.on
            : ShadowCastingMode.off;
      final carved = _carve(shape, print, Vector3(0.7, 0.5, 0.7));
      final flat = Node(mesh: Mesh(carved, _keeperPrint))..position = place;
      _litOnly.add(lit);
      _flatOnly.add(flat);
      on.addAll([lit, flat]);
    }

    part(
      _robe,
      _turned(const [
        (0.44, 0.04), (0.45, 0.1), (0.36, 0.3), (0.26, 0.52), (0.19, 0.74), //
      ], fold: 0.04),
      Palette.cloak,
      Print.cloak,
    );
    part(
      _head,
      _turned(const [
        (0.31, 0.58), (0.31, 0.62), (0.25, 0.74), (0.16, 0.85), //
      ], fold: 0.03),
      Palette.scarf,
      Print.scarf,
    );
    part(
      _head,
      _turned(const [
        (0.17, 0.8), (0.235, 0.88), (0.245, 0.98), (0.2, 1.1), //
        (0.12, 1.24), (0.05, 1.36), (0.015, 1.42),
      ], droop: 0.22),
      Palette.cloak,
      Print.cloak,
    );
    final face = SphereGeometry(radius: 0.165, segments: 16, rings: 8);
    part(_head, face, Palette.shade, (
      Print.shade.$2,
      Print.shade.$2,
    ), at: Vector3(0, 0.97 - neck, 0.115));
    final crook = CatmullRomPath([
      Vector3(0.4, 0.04, 0.1),
      Vector3(0.4, 1.9, 0.14),
      Vector3(0.4, 2.2, 0.26),
      _hook,
    ]);
    final staff = TubeGeometry(
      crook,
      radius: 0.028,
      radialSegments: 6,
      stations: 20,
    );
    // The staff and the cage stand right beside the light, so they would only
    // smear it with shadow.
    part(
      _keeper,
      staff,
      Palette.bark,
      Print.bark,
      at: Vector3.zero(),
      casts: false,
    );
    // Only a base, a cap and a chain, with the flame open between them.
    for (final profile in const [
      [(0.1, -0.17), (0.12, -0.15), (0.12, -0.12), (0.02, -0.1)],
      [(0.13, 0.13), (0.05, 0.2), (0.012, 0.22), (0.012, _chain)],
    ]) {
      part(
        _lantern,
        _turned(profile),
        Palette.bark,
        Print.bark,
        at: Vector3.zero(),
        casts: false,
      );
    }
    for (final node in [_robe, _head]) {
      node.position = Vector3(0, neck, 0);
    }
    _keeper.addAll([_robe, _head]);
    scene.addAll([_keeper, _lantern]);
  }

  void _buildCrowd() {
    const profile = [
      (0.4, 0.02), (0.39, 0.16), (0.36, 0.42), (0.33, 0.68), //
      (0.27, 0.9), (0.17, 1.06), (0.05, 1.14),
    ];
    _shades = _Swarm(
      [
        for (final look in _allLooks)
          look.woodcut
              ? _carve(
                  _turned(profile, fold: 0.035, segments: look.detail),
                  Print.shade,
                  Vector3(0, 0.2, 1),
                )
              : _turned(profile, fold: 0.035, segments: look.detail),
      ],
      [
        // Its front is lit, since it is nearly always turned to the light.
        _print,
        for (var i = 0; i < 2; i++) _matte(Palette.shade),
      ],
      Game.maxShades + 12,
    );
    // Eyes, bolts, embers, sparks and motes differ only in size and color,
    // so all of them share a single draw.
    _glows = _Swarm(
      [
        IcosphereGeometry(radius: 1, subdivisions: 0),
        SphereGeometry(radius: 1, segments: 8, rings: 5),
        SphereGeometry(radius: 1, segments: 12, rings: 8),
      ],
      List.filled(3, UnlitMaterial()),
      760,
    );
    _glows.castNothing();
    _litOnly.add(_lamp);
    scene.addAll([
      _shades.node..name = 'Shades',
      _glows.node..name = 'Glows',
      _lamp
        ..addComponent(PointLightComponent(_light))
        ..addComponent(PointLightComponent(_bounce)),
    ]);
    for (var i = 0; i < 12; i++) {
      final light = PointLight(color: Vector3(1, 0.32, 0.05), range: 3.2);
      _smallLights.add(light);
      _smallLightNodes.add(Node()..addComponent(PointLightComponent(light)));
    }
    scene.addAll(_smallLightNodes);
  }

  // Every drawing here is the engine's own 2D. Most of it lies on the stone
  // or stands in the scene, so 3D hides it and it glows with everything else.
  void _buildDrawings() {
    final random = math.Random(3);
    for (var i = 0; i < _Rune.count; i++) {
      _runes.add(_Rune(i, random));
    }
    Node layer(
      String name,
      void Function(DrawList2D list) draw, {
      bool still = false,
      int order = 0,
      CanvasSpace space = CanvasSpace.world,
      CanvasBillboard billboard = CanvasBillboard.none,
    }) => Node(name: name)
      ..addComponent(
        CanvasLayer(
          layer: order,
          space: space,
          sceneReferred: space == CanvasSpace.world,
          billboard: billboard,
        ),
      )
      ..add(
        Node2D()
          ..addComponent(DrawList2DComponent(onDraw: draw, retained: still)),
      );
    // On the floor x runs right and y runs toward the viewer, as in the game.
    Matrix4 lying(double height) =>
        Matrix4.translationValues(0, height, 0)..rotateX(-math.pi / 2);
    scene.addAll([
      layer('Engraving', _drawEngraving, still: true)
        ..localTransform = lying(_floorHeight - 0.006),
      layer('Ink', _drawInk, order: 1)..localTransform = lying(_floorHeight),
      layer('Mist', _drawMist, order: 2)..localTransform = lying(0.42),
      _halo = layer(
        'Halo',
        _drawHalo,
        order: 3,
        billboard: CanvasBillboard.view,
      ),
      _sign..addAll([
        layer('Writing', _drawSign, order: 4, billboard: CanvasBillboard.view),
      ]),
      layer('Marks on the glass', _drawGlass, space: CanvasSpace.overlay),
    ]);
  }

  // --- Moments ---

  void _onEvent(GameEvent event, Vector2 at) {
    switch (event) {
      case GameEvent.began:
        _begin();
      case GameEvent.waveBegan:
        _waveAge = 0;
      case GameEvent.banished:
        final big = game.shades.any(
          (shade) => shade.big && shade.fading && shade.position == at,
        );
        _marks.add(_Mark(at.x, at.y, big, _random.nextDouble() * 6));
        _burst(at.x, at.y, big ? 16 : 6, big ? 3.6 : 2.4);
      case GameEvent.collected:
        _filled.target += 1;
        _flare = math.max(_flare, 0.16);
        _nod.impulse(1.2);
      case GameEvent.grew:
        _grow();
      case GameEvent.flameLost:
        _hit(at, 1);
      case GameEvent.lightDied:
        _hit(at, 1.4);
        _die();
    }
  }

  void _begin() {
    // A new run starts from a clean stone.
    _filled.snap(0);
    _show.remove(_growth);
    _run = 0;
    _marks.clear();
    for (final rune in _runes) {
      rune.glow = 0;
    }
    _ring(8);
    if (_shownPhase == Phase.title) {
      _guttering(0.13);
    } else {
      _show.play(
        Timeline()..tween(duration: 0.35, onUpdate: (t) => _signFade = 1 - t),
      );
    }
    _show.play(
      Timeline()
        ..tween(
          duration: calm ? 0.3 : 0.7,
          ease: Ease.outBack,
          onUpdate: (t) => _life = math.max(_life, t),
        )
        ..at(0.1, () {
          _flare = 1.2;
          _swing.impulse(Vector2(calm ? 0 : -3, 1.5));
        }),
    );
  }

  // The letters go out one after another, each with a last flutter and a few
  // falling embers.
  void _guttering(double gap) {
    _show.play(
      Timeline()..stagger(_name.length, gap, (i, t) {
        final flutter = math.sin(t * 40 + i * 2) > 0 ? 1.0 : 0.35;
        if (_letters[i] > 0.3 && t > 0.6) _shedEmbers(i);
        _letters[i] = (1 - Ease.inQuad(t)) * flutter;
      }, duration: 0.55),
    );
  }

  void _shedEmbers(int letter) {
    final width = _signWidth;
    final across = (letter + 0.5) / _name.length - 0.5;
    final right = _camera.right;
    for (var i = 0; i < 5 * _look.sparks; i++) {
      final at =
          _sign.position +
          right * ((across + (_random.nextDouble() - 0.5) * 0.08) * width);
      _spark(at.x, at.y, at.z, 0.7, -0.4);
    }
  }

  void _grow() {
    final level = game.growths;
    _flare = 0.9;
    _closeAge = 0;
    _filled.snap(0);
    _ring(game.lightReach);
    final first = (level * 5) % _Rune.count;
    // Light runs once around the engraving from the newest mark, which then
    // stays lit as a record.
    _show.play(
      _growth = Timeline()
        ..tween(
          duration: calm ? 0.8 : 1.7,
          ease: Ease.inOutCubic,
          onUpdate: (t) {
            _run = t;
            _runFrom = first;
            final reached = (t * _Rune.count).floor();
            for (var i = 0; i <= reached && i < _Rune.count; i++) {
              final rune = _runes[(first + i) % _Rune.count];
              if (i > reached - 3) rune.glow = 1.5;
            }
          },
        )
        ..then(() => _run = 0),
    );
  }

  void _hit(Vector2 at, double force) {
    _smoke[game.flames.clamp(0, Game.maxFlames - 1)] = 0;
    _flare = 1.4 * force;
    _ring(5);
    _burst(at.x, at.y, (18 * force).round(), 4.6);
    if (calm) return;
    _hitStop = 0.09 * force;
    _shake.addTrauma(0.55 * force);
    _focus.impulse(Vector3(0, -5 * force, 0));
    _swing.impulse(Vector2(4 * force, -5 * force));
    if (!_look.shockwave) return;
    _show.play(
      Timeline()..tween(
        duration: 0.6,
        ease: Ease.outCubic,
        onUpdate: (t) {
          scene.screenDistortion.enabled = t < 1;
          _shock
            ..radius = t * 0.9
            ..strength = 0.03 * force * (1 - t);
        },
      ),
    );
  }

  // The flame fails, there is a breath of dark while the eyes close in, and
  // then the last embers write the summary.
  void _die() {
    _written = _tally = 0;
    final pace = calm ? 1.6 : 1.0;
    _show.play(
      Timeline(timeScale: pace)
        ..tween(
          duration: 1.2,
          ease: Ease.linear,
          onUpdate: (t) {
            final flutter = 0.55 + 0.45 * math.sin(t * 46 + math.sin(t * 17));
            _life = (1 - Ease.inQuad(t)) * (t < 0.12 ? 1 : flutter);
          },
        )
        ..at(1.5, () => _signFade = 1)
        ..tween(
          start: 1.5,
          duration: 1.3,
          ease: Ease.inOutSine,
          onUpdate: (t) => _written = t,
        )
        ..tween(
          start: 1.7,
          duration: 1.1,
          ease: Ease.outCubic,
          onUpdate: (t) => _tally = t,
        )
        ..stagger(
          game.isNewBest ? _Rune.count : 0,
          0.035,
          (i, t) => _runes[i].glow = math.max(_runes[i].glow, 1.6 * t),
          start: 2.9,
          duration: 0.3,
        ),
    );
  }

  void _ring(double size) {
    _ringAge = 0;
    _ringSize = size;
  }

  void _burst(double x, double y, int count, double force) {
    for (var i = 0; i < count * _look.sparks; i++) {
      final push = force * (0.35 + _random.nextDouble());
      _spark(x, 0.4 + _random.nextDouble() * 0.5, y, push, 1.2 + push * 0.5);
    }
  }

  void _spark(double x, double y, double z, double push, double lift) {
    final spark = _sparks[_nextSpark++ % _sparks.length];
    spark.life = 1;
    spark.position.setValues(x, y, z);
    spark.velocity.setFrom(_around(_random.nextDouble() * 6.3, push, lift));
  }

  // --- Every frame ---

  /// Places everything for the current moment of the game.
  void update(double dt) {
    // Hit stop is counted in real time, which slowed time has to be undone
    // for.
    if (_hitStop > 0 && scene.timeScale > 0) _hitStop -= dt / scene.timeScale;
    scene.timeScale = paused ? 0 : (_hitStop > 0 ? 0.08 : 1);
    _clock += dt;
    _shownPhase = game.phase;
    final blend = game.blend;
    final x = game.keeper.xAt(blend);
    final z = game.keeper.yAt(blend);
    _shades.clear();
    _glows.clear();
    _updateKeeper(dt, x, z);
    _updateLight(dt, x, z);
    _updateInk(dt, x, z);
    _placeShades(dt, blend, x, z);
    _placeBolts(blend);
    _placeEmbers(blend);
    _placeSparks(dt);
    _placeAir(x, z);
    _shades.flush();
    _glows.flush();
    _updateCamera(dt, x, z);
  }

  void _updateKeeper(double dt, double x, double z) {
    final velocity = game.keeper.velocity;
    final pace = velocity.length / Game.keeperSpeed;
    final yawWas = _yaw;
    if (pace > 0.05) {
      final heading = math.atan2(velocity.x, velocity.y);
      _yaw = dampAngle(_yaw, heading, 0.06, dt);
    }
    final turning = dt > 0 ? (_yaw - yawWas) / dt : 0.0;
    _bank.target = (turning * -0.035).clamp(-0.3, 0.3);
    _trail.target
      ..setFrom(velocity)
      ..scale(0.075);
    final before = _stride;
    _stride += dt * 10 * pace;
    if ((before / math.pi).floor() != (_stride / math.pi).floor()) {
      // Each footfall settles the head and jolts the lantern a little.
      _nod.impulse(1.6 * pace);
      _swing.impulse(Vector2(velocity.y, -velocity.x)..scale(0.03));
    }
    final step = math.sin(_stride).abs();
    final breath = math.sin(_clock * 1.8) * 0.012;
    final slump = game.phase == Phase.over ? 1 - _life : 0.0;
    final body = Matrix4.translationValues(x, 0.03 + step * 0.1 * pace, z)
      ..rotateY(_yaw)
      ..rotateX(0.12 * pace + 0.2 * slump)
      ..rotateZ(_bank.update(dt) + math.sin(_stride) * 0.05 * pace);
    _keeper.localTransform = body;

    final lag = _trail.update(dt);
    final sine = math.sin(_yaw), cosine = math.cos(_yaw);
    final back = lag.x * sine + lag.y * cosine;
    final side = lag.x * cosine - lag.y * sine;
    final squash = 1 - 0.05 * (1 - step) * pace + breath;
    _robe.localTransform = Matrix4.translationValues(0, 0.74, 0)
      ..rotateX(back)
      ..rotateZ(-side)
      ..scaleByDouble(2 - squash, squash, 2 - squash, 1);
    _head.localTransform = Matrix4.translationValues(0, 0.74 + breath, 0)
      ..rotateX(_nod.update(dt) + 0.35 * slump)
      ..rotateZ(-side * 0.4);

    _updateSwing(dt, body.transformed3(_hook));
    if (_life < 0.05) return;
    final head = _head.globalTransform;
    for (final eye in const [-0.065, 0.065]) {
      _glows.add(Glow.warmEyes)
        ..setFrom(head)
        ..translateByDouble(eye, 0.25, 0.27, 1)
        ..scaleByDouble(0.024, 0.024, 0.024, 1);
    }
  }

  // The lantern hangs from the staff on a chain. Whatever the hook does, the
  // chain follows late and swings past, and the light goes with it.
  void _updateSwing(double dt, Vector3 hook) {
    if (dt > 0) {
      final speed = (hook - _hookWas) / dt;
      final jumped = hook.distanceToSquared(_hookWas) > 1;
      if (!jumped) {
        final push = speed - _hookSpeed;
        final give = (calm ? 0.12 : 0.42) / _chain;
        _swing.impulse(Vector2(-push.x, -push.z)..scale(give));
      }
      _hookSpeed.setFrom(jumped ? Vector3.zero() : speed);
      _hookWas = hook;
      _swing.target.setValues(_draftX.update(dt), _draftZ.update(dt));
    }
    final angle = _swing.update(dt);
    if (angle.length > 1.1) angle.scale(1.1 / angle.length);
    final (x, z) = (math.sin(angle.x), math.sin(angle.y));
    final hang = math.sqrt(math.max(0.1, 1 - x * x - z * z));
    _lanternAt
      ..setValues(x, -hang, z)
      ..scale(_chain)
      ..add(hook);
    _lantern.localTransform = Matrix4.translation(_lanternAt)
      ..rotateZ(angle.x)
      ..rotateX(-angle.y);
  }

  void _updateLight(double dt, double x, double z) {
    final target = game.phase == Phase.playing ? game.lightReach : _startReach;
    _reach = damp(_reach, target, 0.22, dt);
    _flare = damp(_flare, 0, 0.2, dt);
    // A richer tier eases in here rather than popping.
    _bloom = damp(_bloom, _look.bloom, 0.4, dt);
    _hazeNow = damp(_hazeNow, _look.haze, 0.4, dt);
    final alive = _life * (1 + _flicker.update(dt)) * (1 + _flare * 0.6);
    final grown = math.pow(_reach / _startReach, 1.3);
    _light
      ..range = _reach * 2.8
      ..intensity = 42.0 * grown * alive;
    _bounce
      ..range = _reach * 2
      ..intensity = 1.5 * _look.bounce * alive;
    _lamp.position = _lanternAt;
    final woken = saturate(_life);
    scene.exposure = _look.woodcut ? 1 : 0.62 + 0.38 * woken;
    if (_look.woodcut) _updatePrint(woken);
    scene.postProcess.bloom
      ..enabled = _bloom > 0.01
      ..intensity = _bloom;
    _halo.position = _lanternAt;
    if (_life > 0.03) {
      final size = 0.12 * _life * (1 + _flare * 0.35);
      _glows.add(Glow.lantern)
        ..translateByVector3(_lanternAt)
        ..scaleByDouble(size, size * 1.25, size, 1);
    }
    _lightEmbers(alive);
  }

  // The woodcut has no light to dim, so what the lantern would light is told
  // how much of it there is.
  void _updatePrint(double woken) {
    final keeper = 0.12 + 0.88 * woken;
    _keeperPrint.baseColorFactor = Vector4(keeper, keeper, keeper, 1);
    for (final (i, place) in _stonePlaces.indexed) {
      final at = place.getTranslation();
      _flatStones.setInstanceColor(i, _printTone(at.x, at.z, 1.5));
    }
  }

  // White inside the pool, and the blue of the night beyond [margin] pools.
  Vector4 _printTone(double x, double z, double margin) {
    final (dx, dz) = (x - _lanternAt.x, z - _lanternAt.z);
    final away = math.sqrt(dx * dx + dz * dz);
    final dark = away < _pool * margin ? 0.0 : 1.0;
    return Vector4(1 - 0.94 * dark, 1 - 0.88 * dark, 1 - 0.5 * dark, 1);
  }

  /// How far the drawn pool of light spreads, which closes as the flame dies.
  double get _pool =>
      _reach *
      1.06 *
      saturate(_life) *
      (1 + _flicker.value * 0.25 + _flare * 0.06);

  // Bolts light the stone as they pass, then whatever embers are left get
  // the rest of the budget.
  void _lightEmbers(double alive) {
    final blend = game.blend;
    var used = 0;
    void shine(double x, double height, double z, double intensity) {
      if (used >= _look.emberLights) return;
      _smallLightNodes[used].position = Vector3(x, height, z);
      _smallLights[used++].intensity = intensity;
    }

    for (final bolt in game.bolts) {
      shine(bolt.xAt(blend), 0.8, bolt.yAt(blend), 2.6);
    }
    for (final ember in game.embers) {
      final age = Ease.outCubic(ember.age / 0.5);
      shine(ember.xAt(blend), 0.35, ember.yAt(blend), 0.75 * age * _life);
    }
    for (var i = used; i < _look.emberLights; i++) {
      _smallLights[i].intensity = 0;
    }
  }

  void _updateInk(double dt, double x, double z) {
    _ringAge += dt;
    _closeAge += dt;
    _waveAge += dt;
    _hintClock += dt;
    _filled.update(dt);
    final playing = game.phase == Phase.playing;
    _hud = damp(_hud, playing ? 1 : 0, 0.12, dt);
    _hint = damp(_hint, playing && hinting ? 1 : 0, 0.15, dt);
    for (var i = 0; i < Game.maxFlames; i++) {
      _flames[i] = damp(_flames[i], i < game.flames ? 1 : 0, 0.07, dt);
      _smoke[i] += dt;
    }
    for (final mark in _marks) {
      mark.age += dt;
    }
    _marks.removeWhere((mark) => mark.age > mark.life);
    // The grooves drink the light as it passes and give it back slowly.
    for (final (i, rune) in _runes.indexed) {
      // One mark stays lit for each growth, spread around the circle.
      final turn = i * 17 % _Rune.count;
      rune.kept = playing && turn > 0 && turn <= game.growths ? 1 : 0;
      final away = rune.middle.distanceTo(Vector2(_lanternAt.x, _lanternAt.z));
      final lit = 0.85 * smoothstep(2.7, 0.9, away) * _life;
      final rest = 0.5 * rune.kept * _life;
      rune.glow = math.max(lit, damp(rune.glow, rest, 0.55, dt));
    }
  }

  void _placeShades(double dt, double blend, double keeperX, double keeperZ) {
    for (final shade in game.shades) {
      final look = _shadeLooks[shade] ??= _ShadeLook();
      final x = shade.xAt(blend);
      final z = shade.yAt(blend);
      final sway = math.sin(_clock * (shade.big ? 1.5 : 2.6) + shade.order);
      // It rears up when it falters and stretches out when it rushes.
      final speed = shade.velocity.length;
      final effort = shade.speed > 0 ? speed / shade.speed - 1 : 0.0;
      look.stretch.target = effort < -0.4 ? 1.16 : 1 + 0.16 * effort;
      final tall = look.stretch.update(dt);
      final arrived = Ease.outBack(shade.age / 0.8);
      final gone = 1 - shade.fade / Shade.fadeTime;
      final puff = shade.fading ? _collapse(gone) : 1 + 0.14 * shade.hurt;
      final size = (shade.big ? 1.8 : 1.0) * arrived * puff;
      if (size < 0.01) continue;

      // Hunting shades look where they drift, the rest watch the keeper.
      final hunting = game.phase == Phase.playing && speed > 0.4;
      final yaw = hunting
          ? math.atan2(shade.velocity.x, shade.velocity.y)
          : math.atan2(keeperX - x, keeperZ - z);
      look.yaw = look.yaw == null ? yaw : dampAngle(look.yaw!, yaw, 0.09, dt);
      final wide = 1 / math.sqrt(math.max(0.2, tall));
      final heat = shade.hurt;
      final glow = Vector3(1 + 7 * heat, 1 + 2.5 * heat, 1 + 0.5 * heat);
      if (_look.woodcut) glow.multiply(_printTone(x, z, 1).xyz);
      final body = _shades.add(glow)
        ..translateByDouble(x, 0.05 + 0.05 * sway + 0.6 * gone, z, 1)
        ..rotateY(look.yaw! + sway * 0.12)
        ..rotateX(0.14 + 0.3 * effort.clamp(-0.6, 0.8))
        ..rotateZ(sway * (shade.big ? 0.15 : 0.09))
        ..scaleByDouble(size * wide, size * tall, size * wide, 1);
      final blink = math.sin(_clock * 0.9 + shade.order * 2.3) > 0.985;
      // Eyes widen with the shock of being hit.
      final open = (blink ? 0.1 : 1.0) * (1 + 0.6 * heat);
      for (final side in const [-0.115, 0.115]) {
        _glows.add(Glow.coldEyes, saturate(arrived) * (1 - gone))
          ..setFrom(body)
          ..translateByDouble(side, 0.88, 0.25, 1)
          ..scaleByDouble(0.045, 0.06 * open, 0.035, 1);
      }
    }
  }

  // A banished shade swells past itself, then falls in to nothing.
  static final EaseCurve _swell = Ease.outBackBy(0.2);
  static double _collapse(double t) => t < 0.35
      ? 1 + 0.26 * _swell(t / 0.35)
      : 1.26 * (1 - Ease.inBack((t - 0.35) / 0.65));

  void _placeBolts(double blend) {
    for (final bolt in game.bolts) {
      // A bolt leaves the lantern and sinks to the height of a shade.
      final sink = Ease.outQuad(bolt.age / 0.3);
      final height = remap(sink, 0, 1, _lanternAt.y, 0.62);
      final size = 0.055 * Ease.outBack(bolt.age / 0.12);
      _glows.add(Glow.bolt)
        ..translateByDouble(bolt.xAt(blend), height, bolt.yAt(blend), 1)
        ..rotateY(math.atan2(bolt.velocity.x, bolt.velocity.y))
        ..scaleByDouble(size, size, 0.44, 1);
    }
  }

  void _placeEmbers(double blend) {
    for (final ember in game.embers) {
      final age = ember.age;
      // Out in a hop, one smaller bounce, then it hovers.
      final hop = switch (age) {
        < 0.42 => 0.95 * 4 * (age / 0.42) * (1 - age / 0.42),
        < 0.68 => 0.24 * 4 * ((age - 0.42) / 0.26) * (0.68 - age) / 0.26,
        _ => 0.11 * Ease.smooth((age - 0.68) / 0.5),
      };
      final bob = math.sin(_clock * 3 + ember.position.x * 5);
      final left = saturate((Game.emberLifetime - age) / 4);
      final size = 0.085 * Ease.outBack(age / 0.3) * left * _life;
      if (size < 0.004) continue;
      final height = 0.13 + hop + 0.04 * bob * saturate(age - 0.7);
      _glows.add(Glow.ember, 1 + 0.25 * bob)
        ..translateByDouble(ember.xAt(blend), height, ember.yAt(blend), 1)
        ..scaleByDouble(size, size, size, 1);
    }
  }

  void _placeSparks(double dt) {
    for (final spark in _sparks) {
      spark.life -= dt * 1.6;
      if (spark.life <= 0) continue;
      spark.velocity
        ..scale(math.exp(-2.6 * dt))
        ..y -= 3.4 * dt;
      spark.position.addScaled(spark.velocity, dt);
      spark.position.y = math.max(0.12, spark.position.y);
      final size = 0.045 * spark.life;
      _glows.add(Glow.spark)
        ..translateByVector3(spark.position)
        ..scaleByDouble(size, size, size, 1);
    }
  }

  // Dust hangs in the lit air and a few fireflies keep to the dark. Both are
  // worked out from their number alone, so they need no state.
  void _placeAir(double x, double z) {
    for (var i = 0; i < _look.motes; i++) {
      double drift(int axis, double about) {
        final way = _scatter(i, axis) * 12 + _clock * (_scatter(i, 9) - 0.4);
        return about + (way - about) % 12 - 6;
      }

      final height = 0.4 + 2.6 * pingPong(_scatter(i, 3) * 2 + _clock * 0.05);
      final at = Vector3(drift(1, x), height, drift(2, z));
      final near = 1 - at.distanceTo(_lanternAt) / 4.4;
      if (near <= 0) continue;
      final size = 0.016 * near;
      _glows.add(Glow.mote, near * _life)
        ..translateByVector3(at)
        ..scaleByDouble(size, size, size, 1);
    }
    for (var i = 0; i < _look.fireflies; i++) {
      final phase = _scatter(i, 5) * 20;
      final wander = _clock * 0.12 + phase;
      final at = _around(
        phase + math.sin(wander) * 0.7,
        11.6 + 1.8 * math.sin(wander * 1.7),
        1.1 + 0.6 * math.sin(wander * 2.3),
      );
      final pulse = smoothstep(0.1, 0.9, math.sin(_clock * 1.3 + phase * 3));
      _glows.add(Glow.mote, 2.2 * pulse)
        ..translateByVector3(at)
        ..scaleByDouble(0.03 * pulse, 0.03 * pulse, 0.03 * pulse, 1);
    }
  }

  static double _scatter(int index, int axis) {
    final wave = math.sin(index * 12.9898 + axis * 78.233) * 4375.85;
    return wave - wave.floorToDouble();
  }

  void _updateCamera(double dt, double x, double z) {
    // Each phase has its shot, and the springs make the move between them.
    final (tilt, zoom, height) = switch (game.phase) {
      Phase.title => (35.0, 0.88, 1.5),
      Phase.playing => (54.0, 1.0, 0.2),
      Phase.over => (60.0, 0.94, 0.2),
    };
    _tilt.target = tilt;
    _zoom.target = zoom;
    if (calm) {
      _tilt.snap(tilt);
      _zoom.snap(zoom);
    }
    // Follow a little less than fully, so walking to the edge shows more of
    // the clearing than of the dark, and lean ahead of the keeper.
    final ahead = game.keeper.velocity * (calm ? 0 : 0.3);
    _focus.target.setValues(x * 0.8 + ahead.x, height, z * 0.8 + ahead.y);
    final focus = _focus.update(dt);

    // Far enough for the height on a wide screen, and for the pool of light
    // to fit the width on a tall one.
    final aspect = view.width / math.max(1, view.height);
    final slope = math.tan(19 * degrees2Radians);
    final wide = 17 + 0.9 * (_reach - _startReach);
    final tall = (_reach + 0.2) / slope / aspect;
    final distance = math.max(wide, tall) * _zoom.update(dt);
    final angle = _tilt.update(dt) * degrees2Radians;
    final eye =
        focus +
        Vector3(0, math.sin(angle) * distance, math.cos(angle) * distance);
    _camera.localTransform =
        Node.lookAtTransform(eye, focus) * _shake.update(dt).toMatrix4();
    scene.fog
      ..start = distance + 3
      ..end = distance + remap(_hazeNow, 0, 1, 60, 24);

    // The writing stands behind the keeper on the title and before the lens
    // at the end. Scaling it with its depth keeps its size on screen.
    final depth = distance * (game.phase == Phase.over ? 0.55 : 1.2);
    _sign
      ..position = eye + (focus - eye).normalized() * depth
      ..scale = Vector3.all(2 * depth * slope / (_signHeight / 100));
    _aspect = aspect;
  }

  // --- Drawing ---

  // Strokes cut into the stone, drawn once.
  void _drawEngraving(DrawList2D list) {
    list.scale(100);
    for (final rune in _runes) {
      list.drawCanvasPath(rune.mark, Ink.groove, strokeWidth: 0.055);
    }
    for (final (radius, width) in const [
      (_Rune.inner, 0.05),
      (_Rune.outer, 0.05),
      (0.82, 0.04),
      (2.12, 0.05),
      (2.2, 0.02),
    ]) {
      list.drawCircle(Vector2.zero(), radius, Ink.groove, strokeWidth: width);
    }
    final ticks = CanvasPath();
    for (var i = 0; i < 48; i++) {
      final angle = i * math.pi / 24;
      final from = i % 4 == 0 ? 1.8 : 1.98;
      ticks
        ..moveTo(math.cos(angle) * from, math.sin(angle) * from)
        ..lineTo(math.cos(angle) * 2.1, math.sin(angle) * 2.1);
    }
    list.drawCanvasPath(ticks, Ink.groove, strokeWidth: 0.03);
  }

  // The woodcut's shadows, wedges of ink cast straight from the lantern. They
  // cost one shape each, where the other looks render six maps of the scene.
  void _drawShadows(DrawList2D list, double x, double y) {
    if (_life < 0.05) return;
    final ink = Ink.shadow.withAlpha(0.9);
    void cast(double x, double y, double wide, double tall, double tip) {
      final (dx, dy) = (x - _lanternAt.x, y - _lanternAt.z);
      final away = math.sqrt(dx * dx + dy * dy);
      final end = _pool * 1.5;
      if (away < 0.05 || away > end) return;
      // Anything as tall as the lantern shades all the way out.
      final over = _lanternAt.y - tall;
      final length = math.min(
        end - away,
        over < 0.05 ? end : tall * away / over,
      );
      final (ux, uy) = (dx / away, dy / away);
      final spread = wide * tip * (away + length) / away;
      final (fx, fy) = (x + ux * length, y + uy * length);
      list.drawCanvasPath(
        CanvasPath()
          ..moveTo(x - uy * wide, y + ux * wide)
          ..lineTo(fx - uy * spread, fy + ux * spread)
          ..lineTo(fx + uy * spread, fy - ux * spread)
          ..lineTo(x + uy * wide, y - ux * wide)
          ..close(),
        ink,
      );
    }

    cast(x, y, 0.4, 1.36, 0.22);
    for (final shade in game.shades) {
      final size = (shade.big ? 1.8 : 1.0) * saturate(shade.fade / 0.3);
      final (sx, sy) = (shade.xAt(game.blend), shade.yAt(game.blend));
      cast(sx, sy, 0.38 * size, 1.1 * size, 0.7);
    }
    for (var i = 0; i < Game.gateCount; i++) {
      final at = _around(i * math.pi * 2 / Game.gateCount, 10.9, 0);
      cast(at.x, at.z, 0.6, 2.6, 0.8);
    }
  }

  // The woodcut's light. The floor is printed fully lit, and the night is
  // laid over it with a hole for the pool, a step of dusk inside the rim and
  // cut strokes of dark leaning in from beyond. It sways more than the lantern
  // does, since there is no light to show the swing.
  void _drawPool(DrawList2D list) {
    final sway = (_lanternAt - _hookWas) * 1.4;
    final center = Vector2(_lanternAt.x + sway.x, _lanternAt.z + sway.z);
    final pool = _pool;
    const far = 44.0;
    list
      ..drawCircle(center, pool * 0.9, Print.dusk, strokeWidth: pool * 0.2)
      ..drawCircle(center, pool + far / 2, Print.night, strokeWidth: far);
    if (pool < 0.2) return;
    list
      ..save()
      ..translate(center.x, center.y)
      ..scale(pool)
      ..drawCanvasPath(_hatching, Ink.shadow, strokeWidth: 0.013)
      ..restore();
  }

  static final CanvasPath _hatching = () {
    final path = CanvasPath();
    for (var i = 0; i < 150; i++) {
      final angle = i * math.pi * 2 / 150;
      final (dx, dy) = (math.cos(angle), math.sin(angle));
      final from = 0.8 + 0.1 * _scatter(i, 1) + (i.isOdd ? 0.08 : 0);
      final to = 1.02;
      path
        ..moveTo(dx * from, dy * from)
        ..lineTo(dx * to, dy * to);
    }
    return path;
  }();

  // Light moving in the grooves, everything the floor has to say.
  void _drawInk(DrawList2D list) {
    final keeper = game.keeper;
    final (x, y) = (keeper.xAt(game.blend), keeper.yAt(game.blend));
    list.scale(100);
    if (_look.woodcut) {
      _drawPool(list);
      _drawShadows(list, x, y);
    }
    for (final rune in _runes) {
      if (rune.glow < 0.02 || _groove <= 0) continue;
      final heat = rune.glow > 1 ? _look.ink.hot : _look.ink.lit;
      final ink = heat.withAlpha(saturate(rune.glow) * _groove);
      list
        ..drawCanvasPath(rune.mark, ink, strokeWidth: 0.034)
        ..drawCanvasPath(rune.rules, ink, strokeWidth: 0.034);
    }
    if (_run > 0 && _run < 1) {
      // The head of the light running around both rules, trailing off.
      final head = (_runFrom + _run * _Rune.count) * _Rune.sector;
      for (var i = 0; i < 5; i++) {
        for (final radius in const [_Rune.inner, _Rune.outer]) {
          _arc(
            list,
            radius,
            head - 0.16 * (i + 1),
            0.17,
            0.09 - 0.014 * i,
            _look.ink.hot.withAlpha(1 - i * 0.18),
          );
        }
      }
    }
    _drawWave(list);
    for (final mark in _marks) {
      _drawMark(list, mark);
    }
    _drawRing(list, x, y);
    if (_hud > 0.02) _drawProgress(list, x, y);
    if (_hint > 0.02) _drawFootsteps(list, x, y);
  }

  void _arc(
    DrawList2D list,
    double radius,
    double from,
    double sweep,
    double width,
    Rgba color,
  ) {
    final box = Rect2D.fromLTRB(-radius, -radius, radius, radius);
    list.drawCanvasPath(
      CanvasPath()..addArc(box, from, sweep),
      color,
      strokeWidth: width,
      cap: StrokeCap2D.round,
    );
  }

  // The number of a new wave on the middle stones. A ring of light leaves
  // the center, writes it on the way past, and it sinks back into the stone.
  void _drawWave(DrawList2D list) {
    if (_waveAge > 3.4) return;
    final front = 11.5 * Ease.outQuad(_waveAge / 1.5);
    final fade = 1 - Ease.inOutQuad((_waveAge - 1.7) / 1.5);
    final sweep = 1 - saturate(front / 11.5);
    if (sweep > 0) {
      for (final (lag, width) in const [(0.0, 0.07), (0.25, 0.03)]) {
        list.drawCircle(
          Vector2.zero(),
          math.max(0.05, front - lag),
          _look.ink.lit.withAlpha(0.8 * sweep),
          strokeWidth: width,
        );
      }
    }
    _glyphs.draw(
      list,
      '${game.wave}',
      y: 0.05,
      height: 3.6,
      slices: 14,
      ink: (across, down) {
        final away = (down - 0.5).abs() * 3.6;
        final reached = smoothstep(away, away + 0.8, front);
        final fresh = smoothstep(away + 4, away + 0.6, front);
        return _look.ink.numeral.withAlpha(
          reached * fade * (0.5 + 0.5 * fresh),
        );
      },
    );
  }

  // Where a shade ended. Strokes of shadow leap out, a cold ring snaps past
  // them, and the blot dries.
  void _drawMark(DrawList2D list, _Mark mark) {
    final t = mark.age / mark.life;
    final size = mark.big ? 1.9 : 0.95;
    final out = Ease.outExpo(t * 1.6);
    final dry = 1 - Ease.inQuad(t);
    list
      ..save()
      ..translate(mark.x, mark.y);
    final strokes = CanvasPath();
    for (var i = 0; i < _look.strokes; i++) {
      final angle =
          mark.turn + (i + 0.6 * _scatter(i, 4)) * math.pi * 2 / _look.strokes;
      final reach = size * (0.55 + 0.6 * _scatter(i, 6));
      final from = reach * (0.2 + 0.7 * Ease.inOutQuad(t * 1.3)) * out;
      strokes
        ..moveTo(math.cos(angle) * from, math.sin(angle) * from)
        ..lineTo(math.cos(angle) * reach * out, math.sin(angle) * reach * out);
    }
    list
      ..drawCircle(
        Vector2.zero(),
        size * 0.34 * out,
        Ink.shadow.withAlpha(0.6 * dry),
      )
      ..drawCanvasPath(
        strokes,
        Ink.shadow.withAlpha(0.85 * dry),
        strokeWidth: mark.big ? 0.11 : 0.06,
        cap: StrokeCap2D.round,
      );
    final snap = Ease.outCubic(mark.age / 0.34);
    if (snap < 1) {
      list.drawCircle(
        Vector2.zero(),
        size * (0.25 + 1.1 * snap),
        _look.ink.cold.withAlpha(1 - snap),
        strokeWidth: 0.09 * (1 - snap) + 0.01,
      );
    }
    list.restore();
  }

  // The pulse of the lantern itself, on a growth or a lost flame.
  void _drawRing(DrawList2D list, double x, double y) {
    final t = _ringAge / 0.75;
    if (t >= 1) return;
    list.drawCircle(
      Vector2(x, y),
      0.3 + _ringSize * Ease.outCubic(t),
      _look.ink.hot.withAlpha(math.pow(1 - t, 2).toDouble()),
      strokeWidth: 0.16 * (1 - t) + 0.02,
    );
  }

  // Five arcs around the keeper's feet, one an ember.
  void _drawProgress(DrawList2D list, double x, double y) {
    list
      ..save()
      ..translate(x, y);
    const count = Game.embersPerGrowth;
    const sector = math.pi * 2 / count;
    for (var i = 0; i < count; i++) {
      final from = i * sector - math.pi / 2 + 0.09;
      final full = saturate(_filled.value - i);
      _arc(
        list,
        0.78,
        from,
        sector - 0.18,
        0.022,
        _look.ink.lit.withAlpha(0.22 * _hud),
      );
      if (full < 0.02) continue;
      // The spring's overshoot swells the newest arc.
      final swell = 1 + 0.8 * math.max(0, _filled.value - i - 1);
      final width = 0.05 * (i + 1 > _filled.value - 1 ? swell : 1);
      _arc(
        list,
        0.78,
        from,
        (sector - 0.18) * full,
        width,
        _look.ink.lit.withAlpha(_hud),
      );
    }
    final flare = Ease.outCubic(_closeAge / 0.5);
    if (flare < 1) {
      list.drawCircle(
        Vector2.zero(),
        0.78 + 0.5 * flare,
        _look.ink.hot.withAlpha(1 - flare),
        strokeWidth: 0.12 * (1 - flare),
      );
    }
    list.restore();
  }

  // Where the ghost touch is in its loop, from -1 to 1 across the drag, and
  // how firmly it presses.
  ((double, double), double) _ghost(double at) {
    final t = at % 3.4;
    final press = Ease.outBack(t / 0.3) * (1 - Ease.inQuad((t - 2.7) / 0.4));
    final way = Ease.inOutCubic((t - 0.4) / 0.8);
    final turn = Ease.inOutCubic((t - 1.4) / 1.0);
    return ((way - 1.6 * turn, -0.75 * turn), press);
  }

  void _drawFootsteps(DrawList2D list, double x, double y) {
    // The keeper of light walks where the ghost touch pulls it.
    var (px, py) = (x, y);
    const steps = 26;
    for (var i = 0; i < steps; i++) {
      final at = (_hintClock % 3.4) * i / steps;
      final ((gx, gy), press) = _ghost(at);
      px += gx * 0.3 * press;
      py += gy * 0.3 * press;
      if (i.isOdd) continue;
      final heading = math.atan2(gy, gx);
      final side = i % 4 == 0 ? 0.13 : -0.13;
      final age = i / steps;
      list
        ..save()
        ..translate(
          px - math.sin(heading) * side,
          py + math.cos(heading) * side,
        )
        ..rotate(heading)
        ..drawOval(
          const Rect2D.fromLTRB(-0.12, -0.055, 0.12, 0.055),
          _look.ink.lit.withAlpha(
            _hint * press.clamp(0, 1) * (0.25 + 0.75 * age),
          ),
        )
        ..restore();
    }
  }

  static final CanvasGradient _coldMist = _puff(const Rgba(0.2, 0.28, 0.46));
  static final CanvasGradient _warmMist = _puff(const Rgba(0.95, 0.6, 0.3));
  static final CanvasGradient _glare = _puff(const Rgba(1, 0.62, 0.28));

  static CanvasGradient _puff(Rgba color) => CanvasGradient.radial(
    Vector2.zero(),
    100,
    [color, color.withAlpha(0.4), color.withAlpha(0)],
    stops: const [0, 0.4, 1],
  );

  // Low fog in slow wisps, cold in the dark and warm where the light is.
  void _drawMist(DrawList2D list) {
    for (var i = 0; i < _look.mist; i++) {
      final angle = _scatter(i, 1) * 6.3 + _clock * 0.02 * (i.isEven ? 1 : -1);
      final radius = 3.5 + 7.5 * _scatter(i, 2);
      final x = math.cos(angle) * radius + math.sin(_clock * 0.11 + i) * 1.2;
      final y = math.sin(angle) * radius;
      final dx = x - _lanternAt.x, dy = y - _lanternAt.z;
      final warm = _life * smoothstep(6.5, 1.5, math.sqrt(dx * dx + dy * dy));
      final breath = 0.75 + 0.25 * math.sin(_clock * 0.3 + i * 2.1);
      for (final (gradient, alpha) in [
        (_coldMist, 0.17 * (1 - warm)),
        (_warmMist, 0.075 * warm),
      ]) {
        if (alpha < 0.005) continue;
        list
          ..save()
          ..translate(x * 100, y * 100)
          ..rotate(angle * 0.5)
          ..scale(3.4, 1.35)
          ..drawCircle(
            Vector2.zero(),
            100,
            Rgba(1, 1, 1, alpha * breath * _hazeNow),
            gradient: gradient,
          )
          ..restore();
      }
    }
  }

  void _drawHalo(DrawList2D list) {
    final strength = _hazeNow * saturate(_life) * (1 + _flare * 0.5);
    if (strength < 0.01) return;
    list.blendMode = BlendMode2D.plus;
    for (final (size, alpha) in const [(1.7, 0.1), (0.62, 0.22)]) {
      list
        ..save()
        ..scale(size * (1 + 0.12 * _flare))
        ..drawCircle(
          Vector2.zero(),
          100,
          Rgba(1, 1, 1, saturate(alpha * strength)),
          gradient: _glare,
        )
        ..restore();
    }
  }

  // How wide the title is, in the sign's own units.
  double get _titleWidth => math.min(640, _signHeight * _aspect * 0.84);
  double get _signWidth => _titleWidth / 100 * _sign.scale.x;

  void _drawSign(DrawList2D list) {
    if (_letters.any((level) => level > 0.01)) {
      _glyphs.draw(
        list,
        _name,
        y: -205,
        width: _titleWidth,
        spacing: 0.42,
        slices: 6,
        upright: true,
        ink: (across, down) {
          final letter = (across * _name.length).floor();
          final level = _letters[letter.clamp(0, _name.length - 1)];
          // Brightest where the lantern is passing, then it holds a glow.
          final pass = 1 - saturate((across - _sweep * 1.2 + 0.1).abs() / 0.16);
          final failing = letter == 4 && _failing ? 0.35 : 1.0;
          final color = pass > 0.4 ? _look.ink.hot : _look.ink.paper;
          return color.withAlpha(saturate(level * failing * (0.86 + pass)));
        },
      );
    }
    if (_signFade < 0.01) return;
    if (_aspect < 0.9) list.scale(0.8);
    _drawSummary(list);
  }

  // One letter fails now and then, like a lamp low on oil.
  bool get _failing {
    final t = _clock % 5.3;
    return t < 0.7 && math.sin(t * 57) + math.sin(t * 31) > 0.2;
  }

  void _drawSummary(DrawList2D list) {
    final seconds = (game.time.floor() % 60).toString().padLeft(2, '0');
    final time = '${game.time ~/ 60}:$seconds';
    final narrow = _aspect < 0.9;
    final best = game.isNewBest ? 'A NEW BEST' : 'BEST ${game.best}';
    final lines = [
      ('THE LIGHT WENT OUT', -196.0, 19.0),
      ('${(game.score * _tally).round()}', -82.0, 200.0),
      ('SHADES BANISHED', 38.0, 19.0),
      if (narrow) ...[
        ('TIME $time   WAVE ${game.wave}', 92.0, 17.0),
        (best, 126.0, 17.0),
      ] else
        ('TIME $time     WAVE ${game.wave}     $best', 96.0, 17.0),
    ];
    for (final (i, (text, y, height)) in lines.indexed) {
      // The pen moves down the lines, each starting before the last is done.
      final pen = _written * (lines.length * 0.6 + 1) - i * 0.6;
      if (pen <= 0) continue;
      final dim = height < 18 && !(game.isNewBest && text == best);
      _glyphs.draw(
        list,
        text,
        y: y,
        height: height,
        spacing: height < 30 ? 0.16 : 0.02,
        slices: height < 30 ? 1 : 6,
        upright: true,
        ink: (across, down) {
          final wet = smoothstep(across, across + 0.12, pen * 1.15);
          final heat = smoothstep(across + 0.5, across + 0.1, pen);
          final color = heat > 0.35 ? _look.ink.lit : _look.ink.paper;
          return color.withAlpha(wet * _signFade * (dim ? 0.66 : 1));
        },
      );
    }
  }

  // Drawn on the glass rather than in the clearing, in logical pixels from
  // the middle of the view.
  void _drawGlass(DrawList2D list) {
    if (_hud > 0.02) {
      _drawThreats(list);
      _drawFlames(list);
    }
    if (_hint > 0.02) _drawGhost(list);
  }

  // Soft arcs at the edge of the view toward shades that are not in it.
  void _drawThreats(DrawList2D list) {
    final camera = _camera.getComponent<CameraComponent>()!.toCamera();
    final (halfWidth, halfHeight) = (view.width / 2, view.height / 2);
    final wanted = List.filled(_threats.length, 0.0);
    for (final shade in game.shades) {
      if (shade.fading) continue;
      final at = Vector3(shade.position.x, 0.6, shade.position.y);
      final spot = camera.worldToScreen(at, view);
      if (spot == null) continue;
      final (dx, dy) = (spot.x / halfWidth - 1, spot.y / halfHeight - 1);
      if (dx.abs() < 1 && dy.abs() < 1) continue;
      final turn = (math.atan2(dy, dx) / (math.pi * 2)) % 1;
      final slot = (turn * wanted.length).floor() % wanted.length;
      final away = shade.position.distanceTo(game.keeper.position);
      wanted[slot] = math.max(wanted[slot], smoothstep(13, 4, away));
    }
    final box = Rect2D.fromLTRB(
      -halfWidth + 14,
      -halfHeight + 14,
      halfWidth - 14,
      halfHeight - 14,
    );
    final sector = math.pi * 2 / wanted.length;
    for (final (i, target) in wanted.indexed) {
      final level = _threats[i] += (target - _threats[i]) * 0.14;
      if (level < 0.03) continue;
      for (final (width, alpha) in const [(14.0, 0.12), (3.0, 0.75)]) {
        list.drawCanvasPath(
          CanvasPath()..addArc(box, (i + 0.1) * sector, sector * 0.8),
          Rgba(0.56, 0.89, 1, alpha * level * _hud),
          strokeWidth: width * (0.5 + 0.5 * level),
          cap: StrokeCap2D.round,
        );
      }
    }
  }

  void _drawFlames(DrawList2D list) {
    list
      ..save()
      ..translate(0, -view.height / 2 + topInset + 54)
      ..opacity(_hud);
    for (var i = 0; i < Game.maxFlames; i++) {
      final (level, beat) = (_flames[i], _clock * (5.6 + i * 0.9) + i * 2.1);
      final lean = math.sin(beat) * 2.2 + math.sin(beat * 2.7) * 1.1;
      list
        ..save()
        ..translate((i - 1) * 32, 0);
      final wick = _flamePath(1, 0);
      list.drawCanvasPath(
        wick,
        const Rgba(1, 0.94, 0.86, 0.22),
        strokeWidth: 1.2,
      );
      if (level > 0.03) {
        final tall = level * (1 + 0.1 * math.sin(beat * 1.9));
        list
          ..drawCanvasPath(_flamePath(tall, lean), Rgba(1, 0.66, 0.3, level))
          ..drawCanvasPath(
            _flamePath(tall * 0.55, lean * 0.6),
            Rgba(1, 0.92, 0.7, level),
          );
      }
      final age = _smoke[i] / 1.6;
      if (age < 1) _drawSmoke(list, age);
      list.restore();
    }
    list.restore();
  }

  // A flame standing on its base at the origin, [tall] times full size.
  CanvasPath _flamePath(double tall, double lean) {
    final (w, h) = (8.5 * math.sqrt(tall), 27 * tall);
    return CanvasPath()
      ..moveTo(lean, -h)
      ..cubicTo(w * 0.3 + lean * 0.6, -h * 0.72, w, -h * 0.55, w, -h * 0.3)
      ..cubicTo(w, -h * 0.08, w * 0.5, 0, 0, 0)
      ..cubicTo(-w * 0.5, 0, -w, -h * 0.08, -w, -h * 0.3)
      ..cubicTo(-w, -h * 0.55, -w * 0.4 + lean * 0.5, -h * 0.62, lean, -h)
      ..close();
  }

  void _drawSmoke(DrawList2D list, double age) {
    final puff = Ease.outCubic(age / 0.4);
    if (puff < 1) {
      list.drawCircle(
        Vector2(0, -10),
        6 + 13 * puff,
        Rgba(1, 0.7, 0.4, 0.7 * (1 - puff)),
        strokeWidth: 3 * (1 - puff) + 0.4,
      );
    }
    final curl = CanvasPath();
    for (var i = 0; i <= 14; i++) {
      final up = i / 14;
      final x = math.sin(up * 5 - age * 6) * 7 * up * (0.4 + age);
      final y = -14 - 40 * Ease.outQuad(age) * up - 22 * age;
      i == 0 ? curl.moveTo(x, y) : curl.lineTo(x, y);
    }
    final alpha = 0.6 * math.sin(math.pi * math.sqrt(age));
    list.drawCanvasPath(
      curl,
      Rgba(0.8, 0.84, 0.95, alpha),
      strokeWidth: 2.4 * (1 - age) + 0.6,
      cap: StrokeCap2D.round,
    );
  }

  void _drawGhost(DrawList2D list) {
    final ((x, y), press) = _ghost(_hintClock);
    final alpha = _hint * press.clamp(0.0, 1.0);
    final trail = CanvasPath();
    for (var i = 0; i <= 10; i++) {
      final ((tx, ty), _) = _ghost(math.max(0, _hintClock % 3.4 - i * 0.035));
      i == 0 ? trail.moveTo(tx * 56, ty * 56) : trail.lineTo(tx * 56, ty * 56);
    }
    list
      ..save()
      ..translate(0, view.height * 0.27)
      ..drawCircle(
        Vector2.zero(),
        56 * press,
        Rgba(1, 0.94, 0.86, 0.3 * alpha),
        strokeWidth: 1.4,
      )
      ..drawCanvasPath(
        trail,
        Rgba(1, 0.94, 0.86, 0.3 * alpha),
        strokeWidth: 9,
        cap: StrokeCap2D.round,
        join: StrokeJoin2D.round,
      )
      ..drawCircle(
        Vector2(x * 56, y * 56),
        17 * (1.35 - 0.35 * press),
        Rgba(1, 0.94, 0.86, 0.85 * alpha),
      )
      ..restore();
  }
}

/// One mark of the great circle, with its share of the two rules around it.
class _Rune {
  _Rune(int index, math.Random random) {
    final center = (index + 0.5) * sector;
    // Strokes run between points on a small grid, so every mark looks like it
    // belongs to one alphabet.
    void to(int column, int row, {bool lift = false}) {
      final angle = center + (column - 1) * 0.055;
      final radius = 5.64 + row * 0.22;
      final (x, y) = (math.cos(angle) * radius, math.sin(angle) * radius);
      lift ? mark.moveTo(x, y) : mark.lineTo(x, y);
    }

    final stem = random.nextInt(3);
    to(stem, 0, lift: true);
    to(stem, 3);
    for (var i = 0; i < 2 + random.nextInt(2); i++) {
      final row = random.nextInt(4);
      to(stem, row, lift: true);
      to((stem + 1 + random.nextInt(2)) % 3, random.nextInt(4));
    }
    for (final radius in const [inner, outer]) {
      rules.addArc(
        Rect2D.fromLTRB(-radius, -radius, radius, radius),
        center - sector / 2,
        sector,
      );
    }
    middle = Vector2(math.cos(center) * 6, math.sin(center) * 6);
  }

  static const int count = 28;
  static const double sector = math.pi * 2 / count;
  static const double inner = 5.46;
  static const double outer = 6.48;

  final CanvasPath mark = CanvasPath();
  final CanvasPath rules = CanvasPath();
  late final Vector2 middle;
  double glow = 0;

  /// 1 once a growth has claimed it, for the rest of the run.
  double kept = 0;
}

/// The ink a banished shade leaves on the stone.
class _Mark {
  _Mark(this.x, this.y, this.big, this.turn);

  final double x;
  final double y;
  final bool big;
  final double turn;
  double age = 0;
  double get life => big ? 1.7 : 0.8;
}

class _ShadeLook {
  final Spring stretch = Spring.withResponse(
    response: 0.4,
    dampingRatio: 0.35,
    value: 1,
  );
  double? yaw;
}

/// The device's own font painted into one texture, so words can be drawn in
/// the scene a slice at a time.
class _Glyphs {
  _Glyphs._(this._texture, this._widths);

  static const String _set = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789:';
  static const int _columns = 8;
  static const double _cell = 256;

  final Texture2D _texture;
  final List<double> _widths;

  static Future<_Glyphs> paint() async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final widths = <double>[];
    for (var i = 0; i < _set.length; i++) {
      final painter = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: _set[i],
          style: const TextStyle(
            fontSize: 200,
            height: 1,
            fontWeight: FontWeight.w300,
            color: Color(0xFFFFFFFF),
          ),
        ),
      )..layout();
      final left = (i % _columns) * _cell + (_cell - painter.width) / 2;
      painter.paint(canvas, ui.Offset(left, i ~/ _columns * _cell + 28));
      widths.add(painter.width / _cell);
    }
    final rows = (_set.length / _columns).ceil();
    final image = await recorder.endRecording().toImage(
      (_columns * _cell).toInt(),
      (rows * _cell).toInt(),
    );
    return _Glyphs._(await Texture2D.fromImage(image), widths);
  }

  /// Draws [text] centered on x 0 and [y], [height] tall or [width] wide.
  ///
  /// [ink] colors each of [slices] strips of a letter from its place across
  /// the word and down it, both 0 to 1. The strips are columns when
  /// [upright], else rows.
  void draw(
    DrawList2D list,
    String text, {
    double y = 0,
    double? height,
    double? width,
    double spacing = 0,
    int slices = 1,
    bool upright = false,
    required Rgba Function(double across, double down) ink,
  }) {
    double advance(String letter) {
      final index = _set.indexOf(letter);
      return index < 0 ? 0.3 : _widths[index];
    }

    var total = -spacing;
    for (var i = 0; i < text.length; i++) {
      total += advance(text[i]) + spacing;
    }
    // A cell is a little taller than the capital inside it.
    final size = height != null ? height * 1.28 : width! / total;
    var x = -total * size / 2;
    for (var i = 0; i < text.length; i++) {
      final index = _set.indexOf(text[i]);
      final step = advance(text[i]) * size;
      if (index >= 0) {
        final source = Vector2(
          (index % _columns) * _cell,
          (index ~/ _columns) * _cell,
        );
        final left = x + (step - size) / 2;
        for (var s = 0; s < slices; s++) {
          final (from, to) = (s / slices, (s + 1) / slices);
          final (u0, u1) = upright ? (from, to) : (0.0, 1.0);
          final (v0, v1) = upright ? (0.0, 1.0) : (from, to);
          final across = (left + (u0 + u1) / 2 * size) / (total * size) + 0.5;
          final color = ink(saturate(across), (v0 + v1) / 2);
          if (color.a < 0.004) continue;
          list.drawTextureRect(
            _texture.gpuTexture,
            Rect2D.fromLTRB(
              source.x + u0 * _cell,
              source.y + v0 * _cell,
              source.x + u1 * _cell,
              source.y + v1 * _cell,
            ),
            Rect2D.fromLTRB(
              left + u0 * size,
              y + (v0 - 0.5) * size,
              left + u1 * size,
              y + (v1 - 0.5) * size,
            ),
            color: color,
            filter: size < 60 ? CanvasFilter.mipmapped : CanvasFilter.linear,
          );
        }
      }
      x += step + spacing * size;
    }
  }
}

Vector3 _around(double angle, double radius, double height) =>
    Vector3(math.cos(angle) * radius, height, math.sin(angle) * radius);

PhysicallyBasedMaterial _matte(Color? color) {
  final material = PhysicallyBasedMaterial()
    ..metallicFactor = 0
    ..roughnessFactor = 0.85;
  if (color != null) material.setBaseColor(color.toRgba());
  return material;
}

class _Spark {
  final Vector3 position = Vector3.zero();
  final Vector3 velocity = Vector3.zero();
  double life = 0;
}

/// Draws a changing number of copies of one shape in a single draw, with a
/// version of the shape for each quality tier. Every slot is made up front,
/// and only the ones added this frame are drawn.
class _Swarm {
  _Swarm(List<Geometry> shapes, List<Material> materials, int capacity) {
    for (final (i, shape) in shapes.indexed) {
      final mesh = InstancedMesh(geometry: shape, material: materials[i])
        ..drawSelector = (_) => MeshDrawSelection(instanceCount: _count);
      for (var i = 0; i < capacity; i++) {
        // Unused slots have no size, so checks over the scene skip them.
        mesh.addInstance(Matrix4.diagonal3Values(0, 0, 0));
      }
      _meshes.add(mesh);
      _nodes.add(Node()..addComponent(InstancedMeshComponent(mesh)));
    }
    for (var i = 0; i < capacity; i++) {
      _places.add(Matrix4.identity());
    }
    node.addAll(_nodes);
  }

  final Node node = Node();
  final List<InstancedMesh> _meshes = [];
  final List<Node> _nodes = [];
  final List<Matrix4> _places = [];
  final Vector4 _color = Vector4.all(1);
  int _active = 0;
  int _count = 0;

  /// Holds every color to what a screen can show, for a look without bloom,
  /// where light past white would only lose its color.
  bool flat = false;

  /// One lone copy for each tier, for warming up.
  List<Node> get spares => [
    for (final mesh in _meshes)
      Node()..addComponent(
        InstancedMeshComponent(
          InstancedMesh(geometry: mesh.geometry, material: mesh.material)
            ..addInstance(Matrix4.identity()),
        ),
      ),
  ];

  void castNothing() {
    for (final node in _nodes) {
      node.shadowCastingMode = ShadowCastingMode.off;
    }
  }

  void use(RenderQualityTier tier) => _active = tier.index;

  void clear() => _count = 0;

  /// Adds a copy and returns its transform, reset and ready to be placed.
  Matrix4 add(Vector3 color, [double brightness = 1]) {
    if (_count < _places.length) _count++;
    _color
      ..setValues(color.x, color.y, color.z, 1)
      ..scale(brightness);
    final peak = math.max(_color.x, math.max(_color.y, _color.z));
    if (flat && peak > 1) _color.scale(1 / peak);
    _color.w = 1;
    _meshes[_active].setInstanceColor(_count - 1, _color);
    return _places[_count - 1]..setIdentity();
  }

  void flush() {
    for (final (i, node) in _nodes.indexed) {
      node.visible = i == _active && _count > 0;
    }
    _meshes[_active].updateInstanceRange(
      0,
      _count,
      (i, place) => place.setFrom(_places[i]),
      recomputeWinding: false,
    );
  }
}

/// A tiling worn stone surface as color and normal maps, made in code so the
/// game needs no images.
(Texture2D, Texture2D) _stoneTextures(math.Random random) {
  const size = 256;
  final heights = Float64List(size * size);
  const octaves = [(4, 0.34), (11, 0.3), (27, 0.22), (64, 0.14)];
  for (final (cells, weight) in octaves) {
    final lattice = List.generate(cells * cells, (_) => random.nextDouble());
    double at(int x, int y) => lattice[y % cells * cells + x % cells];
    for (var i = 0; i < heights.length; i++) {
      final (u, v) = (i % size * cells / size, i ~/ size * cells / size);
      final (x, y) = (u.floor(), v.floor());
      final (fx, fy) = (Ease.smooth(u - x), Ease.smooth(v - y));
      final above = at(x, y) * (1 - fx) + at(x + 1, y) * fx;
      final below = at(x, y + 1) * (1 - fx) + at(x + 1, y + 1) * fx;
      heights[i] += weight * (above * (1 - fy) + below * fy);
    }
  }
  final colors = Uint8List(size * size * 4);
  final normals = Uint8List(size * size * 4);
  for (var i = 0; i < heights.length; i++) {
    final right = heights[i - i % size + (i + 1) % size];
    final below = heights[(i + size) % heights.length];
    final slope = Vector3(heights[i] - right, heights[i] - below, 0.2);
    slope.normalize();
    final shade = (120 + 150 * heights[i]).clamp(0, 255).toInt();
    colors.setAll(i * 4, [shade, shade, shade, 255]);
    normals.setAll(i * 4, [
      for (final axis in slope.storage) (127.5 + 127.5 * axis).toInt(),
      255,
    ]);
  }
  return (
    Texture2D.fromPixels(colors, size, size),
    Texture2D.fromPixels(normals, size, size, content: TextureContent.normal),
  );
}

/// Rings of worn flagstones around a middle stone. Each sits at its own
/// height, so no two faces share a plane and every edge catches the light.
///
/// The woodcut leaves out the worn edge and prints the joints dark.
Geometry _flagstones(math.Random random, QualityLook look) {
  final steps = math.max(2, look.detail ~/ 5);
  final worn = !look.woodcut;
  const rings = [0.0, 1.05, 2.3, 3.5, 4.0, 5.3, 6.6, 7.1, 8.4, 9.7, 10.2, 11.6];
  final shape = GeometryBuilder(deduplicate: false);
  for (var ring = 0; ring + 1 < rings.length; ring++) {
    final (inner, outer) = (rings[ring], rings[ring + 1]);
    // The narrow rings are raised, darker courses that divide the floor.
    final course = outer - inner < 0.6;
    final length = math.pi * (inner + outer);
    final count = ring == 0 ? 1 : (length / (course ? 1.7 : 1.45)).round();
    final turn = random.nextDouble() * 6;
    for (var i = 0; i < count; i++) {
      // A few of the outermost stones are missing.
      if (ring > 8 && random.nextDouble() < 0.16) continue;
      final height = (course ? 0.05 : -0.02) + random.nextDouble() * 0.05;
      final color = worn
          ? (course ? Palette.darkStone : Palette.stone)
          : (course ? Print.course : Print.stone).$1;
      final age = random.nextDouble();
      void paint() =>
          _weather(shape, color, worn ? 0.62 + 0.5 * age : 0.8 + 0.3 * age);
      worn ? paint() : shape.color(Print.stone.$2.toLinearRgba());

      // The outline walks the outer edge and comes back along the inner one.
      List<Vector3> outline(double inset, double y) {
        final trim = 0.035 + inset;
        Vector3 at(int step, double radius) {
          final edge = ring == 0 ? 0.0 : trim / radius;
          final span = math.pi * 2 / count - 2 * edge;
          return _around(
            turn + (i * math.pi * 2 / count) + edge + span * step / steps,
            radius,
            y,
          );
        }

        if (ring == 0) {
          return [
            for (var step = 0; step < 24; step++)
              _around(step * math.pi / 12, outer - trim, y),
          ];
        }
        return [
          for (var step = 0; step <= steps; step++) at(step, outer - trim),
          for (var step = steps; step >= 0; step--) at(step, inner + trim),
        ];
      }

      _loft(shape, [
        outline(0, -0.22),
        if (worn) outline(0, height - 0.045),
        outline(worn ? 0.06 : 0, height),
      ], beforeTop: paint);
    }
  }
  return shape.build();
}

/// Where the standing stones are, one between each pair of gates. Each fills a
/// unit of height.
List<Matrix4> _placeStones(math.Random random) {
  double vary(double amount) => (random.nextDouble() - 0.5) * amount;
  return [
    for (var i = 0; i < Game.gateCount; i++)
      Matrix4.translation(_around(i * math.pi * 2 / Game.gateCount, 10.9, -0.2))
        ..rotateY(math.pi / 2 - i * math.pi * 2 / Game.gateCount + vary(0.3))
        ..rotateX(vary(0.12))
        ..rotateZ(vary(0.12))
        ..scaleByDouble(0.62 + vary(0.2), 2.85 + vary(1.5), 0.36, 1),
  ];
}

/// A stone at each of [places], worn unevenly by [wear] from 0 to 1.
Geometry _standingStones(List<Matrix4> places, double wear) {
  final random = math.Random(21);
  double vary(double amount) => (random.nextDouble() - 0.5) * amount * wear;
  final shape = GeometryBuilder(deduplicate: false);
  for (final place in places) {
    final corners = List.generate(8, (_) => 1 + vary(0.24));
    _weather(shape, Palette.stone, 0.78 + vary(0.35));
    _loft(shape, [
      for (final (level, width) in const [
        (0.0, 1.08), (0.34, 1.0), (0.68, 0.94), (0.93, 0.8), (1.0, 0.58), //
      ])
        [
          for (var j = 0; j < 8; j++)
            place.transformed3(
              _around((j + 0.5) * math.pi / 4, width * corners[j], level),
            ),
        ],
    ]);
  }
  return shape.build();
}

/// Cuts [shape] into flat facets of two tones, the first on every facet that
/// faces [light].
Geometry _carve(Geometry shape, (Color, Color) tones, Vector3 light) {
  final data = shape.extractMeshData();
  final corners = data.positions;
  final order = data.indices ?? List.generate(data.vertexCount, (i) => i);
  final (lit, dark) = (tones.$1.toLinearRgba(), tones.$2.toLinearRgba());
  final carved = GeometryBuilder(deduplicate: false);
  for (var i = 0; i + 2 < order.length; i += 3) {
    final [a, b, c] = [
      for (var j = i; j < i + 3; j++)
        Vector3(
          corners[order[j] * 3],
          corners[order[j] * 3 + 1],
          corners[order[j] * 3 + 2],
        ),
    ];
    final facing = (b - a).cross(c - a).dot(light);
    carved
      ..color(facing > 0 ? lit : dark)
      ..addTriangle(
        carved.addVertex(a),
        carved.addVertex(b),
        carved.addVertex(c),
      );
  }
  return carved.build();
}

void _weather(GeometryBuilder shape, Color color, double brightness) =>
    shape.color(
      color.toLinearRgba()
        ..scale(brightness)
        ..w = 1,
    );

/// Bare trees beyond the stones. Each branch is one tapered piece, filling a
/// unit of height, and carries three smaller ones. They come a whole
/// generation at a time.
List<Matrix4> _growTrees(math.Random random) {
  final branches = <Matrix4>[];
  var tips = [
    for (final angle in const [0.62, 2.75, 3.5, 4.25, 5.35, 6.1])
      Matrix4.translation(_around(angle, 13.8, -0.3))
        ..scaleByDouble(2, 2, 2, 1),
  ];
  for (var generation = 0; generation < 5; generation++) {
    for (final tip in tips) {
      branches.add(tip.clone()..translateByDouble(0, 0.5, 0, 1));
    }
    tips = [
      for (final tip in tips)
        for (var i = 0; i < 3; i++)
          tip.clone()
            ..translateByDouble(0, 0.98 - i * 0.2, 0, 1)
            ..rotateY(i * 2.1 + random.nextDouble() * 1.4)
            ..rotateZ(0.3 + 0.5 * random.nextDouble())
            ..scaleByDouble(0.62, 0.62, 0.62, 1),
    ];
  }
  return branches;
}

/// A round shape turned from a profile of (radius, height) pairs, bottom to
/// top. [fold] ripples the lower edge like cloth, and [droop] bends the top
/// backward.
Geometry _turned(
  List<(double, double)> profile, {
  double fold = 0,
  double droop = 0,
  int segments = 20,
}) {
  final shape = GeometryBuilder();
  final (bottom, top) = (profile.first.$2, profile.last.$2);
  _loft(shape, [
    for (final (radius, height) in profile)
      [
        for (var i = 0; i < segments; i++)
          _around(
            i * math.pi * 2 / segments,
            radius +
                fold *
                    (1 - height / top) *
                    math.sin(i * math.pi * 12 / segments),
            height,
          )..z -= droop * math.pow((height - bottom) / (top - bottom), 2),
      ],
  ]);
  return shape.build();
}

/// Skins a stack of outlines that all have the same number of points, and
/// closes the last one, calling [beforeTop] in between.
void _loft(
  GeometryBuilder shape,
  List<List<Vector3>> outlines, {
  VoidCallback? beforeTop,
}) {
  Vector3 middleOf(List<Vector3> points) =>
      points.reduce((a, b) => a + b)..scale(1 / points.length);

  int vertex(Vector3 at) {
    shape.texCoord(Vector2(at.x + at.y * 0.7, at.z + at.y * 0.7) * 0.36);
    return shape.addVertex(at);
  }

  for (var i = 0; i + 1 < outlines.length; i++) {
    final (lower, upper) = (outlines[i], outlines[i + 1]);
    final middle = (middleOf(lower) + middleOf(upper)) * 0.5;
    for (var j = 0; j < lower.length; j++) {
      final k = (j + 1) % lower.length;
      shape.addQuad(
        vertex(lower[j]),
        vertex(lower[k]),
        vertex(upper[k]),
        vertex(upper[j]),
        outwardHint: (lower[j] + upper[k]) * 0.5 - middle,
      );
    }
  }
  beforeTop?.call();
  final last = outlines.last;
  final end = middleOf(last);
  for (var j = 0; j < last.length; j++) {
    shape.addTriangle(
      vertex(end),
      vertex(last[j]),
      vertex(last[(j + 1) % last.length]),
      outwardHint: end - middleOf(outlines[outlines.length - 2]),
    );
  }
}
