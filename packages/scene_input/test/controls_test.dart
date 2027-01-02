import 'package:scene_input/scene_input.dart';
import 'package:test/test.dart';

void main() {
  test('key paths use W3C code names and round-trip', () {
    expect(Keys.keyW.path, 'keyboard/KeyW');
    expect(Control.tryParse('keyboard/KeyW'), Keys.keyW);
    expect(Control.tryParse('keyboard/ShiftLeft'), Keys.shiftLeft);
  });

  test('a named key is the key its name parses to', () {
    for (final (key, code) in [
      (Keys.space, 'Space'),
      (Keys.escape, 'Escape'),
      (Keys.arrowUp, 'ArrowUp'),
      (Keys.numpad1, 'Numpad1'),
      (Keys.metaLeft, 'MetaLeft'),
      (Keys.f12, 'F12'),
      (Keys.superKey, 'Super'),
    ]) {
      expect(key.code, code);
      expect(KeyControl.tryParse(code), key);
      expect(Control.tryParse(key.path), key);
    }
  });

  test('a key without a name persists as its raw usage', () {
    const unnamed = KeyControl(0x00ff0001);
    expect(unnamed.path, 'keyboard/usb:0x00ff0001');
    expect(Control.tryParse(unnamed.path), unnamed);
  });

  test('mouse and gamepad paths round-trip', () {
    for (final Control control in [
      ...MouseControl.values,
      ...GamepadControl.values,
    ]) {
      expect(Control.tryParse(control.path), control, reason: control.path);
    }
    expect(GamepadControl.leftStickX.path, 'gamepad/leftStick/x');
  });

  test('malformed paths parse to null', () {
    expect(Control.tryParse('keyboard'), isNull);
    expect(Control.tryParse('keyboard/NotAKey'), isNull);
    expect(Control.tryParse('gamepad/nope'), isNull);
    expect(Control.tryParse('wheel/left'), isNull);
  });
}
