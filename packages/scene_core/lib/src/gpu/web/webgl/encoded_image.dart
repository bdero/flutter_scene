part of '_webgl.dart';

/// Decodes [encoded] (any format the browser reads) and uploads it as an
/// RGBA8 texture straight into this backend's own WebGL context, building
/// the mip chain on the GPU.
///
/// The image never becomes a `ui.Image`, so nothing is read back through the
/// framework's renderer and no pixel crosses Dart memory. An image larger
/// than [maxSize], or than the context's `MAX_TEXTURE_SIZE`, is scaled down
/// by the browser as it decodes, keeping its aspect ratio. [mipmaps] false
/// uploads the base level only; [maxMipLevels] caps the chain.
///
/// Every backend exposes this entry point; one with no such path returns
/// null and the caller decodes through `dart:ui` instead.
Future<Texture?> _createTextureFromEncodedImage(
  Uint8List encoded, {
  MipContent content = MipContent.color,
  bool mipmaps = true,
  int? maxMipLevels,
  int? maxSize,
}) async {
  final context = webGlContext;
  final gl = context._gl;

  web.ImageBitmapOptions options({int? width, int? height}) {
    final result = web.ImageBitmapOptions(
      premultiplyAlpha: 'none',
      colorSpaceConversion: 'none',
    );
    if (width != null && height != null) {
      result
        ..resizeWidth = width
        ..resizeHeight = height
        ..resizeQuality = 'high';
    }
    return result;
  }

  final blob = web.Blob(<JSAny>[encoded.toJS].toJS);
  var bitmap = await web.window.createImageBitmap(blob, options()).toDart;
  try {
    var limit = context._maxTextureSize;
    if (maxSize != null && (limit == null || maxSize < limit)) limit = maxSize;
    if (limit != null) {
      final (width, height) = fitWithin(bitmap.width, bitmap.height, limit);
      if (width != bitmap.width || height != bitmap.height) {
        final scaled = await web.window
            .createImageBitmap(bitmap, options(width: width, height: height))
            .toDart;
        bitmap.close();
        bitmap = scaled;
      }
    }

    final width = bitmap.width;
    final height = bitmap.height;
    var levels = mipmaps ? Texture.fullMipCount(width, height) : 1;
    if (maxMipLevels != null && maxMipLevels >= 1 && maxMipLevels < levels) {
      levels = maxMipLevels;
    }
    final texture = context.createTexture(
      StorageMode.hostVisible,
      width,
      height,
      mipLevelCount: levels,
    );
    void upload(Texture texture, web.ImageBitmap bitmap) {
      context._bindTextureForSetup(
        texture.webGl.glTarget,
        texture.webGl._texture,
      );
      gl.texSubImage2D(
        texture.webGl.glTarget,
        0,
        0,
        0,
        width.toJS,
        height.toJS,
        web.WebGL2RenderingContext.RGBA.toJS,
        web.WebGL2RenderingContext.UNSIGNED_BYTE,
        bitmap,
      );
      context._mipGenerator.generate(texture, content);
    }

    upload(texture, bitmap);
    if (recoverLostGraphicsContext) {
      texture.webGl._refillFromSource = () async {
        final decoded = await web.window
            .createImageBitmap(blob, options(width: width, height: height))
            .toDart;
        if (texture.isValid) upload(texture, decoded);
        decoded.close();
      };
    }
    return texture;
  } finally {
    bitmap.close();
  }
}

/// Uploads a browser image source backing [image] (`ImageBitmap`, canvas, etc.)
/// straight into a new RGBA8 straight-alpha WebGL2 texture via `texSubImage2D`,
/// avoiding a 2D canvas readback. Returns null when [image] has no known
/// browser source.
// TODO(context-recovery): a texture filled here comes back blank on a restored
// context until its next upload, since the browser keeps no copy of the
// source. Read it back once for a still image (Texture2D.fromImage).
Future<Texture?> _uploadHostImage(
  HostImage image, {
  int mipLevelCount = 1,
  bool generateMipmaps = false,
  MipContent content = MipContent.color,
  bool enableRenderTargetUsage = true,
  bool opaque = false,
}) async {
  final source = webHostImages.externalSourceOf(image);
  if (source == null) return null;
  final (width, height) = webHostImages.sizeOf(image);
  if (width <= 0 || height <= 0) return null;
  // WebGL ignores UNPACK_PREMULTIPLY_ALPHA_WEBGL for an ImageBitmap, whose own
  // premultiplyAlpha decides, so a translucent one is re-created straight. The
  // caller's bitmap stays open.
  web.ImageBitmap? straight;
  if (!opaque && source.isA<web.ImageBitmap>()) {
    straight = await web.window
        .createImageBitmap(
          source as web.ImageBitmap,
          web.ImageBitmapOptions(premultiplyAlpha: 'none'),
        )
        .toDart;
  }
  final context = webGlContext;
  final gl = context._gl;
  final maxLevels = Texture.fullMipCount(width, height);
  final levels = mipLevelCount.clamp(1, maxLevels);
  final texture = context.createTexture(
    StorageMode.hostVisible,
    width,
    height,
    mipLevelCount: levels,
    enableRenderTargetUsage:
        enableRenderTargetUsage || (generateMipmaps && levels > 1),
  );
  try {
    context._bindTextureForSetup(
      texture.webGl.glTarget,
      texture.webGl._texture,
    );
    gl.pixelStorei(
      web.WebGL2RenderingContext.UNPACK_PREMULTIPLY_ALPHA_WEBGL,
      0,
    );
    gl.texSubImage2D(
      texture.webGl.glTarget,
      0,
      0,
      0,
      width.toJS,
      height.toJS,
      web.WebGL2RenderingContext.RGBA.toJS,
      web.WebGL2RenderingContext.UNSIGNED_BYTE,
      straight ?? source,
    );
    if (generateMipmaps && levels > 1) {
      context._mipGenerator.generate(texture, content);
    }
    return texture;
  } catch (_) {
    texture.webGl._release();
    rethrow;
  } finally {
    straight?.close();
  }
}
