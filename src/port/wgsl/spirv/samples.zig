//! Programs the accept cases do not reach: the layouts, handles, constants, IO and spills the emitter writes. The naga runner
//! (`src/spirv_naga_tests.zig`) checks that naga takes each one, and `golden/samples.spvasm` pins what they emit.
const ir = @import("../ir.zig");

/// A named program.
pub const Sample = struct {
    name: []const u8,
    text: []const u8,
    /// Apply `unclamp` before emitting.
    unclamp: bool = false,
};

/// Every sample.
pub const all = [_]Sample{
    .{ .name = "uniform layouts", .text =
    \\struct U { v: f32, m: mat2x2f, n: mat3x3f, a: array<mat2x2f, 2>, w: vec3f }
    \\@group(0) @binding(0) var<uniform> u: U;
    \\@compute @workgroup_size(1) fn main() { var x = u; }
    },
    .{ .name = "storage buffers, wrapped and struct roots, read and read_write", .text =
    \\struct S { a: array<f32, 2>, b: f32 }
    \\struct R { x: array<vec4f> }
    \\@group(0) @binding(0) var<storage, read_write> src: S;
    \\@group(0) @binding(1) var<storage, read_write> dst: S;
    \\@group(0) @binding(2) var<storage, read> r: R;
    \\@group(0) @binding(3) var<storage, read_write> w: array<u32>;
    \\@group(0) @binding(4) var<uniform> uv: vec4f;
    \\var<private> pv: S;
    \\fn take(s: S) -> S { return s; }
    \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
    \\  dst = src; pv = src; src = pv; dst = take(src);
    \\  var l = r.x[1]; w[i] = 3u; w[0] = bitcast_free(uv);
    \\}
    \\fn bitcast_free(v: vec4f) -> u32 { return 1u; }
    },
    .{ .name = "private variables, constants of every type", .text =
    \\var<private> t: bool = true;
    \\var<private> i: i32 = -5;
    \\var<private> v: vec3<u32> = vec3<u32>(1u, 2u, 3u);
    \\var<private> m: mat2x3f = mat2x3f(1, 2, 3, 4, 5, 6);
    \\var<private> a: array<i32, 3> = array<i32, 3>(1, 2, 3);
    \\var<private> z: array<f32, 100>;
    \\@compute @workgroup_size(2, 2) fn main() { t = true; i = i; v = v; m = m; a = a; z = z; }
    },
    .{ .name = "texture and sampler handles passed on", .text =
    \\@group(0) @binding(0) var s: sampler;
    \\@group(0) @binding(1) var t: texture_2d<f32>;
    \\@group(0) @binding(2) var ti: texture_2d<i32>;
    \\@group(0) @binding(3) var st: texture_storage_2d<r32float, write>;
    \\@group(0) @binding(4) var sr: texture_storage_2d<rgba8unorm, read>;
    \\@group(0) @binding(5) var sw: texture_storage_2d<rgba32uint, read_write>;
    \\fn take(a: sampler, b: texture_2d<f32>, c: texture_2d<i32>) {}
    \\@compute @workgroup_size(1) fn main() { take(s, t, ti); }
    },
    .{ .name = "interpolation, invariant and builtins of a vertex and a fragment shader", .text =
    \\struct V {
    \\  @builtin(position) @invariant p: vec4f,
    \\  @location(0) @interpolate(linear, centroid) a: f32,
    \\  @location(1) @interpolate(perspective, sample) b: f32,
    \\  @location(2) @interpolate(flat) c: u32,
    \\  @location(3) d: vec2f,
    \\}
    \\@vertex fn vs(@location(0) i: u32, @builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> V { var o: V; return o; }
    \\@fragment fn fs(v: V, @builtin(front_facing) ff: bool, @builtin(sample_index) si: u32) -> @location(0) vec4f { return vec4f(); }
    },
    .{ .name = "frag_depth and compute builtins", .text =
    \\@fragment fn fs() -> @builtin(frag_depth) f32 { return 0.5; }
    \\@compute @workgroup_size(4, 2) fn main(@builtin(local_invocation_id) a: vec3u, @builtin(global_invocation_id) c: vec3u, @builtin(workgroup_id) d: vec3u, @builtin(num_workgroups) f: vec3u) {}
    },
    .{ .name = "spills of array and matrix values, one loaded from a buffer", .unclamp = true, .text =
    \\fn pick(a: array<vec2f, 3>, i: u32) -> vec2f { return a[i]; }
    \\fn column(m: mat2x2f, i: u32) -> vec2f { return m[i]; }
    \\@group(0) @binding(0) var<uniform> u: array<vec4f, 2>;
    \\fn fromBuffer(i: u32) -> vec4f { let v = u; return v[i]; }
    \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
    \\  var a = pick(array<vec2f, 3>(), i);
    \\  var b = column(mat2x2f(), i);
    \\  var c = fromBuffer(i);
    \\}
    },
};

/// Replaces every `min` builtin of `m` with its first operand. A spill's index is always clamped with `min`, which slice 3
/// emits; without the clamp a module with a spill emits in slice 2. The result fails `ir_verify` for the missing clamp only,
/// which the emitter does not read. Only for samples whose `min`s are all such clamps.
pub fn unclamp(m: *ir.Module) void {
    for (m.functions) |f| {
        const insts = @constCast(f.insts);
        for (insts) |*i| {
            if (i.op == .builtin and i.op.builtin.fn_ == .min) i.op = insts[i.op.builtin.args[0]].op;
        }
    }
}
