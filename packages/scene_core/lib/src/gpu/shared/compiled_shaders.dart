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
      kind = json['kind']! as String,
      sampled = json['sampled']! as String,
      depth = json['depth']! as bool,
      multisampled = json['multisampled']! as bool;

  final String name;
  final int set;
  final int binding;

  /// `2d`, `2dArray`, `cube`, `cubeArray` or `3d`.
  final String kind;

  /// The scalar type a read gives, `float`, `int` or `uint`.
  final String sampled;
  final bool depth;
  final bool multisampled;
}

/// One shader compiled for one target.
final class CompiledTarget {
  CompiledTarget._(Map<String, Object?> json, Uint8List region)
    : entry = json['entry']! as String,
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
      inputs = [
        for (final value in json['inputs']! as List)
          StageValue._(value as Map<String, Object?>),
      ],
      outputs = [
        for (final value in json['outputs']! as List)
          StageValue._(value as Map<String, Object?>),
      ];

  /// The name the shader's entry point goes by in a bundle.
  final String entry;

  /// The target's code, GLSL ES text for `gles` and SPIR-V for `vulkan`.
  final Uint8List code;
  final List<UniformBlock> blocks;
  final List<SampledTexture> textures;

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
      isFragment = json['stage'] == 'fragment',
      targets = {
        for (final MapEntry(:key, :value)
            in (json['targets']! as Map<String, Object?>).entries)
          key: CompiledTarget._(value! as Map<String, Object?>, region),
      };

  final String name;
  final bool isFragment;

  /// The compiled code and its description by target name, `gles` or
  /// `vulkan`.
  final Map<String, CompiledTarget> targets;
}

/// The shaders in a file scenec wrote.
final class CompiledShaders {
  CompiledShaders._(this.revisions, this.shaders);

  /// The format version this reads.
  static const int formatVersion = 1;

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
    if (version != formatVersion) {
      throw FormatException(
        'Compiled shader format $version, and this reads $formatVersion.',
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

  /// These shaders as a Flutter GPU shader bundle of format
  /// [bundleFormatVersion], holding the `gles` and `vulkan` targets.
  Uint8List toShaderBundle({required int bundleFormatVersion}) =>
      fb.ShaderBundleObjectBuilder(
        formatVersion: bundleFormatVersion,
        shaders: [
          for (final shader in shaders)
            fb.ShaderObjectBuilder(
              name: shader.name,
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
    stage: shader.isFragment
        ? fb.ShaderStage.kFragment
        : fb.ShaderStage.kVertex,
    entrypoint: target.entry,
    shader: target.code,
    uniformStructs: listed([for (final block in target.blocks) _struct(block)]),
    uniformTextures: listed([
      for (final texture in target.textures)
        fb.ShaderUniformTextureObjectBuilder(
          name: texture.name,
          extRes0: texture.binding,
          $set: texture.set,
          binding: texture.binding,
        ),
    ]),
    // A bundle lists inputs for the vertex stage alone.
    inputs: shader.isFragment ? null : listed(_inputs(target.inputs)),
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
      extRes0: block.binding,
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
