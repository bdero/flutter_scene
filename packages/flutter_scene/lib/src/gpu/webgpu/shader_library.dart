part of 'webgpu_backend.dart';

/// One member of a uniform struct, as the sidecar reflects it.
typedef _UniformMember = ({String name, int offset});

/// A uniform block: where it binds and how its members are laid out.
final class _UniformBlock {
  _UniformBlock(
    this.name,
    this.group,
    this.binding,
    this.size,
    this.members, {
    required this.declared,
  });

  final String name;
  final int group;
  final int binding;
  final int size;
  final List<_UniformMember> members;

  /// Whether the WGSL still declares it. Tint drops a block nothing reads,
  /// and a layout entry for it would need a buffer bound for nothing.
  final bool declared;
}

/// A sampled texture and the split sampler that pairs with it. [shape] is
/// what the WGSL declares, or null when Tint dropped the texture as unused;
/// [samplerDeclared] is false when only the sampler was dropped, as for a
/// texture read with `textureLoad`.
typedef _TextureSlot = ({
  String name,
  int group,
  int binding,
  int sampler,
  WgslTextureShape? shape,
  bool samplerDeclared,
});

/// A vertex input the shader reads.
typedef _VertexInput = ({String name, int location, int vecSize, int offset});

/// A storage buffer a compute shader declares. [declared] is false when Tint
/// dropped it as unused.
typedef _StorageBlock = ({
  String name,
  int group,
  int binding,
  int size,
  int stride,
  bool readOnly,
  bool declared,
});

/// A [Shader] compiled from the WGSL sidecar that sits next to its bundle.
///
/// The module and reflection are replaced in place on hot reload, so
/// materials and pipeline-cache keys holding the shader stay valid; the
/// pipeline cache tells a reloaded shader apart by [generation].
final class _WebGpuShader extends Shader {
  /// A shader of [_stage], or a compute shader when it is null.
  _WebGpuShader(this._stage);

  final ShaderStage? _stage;

  /// Whether this is a compute shader, which has no render [stage].
  bool get isCompute => _stage == null;

  @override
  ShaderStage get stage =>
      _stage ??
      (throw StateError('"$name" is a compute shader, with no render stage.'));

  late String name;
  late GPUShaderModule module;
  late String entryPoint;
  final Map<String, _UniformBlock> uniforms = {};
  final List<_TextureSlot> textures = [];
  final Map<String, _TextureSlot> texturesByName = {};
  final List<_VertexInput> inputs = [];
  final Map<String, _WebGpuUniformSlot> _slots = {};

  /// A compute shader's storage buffers, storage textures, and `local_size`.
  final Map<String, _StorageBlock> storageBuffers = {};
  final Map<String, ({int group, int binding})> storageTextures = {};
  (int, int, int) workgroupSize = (1, 1, 1);
  final Map<String, _WebGpuStorageBufferSlot> _storageSlots = {};

  /// The WGSL type of each vertex input the entry point declares, by
  /// location. A layout must feed exactly these, with a matching scalar.
  final Map<int, String> declaredInputs = {};

  /// The varyings at the stage boundary by location, as their WGSL type and
  /// interpolation: what a vertex shader writes, or what a fragment shader
  /// reads. A pipeline is valid only if the second is a subset of the first.
  final Map<int, String> varyings = {};

  /// Bytes per vertex implied by the inputs, for a pipeline built without an
  /// explicit layout.
  int vertexStride = 0;

  int generation = 0;

  @override
  UniformSlot getUniformSlot(String uniformName) =>
      _slots[uniformName] ??= _WebGpuUniformSlot(this, uniformName);

  /// The slot of storage buffer [name], which this shader must declare.
  _WebGpuStorageBufferSlot getStorageBufferSlot(String name) {
    if (!storageBuffers.containsKey(name)) {
      throw ArgumentError.value(
        name,
        'name',
        '"${this.name}" declares no storage buffer with this name',
      );
    }
    return _storageSlots[name] ??= _WebGpuStorageBufferSlot(this, name);
  }

  /// Completes once the browser has checked the module of the first compile,
  /// after reporting a compile error to [FlutterError.reportError].
  late final Future<void> _checked;

