// The signed area of one pixel lying right of one edge (see
// flutter_scene_canvas_coverage.vert): over the part of the pixel's row the
// edge spans, the integral of clamp(right side - x(y), 0, 1), in closed form
// since x runs linearly in y. Positive for edges running down.

precision highp float;

in vec2 v_pixel;
in vec4 v_edge;

out vec4 frag_color;

// The antiderivative of clamp(p + 1 - x, 0, 1) in x.
float Covered(float x, float p) {
  if (x <= p) {
    return x;
  }
  if (x >= p + 1.0) {
    return p + 0.5;
  }
  float d = x - p;
  return p + d - 0.5 * d * d;
}

void main() {
  vec2 cell = floor(v_pixel);
  vec2 a = v_edge.xy, b = v_edge.zw;
  float direction = 1.0;
  if (a.y > b.y) {
    vec2 t = a;
    a = b;
    b = t;
    direction = -1.0;
  }
  float y0 = max(a.y, cell.y);
  float y1 = min(b.y, cell.y + 1.0);
  // One exit from main, which the D3D compiler needs.
  float area = 0.0;
  if (y1 > y0 && b.y > a.y) {
    float slope = (b.x - a.x) / (b.y - a.y);
    float x0 = a.x + (y0 - a.y) * slope;
    float x1 = a.x + (y1 - a.y) * slope;
    float covered;
    if (abs(x1 - x0) < 1e-6) {
      covered = clamp(cell.x + 1.0 - x0, 0.0, 1.0);
    } else {
      covered = (Covered(x1, cell.x) - Covered(x0, cell.x)) / (x1 - x0);
    }
    area = direction * (y1 - y0) * covered;
  }
  frag_color = vec4(area, 0.0, 0.0, 0.0);
}
