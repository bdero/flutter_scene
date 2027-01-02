import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' hide RenderView;
import 'package:flutter/services.dart';
import 'package:flutter_scene/gpu.dart' as gpu show ExternalTargetHandleKind;
import 'package:flutter_scene/noise.dart';
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/components/text_component.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu_shim;
// ignore: implementation_imports
import 'package:scene3d/src/render/env_prefilter.dart'
    show radiancePrefilterPending;
// ignore: implementation_imports
import 'package:scene3d/src/render/frame_transients.dart'
    show rendererSubmissions;
// ignore: implementation_imports
import 'package:scene3d/src/render/region_copy.dart' show copyTextureToRegion;
// ignore: implementation_imports
import 'package:scene3d/src/render/shadow_pass.dart'
    show debugDisableSharedShadowTiles;
// ignore: implementation_imports
import 'package:scene3d/src/texture/basisu/basis_ktx2_loader.dart'
    show StandardKtx2Upload;
import 'package:flutter_test/flutter_test.dart' hide testWidgets;
import 'package:integration_test/integration_test.dart';
import 'package:smoke_render/emulated_xr_smoke.dart';
import 'package:scene_text/scene_text.dart';
import 'package:smoke_render/smoke_scenes.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'capture_store.dart';
import 'lose_context.dart';
import 'smoke_expectations.dart';

const _expectedAndroidImpellerBackend = String.fromEnvironment(
  'SMOKE_EXPECTED_ANDROID_IMPELLER_BACKEND',
);
const _androidManifestChannel = MethodChannel(
  'dev.bdero.smoke_render/android_manifest',
);

/// Restricts the run to some scenes, for iterating on them locally without
/// paying for the whole matrix. Pass `--dart-define=SMOKE_ONLY=<id>` or
/// several ids separated by commas.
const _onlyScene = String.fromEnvironment('SMOKE_ONLY');

/// Whether this web build renders through the WebGPU backend, which the
/// WebXR runtime cannot draw with.
const _webGpuBackend = bool.fromEnvironment('flutter_scene.webgpu');

/// Whether each capture is also printed to the console, base64 in chunks
/// (`PNGCHUNK <name> <index> <count> <data>`), for a run in a headless
/// browser with no driver to hand the frames to.
const _printCaptures = bool.fromEnvironment('SMOKE_PRINT_PNG');

void _printCapture(String name, List<int> png) {
  if (!_printCaptures) return;
  const chunk = 6000;
  final encoded = base64Encode(png);
  final count = (encoded.length / chunk).ceil();
  for (var i = 0; i < count; i++) {
    final end = math.min(encoded.length, (i + 1) * chunk);
    // ignore: avoid_print
    print('PNGCHUNK $name $i $count ${encoded.substring(i * chunk, end)}');
  }
}

final Set<String> _onlyScenes = _onlyScene.isEmpty
    ? const {}
    : _onlyScene.split(',').toSet();

// The app material the background load probe draws, with one of its
// features on.
extension type const _GlowFeature._(String name) implements FmatFeature {
  static const stripes = _GlowFeature._('stripes');
}

final _glowStripes = FmatMaterial.define(
  const FmatSource<_GlowFeature>('assets/feature_glow.fmat'),
  features: const {_GlowFeature.stripes},
);