  /// Compiles [entry] into this shader at once, and checks the module when
  /// the browser answers, so a library compiles only the shaders it is asked
  /// for.
  void _compile(GPUDevice device, String name, Map<String, Object?> entry) {
    final module = _module(device, name, entry);
    _reflect(name, module, entry);
    _checked = _report(name, module);
  }

  static Future<void> _report(String name, GPUShaderModule module) async {
    try {
      await _check(name, module);
    } on StateError catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_scene',
        ),
      );
    }
  }

  /// Compiles [entry] and replaces this shader's module and reflection.
  Future<void> _populate(
    GPUDevice device,
    String name,
    Map<String, Object?> entry,
  ) async {
    final candidate = _module(device, name, entry);
    await _check(name, candidate);
    _reflect(name, candidate, entry);
  }

  static GPUShaderModule _module(
    GPUDevice device,
    String name,
    Map<String, Object?> entry,
  ) => device.createShaderModule(
    _obj({'code': entry['wgsl']! as String, 'label': name}),
  );

  static Future<void> _check(String name, GPUShaderModule module) async {
    final info = await module.getCompilationInfo().toDart;
    final errors = [
      for (final m in info.messages.toDart)
        if (m.type == 'error') '${m.lineNum}:${m.linePos} ${m.message}',
    ];
    if (errors.isNotEmpty) {
      throw StateError(
        'WGSL for "$name" did not compile:\n${errors.join('\n')}',
      );
    }
  }

  void _reflect(
    String name,
    GPUShaderModule module,
    Map<String, Object?> entry,
  ) {
    final wgsl = entry['wgsl']! as String;
    this.name = name;
    this.module = module;
    entryPoint = entry['entryPoint']! as String;

    final declared = {
      for (final d in parseWgslDeclarations(wgsl)) (d.group, d.binding): d,
    };
    uniforms.clear();
    for (final u in (entry['uniforms']! as List).cast<Map>()) {
      uniforms[u['name'] as String] = _UniformBlock(
        u['name'] as String,
        u['group'] as int,
        u['binding'] as int,
        u['size'] as int,
        [
          for (final f in (u['fields']! as List).cast<Map>())
            (name: f['name'] as String, offset: f['offset'] as int),
        ],
        declared: declared.containsKey((u['group'], u['binding'])),
      );
    }
    textures
      ..clear()
      ..addAll([
        for (final t in (entry['textures']! as List).cast<Map>())
          (
            name: t['name'] as String,
            group: t['group'] as int,
            binding: t['binding'] as int,
            sampler: t['sampler'] as int,
            shape: switch (declared[(t['group'], t['binding'])]) {
              final d? => wgslTextureShape(d.type),
              null => null,
            },
            samplerDeclared: declared.containsKey((t['group'], t['sampler'])),
          ),
      ]);
    texturesByName.clear();
    storageTextures.clear();
    for (final t in textures) {
      // First declaration wins, as the linear search it replaces did.
      texturesByName.putIfAbsent(t.name, () => t);
      final decl = declared[(t.group, t.binding)];
      if (decl != null && decl.type.startsWith('texture_storage_')) {
        storageTextures[t.name] = (group: t.group, binding: t.binding);
      }
    }
    for (final st
        in (entry['storageTextures'] as List? ?? const []).cast<Map>()) {
      final stName = st['name'] as String;
      final group = st['group'] as int;
      final binding = st['binding'] as int;
      if (declared.containsKey((group, binding))) {
        storageTextures[stName] = (group: group, binding: binding);
      }
    }
    inputs
      ..clear()
      ..addAll([
        for (final i in (entry['inputs']! as List).cast<Map>())
          (
            name: i['name'] as String,
            location: i['location'] as int,
            vecSize: i['vecSize'] as int,
            offset: i['offset'] as int,
          ),
      ]);
    var stride = 0;
    for (final input in inputs) {
      final end = input.offset + input.vecSize * 4;
      if (end > stride) stride = end;
    }
    vertexStride = stride;
    declaredInputs
      ..clear()
      ..addAll(_stage == ShaderStage.vertex ? _entryInputs(wgsl) : const {});
    varyings
      ..clear()
      ..addAll(switch (_stage) {
        ShaderStage.vertex => _vertexOutputs(wgsl),
        ShaderStage.fragment => _fragmentInputs(wgsl),
        null => const {},
      });
    storageBuffers.clear();
    for (final b
        in (entry['storageBuffers'] as List? ?? const []).cast<Map>()) {
      storageBuffers[b['name'] as String] = (
        name: b['name'] as String,
        group: b['group'] as int,
        binding: b['binding'] as int,
        size: b['size'] as int,
        stride: b['stride'] as int,
        readOnly: b['access'] == 'read',
        declared: declared.containsKey((b['group'], b['binding'])),
      );
    }
    final size = (entry['workgroupSize'] as List?)?.cast<int>();
    workgroupSize = size == null ? (1, 1, 1) : (size[0], size[1], size[2]);
    generation++;
  }
}

