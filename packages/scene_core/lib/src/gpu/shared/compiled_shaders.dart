// Reads the file scenec, the engine's own shader compiler, writes, and turns
// it into a shader bundle for the backends that still read those.
//
// The file is the four bytes `SCNC`, a format version, the length of a JSON
// description, the description, then a region of code the description
// points into. `tools/scenec/scenec.cc` documents it.

import 'dart:convert';
import 'dart:typed_data';

import '../web/shader_bundle.dart' as fb;

/// One value a shader stage takes in or puts out.
final class StageValue {
  StageValue._(Map<String, Object?> json)
    : name = json['name']! as String,
      location = json['location']! as int,
      type = json['type']! as String,
      bits = json['bits']! as int,
      components = json['components']! as int,
      columns = json['columns']! as int;

  final String name;
  final int location;

  /// The scalar type, such as `float`, `int` or `uint`.
  final String type;
  final int bits;

  /// How many scalars a column holds.
  final int components;
  final int columns;
}

/// One member of a uniform block or of a struct inside one. Offsets, sizes
/// and strides are in bytes.
final class BlockMember {
  BlockMember._(Map<String, Object?> json)
    : name = json['name']! as String,
      type = json['type']! as String,
      bits = json['bits']! as int,
      components = json['components']! as int,
      columns = json['columns']! as int,
      offset = json['offset']! as int,
      size = json['size']! as int,
      elements = json['elements']! as int,
      arrayStride = json['arrayStride'] as int?,
      matrixStride = json['matrixStride'] as int?,
      structName = json['struct'] as String?,
      members = [
        for (final member in (json['members'] as List?) ?? const [])
          BlockMember._(member as Map<String, Object?>),
      ];

  final String name;

  /// The scalar type, or `struct`.
  final String type;
  final int bits;
  final int components;
  final int columns;
  final int offset;

  /// The bytes the member takes as declared, its whole array included.
  final int size;

  /// The array length, or 0 for a member that is not an array.
  final int elements;
  final int? arrayStride;
  final int? matrixStride;
  final String? structName;

  /// The members of a struct member, and empty otherwise.
  final List<BlockMember> members;
}

/// A uniform block a shader declares.
final class UniformBlock {
  UniformBlock._(Map<String, Object?> json)
    : name = json['name']! as String,
      instance = json['instance']! as String,
      set = json['set']! as int,
      binding = json['binding']! as int,
      index = (json['index'] ?? json['binding'])! as int,
      size = json['size']! as int,
      members = [
        for (final member in json['members']! as List)
          BlockMember._(member as Map<String, Object?>),
      ];

  /// The block's type name.
  final String name;

  /// The name of the block's one instance.
  final String instance;
  final int set;
  final int binding;

  /// Where the target's API binds it, the binding number for `gles` and
  /// `vulkan`, the buffer index for Metal, and the register for `hlsl`.
  final int index;

  /// The block's size as declared, in bytes.
  final int size;
  final List<BlockMember> members;
}

/// A texture a shader samples.
final class SampledTexture {
  SampledTexture._(Map<String, Object?> json)
    : name = json['name']! as String,
      set = json['set']! as int,
      binding = json['binding']! as int,
      index = (json['index'] ?? json['binding'])! as int,
      kind = json['kind']! as String,
      sampled = json['sampled']! as String,
      depth = json['depth']! as bool,
      multisampled = json['multisampled']! as bool;

  final String name;
  final int set;
  final int binding;

  /// Where the target's API binds it, as for [UniformBlock.index]. On
  /// Metal and in HLSL its sampler has the same number.
  final int index;

  /// `2d`, `2dArray`, `cube`, `cubeArray` or `3d`.
  final String kind;

  /// The scalar type a read gives, `float`, `int` or `uint`.
  final String sampled;
  final bool depth;
  final bool multisampled;
}

