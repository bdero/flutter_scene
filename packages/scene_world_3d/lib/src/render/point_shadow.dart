import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/components/point_light_component.dart';
import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_world_3d/src/light.dart'
    show debugWarnCompiledOutLightingFeatures;
import 'package:scene_world_3d/src/shaders.dart'
    show compiledOutLightingFeatures;
import 'package:scene_world_3d/src/render/shadow_caster_selection.dart';

// TODO(point-shadow-cache): point faces re-render every caster every frame;
// route static casters through cached tiles like the directional cascades.
/// The most point lights that can cast a shadow at once. Each costs six
/// perspective depth passes and two tiles in the shared shadow atlas (the six
/// cube faces pack four to a tile at half its edge), so the count is capped;
/// point lights past the budget shade unshadowed.
const int kMaxPointShadows = 4;

/// Cube faces per point-shadow caster.
const int kPointShadowFaces = 6;

/// Atlas tiles per point-shadow caster: six faces at half the tile edge, four
/// to a tile. A tile's edge is twice the light's `shadowMapResolution`.
const int kPointShadowTilesPerLight = 2;

/// The shadow-casting point lights selected for a frame, in slot order (a
/// caster's slot is its index here; its atlas tiles are
/// `slot * kPointShadowTilesPerLight` and the one after). Every shadow
/// parameter is per-light (each rides its own params-texture row).
class PointShadowFrame {
  PointShadowFrame({
    required this.casters,
    required this.casterChannelMasks,
    required this.dropped,
  });

  /// The shadow-casting point components, index = slot.
  final List<PointLightComponent> casters;

  /// Each caster's shadow-caster channel mask (parallel to [casters]); a node
  /// renders into that light's faces only when its light channels intersect.
  final List<int> casterChannelMasks;

  /// In-view point lights that asked for a shadow but got no slot.
  final List<PointLightComponent> dropped;

  /// World -> clip matrix for face [face] of the caster in [slot].
  Matrix4 faceMatrix(int slot, int face) => casters[slot].light
      .pointShadowFaceViewProjection(casters[slot].worldPosition, face);

  /// The slot assigned to [component], or -1 when it is not a shadow caster
  /// this frame.
  int slotOf(PointLightComponent component) => casters.indexOf(component);
}

/// Selects up to [kMaxPointShadows] shadow-casting point lights from [points]
/// (see [selectShadowCasters] for how [views] and [previous] pick them), or
/// null when none cast a shadow.
///
/// A build whose lit shaders compiled point shadows out ([compiledOut],
/// defaulting to the loaded bundle's set) grants no slots, so no face renders
/// and every surface, shadow catchers included, draws the lights unshadowed.
PointShadowFrame? collectPointShadows(
  List<PointLightComponent> points, {
  ShadowViewVolumes? views,
  Set<Object>? previous,
  Set<LightingFeature>? compiledOut,
}) {
  final off = compiledOut ?? compiledOutLightingFeatures;
  if (off.contains(LightingFeature.pointShadows)) {
    if (points.any((point) => point.light.castsShadow)) {
      debugWarnCompiledOutLightingFeatures({LightingFeature.pointShadows}, off);
    }
    return null;
  }
  final selection = selectShadowCasters(
    points,
    budget: kMaxPointShadows,
    castsShadow: (point) => point.light.castsShadow,
    bounds: (point) =>
        Sphere.centerRadius(point.worldPosition, point.light.range),
    views: views,
    previous: previous,
  );
  final casters = selection.casters;
  if (casters.isEmpty) return null;
  return PointShadowFrame(
    casters: casters,
    casterChannelMasks: [
      for (final caster in casters) caster.light.shadowCasterChannelMask,
    ],
    dropped: selection.dropped,
  );
}
