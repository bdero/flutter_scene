/// Argument checks the web backends share, so one mistake fails one way on
/// WebGL2 and WebGPU, before either calls the browser.
///
/// Each rule is one a backend enforces, the stricter where they differ, and
/// none refuses a call the native backend takes. WebGPU reports most of these
/// late through an error scope or drops the frame, and WebGL2 skips the draw
/// or misrenders, so neither says what went wrong.
///
/// Plain values in and out, so every rule runs without a GPU.
library;

/// A GPU call refused before any backend saw it.
///
/// An [Exception] as well, since the native backend throws one for the same
/// mistakes and the renderer's guards catch exactly that.
final class GpuValidationError extends ArgumentError implements Exception {
  GpuValidationError(this.operation, String problem)
    : super('$operation $problem');

  /// The call that was refused, such as `createTexture`.
  final String operation;

  @override
  String toString() => '$message';
}

/// One check per GPU operation. Each throws [GpuValidationError] naming the
/// operation and the value at fault.
///
/// The creation and upload checks always run. A backend wraps the ones on its
/// draw path in `assert`, so a release build pays nothing for them.
abstract final class GpuValidation {
  static Never _refuse(String operation, String problem) =>
      throw GpuValidationError(operation, problem);

  /// The side of a mip level whose base is [base] texels, at least 1.
  static int mipExtent(int base, int mipLevel) {
    final extent = base >> mipLevel;
    return extent < 1 ? 1 : extent;
  }

  /// The most mip levels a texture [longestSide] texels long can hold.
  static int maxMipLevelCount(int longestSide) =>
      longestSide < 1 ? 1 : longestSide.bitLength;

  /// The bytes one slice of a mip level holds, in whole blocks.
  static int mipLevelSizeInBytes({
    required int width,
    required int height,
    required int mipLevel,
    required int blockSize,
    required int bytesPerBlock,
  }) {
    final blocksX = (mipExtent(width, mipLevel) + blockSize - 1) ~/ blockSize;
    final blocksY = (mipExtent(height, mipLevel) + blockSize - 1) ~/ blockSize;
    return blocksX * blocksY * bytesPerBlock;
  }

  static void _mipLevel(String operation, int mipLevel, int mipLevelCount) {
    if (mipLevel >= 0 && mipLevel < mipLevelCount) return;
    _refuse(
      operation,
      'needs a mipLevel in [0, $mipLevelCount), not $mipLevel.',
    );
  }

  static void _slice(String operation, int slice, int sliceCount) {
    if (slice >= 0 && slice < sliceCount) return;
    _refuse(operation, 'needs a slice in [0, $sliceCount), not $slice.');
  }

  static void _singleSampled(String operation, int sampleCount) {
    if (sampleCount == 1) return;
    _refuse(
      operation,
      'needs a single-sample texture, not one with $sampleCount samples.',
    );
  }

  static void _viewInBuffer(
    String operation,
    int offsetInBytes,
    int lengthInBytes,
    int bufferSizeInBytes,
  ) {
    if (offsetInBytes >= 0 &&
        lengthInBytes >= 0 &&
        offsetInBytes + lengthInBytes <= bufferSizeInBytes) {
      return;
    }
    _refuse(
      operation,
      'needs a BufferView inside its $bufferSizeInBytes-byte buffer, not '
      'offset $offsetInBytes with length $lengthInBytes.',
    );
  }

  /// Sizes are checked against the device first, by
  /// `GpuContext.validateTextureSize`. [layerCount] is the depth of a
  /// [volume].
  static void createTexture({
    required int width,
    required int height,
    required int layerCount,
    required int mipLevelCount,
    required int sampleCount,
    required bool array,
    required bool volume,
    required bool cube,
  }) {
    const operation = 'createTexture';
    if (sampleCount != 1 && sampleCount != 4) {
      _refuse(operation, 'needs a sampleCount of 1 or 4, not $sampleCount.');
    }
    if (layerCount < 1 || (layerCount > 1 && !array && !volume)) {
      _refuse(
        operation,
        'needs a layerCount of 1 for a texture that is neither a 2D array '
        'nor 3D, not $layerCount.',
      );
    }
    var longest = width > height ? width : height;
    if (volume && layerCount > longest) longest = layerCount;
    final maxLevels = maxMipLevelCount(longest);
    if (mipLevelCount < 1 || mipLevelCount > maxLevels) {
      _refuse(
        operation,
        'needs a mipLevelCount in [1, $maxLevels] for a texture $longest '
        'texels long, not $mipLevelCount.',
      );
    }
    if (cube && width != height) {
      _refuse(operation, 'needs a square cube texture, not $width x $height.');
    }
    if (sampleCount == 1) return;
    if (array || volume || cube) {
      _refuse(
        operation,
        'cannot multisample a cube, 2D array or 3D texture (sampleCount '
        '$sampleCount).',
      );
    }
    if (mipLevelCount != 1) {
      _refuse(
        operation,
        'needs a mipLevelCount of 1 for a multisampled texture, not '
        '$mipLevelCount.',
      );
    }
  }

