/// Animation playback for `flutter_scene`.
///
/// Imported scenes and glTF files carry [Animation] objects
/// describing keyframed translation, rotation, and scale changes for
/// individual nodes, plus other node properties addressed by path
/// (visibility, lights, material factors). Instantiate one for playback by calling
/// [Node.createAnimationClip], which returns an [AnimationClip] bound to
/// the target subtree.
///
/// An internal [AnimationPlayer] on each animated node blends multiple
/// concurrent clips by their [AnimationClip.weight]. Clips that drive the
/// same property of the same node have their weights normalized when the
/// sum exceeds `1`; clips on different properties play independently.
/// [AnimationClip.mask] limits a clip to a subset of named nodes so a
/// procedural pose and a clip can drive different bones.
/// Each frame [AnimationPlayer.update] recomputes node transforms from a
/// stored bind pose.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_3d/src/components/directional_light_component.dart';
import 'package:scene_3d/src/components/point_light_component.dart';
import 'package:scene_3d/src/components/spot_light_component.dart';
import 'package:scene_3d/src/material/physically_based_material.dart';
import 'package:scene_3d/src/material/unlit_material.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/math_extensions.dart';
import 'package:scene/scene.dart' show AnimationInterpolation;
import 'package:vector_math/vector_math.dart';

part 'animation/animated_path.dart';
part 'animation/animation.dart';
part 'animation/animation_clip.dart';
part 'animation/animation_curves.dart';
part 'animation/animation_player.dart';
part 'animation/animation_resolver.dart';
part 'animation/animation_transform.dart';
part 'animation/property_resolver.dart';
part 'animation/property_track.dart';
