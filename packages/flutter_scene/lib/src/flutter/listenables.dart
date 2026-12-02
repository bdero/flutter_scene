import 'package:flutter/foundation.dart';
import 'package:flutter_scene/src/base/listenable.dart';

final Expando<Listenable> _adapters = Expando<Listenable>('sceneListenable');

/// Flutter's view of the engine's listenables.
/// {@category Widgets}
extension SceneListenableForFlutter on SceneListenable {
  /// This as a Flutter [Listenable], for a widget or animation that wants
  /// one. The same object every time.
  Listenable get listenable => _adapters[this] ??= _ListenableAdapter(this);
}

/// Flutter's view of the engine's value listenables.
/// {@category Widgets}
extension SceneValueListenableForFlutter<T> on SceneValueListenable<T> {
  /// This as a Flutter [ValueListenable], for a `ValueListenableBuilder`.
  /// The same object every time.
  ValueListenable<T> get valueListenable =>
      (_adapters[this] ??= _ValueListenableAdapter<T>(this))
          as ValueListenable<T>;
}

class _ListenableAdapter extends Listenable {
  const _ListenableAdapter(this._source);

  final SceneListenable _source;

  @override
  void addListener(VoidCallback listener) => _source.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _source.removeListener(listener);
}

class _ValueListenableAdapter<T> extends ValueListenable<T> {
  const _ValueListenableAdapter(this._source);

  final SceneValueListenable<T> _source;

  @override
  T get value => _source.value;

  @override
  void addListener(VoidCallback listener) => _source.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _source.removeListener(listener);
}
