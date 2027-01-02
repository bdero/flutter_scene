import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' show Matrix4, Quaternion, Vector3;

import 'package:scene3d/src/animation.dart' show DecomposedTransform;
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/input/pointer_callbacks.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/mesh.dart';
import 'package:scene3d/src/mesh_edges.dart';
import 'package:scene3d/src/node.dart';

/// Grants imperative access to the [Node] a declarative scene element
/// manages.
///
/// Attach one to a node, mesh, or model element and read [node] to raycast
/// against it, follow it with a camera, or drive per-frame motion. Null
/// while the element is unmounted. For a model the node is the wrapper the
/// imported content mounts under once loaded.
///
/// Writes are subject to the ownership rule: do not set properties the
/// owning element also declares (they are overwritten on its next build).
/// A controller may be attached to at most one element at a time.
/// {@category Widgets}
class SceneNodeController {
  SceneNodeBinding? _binding;

  /// The managed node, or null while the owning element is unmounted.
  Node? get node => _binding?.node;
}

/// What a declarative node element declares about its [Node].
///
/// Transform props are treated as immutable values. Mutating one after
/// handing it over is undefined, the same rule UI frameworks have for
/// collection props.
/// {@category Widgets}
@immutable
final class SceneNodeProps {
  /// Declares a node. Give the transform decomposed or as [transform], not
  /// both.
  const SceneNodeProps({
    this.name,
    this.position,
    this.rotation,
    this.scale,
    this.transform,
    this.visible = true,
    this.components = const [],
    this.controller,
    this.pointer,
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

  /// Engine-side behavior attached to the node. Diffed by identity: keep a
  /// component instance stable across rebuilds to keep its state.
  final List<Component> components;

  /// Imperative handle to the managed node.
  final SceneNodeController? controller;

  /// What the node does when a pointer touches it.
  final ScenePointerCallbacks? pointer;
}

/// The retained half of a declarative node element, with no UI framework.
///
/// Owns a [Node], writes the difference between successive
/// [SceneNodeProps] to it, and keeps it under the parent it is given. A
/// widget or component forwards its lifecycle here: [update] when it is
/// created and whenever it is rebuilt, [attachTo] from its build,
/// [detach] when it leaves the tree for a possible move, and [dispose]
/// when it is gone.
/// {@category Widgets}
class SceneNodeBinding {
  /// The node this binding owns.
  final Node node = Node();

  SceneNodeProps? _props;
  Node? _attachedTo;
  List<Component> _declaredComponents = const [];
  List<Component> _appliedComponents = const [];
  SceneNodeController? _controller;
  Geometry? _geometry;
  Material? _material;
  MeshEdges? _edges;

  /// Applies what changed between the last props and [props]. An unchanged
  /// call writes nothing.
  void update(SceneNodeProps props) {
    final old = _props;
    _props = props;
    if (old == null || props.name != old.name) {
      node.name = props.name ?? '';
    }
    if (old == null ||
        props.transform != old.transform ||
        props.position != old.position ||
        props.rotation != old.rotation ||
        props.scale != old.scale) {
      _applyTransform(props);
    }
    if (props.visible != node.visible) {
      node.visible = props.visible;
    }
    if (old == null || !identical(props.pointer, old.pointer)) {
      node.pointerCallbacks = props.pointer;
    }
    _syncComponents(props.components);
    _syncController(props.controller);
  }

  void _applyTransform(SceneNodeProps props) {
    final transform = props.transform;
    if (transform != null) {
      // Cloned so mutating the caller's matrix later cannot move the node
      // behind the diff's back.
      node.localTransform = transform.clone();
      return;
    }
    node.setLocalTransformTrs(
      DecomposedTransform(
        translation: props.position?.clone() ?? Vector3.zero(),
        rotation: props.rotation?.clone() ?? Quaternion.identity(),
        scale: props.scale?.clone() ?? Vector3(1.0, 1.0, 1.0),
      ),
    );
  }

  // Removed instances detach, added instances attach. Order alone is not a
  // change, and an unchanged list instance skips the scan.
  void _syncComponents(List<Component> declared) {
    if (identical(declared, _declaredComponents)) return;
    _declaredComponents = declared;
    for (final component in _appliedComponents) {
      if (!declared.any((c) => identical(c, component))) {
        node.removeComponent(component);
      }
    }
    for (final component in declared) {
      if (!_appliedComponents.any((c) => identical(c, component))) {
        node.addComponent(component);
      }
    }
    _appliedComponents = List.of(declared);
  }

  void _syncController(SceneNodeController? controller) {
    if (identical(controller, _controller)) return;
    if (identical(_controller?._binding, this)) _controller?._binding = null;
    _controller = controller;
    controller?._binding = this;
  }

  /// Gives the node a mesh of [geometry] and [material], with [edges] drawn
  /// along its creases, rebuilt only when one of them changed.
  void setMesh(Geometry geometry, Material material, {MeshEdges? edges}) {
    if (identical(geometry, _geometry) &&
        identical(material, _material) &&
        edges == _edges) {
      return;
    }
    _geometry = geometry;
    _material = material;
    _edges = edges;
    final lines = edges?.primitiveFor(geometry);
    node.mesh = lines == null
        ? Mesh(geometry, material)
        : Mesh.primitives(
            primitives: [MeshPrimitive(geometry, material), lines],
          );
  }

  /// Puts the node under [parent], moving it when the parent changed.
  void attachTo(Node parent) {
    if (identical(parent, _attachedTo)) return;
    detach();
    parent.add(node);
    _attachedTo = parent;
  }

  /// Takes the node out of the scene, keeping its state for a later
  /// [attachTo].
  void detach() {
    _attachedTo?.remove(node);
    _attachedTo = null;
  }

  /// Detaches the node and its declared components, so each component's
  /// cleanup runs and the instance can attach again elsewhere.
  void dispose() {
    detach();
    for (final component in _appliedComponents) {
      node.removeComponent(component);
    }
    _appliedComponents = const [];
    _declaredComponents = const [];
    if (identical(_controller?._binding, this)) _controller?._binding = null;
    _controller = null;
  }
}

/// Mounts an app-owned [Node] in a declarative tree without touching what
/// is inside it.
/// {@category Widgets}
class SceneNodeHostBinding {
  Node? _node;
  Node? _attachedTo;

  /// Hosts [node] under [parent], moving or swapping it as either changes.
  void attach(Node node, Node parent) {
    if (identical(node, _node) && identical(parent, _attachedTo)) return;
    detach();
    parent.add(node);
    _node = node;
    _attachedTo = parent;
  }

  /// Takes the hosted node out of the scene, leaving its contents alone.
  void detach() {
    final node = _node;
    if (node != null) _attachedTo?.remove(node);
    _node = null;
    _attachedTo = null;
  }
}
