import 'dart:math' as math;

/// Weak references to the objects of one kind still in use.
final class LiveObjects<T extends Object> {
  final List<WeakReference<T>> _references = [];
  int _sweepAt = 256;

  void add(T object) {
    _references.add(WeakReference(object));
    if (_references.length < _sweepAt) return;
    _references.removeWhere((reference) => reference.target == null);
    _sweepAt = math.max(256, _references.length * 2);
  }

  List<T> get all => [
    for (final reference in _references)
      if (reference.target case final object?) object,
  ];
}
