import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:scene_3d/src/dev/dev_error.dart';

/// Synthesizes hardware key presses the way an embedder delivers them.
///
/// An embedder sends each press twice, as [ui.KeyData] and then as the raw
/// `flutter/keyevent` message, and the framework dispatches the queued key
/// events when the raw one arrives. Feeding both, in that order, means
/// [HardwareKeyboard], shortcuts, focus traversal and modifier state all see
/// a real press.
///
/// The raw message is written in the macOS keymap. Off the web the framework
/// decodes a raw message by the keymap it names, not by the platform it runs
/// on, so one shape serves every native platform.
// TODO(dev-service): the web reads raw messages in its own shape (`code`,
// `key`, `metaState`). Write that shape here, then drop the web check in
// [isSupported].
final class DevKeyInjector {
  /// Creates an injector that waits with [delay].
  DevKeyInjector({required this.delay});

  /// Waits between events.
  final Future<void> Function(Duration) delay;

  final Set<LogicalKeyboardKey> _held = {};
  final Stopwatch _clock = Stopwatch()..start();

  /// Whether keys can be injected on this platform.
  static bool get isSupported => !kIsWeb;

  static Never _bad(String message, {String? hint}) => throw SceneDevException(
    SceneDevException.invalidArgument,
    message,
    hint: hint,
  );

  /// Presses and releases [chord], such as `ctrl+z`. Returns whether the
  /// app handled the main key's press.
  Future<bool> tap(String chord) async {
    final keys = parseChord(chord);
    await _activate();
    final modifiers = keys.sublist(0, keys.length - 1);
    final main = keys.last;
    final pressed = <LogicalKeyboardKey>[];
    try {
      for (final modifier in modifiers) {
        if (_held.contains(modifier)) continue;
        await _send(modifier, down: true);
        pressed.add(modifier);
      }
      if (_held.contains(main)) await _send(main, down: false);
      final handled = await _send(main, down: true);
      await delay(const Duration(milliseconds: 30));
      await _send(main, down: false);
      return handled;
    } finally {
      for (final modifier in pressed.reversed) {
        await _send(modifier, down: false);
      }
    }
  }

  /// Presses every key of [chord] and leaves them down. Returns whether the
  /// app handled the last one.
  Future<bool> press(String chord) async {
    await _activate();
    var handled = false;
    for (final key in parseChord(chord)) {
      if (_held.contains(key)) continue;
      handled = await _send(key, down: true);
    }
    return handled;
  }

  /// Releases every key of [chord] that is down, last named first.
  Future<bool> release(String chord) async {
    var handled = false;
    for (final key in parseChord(chord).reversed) {
      if (!_held.contains(key)) continue;
      handled = await _send(key, down: false);
    }
    return handled;
  }

  // An app that is not in front parks focus on the root scope, so no
  // focused widget hears a key. Report it resumed, the way the engine does,
  // before the first one.
  Future<void> _activate() async {
    if (SchedulerBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return;
    }
    ServicesBinding.instance.channelBuffers.push(
      SystemChannels.lifecycle.name,
      SystemChannels.lifecycle.codec.encodeMessage(
        AppLifecycleState.resumed.toString(),
      ),
      (_) {},
    );
    await delay(const Duration(milliseconds: 50));
  }

  Future<bool> _send(LogicalKeyboardKey key, {required bool down}) {
    final physical = _physicalKeyFor(key);
    if (down) {
      _held.add(key);
    } else {
      _held.remove(key);
    }
    final character = down ? _character(key) : null;
    final data = ui.KeyData(
      type: down ? ui.KeyEventType.down : ui.KeyEventType.up,
      physical: physical.usbHidUsage,
      logical: key.keyId,
      timeStamp: _clock.elapsed,
      character: character,
      synthesized: false,
    );
    final binding = ServicesBinding.instance;
    final byKeyData = binding.platformDispatcher.onKeyData?.call(data) ?? false;

    // The raw message flushes the queued key events to the framework, so it
    // follows the key data.
    final handled = Completer<bool>();
    final codec = SystemChannels.keyEvent.codec;
    binding.channelBuffers.push(
      SystemChannels.keyEvent.name,
      codec.encodeMessage(
        _rawMessage(physical, down: down, character: character),
      ),
      (reply) {
        final decoded = reply == null ? null : codec.decodeMessage(reply);
        if (handled.isCompleted) return;
        handled.complete(decoded is Map && decoded['handled'] == true);
      },
    );
    // The reply comes from the zone the framework registered its handler
    // in, which may never run, so the wait is bounded.
    return Future.any([
      handled.future,
      delay(const Duration(milliseconds: 100)).then((_) => false),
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

  // NSEventModifierFlags, with the side bits the macOS embedder reports.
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

  Map<String, Object?> _rawMessage(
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
      'keyCode': _keyCode(physical),
      'characters': ?character,
      'charactersIgnoringModifiers': ?character?.toLowerCase(),
      'modifiers': modifiers,
    };
  }

  static final Map<int, int> _keyCodes = {
    for (final entry in kMacOsToPhysicalKey.entries)
      entry.value.usbHidUsage: entry.key,
  };

  static int _keyCode(PhysicalKeyboardKey physical) =>
      _keyCodes[physical.usbHidUsage] ??
      _bad('${physical.debugName} cannot be sent as a raw key.');

  static final Map<String, PhysicalKeyboardKey> _physicalByName = {
    for (final key in PhysicalKeyboardKey.knownPhysicalKeys)
      if (key.debugName != null) key.debugName!: key,
  };

  // The physical key a US layout produces [key] from.
  static PhysicalKeyboardKey _physicalKeyFor(LogicalKeyboardKey key) =>
      _physicalByName[key.debugName] ??
      _bad('No physical key produces ${key.debugName}.');

  static final Map<String, LogicalKeyboardKey> _aliases = {
    'cmd': LogicalKeyboardKey.metaLeft,
    'command': LogicalKeyboardKey.metaLeft,
    'meta': LogicalKeyboardKey.metaLeft,
    'ctrl': LogicalKeyboardKey.controlLeft,
    'control': LogicalKeyboardKey.controlLeft,
    'alt': LogicalKeyboardKey.altLeft,
    'option': LogicalKeyboardKey.altLeft,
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

  /// The key called [name], such as `z`, `7`, `enter`, `f5`, `arrowLeft` or
  /// `ctrl`. Case and spaces are ignored.
  static LogicalKeyboardKey keyNamed(String name) {
    final lower = name.trim().toLowerCase().replaceAll(' ', '');
    if (lower.isEmpty) _bad('A chord has an empty key name.');
    final alias = _aliases[lower];
    if (alias != null) return alias;
    if (lower.length == 1) {
      final code = lower.codeUnitAt(0);
      if (code >= 0x61 && code <= 0x7a) return _byName['key$lower']!;
      if (code >= 0x30 && code <= 0x39) return _byName['digit$lower']!;
    }
    return _byName[lower] ??
        _bad(
          'No key "$name".',
          hint:
              'Use a letter, a digit, or a name such as space, enter, '
              'escape, tab, arrowLeft, f5, shift, ctrl, alt or meta.',
        );
  }

  /// The keys of [chord], such as `ctrl+shift+z`, modifiers first.
  static List<LogicalKeyboardKey> parseChord(String chord) {
    // A trailing plus names the plus key itself.
    final parts = chord.endsWith('++')
        ? [...chord.substring(0, chord.length - 2).split('+'), '=']
        : chord == '+'
        ? ['=']
        : chord.split('+');
    return [for (final part in parts) keyNamed(part)];
  }
}
