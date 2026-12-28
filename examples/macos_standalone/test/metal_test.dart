@TestOn('mac-os')
library;

import 'dart:async';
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
import 'package:stress_scenes/orrery.dart';
import 'package:test/test.dart';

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
    final done = Completer<void>();
    var callbacks = 0;
    commands.submit(
      completionCallback: (status) {
        expect(status, gpu.CompletionStatus.successful);
        callbacks++;
        done.complete();
      },
    );
    expect(callbacks, 0);
    expect(commands.submit, throwsStateError);
    await done.future;
    expect(callbacks, 1);
  });

  test('GPU timing excludes empty completion fences', () async {
    final timed = backend.timeGpuWork(() => FrameCompletion.afterSubmissions());
    await timed.result.whenGpuDone;
    expect(timed.timing.submissionCount, 0);
    expect(timed.timing.elapsed, isNull);
  });

  test('three frames retain their own pixels and GPU timestamps', () async {
    final model = Orrery();
    final targets = List.generate(
      3,
      (_) => ExternalRenderTarget.allocate(width: 384, height: 256),
    );
    addTearDown(() {
      model.scene.dispose();
      for (final target in targets) {
        backend.host.releaseTexture(target.color);
      }
    });
    final frames = [
      for (final (index, target) in targets.indexed)
        backend.timeGpuWork(() {
          model.animate(index.toDouble());
          return model.scene.renderViewsToTargets([
            RenderViewGroup([
              RenderView(camera: model.camera, externalTarget: target),
            ]),
          ]);
        }),
    ];
    await Future.wait(frames.map((frame) => frame.result.whenGpuDone));
    for (final frame in frames) {
      expect(frame.result.skipped, isFalse);
      expect(frame.timing.submissionCount, greaterThan(0));
      expect(frame.timing.elapsed, greaterThan(Duration.zero));
    }
    final pixels = await Future.wait(
      targets.map((target) => backend.readTextureAsync(target.color)),
    );
    final first = pixels.first;
    var cyan = 0, gold = 0;
    for (var i = 0; i < first.length; i += 4) {
      if (first[i + 1] > first[i] + 55 && first[i + 2] > first[i] + 55) {
        cyan++;
      }
      if (first[i] > first[i + 2] + 45 && first[i + 1] > 100) gold++;
    }
    expect(cyan, greaterThan(800));
    expect(gold, greaterThan(200));
    for (final next in pixels.skip(1)) {
      var changed = 0;
      for (var i = 0; i < first.length; i += 4) {
        if ((first[i] - next[i]).abs() > 32) changed++;
      }
      expect(changed, greaterThan(100));
    }
  });

  test('held uniform slots follow changes in reflected layout', () async {
    ByteData layout(int? offset) => ByteData.sublistView(
      fb.ShaderBundleObjectBuilder(
        shaders: [
          fb.ShaderObjectBuilder(
            name: 'layout',
            metalDesktop: fb.BackendShaderObjectBuilder(
              stage: .kVertex,
              uniformStructs: [
                if (offset != null)
                  fb.ShaderUniformStructObjectBuilder(
                    name: 'Frame',
                    sizeInBytes: offset + 16,
                    fields: [
                      fb.ShaderUniformStructFieldObjectBuilder(
                        name: 'color',
                        offsetInBytes: offset,
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ).toBytes(),
    );

    final library = await backend.loadShaderLibraryFromBytesAsync(layout(null));
    final slot = library['layout']!.getUniformSlot('Frame');
    expect(slot.sizeInBytes, isNull);
    for (final offset in <int?>[0, 16, null]) {
      await backend.reinitializeShaderLibraryFromBytesAsync(
        library,
        layout(offset),
      );
      expect(slot.sizeInBytes, offset == null ? null : offset + 16);
      expect(slot.getMemberOffsetInBytes('color'), offset);
    }
  });

  test(
    'encoder state changes and shader reload update the next draw',
    () async {
      // Use a full-screen triangle and a two-texel red/green texture. Sampling
      // past the right edge picks green with clamp and red with repeat.
      ByteData shaders(int register) => ByteData.sublistView(
        fb.ShaderBundleObjectBuilder(
          shaders: [
            fb.ShaderObjectBuilder(
              name: 'triangle',
              metalDesktop: fb.BackendShaderObjectBuilder(
                stage: .kVertex,
                entrypoint: 'triangle',
                shader: utf8.encode('''
#include <metal_stdlib>
using namespace metal;
vertex float4 triangle(uint id [[vertex_id]]) {
  return float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0.5, 1.0);
}
'''),
              ),
            ),
            fb.ShaderObjectBuilder(
              name: 'sampleColor',
              metalDesktop: fb.BackendShaderObjectBuilder(
                stage: .kFragment,
                entrypoint: 'sampleColor',
                uniformTextures: [
                  fb.ShaderUniformTextureObjectBuilder(
                    name: 'source',
                    extRes0: register,
                  ),
                ],
                shader: utf8.encode('''
#include <metal_stdlib>
using namespace metal;
fragment float4 sampleColor(texture2d<float> tex [[texture($register)]],
                            sampler s [[sampler($register)]]) {
  return tex.sample(s, float2(1.25, 0.5)).${register == 0 ? 'rgba' : 'bgra'};
}
'''),
              ),
            ),
          ],
        ).toBytes(),
      );

      final library = await backend.loadShaderLibraryFromBytesAsync(shaders(0));
      final vertex = library['triangle']!;
      final fragment = library['sampleColor']!;
      final slot = fragment.getUniformSlot('source');
      final context = gpu.gpuContext;
      final pipeline = context.createRenderPipeline(vertex, fragment);
      final source = context.createTexture(.devicePrivate, 2, 1)
        ..overwrite(
          ByteData.sublistView(
            Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 255]),
          ),
        );
      final color = context.createTexture(.devicePrivate, 4, 1);
      final depth = context.createTexture(
        .devicePrivate,
        4,
        1,
        format: .d32FloatS8UInt,
        enableShaderReadUsage: false,
      );
      addTearDown(() {
        for (final texture in [source, color, depth]) {
          backend.host.releaseTexture(texture);
        }
      });
      Future<Uint8List> render() async {
        final commands = context.createCommandBuffer();
        final pass = commands.createRenderPass(
          gpu.RenderTarget.singleColor(
            gpu.ColorAttachment(texture: color),
            depthStencilAttachment: gpu.DepthStencilAttachment(texture: depth),
          ),
        )..bindPipeline(pipeline);
        final sampler = gpu.SamplerOptions();
        void draw(int x) {
          pass.setScissor(gpu.Scissor(x: x, width: 1, height: 1));
          pass.bindTexture(slot, source, sampler: sampler);
          pass.draw(3);
        }

        draw(0);
        draw(1);
        sampler.widthAddressMode = .repeat;
        draw(1);
        pass.setDepthCompareOperation(.never);
        draw(0);
        pass.setDepthCompareOperation(.always);
        draw(2);
        draw(3);
        pass.setColorBlendEquation(
          gpu.ColorBlendEquation(destinationColorBlendFactor: .one),
        );
        pass.setColorBlendEnable(true);
        sampler.widthAddressMode = .clampToEdge;
        draw(2);
        pass.setColorBlendEnable(false);
        draw(3);
        commands.submit();
        await FrameCompletion.afterSubmissions().whenGpuDone;
        return backend.readTextureAsync(color);
      }

      const green = [0, 255, 0, 255],
          red = [255, 0, 0, 255],
          blue = [0, 0, 255, 255];
      expect(await render(), [...green, ...red, 255, 255, 0, 255, ...green]);
      // Keep the pipeline and slot. The new function swaps red and blue and
      // reads a different texture and sampler register.
      await backend.reinitializeShaderLibraryFromBytesAsync(
        library,
        shaders(1),
      );
      expect(await render(), [...green, ...blue, 0, 255, 255, 255, ...green]);
    },
  );
}
