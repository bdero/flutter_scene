import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import '../fur_strands_geometry.dart' show FittedFurStrands, fitFurStrands;
import 'groom.dart' show ellipsoid, eyeClearance, mix, smooth;

/// A continuous longitudinal sculpt from the tapered rump to the muzzle.
/// The same surface locates the mesh vertices, groom roots, and face details.
class SealSculpt {
  static const eyeX = .212, eyeY = .596, eyeTurn = .32;
  static const _center = -.125, _length = 1.145;
  static final _eyePosition = facePoint(eyeX, eyeY);
  static final _crownAxis = Vector3(0, 1, 0);
  static final _undercoatRotation = Quaternion.axisAngle(
    Vector3(.34, .89, -.21).normalized(),
    .39,
  );
  static final _groomRotation = Quaternion.axisAngle(Vector3(.5, .7, .3), .61);

  static Geometry get mesh => _mesh;
  static final _mesh = ellipsoid(
    steps: 120,
    bands: 101,
    point: point,
    normal: normal,
    pigment: (d) => pigment(point(d)),
  );

  static Vector3 point(Vector3 d) {
    final z = _center + _length * d.z;
    final profile = _profile(z);
    final x = d.x * profile.width;
    final y = profile.center + d.y * profile.height;
    return Vector3(x, y, z + _faceVolume(x, y, z));
  }

  static ({double width, double height, double center}) _profile(double z) {
    final rump = _bell(z + .43, .48);
    final nape = _bell(z - .23, .26);
    final head = _bell(z - .635, .34);
    return (
      width: .557 + .056 * rump - .058 * nape + .180 * head,
      height: .355 - .041 * nape + .231 * head,
      center:
          .356 +
          .116 * head -
          .058 * smooth(.77, 1.02, z) -
          .055 * (1 - smooth(-1.25, -.78, z)),
    );
  }

  static double _faceVolume(double x, double y, double z) {
    final front = smooth(.64, .90, z);
    final pad = _bell(x.abs() - .102, .139) * _bell(y - .403, .081);
    final socket = _bell(x.abs() - eyeX, .128) * _bell(y - eyeY, .101);
    return front * (.074 * pad - .022 * socket);
  }

  static Vector3 facePoint(double x, double y) {
    var lo = .48;
    var hi = _center + _length;
    for (var i = 0; i < 13; i++) {
      final z = (lo + hi) * .5;
      final p = _profile(z);
      final u = (z - _center) / _length;
      final a = x / p.width;
      final b = (y - p.center) / p.height;
      if (u * u + a * a + b * b > 1) {
        hi = z;
      } else {
        lo = z;
      }
    }
    return Vector3(x, y, lo + _faceVolume(x, y, lo));
  }

  static Vector3 normal(Vector3 d) {
    final axis = d.y.abs() < .90 ? _crownAxis : Vector3(1, 0, 0);
    final across = axis.cross(d).normalized() * .0025;
    final along = d.cross(across);
    final du =
        point((d + across).normalized()) - point((d - across).normalized());
    final dv =
        point((d + along).normalized()) - point((d - along).normalized());
    return du.cross(dv).normalized();
  }

  static Vector3 pigment(Vector3 p) {
    final front = smooth(.58, .92, p.z);
    final crown = smooth(.50, .83, p.y);
    final flank = smooth(.22, .58, p.x.abs());
    final muzzle =
        front * _bell(p.x.abs() - .086, .23) * _bell(p.y - .403, .107);
    final orbit =
        front * _bell(p.x.abs() - eyeX, .118) * _bell(p.y - eyeY, .096);
    final backing = mix(
      Vector3(.80, .77, .70),
      Vector3(.46, .52, .57),
      (.76 * crown + .24 * flank) * (1 - .42 * front),
    );
    final clouds =
        .59 * math.sin(p.z * 16 + 1.7 * math.sin(p.x * 12)) +
        .34 * math.cos(p.x * 24 - p.y * 22 + p.z * 16);
    final spots =
        .37 * math.cos(p.z * 51 + p.y * 23) +
        .49 * math.sin(p.x * 32 - p.z * 17);
    final flecks =
        (.15 * smooth(.38, .82, clouds) + .086 * smooth(.69, .85, spots)) *
        (1 - front) *
        (.44 + .56 * crown);
    final warmFace = mix(
      backing * (1 - flecks),
      Vector3(.91, .81, .68),
      muzzle * .74,
    );
    return mix(warmFace, Vector3(.48, .43, .38), .28 * orbit);
  }

