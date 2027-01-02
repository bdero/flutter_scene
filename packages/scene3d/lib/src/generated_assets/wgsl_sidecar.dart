/// Translating a shader bundle's Vulkan SPIR-V into the WGSL sidecar the
/// WebGPU web backend loads, at build time.
///
/// Opt-in through `flutter_scene_webgpu: true` under `hooks: user_defines:`,
/// declared for each package whose hook builds shaders (`flutter_scene` for the
/// engine's own, the app for its `.fmat` and `ShaderMaterial` bundles). It
/// cannot key on the target, because a web build and the data-only pass
/// `flutter run` makes for a native target give the hook identical input.
///
/// See `notes/web-backend/webgpu_backend_plan.md` §2 in the development root
/// for the design.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:hooks/hooks.dart';

import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;
import 'tint_binary.dart';
import 'wgsl_translation.dart';

export 'wgsl_translation.dart';

/// The pubspec user-define that turns WGSL translation on.
const String kWebGpuUserDefine = 'flutter_scene_webgpu';

/// Environment switch for builders driven directly, from a test or a script.
const String kWebGpuEnv = 'FLUTTER_SCENE_WEBGPU';

/// The shader bundle format that first reflects storage buffers and compute
/// workgroup sizes, which a compute shader's sidecar entry is built from.
const int kStorageReflectionBundleFormat = 3;

/// Whether [bundle] has compute shaders its format cannot describe, as every
/// compute shader in a bundle before [kStorageReflectionBundleFormat] is.
/// Reads a trimmed bundle too, since every backend's entry names its stage.
bool bundleComputeUnreflected(Uint8List bundle) {
  final parsed = fb.ShaderBundle(bundle);
  if (parsed.formatVersion >= kStorageReflectionBundleFormat) return false;
  return (parsed.shaders ?? const <fb.Shader>[]).any(
    (shader) => [
      shader.metalIos,
      shader.metalDesktop,
      shader.openglEs,
      shader.openglDesktop,
      shader.vulkan,
    ].any((backend) => backend?.stage == fb.ShaderStage.kCompute),
  );
}

/// Whether [input]'s package asked for WGSL sidecars.
bool webGpuShadersRequested(HookInput input) =>
    input.userDefines[kWebGpuUserDefine] == true ||
    Platform.environment.containsKey(kWebGpuEnv);

/// The sidecar's path next to the bundle it describes. The runtime finds it
/// the same way, from the bundle's asset key.
String wgslSidecarPathFor(String bundlePath) => '$bundlePath.wgsl.json';

/// Runs the native `flutter_scene_tint` binary over a batch.
final class TintProcessTranslator implements WgslBatchTranslator {
  TintProcessTranslator(this.binary, this.revision);

  /// Resolves the binary for [input] (override or pinned download) and reads
  /// its revision.
  static Future<TintProcessTranslator> resolve(HookInput input) async {
    final binary = await resolveTintBinary(input);
    final version = await Process.run(binary, ['--version']);
    if (version.exitCode != 0) {
      throw WgslSidecarException('$binary --version failed: ${version.stderr}');
    }
    return TintProcessTranslator(binary, (version.stdout as String).trim());
  }

  final String binary;

  @override
  final String revision;

  @override
  Future<Map<String, String>> translateAll(
    List<WgslTranslationJob> jobs,
  ) async {
    final dir = await Directory.systemTemp.createTemp('flutter_scene_tint_');
    try {
      final manifest = StringBuffer();
      final outputs = <String, File>{};
      for (var i = 0; i < jobs.length; i++) {
        final job = jobs[i];
        final spv = File('${dir.path}/$i.spv')..writeAsBytesSync(job.spirv);
        final out = File('${dir.path}/$i.wgsl');
        outputs[job.name] = out;
        final mappings = [
          for (final MapEntry(:key, :value) in job.samplerBindings.entries)
            '0,$key,0,$value',
        ].join(';');
        manifest.writeln('${spv.path}\t${out.path}\t$mappings');
      }
      final manifestFile = File('${dir.path}/manifest.tsv')
        ..writeAsStringSync(manifest.toString());
      final result = await Process.run(binary, [
        'translate',
        manifestFile.path,
      ]);
      if (result.exitCode != 0) {
        final byIndex = <String>[];
        for (final line in (result.stderr as String).split('\n')) {
          if (!line.startsWith('FAILED\t')) continue;
          final parts = line.split('\t');
          final index = int.tryParse(
            parts[1].split(Platform.pathSeparator).last.split('.').first,
          );
          final name = index == null ? parts[1] : jobs[index].name;
          byIndex.add('$name: ${parts.skip(2).join('\t')}');
        }
        throw WgslSidecarException(
          byIndex.isEmpty ? '${result.stderr}' : byIndex.join('\n'),
        );
      }
      return {
        for (final MapEntry(:key, :value) in outputs.entries)
          key: value.readAsStringSync(),
      };
    } finally {
      dir.deleteSync(recursive: true);
    }
  }
}
