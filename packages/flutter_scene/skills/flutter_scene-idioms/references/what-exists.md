# What exists in flutter_scene

Complete public API inventory (package version 0.22.0). flutter_scene has lights, shadows, PBR
materials, instancing, LOD, skeletal animation, and a full post-processing stack. If you think a
feature is missing, it is almost certainly here under the name below. Look before you hand-roll.

The public surface is the explicit `show` lists in `lib/scene.dart` (plus the separate barrels
`gpu.dart`, `fscene.dart`, `build_hooks.dart`, `physics.dart`, `audio.dart`). Nothing under
`lib/src` is public unless a barrel shows it.

Import:
```dart
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;   // NOT vector_math_64
```

---

## Node and scene graph

`Node` (`base class Node implements SceneGraph`). Construct `Node({String name = '', Matrix4?
localTransform, Mesh? mesh})`. A non-null `mesh` is wrapped in a `MeshComponent`.

Transform API (0.22.0 added the component properties; older docs say only `localTransform` exists):

| Member | Type | Notes |
| --- | --- | --- |
| `position` | `Vector3` get/set | Getter returns a copy; editing the copy in place throws in debug. Assign to move. |
| `rotation` | `Quaternion` get/set | Same copy rule. |
| `scale` | `Vector3` get/set | Same copy rule. |
| `localTransform` | `Matrix4` get/set | Getter returns the LIVE matrix; in-place edit throws in debug on next read. Assign a fresh matrix. |
| `mutateLocalTransform(void Function(Matrix4) edit)` | method | Edits in place AND dirties the cache. Correct raw-matrix path. |
| `globalTransform` | `Matrix4` get/set | Cached world transform; setter solves for the needed local. |
| `forward` | `Vector3` get | Unit world-space direction of the node's local `-Z` axis (the axis `lookAt` aims). |
| `right` | `Vector3` get | Unit world-space direction of the node's local `+X` axis (screen-right when viewed along `forward`). |
| `up` | `Vector3` get | Unit world-space direction of the node's local `+Y` axis. |
| `lookAt(target, {up, modelFront})` | method | Orients the node's forward axis (local -Z, or the glTF front +Z with `modelFront`) at a world-space target; preserves world position and scale. |
| `lookAtFrom(eye, target, {up, modelFront})` | method | Positions at `eye` and aims -Z at `target` in one call (the imperative camera one-liner). |
| `Node.lookAtTransform(eye, target, {up, modelFront})` | static -> `Matrix4` | The `lookAt` basis as a local transform, for `Node(localTransform:)` and declarative `transform:`. |

-Z is the forward axis engine-wide (cameras, directional/spot/area lights), so the lookAt helpers
aim any of them; imported models face +Z, which `modelFront: true` aims. Compose a plain matrix with `vm.Matrix4.translation(v)`,
`vm.Matrix4.rotationY(a)`, `vm.Matrix4.compose(t, q, s)`. There is no `translate`/`rotateX` on Node.

Hierarchy (`SceneGraph` is a mixin): `add`, `addAll`, `addMesh`, `remove`, `removeAll`. `add` throws
if the child already has a parent. `parent`, `children`, `detach()`, `getRoot()`, `getDepth()`.

Lookup: `getChildByName(name, {excludeAnimationPlayers})`, `getChildByNamePath`,
`getChildByIndexPath`, static `getNamePath`/`getIndexPath`, `meshNodes`, `clone({recursive = true})`.

Per-node flags: `visible` (true), `frustumCulled` (true), `layers` (`kRenderLayerDefault`, a 32-bit
mask, NOT inherited), `castsShadows` (true, not inherited), `shadowStatic` (false), `raycastable`
(true), `renderOrder` (0.0, lowest draws first within its pass after `Material.renderOrder`, NOT
inherited), `highlightColor` (`Vector4?`), `skin` (`Skin?`, set by importers).

Bounds: `combinedLocalBounds`, `combinedWorldBounds`, `markBoundsDirty()`, `isVisibleTo(camera,
size)`. A `null` bounds means always-visible.

Loading models (see Assets): `Node.fromGlbAsset`, `Node.fromGlbBytes`, `Node.fromGltfBytes`.

Geometry readback: `extractMeshData({Matrix4? transform})` flattens the subtree to one `MeshData`.
Throws on instanced meshes, non-triangle primitives, caller-managed geometry, or an empty subtree.

`Scene` (`base class Scene implements SceneGraph`, cannot be subclassed). See the render/lighting/
post sections. `Mesh(geometry, material)`/`Mesh.primitives({primitives})`; `MeshPrimitive(geometry,
material)`; `Mesh.clone()` (shallow, shares geometry+material); `Mesh.localBounds`,
`Mesh.markLocalBoundsDirty()`.

### Camera

- `PerspectiveCamera({double fovRadiansY = 45 * degrees2Radians, Vector3? position /*(0,0,5)*/,
  Vector3? target /*(0,0,0)*/, Vector3? up /*(0,1,0)*/, double fovNear = 0.1, double fovFar =
  1000.0})`. Field names are `fovNear`/`fovFar`, NOT `near`/`far`.
- `PerspectiveCamera.framing(Aabb3 bounds, {direction, fovRadiansY, up, margin = 1.1})`.
- `PerspectiveProjection({fovRadiansY, near = 0.1, far = 1000.0})` and abstract `CameraProjection`,
  `Camera`. Camera basis getters (`position`, `forward`, `up`, `right`, `horizontalForward`, `horizontalRight`) and helpers (`screenPointToRay`, `worldToScreen`, `getViewMatrix`, `getFrustum`). `right` and `horizontalRight` use `forward.cross(up)` in the engine's right-handed world space (`+X` right, `+Y` up, `+Z` out of the screen, `-Z` forward).
- `OrthographicCamera({OrthographicProjection? projection, Vector3? position, target, up})` and
  `OrthographicCamera.framing(bounds, {direction, up, margin})`.
- `OrthographicProjection({OrthographicSize size = OrthographicSize.height(10), zoom = 1.0,
  Vector2? offset, near = 0.0, far = 1000.0})`, plus `.bounds(left:, right:, bottom:, top:)` and
  `.matchingPerspective(fovRadiansY:, distance:)`. Sizes are FULL world extents, never half:
  `OrthographicSize.height(h)`, `.width(w)`, `.contain(w, h)`, `.cover(w, h)`, `.stretch(w, h)`,
  or `.pixelsPerUnit(ppu)` (logical pixels per world unit, so the scale holds as the view resizes).
  Frame with `zoom`/`size`, not by moving the eye. `near` may be negative (isometric scenes that
  extend behind the eye).
- Custom projections: implement `CameraProjection`. The renderer reads perspective versus
  orthographic from the matrix, so effects follow.
- Node-driven: `CameraComponent({CameraProjection? projection, activateOnMount = false})` ->
  `toCamera()` gives a `NodeCamera`. Camera node must not be scaled.
- Interactive cameras: `CameraController` components attached to the camera node. `OrbitCameraController`
  (turntable around `target`; `orbitBy`/`dollyBy`/`panBy`/`frame`), `FlyCameraController` (WASD + drag
  free flight; `moveVertical: false` = grounded first-person; `look`, `setMoveInput`, `forward`, `right`), `FollowCameraController`
  (third-person easing behind `followTarget` node; `orbitBy`/`dollyBy`, `forward`, `right`). All ease with frame-rate
  independent `smoothing` (settle seconds), clamp pitch short of vertical, and write the node via
  `lookAtFrom`. Their input methods take `vector_math` types (`look(Vector2)`, `panBy(Vector2)`), not
  Flutter's, and keys are `KeyUsage` physical positions; convert an `Offset` with `toVector2()`. Wire
  input with the `CameraControls({required controller, enabled, autofocus, child})` widget (Focus +
  gestures + wheel); `SceneView` has no camera-input params by design. A controller still easing
  keeps an on-demand view drawing by itself.
- `ModelViewer.asset(path)` / `.network(url)` / `.memory(bytes, cacheKey:)` shows ONE model with no scene, camera,
  or light to set up (product pages, configurators). It frames the model once at load, orbits, draws only on change,
  and leaves an enclosing scroll view its scroll. `ModelViewerController` (`animateTo(ModelView)`, `reframe`,
  `selectVariant`, `play`, `capture`, `status`), `ModelHotspot(position:, normal:, child:)` pins a widget to the
  model, `groundShadow: true`, `autoRotate: true`, `ModelViewerInteraction` for gesture limits. A clip plays only
  with `autoplay: true` or `controller.play`. Do not hand-build an orbit viewer out of `SceneView` for this.
  `OrbitCameraController` also has `moveTo`/`jumpTo`, goal accessors, azimuth limits, `frameToFit` and auto-rotate.

---

## Components

`abstract class Component`. Lifecycle hooks (exact names): `onAttach`, `onLoad` (async), `onMount`,
`update(double deltaSeconds)` (NOT `onUpdate`), `fixedUpdate(double)`, `onUnmount`, `onDetach`,
`cloneFor(Node)`. Node side: `addComponent`, `removeComponent`, `getComponent<T>()`,
`getComponents<T>()`.
Game input lives in the separate `flutter_scene_input` package: `InputSystem`, `PlayerInput`
(`button`, `axis`, `vector`, `delta`, `fixed`, `contexts`, `overrides`), `ActionSet`, typed actions,
binding nodes (`ButtonBinding`, `DpadBinding`, `StickBinding`, `DeltaBinding`, `ChordBinding`,
`GatedBinding`), processors (`Deadzone`, `Scale`, `Invert`, `PerSecond`), `scene.attachInput`,
`InputListener`, `PointerLock`, `DefaultActions`, drivers, `listenForBinding`, `bindingDisplay`.

