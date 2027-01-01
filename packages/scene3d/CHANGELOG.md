## Unreleased

* `Scene.clipPlanes` and `Scene.sectionBox` cut the scene at up to six planes and an oriented `SectionBox`. The color, depth, shadow, velocity and outline passes, culling and raycasts all honor the cut. `Material.clipPlanes` and `Material.sectionBox` cut one material's draws, and `Material.clipsToScene` keeps one whole. `raycastNode` and `raycastNodeAll` take `clipPlanes` and `sectionBox`.
* Scene raycasts (`Scene.raycast`, `raycastNode`, `raycastNodeAll`) search a dense mesh through a triangle tree built on its first cast, with the same hits as before. Casting at a 120,000 triangle model is about 25 times faster, and 50 times for the nearest hit alone.
