import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' show SceneView;

import 'example_settings.dart';
import 'ice_cove/cove.dart';

class ExampleIceCove extends StatefulWidget {
  const ExampleIceCove({super.key});

  @override
  State<ExampleIceCove> createState() => _ExampleIceCoveState();
}

class _ExampleIceCoveState extends State<ExampleIceCove> {
  Cove? _cove;
  Object? _error;
  bool? _playingOverride;
  double _time = 0;
  bool _orbiting = false;

  bool get _playing =>
      _playingOverride ?? !MediaQuery.disableAnimationsOf(context);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final cove = await Cove.load();
      if (!mounted) {
        cove.dispose();
        return;
      }
      setState(() {
        _error = null;
        _cove = cove;
      });
    } catch (error, stack) {
      debugPrint('Could not load Little Ice Cove: $error\n$stack');
      if (mounted) setState(() => _error = error);
    }
  }

  void _togglePlaying() => setState(() => _playingOverride = !_playing);

  void _resetView() {
    setState(() {
      _cove?.resetCamera();
      _orbiting = false;
    });
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    final cove = _cove;
    if (cove == null || event is KeyUpEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.space && event is KeyDownEvent) {
      _togglePlaying();
      return KeyEventResult.handled;
    }
    final turn = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => const Offset(-10, 0),
      LogicalKeyboardKey.arrowRight => const Offset(10, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -8),
      LogicalKeyboardKey.arrowDown => const Offset(0, 8),
      _ => null,
    };
    if (turn == null) return KeyEventResult.ignored;
    _orbiting = true;
    cove.orbit(turn.dx, turn.dy);
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _cove?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: LayoutBuilder(
      builder: (context, bounds) {
        final cove = _cove;
        final pixelRatio = math.min(
          MediaQuery.devicePixelRatioOf(context),
          1.5,
        );
        final aspect = bounds.maxWidth / math.max(1.0, bounds.maxHeight);
        return Stack(
          fit: StackFit.expand,
          children: [
            const CustomPaint(painter: _WinterBackdrop()),
            if (cove == null)
              Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : OutlinedButton(
                        onPressed: () {
                          setState(() => _error = null);
                          _load();
                        },
                        child: const Text('Could not load the cove. Retry'),
                      ),
              )
            else
              Focus(
                autofocus: true,
                onKeyEvent: _handleKey,
                child: GestureDetector(
                  onPanUpdate: (event) {
                    _orbiting = true;
                    cove.orbit(event.delta.dx, event.delta.dy);
                  },
                  child: SceneView(
                    cove.scene,
                    camera: cove.camera,
                    maxFrameRate: 60,
                    pixelRatio: pixelRatio,
                    onTick: (_, dt) {
                      if (_playing) {
                        _time = (_time + dt.clamp(0, .05)) % Cove.duration;
                      }
                      exampleSettings.applyTo(cove.scene);
                      cove.present(
                        _time,
                        aspect: aspect,
                        pixelHeight:
                            bounds.maxHeight *
                            pixelRatio *
                            exampleSettings.renderScale,
                        cameraMotion: !_orbiting,
                      );
                    },
                  ),
                ),
              ),
            if (cove != null)
              SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.all(21),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xe6203b45),
                        borderRadius: BorderRadius.circular(26),
                        border: Border.all(color: const Color(0xff628792)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        child: Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 5,
                          children: [
                            IconButton(
                              tooltip: _playing
                                  ? 'Pause animation'
                                  : 'Play animation',
                              onPressed: _togglePlaying,
                              icon: Icon(
                                _playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Reset camera',
                              onPressed: _resetView,
                              icon: const Icon(Icons.restart_alt_rounded),
                            ),
                            FilterChip(
                              label: const Text('Coat lighting'),
                              selected: cove.coatLighting,
                              onSelected: (value) =>
                                  setState(() => cove.coatLighting = value),
                            ),
                            FilterChip(
                              label: const Text('Fiber shading'),
                              selected: cove.fiberShading,
                              onSelected: (value) =>
                                  setState(() => cove.fiberShading = value),
                            ),
                            FilterChip(
                              label: const Text('Penguin close-up'),
                              selected: cove.penguinCloseUp,
                              onSelected: (value) => setState(() {
                                cove.penguinCloseUp = value;
                                cove.resetCamera();
                                _orbiting = false;
                              }),
                            ),
                            FilterChip(
                              label: const Text('Subpixel coverage'),
                              selected: cove.subpixelCoverage,
                              onSelected: (value) =>
                                  setState(() => cove.subpixelCoverage = value),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

class _WinterBackdrop extends CustomPainter {
  const _WinterBackdrop();

  @override
  void paint(Canvas canvas, Size size) {
    final frame = Offset.zero & size;
    canvas.drawRect(
      frame,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-.20, -.48),
          radius: .96,
          colors: [Color(0xffa4c4ca), Color(0xff577e88), Color(0xff253f4c)],
          stops: [0, .53, 1],
        ).createShader(frame),
    );

    canvas.save();
    canvas.translate(size.width * .50, size.height * .786);
    canvas.scale(1, .21);
    final radius = size.shortestSide * .55;
    final shape = Rect.fromCircle(center: Offset.zero, radius: radius);
    canvas.drawCircle(
      Offset.zero,
      radius,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x9a102b36), Color(0x00102b36)],
          stops: [.24, 1],
        ).createShader(shape),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WinterBackdrop oldDelegate) => false;
}
