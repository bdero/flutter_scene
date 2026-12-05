import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart'
    show
        AntiAliasingMode,
        AmbientOcclusionMethod,
        FogMode,
        SceneView,
        ToneMappingMode;

import 'example_settings.dart';
import 'ice_cove/coat_light.dart';
import 'ice_cove/cove.dart';

ExampleSettings iceCoveSettings() => ExampleSettings()
  ..antiAliasingMode = AntiAliasingMode.msaa
  ..temporalAntiAliasing.objectMotion = true
  ..temporalAntiAliasing.skinnedMotion = true
  ..toneMapping = ToneMappingMode.pbrNeutral
  ..exposure = 1.06
  ..environmentIntensity = .98
  ..lightAzimuthDegrees = coatKeyAzimuthDegrees
  ..lightElevationDegrees = coatKeyElevationDegrees
  ..lightColor.setValues(1, .92, .83)
  ..lightIntensity = 1.72
  ..shadowMapResolution = 1536
  ..shadowCascadeCount = 1
  ..shadowMaxDistance = 19
  ..shadowSoftness = .40
  ..shadowAmbientStrength = .33
  ..shadowDepthBias = .008
  ..shadowNormalBias = .025
  ..ambientOcclusion.enabled = true
  ..ambientOcclusion.method = AmbientOcclusionMethod.groundTruth
  ..ambientOcclusion.halfResolution = true
  ..ambientOcclusion.radius = .31
  ..ambientOcclusion.intensity = .75
  ..ambientOcclusion.bias = .021
  ..ambientOcclusion.sampleCount = 12
  ..bloom.enabled = true
  ..bloom.threshold = 1.21
  ..bloom.intensity = .13
  ..bloom.scatter = .57
  ..colorGrading.enabled = true
  ..colorGrading.contrast = 1.08
  ..colorGrading.saturation = 1.10
  ..colorGrading.temperature = -.07
  ..vignette.enabled = true
  ..vignette.intensity = .16
  ..fog.enabled = true
  ..fog.mode = FogMode.exponentialSquared
  ..fog.color.setValues(.50, .64, .75)
  ..fog.density = .019
  ..fog.maxOpacity = .12;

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
      _cove?.scene.resetTemporalAntiAliasingHistory();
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
                              label: const Text('Seal shadows'),
                              selected: cove.dynamicCoatLighting,
                              onSelected: (value) => setState(() {
                                cove.dynamicCoatLighting = value;
                              }),
                            ),
                            FilterChip(
                              label: const Text('Seal cylinder shading'),
                              selected: cove.cylinderFibers,
                              onSelected: (value) =>
                                  setState(() => cove.cylinderFibers = value),
                            ),
                            FilterChip(
                              label: const Text('Seal fiber shading'),
                              selected: cove.fiberShading,
                              onSelected: (value) =>
                                  setState(() => cove.fiberShading = value),
                            ),
                            DropdownButton<CoveSubject>(
                              value: cove.subject,
                              items: const [
                                DropdownMenuItem(
                                  value: CoveSubject.cove,
                                  child: Text('Cove'),
                                ),
                                DropdownMenuItem(
                                  value: CoveSubject.pip,
                                  child: Text('Pip close-up'),
                                ),
                                DropdownMenuItem(
                                  value: CoveSubject.nori,
                                  child: Text('Nori close-up'),
                                ),
                              ],
                              onChanged: (value) => setState(() {
                                cove.subject = value!;
                                cove.resetCamera();
                                cove.scene.resetTemporalAntiAliasingHistory();
                                _orbiting = false;
                              }),
                            ),
                            if (cove.subject == CoveSubject.nori &&
                                exampleSettings.antiAliasingMode !=
                                    AntiAliasingMode.taa)
                              DropdownButton<CoveCheekMode>(
                                value: cove.cheekMode,
                                items: [
                                  for (final mode in CoveCheekMode.values)
                                    DropdownMenuItem(
                                      value: mode,
                                      child: Text(mode.label),
                                    ),
                                ],
                                onChanged: (value) =>
                                    setState(() => cove.cheekMode = value!),
                              ),
                            DropdownButton<CoveDensity>(
                              value: cove.density,
                              items: [
                                for (final density in CoveDensity.values)
                                  DropdownMenuItem(
                                    value: density,
                                    child: Text(
                                      '${density.label} seal density',
                                    ),
                                  ),
                              ],
                              onChanged: (value) =>
                                  setState(() => cove.density = value!),
                            ),
                            FilterChip(
                              label: const Text('Seal adaptive LOD'),
                              selected: cove.adaptiveDensity,
                              onSelected: (value) => setState(() {
                                cove.adaptiveDensity = value;
                              }),
                            ),
                            FilterChip(
                              label: const Text('Slow turn'),
                              selected: cove.slowTurn,
                              onSelected: (value) => setState(() {
                                cove.slowTurn = value;
                                _orbiting = false;
                              }),
                            ),
                            FilterChip(
                              label: const Text('Temporal AA'),
                              selected:
                                  exampleSettings.antiAliasingMode ==
                                  AntiAliasingMode.taa,
                              onSelected: (value) => setState(() {
                                exampleSettings.antiAliasingMode = value
                                    ? AntiAliasingMode.taa
                                    : AntiAliasingMode.msaa;
                              }),
                            ),
                            FilterChip(
                              label: const Text('Seal stochastic coverage'),
                              selected: cove.stochasticCoverage,
                              onSelected: (value) => setState(
                                () => cove.stochasticCoverage = value,
                              ),
                            ),
                            FilterChip(
                              label: const Text('Seal subpixel coverage'),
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
          center: Alignment(-.29, -.62),
          radius: .96,
          colors: [Color(0xffd0dce5), Color(0xff829bad), Color(0xff415d73)],
          stops: [0, .53, 1],
        ).createShader(frame),
    );

    canvas.save();
    canvas.translate(size.width * .50, size.height * .816);
    canvas.scale(1, .21);
    final radius = size.shortestSide * .55;
    final shape = Rect.fromCircle(center: Offset.zero, radius: radius);
    canvas.drawCircle(
      Offset.zero,
      radius,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x82263755), Color(0x00102b36)],
          stops: [.24, 1],
        ).createShader(shape),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WinterBackdrop oldDelegate) => false;
}
