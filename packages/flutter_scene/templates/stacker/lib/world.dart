import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Color, Size;
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'game.dart';

/// Stone colors from the bottom of the cairn up, repeating.
const List<Color> _stoneColors = [
  Color(0xFFDCD0BC), // sand
  Color(0xFFD0AF99), // clay
  Color(0xFFC59C9A), // rose
  Color(0xFFA596A9), // heather
  Color(0xFF8896A8), // slate
  Color(0xFF9DAC9F), // sage
  Color(0xFFC6C2AA), // lichen
];

/// How many slabs it takes to walk from one stone color to the next.
const double _slabsPerColor = 4;

/// The dawn, from the foot of the frame to the top of it.
const List<Color> _dawnColors = [
  Color(0xFFBFBAD6),
  Color(0xFFDCC5CE),
  Color(0xFFF8D8C0),
  Color(0xFFEBD2D6),
  Color(0xFFC6C8E6),
];

const double _elevation = 35 * pi / 180;
const double _cameraDistance = 60;
final Vector3 _towardCamera = Vector3(1, sqrt2 * tan(_elevation), 1)
  ..normalize();
final Vector3 _towardSun = Vector3(-0.5, 0.78, 1)..normalize();

/// Everything on screen. Reads the [Game] each frame and never changes it.
class World {
  World(this.game) {
    _buildLook();
    _buildWater();
    _camera
      ..addComponent(CameraComponent(projection: _lens, activateOnMount: true))
      ..add(_backdrop);
    scene.addAll([_camera, _cairn, _reflection, _top.node, _sliding.node]);
    scene.addAll([for (final shard in _shards) shard.node]);
    scene.addAll([for (final ring in _rings) ring.node]);
    update(0);
  }

  final Game game;
  final Scene scene = Scene();

  /// The logical size of the view, which decides how the cairn is framed.
  Size viewSize = const Size(1280, 800);

  final Node _camera = Node(name: 'Camera');
  final OrthographicProjection _lens = OrthographicProjection(far: 160);
  final Node _backdrop = _buildBackdrop();
  final CameraShake _shake = CameraShake(
    decayRate: 1.6,
    frequency: 12,
    maxTranslation: Vector3(0.5, 0.5, 0),
  );

  final Texture2D _grain = _buildGrain();
  late final PhysicallyBasedMaterial _stoneMaterial = _buildStoneMaterial();
  final UnlitMaterial _mirrorMaterial = UnlitMaterial()
    ..alphaMode = AlphaMode.blend;

  // Every landed slab but the newest shares one mesh, so a tall cairn costs the
  // same single draw as a short one.
  final Node _cairn = Node(name: 'Cairn');
  final Node _reflection = Node(name: 'Reflection')
    ..shadowCastingMode = ShadowCastingMode.off;
  late final _Stone _top = _Stone('TopSlab', _buildStoneMaterial());
  late final _Stone _sliding = _Stone('SlidingSlab', _stoneMaterial);
  late final List<_Stone> _shards = [
    for (var i = 0; i < Game.maxShards; i++)
      _Stone('Shard$i', _buildStoneMaterial()..alphaMode = AlphaMode.blend),
  ];
  final List<_Ring> _rings = [for (var i = 0; i < 6; i++) _Ring(i)];
  int _nextRing = 0;
  final Set<Shard> _splashed = {};

  int _shownSlabs = 0;
  Phase _shownPhase = Phase.title;
  double _sinceLanding = 10;
  double _sinceLap = 3;
  double _viewHeight = 0;
  double _focus = 0;
  double _shift = 0;

  void update(double dt) {
    _syncCairn();
    _syncSliding();
    _syncShards();
    _animateLanding(dt);
    _lapWater(dt);
    for (final ring in _rings) {
      ring.update(dt);
    }
    _moveCamera(dt);
  }

