/// A switch a `.fmat` material type can be built with or without.
///
/// A material type declares its own feature type, an extension type over
/// [String] that implements this, with a private constructor and one
/// constant per feature. Only the declaring library can then name a feature,
/// so a misspelled one does not compile.
///
/// ```dart
/// extension type const GlowFeature._(String name) implements FmatFeature {
///   static const rim = GlowFeature._('rim');
///   static const pulse = GlowFeature._('pulse');
/// }
/// ```
/// {@category Materials}
extension type const FmatFeature(String name) implements Object {}

/// A `.fmat` material source, typed by the features it can be built with.
///
/// [path] is relative to the app's root, or starts with `packages/<name>/`
/// for a source a package ships.
///
/// ```dart
/// const glowSource = FmatSource<GlowFeature>('shaders/glow.fmat');
/// ```
/// {@category Materials}
extension type const FmatSource<F extends FmatFeature>(String path) {}

/// One selection of a material type's features.
///
/// A definition fixes which shaders a material draws with. Materials hold
/// values (colors, scalars, textures) and point at a definition, so any
/// number of them share one and its shaders.
///
/// Made by a renderer's `define` call (`FmatMaterial.define` for 3D
/// materials), which the build reads to compile exactly the shaders an app
/// uses. Two definitions of the same source and features are the same
/// object.
/// {@category Materials}
final class FmatDefinition<F extends FmatFeature> {
  FmatDefinition._(this.source, this.features, this.key);

  /// The definition of [source] with [features], without telling the build.
  ///
  /// For renderers and for content read at run time. Apps and packages call
  /// the renderer's `define`.
  factory FmatDefinition.unrecorded(
    FmatSource<F> source, [
    Iterable<F> features = const [],
  ]) {
    final names = {for (final feature in features) feature.name}.toList()
      ..sort();
    final key = '${source.path}#${names.join(',')}';
    final existing = _definitions[key];
    if (existing != null) return existing as FmatDefinition<F>;
    return _definitions[key] = FmatDefinition<F>._(
      source,
      Set<F>.unmodifiable({for (final name in names) name as F}),
      key,
    );
  }

  static final Map<String, FmatDefinition> _definitions = {};

  final FmatSource<F> source;

  /// The features this definition is built with. Unmodifiable.
  final Set<F> features;

  /// The source path and the sorted feature names, which identify the
  /// definition across builds.
  final String key;

  bool has(F feature) => features.contains(feature);

  @override
  String toString() => 'FmatDefinition($key)';
}
