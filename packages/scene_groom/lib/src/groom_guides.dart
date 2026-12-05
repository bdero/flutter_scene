import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'groom_asset.dart';
import 'groom_mask.dart';

/// A right-handed frame at a root. [tangent] may be a comb direction projected
/// onto the surface. Its projection must be nonzero.
final class GroomRoot {
  GroomRoot({
    required this.id,
    required this.group,
    required Vector3 position,
    required Vector3 normal,
    required Vector3 tangent,
    Vector2? uv,
  }) : _position = position.clone(),
       _normal = normal.clone(),
       _tangent = tangent.clone(),
       _uv = uv?.clone() {
    if (id < 0 ||
        id > 0xffffffff ||
        group < 0 ||
        [
          position,
          normal,
          tangent,
        ].any((v) => v.storage.any((x) => !x.isFinite)) ||
        normal.length2 < 1e-12 ||
        (uv != null && (!uv.x.isFinite || !uv.y.isFinite))) {
      throw ArgumentError('Invalid groom root frame or identifiers.');
    }
    _normal.normalize();
    _tangent.addScaled(_normal, -_tangent.dot(_normal));
    if (_tangent.length2 < 1e-12) {
      throw ArgumentError('Root tangent must have an in-plane component.');
    }
    _tangent.normalize();
    _bitangent = _normal.cross(_tangent);
  }

  final int id, group;
  final Vector3 _position, _normal, _tangent;
  final Vector2? _uv;
  late final Vector3 _bitangent;

  Vector3 get position => _position.clone();

  Vector3 _local(Vector3 point) {
    final delta = point - _position;
    return Vector3(
      delta.dot(_tangent),
      delta.dot(_bitangent),
      delta.dot(_normal),
    );
  }

  Vector3 _world(Vector3 offset) => _position.clone()
    ..addScaled(_tangent, offset.x)
    ..addScaled(_bitangent, offset.y)
    ..addScaled(_normal, offset.z);
}

/// An authored curve expressed in the same object space as its root frame.
final class GroomGuide {
  GroomGuide(GroomRoot root, List<Vector3> points)
    : root = root,
      _points = points.map(root._local).toList(growable: false) {
    if (_points.length < 2 ||
        _points.any((point) => point.storage.any((v) => !v.isFinite)) ||
        _points.first.length2 > 1e-9) {
      throw ArgumentError(
        'A guide requires finite points beginning at its root.',
      );
    }
    _distances = [0];
    for (var i = 1; i < _points.length; i++) {
      _distances.add(_distances.last + _points[i].distanceTo(_points[i - 1]));
    }
    if (_distances.last <= 0) {
      throw ArgumentError('Guide length must be positive.');
    }
  }

  final GroomRoot root;
  final List<Vector3> _points;
  late final List<double> _distances;

  Vector3 _sample(double t) {
    final distance = t * _distances.last;
    var right = 1;
    while (right < _points.length - 1 && _distances[right] < distance) {
      right++;
    }
    final left = right - 1;
    final span = _distances[right] - _distances[left];
    final fraction = span <= 0 ? 0.0 : (distance - _distances[left]) / span;
    return _points[left] * (1 - fraction) + _points[right] * fraction;
  }
}

/// One groom group's layer controls. Use separate groups for fine underfur
/// and guard hairs so nearby guides from the two coats never cross-blend.
final class GroomGuideLayer {
  GroomGuideLayer({
    this.length = 1,
    this.lengthVariation = .15,
    this.clump = .25,
    this.radius = .001,
    this.density,
    this.clearance,
  }) {
    if (!length.isFinite ||
        length <= 0 ||
        !lengthVariation.isFinite ||
        lengthVariation < 0 ||
        lengthVariation >= 1 ||
        !clump.isFinite ||
        clump < 0 ||
        clump > 1 ||
        !radius.isFinite ||
        radius <= 0) {
      throw ArgumentError(
        'Invalid groom layer length, variation, clump, or radius.',
      );
    }
  }

  final double length, lengthVariation, clump, radius;
  final GroomMaskMap? density;
  final GroomClearance? clearance;
}

/// Generates follower curves by interpolating up to [neighbors] nearby
/// guides in the root frame. Guide influence is limited to the same group.
final class GroomGuideField {
  GroomGuideField(
    Iterable<GroomGuide> guides, {
    this.neighbors = 3,
    this.seed = 0,
  }) {
    RangeError.checkValueInInterval(neighbors, 1, 8, 'neighbors');
    final ids = <int>{};
    for (final guide in guides) {
      if (!ids.add(guide.root.id)) {
        throw ArgumentError('Guide IDs must be unique.');
      }
      (_groups[guide.root.group] ??= []).add(guide);
    }
    if (_groups.isEmpty) throw ArgumentError('At least one guide is required.');
  }

  final int neighbors, seed;
  final Map<int, List<GroomGuide>> _groups = {};

