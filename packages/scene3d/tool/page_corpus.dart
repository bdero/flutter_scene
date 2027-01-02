// Compiles every `.fmat` in the repository with the native compilers and
// writes what a page has to compile the same sources to.
//
//   dart run packages/scene3d/tool/page_corpus.dart --out=corpus.json
//       [--scenec=<path>] [--tint=<path>] [--all] [--only=<text>]
//
// Each material is taken as written and with a depth pass feature forced on,
// as test/fmat_corpus_test.dart does, and goes through the code the page
// runs, with a process in place of a worker. --all compiles the build's whole
// set of variants in place of the ones a page draws with, and names them in
// the file, which takes a page several minutes.
//
// examples/web_standalone/web/corpus.dart reads the file, and
// tools/standalone_web/fmat_corpus.mjs runs the two. Run it from the
// repository root.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:scene3d/src/fmat/build_materials.dart'
    show emitFragmentShaderVariants;
import 'package:scene3d/src/fmat/fmat.dart';
import 'package:scene3d/src/fmat/fmat_bundle_build.dart';
import 'package:scene3d/src/generated_assets/scenec_binary.dart';
import 'package:scene3d/src/generated_assets/tint_binary.dart';
import 'package:scene3d/src/generated_assets/wgsl_sidecar.dart';
import 'package:scene_core/src/gpu/shared/compiled_shaders.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

