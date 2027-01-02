import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/canvas_gradient.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/canvas_layer.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/canvas_path.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/canvas_types.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/draw_list_2d_component.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/material_2d.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/node_2d.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/quad_records.dart' show CanvasFilter;
// ignore: implementation_imports
import 'package:scene3d/src/canvas/sprite_2d.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/material_registry.dart'
    show loadFmatMaterial2D;
// ignore: implementation_imports
import 'package:scene3d/src/components/text_component.dart';
// ignore: implementation_imports
import 'package:scene3d/src/text/text_glyphs.dart' show TextOutline, TextShadow;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu_shim;
// ignore: implementation_imports, invalid_use_of_visible_for_testing_member
import 'package:scene3d/src/render/gi_scene.dart' show giBuildOnIsolate;
// ignore: implementation_imports
import 'package:scene3d/src/render/radiance_layout.dart';
// ignore: implementation_imports
import 'package:scene3d/src/texture/basisu/basis_ktx2_loader.dart';
// ignore: implementation_imports
import 'package:scene3d/src/texture/compressed_texture.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/shared/half_float.dart';
// ignore: implementation_imports
import 'package:scene3d/src/texture/ktx2/ktx2.dart';
// ignore: implementation_imports
import 'package:scene3d/src/texture/ktx2_image.dart';
import 'package:scene_text/scene_text.dart';
import 'package:smoke_render/emulated_xr_smoke.dart';
import 'package:smoke_render/synthetic_morph_glb.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// Side length of the captured render, in logical pixels. Fixed for
/// determinism (independent of window size).
const int kSmokeSize = 512;

/// Distinctive background behind the scene so the sanity assertions can tell
/// rendered geometry from empty space.
const Color kSmokeClear = Color(0xFFFF00FF); // magenta

/// Key on the [RepaintBoundary] wrapping the scene, used by the integration
/// test to capture the rendered frame.
final GlobalKey smokeSceneKey = GlobalKey();

// The definitions the scenes' physically based materials draw with, each
// listing the features its materials use beyond the standard ones.
final _layeredDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.clearcoat,
    PhysicallyBasedFeature.sheen,
    PhysicallyBasedFeature.anisotropy,
    PhysicallyBasedFeature.iridescence,
  },
);
final _glassDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.transmission,
  },
);
final _lightmapDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.lightmap,
  },
);
final _parallaxDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.parallaxOcclusion,
  },
);
final _parallaxClearcoatDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.parallaxOcclusion,
    PhysicallyBasedFeature.clearcoat,
  },
);
final _triplanarDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.triplanar,
  },
);
final _triplanarClearcoatDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.triplanar,
    PhysicallyBasedFeature.clearcoat,
  },
);

/// A deterministic smoke scene: a builder that produces a [Scene] and the
/// camera to view it from. No animation, no wall-clock input.
class SmokeScene {
  const SmokeScene(
    this.id,
    this.setup, {
    this.preload,
    this.supported,
    this.paint,
    this.warmupFrames = 0,
    this.fixedStep,
    this.requiredFrames = 1,
    this.fullCoverage = false,
    this.colorPassCounters,
    this.maxDepthConflictPixels,
    this.maxHueOutliers,
  });

  final String id;
  final ({Scene scene, Camera camera}) Function() setup;
  final Future<void> Function()? preload;

  /// Whether this device has the feature the scene tests, read after
  /// [preload]. A scene for a feature some devices lack renders only where
  /// it exists, rather than capturing a fallback under the same name.
  final bool Function()? supported;

  /// Draws the frame in place of `scene.render(camera, canvas)`, for a scene
  /// that exercises another render entry point (view groups, render to an
  /// external target).
  final void Function(Scene scene, Camera camera, Canvas canvas, Size size)?
  paint;

  /// Counters the captured frame's `ScenePass` must report exactly, keyed
  /// as `RenderCounters.toJson` names them. For pinning a statistic the
  /// image cannot show.
  final Map<String, int>? colorPassCounters;

  /// Frames to render before the capture, for a feature that converges over
  /// time instead of resolving in one frame.
  ///
  /// The capture loop always pumps its own settling frames, so this only
  /// raises the count. Pair it with [fixedStep] when the feature blends at a
  /// rate that follows the frame delta.
  final int warmupFrames;

  /// The delta each frame ticks the scene by, in seconds, in place of the
  /// wall clock, so a blend that follows the frame delta converges the same
  /// way however fast the lane renders.
  final double? fixedStep;

  /// Frames every lane renders before the capture, for a scene that changes
  /// after its first frame. Unlike [warmupFrames], this holds on the Android
  /// lanes, which otherwise settle one frame.
  final int requiredFrames;

  /// Whether drawn content reaches the corners, meaning they are geometry or
  /// glow (bloom over the transparent background) rather than the clear color.
  final bool fullCoverage;

  /// When set, the scene is probed for depth conflicts (z-fighting) after the
  /// capture, and at most this many probe pixels may change hands.
  final int? maxDepthConflictPixels;

  /// The most pixels allowed to be clearly bluer than red, for a scene lit
  /// and colored only in warm and neutral tones, where such a pixel can only
  /// be a resolve error.
  final int? maxHueOutliers;
}

/// Runs [action] on the scene's second tick, once a frame has drawn what it
/// replaces.
class _AfterFirstFrame extends Component {
  _AfterFirstFrame(this.action);

  final void Function() action;
  int _ticks = 0;

  @override
  void update(double deltaSeconds) {
    if (++_ticks == 2) action();
  }
}

/// The fixed three-quarter view shared by the scenes.
PerspectiveCamera _camera() => PerspectiveCamera(
  position: vm.Vector3(3, 2, 4),
  target: vm.Vector3(0, 0, 0),
);

/// A slightly elevated view for the shadow scene, framed so the small
/// ground plane stays central and the corners remain the magenta clear.
PerspectiveCamera _shadowCamera() => PerspectiveCamera(
  position: vm.Vector3(2.6, 2.4, 3.0),
  target: vm.Vector3(0, 0.25, 0),
);

Node _cuboid(vm.Vector4 baseColor, double metallic, double roughness) {
  final material = PhysicallyBasedMaterial()
    ..baseColorFactor = baseColor
    ..metallicFactor = metallic
    ..roughnessFactor = roughness
    ..vertexColorWeight = 0.0;
  return Node(mesh: Mesh(CuboidGeometry(vm.Vector3(1, 1, 1)), material))
    ..localTransform = vm.Matrix4.rotationY(0.6) * vm.Matrix4.rotationX(0.3);
}

Node _directionalLightNode(vm.Vector3 direction, DirectionalLight light) =>
    Node()..addComponent(DirectionalLightComponent.aimed(light, direction));

void _configureAmbientOcclusion(Scene scene) {
  scene.ambientOcclusion
    ..enabled = true
    ..radius = 1.0
    ..bias = 0.0
    ..horizonAngle = 0.06
    ..intensity = 1.5
    ..power = 1.5
    ..detail = 0.5
    ..directLightAffect = 0.59
    ..sampleCount = 24
    ..halfResolution = false
    ..depthMipChain = true;
}

/// A deterministic anisotropic Gaussian splat cloud (degree-1 SH) for the
/// splat smoke scene. Built from a fixed seed, so the packed data and the
/// resulting depth sort are identical across runs and backends. Splats form
/// a fuzzy spherical shell so the corners stay the magenta clear.
GaussianSplats _splatCloud() {
  const count = 2500;
  final rng = math.Random(20260705);
  final data = SplatData.zeroed(count, shDegree: 1);
  for (var i = 0; i < count; i++) {
    // A point on a fuzzy spherical shell around the origin.
    final theta = rng.nextDouble() * 2 * math.pi;
    final phi = math.acos(2 * rng.nextDouble() - 1);
    final r = 0.45 + rng.nextDouble() * 0.65;
    final sinPhi = math.sin(phi);
    final p = i * 3, q = i * 4;
    data.positions[p] = r * sinPhi * math.cos(theta);
    data.positions[p + 1] = r * math.cos(phi);
    data.positions[p + 2] = r * sinPhi * math.sin(theta);
    // Anisotropic scales plus a yaw, so the covariance projection and the
    // 2D eigendecomposition see non-circular footprints at varied angles.
    final len = 0.05 + rng.nextDouble() * 0.055;
    data.scales[p] = len * 2.4;
    data.scales[p + 1] = len * 0.8;
    data.scales[p + 2] = len;
    final yaw = rng.nextDouble() * math.pi;
    data.rotations[q + 1] = math.sin(yaw / 2);
    data.rotations[q + 3] = math.cos(yaw / 2);
    // Hue rotation by height for many distinct colors (linear space).
    final h = (data.positions[p + 1] + 1.2) / 2.4;
    data.colors[p] = 0.5 + 0.5 * math.cos(6.28318 * h);
    data.colors[p + 1] = 0.5 + 0.5 * math.cos(6.28318 * (h + 0.33));
    data.colors[p + 2] = 0.5 + 0.5 * math.cos(6.28318 * (h + 0.66));
    data.opacities[i] = 0.55 + rng.nextDouble() * 0.4;
    // A gentle view-dependent tint (degree-1 SH), small so the base color
    // leads. Exercises the SH texture fetch and evaluation branch.
    for (var c = 0; c < 3; c++) {
      for (var ch = 0; ch < 3; ch++) {
        data.sh![(i * 3 + c) * 3 + ch] = (rng.nextDouble() - 0.5) * 0.3;
      }
    }
  }
  return GaussianSplats.fromData(data);
}

/// A sphere shell of points, hue turning with height, sorted into chunks
/// small enough that the scene draws several.
PointCloud _pointShell() {
  const count = 6000;
  final rng = math.Random(20261231);
  final positions = Float32List(count * 3);
  final colors = Uint8List(count * 3);
  for (var i = 0; i < count; i++) {
    final theta = rng.nextDouble() * 2 * math.pi;
    final phi = math.acos(2 * rng.nextDouble() - 1);
    final p = i * 3;
    positions[p] = 0.9 * math.sin(phi) * math.cos(theta);
    positions[p + 1] = 0.9 * math.cos(phi);
    positions[p + 2] = 0.9 * math.sin(phi) * math.sin(theta);
    final h = (positions[p + 1] + 0.9) / 1.8;
    colors[p] = (255 * (0.5 + 0.5 * math.cos(6.28318 * h))).round();
    colors[p + 1] = (255 * (0.5 + 0.5 * math.cos(6.28318 * (h + 0.33))))
        .round();
    colors[p + 2] = (255 * (0.5 + 0.5 * math.cos(6.28318 * (h + 0.66))))
        .round();
  }
  return PointCloud.organized(
    positions: positions,
    colors: colors,
    chunkSize: 1024,
  );
}

/// Points on a circle of [radius] at height [y], with no colors of their
/// own.
PointCloud _pointRing(int count, double radius, double y) {
  final positions = Float32List(count * 3);
  for (var i = 0; i < count; i++) {
    final a = i / count * 2 * math.pi;
    positions[i * 3] = radius * math.cos(a);
    positions[i * 3 + 1] = y;
    positions[i * 3 + 2] = radius * math.sin(a);
  }
  return PointCloud.fromArrays(positions: positions);
}

/// A plus sign on a clear ground, for a sprite that cuts out.
Texture2D _plusSprite() {
  const size = 16;
  final pixels = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final arm = (x >= 6 && x < 10) || (y >= 6 && y < 10);
      final o = (y * size + x) * 4;
      pixels[o] = 255;
      pixels[o + 1] = 255;
      pixels[o + 2] = 255;
      pixels[o + 3] = arm ? 255 : 0;
    }
  }
  return Texture2D.fromPixels(pixels, size, size);
}

/// The same splat shell in each format `assets_gen/make_splat_formats.py`
/// writes, loaded by [loadSmokeSplatFormats].
List<GaussianSplats>? _splatFormats;

/// Loads the splat_formats scene's files. Call before pumping it.
Future<void> loadSmokeSplatFormats() async {
  _splatFormats ??= await Future.wait([
    for (final name in const [
      'shell.spz',
      'shell.compressed.ply',
      'shell.sog',
      'shell.glb',
    ])
      GaussianSplats.fromAsset('assets/splats/$name'),
  ]);
}

/// Custom-material assets pre-loaded by [loadSmokeMaterials], so the
/// synchronous [SmokeScene] setup closures can build a [FmatMaterial].
gpu.ShaderLibrary? _materialsLibrary;
Map<String, Object?>? _materialsMetadata;
PhysicallyBasedMaterial? _layeredPhysicalMaterial;
PhysicallyBasedMaterial? _transmissionPhysicalMaterial;

/// Loads the `buildMaterials` output (bundle plus parameter sidecar) once. Call
/// before pumping a scene that uses a custom material.
Future<void> loadSmokeMaterials() async {
  if (_materialsLibrary != null) return;
  // These scenes build their materials by hand, so they resolve the compiled
  // bundle and its sidecar through the registry instead of loadFmatMaterial.
  final index = (await FmatMaterialRegistry.load())
      .resolve('assets/custom_material.fmat')
      .index;
  _materialsLibrary = await gpu.loadShaderLibraryAsync(
    index.shaderBundleAssetKey,
  );
  final sidecar = await rootBundle.loadString(index.sidecarAssetKey);
  _materialsMetadata = (jsonDecode(sidecar) as Map).cast<String, Object?>();
  _rawPairLibrary = await gpu.loadShaderLibraryAsync(
    await gpu.resolveShaderBundleKey('smoke'),
  );
  _layeredPhysicalMaterial =
      PhysicallyBasedMaterial(definition: _layeredDefinition)
        ..baseColorFactor = vm.Vector4(0.45, 0.08, 0.03, 1.0)
        ..metallicFactor = 0.1
        ..roughnessFactor = 0.45
        ..clearcoat = 0.9
        ..clearcoatRoughness = 0.12
        ..sheenColor = vm.Vector4(0.35, 0.08, 0.03, 1.0)
        ..sheenRoughness = 0.35
        ..anisotropy = 0.55
        ..anisotropyRotation = 0.4
        ..iridescence = 0.35
        ..iridescenceThicknessMinimum = 180.0
        ..iridescenceThicknessMaximum = 360.0;
  _transmissionPhysicalMaterial =
      PhysicallyBasedMaterial(definition: _glassDefinition)
        ..baseColorFactor = vm.Vector4(0.72, 0.92, 1.0, 1.0)
        ..metallicFactor = 0.0
        ..roughnessFactor = 0.08
        ..transmission = 0.78
        ..ior = 1.45
        ..thickness = 0.7
        ..attenuationColor = vm.Vector4(0.55, 0.85, 1.0, 1.0)
        ..attenuationDistance = 2.5
        ..dispersion = 0.25;
}

/// The hand-written shader pair pre-loaded by [loadSmokeMaterials], so the
/// synchronous scene setup can build a [ShaderMaterial] from both stages.
gpu.ShaderLibrary? _rawPairLibrary;

/// Builds a `FmatMaterial` for the named `.fmat`, resolving its
/// generated vertex variants from the sidecar's variant map (as
/// `loadFmatMaterial` does), since these scenes build the material by hand.
FmatMaterial _fmatMaterial(String name) {
  final metadata = (_materialsMetadata![name] as Map).cast<String, Object?>();
  final vertexMeta = (metadata['vertex'] as Map?)?.cast<String, Object?>();
  final vertexShaders = vertexMeta == null
      ? null
      : <String, gpu.Shader>{
          for (final e in vertexMeta.entries)
            e.key: _materialsLibrary![e.value as String]!,
        };
  return FmatMaterial.loaded(
    fragmentShader: _materialsLibrary![name]!,
    radianceCubeFragmentShader: _materialsLibrary!['${name}Cube'],
    metadata: metadata,
    vertexShaders: vertexShaders,
  );
}

/// The lit cutout card loaded by [_loadLitCutout].
FmatMaterial? _litCutoutMaterial;

/// Loads the lit cutout through the public loader, which wires its own
/// depth-pass fragments the way an app's material gets them.
Future<void> _loadLitCutout() async {
  await loadSmokeMaterials();
  _litCutoutMaterial ??= await loadFmatMaterial('assets/lit_cutout.fmat');
}

/// The cube the `triplanar` scene maps with the triplanar include.
FmatMaterial? _triplanarIncludeMaterial;

Future<void> _loadTriplanarInclude() async {
  await Scene.preload(triplanar: true);
  await loadSmokeMaterials();
  _triplanarIncludeMaterial ??= await loadFmatMaterial(
    'assets/triplanar_include.fmat',
  );
}

/// The pre-baked environment preloaded by [loadPrebakedIbl].
EnvironmentMap? _prebakedIblEnvironment;

/// Linear radiance the pre-baked cubemap fixture fills [face] with at [level].
///
/// Six saturated hues, one per face, so a face-order or handedness mistake
/// puts a visibly wrong color in the reflection. The level ladder dims each
/// step of the roughness chain, so a mip-to-roughness mistake reads as the
/// wrong brightness on the wrong sphere.
vm.Vector3 _iblFaceColor(int face, int level) {
  final base = switch (face) {
    0 => vm.Vector3(1.60, 0.07, 0.07), // +X red
    1 => vm.Vector3(0.07, 1.15, 1.50), // -X cyan
    2 => vm.Vector3(1.60, 1.45, 0.45), // +Y warm white
    3 => vm.Vector3(0.05, 0.09, 0.60), // -Y deep blue
    4 => vm.Vector3(0.08, 1.30, 0.12), // +Z green
    _ => vm.Vector3(1.55, 0.60, 0.07), // -Z orange
  };
  return base * (1.0 - level * 0.1);
}

/// The L2 basis of `diffuse_sh.dart`, transcribed so the fixture's projection
/// lands in the domain the shader evaluates.
Float64List _shBasis(vm.Vector3 d) => Float64List.fromList([
  0.282095,
  0.488603 * d.y,
  0.488603 * d.z,
  0.488603 * d.x,
  1.092548 * d.x * d.y,
  1.092548 * d.y * d.z,
  0.315392 * (3.0 * d.z * d.z - 1.0),
  1.092548 * d.x * d.z,
  0.546274 * (d.x * d.x - d.y * d.y),
]);

/// Projects the fixture's base level onto the engine's irradiance-domain
/// spherical harmonics, so the diffuse ambient carries the same per-face
/// colors the reflections do.
List<vm.Vector3> _iblDiffuseSh() {
  const samples = 16; // per face axis
  // Lambertian band factors over pi (A_l / pi), the convention the shader's
  // coefficients already fold in.
  const bandFactor = <double>[
    1.0,
    2.0 / 3.0,
    2.0 / 3.0,
    2.0 / 3.0,
    0.25,
    0.25,
    0.25,
    0.25,
    0.25,
  ];
  final sh = [
    for (var i = 0; i < kDiffuseShCoefficientCount; i++) vm.Vector3.zero(),
  ];
  var weightSum = 0.0;
  for (var face = 0; face < 6; face++) {
    final radiance = _iblFaceColor(face, 0);
    for (var y = 0; y < samples; y++) {
      for (var x = 0; x < samples; x++) {
        final u = (x + 0.5) / samples, v = (y + 0.5) / samples;
        final s = 2.0 * u - 1.0, t = 2.0 * v - 1.0;
        // A cube texel's solid angle, falling off with the cube-to-sphere
        // stretch; summed over all six faces it integrates to 4 pi.
        final weight = math.pow(1.0 + s * s + t * t, -1.5).toDouble();
        weightSum += weight;
        final basis = _shBasis(radianceCubeFaceDirection(face, u, v));
        for (var i = 0; i < kDiffuseShCoefficientCount; i++) {
          sh[i].addScaled(radiance, basis[i] * weight);
        }
      }
    }
  }
  final norm = 4.0 * math.pi / weightSum;
  for (var i = 0; i < kDiffuseShCoefficientCount; i++) {
    sh[i].scale(norm * bandFactor[i]);
  }
  return sh;
}

/// The pre-baked environment fixture: a KTX2 float16 cubemap whose eight mip
/// levels are the engine's eight roughness bands, plus the diffuse
/// coefficients in the file's own key/value metadata.
///
/// Built here rather than committed. The smallest face size the radiance
/// layout accepts is [kMinRadianceCubeSize], so even a solid-color bake is a
/// few megabytes of binary, and the engine ships no supercompressor to shrink
/// it. Generating it with the engine's own KTX2 writer keeps the provenance in
/// one readable place, the way the compressed_texture scene builds its payload.
///
/// TODO(ibl-ktx2-zstd): the payload is stored uncompressed, so the loader's
/// zstd supercompression branch goes unrendered. Emit the levels zstd-framed
/// once the engine carries a compressor (it ships only the decoder today),
/// which also shrinks the fixture enough to commit as a file.
Uint8List _prebakedIblKtx2() {
  const size = kMinRadianceCubeSize;
  const vkFormatRgba16Sfloat = 97;
  final levels = <Ktx2Level>[];
  for (var level = 0; level < kPrefilterBandCount; level++) {
    final levelSize = math.max(1, size >> level);
    final texels = levelSize * levelSize;
    final payload = Uint8List(texels * 8 * 6);
    final view = ByteData.sublistView(payload);
    final alpha = floatToHalfBits(1.0);
    for (var face = 0; face < 6; face++) {
      final rgb = _iblFaceColor(face, level);
      final r = floatToHalfBits(rgb.x);
      final g = floatToHalfBits(rgb.y);
      final b = floatToHalfBits(rgb.z);
      var offset = face * texels * 8;
      for (var i = 0; i < texels; i++) {
        view.setUint16(offset, r, Endian.little);
        view.setUint16(offset + 2, g, Endian.little);
        view.setUint16(offset + 4, b, Endian.little);
        view.setUint16(offset + 6, alpha, Endian.little);
        offset += 8;
      }
    }
    levels.add(Ktx2Level(data: payload));
  }
  return writeKtx2(
    Ktx2Texture(
      vkFormat: vkFormatRgba16Sfloat,
      typeSize: 2,
      pixelWidth: size,
      pixelHeight: size,
      faceCount: 6,
      levels: levels,
      keyValues: {kDiffuseShKtx2Key: encodeDiffuseShSidecar(_iblDiffuseSh())},
      levelAlignment: 4,
    ),
  );
}

/// Loads the pre-baked environment once. Call before pumping the prebaked_ibl
/// scene.
Future<void> loadPrebakedIbl() async {
  _prebakedIblEnvironment ??= await EnvironmentMap.fromKtx2Bytes(
    _prebakedIblKtx2(),
  );
}

/// A camera-facing unit quad carrying a UV1 set, the channel a lightmap
/// samples by default.
MeshGeometry _lightmapQuad() => MeshGeometry.fromArrays(
  positions: Float32List.fromList([
    -0.5, -0.5, 0, //
    0.5, -0.5, 0,
    0.5, 0.5, 0,
    -0.5, 0.5, 0,
  ]),
  normals: Float32List.fromList([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]),
  texCoords: Float32List.fromList([0, 1, 1, 1, 1, 0, 0, 0]),
  texCoords1: Float32List.fromList([0, 1, 1, 1, 1, 0, 0, 0]),
  indices: <int>[0, 1, 2, 0, 2, 3],
);

/// A brick wall for the parallax scenes, an sRGB color texture and a normal
/// texture whose alpha carries the height field (1 on the brick faces, 0 in
/// the mortar, a short bevel between). The normals follow the height so the
/// two agree wherever the march lands.
({Texture2D color, Texture2D normalHeight}) _brickTextures() {
  const size = 256;
  const columns = 4, rows = 8;
  const pitchX = size / columns, pitchY = size / rows;
  const mortar = 6.0, bevel = 4.0;
  final height = Float64List(size * size);
  for (var y = 0; y < size; y++) {
    final row = (y / pitchY).floor();
    final shift = row.isOdd ? pitchX / 2 : 0.0;
    for (var x = 0; x < size; x++) {
      // Distance to the nearest mortar line on each axis, each brick beveled
      // down into the mortar over `bevel` texels.
      final fx = (x + shift) % pitchX;
      final fy = y % pitchY;
      final dx = math.min(fx, pitchX - fx) - mortar / 2;
      final dy = math.min(fy, pitchY - fy) - mortar / 2;
      height[y * size + x] = (math.min(dx, dy) / bevel).clamp(0.0, 1.0);
    }
  }
  double h(int x, int y) => height[(y & (size - 1)) * size + (x & (size - 1))];
  final color = Uint8List(size * size * 4);
  final normal = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final i = (y * size + x) * 4;
      final t = h(x, y);
      color[i] = (200 + (185 - 200) * t).round();
      color[i + 1] = (195 + (72 - 195) * t).round();
      color[i + 2] = (185 + (52 - 185) * t).round();
      color[i + 3] = 255;
      // Tangent-space normal with +Y up the image (v grows down).
      final gx = (h(x + 1, y) - h(x - 1, y)) * 1.5;
      final gy = (h(x, y - 1) - h(x, y + 1)) * 1.5;
      final n = vm.Vector3(-gx, -gy, 1.0)..normalize();
      normal[i] = (n.x * 127.5 + 127.5).round();
      normal[i + 1] = (n.y * 127.5 + 127.5).round();
      normal[i + 2] = (n.z * 127.5 + 127.5).round();
      normal[i + 3] = (t * 255).round();
    }
  }
  return (
    color: Texture2D.fromPixels(color, size, size),
    normalHeight: Texture2D.fromPixels(
      normal,
      size,
      size,
      content: TextureContent.normal,
    ),
  );
}

