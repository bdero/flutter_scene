import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_3d/src/canvas/canvas_shaders.dart'
    show
        canvasShaderLibraryPending,
        canvasShadersReady,
        loadedCanvasShaderLibrary;
import 'package:scene_3d/src/fmat/fmat_ast.dart' show DepthSurfaceKind;
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/render/custom_render_pass.dart' show RenderInput;
import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/scene_encoder.dart'
    show currentSceneEncoderViewport;
import 'package:scene_3d/src/text/color_glyph_cache.dart';
import 'package:scene_3d/src/text/curve_glyph_cache.dart';

/// Floats in one glyph record: axes, origin, color, extents and glyph, a
/// vec4 each, as `flutter_scene_text.vert` reads them.
const int kTextGlyphFloats = 20;

/// A layout's glyphs as records for the scene's text vertex stage, on the
/// local XY plane with y up, grouped by the glyph data page each reads.
@internal
final class TextGlyphs {
  TextGlyphs._(this.pages, this.colorPages, this.bounds, this.uvBox);

  /// Packs [layout]'s glyphs at [scale] local units per layout unit, the
  /// point ([anchorX], [anchorY]) of the layout's box (fractions of its
  /// width and height from the top left) at the local origin.
  ///
  /// Encodes each glyph into [CurveGlyphCache] on first use. Glyphs with no
  /// curves (spaces) take no record. Color glyphs (COLR) go to
  /// [colorPages] as paint programs from [ColorGlyphCache]. Underlines,
  /// strikethroughs and overlines are solid boxes from the font's metrics,
  /// drawn from the first page.
  // TODO(text-scene-bitmap-glyphs): draw sbix and CBDT glyphs from the
  // bitmap atlas, as the canvas does; here they take their outline when they
  // have one.
  factory TextGlyphs.pack(
    TextLayout layout, {
    required double scale,
    double anchorX = 0.5,
    double anchorY = 0.5,
  }) {
    final boxWidth = layout.maxWidth.isFinite ? layout.maxWidth : layout.width;
    final boxHeight = layout.height;
    final ax = anchorX * boxWidth, ay = anchorY * boxHeight;
    final lists = <GlyphDataPage, List<double>>{};
    final colorLists = <GlyphDataPage, List<double>>{};
    final decorations = <double>[];
    var minX = double.infinity, minY = double.infinity;
    var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final run in layout.runs) {
      final face = run.face;
      final units = run.scale * scale;
      final argb = run.style.color;
      final r = _linear((argb >> 16) & 0xff), g = _linear((argb >> 8) & 0xff);
      final b = _linear(argb & 0xff), a = ((argb >> 24) & 0xff) / 255;
      // A line [top] font units above the baseline, [thickness] thick, as a
      // box in layout units from its bottom left.
      void line(double top, double thickness) {
        final w = run.right - run.left;
        final t = thickness * run.scale;
        if (w <= 0 || t <= 0) return;
        final ox = (run.left - ax) * scale;
        final oy = (ay - (run.baseline - top * run.scale) - t) * scale;
        decorations.addAll([
          scale, 0, 0, scale, // axes
          ox, oy, 0, 0, // origin
          r, g, b, a, // color
          0, 0, w, t, // extents
          -1, 0, w, t, // a solid box of this size
        ]);
        minX = math.min(minX, ox);
        maxX = math.max(maxX, ox + w * scale);
        minY = math.min(minY, oy);
        maxY = math.max(maxY, oy + t * scale);
      }

      final style = run.style;
      final metrics = face.metrics;
      if (style.underline) {
        line(metrics.underlinePosition, metrics.underlineThickness);
      }
      if (style.strikethrough) {
        line(metrics.strikeoutPosition, metrics.strikeoutThickness);
      }
      if (style.overline) {
        line(
          metrics.ascender + metrics.underlineThickness,
          metrics.underlineThickness,
        );
      }
      final colorFace = face.hasColorGlyphs;
      for (var i = 0; i < run.length; i++) {
        final id = run.glyphs[i];
        final ox = (run.positions[i * 2] - ax) * scale;
        final oy = (ay - run.positions[i * 2 + 1]) * scale;
        if (colorFace && face.isColorGlyph(id)) {
          final color = ColorGlyphCache.instance.glyph(face, id);
          if (color != null) {
            if (color.isEmpty) continue;
            // The run's color is the foreground its layers may take, in the
            // palette's encoding; the tint is white.
            colorLists.putIfAbsent(color.page!, () => []).addAll([
              units, 0, 0, units, // axes
              ox, oy, 0, 0, // origin
              1, 1, 1, 1, // tint
              color.xMin, color.yMin, color.xMax, color.yMax, // extents
              color.location.toDouble(), face.unitsPerEm.toDouble(),
              (argb & 0xffffff).toDouble(), a,
            ]);
            minX = math.min(minX, ox + color.xMin * units);
            maxX = math.max(maxX, ox + color.xMax * units);
            minY = math.min(minY, oy + color.yMin * units);
            maxY = math.max(maxY, oy + color.yMax * units);
            continue;
          }
        }
        final glyph = CurveGlyphCache.instance.glyph(face, id);
        if (glyph == null) continue;
        lists.putIfAbsent(glyph.page, () => []).addAll([
          units, 0, 0, units, // axes
          ox, oy, 0, 0, // origin
          r, g, b, a, // color
          glyph.xMin, glyph.yMin, glyph.xMax, glyph.yMax, // extents
          glyph.location.toDouble(), face.unitsPerEm.toDouble(), 0, 0,
        ]);
        minX = math.min(minX, ox + glyph.xMin * units);
        maxX = math.max(maxX, ox + glyph.xMax * units);
        minY = math.min(minY, oy + glyph.yMin * units);
        maxY = math.max(maxY, oy + glyph.yMax * units);
      }
    }
    if (decorations.isNotEmpty) {
      // Boxes read no glyph data, but every draw binds a page.
      // TODO(text-scene-decorations): give decorations under text with no
      // inked glyph a page when the cache holds none yet; they skip now.
      final page = lists.isNotEmpty
          ? lists.keys.first
          : (colorLists.keys.firstOrNull ??
                CurveGlyphCache.instance.pages.firstOrNull);
      if (page != null) {
        (lists[page] ??= []).addAll(decorations);
      }
    }
    return TextGlyphs._(
      {
        for (final MapEntry(:key, :value) in lists.entries)
          key: Float32List.fromList(value),
      },
      {
        for (final MapEntry(:key, :value) in colorLists.entries)
          key: Float32List.fromList(value),
      },
      minX > maxX
          ? null
          : vm.Aabb3.minMax(
              vm.Vector3(minX, minY, 0),
              vm.Vector3(maxX, maxY, 0),
            ),
      Float32List.fromList([
        -ax * scale,
        ay * scale,
        boxWidth > 0 ? 1 / (boxWidth * scale) : 0,
        boxHeight > 0 ? 1 / (boxHeight * scale) : 0,
      ]),
    );
  }

  /// The records drawn from each page, [kTextGlyphFloats] floats a glyph.
  final Map<GlyphDataPage, Float32List> pages;

  /// The color glyph records drawn from each page, laid out as [pages]' but
  /// with a white tint, the paint program's first texel in place of the
  /// glyph's, and the foreground's 24-bit RGB and alpha after units per em.
  final Map<GlyphDataPage, Float32List> colorPages;

  /// The local bounds of every glyph's curve extents, or null when no glyph
  /// draws.
  final vm.Aabb3? bounds;

  /// The layout box's top left on the local plane and one over its width
  /// and height, which map it to texture coordinates 0 to 1.
  final Float32List uvBox;

  static double _linear(int channel) {
    final c = channel / 255;
    return c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }
}

