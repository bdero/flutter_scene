import 'dart:typed_data';

import 'package:scene_3d/src/clipping.dart';
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/section_caps.dart';
import 'package:scene_3d/src/shader_chunks.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// Plane rows a shader's `ClipInfo` block holds (clip_planes.glsl).
const int kClipInfoPlaneCapacity = 24;

// Six planes and a box for the scene, and again for the material.
const int _ownerRows = kMaxClipPlanes + 6;
const int _blockFloats = (kClipInfoPlaneCapacity + 1) * 4;

/// The clip planes of the scene being drawn, packed for the frame.
///
/// A scene resolves one before it culls or draws, and the passes read
/// [current]. A material's own planes are packed as its draws are bound.
final class FrameClip {
  FrameClip._();

  /// Packs [planes] and [box] as a scene's clip planes.
  factory FrameClip.resolve(List<Plane> planes, SectionBox? box) {
    if (planes.isEmpty && box == null) return none;
    final clip = FrameClip._();
    clip._sceneCount = _packOwner(clip._sceneRows, 0, planes, box);
    var signature = clip._sceneCount;
    final bits = Uint32List.sublistView(clip._sceneRows);
    for (var i = 0; i < clip._sceneCount * 4; i++) {
      signature = 0x3fffffff & (signature * 31 + (bits[i] & 0x3fffffff));
    }
    clip.sceneSignature = signature;
    return clip;
  }

  /// No scene planes.
  static final FrameClip none = FrameClip._();

  /// The clip planes in force for the scene being drawn.
  static FrameClip current = none;

  final Float32List _sceneRows = Float32List(_ownerRows * 4);
  int _sceneCount = 0;

  /// A hash of the scene's planes, zero with none, for caches that must drop
  /// what they drew when the planes move.
  int sceneSignature = 0;

  /// How many plane rows the scene set, a section box counting six.
  int get sceneCount => _sceneCount;

  /// The scene's plane rows, a normal and a constant each.
  Float32List get sceneRows => _sceneRows;

  /// The fill for the cut faces the scene's planes leave in closed meshes,
  /// and the material it is drawn with, or null for none.
  SectionCaps? caps;
  Material? capMaterial;

  /// Whether draws of [material] are cut by any plane.
  bool clips(Material material) =>
      (_sceneCount > 0 && material.clipsToScene) || material.hasOwnClip;

  /// Whether a plane cuts away everything inside [bounds], so a draw of
  /// [material] with those world bounds shows nothing.
  bool culls(Material material, Aabb3 bounds) {
    if (_sceneCount > 0 &&
        material.clipsToScene &&
        _outside(_sceneRows, _sceneCount, bounds)) {
      return true;
    }
    if (!material.hasOwnClip) return false;
    final count = _packOwn(_ownScratch, 0, material);
    return _outside(_ownScratch, count, bounds);
  }

  /// Whether the world-space [point] on a surface of [material] is cut away.
  bool cuts(Material material, Vector3 point) {
    if (_sceneCount > 0 &&
        material.clipsToScene &&
        _behind(_sceneRows, _sceneCount, point)) {
      return true;
    }
    if (!material.hasOwnClip) return false;
    final count = _packOwn(_ownScratch, 0, material);
    return _behind(_ownScratch, count, point);
  }

  /// Fills [block] (a `ClipInfo`) with the planes that cut [material].
  void _fill(Float32List block, Material? material) {
    var count = 0;
    if (material == null || material.clipsToScene) {
      count = _sceneCount;
      block.setRange(0, count * 4, _sceneRows);
    }
    if (material != null && material.hasOwnClip) {
      count += _packOwn(block, count * 4, material);
    }
    for (var row = count; row < kClipInfoPlaneCapacity; row++) {
      block[row * 4] = 0;
      block[row * 4 + 1] = 0;
      block[row * 4 + 2] = 0;
      block[row * 4 + 3] = 1;
    }
    block[kClipInfoPlaneCapacity * 4] = count.toDouble();
  }