/// A raised letter F on a pale ground, one to a texture, as a color map and a
/// normal map of the same relief. The letter reads one way only, so a
/// projection that flips or mirrors it shows, and so does a normal map lit
/// from the wrong side.
({Texture2D color, Texture2D normal}) _letterTextures() {
  const size = 64, cell = 8;
  const glyph = [
    '........',
    '.XXXXX..',
    '.X......',
    '.XXXX...',
    '.X......',
    '.X......',
    '.X......',
    '........',
  ];
  final raised = Float64List(size * size);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      raised[y * size + x] = glyph[y ~/ cell][x ~/ cell] == 'X' ? 1.0 : 0.0;
    }
  }
  // A bevel two texels wide, so the edges have a slope to light.
  double h(int x, int y) {
    var sum = 0.0;
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        sum += raised[((y + dy) & (size - 1)) * size + ((x + dx) & (size - 1))];
      }
    }
    return sum / 25.0;
  }

  final color = Uint8List(size * size * 4);
  final normal = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final i = (y * size + x) * 4;
      final t = raised[y * size + x];
      color[i] = (215 + (150 - 215) * t).round();
      color[i + 1] = (215 + (40 - 215) * t).round();
      color[i + 2] = (205 + (40 - 205) * t).round();
      color[i + 3] = 255;
      // Tangent-space normal with +Y up the image (v grows down).
      final gx = (h(x + 1, y) - h(x - 1, y)) * 4.0;
      final gy = (h(x, y - 1) - h(x, y + 1)) * 4.0;
      final n = vm.Vector3(-gx, -gy, 1.0)..normalize();
      normal[i] = (n.x * 127.5 + 127.5).round();
      normal[i + 1] = (n.y * 127.5 + 127.5).round();
      normal[i + 2] = (n.z * 127.5 + 127.5).round();
      normal[i + 3] = 255;
    }
  }
  return (
    color: Texture2D.fromPixels(color, size, size),
    normal: Texture2D.fromPixels(
      normal,
      size,
      size,
      content: TextureContent.normal,
    ),
  );
}

/// An opaque blue and a clear cell in turn, four cells a side, for an alpha
/// mask whose holes show where a slot was read.
Texture2D _holeCheckerTexture() {
  const size = 64, cells = 4;
  final pixels = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final solid = ((x * cells ~/ size) + (y * cells ~/ size)).isEven;
      final i = (y * size + x) * 4;
      pixels[i] = 40;
      pixels[i + 1] = 90;
      pixels[i + 2] = 220;
      pixels[i + 3] = solid ? 255 : 0;
    }
  }
  return Texture2D.fromPixels(pixels, size, size);
}

/// Lightmaps sample raw linear radiance, so no mip chain (which would average
/// an RGBM alpha into nonsense) and no wrap at the edges.
const TextureSampling _lightmapSampling = TextureSampling(
  mipmaps: false,
  addressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// A low-dynamic-range bake: a two-axis radiance gradient with a checker in
/// blue, so a swapped UV axis, the wrong UV set, or a dropped intensity are
/// all visible at a glance.
Texture2D _gradientLightmap() {
  const size = 64;
  final pixels = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final i = (y * size + x) * 4;
      final u = x / (size - 1), v = y / (size - 1);
      pixels[i] = (30 + 210 * u).round();
      pixels[i + 1] = (30 + 210 * (1.0 - v)).round();
      pixels[i + 2] = ((x >> 3) + (y >> 3)).isEven ? 220 : 50;
      pixels[i + 3] = 255;
    }
  }
  return Texture2D.fromPixels(
    pixels,
    size,
    size,
    content: TextureContent.data,
    sampling: _lightmapSampling,
  );
}

/// A high-dynamic-range bake packed as RGBM, a radial hot spot peaking well
/// above 1.0. Only the decode branch can bring the core back, so a material
/// that reads it as plain linear radiance renders a dim, flat patch.
Texture2D _rgbmLightmap() {
  const size = 64;
  // The decode the lightmap shader applies is rgb * pow(a, 2.2) * 34.4932.
  const range = 34.4932;
  final pixels = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final i = (y * size + x) * 4;
      final dx = x / (size - 1) - 0.5, dy = y / (size - 1) - 0.5;
      final falloff = math.exp(-24.0 * (dx * dx + dy * dy));
      final radiance = vm.Vector3(0.16, 0.10, 0.06)
        ..addScaled(vm.Vector3(3.2, 2.1, 0.9), falloff);
      final peak = math.max(math.max(radiance.x, radiance.y), radiance.z);
      // Quantize alpha upward so the reconstructed scale never clips a channel.
      final alpha = (math.pow(peak / range, 1.0 / 2.2) * 255.0).ceil().clamp(
        1,
        255,
      );
      final scale = math.pow(alpha / 255.0, 2.2).toDouble() * range;
      pixels[i] = (radiance.x / scale * 255.0).round().clamp(0, 255);
      pixels[i + 1] = (radiance.y / scale * 255.0).round().clamp(0, 255);
      pixels[i + 2] = (radiance.z / scale * 255.0).round().clamp(0, 255);
      pixels[i + 3] = alpha;
    }
  }
  return Texture2D.fromPixels(
    pixels,
    size,
    size,
    content: TextureContent.data,
    sampling: _lightmapSampling,
  );
}

/// The skinned animated model preloaded by [loadSmokeModels], so the
/// synchronous [SmokeScene] setup closures can pose and add it.
Node? _skinnedModel;

/// Loads the skinned test model once. Call before pumping the
/// skinned_animation scene.
Future<void> loadSmokeModels() async {
  _skinnedModel ??= await Node.fromGlbAsset('assets_src/two_triangles.glb');
}

/// The skinned and morphed model preloaded by [loadMorphSkinnedModel], the
/// same model at rest weights beside it as the reference, and an unskinned
/// copy at the same weights.
Node? _morphSkinnedModel;
Node? _morphSkinnedRest;
Node? _morphUnskinnedModel;

/// Imports the synthetic skinned and morphed GLB and pins its morph weights.
/// The bytes are built in code (see `synthetic_morph_glb.dart`), so the scene
/// needs no committed fixture. The clone keeps every weight at zero, so both
/// copies share one geometry and differ only by the morph blend.
Future<void> loadMorphSkinnedModel() async {
  if (_morphSkinnedModel != null) return;
  final model = await Node.fromGlbBytes(buildMorphSkinnedGlb());
  final rest = model.clone();
  rest.meshNodes.first.setMorphWeights(const [0.0, 0.0, 0.0]);
  final meshNode = model.meshNodes.first;
  meshNode.setMorphWeights(kMorphSkinnedWeights);
  final geometry = meshNode.mesh!.primitives.first.geometry;
  if (geometry is! MorphedSkinnedGeometry || !geometry.usesGpuMorphing) {
    throw StateError(
      'morph_skinned expects GPU-morphed skinned geometry, got '
      '${geometry.runtimeType}',
    );
  }
  final unskinned = await Node.fromGlbBytes(
    buildMorphSkinnedGlb(skinned: false),
  );
  final unskinnedMesh = unskinned.meshNodes.first;
  unskinnedMesh.setMorphWeights(kMorphSkinnedWeights);
  final unskinnedGeometry = unskinnedMesh.mesh!.primitives.first.geometry;
  if (unskinnedGeometry is! MorphedUnskinnedGeometry ||
      !unskinnedGeometry.usesGpuMorphing) {
    throw StateError(
      'morph_skinned expects GPU-morphed unskinned geometry, got '
      '${unskinnedGeometry.runtimeType}',
    );
  }
  _morphSkinnedRest = rest;
  _morphSkinnedModel = model;
  _morphUnskinnedModel = unskinned;
}

/// The skinned tube whose weights sum to 0.98, for the skinned_weight_sum
/// scene. Its targets stay at rest, so only the skin deforms it.
Node? _weightSumModel;

Future<void> loadWeightSumModel() async {
  _weightSumModel ??= await Node.fromGlbBytes(
    buildMorphSkinnedGlb(weightSum: 0.98),
  );
}

/// A 64x64 PNG, a one-texel black and white checkerboard, uploaded through
/// the encoded-image path by [loadMipChecker]. Every level above the base
/// averages to one flat gray, so a minified sample shows which light the
/// chain was built in.
const String _kMipCheckerPng =
    'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAAb0lEQVR42u3SsQ0AMBCEsNt/abJH3hU1'
    'kle1ravd5fmqEUAAAQQQQAABBBBAAAEEEEAAAQQQQAABBBBAAAEEEEAAAQQQQAABBBBAAAEEEEAAAQQQ'
    'QAABBBBAAAEEEEAAAQQQQAABBBBAAAEEEPBBH0+m2kofJeShAAAAAElFTkSuQmCC';

Texture2D? _mipChecker;

/// Decodes and uploads the checkerboard once, on whatever path the backend
/// has for encoded images. Call before pumping the texture_mips scene.
Future<void> loadMipChecker() async {
  _mipChecker ??= await Texture2D.fromEncodedBytes(
    base64Decode(_kMipCheckerPng),
  );
}

/// The Draco-compressed KTX2-textured quads preloaded by [loadBasisuTextures].
Node? _basisuQuads;

/// The texture the build hook cooked to ETC1S.
TextureSource? _etc1sCooked;

/// Loads the basisu_textures scene's quads and cooked texture once.
Future<void> loadBasisuTextures() async {
  _basisuQuads ??= await Node.fromGlbAsset('assets/basisu_quads_draco.glb');
  _etc1sCooked ??= await loadTexture('assets/etc1s_cooked.png');
}

/// The ETC1S KTX2 fixtures, by asset name.
final Map<String, Uint8List> _etc1sFixtures = {};

/// Loads the ETC1S fixtures once. Call before [buildEtc1sUploadScene].
Future<void> loadEtc1sFixtures() async {
  for (final name in ['etc1s_srgb_mips_64', 'etc1s_features_rgba_64']) {
    if (_etc1sFixtures.containsKey(name)) continue;
    final data = await rootBundle.load('assets/$name.ktx2');
    _etc1sFixtures[name] = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
  }
}

/// One unlit quad showing fixture [name]'s base level uploaded as [upload],
/// sampled nearest, or null when the device cannot sample that format.
({Scene scene, Camera camera})? buildEtc1sUploadScene(
  String name,
  StandardKtx2Upload upload,
) {
  // Offer only the requested format's family, so the loader picks it.
  final family = switch (upload) {
    StandardKtx2Upload.etc2Rgb ||
    StandardKtx2Upload.etc2Rgba => gpu_shim.TextureCompressionFamily.etc2,
    StandardKtx2Upload.bc1 ||
    StandardKtx2Upload.bc3 => gpu_shim.TextureCompressionFamily.bc,
    _ => null,
  };
  if (family != null &&
      !gpu_shim.gpuContext.supportsTextureCompression(family)) {
    return null;
  }
  final CompressionSupport support = [?family];
  final decoded = decodeStandardKtx2ForUpload(
    (bytes: _etc1sFixtures[name]!, content: TextureContent.color),
    mips: false,
    support: support,
  );
  if (decoded.error != null || decoded.upload != upload) {
    throw StateError(
      '$name decoded to ${decoded.upload} (${decoded.error}), not $upload',
    );
  }
  final texture = uploadStandardKtx2(decoded);
  final material = UnlitMaterial()
    ..baseColorTexture = GpuTextureSource(
      texture,
      sampler: gpu.SamplerOptions(
        minFilter: gpu.MinMagFilter.nearest,
        magFilter: gpu.MinMagFilter.nearest,
        mipFilter: gpu.MipFilter.nearest,
        widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
        heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
      ),
    )
    // Unmirror u, so frames read like the source image.
    ..baseColorTextureTransform = TextureTransform(
      offset: vm.Vector2(1, 0),
      scale: vm.Vector2(-1, 1),
    );
  final scene = Scene();
  scene.add(
    Node(mesh: Mesh(PlaneGeometry(width: 1.8, depth: 1.8), material))
      ..localTransform = vm.Matrix4.rotationX(math.pi / 2),
  );
  return (
    scene: scene,
    camera: PerspectiveCamera(
      position: vm.Vector3(0, 0, 2.2),
      target: vm.Vector3.zero(),
    ),
  );
}

/// A flat NxN grid in the XZ plane carrying a per-vertex `phase` custom
/// attribute, for the custom-material scene.
MeshGeometry _phaseGrid() {
  const n = 24; // cells per side; (n + 1)^2 vertices
  const size = 2.2;
  final vertexCount = (n + 1) * (n + 1);
  final positions = Float32List(vertexCount * 3);
  final phase = Float32List(vertexCount);
  var v = 0;
  for (var r = 0; r <= n; r++) {
    for (var c = 0; c <= n; c++) {
      positions[v * 3] = (c / n - 0.5) * size;
      positions[v * 3 + 2] = (r / n - 0.5) * size;
      phase[v] = (r + c) * 0.6;
      v++;
    }
  }
  final indices = <int>[];
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      final i0 = r * (n + 1) + c;
      final i2 = i0 + (n + 1);
      indices.addAll([i0, i2, i0 + 1, i0 + 1, i2, i2 + 1]);
    }
  }
  // TODO(gles-swiftshader): the x86_64 SwiftShader GLES stack the Android
  // emulator uses (the CI android_gles job) mis-reads this custom vertex
  // attribute, so the material renders colorless (depth-only) there. It is
  // correct on every other backend: Metal, Vulkan, llvmpipe and ANGLE GLES,
  // WebGL2, and arm64 SwiftShader. Widening the attribute to a vec4 did not
  // help. Investigate the Impeller GLES custom-attribute path and file upstream
  // against SwiftShader if the fault is there.
  return MeshGeometry.fromArrays(positions: positions, indices: indices)
    ..setCustomAttribute('phase', phase, components: 1);
}

/// Outlines depth and normal edges from the engine's geometry buffers.
class _ViewEdgesPass extends CustomRenderPass {
  @override
  String get name => 'view_edges';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  Set<RenderInput> get inputs => const {RenderInput.normals};

  @override
  void execute(RenderPassContext context) {
    final depth = context.sceneDepthLinear;
    if (depth == null) return;
    context.applyShader(
      _rawPairLibrary!['ViewEdgesFragment']!,
      textures: {'input_depth': depth},
      samplers: {
        'input_depth': gpu.SamplerOptions(
          minFilter: gpu.MinMagFilter.nearest,
          magFilter: gpu.MinMagFilter.nearest,
        ),
      },
      uniforms: {'PostCameraInfo': context.cameraInfo},
      frameInfo: true,
    );
  }
}

/// Paints a color ramp over what the velocity buffer says moved right.
class _ViewVelocityPass extends CustomRenderPass {
  @override
  String get name => 'view_velocity';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  Set<RenderInput> get inputs => const {RenderInput.velocity};

  @override
  void execute(RenderPassContext context) {
    final velocity = context.velocityTexture;
    if (velocity == null) return;
    context.applyShader(
      _rawPairLibrary!['ViewVelocityFragment']!,
      textures: {'input_velocity': velocity},
      samplers: {
        'input_velocity': gpu.SamplerOptions(
          minFilter: gpu.MinMagFilter.nearest,
          magFilter: gpu.MinMagFilter.nearest,
        ),
      },
    );
  }
}

/// Moves [material]'s `slide` parameter on by a fixed step each tick.
class _SlideEachTick extends Component {
  _SlideEachTick(this.material);

  final FmatMaterial material;
  double _slide = 0;

  @override
  void update(double deltaSeconds) {
    material.parameters.setFloat('slide', _slide += 0.02);
  }
}

class _NormalsProbePass extends CustomRenderPass {
  @override
  String get name => 'normals_probe';

  @override
  RenderStage get stage => RenderStage.afterScene;

  @override
  Set<RenderInput> get inputs => const {RenderInput.normals};

  @override
  void execute(RenderPassContext context) {}
}

/// A square of half-width [half] facing the camera at depth [z], colored by
/// [corners] (one RGBA per corner). Both windings are indexed so culling
/// never hides it.
Node _depthBiasQuad(
  Geometry geometry,
  double half,
  double z,
  UnlitMaterial material, {
  List<List<double>> corners = const [
    [1, 1, 1, 1],
    [1, 1, 1, 1],
    [1, 1, 1, 1],
    [1, 1, 1, 1],
  ],
}) {
  const positions = [(-1, -1), (1, -1), (1, 1), (-1, 1)];
  final vertices = Float32List(4 * 18);
  for (var i = 0; i < 4; i++) {
    final (x, y) = positions[i];
    vertices.setAll(i * 18, [
      x * half, y * half, 0, 0, 0, -1, //
      (x + 1) / 2, (y + 1) / 2, 0, 0, ...corners[i], 0, 0, 0, 0,
    ]);
  }
  geometry.uploadVertexData(
    vertices,
    4,
    Uint16List.fromList([0, 1, 2, 0, 2, 3, 0, 2, 1, 0, 3, 2]),
  );
  return Node(mesh: Mesh(geometry, material))
    ..localTransform = vm.Matrix4.translation(vm.Vector3(0, 0, z));
}

UnlitMaterial _depthBiasMaterial(vm.Vector4 color, {double depthBias = 0}) =>
    UnlitMaterial()
      ..baseColorFactor = color
      ..alphaMode = color.w < 1 ? AlphaMode.blend : AlphaMode.opaque
      ..doubleSided = true
      ..depthBias = depthBias;

/// The smoke scene set. Mostly procedural for determinism; the final scenes
/// exercise a custom `.fmat` material compiled by the build hook.
/// A cube of half extent [half] in the packed format `packed_vertex.vert`
/// reads: float positions in one stream and, in another, one code per vertex,
/// the face index plus eight times [palette]. A [worldCenter] bakes the cube
/// there in world space ([VertexSpace.world]), and [bindsModelTransform] false
/// drops the instance record from its color layout, as `packed_vertex_world.vert`
/// reads it.
UnskinnedGeometry _packedBox(
  double half,
  int palette, {
  vm.Vector3? worldCenter,
  bool bindsModelTransform = true,
}) {
  final center = worldCenter ?? vm.Vector3.zero();
  final positions = Float32List(24 * 3);
  final codes = Float32List(24);
  final indices = Uint16List(36);
  var v = 0;
  var i = 0;
  for (final axis in [0, 1, 2]) {
    for (final sign in [1.0, -1.0]) {
      final u = (axis + 1) % 3;
      final w = (axis + 2) % 3;
      final face = axis * 2 + (sign > 0 ? 0 : 1);
      final first = v;
      for (final (a, b) in [
        (-1.0, -1.0),
        (1.0, -1.0),
        (1.0, 1.0),
        (-1.0, 1.0),
      ]) {
        final p = [center.x, center.y, center.z]
          ..[axis] += sign * half
          ..[u] += a * half
          ..[w] += b * half;
        positions.setAll(v * 3, p);
        codes[v++] = (face + palette * 8).toDouble();
      }
      // Counter-clockwise seen from outside along the face normal.
      for (final corner in sign < 0 ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3]) {
        indices[i++] = first + corner;
      }
    }
  }
  final geometry = UnskinnedGeometry()
    ..vertexSpace = worldCenter == null ? VertexSpace.model : VertexSpace.world
    ..setVertexLayout(
      VertexLayoutDescriptor(
        buffers: [
          const VertexBufferDescriptor(
            strideInBytes: 12,
            attributes: [
              VertexAttributeDescriptor(
                name: 'position',
                format: gpu.VertexFormat.float32x3,
              ),
            ],
          ),
          const VertexBufferDescriptor(
            strideInBytes: 4,
            attributes: [
              VertexAttributeDescriptor(
                name: 'packed_face',
                format: gpu.VertexFormat.float32,
              ),
            ],
          ),
          // The engine's 80-byte instance record: the model transform columns
          // and the instance color.
          if (bindsModelTransform)
            const VertexBufferDescriptor(
              strideInBytes: 80,
              stepMode: gpu.VertexStepMode.instance,
              attributes: [
                VertexAttributeDescriptor(
                  name: 'model_transform_0',
                  format: gpu.VertexFormat.float32x4,
                ),
                VertexAttributeDescriptor(
                  name: 'model_transform_1',
                  format: gpu.VertexFormat.float32x4,
                  offsetInBytes: 16,
                ),
                VertexAttributeDescriptor(
                  name: 'model_transform_2',
                  format: gpu.VertexFormat.float32x4,
                  offsetInBytes: 32,
                ),
                VertexAttributeDescriptor(
                  name: 'model_transform_3',
                  format: gpu.VertexFormat.float32x4,
                  offsetInBytes: 48,
                ),
                VertexAttributeDescriptor(
                  name: 'instance_color',
                  format: gpu.VertexFormat.float32x4,
                  offsetInBytes: 64,
                ),
              ],
            ),
        ],
      ),
      bindsModelTransform: bindsModelTransform,
    )
    ..uploadVertexStreams([positions, codes], 24, indices: indices)
    ..setLocalBounds(
      vm.Aabb3.minMax(
        center - vm.Vector3.all(half),
        center + vm.Vector3.all(half),
      ),
      vm.Sphere.centerRadius(center, half * math.sqrt(3)),
    );
  return geometry;
}

/// The two eyes of a headset-like pair around [head], as camera nodes the way
/// an XR rig places them: 64 mm apart along the head's right axis, each lens
/// wider away from the nose (50 degrees out, 40 degrees in, 64 degrees up and
/// down). The head node's transform inverts the head camera's view matrix,
/// so the eyes inherit its orientation exactly.
({Camera left, Camera right}) _stereoEyes(Camera head) {
  const ipd = 0.064;
  const outer = 50 * vm.degrees2Radians;
  const inner = 40 * vm.degrees2Radians;
  // Tall enough that a half-width capture shows the lens unsquashed: the
  // frustum's width over its height is one half, like the viewport's.
  const vertical = 63.8 * vm.degrees2Radians;
  // View space looks down +Z and a camera node down its local -Z, so the
  // node's Z axis is the inverted view's reflected.
  final headTransform = vm.Matrix4.inverted(head.getViewMatrix())
    ..scaleByVector3(vm.Vector3(1, 1, -1));
  Camera eye(double x, double left, double right) {
    final node = Node()
      ..localTransform =
          headTransform * vm.Matrix4.translation(vm.Vector3(x, 0, 0));
    node.addComponent(
      CameraComponent(
        projection: OffAxisProjection.fromAngles(
          left: left,
          right: right,
          down: -vertical,
          up: vertical,
          near: 0.1,
          far: 100.0,
        ),
      ),
    );
    return node.getComponent<CameraComponent>()!.toCamera();
  }

  return (
    left: eye(-ipd / 2, -outer, inner),
    right: eye(ipd / 2, -inner, outer),
  );
}

const Rect _leftHalf = Rect.fromLTWH(0, 0, 0.5, 1);
const Rect _rightHalf = Rect.fromLTWH(0.5, 0, 0.5, 1);

/// A ground plane, two blocks, and a shadow-casting sun, lit so both eyes see
/// shadow edges and a horizon.
({Scene scene, Camera camera}) _stereoScene() {
  final scene = Scene()..antiAliasingMode = AntiAliasingMode.none;
  // Lit from behind the camera's left so the pole and block throw their
  // shadows toward the viewer, across the plane both eyes see.
  scene.add(
    _directionalLightNode(
      vm.Vector3(0.55, -1.0, 0.3),
      DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
    ),
  );
  final material = PhysicallyBasedMaterial()
    ..baseColorFactor = vm.Vector4(0.75, 0.74, 0.70, 1.0)
    ..metallicFactor = 0.0
    ..roughnessFactor = 0.9
    ..vertexColorWeight = 0.0;
  scene.add(Node(mesh: Mesh(PlaneGeometry(width: 4.0, depth: 3.2), material)));
  scene.add(
    Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.16, 2.2, 0.16)), material))
      ..localTransform = vm.Matrix4.translation(vm.Vector3(-0.5, 1.1, 0.2)),
  );
  scene.add(
    Node(
      mesh: Mesh(
        CuboidGeometry(vm.Vector3(1.1, 0.12, 0.8)),
        PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(0.85, 0.30, 0.20, 1.0)
          ..roughnessFactor = 0.5
          ..vertexColorWeight = 0.0,
      ),
    )..localTransform = vm.Matrix4.translation(vm.Vector3(0.7, 0.1, -0.4)),
  );
  return (scene: scene, camera: _shadowCamera());
}

