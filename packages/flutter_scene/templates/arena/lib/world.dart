import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Color;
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
}

/// Colors of the small lights, linear and above 1 so that bloom catches them.
abstract final class Glow {
  static final lantern = Vector3(7, 3.4, 1);
  static final bolt = Vector3(7, 2.9, 0.6);
  static final spark = Vector3(4.4, 1.2, 0.16);
  static final ember = Vector3(2.6, 0.46, 0.04);
  static final warmEyes = Vector3(3.2, 1.7, 0.6);
  static final coldEyes = Vector3(0.9, 3, 4.4);
}

/// Builds the scene and mirrors the game into it every frame.
class World {
  World(this.game);

  final Game game;
  final Scene scene = Scene();

  /// Width over height of the view, which decides how far back the camera is.
  double aspect = 1.6;

  static const double _startReach = 5;
  static final Vector3 _lanternAt = Vector3(0.36, 1.72, 0.42);

  final Node _camera = Node(name: 'Camera');
  final Node _keeper = Node(name: 'Keeper');
  final Node _pulse = Node(name: 'Pulse');
  late final _Swarm _shades;
  late final _Swarm _glows;
  final List<_Spark> _sparks = List.generate(140, (_) => _Spark());
  final math.Random _random = math.Random();
  final CameraShake _shake = CameraShake(
    decayRate: 1.5,
    frequency: 14,
    maxTranslation: Vector3(0.5, 0.5, 0.2),
    maxRotation: Vector3(0.012, 0.012, 0.018),
  );
  final UnlitMaterial _pulseMaterial = UnlitMaterial()
    ..alphaMode = AlphaMode.blend
    ..blending = MaterialBlending.additive;

  // The only shadow caster, since a point light draws six shadow maps. Its
  // falloff is gentler than nature, so it reaches the standing stones without
  // blowing out the ground at the keeper's feet.
  final PointLight _light = PointLight(
    color: Palette.amber.toLinearRgb(),
    falloffExponent: 1.35,
    radius: 1.1,
    castsShadow: true,
    shadowSoftness: 1.6,
    shadowNormalBias: 0.05,
  );

  final Vector3 _focus = Vector3.zero();
  double _clock = 0;
  double _stride = 0;
  double _yaw = 0.5;
  double _reach = _startReach;
  double _life = 1;
  double _flare = 0;
  double _pulseAge = 10;
  double _pulseSize = 5;
  int _nextSpark = 0;

  Future<void> load() async {
    await Scene.initializeStaticResources();
    _buildLook();
    _buildClearing();
    _buildKeeper();
    final shade = _turned(const [
      (0.4, 0.02), (0.39, 0.16), (0.36, 0.42), (0.33, 0.68), //
      (0.27, 0.9), (0.17, 1.06), (0.05, 1.14),
    ], fold: 0.035);
    _shades = _Swarm(shade, _matte(Palette.shade), Game.maxShades + 12);
    // Eyes, bolts, embers and sparks differ only in size and color, so all
    // of them share a single draw.
    final dot = SphereGeometry(radius: 1, segments: 12, rings: 8);
    _glows = _Swarm(dot, UnlitMaterial(), 520);
    _glows.node.shadowCastingMode = ShadowCastingMode.off;
    scene.addAll([_shades.node, _glows.node]);
    game.onEvent = _onEvent;
    update(0);
  }

