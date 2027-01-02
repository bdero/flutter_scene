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
import 'package:scene_3d/src/material/fragment_variants.dart'
    show genericVariantFallbackCount;
import 'package:scene_3d/src/scene_encoder.dart' show pipelineCacheSize;
import 'package:scene_3d/src/shader_variants/exact_variants.dart';
import 'package:vector_math/vector_math.dart' as vm;

const bool _expectVariants = bool.fromEnvironment('EXPECT_EXACT_VARIANTS');

// Fetches each shader when a draw first needs it, as a page that wants the
// smallest download does (`--dart-define=SHADERS_ON_FIRST_USE=true`).
const bool _firstUse = bool.fromEnvironment('SHADERS_ON_FIRST_USE');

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

// The coated scenes below lit only by the environment, and by point, spot
// and area lights.
final _environmentFeatures = SceneFeatures.define(const <SceneFeature>{});
final _localLightFeatures = SceneFeatures.define(const {
  SceneFeature.rectAreaLights,
  SceneFeature.spotShadows,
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
    await Scene.preload(effects: !_firstUse, shaderVariants: !_firstUse);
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
    // The next test draws with them again.
    resetExactShaderVariantsForTesting(exact);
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
    // ignore: avoid_print
    print(
      'SMOKE exact_variants: against generic brighter=${against.brighter} '
      'darker=${against.darker} grid=${against.grid}',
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

  testWidgets('a clearcoat variant built without the other extensions draws '
      'what the generic physical shader does', (tester) async {
    await Scene.preload(effects: !_firstUse, shaderVariants: !_firstUse);
    final exact = loadedExactShaderVariants;
    if (exact == null) {
      expect(_expectVariants, isFalse);
      return;
    }
    final camera = PerspectiveCamera(
      position: vm.Vector3(0, 1.4, 3.2),
      target: vm.Vector3(0, 0.1, 0),
    );
    final scenes = {
      for (final lighting in _CoatLighting.values)
        lighting: _coatedScene(lighting),
    };

    // A slow GPU links a pipeline over several frames, so a frame counts
    // once two in a row agree.
    Future<ByteData> settled(Scene scene) async {
      var last = await _renderTarget(tester, scene, camera);
      for (var i = 0; i < 20; i++) {
        final next = await _renderTarget(tester, scene, camera);
        if (_compare(last, next).differing == 0) return next;
        last = next;
      }
      return last;
    }

    final fallbacksBefore = genericVariantFallbackCount;
    final own = {
      for (final MapEntry(:key, :value) in scenes.entries)
        key: await settled(value),
    };
    final fallbacks = genericVariantFallbackCount - fallbacksBefore;
    resetExactShaderVariantsForTesting();
    final generic = {
      for (final MapEntry(:key, :value) in scenes.entries)
        key: await settled(value),
    };
    resetExactShaderVariantsForTesting(exact);
    for (final scene in scenes.values) {
      scene.dispose();
    }

    // ignore: avoid_print
    print('SMOKE exact_variants coat: fallbacks=$fallbacks');
    expect(fallbacks, 0);
    // Each lighting draws its own frame, so no capture is a stale one.
    for (final lighting in _CoatLighting.values.skip(1)) {
      final previous = _CoatLighting.values[lighting.index - 1];
      final apart = _compare(own[previous]!, own[lighting]!).differing;
      // ignore: avoid_print
      print(
        'SMOKE exact_variants coat ${previous.name} vs ${lighting.name}: '
        'differing=$apart',
      );
      expect(apart, greaterThan(_size * _size ~/ 20));
    }
    for (final lighting in _CoatLighting.values) {
      final against = _compare(own[lighting]!, generic[lighting]!);
      // ignore: avoid_print
      print(
        'SMOKE exact_variants coat ${lighting.name}: lit=${against.lit} '
        'differing=${against.differing} max=${against.max}',
      );
      expect(against.lit, greaterThan(_size * _size ~/ 8));
      expect(against.max, lessThanOrEqualTo(2));
      expect(against.differing, lessThan(_size * _size ~/ 100));
    }
  });
}

// How a coated scene is lit.
enum _CoatLighting { sun, environment, localLights, sunAndSpot }

// Coated spheres on a coated floor, one at a non-default ior, so every
// clearcoat lobe and the base F0 meet each kind of light.
Scene _coatedScene(_CoatLighting lighting) {
  final scene = Scene()..antiAliasingMode = AntiAliasingMode.none;
  PhysicallyBasedMaterial coated(
    vm.Vector4 color, {
    double metallic = 0,
    double roughness = 0.6,
    double clearcoat = 1,
    double clearcoatRoughness = 0.1,
    double ior = 1.5,
  }) => PhysicallyBasedMaterial(definition: _coated)
    ..baseColorFactor = color
    ..metallicFactor = metallic
    ..roughnessFactor = roughness
    ..clearcoat = clearcoat
    ..clearcoatRoughness = clearcoatRoughness
    ..ior = ior;
  Node sphere(double x, Material material) => Node(
    mesh: Mesh(SphereGeometry(radius: 0.45), material),
    localTransform: vm.Matrix4.translationValues(x, 0, 0),
  );
  scene
    ..add(sphere(-1.0, coated(vm.Vector4(0.8, 0.1, 0.1, 1))))
    ..add(
      sphere(
        0,
        coated(
          vm.Vector4(1, 0.8, 0.4, 1),
          metallic: 1,
          roughness: 0.35,
          clearcoat: 0.5,
          clearcoatRoughness: 0.4,
        ),
      ),
    )
    ..add(
      sphere(
        1.0,
        coated(vm.Vector4(0.1, 0.3, 0.8, 1), roughness: 0.9, ior: 1.45),
      ),
    )
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 6, depth: 6),
          coated(vm.Vector4(0.6, 0.6, 0.6, 1), clearcoat: 0.3),
        ),
        localTransform: vm.Matrix4.translationValues(0, -0.45, 0),
      ),
    );
  final sun = DirectionalLight(
    direction: vm.Vector3(-0.4, -1.0, -0.6),
    castsShadow: true,
  );
  Node spot() => Node()
    ..localTransform = vm.Matrix4.translationValues(1.2, 1.8, 1.2)
    ..addComponent(
      SpotLightComponent(
        SpotLight(
          intensity: 6,
          range: 8,
          direction: vm.Vector3(-0.6, -1, -0.6),
          outerConeAngle: 0.7,
          castsShadow: true,
          shadowMapResolution: 512,
        ),
      ),
    );
  switch (lighting) {
    case _CoatLighting.sun:
      scene
        ..features = _features
        ..directionalLight = sun;
      scene.ambientOcclusion.enabled = true;
    case _CoatLighting.environment:
      scene.features = _environmentFeatures;
    case _CoatLighting.localLights:
      scene
        ..features = _localLightFeatures
        ..add(spot())
        ..add(
          Node()
            ..localTransform = vm.Matrix4.translationValues(-1.4, 0.8, 0.8)
            ..addComponent(
              PointLightComponent(PointLight(intensity: 3, range: 6)),
            ),
        )
        ..add(
          Node()
            ..addComponent(
              RectAreaLightComponent(
                RectAreaLight(
                  color: vm.Vector3(1, 0.7, 0.4),
                  intensity: 6,
                  width: 1.6,
                  height: 0.8,
                ),
              ),
            )
            ..lookAtFrom(vm.Vector3(-1.2, 1.4, 1.6), vm.Vector3.zero()),
        )
        ..add(
          Node()
            ..localTransform = vm.Matrix4.translationValues(0.4, 1.2, 1.2)
            ..addComponent(
              SphereAreaLightComponent(
                SphereAreaLight(intensity: 3, radius: 0.2, range: 6),
              ),
            ),
        )
        ..add(
          Node()
            ..localTransform = vm.Matrix4.translationValues(0, 1.0, -0.8)
            ..addComponent(
              TubeAreaLightComponent(
                TubeAreaLight(intensity: 3, length: 1.6, radius: 0.05),
              ),
            ),
        );
    case _CoatLighting.sunAndSpot:
      scene
        ..features = _localLightFeatures
        ..directionalLight = sun
        ..add(spot());
  }
  return scene;
}

