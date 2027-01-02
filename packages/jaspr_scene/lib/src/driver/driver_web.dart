import 'dart:js_interop';
import 'dart:typed_data';

import 'package:scene3d/browser.dart';
import 'package:scene3d/scene.dart';
import 'package:web/web.dart' as web;

bool _installed = false;

/// Installs the page as the engine's host, fetching from [assetBase].
void installHost(String assetBase) {
  if (_installed) return;
  _installed = true;
  final base = Uri.parse(web.document.baseURI).resolve(assetBase);
  installBrowserHost(assets: UrlAssetSource(base: base));
}

/// Makes the driver that draws [scene] on [canvas].
SceneViewDriver createDriver(Object canvas, Scene scene) =>
    SceneViewDriver(canvas as web.HTMLCanvasElement, scene);

/// Draws a scene on a canvas, with the input and picking a view asks for.
final class SceneViewDriver {
  SceneViewDriver(web.HTMLCanvasElement canvas, Scene scene)
    : _view = BrowserSceneView(canvas: canvas, scene: scene) {
    _input = BrowserCameraInput(_view);
    _nodePointer = BrowserNodePointer(_view);
  }

  final BrowserSceneView _view;
  late final BrowserCameraInput _input;
  late final BrowserNodePointer _nodePointer;
  BrowserScenePicker? _picker;

  set cameraBuilder(Camera Function(Duration elapsed)? value) =>
      _view.cameraBuilder = value;
  set onFrame(void Function(double deltaSeconds)? value) =>
      _view.onFrame = value;
  set onFrameShown(void Function()? value) => _view.onFrameShown = value;
  set pixelRatio(double? value) => _view.pixelRatio = value;
  set renderMode(SceneRenderMode value) => _view.renderMode = value;
  set settleFrames(int value) => _view.settleFrames = value;
  set maxFrameRate(double? value) => _view.maxFrameRate = value;
  set reducedMotionPolicy(ReducedMotionPolicy value) =>
      _view.reducedMotionPolicy = value;
  set onReducedMotionChanged(void Function(bool reducedMotion)? value) =>
      _view.onReducedMotionChanged = value;
  set cameraInput(bool value) => _input.enabled = value;

  /// Called when a camera controller starts or stops taking the canvas's
  /// input.
  set onTakesInputChanged(void Function(bool takesInput)? value) {
    _input.onControllerChanged = value == null
        ? null
        : () => value(_input.controller != null);
  }

  /// Sets what hears about the pointer. The picker exists only while
  /// something does.
  void setPointerCallbacks({
    void Function(ScenePointerEvent event)? onClick,
    void Function(ScenePointerEvent event)? onPointerMove,
  }) {
    if (onClick == null && onPointerMove == null) {
      _picker?.dispose();
      _picker = null;
      return;
    }
    (_picker ??= BrowserScenePicker(_view))
      ..onClick = onClick
      ..onPointerMove = onPointerMove;
  }

  Duration get elapsed => _view.elapsed;
  int get frameCount => _view.frameCount;
  bool get reducedMotion => _view.reducedMotion;
  Size2D get viewSize => _view.viewSize;
  Camera get activeCamera => _view.activeCamera;

  void start() => _view.start();
  void requestFrame({int? settleFrames}) =>
      _view.requestFrame(settleFrames: settleFrames);

  void dispose() {
    _picker?.dispose();
    _nodePointer.dispose();
    _input.dispose();
    _view.dispose();
  }
}

/// Writes [left] and [top] to [element] as a CSS translation, or hides it.
void placeElement(
  Object element,
  double? left,
  double? top, {
  double opacity = 1,
}) {
  final style = (element as web.HTMLElement).style;
  if (left == null || top == null || opacity <= 0) {
    style.visibility = 'hidden';
    return;
  }
  style.visibility = '';
  style.opacity = opacity >= 1 ? '' : '$opacity';
  style.transform = 'translate(-50%, -50%) translate(${left}px, ${top}px)';
}

/// Fetches [url], resolved against the document's base.
Future<Uint8List> fetchBytes(String url) async {
  final resolved = Uri.parse(web.document.baseURI).resolve(url).toString();
  final response = await web.window.fetch(resolved.toJS).toDart;
  if (!response.ok) {
    throw StateError('Fetching $resolved failed with ${response.status}.');
  }
  final buffer = await response.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}
