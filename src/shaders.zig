//! wgz's own shader set: every shader the acid scenes and the native tests create. The build runs this file on the host
//! (`src/build/shader_dump.zig`), so it imports `std` only; each `pub` byte string is one shader, reachable as `wgz_shaders.<name>`
//! (a `gpu.ShaderCode`). The scene or test that draws with a shader says what it checks; the comment here says what the text is.
const std = @import("std");

// ---------------------------------------------------------------- acid scenes

/// The full-screen triangle vertex stage every acid fragment shader shares.
const prelude =
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    \\  var p = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\  return vec4f(p[i], 0.0, 1.0);
    \\}
;

/// A quad over `rect` (x0, y0, x1, y1 in clip space) in `color`, the two read from `q`, which the variant declares: the body of
/// the immediates tile's two shaders.
const acid_quads_body =
    \\struct Quad { rect: vec4f, color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    \\  let x = select(q.rect.x, q.rect.z, i == 1u || i == 2u || i == 4u);
    \\  let y = select(q.rect.y, q.rect.w, i == 2u || i == 4u || i == 5u);
    \\  return vec4f(x, y, 0.0, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return q.color; }
;

/// The indirect tile: instance `k` is quad `k` of four over `rect` in its colour (the immediates tile's quads), vertex `i` its
/// corner, so a draw's first instance and instance count choose the quads.
pub const acid_instanced_quads =
    \\struct Out { @builtin(position) pos: vec4f, @location(0) @interpolate(flat) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) k: u32) -> Out {
    \\  var rects = array<vec4f, 4>(vec4f(-1.0, -1.0, 0.0, 0.0), vec4f(0.0, -1.0, 1.0, 0.0), vec4f(-1.0, 0.0, 0.0, 1.0), vec4f(-0.5, -0.5, 0.5, 0.5));
    \\  var colors = array<vec4f, 4>(vec4f(1.0, 0.2, 0.0, 1.0), vec4f(0.0, 0.6, 0.2, 1.0), vec4f(0.4, 0.0, 0.8, 1.0), vec4f(1.0, 1.0, 0.2, 1.0));
    \\  let r = rects[k];
    \\  let x = select(r.x, r.z, i == 1u || i == 2u || i == 4u);
    \\  let y = select(r.y, r.w, i == 2u || i == 4u || i == 5u);
    \\  return Out(vec4f(x, y, 0.0, 1.0), colors[k]);
    \\}
    \\@fragment fn fs(@location(0) @interpolate(flat) color: vec4f) -> @location(0) vec4f { return color; }
;

/// The immediates tile: each draw's quad and colour from immediates (`immediates`).
pub const acid_quads_immediate = "requires immediate_address_space;\nvar<immediate> q: Quad;\n" ++ acid_quads_body;

/// The same from a uniform buffer bound per draw, which every device can do.
pub const acid_quads_uniform = "@group(0) @binding(0) var<uniform> q: Quad;\n" ++ acid_quads_body;

/// The depth clip tile: instance 0 a near triangle in green, then instance 1 a far one in red that it partly hides, each in a flat
/// colour, at a depth the variant's `z(k)` gives.
const acid_depth_body =
    \\struct Out { @builtin(position) pos: vec4f, @location(0) @interpolate(flat) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) k: u32) -> Out {
    \\  var near = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\  var far = array<vec2f, 3>(vec2f(-0.25, -1.0), vec2f(1.0, -1.0), vec2f(1.0, 1.0));
    \\  let p = select(far[i], near[i], k == 0u);
    \\  return Out(vec4f(p, z(k), 1.0), select(vec4f(1.0, 0.2, 0.2, 1.0), vec4f(0.2, 0.8, 0.4, 1.0), k == 0u));
    \\}
    \\@fragment fn fs(@location(0) @interpolate(flat) color: vec4f) -> @location(0) vec4f { return color; }
    \\
;

/// The triangles before the near plane (-0.5) and beyond the far one (1.5), which an unclipped pipeline draws at the depths it
/// clamps them to (`depth_clip_control`).
pub const acid_depth_unclipped = "fn z(k: u32) -> f32 { return select(1.5, -0.5, k == 0u); }\n" ++ acid_depth_body;

/// The same at those clamped depths (0 and 1), which every device draws.
pub const acid_depth_clamped = "fn z(k: u32) -> f32 { return select(1.0, 0.0, k == 0u); }\n" ++ acid_depth_body;

/// The clip distances tile: two quads, the left half in blue and the right in orange, each in a flat colour, cut where x < -0.25
/// and where y > 0.5 (both on pixel edges); the variant declares `Out` with the two distances `d` and the fragment stage.
const acid_clip_vertex =
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) k: u32) -> Out {
    \\  let x0 = select(0.0, -1.0, k == 0u);
    \\  let x = select(x0, x0 + 1.0, i == 1u || i == 2u || i == 4u);
    \\  let y = select(-1.0, 1.0, i == 2u || i == 4u || i == 5u);
    \\  var o: Out;
    \\  o.pos = vec4f(x, y, 0.0, 1.0);
    \\  o.color = select(vec4f(1.0, 0.6, 0.0, 1.0), vec4f(0.2, 0.4, 1.0, 1.0), k == 0u);
    \\  o.d[0] = x + 0.25;
    \\  o.d[1] = 0.5 - y;
    \\  return o;
    \\}
    \\
;

/// The cut made by the rasterizer: the distances are clip distances (`clip_distances`).
pub const acid_clip_distances = "enable clip_distances;\nstruct Out { @builtin(position) pos: vec4f, @location(0) @interpolate(flat) color: vec4f, @builtin(clip_distances) d: array<f32, 2> }\n" ++ acid_clip_vertex ++
    \\@fragment fn fs(@location(0) @interpolate(flat) color: vec4f) -> @location(0) vec4f { return color; }
