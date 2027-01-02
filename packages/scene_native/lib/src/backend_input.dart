part of 'backend.dart';

/// Publishes the keyboard and mouse of every [SceneWindow] into an
/// [InputSystem], so an app reads actions as it does under any other host.
///
/// `Scene.attachInput` installs it. Key repeats are ignored, and every held
/// key and button is released when a window loses focus or closes, so none
/// sticks down.
// TODO(native-gamepads): publish gamepads.
// TODO(native-pointer-lock): hide and hold the pointer for a look action,
// and report its movement while held.
// TODO(native-input-side-buttons): the shims report three mouse buttons.
final class WindowInputSource extends InputSource implements _WindowObserver {
  WindowInputSource._();

  static final Expando<WindowInputSource> _installed = Expando();

  /// The source publishing into [system], added on the first call.
  static WindowInputSource ensure(InputSystem system) {
    final installed = _installed[system];
    if (installed != null) return installed;
    final source = _installed[system] = WindowInputSource._();
    system.addSource(source);
    return source;
  }

  /// Removes the source [ensure] added to [system].
  static void remove(InputSystem system) {
    final installed = _installed[system];
    if (installed == null) return;
    _installed[system] = null;
    system.removeSource(installed);
  }

  // The logical pixels one wheel step scrolls.
  static const double _pixelsPerStep = 100;

  static const _buttons = [
    MouseControl.left,
    MouseControl.right,
    MouseControl.middle,
  ];

  InputSink? _sink;
  InputDevice? _keyboard;
  InputDevice? _mouse;
  final Set<KeyControl> _heldKeys = {};
  final Set<MouseControl> _heldButtons = {};
  bool _pointerSeen = false;
  Object? _pointerWindow;
  int _pointerX = 0;
  int _pointerY = 0;

  @override
  void attach(InputSink sink) {
    _sink = sink;
    _keyboard = sink.connectDevice(DeviceKind.keyboard, name: 'Keyboard');
    _mouse = sink.connectDevice(DeviceKind.mouse, name: 'Mouse');
    SceneWindow._observers.add(this);
  }

  @override
  void detach() {
    SceneWindow._observers.remove(this);
    _releaseAll();
    final sink = _sink;
    if (_keyboard case final keyboard?) sink?.disconnectDevice(keyboard);
    if (_mouse case final mouse?) sink?.disconnectDevice(mouse);
    _keyboard = null;
    _mouse = null;
    _sink = null;
  }

  @override
  void _event(SceneWindow window, WindowEvent event) =>
      handle(event, window: window, pixelRatio: window.pixelRatio);

  /// Publishes what [event] reports, as if [window], whose display has
  /// [pixelRatio], had reported it. A window calls this itself.
  @visibleForTesting
  void handle(WindowEvent event, {Object? window, double pixelRatio = 1}) {
    final sink = _sink;
    final keyboard = _keyboard;
    final mouse = _mouse;
    if (sink == null || keyboard == null || mouse == null) return;
    switch (event) {
      case WindowKey(:final key?, :final down, repeat: false):
        if (down ? _heldKeys.add(key) : _heldKeys.remove(key)) {
          sink.publish(keyboard, key, down ? 1 : 0);
        }
      case WindowPointerButton(:final button, :final down, :final x, :final y):
        // A press says where the pointer is, which a drag then moves from.
        _pointerSeen = true;
        _pointerWindow = window;
        _pointerX = x;
        _pointerY = y;
        if (button >= _buttons.length) return;
        final control = _buttons[button];
        if (down ? _heldButtons.add(control) : _heldButtons.remove(control)) {
          sink.publish(mouse, control, down ? 1 : 0);
        }
      case WindowPointerMoved(:final x, :final y):
        // The first place the pointer is seen at in a window is no movement.
        if (_pointerSeen && identical(window, _pointerWindow)) {
          final dx = (x - _pointerX) / pixelRatio;
          final dy = (y - _pointerY) / pixelRatio;
          // Screen pixels grow downward and input reads +Y up.
          if (dx != 0 || dy != 0) {
            sink.publishDelta(mouse, MouseControl.delta, dx, -dy);
          }
        }
        _pointerSeen = true;
        _pointerWindow = window;
        _pointerX = x;
        _pointerY = y;
      case WindowScrolled(:final dx, :final dy):
        sink.publishDelta(
          mouse,
          MouseControl.scroll,
          dx * _pixelsPerStep,
          dy * _pixelsPerStep,
        );
      case WindowFocusChanged(focused: false):
        _releaseAll();
      default:
        break;
    }
  }

  @override
  void _closed(SceneWindow window) => _releaseAll();

  void _releaseAll() {
    final sink = _sink;
    if (_keyboard case final keyboard? when sink != null) {
      for (final key in _heldKeys) {
        sink.publish(keyboard, key, 0);
      }
    }
    if (_mouse case final mouse? when sink != null) {
      for (final button in _heldButtons) {
        sink.publish(mouse, button, 0);
      }
    }
    _heldKeys.clear();
    _heldButtons.clear();
    _pointerSeen = false;
    _pointerWindow = null;
  }
}

/// Connects a [Scene] to input.
extension SceneInput on Scene {
  /// Advances [system] (default [InputSystem.instance]) with this scene's
  /// ticks, publishes every window's keyboard and mouse into it, and makes
  /// the system's default player the one `Node.playerInput` finds.
  ///
  /// Returns the installed host. Pass it to [Scene.removeTickListener] to
  /// detach.
  InputHost attachInput([InputSystem? system]) {
    final resolved = system ?? InputSystem.instance;
    WindowInputSource.ensure(resolved);
    return InputHost.attach(this, resolved);
  }
}