  // The night sky is only a dim, cool fill. The lantern does the rest.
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
      bloomIntensity: 0.2,
      fogEnabled: true,
      fogMode: FogMode.linear,
      fogColor: Palette.haze.toLinearRgb(),
      vignetteEnabled: true,
      vignetteIntensity: 0.6,
      vignetteRadius: 0.8,
      vignetteSmoothness: 0.7,
    );
    final projection = PerspectiveProjection(fovRadiansY: 38 * degrees2Radians);
    _camera.addComponent(
      CameraComponent(activateOnMount: true, projection: projection),
    );
    scene.add(_camera);
  }

  void _buildClearing() {
    final random = math.Random(11);
    final (color, normal) = _stoneTextures(random);
    final stone = _matte(null)
      ..baseColorTexture = color
      ..normalTexture = normal
      ..normalScale = 0.75
      ..roughnessFactor = 0.74;
    final earth = DiscGeometry(radius: 60, segments: 48);
    final branch = CylinderGeometry(
      bottomRadius: 0.1,
      topRadius: 0.06,
      radialSegments: 5,
    );
    final trees = InstancedMesh(
      geometry: branch,
      material: _matte(Palette.bark),
    );
    for (final angle in const [0.62, 2.75, 3.5, 4.25, 5.35, 6.1]) {
      final size = 1.8 + random.nextDouble() * 0.6;
      final root = Matrix4.translation(_around(angle, 13.8, -0.3))
        ..scaleByDouble(size, size, size, 1);
      _growBranch(trees, random, root, 4);
    }
    scene.addAll([
      Node(name: 'Floor', mesh: Mesh(_flagstones(random), stone))
        ..shadowCastingMode = ShadowCastingMode.off,
      Node(name: 'Stones', mesh: Mesh(_standingStones(random), stone))
        ..shadowStatic = true,
      Node(name: 'Earth', mesh: Mesh(earth, _matte(Palette.earth)))
        ..position = Vector3(0, -0.16, 0)
        ..shadowCastingMode = ShadowCastingMode.off,
      Node(name: 'Trees')
        ..addComponent(InstancedMeshComponent(trees))
        ..shadowCastingMode = ShadowCastingMode.off,
    ]);
  }

  void _buildKeeper() {
    Node part(Geometry shape, Color color) {
      final node = Node(mesh: Mesh(shape, _matte(color)));
      _keeper.add(node);
      return node;
    }

    part(
      _turned(const [
        (0.42, 0.04), (0.43, 0.1), (0.35, 0.3), (0.26, 0.52), (0.19, 0.72), //
      ], fold: 0.035),
      Palette.cloak,
    );
    part(
      _turned(const [
        (0.31, 0.58), (0.31, 0.62), (0.25, 0.74), (0.16, 0.85), //
      ], fold: 0.03),
      Palette.scarf,
    );
    part(
      _turned(const [
        (0.17, 0.8), (0.235, 0.88), (0.245, 0.98), (0.2, 1.1), //
        (0.12, 1.24), (0.05, 1.36), (0.015, 1.42),
      ], droop: 0.22),
      Palette.cloak,
    );
    final face = SphereGeometry(radius: 0.165, segments: 16, rings: 8);
    part(face, Palette.shade).position = Vector3(0, 0.97, 0.115);
    // The staff stands right beside the light, so it casts nothing.
    final crook = CatmullRomPath([
      Vector3(0.36, 0.04, 0.1),
      Vector3(0.36, 1.82, 0.14),
      Vector3(0.36, 2.04, 0.28),
      _lanternAt + Vector3(0, 0.24, 0),
    ]);
    part(
      TubeGeometry(crook, radius: 0.026, radialSegments: 6, stations: 20),
      Palette.bark,
    ).shadowCastingMode = ShadowCastingMode.off;
    _pulse
      ..mesh = Mesh(
        TorusGeometry(radius: 1, tubeRadius: 0.0055, radialSegments: 72),
        _pulseMaterial,
      )
      ..shadowCastingMode = ShadowCastingMode.off;
    final light = Node(name: 'Lantern')
      ..position = _lanternAt
      ..addComponent(PointLightComponent(_light));
    _keeper.add(light);
    scene.addAll([_keeper, _pulse]);
  }

  void _onEvent(GameEvent event, Vector2 at) {
    // How far the lantern flares, the ring spreads, the camera shakes and how
    // many sparks fly.
    final (flare, ring, shake, sparks) = switch (event) {
      GameEvent.began => (1.2, 8.0, 0.0, 0),
      GameEvent.banished => (0.0, 0.0, 0.0, 7),
      GameEvent.grew => (0.9, game.lightReach, 0.0, 0),
      GameEvent.flameLost => (1.4, 5.0, 0.7, 22),
      GameEvent.lightDied => (1.6, 5.0, 0.9, 36),
    };
    _flare = math.max(_flare, flare);
    _shake.addTrauma(shake);
    if (ring > 0) {
      _pulseAge = 0;
      _pulseSize = ring;
    }
    for (var i = 0; i < sparks; i++) {
      final spark = _sparks[_nextSpark++ % _sparks.length];
      final push = (sparks > 7 ? 4.5 : 2.4) * (0.35 + _random.nextDouble());
      spark.life = 1;
      spark.position.setValues(at.x, 0.4 + _random.nextDouble() * 0.5, at.y);
      spark.velocity.setFrom(
        _around(_random.nextDouble() * 6.3, push, 1.2 + push * 0.5),
      );
    }
  }

  /// Places everything for the current moment of the game.
  void update(double dt) {
    _clock += dt;
    final blend = game.blend;
    final x = game.keeper.xAt(blend);
    final z = game.keeper.yAt(blend);
    _shades.clear();
    _glows.clear();
    _updateLight(dt, x, z);
    _updateKeeper(dt, x, z);
    _placeShades(blend, x, z);
    _placeBolts(blend);
    _placeEmbers(blend);
    _placeSparks(dt);
    _shades.flush();
    _glows.flush();
    _updateCamera(dt, x, z);
  }

  void _updateLight(double dt, double x, double z) {
    final dying = game.phase == Phase.over;
    final target = game.phase == Phase.playing ? game.lightReach : _startReach;
    final alive = dying ? 1 - _ease(game.overTime / Game.dyingTime) : 1.0;
    _reach += (target - _reach) * _toward(3.2, dt);
    _life += (alive - _life) * _toward(6, dt);
    _flare *= math.exp(-3.4 * dt);
    final flicker =
        1 + 0.035 * math.sin(_clock * 9.1) + 0.025 * math.sin(_clock * 15.7);
    _light
      ..range = _reach * 2.8
      ..intensity =
          46 *
          math.pow(_reach / _startReach, 1.3) *
          flicker *
          _life *
          (1 + _flare * 0.6);
    scene.exposure = 0.62 + 0.38 * _life;

    _pulseAge += dt;
    final spread = 1 - math.pow(1 - math.min(1.0, _pulseAge / 0.7), 3);
    final size = 0.3 + _pulseSize * spread;
    _pulse
      ..visible = spread < 1
      ..position = Vector3(x, 0.35, z)
      ..scale = Vector3.all(size);
    _pulseMaterial.baseColorFactor = Vector4(2.4, 1, 0.25, 1.0 - spread);
  }

  void _updateKeeper(double dt, double x, double z) {
    final velocity = game.keeper.velocity;
    final pace = velocity.length / Game.keeperSpeed;
    if (pace > 0.05) {
      final turn = math.atan2(velocity.x, velocity.y) - _yaw;
      // Going through sine and cosine always turns the short way around.
      final shortest = math.atan2(math.sin(turn), math.cos(turn));
      _yaw += shortest * _toward(12, dt);
    }
    _stride += dt * 11 * pace;
    final hop = math.sin(_stride).abs() * 0.09 * pace;
    final breath = math.sin(_clock * 1.8) * 0.012;
    final body = Matrix4.translationValues(x, 0.03 + hop + breath, z)
      ..rotateY(_yaw)
      ..rotateX(0.13 * pace + 0.22 * (1 - _life))
      ..rotateZ(math.sin(_stride) * 0.05 * pace);
    _keeper.localTransform = body;
    if (_life < 0.05) return;
    final size = 0.13 * _life * (1 + _flare * 0.35);
    _glows.add(Glow.lantern)
      ..setFrom(body)
      ..translateByVector3(_lanternAt)
      ..scaleByDouble(size, size, size, 1);
    for (final side in const [-0.065, 0.065]) {
      _glows.add(Glow.warmEyes)
        ..setFrom(body)
        ..translateByDouble(side, 0.99, 0.27, 1)
        ..scaleByDouble(0.024, 0.024, 0.024, 1);
    }
  }

  void _placeShades(double blend, double keeperX, double keeperZ) {
    for (final shade in game.shades) {
      final x = shade.xAt(blend);
      final z = shade.yAt(blend);
      // Any number that differs per shade keeps a crowd out of step.
      final seed = shade.hashCode % 100;
      final sway = math.sin(_clock * 2.6 + seed);
      final arrived = _ease(shade.age / 0.7);
      // Banished shades swell for a moment, then collapse to nothing.
      final gone = 1 - shade.fade / Shade.fadeTime;
      final puff = (1 + 0.9 * gone) * (1 - gone * gone);
      final size =
          (shade.big ? 1.8 : 1.0) * arrived * puff * (1 + 0.12 * shade.hurt);
      if (size < 0.01) continue;

      // Hunting shades look where they drift, the rest watch the keeper.
      final yaw = game.phase == Phase.playing
          ? math.atan2(shade.velocity.x, shade.velocity.y)
          : math.atan2(keeperX - x, keeperZ - z);
      final heat = shade.hurt;
      final body =
          _shades.add(Vector3(1 + 7 * heat, 1 + 2.5 * heat, 1 + 0.5 * heat))
            ..translateByDouble(x, 0.05 + 0.05 * sway + 0.5 * gone, z, 1)
            ..rotateY(yaw + sway * 0.12)
            ..rotateX(0.14)
            ..rotateZ(sway * 0.09)
            ..scaleByDouble(size, size, size, 1);
      final blink = math.sin(_clock * 0.9 + seed) > 0.985 ? 0.1 : 1.0;
      for (final side in const [-0.115, 0.115]) {
        _glows.add(Glow.coldEyes, arrived * (1 - gone))
          ..setFrom(body)
          ..translateByDouble(side, 0.88, 0.25, 1)
          ..scaleByDouble(0.045, 0.06 * blink, 0.035, 1);
      }
    }
  }

  void _placeBolts(double blend) {
    for (final bolt in game.bolts) {
      // A bolt leaves the lantern and sinks to the height of a shade.
      final height = math.max(0.62, _lanternAt.y - bolt.age * 4);
      _glows.add(Glow.bolt)
        ..translateByDouble(bolt.xAt(blend), height, bolt.yAt(blend), 1)
        ..rotateY(math.atan2(bolt.velocity.x, bolt.velocity.y))
        ..scaleByDouble(0.055, 0.055, 0.42, 1);
    }
  }

  void _placeEmbers(double blend) {
    for (final ember in game.embers) {
      final bob = math.sin(_clock * 3 + ember.position.x * 5);
      final left = _ease((Game.emberLifetime - ember.age) / 4);
      // Embers go out along with the lantern, which leaves only the eyes.
      final size = 0.085 * _ease(ember.age / 0.3) * left * _life;
      if (size < 0.004) continue;
      final (x, z) = (ember.xAt(blend), ember.yAt(blend));
      _glows.add(Glow.ember, 1 + 0.25 * bob)
        ..translateByDouble(x, 0.24 + 0.05 * bob, z, 1)
        ..scaleByDouble(size, size, size, 1);
    }
  }

  void _placeSparks(double dt) {
    for (final spark in _sparks) {
      spark.life -= dt * 1.7;
      if (spark.life <= 0) continue;
      spark.velocity
        ..scale(math.exp(-2.6 * dt))
        ..y -= 3.2 * dt;
      spark.position.addScaled(spark.velocity, dt);
      spark.position.y = math.max(0.08, spark.position.y);
      final size = 0.045 * spark.life;
      _glows.add(Glow.spark)
        ..translateByVector3(spark.position)
        ..scaleByDouble(size, size, size, 1);
    }
  }

  void _updateCamera(double dt, double x, double z) {
    // Follow a little less than fully, so walking to the edge shows more of
    // the clearing than of the dark behind it.
    _focus.x += (x * 0.8 - _focus.x) * _toward(4, dt);
    _focus.z += (z * 0.8 - _focus.z) * _toward(4, dt);

    // Far enough for the height on a wide screen, and for the pool of light
    // to fit the width on a tall one.
    final wide = 17 + 0.9 * (_reach - _startReach);
    final tall = (_reach + 0.2) / math.tan(19 * degrees2Radians) / aspect;
    final distance = math.max(wide, tall);
    const tilt = 54 * degrees2Radians;
    final eye =
        _focus +
        Vector3(0, math.sin(tilt) * distance, math.cos(tilt) * distance);
    _camera.localTransform =
        Node.lookAtTransform(eye, _focus + Vector3(0, 0.2, 0)) *
        _shake.update(dt).toMatrix4();
    scene.fog
      ..start = distance + 3
      ..end = distance + 26;
  }
}

