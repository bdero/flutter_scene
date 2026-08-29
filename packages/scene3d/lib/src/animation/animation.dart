part of '../animation.dart';

/// The node-local property an animation channel can drive.
enum AnimationProperty {
  /// Animates [Node.localTransform]'s translation.
  translation,

  /// Animates [Node.localTransform]'s rotation.
  rotation,

  /// Animates [Node.localTransform]'s scale.
  scale,

  /// Animates the node's morph target weights (see [Node.setMorphWeights]).
  weights,

  /// Animates the property [BindKey.path] names (see [resolveAnimatedPath]).
  path,
}

/// Identifies a single animation target as a (node name, property) pair.
///
/// Channel resolution is name-based rather than reference-based so that
/// an [Animation] parsed from a model can be applied to any matching
/// subtree (including cloned subtrees).
class BindKey implements Comparable<BindKey> {
  /// Name of the [Node] this channel targets, matched via
  /// the bind root itself or [Node.getChildByName].
  final String nodeName;

  /// Which component of the node's transform this channel drives.
  final AnimationProperty property;

  /// The property an [AnimationProperty.path] channel drives, relative to
  /// the node.
  final String? path;

  /// Creates a key that targets [nodeName] / [property].
  BindKey({
    required this.nodeName,
    this.property = AnimationProperty.translation,
    this.path,
  }) : assert((property == AnimationProperty.path) == (path != null));

  @override
  int compareTo(BindKey other) {
    if (nodeName == other.nodeName &&
        property == other.property &&
        path == other.path) {
      return 0;
    }
    return -1;
  }
}

/// One keyframed track within an [Animation], pairing a [BindKey] target
/// with a [PropertyResolver] that produces values over time.
class AnimationChannel {
  /// The (node, property) target this channel writes to.
  final BindKey bindTarget;

  /// The keyframe interpolator that produces values for [bindTarget].
  final PropertyResolver resolver;

  /// Creates a channel that drives [bindTarget] with [resolver].
  AnimationChannel({required this.bindTarget, required this.resolver});
}

/// A named event marker on an animation's timeline, surfaced through
/// [AnimationClip.addEventListener] when the playback head crosses it.
/// {@category Animation}
class AnimationEventMarker {
  /// Creates an event marker.
  const AnimationEventMarker(this.t, this.name, {this.payload});

  /// Event time in seconds.
  final double t;

  /// The event name.
  final String name;

  /// An optional payload string.
  final String? payload;
}

/// A reusable description of an animation, parsed from a model or realized
/// from an animation clip resource.
///
/// An `Animation` is a named bundle of transform/morph [channels], arbitrary
/// [propertyTracks], and [events]. To play an animation, instantiate it as
/// an [AnimationClip] bound to a target subtree with
/// [Node.createAnimationClip].
/// {@category Animation}
class Animation {
  /// Display name of the animation, used by [Node.findAnimationByName].
  final String name;

  /// All transform and morph-weight channels in this animation.
  final List<AnimationChannel> channels;

  /// All arbitrary-property tracks in this animation.
  final List<PropertyTrack> propertyTracks;

  /// Named event markers, sorted by time.
  final List<AnimationEventMarker> events;

  final double _endTime;

  /// Creates an [Animation] with the given [name], [channels],
  /// [propertyTracks], and [events].
  ///
  /// [endTime] is [duration] when given, else the maximum end time across
  /// every channel and track.
  Animation({
    this.name = '',
    List<AnimationChannel>? channels,
    List<PropertyTrack>? propertyTracks,
    List<AnimationEventMarker>? events,
    double? duration,
  }) : channels = channels ?? [],
       propertyTracks = propertyTracks ?? [],
       events = events ?? [],
       _endTime =
           duration ??
           _computeEndTime(channels ?? const [], propertyTracks ?? const []);

  static double _computeEndTime(
    List<AnimationChannel> channels,
    List<PropertyTrack> propertyTracks,
  ) {
    var end = 0.0;
    for (final channel in channels) {
      end = max(channel.resolver.getEndTime(), end);
    }
    for (final track in propertyTracks) {
      end = max(track.evaluator.endTime, end);
    }
    return end;
  }

  /// The playback length in seconds (an authored duration, or the time of
  /// the last keyframe).
  ///
  /// [AnimationClip.advance] uses this to clamp playback time and
  /// implement looping.
  double get endTime => _endTime;
}
