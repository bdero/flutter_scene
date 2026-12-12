import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import 'eyes.dart';
import 'groom.dart' show smooth;

/// The pear-shaped Blender chick, with separate rigid groom anchors for
/// the body and flippers.
/// The sculpted feet and claws follow the cove's planted steps.
class StudyPenguin {
  StudyPenguin._(
    this.node,
    this._body,
    this._wings,
    this._feet,
    this._ankles,
    this._eyes,
    this.coat,
  );

  static const _assets = 'assets/ice_cove/pip';
  static const _sides = ['Left', 'Right'];

  static Vector3 footRest(int index) =>
      Vector3(index == 0 ? -.315 : .315, .0205, index == 0 ? .322 : .192);

  static Future<StudyPenguin> load() async {
    final body = await Node.fromGlbAsset('$_assets/pip.glb');
    final root = Node(name: 'Pip the penguin')..add(body);
    final wings = <Node>[];
    final feet = <Node>[];
    final ankles = <Node>[];
    final ankle = Mesh(
      SphereGeometry(radius: 1, segments: 20, rings: 14),
      PhysicallyBasedMaterial()
        ..baseColorFactor = Vector4(.052, .044, .041, 1)
        ..metallicFactor = 0
        ..roughnessFactor = .63,
    );
    final eyes = <({Node node, Vector3 scale, CoveEye eye})>[];
    final wingAnchors = <Node>[];
    for (final (index, side) in _sides.indexed) {
      final wingPivot = Vector3(index == 0 ? -.592 : .592, 1.38, .112);
      final wing = Node(name: '$side flipper pivot')..position = wingPivot;
      final wingMesh = body.children.singleWhere(
        (node) => node.name == '$side flipper',
      );
      final wingAnchor = Node()..position = -wingPivot;
      body
        ..remove(wingMesh)
        ..add(wing);
      wing.add(wingAnchor..add(wingMesh));
      wings.add(wing);
      wingAnchors.add(wingAnchor);

      final foot = Node(name: '$side foot pivot');
      final footMesh = Node()..position = -footRest(index);
      root.add(foot..add(footMesh));
      for (final node in body.children.toList()) {
        final isWebbing = node.name == '$side webbed foot';
        if (isWebbing || node.name.startsWith('$side claw')) {
          body.remove(node);
          footMesh.add(node);
        }
      }
      feet.add(foot);
      final ankleNode = Node(name: '$side ankle', mesh: ankle);
      root.add(ankleNode);
      ankles.add(ankleNode);
      final eye = body.children.singleWhere(
        (node) => node.name == '$side dark eye',
      );
      final glossy = CoveEye(cool: false);
      eye
        ..mesh = null
        ..add(glossy.node);
      eyes.add((node: eye, scale: eye.scale, eye: glossy));
    }

    final fill = await _StudyCoat.load('$_assets/pip-fill.strands.gz');
    final tips = await _StudyCoat.load('$_assets/pip-tips.strands.gz');
    final anchors = [body, ...wingAnchors];
    final coat =
        StrandVisibilityPass(
            grooms: [
              ...fill.buildGrooms(anchors, const [92000, 3900, 3900]),
              ...tips.buildGrooms(anchors, const [16500, 750, 750]),
            ],
            shadowResolution: 64,
            shadowDepthLayers: 32,
          )
          ..shadowStrength = 1.65
          ..shadowSoftness = 2.25
          ..shadowBias = .008
          ..scatter = .28;
    return StudyPenguin._(root, body, wings, feet, ankles, eyes, coat);
  }

  final Node node;
  final Node _body;
  final List<Node> _wings, _feet, _ankles;
  final List<({Node node, Vector3 scale, CoveEye eye})> _eyes;
  final StrandVisibilityPass coat;

