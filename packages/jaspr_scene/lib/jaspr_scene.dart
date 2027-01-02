/// Realtime 3D scenes for Jaspr, drawn by the Scene engine.
///
/// This library holds [SceneView] and works on the server and in the
/// browser. On the server it imports none of the engine, so a server
/// program does not compile it.
///
/// What goes inside a view comes from `package:jaspr_scene/scene.dart`,
/// which is for the browser only. On a site that renders on the server,
/// import the components that use it with `@Import.onWeb`.
library;

export 'package:scene_3d/view.dart' show ReducedMotionPolicy, SceneRenderMode;

export 'src/scene_view.dart'
    if (dart.library.io) 'src/scene_view_server.dart'
    show
        SceneCameraBuilder,
        SceneContentBuilder,
        SceneCreatedCallback,
        SceneErrorBuilder,
        SceneLoadingBuilder,
        ScenePointerCallback,
        SceneTickCallback,
        SceneView,
        SceneViewController;
