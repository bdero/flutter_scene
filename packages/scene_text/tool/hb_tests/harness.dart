/// Runs the reference shaping test files against scene_text's shaper.
///
/// Reads the `.tests` format (font path, hb-shape options, code points,
/// expected glyph string), applies its backend directives the way the
/// reference runner does, serializes results in the reference text format,
/// and compares. The engine is reached only through `engine_adapter.dart`.
library;

import 'dart:io';

/// Shapes test cases; the engine adapter and the reference adapter
/// implement it.
abstract class ShapingAdapter {
  /// Called with each file's cases before any of them shape.
  void prepare(List<TestCase> cases) {}

  HarnessRun shape(TestCase c);
}

/// One shaped glyph as the serializer needs it.
final class HarnessGlyph {
  HarnessGlyph({
    required this.glyph,
    required this.cluster,
    required this.xAdvance,
    required this.yAdvance,
    required this.xOffset,
    required this.yOffset,
    required this.flags,
    this.extents,
  });

  final int glyph;
  final int cluster;
  final int xAdvance;
  final int yAdvance;
  final int xOffset;
  final int yOffset;

  /// Glyph flags (bit 0 unsafe to break, bit 1 unsafe to concat, bit 2 safe
  /// to insert tatweel).
  final int flags;

  /// `(xBearing, yBearing, width, height)` at the font's scale, or null when
  /// the font gives none.
  final (int, int, int, int)? extents;
}

/// Thrown by the adapter when the request needs something this stage of the
/// shaper does not do yet; the harness counts it as deferred, not failed.
final class DeferredShaping implements Exception {
  DeferredShaping(this.reason);
  final String reason;
  @override
  String toString() => 'deferred: $reason';
}

/// A parsed test line.
final class TestCase {
  TestCase({
    required this.file,
    required this.line,
    required this.fontPath,
    required this.fontSha1,
    required this.options,
    required this.unicodes,
    required this.expected,
    required this.shaper,
    required this.rawOptions,
  });

  final String file;
  final int line;
  final String fontPath;
  final String? fontSha1;
  final ShapeOptions options;
  final List<int> unicodes;

  /// The expected glyph string, or `*` to only require that shaping runs.
  final String expected;

  /// `ot` or `fallback`.
  final String shaper;

  /// The options field as written.
  final String rawOptions;

  String get location => '$file:$line';
}

/// The hb-shape options a test may carry, parsed.
final class ShapeOptions {
  String? direction;
  String? script;
  String? language;
  String? features;
  String? variations;
  int faceIndex = 0;
  int? fontSize;
  double? ptem;
  int clusterLevel = 0;
  bool bot = false;
  bool eot = false;
  bool preserveDefaultIgnorables = false;
  bool removeDefaultIgnorables = false;
  int? invisibleGlyph;
  int? notFoundGlyph;
  int? notFoundVariationSelectorGlyph;
  List<int> unicodesBefore = const [];
  List<int> unicodesAfter = const [];

  // Output options.
  bool glyphNames = true;
  bool positions = true;
  bool advances = true;
  bool clusters = true;
  bool showFlags = false;
  bool showExtents = false;
}

/// Backends this harness can exercise, matching the reference runner's
/// backend names.
const _supportedShapers = ['ot', 'fallback'];
const _supportedFontFuncs = ['ot'];
const _supportedFaceLoaders = ['ot'];

/// Options that take a value, written `--name=value` or `--name value`.
const _valueOptions = {
  '--shaper',
  '--shapers',
  '--font-funcs',
  '--face-loader',
  '--direction',
  '--script',
  '--language',
  '--features',
  '--variations',
  '--face-index',
  '--font-size',
  '--font-ptem',
  '--cluster-level',
  '--invisible-glyph',
  '--not-found-glyph',
  '--not-found-variation-selector-glyph',
  '--unicodes-before',
  '--unicodes-after',
};

