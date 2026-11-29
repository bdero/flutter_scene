import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/src/canvas/canvas_gradient.dart';
import 'package:flutter_scene/src/canvas/canvas_shaders.dart'
    show loadedCanvasShaderLibrary;
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/geometry/vertex_layout.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/render_pass_compat.dart';
import 'package:flutter_scene/src/material/material.dart';
import 'package:flutter_scene/src/material/material_blending.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/render_stats.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';
import 'package:flutter_scene/src/scene_encoder.dart' show resolvePipeline;
import 'package:flutter_scene/src/text/bitmap_glyphs.dart';
import 'package:flutter_scene/src/text/curve_glyph_cache.dart';
import 'package:flutter_scene/src/text/glyph_atlas.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// The fixed-function blend for [mode] over premultiplied color, or null
/// when fixed-function blending cannot reproduce it exactly.
///
/// Covers the Porter-Duff modes plus `plus`, `modulate` and `screen`. The
/// separable modes that need the destination inside the formula (`multiply`,
/// `overlay`, `darken` and the rest) are not expressible with blend factors,
/// so callers fall back for them.
gpu.ColorBlendEquation? canvasBlendEquation(ui.BlendMode mode) =>
    _blendEquations[mode];

final Map<ui.BlendMode, gpu.ColorBlendEquation> _blendEquations = {
  for (final entry in const <ui.BlendMode, (gpu.BlendFactor, gpu.BlendFactor)>{
    ui.BlendMode.clear: (gpu.BlendFactor.zero, gpu.BlendFactor.zero),
    ui.BlendMode.src: (gpu.BlendFactor.one, gpu.BlendFactor.zero),
    ui.BlendMode.dst: (gpu.BlendFactor.zero, gpu.BlendFactor.one),
    ui.BlendMode.srcOver: (
      gpu.BlendFactor.one,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    ui.BlendMode.dstOver: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.one,
    ),
    ui.BlendMode.srcIn: (
      gpu.BlendFactor.destinationAlpha,
      gpu.BlendFactor.zero,
    ),
    ui.BlendMode.dstIn: (gpu.BlendFactor.zero, gpu.BlendFactor.sourceAlpha),
    ui.BlendMode.srcOut: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.zero,
    ),
    ui.BlendMode.dstOut: (
      gpu.BlendFactor.zero,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    ui.BlendMode.srcATop: (
      gpu.BlendFactor.destinationAlpha,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    ui.BlendMode.dstATop: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.sourceAlpha,
    ),
    ui.BlendMode.xor: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    ui.BlendMode.plus: (gpu.BlendFactor.one, gpu.BlendFactor.one),
    ui.BlendMode.modulate: (
      gpu.BlendFactor.destinationColor,
      gpu.BlendFactor.zero,
    ),
    ui.BlendMode.screen: (
      gpu.BlendFactor.one,
      gpu.BlendFactor.oneMinusSourceColor,
    ),
  }.entries)
    entry.key: _equation(entry.value.$1, entry.value.$2, entry.key),
};

gpu.ColorBlendEquation _equation(
  gpu.BlendFactor source,
  gpu.BlendFactor destination,
  ui.BlendMode mode,
) {
  // Alpha takes the color factors, except where a color factor reads color
  // channels, which for alpha means the matching alpha factor.
  gpu.BlendFactor alphaOf(gpu.BlendFactor f) => switch (f) {
    gpu.BlendFactor.destinationColor => gpu.BlendFactor.destinationAlpha,
    gpu.BlendFactor.oneMinusSourceColor => gpu.BlendFactor.oneMinusSourceAlpha,
    _ => f,
  };
  return gpu.ColorBlendEquation(
    colorBlendOperation: gpu.BlendOperation.add,
    sourceColorBlendFactor: source,
    destinationColorBlendFactor: destination,
    alphaBlendOperation: gpu.BlendOperation.add,
    sourceAlphaBlendFactor: alphaOf(source),
    destinationAlphaBlendFactor: alphaOf(destination),
  );
}

