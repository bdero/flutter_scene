import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/light_profile.dart'
    show kProfilePolarSamples, profilePolarAngle;

const double _degree = math.pi / 180;

// An IES file with vertical angles 0, 45, and 90.
String _ies({
  required String horizontal,
  required String candela,
  String tilt = 'TILT=NONE',
  int type = 1,
}) {
  final count = horizontal.split(' ').length;
  return 'IESNA:LM-63-2002\r\n[TEST] none\r\n$tilt\r\n'
      '1 -1 1 3 $count $type 2 0 0 0\r\n1 1 10\r\n'
      '0 45 90\r\n$horizontal\r\n$candela\r\n';
}

void main() {
  group('LightProfile', () {
    test('spaces its intensities evenly from the axis to its opposite', () {
      final profile = LightProfile([1, 0.5, 0]);
      expect(profile.isRound, isTrue);
      expect(profile.intensityAt(0), 1);
      expect(profile.intensityAt(math.pi / 4, 2), closeTo(0.75, 1e-9));
      expect(profile.intensityAt(math.pi), 0);
      expect(LightProfile([0.3]).intensityAt(2), closeTo(0.3, 1e-9));
    });

    test('blends the last azimuth into the first', () {
      final profile = LightProfile.grid(
        polarAngles: [0, math.pi],
        azimuthAngles: [90 * _degree, 270 * _degree],
        intensities: [1, 1, 0, 0],
      );
      expect(profile.isRound, isFalse);
      double at(double degrees) => profile.intensityAt(1, degrees * _degree);
      expect(at(90), closeTo(1, 1e-9));
      expect(at(180), closeTo(0.5, 1e-9));
      expect(at(270), closeTo(0, 1e-9));
      expect(at(0), closeTo(0.5, 1e-9));
      expect(at(360 + 45), closeTo(0.84375, 1e-9));
      expect(at(-45), closeTo(0.15625, 1e-9));
    });

    test('turns smoothly past every measured azimuth', () {
      // A lamp measured every 22.5 degrees, from 1 down to 0.
      double lamp(double azimuth) => math.pow(math.cos(azimuth / 2), 4) + 0.0;
      final azimuths = [for (var i = 0; i < 16; i++) i * 22.5 * _degree];
      final profile = LightProfile.grid(
        polarAngles: [0, math.pi],
        azimuthAngles: azimuths,
        intensities: [
          for (final a in azimuths) ...[lamp(a), lamp(a)],
        ],
      );
      double at(double degrees) => profile.intensityAt(1, degrees * _degree);
      const step = 0.01;
      for (var i = 0; i < 16; i++) {
        final angle = i * 22.5;
        expect(at(angle), closeTo(lamp(angle * _degree), 1e-9));
        expect(
          at(angle + 11.25),
          closeTo(lamp((angle + 11.25) * _degree), 0.01),
        );
        // The slope, per degree, just before and just after.
        final before = (at(angle) - at(angle - step)) / step;
        final after = (at(angle + step) - at(angle)) / step;
        expect(after, closeTo(before, 1e-4), reason: 'a fold at $angle');
      }
    });

    test('refuses angles and intensities that do not fit', () {
      LightProfile grid(List<double> p, List<double> a, List<double> v) =>
          LightProfile.grid(polarAngles: p, azimuthAngles: a, intensities: v);
      expect(() => LightProfile([]), throwsArgumentError);
      expect(() => LightProfile([1, -1]), throwsArgumentError);
      expect(() => grid([1, 0], [0], [1, 1]), throwsArgumentError);
      expect(() => grid([0, 4], [0], [1, 1]), throwsArgumentError);
      expect(
        () => grid([0, 1], [0, 2 * math.pi], [1, 1, 1, 1]),
        throwsArgumentError,
      );
      expect(() => grid([0, 1], [0], [1]), throwsArgumentError);
    });

    test('packs a narrow beam closely', () {
      // Half brightness 2 degrees off the axis.
      double beam(double polar) =>
          math.pow(0.5, math.pow(polar / (2 * _degree), 2)).toDouble();
      final profile = LightProfile.grid(
        polarAngles: [for (var i = 0; i <= 1800; i++) i * _degree / 10],
        azimuthAngles: [0],
        intensities: [for (var i = 0; i <= 1800; i++) beam(i * _degree / 10)],
      );
      final packed = profile.packed;
      expect(packed.length, kProfilePolarSamples);
      // What the shader reads between the samples.
      for (var i = 0; i < kProfilePolarSamples - 1; i++) {
        final middle = (profilePolarAngle(i) + profilePolarAngle(i + 1)) / 2;
        expect((packed[i] + packed[i + 1]) / 2, closeTo(beam(middle), 0.03));
      }
    });
  });

  group('LightProfile.fromIes', () {
    test('scales a round lamp to a peak of 1, dark past its angles', () {
      final profile = LightProfile.fromIes(
        _ies(horizontal: '0', candela: '400, 200, 100'),
      );
      expect(profile.isRound, isTrue);
      expect(profile.intensityAt(0), 1);
      expect(profile.intensityAt(45 * _degree), closeTo(0.5, 1e-9));
      expect(profile.intensityAt(90 * _degree), closeTo(0.25, 1e-9));
      expect(profile.intensityAt(100 * _degree), 0);
    });

    // The intensity 45 degrees from the axis at each quarter turn.
    List<double> quarters(String horizontal, String candela) {
      final profile = LightProfile.fromIes(
        _ies(horizontal: horizontal, candela: candela),
      );
      return [
        for (final a in [0, 90, 180, 270])
          double.parse(
            profile.intensityAt(45 * _degree, a * _degree).toStringAsFixed(6),
          ),
      ];
    }

    test('mirrors what a symmetric lamp leaves out', () {
      expect(quarters('0 90', '10 10 0 10 5 0'), [1, 0.5, 1, 0.5]);
      expect(quarters('0 90 180', '10 10 0 10 5 0 10 0 0'), [1, 0.5, 0, 0.5]);
      expect(quarters('90 180 270', '10 10 0 10 5 0 10 0 0'), [0.5, 1, 0.5, 0]);
      expect(
        quarters('0 90 180 270 360', '10 10 0 10 5 0 10 0 0 10 2 0 10 10 0'),
        [1, 0.5, 0, 0.2],
      );
    });

    test('turns the way the file counts its horizontal angles', () {
      // No plane of symmetry, so a mirrored reading would swap 90 and 270.
      expect(quarters('0 90 180 270', '2 2 0 10 10 0 4 4 0 0 0 0'), [
        0.2,
        1,
        0.4,
        0,
      ]);
    });

    test('reads a file laid out the way makers publish them', () {
      // Keyword lines, one of them naming TILT, values wrapped across lines,
      // and commas between some of them.
      final profile = LightProfile.fromIes(
        'IESNA:LM-63-2002\r\n'
        '[TEST] 12345\r\n'
        '[TESTLAB] A LAB\r\n'
        '[MANUFAC] A MAKER\r\n'
        '[LUMINAIRE] DOWNLIGHT, SEE TILT=NONE BELOW\r\n'
        '[MORE] WITH A SECOND LINE\r\n'
        'TILT=NONE\r\n'
        '1 1000 1.0 5 3 1 2\r\n'
        '0.1 0.1 0\r\n'
        '1.0 1.0 12\r\n'
        '0 22.5 45\r\n'
        '67.5 90\r\n'
        '0, 45, 90\r\n'
        '1000, 900, 500,\r\n'
        '200, 0\r\n'
        '800 700 400 150 0\r\n'
        '600 500 300 100 0\r\n',
      );
      expect(profile.isRound, isFalse);
      double at(double polar, double azimuth) => double.parse(
        profile
            .intensityAt(polar * _degree, azimuth * _degree)
            .toStringAsFixed(6),
      );
      expect(at(0, 0), 1);
      expect(at(22.5, 0), 0.9);
      expect(at(67.5, 0), 0.2);
      expect(at(22.5, 45), 0.7);
      expect(at(45, 90), 0.3);
      // The quadrant mirrors into the other three.
      expect(at(22.5, 135), 0.7);
      expect(at(22.5, 180), 0.9);
      expect(at(67.5, 270), 0.1);
    });

    test('reads a file from before the format named itself', () {
      // The 1986 edition opens with free text and has no keywords.
      final profile = LightProfile.fromIes(
        'A DOWNLIGHT 100W\n'
        'MEASURED 1987\n'
        'TILT=NONE\n'
        '1 1000 1 3 1 1 1 0 0 0\n'
        '1 1 100\n'
        '0 45 90\n'
        '0\n'
        '500 250 0\n',
      );
      expect(profile.isRound, isTrue);
      expect(profile.intensityAt(45 * _degree), closeTo(0.5, 1e-9));
    });

    test('skips a TILT table', () {
      final profile = LightProfile.fromIes(
        _ies(
          tilt: 'TILT=INCLUDE\r\n1\r\n3\r\n0 45 90\r\n1 0.9 0.8',
          horizontal: '0',
          candela: '400 200 100',
        ),
      );
      expect(profile.intensityAt(45 * _degree), closeTo(0.5, 1e-9));
    });

    test('says why it cannot read a file', () {
      Matcher fails(String why) => throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains(why),
        ),
      );
      expect(() => LightProfile.fromIes('not a lamp'), fails('TILT'));
      expect(
        () => LightProfile.fromIes(_ies(horizontal: '0', candela: '1 2')),
        fails('cut short'),
      );
      expect(
        () => LightProfile.fromIes(_ies(horizontal: '0', candela: '1 x 2')),
        fails('"x" is not a number'),
      );
      expect(
        () => LightProfile.fromIes(
          _ies(horizontal: '0', candela: '1 1 1', type: 2),
        ),
        fails('type C'),
      );
      expect(
        () => LightProfile.fromIes(_ies(horizontal: '0', candela: '0 0 0')),
        fails('no light'),
      );
    });
  });
}
