@TestOn('mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:scene_core/gpu.dart' show textureLimits;
import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:scene_core/src/generated_assets/generated_assets.dart';
// Inspect the raw test fixtures, including targets the renderer never loads.
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
import 'package:scene3d/scene.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/column_field.dart';
import 'package:stress_scenes/orrery.dart';
import 'package:stress_scenes/instanced_city.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import '../bin/field.dart';

void main() {
  late MetalBackend backend;
  setUpAll(() async {
    final engine = (await Isolate.resolvePackageUri(
      Uri.parse('package:scene3d/scene.dart'),
    ))!;
    backend = installMetal(
      optimizations: MetalOptimization.values,
      root: Directory.current,
      engine: Directory.fromUri(engine.resolve('../')),
    );
    EnvironmentMap.synchronousRadiancePrefilter = true;
    await Scene.preload(compute: true);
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

  for (final mode in InstanceOcclusion.values) {
    test('LOD commands follow a moving occluder with ${mode.name}', () async {
      final near = _Triangle(true), far = _Triangle(false);
      final mesh = InstancedMesh(
        geometry: near,
        material: UnlitMaterial()..doubleSided = true,
        gpuLods: [InstanceLod(geometry: far, belowPixels: 32)],
        gpuOcclusionMode: mode,
      );
      final wall = Matrix4.diagonal3Values(2, 2, 1);
      mesh.addInstance(wall);
      mesh.addInstance(Matrix4.translationValues(0, 0, -8));
      final scene = Scene()
        ..antiAliasingMode = AntiAliasingMode.none
        ..add(Node()..addComponent(InstancedMeshComponent(mesh)));
      final target = ExternalRenderTarget.allocate(width: 129, height: 127);
      addTearDown(() {
        scene.dispose();
        backend.host.releaseTexture(target.color);
      });
      final camera = PerspectiveCamera()
        ..position = Vector3(0, 0, 3)
        ..target = Vector3.zero();
      Future<void> check(
        int expectedNear,
        int expectedFar, {
        int recovered = 0,
        int deferred = 0,
      }) async {
        scene.update(1 / 60);
        final frame = scene.renderViewsToTargets([
          RenderViewGroup([RenderView(camera: camera, externalTarget: target)]),
        ]);
        await frame.whenGpuDone;
        expect(frame.skipped, isFalse);

        final counters = scene.renderStats.latest!.counters;
        final temporal = mode == InstanceOcclusion.temporal;
        expect(
          counters.instanceDepthSplits,
          mode == InstanceOcclusion.depthPrepass ? 0 : 1,
        );
        expect(counters.instanceIdDraws, switch (mode) {
          InstanceOcclusion.depthPrepass => 3,
          InstanceOcclusion.lodFirst => 2,
          InstanceOcclusion.temporal => 4,
        });
        expect(far.command, same(near.command));
        expect(near.offset, temporal ? 40 : 0);
        expect(far.offset, temporal ? 60 : 20);
        final bytes = await backend.readBufferAsync(
          near.command!,
          lengthInBytes: temporal ? 84 : 40,
        );
        expect(Uint32List.sublistView(bytes), [
          3,
          expectedNear,
          0,
          0,
          0,
          3,
          expectedFar,
          0,
          0,
          0,
          if (temporal) ...[3, 0, 0, 0, 0, 3, recovered, 0, 0, 0, deferred],
        ]);
      }

      if (mode == InstanceOcclusion.temporal) {
        // Cold frame draws both. A stationary frame defers the hidden one.
        await check(1, 1);
        await check(1, 0, deferred: 1);
        // The previous view is now wrong. Recover in the same frame.
        mesh.setInstanceTransform(0, Matrix4.translationValues(10, 0, 0));
        await check(0, 0, deferred: 1, recovered: 1);
        await check(0, 1);
      } else {
        await check(1, 0);
        mesh.setInstanceTransform(0, Matrix4.translationValues(10, 0, 0));
        await check(0, 1);
        mesh.setInstanceTransform(0, wall);
        await check(1, 0);
      }
    });
  }

  for (final (reference, candidate) in [
    (null, null),
    (null, CityVisibility.ids),
    (CityVisibility.lod, CityVisibility.hiz),
    (CityVisibility.lod, CityVisibility.lodFirst),
    (CityVisibility.lod, CityVisibility.temporal),
  ]) {
    test(
      'InstancedMesh city pixels: ${reference?.name ?? "CPU"} vs ${candidate?.name ?? "GPU"}',
      () async {
        final baseline = InstancedCity(
          gpuCulling: reference != null,
          visibility: reference,
          side: 256,
        );
        final gpuCity = InstancedCity(
          gpuCulling: true,
          visibility: candidate,
          side: 256,
        );
        final target = ExternalRenderTarget.allocate(width: 385, height: 257);
        addTearDown(() {
          baseline.scene.dispose();
          gpuCity.scene.dispose();
          backend.host.releaseTexture(target.color);
        });
        Future<Uint8List> render(InstancedCity city, double seconds) async {
          city.scene.antiAliasingMode = AntiAliasingMode.none;
          city.animate(seconds);
          city.scene.update(1 / 60);
          final frame = city.scene.renderViewsToTargets([
            RenderViewGroup([
              RenderView(camera: city.camera, externalTarget: target),
            ]),
          ]);
          await frame.whenGpuDone;
          expect(frame.skipped, isFalse);
          city.checkDraw();
          return backend.readTextureAsync(target.color);
        }

        for (final seconds in [0.0, 5.0, 9.0, 14.0, 0.0]) {
          final expected = await render(baseline, seconds);
          final actual = await render(gpuCity, seconds);
          expect(expected.toSet().length, greaterThan(100));
          // Atomic compaction may break depth ties in a different order.
          var difference = 0;
          for (var i = 0; i < actual.length; i++) {
            difference += (actual[i] - expected[i]).abs();
          }
          expect(
            difference / actual.length,
            lessThan(.1),
            reason: 'time $seconds',
          );
        }
      },
    );
  }
  for (final city in [false, true]) {
    final mode = city ? 'city' : 'field';
    test(
      'GPU compaction matches Dart culling after camera changes in $mode',
      () async {
        const w = 384, h = 256;
        final field = await GpuField.create(backend, w, h, city: city);
        final library = await backend.loadShaderLibraryFromBytesAsync(
          ByteData.sublistView(
            await File(
              '../stress_bench/assets/instanced.shaderbundle',
            ).readAsBytes(),
          ),
        );
        final reference = CpuField(
          backend,
          w,
          h,
          library,
          field.side,
          city: city,
        );
        final color = backend.context.createTexture(.devicePrivate, w, h);
        addTearDown(() {
          field.dispose();
          reference.dispose();
          backend.host.releaseTexture(color);
        });
        final sets = <Set<int>>[];
        for (final (second, fly) in [
          (0, false),
          (5, false),
          (3, true),
          (7, true),
          if (city) (14, true),
        ]) {
          field.fly = fly;
          reference.fly = fly;
          final time = Duration(seconds: second);
          await field.draw(color, time);
          final count = await field.readCount();
          expect(count, inExclusiveRange(0, field.count));
          final bytes = await backend.readBufferAsync(
            field.visible.buffer,
            lengthInBytes: count * 16,
          );
          final packed = Float32List.sublistView(bytes);
          final ids = {
            for (var i = 3; i < packed.length; i += 4) packed[i].toInt(),
          };
          // Atomic compaction does not prescribe an order.
          expect(ids.length, count);
          final pixels = await backend.readTextureAsync(color);
          expect(pixels.toSet().length, greaterThan(100));
          await reference.draw(color, time);
          expect(count, reference.survivors);
          final expected = {
            for (var i = 0; i < reference.survivors; i++)
              reference.packed[4 * i + 3].toInt(),
          };
          expect(ids.difference(expected), isEmpty);
          sets.add(ids);
          final refPixels = await backend.readTextureAsync(color);
          var diff = 0;
          for (var i = 0; i < pixels.length; i++) {
            diff += (pixels[i] - refPixels[i]).abs();
          }
          expect(diff / pixels.length, lessThan(1.0));
        }
        expect(sets.first.difference(sets.last), isNotEmpty);
      },
    );
  }

  test(
    'indirect dispatch honors offsets, validates buffers and ends passes',
    () async {
      final library = await backend.loadShaderLibraryAsync(GpuField.bundle);
      final shader = library['Reset']!;
      final pipeline = backend.createComputePipeline(shader);
      final slot = backend.getStorageBufferSlot(shader, 'Arguments');
      expect(slot.runtimeArrayStrideInBytes, 4);
      expect(
        () => backend.createComputePipeline(library['Shade']!),
        throwsArgumentError,
      );
      expect(
        () => backend.getStorageBufferSlot(shader, 'Unknown'),
        throwsArgumentError,
      );
      final input = backend.context.createDeviceBufferWithCopy(
        ByteData.sublistView(Uint32List.fromList([0, 1, 1, 1])),
      );
      final output = backend.context.createDeviceBufferWithCopy(ByteData(36));
      final camera = backend.context.createDeviceBufferWithCopy(
        ByteData.sublistView(
          Float32List(shader.getUniformSlot('Camera').sizeInBytes! ~/ 4)
            ..[42] = 54,
        ),
      );
      addTearDown(() {
        backend.host.releaseBuffer(input);
        backend.host.releaseBuffer(output);
        backend.host.releaseBuffer(camera);
      });
      final commands = backend.context.createCommandBuffer();
      final pass = backend.createComputePass(commands)..bindPipeline(pipeline);
      expect(() => pass.dispatch(1), throwsStateError);
      expect(() => pass.dispatch(-1), throwsRangeError);
      expect(
        () => pass.bindStorageBuffer(
          slot,
          gpu.BufferView(output, offsetInBytes: 4, lengthInBytes: 20),
        ),
        throwsArgumentError,
      );
      pass.bindUniform(
        shader.getUniformSlot('Camera'),
        gpu.BufferView(
          camera,
          offsetInBytes: 0,
          lengthInBytes: camera.sizeInBytes,
        ),
      );
      pass.bindStorageBuffer(
        slot,
        gpu.BufferView(output, offsetInBytes: 16, lengthInBytes: 20),
      );
      expect(
        () => pass.dispatchIndirect(input, offsetInBytes: 2),
        throwsArgumentError,
      );
      expect(
        () => pass.dispatchIndirect(input, offsetInBytes: 8),
        throwsArgumentError,
      );
      pass.dispatchIndirect(input, offsetInBytes: 4);
      pass.clearBindings();
      expect(() => pass.dispatch(1), throwsStateError);
      pass.end();
      expect(() => pass.dispatch(1), throwsStateError);
      final timing = backend.timeGpuWork(commands.submit).timing;
      final bytes = await backend.readBufferAsync(
        output,
        offsetInBytes: 16,
        lengthInBytes: 20,
      );
      expect(Uint32List.sublistView(bytes), [54, 0, 0, 0, 0]);
      expect(
        await backend.readBufferAsync(
          output,
          offsetInBytes: 15,
          lengthInBytes: 3,
        ),
        [0, 54, 0],
      );
      expect(timing.submissionCount, 1);
      expect(() => backend.createComputePass(commands), throwsStateError);
      await expectLater(
        backend.readBufferAsync(output, offsetInBytes: 32, lengthInBytes: 5),
        throwsRangeError,
      );
    },
  );

  test(
    'legacy Scene kernels expose Metal workgroups and storage slots',
    () async {
      final library = await backend.loadShaderLibraryAsync(
        'packages/scene_metal/flutter_scene_generated/shaderbundle.compute.shaderbundle',
      );
      final shader = library['GpuParticles']!;
      expect(backend.createComputePipeline(shader).shader, shader);
      expect(backend.getStorageBufferSlot(shader, 'Particles').shader, shader);
    },
  );

  test(
    'single-dispatch Hi-Z matches all five CPU levels across tile edges',
    () async {
      final library = await backend.loadShaderLibraryAsync(
        'packages/scene_metal/flutter_scene_generated/shaderbundle.compute.shaderbundle',
      );
      final shader = library['ReduceInstanceDepth']!;
      final pipeline = backend.createComputePipeline(shader);
      final context = backend.context;
      const width = 67, height = 35;
      final pixels = Float32List.fromList(
        List.generate(
          width * height,
          (i) => ((i * 197 + i ~/ width * 29) % 1021).toDouble(),
        ),
      );
      final texture = context.createTexture(
        .devicePrivate,
        width,
        height,
        format: .r32Float,
      )..overwrite(ByteData.sublistView(pixels));
      addTearDown(() => backend.host.releaseTexture(texture));
      for (final sign in [1.0, -1.0]) {
        final expected = <double>[];
        for (var stride = 2; stride <= 32; stride *= 2) {
          for (var y = 0; y < height; y += stride) {
            for (var x = 0; x < width; x += stride) {
              var z = double.negativeInfinity;
              for (var j = y; j < y + stride && j < height; j++) {
                for (var i = x; i < x + stride && i < width; i++) {
                  final sample = sign * pixels[j * width + i];
                  if (sample > z) z = sample;
                }
              }
              expected.add(z);
            }
          }
        }
        final params = Uint32List(8)
          ..[0] = width
          ..[1] = height;
        Float32List.view(params.buffer)[4] = sign;
        final uniform = context.createDeviceBufferWithCopy(
          ByteData.sublistView(params),
        );
        final output = context.createDeviceBufferWithCopy(
          ByteData(expected.length * 4),
        );
        addTearDown(() {
          backend.host.releaseBuffer(uniform);
          backend.host.releaseBuffer(output);
        });
        gpu.BufferView view(gpu.DeviceBuffer buffer) => gpu.BufferView(
          buffer,
          offsetInBytes: 0,
          lengthInBytes: buffer.sizeInBytes,
        );
        final commands = context.createCommandBuffer();
        backend.createComputePass(commands)
          ..bindPipeline(pipeline)
          ..bindTexture(shader.getUniformSlot('occluder_depth'), texture)
          ..bindStorageBuffer(
            backend.getStorageBufferSlot(shader, 'DepthLevels'),
            view(output),
          )
          ..bindUniform(shader.getUniformSlot('DepthLevelInfo'), view(uniform))
          ..dispatch(3, 2);
        // Submitting implicitly ends the open encoder.
        commands.submit();
        final bytes = await backend.readBufferAsync(
          output,
          lengthInBytes: output.sizeInBytes,
        );
        expect(Float32List.sublistView(bytes), expected);
      }
    },
  );

  test('compute samples a texture into a writable mip level', () async {
    final bytes = fb.ShaderBundleObjectBuilder(
      shaders: [
        fb.ShaderObjectBuilder(
          name: 'copy',
          metalDesktop: fb.BackendShaderObjectBuilder(
            stage: .kCompute,
            entrypoint: 'copyColor',
            workgroupSize: fb.WorkgroupSizeObjectBuilder(x: 1, y: 1, z: 1),
            uniformTextures: [
              fb.ShaderUniformTextureObjectBuilder(name: 'src', extRes0: 0),
              fb.ShaderUniformTextureObjectBuilder(name: 'dst', extRes0: 1),
            ],
            shader: utf8.encode('''
#include <metal_stdlib>
using namespace metal;
kernel void copyColor(texture2d<float> src [[texture(0)]], sampler s [[sampler(0)]],
    texture2d<float, access::write> dst [[texture(1)]]) {
  dst.write(src.sample(s,float2(0.5),level(0)).bgra,uint2(0));
}
'''),
          ),
        ),
      ],
    ).toBytes();
    final library = await backend.loadShaderLibraryFromBytesAsync(
      ByteData.sublistView(bytes),
    );
    final shader = library['copy']!;
    final src = backend.context.createTexture(.devicePrivate, 1, 1)
      ..overwrite(ByteData.sublistView(Uint8List.fromList([255, 0, 0, 255])));
    final dst = backend.context.createTexture(
      .devicePrivate,
      2,
      2,
      mipLevelCount: 2,
      enableShaderWriteUsage: true,
    );
    addTearDown(() {
      backend.host.releaseTexture(src);
      backend.host.releaseTexture(dst);
    });
    final commands = backend.context.createCommandBuffer();
    backend.createComputePass(commands)
      ..bindPipeline(backend.createComputePipeline(shader))
      ..bindTexture(shader.getUniformSlot('src'), src)
      ..bindStorageTexture(shader.getUniformSlot('dst'), dst, mipLevel: 1)
      ..dispatch(1)
      ..end();
    commands.submit();
    expect(await backend.readTextureAsync(dst, mipLevel: 1), [0, 0, 255, 255]);
  });

  test('Metal reports texture limits and rejects oversize allocations', () {
    final c = backend.context;
    final limits = textureLimits;
    expect(limits.maxSize2D, anyOf(16384, 32768));
    expect(c.enforcedMaxTextureSize, limits.maxSize2D);
    expect(limits.maxSize3D, 2048);
    expect(limits.maxArrayLayers, 2048);
    expect(
      () => Texture3D.empty(width: 1, height: 1, depth: 2049),
      throwsRangeError,
    );
    expect(
      () => Texture2DArray.empty(width: 1, height: 1, layerCount: 2049),
      throwsRangeError,
    );
    expect(
      () => c.createTexture(.devicePrivate, limits.maxSize2D + 1, 1),
      throwsRangeError,
    );
    expect(
      () => c.createTexture(.devicePrivate, 1, limits.maxSize2D + 1),
      throwsRangeError,
    );
  });

  test(
    'all optional 16-bit formats interpolate between volume slices',
    () async {
      final bytes = fb.ShaderBundleObjectBuilder(
        shaders: [
          fb.ShaderObjectBuilder(
            name: 'volume',
            metalDesktop: fb.BackendShaderObjectBuilder(
              stage: .kCompute,
              entrypoint: 'sampleVolume',
              workgroupSize: fb.WorkgroupSizeObjectBuilder(x: 1, y: 1, z: 1),
              uniformTextures: [
                fb.ShaderUniformTextureObjectBuilder(name: 'src', extRes0: 0),
                fb.ShaderUniformTextureObjectBuilder(name: 'dst', extRes0: 1),
              ],
              shader: utf8.encode('''
#include <metal_stdlib>
using namespace metal;
kernel void sampleVolume(texture3d<float> src [[texture(0)]], sampler s [[sampler(0)]],
    texture2d<float, access::write> dst [[texture(1)]]) {
  float4 value = src.sample(s, float3(0.5), level(0));
  dst.write(float4(value.rgb,1),uint2(0));
}
'''),
            ),
          ),
        ],
      ).toBytes();
      final library = await backend.loadShaderLibraryFromBytesAsync(
        ByteData.sublistView(bytes),
      );
      final shader = library['volume']!;
      final pipeline = backend.createComputePipeline(shader);
      final dst = backend.context.createTexture(
        .devicePrivate,
        1,
        1,
        enableShaderWriteUsage: true,
      );
      addTearDown(() => backend.host.releaseTexture(dst));
      for (final (format, one) in [
        (DataTextureFormat.r16Float, 0x3c00),
        (DataTextureFormat.rg16Float, 0x3c00),
        (DataTextureFormat.r16UNorm, 0xffff),
        (DataTextureFormat.rg16UNorm, 0xffff),
        (DataTextureFormat.rgba16UNorm, 0xffff),
        (DataTextureFormat.r16SNorm, 0x7fff),
        (DataTextureFormat.rg16SNorm, 0x7fff),
      ]) {
        expect(format.isSupported, isTrue);
        final channels = format.bytesPerTexel ~/ 2;
        final data = Uint16List(1 + 2 * 3 * channels);
        data.fillRange(1 + 3 * channels, data.length, one);
        final volume = Texture3D.fromData(
          Uint16List.sublistView(data, 1),
          width: 3,
          height: 1,
          depth: 2,
          format: format,
        );
        final src = volume.gpuTexture;
        addTearDown(() => backend.host.releaseTexture(src));
        expect(src.bytesPerTexel, format.bytesPerTexel);
        expect(volume.sampledSampler.minFilter, gpu.MinMagFilter.linear);
        expect(
          () => backend.context.createTexture(
            .devicePrivate,
            1,
            1,
            format: src.format,
          ),
          throwsArgumentError,
        );
        expect(
          () =>
              Texture3D.storage(width: 1, height: 1, depth: 1, format: format),
          throwsArgumentError,
        );
        final cmd = backend.context.createCommandBuffer();
        backend.createComputePass(cmd)
          ..bindPipeline(pipeline)
          ..bindTexture(
            shader.getUniformSlot('src'),
            src,
            sampler: volume.sampledSampler,
          )
          ..bindStorageTexture(shader.getUniformSlot('dst'), dst)
          ..dispatch(1)
          ..end();
        cmd.submit();
        final pixel = await backend.readTextureAsync(dst);
        for (var channel = 0; channel < 3; channel++) {
          expect(
            pixel[channel],
            channel < channels ? inInclusiveRange(127, 128) : equals(0),
            reason: '$format channel $channel',
          );
        }
      }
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

  test(
    'mapped uploads reuse a view and preserve subviews and offsets',
    () async {
      final buffer = backend.context.createDeviceBuffer(.hostVisible, 8);
      final src = Uint8List.fromList([0, 1, 2, 3, 4, 5]);
      final timing = backend.timeGpuWork(() {
        expect(buffer.overwrite(ByteData.sublistView(src, 1, 5)), isTrue);
        expect(
          buffer.overwrite(
            ByteData.sublistView(src, 2),
            destinationOffsetInBytes: 4,
          ),
          isTrue,
        );
        expect(
          buffer.overwrite(ByteData(1), destinationOffsetInBytes: 8),
          isFalse,
        );
      }).timing;
      expect(timing.metrics['uploadBytes'], 8);
      expect(timing.metrics['mappingReuses'], 1);
      expect(await backend.readBufferAsync(buffer, lengthInBytes: 8), [
        1,
        2,
        3,
        4,
        2,
        3,
        4,
        5,
      ]);
      backend.host.releaseBuffer(buffer);
      expect(buffer.overwrite(ByteData(4)), isFalse);
    },
  );

  test('empty fences join only the latest tracked work on the queue', () async {
    final context = backend.context;
    final target = context.createTexture(.devicePrivate, 1, 1);
    addTearDown(() => backend.host.releaseTexture(target));
    gpu.CommandBuffer clear(double red) {
      final cmd = context.createCommandBuffer();
      cmd.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(
            texture: target,
            clearValue: Vector4(red, 0, 0, 1),
          ),
        ),
      );
      return cmd;
    }

    final callbacks = <String>[];
    final result = backend.timeGpuWork(() {
      clear(0).submit(
        completionCallback: (status) {
          expect(status, gpu.CompletionStatus.successful);
          callbacks.add('clear');
        },
      );
      return [
        for (final name in ['a', 'b'])
          FrameCompletion.afterSubmissions().whenGpuDone.then(
            (_) => callbacks.add(name),
          ),
      ];
    });
    expect(callbacks, isEmpty);
    expect(result.timing.metrics['commits'], 1);
    expect(result.timing.metrics['foldedFences'], 2);
    // Untracked work must break the chain even before Dart handles callbacks.
    final second = backend.timeGpuWork(() {
      clear(1).submit();
      return FrameCompletion.afterSubmissions();
    });
    expect(second.timing.metrics['commits'], 2);
    expect(second.timing.metrics['foldedFences'], 0);
    await Future.wait(result.result);
    await second.result.whenGpuDone;
    expect(callbacks, ['clear', 'a', 'b']);
    expect(await backend.readTextureAsync(target), [255, 0, 0, 255]);
  });

  test(
    'memoryless depth is discardable and cannot be loaded or read',
    () async {
      final context = backend.context;
      final depth = context.createTexture(
        .deviceTransient,
        4,
        4,
        format: .d32FloatS8UInt,
        enableShaderReadUsage: false,
      );
      final color = context.createTexture(.devicePrivate, 4, 4);
      addTearDown(() {
        backend.host.releaseTexture(color);
        backend.host.releaseTexture(depth);
      });
      final target = gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: color),
        depthStencilAttachment: gpu.DepthStencilAttachment(texture: depth),
      );
      final result = backend.timeGpuWork(() {
        final commands = context.createCommandBuffer()
          ..createRenderPass(target);
        commands.submit();
        return FrameCompletion.afterSubmissions();
      });
      await result.result.whenGpuDone;
      expect(result.timing.metrics['memorylessAttachments'], 1);
      target.depthStencilAttachment!.depthLoadAction = .load;
      expect(
        () => context.createCommandBuffer().createRenderPass(target),
        throwsArgumentError,
      );
      await expectLater(
        backend.readTextureAsync(depth),
        throwsUnsupportedError,
      );
    },
  );

  test('frame priority scope propagates errors and can be entered again', () {
    expect(
      () => backend.runFrame<void>(() => throw StateError('abort')),
      throwsStateError,
    );
    expect(backend.runFrame(() => 42), 42);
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
      final args = context.createDeviceBufferWithCopy(
        ByteData.sublistView(Uint32List.fromList([0, 3, 1, 0, 0])),
      );
      addTearDown(() => backend.host.releaseBuffer(args));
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
          if (x.isEven) {
            pass.draw(3);
          } else {
            backend.drawIndirectPass(pass, args, offsetInBytes: 4);
          }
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

// Observe the draw itself. A color image alone cannot distinguish a correct
// cull from a full-capacity draw clipped by the rasterizer.
class _Triangle extends MeshGeometry {
  _Triangle(bool indexed)
    : super.fromArrays(
        positions: Float32List.fromList([-.5, -.5, 0, .5, -.5, 0, 0, .5, 0]),
        indices: indexed ? [0, 1, 2] : null,
      );

  gpu.DeviceBuffer? command;
  int offset = 0;

  @override
  void drawIndirect(gpu.RenderPass pass, gpu.BufferView arguments) {
    command = arguments.buffer;
    offset = arguments.offsetInBytes;
    // Only the diagnostic probe observes Scene's internal command layout.
    // ignore: invalid_use_of_internal_member
    super.drawIndirect(pass, arguments);
  }
}