/// The canvas quad pipeline layout, slot 0 the unit quad and slot 1 the
/// records.
final VertexLayoutDescriptor kCanvasQuadLayout = VertexLayoutDescriptor(
  buffers: const [
    VertexBufferDescriptor(
      strideInBytes: 8,
      attributes: [
        VertexAttributeDescriptor(
          name: 'corner',
          format: gpu.VertexFormat.float32x2,
        ),
      ],
    ),
    VertexBufferDescriptor(
      strideInBytes: kQuadRecordBytes,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        VertexAttributeDescriptor(
          name: 'i_axes',
          format: gpu.VertexFormat.float32x4,
        ),
        VertexAttributeDescriptor(
          name: 'i_origin',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 16,
        ),
        VertexAttributeDescriptor(
          name: 'i_uv',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 32,
        ),
        VertexAttributeDescriptor(
          name: 'i_color',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 48,
        ),
      ],
    ),
  ],
);

/// The canvas quad motion vector pipeline layout: [kCanvasQuadLayout], then
/// slot 2 with each record's corners last frame.
final VertexLayoutDescriptor kCanvasQuadVelocityLayout = VertexLayoutDescriptor(
  buffers: [
    ...kCanvasQuadLayout.buffers,
    const VertexBufferDescriptor(
      strideInBytes: QuadRecordList.motionFloats * 4,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        VertexAttributeDescriptor(
          name: 'i_previous_axes',
          format: gpu.VertexFormat.float32x4,
        ),
        VertexAttributeDescriptor(
          name: 'i_previous_origin',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 16,
        ),
      ],
    ),
  ],
);

/// The canvas shape pipeline layout, slot 0 the unit quad and slot 1 the
/// shape records.
final VertexLayoutDescriptor kCanvasShapeLayout = VertexLayoutDescriptor(
  buffers: [
    const VertexBufferDescriptor(
      strideInBytes: 8,
      attributes: [
        VertexAttributeDescriptor(
          name: 'corner',
          format: gpu.VertexFormat.float32x2,
        ),
      ],
    ),
    VertexBufferDescriptor(
      strideInBytes: kShapeRecordFloats * 4,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        for (final (i, name) in const [
          'i_axes',
          'i_origin',
          'i_color',
          'i_shape',
          'i_radii',
          'i_stroke',
          'i_gradient',
          'i_gradient_points',
        ].indexed)
          VertexAttributeDescriptor(
            name: name,
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: i * 16,
          ),
      ],
    ),
  ],
);

/// The canvas glyph pipeline layout, slot 0 the unit quad and slot 1 the
/// glyph records.
final VertexLayoutDescriptor kCanvasGlyphLayout = VertexLayoutDescriptor(
  buffers: [
    const VertexBufferDescriptor(
      strideInBytes: 8,
      attributes: [
        VertexAttributeDescriptor(
          name: 'corner',
          format: gpu.VertexFormat.float32x2,
        ),
      ],
    ),
    VertexBufferDescriptor(
      strideInBytes: kShapeRecordFloats * 4,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        for (final (i, name) in const [
          'i_axes',
          'i_origin',
          'i_color',
          'i_extents',
          'i_glyph',
        ].indexed)
          VertexAttributeDescriptor(
            name: name,
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: i * 16,
          ),
      ],
    ),
  ],
);

/// How [CanvasEncoder.encode] draws a layer placed in the 3D world. Reused
/// across draws; callers set every field they rely on.
final class CanvasWorldDraw {
  /// The test against the pass's depth.
  gpu.CompareFunction depthCompare = gpu.CompareFunction.always;

  /// Whether samples write depth.
  bool depthWrite = false;

  /// Whether samples write color. False draws depth alone.
  bool colorWrite = true;

  /// Whether colors decode to linear light, for a pass drawn before tone
  /// mapping.
  bool sceneReferred = false;

