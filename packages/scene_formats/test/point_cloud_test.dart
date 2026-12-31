// Reads a fixture in each point cloud format and compares it with what the
// format's layout says it holds. The fixtures and their expected values are
// written by tool/generate_point_cloud_fixtures.py, which shares no code with
// the readers.

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_formats/point_cloud.dart';
import 'package:test/test.dart';

import 'support/point_cloud_fixtures.g.dart';

Uint8List fixture(String name) => base64.decode(kPointCloudFixtures[name]!);

final Map<String, Object?> _expected =
    jsonDecode(utf8.decode(fixture('expected.json'))) as Map<String, Object?>;

void expectMatches(PointCloudData data, String name) {
  final want = _expected[name]! as Map<String, Object?>;
  expect(data.count, want['count'], reason: 'count');
  expect(data.sourceCount, want['sourceCount'], reason: 'source count');
  final origin = (want['origin']! as List).cast<num>();
  expect(data.originX, closeTo(origin[0], 1e-6), reason: 'origin x');
  expect(data.originY, closeTo(origin[1], 1e-6), reason: 'origin y');
  expect(data.originZ, closeTo(origin[2], 1e-6), reason: 'origin z');
  final positions = (want['positions']! as List).cast<num>();
  expect(data.positions.length, positions.length);
  for (var i = 0; i < positions.length; i++) {
    expect(
      data.positions[i],
      closeTo(positions[i], 2e-5),
      reason: 'position $i',
    );
  }
  final colors = (want['colors'] as List?)?.cast<int>();
  expect(data.colors, colors, reason: 'colors');
  final intensities = (want['intensities'] as List?)?.cast<num>();
  expect(data.intensities == null, intensities == null, reason: 'intensity');
  if (intensities != null) {
    for (var i = 0; i < intensities.length; i++) {
      expect(
        data.intensities![i],
        closeTo(intensities[i], 1e-5),
        reason: 'intensity $i',
      );
    }
  }
}

const _zUp = PointCloudReadOptions(sourceUpAxis: UpAxis.z);

bool _matches(Uint8List bytes, int at, List<int> pattern) {
  for (var i = 0; i < pattern.length; i++) {
    if (bytes[at + i] != pattern[i]) return false;
  }
  return true;
}