// Material feature sets only the warm-up progress probe draws.
final _warmUpSheen = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {PhysicallyBasedFeature.sheen},
);
final _warmUpCoat = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.clearcoat,
    PhysicallyBasedFeature.iridescence,
  },
);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final captures = <String, String>{};

  // Android CI runs the app without a host driver and polls these instead.
  var finished = 0;
  tearDown(() => recordFinishedTests(++finished));
  unawaited(
    binding.allTestsPassed.future.then(
      (passed) => storeSummary(passed, {
        for (final failure in binding.failureMethodsDetails)
          failure.methodName: failure.details ?? '',
      }),
    ),
  );

  if (_expectedAndroidImpellerBackend.isNotEmpty) {
    testWidgets('Android requests the expected Impeller backend', (_) async {
      expect(defaultTargetPlatform, TargetPlatform.android);
      expect(kIsWeb, isFalse);

      final backend = await _androidManifestChannel.invokeMethod<String>(
        'getApplicationMetadataValue',
        'io.flutter.embedding.android.ImpellerBackend',
      );

      expect(backend, _expectedAndroidImpellerBackend);
    });
  }

  for (final smoke in kSmokeScenes) {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains(smoke.id)) continue;
    testWidgets('${smoke.id} renders a sane frame', (tester) async {
      if (await alreadyPassed(smoke.id)) {
        // ignore: avoid_print
        print('SMOKE ${smoke.id}: passed in an earlier attempt, skipped');
        return;
      }
      // Let Flutter render one ordinary frame before touching flutter_scene.
      // Android GLES can race GPU context setup if Scene initialization uploads
      // textures before the first frame has established the backend context.
      await tester.pumpWidget(
        const MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
        ),
      );
      await tester.pump();

      // flutter_scene gates rendering on this future. Wait before building the
      // smoke scene: Geometry/Material constructors touch the shader bundle,
      // which must be loaded before SmokeSceneView constructs them.
      await Scene.preload(smaa: true);
      await smoke.preload?.call();
      if (!(smoke.supported?.call() ?? true)) {
        // ignore: avoid_print
        print('SMOKE ${smoke.id}: unsupported on this device, skipped');
        return;
      }

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: kSmokeClear,
            body: Center(child: SmokeSceneView(smoke)),
          ),
        ),
      );

      // Let the post-ready repaint and GPU frames settle. Android software
      // renderers need fewer, longer frames to stay below emulator watchdogs.
      // TODO(smoke): restore multi-frame Android settling when the emulator
      // watchdog no longer terminates sustained software rendering.
      final isAndroid =
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
      final baseFrames = isAndroid ? 1 : 20;
      final settleStep = Duration(milliseconds: 1000 ~/ baseFrames);
      // A converging feature (the irradiance field, a temporal resolve) has
      // nothing to show in one frame, so its scene asks for more.
      final settleFrames = isAndroid
          ? smoke.requiredFrames
          : (smoke.warmupFrames > baseFrames ? smoke.warmupFrames : baseFrames);
      final boundary =
          smokeSceneKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;

      // The build above painted the first frame; let it finish so no pump
      // below is paced and every one renders.
      await _settleGpu();
      final scene = tester
          .state<SmokeSceneViewState>(find.byType(SmokeSceneView))
          .scene;
      var paced = false;
      for (var i = 0; i < settleFrames; i++) {
        paced = await _pumpSettled(
          tester,
          scene,
          settleStep,
          markNeedsPaint: i > 0 ? boundary.markNeedsPaint : null,
        );
      }
      await _drainRadianceFills(tester, scene, settleStep, boundary);
      await _capturableFrame(tester, scene, settleStep, paced, boundary);

      final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;

      // Hand the PNG to the host driver (writes it outside the app sandbox).
      // Platform is distinguished by the Argos build-name, not the filename.
      final pngBytes = png.buffer.asUint8List();
      captures['${smoke.id}.png'] = base64Encode(pngBytes);
      await storeCapture('${smoke.id}.png', pngBytes);
      _printCapture(smoke.id, pngBytes);

      final stats = _frameStats(rgba, image.width, image.height);
      final colorPass = _colorPassCounters(scene);
      // ignore: avoid_print
      print(
        'SMOKE ${smoke.id}: ${image.width}x${image.height} '
        'paced=${scene.pacedFrameCount} '
        'settleMaxMs=$_settleMaxMs settleTimeouts=$_settleTimeouts '
        'repumps=$_repumps '
        'cornersClear=${stats.cornersClear} '
        'centerCoverage=${stats.centerNonClearFraction.toStringAsFixed(3)} '
        'fgLuma=${stats.foregroundMeanLuma.toStringAsFixed(1)} '
        'colors=${stats.distinctColors} '
        'draws=${colorPass?.draws} submitted=${colorPass?.submitted} '
        'culled=${colorPass?.culled}',
      );
      _settleMaxMs = _settleTimeouts = _repumps = 0;

      // Reference-free render-sanity checks (catch black screen / nothing /
      // unlit). The visual diff service catches subtler "renders, but changed".
      if (!smoke.fullCoverage) {
        expect(
          stats.cornersClear,
          isTrue,
          reason: 'corners are not the clear color; the surface did not clear',
        );
      }
      expect(
        stats.centerNonClearFraction,
        greaterThan(0.05),
        reason: 'little or no geometry drew in the center',
      );
      expect(
        stats.foregroundMeanLuma,
        greaterThan(20),
        reason: 'foreground is ~black; lighting or textures may have broken',
      );
      // A loose backstop against a flat/uniform fill; corners, coverage, and
      // foreground luma above are the primary blank detectors. Kept very low
      // because this metric is noisy: it is dominated by the anti-aliased
      // clear/geometry edge, software rasterizers (llvmpipe on the Linux CI,
      // SwiftShader on web) produce far fewer distinct values than hardware,
      // and a flat-shaded surface legitimately covers only a handful of values
      // there (the toon material on a flat-normal cuboid renders ~12 distinct
      // colors on the software rasterizers, versus far more on a real GPU).
      expect(
        stats.distinctColors,
        greaterThan(8),
        reason: 'frame looks uniform; possible blank render',
      );
      // A scene may bound the pixels its surfaces fight over (z-fighting).
      final maxConflictPixels = smoke.maxDepthConflictPixels;
      if (maxConflictPixels != null) {
        final report = await scene.probeDepthConflicts(width: 256, height: 256);
        // ignore: avoid_print
        print(
          'SMOKE ${smoke.id}: depthConflicts=${report.conflicts.length} '
          'pixels=${report.conflictPixelCount}\n${report.describe(limit: 4)}',
        );
        expect(
          report.conflictPixelCount,
          lessThanOrEqualTo(maxConflictPixels),
          reason: report.describe(limit: 4),
        );
      }
      // A scene may bound off-hue pixels.
      final maxHueOutliers = smoke.maxHueOutliers;
      if (maxHueOutliers != null) {
        final outliers = _hueOutliers(rgba);
        // ignore: avoid_print
        print('SMOKE ${smoke.id}: hueOutliers=$outliers');
        expect(
          outliers,
          lessThanOrEqualTo(maxHueOutliers),
          reason: 'pixels bluer than red in a warm and neutral scene',
        );
      }
      // A scene may pin counters instead of pixels.
      final expectedCounters = smoke.colorPassCounters;
      if (expectedCounters != null) {
        expect(colorPass, isNotNull, reason: 'no ScenePass in the frame stats');
        final actual = colorPass!.toJson();
        for (final entry in expectedCounters.entries) {
          expect(
            actual[entry.key],
            entry.value,
            reason: 'ScenePass ${entry.key} for the captured frame',
          );
        }
      }
      if (smoke.id == 'depth_bias_rebind') {
        // The hidden square is the only green in the frame.
        var green = 0;
        for (var p = 0; p < rgba.lengthInBytes; p += 4) {
          if (rgba.getUint8(p + 1) > 128 && rgba.getUint8(p) < 100) green++;
        }
        expect(
          green,
          0,
          reason: 'a draw after the full geometry bind kept its depth bias',
        );
      }
      if (smoke.id == 'primitive_assignment') {
        // Red is only the replaced material, and blue above the green box's
        // top is only the replaced tall geometry.
        var red = 0, green = 0, tallBlue = 0, top = image.height;
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            final p = (y * image.width + x) * 4;
            final r = rgba.getUint8(p), g = rgba.getUint8(p + 1);
            final b = rgba.getUint8(p + 2);
            if (r > 100 && g < r ~/ 2 && b < r ~/ 2) red++;
            if (g > 100 && r < g ~/ 2 && b < g ~/ 2) {
              green++;
              if (y < top) top = y;
            }
          }
        }
        for (var y = 0; y < top - 2; y++) {
          for (var x = 0; x < image.width; x++) {
            final p = (y * image.width + x) * 4;
            final r = rgba.getUint8(p), g = rgba.getUint8(p + 1);
            if (rgba.getUint8(p + 2) > 100 && r < 80 && g < 120) tallBlue++;
          }
        }
        // ignore: avoid_print
        print(
          'SMOKE primitive_assignment: '
          'red=$red green=$green tallBlue=$tallBlue',
        );
        expect(red, 0, reason: 'an assigned material did not draw');
        expect(green, greaterThan(100), reason: 'an assigned material drew');
        expect(tallBlue, 0, reason: 'an assigned geometry did not draw');
      }
      if (smoke.id == 'coverage_cutouts') {
        // The magenta layer of the self-overlapping masked mesh is the only
        // magenta in the frame, and lies wholly in front of its cyan layer.
        var magenta = 0;
        for (var p = 0; p < rgba.lengthInBytes; p += 4) {
          final r = rgba.getUint8(p), g = rgba.getUint8(p + 1);
          final b = rgba.getUint8(p + 2);
          if (r > 100 && b > 100 && g < r ~/ 2 && g < b ~/ 2) magenta++;
        }
        // ignore: avoid_print
        print('SMOKE coverage_cutouts: magenta=$magenta');
        expect(
          magenta,
          greaterThan(image.width * image.height ~/ 200),
          reason: 'a farther layer of a masked mesh hid its nearer layer',
        );
      }
      if (smoke.id.startsWith('irradiance_field')) {
        // Both colored walls are emissive and nothing else lights the scene,
        // so the floor's color is entirely bounce light carried by the probe
        // field. Each half of the floor must take the tint of the wall beside
        // it. This fails outright if the field stops contributing, and fails
        // directionally if the octahedral addressing or the cage weights are
        // wrong, which the luma gates above would not catch.
        double redBias(int left, int top, int right, int bottom) {
          var sum = 0.0;
          var count = 0;
          for (var y = top; y < bottom; y++) {
            for (var x = left; x < right; x++) {
              final offset = (y * image.width + x) * 4;
              sum += rgba.getUint8(offset) - rgba.getUint8(offset + 1);
              count++;
            }
          }
          return sum / count;
        }

        final top = image.height * 58 ~/ 100;
        final bottom = image.height * 76 ~/ 100;
        // The camera sits on +Z looking down -Z, so world -x is on the left of
        // the frame and the red wall (at -x) lights the left half of the floor.
        final redSide = redBias(
          image.width * 12 ~/ 100,
          top,
          image.width * 28 ~/ 100,
          bottom,
        );
        final greenSide = redBias(
          image.width * 72 ~/ 100,
          top,
          image.width * 88 ~/ 100,
          bottom,
        );
        // ignore: avoid_print
        print(
          'SMOKE ${smoke.id} bleed: greenSide=$greenSide '
          'redSide=$redSide',
        );
        expect(
          redSide,
          greaterThan(greenSide + 8.0),
          reason:
              'the floor beside the red wall is not redder than the floor '
              'beside the green wall; colored bounce is missing or mirrored',
        );
      }
      if (smoke.id == 'ambient_occlusion_edge') {
        double meanLuma(int left, int top, int right, int bottom) {
          var sum = 0.0;
          var count = 0;
          for (var y = top; y < bottom; y++) {
            for (var x = left; x < right; x++) {
              final offset = (y * image.width + x) * 4;
              sum +=
                  0.2126 * rgba.getUint8(offset) +
                  0.7152 * rgba.getUint8(offset + 1) +
                  0.0722 * rgba.getUint8(offset + 2);
              count++;
            }
          }
          return sum / count;
        }

        final bandWidth = image.width ~/ 32;
        final inset = image.width * 3 ~/ 32;
        final bandTop = image.height * 300 ~/ 512;
        final bandBottom = image.height * 321 ~/ 512;
        final leftEdge = meanLuma(0, bandTop, bandWidth, bandBottom);
        final leftInterior = meanLuma(
          inset,
          bandTop,
          inset + bandWidth,
          bandBottom,
        );
        final rightInterior = meanLuma(
          image.width - inset - bandWidth,
          bandTop,
          image.width - inset,
          bandBottom,
        );
        final rightEdge = meanLuma(
          image.width - bandWidth,
          bandTop,
          image.width,
          bandBottom,
        );
        expect(
          (leftEdge - leftInterior).abs(),
          lessThan(6.0),
          reason:
              'ambient occlusion changes abruptly at the left viewport edge',
        );
        expect(
          (rightEdge - rightInterior).abs(),
          lessThan(6.0),
          reason:
              'ambient occlusion changes abruptly at the right viewport edge',
        );
      }
      await markPassed(smoke.id);
    });
  }

  // The WebXR runtime against the emulated device: a session's frames must
  // render the same pixels as the pair placed by hand from the same head
  // pose, and so must the same pair rendered into a raw framebuffer on the
  // backend's context, the target shape a headset's layer hands out.
  testWidgets('the emulated WebXR session renders like the flat pair', (
    tester,
  ) async {
    // The session draws through the WebGL2 context only.
    if (!kIsWeb || _webGpuBackend) return;
    await Scene.preload(smaa: true);
    final session = await emulatedXrSession();
    addTearDown(() => endEmulatedXrSession(session));
    final scene = buildEmulatedXrScene();
    final frame = await renderEmulatedFrames(scene, session);
    final target = frame.target!;
    final width = target.width, height = target.height;
    final layer = emulatedLayerSize();
    expect((width, height), (layer.width, layer.height));
    expect(frame.views, hasLength(2));
    expect(frame.views[0].viewport, const Rect.fromLTWH(0, 0, 0.5, 1));
    expect(frame.views[1].viewport, const Rect.fromLTWH(0.5, 0, 0.5, 1));
    // The reference places its eyes from the same head, so the session must
    // report the head where the emulator was told to put it.
    final viewer = frame.viewerPose!;
    expect(
      viewer.position.absoluteError(kEmulatedHeadPosition),
      lessThan(1e-3),
      reason: 'viewer at ${viewer.position}',
    );
    expect(
      viewer.orientation.absoluteError(kEmulatedHeadOrientation),
      lessThan(1e-3),
      reason: 'viewer facing ${viewer.orientation}',
    );
    final emulated = await _rgbaBytes(target.color.asImage());

    final flat = ExternalRenderTarget.allocate(width: width, height: height);
    renderFlatPair(scene, flat);
    final reference = await _rgbaBytes(flat.color.asImage());

    final raw = createBackendFramebuffer(width, height);
    final Uint8List framebuffer;
    try {
      renderFlatPair(
        scene,
        ExternalRenderTarget.platform(
          raw.framebuffer,
          width: width,
          height: height,
          kind: gpu.ExternalTargetHandleKind.framebuffer,
        ),
      );
      framebuffer = readBackendFramebuffer(raw.framebuffer, width, height);
    } finally {
      deleteBackendFramebuffer(raw);
    }

    // At half the render scale the session's frames shrink, and must still
    // match the same pair placed by hand into a target of that size.
    session.renderScale = 0.5;
    final scaledFrame = await renderEmulatedFrames(scene, session);
    final scaledTarget = scaledFrame.target!;
    expect(
      (scaledTarget.width, scaledTarget.height),
      ((width * 0.5).round(), (height * 0.5).round()),
      reason: 'the render scale did not resize the frame',
    );
    final scaled = await _rgbaBytes(scaledTarget.color.asImage());
    final scaledFlat = ExternalRenderTarget.allocate(
      width: scaledTarget.width,
      height: scaledTarget.height,
    );
    renderFlatPair(scene, scaledFlat);
    final scaledDiff = _meanAbsDiff(
      scaled,
      await _rgbaBytes(scaledFlat.color.asImage()),
    );
    await endEmulatedXrSession(session);

    final half = width ~/ 2;
    final sessionDiff = _meanAbsDiff(emulated, reference);
    final framebufferDiff = _meanAbsDiff(framebuffer, reference);
    final eyeDiff = _meanAbsDiff(
      _columns(emulated, width, height, 0, half),
      _columns(emulated, width, height, half, half),
    );
    final leftCoverage = _coverage(_columns(emulated, width, height, 0, half));
    final rightCoverage = _coverage(
      _columns(emulated, width, height, half, half),
    );
    // Where each buffer drew, top and bottom halves, so a flipped or
    // misplaced copy reads off the log.
    String rows(Uint8List rgba) {
      final half = rgba.length ~/ 2;
      final top = _coverage(Uint8List.sublistView(rgba, 0, half));
      final bottom = _coverage(Uint8List.sublistView(rgba, half));
      return '${top.toStringAsFixed(2)}/${bottom.toStringAsFixed(2)}';
    }

    // ignore: avoid_print
    print(
      'SMOKE webxr_emulated: ${width}x$height sessionDiff='
      '${sessionDiff.toStringAsFixed(3)} framebufferDiff='
      '${framebufferDiff.toStringAsFixed(3)} eyeDiff='
      '${eyeDiff.toStringAsFixed(3)} scaledDiff='
      '${scaledDiff.toStringAsFixed(3)} at '
      '${scaledTarget.width}x${scaledTarget.height} coverage='
      '${leftCoverage.toStringAsFixed(3)}/${rightCoverage.toStringAsFixed(3)} '
      'topBottom session=${rows(emulated)} flat=${rows(reference)} '
      'framebuffer=${rows(framebuffer)}',
    );
    expect(leftCoverage, greaterThan(0.3), reason: 'left eye drew little');
    expect(rightCoverage, greaterThan(0.3), reason: 'right eye drew little');
    expect(eyeDiff, greaterThan(0.25), reason: 'the eyes show no parallax');
    expect(
      sessionDiff,
      lessThan(0.5),
      reason: 'the session frame differs from the flat pair',
    );
    expect(
      framebufferDiff,
      lessThan(0.5),
      reason: 'the raw framebuffer differs from the flat pair',
    );
    expect(
      scaledDiff,
      lessThan(0.5),
      reason: 'the half-scale session frame differs from the flat pair',
    );
  });

  // The stereo pair in a plain texture against the other ways to render it:
  // the same group onto a canvas, every view with its own shadow atlas, one
  // eye on its own depth settings, a leased surface frame, one eye alone, an
  // sRGB target, and a background behind the image. Runs alone with
  // SMOKE_ONLY=external_targets.
  testWidgets('external targets agree across lease, encoding and sharing', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('external_targets')) {
      return;
    }
    // One ordinary frame first, so the backend context exists (see above).
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);

    const width = 512, height = 512, half = width ~/ 2;
    const leftHalf = Rect.fromLTWH(0, 0, 0.5, 1);
    const rightHalf = Rect.fromLTWH(0.5, 0, 0.5, 1);
    final built = buildStereoPairScene();
    final scene = built.scene;

    gpu_shim.Texture texture(
      int w,
      int h, [
      gpu_shim.PixelFormat format = gpu_shim.PixelFormat.r8g8b8a8UNormInt,
    ]) => gpu_shim.gpuContext.createTexture(
      gpu_shim.StorageMode.devicePrivate,
      w,
      h,
      format: format,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    List<RenderView> pair(ExternalRenderTarget target) => [
      RenderView(
        camera: built.left,
        externalTarget: target,
        viewport: leftHalf.toRect2D(),
      ),
      RenderView(
        camera: built.right,
        externalTarget: target,
        viewport: rightHalf.toRect2D(),
      ),
    ];
    // A few frames, so nothing still warming up is in the one compared.
    // Fewer on Android, whose emulator watchdog ends sustained software
    // rendering.
    final frames = !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? 2
        : 3;
    Future<void> render(List<RenderView> Function() views) async {
      for (var i = 0; i < frames; i++) {
        final frame = scene.renderViewsToTargets([RenderViewGroup(views())]);
        expect(frame.skipped, isFalse);
        await frame.whenGpuDone;
      }
    }

    // Shadow draws per view in the frame last rendered.
    List<int> shadowDraws() => [
      for (final view in scene.renderStats.latest!.views)
        for (final pass in view.passes)
          if (pass.name == 'ShadowPass') pass.counters.draws,
    ];

    // The reference, both eyes in one plain texture.
    final plain = texture(width, height);
    final plainTarget = ExternalRenderTarget.texture(plain);
    await render(() => pair(plainTarget));
    final reference = await _rasterRgbaBytes(plain.asImage());
    final sharedDraws = shadowDraws();

    // The same group drawn onto a canvas.
    Uint8List canvasPixels = Uint8List(0);
    for (var i = 0; i < frames; i++) {
      final recorder = ui.PictureRecorder();
      scene.renderViewGroups(
        [
          RenderViewGroup([
            RenderView(camera: built.left, viewport: leftHalf.toRect2D()),
            RenderView(camera: built.right, viewport: rightHalf.toRect2D()),
          ]),
        ],
        Canvas(recorder),
        region: Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        pixelRatio: 1.0,
      );
      final image = await recorder.endRecording().toImage(width, height);
      if (i == frames - 1) canvasPixels = await _rgbaBytes(image);
      image.dispose();
      await FrameCompletion.afterSubmissions().whenGpuDone;
    }

    // Every view rendering its own atlas must draw the same picture.
    debugDisableSharedShadowTiles = true;
    final Uint8List unshared;
    final List<int> unsharedDraws;
    try {
      await render(() => pair(plainTarget));
      unshared = await _rasterRgbaBytes(plain.asImage());
      unsharedDraws = shadowDraws();
    } finally {
      debugDisableSharedShadowTiles = false;
    }

    // One eye on standard depth with its camera's own near plane beside one
    // on the scene's settings must draw the same picture.
    final mixedReversed = <bool>[];
    final mixedNear = <double?>[];
    scene.debugOnDepthSettingsPlanned =
        ({required reversed, required floatDepth, required near}) {
          mixedReversed.add(reversed);
          mixedNear.add(near);
        };
    final Uint8List mixedDepth;
    try {
      await render(
        () => [
          RenderView(
            camera: built.left,
            externalTarget: plainTarget,
            viewport: leftHalf.toRect2D(),
          ),
          RenderView(
            camera: built.right,
            externalTarget: plainTarget,
            viewport: rightHalf.toRect2D(),
            reversedDepth: false,
            fitNearPlane: false,
          ),
        ],
      );
      mixedDepth = await _rasterRgbaBytes(plain.asImage());
    } finally {
      scene.debugOnDepthSettingsPlanned = null;
    }

    // Both eyes in one leased surface frame, a fresh lease per frame. The
    // format is named because the context default can be one the engine's
    // surfaces refuse (an extended-range format on Metal).
    const surfaceFormat = gpu_shim.PixelFormat.r8g8b8a8UNormInt;
    final surface = gpu_shim.gpuContext.createImageSurface(
      width,
      height,
      format: surfaceFormat,
    );
    ExternalRenderTarget? leased;
    await render(
      () => pair(
        leased = ExternalRenderTarget.surfaceFrame(surface.acquireNextFrame()),
      ),
    );
    final leasedStatus = leased!.presentStatus;
    final leasedSpent = leased!.isSpent;
    final surfaceImage = surface.currentImage;
    expect(surfaceImage, isNotNull, reason: 'the surface presented nothing');
    final leasedPixels = await _rasterRgbaBytes((surfaceImage!) as ui.Image);

    // An eye filling a frame of its own takes the path with no copy.
    final eyeSurface = gpu_shim.gpuContext.createImageSurface(
      half,
      height,
      format: surfaceFormat,
    );
    await render(
      () => [
        RenderView(
          camera: built.left,
          externalTarget: ExternalRenderTarget.surfaceFrame(
            eyeSurface.acquireNextFrame(),
          ),
        ),
      ],
    );
    final eyePixels = await _rasterRgbaBytes(
      (eyeSurface.currentImage!) as ui.Image,
    );

    // A call that throws hands the lease back unpresented.
    final abandoned = ExternalRenderTarget.surfaceFrame(
      surface.acquireNextFrame(),
    );
    final texturesBefore = surface.debugBackingTextureCount;
    expect(
      () => scene.renderViewsToTargets([
        RenderViewGroup([...pair(abandoned), RenderView(camera: built.left)]),
      ]),
      throwsArgumentError,
    );
    expect(abandoned.isSpent, isTrue, reason: 'the lease was not ended');
    expect(abandoned.presentStatus, isNull, reason: 'a thrown frame presented');
    surface.acquireNextFrame().discard();
    expect(
      surface.debugBackingTextureCount,
      texturesBefore,
      reason: 'the discarded image was not reused',
    );
    expect(
      () => scene.renderViewsToTargets([RenderViewGroup(pair(abandoned))]),
      throwsStateError,
      reason: 'a spent target rendered again',
    );

    // An sRGB target, read the way a compositor does: through a sampler,
    // which decodes it. That must be the reference in linear light.
    final srgb = texture(
      width,
      height,
      gpu_shim.PixelFormat.r8g8b8a8UNormIntSRGB,
    );
    final srgbTarget = ExternalRenderTarget.texture(srgb);
    expect(srgbTarget.encodesSrgb, isTrue);
    await render(() => pair(srgbTarget));
    final sampled = texture(width, height);
    copyTextureToRegion(
      srgb,
      sampled,
      Rect2D.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );
    await FrameCompletion.afterSubmissions().whenGpuDone;
    final srgbSampled = await _rasterRgbaBytes(sampled.asImage());

    // A background shows wherever the scene left the target clear.
    const background = Color(0xFF204060);
    final backed = texture(width, height);
    final backedTarget = ExternalRenderTarget.texture(
      backed,
      backgroundColor: background.toRgba(),
    );
    await render(() => pair(backedTarget));
    final backedPixels = await _rasterRgbaBytes(backed.asImage());

    // The scene covers a small part of each eye, so the differences are
    // taken over the pixels it drew, not diluted by the clear ones.
    final canvasDiff = _coveredDiff(canvasPixels, reference, reference);
    final unsharedDiff = _coveredDiff(unshared, reference, reference);
    final mixedDepthDiff = _coveredDiff(mixedDepth, reference, reference);
    final leasedDiff = _coveredDiff(leasedPixels, reference, reference);
    final leftReference = _columns(reference, width, height, 0, half);
    final eyeDiff = _coveredDiff(eyePixels, leftReference, leftReference);
    final srgbDiff = _coveredDiff(
      srgbSampled,
      _linearized(reference),
      reference,
    );
    final srgbUndecoded = _coveredDiff(srgbSampled, reference, reference);
    final backedDiff = _meanAbsDiff(backedPixels, _over(reference, background));
    final clearPixels = 1.0 - _coverage(reference);
    // ignore: avoid_print
    print(
      'SMOKE external_targets: shadowDraws shared=$sharedDraws '
      'unshared=$unsharedDraws canvasDiff=${canvasDiff.toStringAsFixed(3)} '
      'unsharedDiff=${unsharedDiff.toStringAsFixed(3)} '
      'mixedDepthDiff=${mixedDepthDiff.toStringAsFixed(3)} '
      'leasedDiff=${leasedDiff.toStringAsFixed(3)} status=$leasedStatus '
      'eyeDiff=${eyeDiff.toStringAsFixed(3)} '
      'srgbDiff=${srgbDiff.toStringAsFixed(3)} '
      'srgbUndecoded=${srgbUndecoded.toStringAsFixed(3)} '
      'backedDiff=${backedDiff.toStringAsFixed(3)} '
      'clear=${clearPixels.toStringAsFixed(3)} '
      'surfaceTextures=${surface.debugBackingTextureCount}',
    );

    expect(sharedDraws, hasLength(2));
    expect(sharedDraws[0], greaterThan(0), reason: 'no shadow casters drew');
    expect(sharedDraws[1], 0, reason: 'the second eye rendered an atlas');
    expect(unsharedDraws, [sharedDraws[0], sharedDraws[0]]);
    expect(canvasDiff, lessThan(0.5), reason: 'the canvas pair differs');
    expect(unsharedDiff, lessThan(0.5), reason: 'sharing changed the shadows');
    expect(mixedReversed.sublist(mixedReversed.length - 2), [
      true,
      false,
    ], reason: 'the frame did not mix depth directions');
    expect(mixedNear.last, isNull, reason: 'the override view was fitted');
    expect(
      mixedDepthDiff,
      lessThan(0.5),
      reason: 'a view on its own depth settings differs',
    );
    expect(leasedStatus, gpu_shim.GpuPresentStatus.success);
    expect(leasedSpent, isTrue);
    expect(leasedDiff, lessThan(0.5), reason: 'the leased frame differs');
    expect(eyeDiff, lessThan(0.5), reason: 'the direct leased eye differs');
    expect(srgbDiff, lessThan(1.0), reason: 'the sRGB target is not linear');
    expect(
      srgbUndecoded,
      greaterThan(5.0),
      reason: 'the sRGB target was written without decoding',
    );
    expect(clearPixels, inExclusiveRange(0.05, 0.99), reason: 'bad coverage');
    expect(backedDiff, lessThan(1.0), reason: 'the background is off');
    expect(_coverage(backedPixels), 1.0, reason: 'the background left a hole');
  });

  // The scene_text scene through two off-axis eyes in one external target,
  // each half against that eye rendered alone, so glyph coverage, effects
  // and glyph shadows hold in a view drawn into a region. Runs alone with
  // SMOKE_ONLY=text_stereo.
  testWidgets('text in each eye of a stereo pair matches that eye alone', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('text_stereo')) {
      return;
    }
    // One ordinary frame first, so the backend context exists.
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);
    final smoke = kSmokeScenes.firstWhere((s) => s.id == 'scene_text');
    await smoke.preload!();
    final built = smoke.setup();
    final scene = built.scene;
    final eyes = stereoEyes(built.camera);

    const width = 512, height = 512, half = width ~/ 2;
    gpu_shim.Texture texture(int w, int h) => gpu_shim.gpuContext.createTexture(
      gpu_shim.StorageMode.devicePrivate,
      w,
      h,
      format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    final frames = !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? 2
        : 3;
    Future<Uint8List> render(
      gpu_shim.Texture target,
      List<RenderView> Function(ExternalRenderTarget target) views,
    ) async {
      final external = ExternalRenderTarget.texture(target);
      for (var i = 0; i < frames; i++) {
        final frame = scene.renderViewsToTargets([
          RenderViewGroup(views(external)),
        ]);
        expect(frame.skipped, isFalse);
        await frame.whenGpuDone;
      }
      return _rasterRgbaBytes(target.asImage());
    }

    final pair = await render(
      texture(width, height),
      (target) => [
        RenderView(
          camera: eyes.left,
          externalTarget: target,
          viewport: const Rect2D.fromLTWH(0, 0, 0.5, 1),
        ),
        RenderView(
          camera: eyes.right,
          externalTarget: target,
          viewport: const Rect2D.fromLTWH(0.5, 0, 0.5, 1),
        ),
      ],
    );
    final texts = <Node>[];
    void collect(Node node) {
      if (node.getComponent<TextComponent>() != null) texts.add(node);
      node.children.forEach(collect);
    }

    collect(scene.root);
    expect(texts, isNotEmpty, reason: 'the scene has no text');
    final eyeDiffs = <double>[];
    final textPixels = <int>[];
    for (final (index, eye) in [eyes.left, eyes.right].indexed) {
      List<RenderView> views(ExternalRenderTarget target) => [
        RenderView(camera: eye, externalTarget: target),
      ];
      final alone = await render(texture(half, height), views);
      final reference = _columns(pair, width, height, index * half, half);
      eyeDiffs.add(_coveredDiff(alone, reference, reference));
      // The pixels the text changes, so a pair with no text in it fails.
      for (final node in texts) {
        node.visible = false;
      }
      final bare = await render(texture(half, height), views);
      for (final node in texts) {
        node.visible = true;
      }
      var changed = 0;
      for (var i = 0; i < alone.length; i += 4) {
        var delta = 0;
        for (var c = 0; c < 4; c++) {
          delta = math.max(delta, (alone[i + c] - bare[i + c]).abs());
        }
        if (delta > 16) changed++;
      }
      textPixels.add(changed);
    }
    // ignore: avoid_print
    print(
      'SMOKE text_stereo: '
      'eyeDiff=${eyeDiffs.map((d) => d.toStringAsFixed(3)).join('/')} '
      'textPixels=${textPixels.join('/')}',
    );
    for (final diff in eyeDiffs) {
      expect(diff, lessThan(0.5), reason: 'an eye differs from the pair');
    }
    for (final pixels in textPixels) {
      expect(pixels, greaterThan(500), reason: 'an eye shows no text');
    }
  });

  testWidgets('ETC1S block uploads sample like their decoded pixels', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);
    await loadEtc1sFixtures();

    // Compared in-test, not uploaded to Argos: which formats run differs by
    // device.
    Future<ByteData?> render(({Scene scene, Camera camera})? setup) async {
      if (setup == null) return null;
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: kSmokeClear,
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: kSmokeSize.toDouble(),
                  height: kSmokeSize.toDouble(),
                  child: SceneView(setup.scene, camera: setup.camera),
                ),
              ),
            ),
          ),
        ),
      );
      await _settleGpu();
      const step = Duration(milliseconds: 50);
      var paced = false;
      for (var i = 0; i < 10; i++) {
        paced = await _pumpSettled(tester, setup.scene, step);
      }
      await _capturableFrame(tester, setup.scene, step, paced, null);
      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      return image.toByteData(format: ui.ImageByteFormat.rawRgba);
    }

    // ETC2 must match the rgba8 upload exactly; BC1/BC3 re-fit, so close.
    const cases = [
      (
        'etc1s_srgb_mips_64',
        [StandardKtx2Upload.etc2Rgb, StandardKtx2Upload.bc1],
      ),
      (
        'etc1s_features_rgba_64',
        [StandardKtx2Upload.etc2Rgba, StandardKtx2Upload.bc3],
      ),
    ];
    var compared = 0;
    for (final (name, uploads) in cases) {
      final reference = (await render(
        buildEtc1sUploadScene(name, StandardKtx2Upload.rgba8),
      ))!;
      // Coverage by alpha: an empty capture is transparent black.
      var covered = 0;
      for (var i = 3; i < reference.lengthInBytes; i += 4) {
        if (reference.getUint8(i) > 0) covered++;
      }
      expect(
        covered / (reference.lengthInBytes / 4),
        greaterThan(0.5),
        reason: '$name rgba8 upload drew nothing',
      );
      for (final upload in uploads) {
        final frame = await render(buildEtc1sUploadScene(name, upload));
        final label = '$name ${upload.name}';
        if (frame == null) {
          // ignore: avoid_print
          print('SMOKE etc1s $label: not sampled on this device');
          continue;
        }
        var total = 0;
        var worst = 0;
        var differing = 0;
        for (var i = 0; i < frame.lengthInBytes; i += 4) {
          var pixel = 0;
          for (var c = 0; c < 4; c++) {
            final d = (frame.getUint8(i + c) - reference.getUint8(i + c)).abs();
            total += d;
            if (d > pixel) pixel = d;
          }
          if (pixel > worst) worst = pixel;
          if (pixel > 0) differing++;
        }
        final mean = total / frame.lengthInBytes;
        // ignore: avoid_print
        print(
          'SMOKE etc1s $label: mean=${mean.toStringAsFixed(3)} '
          'max=$worst differing=$differing',
        );
        if (upload == StandardKtx2Upload.etc2Rgb ||
            upload == StandardKtx2Upload.etc2Rgba) {
          expect(worst, 0, reason: '$label differs from the rgba8 upload');
        } else {
          expect(mean, lessThan(3.0), reason: '$label drifts from rgba8');
        }
        compared++;
      }
    }
    // ignore: avoid_print
    print('SMOKE etc1s: compared $compared block uploads');
  });

  testWidgets('a scene comes back after a lost graphics context', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);
    final loseAndRestore = loseAndRestoreContext;
    if (loseAndRestore == null) {
      markTestSkipped('This backend has no context to lose.');
      return;
    }

    // One of each way contents reach the GPU and stay there.
    final scene = Scene()
      ..maxGpuFramesInFlight = 0
      ..skyEnvironment = SkyEnvironment(GradientSkySource());
    void place(Mesh mesh, double x, double y) => scene.add(
      Node(mesh: mesh, localTransform: vm.Matrix4.translationValues(x, y, 0)),
    );

    // A texture too large to mirror in memory.
    final pixels = Uint8List(512 * 512 * 4);
    for (var i = 0; i < pixels.length; i += 4) {
      final texel = i >> 2;
      pixels[i] = texel & 0xFF;
      pixels[i + 1] = texel >> 9 & 0xFF;
      pixels[i + 2] = (texel >> 5 & 1) * 255;
      pixels[i + 3] = 255;
    }
    final image = Texture2D.fromPixels(pixels, 512, 512);
    place(
      Mesh(
        CuboidGeometry(vm.Vector3.all(0.9)),
        UnlitMaterial()..baseColorTexture = image,
      ),
      -1.2,
      0.8,
    );

    // A mesh edited after its first upload.
    final positions = Float32List.fromList([
      -0.5, -0.5, 0, 0.5, -0.5, 0, 0, 0.5, 0, //
    ]);
    final edited = MeshGeometry.fromArrays(
      positions: positions,
      indices: [0, 1, 2],
      storage: GeometryStorage.updatable,
    );
    for (var step = 1; step <= 6; step++) {
      positions[7] = 0.5 - step * 0.05;
      edited.rebuild(positions: positions, indices: [0, 1, 2]);
    }
    place(
      Mesh(edited, UnlitMaterial()..baseColorFactor = vm.Vector4(1, 0.5, 0, 1)),
      0,
      0.8,
    );

    // Two meshes in one shared buffer, lit by the baked sky.
    final arena = GeometryBufferArena(blockSizeInBytes: 1 << 20);
    for (final (i, data) in [
      SphereGeometry(radius: 0.4).extractMeshData(),
      CuboidGeometry(vm.Vector3.all(0.6)).extractMeshData(),
    ].indexed) {
      place(
        Mesh(
          MeshGeometry.fromArrays(
            positions: data.positions,
            normals: data.normals,
            indices: data.indices,
            bufferArena: arena,
          ),
          PhysicallyBasedMaterial()
            ..metallicFactor = 0.8
            ..roughnessFactor = 0.3,
        ),
        -0.6 + i * 1.2,
        -0.7,
      );
    }

    // A view drawn once and shown on a quad.
    final still = RenderTexture(
      width: 64,
      height: 64,
      update: RenderTextureUpdate.manual,
    );
    scene.views.add(
      RenderView(
        camera: PerspectiveCamera(
          position: vm.Vector3(0, 0, 3),
          target: vm.Vector3(-1, 0.8, 0),
        ),
        target: still,
      ),
    );
    place(
      Mesh(
        CuboidGeometry(vm.Vector3(0.9, 0.9, 0.01)),
        UnlitMaterial()..baseColorTexture = still,
      ),
      1.2,
      0.8,
    );

    final camera = PerspectiveCamera(
      position: vm.Vector3(0, 0, 4),
      target: vm.Vector3.zero(),
    );
    Future<Uint8List> settle() async {
      late Uint8List pixels;
      // A dozen frames once no environment is still baking.
      for (var i = 0, waited = 0; i < 12; i++) {
        if (radiancePrefilterPending) {
          i = 0;
          expect(++waited, lessThan(2000), reason: 'the sky never settled');
        }
        final recorder = ui.PictureRecorder();
        scene.render(
          camera,
          ui.Canvas(recorder),
          viewport: const Rect.fromLTWH(0, 0, 256, 256),
          pixelRatio: 1,
        );
        final picture = recorder.endRecording();
        final frame = await picture.toImage(256, 256);
        pixels = (await frame.toByteData())!.buffer.asUint8List();
        frame.dispose();
        picture.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
      return pixels;
    }

    late Uint8List before;
    late Uint8List after;
    await tester.runAsync(() async {
      await settle();
      before = await settle();
      await loseAndRestore();
      after = await settle();
    });
    var drawn = 0;
    var changed = 0;
    for (var i = 0; i < before.length; i += 4) {
      if (before[i + 3] != 0) drawn++;
      for (var c = 0; c < 4; c++) {
        if ((before[i + c] - after[i + c]).abs() > 2) {
          changed++;
          break;
        }
      }
    }
    expect(drawn, greaterThan(5000));
    expect(changed, 0);
    scene.dispose();
  });

  testWidgets('noise parity between CPU and GPU', (tester) async {
    // The probe evaluates all of noise.glsl's functions in one shader, so it
    // pulls in every gradient and cell-vector table (about 2k float
    // constants). The CI Android emulator's software GLES/Vulkan compiler
    // exhausts its memory on a shader that large and fails to link it (real
    // Android GPU drivers, and every other backend here, compile it fine).
    // Skip the probe on Android rather than fail on an emulator-only limit.
    // TODO(noise-probe): split the probe into per-family shaders (simplex,
    // perlin/value, cellular, warp/curl) so each fits the emulator compiler
    // and Android regains parity coverage; a real material uses one or two
    // functions and is unaffected.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) return;

    await loadSmokeMaterials();

    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);
    await loadSmokeMaterials();

    final setup = buildNoiseParityScene();
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(setup.scene, camera: setup.camera),
              ),
            ),
          ),
        ),
      ),
    );
    await _settleGpu();
    final scene = setup.scene;
    var paced = false;
    for (var i = 0; i < 20; i++) {
      paced = await _pumpSettled(
        tester,
        scene,
        const Duration(milliseconds: 50),
      );
    }
    await _capturableFrame(
      tester,
      scene,
      const Duration(milliseconds: 50),
      paced,
      null,
    );

    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final width = image.width, height = image.height;

    int decode(int px, int py) {
      final o = (py * width + px) * 4;
      return (rgba.getUint8(o) << 16) |
          (rgba.getUint8(o + 1) << 8) |
          rgba.getUint8(o + 2);
    }

    // Locate the three marker tiles (see noise_parity.fmat) and derive the
    // tile-center-to-pixel mapping from their centroids, which stays correct
    // under any flip or framing without replicating camera math.
    (double, double) centroidOf(int marker) {
      var sx = 0.0, sy = 0.0;
      var n = 0;
      for (var py = 0; py < height; py++) {
        for (var px = 0; px < width; px++) {
          if (decode(px, py) == marker) {
            sx += px;
            sy += py;
            n++;
          }
        }
      }
      expect(
        n,
        greaterThan(50),
        reason: 'marker 0x0${marker.toRadixString(16)} not found',
      );
      return (sx / n, sy / n);
    }

    final a = centroidOf(0xABCDEF); // tile (row 0, col 0)
    final b = centroidOf(0x123456); // tile (row 0, col 7)
    final c = centroidOf(0xFEDCBA); // tile (row 20, col 0)

    int sampleTile(int row, int col) {
      final px = a.$1 + (b.$1 - a.$1) * col / 7 + (c.$1 - a.$1) * row / 20;
      final py = a.$2 + (b.$2 - a.$2) * col / 7 + (c.$2 - a.$2) * row / 20;
      return decode(px.round(), py.round());
    }

    // Dart mirror of the shader's per-tile evaluation. Coordinates and
    // fractal parameters are exactly representable in float32, so the noise
    // inputs are bit identical; only gradient-math rounding differs.
    double expected01(int r, int c) {
      final fx = c * 7.25 - 27.5;
      final fy = c * 3.75 + r * 11.125 - 40.0;
      final fz = c * 1.875 - r * 5.25 + 13.75;
      final n = FastNoiseLite(seed: 1337 + r)..frequency = 0.0625;
      if (r == 3 || r == 4 || r == 6) n.noiseType = NoiseType.openSimplex2S;
      if (r >= 5) {
        n
          ..octaves = 4
          ..lacunarity = 2.0
          ..gain = 0.5;
      }
      if (r == 5 || r == 6) n.fractalType = FractalType.fbm;
      if (r == 7) n.fractalType = FractalType.ridged;
      if (r == 8) {
        n
          ..fractalType = FractalType.pingPong
          ..pingPongStrength = 2.0;
      }
      if (r == 11 || r == 12) n.noiseType = NoiseType.perlin;
      if (r == 13 || r == 14) n.noiseType = NoiseType.value;
      if (r >= 15 && r <= 17) n.noiseType = NoiseType.cellular;
      if (r == 15) {
        n
          ..cellularDistanceFunction = CellularDistanceFunction.euclideanSq
          ..cellularReturnType = CellularReturnType.distance;
      }
      if (r == 16) {
        n
          ..cellularDistanceFunction = CellularDistanceFunction.euclidean
          ..cellularReturnType = CellularReturnType.distance2;
      }
      if (r == 17) {
        n
          ..cellularDistanceFunction = CellularDistanceFunction.manhattan
          ..cellularReturnType = CellularReturnType.cellValue;
      }
      if (r == 18) {
        // Domain warp probe, mirrored against the pre-scaled coordinates the
        // shader passes (frequency folds to 1).
        // octaves = 1 makes the fractal bounding exactly 1, so the Dart
        // domainWarpAmp equals the GLSL amp parameter.
        final w =
            (FastNoiseLite(seed: 1337 + r)
                  ..frequency = 1.0
                  ..octaves = 1
                  ..domainWarpAmp = 30.0)
                .domainWarp2(fx * 0.0625, fy * 0.0625);
        return ((w.x - fx * 0.0625) / 60.0 + 0.5).clamp(0.0, 1.0);
      }
      if (r == 19) {
        final v = noiseCurl3(
          fx * 0.0625,
          fy * 0.0625,
          fz * 0.0625,
          seed: 1337 + r,
          epsilon: 0.25,
        );
        return (v.x * 0.125 + 0.5).clamp(0.0, 1.0);
      }
      final is3d =
          r == 2 || r == 4 || r == 6 || r == 8 || r == 12 || r == 14 || r == 16;
      final v = is3d ? n.getNoise3(fx, fy, fz) : n.getNoise2(fx, fy);
      return v * 0.5 + 0.5;
    }

    // The value comparison uses the Dart FastNoiseLite as the reference. On
    // the web (dart2js) that reference is itself wrong: Dart ints are JS
    // doubles there, so the noise's 32-bit integer hash multiplies overflow
    // 2^53 and lose their low bits (and the 3D lattice math overflows
    // entirely), before `toSigned(32)` can wrap. The GPU shader noise is
    // correct on the web (it has been checked bit-for-bit against the native
    // Metal output), so only the CPU-side reference is unreliable there.
    // Verify the shader compiled and rendered on the web (the markers
    // located above prove that), and skip the numeric comparison until the
    // Dart integer math is made web-safe.
    // TODO(noise-web): give the Dart hash a Math.imul-style 32-bit multiply
    // so `FastNoiseLite` matches native on the web, then drop this guard.
    if (kIsWeb) return;

    // Float rows: the GPU evaluates the noise in float32 and every backend's
    // compiler rounds a little differently, so these tolerances are set above
    // the loosest software rasterizer (single-octave simplex on llvmpipe
    // differs by ~6e-5) yet far below a transcription bug, which shifts a
    // whole gradient or constant and lands near 0.1. They are the executable
    // form of the float layer of the parity contract.
    for (final r in [
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
      11,
      12,
      13,
      14,
      15,
      16,
      17,
      18,
      19,
    ]) {
      final tol = switch (r) {
        <= 4 => 5e-4, // single-octave simplex
        <= 8 => 1e-3, // four octaves of accumulated rounding
        <= 14 => 5e-4, // single-octave perlin/value
        <= 16 => 1e-3, // cellular distance chains
        17 => 5e-4, // cellValue, hash-derived but evaluated in float
        18 => 5e-4, // warp displacement, normalized
        _ => 1e-3, // curl, central differences amplify rounding
      };
      for (var c = 0; c < 8; c++) {
        final gpu01 = sampleTile(r, c) / 16777215.0;
        expect(
          gpu01,
          closeTo(expected01(r, c), tol),
          reason: 'float noise mismatch at tile row $r col $c',
        );
      }
    }

    // Hash rows: the integer layer is bit-exact wherever Dart ints are true
    // 64-bit (every native backend), no tolerance.
    for (var c = 0; c < 8; c++) {
      expect(
        sampleTile(9, c),
        noiseHash2(1337 + 9, c * 3 - 11, 9 * 7 + c) & 0xFFFFFF,
        reason: 'NoiseHash2 mismatch at col $c',
      );
      expect(
        sampleTile(10, c),
        noiseHash3(1337 + 10, c * 3 - 11, 10 * 7 + c, c - 5) & 0xFFFFFF,
        reason: 'NoiseHash3 mismatch at col $c',
      );
    }
  });

  testWidgets('depth test survives switching MSAA off', (tester) async {
    // Regression probe for a color target reused as an MSAA resolve
    // destination and then as a direct target with a depth attachment. The
    // GLES backend caches one framebuffer per color texture, so without a
    // separate pooled texture per attachment setup the second frame draws
    // with no depth buffer at all.
    final msaaSupported = Scene.isAntiAliasingModeSupported(
      AntiAliasingMode.msaa,
    );
    debugPrint('SMOKE depth_pairing: msaaSupported=$msaaSupported');
    if (!msaaSupported) return;

    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);

    final setup = buildDepthPairingScene();
    final scene = setup.scene..antiAliasingMode = AntiAliasingMode.msaa;
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(scene, camera: setup.camera),
              ),
            ),
          ),
        ),
      ),
    );

    Future<void> pumpFrames() async {
      await _settleGpu();
      var paced = false;
      for (var i = 0; i < 10; i++) {
        paced = await _pumpSettled(
          tester,
          scene,
          const Duration(milliseconds: 50),
        );
      }
      await _capturableFrame(
        tester,
        scene,
        const Duration(milliseconds: 50),
        paced,
        null,
      );
    }

    Future<(int, int, int)> centerPixel() async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final o = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
      return (rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2));
    }

    await pumpFrames();
    final msaa = await centerPixel();
    expect(msaa.$1, greaterThan(200), reason: 'msaa frame center $msaa');
    expect(msaa.$2, lessThan(60), reason: 'msaa frame center $msaa');

    scene.antiAliasingMode = AntiAliasingMode.none;
    await pumpFrames();
    final none = await centerPixel();
    debugPrint('SMOKE depth_pairing: msaa=$msaa none=$none');
    expect(none.$1, greaterThan(200), reason: 'no-AA frame center $none');
    expect(none.$2, lessThan(60), reason: 'no-AA frame center $none');
  });

  testWidgets('a display-referred surface keeps its colours', (tester) async {
    // Pixel-level guard for the display-referred layer (issue #382). A
    // scene-referred quad is transformed by whatever tone curve is set; a
    // display-referred one must arrive byte-exact under every one of them.
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);

    final material = UnlitMaterial()
      ..alphaMode = AlphaMode.opaque
      ..displayReferred = true;
    final scene = Scene()..environment = EnvironmentMap.empty();
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(4, 4, 0.01)), material)),
    );

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(
                  scene,
                  camera: PerspectiveCamera(position: vm.Vector3(0, 0, 3)),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // Android software rendering pays for every frame, so settle in fewer,
    // longer steps there, matching the scene loop above.
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final frames = isAndroid ? 2 : 10;
    Future<int> render(int value, ToneMappingMode mode) async {
      final pixels = Uint8List(4 * 4 * 4);
      for (var i = 0; i < pixels.length; i += 4) {
        pixels[i] = value;
        pixels[i + 1] = value;
        pixels[i + 2] = value;
        pixels[i + 3] = 255;
      }
      material.baseColorTexture = Texture2D.fromPixels(pixels, 4, 4);
      scene.toneMapping = mode;

      await _settleGpu();
      var paced = false;
      for (var i = 0; i < frames; i++) {
        paced = await _pumpSettled(
          tester,
          scene,
          const Duration(milliseconds: 50),
        );
      }
      await _capturableFrame(
        tester,
        scene,
        const Duration(milliseconds: 50),
        paced,
        null,
      );

      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final o = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
      final red = rgba.getUint8(o);
      image.dispose();
      return red;
    }

    // Near-black is where the default operator's black-point term does its
    // worst (27 resolves to 2 scene-referred), so it earns a row.
    const inputs = [255, 128, 27];
    final mismatches = <String>[];
    for (final mode in ToneMappingMode.values) {
      final row = <String>[];
      for (final value in inputs) {
        final out = await render(value, mode);
        row.add('$value->$out');
        if (out != value) mismatches.add('${mode.name} $value gave $out');
      }
      debugPrint('SMOKE display_referred ${mode.name}: ${row.join('  ')}');
    }
    expect(
      mismatches,
      isEmpty,
      reason:
          'a display-referred surface must reach the screen unchanged, '
          'whatever the scene tone curve is',
    );
  });

  // Unlit quads in each Material.blending mode over an opaque background,
  // under linear tone mapping, read back against the blend computed in
  // linear light. Below them, 40 identical coplanar translucent quads tie on
  // every sort key but tree order, which is past the length where the sort
  // stays stable, and the last node in tree order must end up on top. All
  // stand in one column at x = 0, so the check holds under either view
  // handedness. A second column of 2D sprites on a canvas layer repeats the
  // modes over a solid sprite, blended as authored, in display values. Runs
  // alone with SMOKE_ONLY=blending.
  testWidgets('blending modes and sort ties draw as specified', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('blending')) return;
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true, canvas: true);

    const background = Color(0xFFA08060);
    const source = Color(0xBF406030);
    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(4, 4, 0.01)),
          UnlitMaterial()..setBaseColor(background.toRgba()),
        ),
      )..position = vm.Vector3(0, 0, -0.5),
    );
    // One strip a mode. A strip alone blends the same in the order
    // independent and depth pre-pass modes as in the normal one.
    const modeY = [1.1, 0.8, 0.5, 0.2, -0.1, -0.4, -0.7];
    for (final (i, mode) in MaterialBlending.values.indexed) {
      scene.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(0.6, 0.2, 0.01)),
            UnlitMaterial()
              ..alphaMode = AlphaMode.blend
              ..setBaseColor(source.toRgba())
              ..blending = mode,
          ),
        )..position = vm.Vector3(0, modeY[i], 0),
      );
    }
    Color tieColor(int i) => Color.fromARGB(255, i * 6, 255 - i * 6, 128);
    const ties = 40;
    for (var i = 0; i < ties; i++) {
      scene.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(0.6, 0.2, 0.01)),
            UnlitMaterial()
              ..alphaMode = AlphaMode.blend
              ..setBaseColor(tieColor(i).toRgba()),
          ),
        )..position = vm.Vector3(0, -1.0, 0),
      );
    }

    // The 2D column, at x = 1.4 units of 100 logical pixels.
    final white =
        gpu_shim.gpuContext.createTexture(
          gpu_shim.StorageMode.hostVisible,
          1,
          1,
          format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
        )..overwrite(
          ByteData.sublistView(Uint8List.fromList([255, 255, 255, 255])),
        );
    vm.Vector4 straight(Color c) => vm.Vector4(c.r, c.g, c.b, c.a);
    const spriteY = [1.8, 1.2, 0.6, 0.0, -0.6, -1.2, -1.8];
    scene.add(
      Node2D()
        ..addComponent(CanvasLayer(followFactor: 0))
        ..add(
          Node2D(position: vm.Vector2(1.4, 0))..addComponent(
            Sprite2D(
              white,
              size: vm.Vector2(0.8, 4.5),
              color: straight(background),
            ),
          ),
        )
        ..addAll([
          for (final (i, mode) in MaterialBlending.values.indexed)
            Node2D(position: vm.Vector2(1.4, spriteY[i]))..addComponent(
              Sprite2D(
                white,
                size: vm.Vector2.all(0.4),
                color: straight(source),
                blending: mode,
              ),
            ),
        ]),
    );

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(
                  scene,
                  camera: PerspectiveCamera(position: vm.Vector3(0, 0, 3)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    await _settleGpu();
    var paced = false;
    for (var i = 0; i < (isAndroid ? 2 : 10); i++) {
      paced = await _pumpSettled(
        tester,
        scene,
        const Duration(milliseconds: 50),
      );
    }
    await _capturableFrame(
      tester,
      scene,
      const Duration(milliseconds: 50),
      paced,
      null,
    );
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    // A phone may give the view less than kSmokeSize across.
    final width = image.width;
    final height = image.height;
    image.dispose();
    // The camera sees 3 tan(22.5 deg) units above and below the z = 0 plane.
    final half = 3 * math.tan(22.5 * math.pi / 180);
    List<int> pixelAt(double y) {
      final px = width ~/ 2;
      final py = (height / 2 - y / half * height / 2).round();
      final o = (py * width + px) * 4;
      return [rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2)];
    }

    double decode(double c) => c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    int encode(double l) {
      final c = l.clamp(0.0, 1.0);
      final e = c <= 0.0031308
          ? c * 12.92
          : 1.055 * math.pow(c, 1 / 2.4) - 0.055;
      return (e * 255).round();
    }

    final alpha = source.a;
    final mismatches = <String>[];
    final row = <String>[];
    for (final (i, mode) in MaterialBlending.values.indexed) {
      final expected = <int>[];
      for (final (d, sc) in [
        (background.r, source.r),
        (background.g, source.g),
        (background.b, source.b),
      ]) {
        final dst = decode(d);
        final src = decode(sc) * alpha;
        expected.add(
          encode(switch (mode) {
            MaterialBlending.normal ||
            MaterialBlending.orderIndependent ||
            MaterialBlending.depthPrepass => src + dst * (1 - alpha),
            MaterialBlending.additive => src + dst,
            MaterialBlending.multiply => src * dst + dst * (1 - alpha),
            MaterialBlending.screen => src + dst * (1 - src),
            MaterialBlending.subtract => dst - src,
          }),
        );
      }
      final out = pixelAt(modeY[i]);
      row.add('${mode.name} $expected->$out');
      for (var c = 0; c < 3; c++) {
        if ((out[c] - expected[c]).abs() > 2) {
          mismatches.add('${mode.name} expected $expected, got $out');
          break;
        }
      }
    }
    // 2D sprites blend display values as authored.
    final row2D = <String>[];
    for (final (i, mode) in MaterialBlending.values.indexed) {
      final expected = <int>[];
      for (final (dst, sc) in [
        (background.r, source.r),
        (background.g, source.g),
        (background.b, source.b),
      ]) {
        final src = sc * alpha;
        final value = switch (mode) {
          MaterialBlending.normal ||
          MaterialBlending.orderIndependent ||
          MaterialBlending.depthPrepass => src + dst * (1 - alpha),
          MaterialBlending.additive => src + dst,
          MaterialBlending.multiply => src * dst + dst * (1 - alpha),
          MaterialBlending.screen => src + dst * (1 - src),
          MaterialBlending.subtract => dst - src,
        };
        expected.add((value.clamp(0.0, 1.0) * 255).round());
      }
      final px = (width / 2 + 1.4 * 100).round();
      final py = (height / 2 - spriteY[i] * 100).round();
      final o = (py * width + px) * 4;
      final out = [
        rgba.getUint8(o),
        rgba.getUint8(o + 1),
        rgba.getUint8(o + 2),
      ];
      row2D.add('${mode.name} $expected->$out');
      for (var c = 0; c < 3; c++) {
        if ((out[c] - expected[c]).abs() > 2) {
          mismatches.add('2D ${mode.name} expected $expected, got $out');
          break;
        }
      }
    }
    debugPrint('SMOKE blending 2D: ${row2D.join('  ')}');
    final top = tieColor(ties - 1);
    final tie = pixelAt(-1.0);
    final tieExpected = [
      (top.r * 255).round(),
      (top.g * 255).round(),
      (top.b * 255).round(),
    ];
    debugPrint('SMOKE blending: ${row.join('  ')}  tie $tieExpected->$tie');
    expect(mismatches, isEmpty);
    for (var c = 0; c < 3; c++) {
      expect(
        (tie[c] - tieExpected[c]).abs(),
        lessThanOrEqualTo(1),
        reason: 'the last tied quad in tree order is not on top',
      );
    }
  });

  // Pairs of translucent panes that cross each other, a red one and a blue
  // one over an opaque wall, under linear tone mapping. No draw order is
  // right for a crossing pair, since each pane is in front on one side of the
  // crossing. The top two rows blend order independently and must come out
  // the same whichever pane is added first, on both sides of the crossing,
  // and equal to the layer computed in linear light. The bottom two rows
  // blend sorted, where the pane added last lands on top everywhere and the
  // two orders disagree. Runs alone with SMOKE_ONLY=order_independent.
  testWidgets('order independent blending ignores the draw order', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('order_independent')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);

    const background = Color(0xFFA08060);
    const red = Color(0x80E02020);
    const blue = Color(0x802030E0);
    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(6, 4, 0.01)),
          UnlitMaterial()..setBaseColor(background.toRgba()),
        ),
      )..position = vm.Vector3(0, 0, -1.5),
    );
    Node pane(Color color, double turn, double y, MaterialBlending blending) =>
        Node(
            mesh: Mesh(
              CuboidGeometry(vm.Vector3(2.0, 0.36, 0.01)),
              UnlitMaterial()
                ..alphaMode = AlphaMode.blend
                ..setBaseColor(color.toRgba())
                ..blending = blending,
            ),
          )
          ..localTransform =
              vm.Matrix4.translation(vm.Vector3(0, y, 0)) *
              vm.Matrix4.rotationY(turn);
    // Each row is a pair crossing along x = 0. (blend mode, red first)
    const rowY = [0.9, 0.3, -0.3, -0.9];
    const rows = [
      (MaterialBlending.orderIndependent, true),
      (MaterialBlending.orderIndependent, false),
      (MaterialBlending.normal, true),
      (MaterialBlending.normal, false),
    ];
    for (final (i, (blending, redFirst)) in rows.indexed) {
      final pair = [
        pane(red, math.pi / 4, rowY[i], blending),
        pane(blue, -math.pi / 4, rowY[i], blending),
      ];
      scene.addAll(redFirst ? pair : pair.reversed);
    }

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(
                  scene,
                  camera: PerspectiveCamera(position: vm.Vector3(0, 0, 3)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    await _settleGpu();
    var paced = false;
    for (var i = 0; i < (isAndroid ? 2 : 10); i++) {
      paced = await _pumpSettled(
        tester,
        scene,
        const Duration(milliseconds: 50),
      );
    }
    await _capturableFrame(
      tester,
      scene,
      const Duration(milliseconds: 50),
      paced,
      null,
    );
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final width = image.width;
    final height = image.height;
    image.dispose();
    final pngBytes = png.buffer.asUint8List();
    captures['order_independent.png'] = base64Encode(pngBytes);
    await storeCapture('order_independent.png', pngBytes);
    _printCapture('order_independent', pngBytes);

    // The camera sees 3 tan(22.5 deg) units above and below the z = 0 plane.
    final half = 3 * math.tan(22.5 * math.pi / 180);
    // A pixel [side] of the crossing (-1 left, 1 right), well inside both
    // panes of the row at [y].
    List<int> pixelAt(double y, int side) {
      final px = (width / 2 + side * width * 0.12).round();
      final py = (height / 2 - y / half * height / 2).round();
      final o = (py * width + px) * 4;
      return [rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2)];
    }

    double decode(double c) => c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    int encode(double l) {
      final c = l.clamp(0.0, 1.0);
      final e = c <= 0.0031308
          ? c * 12.92
          : 1.055 * math.pow(c, 1 / 2.4) - 0.055;
      return (e * 255).round();
    }

    List<double> linear(Color c) => [decode(c.r), decode(c.g), decode(c.b)];
    final wall = linear(background);
    final surfaces = [(linear(red), red.a), (linear(blue), blue.a)];

    // The layer, the alpha-weighted average color at the joint coverage.
    final sumAlpha = surfaces.fold(0.0, (sum, s) => sum + s.$2);
    final revealage = surfaces.fold(1.0, (r, s) => r * (1 - s.$2));
    final layered = [
      for (var c = 0; c < 3; c++)
        encode(
          surfaces.fold(0.0, (sum, s) => sum + s.$1[c] * s.$2) /
                  sumAlpha *
                  (1 - revealage) +
              wall[c] * revealage,
        ),
    ];
    // Source over, the last of [order] on top.
    List<int> over(List<(List<double>, double)> order) => [
      for (var c = 0; c < 3; c++)
        encode(
          order.fold(
            wall[c],
            (under, s) => s.$1[c] * s.$2 + under * (1 - s.$2),
          ),
        ),
    ];

    bool near(List<int> a, List<int> b, int tolerance) {
      for (var c = 0; c < 3; c++) {
        if ((a[c] - b[c]).abs() > tolerance) return false;
      }
      return true;
    }

    final report = <String>[];
    final mismatches = <String>[];
    for (final (i, (blending, redFirst)) in rows.indexed) {
      final left = pixelAt(rowY[i], -1);
      final right = pixelAt(rowY[i], 1);
      final expected = blending == MaterialBlending.orderIndependent
          ? layered
          : over(redFirst ? surfaces : surfaces.reversed.toList());
      report.add(
        '${blending.name} ${redFirst ? 'red,blue' : 'blue,red'} '
        '$expected->$left|$right',
      );
      for (final pixel in [left, right]) {
        if (!near(pixel, expected, 3)) {
          mismatches.add(
            '${blending.name} row $i expected $expected, got $pixel',
          );
        }
      }
    }
    debugPrint('SMOKE order_independent: ${report.join('  ')}');
    expect(mismatches, isEmpty);
    // The two sorted orders must differ, or the rows above prove nothing.
    expect(
      near(over(surfaces), over(surfaces.reversed.toList()), 12),
      isFalse,
      reason: 'the sorted orders blend alike, so the scene tests nothing',
    );
  });

  // Opaque sprites of distinct colors across a zoomed, offset camera, a
  // y-sorted row, z overlaps, a turned sprite, a parallax layer and a
  // heads-up layer. On a grid of points, the topmost pick must be the
  // sprite whose color shows there, away from edges where neighboring picks
  // disagree. Runs alone with SMOKE_ONLY=pick2d.
  testWidgets('pick2D finds the 2D content that draws on top', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('pick2d')) return;
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    final white =
        gpu_shim.gpuContext.createTexture(
          gpu_shim.StorageMode.hostVisible,
          1,
          1,
          format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
        )..overwrite(
          ByteData.sublistView(Uint8List.fromList([255, 255, 255, 255])),
        );
    var hue = 0;
    Node2D box(double x, double y, double w, double h, {int z = 0}) {
      hue++;
      final color = vm.Vector4(
        (hue * 53 % 200 + 40) / 255,
        (hue * 97 % 200 + 40) / 255,
        (hue * 31 % 200 + 40) / 255,
        1,
      );
      return Node2D(position: vm.Vector2(x, y))
        ..zIndex = z
        ..addComponent(Sprite2D(white, size: vm.Vector2(w, h), color: color));
    }

    final scene = Scene()..environment = EnvironmentMap.empty();
    scene.add(
      Node2D(position: vm.Vector2(0.4, -0.2))
        ..addComponent(Camera2D(zoom: 1.25)),
    );
    scene.add(
      Node2D()
        ..ySort = true
        ..addAll([
          box(-1.2, 0.8, 0.7, 0.7),
          box(-0.9, 0.5, 0.7, 0.7),
          box(-0.6, 0.2, 0.7, 0.7),
        ]),
    );
    scene.add(box(0.6, 0.6, 0.9, 0.5, z: 2));
    scene.add(box(0.9, 0.4, 0.6, 0.9, z: 1));
    scene.add(box(0.7, -0.9, 1.0, 0.4)..rotation2D = 0.7);
    scene.add(
      Node2D(position: vm.Vector2(0, -1.5))
        ..addComponent(CanvasLayer(layer: -1, followFactor: 0.5))
        ..add(box(0, 0, 3.0, 0.5)),
    );
    scene.add(
      Node2D()
        ..addComponent(CanvasLayer(layer: 2, followFactor: 0))
        ..add(box(-1.4, 1.4, 0.6, 0.4)),
    );

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(
                  scene,
                  camera: PerspectiveCamera(position: vm.Vector3(0, 0, 3)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    await _settleGpu();
    var paced = false;
    for (var i = 0; i < (isAndroid ? 2 : 10); i++) {
      paced = await _pumpSettled(
        tester,
        scene,
        const Duration(milliseconds: 50),
      );
    }
    await _capturableFrame(
      tester,
      scene,
      const Duration(milliseconds: 50),
      paced,
      null,
    );
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final width = image.width;
    final height = image.height;
    image.dispose();

    // A phone may give the view less than kSmokeSize across.
    final size = Size(width.toDouble(), height.toDouble());
    Sprite2D? topAt(double x, double y) =>
        scene.pick2D(vm.Vector2(x, y), size.toSize2D())?.drawable as Sprite2D?;
    var checked = 0, hit = 0;
    List<int>? background;
    final mismatches = <String>[];
    for (var gy = 0; gy < height ~/ 16; gy++) {
      for (var gx = 0; gx < width ~/ 16; gx++) {
        final px = gx * 16 + 8, py = gy * 16 + 8;
        final top = topAt(px + 0.5, py + 0.5);
        // Edges blend, so only points whose neighbors pick the same.
        var interior = true;
        for (final (dx, dy) in [(-3, 0), (3, 0), (0, -3), (0, 3)]) {
          if (!identical(topAt(px + 0.5 + dx, py + 0.5 + dy), top)) {
            interior = false;
          }
        }
        if (!interior) continue;
        checked++;
        final o = (py * width + px) * 4;
        final out = [
          rgba.getUint8(o),
          rgba.getUint8(o + 1),
          rgba.getUint8(o + 2),
        ];
        // Where nothing is picked, the background, the same everywhere.
        final expected = top == null
            ? (background ??= out)
            : [
                (top.color.x * 255).round(),
                (top.color.y * 255).round(),
                (top.color.z * 255).round(),
              ];
        if (top != null) hit++;
        for (var c = 0; c < 3; c++) {
          if ((out[c] - expected[c]).abs() > 2) {
            mismatches.add('($px, $py) picked $expected, drew $out');
            break;
          }
        }
      }
    }
    debugPrint(
      'SMOKE pick2d: checked=$checked hit=$hit mismatches=${mismatches.length}',
    );
    expect(hit, greaterThan(100), reason: 'too few points landed on sprites');
    expect(mismatches, isEmpty);
  });

  // Unlit 3D boxes drawn through a Camera2D's view, with no camera given to
  // the SceneView, land on the pixels that 2D sprites of the same footprint
  // cover under the same Camera2D, and where its pixels per unit and zoom
  // put them: one box on the plane, one in front of it, one far behind.
  // Runs alone with SMOKE_ONLY=camera2d.
  testWidgets('Camera2D draws 3D content where 2D content at its place draws', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('camera2d')) return;
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    final white =
        gpu_shim.gpuContext.createTexture(
          gpu_shim.StorageMode.hostVisible,
          1,
          1,
          format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
        )..overwrite(
          ByteData.sublistView(Uint8List.fromList([255, 255, 255, 255])),
        );
    final center = vm.Vector2(0.4, -0.2);
    const zoom = 1.25;
    // x, y, z, width, height and color of each box, every edge within 170
    // pixels of the view's center so a phone-width view shows it.
    const boxes = [
      (-0.5, 0.5, 0.0, 0.8, 0.6, Color(0xFFE04030)),
      (0.8, 0.2, 3.0, 0.5, 1.1, Color(0xFF30C050)),
      (0.1, -0.9, -20.0, 1.3, 0.4, Color(0xFF3060E0)),
    ];
    // The boxes as unlit 3D cuboids, as 2D sprites in the implicit overlay
    // layer, or as sprites in world layers at the cuboids' depths.
    Scene build({bool threeD = false, bool world = false}) {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..toneMapping = ToneMappingMode.linear;
      scene.add(Node2D(position: center)..addComponent(Camera2D(zoom: zoom)));
      for (final (x, y, z, w, h, color) in boxes) {
        if (world) {
          scene.add(
            Node(localTransform: vm.Matrix4.translationValues(0, 0, z))
              ..addComponent(CanvasLayer(space: CanvasSpace.world))
              ..add(
                Node2D(position: vm.Vector2(x, y))..addComponent(
                  Sprite2D(
                    white,
                    size: vm.Vector2(w, h),
                    color: vm.Vector4(color.r, color.g, color.b, 1),
                  ),
                ),
              ),
          );
        } else if (threeD) {
          scene.add(
            Node(
              mesh: Mesh(
                CuboidGeometry(vm.Vector3(w, h, 0.1)),
                UnlitMaterial()..setBaseColor(color.toRgba()),
              ),
            )..position = vm.Vector3(x, y, z),
          );
        } else {
          scene.add(
            Node2D(position: vm.Vector2(x, y))..addComponent(
              Sprite2D(
                white,
                size: vm.Vector2(w, h),
                color: vm.Vector4(color.r, color.g, color.b, 1),
              ),
            ),
          );
        }
      }
      return scene;
    }

    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    Future<(ByteData, int, int)> render(Scene scene) async {
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            backgroundColor: kSmokeClear,
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: kSmokeSize.toDouble(),
                  height: kSmokeSize.toDouble(),
                  child: SceneView(scene),
                ),
              ),
            ),
          ),
        ),
      );
      await _settleGpu();
      var paced = false;
      for (var i = 0; i < (isAndroid ? 2 : 10); i++) {
        paced = await _pumpSettled(
          tester,
          scene,
          const Duration(milliseconds: 50),
        );
      }
      await _capturableFrame(
        tester,
        scene,
        const Duration(milliseconds: 50),
        paced,
        null,
      );
      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final size = (rgba, image.width, image.height);
      image.dispose();
      return size;
    }

    // Each box's bounds (left, top, right, bottom) in pixels, counting the
    // pixels nearer its color than any other box's or the background's (the
    // top left pixel, which no box covers), which puts an antialiased edge
    // at half coverage.
    List<List<int>> bounds(ByteData rgba, int width, int height) {
      final palette = [
        [for (var k = 0; k < 3; k++) rgba.getUint8(k).toDouble()],
        for (final box in boxes)
          [box.$6.r * 255, box.$6.g * 255, box.$6.b * 255],
      ];
      final out = [
        for (final _ in boxes) [width, height, -1, -1],
      ];
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final o = (y * width + x) * 4;
          var best = 0;
          var bestDistance = double.infinity;
          for (var c = 0; c < palette.length; c++) {
            var d = 0.0;
            for (var k = 0; k < 3; k++) {
              final e = rgba.getUint8(o + k) - palette[c][k];
              d += e * e;
            }
            if (d < bestDistance) {
              bestDistance = d;
              best = c;
            }
          }
          if (best == 0) continue;
          final b = out[best - 1];
          b[0] = math.min(b[0], x);
          b[1] = math.min(b[1], y);
          b[2] = math.max(b[2], x + 1);
          b[3] = math.max(b[3], y + 1);
        }
      }
      return out;
    }

    final (rgba3D, width, height) = await render(build(threeD: true));
    final (rgba2D, width2D, height2D) = await render(build());
    final (rgbaWorld, widthWorld, heightWorld) = await render(
      build(world: true),
    );
    expect((width2D, height2D), (width, height));
    expect((widthWorld, heightWorld), (width, height));
    final drawn3D = bounds(rgba3D, width, height);
    final drawn2D = bounds(rgba2D, width, height);
    final drawnWorld = bounds(rgbaWorld, width, height);
    // 100 logical pixels a unit at the camera's zoom, its center mid-view.
    const ppu = 100 * zoom;
    final mismatches = <String>[];
    for (final (i, (x, y, _, w, h, _)) in boxes.indexed) {
      // Clipped to the capture, which is narrower than kSmokeSize on a phone.
      final expected = [
        (width / 2 + (x - w / 2 - center.x) * ppu).clamp(0, width),
        (height / 2 - (y + h / 2 - center.y) * ppu).clamp(0, height),
        (width / 2 + (x + w / 2 - center.x) * ppu).clamp(0, width),
        (height / 2 - (y - h / 2 - center.y) * ppu).clamp(0, height),
      ];
      for (var k = 0; k < 4; k++) {
        if ((drawn3D[i][k] - drawn2D[i][k]).abs() > 1 ||
            (drawnWorld[i][k] - drawn2D[i][k]).abs() > 1 ||
            (drawn3D[i][k] - expected[k]).abs() > 1) {
          mismatches.add(
            'box $i: 3D ${drawn3D[i]} 2D ${drawn2D[i]} world '
            '${drawnWorld[i]} expected '
            '${expected.map((e) => e.round()).toList()}',
          );
          break;
        }
      }
    }
    debugPrint(
      'SMOKE camera2d: 3D ${drawn3D.join(' ')} 2D ${drawn2D.join(' ')} '
      'world ${drawnWorld.join(' ')} mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty);
  });

  testWidgets('world canvas layers stand in the 3D world', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_world')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    final white = _solidTexture(255, 255, 255);
    const green = Color(0xFF28C83C);
    const yellow = Color(0xFFDCC828);
    const display = Color(0xFFC08040);
    const sceneReferred = Color(0xFF4080C0);
    const through = Color(0xFF963CDC);
    const near = Color(0xFFE6E6E6);
    const far = Color(0xFF1E1E1E);

    // Two unlit boxes standing one unit in front of the z = 0 plane.
    Node box(double x, Color color) => Node(
      mesh: Mesh(
        CuboidGeometry(vm.Vector3(1.2, 3, 0.2)),
        UnlitMaterial()..setBaseColor(color.toRgba()),
      ),
    )..position = vm.Vector3(x, 0, 1);
    // A world layer at depth [z] holding one sprite.
    Node layer(
      double z,
      double x,
      double y,
      double w,
      double h,
      Color color, {
      bool sceneReferred = false,
      bool depthTest = true,
    }) => Node(localTransform: vm.Matrix4.translationValues(0, 0, z))
      ..addComponent(
        CanvasLayer(
          space: CanvasSpace.world,
          sceneReferred: sceneReferred,
          depthTest: depthTest,
        ),
      )
      ..add(
        Node2D(position: vm.Vector2(x, y))..addComponent(
          Sprite2D(
            white,
            size: vm.Vector2(w, h),
            color: vm.Vector4(color.r, color.g, color.b, 1),
          ),
        ),
      );

    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    for (final node in [
      box(-1, green),
      box(1.2, yellow),
      // Half behind the green box.
      layer(0, -1.3, 0.8, 2.2, 0.8, display),
      // Half behind the yellow box, drawn before tone mapping.
      layer(0, 1.3, -0.8, 2.2, 0.8, sceneReferred, sceneReferred: true),
      // Wholly behind the green box, but not depth tested.
      layer(0, -1.0, -0.8, 0.8, 0.8, through, depthTest: false),
      // Mounted nearest first, so mount order alone would put the far layer
      // on top where they overlap.
      layer(0.5, 0, 1.9, 1.0, 0.8, near),
      layer(-1, 0, 1.9, 1.0, 1.4, far),
    ]) {
      scene.add(node);
    }
    final camera = PerspectiveCamera(
      position: vm.Vector3(0, 0, 8),
      target: vm.Vector3.zero(),
    );

    final mismatches = <String>[];
    final report = <String>[];
    for (final exposure in [1.0, 2.0]) {
      scene.exposure = exposure;
      final (rgba, width, height) = await _captureView(
        tester,
        scene,
        camera: camera,
      );
      final viewProjection = camera.getViewTransform(
        Size2D(width.toDouble(), height.toDouble()),
      );
      // The pixel a world point lands on.
      (int, int, int) at(double x, double y, double z) {
        final clip = viewProjection.transform(vm.Vector4(x, y, z, 1));
        final px = ((clip.x / clip.w + 1) / 2 * width).floor();
        final py = ((1 - clip.y / clip.w) / 2 * height).floor();
        final o = (py * width + px) * 4;
        return (rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2));
      }

      void check(String what, (int, int, int) got, (int, int, int) want) {
        report.add('$what $got');
        final close =
            (got.$1 - want.$1).abs() <= 4 &&
            (got.$2 - want.$2).abs() <= 4 &&
            (got.$3 - want.$3).abs() <= 4;
        if (!close)
          mismatches.add('$what at exposure $exposure: $got not $want');
      }

      (int, int, int) bytes(Color c) =>
          ((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());

      // Display-referred content keeps its authored color at any exposure.
      check('display', at(-2.0, 0.8, 0), bytes(display));
      check('through', at(-1.0, -0.8, 0), bytes(through));
      check('near', at(0, 1.9, 0.5), bytes(near));
      check('far', at(0, 1.3, -1), bytes(far));
      if (exposure == 1) {
        check('display hidden', at(-1.0, 0.8, 0), bytes(green));
        check('scene hidden', at(1.2, -0.8, 0), bytes(yellow));
        check('scene', at(2.2, -0.8, 0), bytes(sceneReferred));
      } else {
        // Scene-referred content takes the exposure: each channel's linear
        // value doubles, then clamps.
        check('scene', at(2.2, -0.8, 0), (91, 176, 255));
      }
    }
    debugPrint(
      'SMOKE canvas_world: ${report.join(', ')} '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty);
  });

  // Cut out world layers write depth, so they hide and are hidden per pixel
  // whatever their order, show through 3D glass in front of them, and join
  // the depth prepass, where a blended layer takes the backdrop's depth.
  // Runs alone with SMOKE_ONLY=canvas_cutout.
  testWidgets('cut out world layers write depth', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_cutout')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    final white = _solidTexture(255, 255, 255);
    // Opaque teal on the left, transparent on the right.
    final half =
        gpu_shim.gpuContext.createTexture(
          gpu_shim.StorageMode.hostVisible,
          2,
          1,
          format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
        )..overwrite(
          ByteData.sublistView(
            Uint8List.fromList([40, 170, 160, 255, 0, 0, 0, 0]),
          ),
        );
    const red = Color(0xFFD23C32);
    const blue = Color(0xFF3250D2);
    const orange = Color(0xFFE6963C);
    const cyan = Color(0xFF3CC8DC);
    const green = Color(0xFF50B43C);
    const gray = Color(0xFF808080);
    const yellow = Color(0xFFDCC828);
    const purple = Color(0xFF7832B4);
    const teal = Color(0xFF28AAA0);
    const glass = Color(0x80F0F0F0);
    const black = Color(0xFF000000);

    Node2D sprite(Color color, double w, double h, {gpu_shim.Texture? image}) =>
        Node2D()..addComponent(
          Sprite2D(
            image ?? white,
            size: vm.Vector2(w, h),
            color: image == null
                ? vm.Vector4(color.r, color.g, color.b, 1)
                : vm.Vector4.all(1),
            filter: CanvasFilter.nearest,
          ),
        );
    // A world layer placed by [transform].
    Node layer(
      vm.Matrix4 transform,
      List<Node2D> sprites, {
      bool sceneReferred = true,
      AlphaMode alphaMode = AlphaMode.mask,
    }) => Node(localTransform: transform)
      ..addComponent(
        CanvasLayer(
          space: CanvasSpace.world,
          sceneReferred: sceneReferred,
          alphaMode: alphaMode,
        ),
      )
      ..addAll(sprites);
    vm.Matrix4 place(double x, double y, double z) =>
        vm.Matrix4.translationValues(x, y, z);
    const turn = 35 * vm.degrees2Radians;
    const tilt = -0.8;
    final turned = [
      for (final angle in [turn, -turn])
        for (final x in [-1.3, 1.3]) place(x, 1.5, 0)..rotateY(angle),
    ];
    final tilted = place(-1.3, -1.6, 0)..rotateX(tilt);

    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    for (final node in [
      // Two scene-referred layers crossing, each nearer on one side. Mounted
      // so draw order alone would put red on top on both.
      layer(turned[2], [sprite(blue, 1.6, 0.6)]),
      layer(turned[0], [sprite(red, 1.6, 0.6)]),
      // A display-referred layer crossing a scene-referred one. It is
      // composited after it, yet hidden where it is behind.
      layer(turned[1], [sprite(orange, 1.6, 0.6)], sceneReferred: false),
      layer(turned[3], [sprite(cyan, 1.6, 0.6)]),
      // 3D glass in front of a cut out sprite.
      layer(place(-1.3, 0, 0), [sprite(green, 1.4, 0.8)]),
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.5, 0.5, 0.1)),
          UnlitMaterial()
            ..alphaMode = AlphaMode.blend
            ..setBaseColor(glass.toRgba()),
        ),
      )..position = vm.Vector3(-1.3, 0, 1),
      // A blended layer seen through a cut out sprite's transparent half.
      layer(
        place(1.3, 0, -1),
        [sprite(gray, 1.8, 0.8)],
        sceneReferred: false,
        alphaMode: AlphaMode.blend,
      ),
      layer(place(1.3, 0, 0), [sprite(teal, 1.4, 0.5, image: half)]),
      // Overlapping records in one tilted layer keep their order.
      layer(tilted, [sprite(yellow, 1.8, 0.9), sprite(purple, 0.9, 0.45)]),
      // A cut out shape crossing a sprite, mounted first, so the sprite
      // shows over it on its near side unless the shape wrote depth.
      layer(place(0, 0, 0)..rotateY(turn), [
        Node2D()..addComponent(
          DrawList2DComponent(
            onDraw: (list) => list.drawRect(
              const Rect2D.fromLTWH(-50, -20, 100, 40),
              orange.toRgba(),
              antiAlias: true,
            ),
          ),
        ),
      ]),
      layer(place(0, 0, 0)..rotateY(-turn), [sprite(cyan, 1.0, 0.4)]),
      // An opaque layer draws its transparent half black.
      layer(place(1.3, -1.6, 0), [
        sprite(teal, 1.4, 0.5, image: half),
      ], alphaMode: AlphaMode.opaque),
    ]) {
      scene.add(node);
    }
    final camera = PerspectiveCamera(
      position: vm.Vector3(0, 0, 8),
      target: vm.Vector3.zero(),
    );

    double toLinear(double c) => c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    double toSrgb(double c) =>
        c <= 0.0031308 ? c * 12.92 : 1.055 * math.pow(c, 1 / 2.4) - 0.055;
    (int, int, int) bytes(Color c) =>
        ((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());
    int over(double front, double back) =>
        (toSrgb(glass.a * toLinear(front) + (1 - glass.a) * toLinear(back)) *
                255)
            .round();

    final mismatches = <String>[];
    final report = <String>[];
    ByteData rgba;
    int width;
    int height;
    (rgba, width, height) = await _captureView(tester, scene, camera: camera);
    var viewProjection = camera.getViewTransform(
      Size2D(width.toDouble(), height.toDouble()),
    );
    // The color at the pixel layer point ([x], [y]) of a layer placed by
    // [transform] lands on.
    (int, int, int) at(vm.Matrix4 transform, double x, double y) {
      final clip = viewProjection
          .multiplied(transform)
          .transform(vm.Vector4(x, y, 0, 1));
      final px = ((clip.x / clip.w + 1) / 2 * width).floor();
      final py = ((1 - clip.y / clip.w) / 2 * height).floor();
      final o = (py * width + px) * 4;
      return (rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2));
    }

    bool close((int, int, int) a, (int, int, int) b, [int within = 4]) =>
        (a.$1 - b.$1).abs() <= within &&
        (a.$2 - b.$2).abs() <= within &&
        (a.$3 - b.$3).abs() <= within;
    void check(String what, (int, int, int) got, (int, int, int) want) {
      report.add('$what $got');
      if (!close(got, want)) mismatches.add('$what: $got not $want');
    }

    check('red near', at(turned[0], -0.55, 0), bytes(red));
    check('blue near', at(turned[2], 0.55, 0), bytes(blue));
    check('orange near', at(turned[1], -0.55, 0), bytes(orange));
    check('cyan near', at(turned[3], 0.55, 0), bytes(cyan));
    check('green', at(place(-1.3, 0, 0), 0.55, 0), bytes(green));
    check('glass', at(place(-1.3, 0, 1), 0, 0), (
      over(glass.r, green.r),
      over(glass.g, green.g),
      over(glass.b, green.b),
    ));
    check('teal', at(place(1.3, 0, 0), -0.35, 0), bytes(teal));
    check('cut away', at(place(1.3, 0, 0), 0.35, 0), bytes(gray));
    check(
      'shape near',
      at(place(0, 0, 0)..rotateY(turn), -0.35, 0),
      bytes(orange),
    );
    check(
      'sprite near',
      at(place(0, 0, 0)..rotateY(-turn), 0.35, 0),
      bytes(cyan),
    );
    check('opaque teal', at(place(1.3, -1.6, 0), -0.35, 0), bytes(teal));
    check('opaque black', at(place(1.3, -1.6, 0), 0.35, 0), bytes(black));
    check('yellow', at(tilted, 0.75, 0), bytes(yellow));
    // Every pixel inside the purple record, which shares its plane with the
    // yellow one under it.
    var purpleSamples = 0;
    var notPurple = 0;
    for (var i = 0; i <= 40; i++) {
      for (var j = 0; j <= 20; j++) {
        purpleSamples++;
        final got = at(tilted, (i / 40 - 0.5) * 0.8, (j / 20 - 0.5) * 0.36);
        if (!close(got, bytes(purple))) notPurple++;
      }
    }
    report.add('not purple $notPurple of $purpleSamples');
    if (notPurple > 0) mismatches.add('$notPurple samples not purple');

    // Depth of field reads the depth prepass: a cut out layer in focus stays
    // sharp before a blurred backdrop, while a blended one beside it takes
    // the backdrop's depth and blurs with it. The backdrop is the only 3D
    // content, far behind the sprites, so they also show that world layers
    // bound the fitted near plane.
    final dof = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    dof.depthOfField
      ..enabled = true
      ..focusDistance = 8
      ..fStop = 1.0
      ..blurScale = 40;
    for (var i = -8; i < 8; i++) {
      dof.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(2, 60, 0.2)),
            UnlitMaterial()..setBaseColor(
              i.isEven
                  ? const Rgba.fromArgb32(0xFFF0F0F0)
                  : const Rgba.fromArgb32(0xFF1E1E1E),
            ),
          ),
        )..position = vm.Vector3(i * 2 + 1, 0, -25),
      );
    }
    final sharp = place(-1.2, 0, 0);
    final soft = place(1.2, 0, 0);
    // A cut out shape and text join the prepass as sprites do.
    final sharpShape = place(-1.2, 2.0, 0);
    final fontData = await rootBundle.load('assets/fonts/scene_text_test.ttf');
    final fonts = FontCollection()
      ..add(
        fontData.buffer.asUint8List(
          fontData.offsetInBytes,
          fontData.lengthInBytes,
        ),
      );
    dof
      ..add(layer(sharp, [sprite(orange, 1.6, 1.6)]))
      ..add(layer(soft, [sprite(orange, 1.6, 1.6)], alphaMode: AlphaMode.blend))
      ..add(
        layer(sharpShape, [
          Node2D()..addComponent(
            DrawList2DComponent(
              pixelsPerUnit: 100,
              onDraw: (list) => list.drawRect(
                const Rect2D.fromLTWH(-80, -30, 160, 60),
                orange.toRgba(),
                antiAlias: true,
              ),
            ),
          ),
        ]),
      )
      ..add(
        layer(place(1.2, 2.0, 0), [
          Node2D()..addComponent(
            Text2D(
              TextLayout(fonts, [
                StyledText(
                  'A',
                  const TextRunStyle(size: 120, color: 0xFFE6963C),
                ),
              ]),
              pixelsPerUnit: 100,
            ),
          ),
        ]),
      );
    (rgba, width, height) = await _captureView(tester, dof, camera: camera);
    viewProjection = camera.getViewTransform(
      Size2D(width.toDouble(), height.toDouble()),
    );
    // The largest channel difference from orange six pixels inside the
    // sprite's left and right edges and at its center.
    int blur(vm.Matrix4 transform) {
      final inset =
          6 / (height / (2 * 8 * math.tan(22.5 * vm.degrees2Radians)));
      var worst = 0;
      for (final x in [-0.8 + inset, 0.0, 0.8 - inset]) {
        final got = at(transform, x, 0);
        final want = bytes(orange);
        worst = math.max(worst, (got.$1 - want.$1).abs());
        worst = math.max(worst, (got.$2 - want.$2).abs());
        worst = math.max(worst, (got.$3 - want.$3).abs());
      }
      return worst;
    }

    final sharpBlur = blur(sharp);
    final softBlur = blur(soft);
    final shapeBlur = blur(sharpShape);
    report.add('dof cut out $sharpBlur shape $shapeBlur blended $softBlur');
    if (sharpBlur > 6) mismatches.add('cut out sprite blurred by $sharpBlur');
    if (shapeBlur > 6) mismatches.add('cut out shape blurred by $shapeBlur');
    if (softBlur < 30) {
      mismatches.add('blended control blurred only $softBlur');
    }
    debugPrint(
      'SMOKE canvas_cutout: ${report.join(', ')} '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // Atlas frames (turned and trimmed), sliced and tiled sprites, an
  // immediate draw list and text, each in a retained overlay layer where
  // its pixels can be predicted. Runs alone with SMOKE_ONLY=canvas_retained.
  testWidgets('retained 2D drawables land where they are placed', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_retained')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);
    final fontData = await rootBundle.load('assets/fonts/scene_text_test.ttf');
    final fonts = FontCollection()
      ..add(
        fontData.buffer.asUint8List(
          fontData.offsetInBytes,
          fontData.lengthInBytes,
        ),
      );

    gpu_shim.Texture texture(int width, List<List<int>> texels) =>
        gpu_shim.gpuContext.createTexture(
          gpu_shim.StorageMode.hostVisible,
          width,
          texels.length ~/ width,
          format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
        )..overwrite(
          ByteData.sublistView(
            Uint8List.fromList([for (final t in texels) ...t]),
          ),
        );
    const red = [220, 40, 40, 255];
    const green = [40, 200, 60, 255];
    const blue = [40, 60, 220, 255];
    const yellow = [230, 210, 40, 255];
    const cyan = [40, 200, 220, 255];
    const white = [240, 240, 240, 255];
    const orange = [230, 140, 40, 255];

    // A 2 by 3 sprite, rows red green, blue yellow, cyan white, stored
    // turned a quarter clockwise as 3 by 2 texels: source (x, y) lands on
    // stored (2 - y, x).
    final source = [
      [red, green],
      [blue, yellow],
      [cyan, white],
    ];
    final turned = texture(3, [
      for (var y = 0; y < 2; y++)
        for (var x = 0; x < 3; x++) source[2 - x][y],
    ]);
    final turnedFrame = SpriteFrame(
      turned,
      region: const Rect2D.fromLTWH(0, 0, 3, 2),
      rotated: true,
    );
    // A 4 by 4 sprite whose only opaque texels, a 2 by 2 block (orange over
    // green), were trimmed from its top right.
    final trimmedFrame = SpriteFrame(
      texture(2, [orange, orange, green, green]),
      region: const Rect2D.fromLTWH(0, 0, 2, 2),
      sourceSize: const Size2D(4, 4),
      offset: vm.Vector2(2, 0),
    );
    // Red corners, green edges and a blue middle, one texel each.
    final panel = texture(3, [
      red, green, red, //
      green, blue, green, //
      red, green, red,
    ]);
    // A two-texel middle (blue then orange) between one-texel borders.
    final strip = texture(4, [
      red, green, green, red, //
      green, blue, orange, green, //
      red, green, green, red,
    ]);

    Node2D place(double x, double y, Component drawable) =>
        Node2D(position: vm.Vector2(x, y))..addComponent(drawable);
    final scene = Scene();
    for (final node in [
      place(
        -1.8,
        1.2,
        Sprite2D.frame(
          turnedFrame,
          pixelsPerUnit: 5,
          filter: CanvasFilter.nearest,
        ),
      ),
      place(
        -0.8,
        1.2,
        Sprite2D.frame(
          trimmedFrame,
          pixelsPerUnit: 5,
          filter: CanvasFilter.nearest,
        ),
      ),
      place(
        0.8,
        1.4,
        Sprite2D(
          panel,
          size: vm.Vector2(1.6, 0.8),
          pixelsPerUnit: 10,
          filter: CanvasFilter.nearest,
          drawMode: SpriteDrawMode.sliced,
          border: const EdgeInsets2D.all(1),
        ),
      ),
      place(
        0.8,
        0.2,
        Sprite2D(
          strip,
          size: vm.Vector2(1.0, 0.3),
          pixelsPerUnit: 10,
          filter: CanvasFilter.nearest,
          drawMode: SpriteDrawMode.tiled,
          border: const EdgeInsets2D.all(1),
        ),
      ),
      place(
        -1.8,
        -0.6,
        DrawList2DComponent(
          onDraw: (list) => list
            ..drawCircle(
              vm.Vector2(20, 20),
              16,
              const Rgba.fromArgb32(0xFF28C8DC),
            )
            ..drawRect(
              const Rect2D.fromLTWH(50, 0, 40, 20),
              const Rgba.fromArgb32(0xFFE6D228),
            ),
        ),
      ),
      // A turned square, whose edges show whether the overlay antialiases.
      Node2D(position: vm.Vector2(-0.6, -1.6), rotation: 0.5)..addComponent(
        Sprite2D(texture(1, [green]), size: vm.Vector2(0.6, 0.6)),
      ),
      place(
        0.8,
        -1.2,
        Text2D(
          TextLayout(fonts, [
            StyledText('A', const TextRunStyle(size: 96, color: 0xFFFFFFFF)),
          ]),
        ),
      ),
    ]) {
      scene.add(node);
    }

    final (rgba, width, height) = await _captureView(tester, scene);
    // The pixel a layer point lands on: the view centers the origin at 100
    // pixels a unit, y up.
    List<int> at(double x, double y) {
      final px = (width / 2 + x * 100).floor();
      final py = (height / 2 - y * 100).floor();
      final o = (py * width + px) * 4;
      return [rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2)];
    }

    final mismatches = <String>[];
    final report = <String>[];
    void check(String what, List<int> got, List<int> want) {
      report.add('$what $got');
      for (var c = 0; c < 3; c++) {
        if ((got[c] - want[c]).abs() > 4) {
          mismatches.add('$what: $got not ${want.sublist(0, 3)}');
          return;
        }
      }
    }

    // The turned sprite, 0.4 by 0.6 units around (-1.8, 1.2): each source
    // texel is a 0.2 unit cell, rows from the top.
    for (var y = 0; y < 3; y++) {
      for (var x = 0; x < 2; x++) {
        check(
          'turned ($x, $y)',
          at(-1.8 - 0.1 + x * 0.2, 1.2 + 0.2 - y * 0.2),
          source[y][x],
        );
      }
    }
    // The trimmed block keeps its top-right place in the 0.8 unit square.
    check('trimmed top', at(-0.8 + 0.3, 1.2 + 0.3), orange);
    check('trimmed bottom', at(-0.8 + 0.3, 1.2 + 0.1), green);
    // Borders 0.1 units wide around a stretched middle.
    check('sliced corner', at(0.8 - 0.75, 1.4 + 0.35), red);
    check('sliced edge', at(0.8 - 0.3, 1.4 + 0.35), green);
    check('sliced side', at(0.8 - 0.75, 1.4), green);
    check('sliced middle', at(0.8 + 0.5, 1.4 - 0.2), blue);
    // The middle repeats blue, orange every 0.1 units from 0.1 in.
    for (var i = 0; i < 8; i++) {
      check(
        'tile $i',
        at(0.8 - 0.5 + 0.1 + 0.05 + i * 0.1, 0.2),
        i.isEven ? blue : orange,
      );
    }
    // The list draws in pixels with y down from (-1.8, -0.6).
    check('circle', at(-1.8 + 0.2, -0.6 - 0.2), cyan);
    check('rect', at(-1.8 + 0.7, -0.6 - 0.1), yellow);
    // Text upright: an A's bright pixels gather toward its base.
    final box = (
      left: (width / 2 + 0.3 * 100).floor(),
      right: (width / 2 + 1.3 * 100).floor(),
      top: (height / 2 + 0.7 * 100).floor(),
      bottom: (height / 2 + 1.7 * 100).floor(),
    );
    var lit = 0, upper = 0, lower = 0, outside = 0;
    final mid = (box.top + box.bottom) ~/ 2;
    for (var py = box.top - 20; py < box.bottom + 20; py++) {
      for (var px = box.left - 20; px < box.right + 20; px++) {
        final o = (py * width + px) * 4;
        if (rgba.getUint8(o) < 200 || rgba.getUint8(o + 1) < 200) continue;
        final inside =
            px >= box.left &&
            px < box.right &&
            py >= box.top &&
            py < box.bottom;
        if (!inside) {
          outside++;
          continue;
        }
        lit++;
        if (py < mid) {
          upper++;
        } else {
          lower++;
        }
      }
    }
    report.add('text lit $lit upper $upper lower $lower outside $outside');
    // Pixels part green and part background, around the turned square.
    final background = at(-0.6 + 0.6, -1.6 + 0.6);
    var partial = 0;
    for (var py = 0; py < 90; py++) {
      for (var px = 0; px < 90; px++) {
        final x = (width / 2 - 60 - 45 + px).floor();
        final y = (height / 2 + 160 - 45 + py).floor();
        final o = (y * width + x) * 4;
        final got = [
          rgba.getUint8(o),
          rgba.getUint8(o + 1),
          rgba.getUint8(o + 2),
        ];
        bool near(List<int> c) => [
          for (var i = 0; i < 3; i++) (got[i] - c[i]).abs() <= 8,
        ].every((ok) => ok);
        if (!near(green) && !near(background)) partial++;
      }
    }
    report.add('edge pixels $partial');
    if (partial < 40) mismatches.add('turned edges aliased ($partial partial)');
    if (lit < 200) mismatches.add('text drew only $lit bright pixels');
    if (lower <= upper) mismatches.add('text upside down ($upper over $lower)');
    debugPrint(
      'SMOKE canvas_retained: ${report.join(', ')} '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // Shapes and text in world layers: depth tested against 3D content,
  // scene-referred where asked, and antialiased about a pixel wide under
  // perspective. Runs alone with SMOKE_ONLY=canvas_world_kinds.
  testWidgets('shapes and text stand in world layers', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_world_kinds')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);
    final fontData = await rootBundle.load('assets/fonts/scene_text_test.ttf');
    final fonts = FontCollection()
      ..add(
        fontData.buffer.asUint8List(
          fontData.offsetInBytes,
          fontData.lengthInBytes,
        ),
      );

    const display = Color(0xFFC08040);
    const scene = Color(0xFF4080C0);
    const green = Color(0xFF28C83C);
    const glass = Color(0x80F0F0F0);
    Node layer(
      double x,
      double y,
      Component drawable, {
      bool sceneReferred = false,
    }) => Node(localTransform: vm.Matrix4.translationValues(x, y, 0))
      ..addComponent(
        CanvasLayer(space: CanvasSpace.world, sceneReferred: sceneReferred),
      )
      ..add(Node2D()..addComponent(drawable));

    final world = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    for (final node in [
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(1.0, 3, 0.2)),
          UnlitMaterial()..setBaseColor(green.toRgba()),
        ),
      )..position = vm.Vector3(0, 0, 1),
      // A circle in the open, and one half behind the box.
      layer(
        -1.4,
        0.9,
        DrawList2DComponent(
          onDraw: (list) =>
              list.drawCircle(vm.Vector2.zero(), 50, display.toRgba()),
        ),
      ),
      layer(
        -0.3,
        -0.9,
        DrawList2DComponent(
          onDraw: (list) =>
              list.drawCircle(vm.Vector2.zero(), 60, display.toRgba()),
        ),
      ),
      // A scene-referred rect, and text.
      layer(
        1.4,
        -0.9,
        DrawList2DComponent(
          onDraw: (list) => list.drawRect(
            const Rect2D.fromLTWH(-40, -40, 80, 80),
            scene.toRgba(),
            antiAlias: true,
          ),
        ),
        sceneReferred: true,
      ),
      layer(
        1.4,
        0.9,
        Text2D(
          TextLayout(fonts, [
            StyledText('A', const TextRunStyle(size: 96, color: 0xFFFFFFFF)),
          ]),
        ),
      ),
      // Glass in front of the scene-referred rect's left half covers it.
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.4, 0.4, 0.05)),
          UnlitMaterial()
            ..alphaMode = AlphaMode.blend
            ..setBaseColor(glass.toRgba()),
        ),
      )..position = vm.Vector3(1.2, -0.9, 0.5),
      // A sprite half behind the box, for picks.
      layer(
        0.4,
        1.0,
        Sprite2D(_solidTexture(230, 230, 230), size: vm.Vector2(0.6, 0.3))
          ..color = vm.Vector4(1, 1, 1, 1),
      ),
      // A billboard turned almost edge on still faces the camera, round.
      Node(
          localTransform: vm.Matrix4.translationValues(-1.6, -0.9, 0)
            ..rotateY(1.4),
        )
        ..addComponent(
          CanvasLayer(
            space: CanvasSpace.world,
            billboard: CanvasBillboard.view,
          ),
        )
        ..add(
          Node2D()..addComponent(
            DrawList2DComponent(
              onDraw: (list) =>
                  list.drawCircle(vm.Vector2.zero(), 30, display.toRgba()),
            ),
          ),
        ),
    ]) {
      world.add(node);
    }
    final camera = PerspectiveCamera(
      position: vm.Vector3(0, 0, 8),
      target: vm.Vector3.zero(),
    );

    // Captured in device pixels, the circle's edge being one of them wide. A
    // capture at a ratio of 1 samples one device pixel in nine at a ratio of
    // 3, and shows a third of the edge.
    final ratio = tester.view.devicePixelRatio;
    final mismatches = <String>[];
    final report = <String>[];
    for (final exposure in [1.0, 2.0]) {
      world.exposure = exposure;
      final (rgba, width, height) = await _captureView(
        tester,
        world,
        camera: camera,
        pixelRatio: ratio,
      );
      final viewProjection = camera.getViewTransform(
        Size2D(width.toDouble(), height.toDouble()),
      );
      (int, int) pixel(double x, double y, double z) {
        final clip = viewProjection.transform(vm.Vector4(x, y, z, 1));
        return (
          ((clip.x / clip.w + 1) / 2 * width).floor(),
          ((1 - clip.y / clip.w) / 2 * height).floor(),
        );
      }

      (int, int, int) color(int px, int py) {
        final o = (py * width + px) * 4;
        return (rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2));
      }

      (int, int, int) at(double x, double y, double z) {
        final (px, py) = pixel(x, y, z);
        return color(px, py);
      }

      (int, int, int) bytes(Color c) =>
          ((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());
      bool close((int, int, int) a, (int, int, int) b) =>
          (a.$1 - b.$1).abs() <= 4 &&
          (a.$2 - b.$2).abs() <= 4 &&
          (a.$3 - b.$3).abs() <= 4;
      void check(String what, (int, int, int) got, (int, int, int) want) {
        report.add('$what $got');
        if (!close(got, want)) {
          mismatches.add('$what at exposure $exposure: $got not $want');
        }
      }

      check('circle', at(-1.4, 0.9, 0), bytes(display));
      check('circle shown', at(-0.75, -0.9, 0), bytes(display));
      if (exposure == 1) {
        // The box takes the exposure, so it is checked at 1 only.
        check('circle hidden', at(-0.1, -0.9, 0), bytes(green));
        check('scene rect', at(1.6, -0.9, 0), bytes(scene));
        double toLinear(double c) => c <= 0.04045
            ? c / 12.92
            : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
        int over(double front, double back) =>
            ((toLinear(back) * (1 - glass.a) + toLinear(front) * glass.a) <=
                        0.0031308
                    ? 0
                    : (1.055 *
                                  math.pow(
                                    toLinear(back) * (1 - glass.a) +
                                        toLinear(front) * glass.a,
                                    1 / 2.4,
                                  ) -
                              0.055) *
                          255)
                .round();
        check('glass over rect', at(1.2, -0.9, 0.5), (
          over(glass.r, scene.r),
          over(glass.g, scene.g),
          over(glass.b, scene.b),
        ));
        // Round on screen: as wide as it is tall.
        final (bx, by) = pixel(-1.6, -0.9, 0);
        final reach = (40 * ratio).round();
        var wide = 0, tall = 0;
        for (var d = -reach; d <= reach; d++) {
          if (close(color(bx + d, by), bytes(display))) wide++;
          if (close(color(bx, by + d), bytes(display))) tall++;
        }
        report.add('billboard $wide by $tall');
        // A pick behind the box finds nothing showing, though the sprite
        // is still under it; beside the box it finds the sprite.
        ui.Offset logical(double x, double y) {
          final (px, py) = pixel(x, y, 0);
          return ui.Offset(px + 0.5, py + 0.5);
        }

        final viewSize = ui.Size(width.toDouble(), height.toDouble());
        final hidden = world.pick2D(
          logical(0.2, 1.0).toVector2(),
          viewSize.toSize2D(),
          camera: camera,
        );
        final under = world.pick2DAll(
          logical(0.2, 1.0).toVector2(),
          viewSize.toSize2D(),
          camera: camera,
        );
        final beside = world.pick2D(
          logical(0.65, 1.0).toVector2(),
          viewSize.toSize2D(),
          camera: camera,
        );
        report.add(
          'picks hidden ${hidden != null} under ${under.length} '
          'beside ${beside != null}',
        );
        if (hidden != null || under.length != 1 || beside == null) {
          mismatches.add('picks through the box');
        }
        if (wide < 30 * ratio || (wide - tall).abs() > 2 * ratio) {
          mismatches.add('billboard $wide by $tall');
        }
        // Antialiased about a pixel wide around the circle in the open.
        final background = color(4, 4);
        final (cx, cy) = pixel(-1.4, 0.9, 0);
        final (ex, _) = pixel(-1.4 + 0.5, 0.9, 0);
        final radius = (ex - cx).abs();
        var partial = 0;
        for (var py = cy - radius - 4; py <= cy + radius + 4; py++) {
          for (var px = cx - radius - 4; px <= cx + radius + 4; px++) {
            final got = color(px, py);
            if (!close(got, bytes(display)) && !close(got, background)) {
              partial++;
            }
          }
        }
        report.add('radius $radius edge $partial');
        // The pixels across the circle's right edge.
        final edgeRow = [
          for (var px = cx + radius - 3; px <= cx + radius + 3; px++)
            color(px, cy).$1,
        ];
        report.add('edge row $edgeRow');
        if (partial < 4 * radius) {
          mismatches.add('circle edge has only $partial partial pixels');
        }
        // Text upright in its box.
        final (tx, ty) = pixel(1.4, 0.9, 0);
        final half = (50 * ratio).round();
        var upper = 0, lower = 0;
        for (var py = ty - half; py < ty + half; py++) {
          for (var px = tx - half; px < tx + half; px++) {
            final got = color(px, py);
            if (got.$1 < 200 || got.$2 < 200) continue;
            if (py < ty) {
              upper++;
            } else {
              lower++;
            }
          }
        }
        report.add('text upper $upper lower $lower');
        if (upper + lower < 100 || lower <= upper) {
          mismatches.add('text $upper over $lower');
        }
      } else {
        check('scene rect', at(1.6, -0.9, 0), (91, 176, 255));
      }
    }
    debugPrint(
      'SMOKE canvas_world_kinds: ${report.join(', ')} '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // A cut out layer lying flat above the ground casts a shadow shaped by its
  // cutout: its opaque half shades the ground and its transparent half does
  // not, and none falls when it casts none. Runs alone with
  // SMOKE_ONLY=canvas_shadow.
  testWidgets('cut out world layers cast cutout shadows', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_shadow')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);
    final fontData = await rootBundle.load('assets/fonts/scene_text_test.ttf');
    final fonts = FontCollection()
      ..add(
        fontData.buffer.asUint8List(
          fontData.offsetInBytes,
          fontData.lengthInBytes,
        ),
      );

    // Opaque on the left, transparent on the right.
    final half =
        gpu_shim.gpuContext.createTexture(
          gpu_shim.StorageMode.hostVisible,
          2,
          1,
          format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
        )..overwrite(
          ByteData.sublistView(
            Uint8List.fromList([40, 170, 160, 255, 0, 0, 0, 0]),
          ),
        );
    final scene = Scene();
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(castsShadow: true, shadowMaxDistance: 20),
          vm.Vector3(0.6, -1, 0),
        ),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 4, depth: 4),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.78, 0.80, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    // Lying flat a unit up, facing the sky.
    final layer = CanvasLayer(
      space: CanvasSpace.world,
      sceneReferred: true,
      alphaMode: AlphaMode.mask,
    );
    scene.add(
      Node(
          localTransform: vm.Matrix4.translationValues(0, 1, 0)
            ..rotateX(-math.pi / 2),
        )
        ..addComponent(layer)
        ..add(
          Node2D()..addComponent(
            Sprite2D(
              half,
              size: vm.Vector2(1.0, 0.6),
              filter: CanvasFilter.nearest,
            ),
          ),
        )
        // A disc above x -1.2, z 1, whose shadow falls on x -0.6.
        ..add(
          Node2D(position: vm.Vector2(-1.2, -1.0))..addComponent(
            DrawList2DComponent(
              pixelsPerUnit: 100,
              onDraw: (list) => list.drawCircle(
                vm.Vector2.zero(),
                30,
                const Rgba.fromArgb32(0xFFE6963C),
              ),
            ),
          ),
        )
        // A square above x 0.2 to 1.0, z -1, clipped to its left half, so
        // only that half's shadow falls, on x 0.8 to 1.2.
        ..add(
          Node2D(position: vm.Vector2(0.6, 1.0))..addComponent(
            DrawList2DComponent(
              pixelsPerUnit: 100,
              onDraw: (list) => list
                ..save()
                ..clipRect(const Rect2D.fromLTWH(-40, -40, 40, 80))
                ..drawRect(
                  const Rect2D.fromLTWH(-40, -40, 80, 80),
                  const Rgba.fromArgb32(0xFFE6963C),
                )
                ..restore(),
            ),
          ),
        )
        // Text casts too, off to the side of what is measured.
        ..add(
          Node2D(position: vm.Vector2(-1.2, 1.2))..addComponent(
            Text2D(
              TextLayout(fonts, [
                StyledText(
                  'A',
                  const TextRunStyle(size: 60, color: 0xFFFFFFFF),
                ),
              ]),
              pixelsPerUnit: 100,
            ),
          ),
        ),
    );
    final camera = PerspectiveCamera(
      position: vm.Vector3(0, 4, 3),
      target: vm.Vector3.zero(),
    );

    Future<List<double>> lumas() async {
      final (rgba, width, height) = await _captureView(
        tester,
        scene,
        camera: camera,
      );
      final viewProjection = camera.getViewTransform(
        Size2D(width.toDouble(), height.toDouble()),
      );
      double luma(double x, double z) {
        final clip = viewProjection.transform(vm.Vector4(x, 0, z, 1));
        final px = ((clip.x / clip.w + 1) / 2 * width).floor();
        final py = ((1 - clip.y / clip.w) / 2 * height).floor();
        final o = (py * width + px) * 4;
        return 0.2126 * rgba.getUint8(o) +
            0.7152 * rgba.getUint8(o + 1) +
            0.0722 * rgba.getUint8(o + 2);
      }

      // The sun leans 0.6 a unit toward +x, so the opaque half's shadow
      // falls on x from 0.1 to 0.6 and the clear half's would from 0.6 to
      // 1.1; open ground far from both for reference, then the disc's
      // shadow and the clipped square's kept and clipped halves.
      return [
        luma(0.35, 0),
        luma(0.85, 0),
        luma(-1.3, 0.8),
        luma(-0.6, 1.0),
        luma(1.0, -1.0),
        luma(1.4, -1.0),
      ];
    }

    final casting = await lumas();
    layer.castsShadow = false;
    final notCasting = await lumas();
    final mismatches = <String>[];
    final [shaded, clear, open, disc, kept, clipped] = casting;
    // The environment's ambient light keeps a shadow fairly bright, so the
    // shaded ground is compared with the same spot when nothing casts.
    if (shaded > notCasting[0] - 12) {
      mismatches.add('no shadow ($shaded, ${notCasting[0]} without)');
    }
    if (clear < 0.9 * open) mismatches.add('clear half shades ($clear)');
    if (disc > notCasting[3] - 12) {
      mismatches.add('no disc shadow ($disc, ${notCasting[3]} without)');
    }
    if (kept > notCasting[4] - 12) {
      mismatches.add('no shadow from the clip ($kept, ${notCasting[4]})');
    }
    if (clipped < 0.9 * open) mismatches.add('clipped half shades ($clipped)');
    if (notCasting[0] < 0.9 * notCasting[2]) {
      mismatches.add('shadow without casting (${notCasting[0]})');
    }
    debugPrint(
      'SMOKE canvas_shadow: casting $casting not casting $notCasting '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // A translucent strip covering its square twice blends each sample once
  // in a blended world layer, scene- or display-referred, matching a rect
  // drawn once, while the same strip unguarded blends twice. Runs alone
  // with SMOKE_ONLY=canvas_overdraw.
  testWidgets('blended world layers blend self-overlapping runs once', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_overdraw')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    // The square from (-50, -50) to (50, 50), covered twice.
    final strip = Float64List.fromList([
      -50, -50, 50, -50, -50, 50, 50, 50, -50, -50, 50, -50, //
    ]);
    const tint = Color(0x80F0F0F0);
    Node2D drawn(double x, void Function(DrawList2D list) draw) =>
        Node2D(position: vm.Vector2(x, 0))
          ..addComponent(DrawList2DComponent(pixelsPerUnit: 100, onDraw: draw));
    final mismatches = <String>[];
    final report = <String>[];
    for (final sceneReferred in [true, false]) {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..toneMapping = ToneMappingMode.linear;
      scene.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(8, 4, 0.1)),
            UnlitMaterial()..setBaseColor(const Rgba.fromArgb32(0xFF305070)),
          ),
        )..position = vm.Vector3(0, 0, -1),
      );
      scene.add(
        Node()
          ..addComponent(
            CanvasLayer(space: CanvasSpace.world, sceneReferred: sceneReferred),
          )
          ..add(
            drawn(
              -1.5,
              (list) => list.drawRect(
                const Rect2D.fromLTWH(-50, -50, 100, 100),
                tint.toRgba(),
              ),
            ),
          )
          ..add(
            drawn(
              0,
              // ignore: invalid_use_of_internal_member
              (list) => list.drawTriangleStripComponents(
                strip,
                tint.r,
                tint.g,
                tint.b,
                tint.a,
                preventOverdraw: true,
              ),
            ),
          )
          ..add(
            drawn(
              1.5,
              // ignore: invalid_use_of_internal_member
              (list) => list.drawTriangleStripComponents(
                strip,
                tint.r,
                tint.g,
                tint.b,
                tint.a,
              ),
            ),
          ),
      );
      final camera = PerspectiveCamera(
        position: vm.Vector3(0, 0, 6),
        target: vm.Vector3.zero(),
      );
      final (rgba, width, height) = await _captureView(
        tester,
        scene,
        camera: camera,
      );
      final viewProjection = camera.getViewTransform(
        Size2D(width.toDouble(), height.toDouble()),
      );
      (int, int, int) at(double x, double y) {
        final clip = viewProjection.transform(vm.Vector4(x, y, 0, 1));
        final px = ((clip.x / clip.w + 1) / 2 * width).floor();
        final py = ((1 - clip.y / clip.w) / 2 * height).floor();
        final o = (py * width + px) * 4;
        return (rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2));
      }

      int differ((int, int, int) a, (int, int, int) b) => math.max(
        (a.$1 - b.$1).abs(),
        math.max((a.$2 - b.$2).abs(), (a.$3 - b.$3).abs()),
      );
      final once = at(-1.5, 0);
      final guarded = at(0, 0);
      final unguarded = at(1.5, 0);
      final mode = sceneReferred ? 'scene' : 'display';
      report.add('$mode once $once guarded $guarded unguarded $unguarded');
      if (differ(once, guarded) > 3) {
        mismatches.add('$mode guarded $guarded not $once');
      }
      if (differ(once, unguarded) < 10) {
        mismatches.add('$mode unguarded control $unguarded matches $once');
      }
    }
    debugPrint(
      'SMOKE canvas_overdraw: ${report.join(', ')} '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // A path filled in a world layer of a scene without antialiasing has hard
  // edges, and with smooth edges a ramp of partial coverage outside them.
  // Runs alone with SMOKE_ONLY=canvas_smooth_edges.
  testWidgets('drawPath smooths edges without multisampling', (tester) async {
    if (_onlyScenes.isNotEmpty &&
        !_onlyScenes.contains('canvas_smooth_edges')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    final disc = ui.Path()
      ..addOval(const ui.Rect.fromLTWH(-100, -100, 200, 200));
    Future<(int, double)> edge({
      required bool smooth,
      bool raster = false,
    }) async {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..toneMapping = ToneMappingMode.linear
        ..antiAliasingMode = AntiAliasingMode.none;
      scene.add(
        Node()
          ..addComponent(CanvasLayer(space: CanvasSpace.world))
          ..add(
            Node2D()..addComponent(
              DrawList2DComponent(
                pixelsPerUnit: 100,
                onDraw: (list) => list.drawPath(
                  disc,
                  const Rgba.fromArgb32(0xFFFFFFFF),
                  smoothEdges: smooth,
                  raster: raster,
                ),
              ),
            ),
          ),
      );
      final camera = PerspectiveCamera(
        position: vm.Vector3(0, 0, 6),
        target: vm.Vector3.zero(),
      );
      final (rgba, width, height) = await _captureView(
        tester,
        scene,
        camera: camera,
      );
      final viewProjection = camera.getViewTransform(
        Size2D(width.toDouble(), height.toDouble()),
      );
      // Partial pixels anywhere, and where the 50% level falls against the
      // true edge at the disc's right, in pixels.
      final clip = viewProjection.transform(vm.Vector4(0, 0, 0, 1));
      final cx = (clip.x / clip.w + 1) / 2 * width;
      final cy = (1 - clip.y / clip.w) / 2 * height;
      final rim = viewProjection.transform(vm.Vector4(1, 0, 0, 1));
      final edgeX = (rim.x / rim.w + 1) / 2 * width;
      var partial = 0;
      for (var i = 0; i < width * height; i++) {
        final v = rgba.getUint8(i * 4);
        if (v > 8 && v < 247) partial++;
      }
      var half = double.nan;
      final row = cy.floor();
      var last = 255;
      for (var x = (cx + (edgeX - cx) * 0.8).floor(); x < width; x++) {
        final v = rgba.getUint8((row * width + x) * 4);
        if (half.isNaN && v < 128 && last >= 128) {
          half = x - (128 - v) / math.max(last - v, 1) - edgeX + 0.5;
        }
        last = v;
      }
      return (partial, half);
    }

    final (hard, hardHalf) = await edge(smooth: false);
    final (soft, softHalf) = await edge(smooth: true);
    // The raster lane's exact area coverage, accumulated on the GPU.
    final (exact, exactHalf) = await edge(smooth: false, raster: true);
    debugPrint(
      'SMOKE canvas_smooth_edges: partial pixels hard $hard soft $soft '
      'raster $exact, half level from the edge hard $hardHalf soft '
      '$softHalf raster $exactHalf',
    );
    expect(exact, greaterThan(hard * 1.3));
    expect(exactHalf.abs(), lessThan(1.0));
    // A capture finer than the render (a Retina Mac) averages even hard
    // edges, so the ramp shows as many more partial pixels.
    expect(soft, greaterThan(hard * 1.3));
    expect(softHalf.abs(), lessThan(1.5));
  });

  // Paths drawn with smooth edges in an overlay without multisampling land
  // close to their exact area coverage (the raster lane's): fills keep
  // their area instead of growing by the ramp, strokes are smoothed too, and
  // a translucent stroke crossing itself blends each sample once. Runs
  // alone with SMOKE_ONLY=canvas_edge_coverage.
  testWidgets('smooth edges match exact coverage in an overlay', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty &&
        !_onlyScenes.contains('canvas_edge_coverage')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    const white = Rgba.fromArgb32(0xFFFFFFFF);
    // A disc, and a star with a hole in it (even-odd).
    final fills = CanvasPath();
    {
      // A circle of radius 40.5 as four cubics.
      const cx = -149.8, cy = -150.2, r = 40.5, k = 0.5522847498 * r;
      fills
        ..moveTo(cx + r, cy)
        ..cubicTo(cx + r, cy + k, cx + k, cy + r, cx, cy + r)
        ..cubicTo(cx - k, cy + r, cx - r, cy + k, cx - r, cy)
        ..cubicTo(cx - r, cy - k, cx - k, cy - r, cx, cy - r)
        ..cubicTo(cx + k, cy - r, cx + r, cy - k, cx + r, cy)
        ..close();
    }
    final star = CanvasPath(fillType: PathFillType2D.evenOdd);
    for (var i = 0; i < 10; i++) {
      final radius = i.isEven ? 62.0 : 26.0;
      final angle = i * math.pi / 5 + 0.2;
      final x = 20.4 + radius * math.cos(angle);
      final y = -148.6 + radius * math.sin(angle);
      i == 0 ? star.moveTo(x, y) : star.lineTo(x, y);
    }
    star
      ..close()
      ..moveTo(8, -160)
      ..lineTo(34, -156)
      ..lineTo(24, -134)
      ..close();
    // An open polyline with sharp and gentle turns, and a curve. It stays
    // under 250 units across, which is all the raster lane can hold at the
    // 4 texels a unit a dense screen asks for; past that the lane draws hard
    // edges and stops being a reference.
    final lines = CanvasPath()
      ..moveTo(-100.5, 40.25)
      ..lineTo(-60, 150)
      ..lineTo(-47, 35)
      ..lineTo(-10, 120)
      ..cubicTo(20, 190, 45, -10, 95, 110);
    // A loop that crosses itself.
    final loop = CanvasPath()
      ..moveTo(-60, 200)
      ..lineTo(60, 240)
      ..lineTo(60, 200)
      ..lineTo(-60, 240);

    // The capture's width, which a narrow screen makes less than its height.
    var captureWidth = 0;
    Future<Float64List> coverage(void Function(DrawList2D list) draw) async {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..toneMapping = ToneMappingMode.linear
        ..antiAliasingMode = AntiAliasingMode.none
        ..canvasMultisampling = false;
      scene.add(Node2D()..addComponent(Camera2D()));
      scene.add(
        Node2D()..addComponent(
          DrawList2DComponent(
            pixelsPerUnit: 100,
            onDraw: (list) {
              list.drawRect(
                const Rect2D.fromLTWH(-400, -400, 800, 800),
                const Rgba.fromArgb32(0xFF000000),
              );
              draw(list);
            },
          ),
        ),
      );
      final (rgba, width, height) = await _captureView(tester, scene);
      captureWidth = width;
      final out = Float64List(width * height);
      for (var i = 0; i < out.length; i++) {
        out[i] = rgba.getUint8(i * 4) / 255;
      }
      return out;
    }

    void shapes(DrawList2D list, {required bool smooth, bool raster = false}) {
      list
        ..drawCanvasPath(fills, white, smoothEdges: smooth, raster: raster)
        ..drawCanvasPath(star, white, smoothEdges: smooth, raster: raster)
        ..drawCanvasPath(
          lines,
          white,
          strokeWidth: 9,
          join: StrokeJoin2D.miter,
          cap: StrokeCap2D.round,
          smoothEdges: smooth,
          raster: raster,
        )
        ..drawCanvasPath(
          lines,
          white,
          strokeWidth: 1.5,
          join: StrokeJoin2D.round,
          smoothEdges: smooth,
          raster: raster,
        );
    }

    final hard = await coverage((list) => shapes(list, smooth: false));
    final soft = await coverage((list) => shapes(list, smooth: true));
    final exact = await coverage(
      (list) => shapes(list, smooth: false, raster: true),
    );
    double sum(Float64List a) => a.fold(0.0, (t, v) => t + v);
    double error(Float64List a) {
      var total = 0.0;
      for (var i = 0; i < a.length; i++) {
        total += (a[i] - exact[i]).abs();
      }
      return total;
    }

    var partial = 0, hardPartial = 0;
    for (var i = 0; i < soft.length; i++) {
      if (soft[i] > 0.03 && soft[i] < 0.97) partial++;
      if (hard[i] > 0.03 && hard[i] < 0.97) hardPartial++;
    }
    final area = sum(soft) / sum(exact);
    final hardError = error(hard), softError = error(soft);

    // The crossing of a half transparent stroke against a stretch of it
    // away from the crossing.
    final crossed = await coverage(
      (list) => list.drawCanvasPath(
        loop,
        const Rgba.fromArgb32(0x80FFFFFF),
        strokeWidth: 14,
        smoothEdges: true,
      ),
    );
    final captureHeight = crossed.length ~/ captureWidth;
    double at(double x, double y) =>
        crossed[(captureHeight ~/ 2 + y.floor()) * captureWidth +
            captureWidth ~/ 2 +
            x.floor()];
    // The loop's diagonals cross at (0, 220), in list pixels, y down.
    final crossing = at(0, 220), single = at(-30, 210);

    debugPrint(
      'SMOKE canvas_edge_coverage: partial pixels hard $hardPartial soft '
      '$partial, error against exact coverage hard '
      '${hardError.toStringAsFixed(1)} soft ${softError.toStringAsFixed(1)}, '
      'area ratio ${area.toStringAsFixed(4)}, crossing '
      '${crossing.toStringAsFixed(3)} single ${single.toStringAsFixed(3)}',
    );
    // A capture coarser than the render (a dense screen) resamples it, which
    // softens hard edges, so compare by ratio.
    expect(partial, greaterThan(hardPartial * 1.3));
    expect(softError, lessThan(hardError * 0.5));
    expect((area - 1).abs(), lessThan(0.02));
    expect(single, closeTo(0.5, 0.03));
    expect(crossing, closeTo(single, 0.02));
  });

  // A sliced warm-up reports its progress between slices and ends on a done
  // report with everything it found prepared. Runs alone with
  // SMOKE_ONLY=warm_up_progress, where the pipeline cache starts empty.
  testWidgets('a sliced warm-up reports its progress', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('warm_up_progress')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    final scene = Scene()
      ..directionalLight = DirectionalLight(
        direction: vm.Vector3(-0.4, -1.0, -0.6),
        castsShadow: true,
      );
    scene
      ..add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3.all(1)),
            PhysicallyBasedMaterial(),
          ),
        ),
      )
      ..add(
        Node(
          mesh: Mesh(CuboidGeometry(vm.Vector3.all(0.5)), UnlitMaterial()),
          localTransform: vm.Matrix4.translationValues(1.5, 0, 0),
        ),
      )
      // Feature sets of their own, so run alone their pipelines are new.
      ..add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3.all(0.5)),
            PhysicallyBasedMaterial(definition: _warmUpSheen),
          ),
          localTransform: vm.Matrix4.translationValues(-1.5, 0, 0),
        ),
      )
      ..add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3.all(0.5)),
            PhysicallyBasedMaterial(definition: _warmUpCoat),
          ),
          localTransform: vm.Matrix4.translationValues(0, 1.5, 0),
        ),
      );
    final views = [
      RenderView(
        camera: PerspectiveCamera(
          position: vm.Vector3(0, 2, 5),
          target: vm.Vector3.zero(),
        ),
      ),
    ];
    final events = <WarmUpProgress>[];
    final inDrawBefore = gpu_shim.pipelineBuildsInDraw;
    final offFrameBefore = gpu_shim.pipelineBuildsOffFrame;
    await scene.warmUp(
      views,
      sliceBudget: const Duration(milliseconds: 1),
      allShadingTiers: true,
      onProgress: events.add,
    );
    // ignore: avoid_print
    print('SMOKE warm_up_progress: ${events.join(' ')}');
    final inDrawWarm = gpu_shim.pipelineBuildsInDraw;
    // ignore: avoid_print
    print(
      'SMOKE warm_up_progress builds: '
      'offFrame=${gpu_shim.pipelineBuildsOffFrame - offFrameBefore} '
      'inDraw=${inDrawWarm - inDrawBefore}',
    );
    expect(events, isNotEmpty);
    expect(events.last.done, isTrue);
    expect(events.last.prepared, events.last.total);
    expect(events.last.fraction, 1.0);
    for (final event in events) {
      expect(event.prepared, lessThanOrEqualTo(event.total));
    }
    expect(events.where((event) => event.done), hasLength(1));
    // Run alone, the two materials' own pipelines at least are new, and a
    // report comes before they are ready. After other tests, whatever those
    // already built is not counted.
    if (_onlyScenes.isNotEmpty) {
      expect(events.last.total, greaterThanOrEqualTo(2));
      expect(
        events.any((event) => !event.done && event.prepared < event.total),
        isTrue,
        reason: 'no report came before the pipelines were ready',
      );
    }

    // The frames that show the scene then find every pipeline built. Only a
    // backend that counts builds inside a draw (WebGPU) can fail this.
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: SizedBox.expand(
            child: SceneView(scene, camera: views.first.camera),
          ),
        ),
      ),
    );
    for (var frame = 0; frame < 4; frame++) {
      await _pumpSettled(tester, scene, const Duration(milliseconds: 50));
    }
    // ignore: avoid_print
    print(
      'SMOKE warm_up_progress shown: '
      'inDraw=${gpu_shim.pipelineBuildsInDraw - inDrawWarm}',
    );
    expect(
      gpu_shim.pipelineBuildsInDraw,
      inDrawWarm,
      reason: 'a frame after the warm-up built a pipeline inside a draw',
    );
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();

    // Everything is built, so a second warm-up finds nothing to do.
    final again = <WarmUpProgress>[];
    await scene.warmUp(
      views,
      sliceBudget: const Duration(milliseconds: 1),
      allShadingTiers: true,
      onProgress: again.add,
    );
    // ignore: avoid_print
    print('SMOKE warm_up_progress again: ${again.join(' ')}');
    expect(again.last.done, isTrue);
    expect(again.last.total, 0);
    scene.dispose();
  });

  // A `.fmat` material made from a definition is usable at once and loads
  // in the background. Once loaded it must draw as one awaited from the same
  // definition does, with the value set on it while it was loading. Runs
  // alone with SMOKE_ONLY=deferred_fmat_material.
  testWidgets('a material made from a definition loads in the background', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty &&
        !_onlyScenes.contains('deferred_fmat_material')) {
      return;
    }
    final camera = PerspectiveCamera(
      position: vm.Vector3(2, 2, 4),
      target: vm.Vector3.zero(),
    );
    Scene sceneWith(FmatMaterial material) => Scene()
      ..directionalLight = DirectionalLight(
        direction: vm.Vector3(-0.4, -1.0, -0.6),
      )
      ..add(Node(mesh: Mesh(CuboidGeometry(vm.Vector3.all(1.5)), material)));
    int differing(ByteData a, ByteData b) {
      var count = 0;
      for (var i = 0; i < a.lengthInBytes; i += 4) {
        for (var c = 0; c < 4; c++) {
          if ((a.getUint8(i + c) - b.getUint8(i + c)).abs() > 2) {
            count++;
            break;
          }
        }
      }
      return count;
    }

    final tint = const Color(0xFFE03020).toRgba();
    final deferred = FmatMaterial(_glowStripes)
      ..parameters.setColor('tint', tint);
    final loadedWhenMade = deferred.isLoaded;
    final deferredScene = sceneWith(deferred);
    // The first frames find it still loading and hold.
    await _captureView(tester, deferredScene, camera: camera);
    await deferred.whenLoaded;
    final drawn = (await _captureView(
      tester,
      deferredScene,
      camera: camera,
    )).$1;

    final awaited = await FmatMaterial.load(_glowStripes);
    final awaitedScene = sceneWith(awaited);
    final untinted = (await _captureView(
      tester,
      awaitedScene,
      camera: camera,
    )).$1;
    awaited.parameters.setColor('tint', tint);
    final expected = (await _captureView(
      tester,
      awaitedScene,
      camera: camera,
    )).$1;

    final same = differing(drawn, expected);
    final tinted = differing(drawn, untinted);
    // ignore: avoid_print
    print(
      'SMOKE deferred_fmat_material: loadedWhenMade=$loadedWhenMade '
      'against awaited differing=$same, against untinted differing=$tinted',
    );
    expect(loadedWhenMade, isFalse);
    expect(deferred.isLoaded, isTrue);
    expect(deferred.parameters.getColor('tint').r, closeTo(tint.r, 0.01));
    expect(same, 0, reason: 'it drew unlike the awaited material');
    expect(
      tinted,
      greaterThan(kSmokeSize * kSmokeSize ~/ 100),
      reason: 'the tint set while it was loading did not apply',
    );
    deferredScene.dispose();
    awaitedScene.dispose();
  });

  // A 2D material's per-item values reach every kind of draw. The banded
  // material reads its band count and color from the item as well as from
  // its parameters, so set either way it must draw the same picture, and
  // with neither set it draws as no material does. Sprites that differ only
  // in their values each get their own. Runs alone with
  // SMOKE_ONLY=canvas_item_values.
  testWidgets('a 2D material reads its per-item values in every kind of '
      'draw', (tester) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_item_values')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    ({int differing, int max}) compare(ByteData a, ByteData b) {
      var differing = 0;
      var max = 0;
      for (var i = 0; i < a.lengthInBytes; i += 4) {
        var worst = 0;
        for (var c = 0; c < 4; c++) {
          final d = (a.getUint8(i + c) - b.getUint8(i + c)).abs();
          if (d > worst) worst = d;
        }
        if (worst > max) max = worst;
        if (worst > 2) differing++;
      }
      return (differing: differing, max: max);
    }

    const asset = 'assets/canvas_items.fmat';
    final color = vm.Vector4(1.0, 0.85, 0.2, 1.0);
    for (final content in CanvasProbeContent.values) {
      for (final world in [false, true]) {
        final where = '${content.name} ${world ? 'world' : 'overlay'}';
        // The bands from the material's parameters.
        final byParameter = await buildCanvasMaterialProbe(
          world: world,
          content: content,
          materialAsset: asset,
        );
        final plain = (await _captureView(
          tester,
          byParameter.scene,
          camera: byParameter.camera,
        )).$1;
        byParameter.material.parameters
          ..setFloat('bands', 4.0)
          ..setVec4('band_color', color);
        byParameter.setMaterial(byParameter.material);
        final expected = (await _captureView(
          tester,
          byParameter.scene,
          camera: byParameter.camera,
        )).$1;

        // The same bands from the item's values.
        final byItem = await buildCanvasMaterialProbe(
          world: world,
          content: content,
          materialAsset: asset,
        );
        byItem.setMaterial(byItem.material);
        final unset = (await _captureView(
          tester,
          byItem.scene,
          camera: byItem.camera,
        )).$1;
        byItem
          ..setInstanceAttribute('item_bands', 4.0)
          ..setInstanceAttribute('item_color', color);
        final drawn = (await _captureView(
          tester,
          byItem.scene,
          camera: byItem.camera,
        )).$1;

        final zeros = compare(plain, unset);
        final same = compare(expected, drawn);
        final banded = compare(plain, drawn);
        // ignore: avoid_print
        print(
          'SMOKE canvas_item_values $where: '
          'unset differing=${zeros.differing} max=${zeros.max}, '
          'against parameters differing=${same.differing} max=${same.max}, '
          'banded differing=${banded.differing}',
        );
        expect(
          zeros.max,
          lessThanOrEqualTo(2),
          reason: 'values never set did not read as zero ($where)',
        );
        expect(
          same.differing,
          lessThanOrEqualTo(kSmokeSize * kSmokeSize ~/ 4000),
          reason:
              'the item\'s values drew unlike the same values as '
              'parameters ($where)',
        );
        expect(
          banded.differing,
          greaterThan(kSmokeSize * kSmokeSize ~/ 400),
          reason: 'the item\'s values did not reach the shader ($where)',
        );
        byParameter.scene.dispose();
        byItem.scene.dispose();
      }
    }

    // Three sprites in one draw, each with its own band count, against
    // three materials with the count as a parameter.
    final batched = await buildCanvasItemBatchProbe(byItem: true);
    final separate = await buildCanvasItemBatchProbe(byItem: false);
    final each = compare(
      (await _captureView(tester, separate)).$1,
      (await _captureView(tester, batched)).$1,
    );
    // ignore: avoid_print
    print(
      'SMOKE canvas_item_values batch: '
      'differing=${each.differing} max=${each.max}',
    );
    expect(
      each.differing,
      lessThanOrEqualTo(kSmokeSize * kSmokeSize ~/ 4000),
      reason: 'sprites sharing a draw did not each get their own values',
    );
    batched.dispose();
    separate.dispose();
  });

  // A 2D material whose Canvas() leaves the color alone must draw its sprite
  // exactly as the plain quad shader does, which checks everything the
  // material path does around the author's code: the wider vertex stage, the
  // texel, the tint and the coverage. With its bands on it must not. Runs
  // alone with SMOKE_ONLY=canvas_material_probe.
  testWidgets(
    'a 2D material draws each kind of draw as the plain shader does',
    (tester) async {
      if (_onlyScenes.isNotEmpty &&
          !_onlyScenes.contains('canvas_material_probe')) {
        return;
      }
      await tester.pumpWidget(
        const MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
        ),
      );
      await tester.pump();
      ({int differing, int max}) compare(ByteData a, ByteData b) {
        var differing = 0;
        var max = 0;
        for (var i = 0; i < a.lengthInBytes; i += 4) {
          var worst = 0;
          for (var c = 0; c < 4; c++) {
            final d = (a.getUint8(i + c) - b.getUint8(i + c)).abs();
            if (d > worst) worst = d;
          }
          if (worst > max) max = worst;
          if (worst > 2) differing++;
        }
        return (differing: differing, max: max);
      }

      // Each kind of draw on the overlay, then on a cut out scene-referred
      // layer in the 3D world that also writes depth and casts a shadow.
      final bandedCounts = <String, int>{};
      for (final content in CanvasProbeContent.values) {
        for (final world in [false, true]) {
          final (
            :scene,
            :camera,
            :setMaterial,
            setInstanceAttribute: _,
            :material,
          ) = await buildCanvasMaterialProbe(
            world: world,
            content: content,
          );
          Future<ByteData> capture() async =>
              (await _captureView(tester, scene, camera: camera)).$1;

          final plain = await capture();
          // No bands, so Canvas() returns the color it was given.
          material.parameters.setFloat('bands', 0.0);
          setMaterial(material);
          final identity = await capture();
          material.parameters.setFloat('bands', 4.0);
          final banded = await capture();

          final same = compare(plain, identity);
          final changed = compare(plain, banded);
          final where = '${content.name} ${world ? 'world' : 'overlay'}';
          bandedCounts[where] = changed.differing;
          // ignore: avoid_print
          print(
            'SMOKE canvas_material_probe $where: '
            'identity differing=${same.differing} max=${same.max}, '
            'banded differing=${changed.differing}',
          );
          expect(
            same.max,
            lessThanOrEqualTo(2),
            reason:
                'the material changed a draw it should have left alone '
                '($where)',
          );
          expect(
            changed.differing,
            greaterThan(kSmokeSize * kSmokeSize ~/ 400),
            reason: 'the material\'s bands did not draw ($where)',
          );
        }
      }

      // A material built for quads alone paints a sprite and a path drawn
      // from the atlas, and leaves text and analytic shapes drawing as they
      // do with no material.
      final spritesOnly = await loadSpritesOnlyCanvasMaterial();
      for (final content in CanvasProbeContent.values) {
        for (final world in [false, true]) {
          final (
            :scene,
            :camera,
            :setMaterial,
            setInstanceAttribute: _,
            material: _,
          ) = await buildCanvasMaterialProbe(
            world: world,
            content: content,
          );
          final plain = (await _captureView(tester, scene, camera: camera)).$1;
          setMaterial(spritesOnly);
          final drawn = (await _captureView(tester, scene, camera: camera)).$1;
          final changed = compare(plain, drawn);
          final where = '${content.name} ${world ? 'world' : 'overlay'}';
          // ignore: avoid_print
          print(
            'SMOKE canvas_material_probe sprites only, $where: '
            'differing=${changed.differing} max=${changed.max}',
          );
          switch (content) {
            case CanvasProbeContent.sprite:
              expect(
                changed.differing,
                greaterThan(kSmokeSize * kSmokeSize ~/ 400),
                reason: 'the material did not paint the sprite ($where)',
              );
            case CanvasProbeContent.shapes:
              // Only the path, where the full material changed half of
              // every shape.
              expect(
                changed.differing,
                inExclusiveRange(0, bandedCounts[where]! ~/ 2),
                reason: 'the material painted more than the path ($where)',
              );
            case CanvasProbeContent.text:
              expect(
                changed.max,
                lessThanOrEqualTo(2),
                reason: 'a material with no text shaders changed text ($where)',
              );
          }
        }
      }
    },
  );

  // Debug drawing in the 2D world shows over the scene through the current
  // Camera2D while drawn each frame, then clears. Runs alone with
  // SMOKE_ONLY=debug_draw_2d.
  testWidgets('2D debug drawing shows while drawn, then clears', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('debug_draw_2d')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    const red = Color(0xFFE04030);
    const green = Color(0xFF30C050);
    const blue = Color(0xFF3060E0);
    final drawer = _DebugDrawer(() {
      DebugDraw2D.circle(
        vm.Vector2(-1, 0),
        0.4,
        color: red.toRgba(),
        filled: true,
      );
      DebugDraw2D.box(
        vm.Vector2(0.4, -0.6),
        vm.Vector2(1.6, 0.6),
        color: green.toRgba(),
      );
      DebugDraw2D.line(
        vm.Vector2(-1.5, 1.2),
        vm.Vector2(1.5, 1.2),
        color: blue.toRgba(),
      );
    });
    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    scene.add(
      Node2D()
        ..addComponent(Camera2D())
        ..addComponent(drawer),
    );

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(scene),
              ),
            ),
          ),
        ),
      ),
    );
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    Future<(ByteData, int, int)> capture() async {
      await _settleGpu();
      var paced = false;
      for (var i = 0; i < (isAndroid ? 2 : 10); i++) {
        paced = await _pumpSettled(
          tester,
          scene,
          const Duration(milliseconds: 50),
        );
      }
      await _capturableFrame(
        tester,
        scene,
        const Duration(milliseconds: 50),
        paced,
        null,
      );
      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      // At the device's pixels, where a hairline covers a whole one: a
      // capture any coarser can sample between them.
      final image = await boundary.toImage(
        pixelRatio: tester.view.devicePixelRatio,
      );
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final result = (rgba, image.width, image.height);
      image.dispose();
      return result;
    }

    // The nearest of the palette to the pixel at world (x, y), a hundred
    // logical pixels a unit about the center, y up.
    String at(ByteData rgba, int width, int height, double x, double y) {
      final unit = 100 * tester.view.devicePixelRatio;
      final px = (width / 2 + x * unit).floor();
      final py = (height / 2 - y * unit).floor();
      final o = (py * width + px) * 4;
      // The top left pixel, which nothing covers, for the background.
      final palette = {
        'clear': [for (var k = 0; k < 3; k++) rgba.getUint8(k).toDouble()],
        'red': [red.r * 255, red.g * 255, red.b * 255],
        'green': [green.r * 255, green.g * 255, green.b * 255],
        'blue': [blue.r * 255, blue.g * 255, blue.b * 255],
      };
      var best = '';
      var bestDistance = double.infinity;
      for (final MapEntry(:key, :value) in palette.entries) {
        var d = 0.0;
        for (var k = 0; k < 3; k++) {
          final e = rgba.getUint8(o + k) - value[k];
          d += e * e;
        }
        if (d < bestDistance) {
          best = key;
          bestDistance = d;
        }
      }
      return best;
    }

    // How far toward [color] from the background the pixels within two
    // logical ones of world (x, y) along an axis reach at most, from 0 to 1.
    double toward(
      ByteData rgba,
      int width,
      int height,
      double x,
      double y,
      Color color, {
      required bool alongX,
    }) {
      final background = [for (var k = 0; k < 3; k++) rgba.getUint8(k)];
      final target = [color.r * 255, color.g * 255, color.b * 255];
      var length = 0.0;
      for (var k = 0; k < 3; k++) {
        length += (target[k] - background[k]) * (target[k] - background[k]);
      }
      final unit = 100 * tester.view.devicePixelRatio;
      final reach = (2 * tester.view.devicePixelRatio).ceil();
      var best = 0.0;
      for (var d = -reach; d <= reach; d++) {
        final px = (width / 2 + x * unit).floor() + (alongX ? d : 0);
        final py = (height / 2 - y * unit).floor() + (alongX ? 0 : d);
        final o = (py * width + px) * 4;
        var along = 0.0;
        for (var k = 0; k < 3; k++) {
          along +=
              (rgba.getUint8(o + k) - background[k]) *
              (target[k] - background[k]);
        }
        best = math.max(best, along / length);
      }
      return best;
    }

    final (rgba, width, height) = await capture();
    final mismatches = <String>[];
    final disc = at(rgba, width, height, -1, 0);
    final inside = at(rgba, width, height, 1, 0);
    final edge = toward(rgba, width, height, 0.4, 0, green, alongX: true);
    final line = toward(rgba, width, height, 0, 1.2, blue, alongX: false);
    if (disc != 'red') mismatches.add('disc reads $disc');
    if (inside != 'clear') mismatches.add('box inside reads $inside');
    if (edge < 0.15) mismatches.add('no box edge ($edge)');
    if (line < 0.15) mismatches.add('no line ($line)');

    drawer.enabled = false;
    final (after, w2, h2) = await capture();
    final cleared = at(after, w2, h2, -1, 0);
    if (cleared != 'clear') mismatches.add('disc stays after ($cleared)');
    debugPrint(
      'SMOKE debug_draw_2d: disc $disc, box inside $inside, edge '
      '${edge.toStringAsFixed(2)}, line ${line.toStringAsFixed(2)}, after '
      '$cleared mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // A focal gradient path, a path clip, a translucent layer over shapes that
  // overlap, and a luminance mask, drawn by a DrawList2D in a screen layer.
  // Runs alone with SMOKE_ONLY=canvas_layers.
  testWidgets('2D paths take gradients, clips, layers and masks', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_layers')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    const white = Color(0xFFFFFFFF);
    const blue = Color(0xFF2050E0);
    const red = Color(0xFFE03020);
    const green = Color(0xFF20C040);
    CanvasPath rect(double l, double t, double r, double b) => CanvasPath()
      ..moveTo(l, t)
      ..lineTo(r, t)
      ..lineTo(r, b)
      ..lineTo(l, b)
      ..close();
    // A circle of four cubic quarters.
    CanvasPath circle(double cx, double cy, double r) {
      const k = 0.5522847498;
      return CanvasPath()
        ..moveTo(cx + r, cy)
        ..cubicTo(cx + r, cy + k * r, cx + k * r, cy + r, cx, cy + r)
        ..cubicTo(cx - k * r, cy + r, cx - r, cy + k * r, cx - r, cy)
        ..cubicTo(cx - r, cy - k * r, cx - k * r, cy - r, cx, cy - r)
        ..cubicTo(cx + k * r, cy - r, cx + r, cy - k * r, cx + r, cy)
        ..close();
    }

    final gradient = CanvasGradient.radial(vm.Vector2(-60, -60), 50, [
      white.toRgba(),
      blue.toRgba(),
    ], focal: vm.Vector2(-95, -95));
    void draw(DrawList2D list) {
      // Top left: the focal gradient.
      list.drawCanvasPath(
        rect(-110, -110, -10, -10),
        white.toRgba(),
        gradient: gradient,
      );
      // Top right: a red square clipped to a circle.
      list
        ..save()
        ..clipCanvasPath(circle(60, -60, 40))
        ..drawRect(const Rect2D.fromLTRB(10, -110, 110, -10), red.toRgba())
        ..restore();
      // Bottom left: overlapping green squares at half opacity as a group.
      list
        ..saveLayer(opacity: 0.5)
        ..drawRect(const Rect2D.fromLTRB(-110, 10, -40, 80), green.toRgba())
        ..drawRect(const Rect2D.fromLTRB(-80, 40, -10, 110), green.toRgba())
        ..restore();
      // Bottom right: blue masked by black on the left, white on the right.
      list
        ..saveLayer()
        ..drawRect(const Rect2D.fromLTRB(10, 10, 110, 110), blue.toRgba())
        ..saveLayer(blendMode: BlendMode2D.dstIn, alphaFromLuminance: true)
        ..drawRect(
          const Rect2D.fromLTRB(10, 10, 60, 110),
          const Rgba.fromArgb32(0xFF000000),
        )
        ..drawRect(const Rect2D.fromLTRB(60, 10, 110, 110), white.toRgba())
        ..restore()
        ..restore();
    }

    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    scene.add(
      Node2D()
        ..addComponent(Camera2D())
        ..add(
          Node2D()
            ..addComponent(CanvasLayer(followFactor: 0))
            ..add(Node2D()..addComponent(DrawList2DComponent(onDraw: draw))),
        ),
    );
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(scene),
              ),
            ),
          ),
        ),
      ),
    );
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    await _settleGpu();
    var paced = false;
    for (var i = 0; i < (isAndroid ? 2 : 10); i++) {
      paced = await _pumpSettled(
        tester,
        scene,
        const Duration(milliseconds: 50),
      );
    }
    await _capturableFrame(
      tester,
      scene,
      const Duration(milliseconds: 50),
      paced,
      null,
    );
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.0);
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final width = image.width, height = image.height;
    image.dispose();

    // The pixel at list point (x, y), logical pixels from the center.
    List<int> at(double x, double y) {
      final o =
          ((height / 2 + y).floor() * width + (width / 2 + x).floor()) * 4;
      return [for (var k = 0; k < 3; k++) rgba.getUint8(o + k)];
    }

    double distance(List<int> a, Color b) {
      var d = 0.0;
      for (var k = 0; k < 3; k++) {
        final e = a[k] - [b.r, b.g, b.b][k] * 255;
        d += e * e;
      }
      return math.sqrt(d);
    }

    final clear = [for (var k = 0; k < 3; k++) rgba.getUint8(k)];
    bool isClear(List<int> p) => [
      for (var k = 0; k < 3; k++) (p[k] - clear[k]).abs(),
    ].every((e) => e <= 8);
    final mismatches = <String>[];
    // Near the focal point the gradient starts white, by the far corner it
    // has reached blue.
    final nearFocal = at(-94, -94), farCorner = at(-14, -14);
    if (distance(nearFocal, white) > distance(nearFocal, blue)) {
      mismatches.add('focal point reads $nearFocal');
    }
    if (distance(farCorner, blue) > 40) {
      mismatches.add('far corner reads $farCorner');
    }
    final clipped = at(60, -60), cut = at(16, -104);
    if (distance(clipped, red) > 24) mismatches.add('clip inside $clipped');
    if (!isClear(cut)) mismatches.add('clip corner $cut');
    // One green square alone and both overlapping read the same.
    final single = at(-100, 20), overlap = at(-60, 60);
    final grouped = [
      for (var k = 0; k < 3; k++) (single[k] - overlap[k]).abs(),
    ].every((e) => e <= 6);
    if (!grouped) mismatches.add('group $single against overlap $overlap');
    if (isClear(single)) mismatches.add('group missing');
    final masked = at(35, 60), kept = at(85, 60);
    if (!isClear(masked)) mismatches.add('mask black side $masked');
    if (distance(kept, blue) > 24) mismatches.add('mask white side $kept');
    debugPrint(
      'SMOKE canvas_layers: focal $nearFocal, corner $farCorner, clip '
      '$clipped/$cut, group $single/$overlap, mask $masked/$kept '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // A superellipse whose corners differ fills a quadrant a shape, each
  // shading only its own pixels: no holes along the borders between them,
  // a sharp corner stays square, and a round one cuts its corner away.
  // Runs alone with SMOKE_ONLY=canvas_superellipse_quadrants.
  testWidgets('uneven superellipses fill every quadrant', (tester) async {
    if (_onlyScenes.isNotEmpty &&
        !_onlyScenes.contains('canvas_superellipse_quadrants')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    // Sharp at the top left, round elsewhere, centered on the origin.
    final uneven = ui.RSuperellipse.fromRectAndCorners(
      const ui.Rect.fromLTWH(-150, -90, 300, 180),
      topRight: const ui.Radius.circular(40),
      bottomRight: const ui.Radius.elliptical(90, 60),
      bottomLeft: const ui.Radius.circular(20),
    );
    final scene = Scene()
      ..environment = EnvironmentMap.empty()
      ..toneMapping = ToneMappingMode.linear;
    scene.add(
      Node()
        ..addComponent(CanvasLayer(space: CanvasSpace.world))
        ..add(
          Node2D()..addComponent(
            DrawList2DComponent(
              pixelsPerUnit: 100,
              onDraw: (list) => list.drawRSuperellipse(
                uneven.toRRect2D(),
                const Rgba.fromArgb32(0xFFFFFFFF),
              ),
            ),
          ),
        ),
    );
    final camera = PerspectiveCamera(
      position: vm.Vector3(0, 0, 6),
      target: vm.Vector3.zero(),
    );
    final (rgba, width, height) = await _captureView(
      tester,
      scene,
      camera: camera,
    );
    final viewProjection = camera.getViewTransform(
      Size2D(width.toDouble(), height.toDouble()),
    );
    // Local pixels (y down) to the capture's.
    (int, int) pixel(double x, double y) {
      final clip = viewProjection.transform(
        vm.Vector4(x / 100, -y / 100, 0, 1),
      );
      return (
        ((clip.x / clip.w + 1) / 2 * width).floor(),
        ((1 - clip.y / clip.w) / 2 * height).floor(),
      );
    }

    int luma(double x, double y) {
      final (px, py) = pixel(x, y);
      return rgba.getUint8((py * width + px) * 4);
    }

    final mismatches = <String>[];
    // Every pixel along the center row and column, inside the edges.
    var holes = 0;
    final (left, row) = pixel(-140, 0);
    final (right, _) = pixel(140, 0);
    for (var x = left; x <= right; x++) {
      if (rgba.getUint8((row * width + x) * 4) < 200) holes++;
    }
    final (column, top) = pixel(0, -80);
    final (_, bottom) = pixel(0, 80);
    for (var y = top; y <= bottom; y++) {
      if (rgba.getUint8((y * width + column) * 4) < 200) holes++;
    }
    if (holes > 0) mismatches.add('$holes holes along the center lines');
    final quadrants = [
      luma(80, 50),
      luma(80, -50),
      luma(-80, 50),
      luma(-80, -50),
    ];
    if (quadrants.any((v) => v < 200)) {
      mismatches.add('a quadrant unfilled $quadrants');
    }
    final sharp = luma(-146, -86);
    if (sharp < 200) mismatches.add('sharp corner cut ($sharp)');
    final round = luma(146, 86);
    if (round > 40) mismatches.add('round corner filled ($round)');
    debugPrint(
      'SMOKE canvas_superellipse_quadrants: holes $holes, quadrants '
      '$quadrants, sharp $sharp, round $round mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // Under TAA with object motion, a cut out sprite moving every frame draws
  // motion vectors, so its history follows it rather than trailing behind.
  // Runs alone with SMOKE_ONLY=canvas_motion.
  testWidgets('moving cut out world layers draw motion vectors', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('canvas_motion')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    // The trailing edge's ghost: pixels behind the sprite, along its path,
    // still part sprite. Fewer with motion vectors.
    // Also reads back the motion vectors under the sprite: the mask in
    // blue and the horizontal motion in red, from a render graph capture.
    (int, int)? velocity;
    (int, int)? shapeVelocity;
    final fontData = await rootBundle.load('assets/fonts/scene_text_test.ttf');
    final fonts = FontCollection()
      ..add(
        fontData.buffer.asUint8List(
          fontData.offsetInBytes,
          fontData.lengthInBytes,
        ),
      );
    Future<(int, (int, int, int))> ghost({required bool objectMotion}) async {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..toneMapping = ToneMappingMode.linear
        ..antiAliasingMode = AntiAliasingMode.taa;
      Scene.debugAllowRenderGraphCapture = objectMotion;
      scene.temporalAntiAliasing.objectMotion = objectMotion;
      // A dark backdrop the sprite moves across.
      scene.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(8, 8, 0.1)),
            UnlitMaterial()..setBaseColor(const Rgba.fromArgb32(0xFF202020)),
          ),
        )..position = vm.Vector3(0, 0, -1),
      );
      final mover = Node2D(position: vm.Vector2(-1.5, 0))
        ..addComponent(
          Sprite2D(_solidTexture(240, 200, 40), size: vm.Vector2(0.6, 0.6)),
        )
        ..addComponent(_Mover(vm.Vector2(0.05, 0)));
      // A disc and text moving the same way above and below it.
      final shapeMover = Node2D(position: vm.Vector2(-1.5, 1.2))
        ..addComponent(
          DrawList2DComponent(
            pixelsPerUnit: 100,
            onDraw: (list) => list.drawCircle(
              vm.Vector2.zero(),
              30,
              const Rgba.fromArgb32(0xFFF0C828),
            ),
          ),
        )
        ..addComponent(_Mover(vm.Vector2(0.05, 0)));
      final textMover = Node2D(position: vm.Vector2(-1.5, -1.2))
        ..addComponent(
          Text2D(
            TextLayout(fonts, [
              StyledText('A', const TextRunStyle(size: 60, color: 0xFFF0C828)),
            ]),
            pixelsPerUnit: 100,
          ),
        )
        ..addComponent(_Mover(vm.Vector2(0.05, 0)));
      scene.add(
        Node()
          ..addComponent(
            CanvasLayer(
              space: CanvasSpace.world,
              sceneReferred: true,
              alphaMode: AlphaMode.mask,
            ),
          )
          ..add(mover)
          ..add(shapeMover)
          ..add(textMover),
      );
      final camera = PerspectiveCamera(
        position: vm.Vector3(0, 0, 6),
        target: vm.Vector3.zero(),
      );
      // The second frame rendered: the first has no last frame to measure
      // motion from. Where the movers stood in it is kept to read it at.
      const request = RenderGraphCaptureRequest(
        fullResolution: true,
        onlyKeys: {'velocity'},
      );
      var capturedX = 0.0;
      final graph = objectMotion
          ? scene.captureRenderGraph(request: request).then((_) async {
              final result = await scene.captureRenderGraph(request: request);
              capturedX = mover.position2D.x;
              return result;
            })
          : null;
      final (rgba, width, height) = await _captureView(
        tester,
        scene,
        camera: camera,
      );
      final viewProjection = camera.getViewTransform(
        Size2D(width.toDouble(), height.toDouble()),
      );
      (int, int) pixel(double x, double y) {
        final clip = viewProjection.transform(vm.Vector4(x, y, 0, 1));
        return (
          ((clip.x / clip.w + 1) / 2 * width).floor(),
          ((1 - clip.y / clip.w) / 2 * height).floor(),
        );
      }

      if (graph != null) {
        final result = await graph;
        final texture = result.resources
            .firstWhere((r) => r.key == 'velocity' && r.snapshot != null)
            .snapshot!;
        final image = texture.asImage();
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        // The sprite's middle in the velocity texture's pixels, which may
        // be finer than logical ones.
        (int, int) read(double x, double y) {
          final (lx, ly) = pixel(x, y);
          final vx = lx * image.width ~/ width;
          final vy = ly * image.height ~/ height;
          final o = (vy * image.width + vx) * 4;
          return (bytes.getUint8(o), bytes.getUint8(o + 2));
        }

        velocity = read(capturedX, 0);
        shapeVelocity = read(capturedX, 1.2);
        image.dispose();
      }
      final x = mover.position2D.x;
      // From the trailing edge back half a unit, along the middle row.
      final (left, row) = pixel(x - 0.8, 0);
      final (right, _) = pixel(x - 0.32, 0);
      var trail = 0;
      for (var px = left; px < right; px++) {
        final o = (row * width + px) * 4;
        if (rgba.getUint8(o) > 48) trail++;
      }
      final (cx, cy) = pixel(x, 0);
      final o = (cy * width + cx) * 4;
      return (
        trail,
        (rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2)),
      );
    }

    final (withMotion, center) = await ghost(objectMotion: true);
    final (withoutMotion, _) = await ghost(objectMotion: false);
    debugPrint(
      'SMOKE canvas_motion: trail with motion vectors $withMotion, without '
      '$withoutMotion, center $center, velocity red and mask $velocity, '
      'shape $shapeVelocity',
    );
    expect(center.$1, greaterThan(200));
    // Masked, and moving right.
    expect(velocity?.$2, greaterThan(200));
    expect(velocity?.$1, greaterThan(0));
    expect(shapeVelocity?.$2, greaterThan(200));
    expect(shapeVelocity?.$1, greaterThan(0));
    expect(withMotion, lessThanOrEqualTo(withoutMotion));
  });

  testWidgets('pixel snapping moves 2D and 3D content in whole pixels', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('pixel_snap')) return;
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    // An 8 by 8 checker of two colors, far from the magenta clear color.
    final texels = Uint8List(8 * 8 * 4);
    for (var i = 0; i < 64; i++) {
      final odd = (i % 8 + i ~/ 8).isOdd;
      texels.setAll(i * 4, odd ? [230, 60, 40, 255] : [40, 60, 230, 255]);
    }
    final checker = gpu_shim.gpuContext.createTexture(
      gpu_shim.StorageMode.hostVisible,
      8,
      8,
      format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
    )..overwrite(ByteData.sublistView(texels));

    // One target pixel a logical pixel, so the capture is the target itself,
    // and 38.4 of them a unit, so tile edges land between pixels.
    final ratio = tester.view.devicePixelRatio;
    const step = 0.3 / 38.4;
    Future<List<(ByteData, int, int)>> frames({required bool snap}) async {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..toneMapping = ToneMappingMode.linear
        ..renderScale = 1 / ratio;
      final cameraNode = Node2D(position: vm.Vector2(0.013, -0.021))
        ..addComponent(Camera2D(pixelsPerUnit: 16, zoom: 2.4, pixelSnap: snap));
      scene.add(cameraNode);
      // Three solid tiles 19.2 pixels wide in a row, sharing edges.
      for (var i = 0; i < 3; i++) {
        scene.add(
          Node2D(position: vm.Vector2(-0.9 + 0.5 * i, 0.6))..addComponent(
            Sprite2D(
              _solidTexture(i.isEven ? 230 : 40, 60, i.isEven ? 40 : 230),
              size: vm.Vector2(0.5, 0.5),
              filter: CanvasFilter.nearest,
            ),
          ),
        );
      }
      // Pixel art at 3 pixels a texel, placed off the pixel grid. A whole
      // number of pixels a texel keeps every pixel center off a texel edge,
      // where rounding noise would pick the texel.
      scene.add(
        Node2D(position: vm.Vector2(-0.7, -0.4))..addComponent(
          Sprite2D(
            checker,
            size: vm.Vector2(0.625, 0.625),
            filter: CanvasFilter.nearest,
          ),
        ),
      );
      // And an unlit box.
      scene.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(0.9, 0.7, 0.1)),
            UnlitMaterial()..setBaseColor(const Rgba.fromArgb32(0xFF30C050)),
          ),
        )..position = vm.Vector3(0.6, -0.5, 0),
      );
      final out = <(ByteData, int, int)>[];
      // The camera moves 0.3 of a pixel right and up each frame.
      for (var k = 0; k < 7; k++) {
        cameraNode.position2D = vm.Vector2(0.013 + k * step, -0.021 + k * step);
        out.add(await _captureView(tester, scene));
      }
      return out;
    }

    // How many pixels of [frame] differ from [reference] moved by the best
    // whole-pixel shift, in the interior, with that shift and the misfits'
    // bounds.
    (int, int, int, List<int>) bestShift(
      ByteData reference,
      ByteData frame,
      int width,
      int height,
    ) {
      var best = (width * height, 0, 0, <int>[]);
      for (var dy = -3; dy <= 3; dy++) {
        for (var dx = -3; dx <= 3; dx++) {
          var count = 0;
          var bounds = [width, height, -1, -1];
          for (var y = 8; y < height - 8 && count < best.$1; y++) {
            for (var x = 8; x < width - 8; x++) {
              final a = (y * width + x) * 4;
              final b = ((y + dy) * width + x + dx) * 4;
              for (var c = 0; c < 3; c++) {
                if ((frame.getUint8(a + c) - reference.getUint8(b + c)).abs() >
                    24) {
                  count++;
                  bounds = [
                    math.min(bounds[0], x),
                    math.min(bounds[1], y),
                    math.max(bounds[2], x),
                    math.max(bounds[3], y),
                  ];
                  break;
                }
              }
            }
          }
          if (count < best.$1) best = (count, dx, dy, bounds);
        }
      }
      return best;
    }

    List<(int, int, int, List<int>)> shifts(
      List<(ByteData, int, int)> captured,
    ) => [
      for (final (rgba, width, height) in captured.skip(1))
        bestShift(captured.first.$1, rgba, width, height),
    ];

    final snapped = await frames(snap: true);
    final snappedShifts = shifts(snapped);
    final snappedMisfits = [for (final s in snappedShifts) s.$1];
    final free = [for (final s in shifts(await frames(snap: false))) s.$1];

    // Along the tiles' middle row, nothing of the clear color shows between
    // the first tile's left edge and the last tile's right edge.
    final (rgba, width, height) = snapped.first;
    var tiles = 0;
    var gaps = 0;
    final row = height ~/ 2 - 24;
    var inside = false;
    var lastTile = -1;
    var firstTile = -1;
    for (var x = 0; x < width; x++) {
      final o = (row * width + x) * 4;
      final r = rgba.getUint8(o), g = rgba.getUint8(o + 1);
      final b = rgba.getUint8(o + 2);
      final tile = g < 90 && (r > 200 || b > 200) && !(r > 200 && b > 200);
      if (tile) {
        if (firstTile < 0) firstTile = x;
        lastTile = x;
        tiles++;
      }
      inside = firstTile >= 0;
    }
    if (inside) {
      for (var x = firstTile; x <= lastTile; x++) {
        final o = (row * width + x) * 4;
        if (rgba.getUint8(o) > 200 &&
            rgba.getUint8(o + 1) < 40 &&
            rgba.getUint8(o + 2) > 200) {
          gaps++;
        }
      }
    }
    debugPrint(
      'SMOKE pixel_snap: snapped $snappedShifts, unsnapped $free, '
      'tile row $tiles pixels from $firstTile to $lastTile, gaps $gaps',
    );
    expect(snappedMisfits.every((count) => count == 0), isTrue);
    // The check can tell: without snapping some frame is no whole-pixel move.
    expect(free.any((count) => count > 0), isTrue);
    expect(tiles, greaterThan(50));
    expect(gaps, 0);
  });

  // A region uploaded into an atlas texture from a GPU buffer lands where
  // it was aimed, as atlases updated at runtime need. Runs alone with
  // SMOKE_ONLY=region_upload.
  testWidgets('a buffer copied into a texture region lands in place', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('region_upload')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    const red = [220, 40, 40, 255];
    const green = [40, 200, 60, 255];
    final atlas =
        gpu_shim.gpuContext.createTexture(
          gpu_shim.StorageMode.hostVisible,
          4,
          4,
          format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
        )..overwrite(
          ByteData.sublistView(
            Uint8List.fromList([for (var i = 0; i < 16; i++) ...red]),
          ),
        );
    // Two texels of padding, then a 2 by 2 green block.
    final bytes = Uint8List.fromList([
      0, 0, 0, 0, 0, 0, 0, 0, //
      for (var i = 0; i < 4; i++) ...green,
    ]);
    final buffer = gpu_shim.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(bytes),
    );
    final commands = gpu_shim.gpuContext.createCommandBuffer();
    commands.copyBufferToTexture(
      gpu_shim.BufferView(buffer, offsetInBytes: 8, lengthInBytes: 16),
      gpu_shim.TextureRegion(atlas, x: 1, y: 2, width: 2, height: 2),
    );
    commands.submit();

    final scene = Scene();
    scene.add(
      Node2D()..addComponent(
        Sprite2D(
          atlas,
          size: vm.Vector2(1.6, 1.6),
          filter: CanvasFilter.nearest,
        ),
      ),
    );
    final (rgba, width, height) = await _captureView(tester, scene);
    // Texel (x, y), top-left origin, at 0.4 units a texel.
    List<int> texel(int x, int y) {
      final px = (width / 2 + (-0.6 + 0.4 * x) * 100).floor();
      final py = (height / 2 - (0.6 - 0.4 * y) * 100).floor();
      final o = (py * width + px) * 4;
      return [rgba.getUint8(o), rgba.getUint8(o + 1), rgba.getUint8(o + 2)];
    }

    final mismatches = <String>[];
    final report = <String>[];
    for (var y = 0; y < 4; y++) {
      for (var x = 0; x < 4; x++) {
        final inBlock = x >= 1 && x <= 2 && y >= 2;
        final want = inBlock ? green : red;
        final got = texel(x, y);
        report.add('$got');
        for (var c = 0; c < 3; c++) {
          if ((got[c] - want[c]).abs() > 4) {
            mismatches.add('texel ($x, $y) $got');
            break;
          }
        }
      }
    }
    debugPrint(
      'SMOKE region_upload: ${report.join(' ')} '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  // A snapped camera over a target four times coarser than the screen moves
  // in four-pixel steps unless it scrolls by the sub-pixel remainder. Runs
  // alone with SMOKE_ONLY=subpixel_scroll.
  testWidgets('a subpixel-scrolling camera moves smoothly on screen', (
    tester,
  ) async {
    if (_onlyScenes.isNotEmpty && !_onlyScenes.contains('subpixel_scroll')) {
      return;
    }
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(canvas: true);

    // A 16 by 16 checker of 2 by 2 texel squares, so edges are everywhere.
    final texels = Uint8List(16 * 16 * 4);
    for (var i = 0; i < 256; i++) {
      final odd = (i % 16 ~/ 2 + i ~/ 32).isOdd;
      texels.setAll(i * 4, odd ? [230, 200, 40, 255] : [40, 60, 230, 255]);
    }
    final checker = gpu_shim.gpuContext.createTexture(
      gpu_shim.StorageMode.hostVisible,
      16,
      16,
      format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
    )..overwrite(ByteData.sublistView(texels));

    // Four logical pixels a target pixel and 16 a unit, with the checker at
    // one texel a unit, so a texel is four target pixels. The camera moves
    // 0.3 of a target pixel a frame.
    final ratio = tester.view.devicePixelRatio;
    const step = 0.3 / 4;
    // Narrow enough for any phone, and a whole number of target pixels. A
    // target's size rounds up, so across a view that is not, its pixels are
    // under four logical pixels wide and their edges land unevenly.
    const viewSize = 320;
    Future<List<(ByteData, int, int)>> frames({required bool smooth}) async {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..toneMapping = ToneMappingMode.linear
        ..renderScale = 1 / (4 * ratio)
        ..filterQuality = SamplingQuality.none;
      final cameraNode = Node2D(position: vm.Vector2(0.02, -0.03))
        ..addComponent(
          Camera2D(pixelsPerUnit: 16, pixelSnap: true, subpixelScroll: smooth),
        );
      scene.add(cameraNode);
      scene.add(
        Node2D()..addComponent(
          Sprite2D(
            checker,
            size: vm.Vector2(16, 16),
            filter: CanvasFilter.nearest,
          ),
        ),
      );
      final out = <(ByteData, int, int)>[];
      for (var k = 0; k < 7; k++) {
        cameraNode.position2D = vm.Vector2(0.02 + k * step, -0.03 + k * step);
        out.add(await _captureView(tester, scene, size: viewSize));
      }
      return out;
    }

    // The whole-pixel shift that best matches [frame] to [reference] in the
    // interior, searched outward from [expected], and how many pixels still
    // differ under it.
    (int, int, int) bestShift(
      ByteData reference,
      ByteData frame,
      int w,
      int h,
      double expected,
    ) {
      double distance((int, int) c) =>
          (c.$1 - expected).abs() + (c.$2 + expected).abs();
      final candidates = [
        for (var dy = -12; dy <= 12; dy++)
          for (var dx = -12; dx <= 12; dx++) (dx, dy),
      ]..sort((p, q) => distance(p).compareTo(distance(q)));
      var best = (w * h, 0, 0);
      for (final (dx, dy) in candidates) {
        var count = 0;
        for (var y = 24; y < h - 24 && count < best.$1; y++) {
          for (var x = 24; x < w - 24; x++) {
            final a = (y * w + x) * 4;
            final b = ((y + dy) * w + x + dx) * 4;
            if ((frame.getUint8(a) - reference.getUint8(b)).abs() > 24 ||
                (frame.getUint8(a + 2) - reference.getUint8(b + 2)).abs() >
                    24) {
              count++;
            }
          }
        }
        if (count < best.$1) best = (count, dx, dy);
        if (best.$1 == 0) break;
      }
      return best;
    }

    List<(int, int, int)> shifts(List<(ByteData, int, int)> captured) => [
      for (var k = 1; k < captured.length; k++)
        bestShift(
          captured.first.$1,
          captured[k].$1,
          captured[k].$2,
          captured[k].$3,
          1.2 * k,
        ),
    ];

    final smooth = shifts(await frames(smooth: true));
    final stepped = shifts(await frames(smooth: false));
    final mismatches = <String>[];
    // The capture draws the target again at a ratio of 1, so the motion is
    // whole capture pixels whatever the device's ratio.
    const budget = 40;
    for (var k = 1; k < 7; k++) {
      // Content moves left and down by the camera's motion: 1.2 logical
      // pixels a frame smoothly, whole target pixels (4) when stepped.
      final want = 1.2 * k;
      final (misfits, dx, dy) = smooth[k - 1];
      if ((dx - want).abs() > 1 || (-dy - want).abs() > 1 || misfits > budget) {
        mismatches.add('smooth frame $k moved ($dx, $dy), $misfits misfits');
      }
      final (_, sx, sy) = stepped[k - 1];
      if (sx % 4 != 0 || sy % 4 != 0) {
        mismatches.add('stepped frame $k moved ($sx, $sy), not whole pixels');
      }
    }
    debugPrint(
      'SMOKE subpixel_scroll: smooth $smooth, stepped $stepped '
      'mismatches=${mismatches.length}',
    );
    expect(mismatches, isEmpty, reason: mismatches.join('; '));
  });

  testWidgets('an unlit Color reaches the screen as its widget value', (
    tester,
  ) async {
    // setBaseColor decodes sRGB to the linear factor. It must come back out
    // byte-exact wherever the display transform is identity, that is under
    // linear tone mapping, and on a display-referred surface (which encodes
    // the linear tint) under any curve.
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(backgroundColor: kSmokeClear, body: SizedBox.expand()),
      ),
    );
    await tester.pump();
    await Scene.preload(smaa: true);

    final material = UnlitMaterial()..alphaMode = AlphaMode.opaque;
    final scene = Scene()..environment = EnvironmentMap.empty();
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(4, 4, 0.01)), material)),
    );

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          backgroundColor: kSmokeClear,
          body: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: kSmokeSize.toDouble(),
                height: kSmokeSize.toDouble(),
                child: SceneView(
                  scene,
                  camera: PerspectiveCamera(position: vm.Vector3(0, 0, 3)),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final frames = isAndroid ? 2 : 10;
    Future<(int, int, int)> render() async {
      await _settleGpu();
      var paced = false;
      for (var i = 0; i < frames; i++) {
        paced = await _pumpSettled(
          tester,
          scene,
          const Duration(milliseconds: 50),
        );
      }
      await _capturableFrame(
        tester,
        scene,
        const Duration(milliseconds: 50),
        paced,
        null,
      );
      final boundary =
          boundaryKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final o = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
      final pixel = (
        rgba.getUint8(o),
        rgba.getUint8(o + 1),
        rgba.getUint8(o + 2),
      );
      image.dispose();
      return pixel;
    }

    const colors = [Color(0xFFFFFFFF), Color(0xFFC08040), Color(0xFF1B4080)];
    final cases = <(String, bool, ToneMappingMode)>[
      ('scene-referred linear', false, ToneMappingMode.linear),
      ('display-referred pbrNeutral', true, ToneMappingMode.pbrNeutral),
    ];
    final mismatches = <String>[];
    for (final (label, displayReferred, mode) in cases) {
      material.displayReferred = displayReferred;
      scene.toneMapping = mode;
      final row = <String>[];
      for (final color in colors) {
        material.setBaseColor(color.toRgba());
        final out = await render();
        final expected = (
          (color.r * 255).round(),
          (color.g * 255).round(),
          (color.b * 255).round(),
        );
        row.add('$expected->$out');
        // One step of slack for the shader's sRGB encode.
        if ((out.$1 - expected.$1).abs() > 1 ||
            (out.$2 - expected.$2).abs() > 1 ||
            (out.$3 - expected.$3).abs() > 1) {
          mismatches.add('$label $expected gave $out');
        }
      }
      debugPrint('SMOKE unlit_color $label: ${row.join('  ')}');
    }
    expect(
      mismatches,
      isEmpty,
      reason: 'a Color set with setBaseColor must reach the screen unchanged',
    );
  });

  tearDownAll(() {
    binding.reportData = <String, dynamic>{...captures};
  });
}

