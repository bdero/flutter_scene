// Loses and restores the WebGL2 backend's shared context, then checks that the
// objects made before it work again.
//
//   flutter test --platform chrome \
//     test/gpu/webgl/webgl_context_recovery_browser_test.dart
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/gpu.dart'
    show graphicsContextLost, recoverLostGraphicsContext;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
import 'package:scene_core/src/gpu/web/webgl/_webgl.dart' show WebGlContext;
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

extension type _LoseContext._(JSObject _) implements JSObject {
  external void loseContext();
  external void restoreContext();
}

web.WebGL2RenderingContext get _gl =>
    gpu.gpuHost.nativeGraphicsContext! as web.WebGL2RenderingContext;

// Held, since a lost context no longer hands the extension out.
_LoseContext _loss = _gl.getExtension('WEBGL_lose_context')! as _LoseContext;

Future<void> _until(bool lost) async {
  if (graphicsContextLost.value == lost) return;
  final changed = Completer<void>();
  void listener() => changed.complete();
  graphicsContextLost.addListener(listener);
  await changed.future.timeout(const Duration(seconds: 10));
  graphicsContextLost.removeListener(listener);
}

Future<void> _loseAndRestore() async {
  _loss.loseContext();
  await _until(true);
  // The event finishes before the browser accepts a restore.
  await Future<void>.delayed(Duration.zero);
  _loss.restoreContext();
  await _until(false);
}

// Uint64 reflection fields are left out so dart2js can build it too.
ByteData _bundle() {
  fb.ShaderObjectBuilder shader(
    String name,
    fb.ShaderStage stage,
    String source, {
    List<String> inputs = const [],
    List<String> textures = const [],
  }) => fb.ShaderObjectBuilder(
    name: name,
    openglEs: fb.BackendShaderObjectBuilder(
      stage: stage,
      entrypoint: 'main',
      inputs: [
        for (final input in inputs) fb.ShaderInputObjectBuilder(name: input),
      ],
      uniformStructs: const [],
      uniformTextures: [
        for (final texture in textures)
          fb.ShaderUniformTextureObjectBuilder(name: texture),
      ],
      shader: utf8.encode(source),
    ),
  );
  return ByteData.sublistView(
    fb.ShaderBundleObjectBuilder(
      formatVersion: 2,
      shaders: [
        shader(
          'QuadVertex',
          fb.ShaderStage.kVertex,
          '#version 100\nattribute vec2 position;\nvarying vec2 v_uv;\n'
              'void main() { v_uv = position * 0.5 + 0.5; '
              'gl_Position = vec4(position, 0.0, 1.0); }\n',
          inputs: ['position'],
        ),
        shader(
          'ImageFragment',
          fb.ShaderStage.kFragment,
          '#version 100\nprecision highp float;\nvarying vec2 v_uv;\n'
              'uniform sampler2D image;\n'
              'void main() { gl_FragColor = texture2D(image, v_uv); }\n',
          textures: ['image'],
        ),
      ],
    ).toBytes(),
  );
}

Uint8List _pattern(int length, int seed) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = (i * 31 + (i >> 8) * 17 + seed) & 0xFF;
  }
  return bytes;
}

