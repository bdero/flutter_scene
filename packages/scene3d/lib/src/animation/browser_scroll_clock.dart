import 'dart:js_interop';

import 'package:scene3d/src/animation/sequence_clock.dart';
import 'package:web/web.dart' as web;

/// Moves a sequence by how far a web page has scrolled.
///
/// Without a [section] it is the whole page, 0 at the top and 1 at the
/// bottom. With one it is the way through that element, 0 when its top
/// reaches the top of the window and 1 when its bottom reaches the bottom.
/// That suits a tall section with the canvas held in view by
/// `position: sticky`.
///
/// ```dart
/// final director = SequenceDirectorComponent(
///   sequences: [tour],
///   autoplay: 'tour',
///   clock: BrowserScrollClock(section: document.querySelector('#tour')),
///   clockSmoothing: 0.1,
/// );
/// ```
///
/// Call [dispose] when the section leaves the page.
/// {@category Animation}
class BrowserScrollClock extends SequenceClock {
  /// Follows the page, or [section] of it.
  BrowserScrollClock({this.section}) {
    // Capturing, so a section in a scrolling element of its own counts too.
    web.document.addEventListener('scroll', _listener, _options);
    web.window.addEventListener('resize', _listener, _options);
  }

  /// The element followed, or null for the page.
  final web.Element? section;

  late final JSFunction _listener = ((web.Event _) {
    notifyListeners();
  }).toJS;

  static final web.AddEventListenerOptions _options =
      web.AddEventListenerOptions(passive: true, capture: true);

  // Read when asked, since the page may have been laid out again with no
  // scroll to tell of it.
  @override
  double get progress {
    final view = web.window.innerHeight.toDouble();
    final section = this.section;
    final double passed;
    final double length;
    if (section == null) {
      passed = web.window.scrollY;
      length = web.document.documentElement!.scrollHeight - view;
    } else {
      final box = section.getBoundingClientRect();
      passed = -box.top;
      length = box.height - view;
    }
    if (length <= 0) return passed > 0 ? 1 : 0;
    return (passed / length).clamp(0.0, 1.0);
  }

  @override
  void dispose() {
    web.document.removeEventListener('scroll', _listener, _options);
    web.window.removeEventListener('resize', _listener, _options);
    super.dispose();
  }
}
