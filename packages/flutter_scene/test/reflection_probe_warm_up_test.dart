// A reflection probe captured during a sliced warm-up must not keep a capture
// whose draws were skipped for pipelines still compiling (#698). GPU-gated;
// keep it the only test here, since it needs the pipeline cache cold.

import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

Future<(int, int, int)> _diffuseSh0(EnvironmentMap environment) async {
  final image = environment.diffuseShTexture.asImage();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final pixels = bytes!.buffer.asUint8List();
    return (pixels[0], pixels[1], pixels[2]);
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hasGpu = gpuAvailable();

  test('a probe captured during a sliced warm-up sees the scene', () async {
    await Scene.initializeStaticResources();
    final scene = Scene()..maxGpuFramesInFlight = 0;
    addTearDown(scene.dispose);

    // A red unlit room around the probe.
    final red = UnlitMaterial()
      ..baseColorFactor = Vector4(1, 0, 0, 1)
      ..doubleSided = true;
    scene.root.add(Node(mesh: Mesh(CuboidGeometry(Vector3.all(10)), red)));
    final probe = ReflectionProbeComponent(
      extents: Vector3.all(6),
      captureOnActivate: true,
    );
    scene.root.add(Node()..addComponent(probe));

    // A zero budget defers every draw whose pipeline is not built yet.
    await scene.warmUp([
      RenderView(
        camera: PerspectiveCamera(
          position: Vector3(0, 0, 3),
          target: Vector3.zero(),
        ),
      ),
    ], sliceBudget: Duration.zero);

    expect(probe.environment, isNotNull);
    final (r, g, b) = await _diffuseSh0(probe.environment!);
    expect(r, greaterThan(200), reason: 'SH0 was ($r, $g, $b)');
    expect(g, lessThan(50));
    expect(b, lessThan(50));
  }, skip: hasGpu ? false : 'Requires a GPU device.');
}
