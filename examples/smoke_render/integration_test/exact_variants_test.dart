// The shader variants a build makes for this app (`shader_variants: exact`)
// against the generic ones every app ships: one scene drawn with each, which
// must come out the same.
//
// This file is the app the build plans for, so it reaches only what its one
// scene uses, and the plan is narrower than the generic shaders. A debug
// build makes no variants, and the test then only says so. Pass
// `--dart-define=EXPECT_EXACT_VARIANTS=true` to fail without them.
//
// Not part of the smoke matrix. `tools/shader_variants/opt_in.sh` turns the
// variants on for this app in the workspace pubspec, and
// `tools/shader_variants/run_web.sh` builds this file as a release web app
// and runs it in headless Chrome.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/material/fragment_variants.dart'
    show genericVariantFallbackCount;
import 'package:scene_world_3d/src/scene_encoder.dart' show pipelineCacheSize;
import 'package:scene_world_3d/src/shader_variants/exact_variants.dart';
import 'package:vector_math/vector_math.dart' as vm;

const bool _expectVariants = bool.fromEnvironment('EXPECT_EXACT_VARIANTS');

const int _size = 256;

final _coated = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.clearcoat,
  },
);

final _glass = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.transmission,
  },
);

extension type const _GlowFeature._(String name) implements FmatFeature {
  static const stripes = _GlowFeature._('stripes');
}

const _glowSource = FmatSource<_GlowFeature>('assets/feature_glow.fmat');

final _striped = FmatMaterial.define(
  _glowSource,
  features: const {_GlowFeature.stripes},
);

// The families the build names the app material's variants by, one for the
// definition above and one for a load with no definition.
const String _stripedFamily = 'smoke_render/assets/feature_glow[stripes]';
const String _plainFamily = 'smoke_render/assets/feature_glow[]';

// The sun keeps its default filter and nothing tints its shadow, which the
// build cannot tell from the code, so the scene says what it uses.
final _features = SceneFeatures.define(const {
  SceneFeature.shadows,
  SceneFeature.ambientOcclusion,
});

