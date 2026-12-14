---
name: flutter_scene-audio
version: 1
description: Write correct game audio in flutter_scene, with low latency and low per-frame cost first. Use whenever a scene needs sound (effects, footsteps, gunfire, music, ambience, dialogue, interface sounds), spatial audio or Doppler, a looping emitter (a torch, a waterfall), mix buses, volume sliders, fades, ducking, a pause menu, reverb or other effects and their order, visuals that follow the sound (a spectrum, a level meter, a light pulsing with the music), sounds timed to a beat, a seek or a progress bar, audio from a URL or from bytes, audio declared in a `.fscene`, or audio on the web or with the app in the background, and whenever sound is silent, late, uneven, clicking, clipping, cut off when many play, missing at a distance, or costly in CPU or memory, because the right call depends on the kind of sound and the obvious one (a one-shot from the game loop, a volume set every frame) is usually the slow or late one.
---

# Game audio in flutter_scene

Audio in flutter_scene is a contract (`package:flutter_scene/audio.dart`) played by a backend. This skill uses the SoLoud backend, `flutter_scene_soloud`, which implements all of it; FMOD (`flutter_scene_fmod`) implements the core and ignores or refuses the rest. Add one audio backend, not both.

**The one thing to internalize: decide what kind of sound it is before choosing the call.** A reactive sound (a shot, a step, a click) must start at once and cost nothing to play. A background sound (music, ambience, dialogue) must not occupy memory or be cut off. They load, play and behave under load differently, and the wrong pairing is where latency, memory and dropped sounds come from.

| | Reactive sound | Background sound |
|---|---|---|
| Examples | shots, steps, impacts, interface clicks | music, ambience, dialogue |
| Load with | `engine.loadClip(asset)`: decoded in memory | `engine.loadStreamedClip(asset)`: decoded while it plays |
| Play with | `engine.playOneShot(clip, position: ...)` or a `ClipAudioSource` | `engine.playMusic(clip, fadeIn: ...)`, with `looping: false` for dialogue |
| Start | at once | not latency critical |
| Under load | may be dropped (`AudioPriority.low`) | never dropped (`AudioPriority.high`) |

## Setup

```sh
flutter pub add flutter_scene_soloud
```

```dart
import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:vector_math/vector_math.dart';

final scene = Scene();
// The engine first, on the scene root: sources and listeners find it when
// they mount, and the scene syncs the engine of its root every frame.
final engine = SoloudAudioEngine();
scene.root.addComponent(engine);
```

- **Assets:** sound files are plain Flutter assets. List them under `flutter: assets:` in `pubspec.yaml` and pass the same key to `loadClip`.
- **Frames:** the engine follows the scene's frames. A scene shown in a `SceneView` advances by itself; a scene that only makes sound needs `scene.update(deltaSeconds)` every frame, or positional sounds stay where they started. Where this skill says "in `update`", it means a `Component`'s `update(deltaSeconds)` or the `onTick` of `SceneView`.

- **Web:** add `<script src="assets/packages/flutter_soloud/web/init_soloud.js" defer></script>` to `web/index.html`. The browser starts audio only after a user gesture.
- **Listener:** with no `AudioListener` in the scene the ears follow the camera, which is right for most games. For a third-person game add `AudioListener()` to the character's node, so sounds are placed around the character and not around the camera.
- **Space:** positions are the scene's, right-handed with -Z forward. One unit is one meter unless `engine.soundSpeed` says otherwise (see Traps).
- **Scene files:** audio declared in a `.fscene` (`audioEngine`, `audioSource` and `audioListener` components) needs `registerSoloudAudioBackend()` once at startup, before the document loads. Without it the scene loads with no engine and no error, and its sources are silent.
- **Formats:** WAV, MP3, Ogg Vorbis, Opus and FLAC. The first build downloads the Ogg, Opus and FLAC libraries, so it needs the network.
- Loads complete after the engine has loaded, so `await engine.loadClip(...)` right after adding the engine is fine.

## Reactive sounds

Preload at level load, play in the callback. Never load in a fire or collision callback: decoding takes longer than the sound is useful.

