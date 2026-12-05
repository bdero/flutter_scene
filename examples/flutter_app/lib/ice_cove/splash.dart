import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import 'groom.dart' show smooth;
import 'shore.dart' show waterLevel;

/// A replayable burst with curved water sheets, ballistic beads, and a wake.
/// Position is an absolute function of time so seeking reproduces the splash.
class CoveSplash {
  CoveSplash(double x, double z) {
    node.position = Vector3(x, waterLevel + .017, z);
    final water = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.29, .48, .54, 1)
      ..metallicFactor = .13
      ..roughnessFactor = .15
      ..clearcoat = .41
      ..clearcoatRoughness = .12
      ..emissiveFactor = Vector4(.016, .043, .057, 1);
    _splashSurface = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.35, .59, .66, .64)
      ..metallicFactor = .21
      ..roughnessFactor = .17
      ..clearcoat = .32
      ..alphaMode = AlphaMode.blend
      ..doubleSided = true;
    final beads = Mesh(
      SphereGeometry(radius: 1, segments: 14, rings: 10),
      water,
    );
    final rng = math.Random(216);
    for (var i = 0; i < 38; i++) {
      final angle = i * 2.399963229728653;
      final ray = Vector3(math.cos(angle), 0, math.sin(angle));
      final bead = _child('Airborne water droplet', beads);
      _beads.add((
        node: bead,
        ray: ray,
        delay: .024 + .22 * rng.nextDouble(),
        outward: .66 + .83 * rng.nextDouble(),
        speed: 1.24 + 1.83 * rng.nextDouble(),
        radius: .012 + .027 * rng.nextDouble(),
      ));
    }
    for (var i = 0; i < 8; i++) {
      final yaw = i * math.pi / 4 + .25 * math.sin(i * 2.7 + .25);
      final sheet = _child(
        'Tapered splash sheet',
        Mesh(_sheet(i), _splashSurface),
      );
      sheet.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), yaw);
      _sheets.add((
        node: sheet,
        ray: Vector3(math.sin(yaw), 0, math.cos(yaw)),
        height: .49 + .29 * rng.nextDouble(),
        delay: .052 * rng.nextDouble(),
      ));
    }
    for (var i = 0; i < 3; i++) {
      final material = PhysicallyBasedMaterial()
        ..metallicFactor = .14
        ..roughnessFactor = .24
        ..alphaMode = AlphaMode.blend
        ..doubleSided = true;
      final ring = _child('Broken surface wake', Mesh(_ripple(i), material));
      _rings.add((node: ring, material: material));
    }
  }

  late final PhysicallyBasedMaterial _splashSurface;
  final Node node = Node(name: 'Nori splash');
  final _beads =
      <
        ({
          Node node,
          Vector3 ray,
          double delay,
          double outward,
          double speed,
          double radius,
        })
      >[];
  final _sheets = <({Node node, Vector3 ray, double height, double delay})>[];
  final _rings = <({Node node, PhysicallyBasedMaterial material})>[];

  Node _child(String name, Mesh mesh) {
    final child = Node(name: name, mesh: mesh)
      ..shadowCastingMode = ShadowCastingMode.off;
    node.add(child);
    return child;
  }

  void present(double age) {
    node.visible = age >= 0 && age < 1.88;
    if (!node.visible) return;
    for (final bead in _beads) {
      final t = age - bead.delay;
      final height = bead.speed * t - 3.80 * t * t;
      bead.node.visible = t >= 0 && height >= .014;
      if (!bead.node.visible) continue;
      bead.node.position = bead.ray * (.32 + bead.outward * t)
        ..y = height;
      final direction = bead.ray * bead.outward
        ..y = bead.speed - 7.60 * t;
      final stretch = 1.19 + .27 * direction.length;
      bead.node
        ..scale = Vector3(bead.radius, bead.radius * stretch, bead.radius)
        ..rotation = Quaternion.fromTwoVectors(
          Vector3(0, 1, 0),
          direction.normalized(),
        );
    }
    final sheetOpacity =
        .69 * smooth(0, .11, age) * (1 - smooth(.28, .46, age));
    _splashSurface.baseColorFactor = Vector4(.31, .49, .57, sheetOpacity);
    for (final sheet in _sheets) {
      final t = age - sheet.delay;
      final height = smooth(0, .19, t) * (1 - smooth(.22, .45, t));
      sheet.node.visible = height > .035 && sheetOpacity > .027;
      if (!sheet.node.visible) continue;
      sheet.node
        ..position = sheet.ray * (.32 + .35 * t)
        ..scale = Vector3(.82 + .36 * t, sheet.height * height, .58 + 1.16 * t);
    }
    for (final (index, ring) in _rings.indexed) {
      final t = age - index * .16;
      final alpha = .64 * smooth(0, .15, t) * (1 - smooth(.35, 1.39, t));
      ring.node.visible = alpha > .018;
      if (!ring.node.visible) continue;
      final radius = .28 + .77 * t;
      ring.node
        ..position = Vector3(0, .011 + .003 * index, 0)
        ..scale = Vector3(radius, 1, radius);
      ring.material.baseColorFactor = Vector4(.63, .85, .91, alpha);
    }
  }

  static Geometry _sheet(int index) {
    const rows = 15, columns = 8;
    final positions = <double>[], indices = <int>[], colors = <double>[];
    for (var row = 0; row <= rows; row++) {
      final v = row / rows;
      final width = .173 * (1 - .96 * math.pow(v, 1.11));
      for (var column = 0; column <= columns; column++) {
        final u = column / columns * 2 - 1;
        final tip = .95 + .076 * math.cos(u * 2.8 + index * 1.86);
        final taper = .18 * u * u * smooth(.20, .87, v);
        positions.addAll([
          u * width + .072 * math.sin(index * 2.7) * v * v,
          v * (tip - taper),
          .033 + .41 * v * v + .063 * u * u * (1 - v) + .09 * u * v,
        ]);
        final feather =
            (1 - smooth(.47, 1, u.abs())) *
            smooth(0, .13, v) *
            (1 - smooth(.78, 1, v));
        colors.addAll([1, 1, 1, feather]);
        if (row == rows || column == columns) continue;
        final i = row * (columns + 1) + column;
        final next = i + columns + 1;
        indices.addAll([i, i + 1, next, i + 1, next + 1, next]);
      }
    }
    return MeshGeometry.fromArrays(
      positions: Float32List.fromList(positions),
      colors: Float32List.fromList(colors),
      indices: indices,
    );
  }

  static Geometry _ripple(int index) {
    const segments = 100;
    final positions = <double>[], indices = <int>[];
    final colors = <double>[];
    for (var i = 0; i <= segments; i++) {
      final theta = i / segments * 2 * math.pi;
      final profile =
          .978 +
          .027 * math.sin(5 * theta + index) +
          .019 * math.cos(8 * theta - index);
      final breakUp = smooth(
        -.58,
        .48,
        .65 * math.sin(theta * 6 + index) + .32 * math.cos(theta * 11),
      );
      for (var edge = 0; edge < 3; edge++) {
        final r = profile + (edge - 1) * (.023 + .025 * breakUp);
        positions.addAll([r * math.cos(theta), 0, r * math.sin(theta)]);
        colors.addAll([1, 1, 1, edge == 1 ? .13 + .87 * breakUp : 0]);
        if (i == segments || edge == 2) continue;
        final a = i * 3 + edge;
        indices.addAll([a, a + 3, a + 1, a + 1, a + 3, a + 4]);
      }
    }
    return MeshGeometry.fromArrays(
      positions: Float32List.fromList(positions),
      colors: Float32List.fromList(colors),
      indices: indices,
    );
  }
}
