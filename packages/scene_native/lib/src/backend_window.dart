part of 'backend.dart';

/// Something a [SceneWindow] reports. Positions are in physical pixels from
/// the window's top left.
sealed class WindowEvent {
  const WindowEvent();
}

/// The window's drawable changed size, or moved to a display of another
/// density.
final class WindowResized extends WindowEvent {
  const WindowResized(this.width, this.height, this.pixelRatio);
  final int width;
  final int height;
  final double pixelRatio;
}

/// The user asked to close the window.
final class WindowCloseRequested extends WindowEvent {
  const WindowCloseRequested();
}

/// The window gained or lost keyboard focus.
final class WindowFocusChanged extends WindowEvent {
  const WindowFocusChanged({required this.focused});
  final bool focused;
}

/// A key went down or up.
final class WindowKey extends WindowEvent {
  const WindowKey({
    required this.down,
    required this.key,
    required this.keyCode,
    required this.scanCode,
    required this.repeat,
  });
  final bool down;

  /// The key by its place on the keyboard, the same on every platform and
  /// layout, such as `Keys.keyW`. Null for a key the platform reports that
  /// has no such name.
  final KeyControl? key;

  /// The platform's own code for the key.
  final int keyCode;
  final int scanCode;
  final bool repeat;
}

// The key a platform's codes name, by its USB HID usage.
KeyControl? _keyOf(int keyCode, int scanCode) {
  // TODO(native-input-linux): map the codes a Linux window reports.
  final usage = Platform.isMacOS
      ? kMacKeyUsages[keyCode]
      : Platform.isWindows
      ? kWindowsKeyUsages[scanCode]
      : null;
  return usage == null ? null : KeyControl(usage);
}

// Sees what every window reports, ahead of the window's own listener.
abstract interface class _WindowObserver {
  void _event(SceneWindow window, WindowEvent event);
  void _closed(SceneWindow window);
}

/// Text was typed.
final class WindowText extends WindowEvent {
  const WindowText(this.text);
  final String text;
}

/// The pointer moved.
final class WindowPointerMoved extends WindowEvent {
  const WindowPointerMoved(this.x, this.y);
  final int x;
  final int y;
}

/// A pointer button went down or up. [button] is 0 for the left button, 1
/// for the right and 2 for the middle.
final class WindowPointerButton extends WindowEvent {
  const WindowPointerButton({
    required this.button,
    required this.down,
    required this.x,
    required this.y,
  });
  final int button;
  final bool down;
  final int x;
  final int y;
}

/// The wheel turned, in steps, positive away from the user and to the right.
final class WindowScrolled extends WindowEvent {
  const WindowScrolled(this.dx, this.dy, this.x, this.y);
  final double dx;
  final double dy;
  final int x;
  final int y;
}

const int _eventWords = 5;
const int _eventCapacity = _eventWords * 256;

Future<void>? _ownerWatch;

// Has another isolate end the process when an error kills this one.
//
// On macOS a window lives on the thread the Dart runtime waits on for the
// program to end, and an open window keeps that thread busy. An isolate an
// uncaught error has killed can no longer close its windows, so without
// this the process would stay, showing a window nothing draws in. Dart
// leaves reporting to whoever listens for the error, so the watcher prints
// it and exits as the runtime would have.
Future<void> _watchOwner() => _ownerWatch ??= () async {
  if (!Platform.isMacOS) return;
  final ready = ReceivePort();
  await Isolate.spawn(_exitOnError, ready.sendPort);
  Isolate.current.addErrorListener(await ready.first as SendPort);
}();

void _exitOnError(SendPort ready) {
  final errors = RawReceivePort((Object? message) {
    final [error, stack] = message as List<Object?>;
    stderr.writeln('Unhandled exception:\n$error\n${stack ?? ''}');
    exit(255);
  });
  ready.send(errors.sendPort);
}