```dart
// At level load.
final shot = await engine.loadClip('assets/sounds/shot.ogg');
final steps = [
  for (final name in ['step1', 'step2', 'step3'])
    await engine.loadClip('assets/sounds/$name.ogg'),
];

// In the callback: fire and forget, at a place in the world.
engine.playOneShot(
  shot,
  position: muzzle, // a Vector3 in the scene's space
  attenuation: AudioAttenuation(maxDistance: 60, rolloff: AudioRolloff.linear),
);
```

A sound that follows a node, or is declared in a scene, is a `ClipAudioSource` component:

```dart
final footsteps = ClipAudioSource(
  clips: steps,           // played in turn
  pitchVariation: 0.05,   // +-5% per play, so repeats do not sound mechanical
  volumeVariation: 0.2,   // down to 80% per play
  attenuation: AudioAttenuation(maxDistance: 25, rolloff: AudioRolloff.linear),
);
character.addComponent(footsteps);
footsteps.play(); // at each step
```

Without a `position` a one-shot plays flat, at the same volume wherever the listener is: interface sounds, a pickup jingle. `ClipAudioSource(positional: false)` is the same from a node.

```dart
engine.playOneShot(click, bus: ui);
```

A sound that stays at a place and keeps playing (a torch, a waterfall, an engine hum) is a looping source that starts with its node:

```dart
torch.addComponent(
  ClipAudioSource(
    asset: 'assets/sounds/fire.ogg',
    looping: true,
    autoplay: true, // false by default: nothing plays until play()
    attenuation: AudioAttenuation(
      minDistance: 2, // full volume within 2 m
      maxDistance: 20, // silent beyond 20 m
      rolloff: AudioRolloff.linear,
    ),
  ),
);
```

It is paused while it cannot be heard and goes on when it can. `AudioAttenuation` also takes `rolloffFactor`, how steep the curve is, and `dopplerFactor`: `0` turns the pitch shift off for that sound.

### Loading and unloading

Clips loaded for the same asset share one decoded sound, so loading an asset from several places costs no memory. `ClipAudioSource(asset: ...)` loads its own clip on first mount, and disposes it.

Audio that is not an asset: `engine.loadClipFromBytes(key, bytes)` takes a file the app downloaded or generated (clips loaded with the same `key` share one sound, so a key names one sound), and SoLoud's `engine.loadClipFromUrl(url, streaming: true)` downloads a track and decodes it while it plays.

When a level ends, `clip.dispose()` stops what is playing the clip, and the decoded sound is freed with the last clip of its asset. Clips passed to a source in `clip` or `clips` are the app's to dispose.

## Many sounds at once

At most `maxActiveVoices` voices are mixed at once, 32 by default. What a voice gives up is its `AudioPriority`:

- `low` is ended when it cannot be heard, and may give way at the limit.
- `normal` waits while it cannot be heard and goes on when it can.
- `high` always plays.

With no `priority` the engine chooses from the kind of sound: a positional one-shot is `low`, a positional loop `normal`, a flat sound `high`. Set `priority:` on `playOneShot` or on a `ClipAudioSource` for a positional sound that must not be lost, such as a line of dialogue spoken in the world.

## Low latency

A new sound is heard about one device period (12 ms) after the call by default: the engine runs SoLoud with its render-ahead ring, sized from `bufferSize`, and mixes the sound into audio that is not played yet. Do not shrink the buffer to react faster: it gains nothing with the ring and may crackle on mobile. `renderAheadFrames: 0` turns the ring off, and a sound then starts at the next mix buffer, up to 46 ms late. With the ring, a change it cannot mix back (a seek, a resume, a move to another bus, an effect added or set) is heard one to two mix buffers later. A `fadeOut` starts that much later too, without delaying a sound started after it. Native only; the web ignores it.

The engine keeps the output device running while it is mounted, so the first sound after a silence is not late either.

## Sounds on a cadence

One-shots played from the game loop start on mix buffer boundaries, so a fast, steady cadence (automatic fire, a metronome) comes out uneven whatever the frame rate. Let the engine do the timing.

