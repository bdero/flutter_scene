import 'package:flutter/rendering.dart';

/// Whether any part of [box] can be on screen.
///
/// False for a box that is detached or empty, under an offstage ancestor, or
/// laid out entirely outside the view or outside any viewport around it (a
/// list item kept alive past the visible edge, say). The test is a rectangle
/// per enclosing viewport, so asking once a frame is cheap. It does not see
/// through opacity or siblings painted on top.
bool renderBoxIsOnScreen(RenderBox box) {
  if (!box.attached || !box.hasSize || box.size.isEmpty) return false;
  var visible = MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
  var ancestor = box.parent;
  while (ancestor != null) {
    if (ancestor is RenderOffstage && ancestor.offstage) return false;
    final clip = _clipOf(ancestor);
    if (clip != null) {
      visible = visible.intersect(clip);
      if (visible.isEmpty) return false;
    }
    ancestor = ancestor.parent;
  }
  return true;
}

// The screen rectangle [ancestor] confines its descendants to, or null when
// it confines nothing.
Rect? _clipOf(RenderObject ancestor) {
  if (ancestor is RenderView) return Offset.zero & ancestor.size;
  if (ancestor is! RenderAbstractViewport) return null;
  final RenderObject viewport = ancestor;
  if (viewport is! RenderBox || !viewport.hasSize) return null;
  return MatrixUtils.transformRect(
    viewport.getTransformTo(null),
    Offset.zero & viewport.size,
  );
}