// The texture an external-target scene renders into, kept across frames the
// way a runtime keeps its swapchain.
gpu.Texture? _externalPairTexture;

// Renders [views] into one caller-owned texture the size of the capture and
// draws it onto the canvas, the way an XR runtime consumes a frame.
void _paintThroughExternalTarget(
  Scene scene,
  Canvas canvas,
  Size size,
  List<RenderView> Function(ExternalRenderTarget target) views,
) {
  final dpr =
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0;
  final width = (size.width * dpr).round();
  final height = (size.height * dpr).round();
  var texture = _externalPairTexture;
  if (texture == null || texture.width != width || texture.height != height) {
    texture = _externalPairTexture = gpu_shim.gpuContext.createTexture(
      gpu_shim.StorageMode.devicePrivate,
      width,
      height,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
  }
  final target = ExternalRenderTarget.texture(texture);
  scene.renderViewsToTargets([RenderViewGroup(views(target))], pixelRatio: dpr);
  canvas.drawImageRect(
    texture.asImage(),
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.medium,
  );
}

/// The eyes an XR rig would place around [head], for tests that render a
/// scene in stereo.
({Camera left, Camera right}) stereoEyes(Camera head) => _stereoEyes(head);

/// The stereo scene with its two eyes, for the external-target comparison
/// test.
({Scene scene, Camera left, Camera right}) buildStereoPairScene() {
  final built = _stereoScene();
  final eyes = _stereoEyes(built.camera);
  return (scene: built.scene, left: eyes.left, right: eyes.right);
}

/// Loads the compute shaders the traced irradiance feed needs, and builds its
/// mesh hierarchies on the frame that asks, so the trace sees the whole room
/// from its first frame rather than whenever a background build lands.
Future<void> loadTracedGi() async {
  // ignore: invalid_use_of_visible_for_testing_member
  giBuildOnIsolate = false;
  await Scene.preload(compute: true);
}

({Scene scene, Camera camera}) _irradianceRoom(
  IrradianceFieldReceiver receiver, {
  IrradianceFeed feed = IrradianceFeed.screenSpace,
}) {
  final scene = Scene();
  // Nearly no environment light, so the colored term is the field's.
  scene.environmentIntensity = 0.02;
  scene.exposure = 1.3;
  scene.globalIllumination
    ..enabled = true
    ..volumeMode = IrradianceVolumeMode.fitScene
    ..resolution = vm.Vector3(10, 6, 10)
    ..intensity = 1.0
    ..hysteresis = 0.85
    ..visibility = 0.5
    ..injectionResolution = IrradianceInjectionResolution.quarter
    ..feed = feed
    ..receiver = receiver;
  scene.add(
    _directionalLightNode(
      vm.Vector3(0.1, -0.85, -0.5),
      DirectionalLight(intensity: 1.6),
    ),
  );
  PhysicallyBasedMaterial matte(
    double r,
    double g,
    double b, {
    vm.Vector4? emissive,
  }) => PhysicallyBasedMaterial()
    ..baseColorFactor = vm.Vector4(r, g, b, 1.0)
    ..emissiveFactor = emissive ?? vm.Vector4.zero()
    ..metallicFactor = 0.0
    ..roughnessFactor = 0.95
    ..vertexColorWeight = 0.0;
  final white = matte(0.85, 0.85, 0.85);
  void box(vm.Vector3 size, vm.Vector3 at, PhysicallyBasedMaterial m) {
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(size), m))
        ..localTransform = vm.Matrix4.translation(at),
    );
  }

  // The back wall spans the full outer width and the side walls stop at
  // its front face, so the walls abut rather than overlap. Overlapping
  // corners would put two tops in one plane, which flicker (z-fighting)
  // and resolve differently from one depth setup to the next.
  box(vm.Vector3(3.4, 0.3, 3.4), vm.Vector3(0, -0.15, 0), white);
  box(vm.Vector3(3.6, 2.0, 0.3), vm.Vector3(0, 1.0, -1.65), white);
  box(
    vm.Vector3(0.3, 2.0, 3.2),
    vm.Vector3(-1.65, 1.0, 0.1),
    matte(0.02, 0.02, 0.02, emissive: vm.Vector4(14.0, 0.45, 0.3, 1.0)),
  );
  box(
    vm.Vector3(0.3, 2.0, 3.2),
    vm.Vector3(1.65, 1.0, 0.1),
    matte(0.02, 0.02, 0.02, emissive: vm.Vector4(0.15, 4.0, 0.28, 1.0)),
  );
  box(vm.Vector3(0.7, 1.1, 1.1), vm.Vector3(0, 0.55, -0.2), white);
  return (
    scene: scene,
    camera: PerspectiveCamera(
      position: vm.Vector3(0, 2.4, 4.9),
      target: vm.Vector3(0, 0.35, 0),
    ),
  );
}

// The scene webxr_emulated_pair rendered, and the frame it drew.
({Scene scene, Camera camera})? _emulatedScene;
ui.Image? _emulatedImage;

// Renders the stereo scene through an emulated session and keeps the frame
// as an image. The session ends here, so the scenes after this one do not
// render under it.
Future<void> _renderEmulatedXr() async {
  final built = _emulatedScene = _stereoScene();
  final session = await emulatedXrSession();
  try {
    final frame = await renderEmulatedFrames(built.scene, session);
    _emulatedImage?.dispose();
    _emulatedImage = frame.target!.color.asImage();
  } finally {
    await endEmulatedXrSession(session);
  }
}

/// The stereo scene on its own, for the emulated-session comparison test.
Scene buildEmulatedXrScene() => _stereoScene().scene;

void _drawImage(Canvas canvas, Size size, ui.Image image) {
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.medium,
  );
}

/// Whether this web build renders through the WebGPU backend.
const bool _webGpuBackend = bool.fromEnvironment('flutter_scene.webgpu');
FontCollection? _sceneTextFonts;
FmatMaterial? _textBandsMaterial;

/// Loads the synthetic font the scene_text scene draws and its custom text
/// material.
Future<void> loadSceneText() async {
  await Scene.preload(canvas: true);
  if (_sceneTextFonts != null) return;
  Future<Uint8List> font(String name) async {
    final data = await rootBundle.load('assets/fonts/$name');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  final text = await font('scene_text_test.ttf');
  final color = await font('color/scene_text_color_colrv1.ttf');
  _textBandsMaterial = await loadFmatMaterial('assets/text_material.fmat');
  _sceneTextFonts = FontCollection()
    ..add(text)
    ..add(color, family: 'Color');
}

gpu_shim.Texture? _quadrantTexture;

/// A 16 by 16 texture in four colored quadrants (red top left, green top
/// right, blue bottom left, yellow bottom right) inside a dark border, so a
/// flip or turn shows.
gpu_shim.Texture _quadrants() {
  final existing = _quadrantTexture;
  if (existing != null) return existing;
  const size = 16;
  final pixels = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final border = x == 0 || y == 0 || x == size - 1 || y == size - 1;
      final top = y < size / 2;
      final left = x < size / 2;
      final rgb = border
          ? const [30, 30, 30]
          : top
          ? (left ? const [220, 40, 40] : const [40, 200, 60])
          : (left ? const [40, 80, 230] : const [240, 210, 40]);
      final o = (y * size + x) * 4;
      pixels
        ..[o] = rgb[0]
        ..[o + 1] = rgb[1]
        ..[o + 2] = rgb[2]
        ..[o + 3] = 255;
    }
  }
  final texture = gpu_shim.gpuContext.createTexture(
    gpu_shim.StorageMode.hostVisible,
    size,
    size,
    format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
  );
  texture.overwrite(ByteData.sublistView(pixels));
  return _quadrantTexture = texture;
}

const _bandsSource = FmatSource<_BandsFeature>('assets/canvas_bands.fmat');

extension type const _BandsFeature._(String name) implements FmatFeature {
  static const inverted = _BandsFeature._('inverted');
}

final _invertedBands = Material2D.define(
  _bandsSource,
  features: const {_BandsFeature.inverted},
);

Material2D? _canvasBands;
Material2D? _canvasBandsInverted;
Material2D? _canvasBandsFine;

/// Loads the 2D materials the canvas material scene draws with.
Future<void> _loadCanvasMaterials() async {
  await Scene.preload(canvas: true);
  await loadSceneText();
  _canvasBands ??= await loadFmatMaterial2D('assets/canvas_bands.fmat');
  _canvasBandsInverted ??= await Material2D.load(_invertedBands);
  _canvasBandsFine ??= await loadFmatMaterial2D('assets/canvas_bands.fmat')
    ..parameters.setFloat('bands', 9.0)
    ..parameters.setVec4('band_color', vm.Vector4(0.3, 1.0, 0.5, 1.0));
}

/// A 2D material whose `.fmat` is built for quads alone, which paints what
/// it draws magenta.
Future<Material2D> loadSpritesOnlyCanvasMaterial() =>
    loadFmatMaterial2D('assets/canvas_sprites_only.fmat');

/// What [buildCanvasMaterialProbe] draws, one for each family of 2D draw
/// record a material has shaders for.
enum CanvasProbeContent {
  /// A textured sprite.
  sprite,

  /// Analytic shapes, a line, a gradient and filled paths.
  shapes,

  /// Text from glyph curves, with a color glyph run.
  text,
}

/// One 2D drawable and a material for it, for the probe that compares it
/// drawn with and without the material. Not part of [kSmokeScenes].
///
/// With [world] the drawable is on a cut out, scene-referred layer standing
/// over a ground plane under a shadow-casting light, seen through [camera],
/// so the material also draws the layer's depth and shadow. Otherwise it is
/// on the overlay under a 2D camera.
Future<
  ({
    Scene scene,
    Camera? camera,
    void Function(Material2D? material) setMaterial,
    void Function(String name, Object value) setInstanceAttribute,
    Material2D material,
  })
>
buildCanvasMaterialProbe({
  bool world = false,
  CanvasProbeContent content = CanvasProbeContent.sprite,
  String materialAsset = 'assets/canvas_bands.fmat',
}) async {
  await Scene.preload(canvas: true);
  if (content == CanvasProbeContent.text) await loadSceneText();
  final material = await loadFmatMaterial2D(materialAsset);
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..toneMapping = ToneMappingMode.linear;
  final Node2D node;
  final void Function(Material2D?) setMaterial;
  // Sets one of the drawable's per-item values for its material.
  final void Function(String, Object) setInstanceAttribute;
  switch (content) {
    case CanvasProbeContent.sprite:
      node = _sprite2D(x: 0.1, y: -0.05, size: 2.2, rotation: 0.3)
        ..modulate.setValues(0.9, 1, 0.8, 0.85);
      final sprite = node.getComponent<Sprite2D>()!;
      setMaterial = (value) => sprite.material = value;
      setInstanceAttribute = sprite.setInstanceAttribute;
    case CanvasProbeContent.shapes:
      final gradient = CanvasGradient.linear(
        vm.Vector2(-110, 20),
        vm.Vector2(-20, 110),
        const [Rgba.fromArgb32(0xFFFFFFFF), Rgba.fromArgb32(0xFF2050E0)],
      );
      final star = CanvasPath()
        ..moveTo(65, 15)
        ..lineTo(80, 55)
        ..lineTo(120, 60)
        ..lineTo(88, 82)
        ..lineTo(100, 120)
        ..lineTo(65, 96)
        ..lineTo(30, 120)
        ..lineTo(42, 82)
        ..lineTo(10, 60)
        ..lineTo(50, 55)
        ..close();
      final drawn = DrawList2DComponent(
        onDraw: (list) => list
          ..drawCircle(
            vm.Vector2(-65, -65),
            45,
            const Rgba.fromArgb32(0xFFE03020),
          )
          ..drawRRect(
            RRect2D.fromRectAndRadius(
              const Rect2D.fromLTRB(15, -110, 115, -20),
              18,
            ),
            const Rgba.fromArgb32(0xFF20C040),
            strokeWidth: 10,
          )
          ..drawLine(
            vm.Vector2(-120, 0),
            vm.Vector2(120, 0),
            const Rgba.fromArgb32(0xFFFFFFFF),
            width: 6,
          )
          ..drawRect(
            const Rect2D.fromLTRB(-110, 20, -20, 110),
            const Rgba.fromArgb32(0xFFFFFFFF),
            gradient: gradient,
            antiAlias: true,
          )
          ..drawCanvasPath(star, const Rgba.fromArgb32(0xFFE0C020)),
      );
      node = Node2D(position: vm.Vector2(0.05, 0), rotation: 0.2)
        ..addComponent(drawn);
      setMaterial = (value) => drawn.material = value;
      setInstanceAttribute = drawn.setInstanceAttribute;
    case CanvasProbeContent.text:
      final text = Text2D(
        TextLayout(_sceneTextFonts!, [
          StyledText('AVA', const TextRunStyle(size: 110, color: 0xFFFFFFFF)),
          StyledText(
            'A',
            const TextRunStyle(family: 'Color', size: 110, color: 0xFF20C060),
          ),
        ]),
      );
      node = Node2D(rotation: 0.1)..addComponent(text);
      setMaterial = (value) => text.material = value;
      setInstanceAttribute = text.setInstanceAttribute;
  }
  Camera? camera;
  if (world) {
    scene.directionalLight = DirectionalLight(
      direction: vm.Vector3(-0.4, -1.0, -0.6),
      castsShadow: true,
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 8, depth: 8),
          PhysicallyBasedMaterial()..roughnessFactor = 0.9,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0, -1.3, 0)),
    );
    scene.add(
      Node()
        ..addComponent(
          CanvasLayer(
            space: CanvasSpace.world,
            sceneReferred: true,
            alphaMode: AlphaMode.mask,
          ),
        )
        ..add(node),
    );
    camera = PerspectiveCamera(
      position: vm.Vector3(1.5, 1.2, 4.5),
      target: vm.Vector3.zero(),
    );
  } else {
    scene.add(Node2D()..addComponent(Camera2D()));
    scene.add(node);
  }
  return (
    scene: scene,
    camera: camera,
    setMaterial: setMaterial,
    setInstanceAttribute: setInstanceAttribute,
    material: material,
  );
}

/// A sprite of the quadrant texture on a new 2D node.
/// A plain sprite, then three with the banded material at 2, 4 and 6 bands,
/// for the probe of a 2D material's per-item values. Not part of
/// [kSmokeScenes].
///
/// With [byItem] the three share one material and each carries its band
/// count as a per-item value, so they batch into one draw. Otherwise each
/// has a material of its own with the count as a parameter.
Future<Scene> buildCanvasItemBatchProbe({required bool byItem}) async {
  await Scene.preload(canvas: true);
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..toneMapping = ToneMappingMode.linear
    ..add(Node2D()..addComponent(Camera2D()))
    // Ahead of the others in the records, so their values do not start at
    // the first slot.
    ..add(_sprite2D(x: -1.5, y: 0.9, size: 0.8));
  final color = vm.Vector4(1.0, 0.85, 0.2, 1.0);
  final shared = byItem
      ? await loadFmatMaterial2D('assets/canvas_items.fmat')
      : null;
  for (final (i, bands) in const [2.0, 4.0, 6.0].indexed) {
    final node = _sprite2D(x: -1.2 + 1.2 * i, y: -0.2, size: 1.0);
    final sprite = node.getComponent<Sprite2D>()!;
    if (shared != null) {
      sprite
        ..material = shared
        ..setInstanceAttribute('item_bands', bands)
        ..setInstanceAttribute('item_color', color);
    } else {
      sprite.material = await loadFmatMaterial2D('assets/canvas_items.fmat')
        ..parameters.setFloat('bands', bands)
        ..parameters.setVec4('band_color', color);
    }
    scene.add(node);
  }
  return scene;
}

Node2D _sprite2D({
  required double x,
  required double y,
  double size = 0.6,
  double rotation = 0,
  int z = 0,
  vm.Vector4? color,
  bool flipX = false,
  CanvasFilter filter = CanvasFilter.linear,
}) => Node2D(position: vm.Vector2(x, y), rotation: rotation)
  ..zIndex = z
  ..addComponent(
    Sprite2D(
      _quadrants(),
      size: vm.Vector2.all(size),
      color: color,
      flipX: flipX,
      filter: filter,
    ),
  );

// The stylized materials, made in the scene's preload so their shaders have
// loaded before the first frame.
List<FmatMaterial>? _stylizedMaterials;

// A square texture whose pixel at (x, y) is [color]'s 8 bit sRGB triple.
gpu.Texture _proceduralTexture(
  int width,
  int height,
  List<int> Function(int x, int y) color,
) {
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final rgb = color(x, y);
      final o = (y * width + x) * 4;
      pixels
        ..[o] = rgb[0]
        ..[o + 1] = rgb[1]
        ..[o + 2] = rgb[2]
        ..[o + 3] = 255;
    }
  }
  final texture = gpu_shim.gpuContext.createTexture(
    gpu_shim.StorageMode.hostVisible,
    width,
    height,
    format: gpu_shim.PixelFormat.r8g8b8a8UNormInt,
  );
  texture.overwrite(ByteData.sublistView(pixels));
  return texture;
}

// A material capture of a glossy teal ball lit from the upper left.
gpu.Texture _matcapTexture() => _proceduralTexture(64, 64, (x, y) {
  final u = (x + 0.5) / 32 - 1;
  final v = 1 - (y + 0.5) / 32;
  final r2 = u * u + v * v;
  if (r2 > 1) return const [10, 30, 40];
  final z = math.sqrt(1 - r2);
  final diffuse = (u * -0.5 + v * 0.6 + z * 0.62).clamp(0.0, 1.0);
  final highlight = math.pow(
    (u * -0.35 + v * 0.45 + z * 0.82).clamp(0.0, 1.0),
    40,
  );
  int channel(double base) =>
      ((base * (0.15 + 0.85 * diffuse) + highlight) * 255)
          .clamp(0, 255)
          .round();
  return [channel(0.1), channel(0.75), channel(0.7)];
});

// A three tone ramp that tints its shadow tone blue.
gpu.Texture _toonRampTexture() => _proceduralTexture(64, 1, (x, _) {
  if (x < 28) return const [70, 60, 130];
  if (x < 44) return const [190, 150, 170];
  return const [255, 250, 235];
});

Future<void> _loadStylizedMaterials() async {
  final materials = <FmatMaterial>[
    ToonMaterial(
      baseColor: const Rgba(0.9, 0.35, 0.2),
      bandCount: 3,
      specularColor: Rgba.white,
      rimColor: const Rgba(0.4, 0.6, 1.0),
      rimStrength: 0.6,
    ),
    ToonOutlineMaterial(width: 0.012),
    ToonMaterial(
      baseColor: const Rgba(0.95, 0.85, 0.5),
      rampTexture: _toonRampTexture(),
    ),
    MatcapMaterial(texture: _matcapTexture()),
    NormalDebugMaterial(),
    DepthDebugMaterial(near: 4.7, far: 6.0),
  ];
  await Future.wait([for (final material in materials) material.whenLoaded]);
  _stylizedMaterials = materials;
}

// The scenes of the stylized effects grid, one effect each, row by row. The
// middle one has none and is the scene the smoke test follows.
List<Scene>? _effectTileScenes;

Scene _effectTileScene(PostEffect? effect) {
  final scene = Scene();
  scene.add(_cuboid(vm.Vector4(0.85, 0.45, 0.2, 1.0), 0.1, 0.5));
  scene.add(
    _directionalLightNode(
      vm.Vector3(-0.4, -1.0, -0.5),
      DirectionalLight(intensity: 3.0),
    ),
  );
  if (effect != null) scene.postProcess.customEffects.add(effect);
  return scene;
}

