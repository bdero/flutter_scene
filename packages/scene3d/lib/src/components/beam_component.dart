import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/components/point_light_component.dart';
import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/importer/constants.dart';
import 'package:scene3d/src/light.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/material/physically_based_material.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/raycast.dart';
import 'package:scene3d/src/shader_variants/scene_entry_points.dart';

/// One straight stretch of a [BeamComponent]'s path, in world space.
/// {@category Lighting and environment}
class BeamSegment {
  /// Creates a segment from [start] to [end] carrying [power].
  BeamSegment(this.start, this.end, this.power);

  /// Where the stretch begins.
  final Vector3 start;

  /// Where it ends, at a surface or at the beam's reach.
  final Vector3 end;

  /// The beam's linear RGB power along this stretch, after every surface it
  /// has passed.
  final Vector3 power;
}

/// What a [BeamComponent] does at a surface, decided by [beamSurfaceResponse].
enum BeamSurfaceResponse {
  /// The beam ends here.
  stop,

  /// The beam carries on through, unbent.
  pass,

  /// The beam bends by the surface's index of refraction.
  refract,

  /// The beam bounces off.
  reflect,
}

/// How a beam treats a surface of [material].
///
/// A [PhysicallyBasedMaterial] with `transmission` and a `thickness` bends
/// it, one that is metallic and smooth mirrors it, any other translucent
/// material lets it through unbent (thin-walled glass included), and
/// everything else stops it.
@visibleForTesting
BeamSurfaceResponse beamSurfaceResponse(Material material) {
  if (material is PhysicallyBasedMaterial) {
    if (material.transmission > 0.0) {
      return material.thickness > 0.0
          ? BeamSurfaceResponse.refract
          : BeamSurfaceResponse.pass;
    }
    if (material.metallicFactor >= 0.9 && material.roughnessFactor <= 0.2) {
      return BeamSurfaceResponse.reflect;
    }
  }
  return material.isOpaque()
      ? BeamSurfaceResponse.stop
      : BeamSurfaceResponse.pass;
}

/// [incident] bent through a surface whose [normal] faces against it, where
/// [eta] is the index of refraction it leaves over the one it enters. Null
/// where the angle is too shallow to cross, which reflects it instead. Unit
/// vectors.
@visibleForTesting
Vector3? refractBeam(Vector3 incident, Vector3 normal, double eta) {
  final cosIn = -incident.dot(normal);
  final k = 1.0 - eta * eta * (1.0 - cosIn * cosIn);
  if (k < 0.0) return null;
  return (incident * eta + normal * (eta * cosIn - math.sqrt(k)))..normalize();
}

/// [incident] mirrored about [normal]. Unit vectors.
@visibleForTesting
Vector3 reflectBeam(Vector3 incident, Vector3 normal) =>
    (incident - normal * (2.0 * incident.dot(normal)))..normalize();

/// A thin beam of light, such as a laser, leaving the owning node along
/// [direction].
///
/// Each frame the beam is traced through the scene. Glass (a
/// [PhysicallyBasedMaterial] with `transmission`) bends it by its `ior` and
/// tints it, a smooth metal mirrors it, other translucent surfaces let it
/// through, and an opaque surface ends it. [segments] is the path it took
/// and [hit] the surface it ended on, for gameplay that follows the beam.
///
/// The beam shows in the air when `Scene.godRays` is enabled, as a sharp
/// core with a soft glow around it, both computed exactly for every pixel
/// with no ray march. It also lights the surface it lands on (see
/// [landingLight]), with or without god rays.
///
/// Tracing costs one scene raycast for each stretch of the path, every
/// frame. Set [traceEveryFrame] to false for a beam in a scene that does not
/// change around it, and call [markDirty] when it does.
/// {@category Lighting and environment}
// TODO(beam-fresnel-split): follow the reflected part at a glass surface too.
// TODO(beam-disabled-landing-light): drop the landing light when `enabled`
// is set to false, which a component is not told of.
class BeamComponent extends Component {
  /// Creates a beam.
  BeamComponent({
    Vector3? color,
    this.intensity = 4.0,
    Vector3? direction,
    this.radius = 0.01,
    this.maxDistance = 100.0,
    this.maxBounces = 8,
    this.glow = 1.0,
    this.glowRadius = 0.5,
    this.landingLight = 1.0,
    this.landingLightRange = 2.0,
    this.layerMask = 0xFFFFFFFF,
    this.traceEveryFrame = true,
  }) : color = color ?? Vector3(1.0, 1.0, 1.0),
       direction = direction ?? Vector3(0.0, -1.0, 0.0) {
    // The landing light shades through the punctual light loop.
    markSceneEntryPoint(SceneEntryPoint.pointLight);
  }