Components tick root-first in tree order. For code that must run before every component each frame
(sampling input, applying network state), subclass `SceneTickListener` (`beforeTick(dt)`,
`beforeFixedStep(fixedDt)`, both optional) and register it with `scene.addTickListener`.

| Component | Constructor/notes |
| --- | --- |
| `MeshComponent` | `MeshComponent(mesh)`; `mesh` get/set, `refreshMaterials()` |
| `InstancedMeshComponent` | `InstancedMeshComponent(instancedMesh)` |
| `LodComponent` | `LodComponent(List<LodLevel>, {lodBias = 1.0, hysteresis = 0.1, blendRange = 0.0, shadowFollowsLod = false})`; extends MeshComponent |
| `CameraComponent`, `NodeCamera` | see Camera |
| `DirectionalLightComponent` | `(light)` aims down node local -Z; `.aimed(light, localDir)`; `.fromLightDirection(light)` |
| `PointLightComponent` | `(light)`; `worldPosition` |
| `SpotLightComponent` | `(light)`; `worldPosition`, `worldDirection` |
| `RectAreaLightComponent` | `(light)`; `worldPosition`, `worldRight`, `worldUp` |
| `EnvironmentVolumeComponent` | `({required settings, shape = box, extents, radius = 5.0, blendDistance = 1.0, priority = 0.0, weight = 1.0})` |
| `ReflectionProbeComponent` | `({extents = Vector3.all(5), blendDistance = 1.0, priority = 10.0, weight = 1.0, faceResolution = 128, captureOnActivate = true})`; parallax-corrected local reflections in the box; `requestCapture()` re-captures |
| `MaterialsVariantsComponent` | No public ctor. `MaterialsVariantsComponent.of(root)`/`.allOf(root)`, then `select(name)`, `variants`, `selected` |
| `SemanticsComponent` | `({label, value, hint, button, onTap, ... boundsOverride, properties})` |
| `WidgetComponent` | `({required Widget child, required Size size, pixelRatio = 1.0, worldHeight = 1.0, update = everyFrame, input = automatic, ...})`; `.bindOnly(...)` |
| `SplatComponent` | `SplatComponent(GaussianSplats)` or `await SplatComponent.fromPasses(GaussianSplats.passesFromAsset(path))` (coarse pass first); `opacity`, `splatScale`, `tint`, `shDegree`, `cropBox`, `cropMode`, `maxSplats`, `lodPixelSize` (draw fewer, most important first) |
| `PointsComponent` | `PointsComponent(PointCloud, {PointsMaterial? material})`; `size`, `sizeUnit` (`PointSizeUnit.pixels`, logical, or `.world`), `minPixelSize`, `maxPixelSize`, `color`, `pointBudget` (2 million), `adaptiveDensity`, `uploadAll()`, `stats` |
| `ParticleEmitterComponent` | `({required system, SpriteMaterial? material})`; `facing`, `flipbookColumns/Rows/Blend`, `paused` |
| `MeshParticleEmitterComponent` | `({required system, required List<Geometry> geometries, required material, facing = tumble})` |
| `TrailComponent` | `({width = 0.25, lifetime = 0.6, minVertexDistance = 0.05, maxPoints = 48, ...})`; `emitting`, `clear()` |

`SemanticsComponent`, `SplatComponent`, particle emitters, `TrailComponent`, `WidgetInput`,
`MeshParticleFacing`, `LodLevel`, `EnvironmentVolumeShape` are all exported.

### Point clouds and splats

There is no `gl_PointSize` and no `Points` mesh mode. A point cloud is a `PointCloud` drawn by a
`PointsComponent`, a quad per point, so size works on every backend.

- `PointCloud.organize({required Float32List positions, Uint8List? colors, colorSpace, chunkSize})`
  (async, off-thread) sorts points into chunks so the renderer can cull, thin with distance and hold
  `pointBudget`. `positions` is `x, y, z` per point, `colors` is 8-bit `r, g, b` per point, sRGB
  unless `colorSpace: PointColorSpace.linear`. `PointCloud.fromArrays` keeps the order given, for
  small sets. Subtract a common offset from far-away coordinates first; positions are 32-bit floats.
- `PointsMaterial({TextureSource? sprite, shape = PointShape.circle})`: unlit, opaque with a cutout
  by default (`alphaCutoff`), `translucent = true` or an additive `blending` to blend unsorted.
  Points cast no shadows.
- `EyeDomeLighting({strength = 1.0, radius = 1.4})` in `scene.postProcess.customEffects` shades from
  depth, the way to give an unlit cloud shape.
- `GaussianSplats.fromAsset`/`fromBytes` read `.ply`, `.splat`, `.compressed.ply`, `.spz`, `.sog`
  (or a loose `meta.json`) and glTF with `KHR_gaussian_splatting`, sniffed from the bytes. Captures
  from the training layout are +Y down, so give their node a half turn about X.
- Neither has triangles, so `scene.raycast` cannot hit them. `await scene.pick(camera, position,
  viewSize, {radius = 2})` (logical pixels, the arguments of `camera.screenPointToRay`) returns a
  `ScenePickHit` with `node`, `elementIndex` (the point or splat) and `worldPosition`, or null.
- One-shot captures: `await Scene.preload(points: true)`, and `pointsComponent.uploadAll()`.

### Terrain

Never build ground out of a big `MeshGeometry` grid. `TerrainComponent({TerrainData? data, TerrainPalette? palette,
double? lodBaseRange})` gives LOD, texture layers, holes, colliders and live edits. All coordinates are the node's local space.

- `TerrainData({regionSize = 256.0, resolution = 513})`, resolution a power of two plus one. `terrain.addRegion(x, z)`
  adds ground (none exists until you do). `setHeightSample(gx, gz, h)` and `setHeightsRect` write one global sample grid,
  `sampleSpacing` units apart.
- `TerrainPalette({layers, autoshader, tileSize = 512, heightBlend = 6.0})`, up to 32 `TerrainLayer({name, color /* linear */,
  albedoTexture, normalTexture, occlusionRoughnessTexture, heightInAlbedoAlpha, wallProjection, tiling = 0.25, roughness,
  metallic, normalScale})`. Fields are live, no refresh call. Unpainted ground follows `TerrainAutoshader({flatLayer = 0,
  steepLayer = 1, slopeStartDegrees = 30, slopeEndDegrees = 55})`.
- Edits: `sculptTerrain(data, brush:, x:, z:)`, `paintTerrainLayer(data, brush:, layer:, x:, z:)`,
  `paintTerrainHole(data, brush:, hole:, x:, z:)`, `TerrainBrush({kind = raise, radius, strength, falloff, ...})`.
- Queries: `heightAt`, `normalAt` (null in holes and off the terrain), `layerAt`, `raycast(origin, direction)`.
- `terrain.foliage.add(TerrainFoliageRecipe({geometry, material, layer, density, cullDistance, ...}))` scatters instances.
- One-shot captures: `await Scene.preload(terrain: true)`.

---

## Geometry

### Primitives (`primitives.dart`, all factory constructors, all `extends MeshGeometry`)

| Class | Constructor | Facing/notes |
| --- | --- | --- |
| `CuboidGeometry` | `CuboidGeometry(Vector3 extents, {debugColors = false})` | positional extents; box `-extents/2..+extents/2`; debugColors off |
| `WedgeGeometry` | `WedgeGeometry(Vector3 size)` | triangular prism; base on `y=0`, not Y-centered |
| `PlaneGeometry` | `({width = 1.0, depth = 1.0, segmentsX = 1, segmentsZ = 1})` | XZ plane, faces +Y; no collisionShape |
| `SphereGeometry` | `({radius = 0.5, segments = 32, rings = 16})` | UV sphere |
| `CylinderGeometry` | `({bottomRadius = 0.5, topRadius = 0.5, height = 1.0, radialSegments = 32, heightSegments = 1, bottomCap = true, topCap = true})` | topRadius 0 = cone |
| `CapsuleGeometry` | `({radius = 0.5, height = 1.0, radialSegments = 32, capRings = 8})` | `height` is the mid-section; total Y = height + 2*radius |
| `TorusGeometry` | `({radius = 0.5, tubeRadius = 0.2, radialSegments = 32, tubularSegments = 16})` | XZ plane |
| `DiscGeometry` | `({radius = 0.5, segments = 32})` | XZ, faces +Y |
| `RingGeometry` | `({innerRadius = 0.25, outerRadius = 0.5, segments = 32})` | annulus, XZ, +Y |
| `IcosphereGeometry` | `({radius = 0.5, subdivisions = 2})` | subdivided icosahedron |

Every primitive except `PlaneGeometry` has a `Shape get collisionShape`.

### Swept/procedural (sweep a `ScenePath`; also `BezierPath`, `CatmullRomPath`, `PolylinePath`)

- `RibbonGeometry(path, {width = 1.0, stations = 64, alignment = RibbonAlignment.ground, up, storage = fixed})`; `updatePath(path)`. `RibbonAlignment` = `ground` | `path`.
- `TubeGeometry(path, {radius = 0.5, radialSegments = 12, stations = 64, caps = true, storage})`.
- `ExtrudeGeometry(path, {required List<Vector2> profile, stations = 64, caps = true, storage})`.
- `PolylineGeometry(List<Vector3> points, {width = 8.0, widthMode = screenPixels, cap = butt, dash, perVertexWidth, perVertexColor})`. `extends Geometry`, GPU-expanded for whichever camera renders it, so there is no per-frame call (`updateForCamera` is deprecated and does nothing). `PolylineWidthMode` = `screenPixels` | `worldUnits`; `PolylineCap` = `butt` | `round`; `DashPattern({dashLength, gapLength, cap})`.
- `LineSegmentsGeometry(LineSegmentData segments, {width = 0.01, normalOffset = 0.0})`. `extends Geometry`, GPU-expanded, no per-frame CPU work. For large independent-segment sets.
- `BillboardGeometry({capacity = 256})`. `floatsPerInstance = 14`; `BillboardFacing` = `spherical` | `axisLocked` | `velocityStretched`.