  void _buildLook() {
    final sky = GradientSkySource(
      zenithColor: _dawnColors[4].toLinearRgb(),
      horizonColor: _dawnColors[2].toLinearRgb(),
      groundColor: _dawnColors[0].toLinearRgb(),
      sunDirection: _towardSun,
      sunColor: Vector3(2.2, 1.5, 1.0),
      sunSharpness: 60,
    );
    scene.environmentSettings = EnvironmentSettings(
      environment: EnvironmentMap.fromSky(sky),
      environmentIntensity: 0.62,
      ambientOcclusionEnabled: true,
      ambientOcclusionRadius: 0.45,
      ambientOcclusionIntensity: 1.1,
      bloomEnabled: true,
      bloomThreshold: 1.05,
      bloomIntensity: 0.18,
      vignetteEnabled: true,
      vignetteIntensity: 0.08,
      // Just enough noise to keep the pale gradient from banding.
      filmGrainEnabled: true,
      filmGrainIntensity: 0.018,
    );
    scene.antiAliasingMode = AntiAliasingMode.smaa;
    scene.directionalLight = DirectionalLight(
      direction: -_towardSun,
      color: const Color(0xFFFFE6CC).toLinearRgb(),
      intensity: 5,
      castsShadow: true,
      shadowCascadeCount: 1,
      shadowMaxDistance: _cameraDistance * 1.6,
      shadowMapResolution: 2048,
      shadowSoftness: 0.12,
    );
  }

  void _buildWater() {
    // The water itself is the backdrop. This only darkens it where the cairn
    // stands in the way of the sun.
    final shadow = ShadowCatcherMaterial(
      shadowColor: const Color(0xFF6B5A7C).toRgba(),
      shadowIntensity: 0.35,
      aoStrength: 0,
    );
    final water = Mesh(PlaneGeometry(width: 40, depth: 40), shadow);
    scene.add(Node(name: 'WaterShadow', mesh: water));

    const color = Color(0xFFB5ADAE);
    final stone = _buildStoneMaterial()..setBaseColor(color.toRgba());
    final mirror = UnlitMaterial()
      ..alphaMode = AlphaMode.blend
      ..baseColorFactor = Vector4(0.28, 0.22, 0.27, 0.42);
    // Two courses give the round base a softened rim. The third is the lower
    // one again, seen in the water.
    for (final (y, height, radius, rim, material) in [
      (0.125, 0.25, 2.78, 2.74, stone),
      (0.285, 0.07, 2.74, 2.64, stone),
      (-0.16, 0.32, 2.7, 2.78, mirror),
    ]) {
      final course = CylinderGeometry(
        bottomRadius: radius,
        topRadius: rim,
        height: height,
        radialSegments: 72,
        bottomCap: false,
        topCap: y > 0.2,
      );
      scene.add(
        Node(name: 'Base', mesh: Mesh(course, material))
          ..position = Vector3(0, y, 0)
          ..shadowCastingMode = material == stone
              ? ShadowCastingMode.on
              : ShadowCastingMode.off,
      );
    }
  }

  PhysicallyBasedMaterial _buildStoneMaterial() =>
      PhysicallyBasedMaterial(baseColorTexture: _grain)
        ..metallicFactor = 0
        ..roughnessFactor = 0.82;

  // Rebuilds the merged meshes only when a slab lands or a run begins.
  void _syncCairn() {
    final slabs = game.slabs;
    if (game.phase != _shownPhase) {
      _shownPhase = game.phase;
      if (game.phase == Phase.over) _shake.addTrauma(0.35);
    }
    if (slabs.length == _shownSlabs) return;
    final landed = slabs.length > _shownSlabs && _shownSlabs > 0;
    _shownSlabs = slabs.length;

    final cairn = GeometryBuilder(deduplicate: false);
    for (var i = 0; i < slabs.length - 1; i++) {
      _addSlab(cairn, slabs[i], i, _centerOf(slabs[i]));
    }
    _cairn.mesh = Mesh(cairn.build(), _stoneMaterial);

    final reflection = GeometryBuilder(deduplicate: false);
    // Deepest first, so nearer stones blend over the ones behind them.
    for (var i = min(slabs.length, 14) - 1; i >= 0; i--) {
      _addReflection(reflection, slabs[i], i);
    }
    _reflection.mesh = Mesh(reflection.build(), _mirrorMaterial);
    _top.show(game.top, slabs.length - 1);
    if (landed) _celebrate();
  }