  static final Float32List _ownScratch = Float32List(_ownerRows * 4);

  /// Bumped when a material's own planes are seen to have changed since
  /// they were last packed, so caches of what clipped draws left behind can
  /// tell.
  static int ownEpoch = 0;

  // Packs [material]'s own planes into [rows] from float [offset], noting a
  // change since the last time.
  static int _packOwn(Float32List rows, int offset, Material material) {
    final count = _packOwner(
      rows,
      offset,
      material.clipPlanes,
      material.sectionBox,
    );
    var signature = count;
    for (var i = offset; i < offset + count * 4; i++) {
      signature = 0x3fffffff & (signature * 31 + rows[i].hashCode);
    }
    if (signature != material.clipSignature) {
      material.clipSignature = signature;
      ownEpoch++;
    }
    return count;
  }

  // Writes up to [kMaxClipPlanes] of [planes], then [box]'s faces, as rows
  // from float [offset]. Returns how many rows it wrote.
  static int _packOwner(
    Float32List rows,
    int offset,
    List<Plane> planes,
    SectionBox? box,
  ) {
    assert(
      planes.length <= kMaxClipPlanes,
      'At most $kMaxClipPlanes clip planes apply, ${planes.length} are set.',
    );
    var count = planes.length < kMaxClipPlanes ? planes.length : kMaxClipPlanes;
    for (var i = 0; i < count; i++) {
      final plane = planes[i];
      final o = offset + i * 4;
      rows[o] = plane.normal.x;
      rows[o + 1] = plane.normal.y;
      rows[o + 2] = plane.normal.z;
      rows[o + 3] = plane.constant;
    }
    if (box != null) {
      box.writePlanes(rows, offset + count * 4);
      count += 6;
    }
    return count;
  }

  static bool _outside(Float32List rows, int count, Aabb3 bounds) {
    final min = bounds.min, max = bounds.max;
    for (var o = 0; o < count * 4; o += 4) {
      final nx = rows[o], ny = rows[o + 1], nz = rows[o + 2];
      // The corner farthest along the normal is the last to leave the plane.
      if (nx * (nx < 0 ? min.x : max.x) +
              ny * (ny < 0 ? min.y : max.y) +
              nz * (nz < 0 ? min.z : max.z) +
              rows[o + 3] <
          0) {
        return true;
      }
    }
    return false;
  }

  static bool _behind(Float32List rows, int count, Vector3 point) {
    for (var o = 0; o < count * 4; o += 4) {
      if (rows[o] * point.x +
              rows[o + 1] * point.y +
              rows[o + 2] * point.z +
              rows[o + 3] <
          0) {
        return true;
      }
    }
    return false;
  }
}

/// Whether the user clip planes cut a draw of [geometry] with [material].
///
/// The cut runs in a fragment that reads the world position the standard
/// vertex stages write, and leaves the depth the rasterizer gives. So a
/// vertex stage without those varyings, a material that writes its own
/// depth, and one whose surface is not its geometry (glyph quads) are drawn
/// whole.
bool clipCutsDraw(Geometry geometry, Material material) =>
    clipInUse &&
    FrameClip.current.clips(material) &&
    materialTakesClip(material) &&
    (geometry.emitsStandardVaryings ||
        material.vertexShaderForGeometry(geometry) != null);

/// The twin of the engine cutting shader [name] that also tests the clip
/// planes (see depth_mask.glsl), or null while a page is still fetching the
/// chunk that holds them, which this asks for.
gpu.Shader? clipTwinShader(String name) {
  if (!baseShaderChunkReady(ShaderChunk.clip)) return null;
  return baseShaderLibrary[name];
}

/// Whether the engine's cutting fragments can stand in for [material]'s
/// surface.
bool materialTakesClip(Material material) =>
    !material.overridesDepth && material.objectMaskShader == null;

