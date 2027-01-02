import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/fmat/fmat_ast.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/texture/texture2d.dart' show TextureSource;

class _ParamSlot {
  _ParamSlot(this.type, this.offsetBytes, {this.sourceColor = false});

  final FmatType type;

  /// std140 byte offset of this member within the uniform block, from shader
  /// reflection.
  final int offsetBytes;

  /// Whether a `source_color` hint applies (sRGB-decode colors on set).
  final bool sourceColor;
}

class _SamplerSlot {
  _SamplerSlot(
    this.defaultPlaceholder, [
    this.type = FmatType.sampler2d,
    this.vertexStage = false,
  ]) {
    if (type == FmatType.sampler2DArray && !gpu.supportsTextureArrays) {
      throw UnsupportedError(
        'This material declares a sampler2DArray, but this backend has no '
        '2D-array textures (see Texture2DArray.isSupported).',
      );
    }
    if (type == FmatType.sampler3d && !gpu.supportsTexture3D) {
      throw UnsupportedError(
        'This material declares a sampler3D, but this backend has no native '
        '3D textures (see Texture3D.isSupported).',
      );
    }
  }

  final FmatHintKind? defaultPlaceholder;

  /// The declared sampler type, which the bound texture's type must match.
  final FmatType type;

  /// Declared `stage: vertex`, so it binds to the vertex shader only.
  final bool vertexStage;
  gpu.Texture? texture;
  TextureSource? textureSource;
  gpu.SamplerOptions? sampler;
}

/// Type-checked, name-addressed parameters for a custom material.
///
/// Parameters are set by name. The declared type comes from the material's
/// sidecar metadata, and byte offsets come from the compiled shader's
/// reflection, so callers never compute std140 padding and a wrong-typed value
/// throws instead of silently corrupting the uniform block. Three tiers of
/// access share one backing buffer:
///
///  * typed setters ([setFloat], [setVec4], [setColor], ...): the safe default;
///  * the dynamic [operator []=]: dispatches on the declared type and throws on
///    a mismatch;
///  * [rawBlock] / [offsetOf]: a raw escape hatch for hot loops.
///
/// Typed getters ([getFloat], [getVec4], [getColor], ...) mirror the setters
/// and read back the effective value, the explicitly assigned value if set,
/// otherwise the sidecar default. [getParameter] is the type-erased
/// equivalent, and [parameters] enumerates every declared parameter.
/// {@category Materials}
class MaterialParameters {
  MaterialParameters._(
    this._blockName,
    this._block,
    this._layout,
    this._samplers,
  );

  /// Parameters of a material whose `.fmat` has not loaded, with no layout
  /// yet. A value set in the meantime is kept and applied, in the order the
  /// names were first set, when [updateFromMetadata] brings the layout. A
  /// value read in the meantime throws a [StateError].
  @internal
  MaterialParameters.pending()
    : _blockName = 'MaterialParams',
      _block = ByteData(0),
      _layout = {},
      _samplers = {},
      _pendingSets = {};

  // The sets made before the layout arrived, by parameter name. Null once it
  // has.
  Map<String, void Function()>? _pendingSets;

  /// Whether the material's `.fmat` has not loaded, so there is no layout to
  /// read from yet.
  bool get isPending => _pendingSets != null;

  // Keeps [apply] for when the layout arrives. False when it already has, and
  // the caller sets the value now.
  bool _defer(String name, void Function() apply) {
    final pending = _pendingSets;
    if (pending == null) return false;
    pending[name] = apply;
    return true;
  }

  /// Runs [action] now, or when the layout arrives for a material that has
  /// not loaded, so it can ask what the material declares before it sets
  /// anything. A later action or set under the same [key] replaces it.
  @internal
  void whenLayoutKnown(String key, void Function() action) {
    if (!_defer(key, action)) action();
  }

  void _applyPendingSets() {
    final pending = _pendingSets;
    if (pending == null) return;
    _pendingSets = null;
    for (final apply in pending.values) {
      try {
        apply();
      } catch (error, stack) {
        // The set happened long ago, so there is no caller to throw to.
        reportEngineError(
          error,
          stack,
          context: 'while applying a parameter set before its material loaded',
        );
      }
    }
  }

  static StateError _notLoaded() => StateError(
    'The material has not loaded, so its parameters cannot be read yet. '
    'Await FmatMaterial.whenLoaded first.',
  );

  static final gpu.SamplerOptions _defaultSampler = gpu.SamplerOptions();

