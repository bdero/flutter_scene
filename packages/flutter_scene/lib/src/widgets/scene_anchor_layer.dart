import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show SingleChildRenderObjectWidget;
import 'package:flutter/widgets.dart' as widgets;
import 'package:vector_math/vector_math.dart' show Vector3;

import 'package:flutter_scene/src/flutter/geometry_conversions.dart';
import 'package:scene_core/src/base/geometry.dart' show Size2D;
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/scene.dart';
import 'package:scene3d/src/view/anchor_placement.dart';
import 'package:scene3d/src/view/view_placement.dart';

/// What a `SceneView` shares with the anchors among its children: the camera
/// of the frame being painted, and the layer that paints them.
class SceneAnchorRegistry {
  SceneAnchorRegistry(this.scene);

  Scene scene;

  /// The camera the frame was drawn with and the part of the view it drew
  /// into. Set by the scene's painter, which paints before the anchors do in
  /// the same pass, so an anchor is never a frame behind what it points at.
  Camera? camera;
  Rect area = Rect.zero;

  /// The view's size, or zero before its first layout.
  Size2D get viewSize => _viewSize.toSize2D();
  Size _viewSize = Size.zero;
  _RenderSceneAnchorLayer? _layer;
  final List<RenderSceneAnchor> _anchors = [];

  /// Places the anchors from [camera] over the whole of the layer, or hides
  /// them for null, where no scene paints in the same pass to set it.
  void place(Camera? camera) {
    this.camera = camera;
    area = Offset.zero & _viewSize;
    _layer?.markNeedsPaint();
  }
}

/// Gives the anchors below it a [registry] other than the enclosing view's,
/// for a layer laid over a scene and not inside it.
class SceneAnchorScope extends widgets.InheritedWidget {
  const SceneAnchorScope({
    super.key,
    required this.registry,
    required super.child,
  });

  final SceneAnchorRegistry registry;

  @override
  bool updateShouldNotify(SceneAnchorScope oldWidget) =>
      !identical(registry, oldWidget.registry);
}

/// Paints and hit tests the anchors below it, over the scene.
///
/// Scene widgets take no space and paint nothing, so an anchor among them is
/// laid out where it stands in the tree and drawn from here.
class SceneAnchorLayer extends SingleChildRenderObjectWidget {
  const SceneAnchorLayer({
    super.key,
    required this.registry,
    required super.child,
  });

  final SceneAnchorRegistry registry;

  @override
  RenderObject createRenderObject(widgets.BuildContext context) =>
      _RenderSceneAnchorLayer(registry);

  @override
  void updateRenderObject(
    widgets.BuildContext context,
    RenderObject renderObject,
  ) => (renderObject as _RenderSceneAnchorLayer).registry = registry;
}

class _RenderSceneAnchorLayer extends RenderProxyBox {
  _RenderSceneAnchorLayer(this._registry);

  SceneAnchorRegistry _registry;
  set registry(SceneAnchorRegistry value) {
    if (identical(value, _registry)) return;
    if (identical(_registry._layer, this)) _registry._layer = null;
    _registry = value;
    if (attached) value._layer = this;
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _registry._layer = this;
  }

  @override
  void detach() {
    if (identical(_registry._layer, this)) _registry._layer = null;
    super.detach();
  }

  @override
  void performLayout() {
    size = constraints.biggest.isFinite
        ? constraints.biggest
        : constraints.smallest;
    final viewSize = size;
    if (viewSize != _registry._viewSize) {
      _registry._viewSize = viewSize;
      // Anchors are laid out within the view, and their own constraints, those
      // of a scene widget, say nothing about it.
      invokeLayoutCallback<BoxConstraints>((_) {
        for (final anchor in _registry._anchors) {
          anchor.markNeedsLayout();
        }
      });
    }
    child?.layout(constraints.loosen());
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final anchors = _registry._anchors;
    if (anchors.isEmpty) return;
    for (final anchor in anchors) {
      anchor._place();
    }
    // The nearest on top.
    anchors.sort((a, b) => b._distance.compareTo(a._distance));
    for (final anchor in anchors) {
      if (anchor._placement.isVisible) context.paintChild(anchor, offset);
    }
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    for (final anchor in _registry._anchors.reversed) {
      if (anchor._hitTestContent(result, position)) {
        result.add(BoxHitTestEntry(this, position));
        return true;
      }
    }
    return false;
  }
}

