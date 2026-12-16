// CustomGeometry on a real GPU context, through a captured frame. Needs Flutter
// GPU (run with --enable-impeller) and impellerc, and skips without them.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_shaders/build.dart'
    show shaderBundleImpellercArguments;
import 'package:flutter_gpu_shaders/environment.dart' show findImpellerC;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

// One varying, which none of the engine's fragment shaders can read.
const _vertex = '''
uniform DrawInfo {
  mat4 model;
  mat4 camera;
} draw_info;
in vec3 position;
out vec2 v_tint;
void main() {
  v_tint = position.xy + 0.5;
  gl_Position = draw_info.camera * draw_info.model * vec4(position, 1.0);
}
''';

const _fragment = '''
in vec2 v_tint;
out vec4 frag_color;
void main() {
  frag_color = vec4(v_tint, 0.5, 1.0);
}
''';

Future<ByteData> _compileBundle(Uri impellerc) async {
  final dir = Directory.systemTemp.createTempSync('custom_geometry_test_');
  try {
    File('${dir.path}/custom.vert').writeAsStringSync(_vertex);
    File('${dir.path}/custom.frag').writeAsStringSync(_fragment);
    final bundle = File('${dir.path}/test.shaderbundle');
    final result = await Process.run(
      impellerc.toFilePath(),
      shaderBundleImpellercArguments(
        outputBundleFilePath: bundle.uri,
        manifestJson: jsonEncode({
          'CustomVertex': {'type': 'vertex', 'file': '${dir.path}/custom.vert'},
          'CustomFragment': {
            'type': 'fragment',
            'file': '${dir.path}/custom.frag',
          },
        }),
        manifestDirectory: dir.uri,
        shaderLibDirectory: impellerc.resolve('./shader_lib'),
        glesLanguageVersion: 300,
      ),
    );
    if (result.exitCode != 0) {
      throw StateError('impellerc failed: ${result.stderr}${result.stdout}');
    }
    return ByteData.sublistView(bundle.readAsBytesSync());
  } finally {
    dir.deleteSync(recursive: true);
  }
}

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  Uri? impellerc;
  try {
    impellerc = await findImpellerC();
  } catch (_) {
    impellerc = null;
  }
  final skip = !gpuAvailable()
      ? 'no GPU context in this environment'
      : impellerc == null
      ? 'impellerc not found in the SDK cache'
      : false;

  test(
    'each instance binds its transform, outside the depth prepass',
    () async {
      await Scene.initializeStaticResources();
      final library = (await gpu.loadShaderLibraryFromBytesAsync(
        await _compileBundle(impellerc!),
      ))!;
      final previous = Scene.debugAllowRenderGraphCapture;
      Scene.debugAllowRenderGraphCapture = true;
      addTearDown(() => Scene.debugAllowRenderGraphCapture = previous);

      final scene = Scene()..maxGpuFramesInFlight = 0;
      scene.ambientOcclusion.enabled = true;
      addTearDown(scene.dispose);

      final drawnAt = <double>[];
      final values = Float32List(32);
      final geometry =
          CustomGeometry(
              vertexShader: library['CustomVertex']!,
              layout: const VertexLayoutDescriptor(
                buffers: [
                  VertexBufferDescriptor(
                    strideInBytes: 12,
                    attributes: [
                      VertexAttributeDescriptor(
                        name: 'position',
                        format: gpu.VertexFormat.float32x3,
                        offsetInBytes: 0,
                      ),
                    ],
                  ),
                ],
              ),
              onBind: (draw) {
                drawnAt.add(draw.modelTransform.getTranslation().x);
                values
                  ..setRange(0, 16, draw.modelTransform.storage)
                  ..setRange(16, 32, draw.cameraTransform.storage);
                draw.setUniformBlock('DrawInfo', ByteData.sublistView(values));
              },
            )
            ..uploadVertexStreams(
              [
                Float32List.fromList([
                  -0.5, -0.5, 0, //
                  0.5, -0.5, 0,
                  0, 0.5, 0,
                ]),
              ],
              3,
              indices: Uint16List.fromList([0, 1, 2]),
            )
            ..setLocalBounds(
              Aabb3.minMax(Vector3(-0.5, -0.5, 0), Vector3(0.5, 0.5, 0)),
              Sphere.centerRadius(Vector3.zero(), 1),
            );
      final instances = InstancedMesh(
        geometry: geometry,
        material: ShaderMaterial(
          fragmentShader: library['CustomFragment']!,
          cullingMode: gpu.CullMode.none,
        ),
      );
      for (final x in [-1.0, 0.0, 1.0]) {
        instances.addInstance(Matrix4.translationValues(x, 0, 0));
      }
      scene.add(
        Node(
          name: 'custom',
          localTransform: Matrix4.translationValues(0.25, 0, 0),
        )..addComponent(InstancedMeshComponent(instances)),
      );
      scene.add(
        Node(
          name: 'box',
          mesh: Mesh(
            CuboidGeometry(Vector3.all(0.5)),
            PhysicallyBasedMaterial(),
          ),
          localTransform: Matrix4.translationValues(0, -1, 0),
        ),
      );

      // The first frame otherwise waits on the material's shader reflection.
      await Scene.preload();
      final future = scene.captureRenderGraph(
        request: const RenderGraphCaptureRequest(captureImages: false),
      );
      final recorder = ui.PictureRecorder();
      scene.render(
        PerspectiveCamera(position: Vector3(0, 0, 6), target: Vector3.zero()),
        ui.Canvas(recorder),
        viewport: const ui.Rect.fromLTWH(0, 0, 64, 64),
        pixelRatio: 1.0,
      );
      recorder.endRecording().dispose();
      final capture = await future;

      Iterable<CapturedDraw> customIn(DrawPhase phase) => capture.draws.where(
        (draw) =>
            draw.phase == phase && (draw.nodePath?.endsWith('custom') ?? false),
      );
      expect(customIn(DrawPhase.depth), isEmpty);
      expect(customIn(DrawPhase.opaque), hasLength(3));
      expect(drawnAt, [-0.75, 0.25, 1.25]);
      expect(
        capture.draws.where((draw) => draw.phase == DrawPhase.depth),
        isNotEmpty,
      );
    },
    skip: skip,
  );
}
