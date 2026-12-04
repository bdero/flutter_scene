import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import 'groom.dart';

const pondX = -.30;
const pondZ = .59;
const pondWidth = 1.94;
const pondLength = 1.11;
const waterLevel = .085;

const _outerWidth = 3.40;
const _outerLength = 2.45;

double _pondEdge(double angle) =>
    1 + .058 * math.cos(3 * angle - .60) + .025 * math.sin(5 * angle + .35);

double _outerEdge(double angle) =>
    1 + .038 * math.cos(3 * angle + .39) + .025 * math.sin(5 * angle);

double _distanceToWater(double x, double z) {
  final u = (x - pondX) / pondWidth;
  final v = (z - pondZ) / pondLength;
  return math.sqrt(u * u + v * v) - _pondEdge(math.atan2(v, u));
}

double snowHeight(double x, double z) {
  final lake = smooth(0, .17, _distanceToWater(x, z));
  final u = x / _outerWidth;
  final v = (z + .34) / _outerLength;
  final outer = math.sqrt(u * u + v * v) / _outerEdge(math.atan2(v, u));
  final slope = smooth(.82, 1, outer);
  final drift = .028 * math.sin(x * 3.4 + z) * math.cos(z * 2.8);
  return waterLevel - .029 + lake * (.235 + drift) - .208 * slope;
}

