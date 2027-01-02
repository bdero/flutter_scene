import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';

import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/scene.dart';

/// A mounted view of a scene, as the platform presents it.
@internal
abstract interface class SceneDevView {
  /// The scene the view renders.
  Scene get scene;

  /// The camera of the last frame, or null when the view has not drawn one
  /// or draws several.
  Camera? get camera;

  /// Logical width.
  double get width;

  /// Logical height.
  double get height;

  /// Physical pixels per logical pixel of the frame the view is composited
  /// into.
  double get pixelRatio;

  /// Left edge within the app view, in logical pixels.
  double get originX;

  /// Top edge within the app view, in logical pixels.
  double get originY;

  /// Why the view cannot be captured, or null when it can.
  String? get captureBlocker;
}

/// A captured frame.
@internal
final class SceneDevCapture {
  /// Creates a capture of [width] by [height] physical pixels.
  const SceneDevCapture({
    required this.width,
    required this.height,
    required this.pixelRatio,
    this.png,
    this.rgba,
  });

  /// Image width in pixels.
  final int width;

  /// Image height in pixels.
  final int height;

  /// Image pixels per logical pixel.
  final double pixelRatio;

  /// The PNG file, when asked for.
  final Uint8List? png;

  /// Straight RGBA bytes in row order, when asked for.
  final Uint8List? rgba;
}

/// What a pointer does.
@internal
enum SceneDevPointerAction { tap, drag, scroll }

/// One pointer gesture. Positions are logical pixels, relative to [view], or
/// to the app view when [view] is null.
@internal
final class SceneDevPointer {
  /// Creates a gesture at ([x], [y]).
  const SceneDevPointer({
    required this.action,
    required this.x,
    required this.y,
    this.view,
    this.toX,
    this.toY,
    this.deltaX = 0,
    this.deltaY = 0,
    this.duration = const Duration(milliseconds: 300),
    this.steps = 20,
    this.hold = const Duration(milliseconds: 60),
    this.count = 1,
    this.button = 'primary',
  });

  final SceneDevPointerAction action;
  final SceneDevView? view;
  final double x;
  final double y;

  /// Where a drag ends.
  final double? toX;
  final double? toY;

  /// How far a scroll moves.
  final double deltaX;
  final double deltaY;

  /// How long a drag takes, over [steps] moves.
  final Duration duration;
  final int steps;

  /// How long each tap stays down.
  final Duration hold;

  /// Taps in a row.
  final int count;

  /// `primary`, `secondary` or `middle`.
  final String button;
}

/// What a key request does with its keys.
@internal
enum SceneDevKeyAction { tap, press, release }

/// A key chord such as `ctrl+z`, pressed and released or held.
@internal
final class SceneDevKey {
  /// Creates a request for [chord].
  const SceneDevKey(this.chord, {this.action = SceneDevKeyAction.tap});

  /// Key names joined by `+`, modifiers first.
  final String chord;

  final SceneDevKeyAction action;
}

/// What the dev service needs from the platform that presents scenes.
@internal
abstract interface class SceneDevHost {
  /// The mounted views, in mount order.
  List<SceneDevView> get views;

  /// Forces one frame and completes at its end. Returns false when no frame
  /// arrived.
  Future<bool> pumpFrame();

  /// Captures the last composited frame of [view], or of the whole app view
  /// when [view] is null. [maxSize] caps the long edge in pixels.
  Future<SceneDevCapture> capture({
    SceneDevView? view,
    int? maxSize,
    bool png = true,
    bool rgba = false,
  });

  /// Writes [bytes] to [path] on the device the app runs on.
  Future<void> writeFile(String path, Uint8List bytes);

  /// Performs [gesture] as a real pointer device would.
  Future<void> pointer(SceneDevPointer gesture);

  /// Sends [key] as a hardware keyboard would. Returns whether the app
  /// handled it.
  Future<bool> key(SceneDevKey key);
}
