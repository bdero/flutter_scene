# Dev tools

`dart run flutter_scene:dev` looks at a running app and drives it from a terminal. It captures frames, prints the live scene graph, changes it, freezes and steps time, sends input, and waits for things to happen. A debug build of any flutter_scene app answers it with no code added, and release and profile builds carry none of it.

It is built for scripts and coding agents as much as for people. Every command takes `--json`, and `dart run flutter_scene:dev mcp` serves the same commands as MCP tools.

```sh
dart run flutter_scene:dev run -d macos
```

Leave that running. It wraps `flutter run`, passes your other arguments through, and adds `--enable-flutter-gpu` on native devices. Then, from a second terminal in the same project,

```sh
dart run flutter_scene:dev snapshot --annotate
dart run flutter_scene:dev tree
dart run flutter_scene:dev inspect /Player
```

## Finding the app

`run` records the app under `.dart_tool/flutter_scene/dev/` in the project, and the other commands pick up the newest one. `--instance <name>` picks another when several run at once (the name defaults to the device). An app started some other way works too, give its VM service URI with `--uri`.

`status` lists what is running, `reload` and `restart` hot reload and hot restart, `logs` prints the app's log, and `stop` ends it.

## Naming a node

`tree` prints the scene graph with an id beside each node. A node is named by that id (`#12`), by its name path from the root (`/Level/Coin[0]` picks the first of several siblings that share a name), or by its index path (`@0/3`). An id lasts as long as the node does, across hot reloads and not across a hot restart.

## Looking

- `snapshot` writes the frame the view showed. It waits until the engine has finished loading before it captures, and reports `settled: false` with the reason when it could not. `--annotate` draws each visible node's box and id, `--settle` freezes scene time and renders until the image stops changing, `--app` captures the whole window with its Flutter UI, and `--max-size` caps the long edge.
- `tree` and `inspect` read the graph. `inspect` gives a node's transform, world bounds, flags, and components with their properties.
- `stats` and `memory` report per-frame draw counts and CPU time, and what the engine holds.
- `audit` lists coplanar faces that overlap and meshes wound inside out, and with `depth_conflicts` the surfaces that trade pixels.
- `debug-view` lists the debug views or switches to one.
- `diff a.png b.png` reports how much of the frame changed and where, and exits 1 past a threshold.

## Changing and driving

- `set /Player position '[0,1,0]'` sets a node property. `--component <type>` sets a component property through the same schema the editor uses.
- `pause`, `resume`, `step --frames 60` and `timescale 0.25` control scene time. Animation, physics, particles, components and `SceneView.onTick` all follow. Game code that keeps its own clock does not.
- `tap`, `drag`, `scroll` and `key` send input, at a point in the view or at a node with `--node`. Each returns once the frame that handled it has rendered. `pick x,y` reports what is under a pixel.
- `wait node /Boss`, `wait gone /Door`, `wait property /Player position.y '>' 2`, `wait frames 30` and `wait log <pattern>` block until the condition holds or `--timeout` runs out.

## Your own commands

An app can expose its own actions to the tools.

```dart
SceneDevCommands.register(
  SceneDevCommand(
    'game.goto',
    summary: 'Jumps to a named moment.',
    arguments: const [
      SceneDevArgument('moment', SceneDevArgumentType.string, required: true),
    ],
    handler: (args) => game.jumpTo(args['moment']! as String),
  ),
);
```

```sh
dart run flutter_scene:dev commands
dart run flutter_scene:dev call game.goto --arg moment=boss
```

An `--arg` value is read as JSON, and as a plain string when it is not JSON. Registration stores nothing outside debug builds, so it can stay in shipping code. A handler returns any JSON value, and throws `SceneDevException` to fail with a code a client can branch on.

## How it reaches the app

Debug builds register VM service extensions named `ext.flutter_scene.dev.*`, the same channel hot reload uses. Nothing listens on a port in the app. Each extension takes one `args` parameter holding a JSON object, so any VM service client can call them, and `ext.flutter_scene.dev.hello` describes every method.

Set `SceneDevTools.enabled = false` before the first `Scene` is created to keep the service off in a debug build.

## Limits

- Debug builds only.
- A view that presents to its own canvas element on the web cannot be captured yet.
- Key input is not available on the web. Elsewhere it first reports the app as resumed, so a window that is not in front still routes keys to its focused widget.
- `pick` tests skinned meshes at their rest pose and skips instanced meshes.
- A view built from `viewsBuilder` has no single camera, so `--annotate`, `pick` and `--node` do not work on it.
