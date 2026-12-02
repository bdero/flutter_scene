/// Change notification with no dependency on Flutter. A Flutter host wraps
/// these as its own `Listenable` where a widget wants one.
library;

import 'foundation.dart';

/// Something that announces changes to listeners.
/// {@category Scene graph}
abstract interface class SceneListenable {
  /// Calls [listener] on each change, until it is removed.
  void addListener(VoidCallback listener);

  /// Stops calling [listener].
  void removeListener(VoidCallback listener);
}

/// A [SceneListenable] that holds a value.
/// {@category Scene graph}
abstract interface class SceneValueListenable<T> implements SceneListenable {
  /// The current value.
  T get value;
}

/// A [SceneListenable] whose owner calls [notifyListeners].
/// {@category Scene graph}
class SceneNotifier implements SceneListenable {
  List<VoidCallback?> _listeners = const [];
  int _notifying = 0;
  bool _hasRemovals = false;
  bool _disposed = false;

  /// Whether anything is listening.
  @protected
  bool get hasListeners => _listeners.any((listener) => listener != null);

  @override
  void addListener(VoidCallback listener) {
    assert(!_disposed, 'A $runtimeType was used after being disposed.');
    _listeners = [..._listeners, listener];
  }

  @override
  void removeListener(VoidCallback listener) {
    final index = _listeners.indexOf(listener);
    if (index < 0) return;
    if (_notifying > 0) {
      // A listener is being called from this list. Blank the entry and sweep
      // once the outermost notification finishes.
      _listeners = [..._listeners]..[index] = null;
      _hasRemovals = true;
      return;
    }
    _listeners = [..._listeners]..removeAt(index);
  }

  /// Calls every listener registered when the call began. A listener that
  /// throws is reported and does not stop the rest.
  @protected
  @visibleForTesting
  void notifyListeners() {
    assert(!_disposed, 'A $runtimeType was used after being disposed.');
    final listeners = _listeners;
    if (listeners.isEmpty) return;
    _notifying++;
    for (var i = 0; i < listeners.length; i++) {
      try {
        listeners[i]?.call();
      } catch (error, stack) {
        reportEngineError(
          error,
          stack,
          context: 'while notifying listeners of a $runtimeType',
        );
      }
    }
    _notifying--;
    if (_notifying == 0 && _hasRemovals) {
      _listeners = [
        for (final listener in _listeners)
          if (listener != null) listener,
      ];
      _hasRemovals = false;
    }
  }

  /// Drops every listener. The notifier must not be used again.
  @mustCallSuper
  void dispose() {
    _disposed = true;
    _listeners = const [];
  }
}

/// A [SceneNotifier] holding one value, which notifies when it changes.
/// {@category Scene graph}
class SceneValueNotifier<T> extends SceneNotifier
    implements SceneValueListenable<T> {
  SceneValueNotifier(this._value);

  T _value;

  @override
  T get value => _value;

  set value(T newValue) {
    if (_value == newValue) return;
    _value = newValue;
    notifyListeners();
  }
}
