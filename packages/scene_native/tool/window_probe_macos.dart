import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// Drives the probe's window on macOS from inside its own process, so a
/// test moves no cursor and takes no focus. Events go to the window the way
/// the system hands them over, and a capture reads the window's own pixels
/// as the display shows them.
final class MacWindowDriver {
  MacWindowDriver() {
    final application = _send(
      _class('NSApplication'),
      _sel('sharedApplication'),
    );
    final windows = _send(application, _sel('windows'));
    _window = _send(windows, _sel('firstObject'));
    if (_window == nullptr) throw StateError('The process has no window.');
    _view = _send(_window, _sel('contentView'));
    _number = _sendInt(_window, _sel('windowNumber'));
  }

  late final Pointer<Void> _window;
  late final Pointer<Void> _view;
  late final int _number;

  static final DynamicLibrary _process = DynamicLibrary.process();
  static Pointer<Void> _class(String name) {
    final text = name.toNativeUtf8();
    try {
      return _objcGetClass(text);
    } finally {
      malloc.free(text);
    }
  }

  static Pointer<Void> _sel(String name) {
    final text = name.toNativeUtf8();
    try {
      return _selRegisterName(text);
    } finally {
      malloc.free(text);
    }
  }

  static final _objcGetClass = _process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>)
      >('objc_getClass');
  static final _selRegisterName = _process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>)
      >('sel_registerName');
  static final _send = _process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>)
      >('objc_msgSend');
  static final _sendInt = _process
      .lookupFunction<
        Int64 Function(Pointer<Void>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>)
      >('objc_msgSend');
  static final _sendUtf8 = _process
      .lookupFunction<
        Pointer<Utf8> Function(Pointer<Void>, Pointer<Void>),
        Pointer<Utf8> Function(Pointer<Void>, Pointer<Void>)
      >('objc_msgSend');
  static final _sendText = _process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>)
      >('objc_msgSend');
  static final _onMainThread = _process
      .lookupFunction<
        Void Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Bool,
        ),
        void Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          bool,
        )
      >('objc_msgSend');
  static final _mouseEvent = _process
      .lookupFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          Uint64,
          _Point,
          Uint64,
          Double,
          Int64,
          Pointer<Void>,
          Int64,
          Int64,
          Float,
        ),
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          int,
          _Point,
          int,
          double,
          int,
          Pointer<Void>,
          int,
          int,
          double,
        )
      >('objc_msgSend');
  static final _keyEvent = _process
      .lookupFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          Uint64,
          _Point,
          Uint64,
          Double,
          Int64,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Bool,
          Uint16,
        ),
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          int,
          _Point,
          int,
          double,
          int,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          bool,
          int,
        )
      >('objc_msgSend');
  static final _scrollEvent = _process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Uint32, Uint32, Int32, Int32),
        Pointer<Void> Function(Pointer<Void>, int, int, int, int)
      >('CGEventCreateScrollWheelEvent2');
  static final _eventFrom = _process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)
      >('objc_msgSend');
  static final _windowImage = _process
      .lookupFunction<
        Pointer<Void> Function(_Rect, Uint32, Uint32, Uint32),
        Pointer<Void> Function(_Rect, int, int, int)
      >('CGWindowListCreateImage');
  static final _imageWidth = _process
      .lookupFunction<
        IntPtr Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('CGImageGetWidth');
  static final _imageHeight = _process
      .lookupFunction<
        IntPtr Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('CGImageGetHeight');
  static final _fileUrl = _process
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, IntPtr, Bool),
        Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, int, bool)
      >('CFURLCreateFromFileSystemRepresentation');
  static final _imageDestination = _process
      .lookupFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          Pointer<Void>,
          IntPtr,
          Pointer<Void>,
        ),
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>, int, Pointer<Void>)
      >('CGImageDestinationCreateWithURL');
  static final _addImage = _process
      .lookupFunction<
        Void Function(Pointer<Void>, Pointer<Void>, Pointer<Void>),
        void Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)
      >('CGImageDestinationAddImage');
  static final _finalize = _process
      .lookupFunction<
        Bool Function(Pointer<Void>),
        bool Function(Pointer<Void>)
      >('CGImageDestinationFinalize');
  static final _release = _process
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('CFRelease');

  Pointer<Void> _string(String value) {
    final text = value.toNativeUtf8();
    try {
      return _sendText(_class('NSString'), _sel('stringWithUTF8String:'), text);
    } finally {
      malloc.free(text);
    }
  }

  void _deliver(Pointer<Void> target, String selector, Pointer<Void> object) =>
      _onMainThread(
        target,
        _sel('performSelectorOnMainThread:withObject:waitUntilDone:'),
        _sel(selector),
        object,
        true,
      );

  _Point _at(double x, double y) {
    final point = Struct.create<_Point>();
    point.x = x;
    point.y = y;
    return point;
  }

  Pointer<Void> _mouse(int type, double x, double y) => _mouseEvent(
    _class('NSEvent'),
    _sel(
      'mouseEventWithType:location:modifierFlags:timestamp:windowNumber:'
      'context:eventNumber:clickCount:pressure:',
    ),
    type,
    _at(x, y),
    0,
    0,
    _number,
    nullptr,
    0,
    1,
    1,
  );

  /// Moves the pointer to a place in the window, in points from its bottom
  /// left, which is how the system reports it.
  void movePointer(double x, double y) =>
      _deliver(_window, 'sendEvent:', _mouse(5, x, y));

  /// Presses and lets go of the left button there.
  void click(double x, double y) {
    _deliver(_window, 'sendEvent:', _mouse(1, x, y));
    _deliver(_window, 'sendEvent:', _mouse(2, x, y));
  }

  /// Presses the left button, or lets it go.
  void button(double x, double y, {required bool down}) =>
      _deliver(_window, 'sendEvent:', _mouse(down ? 1 : 2, x, y));

  /// Moves the pointer with the left button held.
  void dragTo(double x, double y) =>
      _deliver(_window, 'sendEvent:', _mouse(6, x, y));

  /// Presses and lets go of a key that types [character].
  void type(String character, int keyCode) {
    for (final type in [10, 11]) {
      final text = _string(character);
      _deliver(
        _window,
        'sendEvent:',
        _keyEvent(
          _class('NSEvent'),
          _sel(
            'keyEventWithType:location:modifierFlags:timestamp:windowNumber:'
            'context:characters:charactersIgnoringModifiers:isARepeat:'
            'keyCode:',
          ),
          type,
          _at(0, 0),
          0,
          0,
          _number,
          nullptr,
          text,
          text,
          false,
          keyCode,
        ),
      );
    }
  }

  /// Turns the wheel by whole lines, which goes straight to the view since
  /// the system routes a wheel by where the real pointer is.
  void scroll(int lines) {
    final source = _scrollEvent(nullptr, 1, 2, lines, 0);
    final event = _eventFrom(
      _class('NSEvent'),
      _sel('eventWithCGEvent:'),
      source,
    );
    _deliver(_view, 'scrollWheel:', event);
    _release(source);
  }

  /// Gives the window a frame, in points from the screen's bottom left.
  void setFrame(int x, int y, int width, int height) {
    // A saved frame is the window's, then its screen's, which has to match.
    final saved = _sendUtf8(
      _send(_window, _sel('stringWithSavedFrame')),
      _sel('UTF8String'),
    ).toDartString();
    final screen = saved.trim().split(' ').skip(4).join(' ');
    _deliver(
      _window,
      'setFrameFromString:',
      _string('$x $y $width $height $screen '),
    );
  }

  /// Asks to close the window, as its close button does.
  void requestClose() => _deliver(_window, 'performClose:', nullptr);

  /// Writes the window's own pixels to a PNG and returns their size, or
  /// null where the system would not hand them over.
  ({int width, int height})? capture(String path) {
    final everything = Struct.create<_Rect>()
      ..x = double.infinity
      ..y = double.infinity
      ..width = 0
      ..height = 0;
    // This window only, without its shadow, at the display's resolution.
    final image = _windowImage(
      everything,
      1 << 3,
      _number,
      (1 << 0) | (1 << 3),
    );
    if (image == nullptr) return null;
    final file = path.toNativeUtf8();
    final url = _fileUrl(nullptr, file, file.length, false);
    malloc.free(file);
    final destination = _imageDestination(
      url,
      _string('public.png'),
      1,
      nullptr,
    );
    _addImage(destination, image, nullptr);
    final written = _finalize(destination);
    final size = (width: _imageWidth(image), height: _imageHeight(image));
    _release(destination);
    _release(url);
    _release(image);
    return written ? size : null;
  }
}

final class _Point extends Struct {
  @Double()
  external double x;
  @Double()
  external double y;
}

final class _Rect extends Struct {
  @Double()
  external double x;
  @Double()
  external double y;
  @Double()
  external double width;
  @Double()
  external double height;
}
