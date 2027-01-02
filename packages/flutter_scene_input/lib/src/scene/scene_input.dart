import 'package:flutter_scene/scene.dart';
import 'package:scene_input/scene_input.dart';

import 'package:flutter_scene_input/src/sources/flutter_input.dart';

/// Connects a [Scene] to input.
/// {@category Scene integration}
extension SceneInput on Scene {
  /// Advances [system] (default [InputSystem.instance]) with this scene's
  /// ticks, wires the Flutter keyboard and mouse sources, and makes the
  /// system's default player the one [NodeInput.playerInput] finds.
  ///
  /// Returns the installed host; pass it to [Scene.removeTickListener] to
  /// detach.
  InputHost attachInput([InputSystem? system]) {
    final resolved = system ?? InputSystem.instance;
    FlutterInputSources.ensure(resolved);
    return InputHost.attach(this, resolved);
  }
}
