import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/indirect_buffer.dart'
    show DrawIndexedIndirectArgs, DrawIndirectArgs;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Indirect draw and dispatch argument encoding', () {
    test(
      'DrawIndirectArgs encodes 16 bytes in canonical Vulkan/Metal/WebGPU layout',
      () {
        const args = DrawIndirectArgs(
          vertexCount: 36,
          instanceCount: 128,
          firstVertex: 4,
          firstInstance: 2,
        );
        final words = args.toUint32List();
        expect(words.lengthInBytes, DrawIndirectArgs.byteSize);
        expect(words, [36, 128, 4, 2]);
      },
    );

    test(
      'DrawIndexedIndirectArgs encodes 20 bytes including signed baseVertex',
      () {
        const args = DrawIndexedIndirectArgs(
          indexCount: 1024,
          instanceCount: 64,
          firstIndex: 12,
          baseVertex: -16,
          firstInstance: 3,
        );
        final data = args.toByteData();
        expect(data.lengthInBytes, DrawIndexedIndirectArgs.byteSize);
        expect(data.getUint32(0, Endian.little), 1024);
        expect(data.getUint32(4, Endian.little), 64);
        expect(data.getUint32(8, Endian.little), 12);
        expect(data.getInt32(12, Endian.little), -16);
        expect(data.getUint32(16, Endian.little), 3);
      },
    );

    test('DispatchIndirectArgs encodes 12 bytes', () {
      const args = DispatchIndirectArgs(
        workgroupCountX: 16,
        workgroupCountY: 8,
        workgroupCountZ: 4,
      );
      final words = args.toUint32List();
      expect(words.lengthInBytes, DispatchIndirectArgs.byteSize);
      expect(words, [16, 8, 4]);
    });
  });

  group('GpuReadbackRing non-blocking backpressure and ordering', () {
    test(
      'enforces maxInFlight, drops excess requests, and delivers newest frame',
      () async {
        final completers = <Completer<Uint8List>>[];
        final delivered = <(int, int)>[];

        final ring = GpuReadbackRing(
          byteLength: 16,
          maxInFlight: 2,
          onData: (bytes, frame) => delivered.add((frame, bytes[0])),
        );

        Future<Uint8List> enqueue() {
          final c = Completer<Uint8List>();
          completers.add(c);
          return c.future;
        }

        expect(ring.requestCustom(enqueue, frameIndex: 1), isTrue);
        expect(ring.requestCustom(enqueue, frameIndex: 2), isTrue);
        // 3rd request hits maxInFlight == 2 and drops cleanly without stalling.
        expect(ring.requestCustom(enqueue, frameIndex: 3), isFalse);
        expect(ring.inFlightCount, 2);
        expect(ring.droppedCount, 1);

        // Complete frame 2 first, then stale frame 1 (frame 1 must not overwrite frame 2).
        completers[1].complete(Uint8List.fromList([20, 0, 0, 0]));
        await Future<void>.delayed(Duration.zero);
        expect(ring.latestFrame, 2);
        expect(ring.latestBytes![0], 20);
        expect(ring.inFlightCount, 1);

        completers[0].complete(Uint8List.fromList([10, 0, 0, 0]));
        await Future<void>.delayed(Duration.zero);
        expect(ring.latestFrame, 2);
        expect(ring.latestBytes![0], 20);
        expect(ring.inFlightCount, 0);
        expect(ring.completedCount, 2);
        expect(delivered, [(2, 20)]);

        // After dispose, new requests are rejected cleanly.
        ring.dispose();
        expect(ring.isDisposed, isTrue);
        expect(ring.requestCustom(enqueue, frameIndex: 4), isFalse);
      },
    );

    test(
      'surfaces synchronous and asynchronous readback errors without leaking slots',
      () async {
        final errors = <(int, Object)>[];
        final ring = GpuReadbackRing(
          byteLength: 16,
          maxInFlight: 1,
          onError: (err, _, frame) => errors.add((frame, err)),
        );

        // Synchronous throw must not leak the single in-flight slot.
        expect(
          ring.requestCustom(
            () => throw UnsupportedError('sync'),
            frameIndex: 1,
          ),
          isTrue,
        );
        await Future<void>.delayed(Duration.zero);
        expect(ring.inFlightCount, 0);
        expect(ring.errorCount, 1);

        // Asynchronous failure also frees the slot and fires onError.
        expect(
          ring.requestCustom(
            () => Future<Uint8List>.error(StateError('async')),
            frameIndex: 2,
          ),
          isTrue,
        );
        await Future<void>.delayed(Duration.zero);
        expect(ring.inFlightCount, 0);
        expect(ring.errorCount, 2);
        expect(errors.length, 2);
        expect(errors[0].$1, 1);
        expect(errors[1].$1, 2);
      },
    );
  });
}