/// A window on the desktop the engine draws to, with no Flutter.
///
/// Events arrive while [nextFrame] is awaited, which a `NativeSceneView`
/// does every frame.
final class SceneWindow {
  SceneWindow._(this._device, this._id) {
    _readMetrics();
  }

  /// Opens a window whose drawable is [width] by [height] logical pixels.
  /// Call `installNativeHost` first. Throws an [UnsupportedError] where the
  /// platform has no window yet.
  static Future<SceneWindow> open({
    String title = 'Scene',
    int width = 1280,
    int height = 720,
  }) async {
    final host = gpuHost;
    if (host is! NativeGpuHost) {
      throw StateError('Call installNativeHost before opening a window.');
    }
    await host._backend.initialize();
    await _watchOwner();
    final device = host._backend.device;
    final name = title.toNativeUtf8();
    try {
      final id = snWindowCreate(
        device.handle,
        name,
        width,
        height,
        device._error,
        _errorCapacity,
      );
      if (id == 0) {
        throw UnsupportedError('Could not open a window. ${device._lastError}');
      }
      return SceneWindow._(device, id);
    } finally {
      malloc.free(name);
    }
  }

  final NativeDevice _device;
  final int _id;
  final Pointer<Uint32> _words = malloc<Uint32>(_eventCapacity);
  late final _WindowPresenter _presenter = _WindowPresenter(this);
  bool _open = true;
  int _width = 0;
  int _height = 0;
  double _pixelRatio = 1;
  bool _focused = false;
  bool _minimized = false;
  bool _frameReady = false;
  Completer<void>? _wake;
  int _waitToken = 0;
  int _highSurrogate = 0;

  static final List<_WindowObserver> _observers = [];

  /// Called with each event, before the window acts on it.
  void Function(WindowEvent event)? onEvent;

  /// Whether the window closes itself when the user asks. Turn it off to
  /// ask first, and call [close] on a [WindowCloseRequested].
  bool closesWhenAsked = true;

  /// Whether the window is still open.
  bool get isOpen => _open;

  /// The drawable's width in physical pixels.
  int get width => _width;

  /// The drawable's height in physical pixels.
  int get height => _height;

  /// Physical pixels per logical pixel on the window's display.
  double get pixelRatio => _pixelRatio;

  /// Whether the window has keyboard focus.
  bool get isFocused => _focused;

  /// Whether the window is minimized, when nothing is drawn.
  bool get isMinimized => _minimized;

  /// Where a scene shows its frames in this window.
  ViewPresenter get presenter => _presenter;

  /// How many new frames have been shown. A frame shown again while a scene
  /// waits on a resource is not counted.
  int get framesShown => _presenter._framesShown;

  /// How many times a frame was handed to the display, new or shown again.
  int get presentCount => _presenter._presents;

  void _readMetrics() {
    snWindowMetrics(_device.handle, _id, _words);
    _width = _words[0];
    _height = _words[1];
    _pixelRatio = _words[2] / 96;
    _focused = _words[3] != 0;
    _frameReady = _words[4] != 0;
    _minimized = _words[5] != 0;
  }

  /// Completes with true when the display can take another frame, having
  /// delivered the events that arrived meanwhile, or with false once the
  /// window is closed.
  Future<bool> nextFrame() async {
    if (_wake != null) {
      throw StateError('A frame is already awaited on this window.');
    }
    try {
      while (_open) {
        final wake = _wake = Completer<void>();
        _waitToken = _device._awaitCallback(
          (callback, token) =>
              snWindowWait(_device.handle, _id, callback, token),
          (_) => wake.complete(),
        );
        await wake.future;
        _waitToken = 0;
        if (!_open) break;
        _deliverEvents();
        if (!_open) break;
        _readMetrics();
        if (_frameReady) return true;
      }
      return false;
    } finally {
      _wake = null;
    }
  }

