// Times the Brotli decoder on the given streams, or on the largest fixtures
// when none are given.
//
//   dart run tool/time_brotli.dart [stream.br ...]
import 'dart:io';

// ignore: implementation_imports
import 'package:scene_text/src/font/brotli.dart';

const _fixtures = [
  'test/brotli/mixed.q0.w22.br',
  'test/brotli/mixed.q5.w16.br',
  'test/brotli/mixed.q11.w24.br',
  'test/brotli/font.q11.w22.br',
  'test/brotli/text.q11.w22.br',
];

void main(List<String> arguments) {
  for (final path in arguments.isEmpty ? _fixtures : arguments) {
    final stream = File(path).readAsBytesSync();
    var decoded = brotliDecode(stream);
    final warmUp = Stopwatch()..start();
    while (warmUp.elapsedMilliseconds < 500) {
      decoded = brotliDecode(stream);
    }
    var rounds = 0;
    final watch = Stopwatch()..start();
    while (watch.elapsedMilliseconds < 2000) {
      decoded = brotliDecode(stream);
      rounds++;
    }
    final megabytes = decoded.length * rounds / 1e6;
    final rate = megabytes / (watch.elapsedMicroseconds / 1e6);
    stdout.writeln(
      '$path, ${stream.length} to ${decoded.length} bytes, '
      '${rate.toStringAsFixed(1)} MB/s',
    );
  }
}
