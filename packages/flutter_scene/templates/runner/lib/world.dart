import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' hide Colors;

import 'game.dart';
import 'interface.dart';
import 'ragdoll.dart';

/// Every color that does not change with the hour.
abstract final class Palette {
  static const cream = Color(0xFFFFF3DC);
  static const ink = Color(0xFF4A1F2E);
  static const coral = Color(0xFFF0553A);
  static const gold = Color(0xFFFFC93C);
  static const teal = Color(0xFF19C2C4);
  static const navy = Color(0xFF1C3A5E);
  static const night = Color(0xFF241326);
  static const white = Color(0xFFFFFFFF);
  static const sand = Color(0xFFE0C492);
  static const sandWorn = Color(0xFFF0DBAE);
  static const sandEdge = Color(0xFFDABA86);
  static const desert = Color(0xFFD08E5E);
  static const desertDark = Color(0xFFBC7348);
  static const rockShade = Color(0xFF6B2A1E);
  static final strata = [
    ...[0xFFC05A34, 0xFF9E3B2B, 0xFFE09A58, 0xFFAF452E].map(Color.new),
    ...[0xFFCB6237, 0xFFEBB273, 0xFFA83F2C].map(Color.new),
  ];
  static const boulder = [Color(0xFFCB6237), Color(0xFFDD8A4B)];
  static const obstacle = [Color(0xFF643447), Color(0xFF86434A)];
  static const cactus = [Color(0xFF5F7A4C)];
  static const bush = [Color(0xFFA98A4C)];
}

/// What each quality tier means for this game, all in one place.
///
/// Nothing here changes play. The rocks, the shards, the marks on the road
/// and the camera are the same on every tier. Low is a look of its own, a
/// screen print. On the slowest devices lighting a pixel costs more than
/// anything else, so nothing on Low is lit. Its shading is baked into colors
/// and its shadows are drawn.
class Fidelity {
  Fidelity(this.tier);

  final RenderQualityTier tier;

  late final double pixelRatio = tier.pick(low: 1, medium: 1.5, high: 2.5);
  late final AntiAliasingMode antiAliasing = tier.pick(
    low: AntiAliasingMode.none,
    medium: AntiAliasingMode.fxaa,
    high: Scene.isAntiAliasingModeSupported(AntiAliasingMode.msaa)
        ? AntiAliasingMode.msaa
        : AntiAliasingMode.fxaa,
  );

  /// Whether to draw with baked shading in place of lights and shadow maps.
  late final bool printed = tier == RenderQualityTier.low;

  /// Whether type and large thin or faint circles are drawn as plain paths,
  /// which cost only the pixels they cover but have rougher edges in the scene.
  late final bool plain = tier.pick(low: true, medium: false, high: false);

  // Every cascade draws the casters again, so their number matters most. Low
  // has no shadow map, and the lights only wait there for a better tier.
  late final int cascades = tier.pick(low: 1, medium: 2, high: 3);
  late final int shadowSize = tier.pick(low: 1024, medium: 1024, high: 1536);
  late final double shadowReach = tier.pick(low: 34, medium: 48, high: 85);
  late final double softness = tier.pick(low: 0.01, medium: 0.05, high: 0.12);
  late final DirectionalShadowFilter shadowFilter = tier.pick(
    low: DirectionalShadowFilter.fixedPcf,
    medium: DirectionalShadowFilter.rotatedPoisson,
    high: DirectionalShadowFilter.pcss,
  );

  // Strengths ease to a new value, so a change of tier never pops.
  late final double occlusion = tier.pick(low: 0, medium: 0, high: 0.9);
  late final double bloom = tier.pick(low: 0, medium: 0.12, high: 0.16);
  late final double flare = tier.pick(low: 0, medium: 0, high: 0.3);
  late final double shafts = tier.pick(low: 0, medium: 0, high: 0.22);
  late final double haze = tier.pick(low: 0.0032, medium: 0.0055, high: 0.006);
  late final double vignette = tier.pick(low: 0, medium: 0.22, high: 0.26);

  /// Seconds between bakes of the sky's light.
  late final int relight = tier.pick(low: 6, medium: 2, high: 1);
  late final int motes = tier.pick(low: 0, medium: 20, high: 64);
  late final int puffs = tier.pick(low: 1, medium: 2, high: 4);
  late final int stars = tier.pick(low: 50, medium: 120, high: 220);
  late final int streaks = tier.pick(low: 8, medium: 16, high: 28);
}

/// One moment of the evening. A run blends from each to the next.
class Hour {
  Hour(this.at, this.name, List<int> colors, this._levels)
    : _colors = [for (final argb in colors) Color(argb).toLinearRgb()];

  Hour._blend(Hour a, Hour b, double t)
    : at = 0,
      name = t < 0.5 ? a.name : b.name,
      _colors = [
        for (final (i, color) in a._colors.indexed)
          color + (b._colors[i] - color) * t,
      ],
      _levels = [
        for (final (i, level) in a._levels.indexed)
          _mix(level, b._levels[i], t),
      ];

  /// Meters into the run.
  final double at;
  final String name;
  final List<Vector3> _colors;
  final List<double> _levels;

  /// Overhead, at the horizon, in the distance, and of the sun or moon.
  Vector3 get top => _colors[0];
  Vector3 get horizon => _colors[1];
  Vector3 get haze => _colors[2];
  Vector3 get light => _colors[3];

  /// The strength of the sun or moon, and of the light from the sky.
  double get power => _levels[0];
  double get fill => _levels[1];

  /// How high the sun stands, in degrees, and how far the night has come.
  double get sun => _levels[2];
  double get night => _levels[3];

  // The light is out at the last glow, where it passes from sun to moon.
  static final List<Hour> _all = [
    Hour(
      0,
      'golden hour',
      const [
        ...[0xFF2B66B4, 0xFFFFBC78, 0xFFF3A87C, 0xFFFFCB80],
      ],
      const [9.5, 1, 12, 0],
    ),
    Hour(
      380,
      'sunset',
      const [
        ...[0xFF3C55A8, 0xFFFF8A4C, 0xFFF08A5C, 0xFFFFA45C],
      ],
      const [9.5, 1.15, 8, 0],
    ),
    Hour(
      760,
      'dusk',
      const [
        ...[0xFF3A3A8C, 0xFFF0708A, 0xFFC0708E, 0xFFFF9C8C],
      ],
      const [4, 1.9, 2.5, 0.35],
    ),
    Hour(
      1000,
      'last light',
      const [
        ...[0xFF262B70, 0xFFAA5C98, 0xFF75508C, 0xFFFF9C8C],
      ],
      const [0, 2.4, -4, 0.7],
    ),
    Hour(
      1300,
      'moonlight',
      const [
        ...[0xFF0D1B44, 0xFF3A6098, 0xFF2D4878, 0xFFA8C8FF],
      ],
      const [5, 2.3, -9, 1],
    ),
  ];

  /// The hour a run has reached at [distance].
  static Hour of(double distance) {
    final next = _all.indexWhere((hour) => hour.at > distance);
    if (next < 1) return _all.last;
    final from = _all[next - 1], to = _all[next];
    return Hour._blend(from, to, remap(distance, from.at, to.at, 0, 1));
  }
}

double _mix(double a, double b, double t) => a + (b - a) * t;

/// The print's color grade. It is worked into every color drawn, since a grade
/// over the finished picture costs a slow device more than anything it draws.
/// All it does is linear, so it holds through blending and fog.
Vector3 _grade(Vector3 light, [double saturation = 1.04]) {
  final pushed = (light - Vector3.all(0.18)) * 1.1 + Vector3.all(0.18);
  final gray = pushed.dot(Vector3(0.2126, 0.7152, 0.0722));
  final graded = Vector3.all(gray) * (1 - saturation) + pushed * saturation;
  Vector3.max(graded, Vector3.zero(), graded);
  return graded;
}

Quaternion _turn(double x, double y, double z, double angle) =>
    Quaternion.axisAngle(Vector3(x, y, z), angle);

/// A surface in both of the game's looks, lit and printed.
///
/// The metallic factor defaults to 1, which would make rock look like dull
/// metal.
class _Surface {
  _Surface([this.color = Palette.white]) {
    lit
      ..setBaseColor(color.toRgba())
      ..metallicFactor = 0
      ..roughnessFactor = 0.95;
    all.add(this);
  }

  static final List<_Surface> all = [];

  final Color color;
  final PhysicallyBasedMaterial lit = PhysicallyBasedMaterial();
  final UnlitMaterial flat = UnlitMaterial();

  // The colors this surface shows, in the light of an upward face. White
  // stands for the canyon, which has its own at every corner.
  late final List<Vector3> _samples = [
    for (final shown
        in color == Palette.white
            ? [Palette.sand, Palette.desert, ...Palette.strata]
            : [color])
      shown.toLinearRgb()..multiply(shade(0, 1, 0)),
  ];
  late final List<Vector3> _printed = [
    for (final sample in _samples) _press(sample),
  ];

  // Graded, and never quite black, so a tint can still bring a channel up.
  static Vector3 _press(Vector3 light) {
    final graded = _grade(light);
    Vector3.max(graded, Vector3.all(0.003), graded);
    return graded;
  }

  /// Colors the print for [light], a multiple of the golden light it was baked
  /// in, and drains it to [saturation].
  ///
  /// A grade is not a tint, so this is the tint that brings what the surface
  /// shows nearest to being graded in that light.
  void ink(Vector3 light, double saturation) {
    final reach = Vector3.zero(), weight = Vector3.zero();
    for (final (i, sample) in _samples.indexed) {
      final printed = _printed[i];
      final wanted = _grade(sample.clone()..multiply(light), saturation);
      reach.add(wanted..multiply(printed));
      weight.add(printed.clone()..multiply(printed));
    }
    reach.divide(weight);
    flat.baseColorFactor = Vector4(reach.x, reach.y, reach.z, 1);
  }

  static final Vector3 _sun = Vector3(0.36, 0.5, -0.78);

  /// The light a printed face carries, warm toward the sun and cool away.
  static Vector3 shade(double x, double y, double z) {
    final facing = math.max(0, x * _sun.x + y * _sun.y + z * _sun.z);
    return Vector3(1.05, 0.88, 0.62) * (facing * 1.35) +
        Vector3(0.36, 0.33, 0.43) * (0.8 + 0.2 * y);
  }

  /// [geometry] with this color, its shading and the print's grade worked into
  /// its own colors.
  MeshGeometry bake(MeshGeometry geometry) {
    final base = color.toLinearRgb();
    final data = geometry.extractMeshData();
    final normals = data.normals!;
    final colors = data.colors ?? Float32List(data.vertexCount * 4)
      ..fillRange(0, data.colors == null ? data.vertexCount * 4 : 0, 1);
    for (var i = 0; i < data.vertexCount; i++) {
      final n = i * 3;
      final light = shade(normals[n], normals[n + 1], normals[n + 2])
        ..multiply(base)
        ..multiply(
          Vector3(colors[i * 4], colors[i * 4 + 1], colors[i * 4 + 2]),
        );
      _press(light).copyIntoArray(colors, i * 4);
    }
    return MeshGeometry.fromArrays(
      positions: data.positions,
      normals: normals,
      colors: colors,
      indices: data.indices,
    );
  }
}

/// A mesh that changes between its lit and its printed look in place, so
/// every node that shows it follows.
class _Dressed {
  _Dressed(this.geometry, Color color) : surface = _Surface(color) {
    mesh = Mesh(geometry, surface.lit);
    all.add(this);
  }

  static final List<_Dressed> all = [];

  final MeshGeometry geometry;
  final _Surface surface;
  late final MeshGeometry printed = surface.bake(geometry);
  late final Mesh mesh;

  void wear({required bool print}) => mesh.primitives.first
    ..geometry = print ? printed : geometry
    ..material = print ? surface.flat : surface.lit;
}

/// Beats of a run that the view, the sound and the player's hands follow.
enum Moment { step, jump, land, swerve, pickup, milestone, best, crash }

/// Draws a [SundownRun]. The runner heads down -Z and the camera follows, so
/// a distance along the track is a negative z.
class World {
  World(this.run);

  static const double milestone = 500;
  static const double _pieceLength = 48;
  static const int _pieceCount = 8;

  /// How far to the right the sun and the moon stand for each step ahead. The
  /// sun is a little to the side, which rakes its shadows across the lanes.
  static const double _sunSide = 0.29, _moonSide = -0.42;

  final SundownRun run;
  final Scene scene = Scene();
  final PerspectiveCamera camera = PerspectiveCamera(fovFar: 1200);

  /// Told about each beat, for sound, haptics and the score display.
  void Function(Moment moment)? onMoment;

  /// Logical size of the view. A tall one moves the camera back.
  Size viewSize = const Size(1280, 800);

  /// Whether to leave out shake, kicks and sweeping camera moves.
  bool calm = false;

  /// Freezes the canyon under the pause menu.
  bool paused = false;

  /// The inputs a new player still has to learn, shown on signs by the road.
  bool teachSides = false, teachJump = false;

  /// Whether the player is using a touch screen, which decides the prompts.
  bool touch = false;

  /// How much gloss the signs carry, from 0 for a flat print to 1.
  double shine = 1;

  /// Draws over the finished frame, in logical pixels from its top left.
  void Function(DrawList2D list)? overlay;

  /// Says whether [overlay] has anything to draw this frame.
  void showOverlay({required bool shown}) => _art.showScreen(shown: shown);

  /// The best distance before this run, marked by a line across the track.
  double bestLine = 0;

  Hour hour = Hour.of(0);

  /// Bounds along beside the track, unless the look is too plain for it.
  late final Node tumbleweed;
  late Fidelity fidelity;
  double time = 0;

