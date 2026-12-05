import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import '../fur_strands_geometry.dart' show StrandFit;
import 'groom.dart' show eyeClearance, mix, smooth;

/// A seal pup with the Alembic fixture fitted to its head and body.
class SealPup {
  SealPup(
    StrandGeometry bodyGroom,
    StrandGeometry headGroom,
    StrandGeometry Function() buildPrototypeHeadGroom,
    this._furMaterial,
  ) {
    final skin = _material(Vector3(.47, .54, .60), .82);
    final undercoat = _material(Vector3(.63, .63, .60), .96);
    final cream = _material(Vector3(.76, .73, .66), .87);
    final eye = _material(Vector3(.023, .017, .015), .32);
    final nose = _material(Vector3(.056, .034, .036), .41);
    final mouth = _material(Vector3(.25, .138, .144), .93);
    final whisker = _material(Vector3(.72, .65, .60), .84);
    final sparkle = UnlitMaterial()
      ..baseColorFactor = Vector4(.88, .92, .96, 1);

    node
      ..add(_body)
      ..add(_head);
    _coat(
      _body,
      Vector3(0, .35, -.27),
      Vector3(.62, .35, .89),
      bodyGroom,
      undercoat,
    );
    _referenceHeadFur = _coat(
      _head,
      Vector3.zero(),
      Vector3(.535, .429, .449),
      headGroom,
      undercoat,
    );
    _buildPrototypeHeadGroom = buildPrototypeHeadGroom;

    for (final side in const [-1.0, 1.0]) {
      final flipper = Node()..position = Vector3(.27 * side, .219, .20);
      _body.add(flipper);
      _foreflippers.add(flipper);
      _oval(
        flipper,
        skin,
        Vector3(.067 * side, -.058, .139),
        Vector3(.205, .082, .247),
      );
      final tail = _oval(
        _body,
        skin,
        Vector3(.135 * side, .15, -1.02),
        Vector3(.19, .069, .24),
      );
      tail.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * .60);

      final socket = Node()
        ..position = Vector3(side * .207, .042, .393)
        ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * .31);
      _head.add(socket);
      _eyes.add(socket);
      _oval(socket, eye, Vector3.zero(), Vector3(.100, .108, .053));
      _oval(
        socket,
        sparkle,
        Vector3(-.030, .032, .046),
        Vector3(.018, .020, .004),
      ).shadowCastingMode = ShadowCastingMode.off;
      _oval(
        socket,
        sparkle,
        Vector3(.035, -.032, .046),
        Vector3(.006, .006, .004),
      ).shadowCastingMode = ShadowCastingMode.off;

      _oval(
        _head,
        cream,
        Vector3(.088 * side, -.116, .405),
        Vector3(.147, .092, .100),
      );
      _line(_head, mouth, [
        Vector3(0, -.163, .506),
        Vector3(.055 * side, -.185, .497),
        Vector3(.111 * side, -.173, .482),
      ], .0065);
      for (var index = 0; index < 3; index++) {
        final dy = index * .026;
        _line(_head, whisker, [
          Vector3(.173 * side, -.104 - dy, .502 - dy * .4),
          Vector3(.275 * side, -.102 - dy * 1.5, .478 - dy * .5),
          Vector3((.358 - dy * .46) * side, -.109 - dy * 2.0, .428),
        ], .0038 - index * .0005);
      }
    }
    _oval(_head, nose, Vector3(0, -.072, .506), Vector3(.077, .048, .046));
    _line(_head, mouth, [
      Vector3(0, -.112, .543),
      Vector3(0, -.145, .523),
      Vector3(0, -.168, .503),
    ], .008);
  }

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

  late final Node _referenceHeadFur;
  Node? _prototypeHeadFur;
  StrandGeometry Function()? _buildPrototypeHeadGroom;
  Node get cheekAnchor => _referenceHeadFur.parent!;

  void showCheekPrototype(bool enabled) {
    if (enabled && _prototypeHeadFur == null) {
      _prototypeHeadFur = _addStrands(cheekAnchor, _buildPrototypeHeadGroom!());
      _buildPrototypeHeadGroom = null;
    }
    _referenceHeadFur.visible = !enabled;
    _prototypeHeadFur?.visible = enabled;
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
    final guard = random > .87;
    final groomDirection = Vector3(
      n.x * (head ? .39 : .21) + .13 * noise,
      -1 + .14 * wave,
      head ? -.18 : -.77,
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
    final variation = .91 + .14 * random + .035 * noise;
    final length =
        (1.02 + .18 * cheek + .19 * crown - .31 * face) *
        (guard ? 1.19 + .18 * random : .83 + .27 * random) *
        (1 + .12 * noise + .08 * wave);
    return (
      length: length,
      width: (guard ? .91 : .78) + .16 * random,
      comb: comb * (guard ? .46 : .34),
      rootColor: rootPigment * variation,
      tipColor: tipPigment * variation,
    );
  };

  static double headStrandClearance(Vector3 position) => eyeClearance(
    Vector3(
      position.x * (.535 / .9),
      position.y * (.429 / .9),
      position.z * (.449 / .9),
    ),
    x: .207,
    y: .042,
    z: .393,
    turn: .31,
    width: .122,
    height: .126,
  );

  // The Alembic swatch covers a sphere. Feather it away from the sockets
  // and muzzle when fitting that swatch to Nori's head.
  static double headFurMask(Vector3 root) {
    final x = root.x.abs() * (.535 / .9);
    final y = root.y * (.429 / .9);
    final z = root.z * (.449 / .9);
    if (z < .20) return 1;
    final eye = _ellipseDistance(x, y, .207, .042, .089, .095);
    final muzzle = _ellipseDistance(x, y, .095, -.116, .130, .081);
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
  final List<Node> _foreflippers = [];

  void pose(double cycle, double wave, double look) {
    final breath = math.sin(3 * cycle + .9);
    final blink = math
        .pow((math.cos(2 * cycle + .41) + 1) * .5, 550)
        .toDouble();
    _body.scale = Vector3(1 + .014 * breath, 1 + .026 * breath, 1);
    _head.position = Vector3(0, .575 + .021 * breath + .056 * wave, .51);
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
    final greeting = wave * (.70 + .30 * math.sin(9 * cycle));
    _foreflippers.first.rotation =
        Quaternion.axisAngle(Vector3(0, 0, 1), -greeting * .82) *
        Quaternion.axisAngle(Vector3(0, 1, 0), -.24 - greeting * .19);
    _foreflippers.last.rotation = Quaternion.axisAngle(
      Vector3(0, 1, 0),
      .19 + .038 * math.sin(3 * cycle),
    );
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
