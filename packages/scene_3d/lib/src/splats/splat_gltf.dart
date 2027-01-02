// Decoder for glTF files that carry Gaussian splats through the
// KHR_gaussian_splatting extension.
//
// The extension sits on a mesh primitive drawn as points. Its attributes
// hold a splat each, a position, a unit quaternion, a linear scale, an
// activated opacity, and spherical-harmonic coefficients a VEC3 apiece. A
// primitive may instead carry a whole SPZ file in a buffer view, through
// KHR_gaussian_splatting_compression_spz_2.

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_3d/src/splats/splat_codec.dart' show SplatDecodeOptions;
import 'package:scene_3d/src/splats/splat_data.dart';
import 'package:scene_3d/src/splats/splat_decode_support.dart';
import 'package:scene_3d/src/splats/splat_spz.dart';

/// The extension a splat primitive declares.
const String kGltfSplatExtension = 'KHR_gaussian_splatting';

/// The extension that stores a primitive's splats as an SPZ file.
const String kGltfSplatSpzExtension =
    'KHR_gaussian_splatting_compression_spz_2';

/// Whether [bytes] start like a binary glTF.
bool looksLikeGlb(Uint8List bytes) =>
    bytes.length >= 12 &&
    bytes[0] == 0x67 &&
    bytes[1] == 0x6C &&
    bytes[2] == 0x54 &&
    bytes[3] == 0x46;

/// The splats of a glTF and the color space its extension states.
typedef GltfSplats = ({SplatData data, SplatColorSpace colorSpace});

/// Parses the first splat primitive of a glTF, a binary `.glb` or a `.gltf`
/// whose buffers are embedded as data URIs.
///
/// The data is in the glTF frame, +Y up, and is returned as stored. The
/// primitive's node transform is not applied.
// TODO(splats-gltf): apply node transforms and merge every splat primitive
// of the default scene, and resolve external buffer files through the asset
// source.
GltfSplats parseSplatGltf(
  Uint8List bytes, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
}) {
  final Map<String, Object?> json;
  Uint8List? binary;
  if (looksLikeGlb(bytes)) {
    if (readUint32(bytes, 4) != 2) {
      throw const FormatException('Only glTF version 2 is supported.');
    }
    Map<String, Object?>? parsed;
    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final length = readUint32(bytes, offset);
      final type = readUint32(bytes, offset + 4);
      final start = offset + 8;
      if (start + length > bytes.length) {
        throw const FormatException('glTF chunk is truncated.');
      }
      if (type == 0x4E4F534A) {
        parsed = _jsonOf(Uint8List.sublistView(bytes, start, start + length));
      } else if (type == 0x004E4942) {
        binary ??= Uint8List.sublistView(bytes, start, start + length);
      }
      offset = start + length;
    }
    if (parsed == null) {
      throw const FormatException('glTF has no JSON chunk.');
    }
    json = parsed;
  } else {
    json = _jsonOf(bytes);
  }

  final gltf = _Gltf(json, binary);
  for (final mesh in _maps(json['meshes'])) {
    for (final primitive in _maps(mesh['primitives'])) {
      final extensions = primitive['extensions'];
      if (extensions is! Map<String, Object?>) continue;
      final splat = extensions[kGltfSplatExtension];
      if (splat is! Map<String, Object?>) continue;
      final colorSpace = splat['colorSpace'] == 'lin_rec709_display'
          ? SplatColorSpace.linear
          : SplatColorSpace.displayReferred;
      final nested = splat['extensions'];
      if (nested is Map<String, Object?>) {
        final spz = nested[kGltfSplatSpzExtension];
        if (spz is Map<String, Object?> && spz['bufferView'] is num) {
          return (
            data: parseSplatSpz(
              gltf.bufferView((spz['bufferView'] as num).toInt()),
              options: options,
            ),
            colorSpace: colorSpace,
          );
        }
      }
      return (
        data: _decodePrimitive(gltf, primitive, options),
        colorSpace: colorSpace,
      );
    }
  }
  throw const FormatException(
    'glTF has no primitive with $kGltfSplatExtension.',
  );
}

