/// Turning a shader bundle's Vulkan SPIR-V into the WGSL sidecar the WebGPU
/// backend loads, with any translator. Runs in a build and in a page.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_core/src/gpu/shared/wgsl_bindings.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

import 'shader_text.dart';
import 'spirv_constant_arrays.dart';
import 'spirv_storage_access.dart';

/// The sidecar format revision, bumped when its shape changes.
const int kWgslSidecarFormat = 2;

/// Names the SPIR-V preprocessing ahead of the translator, recorded beside
/// its revision. Bump it when the preprocessing changes what Tint sees.
const String kSpirvPreprocessing =
    'hoist-constant-arrays-1, drop-non-readable-1';

/// One shader to translate.
typedef WgslTranslationJob = ({
  String name,
  Uint8List spirv,
  Map<int, int> samplerBindings,
});

/// Translates SPIR-V to WGSL in a batch, one call per bundle.
abstract interface class WgslBatchTranslator {
  /// The translator build, recorded in the sidecar.
  String get revision;

  /// Returns WGSL keyed by job name. Throws [WgslSidecarException] naming
  /// every shader that failed.
  Future<Map<String, String>> translateAll(List<WgslTranslationJob> jobs);
}

/// A shader that could not be translated or whose bindings disagree with the
/// prediction.
final class WgslSidecarException implements Exception {
  WgslSidecarException(this.message);
  final String message;

  @override
  String toString() => 'WgslSidecarException: $message';
}

/// The bundle reflection a Vulkan entry carries, as the binding predictor
/// reads it.
List<WgslReflectedResource> reflectedResources(fb.BackendShader shader) => [
  for (final u in shader.uniformStructs ?? const <fb.ShaderUniformStruct>[])
    (
      name: u.name ?? '',
      binding: u.binding,
      kind: WgslResourceKind.uniformBuffer,
    ),
  for (final t in shader.uniformTextures ?? const <fb.ShaderUniformTexture>[])
    (
      name: t.name ?? '',
      binding: t.binding,
      kind: WgslResourceKind.combinedTextureSampler,
    ),
  for (final b in shader.storageBuffers ?? const <fb.ShaderStorageBuffer>[])
    (
      name: b.name ?? '',
      binding: b.binding,
      kind: WgslResourceKind.storageBuffer,
    ),
];

/// Translates every Vulkan entry in [untrimmedBundle] and returns the sidecar
/// JSON, recording [shippedBundleHash] so the runtime can tell a sidecar from
/// a different build of the bundle it sits next to.
Future<String> buildWgslSidecar(
  Uint8List untrimmedBundle,
  WgslBatchTranslator translator, {
  required String shippedBundleHash,
}) async {
  final bundle = fb.ShaderBundle(untrimmedBundle);
  final jobs = <WgslTranslationJob>[];
  final maps = <String, WgslBindingMap>{};
  final stages = <String, String>{};
  final reflections = <String, fb.BackendShader>{};
  for (final shader in bundle.shaders ?? const <fb.Shader>[]) {
    final name = shader.name;
    final vulkan = shader.vulkan;
    if (name == null || vulkan == null) continue;
    final words = vulkan.shader;
    if (words == null || words.isEmpty) continue;
    final resources = reflectedResources(vulkan);
    final map = WgslBindingMap.mapped(resources);
    maps[name] = map;
    reflections[name] = vulkan;
    stages[name] = switch (vulkan.stage) {
      fb.ShaderStage.kVertex => 'vertex',
      fb.ShaderStage.kFragment => 'fragment',
      _ => 'compute',
    };
    jobs.add((
      name: name,
      spirv: hoistConstantArrays(dropNonReadable(Uint8List.fromList(words))),
      samplerBindings: map.samplerMappings,
    ));
  }
  if (jobs.isEmpty) {
    throw WgslSidecarException(
      'the bundle has no Vulkan SPIR-V to translate; it was trimmed first',
    );
  }

  final wgsl = await translator.translateAll(jobs);
  final failures = <String>[];
  final shaders = <String, Object?>{};
  for (final job in jobs) {
    final source = wgsl[job.name];
    if (source == null) {
      failures.add('${job.name}: no output');
      continue;
    }
    final map = maps[job.name]!;
    try {
      map.verifyAgainstWgsl(source, shaderName: job.name);
    } on WgslBindingMismatch catch (e) {
      failures.add('${job.name}: ${e.message}');
      continue;
    }
    final stage = stages[job.name]!;
    final entryPoint = wgslEntryPoint(source, stage);
    if (entryPoint == null) {
      failures.add('${job.name}: no @$stage entry point in the WGSL');
      continue;
    }
    shaders[job.name] = _sidecarEntry(
      stage: stage,
      entryPoint: entryPoint,
      // Only the web reads a sidecar, and fetches it.
      wgsl: stripShaderText(source),
      map: map,
      reflection: reflections[job.name]!,
    );
  }
  if (failures.isNotEmpty) {
    throw WgslSidecarException(failures.join('\n'));
  }
  return jsonEncode({
    'format': kWgslSidecarFormat,
    'translator': '${translator.revision}, $kSpirvPreprocessing',
    'bundle': shippedBundleHash,
    'shaders': shaders,
  });
}

