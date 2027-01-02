import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/geometry/mesh_geometry.dart';
import 'package:scene_3d/src/geometry/polyline_geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/physically_based_material.dart'
    show AlphaMode;
import 'package:scene_3d/src/material/unlit_material.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_3d/src/particles/distribution.dart';
import 'package:scene_3d/src/render/frame_transients.dart';

// TODO(particles): per-particle trails (a ribbon per particle of a
// ParticleSystem) are a natural follow-up and need per-ribbon particle ids.

/// An engine component that trails a camera-facing ribbon behind its owning
/// node as the node moves, for missiles, sword slashes, tracers, and debris.
///
/// Each frame the component records the node's world position: a new trail
/// point is anchored whenever the node has moved [minVertexDistance] from the
/// last anchor, the newest point continuously follows the node so the head
/// never lags, and points older than [lifetime] expire. The recorded path is
/// rendered as a strip that always faces the camera, with [width] shaped by
/// [widthOverTrail] and tinted by [colorOverTrail] from head (`0`) to tail
/// (`1`).
///
/// Points are recorded in world space, so the ribbon hangs in the world
/// where the node has been rather than dragging along rigidly with it. The
/// strip is an ordinary triangle mesh (the trail gradient rides the vertex
/// colors and its texture coordinates run head to tail along `u`), so it
/// pairs with any standard material; the default is a translucent
/// [UnlitMaterial] weighted fully to the vertex color, drawn without
/// culling. A custom [Material] must also disable culling, since a
/// camera-facing strip's winding flips wherever the path doubles back on
/// itself.
/// {@category Particles}
class TrailComponent extends MeshComponent {
  /// Creates a trail. [maxPoints] bounds the recorded path (oldest points
  /// expire first); [material] defaults to a translucent unlit material
  /// driven by the trail's vertex colors.
  factory TrailComponent({
    double width = 0.25,
    double lifetime = 0.6,
    double minVertexDistance = 0.05,
    int maxPoints = 48,
    ParticleCurve? widthOverTrail,
    ColorGradient? colorOverTrail,
    Material? material,
  }) {
    final ribbon = TrailRibbon(maxPoints);
    final geometry = _TrailGeometry(ribbon);
    final resolved =
        material ??
        (_TrailDefaultMaterial()
          ..alphaMode = AlphaMode.blend
          ..vertexColorWeight = 1.0);
    return TrailComponent._(
      ribbon,
      geometry,
      resolved,
      width: width,
      lifetime: lifetime,
      minVertexDistance: minVertexDistance,
      widthOverTrail: widthOverTrail,
      colorOverTrail: colorOverTrail,
    );
  }

  TrailComponent._(
    this._ribbon,
    this._geometry,
    Material material, {
    required this.width,
    required this.lifetime,
    required this.minVertexDistance,
    required this.widthOverTrail,
    required this.colorOverTrail,
  }) : super(Mesh(_geometry, material));

  /// The ribbon's width in world units at curve value `1`.
  double width;

  /// Seconds a recorded point lives before the tail consumes it.
  double lifetime;

  /// World distance the node must move before a new point is anchored.
  double minVertexDistance;

  /// Width multiplier over the trail, head (`0`) to tail (`1`). Defaults to
  /// a taper from full width at the head to zero at the tail.
  ParticleCurve? widthOverTrail;

  /// Color over the trail, head (`0`) to tail (`1`). Defaults to white
  /// fading out toward the tail.
  ColorGradient? colorOverTrail;

  /// Whether new points are recorded. While false the existing ribbon ages
  /// out naturally.
  bool emitting = true;

  /// The recorded path's capacity, fixed at construction.
  int get maxPoints => _ribbon.maxPoints;

  final TrailRibbon _ribbon;
  final _TrailGeometry _geometry;

  /// Forgets the recorded path (the ribbon disappears immediately).
  void clear() => _ribbon.clear();

  @override
  void update(double deltaSeconds) {
    _ribbon.update(
      deltaSeconds,
      node.globalTransform,
      emitting: emitting,
      width: width,
      lifetime: lifetime,
      minVertexDistance: minVertexDistance,
      widthOverTrail: widthOverTrail,
      colorOverTrail: colorOverTrail,
    );
    _geometry.updateColors(_ribbon.colors);
  }
}

