// What a `.fmat` canvas material's `Canvas()` reads and writes, for every
// kind of 2D canvas record. Define CANVAS_MATERIAL and one of
// CANVAS_MATERIAL_QUAD, CANVAS_MATERIAL_SHAPE, CANVAS_MATERIAL_GLYPH,
// CANVAS_MATERIAL_COLOR_GLYPH and CANVAS_MATERIAL_TEXT_ATLAS, then include
// after that kind's fragment include.

uniform CanvasMaterialInfo {
  // x the scene's time in seconds.
  vec4 time;
}
canvas_material_info;

struct CanvasInputs {
  // In and out. The draw's color as it would draw with no material, the
  // texel times the tint, display-encoded and premultiplied by alpha.
  vec4 color;
  // The two halves of color, for a material that recolors. A draw with no
  // texture of its own has a white texel.
  vec4 texel;
  vec4 tint;
  // 0 to 1 across the draw: a quad, a shape's bounds, a glyph's quad.
  vec2 uv;
  // Where uv falls in the draw's texture, the rect of the texture the draw
  // shows (min xy, max zw), and the size of one texel in uv units. A draw
  // with no texture has the unit rect and a texel size of 1.
  vec2 texture_uv;
  vec4 region;
  vec2 texel_size;
  // The engine's antialiasing of the draw, a quad's edge, a shape's or a
  // glyph's coverage, applied after Canvas() returns. Read only.
  float coverage;
  // The point in layer units, and in target pixels.
  vec2 position;
  vec2 frag_coord;
  // The scene's time in seconds.
  float time;
};

#if defined(CANVAS_MATERIAL_QUAD)

// The level every sample of this fragment takes, from the quad's own uv, so
// a material that offsets its samples takes no derivative inside a branch.
float canvas_material_lod;

// The draw's texture at [uv], which runs 0 to 1 across the draw, clamped to
// the part of the texture the draw shows. Display-encoded and premultiplied
// by alpha.
vec4 CanvasSample(vec2 uv) {
  return CanvasQuadTexelAt(mix(v_uv_span.xy, v_uv_span.zw, uv),
                           canvas_material_lod);
}

// Reads what the runtime binds for the kind, whatever Canvas() leaves live.
float CanvasMaterialKeepAlive() {
  return canvas_material_info.time.x +
         texelFetch(sprite_texture, ivec2(0), 0).r;
}

// The inputs Canvas() starts from.
CanvasInputs CanvasMaterialInputs() {
  canvas_material_lod = CanvasQuadLod();
  CanvasInputs canvas;
  canvas.texel = CanvasQuadTexelAt(v_uv, canvas_material_lod);
  // A path drawn from the coverage atlas has coverage for a texel, which is
  // the draw's edge and not its color.
  float path = step(v_mode.w, -0.5);
  canvas.coverage = mix(CanvasQuadFade(), canvas.texel.a, path);
  canvas.texel = mix(canvas.texel, vec4(1.0), path);
  canvas.tint = v_color;
  canvas.color = canvas.texel * canvas.tint;
  canvas.uv = v_corner;
  canvas.texture_uv = v_uv;
  canvas.region = vec4(min(v_uv_span.xy, v_uv_span.zw),
                       max(v_uv_span.xy, v_uv_span.zw));
  canvas.texel_size = 1.0 / vec2(textureSize(sprite_texture, 0));
  canvas.position = v_layer_position;
  canvas.frag_coord = gl_FragCoord.xy;
  canvas.time = canvas_material_info.time.x;
  return canvas;
}

#else

// A draw with no texture of its own samples white.
vec4 CanvasSample(vec2 uv) {
  return vec4(1.0);
}

// Reads what the runtime binds for the kind, whatever Canvas() leaves live.
float CanvasMaterialKeepAlive() {
  return canvas_material_info.time.x +
#if defined(CANVAS_MATERIAL_SHAPE)
         texelFetch(gradient_ramp, ivec2(0), 0).r;
#elif defined(CANVAS_MATERIAL_TEXT_ATLAS)
         texelFetch(glyph_coverage, ivec2(0), 0).r + text_info.params.x;
#elif defined(CANVAS_MATERIAL_GLYPH)
         texelFetch(glyph_data, ivec2(0), 0).r + text_info.params.x;
#else
         texelFetch(glyph_data, ivec2(0), 0).r;
#endif
}

// The inputs Canvas() starts from.
CanvasInputs CanvasMaterialInputs() {
  CanvasInputs canvas;
  canvas.texel = vec4(1.0);
#if defined(CANVAS_MATERIAL_SHAPE)
  // A gradient is the shape's fill, so it arrives as the tint.
  vec4 fill;
  CanvasShapeParts(fill, canvas.coverage);
  canvas.tint = vec4(fill.rgb * fill.a, fill.a);
  canvas.uv = v_material.xy;
  canvas.position = v_material.zw;
#elif defined(CANVAS_MATERIAL_TEXT_ATLAS)
  canvas.tint = v_color;
  canvas.coverage = CanvasTextAtlasCoverage();
  canvas.uv = v_corner;
  canvas.position = v_layer_position;
#elif defined(CANVAS_MATERIAL_GLYPH)
  canvas.tint = v_color;
  canvas.coverage = CanvasGlyphCoverage();
  canvas.uv = v_material.xy;
  canvas.position = v_material.zw;
#else
  // A color glyph's layers composite inside its paint program, coverage
  // included.
  canvas.texel = CanvasColorGlyphPaint();
  canvas.tint = v_color;
  canvas.coverage = 1.0;
  canvas.uv = v_material.xy;
  canvas.position = v_material.zw;
#endif
  canvas.color = canvas.texel * canvas.tint;
  canvas.texture_uv = canvas.uv;
  canvas.region = vec4(0.0, 0.0, 1.0, 1.0);
  canvas.texel_size = vec2(1.0);
  canvas.frag_coord = gl_FragCoord.xy;
  canvas.time = canvas_material_info.time.x;
  return canvas;
}

#endif
