# canvas_bench

2D benchmark for flutter_scene's canvas renderer (dev-only, not published). Draws thousands of rotating sprites from one atlas through Flutter's canvas and through Scene's quad batcher, and prints UI and raster frame times for each.

| Mode | What it draws |
| --- | --- |
| `canvas_rect` | `save`, `transform`, `drawImageRect`, `restore` per sprite, the way a sprite drawn on its own renders |
| `canvas_atlas` | one `drawRawAtlas` for every sprite, the way a sprite batch renders |
| `scene_rect` | the same per-sprite calls on a `DrawList2D` |
| `scene_atlas` | one `DrawList2D.drawAtlas` for every sprite |

Before benchmarking it renders a fixed scene both ways and prints a pixel parity line, writing the two images and their difference to the app's temporary directory.

```sh
flutter build macos --profile
./build/macos/Build/Products/Profile/canvas_bench.app/Contents/MacOS/canvas_bench
```

The run prints a `CANVAS_BENCH` line per phase and a final `CANVAS_BENCH_JSON`, then exits. `--dart-define=CANVAS_BENCH_COUNTS=1000,10000` picks the sprite counts and `--dart-define=CANVAS_BENCH_STAY=true` keeps the window open.

Raster times at low counts include waiting on the next drawable, so they measure back pressure rather than work until the raster thread is busy.
