/// The Fjellglass shaders as Metal source, compiled at runtime with `MTLDevice.makeLibrary(source:options:)`.
/// A `.metal` file would need Xcode 27.2's separately downloaded Metal Toolchain on every Mac and CI runner
/// (docs/versions/2026-11-28-metal-toolchain-runtime-compile.md); the runtime compiler ships with iOS.
///
/// Ported from the approved WebGL reference (GLASS_SCENE and GLASS_FS, design round 2, 2026-11-28). Positions
/// are in points with y down. Parameters come from `Fjellglass` / `ReededGlass` (FjellglassTests); every
/// output is clamped to the mood's range so text over it has a known worst case (PaletteContrastTests,
/// FjellglassMetalTests).
enum FjellglassShaderSource {
  static let source = noise + scene + passes

  private static let noise = """
  #include <metal_stdlib>
  using namespace metal;

  struct SceneUniforms {
    float4 wash;
    float2 origin;
    float2 sceneSize;
    float2 range;
    float scale;
    float t;
    float night;
    float lift;
  };

  struct GlassUniforms {
    float2 viewSize;
    float2 lens;
    float2 range;
    float t;
    float rib;
    float lensOn;
    float sigma;
    float bend;
    float clearing;
    float scale;
  };

  struct Raster {
    float4 position [[position]];
  };

  vertex Raster fullScreen(uint id [[vertex_id]]) {
    float2 corner = float2(float((id << 1) & 2), float(id & 2));
    Raster out;
    out.position = float4(corner * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
    return out;
  }

  float h1(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
  }

  float n2(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(h1(i), h1(i + float2(1, 0)), u.x), mix(h1(i + float2(0, 1)), h1(i + float2(1, 1)), u.x), u.y);
  }

  float fbm(float2 p) {
    float s = 0.0;
    float a = 0.5;
    for (int i = 0; i < 5; i++) {
      s += a * n2(p);
      p *= 2.02;
      a *= 0.5;
    }
    return s;
  }

  float ridged(float x, float seed) {
    float s = 0.0;
    float a = 0.55;
    float f = 1.0;
    for (int i = 0; i < 5; i++) {
      float n = 1.0 - abs(n2(float2(x * f + seed, seed * 1.7)) * 2.0 - 1.0);
      s += a * n * n;
      f *= 2.07;
      a *= 0.48;
    }
    return s;
  }

  float hh(float2 p) {
    return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
  }

  // The cross-section of one rib: a cylindrical lens, steepest at its edges.
  float lensf(float c) {
    float q = c / 0.62;
    float e = 0.5 / 0.62;
    return 0.5 * (q / sqrt(1.0 - q * q)) / (e / sqrt(1.0 - e * e));
  }

  """

  private static let scene = """
  // The valley at p (0...1, y up): sky, sun glow, aurora, four ridges and a U-shaped valley floor.
  float3 valley(float2 p, float asp, float t, float night, float lift) {
    float x = p.x * asp;
    float3 skyTop = mix(float3(0.45, 0.62, 0.78), float3(0.02, 0.04, 0.09), night);
    float3 skyHor = mix(float3(0.99, 0.84, 0.70), float3(0.06, 0.16, 0.21), night);
    float3 col = mix(skyHor, skyTop, smoothstep(0.30 + lift, 1.0, p.y));
    float sun = exp(-pow(length(float2((p.x - 0.68) * asp, (p.y - 0.50 - lift) * 1.6)) * 3.2, 2.0));
    col += mix(float3(1.0, 0.78, 0.55) * 0.55, float3(0.6, 0.75, 0.9) * 0.08, night) * sun;
    float wob = 0.05 * sin(x * 2.6 + t * 0.06) + 0.06 * (fbm(float2(x * 1.8, t * 0.025)) - 0.5);
    float ay = 0.76 + lift * 0.6;
    float band = exp(-pow((p.y - (ay + wob)) * 11.0, 2.0));
    float curtain = 0.55 + 0.45 * fbm(float2(x * 9.0, t * 0.05));
    col += float3(0.30, 0.95, 0.62) * band * curtain * mix(0.10, 0.70, night);
    float violet = exp(-pow((p.y - (ay + 0.10 + wob)) * 9.0, 2.0));
    col += float3(0.55, 0.35, 0.85) * violet * curtain * mix(0.0, 0.22, night);
    float3 far = mix(float3(0.55, 0.64, 0.74), float3(0.10, 0.17, 0.24), night);
    float3 near = mix(float3(0.17, 0.23, 0.29), float3(0.03, 0.06, 0.09), night);
    float3 snow = mix(float3(0.97, 0.95, 0.94), float3(0.62, 0.72, 0.80), night);
    for (int i = 0; i < 4; i++) {
      float fi = float(i);
      float rise = ridged(x * (0.9 + fi * 0.55), fi * 9.3 + 2.0) - 0.45;
      float h = lift + 0.50 - fi * 0.085 + (0.30 - fi * 0.05) * rise;
      if (i == 3) {
        h = lift + 0.12 + 0.10 * abs(p.x - 0.5) * 2.0 + 0.04 * n2(float2(x * 3.0, 1.0));
      }
      if (p.y < h) {
        float3 rock = mix(far, near, fi / 3.0);
        float streak = n2(float2(x * 40.0, p.y * 6.0));
        float cap = smoothstep(h - 0.06 - 0.05 * streak, h - 0.006, p.y) * smoothstep(0.30 + lift, 0.52 + lift, h);
        float shade = 0.85 + 0.3 * smoothstep(-0.02, 0.02, n2(float2(x * 7.0 + fi, p.y * 3.0)) - 0.5);
        col = mix(rock * shade, snow, cap * 0.95);
        col = mix(col, skyHor, (1.0 - fi / 3.0) * 0.32);
      }
    }
    return col;
  }

  // The scene at a pixel of the target, clamped to the mood's range and washed with the page colour.
  fragment float4 tamokdalScene(Raster in [[stage_in]], constant SceneUniforms &u [[buffer(0)]]) {
    float2 q = in.position.xy / u.scale + u.origin;
    float2 p = float2(q.x / u.sceneSize.x, 1.0 - q.y / u.sceneSize.y);
    float asp = max(u.sceneSize.x / u.sceneSize.y, 0.6);
    float3 col = clamp(valley(p, asp, u.t, u.night, u.lift), u.range.x, u.range.y);
    return float4(mix(col, u.wash.rgb, u.wash.a), 1.0);
  }

  """

