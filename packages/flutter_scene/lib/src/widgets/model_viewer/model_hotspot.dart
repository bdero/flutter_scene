import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:scene3d/src/view/view_placement.dart';
import 'package:scene3d/src/viewer/model_view.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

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
  /// camera, and is gone once it faces away. The test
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
}

/// The placements of a viewer's hotspots, replaced each frame they move.
class ModelHotspotPlacements extends ChangeNotifier {
  List<ViewPlacement> _value = const [];

  List<ViewPlacement> get value => _value;
  set value(List<ViewPlacement> value) {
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
          position.x - anchor.dx,
          position.y - anchor.dy,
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
