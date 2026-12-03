import 'dart:typed_data';

import 'package:scene_world_3d/src/render/instance_packing.dart';
import 'package:flutter_test/flutter_test.dart';

// Records every write so tests can see which payload got which records.
class _Writer implements RetainedRingWriter<int> {
  int _next = 0;
  final List<String> log = [];

  @override
  int allocate() {
    final id = _next++;
    log.add('alloc $id');
    return id;
  }

  @override
  void writeRange(int payload, int start, int end) =>
      log.add('range $payload $start-$end');

  @override
  void writeAll(int payload) => log.add('all $payload');
}

void main() {
  group('RetainedRing', () {
    test('writes an idle up-to-date slot in place', () {
      final ring = RetainedRing<int>();
      final w = _Writer();
      expect(ring.acquire(0, 0, 0, w), 0);
      // Submission 1 finished, so slot 0 is idle.
      ring.markDirty(2, 4, 1, 1, w);
      expect(w.log, ['alloc 0', 'range 0 2-4']);
      expect(ring.acquire(1, 1, 1, w), 0);
      expect(ring.slots, hasLength(1));
    });

    test('never writes a slot that is still in flight', () {
      final ring = RetainedRing<int>();
      final w = _Writer();
      expect(ring.acquire(0, 0, 0, w), 0); // read by submission 1
      ring.markDirty(5, 6, 0, 1, w); // submission 1 still running
      expect(w.log, ['alloc 0']);
      // Slot 0 is busy and stale, so a second slot is made.
      expect(ring.acquire(0, 1, 1, w), 1); // read by submission 2
      expect(w.log, ['alloc 0', 'alloc 1']);
      // Once submission 1 is done, slot 0 catches up before it is read.
      ring.markDirty(7, 8, 1, 2, w);
      expect(ring.acquire(1, 2, 2, w), 0);
      expect(w.log, ['alloc 0', 'alloc 1', 'range 0 5-6', 'range 0 7-8']);
    });

    test('steady per-frame updates cycle a bounded ring', () {
      final ring = RetainedRing<int>();
      final w = _Writer();
      var completed = 0;
      var latest = 0;
      for (var frame = 0; frame < 50; frame++) {
        ring.markDirty(0, 1, completed, frame, w);
        expect(ring.acquire(completed, latest, frame, w), isNotNull);
        latest++;
        // Two frames in flight.
        if (latest > 2) completed = latest - 2;
      }
      expect(ring.slots.length, lessThanOrEqualTo(3));
      expect(
        w.log.where((e) => e.startsWith('alloc')).length,
        ring.slots.length,
      );
    });

    test('falls back when every slot is in flight and stale', () {
      final ring = RetainedRing<int>(maxSlots: 2);
      final w = _Writer();
      expect(ring.acquire(0, 0, 0, w), 0);
      ring.markDirty(0, 1, 0, 1, w);
      expect(ring.acquire(0, 1, 1, w), 1);
      ring.markDirty(0, 1, 0, 2, w);
      expect(ring.acquire(0, 2, 2, w), isNull);
    });

    test('too many queued ranges become one full upload', () {
      final ring = RetainedRing<int>(maxPendingRanges: 2);
      final w = _Writer();
      ring.acquire(0, 0, 0, w);
      for (var i = 0; i < 3; i++) {
        ring.markDirty(i, i + 1, 0, 1, w);
      }
      expect(ring.acquire(1, 1, 1, w), 0);
      expect(w.log, ['alloc 0', 'all 0']);
    });

    test('drops extra slots once updates stop', () {
      final ring = RetainedRing<int>(trimAfterFrames: 10);
      final w = _Writer();
      ring.acquire(0, 0, 0, w);
      ring.markDirty(0, 1, 0, 1, w);
      ring.acquire(0, 1, 1, w);
      expect(ring.slots, hasLength(2));
      // Updates stop; everything completes.
      for (var frame = 2; frame < 20; frame++) {
        ring.acquire(frame, frame, frame, w);
      }
      expect(ring.slots, hasLength(1));
      expect(ring.slots.single.isUpToDate, isTrue);
    });

    test('retainedInstanceRangeBytes slices Float32List by element index', () {
      const recordFloats = 20;
      const instanceCount = 12;
      final records = Float32List(instanceCount * recordFloats);
      for (var i = 0; i < records.length; i++) {
        records[i] = i.toDouble();
      }

      // Full-range and tail-range slices must not scale element indices by 4.
      final tail = retainedInstanceRangeBytes(records, recordFloats, 8, 12);
      expect(tail.lengthInBytes, 4 * recordFloats * 4);
      expect(tail.getFloat32(0, Endian.host), 8.0 * recordFloats);
      expect(
        tail.getFloat32(tail.lengthInBytes - 4, Endian.host),
        (instanceCount * recordFloats - 1).toDouble(),
      );

      final full = retainedInstanceRangeBytes(records, recordFloats, 0, 12);
      expect(full.lengthInBytes, records.lengthInBytes);
    });
  });
}
