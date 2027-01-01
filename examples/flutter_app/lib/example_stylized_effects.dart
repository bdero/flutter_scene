// The stylized post effects the engine ships. Each is a `PostEffect` to add
// to `scene.postProcess.customEffects`, with no shader of the app's own, and
// its shaders load the first time it runs. The transition buttons hold the
// current image, change the scene, and move from the held image to the new
// one.

import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

class ExampleStylizedEffects extends StatefulWidget {
  const ExampleStylizedEffects({super.key});

  @override
  State<ExampleStylizedEffects> createState() => _ExampleStylizedEffectsState();
}

class _ExampleStylizedEffectsState extends State<ExampleStylizedEffects> {
  final Scene scene = Scene();
  final Node _group = Node();
  bool loaded = false;
  Object? _loadError;

  final _pixelation = PixelationEffect(pixelSize: 6, enabled: false);
  final _halftone = HalftoneEffect(enabled: false);
  final _dotScreen = DotScreenEffect(enabled: false);
  final _glitch = GlitchEffect(enabled: false);
  final _edges = EdgeDetectEffect(
    edgeColor: const Rgba(0.05, 0.05, 0.2),
    backgroundColor: const Rgba(0.96, 0.94, 0.88),
    backgroundMix: 1,
    enabled: false,
  );
  final _afterimage = AfterimageEffect(enabled: false);
  final _scanlines = ScanlinesEffect(enabled: false);
  final _transition = SceneTransitionEffect(enabled: false);

  late final List<(String, PostEffect)> _effects = [
    ('Pixelation', _pixelation),
    ('Halftone', _halftone),
    ('Dot screen', _dotScreen),
    ('Glitch', _glitch),
    ('Edges', _edges),
    ('Afterimage', _afterimage),
    ('Scanlines', _scanlines),
  ];

  // The two backdrops a transition moves between.
  static final _skies = [
    vm.Vector4(0.05, 0.07, 0.12, 1),
    vm.Vector4(0.55, 0.3, 0.2, 1),
  ];
  int _sky = 0;
  final PhysicallyBasedMaterial _floor = PhysicallyBasedMaterial()
    ..roughnessFactor = 0.7
    ..vertexColorWeight = 0.0;

  @override
  void initState() {
    super.initState();
    // List order is draw order. The transition goes last, so it carries the
    // other effects with the image it holds.
    scene.postProcess.customEffects
      ..addAll([for (final (_, effect) in _effects) effect])
      ..add(_transition);
    _load();
  }

  Future<void> _load() async {
    try {
      final dash = await loadScene('assets_src/dash.glb');
      if (!mounted) return;
      dash.createAnimationClip(dash.findAnimationByName('Walk')!)
        ..loop = true
        ..play();
      _group.add(dash);
      scene.add(_group);
      _floor.baseColorFactor = _skies[_sky];
      scene.add(Node(mesh: Mesh(PlaneGeometry(width: 14, depth: 14), _floor)));
      scene.add(
        Node()..addComponent(
          DirectionalLightComponent.aimed(
            DirectionalLight(intensity: 3.0, castsShadow: true),
            vm.Vector3(-0.5, -0.8, -0.6),
          ),
        ),
      );
      setState(() => loaded = true);
    } catch (error, stackTrace) {
      debugPrint('Stylized effects could not load: $error\n$stackTrace');
      if (mounted) setState(() => _loadError = error);
    }
  }

  // Freezes the image, swaps the floor color once it is held, and starts
  // moving to the new image in [style].
  void _startTransition(SceneTransitionStyle style) {
    _transition
      ..style = style
      ..enabled = true
      ..progress = 0
      ..hold(
        then: () {
          _sky = 1 - _sky;
          _floor.baseColorFactor = _skies[_sky];
        },
      );
  }

  void _advanceTransition(double deltaSeconds) {
    if (!_transition.enabled) return;
    _transition.progress += deltaSeconds / 0.9;
    if (_transition.progress < 1) return;
    // Done, so drop the held frame and the pass with it.
    _transition
      ..enabled = false
      ..release();
  }

  @override
  void dispose() {
    _transition.release();
    scene.removeAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loadError = _loadError;
    if (loadError != null) {
      return ExampleLoadFailureCard(
        title: 'Stylized effects could not load',
        detail: '$loadError',
      );
    }
    if (!loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    return Stack(
      children: [
        Positioned.fill(
          child: SceneView(
            scene,
            camera: PerspectiveCamera(
              position: vm.Vector3(0, 2.2, 6),
              target: vm.Vector3(0, 1.4, 0),
            ),
            onTick: (elapsed, deltaSeconds) {
              _group.localTransform = vm.Matrix4.rotationY(
                elapsed.inMicroseconds / 1e6 * 0.8,
              );
              _group.markBoundsDirty();
              _advanceTransition(deltaSeconds);
              exampleSettings.applyTo(scene);
            },
          ),
        ),
        ExampleOverlay.bottomLeftPanel(
          child: ExamplePanelCard(
            icon: Icons.auto_fix_high_outlined,
            title: 'Stylized effects',
            maxBodyHeight: 320,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (label, effect) in _effects)
                      FilterChip(
                        label: Text(label),
                        selected: effect.enabled,
                        onSelected: (on) => setState(() => effect.enabled = on),
                      ),
                  ],
                ),
                if (_pixelation.enabled)
                  _Slider(
                    label: 'Pixel size',
                    value: _pixelation.pixelSize,
                    min: 2,
                    max: 24,
                    onChanged: (v) => setState(() => _pixelation.pixelSize = v),
                  ),
                if (_halftone.enabled)
                  _Slider(
                    label: 'Halftone dots',
                    value: _halftone.dotSpacing,
                    min: 3,
                    max: 20,
                    onChanged: (v) => setState(() => _halftone.dotSpacing = v),
                  ),
                if (_glitch.enabled)
                  _Slider(
                    label: 'Glitch',
                    value: _glitch.strength,
                    min: 0,
                    max: 1,
                    onChanged: (v) => setState(() => _glitch.strength = v),
                  ),
                if (_afterimage.enabled)
                  _Slider(
                    label: 'Trail',
                    value: _afterimage.persistence,
                    min: 0.5,
                    max: 0.98,
                    onChanged: (v) =>
                        setState(() => _afterimage.persistence = v),
                  ),
                const SizedBox(height: 8),
                const Text(
                  'Transition to the other backdrop',
                  style: TextStyle(color: Colors.white70),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final style in SceneTransitionStyle.values)
                      OutlinedButton(
                        onPressed: () => _startTransition(style),
                        child: Text(style.name),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Slider extends StatelessWidget {
  const _Slider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 110,
          child: Text(label, style: const TextStyle(color: Colors.white)),
        ),
        Expanded(
          child: Slider(value: value, min: min, max: max, onChanged: onChanged),
        ),
      ],
    );
  }
}
