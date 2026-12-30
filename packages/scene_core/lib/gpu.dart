/// The part of `gpu.dart` this package provides.
library;

export 'src/gpu/indexed_batch.dart';

export 'src/generated_assets/generated_asset_lookup.dart'
    show resolveShaderBundleKey;
export 'src/gpu/external_targets.dart'
    show
        adoptBackendTexture,
        backendTextureOf,
        externalColorTargetsSupported,
        nativeGraphicsContext,
        textureToPlatformImage,
        wrapExternalColorTarget;
export 'src/gpu/shared/context_loss.dart'
    show graphicsContextLost, recoverLostGraphicsContext;
export 'src/gpu/gpu.dart'
    show
        Shader,
        ShaderLibrary,
        loadShaderLibraryAsync,
        Texture,
        PixelFormat,
        StorageMode,
        ExternalTargetHandleKind,
        // Compute pipeline and backend capability surface.
        supportsCompute,
        computeLimits,
        GpuComputeLimits,
        GpuComputePipeline,
        createComputePipeline,
        supportsStorageTextures,
        supportsRenderStorageBuffers,
        supportsTexture3D,
        textureLimits,
        GpuTextureLimits,
        supportsIndirectDraw,
        supportsIndexedMultiDraw,
        createIndexedMultiDraw,
        IndexedDrawList,
        GpuIndexedMultiDraw,
        BufferView,
        supportsIndirectDispatch,
        supportsBufferReadback,
        supportsTextureReadback,
        supportsTextureFormat,
        // What an ExternalRenderTarget.surfaceFrame leases and reports.
        GpuSurface,
        GpuSurfaceFrame,
        GpuPresentStatus,
        SamplerOptions,
        MinMagFilter,
        MipFilter,
        SamplerAddressMode,
        // Value types a caller-declared vertex layout and index buffer need.
        IndexType,
        VertexFormat,
        VertexStepMode;
