// Covers the trail ribbon's CPU side, the recorded path and the color,
// position and normal buffers built from it. It runs without a GPU context.
//
// TrailRibbon reuses its buffers and vectors. Every frame is compared byte
// for byte against a plain allocating implementation kept here, and each
// run's bytes are pinned by a checksum.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/components/trail_component.dart';
import 'package:scene_3d/src/geometry/polyline_geometry.dart';
import 'package:scene_3d/src/particles/distribution.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart';

// The ribbon math written the obvious way, a fresh list or vector wherever
// one is needed. The oracle the reused buffers must match.
class _ReferenceTrail {
  _ReferenceTrail(this.maxPoints);

  final int maxPoints;
  final List<Vector3> worldPoints = [];
  final List<double> bornTimes = [];
  double time = 0.0;
  final Vector4 scratchColor = Vector4.zero();

  final List<Vector3> localPoints = [];
  final List<double> widths = [];
  late Float32List colors = Float32List(maxPoints * 8);
  late Float32List positions = Float32List(maxPoints * 6);
  late Float32List normals = Float32List(maxPoints * 6);

  void clear() {
    worldPoints.clear();
    bornTimes.clear();
  }

  void update(double deltaSeconds, Matrix4 globalTransform, _Rig rig) {
    time += deltaSeconds;
    final world = globalTransform.getTranslation();

    if (rig.emitting) {
      if (worldPoints.isEmpty) {
        worldPoints.insert(0, world.clone());
        bornTimes.insert(0, time);
      } else {
        worldPoints.first.setFrom(world);
        bornTimes[0] = time;
        final anchored = worldPoints.length > 1
            ? worldPoints[1]
            : worldPoints.first;
        if (worldPoints.length == 1 ||
            anchored.distanceTo(world) >= rig.minVertexDistance) {
          worldPoints.insert(0, world.clone());
          bornTimes.insert(0, time);
        }
      }
    }

    while (worldPoints.length > maxPoints ||
        (bornTimes.isNotEmpty && time - bornTimes.last > rig.lifetime)) {
      worldPoints.removeLast();
      bornTimes.removeLast();
      if (worldPoints.isEmpty) break;
    }

    final worldToLocal = Matrix4.zero()
      ..setFrom(globalTransform)
      ..invert();
    _setTrail(
      worldToLocal,
      (t) => rig.width * (rig.widthOverTrail?.sample(t) ?? (1.0 - t)),
      (t, out) {
        final gradient = rig.colorOverTrail;
        if (gradient != null) {
          gradient.sample(t, out);
        } else {
          out.setValues(1, 1, 1, 1.0 - t);
        }
        return out;
      },
    );
  }

  void _setTrail(
    Matrix4 worldToLocal,
    double Function(double t) widthAt,
    Vector4 Function(double t, Vector4 out) colorAt,
  ) {
    final live = worldPoints.length >= 2;
    localPoints.clear();
    widths.clear();
    colors = Float32List(maxPoints * 8);
    if (!live) {
      final anchor = worldPoints.isEmpty
          ? Vector3.zero()
          : (worldToLocal.transform3(worldPoints.first.clone()));
      for (var i = 0; i < maxPoints; i++) {
        localPoints.add(anchor);
        widths.add(0.0);
      }
      return;
    }
    final count = worldPoints.length;
    for (var i = 0; i < maxPoints; i++) {
      final clamped = math.min(i, count - 1);
      final t = count > 1 ? clamped / (count - 1) : 0.0;
      localPoints.add(worldToLocal.transform3(worldPoints[clamped].clone()));
      widths.add(i < count ? widthAt(t) : 0.0);
      final color = colorAt(t, scratchColor);
      final o = i * 8;
      colors[o] = color.x;
      colors[o + 1] = color.y;
      colors[o + 2] = color.z;
      colors[o + 3] = i < count ? color.w : 0.0;
      colors[o + 4] = color.x;
      colors[o + 5] = color.y;
      colors[o + 6] = color.z;
      colors[o + 7] = i < count ? color.w : 0.0;
    }
  }

