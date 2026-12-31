import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'game.dart';

/// Every color in the game, kept together so the look stays one look.
abstract final class Palette {
  static const skyTop = Color(0xFF2B66B4);
  static const horizon = Color(0xFFFFBC78);
  static const bounce = Color(0xFFB9714E);
  static const haze = Color(0xFFF3A87C);
  static const sun = Color(0xFFFFCB80);
  static const sand = Color(0xFFE0C492);
  static const sandWorn = Color(0xFFF0DBAE);
  static const sandEdge = Color(0xFFDABA86);
  static const desert = Color(0xFFD08E5E);
  static const desertDark = Color(0xFFBC7348);
  static const rockRed = Color(0xFFB5492E);
  static const rockRust = Color(0xFFCB6237);
  static const rockOchre = Color(0xFFDD8A4B);
  static const rockShade = Color(0xFF6B2A1E);
  static const strata = [rockRust, rockRed, rockOchre, rockRed, rockRust];
  static const obstacle = [Color(0xFF643447), Color(0xFF86434A)];
  static const cactus = [Color(0xFF5F7A4C)];
  static const bush = [Color(0xFFA98A4C)];
  static const boulder = [rockRust, rockOchre];
  static const cloak = Color(0xFF19C2C4);
  static const scarf = Color(0xFFE9FBF4);
  static const legs = Color(0xFF1C3A5E);
  static const shard = Color(0xFFFFCB3D);
}

/// Draws a [SundownRun]. The runner heads down -Z and the camera follows, so
/// a distance along the track is a negative z.
class World {
  World(this.run);

  static const double _pieceLength = 48;
  static const int _pieceCount = 8;

  /// Toward the sun, which sits low and a little to the right of the track.
  /// That throws the shadows of the right wall across the lanes.
  static final Vector3 _toSun = Vector3(0.28, 0.21, -0.94).normalized();

  final SundownRun run;
  final Scene scene = Scene();
  final PerspectiveCamera camera = PerspectiveCamera(fovFar: 1200);

  /// Width over height of the view. A tall view moves the camera back.
  double aspect = 1.6;

  late final List<Node> _canyon;
  late final Map<ObstacleKind, _Pool> _obstacles;
  late final _Pool _shards;
  late final _RunnerFigure _runner;
  final CameraShake _shake = CameraShake(decayRate: 1.5, frequency: 16);
  final Matrix4 _scratch = Matrix4.identity();
  double _time = 0;
  double _follow = 0;
  double _settle = 0;

  Future<void> load() async {
    await Scene.initializeStaticResources();
    _buildLook();
    _buildCanyon();
    _buildPools();
    _runner = _RunnerFigure();
    scene.add(_runner.node);
    update(0);
  }

  // One sun, one sky, and a few post effects tuned together.
  void _buildLook() {
    GradientSkySource sky(Vector3 top, Color horizon, Vector3 sun) =>
        GradientSkySource(
          zenithColor: top,
          horizonColor: horizon.toLinearRgb(),
          groundColor: Palette.bounce.toLinearRgb(),
          sunDirection: _toSun,
          sunColor: sun,
          sunSharpness: 1100,
        );
    final top = Palette.skyTop.toLinearRgb();
    scene.directionalLight = DirectionalLight(
      direction: -_toSun,
      color: Palette.sun.toLinearRgb(),
      intensity: 9.5,
      castsShadow: true,
      // Low light stretches each shadow texel along the ground. The first
      // cascade stops just past the runner, and wide edges hide what is left.
      shadowMaxDistance: 80,
      shadowCascadeCount: 3,
      firstCascadeFarBound: 13,
      cascadeOverlap: 0.15,
      shadowMapResolution: 1536,
      shadowFilter: DirectionalShadowFilter.pcss,
      shadowSoftness: 0.12,
      angularRadius: 0.03,
      // A sun this low grazes every surface, which needs extra bias.
      shadowNormalBias: 0.09,
    );
    // The settings replace the whole look, sky included, so the sky is set
    // here and not on the scene.
    scene.environmentSettings = EnvironmentSettings(
      skybox: Skybox(sky(top, Palette.horizon, Vector3(6.5, 3.6, 1.5))),
      // The light baked from the sky leaves out the sun, which the directional
      // light brings, and leans on the blue overhead to keep shade cool.
      environment: EnvironmentMap.fromSky(
        sky(
          top * 1.3,
          Color.lerp(Palette.horizon, Palette.skyTop, 0.28)!,
          Vector3.zero(),
        ),
      ),
      ambientOcclusionEnabled: true,
      ambientOcclusionHalfResolution: true,
      ambientOcclusionRadius: 0.6,
      ambientOcclusionIntensity: 0.8,
      bloomEnabled: true,
      bloomThreshold: 1.1,
      bloomIntensity: 0.16,
      fogEnabled: true,
      fogColor: Palette.haze.toLinearRgb(),
      fogDensity: 0.006,
      fogStart: 25,
      colorGradingEnabled: true,
      contrast: 1.04,
      saturation: 1.02,
      vignetteEnabled: true,
      vignetteIntensity: 0.25,
    );
  }

