import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/points/points_shaders.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show DepthSurfaceKind;
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/texture/texture2d.dart';
import 'package:vector_math/vector_math.dart';

/// The outline a point's sprite draws.
/// {@category Point clouds}
enum PointShape {
  /// The whole quad, the cheapest to draw.
  square,

  /// A disc.
  circle,
}

/// The material for `PointsGeometry`. Draws each point as an unlit sprite, a
/// square, a disc, or an image, in the point's color.
///
/// Points are opaque by default. They write depth, so they need no sorting,
/// and an image cuts out where its alpha falls under [alphaCutoff]. Set
/// [translucent], or an additive [Material.blending], to blend them in the
/// translucent pass instead, where the points of one cloud draw unsorted
/// (fine for glows and soft sprites, wrong for surfaces that should hide
/// each other).
///
/// Points do not cast shadows.
/// {@category Materials}
// TODO(points-shadows): cast shadows, which needs a sprite sized in the
// light's view and a shadow fragment of its own.
class PointsMaterial extends Material {
  /// Creates a [PointsMaterial], optionally with a [sprite] image.
  PointsMaterial({this.sprite, this.shape = PointShape.circle}) {
    setFragmentShaderName('PointsFragment');
  }

  /// The outline of each sprite.
  PointShape shape;

  /// An image drawn on each point, multiplied by the point's color. Accepts
  /// a [Texture2D] or a `RenderTexture`. Null draws the bare [shape].
  TextureSource? sprite;

  /// The alpha under which an opaque point leaves a pixel untouched.
  double alphaCutoff = 0.5;

  /// Whether points blend in the translucent pass instead of drawing as
  /// opaque cutouts.
  bool translucent = false;

  /// The sampler used for [sprite].
  gpu.SamplerOptions sampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  bool isOpaque() => !translucent;

  @override
  bool get supportsShadowCasting => false;

  // The points bundle loads on first use. A scene holds its frame while it
  // loads, and points draw nothing until it arrives.
  @override
  bool get awaitsDeferredResources =>
      !pointsShadersReady() && pointsShaderLibraryPending;

  @override
  bool get drawsNothing => loadedPointsShaderLibrary == null;

  @override
  bool get drawsNothingCanChange => loadedPointsShaderLibrary == null;

  // A screen-facing sprite has no meaningful winding.
  @override
  gpu.CullMode get renderCullMode => gpu.CullMode.none;

  gpu.Shader? _depthShader;
  gpu.Shader? _depthNormalShader;

  @override
  gpu.Shader? depthSurfaceShader(DepthSurfaceKind kind) {
    final library = loadedPointsShaderLibrary;
    if (library == null || !drawsOpaque) return null;
    return switch (kind) {
      DepthSurfaceKind.linearDepth =>
        _depthShader ??= library['PointsLinearDepthFragment'],
      DepthSurfaceKind.linearDepthNormal =>
        _depthNormalShader ??= library['PointsLinearDepthNormalFragment'],
      _ => null,
    };
  }

  @override
  void bindDepthSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    bool orthographic = false,
    Matrix4? viewProjection,
  }) => _bindSprite(pass, shader, transientsBuffer);

  gpu.Shader? _maskShader;

  @override
  gpu.Shader? get objectMaskShader =>
      _maskShader ??= loadedPointsShaderLibrary?['PointsMaskFragment'];

  @override
  bool get masksElements => true;

  @override
  void bindObjectMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    ElementIdBytes? elementIds,
  }) => _bindSprite(pass, shader, transientsBuffer, elementIds: elementIds);

  // Binds the sprite block and image on [shader], one of the points fragment
  // stages.
  void _bindSprite(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    bool blended = false,
    ElementIdBytes? elementIds,
  }) {
    final info = _fragInfoScratch
      ..[0] = shape == PointShape.circle ? 1.0 : 0.0
      ..[1] = alphaCutoff
      ..[2] = blended ? 1.0 : 0.0
      ..[3] = switch (elementIds) {
        ElementIdBytes.high => 2.0,
        ElementIdBytes.low => 3.0,
        null => blending == MaterialBlending.additive ? 1.0 : 0.0,
      };
    pass.bindUniform(
      shader.cachedUniformSlot('FragInfo'),
      transientsBuffer.emplace(scratchBytesOf(info)),
    );
    final resolved = resolveTextureSource(sprite);
    pass.bindTexture(
      shader.cachedUniformSlot('sprite_texture'),
      Material.whitePlaceholder(resolved),
      sampler: samplerOrPlaceholder(
        resolved,
        textureSourceSampler(sprite) ?? sampler,
      ),
    );
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    pass.setCullMode(gpu.CullMode.none);
    _bindSprite(pass, fragmentShader, transientsBuffer, blended: !drawsOpaque);
  }
}

// Shared by every bind; emplace copies it out.
final Float32List _fragInfoScratch = Float32List(4);
