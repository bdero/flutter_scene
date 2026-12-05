## 0.3.0

* Pass vectors to SoLoud unconverted, since the engine world is now right-handed like SoLoud. Stereo panning was mirrored otherwise.
* Requires flutter_scene 0.25.0, whose right-handed world this conversion assumes.
* Requires flutter_soloud 5.5.1. It fixes doubled distance attenuation and the inverted Doppler shift, so existing scenes sound different (5.4.1). It exports the filter types the bus effects are built on, and keeps the spacing of sounds started in a row with the render-ahead ring (5.4.3). It activates and moves a filter at a position in its stack, and analyzes a bus after its filters and in time with the playhead (5.5.0). On the web it decodes a streamed clip while it plays instead of holding it decoded in memory, and seeking a streamed MP3 no longer decodes the file from its start (5.5.1).
* Positional one-shots get their distance attenuation from the first sample instead of none.
* Clips loaded for the same asset share one decoded sound.
* A new sound starts about one device period after it plays instead of at the next mix buffer: the engine runs SoLoud with its render-ahead ring, sized from `bufferSize`. The master bus starts with the engine, so the first sound gets the ring too. `renderAheadFrames` and `devicePeriodFrames` set other sizes, `renderAheadFrames: 0` turns the ring off, and `lowLatency` picks the device's performance profile (all also `.fscene` config keys).
* `AudioEngine.playRepeating` repeats a clip at an exact period as one voice that SoLoud repeats by itself, and `AudioVoice.stopRepeating` lets its last passes ring out. `AudioEngine.hasAudioClock` is true.
* Every bus, the master included, is a native SoLoud bus, so a volume change is one call and a playing voice can move between buses.
* 3D state is applied once per frame instead of once per setter call.
* Inaudible positional one-shots are stopped to free their slot, and non-positional voices are never stolen.
* `SoloudAudioEngine.system`, `SoloudAudioVoice.handle`, and `SoloudAudioBus.bus` expose the underlying flutter_soloud objects.
* Backgrounding pauses the master bus and stops the output device, and the device otherwise stays on while the engine is mounted.
* `loadStreamedClip` plays a clip decoded while it plays, for music, ambience, and dialogue: from disk, or on the web from its compressed bytes kept in memory. `SoloudAudioEngine.loadClipFromUrl` downloads one, streamed or in memory.
* Voices support loop regions, `position`, `seek`, and `pan`.
* Fades on voices and buses run inside SoLoud with no per-frame call, and so do the oscillators `SoloudAudioVoice.oscillateVolume`, `oscillatePan`, `oscillatePitch`, and `SoloudAudioBus.oscillateVolume`.
* `AudioBus.pause` holds every voice routed through a bus in one call.
* `AudioVoice.priority` maps to SoLoud's voice protection and inaudible behavior, and `AudioEngine.soundSpeed` reaches SoLoud.
* An app sent to the background and brought straight back no longer stays silent: the stop and the start of the output device now run one after the other.
* Bus effects (`LowPassEffect`, `HighPassEffect`, `ReverbEffect`, `EchoEffect`, `LimiterEffect`, `CompressorEffect`, `EqEffect`) play as flutter_soloud filters of the bus, with parameters set and faded inside SoLoud, and swung with `SoloudAudioBus.oscillateEffectParameter`. A bus takes one effect of each kind.
* `AudioEngine.clock`, `playheadTime`, and `outputLatency` report SoLoud's engine clock, and `playOneShot(at:)`, `AudioVoice.startAt`, `stopAt`, and `fadeAt` act at a time on it, to the sample.
* Effects take a position: `addEffect(effect, index:)` and `moveEffect` put the effect's filter at that place in the bus's SoLoud filter stack, in front of the filter of the effect that follows it. Filters the app added itself through `bus.filters` keep their place. A moved filter keeps its parameter values and its running fades and oscillations.
* `AudioBus.createAnalyzer` analyzes a bus through its flutter_soloud visualization: what leaves the bus, after its effects and volume, in time with what is heard, with a new window every device period. The analyzers of a bus share one native analysis, and they read silence at once when the bus is paused.
* Analyzers smooth their own data with `AudioAnalyzer.attack` and `release`, so the engine sets flutter_soloud's FFT smoothing (`SoLoud.setFftSmoothing`) to 0 while an analyzer exists, and back to its default when the last one is disposed.

## 0.2.0

* Widen the `flutter_scene` constraint to `^0.24.0`.
* Move to `flutter_soloud` 5.1.2, which compiles the engine through a build hook and fetches prebuilt Ogg, Vorbis, Opus, and FLAC libraries for the target on first build, Linux arm64 included. Apps can instead link system packages, compile the codecs from source, or build without them through `hooks.user_defines.flutter_soloud` in their pubspec (see the README).
* The Linux bundle carries its codec libraries under their SONAMEs, so it loads on a machine without the distro codec packages.
* Web apps load `assets/packages/flutter_soloud/web/init_soloud.js` from `index.html` (renamed upstream).
* Requires Dart 3.11.
* Add `SoloudAudioEngine.bufferSize` (config key `bufferSize`) to start SoLoud with a smaller, lower-latency mix buffer.
* Fix mirrored, one-sided 3D panning when the listener pose was synced before any clip loaded and the camera then stayed still.

## 0.1.2

* Widen the `flutter_scene` constraint to `^0.23.0`. No API changes.

## 0.1.1

* Add `registerSoloudAudioBackend()`, so documents naming `soloud` as their audio engine realize a `SoloudAudioEngine`.
* Require `flutter_scene` `^0.22.0`.

## 0.1.0

* Initial release. Implements the flutter_scene audio contract (engine, voices, buses, clips) over SoLoud via flutter_soloud.
