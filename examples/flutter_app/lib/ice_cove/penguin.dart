import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart'
    show Matrix4, Quaternion, Vector3, Vector4;

import 'groom.dart';

class Penguin {
  Penguin(
    this._skin,
    this._undercoat,
    this._strands, {
    required this.detail,
    required this.tint,
  }) {
    _buildChick();
  }

  final PreprocessedMaterial _skin;
  final PreprocessedMaterial _undercoat;
  final PreprocessedMaterial _strands;
  final double detail;
  final Vector3 tint;

  Node get node => _root;
  late final Node bodyCoat;

  final Node _root = Node(name: 'Chick');
  final Node _body = Node(name: 'Body pivot');
  final Node _head = Node(name: 'Head pivot');
  final List<Node> _wings = [];
  final List<Node> _feet = [];
  final List<Node> _eyes = [];

  void _buildChick() {
    _root.add(_body);
    _body.add(_head);
    _head.position = Vector3(0, 1.61, 0.055);

    final skeleton = Skin()
      ..joints.addAll([_body, _head])
      ..inverseBindMatrices.addAll([
        Matrix4.identity(),
        Matrix4.translationValues(0, -1.61, -0.055),
      ]);
    bodyCoat = _attachCoat(
      _body,
      _chickSurface(tint),
      Vector3.zero(),
      wisps: 69600,
      seed: 198,
      skin: skeleton,
    );

    final wing = CoatSurface.ellipsoid(
      radius: Vector3(0.121, 0.386, 0.176),
      taper: 0.35,
      steps: 38,
      bands: 29,
      pigment: (unit) => mix(
        mix(
          Vector3(0.115, 0.146, 0.169),
          Vector3(0.28, 0.32, 0.35),
          smooth(-0.4, 0.83, unit.z),
        ),
        _bodyPigment(Vector3(0.75, 0.42, unit.z * 0.55)),
        smooth(0.16, 0.89, unit.y),
      ),
      length: (unit) =>
          (0.031 + 0.015 * smooth(-0.95, 0.28, unit.y)) *
          (1 - 0.61 * smooth(0.32, 0.96, unit.y)),
    );

    final eyeRadius = Vector3(0.092, 0.106, 0.055);
    final lens = ellipsoid(
      point: (d) => d.clone()..multiply(eyeRadius),
      normal: (d) => Vector3(
        d.x / eyeRadius.x,
        d.y / eyeRadius.y,
        d.z / eyeRadius.z,
      ).normalized(),
      pigment: (d) {
        final pupil = smooth(0.61, 0.81, d.z + (d.y - d.x) * 0.09);
        final lightEdge = smooth(-0.2, 0.64, d.z);
        final radial = math.sin(math.atan2(d.y, d.x) * 23) * 0.14;
        return mix(
          Vector3(0.042, 0.026, 0.020) * (0.65 + lightEdge + radial),
          Vector3(0.009, 0.011, 0.014),
          pupil,
        );
      },
    );
    final eyeMaterial = _pbr(Vector3.all(1), roughness: 0.28);
    final socket = _pbr(Vector3(0.043, 0.044, 0.044), roughness: 0.78);
    final highlight = UnlitMaterial()
      ..baseColorFactor = Vector4(0.61, 0.69, 0.77, 1);
    final smallHighlight = UnlitMaterial()
      ..baseColorFactor = Vector4(0.18, 0.24, 0.29, 1);
    final footMaterial = _pbr(Vector3(0.115, 0.113, 0.109), roughness: 0.76);
    final toeMaterial = _pbr(Vector3(0.139, 0.131, 0.122), roughness: 0.78);

    for (final side in const [-1.0, 1.0]) {
      final wingPivot = Node(name: 'Flipper pivot')
        ..position = Vector3(side * 0.471, 1.138, -0.007);
      _body.add(wingPivot);
      _wings.add(wingPivot);
      _attachCoat(
        wingPivot,
        wing,
        Vector3(0, -0.257, 0),
        wisps: 5200,
        seed: side.isNegative ? 92 : 142,
      );

      final eye = Node(name: 'Eye')
        ..position = Vector3(side * 0.283, 0.060, 0.516)
        ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * 0.31);
      _head.add(eye);
      _eyes.add(eye);
      _ball(
        eye,
        socket,
        Vector3.zero(),
        Vector3(0.098, 0.111, 0.044),
      ).shadowCastingMode = ShadowCastingMode.off;
      eye.add(
        Node(mesh: Mesh(lens, eyeMaterial))
          ..position = Vector3(0, 0, 0.004)
          ..shadowCastingMode = ShadowCastingMode.off,
      );
      _ball(
        eye,
        highlight,
        Vector3(-0.026, 0.034, 0.054),
        Vector3(0.012, 0.015, 0.004),
      ).shadowCastingMode = ShadowCastingMode.off;
      _ball(
        eye,
        smallHighlight,
        Vector3(0.027, -0.032, 0.052),
        Vector3(0.004, 0.005, 0.003),
      ).shadowCastingMode = ShadowCastingMode.off;

      final foot = Node(name: 'Foot pivot')
        ..position = Vector3(side * 0.245, 0.071, 0.192);
      _root.add(foot);
      _feet.add(foot);
      _ball(
        foot,
        footMaterial,
        Vector3(0, .050, -.025),
        Vector3(.081, .092, .074),
      );
      _ball(
        foot,
        footMaterial,
        Vector3(0, 0.0, 0.052),
        Vector3(0.142, 0.063, 0.190),
      );
      for (var toe = -1; toe <= 1; toe++) {
        final digit = _ball(
          foot,
          toeMaterial,
          Vector3(toe * 0.077, -0.009, 0.156 - toe.abs() * 0.026),
          Vector3(0.057, 0.042, 0.114),
        );
        digit.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), toe * 0.20);
      }
    }

    _beak(upper: false);
    _beak(upper: true);
    final tail = _attachCoat(
      _body,
      CoatSurface.ellipsoid(
        radius: Vector3(0.215, 0.104, 0.268),
        pigment: (unit) => mix(
          Vector3(0.12, 0.155, 0.181),
          Vector3(0.20, 0.24, 0.28),
          smooth(-0.86, 0.76, unit.z),
        ),
        length: (unit) => 0.024 + 0.017 * smooth(-0.9, 0.75, unit.z),
        steps: 34,
        bands: 23,
      ),
      Vector3(0, 0.32, -0.372),
      wisps: 2450,
      seed: 44,
    );
    tail.rotation = Quaternion.axisAngle(Vector3(1, 0, 0), 0.26);
  }

  Node _attachCoat(
    Node parent,
    CoatSurface surface,
    Vector3 position, {
    required int wisps,
    required int seed,
    Skin? skin,
  }) {
    final part = Node()..position = position;
    parent.add(part);
    part.add(Node(mesh: Mesh(surface.skin(), _skin))..skin = skin);
    final groom = surface.flyaways((wisps * detail).round(), seed);
    final undercoat = _coatMesh(
      surface.undercoat(groom.light),
      _undercoat,
      skin,
    );
    final fibers = _coatMesh(groom.geometry, _strands, skin);
    part
      ..add(undercoat)
      ..add(fibers);
    return part;
  }

  Node _coatMesh(Geometry geometry, Material material, Skin? skin) =>
      Node(mesh: Mesh(geometry, material))
        ..skin = skin
        ..shadowCastingMode = ShadowCastingMode.off;

  void _beak({required bool upper}) {
    final material = _pbr(Vector3.all(1), roughness: 0.55);
    Vector3 warp(Vector3 d) => Vector3(
      d.x * (upper ? 0.107 : 0.094) * (1 - 0.57 * d.z),
      d.y * (upper ? 0.054 : 0.030) - 0.038 * d.z,
      d.z * (upper ? 0.160 : 0.145),
    );

    final geometry = ellipsoid(
      steps: 52,
      bands: 29,
      point: warp,
      normal: (d) => Vector3(
        d.x / 0.10,
        d.y / (upper ? 0.054 : 0.030),
        d.z / 0.172,
      ).normalized(),
      pigment: (d) {
        final glint = smooth(-0.5, 1, d.y) * (0.74 + 0.26 * d.z);
        final color = mix(
          Vector3(0.040, 0.046, 0.055),
          upper ? Vector3(0.205, 0.140, 0.095) : Vector3(0.145, 0.110, 0.083),
          glint,
        );
        final nostril =
            (1 -
                smooth(
                  0.36,
                  1.15,
                  math.pow((d.x.abs() - 0.48) / 0.07, 2).toDouble() +
                      math.pow((d.z - 0.39) / 0.13, 2).toDouble(),
                )) *
            smooth(0.38, 0.6, d.y);
        return upper ? mix(color, color * 0.19, nostril) : color;
      },
    );
    _head.add(
      Node(mesh: Mesh(geometry, material))
        ..shadowCastingMode = ShadowCastingMode.off
        ..position = Vector3(0, upper ? -0.159 : -0.199, upper ? 0.614 : 0.599),
    );
  }

  /// Pose the skinned groom at a point in the cove's ten-second loop.
  void pose(
    double time, {
    required double offset,
    required double steps,
    required double flap,
    required double look,
  }) {
    final cycle = 2 * math.pi * time / 10;
    final step = math.sin(4 * cycle + offset);
    final breath = math.sin(3 * cycle + offset);
    final wave = (math.sin(9 * cycle + offset) + 1) * 0.5;
    final blink = math.pow((math.cos(2 * cycle + offset + 1.2) + 1) * 0.5, 720);
    final lean = math.sin(2 * cycle + offset) * 0.033 + step * steps * 0.135;
    final lift =
        0.010 * breath +
        steps * (0.023 + step.abs() * 0.065) +
        flap * wave * 0.026;
    _body.position = Vector3(lean * 0.24, lift, 0);
    _body.rotation = _rotation(0, step * steps * 0.14, lean);
    _body.scale = Vector3(
      1 + breath * .007,
      1 + breath * .014,
      1 + breath * .008,
    );
    _head.rotation = _rotation(
      math.sin(2 * cycle + offset) * .056 + flap * math.cos(9 * cycle) * .05,
      look + math.sin(cycle + offset) * .13,
      math.sin(2 * cycle + .4 + offset) * .092,
    );
    for (var index = 0; index < 2; index++) {
      final side = index == 0 ? -1.0 : 1.0;
      final stride = (step * -side).clamp(0, 1) * steps;
      _wings[index].rotation = _rotation(
        .04 + step * side * steps * .105,
        side * -.14,
        side * (.33 + steps * .10 + flap * (.20 + wave * .86)),
      );
      _feet[index].position = Vector3(
        side * .245,
        .075 + stride * .114,
        .192 + stride * .12,
      );
      _feet[index].rotation = _rotation(
        stride * -.51,
        side * .14,
        side * lean * .35,
      );
      _eyes[index].scale = Vector3(1, 1 - .93 * blink.toDouble(), 1);
    }
  }
}

