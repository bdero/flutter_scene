/// The part of `build_hooks.dart` this package provides.
library;

export 'src/generated_assets/build_engine_assets.dart'
    if (dart.library.js_interop) 'src/generated_assets/build_engine_assets_unsupported.dart'
    show buildEngineAssets;
export 'src/importer/build_hooks.dart'
    if (dart.library.js_interop) 'src/importer/build_hooks_unsupported.dart'
    show SceneAssetMode, buildScenes;
export 'src/fmat/build_materials.dart'
    if (dart.library.js_interop) 'src/fmat/build_materials_unsupported.dart'
    show MaterialAssetMode, buildMaterials;
export 'src/fmat/target_shader_bundle.dart'
    if (dart.library.js_interop) 'src/fmat/target_shader_bundle_unsupported.dart'
    show TargetShaderBundleAssetMode, buildTargetShaderBundleJson;
export 'src/texture/build_textures.dart'
    if (dart.library.js_interop) 'src/texture/build_textures_unsupported.dart'
    show TextureAssetMode, TextureEncoding, buildTextures;
// The per-texture downsample rule accepted by [buildTextures]. Also exported
// by `package:flutter_scene/scene.dart`; re-exported here because hook code
// runs on the plain Dart VM and cannot import the Flutter library.
export 'src/texture/mipmap.dart' show TextureContent;
