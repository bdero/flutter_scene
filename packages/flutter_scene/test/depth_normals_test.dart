@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'both depth normal consumers compile with their projection uniforms',
    () async {
      // The two methods supply different AO_INFO blocks. In particular the
      // shared normal reconstruction needs the base depth UV map in both.
      final compiler = await findImpellerC();
      final temp = Directory.systemTemp.createTempSync('depth_normals');
      addTearDown(() => temp.deleteSync(recursive: true));
      final shaders = Directory('shaders').absolute.uri;
      for (final method in ['ssao', 'gtao']) {
        final input = shaders.resolve('flutter_scene_$method.frag');
        for (final backend in ['opengl-es', 'metal-desktop', 'vulkan']) {
          final result = await Process.run(compiler.toFilePath(), [
            '--$backend',
            '--input-type=frag',
            '--input=${input.toFilePath()}',
            '--include=${shaders.toFilePath()}',
            '--include=${compiler.resolve('./shader_lib').toFilePath()}',
            '--sl=${temp.uri.resolve('$method.out').toFilePath()}',
            '--spirv=${temp.uri.resolve('$method.spirv').toFilePath()}',
            if (backend == 'opengl-es') '--gles-language-version=300',
          ]);
          expect(
            result.exitCode,
            0,
            reason: '$method ($backend)\n${result.stdout}\n${result.stderr}',
          );
        }
      }
    },
  );
}
