// The files under test/shader_bundle_wire pin the wire format of shader
// bundles. A change that moves one byte of a built bundle, or one field read
// back from a bundle, fails here.
//
// `built_*.bin` is what the bundle builders wrote for the samples in
// support/shader_bundle_samples.dart. The native engine reads what the
// builders write, so these bytes only change on purpose.
//
// `real_wire.bin` is what the shader compiler wrote for the sources in
// test/shader_bundle_wire/src, compiled from that directory with
//
//   impellerc --sl=real_wire.bin --gles-language-version=300 \
//     --include=. --include=<impellerc directory>/shader_lib \
//     '--shader-bundle={"WireVertex":{"type":"vertex","file":"wire.vert"},
//       "WireFragment":{"type":"fragment","file":"wire.frag"},
//       "WireKernel":{"type":"compute","file":"wire.comp"}}'
//
// `trimmed_editor_debug.bin` is the editor's debug bundle as a macOS build
// left it, the compiler's output rewritten to hold one backend.
//
// `*.txt` is every field read back from the bundle of the same name.
//
// The fixtures and the digests below were first taken from the reader and
// builders that came before these, which holds the two to the same bytes.
//
// After changing the samples or adding a bundle, rewrite the built bundles,
// the dumps and support/shader_bundle_vectors.g.dart with
//
//   UPDATE_SHADER_BUNDLE_FIXTURES=1 flutter test \
//     test/shader_bundle_wire_fixtures_test.dart
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/fmat/target_shader_bundle.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

import 'support/shader_bundle_samples.dart';
import 'support/shader_bundle_vectors.g.dart';

/// Tests run from the engine package (flutter_test_config.dart).
final Directory _fixtures = Directory(
  '../flutter_scene/test/shader_bundle_wire',
);

final bool _update =
    Platform.environment['UPDATE_SHADER_BUNDLE_FIXTURES'] == '1';

File _file(String name) => File('${_fixtures.path}/$name');

/// The bundles in the fixture directory, by name.
Map<String, Uint8List> _bundles() => {
  for (final file
      in _fixtures.listSync().whereType<File>().toList()
        ..sort((a, b) => a.path.compareTo(b.path)))
    if (file.path.endsWith('.bin'))
      file.uri.pathSegments.last.replaceAll('.bin', ''): file.readAsBytesSync(),
};

/// The source of support/shader_bundle_vectors.g.dart for [bundles].
String _vectorsSource(Map<String, Uint8List> bundles) {
  final out = StringBuffer()
    ..writeln('// Written by shader_bundle_wire_fixtures_test.dart from the')
    ..writeln('// files in test/shader_bundle_wire. Do not edit by hand.')
    ..writeln()
    ..writeln('/// The length and CRC-32 of each fixture bundle, then the')
    ..writeln('/// CRC-32 of its field dump.')
    ..writeln('const Map<String, (int, int, int)> shaderBundleDigests = {');
  String hex(int value) => '0x${value.toRadixString(16).padLeft(8, '0')}';
  for (final MapEntry(key: name, value: bytes) in bundles.entries) {
    final dump = utf8.encode(dumpShaderBundle(fb.ShaderBundle(bytes)));
    out.writeln(
      "  '$name': (${bytes.length}, ${hex(crc32(bytes))}, "
      '${hex(crc32(dump))}),',
    );
  }
  out
    ..writeln('};')
    ..writeln()
    ..writeln('/// The bundles the shader compiler wrote, in base64.')
    ..writeln('const Map<String, String> shaderBundleVectors = {');
  for (final MapEntry(key: name, value: bytes) in bundles.entries) {
    if (!name.startsWith('real_')) continue;
    final text = base64.encode(bytes);
    out.writeln("  '$name':");
    for (var start = 0; start < text.length; start += 68) {
      final end = start + 68 < text.length ? start + 68 : text.length;
      out.writeln(
        "      '${text.substring(start, end)}'"
        '${end == text.length ? ',' : ''}',
      );
    }
  }
  out.writeln('};');
  return out.toString();
}

