part of 'instance_culling.dart';

const _idStream = VertexBufferDescriptor(
  strideInBytes: 4,
  stepMode: gpu.VertexStepMode.instance,
  attributes: [
    VertexAttributeDescriptor(
      name: 'instance_id',
      format: gpu.VertexFormat.uint32,
    ),
  ],
);

final class _IdKernel {
  _IdKernel(gpu.Shader shader, this.vertex)
    : pipeline = gpu.createComputePipeline(shader),
      bounds = gpu.getStorageBufferSlot(shader, 'InstanceBounds'),
      ids = gpu.getStorageBufferSlot(shader, 'InstanceIds'),
      commands = gpu.getStorageBufferSlot(shader, 'InstanceCommands'),
      depths = gpu.getStorageBufferSlot(shader, 'DepthLevels'),
      recovery = gpu.getStorageBufferSlot(shader, 'RecoveryDispatch'),
      records = gpu.getStorageBufferSlot(vertex, 'InstanceRecords'),
      info = shader.cachedUniformSlot('InstanceIdInfo');

  final gpu.Shader vertex;
  final gpu.GpuComputePipeline pipeline;
  final gpu.GpuStorageBufferSlot bounds,
      ids,
      commands,
      depths,
      recovery,
      records;
  final gpu.UniformSlot info;
  final unusedDispatch = CulledInstances._output(12);
  final unusedDepth = CulledInstances._output(4);
}

// Shared by all split draws in this view. The first opaque phase produces
// one hierarchy. On the same queue, history reads precede this frame's
// overwrite even with several command buffers in flight.
final class InstanceVisibilityPass {
  InstanceVisibilityPass(this.camera);
  final Object camera;
  static final _histories = Expando<_VisibilityHistory>();
  final _work = <(_IdBatch, _Inputs)>[];
  final pending = <(RenderItem, List<CulledInstances>)>[];
  _VisibilityHistory? _history;

  List<CulledInstances> _enqueue(
    gpu.CommandBuffer commands,
    RenderItem item,
    _IdBatch batch,
    _Inputs inputs,
    Size2D size,
  ) {
    final temporal = batch.temporal;
    final history = temporal
        ? (_history ??= _histories[camera] ??= _VisibilityHistory())
        : null;
    final previous =
        history != null &&
        history.width == size.width &&
        history.height == size.height &&
        history.levels?.buffer.isValid == true;
    batch.floats[50] = previous ? history.sign : 0;
    if (previous) batch.floats.setAll(64, history.clip.storage);
    batch._dispatch(
      commands,
      inputs,
      temporal ? 4 : 3,
      previous ? history.levels! : batch.kernel.unusedDepth,
    );
    _work.add((batch, inputs));
    pending.add((item, batch.remaining));
    return batch.initial;
  }

  void refine(
    gpu.CommandBuffer commands,
    gpu.Texture depth,
    Matrix4 clip,
    bool reversed,
  ) {
    activeRenderCounters.instanceDepthSplits++;
    final history = _history;
    // Reduction and recovery share a serial pass. The GPU consumes the
    // dispatch size written during prediction before the opaque draw.
    final pass = gpu.createComputePass(commands);
    try {
      final levels = _IdBatch._pyramid!._reduce(
        commands,
        depth,
        depth.width,
        depth.height,
        reversed: reversed,
        history: history,
        existingPass: pass,
      );
      for (final (batch, inputs) in _work) {
        batch._dispatch(
          commands,
          inputs,
          batch.temporal ? 6 : 5,
          levels,
          existingPass: pass,
        );
      }
      if (history != null) {
        history.clip.setFrom(clip);
        history.width = depth.width;
        history.height = depth.height;
        history.sign = reversed ? -1 : 1;
        history.levels = levels;
      }
    } finally {
      pass.end();
    }
  }
}

final class _VisibilityHistory {
  final clip = Matrix4.zero();
  int width = 0, height = 0;
  double sign = 0;
  gpu.BufferView? levels;
}

bool _split(InstancedMesh mesh) =>
    mesh.gpuOcclusionMode == InstanceOcclusion.temporal ||
    mesh.gpuOcclusionMode == InstanceOcclusion.lodFirst;

