// Compiles the engine's shader manifests with scenec and with impellerc and
// compares the two, shader by shader and target by target, in the code and
// in everything a bundle says about it.
//
//   dart run packages/scene_3d/tool/scenec_compare.dart --scenec=<scenec>
//       [--impellerc=<path>] [manifest.shaderbundle.json]...
//
// With --builds=<a>,<b> it compares two finished builds of the engine's
// assets instead, such as one made with each compiler. Shader bundles are
// compared shader by shader, since the two compilers store a bundle's
// shaders in different orders and that order means nothing.
//
// Run from the repository root with the Dart SDK of a Flutter SDK, whose
// impellerc is the default. With no manifest named it compares the engine's
// own. Exits nonzero when anything differs.
//
// The two only agree byte for byte when impellerc was built from the
// library revisions in tools/scenec/build.sh.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_core/src/gpu/shared/compiled_shaders.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

Future<void> main(List<String> arguments) async {
  String? option(String name) {
    for (final argument in arguments) {
      if (argument.startsWith('--$name=')) {
        return argument.substring(name.length + 3);
      }
    }
    return null;
  }

  final builds = option('builds');
  if (builds != null) {
    final [a, b] = builds.split(',');
    exit(_compareBuilds(Directory(a), Directory(b)));
  }
  final scenec = option('scenec');
  if (scenec == null) {
    stderr.writeln('scenec_compare.dart: pass --scenec=<path to scenec>.');
    exit(2);
  }
  final impellerc = File(option('impellerc') ?? _findImpellerc().path);
  final root = Directory.current;
  final package = Directory('${root.path}/packages/scene_3d');
  final manifests = [
    for (final argument in arguments)
      if (!argument.startsWith('--')) File(argument).absolute,
  ];
  if (manifests.isEmpty) {
    manifests.addAll([
      for (final name in ['base', 'canvas', 'points', 'compute'])
        File('${package.path}/shaders/$name.shaderbundle.json'),
    ]);
  }
  final work = Directory.systemTemp.createTempSync('scenec_compare');

  var shaders = 0;
  var differences = 0;
  final times = <String, int>{'impellerc': 0, 'scenec': 0};
  try {
    for (final manifestFile in manifests) {
      final manifest =
          (jsonDecode(manifestFile.readAsStringSync()) as Map<String, Object?>)
              .cast<String, Map<String, Object?>>();
      final label = manifestFile.uri.pathSegments.last;
      final includes = [
        manifestFile.parent.path,
        '${impellerc.parent.path}/shader_lib',
      ];

      final bundleFile = File('${work.path}/$label.shaderbundle');
      var watch = Stopwatch()..start();
      var result = await Process.run(impellerc.path, [
        '--sl=${bundleFile.path}',
        '--shader-bundle=${jsonEncode(manifest)}',
        '--gles-language-version=300',
        for (final include in includes) '--include=$include',
      ], workingDirectory: package.path);
      times['impellerc'] = times['impellerc']! + watch.elapsedMilliseconds;
      if (result.exitCode != 0) {
        stderr.writeln('impellerc failed on $label.\n${result.stderr}');
        exit(1);
      }

      final entries = File('${work.path}/$label.entries')
        ..writeAsStringSync(
          [
            for (final MapEntry(:key, :value) in manifest.entries)
              '$key\t${value['type']}\t${value['file']}\n',
          ].join(),
        );
      final compiledFile = File('${work.path}/$label.scnc');
      watch = Stopwatch()..start();
      result = await Process.run(scenec, [
        '--out=${compiledFile.path}',
        '--entries=${entries.path}',
        '--targets=metal-ios,metal,gles,vulkan',
        for (final include in includes) '--include=$include',
      ], workingDirectory: package.path);
      times['scenec'] = times['scenec']! + watch.elapsedMilliseconds;
      if (result.exitCode != 0) {
        stderr.writeln('scenec failed on $label.\n${result.stderr}');
        exit(1);
      }

      final theirs = fb.ShaderBundle(bundleFile.readAsBytesSync());
      final compiled = CompiledShaders.parse(compiledFile.readAsBytesSync());
      final ours = fb.ShaderBundle(
        compiled.toShaderBundle(bundleFormatVersion: theirs.formatVersion),
      );
      final oursByName = {
        for (final shader in ours.shaders ?? const <fb.Shader>[])
          shader.name: shader,
      };
      for (final shader in theirs.shaders ?? const <fb.Shader>[]) {
        shaders++;
        final other = oursByName[shader.name];
        final found = <String>[
          if (other == null) 'missing from scenec',
          if (other != null) ...[
            ..._compare('metal ios', shader.metalIos, other.metalIos),
            ..._compare('metal', shader.metalDesktop, other.metalDesktop),
            ..._compare('gles', shader.openglEs, other.openglEs),
            ..._compare('vulkan', shader.vulkan, other.vulkan),
          ],
        ];
        if (found.isEmpty) continue;
        differences++;
        stdout.writeln('$label ${shader.name}');
        for (final difference in found.take(6)) {
          stdout.writeln('  $difference');
        }
      }
    }
  } finally {
    work.deleteSync(recursive: true);
  }
  stdout.writeln(
    '$shaders shaders, $differences differ. impellerc took '
    '${times['impellerc']! / 1000} s for five targets, scenec '
    '${times['scenec']! / 1000} s for four.',
  );
  exit(differences == 0 ? 0 : 1);
}

