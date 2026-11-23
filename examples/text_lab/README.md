# text_lab

Dev lab for flutter_scene's text lanes (dev-only, not published). Renders a sample line through each lane offscreen and compares every pixel's coverage with an exact-area CPU reference, and for the curve lane also with the shader's CPU mirror, which separates pipeline faults from the method's own error.

| Check | What it measures |
| --- | --- |
| `curves offset`, `curves stretched` | the curve lane under translation and non-uniform scale, where it is exact area |
| `curves rotated`, `curves skewed` | the curve lane where its font-aligned box only approximates the pixel footprint |
| `atlas` | the atlas lane against the reference placed with the same pixel snapping |

```sh
flutter build macos --debug
./build/macos/Build/Products/Debug/text_lab.app/Contents/MacOS/text_lab
```

The run prints a `TEXT_LAB check` line per case and a final `TEXT_LAB_JSON`, writes each case's image (rendered in red, error times 16 in green, reference in blue) to the temporary directory under `text_lab/`, then exits. The app is not sandboxed so it can read installed fonts; `--dart-define=TEXT_LAB_FONTS=a.ttf,b.ttf` picks them and `--dart-define=TEXT_LAB_STAY=true` keeps it open.

## Demo

`--dart-define=TEXT_LAB_DEMO=true` opens the first text slice's demo instead: one paragraph through Scene text under a looping zoom (8 px per em to full panel), rotation and perspective tilt, with the lane it takes; the same paragraph through Flutter's `Paragraph` from the same font bytes (the compatibility mode); its glyph outlines stroked through the engine's stroker; and a word extruded into a lit mesh whose face is `assets/extruded_text.fmat`. Adding `--dart-define=TEXT_LAB_CAPTURE=true` renders each panel offscreen at moments through the animation, writes PNGs under `text_lab_demo/` in the temporary directory, and exits.

```sh
flutter build macos --debug --dart-define=TEXT_LAB_DEMO=true
./build/macos/Build/Products/Debug/text_lab.app/Contents/MacOS/text_lab
```
