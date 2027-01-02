/// A sequence compiled for playback: what a director evaluates at a time.
library;

import 'package:scene/scene.dart'
    show SequenceBlockLoop, SequenceMarkerKind, SequenceSkipPolicy;
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/components/animation_state_machine_component.dart'
    show MachineConditionRuntime;
import 'package:scene3d/src/node.dart';

/// A component a sequence can place on its timeline.
///
/// A sequence block of the `component` kind names a component on its role's
/// node. While the playhead is inside the block the director calls
/// [evaluateSequenceTime] every tick, in place of the component running on
/// its own clock. This is how a hand-written shot or set piece joins a
/// sequence.
///
/// What the component shows must follow from the time alone, so the sequence
/// can be sought, played backward and captured frame by frame.
/// {@category Animation}
abstract interface class SequenceTimeDriven {
  /// Poses this component as it is [seconds] into its part, contributing by
  /// [weight], from 0 to 1.
  void evaluateSequenceTime(double seconds, double weight);
}

/// A timeline ready to play on a `SequenceDirectorComponent`.
///
/// Built from a `SequenceResource` when a scene document is loaded. Times
/// are in seconds.
/// {@category Animation}
class Sequence {
  /// Creates a compiled sequence. Scene documents build these, see
  /// `SequenceDirectorComponent`.
  Sequence({
    required this.name,
    required this.duration,
    this.framesPerSecond = 60,
    List<SequenceActor>? actors,
    Map<String, Animation>? curves,
    List<SequenceLane>? lanes,
    List<SequencePoint>? points,
    this.numberParameters = const {},
    this.boolParameters = const {},
    this.triggerParameters = const {},
    this.componentResolver,
  }) : actors = actors ?? [],
       curves = curves ?? {},
       lanes = lanes ?? [],
       points = points ?? [] {
    this.points.sort((a, b) => a.time.compareTo(b.time));
  }

  /// The sequence's name, which `SequenceDirectorComponent.play` takes.
  final String name;

  /// The length in seconds.
  final double duration;

  /// The frames in a second of the grid the sequence was authored on.
  final double framesPerSecond;

  /// The roles, each with the node it is bound to unless told otherwise.
  @internal
  final List<SequenceActor> actors;

  /// The names of the sequence's roles.
  List<String> get roles => [for (final actor in actors) actor.name];

  /// The sequence's own keys, one animation for each role that has any.
  @internal
  final Map<String, Animation> curves;

  /// The block tracks.
  @internal
  final List<SequenceLane> lanes;

  /// The markers, in order of time.
  @internal
  final List<SequencePoint> points;

  /// The number parameters branch conditions test, with their defaults.
  @internal
  final Map<String, double> numberParameters;

  /// The bool parameters, with their defaults.
  @internal
  final Map<String, bool> boolParameters;

  /// The trigger parameters.
  @internal
  final Set<String> triggerParameters;

  /// Finds the component of a document type on a node, for `component`
  /// blocks.
  @internal
  final SequenceTimeDriven? Function(Node node, String type)? componentResolver;
}

/// A role of a [Sequence] and the node it plays on by default.
@internal
class SequenceActor {
  /// Declares an actor.
  SequenceActor(this.name, {this.node}) : isDirector = false;

  /// The director that plays the sequence, for what belongs to no node.
  SequenceActor.director()
    : name = directorName,
      node = null,
      isDirector = true;

  /// The name of the [SequenceActor.director] role.
  static const String directorName = 'the director';

  /// Whether the role is always the director's own node.
  final bool isDirector;

  /// The role's name.
  final String name;

  /// The node bound in the document, or null when the role is bound at
  /// play time.
  final Node? node;
}

/// What the spans of a [SequenceLane] place.
@internal
enum SequenceLaneKind {
  /// An animation on the actor's node.
  clip,

  /// Another sequence.
  sequence,

  /// The actor's camera, as the view.
  camera,

  /// A [SequenceTimeDriven] component on the actor's node.
  component,