  /// [dataLengthInBytes] must fill one slice of [mipLevel] exactly.
  static void overwriteTexture({
    required int dataLengthInBytes,
    required int width,
    required int height,
    required int blockSize,
    required int bytesPerBlock,
    required int mipLevel,
    required int mipLevelCount,
    required int slice,
    required int sliceCount,
    required int sampleCount,
    required bool depthOrStencil,
  }) {
    const operation = 'Texture.overwrite';
    _singleSampled(operation, sampleCount);
    if (depthOrStencil) {
      _refuse(operation, 'cannot write a depth or stencil texture.');
    }
    _mipLevel(operation, mipLevel, mipLevelCount);
    _slice(operation, slice, sliceCount);
    final expected = mipLevelSizeInBytes(
      width: width,
      height: height,
      mipLevel: mipLevel,
      blockSize: blockSize,
      bytesPerBlock: bytesPerBlock,
    );
    if (dataLengthInBytes == expected) return;
    _refuse(
      operation,
      'needs $expected bytes for mip level $mipLevel, not $dataLengthInBytes.',
    );
  }

  static void createDeviceBuffer({
    required int sizeInBytes,
    required bool transient,
  }) {
    const operation = 'createDeviceBuffer';
    if (transient) {
      _refuse(operation, 'cannot use StorageMode.deviceTransient.');
    }
    if (sizeInBytes < 0) {
      _refuse(operation, 'needs a size of 0 or more, not $sizeInBytes.');
    }
  }

  /// A write past the end is not refused here. It returns false, as on the
  /// native backend.
  static void writeBuffer({
    required int destinationOffsetInBytes,
    required bool hostVisible,
  }) {
    const operation = 'DeviceBuffer.overwrite';
    if (!hostVisible) {
      _refuse(operation, 'needs a buffer with StorageMode.hostVisible.');
    }
    if (destinationOffsetInBytes < 0) {
      _refuse(
        operation,
        'needs a destination offset of 0 or more, not '
        '$destinationOffsetInBytes.',
      );
    }
  }

  /// [width] and [height] are the region as given, where -1 spans the rest of
  /// the level. The source holds tightly packed texels.
  static void copyBufferToTexture({
    required String format,
    required bool uncompressedColor,
    required int sampleCount,
    required int textureWidth,
    required int textureHeight,
    required int mipLevelCount,
    required int sliceCount,
    required int bytesPerTexel,
    required int x,
    required int y,
    required int width,
    required int height,
    required int mipLevel,
    required int slice,
    required int sourceOffsetInBytes,
    required int sourceLengthInBytes,
    required int sourceBufferSizeInBytes,
  }) {
    const operation = 'copyBufferToTexture';
    if (!uncompressedColor) {
      _refuse(
        operation,
        'supports uncompressed color formats only, not $format.',
      );
    }
    _singleSampled(operation, sampleCount);
    _mipLevel(operation, mipLevel, mipLevelCount);
    _slice(operation, slice, sliceCount);
    final levelWidth = mipExtent(textureWidth, mipLevel);
    final levelHeight = mipExtent(textureHeight, mipLevel);
    final regionWidth = width == -1 ? levelWidth - x : width;
    final regionHeight = height == -1 ? levelHeight - y : height;
    if (x < 0 ||
        y < 0 ||
        regionWidth <= 0 ||
        regionHeight <= 0 ||
        x + regionWidth > levelWidth ||
        y + regionHeight > levelHeight) {
      _refuse(
        operation,
        'needs a region inside the $levelWidth x $levelHeight mip level '
        '$mipLevel, not ($x, $y, $width, $height).',
      );
    }
    final needed = regionWidth * regionHeight * bytesPerTexel;
    if (sourceOffsetInBytes < 0 ||
        sourceLengthInBytes < needed ||
        sourceOffsetInBytes + sourceLengthInBytes > sourceBufferSizeInBytes) {
      _refuse(
        operation,
        'needs $needed bytes in a BufferView inside its '
        '$sourceBufferSizeInBytes-byte buffer, not offset '
        '$sourceOffsetInBytes with length $sourceLengthInBytes.',
      );
    }
    if (sourceOffsetInBytes % bytesPerTexel != 0) {
      _refuse(
        operation,
        'needs a BufferView offset that is a multiple of the '
        '$bytesPerTexel-byte texel, not $sourceOffsetInBytes.',
      );
    }
  }

