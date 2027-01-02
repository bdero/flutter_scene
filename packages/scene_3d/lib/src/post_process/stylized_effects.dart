/// The stylized post effects the engine ships, each a ready-made
/// [PostEffect].
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show visibleForTesting;
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'package:scene_3d/src/post_process/post_effect.dart';
import 'package:scene_3d/src/shader_chunks.dart';
import 'package:scene_3d/src/shaders.dart';

// An effect whose shader is an entry of the base bundle's stylized chunk and
// whose values ride one `EffectInfo` block of vec4s.
abstract class _StylizedEffect extends PostEffect {
  _StylizedEffect(
    this._entry,
    int vectors, {
    required super.insertion,
    required super.enabled,
    super.useFrameInfo,
    super.keepsHistory,
  }) : _info = Float32List(vectors * 4) {
    setUniformBlock('EffectInfo', ByteData.sublistView(_info));
  }

  final String _entry;
  final Float32List _info;
  bool _resolved = false;

  @override
  List<String> get shaderChunks => const [ShaderChunk.stylized];

  @override
  void prepareInput(
    gpu.Texture input,
    void Function(gpu.Texture destination) copyInputTo,
  ) {
    if (!_resolved) {
      _resolved = true;
      setFragmentShader(baseShaderLibrary[_entry]!);
    }
    _pack(_info);
  }

  // Writes this frame's values into the block.
  void _pack(Float32List info);

  /// The `EffectInfo` block as it would be bound now.
  @visibleForTesting
  Float32List debugPackInfo() {
    _pack(_info);
    return _info;
  }

  /// The base bundle entry this effect draws with.
  @visibleForTesting
  String get debugEntryName => _entry;
}

// Writes [color] premultiplied into [info] at [offset].
void _packPremultiplied(Float32List info, int offset, Rgba color) {
  final linear = color.toLinearRgba();
  info[offset] = linear.x * color.a;
  info[offset + 1] = linear.y * color.a;
  info[offset + 2] = linear.z * color.a;
  info[offset + 3] = color.a;
}

// Writes [color] premultiplied and display encoded into [info] at [offset].
void _packDisplayPremultiplied(Float32List info, int offset, Rgba color) {
  info[offset] = color.r * color.a;
  info[offset + 1] = color.g * color.a;
  info[offset + 2] = color.b * color.a;
  info[offset + 3] = color.a;
}

// A color for an effect at [insertion]: linear before tone mapping, display
// encoded after it.
void _packColor(
  Float32List info,
  int offset,
  Rgba color,
  PostInsertion insertion,
) => insertion == PostInsertion.beforeTonemap
    ? _packPremultiplied(info, offset, color)
    : _packDisplayPremultiplied(info, offset, color);

