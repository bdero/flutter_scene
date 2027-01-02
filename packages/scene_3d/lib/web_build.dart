/// Builds an app's engine assets for a plain web page, outside a build hook.
///
/// `dart run scene_3d:build` covers the usual case. An app with more to
/// build (textures, its own shader bundles) calls [buildWebAssets] from a
/// script of its own.
///
/// VM only. It uses `dart:io`, and on the web every function here throws.
library;

export 'src/standalone/web_build.dart'
    if (dart.library.js_interop) 'src/standalone/web_build_unsupported.dart'
    show
        WebAssetBuild,
        buildDefaultWebAssets,
        buildWebAssets,
        webAssetListingFileName;
