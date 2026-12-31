// Point cloud rendering demo.

import 'dart:math' as math;

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/frame_transients.dart'
    show rendererSubmissions;
import 'package:vector_math/vector_math.dart' as vm;

import 'points_bench.dart';

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

/// A scanned landscape as a point cloud, a few hundred thousand points to
/// ten million, drawn under a point budget with eye-dome lighting for depth.
///
/// The cloud is generated, so the example needs no asset. Points are sorted
/// into chunks at load, the view draws an even sample of each chunk sized to
/// the screen area it covers, and a tap picks the point under the cursor.
///
/// A measured run reads its settings from the environment: `POINTS_COUNT`
/// and `POINTS_BUDGET` size the cloud and its budget, `POINTS_BENCH=1` logs
/// load and frame times, `POINTS_CAPTURE=<name>` writes a picture of the
/// view to the temporary directory, and `POINTS_PICK=1` picks across the view and logs what it hit.
class ExamplePoints extends StatefulWidget {
  const ExamplePoints({super.key});

  @override
  ExamplePointsState createState() => ExamplePointsState();
}

final int _initialCount =
    int.tryParse(pointsSetting('POINTS_COUNT') ?? '') ?? 2000000;
final bool _bench = pointsSetting('POINTS_BENCH') == '1';
final int _benchBudget =
    int.tryParse(pointsSetting('POINTS_BUDGET') ?? '') ?? 2000000;
final String? _capturePath = pointsSetting('POINTS_CAPTURE');
final bool _benchPick = pointsSetting('POINTS_PICK') == '1';

/// The terrain height at a point of the plane, a few octaves of ridged sine
/// noise with a crater in the middle.
double _height(double x, double z) {
  var h = 0.0;
  var amplitude = 1.6;
  var frequency = 0.11;
  for (var octave = 0; octave < 6; octave++) {
    final a = math.sin(x * frequency + octave * 1.7 + z * frequency * 0.31);
    final b = math.cos(
      z * frequency * 1.13 - octave * 0.9 + x * frequency * 0.4,
    );
    h += amplitude * (1.0 - (a * b).abs());
    amplitude *= 0.5;
    frequency *= 2.03;
  }
  final r = math.sqrt(x * x + z * z);
  return h - 2.4 * math.exp(-r * r / 36.0);
}

/// Generates [count] points of a scanned landscape, `x, y, z` and `r, g, b`.
({Float32List positions, Uint8List colors}) _generateScan(int count) {
  final positions = Float32List(count * 3);
  final colors = Uint8List(count * 3);
  final random = math.Random(7);
  const half = 24.0;
  for (var i = 0; i < count; i++) {
    final x = (random.nextDouble() * 2 - 1) * half;
    final z = (random.nextDouble() * 2 - 1) * half;
    // A little scanner noise along the height.
    final y = _height(x, z) + (random.nextDouble() - 0.5) * 0.012;
    final o = i * 3;
    positions[o] = x;
    positions[o + 1] = y;
    positions[o + 2] = z;

    // Slope from two nearby samples picks rock over grass.
    final slope =
        ((_height(x + 0.05, z) - y).abs() + (_height(x, z + 0.05) - y).abs()) *
        20.0;
    final t = ((y + 1.2) / 4.6).clamp(0.0, 1.0);
    var r = 0.20 + 0.50 * t;
    var g = 0.34 + 0.30 * t;
    var b = 0.16 + 0.42 * t * t;
    if (y < -0.2) {
      // The crater floor.
      r = 0.18;
      g = 0.30;
      b = 0.42;
    }
    final rock = (slope - 1.1).clamp(0.0, 1.0);
    r = r + (0.46 - r) * rock;
    g = g + (0.42 - g) * rock;
    b = b + (0.38 - b) * rock;
    if (t > 0.86) {
      // Snow on the peaks.
      final snow = ((t - 0.86) / 0.1).clamp(0.0, 1.0);
      r = r + (0.95 - r) * snow;
      g = g + (0.96 - g) * snow;
      b = b + (0.98 - b) * snow;
    }
    final grain = 0.92 + random.nextDouble() * 0.16;
    colors[o] = (r * grain * 255).clamp(0, 255).toInt();
    colors[o + 1] = (g * grain * 255).clamp(0, 255).toInt();
    colors[o + 2] = (b * grain * 255).clamp(0, 255).toInt();
  }
  return (positions: positions, colors: colors);
}

class ExamplePointsState extends State<ExamplePoints> {
  Scene scene = Scene();
  PointsComponent? _points;
  Node? _node;
  final EyeDomeLighting _eyeDome = EyeDomeLighting();

