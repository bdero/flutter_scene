/// Regenerate the example's Metal-only shader bundle. Flutter 3.50 attempts
/// to cross-compile vertex storage buffers to legacy GL in bundle mode, so
/// compile each stage for Metal and pack its reflection here instead.
library;

import 'dart:convert';
import 'dart:io';

import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;

Future<void> main() async {
  final compiler = Platform.environment['IMPELLERC'] ?? 'impellerc';
  Future<void> compile(List<String> args) async {
    final result = await Process.run(compiler, [
      '--metal-desktop',
      '--include=shaders',
      ...args,
    ]);
    if (result.exitCode != 0) {
      throw StateError('${result.stderr}\n${result.stdout}');
    }
  }

  final temp = await Directory.systemTemp.createTemp('scene_field');
  try {
    final manifest =
        jsonDecode(File('shaders/field.json').readAsStringSync())
            as Map<String, dynamic>;
    final shaders = <fb.ShaderObjectBuilder>[];
    for (final entry in manifest.entries) {
      await compile([
        '--input=${entry.value['file']}',
        '--sl=${temp.path}/shader.metal',
        '--spirv=${temp.path}/shader.spv',
        '--reflection-json=${temp.path}/reflection.json',
      ]);
      final info = jsonDecode(
        File('${temp.path}/reflection.json').readAsStringSync(),
      );
      final stage = switch (info['shader_stage']) {
        'vertex' => fb.ShaderStage.kVertex,
        'fragment' => fb.ShaderStage.kFragment,
        'compute' => fb.ShaderStage.kCompute,
        _ => throw StateError('Unexpected shader stage'),
      };
      final uniforms = <fb.ShaderUniformStructObjectBuilder>[];
      final storage = <fb.ShaderStorageBufferObjectBuilder>[];
      for (final block in info['buffers']) {
        final members = block['type']['members'] as List;
        if (block['descriptor_type'] == 'DescriptorType::kStorageBuffer') {
          // The field only uses single, unsized arrays of uint or vec4.
          if (members.single['array_elements'] != 0) {
            throw StateError('Unexpected storage layout');
          }
          storage.add(
            fb.ShaderStorageBufferObjectBuilder(
              name: block['name'],
              extRes0: block['ext_res_0'],
              binding: block['binding'],
              runtimeArrayStride: members.single['size'],
              access:
                  stage == fb.ShaderStage.kVertex ||
                      block['name'] == 'Candidates'
                  ? .kReadOnly
                  : .kReadWrite,
            ),
          );
        } else {
          uniforms.add(
            fb.ShaderUniformStructObjectBuilder(
              name: block['name'],
              extRes0: block['ext_res_0'],
              binding: block['binding'],
              sizeInBytes: members.last['offset'] + members.last['byte_length'],
              fields: [
                for (final f in members)
                  if (f['name'] != '_PADDING_')
                    fb.ShaderUniformStructFieldObjectBuilder(
                      name: f['name'],
                      offsetInBytes: f['offset'],
                    ),
              ],
            ),
          );
        }
      }
      shaders.add(
        fb.ShaderObjectBuilder(
          name: entry.key,
          metalDesktop: fb.BackendShaderObjectBuilder(
            entrypoint: info['entrypoint'],
            stage: stage,
            shader: File('${temp.path}/shader.metal').readAsBytesSync(),
            uniformStructs: uniforms,
            storageBuffers: storage,
            workgroupSize: stage == fb.ShaderStage.kCompute
                ? fb.WorkgroupSizeObjectBuilder(
                    x: info['workgroup_size_x'],
                    y: info['workgroup_size_y'],
                    z: info['workgroup_size_z'],
                  )
                : null,
          ),
        ),
      );
    }
    // The control uses an ordinary instance vertex stream, which the
    // stock Flutter GPU shader bundle compiler can handle.
    final control = {
      'DrawVertex': {'type': 'vertex', 'file': 'shaders/draw.vert'},
      'DrawFragment': {'type': 'fragment', 'file': 'shaders/draw.frag'},
      'Skyline': {'type': 'vertex', 'file': 'shaders/skyline.vert'},
      'Facade': {'type': 'fragment', 'file': 'shaders/skyline.frag'},
      'Column': {'type': 'vertex', 'file': 'shaders/instanced.vert'},
      'Shade': manifest['Shade'],
      'City': {'type': 'vertex', 'file': 'shaders/blocks.vert'},
      'Lights': manifest['Lights'],
    };
    await compile([
      '--shader-bundle=${jsonEncode(control)}',
      '--sl=../stress_bench/assets/instanced.shaderbundle',
    ]);
    File('assets/field.shaderbundle')
      ..createSync(recursive: true)
      ..writeAsBytesSync(
        fb.ShaderBundleObjectBuilder(shaders: shaders).toBytes(),
      );
  } finally {
    await temp.delete(recursive: true);
  }
}
