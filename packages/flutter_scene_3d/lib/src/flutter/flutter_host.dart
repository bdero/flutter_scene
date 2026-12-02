import 'package:flutter_scene_core/src/flutter/flutter_host_base.dart';
import 'package:scene_world_3d/src/fscene/realize/builtin_codecs.dart';
import 'package:flutter_scene_3d/src/fscene/realize/ui_codecs.dart';

/// Connects the engine to Flutter.
/// {@category Widgets}
abstract final class FlutterScene {
  /// Installs Flutter as the engine's host, once.
  ///
  /// Flutter runs this before `main` in an app's root isolate, so most code
  /// never calls it. Call it first in a test, in a background isolate, or
  /// anywhere else the engine reports that no host is installed.
  static void ensureInitialized() {
    if (!installFlutterSceneHost()) return;
    hostComponentCodecRegistrars.add(
      (registry) => registry
        ..register(WidgetCodec())
        ..register(SemanticsCodec()),
    );
  }

  /// Flutter's plugin registrant calls this at startup.
  static void registerWith() => ensureInitialized();
}
