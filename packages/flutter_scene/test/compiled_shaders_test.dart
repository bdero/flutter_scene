import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// The reader is engine internals with no public entry point.
// ignore: implementation_imports
import 'package:scene_core/src/gpu/shared/compiled_shaders.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

Uint8List _file(
  Map<String, Object?> description,
  List<int> code, {
  int version = 1,
}) {
  final json = utf8.encode(jsonEncode(description));
  final bytes = BytesBuilder()
    ..add(ascii.encode('SCNC'))
    ..add(
      (ByteData(8)
            ..setUint32(0, version, Endian.little)
            ..setUint32(4, json.length, Endian.little))
          .buffer
          .asUint8List(),
    )
    ..add(json)
    ..add(code);
  return bytes.toBytes();
}

Map<String, Object?> _member(
  String name,
  String type, {
  int components = 1,
  int columns = 1,
  required int offset,
  required int size,
  int elements = 0,
  int? arrayStride,
}) => {
  'name': name,
  'type': type,
  'bits': 32,
  'components': components,
  'columns': columns,
  'offset': offset,
  'size': size,
  'elements': elements,
  'arrayStride': ?arrayStride,
};

void main() {
  final description = {
    'format': 1,
    'revisions': 'glslang abc\n',
    'shaders': [
      {
        'name': 'FlatVertex',
        'stage': 'vertex',
        'targets': {
          'gles': {
            'code': [0, 4],
            'entry': 'flat_vertex_main',
            'blocks': [
              {
                'name': 'FrameInfo',
                'instance': 'frame_info',
                'set': 0,
                'binding': 2,
                'size': 112,
                'members': [
                  _member(
                    'mvp',
                    'float',
                    components: 4,
                    columns: 4,
                    offset: 0,
                    size: 64,
                  ),
                  _member(
                    'normal',
                    'float',
                    components: 3,
                    columns: 3,
                    offset: 64,
                    size: 48,
                  ),
                  _member(
                    'slots',
                    'uint',
                    components: 4,
                    offset: 112,
                    size: 32,
                    elements: 2,
                    arrayStride: 16,
                  ),
                  _member('enabled', 'bool', offset: 144, size: 4),
                ],
              },
            ],
            'textures': [
              {
                'name': 'albedo',
                'set': 0,
                'binding': 3,
                'kind': 'cube',
                'sampled': 'float',
                'depth': false,
                'multisampled': false,
              },
            ],
            'inputs': [
              {
                'name': 'uv',
                'location': 1,
                'type': 'float',
                'bits': 32,
                'components': 2,
                'columns': 1,
              },
              {
                'name': 'position',
                'location': 0,
                'type': 'float',
                'bits': 32,
                'components': 3,
                'columns': 1,
              },
            ],
            'outputs': [
              {
                'name': 'v_uv',
                'location': 0,
                'type': 'float',
                'bits': 32,
                'components': 2,
                'columns': 1,
              },
            ],
          },
          'vulkan': {
            'code': [4, 8],
            'entry': 'flat_vertex_main',
            'blocks': <Object?>[],
            'textures': <Object?>[],
            'inputs': <Object?>[],
            'outputs': <Object?>[],
          },
        },
      },
    ],
  };
  final file = _file(description, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);

  test('a compiled shader file reads back what the compiler wrote', () {
    final compiled = CompiledShaders.parse(file);
    expect(compiled.revisions, 'glslang abc\n');
    final shader = compiled.shaders.single;
    expect(shader.name, 'FlatVertex');
    expect(shader.isFragment, isFalse);
    expect(shader.targets['gles']!.code, [1, 2, 3, 4]);
    expect(shader.targets['vulkan']!.code, [5, 6, 7, 8, 9, 10, 11, 12]);
    final gles = shader.targets['gles']!;
    expect(gles.blocks.single.members.map((m) => m.name), [
      'mvp',
      'normal',
      'slots',
      'enabled',
    ]);
    expect(gles.textures.single.kind, 'cube');
    expect(gles.outputs.single.name, 'v_uv');
  });

  test(
    'a version 2 file adds Metal, compute and where each resource binds',
    () {
      final compute = _file(
        {
          'format': 2,
          'revisions': '',
          'shaders': [
            {
              'name': 'Simulate',
              'stage': 'compute',
              'targets': {
                'metal': {
                  'code': [0, 2],
                  'entry': 'simulate_compute_main',
                  'blocks': [
                    {
                      'name': 'StepInfo',
                      'instance': 'step_info',
                      'set': 0,
                      'binding': 4,
                      'index': 1,
                      'size': 16,
                      'members': [_member('dt', 'float', offset: 0, size: 4)],
                    },
                  ],
                  'textures': [
                    {
                      'name': 'noise',
                      'set': 0,
                      'binding': 7,
                      'index': 0,
                      'kind': '3d',
                      'sampled': 'float',
                      'depth': false,
                      'multisampled': false,
                    },
                  ],
                  'storageBuffers': [
                    {
                      'name': 'Particles',
                      'set': 0,
                      'binding': 2,
                      'index': 3,
                      'access': 'readWrite',
                      'size': 16,
                      'arrayStride': 32,
                    },
                  ],
                  'inputs': <Object?>[],
                  'outputs': <Object?>[],
                  'workgroup': [64, 1, 1],
                },
              },
            },
          ],
        },
        [1, 2],
        version: 2,
      );
      final shader = CompiledShaders.parse(compute).shaders.single;
      expect(shader.stage, 'compute');
      final metal = shader.targets['metal']!;
      expect(metal.blocks.single.index, 1);
      expect(metal.textures.single.index, 0);
      expect(metal.storageBuffers.single.arrayStride, 32);
      expect(metal.workgroup, [64, 1, 1]);

      final backend = fb.ShaderBundle(
        CompiledShaders.parse(compute).toShaderBundle(bundleFormatVersion: 3),
      ).shaders!.single;
      expect(backend.metalIos, isNull);
      expect(backend.openglEs, isNull);
      final written = backend.metalDesktop!;
      expect(written.stage, fb.ShaderStage.kCompute);
      // A bundle's index is where the target binds, not the binding number.
      expect(written.uniformStructs!.single.extRes0, 1);
      expect(written.uniformStructs!.single.binding, 4);
      expect(written.uniformTextures!.single.extRes0, 0);
      final buffer = written.storageBuffers!.single;
      expect(buffer.extRes0, 3);
      expect(buffer.access, fb.ShaderResourceAccess.kReadWrite);
      expect(buffer.sizeInBytes, 16);
      expect(buffer.runtimeArrayStride, 32);
      expect(written.workgroupSize!.x, 64);
      expect(written.inputs, isNull);
    },
  );

  test('a file cut down to one target reads back the same', () {
    final compiled = CompiledShaders.parse(file);
    final cut = compiled.encode(targets: {'vulkan'});
    expect(CompiledShaders.isCompiledShaders(cut), isTrue);
    expect(CompiledShaders.isCompiledShaders(Uint8List(16)), isFalse);
    final shader = CompiledShaders.parse(cut).shaders.single;
    expect(shader.targets.keys, ['vulkan']);
    expect(shader.targets['vulkan']!.code, [5, 6, 7, 8, 9, 10, 11, 12]);
    expect(shader.targets['vulkan']!.entry, 'flat_vertex_main');
    expect(cut.length, lessThan(file.length));

    // A shader with none of the targets stays listed, with no code.
    final none = CompiledShaders.parse(compiled.encode(targets: {'hlsl'}));
    expect(none.shaders.single.name, 'FlatVertex');
    expect(none.shaders.single.targets, isEmpty);
    expect(none.bundleEntries('hlsl'), isEmpty);
  });

  test('one target reads in bundle terms, bound where the target binds', () {
    final entries = CompiledShaders.parse(file).bundleEntries('gles');
    final entry = entries['FlatVertex']!;
    expect(entry.shader, [1, 2, 3, 4]);
    expect(entry.stage, fb.ShaderStage.kVertex);
    expect(entry.uniformStructs!.single.extRes0, 2);
    expect(entry.uniformTextures!.single.extRes0, 3);
    expect(entry.inputs, hasLength(2));
  });

  test('anything else is refused', () {
    expect(
      () => CompiledShaders.parse(Uint8List.fromList([1, 2, 3])),
      throwsFormatException,
    );
    final wrongVersion = Uint8List.fromList(file)..[4] = 9;
    expect(() => CompiledShaders.parse(wrongVersion), throwsFormatException);
    expect(
      () => CompiledShaders.parse(Uint8List.sublistView(file, 0, 40)),
      throwsFormatException,
    );
  });

  test('a bundle made from it follows the bundle compiler\'s layout rules', () {
    final bundle = fb.ShaderBundle(
      CompiledShaders.parse(file).toShaderBundle(bundleFormatVersion: 3),
    );
    expect(bundle.formatVersion, 3);
    final shader = bundle.shaders!.single;
    expect(shader.name, 'FlatVertex');
    expect(shader.metalDesktop, isNull);
    expect(shader.vulkan!.shader, [5, 6, 7, 8, 9, 10, 11, 12]);
    final gles = shader.openglEs!;
    expect(gles.entrypoint, 'flat_vertex_main');
    expect(gles.stage, fb.ShaderStage.kVertex);

    final block = gles.uniformStructs!.single;
    expect(block.name, 'FrameInfo');
    expect(block.extRes0, 2);
    expect(block.binding, 2);
    final fields = {for (final field in block.fields!) field.name: field};
    // A 4 by 4 matrix is one element of 64 bytes.
    expect(fields['mvp']!.elementSizeInBytes, 64);
    expect(fields['mvp']!.arrayElements, 0);
    expect(fields['mvp']!.columns, 4);
    // A 3 by 3 matrix is three columns of 12 bytes, each padded to 16.
    expect(fields['normal']!.elementSizeInBytes, 12);
    expect(fields['normal']!.totalSizeInBytes, 48);
    expect(fields['normal']!.arrayElements, 3);
    // A type the bundle compiler does not know carries no shape.
    expect(fields['slots']!.totalSizeInBytes, 32);
    expect(fields['slots']!.arrayElements, 2);
    expect(fields['slots']!.vecSize, 0);
    expect(fields['slots']!.columns, 0);
    expect(fields['slots']!.type, fb.UniformDataType.kUnsignedInt);
    // A lone bool is one byte.
    expect(fields['enabled']!.elementSizeInBytes, 1);
    // The end is padded to the widest member, the 64 byte matrix.
    expect(block.sizeInBytes, 192);

    final texture = gles.uniformTextures!.single;
    expect(texture.name, 'albedo');
    expect(texture.extRes0, 3);

    // Offsets run in location order, whatever order the inputs came in.
    final inputs = {for (final input in gles.inputs!) input.name: input};
    expect(inputs['position']!.offset, 0);
    expect(inputs['uv']!.offset, 12);
    expect(inputs['uv']!.vecSize, 2);
  });
}
