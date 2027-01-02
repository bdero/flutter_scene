/// The off-isolate decode of a high-dynamic-range equirect image, in a
/// library of its own so a web page fetches the HDR and EXR decoders only
/// when it loads one.
// ignore_for_file: invalid_use_of_internal_member
library;

import 'dart:typed_data';

import 'package:scene_3d/src/material/environment.dart';
import 'package:scene_3d/src/material/equirect_image.dart';

/// Isolate entry point for EnvironmentMap.fromEquirectImageBytes. Decodes an
/// HDR/EXR equirect off the platform thread and, when projectSh is set, also
/// projects its diffuse SH there (so the main isolate does not re-scan the
/// pixels). Returns the linear pixels, dimensions, and the flattened SH (or
/// null). The caller only reaches here after detecting a non-LDR source.
(Float32List, int, int, Float32List?) decodeEquirectHdrOnIsolate(
  (Uint8List, int, bool) message,
) {
  final (bytes, maxWidth, projectSh) = message;
  final decoded = decodeEquirectHdrImage(bytes, maxWidth: maxWidth)!;
  Float32List? sh;
  if (projectSh) {
    final coefficients =
        EnvironmentMap.projectLinearEquirectToSphericalHarmonics(
          decoded.pixels,
          decoded.width,
          decoded.height,
        );
    sh = Float32List(coefficients.length * 3);
    for (var i = 0; i < coefficients.length; i++) {
      sh[i * 3] = coefficients[i].x;
      sh[i * 3 + 1] = coefficients[i].y;
      sh[i * 3 + 2] = coefficients[i].z;
    }
  }
  return (decoded.pixels, decoded.width, decoded.height, sh);
}
