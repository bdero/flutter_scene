import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import 'groom.dart' show ellipsoid, mix, smooth;
import 'seal_sculpt.dart';

/// Nori's body, face, and fitted Alembic coat share one pivot.
class SealPup {
  SealPup(
    ByteData fixture,
    PreprocessedMaterial fur, {
    required bool denseUndercoat,
  }) {
    final skin = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.50, .54, .57, 1)
      ..metallicFactor = 0
      ..roughnessFactor = .76;
    final undercoat = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4.all(1)
      ..metallicFactor = 0
      ..roughnessFactor = .91;
    node.add(_body);
    _body.add(
      Node(name: 'Seal sculpt', mesh: Mesh(SealSculpt.mesh, undercoat)),
    );
    _face = SealFace(_body);
    final layers = SealSculpt.groom(fixture, denseUndercoat: denseUndercoat);
    for (final (index, strands) in layers.indexed) {
      final geometry = strands.buildGeometry(adjustableDensity: true);
      final fibers = Mesh(geometry, fur);
      fibers.primitives.single.drawSelector = (_) => density >= 1
          ? MeshDrawSelection.all
          : MeshDrawSelection(
              indexCount: geometry.indexCountForStrands(
                (geometry.strandCount * density).round(),
              ),
            );
      final coatNode = Node(
        name: switch (index) {
          0 => 'Seal underfur',
          1 => 'Seal guard hairs',
          _ => 'Seal cheek and crown underfur',
        },
        mesh: fibers,
      )..shadowCastingMode = ShadowCastingMode.off;
      _body.add(coatNode);
      coatStrands.add(coatNode);
    }
    coat =
        StrandVisibilityPass(
            grooms: [
              for (final (i, layer) in layers.indexed)
                layer.buildVisibilityGroom(
                  _body,
                  radiusScale: i == 1 ? 1.10 : 1.26,
                  curveBudget: i == 0 ? 33000 : 16000,
                  shadowCurveBudget: i < 2 ? 2100 : 1100,
                ),
            ],
            shadowResolution: 64,
            shadowDepthLayers: 32,
          )
          ..shadowSoftness = 1.85
          ..shadowBias = .006
          ..scatter = .25;

    for (final side in const [-1.0, 1.0]) {
      final paddle = _paddle(side);
      final flipper = Node(name: 'Seal foreflipper pivot')
        ..position = Vector3(.35 * side, .205, .23);
      _body.add(flipper);
      _foreflippers.add(flipper);
      flipper.add(
        Node(name: 'Seal foreflipper', mesh: Mesh(paddle, skin))
          ..position = Vector3(.074 * side, -.043, .115),
      );

      final tail = Node(name: 'Seal hind flipper pivot')
        ..position = Vector3(.118 * side, .128, -1.02);
      tail.add(
        Node(name: 'Seal hind flipper', mesh: Mesh(paddle, skin))
          ..position = Vector3(.055 * side, -.026, -.126)
          ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), math.pi),
      );
      _body.add(tail);
      _hindFlippers.add(tail);
    }
  }

  final Node node = Node(name: 'Nori the seal');
  final Node _body = Node(name: 'Seal body pivot');
  final List<Node> _foreflippers = [], _hindFlippers = [];
  final List<Node> coatStrands = [];
  late final SealFace _face;
  late final StrandVisibilityPass coat;
  double density = 1;

  void showCoat({required bool ribbons}) {
    coat.enabled = !ribbons;
    for (final layer in coatStrands) {
      layer.visible = ribbons;
    }
  }

  void pose(double cycle, double wave, double look) {
    final breath = math.sin(3 * cycle + .9);
    final blink = math
        .pow((math.cos(2 * cycle + .41) + 1) * .5, 550)
        .toDouble();
    _body
      ..scale = Vector3(1 + .014 * breath, 1 + .019 * breath, 1)
      ..rotation =
          Quaternion.axisAngle(
            Vector3(0, 1, 0),
            .37 * look + .027 * math.sin(cycle),
          ) *
          Quaternion.axisAngle(
            Vector3(1, 0, 0),
            -.039 * wave + .018 * math.sin(2 * cycle + .7),
          ) *
          Quaternion.axisAngle(Vector3(0, 0, 1), .033 * math.sin(cycle + .6));
    _face.blink(blink);
    final greeting = wave * (.78 + .22 * math.sin(7 * cycle - .2));
    for (final (index, flipper) in _foreflippers.indexed) {
      final side = index == 0 ? -1.0 : 1.0;
      final lift = index == 0 ? greeting : wave * .12;
      flipper.rotation =
          Quaternion.axisAngle(Vector3(0, 0, 1), side * .30 * lift) *
          Quaternion.axisAngle(Vector3(1, 0, 0), -.91 * lift) *
          Quaternion.axisAngle(Vector3(0, 1, 0), side * (.30 + .59 * lift));
      _hindFlippers[index].rotation =
          Quaternion.axisAngle(Vector3(0, 1, 0), -side * (.28 + .10 * breath)) *
          Quaternion.axisAngle(Vector3(1, 0, 0), .05 * breath + .12 * wave);
    }
  }
}

Geometry _paddle(double side) => ellipsoid(
  steps: 32,
  bands: 22,
  point: (d) => Vector3(
    (d.x * .145 * (1 - .25 * d.z)) + side * (.11 * d.z + .032 * d.z * d.z),
    d.y * .050 - .020 * d.z,
    d.z * .235,
  ),
  normal: (d) {
    final x = d.x / (.145 * (1 - .25 * d.z));
    final y = d.y / .050;
    final shear = -.03625 * d.x + side * (.11 + .064 * d.z);
    return Vector3(x, y, (d.z - x * shear + .020 * y) / .235).normalized();
  },
  pigment: (d) => mix(
    Vector3(.67, .72, .78),
    Vector3.all(1),
    smooth(-.95, .75, d.y - .24 * d.z),
  ),
);
