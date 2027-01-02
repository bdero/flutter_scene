import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/animation.dart' as engine;
import 'package:vector_math/vector_math.dart';

/// A rig of one bone, which the slides below move along X.
(Node, Node) slideRig() {
  final bone = Node(name: 'bone');
  return (Node(name: 'rig')..add(bone), bone);
}

/// An animation sliding `bone` from [from] to [to] along X over [length]
/// seconds.
Animation slideClip(
  String name,
  double from,
  double to, {
  double length = 1,
  String bone = 'bone',
  List<AnimationEventMarker> events = const [],
}) => Animation(
  name: name,
  events: events,
  channels: [
    engine.AnimationChannel(
      bindTarget: engine.BindKey(nodeName: bone),
      resolver: engine.PropertyResolver.makeTranslationTimeline(
        [0, length],
        [Vector3(from, 0, 0), Vector3(to, 0, 0)],
      ),
    ),
  ],
);

/// An animation holding `bone` at [x] for [length] seconds.
Animation holdClip(
  String name,
  double x, {
  double length = 1,
  String bone = 'bone',
  List<AnimationEventMarker> events = const [],
}) => slideClip(name, x, x, length: length, bone: bone, events: events);