  /// The alpha below which a sample is discarded, the rest drawn opaque, or
  /// null to blend.
  double? alphaCutoff;

  /// Whether to write the depth prepass's planar view depth, normal and
  /// roughness (see [depthRow] and [depthNormal]) instead of color, unblended.
  /// Needs [alphaCutoff].
  bool linearDepth = false;

  /// Whether to write the shadow map's light-space depth instead of color,
  /// unblended. Needs [alphaCutoff].
  bool shadow = false;

  /// Maps a layer-space point (x, y, 0, 1) to its planar view depth.
  final vm.Vector4 depthRow = vm.Vector4.zero();

  /// The layer's eye-facing view-space normal, octahedral encoded, in xy, and
  /// its roughness in z.
  final vm.Vector3 depthNormal = vm.Vector3.zero();
}

/// Encodes a [QuadRecordList] into a render pass, one instanced draw per
/// run, in painter order.
///
/// A list's records upload once per frame however many passes encode it, and
/// a list unchanged since the last frame draws from a device buffer of its
/// own, so static content uploads once. Each run draws a slice.
final class CanvasEncoder {
  // Callers draw only once canvasShadersReady() holds.
  static gpu.ShaderLibrary get _library => loadedCanvasShaderLibrary!;
  static gpu.Shader get _vertexShader => _library['CanvasQuadVertex']!;
  static gpu.Shader get _fragmentShader => _library['CanvasQuadFragment']!;
  static gpu.Shader get _sceneFragmentShader =>
      _library['CanvasQuadSceneFragment']!;
  static gpu.Shader get _cutoutFragmentShader =>
      _library['CanvasQuadCutoutFragment']!;
  static gpu.Shader get _sceneCutoutFragmentShader =>
      _library['CanvasQuadSceneCutoutFragment']!;
  static gpu.Shader get _depthFragmentShader =>
      _library['CanvasQuadDepthFragment']!;
  static gpu.Shader get _shadowFragmentShader =>
      _library['CanvasQuadShadowFragment']!;
  static gpu.Shader get _velocityVertexShader =>
      _library['CanvasQuadVelocityVertex']!;
  static gpu.Shader get _velocityFragmentShader =>
      _library['CanvasQuadVelocityFragment']!;
  static gpu.Shader get _shapeVertexShader => _library['CanvasShapeVertex']!;
  static gpu.Shader get _shapeFragmentShader =>
      _library['CanvasShapeFragment']!;
  static gpu.Shader get _glyphVertexShader => _library['CanvasGlyphVertex']!;
  static gpu.Shader get _glyphFragmentShader =>
      _library['CanvasGlyphFragment']!;
  static gpu.Shader get _textAtlasFragmentShader =>
      _library['CanvasTextAtlasFragment']!;
  static gpu.Shader get _colorGlyphFragmentShader =>
      _library['CanvasColorGlyphFragment']!;

  static final gpu.SamplerOptions _linear = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  static final gpu.SamplerOptions _mipmapped = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  static final gpu.SamplerOptions _nearest = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  static gpu.BufferView? _quad;

