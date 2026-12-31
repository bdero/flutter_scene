/// The splat decoders that unpack a container (gzip, Zstandard, zip, WebP,
/// glTF), which `gaussian_splats.dart` loads as one deferred library so a web
/// page fetches them the first time it opens such a file.
library;

import 'dart:typed_data';

import 'splat_codec.dart';
import 'splat_compressed_ply.dart';
import 'splat_data.dart';
import 'splat_decode_task.dart';
import 'splat_gltf.dart';
import 'splat_sog.dart';
import 'splat_spz.dart';

/// Decodes [bytes] as [format], any format the loader reads, and packs the
/// result into GPU-ready texel arrays. Pure and allocation-only.
///
/// [files] holds a loose SOG's `meta.json` and images by name, in place of
/// [bytes].
PackedSplats decodeContainerSplats(
  Uint8List bytes,
  SplatFormat format, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
  Map<String, Uint8List>? files,
}) {
  SplatColorSpace? fileColorSpace;
  final SplatData data;
  switch (format) {
    case SplatFormat.ply || SplatFormat.splat:
      return decodeSplats(bytes, format, options: options);
    case SplatFormat.compressedPly:
      data = parseCompressedSplatPly(bytes, options: options);
    case SplatFormat.spz:
      data = parseSplatSpz(bytes, options: options);
    case SplatFormat.sog:
      data = files != null
          ? parseSplatSogFiles(files, options: options)
          : parseSplatSog(bytes, options: options);
    case SplatFormat.gltf:
      final gltf = parseSplatGltf(bytes, options: options);
      data = gltf.data;
      fileColorSpace = gltf.colorSpace;
  }
  // These decode whole and thin afterwards, since their containers do not
  // let a reader skip a splat.
  return finishSplats(
    strideSplats(data, options.stride),
    options,
    fileColorSpace: fileColorSpace,
  );
}

/// The task that decodes a container format off the main thread. A function
/// and not a constant, since a deferred library cannot export one.
SplatDecodeTask containerSplatDecodeTask() => const ContainerSplatDecodeTask();

/// [SplatDecodeTask] for the formats this library decodes. The isolate or
/// worker that runs it reaches the decoders directly, so only the caller has
/// to load this library.
class ContainerSplatDecodeTask extends SplatDecodeTask {
  const ContainerSplatDecodeTask();

  @override
  String get name => 'splatContainerDecode';

  @override
  PackedSplats run(SplatDecodeRequest message) => decodeContainerSplats(
    message.bytes,
    message.format,
    options: splatDecodeOptionsOf(
      alphaCullThreshold: message.alphaCullThreshold,
      maxShDegree: message.maxShDegree,
      mirrorZ: message.mirrorZ,
      stride: message.stride,
    ),
    files: message.files,
  );
}
