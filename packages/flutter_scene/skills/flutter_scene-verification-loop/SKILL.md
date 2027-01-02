---
name: flutter_scene-verification-loop
version: 9
description: Close the visual-iteration loop when building or debugging a flutter_scene 3D app so you see your own output and self-correct. Use whenever a change affects what renders (geometry, materials, lighting, shaders, post-processing) or a frame looks wrong (black, washed-out, see-through, missing geometry).
---

# Verifying flutter_scene visually

flutter_scene renders 3D. A rendering change you cannot see is a guess, and guessing at pixels is the single biggest waste of iterations. The highest-value habit is a closed visual loop plus judgment that does not drift. This skill is that loop.

**The one thing to internalize: run it, let it settle, look at the frame AND the console, localize before you edit, repeat.** Do not change code off a hypothesis you did not confirm from the actual output.

## The loop

1. **Run.** Launch the app with `dart run flutter_scene:dev run -d <device>` from the project directory and leave it running (it wraps `flutter run`, adds `--enable-flutter-gpu` on native targets, and lets the other `flutter_scene:dev` commands find the app). Plain `flutter run --enable-flutter-gpu` works too; pass its VM service URI to each command with `--uri`. Where the editor MCP is connected, `run_project` launches the managed session instead.
2. **Settle.** A live frame is a moving target. Auto-exposure is still ramping, particles have a random phase, an animation is mid-clip, IBL re-bakes after the first present. Let the scene reach steady state (a few frames, or until the image stops changing) before you trust a capture. Do not screenshot the first frame and reason from it. `dart run flutter_scene:dev snapshot` waits for the engine's readiness gates before it captures, and `--settle` also freezes scene time and renders until the image stops changing.
3. **Capture the frame AND read the console.** A screenshot alone hides errors that print; the console alone hides wrong pixels. Take both every time. The pair is `dart run flutter_scene:dev snapshot --annotate` plus `dart run flutter_scene:dev logs`; with the editor MCP it is `screenshot_viewport` plus `get_console`.
4. **Localize before editing.** When something is wrong, find where it goes wrong before you touch code. Read an intermediate buffer, read a single pixel's exact value, or scan for non-finite values. A NaN or Inf propagates silently into black or garbage downstream, so the first pass that produced it is the culprit, not the pass where you see the black. `references/loop.md` has the tool table and a symptom to action map.
5. **Correct, repeat.** Make one change, run the loop again. One change per iteration keeps cause and effect legible.

## Flicker needs motion, not a screenshot

Two surfaces that overlap in one plane trade pixels as the camera moves (z-fighting), and any single frame can look right. Wherever surfaces meet or lie on each other (paint on a road, a screen on a wall, barriers along a track, overlapping tiles), prove the scene clean with a number: `await scene.probeDepthConflicts(camera: camera)` from each camera the app uses, driving `report.conflicts` to empty (each entry names the two nodes, the pixels they trade, and the distance). `scene.debug.overlays.add(DebugOverlay.depthConflicts)` shows the same live in magenta, and the editor MCP's `scan_for_depth_conflicts` runs the probe for you. Without either, compare two frames a few centimetres of camera motion apart.

## Check procedural winding before tuning lighting

An inside-out procedural mesh can look shaded or hollow from the wrong side, which is easy to misread as a lighting or material issue. When you build custom meshes, check `scene.findInvertedMeshes()` (and watch debug logs from `MeshGeometry.fromArrays`) to catch triangles opposing authored normals or negative-volume closed solids. For open shells or visual confirmation, switch to `scene.debugViewId = 'face_orientation'` (`SurfaceDebugChannel.faceOrientation`), where front faces render blue and back faces render red.

## The readiness gate (do not debug through it)

Rendering is gated on `Scene.initializeStaticResources()`. Until that Future completes, every frame is skipped and the engine prints exactly:

```
Flutter Scene is not ready to render. Skipping frame.
```

If you see that line, the scene is not broken, it is not ready. Wait for readiness (build geometry and materials inside `initializeStaticResources().then(...)`, gate the widget on `Scene.isReadyToRender`) before you diagnose anything else. A black frame while that line prints is the gate, not your code.

A second, quieter gate: the shaders behind `PhysicallyBasedMaterial` extensions (clearcoat, sheen, transmission, and the rest) and `ShadowCatcherMaterial` load on first use, and the scene holds its previous frame (or draws nothing, before its first) until they land. Await `Scene.preload()` before a capture so it shows the scene as it now is.

