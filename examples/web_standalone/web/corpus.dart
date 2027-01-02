import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:crypto/crypto.dart';
import 'package:scene3d/browser.dart';
import 'package:scene3d/gpu.dart' as gpu;
import 'package:scene3d/scene.dart';
// The page checks the pieces behind PageMaterialCompiler.
// ignore_for_file: implementation_imports
import 'package:scene3d/src/fmat/fmat.dart';
import 'package:scene3d/src/fmat/fmat_bundle_build.dart';
import 'package:scene3d/src/fmat/fmat_bytes_library.dart';
import 'package:scene3d/src/fmat/page/page_material_build.dart';
import 'package:scene3d/src/fmat/page/shader_tools.dart';
import 'package:web/web.dart' as web;

/// Compiles the materials in `corpus.json` in the page and compares each with
/// what the native compilers made of it (packages/scene3d/tool/
/// page_corpus.dart). tools/standalone_web/fmat_corpus.mjs runs it.
Future<void> main() async {
  final root = web.document.documentElement!;
  final status = web.document.querySelector('#status')!;
  try {
    installBrowserHost();
    await Scene.preload(effects: false, shaderVariants: false);
    final tools = ShaderTools(Uri.base.resolve('shader_tools/'));
    final response = await web.window.fetch('corpus.json'.toJS).toDart;
    final corpus = (jsonDecode((await response.text().toDart).toDart) as List)
        .cast<Map<String, Object?>>();
    final problems = <String>[];
    final times = <Map<String, Object?>>[];
    var done = 0;
    var next = 0;
    Future<void> worker() async {
      while (next < corpus.length) {
        final material = corpus[next++];
        final watch = Stopwatch()..start();
        final problem = await _check(material, tools);
        times.add({
          'label': material['label'],
          'entries': material['entries'],
          'ms': watch.elapsedMilliseconds,
        });
        if (problem != null) problems.add('${material['label']}: $problem');
        status.textContent = '${++done} of ${corpus.length}';
      }
    }

    // Two at once, so the workers are busy while one material is linted.
    await Future.wait([worker(), worker()]);
    globalContext['__corpus'] = {
      'materials': corpus.length,
      'entries': [
        for (final material in corpus) material['entries'] as int? ?? 0,
      ].fold<int>(0, (a, b) => a + b),
      'problems': problems,
      'times': times,
    }.jsify();
    root.setAttribute('data-scene', 'ready');
  } catch (error, stack) {
    status.textContent = 'failed: $error\n$stack';
    root.setAttribute('data-scene', 'failed');
    rethrow;
  }
}

Future<String?> _check(Map<String, Object?> expected, ShaderTools tools) async {
  final compiled = compileFmat(
    expected['source']! as String,
    fileName: expected['label']! as String,
  );
  final shaders = expected['shaders'] as Map<String, Object?>?;
  final entries = shaders == null
      ? fmatRuntimeEntries(compiled)
      : <String, FmatShaderSource>{
          for (final MapEntry(:key, :value) in shaders.entries)
            if (value case [final bool isVertex, final String glsl])
              key: (isVertex: isVertex, glsl: glsl),
        };
  Uint8List? bundle;
  final FmatBundle built;
  try {
    built = await buildFmatBundle(
      compiled,
      entries,
      warn: (_) {},
      compile: (entries) => compilePageShaders(entries, tools),
      translate: (bytes) {
        bundle = bytes;
        return translatePageBundle(bytes, tools);
      },
    );
  } on FmatCompileException catch (error) {
    return expected['fails'] == true ? null : 'does not compile. $error';
  }
  if (expected['fails'] == true) return 'compiles, and natively does not';
  final wgsl = sha256.convert(
    utf8.encode(
      jsonEncode((jsonDecode(utf8.decode(built.bytes)) as Map)['shaders']),
    ),
  );
  final differences = [
    if ('${sha256.convert(bundle!)}' != expected['bundle']) 'bundle',
    if ('$wgsl' != expected['wgsl']) 'WGSL',
    if ('${sha256.convert(utf8.encode(jsonEncode(built.sidecar)))}' !=
        expected['sidecar'])
      'metadata',
  ];
  if (differences.isNotEmpty) return 'differs in ${differences.join(', ')}';
  // The browser takes it too.
  final bytes = gpu.gpuBackendName == 'webgpu' ? built.bytes : bundle!;
  if (compiled.material.domain == FmatDomain.canvas) return null;
  try {
    final library = await FmatBytesLibrary.load(
      ByteData.sublistView(bytes),
      built.sidecar,
    );
    final name = compiled.material.name;
    if (compiled.material.domain == FmatDomain.sky) {
      library.createSky(name);
    } else {
      library.createMaterial(name);
    }
  } catch (error) {
    return 'does not load. $error';
  }
  return null;
}
