import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';

import '../generated_assets/material_features.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import '../render/frame_transients.dart';
import '../render/uniform_slots.dart';
import 'on_demand_shader_bundle.dart';
import 'parallax_silhouette.dart';
import 'surface_layout.dart';

export 'on_demand_shader_bundle.dart'
    show materialFeatureCompiledOut, warnMaterialFeatureCompiledOut;

/// A parallax-bundle entry every build contains, used to tell a bundle this
/// engine can read from one it cannot.
@visibleForTesting
const String parallaxBundleProbeName = 'StandardParallaxFragment';

/// The bundle that holds the parallax occlusion entries.
@internal
final OnDemandShaderBundle parallaxShaderBundle = OnDemandShaderBundle(
  id: 'parallax',
  feature: MaterialFeature.parallaxOcclusion,
  entryPrefixes: [
    SurfaceLayout.parallax.standardPrefix,
    SurfaceLayout.parallax.suffix,
  ],
  probeEntry: parallaxBundleProbeName,
  shaders: 'parallax occlusion shaders',
  fallback: 'without parallax',
);

/// Whether [name] is an entry of the parallax bundle rather than the base one.
@internal
bool isParallaxEntryName(String name) => parallaxShaderBundle.holds(name);

/// The parallax shader bundle's key in the generated tree, or null when
/// nothing built it.
@visibleForTesting
Future<String?> resolveParallaxShaderBundleKey({AssetSource? bundle}) =>
    parallaxShaderBundle.resolveKey(bundle: bundle);

/// The parallax shader library once loaded, else null.
@internal
gpu.ShaderLibrary? get loadedParallaxShaderLibrary =>
    parallaxShaderBundle.library;

/// Loads the parallax shaders, for `Scene.preload`. Retries after a failure
/// and throws it. Does nothing when the build left parallax out.
@internal
Future<void> initializeParallaxShaderLibrary() =>
    parallaxShaderBundle.initialize();

/// Starts the parallax bundle loading without awaiting it, for a material
/// that has just started needing it. A failure is reported once and not
/// retried from here; the materials then draw without parallax.
@internal
void requestParallaxShaderLibrary() => parallaxShaderBundle.request();

/// Whether the parallax bundle is loading and has not arrived yet.
@internal
bool get parallaxShaderLibraryPending => parallaxShaderBundle.pending;

/// Whether a material that needs parallax can draw with it now.
@internal
bool get parallaxShaderLibraryReady => parallaxShaderBundle.ready;

/// Overrides [parallaxShaderLibraryReady] for tests with no GPU.
@visibleForTesting
bool? get debugParallaxShaderLibraryReadyOverride =>
    parallaxShaderBundle.debugReadyOverride;
@visibleForTesting
set debugParallaxShaderLibraryReadyOverride(bool? value) =>
    parallaxShaderBundle.debugReadyOverride = value;

/// Completes when an in-flight parallax load settles, successfully or not, or
/// null when none is in flight. Never completes with an error.
@internal
Future<void>? get parallaxShaderLibraryLoad => parallaxShaderBundle.load;

/// Forgets the loaded bundle and any recorded failure, for tests.
@visibleForTesting
void resetParallaxShaderLibraryForTesting() =>
    parallaxShaderBundle.resetForTesting();

final Float32List _parallaxInfoScratch = Float32List(8);
final ByteData _parallaxInfoBytes = ByteData.sublistView(_parallaxInfoScratch);

/// Packs and binds the `ParallaxInfo` block (see `shaders/parallax.glsl`) on
/// [shader], when it declares one.
@internal
void bindParallaxInfo(
  gpu.RenderPass pass,
  gpu.Shader shader,
  TransientWriter transientsBuffer, {
  required double scale,
  required int maxSteps,
  required double shadowStrength,
  required ParallaxSilhouette? silhouette,
}) {
  final slot = shader.cachedUniformSlot('ParallaxInfo');
  if (slot.sizeInBytes == null) return;
  final info = _parallaxInfoScratch
    ..[0] = scale
    ..[1] = maxSteps.toDouble()
    ..[2] = shadowStrength
    ..[3] = (silhouette?.shaderMode ?? 0).toDouble();
  final lo = silhouette?.min;
  final hi = silhouette?.max;
  info
    ..[4] = lo?.x ?? 0.0
    ..[5] = lo?.y ?? 0.0
    ..[6] = hi?.x ?? 0.0
    ..[7] = hi?.y ?? 0.0;
  pass.bindUniform(slot, transientsBuffer.emplace(_parallaxInfoBytes));
}
