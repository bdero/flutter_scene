import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:scene_3d/src/camera.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'package:flutter_scene/src/flutter/geometry_conversions.dart';
import 'package:flutter_scene/src/widgets/model_viewer/model_view.dart';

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
  /// camera, and is gone once it faces away (see [facingOpacity]). The test
  /// is the angle alone, so a hotspot facing the camera shows even with
  /// other geometry in front of it. Null always shows the hotspot.
  final Vector3? normal;

  /// The camera the viewer flies to when the hotspot is tapped.
  final ModelView? view;

  /// Called when the hotspot is tapped, or activated from the keyboard.
  final VoidCallback? onTap;

  /// Which point of [child] sits on the pinned point. Defaults to its
  /// center.
  final Alignment alignment;

  /// The widget shown at the point.
  final Widget child;

  /// Half the width of the band of [facingOpacity] around edge-on.
  static const double facingBand = 0.1;

  /// The opacity of a hotspot whose [normal] has the dot product [facing]
  /// with the unit direction from the hotspot to the eye.
  ///
  /// One when the surface faces the camera by more than [facingBand], zero
  /// when it faces away by more than that, and a smooth step between.
  static double facingOpacity(double facing) {
    final t = ((facing + facingBand) / (2 * facingBand)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }
}

/// Where a hotspot sits in the view for one frame.
@immutable
class ModelHotspotPlacement {
  const ModelHotspotPlacement(this.position, this.opacity);

  /// A hotspot that is not shown.
  static const ModelHotspotPlacement hidden = ModelHotspotPlacement(null, 0.0);

  /// The pinned point in the view, in logical pixels, or null when hidden.
  final Offset? position;

  /// The facing fade.
  final double opacity;

  /// Whether the hotspot is drawn and takes input.
  bool get isVisible => position != null && opacity > 0.0;

  /// Projects [worldPosition] through [camera] into a view of [viewSize].
  ///
  /// Hidden behind the camera, outside the view, and when [worldNormal]
  /// faces away from the eye.
  factory ModelHotspotPlacement.project({
    required Camera camera,
    required Size viewSize,
    required Vector3 worldPosition,
    Vector3? worldNormal,
  }) {
    if (viewSize.isEmpty) return hidden;
    final screen = camera.worldToScreen(worldPosition, viewSize.toSize2D());
    if (screen == null) return hidden;
    if (screen.x < 0.0 ||
        screen.y < 0.0 ||
        screen.x > viewSize.width ||
        screen.y > viewSize.height) {
      return hidden;
    }
    var opacity = 1.0;
    if (worldNormal != null) {
      final toEye = camera.position - worldPosition;
      final length = toEye.length * worldNormal.length;
      if (length > 0.0) {
        opacity = ModelHotspot.facingOpacity(worldNormal.dot(toEye) / length);
      }
    }
    if (opacity <= 0.0) return hidden;
    return ModelHotspotPlacement(Offset(screen.x, screen.y), opacity);
  }

  @override
  bool operator ==(Object other) =>
      other is ModelHotspotPlacement &&
      other.position == position &&
      other.opacity == opacity;

  @override
  int get hashCode => Object.hash(position, opacity);
}

/// The placements of a viewer's hotspots, replaced each frame they move.
class ModelHotspotPlacements extends ChangeNotifier {
  List<ModelHotspotPlacement> _value = const [];

  List<ModelHotspotPlacement> get value => _value;
  set value(List<ModelHotspotPlacement> value) {
    if (listEquals(value, _value)) return;
    _value = value;
    notifyListeners();
  }
}

/// Lays a viewer's hotspots over its view.
///
/// Placement is a paint-time transform, so a moving camera repaints the
/// layer without rebuilding or laying out the hotspots.
class ModelHotspotLayer extends StatefulWidget {
  const ModelHotspotLayer({
    super.key,
    required this.hotspots,
    required this.placements,
    required this.onActivate,
  });

  final List<ModelHotspot> hotspots;
  final ModelHotspotPlacements placements;

  /// Called when a hotspot with a tap action is tapped or activated.
  final ValueChanged<ModelHotspot> onActivate;

  @override
  State<ModelHotspotLayer> createState() => _ModelHotspotLayerState();
}

class _ModelHotspotLayerState extends State<ModelHotspotLayer> {
  // Which hotspots are shown. Hidden ones leave focus and semantics, which
  // takes a rebuild, so only a change in this set rebuilds.
  List<bool> _shown = const [];

  @override
  void initState() {
    super.initState();
    widget.placements.addListener(_onPlacementsChanged);
    _shown = _shownNow();
  }

  @override
  void didUpdateWidget(ModelHotspotLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.placements, oldWidget.placements)) {
      oldWidget.placements.removeListener(_onPlacementsChanged);
      widget.placements.addListener(_onPlacementsChanged);
    }
    _shown = _shownNow();
  }

  @override
  void dispose() {
    widget.placements.removeListener(_onPlacementsChanged);
    super.dispose();
  }

  List<bool> _shownNow() {
    final placements = widget.placements.value;
    return [
      for (var i = 0; i < widget.hotspots.length; i++)
        i < placements.length && placements[i].isVisible,
    ];
  }

  void _onPlacementsChanged() {
    final shown = _shownNow();
    if (listEquals(shown, _shown)) return;
    setState(() => _shown = shown);
  }

  @override
  Widget build(BuildContext context) {
    return Flow(
      delegate: _HotspotFlowDelegate(widget.placements, [
        for (final hotspot in widget.hotspots) hotspot.alignment,
      ]),
      children: [
        for (var i = 0; i < widget.hotspots.length; i++)
          _HotspotHost(
            hotspot: widget.hotspots[i],
            shown: _shown[i],
            onActivate: widget.onActivate,
          ),
      ],
    );
  }
}

class _HotspotHost extends StatelessWidget {
  const _HotspotHost({
    required this.hotspot,
    required this.shown,
    required this.onActivate,
  });

  final ModelHotspot hotspot;
  final bool shown;
  final ValueChanged<ModelHotspot> onActivate;

  @override
  Widget build(BuildContext context) {
    var child = hotspot.child;
    if (hotspot.onTap != null || hotspot.view != null) {
      void activate() => onActivate(hotspot);
      child = Semantics(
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
    return ExcludeFocus(
      excluding: !shown,
      child: ExcludeSemantics(excluding: !shown, child: child),
    );
  }
}

class _HotspotFlowDelegate extends FlowDelegate {
  _HotspotFlowDelegate(this.placements, this.alignments)
    : super(repaint: placements);

  final ModelHotspotPlacements placements;
  final List<Alignment> alignments;

  @override
  Size getSize(BoxConstraints constraints) => constraints.biggest;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      constraints.loosen();

  @override
  void paintChildren(FlowPaintingContext context) {
    final placed = placements.value;
    for (var i = 0; i < context.childCount && i < placed.length; i++) {
      final placement = placed[i];
      final position = placement.position;
      // An unpainted child takes no pointer events either.
      if (position == null || !placement.isVisible) continue;
      final size = context.getChildSize(i)!;
      final anchor = alignments[i].alongSize(size);
      context.paintChild(
        i,
        transform: Matrix4.translationValues(
          position.dx - anchor.dx,
          position.dy - anchor.dy,
          0.0,
        ),
        opacity: placement.opacity,
      );
    }
  }

  @override
  bool shouldRepaint(_HotspotFlowDelegate oldDelegate) =>
      !identical(placements, oldDelegate.placements) ||
      !listEquals(alignments, oldDelegate.alignments);
}