Quaternion _rotation(double x, double y, double z) =>
    Quaternion.axisAngle(Vector3(0, 1, 0), y) *
    Quaternion.axisAngle(Vector3(0, 0, 1), z) *
    Quaternion.axisAngle(Vector3(1, 0, 0), x);

PhysicallyBasedMaterial _pbr(Vector3 color, {required double roughness}) =>
    PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(color.x, color.y, color.z, 1)
      ..roughnessFactor = roughness
      ..metallicFactor = 0;

Node _ball(
  SceneGraph parent,
  Material material,
  Vector3 position,
  Vector3 scale,
) {
  final node = Node(mesh: Mesh(SphereGeometry(radius: 1), material))
    ..position = position
    ..scale = scale;
  parent.add(node);
  return node;
}

/// Merges the two ellipsoid profiles before generating the groom. The smooth
/// cross-section and shared skin weights carry the coat through head turns.
CoatSurface _chickSurface(Vector3 tint) {
  const lower = 0.114;
  const upper = 2.207;
  double height(Vector3 d) => lower + (d.y + 1) * 0.5 * (upper - lower);

  double profile(double y, double radiusY, double taper) {
    final u = ((y) / radiusY).clamp(-1.0, 1.0);
    return math.sqrt(math.max(0, 1 - u * u)) * (1 + taper * u);
  }

  double joinedRadius(double body, double head) {
    const blend = 0.212;
    final overlap = math.max(0, blend - (body - head).abs());
    final radius = math.max(body, head);
    return radius +
        overlap * overlap / (4 * blend) * smooth(0.01, 0.13, radius);
  }

  Vector3 point(Vector3 d) {
    final y = height(d);
    final angle = math.atan2(d.z, d.x);
    final body = profile(y - 0.825, 0.711, -0.115);
    final head = profile(y - 1.61, 0.597, -0.10);
    final centerZ = 0.055 * smooth(1.09, 1.49, y);
    return Vector3(
      joinedRadius(body * 0.643, head * 0.644) * math.cos(angle),
      y,
      centerZ + joinedRadius(body * 0.502, head * 0.585) * math.sin(angle),
    );
  }

  Vector3 unitAt(double theta, double phi) => Vector3(
    math.sin(theta) * math.cos(phi),
    math.cos(theta),
    math.sin(theta) * math.sin(phi),
  );

  Vector3 normal(Vector3 d) {
    if (d.y.abs() >= 0.99999) return Vector3(0, d.y.sign, 0);
    final theta = math.acos(d.y);
    final phi = math.atan2(d.z, d.x);
    final across =
        point(unitAt(theta, phi + 0.003)) - point(unitAt(theta, phi - 0.003));
    final along =
        point(unitAt(theta + 0.003, phi)) - point(unitAt(theta - 0.003, phi));
    return across.cross(along).normalized();
  }

  Vector3 headDirection(Vector3 p) => Vector3(
    p.x / 0.644,
    (p.y - 1.61) / 0.597,
    (p.z - 0.055) / 0.585,
  ).normalized();

  return CoatSurface(
    point: point,
    normal: normal,
    pigment: (d) {
      final p = point(d);
      final body = Vector3(
        p.x / 0.643,
        (p.y - 0.825) / 0.711,
        p.z / 0.502,
      ).normalized();
      return mix(
        _bodyPigment(body),
        _headPigment(headDirection(p)),
        smooth(1.10, 1.49, p.y),
      )..multiply(tint);
    },
    length: (d) {
      final p = point(d);
      final face = headDirection(p);
      final eyeDistance = math.sqrt(
        math.pow(face.x.abs() - 0.44, 2) + math.pow(face.y - 0.083, 2),
      );
      final aroundEye =
          (1 - smooth(0.15, 0.32, eyeDistance)) * smooth(0.57, 0.91, face.z);
      final beak =
          (1 - smooth(0.09, 0.29, face.x.abs())) *
          (1 - smooth(0.07, 0.26, (face.y + 0.31).abs())) *
          smooth(0.73, 0.96, face.z);
      final headLength =
          (0.047 + 0.012 * smooth(0.39, 0.93, face.y)) *
          (1 - 0.76 * aroundEye) *
          (1 - 0.70 * beak);
      final torsoLength =
          0.065 +
          0.012 * smooth(0.08, 0.47, p.z) -
          0.026 * (1 - smooth(0.13, 0.45, p.y));
      return torsoLength + (headLength - torsoLength) * smooth(1.09, 1.51, p.y);
    },
    headWeight: (d) => smooth(1.04, 1.44, height(d)),
    steps: 76,
    bands: 58,
  );
}