  // The canyon is a ring of merged meshes. A piece that falls behind the
  // camera moves to the front, so the track never ends and nothing is built
  // during play.
  void _buildCanyon() {
    final rock = _matte();
    _canyon = [
      for (var i = 0; i < _pieceCount; i++)
        Node(name: 'Canyon', mesh: Mesh(_canyonPiece(40 + i), rock)),
    ];
    scene.addAll(_canyon);
  }

  static MeshGeometry _canyonPiece(int seed) {
    final sketch = _Sketch(seed);
    final between = sketch.between;
    _addGround(sketch);
    // Spreads [count] things along the piece, each in its own stretch of it.
    void scatter(int count, void Function(double z) place) {
      for (var i = 0; i < count; i++) {
        place(-(i + between(0.1, 0.9)) * _pieceLength / count);
      }
    }

    for (final side in const [-1.0, 1.0]) {
      double x(double near, double far) => side * between(near, far);
      // The wall toward the sun is lower and stands in separate towers. The
      // sun clears its rim and shines through in bars.
      final towers = side > 0 ? 1 : 2;
      final rise = side > 0 ? 0.68 : 1.0;
      void mesas(int count, double near, double radius, double height) =>
          scatter(count, (z) {
            final size = between(0.8, 1.25);
            sketch.mesa(x(near, near * 1.3), z, radius * size, height * size);
          });
      mesas(towers, 13, 4.2, 10 * rise);
      mesas(2, 27, 9, 21 * rise);
      mesas(1, 56, 18, 34 * rise);
      scatter(3 - towers, (z) => sketch.hoodoo(x(7, 9.5), z));
      const boulder = Palette.boulder;
      scatter(4, (z) => sketch.lump(x(6, 12), z, between(0.4, 1.5), boulder));
      scatter(4, (z) => sketch.lump(x(5, 11), z, 0.4, Palette.bush));
      scatter(2, (z) => sketch.cactus(x(5.8, 10.8), z, between(1.8, 3.2)));
      // Small stones mark the edge of the track.
      scatter(7, (z) => sketch.lump(x(4.2, 4.7), z, 0.2, boulder));
    }
    return sketch.build();
  }

  // The track is one flat strip whose lanes are only a change of tone, worn
  // pale where feet go. The desert beside it is faceted and climbs away.
  static void _addGround(_Sketch sketch) {
    const edge = 4.1;
    const half = SundownRun.laneWidth / 2;
    const strips = [
      (-edge, Palette.sandEdge),
      (-3 * half, Palette.sandEdge),
      (-2 * half, Palette.sandWorn),
      (-half, Palette.sand),
      (0.0, Palette.sandWorn),
      (half, Palette.sand),
      (2 * half, Palette.sandWorn),
      (3 * half, Palette.sandEdge),
      (edge, Palette.sandEdge),
    ];
    for (var i = 1; i < strips.length; i++) {
      final (left, leftTone) = strips[i - 1];
      final (right, rightTone) = strips[i];
      sketch.quad(
        [
          Vector3(left, 0, 0),
          Vector3(right, 0, 0),
          Vector3(right, 0, -_pieceLength),
          Vector3(left, 0, -_pieceLength),
        ],
        leftTone,
        rightTone,
      );
    }

    const rows = 8;
    const columns = [edge, 6.5, 10.0, 16.0, 26.0, 45.0, 130.0];
    for (final side in const [-1.0, 1.0]) {
      // The rows shared with the next piece stay even, so any two pieces meet
      // without a crack.
      final points = [
        for (final x in columns)
          [
            for (var r = 0; r <= rows; r++)
              Vector3(
                side * x,
                math.pow(x - edge, 1.35) * 0.028 +
                    (x == edge || r % rows == 0 ? 0 : sketch.between(0, 0.35)),
                -r * _pieceLength / rows,
              ),
          ],
      ];
      for (var c = 0; c + 1 < columns.length; c++) {
        final left = points[side > 0 ? c : c + 1];
        final right = points[side > 0 ? c + 1 : c];
        for (var r = 0; r < rows; r++) {
          final shade = sketch.between(0, 0.5) + (c == 0 ? 0 : 0.3);
          final tone = Color.lerp(Palette.desert, Palette.desertDark, shade)!;
          sketch.quad([left[r], right[r], right[r + 1], left[r + 1]], tone);
        }
      }
    }
  }