/// A trail's recorded path and the ribbon buffers built from it.
///
/// Holds no GPU state. Every buffer and vector is allocated once and
/// rewritten in place, so [update] and [expand] allocate nothing.
@internal
class TrailRibbon {
  /// Creates a ribbon that records up to [maxPoints] points.
  TrailRibbon(this.maxPoints)
    : assert(maxPoints >= 2),
      colors = Float32List(maxPoints * 8),
      positions = Float32List(maxPoints * 6),
      normals = Float32List(maxPoints * 6),
      _worldPoints = List<Vector3>.generate(
        maxPoints + 1,
        (_) => Vector3.zero(),
        growable: false,
      ),
      _bornTimes = Float64List(maxPoints + 1),
      _localPoints = List<Vector3>.generate(
        maxPoints,
        (_) => Vector3.zero(),
        growable: false,
      ),
      _widths = Float64List(maxPoints);

  /// The recorded path's capacity.
  final int maxPoints;

  /// Vertex colors, two vertices per point, rewritten by [update].
  final Float32List colors;

  /// Node-local vertex positions, two per point, rewritten by [expand].
  final Float32List positions;

  /// Node-local vertex normals, two per point, rewritten by [expand].
  final Float32List normals;

  /// The number of points on the recorded path.
  int get pointCount => _count;

  // The recorded world path as a ring, head first from [_head]. The one
  // slot past [maxPoints] holds a new anchor until the tail expires.
  final List<Vector3> _worldPoints;
  final Float64List _bornTimes;
  int _head = 0;
  int _count = 0;
  double _time = 0.0;

  // The path in node-local space, padded to [maxPoints] with its tail.
  final List<Vector3> _localPoints;
  final Float64List _widths;
  bool _packed = false;

  final Vector3 _world = Vector3.zero();
  final Vector4 _color = Vector4.zero();
  final Matrix4 _inverse = Matrix4.zero();
  final Vector3 _localCamera = Vector3.zero();

  int _slot(int index) => (_head + index) % _worldPoints.length;

  // Anchors a new head at [world], recycling the ring's spare vector.
  void _pushHead(Vector3 world) {
    _head = (_head + _worldPoints.length - 1) % _worldPoints.length;
    _worldPoints[_head].setFrom(world);
    _bornTimes[_head] = _time;
    _count++;
  }

  /// Forgets the recorded path. The buffers keep their contents until the
  /// next [update].
  void clear() {
    _count = 0;
  }

  /// Advances the trail by [deltaSeconds] with its node at
  /// [worldTransform], then repacks the path and [colors].
  void update(
    double deltaSeconds,
    Matrix4 worldTransform, {
    required bool emitting,
    required double width,
    required double lifetime,
    required double minVertexDistance,
    required ParticleCurve? widthOverTrail,
    required ColorGradient? colorOverTrail,
  }) {
    _time += deltaSeconds;
    final storage = worldTransform.storage;
    final world = _world..setValues(storage[12], storage[13], storage[14]);

    if (emitting) {
      if (_count == 0) {
        _pushHead(world);
      } else {
        // The head follows the node continuously; a new anchor is dropped
        // once it has traveled far enough from the previous one.
        _worldPoints[_head].setFrom(world);
        _bornTimes[_head] = _time;
        final anchored = _worldPoints[_slot(_count > 1 ? 1 : 0)];
        if (_count == 1 || anchored.distanceTo(world) >= minVertexDistance) {
          _pushHead(world);
        }
      }
    }

    // Expire by age and by capacity (head stays, tail goes).
    while (_count > maxPoints ||
        (_count > 0 && _time - _bornTimes[_slot(_count - 1)] > lifetime)) {
      _count--;
    }

    // Repack into node-local space (the mesh renders under the moving
    // node's transform, but the ribbon must stay pinned in the world).
    final worldToLocal = _inverse
      ..setFrom(worldTransform)
      ..invert();
    _packed = true;
    final live = _count;
    if (live < 2) {
      // Degenerate, everything collapses to a zero-width point.
      final anchor = _localPoints[0];
      if (live == 0) {
        anchor.setZero();
      } else {
        anchor.setFrom(_worldPoints[_head]);
        worldToLocal.transform3(anchor);
      }
      for (var i = 1; i < maxPoints; i++) {
        _localPoints[i].setFrom(anchor);
      }
      _widths.fillRange(0, maxPoints, 0.0);
      colors.fillRange(0, colors.length, 0.0);
      return;
    }
    final color = _color;
    for (var i = 0; i < maxPoints; i++) {
      final clamped = i < live ? i : live - 1;
      final t = clamped / (live - 1);
      final local = _localPoints[i]..setFrom(_worldPoints[_slot(clamped)]);
      worldToLocal.transform3(local);
      // Points beyond the live tail collapse to zero width.
      _widths[i] = i < live
          ? width * (widthOverTrail?.sample(t) ?? (1.0 - t))
          : 0.0;
      if (colorOverTrail != null) {
        colorOverTrail.sample(t, color);
      } else {
        color.setValues(1, 1, 1, 1.0 - t);
      }
      final alpha = i < live ? color.w : 0.0;
      final o = i * 8;
      colors[o] = color.x;
      colors[o + 1] = color.y;
      colors[o + 2] = color.z;
      colors[o + 3] = alpha;
      colors[o + 4] = color.x;
      colors[o + 5] = color.y;
      colors[o + 6] = color.z;
      colors[o + 7] = alpha;
    }
  }

