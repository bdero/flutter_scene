import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

bool _usingFallback = false;

/// Gives the test a view size when the app window never gets one.
///
/// A macOS app CI launches in the background can keep a 0x0 window for the
/// whole run, which collapses every scene to an empty region. These tests read
/// their frames from a `RepaintBoundary`, never the window, so after
/// [patience] the view reports [fallback] physical pixels for the rest of the
/// run instead.
Future<void> ensureLayoutSize(
  WidgetTester tester, {
  Size fallback = const Size(1600, 1200),
  Duration patience = const Duration(seconds: 5),
}) async {
  if (!_usingFallback) {
    final watch = Stopwatch()..start();
    while (tester.view.physicalSize.isEmpty && watch.elapsed < patience) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (!tester.view.physicalSize.isEmpty) return;
    _usingFallback = true;
    // ignore: avoid_print
    print(
      'The app window has no size after ${patience.inSeconds} s, '
      'using $fallback physical pixels.',
    );
  }
  tester.view.physicalSize = fallback;
  addTearDown(tester.view.resetPhysicalSize);
}
