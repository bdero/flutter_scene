import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene_3d/src/canvas/canvas_shader_features.dart';
import 'package:scene_3d/src/canvas/canvas_gradient.dart';
import 'package:scene_3d/src/canvas/coverage_atlas.dart';
import 'package:scene_3d/src/canvas/path_atlas.dart';
import 'package:scene_3d/src/canvas/canvas_shaders.dart'
    show loadedCanvasShaderLibrary;
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/render_stats.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/text/bitmap_glyphs.dart';
import 'package:scene_3d/src/text/curve_glyph_cache.dart';
import 'package:scene_3d/src/text/glyph_atlas.dart';
import 'package:vector_math/vector_math.dart' as vm;
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';
import 'package:scene_3d/src/canvas/material_2d.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show kCanvasItemFloats;
import 'package:scene_3d/src/fmat/fmat_emitter.dart'
    show CanvasMaterialKind, CanvasMaterialOutput;

/// The fixed-function blend for [mode] over premultiplied color, or null
/// when fixed-function blending cannot reproduce it exactly.
///
/// Covers the Porter-Duff modes plus `plus`, `modulate` and `screen`. The
/// separable modes that need the destination inside the formula (`multiply`,
/// `overlay`, `darken` and the rest) are not expressible with blend factors,
/// so callers fall back for them.
gpu.ColorBlendEquation? canvasBlendEquation(BlendMode2D mode) =>
    _blendEquations[mode];

final Map<BlendMode2D, gpu.ColorBlendEquation> _blendEquations = {
  for (final entry in const <BlendMode2D, (gpu.BlendFactor, gpu.BlendFactor)>{
    BlendMode2D.clear: (gpu.BlendFactor.zero, gpu.BlendFactor.zero),
    BlendMode2D.src: (gpu.BlendFactor.one, gpu.BlendFactor.zero),
    BlendMode2D.dst: (gpu.BlendFactor.zero, gpu.BlendFactor.one),
    BlendMode2D.srcOver: (
      gpu.BlendFactor.one,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    BlendMode2D.dstOver: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.one,
    ),
    BlendMode2D.srcIn: (gpu.BlendFactor.destinationAlpha, gpu.BlendFactor.zero),
    BlendMode2D.dstIn: (gpu.BlendFactor.zero, gpu.BlendFactor.sourceAlpha),
    BlendMode2D.srcOut: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.zero,
    ),
    BlendMode2D.dstOut: (
      gpu.BlendFactor.zero,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    BlendMode2D.srcATop: (
      gpu.BlendFactor.destinationAlpha,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    BlendMode2D.dstATop: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.sourceAlpha,
    ),
    BlendMode2D.xor: (
      gpu.BlendFactor.oneMinusDestinationAlpha,
      gpu.BlendFactor.oneMinusSourceAlpha,
    ),
    BlendMode2D.plus: (gpu.BlendFactor.one, gpu.BlendFactor.one),
    BlendMode2D.modulate: (
      gpu.BlendFactor.destinationColor,
      gpu.BlendFactor.zero,
    ),
    BlendMode2D.screen: (
      gpu.BlendFactor.one,
      gpu.BlendFactor.oneMinusSourceColor,
    ),
  }.entries)
    entry.key: _equation(entry.value.$1, entry.value.$2, entry.key),
};