/// A storage buffer a shader reads or writes.
final class StorageBuffer {
  StorageBuffer._(Map<String, Object?> json)
    : name = json['name']! as String,
      set = json['set']! as int,
      binding = json['binding']! as int,
      index = json['index']! as int,
      access = json['access']! as String,
      size = json['size']! as int,
      arrayStride = json['arrayStride']! as int;

  final String name;
  final int set;
  final int binding;

  /// Where the target's API binds it, as for [UniformBlock.index].
  final int index;

  /// `read`, `write` or `readWrite`.
  final String access;

  /// The bytes before the buffer's trailing array.
  final int size;

  /// The bytes each element of the trailing array adds, or 0 with none.
  final int arrayStride;
}

/// One shader compiled for one target.
final class CompiledTarget {
  CompiledTarget._(Map<String, Object?> json, Uint8List region)
    : _json = json,
      entry = json['entry']! as String,
      code = Uint8List.sublistView(
        region,
        (json['code']! as List)[0] as int,
        ((json['code']! as List)[0] as int) +
            ((json['code']! as List)[1] as int),
      ),
      blocks = [
        for (final block in json['blocks']! as List)
          UniformBlock._(block as Map<String, Object?>),
      ],
      textures = [
        for (final texture in json['textures']! as List)
          SampledTexture._(texture as Map<String, Object?>),
      ],
      storageBuffers = [
        for (final buffer in (json['storageBuffers'] as List?) ?? const [])
          StorageBuffer._(buffer as Map<String, Object?>),
      ],
      workgroup = (json['workgroup'] as List?)?.cast<int>(),
      inputs = [
        for (final value in json['inputs']! as List)
          StageValue._(value as Map<String, Object?>),
      ],
      outputs = [
        for (final value in json['outputs']! as List)
          StageValue._(value as Map<String, Object?>),
      ];

  // What the compiler wrote about this target, kept to write it again.
  final Map<String, Object?> _json;

  /// The name the shader's entry point goes by in a bundle.
  final String entry;

  /// The target's code, SPIR-V for `vulkan` and source text for the others.
  final Uint8List code;
  final List<UniformBlock> blocks;
  final List<SampledTexture> textures;
  final List<StorageBuffer> storageBuffers;

  /// The three sizes of a compute shader's workgroup, and null for the
  /// other stages.
  final List<int>? workgroup;

  /// Vertex attributes for a vertex shader, and what the vertex stage
  /// passes on for a fragment shader.
  final List<StageValue> inputs;

  /// What a vertex shader passes on, and the color outputs of a fragment
  /// shader.
  final List<StageValue> outputs;
}

/// One shader, compiled for each target asked for.
final class CompiledShader {
  CompiledShader._(Map<String, Object?> json, Uint8List region)
    : name = json['name']! as String,
      stage = json['stage']! as String,
      targets = {
        for (final MapEntry(:key, :value)
            in (json['targets']! as Map<String, Object?>).entries)
          key: CompiledTarget._(value! as Map<String, Object?>, region),
      };

  final String name;

  /// `vertex`, `fragment` or `compute`.
  final String stage;

  bool get isFragment => stage == 'fragment';

  /// The compiled code and its description by target name, `gles`,
  /// `vulkan`, `metal`, `metal-ios` or `hlsl`.
  final Map<String, CompiledTarget> targets;
}

/// The shaders in a file scenec wrote.
final class CompiledShaders {
  CompiledShaders._(this.revisions, this.shaders);

  /// The newest format version this reads. Older ones read too.
  static const int formatVersion = 2;

