import 'package:jaspr/jaspr.dart';
import 'package:scene3d/declarative.dart';
import 'package:scene3d/scene.dart'
    show
        Geometry,
        Material,
        Node,
        ScenePointerCallback,
        ScenePointerCallbacks,
        ScenePointerEvent;
import 'package:vector_math/vector_math.dart' show Matrix4, Quaternion, Vector3;

import 'scene_component.dart';
import 'scene_scope.dart';

// The scene components here hold no scene logic of their own. Each state
// forwards its lifecycle to a binding from `package:scene3d/declarative.dart`,
// which owns the engine node and writes only what changed.

/// Hands the parent [Node] down to the scene components below.
class SceneParentScope extends InheritedComponent {
  const SceneParentScope({required this.parent, required super.child});

  final Node parent;

  @override
  bool updateShouldNotify(SceneParentScope oldComponent) =>
      !identical(parent, oldComponent.parent);
}

/// The node new scene components attach under: the nearest
/// [SceneParentScope], else the root of the enclosing view's scene.
Node resolveSceneParent(BuildContext context) {
  final scope = context
      .dependOnInheritedComponentOfExactType<SceneParentScope>();
  if (scope != null) return scope.parent;
  final sceneScope = SceneScope.maybeOf(context);
  if (sceneScope != null) return sceneScope.scene.root;
  throw StateError(
    'Scene components must be placed below a SceneView (or a SceneSubtree '
    'with an explicit parent). No scene was found above this component.',
  );
}

// A fragment has no element of its own, so scene components write no markup.
Component _scope(Node parent, List<Component> children) =>
    SceneParentScope(parent: parent, child: Component.fragment(children));

/// Mounts scene components under an app-owned [Node].
///
/// The bridge from a scene built in code to declared subtrees: place it
/// anywhere below a `SceneView` and its [children] attach under [parent]
/// (or the scene root when [parent] is null).
///
/// ```dart
/// SceneSubtree(
///   parent: markerAnchor,
///   children: [SceneMesh(geometry: g, material: m)],
/// )
/// ```
class SceneSubtree extends StatelessComponent {
  const SceneSubtree({super.key, this.parent, this.children = const []});

  /// The node the [children] attach under. When null, the enclosing scene's
  /// root.
  final Node? parent;

  /// Scene components describing the subtree.
  final List<Component> children;

  @override
  Component build(BuildContext context) =>
      _scope(parent ?? resolveSceneParent(context), children);
}

/// The props the node-managing scene components share ([SceneNode],
/// [SceneMesh], `SceneModel`), handed to the node binding as one value.
abstract class SceneNodeBase extends StatefulComponent {
  const SceneNodeBase({
    super.key,
    this.name,
    this.position,
    this.rotation,
    this.scale,
    this.transform,
    this.visible = true,
    this.components = const [],
    this.controller,
    this.onTap,
    this.onHover,
    this.onPointerDown,
    this.onPointerMove,
    this.onPointerUp,
    this.onPointerCancel,
    this.cursor,
    this.children = const [],
  }) : assert(
         transform == null ||
             (position == null && rotation == null && scale == null),
         'Provide either transform or position/rotation/scale, not both.',
       );

  /// The node's name, for lookups and debugging. Defaults to ''.
  final String? name;

  /// Local translation. Identity when null.
  final Vector3? position;

  /// Local rotation. Identity when null.
  final Quaternion? rotation;

  /// Local scale. One when null.
  final Vector3? scale;

  /// Full local transform. Mutually exclusive with the decomposed props.
  final Matrix4? transform;

  /// Whether the node (and its subtree) renders.
  final bool visible;

  /// Engine-side behavior attached to the node, such as a light or a
  /// camera. Diffed by identity: keep a component instance stable across
  /// rebuilds (in your state) to keep its state.
  final List<SceneComponent> components;

  /// Imperative handle to the managed node.
  final SceneNodeController? controller;

  /// Called when the primary button or a finger is pressed and released on
  /// this node or anything below it, without becoming a drag.
  ///
  /// Like every callback here it bubbles. The nodes above hear the event too,
  /// until one calls [ScenePointerEvent.stopPropagation]. A surface in front
  /// blocks what is behind it. Add a `SemanticsComponent` with a label to
  /// make the node reachable by assistive technology, which then taps it
  /// through this callback.
  final ScenePointerCallback? onTap;

  /// Called with true when the mouse moves onto this node or anything below
  /// it, and with false when it leaves.
  final void Function(bool hovering)? onHover;

  /// Called when a button or a finger is pressed on this node, which then
  /// gets the moves and the release wherever the pointer goes. Call
  /// [ScenePointerEvent.claim] to keep the camera from following a drag.
  final ScenePointerCallback? onPointerDown;

  /// Called when a pointer pressed on this node moves, and when a mouse with
  /// no button held moves over it.
  final ScenePointerCallback? onPointerMove;

  /// Called when a press that began on this node ends.
  final ScenePointerCallback? onPointerUp;

  /// Called in place of [onPointerUp] when the press is taken away.
  final void Function()? onPointerCancel;

  /// The CSS `cursor` value while the mouse is over this node, such as
  /// `pointer`. The innermost node with one wins.
  final String? cursor;

  /// Scene components describing this node's children.
  final List<Component> children;

  SceneNodeProps get _props => SceneNodeProps(
    name: name,
    position: position,
    rotation: rotation,
    scale: scale,
    transform: transform,
    visible: visible,
    components: components,
    controller: controller,
    pointer: _pointer,
  );

