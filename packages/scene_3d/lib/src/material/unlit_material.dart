import 'dart:typed_data';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/engine_lighting.dart';
import 'package:scene_3d/src/material/fmat_material.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/material/physically_based_material.dart'
    show AlphaMode, TextureTransform;
import 'package:scene_3d/src/material/texture_transform_cache.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/shader_variants/engine_sources.dart';
import 'package:scene_3d/src/texture/texture2d.dart';
import 'package:vector_math/vector_math.dart';

/// A feature an [UnlitMaterial] definition can be built with. There are none
/// yet.
/// {@category Materials}
extension type const UnlitFeature._(String name) implements FmatFeature {}

/// A material that draws geometry with a flat color or texture, ignoring
/// scene lighting.
///
/// Useful for UI overlays, debug visualization, or stylized rendering.
/// The final color is `baseColorFactor * baseColorTexture`, optionally
/// blended with the per-vertex color via [vertexColorWeight].
///
/// Wraps the `UnlitFragment` shader from the base shader library.
/// {@category Materials}
class UnlitMaterial extends Material {
  @override
  bool get participatesInDebugViews => true;

  /// The source every [UnlitMaterial] definition is made from.
  static const source = FmatSource<UnlitFeature>(unlitSourcePath);

  /// The definition a material draws with when given none.
  static final FmatDefinition<UnlitFeature> standard = FmatMaterial.define(
    source,
  );

  /// Creates an [UnlitMaterial], optionally textured.
  ///
  /// [definition] fixes the features the material can use and defaults to
  /// [standard].
  ///
  /// When [colorTexture] is null a 1×1 white placeholder is used so the
  /// final color reduces to [baseColorFactor].
  UnlitMaterial({
    FmatDefinition<UnlitFeature>? definition,
    TextureSource? colorTexture,
  }) : definition = definition ?? standard,
       baseColorTexture = colorTexture {
    if (this.definition.source != source) {
      throw ArgumentError(
        '${this.definition} is not a definition of UnlitMaterial.source.',
      );
    }
    setFragmentShaderName('UnlitFragment');
    setTextFragmentShaderNames('UnlitTextFragment');
  }

  /// The definition this material draws with.
  final FmatDefinition<UnlitFeature> definition;

  /// The raw slot source, for serialization (same value as [baseColorTexture]).
  @internal
  TextureSource? get baseColorTextureSource => baseColorTexture;

  /// The base color texture, sampled and multiplied by [baseColorFactor].
  ///
  /// Accepts a [Texture2D] or a `RenderTexture` (sampled live). An empty slot
  /// (or a render texture with no completed frame yet) samples a 1×1 white
  /// placeholder so the final color reduces to [baseColorFactor].
  TextureSource? baseColorTexture;

  /// UV transform applied to [baseColorTexture].
  TextureTransform baseColorTextureTransform = TextureTransform();

  /// Texture-coordinate channel used by [baseColorTexture].
  int baseColorTextureTexCoord = 0;

  static final Float32List _fragInfoScratch = Float32List(8);
  static final ByteData _fragInfoBytes = ByteData.sublistView(_fragInfoScratch);

  static final Float32List _maskInfoScratch = Float32List(12);
  static final ByteData _maskInfoBytes = ByteData.sublistView(_maskInfoScratch);

  static final gpu.SamplerOptions _repeatSampler = gpu.SamplerOptions(
    widthAddressMode: gpu.SamplerAddressMode.repeat,
    heightAddressMode: gpu.SamplerAddressMode.repeat,
  );

  final TextureTransformCache _textureTransform =
      TextureTransformCache.single();

  /// How the material's alpha is interpreted. [AlphaMode.opaque] ignores
  /// alpha; [AlphaMode.mask] cuts fragments below [alphaCutoff];
  /// [AlphaMode.hash] applies scale-adaptive hashed alpha testing in the
  /// opaque pass; [AlphaMode.blend] routes the material through the
  /// depth-sorted translucent pass with alpha blending.
  AlphaMode alphaMode = AlphaMode.opaque;

  /// Alpha-test threshold used when [alphaMode] is [AlphaMode.mask].
  double alphaCutoff = 0.5;

  @override
  bool get depthAlphaMasked =>
      alphaMode == AlphaMode.mask ||
      alphaMode == AlphaMode.hash ||
      _blendsAfterDepth;

  // Whether this blends only its nearest layer, whose depth draw cuts at
  // [alphaCutoff] like a masked material's.
  bool get _blendsAfterDepth =>
      alphaMode == AlphaMode.blend &&
      blending == MaterialBlending.depthPrepass &&
      blendState == null;