  static gpu.BufferView _unitQuad() {
    final cached = _quad;
    if (cached != null) return cached;
    final corners = Float32List.fromList(const <double>[
      0, 0, 1, 0, 0, 1, //
      0, 1, 1, 0, 1, 1, //
    ]);
    final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(corners),
    );
    return _quad = gpu.BufferView(
      buffer,
      offsetInBytes: 0,
      lengthInBytes: corners.lengthInBytes,
    );
  }

  /// Uploads glyphs added to the text caches since the last call. Call
  /// before opening the render pass that encodes records drawing text,
  /// since an upload can submit work of its own.
  static void prepare() {
    GradientRamps.instance.flush();
    GlyphAtlas.instance.flush();
    CurveGlyphCache.instance.flush();
    BitmapGlyphCache.instance.flush();
  }

  final Float32List _viewScratch = Float32List(24);
  final Float32List _cutoutScratch = Float32List(4);
  final Float32List _textScratch = Float32List(4);
  final Float32List _shapeScratch = Float32List(24);

  /// Draws [records] into [pass], whose color target is [targetWidth] by
  /// [targetHeight] pixels, mapping layer space to clip space through
  /// [viewTransform].
  ///
  /// [world] draws a layer placed in the 3D world as it describes: each
  /// sample takes its projected depth. Shapes and text have no depth
  /// prepass, shadow or motion draws, so those skip them.
  /// [pixelSnap] snaps the corners of axis-aligned quads to the pixel grid of
  /// a target [pixelGrid] large (by default the target's own).
  ///
  /// Clears the pass's bindings first. Leaves the scissor set to the last
  /// run's, so a caller drawing more afterwards sets its own state.
  void encode(
    gpu.RenderPass pass,
    QuadRecordList records, {
    required vm.Matrix4 viewTransform,
    required int targetWidth,
    required int targetHeight,
    required TransientWriter uniforms,
    CanvasWorldDraw? world,
    bool pixelSnap = false,
    ui.Size? pixelGrid,
  }) {
    if (records.isEmpty) return;
    final inWorld = world != null;
    final cutout = world?.alphaCutoff;
    final shadow = world?.shadow ?? false;
    final linearDepth = (world?.linearDepth ?? false) || shadow;
    assert(!linearDepth || cutout != null, 'Only a cutout layer has depth.');
    final quadFragment = shadow
        ? _shadowFragmentShader
        : linearDepth
        ? _depthFragmentShader
        : switch ((world?.sceneReferred ?? false, cutout != null)) {
            (false, false) => _fragmentShader,
            (true, false) => _sceneFragmentShader,
            (false, true) => _cutoutFragmentShader,
            (true, true) => _sceneCutoutFragmentShader,
          };
    if (cutout != null) {
      _cutoutScratch[0] = cutout;
      _cutoutScratch.setAll(1, world!.depthNormal.storage);
    }
    // The pass may hold another draw's bindings in the slots these shaders
    // use, and a stale one can win over the run's.
    pass.clearBindings();
    pass.setCullMode(gpu.CullMode.none);
    pass.setDepthWriteEnable(world?.depthWrite ?? false);
    pass.setDepthCompareOperation(
      world?.depthCompare ?? gpu.CompareFunction.always,
    );
    // Some backends cannot blend the prepass's float target. A depth-only
    // draw keeps the color by blending in nothing.
    pass.setColorBlendEnable(!linearDepth);
    final keepColor = !(world?.colorWrite ?? true);

    final all = _upload(records);

    CanvasRecordKind? boundKind;
    gpu.Texture? boundTexture;
    CanvasFilter? boundFilter;
    gpu.ColorBlendEquation? boundEquation;
    var boundScissor = false;
    var boundDepth = false;
    for (var i = 0; i < records.runCount; i++) {
      final run = records.run(i);
      if (run.count == 0) continue;
      // Shapes and text have no depth prepass, shadow or motion draws.
      if (linearDepth && run.kind != CanvasRecordKind.quad) continue;
      if (run.kind != boundKind) {
        // Bindings outlive draws, and one pipeline must not receive another's
        // (binding a slot a shader lacks crashes Metal).
        if (boundKind != null) pass.clearBindings();
        _bindKind(
          pass,
          run.kind,
          viewTransform,
          targetWidth,
          targetHeight,
          uniforms,
          records,
          quadFragment: quadFragment,
          world: world,
          pixelSnap: pixelSnap,
          pixelGrid: pixelGrid,
        );
        boundKind = run.kind;
        boundTexture = null;
        boundFilter = null;
      }
      if (run.kind == CanvasRecordKind.textAtlas) {
        final texture = run.texture!;
        if (!identical(texture, boundTexture)) {
          pass.bindTexture(
            _textAtlasFragmentShader.cachedUniformSlot('glyph_coverage'),
            texture,
            sampler: _nearest,
          );
          boundTexture = texture;
        }
      } else if (run.kind == CanvasRecordKind.glyph ||
          run.kind == CanvasRecordKind.colorGlyph) {
        // Glyph data is read with texelFetch, and float textures filtered
        // linearly are incomplete on WebGL2 without an extension.
        final texture = run.dataPage!.texture;
        if (!identical(texture, boundTexture)) {
          final shader = run.kind == CanvasRecordKind.glyph
              ? _glyphFragmentShader
              : _colorGlyphFragmentShader;
          pass.bindTexture(
            shader.cachedUniformSlot('glyph_data'),
            texture,
            sampler: _nearest,
          );
          boundTexture = texture;
        }
      } else if (run.kind == CanvasRecordKind.shape) {
        // Shapes share one gradient ramp texture, bound once per kind bind.
        final texture =
            GradientRamps.instance.texture ??
            Material.getWhitePlaceholderTexture();
        if (!identical(texture, boundTexture)) {
          pass.bindTexture(
            _shapeFragmentShader.cachedUniformSlot('gradient_ramp'),
            texture,
            sampler: _linear,
          );
          boundTexture = texture;
        }
      } else if (run.kind == CanvasRecordKind.quad) {
        final texture = run.texture ?? Material.getWhitePlaceholderTexture();
        if (!identical(texture, boundTexture) || run.filter != boundFilter) {
          pass.bindTexture(
            quadFragment.cachedUniformSlot('sprite_texture'),
            texture,
            sampler: switch (run.filter) {
              CanvasFilter.nearest => _nearest,
              CanvasFilter.linear => _linear,
              CanvasFilter.mipmapped => _mipmapped,
            },
          );
          boundTexture = texture;
          boundFilter = run.filter;
        }
      }
      final blending = run.blending;
      // Unsupported modes never reach a list; DrawList2D rejects them.
      final equation = keepColor
          ? _keepDestination
          : blending != null
          ? blendEquationFor(blending)
          : canvasBlendEquation(run.blendMode)!;
      if (!identical(equation, boundEquation)) {
        pass.setColorBlendEquation(equation);
        boundEquation = equation;
      }
      // TODO(canvas-world-overdraw): keep translucent strokes in world
      // layers from blending twice where they overlap themselves; the depth
      // there is the scene's, so the record-depth trick does not apply.
      if (!inWorld && run.preventOverdraw != boundDepth) {
        // Each overdraw-prevented draw has its own increasing depth, so its
        // samples pass once and later draws still pass over them.
        pass.setDepthWriteEnable(run.preventOverdraw);
        pass.setDepthCompareOperation(
          run.preventOverdraw
              ? gpu.CompareFunction.greater
              : gpu.CompareFunction.always,
        );
        boundDepth = run.preventOverdraw;
      }
      // A shadow tile does not share the view's pixels, so it draws its
      // casters unclipped.
      if (!shadow) {
        if (run.hasScissor) {
          pass.setScissor(
            _scissorFor(run, viewTransform, targetWidth, targetHeight),
          );
          boundScissor = true;
        } else if (boundScissor) {
          pass.setScissor(
            gpu.Scissor(width: targetWidth, height: targetHeight),
          );
          boundScissor = false;
        }
      }
      final stride =
          run.kind == CanvasRecordKind.quad ||
              run.kind == CanvasRecordKind.textAtlas
          ? kQuadRecordBytes
          : kShapeRecordFloats * 4;
      pass.bindVertexBuffer(
        gpu.BufferView(
          all.buffer,
          offsetInBytes: all.offsetInBytes + run.start * kQuadRecordBytes,
          lengthInBytes: run.count * stride,
        ),
        slot: 1,
      );
      drawCompat(pass, 6, instanceCount: run.count);
    }
  }

  // Binds the pipeline, unit quad and view uniform for records of [kind],
  // quads through [quadFragment].
  void _bindKind(
    gpu.RenderPass pass,
    CanvasRecordKind kind,
    vm.Matrix4 viewTransform,
    int targetWidth,
    int targetHeight,
    TransientWriter uniforms,
    QuadRecordList records, {
    required gpu.Shader quadFragment,
    required CanvasWorldDraw? world,
    required bool pixelSnap,
    required ui.Size? pixelGrid,
  }) {
    final (vertexShader, fragmentShader, layout, block) = switch (kind) {
      CanvasRecordKind.quad => (
        _vertexShader,
        quadFragment,
        kCanvasQuadLayout,
        'CanvasInfo',
      ),
      CanvasRecordKind.shape => (
        _shapeVertexShader,
        _shapeFragmentShader,
        kCanvasShapeLayout,
        'ShapeInfo',
      ),
      CanvasRecordKind.glyph => (
        _glyphVertexShader,
        _glyphFragmentShader,
        kCanvasGlyphLayout,
        'GlyphInfo',
      ),
      CanvasRecordKind.colorGlyph => (
        _glyphVertexShader,
        _colorGlyphFragmentShader,
        kCanvasGlyphLayout,
        'GlyphInfo',
      ),
      CanvasRecordKind.textAtlas => (
        _vertexShader,
        _textAtlasFragmentShader,
        kCanvasQuadLayout,
        'CanvasInfo',
      ),
    };
    pass.bindPipeline(
      resolvePipeline(vertexShader, fragmentShader, vertexLayout: layout),
    );
    activeRenderCounters.pipelineBinds++;
    bindVertexBufferCompat(pass, _unitQuad(), 6);
    if (kind == CanvasRecordKind.glyph || kind == CanvasRecordKind.textAtlas) {
      _textScratch
        ..[0] = records.textContrast
        ..[1] = records.textGamma
        ..[2] = (world?.sceneReferred ?? false) ? 1 : 0
        ..[3] = world?.alphaCutoff ?? -1;
      pass.bindUniform(
        fragmentShader.cachedUniformSlot('TextInfo'),
        uniforms.emplace(scratchBytesOf(_textScratch)),
      );
    }
    if (kind == CanvasRecordKind.quad || kind == CanvasRecordKind.textAtlas) {
      _viewScratch
        ..setAll(0, viewTransform.storage)
        ..[16] = world != null ? 1 : 0
        ..[17] = pixelSnap ? 1 : 0
        ..[18] = pixelGrid?.width ?? targetWidth.toDouble()
        ..[19] = pixelGrid?.height ?? targetHeight.toDouble()
        ..setAll(20, (world?.depthRow ?? _noDepthRow).storage);
      pass.bindUniform(
        vertexShader.cachedUniformSlot(block),
        uniforms.emplace(scratchBytesOf(_viewScratch)),
      );
      if (kind == CanvasRecordKind.quad && world?.alphaCutoff != null) {
        pass.bindUniform(
          fragmentShader.cachedUniformSlot('CutoutInfo'),
          uniforms.emplace(scratchBytesOf(_cutoutScratch)),
        );
      }
    } else {
      _shapeScratch
        ..setAll(0, viewTransform.storage)
        ..[16] = targetWidth.toDouble()
        ..[17] = targetHeight.toDouble()
        ..[18] = world != null ? 1 : 0
        ..[19] = (world?.sceneReferred ?? false) ? 1 : 0
        ..[20] = world?.alphaCutoff ?? -1
        ..[21] = 0
        ..[22] = 0
        ..[23] = 0;
      pass.bindUniform(
        vertexShader.cachedUniformSlot(block),
        uniforms.emplace(scratchBytesOf(_shapeScratch)),
      );
    }
  }

  final Float32List _motionScratch = Float32List(36);
  final Float32List _jitterScratch = Float32List(4);

  /// Draws motion vectors for the quads of a cut out world layer into a
  /// VelocityPass [pass], placing each corner as the depth prepass did through
  /// [viewTransform] and carrying its place last frame through
  /// [previousTransform] (layer space last frame to last frame's clip space)
  /// and now through [stillTransform] (layer space now to last frame's clip
  /// space). [previousJitter] is last frame's jitter in normalized device
  /// coordinates. Samples below [alphaCutoff] draw nothing. Uses the pass's
  /// depth state.
  void encodeVelocity(
    gpu.RenderPass pass,
    QuadRecordList records, {
    required vm.Matrix4 viewTransform,
    required vm.Matrix4 previousTransform,
    required vm.Matrix4 stillTransform,
    required vm.Vector2 previousJitter,
    required double alphaCutoff,
    required int targetWidth,
    required int targetHeight,
    required TransientWriter uniforms,
    bool pixelSnap = false,
    ui.Size? pixelGrid,
  }) {
    if (records.isEmpty) return;
    final vertex = _velocityVertexShader;
    final fragment = _velocityFragmentShader;
    pass.clearBindings();
    pass.setCullMode(gpu.CullMode.none);
    pass.setColorBlendEnable(false);
    pass.bindPipeline(
      resolvePipeline(
        vertex,
        fragment,
        vertexLayout: kCanvasQuadVelocityLayout,
      ),
    );
    bindVertexBufferCompat(pass, _unitQuad(), 6);
    _viewScratch
      ..setAll(0, viewTransform.storage)
      ..[16] = 1
      ..[17] = pixelSnap ? 1 : 0
      ..[18] = pixelGrid?.width ?? targetWidth.toDouble()
      ..[19] = pixelGrid?.height ?? targetHeight.toDouble()
      ..setAll(20, _noDepthRow.storage);
    pass.bindUniform(
      vertex.cachedUniformSlot('CanvasInfo'),
      uniforms.emplace(scratchBytesOf(_viewScratch)),
    );
    _motionScratch
      ..setAll(0, previousTransform.storage)
      ..setAll(16, stillTransform.storage)
      ..[32] = records.motionStationary ? 1 : 0;
    pass.bindUniform(
      vertex.cachedUniformSlot('CanvasMotionInfo'),
      uniforms.emplace(scratchBytesOf(_motionScratch)),
    );
    _cutoutScratch
      ..[0] = alphaCutoff
      ..[1] = 0
      ..[2] = 0
      ..[3] = 0;
    pass.bindUniform(
      fragment.cachedUniformSlot('CutoutInfo'),
      uniforms.emplace(scratchBytesOf(_cutoutScratch)),
    );
    _jitterScratch
      ..[2] = previousJitter.x
      ..[3] = previousJitter.y;
    pass.bindUniform(
      fragment.cachedUniformSlot('MotionJitter'),
      uniforms.emplace(scratchBytesOf(_jitterScratch)),
    );
    final all = _upload(records);
    // A stationary layer's shader reads no motion, so the records stand in.
    final motion = records.motionStationary
        ? all
        : instanceTransients.emplaceTyped(
            Float32List.sublistView(
              records.motion,
              0,
              records.slotCount * QuadRecordList.motionFloats,
            ),
          );
    gpu.Texture? boundTexture;
    CanvasFilter? boundFilter;
    for (var i = 0; i < records.runCount; i++) {
      final run = records.run(i);
      if (run.count == 0 || run.kind != CanvasRecordKind.quad) continue;
      final texture = run.texture ?? Material.getWhitePlaceholderTexture();
      if (!identical(texture, boundTexture) || run.filter != boundFilter) {
        pass.bindTexture(
          fragment.cachedUniformSlot('sprite_texture'),
          texture,
          sampler: switch (run.filter) {
            CanvasFilter.nearest => _nearest,
            CanvasFilter.linear => _linear,
            CanvasFilter.mipmapped => _mipmapped,
          },
        );
        boundTexture = texture;
        boundFilter = run.filter;
      }
      pass.bindVertexBuffer(
        gpu.BufferView(
          all.buffer,
          offsetInBytes: all.offsetInBytes + run.start * kQuadRecordBytes,
          lengthInBytes: run.count * kQuadRecordBytes,
        ),
        slot: 1,
      );
      final motionStride = records.motionStationary
          ? kQuadRecordBytes
          : QuadRecordList.motionFloats * 4;
      pass.bindVertexBuffer(
        gpu.BufferView(
          motion.buffer,
          offsetInBytes: motion.offsetInBytes + run.start * motionStride,
          lengthInBytes: run.count * motionStride,
        ),
        slot: 2,
      );
      drawCompat(pass, 6, instanceCount: run.count);
    }
  }

  static final Expando<_RecordUpload> _uploads = Expando('canvas upload');

  // [records]' data on the GPU: this frame's upload when it already made
  // one, a retained copy once it has held still across a frame, or a new
  // transient upload.
  static gpu.BufferView _upload(QuadRecordList records) {
    final frame = records.builtFrame;
    final upload = _uploads[records];
    if (upload != null && upload.version == records.version) {
      final retained = upload.retained;
      if (retained != null) return retained;
      if (frame != 0 && upload.frame == frame) return upload.view;
      if (frame != 0) {
        // Unchanged into a new frame: keep it on the GPU. A list that later
        // changes uploads anew and lets this buffer go.
        final bytes = ByteData.sublistView(
          records.data,
          0,
          records.slotCount * kQuadRecordFloats,
        );
        final buffer = gpu.gpuContext.createDeviceBufferWithCopy(bytes);
        return upload.retained = gpu.BufferView(
          buffer,
          offsetInBytes: 0,
          lengthInBytes: bytes.lengthInBytes,
        );
      }
    }
    final view = instanceTransients.emplaceTyped(
      Float32List.sublistView(
        records.data,
        0,
        records.slotCount * kQuadRecordFloats,
      ),
    );
    _uploads[records] = _RecordUpload(records.version, frame, view);
    return view;
  }

  static final vm.Vector4 _noDepthRow = vm.Vector4.zero();

  // Adds nothing to the destination, for a draw that writes depth alone.
  static final gpu.ColorBlendEquation _keepDestination = _equation(
    gpu.BlendFactor.zero,
    gpu.BlendFactor.one,
    ui.BlendMode.dst,
  );

  // The run's layer-space scissor mapped to target pixels. Clip space is
  // y-up and targets are stored top-down, so clip y = 1 is row 0.
  static gpu.Scissor _scissorFor(
    CanvasRun run,
    vm.Matrix4 view,
    int width,
    int height,
  ) {
    final m = view.storage;
    var minX = double.infinity;
    var minY = double.infinity;
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    for (var corner = 0; corner < 4; corner++) {
      final x = corner.isEven ? run.scissorLeft : run.scissorRight;
      final y = corner < 2 ? run.scissorTop : run.scissorBottom;
      final w = m[3] * x + m[7] * y + m[15];
      final cx = (m[0] * x + m[4] * y + m[12]) / w;
      final cy = (m[1] * x + m[5] * y + m[13]) / w;
      final px = (cx * 0.5 + 0.5) * width;
      final py = (0.5 - cy * 0.5) * height;
      minX = math.min(minX, px);
      minY = math.min(minY, py);
      maxX = math.max(maxX, px);
      maxY = math.max(maxY, py);
    }
    final left = minX.round().clamp(0, width);
    final top = minY.round().clamp(0, height);
    final right = maxX.round().clamp(left, width);
    final bottom = maxY.round().clamp(top, height);
    return gpu.Scissor(
      x: left,
      y: top,
      width: right - left,
      height: bottom - top,
    );
  }
}

// A record list's latest upload.
final class _RecordUpload {
  _RecordUpload(this.version, this.frame, this.view);

  /// The list's version when uploaded.
  final int version;

  /// The canvas frame it was uploaded in, or 0 outside frames.
  final int frame;

  /// The transient upload, valid for [frame] only.
  final gpu.BufferView view;

  /// A device buffer holding the same records across frames.
  gpu.BufferView? retained;
}