  /// Builds parameters from a shader's reflection plus a `.fmat` sidecar entry.
  ///
  /// Offsets and the block size come from [shader]; types, defaults, and hints
  /// come from [metadata]. Throws if a parameter named in the metadata is not
  /// present in the compiled shader block (a stale bundle or metadata).
  factory MaterialParameters.fromMetadata(
    gpu.Shader shader,
    Map<String, Object?> metadata,
  ) {
    final blockName =
        (metadata['uniform_block'] as String?) ?? 'MaterialParams';
    final slot = shader.cachedUniformSlot(blockName);
    final sizeInBytes = slot.sizeInBytes ?? 0;

    final layout = <String, _ParamSlot>{};
    final defaults = <String, Object>{};
    for (final raw in (metadata['parameters'] as List?) ?? const []) {
      final p = (raw as Map).cast<String, Object?>();
      final name = p['name'] as String;
      final type = FmatType.fromToken(p['type'] as String);
      if (type == null) {
        throw StateError('Unknown parameter type "${p['type']}" for "$name".');
      }
      final offset = slot.getMemberOffsetInBytes(name);
      if (offset == null) {
        throw StateError(
          'Material parameter "$name" is not present in the compiled shader '
          'block "$blockName" (stale bundle or metadata).',
        );
      }
      final hint = (p['hint'] as Map?)?.cast<String, Object?>();
      layout[name] = _ParamSlot(
        type,
        offset,
        sourceColor: hint?['kind'] == 'source_color',
      );
      final defaultValue = p['default'];
      if (defaultValue != null) defaults[name] = defaultValue;
    }

    final samplers = _samplerSlotsFromMetadata(metadata);

    final params = MaterialParameters._(
      blockName,
      ByteData(sizeInBytes),
      layout,
      samplers,
    );
    params._defaults = defaults;
    defaults.forEach(params._applyDefault);
    return params;
  }

  /// Builds parameters from an explicit layout, without shader reflection.
  /// Primarily for tests and advanced callers.
  @visibleForTesting
  factory MaterialParameters.withLayout({
    required String blockName,
    required int blockSizeBytes,
    required Map<String, ({FmatType type, int offset, bool sourceColor})>
    parameters,
    Map<String, FmatHintKind?> samplers = const {},
    Map<String, FmatType> samplerTypes = const {},
    Map<String, Object> defaults = const {},
  }) {
    final layout = {
      for (final e in parameters.entries)
        e.key: _ParamSlot(
          e.value.type,
          e.value.offset,
          sourceColor: e.value.sourceColor,
        ),
    };
    final samplerSlots = {
      for (final e in samplers.entries)
        e.key: _SamplerSlot(e.value, samplerTypes[e.key] ?? FmatType.sampler2d),
    };
    final params = MaterialParameters._(
      blockName,
      ByteData(blockSizeBytes),
      layout,
      samplerSlots,
    );
    params._defaults = Map.of(defaults);
    defaults.forEach(params._applyDefault);
    return params;
  }

  String _blockName;
  ByteData _block;
  Map<String, _ParamSlot> _layout;
  Map<String, _SamplerSlot> _samplers;

  /// Names the caller explicitly set (vs. left at the sidecar default). On a
  /// hot-reload refresh ([updateFromMetadata]) these keep their value, while
  /// unset parameters take the new default, so editing a default in the `.fmat`
  /// takes effect live.
  final Set<String> _overridden = <String>{};

  final Map<String, Object> _assigned = <String, Object>{};

  /// Sidecar-declared defaults by parameter name, raw as authored (a `num`
  /// for scalars, a `List` for vectors and matrices). Absent for a parameter
  /// with no declared default. Kept in sync with the current layout across
  /// [updateFromMetadata].
  Map<String, Object> _defaults = <String, Object>{};

  /// The values explicitly assigned through the typed setters, keyed by
  /// parameter name, as last set (vectors and matrices are stored as defensive
  /// copies; textures appear as their live `gpu.Texture`). Sidecar defaults
  /// are not included. Used by the scene serializer to round-trip parameter
  /// overrides.
  Map<String, Object> get assignedValues {
    final result = <String, Object>{};
    _assigned.forEach((name, value) {
      if (value is TextureSource) {
        final texture = value.sampledTexture;
        if (texture != null) result[name] = texture;
      } else {
        result[name] = value;
      }
    });
    return Map.unmodifiable(result);
  }

  /// The names of the scalar/vector parameters in this material.
  ///
  /// The hidden parameters behind the material's features are left out. A
  /// definition sets those.
  Iterable<String> get parameterNames =>
      _layout.keys.where((name) => !name.startsWith(kFeatureParameterPrefix));

  /// Switches [feature] of the material's `.fmat` on or off, for the shaders
  /// that read it from its hidden parameter. Does nothing when the material
  /// declares no such feature.
  @internal
  void setFeature(String feature, bool on) {
    final slot = _layout[featureParameterName(feature)];
    if (slot == null || slot.type != FmatType.float_) return;
    final value = on ? 1.0 : 0.0;
    if (_block.getFloat32(slot.offsetBytes, Endian.host) == value) return;
    _block.setFloat32(slot.offsetBytes, value, Endian.host);
    notifyMaterialMutated();
  }

  /// The names of the sampler parameters in this material.
  Iterable<String> get samplerNames => _samplers.keys;

  /// Whether a scalar/vector parameter named [name] is declared.
  bool hasParameter(String name) => _layout.containsKey(name);

  /// Whether a sampler parameter named [name] is declared.
  bool hasSampler(String name) => _samplers.containsKey(name);

