import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_scene/scene.dart';

/// Whether this run can render scenes.
///
/// False on the web, where the WebGL2 shim exists but `flutter test` serves
/// no built shader bundles, so `Scene.initializeStaticResources` never
/// completes.
///
/// Call it from `main`, not inside `testWidgets`. The `Scene` it builds starts
/// the static load, and one started on a test's fake clock never finishes
/// for a later `tester.runAsync(Scene.initializeStaticResources)`.
bool gpuAvailable() {
  if (kIsWeb) return false;
  try {
    Scene();
    return true;
  } catch (_) {
    return false;
  }
}
