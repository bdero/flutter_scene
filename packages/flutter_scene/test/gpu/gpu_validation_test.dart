// The checks the WebGL2 and WebGPU backends share, one test per rule. Pure
// Dart, so it runs on the VM and in the browser jobs alike.
//
// ignore_for_file: implementation_imports
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
import 'package:scene_core/src/gpu/shared/gpu_validation.dart';
import 'package:scene_core/src/gpu/shared/gpu_validation_targets.dart';

/// Matches a refusal of [operation] whose message holds every one of [parts].
Matcher refuses(String operation, List<String> parts) => throwsA(
  isA<GpuValidationError>()
      .having((e) => e.operation, 'operation', operation)
      .having(
        (e) => '${e.message}',
        'message',
        allOf([
          startsWith('$operation '),
          for (final part in parts) contains(part),
        ]),
      ),
);

void createTexture({
  int width = 4,
  int height = 4,
  int layerCount = 1,
  int mipLevelCount = 1,
  int sampleCount = 1,
  bool array = false,
  bool volume = false,
  bool cube = false,
}) => GpuValidation.createTexture(
  width: width,
  height: height,
  layerCount: layerCount,
  mipLevelCount: mipLevelCount,
  sampleCount: sampleCount,
  array: array,
  volume: volume,
  cube: cube,
);

void overwriteTexture({
  int dataLengthInBytes = 64,
  int width = 4,
  int height = 4,
  int blockSize = 1,
  int bytesPerBlock = 4,
  int mipLevel = 0,
  int mipLevelCount = 3,
  int slice = 0,
  int sliceCount = 1,
  int sampleCount = 1,
  bool depthOrStencil = false,
}) => GpuValidation.overwriteTexture(
  dataLengthInBytes: dataLengthInBytes,
  width: width,
  height: height,
  blockSize: blockSize,
  bytesPerBlock: bytesPerBlock,
  mipLevel: mipLevel,
  mipLevelCount: mipLevelCount,
  slice: slice,
  sliceCount: sliceCount,
  sampleCount: sampleCount,
  depthOrStencil: depthOrStencil,
);

// An 8 x 8 RGBA8 texture of 3 levels and 2 slices, copied from a 512-byte
// buffer.
void copyBufferToTexture({
  String format = 'r8g8b8a8UNormInt',
  bool uncompressedColor = true,
  int sampleCount = 1,
  int x = 0,
  int y = 0,
  int width = -1,
  int height = -1,
  int mipLevel = 0,
  int slice = 0,
  int sourceOffsetInBytes = 0,
  int sourceLengthInBytes = 256,
  int sourceBufferSizeInBytes = 512,
}) => GpuValidation.copyBufferToTexture(
  format: format,
  uncompressedColor: uncompressedColor,
  sampleCount: sampleCount,
  textureWidth: 8,
  textureHeight: 8,
  mipLevelCount: 3,
  sliceCount: 2,
  bytesPerTexel: 4,
  x: x,
  y: y,
  width: width,
  height: height,
  mipLevel: mipLevel,
  slice: slice,
  sourceOffsetInBytes: sourceOffsetInBytes,
  sourceLengthInBytes: sourceLengthInBytes,
  sourceBufferSizeInBytes: sourceBufferSizeInBytes,
);

void renderPassAttachment({
  int colorIndex = 0,
  int mipLevel = 0,
  int mipLevelCount = 1,
  int slice = 0,
  int sliceCount = 1,
  bool? depthOrStencilFormat,
}) => GpuValidation.renderPassAttachment(
  colorIndex: colorIndex,
  mipLevel: mipLevel,
  mipLevelCount: mipLevelCount,
  slice: slice,
  sliceCount: sliceCount,
  depthOrStencilFormat: depthOrStencilFormat ?? colorIndex < 0,
);

void renderPassResolve({
  int sampleCount = 4,
  int resolveSampleCount = 1,
  bool sameSize = true,
  bool sameFormat = true,
  bool storeActionResolves = true,
}) => GpuValidation.renderPassResolve(
  colorIndex: 1,
  sampleCount: sampleCount,
  resolveSampleCount: resolveSampleCount,
  sameSize: sameSize,
  sameFormat: sameFormat,
  storeActionResolves: storeActionResolves,
);

// A 64-byte block in a 1024-byte buffer, on a 256-byte alignment.
void bindUniform({
  int offsetInBytes = 0,
  int lengthInBytes = 64,
  int bufferSizeInBytes = 1024,
  int blockSizeInBytes = 64,
}) => GpuValidation.bindUniform(
  name: 'FrameInfo',
  offsetInBytes: offsetInBytes,
  lengthInBytes: lengthInBytes,
  bufferSizeInBytes: bufferSizeInBytes,
  offsetAlignment: 256,
  blockSizeInBytes: blockSizeInBytes,
);