### MeshGeometry, GeometryBuilder, MeshData

`MeshGeometry.fromArrays({required Float32List positions, Float32List? normals, texCoords,
texCoords1, colors, tangents, List<int>? indices, primitiveType = triangle, Aabb3? bounds, storage =
fixed, GeometryBufferArena? bufferArena, retainCpuData = true})`. Components per vertex: positions 3,
normals 3, texCoords/texCoords1 2, colors/tangents 4. Omitted normals on a triangle list are
generated. Omitted indices need a vertex count divisible by 3. `bounds` skips the position scan (it
must actually cover every vertex).

`MeshGeometry.fromMeshData(MeshData data, {storage, bufferArena, retainCpuData})`.

`MeshGeometry.sharingVertices(source, {List<int>? indices})` draws a `fixed` mesh's vertices with its
own indices, uploading only those. `setIndexData(Uint32List)` replaces the indices of any indexed
mesh, `fixed` included, without uploading vertices.

In-place update (require `GeometryStorage.updatable`, all take `{dirtyStart, dirtyCount}`):
`updatePositions`, `updateNormals`, `updateTexCoords`, `updateTexCoords1`, `updateColors`,
`updateTangents`. `rebuild({positions, normals, ...})` may change the vertex/index count.
`applyMeshData(data)`. `GeometryStorage` = `fixed` | `updatable`.

`GeometryBuilder({deduplicate = true})`: `normal(v)`, `texCoord(v)`, `texCoord1(v)`, `color(v)`,
`tangent(v)`, `addVertex(Vector3) -> int`, `addTriangle(a, b, c)` (throws RangeError on bad index),
`packVertices()`, `build({storage, bufferArena, retainCpuData})`. Attribute setters are STICKY.
Calling `normal()` once disables generated normals for the whole mesh.

`MeshData` (isolate-transferable, pure): `MeshData({required positions, required vertexCount,
normals, ..., customAttributes})`, `MeshData.build({required positions, ...})` (derives vertexCount,
generates normals). Derivations: `triangleCount`, `triangles`, `transformed(Matrix4)` (inverse
transpose for normals; a mirror flips winding), `toTriMeshShape()` (hollow static collider),
`toConvexHullShape()` (dynamic body), `unweld({attributes})`, `extractEdges({creaseAngleDegrees})`,
static `merge(parts)`. `MeshAttributeData(data, {components})`; `UnweldAttribute` = `centroid` |
`seed` | `triangleIndex` | `barycentric`; `LineSegmentData({positions, normals})`.

`Geometry` base: `primitiveType`, `localBounds`, `localBoundingSphere`, `setLocalBounds(aabb,
sphere)`, `setVertices(BufferView, vertexCount)`, `setIndices(BufferView, indexType)`,
`setCustomAttribute(name, Float32List, {required components})` (1..4; depth and shadow passes read
it too, so attribute-driven displacement casts its shadow; materials that do not declare it ignore
it, and one that declares an attribute the mesh lacks reads zero), `uploadVertexData(ByteData, vertexCount, ByteData? indices, {indexType =
int16})`, `isReadable`, `extractMeshData()`, `setVertexShader`/`setVertexShaderName`,
`setVertexLayout(descriptor, {bindsModelTransform = true})`, `draw(pass, {instanceCount = 1})`.
`SkinnedGeometry`/`UnskinnedGeometry` subclasses. `GeometryBufferArena({blockSizeInBytes = 16MB})`.

Vertex layout: unskinned 72 bytes/18 floats = position(3) normal(3) texture_coords(2)
texture_coords_1(2) color(4) tangent(4). Skinned 104 bytes/26 floats = + joints(4) weights(4). Do
not hand-pack; use `fromArrays`/`fromMeshData`/`GeometryBuilder`.

### Instancing and LOD

`InstancedMesh({required geometry, required material, cullInstances = false,
sortTransparentInstances = true})`: `instanceCount`, `addInstance(Matrix4, {Vector4? color}) -> int`
(clones the matrix), `instanceTransformAt(i, [out])`, `instanceColorAt(i, [out])` (copies),
`setInstanceTransform(i, m)`, `updateInstanceTransforms(update,
{recomputeWinding = true})`, `setInstanceColor(i, color)`, `removeInstanceAt(i)`, `clearInstances()`.
Attach via `InstancedMeshComponent`.

`LodLevel({required geometry, required material, required double screenSize})` (screenSize = projected
bounding-sphere diameter as a fraction of viewport height, descending, last is the cull floor).
Attach via `LodComponent`. The depth pass always draws level 0, and so does the shadow unless `shadowFollowsLod: true`.

---

## Materials and textures

`Material` (abstract): `name`, `doubleSided` (false), `depthLayer` (0), `depthBias` (0.0),
`renderOrder` (0.0), `setFragmentShader`, `setFragmentShaderName(name, {cubeName})`, `setRadianceCubeFragmentShader`,
`isOpaque()`. `depthLayer` (-8..8) orders coplanar surfaces: a higher layer draws over a lower one
in the same plane at any distance (an overlay on a wall or road gets 1). `depthBias` is a world-unit
nudge toward the camera that buys fewer depth steps with distance; prefer `depthLayer`. `.fmat`
spells the layer `depth_layer:`. `renderOrder` sorts the material's draws within their pass, lowest
first, ahead of `Node.renderOrder` and the depth sort (`.fmat` `render_order:`); it pins which
translucent surface blends over which.

### UnlitMaterial

`UnlitMaterial({TextureSource? colorTexture})`. `baseColorTexture` (field name differs from the ctor
arg), `baseColorTextureTransform`, `baseColorTextureTexCoord` (0), `alphaMode` (`opaque`; `mask` not
implemented, behaves as blend), `baseColorFactor` (linear, white; `setBaseColor(Rgba)` decodes a
Flutter color), `vertexColorWeight` (1.0), `displayReferred` (false; true composites the surface past
exposure, tone mapping, fog and bloom so its colors reach the screen unchanged). Fog applies unless
display-referred.

### PhysicallyBasedMaterial

`PhysicallyBasedMaterial({baseColorTexture, metallicRoughnessTexture, normalTexture, emissiveTexture,
occlusionTexture, EnvironmentMap? environment})`. Every texture slot is a `TextureSource?` with a
`<slot>TextureTransform` and `<slot>TextureTexCoord`.

Core: `baseColorFactor` (white), `vertexColorWeight` (1.0), `metallicFactor` (1.0), `roughnessFactor`
(1.0), `normalScale` (1.0), `emissiveFactor` (`Vector4.zero()`), `emissiveStrength` (1.0),
`occlusionStrength` (1.0), `environment` (null, falls back to `Scene.environment`), `alphaMode`
(opaque), `alphaCutoff` (0.5), `specularAntiAliasingVariance` (0.15), `specularAntiAliasingThreshold`
(0.2).

Features are declared, not switched on by a setter. A material draws with its `definition`, and the
default `PhysicallyBasedMaterial.standard` covers the core inputs above plus `normalTexture`. A
material that uses more gets a definition listing it, kept in a top-level or static `final` with a
`const` set, and shared by every material that needs the same features:

```dart
final carBody = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {PhysicallyBasedFeature.normalMap, PhysicallyBasedFeature.clearcoat},
);
final body = PhysicallyBasedMaterial(definition: carBody)..clearcoat = 0.3;
```

Setting one of these without its feature throws a `StateError` that names the feature: `normalTexture`
(`normalMap`), `specularTexture`/`specularColorTexture` (`specularMap`), `clearcoat`, `sheenColor`
(`sheen`), `transmission`, `diffuseTransmission`, `iridescence`, `anisotropy`, `lightmapTexture`
(`lightmap`), `parallaxScale` (`parallaxOcclusion`). Every other property is free. A loaded model's
materials carry a definition from what the file uses; assign `material.definition` before setting a
feature the file lacked.

Advanced KHR_materials_* (each has a `<name>Texture`): `specular` (1.0), `specularColor`, `ior` (1.5), `clearcoat` (0.0),
`clearcoatRoughness` (0.0), `clearcoatNormalScale`, `sheenColor` (zero), `sheenRoughness` (0.0),
`transmission` (0.0), `diffuseTransmission`, `diffuseTransmissionColor`, `thickness` (0.0),
`attenuationDistance` (inf), `attenuationColor`, `dispersion` (0.0), `iridescence` (0.0),
`iridescenceIor` (1.3), `iridescenceThicknessMinimum` (100.0), `iridescenceThicknessMaximum` (400.0),
`anisotropy` (0.0), `anisotropyRotation` (0.0).

Parallax occlusion: `parallaxScale` (0.0, off; depth in UV units, `0.02` to `0.08` typical) marches a
height field packed in `normalTexture`'s alpha (1 surface, 0 deepest; an opaque alpha is flat, pack
one with `buildTextures(parallaxHeights:)`). `parallaxMaxSteps` (32, 4 to 64), `parallaxShadowStrength`
(0.0, sun self-shadowing), `parallaxSilhouette` (null; `ParallaxSilhouette.unit`, `.bounds(min, max)`,
`.tiles(size)` cut the outline and shadows). Its shaders load on first use, so a one-shot render awaits
`Scene.preload(parallaxOcclusion: true)`.