Vector3 _headPigment(Vector3 unit) {
  final x = unit.x.abs();
  final cheek = math.sqrt(
    math.pow((x - 0.37) / 0.49, 2) +
        math.pow((unit.y + 0.205 + x * 0.020) / 0.614, 2),
  );
  final contour =
      0.020 * math.sin(unit.y * 24 + unit.x * 17) +
      0.016 * math.cos(unit.x * 38 - unit.y * 9);
  final mask =
      (1 - smooth(0.81, 1.08, cheek + contour)) * smooth(0.24, 0.58, unit.z);
  final charcoal = mix(
    Vector3(0.060, 0.072, 0.087),
    Vector3(0.135, 0.149, 0.168),
    smooth(-0.8, 0.95, unit.y) * 0.68,
  );
  final cream = mix(
    Vector3(0.54, 0.55, 0.55),
    Vector3(0.78, 0.765, 0.72),
    smooth(-0.4, 0.68, unit.y),
  );
  return mix(charcoal, cream, mask);
}

Vector3 _bodyPigment(Vector3 unit) {
  final chest =
      smooth(0.13, 0.91, unit.z) * (0.66 + 0.22 * smooth(-0.7, 0.7, unit.y));
  final shoulder = smooth(-0.8, 0.33, unit.y) * 0.15;
  return mix(
    Vector3(0.22, 0.264, 0.306) * (1 - shoulder),
    Vector3(0.54, 0.575, 0.60),
    chest,
  );
}