// Renders [scene] and reads the frame back from the texture it rendered
// into, which no picture or compositor step has touched.
Future<ByteData> _renderTarget(
  WidgetTester tester,
  Scene scene,
  Camera camera,
) async {
  gpu.Texture? presented;
  for (var i = 0; i < 200; i++) {
    scene.renderToPresenter(
      camera,
      (texture) => presented = texture,
      viewport: Rect2D.fromLTWH(0, 0, _size.toDouble(), _size.toDouble()),
      pixelRatio: 1.0,
    );
    if (presented != null) break;
    // Held for GPU pacing or for shaders still loading.
    await tester.pump(const Duration(milliseconds: 16));
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  final image = presented!.asHostImage() as ui.Image;
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!;
}

// [brighter] and [darker] count the differing pixels where [a] is the
// brighter or the darker one, and [grid] counts them over a 4 by 4 grid of
// the frame, row by row. Rounding spreads over both and over the frame,
// where a term one shader lacks leans one way in one place.
({int differing, int max, int lit, int brighter, int darker, List<int> grid})
_compare(ByteData a, ByteData b) {
  var differing = 0;
  var max = 0;
  var lit = 0;
  var brighter = 0;
  var darker = 0;
  final grid = List<int>.filled(16, 0);
  for (var i = 0; i < a.lengthInBytes; i += 4) {
    var worst = 0;
    var signed = 0;
    for (var c = 0; c < 3; c++) {
      final d = a.getUint8(i + c) - b.getUint8(i + c);
      signed += d;
      if (d.abs() > worst) worst = d.abs();
    }
    if (a.getUint8(i) + a.getUint8(i + 1) + a.getUint8(i + 2) > 30) lit++;
    if (worst > max) max = worst;
    if (worst == 0) continue;
    differing++;
    if (signed > 0) brighter++;
    if (signed < 0) darker++;
    final pixel = i ~/ 4;
    grid[(pixel ~/ _size) * 4 ~/ _size * 4 + (pixel % _size) * 4 ~/ _size]++;
  }
  return (
    differing: differing,
    max: max,
    lit: lit,
    brighter: brighter,
    darker: darker,
    grid: grid,
  );
}
