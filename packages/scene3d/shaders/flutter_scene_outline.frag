// Selection outline fragment shader (full-screen post pass).
//
// Reads the display-referred scene color, a selection mask (highlighted
// objects drawn flat by the mask pass) and the row scan of that mask, and
// composites a uniform-width outline around the masked silhouettes. A pixel
// becomes outline when it is outside a silhouette and the nearest covered
// texel lies within the configured thickness. The outline takes that texel's
// color, so differently-colored highlights work in one pass.
//
// The row scan holds, per texel, the nearest covered texel in its row. Walking
// a column of it finds the nearest covered texel in any direction.
//
// The inputs are render-to-texture targets stored top-down on every backend
// (the same convention the resolve pass relies on), so they sample at v_uv
// with no fragment-stage flip.

uniform sampler2D scene_color;
uniform sampler2D selection_mask;
uniform highp sampler2D selection_spread;

uniform OutlineInfo {
  vec2 texel_size; // 1.0 / resolution
  float thickness; // outline width in texels
  float _pad;
}
outline_info;

in vec2 v_uv;
out vec4 frag_color;

// Matches the row scan.
const int kMaxReach = 64;

// The squared distance to the nearest covered texel in the row [rows] away,
// with its column offset in [column], or a distance past any reach.
float RowDistance(float rows, out float column) {
  vec2 uv = v_uv + vec2(0.0, rows * outline_info.texel_size.y);
  vec4 scan = textureLod(selection_spread, uv, 0.0);
  column = floor(scan.r * 255.0 + 0.5) - 127.0;
  float squared = column * column + rows * rows;
  return mix(1.0e9, squared, step(0.5, scan.g));
}

void main() {
  vec4 base = texture(scene_color, v_uv);
  float center = textureLod(selection_mask, v_uv, 0.0).a;

  float reach = clamp(outline_info.thickness, 1.0, float(kMaxReach));
  int last = int(floor(reach));
  float limit = reach * reach;
  float best = 1.0e9;
  vec2 nearest = vec2(0.0);
  // The bound is constant and the reach breaks out, which every backend's
  // compiler takes. Rows farther than the best distance cannot beat it.
  for (int i = 0; i <= kMaxReach; i++) {
    float rows = float(i);
    if (i > last || rows * rows >= best) {
      break;
    }
    float column;
    float below = RowDistance(rows, column);
    if (below < best) {
      best = below;
      nearest = vec2(column, rows);
    }
    float above = RowDistance(-rows, column);
    if (above < best) {
      best = above;
      nearest = vec2(column, -rows);
    }
  }

  // Outline where the center is outside a silhouette with one in reach.
  float edge = (center < 0.001 && best <= limit) ? 1.0 : 0.0;
  vec3 outlineColor =
      textureLod(selection_mask, v_uv + nearest * outline_info.texel_size, 0.0)
          .rgb;
  // The display image is premultiplied alpha; outline pixels are opaque, so
  // raise alpha to 1 where the outline is drawn (otherwise an outline in the
  // transparent background region, where base.a is 0, would be invisible).
  float a = mix(base.a, 1.0, edge);
  frag_color = vec4(mix(base.rgb, outlineColor, edge), a);
}
