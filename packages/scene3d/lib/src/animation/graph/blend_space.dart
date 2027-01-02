/// Nodes that average animations placed along a line or over a plane.
library;

import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

import 'graph.dart';
import 'parameters.dart';

/// Blends the two animations either side of a number, such as idle, walk
/// and run by speed.
/// {@category Animation}
class AnimationBlendSpace1D extends AnimationGraphNode {
  /// Places each node at the value of [parameter] it belongs to.
  ///
  /// With [sync], the default, the nodes play at one pace, in step, so the
  /// feet of a walk and a run land together. That wants animations that
  /// start on the same foot. [smoothing] is the seconds the blend takes to
  /// cover most of a change in the parameter.
  const AnimationBlendSpace1D(
    this.parameter,
    this.points, {
    this.sync = true,
    this.smoothing = 0,
  });

  /// What picks the blend.
  final AnimationNumber parameter;

  /// The nodes, by the value each is at full weight for.
  final Map<double, AnimationGraphNode> points;

  /// Whether the nodes play in step.
  final bool sync;

  /// The seconds most of a change in the parameter takes to show.
  final double smoothing;

  @internal
  @override
  AnimationNodeRuntime build(AnimationGraphSite site) {
    final sorted = [...points.entries]..sort((a, b) => a.key.compareTo(b.key));
    return _LineRuntime(
      [for (final entry in sorted) entry.key],
      AnimationFollower(parameter, smoothing),
      [for (final entry in sorted) entry.value.build(site)],
      sync: sync,
    );
  }
}

/// Blends from one node to another as a number goes from 0 to 1.
/// {@category Animation}
class AnimationBlendNode extends AnimationBlendSpace1D {
  /// Gives [to] the share [amount] says, and [from] the rest.
  AnimationBlendNode(
    AnimationGraphNode from,
    AnimationGraphNode to,
    AnimationNumber amount, {
    super.sync = false,
    super.smoothing,
  }) : super(amount, {0: from, 1: to});
}

class _LineRuntime extends AnimationMixRuntime {
  _LineRuntime(this.at, this.follower, super.children, {required super.sync});

  final List<double> at;
  final AnimationFollower follower;
  double _value = 0;

  @override
  void reset() => follower.reset();

  @override
  void weigh(double deltaSeconds) {
    _value = follower.follow(deltaSeconds);
    weights.fillRange(0, weights.length, 0);
    if (at.isEmpty) return;
    var above = 0;
    while (above < at.length && at[above] <= _value) {
      above++;
    }
    if (above == 0 || above == at.length) {
      weights[above == 0 ? 0 : above - 1] = 1;
      return;
    }
    final share = (_value - at[above - 1]) / (at[above] - at[above - 1]);
    weights[above - 1] = 1 - share;
    weights[above] = share;
  }

  @override
  Map<String, Object?> describe() => {
    'kind': 'blend1D',
    'parameter': follower.parameter.name,
    'value': _value,
    'children': describeChildren(),
  };
}

/// Blends the animations around a point on a plane, such as strafes by the
/// direction a character moves in.
///
/// The positions are joined into triangles and a point blends the three
/// corners of the one it is in, so at most three animations play at once. A
/// point outside them all blends the nearest edge.
/// {@category Animation}
class AnimationBlendSpace2D extends AnimationGraphNode {
  /// Places each node at the values of [x] and [y] it belongs to. [sync]
  /// and [smoothing] are as for [AnimationBlendSpace1D].
  const AnimationBlendSpace2D(
    this.x,
    this.y,
    this.points, {
    this.sync = true,
    this.smoothing = 0,
  });

  /// What picks the blend along X.
  final AnimationNumber x;

  /// What picks the blend along Y.
  final AnimationNumber y;

  /// The nodes, by the `(x, y)` each is at full weight for.
  final Map<(double, double), AnimationGraphNode> points;

  /// Whether the nodes play in step.
  final bool sync;

  /// The seconds most of a change in the parameters takes to show.
  final double smoothing;

  @internal
  @override
  AnimationNodeRuntime build(AnimationGraphSite site) => _PlaneRuntime(
    BlendPlane([for (final (x, y) in points.keys) Vector2(x, y)]),
    AnimationFollower(x, smoothing),
    AnimationFollower(y, smoothing),
    [for (final node in points.values) node.build(site)],
    sync: sync,
  );
}

class _PlaneRuntime extends AnimationMixRuntime {
  _PlaneRuntime(
    this.plane,
    this.x,
    this.y,
    super.children, {
    required super.sync,
  });

  final BlendPlane plane;
  final AnimationFollower x;
  final AnimationFollower y;
  final Vector2 _at = Vector2.zero();

  @override
  void reset() {
    x.reset();
    y.reset();
  }

  @override
  void weigh(double deltaSeconds) {
    _at.setValues(x.follow(deltaSeconds), y.follow(deltaSeconds));
    plane.weigh(_at, weights);
  }

