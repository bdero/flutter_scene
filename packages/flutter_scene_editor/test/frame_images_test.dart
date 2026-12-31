// Covers the pictures made from captured frames: reading a PNG back, the
// strip of frames, and the difference of two frames or two directories.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene_editor/src/mcp/frame_capture.dart';
import 'package:flutter_scene_editor/src/mcp/frame_images.dart';
import 'package:flutter_scene_editor/src/mcp/png_writer.dart';
import 'package:flutter_test/flutter_test.dart';

RgbaImage _gradient(int width, int height, {int shift = 0}) {
  final rgba = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final o = (y * width + x) * 4;
      rgba[o] = (x * 9 + shift) & 0xFF;
      rgba[o + 1] = (y * 17) & 0xFF;
      rgba[o + 2] = (x * 3 + y * 5) & 0xFF;
      rgba[o + 3] = 255;
    }
  }
  return RgbaImage(width, height, rgba);
}

Uint8List _png(RgbaImage image) => encodePng(
  image.rgba,
  width: image.width,
  height: image.height,
  premultiplied: false,
);

// A PNG whose rows use the given filter types, built from [image]'s rows.
Uint8List _filteredPng(RgbaImage image, List<int> filters) {
  final stride = image.width * 4;
  final raw = BytesBuilder();
  for (var y = 0; y < image.height; y++) {
    final filter = filters[y % filters.length];
    raw.addByte(filter);
    for (var x = 0; x < stride; x++) {
      final value = image.rgba[y * stride + x];
      final left = x >= 4 ? image.rgba[y * stride + x - 4] : 0;
      final up = y > 0 ? image.rgba[(y - 1) * stride + x] : 0;
      final upLeft = y > 0 && x >= 4 ? image.rgba[(y - 1) * stride + x - 4] : 0;
      final p = left + up - upLeft;
      final pa = (p - left).abs(), pb = (p - up).abs(), pc = (p - upLeft).abs();
      final paeth = pa <= pb && pa <= pc ? left : (pb <= pc ? up : upLeft);
      final predicted = switch (filter) {
        1 => left,
        2 => up,
        3 => (left + up) >> 1,
        4 => paeth,
        _ => 0,
      };
      raw.addByte((value - predicted) & 0xFF);
    }
  }
  // Borrow the header and trailer of a file the encoder wrote, and swap in
  // this pixel data. The reader does not check chunk checksums.
  final plain = _png(image);
  final view = ByteData.sublistView(plain);
  final idatLength = view.getUint32(33);
  final data = zlib.encode(raw.takeBytes());
  final out = BytesBuilder()
    ..add(plain.sublist(0, 33))
    ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
    ..add('IDAT'.codeUnits)
    ..add(data)
    ..add([0, 0, 0, 0])
    ..add(plain.sublist(41 + idatLength + 4));
  return out.takeBytes();
}