  /// Something this build plays no part of, such as sound or footage.
  other,
}

/// One block track of a [Sequence].
@internal
class SequenceLane {
  /// Creates a lane.
  SequenceLane({required this.role, required this.kind, required this.spans});

  /// The role the lane drives.
  final String role;

  /// What its spans place.
  final SequenceLaneKind kind;

  /// The spans, in order of start.
  final List<SequenceSpan> spans;
}

/// One block of a [SequenceLane], in seconds.
@internal
class SequenceSpan {
  /// Creates a span.
  SequenceSpan({
    required this.id,
    required this.start,
    required this.duration,
    this.sourceOffset = 0,
    this.timeScale = 1,
    this.remap,
    this.loop = SequenceBlockLoop.once,
    this.weight = 1,
    this.weightCurve,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.animation,
    this.sequence,
    this.component,
  });

  /// The block's id.
  final String id;

  /// When the span begins.
  final double start;

  /// How long it lasts.
  final double duration;

  /// When the span ends.
  double get end => start + duration;

  /// How far into the source the span begins.
  final double sourceOffset;

  /// How fast the source plays.
  final double timeScale;

  /// Source time against the span's local time, replacing [sourceOffset]
  /// and [timeScale].
  final ScalarCurve? remap;

  /// What happens past the source's end.
  final SequenceBlockLoop loop;

  /// How much the span contributes.
  final double weight;

  /// The weight against the span's local time, replacing [weight].
  final ScalarCurve? weightCurve;

  /// Seconds the weight rises over at the start.
  final double fadeIn;

  /// Seconds the weight falls over at the end.
  final double fadeOut;

  /// The animation a clip span plays.
  final Animation? animation;

  /// The sequence a sequence span plays.
  final Sequence? sequence;

  /// The document type of the component a component span drives.
  final String? component;

  /// The weight [local] seconds into the span, with the fades applied.
  double weightAt(double local) {
    var result = weightCurve?.evaluate(local, weight) ?? weight;
    if (fadeIn > 0 && local < fadeIn) result *= local / fadeIn;
    final left = duration - local;
    if (fadeOut > 0 && left < fadeOut) result *= left / fadeOut;
    return result < 0 ? 0 : (result > 1 ? 1 : result);
  }

  /// The source time [local] seconds into the span against a source
  /// [length] seconds long, or null when the source has run out and the
  /// span contributes nothing.
  double? sourceTimeAt(double local, double length) {
    final raw = remap?.evaluate(local) ?? sourceOffset + local * timeScale;
    if (length <= 0) return 0;
    switch (loop) {
      case SequenceBlockLoop.once:
        return raw < 0 || raw > length ? null : raw;
      case SequenceBlockLoop.hold:
        return raw < 0 ? 0 : (raw > length ? length : raw);
      case SequenceBlockLoop.loop:
        final wrapped = raw % length;
        // The end of a pass shows the source's last pose, not its first.
        return wrapped == 0 && raw > 0 ? length : wrapped;
      case SequenceBlockLoop.pingPong:
        final wrapped = raw % (2 * length);
        return wrapped <= length ? wrapped : 2 * length - wrapped;
    }
  }
}

/// A marker of a [Sequence].
@internal
class SequencePoint {
  /// Creates a point.
  SequencePoint({
    required this.name,
    required this.time,
    this.kind = SequenceMarkerKind.event,
    this.payload,
    this.target,
    this.conditions = const [],
    this.skip = SequenceSkipPolicy.fireAll,
  });

  /// The marker's name.
  final String name;

  /// When it sits.
  final double time;

  /// What it does.
  final SequenceMarkerKind kind;

  /// Text handed to listeners.
  final String? payload;

  /// The marker a branch jumps to.
  final String? target;

  /// What must hold for a branch to be taken.
  final List<MachineConditionRuntime> conditions;

  /// Whether an event fires when jumped over.
  final SequenceSkipPolicy skip;
}