  /// Whether [name] is declared with type [type]. Lets a caller writing to
  /// many materials at once ([MaterialGroup]) skip a member that spells the
  /// same name with a different type, instead of the setter throwing partway.
  @internal
  bool hasParameterOfType(String name, FmatType type) =>
      _layout[name]?.type == type;

  /// Whether [name] was explicitly set on this instance, as opposed to left
  /// at the sidecar default. Throws [ArgumentError] if [name] is not a
  /// declared parameter.
  bool isParameterAssigned(String name) {
    _slot(name, null);
    return _assigned.containsKey(name);
  }

  /// The raw uniform-block bytes, for the hot-loop escape hatch. Pair with
  /// [offsetOf]; you own correctness (type and std140 layout) here.
  ByteData get rawBlock => _block;

  /// The std140 byte offset of [name], or throws if it is unknown.
  int offsetOf(String name) => _slot(name, null).offsetBytes;

  /// Re-reads parameter declarations from a regenerated [shader] and [metadata]
  /// (a hot-reloaded `.fmat`), preserving values the caller explicitly set.
  ///
  /// For a parameter present before and after with the same type: an
  /// explicitly-set value is kept; otherwise the new default is taken, so
  /// editing a default in the `.fmat` takes effect live. New parameters take
  /// their new default; removed parameters are dropped. Sampler bindings are
  /// preserved by name. A parameter declared in [metadata] but absent from the
  /// compiled block (a transient bundle/metadata mismatch mid-reload) is
  /// skipped rather than throwing.
  void updateFromMetadata(gpu.Shader shader, Map<String, Object?> metadata) {
    final newBlockName =
        (metadata['uniform_block'] as String?) ?? 'MaterialParams';
    final slot = shader.cachedUniformSlot(newBlockName);

    final newLayout = <String, _ParamSlot>{};
    final newDefaults = <String, Object>{};
    for (final raw in (metadata['parameters'] as List?) ?? const []) {
      final p = (raw as Map).cast<String, Object?>();
      final name = p['name'] as String;
      final type = FmatType.fromToken(p['type'] as String);
      if (type == null) continue;
      final offset = slot.getMemberOffsetInBytes(name);
      if (offset == null) continue;
      final hint = (p['hint'] as Map?)?.cast<String, Object?>();
      newLayout[name] = _ParamSlot(
        type,
        offset,
        sourceColor: hint?['kind'] == 'source_color',
      );
      final defaultValue = p['default'];
      if (defaultValue != null) newDefaults[name] = defaultValue;
    }

    _applyRefresh(
      newBlockName,
      slot.sizeInBytes ?? 0,
      newLayout,
      newDefaults,
      _samplerSlotsFromMetadata(metadata),
    );
    _applyPendingSets();
  }

  /// Test hook mirroring [updateFromMetadata] but with an explicit reflected
  /// layout, so the value-preservation logic can be exercised without a GPU
  /// shader (see [withLayout]).
  @visibleForTesting
  void updateFromLayout({
    required String blockName,
    required int blockSizeBytes,
    required Map<String, ({FmatType type, int offset, bool sourceColor})>
    parameters,
    Map<String, Object> defaults = const {},
    Map<String, FmatHintKind?> samplers = const {},
    Map<String, FmatType> samplerTypes = const {},
  }) {
    final layout = {
      for (final e in parameters.entries)
        e.key: _ParamSlot(
          e.value.type,
          e.value.offset,
          sourceColor: e.value.sourceColor,
        ),
    };
    _applyRefresh(blockName, blockSizeBytes, layout, defaults, {
      for (final e in samplers.entries)
        e.key: _SamplerSlot(e.value, samplerTypes[e.key] ?? FmatType.sampler2d),
    });
    _applyPendingSets();
  }

  /// The sampler slots a sidecar entry declares, unbound. A sidecar written
  /// before sampler types were recorded declares only 2D samplers.
  static Map<String, _SamplerSlot> _samplerSlotsFromMetadata(
    Map<String, Object?> metadata,
  ) {
    final slots = <String, _SamplerSlot>{};
    for (final raw in (metadata['samplers'] as List?) ?? const []) {
      final s = (raw as Map).cast<String, Object?>();
      final hint = (s['hint'] as Map?)?.cast<String, Object?>();
      slots[s['name'] as String] = _SamplerSlot(
        _hintKind(hint?['kind'] as String?),
        FmatType.fromToken((s['type'] as String?) ?? '') ?? FmatType.sampler2d,
        s['stage'] == 'vertex',
      );
    }
    return slots;
  }

