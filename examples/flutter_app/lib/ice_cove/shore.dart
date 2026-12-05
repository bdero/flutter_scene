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
  final drift =
      .045 * math.sin(x * 1.72 + z * 2.1) +
      .025 * math.cos(x * 3.05 - z * 2.8) +
      .012 * math.sin(x * 6.4 + z * 4.2);
  return waterLevel -
      .029 +
      lake * (.235 + drift * (1 - .67 * slope)) -
      .208 * slope;
}

List<Node> addShore(Scene scene, Material water) {
  final snow = _paint(Vector3.all(1), .92)..depthLayer = 1;
  final glacialIce = _paint(Vector3(.28, .58, .69), .47);
  final powder = _paint(Vector3(.94, .95, .96), .91);
  final boulder = _paint(Vector3(.38, .39, .46), .86);
  final crystalTint = _paint(Vector3(.40, .71, .81), .34);
  final frostedIce = _paint(Vector3(.66, .84, .89), .54);
  final rockForms = [
    for (final seed in [25, 117, 204]) _brokenIce(seed),
  ];
  final floeForms = [
    for (final seed in [81, 137, 381]) _brokenIce(seed, sides: 10),
  ];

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
        final wind =
            .52 * math.cos(p.x * 12 + p.z * 23) +
            .31 * math.sin(p.z * 29 - p.x * 4) +
            .17 * math.cos(p.x * 39 + p.z * 31);
        final crust = Vector3(.44, .68, .80);
        final powderTint = mix(
          Vector3(.85, .91, .97),
          Vector3(1, .95, .91),
          .50 + .50 * wind,
        );
        return mix(crust, powderTint, bank);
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
    Vector3 scale,
    Geometry geometry, {
    double yaw = 0,
    bool castsShadow = false,
  }) {
    final node = Node(name: name, mesh: Mesh(geometry, material))
      ..position = Vector3(x, y, z)
      ..scale = scale
      ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), yaw)
      ..shadowCastingMode = castsShadow
          ? ShadowCastingMode.on
          : ShadowCastingMode.off;
    scene.add(node);
    return node;
  }

  for (final (i, (x, z, width, tall)) in const [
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
  ].indexed) {
    final h = snowHeight(x, z);
    final form = rockForms[i % rockForms.length];
    cluster(
      'Glacial rock',
      boulder,
      x,
      h - .051,
      z,
      Vector3(width, tall * .69, width * .66),
      form,
      yaw: x * .44,
      castsShadow: true,
    );
    cluster(
      'Windblown snow',
      powder,
      x + width * .07,
      h + tall * .33,
      z - .02,
      Vector3(width * .94, tall * .44, width * .63),
      form,
      yaw: x * .44,
      castsShadow: true,
    );
  }

  final glacier = _paint(Vector3(.58, .69, .79), .92);
  for (final (x, z, width, height, depth, seed) in const [
    (-12.0, -21.5, 6.3, 1.67, 3.2, 13),
    (-6.2, -24.0, 7.2, 2.71, 3.6, 431),
    (-2.4, -22.2, 4.2, 1.52, 2.7, 83),
    (5.5, -27.6, 7.8, 2.05, 3.8, 212),
    (12.2, -29.0, 7.0, 2.66, 4.1, 347),
  ]) {
    cluster(
      'Distant glacial ridge',
      glacier,
      x,
      -.08,
      z,
      Vector3(width, height, depth),
      _glacialRidge(seed),
    );
  }

  final scatter = math.Random(188);
  for (var i = 0; i < 30; i++) {
    final angle = i * 2.399963;
    final band = .80 + .16 * scatter.nextDouble();
    final x = math.cos(angle) * _outerWidth * band;
    final z = -.34 + math.sin(angle) * _outerLength * band;
    if (_distanceToWater(x, z) < .05) continue;
    final w = .032 + .092 * scatter.nextDouble();
    cluster(
      'Ice chips on the snow',
      i % 4 == 0 ? boulder : frostedIce,
      x,
      snowHeight(x, z) + .018,
      z,
      Vector3(w, w * .41, w * .73),
      rockForms[i % rockForms.length],
      yaw: angle,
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
  for (final (i, (x, z, width)) in const [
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
    (3.85, .47, .12),
    (-2.96, 2.17, .14),
    (1.97, 2.83, .10),
    (-1.72, 1.01, .067),
    (1.01, .82, .084),
  ].indexed) {
    final shape = floeForms[i % floeForms.length];
    final floe = Node(name: 'Drifting ice');
    floe.add(
      Node(mesh: Mesh(shape, frostedIce))
        ..scale = Vector3(width, .045, width * (.63 + .09 * (i % 3)))
        ..shadowCastingMode = ShadowCastingMode.off,
    );
    floe.add(
      Node(mesh: Mesh(shape, powder))
        ..position = Vector3(.012, .032, 0)
        ..scale = Vector3(width * .81, .029, width * .54)
        ..shadowCastingMode = ShadowCastingMode.off,
    );
    floe.position = Vector3(x, waterLevel + .021, z);
    scene.add(floe);
    floes.add(floe);
  }
  return floes;
}

Geometry _glacialRidge(int seed) {
  final random = math.Random(seed);
  final peaks = List.generate(
    4,
    (i) => (
      x: -.81 + i * .49 + .19 * random.nextDouble(),
      y: .46 + .49 * random.nextDouble(),
      z: -.26 + .52 * random.nextDouble(),
    ),
  );
  double height(double x, double z) {
    var ridge = 0.0;
    for (final peak in peaks) {
      final dx = (x - peak.x) / .31;
      final dz = (z - peak.z) / .61;
      ridge = math.max(ridge, peak.y * (1 - math.sqrt(dx * dx + dz * dz)));
    }
    final foothill = .33 * math.max(0, 1 - x * x - z * z);
    return math.max(foothill, ridge) - .055;
  }

  return _polarSurface(
    point: (angle, t) {
      final radius = math.max(.001, t);
      final x = radius * 1.16 * math.cos(angle);
      final z = radius * math.sin(angle);
      return Vector3(x, height(x, z), z);
    },
    normal: (p) {
      const d = .027;
      return Vector3(
        height(p.x - d, p.z) - height(p.x + d, p.z),
        2 * d,
        height(p.x, p.z - d) - height(p.x, p.z + d),
      ).normalized();
    },
    pigment: (p) => mix(
      Vector3(.65, .75, .89),
      Vector3(.97, .98, 1),
      smooth(.09, .64, p.y + .067 * math.sin(35 * p.x + 8 * p.z)),
    ),
  );
}

/// Fractured sides and a beveled top give the bank and floes distinct profiles.
Geometry _brokenIce(int seed, {int sides = 13}) {
  final random = math.Random(seed);
  final contour = <Vector3>[];
  for (var i = 0; i < sides; i++) {
    final angle = 2 * math.pi * (i + .34 * random.nextDouble()) / sides;
    final edge = .79 + .24 * random.nextDouble();
    contour.add(
      Vector3(
        edge * math.cos(angle),
        random.nextDouble() - .5,
        edge * math.sin(angle),
      ),
    );
  }
  Vector3 corner(int ring, int i) {
    const radius = [.65, 1.0, .87, .64];
    const height = [-.91, -.29, .55, .87];
    final v = contour[i % sides];
    return Vector3(
      v.x * radius[ring] + .045 * ring,
      height[ring] + .34 * v.y,
      v.z * radius[ring] - .053 * ring,
    );
  }

  final positions = <double>[];
  final normals = <double>[];
  final colors = <double>[];
  void triangle(Vector3 a, Vector3 b, Vector3 c, int layer) {
    final normal = (b - a).cross(c - a).normalized();
    final tint = .91 + .09 * random.nextDouble();
    final color = mix(Vector3(.68, .79, .89), Vector3.all(1), layer / 3) * tint;
    for (final vertex in [a, b, c]) {
      positions.addAll(vertex.storage);
      normals.addAll(normal.storage);
      colors.addAll([...color.storage, 1]);
    }
  }

  for (var i = 0; i < sides; i++) {
    for (var ring = 0; ring < 3; ring++) {
      final a = corner(ring, i);
      final b = corner(ring, i + 1);
      final c = corner(ring + 1, i);
      final d = corner(ring + 1, i + 1);
      triangle(a, c, b, ring);
      triangle(b, c, d, ring);
    }
    triangle(Vector3(.13, 1, -.16), corner(3, i + 1), corner(3, i), 3);
    triangle(Vector3(0, -.99, 0), corner(0, i), corner(0, i + 1), 0);
  }
  return MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    normals: Float32List.fromList(normals),
    colors: Float32List.fromList(colors),
  );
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
