## 0.1.0

* `SceneView` draws a 3D scene on a canvas in a Jaspr site, with WebGL2 or WebGPU and no Flutter on the page. The server writes the canvas and the loading state, and brings none of the engine with it.
* `SceneNode`, `SceneMesh` and `SceneModel` declare a scene as components, with `SceneSubtree`, `SceneNodeHost` and `SceneNodeController` as the bridges to a scene built in code.
* Input on the canvas drives the camera controller on the scene's camera node.
* `SceneAnchor` places HTML at a point in the scene, and can hide it behind geometry, by facing or by distance. `onClick` and `onPointerMove` report the node under the pointer.
* `SceneNode`, `SceneMesh` and `SceneModel` take `onTap`, `onHover`, `onPointerDown`, `onPointerMove`, `onPointerUp`, `onPointerCancel` and a CSS `cursor`.
* `Stage` frames, lights and grounds its children.
* The engine's shaders and a site's models build as part of `jaspr serve` and `jaspr build`.
