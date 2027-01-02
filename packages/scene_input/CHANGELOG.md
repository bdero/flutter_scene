## 0.2.0

* The pure Dart part of `flutter_scene_input`, which now builds on this package. Actions, bindings, contexts, rebinding, `InputSystem` and the scene host run with no Flutter, so a host of any kind can feed them.
* `Keys` names every keyboard key as a `KeyControl`, such as `Keys.keyW`.
* `InputHost.attach` connects a scene to an `InputSystem` without connecting devices, which is the host package's part.
* The camera drivers (`OrbitCameraInputDriver`, `FlyCameraInputDriver`, `FollowCameraInputDriver`) and their `applyInput` extensions are here too, now that the camera controllers need no Flutter.