({
  bool cornersClear,
  double centerNonClearFraction,
  double foregroundMeanLuma,
  int distinctColors,
})
_frameStats(ByteData rgba, int w, int h) {
  final bytes = rgba.buffer.asUint8List();
  int idx(int x, int y) => (y * w + x) * 4;
  bool isClear(int i) {
    final r = bytes[i], g = bytes[i + 1], b = bytes[i + 2];
    return (r - 0xFF).abs() < 24 && g < 24 && (b - 0xFF).abs() < 24;
  }

  final corners = <int>[
    idx(8, 8),
    idx(w - 9, 8),
    idx(8, h - 9),
    idx(w - 9, h - 9),
  ];
  final cornersClear = corners.every(isClear);

  final x0 = w ~/ 4, x1 = 3 * w ~/ 4, y0 = h ~/ 4, y1 = 3 * h ~/ 4;
  var centerTotal = 0, centerNonClear = 0, fgCount = 0;
  var fgLumaSum = 0.0;
  final colors = <int>{};
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = idx(x, y);
      final r = bytes[i], g = bytes[i + 1], b = bytes[i + 2], a = bytes[i + 3];
      colors.add((r << 24) | (g << 16) | (b << 8) | a);
      final clear = isClear(i);
      if (x >= x0 && x < x1 && y >= y0 && y < y1) {
        centerTotal++;
        if (!clear) centerNonClear++;
      }
      if (!clear) {
        fgLumaSum += 0.299 * r + 0.587 * g + 0.114 * b;
        fgCount++;
      }
    }
  }
  return (
    cornersClear: cornersClear,
    centerNonClearFraction: centerTotal == 0
        ? 0.0
        : centerNonClear / centerTotal,
    foregroundMeanLuma: fgCount == 0 ? 0.0 : fgLumaSum / fgCount,
    distinctColors: colors.length,
  );
}

