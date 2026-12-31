/// The animation graph (curve) editor: per-lane bezier curves for one
/// track, with pan/zoom, fit framing, key and tangent-handle editing, and
/// per-key interpolation modes. Every gesture commits one undoable
/// `setAnimationKeys` on release; while dragging, the preview is local.
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:material_ui/material_ui.dart';
import 'package:scene/scene.dart' hide NodeChange;

import 'package:vector_math/vector_math.dart' show Quaternion, Vector3;

import '../controller/editor_controller.dart';
import '../inspector/euler.dart';
import 'animation_panel.dart';

const _laneOrder = ['', 'x', 'y', 'z', 'w', 'r', 'g', 'b', 'a'];
const _laneColors = <String, Color>{
  '': Color(0xFFB0BEC5),
  'x': Color(0xFFEF5350),
  'y': Color(0xFF66BB6A),
  'z': Color(0xFF42A5F5),
  'w': Color(0xFFFFCA28),
  'r': Color(0xFFEF5350),
  'g': Color(0xFF66BB6A),
  'b': Color(0xFF42A5F5),
  'a': Color(0xFFB0BEC5),
};

/// A bezier handle on a [CurveKey], as an offset from the key in the
/// source's own time units.
class CurveHandle {
  /// Creates a handle offset.
  const CurveHandle(this.dt, this.dv);

  /// Time offset from the key.
  final double dt;

  /// Value offset from the key.
  final double dv;
}

/// One key as the graph editor sees it. [t] is in the source's own time
/// units, seconds for a clip track and 0 to 1 for a particle curve, so the
/// editor never depends on how a source stores its keys.
class CurveKey {
  /// Creates a key at [t].
  const CurveKey(
    this.t,
    this.v, {
    this.interp = AnimationKeyInterp.autoClamped,
    this.inTangent,
    this.outTangent,
  });

  /// The key's time.
  final double t;

  /// The key's value.
  final double v;

  /// How the segment leaving this key interpolates.
  final AnimationKeyInterp interp;

  /// The incoming bezier handle.
  final CurveHandle? inTangent;

  /// The outgoing bezier handle.
  final CurveHandle? outTangent;
}

/// A mutable working copy of one scalar lane's keys during editing.
class _WorkingKey {
  _WorkingKey(this.t, this.v, this.interp, this.inTangent, this.outTangent);

  _WorkingKey.of(CurveKey key)
    : this(key.t, key.v, key.interp, key.inTangent, key.outTangent);

  double t;
  double v;
  AnimationKeyInterp interp;
  CurveHandle? inTangent;
  CurveHandle? outTangent;

  CurveKey toKey() => CurveKey(
    t,
    v,
    interp: interp,
    inTangent: inTangent,
    outTangent: outTangent,
  );
}

enum _DragKind { none, pan, key, inHandle, outHandle, playhead }

/// Where the graph editor reads keys from and writes them back to.
///
/// The editor owns view transform, hit testing, and drag handling only; the
/// source owns identity and persistence. That split is what lets one graph
/// editor serve animation clip tracks and particle curves alike.
abstract class CurveGraphSource {
  /// The committed lanes, lane name to keys, sorted by time.
  Map<String, List<CurveKey>> lanes();

  /// The time step keys sit on, or null when a key may sit anywhere. A key
  /// drag snaps to it.
  double? get gridStep;

  /// Whether edits are allowed (a locked or read-only source refuses them).
  bool get editable;

  /// Why there is nothing to edit, or null when [lanes] is usable.
  String? get unavailableReason;

  /// Commits one lane's keys as a single undoable edit.
  Future<void> commit(String lane, List<CurveKey> keys);
}

/// A [CurveGraphSource] over one track of the active animation clip.
class ClipCurveSource implements CurveGraphSource {
  /// Creates a source over [trackIndex] of [editing]'s clip.
  ClipCurveSource({
    required this.controller,
    required this.editing,
    required this.trackIndex,
  });

  /// The editor controller the edits run through.
  final EditorController controller;

  /// The shared animation editing state naming the active clip.
  final AnimationEditingState editing;

  /// Which track of that clip this source edits.
  final int trackIndex;

  AnimationClipResource? get _clip {
    final id = editing.clipId;
    final resource = id == null
        ? null
        : controller.displayDocument.resources[id];
    return resource is AnimationClipResource ? resource : null;
  }

