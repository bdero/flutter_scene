// Readers and builders for Flutter GPU's shader bundle, a FlatBuffers file
// with the identifier `IPSB`. The shader compiler writes one and the engine
// reads it, and so do the web backends here.
//
// The tables, the order of their fields and the enum values mirror the
// engine's schema, impeller/shader_bundle/shader_bundle.fbs. A field's index
// below is its index there, so a field added to the schema goes at the end of
// its table here too.
//
// The schema's 64-bit fields (locations, bindings, sizes) are read as their
// low 32 bits, which a browser can hold exactly, and written whole.
// TODO(shader-bundle-u64): read the high half as well if a 64-bit field ever
// carries more than 32 bits.

import 'dart:typed_data';

import 'flat_buffer.dart';

T _enumOf<T extends Enum>(List<T> values, int value) {
  if (value >= 0 && value < values.length) return values[value];
  throw FormatException('$value is not one of $values.');
}

enum ShaderBundleFormatVersion {
  kVersion(3);

  const ShaderBundleFormatVersion(this.value);

  final int value;
}

enum ShaderStage {
  kVertex,
  kFragment,
  kCompute;

  /// The stage a bundle stores as [value].
  factory ShaderStage.fromValue(int value) => _enumOf(values, value);

  int get value => index;
}

enum InputDataType {
  kBoolean,
  kSignedByte,
  kUnsignedByte,
  kSignedShort,
  kUnsignedShort,
  kSignedInt,
  kUnsignedInt,
  kSignedInt64,
  kUnsignedInt64,
  kFloat,
  kDouble;

  /// The type a bundle stores as [value].
  factory InputDataType.fromValue(int value) => _enumOf(values, value);

  int get value => index;
}

enum UniformDataType {
  kBoolean,
  kSignedByte,
  kUnsignedByte,
  kSignedShort,
  kUnsignedShort,
  kSignedInt,
  kUnsignedInt,
  kSignedInt64,
  kUnsignedInt64,
  kHalfFloat,
  kFloat,
  kDouble,
  kSampledImage;

  /// The type a bundle stores as [value].
  factory UniformDataType.fromValue(int value) => _enumOf(values, value);

  int get value => index;
}

enum ShaderResourceAccess {
  kReadWrite,
  kReadOnly,
  kWriteOnly;

  /// The access a bundle stores as [value].
  factory ShaderResourceAccess.fromValue(int value) => _enumOf(values, value);

  int get value => index;
}

/// A vertex attribute.
class ShaderInput {
  ShaderInput._(this._table);

  final FlatTable _table;

  String? get name => _table.string(0);
  int get location => _table.uint64Low(1);
  int get $set => _table.uint64Low(2);
  int get binding => _table.uint64Low(3);
  InputDataType get type => InputDataType.fromValue(_table.uint32(4));
  int get bitWidth => _table.uint64Low(5);
  int get vecSize => _table.uint64Low(6);
  int get columns => _table.uint64Low(7);
  int get offset => _table.uint64Low(8);
}

/// A member of a uniform block.
class ShaderUniformStructField {
  ShaderUniformStructField._(this._table);

  final FlatTable _table;

  String? get name => _table.string(0);
  UniformDataType get type => UniformDataType.fromValue(_table.uint32(1));
  int get offsetInBytes => _table.uint64Low(2);
  int get elementSizeInBytes => _table.uint64Low(3);
  int get totalSizeInBytes => _table.uint64Low(4);
  int get arrayElements => _table.uint64Low(5);
  int get vecSize => _table.uint64Low(6);
  int get columns => _table.uint64Low(7);
}

/// A uniform block.
class ShaderUniformStruct {
  ShaderUniformStruct._(this._table);

  final FlatTable _table;

  String? get name => _table.string(0);
  int get extRes0 => _table.uint64Low(1);
  int get $set => _table.uint64Low(2);
  int get binding => _table.uint64Low(3);
  int get sizeInBytes => _table.uint64Low(4);
  List<ShaderUniformStructField>? get fields =>
      _table.tables(5, ShaderUniformStructField._);
}

/// A sampler.
class ShaderUniformTexture {
  ShaderUniformTexture._(this._table);

  final FlatTable _table;

  String? get name => _table.string(0);
  int get extRes0 => _table.uint64Low(1);
  int get $set => _table.uint64Low(2);
  int get binding => _table.uint64Low(3);
}