SplatData _decodePrimitive(
  _Gltf gltf,
  Map<String, Object?> primitive,
  SplatDecodeOptions options,
) {
  final attributes = primitive['attributes'];
  if (attributes is! Map<String, Object?>) {
    throw const FormatException('glTF splat primitive has no attributes.');
  }
  Float32List require(String semantic, int components) {
    final index = attributes[semantic];
    if (index is! num) {
      throw FormatException('glTF splat primitive is missing $semantic.');
    }
    return gltf.accessor(index.toInt(), components);
  }

  const prefix = '$kGltfSplatExtension:';
  final positions = require('POSITION', 3);
  final count = positions.length ~/ 3;
  final rotations = require('${prefix}ROTATION', 4);
  final scales = require('${prefix}SCALE', 3);
  final opacities = require('${prefix}OPACITY', 1);
  final dc = require('${prefix}SH_DEGREE_0_COEF_0', 3);
  for (final (name, list, stride) in [
    ('ROTATION', rotations, 4),
    ('SCALE', scales, 3),
    ('OPACITY', opacities, 1),
    ('SH_DEGREE_0_COEF_0', dc, 3),
  ]) {
    if (list.length != count * stride) {
      throw FormatException('glTF splat attribute $name has the wrong count.');
    }
  }

  // A degree is present when all of its coefficients are.
  var fileDegree = 0;
  for (var l = 1; l <= 3; l++) {
    var complete = true;
    for (var n = 0; n < 2 * l + 1; n++) {
      complete &= attributes['${prefix}SH_DEGREE_${l}_COEF_$n'] is num;
    }
    if (!complete) break;
    fileDegree = l;
  }
  final degree = keptSplatDegree(fileDegree, options.maxShDegree);
  final out = SplatData.zeroed(count, shDegree: degree);
  out.positions.setAll(0, positions);
  out.scales.setAll(0, scales);
  for (var i = 0; i < count; i++) {
    final q = i * 4;
    writeSplatRotation(
      out.rotations,
      i,
      rotations[q],
      rotations[q + 1],
      rotations[q + 2],
      rotations[q + 3],
    );
    out.opacities[i] = opacities[i].clamp(0.0, 1.0);
  }
  for (var i = 0; i < count * 3; i++) {
    out.colors[i] = 0.5 + kSplatShC0 * dc[i];
  }
  final sh = out.sh;
  if (sh != null) {
    final kept = SplatData.shRestCoeffCount(degree);
    for (var l = 1; l <= degree; l++) {
      for (var n = 0; n < 2 * l + 1; n++) {
        // Coefficients run from the lowest order of each degree, so this one
        // is rest index l squared minus one plus n.
        final coefficient = l * l - 1 + n;
        final values = require('${prefix}SH_DEGREE_${l}_COEF_$n', 3);
        if (values.length != count * 3) {
          throw const FormatException(
            'glTF splat SH attribute has the wrong count.',
          );
        }
        for (var i = 0; i < count; i++) {
          sh.setRange(
            (i * kept + coefficient) * 3,
            (i * kept + coefficient) * 3 + 3,
            values,
            i * 3,
          );
        }
      }
    }
  }
  return cullSplatsByAlpha(out, options.alphaCullThreshold);
}

Map<String, Object?> _jsonOf(Uint8List bytes) {
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException catch (error) {
    throw FormatException('glTF JSON is malformed ($error).');
  }
  if (json is! Map<String, Object?>) {
    throw const FormatException('glTF JSON is not an object.');
  }
  return json;
}

Iterable<Map<String, Object?>> _maps(Object? list) =>
    list is List ? list.whereType<Map<String, Object?>>() : const [];

class _Gltf {
  _Gltf(this.json, this.binary);

  final Map<String, Object?> json;
  final Uint8List? binary;
  final Map<int, Uint8List> _buffers = {};

