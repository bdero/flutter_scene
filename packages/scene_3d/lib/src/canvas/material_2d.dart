import 'dart:typed_data';

import 'package:meta/meta.dart' show RecordUse;
import 'package:scene_core/src/base/assets.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/fmat/fmat_ast.dart'
    show FmatType, kCanvasItemFloats;
import 'package:scene_3d/src/fmat/fmat_emitter.dart'
    show CanvasMaterialKind, CanvasMaterialOutput;
import 'package:scene_3d/src/fmat/material_registry.dart' show loadMaterial2DOf;
import 'package:scene_3d/src/hot_reload/hot_reloadable_fmat.dart';
import 'package:scene_3d/src/material/material.dart' show notifyMaterialMutated;
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/material/material_parameters.dart';
import 'package:vector_math/vector_math.dart' show Vector2, Vector3, Vector4;

/// A material for 2D draws, written as a `.fmat` with a `canvas { }` block.
///
/// The block's `Canvas()` runs on a draw after the engine has worked out its
/// color and before coverage is applied, so one material recolors, dissolves
/// or distorts any draw it is set on, a sprite, a shape, a path or text.
/// It draws sprites, images and tiles, plus what the `.fmat`'s `draws:`
/// lists, and a draw it was not built for draws without it.
/// Load one with `loadFmatMaterial2D`, set its parameters through
/// [parameters], and give it to a `Sprite2D`, a `Text2D`, a
/// `DrawList2DComponent` or a `DrawList2D`'s draws.
///
/// ```dart
/// final dissolve = await loadFmatMaterial2D('shaders/dissolve.fmat');
/// dissolve.parameters.setFloat('amount', 0.3);
/// sprite.material = dissolve;
/// ```
///
/// Draws that share a material stay in one batch, and another material
/// starts another. A material's parameters are read when a frame is drawn,
/// so two draws that need different values take two materials.
///
/// {@category 2D}
// TODO(canvas-material-constructor): a constructor that takes a definition
// and loads in the background, as FmatMaterial has.
class Material2D implements HotReloadableFmat {
  /// Creates a material from the compiled entries of one `.fmat`, by the
  /// kind of record and the output each draws, and its sidecar [metadata].
  /// `loadFmatMaterial2D` does this from an app's generated assets.
  Material2D({
    required Map<CanvasMaterialKind, Map<CanvasMaterialOutput, gpu.Shader>>
    shaders,
    required Map<String, Object?> metadata,
  }) : _shaders = {
         for (final MapEntry(:key, :value) in shaders.entries)
           key: Map.of(value),
       },
       _features = _parseFeatures(metadata['features']),
       _blending = _parseBlending(metadata['blending']),
       _instanceAttributes = _parseInstanceAttributes(metadata),
       _name = metadata['name'] as String? ?? '',
       parameters = MaterialParameters.fromMetadata(
         shaders[CanvasMaterialKind.quad]![CanvasMaterialOutput.color]!,
         metadata,
       );

  /// A material over [parameters] with no shaders, for tests of what holds a
  /// material without drawing it.
  @visibleForTesting
  Material2D.withParameters(this.parameters, {List<String> features = const []})
    : _shaders = {},
      _name = '',
      _instanceAttributes = const {},
      _features = features;

  /// Defines the selection of [source]'s [features] that 2D materials draw
  /// with, as `FmatMaterial.define` does for 3D ones. Write [features] as a
  /// `const` set and keep the result in a top-level or static `final`.
  @RecordUse()
  static FmatDefinition<F> define<F extends FmatFeature>(
    FmatSource<F> source, {
    Set<F> features = const {},
  }) => FmatDefinition<F>.unrecorded(source, features);

  /// Loads a material that draws with [definition], from the `.fmat` its
  /// source names.
  static Future<Material2D> load<F extends FmatFeature>(
    FmatDefinition<F> definition, {
    AssetSource? bundle,
  }) => loadMaterial2DOf(definition, bundle: bundle);

  Map<CanvasMaterialKind, Map<CanvasMaterialOutput, gpu.Shader>> _shaders;

  // The per-item values the `.fmat` declares, each with its type and its
  // float offset in an item's values.
  Map<String, ({FmatType type, int offset})> _instanceAttributes;

