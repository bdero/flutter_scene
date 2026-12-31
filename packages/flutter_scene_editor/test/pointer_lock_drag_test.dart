import 'dart:async';

import 'package:flutter_scene_editor/src/shell/pointer_lock_drag.dart';
import 'package:flutter_scene_input/flutter_scene_input.dart';
import 'package:flutter_scene_input/src/pointer_lock/pointer_lock_backend.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeBackend implements PointerLockBackend {
  bool supported = true;
  bool grants = true;
  Completer<bool>? requestResult;
  int requests = 0;
  int releases = 0;
  Offset pending = Offset.zero;
  void Function(PointerLockLoss reason)? lost;

  @override
  bool get isSupported => supported;

  @override
  Future<bool> request() {
    requests++;
    return requestResult?.future ?? Future<bool>.value(grants);
  }

  @override
  void release() => releases++;

  @override
  Offset takeMovement() {
    final movement = pending;
    pending = Offset.zero;
    return movement;
  }

  @override
  set onLost(void Function(PointerLockLoss reason)? callback) =>
      lost = callback;
}

void main() {
  late _FakeBackend backend;
  late PointerLock lock;
  late PointerLockDrag drag;
  late List<Offset> deltas;

  setUp(() {
    backend = _FakeBackend();
    lock = PointerLock.withBackend(backend);
    drag = PointerLockDrag(lock: lock);
    deltas = [];
    addTearDown(drag.dispose);
  });

  const frame = Duration(milliseconds: 16);

  testWidgets('a drag locks the pointer and reports its movement each frame', (
    tester,
  ) async {
    drag.start(deltas.add);
    expect(backend.requests, 1);
    await tester.pump();
    expect(lock.isLocked, isTrue);

    backend.pending = const Offset(5, -3);
    await tester.pump(frame);
    backend.pending = const Offset(2000, 0);
    await tester.pump(frame);
    await tester.pump(frame);

    expect(deltas, const [Offset(5, -3), Offset(2000, 0)]);
    drag.end();
  });

  testWidgets('pointer deltas are ignored while locked', (tester) async {
    drag.start(deltas.add);
    await tester.pump();

    drag.move(const Offset(9, 9));

    expect(deltas, isEmpty);
    drag.end();
  });

  testWidgets('ending the drag releases the lock and stops reporting', (
    tester,
  ) async {
    drag.start(deltas.add);
    await tester.pump();

    drag.end();
    expect(drag.isActive, isFalse);
    expect(lock.isLocked, isFalse);
    expect(backend.releases, 1);

    backend.pending = const Offset(4, 4);
    await tester.pump(frame);
    drag.move(const Offset(1, 1));
    expect(deltas, isEmpty);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('disposing mid-drag releases the lock', (tester) async {
    drag.start(deltas.add);
    await tester.pump();

    drag.dispose();

    expect(lock.isLocked, isFalse);
    expect(backend.releases, 1);
  });

  testWidgets('a drag ended before the grant arrives leaves nothing locked', (
    tester,
  ) async {
    backend.requestResult = Completer<bool>();
    drag.start(deltas.add);
    drag.end();

    backend.requestResult!.complete(true);
    await tester.pump();

    expect(lock.isLocked, isFalse);
    expect(backend.releases, 1);
  });

  testWidgets('an unsupported platform falls back to pointer deltas', (
    tester,
  ) async {
    backend.supported = false;
    drag.start(deltas.add);
    await tester.pump();

    drag.move(const Offset(3, 1));
    drag.move(const Offset(-1, 0));
    drag.end();

    expect(deltas, const [Offset(3, 1), Offset(-1, 0)]);
    expect(backend.requests, 0);
    expect(backend.releases, 0);
  });

  testWidgets('a refused lock is requested again on the next move', (
    tester,
  ) async {
    backend.grants = false;
    drag.start(deltas.add);
    await tester.pump();
    expect(lock.isLocked, isFalse);

    backend.grants = true;
    drag.move(const Offset(2, 0));
    await tester.pump();
    expect(deltas, const [Offset(2, 0)]);
    expect(lock.isLocked, isTrue);

    backend.pending = const Offset(7, 0);
    await tester.pump(frame);
    expect(deltas, const [Offset(2, 0), Offset(7, 0)]);
    drag.end();
  });

  testWidgets('a lock lost to a focus change falls back to pointer deltas', (
    tester,
  ) async {
    drag.start(deltas.add);
    await tester.pump();

    backend.grants = false;
    backend.lost!(PointerLockLoss.focusLost);
    expect(lock.isLocked, isFalse);
    expect(drag.isActive, isTrue);

    backend.pending = const Offset(50, 0);
    await tester.pump(frame);
    drag.move(const Offset(6, 0));
    await tester.pump();
    expect(deltas, const [Offset(6, 0)]);

    drag.end();
    expect(backend.releases, 0);
  });

  testWidgets('a lock held by someone else drives the drag and survives it', (
    tester,
  ) async {
    unawaited(lock.lock());
    await tester.pump();
    expect(lock.isLocked, isTrue);

    drag.start(deltas.add);
    backend.pending = const Offset(1, 2);
    await tester.pump(frame);
    drag.end();

    expect(deltas, const [Offset(1, 2)]);
    expect(lock.isLocked, isTrue);
    expect(backend.releases, 0);
  });

  testWidgets('starting again replaces the drag in progress', (tester) async {
    final second = <Offset>[];
    drag.start(deltas.add);
    await tester.pump();

    drag.start(second.add);
    await tester.pump();
    backend.pending = const Offset(8, 0);
    await tester.pump(frame);

    expect(deltas, isEmpty);
    expect(second, const [Offset(8, 0)]);
    drag.end();
  });
}
