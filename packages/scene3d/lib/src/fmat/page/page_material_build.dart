/// The compile behind `PageMaterialCompiler`, a library of its own so a page
/// fetches the material parser and the emitter the first time it compiles.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:scene3d/src/fmat/fmat.dart';
import 'package:scene3d/src/fmat/fmat_bundle_build.dart';
import 'package:scene3d/src/fmat/page/shader_tools.dart';
import 'package:scene3d/src/generated_assets/wgsl_translation.dart';
import 'package:scene_core/src/base/foundation.dart' show debugPrint;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/shared/compiled_shaders.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;
import 'package:web/web.dart' as web;

/// A material ready for `FmatBytesLibrary`.
typedef PageMaterialBuild = ({
  /// The material's name, which is its entry in the bundle.
  String name,

  /// Whether it is a sky.
  bool isSky,

  /// What the page's GPU backend loads, a shader bundle or a WGSL sidecar.
  Uint8List bytes,
  Map<String, Object?> sidecar,
});

// Bump when the shaders or the metadata a source compiles to change.
const int _cacheFormat = 1;
const String _cacheName = 'scene-materials';

/// Compiles the `.fmat` [source] with [tools] for the page's GPU backend, or
/// reads what an earlier visit compiled. Throws a [FmatException] for an
/// error in the source and a [FmatCompileException] for one in its GLSL.
Future<PageMaterialBuild> buildPageMaterial(
  String source,
  ShaderTools tools, {
  String? fileName,
  bool useCache = true,
}) async {
  // Before the cache, so an error is reported the same way with one.
  final compiled = compileFmat(source, fileName: fileName);
  final wgsl = gpu.gpuBackendName == 'webgpu';
  PageMaterialBuild result(Uint8List bytes, Map<String, Object?> sidecar) => (
    name: compiled.material.name,
    isSky: compiled.material.domain == FmatDomain.sky,
    bytes: bytes,
    sidecar: sidecar,
  );

  final key = sha256.convert(
    utf8.encode('$_cacheFormat ${await tools.identity} wgsl=$wgsl\n$source'),
  );
  final cache = useCache ? await _openCache() : null;
  final kept = await cache?.read('$key');
  if (kept != null) return result(kept.bytes, kept.sidecar);

  final built = await buildFmatBundle(
    compiled,
    fmatRuntimeEntries(compiled),
    warn: debugPrint,
    compile: (entries) => compilePageShaders(entries, tools),
    translate: wgsl ? (bundle) => translatePageBundle(bundle, tools) : null,
  );
  await cache?.write('$key', built);
  return result(built.bytes, built.sidecar);
}

/// Compiles [entries] into a shader bundle with the compiler in [tools].
///
/// Both targets are compiled whatever the page draws with, since the lint
/// reads both, and a material that passes here then passes in a build.
Future<FmatBundleAttempt> compilePageShaders(
  Map<String, FmatShaderSource> entries,
  ShaderTools tools,
) async {
  // A job for each shader, so they spread over the workers.
  final jobs = await Future.wait([
    for (final MapEntry(key: name, :value) in entries.entries)
      tools.run(
        'scenec',
        files: {
          '/job/$name.${value.isVertex ? 'vert' : 'frag'}': value.glsl,
          '/job/$name.entries':
              '$name\t${value.isVertex ? 'vertex' : 'fragment'}\t'
              '/job/$name.${value.isVertex ? 'vert' : 'frag'}\n',
        },
        args: [
          '--out=/job/$name.scnc',
          '--entries=/job/$name.entries',
          '--targets=gles,vulkan',
          // The engine's own shaders are GLSL ES 3.00.
          '--gles-version=300',
          '--include=/include',
        ],
        outputs: ['/job/$name.scnc'],
      ),
  ]);
  final log = [
    for (final job in jobs)
      if (job.code != 0) job.log,
  ].join('\n');
  if (log.isNotEmpty) return (bundle: null, log: log);
  return (
    bundle:
        CompiledShaders.merge([
          for (final job in jobs)
            CompiledShaders.parse(job.outputs.values.single),
        ]).toShaderBundle(
          bundleFormatVersion: fb.ShaderBundleFormatVersion.kVersion.value,
        ),
    log: '',
  );
}

/// The WGSL sidecar of [bundle], as UTF-8, made by the translator in [tools].
Future<Uint8List> translatePageBundle(
  Uint8List bundle,
  ShaderTools tools,
) async {
  try {
    return utf8.encode(
      await buildWgslSidecar(
        bundle,
        _PageTranslator(tools),
        shippedBundleHash: 'page',
      ),
    );
  } on WgslSidecarException catch (error) {
    throw FmatCompileException(error.message);
  }
}

final class _PageTranslator implements WgslBatchTranslator {
  _PageTranslator(this._tools);

  final ShaderTools _tools;

  @override
  String get revision => 'flutter_scene_tint in the page';

  @override
  Future<Map<String, String>> translateAll(
    List<WgslTranslationJob> jobs,
  ) async {
    final results = await Future.wait([
      for (final job in jobs)
        _tools.run(
          'flutter_scene_tint',
          files: {
            '/job/${job.name}.spv': job.spirv,
            '/job/${job.name}.tsv':
                '/job/${job.name}.spv\t/job/${job.name}.wgsl\t'
                '${[for (final MapEntry(:key, :value) in job.samplerBindings.entries) '0,$key,0,$value'].join(';')}\n',
          },
          args: ['translate', '/job/${job.name}.tsv'],
          outputs: ['/job/${job.name}.wgsl'],
        ),
    ]);
    final failures = [
      for (final (i, result) in results.indexed)
        if (result.code != 0) '${jobs[i].name}: ${result.log}',
    ];
    if (failures.isNotEmpty) throw WgslSidecarException(failures.join('\n'));
    return {
      for (final (i, result) in results.indexed)
        jobs[i].name: utf8.decode(result.outputs.values.single),
    };
  }
}

Future<_MaterialCache?> _openCache() async {
  try {
    // Missing outside a secure context, and refused in some private windows.
    return _MaterialCache(await web.window.caches.open(_cacheName).toDart);
  } catch (_) {
    return null;
  }
}

// Compiled materials kept between visits. One that cannot be read or written
// only costs a compile.
final class _MaterialCache {
  _MaterialCache(this._cache);

  // TODO(page-material-cache): drop what has not been read for a while.
  // Entries of an older engine stay until the browser clears the site.
  final web.Cache _cache;

  String _url(String key) => 'https://materials.invalid/$key';

  Future<FmatBundle?> read(String key) async {
    try {
      final response = await _cache.match(_url(key).toJS).toDart;
      if (response == null) return null;
      final sidecar = jsonDecode(response.headers.get('x-sidecar')!) as Map;
      return (
        bytes: (await response.arrayBuffer().toDart).toDart.asUint8List(),
        sidecar: sidecar.cast<String, Object?>(),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String key, FmatBundle built) async {
    try {
      // A header holds only Latin text, so the JSON is escaped to ASCII.
      final sidecar = jsonEncode(built.sidecar).replaceAllMapped(
        RegExp(r'[^\x20-\x7E]'),
        (match) =>
            '\\u${match[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
      );
      await _cache
          .put(
            _url(key).toJS,
            web.Response(
              built.bytes.toJS,
              web.ResponseInit(
                headers: {'x-sidecar': sidecar}.jsify()! as JSObject,
              ),
            ),
          )
          .toDart;
    } catch (_) {
      // Out of space, say.
    }
  }
}
