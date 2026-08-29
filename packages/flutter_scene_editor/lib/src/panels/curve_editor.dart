/// The animation graph (curve) editor: per-lane bezier curves for one
/// track, with pan/zoom, fit framing, key and tangent-handle editing, and
/// per-key interpolation modes. Every gesture commits one undoable
/// `setAnimationKeys` on release; while dragging, the preview is local.
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:scene/scene.dart' hide NodeChange;

import '../controller/editor_controller.dart';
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

/// A mutable working copy of one scalar lane's keys during editing.
class _WorkingKey {
  _WorkingKey(this.t, this.v, this.interp, this.inTangent, this.outTangent);

  _WorkingKey.of(ScalarKey key)
    : this(key.t, key.v, key.interp, key.inTangent, key.outTangent);

  double t;
  double v;
  AnimationKeyInterp interp;
  KeyTangent? inTangent;
  KeyTangent? outTangent;

  ScalarKey toKey() => ScalarKey(
    t,
    v,
    interp: interp,
    inTangent: inTangent,
    outTangent: outTangent,
  );

  Map<String, Object?> toParam() => {
    't': t,
    'v': v,
    'i': switch (interp) {
      AnimationKeyInterp.autoClamped => 'auto',
      AnimationKeyInterp.linear => 'linear',
      AnimationKeyInterp.constant => 'constant',
      AnimationKeyInterp.bezier => 'bezier',
    },
    if (inTangent != null) 'tin': [inTangent!.dt, inTangent!.dv],
    if (outTangent != null) 'tout': [outTangent!.dt, outTangent!.dv],
  };
}

enum _DragKind { none, pan, key, inHandle, outHandle, playhead }

/// The graph editor over the active clip's selected track.
class AnimationCurveEditor extends StatefulWidget {
  const AnimationCurveEditor({
    super.key,
    required this.controller,
    required this.editing,
    required this.trackIndex,
    required this.snapFps,
    required this.onScrub,
  });

  final EditorController controller;
  final AnimationEditingState editing;
  final int trackIndex;
  final int snapFps;

  /// Moves the playhead (the panel owns preview application).
  final void Function(double t) onScrub;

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

  double _toX(double t) => (t - _timeOffset) * _pixelsPerSecond;
  double _toT(double x) => x / _pixelsPerSecond + _timeOffset;
  double _toY(double v, Size size) =>
      size.height / 2 - (v - _valueCenter) * _pixelsPerUnit;
  double _toV(double y, Size size) =>
      (size.height / 2 - y) / _pixelsPerUnit + _valueCenter;

  AnimationClipResource? get _clip {
    final id = widget.editing.clipId;
    final resource = id == null
        ? null
        : widget.controller.displayDocument.resources[id];
    return resource is AnimationClipResource ? resource : null;
  }

  AnimationTrackSpec? get _track {
    final clip = _clip;
    if (clip == null ||
        widget.trackIndex < 0 ||
        widget.trackIndex >= clip.tracks.length) {
      return null;
    }
    return clip.tracks[widget.trackIndex];
  }

  bool get _editable {
    final id = widget.editing.clipId;
    return id != null &&
        widget.controller.document.resources[id] is AnimationClipResource &&
        !(_track?.locked ?? true);
  }

  /// The lanes to draw: committed keys, or the in-flight working copy.
  Map<String, List<_WorkingKey>> _lanes() {
    final inFlight = _working;
    if (inFlight != null) return inFlight;
    final track = _track;
    final out = <String, List<_WorkingKey>>{};
    if (track?.data case KeyframedTrackData(:final lanes)) {
      for (final lane in lanes) {
        if (lane is ScalarCurveLane) {
          out[lane.lane] = [for (final key in lane.keys) _WorkingKey.of(key)];
        }
      }
    }
    return out;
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
          (_DragKind.inHandle, key.inTangent ?? const KeyTangent(-0.2, 0)),
          (_DragKind.outHandle, key.outTangent ?? const KeyTangent(0.2, 0)),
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
      widget.onScrub(_toT(position.dx));
      return;
    }
    setState(() {
      _selected = hit?.$1;
      _drag = _DragKind.pan;
    });
  }

  void _updateDrag(Offset position, Offset delta, Size size) {
    switch (_drag) {
      case _DragKind.none:
        break;
      case _DragKind.playhead:
        widget.onScrub(_toT(position.dx));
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
            key.inTangent = KeyTangent(math.min(dt, 0.0), dv);
            // Unbroken handles mirror by default (hold nothing to break).
            key.outTangent ??= KeyTangent(-math.min(dt, 0.0), -dv);
          } else {
            key.outTangent = KeyTangent(math.max(dt, 0.0), dv);
            key.inTangent ??= KeyTangent(-math.max(dt, 0.0), -dv);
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
    if (drag == _DragKind.key && widget.snapFps > 0) {
      final key = selected.$2 < keys.length ? keys[selected.$2] : null;
      if (key != null) {
        key.t = (key.t * widget.snapFps).roundToDouble() / widget.snapFps;
      }
    }
    keys = List.of(keys)..sort((a, b) => a.t.compareTo(b.t));
    await widget.controller.run('setAnimationKeys', {
      'clipId': widget.editing.clipId!.toToken(),
      'track': widget.trackIndex,
      'lane': selected.$1,
      'keys': [for (final key in keys) key.toParam()],
    });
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
    await widget.controller.run('setAnimationKeys', {
      'clipId': widget.editing.clipId!.toToken(),
      'track': widget.trackIndex,
      'lane': bestLane,
      'keys': [for (final key in keys) key.toParam()],
    });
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
    await widget.controller.run('setAnimationKeys', {
      'clipId': widget.editing.clipId!.toToken(),
      'track': widget.trackIndex,
      'lane': laneName,
      'keys': [for (final key in keys) key.toParam()],
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final track = _track;
    if (track == null) {
      return Center(
        child: Text(
          'Select a track to edit its curves.',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    if (track.data is! KeyframedTrackData) {
      return Center(
        child: Text(
          'Sampled tracks are not curve-editable; convert to keyframed '
          'first.',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    final lanes = _lanes();
    final hasScalarLanes = lanes.isNotEmpty;
    if (!hasScalarLanes) {
      return Center(
        child: Text(
          'This track has no scalar lanes (rotation and discrete lanes '
          'edit in the dopesheet).',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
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
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (d) => _startDrag(d.localPosition, size),
                  onPanUpdate: (d) =>
                      _updateDrag(d.localPosition, d.delta, size),
                  onPanEnd: (_) => _endDrag(),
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
                        playhead: widget.editing.playhead,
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
  KeyTangent _autoTangent(int index, {required bool out}) {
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
        ? KeyTangent(nextDt / 3, m * nextDt / 3)
        : KeyTangent(-prevDt / 3, -m * prevDt / 3);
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
  final double playhead;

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
    final x = editor._toX(playhead);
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