;

/// The same cut by the fragment shader, which discards where an interpolated distance is negative; every device can.
pub const acid_clip_discard = "struct Out { @builtin(position) pos: vec4f, @location(0) @interpolate(flat) color: vec4f, @location(1) d: vec2f }\n" ++ acid_clip_vertex ++
    \\@fragment fn fs(@location(0) @interpolate(flat) color: vec4f, @location(1) d: vec2f) -> @location(0) vec4f {
    \\  if (d.x < 0.0 || d.y < 0.0) { discard; }
    \\  return color;
    \\}
;

/// The dual-source tile's colour and per-channel mask at a pixel: 0 or 1 in 4x4 checks, so every blend is exact in unorm8.
const acid_dual_common = prelude ++
    \\fn color() -> vec4f { return vec4f(0.8, 0.2, 0.6, 1.0); }
    \\fn mask(p: vec4f) -> vec4f {
    \\  let c = vec2u(p.xy) / 4u;
    \\  return vec4f(f32(c.x % 2u), f32(c.y % 2u), f32((c.x + c.y) % 2u), 1.0);
    \\}
    \\
;

/// The colour where the mask is set and the target elsewhere in one draw: the first source the masked colour, the second the
/// mask, blended as one times the first plus the target times one minus the second (`dual_source_blending`).
pub const acid_dual_source = "enable dual_source_blending;\n" ++ acid_dual_common ++
    \\struct FO { @location(0) @blend_src(0) color: vec4f, @location(0) @blend_src(1) mask: vec4f }
    \\@fragment fn fs(@builtin(position) p: vec4f) -> FO { return FO(color() * mask(p), mask(p)); }
;

/// The same in two draws, which every device can make: the target times one minus the mask, then plus the masked colour.
pub const acid_dual_two_draws = acid_dual_common ++
    \\@fragment fn fs_keep(@builtin(position) p: vec4f) -> @location(0) vec4f { return 1.0 - mask(p); }
    \\@fragment fn fs_add(@builtin(position) p: vec4f) -> @location(0) vec4f { return color() * mask(p); }
;

/// The binding arrays tile: quad `k` of a 4x4 grid (instance `k`), whose colour the variant reads from texel (0, 0) of texture `k`.
const acid_grid_vertex =
    \\struct Out { @builtin(position) pos: vec4f, @location(0) @interpolate(flat) k: u32 }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) k: u32) -> Out {
    \\  let x0 = -1.0 + 0.5 * f32(k % 4u);
    \\  let y0 = -1.0 + 0.5 * f32(k / 4u);
    \\  let x = select(x0, x0 + 0.5, i == 1u || i == 2u || i == 4u);
    \\  let y = select(y0, y0 + 0.5, i == 2u || i == 4u || i == 5u);
    \\  return Out(vec4f(x, y, 0.0, 1.0), k);
    \\}
    \\
;

/// Each quad's texture from a binding array of 16, at the instance's index, which differs within the draw (`binding_arrays`).
pub const acid_grid_array = "enable wgz_binding_arrays;\n@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 16>;\n" ++ acid_grid_vertex ++
    \\@fragment fn fs(@location(0) @interpolate(flat) k: u32) -> @location(0) vec4f { return textureLoad(t[k], vec2i(0), 0); }
;

/// The same with one texture, bound per draw, which every device can do.
pub const acid_grid_single = "@group(0) @binding(0) var t: texture_2d<f32>;\n" ++ acid_grid_vertex ++
    \\@fragment fn fs() -> @location(0) vec4f { return textureLoad(t, vec2i(0), 0); }
;

/// Doubles every word of a storage buffer.
pub const acid_compute =
    \\@group(0) @binding(0) var<storage, read_write> data: array<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) id: vec3u) { data[id.x] = data[id.x] * 2u; }
;

/// Writes `(x * 31 + y * 17) mod 256` / 255 into an `r8unorm` storage texture (the `native` scene's `r8_storage` tile).
pub const acid_r8_storage = storageWrite("r8unorm", "vec4f(f32((id.x * 31u + id.y * 17u) % 256u) / 255.0, 0.0, 0.0, 0.0)");

/// A triangle over the whole target at depth `instance_index / 4` (`occlusion_check.zig`): its first instance chooses how near it is.
pub const occlusion_depth =
    \\@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) i: u32) -> @builtin(position) vec4f {
    \\  let p = vec2f(f32((v << 1u) & 2u), f32(v & 2u)) * 2.0 - 1.0;
    \\  return vec4f(p, f32(i) * 0.25, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(1.0); }
;

/// Iterates a linear congruential generator 256 times per word of a storage buffer: work long enough to time (`timing_check.zig`).
pub const timing_busy =
    \\@group(0) @binding(0) var<storage, read_write> data: array<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) id: vec3u) {
    \\  var x = id.x;
    \\  for (var i = 0u; i < 256u; i++) { x = x * 1664525u + 1013904223u; }
    \\  data[id.x] = x;
    \\}
;

