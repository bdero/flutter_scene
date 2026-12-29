/// The contracts for implementing a Scene GPU backend outside this package.
///
/// Install a [GpuBackend] with [installGpuBackend] alongside the host from
/// `package:scene_core/host.dart`, before creating any GPU resources. The
/// renderer calls [initializeGpuBackend] during startup. Backends reading
/// compiled shader bundles can use `package:scene_core/shader_bundle.dart`.
///
/// Applications using a backend should use `package:scene_core/gpu.dart`.
library;

export 'src/gpu/api/_gpu.dart'
    show
        GpuBackend,
        GpuIndexedMultiDraw,
        IndexedDrawList,
        GpuContext,
        GpuHost,
        installGpuBackend,
        initializeGpuBackend,
        isGpuBackendInstalled,
        isGpuBackendInitialized,
        gpuContext,
        gpuHost,
        DeviceBuffer,
        HostBuffer,
        BumpHostBuffer,
        BufferView,
        HostImage,
        HostImageFormat,
        StorageMode,
        PixelFormat,
        Texture,
        TextureType,
        TextureCompressionFamily,
        TextureRegion,
        Surface,
        GpuSurface,
        GpuSurfaceFrame,
        GpuPresentStatus,
        GpuImageSurface,
        GpuImageSurfaceFrame,
        SamplerOptions,
        MinMagFilter,
        MipFilter,
        SamplerAddressMode,
        Shader,
        ShaderLibrary,
        ShaderStage,
        UniformSlot,
        VertexFormat,
        VertexStepMode,
        VertexAttribute,
        VertexBuffer,
        VertexLayout,
        IndexType,
        PrimitiveType,
        CullMode,
        WindingOrder,
        PolygonMode,
        CommandBuffer,
        CompletionCallback,
        CompletionStatus,
        RenderPipeline,
        RenderPass,
        RenderTarget,
        ColorAttachment,
        DepthStencilAttachment,
        LoadAction,
        StoreAction,
        ColorBlendEquation,
        BlendFactor,
        BlendOperation,
        DepthRange,
        Scissor,
        Viewport,
        CompareFunction,
        StencilConfig,
        StencilFace,
        StencilOperation,
        GpuComputePipeline,
        GpuComputePass,
        GpuStorageBufferSlot,
        PipelinePending,
        deferUnbuiltPipelines;
export 'src/gpu/shared/encoded_image_types.dart' show MipContent, fitWithin;
export 'src/gpu/shared/external_target.dart' show ExternalTargetHandleKind;
export 'src/gpu/shared/gpu_capabilities.dart' show GpuCapabilities, GpuHostTier;
export 'src/gpu/shared/gpu_compute_limits.dart' show GpuComputeLimits;
export 'src/gpu/shared/shader_library_sources.dart'
    show
        ShaderLibrarySource,
        registerShaderLibrarySource,
        bumpShaderLibraryGeneration;
export 'src/gpu/shared/texture_size_search.dart' show searchMaxTextureSize;