  /// A beam with the default settings, for content the engine reads from a
  /// file or copies, which does not tell the build the app turns this on.
  @internal
  BeamComponent.unmarked()
    : color = Vector3(1.0, 1.0, 1.0),
      intensity = 4.0,
      direction = Vector3(0.0, -1.0, 0.0),
      radius = 0.01,
      maxDistance = 100.0,
      maxBounces = 8,
      glow = 1.0,
      glowRadius = 0.5,
      landingLight = 1.0,
      landingLightRange = 2.0,
      layerMask = 0xFFFFFFFF,
      traceEveryFrame = true;

  /// Linear RGB color of the beam.
  Vector3 color;

  /// The beam's power, a scalar multiplier on [color].
  double intensity;

  /// The beam's aim in the owning node's local space, as a
  /// `SpotLight.direction` is. Need not be unit length.
  Vector3 direction;

  /// The radius of the beam's bright core, in world units. A core thinner
  /// than a pixel is drawn a pixel wide at the same total brightness, so a
  /// distant beam stays visible without shimmering.
  double radius;

  /// How far the beam reaches when nothing stops it, in world units along
  /// its whole path.
  double maxDistance;

  /// The most surfaces the beam bends at or bounces off before it stops.
  int maxBounces;

  /// Scales the soft glow around the core, the light the air scatters a
  /// second time. `1` is what the air's density gives, which is faint next
  /// to the core, and `0` leaves the glow out.
  double glow;

  /// How far from the core the glow reaches, in world units.
  double glowRadius;

  /// Scales the light the beam throws on the surface it lands on. `0` leaves
  /// it out.
  double landingLight;

  /// How far that light reaches from where the beam lands, in world units.
  double landingLightRange;

  /// The node layers the beam can hit, against `Node.layers`.
  int layerMask;

  /// Whether the path is traced again every frame. When false it is traced
  /// when the owning node moves or turns, when a setting that shapes the
  /// path changes, and after [markDirty].
  bool traceEveryFrame;

  /// The path the beam took when it was last traced, in order from the
  /// owning node. Empty before the first trace.
  List<BeamSegment> get segments => _segments;
  List<BeamSegment> _segments = const [];

  /// The opaque surface the beam ended on when it was last traced, or null
  /// when it ran out of reach or bounces first.
  SceneRaycastHit? get hit => _hit;
  SceneRaycastHit? _hit;

  /// Asks for a new trace on the next frame, for a beam with
  /// [traceEveryFrame] off whose surroundings changed.
  void markDirty() => _dirty = true;

  bool _dirty = true;
  final Matrix4 _tracedTransform = Matrix4.zero();
  final Vector3 _tracedDirection = Vector3.zero();
  double _tracedDistance = -1.0;
  int _tracedBounces = -1;
  int _tracedLayers = -1;

  late final _BeamLandingLight _landing = _BeamLandingLight(
    PointLight(intensity: 0.0),
  );
  bool _landingRegistered = false;

  @override
  void onMount() {
    node.internalRenderScene?.addBeam(this);
    _landing.attachTo(node);
    _dirty = true;
  }

  @override
  void onUnmount() {
    if (isAttached) {
      node.internalRenderScene?.removeBeam(this);
      _setLandingRegistered(false);
    }
  }

  @override
  void update(double deltaSeconds) {
    final transform = node.globalTransform;
    final moved =
        _tracedDistance != maxDistance ||
        _tracedBounces != maxBounces ||
        _tracedLayers != layerMask ||
        !_sameMatrix(transform, _tracedTransform) ||
        _tracedDirection != direction;
    if (traceEveryFrame || _dirty || moved) {
      _trace(transform);
      _dirty = false;
      _tracedTransform.setFrom(transform);
      _tracedDirection.setFrom(direction);
      _tracedDistance = maxDistance;
      _tracedBounces = maxBounces;
      _tracedLayers = layerMask;
    }
    _updateLandingLight();
  }

  static bool _sameMatrix(Matrix4 a, Matrix4 b) {
    final x = a.storage, y = b.storage;
    for (var i = 0; i < 16; i++) {
      if (x[i] != y[i]) return false;
    }
    return true;
  }

