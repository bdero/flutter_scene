import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene_world_3d/src/canvas/canvas_shaders.dart'
    show loadedCanvasShaderLibrary;
import 'package:scene_world_3d/src/engine_shader_libraries.dart';
import 'package:scene_world_3d/src/material/parallax_shaders.dart'
    show loadedParallaxShaderLibrary;
import 'package:scene_world_3d/src/material/shader_features.dart';
import 'package:scene_world_3d/src/shaders.dart' show loadedBaseShaderLibrary;

/// A fragment shader a material draws with under some features, either an
/// entry of the engine's shader libraries or a loaded shader.
@internal
final class FragmentVariant {
  FragmentVariant.named(this.features, String this.name) : shader = null;

  FragmentVariant.loaded(this.features, gpu.Shader this.shader) : name = null;

  final ShaderKey features;
  final String? name;
  final gpu.Shader? shader;
}

/// A material's fragment variants and the shaders loaded for them.
///
/// Named variants are looked up in the engine's libraries when first drawn
/// with. One its library lacks, or whose library has not loaded, is dropped
/// until a library loads or is replaced, so a bundle built without some twins
/// draws with the nearest variant it has.
@internal
final class FragmentVariants {
  /// Throws an [ArgumentError] when two [variants] carry the same features.
  FragmentVariants(List<FragmentVariant> variants)
    : _names = [for (final variant in variants) variant.name],
      _features = [for (final variant in variants) variant.features],
      _loaded = [for (final variant in variants) variant.shader] {
    _reset();
  }

  /// Variants that are all entries of the engine's libraries.
  FragmentVariants.named(List<ShaderVariant> variants)
    : _names = [for (final variant in variants) variant.name],
      _features = [for (final variant in variants) variant.features],
      _loaded = List.filled(variants.length, null) {
    _reset();
  }

  // The variants as declared.
  final List<String?> _names;
  final List<ShaderKey> _features;
  final List<gpu.Shader?> _loaded;

  // The variants not dropped, their shaders, and each one's declared index.
  late ShaderVariantSet _set;
  late List<gpu.Shader?> _shaders;
  late List<int> _declared;

  // The libraries the named shaders and the drops were decided against.
  gpu.ShaderLibrary? _base;
  gpu.ShaderLibrary? _parallax;
  gpu.ShaderLibrary? _canvas;

  late final bool _anyNamed = _names.any((name) => name != null);

  void _reset() {
    _declared = [for (var i = 0; i < _features.length; i++) i];
    _rebuild();
    _base = loadedBaseShaderLibrary;
    _parallax = loadedParallaxShaderLibrary;
    _canvas = loadedCanvasShaderLibrary;
  }

  void _rebuild() {
    _set = ShaderVariantSet(shaderFeatures3D, [
      for (final i in _declared)
        ShaderVariant(_names[i] ?? '#$i', _features[i]),
    ]);
    _shaders = [for (final i in _declared) _loaded[i]];
  }

  // Starts over when a library the named variants come from has loaded or
  // been replaced since they were looked up.
  void _sync() {
    if (!_anyNamed) return;
    if (identical(_base, loadedBaseShaderLibrary) &&
        identical(_parallax, loadedParallaxShaderLibrary) &&
        identical(_canvas, loadedCanvasShaderLibrary)) {
      return;
    }
    _reset();
  }

  /// Every feature some declared variant carries.
  late final ShaderKey relevant = () {
    var key = ShaderKey.empty;
    for (final features in _features) {
      key |= features;
    }
    return key;
  }();

  /// The features of the first variant declared.
  ShaderKey get firstFeatures => _features.first;

  /// The shader of the first variant declared, or null when the engine's
  /// libraries do not hold it.
  gpu.Shader? get first => exactly(_features.first);

  /// The shader of the variant carrying exactly [features], or null.
  gpu.Shader? exactly(ShaderKey features) {
    _sync();
    final variant = _set.exactly(features);
    return variant == null ? null : _shaderAt(variant.index);
  }

  /// The variant a draw needing the first-lane feature [bits] draws with.
  /// [shaderOf] gives its shader.
  ///
  /// Throws a [StateError] when no variant has a shader.
  ShaderVariant resolve(int bits) {
    _sync();
    while (true) {
      final variant = _set.resolveLanes(bits, 0);
      if (_shaderAt(variant.index) != null) return variant;
      if (_declared.length == 1) {
        throw StateError('Fragment shader has not been set');
      }
      _declared.removeAt(variant.index);
      _rebuild();
    }
  }

  /// The shader of a variant [resolve] just returned.
  gpu.Shader shaderOf(ShaderVariant variant) => _shaders[variant.index]!;

  gpu.Shader? _shaderAt(int index) {
    final cached = _shaders[index];
    if (cached != null) return cached;
    final name = _names[_declared[index]];
    if (name == null) return null;
    return _shaders[index] = engineShaderLibraryFor(name)?[name];
  }
}
