# Fur Strands experiment

Open **Fur Strands** in the example picker. **Comparison view** sets the reference camera and pauses the orbit. **Fur** reveals the matte sphere used to check the light direction and framing. **Coat lighting** toggles the experimental transmittance and scattering approximation. **Subpixel coverage** tests a one-pixel minimum projected ribbon width and scales its opacity by the original width divided by the expanded width.

## Alembic fixture

`silver-down.abc` is an original Blender Hair Curves swatch authored for this experiment. It contains 36,000 curves, 216,000 control points, and per-point radii. Blender 5.2.2 round-tripped the authored points and radii with zero observed error.

Run these commands from `examples/flutter_app` with Blender 5.2 or newer. The Flutter example ships the generated cache, so Blender is needed only for conversion or for rendering the reference.

```sh
dart run scene_groom:convert \
  tool/fur_strands/silver-down.abc assets/fur_strands/silver-down.strands.gz

blender -b --python-exit-code 1 --python tool/fur_strands/render_cycles.py -- \
  /tmp/fur-strands-cycles
```

The converter reads one static Alembic Curves object with per-point radii. It rotates Blender's Z-up coordinates to Y-up. The package cache contains curve offsets, centerline points, radii, and directional optical depth. The loader submits the converted centerlines as `StrandGeometry`. Scene expands their corner vertices into camera-facing ribbons with a physical material. The example uses radial normals for the sphere.

## Matched reference

![Flutter Scene baseline, experimental coat lighting, and Blender Cycles rendering the identical Alembic groom](comparison.webp)

Both use the same half-float EXR studio, orthographic framing, and exposure. Cycles uses native curve primitives and the Principled Hair material. Both Flutter Scene views use the imported strand widths. The one-pixel coverage experiment is disabled for this comparison.

## Coat lighting

The converter deposits segment area into three small density grids aligned with the key, rim, and fill lobes of the studio map. It integrates each grid toward its light and stores an optical depth for each strand point. The shader uses that depth to attenuate local lighting and add a broad, colored scattering term. This is a fixed-light approximation for the static swatch. Moving fur or lights would require updating the density or transmittance as they move.

## Subpixel experiment

[Compare the 320 × 320 captures.](subpixel-coverage.webp) Across nine closely spaced camera poses, the mean absolute consecutive-frame luminance change within the swatch went from 0.01342 to 0.01031. Mean swatch luminance went from 0.123 to 0.133.

## Where this could live

The native `StrandGeometry` path builds indexed ribbon corner buffers and expands the corners in the vertex shader. Materials can opt into viewport-aware minimum width and nodes can supply optional distance-based density levels. A future coat-lighting pass could update directional transmittance and approximate scattering for a moving groom. Alembic conversion stays in offline tooling.

## Little Ice Cove

Pick **Little Ice Cove** for a ten-second loop with Pip the penguin chick and Nori the seal pup. Pip takes alternating planted steps before flapping a greeting. Nori rises through the center pool, sending out short-lived water sheets, airborne droplets, and surface wakes. The camera pushes in as Pip looks over. Nori waves and dives as the loop resets. Snow falls in world space, water moves around the island, and ice floes drift and tilt.

The cove uses weighted strand visibility for its main coats and supports native ribbons for Nori. Nori's Alembic groom shares a sculpt with the eye and mouth exclusions. Guide-generated foreflipper layers use strand and card LODs. **Fiber shading** switches between the surface and tangent-based lighting responses, **Coat lighting** toggles the baked transmittance and scattering approximation, and **Subpixel coverage** toggles the minimum ribbon width. The scene uses PBR Neutral tone mapping, low-resolution ground-truth ambient occlusion, bloom, cool color grading, and distance fog.

Switch to **Penguin close-up** for the footwork and flaps. Drag or use the arrow keys to orbit. Press Space or the playback button to pause.

```sh
flutter run -d macos --enable-flutter-gpu --dart-define="EXAMPLE=Little Ice Cove"
```

![Little Ice Cove animation with a penguin chick and an Alembic-groomed seal pup](little-ice-cove.webp)

![Close-up of Pip waddling and flapping with skinned fur](penguin-close-up.webp)


## StrandGeometry in motion

![Pip and Nori with previous ribbons and native StrandGeometry](strand-geometry-motion.webp)

The two views use matched camera poses, animation times, lighting, and source grooms. The legacy example authored width in world units, so the demo uses `StrandRadiusSpace.world` to preserve the same widths. The native path faces the active view and computes the subpixel width using each point’s projection. The comparison keeps the groom density fixed. Distance LOD is an optional engine feature.


## Matched penguin cheek

