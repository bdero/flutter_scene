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
  double density = 1;
  final List<Node> coatStrands = [];
  final Vector3 tint;

  Node get node => _root;
  late final Node bodyCoat;

  final Node _root = Node(name: 'Chick');
  final Node _body = Node(name: 'Body pivot');
  final Node _head = Node(name: 'Head pivot');
  final List<Node> _wings = [];
  final List<Node> _feet = [];
  final List<Node> _ankles = [];
  final List<Node> _eyes = [];

  void _buildChick() {
    _root.add(_body);
    _body.add(_head);
    _head.position = Vector3(0, 1.25, 0.079);

    final skeleton = Skin()
      ..joints.addAll([_body, _head])
      ..inverseBindMatrices.addAll([
        Matrix4.identity(),
        Matrix4.translationValues(0, -1.25, -0.079),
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
      radius: Vector3(0.121, 0.315, 0.154),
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

    final eyeRadius = Vector3(0.105, 0.118, 0.043);
    final lens = ellipsoid(
      point: (d) => d.clone()..multiply(eyeRadius),
      normal: (d) => Vector3(
        d.x / eyeRadius.x,
        d.y / eyeRadius.y,
        d.z / eyeRadius.z,
      ).normalized(),
      pigment: (d) {
        final pupil = smooth(.67, .85, d.z - .07 * d.x - .09 * d.y);
        final lightEdge = smooth(-.90, .60, -d.y);
        final limbal = smooth(.12, .54, d.z);
        final iris =
            mix(
              Vector3(.028, .017, .013),
              Vector3(.069, .042, .027),
              lightEdge,
            ) *
            (.66 + .34 * limbal);
        return mix(iris, Vector3(.012, .009, .008), pupil);
      },
    );
    final eyeMaterial = _pbr(Vector3.all(1), roughness: .34);
    final socket = _pbr(Vector3(.100, .068, .045), roughness: .69);
    final highlight = UnlitMaterial()
      ..baseColorFactor = Vector4(.93, .95, .96, 1);
    final smallHighlight = UnlitMaterial()
      ..baseColorFactor = Vector4(.32, .36, .44, 1);
    final ankleMaterial = _pbr(Vector3(.087, .068, .059), roughness: .68);

    final footMaterial = _pbr(Vector3.all(1), roughness: 0.58);
    final webbedFoot = _webbedFoot();

    for (final side in const [-1.0, 1.0]) {
      final wingPivot = Node(name: 'Flipper pivot')
        ..position = Vector3(side * 0.437, 0.929, 0.015);
      _body.add(wingPivot);
      _wings.add(wingPivot);
      _attachCoat(
        wingPivot,
        wing,
        Vector3(0, -0.205, 0),
        wisps: 5200,
        seed: side.isNegative ? 92 : 142,
      );

      final eye = Node(name: 'Eye')
        ..position = Vector3(side * .226, -.012, .529)
        ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * .23);
      _head.add(eye);
      _eyes.add(eye);
      _ball(
        eye,
        socket,
        Vector3.zero(),
        Vector3(.108, .122, .036),
      ).shadowCastingMode = ShadowCastingMode.off;
      eye.add(
        Node(mesh: Mesh(lens, eyeMaterial))
          ..position = Vector3(0, 0, 0.004)
          ..shadowCastingMode = ShadowCastingMode.off,
      );
      _ball(
        eye,
        highlight,
        Vector3(-.028, .038, .044),
        Vector3(.017, .020, .003),
      ).shadowCastingMode = ShadowCastingMode.off;
      _ball(
        eye,
        smallHighlight,
        Vector3(.031, -.033, .043),
        Vector3(0.004, 0.005, 0.003),
      ).shadowCastingMode = ShadowCastingMode.off;

      final foot = Node(
        name: 'Webbed foot',
        mesh: Mesh(webbedFoot, footMaterial),
      )..position = Vector3(side * .228, .065, .103);
      final ankle = _ball(
        _root,
        ankleMaterial,
        Vector3(side * .228, .128, .123),
        Vector3(.067, .105, .083),
      );
      _ankles.add(ankle);
      _root.add(foot);
      _feet.add(foot);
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
    final geometry = groom.geometry;
    final fibers = _coatMesh(geometry, _strands, skin);
    coatStrands.add(fibers);
    fibers.mesh!.primitives.single.drawSelector = (_) => density >= 1
        ? MeshDrawSelection.all
        : MeshDrawSelection(
            indexCount: geometry.indexCountForStrands(
              (geometry.strandCount * density).round(),
            ),
          );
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
    final material = _pbr(Vector3.all(1), roughness: 0.45);
    Vector3 warp(Vector3 d) => Vector3(
      d.x * (upper ? 0.114 : 0.101) * (1 - 0.42 * d.z),
      d.y * (upper ? 0.058 : 0.021) - 0.018 * d.z,
      d.z * (upper ? 0.149 : 0.123),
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
          Vector3(.043, .033, .030),
          upper ? Vector3(.131, .103, .080) : Vector3(.109, .075, .052),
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
        return upper ? mix(color, color * 0.55, nostril) : color;
      },
    );
    _head.add(
      Node(mesh: Mesh(geometry, material))
        ..shadowCastingMode = ShadowCastingMode.off
        ..position = Vector3(0, upper ? -0.173 : -0.211, upper ? 0.545 : 0.536),
    );
  }

  /// Keep the feet in root space so the body and head can counter-sway
  /// while a planted foot keeps its independent contact with the snow.
  void pose(
    double time, {
    required double gait,
    required double swing,
    required double flap,
    required double look,
    required List<Vector3> feet,
    required List<double> footPitches,
  }) {
    final cycle = 2 * math.pi * time / 10;
    final breath = math.sin(3 * cycle + .33);
    final wave = (math.sin(9 * cycle) + 1) * .5;
    final blinkDistance = math.min((time - 1.03).abs(), (time - 5.66).abs());
    final blink = 1 - smooth(0, .105, blinkDistance);
    _body.position = Vector3(
      gait * .073,
      -.040 + .008 * breath + swing * .055,
      0,
    );
    _body.rotation = _rotation(-.035 * swing, -.065 * gait, -.15 * gait);
    _body.scale = Vector3(
      1 + breath * .008,
      1 + breath * .012,
      1 + breath * .008,
    );
    _head.rotation = _rotation(
      -.045 + flap * .085 * wave,
      look,
      .065 + .095 * gait,
    );
    for (var index = 0; index < 2; index++) {
      final side = index == 0 ? -1.0 : 1.0;
      _wings[index].rotation = _rotation(
        .10 + gait * side * .17,
        side * -.18,
        side * (.43 + swing * .17 + flap * (.30 + wave * .63)),
      );
      _feet[index]
        ..position = feet[index]
        ..rotation = _rotation(footPitches[index], side * .13, 0);
      final hip = Vector3(
        side * (.218 + .023 * gait),
        .285 + swing * .031,
        .064,
      );
      final heel = feet[index] + Vector3(0, .018, .035);
      final leg = hip - heel;
      _ankles[index]
        ..position = (hip + heel) * .5
        ..scale = Vector3(.071, .034 + leg.length * .57, .086)
        ..rotation = Quaternion.fromTwoVectors(
          Vector3(0, 1, 0),
          leg.normalized(),
        );
      final cheerful = .08 * flap;
      _eyes[index].scale = Vector3(1, 1 - .91 * blink - cheerful, 1);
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
  const lower = 0.122;
  const upper = 1.91;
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
    final body = profile(y - 0.647, 0.525, -0.115);
    final head = profile(y - 1.25, 0.66, -0.10);
    final centerZ = 0.079 * smooth(0.70, 1.17, y);
    return Vector3(
      joinedRadius(body * 0.523, head * 0.666) * math.cos(angle),
      y,
      centerZ + joinedRadius(body * 0.451, head * 0.581) * math.sin(angle),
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
    p.x / 0.666,
    (p.y - 1.25) / 0.66,
    (p.z - 0.079) / 0.581,
  ).normalized();

  return CoatSurface(
    point: point,
    normal: normal,
    pigment: (d) {
      final p = point(d);
      final body = Vector3(
        p.x / 0.523,
        (p.y - 0.647) / 0.525,
        p.z / 0.451,
      ).normalized();
      return mix(
        _bodyPigment(body),
        _headPigment(headDirection(p)),
        smooth(0.89, 1.16, p.y),
      )..multiply(tint);
    },
    length: (d) {
      final p = point(d);
      final face = headDirection(p);
      final eyeDistance = math.sqrt(
        math.pow(face.x.abs() - 0.37, 2) + math.pow(face.y + 0.01, 2),
      );
      final aroundEye =
          (1 - smooth(0.13, 0.33, eyeDistance)) * smooth(0.57, 0.91, face.z);
      final beak =
          (1 - smooth(0.09, 0.29, face.x.abs())) *
          (1 - smooth(0.07, 0.26, (face.y + 0.31).abs())) *
          smooth(0.73, 0.96, face.z);
      final headLength =
          (0.030 + 0.036 * smooth(0.34, 0.93, face.y)) *
          (1 - 0.76 * aroundEye) *
          (1 - 0.70 * beak);
      final torsoLength =
          0.043 +
          0.012 * smooth(0.08, 0.47, p.z) -
          0.026 * (1 - smooth(0.13, 0.45, p.y));
      return torsoLength + (headLength - torsoLength) * smooth(0.84, 1.12, p.y);
    },
    strandClearance: (p) => eyeClearance(
      p,
      x: .226,
      y: 1.25 - .012,
      z: .079 + .529,
      turn: .23,
      width: .115,
      height: .125,
    ),
    headWeight: (d) => smooth(0.82, 1.21, height(d)),
    steps: 76,
    bands: 58,
  );
}

Vector3 _headPigment(Vector3 unit) {
  final x = unit.x.abs();
  final cheek = math.sqrt(
    math.pow((x - 0.285) / 0.46, 2) +
        math.pow((unit.y + 0.125 + x * 0.020) / 0.615, 2),
  );
  final contour =
      0.020 * math.sin(unit.y * 24 + unit.x * 17) +
      0.016 * math.cos(unit.x * 38 - unit.y * 9);
  final mask =
      (1 - smooth(0.81, 1.08, cheek + contour)) * smooth(0.24, 0.58, unit.z);
  final charcoal = mix(
    Vector3(0.085, 0.106, 0.148),
    Vector3(0.191, 0.226, 0.280),
    smooth(-0.8, 0.95, unit.y) * 0.68,
  );
  final cream = mix(
    Vector3(0.72, 0.72, 0.69),
    Vector3(0.96, 0.93, 0.84),
    smooth(-0.4, 0.68, unit.y),
  );
  final cheekCenter =
      math.pow((x - .47) / .16, 2) + math.pow((unit.y + .31) / .14, 2);
  final warmth =
      .35 * math.exp(-cheekCenter.toDouble()) * smooth(.49, .85, unit.z);
  return mix(charcoal, mix(cream, Vector3(.91, .53, .42), warmth), mask);
}

Vector3 _bodyPigment(Vector3 unit) {
  final chest =
      smooth(0.13, 0.91, unit.z) * (0.66 + 0.22 * smooth(-0.7, 0.7, unit.y));
  final shoulder = smooth(-0.8, 0.33, unit.y) * 0.15;
  return mix(
    Vector3(0.17, 0.217, 0.285) * (1 - shoulder),
    Vector3(0.80, 0.82, 0.80),
    chest,
  );
}

Geometry _webbedFoot() {
  const x = .145, y = .053, z = .177;
  return ellipsoid(
    point: (d) {
      final angle = math.atan2(d.x, d.z);
      final fan = smooth(.18, .90, d.z);
      final toes = .019 * math.cos(angle * 12) * fan;
      return Vector3(
        d.x * x * (1 + .38 * d.z),
        d.y * y * (1 - .24 * fan * smooth(0, .35, d.y)) - .012,
        .093 + d.z * z + toes,
      );
    },
    normal: (d) => Vector3(d.x / x, d.y / y, d.z / z).normalized(),
    pigment: (d) => mix(
      Vector3(.057, .044, .042),
      Vector3(.147, .118, .097),
      smooth(-.78, .92, .63 * d.y + .37 * d.z),
    ),
    steps: 56,
    bands: 28,
  );
}
