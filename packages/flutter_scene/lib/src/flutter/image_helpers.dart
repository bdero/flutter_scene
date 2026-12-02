import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/src/asset_helpers.dart';
import 'package:flutter_scene/src/base/assets.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;

/// Uploads a decoded `dart:ui` [ui.Image] to a GPU texture.
///
/// The image is read as raw RGBA bytes and copied into a host-visible
/// GPU texture matching the image's dimensions. No mip chain is built, so a
/// minified texture shimmers; prefer `Texture2D.fromImage` for anything a
/// material samples, and reach for this only when a raw `gpu.Texture` is what
/// you need (building an `EnvironmentMap`, interop with a custom pipeline).
/// A material texture slot takes a `TextureSource`, so wrap the result in
/// `GpuTextureSource` to bind it.
///
/// Throws if the image can't be read as RGBA.
/// {@category Assets and loading}
Future<gpu.Texture> gpuTextureFromImage(ui.Image image) =>
    textureFromHostImage(image);

/// Loads and decodes an image from the asset bundle at [assetPath].
///
/// Uses `dart:ui`'s built-in image codecs (PNG, JPEG, etc.). Throws if
/// the asset is not present in the bundle or cannot be decoded.
/// {@category Assets and loading}
Future<ui.Image> imageFromAsset(
  String assetPath, {
  AssetSource? bundle,
}) async => await hostImageFromAsset(assetPath, bundle: bundle) as ui.Image;

/// Decodes an encoded image (PNG, JPEG, etc.) from raw [bytes].
///
/// Uses `dart:ui`'s built-in image codecs. When [maxWidth] is set and the
/// image is wider, it is decoded scaled down to [maxWidth] (aspect ratio
/// preserved); a narrower image is never upscaled. Throws if the bytes can't
/// be decoded as an image.
/// {@category Assets and loading}
Future<ui.Image> imageFromBytes(Uint8List bytes, {int? maxWidth}) async =>
    await hostImageFromBytes(bytes, maxWidth: maxWidth) as ui.Image;
