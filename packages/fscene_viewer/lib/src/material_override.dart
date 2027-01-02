import 'package:scene3d/browser.dart';
import 'package:scene3d/scene.dart';

/// `.fmat` materials compiled in the page and put on a model in place of its
/// own.
///
/// A library of its own so a page fetches it the first time it sets one.
final class MaterialOverrides {
  MaterialOverrides(Uri tools) : _compiler = PageMaterialCompiler(tools: tools);

  final PageMaterialCompiler _compiler;
  // By the name of the material each stands in for, null for every material.
  final Map<String?, (PageMaterial, FmatMaterial)> _overrides = {};
  final Map<MeshPrimitive, Material> _originals = {};

  /// Compiles [source] and draws [model]'s material [name] with it, or every
  /// one for null. Null [source] puts the model's own back.
  Future<void> set(Node model, String? name, String? source) async {
    if (source == null) {
      _overrides.remove(name);
      return apply(model);
    }
    final current = _overrides[name];
    if (current != null) {
      try {
        // Keeps the compiled pipelines' identity and any parameter set.
        await current.$1.update(source);
        return;
      } on ArgumentError {
        // Another material by name, so it is compiled as one below.
      }
    }
    final compiled = await _compiler.compile(source);
    _overrides[name] = (compiled, compiled.createMaterial());
    apply(model);
  }

  /// Puts the overrides on [model], whose materials a variant or a new model
  /// may have replaced.
  void apply(Node model) {
    for (final node in model.meshNodes) {
      for (final primitive
          in node.mesh?.primitives ?? const <MeshPrimitive>[]) {
        final drawn = primitive.material;
        final isOverride = _overrides.values.any((o) => identical(o.$2, drawn));
        // What a variant just selected is the one to go back to.
        if (!isOverride && drawn is! FmatMaterial) _originals.remove(primitive);
        final original = _originals[primitive] ?? drawn;
        final override = _overrides[original.name] ?? _overrides[null];
        if (override == null) {
          primitive.material = original;
          _originals.remove(primitive);
        } else {
          _originals[primitive] = original;
          primitive.material = override.$2;
        }
      }
    }
  }

  void dispose() => _compiler.dispose();
}

// A deferred library's classes cannot be named before it is fetched, so its
// caller holds an Object and goes through these.
Object newOverrides(Uri tools) => MaterialOverrides(tools);

Future<void> setOverride(
  Object overrides,
  Node model,
  String? name,
  String? source,
) => (overrides as MaterialOverrides).set(model, name, source);

void applyOverrides(Object overrides, Node model) =>
    (overrides as MaterialOverrides).apply(model);

void disposeOverrides(Object overrides) =>
    (overrides as MaterialOverrides).dispose();
