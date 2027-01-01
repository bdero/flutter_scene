# flutter_scene_soloud

SoLoud audio backend for [flutter_scene](https://pub.dev/packages/flutter_scene). Implements the abstract audio contract (`AudioEngine`, `AudioVoice`, `AudioBus`, `AudioClip`) over the SoLoud engine through [flutter_soloud](https://pub.dev/packages/flutter_soloud).

## Usage

Attach the engine to the scene root, then use the contract types from flutter_scene:

```dart
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';

final scene = Scene();
scene.root.addComponent(SoloudAudioEngine());

final ambience = Node();
ambience.addComponent(ClipAudioSource(
  asset: 'assets/sounds/waterfall.ogg',
  autoplay: true,
  looping: true,
));
scene.add(ambience);
```

With no `AudioListener` mounted, the ears follow the scene's primary camera. Serialized `.fscene`/`.fsceneb` scenes containing `audioSource` components play through whichever engine the app mounts.

## Low latency

A new sound would start at the next mix buffer, up to about 46 ms late with the default 2048 frames. The engine therefore runs SoLoud with its render-ahead ring, sized from the buffer: a new sound is mixed into audio that is not played yet and is heard about one device period later (about 12 ms). Native only.

`renderAheadFrames` and `devicePeriodFrames` set other sizes, and `renderAheadFrames: 0` turns the ring off. With the ring, a change it cannot mix back (a seek, a resume, a move to another bus, an effect added or set) is heard one to two mix buffers later. A `fadeOut` starts that much later too, without delaying a sound started after it.

For steady automatic fire, `engine.playRepeating(clip, every: ...)` returns one voice that SoLoud repeats by itself, each pass on its exact sample.

## Music, fades, and buses

Load music as a streamed clip, so it is decoded while it plays instead of held in memory, and let SoLoud run the fades:

```dart
final theme = await engine.loadStreamedClip('assets/theme.ogg');
final music = engine.playMusic(theme, fadeIn: const Duration(seconds: 2));

music.fadeOut(const Duration(seconds: 2)); // then stops by itself
engine.findBus('sfx')?.pause(); // a pause menu
```

`stop()` and `pause()` cut a sound where it is, which is often heard as a click. A short `fadeOut` removes it: 10 to 20 ms are enough, and too short to be heard as a fade. With the ring the voice is then silent about 70 to 100 ms after the call (see Low latency), so keep `stop()` for a sound that must end at once.

```dart
const fade = Duration(milliseconds: 20);
voice.fadeOut(fade); // instead of stop()
voice.fadeOut(fade, thenPause: true); // instead of pause()
```

`ClipAudioSource(fadeIn: fade, fadeOut: fade)` does the same for every `play()`, `pause()` and `stop()` of a source.

A `fadeOut` called in the same frame as the start cuts the sound at once. To shape a one-shot from its first sample, start it and call `fadeVolume(0, duration)`.

A streamed clip plays from a temporary copy of the asset, which a mobile OS may purge between the load and a later play. On the web, where there is no disk, it keeps its compressed bytes in memory and each voice decodes them while it plays.

## Effects and timing

Effects go on a bus and process everything routed through it. Their parameters fade inside SoLoud.

```dart
final sfx = engine.createBus('sfx');
final lowPass = LowPassEffect(cutoff: 600);
sfx.addEffect(lowPass); // under water
lowPass.cutoff.fade(8000, const Duration(seconds: 1)); // surfacing
```

A bus takes one effect of each kind, and a low-pass and a high-pass count as one kind. An effect added or removed while the bus plays fades in or out over 20 ms, so it does not click. A `LimiterEffect` added last to `engine.masterBus` turns many sounds at once down instead of letting them clip. The other SoLoud filters are in `SoloudAudioBus.bus.filters`.

The effects process the sound in the order of `bus.effects`. `addEffect(effect, index: 0)` puts one first, and `moveEffect` moves one, with its parameter values and its running fades. A limiter stays last when an equalizer goes in front of it:

```dart
engine.masterBus
  ..addEffect(LimiterEffect())
  ..addEffect(EqEffect(low: 6), index: 0); // before the limiter
```

## Visuals that follow the sound

An analyzer reads what leaves a bus, once per frame: its waveform, its spectrum, its peak and its RMS level. It is taken after the bus's effects and volume, in time with what is heard, and a new window comes every device period, so every frame at 60 FPS reads new data.

```dart
final analyzer = engine.masterBus.createAnalyzer(
  windowSize: 1024,
  release: const Duration(milliseconds: 150), // jumps with a beat, sinks back
);
final levels = Float32List(3);

// In update():
analyzer.bands(levels, minHz: 31.25, maxHz: 16000); // bass, mids, treble
light.intensity = 1 + 4 * levels[0];
meter.scale = Vector3(analyzer.rms, 1, 1); // how loud the bus is

analyzer.dispose(); // when nothing shows it any more
```

With an `attack` and a `release` an analyzer smooths its spectrum, its peak and its RMS level over time, with no code per frame. The analyzers smooth their own data, so the engine turns flutter_soloud's FFT smoothing off for a bus while it has an analyzer (`Bus.setFftSmoothing(0)`), and puts back what the app had given that bus after. The shared smoothing (`SoLoud.setFftSmoothing`) and the app's other visualizations are left alone.

The analyzers of one bus share its analysis; while one runs, another with a different window size throws. The analysis uses the bus's flutter_soloud visualization, so leave `SoloudAudioBus.bus.setVisualizationEnabled` alone while it runs.

`engine.clock` is SoLoud's audio clock. A one-shot with `at:` starts at that time on it, to the sample, so sounds asked for in the same frame keep their spacing:

```dart
final first = engine.clock + const Duration(milliseconds: 100);
for (var i = 0; i < notes.length; i++) {
  engine.playOneShot(notes[i], at: first + beat * i);
}
```

## Codec libraries

The build hook downloads prebuilt Ogg, Vorbis, Opus, and FLAC libraries for the target on first build, so an app's first build needs network access. Offline builds and targets without prebuilts pick one of these under `hooks.user_defines.flutter_soloud` in the app's `pubspec.yaml` (the app's, not this package's).

```yaml
hooks:
  user_defines:
    flutter_soloud:
      linux_use_system_libs: true   # link the distro's packages
      # linux_force_build_libs: true  # or compile them from source
      # no_xiph_libs: true            # or build without them; Ogg, Opus, and FLAC loads throw
```

`macos_` and `windows_` variants of the first two exist as well. Prebuilts cover Linux x64 and arm64, macOS, Windows x64, Android, and iOS.

## Web

Add the SoLoud loader to `web/index.html`.

```html
<script src="assets/packages/flutter_soloud/web/init_soloud.js" defer></script>
```