  Map<String, Object?> _entry(String list, int index) {
    final entries = json[list];
    if (entries is! List || index < 0 || index >= entries.length) {
      throw FormatException('glTF has no $list[$index].');
    }
    return entries[index] as Map<String, Object?>;
  }

  Uint8List _buffer(int index) => _buffers[index] ??= () {
    final buffer = _entry('buffers', index);
    final uri = buffer['uri'];
    if (uri == null) {
      final chunk = binary;
      if (chunk == null || index != 0) {
        throw const FormatException('glTF buffer has no data.');
      }
      return chunk;
    }
    if (uri is String && uri.startsWith('data:')) {
      final comma = uri.indexOf(',');
      if (comma < 0) throw const FormatException('glTF data URI is malformed.');
      return base64.decode(uri.substring(comma + 1));
    }
    throw FormatException(
      'glTF buffer "$uri" is an external file, which the splat loader does '
      'not fetch. Use a .glb or embed the buffer.',
    );
  }();

  /// The bytes of buffer view [index].
  Uint8List bufferView(int index) {
    final view = _entry('bufferViews', index);
    final buffer = _buffer((view['buffer'] as num).toInt());
    final offset = (view['byteOffset'] as num?)?.toInt() ?? 0;
    final length = (view['byteLength'] as num).toInt();
    if (offset + length > buffer.length) {
      throw const FormatException('glTF buffer view runs past its buffer.');
    }
    return Uint8List.sublistView(buffer, offset, offset + length);
  }

  /// Accessor [index] as floats, [components] per element, with normalized
  /// integers mapped to their unit ranges.
  Float32List accessor(int index, int components) {
    final accessor = _entry('accessors', index);
    const sizes = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4};
    if (sizes[accessor['type']] != components) {
      throw FormatException(
        'glTF accessor $index is ${accessor['type']}, expected '
        '$components components.',
      );
    }
    if (accessor['sparse'] != null) {
      throw const FormatException(
        'Sparse glTF accessors are not supported for splats.',
      );
    }
    final count = (accessor['count'] as num).toInt();
    final out = Float32List(count * components);
    final viewIndex = accessor['bufferView'];
    // An accessor with no buffer view reads as zeros.
    if (viewIndex is! num) return out;
    final view = _entry('bufferViews', viewIndex.toInt());
    final bytes = bufferView(viewIndex.toInt());
    final componentType = (accessor['componentType'] as num).toInt();
    final normalized = accessor['normalized'] == true;
    final size = switch (componentType) {
      5120 || 5121 => 1,
      5122 || 5123 => 2,
      5125 || 5126 => 4,
      _ => throw FormatException(
        'glTF accessor $index has an unknown component type.',
      ),
    };
    final stride = (view['byteStride'] as num?)?.toInt() ?? size * components;
    final start = (accessor['byteOffset'] as num?)?.toInt() ?? 0;
    if (count > 0 &&
        start + (count - 1) * stride + size * components > bytes.length) {
      throw const FormatException('glTF accessor runs past its buffer view.');
    }
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < count; i++) {
      for (var c = 0; c < components; c++) {
        final o = start + i * stride + c * size;
        out[i * components + c] = switch (componentType) {
          5120 =>
            normalized
                ? (data.getInt8(o) / 127.0).clamp(-1.0, 1.0)
                : data.getInt8(o).toDouble(),
          5121 =>
            normalized ? data.getUint8(o) / 255.0 : data.getUint8(o).toDouble(),
          5122 =>
            normalized
                ? (data.getInt16(o, Endian.little) / 32767.0).clamp(-1.0, 1.0)
                : data.getInt16(o, Endian.little).toDouble(),
          5123 =>
            normalized
                ? data.getUint16(o, Endian.little) / 65535.0
                : data.getUint16(o, Endian.little).toDouble(),
          5125 => data.getUint32(o, Endian.little).toDouble(),
          _ => data.getFloat32(o, Endian.little),
        };
      }
    }
    return out;
  }
}
