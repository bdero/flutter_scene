/// The host a plain Dart process gives the engine.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:scene_core/host.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart';

import 'backend.dart';
import 'native_image.dart';

/// Assets read from a directory, by the key's path under it.
///
/// Point it at the output of `dart run scene3d:build --target macos`, whose
/// `scene_assets.json` lists every key.
final class FileAssetSource extends AssetSource {
  FileAssetSource(String root) : root = Directory(root).absolute;

  /// The directory keys are resolved under.
  final Directory root;
  List<String>? _keys;

  File _fileOf(String key) => File('${root.path}/$key');

  @override
  Future<ByteData> load(String key) async {
    final file = _fileOf(key);
    if (!file.existsSync()) {
      throw AssetNotFoundException(key, 'no file at ${file.path}');
    }
    return ByteData.sublistView(await file.readAsBytes());
  }

  // The engine finds its generated manifests by scanning these.
  @override
  Future<List<String>?> listKeys() async {
    final cached = _keys;
    if (cached != null) return cached;
    final listing = _fileOf('scene_assets.json');
    if (listing.existsSync()) {
      final keys = jsonDecode(await listing.readAsString()) as List<dynamic>;
      return _keys = keys.cast<String>();
    }
    if (!root.existsSync()) return _keys = const [];
    final prefix = root.path.length + 1;
    return _keys = [
      for (final file in root.listSync(recursive: true).whereType<File>())
        file.path.substring(prefix).replaceAll(r'\', '/'),
    ];
  }

  @override
  void evict(String key) => _keys = null;
}

/// The host of a process with no Flutter and no browser.
final class NativeSceneHost extends SceneHost {
  NativeSceneHost(this.assets);

  @override
  final AssetSource assets;

  // TODO(native-image-decode): decode with the platform's own codecs, which
  // are several times faster than a pure Dart decoder on large images.
  @override
  Future<Object> decodeImage(
    Uint8List encoded, {
    int? maxWidth,
    int? maxSize,
  }) async {
    final (width, height, pixels) = await Isolate.run(
      () => _decode(encoded, maxWidth, maxSize),
    );
    return NativeImage.pixels(width, height, pixels);
  }
}

(int, int, Uint8List) _decode(Uint8List encoded, int? maxWidth, int? maxSize) {
  var image = img.decodeImage(encoded);
  if (image == null) {
    throw const FormatException('The bytes are not an image this host reads.');
  }
  var width = image.width;
  var height = image.height;
  if (maxWidth != null && width > maxWidth) {
    height = (height * maxWidth / width).round().clamp(1, height);
    width = maxWidth;
  }
  if (maxSize != null) (width, height) = fitWithin(width, height, maxSize);
  if (width != image.width || height != image.height) {
    image = img.copyResize(
      image,
      width: width,
      height: height,
      interpolation: img.Interpolation.average,
    );
  }
  final rgba = image.convert(numChannels: 4, format: img.Format.uint8);
  return (width, height, rgba.getBytes(order: img.ChannelOrder.rgba));
}

/// Makes this process a host for the engine, reading assets from the
/// directory at [assets] and drawing through the machine's own GPU.
///
/// Call it once, before `Scene.preload()`.
void installNativeHost({required String assets}) {
  installSceneHost(NativeSceneHost(FileAssetSource(assets)));
  installGpuBackend(NativeGpuBackend());
}