  /// 0 to 1 through the opening, the start of a run, and its end.
  double crane = 0, sunrise = 0, hinge = 0, follow = 0, ending = 0;

  late final GradientSkySource _sky, _fill;
  late final DirectionalLight _light;
  late final List<Node> _canyon, _carved, _plain, _ornament;
  late final Map<ObstacleKind, _Pool> _obstacles;
  late final Map<ObstacleKind, List<Cast>> _shadows;
  late final _Pool _shards, _motes;
  late final _Surface _glow;
  late final List<List<Cast>> _casts;
  late final _RunnerFigure _runner;
  late final CanvasArt _art;
  Timeline _opening = Timeline();
  final CameraShake _shake = CameraShake(decayRate: 1.5, frequency: 16);
  final Spring3 _eye = Spring3.withResponse(response: 0.32, dampingRatio: 0.8);
  final Spring3 _aim = Spring3.withResponse(response: 0.4, dampingRatio: 0.9);
  final Spring _fov = Spring.withResponse(response: 0.5, value: 50);
  final Matrix4 _scratch = Matrix4.identity();
  double _crashAge = 0;
  Phase _shown = Phase.title;
  int _lastShards = 0, _lastMark = 0, _lastThud = 0, _lastLane = 0;
  bool _wasGrounded = true;

  Future<void> load() async {
    await Scene.initializeStaticResources();
    await Scene.preload(canvas: true);
    _Surface.all.clear();
    _Dressed.all.clear();
    _buildLook();
    _buildCanyon();
    _buildPools();
    _runner = _RunnerFigure();
    scene.addAll([_runner.node, _runner.fallen.node, _runner.scarf.node]);
    await Lettering.load();
    _art = CanvasArt(this);
    scene.renderQuality
      ..adaptive = true
      ..changes.addListener(_applyTier);
    _applyTier();
    showTitle();
    update(0);
  }

  void dispose() => scene.renderQuality.changes.removeListener(_applyTier);

  /// The sign swings out while the camera cranes from the sun to the runner.
  void showTitle() {
    run.rest();
    _art.clearHints();
    scene.skyEnvironment!.invalidate();
    _shown = Phase.title;
    follow = ending = 0;
    crane = sunrise = hinge = calm ? 1 : 0;
    _art.darkenSign();
    _opening = Timeline();
    if (calm) return;
    _opening
      ..tween(
        start: 0,
        duration: 3,
        onUpdate: (t) {
          double part(double from, double to) => (t * 3 - from) / (to - from);
          sunrise = Ease.outCubic(part(0, 2.6));
          crane = Ease.inOutCubic(part(0.5, 3));
          hinge = saturate(part(1.4, 3));
        },
      )
      ..play();
  }

  /// Begins a run. The camera swings in behind past the sign.
  void start({int? seed, double from = 0}) {
    final swing = _shown == Phase.title && !calm;
    bestLine = run.bestDistance;
    run.start(seed: seed, from: from);
    _art.clearHints();
    // The hour just jumped back, so its light cannot wait for the next bake.
    scene.skyEnvironment!.invalidate();
    // The opening may still be playing, so it finishes on the way.
    final rest = swing ? [crane, sunrise, hinge] : const [1.0, 1.0, 1.0];
    ending = _crashAge = 0;
    _lastShards = _lastLane = 0;
    _lastMark = from ~/ milestone;
    _opening = Timeline()
      ..tween(
        duration: swing ? 1.1 : 0.01,
        ease: Ease.inOutCubic,
        onUpdate: (t) {
          follow = t;
          crane = _mix(rest[0], 1, t);
          sunrise = _mix(rest[1], 1, t);
          hinge = _mix(rest[2], 1, t);
        },
      )
      ..play();
  }

  void _buildLook() {
    // The sky a player sees glows around the sun. The one that lights the
    // canyon leaves the sun out, since the directional light brings it.
    _sky = GradientSkySource(sunSharpness: 26);
    _fill = GradientSkySource(sunColor: Vector3.zero());
    _light = DirectionalLight(
      castsShadow: true,
      cascadeOverlap: 0.15,
      angularRadius: 0.03,
      // A light this low grazes every surface, which needs extra bias.
      shadowNormalBias: 0.09,
    );
    final post = scene.postProcess;
    scene
      ..skybox = Skybox(_sky)
      ..skyEnvironment = SkyEnvironment(
        _fill,
        refresh: SkyEnvironmentRefresh.interval,
        faceResolution: 32,
        equirectWidth: 128,
      )
      ..directionalLight = _light
      ..fog.enabled = true
      ..fog.start = 25
      ..ambientOcclusion.radius = 0.6
      ..ambientOcclusion.intensity = 0
      ..godRays.intensity = 0
      ..godRays.density = 0.35
      ..godRays.maxDistance = 90;
    post.colorGrading.contrast = 1.04;
    post.vignette.intensity = post.bloom.intensity = 0;
    post.bloom.threshold = 1.05;
    post.bloom.lensFlare
      ..intensity = 0
      ..haloIntensity = 0.3;
  }

  // Geometry, shadows and resolution change at once. Everything that has a
  // strength eases over in [_lightTheHour].
  void _applyTier() {
    final f = fidelity = Fidelity(scene.renderQuality.effectiveTier);
    scene
      ..antiAliasingMode = f.antiAliasing
      ..renderQuality.maxPixelRatio = f.pixelRatio;
    // Only lit surfaces read the sky's light, so a print stops baking it.
    scene.skyEnvironment!
      ..refresh = f.printed
          ? SkyEnvironmentRefresh.manual
          : SkyEnvironmentRefresh.interval
      ..interval = Duration(seconds: f.relight)
      ..invalidate();
    _light
      ..shadowStrength = f.printed ? 0 : 1
      ..shadowCascadeCount = f.cascades
      ..shadowMapResolution = f.shadowSize
      ..shadowMaxDistance = f.shadowReach
      ..firstCascadeFarBound = f.cascades > 1 ? 13 : null
      ..shadowFilter = f.shadowFilter
      ..shadowSoftness = f.softness;
    for (final dressed in _Dressed.all) {
      dressed.wear(print: f.printed);
    }
    _runner.scarf.wear(print: f.printed);
    for (final pool in [..._obstacles.values, _shards]) {
      pool.wear(scene, print: f.printed);
    }
    tumbleweed.visible = !f.printed;
    for (final (i, piece) in _canyon.indexed) {
      piece
        ..removeAll()
        ..add(f.printed ? _plain[i] : _carved[i]);
      if (!f.printed && i < _pieceCount) piece.add(_ornament[i]);
    }
  }

  /// One node of each kind the current look leaves out, to warm up as well.
  List<Node> get spares => [
    fidelity.printed ? _carved.first : _plain.first,
    _shards.spare,
  ];

  // The canyon is a ring of merged meshes. A piece that falls behind the
  // camera moves to the front, so the track never ends and nothing is built
  // during play. Each piece comes carved, and plain for the print.
  void _buildCanyon() {
    final rock = _Surface();
    Node solid(_Sketch sketch) => Node(name: 'Rock')
      ..mesh = sketch.fine
          ? Mesh(sketch.build(), rock.lit)
          : Mesh(rock.bake(sketch.build()), rock.flat)
      // Rock holds still, so its shadows are kept between frames.
      ..shadowStatic = true;
    _canyon = [for (var i = 0; i <= _pieceCount; i++) Node(name: 'Canyon')];
    _Sketch drawn(int i, bool fine) => i == _pieceCount
        ? (_Sketch(12, fine: fine)..horizon())
        : (_Sketch(40 + i, fine: fine)..canyon(i));
    _carved = [for (var i = 0; i <= _pieceCount; i++) solid(drawn(i, true))];
    final plain = [for (var i = 0; i <= _pieceCount; i++) drawn(i, false)];
    _plain = plain.map(solid).toList();
    _casts = [for (final sketch in plain.take(_pieceCount)) sketch.casts];
    _ornament = [
      for (var i = 0; i < _pieceCount; i++) solid(_Sketch(70 + i)..litter()),
    ];
    for (final far in [_carved.last, _plain.last]) {
      far.shadowCastingMode = ShadowCastingMode.off;
    }
    scene.addAll(_canyon);
  }

  void _buildPools() {
    final rock = _Surface();
    // The profiles list a height and a width in turn, going up.
    const low = [0.0, 1.0, 0.42, 0.95, 0.68, 0.6];
    const pillar = [0.0, 1.1, 1.9, 0.72, 2.0, 0.95, 2.7, 1.0, 3.3, 0.72];
    const slab = [0.0, 1.0, 1.1, 0.96, 1.2, 0.9, 1.9, 0.86];
    const gem = [-0.36, 0.01, 0.04, 1.0, 0.36, 0.01];
    const tones = Palette.obstacle;
    final sketches = {
      ObstacleKind.low: _Sketch(5)
        ..stack(0.1, 0, 0.82, 0.55, low, tones)
        ..stack(-0.6, 0.15, 0.38, 0.4, const [0, 1, 0.36, 0.7], tones),
      ObstacleKind.pillar: _Sketch(5)..stack(0, 0, 0.8, 0.62, pillar, tones),
      ObstacleKind.slab: _Sketch(5)
        ..stack(0, 0, 2.05, 0.62, slab, tones)
        ..stack(-0.7, 0, 1, 0.5, const [1.9, 1, 2.6, 0.85], tones),
    };
    _shadows = {
      for (final MapEntry(:key, :value) in sketches.entries) key: value.casts,
    };
    _obstacles = {
      for (final MapEntry(:key, :value) in sketches.entries)
        key: _Pool(scene, key.name, value.build(), rock),
    };
    _Sketch diamond(double size) => _Sketch(
      1,
    )..stack(0, 0, size, size, gem, const [Palette.white], wobble: 0, sides: 4);
    _glow = _Surface(Palette.gold);
    _shards = _Pool(scene, 'Shards', diamond(0.2).build(), _glow);
    final dust = _Surface(Palette.cream);
    _motes = _Pool(scene, 'Dust', diamond(1).build(), dust);
    _shards.lit.shadowCastingMode = ShadowCastingMode.off;
    // Specks of dust are never lit.
    _motes.wear(scene, print: true);

    final hoop = _Dressed(
      TorusGeometry(
        radius: 0.4,
        tubeRadius: 0.025,
        radialSegments: 14,
        tubularSegments: 4,
      ),
      Palette.bush.first,
    ).mesh;
    tumbleweed = Node(name: 'Tumbleweed');
    for (var i = 0; i < 6; i++) {
      tumbleweed.add(
        Node(mesh: hoop)
          ..rotation = _turn(1, 0, i * 0.4, i * 0.55)
          ..scale = Vector3.all(0.75 + 0.06 * i),
      );
    }
    scene.add(tumbleweed);
  }

  /// Advances everything drawn. [deltaSeconds] is scene time, so slow motion
  /// and the debug clock reach every piece of motion here.
  void update(double deltaSeconds) {
    final dt = paused ? 0.0 : deltaSeconds;
    time += dt;
    _opening.update(dt);
    _paceCrash(dt);
    final z = -run.viewDistance;
    _lightTheHour(dt);
    _placeCanyon(z);
    _placeRun(z);
    _runner.pose(run, z, dt, onStep: _step);
    _notice();
    _placeCamera(dt, z);
    _art.update(dt, z);
  }

  /// Whether a crash has all but stopped time.
  bool get slowed => scene.timeScale < 0.35;

  // A crash holds still for a beat, then plays out slowly and catches up.
  void _paceCrash(double dt) {
    if (run.phase != Phase.over) {
      scene.timeScale = 1;
      return;
    }
    _crashAge += dt / scene.timeScale;
    ending = Ease.inOutCubic(remap(_crashAge, 0.25, 1.7, 0, 1));
    if (calm) return;
    final slow = Ease.inQuad(remap(_crashAge, 0.35, 1.2, 0, 1));
    scene.timeScale = _crashAge < 0.1 ? 0.04 : _mix(0.28, 1, slow);
  }

  void _step() {
    _art.kickDust(fidelity.puffs);
    onMoment?.call(Moment.step);
  }

  // Turns changes in the run into the beats everything else reacts to.
  void _notice() {
    final kick = calm ? 0.0 : 1.0;
    void beat(Moment moment) => onMoment?.call(moment);
    if (run.phase == Phase.playing) {
      if (run.shards > _lastShards) {
        _fov.impulse(-9 * kick);
        beat(Moment.pickup);
      }
      if (run.grounded && !_wasGrounded) {
        _eye.impulse(Vector3(0, -1.6 * kick, 0));
        _art.kickDust(fidelity.puffs * 2, spread: 2);
        beat(Moment.land);
      }
      if (!run.grounded && _wasGrounded) beat(Moment.jump);
      // In the air there is nothing to push off from.
      if (run.lane != _lastLane && run.grounded) beat(Moment.swerve);
      if (run.distance ~/ milestone > _lastMark) beat(Moment.milestone);
      if (bestLine > 0 && run.distance > bestLine) {
        _art.celebrateBest();
        bestLine = 0;
        beat(Moment.best);
      }
    }
    if (run.phase == Phase.over && _shown == Phase.playing) {
      _shake.addTrauma(kick);
      _art.kickDust(fidelity.puffs * 3, spread: 3);
      beat(Moment.crash);
    }
    final thuds = run.body?.thuds ?? const <Thud>[];
    for (final Thud(:at, :speed) in thuds.skip(_lastThud)) {
      final weight = math.min(1.0, speed / 7);
      _shake.addTrauma(0.35 * weight * kick);
      _art.kickDust(
        (fidelity.puffs * 2 * weight).ceil(),
        spread: 1 + weight / 2,
        place: Vector2(at.x, at.z - run.distance),
      );
    }
    _lastThud = thuds.length;
    _lastShards = run.shards;
    _lastLane = run.lane;
    _lastMark = run.distance ~/ milestone;
    _wasGrounded = run.grounded;
    _shown = run.phase;
  }

