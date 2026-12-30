part of '../scene_metal.dart';

final class _Files extends AssetSource {
  _Files(this.root, this.engine, this.shaderDirectory);
  final Directory? shaderDirectory;
  final Directory root, engine;

  // Present the shipped bundles as a package-owned Scene tree. App-specific
  // generated assets still take precedence in Scene's manifest lookup.
  static const _prefix = 'packages/scene_metal/flutter_scene_generated/';
  late final _shaders =
      shaderDirectory?.uri ??
      (isMetalWindowHost
          ? File(
              Platform.resolvedExecutable,
            ).uri.resolve('../Resources/scene_metal/assets/macos/')
          : Isolate.resolvePackageUriSync(
              Uri.parse('package:scene_metal/scene_metal.dart'),
            )!.resolve('../assets/macos/'));

  late final _files = <String, File>{
    for (final file in Directory.fromUri(
      _shaders,
    ).listSync(followLinks: false).whereType<File>())
      '$_prefix${file.uri.pathSegments.last.replaceFirst(RegExp(r'\.gz$'), '')}':
          file,
  };

  @override
  Future<ByteData> load(String key) async {
    const prefix = 'packages/scene3d/';
    final uri = Uri.parse(key);
    if (uri.hasScheme ||
        uri.hasAuthority ||
        uri.hasAbsolutePath ||
        uri.pathSegments.contains('..')) {
      throw AssetNotFoundException(key);
    }
    if (key.startsWith(_prefix)) {
      final file = _files[key];
      if (file == null) throw AssetNotFoundException(key);
      final bytes = await file.readAsBytes();
      if (!file.path.endsWith('.gz')) return ByteData.sublistView(bytes);
      final decoded = gzip.decode(bytes);
      return ByteData.sublistView(
        decoded is Uint8List ? decoded : Uint8List.fromList(decoded),
      );
    }
    final file = File.fromUri(
      key.startsWith(prefix)
          ? engine.uri.resolve(key.substring(prefix.length))
          : root.uri.resolveUri(uri),
    );
    if (!await file.exists()) throw AssetNotFoundException(key);
    return ByteData.sublistView(await file.readAsBytes());
  }

  @override
  Future<List<String>> listKeys() async {
    final result = _files.keys.toList();
    for (final path in ['flutter_scene_generated', 'assets']) {
      final dir = Directory.fromUri(root.uri.resolve(path));
      if (!await dir.exists()) continue;
      await for (final f in dir.list(recursive: true, followLinks: false)) {
        if (f is File) {
          result.add(f.absolute.path.substring(root.absolute.path.length + 1));
        }
      }
    }
    return result;
  }
}

img.Image _decode(Uint8List encoded, {int? maxWidth, int? maxSize}) {
  final image =
      img.decodeImage(encoded) ??
      (throw FormatException('Unknown image format'));
  final limit = math.min(maxWidth ?? image.width, image.width);
  final scale = math.min(
    limit / image.width,
    (maxSize ?? math.max(image.width, image.height)) /
        math.max(image.width, image.height),
  );
  if (scale >= 1) return image;
  return img.copyResize(
    image,
    width: math.max(1, (image.width * scale).round()),
    height: math.max(1, (image.height * scale).round()),
  );
}

final class _Host extends SceneHost {
  _Host(this.assets);
  @override
  final AssetSource assets;
  @override
  Future<Object> decodeImage(
    Uint8List encoded, {
    int? maxWidth,
    int? maxSize,
  }) async => _decode(encoded, maxWidth: maxWidth, maxSize: maxSize);
}

img.Image _image(_Texture t) {
  final order = switch (t.format) {
    .r8g8b8a8UNormInt || .r8g8b8a8UNormIntSRGB => img.ChannelOrder.rgba,
    .b8g8r8a8UNormInt || .b8g8r8a8UNormIntSRGB => img.ChannelOrder.bgra,
    _ => throw UnsupportedError('Image snapshot requires RGBA8 or BGRA8'),
  };
  return img.Image.fromBytes(
    width: t.width,
    height: t.height,
    bytes: t.read(0, 0).buffer,
    numChannels: 4,
    order: order,
  );
}

final class _Images extends GpuHost {
  _Images(this.context);
  final _Context context;
  @override
  GpuCapabilities get capabilities => const GpuCapabilities(
    textureToImage: false,
    imageToTexture: false,
    presentAsImage: true,
    compute: false,
  );
  @override
  HostImage textureToImage(Texture texture) => _image(texture as _Texture);
  @override
  HostImage cloneImage(HostImage image) => (image as img.Image).clone();
  @override
  void disposeImage(HostImage image) {}
  @override
  Future<ByteData> readImage(
    HostImage image, {
    HostImageFormat format = HostImageFormat.rawRgba,
  }) async {
    final i = image as img.Image;
    if (format == .png) return ByteData.sublistView(img.encodePng(i));
    final bytes = i
        .convert(format: img.Format.uint8, numChannels: 4)
        .getBytes(order: img.ChannelOrder.rgba);
    if (format == .rawRgba) {
      for (var offset = 0; offset < bytes.length; offset += 4) {
        final alpha = bytes[offset + 3];
        for (var c = 0; c < 3; c++) {
          bytes[offset + c] = (bytes[offset + c] * alpha + 127) ~/ 255;
        }
      }
    }
    return ByteData.sublistView(bytes);
  }

  @override
  (int, int) imageSize(HostImage image) =>
      ((image as img.Image).width, image.height);
  @override
  Texture? imageToTexture(HostImage image) {
    if (image is! img.Image) return null;
    final bytes = image
        .convert(format: img.Format.uint8, numChannels: 4)
        .getBytes(order: img.ChannelOrder.rgba);
    return context.createTexture(.hostVisible, image.width, image.height)
      ..overwrite(ByteData.sublistView(bytes));
  }

  @override
  Future<HostImage> present(
    Texture texture, {
    bool transferOwnership = false,
  }) async {
    final result = textureToImage(texture);
    if (transferOwnership) releaseTexture(texture);
    return result;
  }

  @override
  void releaseTexture(Texture texture) {
    final t = texture as _Texture;
    if (t.isValid) {
      t.isValid = false;
      t.native.ref.release();
    }
  }

  @override
  void releaseBuffer(DeviceBuffer buffer) {
    final b = buffer as _Buffer;
    if (b.isValid) {
      b.isValid = false;
      b._mapped = null;
      b.native.ref.release();
    }
  }

  @override
  Object get nativeGraphicsContext => context.device;
  @override
  Object? textureToPlatformImage(Texture texture) => null;
  @override
  Object backendTextureOf(Texture texture) => (texture as _Texture).native;
  @override
  void presentToCanvas(Texture texture, Object canvas) =>
      throw UnsupportedError('Use the macOS window host');
  @override
  Texture wrapExternalColorTarget(
    Object handle, {
    required int width,
    required int height,
    required ExternalTargetHandleKind kind,
    PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  }) => throw UnsupportedError('External Metal handles are not enabled');
}
