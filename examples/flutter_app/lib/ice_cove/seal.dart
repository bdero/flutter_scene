import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import '../fur_strands_geometry.dart' show FittedFurStrands, StrandFit;
import 'groom.dart' show ellipsoid, eyeClearance, mix, smooth;

/// A seal pup with the Alembic fixture fitted to its head and body.
class SealPup {
  SealPup(
    FittedFurStrands bodyGroom,
    FittedFurStrands headGroom,
    StrandGeometry Function() buildPrototypeHeadGroom,
    this._furMaterial,
  ) {
    final skin = _material(Vector3(.40, .49, .56), .79);
    final undercoat = _material(Vector3(.64, .65, .63), .96);
    final cream = _material(Vector3(.74, .72, .67), .87);
    final eye = _material(Vector3(.023, .017, .015), .32);
    final nose = _material(Vector3(.043, .033, .035), .38);
    final mouth = _material(Vector3(.17, .123, .130), .93);
    final whisker = _material(Vector3(.72, .65, .60), .84);
    final sparkle = UnlitMaterial()
      ..baseColorFactor = Vector4(.88, .92, .96, 1);

    node
      ..add(_body)
      ..add(_head);
    _referenceBodyFur = _coat(
      _body,
      Vector3(0, .365, -.215),
      Vector3(.615, .357, .897),
      bodyGroom.buildGeometry(adjustableDensity: true),
      undercoat,
    );
    _referenceHeadFur = _coat(
      _head,
      Vector3.zero(),
      _headSize,
      headGroom.buildGeometry(adjustableDensity: true),
      undercoat,
    );
    _buildPrototypeHeadGroom = buildPrototypeHeadGroom;
    coat =
        StrandVisibilityPass(
            grooms: [
              bodyGroom.buildVisibilityGroom(
                _referenceBodyFur.parent!,
                radiusScale: 1.08,
                curveBudget: 34000,
              ),
              headGroom.buildVisibilityGroom(
                _referenceHeadFur.parent!,
                radiusScale: 1.87,
                curveBudget: 31000,
              ),
            ],
            shadowResolution: 64,
            shadowDepthLayers: 32,
          )
          ..shadowSoftness = 1.8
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

      final socket = Node()
        ..position = Vector3(side * _eyeX, _eyeY, _eyeZ)
        ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * _eyeTurn);
      _head.add(socket);
      _eyes.add(socket);
      _oval(socket, eye, Vector3.zero(), Vector3(.102, .090, .046));
      _oval(
        socket,
        sparkle,
        Vector3(-.027, .026, .046),
        Vector3(.013, .015, .003),
      ).shadowCastingMode = ShadowCastingMode.off;
      _oval(
        socket,
        sparkle,
        Vector3(.031, -.026, .043),
        Vector3(.005, .005, .003),
      ).shadowCastingMode = ShadowCastingMode.off;

