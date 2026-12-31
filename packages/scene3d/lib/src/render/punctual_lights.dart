import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/components/directional_light_component.dart';
import 'package:scene3d/src/components/point_light_component.dart';
import 'package:scene3d/src/components/rect_area_light_component.dart';
import 'package:scene3d/src/components/sphere_area_light_component.dart';
import 'package:scene3d/src/components/spot_light_component.dart';
import 'package:scene3d/src/components/tube_area_light_component.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/generated_assets/lighting_features.dart';
import 'package:scene3d/src/light.dart'
    show SpotCookiePattern, debugWarnCompiledOutLightingFeatures;
import 'package:scene3d/src/light_profile.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/render/projection_params.dart';
import 'package:scene3d/src/render/bvh.dart';
import 'package:scene3d/src/render/light_culling.dart';
import 'package:scene3d/src/render/point_shadow.dart';
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene3d/src/render/shadow_atlas_layout.dart';
import 'package:scene3d/src/render/spot_shadow.dart';
import 'package:scene3d/src/shaders.dart' show compiledOutLightingFeatures;

/// The per-object punctual light budget: how many lights the per-object
/// culling path lists for a single item (the fallback for channel masks above
/// 24 bits and degenerate projections). The scene may hold any number of
/// lights; the fragment loop is dynamically bounded (every compiled dialect
/// is GLSL ES 3.00 or newer), so this is purely the CPU-side list cap that
/// bounds the per-object index buffer.
const int kMaxPunctualLights = 64;

/// How many spot lights, and how many point lights, the god rays draw in
/// one view.
const int kMaxVolumetricLights = 4;

/// A light the god rays draw: its [row] in the light table, its
/// `volumetricScattering`, and where it is and how far it reaches (0 for no
/// limit), for picking the ones nearest a view.
typedef VolumetricLight = ({
  int row,
  double scattering,
  Vector3 position,
  double range,
});

/// The froxel path's per-froxel light budget, matching Filament's uint8
/// ceiling. Wide enough that truncation is effectively out of the design
/// (a froxel's list caps only past 255 overlapping lights, and the nearest
/// are kept); the fragment loop shades exactly the froxel's count.
const int kMaxFroxelLights = 255;

// A punctual light is one row of the parameters texture, twelve RGBA32F
// texels wide:
//   col 0: position.xyz, type   (0 directional, 1 point, 2 spot), plus a
//          quarter for a light with a light profile
//   col 1: color.rgb * intensity, inverse range (0 = infinite)
//   col 2: direction.xyz, spot angular scale
//   col 3: spot angular offset, shadow slot (-1 = none), falloff exponent,
//          source radius (an area light's height)
//   col 4-7: world -> spot-clip matrix for a shadow-casting spot. A
//          shadow-casting point light instead packs its face-depth mapping and
//          sampling parameters here (col 4: depth scale/offset, normal bias,
//          softness; col 5: depth bias, inverse face resolution). Unused
//          otherwise.
//   col 8: a shadow-casting spot's atlas tile in atlas UV (top-left xy,
//          extent zw), or a point light's two tiles' top-left corners.
//   col 9: a spot's depth bias, normal bias, softness, and inverse tile
//          resolution, or a point light's tile extent in xy.
//   col 10: a spot's procedural cookie (pattern, scale, rotation, strength).
//   col 11: light profile row (-1 = none), then the world direction of its
//          azimuth 0, zero for a round one. Its axis is col 2, which a point
//          light uses for nothing else. The shader reads this texel only for
//          a light whose type carries the quarter.
// Light profiles follow the light rows (see [LightProfile.packed]).
// The shader reads these by computed UV, sidestepping the GLSL ES 1.00 ban on
// dynamically indexing a uniform array in a fragment shader. The shadow data
// rides here rather than in its own texture so no extra sampler is needed
// (the lit shader is at the backend's sampler limit).
const int _texelsPerLight = 12;
const int _floatsPerLight = _texelsPerLight * 4;

/// Floats from one light's row to the next in [PunctualLightBuffer.packLights].
/// The rows of light profiles follow the lights, so the packed length does not
/// tell.
@internal
const int kPunctualLightStride = _floatsPerLight;

/// The float in a light's row where its light profile's texel starts.
@internal
const int kPunctualProfileOffset = 44;

// TODO(light-profile-budget): profiles past the budget lose their shape. Give
// them a texture of their own, or pack fewer azimuths for a profile that
// needs fewer, so the budget is rarely met.
/// The most rows the parameters texture holds once it carries a light
/// profile, the smallest texture height a supported device may be limited to.
/// A lopsided profile that does not fit is packed round, and a round one that
/// does not fit is left off its lights.
@internal
const int kMaxPunctualParamRows = 2048;

// What a light with a light profile adds to its type.
const double _profiledType = 0.25;

// A point light's profile is measured from its node's -Y.
final Vector3 _pointProfileAxis = Vector3(0.0, -1.0, 0.0);

/// Whether the lit shaders read light profiles. A build that compiled them
/// out ([compiledOut], defaulting to the loaded bundle's set) packs none, so
/// [points] and [spots] draw without theirs.
@internal
bool lightProfilesCompiledIn(
  List<PointLightComponent> points,
  List<SpotLightComponent> spots, {
  Set<LightingFeature>? compiledOut,
}) {
  final off = compiledOut ?? compiledOutLightingFeatures;
  if (!off.contains(LightingFeature.lightProfiles)) return true;
  if (points.any((c) => c.light.profile != null) ||
      spots.any((c) => c.light.profile != null)) {
    debugWarnCompiledOutLightingFeatures({LightingFeature.lightProfiles}, off);
  }
  return false;
}

bool _warnedProfileBudget = false;

// Says once, in debug builds, that the light profiles outgrew the texture.
void _debugWarnProfileBudget() {
  if (!kDebugMode || _warnedProfileBudget) return;
  _warnedProfileBudget = true;
  debugPrint(
    'flutter_scene: the scene\'s lights and light profiles need more than '
    '$kMaxPunctualParamRows rows of the light texture, so some profiles draw '
    'averaged around their axis or not at all. Share one LightProfile '
    'between lights of the same kind.',
  );
}

// The per-object light-index buffer is packed into a 2D texture at most this
// many texels wide (each texel one light index in .r), so a large scene's
// index buffer stays within the max texture width; the height grows instead.
const int _indexTexMaxWidth = 2048;

const double _typeDirectional = 0.0;
const double _typePoint = 1.0;
const double _typeSpot = 2.0;
const double _typeArea = 3.0;
const double _typeSphereArea = 4.0;
const double _typeTubeArea = 5.0;

/// The GPU-side punctual lighting for a frame: the parameters texture holding
/// every scene light, the per-object light-index texture, and their dimensions
/// (needed by the shader to normalize its fetch coordinates).
class PunctualLighting {
  const PunctualLighting({
    required this.paramsTexture,
    required gpu.Texture? indexTexture,
    required this.paramsCount,
    required int indexWidth,
    required int indexHeight,
    this.spotShadowCount = 0,
    this.pointShadowTileCount = 0,
    this.rectAreaLightCount = 0,
    this.volumetricSpots = const [],
    this.volumetricPoints = const [],
    this.internalBuffer,
  }) : _indexTexture = indexTexture,
       _indexWidth = indexWidth,
       _indexHeight = indexHeight,
       _perObjectBuildId = null;

