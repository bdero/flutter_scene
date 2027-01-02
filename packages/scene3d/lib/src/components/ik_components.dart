import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/components/pose_modifier_component.dart';
import 'package:scene3d/src/math_extensions.dart';
import 'package:scene3d/src/node.dart';

/// Bends an arm or a leg so its end reaches a point.
///
/// Runs on the pose the animations left, every frame, and solves the two
/// bones exactly. A point too far away is reached for with a straight limb.
///
/// ```dart
/// final grip = TwoBoneIkComponent(hero.getChildByName('LeftHand')!)
///   ..targetNode = doorHandle;
/// hero.addComponent(grip);
/// ```
///
/// The bones must not be scaled unevenly.
/// {@category Animation}
class TwoBoneIkComponent extends PoseModifierComponent {
  /// Reaches with [tip], a hand or a foot.
  ///
  /// The joint that bends is [middle], the tip's parent unless given, and
  /// the one the limb hangs from is [upper], the parent of that. Name them
  /// for a rig with extra bones in between, such as a forearm twist.
  TwoBoneIkComponent(
    this.tip, {
    Node? middle,
    Node? upper,
    this.target,
    this.targetNode,
    this.pole,
    this.matchRotation = false,
    super.weight,
    super.order,
  }) : _middle = middle,
       _upper = upper;

  /// The end of the limb.
  final Node tip;

  final Node? _middle;
  final Node? _upper;

  /// The joint that bends, an elbow or a knee.
  Node? get middle => _middle ?? tip.parent;

  /// The joint the limb hangs from, a shoulder or a hip.
  Node? get upper => _upper ?? middle?.parent;

  /// Where to reach, in world space. Null, with no [targetNode], leaves the
  /// limb as animated.
  Vector3? target;

  /// A node to reach for in place of [target].
  Node? targetNode;

  /// A point in world space the joint bends toward, such as one in front of
  /// a knee. Null bends it the way it is bent in the animation.
  Vector3? pole;

  /// Whether the tip turns as [targetNode] is turned, to hold something.
  /// Otherwise it keeps the turn the animation gave it, so a foot stays
  /// flat while its leg bends.
  bool matchRotation;

  /// How far the tip is from the target after the last solve, in world
  /// units. Above zero when the target is out of reach or [weight] is less
  /// than one.
  double get miss => _miss;
  double _miss = 0;

  @override
  void modifyPose(double deltaSeconds) {
    final middle = this.middle;
    final upper = this.upper;
    final targetNode = this.targetNode;
    final goal = targetNode?.globalTransform.getTranslation() ?? target;
    if (middle == null || upper == null || goal == null) return;

    final a = upper.globalTransform.getTranslation();
    final b = middle.globalTransform.getTranslation();
    final c = tip.globalTransform.getTranslation();
    final first = a.distanceTo(b);
    final second = b.distanceTo(c);
    if (first < 1e-9 || second < 1e-9) return;
    // The weight moves the goal and not the angles, so the tip travels in a
    // straight line as it comes in and a half weight lands halfway.
    final aim = c.lerp(goal, clampDouble(weight, 0, 1));

    final out = aim - a;
    final wanted = out.length;
    final direction = wanted < 1e-9 ? (c - a).normalized() : out / wanted;
    final reach = clampDouble(
      wanted,
      math.max((first - second).abs(), (first + second) * 1e-4),
      first + second,
    );

    // The side the joint bends to, square to the way out.
    var side = pole == null
        ? _bendSide(a, b, c, direction)
        : _square(pole! - a, direction);
    if (side.length2 < 1e-12) side = _bendSide(a, b, c, direction);
    if (side.length2 < 1e-12) side = _anySquare(direction);
    side.normalize();

    // The law of cosines, for the corner at the upper joint.
    final along =
        (first * first + reach * reach - second * second) / (2 * reach);
    final across = math.sqrt(math.max(0, first * first - along * along));
    final bent = a + direction * along + side * across;
    final end = a + direction * reach;

    final tipBefore = middle.globalTransform.clone();
    _swing(upper, b - a, bent - a);
    final now = middle.globalTransform.getTranslation();
    _swing(middle, tip.globalTransform.getTranslation() - now, end - now);

    if (matchRotation && targetNode != null) {
      final inTip = tip.parent!.globalTransform.clone()..invert();
      final turned = Quaternion.fromRotation(
        _rotationOf(inTip * targetNode.globalTransform as Matrix4),
      );
      turn(tip, tip.rotation.slerp(turned, clampDouble(weight, 0, 1)));
    } else {
      // Undo what the limb's turning did to the tip.
      final undo = middle.globalTransform.clone()..invert();
      undo.multiply(tipBefore);
      if (identical(tip.parent, middle)) {
        turn(tip, Quaternion.fromRotation(_rotationOf(undo)) * tip.rotation);
      }
    }
    _miss = tip.globalTransform.getTranslation().distanceTo(goal);
  }

