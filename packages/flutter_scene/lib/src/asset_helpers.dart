import 'dart:typed_data';

import 'package:flutter_scene/src/base/assets.dart';
import 'package:flutter_scene/src/base/host.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;

/// Uploads a decoded host image to a GPU texture.
///
/// The image is read as raw RGBA bytes and copied into a host-visible
/// GPU texture matching the image's dimensions. No mip chain is built, so a
/// minified texture shimmers. Prefer `Texture2D.fromImage` for anything a
/// material samples.
///
/// Throws if the image can't be read as RGBA.
Future<gpu.Texture> textureFromHostImage(gpu.HostImage image) async {
  // Straight (non-premultiplied) alpha: the material shaders treat a sampled
  // texture as straight and premultiply on output, so a premultiplied source
  // would be multiplied by alpha twice and darken every partially transparent
  // texel. Invisible for opaque images, but it crushes soft-edged content
  // (sprites, cutouts). Mirrors the widget-texture path.
  final byteData = await gpu.gpuHost.readImage(
    image,
    format: gpu.HostImageFormat.rawStraightRgba,
  );
  if (byteData == null) {
    throw Exception('Failed to get RGBA data from image.');
  }
  final (width, height) = gpu.gpuHost.imageSize(image);
  final texture = gpu.gpuContext.createTexture(
    gpu.StorageMode.hostVisible,
    width,
    height,
  );
  texture.overwrite(byteData);
  return texture;
}

/// Loads and decodes the image asset at [assetPath] with the host's codecs.
/// Throws if the asset is missing or cannot be decoded.
Future<gpu.HostImage> hostImageFromAsset(
  String assetPath, {
  AssetSource? bundle,
}) async =>
    sceneHost.decodeImage(await bytesFromAsset(assetPath, bundle: bundle));

/// Reads the raw bytes of the asset at [assetPath] from the bundle.
Future<Uint8List> bytesFromAsset(
  String assetPath, {
  AssetSource? bundle,
}) async {
  final data = await (bundle ?? defaultAssetSource).load(assetPath);
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// Decodes an encoded image (PNG, JPEG, etc.) from raw [bytes] with the
/// host's codecs. When [maxWidth] is set and the image is wider, it is
/// decoded scaled down to [maxWidth] (aspect ratio preserved). Throws if the
/// bytes can't be decoded as an image.
Future<gpu.HostImage> hostImageFromBytes(Uint8List bytes, {int? maxWidth}) =>
    sceneHost.decodeImage(bytes, maxWidth: maxWidth);

/// Loads an image from the asset bundle at [assetPath] and uploads it as
/// a GPU texture.
///
/// The asset is decoded with the host's codecs and uploaded mipless. Prefer
/// `Texture2D.fromAsset` for material textures. Throws if the asset is not
/// present in the bundle or cannot be decoded.
/// {@category Assets and loading}
Future<gpu.Texture> gpuTextureFromAsset(String assetPath) async {
  final image = await hostImageFromAsset(assetPath);
  try {
    return await textureFromHostImage(image);
  } finally {
    gpu.gpuHost.disposeImage(image);
  }
}
