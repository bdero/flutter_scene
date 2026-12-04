// Selection outline row scan (full-screen pass).
//
// For every texel, finds the nearest covered texel of the selection mask in
// its own row, within the outline's reach. The outline shader then scans a
// column of these to find the nearest covered texel in any direction, which
// makes the pair an exact distance search at a cost that grows with the
// reach rather than its square.
//
// Writes the signed column offset to the nearest covered texel in red, as
// (offset + 127) / 255, and whether there is one in green.

uniform sampler2D selection_mask;

uniform OutlineInfo {
  vec2 texel_size; // 1.0 / resolution
  float thickness; // outline width in texels
  float _pad;
}
outline_info;

in vec2 v_uv;
out vec4 frag_color;

// Matches the outline shader. The offset encoding holds up to 127.
const int kMaxReach = 64;

float Covered(float offset) {
  vec2 uv = v_uv + vec2(offset * outline_info.texel_size.x, 0.0);
  return step(0.001, textureLod(selection_mask, uv, 0.0).a);
}

void main() {
  float reach = clamp(outline_info.thickness, 1.0, float(kMaxReach));
  int last = int(floor(reach));
  float found = 0.0;
  float nearest = 0.0;
  // The bound is constant and the reach breaks out, which every backend's
  // compiler takes.
  for (int i = 0; i <= kMaxReach; i++) {
    if (i > last || found > 0.5) {
      break;
    }
    float offset = float(i);
    if (Covered(offset) > 0.5) {
      found = 1.0;
      nearest = offset;
    } else if (Covered(-offset) > 0.5) {
      found = 1.0;
      nearest = -offset;
    }
  }
  frag_color = vec4((nearest + 127.0) / 255.0, found, 0.0, 1.0);
}
