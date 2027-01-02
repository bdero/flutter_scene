import 'dart:math' as math;

import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/kit/motion/ease.dart';
import 'package:vector_math/vector_math.dart';

/// A choreographed sequence of tweens and callbacks.
///
/// Build it with a cascade, [play] it, and call [update] each frame, or hand it
/// to a [TimelineComponent]. A `start` is in seconds from the beginning, and a
/// piece given none starts where the longest piece so far ends.
///
/// ```dart
/// final reveal = Timeline()
///   ..stagger(letters.length, 0.05, duration: 0.5, ease: Ease.outBack,
///       (i, t) => letters[i].scale = Vector3.all(t))
///   ..tween(start: 0.2, duration: 0.6, onUpdate: (t) => ring.progress = t)
///   ..wait(0.4)
///   ..then(showMenu)
///   ..play();
/// ```
///
/// Playback is deterministic. Within one [update], pieces that end run in time
/// order, each tween applying its final value exactly once however far the
/// delta jumps, and tweens still running are applied last. A tween ending at
/// the same moment as a callback goes first. The first update from the
/// beginning, and each loop, also applies every later tween at its start, so
/// what fades in late is hidden until then. `seek(0)` does so at once.
///
/// A callback may pause, stop, seek or replay its own timeline. Pausing holds
/// at that callback's time.
/// {@category Gameplay kit}
class Timeline {
  /// An empty timeline, stopped at the beginning.
  Timeline({this.loop = false, double timeScale = 1, this.onComplete})
    : assert(timeScale >= 0),
      _timeScale = timeScale;

  /// Whether to start over at the end instead of completing.
  bool loop;

  /// Called when playback reaches the end. Never called while [loop] is true.
  void Function()? onComplete;

  double _timeScale;

  /// How fast time passes, where 2 is twice as fast. Never negative, and
  /// [seek] moves backwards.
  double get timeScale => _timeScale;
  set timeScale(double value) {
    assert(value >= 0);
    _timeScale = value;
  }

  /// The length in seconds, up to the end of the last piece or [wait].
  double get duration => _duration;
  double _duration = 0;

  /// The playback position in seconds.
  double get time => _time;
  double _time = 0;

  /// Whether [update] advances.
  bool get isPlaying => _playing;
  bool _playing = false;

  /// Whether playback reached the end, until the next [play], [stop] or
  /// [seek].
  bool get isComplete => _complete;
  bool _complete = false;

  final List<_Piece> _pieces = [];
  final Map<String, double> _labels = {};

  // Every piece by when it ends, and the tweens by when they start.
  final List<_Piece> _byEnd = [];
  final List<_Piece> _byStart = [];
  bool _sorted = true;

  // The first of _byEnd still to run.
  int _next = 0;
  // Whether the upcoming tweens have yet to be posed.
  bool _fresh = true;
  // Bumped by every seek, so a running update notices one and gives way.
  int _epoch = 0;

  // Wakes the scene that hosts this.
  void Function()? _onPlay;

  // --- Building ---

  /// Calls [callback] at [time].
  void at(double time, void Function() callback) =>
      _add(_Piece(time, 0, callback: callback));

  /// Calls [callback] where the longest piece so far ends.
  void then(void Function() callback) => at(_duration, callback);

  /// Runs [onUpdate] with [ease]d progress, 0 to 1, over [duration].
  ///
  /// A zero [duration] applies the end at [start].
  void tween({
    double? start,
    required double duration,
    EaseCurve ease = Ease.linear,
    required void Function(double t) onUpdate,
  }) => _add(
    _Piece(start ?? _duration, duration, ease: ease, onUpdate: onUpdate),
  );

  /// Runs [onUpdate] with a number going [from] one value [to] another.
  void tweenDouble({
    double? start,
    required double duration,
    required double from,
    required double to,
    EaseCurve ease = Ease.linear,
    required void Function(double value) onUpdate,
  }) => tween(
    start: start,
    duration: duration,
    ease: ease,
    onUpdate: (t) => onUpdate(from * (1 - t) + to * t),
  );