/// The `@location` parameters of a Tint-emitted `@vertex fn main(...)`.
Map<int, String> _entryInputs(String wgsl) {
  final entry = _vertexEntry.firstMatch(wgsl);
  if (entry == null) return const {};
  return {
    for (final m in _locationParam.allMatches(entry.group(1)!))
      int.parse(m.group(1)!): m.group(2)!,
  };
}

/// The `@location` members of the struct a Tint-emitted vertex entry point
/// returns.
Map<int, String> _vertexOutputs(String wgsl) {
  final returned = _vertexReturn.firstMatch(wgsl)?.group(1);
  if (returned == null) return const {};
  final body = RegExp(
    'struct\\s+$returned\\s*\\{([^}]*)\\}',
  ).firstMatch(wgsl)?.group(1);
  return body == null ? const {} : _varyings(body);
}

/// The `@location` parameters of a Tint-emitted fragment entry point.
Map<int, String> _fragmentInputs(String wgsl) {
  final params = _fragmentEntry.firstMatch(wgsl)?.group(1);
  return params == null ? const {} : _varyings(params);
}

Map<int, String> _varyings(String declarations) => {
  for (final m in _varying.allMatches(declarations))
    int.parse(m.group(1)!): '${m.group(3)}${_interpolation(m.group(2))}',
};

/// An `@interpolate` argument list in a form two equal declarations share,
/// with the defaults WebGPU fills in written out.
String _interpolation(String? arguments) {
  final parts = (arguments ?? 'perspective').replaceAll(' ', '').split(',');
  if (parts.first == 'flat') return ' flat';
  return ' ${parts.first}, ${parts.length > 1 ? parts[1] : 'center'}';
}

final _vertexEntry = RegExp(r'@vertex\s*fn\s+\w+\s*\(([^{]*)\)\s*(?:->|\{)');
final _vertexReturn = RegExp(r'@vertex\s*fn\s+\w+\s*\([^{]*\)\s*->\s*(\w+)');
final _fragmentEntry = RegExp(
  r'@fragment\s*fn\s+\w+\s*\(([^{]*)\)\s*(?:->|\{)',
);
final _varying = RegExp(
  r'@location\((\d+)u?\)\s*(?:@interpolate\(([^)]*)\)\s*)?\w+\s*:\s*([\w<>]+)',
);
final _locationParam = RegExp(
  r'@location\((\d+)u?\)\s*(?:@interpolate\([^)]*\)\s*)?\w+\s*:\s*([\w<>]+)',
);

final class _WebGpuUniformSlot extends UniformSlot {
  _WebGpuUniformSlot(this.shader, this.uniformName);

  @override
  final _WebGpuShader shader;

  @override
  final String uniformName;

  int _ownGeneration = -1;
  _UniformBlock? _ownUniform;
  _TextureSlot? _ownTexture;

  _WebGpuShader? _pairedShader;
  int _pairedGeneration = -1;
  _UniformBlock? _pairedUniform;
  _TextureSlot? _pairedTexture;

  void _syncOwn() {
    final gen = shader.generation;
    if (_ownGeneration == gen) return;
    _ownUniform = shader.uniforms[uniformName];
    _ownTexture = shader.texturesByName[uniformName];
    _ownGeneration = gen;
  }

  _WebGpuUniformSlot _cachePaired(_WebGpuShader target) {
    _pairedShader = target;
    _pairedGeneration = target.generation;
    _pairedUniform = target.uniforms[uniformName];
    _pairedTexture = target.texturesByName[uniformName];
    return this;
  }