  @override
  void bindDepthAlphaMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {
    final params = _maskInfoScratch
      ..[0] = alphaCutoff
      // The cutoff shapes a blended surface by its texture, and the color
      // factor then fades all of it, so a fade never cuts the surface away.
      ..[1] = _blendsAfterDepth ? 1.0 : baseColorFactor.a
      ..[2] = vertexColorWeight
      ..[3] = alphaMode == AlphaMode.hash ? 1.0 : 0.0;
    packTextureTransformRecord(
      params,
      4,
      baseColorTextureTransform,
      baseColorTextureTexCoord,
    );
    pass.bindUniform(
      shader.cachedUniformSlot('MaskInfo'),
      transientsBuffer.emplace(_maskInfoBytes),
    );
    final resolved = resolveTextureSource(baseColorTexture);
    pass.bindTexture(
      shader.cachedUniformSlot('mask_texture'),
      Material.whitePlaceholder(resolved),
      sampler: samplerOrPlaceholder(
        resolved,
        textureSourceSampler(baseColorTexture) ?? _repeatSampler,
      ),
    );
  }

  @override
  bool isOpaque() => alphaMode != AlphaMode.blend;

  @override
  bool get lodCrossFades => true;

  /// Treats [baseColorTexture] and [baseColorFactor] as display-referred
  /// (final screen values) instead of scene-referred radiance.
  ///
  /// The surface is drawn past the tone curve and composited onto the
  /// resolved image, so an authored color arrives on screen unchanged. Use it
  /// for captured widgets and other UI textured into the scene;
  /// `WidgetComponent` sets it on the material it owns. The surface keeps its
  /// depth test against the scene but takes no exposure, grading, tone
  /// mapping, fog or bloom, and does not order against translucent geometry.
  ///
  /// [baseColorFactor] and vertex colors stay linear either way; with this
  /// set they are encoded to display values before tinting the texture.
  @override
  bool displayReferred = false;

  /// Linear RGBA tint multiplied with [baseColorTexture].
  ///
  /// Flutter colors (and `vector_math`'s `Colors` constants) are sRGB, so
  /// convert one with [setBaseColor] or [ColorToLinear.toLinearRgba] rather
  /// than copying its channels.
  Vector4 baseColorFactor = Colors.white;

  /// Sets [baseColorFactor] from a Flutter [Rgba], decoding it from sRGB.
  ///
  /// The surface then shows the color's widget value wherever the scene's
  /// display transform is identity, which is always for a [displayReferred]
  /// surface and under `ToneMappingMode.linear` at exposure 1 otherwise.
  void setBaseColor(Rgba color) => baseColorFactor = color.toLinearRgba();

  /// How strongly per-vertex colors influence the final color. `0`
  /// disables vertex color contribution; `1` (the default) fully
  /// applies it.
  double vertexColorWeight = 1.0;

  @internal
  @override
  bool get usesModelScale => false;

  // A subclass may read the draw's transform, so only the class itself.
  @override
  bool get bakesIntoStaticBatch => runtimeType == UnlitMaterial;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    // The text variant when the draw is glyph quads.
    final fragmentShader = fragmentShaderForLighting(lighting);

    _fragInfoScratch
      ..[0] = baseColorFactor.r
      ..[1] = baseColorFactor.g
      ..[2] = baseColorFactor.b
      ..[3] = baseColorFactor.a
      ..[4] = vertexColorWeight
      ..[5] = lodFade
      ..[6] = displayReferred ? 1.0 : 0.0
      ..[7] = alphaMode.index.toDouble();
    pass.bindUniform(
      fragmentShader.cachedUniformSlot("FragInfo"),
      transientsBuffer.emplace(_fragInfoBytes),
    );
    pass.bindUniform(
      fragmentShader.cachedUniformSlot('TextureTransform'),
      transientsBuffer.emplace(
        _textureTransform.packSingle(
          baseColorTextureTransform,
          baseColorTextureTexCoord,
        ),
      ),
    );
    final resolved = resolveTextureSource(baseColorTexture);
    pass.bindTexture(
      fragmentShader.cachedUniformSlot('base_color_texture'),
      Material.whitePlaceholder(resolved),
      sampler: samplerOrPlaceholder(
        resolved,
        textureSourceSampler(baseColorTexture) ?? _repeatSampler,
      ),
    );
    // The unlit shader carries the FogInfo block (fog.glsl) too.
    EngineLightingUniforms.bindFog(
      pass,
      fragmentShader,
      transientsBuffer,
      lighting,
    );
    EngineLightingUniforms.bindViewInfo(
      pass,
      fragmentShader,
      transientsBuffer,
      lighting,
    );
  }
}
