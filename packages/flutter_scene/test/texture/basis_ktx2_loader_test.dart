// Checks the upload format per device and the levels the decode produces,
// and Texture2D.fromEncodedBytes loading a KTX2 file.

@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart'
    as public_gpu
    show supportsTextureFormat;
import 'package:scene_core/src/base/assets.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/texture/basisu/basis_ktx2_loader.dart';
import 'package:scene_world_3d/src/texture/compressed_texture.dart';
import 'package:scene_world_3d/src/texture/ktx2/dfd.dart';
import 'package:scene_world_3d/src/texture/ktx2/ktx2.dart';
import 'package:scene_world_3d/src/texture/ktx2_image.dart';
import 'package:scene_world_3d/src/texture/mipmap.dart';
import 'package:scene_world_3d/src/texture/texture2d.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/gpu_available.dart';

Uint8List _fixture(String name) =>
    File('../flutter_scene/test/fixtures/ktx2/$name').readAsBytesSync();

const _astc = gpu.TextureCompressionFamily.astc;
const _bc = gpu.TextureCompressionFamily.bc;
const _etc2 = gpu.TextureCompressionFamily.etc2;

const CompressionSupport _none = [];
const CompressionSupport _mobile = [_astc, _etc2];
const CompressionSupport _desktop = [_bc];
const CompressionSupport _appleSilicon = [_astc, _bc, _etc2];

StandardKtx2Upload _choose({
  int colorModel = kDfModelEtc1s,
  bool hasAlpha = false,
  int width = 64,
  int height = 64,
  int storedLevels = 7,
  bool mips = true,
  CompressionSupport support = _appleSilicon,
  bool astcBlocks = false,
}) => chooseStandardKtx2Upload(
  colorModel: colorModel,
  hasAlpha: hasAlpha,
  width: width,
  height: height,
  storedLevels: storedLevels,
  mips: mips,
  support: support,
  astcBlocks: astcBlocks,
);

StandardKtx2Decoded _decode(
  String name, {
  required CompressionSupport support,
  bool mips = true,
}) {
  final decoded = decodeStandardKtx2ForUpload(
    (bytes: _fixture('$name.ktx2'), content: TextureContent.color),
    mips: mips,
    support: support,
  );
  expect(decoded.error, isNull);
  return decoded;
}

/// The start of the concatenated [golden] that covers [levels].
Uint8List _goldenPrefix(String golden, List<MipLevel> levels) {
  final bytes = _fixture(golden);
  final length = levels.fold<int>(0, (n, l) => n + l.pixels.length);
  return Uint8List.sublistView(bytes, 0, length);
}

Uint8List _concat(List<MipLevel> levels) {
  final builder = BytesBuilder(copy: false);
  for (final level in levels) {
    builder.add(level.pixels);
  }
  return builder.toBytes();
}

