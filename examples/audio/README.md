# flutter_scene audio example

Try the flutter_scene audio features by ear. Every demo plays through the
SoLoud backend ([flutter_scene_soloud](../../packages/flutter_scene_soloud)):
the sounds are `ClipAudioSource` components and one-shots on nodes of a
flutter_scene `Scene`, and the listener is an `AudioListener` node.

The scene is never rendered. The demos are plain Flutter widgets that show
the scene from above, and a ticker advances the scene every frame, which
runs its components and syncs the audio.

## Running

The example is a member of the repository's pub workspace, so its
dependencies resolve with the rest of the repo. From the repo root:

```sh
flutter pub get
cd examples/audio
```

### Desktop and mobile

The native platform folders are not committed. Generate the one you need,
then run with Flutter GPU enabled, as every flutter_scene app needs:

```sh
flutter create . --platforms=macos,ios,android,linux,windows
flutter run -d macos --enable-flutter-gpu
```

### Web

`web/` is committed: its `index.html` already loads SoLoud's web script
(`assets/packages/flutter_soloud/web/init_soloud.js`).

```sh
flutter run -d chrome --enable-flutter-gpu
```

The browser starts audio only after a user gesture, so click once in the
page before expecting sound.

## Demos

Pick a demo with the menu at the top left. Its settings are in the panel at
the bottom right, which collapses into a button.

In every spatial demo the listener sits in the center of the window and
faces up. One scene unit is one meter, drawn as 20 logical pixels, and the
grey rings around the listener are 5 m apart.

The engine runs with a 1024-frame mix buffer (about 23 ms at 44.1 kHz).

| Demo | What to do | What it shows |
| --- | --- | --- |
| 3D position | Drag anywhere to move the siren. | Panning and distance attenuation of a looping sound, and the Doppler shift while it moves. The settings switch Doppler and looping, pick the rolloff model and set the minimum and maximum distance (the circles around the siren). |
| Machine gun | Hold the mouse button. | Automatic fire at the pointer. The burst is one voice that SoLoud repeats by itself (`playRepeating`): each shot starts on its exact sample, whatever the frame rate and the mix buffer, and releasing the button lets the last shots ring out (`stopRepeating`). The low-latency switch restarts SoLoud with the render-ahead ring (1024 frames, 256-frame device period) and shows the latency SoLoud reports. |
| Buses | Play the sounds, then move the sliders. | Ambience, effects and interface sounds on their own buses, each with its volume under the master's. |

## Sounds

The sound files are in `assets/sounds/`. All of them are CC0.

| File | Source |
| --- | --- |
| `footstep.mp3` | [Footsteps single 13](https://sfxmint.com/sounds/footsteps-single-13), shortened; the interface click of the buses demo |
| `gunshot.mp3` | [Impact gunshot 25](https://sfxmint.com/sounds/impact-gunshot-25), shortened |
| `siren.mp3` | [Police siren (US)](https://sfxjar.com/police-siren/) |