  void _lightTheHour(double dt) {
    final h = hour = Hour.of(run.distance);
    final moonlit = h.sun < -4;
    final side = moonlit ? _moonSide : _sunSide;
    double slope(double degrees) => math.tan(degrees * degrees2Radians);
    final height = moonlit ? 24.0 : math.max(7, h.sun) * _mix(0.4, 1, sunrise);
    _light
      ..direction = Vector3(-side, -slope(height), 1).normalized()
      ..color = h.light
      ..intensity = h.power;
    _sky
      ..zenithColor = _tone(h.top)
      ..horizonColor = _tone(h.horizon)
      ..groundColor = _tone(h.haze)
      ..sunDirection = Vector3(side, moonlit ? 0.4 : slope(h.sun), -1)
      ..sunColor = h.light * (moonlit ? 0.12 : 0.05 * h.power);
    // A little gray keeps rock in the shade from soaking up the sky's hue.
    _fill
      ..zenithColor = h.top * 1.3 + Vector3.all(0.02 * h.night)
      ..horizonColor =
          h.horizon * 0.42 + h.top * 0.28 + Vector3.all(h.horizon.g * 0.4)
      ..groundColor = h.haze * _mix(0.7, 0.9, h.night);
    _glow.lit.emissiveFactor =
        Palette.gold.toLinearRgba() * _mix(4.5, 7.5, h.night);
    _inkTheHour(h);

    // Everything with a strength eases there, so neither the hour nor a new
    // tier ever pops. An effect at rest is off and costs nothing.
    final f = fidelity;
    double ease(double from, double to) =>
        time == 0 ? to : damp(from, to, 0.25, dt);
    final post = scene.postProcess;
    final bloom = post.bloom, flare = bloom.lensFlare, vignette = post.vignette;
    final occlusion = scene.ambientOcclusion, rays = scene.godRays;
    // The title keeps the glare off its letters.
    final shafts = f.shafts * math.min(1, h.power / 6) * follow;
    scene
      ..environmentIntensity = h.fill
      ..fog.color = _tone(h.haze)
      ..fog.density = ease(scene.fog.density, f.haze);
    post.colorGrading
      ..enabled = !f.printed
      ..saturation = _saturation;
    bool shows(double strength) => strength > 0.01;
    bloom.enabled = shows(bloom.intensity = ease(bloom.intensity, f.bloom));
    flare.enabled = shows(
      flare.intensity = ease(flare.intensity, f.flare * follow),
    );
    vignette.enabled = shows(
      vignette.intensity = ease(vignette.intensity, f.vignette),
    );
    occlusion.enabled = shows(
      occlusion.intensity = ease(occlusion.intensity, f.occlusion),
    );
    rays.enabled = shows(rays.intensity = ease(rays.intensity, shafts));
    rays.color = h.light;
  }

  // The print has no lights, so its inks change with the hour instead. Shards
  // keep their own glow.
  void _inkTheHour(Hour h) {
    final light = _lightOf(h)..divide(_goldenLight);
    for (final surface in _Surface.all) {
      surface.ink(surface == _glow ? Vector3.all(3.4) : light, _saturation);
    }
  }

  // Color drains away as a run ends.
  double get _saturation => 1.04 - 0.55 * ending;

  // A color of the scene, graded here when nothing grades the picture.
  Vector3 _tone(Vector3 light) =>
      fidelity.printed ? _grade(light, _saturation) : light;

  /// [color] as paint for the canvas layers that stand in the scene.
  Rgba paint(Color color, [double alpha = 1, double glow = 1]) =>
      tone(Rgba(color.r * glow, color.g * glow, color.b * glow, alpha));

  /// The same for a color that is mixed already.
  Rgba tone(Rgba color) {
    if (!fidelity.printed) return color;
    final graded = _tone(color.toLinearRgb());
    double encode(double level) => level <= 0.0031308
        ? level * 12.92
        : 1.055 * math.pow(level, 1 / 2.4) - 0.055;
    return Rgba(encode(graded.x), encode(graded.y), encode(graded.z), color.a);
  }

  static Vector3 _lightOf(Hour h) =>
      h.light * (0.075 * h.power) +
      (h.horizon * 0.5 + h.top * 0.35 + Vector3.all(0.08)) * math.sqrt(h.fill);
  static final Vector3 _goldenLight = _lightOf(Hour.of(0));

  void _placeCanyon(double z) {
    final first = ((-z - 14) / _pieceLength).floor();
    for (var i = first; i < first + _pieceCount; i++) {
      final piece = _canyon[i % _pieceCount];
      final at = -i * _pieceLength;
      if (piece.position.z != at) piece.position = Vector3(0, 0, at);
    }
    _canyon.last.position = Vector3(0, 0, z);

    // A tumbleweed bounds along beside the track now and then.
    final along = (time * 5 + 150) % 260;
    final hop = 0.42 + math.sin(along * 1.1).abs() * 0.5;
    tumbleweed
      ..position = Vector3(-5.6 - along * 0.03, hop, z - 60 + along)
      ..rotation = _turn(1, 0, 0.2, along * 1.8);

    // Dust hangs in a box of air that wraps around the camera.
    for (var i = 0; i < fidelity.motes; i++) {
      final sway = math.sin(time * 0.6 + i) * 0.4;
      final x = (i * 8.034) % 15 - 7.5 + sway;
      final y = 0.4 + (i * 17.92) % 4.5 + sway * 0.4;
      final depth = (i * 7.3 + z * 0.94 - time * 0.4) % 26;
      _motes.add(_place(x, y, z + 3 - depth, i * 1.0, 0.018));
    }
    _motes.finish();
  }

  Matrix4 _place(double x, double y, double z, double turn, double size) =>
      _scratch
        ..setIdentity()
        ..setTranslationRaw(x, y, z)
        ..rotateY(turn)
        ..scaleByDouble(size, size, size, 1);

  void _placeRun(double z) {
    for (final rock in run.obstacles) {
      // A passed rock sinks away before it can fill the view, but the one that
      // ends a run stays. Turning every other one around hides that each kind
      // is one mesh.
      final sunk = (run.reached - rock.at - 0.8).clamp(0.0, 1.0) * 3.5;
      final turn = rock.at.floor().isEven ? math.pi : 0.0;
      _obstacles[rock.kind]!.add(_place(rock.x, -sunk, -rock.at, turn, 1));
    }
    for (final pool in _obstacles.values) {
      pool.finish();
    }
    for (final shard in run.track) {
      if (shard.taken) continue;
      final at = shard.position;
      final wave = time * 2.6 - at.z * 0.35;
      final size = (at.z + z + 2.5).clamp(0.0, 1.0);
      final y = at.y + math.sin(wave) * 0.07;
      _shards.add(_place(at.x, y, -at.z, wave, size));
    }
    _shards.finish();
  }

  static const _runnerOutline = [
    ...[0.0, 0.12, 0.42, 0.14, 0.45, 0.33, 0.9, 0.25, 1.06, 0.13],
    ...[1.18, 0.22, 1.34, 0.18, 1.55, 0.02],
  ];

  // The print's shadows, cast flat on the road along the way of the light.
  void _drawShadows(DrawList2D list, double d) {
    final light = _light.direction;
    final reach = Vector2(light.x, light.z) / -light.y;
    final strength = 0.42 * math.min(1, _light.intensity / 5);
    final paint = this.paint(const Color(0xFF33306E), strength);
    void cast(Cast shape, double x, double y, {double lift = 0}) {
      if (y > 14 || y < -75) return;
      list.strip(shape.steps, (t, second) {
        final at = shape.edge(t, second), high = at.y + lift;
        return Vector2(x + at.x + reach.x * high, y + reach.y * high);
      }, paint);
    }

    if (strength > 0.01) {
      final first = ((d - 14) / _pieceLength).floor();
      for (var i = first; i < first + 3; i++) {
        for (final shape in _casts[i % _pieceCount]) {
          cast(shape, shape.x, d - i * _pieceLength + shape.z);
        }
      }
      for (final rock in run.obstacles) {
        if (rock.at < run.reached - 0.8) continue;
        for (final shape in _shadows[rock.kind]!) {
          cast(shape, rock.x + shape.x, d - rock.at);
        }
      }
      if (run.phase == Phase.over) {
        final path = CanvasPath();
        _runner.fallen.outline((a, b, thick) {
          Vector2 fall(Vector3 at) => Vector2(
            at.x + reach.x * at.y,
            d - run.distance + at.z + reach.y * at.y,
          );
          path.addCapsule(fall(a), fall(b), thick);
        });
        list.drawCanvasPath(path, paint);
      } else {
        cast(
          (
            x: 0,
            z: 0,
            steps: 7,
            edge: (t, second) {
              final at = (t * 7).round() * 2;
              final half = _runnerOutline[at + 1];
              return Vector2(second ? half : -half, _runnerOutline[at]);
            },
          ),
          run.x,
          0,
          lift: run.height,
        );
      }
    }
    // A soft contact that shrinks as the runner leaves the ground.
    final body = run.body?.middle;
    final x = body?.x ?? run.x;
    final y = body == null ? 0.0 : d - run.distance + body.z;
    final high = body == null ? run.height : math.max(0, body.y - 0.2);
    for (final size in const [0.42, 0.3, 0.18]) {
      final near = size / (1 + high);
      final soft = this.paint(const Color(0xFF33306E), 0.16);
      list.box(
        x - near,
        y - near * 0.7,
        near * 2,
        near * 1.4,
        soft,
        near * 0.7,
      );
    }
  }

  /// How tall the view is, from 0 for a wide one to 1 for a phone.
  double get tall => remap(viewSize.aspectRatio, 1.25, 0.5, 0, 1, clamp: true);
  double get baseView => _mix(50, 64, tall);
  Vector3 get titleEye =>
      Vector3(-1.5, _mix(1.5, 1.9, tall), _mix(4.8, 7.4, tall));
  Vector3 get titleAim =>
      Vector3(_mix(-0.7, 0.7, tall), _mix(2.3, 2.9, tall), -6);

  // The camera is on springs, so it leans into lane changes and settles.
  void _placeCamera(double dt, double z) {
    final x = run.x;
    // It dips to pass under each banner.
    final ahead = (_art.bannerAt + z - 1) / 5;
    final dip = calm ? 0.0 : math.exp(-ahead * ahead) * follow;
    // On a tall screen it turns a little, which keeps the sun in view.
    final up = _mix(3.3, 4.7, tall) - 1.1 * dip;
    _eye.target.setValues(x * 0.6 - 0.8 * tall, up, _mix(5.9, 7.9, tall));
    final look = _mix(1.2, 1.4, tall) + 0.9 * dip;
    _aim.target.setValues(x * 0.72 + 0.6 * tall, look, -7);
    _fov.target = baseView + (calm ? 0 : 12 * run.difficulty);
    if (follow < 1 && _shown != Phase.over) {
      _eye.snap(_eye.target);
      _aim.snap(_aim.target);
    }
    _eye.update(dt);
    _aim.update(dt);
    _fov.update(dt);

    // The opening looks up at the sun and sinks to the runner. After a crash
    // the camera rises to look down on the fallen runner.
    final eye = titleEye + Vector3(0, 7, 5) * (1 - crane);
    final aim = titleAim + Vector3(1.4, 7.2, -14) * (1 - crane);
    Vector3.mix(eye, _eye.value, follow, eye);
    Vector3.mix(aim, _aim.value, follow, aim);
    Vector3.mix(eye, Vector3(x - 1.6, 6.5 + tall, 4.5 + tall), ending, eye);
    Vector3.mix(aim, Vector3(x + 0.2, 0, -4.2), ending, aim);

    final shake = _shake.update(dt);
    final offset = Vector3(0, 0, z) + shake.translation;
    camera
      ..position = eye + offset
      ..target = aim + offset
      ..up = Vector3(shake.rotationEuler.z - run.sideSpeed * 0.003, 1, 0)
      ..fovRadiansY = _mix(baseView, _fov.value, follow) * degrees2Radians;
  }
}