  void _buildPools() {
    final rock = _matte();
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
    _obstacles = {
      for (final MapEntry(:key, :value) in sketches.entries)
        key: _Pool(scene, key.name, value.build(), rock, 26),
    };
    const white = [Color(0xFFFFFFFF)];
    final shard = _Sketch(1)..stack(0, 0, 0.2, 0.2, gem, white, wobble: 0);
    // Far past 1 in linear light, so the bloom catches it.
    final glow = _matte(Palette.shard)
      ..emissiveFactor = Palette.shard.toLinearRgba() * 4.5;
    _shards = _Pool(scene, 'Shards', shard.build(), glow, 150)
      ..node.shadowCastingMode = ShadowCastingMode.off;
  }

  /// Places everything for this frame. [deltaSeconds] is real time, which
  /// the run may slow down.
  void update(double deltaSeconds) {
    final dt = deltaSeconds * run.timeScale;
    final z = -run.viewDistance;
    _time += dt;
    final first = ((-z - 14) / _pieceLength).floor();
    for (var i = first; i < first + _pieceCount; i++) {
      final piece = _canyon[i % _pieceCount];
      final at = -i * _pieceLength;
      if (piece.position.z != at) piece.position = Vector3(0, 0, at);
    }
    _placeObstacles(z);
    _placeShards(z);
    _runner.pose(run, z, dt);
    _placeCamera(dt, z);
  }

  void _placeObstacles(double z) {
    for (final obstacle in run.obstacles) {
      // A passed rock sinks away before it can fill the view. Turning every
      // other one around hides that each kind is one mesh.
      final sunk = (-z - obstacle.at - 0.4).clamp(0.0, 1.0) * 3.5;
      _scratch
        ..setIdentity()
        ..setTranslationRaw(obstacle.x, -sunk, -obstacle.at)
        ..rotateY(obstacle.at.floor().isEven ? math.pi : 0);
      _obstacles[obstacle.kind]!.add(_scratch);
    }
    for (final pool in _obstacles.values) {
      pool.finish(z);
    }
  }

  void _placeShards(double z) {
    void add(double x, double y, double z, double turn, double size) =>
        _shards.add(
          _scratch
            ..setIdentity()
            ..setTranslationRaw(x, y, z)
            ..rotateY(turn)
            ..scaleByDouble(size, size, size, 1),
        );

    for (final shard in run.track) {
      final at = shard.position;
      final wave = _time * 2.6 - at.z * 0.35;
      if (!shard.taken) {
        final size = (at.z + z + 2.5).clamp(0.0, 1.0);
        add(at.x, at.y + math.sin(wave) * 0.07, -at.z, wave, size);
        continue;
      }
      // A taken shard bursts into small ones, carried along with the runner
      // or the pop would be left behind.
      final t = (run.time - shard.takenAt) / 0.4;
      if (t >= 1) continue;
      final spread = 1.1 * t * (2 - t);
      for (var i = 0; i < 7; i++) {
        final angle = i / 7 * 2 * math.pi + at.z;
        final x = at.x + math.cos(angle) * spread;
        final y = at.y + math.sin(angle) * spread + 0.3 * t;
        add(x, y, z - 0.2, wave, 0.55 * (1 - t * t));
      }
    }
    _shards.finish(z);
  }

