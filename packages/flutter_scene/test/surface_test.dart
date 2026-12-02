import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/external_bytes.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/gpu.dart' show PixelFormat;
// ignore: implementation_imports
import 'package:flutter_scene/src/render/render_graph.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/texture/texture_registry.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gpu_available.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final gpu = gpuAvailable();
  const a = Size(64, 32);
  const b = Size(48, 24);
  const c = Size(32, 16);

  group('Surface', () {
    test('a toggling size reuses its targets', () {
      final surface = Surface();
      final ringA = {
        surface.getNextSwapchainColorTexture(a.toSize2D()),
        surface.getNextSwapchainColorTexture(a.toSize2D()),
      };
      final poolA = surface.transientTexturePool();
      surface.getNextSwapchainColorTexture(b.toSize2D());
      final poolB = surface.transientTexturePool();
      expect(identical(poolA, poolB), isFalse);

      // Back to a: the same ring and pool, nothing new.
      final again = {
        surface.getNextSwapchainColorTexture(a.toSize2D()),
        surface.getNextSwapchainColorTexture(a.toSize2D()),
      };
      expect(again, ringA);
      expect(identical(surface.transientTexturePool(), poolA), isTrue);
    });

    test('a switch forgets the previous output', () {
      final surface = Surface();
      surface.getNextSwapchainColorTexture(a.toSize2D());
      expect(surface.lastSwapchainColorTexture(), isNotNull);
      surface.getNextSwapchainColorTexture(b.toSize2D());
      // b's first frame has no previous b output.
      final first = surface.lastSwapchainColorTexture();
      surface.getNextSwapchainColorTexture(a.toSize2D());
      expect(identical(surface.lastSwapchainColorTexture(), first), isFalse);
    });

    test('only the two most recent sizes are kept', () {
      final surface = Surface();
      final firstA = surface.getNextSwapchainColorTexture(a.toSize2D());
      surface.getNextSwapchainColorTexture(b.toSize2D());
      surface.getNextSwapchainColorTexture(c.toSize2D());
      // a was evicted by c, so it reallocates.
      final secondA = surface.getNextSwapchainColorTexture(a.toSize2D());
      expect(identical(firstA, secondA), isFalse);
    });

    test('an idle size is released', () {
      final surface = Surface();
      final firstA = surface.getNextSwapchainColorTexture(a.toSize2D());
      for (var i = 0; i < 300; i++) {
        surface.getNextSwapchainColorTexture(b.toSize2D());
      }
      final secondA = surface.getNextSwapchainColorTexture(a.toSize2D());
      expect(identical(firstA, secondA), isFalse);
    });

    test('every ring and pool texture is stated to the VM at its size', () {
      final surface = Surface();
      final ring = surface.getNextSwapchainColorTexture(a.toSize2D());
      final pooled = surface.transientTexturePool().acquire(
        const TransientTextureDescriptor.color(
          width: 64,
          height: 32,
          format: PixelFormat.r16g16b16a16Float,
        ),
      );
      for (final texture in [ring, pooled]) {
        expect(debugStatedExternalBytes(texture), gpuTextureBytes(texture));
        expect(debugStatedExternalBytes(texture), greaterThan(0));
      }
    });
  }, skip: gpu ? false : 'Requires a GPU device.');
}
