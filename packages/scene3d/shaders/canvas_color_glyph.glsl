// The fragment side of color glyph records, shared by the color shader and
// the depth prepass, shadow and motion vector outputs. Include after the
// precision statement.
//
// Shades color glyph records (COLR) in the canvas: the paint program's
// color (color_glyph_paint.glsl) times the record's tint. Display-referred,
// like the other canvas shaders.


#include <color_glyph_paint.glsl>

in vec4 v_color;  // the tint, premultiplied RGBA
in vec4 v_glyph;  // x the program's first texel, y units per em, z the
                  // foreground's 24-bit RGB, w its alpha
in vec3 v_pixel_to_em0;
in vec3 v_pixel_to_em1;
in vec3 v_pixel_to_em2;
in float v_scene;
in float v_cutout;
// Planar view depth, read only by the depth prepass output.
in float v_view_depth;

#ifdef CANVAS_MATERIAL
// For a material. See canvas_glyph.glsl.
in vec4 v_material;
#ifdef CANVAS_MATERIAL_ITEM
#include <canvas_item.glsl>
#endif
#endif

// The paint program's display-encoded color before the tint, premultiplied
// by alpha. Call outside any branch, since it takes derivatives.
vec4 CanvasColorGlyphPaint() {
  // Derivatives first, in uniform control flow (see the glyph shader).
  vec3 pixel = vec3(gl_FragCoord.xy, 1.0);
  vec3 h = vec3(dot(v_pixel_to_em0, pixel), dot(v_pixel_to_em1, pixel),
                dot(v_pixel_to_em2, pixel));
  vec2 em = h.xy / h.z;
  vec2 dx = dFdx(em);
  vec2 dy = dFdy(em);
  vec2 box = max(sqrt(dx * dx + dy * dy), vec2(1.0e-6));
  return PaintColorGlyph(int(v_glyph.x + 0.5), em, box,
                         ColorGlyphForeground(v_glyph));
}

// The glyph's display-encoded color, premultiplied by alpha.
vec4 CanvasColorGlyphColor() {
  return CanvasColorGlyphPaint() * v_color;
}
