/// Shows a scene on a plain web page, with no Flutter.
///
/// Web only. It imports `dart:js_interop`.
library;

export 'package:scene_core/browser.dart';

export 'src/animation/browser_scroll_clock.dart' show BrowserScrollClock;
export 'src/browser/browser_camera_input.dart' show BrowserCameraInput;
export 'src/browser/browser_scene_picker.dart' show BrowserScenePicker;
export 'src/browser/browser_scene_view.dart' show BrowserSceneView;