```dart
// The same sound at a fixed period, as one voice. SoLoud repeats it by
// itself, each pass on its exact sample; a backend without a native repeat
// plays each pass as a one-shot, handed over ahead on the audio clock.
final burst = engine.playRepeating(
  shot,
  every: const Duration(milliseconds: 100),
  position: muzzle,
);
burst.update3d(muzzle, Vector3.zero(), attenuation); // while it moves
burst.stopRepeating(); // on release: the last shots ring out

// Sounds at known times (a sequence, impacts of one physics step): start
// each at its time on the engine clock.
final first = engine.clock + const Duration(milliseconds: 100);
for (var i = 0; i < notes.length; i++) {
  engine.playOneShot(notes[i], at: first + beat * i);
}
```

`engine.clock` is the audio clock. `engine.playheadTime` is the time of what is being heard now: compare it with the time a sound was scheduled at to draw something exactly when it sounds. `voice.stopAt(time)` and `voice.fadeAt(time, to, duration)` end a sound on the beat.

## Music and ambience

```dart
final theme = await engine.loadStreamedClip('assets/music/theme.ogg');
final music = engine.playMusic(
  theme,
  bus: engine.findBus('music'),
  fadeIn: const Duration(seconds: 2),
  loopStart: const Duration(seconds: 8), // the intro plays once
);

// Cross-fade to another track.
music.fadeOut(const Duration(seconds: 2)); // then stops by itself
engine.playMusic(battle, fadeIn: const Duration(seconds: 2));
```

`playMusic` loops unless told otherwise. A line of dialogue is streamed like music and played once:

```dart
final line = await engine.loadStreamedClip('assets/voice/intro.ogg');
final speech = engine.playMusic(
  line,
  looping: false,
  bus: engine.findBus('dialogue'),
);
final musicBus = engine.findBus('music')!;
musicBus.fadeVolume(0.2, const Duration(milliseconds: 300)); // duck the music
var ducked = true;

// In update(), once the line is over:
if (ducked && !speech.isPlaying) {
  ducked = false;
  musicBus.fadeVolume(1, const Duration(seconds: 1));
}
```

In a scene, `ClipAudioSource(asset: ..., streaming: true, looping: true, fadeIn: ..., fadeOut: ...)` does the same from a node, and the `.fscene` keys have the same names.

A playback can be paused, moved and followed: `voice.pause()` and `resume()`, `voice.seek(position)`, and `voice.position` with `clip.duration` (null for some streamed formats) for a progress bar. `ClipAudioSource` has `pause`, `seek` and `position` too. No callback tells when a sound ends: read `voice.isPlaying` in `update`, which is false once the sound has finished or was stopped.

## Buses and mixing

Create the buses once, route every sound through one, and mix on the buses.

```dart
final music = engine.createBus('music');
final sfx = engine.createBus('sfx');
final ui = engine.createBus('ui');
final dialogue = engine.createBus('dialogue');

sfx.volume = 0.8;                                   // a settings slider
sfx.pause();                                        // a pause menu: ui plays on
music.fadeVolume(0.2, const Duration(milliseconds: 300)); // duck under dialogue
```

Route a sound with `bus:` on `playOneShot`, `playMusic` and `ClipAudioSource` (`busName:` takes the name, for scenes), and move a playing one with `voice.setBus(bus)`. Buses nest: `engine.createBus('weapons', parent: sfx)`. `engine.masterVolume` is the master slider, and `engine.fadeMasterVolume(0, duration)` fades the whole game out.

Effects go on buses too. One reverb on the effects bus costs the same whatever the number of sounds on it.

```dart
final lowPass = LowPassEffect(cutoff: 600);
sfx.addEffect(lowPass);                              // under water
lowPass.cutoff.fade(20000, const Duration(seconds: 1)); // surfacing: open

sfx.addEffect(ReverbEffect(roomSize: 0.8, wet: 0.4)); // in a cave
```

