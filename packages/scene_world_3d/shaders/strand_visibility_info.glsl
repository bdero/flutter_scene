#ifndef FLUTTER_SCENE_STRAND_VISIBILITY_INFO_GLSL
#define FLUTTER_SCENE_STRAND_VISIBILITY_INFO_GLSL
uniform StrandVisibilityInfo {
  highp mat4 model_to_clip;
  highp mat4 model_to_world;
  highp mat4 world_to_atlas;
  highp vec4 eye_radius;
  highp vec4 forward_depth;
  highp vec4 resolution_population_layers;
  highp vec4 light_key;
  highp vec4 fill_shadow_filter_bias;
  highp vec4 scatter_projection; // scatter, orthographic, vertical scale, has previous pose
  highp mat4 current_unjittered_clip;
  highp mat4 previous_unjittered_clip;
  highp vec4 wetness; // current pose, previous pose, reserved, reserved
  highp mat4 environment_transform;
  highp vec4 environment_info; // intensity, blend, enabled, reserved
  highp vec4 key_color_scattering; // linear key tint, multiple scattering strength
  highp vec4 fiber_parameters; // longitudinal, radial, cuticle tilt, IOR
  highp vec4 fiber_options; // transmission, medulla, enabled, front layer thickness
} groom;
#endif
