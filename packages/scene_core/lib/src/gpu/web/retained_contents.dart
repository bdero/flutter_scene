import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../shared/context_loss.dart';

/// The writes that filled a texture or buffer, kept to fill it again on a
/// restored context.
///
/// A small resource mirrors its latest writes. A larger one keeps each write
/// as a `Blob`, which the browser stores outside the page's heap and may move
/// to disk. A large write repeated to the same place means the resource
/// changes at run time, so it stops being kept and its owner refills it.
final class RetainedContents {
  /// Up to [mirrorLimitInBytes], the resource counts as small.
  RetainedContents(int sizeInBytes, {required int mirrorLimitInBytes})
    : _mirrored = sizeInBytes <= mirrorLimitInBytes;

  final bool _mirrored;
  final Map<(int, int), Object> _writes = {};
  final Set<(int, int)> _changing = {};

  bool get isEmpty => _writes.isEmpty;

  /// Keeps [source], written at [key]. [view] is [source] as JS sees it.
  void record((int, int) key, TypedData source, JSObject Function() view) {
    if (!recoverLostGraphicsContext) return;
    if (_mirrored) {
      final bytes = Uint8List.sublistView(source);
      final previous = _writes[key];
      if (previous is Uint8List && previous.length == bytes.length) {
        previous.setAll(0, bytes);
      } else {
        _writes[key] = Uint8List.fromList(bytes);
      }
      return;
    }
    if (_changing.contains(key)) return;
    if (_writes.remove(key) != null) {
      _changing.add(key);
      return;
    }
    _writes[key] = web.Blob(<JSAny>[view()].toJS);
  }

  /// Forgets every write, for contents that no longer match them.
  void clear() {
    _writes.clear();
    _changing.clear();
  }

  /// Repeats every write through [write], in order, until [isCurrent] fails.
  Future<void> replay(
    void Function((int, int) key, ByteData bytes) write, {
    required bool Function() isCurrent,
  }) async {
    for (final MapEntry(:key, :value) in _writes.entries.toList()) {
      final ByteData bytes;
      if (value is Uint8List) {
        bytes = ByteData.sublistView(value);
      } else {
        final buffer = await (value as web.Blob).arrayBuffer().toDart;
        if (!isCurrent()) return;
        bytes = buffer.toDart.asByteData();
      }
      write(key, bytes);
    }
  }
}