  // Turns [joint] so the world direction [from] comes to lie along [to],
  // the shortest way, which adds no twist.
  void _swing(Node joint, Vector3 from, Vector3 to) {
    final parent = joint.parent;
    if (parent != null) {
      final inParent = parent.globalTransform.clone()..invert();
      from = inParent.rotated3(from);
      to = inParent.rotated3(to);
    }
    turn(joint, _between(from, to) * joint.rotation);
  }

  @override
  Map<String, Object?> describeModifier() => {
    ...super.describeModifier(),
    'tip': tip.name,
    'miss': _miss,
  };
}

/// Turns a bone, usually the head, to look at a point.
///
/// The bone turns from where the animations have it, by no more than
/// [yawLimit] and [pitchLimit]. Give the neck or the chest one too, with a
/// small [weight] and a lower [order], to spread a long look over them.
///
/// ```dart
/// hero.addComponent(
///   LookAtComponent(hero.getChildByName('Head')!, smoothing: 0.15)
///     ..targetNode = visitor,
/// );
/// ```
/// {@category Animation}
class LookAtComponent extends PoseModifierComponent {
  /// Turns [bone] toward [target] or [targetNode].
  LookAtComponent(
    this.bone, {
    this.target,
    this.targetNode,
    Vector3? forward,
    Vector3? up,
    this.yawLimit = math.pi * 0.4,
    this.pitchLimit = math.pi * 0.25,
    this.smoothing = 0,
    super.weight,
    super.order,
  }) : forward = (forward ?? Vector3(0, 0, 1)).normalized(),
       up = (up ?? Vector3(0, 1, 0)).normalized();

  /// Turns [bone], which faces the way [model] does, toward a target.
  ///
  /// Reads which of the bone's own axes that is from the pose the model is
  /// in now, so make it before anything plays. This is the one to use for an
  /// imported character, whose bones are turned however the rig was built.
  factory LookAtComponent.facing(
    Node bone,
    Node model, {
    Vector3? target,
    Node? targetNode,
    double yawLimit = math.pi * 0.4,
    double pitchLimit = math.pi * 0.25,
    double smoothing = 0,
    double weight = 1,
    int order = 0,
  }) {
    final toBone = bone.globalTransform.clone()..invert();
    final world = model.globalTransform;
    Vector3 inBone(Vector3 axis) => toBone.rotated3(world.rotated3(axis));
    return LookAtComponent(
      bone,
      target: target,
      targetNode: targetNode,
      forward: inBone(Vector3(0, 0, 1)),
      up: inBone(Vector3(0, 1, 0)),
      yawLimit: yawLimit,
      pitchLimit: pitchLimit,
      smoothing: smoothing,
      weight: weight,
      order: order,
    );
  }

  /// What turns.
  final Node bone;

  /// Where to look, in world space. Null, with no [targetNode], eases back
  /// to the animated pose.
  Vector3? target;

  /// A node to look at in place of [target].
  Node? targetNode;

  /// The way the bone faces, in its own space. `+Z` unless given, which is
  /// the front of an imported model whose bones are not turned.
  final Vector3 forward;

  /// The way up, in the bone's own space. `+Y` unless given.
  final Vector3 up;

