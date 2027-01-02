# Post-processing in flutter_scene

flutter_scene applies post-processing in three ways: a suite of built-in
parametric effects you turn on and tune, custom fragment shaders authored as
a `PostEffect`, and custom fragment shaders authored as a `CustomRenderPass`
(the richer option, which can read scene depth, normals, and the shadow
map). All three are off by default, so a fresh scene does no extra work.

## Built-in effects

Most built-in effects live on `Scene.postProcess`, one settings object per
effect, each with an `enabled` flag (off by default) and typed parameters:

```dart
final scene = Scene();

scene.postProcess.bloom
  ..enabled = true
  ..threshold = 1.0   // HDR brightness where blooming starts
  ..intensity = 0.5   // how strongly the glow is added back
  ..scatter = 0.7;    // blur spread, 0 to 1

scene.postProcess.bloom.lensFlare
  ..enabled = true              // rides the bloom chain, needs bloom on
  ..intensity = 1.0             // flare strength relative to the bloom
  ..ghostCount = 4              // internal-reflection ghosts, up to 8
  ..ghostSpacing = 0.3          // spacing along the line through center
  ..haloRadius = 0.35           // circular halo radius, in screen UV
  ..haloIntensity = 1.0         // halo strength relative to the ghosts
  ..chromaticAberration = 0.005; // radial dispersion of the features

scene.postProcess.colorGrading
  ..enabled = true
  ..brightness = 1.0
  ..contrast = 1.1
  ..saturation = 1.2
  ..temperature = 0.1 // white balance, -1 (cool) to 1 (warm)
  ..tint = 0.0        // -1 (magenta) to 1 (green)
  ..lift = Vector3.zero()    // per-channel shadows
  ..gamma = Vector3.all(1.0) // per-channel midtones
  ..gain = Vector3.all(1.0); // per-channel highlights

scene.postProcess.vignette
  ..enabled = true
  ..intensity = 0.5   // how dark the edges get
  ..radius = 0.75     // where darkening begins, from the center
  ..smoothness = 0.5; // falloff softness

scene.postProcess.chromaticAberration
  ..enabled = true
  ..intensity = 0.5;  // channel separation at the edges

scene.postProcess.filmGrain
  ..enabled = true
  ..intensity = 0.3;  // animated noise strength
```

A few effects that need more than a flat settings object, or that read
scene geometry, live directly on `Scene` instead of `Scene.postProcess`:
`Scene.depthOfField`, `Scene.godRays`, `Scene.screenSpaceReflections`,
`Scene.autoExposure`, and `Scene.screenDistortion`. Each still follows the
settings-object-with-`enabled` shape; see their dartdoc for parameters.

### Grading a SceneView

A color matrix filter over a `SceneView`, such as an ancestor `ColorFiltered`,
works on unpremultiplied color. Light the scene presents at zero alpha
(additive materials, or bloom over a transparent background) is lost under
it, so grade the scene through `Scene.postProcess` instead. For
display-referred contrast and saturation, set the working space to
`ColorGradingSpace.srgb`.

```dart
scene.postProcess.colorGrading
  ..enabled = true
  ..workingSpace = ColorGradingSpace.srgb
  ..contrast = 1.06
  ..saturation = 0.9;
```

