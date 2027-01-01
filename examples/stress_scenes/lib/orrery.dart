import 'dart:math' as math;
import 'package:scene3d/scene.dart';
import 'package:vector_math/vector_math.dart';

/// An animated brass orrery, built entirely from Scene primitives.
class Orrery {
  final scene = Scene();
  final camera = PerspectiveCamera(
    position: Vector3(0, 3.55, 6.95),
    target: Vector3(0, -.53, 0),
    fovRadiansY: .655,
  );
  final rings = <Node>[];
  final satellites = <Node>[];

  PhysicallyBasedMaterial finish(
    double r,
    double g,
    double b,
    double metal,
    double roughness,
  ) => PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4(r, g, b, 1)
    ..vertexColorWeight = 0
    ..metallicFactor = metal
    ..roughnessFactor = roughness;

  Orrery() {
    final brass = finish(.97, .54, .15, .86, .27);
    final jade = finish(.015, .38, .43, .48, .21);
    final enamel = finish(.025, .055, .092, .50, .29);
    final ivory = finish(1, .84, .59, .22, .21);
    final vermilion = finish(.92, .10, .032, .17, .23);
    final floor = finish(.012, .025, .048, .12, .58);
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(
            intensity: 3.3,
            castsShadow: true,
            shadowMaxDistance: 12,
            shadowCascadeCount: 1,
            shadowMapResolution: 1024,
            shadowSoftness: .05,
          ),
          Vector3(.58, -1, -.38),
        ),
      ),
    );
    void mount(Geometry geometry, Material material, double y) {
      scene.add(
        Node(mesh: Mesh(geometry, material))..position = Vector3(0, y, 0),
      );
    }

    void disc(double radius, double y, double height, Material material) =>
        mount(
          CylinderGeometry(
            topRadius: radius,
            bottomRadius: radius,
            height: height,
            radialSegments: 96,
          ),
          material,
          y,
        );
    mount(PlaneGeometry(width: 120, depth: 120), floor, -2.14);
    disc(1.43, -2.02, .24, enamel);
    disc(1.44, -1.96, .035, brass);
    disc(1.31, -1.86, .10, brass);
    disc(1.28, -1.81, .06, enamel);
    disc(.41, -1.735, .095, brass);
    disc(.32, -1.65, .10, enamel);
    disc(.075, -1.00, 1.25, brass);
    mount(SphereGeometry(radius: .71, segments: 80, rings: 48), jade, 0);
    for (final y in [-.42, -.22, 0.0, .22, .42]) {
      mount(
        TorusGeometry(
          radius: math.sqrt(.71 * .71 - y * y),
          tubeRadius: y == 0 ? .019 : .008,
          radialSegments: 96,
        ),
        brass,
        y,
      );
    }
    mount(SphereGeometry(radius: .095), brass, .72);
    for (var i = 0; i < 3; i++) {
      final radius = 1.02 + i * .34;
      final ring = Node(
        mesh: Mesh(
          TorusGeometry(radius: radius, tubeRadius: .023, radialSegments: 128),
          brass,
        ),
      );
      rings.add(ring);
      final moon = Node(
        mesh: Mesh(
          SphereGeometry(radius: [.165, .19, .14][i], segments: 48, rings: 32),
          [ivory, vermilion, jade][i],
        ),
      );
      satellites.add(moon);
      ring.add(moon);
      scene.add(ring);
    }
    for (final r in [1.12, 1.18, 1.23]) {
      mount(
        TorusGeometry(radius: r, tubeRadius: .006, radialSegments: 96),
        brass,
        -1.78,
      );
    }
    animate(0);
  }

  void animate(double seconds) {
    for (final (i, ring) in rings.indexed) {
      final angle = [.7, 2.7, -.32][i] + seconds * (.92 - .22 * i);
      final r = 1.02 + .34 * i;
      ring.localTransform = Matrix4.rotationY(seconds * .19 + i * .25)
        ..rotateZ([.32, -.61, .91][i])
        ..rotateX([.44, .24, -.30][i]);
      satellites[i].position = Vector3(
        r * math.cos(angle),
        0,
        r * math.sin(angle),
      );
    }
  }
}