  // The camera sits low beside the runner on the title and swings up behind
  // when the run begins. Tall screens stand farther back and look down more,
  // which keeps all three lanes in view.
  void _placeCamera(double dt, double z) {
    final over = run.phase == Phase.over;
    if (over && _settle == 0) _shake.addTrauma(1);
    final goal = run.phase == Phase.title ? 0.0 : 1.0;
    _follow += (goal - _follow) * (1 - math.exp(-3.2 * dt));
    _settle = over ? _settle + (1 - _settle) * (1 - math.exp(-1.6 * dt)) : 0;

    final t = _follow * _follow * (3 - 2 * _follow);
    final tall = ((1.25 - aspect) / 0.75).clamp(0.0, 1.0);
    // Blends from the title to play, each with a wide and a tall value.
    double mix(double a, double tallA, double b, double tallB) =>
        (a + (tallA - a) * tall) * (1 - t) + (b + (tallB - b) * tall) * t;

    final shake = _shake.update(dt);
    final turn = shake.rotationEuler;
    // On a tall screen it turns a little, which keeps the sun in view.
    final x = run.x;
    final eye = Vector3(
      mix(-1.5, -1.5, x * 0.6, x * 0.6 - 0.8),
      mix(1.5, 1.9, 3.3, 4.7),
      mix(4.8, 7.4, 5.9, 7.9),
    );
    final aim = Vector3(
      mix(0.7, 0.7, x * 0.72, x * 0.72 + 0.6) + turn.y * 14,
      mix(1.9, 2.4, 1.2, 1.4) + turn.x * 14,
      -7,
    );
    // After a crash it rises to look down on the fallen runner, with little
    // but sand behind the score.
    Vector3.mix(eye, Vector3(x - 1.6, 6.5 + tall, 4.5 + tall), _settle, eye);
    Vector3.mix(aim, Vector3(x + 0.2, 0, -2.3), _settle, aim);
    eye.z += z;
    aim.z += z;
    final fov = mix(50, 64, 50, 64) + 11 * run.difficulty * t;
    camera
      ..position = eye + shake.translation
      ..target = aim + shake.translation
      ..up = Vector3(turn.z - run.sideSpeed * 0.0025, 1, 0)
      ..fovRadiansY = fov * degrees2Radians;
  }
}

/// A matte surface, tinted by [color] and by the colors in the mesh. The
/// metallic factor defaults to 1, which would make rock look like dull metal.
PhysicallyBasedMaterial _matte([Color color = const Color(0xFFFFFFFF)]) =>
    PhysicallyBasedMaterial()
      ..setBaseColor(color.toRgba())
      ..metallicFactor = 0
      ..roughnessFactor = 0.95;

Quaternion _turn(double x, double y, double z, double angle) =>
    Quaternion.axisAngle(Vector3(x, y, z), angle);

/// The figure on the track, a hooded cloak, two legs and a long scarf.
class _RunnerFigure {
  _RunnerFigure() {
    // Each profile lists a radius and a height in turn, going up.
    Mesh lathe(List<double> profile) => Mesh(
      LatheGeometry([
        for (var i = 0; i < profile.length; i += 2)
          Vector2(profile[i], profile[i + 1]),
      ]),
      _matte(Palette.cloak),
    );
    final cloak = lathe(const [
      0, 0.42, 0.27, 0.4, 0.33, 0.44, 0.3, 0.68, //
      0.23, 0.92, 0.12, 1.06, 0, 1.1,
    ]);
    final hood = lathe(const [
      0, -0.21, 0.12, -0.18, 0.2, -0.08, 0.22, 0.03, //
      0.19, 0.14, 0.1, 0.23, 0.04, 0.29, 0, 0.31,
    ]);
    final collar = TorusGeometry(radius: 0.13, tubeRadius: 0.065);
    final leg = Mesh(
      CapsuleGeometry(radius: 0.075, height: 0.3, radialSegments: 12),
      _matte(Palette.legs),
    );
    for (final (i, hip) in _hips.indexed) {
      hip
        ..position = Vector3(i == 0 ? -0.12 : 0.12, 0.45, 0)
        ..add(Node(mesh: leg)..position = Vector3(0, -0.2, 0));
    }
    _body.addAll([
      ..._hips,
      _scarf.node,
      Node(name: 'Cloak', mesh: cloak),
      // The peak of the hood tips back.
      Node(name: 'Hood', mesh: hood)
        ..position = Vector3(0, 1.24, 0)
        ..rotation = _turn(1, 0, 0, 0.28),
      Node(name: 'Collar', mesh: Mesh(collar, _matte(Palette.scarf)))
        ..position = Vector3(0, 1.07, 0),
    ]);
    // The body turns about its middle, so a tumble stays above the ground.
    _body.position = Vector3(0, -_middle, 0);
    node.add(_pivot..add(_body));
  }