  /// Runs [onUpdate] with a vector going [from] one value [to] another.
  ///
  /// [from] and [to] are copied. Every call gets the same vector, so copy it
  /// to keep it.
  void tweenVector3({
    double? start,
    required double duration,
    required Vector3 from,
    required Vector3 to,
    EaseCurve ease = Ease.linear,
    required void Function(Vector3 value) onUpdate,
  }) {
    final a = from.clone(), b = to.clone(), value = Vector3.zero();
    tween(
      start: start,
      duration: duration,
      ease: ease,
      onUpdate: (t) {
        final u = 1 - t;
        value.setValues(
          a.x * u + b.x * t,
          a.y * u + b.y * t,
          a.z * u + b.z * t,
        );
        onUpdate(value);
      },
    );
  }

  /// Runs [onUpdate] with a color going [from] one value [to] another, channel
  /// by channel. Linear RGBA, as materials take, blends like light does.
  ///
  /// [from] and [to] are copied. Every call gets the same vector, so copy it
  /// to keep it.
  void tweenColor({
    double? start,
    required double duration,
    required Vector4 from,
    required Vector4 to,
    EaseCurve ease = Ease.linear,
    required void Function(Vector4 color) onUpdate,
  }) {
    final a = from.clone(), b = to.clone(), value = Vector4.zero();
    tween(
      start: start,
      duration: duration,
      ease: ease,
      onUpdate: (t) {
        final u = 1 - t;
        value.setValues(
          a.x * u + b.x * t,
          a.y * u + b.y * t,
          a.z * u + b.z * t,
          a.w * u + b.w * t,
        );
        onUpdate(value);
      },
    );
  }

  /// Adds [count] tweens of [duration], each starting [interval] seconds after
  /// the one before, and runs [onUpdate] with the index and progress of each.
  void stagger(
    int count,
    double interval,
    void Function(int index, double t) onUpdate, {
    double? start,
    required double duration,
    EaseCurve ease = Ease.linear,
  }) {
    assert(interval >= 0);
    final first = start ?? _duration;
    for (var i = 0; i < count; i++) {
      tween(
        start: first + i * interval,
        duration: duration,
        ease: ease,
        onUpdate: (t) => onUpdate(i, t),
      );
    }
  }

  /// Leaves [seconds] of rest where the longest piece so far ends.
  void wait(double seconds) {
    assert(seconds >= 0);
    _checkAtRest();
    _duration = _tidy(_duration + seconds);
  }

  /// Names a moment, [at] seconds in or where the longest piece so far ends.
  void label(String name, {double? at}) => _labels[name] = at ?? _duration;

  /// The time of the [label] called [name].
  ///
  /// ```dart
  /// intro.tween(start: intro.timeOf('logo') + 0.1, duration: 1, onUpdate: glow);
  /// ```
  double timeOf(String name) =>
      _labels[name] ??
      (throw ArgumentError.value(name, 'name', 'no such label'));

  /// Adds the pieces of [child] as one block, played at its [timeScale] and
  /// ending with its [onComplete].
  ///
  /// The pieces are copied, so [child] can be added again elsewhere and later
  /// changes to it have no effect here. Its labels stay behind, and it must not
  /// [loop].
  void add(Timeline child, {double? start}) {
    if (child.loop || child._timeScale == 0) {
      throw ArgumentError.value(child, 'child', 'never ends');
    }
    _checkAtRest();
    final offset = start ?? _duration;
    final scale = 1 / child._timeScale;
    final end = _tidy(offset + child._duration * scale);
    // A copy, since a timeline may be added to itself.
    for (final piece in [...child._pieces]) {
      _add(
        _Piece(
          offset + piece.start * scale,
          piece.duration * scale,
          ease: piece.ease,
          onUpdate: piece.onUpdate,
          callback: piece.callback,
        ),
      );
    }
    final done = child.onComplete;
    if (done != null) at(end, done);
    _duration = math.max(_duration, end);
  }

