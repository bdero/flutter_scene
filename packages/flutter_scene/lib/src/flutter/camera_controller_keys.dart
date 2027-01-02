import 'package:flutter/services.dart';
import 'package:scene3d/scene.dart' show CameraController;

/// Flutter's key events for a [CameraController].
/// {@category Widgets}
extension CameraControllerKeyEvents on CameraController {
  /// Hands [event] to [CameraController.handleKey] by its physical key, and
  /// returns whether the controller consumed it.
  bool handleKeyEvent(KeyEvent event) => handleKey(
    event.physicalKey.usbHidUsage,
    down: event is! KeyUpEvent,
    repeat: event is KeyRepeatEvent,
  );
}
