// The app the published consumer check builds against pub.dev's packages.
// It is copied into a new project, which is where its imports resolve.
// ignore_for_file: depend_on_referenced_packages

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

void main() => runApp(const ConsumerCheck());

class ConsumerCheck extends StatefulWidget {
  const ConsumerCheck({super.key});

  @override
  State<ConsumerCheck> createState() => _ConsumerCheckState();
}

class _ConsumerCheckState extends State<ConsumerCheck> {
  final Scene _scene = Scene();

  @override
  void initState() {
    super.initState();
    _scene.add(
      Node(mesh: Mesh(CuboidGeometry(Vector3(1, 1, 1)), UnlitMaterial())),
    );
  }

  @override
  Widget build(BuildContext context) => SceneView(_scene);
}
