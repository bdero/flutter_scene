@TestOn('mac-os')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:scene_core/src/generated_assets/generated_assets.dart';
// Inspect the raw test fixtures, including targets the renderer never loads.
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
import 'package:scene3d/scene.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:test/test.dart';

import '../bin/orrery.dart';

void main() {
  late MetalBackend backend;
  setUpAll(() async {
    final engine = (await Isolate.resolvePackageUri(
      Uri.parse('package:scene3d/scene.dart'),
    ))!;
    backend = installMetal(
      root: Directory.current,
      engine: Directory.fromUri(engine.resolve('../')),
    );
    await Scene.preload();
  });

  test(
    'the packaged Scene assets contain only desktop Metal shaders',
    () async {
      const prefix = 'packages/scene_metal/flutter_scene_generated/';
      final manifest = GeneratedAssetManifest.decode(
        await backend.assets.loadString('${prefix}manifest.json'),
      )!;
      final bundles = <String>{};
      for (final entry in manifest.entries) {
        expect(entry.target, 'metalDesktop');
        final data = await backend.assets.load('$prefix${entry.file}');
        if (!entry.file.endsWith('.shaderbundle')) continue;
        bundles.add(entry.id);
        final shaders = fb.ShaderBundle(Uint8List.sublistView(data)).shaders!;
        expect(shaders, isNotEmpty);
        for (final shader in shaders) {
          expect(
            shader.vulkan ??
                shader.metalIos ??
                shader.openglEs ??
                shader.openglDesktop,
            isNull,
          );
          final metal = shader.metalDesktop!;
          expect(metal.entrypoint, isNotEmpty);
          expect(
            utf8.decode(metal.shader!),
            contains('<metal_stdlib>'),
            reason: shader.name,
          );
        }
      }
      expect(bundles, {
        'base',
        'canvas',
        'compute',
        'parallax',
        'physical#shaderbundle',
      });
    },
  );

  test('a 3D texture keeps slices separate and honors a byte view', () async {
    final t = gpu.gpuContext.createTexture(
      .devicePrivate,
      3,
      2,
      format: .r8UNormInt,
      textureType: .texture3D,
      layerCount: 2,
      enableRenderTargetUsage: false,
    );
    addTearDown(() => backend.host.releaseTexture(t));
    final data = Uint8List.fromList(List.generate(14, (i) => i));
    for (var i = 0; i < 2; i++) {
      t.overwrite(ByteData.sublistView(data, 1 + 6 * i, 7 + 6 * i), slice: i);
    }
    for (var i = 0; i < 2; i++) {
      expect(
        await backend.readTextureAsync(t, slice: i),
        data.sublist(1 + 6 * i, 7 + 6 * i),
      );
    }
    await expectLater(backend.readTextureAsync(t, slice: 2), throwsRangeError);
    expect(() => t.overwrite(ByteData(4)), throwsArgumentError);
  });

  test('submissions complete once and reject reuse', () async {
    final commands = gpu.gpuContext.createCommandBuffer();
    var callbacks = 0;
    commands.submit(
      completionCallback: (status) {
        expect(status, gpu.CompletionStatus.successful);
        callbacks++;
      },
    );
    expect(callbacks, 0);
    expect(commands.submit, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    expect(callbacks, 1);
  });

  test(
    'Scene renders lit geometry and changes the frame as the moons move',
    () async {
      final model = Orrery();
      final target = ExternalRenderTarget.allocate(width: 384, height: 256);
      addTearDown(() {
        model.scene.dispose();
        backend.host.releaseTexture(target.color);
      });
      final group = RenderViewGroup([
        RenderView(camera: model.camera, externalTarget: target),
      ]);
      Future<Uint8List> render(double t) async {
        model.animate(t);
        final frame = model.scene.renderViewsToTargets([group]);
        expect(frame.skipped, isFalse);
        await frame.whenGpuDone;
        return backend.readTextureAsync(target.color);
      }

      final first = await render(0);
      final second = await render(1);
      var cyan = 0, gold = 0, changed = 0;
      for (var i = 0; i < first.length; i += 4) {
        if (first[i + 1] > first[i] + 55 && first[i + 2] > first[i] + 55) {
          cyan++;
        }
        if (first[i] > first[i + 2] + 45 && first[i + 1] > 100) gold++;
        if ((first[i] - second[i]).abs() > 32) changed++;
      }
      expect(cyan, greaterThan(800));
      expect(gold, greaterThan(200));
      expect(changed, greaterThan(100));
    },
  );
}
