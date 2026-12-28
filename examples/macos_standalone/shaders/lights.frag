in vec4 v_facade;
in vec4 v_uv;
in float v_distance;
out vec4 frag_color;

void main() {
  float wave = v_facade.x;
  float seed = v_facade.y;
  vec3 neon = mix(vec3(.015,.83,1.0), vec3(.96,.14,.56), smoothstep(.3,.74,wave));
  neon = mix(neon,vec3(1.,.68,.22),smoothstep(.72,.91,wave));
  vec3 color;
  if (v_uv.w > 0.5) {
    color = vec3(.03,.055,.13) + neon * (.06 + .2 * wave);
  } else if (v_uv.z > .5) {
    float edge = max(abs(v_uv.x), dot(abs(v_uv.xy),vec2(.5,.866)));
    float rim = smoothstep(.65,.82,edge);
    color = vec3(.09,.12,.23) + .13 * seed + neon * (rim * (.32 + .85 * seed) + .1);
  } else {
    vec2 grid = vec2(v_uv.x * 4., v_uv.y / .19);
    vec2 cell = floor(grid);
    float lamp = step(.49,fract(dot(cell,vec2(.371,.731)) + seed * 5. + v_facade.w * .31));
    vec2 mask = smoothstep(vec2(.12),vec2(.25),abs(fract(grid)-.5));
    float glow = (1. - mask.x) * (1. - mask.y) * lamp;
    glow = mix(glow, .12, smoothstep(13.,42.,v_distance));
    float crown = 1. - smoothstep(.02,.13,v_facade.z-v_uv.y);
    color = vec3(.018,.04,.108) + neon * (1.45 * glow + crown + .025);
    color *= .7 + .28 * cos(v_facade.w * 1.0472);
  }
  float haze = 1.0 - exp(-.009 * v_distance);
  vec3 sky = vec3(.18,.105,.31);
  vec3 mist = mix(vec3(.235,.30,.62),sky,smoothstep(55.,350.,v_distance));
  frag_color = vec4(mix(color,mist,haze),1.);
}
