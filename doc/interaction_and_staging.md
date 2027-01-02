# Taps, labels and staging

Make objects respond to a pointer, pin widgets to them, and light and ground them with no setup.

```dart
final orbit = OrbitCameraController();

CameraControls(
  controller: orbit,
  child: SceneView.declarative(
    children: [
      Stage(
        controller: orbit,
        children: [SceneModel('models/shoe.glb', onTap: (_) => buy())],
      ),
    ],
  ),
)
```

## Pointer callbacks

`SceneNode`, `SceneMesh` and `SceneModel` take `onTap`, `onHover`, `onPointerDown`, `onPointerMove`, `onPointerUp`, `onPointerCancel` and a mouse `cursor`. A node built in code takes the same ones through `Node.pointerCallbacks`.

```dart
SceneMesh(
  geometry: geometry,
  material: material,
  cursor: SystemMouseCursors.click,
  onHover: (hovering) => setState(() => lit = hovering),
  onTap: (event) => print(event.hit!.worldPoint),
)
```

- An event goes to the nearest surface under the pointer, then to each node above it. `event.stopPropagation()` ends that.
- A surface in front blocks what is behind it, with or without callbacks. Set `Node.raycastable` to false to let the pointer through.
- A node that is pressed keeps the pointer until the release, wherever it goes.
- A drag that turns the camera is not a tap. To drag the node itself, call `event.claim()` in `onPointerDown`, which keeps the camera and any scrollable out of it.
- `onHover` is for a mouse. It reports enter and leave for the node and everything below it.
- A node wins a tap over a `GestureDetector` around the view.

Nothing is cast while no node listens, and moving the mouse casts only if some node has `onHover`, `onPointerMove` or a `cursor`.

`ScenePointer` sends the same events from a crosshair, a gamepad cursor or any ray.

Give a tappable node a `SemanticsComponent` with a label. Assistive technology then taps it through the same `onTap`. A pointer also calls a `SemanticsComponent.onTap` on a node that has no callback of its own.

## Anchored widgets

`SceneAnchor` pins an ordinary widget to a point, in the space of the scene widget above it.

```dart
SceneModel(
  'models/watch.glb',
  children: [
    SceneAnchor(
      offset: Vector3(0, 0.02, 0.01),
      occlude: true,
      child: const Chip(label: Text('Sapphire glass')),
    ),
  ],
)
```

- It hides behind the camera and outside the view. `occlude` also hides it behind geometry, `normal` as its surface turns away, and `fadeStart` and `fadeEnd` with distance.
- To follow a part of a model, put it in a `SceneSubtree` whose `parent` is that node.
- It keeps its size on screen. For a widget that is part of the scene, use a [`WidgetComponent`](widgets.md).

## Stage

`Stage` fits its children to the view, lights them, and puts a soft shadow under them. It frames again when meshes come or go, not when they move.

- `environment` picks an `EnvironmentPreset`.
- `backdrop` shows nothing, the environment out of focus, or the environment with a ground (`StageBackdrop`).
- `lightFormers` adds highlights.
- `controller` lets the user turn the camera. Pass the same one to `CameraControls`.

Each piece also works alone.

## Environment presets

```dart
scene.environment = await EnvironmentPreset.gallery.load();
```

`softboxes`, `gallery`, `overcast`, `sunset` and `night` are 80 to 380 KB each, downloaded on first use and shared. An app that names none pays nothing. To work offline, or to serve them yourself, set `EnvironmentPreset.baseUrl` or bundle the file and load it with `EnvironmentMap.fromKtx2Asset`.

On macOS the app needs the `com.apple.security.network.client` entitlement.

## Ground-projected sky

```dart
scene.skybox = Skybox(GroundedSkySource(height: 1.6, radius: 20));
```

Lays the lower half of the environment out as a ground, so objects stand in their backdrop. `height` is how far above the ground the picture was taken. Put a `PlaneGeometry` with a `ShadowCatcherMaterial` at the same level for shadows.

## Light formers

```dart
scene.skyEnvironment = SkyEnvironment(
  EnvironmentSkySource(environment: EnvironmentMap.studio()),
  lightFormers: [
    LightFormer(position: Vector3(-3, 2, 2), width: 1, height: 3),
    LightFormer(
      shape: LightFormerShape.ring,
      position: Vector3(0, 4, 0),
      width: 2,
      height: 2,
    ),
  ],
);
```

Glowing cards baked into the environment, like softboxes around a product. They cost nothing per frame and are never seen themselves. Call `invalidate()` on the `SkyEnvironment` after changing one.