gpu.Texture _texture(int size, {int mips = 1, int seed = 0}) {
  final texture = gpu.gpuContext.createTexture(
    gpu.StorageMode.hostVisible,
    size,
    size,
    mipLevelCount: mips,
  );
  for (var level = 0; level < mips; level++) {
    texture.overwrite(
      ByteData.sublistView(
        _pattern(texture.getMipLevelSizeInBytes(level), seed + level),
      ),
      mipLevel: level,
    );
  }
  return texture;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (gpu.useWebGpuBackend) {
    test('needs the WebGL2 backend', () {
      markTestSkipped('The shim is WebGPU in this build.');
    });
    return;
  }
  // Chrome evicts a context that loses its GPU too often, and the backend
  // gives up on one, so this file keeps to a few losses.
  setUpAll(() {
    _loss;
    // The tests below recover four times inside the backend's window.
    WebGlContext.maxRecoveries = 4;
  });
  tearDownAll(() => WebGlContext.maxRecoveries = 3);

  // First, while nothing has read the context's limits.
  test(
    'a texture made during a loss is not held to a fallback limit',
    () async {
      _loss.loseContext();
      await _until(true);
      // The lost context answers no query, so this is the WebGL2 minimum.
      expect(gpu.gpuContext.maxTextureSize, 2048);
      final wide = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        4096,
        1,
      );
      final texels = _pattern(4096 * 4, 7);
      wide.overwrite(ByteData.sublistView(texels));
      await Future<void>.delayed(Duration.zero);
      _loss.restoreContext();
      await _until(false);
      expect(gpu.gpuContext.maxTextureSize, greaterThanOrEqualTo(4096));
      expect(await gpu.readTextureAsync(wide), texels);
      expect(_gl.getError(), 0);
    },
  );

  test('objects made before a loss draw and read the same after it', () async {
    final library = (await gpu.loadShaderLibraryFromBytesAsync(_bundle()))!;
    const layout = gpu.VertexLayout(
      buffers: [
        gpu.VertexBuffer(
          strideInBytes: 8,
          attributes: [
            gpu.VertexAttribute(
              name: 'position',
              format: gpu.VertexFormat.float32x2,
            ),
          ],
        ),
      ],
    );
    final pipeline = gpu.gpuContext.createRenderPipeline(
      library['QuadVertex']!,
      library['ImageFragment']!,
      vertexLayout: layout,
    );
    final geometry = gpu.createGeometryBuffers(32, 12);
    geometry.vertex.retainContents();
    geometry.index.retainContents();
    gpu.writeGeometryData(
      geometry.vertex,
      Float32List.fromList([-1, -1, 1, -1, -1, 1, 1, 1]),
      destinationOffsetInBytes: 0,
    );
    gpu.writeGeometryData(
      geometry.index,
      Uint16List.fromList([0, 1, 2, 2, 1, 3]),
      destinationOffsetInBytes: geometry.indexBaseOffset,
    );
    final target = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      16,
      16,
    );
    Future<Uint8List> draw(gpu.Texture image) async {
      final commands = gpu.gpuContext.createCommandBuffer();
      commands.createRenderPass(
          gpu.RenderTarget.singleColor(
            gpu.ColorAttachment(texture: target, clearValue: Vector4.zero()),
          ),
        )
        ..bindPipeline(pipeline)
        ..bindVertexBuffer(
          gpu.BufferView(geometry.vertex, offsetInBytes: 0, lengthInBytes: 32),
        )
        ..bindIndexBuffer(
          gpu.BufferView(
            geometry.index,
            offsetInBytes: geometry.indexBaseOffset,
            lengthInBytes: 12,
          ),
          gpu.IndexType.int16,
        )
        ..bindTexture(
          library['ImageFragment']!.getUniformSlot('image'),
          image,
          sampler: gpu.SamplerOptions(),
        )
        ..drawIndexed(6);
      commands.submit();
      return gpu.readTextureAsync(target);
    }

    // Mirrored in memory, kept as blobs, and decoded again from its file.
    final small = _texture(16, seed: 3);
    final large = _texture(512, mips: 4, seed: 9);
    final canvas = web.OffscreenCanvas(64, 64);
    (canvas.getContext('2d')! as web.OffscreenCanvasRenderingContext2D)
      ..fillStyle = 'rgb(200, 40, 90)'.toJS
      ..fillRect(0, 0, 64, 40);
    final png = await (await canvas.convertToBlob().toDart)
        .arrayBuffer()
        .toDart;
    final decoded = (await gpu.createTextureFromEncodedImage(
      png.toDart.asUint8List(),
    ))!;
    final staged = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(_pattern(1024, 5)),
    );

    Future<List<Uint8List>> everything() async => [
      for (final image in [small, large, decoded]) await draw(image),
      await gpu.readTextureAsync(small),
      for (var mip = 0; mip < 4; mip++)
        await gpu.readTextureAsync(large, mipLevel: mip),
      for (var mip = 0; mip < decoded.mipLevelCount; mip++)
        await gpu.readTextureAsync(decoded, mipLevel: mip),
      await gpu.readBufferAsync(geometry.vertex, lengthInBytes: 32),
      await gpu.readBufferAsync(staged, lengthInBytes: 1024),
    ];

    final before = await everything();
    expect(before.take(3).every((image) => image.any((b) => b != 0)), isTrue);
    await _loseAndRestore();
    expect(_gl.isContextLost(), isFalse);
    expect(await everything(), before);
    expect(_gl.getError(), 0);
  });

  test('contents that change at run time are left to their owner', () async {
    final video = _texture(512, seed: 1);
    video.overwrite(ByteData.sublistView(_pattern(512 * 512 * 4, 2)));
    final lostAtRefill = <bool>[];
    video.restoreContents = () {
      lostAtRefill.add(graphicsContextLost.value);
      video.overwrite(ByteData.sublistView(_pattern(512 * 512 * 4, 3)));
    };
    await _loseAndRestore();
    expect(lostAtRefill, [true]);
    expect(await gpu.readTextureAsync(video), _pattern(512 * 512 * 4, 3));
  });

  test('a context that never comes back is replaced', () async {
    WebGlContext.replaceAfter = const Duration(milliseconds: 50);
    addTearDown(() => WebGlContext.replaceAfter = const Duration(seconds: 4));
    final texture = _texture(512, mips: 2, seed: 4);
    final before = await gpu.readTextureAsync(texture, mipLevel: 1);
    final beforeMaxTextureSize = gpu.gpuContext.maxTextureSize;
    expect(beforeMaxTextureSize, greaterThanOrEqualTo(2048));
    final lost = _gl;
    _loss.loseContext();
    await _until(true);
    // A lost context keeps reporting the limit it had.
    expect(gpu.gpuContext.maxTextureSize, beforeMaxTextureSize);
    await _until(false);
    expect(_gl, isNot(same(lost)));
    expect(lost.isContextLost(), isTrue);
    final restoredLimit =
        (_gl.getParameter(web.WebGL2RenderingContext.MAX_TEXTURE_SIZE)!
                as JSNumber)
            .toDartInt;
    expect(gpu.gpuContext.maxTextureSize, restoredLimit);
    expect(await gpu.readTextureAsync(texture, mipLevel: 1), before);
    expect(_gl.getError(), 0);
    // The old one returning late changes nothing.
    final current = _gl;
    _loss.restoreContext();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(_gl, same(current));
    expect(graphicsContextLost.value, isFalse);
    expect(await gpu.readTextureAsync(texture, mipLevel: 1), before);
  });

  test('a loss with recovery off lasts', () async {
    // The context may be a replacement by now.
    _loss = _gl.getExtension('WEBGL_lose_context')! as _LoseContext;
    recoverLostGraphicsContext = false;
    addTearDown(() => recoverLostGraphicsContext = true);
    _loss.loseContext();
    await _until(true);
    _loss.restoreContext();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(graphicsContextLost.value, isTrue);
    expect(_gl.isContextLost(), isTrue);
  });
}
