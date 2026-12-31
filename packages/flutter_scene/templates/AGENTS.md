## flutter_scene

This app renders 3D with flutter_scene. Read the flutter_scene skills before changing scene code.

Run the app and keep it running, then look at it and drive it from a second terminal. Every command takes `--json`.

```sh
dart run flutter_scene:dev run -d macos      # add -d chrome for the web
dart run flutter_scene:dev snapshot --annotate
dart run flutter_scene:dev tree
dart run flutter_scene:dev inspect /Player
dart run flutter_scene:dev pause
dart run flutter_scene:dev step --frames 60
dart run flutter_scene:dev resume
dart run flutter_scene:dev key d
dart run flutter_scene:dev commands
dart run flutter_scene:dev reload            # after an edit
dart run flutter_scene:dev stop
```

A snapshot is the frame the app showed, with each node's box and id when `--annotate` is set. Compare two frames with `dart run flutter_scene:dev diff a.png b.png`. `dart run flutter_scene:dev mcp` serves the same commands as MCP tools.

The app can expose its own commands to these tools with `SceneDevCommands.register`. Debug builds only.
