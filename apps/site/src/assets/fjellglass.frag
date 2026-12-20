precision highp float;
uniform vec2 res;
uniform vec2 pointer;
uniform float hover;
uniform float t;
uniform float night;

float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
             mix(hash(i + vec2(0, 1)), hash(i + 1.0), f.x), f.y);
}
// A ribbon has a narrow luminous hem and long rays diffusing above it.
// Moving the pointer through the sky gently bends the curtain and brightens local rays.
vec3 ribbon(vec2 p, vec2 cursor, float offset, vec3 tint) {
  float drift = t * 0.065 + offset;
  vec2 delta = p - cursor;
  float dist2 = dot(delta * vec2(1.05, 1.45), delta * vec2(1.05, 1.45));
  float pull = hover * exp(-dist2 * 4.2);
  float ripple = pull * (0.055 * sin(delta.x * 8.5 - t * 1.6 + offset) + 0.042 * clamp(cursor.y - 0.56, -0.35, 0.35));
  float fold = sin(4.6 * p.x + drift + 1.7 * sin(2.5 * p.x - drift * 0.44) + pull * delta.x * 2.8);
  float hem = 0.56 + offset * 0.045 + fold * 0.085 + 0.12 * p.x + ripple;
  float dy = p.y - hem;
  float ray = noise(vec2(p.x * 104.0 + fold * 2.7 - pull * delta.x * 16.0, drift * 0.33 + pull * 0.45));
  float glow = exp(-abs(dy) * (11.0 - 2.6 * pull));
  float curtain = exp(-max(dy, 0.0) * (8.0 + 7.0 * ray - 1.8 * pull)) * smoothstep(-0.024, 0.018, dy);
  float shimmer = 1.0 + pull * 0.72;
  float bloom = pull * 0.16 * smoothstep(0.22, 0.55, p.y);
  return tint * ((0.18 * glow + curtain * (0.24 + 0.68 * ray * ray)) * shimmer + bloom);
}
float ridge(float x, float layer) {
  float u = x * (1.28 + layer * 0.12) + layer * 2.73;
  float crest = 1.0 - abs(sin(2.8*u + 1.24*sin(1.8*u)));
  return 0.30 - layer*0.083 + 0.19*crest + 0.055*noise(vec2(u*12.0,layer)) + 0.016*noise(vec2(u*46.0,layer));
}
void main() {
  vec2 uv = gl_FragCoord.xy / res;
  float aspect = res.x / res.y;
  vec2 p = vec2((uv.x - 0.5) * aspect, uv.y);
  vec2 cursor = vec2((pointer.x - 0.5) * aspect, pointer.y);
  // Let the view through the vertical glass catch light without breaking the skyline.
  float flute = fract(gl_FragCoord.x / max(4.0, res.x / 102.0));
  p.x += 0.0028 * sin(flute * 6.28318);
  vec3 horizon = mix(vec3(.97,.65,.48),vec3(.045,.16,.21),night);
  vec3 zenith = mix(vec3(.29,.49,.68),vec3(.013,.026,.087),night);
  vec3 col = mix(horizon, zenith, smoothstep(.20,.97,p.y));
  float star = hash(floor(p * 274.0));
  col += vec3(.57,.77,.90) * step(.9955,star) * (1.0-smoothstep(.04,.28,length(fract(p*274.0)-.5))) * night;
  float sun = exp(-6.5*length((p-vec2(.36,.46))*vec2(.9,1.45)));
  col += vec3(1.0,.61,.28)*sun*(1.0-night);
  col += (ribbon(p,cursor,0.0,vec3(.10,.82,.48)) + ribbon(p,cursor,2.1,vec3(.34,.20,.67))) * mix(.095,.98,night);
  for(int i=0; i<3; i++) {
    float layer = float(i);
    float x = p.x + (pointer.x-.5)*.012*layer;
    float h = ridge(x,layer);
    float slope = (ridge(x+.004,layer)-h)/.004;
    float exposed = smoothstep(-.5,1.35,slope + noise(vec2(x*34.0,p.y*27.0))*.9);
    float snow = smoothstep(h-.095,h-.005,p.y+.031*exposed) * (.19+.81*exposed);
    vec3 stone = mix(mix(vec3(.36,.39,.46),vec3(.10,.19,.24),night), vec3(.025,.067,.088), layer*.35);
    vec3 peaks = mix(vec3(.98,.82,.68),vec3(.43,.63,.72),night);
    vec3 mountain = mix(stone,peaks,snow*(1.0-layer*.23));
    col = mix(col,mountain,1.0-smoothstep(h,h+1.5/res.y,p.y));
  }
  col += .014*pow(1.0-abs(flute-.44),9.0);
  gl_FragColor = vec4(col,1.0);
}
