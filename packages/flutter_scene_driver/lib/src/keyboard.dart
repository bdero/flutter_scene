import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'frames.dart';

/// Thrown for a key name or chord the driver cannot type.
class KeySpecError implements Exception {
  /// Creates an error with [message].
  const KeySpecError(this.message);

  /// What was wrong with the spec.
  final String message;

  @override
  String toString() => 'KeySpecError: $message';
}

/// Synthesizes hardware key presses the way the desktop engine delivers them.
///
/// The engine sends each press twice, as [ui.KeyData] and then as the raw
/// `flutter/keyevent` message, and the framework dispatches the queued key
/// events when the raw one arrives. Feeding both, in that order, means
/// [HardwareKeyboard], shortcuts, focus traversal, and modifier state all see
/// a real press.
///
/// The raw message uses the macOS keymap.
// TODO(driver-keymaps): add the Windows and Linux raw message shapes
// (scan codes and modifier masks) so the driver works on those desktops.
class KeyInjector {
  /// Creates an injector.
  KeyInjector({this.timing = const DriverTiming()});

  /// How the injector waits between presses.
  final DriverTiming timing;

  final Set<LogicalKeyboardKey> _held = {};
  final Stopwatch _clock = Stopwatch()..start();

  /// The keys this injector holds down.
  Set<LogicalKeyboardKey> get held => Set.unmodifiable(_held);

  /// Presses and releases [chord], such as `cmd+z`, `shift+tab`, or
  /// `enter`. Returns whether the framework handled the main key's press.
  Future<bool> chord(String chord) async {
    final keys = parseChord(chord);
    final modifiers = keys.sublist(0, keys.length - 1);
    final main = keys.last;
    for (final modifier in modifiers) {
      await press(modifier);
    }
    final handled = await press(main);
    await timing.delay(const Duration(milliseconds: 30));
    await release(main);
    for (final modifier in modifiers.reversed) {
      await release(modifier);
    }
    await timing.frame();
    return handled;
  }

  /// Holds [keys] down until [releaseAll], for modifier-clicks and drags.
  Future<void> hold(Iterable<LogicalKeyboardKey> keys) async {
    for (final key in keys) {
      if (!_held.contains(key)) await press(key);
    }
  }

  /// Releases every held key, last pressed first.
  Future<void> releaseAll() async {
    for (final key in _held.toList().reversed) {
      await release(key);
    }
  }

  /// Presses [key]. Returns whether the framework handled it.
  Future<bool> press(LogicalKeyboardKey key) {
    if (_held.contains(key)) {
      throw KeySpecError('${key.keyLabel} is already held');
    }
    _held.add(key);
    return _send(key, down: true);
  }

  /// Releases [key]. Returns whether the framework handled it.
  Future<bool> release(LogicalKeyboardKey key) async {
    if (!_held.remove(key)) return false;
    return _send(key, down: false);
  }

  Future<bool> _send(LogicalKeyboardKey key, {required bool down}) {
    final physical = physicalKeyFor(key);
    final character = down ? _character(key) : null;
    final data = ui.KeyData(
      type: down ? ui.KeyEventType.down : ui.KeyEventType.up,
      physical: physical.usbHidUsage,
      logical: key.keyId,
      timeStamp: _clock.elapsed,
      character: character,
      synthesized: false,
    );
    final onKeyData = ServicesBinding.instance.platformDispatcher.onKeyData;
    final byKeyData = onKeyData?.call(data) ?? false;

    // The raw message is what flushes the queued key events to the
    // framework, so it must follow the key data.
    final handled = Completer<bool>();
    final raw = _macOsRawMessage(physical, down: down, character: character);
    ServicesBinding.instance.channelBuffers.push(
      SystemChannels.keyEvent.name,
      SystemChannels.keyEvent.codec.encodeMessage(raw),
      (reply) {
        final decoded = reply == null
            ? null
            : SystemChannels.keyEvent.codec.decodeMessage(reply)
                  as Map<String, Object?>?;
        handled.complete(decoded?['handled'] == true);
      },
    );
    // The framework answers from the zone its handler was registered in,
    // which a fake test clock never drains, so the wait is bounded.
    return Future.any([
      handled.future,
      timing.delay(const Duration(milliseconds: 100)).then((_) => false),
    ]).then((value) => value || byKeyData);
  }

  String? _character(LogicalKeyboardKey key) {
    final label = key.keyLabel;
    if (label.length != 1 || key.keyId > 0xff) return null;
    final shifted =
        _held.contains(LogicalKeyboardKey.shiftLeft) ||
        _held.contains(LogicalKeyboardKey.shiftRight);
    return shifted ? label.toUpperCase() : label.toLowerCase();
  }

  // NSEventModifierFlags plus the device-dependent side bits from
  // IOKit's NX_DEVICE*KEYMASK values, as the macOS embedder reports them.
  static const int _shift = 0x20000;
  static const int _control = 0x40000;
  static const int _option = 0x80000;
  static const int _command = 0x100000;
  static final Map<LogicalKeyboardKey, int> _modifierBits = {
    LogicalKeyboardKey.shiftLeft: _shift | 0x02,
    LogicalKeyboardKey.shiftRight: _shift | 0x04,
    LogicalKeyboardKey.controlLeft: _control | 0x01,
    LogicalKeyboardKey.controlRight: _control | 0x2000,
    LogicalKeyboardKey.altLeft: _option | 0x20,
    LogicalKeyboardKey.altRight: _option | 0x40,
    LogicalKeyboardKey.metaLeft: _command | 0x08,
    LogicalKeyboardKey.metaRight: _command | 0x10,
  };

