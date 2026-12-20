## 0.1.0

* `SceneView` draws a Scene engine scene on a canvas in a Jaspr app, with WebGL2 or WebGPU and no Flutter on the page.
* `SceneViewContent` carries the scene, the camera and a per-frame callback.
* Pre-rendering writes only the canvas, and frames stop while it is scrolled out of view.