// A file name without the hash of what built it.
final RegExp _buildHash = RegExp(r'\.[0-9a-f]{8}\.');

int _compareBuilds(Directory a, Directory b) {
  Map<String, File> files(Directory root) => {
    for (final file in root.listSync(recursive: true).whereType<File>())
      file.path.substring(root.path.length).replaceAll(_buildHash, '.#.'): file,
  };
  final left = files(a);
  final right = files(b);
  var differences = 0;
  void report(String name, String what) {
    differences++;
    stdout.writeln('$name $what');
  }

  for (final name in {...left.keys, ...right.keys}.toList()..sort()) {
    final x = left[name];
    final y = right[name];
    if (x == null || y == null) {
      report(name, 'is in only one build');
      continue;
    }
    final bytesX = x.readAsBytesSync();
    final bytesY = y.readAsBytesSync();
    if (name.endsWith('.shaderbundle')) {
      final shadersX = {
        for (final shader in fb.ShaderBundle(bytesX).shaders!)
          shader.name: shader,
      };
      final shadersY = {
        for (final shader in fb.ShaderBundle(bytesY).shaders!)
          shader.name: shader,
      };
      for (final shader in {...shadersX.keys, ...shadersY.keys}) {
        final p = shadersX[shader];
        final q = shadersY[shader];
        final found = p == null || q == null
            ? ['is in only one build']
            : [
                ..._compare('metal ios', p.metalIos, q.metalIos),
                ..._compare('metal desktop', p.metalDesktop, q.metalDesktop),
                ..._compare('gles', p.openglEs, q.openglEs),
                ..._compare('vulkan', p.vulkan, q.vulkan),
              ];
        for (final difference in found.take(4)) {
          report(name, '$shader $difference');
        }
      }
    } else if (name.endsWith('.json')) {
      // Names inside carry the same build hash, and a WGSL sidecar names
      // the bytes of the bundle it was translated from.
      Object? neutral(List<int> bytes) {
        final json = jsonDecode(
          utf8.decode(bytes).replaceAll(_buildHash, '.#.'),
        );
        if (name.endsWith('.wgsl.json') && json is Map) json.remove('bundle');
        // A build stamp names the compiler, so two compilers never share one.
        if (name.endsWith('manifest.json') && json is Map) {
          for (final entry in (json['entries'] as List?) ?? const []) {
            if (entry is Map) entry.remove('stamp');
          }
        }
        return json;
      }

      if (_ordered(neutral(bytesX)) != _ordered(neutral(bytesY))) {
        report(name, 'differs');
      }
    } else if (!_equalBytes(bytesX, bytesY)) {
      report(name, 'differs');
    }
  }
  stdout.writeln('${left.length} files, $differences differences.');
  return differences == 0 ? 0 : 1;
}

// JSON with every object's keys in order, so two files that say the same
// thing in a different order read the same.
String _ordered(Object? json) => jsonEncode(_sortKeys(json));

Object? _sortKeys(Object? json) => switch (json) {
  final Map<String, Object?> map => {
    for (final key in map.keys.toList()..sort()) key: _sortKeys(map[key]),
  },
  final List<Object?> list => [for (final item in list) _sortKeys(item)],
  _ => json,
};

