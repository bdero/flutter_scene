// Gaussian splat rendering demo.

import 'dart:math' as math;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_action_hint.dart';
import 'example_bench.dart';
import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';
import 'quake_camera.dart';

/// Gaussian splat rendering with two real captures, an isolated-object macro
/// capture (Strawberry by danylyon, CC BY 4.0) and a room-scale one (a
/// Chinese classroom by hite404, CC BY 4.0), both fetched by
/// `tool/fetch_splat_asset.sh`. A PBR sphere sits inside each scene proving
/// splats and forward-rendered geometry occlude each other, an animated
/// crop box demonstrates GPU-side cropping, and a Quake-style free camera
/// (bottom center) explores the room from inside.
///
/// A capture that `tool/convert_splat_formats.py` has rewritten opens in each
/// format the engine reads, loading in two passes so a coarse form shows
/// first. A tap picks the splat under the cursor, and the panel thins the set
/// by a splat limit or by its size on screen.
///
/// A measured run (`SPLATS_BENCH=1` in the environment) opens every format in
/// turn and logs its load time, memory and a pick.
class ExampleSplats extends StatefulWidget {
  const ExampleSplats({super.key});

  @override
  ExampleSplatsState createState() => ExampleSplatsState();
}

/// One selectable capture, where to load it from and how to frame it.
class _SourceConfig {
  const _SourceConfig({
    required this.label,
    required this.asset,
    required this.scale,
    required this.lift,
    required this.orbitRadius,
    required this.orbitHeight,
    required this.targetHeight,
  });

  final String label;
  final String asset;

  /// Uniform scale applied to the capture (captures come at their trained
  /// size; the strawberry is a few centimeters across).
  final double scale;

  /// World-space height the capture's center is lifted to.
  final double lift;

  final double orbitRadius;
  final double orbitHeight;
  final double targetHeight;
}

/// A file format a capture may be present in, by the suffix that replaces
/// `.splat` in its asset path.
const List<({String label, String suffix})> _formats = [
  (label: '.splat', suffix: '.splat'),
  (label: 'SPZ', suffix: '.spz'),
  (label: 'PLY', suffix: '.compressed.ply'),
  (label: 'SOG', suffix: '.sog'),
  (label: 'glTF', suffix: '_splats.glb'),
];

final bool _bench = benchSetting('SPLATS_BENCH') == '1';

const List<_SourceConfig> _sourceConfigs = [
  _SourceConfig(
    label: 'Strawberry',
    asset: 'assets_src/strawberry.splat',
    scale: 4.0,
    lift: 1.0,
    orbitRadius: 14.0,
    orbitHeight: 4.0,
    targetHeight: 0.5,
  ),
  _SourceConfig(
    label: 'Classroom',
    asset: 'assets_src/classroom.splat',
    scale: 1.0,
    lift: 1.4,
    orbitRadius: 4.5,
    orbitHeight: 1.9,
    targetHeight: 1.2,
  ),
];

/// Boolean splat controls arranged to fit the standard side-panel width.
class GaussianSplatToggleControls extends StatelessWidget {
  const GaussianSplatToggleControls({
    super.key,
    required this.antialiased,
    required this.cropSweep,
    required this.orbit,
    required this.sphere,
    required this.onAntialiasedChanged,
    required this.onCropSweepChanged,
    required this.onOrbitChanged,
    required this.onSphereChanged,
  });

  final bool antialiased;
  final bool cropSweep;
  final bool orbit;
  final bool sphere;
  final ValueChanged<bool> onAntialiasedChanged;
  final ValueChanged<bool> onCropSweepChanged;
  final ValueChanged<bool> onOrbitChanged;
  final ValueChanged<bool> onSphereChanged;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _toggle('Antialiased', antialiased, onAntialiasedChanged),
      _toggle('Crop sweep', cropSweep, onCropSweepChanged),
      _toggle('Orbit', orbit, onOrbitChanged),
      _toggle('Sphere', sphere, onSphereChanged),
    ],
  );

  Widget _toggle(String label, bool value, ValueChanged<bool> onChanged) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
      ),
      Switch(value: value, onChanged: onChanged),
    ],
  );
}