/// The figure on the track, a hooded cloak over arms and legs that run.
class _RunnerFigure {
  _RunnerFigure() {
    // Each profile lists a radius and a height in turn, going up.
    Mesh lathe(List<double> profile, Color color) => _Dressed(
      LatheGeometry([
        for (var i = 0; i < profile.length; i += 2)
          Vector2(profile[i], profile[i + 1]),
      ], segments: 12),
      color,
    ).mesh;
    final cloak = lathe(const [
      0, -0.6, 0.25, -0.62, 0.31, -0.58, 0.28, -0.36, //
      0.22, -0.14, 0.12, 0, 0, 0.04,
    ], Palette.teal);
    final hood = lathe(const [
      0, -0.21, 0.12, -0.18, 0.2, -0.08, 0.22, 0.03, //
      0.19, 0.14, 0.1, 0.23, 0.04, 0.29, 0, 0.31,
    ], Palette.teal);
    const wrap = [0.1, -0.06, 0.18, -0.04, 0.2, 0.01, 0.17, 0.06, 0.1, 0.07];
    const tube = [0.0, -0.13, 0.05, -0.1, 0.065, 0.0, 0.05, 0.1, 0.0, 0.13];
    final trousers = lathe(tube, Palette.navy);
    final sleeve = lathe(tube, Palette.teal);
    final collar = lathe(wrap, Palette.cream);
    Node segment(Mesh mesh) => Node(mesh: mesh)..position = Vector3(0, -0.1, 0);
    for (var i = 0; i < 2; i++) {
      final side = i == 0 ? -1.0 : 1.0;
      _hips[i]
        ..position = Vector3(side * 0.11, 0.48, 0)
        ..addAll([
          segment(trousers),
          _knees[i]
            ..position = Vector3(0, -0.21, 0)
            ..addAll([
              segment(trousers),
              Node(mesh: trousers)
                ..position = Vector3(0, -0.21, -0.05)
                ..rotation = _turn(1, 0, 0, math.pi / 2),
            ]),
        ]);
      _shoulders[i]
        ..position = Vector3(side * 0.24, 0.92, 0)
        ..addAll([
          segment(sleeve),
          Node(mesh: sleeve)
            ..position = Vector3(0, -0.2, -0.09)
            ..rotation = _turn(1, 0, 0, 1.2),
        ]);
    }
    _body.addAll([
      ..._hips,
      ..._shoulders,
      _cloak
        ..mesh = cloak
        ..position = Vector3(0, 1.06, 0),
      // The peak of the hood tips back.
      _hood
        ..mesh = hood
        ..position = Vector3(0, 1.24, 0),
      Node(name: 'Collar', mesh: collar)..position = Vector3(0, 1.07, 0),
    ]);
    fallen = _Fallen(
      cloak: cloak,
      hood: hood,
      collar: collar,
      trousers: trousers,
      sleeve: sleeve,
    );
    _body.position = Vector3(0, -_middle, 0);
    node.add(_pivot..add(_body));
  }

  static const double _middle = 0.65;

  final Node node = Node(name: 'Runner');
  late final _Fallen fallen;
  final _Scarf scarf = _Scarf();
  final Node _pivot = Node(), _body = Node();
  final Node _cloak = Node(name: 'Cloak'), _hood = Node(name: 'Hood');
  final List<Node> _hips = [Node(name: 'Leg'), Node(name: 'Leg')];
  final List<Node> _knees = [Node(), Node()];
  final List<Node> _shoulders = [Node(name: 'Arm'), Node(name: 'Arm')];

  // The body reacts on springs. The cloak and hood are slower than the lean
  // that drives them, so they swing past it and settle.
  final Spring _lean = Spring.withResponse(response: 0.22, dampingRatio: 0.55);
  final Spring _sway = Spring.withResponse(response: 0.5, dampingRatio: 0.35);
  final Spring _squash = Spring.withResponse(
    response: 0.26,
    dampingRatio: 0.42,
    value: 1,
  );
  final Wiggle _breath = Wiggle(seed: 4, frequency: 0.7, amplitude: 0.04);
  Stride _stride = const Stride(0);
  bool _grounded = true;

  void pose(
    SundownRun run,
    double z,
    double dt, {
    required void Function() onStep,
  }) {
    if (run.phase == Phase.over) {
      if (node.visible) _fall(run);
      fallen.pose(run);
      scarf.stream(run, fallen.nape, dt, over: fallen);
      return;
    }
    node.visible = true;
    fallen.node.visible = false;
    final running = run.phase == Phase.playing;
    if (run.grounded && !_grounded) _squash.impulse(-4.5);
    _grounded = run.grounded;
    if (run.windup > 0) _squash.impulse(-110 * dt);
    _squash.target = 1 + (run.climb * 0.012).clamp(-0.05, 0.1);
    _lean.target = -run.sideSpeed * 0.026;
    _sway.target = -run.sideSpeed * 0.02;
    final squash = _squash.update(dt);
    final lean = _lean.update(dt);
    final sway = _sway.update(dt);
    final breath = _breath.update(dt);

    final before = _stride.beat;
    final stride = _stride = run.stride;
    final Stride(beat: time, :tuck, :gait) = stride;
    // A foot lands each time a leg swings through its furthest reach.
    if (((before - 1.6) / math.pi).floor() < ((time - 1.6) / math.pi).floor() &&
        run.grounded) {
      onStep();
    }
    final beat = math.cos(time);
    final bob = beat.abs() * 0.1 * gait + (running ? 0 : breath * 0.4);
    node.position = Vector3(run.x, run.height + bob, z);

    _pivot
      ..position = Vector3(0, _middle, 0)
      ..rotation = _turn(0, 0, 1, lean) * _turn(1, 0, 0, stride.pitch);
    _body.scale = Vector3(2 - squash, squash, 2 - squash);

    // The shoulders turn against the hips.
    _cloak.rotation =
        _turn(0, 1, 0, math.sin(time) * 0.22 * gait) *
        _turn(0, 0, 1, sway - lean + beat * 0.07 * gait + breath);
    _hood.rotation =
        _turn(0, 0, 1, (sway - lean) * 0.8 - breath) *
        _turn(1, 0, 0, 0.28 + 0.15 * tuck);
    for (var i = 0; i < 2; i++) {
      _hips[i].rotation = _turn(1, 0, 0, stride.hip(i));
      _knees[i].rotation = _turn(1, 0, 0, -stride.knee(i));
      _shoulders[i].rotation =
          _turn(0, 0, 1, (i == 0 ? -1 : 1) * stride.spread) *
          _turn(1, 0, 0, stride.arm(i));
    }
    scarf.stream(run, node.position + Vector3(0.1, 1.08, 0.15 - z), dt);
  }

  // The figure leans, squashes and breathes a little beside the pose the fall
  // starts from. What is left between the two fades out on the way down.
  void _fall(SundownRun run) {
    Vector3 on(Node part, double x, double y, double z) =>
        part.globalTransform.transformed3(Vector3(x, y, z)) - node.position;
    final drawn = [
      for (final hip in _hips) on(hip, 0, 0, 0),
      for (final knee in _knees) on(knee, 0, 0, 0),
      for (final knee in _knees) on(knee, 0, -0.21, 0),
      for (final shoulder in _shoulders) on(shoulder, 0, 0, 0),
      for (final shoulder in _shoulders) on(shoulder, 0, -0.18, 0),
      for (final shoulder in _shoulders) on(shoulder, 0, -0.25, -0.2),
      on(_cloak, 0, 0.01, 0),
      on(_hood, 0, 0.02, 0),
      for (final (x, z) in const [(-1, 0), (1, 0), (0, -1), (0, 1)])
        on(_cloak, x * 0.31, -0.6, z * 0.31),
    ];
    final posed = _stride.joints();
    fallen.offsets = [
      for (var i = 0; i < drawn.length; i++) drawn[i] - posed[i],
    ];
    _grounded = true;
    node.visible = false;
    fallen.node.visible = true;
    scarf.letGo();
  }
}

/// The same figure hung on the points of a [Ragdoll].
class _Fallen {
  _Fallen({
    required this.cloak,
    required this.hood,
    required this.collar,
    required this.trousers,
    required this.sleeve,
  }) {
    node.visible = false;
  }

  final Mesh cloak, hood, collar, trousers, sleeve;
  final Node node = Node(name: 'Fallen runner');
  late final Node _cloak = _part(cloak);
  late final Node _hood = _part(hood), _collar = _part(collar);
  late final List<Node> _thighs = _pair(trousers), _shins = _pair(trousers);
  late final List<Node> _feet = _pair(trousers);
  late final List<Node> _arms = _pair(sleeve), _forearms = _pair(sleeve);

  /// How far the running figure was from the start of the fall, by point.
  List<Vector3> offsets = const [];
  List<Vector3> _points = const [];

  /// Where the scarf is tied, and the line down the trunk it lies over.
  Vector3 nape = Vector3.zero(), neck = Vector3.zero(), spine = Vector3.zero();

  Node _part(Mesh mesh) {
    final part = Node(mesh: mesh);
    node.add(part);
    return part;
  }

  List<Node> _pair(Mesh mesh) => [_part(mesh), _part(mesh)];

  void pose(SundownRun run) {
    node.position = Vector3(0, 0, -run.distance);
    final fade = 1 - smoothstep(0, 0.15, run.body!.age);
    final p = _points = [
      for (final (i, point) in run.fallen.indexed) point + offsets[i] * fade,
    ];
    const hip = Ragdoll.hip, knee = Ragdoll.knee, foot = Ragdoll.foot;
    const shoulder = Ragdoll.shoulder, elbow = Ragdoll.elbow;
    const hand = Ragdoll.hand, hem = Ragdoll.hem;
    neck = p[Ragdoll.neck];
    final waist = p[hip + 1] - p[hip], chest = p[shoulder + 1] - p[shoulder];
    for (var i = 0; i < 2; i++) {
      Vector3 along(int from, int to, double reach) =>
          p[from + i] + (p[to + i] - p[from + i]).normalized() * reach;
      _thighs[i].localTransform = _bone(
        along(hip, knee, 0.1),
        p[hip + i] - p[knee + i],
        waist,
      );
      final shin = p[knee + i] - p[foot + i];
      _shins[i].localTransform = _bone(along(knee, foot, 0.1), shin, waist);
      // The ankle gives, so a toe never points into the ground.
      final toe = waist.cross(shin).normalized() * -1;
      toe.y = math.max(toe.y, (0.06 - p[foot + i].y) / 0.18);
      _feet[i].localTransform = _bone(p[foot + i] + toe * 0.05, toe, waist);
      _arms[i].localTransform = _bone(
        along(shoulder, elbow, 0.1),
        p[shoulder + i] - p[elbow + i],
        chest,
      );
      _forearms[i].localTransform = _bone(
        (p[elbow + i] + p[hand + i]) / 2,
        p[elbow + i] - p[hand + i],
        chest,
      );
    }
    final nod = p[Ragdoll.head] - neck;
    spine = (p[hip] + p[hip + 1]) / 2 - neck;
    final tie = _bone(neck, nod.normalized() - spine.normalized(), chest);
    _collar.localTransform = tie;
    nape = tie.transformed3(Vector3(0.1, 0.03, 0.2));
    _hood.localTransform = _bone(neck + nod * 0.9, nod, chest)..rotateX(0.28);
    // The cloak is stretched between the neck and the four points of its hem,
    // so it swings late, billows and lies down flat.
    final skirt = (p[hem] + p[hem + 1] + p[hem + 2] + p[hem + 3]) / 4;
    final tall = (neck - skirt) / 0.61;
    final wide = (p[hem + 1] - p[hem]) / 0.62;
    final deep = (p[hem + 3] - p[hem + 2]) / 0.62;
    _cloak.localTransform = _basis(wide, tall, deep, neck - tall * 0.01);
  }

  // Turns a part's own up to point [up], with its right side toward [right].
  static Matrix4 _bone(Vector3 at, Vector3 up, Vector3 right) {
    final y = up.normalized();
    final z = right.cross(y).normalized();
    return _basis(y.cross(z), y, z, at);
  }

  static Matrix4 _basis(Vector3 x, Vector3 y, Vector3 z, Vector3 at) =>
      Matrix4.identity()
        ..setColumn(0, Vector4(x.x, x.y, x.z, 0))
        ..setColumn(1, Vector4(y.x, y.y, y.z, 0))
        ..setColumn(2, Vector4(z.x, z.y, z.z, 0))
        ..setTranslation(at);

  /// Gives every limb as a line with a thickness, for the print's shadow.
  void outline(void Function(Vector3 a, Vector3 b, double thick) limb) {
    final p = _points;
    if (p.isEmpty) return;
    for (final (a, b) in Ragdoll.bones) {
      limb(p[a], p[b], math.min(Ragdoll.girth[a], Ragdoll.girth[b]));
    }
  }
}

/// A ribbon hung on a chain of springs. Each joint chases the one before it a
/// little later, which is what makes it trail, curl and whip.
class _Scarf {
  _Scarf() {
    _geometry = MeshGeometry.fromArrays(
      positions: _points,
      normals: _normals,
      colors: _colors,
      indices: [
        for (var i = 0; i < _count - 1; i++)
          for (final corner in const [0, 2, 1, 1, 2, 3]) i * 2 + corner,
      ],
      storage: GeometryStorage.updatable,
    );
    node
      ..frustumCulled = false
      ..mesh = Mesh(_geometry, _cloth.lit);
    // Only the print reads the shading written into the colors.
    _cloth.lit
      ..doubleSided = true
      ..vertexColorWeight = 0;
    _cloth.flat.doubleSided = true;
  }

  void wear({required bool print}) =>
      node.mesh!.primitives.first.material = print ? _cloth.flat : _cloth.lit;

  static const int _count = 18;
  static const double _reach = 0.075;

  final Node node = Node(name: 'Scarf');
  late final MeshGeometry _geometry;
  final Float32List _points = Float32List(_count * 6);
  final Float32List _normals = Float32List(_count * 6);
  final Float32List _colors = Float32List(_count * 8);
  final _Surface _cloth = _Surface(Palette.cream);
  final Vector3 _dye = Palette.cream.toLinearRgb();
  final List<Spring3> _joints = [
    for (var i = 0; i < _count; i++)
      Spring3.withResponse(response: 0.06 + 0.006 * i, dampingRatio: 0.5),
  ];
  double _phase = 0, _pace = 0;
  bool _fell = false;

  /// Carries the scarf on at the speed of the run once the runner is stopped.
  void letGo() {
    for (final joint in _joints) {
      joint.impulse(Vector3(0, 0, -_pace));
    }
  }

  // Keeps the cloth outside the cloak, which widens from the neck down.
  void _drape(Vector3 joint, _Fallen over) {
    final down = (joint - over.neck).dot(over.spine) / over.spine.length2;
    if (down < 0 || down > 1.1) return;
    final out = joint - (over.neck + over.spine * down);
    final apart = out.length, wide = 0.14 + 0.14 * down;
    if (apart < wide) joint.addScaled(out, wide / math.max(apart, 0.01) - 1);
  }

