import 'package:flutter/widgets.dart' as flutter;
import 'package:scene3d/scene.dart' show SequenceClock;

/// Moves a sequence by how far a scroll view has scrolled.
///
/// ```dart
/// final clock = ScrollSequenceClock(scrollController);
/// scene.root.addComponent(
///   SequenceDirectorComponent(
///     sequences: [tour],
///     autoplay: 'tour',
///     clock: clock,
///     clockSmoothing: 0.1,
///   ),
/// );
/// ```
///
/// Call [dispose] with the controller.
/// {@category Animation}
class ScrollSequenceClock extends SequenceClock {
  /// Follows [controller] from the scroll offset [start] to [end], or from
  /// one end of its content to the other.
  ScrollSequenceClock(this.controller, {this.start, this.end}) {
    controller.addListener(notifyListeners);
  }

  /// The controller of the scroll view followed.
  final flutter.ScrollController controller;

  /// The offset the sequence starts at, or null for the start of the
  /// content.
  final double? start;

  /// The offset the sequence ends at, or null for the end of the content.
  final double? end;

  @override
  double get progress {
    if (!controller.hasClients) return 0;
    final position = controller.positions.first;
    if (!position.hasPixels || !position.hasContentDimensions) return 0;
    final from = start ?? position.minScrollExtent;
    final to = end ?? position.maxScrollExtent;
    if (to <= from) return position.pixels > from ? 1 : 0;
    return ((position.pixels - from) / (to - from)).clamp(0.0, 1.0);
  }

  @override
  void dispose() {
    controller.removeListener(notifyListeners);
    super.dispose();
  }
}

/// Moves a sequence by a Flutter animation, such as an `AnimationController`
/// or a route's transition.
///
/// Call [dispose] with the animation.
/// {@category Animation}
class AnimationSequenceClock extends SequenceClock {
  /// Follows [animation], whose value should go from 0 to 1.
  AnimationSequenceClock(this.animation) {
    animation.addListener(notifyListeners);
  }

  /// The animation followed.
  final flutter.Animation<double> animation;

  @override
  double get progress => animation.value;

  @override
  void dispose() {
    animation.removeListener(notifyListeners);
    super.dispose();
  }
}
