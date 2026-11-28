/// Curated public GPU surface for the custom-shader ([ShaderMaterial])
/// workflow.
///
/// flutter_scene ships an internal `flutter_gpu` shim (a WebGL2 backend on
/// web; a zero-cost re-export of `package:flutter_gpu` on native). Most of it
/// is implementation detail. This library exposes only the handful of types a
/// caller needs to author a custom material: load a compiled shader bundle and
/// hand its fragment shader to a [ShaderMaterial].
///
/// ```dart
/// import 'package:flutter_scene/gpu.dart' as gpu;
///
/// final library = await gpu.loadShaderLibraryAsync(
///   await gpu.resolveShaderBundleKey('my'),
/// );
/// final material = ShaderMaterial(fragmentShader: library!['MyFragment']!);
/// ```
library;

export 'src/generated_assets/generated_asset_lookup.dart'
    show resolveShaderBundleKey;
export 'src/gpu/external_targets.dart'
    show
        externalColorTargetsSupported,
        nativeGraphicsContext,
        textureToPlatformImage,
        wrapExternalColorTarget;

export 'src/gpu/indirect_buffer.dart'
    show
        DispatchIndirectArgs,
        DrawIndexedIndirectArgs,
        DrawIndirectArgs,
        IndirectDrawBuffer;
export 'src/gpu/readback_ring.dart' show GpuReadbackCallback, GpuReadbackRing;
export 'src/gpu/storage_buffer.dart' show StorageBuffer;

export 'src/gpu/gpu.dart'
    show
        Shader,
        ShaderLibrary,
        loadShaderLibraryAsync,
        Texture,
        PixelFormat,
        StorageMode,
        DeviceBuffer,
        BufferView,
        ExternalTargetHandleKind,
        // Compute pipeline and pass primitives.
        supportsCompute,
        computeLimits,
        GpuComputeLimits,
        GpuComputePipeline,
        GpuComputePass,
        GpuStorageBufferSlot,
        createComputePipeline,
        createComputePass,
        getStorageBufferSlot,
        supportsStorageTextures,
        supportsRenderStorageBuffers,
        bindRenderPassStorageBuffer,
        supportsTexture3D,
        supportsIndirectDraw,
        supportsIndirectDispatch,
        supportsBufferReadback,
        supportsTextureReadback,
        drawIndirectPass,
        drawIndexedIndirectPass,
        readBufferAsync,
        readTextureAsync,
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