  /// Trails it from [nape], which is placed along the track from where the run
  /// has got to.
  void stream(SundownRun run, Vector3 nape, double dt, {_Fallen? over}) {
    final running = run.phase == Phase.playing;
    // Wind lifts it from hanging down to streaming level at full speed.
    final wind = running ? 0.72 + 0.28 * run.difficulty : 0.12;
    _phase += dt * (running ? 11 : 2);
    _pace = run.speed;
    node.position = Vector3(0, 0, -run.reached);
    // A new run starts far from where the last body fell.
    if (_fell && over == null) {
      final jump = nape - _joints.first.value;
      for (final joint in _joints) {
        joint.value.add(jump);
      }
    }
    _fell = over != null;
    _joints.first.snap(nape);
    // It blows off to one side, so the runner's back stays in view.
    final aside = _mix(0.008, 0.032, wind) + 0.01 * math.sin(_phase * 0.13);
    for (var i = 1; i < _count; i++) {
      final from = _joints[i - 1].value;
      final spring = _joints[i], joint = spring.value;
      final wave = _phase - i * 0.55, loose = i / _count * (0.4 + 0.6 * wind);
      final rest = Vector3(
        aside + math.sin(wave * 0.8) * 0.045 * loose,
        math.cos(wave) * 0.05 * loose - _mix(0.075, 0.012, wind),
        _mix(0.018, 0.07, wind),
      );
      // On the ground it lies the way it fell.
      if (!running && joint.y < 0.1) {
        rest
          ..setFrom(joint - from)
          ..y = -0.02;
        rest.scale(_reach / math.max(rest.length, 0.01));
      }
      spring.target.setFrom(from + rest);
      spring.update(dt);
      // Cloth does not stretch, so a joint left behind is pulled along.
      final trail = joint - from;
      final length = trail.length;
      if (length > _reach) {
        joint.setFrom(from + trail * (_reach / length));
      }
      if (over != null) _drape(joint, over);
      joint.y = math.max(0.04, joint.y);
    }
    for (var i = 0; i < _count; i++) {
      final here = _joints[i].value;
      final next = _joints[math.min(i + 1, _count - 1)].value;
      final along = next - _joints[math.max(i - 1, 0)].value;
      // It turns about its own length as it goes, which catches the light.
      final twist = 0.7 * math.sin(_phase * 0.45 - i * 0.28);
      final across = Vector3(math.cos(twist), math.sin(twist), 0);
      final normal = along.cross(across)..normalize();
      final half = _mix(0.085, 0.03, i / (_count - 1));
      for (var side = 0; side < 2; side++) {
        final index = (i * 2 + side) * 3;
        final edge = here + across * (side == 0 ? -half : half);
        edge.copyIntoArray(_points, index);
        normal.copyIntoArray(_normals, index);
        final up = normal.y < 0 ? -1.0 : 1.0;
        final light = _Surface._press(
          _Surface.shade(normal.x * up, normal.y * up, normal.z * up)
            ..multiply(_dye),
        );
        _colors.setAll((i * 2 + side) * 4, [light.x, light.y, light.z, 1]);
      }
    }
    _geometry
      ..updatePositions(_points)
      ..updateNormals(_normals)
      ..updateColors(_colors);
  }
}

typedef _Draw = void Function(DrawList2D list);

/// Shorthand for the shapes the canyon is drawn with.
extension on DrawList2D {
  void disc(double x, double y, double r, Rgba color, [double? stroke]) =>
      drawCircle(Vector2(x, y), r, color, strokeWidth: stroke);

  void line(double x, double y, double x2, double y2, Rgba color, double w) =>
      drawLine(Vector2(x, y), Vector2(x2, y2), color, width: w);

  void box(double x, double y, double w, double h, Rgba color, [double r = 0]) {
    final rect = Rect2D.fromLTWH(x, y, w, h);
    drawRRect(RRect2D.fromRectAndRadius(rect, r), color);
  }

  /// An arc of [sweep] turns from [start], also in turns, clockwise.
  void arc(
    double x,
    double y,
    double r,
    double start,
    double sweep,
    Rgba color,
    double stroke,
  ) => drawCanvasPath(
    CanvasPath()..addArc(
      Rect2D.fromLTRB(x - r, y - r, x + r, y + r),
      start * 2 * math.pi,
      sweep.clamp(0, 1) * 2 * math.pi,
    ),
    color,
    strokeWidth: stroke,
  );

  /// Fills between two edges, sampled at [steps] places along the way.
  void strip(
    int steps,
    Vector2 Function(double t, bool second) edge,
    Rgba color,
  ) {
    final path = CanvasPath();
    for (var i = 0; i <= steps * 2 + 1; i++) {
      final second = i > steps;
      final at = edge((second ? steps * 2 + 1 - i : i) / steps, second);
      i == 0 ? path.moveTo(at.x, at.y) : path.lineTo(at.x, at.y);
    }
    drawCanvasPath(path..close(), color);
  }
}

extension on CanvasPath {
  /// A line from [a] to [b] with round ends, wound the same way whichever way
  /// it points, so overlapping ones fill as one shape.
  void addCapsule(Vector2 a, Vector2 b, double radius) {
    final along = math.atan2(b.y - a.y, b.x - a.x);
    for (var i = 0; i < 12; i++) {
      final turn = along + math.pi * (0.5 + (i < 6 ? i : i - 1) / 5);
      final end = i < 6 ? a : b;
      final x = end.x + math.cos(turn) * radius;
      final y = end.y + math.sin(turn) * radius;
      i == 0 ? moveTo(x, y) : lineTo(x, y);
    }
    close();
  }
}

/// Dust that hangs where it was kicked up.
class _Cloud {
  final Node node = Node(name: 'Dust cloud');
  final List<_Puff> puffs = [];

  /// Across the track and back from its start, or null to stay with the run.
  Vector2? place;
}

class _Puff {
  _Puff(this.x, this.vx, this.vy, this.size, this.life);
  final double x, vx, vy, size, life;
  double age = 0;
}

/// All the flat design in the canyon, drawn with the engine's own 2D. Each
/// layer stands in the 3D world, so rock hides it and bloom takes it, except
/// the last, which draws over the finished frame.
class CanvasArt {
  CanvasArt(this.world) {
    void layer(Node node, _Draw draw, {bool cutOut = false}) {
      final layer = CanvasLayer(
        space: CanvasSpace.world,
        sceneReferred: true,
        alphaMode: cutOut ? AlphaMode.mask : AlphaMode.blend,
      );
      // Curves are smoothed to the pixel of the list, so it draws in
      // centimeters, under a scale that keeps the numbers in meters.
      final art = DrawList2DComponent(
        pixelsPerUnit: 100,
        onDraw: (list) => draw(list..scale(100)),
      );
      node
        ..addComponent(layer)
        ..add(Node2D()..addComponent(art));
      world.scene.add(node);
    }

    // The road lies flat, so down its page is back toward the camera.
    layer(_skyNode, _drawSky);
    layer(_roadNode..rotation = _turn(1, 0, 0, -math.pi / 2), _drawRoad);
    layer(_bannerNode, _drawBanner, cutOut: true);
    for (final cloud in _clouds) {
      layer(cloud.node, (list) => _drawDust(list, cloud));
    }
    _buildSign(layer);
    for (final hint in _hints) {
      layer(hint.node, (list) => _drawHint(list, hint));
    }

    final pole = _Dressed(
      CylinderGeometry(
        bottomRadius: 0.2,
        topRadius: 0.12,
        height: 8.6,
        radialSegments: 6,
      ),
      Palette.rockShade,
    ).mesh;
    for (final x in const [-_bannerHalf, _bannerHalf]) {
      _bannerNode.add(Node(mesh: pole)..position = Vector3(x, 4.3, 0));
    }
    _screen.addComponent(DrawList2DComponent(onDraw: _drawScreen));
    world.scene
      ..add(Node2D(name: 'Screen camera')..addComponent(Camera2D()))
      ..add(_screen);
  }

  // Drawing over the frame takes a pass of its own, however little there is to
  // draw, so the layer leaves the scene while it is empty.
  void showScreen({required bool shown}) {
    final wanted = shown || _rush > 0;
    if (wanted == _screenShown) return;
    _screenShown = wanted;
    wanted ? world.scene.add(_screen) : world.scene.remove(_screen);
  }

  static const double _bannerHalf = 7.4;
  static const double _skyDistance = 860;

  final World world;
  final Node _skyNode = Node(name: 'Sky art');
  final Node _roadNode = Node(name: 'Road art');
  final Node _bannerNode = Node(name: 'Banner');
  final Node2D _screen = Node2D(name: 'Screen art');
  bool _screenShown = true;
  final SignPainter _painter = SignPainter();
  final List<_Hint> _hints = [for (var i = 0; i < 3; i++) _Hint()];
  final List<_Cloud> _clouds = [for (var i = 0; i < 4; i++) _Cloud()];
  final math.Random _random = math.Random(9);
  final Spring _streak = Spring.withResponse(response: 0.35, dampingRatio: 0.6);
  final Spring _flap = Spring.withResponse(response: 1.4, dampingRatio: 0.18);
  double _bestAge = 9, _bestAt = 0, _landAge = 9;

  Rgba _paint(Color color, [double alpha = 1, double glow = 1]) =>
      world.paint(color, alpha, glow);
  SundownRun get _run => world.run;
  double get _time => world.time;
  double get _night => world.hour.night;

  // Flat paint in the scene has to follow the light around it.
  double get _daylight => _mix(1, 0.62, _night);

  /// Where along the track the next banner hangs.
  double get bannerAt {
    final passed = (_run.viewDistance - 4) ~/ World.milestone;
    return (passed + 1) * World.milestone;
  }

  void celebrateBest() {
    _bestAge = 0;
    _bestAt = world.bestLine;
  }

  /// Puffs of dust, as flat discs that swell and thin. They rise at the
  /// runner's feet or at a [place] of their own.
  void kickDust(int count, {double spread = 1, Vector2? place}) {
    if (spread > 1) _landAge = 0;
    var cloud = _clouds.first;
    if (place != null) {
      final free = _clouds.skip(1).where((cloud) => cloud.puffs.isEmpty);
      if (free.isEmpty) return;
      cloud = free.first..place = place;
    }
    double any() => _random.nextDouble() * spread;
    for (var i = 0; i < count; i++) {
      final x = (any() - spread / 2) * 0.35;
      final drift = (any() - spread / 2) * 1.6;
      final size = 0.06 + any() * 0.08;
      final life = 0.35 + _random.nextDouble() * 0.3;
      final from = place?.x ?? _run.x;
      cloud.puffs.add(_Puff(from + x, drift, 0.3 + any() * 0.5, size, life));
    }
  }

  void update(double dt, double z) {
    _bestAge += dt;
    _landAge += dt;
    for (final _Cloud(:node, :puffs, :place) in _clouds) {
      for (final puff in puffs) {
        puff.age += dt;
      }
      puffs.removeWhere((puff) => puff.age >= puff.life);
      node.position = Vector3(0, 0, (place?.y ?? -_run.reached) + 0.32);
    }
    _streak
      ..target = math.min(1, _run.streak / 12)
      ..update(dt);
    // The runner's wake catches the cloth on the way under.
    final under = bannerAt - World.milestone - _run.distance;
    if (under.abs() < 0.4) _flap.impulse(800 * dt);
    _flap.update(dt);

    _painter
      ..plain = world.fidelity.plain
      ..soft = world.fidelity.antiAliasing == AntiAliasingMode.none;
    // Pixels kept for the overlay line up with the view from its corner.
    _screen.position2D = Vector2(
      -world.viewSize.width / 200,
      world.viewSize.height / 200,
    );
    _skyNode.position = Vector3(0, 0, z - _skyDistance);
    _roadNode.position = Vector3(0, 0.025, z);
    _bannerNode
      ..position = Vector3(0, 0, -bannerAt)
      ..visible = bannerAt + z < 170;
    _placeSign(dt);
    _placeHints(dt);
  }

  // --- The sky ---

  static double _rise(double degrees) =>
      _skyDistance * math.tan(degrees * degrees2Radians);

  void _drawSky(DrawList2D list) {
    if (_night > 0.3) _drawStars(list, (_night - 0.3) / 0.7);
    final sun = _mix(-6, world.hour.sun, world.sunrise);
    if (sun > -7) _drawSun(list, _skyDistance * World._sunSide, -_rise(sun));
    if (_night > 0.7) {
      final up = _mix(-6, 15, Ease.outCubic((_night - 0.7) / 0.3));
      _drawMoon(list, _skyDistance * World._moonSide, -_rise(up));
    }
    // Long flat clouds slide past each other.
    final cloud = _paint(Palette.cream, _mix(0.3, 0.06, _night));
    for (var i = 0; i < 6; i++) {
      final width = 90 + 55 * (i * 1.7 % 2);
      final x = (i * 173 + _time * (1.5 + i * 0.5)) % 900 - 450;
      list
        ..box(x, -150.0 - i * 26, width, 4, cloud, 2)
        ..box(x + width * 0.3, -157.0 - i * 26, width * 0.45, 3, cloud, 1.5);
    }
    _drawBirds(list, 1 - _night);
  }

