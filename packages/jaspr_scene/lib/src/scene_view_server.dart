import 'package:jaspr/dom.dart' show Styles;
import 'package:jaspr/jaspr.dart';
import 'package:scene_3d/view.dart';

import 'scene_view_element.dart';

// The server never calls these, and names no engine type in them, so a
// server program does not compile the engine. An app passes the same
// closures it would in the browser.

typedef SceneContentBuilder = List<Component> Function(BuildContext context);
typedef SceneCreatedCallback = dynamic Function(dynamic scene);
typedef SceneCameraBuilder = dynamic Function(Duration elapsed);
typedef SceneTickCallback =
    void Function(Duration elapsed, double deltaSeconds);
typedef SceneLoadingBuilder =
    Component Function(BuildContext context, double progress);
typedef SceneErrorBuilder =
    Component Function(BuildContext context, Object error, VoidCallback retry);
typedef ScenePointerCallback = void Function(dynamic event);

/// The server's controller, which is never attached to a view.
class SceneViewController {
  bool get isAttached => false;
  dynamic get scene => null;
  void requestFrame({int? settleFrames}) {}
}

/// The server's view, which writes the canvas and the loading state and
/// draws nothing. Its constructor matches the browser's, which a test
/// checks.
class SceneView extends StatelessComponent {
  const SceneView({
    this.builder,
    this.onCreated,
    this.cameraBuilder,
    this.cameraInput = true,
    this.controller,
    this.environmentIntensity = 1.0,
    this.exposure = 1.0,
    this.renderMode = SceneRenderMode.continuous,
    this.settleFrames = 1,
    this.maxFrameRate,
    this.reducedMotion = ReducedMotionPolicy.respectPlatform,
    this.pixelRatio,
    this.onTick,
    this.onClick,
    this.onPointerMove,
    this.loadingBuilder,
    this.errorBuilder,
    this.revealMinDuration = Duration.zero,
    this.warmUp = false,
    this.onWarmUpProgress,
    this.label,
    this.id,
    this.classes,
    this.styles,
    this.attributes,
    super.key,
  });

  final SceneContentBuilder? builder;
  final SceneCreatedCallback? onCreated;
  final SceneCameraBuilder? cameraBuilder;
  final bool cameraInput;
  final SceneViewController? controller;
  final double environmentIntensity;
  final double exposure;
  final SceneRenderMode renderMode;
  final int settleFrames;
  final double? maxFrameRate;
  final ReducedMotionPolicy reducedMotion;
  final double? pixelRatio;
  final SceneTickCallback? onTick;
  final ScenePointerCallback? onClick;
  final ScenePointerCallback? onPointerMove;
  final SceneLoadingBuilder? loadingBuilder;
  final SceneErrorBuilder? errorBuilder;
  final Duration revealMinDuration;
  final bool warmUp;
  final void Function(dynamic progress)? onWarmUpProgress;
  final String? label;
  final String? id;
  final String? classes;
  final Styles? styles;
  final Map<String, String>? attributes;

  @override
  Component build(BuildContext context) {
    return SceneViewElement(
      label: label,
      id: id,
      classes: classes,
      styles: styles,
      attributes: attributes,
      overlay: loadingBuilder?.call(context, 0),
    );
  }
}
