import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import 'groom.dart';
import 'shore_detail.dart';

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
      .012 * math.sin(x * 6.4 + z * 4.2) +
      .031 * (coveNoise(x * 6.4 + 8, z * 4.7 - 3) - .5) +
      .009 * (coveNoise(x * 17.4 - z * 3, z * 14.5) - .5);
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
  final snowDetail = ShoreDetail(ice: false);
  final iceDetail = ShoreDetail(ice: true);
  snowDetail
    ..apply(snow, strength: .82)
    ..apply(powder, strength: .72)
    ..apply(boulder, strength: .60);
  iceDetail
    ..apply(glacialIce, strength: .38)
    ..apply(frostedIce, strength: .84)
    ..apply(crystalTint, strength: .47);
  final rockForms = [
    for (final seed in [25, 117, 204]) _brokenIce(seed),
  ];
  final floeForms = [
    for (final seed in [81, 137, 381]) _brokenIce(seed, sides: 22),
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
      spokes: 192,
      rings: 52,
      uvScale: .59,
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
        final crust = Vector3(.45, .68, .78);
        final powderTint = mix(
          Vector3(.85, .91, .97),
          Vector3(1, .95, .91),
          .50 + .50 * wind,
        );
        final packed = coveNoise(p.x * 5 + 13, p.z * 7 - 5);
        return mix(crust, powderTint, bank) * (.93 + .07 * packed);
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
    final bend = coveNoise(3.8 * x + 7, 3.3 * z, seed: seed) - .5;
    final cross = coveNoise(8.7 * x, 6.3 * z + 4, seed: seed) - .5;
    var ridge = 0.0;
    for (final peak in peaks) {
      final dx = (x - peak.x + .21 * bend) / .37;
      final dz = (z - peak.z + .18 * cross) / .62;
      final profile = math.max(0, 1 - math.sqrt(dx * dx + dz * dz));
      ridge = math.max(ridge, peak.y * math.pow(profile, .83).toDouble());
    }
    final foothill = .32 * math.max(0, 1 - x * x - z * z);
    final field = math.max(foothill, ridge);
    final cracks =
        (1 -
        2 * (coveNoise(17 * x + 4 * bend, 8 * z, seed: seed + 11) - .5).abs());
    final broken = coveNoise(36 * x + 17, 24 * z, seed: seed) - .5;
    return field -
        .055 +
        (.15 * cross + .064 * broken - .046 * cracks * cracks) *
            smooth(0, .35, field);
  }

  return _polarSurface(
    spokes: 174,
    rings: 42,
    point: (angle, t) {
      final radius = math.max(.001, t);
      final x = radius * 1.16 * math.cos(angle);
      final z = radius * math.sin(angle);
      return Vector3(x, height(x, z), z);
    },
    normal: (p) {
      const d = .011;
      return Vector3(
        height(p.x - d, p.z) - height(p.x + d, p.z),
        2 * d,
        height(p.x, p.z - d) - height(p.x, p.z + d),
      ).normalized();
    },
    pigment: (p) {
      final seams = coveNoise(22 * p.x + 3 * p.y, 16 * p.z, seed: seed);
      final strata = math.sin(p.y * 41 + p.x * 13 + seams * 2.4);
      final frost = smooth(.11, .65, p.y + .16 * seams + .048 * strata);
      return mix(Vector3(.43, .58, .72), Vector3(.97, .98, 1), frost) *
          (.86 + .15 * seams + .033 * strata);
    },
  );
}