/// Keeps system icons readable over this example's consistently dark skybox.
class GaussianSplatSystemChrome extends StatelessWidget {
  const GaussianSplatSystemChrome({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle.light,
    child: child,
  );
}

class ExampleSplatsState extends State<ExampleSplats> {
  Scene scene = Scene();
  bool _ready = false;

  final Map<_SourceConfig, Node> _sourceNodes = {};
  final Map<_SourceConfig, SplatComponent> _sources = {};
  final Map<_SourceConfig, double> _cropExtents = {};
  _SourceConfig? _active;

  // The format the active capture is shown in, an index into [_formats],
  // and what loading it said.
  final Map<_SourceConfig, int> _formatOf = {};
  int get _format => _formatOf[_active] ?? 0;
  bool _formatLoading = false;
  String _formatStatus = '';
  String _picked = 'Tap a splat to pick it';
  double _splatShare = 1.0;
  bool _distanceLod = false;
  Camera _camera = PerspectiveCamera();
  Size _viewSize = Size.zero;
  final GlobalKey _captureKey = GlobalKey();

  double _opacity = 1.0;
  double _splatScale = 1.0;
  bool _antialiased = true;
  bool _cropSweep = false;
  bool _orbit = true;

  // The solid sphere that sits inside the capture (a splats-vs-geometry
  // depth-sort demo). It wanders on a bounded noise orbit around its home.
  // Off by default; toggle it on in the panel.
  bool _showSphere = false;
  Node? _sphereNode;
  final vm.Vector3 _sphereHome = vm.Vector3(2.2, 1.0, 0);
  static const double _sphereWander = 1.1;

  // The free "inspection" camera. While inactive it is kept synced to the
  // orbit camera so toggling it on does not jump the view.
  bool _freeCamera = false;
  final QuakeCamera _freeCam = QuakeCamera(position: vm.Vector3(0, 4, 14))
    ..speed = 4.0
    ..enabled = false;
  double _elapsedSeconds = 0;

  // Smoothed frames-per-second readout, updated a few times a second so
  // the panel text does not rebuild every frame.
  final ValueNotifier<double> _fps = ValueNotifier<double>(0);
  double _fpsAccum = 0;
  int _fpsFrames = 0;

  @override
  void initState() {
    super.initState();
    // Splat footprints are soft, so MSAA buys nothing here while
    // multiplying blend cost across millions of tiny triangles; prefer the
    // post-process path for this example (still adjustable in the shared
    // settings sidebar).
    exampleSettings.antiAliasingMode = AntiAliasingMode.fxaa;
    _load();
  }

  @override
  void dispose() {
    _fps.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    scene.skybox = Skybox(
      GradientSkySource(
        zenithColor: vm.Vector3(0.008, 0.008, 0.02),
        horizonColor: vm.Vector3(0.02, 0.015, 0.045),
        groundColor: vm.Vector3(0.005, 0.005, 0.012),
        sunColor: vm.Vector3(0.06, 0.06, 0.09),
      ),
    );

    for (final config in _sourceConfigs) {
      try {
        // Two passes, so a coarse form of the capture shows while the rest
        // decodes.
        final component = await SplatComponent.fromPasses(
          GaussianSplats.passesFromAsset(config.asset),
        );
        _sources[config] = component;
        _sourceNodes[config] = _placeCapture(component, config);
        final bounds = component.splats.bounds;
        _cropExtents[config] = bounds == null
            ? 5.0
            : ((bounds.max.x - bounds.min.x) * 0.5 * config.scale).clamp(
                3.0,
                12.0,
              );
      } catch (_) {
        // Asset absent (tool/fetch_splat_asset.sh not run); hide the source.
      }
    }
    _active = _sources.keys.isEmpty ? null : _sources.keys.first;

    for (final entry in _sourceNodes.entries) {
      entry.value.visible = entry.key == _active;
      scene.add(entry.value);
    }

    // A shiny sphere inside each capture. Splats in front of it must cover
    // it, and it must occlude the splats behind it. Animated in _tickSphere.
    _sphereNode = Node(
      mesh: Mesh(
        SphereGeometry(radius: 0.5),
        PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(0.9, 0.85, 0.8, 1.0)
          ..metallicFactor = 1.0
          ..roughnessFactor = 0.15,
      ),
    )..localTransform = vm.Matrix4.translation(_sphereHome);
    _sphereNode!.visible = _showSphere;
    scene.add(_sphereNode!);

    if (mounted) setState(() => _ready = true);
    if (_bench) _runBench();
  }

