import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart' show Matrix4, Plane, Vector3;
import 'package:scene_3d/src/clipping.dart';

import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show DepthSurfaceKind;
import 'package:scene_core/src/generated_assets/generated_assets.dart'
    show debugViewsEntrySuffix, engineAssetPackage;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/blend_state.dart';
import 'package:scene_3d/src/material/dfg_lut.dart';
import 'package:scene_3d/src/material/dfg_lut_data.dart';

import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene_3d/src/material/environment.dart';
import 'package:scene_3d/src/material/fragment_variants.dart';
import 'package:scene_3d/src/material/shader_features.dart';
import 'package:scene_3d/src/material/instance_attributes.dart';
import 'package:scene_3d/src/material/physically_based_material.dart';
import 'package:scene_3d/src/material/unlit_material.dart';
import 'package:scene_3d/src/material/vertex_attributes.dart';
import 'package:scene_3d/src/render/custom_render_pass.dart';
import 'package:scene_3d/src/render/planar_reflection.dart';
import 'package:scene_3d/src/render_texture.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/texture/texture2d.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/material/material_blending.dart';

int _sceneInputsRevision = 0;

/// Receiver for live material property or shader mutations.
@internal
abstract interface class MaterialMutationListener {
  void onMaterialMutated();
}

final List<WeakReference<MaterialMutationListener>> _materialMutationListeners =
    [];

/// Registers [listener] via a weak reference so undisposed scenes can still
/// be collected while active views wake on material mutations.
@internal
void addMaterialMutationListener(MaterialMutationListener listener) {
  for (var i = _materialMutationListeners.length - 1; i >= 0; i--) {
    final target = _materialMutationListeners[i].target;
    if (target == null) {
      _materialMutationListeners.removeAt(i);
    } else if (identical(target, listener)) {
      return;
    }
  }
  _materialMutationListeners.add(WeakReference(listener));
}

/// Unregisters [listener] added via [addMaterialMutationListener].
@internal
void removeMaterialMutationListener(MaterialMutationListener listener) {
  _materialMutationListeners.removeWhere((ref) {
    final target = ref.target;
    return target == null || identical(target, listener);
  });
}

/// Notifies active scenes that a material property or shader changed so
/// sleeping on-demand views repaint.
@internal
void notifyMaterialMutated() {
  for (var i = _materialMutationListeners.length - 1; i >= 0; i--) {
    final target = _materialMutationListeners[i].target;
    if (target == null) {
      _materialMutationListeners.removeAt(i);
    } else {
      target.onMaterialMutated();
    }
  }
}

/// Changes whenever live material metadata changes its scene inputs.
@internal
int get materialSceneInputsRevision => _sceneInputsRevision;

/// Invalidates cached scene-input summaries after material hot reload.
@internal
void markMaterialSceneInputsChanged() {
  _sceneInputsRevision++;
  notifyMaterialMutated();
}

/// Resolves a texture-slot value to the texture to sample this frame.
///
/// A [RenderTexture] resolves to its latest completed frame (null before
/// the first render, so the slot's placeholder applies).
@internal
gpu.Texture? resolveTextureSource(TextureSource? source) =>
    source?.sampledTexture;

/// The sampler a texture-slot value asks for, or null to use the material's
/// default (only when there is no source; every [TextureSource] carries one).
@internal
gpu.SamplerOptions? textureSourceSampler(TextureSource? source) =>
    source?.sampledSampler;

/// The sampler a shared placeholder texture binds with.
///
/// GLES keeps sampler state on the texture object, so a placeholder bound to
/// several slots of one draw is sampled with whichever sampler was applied
/// last. Point sampling reads its single texel exactly, so binding every
/// placeholder this way keeps each slot's result independent of bind order.
@internal
final gpu.SamplerOptions placeholderSampler = gpu.SamplerOptions();

/// [sampler], or [placeholderSampler] when [texture] is null and a
/// placeholder fills the slot.
@internal
gpu.SamplerOptions samplerOrPlaceholder(
  gpu.Texture? texture,
  gpu.SamplerOptions sampler,
) => texture == null ? placeholderSampler : sampler;

/// The bytes of an element's 24-bit index one element id image holds, in
/// green and blue. Two images hold the whole index, since alpha may not
/// survive a readback.
@internal
enum ElementIdBytes {
  /// Bits 16 to 23 in green and 8 to 15 in blue.
  high,

  /// Bits 0 to 7 in green.
  low,
}

/// Base class for shading a [MeshPrimitive].
///
/// A material owns the fragment shader plus any per-material parameters
/// (colors, factors, textures) bound when the primitive is drawn. The
/// built-in subclasses are [UnlitMaterial] (constant color / texture)
/// and [PhysicallyBasedMaterial] (PBR metallic-roughness with image-based
/// lighting). Custom subclasses can be implemented by overriding
/// [bind] and supplying their own fragment shader.
///
/// The default [bind] enables back-face culling with native counter-clockwise
/// winding.
/// {@category Materials}
abstract class Material {
  static gpu.Texture? _whitePlaceholderTexture;

