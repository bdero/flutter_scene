## 0.2.0

* Convert vectors into FMOD's left-handed space and take event forward from local `-Z`, for the right-handed engine world.
* Requires flutter_scene 0.25.0, whose right-handed world this conversion assumes.

## 0.1.3

* Widen the `flutter_scene` constraint to `^0.24.0`.
* Require `fmod` 0.1.1, which allows `code_assets` 2.x.

## 0.1.2

* Widen the `flutter_scene` constraint to `^0.23.0`. No API changes.

## 0.1.1

* Add `registerFmodAudioBackend()`, so documents naming `fmod` as their audio engine realize an `FmodAudioEngine`.
* Ship a `flutter_scene_components.json` manifest for the `fmodEvent` component, kept in sync by a test.
* Fix codec round-trip losses and registry lifecycle holes in `FmodEventCodec`.
* Require `flutter_scene` `^0.22.0`.

## 0.1.0

* Initial release. Implements the flutter_scene audio contract over FMOD Core, plus FMOD Studio banks, events, and buses, against a user-supplied FMOD Engine SDK.