  private static let passes = """
  // Reeded glass over the scene texture (one texel per point of this view). lens is the finger in points,
  // lensOn its strength (0...1), sigma its radius.
  fragment float4 reededGlass(
    Raster in [[stage_in]], constant GlassUniforms &u [[buffer(0)]], texture2d<float> scene [[texture(0)]]
  ) {
    constexpr sampler linear(filter::linear, address::clamp_to_edge);
    float2 position = in.position.xy / u.scale;
    float x = position.x;
    float y = position.y;
    float rib = u.rib;
    float t = u.t;
    float2 d = position - u.lens;
    // A Gaussian lens: smooth everywhere, so it never draws a seam of its own.
    float g = exp(-dot(d, d) / (2.0 * u.sigma * u.sigma)) * u.lensOn;
    float swell = 1.0 + 0.55 * g;
    float k = x / rib;
    float w = (0.08 * sin(y * 0.0165 + t * 0.185 + k * 0.22) + 0.05 * sin(y * 0.030 - t * 0.24 + k * 1.7)
               + 0.03 * sin(y * 0.045 + t * 0.21 + k * 2.9)) * swell;
    float r = length(d);
    // The lens parts the ribs by bend * g * dx / sigma: zero and continuous on its vertical axis (no seam).
    float ph = k + w + u.bend * g * (d.x / u.sigma);
    float clear = 1.0 - u.clearing * g;
    float c = fract(ph) - 0.5;
    float lz = lensf(clamp(c, -0.495, 0.495));
    float ribIndex = floor(ph);
    float sway = 0.16 * sin(y * 0.021 + t * 0.17 + ribIndex * 0.29) + 0.06 * sin(y * 0.045 - t * 0.27 + ribIndex * 1.3);
    float sx = x + clear * rib * 8.0 * (lz * (0.9 + 0.2 * hh(float2(ribIndex, 3.0))) + sway)
               + (hh(float2(x, y * 0.5)) - 0.5) * 1.6;
    float lift = rib * (0.45 * 4.0 * c * c + 0.8 * hh(float2(ribIndex, 7.0)));
    float3 col = float3(0.0);
    for (int i = -2; i <= 2; i++) {
      float2 at = float2(sx, y - clear * lift + float(i) * rib * clear);
      col += scene.sample(linear, at / u.viewSize).rgb;
    }
    col /= 5.0;
    float lum = dot(col, float3(0.299, 0.587, 0.114));
    float mid = 0.35 + 0.65 * (1.0 - smoothstep(0.65, 0.95, lum));
    float spec = pow(max(0.0, 1.0 - abs(c + 0.12) * 4.2), 3.0);
    float flank = smoothstep(0.05, 0.5, c);
    float px = 1.0 / (rib * u.scale);
    float seam = 1.0 - smoothstep(0.5 - px * 1.5, 0.5, abs(c));
    col += float3(1.0) * spec * 0.16 * mid * clear;
    col *= 1.0 - flank * 0.14 * mid * clear;
    col *= 1.0 - (1.0 - seam) * 0.22 * mid * clear;
    float frost = clear * (0.035 + 0.03 * hh(floor(position * 0.5)));
    col = mix(col, float3(0.92, 0.96, 1.0), frost);
    float rim = exp(-pow((r - u.sigma * 0.733) / (u.sigma * 0.107), 2.0)) * u.lensOn;
    col += float3(0.85, 0.95, 1.0) * rim * 0.07;
    col += (hh(in.position.xy + t) - 0.5) * 0.025;
    return float4(clamp(col, u.range.x, u.range.y), 1.0);
  }
  """
}
