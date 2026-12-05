import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:scene_groom/scene_groom.dart' show GroomClearance;
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import '../fur_strands_geometry.dart' show FittedFurStrands, fitFurStrands;
import 'eyes.dart';
import 'groom.dart' show ellipsoid, eyeClearance, mix, smooth;

/// The upright sculpt supplies the surface for the eyes, mouth and groom.
class SealSculpt {
  static const eyeX = .228, eyeY = 1.275, eyeTurn = .30;
  static const eyeWidth = .147, eyeHeight = .157;
  static const noseY = 1.110, mouthY = .950;
  static const _center = .887, _halfHeight = .925;
  static final _eyePosition = facePoint(eyeX, eyeY);
  static final _clearanceVolume = GroomClearance(_clearance, maximumStep: .008);
  static final _up = Vector3(0, 1, 0);
  static final _velvetRotation = Quaternion.axisAngle(
    Vector3(-.41, .32, .76).normalized(),
    .83,
  );
  static final _guardRotation = Quaternion.axisAngle(
    Vector3(.5, .7, .3).normalized(),
    .61,
  );
  static final _fillRotation = Quaternion.axisAngle(
    Vector3(.34, .89, -.21).normalized(),
    .39,
  );

  static final mesh = ellipsoid(
    steps: 140,
    bands: 125,
    point: point,
    normal: normal,
    pigment: (d) => pigment(point(d)),
  );

  static Vector3 point(Vector3 d) {
    final y = _center + _halfHeight * d.y;
    final shape = _profile(y);
    final x = d.x * shape.width;
    final z = shape.center + d.z * shape.depth;
    return Vector3(x, y, z + _faceOffset(x, y, d.z));
  }

  static ({double width, double depth, double center}) _profile(double y) {
    final crown = _bell(y - 1.35, .50);
    final belly = _bell(y - .50, .42);
    return (
      width: .563 + .216 * crown + .049 * belly,
      depth: .405 + .15 * crown + .065 * belly,
      center: -.075 + .20 * crown,
    );
  }

  static double _faceOffset(double x, double y, double front) {
    final pad = _bell(x.abs() - .098, .116) * _bell(y - 1.086, .071);
    final eye = _bell(x.abs() - eyeX, .154) * _bell(y - eyeY, .156);
    final mouth = 1 - smooth(.20, 1.16, _mouthDistance(x, y));
    return smooth(.37, .82, front) * (.132 * pad - .060 * eye - .115 * mouth);
  }

  static Vector3 facePoint(double x, double y) {
    final p = _profile(y);
    final u = (y - _center) / _halfHeight;
    final front = math.sqrt(
      math.max(0, 1 - u * u - x * x / (p.width * p.width)),
    );
    return Vector3(x, y, p.center + front * p.depth + _faceOffset(x, y, front));
  }

  static double _mouthDistance(double x, double y) {
    final u = x / .187;
    final center = mouthY + .031 * u * u;
    final v = (y - center) / (y > center ? .071 : .100);
    return math.sqrt(u * u + v * v);
  }

  static Vector3 mouthPoint(double angle, double radius, double lift) {
    final u = math.cos(angle) * radius;
    final v = math.sin(angle) * radius;
    final point = facePoint(
      .187 * u,
      mouthY + .031 * u * u + (v > 0 ? .071 : .100) * v,
    );
    point.z += lift;
    return point;
  }

  static Vector3 normal(Vector3 d) {
    final axis = d.y.abs() < .90 ? _up : Vector3(1, 0, 0);
    final across = axis.cross(d).normalized() * .0025;
    final along = d.cross(across);
    final du =
        point((d + across).normalized()) - point((d - across).normalized());
    final dv =
        point((d + along).normalized()) - point((d - along).normalized());
    return du.cross(dv).normalized();
  }

