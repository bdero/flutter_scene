import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene3d/src/canvas/canvas_shaders.dart'
    show isCanvasEntryName, loadedCanvasShaderLibrary;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/material/parallax_shaders.dart'
    show isParallaxEntryName, loadedParallaxShaderLibrary;
import 'package:scene3d/src/points/points_shaders.dart'
    show isPointsEntryName, loadedPointsShaderLibrary;
import 'package:scene3d/src/shaders.dart';

/// The engine library holding the entry [name]. The parallax, canvas and
/// points entries live in bundles loaded on demand, so this is null until
/// the one [name] needs has loaded.
@internal
gpu.ShaderLibrary? engineShaderLibraryFor(String name) {
  if (isParallaxEntryName(name)) return loadedParallaxShaderLibrary;
  if (isCanvasEntryName(name)) return loadedCanvasShaderLibrary;
  if (isPointsEntryName(name)) return loadedPointsShaderLibrary;
  return baseShaderLibrary;
}
