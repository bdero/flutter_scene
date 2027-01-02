// Decoder for the SOG splat format.
//
// A SOG is a `meta.json` and a set of images, loose or zipped together,
// whose pixels hold one splat each in row-major order. Positions are 16 bits
// an axis split over two images, scales and colors index 256-entry
// codebooks, and spherical harmonics index a palette of centroids. This
// reads versions 1 to 3 of the format.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:image/image.dart' as img;

import 'package:scene_3d/src/splats/splat_codec.dart' show SplatDecodeOptions;
import 'package:scene_3d/src/splats/splat_data.dart';
import 'package:scene_3d/src/splats/splat_decode_support.dart';

/// Whether [bytes] start like a zip archive, the bundled form of a SOG.
bool looksLikeZip(Uint8List bytes) =>
    bytes.length >= 4 &&
    bytes[0] == 0x50 &&
    bytes[1] == 0x4B &&
    bytes[2] == 0x03 &&
    bytes[3] == 0x04;

/// The image files a SOG's `meta.json` ([meta], its bytes) names, for a
/// loader that fetches a loose SOG file by file.
List<String> sogImageNames(Uint8List meta) {
  final json = _metaOf(meta);
  return [
    for (final section in ['means', 'scales', 'quats', 'sh0', 'shN'])
      if (json[section] case {'files': final List<Object?> files})
        ...files.cast<String>(),
  ];
}

/// Parses a bundled SOG, a zip of `meta.json` and its images.
SplatData parseSplatSog(
  Uint8List bytes, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
}) {
  final files = <String, Uint8List>{};
  final archive = ZipDecoder().decodeBytes(bytes);
  for (final entry in archive.files) {
    if (!entry.isFile) continue;
    // Keyed by base name, so an archive that wraps its files in a folder
    // still resolves.
    files[entry.name.split('/').last] = entry.content;
  }
  return parseSplatSogFiles(files, options: options);
}