// A triangle over the lower-left half of the tile whose hypotenuse (x + y = -0.1) misses every pixel centre, so no
// implementation has a tie to break, and one covering everything.
const depth_shader = prelude ++
    \\struct VO { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs2(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> VO {
    \\  var lo = array<vec2f, 3>(vec2f(0.9, -1.0), vec2f(-1.0, 0.9), vec2f(-1.0, -1.0));
    \\  var hi = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\  var o: VO;
    \\  if (inst == 0u) { o.pos = vec4f(lo[i], NEAR_Z, 1.0); o.color = vec4f(1.0, 0.0, 0.0, 1.0); }
    \\  else { o.pos = vec4f(hi[i], FAR_Z, 1.0); o.color = vec4f(0.0, 0.0, 1.0, 1.0); }
    \\  return o;
    \\}
    \\@fragment fn fs2(v: VO) -> @location(0) vec4f { return v.color; }
;

fn depthShader(comptime near_z: []const u8, comptime far_z: []const u8) []const u8 {
    comptime {
        var s: []const u8 = depth_shader;
        s = replaceAll(s, "NEAR_Z", near_z);
        return replaceAll(s, "FAR_Z", far_z);
    }
}

fn replaceAll(comptime s: []const u8, comptime from: []const u8, comptime to: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var out: []const u8 = "";
        var i: usize = 0;
        while (i < s.len) {
            if (std.mem.startsWith(u8, s[i..], from)) {
                out = out ++ to;
                i += from.len;
            } else {
                out = out ++ s[i..][0..1];
                i += 1;
            }
        }
        return out;
    }
}

/// The two depth triangles with the near one at z 0.3 and the far one at z 0.7.
pub const acid_depth_near = depthShader("0.3", "0.7");
/// The same triangles for reversed Z: near at 0.7, far at 0.3.
pub const acid_depth_far = depthShader("0.7", "0.3");

/// Two triangles at one depth, for the stencil scene.
pub const acid_stencil = prelude ++
    \\@vertex fn vs2(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> @builtin(position) vec4f {
    \\  var lo = array<vec2f, 3>(vec2f(0.9, -1.0), vec2f(-1.0, 0.9), vec2f(-1.0, -1.0));
    \\  var hi = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\  if (inst == 0u) { return vec4f(lo[i], 0.5, 1.0); }
    \\  return vec4f(hi[i], 0.5, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(0.0, 1.0, 0.0, 1.0); }
;

/// A flat red fill.
pub const acid_flat = prelude ++
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(1.0, 0.0, 0.0, 1.0); }
;

/// Discards one pixel of each 2x2 quad, then colours the rest with `fwidth` of `x² / 128 + y² / 256`, whose derivatives are
/// the same coarse or fine (each depends on one axis), and its fraction.
pub const acid_discard = prelude ++
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let q = vec2u(p.xy);
    \\  if ((q.x & 1u) == 1u && (q.y & 1u) == 1u) { discard; }
    \\  let f = p.x * p.x / 128.0 + p.y * p.y / 256.0;
    \\  return vec4f(fwidth(f), fract(f), 0.25, 1.0);
    \\}
;

/// A vertical-gradient destination and a horizontal-gradient source with alpha, for the blend scene.
pub const acid_blend = prelude ++
    \\@fragment fn fs_dst(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let v = p.y / 32.0;
    \\  return vec4f(0.8 - 0.6 * v, 0.4, 0.2 + 0.6 * v, 0.8);
    \\}
    \\@fragment fn fs_src(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let u = p.x / 32.0;
    \\  return vec4f(u, 1.0 - u, 0.6, 0.2 + 0.7 * u);
    \\}
;

/// Samples a texture with one sampler.
pub const acid_sample = prelude ++
    \\@group(0) @binding(0) var t: texture_2d<f32>;
    \\@group(0) @binding(1) var s: sampler;
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f { return textureSample(t, s, p.xy / 32.0); }
;

/// Loads texels without a sampler (an unfilterable format).
pub const acid_load = prelude ++
    \\@group(0) @binding(0) var t: texture_2d<f32>;
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let v = textureLoad(t, vec2i(p.xy / 4.0), 0);
    \\  return vec4f(v.r, 1.0 - v.r, 0.0, 1.0);
    \\}
;

/// Samples with a repeating and a mirroring sampler side by side.
pub const acid_address = prelude ++
    \\@group(0) @binding(0) var t: texture_2d<f32>;
    \\@group(0) @binding(1) var repeat_s: sampler;
    \\@group(0) @binding(2) var mirror_s: sampler;
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let uv = p.xy / 32.0 * 3.0;
    \\  let a = textureSample(t, repeat_s, uv);
    \\  let b = textureSample(t, mirror_s, uv);
    \\  return select(a, b, p.x >= 16.0);
    \\}
;

/// Samples one mip level per column.
pub const acid_mip = prelude ++
    \\@group(0) @binding(0) var t: texture_2d<f32>;
    \\@group(0) @binding(1) var s: sampler;
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  return textureSampleLevel(t, s, fract(p.xy / 8.0), floor(p.x / 8.0));
    \\}
;

// ---------------------------------------------------------------- native tests (gpu_tests.zig, fault_tests.zig)

/// A red triangle over the lower-left half of the target.
pub const tri =
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    \\    var p = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    return vec4f(p[i], 0.0, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(1.0, 0.0, 0.0, 1.0); }
;

/// A full-screen triangle whose fragments with an odd `x` discard before they apply atomics to a storage buffer: `r[0]` counts
/// the fragments that run on, `r[1]` collects the parities of `x` they see (bit 0 for even, bit 1 for odd), `r[2]` is exchanged
/// to 9 and `r[3]` takes the greatest count `atomicAdd` returned plus one. A discarded fragment's atomics must not run, on the
/// Vulkan 1.1 path too.
pub const discard_atomics =
    \\@group(0) @binding(0) var<storage, read_write> r: array<atomic<u32>, 4>;
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    \\  var p = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\  return vec4f(p[i], 0.0, 1.0);
    \\}
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let x = u32(p.x);
    \\  if ((x & 1u) == 1u) { discard; }
    \\  let before = atomicAdd(&r[0], 1u);
    \\  atomicOr(&r[1], 1u << (x & 1u));
    \\  atomicExchange(&r[2], 9u);
    \\  atomicMax(&r[3], before + 1u);
    \\  return vec4f(1.0, 0.0, 0.0, 1.0);
    \\}
