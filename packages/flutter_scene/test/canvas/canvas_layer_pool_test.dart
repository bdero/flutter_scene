import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/canvas/canvas_layers.dart';

void main() {
  group('layerBucketSide', () {
    test('rounds up to the next multiple of the bucket', () {
      expect(layerBucketSide(1, 8192), 64);
      expect(layerBucketSide(63, 8192), 64);
      expect(layerBucketSide(65, 8192), 128);
      expect(layerBucketSide(100, 8192), 128);
      expect(layerBucketSide(4097, 8192), 4160);
    });

    test('leaves a multiple of the bucket as it is', () {
      for (var count = 1; count <= 128; count++) {
        final side = count * kLayerSizeBucket;
        expect(layerBucketSide(side, 8192), side);
      }
    });

    test('sizes a few pixels apart share a side', () {
      final sides = {
        for (var pixels = 129; pixels <= 192; pixels++)
          layerBucketSide(pixels, 8192),
      };
      expect(sides, {192});
    });

    test('never passes the device limit', () {
      expect(layerBucketSide(4090, 4096), 4096);
      expect(layerBucketSide(4030, 4050), 4032);
      // The next multiple is over the limit, so the limit itself holds it.
      expect(layerBucketSide(4040, 4050), 4050);
      expect(layerBucketSide(4050, 4050), 4050);
    });
  });

  group('LayerTextureSize', () {
    test('holds its own size and smaller ones within the slack', () {
      final size = LayerTextureSize(256, 192);
      expect(size.area, 256 * 192);
      expect(size.isExact(256, 192), isTrue);
      expect(size.holds(256, 192), isTrue);
      expect(size.isExact(192, 192), isFalse);
      expect(size.holds(192, 192), isTrue);
      expect(size.holds(128, 128), isTrue);
      // Under half a side, where the unused texture costs more than a new
      // one.
      expect(size.holds(64, 192), isFalse);
      expect(size.holds(256, 64), isFalse);
    });

    test('a larger layer does not fit, so it grows at once', () {
      final size = LayerTextureSize(128, 128);
      expect(size.holds(192, 128), isFalse);
      expect(size.holds(128, 192), isFalse);
    });

    test('shrinks only after enough smaller layers in a row', () {
      final size = LayerTextureSize(192, 192);
      for (var i = 0; i < kLayerShrinkRequests; i++) {
        expect(size.claim(128, 128), isTrue, reason: 'request $i');
      }
      expect(size.looseRequests, kLayerShrinkRequests);
      expect(size.claim(128, 128), isFalse);
      // Still refused until something takes it at its own size.
      expect(size.claim(128, 192), isFalse);
      expect(size.claim(192, 192), isTrue);
      expect(size.looseRequests, 0);
    });

    test('a layer at its own size starts the count again', () {
      final size = LayerTextureSize(192, 192);
      for (var i = 0; i < kLayerShrinkRequests - 1; i++) {
        expect(size.claim(128, 128), isTrue);
      }
      expect(size.claim(192, 192), isTrue);
      for (var i = 0; i < kLayerShrinkRequests; i++) {
        expect(size.claim(128, 128), isTrue, reason: 'request $i');
      }
    });

    test('a layer pulsing between two sizes never shrinks', () {
      final size = LayerTextureSize(192, 192);
      for (var beat = 0; beat < 200; beat++) {
        final side = beat % 20 < 10 ? 128 : 192;
        expect(size.holds(side, side), isTrue);
        expect(size.claim(side, side), isTrue, reason: 'beat $beat');
      }
    });
  });
}