  void _deliverEvents() {
    for (;;) {
      final count = snWindowPoll(_device.handle, _id, _words, _eventCapacity);
      // The handler may close the window, which frees the words.
      final words = Uint32List.fromList(_words.asTypedList(count));
      for (var at = 0; at + _eventWords <= count; at += _eventWords) {
        final event = _decode(words, at);
        if (event == null) continue;
        for (final observer in _observers.toList()) {
          observer._event(this, event);
        }
        onEvent?.call(event);
        if (!_open) return;
        if (event is WindowCloseRequested && closesWhenAsked) {
          close();
          return;
        }
      }
      if (count < _eventCapacity) return;
    }
  }

  WindowEvent? _decode(Uint32List words, int at) {
    int signed(int index) => words[at + index].toSigned(32);
    switch (words[at]) {
      case 1:
        return WindowResized(words[at + 1], words[at + 2], words[at + 3] / 96);
      case 2:
        return const WindowCloseRequested();
      case 3:
        return WindowFocusChanged(focused: words[at + 1] != 0);
      case 4:
        return WindowKey(
          down: words[at + 1] != 0,
          key: _keyOf(words[at + 2], words[at + 3]),
          keyCode: words[at + 2],
          scanCode: words[at + 3],
          repeat: words[at + 4] != 0,
        );
      case 5:
        // Text arrives in UTF-16, so a character past the basic plane is
        // two events.
        final unit = words[at + 1];
        if (unit >= 0xD800 && unit < 0xDC00) {
          _highSurrogate = unit;
          return null;
        }
        final high = _highSurrogate;
        _highSurrogate = 0;
        return WindowText(
          String.fromCharCodes([
            if (high != 0 && unit >= 0xDC00 && unit < 0xE000) high,
            unit,
          ]),
        );
      case 6:
        return WindowPointerMoved(signed(1), signed(2));
      case 7:
        return WindowPointerButton(
          button: words[at + 1],
          down: words[at + 2] != 0,
          x: signed(3),
          y: signed(4),
        );
      case 8:
        return WindowScrolled(
          signed(1) / 120,
          signed(2) / 120,
          signed(3),
          signed(4),
        );
    }
    return null;
  }

  /// Closes the window. A pending [nextFrame] completes with false.
  void close() {
    if (!_open) return;
    _open = false;
    snWindowDestroy(_device.handle, _id);
    if (_waitToken != 0) _device._forget(_waitToken);
    _waitToken = 0;
    malloc.free(_words);
    final wake = _wake;
    if (wake != null && !wake.isCompleted) wake.complete();
    for (final observer in _observers.toList()) {
      observer._closed(this);
    }
  }
}

// Shows one view, pixel for pixel from the window's top left.
// TODO(native-multi-view): a frame with several screen views shows only its
// first. Composite them in the window.
final class _WindowPresenter implements ViewPresenter {
  _WindowPresenter(this._window);

  final SceneWindow _window;
  int _framesShown = 0;
  int _presents = 0;
  Texture? _shown;

  @override
  Rect2D get bounds => Rect2D.fromLTWH(
    0,
    0,
    _window._width / _window._pixelRatio,
    _window._height / _window._pixelRatio,
  );

  @override
  void present(
    Texture texture,
    int viewIndex,
    Rect2D source,
    Rect2D destination,
    SamplingQuality quality,
  ) {
    if (viewIndex != 0 || !_window._open) return;
    // A scene waiting on something it draws with shows its last frame again,
    // which is the same texture.
    if (!identical(texture, _shown)) {
      _shown = texture;
      _framesShown++;
    }
    final device = _window._device;
    final stream = device._takeStream();
    try {
      stream
        ..begin(Op.present)
        ..u32(_window._id)
        ..u32((texture as NativeTexture)._id)
        ..end();
      device._submit(stream, null);
    } finally {
      device._giveStream(stream);
    }
    _presents++;
    _window._frameReady = false;
  }
}
