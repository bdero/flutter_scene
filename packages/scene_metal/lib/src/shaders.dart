part of '../scene_metal.dart';

final class _Library extends ShaderLibrary {
  _Library(this.context, ByteData bytes, {String? assetKey}) {
    reload(bytes, assetKey: assetKey);
  }
  final _Context context;
  final _shaders = <String, _Shader>{};
  void reload(ByteData bytes, {String? assetKey}) {
    final entries = bundle.readShaderBundle(bytes, backend: .metalDesktop);
    if (entries.isEmpty) {
      throw FormatException('Bundle has no desktop Metal shaders');
    }
    registerShaderLibrarySource(
      this,
      ShaderLibrarySource(
        assetKey: assetKey,
        bytes: assetKey == null ? bytes : null,
      ),
    );
    _shaders.removeWhere((name, _) => !entries.containsKey(name));
    for (final e in entries.entries) {
      (_shaders[e.key] ??= _Shader(context, e.key)).load(e.value);
    }
  }

  @override
  Shader? operator [](String shaderName) => _shaders[shaderName];
}

final class _Shader extends Shader {
  _Shader(this.context, this.name);
  final _Context context;
  final String name;
  late bundle.BackendShader info;
  MTLFunction? _function;
  int generation = 0;
  _StorageLayout? _storage;
  _StorageLayout get storage => _storage ??= _StorageLayout(info);
  ShaderStage? _stage;
  final _slots = <String, _Slot>{};
  final _storageSlots = <String, _StorageSlot>{};
  void load(bundle.BackendShader data) {
    info = data;
    _function = null;
    _stage = null;
    _storage = null;
    generation++;
    // Scene may keep a slot across library reloads. Refresh it in place.
    for (final slot in _slots.values) {
      slot.resolve();
    }
  }

  MTLFunction get function => _function ??= _compile();
  MTLFunction _compile() {
    final src = utf8.decode(info.shader!).replaceAll('\x00', '');
    final lib = context.device.makeLibrary(source: src);
    return lib?.makeFunction(name: info.entrypoint!) ??
        (throw StateError('Cannot compile $name (${info.entrypoint})'));
  }

  @override
  ShaderStage get stage => _stage ??= switch (info.stage) {
    bundle.ShaderStage.kVertex => .vertex,
    bundle.ShaderStage.kFragment => .fragment,
    _ => throw UnsupportedError('$name has no graphics stage'),
  };
  @override
  _Slot getUniformSlot(String uniformName) =>
      _slots[uniformName] ??= _Slot(this, uniformName);
}

// extRes0 is the per-stage Metal register. GLSL bindings in the same
// reflection table are global and often exceed the Metal slot limit.
final class _Slot extends UniformSlot {
  _Slot(this.shader, this.uniformName) {
    resolve();
  }

  @override
  final _Shader shader;
  @override
  final String uniformName;

  int? bufferIndex, textureIndex;
  @override
  int? sizeInBytes;
  final _offsets = <String, int>{};

  // FlatBuffer accessors decode names and construct views. Do this once per
  // requested slot, including negative lookups in the opposite shader stage.
  void resolve() {
    final block = shader.info.uniformStructs
        ?.where((s) => s.name == uniformName)
        .firstOrNull;
    bufferIndex = block?.extRes0;
    sizeInBytes = block?.sizeInBytes;
    _offsets.clear();
    for (final field
        in block?.fields ?? const <bundle.ShaderUniformStructField>[]) {
      if (field.name case final name?) _offsets[name] = field.offsetInBytes;
    }
    textureIndex = shader.info.uniformTextures
        ?.where((s) => s.name == uniformName)
        .firstOrNull
        ?.extRes0;
  }

  @override
  int? getMemberOffsetInBytes(String memberName) => _offsets[memberName];
}

const _vertexFormats = <MTLVertexFormat>[
  .float,
  .float2,
  .float3,
  .float4,
  .uint,
  .uint2,
  .uint3,
  .uint4,
  .int,
  .int2,
  .int3,
  .int4,
];

// Vertex streams and vertex uniform blocks share Metal's buffer indices.
// Allocate streams downwards from the highest slot.
int _stream(int slot) => 30 - slot;

// A value snapshot of the ordered attachments. A single target needs one
// node, and a depth-only pass uses null. Never retain a mutable RenderTarget.
final class _ColorState {
  const _ColorState(this.format, this.blend, this.next);
  final PixelFormat format;
  final _Blend? blend;
  final _ColorState? next;

  @override
  bool operator ==(Object other) =>
      other is _ColorState &&
      format == other.format &&
      blend == other.blend &&
      next == other.next;

  @override
  int get hashCode => Object.hash(format, blend, next);
}

