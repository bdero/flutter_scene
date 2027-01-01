## flutter_scene

This app renders 3D with flutter_scene. Read the flutter_scene skills before changing scene code.

`lib/game.dart` is the simulation and has no Flutter in it. `lib/world.dart` builds the scene, places nodes from the simulation's state, and holds the table of what each quality tier draws. `lib/main.dart` is the widget and the input, `lib/shell.dart` is the settings and their storage, and `lib/interface.dart` is the drawn interface: the type, the controls and their motion, all vector drawing in canvas layers. A game with sound keeps it in `lib/sound.dart`, and its recordings in `assets/sounds/`. The typefaces are in `assets/fonts/` with their licenses.

Run the app and keep it running, then look at it and drive it from a second terminal. Every command takes `--json`.

```sh
dart run flutter_scene:dev run -d macos      # add -d chrome for the web
dart run flutter_scene:dev snapshot --app --annotate
dart run flutter_scene:dev tree
dart run flutter_scene:dev commands          # what the game exposes
dart run flutter_scene:dev call game.start
dart run flutter_scene:dev call game.state
dart run flutter_scene:dev tap 400,300
dart run flutter_scene:dev quality --tier low   # or medium, high, auto
dart run flutter_scene:dev pause
dart run flutter_scene:dev step --frames 60
dart run flutter_scene:dev resume
dart run flutter_scene:dev reload            # after an edit
dart run flutter_scene:dev stop
```

A snapshot is the frame the app showed, with each node's box and id when `--annotate` is set. Compare two frames with `dart run flutter_scene:dev diff a.png b.png`. `dart run flutter_scene:dev mcp` serves the same commands as MCP tools.

The game exposes its own commands to these tools with `SceneDevCommands.register`. Debug builds only.
