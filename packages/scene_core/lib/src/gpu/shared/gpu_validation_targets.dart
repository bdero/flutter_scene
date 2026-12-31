/// [GpuValidation] applied to the render target and copy types the web
/// backends share, so both walk them in one order and refuse the same thing
/// first.
library;

import '../api/_gpu.dart';
import 'gpu_validation.dart';

bool _isDepthOrStencil(PixelFormat format) =>
    format == PixelFormat.s8UInt ||
    format == PixelFormat.d24UnormS8Uint ||
    format == PixelFormat.d32FloatS8UInt;

// A stencil-only format copies like a color format where it exists.
bool _hasDepth(PixelFormat format) =>
    format == PixelFormat.d24UnormS8Uint ||
    format == PixelFormat.d32FloatS8UInt;

/// Refuses a [target] no backend can open a render pass on.
void validateRenderTarget(RenderTarget target) {
  final colors = target.colorAttachments;
  GpuValidation.renderPassColorCount(colors.length);
  var passWidth = 0;
  var passHeight = 0;
  var passSampleCount = 0;
  for (var i = 0; i < colors.length; i++) {
    final color = colors[i];
    final texture = color.texture;
    GpuValidation.renderPassAttachment(
      colorIndex: i,
      mipLevel: color.mipLevel,
      mipLevelCount: texture.mipLevelCount,
      slice: color.slice,
      sliceCount: texture.sliceCount,
      depthOrStencilFormat: _isDepthOrStencil(texture.format),
    );
    final width = GpuValidation.mipExtent(texture.width, color.mipLevel);
    final height = GpuValidation.mipExtent(texture.height, color.mipLevel);
    if (i == 0) {
      passWidth = width;
      passHeight = height;
      passSampleCount = texture.sampleCount;
    }
    GpuValidation.renderPassAttachmentShape(
      colorIndex: i,
      width: width,
      height: height,
      sampleCount: texture.sampleCount,
      passWidth: passWidth,
      passHeight: passHeight,
      passSampleCount: passSampleCount,
    );
  }
  final depth = target.depthStencilAttachment;
  if (depth != null) {
    final texture = depth.texture;
    GpuValidation.renderPassAttachment(
      colorIndex: -1,
      mipLevel: depth.mipLevel,
      mipLevelCount: texture.mipLevelCount,
      slice: depth.slice,
      sliceCount: texture.sliceCount,
      depthOrStencilFormat: _isDepthOrStencil(texture.format),
    );
    GpuValidation.renderPassAttachmentShape(
      colorIndex: -1,
      width: GpuValidation.mipExtent(texture.width, depth.mipLevel),
      height: GpuValidation.mipExtent(texture.height, depth.mipLevel),
      sampleCount: texture.sampleCount,
      passWidth: passWidth,
      passHeight: passHeight,
      passSampleCount: passSampleCount,
    );
  }
  assert(_validateResolves(colors));
}

bool _validateResolves(List<ColorAttachment> colors) {
  for (var i = 0; i < colors.length; i++) {
    final color = colors[i];
    final resolve = color.resolveTexture;
    if (resolve == null) continue;
    final texture = color.texture;
    GpuValidation.renderPassResolve(
      colorIndex: i,
      sampleCount: texture.sampleCount,
      resolveSampleCount: resolve.sampleCount,
      sameSize:
          resolve.width == texture.width && resolve.height == texture.height,
      sameFormat: resolve.format == texture.format,
      storeActionResolves:
          color.storeAction == StoreAction.multisampleResolve ||
          color.storeAction == StoreAction.storeAndMultisampleResolve,
    );
  }
  return true;
}

/// Whether a pass on [target] draws into [texture], as a color, resolve or
/// depth-stencil attachment.
bool isRenderTargetAttachment(RenderTarget target, Texture texture) {
  final colors = target.colorAttachments;
  for (var i = 0; i < colors.length; i++) {
    final color = colors[i];
    if (identical(color.texture, texture) ||
        identical(color.resolveTexture, texture)) {
      return true;
    }
  }
  return identical(target.depthStencilAttachment?.texture, texture);
}

/// Refuses a copy of [source] into [destination] no backend can make.
void validateCopyBufferToTexture(BufferView source, TextureRegion destination) {
  final texture = destination.texture;
  final format = texture.format;
  GpuValidation.copyBufferToTexture(
    format: format.name,
    uncompressedColor: !format.isCompressed && !_hasDepth(format),
    sampleCount: texture.sampleCount,
    textureWidth: texture.width,
    textureHeight: texture.height,
    mipLevelCount: texture.mipLevelCount,
    sliceCount: texture.sliceCount,
    bytesPerTexel: texture.bytesPerTexel,
    x: destination.x,
    y: destination.y,
    width: destination.width,
    height: destination.height,
    mipLevel: destination.mipLevel,
    slice: destination.slice,
    sourceOffsetInBytes: source.offsetInBytes,
    sourceLengthInBytes: source.lengthInBytes,
    sourceBufferSizeInBytes: source.buffer.sizeInBytes,
  );
}