final List<SmokeScene> kSmokeScenes = <SmokeScene>[
  // The stereo scene through an emulated WebXR session: the real runtime,
  // its layer and the presentation path, with the frame drawn onto the
  // canvas. The smoke test compares it with the same pair placed by hand.
  // The runtime draws with the WebGL2 backend only.
  if (kIsWeb && !_webGpuBackend)
    SmokeScene(
      'webxr_emulated_pair',
      () => _emulatedScene!,
      preload: _renderEmulatedXr,
      paint: (scene, head, canvas, size) {
        final image = _emulatedImage;
        if (image != null) _drawImage(canvas, size, image);
      },
    ),
  // Two off-axis eyes in one view group, rendered into one caller-owned
  // texture the way an XR runtime takes a frame, so the frame culls once,
  // renders the shadows once, and copies each eye into its half. The canvas
  // and solo-eye paths are compared against this in the smoke test.
  SmokeScene(
    'stereo_pair',
    _stereoScene,
    fullCoverage: true,
    paint: (scene, head, canvas, size) {
      final eyes = _stereoEyes(head);
      _paintThroughExternalTarget(
        scene,
        canvas,
        size,
        (target) => [
          RenderView(
            camera: eyes.left,
            externalTarget: target,
            viewport: _leftHalf.toRect2D(),
          ),
          RenderView(
            camera: eyes.right,
            externalTarget: target,
            viewport: _rightHalf.toRect2D(),
          ),
        ],
      );
    },
  ),
  // Diffuse-ish PBR under the default studio IBL.
  SmokeScene('pbr_cuboid', () {
    final scene = Scene();
    scene.add(_cuboid(vm.Vector4(0.85, 0.30, 0.20, 1.0), 0.1, 0.5));
    return (scene: scene, camera: _camera());
  }),
  // Exercises the full-layout camera depth prepass requested by a custom
  // normals consumer. The matching plain meshes collapse into one synthetic
  // instanced draw.
  SmokeScene('depth_post', () {
    final scene = Scene();
    scene.depthOfField
      ..enabled = true
      ..focusDistance = 5.0
      ..fStop = 5.6
      ..quality = DepthOfFieldQuality.low;
    scene.addRenderPass(_NormalsProbePass());
    final geometry = CuboidGeometry(vm.Vector3(0.65, 0.65, 0.65));
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.25, 0.65, 0.90, 1.0)
      ..metallicFactor = 0.1
      ..roughnessFactor = 0.5
      ..vertexColorWeight = 0.0;
    for (var i = -1; i <= 1; i++) {
      scene.add(
        Node(mesh: Mesh(geometry, material))
          ..localTransform = vm.Matrix4.translation(
            vm.Vector3(i * 0.85, i.abs() * -0.25, i * -0.2),
          ),
      );
    }
    // Out-of-focus glass in front of the cuboids writes depth through the
    // translucent depth patch, which must keep the opaque depth around it. It
    // sits inside the middle cuboid's silhouette, since glass over the clear
    // color refracts black.
    final glass = PhysicallyBasedMaterial(definition: _glassDefinition)
      ..baseColorFactor = vm.Vector4(0.9, 0.95, 1.0, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.1
      ..transmission = 1.0
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.35, 0.35, 0.35)), glass))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(1.05, 0.7, 1.4)),
    );
    return (scene: scene, camera: _camera());
  }),
  // AO over broad surfaces with contact continuing through both horizontal
  // edges. This catches screen-axis bands and viewport-edge discontinuities.
  SmokeScene('ambient_occlusion_edge', () {
    final scene = Scene();
    _configureAmbientOcclusion(scene);
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.78, 0.76, 0.72, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 8.0, depth: 2.4), material))
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0, 0, -1.0)) *
            vm.Matrix4.rotationX(math.pi * 0.5),
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(8.0, 0.35, 0.35)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, -0.72, -0.82)),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0, 4.0),
        target: vm.Vector3(0, 0, -1.0),
      ),
    );
  }),
  // The ground-truth occlusion method in horizon mode at half resolution,
  // with multi-bounce and the depth mip chain (so a full-resolution prepass
  // is downsampled into the occlusion's base level). A receding side wall
  // and floor crease seen at grazing angles catch stippling from the
  // denoiser, the base-level subsample, and the upsample in the material.
  // The visibility bitmask is covered by the ssgi scene.
  SmokeScene('ambient_occlusion_gtao', () {
    final scene = Scene();
    _configureAmbientOcclusion(scene);
    scene.ambientOcclusion
      ..method = AmbientOcclusionMethod.groundTruth
      ..radius = 0.6
      ..intensity = 1.5
      ..sliceCount = 3
      ..stepsPerSlice = 6
      ..multiBounce = 1.0
      ..halfResolution = true;
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.72, 0.5, 0.34, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 8.0, depth: 2.4), material))
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0, 0, -1.0)) *
            vm.Matrix4.rotationX(math.pi * 0.5),
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(3.0, 0.12, 0.12)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, -0.6, -0.9)),
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.8, 0.8, 0.8)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(-1.6, -0.5, -1.1)),
    );
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 8.0, depth: 5.0), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, -1.2, 1.5)),
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.1, 2.4, 4.4)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(1.0, 0, 1.2)),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0.4, 4.0),
        target: vm.Vector3(0, -0.2, -1.0),
      ),
    );
  }, fullCoverage: true),
  // Screen-space indirect light: a sunlit red wall beside a white floor and
  // cuboid. The bitmask gather must bleed red bounce onto the floor and the
  // cuboid's wall-facing side. Guards the fp16 chain, the sector-delta
  // radiance credit, and the material composite across backends.
  SmokeScene('ssgi', () {
    final scene = Scene();
    scene.environmentIntensity = 0.15;
    scene.ambientOcclusion
      ..enabled = true
      ..method = AmbientOcclusionMethod.groundTruth
      ..radius = 1.4
      ..intensity = 1.0
      ..sliceCount = 3
      ..stepsPerSlice = 6
      ..visibilityBitmask = true
      ..thickness = 0.4
      ..indirectLight = 8.0
      ..halfResolution = false
      ..depthMipChain = true;
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.85, -0.7, 0.25),
        DirectionalLight(intensity: 3.0),
      ),
    );
    final white = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.85, 0.85, 0.85, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    final red = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.9, 0.05, 0.03, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 2.8, depth: 2.2), white)));
    // The red wall stands on the -x side, its sunlit face toward the floor.
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.2, 1.6, 2.2)), red))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(-1.4, 0.8, 0)),
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.7, 0.9, 0.7)), white))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(-0.3, 0.45, 0.2)),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(2.4, 2.3, 3.8),
        target: vm.Vector3(-0.45, 0.35, 0),
      ),
    );
  }),
  // Rect area lights via linearly transformed cosines: a warm wide panel and
  // a cool tall panel over a glossy plane. Guards the LTC atlas tiles, the
  // edge integration, and the stretched panel reflections across backends.
  // The world-space irradiance field, in the rig that makes bounce light
  // unmistakable: a small white room with an emissive red wall on one side
  // and an emissive green wall on the other, a white occluder between them,
  // and a dim key light so the room reads. Every colored texel on the white
  // floor and ceiling arrived through the probe field.
  //
  // The room is deliberately small relative to the probe spacing. Screen-space
  // injection only reaches the eight probes of the cell a surface sits in, so
  // a wall lights the probes within about a cell of it and spreads outward one
  // cell per frame through the scene-color feedback. That near-field reach is
  // what this scene measures; a bake is what fills a large room's interior.
  //
  // The walls are solids thicker than a probe spacing, per the field's content
  // rule.
  SmokeScene(
    'irradiance_field',
    () => _irradianceRoom(IrradianceFieldReceiver.full),
    // The field converges over frames, and its first frame has no scene-color
    // history to gather from. Android renders six, enough for the bounce to
    // show, since a frame takes seconds on its software lanes.
    warmupFrames: 45,
    requiredFrames: 6,
    fixedStep: 1.0 / 60.0,
  ),
  // The same room read through the cheap spherical-harmonic receiver, which
  // has no visibility test, so light reaches past the occluder.
  SmokeScene(
    'irradiance_field_sh',
    () => _irradianceRoom(IrradianceFieldReceiver.sphericalHarmonics),
    warmupFrames: 45,
    requiredFrames: 6,
    fixedStep: 1.0 / 60.0,
  ),
  // The same room fed by the compute trace, so the wall colors cross the
  // room and mix. Rendered only where the device can trace.
  SmokeScene(
    'irradiance_field_traced',
    () => _irradianceRoom(
      IrradianceFieldReceiver.full,
      feed: IrradianceFeed.rayTraced,
    ),
    warmupFrames: 45,
    requiredFrames: 6,
    fixedStep: 1.0 / 60.0,
    preload: loadTracedGi,
    supported: () => IrradianceFeed.rayTraced.isSupported,
  ),
  SmokeScene(
    'taa',
    () {
      final scene = Scene();
      scene.antiAliasingMode = AntiAliasingMode.taa;
      scene.temporalAntiAliasing
        ..sharpness = 0.4
        ..jitterScale = 1.0;
      // The near-neutral studio, not the default sky, so the sphere's rim
      // reflects nothing blue and the hue check below holds on every
      // backend.
      scene.environment = EnvironmentMap.studio();
      scene.environmentIntensity = 0.4;
      final sphere = SphereGeometry(radius: 1.0);
      final shiny = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(0.9, 0.2, 0.2, 1.0)
        ..metallicFactor = 0.9
        ..roughnessFactor = 0.1;
      scene.add(Node(mesh: Mesh(sphere, shiny)));
      // Thin orange slats far brighter than the bright neutral wall behind
      // them: sharpening and history clipping on linear HDR used to push the
      // wall pixels between them off hue (bluer than red, which nothing
      // here can be).
      final wall = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(0.6, 0.6, 0.6, 1.0)
        ..roughnessFactor = 0.8
        ..emissiveFactor = vm.Vector4(1.5, 1.5, 1.5, 1);
      scene.add(
        Node(
          mesh: Mesh(CuboidGeometry(vm.Vector3(14, 12, 0.1)), wall),
          localTransform: vm.Matrix4.translation(vm.Vector3(0, 0, -1.6)),
        ),
      );
      final hot = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(0.1, 0.1, 0.1, 1.0)
        ..emissiveFactor = vm.Vector4(40, 16, 3, 1);
      final slat = CuboidGeometry(vm.Vector3(0.022, 6, 0.022));
      // Few enough that their sub-pixel edges, which rasterize differently
      // across GPU stacks, stay inside the parity tolerance.
      for (var i = -8; i <= 8; i++) {
        scene.add(
          Node(
            mesh: Mesh(slat, hot),
            localTransform: vm.Matrix4.translation(
              vm.Vector3(i * 0.26, 0, -1.2),
            ),
          ),
        );
      }
      scene.add(
        _directionalLightNode(
          vm.Vector3(-0.4, -0.9, -0.3),
          DirectionalLight(intensity: 3.0),
        ),
      );
      return (
        scene: scene,
        camera: PerspectiveCamera(
          position: vm.Vector3(0, 1.2, 2.8),
          target: vm.Vector3(0, 0, 0),
        ),
      );
    },
    warmupFrames: 16,
    fullCoverage: true,
    maxHueOutliers: 0,
  ),
  // A wall that fills the view slides along x in its material's vertex hook
  // while its node stands still, under TAA. The pass paints a color ramp
  // where the velocity buffer holds its motion, which only the material's
  // velocity vertex variant writes. A backend that drops that draw shows the
  // gray wall instead. The wall has no edge in view and the ramp does not
  // follow the slide, so the frame is the same whichever one is captured.
  SmokeScene(
    'taa_vertex_hook_motion',
    () {
      final scene = Scene();
      scene.antiAliasingMode = AntiAliasingMode.taa;
      final material = _fmatMaterial('VelocityHook');
      scene.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(40, 40, 0.2)), material)),
      );
      scene.root.addComponent(_SlideEachTick(material));
      scene.addRenderPass(_ViewVelocityPass());
      return (
        scene: scene,
        camera: PerspectiveCamera(
          position: vm.Vector3(0, 0, 5),
          target: vm.Vector3(0, 0, 0),
        ),
      );
    },
    preload: loadSmokeMaterials,
    // The first frame has no last frame to move from.
    requiredFrames: 3,
    fullCoverage: true,
  ),
  SmokeScene('area_light', () {
    final scene = Scene();
    scene.environmentIntensity = 0.05;
    // Each panel emits along its node's local -Z, so lookAtFrom aims it.
    final floor = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.08, 0.08, 0.09, 1.0)
      ..metallicFactor = 0.3
      ..roughnessFactor = 0.2
      ..vertexColorWeight = 0.0;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 4.4, depth: 3.4), floor)));
    final subject = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.8, 0.78, 0.75, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.4
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.7, 0.9, 0.7)), subject))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, 0.45, 0)),
    );
    scene.add(
      Node()
        ..addComponent(
          RectAreaLightComponent(
            RectAreaLight(
              color: vm.Vector3(1.0, 0.7, 0.4),
              intensity: 8.0,
              width: 1.6,
              height: 1.0,
            ),
          ),
        )
        ..lookAtFrom(vm.Vector3(-1.4, 1.3, 1.0), vm.Vector3(0, 0.45, 0)),
    );
    scene.add(
      Node()
        ..addComponent(
          RectAreaLightComponent(
            RectAreaLight(
              color: vm.Vector3(0.35, 0.55, 1.0),
              intensity: 6.0,
              width: 0.4,
              height: 1.8,
            ),
          ),
        )
        ..lookAtFrom(vm.Vector3(1.5, 1.1, -0.6), vm.Vector3(0, 0.45, 0)),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 1.6, 3.6),
        target: vm.Vector3(0, 0.4, 0),
      ),
    );
  }),
  // Percentage-closer soft shadows plus screen-space contact shadows. The
  // tall pillar's shadow must sharpen at its base and widen with distance
  // (the PCSS blocker search), and the floating slab must catch a soft
  // screen-space contact patch beneath its near edge. Guards the blocker
  // search, the penumbra scaling, and the contact march across backends.
  SmokeScene('soft_shadows', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.55, -1.0, -0.3),
        DirectionalLight(
          castsShadow: true,
          shadowMaxDistance: 20.0,
          shadowFilter: DirectionalShadowFilter.pcss,
          angularRadius: 0.025,
          shadowSoftness: 0.28,
          contactShadows: true,
          contactShadowDistance: 0.6,
        ),
      ),
    );
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.75, 0.74, 0.70, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 4.0, depth: 3.2), material)),
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.16, 2.2, 0.16)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(-0.5, 1.1, 0.2)),
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(1.1, 0.12, 0.8)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0.7, 0.1, -0.4)),
    );
    // Framed farther back than _shadowCamera: the plane here is wider, and
    // the narrow Android capture (412x512) otherwise crops the corners onto
    // it, tripping the corners-clear sanity check.
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(3.3, 3.1, 3.8),
        target: vm.Vector3(0, 0.2, 0),
      ),
    );
  }),
  // Punctual shadows: a shadow-casting point light between two blockers and a
  // shadow-casting spot raking the same plane, with no directional light so
  // the shadow atlas holds only punctual tiles. Guards the spot's perspective
  // tile and the point light's six quadrant-packed cube faces (dominant-axis
  // face selection, analytic depth reconstruction) across backends. The
  // lights sit on separate channels, the point light with the post and the
  // spot with the slab, and the plane takes both, so the clustered light loop
  // must drop one light per blocker while every shadow still lands.
  SmokeScene('punctual_shadows', () {
    final scene = Scene();
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.75, 0.74, 0.70, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 4.0, depth: 3.2), material))
        ..lightChannelMask = 0x03,
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.16, 1.4, 0.16)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(-0.7, 0.7, 0.2))
        ..lightChannelMask = 0x01,
    );
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.9, 0.12, 0.7)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0.7, 0.45, -0.3))
        ..lightChannelMask = 0x02,
    );
    scene.add(
      Node()
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0.1, 1.2, 0.1))
        ..addComponent(
          PointLightComponent(
            PointLight(
              intensity: 4.0,
              range: 9.0,
              castsShadow: true,
              shadowMapResolution: 256,
              channelMask: 0x01,
            ),
          ),
        ),
    );
    scene.add(
      Node()
        ..localTransform = vm.Matrix4.translation(vm.Vector3(1.6, 2.2, 1.4))
        ..addComponent(
          SpotLightComponent(
            SpotLight(
              intensity: 8.0,
              range: 12.0,
              direction: vm.Vector3(-0.55, -1.0, -0.6),
              outerConeAngle: 0.7,
              castsShadow: true,
              shadowMapResolution: 512,
              channelMask: 0x02,
            ),
          ),
        ),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(3.3, 3.1, 3.8),
        target: vm.Vector3(0, 0.2, 0),
      ),
    );
  }),
  // Mixed shadow sizes in one atlas: 2048 cascades, a soft 512 spot, a sharp
  // 1024 spot, and a 256 point light. Four 2048 cascades plus a spot tile in
  // one row would pass 8192, so this guards the 2D packing and each light's
  // own tile, bias, and softness on every backend.
  SmokeScene('shadow_atlas_packing', () {
    final scene = Scene();
    scene.environmentIntensity = 0.15;
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.75, 0.74, 0.70, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 6.0, depth: 4.0), material)),
    );
    for (final x in [-1.3, 1.3]) {
      scene.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.5, 0.5, 0.5)), material))
          ..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0.25, 0.0)),
      );
    }
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.14, 0.7, 0.14)), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0.0, 0.35, 0.6)),
    );
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.5, -1.0, 0.35),
        DirectionalLight(
          intensity: 0.5,
          castsShadow: true,
          shadowMapResolution: 2048,
        ),
      ),
    );
    Node spot(vm.Vector3 position, vm.Vector3 direction, SpotLight light) =>
        Node()
          ..localTransform = vm.Matrix4.translation(position)
          ..addComponent(SpotLightComponent(light..direction = direction));
    scene.add(
      spot(
        vm.Vector3(-3.0, 2.2, 0.3),
        vm.Vector3(0.75, -1.0, -0.1),
        SpotLight(
          intensity: 10.0,
          range: 12.0,
          outerConeAngle: 0.6,
          castsShadow: true,
          shadowMapResolution: 512,
          shadowSoftness: 3.0,
        ),
      ),
    );
    scene.add(
      spot(
        vm.Vector3(3.0, 2.2, -0.3),
        vm.Vector3(-0.75, -1.0, 0.1),
        SpotLight(
          intensity: 10.0,
          range: 12.0,
          outerConeAngle: 0.6,
          castsShadow: true,
          shadowMapResolution: 1024,
          shadowSoftness: 0.5,
        ),
      ),
    );
    scene.add(
      Node()
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0.0, 0.9, 1.3))
        ..addComponent(
          PointLightComponent(
            PointLight(
              intensity: 3.0,
              range: 6.0,
              castsShadow: true,
              shadowMapResolution: 256,
            ),
          ),
        ),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0.0, 4.0, 5.0),
        target: vm.Vector3(0, 0.2, 0),
      ),
    );
  }),
  // SMAA 1x over thin rotated bars, the classic aliasing torture test. The
  // edges must resolve smooth (not stair-stepped like none, not smeared
  // like fxaa). Guards the three-pass chain and the area/search texture
  // load across backends.
  SmokeScene('smaa', () {
    final scene = Scene();
    scene.antiAliasingMode = AntiAliasingMode.smaa;
    final dark = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.05, 0.05, 0.07, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.8
      ..vertexColorWeight = 0.0;
    final bright = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.92, 0.92, 0.9, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 3.4, depth: 2.8), bright)));
    for (var i = 0; i < 5; i++) {
      scene.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(1.6, 0.03, 0.05)), dark))
          ..localTransform =
              vm.Matrix4.translation(vm.Vector3(0, 0.25 + i * 0.24, 0)) *
              vm.Matrix4.rotationY(0.35) *
              vm.Matrix4.rotationZ(0.04 + i * 0.05),
      );
    }
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0.5, 1.3, 4.0),
        target: vm.Vector3(0, 0.7, 0),
      ),
    );
  }),
  // A reflection probe inside a three-walled colored room: the glossy
  // centerpiece must mirror the correct wall color on each face (the
  // parallax-corrected box projection), not the studio environment.
  // Guards the scene capture, the prefilter of the captured cube, and the
  // probe cross-fade across backends.
  SmokeScene('reflection_probe', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.3, -1.0, -0.4),
        DirectionalLight(intensity: 2.0),
      ),
    );
    PhysicallyBasedMaterial wall(double r, double g, double b) =>
        PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(r, g, b, 1.0)
          ..metallicFactor = 0.0
          ..roughnessFactor = 0.9
          ..vertexColorWeight = 0.0;
    // Floor and three walls (left red, right blue, back green).
    scene.add(
      Node(
        mesh: Mesh(PlaneGeometry(width: 4.0, depth: 4.0), wall(0.7, 0.7, 0.7)),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.1, 2.4, 4.0)),
          wall(0.8, 0.05, 0.05),
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(-2.0, 1.2, 0)),
    );
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.1, 2.4, 4.0)),
          wall(0.05, 0.05, 0.8),
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(2.0, 1.2, 0)),
    );
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(4.0, 2.4, 0.1)),
          wall(0.05, 0.7, 0.05),
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0, 1.2, -2.0)),
    );
    // The glossy centerpiece reflecting the room through the probe.
    final mirror = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.95, 0.95, 0.95, 1.0)
      ..metallicFactor = 1.0
      ..roughnessFactor = 0.08
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(SphereGeometry(radius: 0.55), mirror))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, 0.8, 0.3)),
    );
    // The influence box stretches to include the exterior camera so the
    // probe fully applies; the parallax projection stays close enough to
    // the room that each wall color lands on the correct sphere face.
    scene.add(
      Node()
        ..addComponent(
          ReflectionProbeComponent(
            extents: vm.Vector3(2.5, 2.0, 4.6),
            blendDistance: 2.0,
          ),
        )
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, 1.2, 1.5)),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0.5, 2.0, 6.0),
        target: vm.Vector3(0, 1.0, 0),
      ),
    );
  }),
  // A mirror floor driven by a PlanarReflectorComponent, reflecting an
  // L-shaped run of differently colored boxes capped by a cone. The
  // arrangement is asymmetric in both floor axes, so a handedness or
  // orientation error in the capture puts the wrong color on the wrong side
  // or stands the reflection upright. One reflection group at a pinned
  // capture scale, captured with MSAA and lightly blurred through the
  // Karis-weighted mip chain, so the emissive edges stay smooth.
  SmokeScene('planar_mirror', () {
    final scene = Scene();
    // The mirror surface goes fully rough under a live capture, so ambient
    // and sun both flatten it toward grey. Keep them low and make the
    // subjects emissive instead, since emission never reaches the floor
    // directly and the reflection is left to light it.
    scene.environmentIntensity = 0.18;
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.35, -1.0, -0.4),
        DirectionalLight(intensity: 1.0),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 4.6, depth: 4.6),
          _fmatMaterial('PlanarMirror')
            ..parameters.setFloat('reflectivity', 1.0)
            ..parameters.setFloat('blur_roughness', 0.2),
        ),
      )..addComponent(
        PlanarReflectorComponent(
          resolutionScale: 0.5,
          reflectionGroupId: 0,
          enableMsaa: true,
          prefilterRoughness: true,
          blurMipLevels: 4,
          mipmapFilter: MipmapFilter.tent13Karis,
        ),
      ),
    );
    PhysicallyBasedMaterial subject(vm.Vector4 color) =>
        PhysicallyBasedMaterial()
          ..baseColorFactor = color
          ..emissiveFactor = color
          ..emissiveStrength = 1.6
          ..metallicFactor = 0.0
          ..roughnessFactor = 0.4
          ..vertexColorWeight = 0.0;
    Node box(vm.Vector3 position, vm.Vector4 color) => Node(
      mesh: Mesh(CuboidGeometry(vm.Vector3(0.62, 0.62, 0.62)), subject(color)),
    )..localTransform = vm.Matrix4.translation(position);
    // The L's long arm runs across the floor in x, its short arm forward in z
    // off the left end, so left/right and near/far are both distinguishable.
    scene.add(
      box(vm.Vector3(-1.1, 0.32, -0.85), vm.Vector4(0.90, 0.20, 0.16, 1)),
    );
    scene.add(
      box(vm.Vector3(-0.2, 0.32, -0.85), vm.Vector4(0.20, 0.75, 0.30, 1)),
    );
    scene.add(
      box(vm.Vector3(0.7, 0.32, -0.85), vm.Vector4(0.20, 0.42, 0.95, 1)),
    );
    scene.add(
      box(vm.Vector3(-1.1, 0.32, 0.05), vm.Vector4(0.95, 0.78, 0.18, 1)),
    );
    // The cone caps the short arm, a silhouette a flipped capture cannot
    // disguise as a box.
    scene.add(
      Node(
        mesh: Mesh(
          CylinderGeometry(bottomRadius: 0.3, topRadius: 0.0, height: 0.8),
          subject(vm.Vector4(0.95, 0.95, 0.97, 1)),
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(-1.1, 0.4, 0.95)),
    );
    return (
      scene: scene,
      // A diagonal view down the L's bisector, so its two arms run to
      // opposite sides of the frame instead of stacking into one row.
      camera: PerspectiveCamera(
        position: vm.Vector3(-4.2, 2.8, 4.2),
        target: vm.Vector3(-0.2, 0.4, 0.05),
      ),
    );
  }, preload: loadSmokeMaterials),
  // Screen-space reflections from a camera close to a mirror floor. The red
  // wall reflects behind a thin green plank and a thin yellow pillar, which
  // must reflect at their own size instead of as wide bands. A mirror panel
  // leaning toward the camera reflects the blue mat at its foot, with rays
  // that travel back toward the camera. Guards the march's hit test in both
  // ray directions across backends.
  SmokeScene('screen_space_reflections', () {
    final scene = Scene();
    scene.environmentIntensity = 0.3;
    scene.screenSpaceReflections.enabled = true;
    PhysicallyBasedMaterial mirror() => PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.6, 0.6, 0.62, 1)
      ..metallicFactor = 1.0
      ..roughnessFactor = 0.04
      ..vertexColorWeight = 0.0;
    // Too rough to trace reflections of its own.
    Node emissiveBox(vm.Vector3 size, vm.Vector3 at, vm.Vector4 color) => Node(
      mesh: Mesh(
        CuboidGeometry(size),
        PhysicallyBasedMaterial()
          ..baseColorFactor = color
          ..emissiveFactor = color
          ..emissiveStrength = 1.5
          ..metallicFactor = 0.0
          ..roughnessFactor = 1.0
          ..vertexColorWeight = 0.0,
      ),
    )..localTransform = vm.Matrix4.translation(at);
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 30, depth: 30), mirror())));
    scene.add(
      emissiveBox(
        vm.Vector3(4.0, 1.6, 0.4),
        vm.Vector3(0, 0.8, -2.5),
        vm.Vector4(0.9, 0.15, 0.12, 1),
      ),
    );
    scene.add(
      emissiveBox(
        vm.Vector3(3.0, 0.05, 0.05),
        vm.Vector3(0.2, 0.45, 0.6),
        vm.Vector4(0.15, 0.85, 0.2, 1),
      ),
    );
    scene.add(
      emissiveBox(
        vm.Vector3(0.06, 1.3, 0.06),
        vm.Vector3(-0.9, 0.65, 0.2),
        vm.Vector4(0.95, 0.85, 0.15, 1),
      ),
    );
    // The panel stands on its bottom edge and leans 20 degrees forward.
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.9, 1.0, 0.04)), mirror()))
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(1.3, 0, 1.3)) *
            vm.Matrix4.rotationX(0.35) *
            vm.Matrix4.translation(vm.Vector3(0, 0.5, 0)),
    );
    scene.add(
      emissiveBox(
        vm.Vector3(0.9, 0.02, 1.6),
        vm.Vector3(1.3, 0.01, 2.15),
        vm.Vector4(0.15, 0.35, 0.95, 1),
      ),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0.6, 0.35, 5.5),
        target: vm.Vector3(0, 0.4, -0.5),
      ),
    );
  }, fullCoverage: true),
  // Lens flares off the bloom chain: a single intense emissive card in a
  // dim scene must bloom and cast a ghost chain through the screen center
  // plus a halo ring. Guards the whole bloom pyramid (its only golden) and
  // the flare ghost/halo/dispersion math across backends. The glow carries
  // over the transparent background to the corners.
  SmokeScene('lens_flare', () {
    final scene = Scene();
    scene.environmentIntensity = 0.05;
    scene.postProcess.bloom
      ..enabled = true
      ..threshold = 1.0
      ..intensity = 0.5
      ..scatter = 0.6;
    scene.postProcess.bloom.lensFlare
      ..enabled = true
      ..intensity = 1.0
      ..ghostCount = 5
      ..ghostSpacing = 0.35
      ..haloRadius = 0.3
      ..haloIntensity = 0.5
      ..chromaticAberration = 0.02;
    final emissive = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.0, 0.0, 0.0, 1.0)
      ..emissiveFactor = vm.Vector4(1.0, 0.9, 0.7, 1.0)
      ..emissiveStrength = 16.0
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.3, 0.3, 0.05)), emissive))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(-0.8, 0.9, 0)),
    );
    final ground = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.2, 0.2, 0.22, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 2.6, depth: 2.2), ground)));
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0.4, 1.0, 3.6),
        target: vm.Vector3(-0.1, 0.55, 0),
      ),
    );
  }, fullCoverage: true),
  // Low-roughness metallic: sensitive to IBL/reflections breaking (would go
  // dark or flat).
  SmokeScene('pbr_metallic', () {
    final scene = Scene();
    scene.add(_cuboid(vm.Vector4(0.95, 0.95, 0.95, 1.0), 1.0, 0.15));
    return (scene: scene, camera: _camera());
  }),
  // Scalar ior / specular factor / specular color on the standard shader
  // (folded into its dielectric F0, no physical variant): an ior 1.0 sphere
  // with no dielectric reflection, a high-ior sphere, and a tinted,
  // half-weight specular sphere. Sensitive to the fold drifting from the
  // physical shader's formula.
  SmokeScene('dielectric_specular', () {
    final scene = Scene();
    Node sphere(double x, PhysicallyBasedMaterial material) =>
        Node(mesh: Mesh(SphereGeometry(radius: 0.42), material))
          ..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0, 0));
    PhysicallyBasedMaterial dielectric() => PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.75, 0.12, 0.1, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.2
      ..vertexColorWeight = 0.0;
    scene.add(sphere(-0.95, dielectric()..ior = 1.0));
    scene.add(sphere(0.0, dielectric()..ior = 2.4));
    scene.add(
      sphere(
        0.95,
        dielectric()
          ..specular = 0.5
          ..specularColor = vm.Vector4(0.2, 0.6, 1.0, 1.0),
      ),
    );
    return (scene: scene, camera: _camera());
  }),
  // Layered physical shader with several factor-only lobes enabled.
  SmokeScene('physical_layered', () {
    final scene = Scene();
    scene.add(
      Node(mesh: Mesh(SphereGeometry(radius: 0.85), _layeredPhysicalMaterial!)),
    );
    return (scene: scene, camera: _camera());
  }, preload: loadSmokeMaterials),
  // Screen-space transmission over an opaque object, including depth-driven
  // volume attenuation and RGB dispersion.
  SmokeScene('physical_transmission', () {
    final scene = Scene();
    scene.add(
      _cuboid(vm.Vector4(0.95, 0.35, 0.08, 1.0), 0.0, 0.55)
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0, 0, -0.65)) *
            vm.Matrix4.rotationY(0.5),
    );
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 0.72),
          _transmissionPhysicalMaterial!,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0, 0, 0.45)),
    );
    scene.add(
      Node(
        mesh: Mesh(SphereGeometry(radius: 0.5), _transmissionPhysicalMaterial!),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0.2, 0, -0.15)),
    );
    return (scene: scene, camera: _camera());
  }, preload: loadSmokeMaterials),
  // Issue #134 regression: a negative-scale (mirrored) node must render
  // right-side-out, not inside-out.
  SmokeScene('mirrored_node', () {
    final scene = Scene();
    final node = _cuboid(vm.Vector4(0.20, 0.55, 0.90, 1.0), 0.1, 0.5)
      ..localTransform =
          vm.Matrix4.rotationY(0.6) *
          vm.Matrix4.rotationX(0.3) *
          vm.Matrix4.diagonal3Values(-1.0, 1.0, 1.0);
    scene.add(node);
    return (scene: scene, camera: _camera());
  }),
  // Two instanced meshes plus a plain mesh, all sharing a lit pipeline. The
  // instanced geometries occupy separate slices of one geometry buffer arena.
  // Covers hardware instancing, arena offsets, and engine-lighting bind
  // bookkeeping between instanced and non-instanced draws.
  SmokeScene('instanced_lighting', () {
    final scene = Scene();
    final arena = GeometryBufferArena(blockSizeInBytes: 1024 * 1024);
    final cubeData = CuboidGeometry(
      vm.Vector3(0.5, 0.5, 0.5),
    ).extractMeshData();
    scene.add(
      _directionalLightNode(vm.Vector3(-0.4, -1.0, -0.35), DirectionalLight()),
    );
    // Non-instanced receiver, drawn from the same pipeline as the instances.
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 4.0, depth: 4.0),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.78, 0.80, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0, -0.6, 0)),
    );
    // Two separate instanced meshes, so the second one draws after a
    // same-pipeline run has already started.
    for (var mesh = 0; mesh < 2; mesh++) {
      final instanced = InstancedMesh(
        geometry: MeshGeometry.fromMeshData(
          cubeData,
          bufferArena: arena,
          retainCpuData: false,
        ),
        material: PhysicallyBasedMaterial()
          ..baseColorFactor = mesh == 0
              ? vm.Vector4(0.85, 0.35, 0.20, 1.0)
              : vm.Vector4(0.20, 0.55, 0.90, 1.0)
          ..metallicFactor = 0.1
          ..roughnessFactor = 0.45
          ..vertexColorWeight = 0.0,
      );
      for (var i = 0; i < 3; i++) {
        instanced.addInstance(
          vm.Matrix4.translation(
                vm.Vector3((i - 1) * 0.85, mesh * 0.75, mesh * 0.6 - 0.3),
              ) *
              vm.Matrix4.rotationY(0.5 + i * 0.3),
        );
      }
      scene.add(Node()..addComponent(InstancedMeshComponent(instanced)));
    }
    return (scene: scene, camera: _camera());
  }),
  // A directional light casting a shadow from a floating cuboid onto a
  // ground plane. Exercises the ShadowPass (a depth-only shadow-map pass)
  // and the lit material's shadow sampling, which the other scenes don't.
  SmokeScene('directional_shadow', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.4, -1.0, -0.35),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    // Ground plane (receiver), centered at the origin in the XZ plane.
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.0, depth: 3.0),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.78, 0.80, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    // Caster, floating above the plane so its shadow reads as a distinct
    // blob (a stronger visual-diff signal than a shadow merged into the base).
    final caster = _cuboid(vm.Vector4(0.85, 0.45, 0.25, 1.0), 0.0, 0.6)
      ..localTransform =
          vm.Matrix4.translation(vm.Vector3(0, 1.0, 0)) *
          vm.Matrix4.rotationY(0.6);
    scene.add(caster);
    return (scene: scene, camera: _shadowCamera());
  }),
  // An isometric orthographic camera whose view volume starts behind the eye
  // (the eye sits inside the scene), with a shadowed sun, ambient occlusion,
  // and a custom pass outlining depth and normal edges. A backend or effect
  // that still assumes perspective reconstruction draws misplaced shadows,
  // occlusion, or outlines, and geometry behind the eye clips away.
  SmokeScene('orthographic_camera', () {
    final scene = Scene();
    _configureAmbientOcclusion(scene);
    scene.addRenderPass(_ViewEdgesPass());
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.4, -1.0, -0.25),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 12.0),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.0, depth: 3.0),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.78, 0.80, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    final colors = [
      vm.Vector4(0.85, 0.45, 0.25, 1.0),
      vm.Vector4(0.30, 0.65, 0.45, 1.0),
      vm.Vector4(0.30, 0.45, 0.85, 1.0),
    ];
    for (var i = 0; i < 3; i++) {
      scene.add(
        _cuboid(colors[i], 0.0, 0.6)
          ..localTransform =
              vm.Matrix4.translation(
                vm.Vector3(-0.8 + i * 0.8, 0.5 + i * 0.35, 0.6 - i * 0.6),
              ) *
              vm.Matrix4.rotationY(0.3 * i),
      );
    }
    return (
      scene: scene,
      camera: OrthographicCamera(
        position: vm.Vector3(0.4, 0.4, 0.4),
        target: vm.Vector3.zero(),
        projection: OrthographicProjection(
          size: const OrthographicSize.contain(5.2, 5.2),
          near: -10.0,
          far: 10.0,
        ),
      ),
    );
  }, preload: loadSmokeMaterials),
  // The surface debug views. The left half is the lit shadow scene, the
  // right half its world normals (split at the middle), and the wireframe
  // overlay traces every edge on both. Covers the material hook, the split
  // select, the resolve bypass, and the edge overlay in one frame; a
  // backend whose hook does not compile draws the whole scene wrong.
  SmokeScene('debug_view', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.4, -1.0, -0.35),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.0, depth: 3.0),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.78, 0.80, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    final caster = _cuboid(vm.Vector4(0.85, 0.45, 0.25, 1.0), 0.0, 0.6)
      ..localTransform =
          vm.Matrix4.translation(vm.Vector3(0, 1.0, 0)) *
          vm.Matrix4.rotationY(0.6);
    scene.add(caster);
    scene.debug.view = const DebugView(
      channel: SurfaceDebugChannel.worldNormal,
    );
    scene.debug.split = 0.5;
    scene.debug.overlays.add(DebugOverlay.wireframe);
    return (scene: scene, camera: _shadowCamera());
  }),
  // Both shadow-catcher modes in one frame, two catcher planes side by side
  // under one shadow-casting sun, each with the same chiral caster above it.
  // One plane bakes its footprint cache, the other samples the atlas live,
  // so a flipped or offset cache diffs against its neighbor. The
  // catcher writes only the darkening, so the magenta clear reads through the
  // planes everywhere the shadow does not fall.
  SmokeScene('shadow_catcher', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.45, -1.0, -0.3),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    final casterMaterial = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.85, 0.45, 0.25, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.6
      ..vertexColorWeight = 0.0;
    // One catcher plane plus the L-shaped caster floating above it. The
    // caster's two arms make the shadow chiral, so a mirrored cache shows.
    void station(double x, ShadowCatcherMode mode) {
      scene.add(
        Node(
          mesh: Mesh(
            PlaneGeometry(width: 2.0, depth: 2.0),
            ShadowCatcherMaterial(
              shadowIntensity: 0.85,
              aoStrength: 0.0,
              softness: 0.05,
              fadeStart: 0.6,
              fadeEnd: 1.0,
              mode: mode,
            ),
          ),
        )..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0, 0)),
      );
      scene.add(
        Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(0.9, 0.22, 0.28)),
            casterMaterial,
          ),
        )..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0.85, -0.1)),
      );
      scene.add(
        Node(
            mesh: Mesh(
              CuboidGeometry(vm.Vector3(0.28, 0.22, 0.7)),
              casterMaterial,
            ),
          )
          ..localTransform = vm.Matrix4.translation(
            vm.Vector3(x + 0.31, 0.85, 0.4),
          ),
      );
    }

    station(-1.15, ShadowCatcherMode.baked);
    station(1.15, ShadowCatcherMode.live);
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 3.0, 4.4),
        target: vm.Vector3(0, 0.3, 0),
      ),
    );
  }),
  // A cuboid textured from an in-memory compressed KTX2 payload (mipped and
  // supercompressed), the shape an imported compressed texture takes. Covers
  // the whole compressed-texture path per backend: block encode, the device's
  // per-family transcode (or the rgba8 decode fallback), and the per-level
  // mip-chain upload. Run with --dart-define=SMOKE_FORCE_RGBA8_TEXTURES=true
  // to skip the compressed families and exercise the rgba8 decode fallback
  // (and its mip upload) on a device that supports compression.
  SmokeScene('compressed_texture', () {
    const size = 256;
    if (const bool.fromEnvironment('SMOKE_FORCE_RGBA8_TEXTURES')) {
      compressionFamilyPreference = [];
    }
    final pixels = Uint8List(size * size * 4);
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final i = (y * size + x) * 4;
        final checker = ((x >> 3) + (y >> 3)).isEven;
        pixels[i] = checker ? 235 : 30;
        pixels[i + 1] = checker ? 120 : 160;
        pixels[i + 2] = checker ? 40 : 220;
        pixels[i + 3] = 255;
      }
    }
    final texture = gpuTextureFromKtx2Texture(
      encodeImageToKtx2(
        pixels,
        size,
        size,
        generateMips: true,
        supercompress: true,
      ),
    );
    final material = PhysicallyBasedMaterial()
      ..baseColorTexture = GpuTextureSource(texture)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.7
      ..vertexColorWeight = 0.0;
    final scene = Scene();
    scene.add(
      Node(
        mesh: Mesh(CuboidGeometry(vm.Vector3(1, 1, 1)), material),
      )..localTransform = vm.Matrix4.rotationY(0.6) * vm.Matrix4.rotationX(0.3),
    );
    return (scene: scene, camera: _camera());
  }),
  // One PNG uploaded through the encoded-image path on two unlit quads. The
  // near quad is texel-sized, so its checker resolves; the far quad is minified
  // to a level the box filter has collapsed to a flat gray. Averaged in linear
  // light that gray is 188, averaged in sRGB space it is 128, so the far quad
  // reads whether this backend's chain (CPU or GPU) matches the others. The
  // scene renders at the view's pixel ratio while the capture is logical, so
  // the far quad is small enough to stay past level 1 at a ratio of 3.
  SmokeScene('texture_mips', () {
    final material = UnlitMaterial()..baseColorTexture = _mipChecker!;
    final scene = Scene();
    // The rotation turns each plane to face +z, square on to the camera.
    Node quad(double size, vm.Vector3 position) =>
        Node(
            mesh: Mesh(PlaneGeometry(width: size, depth: size), material),
          )
          ..localTransform =
              vm.Matrix4.translation(position) *
              vm.Matrix4.rotationX(math.pi / 2);
    scene.add(quad(0.8, vm.Vector3(0.45, 0, 0)));
    scene.add(quad(0.03, vm.Vector3(-0.45, 0, 0)));
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0, 2.2),
        target: vm.Vector3.zero(),
      ),
    );
  }, preload: loadMipChecker),
  // Two quads sampling KHR_texture_basisu KTX2 textures through the standard
  // glTF path, one a mipped zstd-supercompressed UASTC sRGB file with no
  // alpha, the other an ETC1S sRGB file whose alpha blob is drawn with alpha
  // blending, so the magenta clear reads through everywhere it thins.
  // The quads themselves arrive Draco-compressed, so one scene covers
  // compressed geometry import and Basis Universal transcode all the way to
  // pixels. A third, smaller quad draws a texture the build hook cooked to
  // ETC1S, covering the encoder's path to the GPU. Every material is unlit,
  // so the frame reads the decoded texels rather than a lighting response.
  SmokeScene('basisu_textures', () {
    final scene = Scene();
    scene.add(_basisuQuads!);
    // Below them, a texture the build hook cooked to ETC1S, drawn through
    // loadTexture. The rotation stands the plane up facing the camera at +z
    // with v running down, so the frame reads like the source image.
    scene.add(
      Node(
          mesh: Mesh(
            PlaneGeometry(width: 0.5, depth: 0.5),
            UnlitMaterial()..baseColorTexture = _etc1sCooked!,
          ),
        )
        ..localTransform =
            vm.Matrix4.translationValues(0, -0.95, 0) *
            vm.Matrix4.rotationX(math.pi / 2),
    );
    return (
      scene: scene,
      // Square on to the quads' glTF front, which faces +z.
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0, 3.1),
        target: vm.Vector3.zero(),
      ),
    );
  }, preload: loadBasisuTextures),
  // The single custom-material scene: one .fmat that customizes BOTH the
  // vertex stage (a world-space ripple, which also displaces the shadow) and
  // the fragment color (blended from a per-vertex attribute forwarded through a
  // varying). Covers the whole custom-material path end to end: the build hook,
  // the generated fragment and vertex variants, sidecar params, a custom
  // attribute, a custom varying, and the depth/shadow variant. It also carries
  // the engine's own line vertex shaders (segments and polylines).
  SmokeScene('fmat_custom_material', () {
    final material = _fmatMaterial('CustomMaterial')
      ..parameters.setFloat('amplitude', 0.3);
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.4, -1.0, -0.35),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    // Ground receiver, to catch the rippled shadow.
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.6, depth: 3.6),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.8, 0.8, 0.82, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    // The custom-material hero: a grid carrying a per-vertex `phase` attribute,
    // rippled by the vertex stage and colored from the attribute. Floats above
    // the ground so its displaced shadow reads clearly.
    final grid = _phaseGrid();
    scene.add(
      Node(mesh: Mesh(grid, material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, 1.0, 0)),
    );
    // A thick-ribbon wireframe derived from the hero grid through the public
    // readback chain (extractMeshData, extractEdges, LineSegmentsGeometry),
    // floating above it. Covers the segment-expansion vertex shader and the
    // derivation pipeline on every backend within this one scene.
    scene.add(
      Node(
        mesh: Mesh(
          LineSegmentsGeometry(
            grid.extractMeshData().extractEdges(),
            width: 0.02,
            normalOffset: 0.01,
          ),
          UnlitMaterial()..baseColorFactor = vm.Vector4(0.2, 0.9, 1.0, 1.0),
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0, 0.5, 0)),
    );
    // Camera-facing polylines, expanded in their own vertex shader and placed
    // by their nodes: a tapering gradient in screen pixels with round caps,
    // and a dashed line in world units. Both cast shadows facing the light.
    scene.add(
      Node(
          mesh: Mesh(
            PolylineGeometry(
              [
                for (var i = 0; i <= 12; i++)
                  vm.Vector3(-1.2 + i * 0.2, 0.15 * math.sin(i * 0.9), 0),
              ],
              perVertexWidth: [for (var i = 0; i <= 12; i++) 3.0 + i],
              perVertexColor: [
                for (var i = 0; i <= 12; i++) vm.Vector4(1.0, i / 12, 0.2, 1.0),
              ],
              cap: PolylineCap.round,
            ),
            UnlitMaterial(),
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0, 1.75, 0)) *
            vm.Matrix4.rotationY(0.5),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PolylineGeometry(
            [vm.Vector3(-1.4, 1.45, 0.6), vm.Vector3(1.4, 1.45, 0.6)],
            width: 0.06,
            widthMode: PolylineWidthMode.worldUnits,
            dash: const DashPattern(
              dashLength: 0.3,
              gapLength: 0.15,
              cap: PolylineCap.round,
            ),
          ),
          UnlitMaterial()..baseColorFactor = vm.Vector4(1.0, 0.9, 0.2, 1.0),
        ),
      ),
    );
    // Mesh and material need not agree on custom attributes. A patch with no
    // `phase` stream drawn with the material reads it as zero, and the hero
    // grid, which carries one, still draws with a built-in material.
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 0.7, depth: 0.7), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(1.3, 0.3, 0.8)),
    );
    scene.add(
      Node(
          mesh: Mesh(
            grid,
            PhysicallyBasedMaterial()
              ..baseColorFactor = vm.Vector4(0.9, 0.45, 0.15, 1.0)
              ..metallicFactor = 0.0
              ..roughnessFactor = 0.6
              ..vertexColorWeight = 0.0,
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0.1, 0.3, 1.5)) *
            vm.Matrix4.diagonal3Values(0.35, 1.0, 0.35),
    );
    return (scene: scene, camera: _shadowCamera());
  }, preload: loadSmokeMaterials),
  // A projected box decal over a ground plane and one prop. The decal's
  // fragments unproject the opaque depth into the box's local space, so the
  // mark conforms to both the ground and the cuboid standing in it rather than
  // to the box's own faces. Its own correctness is a per-backend depth-precision
  // question, which is why it gets a scene of its own.
  SmokeScene('decal', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(vm.Vector3(-0.4, -1.0, -0.35), DirectionalLight()),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.6, depth: 3.6),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.76, 0.72, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    // A prop standing in the projection, so the mark climbs its side and top.
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.7, 0.7, 0.7)),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.30, 0.55, 0.85, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.6
            ..vertexColorWeight = 0.0,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0.55, 0.35, -0.35)),
    );
    scene.add(
      DecalNode(material: _fmatMaterial('Decal'))..project(
        point: vm.Vector3(0, 0.25, 0),
        normal: vm.Vector3(0, 1, 0),
        size: 2.2,
        depth: 1.6,
      ),
    );
    return (scene: scene, camera: _shadowCamera());
  }, preload: loadSmokeMaterials),
  // A lit alpha_to_coverage card standing on a ground plane under a shadowing
  // sun. The card's holes must read in its shadow and against the ground,
  // which exercises the material's own depth and shadow fragments on every
  // backend.
  SmokeScene('lit_cutout', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(0.35, -1.0, 0.7),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.6, depth: 3.6),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.76, 0.72, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    // Stood upright facing +Z, toward the camera.
    scene.add(
      Node(
          mesh: Mesh(
            PlaneGeometry(width: 1.6, depth: 1.2),
            _litCutoutMaterial!,
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0, 0.65, -0.2)) *
            vm.Matrix4.rotationX(math.pi / 2),
    );
    return (scene: scene, camera: _shadowCamera());
  }, preload: _loadLitCutout),
  // Distance fog: a near and a far cuboid, the far one fading toward the fog
  // color, with height fog and sun in-scatter enabled so those branches of
  // ApplyFog run too. Geometry stays central so the corners keep the clear
  // color (the frame-sanity check). One scene covers the global per-fragment
  // fog path across backends.
  SmokeScene('fog', () {
    final scene = Scene();
    scene.fog
      ..enabled = true
      ..mode = FogMode.exponential
      ..color = vm.Vector3(0.55, 0.62, 0.78)
      ..density = 0.09
      ..height = 0.0
      ..heightFalloff = 0.2
      ..sunInScatter = 0.6
      ..sunInScatterExponent = 6.0
      // Blend the fog color toward the sky sampled in the view direction so the
      // env-sampling fog path is exercised too.
      ..skyColorInfluence = 0.7;
    scene.add(
      _directionalLightNode(vm.Vector3(-0.5, -0.4, -0.75), DirectionalLight()),
    );
    // A near cuboid (lightly fogged) and a far one (heavily fogged toward the
    // fog color), so the fog gradient is a clear visual-diff signal while the
    // corners stay the magenta clear.
    scene.add(_cuboid(vm.Vector4(0.85, 0.85, 0.88, 1.0), 0.0, 0.6));
    scene.add(
      _cuboid(vm.Vector4(0.85, 0.85, 0.88, 1.0), 0.0, 0.6)
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(-1.4, 0, -12)) *
            vm.Matrix4.rotationY(0.6) *
            vm.Matrix4.rotationX(0.3),
    );
    return (scene: scene, camera: _camera());
  }),
  // Auto exposure pinned at its upper clamp: the mostly-empty background
  // meters far below the reference luminance, so the adapted factor lands on
  // exp2(maxEv) during the startup snap frames and holds there on every
  // later frame, deterministically brightening the dimly-lit cuboid. Covers
  // the whole chain (seed, downsample, adaptation, resolve composite) with a
  // clamp-pinned value that is robust to small cross-backend metering
  // differences.
  SmokeScene('auto_exposure', () {
    final scene = Scene();
    scene.environmentIntensity = 0.4;
    scene.autoExposure.enabled = true;
    scene.add(_cuboid(vm.Vector4(0.30, 0.60, 0.85, 1.0), 0.0, 0.5));
    return (scene: scene, camera: _camera());
  }),
  // A procedural anisotropic splat cloud (degree-1 SH) composited around an
  // opaque cuboid, with a crop box carving one side. One scene covers the
  // splat path across backends, the vertex-stage data texture fetch, the EWA
  // covariance projection and 2D eigendecomposition, the background depth
  // sort, premultiplied translucent blending over opaque geometry, the SH
  // texture fetch and evaluation, and the crop branch. The surrounding
  // cuboid exercises the splat/mesh depth composite (occlusion both ways).
  SmokeScene('gaussian_splats', () {
    final scene = Scene();
    scene.add(_cuboid(vm.Vector4(0.85, 0.75, 0.20, 1.0), 0.1, 0.5));
    final splats = SplatComponent(_splatCloud())
      // Exclude a slab off the -x side, so the crop branch culls real splats
      // while the central coverage the frame-sanity check samples stays high.
      ..setCropBox(
        vm.Matrix4.compose(
          vm.Vector3(-1.25, 0, 0),
          vm.Quaternion.identity(),
          vm.Vector3(0.6, 2.0, 2.0),
        ),
        mode: SplatCropMode.exclude,
      );
    scene.add(Node()..addComponent(splats));
    return (scene: scene, camera: _camera());
  }),
  // The same shell of splats loaded from SPZ, compressed PLY, SOG and glTF
  // files, one in each quarter of the frame around a cuboid that sorts
  // against them. The four should look alike; a decoder that misreads its
  // format draws the odd one out.
  SmokeScene('splat_formats', () {
    final scene = Scene();
    scene.add(
      _cuboid(vm.Vector4(0.85, 0.75, 0.20, 1.0), 0.1, 0.5)
        ..localTransform = vm.Matrix4.diagonal3Values(0.45, 0.45, 0.45),
    );
    const offsets = [
      (-0.85, 0.75),
      (0.85, 0.75),
      (-0.85, -0.75),
      (0.85, -0.75),
    ];
    // Laid out across the camera's view plane, so no shell hides another.
    final camera = _camera();
    final forward = (camera.target - camera.position).normalized();
    final right = forward.cross(vm.Vector3(0, 1, 0))..normalize();
    final up = right.cross(forward);
    for (var i = 0; i < offsets.length; i++) {
      final (x, y) = offsets[i];
      scene.add(
        Node(localTransform: vm.Matrix4.translation(right * x + up * y))
          ..addComponent(SplatComponent(_splatFormats![i])),
      );
    }
    return (scene: scene, camera: camera);
  }, preload: loadSmokeSplatFormats),
  // Point clouds drawn as instanced quads: a shell of colored discs sized in
  // pixels and cut into several chunks, a ring of squares sized in world
  // units, and a ring of sprites cut out by their image, around a cuboid
  // they sort against through the depth buffer. Eye-dome lighting shades the
  // lot from the depth the points write, so the scene also covers the points
  // depth fragments and a post effect that reads depth.
  SmokeScene('points', () {
    final scene = Scene();
    scene.add(
      _cuboid(vm.Vector4(0.85, 0.75, 0.20, 1.0), 0.1, 0.5)
        ..localTransform = vm.Matrix4.diagonal3Values(0.7, 0.7, 0.7),
    );
    scene.add(Node()..addComponent(PointsComponent(_pointShell())..size = 6.0));
    scene.add(
      Node()..addComponent(
        PointsComponent(
            _pointRing(220, 1.35, -0.2),
            material: PointsMaterial(shape: PointShape.square),
          )
          ..size = 0.07
          ..sizeUnit = PointSizeUnit.world
          ..color = vm.Vector4(1.0, 0.45, 0.1, 1.0),
      ),
    );
    scene.add(
      Node()..addComponent(
        PointsComponent(
            _pointRing(18, 1.15, 0.75),
            material: PointsMaterial(
              sprite: _plusSprite(),
              shape: PointShape.square,
            ),
          )
          ..size = 26.0
          ..color = vm.Vector4(0.2, 0.8, 1.0, 1.0),
      ),
    );
    scene.postProcess.customEffects.add(EyeDomeLighting());
    return (scene: scene, camera: _camera());
  }, preload: () => Scene.preload(points: true)),
  // A skinned mesh (two bone-driven triangles) posed by seeking a paused
  // animation clip to a fixed mid-swing time, so the deformation is
  // deterministic. The only scene that draws through the skinned vertex
  // shader, whose joints texture rides in the vertex stage on top of the lit
  // fragment shader's full sampler set. On GLES that combination overflows
  // the per-stage texture-unit validation on drivers reporting the minimum
  // 16 fragment units (the skinned-draw crash on Windows ANGLE), so this
  // scene reproduces that crash on CI's GLES backends.
  SmokeScene('skinned_animation', () {
    final scene = Scene();
    final model = _skinnedModel!;
    scene.add(model);
    model
        .createAnimationClip(model.findAnimationByName('Metronome')!)
        .seek(0.4);
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0.8, 2.0, -6.5),
        target: vm.Vector3(0, 1.5, 0),
      ),
    );
  }, preload: loadSmokeModels),
  // A skinned mesh that is also morphed, held at fixed nonzero weights on
  // three targets, so the GPU morph texture path and the morph-before-skin
  // ordering both draw. The waist joint's bend carries the targets'
  // displacement with it, which is what separates the two orderings, and the
  // per-corner vertex colors make a twist or a flip read directly. The
  // second copy is the same mesh and skin at rest weights, so a morph that
  // stops blending collapses the pair into two identical shapes. The third
  // copy has no skin, so it covers the unskinned morph path and stands
  // straight while still bulging, hooking, and twisting.
  // [loadMorphSkinnedModel] asserts every geometry took the GPU path.
  SmokeScene('morph_skinned', () {
    final scene = Scene();
    Node placed(Node model, double x) => Node()
      ..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0, 0))
      ..add(model);
    scene.add(placed(_morphSkinnedRest!, -1.1));
    scene.add(placed(_morphSkinnedModel!, 0.8));
    scene.add(placed(_morphUnskinnedModel!, 2.4));
    return (
      scene: scene,
      // Square on to the model's glTF front, which faces +z.
      camera: PerspectiveCamera(
        position: vm.Vector3(0.6, 2.0, 7.4),
        target: vm.Vector3(0.6, 1.0, 0),
      ),
    );
  }, preload: loadMorphSkinnedModel),
  // Three translucent squares behind an opaque wall, drawn back to front on
  // one pipeline. The middle one is CPU-morphed (its 2100 targets overflow
  // the delta texture) with a 0.75 depth bias, so it takes the full geometry
  // bind. The green square sits 0.2 behind the wall with no bias and must
  // stay hidden; inheriting the middle draw's bias pulls it in front.
  SmokeScene('depth_bias_rebind', () {
    final morphed = MorphedUnskinnedGeometry(
      MorphTargetData(
        vertexCount: 4,
        targetCount: 2100,
        positionDeltas: Float32List(2100 * 4 * 3),
      ),
    );
    if (morphed.usesGpuMorphing) {
      throw StateError('depth_bias_rebind expects CPU morphing');
    }
    final blue = vm.Vector4(0.1, 0.2, 1, 0.9);
    final scene = Scene()
      ..add(
        _depthBiasQuad(
          UnskinnedGeometry(),
          1.5,
          5.0,
          _depthBiasMaterial(vm.Vector4(1, 1, 1, 1)),
          corners: const [
            [0.9, 0.05, 0.05, 1],
            [0.6, 0.0, 0.3, 1],
            [0.9, 0.3, 0.0, 1],
            [0.5, 0.05, 0.1, 1],
          ],
        ),
      )
      ..add(
        _depthBiasQuad(UnskinnedGeometry(), 1, 8.0, _depthBiasMaterial(blue)),
      )
      ..add(
        _depthBiasQuad(
          morphed,
          1,
          6.5,
          _depthBiasMaterial(blue, depthBias: 0.75),
        ),
      )
      ..add(
        _depthBiasQuad(
          UnskinnedGeometry(),
          0.5,
          5.2,
          _depthBiasMaterial(vm.Vector4(0, 1, 0, 0.9)),
        ),
      );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3.zero(),
        target: vm.Vector3(0, 0, 1),
      ),
    );
  }),
  // Opaque surfaces that cut themselves out: a card masked by its texture's
  // alpha (a grid of round holes), and an object held mid level-of-detail
  // cross-fade between a lit sphere and an unlit cube. Both take the main
  // pass's coverage pre-draw, so the gray backdrop must show through the holes
  // and through each level's half of the dither.
  SmokeScene('coverage_cutouts', () {
    const size = 64;
    final pixels = Uint8List(size * size * 4);
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final i = (y * size + x) * 4;
        final dx = (x % 16) - 7.5, dy = (y % 16) - 7.5;
        pixels[i] = 235;
        pixels[i + 1] = 190;
        pixels[i + 2] = 40;
        pixels[i + 3] = dx * dx + dy * dy < 20 ? 0 : 255;
      }
    }
    final card = PhysicallyBasedMaterial()
      ..alphaMode = AlphaMode.mask
      ..baseColorTexture = Texture2D.fromPixels(pixels, size, size)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.8;
    // FXAA, which `auto` picks on lower-tier backends, blends the one-pixel
    // dither away, so the dither itself is what this frame compares.
    final scene = Scene()..antiAliasingMode = AntiAliasingMode.none;
    scene.add(
      Node(
          mesh: Mesh(
            PlaneGeometry(width: 5, depth: 5),
            UnlitMaterial()..baseColorFactor = vm.Vector4(0.3, 0.3, 0.3, 1),
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0, 0, -1)) *
            vm.Matrix4.rotationX(math.pi / 2),
    );
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 1.1, depth: 1.1), card))
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(-0.6, 0, 0)) *
            vm.Matrix4.rotationX(math.pi / 2),
    );
    // A green quad, then a fully cut-away red twin with identical geometry,
    // so every pixel of the twin ties the green's depth exactly. The cut-away
    // twin must leave the green showing, not pass an equal depth test on it.
    MeshGeometry twin() => MeshGeometry.fromArrays(
      positions: Float32List.fromList([
        -0.5, 0, -0.2, -0.5, 0, 0.2, 0.5, 0, 0.2, 0.5, 0, -0.2, //
      ]),
      colors: Float32List.fromList([
        for (var i = 0; i < 4; i++) ...[1.0, 1.0, 1.0, 0.0],
      ]),
      indices: const [0, 1, 2, 0, 2, 3],
    );
    final twinTransform =
        vm.Matrix4.translation(vm.Vector3(0, -0.85, 0)) *
        vm.Matrix4.rotationX(math.pi / 2);
    scene.add(
      Node(
          mesh: Mesh(
            twin(),
            UnlitMaterial()
              ..baseColorFactor = vm.Vector4(0.1, 0.8, 0.2, 1)
              ..vertexColorWeight = 0.0,
          ),
        )
        ..renderOrder = -1
        ..localTransform = twinTransform,
    );
    scene.add(
      Node(
        mesh: Mesh(
          twin(),
          PhysicallyBasedMaterial()
            ..alphaMode = AlphaMode.mask
            ..baseColorFactor = vm.Vector4(1, 0, 0, 1),
        ),
      )..localTransform = twinTransform,
    );
    // One masked mesh with a wide cyan layer behind a narrow magenta one,
    // the farther layer first in index order. The color draw reaches the cyan
    // layer first where they overlap and fails its equal depth test there;
    // the magenta layer must still shade.
    List<double> band(double halfWidth, double z) => [
      -halfWidth, 0.65, z, halfWidth, 0.65, z, //
      halfWidth, 1.05, z, -halfWidth, 1.05, z, //
    ];
    List<double> tint(double r, double g, double b) => [
      for (var i = 0; i < 4; i++) ...[r, g, b, 1.0],
    ];
    scene.add(
      Node(
        mesh: Mesh(
          MeshGeometry.fromArrays(
            positions: Float32List.fromList([
              ...band(0.7, -0.3),
              ...band(0.3, 0),
            ]),
            colors: Float32List.fromList([...tint(0, 1, 1), ...tint(1, 0, 1)]),
            indices: const [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7],
          ),
          PhysicallyBasedMaterial()
            ..alphaMode = AlphaMode.mask
            ..doubleSided = true
            ..roughnessFactor = 0.8,
        ),
      ),
    );
    // A blend band this wide puts the object's size inside it, so both
    // levels draw with complementary dithers.
    scene.add(
      Node()
        ..position = vm.Vector3(0.6, 0, 0)
        ..addComponent(
          LodComponent([
            LodLevel(
              geometry: SphereGeometry(radius: 0.45),
              material: PhysicallyBasedMaterial()
                ..baseColorFactor = vm.Vector4(0.9, 0.15, 0.1, 1)
                ..roughnessFactor = 0.5,
              screenSize: 0.4,
            ),
            LodLevel(
              geometry: CuboidGeometry(vm.Vector3.all(0.6)),
              material: UnlitMaterial()
                ..baseColorFactor = vm.Vector4(0.1, 0.35, 0.95, 1),
              screenSize: 0.0,
            ),
          ], blendRange: 0.9),
        ),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0, 3.2),
        target: vm.Vector3.zero(),
      ),
    );
  }, fullCoverage: true),
  // Overlays flush on their surfaces at depth layer 1 (a screen on its
  // backing, road paint on a long ground plane seen at a grazing angle),
  // window bands 4 cm proud of towers 150 m away, and an alpha-masked patch
  // on the road that shows nothing, under the engine's depth defaults. The
  // probe must find nothing fighting on any backend.
  SmokeScene(
    'depth_layering',
    () {
      UnlitMaterial flat(double r, double g, double b, {int layer = 0}) =>
          UnlitMaterial()
            ..baseColorFactor = vm.Vector4(r, g, b, 1)
            ..depthLayer = layer;
      Node box(vm.Vector3 size, UnlitMaterial material, vm.Vector3 at) =>
          Node(mesh: Mesh(CuboidGeometry(size), material))..position = at;
      final scene = Scene();
      scene.add(
        Node(
          name: 'road',
          mesh: Mesh(
            PlaneGeometry(width: 12, depth: 400),
            flat(0.22, 0.22, 0.24),
          ),
        )..position = vm.Vector3(0, 0, 195),
      );
      // An opaque-pass cutout fully cut away by its vertex alpha, so the
      // probe must test its coverage, not its quad.
      scene.add(
        Node(
          name: 'cutout',
          mesh: Mesh(
            MeshGeometry.fromArrays(
              positions: Float32List.fromList([
                -2, 0, -2, -2, 0, 2, 2, 0, 2, 2, 0, -2, //
              ]),
              colors: Float32List.fromList([
                for (var i = 0; i < 4; i++) ...[1.0, 0.0, 0.0, 0.0],
              ]),
              indices: const [0, 1, 2, 0, 2, 3],
            ),
            PhysicallyBasedMaterial()..alphaMode = AlphaMode.mask,
          ),
        )..position = vm.Vector3(-3, 0, 14),
      );
      final paint = flat(0.95, 0.92, 0.8, layer: 1);
      for (var z = 2.0; z < 200; z += 6) {
        scene.add(
          Node(
            name: 'paint',
            mesh: Mesh(PlaneGeometry(width: 0.25, depth: 3), paint),
          )..position = vm.Vector3(0, 0, z),
        );
      }
      scene.add(
        box(vm.Vector3(6, 3, 0.3), flat(0.02, 0.02, 0.02), vm.Vector3(0, 4, 24))
          ..name = 'backing',
      );
      scene.add(
        Node(
            name: 'screen',
            mesh: Mesh(
              PlaneGeometry(width: 5.4, depth: 2.4),
              flat(0.95, 0.3, 0.6, layer: 1),
            ),
          )
          ..position = vm.Vector3(0, 4, 24 - 0.15)
          ..rotation = vm.Quaternion.axisAngle(
            vm.Vector3(1, 0, 0),
            -math.pi / 2,
          ),
      );
      final tower = flat(0.12, 0.12, 0.18);
      final band = flat(1.0, 0.7, 0.3);
      for (var i = 0; i < 6; i++) {
        final x = -45.0 + i * 18;
        final height = 20.0 + (i % 3) * 8;
        scene.add(
          box(vm.Vector3(12, height, 12), tower, vm.Vector3(x, height / 2, 150))
            ..name = 'tower',
        );
        scene.add(
          box(
            vm.Vector3(12.08, 0.8, 12.08),
            band,
            vm.Vector3(x, height * 0.6, 150),
          )..name = 'band',
        );
      }
      return (
        scene: scene,
        camera: PerspectiveCamera(
          position: vm.Vector3(1.2, 2.0, 0),
          target: vm.Vector3(0, 4.5, 40),
          fovRadiansY: 50 * vm.degrees2Radians,
          fovFar: 500,
        ),
      );
    },
    fullCoverage: true,
    maxDepthConflictPixels: 32,
  ),
  // The skinned tube with its weights summing to 0.98, placed 3 km from the
  // origin. A joint matrix carries the model's world position, so an
  // unnormalized weight sum pulls every vertex toward the origin by 2% of
  // that distance (60 m here) and the tube draws as rails; the normalized
  // sum keeps it whole. No CI lane honors mediump, so the small-scale normal
  // underflow the vertex-stage normalization also fixes has no capture.
  SmokeScene('skinned_weight_sum', () {
    final scene = Scene();
    final model = _weightSumModel!;
    model.localTransform = vm.Matrix4.translation(vm.Vector3(3000, 0, 0));
    scene.add(model);
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(3000.5, 2.0, -5.6),
        target: vm.Vector3(3000, 0.9, 0),
      ),
    );
  }, preload: loadWeightSumModel),
  SmokeScene('primitive_assignment', () {
    // Each node draws its first frame as a red or tall blue box, then assigns
    // one field of its primitive. The harness counts the pixels only the
    // original material and geometry can produce.
    Node box(double x, double height, vm.Vector4 color) {
      final material = PhysicallyBasedMaterial()
        ..baseColorFactor = color
        ..metallicFactor = 0
        ..roughnessFactor = 0.6
        ..vertexColorWeight = 0;
      return Node(
        mesh: Mesh(CuboidGeometry(vm.Vector3(1, height, 1)), material),
      )..localTransform = vm.Matrix4.translationValues(x, height / 2 - 0.5, 0);
    }

    final recolored = box(-0.8, 1, vm.Vector4(0.9, 0.04, 0.04, 1));
    final reshaped = box(0.8, 3, vm.Vector4(0.04, 0.1, 0.9, 1));
    final green = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.04, 0.8, 0.08, 1)
      ..metallicFactor = 0
      ..roughnessFactor = 0.6
      ..vertexColorWeight = 0;
    final short = CuboidGeometry(vm.Vector3(1, 1, 1));
    final scene = Scene()
      ..add(recolored)
      ..add(reshaped);
    scene.root.addComponent(
      _AfterFirstFrame(() {
        recolored.mesh!.primitives.single.material = green;
        reshaped.mesh!.primitives.single.geometry = short;
        reshaped.localTransform = vm.Matrix4.translationValues(0.8, 0, 0);
      }),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 1.2, 6),
        target: vm.Vector3(0, 0.6, 0),
      ),
    );
  }, requiredFrames: 2),
  // Nine unit cubes ahead of the camera and twenty-seven behind it. The
  // frame shows the nine; the counters have to say the other twenty-seven
  // were culled, which is what a rejected BVH subtree never reported.
  SmokeScene('bvh_culled', () {
    final scene = Scene();
    var index = 0;
    void cube(double x, double y, double z) {
      final tint = vm.Vector4(
        0.25 + 0.75 * (index % 3) / 2,
        0.25 + 0.75 * ((index ~/ 3) % 3) / 2,
        0.9,
        1,
      );
      scene.add(
        Node(
          name: 'cube${index++}',
          mesh: Mesh(
            CuboidGeometry(vm.Vector3.all(1)),
            UnlitMaterial()..baseColorFactor = tint,
          ),
        )..position = vm.Vector3(x, y, z),
      );
    }

    for (var row = -1; row <= 1; row++) {
      for (var column = -1; column <= 1; column++) {
        cube(column * 1.6, row * 1.6, 6);
      }
    }
    for (var row = -1; row <= 1; row++) {
      for (var column = -4; column <= 4; column++) {
        cube(column * 1.6, row * 1.6, -6);
      }
    }
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3.zero(),
        target: vm.Vector3(0, 0, 1),
      ),
    );
  }, colorPassCounters: const {'draws': 9, 'submitted': 36, 'culled': 27}),

  // A hand-written vertex/fragment pair driven through ShaderMaterial, with no
  // engine vertex shader involved. The vertex stage displaces the grid along
  // its normal from a vertex-stage uniform block, so a backend that fails to
  // compile the pair, mismatches the described layout, or drops the vertex
  // uniform draws a flat or empty surface instead of a ripple.
  SmokeScene('raw_shader_pair', () {
    final material =
        ShaderMaterial(
          vertexShader: _rawPairLibrary!['RawPairVertex']!,
          fragmentShader: _rawPairLibrary!['RawPairFragment']!,
        )..setUniformBlockFromFloats('TintInfo', [
          0.45, 0.85, 1.0, 1.0, // crest
          0.04, 0.16, 0.42, 1.0, // trough
        ]);
    // Fixed time, so the frame is deterministic.
    material.setUniformBlock(
      'RippleInfo',
      ByteData.sublistView(Float32List.fromList([1.2, 0.3, 0.22, 1.0])),
      stage: ShaderStage.vertex,
    );

    const n = 48;
    const size = 3.0;
    final count = (n + 1) * (n + 1);
    final positions = Float32List(count * 3);
    final normals = Float32List(count * 3);
    var v = 0;
    for (var r = 0; r <= n; r++) {
      for (var c = 0; c <= n; c++) {
        positions[v * 3] = (c / n - 0.5) * size;
        positions[v * 3 + 2] = (r / n - 0.5) * size;
        normals[v * 3 + 1] = 1.0;
        v++;
      }
    }
    final indices = <int>[];
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        final i0 = r * (n + 1) + c;
        final i2 = i0 + (n + 1);
        indices.addAll([i0, i2, i0 + 1, i0 + 1, i2, i2 + 1]);
      }
    }
    final scene = Scene()..environmentIntensity = 0.0;
    scene.add(
      Node(
        mesh: Mesh(
          MeshGeometry.fromArrays(
            positions: positions,
            normals: normals,
            indices: indices,
          ),
          material,
        ),
      ),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 2.6, 3.4),
        target: vm.Vector3.zero(),
      ),
    );
  }, preload: loadSmokeMaterials),

  // A caller-defined vertex format: boxes in a 16-byte packed vertex (a float
  // position stream plus one packed code per vertex) drawn by the engine's
  // lit material, casting onto a mesh with no texture coordinates or colors.
  // The orange box is baked in world space with no transform in its color
  // layout and casts through a position-only depth vertex; the blue one
  // leaves depth to its full vertex shader; the two small green ones are
  // instances of a world-space box. Every world-space node carries a
  // transform that would throw its boxes out of frame if applied. A backend
  // that misreads the second stream draws black or garbled boxes, and a
  // broken depth path drops or misplaces a shadow.
  SmokeScene('packed_vertex_format', () {
    // Dim ambient, so both shadows read against the ground.
    final scene = Scene()..environmentIntensity = 0.3;
    scene.add(
      _directionalLightNode(
        vm.Vector3(0.6, -1.0, 0.7),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    final lit = PhysicallyBasedMaterial()
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.8;
    // Normals are generated; texture coordinates, colors, and tangents are
    // absent, so they bind the shared default streams.
    scene.add(
      Node(
        mesh: Mesh(
          MeshGeometry.fromArrays(
            positions: Float32List.fromList([
              -1.6, 0, -1.3, //
              1.6, 0, -1.3, //
              -1.6, 0, 1.3, //
              1.6, 0, 1.3, //
            ]),
            indices: const [0, 2, 1, 1, 2, 3],
          ),
          lit,
        ),
      ),
    );
    final library = _rawPairLibrary!;
    final depthVertex = library['PackedVertexDepth']!;
    const positionStream = VertexBufferDescriptor(
      strideInBytes: 12,
      attributes: [
        VertexAttributeDescriptor(
          name: 'position',
          format: gpu.VertexFormat.float32x3,
        ),
      ],
    );
    final ignoredTransform =
        vm.Matrix4.translation(vm.Vector3(0, 4.0, 0)) *
        vm.Matrix4.rotationY(1.2);
    final worldBox =
        _packedBox(
            0.3,
            0,
            worldCenter: vm.Vector3(0.75, 0.3, -0.65),
            bindsModelTransform: false,
          )
          ..setVertexShader(library['PackedVertexWorld']!)
          ..setDepthOnlyVertex(depthVertex, positionStream: positionStream);
    scene.add(
      Node(mesh: Mesh(worldBox, lit))..localTransform = ignoredTransform,
    );
    scene.add(
      Node(
          mesh: Mesh(
            _packedBox(0.3, 1)..setVertexShader(library['PackedVertex']!),
            lit,
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(-0.75, 0.3, 0.65)) *
            vm.Matrix4.rotationY(0.5),
    );
    final instanced = InstancedMesh(
      geometry: _packedBox(0.15, 2, worldCenter: vm.Vector3.zero())
        ..setVertexShader(library['PackedVertex']!)
        ..setDepthOnlyVertex(depthVertex, positionStream: positionStream),
      material: lit,
    );
    for (final (x, z) in [(0.9, 0.55), (-0.9, -0.55)]) {
      instanced.addInstance(
        vm.Matrix4.translation(vm.Vector3(x, 0.15, z)) *
            vm.Matrix4.rotationY(0.5),
      );
    }
    scene.add(
      Node()
        ..localTransform = ignoredTransform
        ..addComponent(InstancedMeshComponent(instanced)),
    );
    return (scene: scene, camera: _shadowCamera());
  }, preload: loadSmokeMaterials),

  // A pre-baked KTX2 radiance cubemap loaded straight from file bytes, with no
  // prefilter at load. Each cube face is a different saturated color and each
  // mip level is a dimmer step of the same ladder, so face order, handedness,
  // and the mip-to-roughness mapping are all readable off the reflections.
  // Head-on spheres put the +Z face at the center, the four side faces in a
  // ring, and -Z at the silhouette. Covers the cube-mip layout (Metal/Vulkan)
  // and the equirect band-atlas fallback (GLES/WebGL2) from one fixture.
  SmokeScene('prebaked_ibl', () {
    final scene = Scene()..environment = _prebakedIblEnvironment!;
    Node sphere(double x, double y, vm.Vector4 color, double roughness) => Node(
      mesh: Mesh(
        SphereGeometry(radius: 0.55),
        PhysicallyBasedMaterial()
          ..baseColorFactor = color
          ..metallicFactor = 1.0
          ..roughnessFactor = roughness
          ..vertexColorWeight = 0.0,
      ),
    )..localTransform = vm.Matrix4.translation(vm.Vector3(x, y, 0));
    // A tinted metal for the roughness sweep, so the neutral mirror stays
    // distinguishable from the smoothest of the three. Reads 0.0, 0.4, 0.9,
    // mirror in the frame.
    final gold = vm.Vector4(0.95, 0.80, 0.45, 1.0);
    scene.add(sphere(-0.75, 0.75, gold, 0.0));
    scene.add(sphere(0.75, 0.75, gold, 0.4));
    scene.add(sphere(-0.75, -0.75, gold, 0.9));
    scene.add(sphere(0.75, -0.75, vm.Vector4(0.97, 0.97, 0.97, 1.0), 0.0));
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0, 4.2),
        target: vm.Vector3.zero(),
      ),
    );
  }, preload: loadPrebakedIbl),

  // A baked lightmap beside its control. The left quad takes its diffuse
  // ambient from the environment's spherical harmonics; the middle one, same
  // material otherwise, replaces that ambient with a bake on UV1 scaled by a
  // nonneutral intensity. The small right quad carries an RGBM-encoded bake,
  // so the decode branch renders too; its falloff lives in the alpha, so
  // reading it as plain linear radiance flattens the hot core into a
  // near-uniform bright patch.
  SmokeScene('baked_lightmap', () {
    final scene = Scene();
    final geometry = _lightmapQuad();
    PhysicallyBasedMaterial base() =>
        PhysicallyBasedMaterial(definition: _lightmapDefinition)
          ..baseColorFactor = vm.Vector4(0.82, 0.82, 0.84, 1.0)
          ..metallicFactor = 0.0
          ..roughnessFactor = 0.85
          ..vertexColorWeight = 0.0
          ..doubleSided = true;
    void quad(double x, double size, PhysicallyBasedMaterial material) {
      scene.add(
        Node(mesh: Mesh(geometry, material))
          ..localTransform =
              vm.Matrix4.translation(vm.Vector3(x, 0, 0)) *
              vm.Matrix4.diagonal3Values(size, size, size),
      );
    }

    // Reads control, bake, RGBM bake in the frame.
    quad(-1.35, 1.05, base());
    quad(
      -0.05,
      1.05,
      base()
        ..lightmapTexture = _gradientLightmap()
        ..lightmapIntensity = 1.9,
    );
    quad(
      1.35,
      0.75,
      base()
        ..lightmapTexture = _rgbmLightmap()
        ..lightmapRgbm = true,
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0, 5.4),
        target: vm.Vector3.zero(),
      ),
    );
  }),

  // Cascaded shadows down a long corridor, with the first split pinned and a
  // wide overlap. Splits land about five, ten, and seventeen units out, so
  // three hand-offs cross the near half of the corridor where there is screen
  // area to read them. A rail running the whole length casts one continuous
  // shadow stripe over all three, and the pillars sample each depth range; the
  // hand-offs must read as a smooth softening, not as stripes or a hard seam.
  SmokeScene('cascade_shaping', () {
    final scene = Scene();
    // A dim ambient, so the cast shadows carry real contrast against the sun
    // rather than washing out.
    scene.environmentIntensity = 0.3;
    scene.add(
      _directionalLightNode(
        // Grazing and pointed back toward the camera, so shadows are long and
        // fall in front of their casters instead of hiding behind them.
        vm.Vector3(-0.34, -0.62, 0.71),
        DirectionalLight(
          intensity: 3.5,
          castsShadow: true,
          shadowMaxDistance: 26.0,
          shadowCascadeCount: 4,
          firstCascadeFarBound: 5.0,
          cascadeOverlap: 0.3,
          // Below the default, so each cascade's own texel size is visible and
          // a hand-off has something to blend between.
          shadowMapResolution: 512,
          shadowSoftness: 0.06,
        ),
      ),
    );
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.62, 0.61, 0.58, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.9
      ..vertexColorWeight = 0.0;
    // A narrow strip rather than a broad field, so the frame corners stay the
    // magenta clear while the corridor runs to the horizon.
    scene.add(
      Node(mesh: Mesh(PlaneGeometry(width: 3.5, depth: 44.0), material))
        ..localTransform = vm.Matrix4.translation(vm.Vector3(0, 0, -14.0)),
    );
    // The rail whose unbroken shadow crosses every hand-off.
    scene.add(
      Node(
        mesh: Mesh(CuboidGeometry(vm.Vector3(0.14, 0.14, 32.0)), material),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0.95, 1.35, -10.0)),
    );
    final pillar = CuboidGeometry(vm.Vector3(0.24, 1.7, 0.24));
    for (var i = 0; i < 9; i++) {
      scene.add(
        Node(mesh: Mesh(pillar, material))
          ..localTransform = vm.Matrix4.translation(
            vm.Vector3(i.isEven ? 0.55 : -0.55, 0.85, 4.0 - i * 4.0),
          ),
      );
    }
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 3.2, 9.0),
        target: vm.Vector3(0, 0.5, -12.0),
      ),
    );
  }),

  // Per-instance custom attributes: one instanced grid whose `.fmat` declares a
  // vec4 tint and a float, each instance carrying its own values. The tint
  // sweeps red to blue across the grid and dark to bright along it, and the
  // float lifts each cube (vertex stage) while ramping its gloss (fragment
  // stage), so a mispacked instance record scrambles the gradient or flattens
  // the staircase. The light casts, and the shadow pass runs the same vertex
  // variant, so each cube's shadow follows it up the staircase.
  SmokeScene('instance_attributes', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.35, -1.0, -0.45),
        DirectionalLight(
          intensity: 2.5,
          castsShadow: true,
          shadowMaxDistance: 20.0,
        ),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.8, depth: 3.8),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.62, 0.62, 0.62, 1.0)
            ..roughnessFactor = 0.9,
        ),
      ),
    );
    const n = 5;
    const spacing = 0.72;
    final grid = InstancedMesh(
      geometry: CuboidGeometry(vm.Vector3(0.44, 0.44, 0.44)),
      material: _fmatMaterial('InstanceGrid'),
    );
    for (var row = 0; row < n; row++) {
      for (var col = 0; col < n; col++) {
        final u = col / (n - 1), v = row / (n - 1);
        final index = grid.addInstance(
          vm.Matrix4.translation(
            vm.Vector3((col - 2) * spacing, 0.22, (row - 2) * spacing),
          ),
        );
        grid.setInstanceAttribute(
          index,
          'tint',
          vm.Vector4(0.9 * u, 0.15 + 0.6 * v, 0.9 * (1.0 - u), 1.0),
        );
        grid.setInstanceAttribute(index, 'lift', (u + v) * 0.5);
      }
    }
    scene.add(Node()..addComponent(InstancedMeshComponent(grid)));
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 4.0, 4.2),
        target: vm.Vector3.zero(),
      ),
    );
  }, preload: loadSmokeMaterials),
  // Parallax occlusion on three brick planes at a grazing angle. Left, the
  // standard shader with self-shadowing: the mortar lines shift with the view,
  // the bricks hide the mortar behind their near edges, and the low sun
  // darkens the mortar on the bricks' far side. Middle, the same textures with
  // parallax off, a flat print. Right, the physical shader (a clearcoat puts it
  // there) with the same relief. The planes carry no tangents, so every march
  // runs on the derivative frame.
  SmokeScene('parallax_occlusion', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.55, -0.45, -0.7),
        DirectionalLight(intensity: 2.5),
      ),
    );
    final bricks = _brickTextures();
    PhysicallyBasedMaterial material(
      double parallaxScale, {
      bool clearcoat = false,
    }) =>
        PhysicallyBasedMaterial(
            definition: clearcoat
                ? _parallaxClearcoatDefinition
                : _parallaxDefinition,
            baseColorTexture: bricks.color,
            normalTexture: bricks.normalHeight,
          )
          ..metallicFactor = 0.0
          ..roughnessFactor = 0.75
          ..vertexColorWeight = 0.0
          ..parallaxScale = parallaxScale;
    void plane(double x, PhysicallyBasedMaterial material) {
      scene.add(
        Node(mesh: Mesh(PlaneGeometry(width: 1.0, depth: 1.4), material))
          ..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0, 0)),
      );
    }

    // World x runs right on screen from a camera on +z.
    plane(-1.1, material(0.04)..parallaxShadowStrength = 1.0);
    plane(0.0, material(0.0));
    plane(1.1, material(0.04, clearcoat: true)..clearcoat = 0.5);
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 1.1, 2.9),
        target: vm.Vector3(0, -0.1, 0),
      ),
    );
  }, preload: () => Scene.preload(parallaxOcclusion: true)),
  // Silhouette parallax on a brick box over a ground plane. Every face maps
  // the unit UV square, so the bound is the unit box: the box's outline
  // follows the mortar where a ray would leave a face before reaching the
  // recessed field, and its shadow on the ground is cut the same way.
  SmokeScene('parallax_silhouette', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.7, -1.0, 0.45),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.0, depth: 3.0),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.75, 0.75, 0.75, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    final bricks = _brickTextures();
    scene.add(
      Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(1, 1, 1)),
            PhysicallyBasedMaterial(
                definition: _parallaxDefinition,
                baseColorTexture: bricks.color,
                normalTexture: bricks.normalHeight,
              )
              ..metallicFactor = 0.0
              ..roughnessFactor = 0.75
              ..vertexColorWeight = 0.0
              ..parallaxScale = 0.08
              ..parallaxSilhouette = ParallaxSilhouette.unit,
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0, 0.55, 0)) *
            vm.Matrix4.rotationY(0.6),
    );
    return (scene: scene, camera: _shadowCamera());
  }, preload: () => Scene.preload(parallaxOcclusion: true)),
  // Triplanar mapping on posts three times as tall as they are wide, over a
  // ground that catches their shadows. Far left, bricks by the mesh's UVs,
  // stretched up the tall faces. Next, the same textures by triplanar
  // projection, square on every face. Then a sphere on the physical shader
  // (a clearcoat puts it there), and last a post cut by an alpha mask read
  // the same way, whose holes show in its shadow too. In front, two cubes
  // with one raised letter to a face, which reads upright and unmirrored on
  // each and is lit from the light's side. The left one is the built-in
  // material, the right one a material of its own on the triplanar include.
  SmokeScene('triplanar', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(-0.7, -1.0, 0.45),
        // Sharp enough that the holes in the cut post show in its shadow.
        DirectionalLight(
          intensity: 3.0,
          castsShadow: true,
          shadowMaxDistance: 20.0,
          shadowSoftness: 0.01,
        ),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.0, depth: 3.0),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.75, 0.75, 0.75, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    final bricks = _brickTextures();
    PhysicallyBasedMaterial brick(
      double triplanarScale, {
      bool clearcoat = false,
    }) =>
        PhysicallyBasedMaterial(
            definition: clearcoat
                ? _triplanarClearcoatDefinition
                : _triplanarDefinition,
            baseColorTexture: bricks.color,
            normalTexture: bricks.normalHeight,
          )
          ..metallicFactor = 0.0
          ..roughnessFactor = 0.75
          ..vertexColorWeight = 0.0
          ..triplanarScale = triplanarScale;
    void post(double x, PhysicallyBasedMaterial material, {double y = 0.6}) {
      scene.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(0.4, 1.2, 0.4)), material))
          ..localTransform =
              vm.Matrix4.translation(vm.Vector3(x, y, 0)) *
              vm.Matrix4.rotationY(0.5),
      );
    }

    post(-1.05, brick(0.0));
    post(-0.4, brick(1.0));
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 0.35),
          brick(1.0, clearcoat: true)..clearcoat = 0.6,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0.35, 0.35, 0.3)),
    );
    post(
      1.05,
      PhysicallyBasedMaterial(
          definition: _triplanarDefinition,
          baseColorTexture: _holeCheckerTexture(),
        )
        ..metallicFactor = 0.0
        ..roughnessFactor = 0.6
        ..vertexColorWeight = 0.0
        ..alphaMode = AlphaMode.mask
        ..doubleSided = true
        ..triplanarScale = 1.0,
      // Sunk a little, or its double-sided base ties with the ground in depth.
      y: 0.59,
    );
    // Half a unit wide at two repeats a unit, on the half-unit grid, so each
    // face holds one letter.
    final letter = _letterTextures();
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.5, 0.5, 0.5)),
          PhysicallyBasedMaterial(
              definition: _triplanarDefinition,
              baseColorTexture: letter.color,
              normalTexture: letter.normal,
            )
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.6
            ..vertexColorWeight = 0.0
            ..triplanarScale = 2.0,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(-0.75, 0.25, 0.75)),
    );
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.5, 0.5, 0.5)),
          _triplanarIncludeMaterial!
            ..parameters.setTextureSource('albedo_texture', letter.color)
            ..parameters.setTextureSource('normal_texture', letter.normal),
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(0.25, 0.25, 1.25)),
    );
    return (scene: scene, camera: _shadowCamera());
  }, preload: _loadTriplanarInclude),
  // Triplanar mapping fixed to the mesh, on every kind of vertex stage. At
  // the back, one skinned and morphed mesh at rest and posed, then an
  // unskinned morphed one: the bricks bend and bulge with each mesh and sit
  // on the same spots of the rest and posed copies. In front, two turned
  // cubes that share a mesh and material and so draw as one batch, and two
  // instances of an instanced mesh. Every cube face shows four letters
  // upright in the cube's own frame, however the cube is turned.
  SmokeScene(
    'triplanar_object',
    () {
      final scene = Scene();
      scene.add(
        _directionalLightNode(
          vm.Vector3(-0.35, -0.6, -0.7),
          DirectionalLight(intensity: 3.0),
        ),
      );
      final bricks = _brickTextures();
      final brick =
          PhysicallyBasedMaterial(
              definition: _triplanarDefinition,
              baseColorTexture: bricks.color,
              normalTexture: bricks.normalHeight,
            )
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.75
            ..vertexColorWeight = 0.0
            ..triplanarScale = 1.5
            ..triplanarSpace = TriplanarSpace.object;
      // A copy of a shared model with every mesh drawn by [brick].
      Node bricked(Node model, double x) {
        final copy = model.clone();
        for (final node in copy.meshNodes) {
          for (final primitive in node.mesh!.primitives) {
            primitive.material = brick;
          }
        }
        return Node()
          ..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0, 0))
          ..add(copy);
      }

      scene.add(bricked(_morphSkinnedRest!, -1.1));
      scene.add(bricked(_morphSkinnedModel!, 0.8));
      scene.add(bricked(_morphUnskinnedModel!, 2.4));

      // Half a unit wide at four repeats a unit, so each face spans two
      // repeats and holds four whole letters.
      final letter = _letterTextures();
      final lettered =
          PhysicallyBasedMaterial(
              definition: _triplanarDefinition,
              baseColorTexture: letter.color,
              normalTexture: letter.normal,
            )
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.6
            ..vertexColorWeight = 0.0
            ..triplanarScale = 4.0
            ..triplanarSpace = TriplanarSpace.object;
      final box = CuboidGeometry(vm.Vector3(0.5, 0.5, 0.5));
      vm.Matrix4 turned(double x, double yaw, double pitch) =>
          vm.Matrix4.translation(vm.Vector3(x, 0.4, 3.2)) *
          vm.Matrix4.rotationY(yaw) *
          vm.Matrix4.rotationX(pitch);
      scene.add(
        Node(mesh: Mesh(box, lettered))
          ..localTransform = turned(-0.6, 0.5, 0.3),
      );
      scene.add(
        Node(mesh: Mesh(box, lettered))
          ..localTransform = turned(0.2, -0.7, 0.0),
      );
      final instanced = InstancedMesh(
        geometry: CuboidGeometry(vm.Vector3(0.5, 0.5, 0.5)),
        material: lettered,
      );
      instanced
        ..addInstance(turned(1.0, 0.9, -0.3))
        ..addInstance(turned(1.8, -0.2, 0.5));
      scene.add(Node()..addComponent(InstancedMeshComponent(instanced)));
      return (
        scene: scene,
        camera: PerspectiveCamera(
          position: vm.Vector3(0.6, 2.2, 7.8),
          target: vm.Vector3(0.6, 0.9, 0.6),
        ),
      );
    },
    preload: () async {
      await loadMorphSkinnedModel();
      await Scene.preload(triplanar: true);
    },
  ),
  // Text drawn in the scene from glyph outlines: a metallic line standing on
  // a floor that catches its glyph-shaped shadow, an unlit two-color line
  // above it with an underline, a strikethrough and an overline, a label
  // lying on the floor with a selection outline around its glyphs, a line
  // under a custom .fmat with a text variant and an outline, COLRv1 color
  // glyphs with gradients, and small glowing text turned away from the eye.
  // The unlit line casts a soft drop shadow. Text faces +z, toward the
  // camera.
  SmokeScene('scene_text', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        vm.Vector3(0.6, -0.6, -0.5),
        // Sharp enough that strokes a few centimeters wide keep their shape.
        DirectionalLight(
          intensity: 3.0,
          castsShadow: true,
          shadowMaxDistance: 20.0,
          shadowSoftness: 0.01,
        ),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 2.4, depth: 2.4),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.78, 0.80, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      ),
    );
    TextRunStyle style(double size, int color) =>
        TextRunStyle(size: size, color: color);
    Node add(TextComponent text, vm.Matrix4 transform) {
      final node = Node(localTransform: transform)..addComponent(text);
      scene.add(node);
      return node;
    }

    final fonts = _sceneTextFonts!;
    add(
      TextComponent(
        TextLayout(fonts, [StyledText('AVATo', style(72, 0xffffffff))]),
        material: PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(1.0, 0.78, 0.34, 1.0)
          ..metallicFactor = 1.0
          ..roughnessFactor = 0.3,
        anchorY: 1,
      ),
      vm.Matrix4.translationValues(0, 0.01, 0),
    );
    add(
      TextComponent(
        TextLayout(fonts, [
          StyledText(
            'TVA ',
            style(40, 0xffff5a3c).copyWith(underline: true, overline: true),
          ),
          StyledText(
            'o\u2218o',
            style(40, 0xff3cd2ff).copyWith(strikethrough: true),
          ),
        ]),
        anchorY: 1,
        shadow: const TextShadow(dx: 3, dy: 4, blur: 2, color: 0xa0000000),
      ),
      vm.Matrix4.translationValues(0, 0.9, -0.1),
    );
    // Facing up, its top away from the camera.
    final label = add(
      TextComponent(
        TextLayout(fonts, [StyledText('TAVo', style(48, 0xffffffff))]),
        material: PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(0.25, 0.55, 1.0, 1.0)
          ..roughnessFactor = 0.5,
      ),
      vm.Matrix4.translationValues(0, 0.005, 0.85)..rotateX(-math.pi / 2),
    );
    label.highlightColor = vm.Vector4(1.0, 0.85, 0.1, 1.0);
    add(
      TextComponent(
        TextLayout(fonts, [
          StyledText(
            '\uE001\uE002\uE003\uE004',
            TextRunStyle(family: 'Color', size: 44, color: 0xff20c060),
          ),
        ]),
        anchorY: 1,
      ),
      vm.Matrix4.translationValues(1.0, 0.01, 1.3),
    );
    add(
      TextComponent(
        TextLayout(fonts, [StyledText('TOTAVA', style(36, 0xffffffff))]),
        material: _textBandsMaterial,
        anchorY: 1,
        outline: const TextOutline(width: 2.5, color: 0xff101830),
      ),
      vm.Matrix4.translationValues(-0.95, 1.3, -0.3)..rotateY(0.5),
    );
    add(
      TextComponent(
        TextLayout(fonts, [
          StyledText('AVATo TVA o\u2218', style(14, 0xffffffff)),
        ]),
        shadow: const TextShadow(blur: 2.5, spread: 0.5, color: 0xd0ffc030),
      ),
      vm.Matrix4.translationValues(0.95, 1.3, -0.3)..rotateY(-0.6),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(1.3, 2.0, 3.6),
        target: vm.Vector3(0, 0.4, 0),
      ),
    );
  }, preload: loadSceneText),
  // Retained 2D over a lit cube, drawn after anti-aliasing. The cube renders
  // through the scene's camera, which is the Camera2D's orthographic view
  // since no 3D camera claims it. The default layer (follow 1) holds a
  // y-sorted row (the higher box behind), a sort group whose parts never
  // interleave with the rock between their z values, a turned and a mirrored
  // sprite, and a half-transparent tinted pair. A parallax strip on layer -1
  // follows the camera at half speed, and a heads-up sprite on layer 2 stays
  // in the top left corner, drawn from a 16 texel image at 6 pixels a texel
  // with nearest filtering.
  SmokeScene('canvas_layers', () {
    final scene = Scene();
    scene.add(_cuboid(vm.Vector4(0.85, 0.30, 0.20, 1.0), 0.1, 0.5));
    scene.add(Node2D(position: vm.Vector2(0.3, 0.1))..addComponent(Camera2D()));
    scene.add(
      Node2D()
        ..ySort = true
        ..addAll([
          _sprite2D(x: -1.9, y: 0.9),
          _sprite2D(x: -1.6, y: 0.6),
          _sprite2D(x: -1.3, y: 0.3),
        ]),
    );
    scene.add(_sprite2D(x: 0.75, y: 1.15, size: 0.5, z: 3));
    scene.add(
      _sprite2D(x: 0.4, y: 1.0, z: 1)
        ..sortGroup = true
        ..addAll([
          _sprite2D(x: 0.3, y: 0.2, size: 0.4, z: 5),
          _sprite2D(x: -0.3, y: -0.2, size: 0.4, z: -5),
        ]),
    );
    scene.add(_sprite2D(x: 1.6, y: -0.8, rotation: 0.6, size: 0.8));
    scene.add(_sprite2D(x: -1.2, y: -1.2, size: 0.8, flipX: true));
    scene.add(
      Node2D(position: vm.Vector2(0.4, -1.6))
        ..modulate.setValues(0.4, 1, 1, 0.6)
        ..addAll([
          _sprite2D(x: -0.25, y: 0, size: 0.6),
          _sprite2D(x: 0.25, y: 0.15, size: 0.6),
        ]),
    );
    scene.add(
      Node2D(position: vm.Vector2(0, -2.25))
        ..addComponent(CanvasLayer(layer: -1, followFactor: 0.5))
        ..add(_sprite2D(x: 0, y: 0, size: 1)..scale2D = vm.Vector2(5, 0.3)),
    );
    scene.add(
      Node2D()
        ..addComponent(CanvasLayer(layer: 2, followFactor: 0))
        ..add(
          _sprite2D(x: -1.9, y: 1.9, size: 0.96, filter: CanvasFilter.nearest),
        ),
    );
    return (scene: scene, camera: scene.camera!);
  }, preload: () => Scene.preload(canvas: true)),
  // 2D draws with a material from a .fmat. The top row is the plain sprite,
  // the material, and the material with its feature on, which swaps the
  // bands. The bottom row is a turned and tinted sprite with it, text with
  // one that has other parameter values, and a draw list's rect, circle and
  // stroked round rect with that one.
  SmokeScene('canvas_material', () {
    final scene = Scene();
    scene.add(_cuboid(vm.Vector4(0.85, 0.30, 0.20, 1.0), 0.1, 0.5));
    scene.add(Node2D()..addComponent(Camera2D()));
    Node2D sprite(double x, double y, Material2D? material) {
      final node = _sprite2D(x: x, y: y, size: 1.0);
      node.getComponent<Sprite2D>()!.material = material;
      return node;
    }

    scene.add(sprite(-1.4, 0.8, null));
    scene.add(sprite(0.0, 0.8, _canvasBands));
    scene.add(sprite(1.4, 0.8, _canvasBandsInverted));
    scene.add(
      sprite(-1.4, -0.8, _canvasBands)
        ..rotation2D = 0.5
        ..modulate.setValues(0.6, 1, 1, 1),
    );
    // Text from glyph curves, then a rect (a quad), a circle and a stroked
    // round rect (shapes) in one list, each drawn with a material.
    scene.add(
      Node2D(position: vm.Vector2(0.0, -0.8))..addComponent(
        Text2D(
          TextLayout(_sceneTextFonts!, [
            StyledText('AV', const TextRunStyle(size: 90, color: 0xFFFFFFFF)),
          ]),
        )..material = _canvasBandsFine,
      ),
    );
    scene.add(
      Node2D(position: vm.Vector2(1.4, -0.8))..addComponent(
        DrawList2DComponent(
          onDraw: (list) => list
            ..drawRect(
              const Rect2D.fromLTWH(-50, -50, 100, 100),
              const Rgba.fromArgb32(0xFF3070E0),
            )
            ..drawCircle(
              vm.Vector2(-15, -15),
              30,
              const Rgba.fromArgb32(0xFFE03020),
            )
            ..drawRRect(
              RRect2D.fromRectAndRadius(
                const Rect2D.fromLTWH(-5, -5, 50, 50),
                12,
              ),
              const Rgba.fromArgb32(0xFFFFFFFF),
              strokeWidth: 8,
            ),
        )..material = _canvasBandsFine,
      ),
    );
    return (scene: scene, camera: scene.camera!);
  }, preload: _loadCanvasMaterials),
  // The terrain system: a sculpted 2x2-region heightfield whose slope rule puts
  // flat grass beside brick-textured cliffs projected from the side, with a
  // painted patch of cobbles that blends in by height, a hole lit through to
  // the floor below, and a prop standing on a queried height.
  SmokeScene('terrain', () {
    final scene = Scene();
    final bricks = _terrainTile(cobbles: false);
    final cobbles = _terrainTile(cobbles: true);
    final terrain = TerrainComponent(
      data: TerrainData(regionSize: 16, resolution: 65),
      palette: TerrainPalette(
        tileSize: 128,
        layers: [
          TerrainLayer(name: 'Grass', color: vm.Vector4(0.10, 0.20, 0.04, 1)),
          TerrainLayer(
            name: 'Bricks',
            color: vm.Vector4(0.75, 0.32, 0.2, 1),
            albedoTexture: bricks.albedo,
            normalTexture: bricks.normal,
            wallProjection: true,
            tiling: 0.5,
            roughness: 0.9,
          ),
          TerrainLayer(
            name: 'Cobbles',
            color: vm.Vector4(0.35, 0.36, 0.4, 1),
            albedoTexture: cobbles.albedo,
            normalTexture: cobbles.normal,
            heightInAlbedoAlpha: true,
            tiling: 0.4,
            roughness: 0.7,
          ),
        ],
      ),
    );
    final data = terrain.data;
    for (var z = -1; z <= 0; z++) {
      for (var x = -1; x <= 0; x++) {
        data.addRegion(TerrainRegionCoord(x, z));
      }
    }
    // A broad hill, a ridge steep enough for the autoshader's rock, a
    // flattened plateau, and a bowl. Fixed dabs, no randomness.
    sculptTerrain(
      data,
      brush: const TerrainBrush(radius: 7, strength: 5),
      x: 4,
      z: 4,
    );
    for (var i = 0; i < 3; i++) {
      sculptTerrain(
        data,
        brush: const TerrainBrush(radius: 3.5, strength: 4, falloff: 0.3),
        x: -7.0 + i * 3.0,
        z: -6,
      );
    }
    sculptTerrain(
      data,
      brush: const TerrainBrush(
        kind: TerrainBrushKind.flatten,
        radius: 5,
        strength: 1,
        targetHeight: 2.5,
      ),
      x: -7,
      z: 7,
    );
    sculptTerrain(
      data,
      brush: const TerrainBrush(radius: 5, strength: -2.5),
      x: 7,
      z: -7,
    );
    // Cobbles painted over the near flat ground, soft at the rim, and a hole.
    for (var i = 0; i < 3; i++) {
      paintTerrainLayer(
        data,
        brush: const TerrainBrush(radius: 5, strength: 1, falloff: 0.4),
        layer: 2,
        x: 9,
        z: 10,
      );
    }
    paintTerrainHole(
      data,
      brush: const TerrainBrush(radius: 2.5, falloff: 1),
      hole: true,
      x: -1,
      z: 10,
    );
    scene.add(Node(name: 'terrain')..addComponent(terrain));

    // A pale floor under the hole, which the sun reaches only through it.
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(12, 0.2, 10)),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.9, 0.8, 0.3, 1.0)
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(-1, -1.2, 10)),
    );

    // A prop resting on the queried ground height, casting onto the hill.
    final propHeight = terrain.heightAt(2, 0) ?? 0;
    scene.add(
      Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(1.2, 1.2, 1.2)),
            PhysicallyBasedMaterial()
              ..baseColorFactor = vm.Vector4(0.75, 0.3, 0.2, 1.0)
              ..roughnessFactor = 0.6
              ..vertexColorWeight = 0.0,
          ),
        )
        ..localTransform = vm.Matrix4.translation(
          vm.Vector3(2, propHeight + 0.6, 0),
        ),
    );
    scene.add(
      _directionalLightNode(
        vm.Vector3(0.75, -0.9, -0.35),
        DirectionalLight(intensity: 3.0, castsShadow: true),
      ),
    );
    // The depth prepass has to see the hole and the ground's slopes too.
    scene.ambientOcclusion.enabled = true;
    return (
      scene: scene,
      camera: PerspectiveCamera(
        // Back far enough that a phone's narrow frame clears the corners.
        position: vm.Vector3(25, 18.75, 30),
        target: vm.Vector3(0, 0, 0),
      ),
    );
  }),
  // The stylized materials in one frame, which are cel shading by bands and
  // by a ramp texture, each with an outline, a material capture, and the
  // normal and depth debug looks.
  SmokeScene('stylized_materials', () {
    final scene = Scene();
    final [toon, outline, rampToon, matcap, normals, depth] =
        _stylizedMaterials!;
    final sphere = SphereGeometry(radius: 0.6);
    void place(Mesh mesh, double x, double y) => scene.add(
      Node(mesh: mesh)
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(x, y, 0)) *
            vm.Matrix4.rotationY(0.6) *
            vm.Matrix4.rotationX(0.3),
    );
    Mesh outlined(FmatMaterial surface) => Mesh.primitives(
      primitives: [
        MeshPrimitive(sphere, surface),
        MeshPrimitive(sphere, outline),
      ],
    );
    place(outlined(toon), -1.45, 0.75);
    place(outlined(rampToon), 0.0, 0.75);
    place(Mesh(sphere, matcap), 1.45, 0.75);
    final box = CuboidGeometry(vm.Vector3(0.95, 0.95, 0.95));
    place(Mesh(box, normals), -0.8, -0.8);
    place(Mesh(box, depth), 0.8, -0.8);
    // A bar between the light and the first ball, whose shadow bands with
    // the ball's own terminator.
    scene.add(
      Node(
        mesh: Mesh(
          CuboidGeometry(vm.Vector3(0.12, 0.12, 1.6)),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.6, 0.6, 0.65, 1.0)
            ..vertexColorWeight = 0.0,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(-2.05, 1.3, 0.9)),
    );
    scene.add(
      _directionalLightNode(
        vm.Vector3(0.6, -0.55, -0.6),
        DirectionalLight(intensity: 3.0, castsShadow: true),
      ),
    );
    return (
      scene: scene,
      camera: PerspectiveCamera(
        position: vm.Vector3(0, 0, 5.6),
        target: vm.Vector3(0, 0, 0),
      ),
    );
  }, preload: _loadStylizedMaterials),
  // The stylized post effects, each on a copy of one small scene in a three
  // by three grid, around an untouched copy in the middle. Row by row:
  // pixelation, halftone, dot screen, glitch, none, edge detection,
  // afterimage, scanlines, and a wipe half way in from a flat color.
  SmokeScene(
    'stylized_effects',
    () {
      final tiles = _effectTileScenes = [
        _effectTileScene(PixelationEffect(pixelSize: 6)),
        _effectTileScene(HalftoneEffect(dotSpacing: 7)),
        _effectTileScene(DotScreenEffect(dotSpacing: 6)),
        // A rate of 0 holds the fault on one pattern.
        _effectTileScene(GlitchEffect(strength: 1, bands: 9, rate: 0)),
        _effectTileScene(null),
        _effectTileScene(
          EdgeDetectEffect(
            edgeColor: const Rgba(0.05, 0.05, 0.2),
            backgroundColor: const Rgba(0.96, 0.94, 0.88),
            backgroundMix: 1,
            thickness: 1.5,
          ),
        ),
        _effectTileScene(AfterimageEffect()),
        _effectTileScene(ScanlinesEffect(lineSpacing: 5, intensity: 0.6)),
        _effectTileScene(
          SceneTransitionEffect(
            style: SceneTransitionStyle.wipe,
            progress: 0.5,
            softness: 0.15,
            fromColor: const Rgba(0.1, 0.2, 0.5),
          ),
        ),
      ];
      // Close in, since each copy gets a ninth of the frame.
      return (
        scene: tiles[4],
        camera: PerspectiveCamera(
          position: vm.Vector3(1.9, 1.3, 2.6),
          target: vm.Vector3(0, 0, 0),
        ),
      );
    },
    fullCoverage: true,
    paint: (scene, camera, canvas, size) {
      final tiles = _effectTileScenes!;
      final tile = Size(size.width / 3, size.height / 3);
      for (var i = 0; i < tiles.length; i++) {
        tiles[i].render(
          camera,
          canvas,
          viewport: Offset((i % 3) * tile.width, (i ~/ 3) * tile.height) & tile,
        );
      }
    },
  ),
  // A section through closed meshes. A clip plane facing the camera and a
  // section box that trims the tops cut a torus, a cuboid traced by crease
  // edge lines, and a sphere blended after its own depth draw, and the cut
  // faces of the opaque ones are filled. The ground opts out of the cut and takes the cut shapes'
  // shadows. The torus is mapped by triplanar projection, and a cutout post
  // mapped the same way is cut by the passes of its own. One scene covers the
  // clip test in the color, depth and shadow passes, the stencil cap fill,
  // and edge lines on every backend.
  SmokeScene('section', () {
    final scene = Scene();
    scene.add(
      _directionalLightNode(
        // Shadows fall toward the camera, where the cut shows in them.
        vm.Vector3(0.35, -1.0, 0.7),
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 3.2, depth: 3.2),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.78, 0.78, 0.80, 1.0)
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.9
            ..vertexColorWeight = 0.0
            ..clipsToScene = false
            ..capsSections = false,
        ),
      ),
    );
    PhysicallyBasedMaterial surface(vm.Vector4 color) =>
        PhysicallyBasedMaterial()
          ..baseColorFactor = color
          ..metallicFactor = 0.0
          ..roughnessFactor = 0.55
          ..vertexColorWeight = 0.0;
    scene.add(
      Node(
        mesh: Mesh(
          TorusGeometry(radius: 0.55, tubeRadius: 0.22),
          PhysicallyBasedMaterial(
              definition: _triplanarDefinition,
              baseColorTexture: _brickTextures().color,
            )
            ..metallicFactor = 0.0
            ..roughnessFactor = 0.55
            ..vertexColorWeight = 0.0
            ..triplanarScale = 2.0,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(-0.6, 0.3, -0.3)),
    );
    // Open where its texture is clear, so it has no inside to fill.
    scene.add(
      Node(
          mesh: Mesh(
            CuboidGeometry(vm.Vector3(0.3, 0.9, 0.3)),
            PhysicallyBasedMaterial(
                definition: _triplanarDefinition,
                baseColorTexture: _holeCheckerTexture(),
              )
              ..metallicFactor = 0.0
              ..roughnessFactor = 0.6
              ..vertexColorWeight = 0.0
              ..alphaMode = AlphaMode.mask
              ..doubleSided = true
              ..capsSections = false
              ..triplanarScale = 2.0,
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(-1.2, 0.45, 0.3)) *
            vm.Matrix4.rotationY(0.5),
    );
    final box = CuboidGeometry(vm.Vector3(0.8, 0.8, 0.8));
    scene.add(
      Node(
          mesh: Mesh.primitives(
            primitives: [
              MeshPrimitive(box, surface(vm.Vector4(0.9, 0.85, 0.7, 1.0))),
              const MeshEdges(width: 0.02).primitiveFor(box)!,
            ],
          ),
        )
        ..localTransform =
            vm.Matrix4.translation(vm.Vector3(0.7, 0.42, 0.0)) *
            vm.Matrix4.rotationY(0.5),
    );
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 0.32),
          surface(vm.Vector4(0.2, 0.8, 0.35, 0.5))
            ..alphaMode = AlphaMode.blend
            ..blending = MaterialBlending.depthPrepass
            ..doubleSided = true,
        ),
      )..localTransform = vm.Matrix4.translation(vm.Vector3(-0.05, 0.34, 0.35)),
    );
    // Keeps what is behind z = 0.3, as seen from the camera.
    scene.clipPlanes = [vm.Plane.normalconstant(vm.Vector3(0, 0, -1), 0.3)];
    // Trims the top of the cuboid, and on its own cuts nothing else.
    scene.sectionBox = SectionBox(
      center: vm.Vector3(0, 0.3, 0),
      halfExtents: vm.Vector3(1.55, 0.36, 1.55),
    );
    scene.sectionCapMaterial = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.9, 0.35, 0.15, 1.0)
      ..metallicFactor = 0.0
      ..roughnessFactor = 0.8
      ..vertexColorWeight = 0.0;
    return (scene: scene, camera: _shadowCamera());
  }, preload: () => Scene.preload(triplanar: true)),
  // Objects standing in their backdrop. The environment is a picture of a
  // checkered floor taken from 1.5 units up, and the ground-projected sky lays
  // it back out, so the checks come out square and one unit wide, and the red
  // ones lie under the boxes. The metal ball shows the
  // rectangle, ellipse and ring light formers of the baked studio light, and
  // the shadow catcher darkens the sky's floor under all three.
  SmokeScene(
    'staging',
    () {
      final scene = Scene();
      scene.skyEnvironment = SkyEnvironment(
        EnvironmentSkySource(environment: EnvironmentMap.studio()),
        lightFormers: [
          LightFormer(
            position: vm.Vector3(-2.5, 1.5, 2.5),
            width: 1.2,
            height: 2.4,
            intensity: 8,
          ),
          LightFormer(
            shape: LightFormerShape.ellipse,
            position: vm.Vector3(0.6, 1.2, 3.2),
            width: 1.6,
            height: 0.8,
            roll: 0.5,
            color: vm.Vector3(1.0, 0.5, 0.2),
            intensity: 8,
          ),
          LightFormer(
            shape: LightFormerShape.ring,
            position: vm.Vector3(3.0, 2.0, 1.6),
            width: 1.8,
            height: 1.8,
            color: vm.Vector3(0.3, 0.6, 1.0),
            intensity: 10,
          ),
        ],
      );
      scene.skybox = Skybox(
        GroundedSkySource(
          height: 1.5,
          radius: 12,
          environment: _floorEnvironment!,
        ),
      );
      scene.add(
        _directionalLightNode(
          vm.Vector3(-0.5, -1.0, -0.4),
          DirectionalLight(
            intensity: 0.0,
            castsShadow: true,
            shadowMaxDistance: 20.0,
          ),
        ),
      );
      scene.add(
        Node(
          mesh: Mesh(
            PlaneGeometry(width: 8.0, depth: 8.0),
            ShadowCatcherMaterial(
              shadowIntensity: 0.7,
              aoStrength: 0.0,
              softness: 0.05,
              fadeStart: 3.0,
              fadeEnd: 4.0,
            ),
          ),
        ),
      );
      scene.add(
        Node(
          mesh: Mesh(
            SphereGeometry(radius: 0.6),
            PhysicallyBasedMaterial()
              ..baseColorFactor = vm.Vector4(0.95, 0.95, 0.95, 1.0)
              ..metallicFactor = 1.0
              ..roughnessFactor = 0.08
              ..vertexColorWeight = 0.0,
          ),
        )..localTransform = vm.Matrix4.translation(vm.Vector3(0.0, 0.6, 0.0)),
      );
      for (final x in const [-1.75, 1.25]) {
        scene.add(
          Node(
            mesh: Mesh(
              CuboidGeometry(vm.Vector3(0.5, 0.5, 0.5)),
              PhysicallyBasedMaterial()
                ..baseColorFactor = vm.Vector4(0.9, 0.9, 0.9, 1.0)
                ..metallicFactor = 0.0
                ..roughnessFactor = 0.7
                ..vertexColorWeight = 0.0,
            ),
          )..localTransform = vm.Matrix4.translation(vm.Vector3(x, 0.25, 0.25)),
        );
      }
      return (
        scene: scene,
        camera: PerspectiveCamera(
          position: vm.Vector3(0.6, 1.7, 4.2),
          target: vm.Vector3(0, 0.45, 0),
        ),
      );
    },
    preload: _loadFloorEnvironment,
    fullCoverage: true,
  ),
];