Triplanar mapping: `triplanarScale` (0.0, off; repeats per world unit) projects every texture slot along
the three world axes, for a mesh with no UVs or stretched ones (terrain, rocks, level blocks). Needs
`PhysicallyBasedFeature.triplanar` in the definition. `triplanarSharpness` (4.0, 1 to 64) narrows the
blend. `triplanarSpace` is `TriplanarSpace.world` by default (textures line up across touching meshes and
slide across one that moves); `TriplanarSpace.object` fixes them to the mesh, per instance and from the
rest pose of a skinned or morphed mesh. Slot UV transforms are not applied and anisotropy is off. A
lightmap or transmission draws by UVs, and `parallaxScale` is ignored with it. Its shaders
load on first use, so a one-shot render awaits `Scene.preload(triplanar: true)`. In a custom `.fmat`,
`#include <triplanar.glsl>` gives `SampleTriplanar` and `SampleTriplanarNormal`, plus
`TriplanarSide(normal)` and `TriplanarPlaneX`/`Y`/`Z(position, side)` for a lookup of your own. Every
face reads upright and unmirrored from outside (top toward +Y on a wall, -Z on a floor or ceiling),
and a normal map's green channel points up the image.

`isOpaque()` is false when `transmission > 0`, `alphaMode == blend`, or `baseColorFactor.a < 1.0`.

`AlphaMode` = `opaque` | `mask` | `blend`. `TextureTransform({offset, scale, rotation})` (glTF
KHR_texture_transform order).

### SpriteMaterial

`SpriteMaterial({TextureSource? colorTexture})`: `colorTexture`, `tint` (white), `softDepthFade`
(0.0), `cameraNearFade` (0.0), `sampler`. Always non-opaque, always cull none. Blend it with
`Material.blending` (`MaterialBlending.normal` | `additive` | `multiply` | `screen` | `subtract` |
`orderIndependent` | `depthPrepass`), which works on any material; `blendMode` (`SpriteBlendMode`)
is deprecated. `orderIndependent` blends crossing or interlocking translucent surfaces the same in
any draw order (use it for glass panes that intersect, in place of sorting them yourself).
`depthPrepass` blends only a mesh's nearest layer (hair cards, foliage, a fading character), with
`alphaMode = AlphaMode.blend` and `alphaCutoff` shaping the depth draw.

### Stylized built-ins (no shader to write)