/// The outcome of one test case.
enum Outcome { pass, fail, deferred, skipped }

final class CaseResult {
  CaseResult(this.testCase, this.outcome, {this.got, this.reason});
  final TestCase? testCase;
  final Outcome outcome;
  final String? got;
  final String? reason;
}

/// Parses one `.tests` file into cases, plus skips that never reach the
/// engine (unsupported backends, unknown options, missing fonts).
(List<TestCase>, List<CaseResult>) parseTestFile(String path) {
  final cases = <TestCase>[];
  final skips = <CaseResult>[];
  final dir = File(path).parent.path;
  final name = path.split('/').skip(path.split('/').length - 3).join('/');
  var shapers = ['ot'];
  var fontFuncs = [..._supportedFontFuncs];
  var faceLoaders = ['ot'];
  final lines = File(path).readAsLinesSync();
  for (var i = 0; i < lines.length; i++) {
    var raw = lines[i];
    final lineNo = i + 1;
    if (raw.startsWith('#')) continue; // Comments and disabled tests.
    raw = raw.trim();
    if (raw.isEmpty) continue;
    if (raw.startsWith('@')) {
      final directive = raw.split('#').first.trim().substring(1);
      final eq = directive.indexOf('=');
      if (eq < 0) throw FormatException('bad directive', directive);
      final command = directive.substring(0, eq);
      final values = directive.substring(eq + 1).trim().split(',');
      List<String> apply(List<String> supported) => command.endsWith('-')
          ? supported.where((v) => !values.contains(v)).toList()
          : values.where(supported.contains).toList();
      if (command.startsWith('shaper')) {
        shapers = apply(_supportedShapers);
      } else if (command.startsWith('font-funcs')) {
        fontFuncs = apply(_supportedFontFuncs);
      } else if (command.startsWith('face-loader')) {
        faceLoaders = apply(_supportedFaceLoaders);
      } else {
        throw FormatException('unknown directive', directive);
      }
      continue;
    }
    final parts = raw.split(';');
    if (parts.length != 4) {
      throw FormatException('bad test line $name:$lineNo', raw);
    }
    var fontField = parts[0];
    String? sha1;
    String fontPath;
    if (fontField.startsWith('/') || fontField.startsWith('"/')) {
      fontField = fontField.replaceAll('"', '');
      final at = fontField.indexOf('@');
      if (at >= 0) {
        sha1 = fontField.substring(at + 1);
        fontField = fontField.substring(0, at);
      }
      fontPath = fontField;
    } else {
      fontPath = File('$dir/$fontField').absolute.path;
    }
    final options = ShapeOptions();
    String? caseShaper;
    String? unsupported;
    final tokens = [
      for (final t in parts[1].split(RegExp(r'\s+')))
        if (t.isNotEmpty) t.replaceAll('"', ''),
    ];
    for (var t = 0; t < tokens.length; t++) {
      final token = tokens[t];
      final eq = token.indexOf('=');
      final key = eq < 0 ? token : token.substring(0, eq);
      var value = eq < 0 ? '' : token.substring(eq + 1);
      if (eq < 0 &&
          _valueOptions.contains(key) &&
          t + 1 < tokens.length &&
          !tokens[t + 1].startsWith('--')) {
        value = tokens[++t];
      }
      switch (key) {
        case '--shaper' || '--shapers':
          if (!_supportedShapers.contains(value)) {
            unsupported = 'shaper $value';
          }
          caseShaper = value;
        case '--font-funcs':
          if (!_supportedFontFuncs.contains(value)) {
            unsupported = 'font funcs $value';
          }
        case '--face-loader':
          if (!_supportedFaceLoaders.contains(value)) {
            unsupported = 'face loader $value';
          }
        case '--direction':
          options.direction = value;
        case '--script':
          options.script = value;
        case '--language':
          options.language = value;
        case '--features':
          options.features = value;
        case '--variations':
          options.variations = value;
        case '--face-index':
          options.faceIndex = int.parse(value);
        case '--font-size':
          options.fontSize = int.parse(value);
        case '--font-ptem':
          options.ptem = double.parse(
            value.startsWith('.') ? '0$value' : value,
          );
        case '--cluster-level':
          options.clusterLevel = int.parse(value);
        case '--bot':
          options.bot = true;
        case '--eot':
          options.eot = true;
        case '--preserve-default-ignorables':
          options.preserveDefaultIgnorables = true;
        case '--remove-default-ignorables':
          options.removeDefaultIgnorables = true;
        case '--invisible-glyph':
          options.invisibleGlyph = int.parse(value);
        case '--not-found-glyph':
          options.notFoundGlyph = int.parse(value);
        case '--not-found-variation-selector-glyph':
          options.notFoundVariationSelectorGlyph = int.parse(value);
        case '--unicodes-before':
          options.unicodesBefore = parseUnicodes(value);
        case '--unicodes-after':
          options.unicodesAfter = parseUnicodes(value);
        case '--no-glyph-names':
          options.glyphNames = false;
        case '--no-positions':
          options.positions = false;
        case '--no-advances':
          options.advances = false;
        case '--no-clusters':
          options.clusters = false;
        case '--ned':
          options.clusters = false;
          options.advances = false;
        case '--show-flags':
          options.showFlags = true;
        case '--show-extents':
          options.showExtents = true;
        case '--single-par' || '--unsafe-to-concat':
          break; // Single lines already; flags are always produced below.
        default:
          unsupported = 'option $key';
      }
    }
    final location = TestCase(
      file: name,
      line: lineNo,
      fontPath: fontPath,
      fontSha1: sha1,
      options: options,
      unicodes: parseUnicodes(parts[2]),
      expected: parts[3],
      shaper: caseShaper ?? (shapers.isEmpty ? '' : shapers.first),
      rawOptions: parts[1],
    );
    if (unsupported != null) {
      skips.add(CaseResult(location, Outcome.skipped, reason: unsupported));
      continue;
    }
    if (caseShaper == null && shapers.isEmpty) {
      skips.add(
        CaseResult(location, Outcome.skipped, reason: 'no supported shaper'),
      );
      continue;
    }
    if (fontFuncs.isEmpty || faceLoaders.isEmpty) {
      skips.add(
        CaseResult(location, Outcome.skipped, reason: 'no supported backend'),
      );
      continue;
    }
    cases.add(location);
  }
  return (cases, skips);
}