List<String> _compare(String target, fb.BackendShader? a, fb.BackendShader? b) {
  if (a == null || b == null) {
    return [if ((a == null) != (b == null)) '$target is in only one'];
  }
  final out = <String>[];
  void same(String what, Object? x, Object? y) {
    if (x != y) out.add('$target $what, impellerc $x, scenec $y');
  }

  final codeA = Uint8List.fromList(a.shader ?? const []);
  final codeB = Uint8List.fromList(b.shader ?? const []);
  if (!_equalBytes(codeA, codeB)) {
    out.add(
      '$target code differs (${codeA.length} bytes against '
      '${codeB.length})${_firstTextDifference(target, codeA, codeB)}',
    );
  }
  same('stage', a.stage, b.stage);
  same('entry point', a.entrypoint, b.entrypoint);

  final structsA = a.uniformStructs ?? const [];
  final structsB = b.uniformStructs ?? const [];
  same('block count', structsA.length, structsB.length);
  for (var i = 0; i < structsA.length && i < structsB.length; i++) {
    final x = structsA[i];
    final y = structsB[i];
    final where = 'block ${x.name}';
    same('$where name', x.name, y.name);
    same('$where index', x.extRes0, y.extRes0);
    same('$where set', x.$set, y.$set);
    same('$where binding', x.binding, y.binding);
    same('$where size', x.sizeInBytes, y.sizeInBytes);
    final fieldsA = x.fields ?? const [];
    final fieldsB = y.fields ?? const [];
    same('$where member count', fieldsA.length, fieldsB.length);
    for (var j = 0; j < fieldsA.length && j < fieldsB.length; j++) {
      final f = fieldsA[j];
      final g = fieldsB[j];
      same(
        '$where member ${f.name}',
        '${f.name} ${f.type.name} at ${f.offsetInBytes} element '
            '${f.elementSizeInBytes} total ${f.totalSizeInBytes} array '
            '${f.arrayElements} ${f.vecSize}x${f.columns}',
        '${g.name} ${g.type.name} at ${g.offsetInBytes} element '
            '${g.elementSizeInBytes} total ${g.totalSizeInBytes} array '
            '${g.arrayElements} ${g.vecSize}x${g.columns}',
      );
    }
  }

  final texturesA = a.uniformTextures ?? const [];
  final texturesB = b.uniformTextures ?? const [];
  same('texture count', texturesA.length, texturesB.length);
  for (var i = 0; i < texturesA.length && i < texturesB.length; i++) {
    final x = texturesA[i];
    final y = texturesB[i];
    same(
      'texture $i',
      '${x.name} index ${x.extRes0} set ${x.$set} binding ${x.binding}',
      '${y.name} index ${y.extRes0} set ${y.$set} binding ${y.binding}',
    );
  }

  final buffersA = a.storageBuffers ?? const [];
  final buffersB = b.storageBuffers ?? const [];
  same('storage buffer count', buffersA.length, buffersB.length);
  for (var i = 0; i < buffersA.length && i < buffersB.length; i++) {
    final x = buffersA[i];
    final y = buffersB[i];
    same(
      'storage buffer $i',
      '${x.name} index ${x.extRes0} set ${x.$set} binding ${x.binding} '
          '${x.access.name} size ${x.sizeInBytes} stride '
          '${x.runtimeArrayStride}',
      '${y.name} index ${y.extRes0} set ${y.$set} binding ${y.binding} '
          '${y.access.name} size ${y.sizeInBytes} stride '
          '${y.runtimeArrayStride}',
    );
  }
  String? workgroup(fb.BackendShader shader) => switch (shader.workgroupSize) {
    final size? => '${size.x} ${size.y} ${size.z}',
    null => null,
  };
  same('workgroup', workgroup(a), workgroup(b));

  final inputsA = a.inputs ?? const [];
  final inputsB = b.inputs ?? const [];
  same('input count', inputsA.length, inputsB.length);
  for (var i = 0; i < inputsA.length && i < inputsB.length; i++) {
    final x = inputsA[i];
    final y = inputsB[i];
    same(
      'input $i',
      '${x.name} at ${x.location} set ${x.$set} binding ${x.binding} '
          '${x.type.name} ${x.bitWidth} bits ${x.vecSize}x${x.columns} '
          'offset ${x.offset}',
      '${y.name} at ${y.location} set ${y.$set} binding ${y.binding} '
          '${y.type.name} ${y.bitWidth} bits ${y.vecSize}x${y.columns} '
          'offset ${y.offset}',
    );
  }
  return out;
}

bool _equalBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// The first line two source texts differ on, which is where to look.
String _firstTextDifference(String target, Uint8List a, Uint8List b) {
  if (target == 'vulkan') return '';
  final x = latin1.decode(a).split('\n');
  final y = latin1.decode(b).split('\n');
  for (var i = 0; i < x.length || i < y.length; i++) {
    final left = i < x.length ? x[i] : '(end)';
    final right = i < y.length ? y[i] : '(end)';
    if (left != right) {
      return ', first at line ${i + 1}, "$left" against "$right"';
    }
  }
  return '';
}

File _findImpellerc() {
  final named = Platform.environment['IMPELLERC'];
  if (named != null && named.isNotEmpty) return File(named);
  // The Dart SDK inside a Flutter SDK sits beside the engine artifacts.
  final cache = File(Platform.resolvedExecutable).parent.parent.parent;
  final engine = Directory('${cache.path}/artifacts/engine');
  if (engine.existsSync()) {
    for (final host in engine.listSync().whereType<Directory>()) {
      for (final name in ['impellerc', 'impellerc.exe']) {
        final candidate = File('${host.path}/$name');
        if (candidate.existsSync()) return candidate;
      }
    }
  }
  stderr.writeln(
    'scenec_compare.dart: no impellerc found. Use the Dart SDK of a Flutter SDK, '
    'or pass --impellerc.',
  );
  exit(2);
}