  Map<String, Object?> _macOsRawMessage(
    PhysicalKeyboardKey physical, {
    required bool down,
    required String? character,
  }) {
    var modifiers = 0;
    for (final key in _held) {
      modifiers |= _modifierBits[key] ?? 0;
    }
    return {
      'type': down ? 'keydown' : 'keyup',
      'keymap': 'macos',
      'keyCode': _macOsKeyCode(physical),
      'characters': ?character,
      'charactersIgnoringModifiers': ?character?.toLowerCase(),
      'modifiers': modifiers,
    };
  }

  static final Map<int, int> _macOsKeyCodes = {
    for (final entry in kMacOsToPhysicalKey.entries)
      entry.value.usbHidUsage: entry.key,
  };

  static int _macOsKeyCode(PhysicalKeyboardKey physical) {
    final code = _macOsKeyCodes[physical.usbHidUsage];
    if (code == null) {
      throw KeySpecError('${physical.debugName} has no macOS key code');
    }
    return code;
  }

  static final Map<String, PhysicalKeyboardKey> _physicalByName = {
    for (final key in PhysicalKeyboardKey.knownPhysicalKeys)
      if (key.debugName != null) key.debugName!: key,
  };

  /// The physical key a US layout produces [key] from.
  static PhysicalKeyboardKey physicalKeyFor(LogicalKeyboardKey key) {
    final physical = _physicalByName[key.debugName];
    if (physical == null) {
      throw KeySpecError('No physical key produces ${key.debugName}');
    }
    return physical;
  }

  static final Map<String, LogicalKeyboardKey> _aliases = {
    'cmd': LogicalKeyboardKey.metaLeft,
    'command': LogicalKeyboardKey.metaLeft,
    'meta': LogicalKeyboardKey.metaLeft,
    'ctrl': LogicalKeyboardKey.controlLeft,
    'control': LogicalKeyboardKey.controlLeft,
    'alt': LogicalKeyboardKey.altLeft,
    'option': LogicalKeyboardKey.altLeft,
    'opt': LogicalKeyboardKey.altLeft,
    'shift': LogicalKeyboardKey.shiftLeft,
    'esc': LogicalKeyboardKey.escape,
    'return': LogicalKeyboardKey.enter,
    'del': LogicalKeyboardKey.delete,
    'up': LogicalKeyboardKey.arrowUp,
    'down': LogicalKeyboardKey.arrowDown,
    'left': LogicalKeyboardKey.arrowLeft,
    'right': LogicalKeyboardKey.arrowRight,
    'pgup': LogicalKeyboardKey.pageUp,
    'pgdn': LogicalKeyboardKey.pageDown,
    '-': LogicalKeyboardKey.minus,
    '=': LogicalKeyboardKey.equal,
    ',': LogicalKeyboardKey.comma,
    '.': LogicalKeyboardKey.period,
    '/': LogicalKeyboardKey.slash,
    ';': LogicalKeyboardKey.semicolon,
    "'": LogicalKeyboardKey.quote,
    '[': LogicalKeyboardKey.bracketLeft,
    ']': LogicalKeyboardKey.bracketRight,
    '\\': LogicalKeyboardKey.backslash,
    '`': LogicalKeyboardKey.backquote,
  };

  static final Map<String, LogicalKeyboardKey> _byName = {
    for (final key in LogicalKeyboardKey.knownLogicalKeys)
      if (key.debugName != null)
        key.debugName!.replaceAll(' ', '').toLowerCase(): key,
  };

  /// Resolves one key name, such as `z`, `7`, `enter`, `f5`, `left`, or
  /// `cmd`.
  static LogicalKeyboardKey keyNamed(String name) {
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty) throw const KeySpecError('Empty key name');
    final alias = _aliases[lower];
    if (alias != null) return alias;
    if (lower.length == 1) {
      final c = lower.codeUnitAt(0);
      if (c >= 0x61 && c <= 0x7a) return _byName['key$lower']!;
      if (c >= 0x30 && c <= 0x39) return _byName['digit$lower']!;
    }
    final key = _byName[lower];
    if (key == null) throw KeySpecError('Unknown key "$name"');
    return key;
  }

  /// Splits a chord such as `cmd+shift+z` into its keys, modifiers first.
  static List<LogicalKeyboardKey> parseChord(String chord) {
    // A trailing '+' names the plus key itself.
    final parts = chord.endsWith('++')
        ? [...chord.substring(0, chord.length - 2).split('+'), '=']
        : chord.split('+');
    final keys = [for (final part in parts) keyNamed(part)];
    if (keys.isEmpty) throw KeySpecError('Empty chord "$chord"');
    return keys;
  }

  /// Releases anything still held, for a driver being torn down.
  @mustCallSuper
  Future<void> dispose() => releaseAll();
}