  static Vector3 pigment(Vector3 p) {
    final front = smooth(.18, .52, p.z);
    final muzzle =
        front * _bell(p.x.abs() - .106, .143) * _bell(p.y - 1.09, .09);
    final markings =
        (.033 * math.sin(p.x * 17 + p.z * 24) +
            .034 * math.cos(p.y * 22 + p.z * 13)) *
        (1 - front);
    final back = mix(
      Vector3(.82, .85, .86),
      Vector3(.56, .64, .70),
      .55 * (1 - front),
    );
    return mix(back * (1 + markings), Vector3(.49, .49, .46), .56 * muzzle);
  }

  static List<FittedFurStrands> groom(ByteData fixture) => [
    _layer(fixture, fine: true),
    _layer(fixture, fine: false),
    _layer(fixture, fine: true, regionalFill: true),
    _layer(fixture, fine: true, velvet: true),
  ];

  static FittedFurStrands _layer(
    ByteData fixture, {
    required bool fine,
    bool regionalFill = false,
    bool velvet = false,
  }) {
    return fitFurStrands(
      fixture,
      stride: fine ? 1 : 3,
      sourceRotation: velvet
          ? _velvetRotation
          : (regionalFill ? _fillRotation : (fine ? null : _guardRotation)),
      placement: (root) {
        final d = root.normalized();
        return (position: point(d), normal: normal(d));
      },
      selectRoot: regionalFill || velvet
          ? (root, index) {
              final p = point(root.normalized());
              final random = ((index * 2246822519) & 0xffff) / 65536;
              final coverage = velvet
                  ? .31 + .65 * smooth(.57, 1.24, p.y) * smooth(-.17, .41, p.z)
                  : smooth(.82, 1.26, p.y) * smooth(-.12, .17, p.z);
              return random < coverage;
            }
          : null,
      cutout: (root) => _clearance(point(root.normalized())),
      clearanceVolume: _clearanceVolume,
      fit: (root, index) {
        final d = root.normalized();
        final p = point(d);
        final front = smooth(.32, .62, p.z);
        final seed = ((index * 2654435761) & 0xffff) / 65535;
        final base = pigment(p) * (.91 + .14 * seed);
        final sweep = Vector3(.30 * d.x, -.86, -.24);
        sweep.addScaled(d, -d.dot(sweep));
        return (
          length:
              (velvet ? .30 : (regionalFill ? .39 : (fine ? .47 : .63))) *
              (1 - .30 * front) *
              (.85 + .31 * seed),
          width: (velvet ? .40 : (fine ? .49 : .43)) * (.88 + .23 * seed),
          comb: sweep * (fine ? .22 : .39),
          rootColor: base * .72,
          tipColor: mix(base, Vector3(.93, .95, .96), fine ? .16 : .35),
        );
      },
    );
  }

  /// Art-directed wet pose. Roots stay attached; tips gather into small
  /// tufts and lie closer to the skin. Clearance also gates the wet target.
  static ({Vector3 position, double amount}) wetPose(
    Vector3 root,
    Vector3 point,
    Vector3 normal,
    double tip,
  ) {
    final delta = point - root;
    final down = Vector3(.13 * root.x, -1, -.10);
    down.addScaled(normal, -normal.dot(down));
    final cell = .045;
    final tuft = Vector3(
      ((root.x / cell).floor() + .5) * cell - root.x,
      ((root.y / cell).floor() + .5) * cell - root.y,
      ((root.z / cell).floor() + .5) * cell - root.z,
    );
    tuft.addScaled(normal, -normal.dot(tuft));
    final target = point.clone()
      ..addScaled(normal, -.62 * math.max(0, delta.dot(normal)))
      ..addScaled(down, delta.length * .27 * tip)
      ..addScaled(tuft, .36 * tip * tip);
    final moisture =
        (1 - .78 * smooth(.57, 1.60, root.y)) *
        math.min(
          _clearanceVolume.sampleSegment(point, target),
          _clearance(root),
        );
    return (position: target, amount: moisture);
  }

