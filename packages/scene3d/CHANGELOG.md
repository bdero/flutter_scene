## Unreleased

* `Scene.godRays` takes the tint of translucent casters with a `shadowTransmissionColor`, so colored glass throws colored shafts.
* `SpotLight.volumetricScattering` shows a spot as a beam in `Scene.godRays`, cut by its shadow and shaped by its cookie and light profile. A scene with such spots and no sun gets god rays too.
* `PointLight.volumetricScattering` gives a point light a glow in `Scene.godRays`, worked out exactly with no ray march.
* `BeamComponent` is a thin beam of light such as a laser. It bends through glass, bounces off smooth metal, lights the surface it lands on, and shows in `Scene.godRays` as a sharp core with a soft glow. `segments` and `hit` report its path.
* `GetTime()` reads the engine clock in a lit `.fmat`'s depth and shadow passes, so a cutout that animates its alpha casts a matching shadow.
* `GodRaysSettings.resolutionScale` marches god rays at a fraction of the view's size (half by default) and fits them to the full-size depth. Set it to 1 for the previous full-size march.
* A translucent `.fmat` that defines `vec3 ShadowTransmission()` computes the light it lets through per fragment, above 1 to focus it, for caustics on surfaces and in god rays. See [materials.md](https://github.com/bdero/flutter_scene/blob/master/doc/materials.md).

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
