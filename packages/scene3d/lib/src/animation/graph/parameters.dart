/// The values game code sets on an animation graph, and the conditions its
/// transitions test.
library;

import 'package:scene_core/src/base/foundation.dart';

/// A value an animation graph reads, made by `AnimationGraph.number`,
/// `boolean` or `trigger`.
///
/// The object is the handle. Keep it and set it, since a name is only for
/// reading the graph back while debugging.
/// {@category Animation}
sealed class AnimationParameter {
  AnimationParameter._(this.name);

  /// What a description of the graph calls this parameter.
  final String name;

  /// What a description of the graph shows for this parameter.
  @internal
  Object get shown;
}

/// A number an animation graph reads, such as a speed.
/// {@category Animation}
final class AnimationNumber extends AnimationParameter {
  /// Made by `AnimationGraph.number`.
  @internal
  AnimationNumber(super.name, this.value) : super._();

  /// The current value.
  double value;

  @override
  double get shown => value;

  AnimationCondition _compare(String op, num to, bool Function() holds) =>
      AnimationCondition.when('$name $op $to', holds);

  /// Holds while the value is over [other].
  AnimationCondition operator >(num other) =>
      _compare('>', other, () => value > other);

  /// Holds while the value is under [other].
  AnimationCondition operator <(num other) =>
      _compare('<', other, () => value < other);

  /// Holds while the value is [other] or more.
  AnimationCondition operator >=(num other) =>
      _compare('>=', other, () => value >= other);

  /// Holds while the value is [other] or less.
  AnimationCondition operator <=(num other) =>
      _compare('<=', other, () => value <= other);

  /// Holds while the value is exactly [other], for a number that counts
  /// something.
  AnimationCondition equals(num other) =>
      _compare('==', other, () => value == other);

  /// Holds while the value is anything but [other].
  AnimationCondition notEquals(num other) =>
      _compare('!=', other, () => value != other);
}

/// A yes or no an animation graph reads, such as whether a character stands
/// on the ground.
/// {@category Animation}
final class AnimationBoolean extends AnimationParameter {
  /// Made by `AnimationGraph.boolean`.
  @internal
  AnimationBoolean(super.name, this.value) : super._();

  /// The current value.
  bool value;

  @override
  bool get shown => value;

  /// Holds while the value is true.
  AnimationCondition get isTrue => AnimationCondition.when(name, () => value);

  /// Holds while the value is false.
  AnimationCondition get isFalse =>
      AnimationCondition.when('not $name', () => !value);
}

/// Something that happens once, such as a jump or a hit.
///
/// The first thing that waits for a fired trigger takes it, and a trigger
/// nothing takes is gone at the end of the update. So a jump pressed while
/// no state can jump does not go off seconds later.
/// {@category Animation}
final class AnimationTrigger extends AnimationParameter {
  /// Made by `AnimationGraph.trigger`.
  @internal
  AnimationTrigger(super.name) : super._();

  bool _fired = false;
  double _left = 0;

  /// Fires the trigger for the next update to take.
  ///
  /// With [hold] it waits that many seconds for something to take it, which
  /// forgives a button pressed a moment early.
  void fire({double hold = 0}) {
    _fired = true;
    _left = hold;
  }

  /// Whether the trigger has fired and nothing has taken it.
  bool get isFired => _fired;

  @override
  bool get shown => _fired;

  /// Holds when the trigger has fired. The transition that goes takes it.
  AnimationCondition get fired =>
      AnimationCondition._('$name fired', (_) => _fired, trigger: this);

  /// Takes the trigger, returning whether it had fired.
  @internal
  bool take() {
    final fired = _fired;
    _fired = false;
    return fired;
  }

  /// Ends an update that took [deltaSeconds].
  @internal
  void endUpdate(double deltaSeconds) {
    _left -= deltaSeconds;
    if (_left <= 0) _fired = false;
  }
}

/// How far a state has played, as an [AnimationCondition] reads it.
@internal
class AnimationStateProgress {
  /// Times through the state's animation since it was entered, as of the
  /// update before the last one.
  double before = 0;

  /// Times through the state's animation since it was entered. One is once
  /// through, and a loop counts on.
  double passes = 0;
}

/// Something that must hold for a transition to be taken.
///
/// Parameters make most of them, as `speed > 0.5`, `grounded.isFalse` or
/// `jump.fired`. The rest look at how far the current state has played.
/// {@category Animation}
final class AnimationCondition {
  AnimationCondition._(this.label, this._test, {this.trigger});

  /// Holds while [test] returns true. [label] is how a description of the
  /// graph names the condition.
  AnimationCondition.when(String label, bool Function() test)
    : this._(label, (_) => test());

  /// Holds once the state has played [passes] times through, 0.8 being most
  /// of the way and 2 twice. It goes on holding after that.
  AnimationCondition.after(double passes)
    : this._('after $passes', (progress) => progress.passes >= passes);

  /// Holds on the update the state's animation passes [phase] of its
  /// length, from 0 to 1, on every loop. Leaves a loop at a chosen pose,
  /// such as a foot coming down.
  AnimationCondition.atPhase(double phase)
    : this._(
        'at phase $phase',
        (progress) =>
            (progress.passes - phase).floor() >
            (progress.before - phase).floor(),
      );

  /// Holds once the state has played through once.
  static final AnimationCondition finished = AnimationCondition._(
    'finished',
    (progress) => progress.passes >= 1,
  );

  /// Tests the progress itself.
  @internal
  AnimationCondition.progress(
    String label,
    bool Function(AnimationStateProgress progress) test,
  ) : this._(label, test);

  /// How a description of the graph names this condition.
  final String label;

  final bool Function(AnimationStateProgress progress) _test;

  /// The trigger a transition takes when it goes, if any.
  @internal
  final AnimationTrigger? trigger;

  /// Whether the condition holds.
  @internal
  bool holds(AnimationStateProgress progress) => _test(progress);

  @override
  String toString() => label;
}
