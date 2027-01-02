import 'package:scene_core/src/base/foundation.dart'
    show debugPrint, internal, kProfileMode;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene_3d/src/canvas/canvas_shaders.dart'
    show loadedCanvasShaderLibrary;
import 'package:scene_3d/src/chunked_shader_library.dart';
import 'package:scene_3d/src/engine_shader_libraries.dart';
import 'package:scene_3d/src/material/parallax_shaders.dart'
    show loadedParallaxShaderLibrary;
import 'package:scene_3d/src/material/shader_features.dart';
import 'package:scene_3d/src/shader_variants/exact_variants.dart';
import 'package:scene_3d/src/shaders.dart'
    show
        choseGenericShaderVariants,
        chunkedBaseShaderLibrary,
        compiledOutLightingFeatures,
        loadedBaseShaderLibrary;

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

// Throws when an app that built its own variants draws with a generic one
// that carries features the draw does not need, for a test or a CI run that
// wants to know its plan missed something.
const bool _strictVariants = bool.fromEnvironment(
  'flutter_scene.strict_shader_variants',
);

/// Whether a draw needing [need] that resolved to a generic variant carrying
/// [drawn] fell back, drawing with features it does not need because the
/// app's own variants hold none that fits. A generic variant that fits the
/// draw exactly is no fallback.
@internal
bool isGenericVariantFallback({
  required ShaderKey need,
  required ShaderKey drawn,
  required ShaderKey relevant,
}) => drawn != (need & relevant);

// The first-lane bits of the features the loaded build compiled out.
int _compiledOutBits() {
  var bits = 0;
  for (final feature in compiledOutLightingFeatures) {
    bits |= ShaderFeature3D.of(feature)?.bit ?? 0;
  }
  return bits;
}

bool _hintedOwnVariants = false;
bool _warnedFallback = false;

// Says once, in a profile build of an app with no shader variants of its
// own, that a draw carries lighting it does not use and how a build drops
// it. Only the features the lean generic variants leave out count, since
// carrying those is what makes a generic shader several times the size.
void _hintOwnVariants(int need, ShaderVariant variant) {
  if (choseGenericShaderVariants) {
    _hintedOwnVariants = true;
    return;
  }
  final unused =
      variant.features.lane0 &
      ~need &
      leanLightingFeatureBits &
      ~_compiledOutBits();
  if (unused == 0) return;
  _hintedOwnVariants = true;
  debugPrint(
    'flutter_scene: this app draws with generic shaders, which carry '
    'lighting it does not use '
    '(${shaderFeatures3D.describe(ShaderKey.lanes(unused, 0))}). Release and '
    'profile builds make smaller ones for an app that lists '
    'flutter_scene_generated/ under its pubspec assets, which `dart run '
    'flutter_scene:init` sets up. In a pub workspace, name the app with '
    '`shader_variants_app` as well. `shader_variants: generic` keeps these '
    'shaders and drops this message.',
  );
}

/// How many draws states (a family and the features a draw needed) fell back
/// to a generic variant since the app started, in an app that built its own.
@internal
int get genericVariantFallbackCount => _fallbacks;
int _fallbacks = 0;