/// An outline drawn around a text's glyphs, beneath them, crisp at any
/// scale.
@immutable
final class TextOutline {
  const TextOutline({required this.width, this.color = 0xff000000});

  /// How far it reaches outside the glyphs, in layout units.
  final double width;

  /// Its color, ARGB in sRGB like `TextRunStyle.color`.
  final int color;
}

/// A soft shadow beneath a text's glyphs; with no offset and a bright
/// color, a glow.
@immutable
final class TextShadow {
  const TextShadow({
    this.dx = 0,
    this.dy = 0,
    this.blur = 0,
    this.spread = 0,
    this.color = 0x80000000,
  });

  /// Its offset from the glyphs in layout units, x right and y down.
  final double dx, dy;

  /// How far its edge fades either side, in layout units.
  final double blur;

  /// How far it grows past the glyphs before fading, in layout units.
  final double spread;

  /// Its color, ARGB in sRGB like `TextRunStyle.color`.
  final int color;
}

/// The `TextEffectInfo` block `TextEffectFragment` reads for [outline] and
/// [shadow] at [scale] local units per layout unit, and how far the effects
/// reach past the glyphs in local units. Colors are linear, or display
/// values for a [displayReferred] text.
@internal
({Float32List info, double reach}) packTextEffects(
  TextOutline? outline,
  TextShadow? shadow,
  double scale, {
  bool displayReferred = false,
}) {
  final info = Float32List(16);
  double channel(int value) =>
      displayReferred ? value / 255 : TextGlyphs._linear(value);
  void color(int at, int argb) {
    final a = ((argb >> 24) & 0xff) / 255;
    info[at] = channel((argb >> 16) & 0xff) * a;
    info[at + 1] = channel((argb >> 8) & 0xff) * a;
    info[at + 2] = channel(argb & 0xff) * a;
    info[at + 3] = a;
  }

  var reach = 0.0;
  if (outline != null && outline.width > 0) {
    color(0, outline.color);
    info[8] = outline.width * scale;
    reach = outline.width;
  }
  if (shadow != null) {
    color(4, shadow.color);
    info[9] = shadow.spread * scale;
    info[10] = shadow.blur * scale;
    // Layout y runs down and the local plane's up.
    info[12] = shadow.dx * scale;
    info[13] = -shadow.dy * scale;
    final offset = math.sqrt(shadow.dx * shadow.dx + shadow.dy * shadow.dy);
    reach = math.max(reach, offset + shadow.spread + shadow.blur);
  }
  info[11] = reach > 0 ? 1 : 0;
  return (info: info, reach: reach * scale);
}

