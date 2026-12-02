/// The seam between the engine and the program it runs inside.
///
/// A Flutter app never needs this, since Flutter installs itself as the host.
/// Import it to run the engine somewhere else, by implementing [SceneHost]
/// and installing it before the engine loads an asset or draws.
library;

export 'src/base/assets.dart' show AssetNotFoundException, AssetSource;
export 'src/base/host.dart'
    show SceneHost, installSceneHost, isSceneHostInstalled;
