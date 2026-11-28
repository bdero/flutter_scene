import 'dart:math' as math;

import 'package:flutter_scene/src/animation.dart' show DecomposedTransform;
import 'package:flutter_scene/src/node.dart';
import 'package:vector_math/vector_math.dart';

/// A node on its parent's XY plane: 2D position, rotation, scale and skew,
/// with y up and rotation counterclockwise in radians.
///
/// It is an ordinary [Node], so it composes with 3D parents and children,
/// and its transform is still the [localTransform] matrix underneath. The 2D
/// components are kept beside the matrix, so they read back as written (a
/// negative scale stays a negative scale rather than becoming a flip plus a
/// half turn). Local z and scale z are pinned to 0 and 1: every way of
/// setting the transform, the inherited 3D ones included, keeps only its XY
/// part, and a matrix assigned directly is decomposed into the 2D components.
///
/// Ordering among 2D content ([zIndex], [zAsRelative], [ySort],
/// [ySortOrigin], [sortGroup]) and [modulate] belong to the node, so they
/// apply to everything it draws and, where noted, to its children.
// TODO(canvas-barrel): export through a 2D barrel with the rest of the
// retained canvas, each symbol with its doc category.
base class Node2D extends Node {
  /// Creates a node at [position] with [rotation] (radians, counterclockwise),
  /// [scale] and [skew] (radians).
  Node2D({
    super.name,
    Vector2? position,
    double rotation = 0,
    Vector2? scale,
    double skew = 0,
  }) : _rotation = rotation,
       _skew = skew {
    if (position != null) _position.setFrom(position);
    if (scale != null) _scale.setFrom(scale);
    _write();
  }

  final Vector2 _position = Vector2.zero();
  double _rotation;
  final Vector2 _scale = Vector2(1, 1);
  double _skew;

  /// The position relative to the parent. The getter returns a copy.
  Vector2 get position2D => _position.clone();
  set position2D(Vector2 value) {
    _position.setFrom(value);
    _write();
  }

  /// The counterclockwise rotation relative to the parent, in radians.
  double get rotation2D => _rotation;
  set rotation2D(double value) {
    _rotation = value;
    _write();
  }

  /// The scale relative to the parent. The getter returns a copy.
  Vector2 get scale2D => _scale.clone();
  set scale2D(Vector2 value) {
    _scale.setFrom(value);
    _write();
  }

  /// The angle in radians the local y axis leans from perpendicular to the
  /// x axis, positive toward -x.
  double get skew2D => _skew;
  set skew2D(double value) {
    _skew = value;
    _write();
  }

  /// Turns the node counterclockwise by [radians].
  void rotate2D(double radians) => rotation2D = _rotation + radians;

  /// The position in world space, on the world XY plane.
  Vector2 get globalPosition2D {
    final m = globalTransform.storage;
    return Vector2(m[12], m[13]);
  }

  set globalPosition2D(Vector2 value) {
    final parentGlobal = parent?.globalTransform;
    if (parentGlobal == null) {
      position2D = value;
      return;
    }
    final local = Matrix4.inverted(
      parentGlobal,
    ).transform3(Vector3(value.x, value.y, 0));
    position2D = Vector2(local.x, local.y);
  }

  /// The world-space rotation: the angle of the world x axis this node maps
  /// its own x axis to.
  double get globalRotation2D => _Affine2.of(globalTransform).rotation;
  set globalRotation2D(double value) {
    _editGlobal((global) {
      final s = global.scale;
      global.compose(value, s.x, s.y, global.skew);
    }, (local) => _rotation = local.rotation);
  }

  /// The world-space scale.
  Vector2 get globalScale2D => _Affine2.of(globalTransform).scale;
  set globalScale2D(Vector2 value) {
    _editGlobal((global) {
      global.compose(global.rotation, value.x, value.y, global.skew);
    }, (local) => _scale.setFrom(local.scale));
  }

  /// The world-space skew.
  double get globalSkew2D => _Affine2.of(globalTransform).skew;
  set globalSkew2D(double value) {
    _editGlobal((global) {
      final s = global.scale;
      global.compose(global.rotation, s.x, s.y, value);
    }, (local) => _skew = local.skew);
  }

  /// Turns the node so its x axis points at [target], a world position.
  void lookAt2D(Vector2 target) {
    final from = globalPosition2D;
    globalRotation2D = math.atan2(target.y - from.y, target.x - from.x);
  }

  /// The order this node draws in among its canvas layer's 2D content:
  /// higher draws later. Added to the parent's effective z unless
  /// [zAsRelative] is false, and compared across the whole layer, so a node
  /// can draw apart from its transform parent.
  int zIndex = 0;

  /// Whether [zIndex] adds to the parent's effective z (the default) or
  /// stands alone.
  bool zAsRelative = true;

  /// Whether this node's child subtrees draw in order of world y, larger y
  /// (lower on screen) first, rather than in tree order.
  bool ySort = false;

  /// The offset from this node's origin of the point it is y-sorted by, such
  /// as a character's feet.
  final Vector2 ySortOrigin = Vector2.zero();

  /// Whether this node's subtree sorts as one unit at this node's place, so
  /// its parts never interleave with other content.
  bool sortGroup = false;

  /// An RGBA color multiplied into everything this node and its descendants
  /// draw, in their canvas layer's color space.
  final Vector4 modulate = Vector4(1, 1, 1, 1);

  // Writes the matrix from the components.
  void _write() => super.mutateLocalTransform(
    (m) =>
        (_Affine2()
              ..compose(_rotation, _scale.x, _scale.y, _skew)
              ..tx = _position.x
              ..ty = _position.y)
            .writeTo(m),
  );

  // Takes the components from [matrix]'s XY part.
  void _read(Matrix4 matrix) {
    final affine = _Affine2.of(matrix);
    _position.setValues(affine.tx, affine.ty);
    _rotation = affine.rotation;
    _scale.setFrom(affine.scale);
    _skew = affine.skew;
  }

  // Applies [edit] to the world transform, solves the local one under the
  // parent, and takes the component [apply] reads from it.
  void _editGlobal(
    void Function(_Affine2 global) edit,
    void Function(_Affine2 local) apply,
  ) {
    final parentGlobal = parent?.globalTransform;
    final parentAffine = parentGlobal == null
        ? _Affine2()
        : _Affine2.of(parentGlobal);
    final global = parentAffine.multiply(_Affine2.of(localTransform));
    edit(global);
    apply(parentAffine.inverse().multiply(global));
    _write();
  }

  /// Assigning a matrix keeps its XY part as the 2D components.
  @override
  set localTransform(Matrix4 value) {
    _read(value);
    _write();
  }

  @override
  void mutateLocalTransform(void Function(Matrix4 transform) edit) {
    super.mutateLocalTransform(edit);
    _read(localTransform);
    _write();
  }

  /// Keeps the authored XY components of [trs], its scale's signs included,
  /// and the twist of its rotation about z.
  @override
  void setLocalTransformTrs(DecomposedTransform trs) {
    final q = trs.rotation;
    _position.setValues(trs.translation.x, trs.translation.y);
    _rotation = 2 * math.atan2(q.z, q.w);
    _scale.setValues(trs.scale.x, trs.scale.y);
    _skew = 0;
    _write();
  }

  /// Keeps x and y; z stays 0.
  @override
  set position(Vector3 value) => position2D = Vector2(value.x, value.y);

  /// Keeps the twist of [value] about z.
  @override
  set rotation(Quaternion value) =>
      rotation2D = 2 * math.atan2(value.z, value.w);

  /// Keeps x and y; z stays 1.
  @override
  set scale(Vector3 value) => scale2D = Vector2(value.x, value.y);
}