  // Returns whether the strip was expanded, which needs one update first.
  bool bind(Matrix4 modelTransform, Vector3 cameraPosition) {
    if (localPoints.length != maxPoints) return false;
    final inverse = Matrix4.inverted(modelTransform);
    final localCamera = inverse.transform3(cameraPosition.clone());
    final expanded = _referenceStrip(localPoints, widths, localCamera);
    positions = expanded.positions;
    normals = expanded.normals;

    // The general expansion agrees with the oracle.
    final general = expandPolyline(
      localPoints,
      widths: widths,
      widthMode: PolylineWidthMode.worldUnits,
      diskPoints: const [],
      drawStart: 0.0,
      drawEnd: 1.0,
      viewProjection: Matrix4.identity(),
      cameraPosition: localCamera,
      viewportSize: const Size2D(1, 1),
    );
    expect(_bytes(general.positions), _bytes(positions));
    expect(_bytes(general.normals), _bytes(normals));
    return true;
  }
}

Vector3 _referenceTowardCamera(Vector3 cameraPosition, Vector3 point) {
  final direction = cameraPosition - point;
  return direction.length2 < 1e-12
      ? Vector3(0.0, 0.0, 1.0)
      : direction.normalized();
}

Vector3 _referencePerpendicular(Vector3 direction) {
  final reference = direction.x.abs() < 0.9
      ? Vector3(1.0, 0.0, 0.0)
      : Vector3(0.0, 1.0, 0.0);
  return direction.cross(reference).normalized();
}

// A world-unit strip toward the camera, two vertices per point.
({Float32List positions, Float32List normals}) _referenceStrip(
  List<Vector3> points,
  List<double> widths,
  Vector3 cameraPosition,
) {
  final count = points.length;
  final positions = Float32List(count * 6);
  final normals = Float32List(count * 6);
  for (var i = 0; i < count; i++) {
    final Vector3 delta;
    if (i == 0) {
      delta = points[1] - points[0];
    } else if (i == count - 1) {
      delta = points[count - 1] - points[count - 2];
    } else {
      delta = points[i + 1] - points[i - 1];
    }
    final tangent = delta.length2 < 1e-12
        ? Vector3(1.0, 0.0, 0.0)
        : delta.normalized();
    final view = _referenceTowardCamera(cameraPosition, points[i]);
    var across = tangent.cross(view);
    if (across.length2 < 1e-12) across = _referencePerpendicular(tangent);
    across = across.normalized() * (widths[i] / 2.0);
    final left = points[i] - across;
    final right = points[i] + across;
    final o = i * 6;
    positions[o] = left.x;
    positions[o + 1] = left.y;
    positions[o + 2] = left.z;
    positions[o + 3] = right.x;
    positions[o + 4] = right.y;
    positions[o + 5] = right.z;
    normals[o] = view.x;
    normals[o + 1] = view.y;
    normals[o + 2] = view.z;
    normals[o + 3] = view.x;
    normals[o + 4] = view.y;
    normals[o + 5] = view.z;
  }
  return (positions: positions, normals: normals);
}

Uint8List _bytes(Float32List floats) =>
    floats.buffer.asUint8List(floats.offsetInBytes, floats.lengthInBytes);

// A polynomial checksum over the raw bytes. Every intermediate stays far
// below 2^53, so it reads the same on the web.
int _mix(int hash, Float32List floats) {
  var h = hash;
  for (final byte in _bytes(floats)) {
    h = (h * 65599 + byte + 1) % 4294967291;
  }
  return h;
}

// Drives a [TrailRibbon] and the oracle through the same scripted run,
// comparing every buffer and folding the ribbon's bytes into [hash].
class _Rig {
  _Rig({
    required int maxPoints,
    this.width = 0.25,
    this.lifetime = 0.6,
    this.minVertexDistance = 0.05,
    this.widthOverTrail,
    this.colorOverTrail,
  }) : reference = _ReferenceTrail(maxPoints),
       ribbon = TrailRibbon(maxPoints) {
    _colors = ribbon.colors;
    _positions = ribbon.positions;
    _normals = ribbon.normals;
  }

  final _ReferenceTrail reference;
  final TrailRibbon ribbon;
  late final Float32List _colors;
  late final Float32List _positions;
  late final Float32List _normals;

  double width;
  double lifetime;
  double minVertexDistance;
  ParticleCurve? widthOverTrail;
  ColorGradient? colorOverTrail;
  bool emitting = true;

  int hash = 0;
  final Set<int> pointCounts = {};