  void _applyRefresh(
    String newBlockName,
    int newBlockSizeBytes,
    Map<String, _ParamSlot> newLayout,
    Map<String, Object> newDefaults,
    Map<String, _SamplerSlot> newSamplerSlots,
  ) {
    final newBlock = ByteData(newBlockSizeBytes);

    // Carry over explicitly-set values for parameters that survive with the
    // same type; everything else takes the (possibly edited) default.
    for (final entry in newLayout.entries) {
      final name = entry.key;
      final newSlot = entry.value;
      final oldSlot = _layout[name];
      final keepOld =
          oldSlot != null &&
          oldSlot.type == newSlot.type &&
          _overridden.contains(name);
      if (keepOld) {
        _copyMember(
          _block,
          oldSlot.offsetBytes,
          newBlock,
          newSlot.offsetBytes,
          newSlot.type,
        );
      } else if (newDefaults.containsKey(name)) {
        _applyDefaultInto(newBlock, newSlot, newDefaults[name]!);
      }
    }

    // Rebuild samplers, preserving user-bound textures by name while the
    // sampler keeps its type.
    final newSamplers = <String, _SamplerSlot>{};
    for (final entry in newSamplerSlots.entries) {
      final samplerSlot = entry.value;
      final old = _samplers[entry.key];
      if (old != null && old.type == samplerSlot.type) {
        samplerSlot.texture = old.texture;
        samplerSlot.textureSource = old.textureSource;
        samplerSlot.sampler = old.sampler;
      }
      newSamplers[entry.key] = samplerSlot;
    }

    _blockName = newBlockName;
    _block = newBlock;
    _layout = newLayout;
    _samplers = newSamplers;
    _defaults = Map.of(newDefaults);
    _overridden.removeWhere(
      (name) => !newLayout.containsKey(name) && !newSamplers.containsKey(name),
    );
    _assigned.removeWhere(
      (name, _) =>
          !newLayout.containsKey(name) && !newSamplers.containsKey(name),
    );
  }

  /// Copies the full parameter state (block bytes, explicit-set tracking, and
  /// sampler bindings) from [other], which must have been built from the same
  /// compiled shader entry so the layouts agree. The editor uses this to apply
  /// a re-realized material onto the live instance in place.
  void copyStateFrom(MaterialParameters other) {
    if (other._block.lengthInBytes == _block.lengthInBytes) {
      Uint8List.sublistView(
        _block,
      ).setAll(0, Uint8List.sublistView(other._block));
    }
    _overridden
      ..clear()
      ..addAll(other._overridden);
    _assigned
      ..clear()
      ..addAll(other._assigned);
    for (final entry in _samplers.entries) {
      final source = other._samplers[entry.key];
      entry.value
        ..texture = source?.texture
        ..textureSource = source?.textureSource
        ..sampler = source?.sampler;
    }
  }

  void setFloat(String name, double value) {
    if (_defer(name, () => setFloat(name, value))) return;
    _overridden.add(name);
    _assigned[name] = value;
    _block.setFloat32(
      _slot(name, FmatType.float_).offsetBytes,
      value,
      Endian.host,
    );
    notifyMaterialMutated();
  }

  void setInt(String name, int value) {
    if (_defer(name, () => setInt(name, value))) return;
    _overridden.add(name);
    _assigned[name] = value;
    _block.setInt32(_slot(name, FmatType.int_).offsetBytes, value, Endian.host);
    notifyMaterialMutated();
  }

  void setVec2(String name, Vector2 value) {
    if (isPending) {
      final copy = value.clone();
      _defer(name, () => setVec2(name, copy));
      return;
    }
    _overridden.add(name);
    _assigned[name] = value.clone();
    _writeFloats(_slot(name, FmatType.vec2).offsetBytes, value.storage);
  }

  void setVec3(String name, Vector3 value) {
    if (isPending) {
      final copy = value.clone();
      _defer(name, () => setVec3(name, copy));
      return;
    }
    _overridden.add(name);
    _assigned[name] = value.clone();
    _writeFloats(_slot(name, FmatType.vec3).offsetBytes, value.storage);
  }

  void setVec4(String name, Vector4 value) {
    if (isPending) {
      final copy = value.clone();
      _defer(name, () => setVec4(name, copy));
      return;
    }
    _overridden.add(name);
    _assigned[name] = value.clone();
    _writeFloats(_slot(name, FmatType.vec4).offsetBytes, value.storage);
  }

  void setMat4(String name, Matrix4 value) {
    if (isPending) {
      final copy = value.clone();
      _defer(name, () => setMat4(name, copy));
      return;
    }
    _overridden.add(name);
    _assigned[name] = value.clone();
    _writeFloats(_slot(name, FmatType.mat4).offsetBytes, value.storage);
  }

  /// Sets a vec4 parameter from a [Rgba]. If the parameter has a
  /// `source_color` hint, it is converted with [ColorToLinear.toLinearRgba]
  /// (sRGB-decoded, matching the shader's `SRGBToLinear`); alpha is written
  /// as-is.
  void setColor(String name, Rgba color) {
    if (_defer(name, () => setColor(name, color))) return;
    _overridden.add(name);
    _assigned[name] = color;
    final slot = _slot(name, FmatType.vec4);
    if (slot.sourceColor) {
      _writeFloats(slot.offsetBytes, color.toLinearRgba().storage);
      return;
    }
    _writeFloats(slot.offsetBytes, [color.r, color.g, color.b, color.a]);
  }