/// Glyph quads for one glyph data page, expanded by `TextVertex` from
/// per-glyph records on the owning node's local XY plane.
///
/// Its own vertex stage writes the standard varyings plus the glyph
/// varyings, so it draws under a material's text variant (see
/// [TextGlyphMaterial]).
@internal
class TextGlyphGeometry extends Geometry {
  TextGlyphGeometry(
    this.records,
    this.uvBox,
    vm.Aabb3? bounds, {
    this.effectReach = 0,
  }) {
    setVertexShaderName('TextVertex');
    final quad = _sharedQuad();
    setVertices(quad.vertices, 4);
    setIndices(quad.indices, gpu.IndexType.int16);
    if (bounds != null) {
      final center = (bounds.min + bounds.max)..scale(0.5);
      setLocalBounds(
        bounds,
        vm.Sphere.centerRadius(center, (bounds.max - center).length),
      );
    }
  }

  /// The glyph records, [kTextGlyphFloats] floats each.
  final Float32List records;

  /// How far the text's effects reach past its glyphs, in local units;
  /// each quad grows by it.
  final double effectReach;

  /// See [TextGlyphs.uvBox].
  final Float32List uvBox;

  int get glyphCount => records.length ~/ kTextGlyphFloats;

  @override
  VertexLayoutDescriptor? get defaultVertexLayout => _kTextLayout;

  @override
  bool get bindsModelTransformInstance => false;

  @override
  bool get castsShadowFromBothFaces => true;