;

/// A vertex-buffer position and a uniform colour.
pub const uniform_color =
    \\struct U { color: vec4f }
    \\@group(0) @binding(0) var<uniform> u: U;
    \\@vertex fn vs(@location(0) p: vec2f) -> @builtin(position) vec4f { return vec4f(p, 0.0, 1.0); }
    \\@fragment fn fs() -> @location(0) vec4f { return u.color; }
;

/// `data[i] = data[i] * 2 + 1` over a storage buffer.
pub const compute_round_trip =
    \\@group(0) @binding(0) var<storage, read_write> data: array<u32>;
    \\@compute @workgroup_size(8) fn main(@builtin(global_invocation_id) id: vec3u) {
    \\    data[id.x] = data[id.x] * 2u + 1u;
    \\}
;

/// The synchronization built-ins. A workgroup of 64 sums its 64 words of `src` in workgroup memory, halving the active
/// invocations behind a `workgroupBarrier` each step, and every invocation gets the sum through `workgroupUniformLoad`. Then
/// invocation `i` writes `sum + i` to the first half of its workgroup's 128 words of `out` and, after `storageBarrier`, the word
/// invocation `63 - i` wrote plus one to the second half.
pub const workgroup_reduce =
    \\var<workgroup> partial: array<u32, 64>;
    \\var<workgroup> total: u32;
    \\@group(0) @binding(0) var<storage, read> src: array<u32>;
    \\@group(0) @binding(1) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\    partial[i] = src[g.x * 64u + i];
    \\    for (var stride = 32u; stride > 0u; stride = stride / 2u) {
    \\        workgroupBarrier();
    \\        if (i < stride) { partial[i] += partial[i + stride]; }
    \\    }
    \\    if (i == 0u) { total = partial[0]; }
    \\    let sum = workgroupUniformLoad(&total);
    \\    let base = g.x * 128u;
    \\    out[base + i] = sum + i;
    \\    storageBarrier();
    \\    textureBarrier();
    \\    if (sum > 0u) { out[base + 64u + i] = out[base + 63u - i] + 1u; }
    \\}
;

/// Each invocation sums the workgroup memory it will write before writing it, so `out` holds what that memory started as: zero
/// in WGSL. The writes leave non-zero memory behind for a later workgroup that reused it unzeroed.
pub const workgroup_zero =
    \\struct S { a: array<u32, 3>, v: vec2u }
    \\var<workgroup> w: array<S, 40>;
    \\var<workgroup> one: u32;
    \\@group(0) @binding(0) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(16) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\    var sum = 0u;
    \\    for (var k = i; k < 40u; k += 16u) { sum += w[k].a[0] + w[k].a[1] + w[k].a[2] + w[k].v.x + w[k].v.y; }
    \\    if (i == 0u) { sum += one; one = 11u; }
    \\    out[g.x * 16u + i] = sum;
    \\    for (var k = i; k < 40u; k += 16u) { w[k] = S(array<u32, 3>(k + 1u, 7u, 9u), vec2u(3u, 5u)); }
    \\}
;

/// Copies the floats of a uniform's two-row matrices, read whole, by a dynamic column and component, through an array and with the
/// whole struct, to a storage buffer in their order in the uniform (whose floats 6 and 7 are padding).
pub const uniform_narrow_matrices =
    \\struct U { v: vec2f, m: mat2x2f, @align(16) a: array<mat4x2f, 2>, k: mat3x2f, f: f32 }
    \\@group(0) @binding(0) var<uniform> u: U;
    \\@group(0) @binding(1) var<storage, read_write> out: array<f32, 29>;
    \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) zero: u32) {
    \\    let whole = u;
    \\    out[0] = whole.v.x;
    \\    out[1] = u.v.y;
    \\    let m = u.m;
    \\    out[2] = m[0].x;
    \\    out[3] = m[0][1u + zero];
    \\    out[4] = u.m[1u + zero].x;
    \\    out[5] = u.m[1][1u + zero];
    \\    for (var j = 0u; j < 2u; j++) {
    \\        for (var c = 0u; c < 4u; c++) {
    \\            out[6u + j * 8u + c * 2u] = u.a[j][c].x;
    \\            out[7u + j * 8u + c * 2u] = whole.a[j][c].y;
    \\        }
    \\    }
    \\    for (var c = 0u; c < 3u; c++) {
    \\        let col = u.k[c];
    \\        out[22u + c * 2u] = col.x;
    \\        out[23u + c * 2u] = col.y;
    \\    }
    \\    out[28] = whole.f;
    \\}
;

/// A compute shader writing `store` into a storage texture of WGSL texel format `format`.
fn storageWrite(comptime format: []const u8, comptime store: []const u8) []const u8 {
    return std.fmt.comptimePrint(
        \\@group(0) @binding(0) var out: texture_storage_2d<{s}, write>;
        \\@compute @workgroup_size(4, 4) fn main(@builtin(global_invocation_id) id: vec3u) {{
        \\    textureStore(out, vec2i(id.xy), {s});
        \\}}
    , .{ format, store });
}