  // A disc cut from flat bands. Slits widen toward its foot and slide down.
  void _drawSun(DrawList2D list, double x, double y) {
    const radius = 64.0;
    const halo = Color(0xFFFFE2A8);
    for (final (size, alpha) in const [
      (2.3, 0.05),
      (1.75, 0.08),
      (1.3, 0.13),
    ]) {
      final breath = 1 + 0.012 * math.sin(_time * 0.8 + size * 2);
      _wash(list, x, y, radius * size * breath, _paint(halo, alpha));
    }
    void band(double from, double to) {
      if (to <= from) return;
      // Each band is one flat step from yellow down to coral.
      final low = remap((from + to) / 2, -0.6, 1, 0, 1, clamp: true);
      const top = Color(0xFFFFE07A), foot = Color(0xFFFF4A2E);
      final color = Color.lerp(top, foot, low * _mix(0.8, 1, _night))!;
      list.strip(14, (t, left) {
        final v = _mix(from, to, t);
        final u = math.sqrt(math.max(0, 1 - v * v)) * (left ? -1 : 1);
        return Vector2(x + u * radius, y + v * radius);
      }, _paint(color, 1, 1.2));
    }

    var top = -1.0;
    for (var i = 0; i < 7; i++) {
      final t = (i + _time * 0.06 % 1) / 7;
      final center = _mix(-0.12, 1, t), gap = 0.006 + 0.038 * t;
      band(top, math.min(1, center - gap));
      top = center + gap;
    }
    band(top, 1);
  }

  void _drawMoon(DrawList2D list, double x, double y) {
    const pale = Color(0xFFE6F0FF), sea = Color(0xFFC4D6F4);
    _wash(list, x, y, 110, _paint(pale, 0.04));
    _wash(list, x, y, 78, _paint(pale, 0.07));
    list
      ..disc(x, y, 46, _paint(pale, 1, 1.5))
      ..disc(x - 13, y - 9, 9, _paint(sea))
      ..disc(x + 15, y + 8, 13, _paint(sea))
      ..disc(x - 6, y + 22, 6, _paint(sea));
  }

  void _drawStars(DrawList2D list, double shown) {
    for (var i = 0; i < world.fidelity.stars; i++) {
      final x = (i * 0.61803 % 1 - 0.5) * 1500;
      final y = -60 - 520 * (i * 0.75487 % 1);
      final twinkle = 0.65 + 0.35 * math.sin(_time * (1 + i % 3) + i);
      final alpha = shown * twinkle * (0.4 + 0.6 * (i * 0.317 % 1));
      final color = _paint(Palette.cream, alpha, 1.4);
      final size = 0.9 + 1.1 * (i * 0.413 % 1), ray = 5 * twinkle;
      list.box(x - size, y - size, size * 2, size * 2, color, size);
      if (i % 17 != 0) continue;
      list
        ..line(x - ray, y, x + ray, y, color, 0.8)
        ..line(x, y - ray, x, y + ray, color, 0.8);
    }
  }

  void _drawBirds(DrawList2D list, double shown) {
    if (shown <= 0) return;
    final color = _paint(Palette.ink, 0.75 * shown);
    for (var i = 0; i < 7; i++) {
      final rank = (i + 1) ~/ 2 * (i.isEven ? 1 : -1);
      final x = _time * 9 % 1100 - 550 - rank.abs() * 13;
      final y = -235 + rank * 8 + math.sin(_time + i) * 3;
      final wing = y - 2 - 3 * math.sin(_time * 5 + i * 1.3);
      list
        ..line(x, y, x + 6, wing, color, 1.3)
        ..line(x, y, x - 6, wing, color, 1.3);
    }
  }

  static final CanvasPath _circle = CanvasPath()..addCircle(0, 0, 1);

  // A large circle, faint or a thin ring. Drawn as a circle it would shade the
  // whole square around it.
  void _wash(
    DrawList2D list,
    double x,
    double y,
    double radius,
    Rgba color, [
    double? stroke,
  ]) {
    if (!world.fidelity.plain) return list.disc(x, y, radius, color, stroke);
    final width = stroke == null ? null : stroke / radius;
    list
      ..save()
      ..translate(x, y)
      ..scale(radius)
      ..drawCanvasPath(_circle, color, strokeWidth: width)
      ..restore();
  }

  // --- The road ---

  // Paint takes no shadow, so by day it is a thin dark ink that shade still
  // reads through, and by night it glows a little.
  Rgba _road(double alpha) => _paint(
    Color.lerp(Palette.ink, Palette.cream, _night)!,
    alpha * _mix(0.8, 1, _night),
  );

  void _drawRoad(DrawList2D list) {
    final d = _run.viewDistance;
    if (world.fidelity.printed) world._drawShadows(list, d);
    // Dashes between the lanes, which draw out as the run speeds up.
    final length = 0.7 + 1.3 * _run.difficulty;
    for (var at = ((d - 6) / 4).ceil() * 4.0; at < d + 64; at += 4) {
      final paint = _road(0.34 * (1 - (at - d) / 64));
      for (final x in const [-0.5, 0.5]) {
        final left = x * SundownRun.laneWidth - 0.045;
        list.box(left, d - at - length, 0.09, length, paint, 0.045);
      }
    }
    for (var at = (d - 8) ~/ 100 * 100 + 100; at < d + 90; at += 100) {
      final near = remap(at - d, 90, 60, 0, 1, clamp: true);
      final ink = _road(0.5 * near);
      _painter
        ..list = list
        ..letter(Face.solid, '$at', 0, d - at, 2.4, ink);
    }
    if (_run.phase != Phase.over) {
      for (final rock in _run.obstacles) {
        _drawWarning(list, rock, rock.at - d);
      }
    }
    if (world.bestLine > 0 || _bestAge < 1.2) _drawBestLine(list, d);
    if (_run.phase != Phase.playing) return;
    _drawFeet(list);
    // A small ring snaps shut on the ground where each shard was, and falls
    // behind with it. Only the last two are alive, so they never pile up.
    for (final shard in _run.track.where((shard) => shard.taken)) {
      final age = _run.time - shard.takenAt;
      if (age > 0.4 || shard.order <= _run.shards - 2) continue;
      final snap = Ease.outBack(age / 0.16);
      final paint = _paint(Palette.gold, 1 - age / 0.4, 1.7);
      final x = shard.position.x, y = d - shard.position.z;
      list.arc(x, y, _mix(0.45, 0.2, snap), -0.3 * snap, snap, paint, 0.05);
    }
  }

  // Marks that march up to a rock. Arrows say jump and bars say go around.
  void _drawWarning(DrawList2D list, Obstacle rock, double ahead) {
    if (ahead < 0.8 || ahead > 40) return;
    final shown = 0.85 * remap(ahead, 40, 26, 0, 1, clamp: true);
    final low = rock.kind == ObstacleKind.low;
    final half = rock.kind == ObstacleKind.slab ? 1.9 : 0.72;
    final glow = _mix(1, 1.5, _night);
    for (var i = 0; i < 4; i++) {
      final t = (i + _time * 1.6 % 1) / 4;
      final x = rock.x, y = 5.4 - ahead - 4 * t;
      final alpha = math.sin(t * math.pi) * shown;
      final paint = _paint(low ? Palette.gold : Palette.coral, alpha, glow);
      if (!low) {
        list.box(x - half, y, half * 2, 0.24, paint);
        continue;
      }
      list
        ..line(x - half, y + 0.55, x, y, paint, 0.17)
        ..line(x, y, x + half, y + 0.55, paint, 0.17);
    }
  }

  // A checkered line whose squares scatter as the runner breaks through.
  void _drawBestLine(DrawList2D list, double d) {
    final crossed = _bestAge < 1.2;
    final y = d - (crossed ? _bestAt : world.bestLine);
    if (y < -110 || y > 12) return;
    final burst = crossed ? Ease.outExpo(_bestAge / 1.2) : 0.0;
    final gold = _paint(Palette.gold, 1 - burst, crossed ? 3 : 1);
    for (var i = 0; i < 24; i++) {
      final column = i % 12, row = i ~/ 12;
      if ((column + row).isOdd) continue;
      final x = (column - 5.5) * 0.68 * (1 + burst * 0.8) - 0.34;
      final back = burst * (i * 7 % 5) * 0.6 - row * 0.34;
      list.box(x, y + back, 0.68, 0.34, gold);
    }
    _painter
      ..list = list
      ..letter(Face.solid, 'Best', 0, y - 1.5 - burst * 2, 1.9, gold);
  }

  // The arc of a streak closes around the runner's feet, and landings ring
  // the ground.
  void _drawFeet(DrawList2D list) {
    final x = _run.x;
    if (_landAge < 0.5) {
      final t = Ease.outCubic(_landAge / 0.5);
      final paint = _paint(Palette.cream, 0.5 * (1 - t));
      _wash(list, x, 0, 0.3 + 1.2 * t, paint, 0.13 - 0.12 * t);
    }
    if (_streak.value < 0.02) return;
    final full = _run.streak >= 12;
    final radius = 0.78 + (full ? 0.04 * math.sin(_time * 9) : 0);
    final gold = _paint(Palette.gold, 0.95, full ? 2.6 : 1.7);
    _wash(list, x, 0, radius, _paint(Palette.cream, 0.22), 0.05);
    list.arc(x, 0, radius, 0.25, _streak.value, gold, 0.11);
  }

  // --- Upright pieces ---

  // A cloth ribbon strung between two poles, waving more once someone has
  // run through.
  void _drawBanner(DrawList2D list) {
    double sag(double x) {
      final reach = x / _bannerHalf;
      final wave = (0.09 + 0.05 * _flap.value) * (1 - reach.abs() * 0.7);
      final drop = 0.55 * (1 - reach * reach);
      return drop - 6.7 + wave * math.sin(x * 1.1 - _time * 3.2);
    }

    void band(double top, double bottom, Color color, double half) =>
        list.strip(24, (t, second) {
          final x = _mix(-half, half, t);
          return Vector2(x, sag(x) + (second ? bottom : top));
        }, _paint(color, 1, _daylight));
    band(-0.05, 0.02, Palette.ink, _bannerHalf);
    band(0, 1.7, Palette.teal, 5.4);
    band(0.14, 0.22, Palette.cream, 5.4);
    band(1.48, 1.56, Palette.cream, 5.4);
    final cream = _paint(Palette.cream, 1, _daylight * 1.15);
    final digits = '${bannerAt.round()}'.split('');
    double width(String digit) => Lettering.width(Face.solid, digit, 1.5);
    var x = -digits.fold(0.0, (sum, digit) => sum + width(digit)) / 2;
    _painter.list = list;
    for (final digit in digits) {
      final middle = x + width(digit) / 2;
      _painter.letter(
        Face.solid,
        digit,
        middle,
        0.86 + sag(middle),
        1.5,
        cream,
      );
      x += width(digit);
    }
  }

  // Stands upright, facing the camera.
  void _drawDust(DrawList2D list, _Cloud cloud) {
    for (final puff in cloud.puffs) {
      final t = puff.age / puff.life;
      final x = puff.x + puff.vx * puff.age;
      final size = puff.size * (0.4 + 1.6 * Ease.outCubic(t));
      final y = -0.8 * size - puff.vy * puff.age;
      final paint = _paint(Palette.sandWorn, 0.42 * (1 - t), _daylight);
      list.box(x - size, y - size, size * 2, size * 2, paint, size);
    }
  }

  // --- Signs by the road ---

  // Signs are drawn in centimeters, under lights that may pass white.
  SignPainter _paintSign(DrawList2D list) => _painter
    ..list = (list..scale(0.01))
    ..time = world.calm ? 0 : _time
    // The evening comes in steps too small to see, so kept pixels last.
    ..night = world.fidelity.plain ? (_night * 64).round() / 64 : _night
    ..shine = world.shine
    ..tone = world.tone
    ..halo = 0.2
    ..gain = _mix(1, 1.35, world.shine);

  /// Takes the hints down for a new track.
  void clearHints() {
    for (final hint in _hints) {
      hint.at = double.negativeInfinity;
    }
  }

  // Looks for rows a new player has no answer to yet, and plants a sign ahead
  // of each. A sign keeps its message once it stands.
  void _placeHints(double dt) {
    final d = _run.distance, playing = _run.phase == Phase.playing;
    bool taught(_Hint hint) =>
        hint.way == 0 ? !world.teachJump : !world.teachSides;
    for (final hint in _hints) {
      if (hint.at < d - 8) hint.at = double.negativeInfinity;
      hint.up
        ..target = hint.stands && !taught(hint) ? 1 : 0
        ..update(dt);
      if (!hint.stands) hint.up.snap(0);
      hint.node
        ..visible = hint.up.value > 0.01
        ..position = Vector3(
          (hint.way < 0 ? -1 : 1) * 3.75,
          0,
          hint.stands ? 4.5 - hint.at : 0,
        )
        ..rotation = _turn(1, 0, 0, (hint.up.value - 1) * math.pi / 2);
    }
    if (!playing || !world.teachSides && !world.teachJump) return;
    for (final rock in _run.obstacles) {
      if (rock.at < d + 10 || rock.at > d + 40) continue;
      if (_hints.any((hint) => (hint.at - rock.at).abs() < 1)) continue;
      final free = _hints.where((hint) => !hint.stands).firstOrNull;
      final way = _lessonAt(rock.at);
      if (free == null || way == null) continue;
      free
        ..at = rock.at
        ..way = way;
    }
  }

  // What the row at [at] asks of a runner who stays in lane, a side as -1 or
  // 1, a jump as 0, or null for nothing new.
  int? _lessonAt(double at) {
    final row = _run.obstacles.where((rock) => (rock.at - at).abs() < 0.5);
    bool blocked(int lane, {required bool low}) => row.any(
      (rock) =>
          (rock.kind == ObstacleKind.low) == low &&
          (lane * SundownRun.laneWidth - rock.x).abs() < rock.kind.halfWidth,
    );
    final lane = _run.lane;
    if (blocked(lane, low: false)) {
      if (!world.teachSides) return null;
      final open = [0, -1, 1].firstWhere((lane) => !blocked(lane, low: false));
      return (open - lane).sign;
    }
    return world.teachJump && blocked(lane, low: true) ? 0 : null;
  }

