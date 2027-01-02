import 'dart:async';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene/scene.dart' show LocalId;

import 'package:scene_3d/src/animation.dart';
import 'package:scene_3d/src/components/component.dart';

/// A timeline event fired by an [AnimationPlayerComponent] or an
/// `AnimationStateMachineComponent`, pairing the crossed marker with the
/// clip that carried it.
/// {@category Animation}
class AnimationPlayerEvent {
  /// Creates a player event.
  const AnimationPlayerEvent(this.clipName, this.marker, {this.weight = 1});

  /// The name of the clip whose marker fired.
  final String clipName;

  /// The crossed marker.
  final AnimationEventMarker marker;

  /// The clip's blend weight when the marker fired. Events are never dropped
  /// for a clip that is fading out, so a listener that wants only the
  /// dominant clip's events checks this.
  final double weight;
}

/// Plays animation clips on the owning node's subtree.
///
/// The component holds a set of named [Animation]s (realized from the
/// document's clip resources, or supplied in code), binds them to the
/// owning node when mounted, and exposes zero-ceremony playback:
/// [play] with an optional crossfade, [pause], [stop], [seek]. Playback
/// runs on the component tick, so it advances whether or not the subtree
/// is visible.
///
/// A player that has played nothing leaves its nodes alone, so code that
/// moves them, or another player, is not fought. Once a clip plays, the
/// player holds the nodes that clip drives until its weight is back at zero.
/// {@category Animation}
class AnimationPlayerComponent extends Component implements AnimationSource {
  /// Creates a player, optionally with code-supplied [animations].
  AnimationPlayerComponent({
    List<Animation> animations = const [],
    this.autoplay = '',
    this.speed = 1.0,
  }) : _animations = List.of(animations);

  final List<Animation> _animations;
  final Map<Animation, AnimationLoopBehavior> _loopBehaviors = {};

  /// The internal player driving the blend.
  final AnimationPlayer player = AnimationPlayer();

  /// The clip name to start playing on mount (empty for none). The only
  /// way a serialized scene starts animating on its own.
  String autoplay;

  /// Playback speed multiplier applied to the frame delta.
  double speed;

  /// The layer this player blends on when another animation source drives
  /// the same nodes. Sources on one layer share a property by weight, and a
  /// higher layer takes it over from those below.
  int layer = 0;

  /// Scales the weight of every clip, from 0 to 1. Ramping it down hands
  /// this player's nodes to the sources on the layers below.
  double weight = 1;

  @override
  AnimationPlayer get animationPlayer => player;

  @override
  int get animationLayer => layer;

  @override
  double get animationWeight => weight;

  /// Source clip resource ids, parallel to the realized animations. Written
  /// by the realizer so serialization and editors can track the references;
  /// empty for code-supplied animations.
  List<LocalId> sourceClipIds = [];

  /// The source bone map resource id, for serialization. Null without one.
  LocalId? sourceBoneMapId;

  Map<String, String>? _boneMap;

  /// A source-name to target-name map applied to every clip's track
  /// bindings (retargeting a clip authored against a differently named
  /// rig). Setting it rebinds mounted clips.
  Map<String, String>? get boneMap => _boneMap;
  set boneMap(Map<String, String>? value) {
    _boneMap = value == null ? null : Map.of(value);
    final map = _boneMap;
    player.nameMap = map == null ? null : (name) => map[name] ?? name;
    if (isAttached && isMounted) _bindClips();
  }

  /// Track targets that failed to resolve at the last bind, per clip name.
  /// Empty when everything bound. The editor surfaces these as binding
  /// diagnostics.
  final Map<String, List<String>> bindingDiagnostics = {};

  final Map<AnimationClip, double> _fadeTargets = {};
  double _fadeRate = 0;
  bool _wasDriving = false;

  final StreamController<AnimationPlayerEvent> _events =
      StreamController.broadcast();

  /// Timeline events from the playing clips, under the rules of
  /// [AnimationClip.addEventListener].
  ///
  /// The stream delivers after the update that crossed the marker and before
  /// the next one, so a listener may start or stop clips freely. Every
  /// playing clip reports, a fading one included, with its
  /// [AnimationPlayerEvent.weight].
  Stream<AnimationPlayerEvent> get events => _events.stream;

  /// The realized animations, by name.
  List<Animation> get animations => List.unmodifiable(_animations);

  /// Replaces the animation set (rebinding when mounted). [loopBehaviors]
  /// carries each clip's default loop mode; unlisted animations default to
  /// [AnimationLoopBehavior.loop].
  void setAnimations(
    List<Animation> animations, {
    Map<Animation, AnimationLoopBehavior> loopBehaviors = const {},
  }) {
    _animations
      ..clear()
      ..addAll(animations);
    _loopBehaviors
      ..clear()
      ..addAll(loopBehaviors);
    if (isAttached && isMounted) _bindClips();
  }

  /// The clip named [name], or null. Valid while mounted.
  AnimationClip? clip(String name) => player.getClipByName(name);

  /// The name of the clip currently playing at the highest weight, or null.
  String? get currentClip {
    String? best;
    var bestWeight = 0.0;
    for (final animation in _animations) {
      final clip = player.getClipByName(animation.name);
      if (clip == null || !clip.playing) continue;
      if (clip.weight > bestWeight) {
        best = animation.name;
        bestWeight = clip.weight;
      }
    }
    return best;
  }