/// Writes an `r32float` storage texture.
pub const storage_r32float = storageWrite("r32float", "vec4f(f32(id.x) + f32(id.y) * 100.0, 0.0, 0.0, 0.0)");
/// Writes an `r8unorm` storage texture.
pub const storage_r8unorm = storageWrite("r8unorm", "vec4f(f32(id.x) / 255.0, 0.0, 0.0, 0.0)");
/// Adds `(x, y, 1, 1) / 255` to each texel of a read-write `rgba8unorm` storage texture (`texture-formats-tier2`).
pub const storage_rgba8unorm_rw =
    \\@group(0) @binding(0) var t: texture_storage_2d<rgba8unorm, read_write>;
    \\@compute @workgroup_size(4, 4) fn main(@builtin(global_invocation_id) id: vec3u) {
    \\    let p = vec2i(id.xy);
    \\    textureStore(t, p, textureLoad(t, p) + vec4f(f32(id.x), f32(id.y), 1.0, 1.0) / 255.0);
    \\}
;

/// Writes `(x, y, 7, 255) / 255` to each texel of a `bgra8unorm` storage texture (`bgra8_unorm_storage`).
pub const storage_bgra8unorm = storageWrite("bgra8unorm", "vec4f(f32(id.x), f32(id.y), 7.0, 255.0) / 255.0");

/// Samples a 2D texture with its sampler at four points along `v = 0.5` (`u` 0.25, 0.375, 0.5 and 0.75) and writes the red
/// channels to words 0 to 3 of a storage buffer.
pub const sample_row =
    \\@group(0) @binding(0) var t: texture_2d<f32>;
    \\@group(0) @binding(1) var s: sampler;
    \\@group(0) @binding(2) var<storage, read_write> out: array<f32>;
    \\@compute @workgroup_size(1) fn main() {
    \\    out[0] = textureSampleLevel(t, s, vec2f(0.25, 0.5), 0.0).r;
    \\    out[1] = textureSampleLevel(t, s, vec2f(0.375, 0.5), 0.0).r;
    \\    out[2] = textureSampleLevel(t, s, vec2f(0.5, 0.5), 0.0).r;
    \\    out[3] = textureSampleLevel(t, s, vec2f(0.75, 0.5), 0.0).r;
    \\}
;

/// A full-screen triangle whose fragments are `(0.5, 1.5, -2, 3)`: values only a float target holds.
pub const fill_wide = prelude ++
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(0.5, 1.5, -2.0, 3.0); }
;

/// Reads element `i` of a binding array of four textures for invocation `i` of six, loaded and sampled with sampler `i % 2` of
/// two: element 3 is the last, so invocations 4 and 5 read it too (an index is clamped into the array).
pub const binding_array_read =
    \\enable wgz_binding_arrays;
    \\@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
    \\@group(0) @binding(4) var s: binding_array<sampler, 2>;
    \\@group(0) @binding(6) var<storage, read_write> out: array<vec4f, 12>;
    \\@compute @workgroup_size(6) fn main(@builtin(local_invocation_index) i: u32) {
    \\  out[i] = textureLoad(t[i], vec2i(0), 0);
    \\  out[6u + i] = textureSampleLevel(t[i], s[i % 2u], vec2f(0.5), 0.0);
    \\}
;

/// For invocation `i` of two, reads `In` element `i` (f16 values) and writes `Out` element `i`: `h` is `a * s + (b, -b)`; `out.h`
/// is `sqrt(b)` and the larger of `h.zw` and `s` tripled through f32, and `out.f` is `h.xyz` as f32 and `h.w` plus `i / 4` (u32 to
/// f16 to f32) (`shader_f16`).
pub const f16_compute =
    \\enable f16;
    \\struct In { a: vec4h, b: vec2h, s: f16 }
    \\struct Out { h: vec4h, f: vec4f }
    \\@group(0) @binding(0) var<storage, read> input: array<In, 2>;
    \\@group(0) @binding(1) var<storage, read_write> output: array<Out, 2>;
    \\@compute @workgroup_size(2) fn main(@builtin(local_invocation_index) i: u32) {
    \\  let x = input[i];
    \\  let h = x.a * x.s + vec4h(x.b, -x.b);
    \\  let scale = f16(f32(x.s) * 3.0);
    \\  output[i].h = vec4h(sqrt(x.b), max(h.zw, vec2h(scale)));
    \\  output[i].f = vec4f(vec3f(h.xyz), f32(h.w) + f32(f16(i)) * 0.25);
    \\}
;

/// f16 at a `@location` in every position (`shader_f16`): a vertex shader reading a `vec2h` position and a `vec2h` from an
/// attribute, writing an `f16` and a `vec2h` between the stages, and a fragment shader reading them (wgpu-native refuses an f16 colour output to an f32 target, so it writes an f32 one). The
/// attribute holds (0.2, 0.4), so the pixels are (0.2, 0.6, 0.8, 1) as unorm8: 51, 153, 204, 255.
pub const f16_locations =
    \\enable f16;
    \\struct Varyings { @builtin(position) pos: vec4f, @location(0) k: f16, @location(1) m: vec2h }
    \\@vertex fn vs(@location(0) p: vec2h, @location(1) c: vec2h) -> Varyings {
    \\  return Varyings(vec4f(vec2f(p), 0.0, 1.0), c.x, vec2h(c.x + c.y, c.y * 2h));
    \\}
    \\@fragment fn fs(@location(0) k: f16, @location(1) m: vec2h) -> @location(0) vec4f { return vec4f(vec4h(k, m, 1h)); }
;

/// A fragment shader whose colour is its pixel's quad neighbours' coordinates over 128: across x, across y and diagonally, with the
/// quad operations (`subgroups`); alpha is the largest of the subgroup's ones. The fallback computes the same from the coordinate,
/// since a pixel's quad neighbour is the pixel with the low bit of x, of y or of both flipped.
pub const acid_subgroup_quad = "enable subgroups;\n" ++ prelude ++
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  return vec4f(quadSwapX(p.x), quadSwapY(p.y), quadSwapDiagonal(p.x), subgroupMax(128.0)) / 128.0;
    \\}
;