For a `.cube` look, assign a `ColorLut` to `scene.postProcess.colorGrading.lut`.
To implement a custom matrix in display space, use a
[`PostEffect`](#custom-effects-posteffect) with `PostInsertion.afterTonemap`.
These effects grade only the scene image. Flutter widgets above or behind
the view are composited separately.

On the web, `ScenePresentation.domCanvas` presents the scene in a platform
view, which an ancestor filter cannot sample.

### Radial screen distortion

`Scene.screenDistortion` drives a ring distortion (plus an optional
chromatic split) expanding from a screen point, for shockwaves and impact
pulses. It holds a list of `DistortionPulse`s (up to
`ScreenDistortionSettings.maxPulses`, currently 4) so several can be live at
once; each pulse is plain data you animate per frame:

```dart
scene.screenDistortion.enabled = true;
final pulse = DistortionPulse(strength: 0.0);
scene.screenDistortion.pulses.add(pulse);

// Per frame, while the pulse plays.
final uv = scene.camera!.projectToScreenUv(blastWorldPosition, viewportSize);
if (uv != null) {
  pulse
    ..center = uv
    ..radius = elapsed * 1.6
    ..strength = 0.03 * (1.0 - elapsed / 0.7).clamp(0.0, 1.0)
    ..chromaticAberration = 0.6;
}

// When it ends.
scene.screenDistortion.pulses.remove(pulse);
```

`Camera.projectToScreenUv` is the counterpart of `Camera.worldToScreen` that
returns normalized screen UV (origin top-left) instead of pixels, for
placing a pulse from a world-space impact point; it returns null when the
point is behind the camera.

Distortion runs on the display-referred image after tone mapping, so it
warps bloom along with the rest of the frame and reads the same
`Scene.postProcess.chromaticAberration` does; the two are independent and
will double up if both are on, so drive one or the other for a given pulse.

## The full pass order

The built-in pipeline is a fixed sequence; you turn stages on and tune
them, you do not reorder them. From `Scene.render` for one view, in order:

1. User `CustomRenderPass`es at `RenderStage.beforeScene` run, before
   anything of the view is drawn, for output the frame's own draws read
   (such as a `drawObjects` mask a material samples). They have no color
   chain to advance.
2. Shadow map (cascades and/or spot shadows), when a shadow-casting light
   needs one.
3. The depth prepass (and ambient occlusion, if enabled), when a
   perspective camera and any consumer (occlusion, reflections, a material
   sampling scene depth, or a custom pass) need scene depth.
4. The scene itself draws into linear HDR scene color, opaque then
   translucent.
5. Screen-space reflections refine the lit HDR color in place, when
   enabled.
6. God rays add volumetric in-scattered light, when enabled (`Scene.godRays`,
   requires a shadow-casting directional light and a perspective camera).
7. User `CustomRenderPass`es at `RenderStage.afterScene` run, in the order
   added.
8. Depth of field defocuses the HDR image, when enabled.
9. `PostEffect`s at `PostInsertion.beforeTonemap` run, in
   `postProcess.customEffects` list order.
10. Auto exposure meters the HDR image and derives the correction factor the
   resolve applies, when enabled.
11. Bloom runs in HDR and is composited back in by the resolve.
12. User `CustomRenderPass`es at `RenderStage.beforeToneMapping` run.
13. The resolve pass produces the first display-referred image: chromatic
    aberration (sample-time UV split), exposure, linear or log color grading,
    tone mapping, split toning, vignette, film grain, display encoding, then
    sRGB color grading and the grading LUT.
14. Screen distortion warps the display image, when a pulse is live
    (`Scene.screenDistortion`).
15. User `CustomRenderPass`es at `RenderStage.afterToneMapping` run.
16. FXAA anti-aliases the image, when the scene's anti-aliasing mode is
    `AntiAliasingMode.fxaa`.
17. `PostEffect`s at `PostInsertion.afterTonemap` run.
18. User `CustomRenderPass`es at `RenderStage.afterAntiAliasing` run.
19. The selection outline composites around highlighted nodes, last, when
    any node has a `Node.highlightColor` set.

Every step is skipped entirely when its settings are off (or, for the
depth prepass, when nothing needs it), so an unused stage costs nothing.

## Custom effects: PostEffect

A `PostEffect` is a fragment shader that reads the current color and
writes a new one. It is the post-processing counterpart of
`ShaderMaterial`, and the authoring workflow is the same: write a fragment
shader, compile it through the `flutter_gpu_shaders` build hook into a
`.shaderbundle`, load it, wrap it, and add it to the scene.

### Authoring workflow at a glance

1. Write a fragment shader (see the contract below).
2. Add it to your shader bundle manifest and build it with the
   `flutter_gpu_shaders` hook, exactly as in [`materials.md`](materials.md).
3. Load the bundle, pull out the shader, and wrap it in a `PostEffect`.
4. Add the effect to `scene.postProcess.customEffects`.

`examples/flutter_app/shaders/example_wave.frag` is a complete worked
case; read along with this doc.

### The engine contract

The engine binds the current color to a `sampler2D input_color` that your
shader samples at the `v_uv` varying, and you write to `frag_color`:

```glsl
uniform sampler2D input_color;

in vec2 v_uv;

out vec4 frag_color;

void main() {
  frag_color = texture(input_color, v_uv);
}
```

That is a complete (pass-through) effect. The fullscreen vertex shader is
provided by the engine; you only write the fragment shader.

**Frame info.** Set `PostEffect.useFrameInfo = true` and declare a
`PostFrameInfo` block to receive the target resolution, texel size, and a
seconds time value (useful for animation and for sampling neighbors):

```glsl
uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size; // 1.0 / resolution
  float time;      // seconds
  float _pad;
}
frame;
```

`useFrameInfo` defaults to `false`. The engine only binds `PostFrameInfo`
when you opt in, so an effect that does not use it does not have to declare
it.

**Scene depth.** Pass `inputs: {RenderInput.depth}` to the constructor and
declare a `sampler2D scene_depth` to read the scene's depth. Its red
channel is the planar view depth of the nearest opaque surface in world
units, or the camera's far depth where nothing drew. It is unfiltered float
data, so read it with `textureLod`. A `PostDepthInfo` block, bound when the
shader declares it, carries the depth range:

```glsl
uniform sampler2D scene_depth;

uniform PostDepthInfo {
  vec4 depth_params; // x far depth, y near depth
}
depth_info;

float depth = textureLod(scene_depth, v_uv, 0.0).r;
bool background = depth >= depth_info.depth_params.x * 0.999;
```

The built-in `EyeDomeLighting` effect is written this way. For normals,
shadows, or motion vectors, write a `CustomRenderPass` instead.

**Your own parameters.** Declare uniform blocks and textures and set them
by name from Dart with `setUniformBlock` / `setTexture`, exactly like
`ShaderMaterial`. The std140 packing rules are identical; see the uniform
block packing section of [`materials.md`](materials.md).

### Insertion points and the output contract

`PostEffect.insertion` selects where the effect runs:

- `PostInsertion.beforeTonemap` (the default): runs on the linear HDR scene
  color, before tone mapping. Output **linear HDR premultiplied by alpha**,
  the same contract as a material fragment shader. Values above 1.0 are
  fine; the tone curve rolls them off. This is the general-purpose slot.
- `PostInsertion.afterTonemap`: runs on the display-referred image, after
  tone mapping. Output a display color.

A simple resampling effect (like the wave example) works at either point.
Effects that produce or expect high dynamic range belong before tone
mapping.

### Wiring it up

```dart
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';

final library = await gpu.loadShaderLibraryAsync(
  await gpu.resolveShaderBundleKey('my_bundle'),
);

final effect = PostEffect(
  fragmentShader: library!['WaveFragment']!,
  insertion: PostInsertion.beforeTonemap,
  useFrameInfo: true,
)..setUniformBlockFromFloats('WaveInfo', [
    0.008, // amplitude
    24.0,  // frequency
    3.0,   // speed
    0.0,   // padding
  ]);

scene.postProcess.customEffects.add(effect);
```

The matching shader:

```glsl
uniform sampler2D input_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad0;
}
frame;

uniform WaveInfo {
  float amplitude;
  float frequency;
  float speed;
  float _pad1;
}
wave;

in vec2 v_uv;

out vec4 frag_color;

void main() {
  float offset =
      sin(v_uv.y * wave.frequency + frame.time * wave.speed) * wave.amplitude;
  frag_color = texture(input_color, vec2(v_uv.x + offset, v_uv.y));
}
```

## Custom effects: CustomRenderPass

A `CustomRenderPass` is the richer extension point: an object with a
`RenderStage` (one of the four named anchors in the pass order above), a
declared `Set<RenderInput>`, and a `RenderPassContext` that offers
`applyShader` (the same full-screen-shader step `PostEffect` runs) and
`drawObjects` (render a filtered set of nodes flat into a mask texture,
for outlines and highlights). The built-in god rays, screen-space
reflections, depth of field, and screen distortion passes are all ordinary
`CustomRenderPass`es, so anything they do, a custom one can.

Declaring a `RenderInput` (`depth`, `normals`, `velocity`, `shadowMap`) makes
the engine produce that buffer for the frame and exposes it on the context, so
a custom pass can read scene geometry, not just color:

```dart
class TintPass extends CustomRenderPass {
  TintPass(this.shader);
  final gpu.Shader shader;
  @override
  String get name => 'tint';
  @override
  RenderStage get stage => RenderStage.afterToneMapping;
  @override
  void execute(RenderPassContext context) {
    context.applyShader(shader); // reads input_color, writes the chain
  }
}

scene.addRenderPass(TintPass(shader));
```

A few things about those inputs and `applyShader`:

- **Depth is linear view-space depth**, in world units, on
  `context.sceneDepthLinear`. Read it rather than `gl_FragCoord.z`. The scene
  rasterizes with a reversed depth range and a near plane fitted to what the
  view draws (`Scene.reversedDepth`, `Scene.fitNearPlane`), so window depth
  does not match the camera's own projection matrix and changes from frame to
  frame. A material that writes its own depth to compare later (a custom
  shadow map) should compute it from the matrix both sides share, which holds
  however the view rasterizes. A `RenderView` can also turn both settings off
  for its own passes with `reversedDepth: false` and `fitNearPlane: false`
  (null by default, inheriting the scene). That view then uses the standard
  depth range and its camera's own near plane, while the main view keeps the
  fitted reversed raster.
- **Textures bound by name filter linearly by default**, except 32-bit float
  ones such as the depth buffer, which are read with nearest filtering. Pass a
  sampler in `samplers` to choose.
- **A chain pass binds `input_color` on its own.** A shader that reads no
  `input_color` still replaces the chain's color with what it draws.
- **`velocity` is there every frame** once declared, cleared where nothing
  moved, and includes skinned meshes and what an unskinned `.fmat` material's
  `vertex { }` hook moves through its parameters, even on a node that stands
  still. A hook on a skinned or instanced mesh reports only the bone or node
  motion.

### What a view draws behind the scene

`RenderView.clearColor` clears one view's scene color to a color in place of
transparent, and `RenderView.includeSkybox: false` leaves the skybox out of
that view, a minimap or an auxiliary capture say. The color is linear and
premultiplied, and it lands in the HDR scene color, so custom passes, exposure,
and tone mapping apply to it. The skybox covers it wherever the skybox draws.

`RenderView.skybox` overrides `Scene.skybox` for one view, so a backdrop can
stay on the main view without leaking into shadow or reflection captures;
`includeSkybox: false` leaves both out. Besides an environment or shader sky,
`ImageSkySource` draws a screen-space image over the viewport. Its texture is
decoded from sRGB unless `isLinear` is set, scaled by `Skybox.intensity`, and
blended premultiplied over the view's `clearColor`, so transparent pixels show
that color. It enters the HDR scene color before geometry, so `afterScene`
passes and later grading process the whole frame.

### Sub-frame samples

For exact multi-exposure effects such as motion blur, call
`context.drawLitSceneSubframes` from a `CustomRenderPass` to render the lit
scene several times in one frame at different sub-frame states:

```dart
context.drawLitSceneSubframes(
  times: const [0.0, 0.25, 0.5],
  prepare: (time) => rig.poseAt(time), // nodes, joints, material params
  onSample: (sample) {
    // Encode an accumulation pass reading sample.color (linear HDR scene
    // color) and sample.depth (linear view-space depth, same units as
    // sceneDepthLinear) before the next sample reuses those targets.
  },
);
```

The engine calls `prepare` before each sample and refreshes render items and
skinning data for the pose it leaves the scene in; it does not tick components
or animations, so apply the sample's animation state there. The sample `time`
is also the material time (`GetTime()`). Samples use the current frame's
lighting, shadows, environment, and fog, and rasterize with the camera's own
near plane rather than the main view's fitted near plane, so geometry moved
closer is not clipped by the main fit. The color and depth targets are reused
for the next sample, so copy or accumulate them inside `onSample`. After the
call the scene remains in the last `prepare` state while the main view's
render items, skinning staging, and motion history are restored.

Samples start transparent by default. Set `includeViewBackground: true` to
inherit the active view's clear color and its per-view skybox in every
exposure. An explicit `clearColor` overrides the view's clear color.
`includeSkybox` draws the active view's skybox (or `Scene.skybox` when the view
does not override one) independently.

## Limitations

- **One pass per custom effect.** Each `PostEffect` or `CustomRenderPass`
  is its own full-screen pass. Stacking many has a per-pass cost; the
  built-in suite is folded into a single resolve pass and is cheaper.
- **The first built-in effect costs more than the next.** While all of them
  are off the resolve draws with a smaller shader. Turning any one on brings in
  the code for all, about 7 ms a frame at 720p on a Raspberry Pi 5, so a low
  quality tier should turn every one off.
- **Editing a shader's contents needs a clean rebuild.** The shader build
  hook only re-runs on a manifest change, not on a content-only edit to an
  existing shader. After editing a `.frag`, remove the `.dart_tool` and
  `build` directories and run `flutter pub get` before rebuilding.

## See also

- [`materials.md`](materials.md): the custom-material (`ShaderMaterial`) workflow and the
  shared shader-bundle build steps and std140 packing rules.
- `examples/flutter_app/shaders/example_wave.frag` and the settings
  sidebar in `examples/flutter_app/lib/main.dart`: a custom effect and the
  built-in controls, end to end.
