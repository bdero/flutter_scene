import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene/src/id.dart';
import 'package:scene/src/property_value.dart';

/// A node's local transform, stored either as a 4x4 [matrix] or as a
/// decomposed translation/rotation/scale ([TrsTransform]). The importer
/// emits TRS for clean diffs; the runtime composes a [Matrix4].
/// {@category Documents}
sealed class TransformSpec {
  const TransformSpec({this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The transform as a 4x4 matrix.
  Matrix4 toMatrix4();
}

/// A transform stored as an explicit 4x4 matrix.
/// {@category Documents}
class MatrixTransform extends TransformSpec {
  MatrixTransform(this.matrix, {super.unknown});

  /// The 4x4 local transform.
  final Matrix4 matrix;

  @override
  Matrix4 toMatrix4() => matrix.clone();
}

/// A transform stored as decomposed translation, rotation, and scale.
/// {@category Documents}
class TrsTransform extends TransformSpec {
  TrsTransform({
    Vector3? translation,
    Quaternion? rotation,
    Vector3? scale,
    super.unknown,
  }) : translation = translation ?? Vector3.zero(),
       rotation = rotation ?? Quaternion.identity(),
       scale = scale ?? Vector3(1, 1, 1);

  /// The translation component.
  final Vector3 translation;

  /// The rotation component.
  final Quaternion rotation;

  /// The scale component.
  final Vector3 scale;

  @override
  Matrix4 toMatrix4() => Matrix4.compose(translation, rotation, scale);
}

/// A serialized component: a stable [type] name plus a typed property bag.
///
/// The [type] is resolved through the component codec registry at
/// realization; the [properties] hold the component's typed fields.
/// {@category Documents}
class ComponentSpec {
  /// Creates a component of the given [type] with optional [properties].
  ComponentSpec(
    this.type, {
    Map<String, PropertyValue>? properties,
    this.unknown = const {},
  }) : properties = properties ?? {};

  /// The registered component type name (for example `mesh`,
  /// `directionalLight`, `camera`).
  final String type;

  /// The component's typed fields, keyed by field name.
  final Map<String, PropertyValue> properties;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// Whether a prefab instance's content loads eagerly with the scene or is
/// streamed in on demand.
/// {@category Documents}
enum LoadPolicy {
  /// Loaded with the containing scene.
  eager,

  /// A lightweight placeholder until explicitly loaded (level streaming).
  lazy,
}

/// One per-instance override of a prefab: set the property at [path] on the
/// node [target] (in the prefab's local id space) to [value].
/// {@category Documents}
class PropertyOverride {
  /// Creates an override of [path] on [target] to [value].
  PropertyOverride({
    required this.target,
    required this.path,
    required this.value,
    this.unknown = const {},
  });

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The node in the referenced prefab whose property is overridden.
  final LocalId target;

  /// A dotted property path, for example `components.mesh.material`,
  /// `components.mesh.primitives.0.material`, or `transform.trs.t`.
  final String path;

  /// The overriding value (absolute, not a relative delta).
  final PropertyValue value;
}

/// Grafts a host-scene node (and its subtree) into a prefab instance under one
/// of the prefab's internal nodes. [node] is a real node in the host document
/// (so it edits and deletes like any other node); [parent] is the prefab-local
/// node it attaches under, or null to attach under the instance's root.
///
/// This is how content added to an instance (a prop on a rig's hand bone)
/// stays fully editable: the node lives in the host scene, and composition
/// moves it under the prefab node at realize time.
/// {@category Documents}
class Attachment {
  /// Attaches host node [node] under prefab-local [parent].
  Attachment(this.node, {this.parent, this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The host-document node id grafted into the instance.
  final LocalId node;

  /// The prefab-local node this attaches under, or null for the instance root.
  final LocalId? parent;
}

/// The data that makes a [NodeSpec] a prefab instance: a reference to another
/// `.fscene` plus the per-instance delta (overrides and added/removed
/// content). The prefab composer applies these against the referenced
/// document; a plain node leaves [NodeSpec.instance] null.
/// {@category Documents}
class PrefabInstanceSpec {
  /// Creates a prefab instance of [source] with an optional delta.
  PrefabInstanceSpec({
    required this.source,
    this.load = LoadPolicy.eager,
    List<PropertyOverride>? overrides,
    List<Attachment>? attachments,
    List<LocalId>? removedNodes,
    List<ComponentSpec>? addedComponents,
    List<String>? removedComponentTypes,
    List<MemberComponent>? memberComponents,
    this.unknown = const {},
  }) : overrides = overrides ?? [],
       attachments = attachments ?? [],
       removedNodes = removedNodes ?? [],
       addedComponents = addedComponents ?? [],
       removedComponentTypes = removedComponentTypes ?? [],
       memberComponents = memberComponents ?? [];

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The referenced prefab `.fscene`.
  final AssetRef source;

  /// Whether the instance's content loads eagerly or streams in. Asset-backed
  /// loaders resolve [source] relative to the declaring document for both
  /// policies.
  final LoadPolicy load;

  /// Per-property overrides applied on top of the prefab.
  final List<PropertyOverride> overrides;

  /// Host-scene nodes grafted into this instance under prefab-local parents.
  final List<Attachment> attachments;

  /// Prefab nodes (by their local id in the prefab) suppressed on this
  /// instance.
  final List<LocalId> removedNodes;

  /// Components added to the instance's root that the prefab does not have.
  final List<ComponentSpec> addedComponents;

  /// Prefab component types suppressed on this instance's root.
  final List<String> removedComponentTypes;

  /// Components added to prefab member nodes on this instance, targeted by
  /// the member's id in the prefab's own id space. Composed in before the
  /// [overrides], so an override can address their properties.
  final List<MemberComponent> memberComponents;

  /// A copy with the given fields replaced. Copy sites must use this (not a
  /// field-by-field reconstruction) so a new delta field is never dropped.
  PrefabInstanceSpec copyWith({
    AssetRef? source,
    LoadPolicy? load,
    List<PropertyOverride>? overrides,
    List<Attachment>? attachments,
    List<LocalId>? removedNodes,
    List<ComponentSpec>? addedComponents,
    List<String>? removedComponentTypes,
    List<MemberComponent>? memberComponents,
    Map<String, Object?>? unknown,
  }) => PrefabInstanceSpec(
    source: source ?? this.source,
    load: load ?? this.load,
    overrides: overrides ?? this.overrides,
    attachments: attachments ?? this.attachments,
    removedNodes: removedNodes ?? this.removedNodes,
    addedComponents: addedComponents ?? this.addedComponents,
    removedComponentTypes: removedComponentTypes ?? this.removedComponentTypes,
    memberComponents: memberComponents ?? this.memberComponents,
    unknown: unknown ?? this.unknown,
  );
}

/// One component an instance adds to a prefab member node.
/// {@category Documents}
class MemberComponent {
  /// Creates a member-component record.
  MemberComponent({
    required this.member,
    required this.component,
    this.unknown = const {},
  });

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The target node's id in the prefab's own id space.
  final LocalId member;

  /// The component carried onto that member.
  final ComponentSpec component;
}

/// A node in the document's scene graph.
///
/// Identity is the stable [id]; [name] is a non-identifying label kept for
/// animation binding and name lookup. Hierarchy is by [children] id list.
/// A node is either a plain node or, when [instance] is non-null, a prefab
/// instance.
/// {@category Documents}
class NodeSpec {
  /// Creates a node with the given stable [id].
  NodeSpec({
    required this.id,
    this.name = '',
    TransformSpec? transform,
    List<LocalId>? children,
    List<ComponentSpec>? components,
    this.layers = 1,
    this.skin,
    this.instance,
    this.visible = true,
    this.shadowCastingMode = 'on',
    this.receivesShadows = true,
    this.renderOrder = 0.0,
    this.unknown = const {},
  }) : transform = transform ?? TrsTransform(),
       children = children ?? [],
       components = components ?? [];

  /// This node's stable, document-scoped id.
  final LocalId id;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// A non-identifying label (used for animation binding and name lookup).
  String name;

  /// The node's local transform.
  TransformSpec transform;

  /// Child node ids, in order.
  final List<LocalId> children;

  /// The components attached to this node.
  final List<ComponentSpec> components;

  /// The render-layer bitmask (defaults to layer 0).
  int layers;

  /// The skin bound to this node, or null.
  LocalId? skin;

  /// Non-null when this node is a prefab instance.
  PrefabInstanceSpec? instance;

  /// Whether this node (and so its subtree) renders. Hidden nodes still
  /// realize and tick; only drawing is skipped.
  bool visible;

  /// How this node's meshes cast shadows: `off`, `on` (the default),
  /// `doubleSided`, or `shadowsOnly`. Names match the renderer's
  /// `ShadowCastingMode`; an unknown name realizes as `on`.
  String shadowCastingMode;

  /// Whether this node's meshes receive shadows (the renderer's
  /// `Node.receivesShadows`). Defaults to true.
  bool receivesShadows;

  /// Where this node's meshes draw within their pass, lowest first (the
  /// renderer's `Node.renderOrder`). Defaults to 0.
  double renderOrder;
}

/// An axis-aligned bounding box in a resource's local space.
/// {@category Documents}
class BoundsSpec {
  /// Creates bounds spanning [min] to [max].
  BoundsSpec({required this.min, required this.max, this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The minimum corner.
  final Vector3 min;

  /// The maximum corner.
  final Vector3 max;
}

/// A shared, id-keyed resource referenced by nodes (and other resources).
/// {@category Documents}
sealed class ResourceSpec {
  ResourceSpec(this.id, {this.unknown = const {}});

  /// This resource's stable, document-scoped id.
  final LocalId id;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// A procedural geometry the runtime builds from parameters (rather than from
/// baked vertex buffers). Compact and editable; no payload needed.
/// {@category Documents}
sealed class ProceduralGeometry {
  const ProceduralGeometry({this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// A box of the given [extents], optionally with per-corner debug colors.
/// {@category Documents}
class CuboidGeometrySpec extends ProceduralGeometry {
  /// Creates a cuboid spec.
  CuboidGeometrySpec({
    required this.extents,
    this.debugColors = false,
    super.unknown,
  });

  /// The box dimensions.
  final Vector3 extents;

  /// Whether each corner carries a distinct debug color.
  final bool debugColors;
}

/// A flat plane in the XZ plane.
/// {@category Documents}
class PlaneGeometrySpec extends ProceduralGeometry {
  /// Creates a plane spec.
  PlaneGeometrySpec({
    this.width = 1.0,
    this.depth = 1.0,
    this.segmentsX = 1,
    this.segmentsZ = 1,
    super.unknown,
  });

  /// Size along X.
  final double width;

  /// Size along Z.
  final double depth;

  /// Grid subdivisions along X.
  final int segmentsX;

  /// Grid subdivisions along Z.
  final int segmentsZ;
}

/// A UV sphere.
/// {@category Documents}
class SphereGeometrySpec extends ProceduralGeometry {
  /// Creates a sphere spec.
  SphereGeometrySpec({
    this.radius = 0.5,
    this.segments = 32,
    this.rings = 16,
    super.unknown,
  });

  /// The sphere radius.
  final double radius;

  /// Divisions around the equator.
  final int segments;

  /// Divisions from pole to pole.
  final int rings;
}

/// A torus centered on the origin around the Y axis.
/// {@category Documents}
class TorusGeometrySpec extends ProceduralGeometry {
  /// Creates a torus spec.
  TorusGeometrySpec({
    this.radius = 0.5,
    this.tubeRadius = 0.15,
    this.radialSegments = 32,
    this.tubularSegments = 16,
    super.unknown,
  });

  /// Distance from the origin to the tube center.
  final double radius;

  /// Tube radius.
  final double tubeRadius;

  /// Divisions around the main ring.
  final int radialSegments;

  /// Divisions around the tube.
  final int tubularSegments;
}

/// A geodesic sphere made by subdividing an icosahedron.
/// {@category Documents}
class IcosphereGeometrySpec extends ProceduralGeometry {
  /// Creates an icosphere spec.
  IcosphereGeometrySpec({
    this.radius = 0.5,
    this.subdivisions = 2,
    super.unknown,
  });

  /// Sphere radius.
  final double radius;

  /// Recursive triangle subdivision count.
  final int subdivisions;
}

/// Mesh geometry, sourced either from a binary [payload] chunk (imported
/// content) or a [procedural] descriptor (a runtime primitive). Exactly one
/// source is set. Carries optional local [bounds] and optional
/// [morphTargets].
/// {@category Documents}
class GeometryResource extends ResourceSpec {
  /// Creates a geometry resource from payload chunks (a [vertices] buffer and
  /// optional [indices] buffer) or a [procedural] descriptor.
  GeometryResource(
    super.id, {
    this.vertices,
    this.indices,
    this.procedural,
    this.bounds,
    this.topology = 'triangle',
    this.morphTargets,
    this.legacyWinding = false,
    this.legacyLeftHanded = false,
    super.unknown,
  }) : assert(
         (vertices == null) != (procedural == null),
         'A geometry has exactly one source: a vertex payload or a procedural '
         'descriptor',
       );

  /// The binary chunk holding this geometry's vertex buffer, or null when
  /// [procedural] is set. Its layout lives on the referenced payload.
  final LocalId? vertices;

  /// The binary chunk holding this geometry's index buffer, or null for a
  /// non-indexed payload geometry (always null when [procedural] is set). The
  /// element width (`uint16` / `uint32`) lives on the referenced payload's
  /// `format`.
  final LocalId? indices;

  /// The procedural descriptor, or null when [vertices] is set.
  final ProceduralGeometry? procedural;

  /// The geometry's local-space bounds, when known.
  final BoundsSpec? bounds;

  /// How the vertex/index data assembles into primitives (mapped to the
  /// runtime enum at realization): `triangle`, `triangleStrip`, `line`,
  /// `lineStrip`, or `point`.
  final String topology;

  /// The geometry's morph target (blend shape) data, or null when unmorphed.
  final MorphTargetsSpec? morphTargets;

  /// Whether this geometry was migrated from an older document version (< 5)
  /// that stored indices with clockwise winding.
  final bool legacyWinding;

  /// Whether this geometry was migrated from an older document version (< 6)
  /// that stored vertex payloads in left-handed space (+Z forward).
  final bool legacyLeftHanded;
}

/// Morph target data on a [GeometryResource]: the delta payload plus target
/// metadata.
///
/// The [deltas] chunk holds dense float32 delta slabs, target-major and
/// aligned with the geometry's vertex order: every target's position deltas
/// (`targetCount * vertexCount * 3` floats), then the same shape of normal
/// deltas when [hasNormalDeltas], then tangent deltas (xyz) when
/// [hasTangentDeltas].
/// {@category Documents}
class MorphTargetsSpec {
  /// Creates a morph targets description over the [deltas] payload.
  MorphTargetsSpec({
    required this.deltas,
    required this.targetCount,
    this.hasNormalDeltas = false,
    this.hasTangentDeltas = false,
    List<String>? targetNames,
    List<double>? defaultWeights,
    this.unknown = const {},
  }) : targetNames = targetNames ?? const [],
       defaultWeights = defaultWeights ?? const [];

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The binary chunk holding the delta slabs.
  final LocalId deltas;

  /// The number of morph targets.
  final int targetCount;

  /// Whether [deltas] carries a normal-delta slab after the positions.
  final bool hasNormalDeltas;

  /// Whether [deltas] carries a tangent-delta slab after the normals.
  final bool hasTangentDeltas;

  /// The target names (from the source asset's `extras.targetNames`), or
  /// empty when unnamed.
  final List<String> targetNames;

  /// The mesh-authored default weights, or empty for all-zero defaults.
  final List<double> defaultWeights;
}

/// A texture sourced either from an embedded [payload] chunk or an external
/// image [asset].
/// {@category Documents}
class TextureResource extends ResourceSpec {
  /// Creates a texture from an embedded [payload] or an external [asset].
  TextureResource(
    super.id, {
    this.payload,
    this.asset,
    this.content = 'color',
    super.unknown,
  }) : assert(
         (payload == null) != (asset == null),
         'A texture has exactly one source: a payload or an asset',
       );

  /// The embedded image chunk, or null when [asset] is set.
  final LocalId? payload;

  /// The external image asset, or null when [payload] is set.
  final AssetRef? asset;

  /// What the pixels represent (`color`, `data`, `normal`), mapped to the
  /// runtime `TextureContent` at realization. Mip levels downsample by this
  /// rule, so a normal map averages as vectors rather than as color.
  final String content;
}

/// An offscreen render target a serialized render view draws into and
/// materials sample by id (the runtime `RenderTexture`).
/// {@category Documents}
class RenderTextureResource extends ResourceSpec {
  /// Creates a render-texture resource.
  RenderTextureResource(
    super.id, {
    required this.width,
    required this.height,
    this.update = 'everyFrame',
    this.intervalMilliseconds,
    this.filter = 'linear',
    this.wrap = 'clampToEdge',
    super.unknown,
  });

  /// Target width in physical pixels.
  final int width;

  /// Target height in physical pixels.
  final int height;

  /// The update policy name (`everyFrame`, `interval`, `manual`), mapped
  /// to the runtime `RenderTextureUpdate` at realization.
  final String update;

  /// The interval for the `interval` policy, in milliseconds.
  final int? intervalMilliseconds;

  /// The sampling filter name (`linear`, `nearest`).
  final String filter;

  /// The sampling wrap-mode name (`clampToEdge`, `repeat`, `mirror`).
  final String wrap;
}

/// A material: a [type] (for example `physicallyBased`, `unlit`, `fmat`)
/// plus typed [properties]. An `fmat` material references its `.fmat` source
/// via [asset].
/// {@category Documents}
class MaterialResource extends ResourceSpec {
  /// Creates a material of the given [type].
  MaterialResource(
    super.id, {
    required this.type,
    this.name = '',
    Map<String, PropertyValue>? properties,
    this.asset,
    super.unknown,
  }) : properties = properties ?? {};

  /// The material kind (`physicallyBased`, `unlit`, `fmat`, ...).
  final String type;

  /// The material's name, empty when the source asset left it unnamed.
  final String name;

  /// Typed material parameters (factors, texture refs, alpha mode, ...).
  final Map<String, PropertyValue> properties;

  /// For `fmat` materials, the `.fmat` source asset; otherwise null.
  final AssetRef? asset;

  /// A copy with the given fields replaced, so rewriters carry every other
  /// field (including ones added later) without listing them.
  MaterialResource copyWith({
    String? type,
    String? name,
    Map<String, PropertyValue>? properties,
    AssetRef? asset,
  }) => MaterialResource(
    id,
    type: type ?? this.type,
    name: name ?? this.name,
    properties: properties ?? this.properties,
    asset: asset ?? this.asset,
  );
}

/// A reusable image-based-lighting environment in the resource pool, referenced
/// by the stage's global environment and by environment-volume components.
///
/// Bundles the blendable look (the same fields the stage carries): the
/// image-based-lighting environment, its intensity and reflection-cube size,
/// exposure, tone mapping, the skybox, and sky-driven lighting. Realizes to a
/// runtime `EnvironmentSettings`.
/// {@category Documents}
class EnvironmentResource extends ResourceSpec {
  /// Creates an environment resource with the documented defaults.
  EnvironmentResource(
    super.id, {
    this.name = '',
    this.environment = const StudioEnvironment(),
    this.environmentIntensity = 1.0,
    this.exposure = 1.0,
    this.toneMapping = 'pbrNeutral',
    this.agxWhite = 16.29,
    this.agxContrast = 1.25,
    this.environmentRotationY = 0.0,
    this.environmentMirrorZ = false,
    this.radianceCubeSize,
    this.skybox,
    this.skyEnvironment,
    EnvironmentEffectsSpec? effects,
    this.overridesEffects = true,
    super.unknown,
  }) : effects = effects ?? EnvironmentEffectsSpec();

  /// A human-readable label shown in the editor (not load-bearing).
  String name;

  /// The image-based-lighting environment.
  EnvironmentSpec environment;

  /// Scalar multiplier on the environment's contribution.
  double environmentIntensity;

  /// Linear exposure multiplier applied before tone mapping.
  double exposure;

  /// The tone-mapping operator name.
  String toneMapping;

  /// Linear scene value mapped to display white by AgX.
  double agxWhite;

  /// Contrast applied by AgX around middle gray.
  double agxContrast;

  /// Rotation around the world Y axis applied when sampling the environment.
  double environmentRotationY;

  /// Whether the environment is mirrored across the XY plane before
  /// [environmentRotationY] applies, so a world direction `(x, y, z)` samples
  /// it at `(x, y, -z)`. Reverses an equirect's longitude. Documents written
  /// before format version 6 migrate with this set, since their content is
  /// reflected across Z and the environment image is not.
  bool environmentMirrorZ;

  /// The reflection/ambient cubemap size, or null for the engine default.
  int? radianceCubeSize;

  /// The visible background sky, when set.
  SkyboxSpec? skybox;

  /// Sky-driven lighting, when set.
  SkyEnvironmentSpec? skyEnvironment;

  /// Blendable rendering and post-processing settings for this look.
  EnvironmentEffectsSpec effects;

  /// Whether [effects] replace the live scene's current effect settings.
  ///
  /// Version 1 documents without authored effects leave them unchanged.
  bool overridesEffects;
}

/// Rendering and post-processing settings carried by an environment resource.
///
/// These settings are shared by the global environment and spatial environment
/// volumes, so every field can be blended when the camera enters a volume.
/// {@category Documents}
class EnvironmentEffectsSpec {
  /// Creates effect settings with the runtime defaults.
  EnvironmentEffectsSpec({
    this.colorGradingEnabled = false,
    this.brightness = 1.0,
    this.contrast = 1.0,
    this.saturation = 1.0,
    this.temperature = 0.0,
    this.tint = 0.0,
    Vector3? lift,
    Vector3? gamma,
    Vector3? gain,
    this.colorGradingLut,
    this.colorGradingLutBlend = 1.0,
    this.bloomEnabled = false,
    this.bloomThreshold = 1.0,
    this.bloomIntensity = 0.15,
    this.bloomScatter = 0.7,
    this.lensFlareEnabled = false,
    this.lensFlareIntensity = 1.0,
    this.lensFlareGhostCount = 4,
    this.lensFlareGhostSpacing = 0.3,
    this.lensFlareHaloRadius = 0.35,
    this.lensFlareHaloIntensity = 1.0,
    this.lensFlareChromaticAberration = 0.005,
    this.vignetteEnabled = false,
    this.vignetteIntensity = 0.5,
    this.vignetteRadius = 0.75,
    this.vignetteSmoothness = 0.5,
    this.chromaticAberrationEnabled = false,
    this.chromaticAberrationIntensity = 0.2,
    this.filmGrainEnabled = false,
    this.filmGrainIntensity = 0.3,
    this.ambientOcclusionEnabled = false,
    this.ambientOcclusionMethod = 'obscurance',
    this.ambientOcclusionRadius = 0.33,
    this.ambientOcclusionIntensity = 1.0,
    this.ambientOcclusionBias = 0.07,
    this.ambientOcclusionPower = 1.5,
    this.ambientOcclusionDetail = 0.5,
    this.ambientOcclusionHorizonAngle = 0.06,
    this.ambientOcclusionDirectLightAffect = 0.0,
    this.ambientOcclusionMultiBounce = 0.0,
    this.ambientOcclusionSampleCount = 16,
    this.ambientOcclusionSliceCount = 3,
    this.ambientOcclusionStepsPerSlice = 3,
    this.ambientOcclusionVisibilityBitmask = false,
    this.ambientOcclusionThickness = 0.5,
    this.ambientOcclusionThicknessHeuristic = 0.004,
    this.ambientOcclusionBentNormals = false,
    this.ambientOcclusionIndirectLight = 0.0,
    this.ambientOcclusionHalfResolution = true,
    this.ambientOcclusionDepthMipChain = false,
    this.ambientOcclusionSpecularMode = 'none',
    this.screenSpaceReflectionsEnabled = false,
    this.screenSpaceReflectionsIntensity = 1.0,
    this.screenSpaceReflectionsMaxDistance = 24.4,
    this.screenSpaceReflectionsThickness = 0.46,
    this.screenSpaceReflectionsRelativeThickness = 0.02,
    this.screenSpaceReflectionsStride = 9.0,
    this.screenSpaceReflectionsMaxSteps = 90,
    this.screenSpaceReflectionsBlur = 0.3,
    this.screenSpaceReflectionsDistanceFadeStart = 0.0,
    this.screenSpaceReflectionsResolutionScale = 1.0,
    this.globalIlluminationEnabled = false,
    this.globalIlluminationVolumeMode = 'followCamera',
    Vector3? globalIlluminationResolution,
    Vector3? globalIlluminationExtents,
    this.globalIlluminationIntensity = 1.0,
    this.globalIlluminationHysteresis = 0.95,
    this.globalIlluminationShadowBias = 0.3,
    this.globalIlluminationVisibility = 0.7,
    this.globalIlluminationVisibilityBias = 0.08,
    this.globalIlluminationProbeUpdateBudget = 0,
    this.globalIlluminationInjectionResolution = 'eighth',
    this.globalIlluminationFireflyClamp = 8.0,
    this.globalIlluminationEmissiveBoost = 1.0,
    this.globalIlluminationUpdateWhenIdleOnly = false,
    this.globalIlluminationBakeOnly = false,
    this.temporalAntiAliasingEnabled = false,
    this.temporalAntiAliasingMinimumCurrentWeight = 0.15,
    this.temporalAntiAliasingVarianceGamma = 1.2,
    this.temporalAntiAliasingSharpness = 0.15,
    this.temporalAntiAliasingJitterSequenceLength = 11,
    this.temporalAntiAliasingJitterScale = 0.46,
    this.temporalAntiAliasingObjectMotion = false,
    this.temporalAntiAliasingSkinnedMotion = false,
    this.smaaThreshold = 0.1,
    this.smaaMaxSearchSteps = 16,
    this.smaaMaxDiagonalSearchSteps = 8,
    this.smaaCornerRounding = 25.0,
    this.fogEnabled = false,
    this.fogMode = 'exponential',
    Vector3? fogColor,
    this.fogSkyColorInfluence = 0.0,
    this.fogDensity = 0.02,
    this.fogStart = 0.0,
    this.fogEnd = 200.0,
    this.fogMaxOpacity = 1.0,
    this.fogCutoffDistance = 0.0,
    this.fogHeight = 0.0,
    this.fogHeightFalloff = 0.0,
    this.fogSunInScatter = 0.0,
    this.fogSunInScatterExponent = 8.0,
    this.godRaysEnabled = false,
    this.godRaysIntensity = 1.0,
    this.godRaysDensity = 0.5,
    this.godRaysAnisotropy = 0.7,
    this.godRaysStepCount = 24,
    this.godRaysMaxDistance = 200.0,
    this.godRaysJitter = 1.0,
    Vector3? godRaysColor,
    this.depthOfFieldEnabled = false,
    this.depthOfFieldFocusDistance = 10.0,
    this.depthOfFieldFStop = 2.8,
    this.depthOfFieldFocalLength = 0.0,
    this.depthOfFieldSensorHeight = 0.024,
    this.depthOfFieldBlurScale = 1.0,
    this.depthOfFieldMaxForegroundBlur = 24.0,
    this.depthOfFieldMaxBackgroundBlur = 32.0,
    this.depthOfFieldBladeCount = 0,
    this.depthOfFieldBladeRotation = 0.0,
    this.depthOfFieldBladeCurvature = 0.0,
    this.depthOfFieldQuality = 'medium',
    this.autoExposureEnabled = false,
    this.autoExposureStrength = 0.55,
    this.autoExposureCompensation = 0.0,
    this.autoExposureMinEv = -4.0,
    this.autoExposureMaxEv = 4.0,
    this.autoExposureSpeedUp = 3.0,
    this.autoExposureSpeedDown = 1.0,
    this.unknown = const {},
    this.unknownInGroups = const {},
  }) : lift = lift ?? Vector3.zero(),
       gamma = gamma ?? Vector3.all(1.0),
       gain = gain ?? Vector3.all(1.0),
       globalIlluminationResolution =
           globalIlluminationResolution ?? Vector3(16, 8, 16),
       globalIlluminationExtents =
           globalIlluminationExtents ?? Vector3(20, 10, 20),
       fogColor = fogColor ?? Vector3(0.6, 0.7, 0.8),
       godRaysColor = godRaysColor ?? Vector3.all(1.0);

  /// Effects-level keys this build does not recognize, kept verbatim.
  final Map<String, Object?> unknown;

  /// Per-group keys this build does not recognize, keyed by group name, so
  /// a newer engine's setting inside a known group survives a round trip.
  final Map<String, Map<String, Object?>> unknownInGroups;

  /// Creates an independent copy of [other].
  EnvironmentEffectsSpec.copy(EnvironmentEffectsSpec other)
    : this(
        colorGradingEnabled: other.colorGradingEnabled,
        brightness: other.brightness,
        contrast: other.contrast,
        saturation: other.saturation,
        temperature: other.temperature,
        tint: other.tint,
        lift: other.lift.clone(),
        gamma: other.gamma.clone(),
        gain: other.gain.clone(),
        colorGradingLut: other.colorGradingLut,
        colorGradingLutBlend: other.colorGradingLutBlend,
        bloomEnabled: other.bloomEnabled,
        bloomThreshold: other.bloomThreshold,
        bloomIntensity: other.bloomIntensity,
        bloomScatter: other.bloomScatter,
        lensFlareEnabled: other.lensFlareEnabled,
        lensFlareIntensity: other.lensFlareIntensity,
        lensFlareGhostCount: other.lensFlareGhostCount,
        lensFlareGhostSpacing: other.lensFlareGhostSpacing,
        lensFlareHaloRadius: other.lensFlareHaloRadius,
        lensFlareHaloIntensity: other.lensFlareHaloIntensity,
        lensFlareChromaticAberration: other.lensFlareChromaticAberration,
        vignetteEnabled: other.vignetteEnabled,
        vignetteIntensity: other.vignetteIntensity,
        vignetteRadius: other.vignetteRadius,
        vignetteSmoothness: other.vignetteSmoothness,
        chromaticAberrationEnabled: other.chromaticAberrationEnabled,
        chromaticAberrationIntensity: other.chromaticAberrationIntensity,
        filmGrainEnabled: other.filmGrainEnabled,
        filmGrainIntensity: other.filmGrainIntensity,
        ambientOcclusionEnabled: other.ambientOcclusionEnabled,
        ambientOcclusionMethod: other.ambientOcclusionMethod,
        ambientOcclusionRadius: other.ambientOcclusionRadius,
        ambientOcclusionIntensity: other.ambientOcclusionIntensity,
        ambientOcclusionBias: other.ambientOcclusionBias,
        ambientOcclusionPower: other.ambientOcclusionPower,
        ambientOcclusionDetail: other.ambientOcclusionDetail,
        ambientOcclusionHorizonAngle: other.ambientOcclusionHorizonAngle,
        ambientOcclusionDirectLightAffect:
            other.ambientOcclusionDirectLightAffect,
        ambientOcclusionMultiBounce: other.ambientOcclusionMultiBounce,
        ambientOcclusionSampleCount: other.ambientOcclusionSampleCount,
        ambientOcclusionSliceCount: other.ambientOcclusionSliceCount,
        ambientOcclusionStepsPerSlice: other.ambientOcclusionStepsPerSlice,
        ambientOcclusionVisibilityBitmask:
            other.ambientOcclusionVisibilityBitmask,
        ambientOcclusionThickness: other.ambientOcclusionThickness,
        ambientOcclusionThicknessHeuristic:
            other.ambientOcclusionThicknessHeuristic,
        ambientOcclusionBentNormals: other.ambientOcclusionBentNormals,
        ambientOcclusionIndirectLight: other.ambientOcclusionIndirectLight,
        ambientOcclusionHalfResolution: other.ambientOcclusionHalfResolution,
        ambientOcclusionDepthMipChain: other.ambientOcclusionDepthMipChain,
        ambientOcclusionSpecularMode: other.ambientOcclusionSpecularMode,
        screenSpaceReflectionsEnabled: other.screenSpaceReflectionsEnabled,
        screenSpaceReflectionsIntensity: other.screenSpaceReflectionsIntensity,
        screenSpaceReflectionsMaxDistance:
            other.screenSpaceReflectionsMaxDistance,
        screenSpaceReflectionsThickness: other.screenSpaceReflectionsThickness,
        screenSpaceReflectionsRelativeThickness:
            other.screenSpaceReflectionsRelativeThickness,
        screenSpaceReflectionsStride: other.screenSpaceReflectionsStride,
        screenSpaceReflectionsMaxSteps: other.screenSpaceReflectionsMaxSteps,
        screenSpaceReflectionsBlur: other.screenSpaceReflectionsBlur,
        screenSpaceReflectionsDistanceFadeStart:
            other.screenSpaceReflectionsDistanceFadeStart,
        screenSpaceReflectionsResolutionScale:
            other.screenSpaceReflectionsResolutionScale,
        globalIlluminationEnabled: other.globalIlluminationEnabled,
        globalIlluminationVolumeMode: other.globalIlluminationVolumeMode,
        globalIlluminationResolution: other.globalIlluminationResolution
            .clone(),
        globalIlluminationExtents: other.globalIlluminationExtents.clone(),
        globalIlluminationIntensity: other.globalIlluminationIntensity,
        globalIlluminationHysteresis: other.globalIlluminationHysteresis,
        globalIlluminationShadowBias: other.globalIlluminationShadowBias,
        globalIlluminationVisibility: other.globalIlluminationVisibility,
        globalIlluminationVisibilityBias:
            other.globalIlluminationVisibilityBias,
        globalIlluminationProbeUpdateBudget:
            other.globalIlluminationProbeUpdateBudget,
        globalIlluminationInjectionResolution:
            other.globalIlluminationInjectionResolution,
        globalIlluminationFireflyClamp: other.globalIlluminationFireflyClamp,
        globalIlluminationEmissiveBoost: other.globalIlluminationEmissiveBoost,
        globalIlluminationUpdateWhenIdleOnly:
            other.globalIlluminationUpdateWhenIdleOnly,
        globalIlluminationBakeOnly: other.globalIlluminationBakeOnly,
        temporalAntiAliasingEnabled: other.temporalAntiAliasingEnabled,
        temporalAntiAliasingMinimumCurrentWeight:
            other.temporalAntiAliasingMinimumCurrentWeight,
        temporalAntiAliasingVarianceGamma:
            other.temporalAntiAliasingVarianceGamma,
        temporalAntiAliasingSharpness: other.temporalAntiAliasingSharpness,
        temporalAntiAliasingJitterSequenceLength:
            other.temporalAntiAliasingJitterSequenceLength,
        temporalAntiAliasingJitterScale: other.temporalAntiAliasingJitterScale,
        temporalAntiAliasingObjectMotion:
            other.temporalAntiAliasingObjectMotion,
        temporalAntiAliasingSkinnedMotion:
            other.temporalAntiAliasingSkinnedMotion,
        smaaThreshold: other.smaaThreshold,
        smaaMaxSearchSteps: other.smaaMaxSearchSteps,
        smaaMaxDiagonalSearchSteps: other.smaaMaxDiagonalSearchSteps,
        smaaCornerRounding: other.smaaCornerRounding,
        fogEnabled: other.fogEnabled,
        fogMode: other.fogMode,
        fogColor: other.fogColor.clone(),
        fogSkyColorInfluence: other.fogSkyColorInfluence,
        fogDensity: other.fogDensity,
        fogStart: other.fogStart,
        fogEnd: other.fogEnd,
        fogMaxOpacity: other.fogMaxOpacity,
        fogCutoffDistance: other.fogCutoffDistance,
        fogHeight: other.fogHeight,
        fogHeightFalloff: other.fogHeightFalloff,
        fogSunInScatter: other.fogSunInScatter,
        fogSunInScatterExponent: other.fogSunInScatterExponent,
        godRaysEnabled: other.godRaysEnabled,
        godRaysIntensity: other.godRaysIntensity,
        godRaysDensity: other.godRaysDensity,
        godRaysAnisotropy: other.godRaysAnisotropy,
        godRaysStepCount: other.godRaysStepCount,
        godRaysMaxDistance: other.godRaysMaxDistance,
        godRaysJitter: other.godRaysJitter,
        godRaysColor: other.godRaysColor.clone(),
        depthOfFieldEnabled: other.depthOfFieldEnabled,
        depthOfFieldFocusDistance: other.depthOfFieldFocusDistance,
        depthOfFieldFStop: other.depthOfFieldFStop,
        depthOfFieldFocalLength: other.depthOfFieldFocalLength,
        depthOfFieldSensorHeight: other.depthOfFieldSensorHeight,
        depthOfFieldBlurScale: other.depthOfFieldBlurScale,
        depthOfFieldMaxForegroundBlur: other.depthOfFieldMaxForegroundBlur,
        depthOfFieldMaxBackgroundBlur: other.depthOfFieldMaxBackgroundBlur,
        depthOfFieldBladeCount: other.depthOfFieldBladeCount,
        depthOfFieldBladeRotation: other.depthOfFieldBladeRotation,
        depthOfFieldBladeCurvature: other.depthOfFieldBladeCurvature,
        depthOfFieldQuality: other.depthOfFieldQuality,
        autoExposureEnabled: other.autoExposureEnabled,
        autoExposureStrength: other.autoExposureStrength,
        autoExposureCompensation: other.autoExposureCompensation,
        autoExposureMinEv: other.autoExposureMinEv,
        autoExposureMaxEv: other.autoExposureMaxEv,
        autoExposureSpeedUp: other.autoExposureSpeedUp,
        autoExposureSpeedDown: other.autoExposureSpeedDown,
      );

  bool colorGradingEnabled;
  double brightness;
  double contrast;
  double saturation;
  double temperature;
  double tint;
  Vector3 lift;
  Vector3 gamma;
  Vector3 gain;

  /// A `.cube` lookup-table film look, or null for none. Applies
  /// independently of [colorGradingEnabled].
  AssetRef? colorGradingLut;

  /// How strongly [colorGradingLut] applies, `0.0` to `1.0`.
  double colorGradingLutBlend;

  bool bloomEnabled;
  double bloomThreshold;
  double bloomIntensity;
  double bloomScatter;

  /// Screen-space lens flares, generated inside the bloom chain (bloom
  /// must be enabled for them to run).
  bool lensFlareEnabled;
  double lensFlareIntensity;
  int lensFlareGhostCount;
  double lensFlareGhostSpacing;
  double lensFlareHaloRadius;
  double lensFlareHaloIntensity;
  double lensFlareChromaticAberration;
  bool vignetteEnabled;
  double vignetteIntensity;
  double vignetteRadius;
  double vignetteSmoothness;
  bool chromaticAberrationEnabled;
  double chromaticAberrationIntensity;
  bool filmGrainEnabled;
  double filmGrainIntensity;
  bool ambientOcclusionEnabled;
  String ambientOcclusionMethod;
  double ambientOcclusionRadius;
  double ambientOcclusionIntensity;
  double ambientOcclusionBias;
  double ambientOcclusionPower;
  double ambientOcclusionDetail;
  double ambientOcclusionHorizonAngle;
  double ambientOcclusionDirectLightAffect;
  double ambientOcclusionMultiBounce;
  int ambientOcclusionSampleCount;
  int ambientOcclusionSliceCount;
  int ambientOcclusionStepsPerSlice;
  bool ambientOcclusionVisibilityBitmask;
  double ambientOcclusionThickness;
  double ambientOcclusionThicknessHeuristic;
  bool ambientOcclusionBentNormals;
  double ambientOcclusionIndirectLight;
  bool ambientOcclusionHalfResolution;
  bool ambientOcclusionDepthMipChain;
  String ambientOcclusionSpecularMode;
  bool screenSpaceReflectionsEnabled;
  double screenSpaceReflectionsIntensity;
  double screenSpaceReflectionsMaxDistance;
  double screenSpaceReflectionsThickness;
  double screenSpaceReflectionsRelativeThickness;
  double screenSpaceReflectionsStride;
  int screenSpaceReflectionsMaxSteps;
  double screenSpaceReflectionsBlur;
  double screenSpaceReflectionsDistanceFadeStart;
  double screenSpaceReflectionsResolutionScale;
  bool fogEnabled;
  String fogMode;

  /// World-space global illumination. See `GlobalIlluminationSettings`.
  bool globalIlluminationEnabled;
  String globalIlluminationVolumeMode;
  Vector3 globalIlluminationResolution;
  Vector3 globalIlluminationExtents;
  double globalIlluminationIntensity;
  double globalIlluminationHysteresis;
  double globalIlluminationShadowBias;
  double globalIlluminationVisibility;
  double globalIlluminationVisibilityBias;
  int globalIlluminationProbeUpdateBudget;
  String globalIlluminationInjectionResolution;
  double globalIlluminationFireflyClamp;
  double globalIlluminationEmissiveBoost;
  bool globalIlluminationUpdateWhenIdleOnly;
  bool globalIlluminationBakeOnly;

  /// Temporal anti-aliasing. See `TemporalAntiAliasingSettings`.
  bool temporalAntiAliasingEnabled;
  double temporalAntiAliasingMinimumCurrentWeight;
  double temporalAntiAliasingVarianceGamma;
  double temporalAntiAliasingSharpness;
  int temporalAntiAliasingJitterSequenceLength;
  double temporalAntiAliasingJitterScale;
  bool temporalAntiAliasingObjectMotion;
  bool temporalAntiAliasingSkinnedMotion;

  /// SMAA quality (active when the stage's anti-aliasing mode is `smaa`).
  double smaaThreshold;
  int smaaMaxSearchSteps;
  int smaaMaxDiagonalSearchSteps;
  double smaaCornerRounding;

  Vector3 fogColor;
  double fogSkyColorInfluence;
  double fogDensity;
  double fogStart;
  double fogEnd;
  double fogMaxOpacity;
  double fogCutoffDistance;
  double fogHeight;
  double fogHeightFalloff;
  double fogSunInScatter;
  double fogSunInScatterExponent;
  bool godRaysEnabled;
  double godRaysIntensity;
  double godRaysDensity;
  double godRaysAnisotropy;
  int godRaysStepCount;
  double godRaysMaxDistance;
  double godRaysJitter;
  Vector3 godRaysColor;
  bool depthOfFieldEnabled;
  double depthOfFieldFocusDistance;
  double depthOfFieldFStop;
  double depthOfFieldFocalLength;
  double depthOfFieldSensorHeight;
  double depthOfFieldBlurScale;
  double depthOfFieldMaxForegroundBlur;
  double depthOfFieldMaxBackgroundBlur;
  int depthOfFieldBladeCount;
  double depthOfFieldBladeRotation;
  double depthOfFieldBladeCurvature;
  String depthOfFieldQuality;
  bool autoExposureEnabled;
  double autoExposureStrength;
  double autoExposureCompensation;
  double autoExposureMinEv;
  double autoExposureMaxEv;
  double autoExposureSpeedUp;
  double autoExposureSpeedDown;
}

/// A skin: the joint nodes it drives, its inverse-bind matrices (a binary
/// chunk), and the optional skeleton root.
/// {@category Documents}
class SkinSpec {
  /// Creates a skin with the given stable [id].
  SkinSpec(
    this.id, {
    List<LocalId>? joints,
    required this.inverseBindMatrices,
    this.skeleton,
    this.legacyLeftHanded = false,
    this.unknown = const {},
  }) : joints = joints ?? [];

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// This skin's stable id.
  final LocalId id;

  /// The joint node ids, in joint order.
  final List<LocalId> joints;

  /// The binary chunk holding the inverse-bind matrices.
  final LocalId inverseBindMatrices;

  /// The skeleton root joint node, when known.
  final LocalId? skeleton;

  /// Whether this skin was migrated from an older document version (< 6)
  /// that stored inverse-bind matrices in left-handed space (+Z forward).
  final bool legacyLeftHanded;
}

/// The property paths an animation track can drive.
///
/// A path is where the value sits in the target node's document entry, the
/// grammar a prefab override uses too (`visible`, `transform.trs.t`,
/// `components.<type>.<prop>`). So the string a track carries is the one the
/// file shows for the node, the one the editor shows, and the one a command
/// takes. Three kinds of target have no entry of their own on a node and get
/// a path here instead, [weights], [material] and [path].
/// {@category Documents}
abstract final class AnimationTrackProperties {
  /// The target node's local translation (vec3).
  static const String translation = 'transform.trs.t';

  /// The target node's local rotation (quaternion).
  static const String rotation = 'transform.trs.r';

  /// The target node's local scale (vec3).
  static const String scale = 'transform.trs.s';

  /// Why [property] is not a path a track can drive, or null when it is.
  /// Checks the shape only, not that a component or a material has the
  /// property named.
  static String? invalidReason(String property) {
    const node = {translation, rotation, scale, weights, visible};
    if (node.contains(property)) return null;
    final parts = property.split('.');
    if (parts.first == 'components') {
      return parts.length >= 3 && parts.every((p) => p.isNotEmpty)
          ? null
          : 'A component property is "components.<type>.<property>"';
    }
    if (parts.first == 'material') {
      return parts.length >= 2 && parts.every((p) => p.isNotEmpty)
          ? null
          : 'A material property is "material.<key>"';
    }
    if (property.startsWith(pathPrefix)) {
      return property.length > pathPrefix.length
          ? null
          : 'A pointer track is "path.<pointer>"';
    }
    return 'Unknown track property "$property". Use "$translation", '
        '"$rotation", "$scale", "$visible", "$weights", '
        '"components.<type>.<property>" or "material.<key>"';
  }

  /// The target node's morph target weights. Sampled values are the
  /// flattened glTF shape, one weight per target per keyframe; the target
  /// count is the keyframe count divided by the timeline length.
  static const String weights = 'weights';

  /// The target node's visibility (discrete boolean).
  static const String visible = 'visible';

  /// The path for a component property track.
  static String component(String type, String prop) => 'components.$type.$prop';

  /// The prefix of a node-relative pointer track (see [path]).
  // TODO(animation-pointer-paths): an imported pointer names a light or a
  // material in its own words, a second vocabulary beside [component] and
  // [material]. Import those as the native paths and keep this for pointers
  // with no native equivalent.
  static const String pathPrefix = 'path.';

  /// A track driving the node property [pointer] addresses. Pointers are
  /// `/`-separated and resolve against the target node:
  ///
  ///  * `visible` (one value, 0.5 or more shows the node).
  ///  * `light/<property>`, the node's light `color` (3), `intensity`,
  ///    `range`, `innerConeAngle`, or `outerConeAngle`.
  ///  * `primitives/<index>/material/<property>`, a factor of the material on
  ///    that mesh primitive, named and sized as the material's own property
  ///    (`baseColorFactor` (4), `emissiveFactor` (3), `metallicFactor`, ...).
  ///  * `primitives/<index>/material/<texture>/<property>`, that texture's
  ///    UV transform `offset` (2), `scale` (2), or `rotation`.
  ///
  /// Values are in the engine's units, the pointer's component count per
  /// sample. A renderer skips a pointer it doesn't resolve.
  static String path(String pointer) => '$pathPrefix$pointer';

  /// The path for a material property track, driving the materials of the
  /// target node's mesh. Materials are shared resources, so an editor makes
  /// one unique before keying it.
  static String material(String key) => 'material.$key';
}

/// How a sampled track moves between its samples.
/// {@category Documents}
enum AnimationInterpolation {
  /// Holds each sample's value until the next sample.
  step,

  /// Interpolates linearly, or spherically for rotations.
  linear,

  /// Follows a cubic Hermite spline, evaluated as glTF's `CUBICSPLINE`, with
  /// tangents (per second) in the track's `inTangents` and `outTangents`.
  cubicSpline,
}

/// Per-key interpolation for authored (keyframed) curves.
/// {@category Documents}
enum AnimationKeyInterp {
  /// Smooth tangents computed from neighbors, clamped against overshoot.
  autoClamped,

  /// Straight line to the next key.
  linear,

  /// Hold this key's value until the next key.
  constant,

  /// Explicit bezier handles ([ScalarKey.inTangent]/[ScalarKey.outTangent]).
  bezier,
}

/// A frame rate as a ratio of whole numbers, so a rate such as 30000/1001
/// stays exact.
///
/// A clip's rate is its authoring grid, the finest step a key or an event
/// can sit on. It is not a playback rate, since playback samples the curves
/// at whatever rate the display runs.
/// {@category Documents}
class FrameRate {
  /// Creates a rate of [numerator]/[denominator] frames a second.
  const FrameRate(this.numerator, [this.denominator = 1])
    : assert(numerator > 0),
      assert(denominator > 0);

  /// 60 frames a second, the default grid.
  static const FrameRate fps60 = FrameRate(60);

  /// Frames per [denominator] seconds.
  final int numerator;

  /// Seconds per [numerator] frames.
  final int denominator;

  /// The rate as a number of frames a second.
  double get framesPerSecond => numerator / denominator;

  /// The time of [frame] in seconds. A fractional frame is allowed.
  double secondsAt(num frame) => frame * denominator / numerator;

  /// The position of [seconds] in frames, fractional between frames.
  double frameAt(double seconds) => seconds * numerator / denominator;

  /// The whole frame nearest to [seconds].
  int nearestFrame(double seconds) => frameAt(seconds).round();

  /// Whether [seconds] sits on a whole frame, within [tolerance] frames.
  bool isOnGrid(double seconds, {double tolerance = 0.01}) {
    final frame = frameAt(seconds);
    return (frame - frame.roundToDouble()).abs() <= tolerance;
  }

  /// The rates [fitting] tries, the default first.
  static const List<FrameRate> common = [
    fps60,
    FrameRate(24),
    FrameRate(25),
    FrameRate(48),
    FrameRate(50),
    FrameRate(120),
    FrameRate(240),
    FrameRate(24000, 1001),
    FrameRate(30000, 1001),
    FrameRate(60000, 1001),
  ];

  /// The first of [common] whose grid holds every one of [seconds], or null
  /// when none does or there are no times to go by.
  static FrameRate? fitting(
    Iterable<double> seconds, {
    double tolerance = 0.01,
  }) {
    if (seconds.isEmpty) return null;
    for (final rate in common) {
      if (seconds.every((t) => rate.isOnGrid(t, tolerance: tolerance))) {
        return rate;
      }
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is FrameRate &&
      other.numerator == numerator &&
      other.denominator == denominator;

  @override
  int get hashCode => Object.hash(numerator, denominator);

  @override
  String toString() =>
      denominator == 1 ? '$numerator' : '$numerator/$denominator';
}

/// A bezier handle on an authored key, as a (df, dv) offset from the key.
/// In-handles point backward in time (negative df), out-handles forward.
/// {@category Documents}
class KeyTangent {
  /// Creates a tangent handle offset.
  const KeyTangent(this.df, this.dv);

  /// Time offset from the key in frames. A handle shapes the curve and is
  /// not a position on the grid, so it may be fractional.
  final double df;

  /// Value offset from the key.
  final double dv;
}

/// One authored key on a scalar curve lane.
/// {@category Documents}
class ScalarKey {
  /// Creates a scalar key at [frame].
  ScalarKey(
    this.frame,
    this.v, {
    this.interp = AnimationKeyInterp.autoClamped,
    this.inTangent,
    this.outTangent,
    this.unknown = const {},
  });

  /// The key's frame on the clip's grid.
  final int frame;

  /// The key's value.
  final double v;

  /// How the segment leaving this key interpolates.
  final AnimationKeyInterp interp;

  /// The incoming bezier handle, when [interp] of the previous segment needs
  /// one on this side.
  final KeyTangent? inTangent;

  /// The outgoing bezier handle, for [AnimationKeyInterp.bezier].
  final KeyTangent? outTangent;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// A copy with the given fields replaced.
  ScalarKey copyWith({
    int? frame,
    double? v,
    KeyTangent? inTangent,
    KeyTangent? outTangent,
  }) => ScalarKey(
    frame ?? this.frame,
    v ?? this.v,
    interp: interp,
    inTangent: inTangent ?? this.inTangent,
    outTangent: outTangent ?? this.outTangent,
    unknown: unknown,
  );
}

/// One authored key on a rotation lane: a whole quaternion, reached by
/// eased slerp. The ease fields shape the segment's interpolation parameter
/// (0..1), not per-component curves.
/// {@category Documents}
class RotationKey {
  /// Creates a rotation key at [frame].
  RotationKey(
    this.frame,
    this.q, {
    this.interp = AnimationKeyInterp.autoClamped,
    this.inTangent,
    this.outTangent,
    this.unknown = const {},
  });

  /// The key's frame on the clip's grid.
  final int frame;

  /// The key's rotation.
  final Quaternion q;

  /// How the segment's slerp parameter eases.
  final AnimationKeyInterp interp;

  /// Incoming ease handle on the slerp parameter.
  final KeyTangent? inTangent;

  /// Outgoing ease handle on the slerp parameter.
  final KeyTangent? outTangent;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// A copy with the given fields replaced.
  RotationKey copyWith({
    int? frame,
    KeyTangent? inTangent,
    KeyTangent? outTangent,
  }) => RotationKey(
    frame ?? this.frame,
    q,
    interp: interp,
    inTangent: inTangent ?? this.inTangent,
    outTangent: outTangent ?? this.outTangent,
    unknown: unknown,
  );
}

/// One authored key on a discrete lane: a stepped, typed value (booleans,
/// integers, strings, enums, resource references).
/// {@category Documents}
class DiscreteKey {
  /// Creates a discrete key at [frame].
  DiscreteKey(this.frame, this.value, {this.unknown = const {}});

  /// The key's frame on the clip's grid.
  final int frame;

  /// The value that takes effect at [frame].
  final PropertyValue value;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// A copy with the given fields replaced.
  DiscreteKey copyWith({int? frame, PropertyValue? value}) =>
      DiscreteKey(frame ?? this.frame, value ?? this.value, unknown: unknown);
}

/// One curve lane of a keyframed track. Scalar-kinded properties own one
/// lane per component (`x`/`y`/`z`/`w` or `r`/`g`/`b`/`a`, `''` for plain
/// scalars); rotations own a single quaternion lane; discrete kinds own a
/// single stepped lane.
/// {@category Documents}
sealed class AnimationCurveLane {
  const AnimationCurveLane({this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// A scalar curve lane (`x`, `y`, `z`, `w`, `r`, `g`, `b`, `a`, or `''`).
/// {@category Documents}
class ScalarCurveLane extends AnimationCurveLane {
  /// Creates a scalar lane.
  ScalarCurveLane(this.lane, {List<ScalarKey>? keys, super.unknown})
    : keys = keys ?? [];

  /// Which component of the property this lane drives.
  final String lane;

  /// The keys, sorted by time.
  final List<ScalarKey> keys;

  /// This lane holding [keys] instead.
  ScalarCurveLane withKeys(List<ScalarKey> keys) =>
      ScalarCurveLane(lane, keys: keys, unknown: unknown);
}

/// The quaternion lane of a keyframed rotation track.
/// {@category Documents}
class RotationCurveLane extends AnimationCurveLane {
  /// Creates a rotation lane.
  RotationCurveLane({List<RotationKey>? keys, super.unknown})
    : keys = keys ?? [];

  /// The keys, sorted by time.
  final List<RotationKey> keys;

  /// This lane holding [keys] instead.
  RotationCurveLane withKeys(List<RotationKey> keys) =>
      RotationCurveLane(keys: keys, unknown: unknown);
}

/// The stepped lane of a keyframed discrete track.
/// {@category Documents}
class DiscreteCurveLane extends AnimationCurveLane {
  /// Creates a discrete lane.
  DiscreteCurveLane({List<DiscreteKey>? keys, super.unknown})
    : keys = keys ?? [];

  /// The keys, sorted by time.
  final List<DiscreteKey> keys;

  /// This lane holding [keys] instead.
  DiscreteCurveLane withKeys(List<DiscreteKey> keys) =>
      DiscreteCurveLane(keys: keys, unknown: unknown);
}

/// A track's key data, stored either as dense payload-backed samples
/// (imported content) or authored curve lanes.
/// {@category Documents}
sealed class AnimationTrackData {
  const AnimationTrackData({this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// Dense samples in payload chunks: parallel keyframe times and values.
/// {@category Documents}
class SampledTrackData extends AnimationTrackData {
  /// Creates sampled track data.
  SampledTrackData({
    required this.timeline,
    required this.keyframes,
    this.interpolation = AnimationInterpolation.linear,
    this.inTangents,
    this.outTangents,
    this.legacyLeftHanded = false,
    super.unknown,
  });

  /// The binary chunk of keyframe times (seconds).
  final LocalId timeline;

  /// The binary chunk of keyframe values, the property's component count per
  /// sample (tangents never ride here).
  final LocalId keyframes;

  /// How adjacent samples interpolate.
  final AnimationInterpolation interpolation;

  /// The binary chunk of cubic spline in-tangents, one value wide per
  /// sample. Set only for a [AnimationInterpolation.cubicSpline] track; one
  /// missing either chunk plays linear.
  final LocalId? inTangents;

  /// The binary chunk of cubic spline out-tangents, laid out as [inTangents].
  final LocalId? outTangents;

  /// Whether the payloads hold left-handed (+Z forward) values, from a
  /// document older than format 6. Realization reflects them; authored
  /// keyframed data never needs it.
  final bool legacyLeftHanded;
}

/// Authored curve lanes, stored structurally for editing.
/// {@category Documents}
class KeyframedTrackData extends AnimationTrackData {
  /// Creates keyframed track data.
  KeyframedTrackData({List<AnimationCurveLane>? lanes, super.unknown})
    : lanes = lanes ?? [];

  /// The curve lanes.
  final List<AnimationCurveLane> lanes;

  /// This data holding [lanes] instead.
  KeyframedTrackData withLanes(List<AnimationCurveLane> lanes) =>
      KeyframedTrackData(lanes: lanes, unknown: unknown);
}

/// One track of an animation clip: key data driving one property of one
/// target node.
///
/// Binds by stable id ([target]) within the owning document; [targetPath]
/// (a `/`-separated name path from the playing component's bind root) is the
/// rebind fallback that lets a clip drive any hierarchy with matching names.
/// A single-segment path also matches any descendant with that name.
/// {@category Documents}
class AnimationTrackSpec {
  /// Creates a track driving [property].
  AnimationTrackSpec({
    this.target,
    this.targetPath = '',
    required this.property,
    required this.data,
    this.muted = false,
    this.locked = false,
    this.unknown = const {},
  });

  /// The node this track animates (primary, id-based binding), when the
  /// target lives in the same document.
  final LocalId? target;

  /// Name path from the bind root (`''` means the bind root itself).
  final String targetPath;

  /// The property path this track drives (see [AnimationTrackProperties]).
  final String property;

  /// The track's key data.
  final AnimationTrackData data;

  /// Whether the track is skipped during evaluation (authoring flag).
  final bool muted;

  /// Whether the editor refuses key edits on this track (authoring flag).
  final bool locked;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// A copy with the given fields replaced. [clearTarget] drops the id
  /// binding, leaving the name path.
  AnimationTrackSpec copyWith({
    LocalId? target,
    bool clearTarget = false,
    String? targetPath,
    String? property,
    AnimationTrackData? data,
    bool? muted,
    bool? locked,
  }) => AnimationTrackSpec(
    target: clearTarget ? null : (target ?? this.target),
    targetPath: targetPath ?? this.targetPath,
    property: property ?? this.property,
    data: data ?? this.data,
    muted: muted ?? this.muted,
    locked: locked ?? this.locked,
    unknown: unknown,
  );
}

/// A named event marker on a clip's timeline. Runtime players surface these
/// as data events by [name]; nothing is ever invoked by the document.
/// {@category Documents}
class AnimationEventKey {
  /// Creates an event marker at [frame].
  AnimationEventKey(
    this.frame,
    this.name, {
    this.payload,
    this.unknown = const {},
  });

  /// The event's frame on the clip's grid.
  final int frame;

  /// The event name.
  final String name;

  /// An optional payload string.
  final String? payload;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// This event moved to [frame].
  AnimationEventKey withFrame(int frame) =>
      AnimationEventKey(frame, name, payload: payload, unknown: unknown);
}

/// How a clip loops by default. A player may override per playback.
/// {@category Documents}
enum AnimationLoopMode {
  /// Play once and hold the final pose.
  once,

  /// Wrap back to the start.
  loop,

  /// Alternate forward and backward.
  pingPong,
}

/// An animation clip: a reusable resource of keyed [tracks] plus [events].
///
/// A clip is inert data; playback happens only through a player (or state
/// machine) component that references it.
/// {@category Documents}
class AnimationClipResource extends ResourceSpec {
  /// Creates a clip resource.
  AnimationClipResource(
    super.id, {
    this.name = '',
    this.frameRate = FrameRate.fps60,
    this.duration,
    this.loop = AnimationLoopMode.loop,
    List<AnimationTrackSpec>? tracks,
    List<AnimationEventKey>? events,
    super.unknown,
  }) : tracks = tracks ?? [],
       events = events ?? [];

  /// The clip's display name (also its sub-asset address in a library file).
  final String name;

  /// The grid authored keys, events and [duration] are counted on. Sampled
  /// tracks keep their own times in seconds.
  final FrameRate frameRate;

  /// Authored length in frames; null derives the length from the last key.
  final int? duration;

  /// [duration] in seconds, or null when the length is derived.
  double? get durationSeconds =>
      duration == null ? null : frameRate.secondsAt(duration!);

  /// The clip's default loop mode.
  final AnimationLoopMode loop;

  /// The tracks.
  final List<AnimationTrackSpec> tracks;

  /// Named event markers, sorted by time.
  final List<AnimationEventKey> events;

  /// A copy with the given fields replaced. [clearDuration] returns the
  /// length to being derived from the last key.
  AnimationClipResource copyWith({
    LocalId? id,
    String? name,
    FrameRate? frameRate,
    int? duration,
    bool clearDuration = false,
    AnimationLoopMode? loop,
    List<AnimationTrackSpec>? tracks,
    List<AnimationEventKey>? events,
  }) => AnimationClipResource(
    id ?? this.id,
    name: name ?? this.name,
    frameRate: frameRate ?? this.frameRate,
    duration: clearDuration ? null : (duration ?? this.duration),
    loop: loop ?? this.loop,
    tracks: tracks ?? List.of(this.tracks),
    events: events ?? List.of(this.events),
    unknown: unknown,
  );
}

/// A typed input of an animation state machine.
/// {@category Documents}
class MachineParameter {
  /// Creates a parameter.
  MachineParameter(
    this.name,
    this.kind, {
    this.defaultValue,
    this.unknown = const {},
  });

  /// The parameter name.
  final String name;

  /// The type: `bool`, `number`, or `trigger`.
  final String kind;

  /// The starting value ([BoolValue] or [DoubleValue]); triggers start
  /// unfired.
  final PropertyValue? defaultValue;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// One state of an animation state machine: a named clip playback.
/// {@category Documents}
class MachineState {
  /// Creates a state.
  MachineState(
    this.name, {
    this.clip,
    this.speed = 1.0,
    this.parent,
    this.unknown = const {},
  });

  /// The state name.
  final String name;

  /// The state this one sits inside, or null at the top level.
  ///
  /// Reserved for nested states. It is stored, validated and kept through
  /// edits, and the runtime does not act on it yet.
  final String? parent;

  /// The clip resource this state plays (null for an empty state).
  final LocalId? clip;

  /// Playback speed multiplier within this state.
  final double speed;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// One condition of a transition: a comparison against a parameter. Every
/// condition on a transition must hold (parallel transitions are the OR).
/// A condition naming a trigger parameter holds when the trigger fired
/// this tick (the op and value are ignored).
/// {@category Documents}
class MachineCondition {
  /// Creates a condition.
  MachineCondition(this.param, this.op, this.value, {this.unknown = const {}});

  /// The parameter name.
  final String param;

  /// The comparison: `eq`, `ne`, `gt`, `lt`, `ge`, or `le`.
  final String op;

  /// The right-hand value ([BoolValue] or [DoubleValue]).
  final PropertyValue value;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// One transition of an animation state machine.
/// {@category Documents}
class MachineTransition {
  /// Creates a transition.
  MachineTransition({
    required this.from,
    required this.to,
    List<MachineCondition>? conditions,
    this.duration = 0.25,
    this.switchMode = 'immediate',
    this.exitTime,
    this.priority = 0,
    this.unknown = const {},
  }) : conditions = conditions ?? [];

  /// The source state name, or `*` for an any-state transition.
  final String from;

  /// The destination state name.
  final String to;

  /// The ANDed conditions (empty means always satisfiable).
  final List<MachineCondition> conditions;

  /// Crossfade length in seconds.
  final double duration;

  /// When the destination starts relative to the source: `immediate`
  /// (from its beginning), `sync` (phase-matched to the source), or
  /// `atEnd` (the transition waits for the source clip to finish).
  final String switchMode;

  /// When set, the earliest normalized source time (0..1) a satisfied
  /// transition may fire at; null (the default) fires immediately.
  final double? exitTime;

  /// Evaluation order among a state's transitions (lower first).
  final int priority;

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// An animation state machine: typed parameters, clip states, and
/// declarative transitions. Text-first data, evaluated by a state machine
/// component; the graph view is a projection.
/// {@category Documents}
class AnimationStateMachineResource extends ResourceSpec {
  /// The version of the machine data this build reads and writes. A file
  /// records it, so a machine saved by a later engine is refused instead of
  /// being misread.
  static const int dataVersion = 1;

  /// Creates a state machine resource.
  AnimationStateMachineResource(
    super.id, {
    this.name = '',
    List<MachineParameter>? parameters,
    List<MachineState>? states,
    List<MachineTransition>? transitions,
    this.defaultState = '',
    super.unknown,
  }) : parameters = parameters ?? [],
       states = states ?? [],
       transitions = transitions ?? [];

  /// The machine's display name.
  final String name;

  /// The typed inputs.
  final List<MachineParameter> parameters;

  /// The states.
  final List<MachineState> states;

  /// The transitions.
  final List<MachineTransition> transitions;

  /// The state entered on start (the first state when empty).
  final String defaultState;
}

/// A bone-name map for rebinding animation clips across differently named
/// rigs: source names (the names a clip's tracks target) to target names
/// (the names in the hierarchy being driven). Referenced by a player
/// component and applied to every clip it plays, so a rig is remapped once,
/// not per track per clip.
/// {@category Documents}
class BoneMapResource extends ResourceSpec {
  /// Creates a bone map resource.
  BoneMapResource(
    super.id, {
    this.name = '',
    Map<String, String>? entries,
    super.unknown,
  }) : entries = entries ?? {};

  /// The map's display name.
  final String name;

  /// Source name to target name.
  final Map<String, String> entries;

  /// A copy under [id], with [entries] replaced when given.
  BoneMapResource copyWith({LocalId? id, Map<String, String>? entries}) =>
      BoneMapResource(
        id ?? this.id,
        name: name,
        entries: entries ?? Map.of(this.entries),
        unknown: unknown,
      );
}

/// Deep-copies [machine] with every [LocalId] it holds (its own id and its
/// states' clip references) passed through [remap]. Used by prefab
/// composition and cross-document grafts.
/// {@category Documents}
AnimationStateMachineResource remapStateMachine(
  AnimationStateMachineResource machine,
  LocalId Function(LocalId) remap,
) => AnimationStateMachineResource(
  remap(machine.id),
  name: machine.name,
  parameters: List.of(machine.parameters),
  states: [
    for (final state in machine.states)
      MachineState(
        state.name,
        clip: state.clip == null ? null : remap(state.clip!),
        speed: state.speed,
        parent: state.parent,
        unknown: state.unknown,
      ),
  ],
  transitions: List.of(machine.transitions),
  defaultState: machine.defaultState,
  unknown: machine.unknown,
);

/// Deep-copies [clip] with every [LocalId] it holds (its own id, track
/// targets, payload chunks, and refs inside discrete keys) passed through
/// [remap]. Used by prefab composition and cross-document grafts.
/// {@category Documents}
AnimationClipResource remapAnimationClip(
  AnimationClipResource clip,
  LocalId Function(LocalId) remap,
) {
  PropertyValue remapValue(PropertyValue v) => switch (v) {
    ResourceRefValue(:final id) => ResourceRefValue(remap(id)),
    NodeRefValue(:final id) => NodeRefValue(remap(id)),
    ListValue(:final values) => ListValue([
      for (final e in values) remapValue(e),
    ]),
    MapValue(:final values) => MapValue({
      for (final e in values.entries) e.key: remapValue(e.value),
    }),
    _ => v,
  };

  return AnimationClipResource(
    remap(clip.id),
    name: clip.name,
    frameRate: clip.frameRate,
    duration: clip.duration,
    loop: clip.loop,
    unknown: clip.unknown,
    events: List.of(clip.events),
    tracks: [
      for (final t in clip.tracks)
        AnimationTrackSpec(
          target: t.target == null ? null : remap(t.target!),
          targetPath: t.targetPath,
          property: t.property,
          muted: t.muted,
          locked: t.locked,
          unknown: t.unknown,
          data: switch (t.data) {
            SampledTrackData(
              :final timeline,
              :final keyframes,
              :final interpolation,
              :final inTangents,
              :final outTangents,
              :final legacyLeftHanded,
            ) =>
              SampledTrackData(
                timeline: remap(timeline),
                keyframes: remap(keyframes),
                interpolation: interpolation,
                inTangents: inTangents == null ? null : remap(inTangents),
                outTangents: outTangents == null ? null : remap(outTangents),
                legacyLeftHanded: legacyLeftHanded,
                unknown: t.data.unknown,
              ),
            final KeyframedTrackData data => data.withLanes([
              for (final lane in data.lanes)
                switch (lane) {
                  ScalarCurveLane() => lane.withKeys(List.of(lane.keys)),
                  RotationCurveLane() => lane.withKeys(List.of(lane.keys)),
                  DiscreteCurveLane() => lane.withKeys([
                    for (final k in lane.keys)
                      k.copyWith(value: remapValue(k.value)),
                  ]),
                },
            ]),
          },
        ),
    ],
  );
}

/// How a binary payload chunk's bytes are interpreted.
/// {@category Documents}
enum PayloadEncoding {
  /// An interleaved vertex buffer (see [PayloadSpec.layout]).
  vertexBuffer,

  /// An index buffer.
  indexBuffer,

  /// An encoded or raw image (see [PayloadSpec.format]).
  image,

  /// A packed array of 4x4 matrices.
  matrices,

  /// A packed array of 32-bit floats.
  floats,

  /// Opaque bytes.
  bytes,
}

/// A binary chunk in the document's payload manifest: a descriptor plus, when
/// the document's payloads are loaded, the chunk [bytes].
///
/// The descriptor is what the text form carries; the bytes live in the
/// package and are attached when the document's payloads are loaded.
/// {@category Documents}
class PayloadSpec {
  /// Creates a payload descriptor with the given stable [id].
  PayloadSpec(
    this.id, {
    required this.encoding,
    this.layout,
    this.format,
    this.width,
    this.height,
    this.length,
    this.bytes,
    this.unknown = const {},
  });

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// This payload's stable id.
  final LocalId id;

  /// How the bytes are interpreted.
  final PayloadEncoding encoding;

  /// For [PayloadEncoding.vertexBuffer], the vertex layout; otherwise null.
  final String? layout;

  /// For [PayloadEncoding.image], the pixel format (`rgba8`, ...); otherwise
  /// null.
  final String? format;

  /// For image payloads, the pixel width.
  final int? width;

  /// For image payloads, the pixel height.
  final int? height;

  /// The chunk's byte length, when known.
  final int? length;

  /// The chunk bytes, when the document's payloads are loaded; otherwise
  /// null (a manifest-only document).
  Uint8List? bytes;
}

/// The image-based-lighting environment for a scene.
/// {@category Documents}
sealed class EnvironmentSpec {
  const EnvironmentSpec({this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// The built-in procedural studio environment.
/// {@category Documents}
class StudioEnvironment extends EnvironmentSpec {
  /// The studio environment.
  const StudioEnvironment({super.unknown});
}

/// An environment built from an external image [asset].
/// {@category Documents}
class AssetEnvironment extends EnvironmentSpec {
  /// An environment sourced from [asset].
  const AssetEnvironment(this.asset, {super.unknown});

  /// The environment image asset.
  final AssetRef asset;
}

/// An empty (black) environment.
/// {@category Documents}
class EmptyEnvironment extends EnvironmentSpec {
  /// The empty environment.
  const EmptyEnvironment({super.unknown});
}

/// A reflection-free environment with uniform diffuse ambient radiance.
/// {@category Documents}
class ConstantEnvironment extends EnvironmentSpec {
  /// Creates a uniform diffuse environment with linear RGB [color].
  ConstantEnvironment(Vector3 color, {super.unknown}) : color = color.clone();

  /// Linear RGB radiance received by a white Lambertian surface.
  final Vector3 color;
}

/// An environment built from an embedded image [payload] chunk (a Radiance
/// HDR, OpenEXR, or LDR equirect), the self-contained form a build produces by
/// inlining an [AssetEnvironment]'s external image. The realizer detects the
/// decoder from the payload bytes; the payload's `format` tag (the source file
/// extension) is informational. Not part of the public surface; produced by
/// the build hook and consumed by the realizer.
/// {@category Documents}
class PayloadEnvironment extends EnvironmentSpec {
  /// An environment sourced from the embedded image [payload].
  const PayloadEnvironment(this.payload, {super.unknown});

  /// The embedded image chunk holding the equirect environment.
  final LocalId payload;
}

/// What a stage sky looks like, serialized.
///
/// Realized to a runtime `SkySource` by the stage realizer: the environment
/// sky and the built-in gradient/physical skies realize from their fields;
/// an fmat sky loads its `.fmat` by source path.
/// {@category Documents}
sealed class SkySourceSpec {
  /// Const base.
  const SkySourceSpec({this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;
}

/// Shows the scene's image-based-lighting environment, optionally blurred.
/// {@category Documents}
class EnvironmentSkySpec extends SkySourceSpec {
  /// Creates the spec.
  EnvironmentSkySpec({this.blurriness = 0.0, super.unknown});

  /// How blurred the background is, from `0.0` (sharp) to `1.0`.
  double blurriness;
}

/// A sky `.fmat` loaded by source path, with optional parameter overrides
/// applied to the loaded sky's parameters by name.
/// {@category Documents}
class FmatSkySpec extends SkySourceSpec {
  /// Creates the spec.
  FmatSkySpec(
    this.asset, {
    Map<String, PropertyValue>? properties,
    super.unknown,
  }) : properties = properties ?? {};

  /// The `.fmat` source path (relative to the owning package's root).
  final AssetRef asset;

  /// Parameter overrides, keyed by parameter name.
  final Map<String, PropertyValue> properties;
}

/// The built-in stylized gradient sky.
/// {@category Documents}
class GradientSkySpec extends SkySourceSpec {
  /// Creates the spec with the runtime defaults.
  GradientSkySpec({
    Vector3? zenithColor,
    Vector3? horizonColor,
    Vector3? groundColor,
    Vector3? sunDirection,
    Vector3? sunColor,
    this.sunSharpness = 400.0,
    super.unknown,
  }) : zenithColor = zenithColor ?? Vector3(0.05, 0.18, 0.55),
       horizonColor = horizonColor ?? Vector3(0.45, 0.62, 0.90),
       groundColor = groundColor ?? Vector3(0.16, 0.14, 0.12),
       sunDirection = sunDirection ?? Vector3(0.4, 0.5, 0.6),
       sunColor = sunColor ?? Vector3(3.0, 2.7, 2.2);

  /// The sky color straight up.
  Vector3 zenithColor;

  /// The sky color at the horizon.
  Vector3 horizonColor;

  /// The color below the horizon.
  Vector3 groundColor;

  /// Direction toward the sun.
  Vector3 sunDirection;

  /// The sun disk color, linear HDR.
  Vector3 sunColor;

  /// Sharpness exponent of the sun disk.
  double sunSharpness;
}

/// The built-in physically based daylight sky.
/// {@category Documents}
class PhysicalSkySpec extends SkySourceSpec {
  /// Creates the spec with the runtime defaults.
  PhysicalSkySpec({
    Vector3? sunDirection,
    this.sunAngularRadius = 0.0175,
    this.rayleighCoefficient = 2.0,
    Vector3? rayleighColor,
    this.mieCoefficient = 0.005,
    this.mieEccentricity = 0.8,
    Vector3? mieColor,
    this.turbidity = 10.0,
    Vector3? groundColor,
    this.energy = 1.0,
    super.unknown,
  }) : sunDirection = sunDirection ?? Vector3(0.4, 0.5, 0.6),
       rayleighColor = rayleighColor ?? Vector3(0.26, 0.41, 0.58),
       mieColor = mieColor ?? Vector3(0.69, 0.73, 0.81),
       groundColor = groundColor ?? Vector3(0.12, 0.12, 0.13);

  /// Direction toward the sun.
  Vector3 sunDirection;

  /// Angular radius of the sun disk, in radians.
  double sunAngularRadius;

  /// Strength of molecular (Rayleigh) scattering.
  double rayleighCoefficient;

  /// Wavelength tint of the Rayleigh term.
  Vector3 rayleighColor;

  /// Strength of aerosol (Mie) scattering.
  double mieCoefficient;

  /// Forward-scattering eccentricity of the Mie term.
  double mieEccentricity;

  /// Wavelength tint of the Mie term.
  Vector3 mieColor;

  /// Aerosol density.
  double turbidity;

  /// The color below the horizon.
  Vector3 groundColor;

  /// Overall output multiplier.
  double energy;
}

/// The stage skybox: the visible background drawn behind all geometry.
/// {@category Documents}
class SkyboxSpec {
  /// Creates the spec.
  SkyboxSpec(this.source, {this.intensity = 1.0, this.unknown = const {}});

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// What the sky looks like.
  SkySourceSpec source;

  /// Scales the sampled radiance for an environment sky source.
  double intensity;
}

/// A sky-driven analytic sun and its cascaded-shadow configuration.
/// {@category Documents}
class SunLightSpec {
  /// Creates the spec with the runtime defaults.
  SunLightSpec({
    this.castsShadow = true,
    this.intensityScale = 1.0,
    this.priority = 0,
    this.cacheStaticShadows = true,
    this.shadowSoftness = 0.08,
    this.shadowMaxDistance = 150.0,
    this.shadowCascadeCount = 4,
    this.shadowMapResolution = 1024,
    this.shadowDepthBias = 0.02,
    this.shadowNormalBias = 0.02,
    this.shadowFadeRange = 2.0,
    this.shadowCascadeSplitLambda = 0.6,
    this.shadowAmbientStrength = 0.0,
    this.shadowFilter = 'rotatedPoisson',
    this.contactShadows = false,
    this.contactShadowDistance = 0.3,
    this.angularRadius = 0.005,
    this.shadowCasterFaces = 'front',
    this.unknown = const {},
  });

  /// Creates an independent copy of [other].
  SunLightSpec.copy(SunLightSpec other)
    : this(
        castsShadow: other.castsShadow,
        intensityScale: other.intensityScale,
        priority: other.priority,
        cacheStaticShadows: other.cacheStaticShadows,
        shadowSoftness: other.shadowSoftness,
        shadowMaxDistance: other.shadowMaxDistance,
        shadowCascadeCount: other.shadowCascadeCount,
        shadowMapResolution: other.shadowMapResolution,
        shadowDepthBias: other.shadowDepthBias,
        shadowNormalBias: other.shadowNormalBias,
        shadowFadeRange: other.shadowFadeRange,
        shadowCascadeSplitLambda: other.shadowCascadeSplitLambda,
        shadowAmbientStrength: other.shadowAmbientStrength,
        shadowFilter: other.shadowFilter,
        contactShadows: other.contactShadows,
        contactShadowDistance: other.contactShadowDistance,
        angularRadius: other.angularRadius,
        shadowCasterFaces: other.shadowCasterFaces,
      );

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// Whether the sun casts cascaded shadows.
  bool castsShadow;

  /// Multiplier applied to the sky-derived sun intensity.
  double intensityScale;

  /// Priority for primary directional-light features.
  int priority;

  /// Whether static shadow casters are cached between frames.
  bool cacheStaticShadows;

  /// World-space shadow penumbra radius.
  double shadowSoftness;

  /// Maximum camera distance covered by cascaded shadows.
  double shadowMaxDistance;

  /// Number of shadow cascades.
  int shadowCascadeCount;

  /// Resolution of each cascade tile.
  int shadowMapResolution;

  /// Receiver depth bias in world units.
  double shadowDepthBias;

  /// Receiver normal bias in world units.
  double shadowNormalBias;

  /// Distance over which far shadows fade out.
  double shadowFadeRange;

  /// Blend between uniform and logarithmic cascade splits.
  double shadowCascadeSplitLambda;

  /// How strongly shadows darken image-based ambient lighting.
  double shadowAmbientStrength;

  /// Shadow sampling filter name.
  String shadowFilter;
  bool contactShadows;
  double contactShadowDistance;
  double angularRadius;

  /// Caster faces rendered into the shadow map.
  String shadowCasterFaces;
}

/// Sky-driven lighting: bakes a shader sky into the scene's image-based
/// lighting on a refresh policy.
/// {@category Documents}
class SkyEnvironmentSpec {
  /// Creates the spec with the runtime defaults.
  SkyEnvironmentSpec(
    this.source, {
    this.refresh = 'manual',
    this.intervalSeconds = 1.0,
    this.faceResolution = 128,
    this.equirectWidth = 512,
    this.sunLight,
    this.unknown = const {},
  });

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The sky baked into the lighting. Must be a shader sky
  /// ([FmatSkySpec], [GradientSkySpec], or [PhysicalSkySpec]); an
  /// [EnvironmentSkySpec] cannot light itself and is skipped with a warning
  /// at realization.
  SkySourceSpec source;

  /// The refresh policy name (mapped to the runtime enum at realization):
  /// `manual`, `interval`, or `everyFrame`.
  String refresh;

  /// Minimum time between bakes for the `interval` policy, in seconds.
  double intervalSeconds;

  /// Cube-face capture resolution for the bake.
  int faceResolution;

  /// Width of the assembled equirect the prefilter and SH projection read.
  int equirectWidth;

  /// The sky-driven analytic sun, or null for image-based sky lighting only.
  /// Applies only when [source] is a sky with a sun.
  SunLightSpec? sunLight;
}

/// The editor viewport camera pose a document carries for the editor's
/// benefit. The runtime ignores it.
/// {@category Documents}
class EditorCameraSpec {
  /// Creates a pose record.
  EditorCameraSpec({
    required this.azimuth,
    required this.elevation,
    required this.radius,
    required this.target,
    this.orthographic = false,
    this.unknown = const {},
  });

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// Orbit azimuth in radians.
  final double azimuth;

  /// Orbit elevation in radians.
  final double elevation;

  /// Orbit distance from [target].
  final double radius;

  /// The orbit target in world space.
  final Vector3 target;

  /// Whether the viewport was orthographic.
  final bool orthographic;
}

/// Editor-only document state (viewport camera, selection), written by the
/// editor on save and restored on open. The runtime ignores it.
/// {@category Documents}
class EditorStateSpec {
  /// Creates an editor-state record.
  EditorStateSpec({
    this.camera,
    List<LocalId>? selection,
    this.unknown = const {},
  }) : selection = selection ?? [];

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The primary viewport's camera pose, or null when none was attached.
  EditorCameraSpec? camera;

  /// The selected node ids, primary last (matching `Selection.set` order).
  final List<LocalId> selection;
}

/// One serialized view of the scene: a camera node bound to a target and
/// the view's render settings (the runtime `RenderView`).
/// {@category Documents}
class RenderViewSpec {
  /// Creates a render-view spec.
  RenderViewSpec({
    required this.cameraNode,
    this.target,
    this.layerMask = 0xFFFFFFFF,
    this.order = 0,
    this.antiAliasingMode,
    this.renderScale,
    this.filterQuality,
    this.unknown = const {},
  });

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The node whose `CameraComponent` provides this view's camera.
  final LocalId cameraNode;

  /// The render-texture resource this view draws into, or null for the
  /// screen.
  final LocalId? target;

  /// A bitmask selecting which node layers this view renders.
  final int layerMask;

  /// Compositing order among views sharing a target (lower first).
  final int order;

  /// The anti-aliasing mode name (`none`, `msaa`, `fxaa`, `auto`), or
  /// null to inherit the stage's.
  final String? antiAliasingMode;

  /// Resolution scale relative to the display's native, or null to
  /// inherit the stage's.
  final double? renderScale;

  /// The composite filter-quality name (`none`, `low`, `medium`, `high`),
  /// or null to inherit the stage's.
  final String? filterQuality;
}

/// Scene-wide, non-spatial render settings.
///
/// Every document uses the native right-handed coordinate system with +Y up,
/// -Z forward, and meters as world units. Lights and cameras are per-node
/// components.
/// {@category Documents}
class StageMetadata {
  /// Creates stage metadata with the documented defaults.
  StageMetadata({
    this.environmentRef,
    this.antiAliasingMode = 'auto',
    this.renderScale = 1.0,
    this.filterQuality = 'medium',
    this.unknown = const {},
  });

  /// Keys this build of the engine does not recognize, kept verbatim so a
  /// document written by a newer engine or an extension survives a load and
  /// save unchanged.
  final Map<String, Object?> unknown;

  /// The anti-aliasing mode name (`none`, `msaa`, `fxaa`, `auto`), the
  /// scene-wide default views inherit.
  String antiAliasingMode;

  /// Resolution scale relative to the display's native, the scene-wide
  /// default views inherit.
  double renderScale;

  /// The composite filter-quality name (`none`, `low`, `medium`, `high`),
  /// the scene-wide default views inherit.
  String filterQuality;

  /// The global environment resource the stage's look comes from (the
  /// image-based-lighting environment, intensity, exposure, tone mapping,
  /// reflection size, skybox, and sky lighting). The realizer defaults to a
  /// studio look when this is null or does not resolve.
  LocalId? environmentRef;
}

/// A point on a sequence's timeline, a frame on the sequence's grid.
///
/// A time may be anchored, written as an offset from something else in the
/// sequence, so moving that thing moves this with it. [frame] is always the
/// resolved frame. `resolveSequenceTimes` recomputes it after an edit, and
/// what plays a sequence reads [frame] and never the anchor.
/// {@category Documents}
class SequenceTime {
  /// A time at [frame], anchored when [anchor] is given.
  const SequenceTime(this.frame, {this.anchor, this.offset = 0});

  /// The resolved frame.
  final int frame;

  /// What this time follows, or null for a plain frame. One of
  /// `marker:<name>`, `block:<id>.start`, `block:<id>.end`,
  /// `cue:<id>.start`, `cue:<id>.end`, `word:<cue id>.<index>.start` and
  /// `word:<cue id>.<index>.end`.
  final String? anchor;

  /// Frames after [anchor], negative for before. Unused without an anchor.
  final int offset;

  /// Whether this time follows an anchor.
  bool get isAnchored => anchor != null;

  /// This time resolved to [frame].
  SequenceTime withFrame(int frame) =>
      SequenceTime(frame, anchor: anchor, offset: offset);

  @override
  bool operator ==(Object other) =>
      other is SequenceTime &&
      other.frame == frame &&
      other.anchor == anchor &&
      other.offset == offset;

  @override
  int get hashCode => Object.hash(frame, anchor, offset);

  @override
  String toString() => anchor == null
      ? 'SequenceTime($frame)'
      : 'SequenceTime($frame, $anchor${offset < 0 ? '' : '+'}$offset)';
}

/// An actor in a sequence. Tracks name a role, never a node, and the role
/// is bound to a node when the sequence plays.
///
/// TODO(sequence-spawn): a role that instantiates a prefab for as long as
/// the sequence plays. Until then a `spawn` key survives in [unknown].
/// {@category Documents}
class SequenceRole {
  /// Declares a role.
  SequenceRole(
    this.name, {
    this.kind = SequenceRoleKinds.node,
    this.node,
    this.unknown = const {},
  });

  /// The role's name, unique in its sequence.
  final String name;

  /// What the role stands for, one of [SequenceRoleKinds]. Advisory, it
  /// guides validation and what an editor offers.
  final String kind;

  /// The node the role is bound to unless whoever plays the sequence binds
  /// another, or null when the role must be bound at play time.
  final LocalId? node;

  /// Keys this build does not recognize, kept verbatim.
  final Map<String, Object?> unknown;

  /// A copy with the given fields replaced.
  SequenceRole copyWith({
    String? name,
    LocalId? node,
    bool clearNode = false,
  }) => SequenceRole(
    name ?? this.name,
    kind: kind,
    node: clearNode ? null : (node ?? this.node),
    unknown: unknown,
  );
}

/// The kinds of [SequenceRole].
/// {@category Documents}
abstract final class SequenceRoleKinds {
  /// Any node.
  static const String node = 'node';

  /// A node with a camera.
  static const String camera = 'camera';

  /// A node that emits sound.
  static const String audio = 'audio';

  /// Every kind.
  static const List<String> all = [node, camera, audio];
}

/// The kinds of [SequenceBlockTrack], which say what its blocks place.
/// {@category Documents}
abstract final class SequenceBlockKinds {
  /// An animation clip played on the role's node.
  static const String clip = 'clip';

  /// Another sequence, nested.
  static const String sequence = 'sequence';

  /// The role's camera, made the view for the block's span.
  static const String camera = 'camera';

  /// A component on the role's node that is evaluated at the block's local
  /// time.
  static const String component = 'component';

  /// A sound file.
  static const String audio = 'audio';

  /// A video file.
  static const String footage = 'footage';

  /// Every kind.
  static const List<String> all = [
    clip,
    sequence,
    camera,
    component,
    audio,
    footage,
  ];
}

/// How a block's source repeats when the block outlasts it.
/// {@category Documents}
enum SequenceBlockLoop {
  /// Plays once. Past the source's end the block contributes nothing.
  once,

  /// Starts over.
  loop,

  /// Plays forward, then backward.
  pingPong,

  /// Plays once and keeps the last pose.
  hold,
}

/// A span of a [SequenceBlockTrack]: a source placed on the timeline with
/// its own local time.
///
/// [start] and [duration] say where the block sits in the sequence.
/// [sourceOffset], [timeScale] and [remap] say which part of the source it
/// shows, so a block is trimmed, slipped and retimed without touching its
/// source. Two blocks that overlap on a track both contribute, and their
/// weights are the crossfade.
/// {@category Documents}
class SequenceBlock {
  /// Places a block.
  SequenceBlock({
    required this.id,
    required this.start,
    required this.duration,
    this.sourceOffset = 0,
    this.timeScale = 1,
    this.remap,
    this.loop = SequenceBlockLoop.once,
    this.weight = 1,
    this.weightCurve,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.resource,
    this.asset,
    this.component,
    this.unknown = const {},
  });

  /// The block's name within its sequence, unique there. Anchors and the
  /// commands that edit a block address it by this.
  final String id;

  /// Where the block begins.
  final SequenceTime start;

  /// How long the block lasts, in frames.
  final int duration;

  /// The frame after the block's last.
  int get end => start.frame + duration;

  /// How far into the source the block begins, in frames of the sequence.
  final int sourceOffset;

  /// How fast the source plays, 1 for its own speed.
  final double timeScale;

  /// Source time in seconds against the block's local frame, replacing
  /// [sourceOffset] and [timeScale] when set.
  final List<ScalarKey>? remap;

  /// What happens past the source's end.
  final SequenceBlockLoop loop;

  /// How much the block contributes, from 0 to 1.
  final double weight;

  /// The weight against the block's local frame, replacing [weight] when
  /// set.
  final List<ScalarKey>? weightCurve;

  /// Frames over which the weight rises from zero at the block's start.
  final int fadeIn;

  /// Frames over which the weight falls to zero at the block's end.
  final int fadeOut;

  /// The clip or the nested sequence a `clip` or `sequence` block places.
  final LocalId? resource;

  /// The file an `audio` or `footage` block places, as an asset path.
  final String? asset;

  /// The type of the component a `component` block evaluates.
  final String? component;

  /// Keys this build does not recognize, kept verbatim.
  final Map<String, Object?> unknown;

  /// A copy with the given fields replaced.
  SequenceBlock copyWith({
    String? id,
    SequenceTime? start,
    int? duration,
    int? sourceOffset,
    double? timeScale,
    List<ScalarKey>? remap,
    bool clearRemap = false,
    SequenceBlockLoop? loop,
    double? weight,
    List<ScalarKey>? weightCurve,
    bool clearWeightCurve = false,
    int? fadeIn,
    int? fadeOut,
    LocalId? resource,
    String? asset,
    String? component,
  }) => SequenceBlock(
    id: id ?? this.id,
    start: start ?? this.start,
    duration: duration ?? this.duration,
    sourceOffset: sourceOffset ?? this.sourceOffset,
    timeScale: timeScale ?? this.timeScale,
    remap: clearRemap ? null : (remap ?? this.remap),
    loop: loop ?? this.loop,
    weight: weight ?? this.weight,
    weightCurve: clearWeightCurve ? null : (weightCurve ?? this.weightCurve),
    fadeIn: fadeIn ?? this.fadeIn,
    fadeOut: fadeOut ?? this.fadeOut,
    resource: resource ?? this.resource,
    asset: asset ?? this.asset,
    component: component ?? this.component,
    unknown: unknown,
  );
}

/// One row of a sequence.
/// {@category Documents}
sealed class SequenceTrack {
  SequenceTrack({
    required this.role,
    this.name = '',
    this.group = '',
    this.muted = false,
    this.unknown = const {},
  });

  /// The role the track drives.
  final String role;

  /// A label for the row, empty for none.
  final String name;

  /// The group the row is filed under, empty for none.
  final String group;

  /// Whether the track is left out when the sequence plays.
  final bool muted;

  /// Keys this build does not recognize, kept verbatim.
  final Map<String, Object?> unknown;
}

/// A track of keys, the same curves a clip holds, on a node under the
/// track's role.
///
/// [spec]'s target is read against the role's node, so an empty target path
/// is that node itself.
/// {@category Documents}
class SequenceCurveTrack extends SequenceTrack {
  /// A curve track for [role].
  SequenceCurveTrack({
    required super.role,
    required this.spec,
    super.name,
    super.group,
    super.muted,
    super.unknown,
  });

  /// The property and its keys.
  final AnimationTrackSpec spec;

  /// A copy with the given fields replaced.
  SequenceCurveTrack copyWith({
    String? role,
    AnimationTrackSpec? spec,
    String? name,
    String? group,
    bool? muted,
  }) => SequenceCurveTrack(
    role: role ?? this.role,
    spec: spec ?? this.spec,
    name: name ?? this.name,
    group: group ?? this.group,
    muted: muted ?? this.muted,
    unknown: unknown,
  );
}

/// A track of [SequenceBlock]s, all of one [kind].
/// {@category Documents}
class SequenceBlockTrack extends SequenceTrack {
  /// A block track for [role].
  SequenceBlockTrack({
    required super.role,
    required this.kind,
    List<SequenceBlock>? blocks,
    super.name,
    super.group,
    super.muted,
    super.unknown,
  }) : blocks = blocks ?? [];

  /// What the blocks place, one of [SequenceBlockKinds].
  final String kind;

  /// The blocks, in order of start. They may overlap.
  final List<SequenceBlock> blocks;

  /// A copy with the given fields replaced.
  SequenceBlockTrack copyWith({
    String? role,
    List<SequenceBlock>? blocks,
    String? name,
    String? group,
    bool? muted,
  }) => SequenceBlockTrack(
    role: role ?? this.role,
    kind: kind,
    blocks: blocks ?? List.of(this.blocks),
    name: name ?? this.name,
    group: group ?? this.group,
    muted: muted ?? this.muted,
    unknown: unknown,
  );
}

/// What a [SequenceMarker] does when the playhead reaches it.
/// {@category Documents}
enum SequenceMarkerKind {
  /// Tells listeners. Changes nothing by itself.
  event,

  /// Stops the playhead until the sequence is resumed.
  hold,

  /// Moves the playhead to another marker when its conditions hold.
  branch,
}

/// Whether an event marker fires when the playhead jumps over it, as a seek
/// or a skip to the end does.
/// {@category Documents}
enum SequenceSkipPolicy {
  /// Every event jumped over fires, in order.
  fireAll,

  /// Only the last event of this name jumped over fires.
  fireLast,

  /// An event jumped over does not fire.
  none,
}

/// A named point on a sequence's timeline.
///
/// Anything that leaves the scene in a different state belongs on a track,
/// so a sequence can be sought to any frame. A marker only notifies, holds
/// or branches.
/// {@category Documents}
class SequenceMarker {
  /// Places a marker.
  SequenceMarker(
    this.name,
    this.time, {
    this.kind = SequenceMarkerKind.event,
    this.payload,
    this.target,
    List<MachineCondition>? conditions,
    this.skip = SequenceSkipPolicy.fireAll,
    this.unknown = const {},
  }) : conditions = conditions ?? [];

  /// The marker's name, unique in its sequence.
  final String name;

  /// Where the marker sits.
  final SequenceTime time;

  /// What it does.
  final SequenceMarkerKind kind;

  /// Text handed to listeners with an event.
  final String? payload;

  /// The marker a branch moves the playhead to.
  final String? target;

  /// What must hold for a branch to be taken, against the sequence's
  /// parameters. Empty always branches.
  final List<MachineCondition> conditions;

  /// Whether an event fires when jumped over.
  final SequenceSkipPolicy skip;

  /// Keys this build does not recognize, kept verbatim.
  final Map<String, Object?> unknown;

  /// A copy with the given fields replaced.
  SequenceMarker copyWith({String? name, SequenceTime? time}) => SequenceMarker(
    name ?? this.name,
    time ?? this.time,
    kind: kind,
    payload: payload,
    target: target,
    conditions: conditions,
    skip: skip,
    unknown: unknown,
  );
}

/// One word of a [SequenceCue], with when it is spoken.
/// {@category Documents}
class SequenceWord {
  /// A word spoken from [start] to [end].
  const SequenceWord(this.text, this.start, this.end);

  /// The word.
  final String text;

  /// The frame it begins on.
  final int start;

  /// The frame after it ends.
  final int end;
}

/// A line of a sequence's transcript: what is said and when.
///
/// Times anchored to a cue or to one of its words follow it when the
/// transcript changes, as when a guide voice is swapped for a recorded take.
/// {@category Documents}
class SequenceCue {
  /// A cue spoken from [start] to [end].
  SequenceCue({
    required this.id,
    required this.start,
    required this.end,
    this.text = '',
    this.speaker = '',
    List<SequenceWord>? words,
    this.unknown = const {},
  }) : words = words ?? [];

  /// The cue's name within its sequence, unique there.
  final String id;

  /// The frame it begins on.
  final int start;

  /// The frame after it ends.
  final int end;

  /// What is said.
  final String text;

  /// Who says it, empty when it does not matter.
  final String speaker;

  /// The words with their own times, empty when only the cue is timed.
  final List<SequenceWord> words;

  /// Keys this build does not recognize, kept verbatim.
  final Map<String, Object?> unknown;
}

/// One rendering of a sequence: a size and a frame rate under a name.
///
/// TODO(sequence-output-overrides): let an output override cameras and 2D
/// layout, so a tall cut is a different framing of the same scenes. Until
/// then an `overrides` key survives in [unknown].
/// {@category Documents}
class SequenceOutput {
  /// Declares an output.
  SequenceOutput(
    this.name, {
    required this.width,
    required this.height,
    this.frameRate = FrameRate.fps60,
    this.unknown = const {},
  });

  /// The output's name, unique in its sequence.
  final String name;

  /// The width in pixels.
  final int width;

  /// The height in pixels.
  final int height;

  /// The rate frames are rendered at, which need not be the sequence's
  /// grid.
  final FrameRate frameRate;

  /// Keys this build does not recognize, kept verbatim.
  final Map<String, Object?> unknown;
}

/// A timeline that plays many things together: keys on its own tracks,
/// clips and other sequences placed as blocks, camera cuts and markers.
///
/// A clip is the leaf, curves with no placement. A sequence adds roles, so
/// its tracks name actors that are bound to nodes when it plays, blocks, so
/// a source sits on the timeline with its own local time, and markers, so
/// the playhead can notify, hold or branch. Times are whole frames on
/// [frameRate].
/// {@category Documents}
class SequenceResource extends ResourceSpec {
  /// The version of the sequence encoding this build reads and writes. A
  /// build refuses a sequence written with a newer one.
  static const int dataVersion = 1;

  /// Creates a sequence.
  SequenceResource(
    super.id, {
    this.name = '',
    this.frameRate = FrameRate.fps60,
    this.duration,
    List<SequenceRole>? roles,
    List<String>? groups,
    List<SequenceTrack>? tracks,
    List<SequenceMarker>? markers,
    List<MachineParameter>? parameters,
    List<SequenceCue>? transcript,
    List<SequenceOutput>? outputs,
    super.unknown,
  }) : roles = roles ?? [],
       groups = groups ?? [],
       tracks = tracks ?? [],
       markers = markers ?? [],
       parameters = parameters ?? [],
       transcript = transcript ?? [],
       outputs = outputs ?? [];

  /// The sequence's name.
  final String name;

  /// The grid every time in the sequence sits on. Not a playback rate.
  final FrameRate frameRate;

  /// The length in frames, or null to end with the last thing on the
  /// timeline (see `sequenceContentEnd`).
  final int? duration;

  /// The actors.
  final List<SequenceRole> roles;

  /// Group names in the order an editor lists them.
  final List<String> groups;

  /// The tracks, in order.
  final List<SequenceTrack> tracks;

  /// The markers.
  final List<SequenceMarker> markers;

  /// The values branch conditions test, set on whatever plays the sequence.
  final List<MachineParameter> parameters;

  /// What is said over the sequence.
  final List<SequenceCue> transcript;

  /// The renderings the sequence is made for.
  final List<SequenceOutput> outputs;

  /// A copy with the given fields replaced.
  SequenceResource copyWith({
    LocalId? id,
    String? name,
    FrameRate? frameRate,
    int? duration,
    bool clearDuration = false,
    List<SequenceRole>? roles,
    List<String>? groups,
    List<SequenceTrack>? tracks,
    List<SequenceMarker>? markers,
    List<MachineParameter>? parameters,
    List<SequenceCue>? transcript,
    List<SequenceOutput>? outputs,
  }) => SequenceResource(
    id ?? this.id,
    name: name ?? this.name,
    frameRate: frameRate ?? this.frameRate,
    duration: clearDuration ? null : (duration ?? this.duration),
    roles: roles ?? List.of(this.roles),
    groups: groups ?? List.of(this.groups),
    tracks: tracks ?? List.of(this.tracks),
    markers: markers ?? List.of(this.markers),
    parameters: parameters ?? List.of(this.parameters),
    transcript: transcript ?? List.of(this.transcript),
    outputs: outputs ?? List.of(this.outputs),
    unknown: unknown,
  );
}