/// Redraws the image in large square pixels.
///
/// ```dart
/// scene.postProcess.customEffects.add(PixelationEffect(pixelSize: 6));
/// ```
/// {@category Rendering}
class PixelationEffect extends _StylizedEffect {
  /// Creates a pixelation effect.
  PixelationEffect({
    this.pixelSize = 4.0,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectPixelateFragment', 1, useFrameInfo: true);

  /// The side of one square, in pixels of the view.
  double pixelSize;

  @override
  void _pack(Float32List info) => info[0] = pixelSize;
}

/// Redraws the image as a print screen, a grid of dots sized by the
/// brightness under each.
/// {@category Rendering}
class HalftoneEffect extends _StylizedEffect {
  /// Creates a halftone effect.
  HalftoneEffect({
    this.dotSpacing = 6.0,
    this.angle = 0.785,
    this.colored = true,
    this.strength = 1.0,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectHalftoneFragment', 1, useFrameInfo: true);

  /// The distance between dot centers, in pixels of the view.
  double dotSpacing;

  /// The rotation of the screen, in radians.
  double angle;

  /// Whether red, green and blue each get a screen of their own, turned
  /// against each other, in place of one screen from the image's brightness.
  bool colored;

  /// How much of the image the screen replaces, 0 to 1.
  double strength;

  @override
  void _pack(Float32List info) {
    info[0] = dotSpacing;
    info[1] = angle;
    info[2] = colored ? 1.0 : 0.0;
    info[3] = strength;
  }
}

/// Pushes the image's brightness through a rotated grid of soft dots, in
/// black and white.
/// {@category Rendering}
class DotScreenEffect extends _StylizedEffect {
  /// Creates a dot screen effect.
  DotScreenEffect({
    this.dotSpacing = 6.0,
    this.angle = 1.57,
    this.strength = 1.0,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectDotScreenFragment', 1, useFrameInfo: true);

  /// The distance between dot centers, in pixels of the view.
  double dotSpacing;

  /// The rotation of the screen, in radians.
  double angle;

  /// How much of the image the screen replaces, 0 to 1.
  double strength;

  @override
  void _pack(Float32List info) {
    info[0] = dotSpacing;
    info[1] = angle;
    info[2] = strength;
  }
}

/// A signal fault. Bands of rows jump sideways and the color channels pull
/// apart, changing a few times a second.
/// {@category Rendering}
class GlitchEffect extends _StylizedEffect {
  /// Creates a glitch effect.
  GlitchEffect({
    this.strength = 0.5,
    this.bands = 24.0,
    this.rate = 12.0,
    this.colorSplit = 0.01,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectGlitchFragment', 1, useFrameInfo: true);

  /// How many bands jump and how far, 0 to 1. Animate it for a burst.
  double strength;

  /// How many bands the image is cut into from top to bottom.
  double bands;

  /// How many times a second the fault changes.
  double rate;

  /// The widest gap between the red and blue channels, as a fraction of the
  /// image width.
  double colorSplit;

  @override
  void _pack(Float32List info) {
    info[0] = strength;
    info[1] = bands;
    info[2] = rate;
    info[3] = colorSplit;
  }
}

/// Draws a line wherever the image's brightness changes sharply, over the
/// image or over a flat color.
///
/// ```dart
/// // Ink lines on paper.
/// scene.postProcess.customEffects.add(
///   EdgeDetectEffect(
///     backgroundColor: const Rgba(0.96, 0.94, 0.88),
///     backgroundMix: 1.0,
///   ),
/// );
/// ```
/// {@category Rendering}
class EdgeDetectEffect extends _StylizedEffect {
  /// Creates an edge detection effect.
  EdgeDetectEffect({
    this.edgeColor = Rgba.black,
    this.backgroundColor = Rgba.white,
    this.backgroundMix = 0.0,
    this.threshold = 0.15,
    this.softness = 0.2,
    this.thickness = 1.0,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectEdgeDetectFragment', 3, useFrameInfo: true);

  /// The line color.
  Rgba edgeColor;

  /// The color behind the lines, shown as far as [backgroundMix] says.
  Rgba backgroundColor;

  /// How much of the image [backgroundColor] replaces, 0 to 1. At 0 the lines
  /// draw over the image.
  double backgroundMix;

  /// The brightness change at which a line starts.
  double threshold;

  /// The range of brightness change a line fades in over.
  double softness;

  /// The line width, in pixels of the view.
  double thickness;

  @override
  void _pack(Float32List info) {
    _packColor(info, 0, edgeColor, insertion);
    _packColor(info, 4, backgroundColor, insertion);
    info[8] = threshold;
    info[9] = softness;
    info[10] = thickness;
    info[11] = backgroundMix;
  }
}

/// Leaves a fading trail behind anything bright that moves.
///
/// Each frame keeps the brighter of the new image and a dimmed copy of the
/// last result, so the trail's length follows the frame rate.
/// {@category Rendering}
class AfterimageEffect extends _StylizedEffect {
  /// Creates an afterimage effect.
  AfterimageEffect({
    this.persistence = 0.9,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectAfterimageFragment', 1, keepsHistory: true);

  /// How much of the last result survives each frame, 0 to 1. Higher values
  /// leave longer trails.
  double persistence;

  @override
  void _pack(Float32List info) => info[0] = persistence;
}

/// Darkens the image between evenly spaced horizontal lines.
/// {@category Rendering}
class ScanlinesEffect extends _StylizedEffect {
  /// Creates a scanline effect.
  ScanlinesEffect({
    this.lineSpacing = 4.0,
    this.intensity = 0.35,
    this.scrollSpeed = 0.0,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectScanlinesFragment', 1, useFrameInfo: true);

  /// The distance from one line to the next, in pixels of the view.
  double lineSpacing;

  /// How dark the gaps between lines get, 0 to 1.
  double intensity;

  /// How fast the lines drift down the image, in lines per second.
  double scrollSpeed;

  @override
  void _pack(Float32List info) {
    info[0] = lineSpacing;
    info[1] = intensity;
    info[2] = scrollSpeed;
  }
}

/// The shape of a [SceneTransitionEffect]'s change from one image to the
/// next.
/// {@category Rendering}
enum SceneTransitionStyle {
  /// A cross fade over the whole image.
  fade,

  /// A straight edge sweeping across, along
  /// [SceneTransitionEffect.angle].
  wipe,

  /// A circle opening from the center.
  circle,

  /// Square cells switching over in a scattered order.
  dissolve,
}

/// Moves from a start image to the live scene as [progress] goes from 0 to 1.
///
/// The start image is [fromColor] (a fade in from black, say), a texture in
/// [fromTexture] (another scene's `RenderTexture`), or the frame [hold]
/// captured. To cut between two states of one scene, hold the image, change
/// the scene once it is held, then animate [progress] from 0 to 1:
///
/// ```dart
/// final transition = SceneTransitionEffect(style: SceneTransitionStyle.wipe);
/// scene.postProcess.customEffects.add(transition);
///
/// transition
///   ..progress = 0.0
///   ..hold(then: showNextLevel);
/// // Then each frame, until it reaches 1.
/// transition.progress += deltaSeconds / 0.6;
/// ```
///
/// At a [progress] of 1 the effect shows the scene untouched, so disable it
/// once a transition ends to save its pass.
/// {@category Rendering}
class SceneTransitionEffect extends _StylizedEffect {
  /// Creates a transition.
  SceneTransitionEffect({
    this.style = SceneTransitionStyle.fade,
    this.progress = 1.0,
    this.softness = 0.1,
    this.angle = 0.0,
    this.reversed = false,
    this.cellSize = 24.0,
    this.fromColor = Rgba.black,
    this.fromTexture,
    super.insertion = PostInsertion.afterTonemap,
    super.enabled = true,
  }) : super('EffectTransitionFragment', 3, useFrameInfo: true);

  /// The shape of the change.
  SceneTransitionStyle style;

  /// How far the transition has run, from 0 (the start image) to 1 (the live
  /// scene).
  double progress;

  /// The width of the blend at the moving edge, as a fraction of the image.
  /// Has no effect on [SceneTransitionStyle.fade].
  double softness;

  /// The direction a [SceneTransitionStyle.wipe] travels, in radians. 0
  /// sweeps left to right and a quarter turn sweeps top to bottom.
  double angle;

  /// Whether the change runs in the opposite order, a wipe against [angle]
  /// or a circle closing in from the corners.
  bool reversed;

  /// The side of one [SceneTransitionStyle.dissolve] cell, in pixels of the
  /// view.
  double cellSize;

  /// The color to start from when there is no [fromTexture] and no held
  /// frame.
  Rgba fromColor;

  /// An image to start from, the size of the view, or null. A held frame
  /// takes its place while one is kept.
  gpu.Texture? fromTexture;

  gpu.Texture? _held;
  bool _holdRequested = false;
  void Function()? _afterHold;

  /// Whether a frame captured by [hold] is the start image.
  bool get isHolding => _held != null || _holdRequested;

  /// Captures the image as the next frame draws it and starts from it,
  /// until [release].
  ///
  /// The frame that captures still shows the scene as it was, so change the
  /// scene in [then], which runs right after that frame, or any time later.
  /// A change made before it would be in the held image too.
  void hold({void Function()? then}) {
    _holdRequested = true;
    _afterHold = then;
  }

  /// Drops the held frame, going back to [fromTexture] or [fromColor].
  void release() {
    _holdRequested = false;
    _afterHold = null;
    final held = _held;
    if (held == null) return;
    _held = null;
    gpu.gpuHost.releaseTexture(held);
  }

  @override
  void prepareInput(
    gpu.Texture input,
    void Function(gpu.Texture destination) copyInputTo,
  ) {
    if (_holdRequested) {
      _holdRequested = false;
      var held = _held;
      if (held == null ||
          held.width != input.width ||
          held.height != input.height ||
          held.format != input.format) {
        if (held != null) gpu.gpuHost.releaseTexture(held);
        held = _held = gpu.gpuContext.createTexture(
          gpu.StorageMode.devicePrivate,
          input.width,
          input.height,
          format: input.format,
          enableRenderTargetUsage: true,
          enableShaderReadUsage: true,
        );
      }
      copyInputTo(held);
      final then = _afterHold;
      _afterHold = null;
      // After this frame has drawn, since a scene cannot change under its
      // own render.
      if (then != null) scheduleMicrotask(then);
    }
    // With no start image the sampler still needs a texture.
    setTexture('from_color', _held ?? fromTexture ?? input);
    super.prepareInput(input, copyInputTo);
  }

  @override
  void _pack(Float32List info) {
    _packColor(info, 0, fromColor, insertion);
    info[4] = progress;
    info[5] = style.index.toDouble();
    info[6] = softness;
    info[7] = angle;
    info[8] = _held != null || fromTexture != null ? 1.0 : 0.0;
    info[9] = cellSize;
    info[10] = reversed ? 1.0 : 0.0;
  }
}