  @override
  String? get materialVertexVariant => null;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    // Glyph quads take no material vertex variant.
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    bindGeometryBuffers(pass);
    pass.bindVertexBuffer(instanceTransients.emplaceTyped(records), slot: 1);
    // A shadow pass draws with the screen's size here rather than its map's,
    // which is harmless: its depth cut keeps texels at least half covered,
    // and those centers lie inside the extents, so it needs no dilation.
    final viewport = currentSceneEncoderViewport;
    final info = _frameInfoScratch;
    info.setRange(0, 16, cameraTransform.storage);
    info.setRange(16, 32, modelTransform.storage);
    info[32] = cameraPosition.x;
    info[33] = cameraPosition.y;
    info[34] = cameraPosition.z;
    info[35] = 0;
    info[36] = viewport.width;
    info[37] = viewport.height;
    // Every view renders into a texture of its own, so its pixels start at
    // the origin. An eye drawn into a region of a shared target is copied
    // into place afterwards.
    info[38] = 0;
    info[39] = 0;
    info.setRange(40, 44, uvBox);
    info[44] = currentDrawDepthOffset[0];
    info[45] = currentDrawDepthOffset[1];
    info[46] = 0;
    info[47] = 0;
    info[48] = effectReach;
    pass.bindUniform(
      vertexShader.cachedUniformSlot('FrameInfo'),
      transientsBuffer.emplace(scratchBytesOf(info)),
    );
  }

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    final count = glyphCount;
    if (count == 0) return;
    drawIndexedCompat(pass, 6, instanceCount: count);
  }

  // The unit quad every glyph expands, its front facing +z with the text.
  static ({gpu.BufferView vertices, gpu.BufferView indices})? _quad;

  static ({gpu.BufferView vertices, gpu.BufferView indices}) _sharedQuad() {
    final cached = _quad;
    if (cached != null) return cached;
    final corners = Float32List.fromList([0, 0, 1, 0, 0, 1, 1, 1]);
    final indices = Uint16List.fromList([0, 1, 2, 2, 1, 3]);
    final vertices = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(corners),
    );
    final indexBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(indices),
    );
    return _quad = (
      vertices: gpu.BufferView(
        vertices,
        offsetInBytes: 0,
        lengthInBytes: corners.lengthInBytes,
      ),
      indices: gpu.BufferView(
        indexBuffer,
        offsetInBytes: 0,
        lengthInBytes: indices.lengthInBytes,
      ),
    );
  }
}

final Float32List _frameInfoScratch = Float32List(52);