  static double _clearance(Vector3 p) {
    final eyes = eyeClearance(
      p,
      x: eyeX,
      y: eyeY,
      z: _eyePosition.z,
      turn: eyeTurn,
      width: .169,
      height: .178,
    );
    final front = smooth(.30, .52, p.z);
    final mouth = smooth(1.02, 1.40, _mouthDistance(p.x, p.y));
    final muzzle = _bell(p.x.abs() - .096, .163) * _bell(p.y - 1.093, .074);
    final forwardMouth = smooth(.23, .36, p.z);
    return eyes * (1 - forwardMouth * (1 - mouth)) * (1 - .97 * front * muzzle);
  }
}

double _bell(double x, double spread) => math.exp(-x * x / (spread * spread));

/// Sculpted facial details share the same rest transform as the coat.
class SealFace {
  SealFace(Node parent) {
    final lid = _surface(Vector3(.21, .22, .22), .62);
    final lip = _surface(Vector3(.071, .054, .057), .59);
    final nose = _surface(Vector3(.080, .055, .045), .34)..clearcoat = .16;
    final nostril = _surface(Vector3(.012, .008, .009), .70);
    final follicle = _surface(Vector3(.39, .31, .245), .87);
    final vibrissa = _surface(Vector3(.35, .37, .39), .57);
    final noseBase =
        SealSculpt.facePoint(0, SealSculpt.noseY) + Vector3(0, 0, .023);
    for (final side in const [-1.0, 1.0]) {
      final eyeRoot = Node(name: 'Seal eye socket')
        ..position = SealSculpt.facePoint(
          side * SealSculpt.eyeX,
          SealSculpt.eyeY,
        )
        ..rotation = Quaternion.axisAngle(
          Vector3(0, 1, 0),
          side * SealSculpt.eyeTurn,
        );
      parent.add(eyeRoot);
      final opening = Node(name: 'Seal eyelids');
      eyeRoot.add(opening);
      final eye = CoveEye(cool: true);
      _eyes.add((opening: opening, eye: eye));
      opening.add(
        eye.node
          ..position = Vector3(0, 0, .012)
          ..scale = Vector3(SealSculpt.eyeWidth, SealSculpt.eyeHeight, .064),
      );
      for (final upper in [true, false]) {
        final points = [
          for (var i = 0; i <= 16; i++)
            _lidPoint(i / 16 * math.pi, upper, side),
        ];
        _line(
          opening,
          upper ? 'Upper eyelid' : 'Lower eyelid',
          lid,
          PolylinePath(points),
          upper ? .0044 : .0027,
        );
      }

      final nostrilRoot = noseBase + Vector3(side * .039, .004, .031);
      _oval(
        parent,
        'Nostril',
        nostril,
        nostrilRoot,
        Vector3(.016, .008, .006),
        side * .24,
      );
      final brow = SealSculpt.facePoint(side * .190, 1.524);
      _oval(
        parent,
        'Brow marking',
        follicle,
        brow,
        Vector3(.020, .013, .008),
        side * .25,
      );
      final tooth = SealSculpt.facePoint(side * .100, .978);
      _oval(
        parent,
        'Small milk tooth',
        _surface(Vector3(.82, .77, .68), .42),
        tooth + Vector3(0, 0, .023),
        Vector3(.015, .023, .013),
        side * .14,
      );

      for (var i = 0; i < 6; i++) {
        final offset = i / 5;
        final root = SealSculpt.facePoint(
          side * (.082 + .088 * math.sqrt(offset)),
          1.055 + .048 * offset + .015 * math.sin(i * 2.1),
        );
        _oval(
          parent,
          'Whisker follicle',
          follicle,
          root + Vector3(0, 0, .002),
          Vector3(.0041 - .0014 * offset, .0037, .0028),
          side * .19,
        );
        final reach = .205 + .071 * math.sin(i * .83 + .4);
        final whisker = BezierPath([
          root,
          root + Vector3(side * reach * .34, .021 - .032 * offset, .018),
          root + Vector3(side * reach * .74, .027 - .047 * offset, -.009),
          root + Vector3(side * reach, -.016 - .075 * offset, -.085),
        ]);
        _line(
          parent,
          'Curved whisker',
          vibrissa,
          whisker,
          .0021 - .00061 * offset,
        );
      }
    }

    parent.add(
      Node(name: 'Seal nose', mesh: Mesh(_nose, nose))..position = noseBase,
    );
    parent.add(
      Node(
        name: 'Recessed open mouth',
        mesh: Mesh(_mouthLining(), _surface(Vector3(.014, .006, .010), .85)),
      ),
    );
    final rim = [
      for (var i = 0; i <= 60; i++)
        SealSculpt.mouthPoint(i / 60 * math.pi * 2, 1, .021),
    ];
    _line(parent, 'Soft smile rim', lip, PolylinePath(rim), .006);
    final tongue = SealSculpt.facePoint(0, .893) + Vector3(0, .007, .029);
    _oval(
      parent,
      'Tongue',
      _surface(Vector3(.42, .105, .142), .43),
      tongue,
      Vector3(.079, .032, .027),
      -.07,
    );
  }

