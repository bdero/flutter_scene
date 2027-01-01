@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart';
import 'package:scene_native/src/backend.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/fixture_shaders.dart';

const int _size = 64;

void main() {
  late NativeGpuBackend backend;
  late ShaderLibrary library;

  setUpAll(() async {
    backend = NativeGpuBackend();
    await backend.initialize();
    library = (await backend.loadShaderLibraryFromBytesAsync(
      await buildFixtureBundle(),
    ))!;
  });

  Texture target() =>
      backend.context.createTexture(StorageMode.devicePrivate, _size, _size);

  // Interleaved position and color for one triangle.
  BufferView triangle(List<Vector2> corners, Vector4 color) {
    final data = Float32List(3 * 6);
    for (var i = 0; i < 3; i++) {
      data.setAll(i * 6, [corners[i].x, corners[i].y, ...color.storage]);
    }
    final buffer = backend.context.createDeviceBufferWithCopy(
      ByteData.sublistView(data),
    );
    return BufferView(
      buffer,
      offsetInBytes: 0,
      lengthInBytes: data.lengthInBytes,
    );
  }

  BufferView uniform(Float32List data) {
    final buffer = backend.context.createDeviceBufferWithCopy(
      ByteData.sublistView(data),
    );
    return BufferView(
      buffer,
      offsetInBytes: 0,
      lengthInBytes: data.lengthInBytes,
    );
  }

  List<int> pixel(Uint8List rgba, int x, int y) {
    final at = (y * _size + x) * 4;
    return rgba.sublist(at, at + 4);
  }

  test('opens a device', () {
    expect(backend.name, anyOf('metal', 'vulkan', 'd3d11'));
    expect(backend.device.name, isNotEmpty);
  });

  test('draws a triangle the right way up and reads it back', () async {
    final vertex = library['FlatVertex']!;
    final fragment = library['FlatFragment']!;
    final pipeline = backend.context.createRenderPipeline(vertex, fragment);
    final color = target();

    final commands = backend.context.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: Vector4(0, 0, 1, 1)),
      ),
    );
    pass.bindPipeline(pipeline);
    // Covers the upper half of clip space, where y is positive.
    pass.bindVertexBuffer(
      triangle([
        Vector2(-1, 0.02),
        Vector2(1, 0.02),
        Vector2(0, 3),
      ], Vector4(1, 0, 0, 1)),
    );
    pass.bindUniform(
      vertex.getUniformSlot('FrameInfo'),
      uniform(Matrix4.identity().storage),
    );
    pass.bindUniform(
      fragment.getUniformSlot('FragInfo'),
      uniform(Float32List.fromList([1, 1, 1, 1])),
    );
    pass.draw(3);

    final done = Completer<CompletionStatus>();
    commands.submit(completionCallback: done.complete);
    expect(await done.future, CompletionStatus.successful);

    final rgba = await backend.readTextureAsync(color);
    expect(rgba.length, _size * _size * 4);
    // Clip space up is the top of the texture, which is row 0.
    expect(pixel(rgba, _size ~/ 2, 4), [255, 0, 0, 255]);
    expect(pixel(rgba, _size ~/ 2, _size - 4), [0, 0, 255, 255]);
  });

  test('an empty command buffer completes', () async {
    final done = Completer<CompletionStatus>();
    backend.context.createCommandBuffer().submit(
      completionCallback: done.complete,
    );
    expect(await done.future, CompletionStatus.successful);
  });

  test('binding a name the shader lacks throws', () {
    final vertex = library['FlatVertex']!;
    final fragment = library['FlatFragment']!;
    final commands = backend.context.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(ColorAttachment(texture: target())),
    );
    pass.bindPipeline(backend.context.createRenderPipeline(vertex, fragment));
    expect(
      () => pass.bindUniform(
        vertex.getUniformSlot('Missing'),
        uniform(Float32List(4)),
      ),
      throwsArgumentError,
    );
    commands.submit();
  });

  test('a library returns null for a shader it lacks', () {
    expect(library['NoSuchShader'], isNull);
  });
}