/// Parses `U+0041,U+0042` style code point lists.
List<int> parseUnicodes(String text) => [
  for (final item in text.split(RegExp(r'[\s,;]+')))
    if (item.isNotEmpty)
      int.parse(item.replaceFirst(RegExp(r'^(U\+|u\+|0x|0X)'), ''), radix: 16),
];

/// Serializes glyphs in the reference text format.
String serialize(
  List<HarnessGlyph> glyphs,
  ShapeOptions options,
  String Function(int glyph) glyphToString,
) {
  if (glyphs.isEmpty) return '[]';
  final out = StringBuffer();
  var x = 0, y = 0;
  for (var i = 0; i < glyphs.length; i++) {
    final g = glyphs[i];
    out.write(i == 0 ? '[' : '|');
    out.write(options.glyphNames ? glyphToString(g.glyph) : '${g.glyph}');
    if (options.clusters) out.write('=${g.cluster}');
    if (options.positions) {
      final dx = x + g.xOffset, dy = y + g.yOffset;
      if (dx != 0 || dy != 0) out.write('@$dx,$dy');
      if (options.advances) {
        out.write('+${g.xAdvance}');
        if (g.yAdvance != 0) out.write(',${g.yAdvance}');
      }
    }
    if (options.showFlags && (g.flags & 7) != 0) {
      out.write('#${(g.flags & 7).toRadixString(16).toUpperCase()}');
    }
    final e = g.extents;
    if (options.showExtents && e != null) {
      out.write('<${e.$1},${e.$2},${e.$3},${e.$4}>');
    }
    if (options.positions && !options.advances) {
      x += g.xAdvance;
      y += g.yAdvance;
    }
  }
  out.write(']');
  return out.toString();
}