  static const double _middle = 0.65;

  final Node node = Node(name: 'Runner');
  final Node _pivot = Node();
  final Node _body = Node();
  final List<Node> _hips = [Node(name: 'Leg'), Node(name: 'Leg')];
  final _Scarf _scarf = _Scarf();
  double _stride = 0;
  double _tuck = 0;
  double _tumble = 0;

  void pose(SundownRun run, double z, double dt) {
    final running = run.phase == Phase.playing;
    final tuck = running && !run.grounded ? 1 : 0;
    _tuck += (tuck - _tuck) * (1 - math.exp(-14 * dt));
    _tumble = run.phase == Phase.over ? math.min(1, _tumble + dt * 1.9) : 0;
    _stride += dt * (running ? 7 + run.speed * 0.42 : 2);

    final bob = math.sin(_stride).abs() * (1 - _tuck) * (running ? 0.09 : 0.01);
    node.position = Vector3(run.x, run.height + bob, z);

    // The crash sends it head over heels and leaves it lying on its side.
    final fall = _tumble * (2 - _tumble);
    final pitch = running ? -0.16 - 0.3 * _tuck : fall * 2 * math.pi;
    final lean = -run.sideSpeed * 0.026 + fall * math.pi * 0.46;
    _pivot
      ..position = Vector3(0, _middle - 0.3 * _tumble, 0)
      ..rotation = _turn(0, 0, 1, lean) * _turn(1, 0, 0, pitch);
    // Landing squashes the body a little and rising stretches it.
    final stretch = (run.climb * 0.012).clamp(-0.08, 0.1);
    _body.scale = Vector3(1 - stretch, 1 + stretch, 1 - stretch);

    for (final (i, hip) in _hips.indexed) {
      final swing = math.sin(_stride + i * math.pi) * 0.95;
      final tucked = i == 0 ? 1.15 : -0.5;
      final angle = swing + (tucked - swing) * _tuck;
      hip.rotation = _turn(1, 0, 0, running ? angle : 0);
    }
    _scarf.stream(run, dt);
  }
}

/// A strip of cloth that streams from the neck. Its points are rewritten in
/// place each frame.
class _Scarf {
  _Scarf() {
    _geometry = MeshGeometry.fromArrays(
      positions: _points,
      normals: _normals,
      indices: [
        for (var i = 0; i < _joints; i++)
          for (final corner in const [0, 2, 1, 1, 2, 3]) i * 2 + corner,
      ],
      storage: GeometryStorage.updatable,
    );
    node
      ..position = Vector3(0, 1.08, 0.19)
      ..frustumCulled = false
      ..mesh = Mesh(_geometry, _matte(Palette.scarf)..doubleSided = true);
  }

  static const int _joints = 11;

  final Node node = Node(name: 'Scarf');
  late final MeshGeometry _geometry;
  final Float32List _points = Float32List((_joints + 1) * 6);
  final Float32List _normals = Float32List((_joints + 1) * 6);
  double _phase = 0;