List<Node> addShore(Scene scene, Material water) {
  final snow = _paint(Vector3.all(1), .92)..depthLayer = 1;
  final glacialIce = _paint(Vector3(.30, .67, .78), .53);
  final powder = _paint(Vector3(.86, .94, .96), .94);
  final boulder = _paint(Vector3(.38, .52, .62), .89);
  final crystalTint = _paint(Vector3(.30, .65, .78), .42);
  final frostedIce = _paint(Vector3(.49, .78, .87), .62);
  final stone = SphereGeometry(radius: 1, segments: 26, rings: 18);

  void add(String name, Geometry geometry, Material material) {
    scene.add(
      Node(name: name, mesh: Mesh(geometry, material))
        ..shadowCastingMode = ShadowCastingMode.off,
    );
  }

  add(
    'Blue shelf ice',
    ellipsoid(
      steps: 100,
      bands: 39,
      point: (d) {
        final edge = _outerEdge(math.atan2(d.z, d.x));
        return Vector3(
          _outerWidth * edge * d.x,
          -.22 + .26 * d.y,
          -.34 + _outerLength * edge * d.z,
        );
      },
      normal: (d) => Vector3(
        d.x / _outerWidth,
        d.y / .26,
        d.z / _outerLength,
      ).normalized(),
      pigment: (d) => Vector3.all(.88 + .10 * math.sin(d.y * 24 + d.x * 2)),
    ),
    glacialIce,
  );

  add(
    'Snow around the pool',
    _polarSurface(
      point: (angle, t) {
        final c = math.cos(angle);
        final s = math.sin(angle);
        final inner = _pondEdge(angle);
        final outer = _outerEdge(angle);
        final x =
            (pondX + pondWidth * inner * c) * (1 - t) +
            (_outerWidth * outer * c) * t;
        final z =
            (pondZ + pondLength * inner * s) * (1 - t) +
            (-.34 + _outerLength * outer * s) * t;
        return Vector3(x, snowHeight(x, z), z);
      },
      normal: (p) {
        const d = .005;
        return Vector3(
          snowHeight(p.x - d, p.z) - snowHeight(p.x + d, p.z),
          2 * d,
          snowHeight(p.x, p.z - d) - snowHeight(p.x, p.z + d),
        ).normalized();
      },
      pigment: (p) {
        final bank = smooth(0, .12, _distanceToWater(p.x, p.z));
        final grain =
            .98 + .02 * math.cos(p.x * 52 + p.z * 36) * math.sin(p.z * 45);
        return mix(Vector3(.49, .80, .90), Vector3(.89, .95, .99), bank) *
            grain;
      },
    ),
    snow,
  );

  // The water extends a little under the banks to close the shoreline seam.
  add(
    'Glacial pool',
    _polarSurface(
      point: (angle, t) {
        final r = (_pondEdge(angle) + .085) * math.max(.001, t);
        return Vector3(
          pondX + pondWidth * r * math.cos(angle),
          waterLevel,
          pondZ + pondLength * r * math.sin(angle),
        );
      },
      normal: (_) => Vector3(0, 1, 0),
      pigment: (_) => Vector3.all(1),
    ),
    water,
  );

  add(
    'Open water around the ice',
    _polarSurface(
      point: (angle, t) {
        final c = math.cos(angle);
        final s = math.sin(angle);
        final edge = _outerEdge(angle) * .925;
        final span = t * t;
        return Vector3(
          c * (_outerWidth * edge * (1 - span) + 38 * span),
          waterLevel - .007,
          -.34 + s * (_outerLength * edge * (1 - span) + 38 * span),
        );
      },
      normal: (_) => Vector3(0, 1, 0),
      pigment: (_) => Vector3.all(1),
    ),
    water,
  );

  Node cluster(
    String name,
    Material material,
    double x,
    double y,
    double z,
    Vector3 scale, [
    double yaw = 0,
  ]) {
    final node = Node(name: name, mesh: Mesh(stone, material))
      ..position = Vector3(x, y, z)
      ..scale = scale
      ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), yaw)
      ..shadowCastingMode = ShadowCastingMode.off;
    scene.add(node);
    return node;
  }

  for (final (x, z, width, tall) in const [
    (-2.46, -1.27, .57, .31),
    (-2.04, -1.82, .60, .46),
    (-1.38, -2.29, .59, .25),
    (-.18, -2.38, .67, .14),
    (.63, -2.38, .52, .16),
    (2.12, -1.81, .61, .31),
    (2.49, -1.24, .60, .27),
    (2.71, -.40, .38, .17),
    (2.52, .57, .40, .22),
    (-2.77, .35, .31, .22),
    (-2.33, 1.13, .39, .16),
    (1.85, 1.42, .35, .16),
  ]) {
    final h = snowHeight(x, z);
    cluster(
      'Glacial rock',
      boulder,
      x,
      h - .051,
      z,
      Vector3(width, tall * .69, width * .66),
      x * .44,
    );
    cluster(
      'Windblown snow',
      powder,
      x + width * .07,
      h + tall * .35,
      z - .02,
      Vector3(width * .91, tall * .61, width * .62),
      x * .42,
    );
  }

  final iceShard = ellipsoid(
    steps: 6,
    bands: 5,
    point: (d) =>
        Vector3(d.x * (1 - .24 * d.y) + .21 * d.y, d.y, d.z * (1 - .24 * d.y)),
    normal: (d) => d,
    pigment: (_) => Vector3.all(1),
  );
  for (final (x, z, width, tall, lean) in const [
    (-2.47, -1.60, .24, .45, -.22),
    (-2.21, -1.66, .18, .32, .19),
    (2.24, -1.66, .25, .48, .24),
    (2.52, -1.50, .16, .32, -.21),
  ]) {
    scene.add(
      Node(name: 'Ice shard', mesh: Mesh(iceShard, crystalTint))
        ..position = Vector3(x, snowHeight(x, z) + tall * .53, z)
        ..scale = Vector3(width, tall, width * .73)
        ..rotation = Quaternion.axisAngle(Vector3(.15, .12, 1), lean)
        ..shadowCastingMode = ShadowCastingMode.off,
    );
  }

  final floes = <Node>[];
  for (final (x, z, width) in const [
    (-1.83, .67, .22),
    (-1.49, 1.27, .18),
    (-.98, 1.52, .13),
    (.87, .99, .21),
    (1.22, .67, .14),
    (.20, 1.53, .14),
    (-3.82, -.60, .36),
    (3.63, .78, .35),
    (2.31, 2.64, .29),
    (-1.30, 2.75, .32),
    (.63, 3.18, .24),
  ]) {
    final floe = Node(name: 'Drifting ice');
    floe.add(
      Node(mesh: Mesh(stone, frostedIce))
        ..scale = Vector3(width, .037, width * .66)
        ..shadowCastingMode = ShadowCastingMode.off,
    );
    floe.add(
      Node(mesh: Mesh(stone, powder))
        ..position = Vector3(.012, .023, 0)
        ..scale = Vector3(width * .71, .024, width * .48)
        ..shadowCastingMode = ShadowCastingMode.off,
    );
    floe.position = Vector3(x, waterLevel + .021, z);
    scene.add(floe);
    floes.add(floe);
  }
  return floes;
}

Geometry _polarSurface({
  required Vector3 Function(double angle, double radius) point,
  required Vector3 Function(Vector3 point) normal,
  required Vector3 Function(Vector3 point) pigment,
}) {
  const spokes = 112;
  const rings = 23;
  final positions = <double>[];
  final normals = <double>[];
  final colors = <double>[];
  final indices = <int>[];
  for (var radial = 0; radial <= rings; radial++) {
    for (var side = 0; side < spokes; side++) {
      final p = point(2 * math.pi * side / spokes, radial / rings);
      positions.addAll(p.storage);
      normals.addAll(normal(p).storage);
      colors.addAll([...pigment(p).storage, 1]);
      if (radial < rings) {
        final a = radial * spokes + side;
        final b = radial * spokes + (side + 1) % spokes;
        indices.addAll([a, b, a + spokes, b, b + spokes, a + spokes]);
      }
    }
  }
  return MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    normals: Float32List.fromList(normals),
    colors: Float32List.fromList(colors),
    indices: Uint32List.fromList(indices),
  );
}

PhysicallyBasedMaterial _paint(Vector3 c, double roughness) =>
    PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(c.x, c.y, c.z, 1)
      ..metallicFactor = 0
      ..roughnessFactor = roughness;