/// Pixels clearly bluer than red (see `SmokeScene.maxHueOutliers`).
int _hueOutliers(ByteData rgba) {
  final bytes = rgba.buffer.asUint8List();
  var count = 0;
  for (var i = 0; i + 3 < bytes.length; i += 4) {
    if (bytes[i + 2] > bytes[i] + 24) count++;
  }
  return count;
}

/// A 1 by 1 texture of one opaque color.
gpu_shim.Texture _solidTexture(int r, int g, int b) =>
    gpu_shim.gpuContext.createTexture(
      gpu_shim.StorageMode.hostVisible,
      1,
      1,
      format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
    )..overwrite(ByteData.sublistView(Uint8List.fromList([r, g, b, 255])));

/// Renders [scene] in a view [size] logical pixels square (narrower on a
/// screen that is) through [camera], or the scene's own camera when null,
/// and reads it back at [pixelRatio] pixels a logical pixel.
///
/// The view renders at the device's ratio whatever [pixelRatio] is. A capture
/// at 1 resamples that frame, which on a dense display hides detail a device
/// pixel wide, so a check of such detail passes the device's ratio.
Future<(ByteData, int, int)> _captureView(
  WidgetTester tester,
  Scene scene, {
  Camera? camera,
  int size = kSmokeSize,
  double pixelRatio = 1.0,
}) async {
  final boundaryKey = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: kSmokeClear,
        body: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: SizedBox(
              width: size.toDouble(),
              height: size.toDouble(),
              child: SceneView(scene, camera: camera),
            ),
          ),
        ),
      ),
    ),
  );
  await _settleGpu();
  final isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  var paced = false;
  for (var i = 0; i < (isAndroid ? 2 : 10); i++) {
    paced = await _pumpSettled(tester, scene, const Duration(milliseconds: 50));
  }
  await _capturableFrame(
    tester,
    scene,
    const Duration(milliseconds: 50),
    paced,
    null,
  );
  final boundary =
      boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: pixelRatio);
  try {
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return (rgba, image.width, image.height);
  } finally {
    image.dispose();
  }
}

