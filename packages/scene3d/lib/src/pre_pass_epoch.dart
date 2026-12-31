import 'package:scene_core/src/base/foundation.dart';

/// Changes the scene pre-pass cannot pin to one node.
///
/// The pre-pass skips a subtree that settled on an earlier frame and that no
/// node setter has touched since (see `Node.scenePrePass`). A few inputs of a
/// render item live on objects shared between nodes, a `MeshPrimitive`'s
/// geometry, material and flags, or a watched geometry's bounds, so they
/// cannot mark one node. Changing one of them bumps [value] instead, and the
/// next walk (and the rest of the current one) visits every node.
@internal
abstract final class PrePassEpoch {
  /// Incremented by every change that must reach all settled subtrees.
  static int value = 0;

  /// Whether the walk in progress may skip settled subtrees. Set by the walk
  /// root, cleared by [bump] so a change made during the walk reaches the
  /// nodes after it in the same frame, the way the full walk does.
  static bool skipping = false;

  /// Records a change that settled subtrees must see.
  static void bump() {
    value++;
    skipping = false;
  }
}

/// Marks a material whose `drawsNothing` can change while it stays assigned,
/// without any setter on its mesh or node (a resource finishing loading, an
/// intensity reaching zero). The pre-pass re-reads its items every frame
/// instead of skipping their node. Every non-constant override of
/// `drawsNothing` must implement this.
@internal
abstract interface class VaryingDrawsNothing {}