/// The same without the extension.
pub const acid_subgroup_fallback = prelude ++
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let c = vec2u(p.xy);
    \\  return vec4f(f32(c.x ^ 1u) + 0.5, f32(c.y ^ 1u) + 0.5, f32(c.x ^ 1u) + 0.5, 128.0) / 128.0;
    \\}
;

/// For invocation `i` of 64, the subgroup's size and the invocation's lane in it, and the results of a reduction, the scans, the
/// vote, the ballot, the broadcast, the shuffles and a quad swap over values the test knows from `i` alone (`subgroups`).
pub const subgroup_compute =
    \\enable subgroups;
    \\struct Out { sid: u32, ss: u32, sum: u32, inclusive: u32, exclusive: u32, largest: u32, first: u32, xor1: u32, up1: u32, down1: u32, ballot: u32, all: u32, elect: u32, quad_x: u32 }
    \\@group(0) @binding(0) var<storage, read_write> out: array<Out, 64>;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32) {
    \\  var o: Out;
    \\  o.sid = sid;
    \\  o.ss = ss;
    \\  o.sum = subgroupAdd(i + 1u);
    \\  o.inclusive = subgroupInclusiveAdd(1u);
    \\  o.exclusive = subgroupExclusiveAdd(i + 1u);
    \\  o.largest = subgroupMax(i);
    \\  o.first = subgroupBroadcastFirst(i);
    \\  o.xor1 = subgroupShuffleXor(i, 1u);
    \\  o.up1 = subgroupShuffleUp(i, 1u);
    \\  o.down1 = subgroupShuffleDown(i, 1u);
    \\  o.ballot = subgroupBallot(sid % 2u == 0u).x;
    \\  o.all = select(0u, 1u, subgroupAll(sid < ss));
    \\  o.elect = select(0u, 1u, subgroupElect());
    \\  o.quad_x = quadSwapX(i);
    \\  out[i] = o;
    \\}
;

/// Two workgroups of 64 invocations, `n` the invocation's number among the 128: each applies every atomic function to its own word of
/// a storage buffer (`atomicCompareExchangeWeak` is won by exactly one invocation).
pub const atomics_storage =
    \\struct R { add: atomic<u32>, sub: atomic<u32>, umax: atomic<u32>, umin: atomic<u32>, or_: atomic<u32>, xor: atomic<u32>, and_: atomic<u32>, smax: atomic<i32>, smin: atomic<i32>, xchg: atomic<u32>, stored: atomic<u32> }
    \\@group(0) @binding(0) var<storage, read_write> r: R;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\  let n = g.x * 64u + i;
    \\  atomicAdd(&r.add, 1u);
    \\  atomicSub(&r.sub, 1u);
    \\  atomicMax(&r.umax, n);
    \\  atomicMin(&r.umin, n + 5u);
    \\  atomicOr(&r.or_, 1u << (n % 32u));
    \\  atomicXor(&r.xor, n);
    \\  atomicAnd(&r.and_, ~(1u << (n % 32u)));
    \\  atomicMax(&r.smax, i32(n) - 64);
    \\  atomicMin(&r.smin, i32(n) - 64);
    \\  atomicExchange(&r.xchg, n);
    \\  if (i == 2u) { atomicStore(&r.stored, 7u); }
    \\}
;

/// Two workgroups of 64: every invocation tries to put its number plus one in `slot`, which holds 0 until one wins and counts the
/// win in `winners`.
pub const atomics_compare_exchange =
    \\struct R { slot: atomic<u32>, winners: atomic<u32> }
    \\@group(0) @binding(0) var<storage, read_write> r: R;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\  if (atomicCompareExchangeWeak(&r.slot, 0u, g.x * 64u + i + 1u).exchanged) { atomicAdd(&r.winners, 1u); }
    \\}
;

/// Two workgroups of 64: every invocation adds 2 to a workgroup atomic, and after a barrier the first reads it with `atomicLoad` and
/// adds it to the buffer's `total`.
pub const atomics_workgroup =
    \\@group(0) @binding(0) var<storage, read_write> total: atomic<u32>;
    \\var<workgroup> w: atomic<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
    \\  atomicAdd(&w, 2u);
    \\  workgroupBarrier();
    \\  if (i == 0u) { atomicAdd(&total, atomicLoad(&w)); }
    \\}
;

/// Two workgroups of 64: every invocation adds 3 to a workgroup atomic, and `workgroupUniformLoad`'s atomic overload gives each the
/// sum, which the second invocation adds to the buffer's `total`.
pub const atomics_uniform_load =
    \\@group(0) @binding(0) var<storage, read_write> total: atomic<u32>;
    \\var<workgroup> w: atomic<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
    \\  atomicAdd(&w, 3u);
    \\  let u = workgroupUniformLoad(&w);
    \\  if (i == 1u) { atomicAdd(&total, u); }
    \\}
;

/// Writes its immediates, a vec3 and the scalar packed after it, to words 0 to 3 of a storage buffer.
pub const immediates_compute =
    \\requires immediate_address_space;
    \\struct P { v: vec3u, n: u32 }
    \\var<immediate> p: P;
    \\@group(0) @binding(0) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(1) fn main() { out[0] = p.v.x; out[1] = p.v.y; out[2] = p.v.z; out[3] = p.n; }
;

/// Writes an `r16unorm` storage texture, which a module may name only when it requires `texture_formats_tier1`.
pub const storage_r16unorm = "requires texture_formats_tier1;\n" ++ storageWrite("r16unorm", "vec4f(f32((id.x + id.y * 8u) * 1000u) / 65535.0, 0.0, 0.0, 0.0)");

