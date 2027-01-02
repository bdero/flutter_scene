import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/components/instanced_mesh_component.dart';
import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render/custom_render_pass.dart' show MipmapFilter;
import 'package:scene_3d/src/render/planar_reflection.dart';
import 'package:scene_3d/src/render/render_layers.dart';

/// A [Component] that renders a per-frame planar reflection of the scene for
/// the mirror surface at its node.
///
/// Each frame the surface is visible, the engine renders one offscreen
/// capture of the scene from the view camera reflected across the surface's
/// plane, with the capture's near plane clamped to that plane so geometry
/// behind the mirror never appears. The plane passes through the node's
/// origin with [localNormal] (the local `+Y` by default) as its facing
/// direction, both taken through the node's world transform.
///
/// Materials in this subtree request the capture with
/// `ShaderMaterial.planarReflection` or the `.fmat` input `planar_reflection`.
/// Requesting depth adds one opaque prepass per reflection group. Give each
/// reflector group its own material instance; a material shared across
/// groups receives one group's capture arbitrarily.
///
/// A capture is a second scene submission. Its GPU fragment cost scales with
/// [resolutionScale], but the CPU and draw-call cost scale with scene
/// complexity like any other view of the scene; bound it with [layerMask].
/// The capture reuses the frame's shadow atlas and runs without screen-space
/// post-processing (no occlusion, reflections, bloom, depth of field, or god
/// rays), and reflectors seen inside a capture draw without their own
/// reflection (their base material look), so captures never recurse. Worst
/// case is one extra scene render per reflection group per frame.
///
/// Captures follow the frame's primary view (the first screen view). Views
/// rendered to a `RenderTexture` composite the previous frame's capture, and
/// additional views reuse the primary view's capture.
/// {@category Rendering}
// TODO(planar-depth-fade): fade the reflection by the reflected hit's
// distance from the plane so tall reflections soften like SSR's range fade.
// TODO(planar-multiview): capture per consuming view; today secondary views
// reuse the primary view's capture, which is approximate for their cameras.
class PlanarReflectorComponent extends Component {
  /// Creates a planar reflector for the mirror surface at the owning node.
  PlanarReflectorComponent({
    this.resolutionScale = 0.5,
    this.overscan = 1.0,
    this.layerMask = kRenderLayerAll,
    this.reflectionGroupId = -1,
    this.clipBias = 1e-3,
    Vector3? localNormal,
    this.prefilterRoughness = false,
    this.blurMipLevels = 5,
    this.maxRoughness = 1.0,
    this.excludeNodes,
    this.enableMsaa = false,
    this.mipmapFilter = MipmapFilter.tent13,
  }) : localNormal = localNormal ?? Vector3(0, 1, 0),
       assert(overscan >= 1.0 && overscan.isFinite),
       assert(
         resolutionScale > 0.0 && resolutionScale.isFinite,
         'resolutionScale must be a positive, finite number.',
       );

  /// The capture's resolution relative to the view it follows, clamped to
  /// `0.1..1.0` at capture time. Defaults to `0.5` (half resolution, a
  /// quarter of the fragment work), matching the screen-space reflection
  /// knob. Setting [enabled] false pauses capturing entirely and the
  /// surface falls back to its base look.
  double resolutionScale;

  /// Capture width and height as multiples of the source view's span.
  /// Values above 1 include a border for distorted reflections at the same
  /// texture resolution. Defaults to 1 (no border).
  ///
  /// {@category Rendering}
  final double overscan;

  /// A bitmask selecting which node layers render into the capture, the
  /// same selection a `RenderView.layerMask` makes. Defaults to every
  /// layer. Use it to keep expensive or irrelevant content out of the
  /// mirror.
  int layerMask;

  /// Reflectors sharing a non-negative group id share one capture per
  /// frame; give co-planar surfaces (tiles of one floor) the same id so
  /// they cost one scene render together. The default `-1` gives this
  /// reflector its own capture. Surfaces in one group must be co-planar;
  /// the group's plane comes from one member.
  int reflectionGroupId;

