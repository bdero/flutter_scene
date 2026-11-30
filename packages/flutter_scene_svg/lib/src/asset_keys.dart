/// The directory, under an app's package root, the build hook writes
/// compiled drawings to. List it under `flutter: assets:`.
const String kSvgOutputDirectory = 'flutter_scene_svg_generated/';

/// The asset key of the drawing the build hook compiles from the SVG at
/// [sourcePath] (relative to the app's package root), in one flat directory
/// so a single asset entry lists them all.
String compiledSvgAssetKey(String sourcePath) =>
    '$kSvgOutputDirectory${sourcePath.replaceAll('/', '__')}.vec';