  /// An empty result (no punctual lights this frame).
  const PunctualLighting.empty()
    : paramsTexture = null,
      _indexTexture = null,
      paramsCount = 0,
      _indexWidth = 0,
      _indexHeight = 0,
      spotShadowCount = 0,
      pointShadowTileCount = 0,
      rectAreaLightCount = 0,
      volumetricSpots = const [],
      volumetricPoints = const [],
      internalBuffer = null,
      _perObjectBuildId = null;

  PunctualLighting._lazyPerObject({
    required this.paramsTexture,
    required this.paramsCount,
    this.spotShadowCount = 0,
    this.pointShadowTileCount = 0,
    this.rectAreaLightCount = 0,
    this.volumetricSpots = const [],
    this.volumetricPoints = const [],
    required PunctualLightBuffer buffer,
    required int buildId,
  }) : internalBuffer = buffer,
       _indexTexture = null,
       _indexWidth = 0,
       _indexHeight = 0,
       _perObjectBuildId = buildId;

  /// The buffer that built this result, for per-view froxel builds
  /// ([PunctualLightBuffer.buildFroxels]); null when froxel clustering is
  /// unavailable this frame (no lights, channels above the 24-bit froxel mask
  /// range, or the scene disabled it).
  final PunctualLightBuffer? internalBuffer;

  /// All scene lights, one per row, then any light profiles' rows
  /// (RGBA32F, `paramsCount` rows), or null when
  /// there are none.
  final gpu.Texture? paramsTexture;

  /// The spots with a positive `SpotLight.volumetricScattering`, in scene
  /// order.
  final List<VolumetricLight> volumetricSpots;

  /// The point lights with a positive `PointLight.volumetricScattering`, in
  /// scene order.
  final List<VolumetricLight> volumetricPoints;

  final gpu.Texture? _indexTexture;
  final int _indexWidth;
  final int _indexHeight;
  final int? _perObjectBuildId;

  _PerObjectIndex? _resolvePerObject() {
    final buildId = _perObjectBuildId;
    if (buildId == null) return null;
    return internalBuffer!._ensurePerObjectIndex(buildId);
  }

  /// The flattened per-object light-index buffer (each item's
  /// `[lightListOffset, +lightListCount)` slice indexes into [paramsTexture]),
  /// or null when no item is reached by any light.
  ///
  /// When froxel clustering is active this is built lazily on first access,
  /// so views that cluster never pay for per-object culling or upload.
  gpu.Texture? get indexTexture =>
      _resolvePerObject()?.texture ?? _indexTexture;

  /// Number of light rows in [paramsTexture].
  final int paramsCount;

  /// How many of those rows are rect area lights.
  final int rectAreaLightCount;

  /// Dimensions of [indexTexture], for the shader's fetch-coordinate math.
  int get indexWidth => _resolvePerObject()?.width ?? _indexWidth;
  int get indexHeight => _resolvePerObject()?.height ?? _indexHeight;

  /// Number of shadow-casting spots this frame (their tiles, matrices, and
  /// shadow parameters ride in the params texture). Zero disables spot shadow
  /// sampling.
  final int spotShadowCount;

  /// Number of atlas tiles claimed by shadow-casting point lights (two per
  /// caster). Zero disables point shadow sampling.
  final int pointShadowTileCount;
}

typedef _PerObjectIndex = ({gpu.Texture? texture, int width, int height});

// A ring of exactly-sized host-visible RGBA32F textures, so a frame in flight is
// never overwritten. Reallocates when the requested size changes (mirrors the
// skinning joints texture); steady light counts reuse the ring.
class _TextureRing {
  _TextureRing({int size = 3})
    : _ring = List<gpu.Texture?>.filled(size, null),
      _contents = List<Float32List?>.filled(size, null);

  /// How many frames a handed-out texture must survive before its slot may be
  /// written again, matching the depth the per-frame rings already use.
  static const int _framesInFlight = 3;

  List<gpu.Texture?> _ring;
  // What each slot's texture last received, so an unchanged upload is skipped.
  List<Float32List?> _contents;
  int _cursor = 0;
  int _width = 0;
  int _height = 0;
  int _acquiredThisFrame = 0;

  /// Marks a frame boundary, growing the ring when the frame just finished
  /// acquired more textures than it can cover.
  void beginFrame() {
    final needed = _acquiredThisFrame * _framesInFlight;
    if (needed > _ring.length) {
      _ring = List<gpu.Texture?>.filled(needed, null);
      _contents = List<Float32List?>.filled(needed, null);
      _cursor = 0;
    }
    _acquiredThisFrame = 0;
  }

  gpu.Texture acquire(int width, int height) {
    if (width != _width || height != _height) {
      _ring.fillRange(0, _ring.length, null);
      _contents.fillRange(0, _contents.length, null);
      _width = width;
      _height = height;
    }
    _acquiredThisFrame++;
    _cursor = (_cursor + 1) % _ring.length;
    return _ring[_cursor] ??= gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      width,
      height,
      format: gpu.PixelFormat.r32g32b32a32Float,
    );
  }

  bool get isEmpty => _ring.every((texture) => texture == null);

  /// Drops every texture, so the next [acquire] allocates again.
  void clear() {
    _ring.fillRange(0, _ring.length, null);
    _contents.fillRange(0, _contents.length, null);
  }

  /// [acquire], then writes [data] unless the slot already holds exactly
  /// that. Some drivers (Android's Vulkan) upload synchronously, and light
  /// data rarely changes from frame to frame, so this saves a stall a frame
  /// per texture in the common case.
  gpu.Texture upload(int width, int height, Float32List data) {
    final texture = acquire(width, height);
    final held = _contents[_cursor];
    if (held != null && PunctualLightBuffer._floatsEqual(held, data)) {
      return texture;
    }
    texture.overwrite(
      data.buffer.asByteData(data.offsetInBytes, data.lengthInBytes),
    );
    _contents[_cursor] = Float32List.fromList(data);
    return texture;
  }
}

/// Per-view froxel clustering: the view frustum subdivided into a
/// screen-tile x depth-slice grid, each cell (froxel) carrying the list of
/// punctual lights that reach it. The fragment shader looks its froxel up by
/// view position and shades only that list, so no draw carries any per-object
/// light state and the per-loop light budget applies per froxel instead of
/// per object (a level-spanning mesh is no longer special).
///
/// [texture] packs the whole structure into one RGBA32F data texture bound on
/// the same sampler as the per-object index buffer: texels
/// `[0, nx * ny * nz)` are the froxel table (records offset in `.r`, light
/// count in `.g`, offsets absolute into the same texture), and the records
/// (light row in `.r`, 24-bit light channel mask in `.g`) follow. Depth slices
/// are exponential; `slice = floor(log2(viewDepth) * zScale + zBias)`, clamped.
class FroxelLighting {
  const FroxelLighting({
    required this.texture,
    required this.width,
    required this.height,
    required this.nx,
    required this.ny,
    required this.nz,
    required this.zScale,
    required this.zBias,
    this.depthOffset = 0.0,
  });

  final gpu.Texture texture;
  final int width;
  final int height;
  final int nx;
  final int ny;
  final int nz;
  final double zScale;
  final double zBias;

