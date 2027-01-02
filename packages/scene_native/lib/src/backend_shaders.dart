part of 'backend.dart';

/// An index the compiler optimized out of a shader.
const int _optimizedOut = 0xFFFFFFFF;

/// The shaders of one compiled bundle, by name.
final class NativeShaderLibrary extends ShaderLibrary {
  NativeShaderLibrary._(this._device, ByteData bytes, {this.assetKey}) {
    _entries = _entriesOf(bytes);
  }

  final NativeDevice _device;

  /// The asset this library was loaded from, or null for bytes.
  final String? assetKey;
  late Map<String, fb.BackendShader> _entries;
  // The kind of texture at each index of each shader, where the file says.
  Map<String, Map<int, TextureType>> _kinds = const {};
  final Map<String, NativeShader> _shaders = {};

  // A native build ships the file scenec writes. A shader bundle is read
  // too, since a Flutter build's assets hold those, except on Direct3D,
  // whose HLSL a bundle has no place for.
  // TODO(native-ios): read the metal-ios target, or metalIos entry, on iOS.
  Map<String, fb.BackendShader> _entriesOf(ByteData data) {
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (CompiledShaders.isCompiledShaders(bytes)) {
      final compiled = CompiledShaders.parse(bytes);
      final target = switch (_device._api) {
        apiVulkan => 'vulkan',
        apiD3D11 => 'hlsl',
        _ => 'metal',
      };
      _kinds = {
        for (final shader in compiled.shaders)
          if (shader.targets[target] case final code?)
            shader.name: {
              for (final texture in code.textures)
                texture.index: switch (texture.kind) {
                  'cube' => TextureType.textureCube,
                  '2dArray' => TextureType.texture2DArray,
                  '3d' => TextureType.texture3D,
                  _ => TextureType.texture2D,
                },
            },
      };
      // A shader the API has no code for, such as a compute shader on
      // Direct3D, is absent, and a library of only those is empty.
      return compiled.bundleEntries(target);
    }
    if (_device._api == apiD3D11) {
      throw const FormatException(
        'Direct3D draws with HLSL, which a shader bundle does not hold. '
        'Build the shaders with `dart run scene3d:build --target windows`.',
      );
    }
    _kinds = const {};
    final bundle = fb.ShaderBundle(bytes);
    final entries = {
      for (final entry in bundle.shaders ?? const <fb.Shader>[])
        if ((
              entry.name,
              _device._api == apiVulkan ? entry.vulkan : entry.metalDesktop,
            )
            case (final name?, final backend?))
          name: backend,
    };
    if (entries.isEmpty) {
      throw FormatException(
        'The shader bundle has no '
        '${_device._api == apiVulkan ? 'Vulkan' : 'Metal'} entries. Build '
        'it for this platform.',
      );
    }
    return entries;
  }

  /// The names of the shaders this library holds for the device.
  Iterable<String> get shaderNames => _entries.keys;

  @override
  Shader? operator [](String shaderName) {
    final cached = _shaders[shaderName];
    if (cached != null) return cached;
    final entry = _entries[shaderName];
    if (entry == null) return null;
    return _shaders[shaderName] = NativeShader._(
      _device,
      shaderName,
      entry,
      _kinds[shaderName],
    );
  }

  // Shader objects keep their identity, so held pipelines and slots follow.
  void _reload(ByteData bytes) {
    _entries = _entriesOf(bytes);
    for (final MapEntry(:key, :value) in _shaders.entries) {
      final entry = _entries[key];
      if (entry != null) value._adopt(entry, _kinds[key]);
    }
  }
}

/// One shader of a bundle, compiled the first time a pipeline needs it.
final class NativeShader extends Shader {
  NativeShader._(
    this._device,
    this.name,
    fb.BackendShader backend,
    Map<int, TextureType>? kinds,
  ) {
    _adopt(backend, kinds);
  }

  final NativeDevice _device;

  /// The shader's name in its bundle.
  final String name;
  late fb.BackendShader _backend;
  int _function = 0;

  /// Bumped by each reload, which stales pipelines built from this shader.
  int _generation = 0;
  Map<String, fb.ShaderUniformStruct> _structs = const {};
  Map<String, fb.ShaderUniformTexture> _textures = const {};
  final Map<String, NativeUniformSlot> _slots = {};

  // What a draw binds by default, found on first use.
  int _blockMask = 0;
  int _largestBlock = 0;
  Map<int, TextureType>? _textureTypes;
  // The kinds the compiler wrote down, or null for a shader from a bundle.
  Map<int, TextureType>? _declaredKinds;