Future<Uint8List> _rgbaBytes(ui.Image image) async {
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

// TODO(gles-readback): use _rgbaBytes once the Flutter floor carries
// flutter/flutter#195927.
/// [_rgbaBytes] of [source] drawn into a picture first, so the pixels are
/// read on the raster thread. On GLES before flutter/flutter#195927, reading
/// a GPU texture's image directly happens on the IO thread, which can miss the
/// raster thread's latest draws into it.
Future<Uint8List> _rasterRgbaBytes(ui.Image source) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(
    recorder,
  ).drawImage(source, ui.Offset.zero, ui.Paint()..blendMode = ui.BlendMode.src);
  final image = await recorder.endRecording().toImage(
    source.width,
    source.height,
  );
  try {
    return await _rgbaBytes(image);
  } finally {
    image.dispose();
  }
}

/// Mean absolute channel difference between two RGBA buffers, in 0..255.
double _meanAbsDiff(Uint8List a, Uint8List b) {
  expect(a.length, b.length, reason: 'pixel buffers differ in size');
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}

/// [rgba], display-encoded and premultiplied, as premultiplied linear light.
Uint8List _linearized(Uint8List rgba) {
  double decode(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  final out = Uint8List(rgba.length);
  for (var i = 0; i < rgba.length; i += 4) {
    final alpha = rgba[i + 3] / 255.0;
    out[i + 3] = rgba[i + 3];
    if (alpha == 0.0) continue;
    for (var c = 0; c < 3; c++) {
      final straight = rgba[i + c] / 255.0 / alpha;
      out[i + c] = (decode(straight) * alpha * 255.0).round().clamp(0, 255);
    }
  }
  return out;
}

/// [rgba], premultiplied, over the opaque [background].
Uint8List _over(Uint8List rgba, Color background) {
  final under = [
    background.r * background.a,
    background.g * background.a,
    background.b * background.a,
    background.a,
  ];
  final out = Uint8List(rgba.length);
  for (var i = 0; i < rgba.length; i += 4) {
    final clear = 1.0 - rgba[i + 3] / 255.0;
    for (var c = 0; c < 4; c++) {
      out[i + c] = (rgba[i + c] + under[c] * clear * 255.0).round().clamp(
        0,
        255,
      );
    }
  }
  return out;
}

/// Mean absolute channel difference between [a] and [b] over the pixels
/// [mask] covers, in 0..255.
double _coveredDiff(Uint8List a, Uint8List b, Uint8List mask) {
  expect(a.length, b.length, reason: 'pixel buffers differ in size');
  expect(a.length, mask.length, reason: 'the mask differs in size');
  var sum = 0;
  var covered = 0;
  for (var i = 0; i < a.length; i += 4) {
    if (mask[i + 3] == 0) continue;
    covered++;
    for (var c = 0; c < 4; c++) {
      sum += (a[i + c] - b[i + c]).abs();
    }
  }
  return covered == 0 ? double.infinity : sum / (covered * 4);
}

/// The columns [x0, x0 + count) of a [width] by [height] RGBA buffer.
Uint8List _columns(Uint8List rgba, int width, int height, int x0, int count) {
  final out = Uint8List(count * height * 4);
  for (var y = 0; y < height; y++) {
    out.setRange(
      y * count * 4,
      (y + 1) * count * 4,
      rgba,
      (y * width + x0) * 4,
    );
  }
  return out;
}

/// The fraction of pixels with any coverage.
double _coverage(Uint8List rgba) {
  var covered = 0;
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] != 0) covered++;
  }
  return covered / (rgba.length ~/ 4);
}