EnvironmentMap? _floorEnvironment;

/// A picture of a checkered floor under a plain sky, taken 1.5 units above the
/// floor. The checks are one unit wide, and the two that the boxes of the
/// staging scene stand on are red.
Future<void> _loadFloorEnvironment() async {
  const width = 1024, height = 512;
  final pixels = Float32List(width * height * 4);
  for (var y = 0; y < height; y++) {
    // Row 0 is straight up.
    final latitude = (0.5 - (y + 0.5) / height) * math.pi;
    for (var x = 0; x < width; x++) {
      final longitude = ((x + 0.5) / width - 0.5) * 2 * math.pi;
      var r = 0.35, g = 0.5, b = 0.75;
      if (latitude < 0) {
        final reach = 1.5 / math.tan(-latitude);
        final fx = (reach * math.cos(longitude)).floor();
        final fz = (reach * math.sin(longitude)).floor();
        final shade = reach > 12 ? 0.3 : ((fx + fz).isEven ? 0.5 : 0.12);
        final marked = fz == 0 && (fx == -2 || fx == 1);
        r = marked ? 0.7 : shade;
        g = marked ? 0.05 : shade;
        b = marked ? 0.05 : shade;
      }
      pixels.setAll((y * width + x) * 4, [r, g, b, 1.0]);
    }
  }
  _floorEnvironment = await EnvironmentMap.fromEquirectHdr(
    linearPixels: pixels,
    width: width,
    height: height,
  );
}