  _UniformBlock? _uniformIn(_WebGpuShader target) {
    if (identical(target, shader)) {
      if (_ownGeneration != target.generation) _syncOwn();
      return _ownUniform;
    }
    if (identical(target, _pairedShader) &&
        _pairedGeneration == target.generation) {
      return _pairedUniform;
    }
    return _cachePaired(target)._pairedUniform;
  }

  _TextureSlot? _textureIn(_WebGpuShader target) {
    if (identical(target, shader)) {
      if (_ownGeneration != target.generation) _syncOwn();
      return _ownTexture;
    }
    if (identical(target, _pairedShader) &&
        _pairedGeneration == target.generation) {
      return _pairedTexture;
    }
    return _cachePaired(target)._pairedTexture;
  }

  @override
  int? get sizeInBytes {
    _syncOwn();
    return _ownUniform?.size;
  }

  @override
  int? getMemberOffsetInBytes(String memberName) {
    _syncOwn();
    final block = _ownUniform;
    if (block == null) return null;
    for (final member in block.members) {
      if (member.name == memberName) return member.offset;
    }
    return null;
  }
}

final class _WebGpuShaderLibrary extends ShaderLibrary {
  _WebGpuShaderLibrary._(this._device, this._entries, this._live);

  final GPUDevice _device;
  final Map<String, Map> _entries;
  final Map<String, WeakReference<_WebGpuShader>>? _live;
  final Map<String, _WebGpuShader> _shaders = {};

  /// Live shaders by the asset they came from, for hot reload.
  static final Map<String, Map<String, WeakReference<_WebGpuShader>>>
  _shadersByAsset = {};

  /// The sidecar entries of each loaded asset, which hot reload replaces so a
  /// shader first looked up after it compiles the new source.
  static final Map<String, Map<String, Map>> _entriesByAsset = {};

  @override
  Shader? operator [](String shaderName) =>
      _shaders[shaderName] ?? _compiled(shaderName);

  _WebGpuShader? _compiled(String name) {
    final entry = _entries[name];
    if (entry == null) return null;
    final shader = _WebGpuShader(switch (entry['stage']) {
      'fragment' => ShaderStage.fragment,
      'compute' => null,
      _ => ShaderStage.vertex,
    }).._compile(_device, name, entry.cast<String, Object?>());
    _live?[name] = WeakReference(shader);
    return _shaders[name] = shader;
  }

  /// The shaders of [sidecarJson]; each compiles when it is first looked up.
  /// Hot reload tracks them in [live].
  static _WebGpuShaderLibrary fromSidecar(
    GPUDevice device,
    String sidecarJson, {
    required String source,
    Map<String, WeakReference<_WebGpuShader>>? live,
  }) {
    final sidecar = _checkedSidecar(sidecarJson, source: source);
    return _WebGpuShaderLibrary._(
      device,
      Map.of((sidecar['shaders']! as Map).cast<String, Map>()),
      live,
    );
  }

  static Map<String, Object?> _checkedSidecar(
    String sidecarJson, {
    required String source,
  }) {
    final sidecar = (jsonDecode(sidecarJson) as Map).cast<String, Object?>();
    final format = sidecar['format'];
    if (format != 2) {
      throw StateError(
        'The WGSL sidecar for "$source" has format $format; this build reads '
        'format 2. Rebuild so the hook rewrites it.',
      );
    }
    return sidecar;
  }
}

/// Where a bundle's WGSL sidecar is served from.
String _sidecarKeyFor(String bundleKey) => '$bundleKey.wgsl.json';

/// The sidecar of the bundle at [assetKey]. WebGPU compiles from the sidecar
/// alone, so the bundle itself is never fetched.
Future<String> _loadSidecar(String assetKey) async {
  try {
    return await loadGeneratedAssetString(_sidecarKeyFor(assetKey));
  } on FlutterError {
    throw StateError(
      'The shader bundle "$assetKey" has no WGSL sidecar, which the WebGPU '
      'backend needs. Set `flutter_scene_webgpu: true` under '
      '`hooks: user_defines:` for the package that builds it, and build raw '
      'shader bundles with buildTargetShaderBundleJson rather than calling '
      'flutter_gpu_shaders directly.',
    );
  }
}

