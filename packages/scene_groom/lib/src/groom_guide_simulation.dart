import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

/// Collision sphere in the same space as the guide positions.
final class GroomCollider {
  GroomCollider(Vector3 center, this.radius) : center = center.clone() {
    if (!radius.isFinite ||
        radius <= 0 ||
        this.center.storage.any((v) => !v.isFinite)) {
      throw ArgumentError('A groom collider needs a finite center and radius.');
    }
  }

  final Vector3 center;
  final double radius;
}

/// CPU guide simulation for a small subset of a groom. The caller drives the
/// root of every guide from a skinned head or body. Rest-shape attraction
/// preserves authored curl, and position constraints limit stretching.
final class GroomGuideSimulation {
  GroomGuideSimulation({
    required Uint32List offsets,
    required Float32List restPoints,
  }) : _offsets = Uint32List.fromList(offsets),
       _rest = Float32List.fromList(restPoints),
       _positions = Float32List.fromList(restPoints),
       _previous = Float32List.fromList(restPoints) {
    if (restPoints.length % 3 != 0 ||
        offsets.length < 2 ||
        offsets.first != 0 ||
        offsets.last != restPoints.length ~/ 3 ||
        restPoints.any((v) => !v.isFinite)) {
      throw ArgumentError('Guide offsets must span finite xyz positions.');
    }
    final lengths = _lengths = Float32List(offsets.last);
    for (var guide = 0; guide < offsets.length - 1; guide++) {
      final start = offsets[guide], end = offsets[guide + 1];
      if (end < start + 2 || end > offsets.last) {
        throw ArgumentError('A guide requires at least two points.');
      }
      for (var p = start + 1; p < end; p++) {
        final i = p * 3;
        final x = _rest[i] - _rest[i - 3];
        final y = _rest[i + 1] - _rest[i - 2];
        final z = _rest[i + 2] - _rest[i - 1];
        lengths[p] = math.sqrt(x * x + y * y + z * z);
      }
    }
  }

  final Uint32List _offsets;
  final Float32List _rest, _positions, _previous;
  late final Float32List _lengths;
  int get guideCount => _offsets.length - 1;

  /// Copies a pose for offline cache storage or rebuilding render strands.
  Float32List copyPoints() => Float32List.fromList(_positions);

  void reset() {
    _positions.setAll(0, _rest);
    _previous.setAll(0, _rest);
  }

  /// Advances one fixed simulation step. Supply xyz values for animated guide
  /// roots in the same order as the input guides. Leave roots unset to pin
  /// them at rest. The solver is intended for guides, where rebuilding a dense
  /// groom from the result is an independent operation.
  void step(
    double dt, {
    required Vector3 acceleration,
    Float32List? roots,
    List<GroomCollider> colliders = const [],
    double damping = .16,
    double shapeStrength = 24,
    int iterations = 5,
  }) {
    if (!dt.isFinite ||
        dt <= 0 ||
        dt > 1 / 20 ||
        !damping.isFinite ||
        damping < 0 ||
        damping > 1 ||
        !shapeStrength.isFinite ||
        shapeStrength < 0 ||
        iterations < 1 ||
        iterations > 32 ||
        acceleration.storage.any((v) => !v.isFinite) ||
        (roots != null &&
            (roots.length != guideCount * 3 ||
                roots.any((v) => !v.isFinite)))) {
      throw ArgumentError(
        'Invalid fixed step, roots, or guide solver settings.',
      );
    }
    final dt2 = dt * dt;
    for (var g = 0; g < guideCount; g++) {
      final start = _offsets[g], end = _offsets[g + 1];
      for (var axis = 0; axis < 3; axis++) {
        final root = start * 3 + axis;
        final anchored = roots?[g * 3 + axis] ?? _rest[root];
        final offset = anchored - _rest[root];
        _positions[root] = anchored;
        _previous[root] = anchored;
        for (var p = start + 1; p < end; p++) {
          final i = p * 3 + axis;
          final current = _positions[i];
          final velocity = (current - _previous[i]) * (1 - damping);
          final restore = (_rest[i] + offset - current) * shapeStrength;
          _positions[i] =
              current + velocity + (acceleration[axis] + restore) * dt2;
          _previous[i] = current;
        }
      }
      for (var iteration = 0; iteration < iterations; iteration++) {
        for (var p = start + 1; p < end; p++) {
          final i = p * 3;
          final x = _positions[i] - _positions[i - 3];
          final y = _positions[i + 1] - _positions[i - 2];
          final z = _positions[i + 2] - _positions[i - 1];
          final distance = math.sqrt(x * x + y * y + z * z);
          if (distance > 1e-8) {
            final pinned = p == start + 1;
            final correction = (1 - _lengths[p] / distance) * (pinned ? 1 : .5);
            _positions[i] -= x * correction;
            _positions[i + 1] -= y * correction;
            _positions[i + 2] -= z * correction;
            if (!pinned) {
              _positions[i - 3] += x * correction;
              _positions[i - 2] += y * correction;
              _positions[i - 1] += z * correction;
            }
          }
        }
        for (var p = start + 1; p < end; p++) {
          for (final collider in colliders) {
            _collide(p * 3, collider);
          }
        }
      }
    }
  }

  void _collide(int i, GroomCollider collider) {
    final x = _positions[i] - collider.center.x;
    final y = _positions[i + 1] - collider.center.y;
    final z = _positions[i + 2] - collider.center.z;
    final distance2 = x * x + y * y + z * z;
    if (distance2 >= collider.radius * collider.radius) return;
    if (distance2 < 1e-12) {
      _positions[i + 1] = collider.center.y + collider.radius;
      return;
    }
    final scale = collider.radius / math.sqrt(distance2);
    _positions[i] = collider.center.x + x * scale;
    _positions[i + 1] = collider.center.y + y * scale;
    _positions[i + 2] = collider.center.z + z * scale;
  }
}