/// The name of [wgsl]'s `@[stage]` entry point. Tint keeps the SPIR-V entry
/// point's name (`main` for GLSL, the manifest's `entry_point` for HLSL),
/// renaming it only to dodge a WGSL reserved word, so the output is read
/// rather than assumed.
String? wgslEntryPoint(String wgsl, String stage) => RegExp(
  '@$stage\\b[^{;]*?\\bfn\\s+([A-Za-z_][A-Za-z0-9_]*)',
).firstMatch(wgsl)?.group(1);

/// One shader's sidecar entry: its WGSL plus the reflection the WebGPU
/// backend binds by, read from the same Vulkan entry the WGSL came from, so
/// struct offsets and bindings match the WGSL by construction.
Map<String, Object?> _sidecarEntry({
  required String stage,
  required String entryPoint,
  required String wgsl,
  required WgslBindingMap map,
  required fb.BackendShader reflection,
}) => {
  'stage': stage,
  'entryPoint': entryPoint,
  'wgsl': wgsl,
  'inputs': [
    for (final input in reflection.inputs ?? const <fb.ShaderInput>[])
      if (input.name != null)
        {
          'name': input.name,
          'location': input.location,
          'vecSize': input.vecSize,
          'offset': input.offset,
        },
  ],
  'uniforms': [
    for (final s
        in reflection.uniformStructs ?? const <fb.ShaderUniformStruct>[])
      if (s.name != null)
        {
          'name': s.name,
          'group': map[s.name!]!.group,
          'binding': map[s.name!]!.textureBinding,
          'size': s.sizeInBytes,
          'fields': [
            for (final f in s.fields ?? const <fb.ShaderUniformStructField>[])
              if (f.name != null)
                {
                  'name': f.name,
                  'offset': f.offsetInBytes,
                  'vecSize': f.vecSize,
                  'columns': f.columns,
                  'arrayElements': f.arrayElements,
                  'size': f.totalSizeInBytes,
                },
          ],
        },
  ],
  'textures': [
    for (final t
        in reflection.uniformTextures ?? const <fb.ShaderUniformTexture>[])
      if (t.name != null)
        {
          'name': t.name,
          'group': map[t.name!]!.group,
          'binding': map[t.name!]!.textureBinding,
          'sampler': map[t.name!]!.samplerBinding,
        },
  ],
  if (stage == 'compute' ||
      (reflection.storageBuffers?.isNotEmpty ?? false)) ...{
    'storageBuffers': [
      for (final b
          in reflection.storageBuffers ?? const <fb.ShaderStorageBuffer>[])
        if (b.name != null)
          {
            'name': b.name,
            'group': map[b.name!]!.group,
            'binding': map[b.name!]!.textureBinding,
            'size': b.sizeInBytes,
            'stride': b.runtimeArrayStride,
            // WGSL has no write-only storage, so only read-only is distinct.
            'access': b.access == fb.ShaderResourceAccess.kReadOnly
                ? 'read'
                : 'read_write',
          },
    ],
  },
  if (stage == 'compute') ...{
    'workgroupSize': switch (reflection.workgroupSize) {
      final size? => [size.x, size.y, size.z],
      null => [1, 1, 1],
    },
  },
};
