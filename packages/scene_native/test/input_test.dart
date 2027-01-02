import 'package:scene_input/scene_input.dart';
import 'package:scene_native/scene_native.dart';
// The generated tables have no public entry point.
// ignore: implementation_imports
import 'package:scene_native/src/key_map.g.dart';
import 'package:test/test.dart';

const _jump = ButtonAction('jump');
const _fire = ButtonAction('fire');
const _look = DeltaAction('look');
const _zoom = DeltaAction('zoom');

final _set = ActionSet('test', {
  _jump: {'keyboard': const ButtonBinding(Keys.space)},
  _fire: {'mouse': const ButtonBinding(MouseControl.left)},
  _look: {'mouse': const DeltaBinding(MouseControl.delta)},
  _zoom: {'mouse': const DeltaBinding(MouseControl.scroll)},
});

WindowKey _key(KeyControl key, {required bool down, bool repeat = false}) =>
    WindowKey(down: down, key: key, keyCode: 0, scanCode: 0, repeat: repeat);

void main() {
  late InputSystem system;
  late WindowInputSource source;
  late PlayerInput player;

  setUp(() {
    system = InputSystem();
    source = WindowInputSource.ensure(system);
    player = system.defaultPlayer..contexts.push(_set);
  });

  tearDown(() => WindowInputSource.remove(system));

  test('one source serves a system', () {
    expect(WindowInputSource.ensure(system), same(source));
  });

  test('a key press reaches an action once, repeats and all', () {
    source.handle(_key(Keys.space, down: true));
    source.handle(_key(Keys.space, down: true, repeat: true));
    system.advanceFrame(1 / 60);
    expect(player.button(_jump).justPressed, isTrue);
    system.advanceFrame(1 / 60);
    expect(player.button(_jump).pressed, isTrue);
    expect(player.button(_jump).justPressed, isFalse);
    source.handle(_key(Keys.space, down: false));
    system.advanceFrame(1 / 60);
    expect(player.button(_jump).pressed, isFalse);
  });

  test('losing focus lets go of every key and button', () {
    source.handle(_key(Keys.space, down: true));
    source.handle(const WindowPointerButton(button: 0, down: true, x: 0, y: 0));
    system.advanceFrame(1 / 60);
    expect(player.button(_jump).pressed, isTrue);
    expect(player.button(_fire).pressed, isTrue);
    source.handle(const WindowFocusChanged(focused: false));
    system.advanceFrame(1 / 60);
    expect(player.button(_jump).pressed, isFalse);
    expect(player.button(_fire).pressed, isFalse);
  });

  test('the pointer moves in logical pixels with up positive', () {
    // The first place it is seen is not a movement.
    source.handle(const WindowPointerMoved(100, 100), pixelRatio: 2);
    system.advanceFrame(1 / 60);
    expect(player.delta(_look).length, 0);
    source.handle(const WindowPointerMoved(140, 80), pixelRatio: 2);
    system.advanceFrame(1 / 60);
    expect(player.delta(_look).x, 20);
    expect(player.delta(_look).y, 10);
    // Nor is the first place it is seen in another window.
    source.handle(const WindowPointerMoved(0, 0), window: Object());
    system.advanceFrame(1 / 60);
    expect(player.delta(_look).length, 0);
  });

  test('a wheel step scrolls a hundred pixels away from the user', () {
    source.handle(const WindowScrolled(0, 1, 0, 0));
    system.advanceFrame(1 / 60);
    expect(player.delta(_zoom).y, 100);
  });

  test('each platform names its keys by where they sit', () {
    expect(kMacKeyUsages[0x0d], Keys.keyW.usage);
    expect(kMacKeyUsages[0x35], Keys.escape.usage);
    expect(kMacKeyUsages[0x7e], Keys.arrowUp.usage);
    expect(kMacKeyUsages[0x31], Keys.space.usage);
    expect(kWindowsKeyUsages[0x11], Keys.keyW.usage);
    expect(kWindowsKeyUsages[0x01], Keys.escape.usage);
    // An arrow is an extended key. Without the bit it is the numeric pad.
    expect(kWindowsKeyUsages[0x148], Keys.arrowUp.usage);
    expect(kWindowsKeyUsages[0x48], Keys.numpad8.usage);
    expect(kWindowsKeyUsages[0x39], Keys.space.usage);
  });
}
