# Sections, edges and picking

Cut a scene open with clip planes or a box, fill the cut, trace a mesh's edges, and pick what is left.

```dart
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

// Keep what is below y = 1.5.
scene.clipPlanes = [Plane.normalconstant(Vector3(0, -1, 0), 1.5)];
// Fill the cut faces.
scene.sectionCapMaterial = UnlitMaterial()
  ..baseColorFactor = Vector4(0.9, 0.35, 0.15, 1);
```

## Clip planes

A plane keeps the side its normal points to. `Plane.normalconstant(n, c)` keeps every point `p` where `n.dot(p) + c` is zero or more. `Scene.clipPlanes` takes up to six, and a point survives only if every plane keeps it.

The planes are read every frame. Move one in place to animate a cut.

```dart
final cut = Plane.normalconstant(Vector3(1, 0, 0), 0);
scene.clipPlanes = [cut];
// Later, each frame:
cut.constant = -sweep;
```

The cut holds everywhere the mesh shows up. The color, depth and shadow passes drop the cut part, culling skips a mesh the planes remove whole, and `Scene.raycast` passes through what is gone.

## Section box

`Scene.sectionBox` keeps only what is inside an oriented box, on top of any planes.

```dart
scene.sectionBox = SectionBox(
  center: Vector3(0, 1, 0),
  halfExtents: Vector3(2, 1, 2),
  rotation: Quaternion.axisAngle(Vector3(0, 1, 0), 0.4),
);
```

`SectionBox.fromAabb` covers an `Aabb3`. The box's fields can change in place too.

## One material at a time

- `Material.clipsToScene = false` keeps a material whole in a cut scene. Use it for the ground, a gizmo, or a backdrop.
- `Material.clipPlanes` and `Material.sectionBox` cut only that material's draws, on top of the scene's. Use them to peel one part open.

## Caps

A cut mesh is hollow where the plane went through it. `Scene.sectionCapMaterial` fills those faces, one flat polygon a plane.

- Only closed meshes get a clean fill. Turn `Material.capsSections` off for sheets and other open surfaces.
- The cap's texture coordinates are world units along the plane, so a hatch texture keeps its scale.
- Caps are drawn in the color pass only, so they cast no shadow.

## What is not cut

- Billboards, point clouds, splats and text draw whole.
- A blended material that is cut shows only its nearest surface, and writes depth.
- Traced global illumination still sees the whole mesh.

## Edge lines

`MeshEdges` draws lines where a mesh's faces meet at a crease, and along open borders.

```dart
SceneMesh(
  geometry: CuboidGeometry(Vector3(1, 1, 1)),
  material: body,
  edges: const MeshEdges(width: 0.01),
)
```

Outside the widget layer, add the lines beside the surface.

```dart
final box = CuboidGeometry(Vector3(1, 1, 1));
node.mesh = Mesh.primitives(primitives: [
  MeshPrimitive(box, body),
  const MeshEdges(width: 0.01).primitiveFor(box)!,
]);
```

- `creaseAngleDegrees` is the angle past which an edge counts, 30 by default. Null draws every edge.
- `width` is in world units.
- `material` shades the lines, flat black when left out.
- The geometry must keep readable triangles (`Geometry.isReadable`). `primitiveFor` returns null when it does not.

Edge lines are cut by clip planes like the mesh they trace.

## Picking

`Scene.raycast` and `raycastNode` test the meshes as drawn. A dense mesh is searched through a triangle tree built on its first cast, so picking a model of a hundred thousand triangles costs about the same as picking a cube.

The tree is rebuilt only when the mesh's vertices change. A mesh rewritten every frame is tested triangle by triangle, as before.

## Many still meshes

Meshes that hold still are batched without being asked. About half a second after a mesh settles, it is merged with the other still meshes of its material into one draw. Moving, hiding or changing any of them takes the batch apart at once, and they draw on their own until they settle again.

- It applies to opaque `PhysicallyBasedMaterial` and `UnlitMaterial` meshes of up to 2,048 vertices.
- A batch costs memory, one copy of each mesh's vertices, up to about a million vertices a scene.
- Meshes that move every frame are never batched and pay nothing for it.

## What walls hide

A perspective view skips the meshes its large opaque ones hide. Each frame the biggest nearby walls, floors and slabs are drawn into a small depth image on the CPU, and a group of meshes whose bounds fall wholly behind them is left out of the view's passes. Nothing is asked of the app, and a mesh that is even partly in sight is always drawn.

- An occluder is an opaque, unskinned mesh of up to 64 triangles that is large for its distance. Dense models hide nothing, so give a building simple wall meshes.
- It pays inside rooms, corridors and streets. A view with open sky finds little to hide and stops asking after a few frames.
- Cut, instanced, skinned and level-of-detail meshes are culled by it but never act as occluders.

Both this and batching live in a part of the engine a web page fetches only once a scene holds 64 meshes. A page that will never draw that many can build with `--dart-define=flutter_scene.scene_scale=false` and leave it out of the script.
