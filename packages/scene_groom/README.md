# Scene Groom

`scene_groom` is an experimental, opt-in Dart package for preparing fur,
beards, and scalp hair for Scene. It depends on the public
`scene_world_3d` API and can be used from Flutter Scene or the standalone
Scene 3D runtime.

- `GroomAsset` stores packed centerlines, per-point radii and optional
  strand IDs, groups, guide IDs, and root UVs.
- `GroomBinding.prepare` bakes authored triangle attachments into skin
  weights that can be shared across character instances. Use
  `matchesSurface` when reimporting a mesh. `GroomPoseCache` and
  `GroomGuideSimulation`
  supply animated positions for fixed-topology grooms.
- `buildGeometry` creates native strand geometry for a Scene mesh.
  `decimate` and `buildCards` prepare strand and card variants for the
  scene's existing LOD controls.

After initializing the Scene renderer, build a mesh from an asset:

```dart
import 'package:scene_groom/scene_groom.dart';
import 'package:scene_world_3d/scene.dart';

Node createCoat(GroomAsset asset, Material material) =>
    Node(mesh: Mesh(asset.buildGeometry(), material));
```

Use a strand-enabled material as described in the
[material guide](../../doc/materials.md#groom-rendering). Fiber lighting,
visibility, shadowing, and temporal resolve are supplied by the renderer.
See the [Fur Strands and Little Ice Cove examples](../../examples/flutter_app/tool/fur_strands/README.md)
for the Alembic fixture and offline conversion tools.