  void _adopt(fb.BackendShader backend, Map<int, TextureType>? kinds) {
    _backend = backend;
    _declaredKinds = kinds;
    _generation++;
    if (_function != 0) {
      snShaderRelease(_device.handle, _function);
      _function = 0;
    }
    _structs = {
      for (final block in backend.uniformStructs ?? const [])
        if (block.name case final name?) name: block,
    };
    _textures = {
      for (final texture in backend.uniformTextures ?? const [])
        if (texture.name case final name?) name: texture,
    };
    _blockMask = 0;
    _largestBlock = 0;
    for (final block in _structs.values) {
      final index = block.extRes0;
      if (index >= _maxBinding) continue;
      _blockMask |= 1 << (index & 63);
      if (block.sizeInBytes > _largestBlock) _largestBlock = block.sizeInBytes;
    }
    _textureTypes = null;
  }

  static final RegExp _textureDeclaration = RegExp(
    r'\b(texture2d_array|texture2d|texturecube|texture3d|depth2d|depthcube)'
    r'\s*<[^>]*>\s+\w+\s*\[\[texture\((\d+)\)\]\]',
  );

  /// The kind of texture each texture index samples. scenec's file says. A
  /// bundle's reflection names a texture's index and not its kind, so for
  /// one the kind is read off the compiled code.
  Map<int, TextureType> get _sampledTypes {
    final cached = _textureTypes ?? _declaredKinds;
    if (cached != null) return cached;
    if (_device._api == apiVulkan) {
      return _textureTypes = spirvSampledTypes(_backend.shader ?? const []);
    }
    final types = <int, TextureType>{};
    final source = String.fromCharCodes(_backend.shader ?? const <int>[]);
    for (final match in _textureDeclaration.allMatches(source)) {
      types[int.parse(match.group(2)!)] = switch (match.group(1)) {
        'texturecube' || 'depthcube' => TextureType.textureCube,
        'texture2d_array' => TextureType.texture2DArray,
        'texture3d' => TextureType.texture3D,
        _ => TextureType.texture2D,
      };
    }
    return _textureTypes = types;
  }

  @override
  ShaderStage get stage => _backend.stage == fb.ShaderStage.kFragment
      ? ShaderStage.fragment
      : ShaderStage.vertex;

  /// Compiles the shader now, where a draw would otherwise do it on first
  /// use. Throws with the compiler's message when it fails.
  void compile() => _compiled;

  /// The compiled function's handle.
  int get _compiled {
    if (_function != 0) return _function;
    final source = _backend.shader;
    final entrypoint = _backend.entrypoint;
    if (source == null || entrypoint == null) {
      throw StateError('The shader $name has no source in its bundle.');
    }
    final bytes = malloc<Uint8>(source.length);
    final symbol = entrypoint.toNativeUtf8();
    try {
      bytes.asTypedList(source.length).setAll(0, source);
      _function = snShaderCreate(
        _device.handle,
        bytes,
        source.length,
        switch (_backend.stage) {
          fb.ShaderStage.kFragment => 1,
          fb.ShaderStage.kCompute => 2,
          _ => 0,
        },
        symbol,
        _device._error,
        _errorCapacity,
      );
    } finally {
      malloc.free(bytes);
      malloc.free(symbol);
    }
    if (_function == 0) {
      // An Exception, so a frame can skip the draw and carry on.
      throw Exception(
        'The shader $name failed to compile. ${_device._lastError}',
      );
    }
    return _function;
  }

  @override
  UniformSlot getUniformSlot(String uniformName) =>
      _slots[uniformName] ??= NativeUniformSlot._(this, uniformName);
}

/// A uniform block or texture of a shader, looked up by name when bound so
/// it follows a reload.
final class NativeUniformSlot extends UniformSlot {
  NativeUniformSlot._(this.shader, this.uniformName);

  @override
  final NativeShader shader;

  @override
  final String uniformName;

  @override
  int? get sizeInBytes => shader._structs[uniformName]?.sizeInBytes;

  @override
  int? getMemberOffsetInBytes(String memberName) {
    final fields = shader._structs[uniformName]?.fields;
    if (fields == null) return null;
    for (final field in fields) {
      if (field.name == memberName) return field.offsetInBytes;
    }
    return null;
  }
}

/// Binding indices stay below this. Metal's are per stage and small. The
/// compiler numbers Vulkan's from 0 for the vertex stage and from 64 for the
/// fragment stage, so one stage's fit a 64-bit mask by their low six bits.
const int _maxBinding = 128;

int _vertexFormatOf(fb.ShaderInput input) {
  final base = switch (input.type) {
    fb.InputDataType.kFloat => VertexFormat.float32.index,
    fb.InputDataType.kUnsignedInt => VertexFormat.uint32.index,
    fb.InputDataType.kSignedInt => VertexFormat.sint32.index,
    _ => throw UnsupportedError(
      'The vertex input ${input.name} has type ${input.type}, which has no '
      'vertex format.',
    ),
  };
  return base + input.vecSize.clamp(1, 4) - 1;
}