`ToonMaterial({baseColor, baseColorTexture, rampTexture, bandCount = 3, bandSoftness,
specularColor, specularSize, rimColor, rimStrength = 0, rimWidth, ambientStrength})` is cel shading
lit by the scene's lights and shadows. `ToonOutlineMaterial({color, width = 0.004, screenSpace =
true})` is its ink line, added as a second `MeshPrimitive` over the same geometry.
`MatcapMaterial({texture, tint, intensity, up})` takes its whole look from an image of a lit
sphere. `NormalDebugMaterial()` and `DepthDebugMaterial({near, far, nearColor, farColor})` are debug
looks. All take `Rgba` colors (sRGB), and their shaders load on first use.

### ShaderMaterial (raw GLSL escape hatch)

`ShaderMaterial({gpu.Shader? fragmentShader, radianceCubeFragmentShader, vertexShader,
skinnedVertexShader, depthVertexShader, useEnvironment = false, cullingMode = backFace, windingOrder =
counterClockwise, isOpaqueOverride = true})`. `setVertexShader(shader, {variant = unskinned})`,
`vertexShaderFor(variant)`, `setUniformBlock(name, ByteData?, {stage = fragment})`,
`setUniformBlockFromFloats(name, List<double>, {stage})`, `getUniformBlock`, `uniformBlockNames`,
`setTexture(name, texture, {sampler, stage})` (accepts `gpu.Texture`/`Texture2D`/`RenderTexture`),
`getTexture`, `textureNames`. `ShaderStage` = `vertex` | `fragment`; `MeshVariant` = `unskinned` |
`skinned` | `depth`.

Fragment shaders MUST output linear HDR premultiplied by alpha (exposure, tone mapping, and the
display encode are applied later by the resolve pass). Same contract for `ShaderSkySource` and
`PostInsertion.beforeTonemap` effects. std140 packing is by hand.

### .fmat (declarative, recommended over ShaderMaterial)

`loadFmatMaterial(sourcePath) -> FmatMaterial`, `loadFmatSky(...) -> PreprocessedSky`.
`FmatMaterial(definition)` (from `FmatMaterial.define(source, features: const {...})`) is usable
at once and loads in the background: set parameters right away, read them only after
`await material.whenLoaded`. `FmatMaterial.load(definition)` awaits a loaded one.
`FmatMaterial`: `parameters` (`MaterialParameters`), `shadingModel`, `environment`.
`MaterialParameters` (typed, reflection-backed, throws on wrong type/name): `setFloat`, `setInt`,
`setVec2/3/4`, `setMat4`, `setColor(name, Color)`, `setTexture(name, gpu.Texture, {sampler})`,
`operator []=`, `parameterNames`, `samplerNames`, `hasUniformBlock`.
A `vertex { }` hook's displacement reaches the motion vectors (TAA, `RenderInput.velocity`) only
through a `material_params` value it reads or `camera_position`. Animate it by setting a parameter
each frame, not through a vertex texture or attribute. Unskinned, non-instanced meshes only.

### Textures

`TextureSource` (interface): implementers are `Texture2D`, `RenderTexture`, `GpuTextureSource`. Every
built-in material slot takes a `TextureSource`, not a raw `gpu.Texture`.

`Texture2D` (factories, generates a mip chain): `Texture2D.fromPixels(Uint8List, w, h, {content =
color, sampling})`, `fromImage(ui.Image, {...})`, `fromAsset(String, {content = color, sampling,
bundle})`. `TextureContent` = `color` (sRGB) | `data` (linear, e.g. metallic-roughness/AO) | `normal`
(vector-averaged). `TextureSampling({mipmaps = true, maxMipmapLevels, minFilter = linear, magFilter =
linear, mipFilter = linear, maxAnisotropy = 8, addressMode = repeat})`.

`GpuTextureSource(gpu.Texture, {sampler})` adapts a raw texture. Barrel helpers:
`gpuTextureFromImage`, `gpuTextureFromAsset` (mipless, aliases on materials), `imageFromAsset`,
`imageFromBytes`. Cooked `.fstex`: `loadTexture(sourcePath, {package, bundle, sampling}) ->
TextureSource`, `releaseTexture`, `clearTextureCache`.

Custom-shader GPU barrel (`package:flutter_scene/gpu.dart`): `Shader`, `ShaderLibrary`,
`loadShaderLibraryAsync` (use this, not `ShaderLibrary.fromAsset` which throws on web),
`resolveShaderBundleKey`, `Texture`, `SamplerOptions`, `MinMagFilter`, `MipFilter`,
`SamplerAddressMode`, `IndexType`, `VertexFormat`, `VertexStepMode`.

---

## Lighting and environment

Lights (all in `light.dart`, all fields mutable):

- `DirectionalLight({direction /*(-0.3,-1,-0.2)*/, color, intensity = 3.0, priority = 0, castsShadow
  = false, shadowStrength = 1.0, cacheStaticShadows = true, shadowFadeRange = 2.0, shadowSoftness =
  0.08, shadowCascadeCount = 4, shadowMaxDistance = 150.0, shadowCascadeSplitLambda = 0.6,
  shadowMapResolution = 1024, shadowDepthBias = 0.02, shadowNormalBias = 0.02, shadowAmbientStrength =
  0.0, shadowFilter = rotatedPoisson, shadowCasterFaces = front, contactShadows = false,
  contactShadowDistance = 0.3, angularRadius = 0.005})`. Fade shadows out (dusk) by easing
  `shadowStrength` to 0, which pauses the cascades and keeps the static cache and shader variants;
  a zero `intensity` still renders them, and toggling `castsShadow` pops and recompiles.
- `PointLight({color, intensity = 1.0, range = 0.0, falloffExponent = 2.0, castsShadow = false,
  cacheStaticShadows = true, shadowMapResolution = 512, shadowNear = 0.1, shadowDepthBias = 0.0,
  shadowNormalBias = 0.1, shadowSoftness = 1.0, shadowCasterFaces = front})`. Shadows render six cube
  faces into the shared atlas (a limited number of point casters per frame; the rest shade
  unshadowed). A light that holds still caches its `shadowStatic` casters' faces across frames.
  `profile` shapes the light by direction. `LightProfile.fromIes(text)` reads an IES file, and
  `LightProfile([...])` takes intensities from the node's -Y to its +Y. Turn the node to aim it.
- `SpotLight({color, intensity = 1.0, range = 0.0, falloffExponent = 2.0, direction /*(0,-1,0)*/,
  innerConeAngle = 0.0, outerConeAngle = pi/4, castsShadow = false, ...})`. Its `profile` is
  measured from `direction` and is the whole falloff inside the outer cone. Nothing is lit outside
  the outer cone, so set `outerConeAngle` to cover the part of the profile that should show.
- `RectAreaLight({color, intensity = 1.0, width = 1.0, height = 1.0, range = 0.0})`. Local XY plane,
  emits along -Z, no shadows.
- `SunLight(SunSky source, {castsShadow = true, ...})` drives `Scene.directionalLight` from a sky.

`Node.shadowCastingMode` (`ShadowCastingMode` = `on` (default) | `off` | `doubleSided` |
`shadowsOnly`) selects how a node's meshes cast; `Node.castsShadows` is a deprecated two-state
view of it. `Node.receivesShadows` (true, not inherited) set false skips all shadow sampling on
the node's meshes (sun cascades and contact shadow, spot, point) while they still cast. Every light also has `shadowCasterChannelMask` (8-bit), tested against
`Node.lightChannelMask`, to drop casters from one light's map.

`ShadowCasterFaces` = `front` | `back` | `both`. `DirectionalShadowFilter` = `rotatedPoisson` |
`fixedPcf` | `pcss`. `ShadowCascade`, `Lighting` (per-draw state) are exported.

Scene lighting: `Scene.directionalLight` (`DirectionalLight?`, null = IBL only; honors `direction`;
highest-priority one gets cascaded shadows), `Scene.sunLight`, `Scene.environment` (`EnvironmentMap?`,
null falls back to `EnvironmentMap.studio()`; for genuinely no IBL use `EnvironmentMap.empty()`),
`Scene.environmentIntensity` (1.0), `Scene.environmentTransform` (`Matrix3.identity()`),
`Scene.skybox` (`Skybox?`, null = transparent), `Scene.skyEnvironment`.

### EnvironmentMap

Carries a prefiltered specular radiance atlas AND SH-9 diffuse coefficients (one texture path, no
separate radiance/irradiance). Factories: `.empty()`, `.constantDiffuse(ambientRadiance)`,
`.fromGpuTextures({required prefilteredRadiance, diffuseSphericalHarmonics, diffuseShTexture})` (the
texture must already be prefiltered), `.fromUIImages({required radianceImage, ...})`,
`.fromEquirectHdr({required Float32List linearPixels, w, h, ...})`,
`.fromEquirectImageAsset({required assetPath, maxWidth = 4096, ...})` (auto-detects .hdr/.exr/LDR),
`.fromEquirectImageBytes(...)`, `.fromSky(SkySource, {...})`, `.studio()` (zero-config default).
Deprecated: `.fromAssets` (use `.fromEquirectImageAsset`). Env images must be equirect 2:1.
`prefilterEquirectRadiance` is exported. `Scene.loadEnvironment(assetPath, {showSkybox = true,
skyBlur = 0.0, intensity, exposure, rotationY, maxWidth = 4096, bundle})` is one-call setup.

### Skybox/sky sources

`Skybox(SkySource source, {intensity = 1.0})`. `SkySource` implementers: `EnvironmentSkySource({blurriness
= 0.0})`, `ShaderSkySource({fragmentShader, fragmentShaderName, radianceCubeFragmentShader,
useEnvironment = false})`, `GradientSkySource({zenithColor, horizonColor, groundColor, sunDirection,
sunColor, sunSharpness = 400.0})`, `PhysicalSkySource({sunDirection, sunAngularRadius = 0.0175,
rayleighCoefficient = 2.0, mieCoefficient = 0.005, turbidity = 10.0, energy = 1.0, ...})`.
`SkyEnvironment(ShaderSkySource, {refresh = manual, interval, faceResolution = 128, equirectWidth =
512})`; `SkyEnvironmentRefresh` = `manual` | `interval` | `everyFrame`.

### Exposure and tone mapping

`Scene.exposure` (1.0; not 2.0), `Scene.toneMapping` (`ToneMappingMode.pbrNeutral`; also `aces`,
`reinhard`, `linear`, `agx`), `Scene.agxWhite` (16.29), `Scene.agxContrast` (1.25). Static
`Scene.physicalCameraExposure({required aperture, shutterSpeed, iso})` returns a multiplier to assign
to `exposure`. `ToneMappingMode.linear` at exposure 1.0 is identity, so unlit colors match widgets.

---

## Post-processing

Every effect is a settings object on `Scene`, off by default, turned on with `enabled`. Environment
looks blend via `EnvironmentSettings` (snapshot/lerp of the whole look) and `EnvironmentVolume` /
`EnvironmentVolumeComponent` (spatial).

| Scene field | Type | Key fields (default) | Requires |
| --- | --- | --- | --- |
| `ambientOcclusion` | `AmbientOcclusionSettings` | `method` (obscurance/`groundTruth`), `radius` (0.33), `intensity` (1.0), `power` (1.5), `bentNormals` (false), `halfResolution` (true), `indirectLight` (0.0 = SSGI), `specularMode` | perspective camera |
| `globalIllumination` | `GlobalIlluminationSettings` | world-space irradiance probe field: `volumeMode` (`followCamera`/`fitScene`), `resolution` (16, 8, 16), `extents`, `intensity` (1.0), `hysteresis` (0.95), `visibility` (0.7), `probeUpdateBudget` (0 = all), `feed` (`IrradianceFeed.screenSpace`; `rayTraced` traces probe rays in compute, sees off-screen emitters and sky, falls back to screen space without compute), `emissiveGiBoost` (1.0); `Scene.bakeIrradianceField` bakes it | any camera |
| `screenSpaceReflections` | `ScreenSpaceReflectionsSettings` | `intensity` (1.0), `maxDistance` (24.4), `relativeThickness` (0.02, hit range behind a surface as a fraction of its view depth; raise it to fill holes behind foreground objects, lower it when thin objects smear), `thickness` (0.46, world-unit cap on that range), `stride` (9.0), `maxSteps` (90), `blur` (0.3), `debugView` | perspective camera |
| `fog` | `Fog` | `mode` (`FogMode.exponential`; also none/linear/exponentialSquared), `color`, `density` (0.02), `start`/`end`, needs both `enabled` AND non-none `mode` | any camera |
| `godRays` | `GodRaysSettings` | `intensity` (1.0), `density` (0.5), `anisotropy` (0.7), `stepCount` (24), `maxDistance` (200), `color` | shadow-casting DirectionalLight + perspective camera |
| `depthOfField` | `DepthOfField` | `focusDistance` (10.0), `fStop` (2.8), `focalLength`, `sensorHeight` (0.024), `bladeCount`, `quality` (low/medium/high) | perspective camera |
| `autoExposure` | `AutoExposureSettings` | `strength` (0.55), `compensation`, `minEv` (-4), `maxEv` (4), `speedUp` (3.0), `speedDown` (1.0); multiplies on top of `exposure` | none |
| `postProcess` | `PostProcessSettings` | see below | none |

`AmbientOcclusionMethod` = `obscurance` (McGuire SAO) | `groundTruth` (GTAO). `SpecularAmbientOcclusionMode`
= `none` | `simple` | `bentCone`. `SsrDebugView` = composite/reflectedUv/hitMask/normal/confidence/depth.

`PostProcessSettings` (all sub-settings off by default; mutate the nested objects):
- `colorGrading` (`ColorGradingSettings`): `brightness` (1.0), `contrast` (1.0), `saturation` (1.0),
  `temperature`, `tint`, `lift`/`gamma`/`gain`, `lut` (`ColorLut?`, applies after tone mapping,
  independent of `enabled`), `lutBlend` (1.0).
- `chromaticAberration` (`intensity` 0.2), `vignette` (`intensity` 0.5, `radius` 0.75, `smoothness`
  0.5), `filmGrain` (`intensity` 0.3), `bloom` (`threshold` 1.0, `intensity` 0.15, `scatter` 0.7,
  and `lensFlare`: `enabled` false, `intensity` 1.0, `ghostCount` 4, `ghostSpacing` 0.3, `haloRadius`
  0.35, `haloIntensity` 1.0, `chromaticAberration` 0.005; rides the bloom, needs bloom enabled).
- `motionBlur` (`MotionBlurSettings`): `shutter` (0.5), `maxBlur` (0.04), `sampleCount` (8),
  `objectMotion` (false; true also blurs moving objects by their own motion).
- `customEffects` (`List<PostEffect>`), which also takes the ready-made stylized effects:
  `PixelationEffect({pixelSize})`, `HalftoneEffect({dotSpacing, angle, colored, strength})`,
  `DotScreenEffect`, `GlitchEffect({strength, bands, rate, colorSplit})`,
  `EdgeDetectEffect({edgeColor, backgroundColor, backgroundMix, threshold})`,
  `AfterimageEffect({persistence})`, `ScanlinesEffect({lineSpacing, intensity})`, and
  `SceneTransitionEffect({style, progress, fromColor, fromTexture})` with
  `hold(then: changeTheScene)`/`release()` for cutting between two states of a scene (`SceneTransitionStyle` = fade/wipe/circle/dissolve). Do
  not write a shader for any of these.

`ColorLut.fromCubeString`/`.fromCubeAsset` (Adobe `.cube`, edge 2..64).

Custom post: `PostEffect({gpu.Shader? fragmentShader, insertion = beforeTonemap, enabled = true,
useFrameInfo = false, inputs = const {}})`, added to `scene.postProcess.customEffects`. Engine binds
`uniform sampler2D input_color` at `in vec2 v_uv`, and with `inputs: {RenderInput.depth}` the linear
view depth as `uniform sampler2D scene_depth` (read with `textureLod(scene_depth, uv, 0.0).r`).
`EyeDomeLighting` is a built-in one. `PostInsertion` = `beforeTonemap` (linear HDR premultiplied) |
`afterTonemap` (display-referred). `keepsHistory: true` binds the effect's last result as
`uniform sampler2D previous_color`.

Low render scales: `scene.renderQuality.upscaling = UpscaleFilter.spatial` (with
`upscaleSharpness`, 0.5) upscales a view whose `renderScale` is below 1 with an edge-preserving,
sharpening pass in place of a linear stretch. Extended range on the web: `scene.hdrOutput.enabled
= true` (with `headroom`, 4.0) draws brighter than display white on the WebGPU backend when the
view presents to a page canvas (`ScenePresentation.domCanvas`); check
`HdrOutputSettings.isAvailable`.

---

## 2D (`package:flutter_scene/canvas.dart`)

2D content lives in the same scene graph as 3D and draws on the GPU. It takes the engine's own
value types, not `dart:ui`'s: `Rect2D`, `RRect2D`, `EdgeInsets2D`, `Rgba`, `Vector2`, and the
`BlendMode2D`/`StrokeCap2D`/`StrokeJoin2D`/`PathFillType2D`/`TileMode2D` enums. Convert Flutter
values with `toRect2D()`, `toRRect2D()`, `toEdgeInsets2D()`, `toRgba()`, `toVector2()`,
`toBlendMode2D()` and the like.

- `Node2D({name, position, rotation, scale, skew})` places content on its parent's XY plane, y up.
  Order with `zIndex`, `ySort`, then tree order.
- `CanvasLayer({layer, space, camera, alphaMode, billboard, ...})` is a component; its node's
  subtree is one layer. `CanvasSpace.overlay` (default) draws over the 3D view, `CanvasSpace.world`
  stands in the 3D world. 2D content with no layer above it goes to an implicit overlay layer 0.
- `Camera2D({zoom, pixelsPerUnit, pixelSnap, ...})` views a layer.
- `Sprite2D(texture, {region, pivot, size, color, flipX, flipY, blending, drawMode, border})` draws
  a texture region, or a `SpriteFrame` from a `SpriteAtlas` (`SpriteAtlas.fromJson(texture, json)`,
  `atlas['name']`). `SpriteDrawMode` = `simple` | `sliced` | `tiled`.
- `DrawList2DComponent({onDraw, pixelsPerUnit, retained})` draws immediate shapes through a
  `DrawList2D`: `save`/`restore`/`translate`/`rotate`/`scale`, `drawRect`, `drawRRect`,
  `drawCircle`, `drawOval`, `drawLine`, `drawCanvasPath` (a `CanvasPath`, built with `moveTo`,
  `lineTo`, `quadraticBezierTo`, `close`), `drawTextureRect`, `drawAtlas`, and `CanvasGradient`
  fills. `drawPath(ui.Path)` exists but reads the path back from its metrics; prefer `CanvasPath`.
  Overlay layers multisample 4x where the device can. `scene.canvasMultisampling = false` turns
  that off, and `smoothEdges: true` on `drawCanvasPath` then smooths a path's fill or stroke.
- To draw a stroke on, refill one `CanvasPath` each frame with `reset()` then
  `addTrimmed(source, 0, source.length * t)` (distances, not fractions; a start past the end wraps).
  `pointAt(distance, [out])` and `tangentAt(distance, [out])` follow a path, and
  `addDashed(source, [dash, gap], phase: p)` dashes it. `addText(layout, x: , y: )` appends glyph
  outlines where `drawText` puts them, for stroked, trimmed or clipping type, and
  `addGlyph(run, index)` one glyph, for animating letters separately.
- `Text2D(layout, {color, anchorX, anchorY})` draws a `TextLayout` (from
  `package:scene_text/scene_text.dart`) crisp at any zoom.
- `Material2D` runs custom GLSL on any 2D draw (sprite, shape, path, text). It is a `.fmat` whose
  `canvas { void Canvas(inout CanvasInputs canvas) { ... } }` block changes `canvas.color`, the
  premultiplied color the engine worked out. Inputs: `color`, `texel`, `tint`, `uv` (0 to 1 across
  the record), `texture_uv`, `region`, `texel_size`, `coverage` (read only, applied after),
  `position`, `frag_coord`, `time`, and `CanvasSample(uv)`. Load with
  `await loadFmatMaterial2D('shaders/x.fmat')`, set values through `material.parameters`, and
  assign `sprite.material`, `text2D.material`, `drawList2DComponent.material` or, inside `onDraw`,
  `list.material`. Parameters are per material, so two draws with different parameter values take
  two materials and two batches. For a value that differs per draw, declare it under
  `instance_attributes: [ { type: float, name: amount } ]` (float or vec2/3/4, 8 floats an item),
  read it as `GetInstanceAmount()`, and set it with `sprite.setInstanceAttribute('amount', v)`
  (also on `Text2D`, `DrawList2DComponent` and `DrawList2D`); those draws keep one batch.
  Every material draws sprites, images and tiles. For anything else its `material` block
  lists `draws: [shapes, text, color_glyphs]` (any subset, `shapes` covers paths), and a draw it was
  not built for draws without it, so a material meant for a `Text2D` needs `draws: [text]`. List
  only what the material is set on, since each adds 40 to 100 KB of shader to a web build. `world_passes: true` adds depth
  and shadow shaders for shapes and text on a cut out layer in the 3D world, needed only when
  `Canvas()` changes alpha there. It is not a 3D `Material`, and a `fragment` `.fmat` does not load
  as one.
- `scene.pick2D(position, viewSize)` and `pick2DAll` (`ScenePick2D`) return `CanvasHit`s.
- `DebugDraw2D.line`/`circle`/`box` draw for one frame over every layer.
- `SceneCanvas` implements `dart:ui`'s `Canvas`: `begin(canvas, size)`, draw, `end()` runs
  existing canvas code on the GPU. `CanvasRenderer().render(list, canvas, rect)` draws a
  `DrawList2D` outside a scene.

Nothing 2D draws until its shaders load; `await Scene.preload(canvas: true)` loads them up front.

---

## Scene, render, and widgets

`Scene()` (no args; calls `initializeStaticResources()`, needs a live Flutter GPU context). Methods:
`add`, `addAll`, `addMesh`, `remove`, `removeAll`, `update(dt)` (optional), `render(camera, canvas,
{viewport, pixelRatio})`, `renderViews(views, canvas, {region, pixelRatio})`, `warmUp(views,
{includeOffscreen, sliceBudget, allShadingTiers, extraNodes, onProgress})` (compiles pipelines
offscreen before the first frame; `onProgress` gets a `WarmUpProgress` with `prepared`, `total`,
`fraction`, `done`), `prepare(node, {views, sliceBudget, allShadingTiers, onProgress})` (the same
for a node not yet added, so spawning it later does not hitch), `raycast(ray, {maxDistance, layerMask, where, includeInvisible})`,
`raycastAll(...)`, `pick(camera, position, viewSize, {radius, pixelRatio, layerMask})` (async GPU
pick, the way to hit points and splats), `addRenderPass`/`removeRenderPass`, `captureRenderGraph({viewIndex, request,
timeout})`, `captureEnvironment({required position, faceResolution = 128, equirectWidth = 512,
layerMask})` -> `EnvironmentMap` (one-shot static capture; use `ReflectionProbeComponent` for a
node-anchored, parallax-corrected, auto-blended probe). Statics: `Scene.initializeStaticResources()`,
`Scene.preload({physicalMaterials = true, smaa = false, points = false})` (loads the shaders behind
PBR extensions and `ShadowCatcherMaterial`, the SMAA tables, and the point cloud shaders, which
otherwise load on first use),
`Scene.isReadyToRender`, `Scene.physicalCameraExposure`, `Scene.isAntiAliasingModeSupported`,
`Scene.effectiveAntiAliasingMode`.

`Scene.antiAliasingMode` (`AntiAliasingMode.auto` -> msaa or fxaa; also `none`, `msaa`, `fxaa`,
`smaa`, `taa`), `Scene.smaa` (`SmaaSettings`: threshold, search steps, corner rounding),
`Scene.temporalAntiAliasing` (`TemporalAntiAliasingSettings`),
`Scene.renderScale` (1.0), `Scene.filterQuality` (`SamplingQuality.medium`), `Scene.views`
(`List<RenderView>` for RenderTexture targets).

`RenderView({required Camera camera, RenderTexture? target, Rect2D? viewport /*normalized 0..1,
ignored when target set*/, int layerMask = kRenderLayerAll, order = 0, AntiAliasingMode?
antiAliasingMode, double? renderScale, SamplingQuality? filterQuality, Vector4? clearColor, bool
includeSkybox = true, bool? reversedDepth, bool? fitNearPlane, List<Plane> cullingPlanes})`.
`clearColor` (linear, premultiplied) clears that view's HDR scene color, so exposure and tone
mapping apply to it and the skybox covers it; `includeSkybox: false` leaves `Scene.skybox` out of
one view. There is no per-view background image; draw a quad or use a `ShaderSkySource`.
`kRenderLayerDefault = 1`, `kRenderLayerAll = 0xFFFFFFFF`.

`RenderTexture({required int width, required int height, update = everyFrame, sampling,
linearColor = false, generateMipmaps = false, captureDepth = false})`. With
`captureDepth: true`, `depthTexture` (`r32Float` linear view-space depth in world units, far
depth where empty) and `depthSource` (nearest/clamped `TextureSource`) expose the completed
frame's depth for material or custom-pass sampling. `RenderTextureSampling`,
`RenderTextureUpdate`, `RenderTextureView(renderTexture, {fit = contain, filterQuality = medium,
followLayout = false})`.

Widgets:
- `SceneView(Scene scene, {Camera? camera, SceneCameraBuilder? cameraBuilder, SceneViewsBuilder?
  viewsBuilder, autoTick = true, pixelRatio, onTick, loading, loadingBuilder, errorBuilder,
  revealMinDuration, warmUp = false, warmUpAllShadingTiers, warmUpExtraNodes, onWarmUpProgress,
  children})`. `errorBuilder(context, error, retry)` replaces the
  loading widget when the engine's static resources fail to load; `retry()` loads them again. App-owned scene; does not write scene properties. `camera`,
  `cameraBuilder`, `viewsBuilder` are mutually exclusive.
- `SceneView.declarative({environment, environmentIntensity = 1.0, exposure = 1.0, toneMapping =
  pbrNeutral, camera, cameraBuilder, viewsBuilder, children, ...})`. View-owned scene.
- `SceneViewsBuilder` is exported as of 0.22.0 (older docs list it as a trap; it is public now).
- Declarative widgets: `SceneNode`, `SceneMesh`, `SceneModel`, `SceneSubtree`, `SceneNodeHost`,
  `SceneNodeController`, `SceneModelSource`, `AssetModelSource`, `MemoryModelSource`,
  `SceneAnimationSpec`. `WidgetTexture`, `WidgetTextureController`, `WidgetUpdatePolicy`. `SceneScope`.
- Camera resolution precedence: `camera` -> `cameraBuilder(elapsed)` -> `scene.camera` (or first
  mounted `CameraComponent`) -> default `PerspectiveCamera()`.

`CustomRenderPass`, `RenderInput`, `RenderPassContext`, `RenderStage`, `TransientWriter`,
`NodeFilter`, `HighlightStyle`, render-graph capture types (`CapturedPass`, `CapturedResource`,
`CapturedDraw`, `CapturedSkip`, `RenderGraphCaptureRequest`, `RenderGraphCaptureResult`) are all
exported.

Debugging and profiling (all exported, all on every backend):
- `scene.renderStats.latest` (`RenderFrameStats`): per-frame counters (draws, instances, vertices,
  culled, batches, pipeline binds and builds) per view and per pass with CPU micros, plus
  `history`. Always on; GPU times are null until the engine exposes timestamp queries. Each pass
  also emits a `dart:developer` timeline event, so DevTools shows the frame.
- `Scene.debugAllowRenderGraphCapture = true` then `scene.captureRenderGraph()` captures one frame:
  passes with data flow and thumbnails, and every draw (`pass.draws`) with node path, material,
  shader names, pipeline id, counts, batch size, `batchBreak` reason, and the uniform blocks bound
  for it (`block.decode(draw)` names the members once `ShaderReflection.loadAll()` has run).
  `result.toJson()` / `RenderGraphCaptureResult.fromJson` round-trip a capture as JSON.
- `ShaderReflection.loadAll()` parses every loaded shader bundle; `ShaderReflection.infoFor(shader)`
  gives inputs, uniform block layouts, texture bindings, and `sourceOf(shader)` the compiled MSL,
  GLSL, or SPIR-V for any backend the bundle holds. `FmatCompileException.diagnostics` parses
  compiler errors with line numbers; `shaderSourceWindow` renders the marked source around one.

---

## Assets and animation

Setup: `flutter pub add flutter_scene` then `dart run flutter_scene:init`. Enable Flutter GPU with
`flutter run --enable-flutter-gpu` (native only; nothing for web). Requires Flutter 3.47.6 stable+, NOT
master. Impeller is default; do not pass `--enable-impeller`. Never pass
`--enable-experiment=native-assets` (breaks the build on Dart 3.10+).

Two model-loading paths, do not conflate:

- Pipeline (preferred, needs the `buildScenes` hook): `loadScene(sourcePath, {package, bundle,
  registry, onReload, applyStageTo}) -> Future<Node>`. `sourcePath` is the SOURCE path relative to
  the package root (e.g. `'assets/level.glb'`), NOT a generated name. Companions:
  `loadSceneSubtree`, `releaseScene`, `clearSceneTemplateCache`.
- Runtime glTF (no hook, parses every load): `Node.fromGlbAsset(assetPath)`,
  `Node.fromGlbBytes(bytes)`, `Node.fromGltfBytes(gltfJson, {required resolveUri})`. Each synthesizes
  a root node. A GLB whose images sit beside it by relative URI needs `resolveUri` too, or they bind a
  white placeholder. `resolveTexture: (uri, content) async => texture` hands back a finished
  `Texture2D` instead, so one texture can be cached and shared across models; key the cache by
  `(uri, content)`.

Sibling loaders: `loadTexture` (`.fstex`), `loadFmatMaterial`/`loadFmatSky` (`.fmat`).

Build hooks (`package:flutter_scene/build_hooks.dart`): `buildScenes({buildInput, buildOutput,
inputFilePaths, discoveryRoot = 'assets/', assetMode = generatedTree, compressTextures = false})`,
`buildMaterials({..., includeDirectories})` (directories of the app's own GLSL to `#include`), `buildTextures({..., required textures, contents})`, `buildEngineAssets`,
`buildTargetShaderBundleJson`. Outputs land in `flutter_scene_generated/` (never commit
`.fsceneb`/`.shaderbundle`/`.fmat.json`/`.fstex`). Removed 0.21.0: `legacyOnly`,
`dataAssetsIfAvailable`, `outputDirectory`.

