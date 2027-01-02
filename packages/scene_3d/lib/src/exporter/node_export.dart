import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import '../fscene/realize/component_codec.dart';
import '../fscene/realize/realize.dart';
import '../node.dart';
import 'glb_exporter.dart';

/// Serializes the live graph under [root] into a document an exporter can
/// write, reading back the pixels of textures that were uploaded by hand.
///
/// This is `serializeScene` with one more pass. A texture realized from a
/// scene file carries its source, but one decoded at runtime, by the glTF
/// importer say, exists only on the GPU, so its base level is read back
/// here. A texture that cannot be read (a compressed format, a lost context)
/// is left out and reported through [onWarning], which prints when absent.
///
/// [root]'s children become the document's roots and its parsed animations
/// are written, as for `serializeScene`. With [includeRoot] set, [root]
/// itself becomes the one root node.
/// {@category Assets and loading}
Future<SceneDocument> serializeSceneForExport(
  Node root, {
  FsceneComponentRegistry? registry,
  bool includeRoot = false,
  SceneExportWarningCallback? onWarning,
}) async {
  final warn = onWarning ?? sceneLog;
  // A first pass finds the textures no codec could write.
  final probe = SerializeContext(SceneDocument())..unresolvedTextures = {};
  serializeSceneInto(root, probe, registry: registry, includeRoot: includeRoot);
  final context = SerializeContext(SceneDocument());
  for (final texture in probe.unresolvedTextures!) {
    if (texture is! gpu.Texture) continue;
    final pixels = await _readTexture(texture, warn);
    if (pixels != null) context.textureSnapshots[texture] = pixels;
  }
  return serializeSceneInto(
    root,
    context,
    registry: registry,
    includeRoot: includeRoot,
  );
}

/// Writes the live graph under [root] as a `.glb` file and returns its
/// bytes.
///
/// The graph is serialized with [serializeSceneForExport] and written with
/// [exportGlb], so the same content is carried and the same content is
/// reported through [onWarning] as left out. Geometry must be readable
/// (`Geometry.isReadable`), which holds for imported models and for meshes
/// built from arrays.
/// {@category Assets and loading}
Future<Uint8List> exportNodeToGlb(
  Node root, {
  FsceneComponentRegistry? registry,
  bool includeRoot = false,
  GlbExportOptions options = const GlbExportOptions(),
  SceneExportWarningCallback? onWarning,
}) async => exportGlb(
  await serializeSceneForExport(
    root,
    registry: registry,
    includeRoot: includeRoot,
    onWarning: onWarning,
  ),
  options: options,
  onWarning: onWarning,
);

Future<({Uint8List rgba, int width, int height})?> _readTexture(
  gpu.Texture texture,
  SceneExportWarningCallback warn,
) async {
  try {
    final image = texture.asHostImage();
    try {
      final (width, height) = gpu.gpuHost.imageSize(image);
      final bytes = await gpu.gpuHost.readImage(
        image,
        format: gpu.HostImageFormat.rawStraightRgba,
      );
      if (bytes == null || bytes.lengthInBytes < width * height * 4) {
        warn('A ${width}x$height texture could not be read back for export.');
        return null;
      }
      return (
        rgba: Uint8List.fromList(
          bytes.buffer.asUint8List(bytes.offsetInBytes, width * height * 4),
        ),
        width: width,
        height: height,
      );
    } finally {
      gpu.gpuHost.disposeImage(image);
    }
  } catch (e) {
    // TODO(export-compressed-readback): a block-compressed texture has no
    // host image. Keep the encoded source of runtime-loaded textures, or
    // blit them to an RGBA target first.
    warn(
      'A ${texture.width}x${texture.height} texture could not be read back '
      'for export ($e).',
    );
    return null;
  }
}