  /// Reads [bytes]. Throws a [FormatException] for anything else.
  factory CompiledShaders.parse(Uint8List bytes) {
    if (bytes.length < 12 ||
        bytes[0] != 0x53 ||
        bytes[1] != 0x43 ||
        bytes[2] != 0x4E ||
        bytes[3] != 0x43) {
      throw const FormatException('Not a compiled shader file.');
    }
    final header = ByteData.sublistView(bytes);
    final version = header.getUint32(4, Endian.little);
    if (version < 1 || version > formatVersion) {
      throw FormatException(
        'Compiled shader format $version, and this reads up to '
        '$formatVersion.',
      );
    }
    final length = header.getUint32(8, Endian.little);
    if (12 + length > bytes.length) {
      throw const FormatException('The compiled shader file is cut short.');
    }
    final json =
        jsonDecode(utf8.decode(Uint8List.sublistView(bytes, 12, 12 + length)))
            as Map<String, Object?>;
    final region = Uint8List.sublistView(bytes, 12 + length);
    return CompiledShaders._(json['revisions']! as String, [
      for (final shader in json['shaders']! as List)
        CompiledShader._(shader as Map<String, Object?>, region),
    ]);
  }

  /// The revisions of the libraries the compiler was built from, a name and
  /// a commit on each line.
  final String revisions;
  final List<CompiledShader> shaders;

