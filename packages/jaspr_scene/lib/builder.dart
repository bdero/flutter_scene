/// The `build_runner` builders that make a site's engine assets. `jaspr
/// serve` and `jaspr build` run them, and an app never imports this.
library;

import 'package:build/build.dart';

import 'src/builder/scene_assets_builder.dart';

/// Builds the engine's shaders and the site's models, materials and
/// textures into one archive.
Builder buildSceneAssets(BuilderOptions options) =>
    SceneAssetsBuilder.fromOptions(options);

/// Unpacks that archive into the files the browser fetches.
PostProcessBuilder unpackSceneAssets(BuilderOptions options) =>
    const SceneAssetsUnpacker();