/// A storage buffer of a compute shader.
class ShaderStorageBuffer {
  ShaderStorageBuffer._(this._table);

  final FlatTable _table;

  String? get name => _table.string(0);
  int get extRes0 => _table.uint64Low(1);
  int get $set => _table.uint64Low(2);
  int get binding => _table.uint64Low(3);
  ShaderResourceAccess get access =>
      ShaderResourceAccess.fromValue(_table.int8(4));
  int get sizeInBytes => _table.uint64Low(5);
  int get runtimeArrayStride => _table.uint64Low(6);
}

/// The local group size of a compute shader, a struct of three 32-bit counts.
class WorkgroupSize {
  WorkgroupSize._(this._buffer, this._offset);

  static const int _size = 12;

  final FlatBuffer _buffer;
  final int _offset;

  int get x => _buffer.uint32(_offset);
  int get y => _buffer.uint32(_offset + 4);
  int get z => _buffer.uint32(_offset + 8);
}

/// One shader compiled for one backend, with its reflection data.
class BackendShader {
  BackendShader._(this._table);

  final FlatTable _table;

  ShaderStage get stage => ShaderStage.fromValue(_table.int8(0));
  String? get entrypoint => _table.string(1);
  List<ShaderInput>? get inputs => _table.tables(2, ShaderInput._);
  List<ShaderUniformStruct>? get uniformStructs =>
      _table.tables(3, ShaderUniformStruct._);
  List<ShaderUniformTexture>? get uniformTextures =>
      _table.tables(4, ShaderUniformTexture._);

  /// The compiled shader, source text or a binary by backend.
  List<int>? get shader => _table.bytes(5);
  List<ShaderStorageBuffer>? get storageBuffers =>
      _table.tables(6, ShaderStorageBuffer._);
  WorkgroupSize? get workgroupSize {
    final offset = _table.struct(7, WorkgroupSize._size);
    return offset == null ? null : WorkgroupSize._(_table.buffer, offset);
  }
}

/// A named shader, with an entry for each backend it was compiled for.
class Shader {
  Shader._(this._table);

  final FlatTable _table;

  BackendShader? _backend(int field) {
    final table = _table.table(field);
    return table == null ? null : BackendShader._(table);
  }

  String? get name => _table.string(0);
  BackendShader? get metalIos => _backend(1);
  BackendShader? get metalDesktop => _backend(2);
  BackendShader? get openglEs => _backend(3);
  BackendShader? get openglDesktop => _backend(4);
  BackendShader? get vulkan => _backend(5);
}

/// The root of a shader bundle file.
class ShaderBundle {
  /// Reads the bundle in [bytes], in place when they are a [Uint8List].
  ///
  /// Throws a [FormatException] here or from a getter when [bytes] are not a
  /// whole bundle.
  factory ShaderBundle(List<int> bytes) =>
      ShaderBundle._(FlatBuffer(bytes).root);

  ShaderBundle._(this._table);

  final FlatTable _table;

  List<Shader>? get shaders => _table.tables(0, Shader._);
  int get formatVersion => _table.uint32(1);
}

/// Builds one table of a bundle.
///
/// A builder placed under several parents is written once and shared.
abstract class _TableBuilder {
  FlatBufferBuilder? _writtenTo;
  int _position = 0;

  /// Writes the table and everything under it, and returns its position.
  int _write(FlatBufferBuilder builder);

  int _positionIn(FlatBufferBuilder builder) {
    if (identical(_writtenTo, builder)) return _position;
    _position = _write(builder);
    _writtenTo = builder;
    return _position;
  }

  /// The table as the root of a buffer of its own, marked with
  /// [fileIdentifier] when given.
  Uint8List toBytes([String? fileIdentifier]) {
    final builder = FlatBufferBuilder();
    return builder.finish(_write(builder), fileIdentifier);
  }
}

int? _string(FlatBufferBuilder builder, String? value) =>
    value == null ? null : builder.writeString(value);

int? _tables(FlatBufferBuilder builder, List<_TableBuilder>? tables) {
  if (tables == null) return null;
  return builder.writeOffsets([
    for (final table in tables) table._positionIn(builder),
  ]);
}