/// Eases 0 to 1 into and out of a move, and is safe outside that range.
double _ease(double t) {
  final x = t.clamp(0.0, 1.0);
  return x * x * (3 - 2 * x);
}

/// The share of the way to a target to cover in [dt], the same at any frame
/// rate.
double _toward(double rate, double dt) => 1 - math.exp(-rate * dt);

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

/// Draws a changing number of copies of one shape in a single draw. Every
/// slot is made up front, and only the ones added this frame are drawn.
class _Swarm {
  _Swarm(Geometry geometry, Material material, int capacity)
    : _mesh = InstancedMesh(geometry: geometry, material: material) {
    for (var i = 0; i < capacity; i++) {
      // Unused slots have no size, so checks over the scene skip them.
      _mesh.addInstance(Matrix4.diagonal3Values(0, 0, 0));
      _places.add(Matrix4.identity());
    }
    _mesh.drawSelector = (_) => MeshDrawSelection(instanceCount: _count);
  }

  final InstancedMesh _mesh;
  late final Node node = Node()..addComponent(InstancedMeshComponent(_mesh));
  final List<Matrix4> _places = [];
  final Vector4 _color = Vector4.all(1);
  int _count = 0;

  void clear() => _count = 0;

  /// Adds a copy and returns its transform, reset and ready to be placed.
  Matrix4 add(Vector3 color, [double brightness = 1]) {
    if (_count < _places.length) _count++;
    _color.setValues(
      color.x * brightness,
      color.y * brightness,
      color.z * brightness,
      1,
    );
    _mesh.setInstanceColor(_count - 1, _color);
    return _places[_count - 1]..setIdentity();
  }

