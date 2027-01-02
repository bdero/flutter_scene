// The object mask output of a geometry that can also name its elements.
//
// The mask pass fills `MaskInfo.color` per draw. A plain mask writes it
// whole. An element id image keeps the draw's slot in red and writes two
// bytes of the element's index within the draw to green and blue, so two
// images hold a 24-bit index between them. Alpha stays 1, since a readback
// may not return it untouched.

#ifndef PICK_ID_GLSL_
#define PICK_ID_GLSL_

uniform MaskInfo {
  vec4 color;
}
mask_info;

// The mask texel of element [element] (a whole number under 2^24). [part] is
// 0 for the draw's mask color, 1 for the index's high and middle bytes, and
// 2 for its low byte.
vec4 MaskOrElementId(float element, float part) {
  float high = floor(element / 65536.0);
  float rest = element - high * 65536.0;
  float mid = floor(rest / 256.0);
  float low = rest - mid * 256.0;
  vec4 result = mask_info.color;
  if (part > 1.5) {
    result = vec4(mask_info.color.r, low / 255.0, 0.0, 1.0);
  } else if (part > 0.5) {
    result = vec4(mask_info.color.r, high / 255.0, mid / 255.0, 1.0);
  }
  return result;
}

#endif  // PICK_ID_GLSL_
