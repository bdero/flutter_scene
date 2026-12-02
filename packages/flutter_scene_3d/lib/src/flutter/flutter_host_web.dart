import 'package:flutter_scene_3d/src/flutter/flutter_host.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

/// Flutter's web plugin registrant calls this at startup.
abstract final class FlutterSceneWeb {
  static void registerWith(Registrar registrar) =>
      FlutterScene.ensureInitialized();
}
