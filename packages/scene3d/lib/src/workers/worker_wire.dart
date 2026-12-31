import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

/// A task's wire value as what `postMessage` copies.
JSAny? toWire(Object? value) => value.jsify();

/// What `postMessage` delivered as a task's wire value. Arrays arrive as
/// lists, plain objects as maps, and typed arrays as typed data.
Object? fromWire(JSAny? value) => _stringKeys(value.dartify());

// A plain object converts to a map with untyped keys, and tasks read
// string-keyed maps.
Object? _stringKeys(Object? value) {
  // Typed data is a list too, and passes through.
  if (value is TypedData) return value;
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries)
        '${entry.key}': _stringKeys(entry.value),
    };
  }
  if (value is List) return [for (final item in value) _stringKeys(item)];
  return value;
}

/// The array buffers under every typed array in [wire], each once, which is
/// the list `postMessage` moves and does not copy.
JSArray<JSObject> transferables(JSAny? wire) {
  final seen = (globalContext['Set'] as JSFunction)
      .callAsConstructor<JSObject>();
  _collect(wire, seen);
  return (globalContext['Array'] as JSObject).callMethod<JSArray<JSObject>>(
    'from'.toJS,
    seen,
  );
}

void _collect(JSAny? value, JSObject seen) {
  if (value == null) return;
  if (value.isA<JSArrayBuffer>()) {
    seen.callMethod<JSAny?>('add'.toJS, value);
    return;
  }
  if (value.isA<JSTypedArray>() || value.isA<JSDataView>()) {
    seen.callMethod<JSAny?>('add'.toJS, (value as JSObject)['buffer']);
    return;
  }
  if (value.isA<JSArray>()) {
    for (final item in (value as JSArray<JSAny?>).toDart) {
      _collect(item, seen);
    }
    return;
  }
  if (value.isA<JSObject>() && !value.isA<JSString>()) {
    final values = (globalContext['Object'] as JSObject)
        .callMethod<JSArray<JSAny?>>('values'.toJS, value);
    for (final item in values.toDart) {
      _collect(item, seen);
    }
  }
}