/// Two instanced triangles at depths 0.3 (red) and 0.7 (blue), for the MSAA test.
pub const msaa =
    \\struct VO { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> VO {
    \\    // Instance 0: near (z 0.3), red, lower-left half. Instance 1: far (z 0.7), blue, covers everything.
    \\    var near = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    var far = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\    var o: VO;
    \\    if (inst == 0u) { o.pos = vec4f(near[i], 0.3, 1.0); o.color = vec4f(1.0, 0.0, 0.0, 1.0); }
    \\    else { o.pos = vec4f(far[i], 0.7, 1.0); o.color = vec4f(0.0, 0.0, 1.0, 1.0); }
    \\    return o;
    \\}
    \\@fragment fn fs(v: VO) -> @location(0) vec4f { return v.color; }
;

/// The same pair with the depths swapped, for reversed Z.
pub const reversed_z =
    \\struct VO { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> VO {
    \\    // Instance 0: nearer in reversed Z (z 0.7), red, lower-left half. Instance 1: farther (z 0.3), blue, covers everything.
    \\    var half = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    var all = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\    var o: VO;
    \\    if (inst == 0u) { o.pos = vec4f(half[i], 0.7, 1.0); o.color = vec4f(1.0, 0.0, 0.0, 1.0); }
    \\    else { o.pos = vec4f(all[i], 0.3, 1.0); o.color = vec4f(0.0, 0.0, 1.0, 1.0); }
    \\    return o;
    \\}
    \\@fragment fn fs(v: VO) -> @location(0) vec4f { return v.color; }
;

/// Two instanced triangles at one depth with a green fragment, for the stencil test.
pub const stencil =
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> @builtin(position) vec4f {
    \\    var half = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    var all = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\    if (inst == 0u) { return vec4f(half[i], 0.5, 1.0); }
    \\    return vec4f(all[i], 0.5, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(0.0, 1.0, 0.0, 1.0); }
;

/// One entry point of each stage, for the creation-fault tests.
pub const tiny =
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f { return vec4f(0.0, 0.0, 0.0, 1.0); }
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(1.0); }
    \\@compute @workgroup_size(1) fn cs() {}
;

/// Each vertex is a point on pixel (`vertex_index`, `instance_index`) of a 16 by 4 target, coloured `(vertex_index,
/// instance_index, 0, 255) / 255`: where a draw's counts and starts put it, read back.
pub const index_points =
    \\struct Out { @builtin(position) pos: vec4f, @location(0) @interpolate(flat) id: vec2u }
    \\@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) i: u32) -> Out {
    \\  return Out(vec4f((f32(v) + 0.5) / 8.0 - 1.0, 1.0 - (f32(i) + 0.5) / 2.0, 0.0, 1.0), vec2u(v, i));
    \\}
    \\@fragment fn fs(@location(0) @interpolate(flat) id: vec2u) -> @location(0) vec4f {
    \\  return vec4f(f32(id.x), f32(id.y), 0.0, 255.0) / 255.0;
    \\}
;

/// Writes the arguments of an indirect draw of 2 vertices from vertex 5, one instance, into words 0 to 3.
pub const indirect_args =
    \\@group(0) @binding(0) var<storage, read_write> args: array<u32>;
    \\@compute @workgroup_size(1) fn main() {
    \\  args[0] = 2u;
    \\  args[1] = 1u;
    \\  args[2] = 5u;
    \\  args[3] = 0u;
    \\}
;

/// Every workgroup (of one invocation) writes the dispatch's size to words 0 to 2 and 1 to word 4 plus its flat index.
pub const dispatch_size =
    \\@group(0) @binding(0) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(1) fn main(@builtin(workgroup_id) w: vec3u, @builtin(num_workgroups) n: vec3u) {
    \\  out[0] = n.x;
    \\  out[1] = n.y;
    \\  out[2] = n.z;
    \\  out[4u + w.x + w.y * n.x + w.z * n.x * n.y] = 1u;
    \\}
;

/// A pixel's colour from a 64-bit integer: the product of two 32-bit hashes of the coordinates plus the x coordinate in the high
/// word, then the xor with itself shifted right by 29 bits; the low and high words give the channels (`shader_int64`).
pub const acid_int64 = "enable wgz_shader_int64;\n" ++ prelude ++
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let c = vec2u(p.xy);
    \\  let a = u64(c.x * 2654435761u + 12345u) * u64(c.y * 40503u + 7u) + (u64(c.x) << 36u);
    \\  let h = a ^ (a >> 29u);
    \\  let lo = u32(h);
    \\  let hi = u32(h >> 32u);
    \\  return vec4f(f32(lo & 255u), f32((lo >> 8u) & 255u), f32(hi & 255u), 255.0) / 255.0;
    \\}
;

/// The same colour from 32-bit integers: the product by 16-bit limbs, the sum by carrying, the shift and xor by words.
pub const acid_int64_fallback = prelude ++
    \\fn mul32(x: u32, y: u32) -> vec2u {
    \\  let xl = x & 0xffffu;
    \\  let xh = x >> 16u;
    \\  let yl = y & 0xffffu;
    \\  let yh = y >> 16u;
    \\  let ll = xl * yl;
    \\  let lh = xl * yh;
    \\  let hl = xh * yl;
    \\  let hh = xh * yh;
    \\  let mid = (ll >> 16u) + (lh & 0xffffu) + (hl & 0xffffu);
    \\  return vec2u((ll & 0xffffu) | (mid << 16u), hh + (lh >> 16u) + (hl >> 16u) + (mid >> 16u));
    \\}
    \\@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    \\  let c = vec2u(p.xy);
    \\  let m = mul32(c.x * 2654435761u + 12345u, c.y * 40503u + 7u);
    \\  let hi_sum = m.y + (c.x << 4u);
    \\  let a = vec2u(m.x, hi_sum);
    \\  let h = vec2u(a.x ^ ((a.x >> 29u) | (a.y << 3u)), a.y ^ (a.y >> 29u));
    \\  return vec4f(f32(h.x & 255u), f32((h.x >> 8u) & 255u), f32(h.y & 255u), 255.0) / 255.0;
    \\}
