/// Web/wasm stub for the standalone asset build. The real one runs on the
/// build host with `dart:io` and `package:hooks`, and routing the web/wasm
/// import here keeps both off the wasm dependency graph.
library;

/// Web/wasm placeholder for the native builder callback.
typedef WebAssetBuild = Future<void> Function(Object input, Object output);

/// The listing the native build writes at the top of its output.
const String webAssetListingFileName = 'scene_assets.json';

/// Throws on web/wasm, where no asset build can run.
Never buildWebAssets({
  Uri? appRoot,
  required Uri output,
  String? targetOS,
  bool webGpu = false,
  bool debugViews = false,
  String? tint,
  List<String> scenes = const [],
  bool fetchImpellerc = false,
  String? scenec,
  WebAssetBuild? build,
}) => throw UnsupportedError('buildWebAssets runs on the build host only.');

/// Throws on web/wasm, where no asset build can run.
Never buildDefaultWebAssets(
  Object input,
  Object output, {
  List<String> scenes = const [],
}) => throw UnsupportedError(
  'buildDefaultWebAssets runs on the build host only.',
);