final Map<String, String?> _sha1Cache = {};

String? _sha1Of(String path) => _sha1Cache.putIfAbsent(path, () {
  final result = Process.runSync('shasum', ['-a', '1', path]);
  if (result.exitCode != 0) return null;
  return (result.stdout as String).split(' ').first.trim();
});

/// Runs one case through the adapter.
CaseResult runCase(TestCase c, ShapingAdapter engine) {
  if (!File(c.fontPath).existsSync()) {
    return CaseResult(c, Outcome.skipped, reason: 'font not found');
  }
  if (c.fontSha1 != null && _sha1Of(c.fontPath) != c.fontSha1) {
    return CaseResult(c, Outcome.skipped, reason: 'different font version');
  }
  final HarnessRun run;
  try {
    run = engine.shape(c);
  } on DeferredShaping catch (e) {
    return CaseResult(c, Outcome.deferred, reason: e.reason);
  } catch (e, stack) {
    final top = stack.toString().split('\n').take(4).join(' <- ');
    return CaseResult(c, Outcome.fail, got: 'threw $e at $top');
  }
  final got = serialize(run.glyphs, c.options, run.glyphToString);
  if (c.expected == '*') return CaseResult(c, Outcome.pass, got: got);
  if (got == c.expected) return CaseResult(c, Outcome.pass, got: got);
  // The reference runner compares by glyph id when names differ only
  // because one side fell back to a numeric name.
  if (got.contains('gid') && c.options.glyphNames) {
    final byId = ShapeOptions()
      ..glyphNames = false
      ..positions = c.options.positions
      ..advances = c.options.advances
      ..clusters = c.options.clusters
      ..showFlags = c.options.showFlags
      ..showExtents = c.options.showExtents;
    final ids = serialize(run.glyphs, byId, run.glyphToString);
    final expectedIds = _namesToIds(c.expected, run.glyphFromString);
    if (expectedIds != null && ids == expectedIds) {
      return CaseResult(c, Outcome.pass, got: got);
    }
  }
  return CaseResult(c, Outcome.fail, got: got);
}

String? _namesToIds(String serialized, int? Function(String) glyphFromString) {
  final body = serialized.substring(1, serialized.length - 1);
  if (body.isEmpty) return serialized;
  final items = <String>[];
  for (final item in body.split('|')) {
    final end = item.indexOf(RegExp(r'[=@+#<]'));
    final name = end < 0 ? item : item.substring(0, end);
    final id = glyphFromString(name);
    if (id == null) return null;
    items.add('$id${end < 0 ? '' : item.substring(end)}');
  }
  return '[${items.join('|')}]';
}

/// What the adapter returns for one case.
final class HarnessRun {
  HarnessRun(this.glyphs, this.glyphToString, this.glyphFromString);
  final List<HarnessGlyph> glyphs;

  /// The glyph's name, or `gid<N>` when the font has none.
  final String Function(int glyph) glyphToString;

  /// The glyph id for a name or `gid<N>`, or null.
  final int? Function(String name) glyphFromString;
}

/// Whether the reference suite lists [path] in its directory's `DISABLED`
/// file.
bool _disabledUpstream(String path) {
  final file = File(path);
  final disabled = File('${file.parent.parent.path}/DISABLED');
  if (!disabled.existsSync()) return false;
  final name = 'tests/${file.uri.pathSegments.last}';
  return disabled.readAsLinesSync().any((l) => l.trim() == name);
}