![Pip's cheek with the previous Flutter Scene material, fiber shading, and Cycles using the same groom](penguin-cheek-comparison.webp)

The archived comparison uses the [previous penguin model and groom](https://github.com/flowhorn/flutter_scene/tree/ec8055d23392597a3ac0a0f330ffd2e40603d6c4/examples/flutter_app) in the rest pose. All three views use the same centerline points, radii, per-strand pigment, skin and undercoat meshes, orthographic camera, and EXR studio at unit strength. The close-up isolates the coat from the rest of the cove and uses the studio as the only light. Both Flutter Scene panels use identical ribbons, coat lighting enabled, and the width floor disabled. The left panel is the original capture. The center panel uses the fiber shading hooks and the same byte-identical export. Cycles uses native curves and Principled Hair, with a diffuse material on the shared substrate meshes.

The cove now shares the studio key and rim directions between the skin, the undercoat, the strands, and the directional-depth bake. The scene's directional light follows the same key axis. Optical depth is still sampled in the rest pose.

To reproduce the archived figure, run the capture target from the revision linked above. To compare the current groom, follow the same steps on this revision. From `examples/flutter_app`, run the target and pass the temporary directory printed in the console to Blender.

```sh
flutter run -d macos --enable-flutter-gpu -t tool/fur_strands/penguin_cheek.dart

blender -b --python-exit-code 1 --python tool/fur_strands/render_penguin_cheek.py -- \
  "CAPTURE_DIRECTORY"
```

The Flutter target writes the current shader with its fiber shading toggle off and on, a control with the original undercoat and skin directions, and the exact geometry and camera fixture for Blender. The Cycles script checks the curve point and radius readback before rendering.


### Fiber shading

The strand material opts into the renderer’s `fiber_lighting: true` mode and supplies pigment, ribbon coverage, and the coat visibility baked in the rest pose. The renderer approximates two fiber lobes with the skinned world-space tangent. Reflection uses the light color and transmission filters the light through the authored pigment. The direct-light hook uses Scene's light falloff and shadow visibility. The environment samples use Scene's prefiltered HDR radiance, environment intensity, and rotation. The world-space tangent comes from the same skinning as the centerline.

This is a real-time material experiment on the existing ribbon geometry. The coat transmittance bake stays in the rest pose. The material uses the approximate two-lobe approach described in [Practical Real-Time Hair Rendering and Shading](https://shaderwrangler.com/publications/hairsketch/) and the reflection and transmission behavior described in [Light Scattering from Human Hair Fibers](https://graphics.stanford.edu/papers/hair/).

## Full-density cove study

Little Ice Cove starts with the full groom assets and an adaptive draw budget. Pick **Pip close-up** or
**Nori close-up**, use **Slow turn**, and change **Density** to compare
nested subsets with the same strand widths and animation. Nori selects
12,000, 18,000, or 36,000 curves per imported patch. Pip uses 56%, 78%,
or 100% of the generated curves. The original-density control matches
the earlier draw counts using the current groom's stable ordering.

**Posed shadows** toggles the new directional opacity atlas against the
previous bake. **Cylinder shading** compares the new fiber lobes with the
previous approximation. **Adaptive LOD** applies a screen-size strand budget with partial coverage
compensation and a lower atlas update cadence in the wide view. Switch it
off for a matched density test. **Stochastic coverage** compares hashed transparency with
alpha-to-coverage. The cove defaults to MSAA with alpha-to-coverage.
Enable **Temporal AA** to exercise strand motion vectors and compare
coverage modes under temporal reconstruction.

For a converter input that provides them, the optional
`--metadata path/to/groom.json` sidecar writes stable IDs, root UVs,
guide links, and group IDs alongside the existing packed strand cache.
The example can load that sidecar with `loadFurStrandMetadata` and pass it to
`strandGeometry`.

For USD, run `scene_groom:convert` with a Blender build that includes OpenUSD. The converter samples linear or non-periodic cubic BasisCurves
(Bézier, B-spline, or Catmull–Rom), converts widths to radii, and respects
stage units and up axis. The packed cache stores centerlines and radii.
Export oriented USD ribbons as mesh cards to retain authored orientation.
Bake nonuniform scale and shear before conversion.

```sh
dart run scene_groom:convert \
  tapered-groom.usda groom.strands.gz --prim /Study/Tapered --metadata groom.groom.json
blender -b --python-exit-code 1 --python test_usd_groom.py
```

The fixture covers a two-span cubic taper, varying widths, a scaled
Z-up stage, stable IDs, and a separate oriented curve that the converter
rejects with a diagnostic. Use `--time` to select an authored time sample.

## Skinned groom binding on Metal

From `examples/flutter_app`, run
`flutter run -d macos --enable-flutter-gpu --dart-define="EXAMPLE=Groom Binding"`.

The two swatches share the substrate mesh, groom centerlines, and animation.
The left uses a prepared `GroomBinding` with native skinned ribbons. The
right can switch between rigid ribbons (matched material) and rigid weighted
visibility (its own fiber-lighting path). The camera starts still so exposed
substrate and detached roots on the right can be attributed to the bend.
Enable **Slow orbit** to inspect the silhouette. This capture checks
deformation and coverage. Timing GPU work requires a separate Metal trace.

To reproduce the separate Cycles density swatches using the same stable
Alembic curve subsets, run `render_cycles.py -- OUTPUT --density-study`.

[View the Cycles swatches.](cycles-density-study.png)

[Watch the matched Metal comparison.](cove-density-posed-shadows.webp)

## Nori’s splash and the character eyes

Nori's Alembic coat fits the upright sculpt. The eye and mouth exclusions
are sampled along the strand segments. Both characters have shaded pupils,
striated irises, and small corneal catchlights. Pip's eyes turn toward the
splash. Nori's guide-generated foreflipper layers use strand and card LODs.

The splash is deterministic when the viewer scrubs the animation. Mesh
sheets crest briefly at the waterline, droplets follow ballistic paths,
and expanding broken wakes fade across the surface.

![Nori breaking the surface on Metal](nori-splash-metal.webp)

[Watch Nori rise, splash, and wave.](nori-splash-motion.webp)

### Wet coat and face shadows

Nori's denser undercoat adds 15,267 short fibers from a second fit of the source groom.
The weighted visibility renderer interpolates toward an authored wet pose
as she rises, pulling the tips into small clumps and flattening the loft.
The lower coat darkens more than the crown as it emerges. The face receives
soft directional shadows from the same layered opacity atlas as the fibers.

Select **Nori close-up** for the **Wet coat** and **Face shadows** controls.
Use the default weighted visibility path for the wet shape. The native
ribbon control shows the dry centerlines and still shares the face shadow
receiver.

[Watch the wet coat as Nori emerges and dries.](nori-wet-fur-motion.webp)


### Metal timing

Median of 26 measured frames per variant after eight warm-up frames.
Captured at 960 × 720 with MSAA on an Apple M1 Pro using the debug app.
Frame time includes updating the pose, rendering an offscreen frame, and
reading back RGBA. The engine's indexed-vertex counter covers all passes.
These are capture timings. Live frame rate and GPU pass timings require
a separate profile.

| Wide view | Frame and readback | Pose update | Draw indices and vertices |
|---|---:|---:|---:|
| Full density with posed shadows | 118.2 ms | 6.36 ms | 8.81 M |
| Adaptive density with posed shadows | 56.5 ms | 2.76 ms | 4.17 M |
| Full density with baked shadows | 104.8 ms | 0.16 ms | 8.81 M |
| Strands hidden | 27.4 ms | 3.73 ms | 1.04 M |

A dedicated hair visibility buffer and bounded shading work would address
the dominant cost in this comparison. MachineGames' shipped pipeline culls
segments, applies a screen-area budget, and separates visibility, shading,
and composition. A short coat can also use an authored undercoat with
sparser strands for the silhouette and face detail.

[MachineGames SIGGRAPH 2025 slides.](https://advances.realtimerendering.com/s2025/content/Strand%20Hair%20in%20IJGC%20-%20Final%20Slides%20%28Post-Conference%29.pdf)

## Short fur on Nori's cheek

In **Nori close-up** with MSAA, compare **Original ribbons**, **Volume
undercoat**, and **Volume + guard hairs**. The prototype replaces a feathered
patch of the dense cheek groom. The undercoat integrates a shaped density
field over seven samples, clipped by the scene's opaque depth. The guard pass
rasterizes a sparse sample of the fitted Alembic strands into a
coverage-and-tangent buffer, then shades the accumulated coverage in the
composite. The maximum visibility target dimension is 384 pixels and the
guard draw is capped at 1,600 segments. The current effect uses a rigid round
substrate and a single directional lighting approximation.

[Watch the matched Metal comparison.](nori-cheek-undercoat.webp)

In a 960 × 720 Apple M1 Pro debug capture, the 18 interleaved samples per
mode had median frame-and-readback times of 156.9 ms for the original
ribbons, 163.5 ms for the volume, and 168.6 ms for volume plus guards.
The render counters dropped from 8.49 M to 8.45 M total submitted draw
elements with both prototype passes enabled. The small patch saved little
scene geometry, while the resolve still ran across the view. The feathered
patch is visible during the turn. The cove keeps this as a comparison
control. These are offscreen capture times, including RGBA readback.

### Alternative references

- [Three.js shells-and-fins implementation](https://github.com/piellardj/fur-threejs)
  uses layered coverage with controls for length, thickness, flow and
  pattern. This provides a useful baseline for a directional plush coat.
- [Babylon.js fur example](https://www.babylonjs.com/Demos/Fur/source/)
  exposes a small shell count and texture, useful for an inexpensive
  short-pile test.
- [Weta Digital's Meerkat breakdown](https://www.unrealengine.com/spotlights/behind-the-scenes-on-weta-digital-s-real-time-hair-and-fur-short-meerkat)
  shows the artist-authored groom and Alembic workflow for a hero character.


## Nori cheek lighting on Metal

![Nori's cheek with scalar fill on Metal, with directional HDRI and coat scattering on Metal, and in Cycles](nori-cheek-lighting-comparison.webp)

The two Metal panels use the same revised Nori groom and offscreen MSAA.
The exact exported curve positions, radii, and pigment match the data used
to build the native Blender hair curves. The 1120 × 1120 panels share an
orthographic camera, `studio.exr` at 0.76 intensity, and a directional key
with intensity 0.86 and linear tint (1, 0.95, 0.89). The legacy fill is
0.302, the luminance of the HDRI's mean diffuse contribution. The new
path uses the scene's directional diffuse irradiance and sets
`multipleScatteringStrength` to 0.85. Cycles uses Principled Hair at 48
samples with denoising.

The new Metal path captures the cool shadow gradient on the right cheek.
Cycles blends the individual fibers more softly. Their lighting models
evaluate the same source rig differently, including how light travels
between strands and how much it spreads along a fiber.


## Shared cylinder fiber shading on Metal

![Matched slow turns of Nori with the original weighted-strand sheen and shared cylinder fiber shading](nori-shared-fiber-metal-turn.webp)

`scene_world_3d` uses the same direct-light reflection, transmission and internal
reflection lobes in weighted strand visibility and the physical .fmat cylinder
mode. `StrandFiberMaterial` sets the profile on a weighted pass or an individual
groom. The renderer retains the previous shading as the default for a pass with
no fiber material. Both cove modes use the same Nori profile.

The turn compares the two weighted-material paths with the same 98,313 curves,
camera, directional key, environment, coat scattering, and 960 × 960 MSAA
targets. The shared lobes change the highlights as the cheek turns. Averaging the broad
undercoat response over the root tangent plane keeps the coat full and avoids
the dark, stubbly result of shading the weighted pass with the cylinder lobes
alone.

| GPU active time per scene render | Median | 95th percentile |
| --- | ---: | ---: |
| Previous weighted strand shading | 9.27 ms | 9.96 ms |
| Shared cylinder fiber shading | 9.92 ms | 10.62 ms |

The median difference is 0.65 ms (+7.1%) on an Apple M1 Pro. Each path
has 48 warmed frames at 24 matched camera angles, interleaved in opposite
orders. The macOS debug capture uses Metal command-buffer start/end timestamps
after completion. GPU active time is the union of the 12 command-buffer
execution intervals submitted by each `Scene.render`. Screenshot compositing,
readback, CPU submission time, and application presentation are outside this
measurement. [Per-frame samples](nori-shared-fiber-metal-timing.csv).


## Two-layer strand resolve on Metal

![Matched turns of Nori with one weighted layer and two depth layers](nori-layered-strands-metal-turn.webp)

In Little Ice Cove, select **Nori close-up** and toggle **Seal two-layer
resolve** with **Seal ribbons** off. On a `StrandVisibilityPass`, a positive
`frontLayerThickness` selects the two-layer path. Nori uses 0.022 world units.
One depth prepass finds the nearest covered fiber across all groom groups.
The existing shading draw splits its optical thickness between the two
layers and the resolve composites front over rear. Both layers use the
same shared fiber lighting and remain weighted approximations within
each layer. The front layer supplies strand motion and depth for TAA.

The matched turn uses the same 98,313 curves, camera, lighting, and
960 × 960 MSAA targets. The outer fibers are a little clearer at the
backlit edge and upper cheek. The broad shading is similar.

| GPU active time per scene render | Median | 95th percentile |
| --- | ---: | ---: |
| Current single-layer resolve | 10.04 ms | 10.56 ms |
| Two-layer resolve | 12.59 ms | 13.40 ms |

The median difference is 2.55 ms (+25.4%) on an Apple M1 Pro. Each
mode has 48 warmed frames at 24 matched camera angles, interleaved in
opposite orders. The macOS debug capture uses completed Metal command-buffer
timestamps. GPU active time is the union of the command-buffer execution
intervals submitted by each `Scene.render`. The single-layer and two-layer
paths submitted 12 and 13 buffers per frame respectively. CPU time,
presentation, and screenshot readback are outside the measurement.
[Per-frame samples](nori-layered-strands-metal-timing.csv).