  // TODO(gpu-validation-vertex-layout): check an explicit VertexLayout here
  // too. WebGPU refuses an unknown attribute name or a mistyped format when
  // the pipeline is created, where WebGL2 waits for the draw or reads the
  // wrong type, and WebGL2 alone caps a stride at 255 bytes.
  static void createRenderPipeline({
    required String vertexShaderStage,
    required String fragmentShaderStage,
  }) {
    if (vertexShaderStage == 'vertex' && fragmentShaderStage == 'fragment') {
      return;
    }
    _refuse(
      'createRenderPipeline',
      'needs a vertex shader then a fragment shader, not a '
          '$vertexShaderStage shader then a $fragmentShaderStage shader.',
    );
  }

  static void renderPassColorCount(int colorAttachmentCount) {
    if (colorAttachmentCount >= 1) return;
    _refuse('createRenderPass', 'needs at least one color attachment.');
  }

  static String _attachment(int colorIndex) => colorIndex < 0
      ? 'the depth-stencil attachment'
      : 'color attachment $colorIndex';

  /// The level and slice one attachment renders into. [colorIndex] is -1 for
  /// the depth-stencil attachment.
  static void renderPassAttachment({
    required int colorIndex,
    required int mipLevel,
    required int mipLevelCount,
    required int slice,
    required int sliceCount,
    required bool depthOrStencilFormat,
  }) {
    const operation = 'createRenderPass';
    final depthStencil = colorIndex < 0;
    if (depthOrStencilFormat != depthStencil) {
      _refuse(
        operation,
        'needs a ${depthStencil ? 'depth or stencil' : 'color'} format for '
        '${_attachment(colorIndex)}.',
      );
    }
    if (mipLevel < 0 || mipLevel >= mipLevelCount) {
      _refuse(
        operation,
        'needs a mipLevel in [0, $mipLevelCount) for '
        '${_attachment(colorIndex)}, not $mipLevel.',
      );
    }
    if (slice < 0 || slice >= sliceCount) {
      _refuse(
        operation,
        'needs a slice in [0, $sliceCount) for ${_attachment(colorIndex)}, '
        'not $slice.',
      );
    }
  }

  /// Every attachment renders at the size and sample count of the first. The
  /// sizes are those of the mip levels rendered into.
  static void renderPassAttachmentShape({
    required int colorIndex,
    required int width,
    required int height,
    required int sampleCount,
    required int passWidth,
    required int passHeight,
    required int passSampleCount,
  }) {
    const operation = 'createRenderPass';
    if (width != passWidth || height != passHeight) {
      _refuse(
        operation,
        'needs every attachment to render at one size, but '
        '${_attachment(colorIndex)} is $width x $height and color '
        'attachment 0 is $passWidth x $passHeight.',
      );
    }
    if (sampleCount != passSampleCount) {
      _refuse(
        operation,
        'needs every attachment to share a sample count, but '
        '${_attachment(colorIndex)} has $sampleCount and color attachment 0 '
        'has $passSampleCount.',
      );
    }
  }

  /// A color attachment that names a resolve texture.
  // Debug only on the web, as on the native backend.
  static void renderPassResolve({
    required int colorIndex,
    required int sampleCount,
    required int resolveSampleCount,
    required bool sameSize,
    required bool sameFormat,
    required bool storeActionResolves,
  }) {
    const operation = 'createRenderPass';
    if (sampleCount <= 1) {
      _refuse(
        operation,
        'needs a multisampled texture for ${_attachment(colorIndex)}, which '
        'names a resolve texture, not one with $sampleCount sample.',
      );
    }
    if (resolveSampleCount != 1) {
      _refuse(
        operation,
        'needs a single-sample resolve texture for '
        '${_attachment(colorIndex)}, not one with $resolveSampleCount '
        'samples.',
      );
    }
    if (!sameSize || !sameFormat) {
      _refuse(
        operation,
        'needs the resolve texture of ${_attachment(colorIndex)} to match '
        "its texture's ${sameSize ? 'format' : 'size'}.",
      );
    }
    if (!storeActionResolves) {
      _refuse(
        operation,
        'needs a resolving store action for ${_attachment(colorIndex)}, '
        'which names a resolve texture.',
      );
    }
  }

