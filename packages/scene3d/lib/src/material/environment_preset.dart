import 'package:scene3d/src/material/environment.dart';
import 'package:scene3d/src/viewer/network_fetch_stub.dart'
    if (dart.library.io) 'package:scene3d/src/viewer/network_fetch_io.dart'
    if (dart.library.js_interop) 'package:scene3d/src/viewer/network_fetch_web.dart';

/// A ready-made environment to light a scene with, downloaded when it is
/// first loaded.
///
/// ```dart
/// scene.environment = await EnvironmentPreset.gallery.load();
/// ```
///
/// Each is a soft, neutral setting of 80 to 380 KB, drawn for lighting and for
/// blurred or ground-projected backdrops, not as a detailed picture. They come
/// from [baseUrl], so an app needs network access (on macOS, the
/// `com.apple.security.network.client` entitlement).
///
/// An app that must work offline can put the file at [url] in its assets and
/// load it with [EnvironmentMap.fromKtx2Asset].
/// {@category Lighting and environment}
final class EnvironmentPreset {
  const EnvironmentPreset._(this.name);

  /// Studio softboxes around a dark sweep, for crisp highlights on products.
  static const softboxes = EnvironmentPreset._('softboxes');

  /// A white room under rows of ceiling panels, over a warm floor.
  static const gallery = EnvironmentPreset._('gallery');

  /// An even grey sky, with no direction to the light.
  static const overcast = EnvironmentPreset._('overcast');

  /// A low warm sun on a clear evening.
  static const sunset = EnvironmentPreset._('sunset');

  /// Moonlight, with a few warm windows on the horizon.
  static const night = EnvironmentPreset._('night');

  /// Every preset.
  static const List<EnvironmentPreset> values = [
    softboxes,
    gallery,
    overcast,
    sunset,
    night,
  ];

  /// Where the files are downloaded from. Point it at a copy of your own to
  /// serve them yourself.
  static String baseUrl = 'https://fscene.dev/environments/v1';

  /// The preset's name, which is its file's too.
  final String name;

  /// The address of the preset's file, a prefiltered KTX2 radiance cube.
  String get url => '$baseUrl/$name.ktx2';

  static final Map<String, WeakReference<EnvironmentMap>> _loaded = {};
  static final Map<String, Future<EnvironmentMap>> _loading = {};

  /// Downloads the environment, or returns the one already loaded.
  ///
  /// Everything that loads a preset shares one [EnvironmentMap], for as long
  /// as anything holds it. A failed download throws and is not remembered, so
  /// calling again tries again.
  Future<EnvironmentMap> load() {
    final url = this.url;
    final held = _loaded[url]?.target;
    if (held != null) return Future.value(held);
    return _loading[url] ??= _load(url).whenComplete(() {
      _loading.remove(url);
    });
  }

  static Future<EnvironmentMap> _load(String url) async {
    final bytes = await fetchModelBytes(url, null, (_, _) {});
    final environment = await EnvironmentMap.fromKtx2Bytes(bytes);
    _loaded[url] = WeakReference(environment);
    return environment;
  }

  @override
  String toString() => 'EnvironmentPreset.$name';
}