  /// Added to a fragment's planar view depth before slicing. Zero for
  /// perspective; an orthographic volume can start behind the eye, so it
  /// shifts the near plane onto the first slice.
  final double depthOffset;
}

/// The packed light parameters plus the culling inputs derived from them.
class _PackedLights {
  _PackedLights(
    this.params,
    this.count,
    this.cullables, {
    required this.rows,
    this.volumetricSpots = const [],
    this.volumetricPoints = const [],
  });

  final Float32List params;
  final int count;
  final List<CullableLight> cullables;
  final List<VolumetricLight> volumetricSpots;
  final List<VolumetricLight> volumetricPoints;

  /// Rows in [params], the [count] light rows and then the light profiles'
  /// rows.
  final int rows;
}

/// Builds the per-frame punctual lighting: the parameters texture holding every
/// point, spot, and extra-directional light in the scene, and the per-object
/// light-index texture produced by culling those lights against the items.
///
/// One instance lives on the `Scene` and is rebuilt once per frame (the
/// light-object assignment is view-independent).
class PunctualLightBuffer {
  final _TextureRing _paramsRing = _TextureRing();
  final _TextureRing _indexRing = _TextureRing();
  int _indexCapacity = 0;

  // The light-to-item assignment is view-independent, so it is remembered
  // across frames and recomputed only when a light or an item changed.
  final LightAssignmentCache _assignment = LightAssignmentCache();

  // The index data uploaded for [_indexDataFor]; reused while the
  // assignment result is the same object.
  LightCullResult? _indexDataResult;
  Float32List? _indexData;

  // Deferred per-object fallback inputs for the current froxel-eligible frame.
  // Built at most once per build() if a view or bake pass actually asks for
  // the per-object index buffer.
  int _perObjectBuildId = 0;
  int _perObjectResolvedBuildId = -1;
  _PerObjectIndex _perObjectResolved = (texture: null, width: 0, height: 0);
  List<RenderItem>? _pendingItems;
  Bvh? _pendingBvh;

  bool _warnedOverflow = false;

  /// How many items (per-object mode) or froxels (clustered mode) dropped
  /// lights this frame because more than [kMaxPunctualLights] punctual lights
  /// reached them. Zero when everything fit its budget. Editors surface this;
  /// games can poll it to catch lighting authoring problems.
  int get overflowedItemCount => _overflowedItemCount;
  int _overflowedItemCount = 0;

  /// Packs the scene's [directionals] (skipping [primaryDirectional], which
  /// the shadow-capable `FragInfo` path already shades), [points], and [spots]
  /// into the parameters buffer, culls them against [items] using [bvh], and
  /// uploads both the parameters and per-object index textures. Returns
  /// [PunctualLighting.empty] when there are no punctual lights, so a scene with
  /// only a single directional light allocates nothing and renders as before.
  PunctualLighting build({
    required List<DirectionalLightComponent> directionals,
    required DirectionalLightComponent? primaryDirectional,
    required List<PointLightComponent> points,
    required List<SpotLightComponent> spots,
    List<RectAreaLightComponent> areas = const [],
    List<SphereAreaLightComponent> sphereAreas = const [],
    List<TubeAreaLightComponent> tubeAreas = const [],
    required List<RenderItem> items,
    required Bvh bvh,
    SpotShadowFrame? spotShadows,
    PointShadowFrame? pointShadows,
    // Where the shadow tiles went. Required when either frame is set.
    ShadowAtlasLayout? shadowAtlas,
    bool enableFroxels = true,
  }) {
    // One build per frame, so this is where the rings roll over.
    _froxelRing.beginFrame();
    _perObjectBuildId++;
    _perObjectResolvedBuildId = -1;
    _perObjectResolved = const (texture: null, width: 0, height: 0);
    _pendingItems = null;
    _pendingBvh = null;
    if (_assignment.clearIfBvhChanged(bvh)) {
      _indexDataResult = null;
    }
    final packed = _packLights(
      directionals,
      points,
      spots,
      areas,
      sphereAreas,
      tubeAreas,
      primaryDirectional: primaryDirectional,
      lightProfiles: lightProfilesCompiledIn(points, spots),
    );
    final count = packed.count;
    if (count == 0) {
      _overflowedItemCount = 0;
      _cullables = const [];
      if (!_froxelLightKeys.matches(const [])) {
        _buildEpoch++;
        _froxelLightKeys.record(const []);
      }
      return const PunctualLighting.empty();
    }

    // Froxel records carry each light's channel mask as an exact float32
    // integer (24 bits), matched in the fragment loop against the draw's mask.
    // Truncating one side to 24 bits is exact while the other side fits, so
    // the frame falls back to per-object lists only when both a light and an
    // item carry a mask outside 0..0xFFFFFF.
    // TODO(light-channel-width): settle one documented mask width for nodes
    // and lights (docs say 8 bits), mask at the source, and drop this
    // fallback.
    _cullables = packed.cullables;
    _froxelsEligible =
        enableFroxels &&
        (packed.cullables.every(
              (light) => _fitsFroxelChannelMask(light.channelMask),
            ) ||
            items.every(
              (item) => _fitsFroxelChannelMask(item.lightChannelMask),
            ));

    stampShadowRows(
      packed.params,
      directionals: directionals,
      primaryDirectional: primaryDirectional,
      points: points,
      spots: spots,
      spotShadows: spotShadows,
      pointShadows: pointShadows,
      shadowAtlas: shadowAtlas,
    );
    final spotTileCount = spotShadows?.matrices.length ?? 0;
    final pointTileCount =
        (pointShadows?.casters.length ?? 0) * kPointShadowTilesPerLight;

    // Bump the froxel epoch only when inputs to computeFroxelData changed
    // (row index, channel mask, influence bounds, or world position), so
    // radiance-only or shadow-only updates reuse last frame's froxel texture
    // on a static camera.
    if (!_froxelLightKeys.matches(packed.cullables)) {
      _buildEpoch++;
      _froxelLightKeys.record(packed.cullables);
    }

    final paramsTexture = _paramsRing.upload(
      _texelsPerLight,
      packed.rows,
      packed.params,
    );

    final totalAreaLights =
        areas.length + sphereAreas.length + tubeAreas.length;

    if (_froxelsEligible) {
      // Views that cluster never read per-object lists; defer assignment and
      // index-texture upload until a consumer actually falls back.
      _overflowedItemCount = 0;
      _pendingItems = items;
      _pendingBvh = bvh;
      return PunctualLighting._lazyPerObject(
        paramsTexture: paramsTexture,
        paramsCount: packed.rows,
        spotShadowCount: spotTileCount,
        pointShadowTileCount: pointTileCount,
        rectAreaLightCount: totalAreaLights,
        volumetricSpots: packed.volumetricSpots,
        volumetricPoints: packed.volumetricPoints,
        buffer: this,
        buildId: _perObjectBuildId,
      );
    }

    final perObject = _buildPerObjectIndex(
      items: items,
      bvh: bvh,
      recordOverflow: true,
    );
    return PunctualLighting(
      paramsTexture: paramsTexture,
      indexTexture: perObject.texture,
      paramsCount: packed.rows,
      indexWidth: perObject.width,
      indexHeight: perObject.height,
      spotShadowCount: spotTileCount,
      pointShadowTileCount: pointTileCount,
      rectAreaLightCount: totalAreaLights,
      volumetricSpots: packed.volumetricSpots,
      volumetricPoints: packed.volumetricPoints,
      internalBuffer: null,
    );
  }

