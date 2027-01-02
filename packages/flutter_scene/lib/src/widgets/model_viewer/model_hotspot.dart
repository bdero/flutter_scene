import 'package:flutter/widgets.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/viewer/model_view.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'package:flutter_scene/src/widgets/declarative.dart';
import 'package:flutter_scene/src/widgets/scene_anchor.dart';
import 'package:flutter_scene/src/widgets/scene_anchor_layer.dart';

/// A widget pinned to a point on the model of a `ModelViewer`.
///
/// The [child] is an ordinary widget laid out over the view, so it takes
/// taps and focus. It follows its point as the camera and the model move, and
/// is hidden while the point is behind the camera or outside the view. A drag
/// that starts on a hotspot still orbits the model.
/// {@category Widgets}
@immutable
class ModelHotspot {
  /// Pins [child] to [position].
  const ModelHotspot({
    required this.position,
    this.nodeName,
    this.normal,
    this.occlude = false,
    this.view,
    this.onTap,
    this.alignment = Alignment.center,
    required this.child,
  });

  /// The pinned point, in the space of the model's root, or of the node
  /// named [nodeName] when that is set.
  final Vector3 position;

  /// The name of a node of the model that [position] and [normal] are
  /// relative to, so the hotspot follows it through an animation. Null pins
  /// to the model's root. A name the model lacks pins to the root too.
  final String? nodeName;

  /// The direction the surface under the hotspot faces, in the same space as
  /// [position].
  ///
  /// When set, the hotspot fades out as its surface turns away from the
  /// camera, and is gone once it faces away. The test
  /// is the angle alone, so a hotspot facing the camera shows even with
  /// other geometry in front of it. Null always shows the hotspot.
  final Vector3? normal;

  /// Whether the hotspot fades out while the model is in front of it. Casts a
  /// ray each frame the viewer draws.
  final bool occlude;

  /// The camera the viewer flies to when the hotspot is tapped.
  final ModelView? view;

  /// Called when the hotspot is tapped, or activated from the keyboard.
  final VoidCallback? onTap;

  /// Which point of [child] sits on the pinned point. Defaults to its
  /// center.
  final Alignment alignment;

  /// The widget shown at the point.
  final Widget child;
}

/// Lays a viewer's hotspots over its view, each a [SceneAnchor].
///
/// It sits beside the view and not inside it, so a capture of the view leaves
/// the hotspots out. The viewer places them through [registry] on each frame.
class ModelHotspotLayer extends StatelessWidget {
  const ModelHotspotLayer({
    super.key,
    required this.registry,
    required this.model,
    required this.hotspots,
    required this.onActivate,
  });

  final SceneAnchorRegistry registry;

  /// The model's root, which the hotspots are relative to.
  final Node model;

  final List<ModelHotspot> hotspots;

  /// Called when a hotspot with a tap action is tapped or activated.
  final ValueChanged<ModelHotspot> onActivate;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SceneAnchorScope(
        registry: registry,
        child: SceneAnchorLayer(
          registry: registry,
          child: SceneSubtree(
            parent: model,
            children: [
              for (final hotspot in hotspots)
                SceneSubtree(
                  parent: switch (hotspot.nodeName) {
                    final name? => model.getChildByName(name) ?? model,
                    null => model,
                  },
                  children: [
                    SceneAnchor(
                      offset: hotspot.position,
                      normal: hotspot.normal,
                      occlude: hotspot.occlude,
                      alignment: hotspot.alignment,
                      child: _HotspotContent(
                        hotspot: hotspot,
                        onActivate: onActivate,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HotspotContent extends StatelessWidget {
  const _HotspotContent({required this.hotspot, required this.onActivate});

  final ModelHotspot hotspot;
  final ValueChanged<ModelHotspot> onActivate;

  @override
  Widget build(BuildContext context) {
    final child = hotspot.child;
    if (hotspot.onTap == null && hotspot.view == null) return child;
    void activate() => onActivate(hotspot);
    return Semantics(
      button: true,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (intent) {
              activate();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: activate,
          child: child,
        ),
      ),
    );
  }
}
