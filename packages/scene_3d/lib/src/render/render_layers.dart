import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_3d/src/node.dart';

/// The default layer a [Node] occupies (bit 0).
///
/// A node's `layers` is a 32-bit bitmask; a render view renders the node
/// only when the node's layers intersect the view's layer mask. This lets a
/// view (a capture, a minimap, an editor overlay) include or exclude
/// specific nodes.
/// {@category Rendering}
const int kRenderLayerDefault = 1;

/// A layer mask that selects every layer (the default render-view mask).
/// {@category Rendering}
const int kRenderLayerAll = 0xFFFFFFFF;

/// Returns true when [node] or any ancestor lies in [excluded].
@internal
bool isNodeExcluded(Object? node, Set<Node> excluded) {
  Node? cursor = node is Node ? node : null;
  while (cursor != null) {
    if (excluded.contains(cursor)) return true;
    cursor = cursor.parent;
  }
  return false;
}
