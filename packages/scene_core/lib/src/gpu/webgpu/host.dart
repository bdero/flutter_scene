part of 'webgpu_backend.dart';

/// The WebGPU backend's integration with the Flutter host.
///
/// Like WebGL2, rendered output reaches Flutter through an `OffscreenCanvas`,
/// and nothing crosses back, since the framework rasterizes on its own
/// context and browsers share no textures across contexts.
final class _WebGpuHost extends GpuHost {
  const _WebGpuHost(this._backend);

  final _WebGpuBackend _backend;

  @override
  GpuCapabilities get capabilities => GpuCapabilities(
    textureToImage: true,
    imageToTexture: false,
    presentAsImage: true,
    compute: _backend.supportsCompute,
    extendedRangeCanvas: true,
  );

  @override
  bool get displayHasExtendedRange =>
      web.window.matchMedia('(dynamic-range: high)').matches;

  // TODO(webgpu-xr): hand out the GPUDevice and wrap the GPUTextures a
  // WebXR WebGPU binding (XRGPUBinding) gives each view, once a browser
  // ships it to test against.
  @override
  Object? get nativeGraphicsContext => null;

  @override
  Texture wrapExternalColorTarget(
    Object handle, {
    required int width,
    required int height,
    required ExternalTargetHandleKind kind,
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  }) => throw UnsupportedError(
    'The WebGPU backend cannot draw into external color targets yet.',
  );

  /// [texture] as an upright `ImageBitmap`, through the same blit that
  /// presents it.
  @override
  Object? textureToPlatformImage(Texture texture) =>
      _textureToBitmapSync(texture as _WebGpuTexture);

  @override
  void presentToCanvas(Texture texture, Object canvas) {
    final source = texture as _WebGpuTexture;
    final element = canvas as web.HTMLCanvasElement;
    final presenter = source._context.presenter;
    // A half-float frame goes straight onto the canvas in extended range,
    // and a canvas that has shown one keeps showing frames that way.
    if (source.format == PixelFormat.r16g16b16a16Float ||
        presenter.showsDirectly(element)) {
      _checkPresentable(source);
      if (presenter.blitToPageCanvas(
        source.attachmentView(0, 0),
        source.width,
        source.height,
        element,
      )) {
        return;
      }
    }
    presentBitmapToCanvas(_textureToBitmapSync(source), canvas);
  }

  @override
  HostImage textureToImage(Texture texture) => texture.asHostImage();

  @override
  HostImage cloneImage(HostImage image) => webHostImages.clone(image);

  @override
  void disposeImage(HostImage image) => webHostImages.dispose(image);

  @override
  Future<ByteData?> readImage(
    HostImage image, {
    HostImageFormat format = HostImageFormat.rawRgba,
  }) => webHostImages.read(
    image,
    straightAlpha: format == HostImageFormat.rawStraightRgba,
    png: format == HostImageFormat.png,
  );

  @override
  (int, int) imageSize(HostImage image) => webHostImages.sizeOf(image);

  @override
  Texture? imageToTexture(HostImage image) => null;

  @override
  Future<HostImage> present(
    Texture texture, {
    bool transferOwnership = false,
  }) => _backend.presentTextureAsImage(
    texture,
    transferOwnership: transferOwnership,
  );

  /// Destroys [texture]'s `GPUTexture`, which WebGPU defers until submitted
  /// work using it completes.
  @override
  void releaseTexture(Texture texture) =>
      (texture as _WebGpuTexture)._release();

  /// Destroys [buffer]'s `GPUBuffer`. See [releaseTexture].
  @override
  void releaseBuffer(DeviceBuffer buffer) =>
      (buffer as _WebGpuDeviceBuffer)._release();
}

/// Hands [texture] to Flutter as a `HostImage`, synchronously, through the
/// context's presenter canvas.
HostImage _textureToImageSync(_WebGpuTexture texture) {
  _checkPresentable(texture);
  return texture._context.presenter.blitToImageSync(
    texture.attachmentView(0, 0),
    texture.width,
    texture.height,
    srgb: texture._format.name.endsWith('-srgb'),
  );
}

/// [texture] as an `ImageBitmap`, synchronously, through the context's
/// presenter canvas.
web.ImageBitmap _textureToBitmapSync(_WebGpuTexture texture) {
  _checkPresentable(texture);
  return texture._context.presenter.blitToBitmapSync(
    texture.attachmentView(0, 0),
    texture.width,
    texture.height,
    srgb: texture._format.name.endsWith('-srgb'),
  );
}

void _checkPresentable(_WebGpuTexture texture) {
  if (!texture.enableShaderReadUsage) {
    throw Exception('Only shader-readable textures can be used as UI images');
  }
  if (texture.sampleCount != 1) {
    throw UnimplementedError(
      'Cannot present an MSAA texture directly; use its resolve texture.',
    );
  }
  if (texture._format.depthOrStencil) {
    throw UnsupportedError('A depth or stencil texture cannot be an image.');
  }
}

/// An offscreen WebGPU canvas whose frames reach Flutter as images. Exists
/// for the shim smoke app's handoff checks.
final class _WebGpuSurface extends Surface {
  _WebGpuSurface(this._presenter, this.width, this.height) : super.base() {
    isLost = _presenter.device.isLost;
    _presenter.device.addLostListener(_onDeviceLost);
  }

  final WebGpuPresenter _presenter;
  (double, double, double, double) _clear = (0, 0, 0, 0);

  @override
  final int width;

  @override
  final int height;

  @override
  bool isLost = false;

  @override
  void Function()? onContextLost;

  @override
  void Function()? onContextRestored;

  void _onDeviceLost(String reason, String message) {
    _presenter.dispose();
    isLost = true;
    onContextLost?.call();
  }

  @override
  void clearToColor(double r, double g, double b, double a) =>
      _clear = (r, g, b, a);

  @override
  FutureOr<HostImage> snapshot({bool transferOwnership = false}) =>
      _presenter.clearToImageSync(
        width,
        height,
        r: _clear.$1,
        g: _clear.$2,
        b: _clear.$3,
        a: _clear.$4,
      );

  // TODO(webgpu-device-loss): recreate the device and its resources on
  // restore, and implement forceContextLoss/forceContextRestore.
  @override
  bool forceContextLoss() => false;

  @override
  bool forceContextRestore() => false;

  @override
  void dispose() {
    _presenter.device.removeLostListener(_onDeviceLost);
    _presenter.dispose();
  }
}