  void _add(_Piece piece) {
    if (!(piece.start >= 0 && piece.duration >= 0 && piece.end.isFinite)) {
      throw ArgumentError('Times must be finite and not negative.');
    }
    _checkAtRest();
    piece.order = _pieces.length;
    _pieces.add(piece);
    _duration = math.max(_duration, piece.end);
    _sorted = false;
  }

  void _checkAtRest() {
    if (_playing || _time > 0) {
      throw StateError('Stop a timeline before adding to it.');
    }
  }

  // --- Playback ---

  /// Starts or resumes, from the beginning when complete.
  void play() {
    if (_complete) _rewind();
    _playing = true;
    _onPlay?.call();
  }

  /// Holds at the current [time].
  void pause() => _playing = false;

  /// Pauses and seeks to the beginning, which applies every tween at its
  /// start.
  void stop() {
    _playing = false;
    seek(0);
  }

  /// Plays from the beginning, whatever it was doing.
  void replay() {
    _rewind();
    play();
  }

  /// Moves to [time] and applies every tween as it stands there, whether that
  /// is forwards or backwards.
  ///
  /// Tweens yet to start are applied at their start and finished ones at their
  /// end. No callback is called. Playback carries on with the callbacks at
  /// [time] and after, so the ones skipped over never run.
  void seek(double time) {
    final epoch = ++_epoch;
    _sort();
    _complete = false;
    _fresh = false;
    _time = time.clamp(0, _duration).toDouble();
    _next = 0;
    while (_next < _byEnd.length && _passed(_byEnd[_next])) {
      _next++;
    }
    _applyUpcoming();
    // Finished tweens in the order they ended, so the latest has the last say.
    for (var i = 0; i < _byEnd.length && _byEnd[i].end <= _time; i++) {
      if (epoch != _epoch) return;
      if (_byEnd[i].isTween) _byEnd[i].finish();
    }
    if (epoch == _epoch) _applyRunning();
  }

  bool _passed(_Piece piece) =>
      piece.isTween ? piece.end <= _time : piece.end < _time;

  /// Advances by [dt] seconds, scaled by [timeScale], while playing.
  void update(double dt) {
    if (!_playing || dt < 0) return;
    _sort();
    final epoch = _epoch;
    if (_fresh) {
      _fresh = false;
      _applyUpcoming();
      if (_epoch != epoch) return;
    }
    var goal = _time + dt * _timeScale;
    while (true) {
      while (_next < _byEnd.length && _byEnd[_next].end <= goal) {
        final piece = _byEnd[_next++];
        _time = math.max(_time, piece.end);
        piece.finish();
        if (_epoch != epoch) return;
        if (!_playing) return _applyRunning();
      }
      if (goal < _duration) {
        _time = goal;
        return _applyRunning();
      }
      _time = _duration;
      if (!loop || _duration <= 0) break;
      goal -= _duration;
      _time = 0;
      _next = 0;
      _applyUpcoming();
      if (_epoch != epoch || !_playing) return;
    }
    _playing = false;
    _complete = true;
    onComplete?.call();
  }

  void _rewind() {
    _epoch++;
    _time = 0;
    _next = 0;
    _fresh = true;
    _complete = false;
  }

  // Latest first, so of two tweens on one property the earlier has the last
  // say.
  void _applyUpcoming() {
    final epoch = _epoch;
    for (var i = _byStart.length - 1; i >= 0; i--) {
      final piece = _byStart[i];
      if (piece.start <= _time) return;
      piece.apply(0);
      if (_epoch != epoch) return;
    }
  }

  void _applyRunning() {
    final epoch = _epoch;
    for (var i = 0; i < _byStart.length; i++) {
      final piece = _byStart[i];
      if (piece.start > _time) return;
      if (piece.end <= _time) continue;
      piece.apply((_time - piece.start) / (piece.end - piece.start));
      if (_epoch != epoch) return;
    }
  }