gpu.ColorBlendEquation _equation(
  gpu.BlendFactor source,
  gpu.BlendFactor destination,
  BlendMode2D mode,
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

/// A record kind's motion vector pipeline layout: [layout], then slot 2 with
/// each record's axes and origin last frame, [slots] motion slots apart.
VertexLayoutDescriptor _velocityLayout(
  VertexLayoutDescriptor layout,
  int slots,
) => VertexLayoutDescriptor(
  buffers: [
    ...layout.buffers,
    VertexBufferDescriptor(
      strideInBytes: slots * QuadRecordList.motionFloats * 4,
      stepMode: gpu.VertexStepMode.instance,
      attributes: const [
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

final VertexLayoutDescriptor _shapeVelocityLayout = _velocityLayout(
  kCanvasShapeLayout,
  2,
);
final VertexLayoutDescriptor _glyphVelocityLayout = _velocityLayout(
  kCanvasGlyphLayout,
  2,
);

/// A record kind's layout for a material that reads per-item values:
/// [layout], then a last slot with each record's values, [slots] slots
/// apart.
VertexLayoutDescriptor _itemLayout(VertexLayoutDescriptor layout, int slots) =>
    VertexLayoutDescriptor(
      buffers: [
        ...layout.buffers,
        VertexBufferDescriptor(
          strideInBytes: slots * kCanvasItemFloats * 4,
          stepMode: gpu.VertexStepMode.instance,
          attributes: const [
            VertexAttributeDescriptor(
              name: 'i_item0',
              format: gpu.VertexFormat.float32x4,
            ),
            VertexAttributeDescriptor(
              name: 'i_item1',
              format: gpu.VertexFormat.float32x4,
              offsetInBytes: 16,
            ),
          ],
        ),
      ],
    );

// The item layout of each layout above, made when first drawn with.
final Map<VertexLayoutDescriptor, VertexLayoutDescriptor> _itemLayouts =
    Map.identity();

VertexLayoutDescriptor _withItems(VertexLayoutDescriptor layout, int slots) =>
    _itemLayouts[layout] ??= _itemLayout(layout, slots);

/// What [CanvasEncoder.encode] writes.
enum _CanvasOutput { color, depth, shadow, velocity }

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
  static final ShaderVariantSet _quadColorVariants = ShaderVariantSet(
    canvasShaderFeatures,
    canvasQuadColorVariants(),
  );
  static gpu.Shader get _depthFragmentShader =>
      _library['CanvasQuadDepthFragment']!;
  static gpu.Shader get _shadowFragmentShader =>
      _library['CanvasQuadShadowFragment']!;
  static gpu.Shader get _velocityVertexShader =>
      _library['CanvasQuadVelocityVertex']!;
  static gpu.Shader get _velocityFragmentShader =>
      _library['CanvasQuadVelocityFragment']!;
  // The vertex stage for a run of [kind] drawn with a material, which reads
  // more of the record. Atlas text is quads.
  static gpu.Shader _materialVertexShader(
    CanvasRecordKind kind, {
    bool velocity = false,
    bool items = false,
  }) {
    final name = switch (kind) {
      CanvasRecordKind.quad || CanvasRecordKind.textAtlas => 'Quad',
      CanvasRecordKind.shape => 'Shape',
      CanvasRecordKind.glyph || CanvasRecordKind.colorGlyph => 'Glyph',
    };
    return _library['Canvas${name}Material${items ? 'Item' : ''}'
        '${velocity ? 'Velocity' : ''}Vertex']!;
  }

  // The material [run] draws [output] with, null when it has none or its
  // `.fmat` was not built for that, which draws as a run with none does.
  static Material2D? _runMaterial(CanvasRun run, CanvasMaterialOutput output) {
    final material = run.material;
    if (material?.shaderFor(output, _materialKind(run.kind)) == null) {
      return null;
    }
    return material;
  }

  // The entries of a material that draw records of [kind].
  static CanvasMaterialKind _materialKind(CanvasRecordKind kind) =>
      switch (kind) {
        CanvasRecordKind.quad => CanvasMaterialKind.quad,
        CanvasRecordKind.shape => CanvasMaterialKind.shape,
        CanvasRecordKind.glyph => CanvasMaterialKind.glyph,
        CanvasRecordKind.textAtlas => CanvasMaterialKind.textAtlas,
        CanvasRecordKind.colorGlyph => CanvasMaterialKind.colorGlyph,
      };

  static final ByteData _zeroKeepAlive = ByteData(16);
  final Float32List _materialInfoScratch = Float32List(4);

  // Binds what [material]'s [fragment] reads beyond a plain quad's: its
  // parameters and samplers, the block its keep-alive reads, and the time.
  void _bindMaterial(
    gpu.RenderPass pass,
    Material2D material,
    gpu.Shader fragment,
    TransientWriter uniforms,
  ) {
    material.parameters.bind(pass, fragment, uniforms);
    pass.bindUniform(
      fragment.cachedUniformSlot('FragmentKeepAlive'),
      uniforms.emplace(_zeroKeepAlive),
    );
    // The clock surface materials read.
    _materialInfoScratch[0] = materialTime;
    pass.bindUniform(
      fragment.cachedUniformSlot('CanvasMaterialInfo'),
      uniforms.emplace(scratchBytesOf(_materialInfoScratch)),
    );
  }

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
  static gpu.Shader get _shapeVelocityVertexShader =>
      _library['CanvasShapeVelocityVertex']!;
  static gpu.Shader get _glyphVelocityVertexShader =>
      _library['CanvasGlyphVelocityVertex']!;

  // A cut out kind's depth prepass, shadow or motion vector fragment shader.
  static gpu.Shader _outputFragment(
    CanvasRecordKind kind,
    _CanvasOutput output,
  ) {
    final name = switch (kind) {
      CanvasRecordKind.quad => 'Quad',
      CanvasRecordKind.shape => 'Shape',
      CanvasRecordKind.glyph => 'Glyph',
      CanvasRecordKind.colorGlyph => 'ColorGlyph',
      CanvasRecordKind.textAtlas => 'TextAtlas',
    };
    final suffix = switch (output) {
      _CanvasOutput.depth => 'Depth',
      _CanvasOutput.shadow => 'Shadow',
      _CanvasOutput.velocity => 'Velocity',
      _CanvasOutput.color => throw ArgumentError.value(output),
    };
    return _library['Canvas$name${suffix}Fragment']!;
  }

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

  /// Uploads glyphs, path rasters and gradient ramps added since the last
  /// call. Call before opening the render pass that encodes records drawing
  /// them, since an upload can submit work of its own. [newFrame] false
  /// uploads without counting a frame of use, for work within a frame.
  /// The time canvas materials read, in seconds wrapped to keep float
  /// precision. A scene sets it from its own clock before it draws.
  static double materialTime = 0;

  static void prepare({bool newFrame = true}) {
    GradientRamps.instance.flush(newFrame: newFrame);
    PathAtlas.instance.flush(newFrame: newFrame);
    CoverageAtlas.instance.flush(newFrame: newFrame);
    GlyphAtlas.instance.flush(newFrame: newFrame);
    CurveGlyphCache.instance.flush(newFrame: newFrame);
    BitmapGlyphCache.instance.flush(newFrame: newFrame);
  }

  final Float32List _viewScratch = Float32List(24);
  final Float32List _cutoutScratch = Float32List(4);
  final Float32List _textScratch = Float32List(4);
  final Float32List _shapeScratch = Float32List(28);

  /// Draws [records] into [pass], whose color target is [targetWidth] by
  /// [targetHeight] pixels, mapping layer space to clip space through
  /// [viewTransform].
  ///
  /// [world] draws a layer placed in the 3D world as it describes: each
  /// sample takes its projected depth.
  /// [pixelSnap] snaps the corners of axis-aligned quads to the pixel grid of
  /// a target [pixelGrid] large (by default the target's own). A target that
  /// is a viewport within the attachment has its corner at [viewportX] and
  /// [viewportY], which offsets the runs' scissors.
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
    Size2D? pixelGrid,
    int viewportX = 0,
    int viewportY = 0,
  }) {
    if (records.isEmpty) return;
    final inWorld = world != null;
    final cutout = world?.alphaCutoff;
    final shadow = world?.shadow ?? false;
    final linearDepth = (world?.linearDepth ?? false) || shadow;
    assert(!linearDepth || cutout != null, 'Only a cutout layer has depth.');
    final output = shadow
        ? _CanvasOutput.shadow
        : linearDepth
        ? _CanvasOutput.depth
        : _CanvasOutput.color;
    // What a material's records draw here, when a run has one.
    final materialOutput = shadow
        ? CanvasMaterialOutput.shadow
        : linearDepth
        ? CanvasMaterialOutput.depth
        : (world?.sceneReferred ?? false)
        ? (cutout != null
              ? CanvasMaterialOutput.sceneCutout
              : CanvasMaterialOutput.scene)
        : (cutout != null
              ? CanvasMaterialOutput.cutout
              : CanvasMaterialOutput.color);
    final quadFragment = shadow
        ? _shadowFragmentShader
        : linearDepth
        ? _depthFragmentShader
        : _library[_quadColorVariants
              .resolveLanes(
                ((world?.sceneReferred ?? false)
                        ? CanvasShaderFeature.sceneReferred.bit
                        : 0) |
                    (cutout != null ? CanvasShaderFeature.cutout.bit : 0),
                0,
              )
              .name]!;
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
    Material2D? boundMaterial;
    var boundItems = false;
    late gpu.Shader fragment;
    gpu.Texture? boundTexture;
    CanvasFilter? boundFilter;
    gpu.ColorBlendEquation? boundEquation;
    var boundScissor = false;
    var boundDepth = false;
    // Stencil clips, outside world layers: each run tests its clip level,
    // and clip runs raise or lower it where they cover in place of drawing.
    final clips = !inWorld && records.needsStencil;
    int? boundClipWrite;
    int? boundClipLevel;
    for (var i = 0; i < records.runCount; i++) {
      final run = records.run(i);
      if (run.count == 0) continue;
      if (run.kind != boundKind || !identical(run.material, boundMaterial)) {
        // Bindings outlive draws, and one pipeline must not receive another's
        // (binding a slot a shader lacks crashes Metal).
        if (boundKind != null) pass.clearBindings();
        final material = _runMaterial(run, materialOutput);
        fragment = _bindKind(
          pass,
          run.kind,
          viewTransform,
          targetWidth,
          targetHeight,
          uniforms,
          records,
          quadFragment: quadFragment,
          material: material,
          materialOutput: materialOutput,
          output: output,
          world: world,
          pixelSnap: pixelSnap,
          pixelGrid: pixelGrid,
        );
        if (material != null) {
          _bindMaterial(pass, material, fragment, uniforms);
        }
        boundKind = run.kind;
        boundMaterial = run.material;
        boundItems = material?.readsInstanceAttributes ?? false;
        boundTexture = null;
        boundFilter = null;
      }
      if (!identical(_runTexture(run), boundTexture) ||
          (run.kind == CanvasRecordKind.quad && run.filter != boundFilter)) {
        boundTexture = _bindRunTexture(pass, run, fragment);
        boundFilter = run.filter;
      }
      final blending = run.blending;
      // Unsupported modes never reach a list; DrawList2D rejects them.
      final equation = keepColor || run.clipWrite != 0
          ? _keepDestination
          : blending != null
          ? blendEquationFor(blending)
          : canvasBlendEquation(run.blendMode)!;
      if (!identical(equation, boundEquation)) {
        pass.setColorBlendEquation(equation);
        boundEquation = equation;
      }
      if (clips && run.clipWrite != boundClipWrite) {
        pass.setStencilConfig(switch (run.clipWrite) {
          0 => _testClip,
          > 0 => _raiseClip,
          _ => _lowerClip,
        });
        boundClipWrite = run.clipWrite;
      }
      if (clips && run.clipLevel != boundClipLevel) {
        pass.setStencilReference(run.clipLevel);
        boundClipLevel = run.clipLevel;
      }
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
      if (run.hasScissor) {
        pass.setScissor(
          _scissorFor(
            run,
            viewTransform,
            targetWidth,
            targetHeight,
            viewportX,
            viewportY,
          ),
        );
        boundScissor = true;
      } else if (boundScissor) {
        pass.setScissor(
          gpu.Scissor(
            x: viewportX,
            y: viewportY,
            width: targetWidth,
            height: targetHeight,
          ),
        );
        boundScissor = false;
      }
      if (inWorld && run.preventOverdraw && cutout == null && !keepColor) {
        _drawMarked(pass, records, all, run, equation, items: boundItems);
        boundEquation = null;
        continue;
      }
      _bindRecords(pass, records, all, run, 0, run.count, items: boundItems);
      drawCompat(pass, 6, instanceCount: run.count);
    }
    if (clips) pass.setStencilConfig(_noStencil);
  }

  // The most draws marked apart before the marks are cleared, as an eight bit
  // stencil holds.
  static const int _maxMarks = 255;

  // Draws an overdraw-prevented [run] of a blended world layer, where the
  // depth is the scene's. Each draw marks the stencil with a number of its own
  // and skips the samples already holding it, so it blends once over itself
  // and over the draws before it. A last draw that keeps the color clears the
  // marks, leaving the stencil zero as the scene expects.
  static void _drawMarked(
    gpu.RenderPass pass,
    QuadRecordList records,
    gpu.BufferView all,
    CanvasRun run,
    gpu.ColorBlendEquation equation, {
    required bool items,
  }) {
    var next = 0;
    while (next < run.count) {
      final first = next;
      pass
        ..setStencilConfig(_mark)
        ..setColorBlendEquation(equation);
      for (var mark = 1; mark <= _maxMarks && next < run.count; mark++) {
        final end = records.drawEnd(run, next);
        pass.setStencilReference(mark);
        _bindRecords(pass, records, all, run, next, end, items: items);
        drawCompat(pass, 6, instanceCount: end - next);
        next = end;
      }
      pass
        ..setStencilReference(0)
        ..setStencilConfig(_clearMarks)
        ..setColorBlendEquation(_keepDestination);
      _bindRecords(pass, records, all, run, first, next, items: items);
      drawCompat(pass, 6, instanceCount: next - first);
    }
    pass.setStencilConfig(_noStencil);
  }

  // Binds the records of [run] from [first] to [end], with their per-item
  // values when [items].
  static void _bindRecords(
    gpu.RenderPass pass,
    QuadRecordList records,
    gpu.BufferView all,
    CanvasRun run,
    int first,
    int end, {
    required bool items,
  }) {
    final slots = _slotsOf(run.kind);
    final start = run.start + first * slots, count = (end - first) * slots;
    pass.bindVertexBuffer(
      gpu.BufferView(
        all.buffer,
        offsetInBytes: all.offsetInBytes + start * kQuadRecordBytes,
        lengthInBytes: count * kQuadRecordBytes,
      ),
      slot: 1,
    );
    if (items) _bindItems(pass, records, start, count, slot: 2);
  }

  static final gpu.StencilConfig _testClip = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.equal,
  );
  static final gpu.StencilConfig _raiseClip = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.equal,
    depthStencilPassOperation: gpu.StencilOperation.incrementClamp,
  );
  static final gpu.StencilConfig _lowerClip = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.equal,
    depthStencilPassOperation: gpu.StencilOperation.decrementClamp,
  );
  static final gpu.StencilConfig _mark = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.notEqual,
    depthStencilPassOperation: gpu.StencilOperation.setToReferenceValue,
  );
  static final gpu.StencilConfig _clearMarks = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.notEqual,
    depthStencilPassOperation: gpu.StencilOperation.zero,
  );
  static final gpu.StencilConfig _noStencil = gpu.StencilConfig();

  // The texture [run] samples.
  static gpu.Texture _runTexture(CanvasRun run) => switch (run.kind) {
    CanvasRecordKind.textAtlas => run.texture!,
    CanvasRecordKind.glyph ||
    CanvasRecordKind.colorGlyph => run.dataPage!.texture,
    CanvasRecordKind.shape =>
      GradientRamps.instance.texture ?? Material.getWhitePlaceholderTexture(),
    CanvasRecordKind.quad =>
      run.texture ?? Material.getWhitePlaceholderTexture(),
  };

  // Binds the texture [run] samples to [fragment] and returns it.
  static gpu.Texture _bindRunTexture(
    gpu.RenderPass pass,
    CanvasRun run,
    gpu.Shader fragment,
  ) {
    final texture = _runTexture(run);
    final (slot, sampler) = switch (run.kind) {
      CanvasRecordKind.textAtlas => ('glyph_coverage', _nearest),
      // Glyph data is read with texelFetch, and float textures filtered
      // linearly are incomplete on WebGL2 without an extension.
      CanvasRecordKind.glyph ||
      CanvasRecordKind.colorGlyph => ('glyph_data', _nearest),
      CanvasRecordKind.shape => ('gradient_ramp', _linear),
      CanvasRecordKind.quad => (
        'sprite_texture',
        switch (run.filter) {
          CanvasFilter.nearest => _nearest,
          CanvasFilter.linear => _linear,
          CanvasFilter.mipmapped => _mipmapped,
        },
      ),
    };
    pass.bindTexture(
      fragment.cachedUniformSlot(slot),
      texture,
      sampler: sampler,
    );
    return texture;
  }

  // Binds the pipeline, unit quad and view uniform for records of [kind],
  // quads through [quadFragment] when drawing color, and returns the
  // fragment shader bound. With [material], its entry for [materialOutput]
  // draws the records instead.
  gpu.Shader _bindKind(
    gpu.RenderPass pass,
    CanvasRecordKind kind,
    vm.Matrix4 viewTransform,
    int targetWidth,
    int targetHeight,
    TransientWriter uniforms,
    QuadRecordList records, {
    required gpu.Shader quadFragment,
    required Material2D? material,
    required CanvasMaterialOutput materialOutput,
    required _CanvasOutput output,
    required CanvasWorldDraw? world,
    required bool pixelSnap,
    required Size2D? pixelGrid,
  }) {
    var (vertexShader, fragmentShader, layout, block) = switch (kind) {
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
    if (output != _CanvasOutput.color && kind != CanvasRecordKind.quad) {
      fragmentShader = _outputFragment(kind, output);
    }
    if (material != null) {
      final items = material.readsInstanceAttributes;
      vertexShader = _materialVertexShader(kind, items: items);
      fragmentShader = material.shaderFor(materialOutput, _materialKind(kind))!;
      if (items) layout = _withItems(layout, _slotsOf(kind));
    }
    pass.bindPipeline(
      resolvePipeline(vertexShader, fragmentShader, vertexLayout: layout),
    );
    activeRenderCounters.pipelineBinds++;
    _bindViewUniforms(
      pass,
      kind,
      vertexShader,
      fragmentShader,
      block,
      viewTransform,
      targetWidth,
      targetHeight,
      uniforms,
      records,
      output: output,
      world: world,
      pixelSnap: pixelSnap,
      pixelGrid: pixelGrid,
    );
    return fragmentShader;
  }

  // Binds the unit quad and the uniforms records of [kind] read.
  void _bindViewUniforms(
    gpu.RenderPass pass,
    CanvasRecordKind kind,
    gpu.Shader vertexShader,
    gpu.Shader fragmentShader,
    String block,
    vm.Matrix4 viewTransform,
    int targetWidth,
    int targetHeight,
    TransientWriter uniforms,
    QuadRecordList records, {
    required _CanvasOutput output,
    required CanvasWorldDraw? world,
    required bool pixelSnap,
    required Size2D? pixelGrid,
  }) {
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
        ..[23] = 0
        ..setAll(24, (world?.depthRow ?? _noDepthRow).storage);
      pass.bindUniform(
        vertexShader.cachedUniformSlot(block),
        uniforms.emplace(scratchBytesOf(_shapeScratch)),
      );
    }
    // Cut out quads read the cutoff from it, and every kind's depth
    // prepass, shadow and motion outputs.
    if (world?.alphaCutoff != null &&
        (kind == CanvasRecordKind.quad || output != _CanvasOutput.color)) {
      pass.bindUniform(
        fragmentShader.cachedUniformSlot('CutoutInfo'),
        uniforms.emplace(scratchBytesOf(_cutoutScratch)),
      );
    }
  }

  final Float32List _motionScratch = Float32List(36);
  final Float32List _jitterScratch = Float32List(4);

  // Stands in for a world draw when binding motion vector uniforms.
  final CanvasWorldDraw _velocityWorld = CanvasWorldDraw();

  /// Draws motion vectors for the records of a cut out world layer into a
  /// VelocityPass [pass], placing each as the depth prepass did through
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
    Size2D? pixelGrid,
  }) {
    if (records.isEmpty) return;
    pass.clearBindings();
    pass.setCullMode(gpu.CullMode.none);
    pass.setColorBlendEnable(false);
    _velocityWorld.alphaCutoff = alphaCutoff;
    _cutoutScratch
      ..[0] = alphaCutoff
      ..[1] = 0
      ..[2] = 0
      ..[3] = 0;
    _motionScratch
      ..setAll(0, previousTransform.storage)
      ..setAll(16, stillTransform.storage)
      ..[32] = records.motionStationary ? 1 : 0;
    _jitterScratch
      ..[2] = previousJitter.x
      ..[3] = previousJitter.y;
    final all = _upload(records);
    // A stationary layer's shader reads no motion, so the records stand in.
    final stationary = records.motionStationary;
    final motion = stationary
        ? all
        : instanceTransients.emplaceTyped(
            Float32List.sublistView(
              records.motion,
              0,
              records.slotCount * QuadRecordList.motionFloats,
            ),
          );
    final motionSlotBytes = stationary
        ? kQuadRecordBytes
        : QuadRecordList.motionFloats * 4;
    CanvasRecordKind? boundKind;
    Material2D? boundMaterial;
    var boundItems = false;
    late gpu.Shader fragment;
    gpu.Texture? boundTexture;
    CanvasFilter? boundFilter;
    for (var i = 0; i < records.runCount; i++) {
      final run = records.run(i);
      if (run.count == 0) continue;
      if (run.kind != boundKind || !identical(run.material, boundMaterial)) {
        if (boundKind != null) pass.clearBindings();
        final material = _runMaterial(run, CanvasMaterialOutput.velocity);
        var (vertex, layout, block) = switch (run.kind) {
          CanvasRecordKind.quad || CanvasRecordKind.textAtlas => (
            _velocityVertexShader,
            kCanvasQuadVelocityLayout,
            'CanvasInfo',
          ),
          CanvasRecordKind.shape => (
            _shapeVelocityVertexShader,
            _shapeVelocityLayout,
            'ShapeInfo',
          ),
          CanvasRecordKind.glyph || CanvasRecordKind.colorGlyph => (
            _glyphVelocityVertexShader,
            _glyphVelocityLayout,
            'GlyphInfo',
          ),
        };
        fragment = run.kind == CanvasRecordKind.quad
            ? _velocityFragmentShader
            : _outputFragment(run.kind, _CanvasOutput.velocity);
        if (material != null) {
          boundItems = material.readsInstanceAttributes;
          vertex = _materialVertexShader(
            run.kind,
            velocity: true,
            items: boundItems,
          );
          fragment = material.shaderFor(
            CanvasMaterialOutput.velocity,
            _materialKind(run.kind),
          )!;
          if (boundItems) layout = _withItems(layout, _slotsOf(run.kind));
        } else {
          boundItems = false;
        }
        pass.bindPipeline(
          resolvePipeline(vertex, fragment, vertexLayout: layout),
        );
        activeRenderCounters.pipelineBinds++;
        _bindViewUniforms(
          pass,
          run.kind,
          vertex,
          fragment,
          block,
          viewTransform,
          targetWidth,
          targetHeight,
          uniforms,
          records,
          output: _CanvasOutput.velocity,
          world: _velocityWorld,
          pixelSnap: pixelSnap,
          pixelGrid: pixelGrid,
        );
        pass.bindUniform(
          vertex.cachedUniformSlot('CanvasMotionInfo'),
          uniforms.emplace(scratchBytesOf(_motionScratch)),
        );
        pass.bindUniform(
          fragment.cachedUniformSlot('MotionJitter'),
          uniforms.emplace(scratchBytesOf(_jitterScratch)),
        );
        if (material != null) {
          _bindMaterial(pass, material, fragment, uniforms);
        }
        boundKind = run.kind;
        boundMaterial = run.material;
        boundTexture = null;
        boundFilter = null;
      }
      if (!identical(_runTexture(run), boundTexture) ||
          (run.kind == CanvasRecordKind.quad && run.filter != boundFilter)) {
        boundTexture = _bindRunTexture(pass, run, fragment);
        boundFilter = run.filter;
      }
      final slots =
          run.kind == CanvasRecordKind.quad ||
              run.kind == CanvasRecordKind.textAtlas
          ? 1
          : 2;
      pass.bindVertexBuffer(
        gpu.BufferView(
          all.buffer,
          offsetInBytes: all.offsetInBytes + run.start * kQuadRecordBytes,
          lengthInBytes: run.count * slots * kQuadRecordBytes,
        ),
        slot: 1,
      );
      pass.bindVertexBuffer(
        gpu.BufferView(
          motion.buffer,
          offsetInBytes: motion.offsetInBytes + run.start * motionSlotBytes,
          lengthInBytes: run.count * slots * motionSlotBytes,
        ),
        slot: 2,
      );
      if (boundItems) {
        _bindItems(
          pass,
          records,
          run.start,
          run.count * _slotsOf(run.kind),
          slot: 3,
        );
      }
      drawCompat(pass, 6, instanceCount: run.count);
    }
  }

  // The record slots one record of [kind] takes.
  static int _slotsOf(CanvasRecordKind kind) =>
      kind == CanvasRecordKind.quad || kind == CanvasRecordKind.textAtlas
      ? 1
      : 2;

  // Binds the per-item values of [count] record slots from [start] at [slot],
  // for a material that reads them.
  static void _bindItems(
    gpu.RenderPass pass,
    QuadRecordList records,
    int start,
    int count, {
    required int slot,
  }) {
    final items = _uploadItems(records);
    const slotBytes = kCanvasItemFloats * 4;
    pass.bindVertexBuffer(
      gpu.BufferView(
        items.buffer,
        offsetInBytes: items.offsetInBytes + start * slotBytes,
        lengthInBytes: count * slotBytes,
      ),
      slot: slot,
    );
  }

  static final Expando<_RecordUpload> _itemUploads = Expando('canvas items');

  // [records]' per-item values on the GPU, this frame's upload when it
  // already made one.
  static gpu.BufferView _uploadItems(QuadRecordList records) {
    assert(records.hasItems);
    final frame = records.builtFrame;
    final upload = _itemUploads[records];
    if (upload != null &&
        upload.version == records.version &&
        frame != 0 &&
        upload.frame == frame) {
      return upload.view;
    }
    final view = instanceTransients.emplaceTyped(
      Float32List.sublistView(
        records.items,
        0,
        records.slotCount * kCanvasItemFloats,
      ),
    );
    _itemUploads[records] = _RecordUpload(records.version, frame, view);
    return view;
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
    BlendMode2D.dst,
  );

  // The run's layer-space scissor mapped to target pixels. Clip space is
  // y-up and targets are stored top-down, so clip y = 1 is row 0.
  static gpu.Scissor _scissorFor(
    CanvasRun run,
    vm.Matrix4 view,
    int width,
    int height,
    int x,
    int y,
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
      x: x + left,
      y: y + top,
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