final VertexLayoutDescriptor _kTextLayout = VertexLayoutDescriptor(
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
      strideInBytes: kTextGlyphFloats * 4,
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

// Glyph quads draw from the canvas bundle, which loads on first use. While
// it loads a scene holds its frame, and the quads draw nothing until it
// arrives (or ever, in a build that left it out).
bool get _awaitsCanvas => !canvasShadersReady() && canvasShaderLibraryPending;
bool get _withoutCanvas => loadedCanvasShaderLibrary == null;

/// Draws a [surface] material over glyph quads in its text variant: the
/// same shading, multiplied by each pixel's glyph coverage, blended in the
/// translucent pass and casting glyph-shaped shadows.
///
/// The encoder writes per-draw state onto this material, which hands it to
/// [surface] before binding it with the glyph data of [page].
@internal
class TextGlyphMaterial extends Material {
  TextGlyphMaterial(this.surface, this.page) {
    name = surface.name;
  }

  /// The material shading the glyphs, which must support text
  /// ([Material.supportsTextGlyphs]).
  final Material surface;

  /// The glyph data page the quads read.
  final GlyphDataPage page;

  // A linear sampler leaves float glyph data incomplete on WebGL2.
  static final gpu.SamplerOptions _nearest = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  // Coverage is fractional at every glyph edge, so glyphs always blend.
  @override
  bool isOpaque() => false;

  @override
  bool get castsShadowWhenTranslucent => true;

  @override
  gpu.CullMode get renderCullMode => surface.renderCullMode;

  @override
  double get depthBias => surface.depthBias;

  @override
  int get depthLayer => surface.depthLayer;

  @override
  double get renderOrder => surface.renderOrder;

  @override
  set renderOrder(double value) => surface.renderOrder = value;

  @override
  MaterialBlending get blending => surface.blending;

  @override
  set blending(MaterialBlending value) => surface.blending = value;

  @override
  gpu.CompareFunction get depthCompare => surface.depthCompare;

  // What the encoder reads to prepare and bind the surface's own shading:
  // the debug view block its shaders declare, the bundle it waits on, and
  // the scene inputs it samples.
  @override
  bool get participatesInDebugViews => surface.participatesInDebugViews;

  @override
  bool get awaitsDeferredResources =>
      _awaitsCanvas || surface.awaitsDeferredResources;

  @override
  bool get drawsNothing => _withoutCanvas || surface.drawsNothing;

  @override
  bool get drawsNothingCanChange => true;

  @override
  bool get displayReferred => surface.displayReferred;

  @override
  Set<RenderInput> get sceneInputs => surface.sceneInputs;

  @override
  bool get usesPlanarReflection => surface.usesPlanarReflection;

  @override
  double? get sceneColorSampleBoundsExpansion =>
      surface.sceneColorSampleBoundsExpansion;

  @override
  double get sceneColorSampleFilterLodFraction =>
      surface.sceneColorSampleFilterLodFraction;

  @override
  gpu.Shader fragmentShaderForLighting(Lighting lighting) {
    surface.drawReceivesShadows = drawReceivesShadows;
    return _asText(lighting, () => surface.fragmentShaderForLighting(lighting));
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    surface
      ..lodFade = lodFade
      ..receivesContactShadows = receivesContactShadows
      ..lightListOffset = lightListOffset
      ..lightListCount = lightListCount
      ..lightChannelMask = lightChannelMask
      ..drawReceivesShadows = drawReceivesShadows
      ..drawWindingOrder = drawWindingOrder
      ..modelScaleX = modelScaleX
      ..modelScaleY = modelScaleY
      ..modelScaleZ = modelScaleZ;
    _asText(lighting, () {
      surface.bind(pass, transientsBuffer, lighting);
      _bindGlyphData(pass, surface.fragmentShaderForLighting(lighting));
    });
  }

  @override
  gpu.Shader? get objectMaskShader =>
      loadedCanvasShaderLibrary?['TextMaskFragment'];

  @override
  void bindObjectMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    ElementIdBytes? elementIds,
  }) => _bindGlyphData(pass, shader);

  @override
  gpu.Shader? depthSurfaceShader(DepthSurfaceKind kind) =>
      kind == DepthSurfaceKind.shadow
      ? (loadedCanvasShaderLibrary?['TextDepthFragment'])
      : null;

  @override
  void bindDepthSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required vm.Vector3 cameraPosition,
    required vm.Vector3 cameraForward,
    bool orthographic = false,
    vm.Matrix4? viewProjection,
  }) => _bindGlyphData(pass, shader);

  void _bindGlyphData(gpu.RenderPass pass, gpu.Shader shader) {
    pass.bindTexture(
      shader.cachedUniformSlot('glyph_data'),
      page.texture,
      sampler: _nearest,
    );
  }

  static T _asText<T>(Lighting lighting, T Function() body) {
    final previous = lighting.drawsTextGlyphs;
    lighting.drawsTextGlyphs = true;
    try {
      return body();
    } finally {
      lighting.drawsTextGlyphs = previous;
    }
  }
}

/// Draws color glyph (COLR) quads unlit, from their paint programs in
/// [page] (`TextColorFragment`), ordered, culled and cut like the text's
/// [surface] material, and casting shadows shaped by the paint.
@internal
class TextColorGlyphMaterial extends Material {
  TextColorGlyphMaterial(this.surface, this.page) {
    name = surface.name;
    setFragmentShaderName('TextColorFragment');
  }

  /// The text's material, whose ordering state the color glyphs share.
  final Material surface;

  /// The glyph data page the paint programs live in.
  final GlyphDataPage page;

  @override
  bool isOpaque() => false;

  @override
  bool get awaitsDeferredResources => _awaitsCanvas;

  @override
  bool get drawsNothing => _withoutCanvas || surface.drawsNothing;

  @override
  bool get drawsNothingCanChange => true;

  @override
  bool get castsShadowWhenTranslucent => true;

  @override
  gpu.CullMode get renderCullMode => surface.renderCullMode;

  @override
  double get depthBias => surface.depthBias;

  @override
  int get depthLayer => surface.depthLayer;

  @override
  double get renderOrder => surface.renderOrder;

