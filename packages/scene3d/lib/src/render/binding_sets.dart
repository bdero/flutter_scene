/// Texture binding sets: a material's textures bound to a draw with one call
/// instead of one `bindTexture` per sampler.
///
/// A binding set resolves its textures against the shader once, when it is
/// created (see `GpuContext.createBindingSet` in Flutter GPU), so a draw that
/// binds it skips the per-texture work a single binding repeats on every
/// draw. The uniform blocks stay single bindings: they change on every draw.
library;

import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'package:scene3d/src/render/render_stats.dart';

/// Whether materials bind their textures as sets, and the slots they use.
/// {@category Debugging and profiling}
abstract final class BindingSets {
  /// Turns the sets off for the whole process; the draws then bind each
  /// texture alone, as they do on a backend without sets. On by default.
  static bool enabled = true;

  /// Whether a bind should build sets: [enabled] and the backend supports
  /// them (Impeller does, WebGL2 and WebGPU do not).
  static bool get active => enabled && gpu.supportsBindingSets;

  /// The set slot of a material's own textures.
  static const int materialSlot = 0;

  /// The set slot of a shadow catcher's engine textures.
  static const int shadowSlot = 1;

  /// Binds [set] to [pass] at [slot] and counts it.
  static void bind(gpu.RenderPass pass, gpu.BindingSet set, int slot) {
    activeRenderCounters.setBinds++;
    gpu.bindRenderPassSet(pass, set, slot: slot);
  }
}

/// The binding set a caller built for a list of textures, kept for the next
/// bind with the same textures.
///
/// One entry per shader, up to [maxShaders] shaders (a material has one
/// variant per lighting layout): a bind with a texture or a sampler that
/// differs from the entry's replaces it. The entry keeps the textures and a
/// copy of every sampler's values, because a [gpu.SamplerOptions] is mutable
/// and an identity check would miss a field changed in place.
final class TextureSetCache {
  /// Shaders kept before the cache starts over.
  static const int maxShaders = 4;

  final List<_Entry> _entries = [];

  /// The set for [textures] read through [slots] and [samplers] on [shader],
  /// created when no entry matches. The lists are parallel and are copied on a
  /// miss, so the caller may reuse them.
  gpu.BindingSet resolve(
    gpu.Shader shader,
    List<gpu.UniformSlot> slots,
    List<gpu.Texture> textures,
    List<gpu.SamplerOptions?> samplers,
  ) {
    var index = -1;
    for (var i = 0; i < _entries.length; i++) {
      final entry = _entries[i];
      if (!identical(entry.shader, shader)) continue;
      if (entry.matches(slots, textures, samplers)) return entry.set;
      index = i;
      break;
    }
    final entry = _Entry(shader, List.of(slots), List.of(textures), [
      for (final sampler in samplers) _copyOf(sampler),
    ], gpu.createBindingSet(slots, textures, samplers));
    activeRenderCounters.setCreates++;
    if (index >= 0) {
      _entries[index] = entry;
    } else {
      if (_entries.length >= maxShaders) _entries.clear();
      _entries.add(entry);
    }
    return entry.set;
  }

  static gpu.SamplerOptions? _copyOf(gpu.SamplerOptions? sampler) =>
      sampler == null
      ? null
      : gpu.SamplerOptions(
          minFilter: sampler.minFilter,
          magFilter: sampler.magFilter,
          mipFilter: sampler.mipFilter,
          widthAddressMode: sampler.widthAddressMode,
          heightAddressMode: sampler.heightAddressMode,
          maxAnisotropy: sampler.maxAnisotropy,
        );
}

final class _Entry {
  _Entry(this.shader, this.slots, this.textures, this.samplers, this.set);

  final gpu.Shader shader;
  final List<gpu.UniformSlot> slots;
  final List<gpu.Texture> textures;
  final List<gpu.SamplerOptions?> samplers;
  final gpu.BindingSet set;

  bool matches(
    List<gpu.UniformSlot> otherSlots,
    List<gpu.Texture> otherTextures,
    List<gpu.SamplerOptions?> otherSamplers,
  ) {
    final length = textures.length;
    if (otherTextures.length != length ||
        otherSlots.length != length ||
        otherSamplers.length != length) {
      return false;
    }
    for (var i = 0; i < length; i++) {
      if (!identical(slots[i], otherSlots[i]) ||
          !identical(textures[i], otherTextures[i])) {
        return false;
      }
      final mine = samplers[i];
      final other = otherSamplers[i];
      if (mine == null || other == null) {
        if (mine != null || other != null) return false;
        continue;
      }
      if (mine.minFilter != other.minFilter ||
          mine.magFilter != other.magFilter ||
          mine.mipFilter != other.mipFilter ||
          mine.widthAddressMode != other.widthAddressMode ||
          mine.heightAddressMode != other.heightAddressMode ||
          mine.maxAnisotropy != other.maxAnisotropy) {
        return false;
      }
    }
    return true;
  }
}
