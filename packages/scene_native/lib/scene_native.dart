/// The Scene engine on native platforms without Flutter.
///
/// Call [installNativeHost] before the engine loads an asset or draws, then
/// use the engine as usual through `package:scene3d/scene.dart`.
library;

export 'src/host.dart' show FileAssetSource, NativeSceneHost, installNativeHost;
export 'src/native_image.dart' show NativeImage;
export 'src/png.dart' show encodePng;