  static Geometry _mouthLining() {
    const rings = 10, slices = 60;
    final positions = <double>[...SealSculpt.mouthPoint(0, 0, .018).storage];
    final indices = <int>[];
    for (var ring = 1; ring <= rings; ring++) {
      for (var slice = 0; slice < slices; slice++) {
        final angle = slice * 2 * math.pi / slices;
        positions.addAll(
          SealSculpt.mouthPoint(angle, ring / rings, .018).storage,
        );
        final base = 1 + (ring - 1) * slices;
        final a = base + slice;
        final b = base + (slice + 1) % slices;
        if (ring == 1) {
          indices.addAll([0, a, b]);
        } else {
          indices.addAll([a - slices, a, b, a - slices, b, b - slices]);
        }
      }
    }
    return MeshGeometry.fromArrays(
      positions: Float32List.fromList(positions),
      indices: indices,
    );
  }

  final _eyes = <({Node opening, CoveEye eye})>[];

  void poseEyes(double blink, double look) {
    for (final entry in _eyes) {
      entry.opening.scale = Vector3(1, 1 - blink * .94, 1);
      entry.eye.look(.07 + .24 * look, .025);
    }
  }

  static Vector3 _lidPoint(double angle, bool upper, double side) {
    final c = math.cos(angle);
    final s = math.sin(angle);
    return Vector3(
      SealSculpt.eyeWidth * c,
      (upper ? .157 : -.153) * s + side * c * .004,
      .014 + .005 * s,
    );
  }

  static final _nose = ellipsoid(
    steps: 48,
    bands: 30,
    point: (d) =>
        Vector3(d.x * .088 * (.98 + .39 * d.y), d.y * .053, d.z * .043),
    normal: (d) => Vector3(d.x / .082, d.y / .046, d.z / .036).normalized(),
    pigment: (d) => Vector3.all(
      .81 +
          .16 * smooth(-.65, .90, d.y) +
          .03 * math.sin(d.x * 51) * math.cos(d.y * 44),
    ),
  );

  static void _oval(
    Node parent,
    String name,
    Material material,
    Vector3 position,
    Vector3 scale,
    double yaw,
  ) {
    parent.add(
      Node(name: name, mesh: Mesh(_detailSphere, material))
        ..position = position
        ..scale = scale
        ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), yaw),
    );
  }

  static final _detailSphere = SphereGeometry(
    radius: 1,
    segments: 12,
    rings: 8,
  );

  static void _line(
    Node parent,
    String name,
    Material material,
    ScenePath path,
    double radius,
  ) {
    parent.add(
      Node(
        name: name,
        mesh: Mesh(
          TubeGeometry(
            path,
            radius: radius,
            stations: 12,
            radialSegments: 6,
            caps: false,
          ),
          material,
        ),
      )..shadowCastingMode = ShadowCastingMode.off,
    );
  }

  static PhysicallyBasedMaterial _surface(Vector3 color, double roughness) =>
      PhysicallyBasedMaterial()
        ..baseColorFactor = Vector4(color.x, color.y, color.z, 1)
        ..metallicFactor = 0
        ..roughnessFactor = roughness;
}
