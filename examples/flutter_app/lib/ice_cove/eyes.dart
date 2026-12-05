import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import 'groom.dart' show ellipsoid, mix, smooth;

/// A dark pupil, a textured iris, and a glossy cornea over a rounded globe.
/// The globe turns within its socket while the small softbox reflections stay
/// in place on the cornea's surface.
class CoveEye {
  CoveEye({required bool cool})
    : _globe = Node(
        name: 'Textured iris and pupil',
        mesh: Mesh(cool ? _sealIris : _penguinIris, _cornea),
      ) {
    node.add(_globe);
    _catchlight(-.32, .39, .142, .091, -.39, bright: true);
    _catchlight(.32, -.38, .069, .037, -.46, bright: false);
  }

  final Node node = Node(name: 'Glossy eye');
  final Node _globe;

  void look(double horizontal, double vertical) {
    _globe.rotation =
        Quaternion.axisAngle(Vector3(0, 1, 0), horizontal) *
        Quaternion.axisAngle(Vector3(1, 0, 0), -vertical);
  }

  void _catchlight(
    double x,
    double y,
    double width,
    double height,
    double rotation, {
    required bool bright,
  }) {
    final z = math.sqrt(1 - x * x - y * y);
    final normal = Vector3(x, y, z);
    final light = bright ? _keyReflection : _fillReflection;
    node.add(
      Node(name: 'Corneal reflection', mesh: Mesh(_reflection, light))
        ..position = normal * 1.004
        ..rotation =
            Quaternion.fromTwoVectors(Vector3(0, 0, 1), normal) *
            Quaternion.axisAngle(Vector3(0, 0, 1), rotation)
        ..scale = Vector3(width, height, .025)
        ..shadowCastingMode = ShadowCastingMode.off,
    );
  }

  static final _cornea = PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4.all(1)
    ..roughnessFactor = .19
    ..metallicFactor = 0
    ..clearcoat = .28
    ..clearcoatRoughness = .19;
  static final _reflection = SphereGeometry(radius: 1, segments: 18, rings: 12);
  static final _keyReflection = PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4(.58, .69, .79, 1)
    ..emissiveFactor = Vector4(.87, .92, .99, 1)
    ..roughnessFactor = .71;
  static final _fillReflection = PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4(.14, .20, .25, 1)
    ..emissiveFactor = Vector4(.18, .24, .33, 1)
    ..roughnessFactor = .79;

  static final _sealIris = _globeGeometry(cool: true);
  static final _penguinIris = _globeGeometry(cool: false);

  static Geometry _globeGeometry({required bool cool}) => ellipsoid(
    steps: 100,
    bands: 90,
    point: (d) => d,
    normal: (d) => d,
    pigment: (d) {
      final r = math.sqrt(d.x * d.x + d.y * d.y);
      final a = math.atan2(d.y, d.x);
      final pupil = smooth(cool ? .53 : .51, cool ? .60 : .58, r);
      final irisEdge = 1 - smooth(.76, .93, r);
      final streaks =
          .85 + .15 * math.sin(35 * a + 8.2 * r) * math.cos(53 * a - 13 * r);
      final lower = smooth(-.41, .67, -d.y);
      final iris = mix(
        cool ? Vector3(.023, .048, .073) : Vector3(.107, .050, .022),
        cool ? Vector3(.110, .178, .220) : Vector3(.173, .081, .040),
        lower,
      );
      final pupilColor = Vector3(.006, .008, .013);
      final limbus = cool
          ? Vector3(.014, .022, .032)
          : Vector3(.031, .019, .015);
      final globe = mix(
        pupilColor,
        mix(limbus, iris * streaks, irisEdge),
        pupil,
      );
      return d.z <= 0 ? limbus : globe;
    },
  );
}
