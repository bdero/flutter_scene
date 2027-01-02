import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/dev/dev_build.dart';
import 'package:scene_3d/src/dev/dev_error.dart';
import 'package:scene_3d/src/dev/dev_host.dart';
import 'package:scene_3d/src/dev/dev_service.dart';
import 'package:scene_3d/src/scene.dart';

import 'dev_file_stub.dart' if (dart.library.io) 'dev_file_io.dart';
import 'dev_keyboard.dart';
import 'dev_pointer.dart';

/// One mounted `SceneView`, as the dev service sees it.
final class FlutterSceneDevView implements SceneDevView {
  FlutterSceneDevView._({
    required BuildContext context,
    required Scene Function() scene,
    required Camera? Function() camera,
    required bool Function() presentsToDomCanvas,
    required this.requestFrame,
  }) : _context = context,
       _scene = scene,
       _camera = camera,
       _presentsToDomCanvas = presentsToDomCanvas;

  final BuildContext _context;
  final Scene Function() _scene;
  final Camera? Function() _camera;
  final bool Function() _presentsToDomCanvas;

  /// Asks the view to draw its next frame, waking one that sleeps between
  /// changes.
  final VoidCallback requestFrame;

  @override
  Scene get scene => _scene();

  @override
  Camera? get camera => _camera();

  RenderBox? get _box {
    if (!_context.mounted) return null;
    final object = _context.findRenderObject();
    if (object is! RenderBox || !object.attached || !object.hasSize) {
      return null;
    }
    return object;
  }

  /// The render view the widget is in.
  RenderView? get renderView {
    RenderObject? object = _box;
    while (object != null && object is! RenderView) {
      object = object.parent;
    }
    return object is RenderView ? object : null;
  }

  /// The view's box in its Flutter view, in logical pixels.
  Rect get globalRect {
    final box = _box;
    if (box == null) return Rect.zero;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  /// [local], a position in the view, in its Flutter view's coordinates.
  Offset localToGlobal(Offset local) => _box?.localToGlobal(local) ?? local;

  @override
  double get width => _box?.size.width ?? 0;

  @override
  double get height => _box?.size.height ?? 0;

  @override
  double get pixelRatio => renderView?.flutterView.devicePixelRatio ?? 1;

  @override
  double get originX => globalRect.left;

  @override
  double get originY => globalRect.top;

  @override
  String? get captureBlocker {
    // TODO(dev-service): capture a view that presents to its own canvas by
    // reading that canvas, and compose it under the Flutter frame for app
    // captures.
    if (_presentsToDomCanvas()) {
      return 'The view presents to its own canvas '
          '(ScenePresentation.domCanvas), which the Flutter frame does not '
          'hold. Use ScenePresentation.flutterCanvas to capture it.';
    }
    if (_box == null) return 'The view is not laid out.';
    return null;
  }
}

/// The dev service's Flutter host. It lists mounted views, forces frames,
/// reads the composited frame back, and injects pointer and key input.
/// Only builds with [kSceneDevService] mount views in it.
final class FlutterSceneDevHost implements SceneDevHost {
  FlutterSceneDevHost._();

  /// The process-wide host.
  static final FlutterSceneDevHost instance = FlutterSceneDevHost._();

  final List<FlutterSceneDevView> _views = [];

  /// How long [pumpFrame] waits for a frame.
  Duration frameTimeout = const Duration(seconds: 2);

  /// Replaces forced frames, for tests that pump their own.
  @visibleForTesting
  Future<void> Function()? debugFrame;

  /// Replaces wall-clock waits, for tests on a fake clock.
  @visibleForTesting
  Future<void> Function(Duration)? debugDelay;

  late final DevPointerInjector _pointer = DevPointerInjector(
    delay: _delay,
    frame: pumpFrame,
  );
  late final DevKeyInjector _keys = DevKeyInjector(delay: _delay);

  Future<void> _delay(Duration duration) =>
      (debugDelay ?? Future<void>.delayed)(duration);

  /// Registers a mounted view and, the first time, installs this host in
  /// the dev service. Returns the handle to pass to [unmount].
  FlutterSceneDevView mount({
    required BuildContext context,
    required Scene Function() scene,
    required Camera? Function() camera,
    required bool Function() presentsToDomCanvas,
    required VoidCallback requestFrame,
  }) {
    final view = FlutterSceneDevView._(
      context: context,
      scene: scene,
      camera: camera,
      presentsToDomCanvas: presentsToDomCanvas,
      requestFrame: requestFrame,
    );
    _views.add(view);
    if (SceneDevService.enabled) SceneDevService.instance.host ??= this;
    return view;
  }

  /// Forgets a view that is going away.
  void unmount(FlutterSceneDevView view) => _views.remove(view);

  @override
  List<SceneDevView> get views => List.unmodifiable(_views);