  static List<FittedFurStrands> groom(
    ByteData fixture, {
    required bool denseUndercoat,
  }) => [
    _layer(fixture, fine: true),
    _layer(fixture, fine: false),
    if (denseUndercoat) _layer(fixture, fine: true, regionalFill: true),
  ];

  static FittedFurStrands _layer(
    ByteData fixture, {
    required bool fine,
    bool regionalFill = false,
  }) {
    final clearance = regionalFill ? _fillClearance : _clearance;
    return fitFurStrands(
      fixture,
      stride: fine ? 1 : 2,
      sourceRotation: regionalFill
          ? _undercoatRotation
          : (fine ? null : _groomRotation),
      placement: (root) {
        final d = root.normalized();
        return (position: point(d), normal: normal(d));
      },
      selectRoot: regionalFill
          ? (root, index) {
              final p = point(root.normalized());
              final random = ((index * 2246822519) & 0xffff) / 65536;
              return random < _fillDensity(p);
            }
          : null,
      cutout: (root) => clearance(point(root.normalized())),
      strandClearance: clearance,
      fit: (root, index) {
        final d = root.normalized();
        final p = point(d);
        final front = smooth(.61, .94, p.z);
        final cheek =
            front * _bell(p.y - .49, .15) * smooth(.14, .30, p.x.abs());
        final seed = ((index * 2654435761) & 0xffff) / 65535;
        final base = pigment(p) * (.90 + .15 * seed);
        final sweep = Vector3(.16 * d.x, -.58, -.83);
        sweep.addScaled(d, -d.dot(sweep));
        return (
          length:
              (regionalFill ? .38 : (fine ? .48 : .88)) *
              (1 - .65 * front) *
              (.84 + .33 * seed + .16 * cheek),
          width: (regionalFill ? .51 : (fine ? .55 : .49)) * (.88 + .23 * seed),
          comb: sweep * (fine ? .23 : .42),
          rootColor: base * .72,
          tipColor: mix(base, Vector3(.96, .91, .84), fine ? .16 : .35),
        );
      },
    );
  }

  static double _fillDensity(Vector3 p) {
    final head = smooth(.23, .53, p.z);
    final crown = head * smooth(.57, .72, p.y);
    final cheek =
        smooth(.48, .70, p.z) *
        smooth(.14, .28, p.x.abs()) *
        smooth(.30, .45, p.y) *
        (1 - smooth(.63, .76, p.y));
    return math.max(crown, cheek);
  }

  static double _fillClearance(Vector3 p) =>
      _clearance(p) *
      eyeClearance(
        p,
        x: eyeX,
        y: eyeY,
        z: _eyePosition.z,
        turn: eyeTurn,
        width: .128,
        height: .103,
      );

  static double _clearance(Vector3 p) {
    final eye = eyeClearance(
      p,
      x: eyeX,
      y: eyeY,
      z: _eyePosition.z,
      turn: eyeTurn,
      width: .108,
      height: .080,
    );
    final muzzle =
        _bell(p.x.abs() - .102, .176) *
        _bell(p.y - .417, .073) *
        smooth(.81, 1.04, p.z);
    final nose =
        _bell(p.x, .089) * _bell(p.y - .472, .056) * smooth(.94, 1.06, p.z);
    return eye * (1 - .85 * muzzle) * (1 - .97 * nose);
  }
}

double _bell(double x, double spread) => math.exp(-x * x / (spread * spread));

