import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_world_3d/src/canvas/canvas_shaders.dart'
    show requestCanvasShaderLibrary;
import 'package:scene_world_3d/src/components/mesh_component.dart';
import 'package:scene_world_3d/src/material/material.dart';
import 'package:scene_world_3d/src/material/unlit_material.dart';
import 'package:scene_world_3d/src/mesh.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/shaders.dart';
import 'package:scene_world_3d/src/text/curve_glyph_cache.dart';
import 'package:scene_world_3d/src/text/text_glyphs.dart';

/// Draws a [TextLayout] in the scene, on the owning node's local XY plane
/// with y up, facing +z: it reads left to right when viewed along the
/// node's [Node.forward] (-z), so a label turned to match the camera's
/// orientation faces it.
///
/// Glyphs draw from their outlines at any size, angle and distance, shaded
/// by [material] in its text variant: the material's own surface and
/// lighting, multiplied by each pixel's glyph coverage, blended over the
/// scene and casting glyph-shaped shadows. Each run's color multiplies the
/// material's base color through the vertex color. Color glyphs (COLR
/// emoji) draw unlit from their own palettes. [UnlitMaterial],
/// `PhysicallyBasedMaterial` and any `.fmat` declaring `text: true` have
/// text variants; any other material draws as a plain unlit one. Texture coordinates span the layout's box, so a
/// texture stretches across the whole text, and the second set spans each
/// glyph.
///
/// [outline] and [shadow] draw beneath the glyphs in their own draws: an
/// outline crisp at any scale, and a soft shadow or glow from the glyphs'
/// exact distance field.
///
/// [layoutScale] is local units per layout unit, so 16 unit text stands
/// 0.16 units tall at the default 0.01. The point of the layout's box at
/// ([anchorX], [anchorY]), fractions from its top left, sits at the node's
/// origin.
// TODO(text-barrel): export through the text barrel with the rest of the
// text stack.
class TextComponent extends MeshComponent {
  TextComponent(
    TextLayout layout, {
    Material? material,
    double layoutScale = 0.01,
    double anchorX = 0.5,
    double anchorY = 0.5,
    TextOutline? outline,
    TextShadow? shadow,
  }) : _layout = layout,
       _material = material ?? UnlitMaterial(),
       _layoutScale = layoutScale,
       _anchorX = anchorX,
       _anchorY = anchorY,
       _outline = outline,
       _shadow = shadow,
       super(Mesh.primitives(primitives: []));

  TextLayout _layout;
  Material _material;
  double _layoutScale;
  double _anchorX;
  double _anchorY;

  /// The text drawn.
  TextLayout get layout => _layout;
  set layout(TextLayout value) {
    if (identical(value, _layout)) return;
    _layout = value;
    _invalidate();
  }

  /// The material the glyphs are shaded with.
  Material get material => _material;
  set material(Material value) {
    if (identical(value, _material)) return;
    _material = value;
    _invalidate();
  }

  /// Local units per layout unit.
  double get layoutScale => _layoutScale;
  set layoutScale(double value) {
    if (value == _layoutScale) return;
    _layoutScale = value;
    _invalidate();
  }

  /// The horizontal fraction of the layout's box at the node's origin, 0 at
  /// its left edge.
  double get anchorX => _anchorX;
  set anchorX(double value) {
    if (value == _anchorX) return;
    _anchorX = value;
    _invalidate();
  }

  /// The vertical fraction of the layout's box at the node's origin, 0 at
  /// its top edge.
  double get anchorY => _anchorY;
  set anchorY(double value) {
    if (value == _anchorY) return;
    _anchorY = value;
    _invalidate();
  }

  TextOutline? _outline;
  TextShadow? _shadow;

  /// An outline around the glyphs, drawn beneath them in its own color.
  TextOutline? get outline => _outline;
  set outline(TextOutline? value) {
    if (identical(value, _outline)) return;
    _outline = value;
    _invalidate();
  }

  /// A soft shadow or glow beneath the glyphs and their outline.
  TextShadow? get shadow => _shadow;
  set shadow(TextShadow? value) {
    if (identical(value, _shadow)) return;
    _shadow = value;
    _invalidate();
  }