Animation (`Animation`, `AnimationClip`, `AnimationMask`, `AnimationPlayer`,
`AnimationPlayerComponent`, `AnimationGraphComponent`, `AnimationStateMachineComponent` and what
follows are exported):

- Off a loaded model: `node.parsedAnimations`, `node.findAnimationByName(name)`,
  `node.createAnimationClip(animation, {mask})`, `node.removeAnimationClip(clip)`. Clips start
  paused at t=0; call `play()`.
- `AnimationClip`: `playbackTime` (assignment is seek), `playbackTimeScale` (1; negative reverses),
  `weight` (0..1), `playing`, `loop`, `mask` (`AnimationMask({include, exclude})` of channel
  node names, `weights: {'Spine': 0.5}` for a share of the clip, or
  `AnimationMask.subtree(node, feather: 2)`/`AnimationMask.exceptSubtree(node)` for a node and
  everything under it, and `a & b` for both; null drives every target; masked-out nodes are not
  bound or weight-normalized).
  `play()`, `pause()`, `stop()`, `replay()`, `gotoAndPlay(t)`, `seek(t)`,
  `advance(dt)`, `rebind(newTarget, {animation})`. Channels bind by node NAME; channels whose
  node is absent from the subtree are dropped (0.22.0 asserts in debug when ALL channels drop).