      _oval(
        _head,
        cream,
        Vector3(.082 * side, -.112, .419),
        Vector3(.138, .084, .090),
      );
      _line(_head, mouth, [
        Vector3(0, -.156, .508),
        Vector3(.043 * side, -.176, .502),
        Vector3(.080 * side, -.176, .496),
        Vector3(.114 * side, -.167, .487),
      ], .0040);
      for (var index = 0; index < 4; index++) {
        final dy = index * .020;
        _line(_head, whisker, [
          Vector3(.155 * side, -.098 - dy, .508 - dy * .32),
          Vector3(.260 * side, -.096 - dy * 1.3, .484 - dy * .6),
          Vector3((.353 - dy * .53) * side, -.101 - dy * 1.9, .438),
        ], .0027 - index * .00034);
      }
    }
    _head.add(
      Node(mesh: Mesh(_nose, nose))..position = Vector3(0, -.071, .508),
    );
    _line(_head, mouth, [
      Vector3(0, -.106, .540),
      Vector3(0, -.130, .525),
      Vector3(0, -.155, .508),
    ], .0048);
  }

  static final _headSize = Vector3(.507, .414, .460);
  static const _eyeX = .199, _eyeY = .046, _eyeZ = .413, _eyeTurn = .30;

  static final cheekDirection = Vector3(-.75, -.37, .54).normalized();
  static const cheekEdge = .87;

  static bool cheekGuard(Vector3 root, int strand) =>
      strand % 6 == 0 &&
      root.normalized().dot(cheekDirection) > cheekEdge + .01;

  static double cheekPrototypeMask(Vector3 root) =>
      headFurMask(root) *
      (1 -
          smooth(
            cheekEdge + .015,
            cheekEdge + .078,
            root.normalized().dot(cheekDirection),
          ));

  late final StrandVisibilityPass coat;
  late final Node _referenceBodyFur, _referenceHeadFur;
  Node? _prototypeHeadFur;
  StrandGeometry Function()? _buildPrototypeHeadGroom;
  Node get cheekAnchor => _referenceHeadFur.parent!;

  void showCoat({required bool ribbons, required bool cheekPrototype}) {
    if (cheekPrototype && _prototypeHeadFur == null) {
      _prototypeHeadFur = _addStrands(cheekAnchor, _buildPrototypeHeadGroom!());
      _buildPrototypeHeadGroom = null;
    }
    coat.enabled = !ribbons;
    _referenceBodyFur.visible = ribbons;
    _referenceHeadFur.visible = ribbons && !cheekPrototype;
    _prototypeHeadFur?.visible = cheekPrototype;
  }

  double density = 1;
  final List<Node> coatStrands = [];

  /// Art-directed coat flow over the imported roots. Fine down and longer
  /// guard fibers share the same local flow but taper to different lengths.
  static StrandFit fitCoat({required bool head}) => (root, strand) {
    final n = root.normalized();
    final noise = math.sin(n.y * 24 + n.z * 16 + math.sin(n.x * 17));
    final wave = math.sin(n.x * 32 - n.y * 36 + n.z * 19);
    final random = ((strand * 2654435761) & 0xffff) / 65535;
    final face = head ? smooth(.37, .88, n.z) : 0.0;
    final cheek = head
        ? smooth(.29, .72, n.x.abs()) * smooth(-.77, -.02, n.y)
        : 0.0;
    final crown = head ? smooth(.25, .92, n.y) : 0.0;
    final guard = random > .92;
    final groomDirection = Vector3(
      n.x * (head ? .39 : .21) + .13 * noise,
      -1 + .14 * wave,
      head ? -.24 : -1.14,
    );
    final comb = groomDirection - n * n.dot(groomDirection);
    final cream = face * .68 + .27 * (1 - smooth(-.76, .35, n.y));
    final rootPigment = mix(
      Vector3(.44, .45, .45),
      Vector3(.65, .61, .52),
      cream,
    );
    final tipPigment = mix(
      Vector3(.69, .72, .74),
      Vector3(.89, .84, .73),
      cream,
    );
    final fleck = head
        ? 0.0
        : smooth(
                .7,
                1.05,
                .61 * math.sin(n.x * 17 + n.z * 13) +
                    .45 * math.cos(n.y * 24 - n.z * 18),
              ) *
              smooth(-.20, .54, n.y);
    final variation = .91 + .14 * random + .035 * noise - .19 * fleck;
    final length =
        (.85 + .10 * cheek + .11 * crown - .32 * face) *
        (guard ? 1.19 + .18 * random : .83 + .27 * random) *
        (1 + .12 * noise + .08 * wave);
    return (
      length: length,
      width: (guard ? .91 : .78) + .16 * random,
      comb: comb * (guard ? .51 : .39),
      rootColor: rootPigment * variation,
      tipColor: tipPigment * variation,
    );
  };

  static double headStrandClearance(Vector3 position) => eyeClearance(
    Vector3(
      position.x * (_headSize.x / .9),
      position.y * (_headSize.y / .9),
      position.z * (_headSize.z / .9),
    ),
    x: _eyeX,
    y: _eyeY,
    z: _eyeZ,
    turn: _eyeTurn,
    width: .119,
    height: .105,
  );

  // The Alembic swatch covers a sphere. Feather it away from the sockets
  // and muzzle when fitting that swatch to Nori's head.
  static double headFurMask(Vector3 root) {
    final x = root.x.abs() * (_headSize.x / .9);
    final y = root.y * (_headSize.y / .9);
    final z = root.z * (_headSize.z / .9);
    if (z < .20) return 1;
    final eye = _ellipseDistance(x, y, _eyeX, _eyeY, .091, .083);
    final muzzle = _ellipseDistance(x, y, .082, -.112, .130, .077);
    final edge = math.min(eye, muzzle);
    final t = ((edge - .74) / .60).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  static double _ellipseDistance(
    double x,
    double y,
    double cx,
    double cy,
    double rx,
    double ry,
  ) {
    final a = (x - cx) / rx, b = (y - cy) / ry;
    return math.sqrt(a * a + b * b);
  }

  final PreprocessedMaterial _furMaterial;
  final Node node = Node(name: 'Seal pup');
  final Node _body = Node();
  final Node _head = Node();
  final List<Node> _eyes = [];
  final List<Node> _foreflippers = [], _hindFlippers = [];

  void pose(double cycle, double wave, double look) {
    final breath = math.sin(3 * cycle + .9);
    final blink = math
        .pow((math.cos(2 * cycle + .41) + 1) * .5, 550)
        .toDouble();
    _body.scale = Vector3(1 + .014 * breath, 1 + .026 * breath, 1);
    _head.position = Vector3(0, .537 + .021 * breath + .046 * wave, .515);
    _head.rotation =
        Quaternion.axisAngle(Vector3(0, 1, 0), look + .065 * math.sin(cycle)) *
        Quaternion.axisAngle(
          Vector3(1, 0, 0),
          -.12 * wave + .054 * math.sin(2 * cycle + .7),
        ) *
        Quaternion.axisAngle(Vector3(0, 0, 1), .081 * math.sin(cycle + .6));
    for (var index = 0; index < _eyes.length; index++) {
      _eyes[index].scale = Vector3(1, 1 - .93 * blink, 1);
    }
    final greeting = wave * (.78 + .22 * math.sin(7 * cycle - .2));
    for (final (index, flipper) in _foreflippers.indexed) {
      final side = index == 0 ? -1.0 : 1.0;
      final lift = index == 0 ? greeting : wave * .12;
      flipper.rotation =
          Quaternion.axisAngle(Vector3(0, 0, 1), side * .30 * lift) *
          Quaternion.axisAngle(Vector3(1, 0, 0), -.81 * lift) *
          Quaternion.axisAngle(Vector3(0, 1, 0), side * (.30 + .47 * lift));
      _hindFlippers[index].rotation =
          Quaternion.axisAngle(Vector3(0, 1, 0), -side * (.28 + .10 * breath)) *
          Quaternion.axisAngle(Vector3(1, 0, 0), .05 * breath + .12 * wave);
    }
  }

  Node _coat(
    Node parent,
    Vector3 position,
    Vector3 radius,
    StrandGeometry strands,
    Material undercoat,
  ) {
    final group = Node()
      ..position = position
      ..scale = radius / .9;
    parent.add(group);
    group.add(Node(mesh: Mesh(_substrate, undercoat)));
    return _addStrands(group, strands);
  }

  Node _addStrands(Node group, StrandGeometry strands) {
    final fibers = Mesh(strands, _furMaterial);
    fibers.primitives.single.drawSelector = (_) => density >= 1
        ? MeshDrawSelection.all
        : MeshDrawSelection(
            indexCount: strands.indexCountForStrands(
              (strands.strandCount * density).round(),
            ),
          );
    final coatNode = Node(mesh: fibers)
      ..shadowCastingMode = ShadowCastingMode.off;
    coatStrands.add(coatNode);
    group.add(coatNode);
    return coatNode;
  }
}

