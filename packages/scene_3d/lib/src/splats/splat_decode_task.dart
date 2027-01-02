import 'dart:typed_data';

import '../workers/decode_task.dart';
import 'splat_codec.dart';
import 'splat_data.dart';

/// A splat file and how to read it.
typedef SplatDecodeRequest = ({
  Uint8List bytes,
  SplatFormat format,
  double alphaCullThreshold,
  int maxShDegree,
  bool mirrorZ,
});

/// Parses a splat file and packs its texture texels off the main thread.
class SplatDecodeTask extends DecodeTask<SplatDecodeRequest, PackedSplats> {
  const SplatDecodeTask();

  @override
  String get name => 'splatDecode';

  @override
  PackedSplats run(SplatDecodeRequest message) =>
      decodeSplatsForIsolate(message);

  @override
  Object? encodeMessage(SplatDecodeRequest message) => {
    'bytes': tightBytes(message.bytes),
    'format': message.format.index,
    'alphaCullThreshold': message.alphaCullThreshold,
    'maxShDegree': message.maxShDegree,
    'mirrorZ': message.mirrorZ,
  };

  @override
  SplatDecodeRequest decodeMessage(Object? wire) {
    final map = wire as Map<String, Object?>;
    return (
      bytes: wireBytes(map['bytes']),
      format: SplatFormat.values[wireInt(map['format'])],
      alphaCullThreshold: (map['alphaCullThreshold'] as num).toDouble(),
      maxShDegree: wireInt(map['maxShDegree']),
      mirrorZ: map['mirrorZ'] as bool,
    );
  }

  @override
  Object? encodeResult(PackedSplats result) {
    final data = result.data;
    return {
      'count': data.count,
      'positions': data.positions,
      'scales': data.scales,
      'rotations': data.rotations,
      'colors': data.colors,
      'opacities': data.opacities,
      'sh': data.sh,
      'shDegree': data.shDegree,
      'paramsTexels': result.paramsTexels,
      'paramsWidth': result.paramsWidth,
      'paramsHeight': result.paramsHeight,
      'shTexels': result.shTexels,
      'shWidth': result.shWidth,
      'shHeight': result.shHeight,
      'shStride': result.shStride,
    };
  }

  @override
  PackedSplats decodeResult(Object? wire) {
    final map = wire as Map<String, Object?>;
    Float32List? floats(String key) =>
        map[key] == null ? null : wireFloats(map[key]);
    return PackedSplats(
      data: SplatData(
        count: wireInt(map['count']),
        positions: floats('positions')!,
        scales: floats('scales')!,
        rotations: floats('rotations')!,
        colors: floats('colors')!,
        opacities: floats('opacities')!,
        sh: floats('sh'),
        shDegree: wireInt(map['shDegree']),
      ),
      paramsTexels: floats('paramsTexels')!,
      paramsWidth: wireInt(map['paramsWidth']),
      paramsHeight: wireInt(map['paramsHeight']),
      shTexels: floats('shTexels'),
      shWidth: wireInt(map['shWidth']),
      shHeight: wireInt(map['shHeight']),
      shStride: wireInt(map['shStride']),
    );
  }
}