void main() {
  group('decodePng', () {
    test('reads back what the encoder wrote', () {
      final image = _gradient(13, 7);
      final decoded = decodePng(_png(image));
      expect(decoded.width, 13);
      expect(decoded.height, 7);
      expect(decoded.rgba, image.rgba);
    });

    test('undoes every filter type', () {
      final image = _gradient(11, 10);
      for (final filters in [
        [1],
        [2],
        [3],
        [4],
        [0, 1, 2, 3, 4],
      ]) {
        expect(
          decodePng(_filteredPng(image, filters)).rgba,
          image.rgba,
          reason: 'filters $filters',
        );
      }
    });

    test('refuses what is not a PNG', () {
      expect(
        () => decodePng(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9])),
        throwsFormatException,
      );
      expect(() => decodePng(Uint8List(3)), throwsFormatException);
    });

    test('refuses a 16-bit file by saying so', () {
      final png = _png(_gradient(4, 4));
      png[24] = 16;
      expect(
        () => decodePng(png),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('bit depth 16'),
          ),
        ),
      );
    });
  });

  group('shrinkToWidth', () {
    test('averages the pixels a new pixel covers', () {
      final image = RgbaImage(
        4,
        2,
        Uint8List.fromList([
          for (var i = 0; i < 8; i++) ...[i < 4 ? 100 : 200, 0, 0, 255],
        ]),
      );
      final small = shrinkToWidth(image, 2);
      expect(small.width, 2);
      expect(small.height, 1);
      expect(small.rgba, [150, 0, 0, 255, 150, 0, 0, 255]);
    });

    test('leaves a narrow image alone', () {
      final image = _gradient(8, 8);
      expect(identical(shrinkToWidth(image, 16), image), isTrue);
    });
  });

  group('frameStrip', () {
    test('lays frames out in reading order with a gap', () {
      final frames = [
        for (var i = 0; i < 5; i++)
          RgbaImage.filled(4, 2, r: 50 * (i + 1), g: 0, b: 0),
      ];
      final sheet = frameStrip(frames, columns: 3, tileWidth: 4, gap: 1);
      // Three across and two down, with a pixel between and around.
      expect(sheet.width, 3 * 4 + 4);
      expect(sheet.height, 2 * 2 + 3);
      int red(int x, int y) => sheet.rgba[(y * sheet.width + x) * 4];
      expect(red(0, 0), 32, reason: 'the gap');
      expect(red(1, 1), 50, reason: 'frame 0');
      expect(red(6, 1), 100, reason: 'frame 1');
      expect(red(11, 2), 150, reason: 'frame 2');
      expect(red(1, 4), 200, reason: 'frame 3, second row');
      expect(red(6, 5), 250, reason: 'frame 4');
      expect(red(11, 4), 32, reason: 'no sixth frame');
    });

    test('a short run is one row as wide as its frames', () {
      final sheet = frameStrip(
        [_gradient(8, 4), _gradient(8, 4)],
        columns: 8,
        tileWidth: 8,
        gap: 2,
      );
      expect(sheet.width, 2 * 8 + 3 * 2);
      expect(sheet.height, 4 + 2 * 2);
    });

    test('frames of two sizes are refused', () {
      expect(
        () => frameStrip([_gradient(8, 4), _gradient(8, 6)], tileWidth: 8),
        throwsArgumentError,
      );
      expect(() => frameStrip([]), throwsArgumentError);
    });
  });

  group('compareFrames', () {
    test('equal frames are identical', () {
      final difference = compareFrames(_gradient(8, 8), _gradient(8, 8));
      expect(difference.identical, isTrue);
      expect(difference.box, isNull);
      expect(difference.toJson()['differingPixels'], 0);
    });

    test('a changed patch is counted, boxed and drawn', () {
      final a = RgbaImage.filled(10, 10, r: 10, g: 10, b: 10);
      final b = RgbaImage.filled(10, 10, r: 10, g: 10, b: 10);
      // A two by one patch at (4, 6), one pixel twice as far off.
      b.rgba[(6 * 10 + 4) * 4] = 30;
      b.rgba[(6 * 10 + 5) * 4 + 1] = 50;
      final difference = compareFrames(a, b);
      expect(difference.differing, 2);
      expect(difference.maxDelta, 40);
      expect(difference.meanDelta, closeTo(60 / 400, 1e-9));
      expect(difference.box, [0.4, 0.6, 0.2, 0.1]);
      int level(int x, int y) => difference.image.rgba[(y * 10 + x) * 4];
      expect(level(0, 0), 0);
      expect(level(5, 6), 255);
      expect(level(4, 6), greaterThan(64));
      expect(level(4, 6), lessThan(255));
    });

    test('frames of two sizes are refused', () {
      expect(
        () => compareFrames(_gradient(8, 8), _gradient(8, 4)),
        throwsArgumentError,
      );
    });
  });

  group('compareFramePaths', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('frames_test'));
    tearDown(() => temp.deleteSync(recursive: true));

    String write(String path, RgbaImage image) {
      final file = File('${temp.path}/$path')..createSync(recursive: true);
      file.writeAsBytesSync(_png(image));
      return file.path;
    }

    test('two files', () async {
      final a = write('a.png', _gradient(8, 8));
      final b = write('b.png', _gradient(8, 8, shift: 3));
      final same = await compareFramePaths(a, a);
      expect(same['identical'], isTrue);
      final out = '${temp.path}/out/diff.png';
      final different = await compareFramePaths(a, b, out: out);
      expect(different['identical'], isFalse);
      expect(different['maxDelta'], 3);
      expect(different['evidence'], out);
      expect(decodePng(File(out).readAsBytesSync()).width, 8);
    });

    test('two directories pair frames by name', () async {
      for (var i = 0; i < 3; i++) {
        write('a/frame_00000$i.png', _gradient(8, 8, shift: i));
        write('b/frame_00000$i.png', _gradient(8, 8, shift: i == 1 ? 9 : i));
      }
      write('a/frame_000003.png', _gradient(8, 8));
      write('b/strip.png', _gradient(8, 8));
      final result = await compareFramePaths(
        '${temp.path}/a',
        '${temp.path}/b',
        out: '${temp.path}/diff',
      );
      expect(result['identical'], isFalse);
      expect(result['compared'], 3);
      expect(result['differingFrames'], 1);
      expect(result['firstDifference'], 'frame_000001.png');
      expect(result['onlyInA'], ['frame_000003.png']);
      expect(result.containsKey('onlyInB'), isFalse);
      expect(File('${temp.path}/diff/frame_000001.png').existsSync(), isTrue);
      expect(File('${temp.path}/diff/frame_000000.png').existsSync(), isFalse);

      final same = await compareFramePaths('${temp.path}/b', '${temp.path}/b');
      expect(same['identical'], isTrue);
      expect(same['compared'], 3);
    });

    test('a file against a directory is refused', () async {
      final a = write('a.png', _gradient(8, 8));
      expect(() => compareFramePaths(a, temp.path), throwsArgumentError);
    });
  });
}