  @override
  Future<bool> pumpFrame() async {
    for (final view in _views) {
      view.requestFrame();
    }
    final override = debugFrame;
    if (override != null) {
      await override();
      return true;
    }
    final binding = SchedulerBinding.instance;
    // Forced, since a hidden app disables frames and a plain scheduleFrame
    // would never land.
    binding.scheduleForcedFrame();
    try {
      await binding.endOfFrame.timeout(frameTimeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  FlutterSceneDevView _own(SceneDevView view) {
    if (view is FlutterSceneDevView && _views.contains(view)) return view;
    throw const SceneDevException(
      SceneDevException.notFound,
      'The view is no longer mounted.',
      hint: 'scenes lists the mounted views.',
    );
  }

  // The render view of the app's main Flutter view.
  RenderView _appView() {
    final views = RendererBinding.instance.renderViews;
    final implicit = PlatformDispatcher.instance.implicitView?.viewId;
    for (final view in views) {
      if (view.flutterView.viewId == implicit) return view;
    }
    if (views.isNotEmpty) return views.first;
    throw const SceneDevException(
      SceneDevException.notReady,
      'The app has no Flutter view yet.',
    );
  }

  @override
  Future<SceneDevCapture> capture({
    SceneDevView? view,
    int? maxSize,
    bool png = true,
    bool rgba = false,
  }) async {
    final own = view == null ? null : _own(view);
    final blocker = own?.captureBlocker;
    if (blocker != null) {
      throw SceneDevException(
        SceneDevException.unsupported,
        'The view cannot be captured.',
        hint: blocker,
      );
    }
    final renderView = own?.renderView ?? _appView();
    final flutterView = renderView.flutterView;
    // The root layer applies the device pixel ratio, so its bounds are
    // physical pixels and a ratio of 1 gives a 1 to 1 image.
    // debugLayer is null outside debug builds.
    // ignore: invalid_use_of_protected_member
    final layer = renderView.layer;
    if (layer is! OffsetLayer) {
      throw const SceneDevException(
        SceneDevException.notReady,
        'The Flutter view has not painted a frame.',
      );
    }
    final dpr = flutterView.devicePixelRatio;
    var bounds = Offset.zero & flutterView.physicalSize;
    if (own != null) {
      // The whole box, so image pixels map to view positions even when part
      // of the view is outside the window.
      // TODO(dev-service): a rotated or skewed view is captured as its
      // bounding box, so annotations and positions do not line up with it.
      final rect = own.globalRect;
      bounds = Rect.fromLTRB(
        (rect.left * dpr).roundToDouble(),
        (rect.top * dpr).roundToDouble(),
        (rect.right * dpr).roundToDouble(),
        (rect.bottom * dpr).roundToDouble(),
      );
    }
    if (bounds.width < 1 || bounds.height < 1) {
      throw const SceneDevException(
        SceneDevException.notReady,
        'There is nothing to capture.',
        hint: 'The view has no area.',
      );
    }
    final scale = maxSize == null
        ? 1.0
        : math.min(1.0, maxSize / math.max(bounds.width, bounds.height));
    final image = await layer.toImage(bounds, pixelRatio: scale);
    try {
      Future<Uint8List> bytes(ui.ImageByteFormat format) async {
        final data = await image.toByteData(format: format);
        if (data == null) {
          throw const SceneDevException(
            SceneDevException.failed,
            'The frame could not be read back.',
          );
        }
        return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      }

      return SceneDevCapture(
        width: image.width,
        height: image.height,
        pixelRatio: dpr * scale,
        png: png ? await bytes(ui.ImageByteFormat.png) : null,
        rgba: rgba ? await bytes(ui.ImageByteFormat.rawStraightRgba) : null,
      );
    } finally {
      image.dispose();
    }
  }

  @override
  Future<void> writeFile(String path, Uint8List bytes) =>
      writeDevFile(path, bytes);

  @override
  Future<void> pointer(SceneDevPointer gesture) async {
    final own = gesture.view == null ? null : _own(gesture.view!);
    final flutterView = (own?.renderView ?? _appView()).flutterView;
    Offset global(double x, double y) {
      final local = Offset(x, y);
      return own?.localToGlobal(local) ?? local;
    }

    final viewId = flutterView.viewId;
    final at = global(gesture.x, gesture.y);
    switch (gesture.action) {
      case SceneDevPointerAction.tap:
        await _pointer.tap(
          viewId,
          at,
          buttons: DevPointerInjector.buttonsFor(gesture.button),
          count: gesture.count,
          hold: gesture.hold,
        );
      case SceneDevPointerAction.drag:
        await _pointer.drag(
          viewId,
          at,
          global(gesture.toX!, gesture.toY!),
          buttons: DevPointerInjector.buttonsFor(gesture.button),
          steps: gesture.steps,
          duration: gesture.duration,
        );
      case SceneDevPointerAction.scroll:
        await _pointer.scroll(
          viewId,
          at,
          Offset(gesture.deltaX, gesture.deltaY),
        );
    }
  }

  @override
  Future<bool> key(SceneDevKey key) {
    if (!DevKeyInjector.isSupported) {
      throw const SceneDevException(
        SceneDevException.unsupported,
        'Key injection is not supported on the web.',
        hint: 'Expose the action as a SceneDevCommand and call that.',
      );
    }
    return switch (key.action) {
      SceneDevKeyAction.tap => _keys.tap(key.chord),
      SceneDevKeyAction.press => _keys.press(key.chord),
      SceneDevKeyAction.release => _keys.release(key.chord),
    };
  }
}