/// Runs the suite with command-line [args] and returns the exit code.
int runSuite(List<String> args, ShapingAdapter engine) {
  String? only;
  var maxFailures = 40;
  var listDeferred = false;
  final files = <String>[];
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--only':
        only = args[++i];
      case '--failures':
        maxFailures = int.parse(args[++i]);
      case '--list-deferred':
        listDeferred = true;
      default:
        files.add(args[i]);
    }
  }
  // Next to the script when run from source, else `tool/` under the working
  // directory (a compiled runner lives elsewhere).
  var toolDir = File.fromUri(
    Platform.script,
  ).parent.path.replaceFirst(RegExp(r'/hb_tests$'), '');
  if (!Directory('$toolDir/hb_tests').existsSync()) toolDir = 'tool';
  if (files.isEmpty) {
    for (final dir in ['$toolDir/hb_tests/data', '$toolDir/hb_tests/corpus']) {
      if (!Directory(dir).existsSync()) continue;
      files.addAll(
        Directory(dir)
            .listSync(recursive: true)
            .whereType<File>()
            .map((f) => f.path)
            .where((p) => p.endsWith('.tests')),
      );
    }
    if (files.isEmpty) {
      stderr.writeln('No test data; run python3 tool/fetch_hb_tests.py');
      return 2;
    }
  }
  files.sort();

  final results = <CaseResult>[];
  final watch = Stopwatch()..start();
  for (final path in files) {
    if (only != null && !path.contains(only)) continue;
    var (cases, skips) = parseTestFile(path);
    if (_disabledUpstream(path)) {
      skips = [
        ...skips,
        for (final c in cases)
          CaseResult(c, Outcome.skipped, reason: 'disabled upstream'),
      ];
      cases = const [];
    }
    engine.prepare(cases);
    final fileResults = [...skips, for (final c in cases) runCase(c, engine)];
    results.addAll(fileResults);
    int count(Outcome o) => fileResults.where((r) => r.outcome == o).length;
    final name = path.split('/').skip(path.split('/').length - 3).join('/');
    stdout.writeln(
      '${name.padRight(56)} pass ${count(Outcome.pass).toString().padLeft(4)}'
      '  fail ${count(Outcome.fail).toString().padLeft(4)}'
      '  deferred ${count(Outcome.deferred).toString().padLeft(4)}'
      '  skipped ${count(Outcome.skipped).toString().padLeft(3)}',
    );
  }

  int total(Outcome o) => results.where((r) => r.outcome == o).length;
  stdout.writeln();
  stdout.writeln(
    'total pass ${total(Outcome.pass)} fail ${total(Outcome.fail)} '
    'deferred ${total(Outcome.deferred)} skipped ${total(Outcome.skipped)} '
    'in ${watch.elapsedMilliseconds} ms',
  );
  for (final outcome in [Outcome.deferred, Outcome.skipped]) {
    final reasons = <String, int>{};
    for (final r in results.where((r) => r.outcome == outcome)) {
      reasons[r.reason!] = (reasons[r.reason!] ?? 0) + 1;
    }
    final sorted = reasons.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in sorted) {
      stdout.writeln(
        '  ${outcome.name} ${e.value.toString().padLeft(5)}  ${e.key}',
      );
    }
  }
  if (listDeferred) {
    for (final r in results.where((r) => r.outcome == Outcome.deferred)) {
      stdout.writeln('deferred ${r.testCase!.location}  ${r.reason}');
    }
  }
  final failures = results.where((r) => r.outcome == Outcome.fail).toList();
  for (final r in failures.take(maxFailures)) {
    final c = r.testCase!;
    stdout
      ..writeln()
      ..writeln('FAIL ${c.location}')
      ..writeln('  font     ${c.fontPath}')
      ..writeln('  options  ${c.rawOptions}')
      ..writeln(
        '  input    ${c.unicodes.map((u) => 'U+${u.toRadixString(16).toUpperCase().padLeft(4, '0')}').join(',')}',
      )
      ..writeln('  expected ${c.expected}')
      ..writeln('  got      ${r.got}');
  }
  return failures.isEmpty ? 0 : 1;
}