  void setTexture(
    String name,
    gpu.Texture texture, {
    gpu.SamplerOptions? sampler,
  }) {
    if (_defer(name, () => setTexture(name, texture, sampler: sampler))) {
      return;
    }
    final slot = _samplers[name];
    if (slot == null) {
      throw ArgumentError('Unknown sampler parameter "$name".');
    }
    _checkTextureType(name, slot.type, texture);
    _overridden.add(name);
    _assigned[name] = texture;
    slot.texture = texture;
    slot.textureSource = null;
    slot.sampler = sampler;
    notifyMaterialMutated();
  }

  /// Binds a live [TextureSource] (such as a [LiveTexture] or [RenderTexture])
  /// to sampler [name], resolving [TextureSource.sampledTexture] and
  /// [TextureSource.sampledSampler] on every [bind] so updated frames take
  /// effect without re-binding the material.
  void setTextureSource(
    String name,
    TextureSource source, {
    gpu.SamplerOptions? sampler,
  }) {
    if (_defer(name, () => setTextureSource(name, source, sampler: sampler))) {
      return;
    }
    final slot = _samplers[name];
    if (slot == null) {
      throw ArgumentError('Unknown sampler parameter "$name".');
    }
    final current = source.sampledTexture;
    if (current != null) {
      _checkTextureType(name, slot.type, current);
    }
    _overridden.add(name);
    _assigned[name] = source;
    slot.texture = null;
    slot.textureSource = source;
    slot.sampler = sampler;
    notifyMaterialMutated();
  }

  /// Restores a sampler to its declared placeholder.
  @internal
  void clearTexture(String name) {
    if (isPending) {
      _pendingSets!.remove(name);
      return;
    }
    final slot = _samplers[name];
    if (slot == null) {
      throw ArgumentError('Unknown sampler parameter "$name".');
    }
    _overridden.remove(name);
    _assigned.remove(name);
    slot.texture = null;
    slot.textureSource = null;
    slot.sampler = null;
  }

  /// Effective value of a float parameter, the assigned value if set,
  /// otherwise the sidecar default. Throws on an unknown name or wrong type.
  double getFloat(String name) =>
      _block.getFloat32(_slot(name, FmatType.float_).offsetBytes, Endian.host);

  /// Effective value of an int parameter, the assigned value if set,
  /// otherwise the sidecar default. Throws on an unknown name or wrong type.
  int getInt(String name) =>
      _block.getInt32(_slot(name, FmatType.int_).offsetBytes, Endian.host);

  /// Effective value of a vec2 parameter, the assigned value if set,
  /// otherwise the sidecar default. Throws on an unknown name or wrong type.
  Vector2 getVec2(String name) {
    final f = _readFloats(_slot(name, FmatType.vec2).offsetBytes, 2);
    return Vector2(f[0], f[1]);
  }

  /// Effective value of a vec3 parameter, the assigned value if set,
  /// otherwise the sidecar default. Throws on an unknown name or wrong type.
  Vector3 getVec3(String name) {
    final f = _readFloats(_slot(name, FmatType.vec3).offsetBytes, 3);
    return Vector3(f[0], f[1], f[2]);
  }

  /// Effective value of a vec4 parameter, the assigned value if set,
  /// otherwise the sidecar default. Throws on an unknown name or wrong type.
  Vector4 getVec4(String name) {
    final f = _readFloats(_slot(name, FmatType.vec4).offsetBytes, 4);
    return Vector4(f[0], f[1], f[2], f[3]);
  }

  /// Effective value of a mat4 parameter, the assigned value if set,
  /// otherwise the sidecar default. Throws on an unknown name or wrong type.
  Matrix4 getMat4(String name) =>
      Matrix4.fromList(_readFloats(_slot(name, FmatType.mat4).offsetBytes, 16));

  /// Effective value of a vec4 parameter as a [Rgba], the assigned value if
  /// set, otherwise the sidecar default. For a `source_color`-hinted
  /// parameter the rgb channels are sRGB-encoded back from the stored linear
  /// value, the inverse of [setColor]; alpha is read as-is. A non-source_color
  /// parameter reads its raw channels unencoded. Throws on an unknown name or
  /// wrong type.
  Rgba getColor(String name) {
    final slot = _slot(name, FmatType.vec4);
    final f = _readFloats(slot.offsetBytes, 4);
    var r = f[0], g = f[1], b = f[2];
    if (slot.sourceColor) {
      r = _linearToSrgb(r);
      g = _linearToSrgb(g);
      b = _linearToSrgb(b);
    }
    return Rgba(r, g, b, f[3]);
  }

  /// The texture bound to sampler [name], or null when unset. The engine
  /// binds the declared placeholder at draw time for an unset sampler, so
  /// that placeholder is never surfaced here. Throws on an unknown sampler
  /// name.
  gpu.Texture? getTexture(String name) {
    if (isPending) throw _notLoaded();
    final slot = _samplers[name];
    if (slot == null) {
      throw ArgumentError('Unknown sampler parameter "$name".');
    }
    return slot.textureSource?.sampledTexture ?? slot.texture;
  }