;

/// For invocation `i` of 2, reads `In` element `i` (64-bit integers) and the uniform `k`, and writes `Out` element `i`: the sum, product
/// (plus `k.m`), quotient, remainder, a rotation left, an arithmetic shift right, a negation (plus `k.d`), the product of the two
/// halves, the comparisons, the words, the words extended and an `f32` of both (`shader_int64`).
pub const int64_compute =
    \\enable wgz_shader_int64;
    \\struct In { a: u64, b: i64, c: vec2<u64>, s: u32 }
    \\struct Out { sum: u64, prod: u64, quo: u64, rem: u64, rot: u64, sar: i64, neg: i64, halves: u64, cmp: u32, words: vec2u, back: vec2<i64>, f: f32 }
    \\struct K { m: u64, d: i64 }
    \\@group(0) @binding(0) var<storage, read> input: array<In, 2>;
    \\@group(0) @binding(1) var<storage, read_write> output: array<Out, 2>;
    \\@group(0) @binding(2) var<uniform> k: K;
    \\@compute @workgroup_size(2) fn main(@builtin(local_invocation_index) i: u32) {
    \\  let x = input[i];
    \\  var o: Out;
    \\  let d = x.c.x | 1lu;
    \\  o.sum = x.a + x.c.x;
    \\  o.prod = x.a * x.c.y + k.m;
    \\  o.quo = x.a / d;
    \\  o.rem = x.a % d;
    \\  o.rot = (x.a << x.s) | (x.a >> (64u - x.s));
    \\  o.sar = x.b >> x.s;
    \\  o.neg = -x.b + i64(x.s) + k.d;
    \\  o.halves = u64(u32(x.a)) * u64(u32(x.a >> 32u));
    \\  o.cmp = u32(x.a < x.c.x) | (u32(x.b < 0li) << 1u) | (u32(max(x.a, x.c.x) == x.a) << 2u) | (u32(abs(x.b) > 5li) << 3u) | (u32(clamp(x.b, -3li, 3li) == 3li) << 4u);
    \\  o.words = vec2u(u32(x.a), u32(x.a >> 32u));
    \\  o.back = vec2<i64>(i64(o.words.x), i64(i32(o.words.y)));
    \\  o.f = f32(x.b) + f32(x.a);
    \\  output[i] = o;
    \\}
;

/// Two workgroups of 64 invocations, `n` the invocation's number among the 128: each applies every atomic function on a 64-bit integer
/// to its own word of a storage buffer, with operands beyond 32 bits (`atomicCompareExchangeWeak` is won by exactly one invocation).
pub const int64_atomics_storage =
    \\enable wgz_shader_int64, wgz_shader_int64_atomics;
    \\struct R { add: atomic<u64>, sub: atomic<u64>, umax: atomic<u64>, umin: atomic<u64>, or_: atomic<u64>, xor: atomic<u64>, and_: atomic<u64>, smax: atomic<i64>, smin: atomic<i64>, xchg: atomic<u64>, stored: atomic<u64>, signed_add: atomic<i64> }
    \\@group(0) @binding(0) var<storage, read_write> r: R;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\  let n = u64(g.x * 64u + i);
    \\  let big = 1lu << 40u;
    \\  let bit = 1lu << (u32(n) % 64u);
    \\  atomicAdd(&r.add, big + 1lu);
    \\  atomicSub(&r.sub, 3lu);
    \\  atomicMax(&r.umax, big + n);
    \\  atomicMin(&r.umin, big + n + 5lu);
    \\  atomicOr(&r.or_, bit);
    \\  atomicXor(&r.xor, (n << 32u) | n);
    \\  atomicAnd(&r.and_, ~bit);
    \\  atomicMax(&r.smax, i64(n) - 64li);
    \\  atomicMin(&r.smin, i64(n) - 64li - i64(big));
    \\  atomicExchange(&r.xchg, big | n);
    \\  atomicAdd(&r.signed_add, i64(n) - 64li);
    \\  if (i == 2u) { atomicStore(&r.stored, big + 7lu); }
    \\}
;

/// Two workgroups of 64: every invocation tries to put its number plus one in `slot`, which holds 0 until one wins and counts the
/// win in `winners`; the number is shifted beyond 32 bits.
pub const int64_atomics_compare_exchange =
    \\enable wgz_shader_int64, wgz_shader_int64_atomics;
    \\struct R { slot: atomic<u64>, winners: atomic<u64> }
    \\@group(0) @binding(0) var<storage, read_write> r: R;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\  if (atomicCompareExchangeWeak(&r.slot, 0lu, (u64(g.x * 64u + i) + 1lu) << 33u).exchanged) { atomicAdd(&r.winners, 1lu); }
    \\}
;

/// Two workgroups of 64: every invocation adds 2 to the power 33 to a workgroup atomic, and after a barrier the first reads it with
/// `atomicLoad` and adds it to the buffer's `total`.
pub const int64_atomics_workgroup =
    \\enable wgz_shader_int64, wgz_shader_int64_atomics;
    \\@group(0) @binding(0) var<storage, read_write> total: atomic<u64>;
    \\var<workgroup> w: atomic<u64>;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
    \\  atomicAdd(&w, 1lu << 33u);
    \\  workgroupBarrier();
    \\  if (i == 0u) { atomicAdd(&total, atomicLoad(&w)); }
    \\}
;
