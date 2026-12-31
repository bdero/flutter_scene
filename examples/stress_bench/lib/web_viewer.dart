// A model viewer in its simplest form inside Flutter: a lit model under the
// studio environment on a ground that catches its shadow, with no post
// effects. The download budget measures the engine's share of this page
// (tools/standalone_web/budget.mjs). Web only.
import 'package:flutter/widgets.dart' hide Matrix4;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

void main() => runApp(const _Viewer());

class _Viewer extends StatefulWidget {
  const _Viewer();

  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> {
  Scene? _scene;
  bool _reported = false;
  final Camera _camera = PerspectiveCamera(
    position: Vector3(2.6, 2.2, 4.0),
    target: Vector3(0, 0.9, 0),
  );

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // The page fetches the shaders it draws with and leaves the rest for
    // first use.
    await Scene.preload(effects: false, shaderVariants: false);
    final scene = Scene()..environment = EnvironmentMap.studio();
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(castsShadow: true, shadowMaxDistance: 12.0),
          Vector3(-0.5, -1.0, -0.4),
        ),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 12.0, depth: 12.0),
          ShadowCatcherMaterial(shadowIntensity: 0.6),
        ),
      ),
    );
    // Stands in for a model, which the budget leaves out.
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 0.7),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(0.1, 0.5, 0.9, 1.0)
            ..roughnessFactor = 0.35,
        ),
      )..localTransform = Matrix4.translation(Vector3(0, 0.9, 0)),
    );
    if (mounted) setState(() => _scene = scene);
  }

  Camera _cameraFor(Duration elapsed) {
    if (!_reported && _scene!.shownFrameCount >= 1) {
      _reported = true;
      // The first frame is on screen. The probe waits for this.
      web.document.documentElement!.setAttribute('data-scene', 'ready');
    }
    return _camera;
  }

  @override
  Widget build(BuildContext context) {
    final scene = _scene;
    if (scene == null) return const SizedBox.expand();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SceneView(scene, cameraBuilder: _cameraFor),
    );
  }
}
