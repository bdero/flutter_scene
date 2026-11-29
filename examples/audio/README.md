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

The background music and buses demos download their music, so the app needs
network access:

- macOS: the generated app is sandboxed without it. Add
  `<key>com.apple.security.network.client</key><true/>` to
  `macos/Runner/DebugProfile.entitlements` (and `Release.entitlements`).
- Android: debug and profile builds have it. For a release build add
  `<uses-permission android:name="android.permission.INTERNET"/>` to
  `android/app/src/main/AndroidManifest.xml`.
- iOS, Linux and Windows need nothing: the track is served over HTTPS.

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
| Buses | Play the sounds, then move the sliders. | Music, effects and interface sounds on their own buses, each with its volume under the master's. The music is the track of the background music demo, streamed on the ambience bus. Pause the game holds the ambience and effects buses while the interface keeps playing. Variation moves the pitch and lowers the volume of the shot and the click at random at each play. |
| Background music | Press Play. | A track downloaded at run time (see the credits), streamed from a temporary file or held decoded in memory. It fades in and out, the bar shows the position and seeks, the loop region repeats from 0:10 to 0:20, and Duck dips the music bus for two seconds. |
| Fades and oscillators | Press the buttons and the chips. | Volume fades and pitch glides on a looping sound, and the oscillators: tremolo (volume), auto-pan and vibrato (pitch). Each is one call, and SoLoud moves the value while it mixes. |
| Bus effects | Play the sounds, then switch the effects on. | A low-pass, a reverb and an echo on a bus, which process everything that plays through it. The sliders set their parameters, and Sweep fades the low-pass cutoff inside the engine. |
| Scheduling | Press Start. | A step sequencer. With On the audio clock, each step is started at its exact time on the engine clock (`playOneShot(at:)`); off, it is played by the frame that reaches it, at the next mix buffer, and the rhythm is uneven. The bar that lights up is the step being heard (`playheadTime`). |

## Sounds

The sound files are in `assets/sounds/`. All of them are CC0.

| File | Source |
| --- | --- |
| `footstep.mp3` | [Footsteps single 13](https://sfxmint.com/sounds/footsteps-single-13), shortened; the interface click of the buses demo |
| `gunshot.mp3` | [Impact gunshot 25](https://sfxmint.com/sounds/impact-gunshot-25), shortened |
| `siren.mp3` | [Police siren (US)](https://sfxjar.com/police-siren/) |

The music of the background music and buses demos is downloaded at run
time; it is not in the repository: Bach, Goldberg Variations, Aria, Musopen recording, CC0 1.0, on
[Wikimedia Commons](https://commons.wikimedia.org/wiki/File:Bach,_Goldberg_Variations,_Aria_(Musopen_version).ogg).