  // Shows the active capture in [format], loading that file in two passes.
  // The capture keeps its node, so the view and the settings carry over.
  Future<void> _setFormat(int format) async {
    final config = _active;
    final component = _activeSplats;
    if (config == null || component == null || _formatLoading) return;
    final asset = config.asset.replaceFirst(
      RegExp(r'\.splat$'),
      _formats[format].suffix,
    );
    setState(() {
      _formatOf[config] = format;
      _formatLoading = true;
      _formatStatus = 'Loading ${_formats[format].label}';
    });
    final watch = Stopwatch()..start();
    var passes = 0;
    var firstMs = 0;
    try {
      await for (final splats in GaussianSplats.passesFromAsset(asset)) {
        if (passes++ == 0) firstMs = watch.elapsedMilliseconds;
        component.splats = splats;
        if (!mounted) return;
        setState(() {
          _formatStatus = splats.stride > 1
              ? 'Coarse pass in $firstMs ms, loading the rest'
              : 'Loaded in ${watch.elapsedMilliseconds} ms';
        });
      }
      if (_bench) {
        final splats = component.splats;
        // Positions, scales, rotations, colors and opacity on the CPU, four
        // RGBA32F texels a splat on the GPU.
        debugPrint(
          'SPLATS load format=${_formats[format].label} asset=$asset '
          'count=${splats.count} passes=$passes first_ms=$firstMs '
          'total_ms=${watch.elapsedMilliseconds} '
          'cpu_mb=${(splats.count * 56 / 1048576).toStringAsFixed(0)} '
          'gpu_mb=${(splats.count * 64 / 1048576).toStringAsFixed(0)}',
        );
      }
    } catch (error) {
      if (!mounted) return;
      if (_bench) {
        debugPrint(
          'SPLATS load format=${_formats[format].label} failed $error',
        );
      }
      setState(() {
        _formatStatus =
            'No ${_formats[format].label} file for this capture. Run '
            'tool/convert_splat_formats.py on it.';
      });
    } finally {
      if (mounted) setState(() => _formatLoading = false);
    }
  }

  Future<void> _pick(Offset position) async {
    final hit = await scene.pick(
      _camera,
      vm.Vector2(position.dx, position.dy),
      Size2D(_viewSize.width, _viewSize.height),
      radius: 3,
    );
    if (!mounted) return;
    final p = hit?.worldPosition;
    setState(() {
      _picked = hit == null
          ? 'Nothing under the cursor'
          : p == null
          ? 'A mesh, not a splat'
          : 'Splat ${hit.elementIndex} at (${p.x.toStringAsFixed(2)}, '
                '${p.y.toStringAsFixed(2)}, ${p.z.toStringAsFixed(2)})';
    });
    if (_bench) {
      final back = p == null
          ? null
          : _camera.worldToScreen(p, Size2D(_viewSize.width, _viewSize.height));
      debugPrint(
        'SPLATS pick at=(${position.dx.toInt()},${position.dy.toInt()}) '
        'hit=${hit != null} element=${hit?.elementIndex} '
        'reprojected=${back == null ? 'none' : '(${back.x.toStringAsFixed(1)},'
                  '${back.y.toStringAsFixed(1)})'}',
      );
    }
  }

