/// Shares one loaded value per key between all its holders, and releases it
/// when the last holder lets it go.
///
/// Concurrent [acquire] calls for the same key share one load. A load that
/// fails is forgotten, so the next [acquire] tries again.
final class SharedCache<K, V> {
  /// Creates a cache that calls [release] on a value nobody holds any more.
  SharedCache({required void Function(V value) release}) : _release = release;

  final void Function(V value) _release;
  final Map<K, _Entry<V>> _entries = {};

  /// The number of keys that are loaded or loading.
  int get length => _entries.length;

  /// The number of holders of [key], `0` when nobody holds it.
  int holdersOf(K key) => _entries[key]?.holders ?? 0;

  /// Returns the value for [key] and counts the caller as one more holder.
  ///
  /// The first call for a key runs [load]; the others, also those made while
  /// it runs, get the same value. Every [acquire] that completes with a
  /// value must be matched by one [release]. When [load] throws, the error
  /// reaches every waiting caller and nobody holds the key.
  Future<V> acquire(K key, Future<V> Function() load) async {
    final entry = _entries.putIfAbsent(key, () => _Entry(load()));
    entry.holders++;
    try {
      return entry.value = await entry.loading;
    } on Object {
      if (identical(_entries[key], entry)) _entries.remove(key);
      rethrow;
    }
  }

  /// Counts one holder of [key] less, and releases the value once nobody
  /// holds it. Does nothing for a key nobody holds.
  void release(K key) {
    final entry = _entries[key];
    if (entry == null) return;
    entry.holders--;
    if (entry.holders > 0) return;
    _entries.remove(key);
    _release(entry.value as V);
  }
}

final class _Entry<V> {
  _Entry(this.loading);

  final Future<V> loading;
  V? value;
  int holders = 0;
}
