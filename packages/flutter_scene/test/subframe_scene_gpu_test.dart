// Sub-frame scene samples re-pose nodes and skinning (and set material time)
// between multiple lit scene renders in one frame, returning per-sample color
// and linear view-space depth targets. Needs Flutter GPU/impeller.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_gpu_shaders/environment.dart' show findImpellerC;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene3d/src/fmat/fmat_bytes_library.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/runtime_compile.dart';

import 'support/gpu_available.dart';

const int _size = 16;

UnskinnedGeometry _quad() {
  final positions = <double>[
    -2, -2, 0, 2, -2, 0, 2, 2, 0, //
    -2, 2, 0, //
  ];
  return MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    indices: const [0, 1, 2, 0, 2, 3],
  );
}

gpu.Texture _target() => gpu.gpuContext.createTexture(
  gpu.StorageMode.devicePrivate,
  _size,
  _size,
  format: gpu.PixelFormat.r8g8b8a8UNormInt,
  enableRenderTargetUsage: true,
  enableShaderReadUsage: true,
);

class _CopyProbe extends CustomRenderPass {
  _CopyProbe(
    this.times,
    this.prepare, {
    this.includeViewBackground = false,
    this.clearColor,
  });

  final Vector4? clearColor;

  final bool includeViewBackground;

  final List<double> times;
  final void Function(double time) prepare;
  final List<gpu.Texture> colors = [];
  final List<gpu.Texture> depths = [];

  static final gpu.Shader _copy = baseShaderLibrary['CopyFragment']!;

  @override
  String get name => includeViewBackground
      ? 'subframe_background_probe'
      : 'subframe_copy_probe';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  void execute(RenderPassContext context) {
    while (colors.length < times.length) {
      colors.add(_target());
      depths.add(_target());
    }
    context.drawLitSceneSubframes(
      times: times,
      includeViewBackground: includeViewBackground,
      clearColor: clearColor,
      prepare: prepare,
      onSample: (sample) {
        context.applyShader(
          _copy,
          target: colors[sample.index],
          textures: {'source_texture': sample.color},
        );
        context.applyShader(
          _copy,
          target: depths[sample.index],
          textures: {'source_texture': sample.depth},
        );
      },
    );
  }
}

Future<List<int>> _pixel(gpu.Texture texture) async {
  final image = texture.asImage();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final offset = ((_size ~/ 2) * _size + _size ~/ 2) * 4;
    return [for (var i = 0; i < 4; i++) bytes.getUint8(offset + i)];
  } finally {
    image.dispose();
  }
}