  void _sort() {
    if (_sorted) return;
    _sorted = true;
    _next = 0;
    _fresh = true;
    _byEnd
      ..clear()
      ..addAll(_pieces)
      ..sort(_Piece.compareEnds);
    _byStart
      ..clear()
      ..addAll(_pieces.where((piece) => piece.isTween))
      ..sort(_Piece.compareStarts);
  }
}

// Drops the rounding of a sum such as 0.1 + 0.2, so a tween and a callback
// meant for the same moment tie.
double _tidy(double seconds) =>
    seconds.isFinite ? (seconds * 1e9).roundToDouble() / 1e9 : seconds;

// A tween, or a callback when it has no onUpdate.
final class _Piece {
  _Piece(
    double start,
    this.duration, {
    this.ease = Ease.linear,
    this.onUpdate,
    this.callback,
  }) : start = _tidy(start),
       end = _tidy(start + duration);

  final double start;
  final double duration;
  final double end;
  final EaseCurve ease;
  final void Function(double t)? onUpdate;
  final void Function()? callback;
  int order = 0;

  bool get isTween => onUpdate != null;

  void apply(double t) => onUpdate!(ease(t));

  void finish() => isTween ? apply(1) : callback!();

  static int compareStarts(_Piece a, _Piece b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.order.compareTo(b.order);
  }

  static int compareEnds(_Piece a, _Piece b) {
    final byEnd = a.end.compareTo(b.end);
    if (byEnd != 0) return byEnd;
    if (a.isTween != b.isTween) return a.isTween ? -1 : 1;
    return compareStarts(a, b);
  }
}

/// Updates timelines from a node, so they follow scene time and stop when the
/// node leaves the scene.
///
/// ```dart
/// final motion = TimelineComponent();
/// node.addComponent(motion);
/// motion.play(Timeline()..tween(duration: 0.3, onUpdate: flash));
/// ```
/// {@category Gameplay kit}
class TimelineComponent extends Component {
  /// Hosts [timelines], each advancing whenever it is playing.
  TimelineComponent([Iterable<Timeline> timelines = const []]) {
    timelines.forEach(add);
  }

  final List<Timeline> _timelines = [];
  final Set<Timeline> _oneShots = {};
  int _cursor = 0;
  int _end = 0;

  /// Hosts [timeline] until it is removed. Play it whenever it is needed.
  void add(Timeline timeline) {
    _oneShots.remove(timeline);
    _host(timeline);
  }

  /// Plays [timeline] from the beginning, letting go of it once it completes
  /// unless it was [add]ed.
  void play(Timeline timeline) {
    if (!_timelines.contains(timeline)) {
      _oneShots.add(timeline);
      _host(timeline);
    }
    timeline.replay();
  }

  /// Stops updating [timeline], leaving it as it stands.
  void remove(Timeline timeline) {
    final index = _timelines.indexOf(timeline);
    if (index < 0) return;
    _timelines.removeAt(index);
    _oneShots.remove(timeline);
    timeline._onPlay = null;
    // Keeps an update in progress on its place.
    if (index <= _cursor) _cursor--;
    if (index < _end) _end--;
  }

  void _host(Timeline timeline) {
    if (_timelines.contains(timeline)) return;
    _timelines.add(timeline);
    timeline._onPlay = _wake;
    if (timeline.isPlaying) _wake();
  }

  void _wake() {
    if (isAttached) node.internalRenderScene?.notifySceneMutated();
  }

  @override
  bool get requiresContinuousTick =>
      enabled && _timelines.any((timeline) => timeline.isPlaying);

  @override
  void update(double deltaSeconds) {
    // One added along the way starts on the next frame.
    _end = _timelines.length;
    for (_cursor = 0; _cursor < _end; _cursor++) {
      final timeline = _timelines[_cursor]..update(deltaSeconds);
      if (timeline.isComplete && _oneShots.contains(timeline)) remove(timeline);
    }
    _end = 0;
  }
}