Future<ShaderLibrary?> _loadShaderLibraryAsync(
  _WebGpuContext context,
  String assetKey,
) async {
  final sidecar = await _loadSidecar(assetKey);
  final live = <String, WeakReference<_WebGpuShader>>{};
  final library = _WebGpuShaderLibrary.fromSidecar(
    context.device.device,
    sidecar,
    source: assetKey,
    live: live,
  );
  _WebGpuShaderLibrary._shadersByAsset[assetKey] = live;
  _WebGpuShaderLibrary._entriesByAsset[assetKey] = library._entries;
  registerShaderLibrarySource(library, ShaderLibrarySource(assetKey: assetKey));
  return library;
}

/// Recompiles every live shader loaded from [assetKey] in place.
Future<void> _reinitializeShaderLibraryAsync(
  _WebGpuContext context,
  String assetKey,
) async {
  final tracked = _WebGpuShaderLibrary._shadersByAsset[assetKey];
  if (tracked == null) {
    debugPrint(
      'flutter_scene (WebGPU): no shaders were loaded from "$assetKey"; '
      'nothing to reload',
    );
    return;
  }
  // A library whose shaders were never looked up still tracks into [tracked],
  // so it stays registered even when empty.
  tracked.removeWhere((_, shader) => shader.target == null);
  final sidecar = _WebGpuShaderLibrary._checkedSidecar(
    await _loadSidecar(assetKey),
    source: assetKey,
  );
  final entries = (sidecar['shaders']! as Map).cast<String, Map>();
  _WebGpuShaderLibrary._entriesByAsset[assetKey]
    ?..clear()
    ..addAll(entries);
  for (final MapEntry(:key, :value) in tracked.entries) {
    final entry = entries[key];
    final shader = value.target;
    if (entry == null || shader == null) continue;
    await shader._populate(
      context.device.device,
      key,
      entry.cast<String, Object?>(),
    );
  }
}

/// Reads a library straight from sidecar text, for tests that serve no
/// assets.
@visibleForTesting
Future<ShaderLibrary> webGpuShaderLibraryFromSidecar(String sidecarJson) async {
  final backend = gpuContext as _WebGpuContext;
  return _WebGpuShaderLibrary.fromSidecar(
    backend.device.device,
    sidecarJson,
    source: 'test',
  );
}

/// Completes once the browser has checked the first compile of [shader], a
/// shader of a library [webGpuShaderLibraryFromSidecar] read.
@visibleForTesting
Future<void> webGpuShaderChecked(Shader shader) =>
    (shader as _WebGpuShader)._checked;

/// Recompiles every shader of [library] in place from [sidecarJson], as a
/// hot reload does, for tests that serve no assets.
@visibleForTesting
Future<void> webGpuReloadShaderLibrary(
  ShaderLibrary library,
  String sidecarJson,
) async {
  final device = (gpuContext as _WebGpuContext).device.device;
  final sidecar = _WebGpuShaderLibrary._checkedSidecar(
    sidecarJson,
    source: 'test',
  );
  final entries = (sidecar['shaders']! as Map).cast<String, Map>();
  (library as _WebGpuShaderLibrary)._entries
    ..clear()
    ..addAll(entries);
  for (final MapEntry(:key, :value) in library._shaders.entries) {
    final entry = entries[key];
    if (entry != null) {
      await value._populate(device, key, entry.cast<String, Object?>());
    }
  }
}

/// What a shader exposes to a test: its uniform blocks, textures, and inputs.
@visibleForTesting
({
  int generation,
  List<String> uniforms,
  List<(String, int, int)> textures,
  List<(String, int)> inputs,
  int vertexStride,
})
webGpuDescribeShader(Shader shader) {
  final s = shader as _WebGpuShader;
  return (
    generation: s.generation,
    uniforms: [for (final u in s.uniforms.values) '${u.name}@${u.binding}'],
    textures: [for (final t in s.textures) (t.name, t.binding, t.sampler)],
    inputs: [for (final i in s.inputs) (i.name, i.location)],
    vertexStride: s.vertexStride,
  );
}
