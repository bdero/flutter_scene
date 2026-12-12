import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:scene_groom/scene_groom.dart';
import 'package:vector_math/vector_math.dart'
    show Quaternion, Vector2, Vector3, Vector4;

import 'groom.dart' show ellipsoid, mix, smooth;
import 'seal_sculpt.dart';

/// Nori's body, face, and fitted Alembic coat share one pivot.
class SealPup {
  SealPup(
    ByteData fixture,
    PreprocessedMaterial fur,
    Material flipperCards,
    this._surface,
  ) {
    final skin = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.71, .76, .79, 1)
      ..metallicFactor = 0
      ..roughnessFactor = .76;
    node.add(_body);
    _body.add(
      Node(
        name: 'Seal sculpt and coat shadow receiver',
        mesh: Mesh(SealSculpt.mesh, _surface),
      ),
    );
    _face = SealFace(_body);
    final layers = SealSculpt.groom(fixture);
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
          2 => 'Seal cheek and crown underfur',
          _ => 'Seal velvet undercoat',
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
                  curveBudget: i == 0 ? 33000 : (i == 3 ? 18500 : 16000),
                  shadowCurveBudget: i < 2 ? 2100 : 1350,
                  wetPose: SealSculpt.wetPose,
                ),
            ],
            shadowResolution: 96,
            shadowDepthLayers: 48,
          )
          ..shadowSoftness = 1.85
          ..shadowBias = .006
          ..scatter = .25;

    for (final side in const [-1.0, 1.0]) {
      final paddle = _paddle(side);
      final flipper = Node(name: 'Seal foreflipper pivot')
        ..position = Vector3(.435 * side, .756, .16);
      _body.add(flipper);
      _foreflippers.add(flipper);
      final foreflipper = _Foreflipper(side);
      final foreflipperNode = Node(
        name: 'Seal foreflipper',
        mesh: Mesh(foreflipper.mesh, skin),
      )..position = Vector3(-.057 * side, -.130, .094);
      final fuzz = foreflipper.groom.buildLodComponent(
        strandMaterial: fur,
        cardMaterial: flipperCards,
        fullScreenSize: .18,
        reducedScreenSize: .075,
        reducedFraction: .55,
        cardWidth: .015,
        cardFraction: .056,
      );
      foreflipperNode.add(
        Node(name: 'Seal flipper groom')
          ..shadowCastingMode = ShadowCastingMode.off
          ..addComponent(fuzz),
      );
      flipper.add(foreflipperNode);

      final tail = Node(name: 'Seal hind flipper pivot')
        ..position = Vector3(.118 * side, .123, -.27);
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
  final PreprocessedMaterial _surface;
  late final StrandVisibilityPass coat;
  double density = 1;

  void updateCoatResponse(double wetness, {required bool receiveShadow}) {
    coat.wetness = wetness;
    _surface.parameters.setFloat('wetness', wetness);
    coat.bindCoatShadowReceivers([_surface], strength: receiveShadow ? .92 : 0);
  }

  void showCoat({required bool ribbons}) {
    coat.enabled = !ribbons;
    for (final layer in coatStrands) {
      layer.visible = ribbons;
    }
  }

  void pose(double cycle, double wave, double look) {
    final breath = math.sin(3 * cycle + .9);
    final blink = math
        .pow((math.cos(2 * cycle - .35) + 1) * .5, 550)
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
    _face.poseEyes(blink, look);
    _body.position = Vector3(0, .039 * wave * math.sin(cycle + .3), 0);
    final greeting = wave * (.78 + .22 * math.sin(7 * cycle - .2));
    for (final (index, flipper) in _foreflippers.indexed) {
      final side = index == 0 ? -1.0 : 1.0;
      final lift = index == 0 ? greeting : wave * .12;
      flipper.rotation =
          Quaternion.axisAngle(Vector3(0, 0, 1), side * (.39 + .58 * lift)) *
          Quaternion.axisAngle(Vector3(1, 0, 0), -.20 - .85 * lift) *
          Quaternion.axisAngle(Vector3(0, 1, 0), side * (.42 + .17 * lift));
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

/// A painted flipper mask, with separate short and guard guide layers.
class _Foreflipper {
  _Foreflipper(this.side);

  final double side;
  static final _density = GroomMaskMap(3, 5, [
    .10,
    .16,
    .10,
    .50,
    .79,
    .50,
    .65,
    .96,
    .65,
    .56,
    .81,
    .56,
    .09,
    .12,
    .09,
  ]);

  Geometry get mesh => ellipsoid(
    steps: 46,
    bands: 32,
    point: point,
    normal: normal,
    pigment: (d) => mix(
      Vector3(.49, .57, .63),
      Vector3(.92, .95, .98),
      smooth(-.5, .8, d.z),
    ),
  );

  Vector3 point(Vector3 d) => Vector3(
    d.x * .145 + side * .054 * d.y,
    d.y * .225,
    d.z * .079 + .090 * (1 - d.y) * (1 - d.y),
  );

  Vector3 normal(Vector3 d) {
    final x = d.x / .145;
    final z = d.z / .079;
    return Vector3(
      x,
      (d.y - side * .054 * x + .18 * (1 - d.y) * z) / .225,
      z,
    ).normalized();
  }

  GroomRoot _root(Vector3 d, int id, int group) {
    final n = normal(d);
    final down = Vector3(side * .10, -1, .07);
    if (n.dot(down.normalized()).abs() > .96) down.setValues(0, 0, 1);
    return GroomRoot(
      id: id,
      group: group,
      position: point(d),
      normal: n,
      tangent: down,
      uv: Vector2(.5 + .5 * d.x, .5 + .5 * d.y),
    );
  }

  GroomAsset get groom {
    final guides = <GroomGuide>[];
    for (var group = 0; group < 2; group++) {
      for (var i = 0; i < 13; i++) {
        final d = _direction(i, 13);
        final root = _root(d, group * 100 + i, group);
        final n = normal(d);
        final down = Vector3(side * .10, -1, .07);
        down.addScaled(n, -n.dot(down));
        final length = group == 0 ? .022 : .040;
        final base = root.position;
        guides.add(
          GroomGuide(root, [
            base,
            base + n * (length * .43) + down * (length * .16),
            base + n * (length * .67) + down * (length * .52),
          ]),
        );
      }
    }
    final roots = <GroomRoot>[
      for (var i = 0; i < 1800; i++)
        _root(_direction(i, 1800), i, i % 8 == 0 ? 1 : 0),
    ];
    return GroomGuideField(guides, seed: 56).build(roots, {
      0: GroomGuideLayer(density: _density, clump: .24, radius: .00124),
      1: GroomGuideLayer(
        density: _density,
        clump: .39,
        radius: .00104,
        lengthVariation: .22,
      ),
    }, points: 5);
  }

  static Vector3 _direction(int i, int count) {
    final y = 1 - 2 * (i + .5) / count;
    final span = math.sqrt(1 - y * y);
    final angle = i * 2.399963229728653;
    return Vector3(math.cos(angle) * span, y, math.sin(angle) * span);
  }
}

/// A tiny straight-fiber atlas for the distant procedural flipper cards.
Future<PreprocessedMaterial> loadSealFlipperCards() {
  const width = 32, height = 64;
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    final v = y / (height - 1);
    for (var x = 0; x < width; x++) {
      final u = x / (width - 1);
      final edge = 1 - smooth(.23, .49, (u - .5).abs());
      final pattern = .65 + .35 * math.sin(x * 2.1 + v * 3);
      final base = (207 + 20 * pattern).round();
      final offset = (y * width + x) * 4;
      pixels.setAll(offset, [
        base,
        base + 5,
        base + 9,
        (255 * edge * (1 - smooth(.66, 1, v)) * pattern).round(),
      ]);
    }
  }
  return loadHairCardMaterial(
    atlas: Texture2D.fromPixels(pixels, width, height),
  );
}