void main() {
  group('LAS', () {
    test('version 1.2, format 2, 16-bit color', () {
      expectMatches(
        readLasPointCloud(fixture('points_12.las'), options: _zUp),
        'points_12.las',
      );
    });

    test('version 1.4, format 7, a 64-bit count and unscaled color', () {
      expectMatches(
        readLasPointCloud(fixture('points_14.las'), options: _zUp),
        'points_14.las',
      );
    });

    test('survey coordinates keep their millimeters', () {
      // Without recentering, a float holds these to about half a meter.
      final data = readLasPointCloud(fixture('points_12.las'));
      expect(data.originY.abs(), greaterThan(4e6));
      var spread = 0.0;
      for (final value in data.positions) {
        if (value.abs() > spread) spread = value.abs();
      }
      expect(spread, lessThan(6));
      final raw = readLasPointCloud(
        fixture('points_12.las'),
        options: const PointCloudReadOptions(recenter: false),
      );
      expect((raw.originX, raw.originY, raw.originZ), (0.0, 0.0, 0.0));
      expect(raw.positions[1], closeTo(4500000, 10));
    });

    test('a point budget reads the file at a stride', () {
      final data = readLasPointCloud(
        fixture('points_12.las'),
        options: const PointCloudReadOptions(
          maxPoints: 15,
          sourceUpAxis: UpAxis.z,
        ),
      );
      expect(data.count, lessThanOrEqualTo(15));
      expectMatches(data, 'points_12.las#budget');
    });

    test('a compressed file is refused by name', () {
      expect(
        () => readLasPointCloud(fixture('points.laz')),
        throwsA(
          isA<UnsupportedError>().having(
            (e) => e.message,
            'message',
            contains('LAZ'),
          ),
        ),
      );
    });

    test('truncated and foreign data is rejected', () {
      final bytes = fixture('points_12.las');
      expect(
        () => readLasPointCloud(
          Uint8List.sublistView(bytes, 0, bytes.length - 10),
        ),
        throwsFormatException,
      );
      expect(() => readLasPointCloud(Uint8List(300)), throwsFormatException);
    });
  });

  group('PCD', () {
    for (final mode in const ['ascii', 'binary', 'binary_compressed']) {
      test('$mode data, with an unmeasured point dropped', () {
        final data = readPcdPointCloud(fixture('points_$mode.pcd'));
        expect(data.count, 39);
        expectMatches(data, 'points_$mode.pcd');
      });
    }

    test('a file with no position fields is rejected', () {
      final bytes = utf8.encode(
        'VERSION 0.7\nFIELDS a b\nSIZE 4 4\nTYPE F F\nCOUNT 1 1\n'
        'WIDTH 1\nHEIGHT 1\nPOINTS 1\nDATA ascii\n1 2\n',
      );
      expect(() => readPcdPointCloud(bytes), throwsFormatException);
    });

    test('corrupt compressed data is rejected', () {
      final bytes = Uint8List.fromList(fixture('points_binary_compressed.pcd'));
      // The stream follows the DATA line and two 32-bit sizes. Open it with
      // a back-reference, which has nothing before it to copy from.
      final marker = utf8.encode('DATA binary_compressed\n');
      var start = 0;
      while (!_matches(bytes, start, marker)) {
        start++;
      }
      bytes[start + marker.length + 8] = 0x20;
      expect(() => readPcdPointCloud(bytes), throwsFormatException);
    });
  });

  group('XYZ', () {
    test('position, intensity and color columns under a header', () {
      expectMatches(
        readXyzPointCloud(fixture('points.xyz'), options: _zUp),
        'points.xyz',
      );
    });

    test('three columns, commas and unit colors', () {
      final plain = readXyzPointCloud(utf8.encode('0 0 0\n1,2,3\n2;4;6\n'));
      expect(plain.count, 3);
      expect(plain.colors, isNull);
      expect(plain.intensities, isNull);
      expect(plain.positions.sublist(3, 6), [0, 0, 0]);

      final colored = readXyzPointCloud(
        utf8.encode('0 0 0 1.0 0.5 0.0\n1 1 1 0.0 0.0 1.0\n'),
      );
      expect(colored.colors, [255, 128, 0, 0, 0, 255]);
    });
  });

  group('PLY', () {
    test('double positions and byte colors', () {
      expectMatches(readPlyPointCloud(fixture('points.ply')), 'points.ply');
    });
  });

  group('loadPointCloud', () {
    test('organizes a file into chunks a PointsComponent draws', () async {
      final loaded = await loadPointCloud(
        fixture('points_12.las'),
        options: _zUp,
        chunkSize: 16,
      );
      expect(loaded.data.sourceCount, 40);
      expect(loaded.cloud.count, 40);
      expect(loaded.cloud.hasColors, isTrue);
      expect(loaded.cloud.isOrganized, isTrue);
      expect(loaded.cloud.chunks, hasLength(3));
      // The origin is what was taken off, about half a million meters east.
      expect(loaded.data.originX, closeTo(500000, 10));
      final bounds = loaded.cloud.bounds!;
      expect(bounds.max.x - bounds.min.x, lessThan(11));
    });
  });

  group('readPointCloud', () {
    test('sniffs each format from its bytes', () {
      const formats = {
        'points_12.las': PointCloudFormat.las,
        'points_ascii.pcd': PointCloudFormat.pcd,
        'points_binary.pcd': PointCloudFormat.pcd,
        'points.xyz': PointCloudFormat.xyz,
        'points.ply': PointCloudFormat.ply,
      };
      for (final MapEntry(key: name, value: format) in formats.entries) {
        expect(sniffPointCloudFormat(fixture(name)), format, reason: name);
        // A PCD's unmeasured point is not counted.
        expect(
          readPointCloud(fixture(name)).sourceCount,
          format == PointCloudFormat.pcd ? 39 : 40,
          reason: name,
        );
      }
    });
  });
}