  static Map<String, ({FmatType type, int offset})> _parseInstanceAttributes(
    Map<String, Object?> metadata,
  ) {
    final raw = metadata['instance_attributes'];
    if (raw is! List) return const {};
    final attributes = <String, ({FmatType type, int offset})>{};
    for (final entry in raw) {
      if (entry case {
        'name': final String name,
        'type': final String token,
        'offset': final int bytes,
      }) {
        final type = FmatType.fromToken(token);
        if (type == null) continue;
        final offset = bytes ~/ 4;
        if (offset + type.componentCount > kCanvasItemFloats) continue;
        attributes[name] = (type: type, offset: offset);
      }
    }
    return attributes;
  }

  /// The names of the per-item values the `.fmat` declares under
  /// `instance_attributes`, which a sprite, a text or a draw list sets with
  /// `setInstanceAttribute`. Items with different values still draw in one
  /// batch.
  Iterable<String> get instanceAttributeNames => _instanceAttributes.keys;

  /// Whether draws with this material carry per-item values.
  @internal
  bool get readsInstanceAttributes => _instanceAttributes.isNotEmpty;

  /// Writes [value] for the per-item value [name] into [values], an item's
  /// [kCanvasItemFloats] floats.
  ///
  /// Throws an [ArgumentError] when the material declares no such value or
  /// [value] is not of its type: a `num` for a `float`, or the matching
  /// [Vector2], [Vector3] or [Vector4].
  @internal
  void writeInstanceAttribute(Float32List values, String name, Object value) {
    final attribute = _instanceAttributes[name];
    if (attribute == null) {
      throw ArgumentError(
        'The 2D material "$_name" declares no instance attribute "$name"'
        '${_instanceAttributes.isEmpty ? '' : ' (it declares ${_instanceAttributes.keys.join(', ')})'}'
        '.',
      );
    }
    final offset = attribute.offset;
    switch ((attribute.type, value)) {
      case (FmatType.float_, final num v):
        values[offset] = v.toDouble();
      case (FmatType.vec2, final Vector2 v):
        values.setAll(offset, v.storage);
      case (FmatType.vec3, final Vector3 v):
        values.setAll(offset, v.storage);
      case (FmatType.vec4, final Vector4 v):
        values.setAll(offset, v.storage);
      default:
        throw ArgumentError(
          'Instance attribute "$name" is ${attribute.type.glslType}; cannot '
          'assign a ${value.runtimeType}.',
        );
    }
  }

  final String _name;

  /// The shader this material draws [output] of [kind] records with, or null
  /// when its `.fmat` was not built for that, which then draws with the
  /// engine's own shader.
  @internal
  gpu.Shader? shaderFor(
    CanvasMaterialOutput output, [
    CanvasMaterialKind kind = CanvasMaterialKind.quad,
  ]) {
    final shader = _shaders[kind]?[kind.entryOutput(output)];
    assert(shader != null || _reportUnbuilt(kind));
    return shader;
  }

  final Set<CanvasMaterialKind> _reported = {};

  // Says once, in a debug build, what the `.fmat` leaves out. Always true.
  bool _reportUnbuilt(CanvasMaterialKind kind) {
    final token = kind.draw?.token;
    if (token == null || _shaders.isEmpty || !_reported.add(kind)) return true;
    debugPrint(
      _shaders[kind] == null
          ? 'The 2D material "$_name" has no shaders for $token, so those '
                'draw without it. Add `$token` to `draws:` in its .fmat.'
          : 'The 2D material "$_name" has no depth, shadow or motion '
                'shaders for $token, so a layer in the 3D world draws those '
                'passes without it. If it changes alpha, add '
                '`world_passes: true` to its .fmat.',
    );
    return true;
  }

  @override
  gpu.Shader get fragmentShader => shaderFor(CanvasMaterialOutput.color)!;

  @override
  @internal
  Iterable<gpu.Shader> get reloadedShaders => [
    for (final ofKind in _shaders.values) ...ofKind.values,
  ];

  /// The shaders a material's sidecar [metadata] lists, by the kind of record
  /// and the output each draws, looked up by entry name with [lookup]. Only
  /// what the `.fmat`'s `draws:` and `world_passes:` built is listed.
  ///
  /// Throws a [StateError] naming [source] when [metadata] is not a 2D
  /// material's, an entry it lists is missing, or it lists no sprite shader.
  @internal
  static Map<CanvasMaterialKind, Map<CanvasMaterialOutput, gpu.Shader>>
  shadersFromMetadata(
    Map<String, Object?> metadata,
    gpu.Shader? Function(String entry) lookup, {
    required String source,
  }) {
    final entries = metadata['canvas'];
    if (metadata['domain'] != 'canvas' || entries is! Map) {
      throw StateError(
        '"$source" is not a canvas .fmat; load it with loadFmatMaterial '
        'instead.',
      );
    }
    final shaders =
        <CanvasMaterialKind, Map<CanvasMaterialOutput, gpu.Shader>>{};
    for (final kind in CanvasMaterialKind.values) {
      final names = entries[kind.name];
      if (names is! Map) continue;
      final ofKind = shaders[kind] = {};
      for (final output in kind.outputs) {
        final name = names[output.name];
        if (name is! String) continue;
        final shader = lookup(name);
        if (shader == null) {
          throw StateError(
            'The ${kind.name} ${output.name} shader of "$source" (entry '
            '"$name") was missing from its shader bundle. Rebuild the app.',
          );
        }
        ofKind[output] = shader;
      }
    }
    if (shaders[CanvasMaterialKind.quad]?[CanvasMaterialOutput.color] == null) {
      throw StateError(
        '"$source" lists no sprite shader in its generated metadata. '
        'Rebuild the app.',
      );
    }
    return shaders;
  }

