## Unreleased

* `AnimationGraphComponent` plays an `AnimationGraph`, a tree of nodes that reads typed `AnimationNumber`, `AnimationBoolean` and `AnimationTrigger` parameters. Nodes are clips, `AnimationBlendSpace1D` and `AnimationBlendSpace2D` with clips kept in step, layers, additive motion, one shots, speed, and `AnimationStateMachineNode`, whose states hold trees of their own.
* `TwoBoneIkComponent` bends a limb to reach a point or a node, and `LookAtComponent` turns a bone toward one within limits. Both run after the animations, as `PoseModifierComponent`s, which an app can extend.
* `AnimationRetargeter` plays a clip authored on one skeleton on another with different bone names, proportions and rest orientations. `RetargetRig` maps humanoid bones onto `HumanoidBone` slots by name.
* `SceneTimeline` writes a sequence in code, from camera paths, node transforms, clips, and any number, vector or color such as a material's.
* `SequenceDirectorComponent.clock` moves a sequence by something other than time, forward and back. `BrowserScrollClock` follows a web page, or one section of it, and `ManualSequenceClock` stands where it is put.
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
* `dart run scene3d:build --compiler=scenec` compiles the shaders with scenec, the engine's own compiler, downloaded from a pinned release. The output is the same, a web build takes a quarter of the time, and it needs no `impellerc`.
* `AnimationPlayerComponent` plays a node's clips, with `play(name, fadeDuration:)` to crossfade, an `events` stream of timeline markers and `bindingDiagnostics` for tracks that found no target.
* `AnimationStateMachineComponent` drives clips from bool, number and trigger parameters through states and transitions held as scene data.
* An animation can drive a component property, a material property or a node's visibility, as well as transforms and morph weights.
* `AnimationClip.loopBehavior` adds ping-pong playback, and `AnimationClip.addEventListener` reports each `AnimationEventMarker` the playhead crosses.
* `.fscene` version 7 files hold animations as clip resources that an `animationPlayer` component plays, and version 6 files migrate on read.
* Animation sources that drive the same node are blended, where the last to run used to win. `layer` and `weight` on `AnimationPlayerComponent` and `AnimationStateMachineComponent` let one take nodes over from another and hand them back.
* `SceneCapture` renders a scene frame by frame on a fixed step and returns each frame's pixels, the same every run, with `subframes` and `shutter` for motion blur.
* `Scene.elapsedSeconds` is the scene's own clock, the sum of its ticks. Shader time, film grain, auto exposure and sky and render texture refresh follow it, so a scene stepped with `Scene.update` is drawn the same whatever the wall clock says.
* `SequenceDirectorComponent` plays sequences, timelines of keys, clips, nested sequences, camera cuts and markers, on the nodes their roles are bound to. `play`, `seek`, `skipToEnd` and `stop` with a fade, an `events` stream, and hold and branch markers.
* A component that implements `SequenceTimeDriven` can be placed on a sequence's timeline and is posed at the time the sequence gives it.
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
* `dart run flutter_scene:dev` observes and drives a running debug app from a terminal. It captures frames (`snapshot`, with node boxes and ids under `--annotate`), prints and edits the live scene graph (`tree`, `inspect`, `set`), pauses, scales and steps time, sends taps, drags and keys, waits on conditions, and reads render stats and audits. Every command takes `--json`, and `mcp` serves them as MCP tools. See [dev_tools.md](https://github.com/bdero/flutter_scene/blob/master/doc/dev_tools.md).
* `SceneDevCommands.register` exposes an app's own commands to those tools, and `SceneDevTools.enabled` turns the debug service off. Release and profile builds carry none of it.
* Small text drawn from glyph curves costs up to a third less GPU time, with the same pixels.
* `PhysicallyBasedMaterial.castsShadowWhenTranslucent` keeps a blended material's shadow, so a mesh that fades in or out does not lose it.
* Fix the far shadow cascades lagging behind a directional light that turns every frame, then jumping when it stopped or had turned 5 degrees.
* Fix `CameraShake` moving a hundred times slower than its `frequency`, so the default now shakes where it drifted. A game that raised `frequency` to make up for it should divide it by 100.
* `CameraShake.update(0)` returns the offset the shake is holding, so a paused frame keeps the camera where it was.
* `TextGeometry.extrude` builds a text layout as a solid mesh with the holes in letters cut through, and `TextBevel` rounds or chamfers its front edge. `TextGeometry.extrudeGlyphs` builds a solid and a position for each letter, to animate them one at a time.
* `AudioTakes` holds several recordings of one sound and hands them out shuffled, never the same one twice running.
* `AudioVariation`, the small pitch and volume changes `ClipAudioSource` and `SoundManager` use, is exported from `audio.dart`.
* The `LimiterEffect` docs now say that a `threshold` below zero makes everything louder by that much, and that `threshold: 0` only holds the peaks.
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
* `BrowserSceneView` takes `renderMode`, `settleFrames`, `maxFrameRate` and `cameraBuilder`, and stops while its canvas is off screen. Its `camera` is optional and defaults to the scene's own. Call `dispose` when the canvas leaves the page.
* `BrowserCameraInput` sends a view's pointer, wheel and key input to the camera controller on the scene's camera node.
* `BrowserScenePicker` reports clicks and pointer moves on a view as a `ScenePointerEvent`, with the pointer's ray and the surface under it.
* `package:scene3d/view.dart` exports `SceneRenderMode` and `ReducedMotionPolicy` with none of the engine, for code that only describes a view.
* Fix `Node.clone` resetting `visible`, `layers`, `lightChannelMask`, `renderOrder`, `shadowStatic`, `raycastable` and `frustumCulled`, and a `MeshPrimitive`'s `visible` and `castsShadow`. A copy of a hidden node is now hidden until it is shown.
* `LodComponent.shadowFollowsLod` draws an object's shadow from the level of detail the camera sees, in place of the highest detail, which takes the full-detail triangles of distant objects out of every shadow map. Off by default.

## 0.25.3

* Fix `package:scene3d/web_build.dart` putting `dart:io` on the web import graph, which cost the package its WASM-ready tag on pub.dev.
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
* `BrowserSceneView.frameCount` counts frames shown, not ones a scene held while it waited on a resource.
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
* Fix `CanvasRenderer` crashing on Vulkan when a segment gains or loses a stencil between frames, on Flutter older than 3.53.

## 0.25.0

* `CustomGeometry.onBind` supplies vertex uniforms for each draw and camera, including meshes that share a material.
* Fix an `InstancedMesh` drawing every copy of a billboard, line, or other geometry that takes its transform from a uniform in the same place.
* `decodeMeshoptBuffer` decodes compressed vertex and index streams into packed bytes.
* `Texture2DArray.empty` accepts `mipLevelCount`, `writeLayer` accepts `mipLevel`, and `DataTextureFormat.rgba8Srgb` preserves linear alpha.
* `PlanarReflectorComponent.overscan` captures a wider view for distorted reflections near screen edges.
* `ShaderMaterial.writeTranslucentDepth` lets refractive surfaces occlude themselves and later translucent draws.
* Instanced meshes now receive planar reflections from their parent reflector.
* `ShaderMaterial.planarReflection` samples mirrored color and optional linear depth from a `PlanarReflectorComponent`.
* Split out of `flutter_scene`.
* Bloom on renders wider than 3840 pixels makes up to 4x fewer texture fetches in its second prefilter pass.
* `InstancedMesh.instanceTransformAt` and `instanceColorAt` read one instance's transform and color as copies, optionally into a caller's `Matrix4`/`Vector4`.
* The 2D renderer (`package:scene3d/canvas.dart`) and text, with no Flutter or `dart:ui` dependency.
* `BrowserSceneView` (`package:scene3d/browser.dart`) draws a scene on a canvas element with no Flutter.
* `dart run scene3d:build` and `buildWebAssets` (`package:scene3d/web_build.dart`) build the engine's shaders and an app's scenes and materials for a web page, outside a build hook.
* `dart run scene3d:build --fetch-impellerc` (`buildWebAssets(fetchImpellerc: true)`) downloads a pinned, sha256-checked `impellerc` on a machine with no Flutter SDK.
* Winding diagnostics (`WindingIssue`, `Scene.findInvertedMeshes`, `MeshData.findWindingIssues`) and `GeometryBuilder.addQuad` with `outwardHint`.
* The material lint reports screen-space derivatives in functions that return or discard early.
* `LiveTexture`, a push-updated texture source, and `MaterialParameters.setTextureSource`; browser image sources upload directly on the web.
* `PlanarReflectorComponent.enableMsaa` and `RenderPassContext.drawLitScene(enableMsaa:)` capture with 4x MSAA, falling back to one sample where the backend lacks offscreen MSAA.
* `MipmapFilter` (`box`, `tent13`, `tent13Karis`) picks the downsample for `RenderPassContext.generateMipmaps` and `PlanarReflectorComponent.mipmapFilter`; `tent13Karis` tames HDR fireflies in the first mip.
* `Geometry.vertexSpace` (`VertexSpace.model`, `VertexSpace.world`) declares world-space vertices; every pass, raycasts, and culling then skip the node transform while instance transforms still apply.
* A depth-only vertex shader set with `Geometry.setDepthOnlyVertex` now gets its model transform in the shadow, depth, selection, and wireframe passes even when the color layout passes `bindsModelTransform: false`.
* `Node.receivesShadows` turns off shadow sampling for a node's meshes while they still cast, and `.fscene` documents carry it.
* `Node.clone` copies `shadowCastingMode` and `receivesShadows`.
