# The verification loop in detail

The core loop, the readiness gate, and the blind-judgment rule are in `SKILL.md`. This file has the
tool table (what exists where), the settle details, and the symptom to action map.

---

## Two tooling tiers

### The dev tools (any project)

A debug build of any flutter_scene app answers `dart run flutter_scene:dev`, run from the project
directory. Nothing is added to the app. Start it once and keep it running, then use the other
commands from a second terminal. Every command takes `--json` and fails with a nonzero exit code
and an error that says what to do next.

| Command | What it does | Reach for it when |
| --- | --- | --- |
| `run -d <device>` | Runs the app (a managed `flutter run`) and stays in the foreground. | Starting a session. Keep it running. |
| `status`, `stop` | Whether an app is running and answering, and stopping it. | Before anything else, and at the end. |
| `reload`, `restart` | Hot reload or hot restart. | After an edit. Restart when state or startup changed. |
| `logs` | The tail of the app's log. `--follow`, `--grep`. | EVERY iteration, paired with a snapshot. |
| `snapshot` | The frame the view showed, as a PNG, after the engine's readiness gates. `--annotate` draws each node's box and id, `--settle` freezes time and waits for the image to stop changing, `--app` takes the whole window with its Flutter UI, `--max-size` caps the long edge. | EVERY iteration, paired with the log. |
| `tree`, `inspect <node>` | The live scene graph with ids and component types, and one node in full. | Confirming a node is in the scene, and reading its transform, bounds and components. |
| `set <node> <property> <value>` | Sets a node property or, with `--component`, a component property. | Trying a value before editing code. |
| `pause`, `resume`, `step`, `timescale` | Freezes scene time, advances it by fixed frames, or scales it. | Looking at one moment, or checking motion frame by frame. |
| `tap`, `drag`, `scroll`, `key`, `pick` | Sends input to the app, at a point or at a node, and reports what is under a pixel. | Playing the app, and checking a mechanic responds. |
| `wait node`, `gone`, `property`, `frames`, `log` | Blocks until a condition holds, with a timeout. | In place of sleeping. |
| `animation` | Every clip playing with its weight, each state machine's state, and which conditions hold for each transition out. `animation #12` keeps to one node. | A character in the wrong pose or stuck in a state. |
| `stats`, `memory` | Per-frame draw counts and CPU time, and what the engine holds. | A frame that is slow or heavier than expected. |
| `audit` | Coplanar overlaps and inverted meshes, and with `depth_conflicts` the surfaces trading pixels. | Flicker, or faces that look inside out. |
| `debug-view [id]` | Lists the debug views or switches to one. | Looking at normals, depth or a material channel, paired with `snapshot`. |
| `commands`, `call <name>` | Lists and calls the commands the app registered. | Jumping to a moment or state the app exposes. |
| `diff a.png b.png` | The fraction of pixels that changed and where. | Checking a change did something, and only what you meant. |
| `mcp` | Serves the commands above as MCP tools. | An agent that speaks MCP. |

A node is named by its id from `tree` (`#12`), its name path (`/Root/Player`), or its index path
(`@0/3`). Without the wrapper, run the app any way you like and pass its VM service URI with
`--uri`.

An app exposes its own moments and probes with `SceneDevCommands.register(SceneDevCommand('game.goto',
handler: ...))`. Registration does nothing outside debug builds, so it can stay in the code.

Pause and step hold the scene's own time, so animation, physics, particles, components and
`SceneView.onTick` follow. Game code that keeps its own clock does not.

### Editor MCP (`flutter_scene_mcp`, when connected)

The editor adds deeper render inspection on top of the dev tools. Tool names below are exact. Do not assume they exist unless
the MCP is actually connected for the current project.

