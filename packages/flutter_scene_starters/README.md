# flutter_scene_starters

Complete starter games for [Flutter Scene](https://pub.dev/packages/flutter_scene). Each is a small finished game to start a project from, with a title, a difficulty ramp, pause and settings screens, a saved best score, a drawn interface, its own typefaces and recorded sound, and three quality tiers.

| Name | Game |
| --- | --- |
| `stacker` | Cairn, a one-tap stone stacking game |
| `runner` | Sundown Run, a three-lane desert runner |
| `arena` | Lantern, top-down survival by lantern light |

## Installing one

There is nothing to add to a pubspec. In a project that depends on `flutter_scene`, run

```sh
dart run flutter_scene:init --template runner
```

It fetches the release of this package that matches the project's `flutter_scene`, copies the game into `lib/` and `assets/`, adds the packages, assets and fonts it needs to `pubspec.yaml`, and writes a flutter_scene section to `AGENTS.md`. Files that have been edited are left alone unless `--force` is passed. Then run it.

```sh
dart run flutter_scene:dev run
```

A project that lists this package under `dev_dependencies` installs from that copy, with no fetch.

## What is in a starter

- `lib/game.dart` is the simulation, plain Dart with no Flutter in it.
- `lib/world.dart` builds the scene and holds the table of what each quality tier draws.
- `lib/interface.dart` is the drawn interface, and `lib/sound.dart` the sound.
- `assets/fonts/` holds the typefaces with their licenses, and `assets/sounds/` the recordings with a `SOURCES.txt` naming each one.

The code is MIT licensed. The typefaces are under the SIL Open Font License, and the recordings are in the public domain or under CC0.