  void _trace(Matrix4 transform) {
    final segments = <BeamSegment>[];
    _hit = null;
    var root = node;
    while (root.parent != null) {
      root = root.parent!;
    }
    var origin = transform.getTranslation();
    var heading = transform.getRotation() * direction;
    if (heading.length2 < 1e-12) {
      _segments = segments;
      return;
    }
    heading.normalize();
    final power = color * intensity;
    var remaining = maxDistance;
    // A surface is crossed once on the way in and once on the way out, so
    // this bounds the loop without counting passes as bounces.
    var bounces = 0;
    // The glass the beam is inside, so leaving it is told from entering it
    // whatever way a mesh's normals point.
    final inside = Set<Node>.identity();
    for (var step = 0; step < maxBounces * 2 + 2 && remaining > 1e-4; step++) {
      final found = raycastNode(
        root,
        Ray.originDirection(origin, heading),
        maxDistance: remaining,
        layerMask: layerMask,
        where: _notOwnSubtree,
      );
      if (found == null) {
        segments.add(BeamSegment(origin, origin + heading * remaining, power));
        break;
      }
      segments.add(BeamSegment(origin, found.worldPoint, power.clone()));
      remaining -= found.distance;
      final material = _materialOf(found);
      final response = material == null
          ? BeamSurfaceResponse.stop
          : beamSurfaceResponse(material);
      if (response == BeamSurfaceResponse.stop) {
        _hit = found;
        break;
      }
      if (response != BeamSurfaceResponse.pass && ++bounces > maxBounces) {
        break;
      }
      final normal = _facingNormal(found, heading);
      switch (response) {
        case BeamSurfaceResponse.refract:
          final glass = material! as PhysicallyBasedMaterial;
          final entering = !inside.contains(found.node);
          final ior = math.max(glass.ior, 1.0);
          final bent = refractBeam(heading, normal, entering ? 1.0 / ior : ior);
          if (bent == null) {
            heading = reflectBeam(heading, normal);
          } else if (entering) {
            heading = bent;
            inside.add(found.node);
            _tintThrough(power, glass);
          } else {
            heading = bent;
            inside.remove(found.node);
          }
        case BeamSurfaceResponse.reflect:
          final metal = material! as PhysicallyBasedMaterial;
          heading = reflectBeam(heading, normal);
          final tint = metal.baseColorFactor;
          power.multiply(Vector3(tint.x, tint.y, tint.z));
        case BeamSurfaceResponse.pass:
          if (material is PhysicallyBasedMaterial) {
            if (material.transmission > 0.0) {
              _tintThrough(power, material);
            } else {
              power.scale(1.0 - material.baseColorFactor.w.clamp(0.0, 1.0));
            }
          }
        case BeamSurfaceResponse.stop:
          break;
      }
      // Start past the surface, so the next cast does not find it again.
      origin = found.worldPoint + heading * 1e-3;
    }
    _segments = segments;
  }

  // Glass tints what it lets through, once for each time the beam enters.
  static void _tintThrough(Vector3 power, PhysicallyBasedMaterial glass) {
    final tint = glass.baseColorFactor;
    power
      ..multiply(Vector3(tint.x, tint.y, tint.z))
      ..scale(glass.transmission.clamp(0.0, 1.0));
  }

  bool _notOwnSubtree(Node candidate) {
    for (Node? n = candidate; n != null; n = n.parent) {
      if (identical(n, node)) return false;
    }
    return true;
  }

  static Material? _materialOf(SceneRaycastHit found) {
    final primitives = found.node.mesh?.primitives;
    if (primitives == null || found.primitiveIndex >= primitives.length) {
      return null;
    }
    return primitives[found.primitiveIndex].material;
  }

  // The surface's interpolated vertex normal in world space, turned to face
  // against [heading], so a rounded lens bends the beam smoothly. Falls back
  // to the face normal for geometry that keeps no normals on the CPU, and
  // where a smooth normal leans past a grazing ray.
  static Vector3 _facingNormal(SceneRaycastHit found, Vector3 heading) {
    final primitives = found.node.mesh?.primitives;
    final geometry = primitives == null
        ? null
        : primitives[found.primitiveIndex].geometry;
    final local = geometry == null
        ? null
        : _vertexNormal(geometry, found.triangleIndex, found.barycentrics);
    if (local == null) return found.worldNormal;
    // Normals take the inverse transpose of the node's linear part.
    final inverse = Matrix3.zero();
    if (inverse.copyInverse(found.node.globalTransform.getRotation()) == 0.0) {
      return found.worldNormal;
    }
    final world = inverse.transposed().transformed(local);
    if (world.length2 < 1e-12) return found.worldNormal;
    world.normalize();
    if (world.dot(found.worldNormal) < 0.0) world.negate();
    return world.dot(heading) < -1e-3 ? world : found.worldNormal;
  }