  // Opens every format in turn, captures the view and picks its center.
  Future<void> _runBench() async {
    Future<void> frames(int count) async {
      for (var i = 0; i < count; i++) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }

    for (var format = 0; format < _formats.length; format++) {
      await _setFormat(format);
      await frames(20);
      final splats = _activeSplats!;
      debugPrint(
        'SPLATS drawn format=${_formats[format].label} '
        'drawn=${splats.drawnSplats} of=${splats.splats.count}',
      );
      final boundary =
          _captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final name = 'splats_${_formats[format].label.replaceAll('.', '')}.png';
      debugPrint(
        'SPLATS capture ${writeBenchCapture(name, png!.buffer.asUint8List())}',
      );
      await _pick(Offset(_viewSize.width / 2, _viewSize.height / 2));
    }
    // The level of detail, on the last format loaded.
    final splats = _activeSplats!;
    for (final share in const [1.0, 0.25, 0.05]) {
      splats.maxSplats = share >= 1.0
          ? 0
          : (splats.splats.count * share).round();
      await frames(10);
      debugPrint(
        'SPLATS lod share=$share drawn=${splats.drawnSplats} '
        'of=${splats.splats.count}',
      );
    }
    if (benchSetting('SPLATS_QUIT') == '1') quitBench();
  }

  /// Places a capture, recentered on its bounds, flipped upright (training
  /// captures are y-down), scaled, and lifted in front of the camera.
  static Node _placeCapture(SplatComponent component, _SourceConfig config) {
    final bounds = component.splats.bounds;
    final center = bounds == null
        ? vm.Vector3.zero()
        : (bounds.min + bounds.max) * 0.5;
    final transform = vm.Matrix4.compose(
      vm.Vector3(0, config.lift, 0),
      vm.Quaternion.axisAngle(vm.Vector3(1, 0, 0), math.pi),
      vm.Vector3.all(config.scale),
    )..multiply(vm.Matrix4.translation(-center));
    return Node(localTransform: transform)..addComponent(component);
  }

  SplatComponent? get _activeSplats =>
      _active == null ? null : _sources[_active];

  void _setActive(_SourceConfig config) {
    setState(() {
      _active = config;
      for (final entry in _sourceNodes.entries) {
        entry.value.visible = entry.key == config;
      }
      _applyKnobs();
    });
  }

  void _applyKnobs() {
    final splats = _activeSplats;
    if (splats == null) return;
    splats.opacity = _opacity;
    splats.splatScale = _splatScale;
    splats.antialiased = _antialiased;
    splats.maxSplats = _splatShare >= 1.0
        ? 0
        : (splats.splats.count * _splatShare).round();
    // Full detail while the capture is 600 pixels or more across.
    splats.lodPixelSize = _distanceLod ? 600.0 : 0.0;
    if (!_cropSweep) splats.setCropBox(null);
  }

  void _tickCrop(Duration elapsed) {
    if (!_cropSweep) return;
    final splats = _activeSplats;
    final active = _active;
    if (splats == null || active == null) return;
    final extent = _cropExtents[active]!;
    final t = elapsed.inMicroseconds / 1e6;
    // A wipe. A big exclude box slides through the set, eating and then
    // restoring it, evaluated per splat on the GPU so it is free to animate.
    // The box lives in the capture's local (pre-flip) space, so the sweep
    // axis is x either way.
    final sweep = math.sin(t * 0.5) * extent / active.scale;
    final half = extent / active.scale;
    splats.setCropBox(
      vm.Matrix4.compose(
        vm.Vector3(sweep - half, 0, 0),
        vm.Quaternion.identity(),
        vm.Vector3(half, half * 3, half * 3),
      ),
      mode: SplatCropMode.exclude,
    );
  }

