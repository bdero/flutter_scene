// Holds the shader bundle reader and builder to the pinned wire format on the
// VM and in a browser, where an integer is a double and 64-bit accessors do
// not exist. The digests and bundles come from the fixture files, which
// shader_bundle_wire_fixtures_test.dart describes and checks them against.
//
//   flutter test test/shader_bundle_wire_format_test.dart
//   flutter test --platform chrome test/shader_bundle_wire_format_test.dart
//   flutter test --platform chrome --wasm \
//     test/shader_bundle_wire_format_test.dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

import 'support/shader_bundle_samples.dart';
import 'support/shader_bundle_vectors.g.dart';

Uint8List _vector(String name) => base64.decode(shaderBundleVectors[name]!);

String _dump(List<int> bytes) => dumpShaderBundle(fb.ShaderBundle(bytes));

int _dumpDigest(List<int> bytes) => crc32(utf8.encode(_dump(bytes)));

/// Where [pattern] first occurs in [bytes], or -1.
int _find(List<int> bytes, List<int> pattern) {
  for (var start = 0; start + pattern.length <= bytes.length; start++) {
    var matches = true;
    for (var i = 0; matches && i < pattern.length; i++) {
      matches = bytes[start + i] == pattern[i];
    }
    if (matches) return start;
  }
  return -1;
}

