// The sharing and reference counting behind SoloudAudioEngine's clips, with
// no audio engine involved.

import 'dart:async';

import 'package:flutter_scene_soloud/src/shared_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> released;
  late SharedCache<String, String> cache;
  late int loads;

  Future<String> load(String key) async {
    loads++;
    return 'value of $key';
  }

  setUp(() {
    released = [];
    loads = 0;
    cache = SharedCache(release: released.add);
  });

  test('loads a key once and shares the value', () async {
    final a = await cache.acquire('a', () => load('a'));
    final b = await cache.acquire('a', () => load('a'));

    expect(a, 'value of a');
    expect(b, same(a));
    expect(loads, 1);
    expect(cache.holdersOf('a'), 2);
  });

  test('concurrent acquires share one load', () async {
    final gate = Completer<String>();
    var calls = 0;
    Future<String> slowLoad() {
      calls++;
      return gate.future;
    }

    final first = cache.acquire('a', slowLoad);
    final second = cache.acquire('a', slowLoad);
    gate.complete('slow');

    expect(await first, 'slow');
    expect(await second, 'slow');
    expect(calls, 1);
    expect(cache.holdersOf('a'), 2);
  });

  test('releases the value when the last holder lets go', () async {
    await cache.acquire('a', () => load('a'));
    await cache.acquire('a', () => load('a'));

    cache.release('a');
    expect(released, isEmpty);
    expect(cache.holdersOf('a'), 1);

    cache.release('a');
    expect(released, ['value of a']);
    expect(cache.length, 0);
  });

  test('loads again after the value was released', () async {
    await cache.acquire('a', () => load('a'));
    cache.release('a');
    await cache.acquire('a', () => load('a'));

    expect(loads, 2);
  });

  test('keys are independent', () async {
    await cache.acquire('a', () => load('a'));
    await cache.acquire('b', () => load('b'));
    cache.release('a');

    expect(released, ['value of a']);
    expect(cache.holdersOf('b'), 1);
  });

  test('a failed load reaches every caller and is forgotten', () async {
    final gate = Completer<String>();
    final first = cache.acquire('a', () => gate.future);
    final second = cache.acquire('a', () => gate.future);
    gate.completeError(StateError('decode failed'));

    await expectLater(first, throwsStateError);
    await expectLater(second, throwsStateError);
    expect(cache.length, 0);

    expect(await cache.acquire('a', () => load('a')), 'value of a');
  });

  test('releasing a key nobody holds does nothing', () {
    cache.release('missing');

    expect(released, isEmpty);
  });
}