typedef _PipelineKey = (int, int, int, PixelFormat?, _ColorState?, bool);

final class _Pipeline extends RenderPipeline {
  _Pipeline(this.context, this.vertexShader, this.fragmentShader, this.layout);
  final _Context context;
  @override
  final _Shader vertexShader, fragmentShader;
  final VertexLayout? layout;
  final states = <_PipelineKey, MTLRenderPipelineState>{};

  MTLVertexDescriptor descriptor() {
    final d = MTLVertexDescriptor();
    final inputs = vertexShader.info.inputs ?? [];
    if (layout case final layout?) {
      for (final (i, b) in layout.buffers.indexed) {
        final slot = _stream(i);
        d.layouts[slot]
          ..stride = b.strideInBytes
          ..stepFunction = b.stepMode == .instance ? .perInstance : .perVertex
          ..stepRate = 1;
        for (final a in b.attributes) {
          final input = inputs.where((e) => e.name == a.name).firstOrNull;
          if (input == null) continue;
          d.attributes[input.location]
            ..bufferIndex = slot
            ..format = _vertexFormats[a.format.index]
            ..offset = a.offsetInBytes;
        }
      }
    } else {
      var stride = 0;
      for (final input in inputs) {
        final base = switch (input.type) {
          bundle.InputDataType.kFloat => 0,
          bundle.InputDataType.kUnsignedInt => 4,
          bundle.InputDataType.kSignedInt => 8,
          _ => throw UnsupportedError('Unsupported vertex input $input'),
        };
        d.attributes[input.location]
          ..bufferIndex = _stream(0)
          ..format = _vertexFormats[base + input.vecSize - 1]
          ..offset = input.offset;
        stride = math.max(stride, input.offset + input.vecSize * 4);
      }
      if (stride > 0) d.layouts[_stream(0)].stride = stride;
    }
    return d;
  }

  MTLRenderPipelineState state(_Pass pass, bool indirectCommands) {
    final target = pass.target;
    final depth = target.depthStencilAttachment?.texture;
    final colors = target.colorAttachments;
    final samples =
        colors.firstOrNull?.texture.sampleCount ?? depth?.sampleCount ?? 1;
    _ColorState? attachments;
    for (var i = colors.length - 1; i >= 0; i--) {
      final blend = pass.blend[i];
      attachments = _ColorState(
        colors[i].texture.format,
        blend != null && blend.enabled ? blend : null,
        attachments,
      );
    }
    final key = (
      vertexShader.generation,
      fragmentShader.generation,
      samples,
      depth?.format,
      attachments,
      indirectCommands,
    );
    return states.putIfAbsent(key, () {
      final desc = MTLRenderPipelineDescriptor(
        vertexFunction: vertexShader.function,
        fragmentFunction: fragmentShader.function,
        vertexDescriptor: descriptor(),
        rasterSampleCount: samples,
        supportIndirectCommandBuffers: indirectCommands,
      );
      if (depth != null) {
        desc.stencilAttachmentPixelFormat = depth.format.metal.$1;
        if (depth.format != .s8UInt) {
          desc.depthAttachmentPixelFormat = depth.format.metal.$1;
        }
      }
      for (final (i, c) in colors.indexed) {
        final attachment = desc.colorAttachments[i]
          ..pixelFormat = c.texture.format.metal.$1;
        final mode = pass.blend[i];
        if (mode != null && mode.enabled) {
          attachment
            ..isBlendingEnabled = true
            ..sourceRGBBlendFactor = _factors[mode.src.index]
            ..destinationRGBBlendFactor = _factors[mode.dst.index]
            ..sourceAlphaBlendFactor = _factors[mode.srcAlpha.index]
            ..destinationAlphaBlendFactor = _factors[mode.dstAlpha.index]
            ..rgbBlendOperation = _operations[mode.op.index]
            ..alphaBlendOperation = _operations[mode.alphaOp.index];
        }
      }
      return context.device.makeRenderPipelineState(descriptor: desc) ??
          (throw StateError(
            'Pipeline failed: ${vertexShader.name} / ${fragmentShader.name}',
          ));
    });
  }
}

const _factors = <MTLBlendFactor>[
  .zero,
  .one,
  .sourceColor,
  .oneMinusSourceColor,
  .sourceAlpha,
  .oneMinusSourceAlpha,
  .destinationColor,
  .oneMinusDestinationColor,
  .destinationAlpha,
  .oneMinusDestinationAlpha,
  .sourceAlphaSaturated,
  .blendColor,
  .oneMinusBlendColor,
  .blendAlpha,
  .oneMinusBlendAlpha,
];
const _operations = <MTLBlendOperation>[.add, .subtract, .reverseSubtract];