  @override
  set renderOrder(double value) => surface.renderOrder = value;

  @override
  MaterialBlending get blending => surface.blending;

  @override
  set blending(MaterialBlending value) => surface.blending = value;

  @override
  gpu.CompareFunction get depthCompare => surface.depthCompare;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    _bindPage(pass, fragmentShaderForLighting(lighting));
  }

  @override
  gpu.Shader? get objectMaskShader =>
      loadedCanvasShaderLibrary?['TextColorMaskFragment'];

  @override
  void bindObjectMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    ElementIdBytes? elementIds,
  }) => _bindPage(pass, shader);

  @override
  gpu.Shader? depthSurfaceShader(DepthSurfaceKind kind) =>
      kind == DepthSurfaceKind.shadow
      ? (loadedCanvasShaderLibrary?['TextColorDepthFragment'])
      : null;

  @override
  void bindDepthSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required vm.Vector3 cameraPosition,
    required vm.Vector3 cameraForward,
    bool orthographic = false,
    vm.Matrix4? viewProjection,
  }) => _bindPage(pass, shader);

  void _bindPage(gpu.RenderPass pass, gpu.Shader shader) {
    pass.bindTexture(
      shader.cachedUniformSlot('glyph_data'),
      page.texture,
      sampler: TextGlyphMaterial._nearest,
    );
  }
}

/// Draws a text's outline, shadow or glow (`TextEffectFragment`) over glyph
/// quads expanded by the effects' reach, beneath the glyphs, ordered and
/// culled like the text's [surface] material.
///
/// It must draw before the glyphs it sits under: the text gives its effect
/// quads the same bounds as its glyph quads and creates them first, so the
/// translucent sort's tree-order tie-break keeps them below.
// TODO(text-effect-shadows): cast shadows shaped by the effects.
@internal
class TextEffectMaterial extends Material {
  TextEffectMaterial(
    this.surface,
    this.page, {
    required this.linearEffects,
    required this.displayEffects,
  }) {
    name = surface.name;
    setFragmentShaderName('TextEffectFragment');
  }

  /// The text's material, whose ordering state the effects share.
  final Material surface;

  /// The glyph data page the quads read.
  final GlyphDataPage page;

  /// The `TextEffectInfo` block with linear colors (see [packTextEffects]).
  final Float32List linearEffects;

  /// The same block with display values, for a display-referred [surface].
  final Float32List displayEffects;

  @override
  bool isOpaque() => false;

  @override
  gpu.CullMode get renderCullMode => surface.renderCullMode;

  @override
  double get depthBias => surface.depthBias;

  @override
  int get depthLayer => surface.depthLayer;

  @override
  gpu.CompareFunction get depthCompare => surface.depthCompare;

  @override
  double get renderOrder => surface.renderOrder;

  @override
  set renderOrder(double value) => surface.renderOrder = value;

  @override
  MaterialBlending get blending => surface.blending;

  @override
  set blending(MaterialBlending value) => surface.blending = value;

  @override
  bool get displayReferred => surface.displayReferred;

  @override
  bool get awaitsDeferredResources => _awaitsCanvas;

  @override
  bool get drawsNothing => _withoutCanvas || surface.drawsNothing;

  @override
  bool get drawsNothingCanChange => true;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    final shader = fragmentShaderForLighting(lighting);
    _bindPage(pass, shader);
    pass.bindUniform(
      shader.cachedUniformSlot('TextEffectInfo'),
      transientsBuffer.emplace(
        scratchBytesOf(
          surface.displayReferred ? displayEffects : linearEffects,
        ),
      ),
    );
  }

  @override
  gpu.Shader? get objectMaskShader =>
      loadedCanvasShaderLibrary?['TextMaskFragment'];

  @override
  void bindObjectMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    ElementIdBytes? elementIds,
  }) => _bindPage(pass, shader);

  void _bindPage(gpu.RenderPass pass, gpu.Shader shader) {
    pass.bindTexture(
      shader.cachedUniformSlot('glyph_data'),
      page.texture,
      sampler: TextGlyphMaterial._nearest,
    );
  }
}