  /// World-space offset of the capture's clip plane in front of the mirror
  /// plane, keeping the surface itself (and coplanar acne) out of the
  /// capture. The default suits meter-scale scenes.
  double clipBias;

  /// The mirror plane's facing direction in the node's local space.
  /// Defaults to `+Y` (a floor mirror when the node is unrotated).
  Vector3 localNormal;

  /// Whether to generate a filtered mip chain after capturing so materials
  /// sampling `GetPlanarReflection(roughness)` blur glossy reflections by
  /// surface roughness. Off by default so sharp mirrors pay no extra passes.
  bool prefilterRoughness;

  /// Number of mip levels generated when [prefilterRoughness] is true,
  /// clamped to `2..6` and bounded by the capture dimensions.
  int blurMipLevels;

  /// Surface roughness above which `GetPlanarReflection(roughness)` fades its
  /// alpha to zero so rough surfaces fall back cleanly to the environment.
  double maxRoughness;

  /// Optional nodes (and their subtrees) excluded from this reflector's
  /// capture pass.
  Set<Node>? excludeNodes;

  /// Enables 4x MSAA on the mirrored capture pass to reduce edge and specular
  /// shimmer in reflections. Defaults to false. Backends without offscreen
  /// MSAA capture one sample.
  bool enableMsaa;

  /// Downsample filter used to generate blur mip levels when
  /// [prefilterRoughness] is true. Defaults to [MipmapFilter.tent13]; use
  /// [MipmapFilter.tent13Karis] to suppress bright HDR specular outliers.
  MipmapFilter mipmapFilter;

  /// The mirror plane in world space, derived from the node's transform:
  /// through the node's origin, facing [localNormal] under the node's
  /// rotation and scale.
  Plane worldPlane() {
    final transform = node.globalTransform;
    final point = transform.getTranslation();
    // Normals transform by the inverse transpose so non-uniform scale keeps
    // the plane's facing correct; a singular transform falls back to the
    // raw rotation.
    final rotation = transform.getRotation();
    final inverted = Matrix3.copy(rotation);
    final normalMatrix = inverted.invert() != 0.0
        ? (inverted..transpose())
        : rotation;
    final normal = (normalMatrix * localNormal) as Vector3;
    if (normal.length2 < 1e-24) {
      return Plane.normalconstant(Vector3(0, 1, 0), -point.y);
    }
    normal.normalize();
    return Plane.normalconstant(normal, -normal.dot(point));
  }

  /// This frame's capture, or null while none is active. Set by the
  /// renderer.
  @internal
  PlanarReflectionFrame? get internalFrame => _frame;
  PlanarReflectionFrame? _frame;

  /// Routes [frame] (or its absence) to the mirror surface's materials, the
  /// ones in this node's subtree that sample a planar reflection. Called by
  /// the renderer each frame before the view's scene pass encodes.
  /// Returns whether any receiver needs the reflected depth.
  @internal
  bool internalDistributeFrame(PlanarReflectionFrame? frame) {
    if (_frame == null && frame == null) return false;
    _frame = frame;
    if (!isAttached) return false;
    var needsDepth = false;
    void assign(Material material) {
      if (!material.usesPlanarReflection) return;
      material.planarReflectionFrame = frame;
      needsDepth |= material.usesPlanarReflectionDepth;
    }

    void visit(Node target) {
      for (final component in target.getComponents<MeshComponent>()) {
        for (final primitive in component.mesh.primitives) {
          assign(primitive.material);
        }
      }
      for (final component in target.getComponents<InstancedMeshComponent>()) {
        assign(component.instancedMesh.material);
      }
      for (final child in target.children) {
        visit(child);
      }
    }

    visit(node);
    return needsDepth;
  }

  @override
  void onMount() {
    node.internalRenderScene?.addPlanarReflectorComponent(this);
  }

  @override
  void onUnmount() {
    internalDistributeFrame(null);
    if (isAttached) {
      node.internalRenderScene?.removePlanarReflectorComponent(this);
    }
  }
}