- Cross-fade with `walk.crossFadeTo(run, duration: 0.25, sync: true)`, which fades out every other
  clip on the layer so the weights always add up to one, or `clip.fadeTo(weight, duration:)`. Do not
  ramp weights by hand each frame.
- `clip.layer` (0) stacks clips, a higher layer taking a property over by its weight (an upper-body
  clip on layer 1 under a mask). `clip.additive = const AnimationAdditive()` plays a clip on top of
  the rest, measured from its own first frame, from `AnimationAdditive(animation:, time:)`, or from
  `AnimationAdditive.fromRest()`.
- `AnimationPlayer`: `createAnimationClip(animation, bindTarget, {mask})` (a second call with
  the same `Animation.name` replaces), `getClipByName`, `rebind`, `update(dt)` (auto-driven per
  frame).
- `Animation({name, channels})`, `AnimationChannel`, `BindKey({required nodeName, property =
  translation})`, `AnimationProperty` = `translation` | `rotation` | `scale`.
- `AnimationClip.loopBehavior` is `AnimationLoopBehavior.once` | `loop` | `pingPong` (`loop` is
  the bool shorthand). `addEventListener((AnimationEventMarker m) {...})` fires `m.name` and
  `m.payload` once each time the playhead crosses the marker, in either direction. A marker under
  the head when playback starts fires on the first advance, `seek` fires nothing, and a fading or
  zero-weight clip still fires while it plays.
