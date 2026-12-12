import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/gpu_available.dart';

ByteData _bytes(int length, [int fill = 0xAB]) {
  final data = ByteData(length);
  for (var i = 0; i < length; i++) {
    data.setUint8(i, fill);
  }
  return data;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GpuSubmissionTracker', () {
    test('watermark handles out of order completion', () {
      final tracker = GpuSubmissionTracker();
      expect(tracker.completedThrough, 0);

      final a = tracker.record();
      final b = tracker.record();
      final c = tracker.record();
      expect(tracker.latestSubmission, c);

      tracker.complete(b);
      expect(tracker.completedThrough, 0);
      tracker.complete(a);
      expect(tracker.completedThrough, b);
      tracker.complete(c);
      expect(tracker.completedThrough, c);
    });

    test('frames in flight counts ended frames the GPU has not finished', () {
      final tracker = GpuSubmissionTracker();
      expect(tracker.framesInFlight, 0);
      tracker.endFrame();
      expect(tracker.framesInFlight, 0, reason: 'nothing submitted yet');
      final a = tracker.record();
      final b = tracker.record();
      tracker.endFrame();
      final c = tracker.record();
      tracker.endFrame();
      expect(tracker.framesInFlight, 2);
      // A paced frame submits nothing and adds no frame.
      tracker.endFrame();
      expect(tracker.framesInFlight, 2);
      tracker.complete(a);
      expect(tracker.framesInFlight, 2, reason: 'frame one still has b');
      tracker.complete(b);
      expect(tracker.framesInFlight, 1);
      tracker.complete(c);
      expect(tracker.framesInFlight, 0);
    });

    test('renders in one display frame pace together', () {
      final tracker = GpuSubmissionTracker();
      // Two scenes paint in display frame 1.
      tracker.beginFrame(1);
      final a = tracker.record();
      tracker.endFrame();
      expect(tracker.priorFramesInFlight, 0, reason: "the first's own frame");
      final b = tracker.record();
      tracker.endFrame();
      expect(tracker.framesInFlight, 1, reason: 'one frame, not two');
      // Both see frame 1 as a frame behind in display frame 2.
      tracker.beginFrame(2);
      expect(tracker.priorFramesInFlight, 1);
      tracker.complete(a);
      tracker.complete(b);
      expect(tracker.priorFramesInFlight, 0);
      // Unkeyed renders each count as their own frame.
      tracker.beginFrame(null);
      tracker.record();
      tracker.endFrame();
      tracker.record();
      tracker.endFrame();
      expect(tracker.priorFramesInFlight, 2);
    });

    test('completion listeners run after a submission completes', () {
      final tracker = GpuSubmissionTracker();
      var fired = 0;
      late void Function() once;
      // A listener that removes itself once the tracker drains, the shape
      // the scene uses to release a paced frame.
      once = () {
        fired++;
        if (tracker.framesInFlight == 0) {
          tracker.removeCompletionListener(once);
        }
      };
      tracker.addCompletionListener(once);
      final a = tracker.record();
      final b = tracker.record();
      tracker.endFrame();
      tracker.complete(a);
      expect(fired, 1);
      tracker.complete(b);
      expect(fired, 2);
      final c = tracker.record();
      tracker.endFrame();
      tracker.complete(c);
      expect(fired, 2, reason: 'removed itself once drained');
    });

    test('before-submit listeners run with the id being recorded', () {
      final tracker = GpuSubmissionTracker();
      final seen = <int>[];
      tracker.addBeforeSubmitListener(seen.add);
      final a = tracker.record();
      final b = tracker.record();
      expect(seen, [a, b]);
    });

    test(
      'nested flush uploads before inner submit and seals with outer id',
      () {
        final tracker = GpuSubmissionTracker();
        final events = <String>[];
        tracker.addBeforeUploadListener(() => events.add('upload'));
        tracker.addBeforeSubmitListener((id) => events.add('seal:$id'));

        late int innerId;
        void flush(gpu.CommandBuffer? submitting) {
          innerId = tracker.record();
          events.add('inner-submitted:$innerId');
        }

        tracker.addBeforeFlushHook(flush);
        final outerId = tracker.recordAfterFlushHooks();
        tracker.removeBeforeFlushHook(flush);

        expect(innerId, 1);
        expect(outerId, 2);
        expect(events, ['upload', 'inner-submitted:1', 'upload', 'seal:2']);

        // If the flush hook throws after recording an inner submission, blocks
        // still seal against the recorded inner id before unwinding.
        events.clear();
        void throwingFlush(gpu.CommandBuffer? submitting) {
          final id = tracker.record();
          events.add('inner-submitted:$id');
          throw StateError('flush boom');
        }

        tracker.addBeforeFlushHook(throwingFlush);
        expect(tracker.recordAfterFlushHooks, throwsStateError);
        expect(events, ['upload', 'inner-submitted:3', 'seal:3']);
      },
    );

    test('a command buffer split uploads without sealing', () {
      final tracker = rendererSubmissions;
      final events = <String>[];
      tracker.addBeforeUploadListener(() => events.add('upload'));
      tracker.addBeforeSubmitListener((id) => events.add('seal:$id'));
      final before = tracker.latestSubmission;

      gpu.beforeCommandBufferSplit!();

      expect(events, ['upload']);
      expect(tracker.latestSubmission, before);
    });
  });

  group('TransientArena.planEmplacement', () {
    test('aligns within the block', () {
      final plan = TransientArena.planEmplacement(
        cursor: 100,
        alignment: 256,
        length: 100,
        blockLength: 1024,
      );
      expect(plan.rollOver, isFalse);
      expect(plan.offset, 256);
    });

    test('rolls over when the write end crosses the block', () {
      // The exact numbers from the flutter_gpu HostBuffer bug observed in
      // the wild: aligned offset 1023744 fits, 1023744 + 656 does not.
      final plan = TransientArena.planEmplacement(
        cursor: 1023744,
        alignment: 256,
        length: 656,
        blockLength: 1024000,
      );
      expect(plan.rollOver, isTrue);
      expect(plan.offset, 0);
    });

    test('a write ending exactly at the block boundary fits', () {
      final plan = TransientArena.planEmplacement(
        cursor: 512,
        alignment: 256,
        length: 512,
        blockLength: 1024,
      );
      expect(plan.rollOver, isFalse);
      expect(plan.offset, 512);
    });
  });

  if (!gpuAvailable()) {
    test(
      'transient arena suite (skipped: no GPU device)',
      () {},
      skip: 'Requires a GPU device.',
    );
    return;
  }

  group('TransientArena', () {
    test('emplacements are aligned and stay inside the block', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(tracker, alignment: 256);

      final first = arena.emplace(_bytes(100));
      final second = arena.emplace(_bytes(100));
      expect(first.offsetInBytes, 0);
      expect(first.lengthInBytes, 100);
      expect(second.offsetInBytes, 256);
      expect(second.lengthInBytes, 100);
      expect(identical(first.buffer, second.buffer), isTrue);
    });

    test('rolls to a new block when the write itself would not fit', () {
      // Regression for the flutter_gpu HostBuffer boundary bug: an aligned
      // offset that fits while the write's end does not (observed in the
      // wild as offset 1023744 + length 656 against a 1024000-byte block).
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024000,
      );

      final first = arena.emplace(_bytes(1023744));
      expect(first.offsetInBytes, 0);
      final second = arena.emplace(_bytes(656));
      expect(second.offsetInBytes, 0); // new block
      expect(second.lengthInBytes, 656);
      expect(identical(first.buffer, second.buffer), isFalse);
    });

    test('oversize requests get a dedicated block', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );

      final big = arena.emplace(_bytes(4096));
      expect(big.offsetInBytes, 0);
      expect(big.lengthInBytes, 4096);

      // The oversize block does not become the bump target.
      final small = arena.emplace(_bytes(64));
      expect(identical(small.buffer, big.buffer), isFalse);
    });

    test('oversize requests reuse a capacity class after completion', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );

      final first = arena.emplace(_bytes(3000));
      final firstId = tracker.record();
      arena.beginFrame();
      tracker.complete(firstId);

      // Both requests belong to the 4096-byte class.
      final second = arena.emplace(_bytes(3500));
      expect(identical(second.buffer, first.buffer), isTrue);
      expect(second.lengthInBytes, 3500);
    });

    test('oversize capacity classes shrink after an idle window', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );

      final ids = <int>[];
      for (var frame = 0; frame < 4; frame++) {
        arena.emplace(_bytes(3000));
        ids.add(tracker.record());
        arena.beginFrame();
      }
      for (final id in ids) {
        tracker.complete(id);
      }
      for (var i = 0; i <= kTransientIdleFrames; i++) {
        arena.beginFrame();
      }
      expect(arena.blockCount, lessThanOrEqualTo(1));
    });

    test('reuses blocks only after their submissions complete', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );

      final first = arena.emplace(_bytes(100));
      tracker.record(); // seals + stamps the block
      arena.beginFrame();

      // Still in flight: the next frame must use a different device buffer.
      final second = arena.emplace(_bytes(100));
      expect(identical(second.buffer, first.buffer), isFalse);
      tracker.record();
      arena.beginFrame();

      // Everything completed: a pooled block is reused, most recent first.
      tracker.complete(1);
      tracker.complete(2);
      final third = arena.emplace(_bytes(100));
      expect(identical(third.buffer, second.buffer), isTrue);
      expect(arena.blockCount, 2);
    });

    test('a submission seals the open block mid-frame', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );

      final before = arena.emplace(_bytes(100));
      tracker.record(); // a pass submits; open blocks seal
      final after = arena.emplace(_bytes(100));
      // Sealed blocks are never written again, so the post-submit
      // emplacement lands in a fresh block.
      expect(identical(after.buffer, before.buffer), isFalse);
    });

    test('grows under pending load and shrinks back after completion', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );

      final ids = <int>[];
      for (var frame = 0; frame < 4; frame++) {
        arena.emplace(_bytes(512));
        ids.add(tracker.record());
        arena.beginFrame();
      }
      expect(arena.blockCount, 4);

      for (final id in ids) {
        tracker.complete(id);
      }
      // Freshly used blocks stay pooled; once idle long enough they go.
      arena.beginFrame();
      expect(arena.blockCount, 4);
      for (var i = 0; i <= kTransientIdleFrames; i++) {
        arena.beginFrame();
      }
      expect(arena.blockCount, lessThanOrEqualTo(1));
    });

    test('a surplus block ages out while the working set is reused', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );
      // A spike needs two blocks at once, then one block per frame.
      arena.emplace(_bytes(100));
      final a = tracker.record();
      arena.emplace(_bytes(100));
      tracker
        ..complete(a)
        ..complete(tracker.record());
      arena.beginFrame();
      expect(arena.blockCount, 2);
      final seen = <Object>{};
      for (var i = 0; i <= kTransientIdleFrames + 1; i++) {
        seen.add(arena.emplace(_bytes(100)).buffer);
        tracker.complete(tracker.record());
        arena.beginFrame();
      }
      expect(seen.length, 1);
      expect(arena.blockCount, 1);
    });

    test('paced frames and lighter frames keep the pool', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );
      // Each frame fills three blocks (one per submission), with a paced
      // frame (no emplacements at all) and a lighter frame in between.
      final seen = <Object>{};
      void frame(int submissions) {
        arena.beginFrame();
        for (var i = 0; i < submissions; i++) {
          seen.add(arena.emplace(_bytes(100)).buffer);
          tracker.complete(tracker.record());
        }
      }

      for (var i = 0; i < 20; i++) {
        frame(3);
        frame(0);
        frame(1);
      }
      // Blocks complete as soon as they are submitted here, so steady state
      // needs only what one frame fills; nothing is reallocated.
      expect(seen.length, lessThanOrEqualTo(4));
    });

    test(
      'immediate pool: every emplacement gets its own zero-offset buffer',
      () {
        final tracker = GpuSubmissionTracker();
        final pool = ImmediatePoolTransients(tracker);

        final a = pool.emplace(_bytes(100));
        final b = pool.emplace(_bytes(100));
        expect(a.offsetInBytes, 0);
        expect(b.offsetInBytes, 0);
        expect(identical(a.buffer, b.buffer), isFalse);
        expect(pool.bufferCount, 2);
      },
    );

    test('immediate pool: recycles same-class buffers after completion', () {
      final tracker = GpuSubmissionTracker();
      final pool = ImmediatePoolTransients(tracker);

      final first = pool.emplace(_bytes(100)); // 512 class
      final id = tracker.record();
      pool.beginFrame();

      // Pending: a new buffer is required.
      final second = pool.emplace(_bytes(80));
      expect(identical(second.buffer, first.buffer), isFalse);
      final id2 = tracker.record();
      pool.beginFrame();

      tracker.complete(id);
      tracker.complete(id2);
      final third = pool.emplace(_bytes(64)); // same 512 class
      expect(
        identical(third.buffer, first.buffer) ||
            identical(third.buffer, second.buffer),
        isTrue,
      );
    });

    test('immediate pool: reuses newest eligible buffers by size class', () {
      final tracker = GpuSubmissionTracker();
      final pool = ImmediatePoolTransients(tracker);
      final aSmall = pool.emplace(_bytes(100));
      final aLarge = pool.emplace(_bytes(700));
      final a = tracker.record();
      final bSmallOlder = pool.emplace(_bytes(100));
      final bSmallNewer = pool.emplace(_bytes(100));
      final bLarge = pool.emplace(_bytes(700));
      final b = tracker.record();
      final cSmall = pool.emplace(_bytes(100));
      final c = tracker.record();

      tracker.complete(b);
      final dSmall = pool.emplace(_bytes(100));
      final d = tracker.record();
      expect(pool.bufferCount, 7);
      expect(tracker.completedThrough, 0);
      expect(
        [
          aSmall,
          bSmallOlder,
          bSmallNewer,
          cSmall,
        ].any((view) => identical(view.buffer, dSmall.buffer)),
        isFalse,
      );

      tracker.complete(a);
      expect(tracker.completedThrough, b);
      for (final expected in [bSmallNewer, bSmallOlder, aSmall]) {
        expect(
          identical(pool.emplace(_bytes(80)).buffer, expected.buffer),
          isTrue,
        );
      }
      for (final expected in [bLarge, aLarge]) {
        expect(
          identical(pool.emplace(_bytes(600)).buffer, expected.buffer),
          isTrue,
        );
      }
      tracker.complete(c);
      expect(
        identical(pool.emplace(_bytes(100)).buffer, cSmall.buffer),
        isTrue,
      );
      tracker.complete(d);
      expect(
        identical(pool.emplace(_bytes(100)).buffer, dSmall.buffer),
        isTrue,
      );
      expect(pool.bufferCount, 7);
    });

    test('immediate pool: seals unsubmitted data at a completed watermark', () {
      final tracker = GpuSubmissionTracker();
      final pool = ImmediatePoolTransients(tracker);
      final first = pool.emplace(_bytes(100));
      final id = tracker.record();
      final second = pool.emplace(_bytes(100));
      tracker.complete(id);

      pool.beginFrame();
      expect(
        identical(pool.emplace(_bytes(100)).buffer, second.buffer),
        isTrue,
      );
      expect(identical(pool.emplace(_bytes(100)).buffer, first.buffer), isTrue);
      pool.beginFrame();
      expect(tracker.completedThrough, id);
      expect(identical(pool.emplace(_bytes(100)).buffer, first.buffer), isTrue);
      expect(
        identical(pool.emplace(_bytes(100)).buffer, second.buffer),
        isTrue,
      );
      expect(pool.bufferCount, 2);
    });

    test('immediate pool: retires idle completed buffers across classes', () {
      final tracker = GpuSubmissionTracker();
      final pool = ImmediatePoolTransients(tracker);
      final small = pool.emplace(_bytes(100));
      pool.emplace(_bytes(700));
      final id = tracker.record();
      for (var i = 0; i <= kTransientIdleFrames; i++) {
        pool.beginFrame();
      }
      expect(pool.bufferCount, 2);

      tracker.complete(id);
      expect(identical(pool.emplace(_bytes(100)).buffer, small.buffer), isTrue);
      final reused = tracker.record();
      pool.beginFrame();
      expect(pool.bufferCount, 1);
      for (var i = 0; i <= kTransientIdleFrames; i++) {
        pool.beginFrame();
      }
      expect(pool.bufferCount, 1);

      tracker.complete(reused);
      pool.beginFrame();
      expect(pool.bufferCount, 0);
    });

    test('immediate pool: releases buffers left idle', () {
      final tracker = GpuSubmissionTracker();
      final pool = ImmediatePoolTransients(tracker);

      final ids = <int>[];
      for (var frame = 0; frame < 4; frame++) {
        pool.emplace(_bytes(100));
        pool.emplace(_bytes(100));
        ids.add(tracker.record());
        pool.beginFrame();
      }
      for (final id in ids) {
        tracker.complete(id);
      }
      pool.beginFrame();
      expect(pool.bufferCount, greaterThan(1));
      // Buffers idle for kTransientIdleFrames are released.
      for (var i = 0; i <= kTransientIdleFrames; i++) {
        pool.beginFrame();
      }
      expect(pool.bufferCount, lessThanOrEqualTo(1));
    });

    test('emplaceTyped places a typed list like its byte view', () {
      final data = Float32List.fromList([for (var i = 0; i < 25; i++) i + 0.5]);
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(tracker, alignment: 16);
      final pool = ImmediatePoolTransients(tracker);

      final typed = arena.emplaceTyped(data);
      final bytes = arena.emplace(ByteData.sublistView(data));
      expect(typed.lengthInBytes, data.lengthInBytes);
      expect(bytes.lengthInBytes, data.lengthInBytes);
      expect(bytes.offsetInBytes % 16, 0);
      expect(pool.emplaceTyped(data).lengthInBytes, data.lengthInBytes);
    });

    test('immediate vertex pool recycles typed buffers', () {
      final tracker = GpuSubmissionTracker();
      final pool = ImmediatePoolTransients(tracker, vertexData: true);
      final data = Float32List(100);

      final first = pool.emplaceTyped(data);
      final id = tracker.record();
      pool.beginFrame();
      tracker.complete(id);
      final second = pool.emplaceTyped(data);

      expect(identical(second.buffer, first.buffer), isTrue);
      expect(pool.bufferCount, 1);
    });

    test('single flush per block: staged bytes upload on seal', () {
      final tracker = GpuSubmissionTracker();
      final arena = TransientArena(
        tracker,
        alignment: 256,
        blockLengthInBytes: 1024,
      );

      // Interleave two emplacements, then seal via a recorded submission.
      // The device buffer contents cannot be read back here (no readback in
      // the shim-agnostic API), so this exercises the code path for
      // crashes/asserts and leaves visual verification to the smoke scenes.
      arena.emplace(_bytes(100, 0x11));
      arena.emplace(_bytes(100, 0x22));
      tracker.record();
      arena.beginFrame();
    });
  });
}
