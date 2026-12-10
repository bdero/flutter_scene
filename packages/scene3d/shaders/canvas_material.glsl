// What a `.fmat` canvas material's `Canvas()` reads and writes, for 2D canvas
// quad records. Include after canvas_quad.glsl, with CANVAS_QUAD_MATERIAL
// defined ahead of both.

uniform CanvasMaterialInfo {
  // x the scene's time in seconds.
  vec4 time;
}
canvas_material_info;

struct CanvasInputs {
  // In and out. The draw's color as it would draw with no material, the
  // texel times the tint, display-encoded and premultiplied by alpha.
  vec4 color;
  // The two halves of color, for a material that recolors.
  vec4 texel;
  vec4 tint;
  // 0 to 1 across the quad, whatever part of a texture it shows.
  vec2 uv;
  // Where uv falls in the texture, the rect of the texture the quad shows
  // (min xy, max zw), and the size of one texel in uv units.
  vec2 texture_uv;
  vec4 region;
  vec2 texel_size;
  // The engine's antialiasing of the quad's edge, applied after Canvas()
  // returns. Read only.
  float coverage;
  // The point in layer units, and in target pixels.
  vec2 position;
  vec2 frag_coord;
  // The scene's time in seconds.
  float time;
};

// The level every sample of this fragment takes, from the quad's own uv, so
// a material that offsets its samples takes no derivative inside a branch.
float canvas_material_lod;

// The quad's texture at [uv], which runs 0 to 1 across the quad, clamped to
// the part of the texture the quad shows. Display-encoded and premultiplied
// by alpha.
vec4 CanvasSample(vec2 uv) {
  return CanvasQuadTexelAt(mix(v_uv_span.xy, v_uv_span.zw, uv),
                           canvas_material_lod);
}

// The inputs Canvas() starts from.
CanvasInputs CanvasMaterialInputs() {
  canvas_material_lod = CanvasQuadLod();
  CanvasInputs canvas;
  canvas.texel = CanvasQuadTexelAt(v_uv, canvas_material_lod);
  canvas.tint = v_color;
  canvas.color = canvas.texel * canvas.tint;
  canvas.uv = v_corner;
  canvas.texture_uv = v_uv;
  canvas.region = vec4(min(v_uv_span.xy, v_uv_span.zw),
                       max(v_uv_span.xy, v_uv_span.zw));
  canvas.texel_size = 1.0 / vec2(textureSize(sprite_texture, 0));
  canvas.coverage = CanvasQuadFade();
  canvas.position = v_layer_position;
  canvas.frag_coord = gl_FragCoord.xy;
  canvas.time = canvas_material_info.time.x;
  return canvas;
}