The effects are `LowPassEffect`, `HighPassEffect`, `ReverbEffect`, `EchoEffect`, `LimiterEffect`, `CompressorEffect` and `EqEffect`. Add a `LimiterEffect` to `engine.masterBus`, after any other master effect, so many sounds at once are turned down instead of clipping. Effects process in the order of `bus.effects`: `addEffect(effect, index: i)` inserts at a position, and `moveEffect(effect, i)` moves one with its values and running fades, so an effect added later can still go in front of the limiter:

```dart
engine.masterBus.addEffect(EqEffect(low: 6), index: 0); // the limiter stays last
```

## Visuals that follow the sound

An analyzer reads what leaves a bus: its waveform, spectrum, peak and RMS level, after the bus's effects and volume, in time with what is heard. Read it in `update`, once per frame: no stream, no listener, no `setState`.

```dart
final analyzer = engine.findBus('music')!.createAnalyzer(
  release: const Duration(milliseconds: 150), // jumps with a beat, sinks back
);
final levels = Float32List(3);

// In update():
analyzer.bands(levels, minHz: 31.25, maxHz: 16000); // bass, mids, treble
light.intensity = 1 + 4 * levels[0];
meter.scale = Vector3(analyzer.rms, 1, 1); // how loud the bus is

analyzer.dispose(); // when nothing shows it any more
```

- **Smoothing is the analyzer's.** Raw levels follow each window and flicker. `attack` and `release` set how long `peak`, `rms`, `fft` and `bands` take to rise and to fall, on the time between windows, so the look is the same at any frame rate: do not lerp the values in `update`. `release` is 100 ms by default and `Duration.zero` reads the raw windows. Both can be changed later (`analyzer.release = ...`). `wave` is never smoothed.
- **`rms` or `peak`.** `rms` is the level of the whole window, which follows how loud the sound is: use it for a meter or a pulse. `peak` is the largest sample: use it to show clipping.
- **The spectrum is on a decibel scale**, 0 at -100 dB and 1 at -30 dB or louder, so the strongest bins of a loud sound all read 1. `bands` leaves out bin 0, the constant offset.

`wave` and `fft` are replaced, never changed in place, and `revision` goes up with each new window. The analysis costs an FFT per window in the audio engine: create the analyzer when something shows it, dispose it after, and pass `fft: false` when the levels or the wave are enough. Analyze the bus of the sounds that should drive the visual (the music bus for a beat), not the master, which carries every sound. A paused bus reads silence at once; a backend without analysis reads silence too.

## Fades, not per-frame volume

A fade is one call, and the engine moves the value while it mixes: smooth at any frame rate, with no Dart code per frame.

```dart
voice.fadeVolume(0.2, const Duration(seconds: 1));
voice.fadePitch(0.5, const Duration(seconds: 2)); // a power-down
```

Oscillators (a tremolo, an auto-pan, a vibrato, a filter sweep that repeats) are SoLoud's own, on its voice and bus types, not part of the contract:

```dart
(voice as SoloudAudioVoice).oscillateVolume(
  0.5,
  1,
  const Duration(milliseconds: 200),
);
```

## When nothing is heard

No error says why a sound is silent. Check in this order:

1. **The engine.** It is on the scene root, added before the sources; a `.fscene` scene has `registerSoloudAudioBackend()` called before it loads.
2. **The play.** `autoplay` is false by default, so a source is silent until `play()`. A load that threw (an asset missing from the `assets:` of `pubspec.yaml`) leaves nothing to play.
3. **The web.** The `init_soloud.js` script is in `web/index.html`, and nothing sounds before the first tap or key.
4. **The distance.** The ears are the camera unless an `AudioListener` is mounted, and a `linear` rolloff is silent beyond `maxDistance`. Play the sound with `positional: false`: if it is heard, the cause is its position. Sounds that do not follow their nodes or the listener mean the scene is not advancing (see "Frames" in Setup).
5. **The mix.** A paused bus, a bus or master volume at zero, or the app in the background.
6. **The voice limit.** With many sounds playing, a `low` sound is the first to go (see "Many sounds at once").

## When you see X, recommend Y

