# scene_input

Rebindable input actions for the Scene engine, in pure Dart. Typed actions, bindings, a context stack, rebinding, and read windows for frame and fixed-step code.

This package has no Flutter dependency and connects no devices. A host package publishes keyboard, mouse and gamepad state into it. In a Flutter app, depend on [`flutter_scene_input`](https://pub.dev/packages/flutter_scene_input), which exports everything here and adds the Flutter sources and widgets.

```dart
const move = VectorAction('move');
const jump = ButtonAction('jump');

final gameplay = ActionSet('gameplay', {
  move: {
    'keyboard': const DpadBinding(
      up: Keys.keyW,
      down: Keys.keyS,
      left: Keys.keyA,
      right: Keys.keyD,
    ),
    'gamepad': const StickBinding(
      GamepadControl.leftStick,
      processors: [Deadzone(0.15)],
    ),
  },
  jump: {
    'keyboard': const ButtonBinding(Keys.space),
    'gamepad': const ButtonBinding(GamepadControl.south),
  },
});

final player = InputSystem.instance.defaultPlayer..contexts.push(gameplay);
InputHost.attach(scene);
```

A source is anything that publishes into the system.

```dart
final class MySource extends InputSource {
  @override
  void attach(InputSink sink) {
    final keyboard = sink.connectDevice(DeviceKind.keyboard, name: 'Keyboard');
    sink.publish(keyboard, Keys.keyW, 1);
  }

  @override
  void detach() {}
}

InputSystem.instance.addSource(MySource());
```
