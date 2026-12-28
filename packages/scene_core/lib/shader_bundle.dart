/// Read the compiled shaders and their reflection data for one GPU backend.
///
/// Import this library with a prefix. A bundle's [ShaderStage] can also
/// describe compute shaders, whereas the render API names graphics stages.
library;

import 'dart:typed_data';

import 'src/generated_assets/generated_assets.dart' show ShaderBundleBackend;
import 'src/gpu/web/shader_bundle_generated.dart';

export 'src/generated_assets/generated_assets.dart' show ShaderBundleBackend;
export 'src/gpu/web/shader_bundle_generated.dart'
    show
        BackendShader,
        ShaderStage,
        ShaderInput,
        InputDataType,
        ShaderUniformStruct,
        ShaderUniformStructField,
        UniformDataType,
        ShaderUniformTexture,
        ShaderStorageBuffer,
        ShaderResourceAccess,
        WorkgroupSize;

/// Returns named entries with a variant for [backend], keyed by shader name.
///
/// A bundle can contain multiple targets. Missing variants and unnamed
/// entries are skipped. The returned views retain [data] for lazy reading.
Map<String, BackendShader> readShaderBundle(
  ByteData data, {
  required ShaderBundleBackend backend,
}) {
  final bundle = ShaderBundle(Uint8List.sublistView(data));
  final entries = <String, BackendShader>{};
  for (final shader in bundle.shaders ?? const <Shader>[]) {
    final name = shader.name;
    if (name == null) continue;
    final variant = switch (backend) {
      .metalIos => shader.metalIos,
      .metalDesktop => shader.metalDesktop,
      .openglEs => shader.openglEs,
      .vulkan => shader.vulkan,
    };
    if (variant != null) entries[name] = variant;
  }
  return entries;
}