  void _toggleFreeCamera() {
    setState(() {
      _freeCamera = !_freeCamera;
      _freeCam
        ..enabled = _freeCamera
        ..releaseKeys()
        ..move(_elapsedSeconds); // Reset the frame clock without moving.
    });
  }

  void _tickFps(double deltaSeconds) {
    _fpsAccum += deltaSeconds;
    _fpsFrames++;
    if (_fpsAccum >= 0.25) {
      _fps.value = _fpsFrames / _fpsAccum;
      _fpsAccum = 0;
      _fpsFrames = 0;
    }
  }

  // Wanders the sphere on a bounded, noise-driven orbit around its home, so it
  // never strays far from the capture yet never repeats a clean loop.
  void _tickSphere() {
    final node = _sphereNode;
    if (node == null || !_showSphere) return;
    final t = _elapsedSeconds;
    final offset = vm.Vector3(
      _wanderNoise(t, 11.3),
      _wanderNoise(t, 41.7) * 0.6, // less vertical drift
      _wanderNoise(t, 73.1),
    )..scale(_sphereWander);
    node.localTransform = vm.Matrix4.translation(_sphereHome + offset);
  }

  // Smooth, bounded [-1, 1] value noise from layered incommensurate sines.
  // Self-contained (no dependency on the CPU noise library, which is broken on
  // web-dart2js) and never repeats a short loop.
  static double _wanderNoise(double t, double seed) {
    final v =
        math.sin(t * 0.31 + seed) +
        math.sin(t * 0.53 + seed * 1.7) * 0.5 +
        math.sin(t * 0.83 + seed * 2.9) * 0.25;
    return v / 1.75;
  }

  vm.Vector3 _cameraPosition = vm.Vector3(0, 4, 14);

  @override
  Widget build(BuildContext context) =>
      GaussianSplatSystemChrome(child: _buildContent(context));