final ByteData _noMaskInfo = ByteData.sublistView(
  Float32List(12)
    ..[0] = -1.0
    ..[1] = 1.0
    ..[6] = 1.0
    ..[7] = 1.0
    ..[8] = 1.0,
);
final gpu.SamplerOptions _noMaskSampler = gpu.SamplerOptions();

/// Binds a masked depth or coverage [shader]'s alpha mask so that it keeps
/// everything, for a draw that is cut by clip planes alone.
void bindNoAlphaMask(
  gpu.RenderPass pass,
  gpu.Shader shader,
  TransientWriter writer,
) {
  pass.bindUniform(
    shader.cachedUniformSlot('MaskInfo'),
    writer.emplace(_noMaskInfo),
  );
  pass.bindTexture(
    shader.cachedUniformSlot('mask_texture'),
    Material.whitePlaceholder(null),
    sampler: _noMaskSampler,
  );
}

/// Binds the `ClipInfo` block for one pass's draws, reusing the upload while
/// consecutive draws are cut by the same planes.
///
/// A pass makes one for each encode, since what it uploaded is only good for
/// that frame.
final class ClipBinding {
  FrameClip? _clip;
  TransientWriter? _writer;
  gpu.BufferView? _sceneView;
  gpu.BufferView? _noneView;
  Material? _ownMaterial;
  gpu.BufferView? _ownView;

  static final Float32List _block = Float32List(_blockFloats);
  static final ByteData _blockBytes = ByteData.sublistView(_block);

  /// Binds scene plane [row] alone to [shader]'s `ClipInfo`, for counting
  /// the faces that one plane cuts.
  void bindRow(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter writer,
    int row,
  ) {
    final slot = shader.cachedUniformSlot('ClipInfo');
    final size = slot.sizeInBytes;
    if (size == null || size == 0) return;
    if (row != _row || !identical(writer, _rowWriter) || _rowView == null) {
      final rows = FrameClip.current._sceneRows;
      FrameClip.none._fill(_block, null);
      _block.setRange(0, 4, rows, row * 4);
      _block[kClipInfoPlaneCapacity * 4] = 1.0;
      _rowView = writer.emplace(_blockBytes);
      _row = row;
      _rowWriter = writer;
    }
    pass.bindUniform(slot, _rowView!);
  }

  int _row = -1;
  TransientWriter? _rowWriter;
  gpu.BufferView? _rowView;

  /// Binds the planes that cut [material] to [shader]'s `ClipInfo`, when it
  /// declares one. With [cut] false it binds no planes, for a draw that
  /// takes a cutting shader for another reason.
  void bind(
    gpu.RenderPass pass,
    gpu.Shader shader,
    Material material,
    TransientWriter writer, {
    bool cut = true,
  }) {
    final slot = shader.cachedUniformSlot('ClipInfo');
    final size = slot.sizeInBytes;
    if (size == null || size == 0) return;
    final clip = FrameClip.current;
    if (!identical(clip, _clip) || !identical(writer, _writer)) {
      _clip = clip;
      _writer = writer;
      _sceneView = null;
      _noneView = null;
      _ownMaterial = null;
      _ownView = null;
    }
    final gpu.BufferView view;
    if (cut && material.hasOwnClip) {
      if (!identical(material, _ownMaterial) || _ownView == null) {
        clip._fill(_block, material);
        _ownView = writer.emplace(_blockBytes);
        _ownMaterial = material;
      }
      view = _ownView!;
    } else if (cut && material.clipsToScene && clip._sceneCount > 0) {
      var scene = _sceneView;
      if (scene == null) {
        clip._fill(_block, null);
        scene = _sceneView = writer.emplace(_blockBytes);
      }
      view = scene;
    } else {
      var empty = _noneView;
      if (empty == null) {
        FrameClip.none._fill(_block, null);
        empty = _noneView = writer.emplace(_blockBytes);
      }
      view = empty;
    }
    pass.bindUniform(slot, view);
  }
}