  /// The most it turns left or right, in radians.
  double yawLimit;

  /// The most it turns up or down, in radians.
  double pitchLimit;

  /// The seconds most of a turn takes, or 0 to turn at once.
  double smoothing;

  double _yaw = 0;
  double _pitch = 0;

  bool _turning = false;

  // A view that draws only when something changes keeps drawing until the
  // head has got there.
  @override
  bool get requiresContinuousTick => enabled && weight > 0 && _turning;

  /// The turn to the side of the last solve, in radians, before [weight].
  double get yaw => _yaw;

  /// The turn upward of the last solve, in radians, before [weight].
  double get pitch => _pitch;

  @override
  void modifyPose(double deltaSeconds) {
    final goal = targetNode?.globalTransform.getTranslation() ?? target;
    final side = up.cross(forward)..normalize();
    final top = forward.cross(side);
    var yaw = 0.0;
    var pitch = 0.0;
    if (goal != null) {
      // Measured in the animated bone's own frame, so the limits follow it.
      final inBone = bone.globalTransform.clone()..invert();
      final to = inBone.transformed3(goal);
      final ahead = to.dot(forward);
      final across = to.dot(side);
      yaw = math.atan2(across, ahead);
      pitch = math.atan2(
        to.dot(top),
        math.sqrt(ahead * ahead + across * across),
      );
      yaw = clampDouble(yaw, -yawLimit, yawLimit);
      pitch = clampDouble(pitch, -pitchLimit, pitchLimit);
    }
    final step = smoothing <= 0
        ? 1.0
        : smoothingWeight(deltaSeconds, rate: 1 / smoothing);
    _yaw += (yaw - _yaw) * step;
    _pitch += (pitch - _pitch) * step;
    _turning = (yaw - _yaw).abs() + (pitch - _pitch).abs() > 1e-4;
    final share = clampDouble(weight, 0, 1);
    turn(
      bone,
      bone.rotation *
          Quaternion.axisAngle(top, _yaw * share) *
          Quaternion.axisAngle(side, -_pitch * share),
    );
  }

  @override
  Map<String, Object?> describeModifier() => {
    ...super.describeModifier(),
    'bone': bone.name,
    'yaw': _yaw,
    'pitch': _pitch,
  };
}

// The part of [v] square to the unit [axis].
Vector3 _square(Vector3 v, Vector3 axis) => v - axis * v.dot(axis);

// The way the joint [b] sticks out of the line from [a] to [c], carried over
// to a limb that points along [direction].
Vector3 _bendSide(Vector3 a, Vector3 b, Vector3 c, Vector3 direction) {
  final line = (c - a)..normalize();
  final out = _square(b - a, line);
  // Within a thousandth of straight, the direction is rounding.
  if (out.length2 < (b - a).length2 * 1e-6) return Vector3.zero();
  return _between(line, direction).asRotationMatrix().transformed(out);
}

Vector3 _anySquare(Vector3 direction) {
  final ahead = _square(Vector3(0, 0, 1), direction);
  return ahead.length2 > 0.01 ? ahead : _square(Vector3(0, 1, 0), direction);
}

// The shortest turn from [from] to [to], lengths aside.
Quaternion _between(Vector3 from, Vector3 to) {
  final a = from.normalized();
  final b = to.normalized();
  final cosine = a.dot(b);
  if (cosine < -0.999999) {
    final square = _square(
      a.x.abs() < 0.9 ? Vector3(1, 0, 0) : Vector3(0, 1, 0),
      a,
    )..normalize();
    return Quaternion(square.x, square.y, square.z, 0);
  }
  final axis = a.cross(b);
  return Quaternion(axis.x, axis.y, axis.z, 1 + cosine)..normalize();
}

// The rotation in [matrix], which may scale evenly.
Matrix3 _rotationOf(Matrix4 matrix) {
  final rotation = matrix.getRotation();
  for (var i = 0; i < 3; i++) {
    rotation.setColumn(i, rotation.getColumn(i)..normalize());
  }
  return rotation;
}