/// Lays out an anchor's content, and holds where it is in the view.
class RenderSceneAnchor extends RenderBox
    with RenderObjectWithChildMixin<RenderBox> {
  RenderSceneAnchor({
    required SceneAnchorRegistry registry,
    required this.node,
    required this.offset,
    required this.normal,
    required this.occlude,
    required this.fadeStart,
    required this.fadeEnd,
    required Alignment alignment,
    required this.onChanged,
  }) : _registry = registry,
       _alignment = alignment;

  SceneAnchorRegistry _registry;
  set registry(SceneAnchorRegistry value) {
    if (identical(value, _registry)) return;
    if (attached) _registry._anchors.remove(this);
    _registry = value;
    if (attached) value._anchors.add(this);
    markNeedsLayout();
  }

  // What the placement is worked out from. It is read on every paint, and a
  // change to any of these repaints through markNeedsPaint.
  Node node;
  Vector3? offset;
  Vector3? normal;
  bool occlude;
  double? fadeStart;
  double? fadeEnd;

  Alignment _alignment;
  set alignment(Alignment value) {
    if (value == _alignment) return;
    _alignment = value;
    markNeedsPaint();
  }

  /// Hears after a frame in which the anchor came into or out of sight.
  void Function(bool placed, bool occluded) onChanged;

  ViewPlacement _placement = ViewPlacement.hidden;
  double _distance = 0.0;
  Offset _origin = Offset.zero;
  (bool, bool)? _reported;
  bool _reportScheduled = false;
  bool _semanticsScheduled = false;

  void _place() {
    final camera = _registry.camera;
    final area = _registry.area;
    if (camera == null || area.isEmpty || child == null) {
      _placement = ViewPlacement.hidden;
    } else {
      _placement = placeAnchor(
        camera: camera,
        viewSize: area.size.toSize2D(),
        node: node,
        offset: offset,
        normal: normal,
        fadeStart: fadeStart,
        fadeEnd: fadeEnd,
      );
    }
    final position = _placement.position;
    var occluded = false;
    if (position != null) {
      final origin =
          Offset(position.x, position.y) +
          area.topLeft -
          _alignment.alongSize(child!.size);
      if (origin != _origin) {
        _origin = origin;
        _scheduleSemantics();
      }
      final at = offset == null
          ? node.globalTransform.getTranslation()
          : node.globalTransform.transformed3(offset!);
      _distance = at.distanceTo(camera!.position);
      occluded =
          occlude &&
          isAnchorOccluded(
            scene: _registry.scene,
            camera: camera,
            node: node,
            offset: offset,
          );
    }
    _report((_placement.isVisible, occluded));
  }

  // Painting is too late to rebuild, so the widget hears after the frame.
  void _report((bool, bool) state) {
    if (state == _reported) return;
    _reported = state;
    if (_reportScheduled) return;
    _reportScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!attached) return;
      final (placed, occluded) = _reported!;
      onChanged(placed, occluded);
    }, debugLabel: 'SceneAnchor.visibility');
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _scheduleSemantics() {
    if (_semanticsScheduled || !SemanticsBinding.instance.semanticsEnabled) {
      return;
    }
    _semanticsScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _semanticsScheduled = false;
      if (attached) markNeedsSemanticsUpdate();
    }, debugLabel: 'SceneAnchor.semantics');
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _registry._anchors.add(this);
    _registry._layer?.markNeedsPaint();
  }

  @override
  void detach() {
    _registry._anchors.remove(this);
    _registry._layer?.markNeedsPaint();
    super.detach();
  }

  // The scene widgets between here and the layer are never painted, so they
  // would swallow the mark.
  @override
  void markNeedsPaint() {
    super.markNeedsPaint();
    _registry._layer?.markNeedsPaint();
  }

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! BoxParentData) child.parentData = BoxParentData();
  }

  @override
  void performLayout() {
    size = constraints.smallest;
    child?.layout(
      BoxConstraints.loose(_registry._viewSize),
      parentUsesSize: true,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    final opacity = _placement.opacity;
    if (opacity >= 1.0) {
      context.paintChild(child, offset + _origin);
      return;
    }
    context.pushOpacity(
      offset,
      ui.clampDouble(opacity * 255, 0, 255).round(),
      (context, offset) => context.paintChild(child, offset + _origin),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.translateByDouble(_origin.dx, _origin.dy, 0, 1);

  bool _hitTestContent(BoxHitTestResult result, Offset position) {
    final child = this.child;
    if (child == null || !_placement.isVisible) return false;
    return result.addWithPaintOffset(
      offset: _origin,
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }
}