class ShaderInputObjectBuilder extends _TableBuilder {
  ShaderInputObjectBuilder({
    this.name,
    this.location,
    this.$set,
    this.binding,
    this.type,
    this.bitWidth,
    this.vecSize,
    this.columns,
    this.offset,
  });

  final String? name;
  final int? location;
  final int? $set;
  final int? binding;
  final InputDataType? type;
  final int? bitWidth;
  final int? vecSize;
  final int? columns;
  final int? offset;

  @override
  int _write(FlatBufferBuilder builder) {
    final nameOffset = _string(builder, name);
    builder
      ..startTable(9)
      ..addOffset(0, nameOffset)
      ..addUint64(1, location)
      ..addUint64(2, $set)
      ..addUint64(3, binding)
      ..addUint32(4, type?.value)
      ..addUint64(5, bitWidth)
      ..addUint64(6, vecSize)
      ..addUint64(7, columns)
      ..addUint64(8, offset);
    return builder.endTable();
  }
}

class ShaderUniformStructFieldObjectBuilder extends _TableBuilder {
  ShaderUniformStructFieldObjectBuilder({
    this.name,
    this.type,
    this.offsetInBytes,
    this.elementSizeInBytes,
    this.totalSizeInBytes,
    this.arrayElements,
    this.vecSize,
    this.columns,
  });

  final String? name;
  final UniformDataType? type;
  final int? offsetInBytes;
  final int? elementSizeInBytes;
  final int? totalSizeInBytes;
  final int? arrayElements;
  final int? vecSize;
  final int? columns;

  @override
  int _write(FlatBufferBuilder builder) {
    final nameOffset = _string(builder, name);
    builder
      ..startTable(8)
      ..addOffset(0, nameOffset)
      ..addUint32(1, type?.value)
      ..addUint64(2, offsetInBytes)
      ..addUint64(3, elementSizeInBytes)
      ..addUint64(4, totalSizeInBytes)
      ..addUint64(5, arrayElements)
      ..addUint64(6, vecSize)
      ..addUint64(7, columns);
    return builder.endTable();
  }
}

class ShaderUniformStructObjectBuilder extends _TableBuilder {
  ShaderUniformStructObjectBuilder({
    this.name,
    this.extRes0,
    this.$set,
    this.binding,
    this.sizeInBytes,
    this.fields,
  });

  final String? name;
  final int? extRes0;
  final int? $set;
  final int? binding;
  final int? sizeInBytes;
  final List<ShaderUniformStructFieldObjectBuilder>? fields;

  @override
  int _write(FlatBufferBuilder builder) {
    final nameOffset = _string(builder, name);
    final fieldsOffset = _tables(builder, fields);
    builder
      ..startTable(6)
      ..addOffset(0, nameOffset)
      ..addUint64(1, extRes0)
      ..addUint64(2, $set)
      ..addUint64(3, binding)
      ..addUint64(4, sizeInBytes)
      ..addOffset(5, fieldsOffset);
    return builder.endTable();
  }
}

class ShaderUniformTextureObjectBuilder extends _TableBuilder {
  ShaderUniformTextureObjectBuilder({
    this.name,
    this.extRes0,
    this.$set,
    this.binding,
  });

  final String? name;
  final int? extRes0;
  final int? $set;
  final int? binding;

  @override
  int _write(FlatBufferBuilder builder) {
    final nameOffset = _string(builder, name);
    builder
      ..startTable(4)
      ..addOffset(0, nameOffset)
      ..addUint64(1, extRes0)
      ..addUint64(2, $set)
      ..addUint64(3, binding);
    return builder.endTable();
  }
}

class ShaderStorageBufferObjectBuilder extends _TableBuilder {
  ShaderStorageBufferObjectBuilder({
    this.name,
    this.extRes0,
    this.$set,
    this.binding,
    this.access,
    this.sizeInBytes,
    this.runtimeArrayStride,
  });

  final String? name;
  final int? extRes0;
  final int? $set;
  final int? binding;
  final ShaderResourceAccess? access;
  final int? sizeInBytes;
  final int? runtimeArrayStride;

  @override
  int _write(FlatBufferBuilder builder) {
    final nameOffset = _string(builder, name);
    builder
      ..startTable(7)
      ..addOffset(0, nameOffset)
      ..addUint64(1, extRes0)
      ..addUint64(2, $set)
      ..addUint64(3, binding)
      ..addInt8(4, access?.value)
      ..addUint64(5, sizeInBytes)
      ..addUint64(6, runtimeArrayStride);
    return builder.endTable();
  }
}

