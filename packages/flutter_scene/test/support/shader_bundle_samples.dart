// Shader bundles built through the bundle builders, and a text dump of every
// field a bundle holds. Shared by the wire format tests, so it stays free of
// dart:io and of integers a browser cannot hold.
import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

final Uint32List _crcTable = () {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    table[n] = c;
  }
  return table;
}();

/// The CRC-32 of [bytes], the same on the VM and in a browser.
int crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

String _hex(int value) => value.toRadixString(16).padLeft(8, '0');

/// Every field of [bundle] as text, one per line. A byte vector is its length
/// and CRC-32.
String dumpShaderBundle(fb.ShaderBundle bundle) {
  final out = StringBuffer();
  void line(int depth, String text) => out.writeln('${'  ' * depth}$text');
  String string(String? value) => value == null ? 'null' : jsonEncode(value);

  void backend(String label, fb.BackendShader? backend) {
    if (backend == null) {
      line(2, '$label: null');
      return;
    }
    line(2, '$label:');
    line(3, 'stage: ${backend.stage.value}');
    line(3, 'entrypoint: ${string(backend.entrypoint)}');

    final inputs = backend.inputs;
    line(3, 'inputs: ${inputs?.length}');
    for (final input in inputs ?? const <fb.ShaderInput>[]) {
      line(
        4,
        'input name=${string(input.name)} location=${input.location} '
        'set=${input.$set} binding=${input.binding} type=${input.type.value} '
        'bit_width=${input.bitWidth} vec_size=${input.vecSize} '
        'columns=${input.columns} offset=${input.offset}',
      );
    }

    final structs = backend.uniformStructs;
    line(3, 'uniform_structs: ${structs?.length}');
    for (final struct in structs ?? const <fb.ShaderUniformStruct>[]) {
      line(
        4,
        'struct name=${string(struct.name)} ext_res_0=${struct.extRes0} '
        'set=${struct.$set} binding=${struct.binding} '
        'size_in_bytes=${struct.sizeInBytes} fields=${struct.fields?.length}',
      );
      for (final field
          in struct.fields ?? const <fb.ShaderUniformStructField>[]) {
        line(
          5,
          'field name=${string(field.name)} type=${field.type.value} '
          'offset_in_bytes=${field.offsetInBytes} '
          'element_size_in_bytes=${field.elementSizeInBytes} '
          'total_size_in_bytes=${field.totalSizeInBytes} '
          'array_elements=${field.arrayElements} vec_size=${field.vecSize} '
          'columns=${field.columns}',
        );
      }
    }

    final textures = backend.uniformTextures;
    line(3, 'uniform_textures: ${textures?.length}');
    for (final texture in textures ?? const <fb.ShaderUniformTexture>[]) {
      line(
        4,
        'texture name=${string(texture.name)} ext_res_0=${texture.extRes0} '
        'set=${texture.$set} binding=${texture.binding}',
      );
    }

    final shader = backend.shader;
    line(
      3,
      shader == null
          ? 'shader: null'
          : 'shader: ${shader.length} bytes crc32=${_hex(crc32(shader))}',
    );

    final buffers = backend.storageBuffers;
    line(3, 'storage_buffers: ${buffers?.length}');
    for (final buffer in buffers ?? const <fb.ShaderStorageBuffer>[]) {
      line(
        4,
        'buffer name=${string(buffer.name)} ext_res_0=${buffer.extRes0} '
        'set=${buffer.$set} binding=${buffer.binding} '
        'access=${buffer.access.value} size_in_bytes=${buffer.sizeInBytes} '
        'runtime_array_stride=${buffer.runtimeArrayStride}',
      );
    }

    final size = backend.workgroupSize;
    line(
      3,
      size == null
          ? 'workgroup_size: null'
          : 'workgroup_size: ${size.x} ${size.y} ${size.z}',
    );
  }

  line(0, 'format_version: ${bundle.formatVersion}');
  final shaders = bundle.shaders;
  line(0, 'shaders: ${shaders?.length}');
  for (final shader in shaders ?? const <fb.Shader>[]) {
    line(1, 'shader name=${string(shader.name)}');
    backend('metal_ios', shader.metalIos);
    backend('metal_desktop', shader.metalDesktop);
    backend('opengl_es', shader.openglEs);
    backend('opengl_desktop', shader.openglDesktop);
    backend('vulkan', shader.vulkan);
  }
  return out.toString();
}

/// Bytes that differ along [length] and with [seed].
List<int> _blob(int length, int seed) => [
  for (var i = 0; i < length; i++) (i * 31 + seed * 17 + (i >> 5)) & 0xFF,
];

final _inputTypes = [
  for (var value = 0; value <= 10; value++) fb.InputDataType.fromValue(value),
];
final _uniformTypes = [
  for (var value = 0; value <= 12; value++) fb.UniformDataType.fromValue(value),
];
final _accesses = [
  for (var value = 0; value <= 2; value++)
    fb.ShaderResourceAccess.fromValue(value),
];