  /// Returns a 1×1 opaque-white texture, lazily created on first use.
  ///
  /// Used as a default for missing color textures so shader code can
  /// always sample without conditionals.
  static gpu.Texture getWhitePlaceholderTexture() {
    if (_whitePlaceholderTexture != null) {
      return _whitePlaceholderTexture!;
    }
    _whitePlaceholderTexture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      1,
      1,
    );
    if (_whitePlaceholderTexture == null) {
      throw Exception('Failed to create white placeholder texture.');
    }
    _whitePlaceholderTexture!.overwrite(
      Uint32List.fromList(<int>[0xFFFFFFFF]).buffer.asByteData(),
    );
    return _whitePlaceholderTexture!;
  }

  /// Returns [texture] if non-null, otherwise [getWhitePlaceholderTexture].
  static gpu.Texture whitePlaceholder(gpu.Texture? texture) {
    return texture ?? getWhitePlaceholderTexture();
  }

  static gpu.Texture? _transparentPlaceholderTexture;

  /// Returns a 1x1 fully transparent texture, lazily created on first use.
  ///
  /// Composites as a no-op under premultiplied source-over, so a pass whose
  /// layer is absent this frame can bind it and blend nothing.
  static gpu.Texture getTransparentPlaceholderTexture() {
    if (_transparentPlaceholderTexture != null) {
      return _transparentPlaceholderTexture!;
    }
    final texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      1,
      1,
    );
    texture.overwrite(Uint32List.fromList(<int>[0]).buffer.asByteData());
    _transparentPlaceholderTexture = texture;
    return texture;
  }

  static gpu.Texture? _normalPlaceholderTexture;

  /// Returns a 1×1 "flat" tangent-space normal texture (`(0.5, 0.5, 1)`),
  /// lazily created on first use.
  ///
  /// Used as a default for missing normal maps so shader code can always
  /// sample without conditionals.
  static gpu.Texture getNormalPlaceholderTexture() {
    if (_normalPlaceholderTexture != null) {
      return _normalPlaceholderTexture!;
    }
    _normalPlaceholderTexture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      1,
      1,
    );
    if (_normalPlaceholderTexture == null) {
      throw Exception('Failed to create normal placeholder texture.');
    }
    _normalPlaceholderTexture!.overwrite(
      Uint32List.fromList(<int>[0xFFFF7F7F]).buffer.asByteData(),
    );
    return _normalPlaceholderTexture!;
  }

  /// Returns [texture] if non-null, otherwise [getNormalPlaceholderTexture].
  static gpu.Texture normalPlaceholder(gpu.Texture? texture) {
    return texture ?? getNormalPlaceholderTexture();
  }

  static gpu.Texture? _blackPlaceholderTexture;

  /// Returns a 1×1 opaque-black texture, lazily created on first use.
  ///
  /// Used as the specular source for [EnvironmentMap.empty] so the shader
  /// can sample an "atlas" that contributes no reflection.
  static gpu.Texture getBlackPlaceholderTexture() {
    if (_blackPlaceholderTexture != null) {
      return _blackPlaceholderTexture!;
    }
    _blackPlaceholderTexture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      1,
      1,
    );
    if (_blackPlaceholderTexture == null) {
      throw Exception('Failed to create black placeholder texture.');
    }
    _blackPlaceholderTexture!.overwrite(
      Uint32List.fromList(<int>[0xFF000000]).buffer.asByteData(),
    );
    return _blackPlaceholderTexture!;
  }

  static gpu.Texture? _brdfLutTexture;
  static EnvironmentMap? _defaultEnvironmentMap;

  /// Returns the precomputed BRDF lookup texture used by the PBR
  /// fragment shader for environment-map specular sampling.
  ///
  /// Loaded by [initializeStaticResources]; throws if accessed before
  /// initialization completes.
  @internal
  static gpu.Texture getBrdfLutTexture() {
    if (_brdfLutTexture == null) {
      throw Exception('BRDF LUT texture has not been initialized.');
    }
    return _brdfLutTexture!;
  }

  /// Returns the package's built-in procedural "studio" image-based
  /// lighting environment (see [EnvironmentMap.studio]), built once and
  /// memoized.
  ///
  /// Used as the [Scene]-wide default when no environment is configured.
  static EnvironmentMap getDefaultEnvironmentMap() {
    return _defaultEnvironmentMap ??= EnvironmentMap.studio();
  }

  /// Builds the shared BRDF/LTC lookup atlas.
  ///
  /// Called by the [Scene] constructor; rendering is gated on the returned
  /// [Future] completing. The texture is built once and reused. The physical
  /// material shaders load separately, on first use or through
  /// `Scene.preload`.
  static Future<void> initializeStaticResources() async {
    if (_brdfLutTexture == null) {
      // A page fetches the area light tables when a scene first holds an
      // area light. Read from disk they cost nothing to load up front.
      final tables = kIsWeb ? null : _readAreaLightTables();
      final dfg = await _loadDfgTable();
      final ltc = await tables;
      _brdfLutTexture = buildBrdfLutTexture(
        ltcHalfData: ltc,
        dfgHalfData: dfg,
        reserveLtcTiles: true,
      );
      if (ltc == null) {
        _dfgTable = dfg;
      } else {
        _areaLightTablesReady = true;
      }
    }
  }

  static Future<Uint16List> _readAreaLightTables() async {
    final ltc = await defaultAssetSource.load(
      'packages/$engineAssetPackage/assets/ltc.bin',
    );
    return ltc.buffer.asUint16List(ltc.offsetInBytes, ltc.lengthInBytes ~/ 2);
  }

  // The DFG tile, kept until the area light tables join it in the atlas.
  static Uint16List? _dfgTable;
  static bool _areaLightTablesReady = false;
  static bool _areaLightTablesFailed = false;
  static Future<void>? _areaLightTablesLoad;

  /// Whether the tables rect, tube and sphere area lights are shaded with
  /// are in the lookup texture. A scene that holds such a light keeps its
  /// last frame until they are.
  @internal
  static bool get areaLightTablesReady => _areaLightTablesReady;

  /// Completes when an in-flight load of the area light tables settles, or
  /// null when none is in flight. Never completes with an error.
  @internal
  static Future<void>? get areaLightTablesLoad =>
      _areaLightTablesReady ? null : _areaLightTablesLoad;

  /// Starts the area light tables loading without awaiting them, for a scene
  /// that has just come to hold an area light. A failure is reported once,
  /// and area lights then shade without them.
  @internal
  static void requestAreaLightTables() {
    if (_areaLightTablesReady ||
        _areaLightTablesLoad != null ||
        _areaLightTablesFailed) {
      return;
    }
    _areaLightTablesLoad = loadAreaLightTables().then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        _areaLightTablesFailed = true;
        reportEngineError(
          error,
          stack,
          context:
              'while loading the area light tables. Rect, tube and sphere '
              'area lights shade without them',
        );
      },
    );
  }

  /// Whether a scene should wait for the area light tables: they are not in
  /// yet and their load has not failed.
  @internal
  static bool get awaitsAreaLightTables =>
      !_areaLightTablesReady && !_areaLightTablesFailed;

  /// Loads the area light tables into the lookup texture, for
  /// `Scene.preload`. Retries after a failure and completes with it.
  @internal
  static Future<void> loadAreaLightTables() async {
    if (_areaLightTablesReady) return;
    _areaLightTablesFailed = false;
    await initializeStaticResources();
    if (_areaLightTablesReady) return;
    final ltc = await _readAreaLightTables();
    if (_areaLightTablesReady) return;
    _brdfLutTexture!.overwrite(
      ByteData.sublistView(
        brdfLutHalfData(ltcHalfData: ltc, dfgHalfData: _dfgTable),
      ),
    );
    _dfgTable = null;
    _areaLightTablesReady = true;
  }

  /// Reads the precomputed DFG table, or integrates it off the current isolate
  /// when the asset is missing (an app bundling its own trimmed copy of the
  /// package's assets).
  ///
  /// The integration is 4.19 M Monte-Carlo samples, a few hundred
  /// milliseconds of solid CPU, which is why it never runs on the isolate that
  /// renders. It is also why the fallback is loud. Losing the asset costs
  /// every cold start that time for a table that is the same bytes on every
  /// device, and silently paying it is worse than being told.
  static Future<Uint16List> _loadDfgTable() async {
    String? fallbackReason;
    try {
      final data = await defaultAssetSource.load(
        'packages/$engineAssetPackage/assets/dfg.bin',
      );
      if (data.lengthInBytes == kDfgLutPackedBytes) {
        return unpackDfgHalfData(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      }
      fallbackReason =
          'it is ${data.lengthInBytes} bytes, expected $kDfgLutPackedBytes';
    } catch (error) {
      fallbackReason = 'it could not be read ($error)';
    }
    final message =
        'flutter_scene: the bundled dfg.bin is unusable, '
        '$fallbackReason. Integrating the environment BRDF instead, which '
        'costs a few hundred milliseconds of CPU at every cold start. Ship '
        "the package's assets unmodified to avoid it.";
    debugPrint(message);
    assert(false, message);
    return compute<Object?, Uint16List>(
      _integrateDfgTable,
      null,
      debugLabel: 'flutter_scene environment BRDF integration',
    );
  }

  static Uint16List _integrateDfgTable(Object? _) => buildDfgLutHalfData();

  /// The name of this material, used for identification.
  ///
  /// The importers set it from the source asset's material name; empty when
  /// the source material is unnamed or the material was created directly.
  String name = '';

  /// Whether to render both faces of triangles drawn with this material
  /// (glTF's `material.doubleSided`). When true, [bind] disables back-face
  /// culling so the geometry is visible from both sides; otherwise back faces
  /// are culled. Defaults to false. The runtime importer sets it from the glTF
  /// material.
  ///
  /// Turn it on only for geometry that needs it: culling is what hides the
  /// coincident faces of pieces placed back to back, which flicker against
  /// each other once both sides draw.
  bool doubleSided = false;

  /// Optional linear RGB shadow transmittance tint for translucent materials
  /// (such as stained glass or colored acrylic).
  ///
  /// Applies to directional shadows (except [DirectionalShadowFilter.vsm]).
  /// When any translucent shadow-casting mesh sets this, the directional shadow
  /// atlas adds companion transmission tiles and upgrades from R32F to RGBA32F
  /// (about 8x atlas memory). Rendered as a single unblended depth-tested pass,
  /// so the nearest colored caster wins and overlapping colored panes do not
  /// multiply together. Null by default (zero extra shadow cost).
  Vector3? shadowTransmissionColor;

  /// Optional custom blend equation for translucent rendering.
  ///
  /// When null (the default), translucent draws use premultiplied source-over
  /// blending ([MaterialBlendState.premultiplied]) with zero per-draw state
  /// changes. Setting it draws the material in the translucent pass even when
  /// it is otherwise opaque, as [blending] does, and wins over [blending].
  MaterialBlendState? blendState;

  /// The blend a translucent draw uses, [blendState] when set and the
  /// [blending] preset otherwise. Null is premultiplied source over.
  @internal
  MaterialBlendState? get resolvedBlendState =>
      blendState ?? blendStateFor(blending);

  /// World-space offset toward the camera used for coplanar surface details.
  /// Positive values keep an overlay in front of its supporting surface
  /// without modifying its node transform. Zero and negative values leave the
  /// draw position unchanged.
  ///
  /// A fixed world offset buys fewer depth-buffer steps as camera distance
  /// grows, so an overlay that holds up close can flicker far away. Prefer
  /// [depthLayer], which holds at every distance. Billboards, sprites, line
  /// segments, and splats ignore this; they honor [depthLayer].
  double depthBias = 0.0;

  /// Which surface wins where this material's geometry and another's lie in
  /// the same plane. A surface with a higher layer draws over coplanar
  /// surfaces with a lower one, at any distance and on every backend.
  ///
  /// Use it for overlays that sit on a surface (a sign or screen on a wall,
  /// a road marking, a decal quad, a rug): place the overlay at the surface or
  /// slightly in front of it and give it layer 1, an overlay on that overlay
  /// layer 2, and so on. Negative layers let a ground yield to everything
  /// placed on it. Two different materials at the same layer that overlap in
  /// one plane flicker (z-fighting), so give them different layers or keep
  /// them apart.
  ///
  /// Each layer moves the surface toward the camera in the vertex stage by a
  /// quarter of a pixel's worth of its own depth slope plus a few
  /// depth-buffer steps (more far from the world origin, where float rounding
  /// is coarser). That beats the rasterizer's rounding on a surface seen at a
  /// grazing angle, costs nothing per fragment, and never moves anything on
  /// screen by more than a fraction of a pixel. Curved layered meshes get a
  /// larger offset near their silhouettes. Clamped to `-8..8`. Shadow maps
  /// ignore it. Defaults to 0.
  int get depthLayer => _depthLayer;
  set depthLayer(int value) {
    _depthLayer = value.clamp(-kMaxDepthLayer, kMaxDepthLayer);
  }

  int _depthLayer = 0;

  /// Where draws with this material go within their pass, lowest first. It
  /// sorts ahead of `Node.renderOrder`, so it picks a bucket for a whole
  /// class of surfaces and the node order sorts within it.
  ///
  /// Use it to pin which translucent layer blends over which where depth
  /// sorting cannot tell (lane paint, then shadow decals, then markers, all
  /// lying on one road). The order spans the whole pass, so a layer drawn
  /// after glass also draws over the glass in front of it; give surfaces that
  /// sit behind everything else negative orders so the rest keeps the
  /// default 0. Pair it with [depthLayer] for surfaces that share a plane.
  /// Shadow maps ignore it. Defaults to 0.
  double renderOrder = 0.0;

  /// How this material's color combines with what is drawn behind it.
  ///
  /// Anything but [MaterialBlending.normal] draws in the translucent pass,
  /// back to front and without writing depth, even when the material is
  /// otherwise opaque. Defaults to [MaterialBlending.normal].
  MaterialBlending blending = MaterialBlending.normal;

  /// Whether the renderer draws this material in the opaque pass: it is
  /// opaque ([isOpaque]) and blends normally.
  @internal
  bool get drawsOpaque =>
      blending == MaterialBlending.normal && blendState == null && isOpaque();

  /// A rank in `0..2` from this material's creation order, which the
  /// automatic coplanar tie-break (`Scene.coplanarTieBreak`) turns into a
  /// small depth offset. Consecutively created materials always differ.
  @internal
  final int tieBreakRank = _nextTieBreakRank();

  static int _tieBreakCounter = 0;
  static int _nextTieBreakRank() => _tieBreakCounter++ % 3;

  /// Per-draw level-of-detail cross-fade coverage for a blended draw, set by
  /// the encoder right before [bind] and written into the material's
  /// `FragInfo.fade`, which scales its opacity. 1 draws at full opacity; a
  /// value in (0, 1) or its negative complement (see lod_fade.glsl) draws at
  /// that fraction. Opaque draws always bind 1, since their dithered coverage
  /// comes from the main pass's coverage pre-draw. Only materials with
  /// [lodCrossFades] honor it.
  @internal
  double lodFade = 1.0;

  /// Whether screen-space contact shadows ([DirectionalLight.contactShadows])
  /// darken this material. Defaults to true.
  ///
  /// Turn it off for thin, dense, alpha-tested cards such as grass, which the
  /// contact march reads as solid slabs and so darkens almost completely in
  /// full sun. The material still casts contact shadows, and shadow maps
  /// still apply. Only lit materials read the term.
  // TODO(contact-shadow-casters): a caster opt-out (a caster bit in the
  // depth prepass) would also stop such cards darkening the ground beside
  // them.
  bool receivesContactShadows = true;

  /// World-space planes that cut this material's draws, on top of the
  /// scene's. Whatever lies on the negative side of any of them (where
  /// [Plane.distanceToVector3] is below zero) is not drawn, casts no shadow
  /// and is missed by scene raycasts. At most [kMaxClipPlanes] apply.
  ///
  /// The planes are read every frame, so moving one in place animates the
  /// cut. Meshes and line geometry are cut. Billboards, splats and text are
  /// not, nor is a material that writes its own depth or one drawn past the
  /// tone curve. A blended material that is cut draws only its nearest
  /// surface and writes depth, since the cut is resolved by a depth pre-draw.
  /// So a `MaterialBlending.orderIndependent` surface blends in sorted order
  /// while it is cut, and `MaterialBlending.depthPrepass` is cut as it is.
  // TODO(clip-planes): cut billboards, splats, text, depth-writing and
  // display-referred materials, whose fragments need a world position of
  // their own to test.
  List<Plane> get clipPlanes => _clipPlanes;
  List<Plane> _clipPlanes = const [];
  set clipPlanes(List<Plane> value) {
    _clipPlanes = value;
    clipInUse = true;
  }

  /// A box that cuts away whatever of this material's draws lies outside it,
  /// on top of [clipPlanes] and the scene's own.
  SectionBox? get sectionBox => _sectionBox;
  SectionBox? _sectionBox;
  set sectionBox(SectionBox? value) {
    _sectionBox = value;
    if (value != null) clipInUse = true;
  }

  /// Whether `Scene.clipPlanes` and `Scene.sectionBox` cut this material's
  /// draws. Turn it off for what should stay whole in a sectioned scene,
  /// such as a ground plane or a gizmo.
  bool clipsToScene = true;

  /// Whether `Scene.sectionCapMaterial` fills the faces the scene's clip
  /// planes cut through meshes drawn with this material. Turn it off for a
  /// surface that is not closed (a sheet, a ground plane), which would leave
  /// stray fill.
  bool capsSections = true;

  /// Whether still meshes of this material can be merged into a static
  /// batch: it shades a mesh the same wherever the mesh's vertices are
  /// placed, and reads nothing from the draw's own transform.
  @internal
  bool get bakesIntoStaticBatch => false;

  /// Whether this material's fragment writes a depth of its own, which the
  /// engine's coverage pre-draw cannot match.
  @internal
  bool get overridesDepth => false;

  /// Whether this material brings planes of its own.
  @internal
  bool get hasOwnClip => _clipPlanes.isNotEmpty || _sectionBox != null;

  /// A hash of the planes this material last packed for a draw.
  @internal
  int clipSignature = 0;

  /// Whether this material cross-fades between levels of detail. An opaque
  /// draw of one that is mid-fade takes the coverage pre-draw, which dithers
  /// it against the adjacent level. The built-in lit and unlit materials do.
  @internal
  bool get lodCrossFades => false;

  /// The owning render item's punctual-light slice, set by the encoder right
  /// before [bind] and written into `FragInfo.radiance_blend.zw`. The lit
  /// materials loop the `[lightListOffset, +lightListCount)` range of the
  /// per-frame light-index buffer, so each item shades only the lights that
  /// reach it. Both default to 0 (no punctual lights).
  @internal
  int lightListOffset = 0;
  @internal
  int lightListCount = 0;

  /// The owning render item's light channels, set by the encoder right before
  /// [bind]. Gates the primary directional light and, in froxel mode, each
  /// froxel record's 24-bit channel mask. Defaults to `0xFF` (every channel).
  @internal
  int lightChannelMask = 0xFF;

  /// The owning render item's `Node.receivesShadows`, set by the encoder
  /// before it picks this material's shader and before [bind]. False leaves
  /// shadows out of the draw's needed shader features, so it draws with a
  /// variant built without them where there is one, and packs the shadow
  /// terms away for a shader that still samples them.
  @internal
  bool drawReceivesShadows = true;

  /// Whether a draw lit by [lighting] samples shadows, which takes a frame
  /// that renders them and a drawing node that receives them. The same rule
  /// leaves shadows out of the draw's needed shader features.
  @internal
  bool samplesShadows(Lighting lighting) =>
      lighting.shadowMap != null && drawReceivesShadows;

  /// The draw's model scale (world-space lengths of the model transform's
  /// basis vectors), set by the encoder right before [bind] and packed into
  /// `FragInfo.model_scale`. Scales local-space lengths like the transmission
  /// volume thickness into world units. An instanced draw carries its node's
  /// scale (not per-instance), and a skinned draw its node's (not per-joint).
  @internal
  double modelScaleX = 1.0;
  @internal
  double modelScaleY = 1.0;
  @internal
  double modelScaleZ = 1.0;

  /// Whether this material's shader reads the model scale, so a draw at
  /// another scale has to bind it again.
  @internal
  bool get usesModelScale => true;

  /// The winding the draw being bound for needs, so [bind] does not set one
  /// the draw then has to change.
  @internal
  gpu.WindingOrder drawWindingOrder = gpu.WindingOrder.counterClockwise;

  /// Sets [modelScaleX]/[modelScaleY]/[modelScaleZ] from [transform]'s basis
  /// vector lengths. Called by the encoder with the drawn world transform.
  @internal
  void setModelScaleFromTransform(Matrix4 transform) {
    final s = transform.storage;
    modelScaleX = math.sqrt(s[0] * s[0] + s[1] * s[1] + s[2] * s[2]);
    modelScaleY = math.sqrt(s[4] * s[4] + s[5] * s[5] + s[6] * s[6]);
    modelScaleZ = math.sqrt(s[8] * s[8] + s[9] * s[9] + s[10] * s[10]);
  }

  // The variants this material declared for itself, by first-lane features,
  // each a loaded shader or an entry name. Unused while it draws from a
  // family.
  final Map<int, Object> _declaredVariants = {};
  int _mainVariantBits = 0;
  final List<int> _namedTwinBits = [];
  FragmentVariants? _ownVariants;
  FragmentVariants? _variantFamily;

  static final int _shadowsBit = ShaderFeature3D.shadows.bit;
  static final int _cubeBit = ShaderFeature3D.radianceCube.bit;
  static final int _textBit = ShaderFeature3D.text.bit;
  static final int _debugViewsBit = ShaderFeature3D.debugViews.bit;

  FragmentVariants? get _variants =>
      _variantFamily ?? _ownVariants ?? _buildOwnVariants();

  /// The family the variants this material declared belong to, which the
  /// variants a link hook built for this app under that name join. Null for
  /// a material no hook builds variants of.
  @internal
  @protected
  String? get fragmentVariantFamilyName => _variantFamilyName;
  String? _variantFamilyName;
  @internal
  @protected
  set fragmentVariantFamilyName(String? value) {
    if (value == _variantFamilyName) return;
    _variantFamilyName = value;
    _ownVariants = null;
  }

  FragmentVariants? _buildOwnVariants() {
    if (!_declaredVariants.containsKey(_mainVariantBits)) return null;
    return _ownVariants = FragmentVariants(family: _variantFamilyName, [
      // The main variant leads, which makes it [fragmentShader].
      for (final bits in [
        _mainVariantBits,
        ..._declaredVariants.keys.where((bits) => bits != _mainVariantBits),
      ])
        ...switch (_declaredVariants[bits]!) {
          final String name => [
            FragmentVariant.named(ShaderKey.lanes(bits, 0), name),
            // The twin built with the surface debug views, dropped when the
            // bundle has none.
            FragmentVariant.named(
              ShaderKey.lanes(bits | _debugViewsBit, 0),
              '$name$debugViewsEntrySuffix',
            ),
          ],
          final shader => [
            FragmentVariant.loaded(
              ShaderKey.lanes(bits, 0),
              shader as gpu.Shader,
            ),
          ],
        },
    ]);
  }

  /// Declares the fragment shader this material draws with for a draw needing
  /// [features], as a loaded [shader] or the [name] of an entry in the
  /// engine's shader libraries. Passing neither removes the variant.
  ///
  /// The variant declared first, or by [setFragmentShader] or
  /// [setFragmentShaderName], is [fragmentShader]. [fragmentShaderForLighting]
  /// picks among them for each draw.
  @internal
  @protected
  void declareFragmentVariant(
    ShaderKey features, {
    gpu.Shader? shader,
    String? name,
  }) {
    assert(shader == null || name == null);
    assert(features.lane1 == 0);
    final value = shader ?? name;
    if (value == null) {
      _declaredVariants.remove(features.lane0);
    } else {
      if (_declaredVariants.isEmpty) _mainVariantBits = features.lane0;
      _declaredVariants[features.lane0] = value;
    }
    _ownVariants = null;
  }

  /// Replaces every variant this material declared with [variants], each a
  /// loaded shader and the features it carries. The first is
  /// [fragmentShader].
  @internal
  @protected
  void setFragmentVariants(List<(ShaderKey, gpu.Shader)> variants) {
    _variantFamily = null;
    _declaredVariants.clear();
    _namedTwinBits.clear();
    _mainVariantBits = variants.first.$1.lane0;
    for (final (features, shader) in variants) {
      assert(features.lane1 == 0);
      _declaredVariants[features.lane0] = shader;
    }
    _ownVariants = null;
  }

  /// Draws with the variants of [family], which several materials share, in
  /// place of any this material declared.
  @internal
  @protected
  void setFragmentVariantFamily(FragmentVariants family) {
    _variantFamily = family;
  }

  // Replaces the main variant, with [bits] as its features.
  void _setMainVariant(int bits, Object value) {
    _variantFamily = null;
    _declaredVariants.remove(_mainVariantBits);
    for (final twin in _namedTwinBits) {
      _declaredVariants.remove(twin);
    }
    _namedTwinBits.clear();
    _mainVariantBits = bits;
    _declaredVariants[bits] = value;
    _ownVariants = null;
  }

  // Removes the variants for cube radiance without text.
  void _removeCubeVariants() {
    _declaredVariants.removeWhere(
      (bits, _) => (bits & (_cubeBit | _textBit)) == _cubeBit,
    );
    _ownVariants = null;
  }

  /// The fragment shader used when rendering geometry with this material.
  ///
  /// Subclasses assign this in their constructor, either directly with
  /// [setFragmentShader] or, for a shader from [baseShaderLibrary], by name
  /// with [setFragmentShaderName]. A name is resolved on first access and
  /// cached, so the lookup happens once (at render time) rather than per
  /// draw. Throws if accessed before a shader has been assigned, or before
  /// the base shader bundle has loaded for a named shader.
  gpu.Shader get fragmentShader {
    final resolved = _variants?.first;
    if (resolved == null) {
      throw Exception('Fragment shader has not been set');
    }
    return resolved;
  }

  /// Assigns the fragment [shader] used when this material is drawn.
  void setFragmentShader(gpu.Shader shader) => _setMainVariant(0, shader);

  /// Assigns the fragment shader by [name] from [baseShaderLibrary].
  ///
  /// The shader is resolved lazily on first use and then cached, so a
  /// material can be constructed before [Scene.initializeStaticResources]
  /// has loaded the base shader bundle. The shader is only needed at render
  /// time, which the engine already defers until the bundle is ready.
  ///
  /// [cubeName] is the twin built for the cubemap radiance layout, needed by
  /// any shader that samples the environment (see [radianceCubeFragmentShader]).
  ///
  /// [noShadowName] and [noShadowCubeName] are the twins built with
  /// `FLUTTER_SCENE_SKIP_SHADOWS`, selected for a draw with no shadow atlas
  /// bound (see [fragmentShaderForLighting]). A material without them always
  /// draws with the full shaders.
  void setFragmentShaderName(
    String name, {
    String? cubeName,
    String? noShadowName,
    String? noShadowCubeName,
  }) {
    // An entry with a no-shadow twin is the one that samples the atlas.
    _setMainVariant(noShadowName == null ? 0 : _shadowsBit, name);
    _removeCubeVariants();
    if (noShadowName != null) {
      _declaredVariants[0] = noShadowName;
      _namedTwinBits.add(0);
    }
    if (cubeName != null) {
      final bits = _cubeBit | (noShadowCubeName == null ? 0 : _shadowsBit);
      _declaredVariants[bits] = cubeName;
      _namedTwinBits.add(bits);
    }
    if (noShadowCubeName != null) {
      _declaredVariants[_cubeBit] = noShadowCubeName;
      _namedTwinBits.add(_cubeBit);
    }
  }

  /// Assigns the text variants of this material's shaders, by name from
  /// [baseShaderLibrary]: the same shading over glyph coverage, for glyph
  /// quads.
  @internal
  void setTextFragmentShaderNames(
    String name, {
    String? cubeName,
    String? noShadowName,
    String? noShadowCubeName,
  }) {
    _declaredVariants.removeWhere((bits, _) => (bits & _textBit) != 0);
    _declaredVariants[_textBit | (noShadowName == null ? 0 : _shadowsBit)] =
        name;
    if (noShadowName != null) _declaredVariants[_textBit] = noShadowName;
    if (cubeName != null) {
      _declaredVariants[_textBit |
              _cubeBit |
              (noShadowCubeName == null ? 0 : _shadowsBit)] =
          cubeName;
    }
    if (noShadowCubeName != null) {
      _declaredVariants[_textBit | _cubeBit] = noShadowCubeName;
    }
    _ownVariants = null;
  }

  /// Whether this material can shade glyph quads, carrying text variants of
  /// its shaders: the built-in unlit and physically based materials, and a
  /// `.fmat` declaring `text: true`. A text component under a material
  /// without them draws with a plain unlit material instead.
  // TODO(text-shader-material): a way for a raw shader material to supply
  // text variants.
  @internal
  bool get supportsTextGlyphs =>
      _variants?.relevant.has(ShaderFeature3D.text) ?? false;

  /// The environment this material lights a draw with: its own override, or
  /// the scene's.
  @internal
  EnvironmentMap drawEnvironment(Lighting lighting) => lighting.environmentMap;

  /// Assigns the already-loaded variant built with
  /// `FLUTTER_SCENE_RADIANCE_CUBE`, the counterpart of [setFragmentShader]
  /// for a material that samples the environment.
  void setRadianceCubeFragmentShader(gpu.Shader? shader) {
    _removeCubeVariants();
    if (shader != null) _declaredVariants[_cubeBit] = shader;
  }

  /// The variant compiled for a cubemap prefiltered radiance, or null when
  /// this material does not sample the environment.
  ///
  /// Backends differ in the radiance layout they can build and each variant
  /// declares only its own sampler type, so a material that reads the
  /// environment carries one shader per layout and picks by the environment
  /// bound for the draw.
  @internal
  gpu.Shader? get radianceCubeFragmentShader {
    final variants = _variants;
    if (variants == null) return null;
    final cube = variants.firstFeatures.withFeature(
      ShaderFeature3D.radianceCube,
    );
    return variants.exactly(cube) ??
        variants.exactly(cube.withoutFeature(ShaderFeature3D.shadows)) ??
        variants.exactly(cube.withFeature(ShaderFeature3D.shadows));
  }

  /// The material features every draw of this material needs, as first-lane
  /// bits of [ShaderFeature3D].
  @internal
  @protected
  int get materialShaderFeatureBits => 0;

  /// The first-lane [ShaderFeature3D] bits a draw of this material under
  /// [lighting] needs, which [fragmentShaderForLighting] resolves to a
  /// variant.
  // TODO(lean-lighting-fallback): draw with a broader variant until a leaner
  // one's pipeline is ready once Flutter GPU can build a pipeline off the
  // calling thread and report when it is done. Today the backend pipeline is
  // created inside the first draw that uses it, so there is nothing to wait
  // on; a runtime tier switch costs that draw's frame unless warmUp compiled
  // both tiers (Scene.warmUp's allShadingTiers).
  // TODO(lean-lighting-pruning): leave the lean twins out of the bundle when
  // `lighting_features` compiles out all six features, since the full entries
  // are then identical.
  int _neededShaderFeatureBits(Lighting lighting, FragmentVariants variants) {
    // Variants that differ only by text and the debug views, an unlit
    // material's, are chosen without looking at the lighting.
    final choice = variants.choiceBits;
    if ((choice & ~(_textBit | _debugViewsBit)) == 0) {
      final text =
          lighting.drawsTextGlyphs && (variants.relevant.lane0 & _textBit) != 0;
      return (text ? _textBit : materialShaderFeatureBits) |
          (lighting.surfaceDebugViews ? _debugViewsBit : 0);
    }
    final env = drawEnvironment(lighting);
    return neededShaderFeatureBits(
      material: materialShaderFeatureBits,
      shadows: lighting.shadowMap != null,
      receivesShadows: drawReceivesShadows,
      radianceCube: lighting.environmentMap.usesCubeRadianceLayout,
      debugViews: lighting.surfaceDebugViews,
      text:
          lighting.drawsTextGlyphs && (variants.relevant.lane0 & _textBit) != 0,
      lighting: lightingShaderFeatureBits(
        frame: lighting.lightingShaderFeatureBits,
        parallaxBox:
            env.parallaxBoxCenter != null && env.parallaxBoxHalfExtents != null,
        compiledOut: compiledOutLightingFeatures,
      ),
    );
  }

  ShaderVariant? _variantForLighting(Lighting lighting) {
    final variants = _variants;
    if (variants == null) return null;
    return variants.resolve(_neededShaderFeatureBits(lighting, variants));
  }

  /// Whether this material draws with its cubemap-radiance variant for
  /// [lighting], which is also what decides the radiance texture bound to it.
  ///
  /// False when the material carries no cube variant, so a material that was
  /// built without one keeps its 2D sampler and is bound a 2D texture rather
  /// than a mismatched cubemap.
  ///
  /// Both decisions must come from here. Picking the shader and the texture
  /// separately lets a material fall back to its 2D sampler while the bound
  /// environment hands it a cubemap, which no sampler can read; it then
  /// samples whatever texture the unit still held, which is silent on
  /// backends that leave nothing there and garbage on the ones that do.
  @internal
  bool usesRadianceCubeVariant(Lighting lighting) {
    final variant = _variantForLighting(lighting);
    return variant != null && (variant.features.lane0 & _cubeBit) != 0;
  }

  /// Whether [fragmentShaderForLighting] picks a variant built without
  /// shadows for [lighting] (no shadows this frame, or a node that does not
  /// receive them), which is also what decides whether the `shadow_map`
  /// sampler (which that variant does not declare) gets bound. Both
  /// decisions must come from here, like [usesRadianceCubeVariant].
  @internal
  bool usesNoShadowVariant(Lighting lighting) {
    if (samplesShadows(lighting)) return false;
    final variants = _variants;
    if (variants == null || (variants.relevant.lane0 & _shadowsBit) == 0) {
      return false;
    }
    final variant = variants.resolve(
      _neededShaderFeatureBits(lighting, variants),
    );
    return (variant.features.lane0 & _shadowsBit) == 0;
  }

  /// Selects this material's fragment shader for the frame lighting state.
  ///
  /// The draw's needs are a key of [ShaderFeature3D]s, and the variant that
  /// matches its layout features (text, the radiance layout) and carries the
  /// optional ones it needs (shadows, each lighting feature, the surface
  /// debug views) at the least cost wins. A layout mismatch would hand a
  /// sampler a texture it cannot read, while an unused optional feature only
  /// costs dead code.
  @internal
  gpu.Shader fragmentShaderForLighting(Lighting lighting) {
    final variants = _variants;
    if (variants == null) {
      throw Exception('Fragment shader has not been set');
    }
    return variants.shaderOf(
      variants.resolve(_neededShaderFeatureBits(lighting, variants)),
    );
  }

  /// Whether this material has no fragment shader to draw with under
  /// [lighting] yet, because the one it needs is still to arrive. A draw
  /// that finds so is left out, and its frame is not shown.
  ///
  /// Only an engine bundle split into chunks ever leaves one to arrive.
  @internal
  bool fragmentShaderAwaited(Lighting lighting) {
    final variants = _variants;
    if (variants == null) return false;
    return variants.awaits(_neededShaderFeatureBits(lighting, variants));
  }

  /// The vertex shader this material supplies for a geometry's [variant]
  /// (`'unskinned'` / `'skinned'` for the color pass, `'depth'` for the
  /// position-only depth/shadow pass; see [Geometry.materialVertexVariant]),
  /// or null to use the engine's standard vertex shader for the geometry.
  ///
  /// The base class supplies none, so drawing is unchanged. A `.fmat` with a
  /// `vertex { }` block (see [FmatMaterial]) returns the matching
  /// generated variant, which the encoder pairs with this material's fragment
  /// shader.
  @internal
  gpu.Shader? materialVertexShader(String variant) => null;

  /// The vertex shader this material supplies for [geometry], or null when
  /// the geometry's own one runs. [depth] asks for the position-only
  /// `'depth'` variant. A geometry with no [Geometry.materialVertexVariant]
  /// builds its vertices in its own shader, so it never takes one.
  @internal
  gpu.Shader? vertexShaderForGeometry(Geometry geometry, {bool depth = false}) {
    final variant = geometry.materialVertexVariant;
    if (variant == null) return null;
    return materialVertexShader(depth ? 'depth' : variant);
  }

  /// The per-instance attributes this material declares, or null when it
  /// declares none. A `.fmat` `instance_attributes` block declares them, as
  /// does a raw `ShaderMaterial` constructed with `instanceAttributes`.
  ///
  /// The schema widens the instance-rate vertex buffer, so it is part of the
  /// pipeline's vertex layout as well as of what an instanced mesh accepts.
  @internal
  InstanceAttributeSchema? get instanceAttributes => null;

  /// Whether the depth-style passes (shadow maps, the depth prepass) must run
  /// this material's full vertex variant for [geometry] rather than the
  /// position-only one. True when a `vertex { }` stage can read custom or
  /// per-instance attributes, which the position-only path does not fetch, so
  /// geometry built in the vertex shader casts the shadow it draws.
  @internal
  bool needsFullVertexForDepth(Geometry geometry) =>
      vertexShaderForGeometry(geometry) != null &&
      (geometry.hasCustomAttributes ||
          instanceAttributes != null ||
          (vertexAttributes != null &&
              vertexAttributes!.attributes.isNotEmpty));

  /// The custom vertex attributes this material's own vertex shaders read, or
  /// null to bind every stream the geometry carries (a raw `ShaderMaterial`,
  /// whose inputs the engine cannot see).
  ///
  /// TODO(raw-shader-vertex-attributes): let a raw `ShaderMaterial` declare
  /// its attributes so a geometry's extra streams stop breaking its pipeline.
  @internal
  VertexAttributeSchema? get vertexAttributes => null;

  /// The custom vertex attributes a draw reads when it runs [materialVertex]
  /// (this material's vertex shader for the pass, or null for the engine's).
  /// Engine vertex shaders read none.
  @internal
  VertexAttributeSchema? vertexAttributesFor(gpu.Shader? materialVertex) =>
      materialVertex == null ? VertexAttributeSchema.none : vertexAttributes;

  /// Binds this material's vertex-stage uniforms to [vertexShader], called by
  /// the encoder only when it used a material-supplied vertex shader (see
  /// [materialVertexShader]). The base implementation is a no-op; a material
  /// with vertex-stage parameters binds them here.
  @internal
  void bindVertexStage(
    gpu.RenderPass pass,
    gpu.Shader vertexShader,
    TransientWriter transientsBuffer,
  ) {}

  /// The vertex shader that runs this material's vertex stage at this frame
  /// and at the last one for the velocity pass, or null when the engine's
  /// motion vectors already cover [geometry].
  ///
  /// A `.fmat` material with a displacing `vertex { }` hook returns its
  /// generated velocity variant for unskinned geometry.
  @internal
  gpu.Shader? velocityVertexShaderForGeometry(Geometry geometry) => null;

  // TODO(vertex-stage-velocity): let a material opt out, for a hook whose
  // motion is too small to pay a second draw for. That needs a `.fmat` key.
  /// Whether this material's vertex stage may have moved [geometry]'s
  /// vertices since the last frame with the node standing still, which takes
  /// a draw in the velocity pass.
  ///
  /// [frameSerial] counts the frames a scene drew, negative when there is
  /// none to count. [cameraMoved] is whether the view's camera changed
  /// position.
  @internal
  bool vertexStageMoved(
    Geometry geometry, {
    required int frameSerial,
    required bool cameraMoved,
  }) => false;

  /// Binds the vertex-stage uniforms of [velocityVertexShaderForGeometry].
  ///
  /// [frameSerial] is as in [vertexStageMoved], so the material keeps one
  /// set of last-frame parameters per frame, whatever draws it.
  @internal
  void bindVelocityVertexStage(
    gpu.RenderPass pass,
    gpu.Shader vertexShader,
    TransientWriter transientsBuffer, {
    required int frameSerial,
  }) {}

  /// Binds this material's render-pass state, uniforms, and textures.
  ///
  /// The base implementation sets this material's cull mode and the winding
  /// the draw needs, counter-clockwise unless its transform is mirrored
  /// (accepting right-handed model-space CCW front faces).
  /// Subclasses must call `super.bind` and then bind any per-material uniforms
  /// and textures expected by their fragment shader. [lighting] carries the
  /// IBL [EnvironmentMap] (and its intensity) plus the analytic lights and
  /// shadow resources that materials shade against.
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    pass.setCullMode(renderCullMode);
    pass.setWindingOrder(drawWindingOrder);
  }

  /// The face-culling mode geometry drawn with this material renders with.
  ///
  /// Passes that draw the geometry without calling [bind] (the depth/normal
  /// prepass behind SSAO and SSR) read this to cull the same faces the color
  /// pass does. If they disagree, a double-sided material's back faces are
  /// missing from the prepass and screen-space effects sample the wrong
  /// (farther) surface where a front face is actually drawn.
  ///
  /// A double-sided material culls no face, opaque or translucent. The
  /// translucent pass draws a double-sided mesh twice, its back faces and then
  /// its front faces, so the near side blends over the far side whatever the
  /// triangle order.
  @internal
  gpu.CullMode get renderCullMode =>
      doubleSided ? gpu.CullMode.none : gpu.CullMode.backFace;

  /// Whether this material casts shadows though it is not opaque, through
  /// its shadow [depthSurfaceShader]. Translucent materials cast none
  /// otherwise; glyph quads blend their coverage but cast where it is
  /// solid.
  @internal
  bool get castsShadowWhenTranslucent => false;

  /// Whether this translucent material writes the nearest fragment depth.
  ///
  /// Most alpha-blended surfaces leave this off. Refractive surfaces can turn
  /// it on so nearer glass wins within one draw even when its triangles are not
  /// ordered back-to-front.
  @internal
  bool get translucentDepthWrite => false;

  /// Whether this translucent material joins the visible-surface depth that
  /// depth of field and depth-reading custom passes see. Defaults to
  /// [translucentDepthWrite].
  @internal
  bool get translucentEffectsDepth => translucentDepthWrite;

  /// Whether this material's geometry joins the camera depth prepass that
  /// feeds the screen-space chain (ambient occlusion, contact shadows,
  /// reflections, depth of field).
  ///
  /// Opaque materials do; translucent ones normally do not (the chain wants
  /// the opaque scene). A translucent surface that must be known to the
  /// screen-space chain, the shadow catcher, overrides this to true so
  /// occlusion is evaluated at its own depth instead of the backdrop's.
  @internal
  // A display-referred surface is composited past the scene's depth, so it
  // must not seed the prepass that ambient occlusion and reflections read.
  bool get depthPrepassParticipates => drawsOpaque && !displayReferred;

  /// Whether this material can cast shadows through the shadow pass.
  ///
  /// False when a `writes_depth_override` material fell back without its own
  /// depth passes, so shadow casters skip it instead of casting proxy depth.
  @internal
  bool get supportsShadowCasting => true;

  /// Whether this material emulates `min`/`max` blending in its fragment shader
  /// against `scene_opaque_color` on backends without hardware min/max blend.
  @internal
  bool get emulatesMinMaxInShader => false;

  /// Whether this material currently draws nothing at all, keeping its render
  /// items out of every pass (color, depth prepass, shadows).
  ///
  /// Refreshed per frame by the scene pre-pass, so a material can toggle it
  /// live. The base material always draws; the shadow catcher returns true at
  /// `shadowIntensity == 0` as a true early-out. An override that is not
  /// constant must override [drawsNothingCanChange] too.
  @internal
  bool get drawsNothing => false;

  /// Whether [drawsNothing] can still change while this material stays
  /// assigned, with nothing marking the nodes that draw it (a shader that is
  /// still loading, an intensity that can reach zero).
  ///
  /// The scene pre-pass skips nodes that settled, and re-reads the items of
  /// such a material every frame instead.
  @internal
  bool get drawsNothingCanChange => false;

  /// Whether this material needs a resource that is still loading (the
  /// physical shader bundle) to draw correctly. A scene holds its frames while
  /// any of its materials says so.
  @internal
  bool get awaitsDeferredResources => false;

  /// The depth test geometry drawn with this material uses in the translucent
  /// pass. `lessEqual` (the default) occludes against the opaque scene;
  /// `always` draws regardless, for a projection volume whose own faces are
  /// not the surface being shaded (see `DecalNode`).
  @internal
  gpu.CompareFunction get depthCompare => gpu.CompareFunction.lessEqual;

  /// Whether geometry rendered with this material is fully opaque.
  ///
  /// The renderer uses this, with [blending], to split draws into the opaque
  /// and translucent passes (see [SceneEncoder]). Translucent draws are
  /// depth-sorted and drawn after the opaque pass with blending enabled.
  bool isOpaque() {
    return true;
  }

  /// Whether this material's color is display-referred (already final screen
  /// values) rather than scene-referred radiance.
  ///
  /// A display-referred surface is drawn into its own layer past the tone
  /// curve and composited onto the resolved image, so its colors survive
  /// exactly. Captured widgets are the motivating case, and
  /// `WidgetComponent` turns it on for the material it owns. The surface is
  /// still depth-tested against the scene, but it receives no exposure,
  /// grading, tone mapping, fog, bloom or depth of field, and it is not
  /// ordered against translucent geometry.
  ///
  /// A material that returns true must write display-encoded color
  /// premultiplied by alpha, not linear HDR.
  bool get displayReferred => false;

  /// Whether this material's fragment shader declares the `DebugViewInfo`
  /// block and switches on it (see `material_debug.glsl`), so the scene's
  /// surface debug views can show its resolved surface.
  ///
  /// Every engine material and every `.fmat` participates. A raw
  /// [ShaderMaterial] opts in through its constructor after including the
  /// hook; one that does not is drawn through the engine's fallback debug
  /// shader while a view is active, which serves the geometry and identity
  /// channels and stripes everything else.
  @internal
  bool get participatesInDebugViews => false;

  /// Whether this material draws the surface debug views itself under
  /// [lighting]: it participates, and the shader it draws with was built with
  /// them (flutter_scene's `debug_views` hook user-define, or the shader's own
  /// `FLUTTER_SCENE_DEBUG_VIEWS`). Otherwise an active view draws it through
  /// the fallback debug shader. Both decisions, the shader and whether to bind
  /// `DebugViewInfo`, must come from here.
  @internal
  bool drawsDebugViews(Lighting lighting) =>
      participatesInDebugViews &&
      fragmentShaderForLighting(
            lighting,
          ).cachedUniformSlot('DebugViewInfo').sizeInBytes !=
          null;

  /// Per-frame engine inputs this material samples, produced only when a
  /// visible material asks for them: [RenderInput.depth] binds the linear
  /// scene depth of the opaque geometry (forcing the depth prepass), and
  /// [RenderInput.opaqueSceneColor] binds the accumulated scene color behind
  /// the current draw, and [RenderInput.filteredSceneColor] adds its
  /// roughness-filtered atlas.
  /// Together they enable refraction, depth-fade absorption, shoreline
  /// foam, and soft-particle style effects on translucent surfaces. The
  /// base material requests nothing; a `.fmat` material declares these with
  /// `engine_inputs:`.
  Set<RenderInput> get sceneInputs => const {};

  /// Whether the governing reflector should route its capture here.
  // TODO(planar-pbm-hook): give PhysicallyBasedMaterial a planar hook that
  // swaps the capture in for its environment specular; the lit shader sits
  // at the fragment sampler cap, so the sampler needs a variant axis or a
  // displaced slot first. The `.fmat` engine input is the supported seam.
  @internal
  bool get usesPlanarReflection => false;

  /// The planar reflection capture this material samples, or null when none
  /// is active. Refreshed each frame by the governing reflector; only read
  /// when [usesPlanarReflection] is true.
  @internal
  PlanarReflectionFrame? planarReflectionFrame;

  /// Whether this material also samples the capture's linear depth.
  @internal
  bool get usesPlanarReflectionDepth => false;

  /// Maximum local-space distance sampled beyond the current surface.
  ///
  /// Null means the shader may sample anywhere on screen. Unknown sampling is
  /// kept unbounded so it cannot skip an accumulated scene-color capture.
  @internal
  double? get sceneColorSampleBoundsExpansion => null;

  /// Fraction of the scene-color filter pyramid sampled by this material.
  @internal
  double get sceneColorSampleFilterLodFraction => 0;

  /// The metallic-roughness texture the camera depth prepass samples so
  /// screen-space reflections have a per-pixel roughness (roughness in G),
  /// or null to use a fully-rough placeholder. The base material has none, so
  /// it reads as fully rough and receives no screen-space reflection; a lit
  /// material overrides this.
  @internal
  gpu.Texture? get reflectionRoughnessTexture => null;

  /// The UV transform applied to [reflectionRoughnessTexture] in the depth
  /// prepass.
  @internal
  TextureTransform get reflectionRoughnessTextureTransform =>
      TextureTransform();

  /// The UV channel sampled by [reflectionRoughnessTexture] in the depth
  /// prepass.
  @internal
  int get reflectionRoughnessTextureTexCoord => 0;

  /// The sampler used by [reflectionRoughnessTexture] in the depth prepass.
  @internal
  gpu.SamplerOptions? get reflectionRoughnessTextureSampler => null;

  /// Whether screen-space reflections trace rays from this material.
  ///
  /// Setting this to false leaves the material's environment and area-light
  /// specular intact without spending reflection rays on it.
  bool receiveScreenSpaceReflections = true;

  /// The roughness multiplier applied to [reflectionRoughnessTexture] in the
  /// depth prepass (the material's roughness factor).
  @internal
  double get reflectionRoughnessFactor => 1.0;

  /// The metallic multiplier applied to [reflectionRoughnessTexture] (blue
  /// channel) in the depth prepass for screen-space reflections.
  @internal
  double get reflectionMetallicFactor => 0.0;

  /// Linear RGB base color multiplier tinting metallic screen-space reflections.
  @internal
  Vector3 get reflectionBaseColor => _defaultReflectionBaseColor;
  static final Vector3 _defaultReflectionBaseColor = Vector3(1.0, 1.0, 1.0);

  /// The sRGB base-color texture the camera depth prepass samples for metallic
  /// fragments so textured conductors carry accurate F0 into SSR, or null to
  /// use [reflectionBaseColor] alone.
  @internal
  gpu.Texture? get reflectionBaseColorTexture => null;

  /// The UV transform applied to [reflectionBaseColorTexture] in the depth
  /// prepass.
  @internal
  TextureTransform get reflectionBaseColorTextureTransform =>
      TextureTransform();

  /// The UV channel sampled by [reflectionBaseColorTexture] in the depth
  /// prepass.
  @internal
  int get reflectionBaseColorTextureTexCoord => 0;

  /// The sampler used by [reflectionBaseColorTexture] in the depth prepass.
  @internal
  gpu.SamplerOptions? get reflectionBaseColorTextureSampler => null;

  /// Whether the depth-writing passes (the shadow map and the camera depth
  /// prepass) must alpha-test this material's coverage instead of writing its
  /// full geometry, so cutout surfaces (foliage, fences) occlude, shadow, and
  /// receive screen-space effects only where they are actually opaque. When
  /// true, those passes draw with a masked fragment shader (which needs the
  /// full-vertex varyings, so the position-only depth path is skipped) and
  /// call [bindDepthAlphaMask]. The base material writes full geometry.
  @internal
  bool get depthAlphaMasked => false;

  /// The material's own fragment for a depth-writing pass, or null to use
  /// the engine's. A cutout `.fmat` supplies one that runs its `Surface()` and
  /// drops what it leaves uncovered, so the depth prepass and shadow maps
  /// match its visible coverage. Such a draw uses the full vertex path and
  /// binds through [bindDepthSurface].
  @internal
  gpu.Shader? depthSurfaceShader(DepthSurfaceKind kind) => null;

  /// Binds what a [depthSurfaceShader] reads besides the pass's own info
  /// block: the material parameters and any engine block its `Surface()`
  /// kept, filled with the pass camera at [cameraPosition] looking along
  /// [cameraForward]. [orthographic] says the pass camera is orthographic,
  /// so every view ray runs along [cameraForward].
  @internal
  void bindDepthSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    bool orthographic = false,
    Matrix4? viewProjection,
  }) {}

  /// Binds `PassDepthInfo` (`view_projection` and linear-depth recovery terms)
  /// for materials declaring `writes_depth_override: true`.
  @internal
  void bindPassDepth(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Matrix4 viewProjection,
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    bool orthographic = false,
  }) {}

  /// The material's own fragment for the main pass's coverage pre-draw, or
  /// null for the engine's. A non-null shader also makes the material's opaque
  /// draws take the pre-draw, like an alpha mask, so a surface that cuts
  /// itself out by more than its alpha (a parallax silhouette) still never
  /// discards in its lit shader.
  ///
  /// The shader declares the engine coverage shader's `CoverageInfo`, which
  /// the encoder binds, and [bindCoverageSurface] binds everything else,
  /// its alpha mask included.
  @internal
  gpu.Shader? get coverageSurfaceShader => null;

  /// Binds what a [coverageSurfaceShader] reads besides `CoverageInfo`.
  @internal
  void bindCoverageSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {}

  /// The fragment shader the object mask passes (the selection outline,
  /// object-filtered draws) draw this material with in place of the
  /// engine's, or null for the engine's. It writes `MaskInfo.color` where
  /// the surface is, and binds the rest through [bindObjectMask].
  @internal
  gpu.Shader? get objectMaskShader => null;

  /// Binds what an [objectMaskShader] reads besides `MaskInfo`. With
  /// [elementIds], a material that [masksElements] writes those bytes of
  /// each element's index beside the draw's slot instead of the mask color.
  @internal
  void bindObjectMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    ElementIdBytes? elementIds,
  }) {}

  /// Whether this material's [objectMaskShader] can write element id images,
  /// the index of the point or splat under each pixel beside the draw's slot
  /// in the red channel.
  @internal
  bool get masksElements => false;

  /// Binds the mask texture and MaskInfo parameters consumed by the masked
  /// depth fragment shaders; [shader] is the masked variant the pass drew
  /// with. Called only when [depthAlphaMasked] is true.
  @internal
  void bindDepthAlphaMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {}
}
