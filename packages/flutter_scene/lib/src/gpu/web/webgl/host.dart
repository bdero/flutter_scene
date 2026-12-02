part of '_webgl.dart';

/// The WebGL2 backend's integration with the Flutter host.
///
/// Rendered output reaches Flutter through `OffscreenCanvas`, but the framework
/// rasterizes with its own WebGL context and browsers do not share textures
/// across contexts, so nothing crosses back the other way.
final class WebGlHost extends GpuHost {
  const WebGlHost._();

  /// See [GpuCapabilities].
  @override
  GpuCapabilities get capabilities => const GpuCapabilities(
    textureToImage: true,
    // Browsers do not share textures across WebGL contexts.
    imageToTexture: false,
    presentAsImage: true,
    // WebGL2 has no compute shaders and never will.
    compute: false,
    // A WebGL framebuffer or texture from the same context binds as a render
    // target like any other, which is how a WebXR layer is drawn into.
    externalColorTargets: true,
  );

  @override
  Object? get nativeGraphicsContext => webGlContext.gl;

  /// Blits [texture] onto the shim's canvas and transfers it out as an
  /// `ImageBitmap`, upright, the same path `textureToImage` takes.
  @override
  Object? textureToPlatformImage(Texture texture) =>
      webGlContext.snapshotTextureBitmap(texture);

  @override
  void presentToCanvas(Texture texture, Object canvas) => presentBitmapToCanvas(
    webGlContext.snapshotTextureBitmap(texture),
    canvas,
  );

  /// Wraps [handle], a `WebGLFramebuffer` or `WebGLTexture` created on this
  /// backend's own context (see [nativeGraphicsContext]).
  @override
  Texture wrapExternalColorTarget(
    Object handle, {
    required int width,
    required int height,
    required ExternalTargetHandleKind kind,
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  }) => WebGlTexture.external(
    webGlContext,
    handle,
    width: width,
    height: height,
    kind: kind,
    format: format,
  );

  /// Hands [texture] to Flutter as a `HostImage`.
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

  /// Always null here. See [capabilities].
  @override
  Texture? imageToTexture(HostImage image) => null;

  /// Presents [texture] through the backend's own offscreen canvas path.
  @override
  Future<HostImage> present(
    Texture texture, {
    bool transferOwnership = false,
  }) => _presentTextureAsImage(texture, transferOwnership: transferOwnership);

  /// Deletes [texture]'s GL objects. Commands already issued keep it alive in
  /// the driver until they finish.
  @override
  void releaseTexture(Texture texture) => texture.webGl._release();

  /// Deletes [buffer]'s GL objects. See [releaseTexture].
  @override
  void releaseBuffer(DeviceBuffer buffer) => buffer.webGl._release();
}

/// The WebGL2 backend's host integration.
const WebGlHost webGlHost = WebGlHost._();