| When you see | Recommend | Why |
|---|---|---|
| `loadClip` in a fire, hit or step callback | Load at level load, keep the `AudioClip`, play in the callback | Decoding is far slower than the sound is useful; clips of one asset share one decoded sound anyway |
| A music or ambience file loaded with `loadClip` | `loadStreamedClip`, played with `playMusic` | A decoded track takes tens of megabytes; streamed, it takes a small buffer |
| A short, frequent sound loaded with `loadStreamedClip` | `loadClip` | A streamed sound decodes while it plays and starts later |
| `volume` or `pitch` set every frame from `update` to fade | `fadeVolume`, `fadePitch`, or a bus `fadeVolume` | One call; the engine fades per sample instead of per frame |
| A timer or the game loop calling `playOneShot` at a fixed rate | `playRepeating(clip, every: ...)`, then `stopRepeating()` | One voice, each pass on its exact sample; the loop only reaches buffer boundaries |
| Sounds played with `Future.delayed` or frame counting to hit a beat | `playOneShot(at: engine.clock + ...)`, `stopAt`, `fadeAt` | Placed on the audio clock, to the sample |
| Sound reported late after a tap or a shot | Keep the engine's defaults; check that `renderAheadFrames` is not 0 and that the app did not initialize SoLoud itself | The engine's render-ahead ring gives about one device period of delay instead of up to one buffer; shrinking `bufferSize` does not help |
| The same sound repeated identically (steps, hits) | `pitchVariation`, `volumeVariation` and `clips` on `ClipAudioSource` | Repeats stop sounding mechanical |
| A pause menu stopping or muting every source in a loop | `bus.pause()` on the game buses, the interface on its own bus | One call, and the sounds go on from where they were |
| Dialogue hard to hear over music | `music.fadeVolume(0.2, ...)` and back | Ducking is a bus fade |
| A line of dialogue or a jingle that repeats | `playMusic(clip, looping: false)` | `playMusic` loops by default |
| Distortion when many sounds play at once | `engine.masterBus.addEffect(LimiterEffect())` as the last master effect; lower bus volumes | Summed voices exceed full scale |
| A reverb or filter per sound | One effect on the bus the sounds share | Cost per bus, not per sound; per-sound effects do not exist on the web |
| An effect removed and added again to change the order, or a limiter that is no longer last | `addEffect(effect, index: ...)`, `moveEffect` | The order is the position in `bus.effects`; a move keeps the values and running fades |
| A level lerped by hand in `update`, or bars that flicker | `createAnalyzer(release: ...)`, `attack` | The analyzer smooths on the time between windows: the same at any frame rate, no code per frame |
| Visuals driven by the sound through `engine.system` and its stream, or by the volumes the game set | `bus.createAnalyzer()`, read in `update` | The data is what leaves the bus, after its effects, in time with what is heard; one read per frame, no stream |
| Far sounds that never free their voice, or sounds dropping when many play | A real `maxDistance` with a `linear` rolloff on one-shots; raise `maxActiveVoices`; `priority` on what matters | An inaudible one-shot is ended and frees its slot only if distance silences it |
| Audio declared in a `.fscene` that plays nothing, with no error | `registerSoloudAudioBackend()` at startup | An unregistered backend skips the engine and the scene loads without audio |
| A volume slider or a mute that sets every voice or source | `bus.volume`, `engine.masterVolume` | One call on the bus, whatever plays on it |
| A `Timer` or `Future.delayed(clip.duration)` to act when a sound ends | Read `voice.isPlaying` in `update` | A pause, a seek or a pitch change moves the end; the voice knows it |
| Bytes written to a temporary file to play them | `engine.loadClipFromBytes(key, bytes)` | Loaded from memory, shared by key |
| A feature the contract lacks (a filter not in the list, a waveform, per-channel analysis) | `engine.system` (the `SoLoud` instance), `voice.handle`, `bus.bus`, `clip.source` | The whole flutter_soloud API is reachable; `dart run flutter_soloud:skills` installs its skills |

## Traps

