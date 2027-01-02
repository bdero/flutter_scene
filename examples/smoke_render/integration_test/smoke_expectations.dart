import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' as flutter_test;
import 'package:flutter_test/flutter_test.dart' hide testWidgets;

/// What a lane is known to do with a test.
enum SmokeExpectationKind {
  /// The test runs and must fail. A pass fails the lane, so a fixed test
  /// gets its entry removed.
  fail,

  /// The test does not run, for a crash or hang that would end the whole run.
  skip,

  /// The test runs and either result passes, until the entry's date.
  flaky,
}

/// A test known to misbehave on some lanes.
class SmokeExpectation {
  const SmokeExpectation(
    this.test, {
    required this.lanes,
    required this.reason,
    this.kind = SmokeExpectationKind.fail,
    this.until,
  });

  /// The test's description, as passed to `testWidgets`.
  final String test;

  /// Lane names this applies to. A name also covers the lanes under it, so
  /// `android` covers `android_vulkan` and `android_vulkan_a16`.
  final Set<String> lanes;

  /// Why, with an issue link or a TODO topic.
  final String reason;

  final SmokeExpectationKind kind;

  /// The day a [SmokeExpectationKind.flaky] entry stops applying, as
  /// `yyyy-mm-dd`. Required for flaky entries, so none outlives its cause
  /// unnoticed.
  final String? until;

  bool covers(String lane) =>
      lanes.any((name) => lane == name || lane.startsWith('${name}_'));
}

/// The known failures, by lane.
const kSmokeExpectations = <SmokeExpectation>[
  // TODO(ios-ratio-3-canvas-tests): both fail on iPhone simulators, whose
  // pixel ratio is 3, and pass at ratios 1 and about 2.6. Frames are captured
  // at a ratio of 1, so the cause may be the capture's downsample and not the
  // drawing. Find which, then fix the drawing or size the checks by ratio.
  SmokeExpectation(
    'shapes and text stand in world layers',
    lanes: {'ios'},
    reason:
        'TODO(ios-ratio-3-canvas-tests): the circle edge shows 78 partial '
        'pixels, under the 4 per radius pixel the check wants',
  ),
  SmokeExpectation(
    'a subpixel-scrolling camera moves smoothly on screen',
    lanes: {'ios'},
    reason:
        'TODO(ios-ratio-3-canvas-tests): smooth frames leave 512 to 1024 '
        'misfits against a budget of 40',
  ),
];

const _laneDefine = String.fromEnvironment('SMOKE_LANE');
const _androidBackend = String.fromEnvironment(
  'SMOKE_EXPECTED_ANDROID_IMPELLER_BACKEND',
);
const _webGpu = bool.fromEnvironment('flutter_scene.webgpu');

/// The lane this run is, `<platform>[_<backend>[_<device>]]`.
///
/// `--dart-define=SMOKE_LANE=<name>` sets it, which a run on a named device
/// needs. Otherwise it follows from the platform and the backend defines the
/// CI lanes already pass.
final String smokeLane = () {
  if (_laneDefine.isNotEmpty) return _laneDefine;
  if (kIsWeb) return _webGpu ? 'web_webgpu' : 'web';
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => switch (_androidBackend) {
      'vulkan' => 'android_vulkan',
      'opengles' => 'android_gles',
      _ => 'android',
    },
    TargetPlatform.iOS => 'ios',
    TargetPlatform.macOS => 'macos',
    TargetPlatform.linux => 'linux',
    TargetPlatform.windows => 'windows',
    TargetPlatform.fuchsia => 'fuchsia',
  };
}();

/// The expectation for [test] on [lane], if any.
SmokeExpectation? smokeExpectationFor(
  String test,
  String lane, {
  List<SmokeExpectation> among = kSmokeExpectations,
  DateTime? now,
}) {
  for (final entry in among) {
    if (entry.test != test || !entry.covers(lane)) continue;
    if (entry.kind != SmokeExpectationKind.flaky) return entry;
    final until = DateTime.tryParse(entry.until ?? '');
    if (until == null) {
      throw StateError('The flaky entry for "$test" needs an until date.');
    }
    if ((now ?? DateTime.now()).isBefore(until)) return entry;
  }
  return null;
}

/// `testWidgets`, applying [kSmokeExpectations] for this run's lane.
///
/// The smoke test file imports this in place of `flutter_test`'s, so every
/// test it declares is covered.
void testWidgets(
  String description,
  WidgetTesterCallback callback, {
  bool? skip,
  Timeout? timeout,
  dynamic tags,
}) {
  final expected = smokeExpectationFor(description, smokeLane);
  if (expected == null) {
    flutter_test.testWidgets(
      description,
      callback,
      skip: skip,
      timeout: timeout,
      tags: tags,
    );
    return;
  }
  void report(String outcome) {
    // ignore: avoid_print
    print(
      'SMOKE_EXPECTED ${expected.kind.name} on $smokeLane, $outcome: '
      '$description (${expected.reason})',
    );
  }

  if (expected.kind == SmokeExpectationKind.skip) {
    report('not run');
    flutter_test.testWidgets(description, callback, skip: true);
    return;
  }
  flutter_test.testWidgets(
    description,
    (tester) async {
      Object? failure;
      try {
        await callback(tester);
      } catch (error) {
        failure = error;
      }
      // Errors the framework caught while pumping surface here, not as a
      // throw from the body.
      failure ??= tester.takeException();
      if (failure != null) {
        report('failed');
        return;
      }
      report('passed');
      if (expected.kind == SmokeExpectationKind.fail) {
        fail(
          '"$description" passed on $smokeLane. Remove its entry from '
          'kSmokeExpectations.',
        );
      }
    },
    skip: skip,
    timeout: timeout,
    tags: tags,
  );
}