Future<void> main(List<String> arguments) async {
  String? option(String name) => arguments
      .where((a) => a.startsWith('--$name='))
      .map((a) => a.substring(name.length + 3))
      .firstOrNull;
  final out = option('out');
  if (out == null) {
    stderr.writeln('page_corpus.dart: pass --out=<file>.');
    exit(2);
  }
  final all = arguments.contains('--all');
  final only = option('only');
  final cache = Directory.current.uri.resolve('.dart_tool/page_corpus/');
  selectScenec(binary: option('scenec'));
  final scenec = await resolveScenecBinary(cache.resolve('scenec/'));
  final tint =
      option('tint') ?? await resolvePinnedTintBinary(cache.resolve('tint/'));
  final translator = TintProcessTranslator(tint, 'tint');
  final shaders = Directory.current.uri.resolve('packages/scene3d/shaders/');
  final work = Directory.systemTemp.createTempSync('page_corpus');

  Future<Map<String, Object?>> build(
    String label,
    String source,
    int index,
  ) async {
    final compiled = compileFmat(source, fileName: label);
    final entries = all
        ? _buildEntries(compiled)
        : fmatRuntimeEntries(compiled);
    final dir = Directory('${work.path}/$index')..createSync();
    Uint8List? bundle;
    final Map<String, Object?> outcome;
    try {
      final built = await buildFmatBundle(
        compiled,
        entries,
        warn: (_) {},
        compile: (entries) => _compile(scenec, shaders, dir, entries),
        translate: (bytes) async {
          bundle = bytes;
          try {
            return utf8.encode(
              await buildWgslSidecar(
                bytes,
                translator,
                shippedBundleHash: 'corpus',
              ),
            );
          } on WgslSidecarException catch (error) {
            throw FmatCompileException(error.message);
          }
        },
      );
      outcome = {
        'bundle': '${sha256.convert(bundle!)}',
        'wgsl': wgslDigest(built.bytes),
        'sidecar':
            '${sha256.convert(utf8.encode(jsonEncode(_asOnTheWeb(built.sidecar))))}',
        'entries': fb.ShaderBundle(bundle!).shaders!.length,
      };
    } on FmatCompileException {
      return {'label': label, 'source': source, 'fails': true};
    }
    return {
      'label': label,
      'source': source,
      if (all)
        'shaders': {
          for (final MapEntry(:key, :value) in entries.entries)
            key: [value.isVertex, value.glsl],
        },
      ...outcome,
    };
  }

  try {
    final sources = _corpus(Directory.current.uri);
    final jobs = <(String, String)>[];
    for (final MapEntry(key: path, value: source) in sources.entries) {
      if (only != null && !path.contains(only)) continue;
      jobs.add((path, source));
      final forced = _withDepthFeature(source, compileFmat(source).material);
      if (forced == null) continue;
      try {
        compileFmat(forced);
        jobs.add(('$path (depth passes forced)', forced));
      } on FmatException {
        // The flag is not valid for this material.
      }
    }
    final results = List<Map<String, Object?>?>.filled(jobs.length, null);
    var next = 0;
    Future<void> worker() async {
      while (next < jobs.length) {
        final i = next++;
        results[i] = await build(jobs[i].$1, jobs[i].$2, i);
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    File(out).writeAsStringSync(jsonEncode(results));
    stdout.writeln(
      'Wrote ${results.length} materials, '
      '${results.fold<int>(0, (n, r) => n + (r!['entries'] as int? ?? 0))} '
      'shaders, to $out.',
    );
  } finally {
    work.deleteSync(recursive: true);
  }
}

// A double with no fraction prints as an integer in a page.
Object? _asOnTheWeb(Object? json) => switch (json) {
  final Map map => {
    for (final MapEntry(:key, :value) in map.entries) key: _asOnTheWeb(value),
  },
  final List list => [for (final value in list) _asOnTheWeb(value)],
  final double value when value == value.truncateToDouble() => value.toInt(),
  _ => json,
};

/// A digest of the shaders in the [sidecar], leaving out which translator
/// wrote it.
String wgslDigest(List<int> sidecar) =>
    '${sha256.convert(utf8.encode(jsonEncode((jsonDecode(utf8.decode(sidecar)) as Map)['shaders'])))}';

Map<String, FmatShaderSource> _buildEntries(FmatCompilation compiled) {
  final lit = compiled.material.shadingModel != FmatShadingModel.unlit;
  return {
    for (final MapEntry(:key, :value) in emitFragmentShaderVariants(
      compiled,
      generateShadowVariant: lit,
      generateLightmapVariant: lit,
    ).entries)
      key: (isVertex: false, glsl: value),
    for (final MapEntry(:key, :value) in compiled.vertexGlsl.entries)
      key: (isVertex: true, glsl: value),
  };
}

// What compilePageShaders does, with the native compiler.
Future<FmatBundleAttempt> _compile(
  String scenec,
  Uri shaders,
  Directory dir,
  Map<String, FmatShaderSource> entries,
) async {
  final listing = StringBuffer();
  for (final MapEntry(key: name, :value) in entries.entries) {
    final file = '$name.${value.isVertex ? 'vert' : 'frag'}';
    File('${dir.path}/$file').writeAsStringSync(value.glsl);
    listing.writeln('$name\t${value.isVertex ? 'vertex' : 'fragment'}\t$file');
  }
  File('${dir.path}/entries').writeAsStringSync('$listing');
  final result = await Process.run(scenec, [
    '--out=out.scnc',
    '--entries=entries',
    '--targets=gles,vulkan',
    '--gles-version=300',
    '--include=${shaders.toFilePath()}',
    '--jobs=4',
  ], workingDirectory: dir.path);
  if (result.exitCode != 0) return (bundle: null, log: '${result.stderr}');
  return (
    bundle:
        CompiledShaders.parse(
          File('${dir.path}/out.scnc').readAsBytesSync(),
        ).toShaderBundle(
          bundleFormatVersion: fb.ShaderBundleFormatVersion.kVersion.value,
        ),
    log: '',
  );
}

// TODO(page-corpus): share these two with test/fmat_corpus_test.dart, which
// has its own copies.
Map<String, String> _corpus(Uri repo) {
  final found = <String, String>{};
  for (final root in [
    'examples',
    'apps',
    'packages/scene3d/assets',
    'packages/flutter_scene/test/fmat_corpus',
  ]) {
    final dir = Directory.fromUri(repo.resolve('$root/'));
    if (!dir.existsSync()) continue;
    for (final file
        in dir
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()) {
      final path = file.path.substring(repo.toFilePath().length);
      if (!path.endsWith('.fmat') ||
          path.contains('/build/') ||
          path.contains('/.dart_tool/')) {
        continue;
      }
      found[path] = file.readAsStringSync();
    }
  }
  return Map.fromEntries(
    found.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
  );
}

String? _withDepthFeature(String source, FmatDocument material) {
  if (material.domain == FmatDomain.sky) return null;
  if (material.alphaToCoverage || material.effectsDepth) return null;
  final flag = material.blending == FmatBlending.opaque
      ? 'alpha_to_coverage: true,'
      : 'effects_depth: true,';
  final match = RegExp(r'material\s*\{').firstMatch(source);
  if (match == null) return null;
  return source.replaceRange(match.end, match.end, '\n  $flag');
}