  void _celebrate() {
    _sinceLanding = 0;
    if (!game.lastPerfect) {
      _shake.addTrauma(0.22);
      return;
    }
    final top = game.top;
    _takeRing().show(
      Vector3(top.x, top.bottom + 0.02, top.z),
      square: true,
      size: Vector2(top.width, top.depth),
      // A streak rings a little wider each time, up to a point.
      spread: 0.5 + 0.09 * min(game.streak, 8),
      life: 0.7,
      strength: 1,
    );
  }

  void _syncSliding() {
    final slab = game.sliding;
    _sliding.node.visible = slab != null;
    if (slab == null) return;
    _sliding.show(slab, game.slabs.length);
    _sliding.node.position = _centerOf(slab);
  }

  void _syncShards() {
    for (var i = 0; i < _shards.length; i++) {
      final stone = _shards[i];
      stone.node.visible = i < game.shards.length;
      if (!stone.node.visible) continue;
      final shard = game.shards[i];
      stone.show(shard.shape, shard.index);
      stone.node
        ..position = shard.position
        ..rotation = Quaternion.axisAngle(shard.axis, shard.angle);
      final sunk = shard.sunk;
      final opacity = max(0.0, 1 - (sunk ?? 0) / 0.6);
      stone.material.baseColorFactor = Vector4(1, 1, 1, opacity);
      if (sunk == null || !_splashed.add(shard)) continue;
      _takeRing().show(shard.position, size: Vector2.all(0.8));
    }
    if (game.shards.isEmpty) _splashed.clear();
  }

  // The water laps at the base now and then, just enough to read as water.
  void _lapWater(double dt) {
    _sinceLap += dt;
    if (_sinceLap < 3.4) return;
    _sinceLap = 0;
    final size = Vector2.all(5.2);
    _takeRing().show(Vector3.zero(), size: size, life: 5, strength: 0.32);
  }

  _Ring _takeRing() => _rings[_nextRing++ % _rings.length];

  void _animateLanding(double dt) {
    _sinceLanding += dt;
    // The last hand's width of the drop, accelerating into the seam.
    final fall = min(1.0, _sinceLanding / 0.09);
    _top.node.position =
        _centerOf(game.top) + Vector3(0, Game.hover * (1 - fall * fall), 0);
    final glow = game.lastPerfect ? max(0.0, 1 - _sinceLanding * 2.2) : 0.0;
    _top.material.emissiveFactor =
        Vector4(1, 0.8, 0.6, 0) * (0.18 * glow * glow);
  }

  void _moveCamera(double dt) {
    final aspect = viewSize.width / max(1.0, viewSize.height);
    final isPortrait = aspect < 1;
    final top = game.top.top;
    final double height;
    final double focus;
    final double shift;
    if (game.phase == Phase.over) {
      // Pulls back until the whole cairn fits, beside the words on a wide
      // screen and between them on a tall one. Heights on screen shrink by the
      // cosine of the camera's angle, and the round base adds a little.
      final rise = top * cos(_elevation);
      height = max(
        isPortrait ? 15 : 9.6,
        (rise + 2.5) / (isPortrait ? 0.5 : 0.72),
      );
      final center = (rise - 0.7) / 2 + (isPortrait ? 0.06 * height : 0);
      focus = center / cos(_elevation);
      shift = isPortrait ? 0 : -height * aspect * 0.16;
    } else {
      height = max(9.6, 8.3 / aspect);
      focus = max(top - height * 0.06, height * 0.13);
      shift = 0;
    }
    final rate = game.phase == Phase.over ? 1.6 : 3.2;
    final ease = _viewHeight == 0 ? 1.0 : 1 - exp(-rate * dt);
    _viewHeight += (height - _viewHeight) * ease;
    _focus += (focus - _focus) * ease;
    _shift += (shift - _shift) * ease;

    final shake = _shake.update(dt).translation;
    final dip = 0.07 * exp(-9 * _sinceLanding) * sin(22 * _sinceLanding);
    final target = Vector3(0, _focus + dip, 0);
    _camera.lookAtFrom(target + _towardCamera * _cameraDistance, target);
    _camera.position += _camera.right * (_shift + shake.x);
    _camera.position += _camera.up * shake.y;
    _lens.size = OrthographicSize.height(_viewHeight);

    // The warm band sinks as the cairn rises, and settles before it is gone.
    final drift = 0.34 * (1 - exp(-_focus / 14));
    _backdrop
      ..scale = Vector3(_viewHeight * aspect * 1.1, _viewHeight, 1)
      ..position = Vector3(0, -_viewHeight * drift, -150);
  }