  @override
  Map<String, Object?> describe() => {
    'kind': 'blend2D',
    'parameters': [x.parameter.name, y.parameter.name],
    'value': [_at.x, _at.y],
    'children': describeChildren(),
  };
}

/// Points on a plane joined into Delaunay triangles, which weighs the points
/// around a position.
@internal
class BlendPlane {
  /// Joins up [points].
  BlendPlane(this.points) {
    _triangulate();
    if (triangles.isNotEmpty) {
      for (final (a, b, c) in triangles) {
        _edges.addAll([(a, b), (b, c), (c, a)]);
      }
      return;
    }
    // Points on one line have no triangles, only the way along them.
    final order = [for (var i = 0; i < points.length; i++) i]
      ..sort((a, b) {
        final byX = points[a].x.compareTo(points[b].x);
        return byX != 0 ? byX : points[a].y.compareTo(points[b].y);
      });
    for (var i = 0; i + 1 < order.length; i++) {
      _edges.add((order[i], order[i + 1]));
    }
  }

  /// The points joined.
  final List<Vector2> points;

  /// The triangles, as indices into [points].
  final List<(int, int, int)> triangles = [];

  final List<(int, int)> _edges = [];

  // Adds the points one at a time to a triangle around them all, each time
  // opening up the triangles whose circle holds the new point.
  void _triangulate() {
    if (points.length < 3) return;
    var low = points.first.clone();
    var high = points.first.clone();
    for (final point in points) {
      low = Vector2(math.min(low.x, point.x), math.min(low.y, point.y));
      high = Vector2(math.max(high.x, point.x), math.max(high.y, point.y));
    }
    final size = math.max(high.x - low.x, high.y - low.y);
    if (size <= 0) return;
    // In units of the whole, so one tolerance fits every scale.
    final all = <(double, double)>[
      for (final point in points)
        ((point.x - low.x) / size, (point.y - low.y) / size),
      (-1e4, -1e4),
      (1e4, -1e4),
      (0, 1e4),
    ];
    final n = points.length;
    double side(int a, int b, (double, double) p) {
      final (ax, ay) = all[a];
      final (bx, by) = all[b];
      return (bx - ax) * (p.$2 - ay) - (by - ay) * (p.$1 - ax);
    }

    // Whether [p] is inside the circle around a counterclockwise triangle.
    bool holds((int, int, int) triangle, (double, double) p) {
      final (a, b, c) = triangle;
      final ax = all[a].$1 - p.$1, ay = all[a].$2 - p.$2;
      final bx = all[b].$1 - p.$1, by = all[b].$2 - p.$2;
      final cx = all[c].$1 - p.$1, cy = all[c].$2 - p.$2;
      final determinant =
          (ax * ax + ay * ay) * (bx * cy - cx * by) -
          (bx * bx + by * by) * (ax * cy - cx * ay) +
          (cx * cx + cy * cy) * (ax * by - bx * ay);
      return determinant > 1e-9;
    }

    var found = [(n, n + 1, n + 2)];
    for (var i = 0; i < n; i++) {
      final open = found.where((triangle) => holds(triangle, all[i])).toList();
      final rim = <(int, int)>{};
      for (final (a, b, c) in open) {
        for (final (from, to) in [(a, b), (b, c), (c, a)]) {
          // An edge two of them share runs both ways and is inside the hole.
          if (!rim.remove((to, from))) rim.add((from, to));
        }
      }
      found = [
        for (final triangle in found)
          if (!open.contains(triangle)) triangle,
        for (final (from, to) in rim)
          if (side(from, to, all[i]) > 1e-9) (from, to, i),
      ];
    }
    triangles.addAll(found.where((t) => t.$1 < n && t.$2 < n && t.$3 < n));
  }

  /// Sets [weights] to the share of each point at [at], adding up to one.
  void weigh(Vector2 at, List<double> weights) {
    weights.fillRange(0, weights.length, 0);
    if (points.isEmpty) return;
    for (final (a, b, c) in triangles) {
      final pa = points[a], pb = points[b], pc = points[c];
      final area = (pb - pa).cross(pc - pa);
      final wa = (pb - at).cross(pc - at) / area;
      final wb = (pc - at).cross(pa - at) / area;
      final wc = 1 - wa - wb;
      if (wa < -1e-9 || wb < -1e-9 || wc < -1e-9) continue;
      weights[a] = math.max(0, wa);
      weights[b] = math.max(0, wb);
      weights[c] = math.max(0, wc);
      return;
    }
    var from = 0;
    var to = 0;
    var share = 0.0;
    var nearest = double.infinity;
    if (_edges.isEmpty) nearest = 0;
    for (final (a, b) in _edges) {
      final along = points[b] - points[a];
      final length2 = along.length2;
      final t = length2 <= 0
          ? 0.0
          : clampDouble((at - points[a]).dot(along) / length2, 0, 1);
      final distance = (points[a] + along * t).distanceToSquared(at);
      if (distance >= nearest) continue;
      nearest = distance;
      from = a;
      to = b;
      share = t;
    }
    weights[from] = 1 - share;
    weights[to] += share;
  }
}