  int _count = _initialCount;
  bool _loading = true;
  double _loadSeconds = 0;

  double _size = double.tryParse(pointsSetting('POINTS_SIZE') ?? '') ?? 2.0;
  bool _worldUnits = pointsSetting('POINTS_WORLD') == '1';
  bool _round = pointsSetting('POINTS_SQUARE') != '1';
  bool _orbit = true;
  bool _eyeDomeOn = pointsSetting('POINTS_EDL') != '0';
  int _budget = _benchBudget;

  // The measured run: how long the GPU takes to finish each frame's work,
  // from the frame's last submission to its completion.
  final GlobalKey _captureKey = GlobalKey();
  final List<double> _gpuMillis = <double>[];
  final List<double> _frameIntervals = <double>[];
  final Stopwatch _clock = Stopwatch()..start();
  int _awaitedSubmission = -1;
  double _awaitedSince = 0;
  double _lastFrameAt = 0;
  bool _benchDone = false;

  String _picked = 'Tap a point to pick it';
  Node? _pickMarker;

  final ValueNotifier<String> _status = ValueNotifier<String>('');
  final List<FrameTiming> _timings = <FrameTiming>[];
  double _elapsedSeconds = 0;
  int _benchReports = 0;
  PerspectiveCamera _camera = PerspectiveCamera();
  Size _viewSize = Size.zero;

  @override
  void initState() {
    super.initState();
    // Sprites have hard edges that post-process anti-aliasing smooths at no
    // cost per point.
    exampleSettings.antiAliasingMode = AntiAliasingMode.fxaa;
    scene.skybox = Skybox(
      GradientSkySource(
        zenithColor: vm.Vector3(0.02, 0.03, 0.06),
        horizonColor: vm.Vector3(0.10, 0.12, 0.16),
        groundColor: vm.Vector3(0.02, 0.02, 0.03),
        sunColor: vm.Vector3(0.2, 0.2, 0.2),
      ),
    );
    scene.postProcess.customEffects.add(_eyeDome);
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    if (_bench) {
      rendererSubmissions.addCompletionListener(_onGpuCompleted);
      SchedulerBinding.instance.addPersistentFrameCallback(_onFrameEnd);
    }
    _load(_count);
  }