  void clear() {
    reference.clear();
    ribbon.clear();
  }

  void update(double deltaSeconds, Matrix4 transform) {
    reference.update(deltaSeconds, transform, this);
    ribbon.update(
      deltaSeconds,
      transform,
      emitting: emitting,
      width: width,
      lifetime: lifetime,
      minVertexDistance: minVertexDistance,
      widthOverTrail: widthOverTrail,
      colorOverTrail: colorOverTrail,
    );
    expect(ribbon.pointCount, reference.worldPoints.length);
    pointCounts.add(ribbon.pointCount);
    expect(ribbon.colors, same(_colors));
    expect(_bytes(ribbon.colors), _bytes(reference.colors));
    hash = _mix(hash, ribbon.colors);
  }

  // One geometry bind, the strip expanded toward [cameraPosition].
  bool bind(Matrix4 transform, Vector3 cameraPosition) {
    final expected = reference.bind(transform, cameraPosition);
    final expanded = ribbon.expand(transform, cameraPosition);
    expect(expanded, expected);
    expect(ribbon.positions, same(_positions));
    expect(ribbon.normals, same(_normals));
    expect(_bytes(ribbon.positions), _bytes(reference.positions));
    expect(_bytes(ribbon.normals), _bytes(reference.normals));
    hash = _mix(hash, ribbon.positions);
    hash = _mix(hash, ribbon.normals);
    return expanded;
  }
}

// A node transform at step [k], translated along a curve and turned about
// Y, with a non-uniform scale. Built from plain arithmetic (no sin or cos)
// so every platform computes the same bits.
Matrix4 _curvedTransform(int k) {
  final u = 0.03 * k;
  final c = (1.0 - u * u) / (1.0 + u * u);
  final s = 2.0 * u / (1.0 + u * u);
  const sx = 1.5, sy = 0.75, sz = 1.25;
  return Matrix4(
    c * sx,
    0.0,
    -s * sx,
    0.0, //
    0.0,
    sy,
    0.0,
    0.0, //
    s * sz,
    0.0,
    c * sz,
    0.0, //
    0.09 * k,
    0.004 * k * k - 0.1 * k,
    0.5 * k / (1.0 + 0.1 * k),
    1.0, //
  );
}

Matrix4 _translation(double x, double y, double z) =>
    Matrix4.identity()..setTranslationRaw(x, y, z);

final _camera = Vector3(1.5, 2.0, 6.0);
final _sideCamera = Vector3(-3.0, 0.5, 1.0);

const _frame = 1.0 / 60.0;

