@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the velocity frame block matches across stages', () {
    // WebGL2 refuses to link a program whose shared block differs between
    // stages, which silently dropped object motion on the web.
    List<String> members(String path) {
      final source = File(path).readAsStringSync();
      final block = RegExp(
        r'uniform VelocityFrameInfo \{([^}]*)\}',
      ).firstMatch(source)!.group(1)!;
      return [
        for (final line in block.split('\n'))
          if (line.contains(';'))
            line.split(';').first.trim().replaceFirst('highp ', ''),
      ];
    }

    final fragment = members('shaders/flutter_scene_velocity.frag');
    for (final vertex in [
      'shaders/flutter_scene_velocity_unskinned.vert',
      'shaders/flutter_scene_velocity_skinned.vert',
      'shaders/flutter_scene_velocity_fmat_body.glsl',
    ]) {
      expect(fragment, members(vertex), reason: vertex);
    }
  });

  test('a material velocity variant takes the color variant inputs', () {
    // More inputs than the color variant could pass the 16 a GLES 3.0 device
    // must offer in a material that fits them in color.
    List<String> inputs(String path) => [
      for (final line in File(path).readAsLinesSync())
        if (line.startsWith('in ')) line,
    ];
    expect(
      inputs('shaders/flutter_scene_velocity_fmat_body.glsl'),
      inputs('shaders/flutter_scene_unskinned_body.glsl'),
    );
  });
}
