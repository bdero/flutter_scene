part of '_webgl.dart';

/// Issues draws while encoding and tracks GPU completion with fences.
final class WebGlCommandBuffer extends CommandBuffer {
  WebGlCommandBuffer._(this._gpuContext);

  final WebGlContext _gpuContext;
  WebGlRenderPass? _activePass;

  @override
  RenderPass createRenderPass(RenderTarget renderTarget) {
    // Starting a new pass ends the previous one (triggers its MSAA resolve),
    // so a subsequent pass that samples the resolve texture sees finished
    // contents.
    _activePass?._finish();
    final pass = WebGlRenderPass._(_gpuContext, renderTarget);
    _activePass = pass;
    return pass;
  }

  /// Copies on the GPU through a `PIXEL_UNPACK_BUFFER` binding, run as it
  /// encodes, in order with the draws: an open pass ends first.
  @override
  void copyBufferToTexture(BufferView source, TextureRegion destination) {
    _activePass?._finish();
    _activePass = null;
    final texture = destination.texture as WebGlTexture;
    if (_isCompressedFormat(texture.format) || texture.isDepthOrStencil) {
      throw UnsupportedError(
        'copyBufferToTexture supports uncompressed color formats only, not '
        '${texture.format.name}.',
      );
    }
    final mip = destination.mipLevel;
    final levelWidth = (texture.width >> mip).clamp(1, texture.width).toInt();
    final levelHeight = (texture.height >> mip)
        .clamp(1, texture.height)
        .toInt();
    final width = destination.width < 0
        ? levelWidth - destination.x
        : destination.width;
    final height = destination.height < 0
        ? levelHeight - destination.y
        : destination.height;
    if (destination.x < 0 ||
        destination.y < 0 ||
        width <= 0 ||
        height <= 0 ||
        destination.x + width > levelWidth ||
        destination.y + height > levelHeight ||
        destination.slice < 0 ||
        destination.slice >= texture.sliceCount) {
      throw Exception(
        'Texture copy destination region exceeds the destination texture size',
      );
    }
    if (source.offsetInBytes < 0 ||
        source.lengthInBytes < width * height * texture.bytesPerTexel ||
        source.offsetInBytes + source.lengthInBytes >
            source.buffer.sizeInBytes) {
      throw Exception('BufferView range is out of bounds');
    }
    final gl = _gpuContext._gl;
    (source.buffer as WebGlDeviceBuffer)._bindForTarget(
      web.WebGL2RenderingContext.PIXEL_UNPACK_BUFFER,
    );
    texture._subImageFromUnpackBuffer(
      x: destination.x,
      y: destination.y,
      width: width,
      height: height,
      mipLevel: mip,
      slice: destination.slice,
      offsetInBytes: source.offsetInBytes,
    );
    gl.bindBuffer(web.WebGL2RenderingContext.PIXEL_UNPACK_BUFFER, null);
  }

  @override
  void submit({CompletionCallback? completionCallback}) {
    _activePass?._finish();
    _activePass = null;
    if (completionCallback != null) {
      _gpuContext._enqueueCompletion(completionCallback);
    }
  }
}

final class _WebGlCompletion {
  _WebGlCompletion(this.sync, this.callbacks);

  final web.WebGLSync sync;
  final List<CompletionCallback> callbacks;
}
