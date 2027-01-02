/// Animation playback for `flutter_scene`.
///
/// Imported scenes and glTF files carry [Animation] objects
/// describing keyframed translation, rotation, and scale changes for
/// individual nodes, plus other node properties addressed by path
/// (visibility, lights, material factors). Instantiate one for playback by calling
/// [Node.createAnimationClip], which returns an [AnimationClip] bound to
/// the target subtree.
///
/// An internal [AnimationPlayer] on each animated node blends concurrent
/// clips by their [AnimationClip.weight], each property of each node on its
/// own. [AnimationClip.crossFadeTo] hands the blend from one clip to
/// another, [AnimationClip.layer] stacks clips, [AnimationClip.additive]
/// plays one on top of the rest, and [AnimationClip.mask] limits one to
/// some of the nodes. Every blend goes through the same [PoseChannel]s,
/// which start each frame from a stored rest pose.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/components/directional_light_component.dart';
import 'package:scene3d/src/components/point_light_component.dart';
import 'package:scene3d/src/components/spot_light_component.dart';
import 'package:scene3d/src/material/physically_based_material.dart';
import 'package:scene3d/src/material/unlit_material.dart';
import 'package:scene3d/src/mesh.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/skin.dart';
import 'package:scene3d/src/math_extensions.dart';
import 'package:scene/scene.dart' show AnimationInterpolation;
import 'package:vector_math/vector_math.dart';

part 'animation/animated_path.dart';
part 'animation/animation.dart';
part 'animation/animation_clip.dart';
part 'animation/animation_curves.dart';
part 'animation/animation_player.dart';
part 'animation/animation_resolver.dart';
part 'animation/animation_retargeter.dart';
part 'animation/animation_transform.dart';
part 'animation/humanoid_bone.dart';
part 'animation/humanoid_mapper.dart';
part 'animation/pose.dart';
part 'animation/pose_modifier.dart';
part 'animation/property_resolver.dart';
part 'animation/property_track.dart';
part 'animation/retarget_rig.dart';