  void stream(SundownRun run, double dt) {
    final running = run.phase == Phase.playing;
    final wind = running ? 1.0 : 0.3;
    _phase += dt * (running ? 13 : 3);
    for (var i = 0; i <= _joints; i++) {
      final t = i / _joints;
      final drift =
          math.sin(_phase * 0.6 - t * 4) * 0.1 - run.sideSpeed * t / 12;
      final drop = 0.75 - 0.33 * wind + run.climb * 0.02;
      final ripple = math.sin(_phase - t * 6.5) * 0.13;
      final slope = math.cos(_phase - t * 6.5) * 0.7 * t;
      final normal = Vector3(0, 1, slope)..normalize();
      for (var side = 0; side < 2; side++) {
        final at = (i * 2 + side) * 3;
        _points[at] = drift * t + (side - 0.5) * (0.3 - 0.08 * t);
        _points[at + 1] = (ripple - drop) * t;
        _points[at + 2] = (0.15 + 1.35 * wind) * t;
        normal.copyIntoArray(_normals, at);
      }
    }
    _geometry
      ..updatePositions(_points)
      ..updateNormals(_normals);
  }
}

/// A fixed number of copies of one mesh in a single draw. Each frame adds the
/// copies in use and shrinks the rest away.
class _Pool {
  _Pool(
    Scene scene,
    String name,
    Geometry geometry,
    Material material,
    this.capacity,
  ) : node = Node(name: name),
      _mesh = InstancedMesh(geometry: geometry, material: material) {
    for (var i = 0; i < capacity; i++) {
      _mesh.addInstance(_parked);
    }
    scene.add(node..addComponent(InstancedMeshComponent(_mesh)));
  }

  final Node node;
  final int capacity;
  final InstancedMesh _mesh;
  final Matrix4 _parked = Matrix4.zero()..setEntry(3, 3, 1);
  int _used = 0;

  void add(Matrix4 transform) {
    if (_used < capacity) _mesh.setInstanceTransform(_used++, transform);
  }

  /// Parks the unused copies near [z], so they do not stretch the bounds.
  void finish(double z) {
    _parked.setTranslationRaw(0, 0, z);
    for (var i = _used; i < capacity; i++) {
      _mesh.setInstanceTransform(i, _parked);
    }
    _used = 0;
  }
}

/// Collects flat-shaded faces into one mesh with a color per corner. The seed
/// decides the shape of every rock it draws.
class _Sketch {
  _Sketch(int seed) : _random = math.Random(seed);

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
    final start = between(0, 2 * math.pi);
    final outline = [
      for (var i = 0; i < sides; i++)
        Vector2(
          start + (i + between(0, wobble)) / sides * 2 * math.pi,
          1 - between(0, wobble),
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
    for (var r = 0; r < last; r++) {
      for (var s = 0; s < sides; s++) {
        // No two facets quite match, which reads as rough stone.
        final color = Color.lerp(
          colors[r % colors.length],
          Palette.rockShade,
          between(0, wobble),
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

  /// A flat-topped rock that steps in as it rises, banded like a real canyon.
  void mesa(double x, double z, double radius, double height) {
    final rings = [-2.0, 1.5, height * 0.16, 1.08];
    var scale = 0.98;
    var level = 0.16;
    while (level < 1) {
      rings.addAll([height * level + 0.01, scale]);
      level = math.min(1, level + between(0.13, 0.33));
      rings.addAll([height * level, scale - 0.03]);
      scale -= between(0.05, 0.15);
    }
    final wide = radius * between(0.85, 1.15);
    final long = radius * between(0.95, 1.55);
    stack(x, z, wide, long, rings, Palette.strata, sides: 8);
  }

  /// A thin tower with a heavier cap.
  void hoodoo(double x, double z) {
    final h = between(3.2, 6.2);
    final radius = between(0.7, 1.2);
    final neck = [-0.5, 1.5, h * 0.2, 0.9, h * 0.55, 0.66, h * 0.74, 0.55];
    final cap = [h * 0.76, 0.95, h * 0.92, 1.0, h, 0.6];
    stack(x, z, radius, radius, neck + cap, Palette.strata);
  }

  /// A boulder or a round bush.
  void lump(double x, double z, double size, List<Color> colors) {
    final rings = [-0.2, 1.0, size * 0.45, 1.0, size * 0.9, 0.5];
    stack(x, z, size, size * 0.85, rings, colors);
  }

  void cactus(double x, double z, double height) {
    void limb(double x, double wide, double from, double to) => stack(
      x,
      z,
      wide,
      0.15,
      [from, 0.9, to - 0.1, 1, to, 0.5],
      Palette.cactus,
      wobble: 0.1,
    );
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
