/// Runs the harness with the reference hb-shape as the engine, to show the
/// harness itself (parsing, directives, serialization, comparison) agrees
/// with the reference runner before any failure is blamed on the engine.
///
///   dart run tool/hb_tests/reference_check.dart [--hb-shape <path>] [args]
///
/// The remaining arguments are the suite's (see `tool/hb_shape_tests.dart`).
library;

import 'dart:convert';
import 'dart:io';

import 'harness.dart';

void main(List<String> args) {
  var hbShape = 'hb-shape';
  final rest = <String>[];
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--hb-shape') {
      hbShape = args[++i];
    } else {
      rest.add(args[i]);
    }
  }
  exit(runSuite(rest, ReferenceAdapter(hbShape)));
}

/// Shapes every case of a file in one batch run of the reference tool.
final class ReferenceAdapter extends ShapingAdapter {
  ReferenceAdapter(this.hbShape);

  final String hbShape;
  final Map<TestCase, (String, String)> _outputs = {};

  static const _outputOptions = {
    '--no-glyph-names',
    '--no-positions',
    '--no-advances',
    '--no-clusters',
    '--ned',
    '--show-flags',
    '--show-extents',
  };

  @override
  void prepare(List<TestCase> cases) {
    _outputs.clear();
    if (cases.isEmpty) return;
    final lines = <String>[];
    for (final c in cases) {
      final options = [
        for (var token in c.rawOptions.split(RegExp(r'\s+')))
          if (token.isNotEmpty &&
              !_outputOptions.contains(token.replaceAll('"', '')))
            token.replaceAll('"', ''),
      ];
      final unicodes = c.unicodes
          .map((u) => 'U+${u.toRadixString(16).toUpperCase().padLeft(4, '0')}')
          .join(',');
      final common = [
        c.fontPath,
        '--unicodes',
        unicodes,
        ...options,
        '--output-format=json',
        '--show-flags',
        '--show-extents',
        '--unsafe-to-concat',
        '--safe-to-insert-tatweel',
      ];
      lines
        ..add([...common, '--no-glyph-names'].join(';'))
        ..add(common.join(';'));
    }
    final batch = File(
      '${Directory.systemTemp.createTempSync('hb_batch').path}/in.txt',
    )..writeAsStringSync('${lines.join('\n')}\n');
    final result = Process.runSync('sh', [
      '-c',
      '"\$0" --batch < "\$1"',
      hbShape,
      batch.path,
    ]);
    batch.parent.deleteSync(recursive: true);
    var out = const LineSplitter().convert(result.stdout as String);
    if (out.length != lines.length) {
      // A line the tool rejects prints nothing, which would shift every later
      // output, so run the file line by line instead.
      out = [
        for (final line in lines)
          (Process.runSync(hbShape, line.split(';')).stdout as String).trim(),
      ];
    }
    for (var i = 0; i < cases.length; i++) {
      final ids = 2 * i < out.length ? out[2 * i] : '';
      final names = 2 * i + 1 < out.length ? out[2 * i + 1] : '';
      _outputs[cases[i]] = (ids, names);
    }
  }

  @override
  HarnessRun shape(TestCase c) {
    final (idsJson, namesJson) = _outputs[c]!;
    final ids = (jsonDecode(idsJson) as List).cast<Map<String, dynamic>>();
    final named = (jsonDecode(namesJson) as List).cast<Map<String, dynamic>>();
    final nameOf = <int, String>{};
    final idOf = <String, int>{};
    final glyphs = <HarnessGlyph>[];
    for (var i = 0; i < ids.length; i++) {
      final g = ids[i];
      final id = g['g'] as int;
      final name = named[i]['g'] as String;
      nameOf[id] = name;
      idOf.putIfAbsent(name, () => id);
      glyphs.add(
        HarnessGlyph(
          glyph: id,
          cluster: g['cl'] as int,
          xAdvance: g['ax'] as int,
          yAdvance: g['ay'] as int,
          xOffset: g['dx'] as int,
          yOffset: g['dy'] as int,
          flags: (g['fl'] as int?) ?? 0,
          extents: g.containsKey('xb')
              ? (g['xb'] as int, g['yb'] as int, g['w'] as int, g['h'] as int)
              : null,
        ),
      );
    }
    return HarnessRun(
      glyphs,
      (g) => nameOf[g] ?? 'gid$g',
      (name) => name.startsWith('gid')
          ? int.tryParse(name.substring(3)) ?? idOf[name]
          : idOf[name],
    );
  }
}
