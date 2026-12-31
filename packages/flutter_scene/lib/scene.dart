/// 3D rendering for Flutter, built on Flutter GPU and Impeller.
///
/// The entry points most applications need are:
///
///  * [Scene], the scene graph root and renderer. Construct one, attach
///    [Node]s, and display it with the [SceneView] widget, which drives the
///    per-frame render loop for you. [Scene.render] is the lower-level path
///    for drawing into a `dart:ui` [Canvas] yourself.
///  * [Node], a transform in the scene graph (`position`, `rotation`,
///    `scale`, or the whole `localTransform` matrix) that may carry a [Mesh]
///    and child nodes. Load 3D content with [loadScene] (preprocessed
///    `.fsceneb` packages, by source path) or [Node.fromGlbBytes] /
///    [Node.fromGlbAsset] (runtime glTF binary).
///  * [Camera] / [PerspectiveCamera], view configuration passed to
///    [SceneView] or [Scene.render].
///  * [Material], [PhysicallyBasedMaterial], [UnlitMaterial] and
///    [EnvironmentMap], shading.
///  * [Animation], [AnimationClip], [AnimationPlayer], playback and
///    blending of imported animations.
///
/// Flutter Scene needs Flutter 3.47.6 (stable) or newer. Rendering goes through
/// the Flutter GPU API, which every platform except the web turns on once per
/// project (see the package README).
library;

export 'package:scene3d/scene.dart';
export 'package:flutter_scene/src/core/scene.dart';
export 'src/flutter/canvas_presenter.dart'
    show CanvasViewPresenter, SceneCanvasRendering;
export 'src/flutter/flutter_host.dart' show FlutterScene;
export 'src/flutter/image_helpers.dart'
    show gpuTextureFromImage, imageFromAsset, imageFromBytes;
export 'src/camera_controllers/camera_controller.dart' show CameraController;
export 'src/camera_controllers/fly_camera_controller.dart'
    show FlyCameraController;
export 'src/camera_controllers/follow_camera_controller.dart'
    show FollowCameraController;
export 'src/camera_controllers/orbit_camera_controller.dart'
    show OrbitCameraController;
export 'src/components/semantics_component.dart' show SemanticsComponent;
export 'src/components/widget_component.dart' show WidgetComponent, WidgetInput;
export 'src/texture/external_texture.dart'
    show ExternalTexture, ExternalTextureSampling, ExternalTextureUpdate;
export 'src/scene_pointer.dart' show ScenePointer;
export 'src/widget_texture.dart'
    show WidgetTexture, WidgetTextureController, WidgetUpdatePolicy;
export 'src/widgets/declarative.dart'
    show
        AssetModelSource,
        MemoryModelSource,
        SceneAnimationSpec,
        SceneMesh,
        SceneModel,
        SceneModelSource,
        SceneNode,
        SceneNodeController,
        SceneNodeHost,
        SceneSubtree;
export 'src/widgets/camera_controls.dart' show CameraControls, WheelZoom;
export 'src/widgets/model_viewer/model_hotspot.dart' show ModelHotspot;
export 'src/widgets/model_viewer/model_view.dart' show ModelView;
export 'src/widgets/model_viewer/model_viewer.dart'
    show
        ModelViewer,
        ModelViewerController,
        ModelViewerInteraction,
        ModelViewerPlaceholderBuilder,
        ModelViewerStatus;
export 'src/widgets/model_viewer/network_model_source.dart'
    show ModelLoadProgress, NetworkModelException, NetworkModelSource;
export 'src/widgets/render_texture_view.dart' show RenderTextureView;
export 'src/widgets/scene_view.dart'
    show
        ReducedMotionPolicy,
        SceneCameraBuilder,
        SceneErrorBuilder,
        SceneLoadingBuilder,
        ScenePresentation,
        SceneRenderMode,
        SceneScope,
        SceneTickCallback,
        SceneView,
        SceneViewController,
        SceneViewsBuilder;
export 'src/widgets/widget_host.dart' show WidgetHost;