void main() {
  if (_update) {
    test('rewrites the fixtures', () {
      for (final MapEntry(key: name, value: build)
          in shaderBundleSamples.entries) {
        _file('$name.bin').writeAsBytesSync(build());
      }
      final bundles = _bundles();
      for (final MapEntry(key: name, value: bytes) in bundles.entries) {
        _file(
          '$name.txt',
        ).writeAsStringSync(dumpShaderBundle(fb.ShaderBundle(bytes)));
      }
      File(
        '${_fixtures.parent.path}/support/shader_bundle_vectors.g.dart',
      ).writeAsStringSync(_vectorsSource(bundles));
      final bulk = buildBulkShaderBundle();
      // ignore: avoid_print
      print(
        'bulkShaderBundleDigest = '
        '(${bulk.length}, 0x${crc32(bulk).toRadixString(16)})',
      );
    });
    return;
  }

  group('the builders write the pinned bytes', () {
    for (final MapEntry(key: name, value: build)
        in shaderBundleSamples.entries) {
      test(name, () {
        expect(build(), _file('$name.bin').readAsBytesSync());
      });
    }

    test('for a bundle that outgrows the first buffer many times', () {
      final bytes = buildBulkShaderBundle();
      expect((bytes.length, crc32(bytes)), bulkShaderBundleDigest);
    });
  });

  group('a bundle reads back as its pinned dump', () {
    for (final MapEntry(key: name, value: bytes) in _bundles().entries) {
      test(name, () {
        expect(
          dumpShaderBundle(fb.ShaderBundle(bytes)),
          _file('$name.txt').readAsStringSync(),
        );
      });
    }
  });

  test('every sample has a fixture and every fixture a known source', () {
    expect(_bundles().keys.where((name) => name.startsWith('built_')), {
      ...shaderBundleSamples.keys,
    });
    expect(
      _bundles().keys.where((name) => !name.startsWith('built_')),
      everyElement(anyOf(startsWith('real_'), startsWith('trimmed_'))),
    );
  });

  test('a bundle a build trimmed is rewritten byte for byte', () {
    final trimmed = _bundles().entries.where(
      (entry) => entry.key.startsWith('trimmed_'),
    );
    expect(trimmed, isNotEmpty);
    for (final MapEntry(key: name, value: bytes) in trimmed) {
      expect(
        trimShaderBundle(bytes, ShaderBundleBackend.values.toSet()),
        bytes,
        reason: name,
      );
    }
  });

  // The smoke app ships what an older compiler wrote, 190 KB that is read
  // where it lies instead of being copied here.
  final older = File(
    '../../examples/flutter_gpu_shim_smoke/assets/base.shaderbundle',
  );
  test(
    'a bundle from an older compiler reads and is rewritten as pinned',
    () {
      final bytes = older.readAsBytesSync();
      expect(
        (bytes.length, crc32(bytes)),
        (190864, 0xb3af3a69),
        reason: 'The smoke app has a new bundle. Take its digests again.',
      );
      final dump = dumpShaderBundle(fb.ShaderBundle(bytes));
      expect((dump.length, crc32(utf8.encode(dump))), (60099, 0xdcf4e622));

      final every = trimShaderBundle(bytes, ShaderBundleBackend.values.toSet());
      expect((every.length, crc32(every)), (166752, 0x1322e1ee));
      final web = trimShaderBundle(bytes, {
        ShaderBundleBackend.openglEs,
      }, stripSource: true);
      expect((web.length, crc32(web)), (31224, 0x2d320b19));
    },
    skip: older.existsSync() ? null : 'Needs the smoke app beside the package.',
  );

  test('the vectors the browser tests read match the fixture files', () {
    final bundles = _bundles();
    expect(shaderBundleDigests.keys, bundles.keys);
    for (final MapEntry(key: name, value: bytes) in bundles.entries) {
      final dump = utf8.encode(_file('$name.txt').readAsStringSync());
      expect(shaderBundleDigests[name], (
        bytes.length,
        crc32(bytes),
        crc32(dump),
      ), reason: name);
    }
    expect(shaderBundleVectors.keys, {
      for (final name in bundles.keys)
        if (name.startsWith('real_')) name,
    });
    for (final MapEntry(key: name, value: text)
        in shaderBundleVectors.entries) {
      expect(base64.decode(text), bundles[name], reason: name);
    }
  });
}