/// A struct, written inline in the table that holds it.
class WorkgroupSizeObjectBuilder {
  WorkgroupSizeObjectBuilder({
    required this.x,
    required this.y,
    required this.z,
  });

  final int x;
  final int y;
  final int z;

  /// Writes the members, last first, and returns where the struct starts.
  int _write(FlatBufferBuilder builder) {
    builder
      ..putUint32(z)
      ..putUint32(y)
      ..putUint32(x);
    return builder.offset;
  }
}

class BackendShaderObjectBuilder extends _TableBuilder {
  BackendShaderObjectBuilder({
    this.stage,
    this.entrypoint,
    this.inputs,
    this.uniformStructs,
    this.uniformTextures,
    this.shader,
    this.storageBuffers,
    this.workgroupSize,
  });

  final ShaderStage? stage;
  final String? entrypoint;
  final List<ShaderInputObjectBuilder>? inputs;
  final List<ShaderUniformStructObjectBuilder>? uniformStructs;
  final List<ShaderUniformTextureObjectBuilder>? uniformTextures;
  final List<int>? shader;
  final List<ShaderStorageBufferObjectBuilder>? storageBuffers;
  final WorkgroupSizeObjectBuilder? workgroupSize;

  @override
  int _write(FlatBufferBuilder builder) {
    final entrypointOffset = _string(builder, entrypoint);
    final inputsOffset = _tables(builder, inputs);
    final uniformStructsOffset = _tables(builder, uniformStructs);
    final uniformTexturesOffset = _tables(builder, uniformTextures);
    final shader = this.shader;
    final shaderOffset = shader == null ? null : builder.writeBytes(shader);
    final storageBuffersOffset = _tables(builder, storageBuffers);
    builder
      ..startTable(8)
      ..addInt8(0, stage?.value)
      ..addOffset(1, entrypointOffset)
      ..addOffset(2, inputsOffset)
      ..addOffset(3, uniformStructsOffset)
      ..addOffset(4, uniformTexturesOffset)
      ..addOffset(5, shaderOffset)
      ..addOffset(6, storageBuffersOffset);
    final workgroupSize = this.workgroupSize;
    if (workgroupSize != null) {
      builder.addStruct(7, workgroupSize._write(builder));
    }
    return builder.endTable();
  }
}

class ShaderObjectBuilder extends _TableBuilder {
  ShaderObjectBuilder({
    this.name,
    this.metalIos,
    this.metalDesktop,
    this.openglEs,
    this.openglDesktop,
    this.vulkan,
  });

  final String? name;
  final BackendShaderObjectBuilder? metalIos;
  final BackendShaderObjectBuilder? metalDesktop;
  final BackendShaderObjectBuilder? openglEs;
  final BackendShaderObjectBuilder? openglDesktop;
  final BackendShaderObjectBuilder? vulkan;

  @override
  int _write(FlatBufferBuilder builder) {
    final nameOffset = _string(builder, name);
    final metalIosOffset = metalIos?._positionIn(builder);
    final metalDesktopOffset = metalDesktop?._positionIn(builder);
    final openglEsOffset = openglEs?._positionIn(builder);
    final openglDesktopOffset = openglDesktop?._positionIn(builder);
    final vulkanOffset = vulkan?._positionIn(builder);
    builder
      ..startTable(6)
      ..addOffset(0, nameOffset)
      ..addOffset(1, metalIosOffset)
      ..addOffset(2, metalDesktopOffset)
      ..addOffset(3, openglEsOffset)
      ..addOffset(4, openglDesktopOffset)
      ..addOffset(5, vulkanOffset);
    return builder.endTable();
  }
}

class ShaderBundleObjectBuilder extends _TableBuilder {
  ShaderBundleObjectBuilder({this.shaders, this.formatVersion});

  final List<ShaderObjectBuilder>? shaders;
  final int? formatVersion;

  @override
  int _write(FlatBufferBuilder builder) {
    final shadersOffset = _tables(builder, shaders);
    builder
      ..startTable(2)
      ..addOffset(0, shadersOffset)
      ..addUint32(1, formatVersion);
    return builder.endTable();
  }
}