/// A material's fragment variants and the shaders loaded for them.
///
/// Named variants are looked up in the engine's libraries when first drawn
/// with. One its library lacks, or whose library has not loaded, is dropped
/// until a library loads or is replaced, so a bundle built without some twins
/// draws with the nearest variant it has.
@internal
final class FragmentVariants {
  /// [family] names the shader family the variants belong to. The variants a
  /// link hook built for this app under that name join them once loaded.
  ///
  /// Throws an [ArgumentError] when two [variants] carry the same features.
  FragmentVariants(List<FragmentVariant> variants, {String? family})
    : _declaredNames = [for (final variant in variants) variant.name],
      _declaredFeatures = [for (final variant in variants) variant.features],
      _declaredLoaded = [for (final variant in variants) variant.shader],
      _family = family {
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

  // Whether a library loading or being replaced can change the variants: a
  // named one comes from a library, and a family gains the app's own.
  late final bool _followsLibraries =
      _family != null || _declaredNames.any((name) => name != null);

  void _reset() {
    _exact = loadedExactShaderVariants;
    _names = [..._declaredNames];
    _features = [..._declaredFeatures];
    _loaded = [..._declaredLoaded];
    final family = _family;
    if (family != null) {
      final exact = _exact;
      for (final variant
          in exact?.variantsOf(family) ?? const <ShaderVariant>[]) {
        // A set holds one variant per key. The app's own is the same shader
        // with what the family never uses left out, so it takes the place
        // of a declared one, as long as its bundle holds it or is still to
        // fetch it.
        final declared = _features.indexOf(variant.features);
        if (declared >= 0) {
          final shader = exact!.library[variant.name];
          if (shader == null && !exact.awaits(variant.name)) continue;
          _names[declared] = variant.name;
          _loaded[declared] = shader;
          continue;
        }
        _names.add(variant.name);
        _features.add(variant.features);
        _loaded.add(null);
      }
    }
    // The app's own lead, so one wins a tie with a generic variant that
    // carries as many features the draw does not need.
    final declared = _declaredFeatures.length;
    _declared = [
      for (var i = declared; i < _features.length; i++) i,
      for (var i = 0; i < declared; i++) i,
    ];
    _rebuild();
    _base = loadedBaseShaderLibrary;
    _parallax = loadedParallaxShaderLibrary;
    _canvas = loadedCanvasShaderLibrary;
    _chunkGeneration = ChunkedShaderLibrary.generation;
  }

  // The bits [resolve] was last given and the variant it returned, since a
  // material's draws mostly need the same ones.
  int _lastBits = 0;
  ShaderVariant? _lastVariant;

  void _rebuild() {
    _lastVariant = null;
    _set = ShaderVariantSet(shaderFeatures3D, [
      for (final i in _declared)
        ShaderVariant(_names[i] ?? '${_family ?? ''}#$i', _features[i]),
    ]);
    _shaders = [for (final i in _declared) _loaded[i]];
  }

  // Starts over when a library the named variants come from has loaded or
  // been replaced since they were looked up, or a chunk of one has arrived.
  void _sync() {
    if (!_followsLibraries) return;
    if (identical(_base, loadedBaseShaderLibrary) &&
        identical(_parallax, loadedParallaxShaderLibrary) &&
        identical(_canvas, loadedCanvasShaderLibrary) &&
        identical(_exact, loadedExactShaderVariants) &&
        _chunkGeneration == ChunkedShaderLibrary.generation) {
      return;
    }
    _reset();
  }

  // The count of chunk arrivals the variants were last looked up against.
  int _chunkGeneration = 0;

  /// Every feature some declared variant carries.
  late final ShaderKey relevant = () {
    var key = ShaderKey.empty;
    for (final features in _declaredFeatures) {
      key |= features;
    }
    return key;
  }();

  /// The first-lane bits of every feature that can change what [resolve]
  /// returns, the app's own variants' included.
  int get choiceBits {
    _sync();
    return _set.relevant.lane0;
  }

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
  ///
  /// When the variant is one whose shader is still to arrive ([awaits]), a
  /// loaded one that draws the same takes its place, and with none the
  /// awaited one is returned, which has no shader yet.
  ShaderVariant resolve(int bits) {
    _sync();
    final last = _lastVariant;
    if (last != null && _lastBits == bits) return last;
    while (true) {
      final variant = _set.resolveLanes(bits, 0);
      if (_shaderAt(variant.index) != null) {
        _note(bits, variant);
        _lastBits = bits;
        return _lastVariant = variant;
      }
      if (_requestIfAwaited(variant)) {
        // Not remembered, so the next draw asks again once it has arrived.
        return _loadedStandIn(bits) ?? variant;
      }
      if (_declared.length == 1) {
        throw StateError('Fragment shader has not been set');
      }
      _declared.removeAt(variant.index);
      _rebuild();
    }
  }

  /// Whether a draw needing the first-lane feature [bits] has no shader to
  /// draw with yet, because the one it needs is still to arrive and no
  /// loaded variant draws the same. Starts it loading.
  bool awaits(int bits) {
    final variant = resolve(bits);
    return _shaders[variant.index] == null;
  }

  // Whether [variant]'s shader is in a chunk still to arrive. Starts the
  // chunk loading when so.
  bool _requestIfAwaited(ShaderVariant variant) {
    final name = _names[_declared[variant.index]];
    if (name == null) return false;
    final exact = _exact;
    if (exact != null && exact.holds(name)) return exact.requestIfAwaited(name);
    final library = chunkedBaseShaderLibrary;
    if (library == null || !library.awaits(name)) return false;
    library.request(library.chunkOf(name)!);
    return true;
  }

  // The loaded variant with the layout a draw needing [bits] has and every
  // other feature it needs, carrying the fewest it does not, or null.
  ShaderVariant? _loadedStandIn(int bits) {
    final need = ShaderKey.lanes(bits, 0) & _set.relevant;
    final layout = shaderFeatures3D.layoutMask & _set.relevant;
    ShaderVariant? best;
    var bestExtra = 0;
    for (final variant in _set.variants) {
      final features = variant.features;
      if ((features & layout) != (need & layout) || !features.covers(need)) {
        continue;
      }
      if (_shaderAt(variant.index) == null) continue;
      final extra = _bitCount(features.lane0 & ~need.lane0);
      if (best == null || extra < bestExtra) {
        best = variant;
        bestExtra = extra;
      }
    }
    return best;
  }

  static int _bitCount(int lane) {
    var count = 0;
    while (lane != 0) {
      lane &= lane - 1;
      count++;
    }
    return count;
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

  // Whether one of the app's own variants has the layout a draw needing
  // [need] has and every other feature it needs.
  bool _ownVariantDraws(ShaderKey need, ExactShaderVariants exact) {
    final layout = shaderFeatures3D.layoutMask & _set.relevant;
    for (final variant in _set.variants) {
      if (!exact.holds(variant.name)) continue;
      final features = variant.features;
      if ((features & layout) == (need & layout) && features.covers(need)) {
        return true;
      }
    }
    return false;
  }

  // The variant each needed set of bits last resolved to.
  final Map<int, String> _noted = {};

  // Counts, logs and in strict mode rejects a draw state the first time it
  // resolves to [variant].
  void _note(int bits, ShaderVariant variant) {
    final exact = _exact;
    if (kProfileMode && exact == null && !_hintedOwnVariants) {
      _hintOwnVariants(bits, variant);
    }
    final counts = exact != null && _family != null;
    if (!counts && !_logVariants) return;
    if (_noted[bits] == variant.name) return;
    _noted[bits] = variant.name;
    final need = ShaderKey.lanes(bits, 0) & _set.relevant;
    // No variants are built for glyph quads, and a feature the build
    // compiled out of every shader is in a generic key without being drawn.
    // TODO(shader-variants-text): build text variants and count these too.
    // A generic variant with features the draw does not need is a fallback
    // when none of the app's own could have drawn it. When one could and
    // the generic one won, it carries no more than that one would have.
    final fallback =
        counts &&
        !exact.holds(variant.name) &&
        !need.has(ShaderFeature3D.text) &&
        isGenericVariantFallback(
          need: need,
          drawn: ShaderKey.lanes(
            variant.features.lane0 & ~_compiledOutBits(),
            variant.features.lane1,
          ),
          relevant: _set.relevant,
        ) &&
        !_ownVariantDraws(need, exact);
    if (fallback) _fallbacks++;
    if (fallback && _strictVariants) {
      throw StateError(
        'No shader variant built for this app fits a $_family draw needing '
        '${shaderFeatures3D.describe(need)}, so it would draw with the '
        'generic ${variant.name}.',
      );
    }
    if (fallback && kProfileMode && !_warnedFallback) {
      // Said once, so a scene that outgrew its variants does not go on
      // drawing with generic shaders unnoticed.
      _warnedFallback = true;
      debugPrint(
        'flutter_scene: a $_family draw needs '
        '${shaderFeatures3D.describe(need)}, which no shader variant built '
        'for this app covers, so it draws with the generic ${variant.name}. '
        'A scene given a SceneFeatures.define gets variants for what that '
        'lists and nothing more, so add what is missing to it. Only the '
        'first such draw is reported, and '
        '--dart-define=flutter_scene.log_shader_variants=true prints each.',
      );
    }
    if (_logVariants) {
      // ignore: avoid_print
      print(
        'flutter_scene: shader variant ${variant.name} draws '
        '${shaderFeatures3D.describe(need)}'
        '${fallback ? ', a generic fallback' : ''}',
      );
    }
  }
}