// A sun that casts shadows and ambient occlusion over one material of each
// lit shader: standard, opaque physical, transmissive, and the app's own
// `.fmat` under two definitions.
Scene _scene(FmatMaterial striped, FmatMaterial plain) {
  final scene = Scene()
    ..features = _features
    ..antiAliasingMode = AntiAliasingMode.none
    ..directionalLight = DirectionalLight(
      direction: vm.Vector3(-0.4, -1.0, -0.6),
      castsShadow: true,
    );
  scene.ambientOcclusion.enabled = true;
  Node cube(double x, double size, Material material, {double z = 0.4}) => Node(
    mesh: Mesh(CuboidGeometry(vm.Vector3.all(size)), material),
    localTransform: vm.Matrix4.translationValues(x, 0, x == 0 ? 0 : z),
  );
  return scene
    ..add(cube(0, 1, PhysicallyBasedMaterial()..roughnessFactor = 0.4))
    ..add(cube(-0.8, 0.6, striped, z: 1.6))
    ..add(cube(0.8, 0.6, plain, z: 1.6))
    ..add(
      cube(
        -1.4,
        0.8,
        PhysicallyBasedMaterial(definition: _coated)
          ..baseColorFactor = vm.Vector4(0.8, 0.1, 0.1, 1)
          ..roughnessFactor = 0.6
          ..clearcoat = 1.0
          ..clearcoatRoughness = 0.1,
      ),
    )
    ..add(
      cube(
        1.4,
        0.8,
        PhysicallyBasedMaterial(definition: _glass)
          ..baseColorFactor = vm.Vector4(0.6, 0.9, 0.7, 1)
          ..roughnessFactor = 0.2
          ..transmission = 0.9,
      ),
    )
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 6, depth: 6),
          PhysicallyBasedMaterial()..roughnessFactor = 0.8,
        ),
        localTransform: vm.Matrix4.translationValues(0, -0.5, 0),
      ),
    );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the variants built for this app draw what the generic ones '
      'do', (tester) async {
    await Scene.preload();
    final scene = _scene(
      // Loads in the background, and joins its variants when it lands.
      FmatMaterial(_striped),
      await loadFmatMaterial('assets/feature_glow.fmat'),
    );
    final camera = PerspectiveCamera(
      position: vm.Vector3(2, 2, 4),
      target: vm.Vector3.zero(),
    );
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox.square(
              dimension: _size.toDouble(),
              child: SceneView(scene, camera: camera),
            ),
          ),
        ),
      ),
    );

    Future<ByteData> capture() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return bytes!;
    }

    // The variants load beside the generic shaders, a moment after them.
    for (var i = 0; i < 40 && loadedExactShaderVariants == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final exact = loadedExactShaderVariants;
    // ignore: avoid_print
    print(
      'SMOKE exact_variants: loaded=${exact?.count ?? 0} '
      'webgpu=${gpu.useWebGpuBackend}',
    );
    if (exact == null) {
      expect(
        _expectVariants,
        isFalse,
        reason:
            'This build made no shader variants for the app. It needs a '
            'profile or release build with shader_variants: exact.',
      );
      // ignore: avoid_print
      print('SMOKE exact_variants: none built, nothing to compare');
      return;
    }

    // The app's own material has variants for each way it is drawn here.
    final ownVariants = [
      exact.variantsOf(_stripedFamily).length,
      exact.variantsOf(_plainFamily).length,
    ];
    // ignore: avoid_print
    print('SMOKE exact_variants: app material variants=$ownVariants');
    expect(ownVariants, everyElement(greaterThan(0)));

    // A slow GPU links a pipeline over several frames and the draws that
    // need it wait, so a frame counts once two captures in a row agree.
    Future<ByteData> settled() async {
      var last = await capture();
      for (var i = 0; i < 20; i++) {
        final next = await capture();
        if (_compare(last, next).differing == 0) return next;
        last = next;
      }
      return last;
    }

    final first = await settled();
    final second = await capture();
    final fallbacks = genericVariantFallbackCount;
    final pipelines = pipelineCacheSize;
    resetExactShaderVariantsForTesting();
    final generic = await settled();
    // The generic shaders are other shaders, so drawing with them built new
    // pipelines. Without this the comparison could be a frame with itself.
    final genericPipelines = pipelineCacheSize - pipelines;

    final repeat = _compare(first, second);
    final against = _compare(first, generic);
    // ignore: avoid_print
    print(
      'SMOKE exact_variants: fallbacks=$fallbacks lit=${against.lit} '
      'genericPipelines=$genericPipelines '
      'repeat differing=${repeat.differing} max=${repeat.max}, '
      'generic differing=${against.differing} max=${against.max}',
    );
    // The scene is on screen, not a blank frame.
    expect(against.lit, greaterThan(_size * _size ~/ 4));
    // Every draw found a variant built for it.
    expect(fallbacks, 0);
    expect(genericPipelines, greaterThan(0));
    // The frame held still, so a difference below is the shaders'.
    expect(repeat.differing, 0);
    // The same code under fewer defines, so a few pixels a level apart at
    // most, from the compiler ordering the arithmetic differently.
    expect(against.max, lessThanOrEqualTo(2));
    expect(against.differing, lessThan(_size * _size ~/ 100));
  });
}

({int differing, int max, int lit}) _compare(ByteData a, ByteData b) {
  var differing = 0;
  var max = 0;
  var lit = 0;
  for (var i = 0; i < a.lengthInBytes; i += 4) {
    var worst = 0;
    for (var c = 0; c < 3; c++) {
      final d = (a.getUint8(i + c) - b.getUint8(i + c)).abs();
      if (d > worst) worst = d;
    }
    if (a.getUint8(i) + a.getUint8(i + 1) + a.getUint8(i + 2) > 30) lit++;
    if (worst > max) max = worst;
    if (worst > 0) differing++;
  }
  return (differing: differing, max: max, lit: lit);
}