  _PerObjectIndex _ensurePerObjectIndex(int buildId) {
    if (buildId != _perObjectBuildId) {
      return const (texture: null, width: 0, height: 0);
    }
    if (_perObjectResolvedBuildId == buildId) {
      return _perObjectResolved;
    }
    final items = _pendingItems;
    final bvh = _pendingBvh;
    _pendingItems = null;
    _pendingBvh = null;
    if (items == null || bvh == null) {
      return const (texture: null, width: 0, height: 0);
    }
    _perObjectResolved = _buildPerObjectIndex(
      items: items,
      bvh: bvh,
      recordOverflow: false,
    );
    _perObjectResolvedBuildId = buildId;
    return _perObjectResolved;
  }

  _PerObjectIndex _buildPerObjectIndex({
    required List<RenderItem> items,
    required Bvh bvh,
    required bool recordOverflow,
  }) {
    final cull = _assignment.assign(
      items: items,
      bvh: bvh,
      lights: _cullables,
      maxPerItem: kMaxPunctualLights,
    );
    if (recordOverflow) {
      _overflowedItemCount = cull.overflowedItemCount;
    }

    assert(() {
      if (cull.overflowed && !_warnedOverflow) {
        _warnedOverflow = true;
        debugPrint(
          'flutter_scene: an object is reached by more than $kMaxPunctualLights '
          'punctual lights; the excess is not shaded.',
        );
      }
      return true;
    }());

    final indexLength = cull.indices.length;
    if (indexLength == 0) {
      return const (texture: null, width: 0, height: 0);
    }

    // Keep capacity as light lists shrink so their textures stay reusable.
    if (indexLength > _indexCapacity) {
      _indexCapacity = math.max(1, _indexCapacity);
      while (_indexCapacity < indexLength) {
        _indexCapacity *= 2;
      }
    }
    final indexWidth = math.min(_indexCapacity, _indexTexMaxWidth);
    final indexHeight = (_indexCapacity + indexWidth - 1) ~/ indexWidth;
    // RGBA32F; the light index rides in .r, the rest is unread padding.
    var indexData = _indexData;
    if (!identical(cull, _indexDataResult) || indexData == null) {
      indexData = Float32List(indexWidth * indexHeight * 4);
      for (var i = 0; i < indexLength; i++) {
        indexData[i * 4] = cull.indices[i].toDouble();
      }
      _indexData = indexData;
      _indexDataResult = cull;
    }
    final indexTexture = _indexRing.upload(indexWidth, indexHeight, indexData);
    return (texture: indexTexture, width: indexWidth, height: indexHeight);
  }

  // Froxel grid shape and depth window. 16 x 9 tiles x 16 exponential depth
  // slices = 2304 froxels; the far bound caps how far punctual lights are
  // clustered (fragments and lights beyond it clamp into the last slice, so
  // distant geometry over-shades conservatively rather than losing lights).
  static const int froxelCountX = 16;
  static const int froxelCountY = 9;
  static const int froxelCountZ = 16;
  static const double _froxelNear = 0.25;
  static const double _froxelFar = 100.0;
  static const int _froxelTexWidth = 1024;
  // float32 represents integers up to 2^24 - 1 losslessly.
  static const int _froxelChannelMask = 0xFFFFFF;
  static bool _fitsFroxelChannelMask(int mask) =>
      mask >= 0 && mask <= _froxelChannelMask;

  // Several views build froxels in one frame (screen views, probe faces), and
  // how many is a property of the scene, so this ring sizes itself to the
  // busiest frame instead of guessing a depth.
  final _TextureRing _froxelRing = _TextureRing(size: 8);
  // Keep peak froxel height as light lists shrink so the ring stays reusable.
  int _froxelMinHeight = 0;

  List<CullableLight> _cullables = const [];
  bool _froxelsEligible = false;

  // The spatial lights-changed epoch plus the camera the cached froxels were
  // built for; a static view reuses last frame's froxel texture across
  // radiance-only or shadow-only light updates instead of refroxelizing.
  int _buildEpoch = 0;
  int _froxelCacheEpoch = -1;
  final CullableLightKeyCache _froxelLightKeys = CullableLightKeyCache();

