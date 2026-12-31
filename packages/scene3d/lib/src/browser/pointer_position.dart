import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:vector_math/vector_math.dart' show Vector2;
import 'package:web/web.dart' as web;

/// Where [event] is on [canvas], in CSS pixels from its top left.
Vector2 pointerPosition(web.HTMLCanvasElement canvas, web.MouseEvent event) {
  final box = canvas.getBoundingClientRect();
  // Read as numbers. A pointer event's coordinates are fractional, and the
  // typed getters, which say int, throw on one where casts are checked.
  final object = event as JSObject;
  final x = object.getProperty<JSNumber>('clientX'.toJS).toDartDouble;
  final y = object.getProperty<JSNumber>('clientY'.toJS).toDartDouble;
  return Vector2(x - box.left, y - box.top);
}
