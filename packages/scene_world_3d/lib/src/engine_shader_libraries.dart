import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/canvas/canvas_shaders.dart'
    show isCanvasEntryName, loadedCanvasShaderLibrary;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/material/parallax_shaders.dart'
    show isParallaxEntryName, loadedParallaxShaderLibrary;
import 'package:flutter_scene/src/shaders.dart';

/// The engine library holding the entry [name]. The parallax and canvas
/// entries live in bundles loaded on demand, so this is null until the one
/// [name] needs has loaded.
@internal
gpu.ShaderLibrary? engineShaderLibraryFor(String name) {
  if (isParallaxEntryName(name)) return loadedParallaxShaderLibrary;
  if (isCanvasEntryName(name)) return loadedCanvasShaderLibrary;
  return baseShaderLibrary;
}