/// Fractured sides and a beveled top give the bank and floes distinct profiles.
Geometry _brokenIce(int seed, {int sides = 26}) {
  final random = math.Random(seed);
  final rotation = random.nextDouble() * 2 * math.pi;
  const radius = [.65, .86, 1.0, .96, .90, .78, .65, .38];
  const height = [-.91, -.55, -.22, .09, .43, .67, .81, .94];
  final rings = radius.length;

  Vector3 corner(int ring, int i) {
    final angle = 2 * math.pi * (i % sides) / sides;
    final c = math.cos(angle);
    final s = math.sin(angle);
    final grain = coveNoise(c * 3.3 + 9, s * 3.3, seed: seed) - .5;
    final breakup = coveNoise(c * 5.2 + ring * .41, s * 5.2, seed: seed) - .5;
    final edge =
        .91 +
        .095 * math.cos(3 * angle + rotation) +
        .064 * math.cos(5 * angle - rotation) +
        .21 * grain +
        .082 * breakup;
    return Vector3(
      c * edge * radius[ring] + .033 * ring,
      height[ring] + .19 * grain + .115 * breakup + .09 * c,
      s * edge * radius[ring] - .037 * ring,
    );
  }

  final positions = <double>[];
  final normals = <double>[];
  final colors = <double>[];
  final uv = <double>[];
  final indices = <int>[];

  void vertex(Vector3 p, Vector3 n, double t) {
    final grain = coveNoise(p.x * 9 + p.y * 3, p.z * 9, seed: seed);
    final vein = math.sin(27 * p.y + 4 * p.x + grain * 2);
    final color =
        mix(
          Vector3(.63, .73, .84),
          Vector3.all(1),
          smooth(.14, .84, t + .052 * vein),
        ) *
        (.89 + .12 * grain + .035 * vein);
    positions.addAll(p.storage);
    normals.addAll(n.storage);
    colors.addAll([...color.storage, 1]);
    uv.addAll([p.x * .66, p.z * .66 + .21 * p.y]);
  }

  for (var ring = 0; ring < rings; ring++) {
    for (var side = 0; side < sides; side++) {
      final across = corner(ring, side + 1) - corner(ring, side - 1);
      final along =
          corner(math.min(rings - 1, ring + 1), side) -
          corner(math.max(0, ring - 1), side);
      var normal = along.cross(across).normalized();
      if (ring == 0) {
        normal = mix(normal, Vector3(0, -1, 0), .37).normalized();
      } else if (ring == rings - 1) {
        normal = mix(normal, Vector3(0, 1, 0), .67).normalized();
      }
      vertex(corner(ring, side), normal, ring / (rings - 1));
      if (ring < rings - 1) {
        final a = ring * sides + side;
        final b = ring * sides + (side + 1) % sides;
        indices.addAll([a, a + sides, b, b, a + sides, b + sides]);
      }
    }
  }
  final bottom = rings * sides;
  final top = bottom + 1;
  vertex(Vector3(0, -.96, 0), Vector3(0, -1, 0), 0);
  vertex(Vector3(.22, 1.01, -.22), Vector3(0, 1, 0), 1);
  for (var side = 0; side < sides; side++) {
    final next = (side + 1) % sides;
    final last = (rings - 1) * sides;
    indices.addAll([bottom, side, next, top, last + next, last + side]);
  }
  return MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    normals: Float32List.fromList(normals),
    colors: Float32List.fromList(colors),
    texCoords: Float32List.fromList(uv),
    indices: Uint32List.fromList(indices),
  );
}

Geometry _polarSurface({
  required Vector3 Function(double angle, double radius) point,
  required Vector3 Function(Vector3 point) normal,
  required Vector3 Function(Vector3 point) pigment,
  int spokes = 112,
  int rings = 23,
  double uvScale = 1,
}) {
  final positions = <double>[];
  final normals = <double>[];
  final colors = <double>[];
  final uv = <double>[];
  final indices = <int>[];
  for (var radial = 0; radial <= rings; radial++) {
    for (var side = 0; side < spokes; side++) {
      final p = point(2 * math.pi * side / spokes, radial / rings);
      positions.addAll(p.storage);
      normals.addAll(normal(p).storage);
      colors.addAll([...pigment(p).storage, 1]);
      uv.addAll([p.x * uvScale, p.z * uvScale]);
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
    texCoords: Float32List.fromList(uv),
    indices: Uint32List.fromList(indices),
  );
}

PhysicallyBasedMaterial _paint(Vector3 c, double roughness) =>
    PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(c.x, c.y, c.z, 1)
      ..metallicFactor = 0
      ..roughnessFactor = roughness;