  void pose(
    double time, {
    required double gaze,
    required double gait,
    required double swing,
    required double flap,
    required List<Vector3> feet,
    required List<double> footPitches,
  }) {
    final cycle = 2 * math.pi * time / 10;
    final wave = .5 + .5 * math.sin(7 * cycle - .6);
    final breath = math.sin(3 * cycle);
    final blink =
        1 - smooth(0, .105, math.min((time - 1.03).abs(), (time - 5.66).abs()));
    _body
      ..position = Vector3(gait * .060, .009 * breath + swing * .05, 0)
      ..rotation = _rotate(-.026 * swing, -.028 * gait, -.113 * gait);
    for (var index = 0; index < 2; index++) {
      final sign = index == 0 ? -1.0 : 1.0;
      final balance = .11 * swing + .052 * gait * sign;
      final lift =
          flap * (index == 0 ? .50 + .33 * wave : .09 + .08 * (1 - wave));
      _wings[index].rotation = _rotate(
        -.05 + .10 * gait * sign + .20 * lift,
        sign * (.04 + .23 * lift),
        sign * (.055 + balance + lift + .022 * breath),
      );
      _feet[index]
        ..position = feet[index]
        ..rotation = _rotate(footPitches[index], sign * .09, 0);
      final hip = _body.localTransform.transform3(
        Vector3(sign * .27, .33, .08),
      );
      final heel = _feet[index].localTransform.transform3(
        Vector3(-sign * .035, .155, index == 0 ? -.103 : -.131),
      );
      final leg = hip - heel;
      _ankles[index]
        ..position = (hip + heel) * .5
        ..rotation = Quaternion.fromTwoVectors(
          Vector3(0, 1, 0),
          leg.normalized(),
        )
        ..scale = Vector3(.076, .036 + leg.length * .62, .076);
      final eye = _eyes[index];
      eye.eye.look(gaze, .025 - .08 * swing);
      eye.node.scale = Vector3(
        eye.scale.x,
        eye.scale.y * (1 - .93 * blink),
        eye.scale.z,
      );
    }
  }
}

Quaternion _rotate(double x, double y, double z) =>
    Quaternion.axisAngle(Vector3(0, 1, 0), y) *
    Quaternion.axisAngle(Vector3(0, 0, 1), z) *
    Quaternion.axisAngle(Vector3(1, 0, 0), x);

class _StudyCoat {
  _StudyCoat(this._values, this._pointsPerCurve, this._groupCounts)
    : _curves = _groupCounts.reduce((a, b) => a + b);

  static Future<_StudyCoat> load(String path) async {
    final bundle = await rootBundle.load(path);
    final raw = const GZipDecoder().decodeBytes(
      Uint8List.sublistView(bundle),
      verify: true,
    );
    // Header order follows the rigid anchors: body, left flipper, right flipper.
    const headerBytes = 16;
    if (raw.length < headerBytes || raw.length % 4 != 0) {
      throw FormatException('Invalid Pip strand cache header', path);
    }
    final header = ByteData.sublistView(raw, 0, headerBytes);
    final points = header.getUint32(0, Endian.little);
    final counts = [
      for (var offset = 4; offset < headerBytes; offset += 4)
        header.getUint32(offset, Endian.little),
    ];
    final curves = counts.reduce((a, b) => a + b);
    final values = Float32List.sublistView(raw, headerBytes);
    if (points < 2 ||
        counts.contains(0) ||
        values.length != curves * (points * 7 + 3)) {
      throw FormatException('Invalid Pip strand cache', path);
    }
    return _StudyCoat(values, points, counts);
  }

  final Float32List _values;
  final int _curves, _pointsPerCurve;
  final List<int> _groupCounts;

  Iterable<StrandVisibilityGroom> buildGrooms(
    List<Node> anchors,
    List<int> budgets,
  ) sync* {
    var start = 0;
    for (final (index, count) in _groupCounts.indexed) {
      yield _groom(
        anchors[index],
        start: start,
        count: count,
        budget: budgets[index],
      );
      start += count;
    }
  }

  StrandVisibilityGroom _groom(
    Node anchor, {
    required int start,
    required int count,
    required int budget,
  }) {
    RangeError.checkValidRange(start, start + count, _curves);
    final points = count * _pointsPerCurve;
    final offsets = Uint32List(count + 1);
    final positions = Float32List(points * 3);
    final radii = Float32List(points);
    final normals = Float32List(points * 3);
    final pigment = Float32List(points * 3);
    for (var curve = 0; curve <= count; curve++) {
      offsets[curve] = curve * _pointsPerCurve;
    }
    for (var point = 0; point < points; point++) {
      final source = (start * _pointsPerCurve + point) * 7;
      final normal =
          (_curves * _pointsPerCurve * 7) +
          (start + point ~/ _pointsPerCurve) * 3;
      final target = point * 3;
      positions.setRange(target, target + 3, _values, source);
      normals.setRange(target, target + 3, _values, normal);
      pigment.setRange(target, target + 3, _values, source + 4);
      radii[point] = _values[source + 3];
    }
    return StrandVisibilityGroom(
      anchor: anchor,
      offsets: offsets,
      positions: positions,
      radii: radii,
      pigment: pigment,
      normals: normals,
      curveBudget: budget,
      shadowCurveBudget: math.min(2400, budget),
    );
  }
}
