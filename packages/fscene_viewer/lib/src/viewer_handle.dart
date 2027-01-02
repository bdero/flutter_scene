import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene3d/browser.dart';
import 'package:scene3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

import 'model_export.dart' deferred as writers;

/// What a viewer calls back on the element that owns it.
extension type ViewerCallbacks._(JSObject _) implements JSObject {
  external void cameraChanged();
  external void frameShown();
}

/// A camera as the JavaScript API writes it, with angles in degrees.
extension type CameraLiteral._(JSObject _) implements JSObject {
  external factory CameraLiteral({
    double azimuth,
    double elevation,
    double distance,
    JSArray<JSNumber> target,
    double fieldOfView,
  });

  external double? get azimuth;
  external double? get elevation;
  external double? get distance;
  external JSArray<JSNumber>? get target;
  external double? get fieldOfView;
}

/// A point on the model as the JavaScript API writes it.
extension type PointLiteral._(JSObject _) implements JSObject {
  external factory PointLiteral({
    JSArray<JSNumber> position,
    JSArray<JSNumber> normal,
    String node,
  });

  external JSArray<JSNumber> get position;
  external JSArray<JSNumber>? get normal;
  external String? get node;
}

/// Where a point sits on the canvas.
extension type PlacementLiteral._(JSObject _) implements JSObject {
  external factory PlacementLiteral({double x, double y, double opacity});
}

/// What to hand to the phone's augmented reality viewer.
extension type ArLiteral._(JSObject _) implements JSObject {
  external String? get glb;
  external String? get usdz;
  external String? get title;
  external String? get link;
  external bool get resizable;
  external bool get onWalls;
}

/// One `<fscene-viewer>`'s engine half, called from its JavaScript.
///
/// Names here are the contract with `js/fscene-viewer.js`, which ships in the
/// same package, and not public API.
@JSExport()
final class ViewerHandle {
  ViewerHandle(web.HTMLCanvasElement canvas, ViewerCallbacks callbacks)
    : _viewer = BrowserModelViewer(
        canvas,
        onCameraChanged: () => callbacks.cameraChanged(),
        onFrameShown: () => callbacks.frameShown(),
      );

  final BrowserModelViewer _viewer;

  // ----- loading -----

  /// Loads the model at [url]. Resolves to whether it is shown, false when
  /// another load took over.
  JSPromise<JSBoolean> load(String url, JSFunction onProgress) => _viewer
      .show(_UrlModelSource(url, onProgress))
      .then((shown) => shown.toJS)
      .toJS;

  void dispose() => _viewer.dispose();

  /// Lights the model with the image at [url], or with the built-in studio
  /// for null.
  JSPromise<JSAny?> setEnvironment(String? url) => _setEnvironment(url).toJS;

  int _environmentGeneration = 0;

  Future<void> _setEnvironment(String? url) async {
    final generation = ++_environmentGeneration;
    final EnvironmentMap? environment;
    if (url == null) {
      environment = null;
    } else {
      final bytes = await _fetch(url);
      environment = url.split('?').first.endsWith('.ktx2')
          ? await EnvironmentMap.fromKtx2Bytes(bytes)
          : await EnvironmentMap.fromEquirectImageBytes(
              bytes: bytes,
              maxWidth: 2048,
            );
    }
    if (generation != _environmentGeneration) return;
    _viewer.scene.environment = environment;
    _viewer.view.requestFrame();
  }

  static Future<Uint8List> _fetch(String url) async {
    final response = await web.window.fetch(url.toJS).toDart;
    if (!response.ok) throw StateError('$url answered ${response.status}');
    return (await response.arrayBuffer().toDart).toDart.asUint8List();
  }

  // ----- look -----

  void setExposure(double value) {
    _viewer.scene.exposure = value;
    _viewer.view.requestFrame();
  }

  /// Takes the operator named [name], and keeps the default for null and for
  /// an unknown name.
  void setToneMapping(String? name) {
    _viewer.scene.toneMapping = ToneMappingMode.values.firstWhere(
      (mode) => mode.name.toLowerCase() == name?.replaceAll('-', ''),
      orElse: () => ToneMappingMode.pbrNeutral,
    );
    _viewer.view.requestFrame();
  }

  void setGroundShadow(bool value) => _viewer.groundShadow = value;

  void setInput(bool orbit, bool zoom, bool pan, bool keyboard, String wheel) {
    _viewer.orbit
      ..orbitEnabled = orbit
      ..zoomEnabled = zoom
      ..panEnabled = pan
      ..keyboardEnabled = keyboard;
    _viewer.input.wheelZoom = switch (wheel) {
      'always' => WheelZoom.always,
      'never' => WheelZoom.never,
      _ => WheelZoom.withModifier,
    };
  }

  void setAutoRotate(bool on, double degreesPerSecond, double delayMs) {
    _viewer.orbit
      ..autoRotateSpeed = degreesPerSecond * degrees2Radians
      ..autoRotateDelay = Duration(milliseconds: delayMs.round());
    _viewer.autoRotate = on;
  }

  // ----- camera -----

  void setInitialCamera(CameraLiteral? camera) =>
      _viewer.initialView = _viewOf(camera);