final class _IdBatch {
  _IdBatch(
    gpu.ShaderLibrary library,
    this.mesh,
    _Inputs inputs,
    this.count, {
    _IdBatch? reuse,
  }) : kernel = _kernel ??= _IdKernel(
         library['CullInstanceIds']!,
         library['InstanceIdVertex']!,
       ),
       ids =
           reuse?.ids ??
           CulledInstances._output(
             4 * count * (1 + mesh.gpuLods.length + (_split(mesh) ? 1 : 0)),
           ),
       arguments =
           reuse?.arguments ??
           CulledInstances._output(
             20 *
                     (1 + mesh.gpuLods.length) *
                     (mesh.gpuOcclusionMode == InstanceOcclusion.temporal
                         ? 2
                         : 1) +
                 (_split(mesh) ? 4 : 0),
           ) {
    final geometries = [
      mesh.geometry,
      for (final level in mesh.gpuLods) level.geometry,
    ];
    for (final (i, geometry) in geometries.indexed) {
      final streams = geometry.instancedVertexLayout!.buffers;
      draws.add(
        CulledInstances._(
          geometry,
          inputs.flipped,
          gpu.BufferView(
            ids.buffer,
            offsetInBytes: 4 * count * i,
            lengthInBytes: 4 * count,
          ),
          gpu.BufferView(
            arguments.buffer,
            offsetInBytes: 20 * i,
            lengthInBytes: 20,
          ),
          idShader: kernel.vertex,
          idLayout: VertexLayoutDescriptor(
            buffers: [...streams.take(streams.length - 1), _idStream],
          ),
          records: inputs.records,
          recordSlot: kernel.records,
        ),
      );
    }
    for (final (i, level) in mesh.gpuLods.indexed) {
      floats[52 + i] = level.belowPixels;
    }
  }

  static _IdKernel? _kernel;
  static _DepthPyramid? _pyramid;
  final _IdKernel kernel;
  final InstancedMesh mesh;
  final int count;
  final gpu.BufferView ids, arguments;
  late final recoveryDispatch = CulledInstances._output(12);
  final draws = <CulledInstances>[];
  bool get temporal => mesh.gpuOcclusionMode == InstanceOcclusion.temporal;
  late final initial = temporal ? draws : [draws.first];
  // The queued tail is disjoint from all instance-rate vertex ranges. In
  // temporal mode the second pass refills those ranges with recovered IDs.
  late final remaining = temporal
      ? [
          for (final (i, draw) in draws.indexed)
            CulledInstances._(
              draw.geometry,
              draw.flipped,
              draw.vertices,
              gpu.BufferView(
                arguments.buffer,
                offsetInBytes: 20 * (draws.length + i),
                lengthInBytes: 20,
              ),
              idShader: draw.idShader,
              idLayout: draw.idLayout,
              records: draw.records,
              recordSlot: draw.recordSlot,
            ),
        ]
      : draws.sublist(1);
  final words = Uint32List(80);
  late final floats = Float32List.view(words.buffer);

  bool matches(InstancedMesh source, _Inputs inputs) =>
      identical(source, mesh) &&
      identical(draws.first.records, inputs.records) &&
      draws.every(
        (draw) =>
            draw.geometry.vertexStreamCount + 1 ==
            draw.idLayout!.buffers.length,
      );

  static bool supported(RenderItem item, InstancedMesh mesh) {
    if (!gpu.supportsRenderStorageBuffers ||
        item.instanceAttributeFloats != 0 ||
        item.material.vertexShaderForGeometry(item.geometry) != null ||
        !identical(mesh.geometry, item.geometry)) {
      return false;
    }
    final base = mesh.geometry;
    bool standard(Geometry g) =>
        !g.hasCustomAttributes &&
        identical(g.vertexShader, baseShaderLibrary['UnskinnedVertex']);
    if (!standard(base)) return false;
    final bounds = base.localBounds;
    for (final level in mesh.gpuLods) {
      final g = level.geometry;
      final box = g.localBounds;
      if (bounds == null ||
          box == null ||
          !bounds.intersectsWithVector3(box.min) ||
          !bounds.intersectsWithVector3(box.max) ||
          !standard(g) ||
          g.morphTargets != null ||
          !g.drawsInstancesTogether ||
          g.indirectDrawBuffer != null ||
          g.drawElementCount == 0 ||
          g.sourceWindingFlipped != base.sourceWindingFlipped) {
        return false;
      }
    }
    return true;
  }