  static void _nonNegativeRect(
    String operation,
    int x,
    int y,
    int width,
    int height,
  ) {
    if (x >= 0 && y >= 0 && width >= 0 && height >= 0) return;
    _refuse(
      operation,
      'needs a rectangle with no negative value, not ($x, $y, $width, '
      '$height).',
    );
  }

  /// A scissor past the target is not refused. Both backends clip it.
  static void setScissor({
    required int x,
    required int y,
    required int width,
    required int height,
  }) => _nonNegativeRect('setScissor', x, y, width, height);

  // TODO(gpu-validation-viewport): WebGPU before its relaxed viewport bounds
  // drops a frame whose viewport runs past the target, which WebGL2 and the
  // native backend draw. Not refused here, since that would be stricter than
  // native. Emulate it in the WebGPU backend instead.
  static void setViewport({
    required int x,
    required int y,
    required int width,
    required int height,
  }) => _nonNegativeRect('setViewport', x, y, width, height);

  static void bindVertexBuffer({
    required int slot,
    required int offsetInBytes,
    required int lengthInBytes,
    required int bufferSizeInBytes,
  }) => _viewInBuffer(
    'bindVertexBuffer',
    offsetInBytes,
    lengthInBytes,
    bufferSizeInBytes,
  );

  /// [indexSizeInBytes] is 2 or 4.
  static void bindIndexBuffer({
    required int offsetInBytes,
    required int lengthInBytes,
    required int bufferSizeInBytes,
    required int indexSizeInBytes,
  }) {
    const operation = 'bindIndexBuffer';
    _viewInBuffer(operation, offsetInBytes, lengthInBytes, bufferSizeInBytes);
    if (offsetInBytes % indexSizeInBytes == 0) return;
    _refuse(
      operation,
      'needs a BufferView offset that is a multiple of the '
      '$indexSizeInBytes-byte index, not $offsetInBytes.',
    );
  }

  static void uniformOffsetAlignment({
    required int offsetInBytes,
    required int offsetAlignment,
  }) {
    if (offsetAlignment <= 1 || offsetInBytes % offsetAlignment == 0) return;
    _refuse(
      'bindUniform',
      'needs a BufferView offset that is a multiple of '
          'minimumUniformByteAlignment ($offsetAlignment), not $offsetInBytes. '
          'Emplace uniforms through a HostBuffer.',
    );
  }

  /// [blockSizeInBytes] is the size the shader reflects for the block, or 0
  /// when it is unknown or the shader no longer reads the block.
  ///
  /// The block has to fit in the buffer from the view's offset, since both
  /// backends bind at least the block's size. A view shorter than the block
  /// is not refused, since every backend then reads on into the buffer.
  static void bindUniform({
    required String name,
    required int offsetInBytes,
    required int lengthInBytes,
    required int bufferSizeInBytes,
    required int offsetAlignment,
    required int blockSizeInBytes,
  }) {
    const operation = 'bindUniform';
    _viewInBuffer(operation, offsetInBytes, lengthInBytes, bufferSizeInBytes);
    uniformOffsetAlignment(
      offsetInBytes: offsetInBytes,
      offsetAlignment: offsetAlignment,
    );
    if (offsetInBytes + blockSizeInBytes <= bufferSizeInBytes) return;
    _refuse(
      operation,
      'needs $blockSizeInBytes bytes for the uniform block "$name", but the '
      'buffer holds ${bufferSizeInBytes - offsetInBytes} from offset '
      '$offsetInBytes.',
    );
  }

  /// [passAttachment] says the texture is a color, resolve or depth-stencil
  /// attachment of the pass it is bound in.
  // TODO(gpu-validation-texture-dimension): refuse a cube or array texture
  // bound to a 2D sampler, and the reverse. WebGPU drops the frame and WebGL2
  // samples black. Needs the sampler's type from the WebGL2 reflection.
  static void bindTexture({
    required String name,
    required int sampleCount,
    required bool shaderReadable,
    required bool passAttachment,
  }) {
    const operation = 'bindTexture';
    if (sampleCount != 1) {
      _refuse(
        operation,
        'cannot sample the texture bound to "$name", which has $sampleCount '
        'samples. Bind its resolve texture.',
      );
    }
    if (!shaderReadable) {
      _refuse(
        operation,
        'needs a texture created with enableShaderReadUsage for "$name".',
      );
    }
    if (passAttachment) {
      _refuse(
        operation,
        'cannot sample the texture bound to "$name" while the open render '
        'pass draws into it.',
      );
    }
  }