| Tool | What it does | Reach for it when |
| --- | --- | --- |
| `run_project` | Launch the editor-managed Play session (a managed `flutter run`). | Starting a session under the editor. |
| `build_project` | Start the selected build config; output streams to the console. | You want a build without launching. |
| `stop_project` | Stop the running session. | Ending or restarting cleanly. |
| `hot_reload` | Hot reload the running debug session. | A Dart-only change, fastest turnaround. |
| `hot_restart` | Hot restart the session. | State or startup changed, or reload did not take. |
| `get_console` | The build/run console tail plus building/running flags. | EVERY iteration, paired with a screenshot. |
| `screenshot_viewport` | The viewport as a PNG, what the user sees. | EVERY iteration, paired with the console. |
| `describe_scene` | The scene-graph tree (ids, paths, names, component types). | Confirming a node/mesh is actually in the scene. |
| `scan_for_nans` | Capture a frame and scan every float render target for NaN/Inf in pass order. | A black or garbage frame with no error. Find where non-finite values start. |
| `scan_for_depth_conflicts` | Probe the viewport camera for surfaces that trade pixels as the camera moves (z-fighting) and list the node pairs, pixel counts, and distances. | Stripes, speckles, or a surface that looks right only from some angles. |
| `capture_render_graph` | Capture the next frame's graph with thumbnails. | You need to see intermediate buffers. |
| `list_render_passes` | The executed passes in order with CPU timings and the buffer keys each read/wrote, plus target formats and sizes. No images. | Learning which pass owns which buffer, and the key names to read. |
| `get_pass_output` | Render one captured buffer (a key like `scene_color`, `linear_depth`) as a PNG. NaN paints magenta, Inf yellow, negative blue. | Eyeballing an intermediate buffer to see which stage broke. |
| `read_pass_pixel` | One pixel's exact float RGBA from a captured buffer, with NaN/Inf flags. | Confirming an exact value (is this really 0, or NaN, or negative). |
| `list_viewport_debug_modes` | The available debug outputs (final, HDR color, linear depth, normals, AO, shadow atlas, ...) and which is active. | Seeing what debug views exist. |
| `set_viewport_debug_mode` | Render one debug output full-viewport. Set `final` to restore. | Inspecting depth/normals/AO live, paired with `screenshot_viewport`. |

Render-graph capture (`capture_render_graph`, `list_render_passes`, `get_pass_output`,
`read_pass_pixel`, `scan_for_nans`) is gated on `Scene.debugAllowRenderGraphCapture`. It is a debug
opt-in, so a release build or a scene that never armed it returns nothing. The editor arms it for you;
outside the editor, set `Scene.debugAllowRenderGraphCapture = true` and call
`Scene.captureRenderGraph(...)` directly.

---

## Settle, do not seed

Frames differ from run to run for benign reasons. That is normal, not a bug to eliminate.

- **Auto-exposure** (`Scene.autoExposure`) ramps toward the target over `speedUp`/`speedDown` seconds,
  so the first second is darker or brighter than the settled image.
- **Particles and trails** carry a random phase, so a `ParticleSystem` looks different every launch.
- **Animations** are mid-clip unless you seek them, so a screenshot lands on an arbitrary frame.
- **Image-based lighting** re-bakes after the first present on some paths, so reflections dim in for
  a frame before they are correct.

So let the scene settle before you trust a capture. Watch until the image stops changing, or advance
a fixed few frames, then screenshot. Judge the settled frame, not the first one.

**Seeding is a different job.** Strict determinism (a fixed random seed, a pinned animation time, a
frozen exposure) is what you set up for pixel-exact regression comparison, where two runs must be
byte-identical. You do not need it for ordinary observation. For "does this change look right", settle
and look. Reserve the seeding work for when you are building a golden or diffing two runs at the pixel
level.

---

## Symptom to action map

Localize before editing. Each row says what to capture first and the mistakes it usually points back
to. The mistakes are detailed in the `flutter_scene-idioms` skill's `references/traps.md`; this map
routes a symptom to the right one.

### Entirely black frame

1. Read the console FIRST. If `Flutter Scene is not ready to render. Skipping frame.` is printing, it
   is the readiness gate, not your scene. Wait for `Scene.initializeStaticResources()`. Stop here.
2. In 0.22.0 a frame that issues zero draws prints once in debug naming the likely cause (not ready,
   empty region, no views, no visible meshes, or a layer mask matching nothing). Read that line.
3. If draws are happening but the image is black, `scan_for_nans`. A NaN or Inf anywhere upstream
   collapses the final image to black, and the scan names the first offending pass. Then
   `get_pass_output` on that pass's buffer (NaN shows magenta) to confirm.
4. Common non-NaN causes: a degenerate camera (target equals position, `up` parallel to the view
   direction on a top-down camera, FOV passed in degrees not radians), `layerMask: 0`, an oversized
   environment texture that failed to allocate on the device. See traps #24 and #17.

### Washed-out, low-contrast, or too-bright color

