// Uploads a flutter_scene KTX2 texture to the GPU. The CPU-heavy transcode runs
// on a background isolate (in time slices on the web); only the GPU calls stay
// on the main thread.
//
// The device may support a block-compressed family directly, in which case the
// block payload is transcoded to that format and uploaded compressed (less
// VRAM): BC1/ETC2-RGB for opaque textures, BC3/ETC2-RGBA8 when the texture
// is marked as carrying alpha, and ASTC either way (its blocks switch to the
// RGBA endpoint mode where needed). Otherwise the payload is decoded to
// rgba8 and uploaded uncompressed, which is always correct (alpha included)
// and the only path on web without the extensions.
//
// Either way, every mip level stored in the container is transcoded and
// uploaded (on backends that can sample hand-uploaded chains), so mipped KTX2
// textures sample with proper minification.

import 'dart:math' as math;

import 'dart:typed_data';
import 'package:scene_core/src/base/foundation.dart';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/mip_sampling_probe.dart';
import 'package:scene_world_3d/src/texture/block/transcode_astc.dart';
import 'package:scene_world_3d/src/texture/block/transcode_bc1.dart';
import 'package:scene_world_3d/src/texture/block/transcode_bc3.dart';
import 'package:scene_world_3d/src/texture/block/transcode_etc2.dart';
import 'package:scene_world_3d/src/texture/ktx2/ktx2.dart';
import 'package:scene_world_3d/src/texture/ktx2_image.dart';
import 'package:scene_world_3d/src/texture/web_time_slicer.dart';

/// The order in which compressed families are preferred when the device
/// supports more than one: ASTC (highest quality) > BC (desktop) > ETC2
/// (mobile/GLES3/web). ETC2 goes last because every GLES 3 context reports
/// it, including desktop drivers that decompress it to rgba8 on upload.
/// Reorder for testing a specific family on a device that supports several.
List<gpu.TextureCompressionFamily> compressionFamilyPreference = [
  gpu.TextureCompressionFamily.astc,
  gpu.TextureCompressionFamily.bc,
  gpu.TextureCompressionFamily.etc2,
];

// Transcode target, chosen on the main thread (from the device probe) and
// passed to the transcode isolate so it knows which format to produce.
const int _modeRgba8 = 0;
const int _modeBc1 = 1;
const int _modeEtc2 = 2;
const int _modeAstc = 3;
const int _modeBc3 = 4;
const int _modeEtc2Rgba = 5;

/// The transcoded mip levels (base first) ready for GPU upload. Plain data so
/// it can cross an isolate boundary (no GPU types).
typedef _Prepared = ({List<Uint8List> levels, int mode, int width, int height});

/// Reads a flutter_scene KTX2 file from [bytes], transcodes it on a background
/// isolate (in time slices on the web), and uploads the result. Use this from
/// async load paths so large textures do not block the UI.
///
/// Without [mipmaps] only one level is uploaded. [maxSize] starts at the first
/// stored level whose longest side fits, and [maxMipLevels] caps the levels
/// uploaded.
Future<gpu.Texture> gpuTextureFromKtx2Async(
  Uint8List bytes, {
  bool mipmaps = true,
  int? maxSize,
  int? maxMipLevels,
}) async {
  _logFamiliesOnce();
  final mode = _selectMode();
  final mips = mipmaps && uploadableMipChains;
  final prepared = await computeOrSlice(_prepareFromBytes, (
    ktx2: bytes,
    mode: mode,
    mips: mips,
    maxSize: maxSize,
    maxMipLevels: maxMipLevels,
  ));
  return _upload(prepared);
}

/// Synchronous variant: transcodes on the calling (usually main) thread. Heavy
/// for large textures; prefer [gpuTextureFromKtx2Async]. Kept for the sync
/// realize path.
gpu.Texture gpuTextureFromKtx2(Uint8List bytes) =>
    gpuTextureFromKtx2Texture(readKtx2(bytes));

/// As [gpuTextureFromKtx2], for an already-parsed [texture].
gpu.Texture gpuTextureFromKtx2Texture(Ktx2Texture texture) {
  _logFamiliesOnce();
  return _upload(_prepare(texture, _selectMode(), mips: uploadableMipChains));
}

/// Whether a hand-uploaded mip chain is worth transcoding and uploading: the
/// backend must accept one, and the device must actually sample it.
bool get uploadableMipChains =>
    gpu.gpuContext.doesSupportManuallyMippedTextures && mipChainsAreSampled;

/// Picks the transcode target for the current device.
int _selectMode() {
  for (final family in compressionFamilyPreference) {
    if (!gpu.gpuContext.supportsTextureCompression(family)) continue;
    switch (family) {
      case gpu.TextureCompressionFamily.astc:
        return _modeAstc;
      case gpu.TextureCompressionFamily.bc:
        return _modeBc1;
      case gpu.TextureCompressionFamily.etc2:
        return _modeEtc2;
      case gpu.TextureCompressionFamily.astcHdr:
        // The transcoder emits LDR formats only; HDR ASTC is not a
        // transcode target, so skip to the next preferred family.
        break;
    }
  }
  return _modeRgba8;
}

