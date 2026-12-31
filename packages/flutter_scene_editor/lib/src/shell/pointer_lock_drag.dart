import 'dart:async';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene_input/flutter_scene_input.dart';

/// A drag that never runs out of screen.
///
/// The cursor is hidden and held where the drag started, and movement comes
/// from the pointer lock once per frame. When the drag ends the cursor
/// reappears where it was held.
///
/// Without a lock (an unsupported platform, a refused request, or a lock lost
/// to a focus change) the drag reports the pointer deltas passed to [move]
/// and stops at the screen edge.
class PointerLockDrag {
  /// Creates a drag over [lock], the process-wide lock when omitted.
  PointerLockDrag({PointerLock? lock}) : _injectedLock = lock;

  final PointerLock? _injectedLock;
  PointerLock get _lock => _injectedLock ?? PointerLock.instance;

  Ticker? _ticker;
  ValueChanged<Offset>? _onDelta;
  bool _ownsLock = false;

  /// Whether a drag is in progress.
  bool get isActive => _onDelta != null;

  /// Begins a drag, reporting its movement to [onDelta] until [end].
  ///
  /// On the web, call this from a pointer-down handler; browsers refuse a
  /// lock requested outside a user gesture.
  void start(ValueChanged<Offset> onDelta) {
    end();
    _onDelta = onDelta;
    _lock.addListener(_lockChanged);
    if (_lock.isLocked) {
      // Held by someone else. Its movement drives the drag, and it stays
      // theirs to release.
      _startPolling();
      return;
    }
    _request();
  }

  /// Feeds a pointer move. Ignored while locked, where movement comes from
  /// the lock instead.
  void move(Offset delta) {
    final onDelta = _onDelta;
    if (onDelta == null || _lock.isLocked) return;
    onDelta(delta);
    // A window still gaining focus refuses the first request, and a focus
    // change drops a lock mid-drag. Browsers refuse a request made here.
    if (!kIsWeb && isActive) _request();
  }

  /// Ends the drag and releases the lock. Safe to call when no drag is
  /// active.
  void end() {
    if (_onDelta == null) return;
    _onDelta = null;
    _lock.removeListener(_lockChanged);
    _ticker?.stop();
    if (!_ownsLock) return;
    _ownsLock = false;
    _lock.unlock();
  }

  /// Ends any drag and frees the frame callback.
  void dispose() {
    end();
    _ticker?.dispose();
    _ticker = null;
  }

  void _request() {
    if (!_lock.isSupported) return;
    _ownsLock = true;
    unawaited(
      _lock.lock().then((granted) {
        if (!granted) _ownsLock = false;
      }),
    );
  }

  void _lockChanged() {
    if (_lock.isLocked) {
      _startPolling();
      return;
    }
    _ticker?.stop();
    _ownsLock = false;
  }

  void _startPolling() {
    final ticker = _ticker ??= Ticker(_tick, debugLabel: 'PointerLockDrag');
    if (!ticker.isActive) ticker.start();
  }

  void _tick(Duration _) {
    final delta = _lock.movement;
    if (delta == Offset.zero) return;
    _onDelta?.call(delta);
  }
}
