// Every shared GPU check has to be reachable from both web backends, or a
// mistake fails on one and passes on the other. Neither backend runs without
// a browser, so this reads their sources for the calls instead.
//
// ignore_for_file: implementation_imports
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _gpu = '../scene_core/lib/src/gpu';

String _sources(String directory) => [
  for (final file in Directory(
    '$_gpu/$directory',
  ).listSync()..sort((a, b) => a.path.compareTo(b.path)))
    if (file is File && file.path.endsWith('.dart')) file.readAsStringSync(),
].join('\n');

/// The checks a backend reaches through the adapters it calls.
String _reachedThroughAdapters(String backend, String adapters) {
  final reached = StringBuffer();
  for (final adapter in RegExp(
    r'^(?:void|bool) (\w+)\(',
    multiLine: true,
  ).allMatches(adapters)) {
    final name = adapter.group(1)!;
    if (!backend.contains('$name(')) continue;
    final start = adapter.start;
    final end = adapters.indexOf('\n}\n', start);
    reached.writeln(adapters.substring(start, end < 0 ? adapters.length : end));
  }
  var source = reached.toString();
  // A private helper an adapter calls counts as part of it.
  for (final helper in RegExp(
    r'^bool (_\w+)\(',
    multiLine: true,
  ).allMatches(adapters)) {
    final name = helper.group(1)!;
    if (!source.contains('$name(')) continue;
    final end = adapters.indexOf('\n}\n', helper.start);
    source += adapters.substring(helper.start, end < 0 ? adapters.length : end);
  }
  return source;
}

void main() {
  final validator = File('$_gpu/shared/gpu_validation.dart').readAsStringSync();
  final adapters = File(
    '$_gpu/shared/gpu_validation_targets.dart',
  ).readAsStringSync();
  final webGl = _sources('web/webgl');
  final webGpu = _sources('webgpu');
  final backends = {
    'WebGL2': '$webGl\n${_reachedThroughAdapters(webGl, adapters)}',
    'WebGPU': '$webGpu\n${_reachedThroughAdapters(webGpu, adapters)}',
  };

  // Every public check, read off the validator so a new one is held to this
  // too. The size helpers check nothing.
  final rules = [
    for (final match in RegExp(
      r'^  static void ([a-z]\w*)\(',
      multiLine: true,
    ).allMatches(validator))
      match.group(1)!,
  ];

  test('the validator declares the rules this table expects', () {
    expect(
      rules,
      unorderedEquals([
        'createTexture',
        'overwriteTexture',
        'createDeviceBuffer',
        'writeBuffer',
        'copyBufferToTexture',
        'createRenderPipeline',
        'renderPassColorCount',
        'renderPassAttachment',
        'renderPassAttachmentShape',
        'renderPassResolve',
        'setScissor',
        'setViewport',
        'bindVertexBuffer',
        'bindIndexBuffer',
        'uniformOffsetAlignment',
        'bindUniform',
        'bindTexture',
        'draw',
        'drawIndexed',
        'drawVertexRange',
        'drawIndexRange',
        'readBuffer',
        'readBufferOffset',
        'readTexture',
      ]),
    );
  });

  for (final MapEntry(key: backend, value: source) in backends.entries) {
    group(backend, () {
      for (final rule in rules) {
        test('reaches GpuValidation.$rule', () {
          // bindUniform holds the alignment itself, so a backend that calls
          // it reaches that rule too.
          final call = rule == 'uniformOffsetAlignment' ? 'bindUniform' : rule;
          expect(
            source.contains('GpuValidation.$call('),
            isTrue,
            reason: '$backend never calls GpuValidation.$call.',
          );
        });
      }

      test('shares the render target and copy adapters', () {
        for (final adapter in [
          'validateRenderTarget(',
          'validateCopyBufferToTexture(',
          'isRenderTargetAttachment(',
        ]) {
          expect(source, contains(adapter));
        }
      });
    });
  }

  // The checks on the draw path cost a release build nothing.
  const drawPath = [
    'bindVertexBuffer',
    'bindIndexBuffer',
    'bindUniform',
    'bindTexture',
    'setScissor',
    'setViewport',
    'draw',
    'drawIndexed',
    'drawIndexRange',
  ];
  for (final path in [
    'web/webgl/render_pass.dart',
    'webgpu/render_pass.dart',
  ]) {
    test('$path asserts its draw path checks', () {
      final source = File('$_gpu/$path').readAsStringSync();
      for (final rule in drawPath) {
        final calls = 'GpuValidation.$rule('.allMatches(source).toList();
        expect(calls, isNotEmpty, reason: '$path never checks $rule.');
        for (final call in calls) {
          final opened = source.lastIndexOf('assert(() {', call.start);
          final closed = source.lastIndexOf('}());', call.start);
          expect(
            opened > closed,
            isTrue,
            reason: 'GpuValidation.$rule in $path runs outside an assert.',
          );
        }
      }
      // The range check lives in a helper that only an assert calls.
      for (final call in '_debugValidateVertexRanges('.allMatches(source)) {
        final line = source.substring(
          source.lastIndexOf('\n', call.start) + 1,
          call.start,
        );
        expect(
          line.contains('assert(') ||
              line.trimLeft().startsWith('return ') ||
              line.trimLeft().startsWith('bool '),
          isTrue,
          reason: '$path calls the vertex range check outside an assert.',
        );
      }
    });
  }
}
