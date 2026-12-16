// How the recent frames split their time between the UI and raster threads,
// which decides whether moving work from raster to UI pays.

import 'dart:ui' as ui;

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

/// A running average of frame build and raster times, and the factor a cost
/// paid in UI time to save raster time should be scaled by: their ratio,
/// from a quarter (raster bound, so spend UI) to four (UI bound, so spare
/// it).
@internal
final class FrameBalance {
  /// Weight of the newest frame in the averages.
  static const double smoothing = 0.2;

  double _build = 0, _raster = 0;
  bool _listening = false;

  /// The factor, 1 until frames have been timed.
  double get bias {
    if (_build <= 0 || _raster <= 0) return 1;
    return (_build / _raster).clamp(0.25, 4.0);
  }

  /// Folds in a frame that spent [build] microseconds building and [raster]
  /// rasterizing.
  void add(int build, int raster) {
    if (_build == 0 && _raster == 0) {
      _build = build.toDouble();
      _raster = raster.toDouble();
      return;
    }
    _build += (build - _build) * smoothing;
    _raster += (raster - _raster) * smoothing;
  }

  /// Starts following the app's frame timings, once a binding exists.
  void listen() {
    if (_listening) return;
    final SchedulerBinding binding;
    try {
      binding = SchedulerBinding.instance;
    } catch (_) {
      return;
    }
    _listening = true;
    binding.addTimingsCallback(_onTimings);
  }

  void _onTimings(List<ui.FrameTiming> timings) {
    for (final t in timings) {
      add(t.buildDuration.inMicroseconds, t.rasterDuration.inMicroseconds);
    }
  }
}