// A 2D affine transform: x axis (a, b), y axis (c, d), translation (tx, ty).
class _Affine2 {
  _Affine2();

  _Affine2.of(Matrix4 m) {
    final s = m.storage;
    a = s[0];
    b = s[1];
    c = s[4];
    d = s[5];
    tx = s[12];
    ty = s[13];
  }

  double a = 1, b = 0, c = 0, d = 1, tx = 0, ty = 0;

  // The x axis turned by [rotation] and scaled by [sx]; the y axis turned
  // by [rotation] plus [skew] and scaled by [sy].
  void compose(double rotation, double sx, double sy, double skew) {
    a = math.cos(rotation) * sx;
    b = math.sin(rotation) * sx;
    c = -math.sin(rotation + skew) * sy;
    d = math.cos(rotation + skew) * sy;
  }

  double get _determinant => a * d - b * c;

  double get rotation => math.atan2(b, a);

  // A mirrored transform reads as a negative y scale.
  Vector2 get scale => Vector2(
    math.sqrt(a * a + b * b),
    (_determinant < 0 ? -1 : 1) * math.sqrt(c * c + d * d),
  );

  double get skew {
    final xLength = math.sqrt(a * a + b * b);
    final yLength = math.sqrt(c * c + d * d);
    if (xLength == 0 || yLength == 0) return 0;
    final sign = _determinant < 0 ? -1 : 1;
    // The y axis's lean from perpendicular to the x axis.
    final cross = (a * d - b * c) * sign / (xLength * yLength);
    final dot = (a * c + b * d) * sign / (xLength * yLength);
    return math.atan2(-dot, cross);
  }

  // This transform applied after [other].
  _Affine2 multiply(_Affine2 other) => _Affine2()
    ..a = a * other.a + c * other.b
    ..b = b * other.a + d * other.b
    ..c = a * other.c + c * other.d
    ..d = b * other.c + d * other.d
    ..tx = a * other.tx + c * other.ty + tx
    ..ty = b * other.tx + d * other.ty + ty;

  _Affine2 inverse() {
    final det = _determinant;
    if (det == 0) return _Affine2();
    final inverse = _Affine2()
      ..a = d / det
      ..b = -b / det
      ..c = -c / det
      ..d = a / det;
    inverse
      ..tx = -(inverse.a * tx + inverse.c * ty)
      ..ty = -(inverse.b * tx + inverse.d * ty);
    return inverse;
  }

  void writeTo(Matrix4 m) => m.setValues(
    a,
    b,
    0,
    0, //
    c,
    d,
    0,
    0, //
    0,
    0,
    1,
    0, //
    tx,
    ty,
    0,
    1,
  );
}