  Widget _buildContent(BuildContext context) {
    if (!_ready) {
      return const ColoredBox(
        color: Color(0xFF040408),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_active == null) {
      return const ColoredBox(
        color: Color(0xFF040408),
        child: Center(
          child: Text(
            'No splat captures found.\n'
            'Run examples/flutter_app/tool/fetch_splat_asset.sh, then '
            'restart this example.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white70),
          ),
        ),
      );
    }
    return Focus(
      autofocus: true,
      onKeyEvent: _freeCam.onKeyEvent,
      child: Stack(
        children: [
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                _viewSize = constraints.biggest;
                return _buildView();
              },
            ),
          ),
          ExampleOverlay.bottomLeftPanel(child: _panel()),
          ExampleOverlay.bottomCenter(
            child: ExampleCameraToggle(
              active: _freeCamera,
              inactiveLabel: 'Orbit camera',
              activeLabel: 'Free camera',
              inactiveIcon: Icons.threesixty,
              activeIcon: Icons.videogame_asset,
              onToggle: _toggleFreeCamera,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildView() {
    return GestureDetector(
      onTapUp: (details) => _pick(details.localPosition),
      onPanUpdate: _freeCamera
          ? (details) => setState(() => _freeCam.look(details.delta))
          : null,
      child: RepaintBoundary(
        key: _captureKey,
        child: SceneView(
          scene,
          cameraBuilder: (elapsed) {
            _elapsedSeconds = elapsed.inMicroseconds / 1e6;
            if (_freeCamera) {
              _freeCam.move(_elapsedSeconds);
              return _camera = _freeCam.camera;
            }
            final config = _active!;
            if (_orbit) {
              final t = _elapsedSeconds;
              _cameraPosition = vm.Vector3(
                math.sin(t * 0.12) * config.orbitRadius,
                config.orbitHeight +
                    math.sin(t * 0.05) * config.orbitHeight * 0.4,
                math.cos(t * 0.12) * config.orbitRadius,
              );
            }
            final camera = PerspectiveCamera(
              position: _cameraPosition,
              target: vm.Vector3(0, config.targetHeight, 0),
            );
            // Keep the free camera parked on the live view so
            // enabling it starts from what is on screen.
            _freeCam.syncTo(camera);
            return _camera = camera;
          },
          onTick: (elapsed, deltaSeconds) {
            _tickCrop(elapsed);
            _tickSphere();
            _tickFps(deltaSeconds);
            exampleSettings.applyTo(scene);
          },
        ),
      ),
    );
  }

  Widget _panel() {
    final splats = _activeSplats;
    if (splats == null) return const SizedBox.shrink();
    return ExamplePanelCard(
      icon: Icons.blur_on,
      title: 'Gaussian splat controls',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_sources.length > 1)
            SegmentedButton<_SourceConfig>(
              expandedInsets: EdgeInsets.zero,
              style: SegmentedButton.styleFrom(
                foregroundColor: Colors.white70,
                backgroundColor: Colors.black26,
                selectedForegroundColor: Colors.white,
                selectedBackgroundColor: Colors.white24,
                side: const BorderSide(color: Colors.white24),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              segments: [
                for (final config in _sources.keys)
                  ButtonSegment(value: config, label: Text(config.label)),
              ],
              selected: {_active!},
              onSelectionChanged: (s) => _setActive(s.first),
            ),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            expandedInsets: EdgeInsets.zero,
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              foregroundColor: Colors.white70,
              backgroundColor: Colors.black26,
              selectedForegroundColor: Colors.white,
              selectedBackgroundColor: Colors.white24,
              side: const BorderSide(color: Colors.white24),
              padding: EdgeInsets.zero,
              textStyle: const TextStyle(fontSize: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            segments: [
              for (var i = 0; i < _formats.length; i++)
                ButtonSegment(value: i, label: Text(_formats[i].label)),
            ],
            selected: {_format},
            onSelectionChanged: _formatLoading
                ? null
                : (s) => _setFormat(s.first),
          ),
          if (_formatStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _formatStatus,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
          const SizedBox(height: 4),
          ValueListenableBuilder<double>(
            valueListenable: _fps,
            builder: (context, fps, _) => Text(
              '${splats.drawnSplats} of ${splats.splats.count} splats · '
              '${fps.toStringAsFixed(0)} fps\n$_picked',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ),
          const SizedBox(height: 4),
          _slider(
            'Opacity',
            _opacity,
            0.0,
            1.0,
            (v) => setState(() {
              _opacity = v;
              _applyKnobs();
            }),
          ),
          _slider(
            'Splat scale',
            _splatScale,
            0.2,
            2.5,
            (v) => setState(() {
              _splatScale = v;
              _applyKnobs();
            }),
          ),
          _slider(
            'Splat limit',
            _splatShare,
            0.02,
            1.0,
            (v) => setState(() {
              _splatShare = v;
              _applyKnobs();
            }),
          ),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Thin with distance',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
              Switch(
                value: _distanceLod,
                onChanged: (v) => setState(() {
                  _distanceLod = v;
                  _applyKnobs();
                }),
              ),
            ],
          ),
          GaussianSplatToggleControls(
            antialiased: _antialiased,
            cropSweep: _cropSweep,
            orbit: _orbit,
            sphere: _showSphere,
            onAntialiasedChanged: (v) => setState(() {
              _antialiased = v;
              _applyKnobs();
            }),
            onCropSweepChanged: (v) => setState(() {
              _cropSweep = v;
              _applyKnobs();
            }),
            onOrbitChanged: (v) => setState(() => _orbit = v),
            onSphereChanged: (v) => setState(() {
              _showSphere = v;
              _sphereNode?.visible = v;
            }),
          ),
        ],
      ),
    );
  }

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
            value.toStringAsFixed(2),
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
      ],
    );
  }
}