  CameraLiteral getCamera() {
    final view = _viewer.camera;
    return CameraLiteral(
      azimuth: view.azimuth * radians2Degrees,
      elevation: view.polar * radians2Degrees,
      distance: view.distance!,
      target: _listOf(view.target!),
      fieldOfView: view.fovRadiansY! * radians2Degrees,
    );
  }

  void jumpTo(CameraLiteral camera) => _viewer.jumpTo(_viewOf(camera));

  void animateTo(CameraLiteral camera, double? durationMs) => _viewer.animateTo(
    _viewOf(camera),
    duration: durationMs == null
        ? null
        : Duration(milliseconds: durationMs.round()),
  );

  void reframe() => _viewer.reframe();

  static ModelView _viewOf(CameraLiteral? camera) {
    const view = ModelView();
    if (camera == null) return view;
    final target = camera.target;
    double? radiansOf(double? degrees) =>
        degrees == null ? null : degrees * degrees2Radians;
    return view.copyWith(
      azimuth: radiansOf(camera.azimuth),
      polar: radiansOf(camera.elevation),
      distance: camera.distance,
      target: target == null ? null : _vectorOf(target),
      fovRadiansY: radiansOf(camera.fieldOfView),
    );
  }

  // ----- the model -----

  JSArray<JSString> getVariants() => _strings(_viewer.variants);
  String? getVariant() => _viewer.variant;
  void setVariant(String? name) => _viewer.variant = name;

  JSArray<JSString> getAnimations() => _strings(_viewer.animations);
  String? getPlaying() => _viewer.playing;
  bool play(String? name, bool loop) => _viewer.play(name: name, loop: loop);
  void stop() => _viewer.stop();

  // ----- points -----

  /// Where [point] sits on the canvas, or null while it is hidden.
  PlacementLiteral? place(PointLiteral point) {
    final normal = point.normal;
    final placement = _viewer.place(
      _vectorOf(point.position),
      normal: normal == null ? null : _vectorOf(normal),
      nodeName: point.node,
    );
    final position = placement.position;
    if (position == null || !placement.isVisible) return null;
    return PlacementLiteral(
      x: position.x,
      y: position.y,
      opacity: placement.opacity,
    );
  }

  /// The point of the model at [x], [y] on the canvas, in the space a hotspot
  /// is written in, or null over the background.
  PointLiteral? pick(double x, double y) {
    final hit = _viewer.pick(Vector2(x, y)).hit;
    final model = _viewer.model;
    if (hit == null || model == null) return null;
    final inverse = Matrix4.inverted(model.globalTransform);
    return PointLiteral(
      position: _listOf(inverse.transformed3(hit.worldPoint)),
      normal: _listOf(inverse.rotated3(hit.worldNormal)..normalize()),
      node: hit.node.name,
    );
  }

  // ----- capture, export, augmented reality -----

  /// Draws a frame and runs [onFrame] in the same task, while the canvas
  /// still holds it.
  void afterNextFrame(JSFunction onFrame) {
    final shown = _viewer.onFrameShown;
    _viewer
      ..onFrameShown = () {
        _viewer.onFrameShown = shown;
        shown?.call();
        onFrame.callAsFunction();
      }
      ..view.requestFrame();
  }

  /// The model as it stands, as the bytes of a `glb` or a `usdz`.
  JSPromise<JSUint8Array> exportModel(String format) => () async {
    final model = _viewer.model;
    if (model == null) throw StateError('No model is shown yet.');
    await writers.loadLibrary();
    return (await writers.exportModel(model, format)).toJS;
  }().toJS;

  /// The augmented reality viewer this phone has, or null.
  String? arViewer() => browserArViewer()?.name;

  bool openAr(ArLiteral model) {
    Uri? address(String? url) => url == null ? null : Uri.parse(url);
    return openInBrowserAr(
      ArModel(
        glb: address(model.glb),
        usdz: address(model.usdz),
        title: model.title,
        link: address(model.link),
        resizable: model.resizable,
        onWalls: model.onWalls,
      ),
    );
  }

  static JSArray<JSString> _strings(List<String> values) =>
      [for (final value in values) value.toJS].toJS;

  static JSArray<JSNumber> _listOf(Vector3 v) =>
      [v.x.toJS, v.y.toJS, v.z.toJS].toJS;

  static Vector3 _vectorOf(JSArray<JSNumber> list) {
    final values = list.toDart;
    double at(int i) => i < values.length ? values[i].toDartDouble : 0.0;
    return Vector3(at(0), at(1), at(2));
  }
}

const double degrees2Radians = math.pi / 180;
const double radians2Degrees = 180 / math.pi;

// Reports the download, which is what a visitor waits on.
final class _UrlModelSource extends NetworkModelSource {
  const _UrlModelSource(super.url, this._onProgress);

  final JSFunction _onProgress;

  @override
  Future<Uint8List> load() {
    final bytes = super.load();
    final progress = loadProgress;
    void report() => _onProgress.callAsFunction(null, progress?.value?.toJS);
    progress?.addListener(report);
    return bytes.whenComplete(() => progress?.removeListener(report));
  }
}
