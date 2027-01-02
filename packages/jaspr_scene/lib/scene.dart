/// What goes inside a `SceneView`: the scene components, and the engine.
///
/// Import this in the browser only. It carries the whole engine, which
/// cannot draw on a server. A site that renders on the server reaches the
/// components built with it through `@Import.onWeb`.
///
/// The engine (`package:scene3d/scene.dart`) is exported from here, with
/// its `Component` class renamed [SceneComponent], since Jaspr has a
/// `Component` of its own.
library;

export 'package:scene3d/scene.dart' hide Component;
export 'package:vector_math/vector_math.dart'
    show Aabb3, Matrix3, Matrix4, Quaternion, Ray, Vector2, Vector3, Vector4;

export 'src/engine.dart' show SceneEngine;
export 'src/scene_anchor.dart' show SceneAnchor;
export 'src/scene_component.dart' show SceneComponent;
export 'src/scene_model.dart' show BuiltModelSource, SceneModel, UrlModelSource;
export 'src/scene_nodes.dart'
    show SceneMesh, SceneNode, SceneNodeHost, SceneSubtree;
export 'src/scene_scope.dart' show SceneScope;
export 'src/stage.dart' show Stage;