  /// Whether any clip is playing.
  bool get playing {
    for (final animation in _animations) {
      if (player.getClipByName(animation.name)?.playing ?? false) return true;
    }
    return false;
  }

  // A view that draws only when something changes keeps drawing while a
  // clip plays or fades.
  @override
  bool get requiresContinuousTick =>
      enabled && (_fadeTargets.isNotEmpty || playing);

  /// Plays the clip named [name]. With a [fadeDuration], crossfades from
  /// whatever is playing (their weights ramp to zero and pause); without
  /// one, every other clip stops immediately.
  void play(String name, {double fadeDuration = 0}) {
    final target = player.getClipByName(name);
    if (target == null) {
      debugPrint('AnimationPlayerComponent: no clip named "$name"');
      return;
    }
    if (fadeDuration <= 0) {
      _fadeTargets.clear();
      for (final animation in _animations) {
        final clip = player.getClipByName(animation.name);
        if (clip == null || identical(clip, target)) continue;
        clip.pause();
        clip.weight = 0;
      }
      target.weight = 1;
      if (!target.playing) target.replay();
      return;
    }
    _fadeRate = 1 / fadeDuration;
    for (final animation in _animations) {
      final clip = player.getClipByName(animation.name);
      if (clip == null) continue;
      if (identical(clip, target)) {
        if (!clip.playing) {
          clip.seek(0);
          clip.play();
        }
        _fadeTargets[clip] = 1;
      } else if (clip.playing || clip.weight > 0) {
        _fadeTargets[clip] = 0;
      }
    }
  }

  /// Pauses every clip in place.
  void pause() {
    for (final animation in _animations) {
      player.getClipByName(animation.name)?.pause();
    }
  }

  /// Stops every clip and rewinds to the start.
  void stop() {
    _fadeTargets.clear();
    for (final animation in _animations) {
      player.getClipByName(animation.name)?.stop();
    }
  }

  /// Seeks the clip named [name] (or every clip when null) to [time]
  /// seconds. A clip that has not been played has no weight, so seeking it
  /// poses nothing until [play].
  void seek(double time, {String? name}) {
    for (final animation in _animations) {
      if (name != null && animation.name != name) continue;
      player.getClipByName(animation.name)?.seek(time);
    }
  }

  @override
  void onMount() {
    _bindClips();
    // In a scene the scene's resolver ticks this player, so it blends with
    // whatever else drives the same nodes.
    node.internalRenderScene?.ensureAnimationResolver().register(this);
    if (autoplay.isNotEmpty) play(autoplay);
  }

  @override
  void onUnmount() {
    player.resolver?.unregister(this);
  }

  void _bindClips() {
    bindingDiagnostics.clear();
    _fadeTargets.clear();
    // Start from a clean player, so clips dropped from the set stop playing
    // and nodes no longer animated stop being driven from a stale rest pose.
    player
      ..restoreRestPose()
      ..clear();
    final bindRoot = node;
    for (final animation in _animations) {
      final clip = player.createAnimationClip(animation, bindRoot);
      // Bound, not yet driving. [play] gives a clip its weight.
      clip.weight = 0;
      clip.loopBehavior =
          _loopBehaviors[animation] ?? AnimationLoopBehavior.loop;
      clip.addEventListener(
        (marker) => _events.add(
          AnimationPlayerEvent(animation.name, marker, weight: clip.weight),
        ),
      );
      if (clip.unresolvedTracks.isNotEmpty) {
        bindingDiagnostics[animation.name] = List.of(clip.unresolvedTracks);
        debugPrint(
          'AnimationPlayerComponent: clip "${animation.name}" has '
          '${clip.unresolvedTracks.length} unresolved track(s): '
          '${clip.unresolvedTracks.take(3).join('; ')}'
          '${clip.unresolvedTracks.length > 3 ? '; ...' : ''}',
        );
      }
    }
  }

  @override
  void update(double deltaSeconds) {
    if (player.isResolved) return;
    if (_step(deltaSeconds)) player.update(deltaSeconds * speed);
  }

  @override
  bool advanceAnimation(double deltaSeconds) {
    if (!enabled || !isMounted || !isLoaded) return false;
    if (!_step(deltaSeconds)) return false;
    player.evaluate(deltaSeconds * speed);
    return true;
  }

  // Runs the fades and reports whether the player has anything to pose.
  bool _step(double deltaSeconds) {
    if (_fadeTargets.isNotEmpty) {
      final step = deltaSeconds * _fadeRate;
      final done = <AnimationClip>[];
      for (final entry in _fadeTargets.entries) {
        final clip = entry.key;
        final target = entry.value;
        final next = target > clip.weight
            ? (clip.weight + step).clamp(0.0, target)
            : (clip.weight - step).clamp(target, 1.0);
        clip.weight = next;
        if (next == target) {
          if (target == 0) clip.pause();
          done.add(clip);
        }
      }
      done.forEach(_fadeTargets.remove);
    }
    // With no weight on any clip there is nothing to pose. The update after
    // the last weight leaves still runs, to put the nodes back at rest.
    var driving = _fadeTargets.isNotEmpty;
    for (final animation in _animations) {
      if (driving) break;
      driving = (player.getClipByName(animation.name)?.weight ?? 0) > 0;
    }
    final pose = driving || _wasDriving;
    _wasDriving = driving;
    return pose;
  }

  @override
  void onDetach() {
    _events.close();
  }
}
