@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart';
import 'package:scene_native/src/backend.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/fixture_shaders.dart';

const int _size = 32;

void main() {
  late NativeGpuBackend backend;
  late GpuContext gpu;
  late Shader flatVertex;
  late Shader flatFragment;
  late RenderPipeline flat;
  late RenderPipeline textured;
  late Shader texturedFragment;

  setUpAll(() async {
    backend = NativeGpuBackend();
    await backend.initialize();
    gpu = backend.context;
    final library = (await backend.loadShaderLibraryFromBytesAsync(
      await buildFixtureBundle(),
    ))!;
    flatVertex = library['FlatVertex']!;
    flatFragment = library['FlatFragment']!;
    flat = gpu.createRenderPipeline(flatVertex, flatFragment);
    texturedFragment = library['TexturedFragment']!;
    textured = gpu.createRenderPipeline(
      library['TexturedVertex']!,
      texturedFragment,
    );
  });

  BufferView view(TypedData data) => BufferView(
    gpu.createDeviceBufferWithCopy(ByteData.sublistView(data)),
    offsetInBytes: 0,
    lengthInBytes: data.lengthInBytes,
  );

  // Interleaved position and color, one color for every corner.
  BufferView corners(List<Vector2> points, Vector4 color) {
    final data = Float32List(points.length * 6);
    for (var i = 0; i < points.length; i++) {
      data.setAll(i * 6, [points[i].x, points[i].y, ...color.storage]);
    }
    return view(data);
  }

  final everything = [Vector2(-1, -1), Vector2(3, -1), Vector2(-1, 3)];

  void drawFlat(
    RenderPass pass,
    List<Vector2> points,
    Vector4 color, {
    double depth = 0,
  }) {
    pass.bindPipeline(flat);
    pass.bindVertexBuffer(corners(points, color));
    pass.bindUniform(
      flatVertex.getUniformSlot('FrameInfo'),
      view(Matrix4.translationValues(0, 0, depth).storage),
    );
    pass.bindUniform(
      flatFragment.getUniformSlot('FragInfo'),
      view(Float32List.fromList([1, 1, 1, 1])),
    );
    pass.draw(points.length);
  }

  Future<Uint8List> finish(CommandBuffer commands, Texture color) async {
    final done = Completer<CompletionStatus>();
    commands.submit(completionCallback: done.complete);
    expect(await done.future, CompletionStatus.successful);
    return backend.readTextureAsync(color);
  }

  List<int> at(Uint8List rgba, int x, int y, [int width = _size]) {
    final offset = (y * width + x) * 4;
    return rgba.sublist(offset, offset + 4);
  }

  final red = Vector4(1, 0, 0, 1);
  final green = Vector4(0, 1, 0, 1);
  final black = Vector4(0, 0, 0, 1);

  test('the depth test keeps the nearer surface whatever the order', () async {
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final depth = gpu.createTexture(
      StorageMode.deviceTransient,
      _size,
      _size,
      format: gpu.defaultDepthStencilFormat,
      enableShaderReadUsage: false,
    );
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: black),
        depthStencilAttachment: DepthStencilAttachment(
          texture: depth,
          depthClearValue: 1,
        ),
      ),
    );
    pass.setDepthWriteEnable(true);
    pass.setDepthCompareOperation(CompareFunction.less);
    drawFlat(pass, everything, red, depth: 0.25);
    drawFlat(pass, everything, green, depth: 0.75);
    final rgba = await finish(commands, color);
    expect(at(rgba, 16, 16), [255, 0, 0, 255]);
  });

  test('blending mixes by source alpha', () async {
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: Vector4(0, 0, 1, 1)),
      ),
    );
    pass.setColorBlendEnable(true);
    pass.setColorBlendEquation(
      ColorBlendEquation(
        sourceColorBlendFactor: BlendFactor.sourceAlpha,
        destinationColorBlendFactor: BlendFactor.oneMinusSourceAlpha,
        sourceAlphaBlendFactor: BlendFactor.one,
        destinationAlphaBlendFactor: BlendFactor.oneMinusSourceAlpha,
      ),
    );
    drawFlat(pass, everything, Vector4(1, 0, 0, 0.5));
    final rgba = await finish(commands, color);
    final mixed = at(rgba, 16, 16);
    expect(mixed[0], closeTo(128, 2));
    expect(mixed[1], 0);
    expect(mixed[2], closeTo(128, 2));
  });

  test('state set in one pass does not reach the next', () async {
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final first = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: Vector4(0, 0, 1, 1)),
      ),
    );
    first.setColorBlendEnable(true);
    first.setCullMode(CullMode.frontFace);
    first.setScissor(Scissor(x: 0, y: 0, width: 1, height: 1));
    drawFlat(first, everything, Vector4(1, 0, 0, 0.5));
    final second = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, loadAction: LoadAction.load),
      ),
    );
    drawFlat(second, everything, Vector4(0, 1, 0, 0.5));
    final rgba = await finish(commands, color);
    // Unblended, unculled and unclipped, so the second draw replaces all.
    // Half alpha lands between two steps, and GPUs round it either way.
    expect(at(rgba, 20, 20), [0, 255, 0, anyOf(127, 128)]);
  });

  test('a scissor clips from the top left and past the edge', () async {
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: black),
      ),
    );
    pass.setScissor(Scissor(x: 16, y: 0, width: 400, height: 8));
    drawFlat(pass, everything, red);
    final rgba = await finish(commands, color);
    expect(at(rgba, 20, 4), [255, 0, 0, 255]);
    expect(at(rgba, 4, 4), [0, 0, 0, 255]);
    expect(at(rgba, 20, 20), [0, 0, 0, 255]);
  });

  test('a multisampled pass resolves partial coverage', () async {
    final resolved = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final samples = gpu.createTexture(
      StorageMode.deviceTransient,
      _size,
      _size,
      sampleCount: 4,
      enableShaderReadUsage: false,
    );
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(
          texture: samples,
          resolveTexture: resolved,
          clearValue: black,
          storeAction: StoreAction.multisampleResolve,
        ),
      ),
    );
    // The diagonal edge crosses pixels, which then hold a partial red.
    drawFlat(pass, [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1)], red);
    final rgba = await finish(commands, resolved);
    final partial = <int>{};
    for (var i = 0; i < _size; i++) {
      partial.add(at(rgba, i, i)[0]);
    }
    expect(partial.any((value) => value > 0 && value < 255), isTrue);
  });

  test('indexed draws read 16 and 32 bit indices at an offset', () async {
    for (final type in IndexType.values) {
      final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
      final commands = gpu.createCommandBuffer();
      final pass = commands.createRenderPass(
        RenderTarget.singleColor(
          ColorAttachment(texture: color, clearValue: black),
        ),
      );
      pass.bindPipeline(flat);
      pass.bindVertexBuffer(
        corners([
          Vector2(-1, -1),
          Vector2(1, -1),
          Vector2(-1, 1),
          Vector2(1, 1),
        ], red),
      );
      pass.bindUniform(
        flatVertex.getUniformSlot('FrameInfo'),
        view(Matrix4.identity().storage),
      );
      pass.bindUniform(
        flatFragment.getUniformSlot('FragInfo'),
        view(Float32List.fromList([1, 1, 1, 1])),
      );
      // Two unused indices come first, so the offset has to be honored.
      final indices = [0, 0, 0, 1, 2, 2, 1, 3];
      final TypedData data = type == IndexType.int16
          ? Uint16List.fromList(indices)
          : Uint32List.fromList(indices);
      final skipped = 2 * (type == IndexType.int16 ? 2 : 4);
      final buffer = gpu.createDeviceBufferWithCopy(ByteData.sublistView(data));
      pass.bindIndexBuffer(
        BufferView(
          buffer,
          offsetInBytes: skipped,
          lengthInBytes: data.lengthInBytes - skipped,
        ),
        type,
      );
      pass.drawIndexed(6);
      final rgba = await finish(commands, color);
      expect(at(rgba, 4, 4), [255, 0, 0, 255], reason: '$type');
      expect(at(rgba, 28, 28), [255, 0, 0, 255], reason: '$type');
    }
  });

  test('a texture samples with its first row at the top', () async {
    final source = gpu.createTexture(
      StorageMode.hostVisible,
      2,
      2,
      enableRenderTargetUsage: false,
    );
    // Red and green on the top row, blue and white below.
    source.overwrite(
      ByteData.sublistView(
        Uint8List.fromList([
          255, 0, 0, 255, 0, 255, 0, 255, //
          0, 0, 255, 255, 255, 255, 255, 255,
        ]),
      ),
    );
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: black),
      ),
    );
    pass.bindPipeline(textured);
    // Position then UV. Clip space up is UV zero.
    pass.bindVertexBuffer(
      view(
        Float32List.fromList([
          -1, 1, 0, 0, //
          1, 1, 1, 0, //
          -1, -1, 0, 1, //
          1, -1, 1, 1,
        ]),
      ),
    );
    pass.bindTexture(texturedFragment.getUniformSlot('source'), source);
    pass.setPrimitiveType(PrimitiveType.triangleStrip);
    pass.draw(4);
    final rgba = await finish(commands, color);
    expect(at(rgba, 8, 8), [255, 0, 0, 255]);
    expect(at(rgba, 24, 8), [0, 255, 0, 255]);
    expect(at(rgba, 8, 24), [0, 0, 255, 255]);
    expect(at(rgba, 24, 24), [255, 255, 255, 255]);
  });

  test('a buffer copies into a texture region after earlier passes', () async {
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: black),
      ),
    );
    drawFlat(pass, everything, red);
    final texels = Uint8List(4 * 4 * 4);
    for (var i = 0; i < texels.length; i += 4) {
      texels.setAll(i, [0, 255, 0, 255]);
    }
    commands.copyBufferToTexture(
      view(texels),
      TextureRegion(color, x: 8, y: 2, width: 4, height: 4),
    );
    final rgba = await finish(commands, color);
    expect(at(rgba, 9, 3), [0, 255, 0, 255]);
    expect(at(rgba, 20, 20), [255, 0, 0, 255]);
  });

  test('an unbound uniform block reads zeros', () async {
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: Vector4(0, 0, 1, 1)),
      ),
    );
    pass.bindPipeline(flat);
    pass.bindVertexBuffer(corners(everything, red));
    pass.bindUniform(
      flatVertex.getUniformSlot('FrameInfo'),
      view(Matrix4.identity().storage),
    );
    // The fragment tint is left unbound, so the color is multiplied by zero.
    pass.draw(3);
    expect(at(await finish(commands, color), 16, 16), [0, 0, 0, 0]);
  });

  test('an unbound texture reads opaque black, and clearing unbinds', () async {
    final white =
        gpu.createTexture(
          StorageMode.hostVisible,
          1,
          1,
          enableRenderTargetUsage: false,
        )..overwrite(
          ByteData.sublistView(Uint8List.fromList([255, 255, 255, 255])),
        );
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: Vector4(0, 0, 1, 1)),
      ),
    );
    pass.bindPipeline(textured);
    pass.bindVertexBuffer(
      view(
        Float32List.fromList([
          -1, 1, 0, 0, //
          1, 1, 1, 0, //
          -1, -1, 0, 1, //
          1, -1, 1, 1,
        ]),
      ),
    );
    pass.setPrimitiveType(PrimitiveType.triangleStrip);
    pass.bindTexture(texturedFragment.getUniformSlot('source'), white);
    pass.setScissor(Scissor(x: 0, y: 0, width: 16, height: _size));
    pass.draw(4);
    pass.clearBindings();
    pass.bindVertexBuffer(
      view(
        Float32List.fromList([
          -1, 1, 0, 0, //
          1, 1, 1, 0, //
          -1, -1, 0, 1, //
          1, -1, 1, 1,
        ]),
      ),
    );
    pass.setScissor(Scissor(x: 16, y: 0, width: 16, height: _size));
    pass.draw(4);
    final rgba = await finish(commands, color);
    expect(at(rgba, 8, 16), [255, 255, 255, 255]);
    expect(at(rgba, 24, 16), [0, 0, 0, 255]);
  });

  test('a released buffer fails the submit and spares the device', () async {
    final color = gpu.createTexture(StorageMode.devicePrivate, _size, _size);
    final commands = gpu.createCommandBuffer();
    final pass = commands.createRenderPass(
      RenderTarget.singleColor(ColorAttachment(texture: color)),
    );
    final vertices = corners(everything, red);
    pass.bindPipeline(flat);
    pass.bindVertexBuffer(vertices);
    backend.host.releaseBuffer(vertices.buffer);
    expect(commands.submit, throwsStateError);
    // The device still works afterwards.
    final again = gpu.createCommandBuffer();
    final next = again.createRenderPass(
      RenderTarget.singleColor(
        ColorAttachment(texture: color, clearValue: black),
      ),
    );
    drawFlat(next, everything, green);
    expect(at(await finish(again, color), 16, 16), [0, 255, 0, 255]);
  });
}