- `AnimationPlayerComponent({animations, autoplay = '', speed = 1})` plays a node's clips as a
  component, which is what a loaded `.fscene` scene uses: `play(name, {fadeDuration})` (a fade
  crossfades from what is playing), `pause()`, `stop()`, `seek(t, {name})`, `clip(name)`,
  `currentClip`, `playing`, `events` (a stream of `AnimationPlayerEvent` with `clipName`, `marker`
  and the clip's `weight`), `bindingDiagnostics` (tracks that found no target, by clip).
- `AnimationStateMachineComponent` drives clips from parameters: `setBool`, `setNumber`,
  `fire(trigger)`, `requestState(name, {duration})`, `state`, `stateChanges`, `events`. Its data
  (states, transitions, conditions) comes from a scene's state machine resource. One update can
  take several transitions, up to `maxTransitionsPerUpdate`.
- `AnimationGraphComponent(graph)` plays an `AnimationGraph` for a character that walks, runs and
  jumps. Make the parameters first and keep them, since they are the handles: `graph.number('speed')`,
  `graph.boolean('grounded')`, `graph.trigger('jump')`. Then set `graph.root` to a tree of
  `AnimationClipNode(animation, {loop = true, speed = 1})`, `AnimationBlendSpace1D(speed, {0: idle,
  1.5: walk, 4: run}, {sync = true, smoothing = 0})`, `AnimationBlendSpace2D(x, y, {(0, 1): ahead})`,
  `AnimationBlendNode(a, b, amount)`, `AnimationLayersNode(base, [AnimationLayer(node, mask:, weight:,
  additive:)])`, `AnimationAddNode(base, added)`, `AnimationOneShotNode(base, shot, trigger: hit,
  fadeIn:, fadeOut:, mask:)`, `AnimationSpeedNode(child, number)` and
  `AnimationStateMachineNode(states: [AnimationGraphState(name, node)], transitions:
  [AnimationGraphTransition(from:, to:, when: [...], duration:)])`. Conditions are `speed > 0.5`,
  `grounded.isTrue`, `jump.fired`, `AnimationCondition.after(0.8)` (passes through the state's clip),
  `AnimationCondition.finished` and `AnimationCondition.atPhase(0.5)`. `from: null` is any state. Set
  `speed.value = v` and call `jump.fire()` (gone after one update, or `fire(hold: 0.15)`). `state`,
  `stateOf(machineName)`, `goTo(state)`, `stateChanges`, `events`, `describe()`. One graph per
  character. A single clip needs none of this.
- IK and other changes after the animations are `PoseModifierComponent`s, run lowest `order` first
  each frame and taken back before the next: `TwoBoneIkComponent(handOrFoot, {target, targetNode,
  pole, matchRotation, weight})` bends a limb (the two parents above the tip unless `middle:` and
  `upper:` are given; `miss` is how far it fell short), and `LookAtComponent.facing(head, model,
  targetNode:, yawLimit:, pitchLimit:, smoothing:)` turns a bone, made before anything plays. Extend
  the class and use `turn(bone, rotation)` and `move(bone, position)` in `modifyPose` for your own.
  Setting a bone's transform in `onTick` does not work, since the animation writes it again.
- Retargeting, for a clip authored on another rig: `AnimationRetargeter(source:
  RetargetRig.fromNode(library), target: RetargetRig.fromNode(hero)).retarget(clip)`, then play the
  result on `hero`. Bones pair by `boneMap` (source name to target name), then `HumanoidBone` slot,
  then name. `rootTranslation: RootTranslation.scaleByHipHeight` | `copy` | `none`, `alignStance:
  true` for an A-pose against a T-pose, `report` for what was paired and dropped. Without it a clip
  on a differently built rig twists it with no error.
- Authored clips in a `.fscene` count time in whole frames on a per-clip `FrameRate` (default 60
  a second). That is an authoring grid, not a playback rate; `playbackTime` and `seek` stay in
  seconds.
- Two animation sources that drive the same node are blended by the scene, not left to whichever
  ran last. `layer` (0) and `weight` (1) on `AnimationPlayerComponent` and
  `AnimationStateMachineComponent` set how: one layer shares a property by weight, and a higher
  layer takes it over by its own weight.
- `SequenceDirectorComponent` plays a scene's sequence resources, timelines of keys, clip blocks,
  nested sequences, camera cuts and markers on the nodes their roles are bound to. `play(name,
  {fadeDuration, roles})` (`roles` binds a role to another `Node` for that play), `pause()`,
  `resume()`, `seek(seconds)`, `seekFrame(frame)`, `skipTo(seconds)`, `skipToEnd()`,
  `stop({fadeDuration})`, `bindRole(role, node)`, `setBool`/`setNumber`/`fire` for branch
  markers, `current`, `time`, `frame`, `playing`, `heldAt`, `events` (a stream of `SequenceEvent`
  with `kind` = `marker` | `hold` | `finished`, `name`, `payload`, `time`), `endBehavior`
  (`SequenceEndBehavior.hold` | `release` | `loop`), `bindingDiagnostics`. It sits on layer 100,
  above players and state machines, so a fade hands nodes over and back. A hold marker stops the
  playhead until `resume()`. `seek` fires no marker; `skipTo` fires what it passes.
- Write a sequence in code with `SceneTimeline()..travel(camera, path, from:, to:, lookAt:)
  ..position(node, {0: a, 2: b}) ..rotation(...) ..scale(...) ..clip(node, animation, from:, to:,
  fade:) ..number({0: 1, 2: 0}, get:, set:) ..color(...) ..event(2, 'name')`, then
  `SequenceDirectorComponent(sequences: [timeline.build('tour')], autoplay: 'tour')`. Eases are
  `TimelineEases.smooth` (the default), `linear`, `easeIn`, `easeOut`, `hold` or any `double
  Function(double)`, such as `Curves.easeInOut.transform`.
- Tie a sequence to a scroll with `SequenceDirectorComponent(..., clock:
  ScrollSequenceClock(scrollController), clockSmoothing: 0.1)`. `AnimationSequenceClock(animation)`
  follows an `AnimationController`, `ManualSequenceClock` its own `progress`, and on a page with no
  Flutter `BrowserScrollClock(section: element)` from `scene3d/browser.dart` follows the page. Works
  with an on-demand view.
- A component that implements `SequenceTimeDriven` (`evaluateSequenceTime(seconds, weight)`) can be
  placed on a sequence's timeline as a component block. What it shows must follow from the time
  alone.
- Declarative: `SceneModel(assetPath, animations: [SceneAnimationSpec(name, {playing = true, loop =
  true, weight = 1.0, speed = 1.0})])`. Note `SceneModel` loads via the runtime glTF path.

Capture (`SceneCapture`, `CapturedFrame`): `SceneCapture(scene, view: RenderView(camera: camera),
width:, height:, framesPerSecond = 60, subframes = 1, shutter = 0.5, followCameraCuts = false)`
renders a scene frame by frame on a fixed step and reads each frame back, the same pixels every
run. `await capture.prepare()`, then `await capture.next()` for each `CapturedFrame` (`index`,
`width`, `height`, `rgba` as premultiplied 8-bit RGBA), `skip(frames)` to run forward without
drawing, and always `dispose()`. It owns the scene's clock from construction to dispose, so call
nothing else that ticks the scene meanwhile; a `SceneView` of the same scene holds its last image.
`subframes` above 1 averages renders across the `shutter` fraction of a frame for motion blur.
`Scene.elapsedSeconds` is the scene's own clock (the sum of its ticks), which shader time and the
other time-driven effects follow. Await `Scene.preload()` before a capture.

The engine-agnostic scene-document core is a separate package `scene` (0.2.0), re-exported through
`package:flutter_scene/fscene.dart`. `flutter_scene_importer` and `flutter_gpu_shim` no longer exist
(folded in). Physics and audio are separate barrels (`physics.dart`, `audio.dart`).

## Depth precision and z-fighting

Defaults that keep depth precise: `Scene.reversedDepth` (true; reversed float depth on Metal and
browsers with clip control) and `Scene.fitNearPlane` (true; the near plane the passes rasterize with
is fitted to visible content each frame, the authored near is the floor, and the public projection is
untouched). Both can be overridden per view with `RenderView.reversedDepth` and
`RenderView.fitNearPlane` (null inherits the scene), for example on a custom offscreen view whose
shader assumes the standard depth range. `Scene.coplanarTieBreak` (false, experimental) gives unlayered
materials and instances a stable order where they overlap exactly. See `depth-and-layering.md`.

Finding fights: `scene.probeDepthConflicts({camera, width = 960, height = 540, layerMask, minPixels
= 4})` -> `Future<DepthConflictReport>` (`conflicts` of `DepthConflict` with `nodeA`, `nodeB`,
`pixelCount`, `bounds`, `distance`; `conflictPixelCount`; `describe()`), rendered from the camera.
`scene.findCoplanarOverlaps({camera})` -> `List<CoplanarOverlap>` (`nodeA`, `nodeB`, `instanceA`,
`instanceB`, `area`, `separation`, `center`, `normal`, `hint`, `exact`, `describe()`), from geometry
with no rendering; debug builds run it once the scene settles and print a summary
(`scene.debugCheckCoplanarOverlaps = false` silences it). `DebugOverlay.depthConflicts` marks fights
live, and `SurfaceDebugChannel.depthGap` shows the gap two surfaces need at each pixel.

## Debugging the surface

`Scene.debug` (a `SceneDebugSettings`): `view` is a `DebugView` over a `SurfaceDebugChannel` (geometry attributes, resolved surface channels, physical fields, object and material identity colors, validation flags, a `custom` channel fed by `material.debug` in a `.fmat`), with `gain`, a scalar range, and a `DebugRangePolicy`; `split` compares the view against the lit image; `overlays` holds `DebugOverlay.wireframe` and `DebugOverlay.depthConflicts`. `Node.debugView` overrides or excludes a subtree. The material channels are compiled in only with flutter_scene's `debug_views` hook user-define (`hooks: user_defines: flutter_scene: debug_views: true`, plus `flutter_scene_debug_views: true` under the app's name when its hook builds materials or engine assets); without it every material draws through the fallback, which serves the geometry and identity channels. `DebugViewRegistry` lists every view by id for tools, and `Scene.debugViewId` selects one by id. Raw `ShaderMaterial`s opt in with `debugViews: true` after defining `FLUTTER_SCENE_DEBUG_VIEWS` and including `material_debug.glsl`; those that do not are drawn by a fallback that stripes the material channels.

---

## Interchange, load control and web workers

Import `package:flutter_scene/export.dart` for the writers. The load control and worker names are in `scene.dart`.

| Name | What it does |
| --- | --- |
| `exportGlb(SceneDocument, {options, onWarning})` | Writes a document as a `.glb`, synchronously, with no renderer. |
| `exportNodeToGlb(Node, {includeRoot, onWarning})` | Writes a live graph as a `.glb`. Async, since textures uploaded by hand are read back. |
| `serializeSceneForExport(Node)` | The document `exportNodeToGlb` writes, for another writer to take. |
| `importGlbToSceneDocument(bytes)` | A `.glb` as a document, with no renderer, for converting files. |
| `flattenSceneMeshes(document)` | Every drawn primitive as `FlatScenePrimitive` (world transform, `MeshData`, `FlatSceneMaterial`). |
| `SceneExportException` | Thrown when a geometry cannot be read. Content with no glTF form is reported through `onWarning` instead. |
| `LoadCancelToken`, `LoadCancelledException` | Stop a load. `token.cancel()`, and the load's future throws. |
| `LoadProgress`, `LoadStage`, `LoadProgressCallback` | What `onProgress` receives. `fraction` runs 0 to 1. |
| `runWithLoadControl`, `reportLoadProgress`, `LoadCancelToken.current` | Carry a token and progress through code with no parameter for them, a custom `SceneModelSource` say. |
| `enableDecodeWorkers({scriptUrl, count})`, `disableDecodeWorkers`, `decodeWorkersEnabled` | The web worker pool for decode work. A no-op that returns false natively. |
| `InstancedMeshComponent` in a scene file | The `instancedMesh` component, which is how a glTF `EXT_mesh_gpu_instancing` node cooks. |

`package:scene_formats` (a separate dependency) has `obj.dart` (`readObj`, `readMtl`), `stl.dart` (`readStl`, `writeStlBinary`, `writeStlAscii`, `writeSceneStl`), `ply.dart` (`readPly`, `readPlyMesh`) and `usdz.dart` (`writeUsdz`).

Commands: `dart run flutter_scene:convert <file.fbx|.usd*>` and `dart run flutter_scene:decode_worker --output web/decode_worker.dart.js`.