final _substrate = SphereGeometry(radius: .9, segments: 48, rings: 32);
final _sphere = SphereGeometry(radius: 1, segments: 36, rings: 24);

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

final _nose = ellipsoid(
  steps: 32,
  bands: 22,
  point: (d) => Vector3(d.x * .075 * (1 + .34 * d.y), d.y * .044, d.z * .044),
  normal: (d) => Vector3(d.x / .075, d.y / .044, d.z / .044).normalized(),
  pigment: (d) => Vector3.all(.78 + .22 * smooth(-.9, .7, d.y)),
);

Node _oval(Node parent, Material material, Vector3 position, Vector3 size) {
  final node = Node(mesh: Mesh(_sphere, material))
    ..position = position
    ..scale = size;
  parent.add(node);
  return node;
}

void _line(
  Node parent,
  Material material,
  List<Vector3> points,
  double radius,
) {
  parent.add(
    Node(
      mesh: Mesh(
        TubeGeometry(
          PolylinePath(points),
          radius: radius,
          radialSegments: 5,
          stations: 10,
        ),
        material,
      ),
    )..shadowCastingMode = ShadowCastingMode.off,
  );
}

PhysicallyBasedMaterial _material(Vector3 color, double roughness) =>
    PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(color.x, color.y, color.z, 1)
      ..metallicFactor = 0
      ..roughnessFactor = roughness;