  /// Effective value of a declared parameter, boxed as [double], [int],
  /// [Vector2], [Vector3], [Vector4], or [Matrix4] matching its declared
  /// type. For samplers use [getTexture]. Throws on an unknown name.
  Object getParameter(String name) {
    final type = _slot(name, null).type;
    return switch (type) {
      FmatType.float_ => getFloat(name),
      FmatType.int_ => getInt(name),
      FmatType.vec2 => getVec2(name),
      FmatType.vec3 => getVec3(name),
      FmatType.vec4 => getVec4(name),
      FmatType.mat4 => getMat4(name),
      // Samplers are declared separately (see _samplers) and never appear in
      // _layout, so _slot never returns one of these for a plain parameter.
      FmatType.sampler2d ||
      FmatType.samplerCube ||
      FmatType.sampler2DArray ||
      FmatType.sampler3d => throw StateError('unreachable: sampler type'),
    };
  }

  /// Every declared scalar/vector parameter (not samplers, see
  /// [samplerNames]), with its GLSL type spelling and sidecar-declared
  /// default (null if none was declared).
  Iterable<({String name, String type, Object? defaultValue})> get parameters =>
      _layout.entries.map(
        (e) => (
          name: e.key,
          type: e.value.type.glslType,
          defaultValue: _defaults[e.key],
        ),
      );

  /// Dynamic, type-checked assignment. Dispatches on the parameter's declared
  /// type and throws if [value]'s runtime type does not match.
  void operator []=(String name, Object value) {
    if (isPending) {
      // The value as it is now, as the typed setters keep it.
      final kept = switch (value) {
        final Vector2 v => v.clone(),
        final Vector3 v => v.clone(),
        final Vector4 v => v.clone(),
        final Matrix4 v => v.clone(),
        _ => value,
      };
      _defer(name, () => this[name] = kept);
      return;
    }
    final slot = _layout[name];
    if (slot != null) {
      _setDynamic(name, slot.type, value);
      return;
    }
    if (_samplers.containsKey(name)) {
      if (value is gpu.Texture) {
        setTexture(name, value);
        return;
      }
      if (value is TextureSource) {
        setTextureSource(name, value);
        return;
      }
      throw ArgumentError(
        'Sampler parameter "$name" requires a gpu.Texture or TextureSource.',
      );
    }
    throw ArgumentError('Unknown material parameter "$name".');
  }

  /// Whether this material has a non-empty `MaterialParams` uniform block (any
  /// non-sampler parameters). When false the generated shaders declare no block
  /// and none is bound.
  @internal
  bool get hasUniformBlock => _block.lengthInBytes > 0;

  /// Whether this material declares any parameter at all (the uniform block
  /// or samplers). Mirrors the emitter's condition for declaring the
  /// `FragmentKeepAlive` block, so the runtime binds it exactly when the
  /// generated shader carries it.
  @internal
  bool get hasAnyParameters =>
      hasUniformBlock || _samplers.values.any((s) => !s.vertexStage);