  static Vector3 _centerOf(Slab slab) => Vector3(slab.x, slab.middle, slab.z);
}

/// A slab with a node of its own, for the few that move.
class _Stone {
  _Stone(String name, this.material) : node = Node(name: name);

  final Node node;
  final PhysicallyBasedMaterial material;
  (double, double, double, int)? _size;

  /// Rebuilds the mesh when [slab] is not the size already shown.
  void show(Slab slab, int index) {
    final size = (slab.width, slab.height, slab.depth, index);
    if (size == _size) return;
    _size = size;
    final builder = GeometryBuilder(deduplicate: false);
    _addSlab(builder, slab, index, Vector3.zero());
    node.mesh = Mesh(builder.build(), material);
  }
}

/// Adds a box with softened edges. Each corner has one vertex per face, and the
/// strips between faces blend their normals, which reads as worn stone.
void _addSlab(GeometryBuilder builder, Slab slab, int index, Vector3 center) {
  final half = Vector3(slab.width, slab.height, slab.depth) / 2;
  final bevel = min(0.07, min(half.x, half.z) / 2);
  final color = _stoneColor(index);
  // Moves the grain so no two neighbors carry the same marks.
  final shift = Vector2(0.37, 0.63) * index.toDouble();
  final first = builder.vertexCount;
  final corners = <Vector3>[];
  for (var corner = 0; corner < 8; corner++) {
    final sign = Vector3(
      corner & 1 == 0 ? -1 : 1,
      corner & 2 == 0 ? -1 : 1,
      corner & 4 == 0 ? -1 : 1,
    );
    corners.add(sign);
    // Stones darken toward the seam they rest on.
    final shaded = color * (sign.y < 0 ? 0.8 : 1);
    builder.color(Vector4(shaded.x, shaded.y, shaded.z, 1));
    for (var face = 0; face < 3; face++) {
      final inset = Vector3.all(bevel)..[face] = 0;
      final local = (half - inset)..multiply(sign);
      final flat = Vector2(
        face == 0 ? local.z : local.x,
        face == 1 ? local.z : local.y,
      );
      builder
        ..normal(Vector3.zero()..[face] = sign[face])
        ..texCoord(flat * 0.3 + shift)
        ..addVertex(center + local);
    }
  }
  int at(int corner, int face) => first + corner * 3 + face;
  for (var face = 0; face < 3; face++) {
    final up = 1 << face;
    final a = 1 << (face + 1) % 3;
    final b = 1 << (face + 2) % 3;
    for (final side in [0, up]) {
      builder.addQuad(
        at(side, face),
        at(side | a, face),
        at(side | a | b, face),
        at(side | b, face),
        outwardHint: Vector3.zero()..[face] = corners[side][face],
      );
    }
    // The strips along the four edges that run in this direction.
    for (final edge in [0, a, b, a | b]) {
      builder.addQuad(
        at(edge, (face + 1) % 3),
        at(edge | up, (face + 1) % 3),
        at(edge | up, (face + 2) % 3),
        at(edge, (face + 2) % 3),
        outwardHint: corners[edge].clone()..[face] = 0,
      );
    }
  }
  for (var i = 0; i < 8; i++) {
    builder.addTriangle(at(i, 0), at(i, 1), at(i, 2), outwardHint: corners[i]);
  }
}