## Judge blind, never self-score (the load-bearing rule)

When deciding whether a change improved the look, **do not assign the frame a quality score.** Self-assigned scores drift upward, because the model is grading its own trajectory and wants to have made progress. That drift is how a session convinces itself a regression is an improvement.

Instead, **compare two frames and return a binary pick.** Put the new frame next to a reference (a known-good target) or the previous frame, and answer only "which of these two is better", A or B. No number, no "8/10", no "looks pretty good now". A blind pairwise pick does not inflate the way a solo score does. This applies to every visual review, including the ones that feel obvious.

If you have no reference at all, say so and describe the concrete difference between the two frames (this one is brighter here, that one has an artifact there) rather than inventing a score.

## Empirical verification rules

These rules prevent false diagnoses, hollow passes, and measurement traps during visual iteration:

1. **Liveness before ablation.** A negative result is evidence only if the removed or modified term was actually live in the draw pass. Diff pixels for liveness before trusting an ablation.
2. **Tools must fail loud on empty measurements.** A tool that measures an empty population, zero pixels, or non-finite data must fail loud rather than returning a default passing number.
3. **Population discipline.** Always quote the population window, crop rectangle, brightness threshold, and rendering resolution beside any color or lighting figure.
4. **Baselines expire quickly.** Two captures taken hours apart in a changing tree reflect multiple edits; isolate paired A/B captures with temporary snapshots or git worktrees.
5. **Look at the raw frame before quoting numbers.** Inspect the actual captured frame before taking numbers off it; metrics can yield valid-looking numbers on corrupt frames.
6. **Negative control requirement.** A metric that returns the same score for positive and negative control populations cannot serve as evidence for either.
7. **Explanations are hypotheses, not evidence.** Before adopting an explanatory mechanism, identify the specific numerical observation that would differ if the mechanism were false.
8. **Attribution must reach the triangle.** When diagnosing geometry defects, trace down to the specific triangle indices and edge lengths rather than stopping at the mesh component.
9. **Symmetric domain clamping.** Clamping parametric lookup domains must be verified at both boundaries, and derived slope or heading accessors must clamp both sample points.
10. **Multi-band octave tables for tiling.** Two-band ratios like `hf/lf` are blind to regular mid-frequency patterns; inspect multi-octave energy tables to detect periodic tiling.
11. **Physical discrimination over naming.** A class-discriminating physical observation (such as missing shadow terminators) outranks code comments or variable names.
12. **Grazing light terminator crossing.** Under low-angle grazing lighting, prioritize terminator-crossing fractions over slope RMS to detect normal map over-amplification.
13. **Resolution scaling.** High-frequency energy (`hf/lf`) and relative contrast scale with resolution; compare them only at equal pixel resolutions.
14. **Paired capture isolation.** Snapshot source files or freeze environment state when capturing before/after pairs so background modifications cannot corrupt the comparison.

## Be honest about tooling

Two tiers exist, and you should know which one you are holding.

**`dart run flutter_scene:dev`, in any project.** A debug build of any flutter_scene app answers it with no code added. It captures the frame the app showed (`snapshot`, with `--annotate` drawing each node's box and id), prints the live scene graph (`tree`, `inspect`), changes it (`set`), freezes and steps time (`pause`, `step`, `timescale`), sends taps, drags and keys (`tap`, `drag`, `key`), blocks until something is true (`wait`), reads render stats, what plays and why, and the depth and winding audits (`stats`, `animation`, `audit`), switches debug views (`debug-view`), and calls commands the app registered with `SceneDevCommands.register` (`commands`, `call`). Every command takes `--json`, and `dart run flutter_scene:dev mcp` serves them as MCP tools. `references/loop.md` has the table.

**The editor MCP (`flutter_scene_mcp`), when connected.** It adds the render graph tools, NaN scans, per-pass images and per-pixel readback. Do not assume those exist unless the MCP is connected for the current project.

Release and profile builds carry neither. Do not claim a capability you cannot reach in the current project.

## More depth

- `references/loop.md` for the dev tool and editor MCP tables, the symptom to action map (black frame, washed-out, see-through, missing geometry), and the settle details.
- The `flutter_scene-idioms` skill (`references/traps.md`) for the underlying mistakes each symptom points back to (wrong vertex layout, hand-rolled winding flip, transform-in-place, the blank-frame causes).