  /// Whether [bytes] are a file scenec wrote, as opposed to a shader bundle.
  static bool isCompiledShaders(Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes[0] == 0x53 &&
      bytes[1] == 0x43 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x43;

  /// These shaders as a file of their own holding only [targets], for a
  /// platform that reads one or two of them. A shader with none of
  /// [targets] stays listed, with no code.
  Uint8List encode({required Set<String> targets}) {
    final code = BytesBuilder(copy: false);
    final description = {
      'format': formatVersion,
      'revisions': revisions,
      'shaders': [
        for (final shader in shaders)
          {
            'name': shader.name,
            'stage': shader.stage,
            'targets': {
              for (final MapEntry(:key, :value) in shader.targets.entries)
                if (targets.contains(key))
                  key: () {
                    final offset = code.length;
                    code.add(value.code);
                    return {
                      ...value._json,
                      'code': [offset, value.code.length],
                    };
                  }(),
            },
          },
      ],
    };
    final json = utf8.encode(jsonEncode(description));
    final header = ByteData(12)
      ..setUint32(0, 0x434E4353, Endian.little)
      ..setUint32(4, formatVersion, Endian.little)
      ..setUint32(8, json.length, Endian.little);
    return (BytesBuilder(copy: false)
          ..add(header.buffer.asUint8List())
          ..add(json)
          ..add(code.takeBytes()))
        .toBytes();
  }

  /// One target of every shader in the terms of a shader bundle, by shader
  /// name, for a reader written against bundles. A shader with no [target]
  /// is left out. A resource's `extRes0` is where the target binds it.
  Map<String, fb.BackendShader> bundleEntries(String target) {
    // A bundle has no slot for some targets, so the entries ride in one
    // that exists and are read straight back out.
    final bundle = fb.ShaderBundle(
      fb.ShaderBundleObjectBuilder(
        formatVersion: fb.ShaderBundleFormatVersion.kVersion.value,
        shaders: [
          for (final shader in shaders)
            if (shader.targets[target] case final compiled?)
              fb.ShaderObjectBuilder(
                name: shader.name,
                vulkan: _backend(shader, compiled),
              ),
        ],
      ).toBytes('IPSB'),
    );
    return {
      for (final shader in bundle.shaders ?? const <fb.Shader>[])
        if ((shader.name, shader.vulkan) case (final name?, final entry?))
          name: entry,
    };
  }

  /// These shaders as a Flutter GPU shader bundle of format
  /// [bundleFormatVersion], holding every target compiled but `hlsl`, which
  /// a bundle has no place for.
  Uint8List toShaderBundle({required int bundleFormatVersion}) =>
      fb.ShaderBundleObjectBuilder(
        formatVersion: bundleFormatVersion,
        shaders: [
          for (final shader in shaders)
            fb.ShaderObjectBuilder(
              name: shader.name,
              metalIos: _backend(shader, shader.targets['metal-ios']),
              metalDesktop: _backend(shader, shader.targets['metal']),
              openglEs: _backend(shader, shader.targets['gles']),
              vulkan: _backend(shader, shader.targets['vulkan']),
            ),
        ],
      ).toBytes('IPSB');
}

fb.BackendShaderObjectBuilder? _backend(
  CompiledShader shader,
  CompiledTarget? target,
) {
  if (target == null) return null;
  // The bundle compiler leaves an empty list out, and so does this, so the
  // two write the same bytes.
  List<T>? listed<T>(List<T> list) => list.isEmpty ? null : list;
  return fb.BackendShaderObjectBuilder(
    stage: switch (shader.stage) {
      'fragment' => fb.ShaderStage.kFragment,
      'compute' => fb.ShaderStage.kCompute,
      _ => fb.ShaderStage.kVertex,
    },
    entrypoint: target.entry,
    shader: target.code,
    uniformStructs: listed([for (final block in target.blocks) _struct(block)]),
    uniformTextures: listed([
      for (final texture in target.textures)
        fb.ShaderUniformTextureObjectBuilder(
          name: texture.name,
          extRes0: texture.index,
          $set: texture.set,
          binding: texture.binding,
        ),
    ]),
    // A bundle lists inputs for the vertex stage alone.
    inputs: shader.stage == 'vertex' ? listed(_inputs(target.inputs)) : null,
    storageBuffers: listed([
      for (final buffer in target.storageBuffers)
        fb.ShaderStorageBufferObjectBuilder(
          name: buffer.name,
          extRes0: buffer.index,
          $set: buffer.set,
          binding: buffer.binding,
          access: switch (buffer.access) {
            'read' => fb.ShaderResourceAccess.kReadOnly,
            'write' => fb.ShaderResourceAccess.kWriteOnly,
            _ => fb.ShaderResourceAccess.kReadWrite,
          },
          sizeInBytes: buffer.size,
          runtimeArrayStride: buffer.arrayStride,
        ),
    ]),
    workgroupSize: switch (target.workgroup) {
      [final x, final y, final z] => fb.WorkgroupSizeObjectBuilder(
        x: x,
        y: y,
        z: z,
      ),
      _ => null,
    },
  );
}

/// The shape a bundle gives one member. A bundle counts a 2 by 2 or 3 by 3
/// matrix as an array of its columns, each padded to 16 bytes, and names
/// the component and column counts only of the types its compiler knows.
({int elementSize, int totalSize, int arrayElements, int vecSize, int columns})
bundleMemberShape(BlockMember member) {
  final count = member.elements == 0 ? 1 : member.elements;
  final isFloat = member.type == 'float' && member.bits == 32;
  final square = member.columns == member.components;
  if (isFloat && square && (member.columns == 2 || member.columns == 3)) {
    final columns = count * member.columns;
    return (
      elementSize: member.components * 4,
      totalSize: 16 * columns,
      arrayElements: columns,
      vecSize: member.components,
      columns: member.columns,
    );
  }
  final isScalar =
      member.columns == 1 &&
      member.components == 1 &&
      const {'bool', 'float', 'half', 'int', 'uint'}.contains(member.type);
  final isVector =
      member.columns == 1 &&
      member.components > 1 &&
      (isFloat ||
          member.type == 'half' ||
          // Of the integer vectors only the two component ones.
          (member.bits == 32 &&
              member.components == 2 &&
              (member.type == 'int' || member.type == 'uint')));
  final known = isScalar || isVector || (isFloat && square);
  final elementSize = switch (member.type) {
    'struct' => bundleStructSize(member.members),
    // A lone bool is sized as the compiler's host sizes one.
    'bool' when isScalar => 1,
    _ => member.bits ~/ 8 * member.components * member.columns,
  };
  // A stride only counts for an array of more than one element.
  final stride = count > 1 ? (member.arrayStride ?? elementSize) : elementSize;
  return (
    elementSize: elementSize,
    totalSize: stride * count,
    arrayElements: member.elements,
    vecSize: known ? member.components : 0,
    columns: known ? member.columns : 0,
  );
}

/// The size a bundle gives a struct with [members], which pads its end to
/// the size of its widest member.
int bundleStructSize(List<BlockMember> members) {
  var end = 0;
  var widest = 0;
  for (final member in members) {
    end = member.offset + bundleMemberShape(member).totalSize;
    final width = member.bits ~/ 8 * member.columns * member.components;
    if (width > widest) widest = width;
  }
  if (widest > 0 && end % widest != 0) end += widest - end % widest;
  return end;
}

fb.ShaderUniformStructObjectBuilder _struct(UniformBlock block) =>
    fb.ShaderUniformStructObjectBuilder(
      name: block.name,
      extRes0: block.index,
      $set: block.set,
      binding: block.binding,
      sizeInBytes: bundleStructSize(block.members),
      fields: [
        for (final member in block.members)
          () {
            final shape = bundleMemberShape(member);
            return fb.ShaderUniformStructFieldObjectBuilder(
              name: member.name,
              type: _uniformTypes[member.type] ?? fb.UniformDataType.kFloat,
              offsetInBytes: member.offset,
              elementSizeInBytes: shape.elementSize,
              totalSizeInBytes: shape.totalSize,
              arrayElements: shape.arrayElements,
              vecSize: shape.vecSize,
              columns: shape.columns,
            );
          }(),
      ],
    );

// A bundle gives each input the byte offset of its location among the
// others, each location sized by its scalar width and component count.
List<fb.ShaderInputObjectBuilder> _inputs(List<StageValue> inputs) {
  final sizes = List<int>.filled(inputs.length, 0);
  for (final input in inputs) {
    final slot = input.location < inputs.length ? input.location : 0;
    sizes[slot] = input.bits * input.components ~/ 8;
  }
  final offsets = List<int>.filled(inputs.length, 0);
  for (var i = 1; i < inputs.length; i++) {
    offsets[i] = offsets[i - 1] + sizes[i - 1];
  }
  return [
    for (final input in inputs)
      fb.ShaderInputObjectBuilder(
        name: input.name,
        location: input.location,
        $set: 0,
        binding: 0,
        type: _inputTypes[input.type] ?? fb.InputDataType.kFloat,
        bitWidth: input.bits,
        vecSize: input.components,
        columns: input.columns,
        offset: input.location < offsets.length ? offsets[input.location] : 0,
      ),
  ];
}

const Map<String, fb.UniformDataType> _uniformTypes = {
  'bool': fb.UniformDataType.kBoolean,
  'int8': fb.UniformDataType.kSignedByte,
  'uint8': fb.UniformDataType.kUnsignedByte,
  'int16': fb.UniformDataType.kSignedShort,
  'uint16': fb.UniformDataType.kUnsignedShort,
  'int': fb.UniformDataType.kSignedInt,
  'uint': fb.UniformDataType.kUnsignedInt,
  'int64': fb.UniformDataType.kSignedInt64,
  'uint64': fb.UniformDataType.kUnsignedInt64,
  'half': fb.UniformDataType.kHalfFloat,
  'float': fb.UniformDataType.kFloat,
  'double': fb.UniformDataType.kDouble,
};

const Map<String, fb.InputDataType> _inputTypes = {
  'bool': fb.InputDataType.kBoolean,
  'int8': fb.InputDataType.kSignedByte,
  'uint8': fb.InputDataType.kUnsignedByte,
  'int16': fb.InputDataType.kSignedShort,
  'uint16': fb.InputDataType.kUnsignedShort,
  'int': fb.InputDataType.kSignedInt,
  'uint': fb.InputDataType.kUnsignedInt,
  'int64': fb.InputDataType.kSignedInt64,
  'uint64': fb.InputDataType.kUnsignedInt64,
  'float': fb.InputDataType.kFloat,
  'double': fb.InputDataType.kDouble,
};
