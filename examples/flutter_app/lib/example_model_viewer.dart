import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// A product page with a [ModelViewer] in the middle of its scrolling text.
///
/// The viewer needs no scene, camera or lights from the page. It frames the
/// model, turns it while the reader is idle, and draws only while something
/// moves. A vertical swipe over it scrolls the page, a horizontal one orbits,
/// and the wheel scrolls the page unless Control or Command is held.
class ExampleModelViewer extends StatefulWidget {
  const ExampleModelViewer({super.key});

  @override
  State<ExampleModelViewer> createState() => _ExampleModelViewerState();
}

class _ExampleModelViewerState extends State<ExampleModelViewer> {
  final ModelViewerController _controller = ModelViewerController();

  bool _autoRotate = true;
  bool _groundShadow = true;
  String _note = 'Tap a marker to look closer.';

  // Built once, so a rebuild of the page hands the viewer the same list.
  late final List<ModelHotspot> _hotspots = [
    // Pinned to bones, so these two ride along with every animation.
    ModelHotspot(
      position: vm.Vector3.zero(),
      nodeName: 'Tuft',
      view: const ModelView(azimuth: 0.5, polar: 0.7),
      onTap: () => _show('The tuft bobs with each step.'),
      child: const _Marker('1'),
    ),
    ModelHotspot(
      position: vm.Vector3.zero(),
      nodeName: 'BottomBeak',
      view: const ModelView(azimuth: -0.6, polar: 0.1),
      onTap: () => _show('The beak has a bone of its own.'),
      child: const _Marker('2'),
    ),
    // Pinned to the model with a normal, so it shows only from behind.
    ModelHotspot(
      position: vm.Vector3(0.0, 1.0, -1.2),
      normal: vm.Vector3(0.0, 0.0, -1.0),
      view: const ModelView(azimuth: 3.6, polar: 0.3),
      onTap: () => _show(
        'This marker faces backward, so it hides from the '
        'front.',
      ),
      child: const _Marker('3'),
    ),
  ];

  void _show(String note) => setState(() => _note = note);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _capture() async {
    final ui.Image image;
    try {
      image = await _controller.capture();
    } on StateError catch (error) {
      _show(error.message);
      return;
    }
    if (!mounted) {
      image.dispose();
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Captured still'),
        content: RawImage(image: image),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    image.dispose();
  }

  Widget _buildViewer() {
    return ModelViewer.asset(
      'assets_src/dash.glb',
      controller: _controller,
      autoRotate: _autoRotate,
      groundShadow: _groundShadow,
      animation: 'Idle',
      autoplay: true,
      hotspots: _hotspots,
      semanticLabel: 'Dash, the Flutter mascot',
      placeholderBuilder: (context, progress) =>
          Center(child: CircularProgressIndicator(value: progress)),
      errorBuilder: (context, error, retry) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Could not load the model.\n$error'),
            const SizedBox(height: 8),
            FilledButton(onPressed: retry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }

  // The clips the loaded model offers. Rebuilds as the controller reports
  // the load and each change of clip.
  Widget _buildAnimationPicker() {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final playing = _controller.animation;
        return Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final name in _controller.animations)
              ChoiceChip(
                label: Text(name),
                selected: name == playing,
                onSelected: (_) => _controller.play(name),
              ),
            if (_controller.animations.isNotEmpty)
              ChoiceChip(
                label: const Text('Stop'),
                selected: playing == null,
                onSelected: (_) => _controller.stopAnimation(),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    return ColoredBox(
      color: theme.colorScheme.surface,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            // Clear of the example picker in the corner.
            padding: const EdgeInsets.fromLTRB(24, 88, 24, 48),
            children: [
              Text('Dash', style: text.headlineMedium),
              const SizedBox(height: 8),
              Text(
                'A mascot you can turn over in your hands. Swipe sideways on '
                'the model to orbit it and pinch to zoom. Swiping up or down '
                'scrolls this page as it would anywhere else, and so does the '
                'mouse wheel until you hold Control or Command to zoom.',
                style: text.bodyLarge,
              ),
              const SizedBox(height: 16),
              Card(
                clipBehavior: Clip.antiAlias,
                child: AspectRatio(aspectRatio: 4 / 3, child: _buildViewer()),
              ),
              const SizedBox(height: 8),
              Text(_note, style: text.bodyMedium),
              const SizedBox(height: 16),
              Text('Animation', style: text.titleMedium),
              const SizedBox(height: 8),
              _buildAnimationPicker(),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: () => _controller.animateTo(
                      const ModelView(),
                      duration: const Duration(milliseconds: 800),
                    ),
                    child: const Text('Reset view'),
                  ),
                  FilledButton.tonal(
                    onPressed: _controller.reframe,
                    child: const Text('Reframe'),
                  ),
                  FilledButton(
                    onPressed: _capture,
                    child: const Text('Capture still'),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Auto-rotate'),
                subtitle: const Text('Starts after three idle seconds'),
                value: _autoRotate,
                onChanged: (value) => setState(() => _autoRotate = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Ground shadow'),
                value: _groundShadow,
                onChanged: (value) => setState(() => _groundShadow = value),
              ),
              const SizedBox(height: 16),
              Text('Details', style: text.titleMedium),
              const SizedBox(height: 8),
              for (final paragraph in _copy) ...[
                Text(paragraph, style: text.bodyMedium),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

const List<String> _copy = [
  'Scroll on. Once the viewer leaves the screen it stops drawing, and it '
      'picks its turn back up when you scroll it into view again.',
  'The model is lit by the built-in studio environment, so the page ships no '
      'lighting asset and sets no camera. The frame comes from the model\'s '
      'bounds, which for a rigged character cover every pose of every clip.',
  'The numbered markers are ordinary widgets pinned to points on the model. '
      'Tapping one flies the camera to a saved view. A drag that starts on a '
      'marker still orbits the model.',
  'Capture still hands back the viewer as an image, the same picture the '
      'page shows, which makes a poster for a list or a share sheet.',
  'Every part of this page below the viewer is plain Flutter text, here to '
      'give the page somewhere to scroll.',
  'Reset view eases back to the three-quarter view the viewer opens with. '
      'Reframe keeps your angle and fits the model again.',
  'On a desktop, click the model and use the arrow keys to orbit and plus '
      'and minus to zoom.',
];

/// A round numbered marker for a hotspot.
class _Marker extends StatelessWidget {
  const _Marker(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        shape: BoxShape.circle,
        border: Border.all(color: scheme.primary, width: 2),
        boxShadow: const [BoxShadow(blurRadius: 4, color: Color(0x40000000))],
      ),
      child: Text(
        label,
        style: TextStyle(
          color: scheme.onPrimaryContainer,
          fontWeight: FontWeight.bold,
          fontSize: 13,
        ),
      ),
    );
  }
}