  List<CulledInstances> encode(
    gpu.CommandBuffer commands,
    _Inputs inputs,
    Float32List planes,
    Matrix4 clip,
    Vector3 eye,
    Vector3 forward,
    Size2D dimensions,
    DepthRaster raster,
    TransientTexturePool? pool,
    InstanceVisibilityPass? visibility,
    RenderItem item,
  ) {
    floats
      ..setRange(0, 24, planes)
      ..setAll(24, clip.storage)
      ..setAll(40, eye.storage)
      ..setAll(44, forward.storage)
      ..[48] = dimensions.width
      ..[49] = dimensions.height
      ..[51] = raster.reversed ? -1 : 1;
    for (final (i, draw) in draws.indexed) {
      words[56 + i] = draw.geometry.drawElementCount;
    }
    words[61] = draws.length;
    final material = mesh.material;
    gpu.BufferView? depths;
    if (mesh.gpuOcclusionCulling &&
        pool != null &&
        material.depthPrepassParticipates &&
        !material.depthAlphaMasked &&
        material.coverageSurfaceShader == null &&
        material.depthBias == 0 &&
        material.depthLayer == 0 &&
        _DepthPyramid.supported(dimensions)) {
      final pyramid = _pyramid ??= _DepthPyramid(
        EngineComputeShaders.request()!['ReduceInstanceDepth']!,
      );
      if (_split(mesh)) {
        if (visibility != null && (temporal || draws.length > 1)) {
          return visibility._enqueue(commands, item, this, inputs, dimensions);
        }
        _dispatch(commands, inputs, 0, kernel.unusedDepth);
        return draws;
      }
      final draw = draws.first;
      final pipeline = tryResolvePipeline(
        kernel.vertex,
        pyramid.fragment,
        vertexLayout: draw.idLayout,
      );
      if (pipeline != null) {
        _dispatch(commands, inputs, 1, kernel.unusedDepth);
        depths = pyramid.build(
          commands,
          pool,
          pipeline,
          draw,
          material.renderCullMode,
          raster,
          clip,
          eye,
          forward,
          dimensions,
        );
      }
    }
    _dispatch(
      commands,
      inputs,
      depths == null ? 0 : 2,
      depths ?? kernel.unusedDepth,
    );
    return draws;
  }

  void _dispatch(
    gpu.CommandBuffer commands,
    _Inputs inputs,
    int mode,
    gpu.BufferView depths, {
    gpu.GpuComputePass? existingPass,
  }) {
    words[60] = 0;
    words[62] = mode;
    words[63] = _DepthPyramid.levelCount;
    final reset = existingPass == null;
    final indirect = _split(mesh) && gpu.supportsIndirectDispatch;
    final pass = existingPass ?? gpu.createComputePass(commands);
    try {
      pass
        ..bindPipeline(kernel.pipeline)
        ..bindStorageBuffer(kernel.bounds, inputs.bounds)
        ..bindStorageBuffer(kernel.ids, ids)
        ..bindStorageBuffer(kernel.commands, arguments)
        ..bindStorageBuffer(kernel.depths, depths)
        // Do not bind the indirect argument buffer for writing in recovery.
        ..bindStorageBuffer(
          kernel.recovery,
          reset && indirect ? recoveryDispatch : kernel.unusedDispatch,
        );
      if (reset) {
        pass
          ..bindUniform(
            kernel.info,
            uniformTransients.emplace(scratchBytesOf(words)),
          )
          ..dispatch(1);
      }
      words[60] = count;
      pass.bindUniform(
        kernel.info,
        uniformTransients.emplace(scratchBytesOf(words)),
      );
      if (!reset && indirect) {
        pass.dispatchIndirect(recoveryDispatch.buffer);
      } else {
        pass.dispatch((count + 63) ~/ 64);
      }
    } finally {
      if (existingPass == null) pass.end();
    }
  }
}

// The occluder draw, reduction and final cull are consecutive on one queue.
// Reuse the scratch levels across meshes and views, never across that boundary
// as history. This also handles camera cuts and moving occluders.
final class _DepthPyramid {
  _DepthPyramid(gpu.Shader shader)
    : reduce = gpu.createComputePipeline(shader),
      levels = gpu.getStorageBufferSlot(shader, 'DepthLevels'),
      source = shader.cachedUniformSlot('occluder_depth'),
      info = shader.cachedUniformSlot('DepthLevelInfo');

  static const levelCount = 5;
  final fragment = baseShaderLibrary['LinearDepthFragment']!;
  final gpu.GpuComputePipeline reduce;
  final gpu.GpuStorageBufferSlot levels;
  final gpu.UniformSlot source, info;
  final _sampler = gpu.SamplerOptions();
  final _axis = Float32List(4);
  final _params = Uint32List(8);
  late final _mapping = Float32List.view(_params.buffer);
  gpu.BufferView? _scratch;

