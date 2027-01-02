import 'package:flutter/services.dart' show PhysicalKeyboardKey;
import 'package:flutter_scene_input/flutter_scene_input.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('key paths use W3C code names and round-trip', () {
    final w = KeyControl(PhysicalKeyboardKey.keyW.usbHidUsage);
    expect(w.path, 'keyboard/KeyW');
    expect(Control.tryParse('keyboard/KeyW'), w);
    expect(
      Control.tryParse('keyboard/ShiftLeft'),
      KeyControl(PhysicalKeyboardKey.shiftLeft.usbHidUsage),
    );
  });

  test('every generated key name matches Flutter\'s physical key usage', () {
    for (final key in [
      PhysicalKeyboardKey.space,
      PhysicalKeyboardKey.escape,
      PhysicalKeyboardKey.arrowUp,
      PhysicalKeyboardKey.numpad1,
      PhysicalKeyboardKey.metaLeft,
      PhysicalKeyboardKey.f12,
    ]) {
      final control = KeyControl(key.usbHidUsage);
      expect(control.code, isNotNull, reason: '$key has no code name');
      expect(Control.tryParse(control.path), control);
    }
  });

  test('a named key is Flutter\'s physical key of the same name', () {
    expect(Keys.keyW, PhysicalKeyboardKey.keyW.control);
    expect(Keys.space, PhysicalKeyboardKey.space.control);
    expect(Keys.shiftLeft, PhysicalKeyboardKey.shiftLeft.control);
    expect(Keys.escape, PhysicalKeyboardKey.escape.control);
    expect(Keys.superKey, PhysicalKeyboardKey.superKey.control);
  });
}
