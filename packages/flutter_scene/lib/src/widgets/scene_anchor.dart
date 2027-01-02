import 'package:flutter/widgets.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'package:flutter_scene/src/widgets/declarative.dart';
import 'package:flutter_scene/src/widgets/scene_anchor_layer.dart';
import 'package:flutter_scene/src/widgets/scene_view.dart';
import 'package:scene3d/src/node.dart';

/// Places a widget over the scene at a point in it, such as a label, a
/// tooltip or a button.
///
/// The point is [offset] in the space of the nearest scene widget above, so an
/// anchor among a [SceneNode]'s children follows that node. The [child] is an
/// ordinary widget laid out within the view, so it takes taps and focus. It is
/// hidden while the point is behind the camera or outside the view.
///
/// ```dart
/// SceneModel(
///   'models/watch.glb',
///   children: [
///     SceneAnchor(
///       offset: Vector3(0, 0.02, 0.01),
///       occlude: true,
///       child: const Text('Sapphire glass'),
///     ),
///   ],
/// )
/// ```
///
/// The child keeps its size on screen however far away the point is. For a
/// widget that is part of the scene, with its perspective and lighting, use a
/// `WidgetComponent`.
/// {@category Widgets}
class SceneAnchor extends StatefulWidget {
  const SceneAnchor({
    super.key,
    this.offset,
    this.normal,
    this.occlude = false,
    this.fadeStart,
    this.fadeEnd,
    this.alignment = Alignment.center,
    required this.child,
  }) : assert(
         fadeStart == null || (fadeEnd != null && fadeStart <= fadeEnd),
         'fadeStart needs a fadeEnd at or past it.',
       );

  /// The point, in the parent node's space. Its origin when null.
  final Vector3? offset;

  /// The direction the surface under the point faces, in the same space.
  ///
  /// When set, the child fades out as the surface turns away from the camera,
  /// and is gone once it faces away.
  final Vector3? normal;

  /// Whether the child fades out while something in the scene is in front of
  /// the point. Off by default, since it casts a ray each frame.
  final bool occlude;

  /// How far from the camera the child begins to fade, and where it is gone,
  /// in world units. Null for [fadeEnd] never fades it with distance, and
  /// null for [fadeStart] drops it at [fadeEnd] at once.
  final double? fadeStart;
  final double? fadeEnd;

  /// Which point of [child] sits on the anchored point.
  final Alignment alignment;

  /// The widget to place.
  final Widget child;

  @override
  State<SceneAnchor> createState() => _SceneAnchorState();
}

class _SceneAnchorState extends State<SceneAnchor> {
  static const Duration _occlusionFade = Duration(milliseconds: 150);

  bool _placed = false;
  // Until the first ray is cast, as good as hidden.
  late bool _occluded = widget.occlude;

  void _onChanged(bool placed, bool occluded) {
    if (!mounted || (placed == _placed && occluded == _occluded)) return;
    setState(() {
      _placed = placed;
      _occluded = occluded;
    });
  }

  @override
  Widget build(BuildContext context) {
    final registry =
        context
            .dependOnInheritedWidgetOfExactType<SceneAnchorScope>()
            ?.registry ??
        SceneScope.maybeOf(context)?.internalAnchors;
    if (registry == null) {
      throw FlutterError(
        'A SceneAnchor must be among the children of a SceneView, or below a '
        'scene widget that is.',
      );
    }
    final shown = _placed && !_occluded;
    return _SceneAnchorHost(
      registry: registry,
      node: resolveSceneParent(context),
      anchor: widget,
      onChanged: _onChanged,
      // The child repaints on its own, without drawing the scene again.
      child: RepaintBoundary(
        child: IgnorePointer(
          ignoring: !shown,
          child: ExcludeFocus(
            excluding: !shown,
            child: ExcludeSemantics(
              excluding: !shown,
              child: AnimatedOpacity(
                opacity: _occluded ? 0.0 : 1.0,
                duration: _occlusionFade,
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SceneAnchorHost extends SingleChildRenderObjectWidget {
  const _SceneAnchorHost({
    required this.registry,
    required this.node,
    required this.anchor,
    required this.onChanged,
    required super.child,
  });

  final SceneAnchorRegistry registry;
  final Node node;
  final SceneAnchor anchor;
  final void Function(bool placed, bool occluded) onChanged;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderSceneAnchor(
    registry: registry,
    node: node,
    offset: anchor.offset,
    normal: anchor.normal,
    occlude: anchor.occlude,
    fadeStart: anchor.fadeStart,
    fadeEnd: anchor.fadeEnd,
    alignment: anchor.alignment,
    onChanged: onChanged,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSceneAnchor renderObject,
  ) {
    renderObject
      ..registry = registry
      ..node = node
      ..offset = anchor.offset
      ..normal = anchor.normal
      ..occlude = anchor.occlude
      ..fadeStart = anchor.fadeStart
      ..fadeEnd = anchor.fadeEnd
      ..alignment = anchor.alignment
      ..onChanged = onChanged
      ..markNeedsPaint();
  }
}