/// Adds the two sides of [slab] the camera sees, upside down under the water
/// and fading with depth. Far cheaper than a real mirror, and still water has
/// no detail to give it away.
void _addReflection(GeometryBuilder builder, Slab slab, int index) {
  final color = _stoneColor(index);
  final x = slab.x + slab.width / 2;
  final z = slab.z + slab.depth / 2;
  for (final (farX, farZ, light) in [
    (x - slab.width, z, Vector3(1, 0.86, 0.78)),
    (x, z - slab.depth, Vector3(0.42, 0.36, 0.42)),
  ]) {
    final tint = color.clone()..multiply(light);
    int corner(double px, double y, double pz) {
      builder.color(Vector4(tint.x, tint.y, tint.z, 0.55 * exp(-y / 2.4)));
      return builder.addVertex(Vector3(px, -y, pz));
    }

    builder.addQuad(
      corner(farX, slab.bottom, farZ),
      corner(x, slab.bottom, z),
      corner(x, slab.top, z),
      corner(farX, slab.top, farZ),
      outwardHint: Vector3(x - slab.x, 0, z - slab.z)
        ..multiply(Vector3(farX == x ? 1 : 0, 0, farZ == z ? 1 : 0)),
    );
  }
}

Vector3 _stoneColor(int index) {
  final place = index / _slabsPerColor;
  final from = _stoneColors[place.floor() % _stoneColors.length].toLinearRgb();
  final to = _stoneColors[place.ceil() % _stoneColors.length].toLinearRgb();
  final color = from + (to - from) * (place - place.floor());
  // Neighbors differ slightly in value, the way real stones do.
  return color * (1 + 0.09 * sin(index * 2.4));
}

/// Fine mottling shared by every stone, tileable and nearly white so the
/// vertex colors stay in charge.
Texture2D _buildGrain() {
  const size = 256;
  final random = Random(11);
  final value = List.filled(size * size, 0.93);
  for (final (cells, weight) in [(8, 0.06), (32, 0.05), (128, 0.06)]) {
    final lattice = List.generate(
      cells * cells,
      (_) => random.nextDouble() - 0.5,
    );
    double at(int x, int y) => lattice[(y % cells) * cells + x % cells];
    for (var i = 0; i < value.length; i++) {
      final u = i % size * cells / size;
      final v = i ~/ size * cells / size;
      final (x, y) = (u.floor(), v.floor());
      final near = at(x, y) + (at(x + 1, y) - at(x, y)) * (u - x);
      final far = at(x, y + 1) + (at(x + 1, y + 1) - at(x, y + 1)) * (u - x);
      value[i] += weight * (near + (far - near) * (v - y));
    }
  }
  final pixels = Uint8List(size * size * 4);
  for (var i = 0; i < value.length; i++) {
    final shade = (value[i].clamp(0.0, 1.0) * 255).round();
    pixels.setRange(i * 4, i * 4 + 4, [shade, shade, shade, 255]);
  }
  return Texture2D.fromPixels(pixels, size, size);
}

/// A flat ring of light that widens and fades, square around a seam or round on
/// the water.
class _Ring {
  _Ring(this._index) : node = Node(name: 'Ring$_index') {
    node
      ..visible = false
      ..shadowCastingMode = ShadowCastingMode.off;
  }

  static final MeshGeometry _square = _buildRing(squareness: 6);
  static final MeshGeometry _round = _buildRing(squareness: 2);

  final int _index;
  final Node node;
  final UnlitMaterial _material = UnlitMaterial()..alphaMode = AlphaMode.blend;
  final Vector3 _light = Vector3(1, 0.86, 0.66);
  final Vector2 _size = Vector2.zero();
  double _age = 0, _life = 1, _strength = 1, _spread = 1;