  static bool _floatsEqual(Float32List a, Float32List b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Drops every texture the buffer keeps across frames.
  void releaseTextures() {
    _assignment.clear();
    _indexDataResult = null;
    _indexData = null;
    _pendingItems = null;
    _pendingBvh = null;
    _perObjectResolvedBuildId = -1;
    _perObjectResolved = const (texture: null, width: 0, height: 0);
    _paramsRing.clear();
    _indexRing.clear();
    _indexCapacity = 0;
    _froxelRing.clear();
    _froxelMinHeight = 0;
    _cachedFroxels = null;
    _froxelCacheEpoch = -1;
    _froxelLightKeys.clear();
  }

  /// Whether any ring holds a texture.
  @internal
  bool get debugHoldsTextures =>
      !_paramsRing.isEmpty || !_indexRing.isEmpty || !_froxelRing.isEmpty;

  /// Whether the per-object light-index ring holds a texture.
  @internal
  bool get debugHoldsIndexTextures => !_indexRing.isEmpty;

  /// How many times the per-object light assignment has actually run.
  @internal
  int get debugPerObjectAssignmentCount => _assignment.recomputeCount;

  final Vector3 _cachePosition = Vector3.zero();
  final Vector3 _cacheForward = Vector3.zero();
  final Vector3 _cacheRight = Vector3.zero();
  ProjectionParams? _cacheProjection;
  int _cacheOverflow = 0;
  FroxelLighting? _cachedFroxels;

  /// Builds this view's froxel clustering from the camera basis and
  /// [projection] the lit shaders already receive. Returns null for a
  /// degenerate projection (the per-object lists shade those). Call after
  /// [build] each frame.
  FroxelLighting? buildFroxels({
    required Vector3 cameraPosition,
    required Vector3 forward,
    required Vector3 right,
    required Vector3 up,
    required ProjectionParams projection,
  }) {
    if (!_froxelsEligible ||
        _cullables.isEmpty ||
        projection.scaleX <= 0 ||
        projection.scaleY <= 0) {
      return null;
    }
    final cached = _cachedFroxels;
    if (cached != null &&
        _froxelCacheEpoch == _buildEpoch &&
        _cachePosition == cameraPosition &&
        _cacheForward == forward &&
        _cacheRight == right &&
        _cacheProjection == projection) {
      _overflowedItemCount += _cacheOverflow;
      return cached;
    }
    final result = computeFroxelData(
      lights: _cullables,
      cameraPosition: cameraPosition,
      forward: forward,
      right: right,
      up: up,
      projection: projection,
      maxPerFroxel: kMaxFroxelLights,
      minHeight: _froxelMinHeight,
    );
    _froxelMinHeight = result.height;
    _overflowedItemCount += result.overflowedFroxels;
    final texture = _froxelRing.upload(
      _froxelTexWidth,
      result.height,
      result.data,
    );
    final froxels = FroxelLighting(
      texture: texture,
      width: _froxelTexWidth,
      height: result.height,
      nx: froxelCountX,
      ny: froxelCountY,
      nz: froxelCountZ,
      zScale: result.zScale,
      zBias: result.zBias,
      depthOffset: result.depthOffset,
    );
    _froxelCacheEpoch = _buildEpoch;
    _cachePosition.setFrom(cameraPosition);
    _cacheForward.setFrom(forward);
    _cacheRight.setFrom(right);
    _cacheProjection = projection;
    _cacheOverflow = result.overflowedFroxels;
    _cachedFroxels = froxels;
    return froxels;
  }

  static const int _froxelCount = froxelCountX * froxelCountY * froxelCountZ;
  static final Uint32List _froxelMasks = Uint32List(_froxelCount);
  static final Int32List _froxelOffsets = Int32List(_froxelCount);
  static final Int32List _froxelCounts = Int32List(_froxelCount);

  /// The GPU-independent froxelization: assigns [lights] to froxels for a
  /// view at [cameraPosition] looking along [forward] (with [right]/[up]
  /// completing the basis) and packs the froxel table plus deduplicated
  /// records into an RGBA32F texel array [_froxelTexWidth] wide. Pure so the
  /// slice math and conservative assignment can be unit tested.
  ///
  /// Tiles follow [projection], so perspective, orthographic, and off-center
  /// views all cluster. Slices are exponential in planar depth plus
  /// `depthOffset`, which is zero for perspective and moves an orthographic
  /// volume's near plane onto the first slice.
  ///
  /// A light is assigned to every froxel its influence sphere can touch,
  /// tested conservatively (view-space AABB of the sphere, widened at the
  /// sphere's near face), so froxels may over-include but never miss a light.
  /// An unranged light lands in every froxel. A froxel's list caps at
  /// [maxPerFroxel], keeping the lights nearest the froxel (directionals
  /// first); capped froxels are counted in `overflowedFroxels`.
  @visibleForTesting
  static ({
    Float32List data,
    int height,
    double zScale,
    double zBias,
    double depthOffset,
    int overflowedFroxels,
  })
  computeFroxelData({
    required List<CullableLight> lights,
    required Vector3 cameraPosition,
    required Vector3 forward,
    required Vector3 right,
    required Vector3 up,
    required ProjectionParams projection,
    required int maxPerFroxel,
    int minHeight = 0,
  }) {
    const nx = froxelCountX, ny = froxelCountY, nz = froxelCountZ;
    const froxelCount = _froxelCount;
    final zScale = nz / (math.log(_froxelFar / _froxelNear) / math.ln2);
    final zBias = -(math.log(_froxelNear) / math.ln2) * zScale;
    final orthographic = projection.orthographic;
    final depthOffset = orthographic ? _froxelNear - projection.near : 0.0;
    final scaleX = projection.scaleX;
    final scaleY = projection.scaleY;
    final offsetX = projection.offsetX;
    final offsetY = projection.offsetY;
    int sliceOf(double depth) {
      final clamped = (depth + depthOffset).clamp(_froxelNear, _froxelFar);
      final slice = (math.log(clamped) / math.ln2) * zScale + zBias;
      return slice.floor().clamp(0, nz - 1);
    }

    // Fast path for <= 30 lights that all fit within [maxPerFroxel]: track
    // membership in a flat reusable bitmask array and deduplicate by integer
    // bitmask, avoiding 2304 List and String allocations per view.
    if (lights.length <= 30 && lights.length <= maxPerFroxel) {
      final masks = _froxelMasks..fillRange(0, froxelCount, 0);
      final rel = Vector3.zero();
      for (var li = 0; li < lights.length; li++) {
        final light = lights[li];
        if ((light.channelMask & _froxelChannelMask) == 0) continue;
        final bit = 1 << li;
        final bounds = light.bounds;
        final position = light.worldPosition;
        if (bounds == null || position == null) {
          for (var i = 0; i < froxelCount; i++) {
            masks[i] |= bit;
          }
          continue;
        }
        final radius = (bounds.max.x - bounds.min.x) * 0.5;
        rel
          ..setFrom(position)
          ..sub(cameraPosition);
        final vz = rel.dot(forward);
        if (vz + radius + depthOffset <= 0) continue;
        final z0 = sliceOf(vz - radius);
        final z1 = sliceOf(vz + radius);
        final zNearFace = math.max(vz - radius, _froxelNear);
        final zFarFace = vz + radius;
        double ndcMax(double v) => orthographic
            ? v + radius
            : v + radius >= 0
            ? (v + radius) / zNearFace
            : (v + radius) / zFarFace;
        double ndcMin(double v) => orthographic
            ? v - radius
            : v - radius <= 0
            ? (v - radius) / zNearFace
            : (v - radius) / zFarFace;
        final vx = rel.dot(right);
        final vy = rel.dot(up);
        int tileX(double ndc) =>
            (((ndc * 0.5) + 0.5) * nx).floor().clamp(0, nx - 1);
        int tileY(double ndc) =>
            ((0.5 - ndc * 0.5) * ny).floor().clamp(0, ny - 1);
        final x0 = tileX(ndcMin(vx) / scaleX + offsetX);
        final x1 = tileX(ndcMax(vx) / scaleX + offsetX);
        final y0 = tileY(ndcMax(vy) / scaleY + offsetY);
        final y1 = tileY(ndcMin(vy) / scaleY + offsetY);
        for (var z = z0; z <= z1; z++) {
          for (var y = y0; y <= y1; y++) {
            final rowBase = (z * ny + y) * nx;
            for (var x = x0; x <= x1; x++) {
              masks[rowBase + x] |= bit;
            }
          }
        }
      }

      // Positions in [lights], resolved to rows and masks when written.
      final records = <int>[];
      final sharedOffsets = <int, int>{};
      final sharedCounts = <int, int>{};
      final offsets = _froxelOffsets..fillRange(0, froxelCount, 0);
      final counts = _froxelCounts..fillRange(0, froxelCount, 0);
      for (var i = 0; i < froxelCount; i++) {
        final mask = masks[i];
        if (mask == 0) continue;
        var offset = sharedOffsets[mask];
        int count;
        if (offset == null) {
          offset = froxelCount + records.length;
          count = 0;
          for (var li = 0; li < lights.length; li++) {
            if ((mask & (1 << li)) != 0) {
              records.add(li);
              count++;
            }
          }
          sharedOffsets[mask] = offset;
          sharedCounts[mask] = count;
        } else {
          count = sharedCounts[mask]!;
        }
        offsets[i] = offset;
        counts[i] = count;
      }

      final total = froxelCount + records.length;
      final height = math.max(
        minHeight,
        (total + _froxelTexWidth - 1) ~/ _froxelTexWidth,
      );
      final data = Float32List(_froxelTexWidth * height * 4);
      for (var i = 0; i < froxelCount; i++) {
        data[i * 4] = offsets[i].toDouble();
        data[i * 4 + 1] = counts[i].toDouble();
      }
      for (var i = 0; i < records.length; i++) {
        final light = lights[records[i]];
        final base = (froxelCount + i) * 4;
        data[base] = light.index.toDouble();
        data[base + 1] = (light.channelMask & _froxelChannelMask).toDouble();
      }
      return (
        data: data,
        height: height,
        zScale: zScale,
        zBias: zBias,
        depthOffset: depthOffset,
        overflowedFroxels: 0,
      );
    }

    final lists = List<List<int>>.generate(froxelCount, (_) => <int>[]);
    final lightsByRow = <int, CullableLight>{
      for (final light in lights) light.index: light,
    };
    var overflowed = 0;

    final rel = Vector3.zero();
    for (final light in lights) {
      if ((light.channelMask & _froxelChannelMask) == 0) continue;
      final bounds = light.bounds;
      final position = light.worldPosition;
      if (bounds == null || position == null) {
        // Unbounded influence (a directional light, or a light with no
        // range) reaches every froxel.
        for (var i = 0; i < froxelCount; i++) {
          lists[i].add(light.index);
        }
        continue;
      }
      final radius = (bounds.max.x - bounds.min.x) * 0.5;
      rel
        ..setFrom(position)
        ..sub(cameraPosition);
      final vz = rel.dot(forward);
      // Entirely before the first slice (behind a perspective eye).
      if (vz + radius + depthOffset <= 0) continue;
      final z0 = sliceOf(vz - radius);
      final z1 = sliceOf(vz + radius);

      // The tile rect projects the sphere's view-space AABB corner-extreme
      // over depth-extreme: a positive lateral extreme appears widest at the
      // AABB's near face, a negative one at its far face. (Projecting a
      // center-plus-extent instead undercovers by vx*r/(vz*(vz-r)), which
      // blows up near the camera and, for off-center lights, stays wider
      // than the light's shrinking on-screen influence at distance, so the
      // light visibly cuts off or vanishes.) A sphere reaching the near
      // window degenerates to huge extents and clamps to full coverage.
      // Under an orthographic projection the extents do not shrink with
      // depth, so the AABB's lateral extremes project directly.
      final zNearFace = math.max(vz - radius, _froxelNear);
      final zFarFace = vz + radius;
      double ndcMax(double v) => orthographic
          ? v + radius
          : v + radius >= 0
          ? (v + radius) / zNearFace
          : (v + radius) / zFarFace;
      double ndcMin(double v) => orthographic
          ? v - radius
          : v - radius <= 0
          ? (v - radius) / zNearFace
          : (v - radius) / zFarFace;
      final vx = rel.dot(right);
      final vy = rel.dot(up);
      int tileX(double ndc) =>
          (((ndc * 0.5) + 0.5) * nx).floor().clamp(0, nx - 1);
      // Tile rows count downward from the top of the view (matching the
      // shader's 0.5 - ndcY * 0.5 mapping).
      int tileY(double ndc) =>
          ((0.5 - ndc * 0.5) * ny).floor().clamp(0, ny - 1);
      final x0 = tileX(ndcMin(vx) / scaleX + offsetX);
      final x1 = tileX(ndcMax(vx) / scaleX + offsetX);
      final y0 = tileY(ndcMax(vy) / scaleY + offsetY);
      final y1 = tileY(ndcMin(vy) / scaleY + offsetY);
      for (var z = z0; z <= z1; z++) {
        for (var y = y0; y <= y1; y++) {
          final rowBase = (z * ny + y) * nx;
          for (var x = x0; x <= x1; x++) {
            lists[rowBase + x].add(light.index);
          }
        }
      }
    }

    // Pack the table and records; identical lists share one record run. An
    // overfull froxel keeps its nearest lights (measured to the froxel's
    // center, directionals first since distance never attenuates them), so
    // the dropped excess is always the least visible.
    // TODO(froxel-channel-budget): the cap applies before the shader's channel
    // test, so nearer lights on other channels can crowd out a node's own.
    // Budget per channel set, or raise the cap, if a scene hits it.
    final records = <int>[];
    final shared = <String, (int, int)>{};
    final table = List<(int, int)>.filled(froxelCount, (0, 0));
    final center = Vector3.zero();
    for (var i = 0; i < froxelCount; i++) {
      final list = lists[i];
      if (list.isEmpty) continue;
      if (list.length > maxPerFroxel) {
        overflowed++;
        final fz = i ~/ (ny * nx);
        final fy = (i ~/ nx) % ny;
        final fx = i % nx;
        final depth =
            math.pow(2.0, (fz + 0.5 - zBias) / zScale).toDouble() - depthOffset;
        final ndcX = ((fx + 0.5) / nx) * 2.0 - 1.0;
        final ndcY = -(((fy + 0.5) / ny) * 2.0 - 1.0);
        final lateral = orthographic ? 1.0 : depth;
        center
          ..setFrom(forward)
          ..scale(depth)
          ..addScaled(right, (ndcX - offsetX) * lateral * scaleX)
          ..addScaled(up, (ndcY - offsetY) * lateral * scaleY)
          ..add(cameraPosition);
        double distanceSq(int row) {
          final position = lightsByRow[row]?.worldPosition;
          if (position == null) return -1.0; // Directionals sort first.
          return position.distanceToSquared(center);
        }

        list.sort((a, b) => distanceSq(a).compareTo(distanceSq(b)));
      }
      final count = math.min(list.length, maxPerFroxel);
      final key = list.take(count).join(',');
      table[i] = shared.putIfAbsent(key, () {
        final offset = froxelCount + records.length;
        records.addAll(list.take(count));
        return (offset, count);
      });
    }

    final total = froxelCount + records.length;
    final height = math.max(
      minHeight,
      (total + _froxelTexWidth - 1) ~/ _froxelTexWidth,
    );
    final data = Float32List(_froxelTexWidth * height * 4);
    for (var i = 0; i < froxelCount; i++) {
      data[i * 4] = table[i].$1.toDouble();
      data[i * 4 + 1] = table[i].$2.toDouble();
    }
    for (var i = 0; i < records.length; i++) {
      final row = records[i];
      final base = (froxelCount + i) * 4;
      data[base] = row.toDouble();
      data[base + 1] = (lightsByRow[row]!.channelMask & _froxelChannelMask)
          .toDouble();
    }
    return (
      data: data,
      height: height,
      zScale: zScale,
      zBias: zBias,
      depthOffset: depthOffset,
      overflowedFroxels: overflowed,
    );
  }

  /// Stamps each shadow-casting spot and point light's shadow data into its
  /// row of [params], packed by [packLights] from the same lights. Requires
  /// [shadowAtlas] when either frame is set.
  @visibleForTesting
  static void stampShadowRows(
    Float32List params, {
    required List<DirectionalLightComponent> directionals,
    DirectionalLightComponent? primaryDirectional,
    required List<PointLightComponent> points,
    required List<SpotLightComponent> spots,
    SpotShadowFrame? spotShadows,
    PointShadowFrame? pointShadows,
    ShadowAtlasLayout? shadowAtlas,
  }) {
    // Stamp each shadow-casting spot's slot (texel 3.y), world -> spot-clip
    // matrix (texels 4-7), atlas tile (texel 8), and shadow parameters (texel
    // 9) into its parameters row, so the shader needs no separate texture.
    final atlasWidth = shadowAtlas?.width ?? 1;
    final atlasHeight = shadowAtlas?.height ?? 1;
    if (spotShadows != null) {
      final atlas = shadowAtlas!;
      final spotRowStart =
          directionals.where((d) => !identical(d, primaryDirectional)).length +
          points.length;
      for (var si = 0; si < spots.length; si++) {
        final slot = spotShadows.slotOf(spots[si]);
        if (slot < 0) continue;
        final light = spots[si].light;
        final tile = atlas.spotTiles[slot];
        final base = (spotRowStart + si) * _floatsPerLight;
        params[base + 13] = slot.toDouble();
        params.setRange(
          base + 16,
          base + 32,
          spotShadows.matrices[slot].storage,
        );
        params.setRange(
          base + 32,
          base + 36,
          tile.uvRect(atlasWidth, atlasHeight).storage,
        );
        params[base + 36] = light.shadowDepthBias;
        params[base + 37] = light.shadowNormalBias;
        params[base + 38] = light.shadowSoftness;
        params[base + 39] = 1.0 / tile.size;
      }
    }

    // Stamp each shadow-casting point light's slot (texel 3.y), face-depth
    // mapping plus sampling parameters (texels 4-5, free for point rows), and
    // its two atlas tiles (texels 8-9). The shader reconstructs each cube
    // face's projection analytically from the light position, so no per-face
    // matrices are needed: window depth is scale - offset / faceDepth, the
    // standard perspective mapping.
    if (pointShadows != null) {
      final atlas = shadowAtlas!;
      final pointRowStart = directionals
          .where((d) => !identical(d, primaryDirectional))
          .length;
      for (var pi = 0; pi < points.length; pi++) {
        final slot = pointShadows.slotOf(points[pi]);
        if (slot < 0) continue;
        final light = points[pi].light;
        final near = light.shadowNear;
        final far = math.max(light.shadowFar, near * (1.0 + 1e-4));
        final first = atlas.pointTiles[slot * kPointShadowTilesPerLight];
        final second = atlas.pointTiles[slot * kPointShadowTilesPerLight + 1];
        final firstRect = first.uvRect(atlasWidth, atlasHeight);
        final secondRect = second.uvRect(atlasWidth, atlasHeight);
        final base = (pointRowStart + pi) * _floatsPerLight;
        params[base + 13] = slot.toDouble();
        params[base + 16] = far / (far - near);
        params[base + 17] = far * near / (far - near);
        params[base + 18] = light.shadowNormalBias;
        params[base + 19] = light.shadowSoftness;
        params[base + 20] = light.shadowDepthBias;
        // Faces render at half the tile edge.
        params[base + 21] = 2.0 / first.size;
        params[base + 32] = firstRect.x;
        params[base + 33] = firstRect.y;
        params[base + 34] = secondRect.x;
        params[base + 35] = secondRect.y;
        params[base + 36] = firstRect.z;
        params[base + 37] = firstRect.w;
      }
    }
  }

  /// Packs the additional analytic lights into the parameters buffer, returning
  /// it and the light count. Pure and GPU-independent so the texel layout,
  /// falloff, and cone math can be unit tested; [build] wraps it with culling
  /// and the texture uploads. Without [lightProfiles] no light keeps its
  /// profile.
  static (Float32List, int) packLights({
    required List<DirectionalLightComponent> directionals,
    DirectionalLightComponent? primaryDirectional,
    required List<PointLightComponent> points,
    required List<SpotLightComponent> spots,
    List<RectAreaLightComponent> areas = const [],
    List<SphereAreaLightComponent> sphereAreas = const [],
    List<TubeAreaLightComponent> tubeAreas = const [],
    bool lightProfiles = true,
  }) {
    final packed = _packLights(
      directionals,
      points,
      spots,
      areas,
      sphereAreas,
      tubeAreas,
      primaryDirectional:
          primaryDirectional ??
          (directionals.isEmpty ? null : directionals.first),
      lightProfiles: lightProfiles,
    );
    return (packed.params, packed.count);
  }

  static _PackedLights _packLights(
    List<DirectionalLightComponent> directionals,
    List<PointLightComponent> points,
    List<SpotLightComponent> spots,
    List<RectAreaLightComponent> areas,
    List<SphereAreaLightComponent> sphereAreas,
    List<TubeAreaLightComponent> tubeAreas, {
    DirectionalLightComponent? primaryDirectional,
    bool lightProfiles = true,
  }) {
    final additionalDirectionalCount = directionals
        .where((d) => !identical(d, primaryDirectional))
        .length;
    final count =
        additionalDirectionalCount +
        points.length +
        spots.length +
        areas.length +
        sphereAreas.length +
        tubeAreas.length;
    // Light profiles ride after the light rows, each packed once. A light's
    // texel 11.x names its profile's first row, or -1 for none.
    Map<LightProfile, ({int row, Float32List samples})>? profiles;
    var rows = count;
    for (final profile in [
      if (lightProfiles)
        for (final c in points) ?c.light.profile,
      if (lightProfiles)
        for (final c in spots) ?c.light.profile,
    ]) {
      profiles ??= {};
      if (profiles.containsKey(profile)) continue;
      var samples = profile.packed;
      if (rows + samples.length ~/ _floatsPerLight > kMaxPunctualParamRows) {
        _debugWarnProfileBudget();
        samples = profile.packedRound;
        if (rows + samples.length ~/ _floatsPerLight > kMaxPunctualParamRows) {
          continue;
        }
      }
      profiles[profile] = (row: rows, samples: samples);
      rows += samples.length ~/ _floatsPerLight;
    }
    final floats = Float32List(rows * _floatsPerLight);
    for (var r = 0; r < count; r++) {
      floats[r * _floatsPerLight + kPunctualProfileOffset] = -1.0;
    }
    if (profiles != null) {
      for (final (:row, :samples) in profiles.values) {
        floats.setAll(row * _floatsPerLight, samples);
      }
    }
    void writeProfile(
      int base,
      LightProfile? profile,
      Node node,
      Vector3 direction,
    ) {
      final placed = profiles?[profile];
      if (placed == null) return;
      final (:axis, :front) = lightProfileFrame(
        node.globalTransform.getRotation(),
        direction,
      );
      floats
        ..[base + 3] += _profiledType
        ..[base + 8] = axis.x
        ..[base + 9] = axis.y
        ..[base + 10] = axis.z
        ..[base + kPunctualProfileOffset] = placed.row.toDouble();
      if (placed.samples.length > kProfilePolarSamples) {
        floats
          ..[base + kPunctualProfileOffset + 1] = front.x
          ..[base + kPunctualProfileOffset + 2] = front.y
          ..[base + kPunctualProfileOffset + 3] = front.z;
      }
    }

    final cullables = <CullableLight>[];
    final volumetricSpots = <VolumetricLight>[];
    final volumetricPoints = <VolumetricLight>[];
    var row = 0;

    // The primary directional is shaded (with shadows) by the FragInfo path.
    // Every other directional folds in here as an attenuation-free entry with
    // infinite influence.
    for (final component in directionals) {
      if (identical(component, primaryDirectional)) continue;
      final light = component.light;
      final base = row * _floatsPerLight;
      floats[base + 3] = _typeDirectional;
      final dir = component.worldDirection;
      floats[base + 8] = dir.x;
      floats[base + 9] = dir.y;
      floats[base + 10] = dir.z;
      floats[base + 4] = light.color.x * light.intensity;
      floats[base + 5] = light.color.y * light.intensity;
      floats[base + 6] = light.color.z * light.intensity;
      cullables.add(CullableLight(row, null, channelMask: light.channelMask));
      row++;
    }

    for (final component in points) {
      final light = component.light;
      final base = row * _floatsPerLight;
      final position = component.worldPosition;
      floats[base + 0] = position.x;
      floats[base + 1] = position.y;
      floats[base + 2] = position.z;
      floats[base + 3] = _typePoint;
      floats[base + 4] = light.color.x * light.intensity;
      floats[base + 5] = light.color.y * light.intensity;
      floats[base + 6] = light.color.z * light.intensity;
      floats[base + 7] = light.range > 0.0 ? 1.0 / light.range : 0.0;
      // Shadow slot (texel 3.y); -1 = no shadow. build() stamps the slot and
      // face-depth parameters for shadow-casting point lights.
      floats[base + 13] = -1.0;
      floats[base + 14] = math.max(light.falloffExponent, 0.0);
      floats[base + 15] = math.max(light.radius, 0.0);
      if (light.volumetricScattering > 0.0) {
        volumetricPoints.add((
          row: row,
          scattering: light.volumetricScattering,
          position: position,
          range: light.range,
        ));
      }
      writeProfile(base, light.profile, component.node, _pointProfileAxis);
      cullables.add(
        CullableLight(
          row,
          lightInfluenceBounds(position, light.range),
          worldPosition: position,
          channelMask: light.channelMask,
        ),
      );
      row++;
    }

    for (final component in spots) {
      final light = component.light;
      final base = row * _floatsPerLight;
      final position = component.worldPosition;
      final direction = component.worldDirection;
      floats[base + 0] = position.x;
      floats[base + 1] = position.y;
      floats[base + 2] = position.z;
      floats[base + 3] = _typeSpot;
      floats[base + 4] = light.color.x * light.intensity;
      floats[base + 5] = light.color.y * light.intensity;
      floats[base + 6] = light.color.z * light.intensity;
      floats[base + 7] = light.range > 0.0 ? 1.0 / light.range : 0.0;
      floats[base + 8] = direction.x;
      floats[base + 9] = direction.y;
      floats[base + 10] = direction.z;
      // Precompute the cone scale/offset so the shader is a scale-add-clamp.
      final cosInner = math.cos(light.innerConeAngle);
      final cosOuter = math.cos(light.outerConeAngle);
      final scale = 1.0 / math.max(cosInner - cosOuter, 1e-4);
      floats[base + 11] = scale;
      floats[base + 12] = -cosOuter * scale;
      // Shadow slot (texel 3.y); -1 = no shadow. build() stamps the slot and
      // matrix for shadow-casting spots.
      floats[base + 13] = -1.0;
      floats[base + 14] = math.max(light.falloffExponent, 0.0);
      floats[base + 15] = math.max(light.radius, 0.0);
      writeProfile(base, light.profile, component.node, light.direction);
      // Projected cookie/gobo: when a procedural pattern is configured, write
      // the spot projection matrix into cols 4..7 (shared with shadow stamping
      // if the spot also casts shadows) and cookie params into col 10 (pattern,
      // scale, rotation, strength).
      if (light.volumetricScattering > 0.0) {
        volumetricSpots.add((
          row: row,
          scattering: light.volumetricScattering,
          position: position,
          range: light.range,
        ));
      }
      if (light.cookiePattern != SpotCookiePattern.none) {
        final vp = light.shadowViewProjection(position, direction);
        floats.setRange(base + 16, base + 32, vp.storage);
        floats[base + 40] = light.cookiePattern.index.toDouble();
        floats[base + 41] = math.max(light.cookieScale, 0.01);
        floats[base + 42] = light.cookieRotation;
        floats[base + 43] = light.cookieStrength.clamp(0.0, 1.0);
      }
      cullables.add(
        CullableLight(
          row,
          lightInfluenceBounds(position, light.range),
          worldPosition: position,
          channelMask: light.channelMask,
        ),
      );
      row++;
    }

    for (final component in areas) {
      final light = component.light;
      final base = row * _floatsPerLight;
      final position = component.worldPosition;
      floats[base + 0] = position.x;
      floats[base + 1] = position.y;
      floats[base + 2] = position.z;
      floats[base + 3] = _typeArea;
      floats[base + 4] = light.color.x * light.intensity;
      floats[base + 5] = light.color.y * light.intensity;
      floats[base + 6] = light.color.z * light.intensity;
      floats[base + 7] = light.range > 0.0 ? 1.0 / light.range : 0.0;
      final right = component.worldRight;
      final up = component.worldUp;
      floats[base + 8] = right.x;
      floats[base + 9] = right.y;
      floats[base + 10] = right.z;
      floats[base + 11] = light.width;
      floats[base + 12] = up.x;
      floats[base + 13] = up.y;
      floats[base + 14] = up.z;
      floats[base + 15] = light.height;
      // With no explicit range the influence is unbounded (the form factor
      // fades with distance but never reaches zero), so cull only ranged
      // panels, padded by the panel's own extent.
      final reach = light.range > 0.0
          ? light.range + 0.5 * math.max(light.width, light.height)
          : 0.0;
      cullables.add(
        CullableLight(
          row,
          reach > 0.0 ? lightInfluenceBounds(position, reach) : null,
          worldPosition: position,
          channelMask: light.channelMask,
        ),
      );
      row++;
    }

    for (final component in sphereAreas) {
      final light = component.light;
      final base = row * _floatsPerLight;
      final position = component.worldPosition;
      final radius = math.max(light.radius, 1e-4);
      floats[base + 0] = position.x;
      floats[base + 1] = position.y;
      floats[base + 2] = position.z;
      floats[base + 3] = _typeSphereArea;
      floats[base + 4] = light.color.x * light.intensity;
      floats[base + 5] = light.color.y * light.intensity;
      floats[base + 6] = light.color.z * light.intensity;
      floats[base + 7] = light.range > 0.0 ? 1.0 / light.range : 0.0;
      floats[base + 8] = radius;
      final reach = light.range > 0.0 ? light.range + radius : 0.0;
      cullables.add(
        CullableLight(
          row,
          reach > 0.0 ? lightInfluenceBounds(position, reach) : null,
          worldPosition: position,
          channelMask: light.channelMask,
        ),
      );
      row++;
    }

    for (final component in tubeAreas) {
      final light = component.light;
      final base = row * _floatsPerLight;
      final position = component.worldPosition;
      final axis = component.worldAxis;
      final halfLength = math.max(light.length * 0.5, 1e-4);
      final radius = math.max(light.radius, 1e-4);
      floats[base + 0] = position.x;
      floats[base + 1] = position.y;
      floats[base + 2] = position.z;
      floats[base + 3] = _typeTubeArea;
      floats[base + 4] = light.color.x * light.intensity;
      floats[base + 5] = light.color.y * light.intensity;
      floats[base + 6] = light.color.z * light.intensity;
      floats[base + 7] = light.range > 0.0 ? 1.0 / light.range : 0.0;
      floats[base + 8] = axis.x;
      floats[base + 9] = axis.y;
      floats[base + 10] = axis.z;
      floats[base + 11] = halfLength;
      floats[base + 12] = radius;
      final reach = light.range > 0.0 ? light.range + halfLength + radius : 0.0;
      cullables.add(
        CullableLight(
          row,
          reach > 0.0 ? lightInfluenceBounds(position, reach) : null,
          worldPosition: position,
          channelMask: light.channelMask,
        ),
      );
      row++;
    }

    return _PackedLights(
      floats,
      count,
      cullables,
      rows: rows,
      volumetricSpots: volumetricSpots,
      volumetricPoints: volumetricPoints,
    );
  }
}
