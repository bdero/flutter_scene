// Regenerates `assets/dfg.bin`, the precomputed split-sum environment-BRDF
// (DFG) table the PBR and fmat lighting sample, so no app pays the
// 4.19-million-sample Monte-Carlo integration at startup.
//
//   dart run tool/generate_dfg_lut.dart
//
// The output is what `buildDfgLutHalfData()` returns (64x64 RGBA half-float)
// packed by `packDfgHalfData`, which `test/dfg_lut_asset_test.dart` re-checks.

import 'dart:io';

import 'package:scene_3d/src/material/dfg_lut_data.dart';

void main(List<String> args) {
  final path = args.isNotEmpty ? args.first : 'assets/dfg.bin';
  final watch = Stopwatch()..start();
  final half = buildDfgLutHalfData();
  watch.stop();
  final bytes = packDfgHalfData(half);
  File(path).writeAsBytesSync(bytes);
  stdout.writeln(
    'Wrote $path (${bytes.length} bytes, ${kDfgLutSize}x$kDfgLutSize packed, '
    '$kDfgLutSampleCount samples/texel) in ${watch.elapsedMilliseconds} ms.',
  );
}