  static final Outline _diamond = Outline.regular(4, 104, 13);
  static final Outline _caption = Outline.box(186, 54, 9);

  // A yellow diamond on a post, with the input to use on a plate below.
  void _drawHint(DrawList2D list, _Hint hint) {
    final p = _paintSign(list);
    final ink = p.paint(Enamel.plum);
    final text = switch ((hint.way, world.touch)) {
      (0, true) => 'Swipe up',
      (0, false) => 'Space bar',
      (< 0, true) => 'Swipe left',
      (< 0, false) => 'Left arrow',
      (_, true) => 'Swipe right',
      _ => 'Right arrow',
    };
    p
      ..box(-6, -300, 12, 300, ink, 3)
      ..at(0, -262, () {
        p.plate(_diamond, Enamel.mustard, border: Enamel.plum, stripe: 5);
        hint.way == 0
            ? p.leap(0, 0, 106, ink)
            : p.laneArrow(0, 4, 88, ink, hint.way.toDouble());
      })
      ..at(0, -118, () {
        p
          ..plate(_caption, Enamel.cream, border: Enamel.plum, margin: 6)
          ..still(settled: true, () {
            p.letter(Face.road, text, 0, 0, 42, ink);
          });
      });
  }

  // --- The motel sign ---

  static const double _tubeSize = 98;
  final Node _sign = Node(name: 'Motel sign');
  final Node _panels = Node(name: 'Panels');
  final Spring _gust = Spring.withResponse(response: 1.1, dampingRatio: 0.16);
  final List<CanvasPath> _tubes = [];
  final List<Node> _boxes = [];
  double _lit = 0;
  bool _passed = false;

  // On a tall view the sign opens like a gate, out of the runner's way.
  final Spring _gate = Spring.withResponse(response: 0.75, dampingRatio: 0.7);

  /// Puts the sign's lights out, to flicker on again.
  void darkenSign() {
    _lit = world.calm ? 9 : 0;
    _gate.snap(0);
  }

  bool get _stacked => world.viewSize.aspectRatio < 1;

  // The arrow points at the runner, so it faces the other way when the sign
  // reaches over the road from the right.
  double get _way => _stacked ? -1 : 1;

  // Two sheets of drawing with some air between them, on boxes that give the
  // sign its thickness.
  void _buildSign(void Function(Node node, _Draw draw) layer) {
    final back = Node(name: 'Sign panels');
    final front = Node(name: 'Sign letters')..position = Vector3(0, 0, 0.13);
    layer(back, _drawPanels);
    layer(front, _drawLetters);
    Mesh solid(MeshGeometry geometry, Color color) =>
        _Dressed(geometry, color).mesh;
    _sign.add(
      Node(
        mesh: solid(
          CylinderGeometry(
            bottomRadius: 0.24,
            topRadius: 0.17,
            height: 12,
            radialSegments: 8,
          ),
          Enamel.teal,
        ),
      )..position = Vector3(0, -0.6, -0.42),
    );
    for (final size in [Vector3(6.6, 1.7, 0.3), Vector3(5.8, 1, 0.3)]) {
      final box = Node(mesh: solid(CuboidGeometry(size), Enamel.plum));
      _boxes.add(box);
      _panels.add(box);
    }
    // The tube follows the outlines of the letters, one loop at a time.
    final word = Lettering.of(Face.solid, 'Run');
    for (final run in word.runs) {
      for (var i = 0; i < run.length; i++) {
        _tubes.add(CanvasPath()..addGlyph(run, i));
      }
    }
    world.scene
      ..remove(back)
      ..remove(front)
      ..add(_sign..add(_panels..addAll([back, front])));
  }

  void _placeSign(double dt) {
    final near = _run.viewDistance < 24;
    _sign.visible = near;
    if (!_sign.visible) {
      _passed = false;
      return;
    }
    if (world.hinge > 0.75) _lit += dt;
    // The runner's wake rocks it on its hinge.
    final along = _stacked ? 9.0 : 6.0;
    if (!_passed && _run.viewDistance > along - 1.5) {
      _passed = true;
      _gust.impulse(world.calm ? 0 : 1.6);
    }
    _gust.update(dt);
    _gate
      ..target = _stacked && _run.phase == Phase.playing ? 1 : 0
      ..update(dt);
    // It hangs on one post, on the side away from the runner.
    // Beside the road it shrinks to fit between the lanes and the left edge
    // of the view, 0.7 m left of the middle there.
    final edge = -0.7 - 5.03 * world.viewSize.aspectRatio;
    final size = _stacked ? 1.12 : math.min(0.8, (-2.5 - edge) / 7.44);
    final arm = -2.7 * _way * size;
    final shut = 1 - Ease.outBackBy(0.07)(world.hinge);
    final sway = world.calm ? 0.0 : 0.012 * math.sin(_time * 0.9);
    final face = (_stacked ? -0.08 : 0.16) + sway + 0.3 * _gust.value;
    _sign
      ..position = Vector3(
        (_stacked ? 1.2 : -2.2 - 3.84 * size) + arm,
        _stacked ? 8.3 : 1.1 + 3.7 * size,
        -along,
      )
      ..rotation = _turn(0, 1, 0, face + 1.5 * shut * _way - 1.5 * _gate.value);
    _panels
      ..position = Vector3(-arm, 0, 0)
      ..scale = Vector3.all(size);
    _boxes.first.position = Vector3(0, 0.6, -0.17);
    _boxes.last.position = Vector3(-0.12 * _way, -1.25, -0.17);
  }

  static final Outline _board = Outline.box(720, 212, 46);
  static final Outline _window = Outline.box(316, 94, 16);
  static final Outline _reader = Outline.box(452, 86, 8);
  static final Outline _shingle = Outline.box(230, 62, 14);
  static final List<Outline> _arrows = [
    for (final way in const [1.0, -1.0])
      () {
        const corners = [
          (-330.0, 60.0, 20.0),
          (318.0, 60.0, 96.0),
          (318.0, 236.0, 12.0),
          (384.0, 236.0, 12.0),
          (243.0, 392.0, 12.0),
          (102.0, 236.0, 12.0),
          (168.0, 236.0, 12.0),
          (168.0, 190.0, 12.0),
          (-330.0, 190.0, 20.0),
        ];
        final turned = [for (final (x, y, r) in corners) (x * way, y, r)];
        return Outline(way > 0 ? turned : turned.reversed.toList());
      }(),
  ];

  void _drawPanels(DrawList2D list) {
    final p = _paintSign(list);
    final arrow = _arrows[_way > 0 ? 0 : 1];
    // The sun sets behind the board, in a ring of bulbs.
    p.at(0, -158, () {
      p
        ..at(0, 6, () => _wash(list, 0, 0, 206, p.paint(Enamel.plum)))
        ..at(0, 0, () => _wash(list, 0, 0, 200, p.paint(Enamel.rose)))
        ..setting(172);
      for (var i = 0; i <= 14; i++) {
        final angle = (i / 14 - 0.5) * 2.86;
        final wave = 0.5 + 0.5 * math.cos((i / 5 - p.time * 0.6) * 2 * math.pi);
        final x = math.sin(angle) * 187, y = -math.cos(angle) * 187;
        p.bulb(x, y, 7.5, _glow(0.9 + i * 0.05) * (0.3 + 0.7 * wave));
      }
    });
    // The reader board and a shingle hang from the arrow.
    final swing = 0.05 * _gust.value + 0.012 * math.sin(p.time * 1.3);
    p.at(-104 * _way, 192, turn: swing, () {
      for (final x in const [-180.0, 180.0]) {
        p.chain(x, -6, 34);
      }
      p.at(0, 78, () {
        p.plate(
          _reader,
          Enamel.cream,
          border: Enamel.tomato,
          margin: 8,
          stripe: 3,
        );
        final prompt = world.touch ? 'Tap to run' : 'Press space to run';
        p.letter(Face.road, prompt, 0, 1, 56, p.paint(Enamel.plum));
      });
      if (_run.bestScore == 0) return;
      for (final x in const [-80.0, 80.0]) {
        p.chain(x, 124, 146);
      }
      p.at(0, 174, turn: swing, () {
        p
          ..plate(_shingle, Enamel.mustard, border: Enamel.plum, margin: 6)
          ..letter(
            Face.road,
            'Best ${_run.bestScore}',
            0,
            1,
            42,
            p.paint(Enamel.plum),
          );
      });
    });
    p
      ..plate(arrow, Enamel.tomato, thick: 8, margin: 21, stripe: 3)
      ..marquee(arrow.inset(11), 30, 6, lit: _glow(0.8), speed: _way)
      ..at(-100 * _way, 125, () {
        // Neon needs the dark behind it.
        p
          ..fill(_window.path, p.paint(Enamel.plum))
          ..stroke(_window.path, p.paint(Enamel.cream), 3);
      })
      ..at(0, -60, () {
        p
          ..plate(_board, Enamel.teal, thick: 8, margin: 13, stripe: 5)
          ..still(settled: true, () {
            p.letter(Face.shade, 'Sundown', 0, 0, 134, p.paint(Enamel.plum));
          });
        for (final x in const [-328.0, 328.0]) {
          p
            ..bolt(x, -72, 7)
            ..bolt(x, 72, 7);
        }
      });
  }

  // How far the lights that start [from] seconds in have warmed up.
  double _glow(double from) => smoothstep(0, 0.3, _lit - from);

  void _drawLetters(DrawList2D list) {
    final p = _paintSign(list);
    p.still(settled: true, () {
      p
        ..letter(Face.solid, 'Sundown', 0, -60, 134, p.paint(Enamel.tomato))
        ..letter(Face.inline, 'Sundown', 0, -60, 134, p.paint(Enamel.cream));
    });
    final layout = Lettering.of(Face.solid, 'Run');
    p.at(-100 * _way, 125, () {
      list
        ..scale(_tubeSize / 100)
        ..translate(-layout.width / 2, 36 - layout.lines.first.baseline);
      for (final (i, tube) in _tubes.indexed) {
        // Gas runs along each tube, catches with a flutter that dies away,
        // and buzzes ever after.
        final age = _lit - 0.1 - i * 0.42;
        final flutter = math.sin(age * 34) * math.exp(-age * 3.2);
        final buzz = 0.03 * math.sin(p.time * 47 + i);
        final on = saturate(smoothstep(0, 0.4, age) + 0.6 * flutter - buzz);
        p.neon(
          tube,
          5.4,
          Enamel.tomato,
          age < 0 ? 0 : on,
          reach: Ease.outQuad(age / 0.35),
        );
      }
    });
  }

  // --- Over the finished frame ---

  // Drawn in logical pixels from the top left of the view.
  void _drawScreen(DrawList2D list) {
    if (_rush > 0) _drawRush(list, _rush);
    world.overlay?.call(list);
  }

  // How strongly the speed of the run streaks past the edges of the view.
  double get _rush => world.calm || _run.phase != Phase.playing
      ? 0
      : smoothstep(0.35, 1, _run.difficulty);

  void _drawRush(DrawList2D list, double rush) {
    final half = Vector2(world.viewSize.width / 2, world.viewSize.height / 2);
    for (var i = 0; i < world.fidelity.streaks; i++) {
      final angle = i * 0.618 % 1 * 2 * math.pi;
      final travel = (_time * (0.9 + i % 4 * 0.25) + i * 0.37) % 1;
      final way = Vector2(math.cos(angle), math.sin(angle));
      // They start near the edge of an ellipse that fits the view.
      final edge = 1 / Vector2(way.x / half.x, way.y / half.y).length;
      final from = edge * (0.84 + 0.3 * travel);
      final to = from + math.max(half.x, half.y) * 0.22 * rush * travel;
      final alpha = 0.3 * rush * math.sin(travel * math.pi);
      final paint = _paint(Palette.cream, alpha);
      list.drawLine(half + way * from, half + way * to, paint, width: 1.6);
    }
  }
}

/// A sign planted before the row [at] meters along the track.
class _Hint {
  final Node node = Node(name: 'Road sign');
  final Spring up = Spring.withResponse(response: 0.6, dampingRatio: 0.42);
  double at = double.negativeInfinity;

  /// The side it sends the runner to, or 0 for a jump.
  int way = 0;

  bool get stands => at.isFinite;
}

/// Copies of one mesh in a single draw, only as many as a frame needs, in
/// both of its looks.
class _Pool {
  _Pool(Scene scene, String name, MeshGeometry geometry, _Surface surface)
    : _meshes = [
        InstancedMesh(geometry: geometry, material: surface.lit),
        InstancedMesh(geometry: surface.bake(geometry), material: surface.flat),
      ],
      _nodes = [Node(name: name), Node(name: name)] {
    for (final (i, mesh) in _meshes.indexed) {
      _nodes[i].addComponent(InstancedMeshComponent(mesh));
      // One copy is enough for the warm-up to compile what draws it.
      mesh.addInstance(Matrix4.identity());
    }
    scene.add(lit);
  }

  final List<InstancedMesh> _meshes;
  final List<Node> _nodes;
  int _look = 0, _used = 0;

  Node get lit => _nodes.first;

  /// The node of the look that is not in use.
  Node get spare => _nodes[1 - _look];

  void wear(Scene scene, {required bool print}) {
    final look = print ? 1 : 0;
    if (look == _look) return;
    scene.remove(_nodes[_look]);
    scene.add(_nodes[_look = look]);
  }

  void add(Matrix4 transform) {
    final mesh = _meshes[_look];
    _used < mesh.instanceCount
        ? mesh.setInstanceTransform(_used, transform)
        : mesh.addInstance(transform);
    _used++;
  }