  /// Expands the packed path toward the world-space [cameraPosition] into
  /// [positions] and [normals], for a node at [modelTransform].
  ///
  /// Returns false and writes nothing before the first [update].
  bool expand(Matrix4 modelTransform, Vector3 cameraPosition) {
    if (!_packed) return false;
    // Expand toward the camera in local space (the points' space), so
    // bring the world camera position into it.
    if (_inverse.copyInverse(modelTransform) == 0.0) {
      throw ArgumentError.value(
        modelTransform,
        'modelTransform',
        'Matrix cannot be inverted',
      );
    }
    final localCamera = _localCamera..setFrom(cameraPosition);
    _inverse.transform3(localCamera);
    expandPolylineStrip(_localPoints, _widths, localCamera, positions, normals);
    return true;
  }
}

/// The default trail material: translucent unlit, drawn without culling. A
/// camera-facing strip's winding flips with the path direction relative to
/// the view (hairpins, direction reversals), so back-face culling would
/// blink segments in and out as the emitter turns.
class _TrailDefaultMaterial extends UnlitMaterial {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    pass.setCullMode(gpu.CullMode.none);
  }
}

/// The trail's strip geometry: a fixed-topology two-vertices-per-point
/// ribbon whose positions are expanded toward the camera at bind time (the
/// bind arguments carry the camera), with widths, colors, and points fed by
/// a [TrailRibbon].
class _TrailGeometry extends MeshGeometry {
  _TrailGeometry(this._ribbon)
    : super.fromArrays(
        positions: Float32List(_ribbon.maxPoints * 6),
        normals: _initialNormals(_ribbon.maxPoints),
        texCoords: _stripTexCoords(_ribbon.maxPoints),
        colors: Float32List(_ribbon.maxPoints * 8),
        indices: _stripIndices(_ribbon.maxPoints),
        storage: GeometryStorage.updatable,
      );

  final TrailRibbon _ribbon;

  // The strip's winding flips with the view, so the material-less passes
  // (selection mask) must not cull it either.
  @override
  bool get isDoubleSided => true;

  static Float32List _initialNormals(int maxPoints) {
    final normals = Float32List(maxPoints * 6);
    for (var i = 0; i < maxPoints * 2; i++) {
      normals[i * 3 + 2] = 1.0;
    }
    return normals;
  }

  static Float32List _stripTexCoords(int maxPoints) {
    final uv = Float32List(maxPoints * 4);
    for (var i = 0; i < maxPoints; i++) {
      final u = maxPoints > 1 ? i / (maxPoints - 1) : 0.0;
      uv[i * 4] = u;
      uv[i * 4 + 1] = 0.0;
      uv[i * 4 + 2] = u;
      uv[i * 4 + 3] = 1.0;
    }
    return uv;
  }

  static List<int> _stripIndices(int maxPoints) {
    final indices = <int>[];
    for (var i = 0; i < maxPoints - 1; i++) {
      final a = i * 2;
      indices.addAll([a, a + 1, a + 2, a + 1, a + 3, a + 2]);
    }
    return indices;
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    if (_ribbon.expand(modelTransform, cameraPosition)) {
      updatePositions(_ribbon.positions);
      updateNormals(_ribbon.normals);
    }
    super.bind(
      pass,
      transientsBuffer,
      modelTransform,
      cameraTransform,
      cameraPosition,
      shaderOverride: shaderOverride,
    );
  }
}