  AnimationTrackSpec? get _track {
    final clip = _clip;
    if (clip == null || trackIndex < 0 || trackIndex >= clip.tracks.length) {
      return null;
    }
    return clip.tracks[trackIndex];
  }

  @override
  bool get editable {
    final id = editing.clipId;
    return id != null &&
        controller.document.resources[id] is AnimationClipResource &&
        !(_track?.locked ?? true);
  }

  /// The rotation lane of a quaternion track, or null for other tracks.
  RotationCurveLane? get _rotationLane {
    if (_track?.data case KeyframedTrackData(:final lanes)) {
      for (final lane in lanes) {
        if (lane is RotationCurveLane) return lane;
      }
    }
    return null;
  }

  @override
  String? get unavailableReason {
    final track = _track;
    if (track == null) return 'Select a track to edit its curves.';
    if (track.data is! KeyframedTrackData) {
      if (track.property.startsWith(AnimationTrackProperties.pathPrefix)) {
        return 'This track drives a node property by path, which plays as '
            'imported samples and is not curve-editable yet.';
      }
      return 'Sampled tracks are not curve-editable; convert to keyframed '
          'first (the graph button on the track row).';
    }
    if (lanes().isEmpty) {
      return 'This track has no editable curves (discrete tracks edit in '
          'the dopesheet).';
    }
    return null;
  }

  FrameRate get _rate => _clip?.frameRate ?? FrameRate.fps60;

  @override
  double? get gridStep => _rate.secondsAt(1);

  @override
  Map<String, List<CurveKey>> lanes() {
    final rate = _rate;
    // Rotation is stored as quaternions but edited as euler XYZ degrees, the
    // same representation the inspector shows. Successive keys are unwrapped
    // to the nearest equivalent angle so a curve does not jump 360 between
    // keys that are actually adjacent.
    final rotation = _rotationLane;
    if (rotation != null) {
      final x = <CurveKey>[], y = <CurveKey>[], z = <CurveKey>[];
      Vector3? previous;
      for (final key in rotation.keys) {
        var euler = quaternionToEulerXyzDegrees(key.q);
        if (previous != null) euler = _unwrap(previous, euler);
        previous = euler;
        final t = rate.secondsAt(key.frame);
        x.add(CurveKey(t, euler.x, interp: key.interp));
        y.add(CurveKey(t, euler.y, interp: key.interp));
        z.add(CurveKey(t, euler.z, interp: key.interp));
      }
      return {'x': x, 'y': y, 'z': z};
    }
    CurveHandle? handle(KeyTangent? t) =>
        t == null ? null : CurveHandle(rate.secondsAt(t.df), t.dv);
    final out = <String, List<CurveKey>>{};
    if (_track?.data case KeyframedTrackData(:final lanes)) {
      for (final lane in lanes) {
        if (lane is! ScalarCurveLane) continue;
        out[lane.lane] = [
          for (final key in lane.keys)
            CurveKey(
              rate.secondsAt(key.frame),
              key.v,
              interp: key.interp,
              inTangent: handle(key.inTangent),
              outTangent: handle(key.outTangent),
            ),
        ];
      }
    }
    return out;
  }

  @override
  Future<void> commit(String lane, List<CurveKey> keys) {
    if (_rotationLane != null) return _commitRotation(lane, keys);
    final rate = _rate;
    // Keys sit one to a frame, so of two that land together the later wins.
    final byFrame = <int, Map<String, Object?>>{};
    for (final key in keys) {
      final frame = rate.nearestFrame(key.t);
      byFrame[frame] = {
        'f': frame,
        'v': key.v,
        'i': _interpParam(key.interp),
        if (key.inTangent case final h?) 'tin': [rate.frameAt(h.dt), h.dv],
        if (key.outTangent case final h?) 'tout': [rate.frameAt(h.dt), h.dv],
      };
    }
    return controller.run('setAnimationKeys', {
      'clipId': editing.clipId!.toToken(),
      'track': trackIndex,
      'lane': lane,
      'keys': [
        for (final frame in byFrame.keys.toList()..sort()) byFrame[frame],
      ],
    });
  }