void bindTexture({
  int sampleCount = 1,
  bool shaderReadable = true,
  bool passAttachment = false,
}) => GpuValidation.bindTexture(
  name: 'albedo',
  sampleCount: sampleCount,
  shaderReadable: shaderReadable,
  passAttachment: passAttachment,
);

void drawVertexRange({
  int count = 6,
  bool perInstance = false,
  int strideInBytes = 16,
  int elementSizeInBytes = 16,
  int availableBytes = 96,
}) => GpuValidation.drawVertexRange(
  slot: 2,
  count: count,
  perInstance: perInstance,
  strideInBytes: strideInBytes,
  elementSizeInBytes: elementSizeInBytes,
  availableBytes: availableBytes,
);

void readTexture({
  int mipLevel = 0,
  int slice = 0,
  int sampleCount = 1,
  bool depth = false,
}) => GpuValidation.readTexture(
  mipLevel: mipLevel,
  mipLevelCount: 3,
  slice: slice,
  sliceCount: 6,
  sampleCount: sampleCount,
  depth: depth,
);

final class _Buffer extends gpu.DeviceBuffer {
  _Buffer(this.sizeInBytes);

  @override
  final int sizeInBytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Texture extends gpu.Texture {
  _Texture({
    this.width = 8,
    this.height = 8,
    this.format = gpu.PixelFormat.r8g8b8a8UNormInt,
    this.sampleCount = 1,
    this.mipLevelCount = 1,
    this.sliceCount = 1,
  });

  @override
  final int width;
  @override
  final int height;
  @override
  final gpu.PixelFormat format;
  @override
  final int sampleCount;
  @override
  final int mipLevelCount;
  @override
  final int sliceCount;
  @override
  int get bytesPerTexel => 4;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

_Texture _depth({int width = 8, int height = 8, int sampleCount = 1}) =>
    _Texture(
      width: width,
      height: height,
      sampleCount: sampleCount,
      format: gpu.PixelFormat.d24UnormS8Uint,
    );

void main() {
  test('a refusal is an ArgumentError and an Exception', () {
    final error = GpuValidationError('createTexture', 'needs a size.');
    expect(error, isA<ArgumentError>());
    expect(error, isA<Exception>());
    expect(error.operation, 'createTexture');
    expect('$error', 'createTexture needs a size.');
  });

  group('createTexture', () {
    test('takes a sample count of 1 or 4', () {
      createTexture();
      createTexture(sampleCount: 4);
      expect(
        () => createTexture(sampleCount: 2),
        refuses('createTexture', ['sampleCount of 1 or 4', 'not 2']),
      );
      expect(
        () => createTexture(sampleCount: 0),
        refuses('createTexture', ['not 0']),
      );
    });

    test('takes layers only for a 2D array or 3D texture', () {
      createTexture(layerCount: 6, array: true);
      createTexture(layerCount: 6, volume: true);
      expect(
        () => createTexture(layerCount: 3),
        refuses('createTexture', ['layerCount of 1', 'not 3']),
      );
      expect(
        () => createTexture(layerCount: 0, array: true),
        refuses('createTexture', ['layerCount', 'not 0']),
      );
    });

    test('holds the mip count to the longest side', () {
      createTexture(mipLevelCount: 3);
      createTexture(width: 8, height: 2, mipLevelCount: 4);
      createTexture(width: 1, height: 1);
      // A volume counts its depth, an array does not count its layers.
      createTexture(
        width: 2,
        height: 2,
        layerCount: 8,
        mipLevelCount: 4,
        volume: true,
      );
      expect(
        () => createTexture(mipLevelCount: 4),
        refuses('createTexture', ['mipLevelCount in [1, 3]', 'not 4']),
      );
      expect(
        () => createTexture(mipLevelCount: 0),
        refuses('createTexture', ['mipLevelCount in [1, 3]', 'not 0']),
      );
      expect(
        () => createTexture(
          width: 2,
          height: 2,
          layerCount: 8,
          mipLevelCount: 3,
          array: true,
        ),
        refuses('createTexture', ['mipLevelCount in [1, 2]', 'not 3']),
      );
    });

    test('takes a square cube', () {
      createTexture(cube: true, mipLevelCount: 3);
      expect(
        () => createTexture(width: 4, height: 8, cube: true),
        refuses('createTexture', ['square cube', '4 x 8']),
      );
    });

    test('multisamples a plain 2D texture only', () {
      createTexture(sampleCount: 4);
      for (final layered in [
        () => createTexture(sampleCount: 4, cube: true),
        () => createTexture(sampleCount: 4, array: true, layerCount: 2),
        () => createTexture(sampleCount: 4, volume: true, layerCount: 2),
      ]) {
        expect(
          layered,
          refuses('createTexture', ['cannot multisample', 'sampleCount 4']),
        );
      }
    });

    test('gives a multisampled texture one mip level', () {
      createTexture(sampleCount: 4, mipLevelCount: 1);
      expect(
        () => createTexture(sampleCount: 4, mipLevelCount: 2),
        refuses('createTexture', [
          'mipLevelCount of 1 for a multisampled texture',
          'not 2',
        ]),
      );
    });
  });

  group('Texture.overwrite', () {
    test('writes a single-sample texture only', () {
      overwriteTexture();
      expect(
        () => overwriteTexture(sampleCount: 4),
        refuses('Texture.overwrite', ['single-sample', '4 samples']),
      );
    });

    test('writes no depth or stencil texture', () {
      expect(
        () => overwriteTexture(depthOrStencil: true),
        refuses('Texture.overwrite', ['depth or stencil']),
      );
    });

    test('takes a mip level the texture has', () {
      overwriteTexture(mipLevel: 2, dataLengthInBytes: 4);
      expect(
        () => overwriteTexture(mipLevel: 3, dataLengthInBytes: 4),
        refuses('Texture.overwrite', ['mipLevel in [0, 3)', 'not 3']),
      );
      expect(
        () => overwriteTexture(mipLevel: -1),
        refuses('Texture.overwrite', ['not -1']),
      );
    });

    test('takes a slice the texture has', () {
      overwriteTexture(slice: 5, sliceCount: 6);
      expect(
        () => overwriteTexture(slice: 6, sliceCount: 6),
        refuses('Texture.overwrite', ['slice in [0, 6)', 'not 6']),
      );
    });

    test('takes exactly the bytes of the level in its format', () {
      overwriteTexture(mipLevel: 1, dataLengthInBytes: 16);
      // A 6 x 6 texture of 8-byte 4 x 4 blocks rounds up to 2 x 2 blocks.
      overwriteTexture(
        width: 6,
        height: 6,
        blockSize: 4,
        bytesPerBlock: 8,
        dataLengthInBytes: 32,
      );
      expect(
        () => overwriteTexture(dataLengthInBytes: 60),
        refuses('Texture.overwrite', ['needs 64 bytes', 'not 60']),
      );
      expect(
        () => overwriteTexture(mipLevel: 1, dataLengthInBytes: 64),
        refuses('Texture.overwrite', ['16 bytes for mip level 1', 'not 64']),
      );
      expect(
        () => overwriteTexture(
          width: 6,
          height: 6,
          blockSize: 4,
          bytesPerBlock: 8,
          dataLengthInBytes: 18,
        ),
        refuses('Texture.overwrite', ['needs 32 bytes', 'not 18']),
      );
    });
  });

  group('createDeviceBuffer', () {
    test('has no transient storage', () {
      GpuValidation.createDeviceBuffer(sizeInBytes: 16, transient: false);
      expect(
        () =>
            GpuValidation.createDeviceBuffer(sizeInBytes: 16, transient: true),
        refuses('createDeviceBuffer', ['deviceTransient']),
      );
    });

    test('takes no negative size', () {
      GpuValidation.createDeviceBuffer(sizeInBytes: 0, transient: false);
      expect(
        () =>
            GpuValidation.createDeviceBuffer(sizeInBytes: -8, transient: false),
        refuses('createDeviceBuffer', ['size of 0 or more', 'not -8']),
      );
    });
  });

  group('DeviceBuffer.overwrite', () {
    test('writes a host-visible buffer only', () {
      GpuValidation.writeBuffer(destinationOffsetInBytes: 4, hostVisible: true);
      expect(
        () => GpuValidation.writeBuffer(
          destinationOffsetInBytes: 4,
          hostVisible: false,
        ),
        refuses('DeviceBuffer.overwrite', ['hostVisible']),
      );
    });

    test('takes no negative offset', () {
      expect(
        () => GpuValidation.writeBuffer(
          destinationOffsetInBytes: -4,
          hostVisible: true,
        ),
        refuses('DeviceBuffer.overwrite', ['offset of 0 or more', 'not -4']),
      );
    });
  });

  group('copyBufferToTexture', () {
    test('copies into an uncompressed color format only', () {
      copyBufferToTexture();
      expect(
        () => copyBufferToTexture(
          format: 'bc1RGBAUNormInt',
          uncompressedColor: false,
        ),
        refuses('copyBufferToTexture', [
          'uncompressed color formats only',
          'bc1RGBAUNormInt',
        ]),
      );
    });

    test('copies into a single-sample texture only', () {
      expect(
        () => copyBufferToTexture(sampleCount: 4),
        refuses('copyBufferToTexture', ['single-sample', '4 samples']),
      );
    });

    test('takes a mip level and slice the texture has', () {
      copyBufferToTexture(mipLevel: 2, slice: 1, sourceLengthInBytes: 16);
      expect(
        () => copyBufferToTexture(mipLevel: 3),
        refuses('copyBufferToTexture', ['mipLevel in [0, 3)', 'not 3']),
      );
      expect(
        () => copyBufferToTexture(slice: 2),
        refuses('copyBufferToTexture', ['slice in [0, 2)', 'not 2']),
      );
    });

    test('keeps the region inside the mip level', () {
      copyBufferToTexture(x: 4, y: 4, width: 4, height: 4);
      // -1 spans the rest of the level from the origin.
      copyBufferToTexture(x: 6, y: 6, sourceLengthInBytes: 16);
      copyBufferToTexture(mipLevel: 1, width: 4, height: 4);
      expect(
        () => copyBufferToTexture(x: 5, width: 4, height: 4),
        refuses('copyBufferToTexture', [
          'inside the 8 x 8 mip level 0',
          '(5, 0, 4, 4)',
        ]),
      );
      expect(
        () => copyBufferToTexture(mipLevel: 1, width: 8, height: 4),
        refuses('copyBufferToTexture', ['inside the 4 x 4 mip level 1']),
      );
      expect(
        () => copyBufferToTexture(x: -1),
        refuses('copyBufferToTexture', ['(-1, 0, -1, -1)']),
      );
      expect(
        () => copyBufferToTexture(width: 0),
        refuses('copyBufferToTexture', ['(0, 0, 0, -1)']),
      );
      expect(
        () => copyBufferToTexture(height: -2),
        refuses('copyBufferToTexture', ['(0, 0, -1, -2)']),
      );
      expect(
        () => copyBufferToTexture(x: 8),
        refuses('copyBufferToTexture', ['(8, 0, -1, -1)']),
      );
    });

    test('takes a source that holds the region and sits in its buffer', () {
      copyBufferToTexture(sourceOffsetInBytes: 256, sourceLengthInBytes: 256);
      // A view longer than the region is fine.
      copyBufferToTexture(width: 2, height: 2, sourceLengthInBytes: 256);
      expect(
        () => copyBufferToTexture(sourceLengthInBytes: 252),
        refuses('copyBufferToTexture', ['needs 256 bytes', 'length 252']),
      );
      expect(
        () => copyBufferToTexture(sourceOffsetInBytes: 260),
        refuses('copyBufferToTexture', ['512-byte buffer', 'offset 260']),
      );
      expect(
        () => copyBufferToTexture(sourceOffsetInBytes: -4),
        refuses('copyBufferToTexture', ['offset -4']),
      );
    });

    test('takes a source offset on a texel boundary', () {
      copyBufferToTexture(sourceOffsetInBytes: 8);
      expect(
        () => copyBufferToTexture(sourceOffsetInBytes: 6),
        refuses('copyBufferToTexture', [
          'multiple of the 4-byte texel',
          'not 6',
        ]),
      );
    });
  });

  test('createRenderPipeline takes a vertex then a fragment shader', () {
    GpuValidation.createRenderPipeline(
      vertexShaderStage: 'vertex',
      fragmentShaderStage: 'fragment',
    );
    expect(
      () => GpuValidation.createRenderPipeline(
        vertexShaderStage: 'fragment',
        fragmentShaderStage: 'vertex',
      ),
      refuses('createRenderPipeline', [
        'a fragment shader then a vertex shader',
      ]),
    );
    expect(
      () => GpuValidation.createRenderPipeline(
        vertexShaderStage: 'compute',
        fragmentShaderStage: 'compute',
      ),
      refuses('createRenderPipeline', ['compute']),
    );
  });

  group('createRenderPass', () {
    test('needs a color attachment', () {
      GpuValidation.renderPassColorCount(1);
      expect(
        () => GpuValidation.renderPassColorCount(0),
        refuses('createRenderPass', ['at least one color attachment']),
      );
    });

    test('takes a color format for color and a depth format for depth', () {
      renderPassAttachment();
      renderPassAttachment(colorIndex: -1);
      expect(
        () => renderPassAttachment(colorIndex: 2, depthOrStencilFormat: true),
        refuses('createRenderPass', ['color format', 'color attachment 2']),
      );
      expect(
        () => renderPassAttachment(colorIndex: -1, depthOrStencilFormat: false),
        refuses('createRenderPass', [
          'depth or stencil format',
          'the depth-stencil attachment',
        ]),
      );
    });

    test('renders into a mip level and slice the texture has', () {
      renderPassAttachment(mipLevel: 2, mipLevelCount: 3);
      renderPassAttachment(slice: 5, sliceCount: 6);
      expect(
        () => renderPassAttachment(mipLevel: 3, mipLevelCount: 3),
        refuses('createRenderPass', [
          'mipLevel in [0, 3)',
          'color attachment 0',
          'not 3',
        ]),
      );
      expect(
        () => renderPassAttachment(colorIndex: 1, slice: 6, sliceCount: 6),
        refuses('createRenderPass', [
          'slice in [0, 6)',
          'color attachment 1',
          'not 6',
        ]),
      );
    });

    void shape({
      int colorIndex = 1,
      int width = 8,
      int height = 8,
      int sampleCount = 4,
    }) => GpuValidation.renderPassAttachmentShape(
      colorIndex: colorIndex,
      width: width,
      height: height,
      sampleCount: sampleCount,
      passWidth: 8,
      passHeight: 8,
      passSampleCount: 4,
    );

    test('renders every attachment at one size', () {
      shape();
      expect(
        () => shape(colorIndex: -1, width: 4, height: 8),
        refuses('createRenderPass', [
          'one size',
          'the depth-stencil attachment is 4 x 8',
          'color attachment 0 is 8 x 8',
        ]),
      );
    });

    test('renders every attachment at one sample count', () {
      expect(
        () => shape(sampleCount: 1),
        refuses('createRenderPass', [
          'share a sample count',
          'color attachment 1 has 1',
          'color attachment 0 has 4',
        ]),
      );
    });

    test('resolves a multisampled attachment only', () {
      renderPassResolve();
      expect(
        () => renderPassResolve(sampleCount: 1),
        refuses('createRenderPass', [
          'multisampled texture for color attachment 1',
          '1 sample',
        ]),
      );
    });

    test('resolves into a single-sample texture', () {
      expect(
        () => renderPassResolve(resolveSampleCount: 4),
        refuses('createRenderPass', ['single-sample resolve', '4 samples']),
      );
    });

    test('resolves into a texture of the same size and format', () {
      expect(
        () => renderPassResolve(sameSize: false),
        refuses('createRenderPass', ["match its texture's size"]),
      );
      expect(
        () => renderPassResolve(sameFormat: false),
        refuses('createRenderPass', ["match its texture's format"]),
      );
    });

    test('resolves with a resolving store action', () {
      expect(
        () => renderPassResolve(storeActionResolves: false),
        refuses('createRenderPass', ['resolving store action']),
      );
    });
  });

  test('setScissor takes no negative value', () {
    // Past the target is fine, both backends clip it.
    GpuValidation.setScissor(x: 2, y: 0, width: 4096, height: 4096);
    expect(
      () => GpuValidation.setScissor(x: 0, y: -2, width: 4, height: 4),
      refuses('setScissor', ['(0, -2, 4, 4)']),
    );
    expect(
      () => GpuValidation.setScissor(x: 0, y: 0, width: -4, height: 4),
      refuses('setScissor', ['(0, 0, -4, 4)']),
    );
  });

  test('setViewport takes no negative value', () {
    GpuValidation.setViewport(x: 0, y: 0, width: 64, height: 64);
    expect(
      () => GpuValidation.setViewport(x: -1, y: 0, width: 4, height: 4),
      refuses('setViewport', ['(-1, 0, 4, 4)']),
    );
    expect(
      () => GpuValidation.setViewport(x: 0, y: 0, width: 4, height: -1),
      refuses('setViewport', ['(0, 0, 4, -1)']),
    );
  });

  test('bindVertexBuffer takes a view inside its buffer', () {
    void bind(int offset, int length) => GpuValidation.bindVertexBuffer(
      slot: 0,
      offsetInBytes: offset,
      lengthInBytes: length,
      bufferSizeInBytes: 96,
    );
    bind(0, 96);
    bind(96, 0);
    expect(
      () => bind(64, 48),
      refuses('bindVertexBuffer', [
        '96-byte buffer',
        'offset 64 with length 48',
      ]),
    );
    expect(() => bind(-16, 32), refuses('bindVertexBuffer', ['offset -16']));
  });

  group('bindIndexBuffer', () {
    void bind(int offset, int length, int indexSize) =>
        GpuValidation.bindIndexBuffer(
          offsetInBytes: offset,
          lengthInBytes: length,
          bufferSizeInBytes: 24,
          indexSizeInBytes: indexSize,
        );

    test('takes a view inside its buffer', () {
      bind(0, 24, 2);
      expect(
        () => bind(16, 12, 4),
        refuses('bindIndexBuffer', [
          '24-byte buffer',
          'offset 16 with length 12',
        ]),
      );
    });

    test('takes an offset on an index boundary', () {
      bind(6, 12, 2);
      bind(8, 12, 4);
      expect(
        () => bind(6, 12, 4),
        refuses('bindIndexBuffer', ['multiple of the 4-byte index', 'not 6']),
      );
      expect(
        () => bind(3, 12, 2),
        refuses('bindIndexBuffer', ['multiple of the 2-byte index', 'not 3']),
      );
    });
  });

  group('bindUniform', () {
    test('takes a view inside its buffer', () {
      bindUniform();
      expect(
        () => bindUniform(offsetInBytes: 768, lengthInBytes: 512),
        refuses('bindUniform', [
          '1024-byte buffer',
          'offset 768 with length 512',
        ]),
      );
    });

    test('takes an offset on the uniform alignment', () {
      bindUniform(offsetInBytes: 512);
      expect(
        () => bindUniform(offsetInBytes: 64),
        refuses('bindUniform', [
          'minimumUniformByteAlignment (256)',
          'not 64',
          'HostBuffer',
        ]),
      );
      // The check a backend repeats at the draw.
      GpuValidation.uniformOffsetAlignment(
        offsetInBytes: 512,
        offsetAlignment: 256,
      );
      expect(
        () => GpuValidation.uniformOffsetAlignment(
          offsetInBytes: 100,
          offsetAlignment: 32,
        ),
        refuses('bindUniform', ['minimumUniformByteAlignment (32)', 'not 100']),
      );
    });

    test('needs the block the shader declares to fit in the buffer', () {
      // A buffer that ends where the block ends.
      bindUniform(offsetInBytes: 768, blockSizeInBytes: 256);
      // A view shorter than the block reads on into the buffer.
      bindUniform(lengthInBytes: 16, blockSizeInBytes: 28);
      // An unknown block size holds nothing.
      bindUniform(
        bufferSizeInBytes: 16,
        lengthInBytes: 16,
        blockSizeInBytes: 0,
      );
      expect(
        () => bindUniform(
          bufferSizeInBytes: 60,
          lengthInBytes: 60,
          blockSizeInBytes: 64,
        ),
        refuses('bindUniform', [
          '64 bytes for the uniform block "FrameInfo"',
          'holds 60 from offset 0',
        ]),
      );
      expect(
        () => bindUniform(
          offsetInBytes: 768,
          lengthInBytes: 16,
          blockSizeInBytes: 272,
        ),
        refuses('bindUniform', ['272 bytes', 'holds 256 from offset 768']),
      );
    });
  });

  group('bindTexture', () {
    test('samples a single-sample texture only', () {
      bindTexture();
      expect(
        () => bindTexture(sampleCount: 4),
        refuses('bindTexture', ['"albedo"', '4 samples', 'resolve texture']),
      );
    });

    test('samples a shader-readable texture only', () {
      expect(
        () => bindTexture(shaderReadable: false),
        refuses('bindTexture', ['enableShaderReadUsage', '"albedo"']),
      );
    });

    test('samples no attachment of the open pass', () {
      expect(
        () => bindTexture(passAttachment: true),
        refuses('bindTexture', [
          '"albedo"',
          'while the open render pass draws into it',
        ]),
      );
    });
  });

  test('draw takes no negative count', () {
    GpuValidation.draw(vertexCount: 0, instanceCount: 0);
    GpuValidation.draw(vertexCount: 6, instanceCount: 2);
    expect(
      () => GpuValidation.draw(vertexCount: -3, instanceCount: 1),
      refuses('draw', ['vertexCount of 0 or more', 'not -3']),
    );
    expect(
      () => GpuValidation.draw(vertexCount: 3, instanceCount: -1),
      refuses('draw', ['instanceCount of 0 or more', 'not -1']),
    );
  });

  test('drawIndexed takes no negative count', () {
    GpuValidation.drawIndexed(indexCount: 6, instanceCount: 1);
    expect(
      () => GpuValidation.drawIndexed(indexCount: -6, instanceCount: 1),
      refuses('drawIndexed', ['indexCount of 0 or more', 'not -6']),
    );
    expect(
      () => GpuValidation.drawIndexed(indexCount: 6, instanceCount: -2),
      refuses('drawIndexed', ['instanceCount of 0 or more', 'not -2']),
    );
  });

  group('draw', () {
    test('reads its vertices from inside the bound buffer', () {
      drawVertexRange();
      // The last element need not fill its stride.
      drawVertexRange(elementSizeInBytes: 12, availableBytes: 92);
      drawVertexRange(count: 0, availableBytes: 0);
      // A zero stride means different things per backend, so is not held.
      drawVertexRange(strideInBytes: 0, availableBytes: 16);
      expect(
        () => drawVertexRange(count: 7),
        refuses('draw', [
          'reads 112 bytes',
          'slot 2',
          '7 vertices of 16 bytes',
          '96 remain',
        ]),
      );
      expect(
        () => drawVertexRange(availableBytes: 95),
        refuses('draw', ['reads 96 bytes', '95 remain']),
      );
    });

    test('reads its instances from inside the bound buffer', () {
      drawVertexRange(perInstance: true, count: 6);
      expect(
        () => drawVertexRange(perInstance: true, count: 100),
        refuses('draw', ['100 instances of 16 bytes', '96 remain']),
      );
    });
  });

  test('drawIndexed reads its indices from inside the bound buffer', () {
    void range(int count, int indexSize) => GpuValidation.drawIndexRange(
      indexCount: count,
      indexSizeInBytes: indexSize,
      availableBytes: 12,
    );
    range(6, 2);
    range(3, 4);
    // Six 32-bit indices do not fit where six 16-bit ones do.
    expect(
      () => range(6, 4),
      refuses('drawIndexed', ['6 indices of 4 bytes (24 bytes)', '12 remain']),
    );
    expect(
      () => range(7, 2),
      refuses('drawIndexed', ['7 indices of 2 bytes (14 bytes)']),
    );
  });

  group('readBufferAsync', () {
    void read(int offset, int length) => GpuValidation.readBuffer(
      offsetInBytes: offset,
      lengthInBytes: length,
      bufferSizeInBytes: 64,
    );

    test('reads a range inside the buffer', () {
      read(0, 64);
      read(60, 4);
      expect(
        () => read(32, 40),
        refuses('readBufferAsync', ['64-byte buffer', '[32, 72)']),
      );
      expect(() => read(-4, 8), refuses('readBufferAsync', ['[-4, 4)']));
      expect(
        () => read(0, 0),
        refuses('readBufferAsync', ['length above 0', 'not 0']),
      );
    });

    test('reads from a 4-byte offset', () {
      GpuValidation.readBufferOffset(8);
      expect(
        () => GpuValidation.readBufferOffset(6),
        refuses('readBufferAsync', ['multiple of 4', 'not 6']),
      );
    });
  });

  group('readTextureAsync', () {
    test('reads a mip level and slice the texture has', () {
      readTexture(mipLevel: 2, slice: 5);
      expect(
        () => readTexture(mipLevel: 3),
        refuses('readTextureAsync', ['mipLevel in [0, 3)', 'not 3']),
      );
      expect(
        () => readTexture(slice: 6),
        refuses('readTextureAsync', ['slice in [0, 6)', 'not 6']),
      );
    });

    test('reads a single-sample color texture only', () {
      expect(
        () => readTexture(sampleCount: 4),
        refuses('readTextureAsync', ['single-sample', '4 samples']),
      );
      expect(
        () => readTexture(depth: true),
        refuses('readTextureAsync', ['depth texture']),
      );
    });
  });

  group('mip sizes', () {
    test('a level halves down to one texel', () {
      expect(GpuValidation.mipExtent(8, 0), 8);
      expect(GpuValidation.mipExtent(8, 2), 2);
      expect(GpuValidation.mipExtent(8, 9), 1);
      expect(GpuValidation.maxMipLevelCount(1), 1);
      expect(GpuValidation.maxMipLevelCount(5), 3);
      expect(GpuValidation.maxMipLevelCount(256), 9);
    });
  });

  group('validateRenderTarget', () {
    gpu.RenderTarget target(
      List<gpu.ColorAttachment> colors, {
      gpu.DepthStencilAttachment? depth,
    }) => gpu.RenderTarget(
      colorAttachments: colors,
      depthStencilAttachment: depth,
    );

    test('takes a target whose attachments agree', () {
      validateRenderTarget(
        target([
          gpu.ColorAttachment(
            texture: _Texture(width: 16, height: 16, mipLevelCount: 2),
            mipLevel: 1,
          ),
          gpu.ColorAttachment(texture: _Texture()),
        ], depth: gpu.DepthStencilAttachment(texture: _depth())),
      );
      validateRenderTarget(
        target([
          gpu.ColorAttachment(
            texture: _Texture(sampleCount: 4),
            resolveTexture: _Texture(),
            storeAction: gpu.StoreAction.multisampleResolve,
          ),
        ], depth: gpu.DepthStencilAttachment(texture: _depth(sampleCount: 4))),
      );
    });

    test('takes the last face of a cube', () {
      validateRenderTarget(
        target([
          gpu.ColorAttachment(texture: _Texture(sliceCount: 6), slice: 5),
        ]),
      );
      expect(
        () => validateRenderTarget(
          target([
            gpu.ColorAttachment(texture: _Texture(sliceCount: 6), slice: 6),
          ]),
        ),
        refuses('createRenderPass', ['slice in [0, 6)', 'not 6']),
      );
    });

    test('refuses a target with no color attachment', () {
      expect(
        () => validateRenderTarget(target(const [])),
        refuses('createRenderPass', ['at least one color attachment']),
      );
    });

    test('refuses a level or slice a texture lacks', () {
      expect(
        () => validateRenderTarget(
          target([gpu.ColorAttachment(texture: _Texture(), mipLevel: 1)]),
        ),
        refuses('createRenderPass', ['mipLevel in [0, 1)', 'not 1']),
      );
      expect(
        () => validateRenderTarget(
          target([
            gpu.ColorAttachment(texture: _Texture()),
          ], depth: gpu.DepthStencilAttachment(texture: _depth(), slice: 1)),
        ),
        refuses('createRenderPass', [
          'slice in [0, 1)',
          'the depth-stencil attachment',
        ]),
      );
    });

    test('refuses attachments of two sizes or sample counts', () {
      expect(
        () => validateRenderTarget(
          target([
            gpu.ColorAttachment(texture: _Texture()),
          ], depth: gpu.DepthStencilAttachment(texture: _depth(width: 4))),
        ),
        refuses('createRenderPass', ['one size', '4 x 8', '8 x 8']),
      );
      expect(
        () => validateRenderTarget(
          target([
            gpu.ColorAttachment(texture: _Texture(sampleCount: 4)),
            gpu.ColorAttachment(texture: _Texture()),
          ]),
        ),
        refuses('createRenderPass', ['share a sample count']),
      );
    });

    test('refuses a color format as depth and a depth format as color', () {
      expect(
        () => validateRenderTarget(
          target([gpu.ColorAttachment(texture: _depth())]),
        ),
        refuses('createRenderPass', ['color format', 'color attachment 0']),
      );
      expect(
        () => validateRenderTarget(
          target([
            gpu.ColorAttachment(texture: _Texture()),
          ], depth: gpu.DepthStencilAttachment(texture: _Texture())),
        ),
        refuses('createRenderPass', ['depth or stencil format']),
      );
    });

    test('refuses a resolve texture on a single-sample attachment', () {
      // Debug only, as on the native backend.
      var asserts = false;
      assert(asserts = true);
      if (!asserts) return;
      expect(
        () => validateRenderTarget(
          target([
            gpu.ColorAttachment(
              texture: _Texture(),
              resolveTexture: _Texture(),
              storeAction: gpu.StoreAction.multisampleResolve,
            ),
          ]),
        ),
        refuses('createRenderPass', ['multisampled texture']),
      );
    });

    test('knows the textures a pass draws into', () {
      final color = _Texture(sampleCount: 4);
      final resolve = _Texture();
      final depth = _depth(sampleCount: 4);
      final pass = target([
        gpu.ColorAttachment(texture: color, resolveTexture: resolve),
      ], depth: gpu.DepthStencilAttachment(texture: depth));
      expect(isRenderTargetAttachment(pass, color), isTrue);
      expect(isRenderTargetAttachment(pass, resolve), isTrue);
      expect(isRenderTargetAttachment(pass, depth), isTrue);
      expect(isRenderTargetAttachment(pass, _Texture()), isFalse);
    });
  });

  group('validateCopyBufferToTexture', () {
    gpu.BufferView view(int offset, int length, {int size = 512}) =>
        gpu.BufferView(
          _Buffer(size),
          offsetInBytes: offset,
          lengthInBytes: length,
        );

    test('takes a copy that fits', () {
      validateCopyBufferToTexture(view(0, 256), gpu.TextureRegion(_Texture()));
      validateCopyBufferToTexture(
        view(16, 16),
        gpu.TextureRegion(_Texture(), x: 2, y: 2, width: 2, height: 2),
      );
    });

    test('refuses a depth or compressed destination', () {
      expect(
        () => validateCopyBufferToTexture(
          view(0, 256),
          gpu.TextureRegion(_depth()),
        ),
        refuses('copyBufferToTexture', ['d24UnormS8Uint']),
      );
      expect(
        () => validateCopyBufferToTexture(
          view(0, 256),
          gpu.TextureRegion(
            _Texture(format: gpu.PixelFormat.etc2RGBA8UNormInt),
          ),
        ),
        refuses('copyBufferToTexture', ['etc2RGBA8UNormInt']),
      );
    });

    test('refuses a region, level or slice outside the texture', () {
      expect(
        () => validateCopyBufferToTexture(
          view(0, 256),
          gpu.TextureRegion(_Texture(), x: 6, width: 4, height: 4),
        ),
        refuses('copyBufferToTexture', ['inside the 8 x 8 mip level 0']),
      );
      expect(
        () => validateCopyBufferToTexture(
          view(0, 256),
          gpu.TextureRegion(_Texture(), mipLevel: 1),
        ),
        refuses('copyBufferToTexture', ['mipLevel in [0, 1)']),
      );
      expect(
        () => validateCopyBufferToTexture(
          view(0, 256),
          gpu.TextureRegion(_Texture(), slice: 1),
        ),
        refuses('copyBufferToTexture', ['slice in [0, 1)']),
      );
    });

    test('refuses a source that is short or outside its buffer', () {
      expect(
        () => validateCopyBufferToTexture(
          view(0, 128),
          gpu.TextureRegion(_Texture()),
        ),
        refuses('copyBufferToTexture', ['needs 256 bytes']),
      );
      expect(
        () => validateCopyBufferToTexture(
          view(0, 256, size: 128),
          gpu.TextureRegion(_Texture()),
        ),
        refuses('copyBufferToTexture', ['128-byte buffer']),
      );
    });
  });
}
