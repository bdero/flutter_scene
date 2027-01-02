/// Loading KTX2 textures without carrying their transcoders in the main
/// script of a web page.
library;

import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/texture/basisu/basis_ktx2_loader.dart'
    deferred as transcoders
    show gpuTextureFromAnyKtx2Async, loadStandardKtx2Batch;
import 'package:scene3d/src/texture/ktx2/ktx2.dart' show ktx2Identifier;
import 'package:scene3d/src/texture/mipmap.dart' show TextureContent;
import 'package:scene3d/src/texture/texture2d.dart';

/// Whether [bytes] start with the KTX2 file identifier.
bool looksLikeKtx2(Uint8List bytes) {
  if (bytes.length < ktx2Identifier.length) return false;
  for (var i = 0; i < ktx2Identifier.length; i++) {
    if (bytes[i] != ktx2Identifier[i]) return false;
  }
  return true;
}

/// Uploads any KTX2 payload, as `gpuTextureFromAnyKtx2Async` does.
///
/// The block transcoders and their tables are a deferred library, so a web
/// page fetches them the first time it loads a KTX2 texture and a page that
/// loads none never does. Everywhere else the wait is over at once.
Future<gpu.Texture> loadKtx2Texture(
  Uint8List bytes, {
  TextureContent content = TextureContent.color,
  bool mipmaps = true,
  int? maxSize,
  int? maxMipLevels,
}) async {
  await transcoders.loadLibrary();
  return transcoders.gpuTextureFromAnyKtx2Async(
    bytes,
    content: content,
    mipmaps: mipmaps,
    maxSize: maxSize,
    maxMipLevels: maxMipLevels,
  );
}

/// Uploads a batch of standard KTX2 files, as `loadStandardKtx2Batch` does,
/// fetching the transcoders as [loadKtx2Texture] does.
Future<List<Texture2D?>> loadStandardKtx2Textures(
  List<({Uint8List bytes, TextureContent content})> requests, {
  int? maxSize,
}) async {
  if (requests.isEmpty) return const [];
  await transcoders.loadLibrary();
  return transcoders.loadStandardKtx2Batch(requests, maxSize: maxSize);
}