fb.BackendShaderObjectBuilder _vertexBackend(int seed) =>
    fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kVertex,
      entrypoint: 'wire_vertex_main',
      inputs: [
        // Every input type, with widths past 32 bits in the 64-bit fields.
        for (final type in _inputTypes)
          fb.ShaderInputObjectBuilder(
            name: 'input_${type.value}',
            location: type.value,
            $set: seed,
            binding: type.value * 3,
            type: type,
            bitWidth: 8 << (type.value % 4),
            vecSize: 1 + type.value % 4,
            columns: 1 + type.value % 3,
            offset: type.value * 0x10000000 + seed,
          ),
        // Zeros are written, absent fields are not.
        fb.ShaderInputObjectBuilder(
          name: '',
          location: 0,
          $set: 0,
          binding: 0,
          type: fb.InputDataType.kBoolean,
          bitWidth: 0,
          vecSize: 0,
          columns: 0,
          offset: 0,
        ),
        fb.ShaderInputObjectBuilder(),
        fb.ShaderInputObjectBuilder(
          location: 0xFFFFFFFF,
          bitWidth: 0x100000001,
          offset: 9007199254740991,
        ),
      ],
      uniformStructs: [
        fb.ShaderUniformStructObjectBuilder(
          name: 'FrameInfo',
          extRes0: seed,
          $set: 1,
          binding: 2,
          sizeInBytes: 0x123456789A,
          fields: [
            for (final type in _uniformTypes)
              fb.ShaderUniformStructFieldObjectBuilder(
                name: 'field_${type.value}',
                type: type,
                offsetInBytes: type.value * 16,
                elementSizeInBytes: 4 << (type.value % 3),
                totalSizeInBytes: 64 + type.value,
                arrayElements: type.value % 5,
                vecSize: 1 + type.value % 4,
                columns: 1 + type.value % 4,
              ),
            fb.ShaderUniformStructFieldObjectBuilder(),
          ],
        ),
        fb.ShaderUniformStructObjectBuilder(name: 'Empty', fields: []),
        fb.ShaderUniformStructObjectBuilder(),
      ],
      uniformTextures: [
        fb.ShaderUniformTextureObjectBuilder(
          name: 'albedo',
          extRes0: 7,
          $set: 0,
          binding: 3,
        ),
        fb.ShaderUniformTextureObjectBuilder(name: 'détail_纹理_🙂'),
        fb.ShaderUniformTextureObjectBuilder(),
      ],
      shader: _blob(301, seed),
    );

fb.BackendShaderObjectBuilder _computeBackend(int seed) =>
    fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kCompute,
      entrypoint: 'main',
      inputs: [],
      uniformStructs: [],
      uniformTextures: [],
      shader: _blob(64 + seed, seed),
      storageBuffers: [
        for (final access in _accesses)
          fb.ShaderStorageBufferObjectBuilder(
            name: 'buffer_${access.value}',
            extRes0: access.value,
            $set: seed,
            binding: access.value + 1,
            access: access,
            sizeInBytes: 16 * access.value,
            runtimeArrayStride: 4 << access.value,
          ),
        fb.ShaderStorageBufferObjectBuilder(),
      ],
      workgroupSize: fb.WorkgroupSizeObjectBuilder(
        x: 64,
        y: seed,
        z: 0xFFFFFFFF,
      ),
    );

List<fb.ShaderObjectBuilder> _allFieldShaders() => [
  fb.ShaderObjectBuilder(
    name: 'WireVertex',
    metalIos: _vertexBackend(1),
    metalDesktop: fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kVertex,
      inputs: [fb.ShaderInputObjectBuilder(name: 'position', vecSize: 3)],
      shader: _blob(7, 2),
    ),
    openglEs: fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kVertex,
      entrypoint: 'main',
      uniformStructs: [
        fb.ShaderUniformStructObjectBuilder(name: 'FrameInfo', sizeInBytes: 64),
      ],
      shader: _blob(11, 3),
    ),
    openglDesktop: fb.BackendShaderObjectBuilder(shader: []),
    vulkan: _vertexBackend(5),
  ),
  fb.ShaderObjectBuilder(
    name: 'WireFragment',
    openglEs: fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kFragment,
      entrypoint: 'main',
      shader: utf8.encode('void main() {}\n'),
    ),
    vulkan: fb.BackendShaderObjectBuilder(stage: fb.ShaderStage.kFragment),
  ),
  fb.ShaderObjectBuilder(
    name: 'WireKernel',
    metalDesktop: _computeBackend(1),
    vulkan: _computeBackend(2),
  ),
  fb.ShaderObjectBuilder(metalIos: fb.BackendShaderObjectBuilder()),
  fb.ShaderObjectBuilder(),
];