/// Isolate entry point: parse and transcode. Pure Dart, no GPU.
_Prepared _prepareFromBytes(
  ({Uint8List ktx2, int mode, bool mips, int? maxSize, int? maxMipLevels})
  input,
) => _prepare(
  readKtx2(input.ktx2),
  input.mode,
  mips: input.mips,
  maxSize: input.maxSize,
  maxMipLevels: input.maxMipLevels,
);

/// Transcodes the stored mip levels of [texture] to [mode]. Pure Dart, no GPU.
/// When [mips] is false (mipmaps are off, or the backend cannot sample
/// hand-uploaded mip chains), only one level is produced. [maxSize] starts at
/// the first stored level that fits ([ktx2FirstLevelWithin]) and
/// [maxMipLevels] caps the level count.
_Prepared _prepare(
  Ktx2Texture texture,
  int mode, {
  required bool mips,
  int? maxSize,
  int? maxMipLevels,
}) {
  final baseWidth = texture.pixelWidth;
  final baseHeight = math.max(1, texture.pixelHeight);
  // TODO(ktx2-cap-chainless): a file without a mip chain keeps its size under
  // maxSize here. Cooked files always carry a chain; honoring the cap for one
  // that does not means decoding to rgba8 and downsampling.
  final first = ktx2FirstLevelWithin(texture, maxSize);
  final (:width, :height) = mipSize(baseWidth, baseHeight, first);
  // The container may carry fewer levels than the allocator's chain (a
  // base-only file) or more (a chain reaching 1x1); clamp to what
  // `createTexture(mipLevelCount:)` accepts.
  var levelCount = mips
      ? math.min(
          texture.levels.length - first,
          engineMipLevelCount(width, height),
        )
      : 1;
  if (maxMipLevels != null && maxMipLevels >= 1) {
    levelCount = math.min(levelCount, maxMipLevels);
  }
  // A texture marked as carrying alpha upgrades to the family's alpha
  // format. ASTC needs no upgrade: its transcoder switches non-opaque blocks
  // to the RGBA color endpoint mode within the same 16-byte format.
  if (ktx2HasAlpha(texture)) {
    mode = switch (mode) {
      _modeBc1 => _modeBc3,
      _modeEtc2 => _modeEtc2Rgba,
      _ => mode,
    };
  }
  if (mode == _modeRgba8) {
    final levels = [
      for (var level = first; level < first + levelCount; level++)
        decodeKtx2Level(texture, level: level).rgba,
    ];
    return (levels: levels, mode: _modeRgba8, width: width, height: height);
  }
  final levels = <Uint8List>[];
  for (var level = first; level < first + levelCount; level++) {
    final size = mipSize(baseWidth, baseHeight, level);
    final blocks = ktx2LevelBlocks(texture, level);
    final blockCount = ((size.width + 3) ~/ 4) * ((size.height + 3) ~/ 4);
    levels.add(switch (mode) {
      _modeBc1 => transcodeUniversalToBc1(blocks, blockCount),
      _modeBc3 => transcodeUniversalToBc3(blocks, blockCount),
      _modeEtc2 => transcodeUniversalToEtc2Rgb(blocks, blockCount),
      _modeEtc2Rgba => transcodeUniversalToEtc2Rgba(blocks, blockCount),
      _ => transcodeUniversalToAstc4x4(blocks, blockCount),
    });
  }
  return (levels: levels, mode: mode, width: width, height: height);
}

/// Uploads prepared level bytes to a GPU texture. Must run on the main thread.
gpu.Texture _upload(_Prepared p) {
  final gpu.Texture texture;
  if (p.mode == _modeRgba8) {
    texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      p.width,
      p.height,
      mipLevelCount: p.levels.length,
    );
  } else {
    final format = switch (p.mode) {
      _modeBc1 => gpu.PixelFormat.bc1RGBAUNormInt,
      _modeBc3 => gpu.PixelFormat.bc3RGBAUNormInt,
      _modeEtc2 => gpu.PixelFormat.etc2RGB8UNormInt,
      _modeEtc2Rgba => gpu.PixelFormat.etc2RGBA8UNormInt,
      _ => gpu.PixelFormat.astc4x4LDR,
    };
    texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      p.width,
      p.height,
      format: format,
      mipLevelCount: p.levels.length,
      enableRenderTargetUsage: false,
      enableShaderWriteUsage: false,
    );
  }
  for (var level = 0; level < p.levels.length; level++) {
    texture.overwrite(ByteData.sublistView(p.levels[level]), mipLevel: level);
  }
  return texture;
}

bool _logged = false;

/// Logs the device's block-compression family support once. This doubles as the
/// device probe: running an app that loads a KTX2 texture reports which
/// families are available and therefore which upload path is taken.
void _logFamiliesOnce() {
  if (_logged) return;
  _logged = true;
  final context = gpu.gpuContext;
  debugPrint(
    'flutter_scene texture compression support: '
    'bc=${context.supportsTextureCompression(gpu.TextureCompressionFamily.bc)} '
    'etc2=${context.supportsTextureCompression(gpu.TextureCompressionFamily.etc2)} '
    'astc=${context.supportsTextureCompression(gpu.TextureCompressionFamily.astc)} '
    '(rgba8 fallback otherwise)',
  );
}