/// The color pass's counters for the frame [scene] last rendered, or null
/// when no frame has rendered or none of its passes is the color pass.
RenderCounters? _colorPassCounters(Scene scene) {
  final views = scene.renderStats.latest?.views;
  if (views == null || views.isEmpty) return null;
  for (final pass in views.first.passes) {
    if (pass.name == 'ScenePass') return pass.counters;
  }
  return null;
}

/// Waits for the GPU to finish the frame the last pump submitted, so the next
/// pump renders instead of re-presenting under `Scene.maxGpuFramesInFlight`
/// and the capture is the frame the last pump drew. Bounded, since the
/// immediate-execution web shim never holds work.
Future<void> _settleGpu() async {
  final start = DateTime.now();
  final deadline = start.add(const Duration(seconds: 10));
  while (rendererSubmissions.framesInFlight > 0 &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  final waited = DateTime.now().difference(start).inMilliseconds;
  if (waited > _settleMaxMs) _settleMaxMs = waited;
  if (rendererSubmissions.framesInFlight > 0) _settleTimeouts++;
  await Future<void>.delayed(const Duration(milliseconds: 50));
}

/// Pumps one frame and lets its GPU work finish. Returns whether the frame
/// was paced (re-presented) rather than rendered.
Future<bool> _pumpSettled(
  WidgetTester tester,
  Scene scene,
  Duration step, {
  void Function()? markNeedsPaint,
}) async {
  markNeedsPaint?.call();
  final pacedBefore = scene.pacedFrameCount;
  await tester.pump(step);
  await _settleGpu();
  return scene.pacedFrameCount != pacedBefore;
}

/// Makes sure the frame on screen is a rendered one. The Android emulator's
/// Vulkan host signals some fences only when the next frame presents, so a
/// pump right after such a frame is paced no matter how long the wait; pump
/// again until one renders, bounded.
/// Pumps until no environment is still filling its radiance.
///
/// A scene refines its radiance a roughness band per frame so one oversized
/// prefilter cannot stall the display, which leaves an environment an
/// approximation for its first few frames. These captures settle a single
/// frame on Android (the emulator watchdog terminates sustained software
/// rendering), so without this they would photograph the approximation there
/// and the converged image everywhere else, then compare the two against one
/// baseline.
///
/// Pumping is what the fill paces against, so this drives it rather than
/// waiting on it. Forcing the prefilter into one submission instead puts back
/// exactly the stall the pacing exists to avoid, which on the software Vulkan
/// emulator is enough to time the device out.
Future<void> _drainRadianceFills(
  WidgetTester tester,
  Scene scene,
  Duration settleStep,
  RenderRepaintBoundary boundary,
) async {
  // One pump per band, plus slack for an environment built during the drain.
  const maxPumps = kPrefilterBandCount * 2;
  for (var i = 0; i < maxPumps && radiancePrefilterPending; i++) {
    await _pumpSettled(
      tester,
      scene,
      settleStep,
      markNeedsPaint: boundary.markNeedsPaint,
    );
  }
}

Future<void> _capturableFrame(
  WidgetTester tester,
  Scene scene,
  Duration step,
  bool lastPaced,
  RenderRepaintBoundary? boundary,
) async {
  for (var tries = 0; lastPaced && tries < 4; tries++) {
    _repumps++;
    lastPaced = await _pumpSettled(
      tester,
      scene,
      step,
      markNeedsPaint: boundary?.markNeedsPaint,
    );
  }
}

// Per-scene diagnostics of the GPU waits, printed with the frame stats.
int _settleMaxMs = 0;
int _settleTimeouts = 0;
int _repumps = 0;

// Moves its node by [step] every frame.
// Draws [draw] into the 2D debug drawing every frame while [enabled].
class _DebugDrawer extends Component {
  _DebugDrawer(this.draw);

  final void Function() draw;
  bool enabled = true;

  @override
  void update(double deltaSeconds) {
    if (enabled) draw();
  }
}

class _Mover extends Component {
  _Mover(this.step);

  final vm.Vector2 step;

  @override
  void update(double deltaSeconds) {
    final node = this.node as Node2D;
    node.position2D = node.position2D + step;
  }
}
