import 'package:scene_core/src/base/foundation.dart';

/// Whether this build carries the dev service. Debug builds do, and so do
/// profile builds made with `--dart-define=flutter_scene.dev_service=true`.
/// Never true in a release build, where everything behind it is dropped.
@internal
const bool kSceneDevService =
    kDebugMode ||
    (kProfileMode && bool.fromEnvironment('flutter_scene.dev_service'));