/// A 128 texel tile of bricks or round cobbles, its height in the albedo's
/// alpha and its normal map differenced from it.
({Texture2D albedo, Texture2D normal}) _terrainTile({required bool cobbles}) {
  const size = 128;
  double height(int x, int y) {
    final u = (x % size) / size, v = (y % size) / size;
    if (cobbles) {
      // Domes on a 4x4 grid, every other row shifted half a cell.
      final row = (v * 4).floor();
      final dx = (u * 4 + (row.isOdd ? 0.5 : 0.0)) % 1.0 - 0.5;
      final dy = (v * 4) % 1.0 - 0.5;
      return (1.0 - 4.0 * (dx * dx + dy * dy)).clamp(0.0, 1.0);
    }
    final row = (v * 8).floor();
    final dx = (u * 4 + (row.isOdd ? 0.5 : 0.0)) % 1.0;
    final dy = (v * 8) % 1.0;
    final edge = math.min(math.min(dx, 1.0 - dx) * 2.0, math.min(dy, 1.0 - dy));
    return (edge * 8.0).clamp(0.0, 1.0);
  }

  final albedo = Uint8List(size * size * 4);
  final normal = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final h = height(x, y);
      final dx = (height(x + 1, y) - height(x + size - 1, y)) * 2.0;
      final dy = (height(x, y + 1) - height(x, y + size - 1)) * 2.0;
      final scale = 1.0 / math.sqrt(dx * dx + dy * dy + 1.0);
      final i = (y * size + x) * 4;
      final shade = (90 + 120 * h).round();
      albedo.setAll(i, [shade, shade, shade, (h * 255).round()]);
      normal.setAll(i, [
        ((-dx * scale * 0.5 + 0.5) * 255).round(),
        // Green points up the image, against increasing rows.
        ((dy * scale * 0.5 + 0.5) * 255).round(),
        ((scale * 0.5 + 0.5) * 255).round(),
        255,
      ]);
    }
  }
  return (
    albedo: Texture2D.fromPixels(albedo, size, size),
    normal: Texture2D.fromPixels(
      normal,
      size,
      size,
      content: TextureContent.normal,
    ),
  );
}