  void _onFrameEnd(Duration _) {
    // After this frame's layout and paint, which is where the scene renders.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final now = _clock.elapsedMicroseconds / 1000.0;
      if (_lastFrameAt > 0) _frameIntervals.add(now - _lastFrameAt);
      _lastFrameAt = now;
      if (_awaitedSubmission >= 0) return;
      _awaitedSubmission = rendererSubmissions.latestSubmission;
      _awaitedSince = now;
    });
  }

  void _onGpuCompleted() {
    if (_awaitedSubmission < 0 ||
        rendererSubmissions.completedThrough < _awaitedSubmission) {
      return;
    }
    _gpuMillis.add(_clock.elapsedMicroseconds / 1000.0 - _awaitedSince);
    _awaitedSubmission = -1;
  }

  @override
  void dispose() {
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    if (_bench) rendererSubmissions.removeCompletionListener(_onGpuCompleted);
    _status.dispose();
    super.dispose();
  }

  Future<void> _load(int count) async {
    setState(() {
      _loading = true;
      _count = count;
    });
    final watch = Stopwatch()..start();
    final scan = await compute(_generateScan, count);
    final generated = watch.elapsedMilliseconds;
    final cloud = await PointCloud.organize(
      positions: scan.positions,
      colors: scan.colors,
    );
    final organized = watch.elapsedMilliseconds - generated;
    if (!mounted) return;

    final old = _node;
    if (old != null) scene.remove(old);
    final points = PointsComponent(cloud);
    _points = points;
    _node = Node()..addComponent(points);
    scene.add(_node!);
    _applyKnobs();
    setState(() {
      _loading = false;
      _loadSeconds = watch.elapsedMilliseconds / 1000.0;
    });
    if (_bench) {
      debugPrint(
        'POINTS load count=$count generate_ms=$generated '
        'organize_ms=$organized chunks=${cloud.chunks.length} '
        'cpu_mb=${(count * 16 / 1048576).toStringAsFixed(0)} '
        'gpu_mb=${(count * 16 / 1048576).toStringAsFixed(0)}',
      );
    }
  }

  void _applyKnobs() {
    final points = _points;
    if (points == null) return;
    points
      ..size = _worldUnits ? _size * 0.02 : _size
      ..sizeUnit = _worldUnits ? PointSizeUnit.world : PointSizeUnit.pixels
      ..pointBudget = _budget;
    points.material.shape = _round ? PointShape.circle : PointShape.square;
    _eyeDome.enabled = _eyeDomeOn;
  }

  void _onTimings(List<FrameTiming> timings) {
    _timings.addAll(timings);
    if (_timings.length < 120) return;
    final build =
        _timings.map((t) => t.buildDuration.inMicroseconds / 1000.0).toList()
          ..sort();
    final raster =
        _timings.map((t) => t.rasterDuration.inMicroseconds / 1000.0).toList()
          ..sort();
    final total =
        _timings.map((t) => t.totalSpan.inMicroseconds / 1000.0).toList()
          ..sort();
    double median(List<double> v) => v[v.length ~/ 2];
    double p95(List<double> v) => v[(v.length * 0.95).floor()];
    final stats = _points?.stats;
    final line =
        '${(stats?.drawnPoints ?? 0) ~/ 1000}k of ${_count ~/ 1000}k points, '
        '${stats?.drawnChunks ?? 0} chunks, '
        'frame ${median(total).toStringAsFixed(1)} ms';
    _status.value = line;
    if (_bench && (_points?.isFullyUploaded ?? false) && !_benchDone) {
      _benchReports++;
      final gpu = [..._gpuMillis]..sort();
      final intervals = [..._frameIntervals]..sort();
      debugPrint(
        'POINTS frame count=$_count budget=$_budget '
        'drawn=${stats?.drawnPoints} chunks=${stats?.drawnChunks} '
        'build_ms=${median(build).toStringAsFixed(2)} '
        'raster_ms=${median(raster).toStringAsFixed(2)} '
        'total_ms=${median(total).toStringAsFixed(2)} '
        'gpu_ms=${gpu.isEmpty ? 'none' : median(gpu).toStringAsFixed(2)} '
        'gpu_p95_ms=${gpu.isEmpty ? 'none' : p95(gpu).toStringAsFixed(2)} '
        'interval_ms='
        '${intervals.isEmpty ? 'none' : median(intervals).toStringAsFixed(2)} '
        'lifecycle=${WidgetsBinding.instance.lifecycleState?.name} '
        'view=${_viewSize.width.toInt()}x${_viewSize.height.toInt()} '
        'dpr=${View.of(context).devicePixelRatio}',
      );
      if (_benchReports == 3) _finishBench();
    }
    _gpuMillis.clear();
    _frameIntervals.clear();
    _timings.clear();
  }

  // Captures the view and picks across it, then ends the run.
  Future<void> _finishBench() async {
    _benchDone = true;
    final path = _capturePath;
    if (path != null) {
      final boundary =
          _captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final written = writePointsCapture(path, png!.buffer.asUint8List());
      debugPrint('POINTS capture $written ${image.width}x${image.height}');
    }
    if (_benchPick) {
      final size = Size2D(_viewSize.width, _viewSize.height);
      for (final (fx, fy) in const [
        (0.5, 0.5),
        (0.3, 0.6),
        (0.7, 0.55),
        (0.5, 0.05),
        (0.02, 0.02),
      ]) {
        final at = vm.Vector2(size.width * fx, size.height * fy);
        final watch = Stopwatch()..start();
        final hit = await scene.pick(_camera, at, size, radius: 3);
        final p = hit?.worldPosition;
        // A point's own center, projected back, should land on the pixel
        // that was picked.
        final back = p == null ? null : _camera.worldToScreen(p, size);
        debugPrint(
          'POINTS pick at=(${at.x.toInt()},${at.y.toInt()}) '
          'hit=${hit != null} element=${hit?.elementIndex} '
          'node=${hit?.node != null} '
          'reprojected=${back == null ? 'none' : '(${back.x.toStringAsFixed(1)},'
                    '${back.y.toStringAsFixed(1)})'} '
          'ms=${watch.elapsedMicroseconds / 1000.0}',
        );
      }
    }
    if (pointsSetting('POINTS_QUIT') == '1') quitPointsBench();
  }

  Future<void> _pick(Offset position) async {
    final hit = await scene.pick(
      _camera,
      vm.Vector2(position.dx, position.dy),
      Size2D(_viewSize.width, _viewSize.height),
      radius: 4,
    );
    if (!mounted) return;
    final marker = _pickMarker;
    if (hit == null) {
      marker?.visible = false;
      setState(() => _picked = 'Nothing under the cursor');
      return;
    }
    final p = hit.worldPosition;
    if (p != null) {
      final node = marker ?? _makeMarker();
      node
        ..visible = true
        ..localTransform = vm.Matrix4.translation(p);
    }
    setState(() {
      _picked = p == null
          ? 'Point ${hit.elementIndex}'
          : 'Point ${hit.elementIndex} at '
                '(${p.x.toStringAsFixed(2)}, ${p.y.toStringAsFixed(2)}, '
                '${p.z.toStringAsFixed(2)})';
    });
  }

  Node _makeMarker() {
    final node = Node(
      mesh: Mesh(
        SphereGeometry(radius: 0.08),
        UnlitMaterial()..baseColorFactor = vm.Vector4(1.0, 0.25, 0.1, 1.0),
      ),
    );
    scene.add(node);
    return _pickMarker = node;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, constraints) {
              _viewSize = constraints.biggest;
              return GestureDetector(
                onTapUp: (details) => _pick(details.localPosition),
                child: RepaintBoundary(
                  key: _captureKey,
                  child: SceneView(
                    scene,
                    cameraBuilder: (elapsed) {
                      _elapsedSeconds = _orbit
                          ? elapsed.inMicroseconds / 1e6
                          : _elapsedSeconds;
                      final t = _elapsedSeconds * 0.15;
                      return _camera = PerspectiveCamera(
                        position: vm.Vector3(
                          math.sin(t) * 30.0,
                          13.0 + math.sin(t * 0.7) * 5.0,
                          math.cos(t) * 30.0,
                        ),
                        target: vm.Vector3(0, 0.5, 0),
                      );
                    },
                    onTick: (elapsed, deltaSeconds) =>
                        exampleSettings.applyTo(scene),
                  ),
                ),
              );
            },
          ),
        ),
        if (_loading)
          const Positioned.fill(
            child: IgnorePointer(
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
        ExampleOverlay.bottomLeftPanel(child: _panel()),
      ],
    );
  }

  Widget _panel() {
    const label = TextStyle(color: Colors.white70, fontSize: 12);
    return ExamplePanelCard(
      icon: Icons.grain,
      title: 'Point cloud controls',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<int>(
            expandedInsets: EdgeInsets.zero,
            style: SegmentedButton.styleFrom(
              foregroundColor: Colors.white70,
              backgroundColor: Colors.black26,
              selectedForegroundColor: Colors.white,
              selectedBackgroundColor: Colors.white24,
              side: const BorderSide(color: Colors.white24),
            ),
            segments: const [
              ButtonSegment(value: 500000, label: Text('500k')),
              ButtonSegment(value: 2000000, label: Text('2M')),
              ButtonSegment(value: 10000000, label: Text('10M')),
            ],
            emptySelectionAllowed: true,
            selected: {
              if (const [500000, 2000000, 10000000].contains(_count)) _count,
            },
            onSelectionChanged: _loading
                ? null
                : (s) {
                    if (s.isNotEmpty) _load(s.first);
                  },
          ),
          const SizedBox(height: 6),
          ValueListenableBuilder<String>(
            valueListenable: _status,
            builder: (context, status, _) => Text(
              _loading
                  ? 'Building the cloud'
                  : '$status\nBuilt in ${_loadSeconds.toStringAsFixed(1)} s',
              style: label,
            ),
          ),
          const SizedBox(height: 4),
          Text(_picked, style: label),
          _slider(
            _worldUnits ? 'Size (cm)' : 'Size (px)',
            _size,
            1.0,
            12.0,
            (v) => setState(() {
              _size = v;
              _applyKnobs();
            }),
          ),
          _slider(
            'Budget (M)',
            _budget / 1e6,
            0.1,
            10.0,
            (v) => setState(() {
              _budget = (v * 1e6).round();
              _applyKnobs();
            }),
          ),
          _toggle('World units', _worldUnits, (v) {
            _worldUnits = v;
          }),
          _toggle('Round points', _round, (v) {
            _round = v;
          }),
          _toggle('Eye-dome lighting', _eyeDomeOn, (v) {
            _eyeDomeOn = v;
          }),
          _toggle('Orbit', _orbit, (v) {
            _orbit = v;
          }),
        ],
      ),
    );
  }

  Widget _toggle(String label, bool value, ValueChanged<bool> apply) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
      ),
      Switch(
        value: value,
        onChanged: (v) => setState(() {
          apply(v);
          _applyKnobs();
        }),
      ),
    ],
  );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 78,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
        SizedBox(
          width: 160,
          child: Slider(value: value, min: min, max: max, onChanged: onChanged),
        ),
        SizedBox(
          width: 34,
          child: Text(
            value.toStringAsFixed(1),
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
      ],
    );
  }
}