/// A vertex and fragment shader pair. Metal bakes blending, attachment
/// formats and the sample count into a pipeline object, so each combination
/// a pass draws with is a variant, built when first needed.
final class NativeRenderPipeline extends RenderPipeline {
  NativeRenderPipeline._(
    this._device,
    this.vertexShader,
    this.fragmentShader,
    this._layout,
  );

  final NativeDevice _device;

  @override
  final NativeShader vertexShader;

  @override
  final NativeShader fragmentShader;

  final VertexLayout? _layout;
  final Map<String, int> _variants = {};
  int _variantGeneration = -1;

  // The buffer and attribute words of a pipeline descriptor.
  List<int> _vertexWords() {
    final inputs = vertexShader._backend.inputs ?? const <fb.ShaderInput>[];
    final layout = _layout;
    final words = <int>[];
    if (layout == null) {
      // One interleaved buffer in the order the compiler packed the inputs.
      var stride = 0;
      for (final input in inputs) {
        final end = input.offset + input.vecSize.clamp(1, 4) * 4;
        if (end > stride) stride = end;
      }
      words
        ..add(inputs.isEmpty ? 0 : 1)
        ..addAll(
          inputs.isEmpty
              ? const []
              : [_device._streamIndex(0), stride, VertexStepMode.vertex.index],
        )
        ..add(inputs.length);
      for (final input in inputs) {
        words
          ..add(input.location)
          ..add(_vertexFormatOf(input))
          ..add(input.offset)
          ..add(_device._streamIndex(0));
      }
      return words;
    }
    final locations = {
      for (final input in inputs)
        if (input.name case final name?) name: input.location,
    };
    words.add(layout.buffers.length);
    for (var slot = 0; slot < layout.buffers.length; slot++) {
      final buffer = layout.buffers[slot];
      words
        ..add(_device._streamIndex(slot))
        ..add(buffer.strideInBytes)
        ..add(buffer.stepMode.index);
    }
    final attributes = <int>[];
    var count = 0;
    for (var slot = 0; slot < layout.buffers.length; slot++) {
      for (final attribute in layout.buffers[slot].attributes) {
        // A layout may carry attributes this shader does not read.
        final location = locations[attribute.name];
        if (location == null) continue;
        attributes
          ..add(location)
          ..add(attribute.format.index)
          ..add(attribute.offsetInBytes)
          ..add(_device._streamIndex(slot));
        count++;
      }
    }
    words
      ..add(count)
      ..addAll(attributes);
    return words;
  }

  // The uniform block and texture words of a pipeline descriptor, which an
  // API with explicit layouts builds its layout from.
  List<int> _resourceWords() {
    final blocks = <int>[];
    final textures = <int>[];
    var blockCount = 0;
    var textureCount = 0;
    for (final shader in [vertexShader, fragmentShader]) {
      for (final block in shader._structs.values) {
        if (block.extRes0 == _optimizedOut) continue;
        blocks
          ..add(block.extRes0)
          ..add(shader.stage.index)
          ..add(block.sizeInBytes);
        blockCount++;
      }
      for (final texture in shader._textures.values) {
        if (texture.extRes0 == _optimizedOut) continue;
        textures
          ..add(texture.extRes0)
          ..add(shader.stage.index)
          ..add(
            (shader._sampledTypes[texture.extRes0] ?? TextureType.texture2D)
                .index,
          );
        textureCount++;
      }
    }
    return [blockCount, ...blocks, textureCount, ...textures];
  }

  /// The variant for [key], whose descriptor head is [head].
  // TODO(native-async-pipelines): build off the frame and honor
  // deferUnbuiltPipelines, isPipelineReady and the build counters.
  int _variant(String key, List<int> head) {
    final generation = vertexShader._generation + fragmentShader._generation;
    if (generation != _variantGeneration) {
      for (final stale in _variants.values) {
        snRenderPipelineRelease(_device.handle, stale);
      }
      _variants.clear();
      _variantGeneration = generation;
    }
    final cached = _variants[key];
    if (cached != null) return cached;
    final all = [
      vertexShader._compiled,
      fragmentShader._compiled,
      ...head,
      ..._vertexWords(),
      ..._resourceWords(),
    ];
    final words = malloc<Uint32>(all.length);
    try {
      words.asTypedList(all.length).setAll(0, all);
      final id = snRenderPipelineCreate(
        _device.handle,
        words,
        _device._error,
        _errorCapacity,
      );
      if (id == 0) {
        throw Exception(
          'The pipeline ${vertexShader.name} + ${fragmentShader.name} failed '
          'to build. ${_device._lastError}',
        );
      }
      return _variants[key] = id;
    } finally {
      malloc.free(words);
    }
  }
}
