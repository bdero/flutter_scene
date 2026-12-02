/// Curated public GPU surface for custom shaders ([ShaderMaterial]), compute
/// pipelines (`CustomRenderPass.dispatchCompute`), external render targets,
/// and backend capability queries.
///
/// flutter_scene ships an internal `flutter_gpu` shim (WebGL2 or WebGPU on
/// web, and `package:flutter_gpu` on native). Low-level command-buffer, pass,
/// slot, and raw device-buffer primitives stay internal behind the higher-level
/// engine APIs in `package:flutter_scene/scene.dart` (`CustomRenderPass`,
/// `StorageBuffer`, `GpuReadbackRing`, `Texture3D`).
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
        adoptBackendTexture,
        backendTextureOf,
        externalColorTargetsSupported,
        nativeGraphicsContext,
        textureToPlatformImage,
        wrapExternalColorTarget;

export 'src/flutter/texture_images.dart' show ImageSurfaceImage, TextureAsImage;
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
        supportsIndirectDraw,
        supportsIndirectDispatch,
        supportsBufferReadback,
        supportsTextureReadback,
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