  /// Rebuilds the quaternion keys from the three euler lanes. Rotation keys
  /// share one time axis, so an edit to one axis resamples the other two at
  /// the union of key times rather than dropping them.
  Future<void> _commitRotation(String lane, List<CurveKey> keys) {
    final rate = _rate;
    final current = lanes();
    current[lane] = List.of(keys)..sort((a, b) => a.t.compareTo(b.t));
    final frames = <int>{
      for (final entry in current.values)
        for (final key in entry) rate.nearestFrame(key.t),
    }.toList()..sort();
    final interpAt = {
      for (final key in current[lane]!) rate.nearestFrame(key.t): key.interp,
    };
    return controller.run('setAnimationKeys', {
      'clipId': editing.clipId!.toToken(),
      'track': trackIndex,
      'lane': 'q',
      'keys': [
        for (final frame in frames)
          {
            'f': frame,
            'q': _quatParam(
              eulerXyzDegreesToQuaternion(
                Vector3(
                  _sampleLane(current['x']!, rate.secondsAt(frame)),
                  _sampleLane(current['y']!, rate.secondsAt(frame)),
                  _sampleLane(current['z']!, rate.secondsAt(frame)),
                ),
              ),
            ),
            'i': _interpParam(
              interpAt[frame] ?? AnimationKeyInterp.autoClamped,
            ),
          },
      ],
    });
  }
}

List<double> _quatParam(Quaternion q) => [q.x, q.y, q.z, q.w];

String _interpParam(AnimationKeyInterp interp) => switch (interp) {
  AnimationKeyInterp.autoClamped => 'auto',
  AnimationKeyInterp.linear => 'linear',
  AnimationKeyInterp.constant => 'constant',
  AnimationKeyInterp.bezier => 'bezier',
};

/// Shifts [next] by whole turns per axis to sit nearest [previous], so an
/// euler curve stays continuous across the +/-180 seam.
Vector3 _unwrap(Vector3 previous, Vector3 next) {
  double nearest(double from, double to) {
    var value = to;
    while (value - from > 180) {
      value -= 360;
    }
    while (from - value > 180) {
      value += 360;
    }
    return value;
  }

  return Vector3(
    nearest(previous.x, next.x),
    nearest(previous.y, next.y),
    nearest(previous.z, next.z),
  );
}

/// Linear sample of [keys] at [t], clamped at both ends.
double _sampleLane(List<CurveKey> keys, double t) {
  if (keys.isEmpty) return 0;
  if (t <= keys.first.t) return keys.first.v;
  if (t >= keys.last.t) return keys.last.v;
  for (var i = 0; i < keys.length - 1; i++) {
    final a = keys[i];
    final b = keys[i + 1];
    if (t < a.t || t > b.t) continue;
    final span = b.t - a.t;
    if (span <= 0) return b.v;
    return a.v + (b.v - a.v) * (t - a.t) / span;
  }
  return keys.last.v;
}

/// The graph editor over a [CurveGraphSource].
class AnimationCurveEditor extends StatefulWidget {
  const AnimationCurveEditor({
    super.key,
    required this.source,
    this.playhead,
    this.onScrub,
  });

  /// Where keys come from and go.
  final CurveGraphSource source;

  /// The playhead time to draw, or null for a source with no timeline.
  final double? playhead;

  /// Moves the playhead (the panel owns preview application). Null makes the
  /// playhead non-interactive.
  final void Function(double t)? onScrub;

  @override
  State<AnimationCurveEditor> createState() => _AnimationCurveEditorState();
}

class _AnimationCurveEditorState extends State<AnimationCurveEditor> {
  // View transform: world (t, v) to pixels.
  double _timeOffset = -0.25;
  double _pixelsPerSecond = 200;
  double _valueCenter = 0;
  double _pixelsPerUnit = 60;
  bool _framedOnce = false;

  final Set<String> _hiddenLanes = {};
  (String, int)? _selected; // (lane name, key index)
  _DragKind _drag = _DragKind.none;
  Map<String, List<_WorkingKey>>? _working; // set while a drag is in flight

  // The position of the raw pointer-down, hit-tested BEFORE the gesture
  // arena resolves. A pan is only recognized after slop, by which point the
  // pointer has moved off a key (hit radius 7, slop 18), so hit testing at
  // the gesture's start position could never grab anything.
  Offset? _pointerDown;
  Offset _lastFocal = Offset.zero;
  double _lastScale = 1;

