// Shader source shrunk for a target that fetches it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/generated_assets/shader_text.dart';
import 'package:scene_core/src/gpu/shared/glsl_transpile.dart';

void main() {
  test('drops indentation, blank lines and comment lines', () {
    const source = '''
#version 300 es
// A comment the compiler never needed.
precision highp float;

uniform FrameInfo
{
    mat4 mvp;
} frame_info;

void main()
{
    // Another.
    gl_Position = frame_info.mvp * vec4(1.0); // kept with its line
    gl_Position.z = 2.0 * gl_Position.z - gl_Position.w;
}
''';
    expect(stripShaderText(source), '''
#version 300 es
precision highp float;
uniform FrameInfo
{
mat4 mvp;
} frame_info;
void main()
{
gl_Position = frame_info.mvp * vec4(1.0); // kept with its line
gl_Position.z = 2.0 * gl_Position.z - gl_Position.w;
}
''');
  });

  test('keeps every directive on a line of its own', () {
    const source = '  #define A 1\n\n\t#if A\n  float x;\n  #endif\n';
    expect(stripShaderText(source), '#define A 1\n#if A\nfloat x;\n#endif\n');
  });

  test('leaves what the web backend reads by pattern readable', () {
    const vertex =
        '#version 300 es\n'
        'void main()\n'
        '{\n'
        '    gl_Position = vec4(0.0);\n'
        '    gl_Position.z = 2.0 * gl_Position.z - gl_Position.w;\n'
        '}\n';
    final stripped = stripShaderText(vertex);
    expect(
      stripClipSpaceDepthRemap(stripped),
      stripShaderText(stripClipSpaceDepthRemap(vertex)),
    );
    expect(transpileGlslEs100To300(stripped, isFragment: false), stripped);
  });
}
