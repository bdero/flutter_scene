// A 2D material's per-item values on the vertex side: two vec4s an item in
// an instance stream of their own, carried to the fragment as they are.
// Include after the kind's and the material's varyings, so theirs keep
// their locations.

in vec4 i_item0;
in vec4 i_item1;

out vec4 v_item0;
out vec4 v_item1;

void CanvasItemVertex() {
  v_item0 = i_item0;
  v_item1 = i_item1;
}