  double _toX(double t) => (t - _timeOffset) * _pixelsPerSecond;
  double _toT(double x) => x / _pixelsPerSecond + _timeOffset;
  double _toY(double v, Size size) =>
      size.height / 2 - (v - _valueCenter) * _pixelsPerUnit;
  double _toV(double y, Size size) =>
      (size.height / 2 - y) / _pixelsPerUnit + _valueCenter;

  bool get _editable => widget.source.editable;

  /// The lanes to draw: committed keys, or the in-flight working copy.
  Map<String, List<_WorkingKey>> _lanes() {
    final inFlight = _working;
    if (inFlight != null) return inFlight;
    return {
      for (final entry in widget.source.lanes().entries)
        entry.key: [for (final key in entry.value) _WorkingKey.of(key)],
    };
  }

  void _frameAll(Size size) {
    final lanes = _lanes();
    var minT = double.infinity, maxT = -double.infinity;
    var minV = double.infinity, maxV = -double.infinity;
    for (final entry in lanes.entries) {
      if (_hiddenLanes.contains(entry.key)) continue;
      for (final key in entry.value) {
        minT = math.min(minT, key.t);
        maxT = math.max(maxT, key.t);
        minV = math.min(minV, key.v);
        maxV = math.max(maxV, key.v);
      }
    }
    if (!minT.isFinite) {
      _timeOffset = -0.25;
      _valueCenter = 0;
      return;
    }
    final spanT = math.max(maxT - minT, 0.25);
    final spanV = math.max(maxV - minV, 0.25);
    setState(() {
      _pixelsPerSecond = (size.width * 0.85) / spanT;
      _pixelsPerUnit = (size.height * 0.7) / spanV;
      _timeOffset = minT - spanT * 0.08;
      _valueCenter = (minV + maxV) / 2;
    });
  }

  // --- gesture handling ---------------------------------------------------

  static const double _hitRadius = 7;

  ((String, int), _DragKind)? _hitTest(Offset position, Size size) {
    final lanes = _lanes();
    // Selected key's tangent handles take priority.
    final selected = _selected;
    if (selected != null) {
      final keys = lanes[selected.$1];
      if (keys != null && selected.$2 < keys.length) {
        final key = keys[selected.$2];
        for (final (kind, tangent) in [
          (_DragKind.inHandle, key.inTangent ?? const CurveHandle(-0.2, 0)),
          (_DragKind.outHandle, key.outTangent ?? const CurveHandle(0.2, 0)),
        ]) {
          final handle = Offset(
            _toX(key.t + tangent.dt),
            _toY(key.v + tangent.dv, size),
          );
          if ((handle - position).distance <= _hitRadius) {
            return (selected, kind);
          }
        }
      }
    }
    for (final entry in lanes.entries) {
      if (_hiddenLanes.contains(entry.key)) continue;
      for (var i = 0; i < entry.value.length; i++) {
        final key = entry.value[i];
        final point = Offset(_toX(key.t), _toY(key.v, size));
        if ((point - position).distance <= _hitRadius) {
          return ((entry.key, i), _DragKind.key);
        }
      }
    }
    return null;
  }

  /// Selects whatever is under a plain click (no drag). Tangent handles only
  /// render for the selected key, so selection has to be reachable without a
  /// drag or handles are unreachable.
  void _tapSelect(Offset position, Size size) {
    final hit = _hitTest(position, size);
    setState(() => _selected = hit?.$1);
  }

  void _startDrag(Offset position, Size size) {
    final hit = _hitTest(position, size);
    if (hit != null && _editable) {
      setState(() {
        _selected = hit.$1;
        _drag = hit.$2;
        _working = {
          for (final entry in _lanes().entries)
            entry.key: [
              for (final key in entry.value)
                _WorkingKey(
                  key.t,
                  key.v,
                  key.interp,
                  key.inTangent,
                  key.outTangent,
                ),
            ],
        };
      });
      return;
    }
    if (position.dy <= 20) {
      _drag = _DragKind.playhead;
      widget.onScrub?.call(_toT(position.dx));
      return;
    }
    setState(() {
      _selected = hit?.$1;
      _drag = _DragKind.pan;
    });
  }