  static bool supported(Size2D size) {
    final limits = gpu.computeLimits;
    return !size.isEmpty &&
        size.width == size.width.toInt() &&
        size.height == size.height.toInt() &&
        size.width <= 8192 &&
        size.height <= 8192 &&
        limits.maxWorkgroupSize.$2 >= 8 &&
        limits.maxSharedMemoryBytes >= 256 &&
        size.width <= 32 * limits.maxWorkgroupCount.$1 &&
        size.height <= 32 * limits.maxWorkgroupCount.$2;
  }

  gpu.BufferView build(
    gpu.CommandBuffer commands,
    TransientTexturePool pool,
    gpu.RenderPipeline pipeline,
    CulledInstances draw,
    gpu.CullMode cullMode,
    DepthRaster raster,
    Matrix4 clip,
    Vector3 eye,
    Vector3 forward,
    Size2D size,
  ) {
    final w = size.width.toInt(), h = size.height.toInt();
    final color = pool.acquireScoped(
      TransientTextureDescriptor.color(
        width: w,
        height: h,
        format: gpu.PixelFormat.r32Float,
        debugName: 'instance_occluders',
      ),
    );
    final depth = pool.acquireScoped(
      TransientTextureDescriptor(
        width: w,
        height: h,
        format: raster.depthStencilFormat,
        storageMode: gpu.StorageMode.deviceTransient,
        enableShaderReadUsage: false,
        debugName: 'instance_depth',
      ),
    );
    try {
      final pass = commands.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(texture: color, clearValue: Vector4.all(1e30)),
          depthStencilAttachment: gpu.DepthStencilAttachment(
            texture: depth,
            depthClearValue: raster.clearDepth,
            depthStoreAction: gpu.StoreAction.dontCare,
          ),
        ),
      );
      pass
        ..bindPipeline(pipeline)
        ..setDepthWriteEnable(true)
        ..setDepthCompareOperation(raster.nearerOrEqual)
        ..setColorBlendEnable(false)
        ..setPrimitiveType(draw.geometry.primitiveType)
        ..setCullMode(cullMode)
        ..setWindingOrder(
          draw.flipped
              ? gpu.WindingOrder.clockwise
              : gpu.WindingOrder.counterClockwise,
        );
      draw.geometry.bindGeometryBuffers(pass);
      setCurrentDrawDepthOffset(raster, 0, 0);
      bindUnskinnedFrameInfo(
        pass,
        uniformTransients,
        draw.idShader!,
        clip,
        eye,
      );
      _axis.setAll(0, forward.storage);
      pass.bindUniform(
        fragment.cachedUniformSlot('DepthInfo'),
        uniformTransients.emplace(scratchBytesOf(_axis)),
      );
      draw.bindInstances(pass);
      draw.geometry.drawIndirect(pass, draw.arguments);
      return _reduce(commands, color, w, h);
    } finally {
      pool.releaseScoped(depth);
      pool.releaseScoped(color);
    }
  }

  gpu.BufferView _reduce(
    gpu.CommandBuffer commands,
    gpu.Texture color,
    int w,
    int h, {
    bool reversed = false,
    _VisibilityHistory? history,
    gpu.GpuComputePass? existingPass,
  }) {
    var length = 0, x = w, y = h;
    for (var i = 0; i < levelCount; i++) {
      x = (x + 1) ~/ 2;
      y = (y + 1) ~/ 2;
      length += x * y;
    }
    final existing = history == null ? _scratch : history.levels;
    final outputLevels =
        existing != null &&
            existing.buffer.isValid &&
            existing.lengthInBytes >= length * 4
        ? existing
        : CulledInstances._output(length * 4);
    if (history == null) _scratch = outputLevels;
    _params[0] = w;
    _params[1] = h;
    _mapping[4] = reversed ? -1 : 1;
    final pass = existingPass ?? gpu.createComputePass(commands);
    try {
      pass
        ..bindPipeline(reduce)
        ..bindStorageBuffer(levels, outputLevels)
        ..bindTexture(source, color, sampler: _sampler)
        ..bindUniform(info, uniformTransients.emplace(scratchBytesOf(_params)))
        ..dispatch((w + 31) ~/ 32, (h + 31) ~/ 32);
    } finally {
      if (existingPass == null) pass.end();
    }
    return outputLevels;
  }
}