  ScenePointerCallbacks? get _pointer {
    if (onTap == null &&
        onHover == null &&
        onPointerDown == null &&
        onPointerMove == null &&
        onPointerUp == null &&
        onPointerCancel == null &&
        cursor == null) {
      return null;
    }
    return ScenePointerCallbacks(
      onTap: onTap,
      onHover: onHover,
      onPointerDown: onPointerDown,
      onPointerMove: onPointerMove,
      onPointerUp: onPointerUp,
      onPointerCancel: onPointerCancel,
      cursor: cursor,
    );
  }
}

/// Forwards a scene component's lifecycle to its [SceneNodeBinding]: props
/// on creation and on every rebuild, the parent from build, a detach while
/// off the tree, and disposal.
mixin SceneNodeLifecycle<T extends SceneNodeBase> on State<T> {
  final SceneNodeBinding _binding = SceneNodeBinding();

  /// The engine node this component manages.
  Node get node => _binding.node;

  /// The hosted children. A model adds its placeholder and error subtrees.
  List<Component> get sceneChildren => component.children;

  @override
  void initState() {
    super.initState();
    _binding.update(component._props);
  }

  @override
  void didUpdateComponent(T oldComponent) {
    super.didUpdateComponent(oldComponent);
    _binding.update(component._props);
  }

  @override
  void deactivate() {
    // Out of the scene while off the tree. Build attaches again after a
    // GlobalKey move, and dispose follows otherwise.
    _binding.detach();
    super.deactivate();
  }

  @override
  void dispose() {
    _binding.dispose();
    super.dispose();
  }

  /// Attaches the node under the parent found from [context], and hosts the
  /// children under this node. Call it from build, where the dependency on
  /// the parent scope is registered.
  Component buildHost(BuildContext context) {
    _binding.attachTo(resolveSceneParent(context));
    return _scope(node, sceneChildren);
  }
}

/// A node of the scene graph, described in `build()`.
///
/// The component owns a retained engine [Node]. Rebuilding it with changed
/// properties applies only the differences, and removing it detaches the
/// node. Give it [children] to describe a subtree, [components] for
/// engine-side behavior, and a [controller] for imperative access.
///
/// Give the transform decomposed ([position], [rotation], [scale]) or as a
/// full [transform] matrix, not both. Do not mutate a vector after passing
/// it (pass a new one). For motion every frame, prefer a [SceneComponent]
/// or a [SceneNodeController] over rebuilding.
///
/// ```dart
/// SceneNode(
///   position: Vector3(0, 1, 0),
///   components: [_light],
///   children: [SceneMesh(geometry: _geometry, material: _material)],
/// )
/// ```
class SceneNode extends SceneNodeBase {
  const SceneNode({
    super.key,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  });

  @override
  State<SceneNode> createState() => _SceneNodeState();
}

class _SceneNodeState extends State<SceneNode>
    with SceneNodeLifecycle<SceneNode> {
  @override
  Component build(BuildContext context) => buildHost(context);
}

/// A mesh node: [SceneNode] plus a [Geometry] and a [Material].
///
/// Both are engine objects diffed by identity, so the mesh is rebuilt only
/// when a different instance is passed. Make them once, as fields of your
/// state, and not in `build`. Making GPU resources every rebuild is the one
/// costly mistake here.
///
/// ```dart
/// SceneMesh(
///   geometry: _geometry,
///   material: _material,
///   position: Vector3(0, 1, 0),
/// )
/// ```
class SceneMesh extends SceneNodeBase {
  const SceneMesh({
    super.key,
    required this.geometry,
    required this.material,
    super.name,
    super.position,
    super.rotation,
    super.scale,
    super.transform,
    super.visible,
    super.components,
    super.controller,
    super.onTap,
    super.onHover,
    super.onPointerDown,
    super.onPointerMove,
    super.onPointerUp,
    super.onPointerCancel,
    super.cursor,
    super.children,
  });

  /// The vertex data to draw.
  final Geometry geometry;

  /// The material shading [geometry].
  final Material material;

  @override
  State<SceneMesh> createState() => _SceneMeshState();
}

class _SceneMeshState extends State<SceneMesh>
    with SceneNodeLifecycle<SceneMesh> {
  @override
  void initState() {
    super.initState();
    _binding.setMesh(component.geometry, component.material);
  }

  @override
  void didUpdateComponent(SceneMesh oldComponent) {
    super.didUpdateComponent(oldComponent);
    _binding.setMesh(component.geometry, component.material);
  }

  @override
  Component build(BuildContext context) => buildHost(context);
}

/// Mounts an app-owned [Node] subtree among scene components.
///
/// The tree decides where [node] hangs (wrap it in a [SceneNode] to place
/// it), and your code owns everything inside it: a model loaded in code,
/// generated content, nodes shared with other systems. The component
/// attaches [node] when it mounts and detaches it when removed, and never
/// changes or disposes what is inside.
///
/// The node must not be attached anywhere else while hosted.
class SceneNodeHost extends StatefulComponent {
  const SceneNodeHost({super.key, required this.node});

  /// The app-owned subtree to mount.
  final Node node;

  @override
  State<SceneNodeHost> createState() => _SceneNodeHostState();
}

class _SceneNodeHostState extends State<SceneNodeHost> {
  final SceneNodeHostBinding _binding = SceneNodeHostBinding();

  @override
  void deactivate() {
    _binding.detach();
    super.deactivate();
  }

  @override
  Component build(BuildContext context) {
    _binding.attach(component.node, resolveSceneParent(context));
    return const Component.empty();
  }
}