  /// Two-finger pinch: zooms both axes about the focal point and pans with
  /// it, so the graph under the fingers stays under the fingers.
  void _pinch(ScaleUpdateDetails details, Size size) {
    final focal = details.localFocalPoint;
    final step = _lastScale == 0 ? 1.0 : details.scale / _lastScale;
    _lastScale = details.scale;
    setState(() {
      final t = _toT(focal.dx);
      final v = _toV(focal.dy, size);
      _pixelsPerSecond = (_pixelsPerSecond * step).clamp(10.0, 4000.0);
      _pixelsPerUnit = (_pixelsPerUnit * step).clamp(2.0, 4000.0);
      // Re-anchor so (t, v) lands back under the focal point, then apply the
      // focal translation as a pan.
      final drift = focal - _lastFocal;
      _lastFocal = focal;
      _timeOffset = t - (focal.dx + drift.dx) / _pixelsPerSecond;
      _valueCenter =
          v + (size.height / 2 - focal.dy - drift.dy) / _pixelsPerUnit;
    });
  }

  void _updateDrag(Offset position, Offset delta, Size size) {
    switch (_drag) {
      case _DragKind.none:
        break;
      case _DragKind.playhead:
        widget.onScrub?.call(_toT(position.dx));
      case _DragKind.pan:
        setState(() {
          _timeOffset -= delta.dx / _pixelsPerSecond;
          _valueCenter += delta.dy / _pixelsPerUnit;
        });
      case _DragKind.key:
        final selected = _selected;
        final working = _working;
        if (selected == null || working == null) return;
        final keys = working[selected.$1];
        if (keys == null || selected.$2 >= keys.length) return;
        final key = keys[selected.$2];
        setState(() {
          key.t = math.max(0, _toT(position.dx));
          key.v = _toV(position.dy, size);
        });
      case _DragKind.inHandle || _DragKind.outHandle:
        final selected = _selected;
        final working = _working;
        if (selected == null || working == null) return;
        final keys = working[selected.$1];
        if (keys == null || selected.$2 >= keys.length) return;
        final key = keys[selected.$2];
        final dt = _toT(position.dx) - key.t;
        final dv = _toV(position.dy, size) - key.v;
        setState(() {
          key.interp = AnimationKeyInterp.bezier;
          if (_drag == _DragKind.inHandle) {
            key.inTangent = CurveHandle(math.min(dt, 0.0), dv);
            // Unbroken handles mirror by default (hold nothing to break).
            key.outTangent ??= CurveHandle(-math.min(dt, 0.0), -dv);
          } else {
            key.outTangent = CurveHandle(math.max(dt, 0.0), dv);
            key.inTangent ??= CurveHandle(-math.max(dt, 0.0), -dv);
          }
        });
    }
  }

  Future<void> _endDrag() async {
    final drag = _drag;
    _drag = _DragKind.none;
    final working = _working;
    if (working == null) return;
    _working = null;
    if (drag != _DragKind.key &&
        drag != _DragKind.inHandle &&
        drag != _DragKind.outHandle) {
      setState(() {});
      return;
    }
    final selected = _selected;
    if (selected == null) return;
    var keys = working[selected.$1] ?? [];
    final step = widget.source.gridStep;
    if (drag == _DragKind.key && step != null && step > 0) {
      final key = selected.$2 < keys.length ? keys[selected.$2] : null;
      if (key != null) key.t = (key.t / step).roundToDouble() * step;
    }
    keys = List.of(keys)..sort((a, b) => a.t.compareTo(b.t));
    await widget.source.commit(selected.$1, [
      for (final key in keys) key.toKey(),
    ]);
    if (mounted) setState(() {});
  }