  static void draw({required int vertexCount, required int instanceCount}) =>
      _drawCounts('draw', 'vertexCount', vertexCount, instanceCount);

  static void drawIndexed({
    required int indexCount,
    required int instanceCount,
  }) => _drawCounts('drawIndexed', 'indexCount', indexCount, instanceCount);

  static void _drawCounts(
    String operation,
    String countName,
    int count,
    int instanceCount,
  ) {
    if (count < 0) {
      _refuse(operation, 'needs a $countName of 0 or more, not $count.');
    }
    if (instanceCount < 0) {
      _refuse(
        operation,
        'needs an instanceCount of 0 or more, not $instanceCount.',
      );
    }
  }

  /// The elements a draw reads from one vertex buffer, [count] vertices or,
  /// when [perInstance], instances. Each starts [strideInBytes] after the
  /// last and reads [elementSizeInBytes].
  ///
  /// [availableBytes] runs from the bound view's offset to the end of its
  /// buffer, which is the range both backends enforce.
  static void drawVertexRange({
    required int slot,
    required int count,
    required bool perInstance,
    required int strideInBytes,
    required int elementSizeInBytes,
    required int availableBytes,
  }) {
    // TODO(gpu-validation-zero-stride): a zero stride repeats one element on
    // WebGPU and packs elements tightly on WebGL2. Refuse it once no layout
    // relies on either reading.
    // TODO(gpu-validation-unbound-slot): WebGPU refuses a draw that leaves a
    // slot of its layout unbound, where WebGL2 reads the attribute's default.
    // Settle on one behavior, then check it here.
    if (count < 1 || strideInBytes < 1) return;
    final needed = (count - 1) * strideInBytes + elementSizeInBytes;
    if (needed <= availableBytes) return;
    _refuse(
      'draw',
      'reads $needed bytes from the vertex buffer in slot $slot ($count '
          '${perInstance ? 'instances' : 'vertices'} of $strideInBytes bytes), '
          'but $availableBytes remain in the buffer.',
    );
  }

  /// [availableBytes] runs from the bound view's offset to the end of its
  /// buffer.
  static void drawIndexRange({
    required int indexCount,
    required int indexSizeInBytes,
    required int availableBytes,
  }) {
    final needed = indexCount * indexSizeInBytes;
    if (needed <= availableBytes) return;
    _refuse(
      'drawIndexed',
      'reads $indexCount indices of $indexSizeInBytes bytes ($needed bytes), '
          'but $availableBytes remain in the index buffer.',
    );
  }

  static void readBuffer({
    required int offsetInBytes,
    required int lengthInBytes,
    required int bufferSizeInBytes,
  }) {
    const operation = 'readBufferAsync';
    if (lengthInBytes <= 0) {
      _refuse(operation, 'needs a length above 0, not $lengthInBytes.');
    }
    if (offsetInBytes >= 0 &&
        offsetInBytes + lengthInBytes <= bufferSizeInBytes) {
      return;
    }
    _refuse(
      operation,
      'needs a range inside the $bufferSizeInBytes-byte buffer, not '
      '[$offsetInBytes, ${offsetInBytes + lengthInBytes}).',
    );
  }

  /// WebGPU copies out of a buffer from 4-byte offsets only.
  static void readBufferOffset(int offsetInBytes) {
    if (offsetInBytes % 4 == 0) return;
    _refuse(
      'readBufferAsync',
      'needs an offset that is a multiple of 4, not $offsetInBytes.',
    );
  }

  static void readTexture({
    required int mipLevel,
    required int mipLevelCount,
    required int slice,
    required int sliceCount,
    required int sampleCount,
    required bool depth,
  }) {
    const operation = 'readTextureAsync';
    _singleSampled(operation, sampleCount);
    if (depth) _refuse(operation, 'cannot read a depth texture.');
    _mipLevel(operation, mipLevel, mipLevelCount);
    _slice(operation, slice, sliceCount);
  }
}
