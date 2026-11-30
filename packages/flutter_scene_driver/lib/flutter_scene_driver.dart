/// An in-process UI driver. Injects pointer, scroll, trackpad, key, and text
/// input where the platform delivers it, finds widgets across views, and
/// captures each view, so an agent can operate a running app without
/// touching the OS cursor, keyboard focus, or window order.
library;

export 'src/capture.dart' show ViewCapture, captureView, renderViews;
export 'src/driver.dart' show DriverError, DriverTool, UiDriver;
export 'src/finder.dart' show UiMatch, UiQuery, findAll;
export 'src/frames.dart' show DriverTiming, SettleResult, pumpFrame, settle;
export 'src/keyboard.dart' show KeyInjector, KeySpecError;
export 'src/pointer.dart' show PointerInjector;
export 'src/text.dart' show NoFocusedTextField, TextInjector;