/// A near red square in front of a far green wall, for the anti-aliasing
/// switch probe. Not part of [kSmokeScenes]; its test samples the center
/// pixel numerically after switching the scene from MSAA to none. Both
/// surfaces live in one mesh with the wall's triangles indexed after the
/// square's, so the draw order is fixed regardless of sorting; a frame that
/// lost its depth test paints the wall over the square and the center reads
/// green instead of red.
({Scene scene, PerspectiveCamera camera}) buildDepthPairingScene() {
  final scene = Scene()
    ..toneMapping = ToneMappingMode.linear
    ..environment = EnvironmentMap.empty();
  final positions = <double>[];
  final colors = <double>[];
  final indices = <int>[];
  // Emits a camera-facing square with both windings, so the probe does not
  // depend on the cull mode.
  void square(double half, double z, List<double> color) {
    final base = positions.length ~/ 3;
    for (final (x, y) in [
      (-half, -half),
      (half, -half),
      (half, half),
      (-half, half),
    ]) {
      positions.addAll([x, y, z]);
      colors.addAll(color);
    }
    indices.addAll([base, base + 1, base + 2, base, base + 2, base + 3]);
    indices.addAll([base, base + 2, base + 1, base, base + 3, base + 2]);
  }

  square(0.5, -2.0, [1.0, 0.0, 0.0, 1.0]);
  square(3.0, -6.0, [0.0, 1.0, 0.0, 1.0]);
  final geometry = MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    colors: Float32List.fromList(colors),
    indices: indices,
  );
  scene.add(
    Node(mesh: Mesh(geometry, UnlitMaterial()..vertexColorWeight = 1.0)),
  );
  return (
    scene: scene,
    camera: PerspectiveCamera(
      position: vm.Vector3(0, 0, 3.0),
      target: vm.Vector3(0, 0, -6.0),
    ),
  );
}

