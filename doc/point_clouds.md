# Point clouds and Gaussian splats

Scans and captures have no triangles. flutter_scene draws them two ways, a `PointsComponent` for a cloud of colored points and a `SplatComponent` for a Gaussian splat capture, and `Scene.pick` finds either under the cursor.

## Points

A `PointCloud` holds positions and optional colors. A `PointsComponent` draws it with a quad per point, so a point has a real size on every backend.

```dart
import 'package:flutter_scene/scene.dart';

// x, y, z per point, and 8-bit r, g, b per point.
final cloud = await PointCloud.organize(positions: xyz, colors: rgb);
final points = PointsComponent(cloud)
  ..size = 3
  ..sizeUnit = PointSizeUnit.pixels;
scene.add(Node()..addComponent(points));
```

`size` is in logical pixels, the same at every distance and on every display, or in world units with `PointSizeUnit.world`, where a point shrinks with distance like anything else. `minPixelSize` and `maxPixelSize` bound a world-sized point on screen, so a distant cloud does not dissolve.

A `PointsMaterial` shapes each sprite, a disc by default, a square with `PointShape.square`, or an image with `sprite`. Points are unlit and opaque, cut out where the image's alpha falls under `alphaCutoff`, so they sort against the rest of the scene through the depth buffer. Set `translucent`, or an additive `blending`, to blend them instead. Blended points of one cloud draw unsorted, which suits glows and not surfaces. Points do not cast shadows.

Colors are sRGB unless the cloud says `PointColorSpace.linear`. A cloud with no colors draws in `PointsComponent.color`, which also tints one that has them.

Positions are 32-bit floats. Subtract a common offset from coordinates far from the origin (survey data usually is) before building the cloud, and put the offset on the node.

### Large clouds

`PointCloud.organize` sorts the points into chunks that are compact in space and shuffles each chunk, off the calling thread. That lets the renderer:

- skip chunks outside the view,
- draw a prefix of a chunk as an even sample of it, so a chunk draws no more points than cover the screen area it takes (`adaptiveDensity`, with `density` layers of points),
- hold the whole view to `pointBudget` points (2 million by default, 0 for no limit), shared by the area each chunk covers, with sprites grown to cover for what was left out,
- upload the chunks over several frames (`uploadBytesPerFrame`), nearest first.

`PointsComponent.stats` reports what the last frame drew. `PointCloud.fromArrays` keeps the order given and suits small sets. It is culled by chunk but never thinned.

### Loading a file

`package:scene_formats/point_cloud.dart` reads PLY, PCD, XYZ and LAS files (LAZ is not read yet).

```dart
import 'package:scene_formats/point_cloud.dart';

final loaded = await loadPointCloud(
  bytes,
  options: const PointCloudReadOptions(
    maxPoints: 5000000,
    sourceUpAxis: UpAxis.z,
  ),
);
scene.add(Node()..addComponent(PointsComponent(loaded.cloud)));
```

`maxPoints` reads a larger file at an even stride. The reader recenters the cloud in double precision and reports the origin it took off as `loaded.data.originX`, `originY` and `originZ`.

For a one-shot render or capture, `await Scene.preload(points: true)` and call `uploadAll()` first, since the point shaders load on first use and the cloud uploads over frames.

## Eye-dome lighting

An unlit cloud of one color reads as a flat patch. `EyeDomeLighting` shades each pixel by how far it sits behind its neighbors in the depth buffer, which draws the shape back in without normals.

```dart
scene.postProcess.customEffects.add(EyeDomeLighting(strength: 1.0, radius: 1.4));
```

It works from depth, so it shades every opaque surface in view and leaves the background alone. `radius` is in logical pixels, so the outlines keep their width on every display.

A `PostEffect` of your own can read depth the same way. Pass `inputs: {RenderInput.depth}` and declare `uniform sampler2D scene_depth`. See [post_processing.md](post_processing.md).

## Gaussian splats

`GaussianSplats.fromAsset` and `fromBytes` read a capture and `SplatComponent` draws it.

| Format | Files |
| --- | --- |
| Training PLY | `.ply` |
| Compact splat | `.splat` |
| Compressed PLY | `.compressed.ply` |
| SPZ, versions 1 to 4 | `.spz` |
| SOG, versions 1 to 3 | `.sog`, or a loose `meta.json` beside its images |
| glTF `KHR_gaussian_splatting` | `.glb`, or `.gltf` with embedded buffers, as accessors or as an SPZ buffer view |

The format is read from the file's leading bytes, with the extension as the fallback. Spherical harmonics above degree 2 are dropped.

Each file keeps the frame it was written in. Captures in the training layout and the formats converted from it are usually +Y down, so give their node a half turn about X. A glTF is +Y up.

### A coarse pass first

A large capture takes a while to decode. `passesFromAsset` decodes it twice at once, first one splat in sixteen drawn larger to cover, then the whole set, and `SplatComponent.fromPasses` draws each as it lands.

```dart
final component = await SplatComponent.fromPasses(
  GaussianSplats.passesFromAsset('assets/garden.spz'),
);
scene.add(Node()..addComponent(component));
```

### Level of detail

A loaded set is ordered from its largest, most opaque splats to its smallest. `maxSplats` draws only the first that many, and `lodPixelSize` draws fewer as the capture gets smaller on screen. Neither needs a re-sort, so both can change every frame.

```dart
component
  ..maxSplats = 500000
  ..lodPixelSize = 600; // every splat while 600 pixels or more across
```

## Picking

`Scene.raycast` intersects triangles, which points and splats do not have. `Scene.pick` draws the few pixels around a position into id images on the GPU and reads them back without blocking.

```dart
final hit = await scene.pick(camera, position, viewSize, radius: 3);
if (hit != null) {
  print('${hit.node} element ${hit.elementIndex} at ${hit.worldPosition}');
}
```

`position` and `viewSize` are in logical pixels, the arguments of `Camera.screenPointToRay`. A hit on a point or a splat names its index in the `PointCloud` or `GaussianSplats` and where its center is. A hit on a mesh names its node, and a ray places it. The answer arrives about a frame later, and a pick is cheap enough to ask for on every pointer move.