void main() {
  test('more anchors than the capacity holds drop the oldest', () {
    // Default width and color, one anchor per frame.
    final rig = _Rig(maxPoints: 12, lifetime: 10.0);
    // Nothing expands before the first update.
    expect(rig.bind(_curvedTransform(0), _camera), isFalse);
    for (var k = 0; k < 40; k++) {
      final transform = _curvedTransform(k);
      rig.update(_frame, transform);
      // The first update records a single point, a degenerate strip.
      expect(rig.ribbon.pointCount, math.min(k + 1, 12));
      expect(rig.bind(transform, _camera), isTrue);
      // A second pass in the same frame, from another camera.
      rig.bind(transform, _sideCamera);
    }
    expect(rig.hash, 4223758427);
  });

  test('a width curve and a color gradient shape the ribbon', () {
    final rig = _Rig(
      maxPoints: 48,
      lifetime: 10.0,
      width: 0.4,
      minVertexDistance: 0.2,
      widthOverTrail: ParticleCurve([
        ParticleKeyframe(0.0, 0.2),
        ParticleKeyframe(0.3, 1.0),
        ParticleKeyframe(1.0, 0.0),
      ]),
      colorOverTrail: ColorGradient([
        ColorStop(0.0, Vector4(1.0, 0.9, 0.2, 1.0)),
        ColorStop(0.5, Vector4(1.0, 0.3, 0.1, 0.7)),
        ColorStop(1.0, Vector4(0.2, 0.1, 0.6, 0.0)),
      ]),
    );
    // The width, both curves and the anchor spacing change mid run.
    for (var k = 0; k < 48; k++) {
      if (k == 20) {
        rig.width = 0.15;
        rig.widthOverTrail = ParticleCurve.linear(from: 1.0, to: 0.25);
      }
      if (k == 30) {
        rig.minVertexDistance = 0.02;
        rig.colorOverTrail = null;
      }
      if (k == 40) rig.widthOverTrail = null;
      final transform = _curvedTransform(k);
      rig.update(_frame, transform);
      rig.bind(transform, _camera);
    }
    // Wide spacing skipped some frames, so fewer anchors than updates.
    expect(rig.ribbon.pointCount, 37);
    expect(rig.hash, 2460135746);
  });

  test('points expire by age and the ribbon empties out', () {
    final rig = _Rig(
      maxPoints: 16,
      lifetime: 0.1,
      colorOverTrail: ColorGradient.constant(Vector4(0.2, 0.4, 0.8, 0.5)),
    );
    var k = 0;
    final countAt = <int, int>{};
    for (var frame = 0; frame < 60; frame++) {
      // Moving, resting, moving again.
      if (frame < 20 || frame >= 28) k++;
      // Emission stops, the ribbon ages out, then it starts over.
      if (frame == 36) rig.emitting = false;
      if (frame == 50) rig.emitting = true;
      final transform = _curvedTransform(k);
      rig.update(_frame, transform);
      countAt[frame] = rig.ribbon.pointCount;
      rig.bind(transform, _camera);
    }
    // Capped by age well under the capacity.
    expect(rig.pointCounts.reduce(math.max), 8);
    // At rest the path shrinks to the head and one anchor.
    expect(countAt[27], 2);
    expect(countAt[49], 0);
    expect(countAt[50], 1);
    expect(countAt[59], 7);
    expect(rig.hash, 3427097950);
  });

  test('clear drops the path at once', () {
    final rig = _Rig(maxPoints: 8, lifetime: 10.0);
    for (var k = 0; k < 24; k++) {
      final transform = _curvedTransform(k);
      if (k == 10 || k == 11 || k == 17) {
        rig.clear();
        expect(rig.ribbon.pointCount, 0);
        // The strip keeps its last shape until the next update.
        expect(rig.bind(transform, _sideCamera), isTrue);
      }
      rig.update(_frame, transform);
      rig.bind(transform, _camera);
    }
    expect(rig.hash, 3699319859);
  });

  test('a camera on the path line still yields a strip', () {
    // With the camera on the path's own line, or on its head, the view
    // gives the strip no sideways direction.
    final rig = _Rig(maxPoints: 10, lifetime: 10.0, minVertexDistance: 0.1);
    for (var k = 0; k < 12; k++) {
      final transform = _translation(0.25 * k, 0.0, 0.0);
      rig.update(_frame, transform);
      rig.bind(transform, Vector3(40.0, 0.0, 0.0));
      rig.bind(transform, Vector3(0.25 * k, 0.0, 0.0));
    }
    for (var k = 0; k < 12; k++) {
      final transform = _translation(2.75, 0.25 * (k + 1), 0.0);
      rig.update(_frame, transform);
      rig.bind(transform, Vector3(2.75, 40.0, 0.0));
      rig.bind(transform, Vector3(2.75, 0.25 * (k + 1), 0.0));
    }
    expect(rig.ribbon.positions.every((value) => value.isFinite), isTrue);
    expect(rig.hash, 1523608651);
  });

  test('expandPolylineStrip writes only the strip it was given', () {
    final points = [Vector3(-1, 0, 0), Vector3(0, 0.5, 0), Vector3(1, 0, 0)];
    final positions = Float32List(24)..fillRange(0, 24, 7.0);
    final normals = Float32List(24)..fillRange(0, 24, 7.0);
    expandPolylineStrip(points, [0.2, 0.2, 0.2], _camera, positions, normals);
    final expanded = expandPolyline(
      points,
      widths: [0.2, 0.2, 0.2],
      widthMode: PolylineWidthMode.worldUnits,
      diskPoints: const [],
      drawStart: 0.0,
      drawEnd: 1.0,
      viewProjection: Matrix4.identity(),
      cameraPosition: _camera,
      viewportSize: const Size2D(1, 1),
    );
    expect(positions.sublist(0, 18), expanded.positions);
    expect(normals.sublist(0, 18), expanded.normals);
    expect(positions.sublist(18), everyElement(7.0));
    expect(normals.sublist(18), everyElement(7.0));
  });
}