  // Looks an entry up in the bundle the material was loaded from, which a
  // hot reload recompiles in place.
  gpu.Shader? Function(String entry)? _lookup;

  /// Has a hot reload read the material's shaders again through [lookup], so
  /// an edit to `draws:` or `world_passes:` takes effect.
  @internal
  void followShaderBundle(gpu.Shader? Function(String entry) lookup) {
    _lookup = lookup;
  }

  /// The material's parameters, set by name. See [MaterialParameters].
  final MaterialParameters parameters;

  /// How draws with this material blend over what is behind them, from the
  /// `.fmat`'s `blending:`. Null leaves each draw its own blend mode.
  MaterialBlending? get blending => _blending;
  MaterialBlending? _blending;

  /// The features this material's `.fmat` declares, in declared order.
  List<String> get features => _features;
  List<String> _features;

  /// The definition this material draws with, or null for the one with none
  /// of its `.fmat`'s features.
  ///
  /// Throws an [ArgumentError] when the definition names a feature the
  /// `.fmat` does not declare.
  FmatDefinition<FmatFeature>? get definition => _definition;
  FmatDefinition<FmatFeature>? _definition;
  set definition(FmatDefinition<FmatFeature>? value) {
    if (value != null) {
      for (final feature in value.features) {
        if (_features.contains(feature.name)) continue;
        throw ArgumentError(
          '$value names the feature "${feature.name}", which the material '
          'does not declare. Add it to `features:` in the .fmat.',
        );
      }
    }
    _definition = value;
    _applyFeatures();
  }

  void _applyFeatures() {
    final on = {
      for (final feature in _definition?.features ?? const <FmatFeature>{})
        feature.name,
    };
    for (final feature in _features) {
      parameters.setFeature(feature, on.contains(feature));
    }
  }

  /// Replaces the shaders after a hot reload rebuilt them.
  @internal
  void updateShaders(
    Map<CanvasMaterialKind, Map<CanvasMaterialOutput, gpu.Shader>> shaders,
  ) {
    _shaders = {
      for (final MapEntry(:key, :value) in shaders.entries) key: Map.of(value),
    };
  }

  @override
  void updateFromMetadata(
    gpu.Shader fragmentShader,
    Map<String, Object?> metadata,
  ) {
    final lookup = _lookup;
    var color = fragmentShader;
    if (lookup == null) {
      (_shaders[CanvasMaterialKind.quad] ??= {})[CanvasMaterialOutput.color] =
          fragmentShader;
    } else {
      // An edit can add or drop kinds and outputs. Throws, leaving the
      // material as it was, while the bundle and the sidecar disagree.
      _shaders = shadersFromMetadata(metadata, lookup, source: _name);
      _reported.clear();
      color = _shaders[CanvasMaterialKind.quad]![CanvasMaterialOutput.color]!;
    }
    _blending = _parseBlending(metadata['blending']);
    _instanceAttributes = _parseInstanceAttributes(metadata);
    parameters.updateFromMetadata(color, metadata);
    _features = _parseFeatures(metadata['features']);
    _applyFeatures();
    // A retained layer redraws only when something it drew changed.
    notifyMaterialMutated();
  }

  static List<String> _parseFeatures(Object? raw) => [
    if (raw is List) ...raw.whereType<String>(),
  ];

  // Opaque and alpha both mean an ordinary 2D draw, which keeps the blend
  // mode it was drawn with.
  static MaterialBlending? _parseBlending(Object? value) => switch (value) {
    'additive' => MaterialBlending.additive,
    'multiply' => MaterialBlending.multiply,
    'screen' => MaterialBlending.screen,
    'subtract' => MaterialBlending.subtract,
    _ => null,
  };
}