/// Parses a SOG from its [files] by name, `meta.json` and each image it
/// names.
SplatData parseSplatSogFiles(
  Map<String, Uint8List> files, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
}) {
  final metaBytes = files['meta.json'];
  if (metaBytes == null) {
    throw const FormatException('SOG is missing meta.json.');
  }
  final meta = _metaOf(metaBytes);
  final version = (meta['version'] as num?)?.toInt() ?? 1;
  if (version < 1 || version > 3) {
    throw FormatException('Unsupported SOG version $version.');
  }

  Map<String, Object?> section(String name) {
    final value = meta[name];
    if (value is! Map<String, Object?>) {
      throw FormatException('SOG meta.json is missing "$name".');
    }
    return value;
  }

  _Pixels image(Map<String, Object?> from, int index) {
    final names = from['files'];
    if (names is! List || names.length <= index) {
      throw const FormatException('SOG meta.json names too few files.');
    }
    final name = names[index] as String;
    final bytes = files[name.split('/').last];
    if (bytes == null) throw FormatException('SOG is missing "$name".');
    return _Pixels.decode(bytes, name);
  }

  List<double> numbers(Map<String, Object?> from, String key, int length) {
    final value = from[key];
    if (value is! List || value.length < length) {
      throw FormatException('SOG meta.json is missing "$key".');
    }
    return [for (final v in value) (v as num).toDouble()];
  }

  final means = section('means');
  final scales = section('scales');
  final quats = section('quats');
  final sh0 = section('sh0');

  final meansLow = image(means, 0);
  final meansHigh = image(means, 1);
  final scalePixels = image(scales, 0);
  final quatPixels = image(quats, 0);
  final sh0Pixels = image(sh0, 0);
  final capacity = meansLow.width * meansLow.height;
  final count =
      (meta['count'] as num?)?.toInt() ??
      ((means['shape'] as List?)?.first as num?)?.toInt() ??
      capacity;
  for (final pixels in [meansHigh, scalePixels, quatPixels, sh0Pixels]) {
    if (pixels.width * pixels.height < count) {
      throw const FormatException('A SOG image holds too few splats.');
    }
  }
  if (capacity < count) {
    throw const FormatException('A SOG image holds too few splats.');
  }

  // Spherical harmonics, a palette entry per splat.
  final shN = meta['shN'];
  _Pixels? centroids, labels;
  var fileCoeffs = 0;
  var paletteSize = 0;
  List<double>? shCodebook;
  var shMin = 0.0, shMax = 0.0;
  if (shN is Map<String, Object?>) {
    centroids = image(shN, 0);
    labels = image(shN, 1);
    fileCoeffs = switch ((shN['bands'] as num?)?.toInt()) {
      final int bands when bands >= 1 && bands <= 4 => splatRestCoefficients(
        bands,
      ),
      // Version 1 leaves the band count to the centroid image's width.
      _ => centroids.width ~/ 64,
    };
    if (splatDegreeOfRestCount(fileCoeffs) == null ||
        centroids.width < 64 * fileCoeffs) {
      throw const FormatException('SOG centroid image has an odd width.');
    }
    paletteSize = (shN['count'] as num?)?.toInt() ?? (centroids.height * 64);
    if (version == 1) {
      shMin = (shN['mins'] as num).toDouble();
      shMax = (shN['maxs'] as num).toDouble();
    } else {
      shCodebook = numbers(shN, 'codebook', 256);
    }
  }
  final fileDegree = splatDegreeOfRestCount(fileCoeffs) ?? 0;
  final degree = keptSplatDegree(fileDegree, options.maxShDegree);
  final kept = SplatData.shRestCoeffCount(degree);

  final meanMins = numbers(means, 'mins', 3);
  final meanMaxs = numbers(means, 'maxs', 3);
  final List<double>? scaleCodebook, colorCodebook;
  final List<double>? scaleMins, scaleMaxs, colorMins, colorMaxs;
  if (version == 1) {
    scaleCodebook = colorCodebook = null;
    scaleMins = numbers(scales, 'mins', 3);
    scaleMaxs = numbers(scales, 'maxs', 3);
    colorMins = numbers(sh0, 'mins', 4);
    colorMaxs = numbers(sh0, 'maxs', 4);
  } else {
    scaleCodebook = numbers(scales, 'codebook', 256);
    colorCodebook = numbers(sh0, 'codebook', 256);
    scaleMins = scaleMaxs = colorMins = colorMaxs = null;
  }

  final out = SplatData.zeroed(count, shDegree: degree);
  final outSh = out.sh;
  for (var i = 0; i < count; i++) {
    final o = i * 4, p = i * 3;
    for (var k = 0; k < 3; k++) {
      // Sixteen bits between the bounds, in a log domain that keeps
      // precision near the origin.
      final q = meansHigh.rgba[o + k] * 256 + meansLow.rgba[o + k];
      final n = _lerp(meanMins[k], meanMaxs[k], q / 65535.0);
      out.positions[p + k] = n < 0 ? -(math.exp(-n) - 1.0) : math.exp(n) - 1.0;

      final scaleByte = scalePixels.rgba[o + k];
      out.scales[p + k] = math.exp(
        scaleCodebook != null
            ? scaleCodebook[scaleByte]
            : _lerp(scaleMins![k], scaleMaxs![k], scaleByte / 255.0),
      );

      final colorByte = sh0Pixels.rgba[o + k];
      final dc = colorCodebook != null
          ? colorCodebook[colorByte]
          : _lerp(colorMins![k], colorMaxs![k], colorByte / 255.0);
      out.colors[p + k] = 0.5 + kSplatShC0 * dc;
    }

    final alpha = sh0Pixels.rgba[o + 3];
    out.opacities[i] = switch (version) {
      // A logit between the bounds.
      1 =>
        1.0 /
            (1.0 +
                math.exp(-_lerp(colorMins![3], colorMaxs![3], alpha / 255.0))),
      2 => alpha / 255.0,
      // A square root curve reaching 1 at byte 204. The format allows
      // opacity past 1, which this renderer does not draw.
      _ => math.min(1.0, (alpha / 204.0) * (alpha / 204.0)),
    };

    if (version == 3) {
      // A rotation vector whose length is the half angle over a quarter
      // turn.
      final px = (quatPixels.rgba[o] - 128) / 127.0;
      final py = (quatPixels.rgba[o + 1] - 128) / 127.0;
      final pz = (quatPixels.rgba[o + 2] - 128) / 127.0;
      final r = math.sqrt(px * px + py * py + pz * pz);
      final theta = math.pi / 2 * r;
      final k = r > 0 ? math.sin(theta) / r : 0.0;
      writeSplatRotation(
        out.rotations,
        i,
        px * k,
        py * k,
        pz * k,
        math.cos(theta),
      );
    } else {
      // The three smallest components in w, x, y, z order, the dropped
      // one's index in alpha above 252.
      final a = (quatPixels.rgba[o] / 255.0 - 0.5) * math.sqrt2;
      final b = (quatPixels.rgba[o + 1] / 255.0 - 0.5) * math.sqrt2;
      final c = (quatPixels.rgba[o + 2] / 255.0 - 0.5) * math.sqrt2;
      final d = math.sqrt(math.max(0.0, 1.0 - (a * a + b * b + c * c)));
      switch (quatPixels.rgba[o + 3] - 252) {
        case 0:
          writeSplatRotation(out.rotations, i, a, b, c, d);
        case 1:
          writeSplatRotation(out.rotations, i, d, b, c, a);
        case 2:
          writeSplatRotation(out.rotations, i, b, d, c, a);
        case 3:
          writeSplatRotation(out.rotations, i, b, c, d, a);
        default:
          writeSplatRotation(out.rotations, i, 0, 0, 0, 1);
      }
    }

    if (outSh != null && centroids != null && labels != null) {
      var label = labels.rgba[o] + labels.rgba[o + 1] * 256;
      if (version == 3) label += labels.rgba[o + 2] * 65536;
      if (label >= paletteSize) continue;
      // Sixty-four palette entries a row, a pixel a coefficient.
      final row = label ~/ 64;
      final column = (label % 64) * fileCoeffs;
      if (row >= centroids.height) continue;
      final base = (row * centroids.width + column) * 4;
      final dst = i * kept * 3;
      for (var c = 0; c < kept; c++) {
        for (var channel = 0; channel < 3; channel++) {
          final byte = centroids.rgba[base + c * 4 + channel];
          outSh[dst + c * 3 + channel] = shCodebook != null
              ? shCodebook[byte]
              : _lerp(shMin, shMax, byte / 255.0);
        }
      }
    }
  }
  return cullSplatsByAlpha(out, options.alphaCullThreshold);
}

Map<String, Object?> _metaOf(Uint8List bytes) {
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException catch (error) {
    throw FormatException('SOG meta.json is not valid JSON ($error).');
  }
  if (json is! Map<String, Object?>) {
    throw const FormatException('SOG meta.json is not an object.');
  }
  return json;
}

class _Pixels {
  _Pixels(this.width, this.height, this.rgba);

  // Straight 8-bit RGBA, read as numbers with no color management, as the
  // format requires.
  factory _Pixels.decode(Uint8List bytes, String name) {
    final image = bytes.length >= 12 && bytes[0] == 0x52 && bytes[8] == 0x57
        ? img.WebPDecoder().decode(bytes)
        : img.decodeImage(bytes);
    if (image == null) {
      throw FormatException('Could not decode the SOG image "$name".');
    }
    final rgba = image.numChannels == 4 && image.format == img.Format.uint8
        ? image
        : image.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
    return _Pixels(
      rgba.width,
      rgba.height,
      rgba.getBytes(order: img.ChannelOrder.rgba),
    );
  }

  final int width;
  final int height;
  final Uint8List rgba;
}

double _lerp(double a, double b, double t) => a * (1.0 - t) + b * t;