void main() {
  group('the builders write the pinned bytes', () {
    for (final MapEntry(key: name, value: build)
        in shaderBundleSamples.entries) {
      test(name, () {
        final bytes = build();
        final (length, digest, _) = shaderBundleDigests[name]!;
        expect((bytes.length, crc32(bytes)), (length, digest));
      });
    }

    test('for a bundle that outgrows the first buffer many times', () {
      final bytes = buildBulkShaderBundle();
      expect((bytes.length, crc32(bytes)), bulkShaderBundleDigest);
    });
  });

  group('a bundle reads back as its pinned dump', () {
    for (final MapEntry(key: name, value: build)
        in shaderBundleSamples.entries) {
      test(name, () {
        expect(_dumpDigest(build()), shaderBundleDigests[name]!.$3);
      });
    }

    for (final name in shaderBundleVectors.keys) {
      test(name, () {
        final bytes = _vector(name);
        final (length, digest, dump) = shaderBundleDigests[name]!;
        expect((bytes.length, crc32(bytes)), (length, digest));
        expect(_dumpDigest(bytes), dump);
      });
    }
  });

  test('a 64-bit field is written whole and read as its low half', () {
    final bytes = fb.ShaderBundleObjectBuilder(
      shaders: [
        fb.ShaderObjectBuilder(
          openglEs: fb.BackendShaderObjectBuilder(
            inputs: [
              fb.ShaderInputObjectBuilder(
                location: 0x0000000A00000B0C,
                offset: 9007199254740991,
              ),
            ],
          ),
        ),
      ],
    ).toBytes('IPSB');

    expect(_find(bytes, [0x0C, 0x0B, 0, 0, 0x0A, 0, 0, 0]), isNonNegative);
    expect(
      _find(bytes, [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x1F, 0]),
      isNonNegative,
    );
    final input = fb.ShaderBundle(bytes).shaders!.single.openglEs!.inputs![0];
    expect(input.location, 0x0B0C);
    expect(input.offset, 0xFFFFFFFF);
    expect(input.binding, 0);
  });

  test('a name reads back as UTF-8, and a malformed one throws', () {
    const name = 'caf\u00E9 \u20AC \u{1D11E}';
    final bytes = fb.ShaderBundleObjectBuilder(
      shaders: [fb.ShaderObjectBuilder(name: name)],
    ).toBytes('IPSB');
    expect(fb.ShaderBundle(bytes).shaders!.single.name, name);

    // Each sequence below is one the decoder must refuse. A lone
    // continuation byte, an overlong form, a surrogate, a code point past
    // U+10FFFF, and a character cut short by the end of the string.
    final at = _find(bytes, utf8.encode(name));
    expect(at, isNonNegative);
    for (final bad in const [
      [0x80],
      [0xC0, 0xAF],
      [0xE0, 0x80, 0xAF],
      [0xED, 0xA0, 0x80],
      [0xF4, 0x90, 0x80, 0x80],
      [0xF8, 0x88, 0x80, 0x80],
    ]) {
      final damaged = Uint8List.fromList(bytes)..setAll(at, bad);
      expect(
        () => fb.ShaderBundle(damaged).shaders!.single.name,
        throwsFormatException,
        reason: '$bad',
      );
    }
    final cut = Uint8List.fromList(bytes)
      ..setAll(at + utf8.encode(name).length - 4, [0x41, 0x41, 0x41, 0xF0]);
    expect(
      () => fb.ShaderBundle(cut).shaders!.single.name,
      throwsFormatException,
    );
  });

  test('a bundle reads in place from the middle of a larger buffer', () {
    final bundle = _vector('real_wire');
    final padded = Uint8List(bundle.length + 23)
      ..setRange(13, 13 + bundle.length, bundle);
    final view = Uint8List.sublistView(padded, 13, 13 + bundle.length);
    expect(_dumpDigest(view), shaderBundleDigests['real_wire']!.$3);
    expect(
      _dumpDigest(List<int>.of(bundle)),
      shaderBundleDigests['real_wire']!.$3,
    );
  });

  test('the bytes of a shader cannot be written through', () {
    final bytes = shaderBundleSamples['built_all_fields']!();
    final shader = fb.ShaderBundle(bytes).shaders![0].metalIos!.shader!;
    expect(() => shader[0] = 0, throwsUnsupportedError);
  });

  test('a builder writes the same bytes each time it is asked', () {
    final input = fb.ShaderInputObjectBuilder(name: 'position', location: 1);
    final bundle = fb.ShaderBundleObjectBuilder(
      formatVersion: 3,
      shaders: [
        fb.ShaderObjectBuilder(
          name: 'Twice',
          vulkan: fb.BackendShaderObjectBuilder(inputs: [input, input]),
        ),
      ],
    );
    final first = bundle.toBytes('IPSB');
    expect(bundle.toBytes('IPSB'), first);
    expect(fb.ShaderBundle(first).shaders!.single.vulkan!.inputs, hasLength(2));
  });

  group('a damaged bundle throws a FormatException', () {
    test('when it is empty or shorter than its header', () {
      for (var length = 0; length < 8; length++) {
        expect(
          () => _dump(Uint8List(length)),
          throwsFormatException,
          reason: '$length zero bytes',
        );
        expect(
          () => _dump(Uint8List(length)..fillRange(0, length, 0xFF)),
          throwsFormatException,
          reason: '$length 0xFF bytes',
        );
      }
    });

    test('when it is cut short', () {
      for (final name in shaderBundleVectors.keys) {
        final bytes = _vector(name);
        // The last bytes of a bundle can be padding nothing reads.
        for (var length = 0; length <= bytes.length - 8; length++) {
          expect(
            () => _dump(Uint8List.sublistView(bytes, 0, length)),
            throwsFormatException,
            reason: '$name cut to $length bytes',
          );
        }
      }
    });

    test('when it is noise', () {
      // xorshift32, masked so the VM and a browser draw the same bytes.
      var state = 0x9E3779B9;
      int next() {
        state ^= (state << 13) & 0xFFFFFFFF;
        state ^= state >>> 17;
        state ^= (state << 5) & 0xFFFFFFFF;
        return state;
      }

      for (var round = 0; round < 400; round++) {
        final noise = Uint8List.fromList([
          for (var i = 0; i < 4 + round; i++) next() & 0xFF,
        ]);
        expect(() => _dump(noise), throwsFormatException, reason: '$round');
      }
    });

    test('or reads as some bundle when one byte is wrong', () {
      // A flipped byte can land in a name or a count and still parse. What it
      // may not do is fail any other way, or never return.
      for (final (name, stride) in [
        ('built_names', 1),
        ('built_alignment', 1),
        ('built_all_fields', 3),
        ('real_wire', 13),
      ]) {
        final bytes = name.startsWith('real_')
            ? _vector(name)
            : shaderBundleSamples[name]!();
        var rejected = 0;
        for (var at = 0; at < bytes.length; at += stride) {
          bytes[at] ^= 0xFF;
          try {
            _dump(bytes);
          } on FormatException {
            rejected++;
          }
          bytes[at] ^= 0xFF;
        }
        expect(rejected, isPositive, reason: name);
      }
    });
  });
}
