/// The options a scene view takes that are plain values.
///
/// This library imports none of the engine, so code that only describes a
/// view, such as a server pre-rendering a page, can name them without
/// compiling it. `scene.dart` exports the same names.
library;

export 'src/view/scene_view_modes.dart'
    show ReducedMotionPolicy, SceneRenderMode;
