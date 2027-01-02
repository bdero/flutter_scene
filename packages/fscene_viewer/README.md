# @fscene/viewer

An interactive 3D model viewer as a custom element. One script tag and one element show a model that visitors can turn, zoom and, on a phone, place in their room.

```html
<script type="module" src="https://cdn.example.com/fscene-viewer/dist/fscene-viewer.js"></script>

<fscene-viewer
  src="chair.glb"
  alt="A walnut chair"
  style="width: 100%; height: 420px"
  ground-shadow
  auto-rotate
  ar>
</fscene-viewer>
```

With a bundler, `import '@fscene/viewer'` does the same. The module is 6 KB and fetches the engine when a viewer comes near the screen. Serve the package's `dist/` directory as it is, since the engine loads its shaders from beside itself. When a bundler moves the module elsewhere, say where `dist/` is.

```js
import { FsceneViewerElement } from '@fscene/viewer';

FsceneViewerElement.assetBase = '/vendor/fscene-viewer/';
```

## Attributes

| Attribute | What it does |
| --- | --- |
| `src` | The `.glb` or `.gltf` to show. |
| `alt` | Describes the model to assistive technology. |
| `poster` | An image shown until the model is. |
| `loading` | `eager` loads at once. By default a viewer loads as it nears the screen. |
| `camera` | Where the camera starts, `"45deg 20deg"` or `"45deg 20deg 3.5"`. The angle around the model, the angle above it, and the distance, which fits the model when left out. |
| `camera-target` | The point the camera orbits, `"0 0.5 0"`. The model's center by default. |
| `field-of-view` | The vertical field of view, `30deg` by default. |
| `controls` | What input does, any of `orbit zoom pan keyboard`, or `none`. All but `pan` by default. |
| `wheel-zoom` | `always`, `never`, or by default only with Control or Command held, so the page keeps scrolling. |
| `auto-rotate` | Turns the camera while the visitor is idle, unless they asked for less motion. `auto-rotate-delay` is in milliseconds and `auto-rotate-speed` in degrees a second. |
| `environment` | An equirectangular `.hdr`, `.exr`, `.png` or `.jpg`, or a `.ktx2`, that lights the model. A built-in studio by default. |
| `exposure` | Scales the brightness, 1 by default. |
| `tone-mapping` | `pbr-neutral` (the default), `aces`, `agx`, `reinhard` or `linear`. |
| `ground-shadow` | Puts a soft shadow under the model. |
| `variant` | The material variant to show, by name. |
| `autoplay`, `animation` | Plays the model's first animation, or the one named. |
| `ar` | Offers the phone's augmented reality viewer. See below. |
| `backend` | `webgpu`, or `auto` to use it where the browser has it. WebGL2 by default. |

## Hotspots

Any child in a `hotspot` slot is pinned to a point on the model. It fades as the surface under it turns away, and with `data-camera` a click flies the camera there.

```html
<fscene-viewer src="chair.glb">
  <button slot="hotspot" data-position="0 0.9 0.2" data-normal="0 0 1" data-camera="0deg 15deg 1.2">
    Solid walnut
  </button>
</fscene-viewer>
```

`data-node` names a node of the model, and the hotspot then follows it through an animation. To find a point, call `viewer.pick(event.clientX, event.clientY)` from a click.

## Slots and styling

`poster` holds what shows before the model, and `ar-button` replaces the augmented reality button. `::part(canvas)`, `::part(poster)` and `::part(ar-button)` can be styled. The background is transparent, so the element's own CSS background shows through.

## JavaScript

```js
const viewer = document.querySelector('fscene-viewer');

viewer.addEventListener('load', ({ detail }) => {
  console.log(detail.variants, detail.animations);
});
viewer.addEventListener('camera-change', ({ detail }) => {
  console.log(detail.azimuth, detail.elevation);
});

viewer.animateTo({ azimuth: 90, elevation: 20 }, { duration: 800 });
viewer.variant = 'Walnut';
viewer.play('Recline', { loop: false });
const image = await viewer.capture({ type: 'image/webp' });
const file = await viewer.exportModel('glb');
```

The events are `load`, `progress`, `camera-change` and `error`. The types in `dist/fscene-viewer.d.ts` cover everything here.

## Augmented reality

With `ar`, a button appears on phones that have a viewer for it.

- **Android** opens the model in Scene Viewer, which downloads it itself, so `src` or `ar-glb` has to be at a public https address.
- **iOS** opens Quick Look with the `.usdz` at `ar-usdz`, or one made from the model in the page when there is none. That one holds the pose and the variant on screen, and no animation.

`ar-scale="fixed"` keeps the model at its real size, and `ar-placement="wall"` lets Android hang it on a wall.

## Materials

`viewer.setMaterial(source)` draws the model with a `.fmat` material compiled in the page, for editors and tools. The compilers are a separate download of about 1.1 MB on WebGL2 and 2 MB on WebGPU, made on the first call.

A strict content security policy has to allow `'wasm-unsafe-eval'` and workers for it. The viewer on its own needs neither.

## Building

From this directory in the repository,

```sh
dart pub get
dart run tool/build.dart
node test/element_test.mjs
```

`--modules <directory>` adds the compilers `setMaterial` needs, built with `tools/scenec/build.sh --web` and `tools/tint_cli/build.sh --web`.
