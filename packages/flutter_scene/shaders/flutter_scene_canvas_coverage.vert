// Accumulates a path's exact area coverage into a coverage atlas page on the
// GPU, one instance per flattened edge: a quad from the edge's leftmost
// pixel to its region's right side over the rows the edge spans, whose
// fragments add the signed area right of the edge in each pixel (see
// flutter_scene_canvas_coverage.frag). Summed with additive blending over
// every edge, each pixel holds the path's winding-weighted coverage, as the
// CPU accumulator in lib/src/text/glyph_raster.dart computes it.

precision highp float;

uniform CoverageInfo {
  // xy the page size in pixels.
  vec4 page;
}
coverage_info;

// The shared unit quad (slot 0), corners in [0, 1].
in vec2 corner;

// The edge (slot 1, per instance), in page pixels with y down.
in vec4 i_edge;   // xy from, zw to
in vec4 i_region; // x the region's right side in pixels

out vec2 v_pixel; // the fragment's position in page pixels
out vec4 v_edge;

void main() {
  float left = floor(min(i_edge.x, i_edge.z));
  float right = i_region.x;
  float top = floor(min(i_edge.y, i_edge.w));
  float bottom = ceil(max(i_edge.y, i_edge.w));
  vec2 pixel = vec2(mix(left, right, corner.x), mix(top, bottom, corner.y));
  v_pixel = pixel;
  v_edge = i_edge;
  vec2 size = coverage_info.page.xy;
  // Page rows run down from the top, as render targets are stored.
  gl_Position = vec4(pixel.x / size.x * 2.0 - 1.0,
                     1.0 - pixel.y / size.y * 2.0, 0.0, 1.0);
}
