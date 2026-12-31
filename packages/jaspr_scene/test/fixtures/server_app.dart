import 'package:jaspr/server.dart';
import 'package:jaspr_scene/jaspr_scene.dart';

// A server program that shows a view. A test compiles it and checks that
// none of the engine came along.
void main() {
  Jaspr.initializeApp();
  runApp(const SceneView(renderMode: SceneRenderMode.onDemand));
}