  Future<void> _insertKeyAt(Offset position, Size size) async {
    if (!_editable) return;
    final lanes = _lanes();
    if (lanes.isEmpty) return;
    // Insert on the nearest visible lane's curve at the clicked time.
    final t = math.max(0.0, _toT(position.dx));
    String? bestLane;
    var bestDistance = double.infinity;
    for (final entry in lanes.entries) {
      if (_hiddenLanes.contains(entry.key) || entry.value.isEmpty) continue;
      final curve = _compileLane(entry.value);
      final distance = (_toY(curve.evaluate(t), size) - position.dy).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestLane = entry.key;
      }
    }
    if (bestLane == null || bestDistance > 24) return;
    final keys = List.of(lanes[bestLane]!)
      ..add(
        _WorkingKey(
          t,
          _compileLane(lanes[bestLane]!).evaluate(t),
          AnimationKeyInterp.autoClamped,
          null,
          null,
        ),
      )
      ..sort((a, b) => a.t.compareTo(b.t));
    await widget.source.commit(bestLane, [for (final key in keys) key.toKey()]);
  }

  Future<void> _keyContextMenu(Offset local, Offset global, Size size) async {
    final hit = _hitTest(local, size);
    if (hit == null || hit.$2 != _DragKind.key || !_editable) return;
    setState(() => _selected = hit.$1);
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        global.dx,
        global.dy,
        global.dx,
        global.dy,
      ),
      items: const [
        PopupMenuItem(value: 'auto', height: 30, child: Text('Auto tangents')),
        PopupMenuItem(value: 'linear', height: 30, child: Text('Linear')),
        PopupMenuItem(value: 'constant', height: 30, child: Text('Constant')),
        PopupMenuItem(value: 'bezier', height: 30, child: Text('Bezier')),
        PopupMenuDivider(),
        PopupMenuItem(value: 'delete', height: 30, child: Text('Delete key')),
      ],
    );
    if (choice == null || !mounted) return;
    final (laneName, index) = hit.$1;
    final keys = List.of(_lanes()[laneName] ?? const <_WorkingKey>[]);
    if (index >= keys.length) return;
    if (choice == 'delete') {
      keys.removeAt(index);
    } else {
      keys[index].interp = switch (choice) {
        'auto' => AnimationKeyInterp.autoClamped,
        'linear' => AnimationKeyInterp.linear,
        'constant' => AnimationKeyInterp.constant,
        _ => AnimationKeyInterp.bezier,
      };
      if (choice == 'auto') {
        keys[index].inTangent = null;
        keys[index].outTangent = null;
      }
    }
    await widget.source.commit(laneName, [for (final key in keys) key.toKey()]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (widget.source.unavailableReason case final reason?) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            reason,
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    final lanes = _lanes();
    final laneNames = lanes.keys.toList()
      ..sort((a, b) => _laneOrder.indexOf(a).compareTo(_laneOrder.indexOf(b)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 28,
          child: Row(
            children: [
              const SizedBox(width: 8),
              for (final lane in laneNames)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      lane.isEmpty ? 'value' : lane,
                      style: TextStyle(
                        fontSize: 11,
                        color: _laneColors[lane] ?? scheme.onSurface,
                      ),
                    ),
                    selected: !_hiddenLanes.contains(lane),
                    onSelected: (visible) => setState(() {
                      if (visible) {
                        _hiddenLanes.remove(lane);
                      } else {
                        _hiddenLanes.add(lane);
                      }
                    }),
                  ),
                ),
              const Spacer(),
              Builder(
                builder: (context) => IconButton(
                  tooltip: 'Frame all keys',
                  icon: const Icon(Icons.fit_screen, size: 16),
                  onPressed: () => _frameAll(
                    (context.findRenderObject()! as RenderBox).size,
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = Size(constraints.maxWidth, constraints.maxHeight);
              if (!_framedOnce) {
                _framedOnce = true;
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _frameAll(size),
                );
              }
              return Listener(
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent) {
                    setState(() {
                      final factor = math.pow(1.0015, -event.scrollDelta.dy);
                      final t = _toT(event.localPosition.dx);
                      _pixelsPerSecond = (_pixelsPerSecond * factor).clamp(
                        10.0,
                        4000.0,
                      );
                      _timeOffset =
                          t - event.localPosition.dx / _pixelsPerSecond;
                      _pixelsPerUnit = (_pixelsPerUnit * factor).clamp(
                        2.0,
                        4000.0,
                      );
                    });
                  }
                },
                onPointerDown: (event) => _pointerDown = event.localPosition,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => _tapSelect(d.localPosition, size),
                  // Scale subsumes pan (one pointer), so pinch-zoom and
                  // dragging can coexist in one recognizer.
                  onScaleStart: (d) {
                    _lastFocal = d.localFocalPoint;
                    _lastScale = 1;
                    if (d.pointerCount > 1) {
                      _drag = _DragKind.pan;
                      return;
                    }
                    _startDrag(_pointerDown ?? d.localFocalPoint, size);
                  },
                  onScaleUpdate: (d) {
                    if (d.pointerCount > 1) {
                      _pinch(d, size);
                      return;
                    }
                    final delta = d.localFocalPoint - _lastFocal;
                    _lastFocal = d.localFocalPoint;
                    _updateDrag(d.localFocalPoint, delta, size);
                  },
                  onScaleEnd: (_) => _endDrag(),
                  onDoubleTapDown: (d) => _insertKeyAt(d.localPosition, size),
                  onSecondaryTapDown: (d) =>
                      _keyContextMenu(d.localPosition, d.globalPosition, size),
                  child: ClipRect(
                    child: CustomPaint(
                      size: size,
                      painter: _CurvePainter(
                        scheme: scheme,
                        editor: this,
                        laneNames: laneNames,
                        playhead: widget.playhead,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

// Compiles working keys into an evaluable curve (auto tangents resolved),
// mirroring the engine's segment semantics for a faithful preview.
_CompiledLane _compileLane(List<_WorkingKey> keys) => _CompiledLane(keys);

class _CompiledLane {
  _CompiledLane(List<_WorkingKey> keys)
    : keys = List.of(keys)..sort((a, b) => a.t.compareTo(b.t));

  final List<_WorkingKey> keys;

  double evaluate(double t) {
    if (keys.isEmpty) return 0;
    if (keys.length == 1 || t <= keys.first.t) return keys.first.v;
    if (t >= keys.last.t) return keys.last.v;
    var i = 0;
    while (i + 1 < keys.length && keys[i + 1].t <= t) {
      i++;
    }
    final k0 = keys[i];
    final k1 = keys[i + 1];
    switch (k0.interp) {
      case AnimationKeyInterp.constant:
        return k0.v;
      case AnimationKeyInterp.linear:
        return k0.v + (k1.v - k0.v) * ((t - k0.t) / (k1.t - k0.t));
      case AnimationKeyInterp.autoClamped || AnimationKeyInterp.bezier:
        final seg = k1.t - k0.t;
        final out = k0.interp == AnimationKeyInterp.bezier
            ? (k0.outTangent ?? _autoTangent(i, out: true))
            : _autoTangent(i, out: true);
        final inT = k1.interp == AnimationKeyInterp.bezier
            ? (k1.inTangent ?? _autoTangent(i + 1, out: false))
            : _autoTangent(i + 1, out: false);
        final c1x = k0.t + out.dt.clamp(0.0, seg);
        final c1y = k0.v + out.dv;
        final c2x = k1.t + inT.dt.clamp(-seg, 0.0);
        final c2y = k1.v + inT.dv;
        final u = _solveX(t, k0.t, c1x, c2x, k1.t);
        return _bezier(u, k0.v, c1y, c2y, k1.v);
    }
  }

  // The overshoot-clamped monotone auto tangent, matching the engine.
  CurveHandle _autoTangent(int index, {required bool out}) {
    final n = keys.length;
    final prevDt = index > 0 ? keys[index].t - keys[index - 1].t : 0.0;
    final nextDt = index < n - 1 ? keys[index + 1].t - keys[index].t : 0.0;
    final d0 = prevDt > 0 ? (keys[index].v - keys[index - 1].v) / prevDt : 0.0;
    final d1 = nextDt > 0 ? (keys[index + 1].v - keys[index].v) / nextDt : 0.0;
    double m;
    if (index == 0) {
      m = d1;
    } else if (index == n - 1) {
      m = d0;
    } else if (d0 * d1 <= 0) {
      m = 0;
    } else {
      m = (d0 + d1) / 2;
      final double limit = 3 * math.min(d0.abs(), d1.abs());
      if (m.abs() > limit) m = m.isNegative ? -limit : limit;
    }
    return out
        ? CurveHandle(nextDt / 3, m * nextDt / 3)
        : CurveHandle(-prevDt / 3, -m * prevDt / 3);
  }

  static double _bezier(double u, double a, double b, double c, double d) {
    final w = 1 - u;
    return w * w * w * a +
        3 * w * w * u * b +
        3 * w * u * u * c +
        u * u * u * d;
  }

  static double _solveX(double x, double p0, double p1, double p2, double p3) {
    var lo = 0.0, hi = 1.0, u = 0.5;
    for (var i = 0; i < 24; i++) {
      u = (lo + hi) / 2;
      if (_bezier(u, p0, p1, p2, p3) < x) {
        lo = u;
      } else {
        hi = u;
      }
    }
    return u;
  }
}

class _CurvePainter extends CustomPainter {
  _CurvePainter({
    required this.scheme,
    required this.editor,
    required this.laneNames,
    required this.playhead,
  });

  final ColorScheme scheme;
  final _AnimationCurveEditorState editor;
  final List<String> laneNames;
  final double? playhead;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = scheme.surfaceContainerLow,
    );
    _paintGrid(canvas, size);
    final lanes = editor._lanes();
    for (final laneName in laneNames) {
      if (editor._hiddenLanes.contains(laneName)) continue;
      final keys = lanes[laneName];
      if (keys == null || keys.isEmpty) continue;
      _paintLane(canvas, size, laneName, keys);
    }
    // Playhead.
    final time = playhead;
    if (time == null) return;
    final x = editor._toX(time);
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = scheme.primary
        ..strokeWidth = 1.5,
    );
  }

  void _paintGrid(Canvas canvas, Size size) {
    final minor = Paint()
      ..color = scheme.outlineVariant.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    final label = TextStyle(color: scheme.onSurfaceVariant, fontSize: 10);
    // Time grid at a readable power-of-two-ish step.
    final tStep = _niceStep(80 / editor._pixelsPerSecond);
    final t0 = (editor._toT(0) / tStep).floorToDouble() * tStep;
    for (var t = t0; editor._toX(t) < size.width; t += tStep) {
      final x = editor._toX(t);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), minor);
      _text(canvas, Offset(x + 3, 2), _short(t), label);
    }
    final vStep = _niceStep(48 / editor._pixelsPerUnit);
    final vTop = editor._toV(0, size);
    final v0 = (editor._toV(size.height, size) / vStep).floorToDouble() * vStep;
    for (var v = v0; v <= vTop; v += vStep) {
      final y = editor._toY(v, size);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), minor);
      _text(canvas, Offset(4, y - 13), _short(v), label);
    }
    // The zero-value axis, slightly stronger.
    final zeroY = editor._toY(0, size);
    canvas.drawLine(
      Offset(0, zeroY),
      Offset(size.width, zeroY),
      Paint()
        ..color = scheme.outline.withValues(alpha: 0.5)
        ..strokeWidth = 1,
    );
  }

  void _paintLane(
    Canvas canvas,
    Size size,
    String laneName,
    List<_WorkingKey> keys,
  ) {
    final color = _laneColors[laneName] ?? scheme.onSurface;
    final curve = _compileLane(keys);
    final path = Path();
    var first = true;
    for (var x = 0.0; x <= size.width; x += 2) {
      final y = editor._toY(curve.evaluate(editor._toT(x)), size);
      if (first) {
        path.moveTo(x, y);
        first = false;
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    final sorted = curve.keys;
    for (var i = 0; i < sorted.length; i++) {
      final key = sorted[i];
      final point = Offset(editor._toX(key.t), editor._toY(key.v, size));
      final selected =
          editor._selected != null &&
          editor._selected!.$1 == laneName &&
          editor._selected!.$2 == i;
      if (selected) {
        // Tangent handles for the selected key.
        final inTangent = key.interp == AnimationKeyInterp.bezier
            ? (key.inTangent ?? curve._autoTangent(i, out: false))
            : curve._autoTangent(i, out: false);
        final outTangent = key.interp == AnimationKeyInterp.bezier
            ? (key.outTangent ?? curve._autoTangent(i, out: true))
            : curve._autoTangent(i, out: true);
        final handlePaint = Paint()
          ..color = scheme.onSurfaceVariant
          ..strokeWidth = 1;
        for (final tangent in [inTangent, outTangent]) {
          final handle = Offset(
            editor._toX(key.t + tangent.dt),
            editor._toY(key.v + tangent.dv, size),
          );
          canvas.drawLine(point, handle, handlePaint);
          canvas.drawCircle(handle, 3.5, Paint()..color = scheme.tertiary);
        }
      }
      canvas.drawRect(
        Rect.fromCenter(center: point, width: 7, height: 7),
        Paint()..color = selected ? scheme.primary : color,
      );
    }
  }

  void _text(Canvas canvas, Offset at, String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, at);
  }

  static double _niceStep(double raw) {
    final power = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final scaled = raw / power;
    return power *
        (scaled <= 1
            ? 1
            : scaled <= 2
            ? 2
            : scaled <= 5
            ? 5
            : 10);
  }

  static String _short(double value) => value == value.roundToDouble()
      ? value.round().toString()
      : value.toStringAsFixed(2);

  @override
  bool shouldRepaint(_CurvePainter old) => true;
}
