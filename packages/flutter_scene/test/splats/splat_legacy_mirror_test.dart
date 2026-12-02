// Covers the z reflection applied to splat sets referenced by legacy
// left-handed documents, and the codec flag that requests it.

import 'dart:typed_data';

import 'package:scene_world_3d/src/components/splat_component.dart';
import 'package:scene_world_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_world_3d/src/fscene/realize/render_extras_codecs.dart';
import 'package:scene_world_3d/src/splats/gaussian_splats.dart';
import 'package:scene_world_3d/src/splats/splat_codec.dart';
import 'package:scene_world_3d/src/splats/splat_data.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';

/// One 32-byte `.splat` record.
Uint8List _splatRecord() {
  final bytes = Uint8List(32);
  final view = ByteData.sublistView(bytes);
  view.setFloat32(0, 1, Endian.little);
  view.setFloat32(4, 2, Endian.little);
  view.setFloat32(8, 3, Endian.little);
  view.setFloat32(12, 0.5, Endian.little);
  view.setFloat32(16, 1, Endian.little);
  view.setFloat32(20, 2, Endian.little);
  bytes.setAll(24, [255, 128, 64, 255, 200, 150, 100, 180]);
  return bytes;
}

bool? _legacyFlag(Map<String, PropertyValue> properties) =>
    switch (properties['legacyLeftHanded']) {
      BoolValue(:final value) => value,
      _ => null,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('mirrorSplatsZ reflects positions, rotations, and z-odd SH', () {
    final data = SplatData.zeroed(2, shDegree: 2);
    data.positions.setAll(0, [1, 2, 3, -4, -5, -6]);
    data.scales.setAll(0, [0.5, 1, 2, 3, 4, 5]);
    data.rotations.setAll(0, [0.1, 0.2, 0.3, 0.9, -0.5, 0.5, -0.5, 0.5]);
    data.colors.setAll(0, [0.25, 0.5, 0.75, 1, 1, 1]);
    data.opacities.setAll(0, [0.5, 1]);
    final sh = data.sh!;
    for (var i = 0; i < sh.length; i++) {
      sh[i] = i + 1;
    }

    mirrorSplatsZ(data);

    expect(data.positions, [1, 2, -3, -4, -5, 6]);
    expect(data.scales, [0.5, 1, 2, 3, 4, 5]);
    expect(
      data.rotations,
      [-0.1, -0.2, 0.3, 0.9, 0.5, -0.5, -0.5, 0.5].map((v) => closeTo(v, 1e-7)),
    );
    expect(data.colors, [0.25, 0.5, 0.75, 1, 1, 1]);
    expect(data.opacities, [0.5, 1]);
    // Rest order is y, z, x, then xy, yz, 3z^2 - 1, xz, x^2 - y^2; indices
    // 1, 4, and 6 are odd in z.
    const zOdd = {1, 4, 6};
    for (var splat = 0; splat < 2; splat++) {
      for (var c = 0; c < 8; c++) {
        for (var ch = 0; ch < 3; ch++) {
          final i = (splat * 8 + c) * 3 + ch;
          expect(sh[i], zOdd.contains(c) ? -(i + 1) : i + 1, reason: 'sh[$i]');
        }
      }
    }
  });

  test('mirrorSplatsZ negates only the band-1 z term at degree 1', () {
    final data = SplatData.zeroed(1, shDegree: 1);
    data.sh!.setAll(0, [1, 2, 3, 4, 5, 6, 7, 8, 9]);
    mirrorSplatsZ(data);
    expect(data.sh, [1, 2, 3, -4, -5, -6, 7, 8, 9]);
  });

  test('decodeSplats mirrorZ reflects the data and the packed covariance', () {
    final bytes = _splatRecord();
    final plain = decodeSplats(bytes, SplatFormat.splat);
    final mirrored = decodeSplats(
      bytes,
      SplatFormat.splat,
      options: const SplatDecodeOptions(mirrorZ: true),
    );

    expect(mirrored.data.positions, [1, 2, -3]);
    final q = plain.data.rotations;
    expect(mirrored.data.rotations, [-q[0], -q[1], q[2], q[3]]);

    // S Sigma S negates the xz and yz covariance terms only.
    final p = plain.paramsTexels, m = mirrored.paramsTexels;
    expect(m[2], -p[2]);
    expect(m[4], closeTo(p[4], 1e-6)); // xx
    expect(m[5], closeTo(p[5], 1e-6)); // xy
    expect(m[6], closeTo(-p[6], 1e-6)); // xz
    expect(m[7], closeTo(p[7], 1e-6)); // yy
    expect(m[8], closeTo(-p[8], 1e-6)); // yz
    expect(m[9], closeTo(p[9], 1e-6)); // zz
  });

  group('SplatCodec legacyLeftHanded', () {
    final codec = SplatCodec();
    ComponentSpec spec([Map<String, PropertyValue> extra = const {}]) =>
        ComponentSpec(
          'splat',
          properties: {'splats': const StringValue('a.ply'), ...extra},
        );
    Map<String, PropertyValue> realized(ComponentSpec s, int formatVersion) {
      final document = SceneDocument()..formatVersion = formatVersion;
      final component = codec.realize(s, RealizeContext(document))!;
      return codec
          .serialize(component, SerializeContext(SceneDocument()))!
          .properties;
    }

    test('a format 5 document defaults the flag on and keeps it on save', () {
      expect(_legacyFlag(realized(spec(), 5)), isTrue);
    });

    test('a format 6 document defaults it off', () {
      expect(_legacyFlag(realized(spec(), 6)), isNull);
    });

    test('an explicit flag survives a format 6 save', () {
      final s = spec({'legacyLeftHanded': const BoolValue(true)});
      expect(_legacyFlag(realized(s, 6)), isTrue);
    });

    test('a live component serializes its flag', () {
      final splats = GaussianSplats.fromData(SplatData.zeroed(1));
      final legacy = SplatCodec.buildSplatComponent(splats, {
        'splats': const StringValue('a.ply'),
        'legacyLeftHanded': const BoolValue(true),
      });
      final current = SplatCodec.buildSplatComponent(splats, {
        'splats': const StringValue('a.ply'),
      });
      Map<String, PropertyValue> props(SplatComponent c) =>
          codec.serialize(c, SerializeContext(SceneDocument()))!.properties;
      expect(_legacyFlag(props(legacy)), isTrue);
      expect(_legacyFlag(props(current)), isNull);
    });
  });
}
