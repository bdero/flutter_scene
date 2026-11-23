// Prints maximal property ranges for tool/check_unicode.py.
// Pass --candidates with the file written by its --write-candidates mode.
// Run the compiled executable with --benchmark to time direct lookups.
// ignore_for_file: avoid_print

import 'dart:io';

import 'package:scene_text/scene_text.dart';

void main(List<String> args) {
  if (args.length == 1 && args.single == '--benchmark') {
    _benchmark();
    return;
  }
  if (args.length != 2 || args.first != '--candidates') {
    throw ArgumentError('Usage  dump_unicode --candidates FILE | --benchmark');
  }
  final candidates = File(args[1]).readAsLinesSync().map((line) {
    if (!RegExp(r'^[0-9A-Fa-f]+$').hasMatch(line)) {
      throw FormatException('Invalid composition candidate', line);
    }
    final cp = int.parse(line, radix: 16);
    if (cp > 0x10ffff) {
      throw FormatException('Composition candidate outside Unicode', line);
    }
    return cp;
  }).toList();
  if (candidates.isEmpty || candidates.toSet().length != candidates.length) {
    throw const FormatException('Empty or duplicate composition candidates');
  }
  _dump('generalCategory', UnicodeProperties.generalCategory, _enumName);
  _dump('script', UnicodeProperties.script, _enumName);
  _dump(
    'scriptExtensions',
    UnicodeProperties.scriptExtensions,
    (scripts) =>
        (scripts.map((script) => script.name).toList()..sort()).join(','),
    equal: _sameScripts,
  );
  _dump('lineBreak', UnicodeProperties.lineBreak, _enumName);
  _dump('graphemeBreak', UnicodeProperties.graphemeBreak, _enumName);
  _dump('wordBreak', UnicodeProperties.wordBreak, _enumName);
  _dump('sentenceBreak', UnicodeProperties.sentenceBreak, _enumName);
  _dump('bidiClass', UnicodeProperties.bidiClass, _enumName);
  _dump('eastAsianWidth', UnicodeProperties.eastAsianWidth, _enumName);
  _dump('indicConjunctBreak', UnicodeProperties.indicConjunctBreak, _enumName);
  _dump(
    'indicSyllabicCategory',
    UnicodeProperties.indicSyllabicCategory,
    _enumName,
  );
  _dump(
    'indicPositionalCategory',
    UnicodeProperties.indicPositionalCategory,
    _enumName,
  );
  _dump('isEmoji', UnicodeProperties.isEmoji, _boolName);
  _dump(
    'isEmojiPresentation',
    UnicodeProperties.isEmojiPresentation,
    _boolName,
  );
  _dump('isEmojiModifier', UnicodeProperties.isEmojiModifier, _boolName);
  _dump(
    'isEmojiModifierBase',
    UnicodeProperties.isEmojiModifierBase,
    _boolName,
  );
  _dump('isEmojiComponent', UnicodeProperties.isEmojiComponent, _boolName);
  _dump(
    'isExtendedPictographic',
    UnicodeProperties.isExtendedPictographic,
    _boolName,
  );
  _dump(
    'combiningClass',
    UnicodeProperties.combiningClass,
    (value) => '$value',
  );
  _dump('decompose', UnicodeProperties.decompose, _decompositionName);
  _dump('mirroringGlyph', UnicodeProperties.mirroringGlyph, _codePoint);
  _dump(
    'verticalOrientation',
    UnicodeProperties.verticalOrientation,
    _enumName,
  );
  _dump('joiningType', UnicodeProperties.joiningType, _enumName);
  _dump('joiningGroup', UnicodeProperties.joiningGroup, _enumName);
  _dump('isDefaultIgnorable', UnicodeProperties.isDefaultIgnorable, _boolName);
  for (final b in candidates) {
    final output = StringBuffer();
    for (var a = 0; a <= 0x10ffff; a++) {
      final composite = UnicodeProperties.compose(a, b);
      if (composite != null) {
        output.writeln(
          'compose ${_codePoint(a)} ${_codePoint(b)} ${_codePoint(composite)}',
        );
      }
    }
    output.writeln('composeCandidate ${_codePoint(b)} 0 10FFFF');
    print(output.toString().trimRight());
  }
}

String _enumName(Enum value) => value.name;
String _boolName(bool value) => value ? 'true' : 'false';
String _codePoint(int value) => value.toRadixString(16).toUpperCase();
String _decompositionName((int, int)? value) =>
    value == null ? '-' : '${_codePoint(value.$1)},${_codePoint(value.$2)}';

bool _sameScripts(List<UnicodeScript> a, List<UnicodeScript> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final script in a) {
    if (!b.contains(script)) return false;
  }
  return true;
}

void _dump<T>(
  String property,
  T Function(int) lookup,
  String Function(T) name, {
  bool Function(T, T)? equal,
}) {
  final output = StringBuffer();
  var start = 0;
  var previous = lookup(0);
  void emit(int end) {
    output.writeln(
      '$property ${start.toRadixString(16).toUpperCase()} '
      '${end.toRadixString(16).toUpperCase()} ${name(previous)}',
    );
  }

  for (var cp = 1; cp <= 0x10ffff; cp++) {
    final value = lookup(cp);
    if (equal?.call(previous, value) ?? previous == value) continue;
    emit(cp - 1);
    start = cp;
    previous = value;
  }
  emit(0x10ffff);
  print(output.toString().trimRight());
}

int _runGeneralCategory(int calls) {
  var checksum = 0;
  var cp = 0;
  for (var i = 0; i < calls; i++) {
    checksum += UnicodeProperties.generalCategory(cp).index;
    cp += 7919;
    if (cp >= 0x110000) cp -= 0x110000;
  }
  return checksum;
}

int _runLineBreak(int calls) {
  var checksum = 0;
  var cp = 0;
  for (var i = 0; i < calls; i++) {
    checksum += UnicodeProperties.lineBreak(cp).index;
    cp += 7919;
    if (cp >= 0x110000) cp -= 0x110000;
  }
  return checksum;
}

void _benchmark() {
  const calls = 10000000;
  const samples = 7;
  for (final (name, run) in [
    ('generalCategory', _runGeneralCategory),
    ('lineBreak', _runLineBreak),
  ]) {
    var checksum = run(2000000);
    final timings = <int>[];
    for (var sample = 0; sample < samples; sample++) {
      final watch = Stopwatch()..start();
      checksum += run(calls);
      watch.stop();
      timings.add(watch.elapsedMicroseconds);
    }
    timings.sort();
    final perMillion = timings[samples ~/ 2] * 1000000 / calls;
    print(
      '$name ${perMillion.toStringAsFixed(1)} us per million calls '
      '(median of $samples samples, $calls calls each, checksum $checksum)',
    );
  }
}
