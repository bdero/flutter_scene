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
import 'package:scene_world_3d/src/shader_variants/exact_variants.dart';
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

// Prints each fragment variant the first time a draw resolves to it, for
// checking which shaders an app really draws with.
const bool _logVariants = bool.fromEnvironment(
  'flutter_scene.log_shader_variants',
);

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
    : _declaredNames = [for (final variant in variants) variant.name],
      _declaredFeatures = [for (final variant in variants) variant.features],
      _declaredLoaded = [for (final variant in variants) variant.shader],
      _family = null {
    _reset();
  }

  /// Variants that are all entries of the engine's libraries.
  ///
  /// [family] is the entry name prefix they share. The variants a link hook
  /// built for this app under that family join them once loaded.
  FragmentVariants.named(List<ShaderVariant> variants, {String? family})
    : _declaredNames = [for (final variant in variants) variant.name],
      _declaredFeatures = [for (final variant in variants) variant.features],
      _declaredLoaded = List.filled(variants.length, null),
      _family = family {
    _reset();
  }

  // The variants as declared.
  final List<String?> _declaredNames;
  final List<ShaderKey> _declaredFeatures;
  final List<gpu.Shader?> _declaredLoaded;
  final String? _family;

  // The declared variants and the app's own ones of [_family].
  late List<String?> _names;
  late List<ShaderKey> _features;
  late List<gpu.Shader?> _loaded;

  // The variants not dropped, their shaders, and each one's declared index.
  late ShaderVariantSet _set;
  late List<gpu.Shader?> _shaders;
  late List<int> _declared;

  // The libraries the named shaders and the drops were decided against.
  gpu.ShaderLibrary? _base;
  gpu.ShaderLibrary? _parallax;
  gpu.ShaderLibrary? _canvas;
  ExactShaderVariants? _exact;

  late final bool _anyNamed = _declaredNames.any((name) => name != null);

  void _reset() {
    _exact = loadedExactShaderVariants;
    _names = [..._declaredNames];
    _features = [..._declaredFeatures];
    _loaded = [..._declaredLoaded];
    final family = _family;
    if (family != null) {
      for (final variant
          in _exact?.variantsOf(family) ?? const <ShaderVariant>[]) {
        // A set holds one variant per key, and the declared one stays.
        if (_features.contains(variant.features)) continue;
        _names.add(variant.name);
        _features.add(variant.features);
        _loaded.add(null);
      }
    }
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
        identical(_canvas, loadedCanvasShaderLibrary) &&
        identical(_exact, loadedExactShaderVariants)) {
      return;
    }
    _reset();
  }

  /// Every feature some declared variant carries.
  late final ShaderKey relevant = () {
    var key = ShaderKey.empty;
    for (final features in _declaredFeatures) {
      key |= features;
    }
    return key;
  }();

  /// The features of the first variant declared.
  ShaderKey get firstFeatures => _declaredFeatures.first;

  /// The shader of the first variant declared, or null when the engine's
  /// libraries do not hold it.
  gpu.Shader? get first => exactly(_declaredFeatures.first);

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
      if (_shaderAt(variant.index) != null) {
        if (_logVariants) _log(bits, variant);
        return variant;
      }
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
    final exact = _exact;
    return _shaders[index] = exact != null && exact.holds(name)
        ? exact.library[name]
        : engineShaderLibraryFor(name)?[name];
  }

  // The variants already logged, by the bits that resolved to each.
  final Map<int, String> _logged = {};

  void _log(int bits, ShaderVariant variant) {
    if (_logged[bits] == variant.name) return;
    _logged[bits] = variant.name;
    // ignore: avoid_print
    print(
      'flutter_scene: shader variant ${variant.name} draws '
      '${shaderFeatures3D.describe(ShaderKey.lanes(bits, 0) & _set.relevant)}',
    );
  }
}