  bool _dirty = true;
  List<GlyphDataPage> _pages = const [];

  void _invalidate() {
    _dirty = true;
    if (isMounted) _rebuild();
  }

  @override
  void onMount() {
    super.onMount();
    _mounted.add(this);
    if (!_listening) {
      _listening = true;
      CurveGlyphCache.instance.addEvictionListener(_evicted);
    }
    if (_dirty) _rebuild();
  }

  @override
  void onUnmount() {
    _mounted.remove(this);
    super.onUnmount();
  }

  @override
  void update(double deltaSeconds) {
    super.update(deltaSeconds);
    if (_dirty) _rebuild();
    // Pages this text draws from stay in use, so the canvas never empties
    // one for reuse while the text still points into it.
    for (final page in _pages) {
      CurveGlyphCache.instance.touch(page);
    }
    CurveGlyphCache.instance.upload();
  }

  void _rebuild() {
    // Materials need the engine's shaders; a text mounted before they load
    // builds on the first update after. The glyph shaders load on their own,
    // and the scene holds its frame until they arrive.
    if (loadedBaseShaderLibrary == null) return;
    requestCanvasShaderLibrary();
    _dirty = false;
    final glyphs = TextGlyphs.pack(
      _layout,
      scale: _layoutScale,
      anchorX: _anchorX,
      anchorY: _anchorY,
    );
    final surface = _surfaceFor(_material);
    final effects = packTextEffects(_outline, _shadow, _layoutScale);
    final displayEffects = packTextEffects(
      _outline,
      _shadow,
      _layoutScale,
      displayReferred: true,
    ).info;
    final reach = effects.reach;
    final glyphBounds = glyphs.bounds;
    // Culling sees the effects too.
    final bounds = glyphBounds == null || reach == 0
        ? glyphBounds
        : vm.Aabb3.minMax(
            glyphBounds.min - vm.Vector3(reach, reach, 0),
            glyphBounds.max + vm.Vector3(reach, reach, 0),
          );
    _pages = {
      ...glyphs.pages.keys,
      ...glyphs.colorPages.keys,
    }.toList(growable: false);
    // Every effect draws before every glyph. Effect and glyph quads share
    // their bounds, so they tie in the translucent sort and keep this order.
    mesh = Mesh.primitives(
      primitives: [
        if (reach > 0)
          for (final MapEntry(key: page, value: records)
              in glyphs.pages.entries)
            MeshPrimitive(
              TextGlyphGeometry(
                records,
                glyphs.uvBox,
                bounds,
                effectReach: reach,
              ),
              TextEffectMaterial(
                surface,
                page,
                linearEffects: effects.info,
                displayEffects: displayEffects,
              ),
            ),
        for (final MapEntry(key: page, value: records) in glyphs.pages.entries)
          MeshPrimitive(
            TextGlyphGeometry(records, glyphs.uvBox, bounds),
            TextGlyphMaterial(surface, page),
          ),
        // TODO(text-color-glyph-effects): outlines and shadows under color
        // glyphs.
        for (final MapEntry(key: page, value: records)
            in glyphs.colorPages.entries)
          MeshPrimitive(
            TextGlyphGeometry(records, glyphs.uvBox, bounds),
            TextColorGlyphMaterial(surface, page),
          ),
      ],
    );
    CurveGlyphCache.instance.upload();
  }

  static final Set<TextComponent> _mounted = {};
  static bool _listening = false;

  // A page emptied for reuse invalidates every text drawing from it.
  static void _evicted(GlyphDataPage page) {
    for (final text in _mounted) {
      if (text._pages.contains(page)) text._dirty = true;
    }
  }

  static final Expando<UnlitMaterial> _fallbacks = Expando();
  static final Set<Type> _warned = {};

  static Material _surfaceFor(Material material) {
    if (material.supportsTextGlyphs) return material;
    if (_warned.add(material.runtimeType)) {
      debugPrint(
        'TextComponent: ${material.runtimeType} has no text variant, so its '
        'text draws unlit. A .fmat material takes one with `text: true`.',
      );
    }
    return _fallbacks[material] ??= UnlitMaterial();
  }
}