/// Renders one [SmokeScene] into a fixed-size [RepaintBoundary] over the
/// magenta clear.
/// The CPU/GPU noise parity probe (see `assets/noise_parity.fmat`). Not part
/// of [kSmokeScenes]; its test samples decoded pixel values numerically
/// instead of uploading a screenshot, so the frame never reaches the visual
/// diff service. Tone mapping and anti-aliasing are configured so the packed
/// bytes survive the display encode exactly.
({Scene scene, PerspectiveCamera camera}) buildNoiseParityScene() {
  final scene = Scene()
    ..toneMapping = ToneMappingMode.linear
    ..antiAliasingMode = AntiAliasingMode.none;
  // A camera-facing quad spanning world [-1, 1] in x/y; the material derives
  // its tile grid from world position, so no texture coordinates are needed.
  final quad = MeshGeometry.fromArrays(
    positions: Float32List.fromList([
      -1, -1, 0, 1, -1, 0, 1, 1, 0, //
      -1, -1, 0, 1, 1, 0, -1, 1, 0,
    ]),
  );
  scene.add(Node(mesh: Mesh(quad, _fmatMaterial('NoiseParity'))));
  // 45-degree vertical FOV at distance 2.6 sees a half-height of ~1.08, so
  // the quad fits with a small margin; the marker scan derives the tile
  // mapping from the frame, so exact framing does not matter.
  return (
    scene: scene,
    camera: PerspectiveCamera(
      position: vm.Vector3(0, 0, -2.6),
      target: vm.Vector3.zero(),
    ),
  );
}

class SmokeSceneView extends StatefulWidget {
  const SmokeSceneView(this.scene, {super.key});

  final SmokeScene scene;

  @override
  State<SmokeSceneView> createState() => SmokeSceneViewState();
}

class SmokeSceneViewState extends State<SmokeSceneView> {
  late final Scene _scene;
  late final Camera _camera;

  /// The rendered scene, for the test's frame diagnostics.
  Scene get scene => _scene;

  @override
  void initState() {
    super.initState();
    final setup = widget.scene.setup();
    _scene = setup.scene;
    _camera = setup.camera;

    // The first paint happens before flutter_scene's resources finish loading
    // and is skipped; this view is otherwise static, so trigger one repaint
    // once they have, including the ones that otherwise load on first use.
    Scene.preload(smaa: true).then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: smokeSceneKey,
      child: SizedBox(
        width: kSmokeSize.toDouble(),
        height: kSmokeSize.toDouble(),
        child: Container(
          color: kSmokeClear,
          child: CustomPaint(
            size: Size.infinite,
            painter: _SmokePainter(widget.scene, _scene, _camera),
          ),
        ),
      ),
    );
  }
}

class _SmokePainter extends CustomPainter {
  _SmokePainter(this.smoke, this.scene, this.camera);

  final SmokeScene smoke;
  final Scene scene;
  final Camera camera;

  @override
  void paint(Canvas canvas, Size size) {
    final step = smoke.fixedStep;
    if (step != null) scene.update(step);
    final custom = smoke.paint;
    if (custom != null) {
      custom(scene, camera, canvas, size);
      return;
    }
    scene.render(camera, canvas, viewport: Offset.zero & size);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