  void flush() {
    node.visible = _count > 0;
    _mesh.updateInstanceTransforms((slots) {
      for (var i = 0; i < _count; i++) {
        slots[i].setFrom(_places[i]);
      }
    }, recomputeWinding: false);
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
      final (fx, fy) = (_ease(u - x), _ease(v - y));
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
Geometry _flagstones(math.Random random) {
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
      final color = course ? Palette.darkStone : Palette.stone;
      _weather(shape, color, 0.62 + 0.5 * random.nextDouble());

      // The outline walks the outer edge and comes back along the inner one.
      List<Vector3> outline(double inset, double y) {
        const steps = 4;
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
        outline(0, height - 0.045),
        outline(0.06, height),
      ]);
    }
  }
  return shape.build();
}

/// One weathered standing stone between each pair of gates.
Geometry _standingStones(math.Random random) {
  final shape = GeometryBuilder(deduplicate: false);
  for (var i = 0; i < Game.gateCount; i++) {
    final angle = i * math.pi * 2 / Game.gateCount;
    double vary(double amount) => (random.nextDouble() - 0.5) * amount;
    final place = Matrix4.translation(_around(angle, 10.9, -0.2))
      ..rotateY(math.pi / 2 - angle + vary(0.3))
      ..rotateX(vary(0.12))
      ..rotateZ(vary(0.12))
      ..scaleByDouble(0.62 + vary(0.2), 2.85 + vary(1.5), 0.36, 1);
    final wear = List.generate(8, (_) => 1 + vary(0.24));
    _weather(shape, Palette.stone, 0.78 + vary(0.35));
    _loft(shape, [
      for (final (level, width) in const [
        (0.0, 1.08), (0.34, 1.0), (0.68, 0.94), (0.93, 0.8), (1.0, 0.58), //
      ])
        [
          for (var j = 0; j < 8; j++)
            place.transformed3(
              _around((j + 0.5) * math.pi / 4, width * wear[j], level),
            ),
        ],
    ]);
  }
  return shape.build();
}