  void show(
    Vector3 center, {
    bool square = false,
    required Vector2 size,
    double spread = 2.4,
    double life = 1.6,
    double strength = 0.6,
  }) {
    // Rings on the water each get a height, so no two share a plane.
    final height = square ? center.y : 0.01 + 0.004 * _index;
    node
      ..mesh = Mesh(square ? _square : _round, _material)
      ..position = Vector3(center.x, height, center.z)
      ..visible = true;
    // Past 1 in linear light is what the bloom picks up.
    _light.setValues(1, 0.86, 0.66);
    if (square) _light.scale(3.4);
    _age = 0;
    _life = life;
    _strength = strength;
    _size.setFrom(size);
    _spread = spread;
  }

  void update(double dt) {
    if (!node.visible) return;
    _age += dt;
    final left = 1 - _age / _life;
    node.visible = left > 0;
    if (left <= 0) return;
    final grown = _spread * (1 - left * left * left);
    node.scale = Vector3(_size.x / 2 + grown, 1, _size.y / 2 + grown);
    final alpha = _strength * left * left;
    _material.baseColorFactor = Vector4(_light.x, _light.y, _light.z, alpha);
  }
}

/// A band one unit in radius, brightest along the middle and clear at both
/// edges. A higher [squareness] pulls the circle toward a rounded square.
MeshGeometry _buildRing({required double squareness}) {
  const segments = 96;
  final builder = GeometryBuilder(deduplicate: false)..normal(Vector3(0, 1, 0));
  for (var i = 0; i <= segments; i++) {
    final angle = 2 * pi * i / segments;
    final reach =
        pow(cos(angle).abs(), squareness) + pow(sin(angle).abs(), squareness);
    final outline =
        Vector3(cos(angle), 0, sin(angle)) /
        pow(reach, 1 / squareness).toDouble();
    for (final (radius, alpha) in [(0.94, 0.0), (1.0, 1.0), (1.16, 0.0)]) {
      builder
        ..color(Vector4(1, 1, 1, alpha))
        ..addVertex(outline * radius);
    }
    if (i == 0) continue;
    for (final v in [i * 3, i * 3 + 1]) {
      builder.addQuad(v - 3, v, v + 1, v - 2);
    }
  }
  return builder.build();
}

/// The dawn behind everything. A parallel view sees one direction of a real
/// sky, which would be one flat color, so the gradient hangs on the camera. It
/// is taller than the view, which leaves room to slide it.
Node _buildBackdrop() {
  const rows = 48;
  final stops = [for (final color in _dawnColors) color.toLinearRgb()];
  final last = stops.length - 1;
  Vector3 stop(int i) => stops[i.clamp(0, last)];
  final builder = GeometryBuilder(deduplicate: false)..normal(Vector3(0, 0, 1));
  for (var row = 0; row <= rows; row++) {
    final up = -0.1 + 1.6 * row / rows;
    final place = up.clamp(0.0, 1.0) * last;
    final i = min(place.floor(), last - 1);
    final t = place - i;
    // A cubic B-spline through the stops. Blending them pair by pair would
    // leave a visible crease at each one.
    final color =
        (stop(i - 1) * pow(1 - t, 3).toDouble() +
            stop(i) * (4 - 6 * t * t + 3 * t * t * t) +
            stop(i + 1) * (1 + 3 * t + 3 * t * t - 3 * t * t * t) +
            stop(i + 2) * (t * t * t)) /
        6;
    // A little brighter on the side the sun is on.
    for (final (x, glow) in [(-0.5, 1.05), (0.5, 0.96)]) {
      builder
        ..color(Vector4(color.x * glow, color.y * glow, color.z * glow, 1))
        ..addVertex(Vector3(x, up - 0.5, 0));
    }
    if (row == 0) continue;
    final v = row * 2;
    builder.addQuad(v - 2, v - 1, v + 1, v);
  }
  return Node(name: 'Backdrop', mesh: Mesh(builder.build(), UnlitMaterial()))
    ..shadowCastingMode = ShadowCastingMode.off;
}
