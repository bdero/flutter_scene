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
  Map<String, Uint8List>? files,
  int stride,
});

/// Parses a splat file in one of the two uncompressed layouts and packs its
/// texture texels off the main thread. The container formats have a task of
/// their own, `ContainerSplatDecodeTask`, which shares this one's wire form.
class SplatDecodeTask extends DecodeTask<SplatDecodeRequest, PackedSplats> {
  const SplatDecodeTask();

  @override
  String get name => 'splatDecode';

  @override
  PackedSplats run(SplatDecodeRequest message) => decodeSplats(
    message.bytes,
    message.format,
    options: splatDecodeOptionsOf(
      alphaCullThreshold: message.alphaCullThreshold,
      maxShDegree: message.maxShDegree,
      mirrorZ: message.mirrorZ,
      stride: message.stride,
    ),
  );

  @override
  Object? encodeMessage(SplatDecodeRequest message) => {
    'bytes': tightBytes(message.bytes),
    'format': message.format.index,
    'alphaCullThreshold': message.alphaCullThreshold,
    'maxShDegree': message.maxShDegree,
    'mirrorZ': message.mirrorZ,
    'stride': message.stride,
    // A loose SOG's files by name, in place of the bytes.
    'files': message.files == null
        ? null
        : {
            for (final MapEntry(:key, :value) in message.files!.entries)
              key: tightBytes(value),
          },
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
      stride: wireInt(map['stride']),
      files: switch (map['files']) {
        final Map<Object?, Object?> files => {
          for (final MapEntry(:key, :value) in files.entries)
            key as String: wireBytes(value),
        },
        _ => null,
      },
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
      'fileColorSpace': result.fileColorSpace?.index,
      'orderedByImportance': result.orderedByImportance,
      'stride': result.stride,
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
      fileColorSpace: switch (map['fileColorSpace']) {
        final num index => SplatColorSpace.values[index.toInt()],
        _ => null,
      },
      orderedByImportance: map['orderedByImportance'] as bool,
      stride: wireInt(map['stride']),
    );
  }
}