/// Sculpted facial details share the same rest transform as the coat.
class SealFace {
  SealFace(Node parent) {
    final eyeball = _surface(Vector3.all(1), .19)
      ..clearcoat = .20
      ..clearcoatRoughness = .19;
    final lid = _surface(Vector3(.29, .225, .185), .66);
    final lip = _surface(Vector3(.17, .105, .086), .76);
    final nose = _surface(Vector3(.080, .055, .045), .34)..clearcoat = .16;
    final nostril = _surface(Vector3(.012, .008, .009), .70);
    final follicle = _surface(Vector3(.39, .31, .245), .87);
    final vibrissa = _surface(Vector3(.77, .73, .65), .61);
    final noseBase = SealSculpt.facePoint(0, .477) + Vector3(0, 0, .013);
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
      _eyes.add(opening);
      opening.add(
        Node(name: 'Iris and cornea', mesh: Mesh(_lens, eyeball))
          ..position = Vector3(0, 0, -.001),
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
      final smile = [for (var i = 0; i <= 10; i++) _mouthPoint(side, i / 10)];
      _line(parent, 'Mouth corner', lip, PolylinePath(smile), .0025);

      for (var i = 0; i < 7; i++) {
        final offset = i / 6;
        final root = SealSculpt.facePoint(
          side * (.087 + .113 * math.sqrt(offset)),
          .369 + .061 * offset + .015 * math.sin(i * 2.1),
        );
        _oval(
          parent,
          'Whisker follicle',
          follicle,
          root + Vector3(0, 0, .002),
          Vector3(.0041 - .0014 * offset, .0037, .0028),
          side * .19,
        );
        final reach = .169 + .059 * math.sin(i * .83 + .4);
        final whisker = BezierPath([
          root,
          root + Vector3(side * reach * .34, .021 - .032 * offset, .018),
          root + Vector3(side * reach * .74, .027 - .047 * offset, -.009),
          root + Vector3(side * reach, .005 - .057 * offset, -.053),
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
    final philtrum = [
      for (var i = 0; i <= 6; i++)
        SealSculpt.facePoint(0, .448 - i * .0093) + Vector3(0, 0, .003),
    ];
    _line(parent, 'Philtrum', lip, PolylinePath(philtrum), .0028);
  }

  final _eyes = <Node>[];

  void blink(double amount) {
    for (final eye in _eyes) {
      eye.scale = Vector3(1, 1 - amount * .94, 1);
    }
  }

  static Vector3 _lidPoint(double angle, bool upper, double side) {
    final c = math.cos(angle);
    final s = math.sin(angle);
    return Vector3(
      .106 * c,
      (upper ? .081 : -.073) * s + side * c * .004,
      .003 + .004 * s,
    );
  }

  static Vector3 _mouthPoint(double side, double u) {
    final x = side * .148 * u;
    final y = .392 - .020 * math.sin(math.pi * u) + .012 * u;
    return SealSculpt.facePoint(x, y) + Vector3(0, 0, .0027);
  }

  static final _lens = ellipsoid(
    steps: 54,
    bands: 34,
    point: (d) => Vector3(d.x * .104, d.y * .079, d.z * .044),
    normal: (d) => Vector3(d.x / .104, d.y / .079, d.z / .044).normalized(),
    pigment: (d) {
      final radius = math.sqrt(
        (d.x - .035) * (d.x - .035) + (d.y - .08) * (d.y - .08),
      );
      final iris = smooth(.38, .72, radius) * (1 - smooth(.79, .98, radius));
      final amber = mix(
        Vector3(.051, .027, .016),
        Vector3(.20, .099, .039),
        smooth(-.39, .82, -d.y),
      );
      final radialGrain =
          .90 + .10 * math.cos(53 * math.atan2(d.y - .08, d.x - .035));
      return mix(Vector3(.008, .005, .0045), amber, iris * radialGrain);
    },
  );

  static final _nose = ellipsoid(
    steps: 48,
    bands: 30,
    point: (d) =>
        Vector3(d.x * .082 * (.98 + .39 * d.y), d.y * .046, d.z * .036),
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