  /// Binds only the `MaterialParams` uniform block on [shader] into [pass],
  /// not the sampler parameters. Used to make the block available to the
  /// vertex stage.
  void bindUniformBlock(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {
    if (_block.lengthInBytes > 0) {
      pass.bindUniform(
        shader.cachedUniformSlot(_blockName),
        transientsBuffer.emplace(_block),
      );
    }
  }

  /// Where a velocity vertex variant's block holds [names], the parameters
  /// its hook reads, or null when it holds none of this material's.
  ///
  /// [offsetOf] gives the byte offset of a block member (`current_<name>`
  /// and `previous_<name>`) and [sizeInBytes] the block's size, both from the
  /// variant's reflection.
  @internal
  VelocityParameterBlock? velocityBlock(
    Iterable<String> names, {
    required int sizeInBytes,
    required int? Function(String member) offsetOf,
  }) {
    final ranges = <int>[];
    for (final name in names) {
      final slot = _layout[name];
      final current = offsetOf('current_$name');
      final previous = offsetOf('previous_$name');
      if (slot == null || current == null || previous == null) continue;
      final size = switch (slot.type) {
        FmatType.float_ || FmatType.int_ => 4,
        FmatType.vec2 => 8,
        FmatType.vec3 => 12,
        FmatType.vec4 => 16,
        FmatType.mat4 => 64,
        _ => 0,
      };
      if (size == 0 ||
          slot.offsetBytes + size > _block.lengthInBytes ||
          current + size > sizeInBytes ||
          previous + size > sizeInBytes) {
        continue;
      }
      ranges
        ..add(slot.offsetBytes)
        ..add(size)
        ..add(current)
        ..add(previous);
    }
    if (ranges.isEmpty) return null;
    return VelocityParameterBlock._(this, ranges, sizeInBytes);
  }

  /// A copy of the uniform block as it is now, written into [reuse] when
  /// that has the block's size. Null without a block.
  @internal
  ByteData? snapshotBlock({ByteData? reuse}) {
    final length = _block.lengthInBytes;
    if (length == 0) return null;
    final into = reuse != null && reuse.lengthInBytes == length
        ? reuse
        : ByteData(length);
    into.buffer
        .asUint8List(into.offsetInBytes, length)
        .setAll(0, _block.buffer.asUint8List(_block.offsetInBytes, length));
    return into;
  }

  /// Binds the `stage: vertex` samplers on the material's vertex [shader].
  void bindVertexSamplers(gpu.RenderPass pass, gpu.Shader shader) {
    for (final entry in _samplers.entries) {
      final slot = entry.value;
      if (!slot.vertexStage) continue;
      _bindSamplerSlot(pass, shader, entry.key, slot);
    }
  }

  /// Binds the uniform block and the fragment sampler parameters on [shader]
  /// into [pass].
  void bind(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {
    bindUniformBlock(pass, shader, transientsBuffer);
    for (final entry in _samplers.entries) {
      final slot = entry.value;
      if (slot.vertexStage) continue;
      _bindSamplerSlot(pass, shader, entry.key, slot);
    }
  }

  void _bindSamplerSlot(
    gpu.RenderPass pass,
    gpu.Shader shader,
    String name,
    _SamplerSlot slot,
  ) {
    final source = slot.textureSource;
    final resolved = source != null ? source.sampledTexture : slot.texture;
    if (source != null && resolved != null) {
      _checkTextureType(name, slot.type, resolved);
    }
    final sampler = source != null
        ? samplerOrPlaceholder(resolved, slot.sampler ?? source.sampledSampler)
        : (slot.sampler ?? _defaultSampler);
    pass.bindTexture(
      shader.cachedUniformSlot(name),
      resolved ?? _placeholder(slot.type, slot.defaultPlaceholder),
      sampler: sampler,
    );
  }

  _ParamSlot _slot(String name, FmatType? expected) {
    if (isPending) throw _notLoaded();
    final slot = _layout[name];
    if (slot == null) {
      throw ArgumentError('Unknown material parameter "$name".');
    }
    if (expected != null && slot.type != expected) {
      throw ArgumentError(
        'Parameter "$name" is ${slot.type.glslType}, but a '
        '${expected.glslType} value was set.',
      );
    }
    return slot;
  }

  void _writeFloats(int offset, List<double> values) {
    for (var i = 0; i < values.length; i++) {
      _block.setFloat32(offset + i * 4, values[i], Endian.host);
    }
    notifyMaterialMutated();
  }

  List<double> _readFloats(int offset, int count) => [
    for (var i = 0; i < count; i++)
      _block.getFloat32(offset + i * 4, Endian.host),
  ];

  void _setDynamic(String name, FmatType type, Object value) {
    if (type == FmatType.float_ && value is num) {
      setFloat(name, value.toDouble());
      return;
    }
    if (type == FmatType.int_ && value is int) {
      setInt(name, value);
      return;
    }
    if (type == FmatType.vec2 && value is Vector2) {
      setVec2(name, value);
      return;
    }
    if (type == FmatType.vec3 && value is Vector3) {
      setVec3(name, value);
      return;
    }
    if (type == FmatType.vec4 && value is Vector4) {
      setVec4(name, value);
      return;
    }
    if (type == FmatType.vec4 && value is Rgba) {
      setColor(name, value);
      return;
    }
    if (type == FmatType.mat4 && value is Matrix4) {
      setMat4(name, value);
      return;
    }
    throw ArgumentError(
      'Parameter "$name" is ${type.glslType}; cannot assign a '
      '${value.runtimeType}.',
    );
  }

  void _applyDefault(String name, Object value) =>
      _applyDefaultInto(_block, _layout[name]!, value);

  static void _applyDefaultInto(ByteData block, _ParamSlot slot, Object value) {
    if (slot.type == FmatType.float_) {
      block.setFloat32(
        slot.offsetBytes,
        (value as num).toDouble(),
        Endian.host,
      );
    } else if (slot.type == FmatType.int_) {
      block.setInt32(slot.offsetBytes, (value as num).toInt(), Endian.host);
    } else if (value is List) {
      for (var i = 0; i < value.length; i++) {
        block.setFloat32(
          slot.offsetBytes + i * 4,
          (value[i] as num).toDouble(),
          Endian.host,
        );
      }
    }
  }

  /// Copies one parameter's bytes (its [type]'s component size) from one block
  /// to another, used to carry an explicitly-set value across a refresh.
  static void _copyMember(
    ByteData src,
    int srcOffset,
    ByteData dst,
    int dstOffset,
    FmatType type,
  ) {
    final bytes = type.componentCount * 4;
    for (var i = 0; i < bytes; i++) {
      dst.setUint8(dstOffset + i, src.getUint8(srcOffset + i));
    }
  }

  /// Throws when [texture] cannot be bound to a sampler of [type]. Metal and
  /// Vulkan reject a 2D-array texture on a 2D sampler (and the reverse) at
  /// draw time, and WebGL2 samples it as black, so the mismatch is caught
  /// where it is made.
  static void _checkTextureType(
    String name,
    FmatType type,
    gpu.Texture texture,
  ) {
    final isArray = gpu.isTexture2DArray(texture);
    final is3d = gpu.isTexture3D(texture);
    final String? expected = switch (type) {
      FmatType.sampler2DArray when !isArray => 'a 2D-array texture',
      FmatType.sampler3d when !is3d => 'a 3D texture',
      FmatType.sampler2d when isArray || is3d => 'a 2D texture',
      _ => null,
    };
    if (expected != null) {
      throw ArgumentError(
        'Sampler "$name" is a ${type.glslType} and needs $expected, but a '
        '${texture.textureType.name} texture was set.',
      );
    }
  }

  gpu.Texture _placeholder(FmatType type, FmatHintKind? kind) {
    if (type == FmatType.sampler2DArray) {
      return _arrayPlaceholders[kind] ??= _arrayPlaceholder(kind);
    }
    if (type == FmatType.sampler3d) {
      return _volumePlaceholders[kind] ??= _volumePlaceholder(kind);
    }
    return switch (kind) {
      FmatHintKind.defaultNormal => Material.normalPlaceholder(null),
      FmatHintKind.defaultBlack => Material.getBlackPlaceholderTexture(),
      FmatHintKind.defaultTransparent =>
        Material.getTransparentPlaceholderTexture(),
      // White is the neutral fallback for default_white and for no hint.
      _ => Material.whitePlaceholder(null),
    };
  }

  /// One-layer 1x1 placeholders for array samplers, which cannot take the 2D
  /// ones [Material] keeps, keyed by hint.
  static final Map<FmatHintKind?, gpu.Texture> _arrayPlaceholders = {};
  static final Map<FmatHintKind?, gpu.Texture> _volumePlaceholders = {};

  static gpu.Texture _volumePlaceholder(FmatHintKind? kind) {
    final texture = gpu.createTexture3D(gpu.StorageMode.hostVisible, 1, 1, 1);
    final rgba = switch (kind) {
      FmatHintKind.defaultNormal => 0xFFFF7F7F,
      FmatHintKind.defaultBlack => 0xFF000000,
      FmatHintKind.defaultTransparent => 0x00000000,
      _ => 0xFFFFFFFF,
    };
    final bytes = ByteData(4)..setUint32(0, rgba, Endian.little);
    texture.overwrite(bytes, slice: 0);
    return texture;
  }

  static gpu.Texture _arrayPlaceholder(FmatHintKind? kind) {
    final texture = gpu.createTexture2DArray(
      gpu.StorageMode.hostVisible,
      1,
      1,
      1,
    );
    final rgba = switch (kind) {
      FmatHintKind.defaultNormal => 0xFFFF7F7F,
      FmatHintKind.defaultBlack => 0xFF000000,
      FmatHintKind.defaultTransparent => 0x00000000,
      _ => 0xFFFFFFFF,
    };
    texture.overwrite(Uint32List.fromList([rgba]).buffer.asByteData());
    return texture;
  }
}

// linear -> sRGB, the inverse of ColorToLinear, for reading a source_color
// parameter back out through getColor.
double _linearToSrgb(double c) => c <= 0.0031308
    ? c * 12.92
    : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;

FmatHintKind? _hintKind(String? kind) => switch (kind) {
  'default_white' => FmatHintKind.defaultWhite,
  'default_black' => FmatHintKind.defaultBlack,
  'default_normal' => FmatHintKind.defaultNormal,
  'default_transparent' => FmatHintKind.defaultTransparent,
  _ => null,
};

/// The parameters a velocity vertex variant reads, and where its uniform
/// block holds each at this frame's value and at the last frame's.
@internal
class VelocityParameterBlock {
  VelocityParameterBlock._(this._parameters, this._ranges, int sizeInBytes)
    : _packed = ByteData(sizeInBytes);

  final MaterialParameters _parameters;

  // Four ints per parameter, its offset in the material's block, its byte
  // size, then its current and previous offsets in the velocity block.
  final List<int> _ranges;
  final ByteData _packed;

  /// Whether a parameter the hook reads differs from its value in
  /// [previous], an earlier [MaterialParameters.snapshotBlock].
  bool differsFrom(ByteData previous) {
    final block = _parameters._block;
    if (previous.lengthInBytes != block.lengthInBytes) return false;
    for (var i = 0; i < _ranges.length; i += 4) {
      final offset = _ranges[i];
      final end = offset + _ranges[i + 1];
      for (var b = offset; b < end; b++) {
        if (block.getUint8(b) != previous.getUint8(b)) return true;
      }
    }
    return false;
  }

  /// The block's bytes, with each parameter's value now and its value in
  /// [previous], or now twice when that is null. The returned buffer is
  /// reused by the next call.
  ByteData pack(ByteData? previous) {
    final block = _parameters._block;
    final from =
        previous != null && previous.lengthInBytes == block.lengthInBytes
        ? previous
        : block;
    for (var i = 0; i < _ranges.length; i += 4) {
      final offset = _ranges[i];
      final current = _ranges[i + 2];
      final last = _ranges[i + 3];
      for (var b = 0; b < _ranges[i + 1]; b++) {
        _packed.setUint8(current + b, block.getUint8(offset + b));
        _packed.setUint8(last + b, from.getUint8(offset + b));
      }
    }
    return _packed;
  }
}
