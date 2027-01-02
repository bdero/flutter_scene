import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_3d/src/canvas/canvas_shaders.dart'
    show isCanvasEntryName, loadedCanvasShaderLibrary;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/on_demand_shader_bundle.dart';
import 'package:scene_3d/src/points/points_shaders.dart'
    show isPointsEntryName, loadedPointsShaderLibrary;
import 'package:scene_3d/src/shaders.dart';

/// The engine library holding the entry [name]. An optional material
/// feature's entries and the canvas and points ones live in bundles loaded
/// on demand, so this is null until the one [name] needs has loaded.
@internal
gpu.ShaderLibrary? engineShaderLibraryFor(String name) {
  if (OnDemandShaderBundle.holding(name) case final bundle?) {
    return bundle.library;
  }
  if (isCanvasEntryName(name)) return loadedCanvasShaderLibrary;
  if (isPointsEntryName(name)) return loadedPointsShaderLibrary;
  return baseShaderLibrary;
}
