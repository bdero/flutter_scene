import 'package:jaspr/dom.dart' show Position, Styles, div;
import 'package:jaspr/jaspr.dart';
import 'package:scene3d/declarative.dart' show isAnchorOccluded, placeAnchor;
import 'package:universal_web/web.dart' as web;
import 'package:vector_math/vector_math.dart' show Vector3;

import 'driver/driver_stub.dart'
    if (dart.library.js_interop) 'driver/driver_web.dart'
    as driver;
import 'scene_nodes.dart';
import 'scene_scope.dart';

/// Places HTML over the canvas at a point in the scene, such as a label, a
/// tooltip or a button.
///
/// The point is [offset] in the space of the nearest scene component
/// above, so an anchor among a `SceneNode`'s children follows that node.
/// [child] is centered on the point.
///
/// The HTML is hidden while the point is behind the camera or outside the
/// view. It is in front of the scene even when something covers the point,
/// unless [occlude] is set.
///
/// ```dart
/// SceneNode(
///   position: Vector3(0, 1, 0),
///   children: [
///     SceneAnchor(child: span([.text('Limited edition')])),
///   ],
/// )
/// ```
class SceneAnchor extends StatefulComponent {
  const SceneAnchor({
    super.key,
    this.offset,
    this.normal,
    this.occlude = false,
    this.fadeStart,
    this.fadeEnd,
    required this.child,
  });

  /// The point, in the parent node's space. Its origin when null.
  final Vector3? offset;

  /// The direction the surface under the point faces, in the same space.
  ///
  /// When set, the HTML fades out as the surface turns away from the camera,
  /// and is gone once it faces away.
  final Vector3? normal;

  /// Whether the HTML is hidden while something in the scene is in front of
  /// the point. Off by default, since it casts a ray each frame.
  final bool occlude;

  /// How far from the camera the HTML begins to fade, and where it is gone,
  /// in world units. Null for [fadeEnd] never fades it with distance.
  final double? fadeStart;
  final double? fadeEnd;

  /// The HTML to place.
  final Component child;

  @override
  State<SceneAnchor> createState() => _SceneAnchorState();
}

class _SceneAnchorState extends State<SceneAnchor> {
  final _elementKey = GlobalNodeKey<web.HTMLElement>();
  SceneScope? _scope;
  Listenable? _frame;

  // Moved once a frame, straight on the element, so no component rebuilds.
  void _place() {
    final scope = _scope;
    final element = _elementKey.currentNode;
    if (scope == null || element == null || !mounted) return;
    final parent = resolveSceneParent(context);
    final camera = scope.internalCamera();
    if (camera == null) return;
    final offset = component.offset;
    final placed = placeAnchor(
      camera: camera,
      viewSize: scope.internalViewSize(),
      node: parent,
      offset: offset,
      normal: component.normal,
      fadeStart: component.fadeStart,
      fadeEnd: component.fadeEnd,
    );
    final hidden =
        !placed.isVisible ||
        (component.occlude &&
            isAnchorOccluded(
              scene: scope.scene,
              camera: camera,
              node: parent,
              offset: offset,
            ));
    driver.placeElement(
      element,
      placed.position?.x,
      placed.position?.y,
      opacity: hidden ? 0 : placed.opacity,
    );
  }

  @override
  void dispose() {
    _frame?.removeListener(_place);
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    final scope = _scope = SceneScope.of(context);
    if (!identical(scope.frame, _frame)) {
      _frame?.removeListener(_place);
      _frame = scope.frame..addListener(_place);
    }
    // Registers the dependency, so a move to another node places it again.
    resolveSceneParent(context);
    return div(
      key: _elementKey,
      styles: const Styles(
        position: Position.absolute(),
        // Hidden until the first frame places it.
        raw: {'left': '0', 'top': '0', 'visibility': 'hidden'},
      ),
      [component.child],
    );
  }
}
