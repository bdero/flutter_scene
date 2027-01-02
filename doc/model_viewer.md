# Model viewer

`ModelViewer` shows one model with nothing else to set up. It loads the model, frames it, lets the user orbit it, and sits inside a scrolling page without taking the scroll. It is meant for product pages, configurators and catalogues.

```dart
import 'package:flutter_scene/scene.dart';

SizedBox(
  height: 420,
  child: ModelViewer.asset('assets/chair.glb'),
)
```

`ModelViewer.network(url)` downloads a `.glb`, `ModelViewer.memory(bytes, cacheKey: ...)` shows one you already hold, and `ModelViewer(source: ...)` takes any `SceneModelSource`.

## What it does on its own

- **Frames the model once**, when it has loaded and the widget has a size, so the whole model fits whatever the aspect ratio. It does not refit while the user is looking. Call `controller.reframe()` to fit again.
- **Lights it** with the built-in studio environment, with no download, over a transparent background. `environment`, `exposure`, `toneMapping` and `backgroundColor` change the look, and `groundShadow: true` puts a soft shadow under the model.
- **Draws only when something changes.** While the user drags, while the camera settles, while it auto-rotates and while a clip plays. An idle viewer, or one scrolled out of sight, draws nothing.
- **Leaves the page its scroll.** A touch drag along the page's scroll direction scrolls the page, and one across it orbits. The mouse wheel scrolls the page, and zooms the model with a modifier key held. `ModelViewerInteraction` changes each of these.

## Loading and errors

```dart
ModelViewer.network(
  url,
  placeholderBuilder: (context, progress) => Center(
    child: Text(progress == null ? 'Loading' : '${(progress * 100).round()}%'),
  ),
  errorBuilder: (context, error, retry) =>
      TextButton(onPressed: retry, child: const Text('Try again')),
)
```

The placeholder shows until the first frame with the model has drawn. `progress` is null while the size is not known.

## The controller

```dart
final controller = ModelViewerController();

ModelViewer.asset('assets/chair.glb', controller: controller);

controller.animateTo(const ModelView(azimuth: 1.2, polar: 0.3));
controller.selectVariant('Walnut');
controller.play('Recline');
final image = await controller.capture(pixelRatio: 2);
```

The controller reports `status`, `progress` and `error` as it loads, and lists the model's `variants` and `animations` once it is ready. A `ModelView` is a camera pose, an azimuth, a polar angle, and optionally a distance, a target and a field of view. Leaving the distance and target out keeps the framed ones.

`variant`, `animation` and `autoplay` on the widget do the same declaratively. A clip plays only when `autoplay` is true or `play` is called.

## Hotspots

A hotspot is a Flutter widget pinned to a point on the model.

```dart
ModelViewer.asset(
  'assets/chair.glb',
  hotspots: [
    ModelHotspot(
      position: vm.Vector3(0, 0.9, 0.2),
      normal: vm.Vector3(0, 0, 1),
      view: const ModelView(azimuth: 0, polar: 0.2),
      child: const Icon(Icons.add_circle),
    ),
  ],
)
```

`position` is in the model's own space, or in the space of the node called `nodeName`, which makes the hotspot follow that node through an animation. With a `normal`, the hotspot fades out as its surface turns away from the camera. With a `view`, a tap flies the camera there.

## Auto-rotate

`autoRotate: true` turns the model after `autoRotateDelay` without input, and stops the moment the user touches it.

## Augmented reality

```dart
ModelViewer.network(
  'https://example.com/chair.glb',
  controller: controller,
  ar: ArModel(
    glb: Uri.parse('https://example.com/chair.glb'),
    usdz: Uri.parse('https://example.com/chair.usdz'),
    title: 'Walnut chair',
  ),
  onOpenAr: (address) =>
      launchUrl(address, mode: LaunchMode.externalApplication),
)
```

`controller.canOpenAr` says whether the device has a viewer that can take one of the files, and `controller.openAr()` opens it. Android opens the `.glb` in Scene Viewer, which needs it at a public https address, and iOS opens the `.usdz` in Quick Look. The phone downloads the file itself, so it shows the file and not what the viewer has on screen.

`onOpenAr` launches the address, with `launchUrl` from `url_launcher` say. The web needs none. `writeUsdz` in `package:scene_formats` makes a `.usdz` from a scene.

## On a page with no Flutter

`BrowserModelViewer` in `package:scene3d/browser.dart` is the same viewer over a canvas element. For a page with no Dart at all, `packages/fscene_viewer` wraps it in a custom element with a JavaScript API.

```html
<fscene-viewer src="chair.glb" camera="35deg 15deg" ground-shadow auto-rotate></fscene-viewer>
```

## Limits

- Download progress on the web is unknown for a compressed response.
- A hotspot is hidden by facing, not by what is in front of it.