  List<({GroomGuide guide, double distance})> _nearest(GroomRoot root) {
    final group = _groups[root.group];
    if (group == null) {
      throw ArgumentError('No guides for group ${root.group}.');
    }
    final nearest = <({GroomGuide guide, double distance})>[];
    for (final guide in group) {
      final distance = root._position.distanceToSquared(guide.root._position);
      final next = (guide: guide, distance: distance);
      var at = nearest.length;
      while (at > 0 &&
          (nearest[at - 1].distance > distance ||
              (nearest[at - 1].distance == distance &&
                  nearest[at - 1].guide.root.id > guide.root.id))) {
        at--;
      }
      if (at >= neighbors) continue;
      nearest.insert(at, next);
      if (nearest.length > neighbors) nearest.removeLast();
    }
    return nearest;
  }

  /// Returns the untrimmed follower polyline, or null if density rejects it.
  /// Use [build] to apply the clearance field and construct tapered radii.
  List<Vector3>? follower(
    GroomRoot root,
    GroomGuideLayer layer, {
    int points = 6,
  }) => _follower(root, layer, points)?.path;

  ({List<Vector3> path, int guideId})? _follower(
    GroomRoot root,
    GroomGuideLayer layer,
    int points,
  ) {
    RangeError.checkValueInInterval(points, 2, 128, 'points');
    final density = layer.density;
    if (density != null) {
      final uv = root._uv;
      if (uv == null) {
        throw ArgumentError('A painted density mask requires root UVs.');
      }
      if (!density.keepsRoot(uv, root.id, seed: seed)) return null;
    }
    final nearest = _nearest(root);
    final primary = nearest.first.guide;
    final weights = [
      for (final entry in nearest) 1 / math.max(entry.distance, 1e-8),
    ];
    final sum = weights.fold(0.0, (a, b) => a + b);
    final length =
        layer.length *
        (1 +
            layer.lengthVariation *
                (2 * groomStableFraction(root.id, seed ^ 1237) - 1));
    final clump = root._local(primary.root._position);
    clump.z = 0;
    final maxClump = primary._distances.last * .32;
    if (clump.length > maxClump) clump.scale(maxClump / clump.length);
    return (
      guideId: primary.root.id,
      path: [
        for (var point = 0; point < points; point++)
          _interpolate(
            root,
            nearest,
            weights,
            sum,
            length,
            clump,
            layer.clump,
            point / (points - 1),
          ),
      ],
    );
  }

  Vector3 _interpolate(
    GroomRoot root,
    List<({GroomGuide guide, double distance})> nearest,
    List<double> weights,
    double sum,
    double length,
    Vector3 clump,
    double clumpStrength,
    double t,
  ) {
    final offset = Vector3.zero();
    for (var i = 0; i < nearest.length; i++) {
      offset.addScaled(nearest[i].guide._sample(t), length * weights[i] / sum);
    }
    offset.addScaled(clump, clumpStrength * t * t);
    return root._world(offset);
  }

  /// Generates an asset with stable IDs, groups, guide IDs and root UVs when
  /// every retained root has them. A zero-clearance intersection terminates
  /// the strand so later points can't emerge through the excluded region.
  GroomAsset build(
    Iterable<GroomRoot> roots,
    Map<int, GroomGuideLayer> layers, {
    int points = 6,
  }) {
    final offsets = [0], ids = <int>[], groups = <int>[], guideIds = <int>[];
    final positions = <double>[],
        radii = <double>[],
        normals = <double>[],
        uvs = <double>[];
    var hasUvs = true;
    for (final root in roots) {
      final layer = layers[root.group];
      if (layer == null) {
        throw ArgumentError('No layer controls for group ${root.group}.');
      }
      final follower = _follower(root, layer, points);
      if (follower == null) continue;
      final path = follower.path;
      final mask = layer.clearance;
      if (mask != null &&
          (mask.sample(path.first) == 0 ||
              mask.sampleSegment(path.first, path[1]) == 0)) {
        continue;
      }
      for (var i = 0; i < path.length; i++) {
        final factor = mask == null
            ? 1.0
            : (i == 0
                  ? mask.sample(path[i])
                  : mask.sampleSegment(path[i - 1], path[i]));
        if (factor == 0) {
          radii.last = 0;
          break;
        }
        positions.addAll(path[i].storage);
        normals.addAll(root._normal.storage);
        radii.add(layer.radius * (1 - i / (path.length - 1)) * factor);
      }
      offsets.add(radii.length);
      ids.add(root.id);
      groups.add(root.group);
      guideIds.add(follower.guideId);
      final uv = root._uv;
      if (uv == null) {
        hasUvs = false;
      } else {
        uvs.addAll(uv.storage);
      }
    }
    if (ids.isEmpty) {
      throw ArgumentError('Density and clearance removed every follower.');
    }
    return GroomAsset(
      offsets: Uint32List.fromList(offsets),
      positions: Float32List.fromList(positions),
      radii: Float32List.fromList(radii),
      normals: Float32List.fromList(normals),
      metadata: GroomMetadata(
        strandIds: ids,
        groupIds: groups,
        guideIds: guideIds,
        rootUvs: hasUvs ? uvs : null,
      ),
    );
  }
}