void _weather(GeometryBuilder shape, Color color, double brightness) =>
    shape.color(
      color.toLinearRgba()
        ..scale(brightness)
        ..w = 1,
    );

/// Adds a branch that fills a unit of height at [at], and the thinner ones
/// that split from it.
void _growBranch(
  InstancedMesh tree,
  math.Random random,
  Matrix4 at,
  int splits,
) {
  tree.addInstance(at.clone()..translateByDouble(0, 0.5, 0, 1));
  if (splits == 0) return;
  for (var i = 0; i < 3; i++) {
    final branch = at.clone()
      ..translateByDouble(0, 0.98 - i * 0.2, 0, 1)
      ..rotateY(i * 2.1 + random.nextDouble() * 1.4)
      ..rotateZ(0.3 + 0.5 * random.nextDouble())
      ..scaleByDouble(0.62, 0.62, 0.62, 1);
    _growBranch(tree, random, branch, splits - 1);
  }
}

/// A round shape turned from a profile of (radius, height) pairs, bottom to
/// top. [fold] ripples the lower edge like cloth, and [droop] bends the top
/// backward.
Geometry _turned(
  List<(double, double)> profile, {
  double fold = 0,
  double droop = 0,
}) {
  final shape = GeometryBuilder();
  final (bottom, top) = (profile.first.$2, profile.last.$2);
  _loft(shape, [
    for (final (radius, height) in profile)
      [
        for (var i = 0; i < 20; i++)
          _around(
            i * math.pi / 10,
            radius + fold * (1 - height / top) * math.sin(i * math.pi * 0.6),
            height,
          )..z -= droop * math.pow((height - bottom) / (top - bottom), 2),
      ],
  ]);
  return shape.build();
}

/// Skins a stack of outlines that all have the same number of points, and
/// closes the last one.
void _loft(GeometryBuilder shape, List<List<Vector3>> outlines) {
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
