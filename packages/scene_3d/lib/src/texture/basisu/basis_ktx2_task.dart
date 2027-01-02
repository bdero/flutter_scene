import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import '../../workers/decode_task.dart';
import '../mipmap.dart';
import 'basis_ktx2_loader.dart';

/// One standard KTX2 file to decode for a device.
typedef StandardKtx2Job = ({
  StandardKtx2Request request,
  bool mips,
  CompressionSupport support,
  int? maxSize,
  int? maxMipLevels,
});

/// Transcodes one standard KTX2 file to the format its device uploads, off
/// the main thread. Each file is its own task, so a batch spreads across
/// the workers.
class StandardKtx2Task
    extends DecodeTask<StandardKtx2Job, StandardKtx2Decoded> {
  const StandardKtx2Task();

  @override
  String get name => 'standardKtx2';

  @override
  StandardKtx2Decoded run(StandardKtx2Job message) =>
      decodeStandardKtx2ForUpload(
        message.request,
        mips: message.mips,
        support: message.support,
        maxSize: message.maxSize,
        maxMipLevels: message.maxMipLevels,
      );

  @override
  Object? encodeMessage(StandardKtx2Job message) => {
    'bytes': tightBytes(message.request.bytes),
    'content': message.request.content.index,
    'mips': message.mips,
    'support': [for (final family in message.support) family.index],
    'maxSize': message.maxSize,
    'maxMipLevels': message.maxMipLevels,
  };

  @override
  StandardKtx2Job decodeMessage(Object? wire) {
    final map = wire as Map<String, Object?>;
    final maxSize = map['maxSize'];
    final maxMipLevels = map['maxMipLevels'];
    return (
      request: (
        bytes: wireBytes(map['bytes']),
        content: TextureContent.values[wireInt(map['content'])],
      ),
      mips: map['mips'] as bool,
      support: [
        for (final family in map['support'] as List)
          gpu.TextureCompressionFamily.values[wireInt(family)],
      ],
      maxSize: maxSize == null ? null : wireInt(maxSize),
      maxMipLevels: maxMipLevels == null ? null : wireInt(maxMipLevels),
    );
  }

  @override
  Object? encodeResult(StandardKtx2Decoded result) => {
    'error': result.error,
    'upload': result.upload.index,
    'levels': [
      for (final level in result.levels)
        {
          'width': level.width,
          'height': level.height,
          // Levels cut from one allocation would each drag it along.
          'pixels': _own(level.pixels),
        },
    ],
  };

  @override
  StandardKtx2Decoded decodeResult(Object? wire) {
    final map = wire as Map<String, Object?>;
    return (
      error: map['error'] as String?,
      upload: StandardKtx2Upload.values[wireInt(map['upload'])],
      levels: [
        for (final level in map['levels'] as List)
          MipLevel(
            wireInt((level as Map<String, Object?>)['width']),
            wireInt(level['height']),
            wireBytes(level['pixels']),
          ),
      ],
    );
  }

  static Uint8List _own(Uint8List bytes) =>
      bytes.offsetInBytes == 0 &&
          bytes.lengthInBytes == bytes.buffer.lengthInBytes
      ? bytes
      : Uint8List.fromList(bytes);
}