Future<void> _render(Scene scene, PerspectiveCamera camera) async {
  final recorder = ui.PictureRecorder();
  scene.render(
    camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
}

void main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  Uri? impellerc;
  try {
    impellerc = await findImpellerC();
  } catch (_) {
    impellerc = null;
  }
  final gpuReady = gpuAvailable();
  final skip = !gpuReady
      ? 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.'
      : impellerc == null
      ? 'impellerc not found in the SDK cache'
      : false;

  setUpAll(() async {
    if (skip == false) await Scene.initializeStaticResources();
  });

  test('subframes opt into the view backdrop image and its linear encoding', () async {
    final scene = Scene()..toneMapping = ToneMappingMode.linear;
    addTearDown(scene.dispose);
    final view = RenderView(
      camera: PerspectiveCamera(),
      clearColor: Vector4(1, 0, 0, 1),
      skybox: Skybox(
        ImageSkySource(
          Texture2D.fromPixels(
            Uint8List.fromList([0, 128, 0, 255]),
            1,
            1,
            sampling: const TextureSampling(mipmaps: false),
          ),
          isLinear: true,
        ),
      ),
    );
    final plain = _CopyProbe(const [0], (_) {});
    final composite = _CopyProbe(
      const [0, 1],
      (_) {},
      includeViewBackground: true,
    );
    scene.addRenderPass(plain);
    scene.addRenderPass(composite);
    final recorder = ui.PictureRecorder();
    scene.renderViews(
      [view],
      ui.Canvas(recorder),
      region: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
      pixelRatio: 1,
    );
    recorder.endRecording().dispose();

    expect(await _pixel(plain.colors.single), [0, 0, 0, 0]);
    for (final color in composite.colors) {
      final pixel = await _pixel(color);
      expect(pixel[0], 0);
      expect(pixel[1], inInclusiveRange(126, 130));
      expect(pixel[3], 255);
    }
  }, skip: skip);

  test('subframes inherit a solid view clear unless overridden', () async {
    for (final override in [false, true]) {
      final scene = Scene()..toneMapping = ToneMappingMode.linear;
      addTearDown(scene.dispose);
      final probe = _CopyProbe(
        const [0],
        (_) {},
        includeViewBackground: true,
        clearColor: override ? Vector4(0, 0, 1, 1) : null,
      );
      scene.addRenderPass(probe);
      final recorder = ui.PictureRecorder();
      scene.renderViews(
        [
          RenderView(
            camera: PerspectiveCamera(),
            clearColor: Vector4(1, 0, 0, 1),
          ),
        ],
        ui.Canvas(recorder),
        region: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
        pixelRatio: 1,
      );
      recorder.endRecording().dispose();
      expect(
        await _pixel(probe.colors.single),
        override ? [0, 0, 255, 255] : [255, 0, 0, 255],
      );
    }
  }, skip: skip);

  test('sub-frame samples re-pose the scene with color and depth', () async {
    final scene = Scene()..toneMapping = ToneMappingMode.linear;
    final node = Node(
      mesh: Mesh(
        _quad(),
        UnlitMaterial()
          ..baseColorFactor = Vector4(1.0, 0.0, 0.0, 1.0)
          ..doubleSided = true,
      ),
    );
    scene.add(node);
    final probe = _CopyProbe(const [0.0, 1.0], (time) {
      // Move the quad toward the camera: view depth falls from 0.5 to 0.3.
      node.position = Vector3(0, 0, 0.2 * time);
    });
    scene.addRenderPass(probe);
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 0.5),
      target: Vector3.zero(),
      fovNear: 0.01,
      fovFar: 10,
    );

    await _render(scene, camera);

    final color0 = await _pixel(probe.colors[0]);
    final color1 = await _pixel(probe.colors[1]);
    final depth0 = await _pixel(probe.depths[0]);
    final depth1 = await _pixel(probe.depths[1]);
    // Both samples see the red quad.
    expect(color0[0], greaterThan(200));
    expect(color1[0], greaterThan(200));
    // The second sample was re-posed closer to the camera.
    expect(depth0[0], inInclusiveRange(100, 150));
    expect(depth1[0], inInclusiveRange(55, 100));
    expect(depth1[0], lessThan(depth0[0] - 15));
  }, skip: skip);

  test('sub-frame samples re-pose skinned meshes', () async {
    final skin = Skin()
      ..joints.add(Node())
      ..inverseBindMatrices.add(Matrix4.identity());
    final positions = <double>[
      -1, -1, 0, 1, -1, 0, 1, 1, 0, //
      -1, 1, 0, //
    ];
    final floats = Float32List(4 * 26);
    for (var v = 0; v < 4; v++) {
      final base = v * 26;
      floats[base] = positions[v * 3];
      floats[base + 1] = positions[v * 3 + 1];
      floats[base + 2] = positions[v * 3 + 2];
      floats[base + 5] = 1.0; // normal.z
      floats[base + 10] = 1.0; // color.r
      floats[base + 11] = 1.0; // color.g
      floats[base + 12] = 1.0; // color.b
      floats[base + 13] = 1.0; // color.a
      floats[base + 22] = 1.0; // weights.x, joint 0
    }
    final geometry = SkinnedGeometry()
      ..setLocalBounds(
        Aabb3.minMax(Vector3(-1, -1, -1), Vector3(1, 1, 1)),
        Sphere.centerRadius(Vector3.zero(), 2),
      )
      ..uploadVertexData(
        floats,
        4,
        Uint16List.fromList(const [0, 1, 2, 0, 2, 3]),
      );
    final scene = Scene()..toneMapping = ToneMappingMode.linear;
    scene.add(
      Node(
        mesh: Mesh(
          geometry,
          UnlitMaterial()
            ..baseColorFactor = Vector4(0.0, 1.0, 0.0, 1.0)
            ..doubleSided = true,
        ),
      )..skin = skin,
    );
    final probe = _CopyProbe(const [0.0, 1.0], (time) {
      skin.joints.first!.localTransform = Matrix4.translationValues(
        0,
        0,
        0.2 * time,
      );
    });
    scene.addRenderPass(probe);
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 0.5),
      target: Vector3.zero(),
      fovNear: 0.01,
      fovFar: 10,
    );

    await _render(scene, camera);

    final color0 = await _pixel(probe.colors[0]);
    final color1 = await _pixel(probe.colors[1]);
    final depth0 = await _pixel(probe.depths[0]);
    final depth1 = await _pixel(probe.depths[1]);
    expect(color0[1], greaterThan(200));
    expect(color1[1], greaterThan(200));
    expect(depth0[0], inInclusiveRange(100, 150));
    expect(depth1[0], inInclusiveRange(55, 100));
    expect(depth1[0], lessThan(depth0[0] - 15));
  }, skip: skip);

  test('material time follows each sub-frame sample time', () async {
    const source = '''
material {
  name: "SubframeTime",
  shading_model: unlit,
  engine_inputs: [scene_depth],
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0, 0.0, GetTime(), 1.0);
    PrepareMaterial(material);
  }
}
''';
    final cacheDir = Directory.systemTemp.createTempSync('subframe_fmat_');
    addTearDown(() => cacheDir.deleteSync(recursive: true));
    final compiler = FmatRuntimeCompiler(
      impellerc: impellerc!,
      includeDirectories: [Directory('shaders').absolute.uri],
      cacheDirectory: cacheDir,
    );
    final compiled = await compiler.compile(source, fileName: 'time.fmat');
    final library = await FmatBytesLibrary.load(
      compiled.shaderBundle,
      compiled.sidecar,
    );
    final material = library.createMaterial(compiled.entryName);

    final scene = Scene()..toneMapping = ToneMappingMode.linear;
    final node = Node(mesh: Mesh(_quad(), material));
    scene.add(node);
    final probe = _CopyProbe(const [0.25, 0.75], (time) {
      node.position = Vector3.zero();
    });
    scene.addRenderPass(probe);
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 0.5),
      target: Vector3.zero(),
      fovNear: 0.01,
      fovFar: 10,
    );

    await _render(scene, camera);

    final first = await _pixel(probe.colors[0]);
    final second = await _pixel(probe.colors[1]);
    expect(first[0], greaterThan(200));
    expect(first[2], inInclusiveRange(45, 85));
    expect(second[2], inInclusiveRange(170, 210));
  }, skip: skip);
}