1. `screenshot_viewport` after settling, and check whether auto-exposure has finished ramping (a
   too-bright first second is just the ramp).
2. If it persists, suspect a shader-output contract break. A custom `ShaderMaterial`/`PostEffect`/sky
   shader must output linear HDR premultiplied by alpha. Tone-mapping or gamma-encoding in the shader
   gets applied a second time by the resolve pass, giving exactly this washed-out look. See traps #38
   and the repo's `doc/materials.md`.
3. Also check for a non-color texture bound as color (a normal or metallic-roughness map without the
   right `TextureContent`), which reads wrong and distance-dependent. Trap #3.
4. Hand-packed vertex data at the wrong stride also washes out color (the color attribute lands at the
   wrong offset). `describe_scene` plus trap #18.

### See-through or inside-out faces

1. Call `scene.findInvertedMeshes()` (or check debug console output from `MeshGeometry.fromArrays`) to list single-sided meshes whose triangles oppose authored normals or whose closed solids have negative signed volume.
2. Switch to the `face_orientation` debug view (`scene.debugViewId = 'face_orientation'`, `scene.debug.view = const DebugView(channel: SurfaceDebugChannel.faceOrientation)`, or `set_viewport_debug_mode` in the editor MCP). Front faces render blue and back faces render red; any red surface the camera should see from outside is wound the wrong way.
3. Cause is almost always clockwise hand-built triangles. flutter_scene front faces wind COUNTER-CLOCKWISE (CCW) in right-handed model space, matching glTF. Reverse triangle index order around the outward normal, or pass `outwardHint` to `GeometryBuilder.addQuad`/`addTriangle`. NEVER fix orientation with a per-triangle winding flip on an imported model; that leaves normals and IBL wrong. Traps #14 and #18.
4. For an imported model that looks mirrored, check the camera is not seeing its back. A glTF front faces `+Z`. Trap #6.

### Missing or popping geometry

1. `describe_scene` to confirm the node is actually in the graph. If it is absent, it is a scene-build
   bug, not a render bug.
2. If it is present but invisible, check the layer mask (`Node.layers` is a bitmask, NOT inherited,
   and must match the view's `layerMask`; `layers = 2` means `1 << 1`, not "layer 2"). Trap #11.
3. If it appears and disappears with camera angle, the bounds do not cover the geometry (a
   caller-supplied `bounds` or `setLocalBounds` that is too small, or a swapped primitive geometry on
   an older version). Widen or omit the bounds. Traps #9 and #25.
4. A moved skinned mesh that will not move is the skinned-node transform being ignored by design; move
   the skeleton root instead. Trap #5.

### Flickering stripes or speckles where surfaces meet

1. Do not judge this from one frame. Run `scan_for_depth_conflicts` (editor MCP) or `await
   scene.probeDepthConflicts(camera: camera)` in the app; each conflict names two nodes, the pixels
   they trade, and the distance. `scene.debug.overlays.add(DebugOverlay.depthConflicts)` marks them
   live in magenta.
2. Two faces overlapping in one plane (repeated pieces longer than their spacing, overlapping patches
   at one height, a duplicated node) fight at any distance; fix the content. `scene.findCoplanarOverlaps()`
   lists the overlapping faces with the length that fixes a repeated piece.
3. An overlay meant to lie on a surface (a screen, a sign, road paint) gets `material.depthLayer = 1`.
4. Faces a few centimetres apart that fight only far away need a larger gap or a layer. The
   `depthGap` debug view shows the gap each pixel needs. See the idioms skill's
   `references/depth-and-layering.md`.
5. Re-probe until the conflict list is empty.

### A value looks numerically wrong (not visually)

Use `read_pass_pixel` on the relevant buffer to read the exact float RGBA at a coordinate, with NaN/Inf
flags. This settles "is this pixel actually 0.5, or is it NaN, or negative" without eyeballing a PNG
that the display remap has already clamped.

---

## Judgment, restated

The blind-pairwise rule from `SKILL.md` is the part most likely to be skipped, so it bears repeating
here. When you have a before and an after, put them side by side and pick the better one as a binary
A-or-B choice against a reference or the previous frame. Do not narrate a score. A solo score climbs
on its own because you are grading your own progress; a blind pick between two concrete frames does
not. Every visual review runs through a pairwise pick, including the ones that feel too obvious to
bother with.
