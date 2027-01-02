## Unreleased

* `AnimationGraphComponent` plays an `AnimationGraph`, a tree of nodes that reads typed `AnimationNumber`, `AnimationBoolean` and `AnimationTrigger` parameters. Nodes are clips, `AnimationBlendSpace1D` and `AnimationBlendSpace2D` with clips kept in step, layers, additive motion, one shots, speed, and `AnimationStateMachineNode`, whose states hold trees of their own.
* `TwoBoneIkComponent` bends a limb to reach a point or a node, and `LookAtComponent` turns a bone toward one within limits. Both run after the animations, as `PoseModifierComponent`s, which an app can extend.
* `AnimationRetargeter` plays a clip authored on one skeleton on another with different bone names, proportions and rest orientations. `RetargetRig` maps humanoid bones onto `HumanoidBone` slots by name.
* `SceneTimeline` writes a sequence in code, from camera paths, node transforms, clips, and any number, vector or color such as a material's.
* `SequenceDirectorComponent.clock` moves a sequence by something other than time, forward and back. `ScrollSequenceClock` follows a `ScrollController`, `AnimationSequenceClock` a Flutter animation, and `ManualSequenceClock` stands where it is put.
* `AnimationClip.crossFadeTo` and `fadeTo` cross-fade clips, `AnimationClip.layer` stacks them, and `AnimationClip.additive` plays one on top of the others.
* `AnimationMask` takes a weight for each node, `AnimationMask.subtree(feather:)` softens the edge between two parts of a body, and `&` combines two masks.
* Fix three or more rotations blending to a different pose depending on the order their clips were made in, two half-weight scales multiplying to more than either, and a cross-fade that interrupts another dipping toward the rest pose.
* `AnimationStateMachineComponent` plays through the same graph. A state entered again while it fades out no longer jumps.
* `dart run flutter_scene:dev animation` reports what plays, the state each machine is in, and which conditions hold for each way out.
* A perspective view no longer draws what its large opaque meshes hide. Walls, floors and other big occluders are drawn into a small depth image on the CPU each frame and whole groups of meshes behind them are skipped, which takes about 40% off the script time of a frame inside a building of ten thousand moving objects on the web. A view with nothing to hide behind stops asking.
* On the web the batching and occlusion code is a deferred library fetched when a scene first holds 64 meshes, and `--dart-define=flutter_scene.scene_scale=false` builds an app without it.
* Meshes that hold still are batched on their own. About half a second after they settle, opaque `PhysicallyBasedMaterial` and `UnlitMaterial` meshes that share a material are merged into shared world-space buffers and drawn as one, and the batch comes apart the moment one of them moves, hides or changes. Ten thousand different static meshes cost about a twentieth of the script time a frame they did on the web, and ten thousand copies of one mesh about a tenth, for a copy of their vertices in memory.
* `Scene.sectionCapMaterial` fills the faces the scene's clip planes and section box cut through closed meshes, so a sectioned model reads as solid. `Material.capsSections` leaves a material's meshes out.
* `MeshEdges` draws lines along a mesh's crease and boundary edges. Pass one to `SceneMesh.edges`, or add `MeshEdges.primitiveFor(geometry)` to a `Mesh`.
* `Scene.clipPlanes` and `Scene.sectionBox` cut the scene at up to six planes and an oriented `SectionBox`. The color, depth, shadow, velocity and outline passes, culling and raycasts all honor the cut. `Material.clipPlanes` and `Material.sectionBox` cut one material's draws, and `Material.clipsToScene` keeps one whole. `raycastNode` and `raycastNodeAll` take `clipPlanes` and `sectionBox`.
* Scene raycasts (`Scene.raycast`, `raycastNode`, `raycastNodeAll`) search a dense mesh through a triangle tree built on its first cast, with the same hits as before. Casting at a 120,000 triangle model is about 25 times faster, and 50 times for the nearest hit alone.
* `AnimationPlayerComponent` plays a node's clips, with `play(name, fadeDuration:)` to crossfade, an `events` stream of timeline markers and `bindingDiagnostics` for tracks that found no target.
* `AnimationStateMachineComponent` drives clips from bool, number and trigger parameters through states and transitions held as scene data.
* An animation can drive a component property, a material property or a node's visibility, as well as transforms and morph weights.
* `AnimationClip.loopBehavior` adds ping-pong playback, and `AnimationClip.addEventListener` reports each `AnimationEventMarker` the playhead crosses.
* BREAKING: `fscene.dart` drops `AnimationSpec`, `AnimationChannelSpec`, `AnimationPathChannelSpec` and `AnimationProperty` for the clip resources of `.fscene` version 7. Version 6 files migrate on read.
* Animation sources that drive the same node are blended, where the last to run used to win. `layer` and `weight` on `AnimationPlayerComponent` and `AnimationStateMachineComponent` let one take nodes over from another and hand them back.
* `SceneCapture` renders a scene frame by frame on a fixed step and returns each frame's pixels, the same every run, with `subframes` and `shutter` for motion blur.
* `Scene.elapsedSeconds` is the scene's own clock, the sum of its ticks. Shader time, film grain, auto exposure and sky and render texture refresh follow it, so a scene stepped with `Scene.update` is drawn the same whatever the wall clock says.
* `SequenceDirectorComponent` plays sequences, timelines of keys, clips, nested sequences, camera cuts and markers, on the nodes their roles are bound to. `play`, `seek`, `skipToEnd` and `stop` with a fade, an `events` stream, and hold and branch markers.
* A component that implements `SequenceTimeDriven` can be placed on a sequence's timeline and is posed at the time the sequence gives it.
* `fscene.dart` exports `SequenceResource` and the types it is made of, with `resolveSequenceTimes` and `validateSequence`.
* `layer` and `weight` of `AnimationPlayerComponent` and `AnimationStateMachineComponent` are scene data.
* `PointsComponent` draws a `PointCloud` as a quad per point, so points have a real size on every backend, in logical pixels or in world units, as discs, squares or images (`PointsMaterial`), each in its own color.
* A cloud built with `PointCloud.organize` is sorted into chunks that cull against the view, thin with distance and share `PointsComponent.pointBudget`, so a cloud of ten million points holds an interactive rate, and it uploads over several frames.
* `EyeDomeLighting` is a post effect that shades from depth alone, which gives an unlit point cloud its shape. `Scene.preload(points: true)` loads the point and eye-dome shaders up front.
* A `PostEffect` reads the scene's depth with `inputs: {RenderInput.depth}`.
* `Scene.pick` finds what a view shows under a position from GPU id images, without blocking. It names the point of a `PointCloud` or the splat of a `GaussianSplats` set that a ray cannot hit, and the node of a mesh.
* `GaussianSplats` loads SPZ, compressed PLY, SOG and glTF `KHR_gaussian_splatting` files, told apart by their leading bytes. `colorSpace` is nullable now and follows what the file states.
* `GaussianSplats.passesFromAsset` and `passesFromBytes` load a capture in two passes, and `SplatComponent.fromPasses` draws the coarse one while the rest decodes.
* `SplatComponent.maxSplats` and `lodPixelSize` draw fewer splats, the largest and most opaque first. A loaded set's `data` is now in that order, not the file's.
* A selected `SplatComponent` outlines the solid part of its splats, where it used to outline their quads.
* `DrawList2D.drawPath` and `drawCanvasPath` with `smoothEdges` smooth strokes as well as fills, keep a shape its size, and blend each sample once where it overlaps itself.
* `Scene.canvasMultisampling` turns off the overlay canvas's 4x multisampling, for devices where it costs more than it smooths.
* `DrawList2D.saveLayer` textures are sized in 64 pixel steps and kept through size changes, so an animating layer stops reallocating.
* A `saveLayer` too large for the device, or one it cannot allocate, draws its content without the layer instead of throwing.
* Fills draw a quad or cubic that stays within 1/16 of a pixel of its chord as one segment.
* `CanvasPath.getBounds` keeps its result until the path changes.
* A list holds 32767 overdraw-prevented draws, down from 65535.
* `DrawList2DComponent` flattens curves and keeps its thinnest strokes a device pixel wide at the display's pixel ratio, and records again when the ratio changes.
* `Scene.renderQuality` scales to the device more fully. With `adaptive` on and no `tier` set, the governor now moves in both directions, steps in proportion to the overrun, and lowers the tier once render scale reaches `tierStepRenderScale`, so effects go before resolution bottoms out. `changes` notifies when the effective tier or scale moves, `tier.pick(low:, medium:, high:)` reads a per-tier value, `maxPixelRatio` caps a dense display, and `lastDecision` says what it did, and `RenderStats.framesPerSecond` gives the rate over about the last second, starting over when quality changes.
* Fix adaptive quality reading a `SceneView.maxFrameRate` cap as a permanent overrun, and measuring during warm-up, loading, the first window after a resume and on-demand idle gaps.
* Adaptive quality decides about once a second on a slow device instead of every 30 frames, treats a run of very slow frames as slow instead of paused, and cannot lower quality during the first two seconds of running or in a window that built a pipeline.
* Fix translucent strokes drawn one after another in a world `CanvasLayer` not blending where they cross.
* The final resolve pass uses a plain shader when no grading, LUT, vignette, grain, chromatic aberration or bloom is on, about a third of the cost on a weak GPU with the same output. On the web the full one is fetched when a scene first turns one of them on, 9 KB gzip off a page without.
* Fix a `CanvasGradient` stop brighter than 1 wrapping to another hue. It now bakes as full brightness.
* Fix a `CanvasLayer` under a hidden node still drawing.
* `Scene.timeScale` slows or stops the scene's own tick, for slow motion and hit stop, and `Scene.maxTickDelta` (0.25 s) bounds one step after a hitch.
* `SceneView` stops ticking while the app is in the background and resumes without a time jump. `pauseWhenBackgrounded: false` keeps it running.
* `dart run flutter_scene:dev quality` reads and sets the quality state, and the dev service also runs in a profile build made with `--dart-define=flutter_scene.dev_service=true`.
* The game kit gains a motion toolkit that runs on scene time. `Ease` has the standard easing curves plus cubic Bezier, steps and combinators, `Spring`, `Spring2`, `Spring3` and `SpringRotation` are exact damped springs set by a response time and damping ratio, `Timeline` sequences callbacks, tweens and staggers and can seek, and `Wiggle`, `damp`, `remap`, `smoothstep` and `pingPong` cover the small things.
* `CanvasPath.arcTo`, `addArc`, `addOval` and `addCircle` draw exact arcs, for rings and radial shapes.
* `CanvasPath.addTrimmed` appends the part of a path between two distances, to draw a stroke on, and `addDashed` a dashed copy. `length`, `contourLength`, `pointAt` and `tangentAt` measure a path and follow it.
* `CanvasPath.addText` and `addGlyph` append a text layout's glyph outlines where `drawText` draws them, to stroke, trim or clip by lettering.
* `ModelViewer` shows one model with no setup. `ModelViewer.asset`, `.network` and `.memory` load it, and it frames the model once, orbits it, draws only when something changes, and leaves a scrolling page its scroll. `ModelHotspot` pins widgets to the model, `ModelViewerController` moves the camera to a `ModelView`, picks variants and clips, and captures a still, and `groundShadow` adds a soft shadow. See [model_viewer.md](https://github.com/bdero/flutter_scene/blob/master/doc/model_viewer.md).
* `OrbitCameraController` gains goal accessors, `moveTo` and `jumpTo`, azimuth limits, `frameToFit` (which honors field of view and aspect), auto-rotate, keyboard orbit, and a `changes` listenable. It keeps an on-demand view ticking until it settles, and stops rewriting its node once it has.
* `CameraControls` takes `wheelZoom` and `yieldToScrollable`, and sends wheel events through the pointer signal resolver. Fixes one wheel notch both zooming the camera and scrolling the page around it.
* `dart run flutter_scene:dev` observes and drives a running debug app from a terminal. It captures frames (`snapshot`, with node boxes and ids under `--annotate`), prints and edits the live scene graph (`tree`, `inspect`, `set`), pauses, scales and steps time, sends taps, drags and keys, waits on conditions, and reads render stats and audits. Every command takes `--json`, and `mcp` serves them as MCP tools. See [dev_tools.md](https://github.com/bdero/flutter_scene/blob/master/doc/dev_tools.md).
* `SceneDevCommands.register` exposes an app's own commands to those tools, and `SceneDevTools.enabled` turns the debug service off. Release and profile builds carry none of it.
* `dart run flutter_scene:init --template <name>` writes a complete starter game under `lib/` and a flutter_scene section to `AGENTS.md`. The templates are `stacker` (a one-tap stacking game), `runner` (a three-lane runner) and `arena` (top-down survival), each with its own vector interface and bundled typefaces, a difficulty ramp, pause and settings screens and a saved best score. Each draws three quality tiers from one table, and its low tier uses no lit materials.
* Small text drawn from glyph curves costs up to a third less GPU time, with the same pixels.
* `PhysicallyBasedMaterial.castsShadowWhenTranslucent` keeps a blended material's shadow, so a mesh that fades in or out does not lose it.
* Fix the far shadow cascades lagging behind a directional light that turns every frame, then jumping when it stopped or had turned 5 degrees.
* Fix `CameraShake` moving a hundred times slower than its `frequency`, so the default now shakes where it drifted. A game that raised `frequency` to make up for it should divide it by 100.
* `CameraShake.update(0)` returns the offset the shake is holding, so a paused frame keeps the camera where it was.
* `TextGeometry.extrude` builds a text layout as a solid mesh with the holes in letters cut through, and `TextBevel` rounds or chamfers its front edge. `TextGeometry.extrudeGlyphs` builds a solid and a position for each letter, to animate them one at a time.
* `AudioTakes` holds several recordings of one sound and hands them out shuffled, never the same one twice running.
* `AudioVariation`, the small pitch and volume changes `ClipAudioSource` and `SoundManager` use, is exported from `audio.dart`.
* The `LimiterEffect` docs now say that a `threshold` below zero makes everything louder by that much, and that `threshold: 0` only holds the peaks.
* `dart run flutter_scene:init --template` adds the script tags a template's packages need to `web/index.html`, so a starter with sound plays on the web with no hand editing.
* The starter games have sound, recorded and not synthesized, each with a switch for it in its settings.
* The starter games ship in the new `flutter_scene_starters` package. `init --template` fetches the release that matches the project's `flutter_scene`, so nothing is added to a pubspec and the engine package does not carry their sound and fonts.
* `ToonMaterial`, `ToonOutlineMaterial`, `MatcapMaterial`, `NormalDebugMaterial` and `DepthDebugMaterial` are built-in stylized materials. Their shaders load the first time one is used, and `material_features: stylized: false` leaves them out of a build.
* `PixelationEffect`, `HalftoneEffect`, `DotScreenEffect`, `GlitchEffect`, `EdgeDetectEffect`, `AfterimageEffect`, `ScanlinesEffect` and `SceneTransitionEffect` are ready-made post effects for `Scene.postProcess.customEffects`, loaded on first use.
* `PostEffect.keepsHistory` binds an effect's last result as `previous_color`, for trails and accumulation.
* `Scene.postProcess.motionBlur` blurs along the camera's motion, and along each object's own with `objectMotion`.
* `RenderQualitySettings.upscaling = UpscaleFilter.spatial` brings a view at a low `renderScale` up to the display's resolution with an edge-preserving filter and sharpening, in place of a linear stretch.
* `MaterialBlending.orderIndependent` blends translucent surfaces that cross each other the same in any draw order, and `MaterialBlending.depthPrepass` blends only a mesh's nearest layer.
* `Scene.hdrOutput` draws in extended range on the WebGPU backend where the frame goes to a page canvas (`BrowserSceneView`, or `SceneView` with `ScenePresentation.domCanvas`), so highlights come out brighter than display white.
* A web page fetches the code that expands prefabs and upgrades older `.fsceneb` files with the first scene that needs it, about 9 KB of gzip less in the first download.
## Unreleased
* `package:scene3d/declarative.dart` holds the logic behind the declarative scene widgets with no UI framework. `SceneNodeBinding`, `SceneModelBinding` and `SceneNodeHostBinding` own the engine nodes and apply `SceneNodeProps` and `SceneModelProps` diffs, so a binding for another UI framework needs only thin elements of its own.
* The camera controllers (`CameraController`, `OrbitCameraController`, `FlyCameraController`, `FollowCameraController`) take `Vector2` and `Size2D` in place of `Offset` and `Size`, and `handleKeyEvent(int usage, {required bool isDown})` takes a `KeyUsage` in place of a Flutter `KeyEvent`. Convert an `Offset` with `toVector2()`. **Breaking.**
* `KeyUsage` names keyboard keys by physical position, and `FlyCameraController` moves on them, so its movement keys stay in place on every keyboard layout.
* A camera controller that is still easing keeps a `SceneRenderMode.onDemand` view drawing until it settles.
* Fix `Node.clone` resetting `visible`, `layers`, `lightChannelMask`, `renderOrder`, `shadowStatic`, `raycastable` and `frustumCulled`, and a `MeshPrimitive`'s `visible` and `castsShadow`. A copy of a hidden node is now hidden until it is shown, and `SceneModel` no longer shows the parts its model hides.
* `LodComponent.shadowFollowsLod` draws an object's shadow from the level of detail the camera sees, in place of the highest detail, which takes the full-detail triangles of distant objects out of every shadow map. Off by default.

## 0.25.3

* Restores the WASM-ready tag on pub.dev, and drops the `brotli_fast` and `flat_buffers` dependencies for the engine's own Brotli decoder and shader bundle reader.
* On the web the shader variants built for an app ship one file a variant, and with `Scene.preload(shaderVariants: false)` each is fetched when a draw first needs it, where the whole set was fetched at startup.
* The environment BRDF table ships packed, 6 KB gzip in place of 16.
* On the web the tables rect, tube and sphere area lights are shaded with (48 KB gzip) are fetched when a scene first holds one, and `Scene.preload(areaLights: true)` fetches them up front.
* On the web the KTX2 texture transcoders and the Radiance HDR and OpenEXR decoders are deferred libraries, fetched when a page first loads such a file, which takes about 85 KB gzip out of the script of a page that loads none.
* `--dart-define=flutter_scene.component_codecs=core` builds an app whose scene documents hold only meshes, levels of detail, material variants, the directional, point and spot lights and cameras, and leaves the code of every other component, and of the environment resources only volumes read, out of a web script, about 70 KB gzip.
* A release build no longer carries the scene, texture and material hot reload paths.
* A run of draws of one mesh and material reuses the shaders and pipeline the first one found, which takes 10 to 17% off the script time of a frame with ten thousand static draws on the web.
* `--dart-define=flutter_scene.web_backend=auto` builds a web app with both backends, which picks WebGPU when the browser hands out an adapter and WebGL2 otherwise. Each backend is a deferred library, so a page fetches only the one it runs. `gpuBackendName` says which. `flutter_scene.webgpu=true` stays the smallest build.
* On the web the engine's shaders ship in parts, one for each lit shader variant and screen-space effect. `Scene.preload(effects: false, shaderVariants: false)` fetches each part when a scene first draws with it, which takes a model viewer's shader download from 1.4 MB to about 110 KB gzip. Both default to fetching everything up front, as before.
* `Scene.shownFrameCount` counts the frames a scene has drawn and shown, and stays at zero while it waits on something it draws with, so a loading screen knows when the first frame is up.
* Web builds ship their shader source without indentation, blank lines or comment lines, about a tenth less to download.
* Fix `Node.clone` keeping only the highest level of a `LodComponent`, and only the first of several `MeshComponent`s.
* `PhysicallyBasedMaterial.triplanarScale` reads every texture slot by triplanar projection, for meshes with no UVs, fixed to the world or to the mesh (`triplanarSpace`). It needs `PhysicallyBasedFeature.triplanar` in the definition, its shaders load on first use (`Scene.preload(triplanar: true)`), and `material_features: triplanar: false` leaves them out.
* Fix `SampleTriplanar` and `SampleTriplanarNormal` (`triplanar.glsl`) drawing textures upside down, and lighting a normal map's relief from the wrong side along that axis. Each face now reads upright and unmirrored from outside, so a material on the include flips top to bottom.
* glTF import reads `EXT_mesh_gpu_instancing` into an `InstancedMesh` per primitive, at runtime and in cooked scenes through a new `instancedMesh` scene component.
* glTF import reads `EXT_texture_avif`, decoding AVIF with the platform codec at runtime and using the texture's fallback image where there is none, as the offline importer always does.
* glTF import reads the legacy `KHR_materials_pbrSpecularGlossiness` workflow as a dielectric with a specular layer, deriving a roughness texture from the glossiness alpha.
* `PrimitiveType` is exported from `gpu.dart`, so a `MeshData` of lines or points can be built from public API.
* `package:flutter_scene/export.dart` writes scenes as binary glTF. `exportGlb` takes a `SceneDocument` and `exportNodeToGlb` a live `Node` graph, with meshes, skins, morph targets, animations, materials, textures and every extension the importer reads. Importing the result gives the same scene back.
* `flattenSceneMeshes` lists a document's primitives with their world transforms, mesh data and plain materials, for writers of other formats.
* `serializeScene` takes `includeRoot` to write a subtree with its own root, and writes geometry and morph targets a runtime glTF import uploaded.
* `dart run flutter_scene:convert model.fbx` converts an FBX or USD file to a `.glb` beside it with Blender 5.0 or newer, stamped with the source's hash, to commit with the source. `--check` fails when one is missing or stale.
* `buildScenes` builds FBX and USD sources from that `.glb`. It converts a missing or stale one itself where it finds Blender, and otherwise fails naming the file and both fixes. `loadScene('assets/model.fbx')` loads the result.
* `importGlbToSceneDocument` and `importGltfToSceneDocument` are exported from `export.dart`, for converting a file with no renderer.
* `LoadCancelToken` stops a load that is no longer wanted. `loadScene`, `Node.fromGlbBytes`, `Node.fromGlbAsset` and `Node.fromGltfBytes` take `cancelToken` and complete with a `LoadCancelledException`, skipping the textures not yet decoded.
* The same loaders take `onProgress`, which hears each `LoadStage` and each texture as it finishes, with `LoadProgress.fraction` for a progress bar.
* `runWithLoadControl` gives a token and a progress callback to every loader started inside it, and `reportLoadProgress` reports to it.
* `SceneModel` stops its import when the last widget showing the model is removed or given another source, and reports through `onProgress`. A custom `SceneModelSource` reads `LoadCancelToken.current` and calls `reportLoadProgress` for work of its own.
* `enableDecodeWorkers` starts a pool of web workers that parse and pack glTF meshes, decode Draco and meshopt data, transcode KTX2 textures and decode splat files, so loading a model does not stall a web page. `dart run flutter_scene:decode_worker` compiles the worker script to serve beside the page. Without the pool, and natively, nothing changes.
* Fix `serializeScene` throwing for a material whose texture is a `Texture2D`, which is what the glTF importer and `loadTexture` assign.
* Fix the offline glTF import normalizing the rotation of nodes under a skin, which drifted by a bit on every import.

## 0.25.2

* Fix a disposed `Scene` keeping its last frame's lighting, environment maps and render target alive until another scene draws.
* `TerrainComponent` draws sculptable ground over a sparse grid of `TerrainData` regions, with level of detail, physics colliders, and holes that cut rendering, shadows and collision alike. See [terrain.md](https://github.com/bdero/flutter_scene/blob/master/doc/terrain.md).
* `TerrainPalette` shades it with up to 32 `TerrainLayer`s of albedo, normal, and occlusion and roughness textures, blended by height, projected from the side on cliffs, and placed by slope until painted.
* `sculptTerrain`, `paintTerrainLayer` and `paintTerrainHole` edit terrain live with a `TerrainBrush`, and `TerrainFoliageRecipe` grows instanced meshes on a layer around the camera.
* `Scene.preload(terrain: true)` loads the terrain shaders up front, and `material_features: {terrain: false}` under the hook user-defines leaves them out of the build.
* Fix point, spot, and area lights drawing as screen tiles of wrong lighting on mobile GPUs.
* `Node.localTransform` and the `Node` constructor copy the matrix they are given, so one scratch matrix can set many nodes.
* `RenderView.clearColor` and `RenderView.includeSkybox` give one view its own clear color and leave the scene skybox out of it.
* Animated skeletons update with fewer temporary objects, and find their keyframes with a binary search.
* The per-frame scene walk skips subtrees that have not changed since their last visit, so static content costs it next to nothing.
* `Mesh.primitives(primitives:)` copies the list it is given, so edit `Mesh.primitives` afterwards and not that list.
* Fix cooked textures flattening the alpha of any block with a single color, which banded soft sprites and masks.
* Light channel masks no longer turn off froxel clustering for the frame.
* Fix a shadow catcher drawing the directional light's shadow when its node is outside that light's channels.
* `LightProfile` shapes a `PointLight` or `SpotLight` by direction through `profile`, inside the outer cone on a spot, and `LightProfile.fromIes` reads IES files. Traced global illumination and shadow catchers follow it, and `light_profiles: false` under `lighting_features` compiles it out.
* Frustum culling stops testing a group of items once the whole group is inside the view.
* `RenderPassContext.applyShader` reads 32-bit float textures such as scene depth with nearest filtering unless a sampler is named.
* Opaque draws sort with a stable radix sort, which is faster in scenes with thousands of draws and keeps tied draws in submission order.
* `Scene.warmUp` on WebGL2 no longer waits on the SSR, ambient occlusion, bloom, depth of field, TAA, and auto exposure shaders, and a sliced warm-up counts them against its budget.
* Screen-space reflections accept hits within `relativeThickness` (default 0.02) of view depth, capped by `thickness`, so thin objects no longer smear and grazing mirrors no longer stripe. Changes the default reflection look.
* Fix `RenderPassContext.applyShader` throwing in a chain pass whose shader reads no `input_color`.
* Shadow casters that share a mesh draw together whatever their materials, unless a material shows in its shadow.
* Fix a node that casts double-sided shadows merging with one that does not.
* Blended and unlit draws encode faster, with repeated depth state, winding, material binds and shader variant lookups skipped.
* A custom pass that declares `RenderInput.velocity` gets `velocityTexture` on every frame, with skinned meshes in it.
* A `.fmat` `vertex { }` hook animated through a material parameter writes motion vectors, so TAA follows it on a node that stands still.
* `RenderTexture(captureDepth: true)` publishes its view's linear depth as `depthTexture` and `depthSource`, for a material or custom pass to compare against.
* Fix a `RenderTexture` with `generateMipmaps` throwing on native backends.
* `RenderTexture.mipLevelCount` reports the levels a target really has, and a target that could not build its mip chain is sampled as one level.
* `DataTextureFormat` adds half-float and normalized 16-bit formats, and `DataTextureFormat.isSupported` says whether the device samples one. They work on the web backends today and report unsupported on native until the engine exposes them.
* Fix WebGL2 throwing on a 16-bit or float data texture whose bytes start at an unaligned offset.
* Mirror reflections of an HDR environment are filtered to the radiance cube's resolution, which smooths the aliasing at its poles.
* Fix a texture keeping the anisotropic filtering of an earlier draw on WebGL2.
* Fix a replacement WebGL2 context keeping the texture size, anisotropy, and texture unit limits of the context it replaced.
* `TrailComponent` reuses its path and vertex buffers instead of allocating them on every frame and pass.
* Fix `SceneView.maxFrameRate` rendering every display refresh while the scene changed, such as a node moved in `onTick`.
* `SceneView.maxFrameRate` sleeps between paced frames on Android, iOS, macOS and Linux too when a frame spans three or more display refreshes (30 fps at 120 Hz), and on the web at half the refresh rate.
* `AnimationClip.mask` (`AnimationMask`) limits a clip to chosen nodes, such as `AnimationMask.subtree(spine)` for an upper-body layer.
* `textureLimits` (`GpuTextureLimits`) reports the device's largest 2D texture side, plus its array layer and 3D texture limits on web, which are null on native until Flutter GPU reports them.
* The web backends throw a `RangeError` for a texture larger than a device limit, where they used to fail without a Dart error.
* Shadows draw on devices whose texture size limit is below 8192, such as a Raspberry Pi 5, where a large shadow atlas failed to allocate.
* `scaledResolutionDimension`, `createTransientTarget`, and `getHistoryTarget` accept an optional `minSize` (default `1`) so tiny glow chains can keep at least 2 px levels.
* `RenderView.reversedDepth` and `RenderView.fitNearPlane` override the scene depth settings for one view, so a custom offscreen view can use the standard depth range and its camera's own near plane while the main view stays fitted and reversed.
* The offline glTF importer reads `OMI_physics_shape` and `OMI_physics_body` into `collider` and `rigidBody` components, and logs the fields it cannot store.
* A glTF node name ending in `-col` or `-convcol` (any letter case) gives its mesh a triangle-mesh or convex-hull collider on the next offline import, and `-colonly` or `-convcolonly` also stops the mesh drawing.
* Fix colliders getting the wrong rotation on nodes that are both rotated and scaled.
* Fix convex-hull and triangle-mesh colliders turning into a default box inside prefab instances.
* Fix overlapping `loadSubtree` calls for one placeholder adding its content twice, and an `unloadSubtree` during a load leaving it loaded.
* Fix the motion vectors of meshes with morph targets, of characters whose mesh node is not at the origin, and of double-sided meshes seen from behind.
* `RenderPassContext.drawObjects`, the selection outline and the depth conflict checks draw only the instances in view, cut to the mesh's `drawSelector`, as the color pass does.
* `RenderPassContext.primaryView` says whether a custom pass draws for a screen view.
* `RenderPassContext.cameraInfo` and `cameraPrevInfo` carry the near plane the frame clips at, where they held the camera's own.
* `MeshGeometry.sharingVertices` draws another mesh's vertices with indices of its own, without a copy of the vertices.
* `MeshGeometry.setIndexData` replaces a mesh's indices without uploading its vertices again.
* `buildMaterials(includeDirectories: ...)` lets `.fmat` materials share the app's own GLSL through `#include`.
* Fix `SceneCanvas` throwing on an empty paragraph laid out without a width, as an empty text field draws one.
* Fix `SceneCanvas` failing an assertion on a rounded rect, or a clip to one, whose edges are given out of order.
* Fix `SceneCanvas` and `CanvasRenderer` crashing on Vulkan when a segment gains or loses a clip between frames, on Flutter older than 3.53.

## 0.25.1

* Runs on Flutter 3.47.6 and newer. 0.25.0 asked for 3.50.

## 0.25.0

* BREAKING: Requires Flutter 3.50 or newer.
* `CustomGeometry.onBind` supplies vertex uniforms for each draw and camera, including meshes that share a material.
* Fix an `InstancedMesh` drawing every copy of a billboard, line, or other geometry that takes its transform from a uniform in the same place.
* `decodeMeshoptBuffer` decodes compressed vertex and index streams into packed bytes.
* `Texture2DArray.empty` accepts `mipLevelCount`, `writeLayer` accepts `mipLevel`, and `DataTextureFormat.rgba8Srgb` preserves linear alpha.
* Web scenes recover from a lost WebGL2 context. Meshes, textures and lighting come back on their own, and nothing draws meanwhile.
* `graphicsContextLost` reports a lost context, for an app to offer a reload when the browser does not return it. `recoverLostGraphicsContext = false` turns recovery off to save the storage it needs.
* `PlanarReflectorComponent.overscan` captures a wider view for distorted reflections near screen edges.
* `ShaderMaterial.writeTranslucentDepth` lets refractive surfaces occlude themselves and later translucent draws.
* Instanced meshes now receive planar reflections from their parent reflector.
* `ShaderMaterial.planarReflection` samples mirrored color and optional linear depth from a `PlanarReflectorComponent`.
* A static view reuses its froxel light lists when only light colors, intensities, or shadow parameters change.
* Froxel-lit views skip per-object light assignment until a view or bake pass needs it.
* BREAKING: A `PhysicallyBasedMaterial` draws with the shaders of its `definition`, a selection of `PhysicallyBasedFeature`s made with `FmatMaterial.define(PhysicallyBasedMaterial.source, features: const {...})`. Setting `clearcoat`, `sheenColor`, `transmission`, `diffuseTransmission`, `iridescence`, `anisotropy`, `specularTexture`, `specularColorTexture`, `lightmapTexture`, `parallaxScale` or `normalTexture` throws unless the definition lists its feature. The default, `PhysicallyBasedMaterial.standard`, has `normalMap`, and imported materials get a definition from their file. See the [migration guide](https://github.com/bdero/flutter_scene/blob/master/doc/migrating_to_0_25.md#material-features-are-declared).
* A material whose definition lists clearcoat, sheen, diffuse transmission, iridescence, anisotropy or a specular map keeps one shader whatever those values are, so raising one from zero no longer builds a pipeline mid-frame.
* `FmatFeature`, `FmatSource` and `FmatDefinition` are the types a material type declares its features and definitions with.
* `UnlitMaterial` and `ShadowCatcherMaterial` take a `definition` as well, defaulting to their own `standard`.
* `Scene.prepare(node)` compiles the pipelines a node needs before it is added, so spawning it does not stall a frame.
* `Scene.warmUp` reports progress through `onProgress` (`WarmUpProgress`), and `SceneView` through `onWarmUpProgress`.
* `Scene.warmUp(allShadingTiers: true)` in an app that builds its own shader variants compiles those in place of the full shader.
* On the WebGPU web backend, `Scene.warmUp` builds pipelines off the frame, a few at a time, in place of stalling inside the first draw of each.
* `Material2D` draws sprites, shapes, paths and text with a `.fmat` that has a `canvas { }` block, whose `Canvas()` changes the color the engine worked out. Load one with `loadFmatMaterial2D` and set `Sprite2D.material`, `Text2D.material`, `DrawList2DComponent.material` or `DrawList2D.material`. List `shapes`, `text` or `color_glyphs` under its `draws:` to build it for those.
* A `.fmat` lists `features:` and reads each as the bool `feature_<name>`. `FmatMaterial(definition)` makes a material with a definition's features on that loads in the background (`whenLoaded`, `isLoaded`), `FmatMaterial.load(definition)` awaits one, and `FmatMaterial.definition` switches them.
* BREAKING: `FmatMaterial`'s unnamed constructor takes a definition. Building one from a loaded shader and sidecar is `FmatMaterial.loaded(...)`, which a subclass forwards to with `super.loaded()`.
* A 2D `.fmat` material hot reloads in place, an edit to `draws:` or `world_passes:` included.
* A 2D `.fmat` material's `instance_attributes` are values each draw carries, read in `Canvas()` as `GetInstance<Name>()` and set with `setInstanceAttribute` on `Sprite2D`, `DrawList2DComponent` (so `Text2D`) and `DrawList2D`. Draws that differ only in them still batch. Up to 8 floats an item.
* A profile or release build makes lit shader variants that carry only the lighting features the app's code and the scene files it loads by a constant path can reach, for any app whose pubspec lists `flutter_scene_generated/` under its assets (`dart run flutter_scene:init` adds it). They sit beside the generic ones, which still draw anything the build did not foresee. `shader_variants: generic` under `hooks: user_defines: flutter_scene:` turns them off, `exact` makes a problem building them fail the build, and a pub workspace names its app with `shader_variants_app`.
* An app's or a package's own lit or unlit `.fmat` gets a variant for each `FmatMaterial.define` of it and each `loadFmatMaterial` by a constant path, with that definition's `features:` compiled in and the rest out.
* A variant built for an app leaves out the loop over point, spot and area lights when the app has none, and one that samples shadows leaves out spot light shadows when the app has no spot light, and the sun's PCSS and VSM filters and colored shadow tint when it has no directional light.
* A `PhysicallyBasedMaterial`'s variant compiles only the physical extensions its definition lists, so a clearcoat-only material carries no sheen, iridescence, anisotropy, diffuse transmission or specular map code.
* `SceneFeatures.define(const {SceneFeature.shadows, ...})`, assigned to `Scene.features`, declares the lighting features a scene uses. The build compiles a variant for each declared set in place of everything the app's code could reach, and a debug build says when a frame uses a feature its scene left out.
* `dart run flutter_scene:shaders` prints the last build's shader plan (the definitions and scene features it found, the content it read, the variants it built), and `--check` fails when the build could not see part of what the app draws.
* `dart run flutter_scene:shaders` lists the shader variants a build left out and why, and `--check` fails on them.
* A profile build prints once at startup what the build could not make a variant for, and an app with no variants of its own is told once when it draws a full generic lit shader.
* A profile build reports the first draw that falls back to a generic shader because no variant built for the app covers it.
* `PreprocessedMaterial` is renamed `FmatMaterial`. The old name is deprecated.
* Bloom on renders wider than 3840 pixels makes up to 4x fewer texture fetches in its second prefilter pass.
* `InstancedMesh.instanceTransformAt` and `instanceColorAt` read one instance's transform and color as copies, optionally into a caller's `Matrix4`/`Vector4`.
* Screen-space occlusion keeps reconstructed normals on one side of shallow depth steps, and no longer flips them under an orthographic camera, which darkened some faces.
* A single cached directional shadow cascade with no dynamic casters is sampled directly, skipping the per-frame atlas copy.
* `OffAxisProjection.fromIntrinsics` builds a lens from a camera's pixel intrinsics, and `OffAxisProjection.fit` (`ProjectionFit`) covers or contains a view of another shape instead of stretching.
* `smoothingWeight(deltaSeconds, rate:)` gives the frame-rate independent `lerp`/`slerp` weight for easing toward a target.
* BREAKING: World space is right-handed (`+X` right, `+Y` up, `+Z` toward the viewer, `-Z` forward), matching glTF and `vector_math`. A camera on `+Z` looking at the origin now puts world `+X` on the right of the screen, and `Camera.right` and `Camera.horizontalRight` follow `forward.cross(up)`.
* Cameras, `Node.forward`, `Node.lookAt`, directional, spot, and rect area lights, and audio listeners aim along local `-Z`. The default camera sits at `(0, 0, 5)`.
* `Node.lookAt`, `lookAtFrom`, and `lookAtTransform` take `modelFront`, which aims local `+Z` (the side glTF assets face) at the target instead of `-Z`, so an imported character turns to face it.
* glTF imports with no coordinate conversion: no mirrored root node, no baked Z reflection, no index swap. Imported models face `+Z` and keep their authored node transforms.
* `OrbitCameraController`, `FollowCameraController`, and `FlyCameraController` use standard spherical coordinates, with azimuth 0 on the `+Z` side.
* `.fscene` format 6. Documents from formats 2 through 5 migrate on load, reflecting transforms, bounds, light, physics, particle, and prefab-override vectors across Z, converting geometry, skin, animation, and collider payloads, mirroring environments through `environmentMirrorZ`, and remapping the editor camera azimuth. Older engines refuse format 6 documents.
* BREAKING: `HeightFieldShape` takes `size` and `heightScale` in place of `scale`, so its raycasts and bounds match the footprint it collides with. `DebugDraw.shape` draws its grid.
* `Scene.environmentTransform` may carry a mirror as well as a rotation; a document's `environmentMirrorZ` (also a switch in the editor's stage inspector) sets one.
* A sky's sun light follows `Scene.environmentTransform`, so a rotated or mirrored sky lights and shadows from where it draws the sun.
* A baked custom sky binds its uniforms to the shader variant it draws with, so it no longer bakes blank where the environment uses cube radiance.
* BREAKING: Code scenes written for 0.24 render as their horizontal mirror until authored Z coordinates are negated (quaternions negate X and Y); `lookAt`-aimed nodes need no change. The [migration guide](https://github.com/bdero/flutter_scene/blob/master/doc/migrating_to_0_25.md) covers matrices, geometry, camera controller angles, and environments.
* Every primitive geometry and `WidgetComponent` surface shows its texture unmirrored from the front. `PlaneGeometry` and `DiscGeometry` read mirrored before, and the rest now keep their reading in the right-handed world.
* glTF animations play `STEP` and `CUBICSPLINE` samplers as authored instead of as linear, whether imported at runtime or preprocessed into a `.fscene` document, so steps hold each keyframe and cubic splines follow their tangents. Baked skinned pose bounds follow those curves too, so a cubic overshoot is no longer culled.
* Animation clips no longer reduce each other's influence when they animate different nodes or properties. Blend weights now normalize per node property, including morph weights and individual property paths. Overlapping channels retain their existing blend behavior.
* `PhysicallyBasedMaterial.parallaxScale` adds parallax occlusion mapping, marching a height field carried in `normalTexture`'s alpha. `parallaxMaxSteps` caps the march, `parallaxShadowStrength` lets the relief shadow itself from the sun, and `parallaxSilhouette` (`ParallaxSilhouette`) cuts the outline, depth prepass, and shadows along the relief. Its shaders load the first time a material uses it, so other materials pay nothing.
* `Scene.preload(parallaxOcclusion: true)` loads the parallax shaders up front, and `material_features: {parallax_occlusion: false}` under the hook user-defines leaves them out of the build.
* `package:flutter_scene/canvas.dart` adds 2D. `Node2D` places content on a plane, a `CanvasLayer` draws its subtree over the view or standing in the 3D world, and `Camera2D` views it.
* `Sprite2D` draws a texture region or a `SpriteFrame` from a `SpriteAtlas`, whole, sliced, or tiled, and `Text2D` draws a text layout.
* `DrawList2D` draws quads, shapes, paths (`CanvasPath`), gradients (`CanvasGradient`), clips, layers, and text on the GPU, from a `DrawList2DComponent` in a scene or through `CanvasRenderer` outside one.
* `SceneCanvas` runs `dart:ui` `Canvas` code on the GPU, falling back to Flutter's canvas for what it cannot draw.
* `ScenePick2D` finds the 2D content under a point, and `DebugDraw2D` draws immediate debug shapes over every layer.
* The 2D API takes the engine's own value types (`Rect2D`, `RRect2D`, `EdgeInsets2D`, `Rgba`, `Vector2`, `BlendMode2D`, and the other `2D` enums). `toRect2D()`, `toRRect2D()`, `toRgba()`, `toBlendMode2D()`, and their siblings convert Flutter's.
* `Scene.preload(canvas: true)` loads the text and 2D shaders up front, and `material_features: {canvas: false}` under the hook user-defines leaves them out of the build.
* `Material.blending` (`MaterialBlending`) draws a material additive, multiply, screen, or subtract instead of normal source over, on any material, and `.fmat` `blending:` takes `multiply`, `screen`, and `subtract` too.
* A `Material.blendState` draws the material in the translucent pass even when it is otherwise opaque, as `Material.blending` does, and wins over it.
* On the OpenGL ES backend, images Flutter rendered are read back and uploaded instead of wrapped, since a wrapped image leaked about a texture of GPU memory every frame it was drawn (100 MB a second on a Galaxy A16).
* `LiveTexture` is a texture an app pushes frames into with `update`, so a material bound to it once shows each new frame. Its mips, when its sampling asks for them, are built on the GPU.
* On the web, `LiveTexture.update` and `Texture2D.fromImage` upload an `ImageBitmap`, canvas, image, or video element straight to the GPU with no readback.
* `MaterialParameters.setTextureSource` binds a `LiveTexture` or `RenderTexture` to an `.fmat` sampler and samples its newest frame at every draw.
* Physically based materials using clearcoat, sheen, transmission, parallax, or a lightmap sample a `RenderTexture`'s newest frame instead of the one bound when the material was configured.
* `SpriteBlendMode`, `SpriteMaterial.blendMode`, and `Sprite(blendMode:)` are deprecated for `Material.blending`. Particle emitter documents save `blending` and still read `blendMode`.
* Translucent draws that tie on render order and depth keep tree order, so coplanar ones no longer swap from frame to frame.
* `buildTextures(parallaxHeights:)` packs a height image into a normal map's alpha at cook time.
* `.fmat` materials can `#include <parallax.glsl>` for the same march, self-shadowing, and silhouette helpers.
* Normal-map mip chains average alpha instead of forcing it opaque, so a packed height field survives minification.
* A cutout `.fmat`'s shadow pass sees the light's view axis, so a `Surface()` that reads `GetViewDirection()` cuts as the light sees it.
* A `PolylineGeometry` draws without the app calling `updateForCamera` each frame, which is deprecated and does nothing. Its strip is expanded in a vertex shader for whichever camera renders it, so every view of a scene sees it face on, and it follows its node's transform.
* `Color.toLinearRgba()`/`toLinearRgb()` (`ColorToLinear`) and the `setBaseColor`, `setEmissiveColor`, and `setColor` setters convert a Flutter color, Display P3 included, to the engine's linear values.
* BREAKING: A display-referred `UnlitMaterial` reads `baseColorFactor` and vertex colors as linear like every other path, so a non-white tint written as display values renders lighter. Set it with `setBaseColor` to keep the widget color.
* BREAKING: `PolylineGeometry` extends `Geometry`, not `MeshGeometry`, and a raycast no longer hits it.
* A `Scene` disposed while waiting on the GPU no longer stays registered for pacing, and raising `maxGpuFramesInFlight` wakes it right away.
* `RenderStats.timelineEvents` defaults to off in release builds, where the web still recorded every render pass as a browser performance mark.
* BREAKING: `SpotShadowInfo` drops the deprecated `firstTile`, `totalTiles`, and `tileResolution`, and `rects` is required.
* `SpotLight` caches its `shadowStatic` casters across frames once the light holds still (`cacheStaticShadows`, on by default), and adds `shadowRefreshMode` and `invalidateShadow()`.
* `PointLight` caches its `shadowStatic` casters' cube faces across frames once the light holds still (`cacheStaticShadows`, on by default).
* Shadow caches release their GPU tiles as soon as they are dropped instead of waiting for collection.
* The depth prepass and shadow maps upload their per-pass uniforms once per pass instead of once per draw.
* A GLB's images referenced by relative URI load through `resolveUri` on `Node.fromGlbBytes`, `Node.fromGlbAsset`, and `importGlb`, instead of falling back to the placeholder.
* Depth of field samples depth with nearest filtering, so it no longer reads zero depth on devices that cannot filter 32-bit float textures.
* On Vulkan, depth of field and custom passes keep the opaque scene's depth when a translucent surface writes depth ([flutter/flutter#193804](https://github.com/flutter/flutter/issues/193804)).
* `GltfTextureResolver` (`resolveTexture` on the runtime importers) supplies the texture for a glTF's external image, so an app can share one texture across models.
* Image loaders dispose their temporary codecs and decoded images once uploaded instead of leaving them to garbage collection.
* KTX2 textures transcode to BC1 and BC3 several times faster on the CPU.
* `Texture2D.fromEncodedBytes` and `fromAsset` load KTX2 files, and their `maxSize` and glTF `maxTextureSize` cap KTX2 textures by skipping stored mip levels.
* KTX2 files that store ASTC 4x4 blocks (`ASTC_4x4_UNORM_BLOCK`, `ASTC_4x4_SRGB_BLOCK`) upload as stored where ASTC is supported.
* `supportsTextureFormat` in `package:flutter_scene/gpu.dart` reports whether the device samples a `PixelFormat`.
* A stopped `ClipAudioSource` skips its per-frame transform sync. Custom sources opt out through `AudioSource.needsTransformSync`.
* BREAKING: Audio backends extend `AudioVoice`, `AudioBus`, and `AudioClip` instead of implementing them, so new contract members can arrive with defaults.
* `AudioEngine.loadStreamedClip` loads a clip decoded while it plays (`AudioClip.isStreaming`), and `playMusic` plays one flat, looping, and at high priority, with an optional fade-in and loop region.
* `AudioVoice` fades volume, pitch, and pan (`fadeVolume`, `fadePitch`, `fadePan`, `fadeOut`) inside the backend, and gains `pan`, `setLoopRegion`, `position`, and `seek`.
* `AudioBus.pause`/`resume` hold everything routed through a bus, and `AudioBus.fadeVolume` and `AudioEngine.fadeMasterVolume` fade a mix.
* `ClipAudioSource` gains `streaming`, `loopStart`/`loopEnd`, `fadeIn`/`fadeOut`, `volumeVariation`/`pitchVariation`, `clips` (played in turn), `position`, `seek`, and `voice`, and the `.fscene` `audioSource` component carries the serializable ones.
* `AudioPriority` on voices, sources, and `playOneShot` says what a voice gives up under load.
* `AudioEngine.soundSpeed` sets the Doppler strength in world units, and a listener or source moving faster than it in one frame reads as a teleport with no Doppler burst.
* `AudioBus.addEffect` puts `LowPassEffect`, `HighPassEffect`, `ReverbEffect`, `EchoEffect`, `LimiterEffect`, `CompressorEffect`, or `EqEffect` on a bus, each parameter set or faded inside the backend.
* `AudioEngine.clock`, `playheadTime`, and `outputLatency` expose the audio clock, and `playOneShot(at:)`, `AudioVoice.startAt`, `stopAt`, and `fadeAt` place sounds on it to the sample.
* `AudioBus.addEffect` takes an index, and `AudioBus.moveEffect` moves an effect in a bus's chain.
* `AudioBus.createAnalyzer` returns an `AudioAnalyzer` that reads the waveform, spectrum, peak, RMS level, and log-spaced bands of what leaves a bus, smoothed over time with `attack` and `release` (a 100 ms release by default).
* `AudioEngine.playRepeating` plays a clip at a fixed period as one voice until `AudioVoice.stopRepeating`, sample-exact on a backend with an audio clock (`AudioEngine.hasAudioClock`).
* The `flutter_scene-audio` agent skill covers game audio, from low-latency playback to buses, effects, and timing.
* God rays no longer misread the sun's shadow past a cascade's depth range or bleed across shadow atlas tiles.
* God rays move the cascade transforms out of the raymarch loop, about 9% faster at the default step count.
* Ambient occlusion on a very small view no longer reads and writes the same depth mip in one pass.
* Ambient occlusion's depth mip chain is single channel, using a quarter of the memory and bandwidth.
* Half-resolution passes size their targets the same way on odd viewports, so they share pooled textures.
* TAA's depth history is single-channel fp32, halving its memory and comparing disocclusion at full precision.
* A `SceneView` with `maxFrameRate` on web sleeps between paced frames instead of waking every vsync, cutting main-thread CPU on high-refresh displays.
* `DirectionalLight.shadowStrength` fades the sun's shadow toward lit, catchers and god rays included. At `0` the cascades pause but keep their static cache and shader variants.
* Shadow receiver culling no longer allocates per cascade or spot light.
* Normal maps on the back faces of double-sided materials no longer read their red channel inverted, and anisotropy directions there are no longer mirrored.
* Screen-space reflections on textured metals take their tint from the base color texture instead of reflecting as white chrome.
* Temporal anti-aliasing no longer tints pixels beside very bright highlights blue or magenta. It clips history toward the neighborhood mean in tone-mapped color, and sharpens luminance only, within the neighborhood's range.
* TAA keeps the scene's alpha, so a transparent `SceneView` background stays transparent.
* An R8 or RG8 texture whose size is not a multiple of 4 bytes uploads on WebGPU under dart2wasm instead of throwing a `RangeError`.
* SMAA's edge pass skips writing pixels with no edge.
* Screen-space reflections traced below full resolution line up with the scene and no longer bleed across depth edges.
* Screen-space reflections no longer show a foreground object where a ray passes behind it.
* Half-resolution ground-truth ambient occlusion no longer stipples grazing walls and floors. Its blur follows sloped surfaces, and lit materials upsample it against their own depth.
* Ambient occlusion shifts its sampling noise each frame under TAA, so the temporal resolve averages away more of its grain.
* Ground-truth ambient occlusion no longer darkens grazing surfaces, since its blur runs in half float and clamps only at the end.
* Contact shadows with ambient occlusion off no longer read the occlusion texture as bent normals.
* Consecutive draws sharing a material at different scales each get their own model scale, fixing transmission thickness on scaled copies.
* Screen-space indirect light no longer caps its red channel at 1.
* `SceneView(webPresentation: ScenePresentation.domCanvas)` shows a web view's frames on a DOM canvas behind its Flutter content, skipping the per-frame copy into Flutter's renderer. Ancestor filters and shader masks do not apply to it, and widget captures miss it.
* On WebGPU, `textureToPlatformImage` returns an `ImageBitmap` instead of null.
* On WebGL2 without float filtering, a linearly sampled 32-bit float texture samples nearest instead of reading zero.
* Views drawn into a region of a shared target round the region's edges instead of its size, so they no longer spill a pixel past the target or overlap a neighbor.
* WebGL2 reuses its present framebuffer and skips redundant vertex array and uniform buffer calls per draw.
* Lit draws pack their lighting uniforms several times faster on the CPU, copying a per-view template instead of repacking every field.
* WebGL2 resets blend and depth state at the start of each pass, frees its per-pass vertex array, reuses the MSAA resolve framebuffer, and no longer deletes the GL objects behind an external texture.
* `Material.renderOrder` (`.fmat` `render_order:`) sorts a material's draws ahead of `Node.renderOrder`, so a whole class of translucent overlays (road paint, shadow decals, markers) is ordered in one place.
* `.fscene` documents carry `Node.renderOrder` and `Material.renderOrder`, and the editor sets a node's order from the inspector and the `setNodeRenderOrder` command.
* `.fscene` documents keep an `UnlitMaterial`'s `alphaMode`, so a translucent unlit material no longer reloads opaque.
* Physical materials realized from a `.fscene` keep their `depthBias` and `depthLayer`.
* Nodes added by a `.fscene` hot reload keep their shadow casting mode.
* `GlobalIlluminationSettings.feed = IrradianceFeed.rayTraced` fills the irradiance field by tracing probe rays against the scene in a compute pass, so off-screen emitters, lights, and sky reach it and probes step out of walls. Needs compute (`IrradianceFeed.rayTraced.isSupported`); without it the field stays off rather than switching feeds. Needs neither the depth prepass nor the previous frame's color. Skinned meshes are skinned once per frame in compute while it runs. `Scene.preload(compute: true)` loads its shaders up front.
* WebGPU web builds on Flutter 3.50 and older build and run with compute off, since their shader bundles cannot describe compute shaders.
* `GlobalIlluminationSettings.receiver` (`IrradianceFieldReceiver`) adds a cheap receiver that reads each probe as linear spherical harmonics with six filtered texture reads instead of about 24, for mobile and low-end GPUs. `automatic`, the default, picks it below `RenderQualityTier.high` and on Android at its default tier. It has no visibility test, so light leaks through walls thinner than about a probe spacing.
* `RenderQualitySettings.adaptiveGlobalIllumination` lets the adaptive controller cheapen an irradiance field before it lowers render scale, dropping an automatic receiver to spherical harmonics and then halving the probe refresh twice.
* The irradiance field's temporal blend follows the scene's tick delta instead of the wall clock, so `Scene.update` with a fixed step converges the same way every run.
* The screen-space irradiance feed gathers a fixed 64 screen samples per probe instead of scattering every injection texel into eight probes, so its cost follows the probe count rather than the screen and no pass blends. `injectionResolution` no longer changes its cost.
* `Scene.invalidateGlobalIllumination`, `IrradianceVolumeComponent.invalidate`, and a probe layout or spacing change restart the irradiance field's sample seeds, ray rotations, and row schedule, so a reset field refills like a fresh one.
* Update `flutter_scene-idioms` skill (v24) with render order, stacked translucent overlays, and the irradiance field.
* flutter_scene's build hook compiles its engine shader bundles side by side, about halving a first build's shader compile time.
* A `Node` with a `SkinnedGeometry` and no `Skin` draws in its bind pose at the node's transform instead of throwing, and clearing `Node.skin` detaches the previous skeleton.
* A lit `.fmat` with `environment_lighting: false` draws on Vulkan.
* Skinned meshes no longer flicker to an earlier frame's pose on Vulkan. Skinning there reads joint matrices from uniform blocks, splitting a skin with more joints than one block holds into several draws, and skips the per-frame joints texture upload.
* A morphed mesh shows its base pose and a splat cloud waits until their textures finish uploading, instead of possibly reading them early on Vulkan.
* Compute skinning reuses a buffer only after the GPU finishes reading it, instead of a fixed three-frame ring.
* Runtime glTF imports share one geometry across the nodes that reference a mesh, so repeated parts upload once and batch into instanced draws like preprocessed scenes.
* `LatheGeometry` (`MeshData.lathe`) and `RoundedBoxGeometry` (`MeshData.roundedBox`) build revolved profiles and beveled boxes with analytical outward normals and UVs.
* `MeshData.weld` deduplicates vertices within a tolerance using spatial hashing with `positionOnly` and degenerate-triangle removal options.
* `ScenePath`, `PolylinePath`, and `CatmullRomPath` support closed loops (`closed: true`) with seamless frame closure and `CatmullRomPath.alpha` parameterization; `TubeGeometry` and `ExtrudeGeometry` omit end caps on closed paths.
* `raycastNode` and `raycastNodeAll` hit `InstancedMeshComponent` instances and report `SceneRaycastHit.instanceIndex`, accelerated by a lazy AABB BVH.
* `InstancedMesh.updateInstanceRange` tracks revisioned dirty ranges and uploads only modified slices when the retained GPU buffer is idle.
* Draws at the identity transform share one instance record instead of uploading their own each frame.
* Per-object punctual light lists are reused across frames until a light, an item, or the item BVH changes, and an overflowing item keeps its nearest lights without a full sort.
* `HemisphereLight`, `HemisphereLightComponent`, and `Scene.hemisphereLight` fold two-color sky/ground ambient lighting into the diffuse spherical harmonics composite.
* `ReflectionProbeComponent` adds `ReflectionProbeRefreshMode`, `timeSlice`, `affectDiffuse`, `layerMask`, `excludeNodes`, `near`, and `far` with persistent capture target reuse.
* `PlanarReflectorComponent` adds roughness-blurred reflections (`prefilterRoughness`, `blurMipLevels`, `maxRoughness`, `excludeNodes`) and `.fmat` `GetPlanarReflection(float roughness)`.
* `.fmat` materials add `surface_gradient.glsl` and `triplanar.glsl` includes, `stage: vertex` samplers, `alpha_hash: true`, `depth_normal_surface: true`, `vertex_displaces_position`, and full-vertex binding across depth, shadow, wireframe, and selection passes.
* `AlphaMode.hash` adds scale-adaptive hashed alpha testing to `PhysicallyBasedMaterial` and `UnlitMaterial`.
* `SceneView` adds `SceneRenderMode.onDemand` (`settleFrames`, `SceneViewController`) and platform reduced-motion exposure (`ReducedMotionPolicy`, `SceneScope.reducedMotion`).
* `ColorGradingSettings` adds Bradford/LMS white balance, linear/log contrast around `contrastPivot` (`ColorGradingSpace`), `vibrance`, shadows/midtones/highlights ranges, and post-tonemap split toning.
* `PostProcessSettings` adds opt-in `dither`, and `VignetteSettings` adds `center`, `roundness`, and `color`.
* `DepthOfField` adds focus plateaus (`focusRange`, `focusNear`, `focusFar`), `backgroundOnly` mode, `highlightBoost`/`highlightThreshold`, exposure-scaled full-to-half Karis downsampling, and quarter-res far bokeh mipmaps.
* `CustomRenderPass` adds multi-pass rendering, 1 to 4 attachment MRT, `RenderTargetFormat`, mipmapped transient targets (`createTransientTarget`, `generateMipmaps`), persistent history targets (`RenderHistoryTarget`, `getHistoryTarget`), `RenderInput.velocity` with `motion_vectors.glsl`, and `drawLitScene` (`SubSceneDepthMode`).
* `RenderTexture` adds `generateMipmaps` and `RenderTextureSampling.mipFilter`, and `RenderStage.afterDepthOfField` runs custom HDR passes after depth of field.
* `AmbientOcclusionSettings` adds `indirectOnly` and SVGF denoising (`temporalDenoise`, `denoiseIterations`, `temporalBlend`).
* `ScreenSpaceReflectionsSettings` adds stochastic VNDF GGX sampling (`stochastic`, `ggxBias`, `maxRoughness`), SVGF denoising, `replaceEnvironmentSpecular`, and metallic F0 Fresnel.
* `SphereAreaLight`/`SphereAreaLightComponent` and `TubeAreaLight`/`TubeAreaLightComponent` add LTC area lighting packed into the punctual light texture.
* `SpotLight` and `ProjectorLight` add procedural cookie patterns (`SpotCookiePattern`, `cookieScale`, `cookieRotation`, `cookieStrength`).
* `DirectionalLight` adds procedural cloud shadows (`cloudShadowStrength`, `cloudShadowScale`, `cloudShadowOffset`, `cloudShadowCoverage`, `cloudShadowSharpness`).
* `DirectionalLight` adds `ShadowRefreshMode`, `invalidateShadow()`, Variance Shadow Maps (`DirectionalShadowFilter.vsm`, `shadowLightBleedReduction`), and analytical receiver-plane PCSS bias.
* `Material.shadowTransmissionColor` adds colored directional shadow transmission (single depth-tested pass where the nearest colored caster wins), and `.fmat` hooks expose `LightContext.contact_shadow` and `AmbientContext.screen_space_ao`.
* `Material.receivesContactShadows` opts a material out of screen-space contact shadows, for dense alpha-tested cards such as grass.
* `Material.blendState` (`MaterialBlendState`, `MaterialBlendOperation`, `MaterialBlendFactor`, `MaterialBlendState.straightAlpha`) adds custom blend equations including `min`/`max` on WebGL2 and WebGPU, and `.fmat` adds `blending` modes (`multiply`, `subtract`, `min`, `max`, with per-pixel snapshot emulation for `.fmat` `min`/`max` on native) plus `blend_equation`.
* `package:flutter_scene/gpu.dart` and `package:flutter_scene/scene.dart` expose GPU compute (`supportsCompute`, `computeLimits`, `GpuComputePipeline`, `StorageBuffer`), `RenderPassContext.dispatchCompute`/`dispatchComputeBatch` (`ComputeDispatch` with `fallbackWorkgroupCount`), and `ShaderMaterial.setStorageBuffer`.
* `Texture3D` (`sampler3D`) and `StorageTexture2D` add 3D volumetric textures (plus `#include <volume3d.glsl>`) and compute-writable storage textures.
* `IndirectDrawBuffer` (`DispatchIndirectArgs`), `ComputeDispatch.indirectBuffer`, and `GpuReadbackRing` add indirect compute dispatch and non-blocking multi-buffered async GPU readback.
* `.fmat` adds opt-in `writes_depth_override: true` (`highp material.depth_override` with `GetPassViewProjection()` and `#include <impostor_depth.glsl>`).
* `GpuParticleSystem`, `GpuParticleConfig`, and `GpuParticleEmitterComponent` add a compute-driven particle system with automatic CPU fallback on non-compute backends.
* Direct and indirect Charlie sheen are energy-conserving, and render-graph passes batch command buffers with scope-aliased transients and automatic pre-flush hooks.
* WebGPU coalesces queue submissions, raises storage/buffer size limits to adapter max, skips CPU shadows on `StorageBuffer`, pools readback staging buffers, and defers resource destruction until after `queue.submit`.
* BREAKING: `Texture`, `Shader`, and `ShaderLibrary` in `package:flutter_scene/gpu.dart` are the engine's own classes on every platform, where native re-exported `package:flutter_gpu`'s. `adoptBackendTexture` wraps a Flutter GPU texture for the engine and `backendTextureOf` hands it back.
* BREAKING: The engine's API takes its own value types in place of `dart:ui`'s, so it can run without Flutter. `Size2D`, `Rect2D`, `Rgba`, and `SamplingQuality` replace `Size`, `Rect`, `Color`, and `FilterQuality`, and a 2D point is a `Vector2`. `toSize2D()`, `toRect2D()`, `toRgba()`, `toVector2()`, and their inverses convert.
* BREAKING: Loaders take an `AssetSource` where they took an `AssetBundle`, and `bundle.assetSource` wraps one.
* BREAKING: Engine notifiers are `SceneListenable` and `SceneValueListenable`, not Flutter's `Listenable`. `.listenable` and `.valueListenable` adapt one for a `ListenableBuilder`.
* BREAKING: `Texture.asImage()` and the canvas forms of `Scene.render`, `renderViews`, and `renderViewGroups` are extensions, in scope with `package:flutter_scene/scene.dart`. `Scene.presentView`, `presentViews`, and `presentViewGroups` draw through a `ViewPresenter`.
* Flutter installs itself as the engine's host at startup. `FlutterScene.ensureInitialized()` does it where that has not run, such as a test or a background isolate.
* The engine is split into packages. `scene_core` and `scene3d` hold everything that runs without Flutter, and `flutter_scene` holds the Flutter side and exports all of it, so imports do not change.
* BREAKING: The bundled sample environment loads from `packages/scene3d/assets/royal_esplanade.png`, where it was under `packages/flutter_scene/`.
* The engine runs on a plain web page with no Flutter. `installBrowserHost()` and `BrowserSceneView` (`package:scene3d/browser.dart`) draw a scene on a canvas element with WebGL2 or WebGPU, and `dart run scene3d:build` compiles the shaders, scenes, and `.fmat` materials a page loads.
* `Scene.findInvertedMeshes()`, `MeshData.findWindingIssues()`, and `GeometryBuilder.findWindingIssues()` report meshes wound clockwise as `WindingIssue`s. Debug builds log the same from `MeshGeometry.fromArrays` unless `MeshGeometry.debugCheckWinding` is false.
* `GeometryBuilder.addQuad` adds a quad as two triangles, and `outwardHint` on it and on `addTriangle` flips a face wound away from the hint.
* A `Node.highlightColor` outline no longer shows dark specks along its edge on software rasterizers.
* BREAKING: `HighlightStyle.thickness` is in logical pixels, so a highlight outline is the same width at any device pixel ratio, and it draws up to 64 device pixels wide where it stopped at 4.
* The material build warns when a shader takes a screen-space derivative (`dFdx`, `dFdy`, `fwidth`) in a function that returns or discards early, where Windows reads it as zero.
* Froxel light textures keep their peak height as a view's lights thin out, so camera motion no longer reallocates them.
* An app's lit `.fmat` material binds a placeholder shadow atlas when the scene casts no shadow, where it left the slot unbound (undefined on Vulkan).
* `Scene.probeDepthConflicts` creates its transient depth buffer without shader read usage, which Vulkan forbids on a transient attachment.
* `lighting_features` also compiles out `spot_shadows`, `pcss_shadows`, `variance_shadows`, and `shadow_transmission`, and a light asking for a compiled-out filter draws with `rotatedPoisson`.
* `lighting_features` also compiles out `bilinear_shadows` and `advanced_ambient_occlusion` (bent normals, bent-cone specular occlusion, screen-space indirect light).
* On Android, static initialization, warm-up, and environment prefiltering wait until the GPU can take work, so a scene built before the first frame or with the screen off no longer hangs on OpenGL ES.
* A `Scene` built before the Flutter binding exists no longer throws, and releases render targets on memory pressure once the binding is up, where it turned that off for the isolate.
* The rotated Poisson shadow filter reads its taps from a constant array, easing register pressure in shadowed lit shaders on some GLES GPUs.
* The WebGPU backend keeps presenting in Firefox, which clears the canvas configuration on every frame handoff.
* The WebGPU backend notices device loss, logs it once in debug, and retries initialization when the device dies during startup.
* `PlanarReflectorComponent.enableMsaa` and `RenderPassContext.drawLitScene(enableMsaa:)` capture with 4x MSAA, falling back to one sample where the backend lacks offscreen MSAA.
* `MipmapFilter` (`box`, `tent13`, `tent13Karis`) picks the downsample for `RenderPassContext.generateMipmaps` and `PlanarReflectorComponent.mipmapFilter`; `tent13Karis` tames HDR fireflies in the first mip.
* `Scene.raycastAll` and `raycastNodeAll` report one hit where a ray crosses an edge shared by two triangles of a primitive, where it reported one per triangle.
* Generated assets looked up before the Flutter binding exists are found once it does, where the engine shader bundle stayed missing for the isolate.
* `Scene.captureRenderGraph` cancels its timeout once a frame takes the capture, so a widget test no longer ends with a pending timer.
* Once loaded, `Scene.initializeStaticResources` returns a new completed future, so a widget test can await it from `tester.runAsync` after an earlier test started the load.
* A reflection probe captured during a sliced warm-up captures again once its pipelines are built, where it kept a capture missing the draws the warm-up skipped.
* `Geometry.vertexSpace` (`VertexSpace.model`, `VertexSpace.world`) declares world-space vertices; every pass, raycasts, and culling then skip the node transform while instance transforms still apply.
* A depth-only vertex shader set with `Geometry.setDepthOnlyVertex` now gets its model transform in the shadow, depth, selection, and wireframe passes even when the color layout passes `bindsModelTransform: false`.
* `Node.receivesShadows` turns off shadow sampling for a node's meshes while they still cast, saved in `.fscene` and settable in the editor.
* `Node.clone` copies `shadowCastingMode` and `receivesShadows`.
* `Texture2D.fromImage(opaque: true)` no longer wraps the image where the host declines, which leaked GPU memory every frame on the OpenGL ES backend.

## 0.24.6

* A cutout `.fmat` whose lighting hook is declared `highp` (`highp vec4 Composite`), or calls helpers of its own, builds again. 0.24.5 broke both; its depth passes now keep only what `Surface()` reaches.
* A `.fmat` whose own depth passes fail to build, or would drop draws on some backend, no longer fails the app build. The build warns and the material casts and writes depth through the engine's shaders.

## 0.24.5

* A `.fmat` with `alpha_to_coverage` casts its shadow and writes depth on Vulkan and WebGPU, and a lit one builds for WebGPU. Its depth passes no longer declare a sample mask or lighting resources they never write or read.

## 0.24.4

* A refreshing `SkyEnvironment` no longer hitches on the cube radiance layout. Its prefilter splits the heaviest roughness bands across frames, one cube face each.
* `BloomSettings.levels` sets how many levels the bloom chain blurs through (3 to 6). Fewer levels take fewer passes and give a tighter glow at the same brightness.
* Crossfading clips no longer dips a node's rotation toward its bind pose.
* Shadow passes cull the instances of an `InstancedMesh` with `cullInstances` against each light's volume, instead of drawing them all.
* A component that sets its node's `visible` in `update` shows or hides the node and its descendants that frame, not the next.
* The sky in a planar reflection (`PlanarReflectionCamera`, or any camera with an oblique near plane) is no longer stretched.
* `RenderStage.beforeScene` runs a `CustomRenderPass` before the view draws anything, so the same frame's materials can sample what it produces.
* `Texture2DArray` uploads layered data textures, sampled in `.fmat` materials through `sampler2DArray` parameters. Arrays work on the web backends, and on Metal and Vulkan with Flutter 3.50 or newer (`Texture2DArray.isSupported`).
* `Texture2D.fromData` builds a texture from raw texels in a `DataTextureFormat` (`r8`, `rg8`, `rgba8`, `r32Float`, `rgba16Float`, `rgba32Float`).
* `r8` and `rg8` textures whose rows are not a multiple of four bytes upload correctly on WebGL2.
* `OffAxisProjection` is a lens with four separate frustum edges (`fromAngles`, `fromMatrix`), the shape a headset gives for each eye.
* `RenderViewGroup` and `Scene.renderViewGroups` render views together, culling once and fitting and rendering the shadows once, so both eyes of a stereo pair shade identically.
* `RenderView.cullingFrustum` overrides the frustum a view culls against.
* `Scene.renderViewsToTargets` renders views into caller-owned textures (`ExternalRenderTarget`) from any frame loop and returns a `FrameCompletion`. On the web, `wrapExternalColorTarget` wraps a WebGL framebuffer or texture from `nativeGraphicsContext`.
* `ExternalRenderTarget.allocate` creates a target the package owns. On the web, `textureToPlatformImage` hands a texture to another WebGL context as an `ImageBitmap`.
* `ExternalRenderTarget.surfaceFrame` leases an image from a `GpuSurface`. The scene presents it after the frame's last GPU work, or discards it when the frame is skipped or throws.
* An `ExternalRenderTarget` in an sRGB format receives linear color so its image is encoded once, and `ExternalRenderTarget.backgroundColor` puts a color behind the scene.
* `WidgetHost` keeps a scene's `WidgetComponent`s live when it renders without a `SceneView`.
* On the web, `Texture.asImage()` after a pass that set a scissor no longer drops the pixels outside it.
* Two views with temporal anti-aliasing no longer share one history and reproject each other's frames.
* `SceneView.errorBuilder` shows a failed engine resource load (such as a shader bundle a web build could not fetch) with a `retry` callback, instead of leaving the view on its loading widget.
* Placeholder textures always bind with a nearest sampler, so on OpenGL ES, which keeps sampler state on the texture, an untextured slot no longer reads slightly under white depending on bind order.
* `Scene.warmUp` takes `extraNodes` (and `SceneView` takes `warmUpExtraNodes`), drawn only in the warm-up frames, so content added later compiles its pipelines before it first shows instead of stalling that frame.
* A sliced `Scene.warmUp` (`sliceBudget`, and `SceneView(warmUp: true)`) yields between slow pipeline builds and after the first sky bake. Its budget timed only creating each pipeline, while the backend compiles one when a pass first binds it, so it built everything in its first slice and blocked for the whole compile.
* With the `debug_views` hook user-define, the engine bundle keeps its plain fragment entries and adds twins built with the surface debug views, which materials draw with only while a view is active. Compiling the views in no longer slows every lit pipeline's first build; the bundle grows by the twins.
* A shader library on the WebGPU web backend loads its WGSL sidecar alone, without downloading the shader bundle.
* A shader library on the WebGPU web backend compiles each shader when it is first used, so a page no longer waits at load on shaders it never draws.
* glTF imports read `EXT_texture_webp` textures, so a model whose textures are only WebP loads instead of failing.
* The debug near-plane advisory no longer prints on reversed float depth (Metal and web), whose precision the near plane leaves alone.
* A shader library on the WebGL2 web backend compiles each shader when it is first used, so a page no longer waits at load on shaders it never draws.
* The WebGL2 web backend keeps every render target's framebuffer when a frame renders to more than 64 attachment combinations, instead of rebuilding and revalidating them each frame.
* glTF imports honor `KHR_node_visibility`, so a node marked hidden imports hidden along with its subtree.
* glTF imports play `KHR_animation_pointer` animations of node visibility, light color, intensity, range, and cone angles, material factors, and texture transforms. A pointer the engine can't drive warns and is skipped.
* Normal maps on meshes without tangents no longer read their green channel inverted, and anisotropy directions on them are no longer mirrored. The tangent frame derived from screen-space derivatives now matches the one supplied tangents give.
* `BloomSettings.referenceSize` measures the blur's spread against a shared render size, so views that each show part of one picture (a header and a taller overlay a character moves into) bloom alike.
* Texture rotation (`KHR_texture_transform`, `TextureTransform.rotation`, and `ApplyMaterialUvTransform` in `.fmat` materials) turns the UVs counter-clockwise as the extension specifies. It turned the other way, so a rotation tuned by eye needs its sign flipped.
* Rewriting an index buffer on the WebGL2 web backend no longer makes later draws fail with a `glDrawElements` "Insufficient buffer size" or "Vertex buffer is not big enough" error.
* Additive sprites and `.fmat` materials, bloom, and lens flares show over the content behind a scene with a transparent background, adding light to it. They were discarded wherever nothing opaque was drawn.
* Billboard, `Sprite`, and particle sizes scale with their node, so scaling an effect node scales its sprites along with their spacing and speed. A non-uniform scale sizes them by its smallest axis, ignoring an axis flattened to a disc. `BillboardGeometry.scaleSizesWithNode` (and `ParticleEmitterComponent.scaleSizesWithNode`) keeps sizes in world units instead.
* A billboard batch on a scaled node is no longer culled while still on screen.
* Shadowed and punctual-lit materials no longer run every shadow cascade and filter for every pixel on Windows (ANGLE). A shadowed scene on a ROG Ally went from 93 ms to 41 ms a frame.
* Lit materials compile about 60% faster on Windows (ANGLE), so the first frame that needs a new lit shader stalls for far less time. Warming up a shadowed scene with ambient occlusion went from 23.6 s to 9.5 s on a Radeon RX 580.
* Lit materials with shadows and point or spot lights draw faster on mobile GPUs. Shadow filters only run their full kernel at shadow edges, lights that miss a pixel are skipped, and unused emissive and occlusion reads are dropped. A shadowed, point-lit scene on OpenGL ES on a Galaxy A16 went from 7.9 to 10.8 fps.
* Lit materials on Windows (ANGLE) get their specular anti-aliasing back, and normal maps on meshes without tangents are no longer flattened.
* Loading a shader library again under the same asset key keeps its shader reflection, so a later `ShaderMaterial` no longer re-parses the bundle or skips its first draws.
* A widget test no longer fails with "A Timer is still pending" when it ends while a scene waits on the raster thread.
* The `lighting_features` hook user-define compiles lit features a project never uses (`irradiance_field`, `rect_area_lights`, `environment_blending`, `parallax_reflection`, `ambient_occlusion`, `point_shadows`) out of the engine's and the bundled physical materials' shaders, so their first draw compiles faster. Dropping the irradiance field alone can halve the lit shader's first-draw compile on Windows (ANGLE). A scene that uses a compiled-out feature draws without it and warns once in debug builds.
* A `RenderTexture` view no longer freezes while the GPU is a frame behind and a screen view renders anyway, such as after a resize.
* The depth prepass writes a single-channel `r32Float` target when no pass needs normals, a quarter of the memory and bandwidth. `RenderPassContext.sceneDepthLinear` keeps four channels when normals are written.
* Host-visible buffers on the WebGPU web backend upload far faster under dart2wasm. A frame sealing 248 KB of uniforms went from 19.4 ms to 3.7 ms.
* The WebGPU web backend encodes draws without allocating or searching its bindings by name, reusing cached pipelines and bind groups across draws.
* The WebGPU web backend waits on one queue fence for all the passes submitted in a turn instead of one per pass. Submitting a 12-pass frame went from 0.48 ms to 0.29 ms.
* Ambient occlusion, screen-space reflections, depth of field, and SMAA reuse each other's intermediate textures within a frame, holding 28 to 48 MB less at 1080p.
* The web backends keep two frames in flight, as Metal does. A 1080p PBR scene on WebGPU went from 11 to 55 fps.
* WebGL2 asks for the high-performance GPU, as WebGPU does, so machines with two GPUs render on the faster one.
* Sliced web texture loads yield with `scheduler.yield()` where the browser has it, so they no longer wait about 4 ms per yield.
* WebGL reports GPU completion through fences, so a GPU-bound scene paces its frames instead of stalling the rest of the app.
* WebGL skips render state calls that change nothing.
* Transient buffers, light index textures, and `MeshGeometry` attribute updates (`updatePositions` and the rest) reuse their allocations rather than reallocating each frame.
* A rate-limited `SceneView` whose ticker is running paints on its next vsync when a paced frame finishes, instead of repainting between ticks.
* `Scene.warmUp` renders into a scratch surface at the view's aspect ratio, so warming up a live scene no longer evicts its render targets, disturbs TAA and SSGI history, or invalidates cached shadow cascades.
* Shadow-casting spot and point lights each use their own `shadowMapResolution`, bias, and softness, instead of the first caster's or the directional light's.
* The shadow atlas packs its tiles in two dimensions and stays within 8192 texels, so a 2048 `DirectionalLight` with a shadow-casting spot no longer fails on mobile and web.
* God rays read the right cascades when spot or point lights also cast shadows.
* `SpotShadowInfo` gives each spot's atlas tile in `rects`; `firstTile`, `totalTiles`, and `tileResolution` are deprecated and read 0. `RenderPassContext.shadowInfo` adds a `cascade_atlas` vec4 placing the cascades.
* `Lighting.spotShadowDepthBias`, `spotShadowNormalBias`, and `spotShadowSoftness` are deprecated and unused.
* `PhysicallyBasedMaterial` and `UnlitMaterial` repack their texture transforms only when one changes, including an edit in place such as `transform.offset.x += 0.1`.
* On the web, a batch of KTX2 textures or mip chain builds yields to the browser between textures instead of freezing the page until the whole batch finishes. One large texture still blocks while it decodes.
* The WebGL2 web backend compiles shaders in parallel and checks a program's link only when it is first drawn, and `Scene.warmUp` starts every pipeline's compile before drawing with any. A warm-up on Windows (ANGLE) takes about half as long and no longer freezes the page while it compiles.
* Shader bundle reflection parses about 10x faster by copying each backend's output on its first read, so a `ShaderMaterial` on Apple platforms waits far less before its first draw.
* Build hooks that `flutter test` calls in process (`buildMaterials`, `buildTargetShaderBundleJson`) find the engine's shader includes instead of throwing.
* A skinned mesh imported offline is no longer culled while on screen in its rest pose, in one of several animations that move the same joint, or when its node sits apart from its skeleton.
* A skinned mesh loaded at runtime is culled when off screen instead of always drawing.
* Blended double-sided materials, such as glass, leaves, and cloth, show their back faces, and their near side draws over their far side.
* A `ShaderMaterial` or `.fmat` material with a vertex shader no longer breaks the line segments, billboards, and Gaussian splats it draws.
* Builds that share one flutter_scene in the pub cache (two projects, worktrees, or an app and its tests) no longer fail with `errno = 1224` on Windows or ship each other's half-written shaders. The build hook writes its intermediates into the building app's `.dart_tool/` and only its generated assets into the package.
* Two builds for different platforms saving flutter_scene's generated assets at once no longer drop each other's manifest entries or delete each other's files mid-write.
* Assigning `MeshPrimitive.material` or `MeshPrimitive.geometry` on a node already in a scene changes what it draws from the next frame. The assignment was ignored until the node left and rejoined a scene or got a new `Mesh`.
* Instanced draws and billboards on the WebGL2 backend no longer copy their instance data byte by byte in WebAssembly builds.
* `Scene.maxGpuFramesInFlight` defaults to 2 on iOS and macOS, so a scene the GPU has room for no longer drops to half its frame rate there. Other platforms keep 1, where a second frame slows the rest of the app.
* A color texture's CPU mip chain builds in about a third less time, through sRGB lookup tables that give the same bytes.
* `RenderTexture.dispose` releases the render targets it holds and clears `texture`; they stayed until the target was collected.
* On native, the render targets of a scene or `RenderTexture` count toward the Dart VM's external memory, so a scene dropped without `dispose` is collected as its GPU memory piles up. The collector saw only small wrappers and could leave gigabytes of dropped targets alive.
* Turning `SceneView.autoTick` off and back on continues the view's elapsed time from where it stopped. It threw in debug builds; in release builds the elapsed time started over, and a view with `maxFrameRate` stayed frozen until the new ticker passed the old deadline.
* `Texture2D.fromImage` builds its mip chain on a background isolate, so loading a model's PNG and JPEG textures at runtime on native platforms no longer holds up frames while each one downsamples.
* Shadow slots for spot and point lights go to the lights whose shadows can be seen. A light whose range misses every view no longer takes a slot or renders its depth passes, and when more remain than slots, the largest on screen win. `Scene.isShadowCasterDropped` names the in-view lights the budget left out.

## 0.24.3

* A frame that re-presents its previous image while the GPU catches up no longer uploads joint matrices or light data first. On Vulkan each upload waited for the GPU backlog, so a GPU-bound scene with skinned meshes or moving lights blocked the UI thread for about a frame of GPU time (230 ms down to 40 ms at p95 on a Galaxy A16).
* Meshes lit by point and spot lights batch into instanced draws again. Every item got its own light list, so any ranged light split every batch; items with identical lists now share one, and froxel-lit views ignore the lists.
* Lit materials draw with a lean shader when the scene uses no irradiance field, rect area lights, environment cross-fade, parallax reflection box, ambient occlusion, or point-light shadows. It stops the full shader spilling registers on mobile GPUs (frames 1.5 to 1.8x faster on a Mali-G57) and adds about 250 KB compressed to each platform's shader bundle.
* `Scene.warmUp` takes `allShadingTiers` (and `SceneView` takes `warmUpAllShadingTiers`), which also compiles the shader tier the scene is not using, so turning one of those features on or off later does not stall a frame.
* `Camera.right`, `Camera.horizontalForward`, and `Camera.horizontalRight`, plus `Node.forward`, `Node.right`, and `Node.up`, give the world-space basis for movement and aiming without deriving it by hand.

## 0.24.2

* `Scene.dispose` drops the render targets and history textures a scene keeps across frames, so they no longer wait on the scene object being collected. A disposed scene throws a `StateError` on render.
* `SceneView.declarative` disposes the scene it owns when it unmounts.
* Temporal anti-aliasing's `objectMotion` works on the web. Its velocity shaders failed to link on WebGL2, so every frame threw.
* An object that stops moving no longer keeps reporting its last step in the velocity buffer, so temporal anti-aliasing stops reprojecting it as if it still moved.
* Scenes drawn in the same frame pace the GPU together, so a second `SceneView` (a portal or picture-in-picture view) no longer freezes on its last image while the first one renders. Regressed in 0.24.0.
* Directional shadows fade to lit over the last tenth of `shadowMaxDistance` (at least `shadowFadeRange`), so distant shadows no longer switch off a strip at a time as the camera moves and the cached shadow tiles re-centre. Surfaces past the fade skip shadow sampling.

## 0.24.1

* On Apple platforms, a `ShaderMaterial` whose fragment shader reads a varying its vertex shader does not write at that location and type is skipped with a message naming the varying, instead of crashing the app on Flutter 3.47. `Scene.preload` also waits for the shader reflection the check reads.
* An alpha-masked or LOD cross-fading mesh whose layers overlap shades its nearest layer again, instead of leaving a hole wherever a farther layer comes first in its index order. Regressed in 0.24.0.
* Lit, unlit, and `.fmat` shaders build about twice as fast in browsers on Windows, close to 0.23, where a new material could stall its first frame for tens of seconds. Regressed in 0.24.0.
* The surface debug views' material channels are compiled in only when the app sets `hooks: user_defines: flutter_scene: debug_views: true` (plus `flutter_scene_debug_views: true` under the app's name if its hook builds materials or engine assets). Without it a view shows the geometry and identity channels and prints how to turn the rest on.
* `buildMaterials` and `buildEngineAssets` take `debugViews`.
* Experimental WebGPU backend for web builds, enabled with `--dart-define=flutter_scene.webgpu=true` plus `flutter_scene_webgpu: true` under `hooks: user_defines:` for flutter_scene and the app. WebGL2 stays the default.

## 0.24.0

* Bloom weights an isolated extreme pixel down against its neighbors before blurring (`BloomSettings.fireflySuppression`, on by default), so a mirror glint of a small intense light no longer floods the frame or strobes, while bright regions bloom in full.
* `BloomSettings.highlight` (default 1000) softly compresses extreme pixels before they bloom, so ordinary highlights pass nearly unchanged but no pixel floods the frame. 0 turns it off.
* `PointLight.radius` and `SpotLight.radius` give a light a physical size, so glossy reflections widen to the emitter instead of peaking at a point, and the near-field falloff stops at its surface.
* Opaque materials no longer `discard`, so mobile GPUs keep early depth testing and hidden-surface removal on for every opaque draw (frames 2.5 to 6x faster on a Mali-G57). Alpha-masked and LOD cross-fading draws cut out through a depth pre-draw instead; translucent cross-fades fade by opacity.
* An alpha-masked `PhysicalMaterial` without a base color texture masks its shadows and depth by its vertex and factor alpha.
* `Material.depthLayer` (`.fmat` `depth_layer:`) orders surfaces that share a plane. A higher layer draws over a lower one at any distance, so signs, screens, and road paint laid on a surface stop flickering (z-fighting).
* Scenes store reversed float depth where the device supports it (Metal, and WebGL2 with `EXT_clip_control`) and rasterize with a near plane fitted to visible content each frame, so distant surfaces centimetres apart stay distinct. `Scene.reversedDepth` and `Scene.fitNearPlane` turn each off; projections and picking keep the authored planes.
* `PerspectiveProjection` and `PerspectiveCamera` accept an infinite far plane (`.fscene` `infiniteFar`).
* `Scene.probeDepthConflicts` names each pair of nodes that trades pixels as the camera moves, and `DebugOverlay.depthConflicts` marks them live.
* `Scene.findCoplanarOverlaps` lists faces that overlap in one plane, with the length that fixes a repeated piece; debug builds print it once the scene settles.
* `SurfaceDebugChannel.depthGap` shows the gap two surfaces need at each pixel to keep their order.
* `Scene.coplanarTieBreak` (experimental) gives unlayered exact overlaps a stable winner.
* Custom `ShaderMaterial` vertex shaders that write clip depth themselves (a sky at `z = w`) need `Scene.reversedDepth = false`; ones that use `camera_transform` are unaffected.
* `loadScene` and the async `.fsceneb` loaders parse on a background isolate; `readFscenebAsync` is exported from `fscene.dart`.
* Generated mip chains upload in one submission instead of one per level.
* `Texture2D.fromImage(opaque: true)` wraps the image's GPU texture instead of reading it back, when no mip chain is needed.
* `Scene.warmUp` waits for the raster thread before drawing, so OpenGL ES pipeline compiles no longer stall the UI thread behind a swap.
* Fixed shadows striping on half-precision GPUs (Mali, Adreno, software GL) since material shaders default to mediump; the shadow map and punctual light data samplers are declared highp again (#234).
* Fixed lit materials writing NaN at sharp specular highlights viewed at grazing angles on half-precision GPUs, which reflections, depth of field and bloom spread into screen-filling flashes.
* The bloom and depth of field prefilters map a NaN pixel to black instead of to the half-float maximum, so a stray NaN from any shader can no longer flood the screen with bloom.
* The shaders behind `PhysicallyBasedMaterial` extensions and `ShadowCatcherMaterial`, and the SMAA tables, load on first use instead of delaying every scene's first frame; `Scene.preload` loads them up front.
* Generated scenes, textures, and materials rebuild when the flutter_scene code that writes them changes, so an upgrade no longer reuses outputs from the old importer, encoder, or `.fmat` compiler.
* Custom vertex attributes no longer have to match between mesh and material. A declared attribute the mesh lacks reads zero instead of crashing or reading garbage, and materials that do not declare a mesh's attribute draw it instead of skipping it (#440).
* `.fmat` samplers declared with `hint: default_black` or `hint: default_transparent` sample a black or transparent placeholder until a texture is set; both used to sample white.
* A draw the backend refuses is skipped instead of throwing out of `paint`, and a pipeline that keeps failing (an OpenGL ES driver that cannot compile its shader) is dropped and reported once (#444).
* Fixed a crash on M3 and newer Macs and recent iPhones (macOS and iOS 26+) when drawing a lit material with directional shadows; the lit shaders no longer inline their lighting twice (#436).
* Fixed bloom stamping a grid of square copies around bright highlights and popping as they moved. The first mip averages each texel's whole source footprint, the upsample tent no longer spreads its taps apart, `BloomSettings.scatter` weights the wider mips instead, and the resolve magnifies bloom with a B-spline.
* Fixed a native crash on Impeller Vulkan when cached static shadows re-rendered after a resize, a render-target release, or from a second view (#431).
* Runtime-imported glTF textures honor their sampler's per-axis wrap modes (`CLAMP_TO_EDGE`, `MIRRORED_REPEAT`) and `NEAREST` filters instead of always repeating.
* ETC1S KTX2 textures (`KHR_texture_basisu`) transcode to BC or ETC2 blocks on devices that sample them, instead of decoding to rgba8.
* `buildTextures(encoding: TextureEncoding.etc1s(quality: ...))` cooks textures to standard ETC1S KTX2 with a pure-Dart encoder, several times smaller than `.fstex`; `encodings` sets it per source.
* Fixed morph targets on unskinned meshes not deforming on the GPU path; their weights animated but the mesh drew in its base pose (#428).
* Morphed mesh bounds grow to cover every weight a node draws with, including weights below 0 or above 1, so animated blend shapes are no longer culled while on screen.
* Setting `Node.highlightColor` between a tick and the next draw no longer throws inside the selection outline pass; the outline draws white for that frame and takes the color on the next.
* Punctual light data textures skip uploads that would not change them, saving a synchronous upload per texture per frame on drivers like Android Vulkan.
* `Scene.warmUp(sliceBudget:)` compiles pipelines a slice at a time and yields between slices, so a slow device keeps answering input; `SceneView(warmUp: true)` now warms up this way.
* Lit `.fmat` materials can define `Light()`, `Ambient()`, and `Composite()` hooks to shade each light with their own BRDF, adjust the image-based lighting inputs, and combine the lit lobes themselves; `Light()` also sees each light's table row and shadow slot.
* Lit `.fmat` materials can set `environment_lighting: false` to compile out the engine's environment lighting and supply their own indirect light in `Composite()`.
* `.fmat` `Vertex()` hooks read `vertex.model_transform`, the object-to-world transform, so a vertex stage can build geometry in object space and place it itself.
* Fixed image-based lighting adding the specular multiscatter energy to the diffuse lobe instead of subtracting it, which brightened rough surfaces, partly metallic ones most.
* `.fmat` `alpha_to_coverage: true` turns an opaque material's alpha into MSAA coverage for crisp, sort-free cutouts such as foliage cards (a dithered cutout on OpenGL ES and WebGL2), and cuts its depth prepass and shadows by the same alpha.
* `SpotLight.shadowFieldOfView` narrows a spot's shadow frustum inside its cone, spending the tile's texels on the core of a wide, soft-edged cone.
* `PointLight.falloffExponent` and `SpotLight.falloffExponent` accept 0, which turns off distance falloff and leaves only the `range` window; they used to clamp to 0.1.
* Custom render passes read each casting spot's shadow matrix and atlas tile from `RenderPassContext.spotShadows` (`SpotShadowInfo`).
* `RenderTexture(linearColor: true)` captures the view's linear HDR scene color with no post-processing or tone mapping, for mirrors and probes composited in HDR; MSAA still applies when the view asks for it.
* `PlanarReflectionCamera` is public, so an app can render its own mirror into a `RenderTexture` with the reflected camera and an oblique near plane at the mirror.
* `Node.renderOrder` sorts a node's draws ahead of everything else in their pass, pinning the order of overlapping translucent surfaces that depth sorting gets wrong.
* `MeshPrimitive.drawSelector` and `InstancedMesh.drawSelector` take a `MeshDrawSelector` that picks how many leading instances and which index range each color, depth, or shadow draw uses, for detail that depends on the pass or camera.
* An `InstancedMesh` whose instances stop changing keeps its instance data in a device buffer, so its draws stop copying every instance each frame.
* Double-sided materials cast shadows from both faces, so cards turned away from the light no longer drop out of the shadow map.
* Fixed a Metal crash when a `.fmat` named a declared sampler without reading it (in a comment or code the compiler removes); every declared sampler now stays in the compiled shader.
* `buildScenes` and `buildMaterials` rerun when a source is added or removed in a subdirectory, not only at the top of the discovery root.
* Image and HDR sky backgrounds no longer draw a one-pixel line where the panorama wraps or a fan of wedges at the poles; the sky picks its mip level from the projection instead of screen derivatives.
* `.fscene` documents keep data this build does not read through a load and save, and a property with an unknown tag loads as an inert `UnknownValue` (exported from `fscene.dart`) instead of failing the document.
* Render textures share the screen view's spot and point shadow tiles when no directional light casts, so mirrors no longer re-render them. Their casters draw from the screen view's camera.
* A `.fmat` vertex stage that reads custom or per-instance attributes runs in depth and shadow passes too, so geometry it moves casts the shadow it draws.
* After-scene custom passes that read depth see translucent surfaces that write depth, so a depth-based fog or composite no longer paints over them.
* `.fmat` `effects_depth: true` puts a translucent surface in the depth that depth of field and custom passes read, cut by its alpha, without writing depth in the color pass (fins, hair cards).
* `Scene.debug.splitView` shows a second surface debug view left of `Scene.debug.split`, so a wipe can run between two channels instead of against the lit image.
* Debug overlays follow `Scene.debug.split`, drawn only on the view side, and `Scene.debug.splitOverlays` draws overlays on the other side, so a wireframe can wipe in and out.
* Depth of field spreads an out-of-focus foreground object's blur past its silhouette over its full blur radius, while the in-focus background beside it stays sharp.
* `SceneView.maxFrameRate` caps rendering at an even cadence, every other refresh for 60 on a 120 Hz display.
* Transient GPU buffers are recycled by idle age, so a loaded scene stops allocating per frame.
* `Geometry.uploadVertexStreams` uploads vertex streams in a caller-defined format, and `Geometry.setDepthOnlyVertex` gives such a mesh a position-only shader for shadows and the depth prepass.
* A geometry with a declared vertex layout draws depth through its own vertex shader instead of the engine's position-only one, which misread any first stream that was not a float position.
* Integer vertex formats work on the web backend.
* `MeshGeometry` attributes left out at construction bind shared default streams instead of uploading per-mesh defaults.
* A light that turns by a few degrees refreshes cached shadow cascades one per frame instead of re-rendering all of them in one frame, and keeps their textures.
* Encoding a frame allocates far less per draw and per node (uniform slots, pipeline lookups, sort depth, transient staging, uniform scratches).
* A view keeps render targets for its two most recent sizes, so a render scale toggling between two resolutions no longer reallocates.
* Lit `.fmat` materials can set `directional_light: false` to compile out the directional light.
* Fixed unlit `.fmat` materials drawing nothing on Impeller Vulkan. Their shader carried an unread radiance block that collided with the vertex stage's frame block in the pipeline layout, which some drivers reject; the block is now compiled out where nothing reads it.
* Display-referred surfaces. `Material.displayReferred` (settable on `UnlitMaterial`) marks a surface whose color is already final screen values, so it draws past the tone curve into its own layer and composites onto the resolved image with its colors unchanged. `WidgetComponent` turns it on for the material it owns, fixing captured widgets arriving dark and dark tones crushed (#382); pass `displayReferred: false` for a screen that should read as a lit object. The layer is still occluded by opaque geometry, but takes no exposure, grading, tone mapping, fog, bloom or depth of field, casts no shadow, and does not order against translucent geometry.
* Web decodes glTF, `.fscene`, and asset textures in the browser and builds their mip chains on the GPU, so large images no longer render in pieces and no longer stall the main thread.
* `Texture2D.fromEncodedBytes` uploads an encoded image. It, `Texture2D.fromAsset`, and the glTF loaders take a size cap that scales larger images down as they decode.
* Web wasm builds now enable anisotropic filtering, which a mistyped limit query had silently disabled.
* Web mesh uploads give vertex and index data a GL buffer each, written straight through, instead of one shared buffer mirrored in Dart and uploaded twice. Meshes outside a `GeometryBufferArena` upload about half the bytes, and far faster under wasm.
* `Geometry.uploadVertexData` takes `TypedData` rather than `ByteData` for its vertices and indices, so an upload keeps the element type it was packed as. Subclasses overriding it must widen their parameters to match.
* `OrthographicCamera` and `OrthographicProjection` add parallel projection, sized by `OrthographicSize` (full world extents with height, width, contain, cover, or stretch fitting, or a fixed `pixelsPerUnit`) plus `zoom`, `offset`, and a `near` that may be negative.
* `CameraProjection.getProjectionMatrixForViewport` lets a projection size its volume from the view's logical size, which rendering and picking both resolve against.
* Shadows, AO, SSR, TAA, depth of field, god rays, GI, planar reflections, froxel lighting, LOD, and custom-pass depth/normals all work under orthographic and custom projections.
* `#include <view_projection.glsl>` reconstructs view positions for any projection; `PostCameraInfo` carries its axis offset and orthographic flag in the formerly unused `w` slots.
* `.fscene` cameras serialize orthographic projections, the editor draws their view volume, and `OrbitCameraController` dollies an orthographic camera by zoom.
* Gaussian splats sort back to front and evaluate view-dependent color under orthographic cameras.
* BREAKING: `Lighting` takes `projectionScaleX/Y`, `projectionOffsetX/Y`, and `orthographic` in place of `tanHalfFovX/Y`, which remain as deprecated getters.
* The vertex stage writes the world normal and tangent varyings at unit length, so a model authored at a small scale no longer lights black on GPUs that flush its tiny normals to zero in mediump varyings.
* Screen-size LOD applies to every perspective camera, not only `PerspectiveCamera`.
* Apps ship each engine shader bundle once and only for their own platform; a shared pub cache used to ship every platform's bundles, twice with data assets enabled.
* `dart run flutter_scene:init` lists a directory per platform in the app's pubspec so the app's own generated shaders ship only for their platform too; rerun it in an existing app.
* `Scene.addTickListener` runs a `SceneTickListener` at the start of every tick and before every fixed step, ahead of all components, for per-frame sampling such as input.
* `FlyCameraController.setMoveInput` drives movement from a gamepad, touch controls, or an input system, summing with the keys and keeping analog magnitude.
* Cascaded shadows skip casters that cannot shadow anything the camera shades, cutting shadow-pass draws with no change to the rendered image.
* Skinned vertex shaders normalize the four joint weights, so a mesh exported with weights summing to slightly under 1 no longer stretches toward the origin as it moves away from it.
* `releaseTransientRenderTargets()` drops the render graph's pooled attachments (shadow atlas, scene color, depth, the post-process chain) and returns the bytes released; they reallocate on the next frame that needs them.
* Pooled render targets are released automatically on platform memory pressure (`releaseRenderTargetsOnMemoryPressure` turns that off), and `takeMemoryReport()` reports them as a `render targets` category.
* Surface debug views. `Scene.debug.view` shows a resolved material channel (base color, roughness, metallic, every physical field), a geometry attribute (normals, tangents, UV sets, vertex color, face orientation, UV checkers), an identity color per object or material, or a validation flag (NaN/Inf, albedo range, non-binary metallic, missing tangents, UV range) in place of the lit result, on every material including `.fmat` ones, at runtime in any build. `Scene.debug.split` compares a view against the lit image, `DebugView` carries a range, gain, and out-of-range policy, `Node.debugView` overrides or excludes a subtree, and `Scene.debug.overlays` adds a wireframe drawn through each mesh's own vertex path. `DebugViewRegistry` lists the views by id for tools; a `.fmat` shows any value through `material.debug` and the `custom` channel.
* `GeometryBufferArena` fills the first block with room instead of abandoning a block's tail once an upload does not fit, and its docs now say it never reclaims space.
* `DebugDraw.flushInto` rebuilds one updatable line geometry in place each frame (`DebugDraw.createGeometry` makes it) instead of allocating a geometry per flush; the Kit example uses it.
* `Scene.renderStats` reports every frame's draw, instance, vertex, culling, batching, and pipeline counters per view and per pass with CPU times, plus a bounded history; the render graph also emits a `dart:developer` timeline event per pass for DevTools.
* `ShaderReflection` parses any loaded shader bundle into per-shader, per-backend reflection (inputs, uniform block layouts, texture bindings, entrypoint) and the compiled source for every backend it holds, maps shader objects back to their names, and decodes packed uniform bytes through the layout.
* A render graph capture now records every draw call (`CapturedDraw`, with node, material, shader pair, pipeline, counts, batch size, why an opaque run ended, and the uniform blocks bound for it) and every skipped item with its reason.
* `RenderGraphCaptureResult.toJson` and `fromJson` serialize a capture with PNG thumbnails and decoded uniforms, so a capture can be attached to a bug report and opened elsewhere.
* `.fmat` compile failures expose parsed diagnostics (`FmatCompileException.diagnostics`) with line numbers, and `shaderSourceWindow` renders the marked source around one.
* Projected box decals via `DecalNode`, an oriented projection volume that paints a `.fmat` material onto whatever opaque surfaces it intersects (scorch marks, splats), with no mesh work at the impact site.
* Radial screen distortion pulses via `Scene.screenDistortion`, expanding shockwave rings that warp the composed image with optional chromatic fringing.
* `.fmat` materials accept `blending: additive` alongside `opaque`/`alpha`, and `depth_write`/`depth_test` configure the translucent depth state.
* Barycentric wireframe helpers, `#include <wireframe.glsl>` plus `MeshData.unweld` barycentric attributes, for wireframe and scan-line overlays on any mesh.
* `MaterialGroup` pushes one parameter value to a heterogeneous set of materials, skipping names a member does not declare.
* Unlit `.fmat` materials may declare `engine_inputs`; the screen accessors gain `GetSceneWorldPosition`, materials that read scene depth get it at full resolution, and `scene_color_reach` bounds a reader so disjoint readers share one scene-color capture.
* A draw whose render pipeline the backend rejects is skipped with a one-time console message naming the material and geometry, instead of failing the whole frame from inside paint.
* A render pipeline build that stalls a frame (8ms or more, always on its first draw) is reported in debug builds with the material and geometry that triggered it, so the fix (drawing it once behind a load screen) has a target.
* `Scene.shadowCasterOverflowCount` and `Scene.isShadowCasterGranted` report the lights whose authored shadow is not being drawn, since the shared shadow atlas caps shadow-casting spots and point lights (four each) and the lights past the cap previously went dark silently.
* `Scene.globalIlluminationProbeGrid` reports the probe lattice the irradiance field resolved this frame (origin, spacing, and probe counts as an `IrradianceProbeGrid`), so an editor or debug overlay can draw where the probes actually are instead of re-deriving a placement that depends on the volume mode, camera, and scene bounds.
* `Node.shadowCastingMode` selects how a node's meshes cast: `on`, `off` (excluded from every shadow map while still drawing), `doubleSided` (casts from every face, closing light leaks through single-sided geometry), or `shadowsOnly` (casts while staying out of the color image, for proxy and off-screen occluders). Replaces `Node.castsShadows`, which stays as a deprecated two-state view of it, and is carried by `.fscene` documents and the editor's node inspector.
* `SpotLight.shadowCasterChannelMask` and `PointLight.shadowCasterChannelMask` drop casters from one light's shadow map by light channel, matching `DirectionalLight`'s, so a node can be lit by a light without casting into it.
* Point lights cast shadows: `PointLight.castsShadow` plus per-light resolution, near, bias, softness, and caster-face controls. Six 90-degree cube faces render into the shared shadow atlas (four quarter-resolution faces per tile, two tiles per light) and the lit shader picks the face by the dominant axis of the light-to-fragment vector, so point shadows cost no new samplers or shader variants. A limited number of point casters render per frame; the rest shade unshadowed.
* `Scene.smaa` (`SmaaSettings`) tunes SMAA's edge threshold, search steps, and corner rounding at runtime, previously compile-time constants.
* `.fscene` stage effects now apply and serialize temporal anti-aliasing tuning and SMAA quality (the fields previously round-tripped through documents without reaching the scene).
* The bundled agent skills cover this release (`flutter_scene-idioms` v14, `flutter_scene-kit` v7, `flutter_scene-looks` v5, `flutter_scene-performance` v3, `flutter_scene-procedural` v4, `flutter_scene-verification-loop` v4), including game input through `flutter_scene_input`. Run `dart run flutter_scene:skills` to update installed copies.
* Switching `Scene.antiAliasingMode` from `msaa` to another mode on the OpenGL ES backend no longer renders without a depth test (far surfaces drew over near ones); pooled color targets now keep a separate texture per depth attachment setup.
* `Scene.renderQuality` (`RenderQualitySettings`) puts the automatic settings on a quality ladder: `AntiAliasingMode.auto` and the scene color capture budget follow the tier (web and Linux desktop start at medium, everything else at high), and `adaptive` lowers the render scale and then the tier from measured frame periods when frames overrun `targetFrameRate`, recovering when they keep it. `Scene.effectiveRenderQualityTier` and `Scene.adaptiveRenderScale` report what is in effect.
* `Scene.sceneColorCaptureBatches` caps how many scene color captures a frame opens for overlapping transmissive readers (1 makes them all share one snapshot), the biggest lever on tiled and low-end GPUs; null follows the quality tier.
* Smooth transmission (zero roughness, or an index of refraction of 1) no longer builds the rough-transmission filter pyramid every capture, which the shader never sampled.
* Material fragment shaders default to mediump with explicit highp on positions, coordinates, depth, and the HDR accumulators (see `shaders/PRECISION.md`), so GPUs that run half precision faster (Mali, Adreno, the web) shade the standard and physical materials at their fp16 rate. Metal is unaffected. A `.fmat` body inherits the default and should declare `highp` on positions or coordinates it computes itself; `noise.glsl` runs in highp regardless, since its parity with the Dart port is a float32 contract.
* `Scene.maxGpuFramesInFlight` paces the GPU: once that many frames of GPU work are still running, a screen view presents its previous image instead of encoding a new frame, so a GPU-bound scene no longer stalls the UI thread on the Vulkan and Metal backends, which queue work from the calling thread. The default of 1 keeps the UI thread free for about a tenth of GPU throughput; 2 keeps the throughput but only halves the stall. `Scene.pacedFrameCount` counts the frames it held, and `Scene.repaintRequested` notifies when the held frame can be painted, so a view that repaints only on demand still shows it (`SceneView` listens).
* `ThirdPersonControllerComponent.rotatesToMovement` keeps the node's authored rotation while still moving it, and `yaw` exposes the smoothed heading, now seeded from the node's rotation instead of snapping to zero on the first step.
* `DebugDraw.colliders` wireframes every physics collider in a node subtree, posed the way the simulation sees it, and `DebugDraw.shape` draws one `Shape` at a given transform. Triggers draw in their own color.
* `SceneView` measures `onTick` deltas with a wall clock instead of the ticker's frame-begin timestamps, whose deltas alternate between tiny and double-length values under GPU load and stagger any motion integrated against them. The new `SceneView.clock` injects a clock for tests and time-controlling drivers; the ambient `package:clock` clock (faked under `flutter_test`) is the default.
* `Scene.punctualLightOverflowCount` reports how many drawable items dropped punctual lights last frame because more lights reached them than the per-object budget shades.
* A `-split<N>` suffix on a glTF node name splits its mesh into grid-cell child meshes at import (whole triangles binned by world-space centroid into `N`-unit cells, children named `Ground_x0_z3`), so a level-spanning mesh culls and receives punctual lights per cell; the split reapplies on every re-import.
* Punctual lights shade through per-view froxel clustering (screen tiles crossed with exponential depth slices, each shading only the lights that reach it), removing the per-object light cap, so a large mesh reached by many lights shades them all and no draw carries light state. Perspective views cluster automatically; orthographic views and frames using light channel masks keep the per-object lists, and `Scene.punctualLightClustering` disables clustering for comparison.
* The punctual light loop is dynamically bounded (every compiled shader dialect is GLSL ES 3.00 or newer), so drivers cannot unroll it, and a froxel holds up to 255 lights.
* Normals transform by the inverse-transpose of the model matrix, so a node under non-uniform scale or shear lights the same as the shape modelled at that size.
* BREAKING for classes that `implements` rather than extends these types: `Geometry` gained `uploadVertexStreams` and `setDepthOnlyVertex`, `Material` gained `depthLayer` and `displayReferred`, `Camera` gained `projectToScreenUv`, `CameraProjection` gained `getProjectionMatrixForViewport`, and `ComponentCodec` gained `writeLiveProperty`, all with default implementations, alongside several internal engine members. `IrradianceFieldBakeStepper` takes a required `pointShadowFrame`, and its `renderView` callback receives it.
* BREAKING: `Scene.initializeStaticResources()` completes with its error instead of normally, so a failed shader-bundle or material load now reaches the caller rather than only `dart:developer` `log()` (which web never showed). Awaiting it without a `try`/`catch` throws where it previously continued; wrap the call, or use a `SceneView`, which reports the failure and stays on its `loadingBuilder`. `baseShaderLibrary` names that cause too, rather than telling you to await the call that already failed.
* A rejected collider names the node it was on and the degenerate cases that cause the rejection.
* Batching comparators cache their identity keys, `sceneSortDepth` allocates nothing, and instance batch objects are pooled, cutting per-frame work that multiplies across shadow, depth-prepass, and reflection views.
* Allow `code_assets` 2.x.
* Fix vertex-attribute traffic on the web backend growing quadratically across same-pipeline draws.
* On web, shader bundles and their generated JSON revalidate with the server on load, so a browser cache can no longer pair a previous build's bundle with new Dart code.
* Spatial audio follows a `SceneView`'s camera (or `cameraBuilder`) when no scene camera or `AudioListener` is set, instead of a listener stuck at the origin.
* Fix the mip-sampling probe reporting the base-mip clamp on hardware that samples mip chains correctly, about one cold run in three on a Mali-G57. It read its render target back without waiting for the draw, which the OpenGL ES backend runs on the raster thread, so an unrendered target answered with whatever its memory held. A false reading dropped every uploaded mip chain for the life of the process and moved image-based lighting to the radiance atlas, silently.
* The split-sum environment BRDF ships precomputed as `assets/dfg.bin` instead of being integrated at every cold start, taking `Scene.initializeStaticResources()` from 274ms to under 20ms on a Galaxy A16. The table is a constant, so the asset is bit-identical to the integration; an app that trims it still gets a correct table, built off the render isolate and with a message saying what it costs.
* The CPU mip build is roughly twice as fast for color and normal textures: the content switch moved out of the per-texel loop, the normal filter's taps are unrolled, and the sRGB decode reads a 256-entry table instead of calling `pow` three times per texel. A 2048-square color chain drops from 141ms to 55ms.
* Radiance prefiltering fills one roughness band per frame instead of submitting the whole atlas as a single draw. That draw was ~850ms of GPU work on a Mali-G57, and because it lands inside a Flutter frame the display froze until the driver's buffer-queue timeout; a cold start that built two environments spent 1.7 seconds of 3.1 frozen. The texture is returned immediately and sharpens over the following frames, and `EnvironmentMap.radianceComplete` waits for the finished result.
* The radiance prefilter takes its mirror band directly rather than integrating a delta lobe 256 times, and generates its samples from a rank-1 lattice instead of a float-emulated radical inverse whose loop cost more than the texture fetches it fed. Together about half the prefilter's GPU cost, with no change to the rendered result.
* Fixed animating glTF rigs with a joint named `root`, whose channels drove the import root instead, dropping the Z flip and leaving the joint still.
* On web, `EnvironmentMap.fromEquirectImageAsset` and `imageFromBytes(maxWidth:)` no longer fail with "ImageDescriptor.width is not supported".
* The Dart noise (`FastNoiseLite`, `noiseCurl3`, particle turbulence) now matches native exactly on web; 3D OpenSimplex2 previously returned huge values there, driving particles to NaN.
* On web, an int `.fmat` parameter saved into an `.fscene` document keeps its int type instead of becoming a double.

## 0.23.0

* Build hooks no longer crash on a target OS `package:code_assets` cannot name, which is how a third-party embedder announces tvOS or visionOS.
* tvOS, visionOS, and watchOS select the iOS Metal shader variant, so an app on an Apple embedded platform finds its shader bundles and materials instead of looking for a target nothing builds.
* Added `package:flutter_scene/kit.dart`, high-level gameplay, camera boom, character controller, day/night cycle, water surface, audio, pooling, and debug visualization components.
* BREAKING: model-space front faces wind Counter-Clockwise (CCW) now, across primitives, procedural builders, materials, and `.fscene` version 5, matching glTF and the rest of the ecosystem. Version 4 documents swap index pairs on read and version 4 containers migrate at realization, so assets need no action, but hand-authored index buffers and custom `Geometry` subclasses wind the other way and need their triangles swapped.
* World-space global illumination via `Scene.globalIllumination`, a grid of octahedral irradiance probes fed by scattering the visible surfaces' shaded radiance, so bounce light persists for geometry the camera is not looking at and colored bleed reads correctly. Off by default.
* Probe visibility via `GlobalIlluminationSettings.visibility`, per-direction depth moments and a Chebyshev bound so the field does not leak through walls.
* Emissive surfaces light the probe field, scaled by `GlobalIlluminationSettings.emissiveGiBoost` so a small bright emitter can light a room without brightening the direct image.
* Offline and progressive irradiance field baking via `Scene.bakeIrradianceField` and `IrradianceFieldBakeStepper`.
* `IrradianceVolumeComponent` places the irradiance volume on a node, for authored placement instead of fitting the scene or following the camera.
* `Scene.invalidateGlobalIllumination` discards the accumulated field so it refills from scratch after a hard camera cut.
* The lit shaders read the environment's diffuse coefficients with `texelFetch` from a texture the probe atlas extends, so global illumination costs no additional fragment sampler.
* Add the `flutter_scene-kit` agent skill, covering the gameplay, camera rig, character controller, day/night, water, audio, pooling, and debug components in `kit.dart`.
* Update `flutter_scene-idioms` skill (v4) with the reflection probes and lens flares the engine gained, and the traps that came with them.
* Update `flutter_scene-performance` skill (v2) with SMAA's cost next to FXAA and the per-frame reflection-probe recapture trap.
* Update `flutter_scene-procedural` skill (v2) with natural formation recipes (rock fractures, incised trails, pebble scatter, Gerstner waves, tree branching, and procedural island topographies).
* Update `flutter_scene-looks` skill (v4) with micro-surface and anti-waxiness tuning guidance.
* Update `flutter_scene-verification-loop` skill (v2) with empirical verification disciplines and blind-pairwise review rules.
* Temporal anti-aliasing via `AntiAliasingMode.taa` and `Scene.temporalAntiAliasing`, reprojecting history with camera subpixel jittering, motion vectors for unskinned and skinned geometry, and variance-guided history clamping.
* Geometric specular anti-aliasing adapts specular roughness based on screen-space normal derivatives to suppress high-frequency specular shimmer on subpixel geometry and grazing angles; `Material.specularAaThreshold` configures the threshold.
* `DirectionalShadowFilter.bilinearPcf` continuous 2x2 bilinear percentage-closer filtering.
* `CameraProjection.getProjectionMatrix` adds an optional named `jitter` parameter for temporal subpixel sampling.
* Direct lighting modulates specular and clearcoat terms with `sun_visibility`.
* Added `ExternalTexture`, a `TextureSource` fed by a platform texture id (video, camera preview) with optional `colorFilter`, captured through the compositor on frames that sample it.
* Generated scene registries are cached per asset bundle.
* `.fsceneb` payload chunks compress with gzip, cutting file sizes by ~73% in exchange for higher load-time decompression CPU.
* Static render items skip per-frame property re-assignment when their transform and bounds are unchanged.
* Instanced mesh static shadow updates track component visibility changes correctly.
* Widget-surface pointer forwarding dispatches events in the framework's global space (with the host's transform in the hit path), so widgets that convert `globalPosition` through render objects (Slider, text selection) work when the scene view is not at the window origin.
* The standard PBR shader ships a no-shadow variant, selected automatically for draws with no shadow atlas bound, roughly halving the compiled fragment program for shadow-less scenes on mobile GPUs; it also skips its five per-texture UV-transform evaluations when every transform is identity.
* `PhysicallyBasedMaterial` keeps a scalar `ior`, `specular`, and `specularColor` on the standard shader by folding them into its dielectric reflectance (the `KHR_materials_ior` / `KHR_materials_specular` formula the physical shader uses), so only specular textures and the layered features select the heavier physical variant.
* The model scale is no longer interpolated per fragment (`v_model_scale` left the vertex output interface, cutting varying bandwidth on tiler GPUs); lit materials read it from `FragInfo.model_scale` through the unchanged `GetModelScale()` accessor, now carrying the node's scale rather than per-instance or per-joint scale, and a raw `ShaderMaterial` pair that needs it passes its own varying computed from the model transform.
* glTF import validates `extensionsRequired` and surfaces warnings through an `onWarning` callback on every entry point.
* Sparse glTF accessors apply, including the zero-filled base for an absent `bufferView`.
* `KHR_draco_mesh_compression` decodes in pure Dart on every platform.
* `EXT_meshopt_compression` decodes in pure Dart; `KHR_mesh_quantization` is recognized alongside it.
* Standard KTX2 textures (`KHR_texture_basisu`) load on both import paths, transcoded in pure Dart.
* The runtime importer accepts multi-buffer `.gltf` documents and percent-decodes resource URIs.
* `MeshPrimitive.visible` and `MeshPrimitive.castsShadow` toggle one primitive's color and shadow passes independently.
* `MaterialParameters` gains typed getters, `hasParameter`, `isParameterAssigned`, and parameter enumeration.
* Light channels, `channelMask` on lights and `Node.lightChannelMask` restrict what a light illuminates; `DirectionalLight.shadowCasterChannelMask` filters shadow casters independently.
* `DirectionalLight.firstCascadeFarBound` pins the first cascade split; `cascadeOverlap` cross-fades cascade hand-offs.
* `ShadowCatcherMaterial`, an invisible ground showing only received shadows and ambient occlusion, live by default with a baked mode.
* Morph targets import on both paths, animate via `weights` channels, and blend on the CPU or a GPU morph texture; `Node.morphWeights` drives them.
* `EnvironmentMap.fromKtx2Bytes` loads a pre-baked radiance cubemap with SH-9 diffuse, skipping the load-time prefilter.
* `EXT_lights_image_based` imports as an `ImageBasedLightComponent` on the model root.
* SH-9 diffuse helpers, `parseDiffuseShSidecar`/`encodeDiffuseShSidecar`, `evaluateDiffuseSphericalHarmonics`, and `describeDiffuseSphericalHarmonics` for verifying imported coefficients.
* `PhysicallyBasedMaterial.lightmapTexture` adds a baked lightmap that replaces the SH diffuse ambient.
* `.fmat` `instance_attributes` declare typed per-instance data, set via `InstancedMesh.setInstanceAttribute`.
* A raw `ShaderMaterial` declares the same per-instance data through `ShaderInstanceAttribute`, so a custom vertex shader reads the `instance_<name>` inputs a `.fmat` would have generated.
* `PlanarReflectorComponent` renders a mirrored scene capture that `.fmat` materials sample via the `planar_reflection` engine input.
* `ShaderMaterial.sceneInputs` declares the engine's per-frame scene textures, so a raw shader can refract and measure its own thickness like a `.fmat` material. Include `<scene_inputs.glsl>` for the samplers and their accessors; `buildTargetShaderBundleJson` puts flutter_scene's `shaders/` on the include path so it resolves with no setup.
* Parallax-corrected reflection probes via `ReflectionProbeComponent`, capturing the scene into a local environment whose reflections track the probe's box.
* `Scene.captureEnvironment` renders the scene's lighting at a point into a new `EnvironmentMap`.
* SMAA anti-aliasing via `AntiAliasingMode.smaa`, cleaner edges than FXAA with far less texture blurring.
* Lens flares via `BloomSettings.lensFlare`, ghost chains and a halo with chromatic dispersion off the bloom pyramid.
* Bloom now spreads a consistent fraction of the screen across device pixel ratios, so bloom and lens flares no longer tighten on high-DPI displays; its passes also stop relying on reloaded attachments, matching every backend.
* Clearcoat now responds to rect area lights.
* Screen-space indirect light reprojects its radiance history, so the bounce stays put under camera motion.

## 0.22.2

* Four new agent skills alongside `flutter_scene-idioms`: `flutter_scene-verification-loop` (the run-settle-capture-correct visual loop and the blind-pairwise judgment rule), `flutter_scene-looks` (copy-paste `EnvironmentSettings` presets for a deliberate look), `flutter_scene-procedural` (terrain, noise, and instancing from code), and `flutter_scene-performance` (frame-budget measurement and a fixed remediation order). `dart run flutter_scene:init` and `dart run flutter_scene:skills` now install every bundled skill.

## 0.22.1

* Camera controllers `OrbitCameraController`, `FlyCameraController`, and `FollowCameraController` drive a camera node from drag, scroll, and keyboard input with frame-rate-independent smoothing and clamped pitch. The `CameraControls` widget wires Flutter input to a controller; controllers also expose intent methods (`orbitBy`, `dollyBy`, `look`, ...) for driving them from any source.
* `Node.lookAt`, `Node.lookAtFrom`, and the static `Node.lookAtTransform` orient a node's forward axis (local +Z) at a world-space target, aiming cameras, lights, and imported models without hand-building a view matrix.
* Ship the `flutter_scene-idioms` agent skill, correct-usage guidance for coding agents that corrects the wrong assumptions carried from other 3D engines. `dart run flutter_scene:init` offers to install it, asking first at a terminal and never installing unattended without `--skills`.
* Add `dart run flutter_scene:skills` to install, update, or `--check` the agent skill on its own, without touching the build hook or pubspec.

## 0.22.0

* `Node.position`, `Node.rotation`, and `Node.scale` read and write the local transform one component at a time, and editing a returned copy in place throws in debug builds rather than silently doing nothing.
* `Node.mutateLocalTransform` edits the local matrix in place through a callback and marks the node dirty, the correct way to reach for the raw matrix.
* A frame that draws nothing now prints once in debug builds naming the likely cause (not ready, empty region, no views composite to screen, no visible meshes, or a layer mask matching nothing).
* Degenerate cameras now assert in debug builds, catching a view direction of zero length, an `up` parallel to it, and a field of view passed in degrees.
* The web backend now throws on a bind to a shader uniform or texture name that does not exist, matching native, instead of silently sampling whatever was bound last.
* `SkinnedGeometry.uploadVertexData` and `setCustomAttribute` now throw on a buffer whose length does not match the vertex count, instead of rendering garbage.
* A `Mesh` whose primitive geometry is replaced now recomputes its bounds on its own, rather than over-culling until `markLocalBoundsDirty` is called.
* An `AnimationClip` that binds zero of its channels now asserts in debug builds, naming the wanted nodes, since it otherwise plays while nothing moves.
* Fixed the second and every later `flutter run` rendering nothing, from two hook invocations writing the same shader bundle filenames with different backend trims.
* Fixed `Scene.initializeStaticResources()` reporting ready when the shader bundle loaded but held nothing this engine can read.
* Fixed `dart run flutter_scene:init` then `flutter run` failing on a new app with "Flutter failed to list directory".
* Fixed `Node.clone()` sharing the original's transform matrix.
* Fixed the skinning joints texture being too narrow for small joint counts, which duplicated matrix columns.
* Fixed `ParticleSystem.reset()` not restarting its random stream.
* Mutating `Node.localTransform` in place without `markTransformDirty()` now throws in debug builds instead of silently doing nothing.
* `SceneViewsBuilder` is now exported.
* Documentation fixes for names that no longer exist (`Environment`, `loadModel`, the master channel requirement), plus a readme scene that needs no asset files and a list of the built-in geometry.

## 0.21.1

* Documentation only. The readme spells out how to turn Flutter GPU on for each platform, shows the build hook and the pubspec entry `dart run flutter_scene:init` writes, recommends converting assets ahead of time over importing glTF at runtime, and links the guides at fscene.dev.

## 0.21.0

* Requires Flutter 3.47.0 or newer. That is the first stable carrying the Flutter GPU support this package needs, so the constraint is a real minimum rather than the loose value earlier releases carried. A master build numbered `3.47.0-1.0.pre.N` sorts below it and will not resolve.
* Assets are generated into `flutter_scene_generated/` at the app root and loaded by source path, the same way on every Flutter channel. `dart run flutter_scene:init` installs the hook, creates the directory with a `.gitignore` for its outputs, and adds the one pubspec assets entry it needs.
* `flutter pub add flutter_scene` is the whole setup. flutter_scene's own build hook compiles the engine's shaders for the app being built, on every channel, so an app with no hook of its own renders a runtime-imported `.glb` everywhere including web.
* Compiled shader bundles record the engine that built them and are rebuilt when it changes, so switching Flutter versions cannot leave a bundle the new engine refuses to read.
* `buildEngineAssets` is an optional build-hook call that puts the engine's shaders in the app's own generated tree instead of flutter_scene's.
* Breaking change, `legacyOnly` and `dataAssetsIfAvailable` are removed in favor of `generatedTree`, now the default in `SceneAssetMode`, `TextureAssetMode`, `MaterialAssetMode`, and `TargetShaderBundleAssetMode`. A hook still passing a removed mode fails the build naming its replacement, since outputs moved out of `build/` into the generated tree and an app loading by explicit asset key reads its new keys from the tree's `manifest.json`. Re-run `dart run flutter_scene:init` to migrate a hook and add the pubspec entry. The Dart data assets modes remain as explicit opt-ins and prune the tree entries they replace.
* A build with no generated assets now fails with the exact pubspec lines to add instead of producing an app that dies at its first load.
* Fixed a `.fmat` reference written against the package root binding to a path beside its scene document, which left the material unresolved at load and the geometry on an opaque fallback. A reference only rebases onto the document when a file is actually there, matching how the source-root loader reads the same scene.
* `resolveShaderBundleKey` resolves a shader bundle built by `buildTargetShaderBundleJson` (or `flutter_gpu_shaders`) by name, for `loadShaderLibraryAsync`.
* Build stamps fingerprint a source over a megabyte by size and modification time instead of reading it, cutting about 5 seconds per gigabyte off every build. Set `flutter_scene_strict_hashing: true` under `hooks: user_defines:` in the app pubspec to content-hash everything.
* Switching asset modes needs a clean build. Nothing prunes assets from a previous mode out of an app bundle.
* Breaking change, `buildScenes` and `buildTextures` no longer take `outputDirectory`. Outputs go to the app's generated tree, so a hook passing it fails to compile; drop the argument.
* Breaking change, `FmatMaterialBundleIndex.fromJson` requires `assetKey`. The bundle and its sidecar resolve from the index's own key, so a direct caller passes the key it parsed.
* `Node.extractMeshData` flattens a subtree's geometry into one `MeshData` with the descendant transforms baked in, and `MeshData.toTriMeshShape`/`toConvexHullShape` turn that into a collider, so an imported model no longer needs a hand-written walk to collide.
* `MeshData.transformed` places a snapshot by a matrix, carrying normals by the inverse transpose and, through a mirror, flipping both tangent handedness and triangle winding.
* The lit shaders declare one prefiltered-radiance sampler instead of one per layout, freeing two fragment texture units so a skinned shadow-casting draw fits GLES drivers reporting the 16-unit minimum.
* Breaking change for raw `ShaderMaterial` shaders that sample the environment, they declare `prefiltered_radiance` as `RadianceSampler` and supply a `radianceCubeFragmentShader` variant built with `FLUTTER_SCENE_RADIANCE_CUBE`. `.fmat` materials are unaffected.
* A material or sky that samples the environment without a cubemap-radiance variant now keeps its 2D sampler and is bound a placeholder instead of a mismatched cubemap, and says so in debug builds. `PreprocessedMaterial` takes `radianceCubeFragmentShader` for code that builds one directly rather than through a loader.
* Breaking change, `EnvironmentMap.prefilteredRadianceTexture` and `EnvironmentMap.prefilteredRadianceCube` are gone. The single prefiltered-radiance sampler replaces the layout pair, so code reading either field reads the one texture the map now carries.
* `RenderItem.windingFlipped` derives from its geometry instead of being assignable, so a mirrored transform reverses winding without callers tracking it.
* Breaking change, the fscene component codec API is declarative. `ComponentCodec.serialize` is abstract, `ComponentPropertyDef` and `ComponentPropertyKind` moved to the `scene` schema model (constraints replace `min`/`max`/`read`), and flat codecs extend `DeclarativeComponentCodec`, deriving schema, realization, and delta serialization from one `ComponentField` list.
* `.fscene` version 3. Component properties delta-serialize (values equal to their schema default are omitted) and audio attenuation settings nest; version 2 documents read unchanged.
* `package:flutter_scene/annotations.dart`, `@SceneComponent` and typed property annotations that lower to schema constraints for generated codecs.
* Unknown component types realize as lossless `ForeignComponent` placeholders and round-trip untouched.
* Physics components register in any mount order. A rigid body, collider, joint, or character controller added before its world (or its sibling dependency) registers when the dependency arrives instead of staying inert.
* `registerPhysicsBackend` is public, so physics backend packages can register simulation factories the way audio backends do.
* `FsceneComponentRegistry.unregister` removes a registered codec; documents carrying the type realize it as a lossless unknown-type placeholder.
* `nodeRefOf` and `resourceRefOf` recover document references from live nodes and realized resources, so custom codecs (generated ones included) round-trip them.
* Debug builds launched with `FLUTTER_SCENE_SOURCE_ROOT` read scene sources straight from the project, and `ext.flutter_scene.reloadScene` patches loaded scenes in place.
* Component schemas carry declarative editor gizmos (`ComponentSchema.gizmo`, the `GizmoSpec` primitive model, the `@SceneGizmo` annotation), and the builtin lights, camera, colliders, audio, environment volumes, and particle emitters declare them.
* Builtin component schemas declare richer editing constraints, the camera projection is a fixed-option enum, its field of view carries hard degree bounds, and shadow, area-light, and volume fields gained slider soft ranges.
* `Scene.captureRenderGraph` records one frame's render graph (passes, CPU timings, data flow, snapshot copies of written targets) behind the `Scene.debugAllowRenderGraphCapture` opt-in, and `RenderPassContext.debugBlackboardTexture` exposes raw pipeline textures to debug overlays.
* Screen-space contact shadows for the sun via `DirectionalLight.contactShadows`, grounding small contacts that shadow-map resolution and bias miss.
* Screen-space indirect light via `AmbientOcclusionSettings.indirectLight`, crediting one bounce of scene radiance to newly visible sectors of the occlusion bitmask.
* Rect area lights via `RectAreaLight` and `RectAreaLightComponent`, shaded with linearly transformed cosines so panel highlights stretch and fall off physically.
* Film-look color grading via `ColorGradingSettings.lut`, loading Adobe `.cube` tables with `ColorLut.fromCubeAsset` and blending with `lutBlend`.
* Environments persist the grading LUT (`.cube` reference and blend) in `.fscene` documents, and `ColorLut.sourceAsset` reports where a table was loaded from.
* Percentage-closer soft shadows via `DirectionalShadowFilter.pcss`, sharpening shadows at contact and widening them with caster distance scaled by `DirectionalLight.angularRadius`.
* Depth of field focuses on translucent depth-writing surfaces (fmat `depth_write: true`, transmissive `PhysicallyBasedMaterial`) instead of the backdrop seen through them.

* Ground-truth ambient occlusion via `AmbientOcclusionSettings.method`, integrating horizon-slice visibility with `sliceCount`/`stepsPerSlice` controls and an optional constant-thickness `visibilityBitmask` mode.
* `AmbientOcclusionSettings.multiBounce` keeps albedo-tinted bounce light in occluded creases instead of darkening them to gray.
* `AmbientOcclusionSettings.bentNormals` steers indirect diffuse along the average unoccluded direction and enables `SpecularAmbientOcclusionMode.bentCone`.
* Environment resources persist every ambient-occlusion control, including the new method, slice, thickness, bent-normal, and multi-bounce fields.
* `AmbientOcclusionSettings.intensity` defaults to `1.0` and both methods are calibrated there; the obscurance estimator folds its former 2x, so halve any explicitly set obscurance intensity to keep its look.
* Retuned enable-time defaults, bloom intensity `0.15`, chromatic aberration `0.2`, and auto-exposure clamps of -4 to +4 EV.
* Breaking change, `.fscene` version 2 uses one native coordinate system and offline glTF import bakes source coordinates into it.
* Removed `Handedness`, `UpAxis`, `StageMetadata.unitsPerMeter`, `NodeSpec.excludeFromWindingParity`, `SkyEnvironmentSpec.castShadows`, and the directional-light component schema's `direction` property.
* Runtime glTF import keeps source buffers unchanged and resolves coordinate winding in the renderer.
* Directional-light nodes aim along native local +Z and support explicit primary-light priority.
* Fscene directional lights preserve the complete cascaded-shadow configuration.
* Text scenes can reference a binary payload sidecar with `payloadSource`.
* Fixed world-transform assignment under transformed parents corrupting the parent's cached transform.
* Fixed in-memory glTF import dropping punctual lights and material variants.
* GPU memory can be inspected and released. `takeMemoryReport()` reports what the engine's shared caches are pinning, `releaseTexture`/`releaseScene` give a claim back, and `clearTextureCache`/`clearSceneTemplateCache` drop everything.
* `ResourceGroup.track` scopes a load to the group's lifetime, so `dispose()` releases the claims it took. Previously `dispose()` only released the progress notifier despite the name.
* Fixed `ResourceGroup` throwing when it was disposed while a tracked load was still in flight, which is what tearing down a level mid-load does.
* Fixed `loadScene` keeping a scene template claim when it threw after the template loaded, so a caller that got no `Node` no longer has to issue a compensating `releaseScene`.

* `PhysicallyBasedMaterial` and glTF import support every ratified `KHR_materials_*` extension with scene-native property names.
* Scene startup loads the shared physical-material shader bundle so every `PhysicallyBasedMaterial` property remains synchronous.
* Shader build hooks keep only the target platform backends in generated bundles.
* `KHR_texture_transform` applies independently to every built-in and advanced material texture.
* Geometry and material textures support both UV0 and UV1, including `textureInfo.texCoord` in both glTF import paths.
* `ShaderMaterial` owns the vertex stage too. Pass a `vertexShader` (per `MeshVariant`, so skinned and shadow passes can differ) and set uniforms and textures on either stage with `ShaderStage`, so a hand-written shader pair needs no subclassing.
* Geometry can declare its own pipeline vertex layout with `setVertexLayout`, and `VertexAttributeDescriptor`/`VertexBufferDescriptor`/`VertexLayoutDescriptor` are public.
* Custom vertex attributes work on skinned meshes.
* A `ShaderMaterial` that supplies a vertex shader for some mesh kinds but not others warns in debug builds, naming the missing variant, instead of failing opaquely at pipeline creation.
* Debug builds check a custom material's uniform blocks against the shader's reflection, so a misspelled or optimized-out block name and a buffer too small for its std140 layout raise named exceptions instead of failing at bind time or reading past the end.
* Debug builds check a caller-declared vertex layout against the buffers actually bound, so a slot count mismatch raises instead of feeding the pipeline undefined vertex data.
* `IndexType`, `VertexFormat`, and `VertexStepMode` are exported, so 32-bit indices and caller-declared layouts no longer need `lib/src` imports.
* Made first-party shader/material hooks and examples DataAssets-only, with migration guidance for legacy assets.
* `buildMaterials` registers generated outputs as DataAssets when available by default.
* Added `Node.castsShadows` for excluding individual meshes from shadow passes.
* Added `GeometryBufferArena` and `GeometryBuilder.build({bufferArena, retainCpuData})` for lower-overhead immutable mesh batches.
* Added per-instance colors through `InstancedMesh.addInstance(color:)` and `setInstanceColor`.
* Breaking change, instanced vertex layouts now require `instance_color` and use an 80-byte instance stride instead of 64 bytes.
* Added `InstancedMesh.updateInstanceTransforms` for allocation-light bulk motion and `InstancedMesh.cullInstances` for opt-in per-instance culling.
* Added `InstancedMesh.sortTransparentInstances` to skip unnecessary particle sorting.
* Added `RenderView.cullingPlanes` for application-defined frustum planes and `Scene.warmUp(includeOffscreen:)` for full-scene preparation.
* Added `SunLight.cacheStaticShadows` and `DirectionalLight.cacheStaticShadows` for continuously changing shadow lights.
* Added `SunLight.shadowFilter` and `DirectionalShadowFilter.fixedPcf` for stable lower-ALU shadow filtering.
* Tightened stable cascade fitting to increase effective shadow resolution.
* Reduced shadow-map color bandwidth with single-channel fp32 tiles.
* Fixed cascade-edge striping from normal-biased receiver positions.
* Switched material and resolve color conversion to exact sRGB transfer functions.
* Cached instanced bounds and render data to keep moving-camera culling allocation-light.
* Skipped per-instance bounds packing when instance culling is disabled.
* Skipped per-instance culling when an entire batch is inside every active plane.
* Reused large transient buffers across changing instance counts.
* Translucent instanced meshes now sort as one batch, with instances ordered within it.
* Translucent draws sort back to front by view-axis depth through their geometry bounds center.
* Double-sided lit materials reverse geometric normals on back-facing fragments.
* Fixed instanced meshes losing their lighting, shadow, and fog bindings on GLES, which drew them (and any mesh sharing their pipeline) black.
* Fixed anisotropy strength being ignored by environment lighting and using an isotropic visibility term for analytic lights.
* Fixed anisotropic materials exposing primitive triangles by importing and interpolating authored tangents.
* Vertex payload layouts include UV1 and tangents under versioned names, growing unskinned payloads by 50% and skinned payloads by 30%; older `.fscene` layouts upgrade when loaded.
* Fixed runtime glTF normal maps building color-filtered mips, which skewed minified normals and washed out reflective materials.
* Fixed uncompressed `.fsceneb` textures uploading without mipmaps, so a cooked scene is mipmapped whether or not `compressTextures` is set.
* Fixed cooked `.fsceneb` and `.fstex` textures sampling without anisotropic filtering, which blurred them at grazing angles.
* Texture resources record what their pixels represent, so mip levels downsample by role (normal maps average as vectors, color in linear light).
* `buildScenes` warns when a texture is not block aligned and falls back to uncompressed, instead of dropping the compressed form silently.
* `buildScenes` and `buildTextures` take `alignForCompression` to resample a misaligned source up to the next multiple of 4 rather than failing or storing it uncompressed.
* Cooked textures build their mip chain on a background isolate, so a large uncompressed scene no longer pays for it on the calling thread.
* Devices measured to sample every texture at its base mip skip mip chains entirely, reclaiming the memory and transcode time they were spending on levels the sampler ignores, and say so once at startup.
* Loose images cook to compressed, mipmapped `.fstex` through `buildTextures`, loaded by source path with `loadTexture` (shipped in 0.20.0, missing from its notes).
* Fixed a `RangeError` when an updatable mesh rebuilds at a smaller vertex count.
* Fixed ambient-occlusion banding and over-darkening with normalized sampling, robust normals, and depth-aware filtering.
* Ambient occlusion gains power, detail, horizon, direct-light, depth-mip, and specular controls. Intensity now scales obscurance, defaults to `2.0`, and its former contrast role is `power`.
* Baked and screen-space ambient occlusion now combine with `min` instead of multiplication.
* Added `ToneMappingMode.agx` with configurable `Scene.agxWhite` and `Scene.agxContrast`, persisted by environment resources.
* Added `Material.depthBias`, a world-space camera offset for coplanar surface details.
* Breaking change, custom `Geometry.bind` overrides must add the named parameter `double depthBias = 0.0`.
* `EnvironmentSettings` preserves every ambient-occlusion control and can apply only its environment look with `applyLookTo`.
* Added `EnvironmentMap.constantDiffuse` and declarative `ConstantEnvironment` ambient lighting.
* Added declarative torus and icosphere geometry specs.
* `ParticleSystem.prewarm` is now readable after construction.
* Nested prefab material overrides and linked material/scene references now compose and round-trip.
* Custom asset bundles can load fmat shaders from bytes and provide their own fmat material loader.
* Cooked glTF scenes import photometric punctual lights for use with physical camera exposure.

## 0.20.0

* The `.fscene` document core (document model, stable ids, JSON/binary serialization, prefab composition, diffing) moved to the new pure-Dart `scene` package; `flutter_scene` re-exports it, so existing imports are unchanged.
* Fixed the web backend dropping every uniform-block draw on drivers that pad uniform block sizes (Mesa on Linux).
* New declarative scene API. `SceneView.declarative`, `SceneNode`, `SceneMesh`, and `SceneModel` describe scenes in `build()`, with bridges to and from the imperative API, which is unchanged.
* Declarative animation control via `SceneModel.animations` (`SceneAnimationSpec`), plus cached model templates so equal sources load once and share GPU resources.
* `KHR_materials_variants` support in both import paths via `MaterialsVariantsComponent`, declaratively via `SceneModel.variant`, with a new Configurator example.
* Fixed animation blending collapsing rigs with mirrored bones.
* Fixed slerp taking the long arc when interpolating between quaternions in opposite hemispheres.
* Automatic exposure (eye adaptation) via `Scene.autoExposure`, metered entirely on the GPU.
* Imported materials keep their source names via the new `Material.name`.
* Fixed cloned skinned meshes all drawing with the last-updated skeleton.
* Physics backends now implement the pure `PhysicsSimulation` contract from the `scene` package and no longer depend on Flutter, so the same simulations run under plain `dart run`.
* One generic physics component layer for every backend. `PhysicsWorld(RapierWorld())`, plus concrete `RigidBody`, `Collider`, the joint components, and `KinematicCharacterController`; the backend-specific component classes are gone.
* Backend-specific physics features stay first-class. `RigidBody.handle`, `Collider.handles`, and `Joint.handle` are public, so downcasting `PhysicsWorld.simulation` to a backend reaches capabilities beyond the shared contract, and the components subclass for typed backend components.
* Physics is now an optional sub-barrel. Import `package:flutter_scene/physics.dart` (or `package:scene/physics.dart` for the pure contract); the core `package:flutter_scene/scene.dart` no longer carries physics types.
* `BasicSimulation` (queries and triggers, pure Dart) replaces `BasicPhysicsWorld`/`BasicCollider`/`BasicKinematicBody`.
* Colliders without a sibling `RigidBody` now attach as static geometry instead of throwing.
* Spatial audio through an optional pluggable-backend contract. `AudioEngine` (implemented by `flutter_scene_soloud` and `flutter_scene_fmod`), with `AudioListener`, `AudioSource`/`ClipAudioSource`, `AudioBus`, and distance attenuation. Import `package:flutter_scene/audio.dart`; it is not in the core barrel.
* CPU particle systems are now public. `ParticleEmitterComponent` (camera-facing billboards), `MeshParticleEmitterComponent` (instanced 3D debris), and `TrailComponent` (ribbon trails), all driven by a `ParticleSystem` built from emitter shapes, spawners, over-life distributions, and a module stack (acceleration, drag, size/color-over-life, rotation, flipbook, curl-noise turbulence), with new Particles and Explosion examples.
* Sprites and billboard particles depth-test against opaque geometry again, so closer objects occlude them.

## 0.19.0

* Steady-state frame allocations cut sharply. Fullscreen passes reuse cached pipelines and per-draw uniform packs reuse scratch buffers.
* Faster draw submission. Bindings clear only on pipeline change and the engine lighting set rebinds only when it actually changes.
* Cheaper `MeshGeometry.fromArrays` for streamed meshes. Bulk attribute copies, no repack for typed index lists, and an optional caller-supplied `bounds`.
* Depth of field with shaped bokeh via `scene.depthOfField`, driven by a thin-lens camera model with three quality tiers.
* Cached shadow tiles for nodes marked `shadowStatic`, making static-world shadow rendering near free.
* Alpha-masked materials are now alpha-tested in the shadow and depth passes, so cutouts cast and receive correctly.
* Materials can declare per-frame scene inputs (`scene_color`, `scene_depth`) for refraction and depth-fade effects, and `MaterialInputs` gains `specular`.
* Fixed `.fmat` skies with `requires: [environment]` sampling black on the roughness-mip layout, and `ShaderSkySource.sampledEnvironment` pins the sampled map.
* The lit shader reads diffuse SH through one sampler, fixing skinned-mesh crashes on 16-unit GLES drivers (ANGLE on Windows).
* Fixed white speckles in compressed textures on devices preferring BC formats.
* Scene-graph conveniences. `Node.meshNodes`, `Node.combinedWorldBounds`, and `PerspectiveCamera.framing`.
* 3D Gaussian splatting. Load `.ply`/`.splat` captures with `GaussianSplats` and draw them with `SplatComponent`, with a new example.
* Scene content can be exposed to assistive technology via `SemanticsComponent`, including hosted widget-surface semantics.
* `WidgetComponent` gains opt-in `occlusionHiding`.
* Added `Camera.worldToScreen`.
* A failed static-resource load no longer marks the engine ready to render; it retries instead of crashing mid-frame.
* Point and spot lights. `PointLightComponent` and `SpotLightComponent`, unlimited BVH-culled lights, spot shadows, `KHR_lights_punctual` import, and a Lights example.
* Geometry readback and derivation. `Geometry.extractMeshData()`, `MeshData` ops (`unweld`, `extractEdges`, `merge`), and `LineSegmentsGeometry` for thick lines.
* Per-frame transient GPU data rides a completion-aware arena allocator, fixing whole-frame aborts past ~1MB of transients and collapsing per-draw buffer writes.
* BREAKING: the custom-pass and material/geometry `bind` surfaces take a `TransientWriter` where they previously took a `gpu.HostBuffer`.
* Large speedup for many-draw scenes on the web backend. No more per-draw buffer ghosting, vertex state cached in VAOs, redundant sampler calls skipped.
* The web shim's `HostBuffer` is a faithful flutter_gpu port again.
* On the web backend, an active but unbound uniform block reads zeros instead of rejecting the draw, fixing unlit `.fmat` materials rendering nothing.
* Fixed ambient occlusion and reflections sampling the wrong depth for double-sided materials.
* The `.fmat` compiler no longer lets declared but unread resources strip out of the generated shaders, which surfaced as build errors or draw-time crashes.
* Built-in noise matched between CPU and GPU via `package:flutter_scene/noise.dart` and `#include <noise.glsl>` (the Dart side is native-only for now).
* `AmbientOcclusionSettings.depthMipChain` (off by default) keeps occlusion accurate on grazing surfaces and large radii.
* Distance fog via `scene.fog`, with falloff modes, a height term, light in-scatter, and sky-color blending.
* Custom render passes via `Scene.addRenderPass`, powering the new `Node.highlightColor` selection outlines.
* Custom passes can request scene buffers (`depth`, `normals`, `shadowMap`) through `RenderInput`.
* Volumetric god rays via `scene.godRays`.
* Load gating and warm-up. `ResourceGroup`, `SceneView.loading`/`revealMinDuration`, `Scene.warmUp`, and background-isolate GLB geometry packing.
* Widget-texture captures stay on the GPU on texture-backed platforms, removing the per-capture CPU round trip.
* `.fmat` materials gain a vertex stage (a `Vertex()` hook, `varyings`, custom `attributes`), applied consistently across the color, shadow, depth, and pick passes.
* Built-in materials and geometries can now be constructed before `Scene.initializeStaticResources()` completes.
* Added `Scene.camera` with `CameraComponent` auto-promotion, and a default camera so a bare `SceneView(scene)` always renders.
* Camera-facing billboards and sprites via `BillboardGeometry`, `SpriteMaterial`, and `Sprite`.
* Directional-shadow controls. `shadowAmbientStrength`, `shadowCasterFaces`, and cascades that extend toward the sun so long shadows stop dropping out.
* Fixed the cascaded-shadow lookup misreading cascades on GLES and crashing the shader compiler on Windows.
* BREAKING: vertex layouts are described by `VertexLayoutDescriptor` and unskinned geometry is structure of arrays (`.fscene` gains `unskinned_soa`; old files still load).
* New procedural primitives. Cylinder, capsule, torus, disc, ring, and icosphere, each with a `collisionShape` physics bridge.
* Geometry level of detail via `LodComponent`, with screen-size selection, hysteresis, and dithered cross-fade.
* Image-based lighting prefilters into a mipped radiance cubemap, and `EnvironmentMap.fromEquirectHdr` keeps HDR intensity through the prefilter.
* Spatial environment volumes with camera-driven blending via `EnvironmentSettings`, `Scene.baseEnvironment`, and `EnvironmentVolume`.
* Sky-driven sun light via `Scene.sunLight`, aiming and coloring the directional light from the sky.
* BREAKING: `.fscene` stages reference an environment resource instead of inline stage fields, and prefab host-node additions are `Attachment`s.
* Added `Texture2D` (generated mips, trilinear and anisotropic filtering) with `TextureContent`/`TextureSampling`; imported models are now mipmapped.
* BREAKING: material texture slots hold a `TextureSource` instead of a raw `gpu.Texture`.
* Added `TextureAtlas` for uniform tile grids.
* Added geometric specular antialiasing to `PhysicallyBasedMaterial`.
* Fixed the split-sum specular lookup sampling with its roughness axis flipped.
* Fixed image-based lighting taking the shadow-ambient gate and Fresnel term from the normal-mapped normal.
* Fixed `normalScale` not being applied to the perturbed normal.
* Screen-space reflections via `Scene.screenSpaceReflections`, with an example and live tuning panel.
* Screen-space reflections fade out on rough surfaces.
* The environment BRDF lookup is generated at load as `RGBA16F`, removing banding and the bundled PNG.

## 0.18.1

* No code changes. Reworded the package description and added the logo as a pub.dev screenshot.

## 0.18.0

* Offscreen render targets via `RenderTexture`, `Scene.views`, and the `RenderTextureView` widget.
* The prefiltered-radiance environment stores roughness bands as mips of one texture (smoother transitions, ~25% less memory).
* Fixed dim image-based specular lighting on the web backend by re-baking radiance after the first presented frame.
* The base shader bundle loads asynchronously on every backend; await `Scene.initializeStaticResources()` before constructing geometry or materials.
* The `flutter` SDK constraint is now `>=3.44.0`; the real requirement is a 2026-06-09 or later master build (see the README).
* Render targets serialize in `.fscene` via a `renderTexture` resource kind and a top-level `views` array.
* Material texture slots accept a `RenderTexture` for live render-to-texture sampling.
* Added render scaling (`Scene.renderScale`) and composite filtering (`Scene.filterQuality`), with per-view overrides.
* Added FXAA and an automatic anti-aliasing mode; `auto` is the new default, so backends without MSAA now get FXAA.
* Adopted hardware instancing for `InstancedMesh`. Breaking for direct `VertexLayout` construction, which now takes a list of `VertexBuffer`s.
* BREAKING: package exports are explicit show lists; file an issue if a symbol you used disappeared.
* Added scene raycasting via `Scene.raycast`/`raycastAll`, with layer masks and `Node.raycastable`.
* Added `WidgetComponent`, a live interactive widget subtree on a scene surface.
* Added automatic widget-surface input, with `WidgetInput.manual` opt-out and `SceneView.debugWidgetInput`.
* Added `ScenePointer` for programmatic scene input.
* Added `WidgetTexture` and `Camera.screenPointToRay`.
* Added `UnlitMaterial.alphaMode`.
* Added `Surface.lastSwapchainColorTexture` for one-frame feedback effects.
* Fixed vertically flipped texturing on the cuboid and wedge primitives.

## 0.17.0

* Added `SceneView`, a widget that renders a `Scene` and drives its frame loop.
* Added debug-mode hot reload for `.fmat` materials and re-exported `.glb` scenes, patched in place.
* Added DataAssets-backed GLB import with auto-discovery, cached composed documents, and `dart run flutter_scene:init` wiring.
* Added `AnimationClip.rebind`/`AnimationPlayer.rebind` and `Mesh.clone`.
* Skinned geometry from `buildScenes` carries a pose-union bound for sound frustum culling.
* BREAKING: removed the `.model` format; convert with `buildScenes` or load GLBs at runtime.
* BREAKING: `.fmat` materials are discovered under `assets/` and loaded by source path via `loadFmatMaterial`.
* Building `.fmat` materials and models requires `flutter_gpu_shaders` 0.5.0.
* Added the `.fscene`/`.fsceneb` serialized scene format with prefabs, hot reload, and deterministic composition.
* Added scene serialization via `serializeScene` and `realizeStage`/`serializeStage`, round-tripping byte-stably.
* Added opt-in KTX2 texture compression for imported scenes, transcoded at load off the main isolate.
* BREAKING: fixed vertically inverted image-based lighting; loaded panoramas now light correctly.
* Added a skybox via `Scene.skybox` and the built-in `EnvironmentSkySource`.
* Added custom sky shaders via `ShaderSkySource` and `.fmat` `sky` blocks.
* Added sky-driven lighting via `EnvironmentMap.fromSky` and `Scene.skyEnvironment`, with time-sliced re-bakes.
* Added built-in procedural skies, `GradientSkySource` and `PhysicalSkySource`.
* Diffuse SH coefficients are sampled from a texture, and `fromGpuTextures` accepts a GPU-computed `diffuseShTexture`.
* A `.fmat` compile failure during hot reload keeps the last good shaders and reports the error.
* Build-hook conversions are cached by input content; set `FLUTTER_SCENE_DISABLE_BUILD_CACHE` to always reconvert.
* Fixed progressive slowdown on the web backend from leaked framebuffers and per-frame program re-links.

## 0.16.0

* Added an abstract physics contract (bodies, colliders, joints, queries, events) with a built-in kinematic world; a full backend ships in `flutter_scene_rapier`.
* Added `WedgeGeometry`, a triangular-prism ramp primitive.
* Added optional screen-space ambient occlusion via `Scene.ambientOcclusion`, working on every backend.

## 0.15.1

* Added a DataAssets-backed `.fmat` material workflow with auto-discovery.
* Added `dart run flutter_scene:init`.
* Added `FmatMaterialRegistry` and `loadFmatMaterial`.
* Updated `flutter_gpu_shaders` to `^0.4.5` and moved hook-time dependencies to `hooks` 2.x/`data_assets` 0.20.x.

## 0.15.0

* Added the `.fmat` custom-material format, compiled by `buildMaterials` and driven at runtime with typed parameters. See `MATERIALS.md`.
* Added a post-processing suite via `Scene.postProcess` (bloom, color grading, vignette, chromatic aberration, film grain), each off by default.
* Added `PostEffect` for custom post-processing shaders. See `POST_PROCESSING.md`.
* The tone-mapping pass is now the resolve pass (exposure, grading, tone map, EOTF, bloom composite).
* Fixed image-based lighting on the OpenGL ES backend.
* Building `.fmat` custom materials requires `flutter_gpu_shaders` 0.4.4 or newer.

## 0.14.2

* Fixed mirrored geometry rendering inside-out; cull winding now follows the world-transform determinant.
* Fixed `material.doubleSided` being ignored by the runtime glTF importer.

## 0.14.1

* Now WASM-compatible; build-hook helpers no longer pull `dart:io` onto the web graph.
* Added a package example and a fuller description.
* Bumped `flat_buffers` to `^25.9.23`.
* Internal lint and formatting cleanup.

## 0.14.0

Renderer overhaul, with several breaking changes.

* Rendering is structured as a render graph (`ShadowPass?` -> `ScenePass` -> `TonemapPass`) with a transient-texture pool.
* HDR pipeline. The scene renders to a float target and a tone-map pass writes the swapchain; custom shaders now output linear HDR premultiplied by alpha (see `MATERIALS.md`).
* Tone mapping and exposure moved onto `Scene` (`exposure`, `toneMapping`, `physicalCameraExposure`).
* Added `DirectionalLight` with PCF shadow mapping, assignable as `Scene.directionalLight`.
* Image-based lighting rework. SH-9 diffuse, a GPU-prefiltered specular atlas, and the old brightness fudges removed.
* BREAKING: `Environment` removed in favor of `Scene.environment` (an `EnvironmentMap`) and `Scene.environmentIntensity`.
* BREAKING: `EnvironmentMap` always carries a prefiltered atlas plus SH-9; the procedural `EnvironmentMap.studio()` is the new default.
* `ShaderMaterial.useEnvironment` now binds `prefiltered_radiance` and `brdf_lut`.
* Web support. flutter_scene runs on Flutter web through a built-in WebGL2 backend, under both CanvasKit and Skwasm.
* BREAKING: `flutter_scene_importer` folded into `flutter_scene` (`package:flutter_scene/build_hooks.dart`), with a curated `gpu.dart` for custom shaders.

## 0.13.0

* Added `ShaderMaterial`, custom fragment shaders with uniform and texture binding by name and render-state knobs.
* Added `MATERIALS.md`, the custom-shader contract guide.
* The example app gains a toon-shader demo.

## 0.12.0

* Added bounding-volume and frustum culling, with offline pose-union bounds for skinned content.
* New bounds API on `Geometry`, `Mesh`, and `Node`, plus `Camera.getFrustum`.

## 0.0.1-dev.1

* Initial render box.

## 0.1.0

* Rewrite for Flutter GPU.
* Physically based rendering.
* More conventional interface for scene construction.

## 0.1.1

* Rename PhysicallyBasedMaterial and UnlitMaterial.
* Fix environment lighting problems in PhysicallyBasedMaterial.
* Add default environment map.

## 0.2.0

* Skinned mesh import.
* Fix readme for pub.dev.

## 0.2.1-0

* Switch to pre-release versioning.
* Bump version of flutter_scene_importer.

## 0.2.1-1

* Bump flutter_scene_importer version.

## 0.3.0-0

* Add animation playback (Animation, AnimationPlayer, AnimationClip).
* Import animations from scene models.
* Add support for cloning nodes.

## 0.4.0-0

* Support node cloning for skins.
* Fix default/animation-less pose.

## 0.5.0-0

* Support non-embedded/URI-only image embeds.

## 0.6.0-0

* Fix memory leak in transients buffer.
* Optional MSAA support on iOS and Android (enabled by default).
* Cull backfaces by default.
* Fix animation blending bugs.
* Pin native_assets_cli to <0.9.0.
* Add car model and animation blending examples.
* Fancy readme and FAQ.

## 0.7.0-0

* Update to native_assets_cli 0.9.0.
* Update to flutter_gpu_shaders 0.2.0.

## 0.8.0-0

* Update to Flutter 3.29.0-1.0.pre.242.

## 0.9.0-0

* Update to native_assets_cli 0.13.0.
* Update to flutter_gpu_shaders 0.3.0.

## 0.9.1-0

* Fix invalid usage of textureLod on desktop platforms.

## 0.9.2-0

* Fix globalTransform calculation.

## 0.11.1

* Fixed the `Node.globalTransform` setter scaling by the parent's determinant instead of composing with its inverse.

## 0.11.0

* Added a runtime GLB importer, `Node.fromGlbBytes` and `Node.fromGlbAsset`. (#12)
* Bumped `flutter_scene_importer` to `^0.11.0` (pure Dart, no CMake).

## 0.10.0

* Migrated from the discontinued `native_assets_cli` to `hooks` 1.0; build hooks now import `package:hooks/hooks.dart`. (#82)
* Dropped the obsolete `--enable-experiment=native-assets` flag that broke builds on Dart 3.10+. (#82)
* Reorganized the repository as a pub workspace. (#36)
* Updated `flutter_gpu_shaders` to `^0.4.0`.
