import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

/// A seal pup with the Alembic fixture fitted to its head and body.
class SealPup {
  SealPup(this._strands, this._furMaterial) {
    final skin = _material(Vector3(.51, .42, .355), .82);
    final undercoat = _material(Vector3(.61, .512, .432), .86);
    final cream = _material(Vector3(.79, .69, .58), .87);
    final eye = _material(Vector3(.025, .016, .016), .24);
    final nose = _material(Vector3(.083, .042, .038), .41);
    final mouth = _material(Vector3(.21, .126, .11), .93);
    final whisker = _material(Vector3(.56, .47, .39), .84);
    final sparkle = UnlitMaterial()
      ..baseColorFactor = Vector4(.88, .92, .96, 1);

    node
      ..add(_body)
      ..add(_head);
    _coat(_body, Vector3(0, .40, -.25), Vector3(.57, .41, .88), undercoat);
    _coat(_head, Vector3.zero(), Vector3(.44, .413, .41), undercoat);

    for (final side in const [-1.0, 1.0]) {
      final flipper = Node()..position = Vector3(.35 * side, .18, .24);
      _body.add(flipper);
      _foreflippers.add(flipper);
      _oval(
        flipper,
        skin,
        Vector3(.077 * side, -.070, .12),
        Vector3(.23, .078, .245),
      );
      final tail = _oval(
        _body,
        skin,
        Vector3(.135 * side, .15, -1.02),
        Vector3(.19, .069, .24),
      );
      tail.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * .60);

      final socket = Node()
        ..position = Vector3(side * .228, .065, .347)
        ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * .51);
      _head.add(socket);
      _eyes.add(socket);
      _oval(socket, eye, Vector3.zero(), Vector3(.088, .094, .046));
      _oval(
        socket,
        sparkle,
        Vector3(-.023, .027, .043),
        Vector3(.017, .017, .006),
      ).shadowCastingMode = ShadowCastingMode.off;
      _oval(
        socket,
        sparkle,
        Vector3(.031, -.028, .039),
        Vector3(.006, .006, .004),
      ).shadowCastingMode = ShadowCastingMode.off;

      _oval(
        _head,
        cream,
        Vector3(.096 * side, -.112, .328),
        Vector3(.174, .105, .112),
      );
      _line(_head, mouth, [
        Vector3(0, -.161, .426),
        Vector3(.055 * side, -.184, .427),
        Vector3(.111 * side, -.181, .418),
      ], .006);
      for (var index = 0; index < 3; index++) {
        final dy = index * .026;
        _line(_head, whisker, [
          Vector3(.173 * side, -.104 - dy, .437 - dy * .4),
          Vector3(.275 * side, -.102 - dy * 1.5, .427 - dy * .5),
          Vector3((.358 - dy * .46) * side, -.109 - dy * 2.0, .396),
        ], .0038 - index * .0005);
      }
    }
    _oval(_head, nose, Vector3(0, -.070, .436), Vector3(.099, .056, .054));
    _line(_head, mouth, [
      Vector3(0, -.111, .460),
      Vector3(0, -.152, .443),
      Vector3(0, -.166, .424),
    ], .008);
  }

  final MeshGeometry _strands;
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
    _head.position = Vector3(0, .67 + .018 * breath + .047 * wave, .49);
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
    _foreflippers.first.rotation =
        Quaternion.axisAngle(Vector3(0, 0, 1), -wave * .58) *
        Quaternion.axisAngle(Vector3(0, 1, 0), -.24 - wave * .19);
    _foreflippers.last.rotation = Quaternion.axisAngle(
      Vector3(0, 1, 0),
      .19 + .038 * math.sin(3 * cycle),
    );
  }

  void _coat(
    Node parent,
    Vector3 position,
    Vector3 radius,
    Material undercoat,
  ) {
    final group = Node()
      ..position = position
      ..scale = radius / .9;
    parent.add(group);
    group
      ..add(Node(mesh: Mesh(_substrate, undercoat)))
      ..add(
        Node(mesh: Mesh(_strands, _furMaterial))
          ..shadowCastingMode = ShadowCastingMode.off,
      );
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
      ..roughnessFactor = roughness;