  static Vector3? _vertexNormal(
    Geometry geometry,
    int triangle,
    Vector3 barycentrics,
  ) {
    final data = geometry.cpuMeshData;
    final indices = data.indices;
    int vertex(int corner) {
      final i = triangle * 3 + corner;
      if (indices == null) return i;
      return data.indexType == gpu.IndexType.int16
          ? indices.getUint16(i * 2, Endian.little)
          : indices.getUint32(i * 4, Endian.little);
    }

    final separate = geometry.cpuNormals;
    final packed = data.vertices;
    Vector3? read(int v) {
      if (separate != null) {
        if (v * 3 + 2 >= separate.length) return null;
        return Vector3(
          separate[v * 3],
          separate[v * 3 + 1],
          separate[v * 3 + 2],
        );
      }
      if (packed == null || data.vertexCount == 0) return null;
      final stride = packed.lengthInBytes ~/ data.vertexCount;
      if (stride != kUnskinnedPerVertexSize &&
          stride != kSkinnedPerVertexSize) {
        return null;
      }
      // The engine layout keeps the normal after the position.
      final at = v * stride + 12;
      if (at + 12 > packed.lengthInBytes) return null;
      return Vector3(
        packed.getFloat32(at, Endian.little),
        packed.getFloat32(at + 4, Endian.little),
        packed.getFloat32(at + 8, Endian.little),
      );
    }

    final a = read(vertex(0)), b = read(vertex(1)), c = read(vertex(2));
    if (a == null || b == null || c == null) return null;
    return a * barycentrics.x + b * barycentrics.y + c * barycentrics.z;
  }

  void _updateLandingLight() {
    final found = _hit;
    final lit =
        found != null &&
        landingLight > 0.0 &&
        intensity > 0.0 &&
        _segments.isNotEmpty;
    if (lit) {
      final power = _segments.last.power;
      final peak = math.max(power.x, math.max(power.y, power.z));
      final light = _landing.light;
      if (peak > 0.0) {
        light.color.setValues(power.x / peak, power.y / peak, power.z / peak);
      }
      light
        ..intensity = peak * landingLight * _kLandingLightScale
        ..range = landingLightRange
        // Floors the distance, so the spot is a soft dot and not a spike.
        ..radius = math.max(radius * 4.0, 0.03);
      // Just off the surface, so it lights the surface it sits on.
      _landing.position.setFrom(
        found.worldPoint + found.worldNormal * math.max(radius * 2.0, 0.02),
      );
    }
    _setLandingRegistered(lit && isMounted);
  }

  void _setLandingRegistered(bool registered) {
    if (registered == _landingRegistered) return;
    final renderScene = node.internalRenderScene;
    if (renderScene == null) return;
    if (registered) {
      renderScene.addPointLight(_landing);
    } else {
      renderScene.removePointLight(_landing);
    }
    _landingRegistered = registered;
  }

  /// Clones aim a beam of their own with the same settings.
  @override
  Component? cloneFor(Node cloneOwner) => BeamComponent.unmarked()
    ..color = color.clone()
    ..intensity = intensity
    ..direction = direction.clone()
    ..radius = radius
    ..maxDistance = maxDistance
    ..maxBounces = maxBounces
    ..glow = glow
    ..glowRadius = glowRadius
    ..landingLight = landingLight
    ..landingLightRange = landingLightRange
    ..layerMask = layerMask
    ..traceEveryFrame = traceEveryFrame;
}

// A beam's power is spread over the air it crosses, and only a little of it
// is what a matte surface sends back, so the landing light takes this share.
const double _kLandingLightScale = 0.02;

// The point light a beam keeps where it lands. It belongs to no node of its
// own and sits wherever the beam's trace last ended.
class _BeamLandingLight extends PointLightComponent {
  _BeamLandingLight(super.light) : super.unmarked();

  final Vector3 position = Vector3.zero();

  @override
  Vector3 get worldPosition => position;
}