- **The engine goes on the scene root, first.** A source or listener mounted with no `AudioEngine` above it is silent, with no error. An engine on another node plays, but the scene does not sync it each frame, so its positional sounds do not follow the listener or their nodes.
- **The app in the background.** The engine pauses every bus and stops the output device while the app is in the background, and starts them again when it returns. `SoloudAudioEngine(pauseWhenBackgrounded: false)` keeps playing. The engine does not set up the platform audio session (the iOS category, Android audio focus, playing with the screen locked): use the `audio_session` package for that.
- **Android screen recordings without sound.** `lowLatency`, on by default, uses AAudio's low-latency path, which screen recorders cannot capture. Pass `lowLatency: false` to record the game with its sound, at a higher output latency.
- **`AudioRolloff.none` never gets quieter**, so the sound is never inaudible and never frees its voice. The default `inverse` gets quieter and quieter but never reaches silence either: use `linear` with a `maxDistance` for sounds that should disappear.
- **World units and Doppler.** `engine.soundSpeed` is 343, for a world in meters. In a world in centimeters set it to 34300, or the Doppler shift is a hundred times too strong. A node that teleports gets no Doppler burst.
- **A voice is single-use.** Once stopped or finished it cannot be restarted; play again. `ClipAudioSource.voice` is null while the source is stopped.
- **`voice.pan` is for flat voices.** A positional voice is panned by its position.
- **`stop()` and `pause()` click.** They cut the sound where it is. `voice.fadeOut(const Duration(milliseconds: 20))`, with `thenPause: true` to pause, or a `ClipAudioSource` with `fadeOut` removes the click: 10 to 20 ms are not heard as a fade. The fade starts after the audio already mixed, so the voice is silent about 70 to 100 ms after the call by default. Keep the plain call where the sound must end at once.
- **A fade-out is not instant.** After `fadeOut` or a `ClipAudioSource` with `fadeOut`, the voice still reads as playing until the fade ends.
- **Streamed clips on mobile** play from a temporary copy of the asset, which the OS may purge: a play long after the load can throw. Load them when the level starts, not at app start.
- **Web:** a streamed clip keeps its compressed file in memory and is decoded while it plays, the render-ahead ring is ignored, and audio waits for the first user gesture.
- **One analysis per SoLoud bus.** Analyzers of a bus with the same settings share it; one with another `windowSize` or `fft` throws while the first runs. It uses the bus's flutter_soloud visualization: leave `bus.bus.setVisualizationEnabled` alone meanwhile.
- **flutter_soloud's FFT settings.** Analyzers smooth their own data, so the engine turns flutter_soloud's smoothing off for the analyzed bus only (`bus.bus.setFftSmoothing(0)`): leave that alone while the bus has an analyzer. The shared `setFftSmoothing` does not reach an analyzer. `setFftDecibelRange` is one for every visualization and changes the scale of every analyzer's `fft`.
- **A SoLoud bus takes one effect of each kind**, and a low-pass and a high-pass count as the same kind. Adding or removing an effect while the bus plays fades it in or out over 20 ms, with no click: fade its `wet` for a change that is heard.
- **A `playRepeating` voice is one voice**: every pass has the same volume, pitch and position, and it plays until `stopRepeating()` or `stop()`. Without an audio clock (`engine.hasAudioClock` false) the passes are played from the frame loop, so the cadence follows the frame rate. With SoLoud a clip from `loadClip` repeats natively, and a streamed one plays as scheduled one-shots.
- **FMOD** implements loading, voices, buses and 3D. Fades there change the value at once, an effect is kept and changes nothing, and scheduled calls (`at:`, `stopAt`, `fadeAt`) throw `UnsupportedError`. `playRepeating` plays its passes from the frame loop. Oscillators and `loadClipFromUrl` are SoLoud's own.

## More depth

- `examples/audio` in the flutter_scene repository: one demo per feature, to try by ear.
- `SoloudAudioEngine` doc comments: the voice limit and its policy, the background pause, what `system` may and may not be used for.
- The flutter_soloud skills (`dart run flutter_soloud:skills`) for the raw SoLoud API reached through `engine.system`.

## Keeping this skill current

This skill ships inside the flutter_scene package, so upgrading flutter_scene can carry a newer revision of it than the copy installed in the project. Check with `dart run flutter_scene:skills --check`, and update with `dart run flutter_scene:skills`.