List<fb.ShaderObjectBuilder> _namedShaders() => [
  for (final name in ['', 'a', 'ab', 'abc', 'abcd', 'abcde', 'é', '纹理', '🙂'])
    fb.ShaderObjectBuilder(name: name),
];

List<fb.ShaderObjectBuilder> _sharedShaders() {
  // One builder under several parents is written once.
  final input = fb.ShaderInputObjectBuilder(name: 'position', location: 0);
  final texture = fb.ShaderUniformTextureObjectBuilder(name: 'shared');
  final backend = fb.BackendShaderObjectBuilder(
    stage: fb.ShaderStage.kVertex,
    entrypoint: 'main',
    inputs: [input, input, input],
    uniformTextures: [texture, texture],
    shader: _blob(40, 9),
  );
  final shader = fb.ShaderObjectBuilder(
    name: 'Shared',
    metalIos: backend,
    metalDesktop: backend,
    openglEs: fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kVertex,
      inputs: [input],
      uniformTextures: [texture],
    ),
    vulkan: backend,
  );
  return [shader, shader];
}

List<fb.ShaderObjectBuilder> _alignmentShaders() => [
  // Each length of string and byte vector lands on a different padding.
  for (var length = 0; length < 10; length++)
    fb.ShaderObjectBuilder(
      name: 'n' * length,
      openglEs: fb.BackendShaderObjectBuilder(
        stage: fb.ShaderStage.kFragment,
        entrypoint: 'e' * (9 - length),
        shader: _blob(length, length),
      ),
      vulkan: fb.BackendShaderObjectBuilder(
        entrypoint: 'é' * length,
        shader: _blob(length + 13, length),
        workgroupSize: fb.WorkgroupSizeObjectBuilder(x: length, y: 2, z: 3),
      ),
    ),
];

List<fb.ShaderObjectBuilder> _longStringShaders() => [
  fb.ShaderObjectBuilder(
    name: 'long_${'x' * 3000}',
    metalDesktop: fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kFragment,
      entrypoint: '纹理🙂é' * 400,
      uniformTextures: [
        fb.ShaderUniformTextureObjectBuilder(name: 'y' * 1021, binding: 1),
        fb.ShaderUniformTextureObjectBuilder(name: 'z' * 1024, binding: 2),
      ],
      shader: _blob(2049, 3),
    ),
  ),
];

/// Enough data to grow the builder's buffer many times over.
List<fb.ShaderObjectBuilder> _bulkShaders() => [
  for (var i = 0; i < 48; i++)
    fb.ShaderObjectBuilder(
      name: 'Bulk$i',
      metalDesktop: fb.BackendShaderObjectBuilder(
        stage: fb.ShaderStage.fromValue(i % 3),
        entrypoint: 'main$i',
        inputs: [
          for (var j = 0; j < i % 7; j++)
            fb.ShaderInputObjectBuilder(name: 'in$j', location: j, offset: i),
        ],
        shader: _blob(1500 + i * 37, i),
      ),
      vulkan: fb.BackendShaderObjectBuilder(
        stage: fb.ShaderStage.fromValue(i % 3),
        entrypoint: 'main',
        shader: _blob(2000 - i * 11, i + 100),
      ),
    ),
];

/// The format version every sample is written with.
const int _version = 3;

/// Bundles built through the builders, by fixture name. Each call builds its
/// bundle afresh.
final Map<String, Uint8List Function()> shaderBundleSamples = {
  'built_empty_table': () => fb.ShaderBundleObjectBuilder().toBytes(),
  'built_no_shaders': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: [],
  ).toBytes('IPSB'),
  'built_version_only': () =>
      fb.ShaderBundleObjectBuilder(formatVersion: _version).toBytes(),
  'built_names': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: _namedShaders(),
  ).toBytes(),
  'built_names_identified': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: _namedShaders(),
  ).toBytes('IPSB'),
  'built_all_fields': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: _allFieldShaders(),
  ).toBytes('IPSB'),
  'built_compute_unidentified': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: [
      fb.ShaderObjectBuilder(name: 'Kernel', vulkan: _computeBackend(3)),
    ],
  ).toBytes(),
  'built_shared_builders': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: _sharedShaders(),
  ).toBytes('IPSB'),
  'built_alignment': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: _alignmentShaders(),
  ).toBytes('IPSB'),
  'built_long_strings': () => fb.ShaderBundleObjectBuilder(
    formatVersion: _version,
    shaders: _longStringShaders(),
  ).toBytes('IPSB'),
};

/// A bundle too large to keep as a fixture, pinned by its length and CRC-32.
Uint8List buildBulkShaderBundle() => fb.ShaderBundleObjectBuilder(
  formatVersion: _version,
  shaders: _bulkShaders(),
).toBytes('IPSB');

/// The length and CRC-32 of [buildBulkShaderBundle]. Rewriting the fixtures
/// prints the pair to put here.
const (int, int) bulkShaderBundleDigest = (213728, 0x83ae13d7);