  /// Drops the copies this frame did not use.
  void finish() {
    final mesh = _meshes[_look];
    while (mesh.instanceCount > _used) {
      mesh.removeInstanceAt(mesh.instanceCount - 1);
    }
    _used = 0;
  }
}

/// The outline a rock throws on the ground, for the print to draw. [edge]
/// gives how far across and how high each side of it is along the way.
typedef Cast = ({
  double x,
  double z,
  int steps,
  Vector2 Function(double t, bool second) edge,
});

/// Collects flat-shaded faces into one mesh with a color per corner. The seed
/// decides the shape of every rock it draws.
class _Sketch {
  _Sketch(int seed, {this.fine = true}) : _random = math.Random(seed);

  /// Whether to carve thin bands. A plain sketch puts the same shapes in the
  /// same places with a fraction of the faces.
  final bool fine;

  /// The shadows of what stands on the ground near enough to reach the track.
  final List<Cast> casts = [];

  final math.Random _random;
  final List<double> _positions = [];
  final List<double> _normals = [];
  final List<double> _colors = [];
  final List<int> _indices = [];

  double between(double low, double high) =>
      low + (high - low) * _random.nextDouble();

  /// Adds a face whose corners run counterclockwise seen from its front. With
  /// [right], the tone blends across from the first corner to the second.
  void quad(List<Vector3> corners, Color left, [Color? right]) {
    final [a, b, c, d] = corners;
    final normal = (c - a).cross(d - b)..normalize();
    final start = _positions.length ~/ 3;
    final near = left.toLinearRgba().storage;
    final far = (right ?? left).toLinearRgba().storage;
    for (final (corner, tone) in [(a, near), (b, far), (c, far), (d, near)]) {
      _positions.addAll(corner.storage);
      _normals.addAll(normal.storage);
      _colors.addAll(tone);
    }
    _indices.addAll([
      for (final i in const [0, 1, 2, 0, 2, 3]) start + i,
    ]);
  }

  /// A rough column. [rings] lists a height and a scale of the radii in turn,
  /// going up, and the bands between them take [colors] in turn.
  void stack(
    double x,
    double z,
    double radiusX,
    double radiusZ,
    List<double> rings,
    List<Color> colors, {
    int sides = 7,
    double wobble = 0.24,
  }) {
    // A shape has its own dice, so its number of sides moves nothing else.
    final dice = math.Random(_random.nextInt(1 << 20));
    double chance(double most) => dice.nextDouble() * most;
    if (!fine) sides = math.min(sides, radiusX < 0.5 ? 4 : 5);
    final start = chance(2 * math.pi);
    final outline = [
      for (var i = 0; i < sides; i++)
        Vector2(
          start + (i + chance(wobble)) / sides * 2 * math.pi,
          1 - chance(wobble),
        ),
    ];
    Vector3 at(int ring, int side) {
      final Vector2(x: angle, y: reach) = outline[side % sides];
      final scale = rings[ring * 2 + 1] * reach;
      return Vector3(
        x + math.cos(angle) * radiusX * scale,
        rings[ring * 2],
        z - math.sin(angle) * radiusZ * scale,
      );
    }

    final last = rings.length ~/ 2 - 1;
    if (x.abs() < 18 && rings.first <= 0) {
      casts.add((
        x: x,
        z: z,
        steps: last,
        edge: (t, second) {
          final ring = (t * last).round() * 2;
          final half = rings[ring + 1] * radiusX * 0.88;
          return Vector2(second ? half : -half, math.max(0, rings[ring]));
        },
      ));
    }
    for (var r = 0; r < last; r++) {
      for (var s = 0; s < sides; s++) {
        // No two facets quite match, which reads as rough stone.
        final color = Color.lerp(
          colors[r % colors.length],
          Palette.rockShade,
          chance(wobble),
        )!;
        quad([at(r, s), at(r, s + 1), at(r + 1, s + 1), at(r + 1, s)], color);
      }
    }
    final top = Vector3(x, rings[last * 2], z);
    for (var s = 0; s < sides; s += 2) {
      final end = math.min(s + 2, sides);
      quad([top, at(last, s), at(last, s + 1), at(last, end)], colors.last);
    }
  }

  /// The rock of one piece of canyon, on both sides of the track.
  void canyon(int index) {
    _ground();
    for (final side in const [-1.0, 1.0]) {
      double x(double near, double far) => side * between(near, far);
      // The wall toward the sun is lower and stands in separate towers. The
      // sun clears its rim and shines through in bars.
      final towers = side > 0 ? 1 : 2;
      final rise = side > 0 ? 0.68 : 1.0;
      void mesas(int count, double near, double radius, double height) =>
          scatter(count, (z) {
            final size = between(0.8, 1.25);
            mesa(x(near, near * 1.3), z, radius * size, height * size);
          });
      mesas(towers, 13.5, 4.2, 10 * rise);
      mesas(2, 27, 9, 21 * rise);
      mesas(1, 56, 18, 34 * rise);
      scatter(3 - towers, (z) => hoodoo(x(7.4, 9.5), z));
      scatter(2, (z) => cactus(x(5.8, 10.8), z));
    }
    // One arch spans the track in every lap of the ring, and others lean in
    // from the side.
    if (index == 5) arch(0, -24, 8.2, 10.5);
    if (index.isOdd && index != 5) arch(-11, -30, 4, 7);
  }

  /// The boulders, bushes and edge stones that a plain canyon goes without.
  void litter() {
    for (final side in const [-1.0, 1.0]) {
      double x(double near, double far) => side * between(near, far);
      scatter(5, (z) {
        lump(x(6, 12), z, between(0.4, 1.4), Palette.boulder);
        lump(x(5, 11), z, between(0.25, 0.5), Palette.bush);
      });
      scatter(9, (z) {
        lump(x(4.2, 4.8), z, between(0.1, 0.26), Palette.boulder);
      });
    }
  }

  /// Three bands of mesas for the runner to never reach, each deeper in the
  /// haze.
  void horizon() {
    const bands = [(-400.0, 46.0, 9), (-560.0, 74.0, 11), (-790.0, 120.0, 13)];
    for (final (z, tallest, count) in bands) {
      for (var i = 0; i < count; i++) {
        final x = z * ((i + between(0.2, 0.8)) / count - 0.5) * 2.2;
        // The gap in the middle is where the sun goes down.
        if (x.abs() < -z * 0.06) continue;
        final height = tallest * between(0.6, 1.1);
        mesa(x, z, height * between(0.5, 1), height);
      }
    }
  }

  // The track is one flat strip whose lanes are only a change of tone, worn
  // pale where feet go. The desert beside it is faceted and climbs away.
  void _ground() {
    const edge = 4.1;
    final dice = math.Random(_random.nextInt(1 << 20));
    const half = SundownRun.laneWidth / 2;
    const worn = Palette.sandWorn, rim = Palette.sandEdge, sand = Palette.sand;
    const tones = [rim, rim, worn, sand, worn, sand, worn, rim, rim];
    double x(int i) =>
        (i - 4).clamp(-3, 3) * half +
        (i % 8 == 0 ? (i - 4) / 4 * (edge - 3 * half) : 0);
    for (var i = 0; i < 8; i++) {
      const far = -World._pieceLength;
      final near = [Vector3(x(i), 0, 0), Vector3(x(i + 1), 0, 0)];
      final away = [Vector3(x(i + 1), 0, far), Vector3(x(i), 0, far)];
      quad(near + away, tones[i], tones[i + 1]);
    }

    // The print keeps the desert level near the track, where shadows are drawn.
    final foot = fine ? edge : 11.0;
    final rows = fine ? 8 : 3;
    final columns = fine
        ? const [edge, 6.5, 10.0, 16.0, 26.0, 45.0, 130.0]
        : const [edge, 11.0, 26.0, 130.0];
    for (final side in const [-1.0, 1.0]) {
      // The rows shared with the next piece stay even, so any two pieces meet
      // without a crack.
      final points = [
        for (final x in columns)
          [
            for (var r = 0; r <= rows; r++)
              Vector3(
                side * x,
                math.pow(math.max(0, x - foot), 1.35) * 0.028 +
                    (x <= foot || r % rows == 0 ? 0 : dice.nextDouble() * 0.35),
                -r * World._pieceLength / rows,
              ),
          ],
      ];
      for (var c = 0; c + 1 < columns.length; c++) {
        final left = points[side > 0 ? c : c + 1];
        final right = points[side > 0 ? c + 1 : c];
        for (var r = 0; r < rows; r++) {
          final shade = dice.nextDouble() * 0.5 + (c == 0 ? 0 : 0.3);
          final tone = Color.lerp(Palette.desert, Palette.desertDark, shade)!;
          quad([left[r], right[r], right[r + 1], left[r + 1]], tone);
        }
      }
    }
  }

  /// Spreads [count] things along a piece of canyon, each in its own stretch.
  void scatter(int count, void Function(double z) place) {
    for (var i = 0; i < count; i++) {
      place(-(i + between(0.1, 0.9)) * World._pieceLength / count);
    }
  }

  /// A flat-topped rock that steps in as it rises, in thin bands of color
  /// like a real canyon.
  void mesa(double x, double z, double radius, double height) {
    final dice = math.Random(_random.nextInt(1 << 20));
    double any(double low, double high) => _mix(low, high, dice.nextDouble());
    final rings = [-2.0, 1.5, height * 0.14, 1.08];
    var scale = 0.98;
    var level = 0.14;
    while (level < 1) {
      final top = math.min(1.0, level + any(0.16, 0.34) * (fine ? 1 : 1.7));
      // Each cliff holds three layers, a thick one between two thin ones.
      final split = any(0.15, 0.4);
      final layers = fine ? [0.0, split, split + 0.42, 1.0] : [0.0, 1.0];
      for (final t in layers) {
        rings.addAll([height * _mix(level, top, t), scale - 0.03 * t]);
      }
      level = top;
      scale -= any(0.04, 0.13);
    }
    final wide = radius * between(0.85, 1.15);
    final long = radius * between(0.95, 1.55);
    stack(x, z, wide, long, rings, Palette.strata, sides: 8);
  }

  /// A thin tower with a heavier cap, or a boulder balanced on its point.
  void hoodoo(double x, double z) {
    final balanced = between(0, 1) < 0.4;
    final h = between(3.2, 6.2);
    final radius = between(0.7, 1.2);
    final base = fine ? [h * 0.12, 1.1] : <double>[];
    final foot = [-0.5, 1.5, ...base, h * 0.2, 0.9];
    final neck = [h * 0.55, 0.62, h * 0.74, balanced ? 0.3 : 0.55];
    final cap = balanced
        ? [h * 0.76, 0.35, h * 0.86, 1.35, h * 1.05, 1.5, h * 1.22, 0.9]
        : [h * 0.76, 0.95, h * 0.84, 1.04, h * 0.92, 1.0, h, 0.6];
    stack(x, z, radius, radius, foot + neck + cap, Palette.strata);
  }

  /// A natural arch [radius] wide and [height] tall, open along the track.
  void arch(double x, double z, double radius, double height) {
    final parts = fine ? 9 : 6;
    final dice = math.Random(_random.nextInt(1 << 20));
    double between(double a, double b) => _mix(a, b, dice.nextDouble());
    // Cross-sections around the arch, each four corners of rough stone.
    List<Vector3> rib(int i) {
      final angle = i / parts * math.pi;
      final thick = between(1.5, 2.3) + math.sin(angle) * 0.4;
      final deep = between(1.4, 2.2);
      return [
        for (final (out, depth) in [(0, 1), (1, 1), (1, -1), (0, -1)])
          Vector3(
            x + math.cos(angle) * (radius + out * thick),
            math.sin(angle) * (height + out * thick) - 0.4,
            z + depth * deep,
          ),
      ];
    }

    casts.add((
      x: x,
      z: z,
      steps: parts,
      edge: (t, second) {
        final out = second ? 1.9 : 0;
        final angle = t * math.pi;
        final high = math.sin(angle) * (height + out);
        return Vector2(math.cos(angle) * (radius + out), high);
      },
    ));
    var last = rib(0);
    for (var i = 1; i <= parts; i++) {
      final color = Palette.strata[i % Palette.strata.length];
      final here = rib(i);
      for (var a = 0; a < 4; a++) {
        final b = (a + 1) % 4;
        final shade = Color.lerp(color, Palette.rockShade, between(0, 0.25))!;
        quad([last[a], last[b], here[b], here[a]], shade);
      }
      last = here;
    }
  }

  /// A boulder or a round bush.
  void lump(double x, double z, double size, List<Color> colors) {
    final rings = [-0.2, 1.0, size * 0.45, 1.0, size * 0.9, 0.5];
    stack(x, z, size, size * 0.85, rings, colors);
  }

  void cactus(double x, double z) {
    final height = between(1.8, 3.2);
    void limb(double x, double wide, double from, double to) {
      final rings = [from, 0.9, to - 0.1, 1.0, to, 0.5];
      stack(x, z, wide, 0.15, rings, Palette.cactus, wobble: 0.1);
    }

    limb(x, 0.22, -0.3, height);
    for (final side in const [-0.5, 0.5]) {
      final elbow = height * between(0.35, 0.55);
      limb(x + side * 0.65, 0.36, elbow, elbow + 0.28);
      limb(x + side, 0.15, elbow + 0.05, elbow + 0.9);
    }
  }

  MeshGeometry build() => MeshGeometry.fromArrays(
    positions: Float32List.fromList(_positions),
    normals: Float32List.fromList(_normals),
    colors: Float32List.fromList(_colors),
    indices: _indices,
  );
}