void main() {
  group('upload format choice', () {
    test('ETC1S takes the first of BC and ETC2 in preference order', () {
      expect(_choose(support: _appleSilicon), StandardKtx2Upload.bc1);
      expect(_choose(support: _mobile), StandardKtx2Upload.etc2Rgb);
      expect(_choose(support: _desktop), StandardKtx2Upload.bc1);
      expect(_choose(support: [_etc2, _bc]), StandardKtx2Upload.etc2Rgb);
      expect(_choose(support: _none), StandardKtx2Upload.rgba8);
    });

    test('ETC1S with alpha takes the alpha formats', () {
      expect(
        _choose(hasAlpha: true, support: _mobile),
        StandardKtx2Upload.etc2Rgba,
      );
      expect(
        _choose(hasAlpha: true, support: _desktop),
        StandardKtx2Upload.bc3,
      );
      expect(_choose(hasAlpha: true, support: _none), StandardKtx2Upload.rgba8);
    });

    test('ETC1S that is not whole blocks decodes to rgba8', () {
      expect(_choose(width: 20, height: 14), StandardKtx2Upload.rgba8);
      expect(_choose(width: 64, height: 30), StandardKtx2Upload.rgba8);
    });

    test('a base-only file that needs a chain decodes to rgba8', () {
      expect(_choose(storedLevels: 1), StandardKtx2Upload.rgba8);
      expect(_choose(storedLevels: 1, mips: false), StandardKtx2Upload.bc1);
    });

    test('UASTC takes ASTC or rgba8', () {
      expect(
        _choose(colorModel: kDfModelUastc, support: _mobile),
        StandardKtx2Upload.astc4x4,
      );
      expect(
        _choose(colorModel: kDfModelUastc, support: _desktop),
        StandardKtx2Upload.rgba8,
      );
      // ASTC has its own footprint, so odd sizes still upload compressed.
      expect(
        _choose(colorModel: kDfModelUastc, width: 20, height: 14),
        StandardKtx2Upload.astc4x4,
      );
    });

    test('stored ASTC 4x4 blocks upload as is, base-only included', () {
      const astc = 162; // KHR_DF_MODEL_ASTC
      for (final levels in [7, 1]) {
        expect(
          _choose(colorModel: astc, storedLevels: levels, astcBlocks: true),
          StandardKtx2Upload.astc4x4,
        );
        expect(
          _choose(
            colorModel: astc,
            storedLevels: levels,
            astcBlocks: true,
            support: _mobile,
          ),
          StandardKtx2Upload.astc4x4,
        );
      }
      // No CPU ASTC decoder: rgba8 here means the decode reports an error.
      for (final support in [_desktop, _none]) {
        expect(
          _choose(colorModel: astc, astcBlocks: true, support: support),
          StandardKtx2Upload.rgba8,
        );
      }
    });

    test('other color models decode to rgba8', () {
      expect(_choose(colorModel: 1), StandardKtx2Upload.rgba8);
    });
  });

  group('decode for upload', () {
    test('ETC1S on an ETC2 device uploads the ETC1 chain', () {
      final decoded = _decode('etc1s_srgb_mips_64', support: _mobile);
      expect(decoded.upload, StandardKtx2Upload.etc2Rgb);
      // The allocator's chain stops one level short of 1x1.
      expect([for (final l in decoded.levels) l.width], [64, 32, 16, 8, 4, 2]);
      expect(
        _concat(decoded.levels),
        _goldenPrefix('etc1s_srgb_mips_64.etc1', decoded.levels),
      );
    });

    test('ETC1S on a BC device uploads the BC1 chain', () {
      final decoded = _decode('etc1s_srgb_mips_64', support: _desktop);
      expect(decoded.upload, StandardKtx2Upload.bc1);
      expect(
        _concat(decoded.levels),
        _goldenPrefix('etc1s_srgb_mips_64.bc1', decoded.levels),
      );
    });

    test('ETC1S with alpha uploads ETC2 RGBA or BC3', () {
      final etc2 = _decode('etc1s_features_rgba_64', support: _mobile);
      expect(etc2.upload, StandardKtx2Upload.etc2Rgba);
      expect(
        _concat(etc2.levels),
        _goldenPrefix('etc1s_features_rgba_64.etc2_rgba', etc2.levels),
      );
      final bc = _decode('etc1s_features_rgba_64', support: _desktop);
      expect(bc.upload, StandardKtx2Upload.bc3);
      expect(
        _concat(bc.levels),
        _goldenPrefix('etc1s_features_rgba_64.bc3', bc.levels),
      );
    });

    test('without mip sampling only the base level is transcoded', () {
      final decoded = _decode(
        'etc1s_srgb_mips_64',
        support: _mobile,
        mips: false,
      );
      expect(decoded.levels.length, 1);
      expect(decoded.levels.single.pixels.length, 16 * 16 * 8);
    });

    test('a base-only ETC1S file gets a generated rgba8 chain', () {
      final decoded = _decode('etc1s_alpha_srgb_32', support: _mobile);
      expect(decoded.upload, StandardKtx2Upload.rgba8);
      expect(decoded.levels.length, greaterThan(1));
      expect(decoded.levels.first.pixels, _fixture('etc1s_alpha_srgb_32.rgba'));
    });

    test('ETC1S on a device without either family decodes to rgba8', () {
      final decoded = _decode('etc1s_srgb_mips_64', support: _none);
      expect(decoded.upload, StandardKtx2Upload.rgba8);
      expect(
        _concat(decoded.levels),
        _goldenPrefix('etc1s_srgb_mips_64.rgba', decoded.levels),
      );
    });

    test('UASTC on an ASTC device repacks to ASTC', () {
      final decoded = _decode('uastc_srgb_mips_zstd_64', support: _mobile);
      expect(decoded.upload, StandardKtx2Upload.astc4x4);
      expect(
        _concat(decoded.levels),
        _goldenPrefix('uastc_srgb_mips_zstd_64.astc', decoded.levels),
      );
    });

    test('a stored ASTC 4x4 file uploads its blocks without transcoding', () {
      // astc_srgb_mips_zstd_64.ktx2 = the UASTC fixture's ASTC repack
      // (uastc_srgb_mips_zstd_64.astc) stored as vkFormat ASTC_4x4_SRGB with
      // Zstandard supercompression, so the upload matches the repack exactly.
      final stored = _decode('astc_srgb_mips_zstd_64', support: _mobile);
      final repacked = _decode('uastc_srgb_mips_zstd_64', support: _mobile);
      expect(stored.upload, StandardKtx2Upload.astc4x4);
      expect(
        [for (final l in stored.levels) l.width],
        [for (final l in repacked.levels) l.width],
      );
      expect(_concat(stored.levels), _concat(repacked.levels));
      expect(
        _concat(stored.levels),
        _goldenPrefix('uastc_srgb_mips_zstd_64.astc', stored.levels),
      );
    });

    test('a stored ASTC 4x4 file without ASTC support reports an error', () {
      for (final support in [_desktop, _none]) {
        final decoded = decodeStandardKtx2ForUpload(
          (
            bytes: _fixture('astc_srgb_mips_zstd_64.ktx2'),
            content: TextureContent.color,
          ),
          mips: true,
          support: support,
        );
        expect(decoded.error, contains('needs a device that samples ASTC'));
        expect(decoded.levels, isEmpty);
      }
    });

    test('a truncated file reports an error instead of throwing', () {
      final bytes = _fixture('etc1s_srgb_mips_64.ktx2');
      final decoded = decodeStandardKtx2ForUpload(
        (
          bytes: Uint8List.sublistView(bytes, 0, bytes.length - 100),
          content: TextureContent.color,
        ),
        mips: true,
        support: _mobile,
      );
      expect(decoded.error, isNotNull);
      expect(decoded.levels, isEmpty);
    });
  });
  group('size cap (maxSize)', () {
    StandardKtx2Decoded capped(
      String name,
      int? maxSize, {
      required CompressionSupport support,
      bool mips = true,
      int? maxMipLevels,
    }) => decodeStandardKtx2ForUpload(
      (bytes: _fixture('$name.ktx2'), content: TextureContent.color),
      mips: mips,
      support: support,
      maxSize: maxSize,
      maxMipLevels: maxMipLevels,
    );

    /// [golden] past the square levels [skipped] (by width), at
    /// [bytesPerPx16] bytes per 16 pixels.
    Uint8List goldenFrom(String golden, List<int> skipped, int bytesPerPx16) {
      final bytes = _fixture(golden);
      final start = skipped.fold<int>(
        0,
        (n, s) => n + s * s * bytesPerPx16 ~/ 16,
      );
      return Uint8List.sublistView(bytes, start);
    }

    test('UASTC skips the stored levels above the cap', () {
      final decoded = capped('uastc_srgb_mips_zstd_64', 16, support: _mobile);
      expect(decoded.error, isNull);
      expect(decoded.upload, StandardKtx2Upload.astc4x4);
      expect([for (final l in decoded.levels) l.width], [16, 8, 4, 2]);
      final rest = goldenFrom('uastc_srgb_mips_zstd_64.astc', [64, 32], 16);
      expect(
        _concat(decoded.levels),
        Uint8List.sublistView(rest, 0, _concat(decoded.levels).length),
      );
    });

    test('stored ASTC 4x4 skips the stored levels above the cap', () {
      final decoded = capped('astc_srgb_mips_zstd_64', 16, support: _mobile);
      expect(decoded.error, isNull);
      expect(decoded.upload, StandardKtx2Upload.astc4x4);
      expect([for (final l in decoded.levels) l.width], [16, 8, 4, 2]);
      final rest = goldenFrom('uastc_srgb_mips_zstd_64.astc', [64, 32], 16);
      expect(
        _concat(decoded.levels),
        Uint8List.sublistView(rest, 0, _concat(decoded.levels).length),
      );
    });

    test('ETC1S skips the stored levels above the cap', () {
      final decoded = capped('etc1s_srgb_mips_64', 32, support: _mobile);
      expect(decoded.upload, StandardKtx2Upload.etc2Rgb);
      expect([for (final l in decoded.levels) l.width], [32, 16, 8, 4, 2]);
      final rest = goldenFrom('etc1s_srgb_mips_64.etc1', [64], 8);
      expect(
        _concat(decoded.levels),
        Uint8List.sublistView(rest, 0, _concat(decoded.levels).length),
      );
    });

    test('the rgba8 fallback skips the same levels', () {
      final decoded = capped('etc1s_srgb_mips_64', 32, support: _none);
      expect(decoded.upload, StandardKtx2Upload.rgba8);
      expect(decoded.levels.first.width, 32);
      final rest = goldenFrom('etc1s_srgb_mips_64.rgba', [64], 64);
      expect(
        decoded.levels.first.pixels,
        Uint8List.sublistView(rest, 0, 32 * 32 * 4),
      );
    });

    test('no cap, or a cap at or above the base, keeps every level', () {
      for (final cap in [null, 64, 4096]) {
        final decoded = capped(
          'uastc_srgb_mips_zstd_64',
          cap,
          support: _mobile,
        );
        expect(decoded.levels.first.width, 64, reason: 'cap $cap');
      }
    });

    test('a base-only file starts its generated chain at the cap', () {
      final decoded = capped('etc1s_alpha_srgb_32', 8, support: _mobile);
      expect(decoded.error, isNull);
      expect(decoded.upload, StandardKtx2Upload.rgba8);
      expect([for (final l in decoded.levels) l.width], [8, 4, 2, 1]);
    });

    test('a non-square base-only file fits by its longest side', () {
      final decoded = capped('uastc_linear_20x14', 8, support: _mobile);
      expect(decoded.error, isNull);
      expect(decoded.levels.first.width, 5);
      expect(decoded.levels.first.height, 3);
    });

    test('without mips a base-only rgba8 decode downsamples to the cap', () {
      final decoded = capped(
        'etc1s_alpha_srgb_32',
        8,
        support: _none,
        mips: false,
      );
      expect(decoded.upload, StandardKtx2Upload.rgba8);
      expect(decoded.levels, hasLength(1));
      expect(decoded.levels.single.width, 8);
    });

    test('without mips a base-only compressed upload keeps its size', () {
      final decoded = capped(
        'etc1s_alpha_srgb_32',
        8,
        support: _mobile,
        mips: false,
      );
      expect(decoded.upload, StandardKtx2Upload.etc2Rgba);
      expect(decoded.levels.single.width, 32);
    });

    test('maxMipLevels caps the stored and the generated chains', () {
      final stored = capped(
        'uastc_srgb_mips_zstd_64',
        null,
        support: _mobile,
        maxMipLevels: 2,
      );
      expect(stored.upload, StandardKtx2Upload.astc4x4);
      expect([for (final l in stored.levels) l.width], [64, 32]);
      final generated = capped(
        'etc1s_alpha_srgb_32',
        null,
        support: _mobile,
        maxMipLevels: 3,
      );
      expect([for (final l in generated.levels) l.width], [32, 16, 8]);
    });

    test('stored ASTC 4x4 honors maxMipLevels and mipmaps off', () {
      final limited = capped(
        'astc_srgb_mips_zstd_64',
        null,
        support: _mobile,
        maxMipLevels: 2,
      );
      expect(limited.upload, StandardKtx2Upload.astc4x4);
      expect([for (final l in limited.levels) l.width], [64, 32]);
      final single = capped(
        'astc_srgb_mips_zstd_64',
        16,
        support: _mobile,
        mips: false,
      );
      expect(single.upload, StandardKtx2Upload.astc4x4);
      expect([for (final l in single.levels) l.width], [16]);
    });
  });

  group('Texture2D.fromEncodedBytes with KTX2', () {
    test('rejects a KTX2 identifier with a broken header', () {
      final bytes = Uint8List(64)..setAll(0, ktx2Identifier);
      expect(
        Texture2D.fromEncodedBytes(bytes),
        throwsA(isA<Ktx2FormatException>()),
      );
    });

    TestWidgetsFlutterBinding.ensureInitialized();
    if (!gpuAvailable()) {
      // ignore: avoid_print
      print('GPU unavailable - skipping the uploads.');
      return;
    }

    test('uploads the stored levels that fit maxSize', () async {
      final bytes = _fixture('uastc_srgb_mips_zstd_64.ktx2');
      final texture = await Texture2D.fromEncodedBytes(bytes, maxSize: 16);
      expect(texture.gpuTexture.width, 16);
      expect(texture.gpuTexture.height, 16);
      final expected = decodeStandardKtx2ForUpload(
        (bytes: bytes, content: TextureContent.color),
        mips: uploadableMipChains,
        support: currentCompressionSupport(),
        maxSize: 16,
      );
      expect(texture.gpuTexture.mipLevelCount, expected.levels.length);
    });

    test('uploads only one level without mipmaps', () async {
      final texture = await Texture2D.fromEncodedBytes(
        _fixture('etc1s_srgb_mips_64.ktx2'),
        sampling: const TextureSampling(mipmaps: false),
      );
      expect(texture.gpuTexture.width, 64);
      expect(texture.gpuTexture.mipLevelCount, 1);
    });

    test('UASTC uploads as ASTC exactly where ASTC is supported', () async {
      final texture = await Texture2D.fromEncodedBytes(
        _fixture('uastc_srgb_mips_zstd_64.ktx2'),
      );
      expect(
        texture.gpuTexture.format == gpu.PixelFormat.astc4x4LDR,
        public_gpu.supportsTextureFormat(gpu.PixelFormat.astc4x4LDR),
      );
    });

    test('stored ASTC 4x4 uploads only where ASTC is supported', () async {
      final bytes = _fixture('astc_srgb_mips_zstd_64.ktx2');
      if (public_gpu.supportsTextureFormat(gpu.PixelFormat.astc4x4LDR)) {
        final texture = await Texture2D.fromEncodedBytes(bytes);
        expect(texture.gpuTexture.format, gpu.PixelFormat.astc4x4LDR);
      } else {
        await expectLater(
          Texture2D.fromEncodedBytes(bytes),
          throwsA(isA<Ktx2FormatException>()),
        );
      }
    });

    test(
      'a cooked file honors maxSize, mipmaps, and maxMipmapLevels',
      () async {
        final bytes = encodeImageToKtx2Bytes(
          Uint8List(64 * 64 * 4),
          64,
          64,
          generateMips: true,
        );
        final capped = await Texture2D.fromEncodedBytes(bytes, maxSize: 16);
        expect(capped.gpuTexture.width, 16);
        final single = await Texture2D.fromEncodedBytes(
          bytes,
          sampling: const TextureSampling(mipmaps: false),
        );
        expect(single.gpuTexture.mipLevelCount, 1);
        final limited = await Texture2D.fromEncodedBytes(
          bytes,
          sampling: const TextureSampling(maxMipmapLevels: 2),
        );
        expect(limited.gpuTexture.mipLevelCount, lessThanOrEqualTo(2));
      },
    );

    test('fromAsset reads a KTX2 file from an AssetSource', () async {
      final texture = await Texture2D.fromAsset(
        'textures/stone.ktx2',
        bundle: _FixtureSource({
          'textures/stone.ktx2': _fixture('uastc_srgb_mips_zstd_64.ktx2'),
        }),
        maxSize: 32,
      );
      expect(texture.gpuTexture.width, 32);
    });
  });
}

/// An [AssetSource] over in-memory files.
class _FixtureSource extends AssetSource {
  _FixtureSource(this.files);

  final Map<String, Uint8List> files;

  @override
  Future<ByteData> load(String key) async {
    final bytes = files[key];
    if (bytes == null) throw AssetNotFoundException(key);
    return ByteData.sublistView(bytes);
  }
}
