// expect: accept
// run abs_f(-2.5) = 2.5
// run vabs((-1.0, 2.0)) = (1.0, 2.0)
// WGSL's accuracy for atan2 is 4096 ULP (2.4e-4 near pi/4); D3D12 gives 0.7854096 for atan2(1, 1).
// run atan2_f(1.0, 1.0) = 0.78539816 ~ 2.5e-4
// run atan2_f(1.0, -1.0) = 2.3561945 ~ 2.5e-4
// run vatan2((0.0, -1.0), (1.0, 0.0)) = (0.0, -1.5707964) ~ 2.5e-4
// run cos_f(0.5) = 0.87758255
// run vcos((0.0, 1.0)) = (1.0, 0.5403023)
// run cosh_f(1.0) = 1.5430807
// run vcosh((0.0, -1.0)) = (1.0, 1.5430807)
// run sin_f(0.5) = 0.47942555
// run vsin((0.0, 1.0)) = (0.0, 0.84147096)
// run exp_f(1.0) = 2.7182817
// run vexp((0.0, 2.0)) = (1.0, 7.389056)
// run log_f(10.0) = 2.3025851
// run vlog((1.0, 2.7182817)) = (0.0, 1.0)
// run pow_f(2.0, 10.0) = 1024.0
// run vpow((9.0, 4.0), (0.5, 1.5)) = (3.0, 8.0)
// run sqrt_f(2.0) = 1.4142135
// run vsqrt((4.0, 9.0, 16.0)) = (2.0, 3.0, 4.0)
// run isqrt_f(4.0) = 0.5
// run visqrt((16.0, 0.25)) = (0.25, 2.0)
// run floor_f(-1.5) = -2.0
// run vfloor((1.5, -0.5)) = (1.0, -1.0)
// run fract_f(-1.25) = 0.75
// run vfract((2.75, 3.0)) = (0.75, 0.0)
// run round_f(2.5) = 2.0
// run round_f(3.5) = 4.0
// run round_f(-2.5) = -2.0
// run round_f(1.4) = 1.0
// run vround((0.5, 1.5, -1.6)) = (0.0, 2.0, -2.0)
// run min_f(1.0, -2.0) = -2.0
// run max_f(1.0, -2.0) = 1.0
// run vmin((1.0, 5.0), (3.0, 2.0)) = (1.0, 2.0)
// run vmax((1.0, 5.0), (3.0, 2.0)) = (3.0, 5.0)
// run clamp_f(5.0, 0.0, 1.0) = 1.0
// run clamp_f(-5.0, 0.0, 1.0) = 0.0
// run clamp_f(0.5, 1.0, 0.0) = 0.0
// run vclamp((0.5, 2.0, -1.0), (0.0, 0.0, 0.0), (1.0, 1.0, 1.0)) = (0.5, 1.0, 0.0)
// run mix_f(0.0, 10.0, 0.25) = 2.5
// run vmix((0.0, 10.0), (10.0, 20.0), (0.5, 0.1)) = (5.0, 11.0)
// run vmix_s((0.0, 10.0), (10.0, 20.0), 0.5) = (5.0, 15.0)
// run smooth_f(0.0, 1.0, 0.5) = 0.5
// run smooth_f(0.0, 2.0, 0.5) = 0.15625
// run vsmooth((0.0, 0.0), (1.0, 1.0), (-1.0, 2.0)) = (0.0, 1.0)
// run step_f(1.0, 0.5) = 0.0
// run step_f(1.0, 1.0) = 1.0
// run vstep((0.5, 0.5), (0.25, 0.75)) = (0.0, 1.0)
// run cross_f((1.0, 0.0, 0.0), (0.0, 1.0, 0.0)) = (0.0, 0.0, 1.0)
// run cross_f((1.0, 2.0, 3.0), (4.0, 5.0, 6.0)) = (-3.0, 6.0, -3.0)
// run length_s(-2.0) = 2.0
// run length_v((3.0, 4.0)) = 5.0
// run normalize_f((3.0, 0.0, 4.0)) = (0.6, 0.0, 0.8)
// run reflect_f((1.0, -1.0), (0.0, 1.0)) = (1.0, 1.0)
// run dot_f((1.0, 2.0, 3.0), (4.0, 5.0, 6.0)) = 32.0
// run dot4((1.0, 1.0, 1.0, 1.0), (0.5, 0.5, 0.5, 0.5)) = 2.0
fn abs_f(a: f32) -> f32 { return abs(a); }
fn vabs(a: vec2f) -> vec2f { return abs(a); }
fn atan2_f(y: f32, x: f32) -> f32 { return atan2(y, x); }
fn vatan2(y: vec2f, x: vec2f) -> vec2f { return atan2(y, x); }
fn cos_f(a: f32) -> f32 { return cos(a); }
fn vcos(a: vec2f) -> vec2f { return cos(a); }
fn cosh_f(a: f32) -> f32 { return cosh(a); }
fn vcosh(a: vec2f) -> vec2f { return cosh(a); }
fn sin_f(a: f32) -> f32 { return sin(a); }
fn vsin(a: vec2f) -> vec2f { return sin(a); }
fn exp_f(a: f32) -> f32 { return exp(a); }
fn vexp(a: vec2f) -> vec2f { return exp(a); }
fn log_f(a: f32) -> f32 { return log(a); }
fn vlog(a: vec2f) -> vec2f { return log(a); }
fn pow_f(a: f32, b: f32) -> f32 { return pow(a, b); }
fn vpow(a: vec2f, b: vec2f) -> vec2f { return pow(a, b); }
fn sqrt_f(a: f32) -> f32 { return sqrt(a); }
fn vsqrt(a: vec3f) -> vec3f { return sqrt(a); }
fn isqrt_f(a: f32) -> f32 { return inverseSqrt(a); }
fn visqrt(a: vec2f) -> vec2f { return inverseSqrt(a); }
fn floor_f(a: f32) -> f32 { return floor(a); }
fn vfloor(a: vec2f) -> vec2f { return floor(a); }
fn fract_f(a: f32) -> f32 { return fract(a); }
fn vfract(a: vec2f) -> vec2f { return fract(a); }
fn round_f(a: f32) -> f32 { return round(a); }
fn vround(a: vec3f) -> vec3f { return round(a); }
fn min_f(a: f32, b: f32) -> f32 { return min(a, b); }
fn max_f(a: f32, b: f32) -> f32 { return max(a, b); }
fn vmin(a: vec2f, b: vec2f) -> vec2f { return min(a, b); }
fn vmax(a: vec2f, b: vec2f) -> vec2f { return max(a, b); }
fn clamp_f(e: f32, lo: f32, hi: f32) -> f32 { return clamp(e, lo, hi); }
fn vclamp(e: vec3f, lo: vec3f, hi: vec3f) -> vec3f { return clamp(e, lo, hi); }
fn mix_f(a: f32, b: f32, t: f32) -> f32 { return mix(a, b, t); }
fn vmix(a: vec2f, b: vec2f, t: vec2f) -> vec2f { return mix(a, b, t); }
fn vmix_s(a: vec2f, b: vec2f, t: f32) -> vec2f { return mix(a, b, t); }
fn smooth_f(lo: f32, hi: f32, x: f32) -> f32 { return smoothstep(lo, hi, x); }
fn vsmooth(lo: vec2f, hi: vec2f, x: vec2f) -> vec2f { return smoothstep(lo, hi, x); }
fn step_f(edge: f32, x: f32) -> f32 { return step(edge, x); }
fn vstep(edge: vec2f, x: vec2f) -> vec2f { return step(edge, x); }
fn cross_f(a: vec3f, b: vec3f) -> vec3f { return cross(a, b); }
fn length_s(a: f32) -> f32 { return length(a); }
fn length_v(a: vec2f) -> f32 { return length(a); }
fn normalize_f(a: vec3f) -> vec3f { return normalize(a); }
fn reflect_f(e: vec2f, n: vec2f) -> vec2f { return reflect(e, n); }
fn dot_f(a: vec3f, b: vec3f) -> f32 { return dot(a, b); }
fn dot4(a: vec4f, b: vec4f) -> f32 { return dot(a, b); }
