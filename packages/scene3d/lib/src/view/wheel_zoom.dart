/// When the mouse wheel zooms a view.
/// {@category Picking and input}
enum WheelZoom {
  /// Every wheel notch zooms, and nothing behind the view scrolls.
  always,

  /// The wheel zooms only while Control or Command is held. Without the key
  /// the wheel is left to what encloses the view, so a page keeps scrolling
  /// under the pointer.
  withModifier,

  /// The wheel never zooms.
  never,
}
