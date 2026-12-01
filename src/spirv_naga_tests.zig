//! The emitted SPIR-V of every accept case, checked by naga's SPIR-V front end (docs/design/spirv-emitter.md, "Execution testing").
//!
//! wgpu-native's `wgpuDeviceCreateShaderModule` takes a chained `WGPUShaderSourceSPIRV`, parses the words with naga's SPIR-V front
//! end (strict capabilities), and runs naga's validator over the result, so a module naga accepts is well formed by an independent
//! reading of the spec. It is the validator until SPIRV-Tools is built from source (slice 1): the hook for spirv-val is `check`
//! below, which is where `spirv_tools.validate(words)` joins the verdict.
//!
//! Every accept case (and corpus file) is compiled and emitted, then:
//! - a module with a `discard` is excluded, by name, because naga's SPIR-V front end lacks `SPV_EXT_demote_to_helper_invocation`
//!   (the string is absent from `libwgpu_native.a`); once the emitter writes `discard` (slice 4) the assertion that naga refuses
//!   the extension replaces the exclusion, and goes red when a wgpu-native bump adds it;
//! - a module the emitter cannot write yet (`error.NotYetEmitted`) is counted and named in the summary;
//! - any other module must be accepted.
//! The whole file is skipped for the Zig port, which has no SPIR-V front end of its own to ask.
const std = @import("std");
const cases = @import("wgsl_cases");
const wgsl = @import("port/wgsl/wgsl.zig");
const gpu = @import("gpu.zig");
const spirv = wgsl.spirv;

const c = gpu.c;

/// Every uncaptured device error since the last reset, one per line.
const Errors = struct {
    text: std.ArrayList(u8) = .empty,
    /// What `Rig.check` allocates, freed with the rig.
    scratch: std.heap.ArenaAllocator = .init(std.testing.allocator),

    fn onError(kind: gpu.ErrorType, message: []const u8, ctx: ?*anyopaque) void {
        _ = kind;
        const self: *Errors = @ptrCast(@alignCast(ctx.?));
        if (self.text.items.len != 0) self.text.append(std.testing.allocator, '\n') catch return;
        self.text.appendSlice(std.testing.allocator, message) catch return;
    }
};

/// A device on the software adapter, with an error sink.
const Rig = struct {
    errors: Errors = .{},
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,

    fn init(rig: *Rig) !void {
        rig.errors = .{};
        rig.instance = try gpu.Instance.init();
        rig.adapter = rig.instance.requestAdapter(.{ .force_fallback_adapter = true }) catch try rig.instance.requestAdapter(.{});
        rig.device = try rig.adapter.requestDevice(rig.instance, .{ .label = "spirv-naga", .on_error = Errors.onError, .on_error_ctx = &rig.errors });
    }

    fn deinit(rig: *Rig) void {
        rig.device.deinit();
        rig.adapter.deinit();
        rig.instance.deinit();
        rig.errors.text.deinit(std.testing.allocator);
        rig.errors.scratch.deinit();
    }

    /// Creates a shader module from `words`; the text naga reported when it refuses them, null when it accepts.
    fn createModule(rig: *Rig, words: []const u32) ?[]const u8 {
        rig.errors.text.clearRetainingCapacity();
        var source: c.WGPUShaderSourceSPIRV = .{
            .chain = .{ .next = null, .sType = c.WGPUSType_ShaderSourceSPIRV },
            .codeSize = @intCast(words.len),
            .code = words.ptr,
        };
        const desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &source.chain };
        const handle = c.wgpuDeviceCreateShaderModule(rig.device.handle, &desc);
        _ = rig.device.poll(true);
        if (handle != null) c.wgpuShaderModuleRelease(handle);
        if (handle != null and rig.errors.text.items.len == 0) return null;
        return if (rig.errors.text.items.len != 0) rig.errors.text.items else "createShaderModule failed";
    }

    /// The verdicts on `words`: `spirv.check.memory` first, because naga rebuilds types from the operands and accepts result types
    /// that disagree with them, then naga's. Slice 1 adds spirv-val's here (`spirv_tools.validate(words)`).
    fn check(rig: *Rig, words: []const u32) ?[]const u8 {
        if (spirv.check.memoryOf(rig.errors.scratch.allocator(), words) catch |e| @errorName(e)) |why| return why;
        return rig.createModule(words);
    }
};

/// Whether a function of `m` contains a `discard`.
fn hasDiscard(m: *const wgsl.ir.Module) bool {
    for (m.functions) |f| {
        for (f.insts) |in| {
            if (in.op == .discard) return true;
        }
    }
    return false;
}

/// Cases whose SPIR-V naga's front end refuses although it follows the spec, with what naga says. Never worked around in the
/// emitter. The check that naga still refuses them goes red when a wgpu-native bump fixes it.
const naga_refuses = [_]struct { case: []const u8, message: []const u8, reason: []const u8 }{
    .{
        .case = "interface/accept_all_builtins",
        .message = "Initializer doesn't match the variable type",
        .reason = "SampleMask, an array of one u32 in SPIR-V as the spec requires (Tint writes the same): naga's validator wants its own built-in type, u32, for an input, and its SPIR-V front end keeps the array's zero initializer on an output it retyped",
    },
};

/// What the cases came to.
const Tally = struct {
    accepted: usize = 0,
    not_yet: usize = 0,
    no_ir: usize = 0,
    failed: usize = 0,
    excluded: std.ArrayList([]const u8) = .empty,
    known_refused: std.ArrayList([]const u8) = .empty,

    fn deinit(t: *Tally) void {
        for (t.excluded.items) |name| std.testing.allocator.free(name);
        t.excluded.deinit(std.testing.allocator);
        t.known_refused.deinit(std.testing.allocator);
    }
};

test "naga accepts the SPIR-V of every accept case the emitter can write" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var tally: Tally = .{};
    defer tally.deinit();
    for (cases.all) |case| {
        const h = try wgsl.case.parseHeader(case.text);
        if (!case.live or h.expect != .accept) continue;
        try one(&rig, &tally, case.phase, case.name, case.text);
    }
    for (cases.corpus) |case| try one(&rig, &tally, "corpus", case.name, case.text);
    std.debug.print("spirv/naga: {d} accepted, {d} not emitted yet, {d} without IR, {d} refused by naga as listed, {d} excluded (discard: naga lacks SPV_EXT_demote_to_helper_invocation):", .{ tally.accepted, tally.not_yet, tally.no_ir, tally.known_refused.items.len, tally.excluded.items.len });
    for (tally.excluded.items) |name| std.debug.print(" {s}", .{name});
    std.debug.print("\n", .{});
    try std.testing.expectEqual(@as(usize, 0), tally.failed);
    try std.testing.expectEqual(naga_refuses.len, tally.known_refused.items.len);
    try std.testing.expect(tally.accepted > 0);
}

/// Compiles, emits and checks one case, counting it in `tally`.
fn one(rig: *Rig, tally: *Tally, phase: []const u8, name: []const u8, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const result = try wgsl.compile(arena.allocator(), .{ .path = name, .text = text });
    const module = result.module orelse {
        tally.no_ir += 1;
        return;
    };
    const label = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ phase, name });
    if (hasDiscard(&module)) return tally.excluded.append(std.testing.allocator, label);
    defer std.testing.allocator.free(label);
    const out = spirv.emit(arena.allocator(), &module, .{}) catch |e| switch (e) {
        error.NotYetEmitted => {
            tally.not_yet += 1;
            return;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    const refusal = rig.check(out.words);
    for (naga_refuses) |known| {
        if (!std.mem.eql(u8, known.case, label)) continue;
        if (refusal != null and std.mem.indexOf(u8, refusal.?, known.message) != null) {
            try tally.known_refused.append(std.testing.allocator, known.case);
        } else std.debug.print("{s}: naga was expected to refuse ({s}) and said: {?s}\n", .{ label, known.reason, refusal });
        return;
    }
    if (refusal) |why| {
        std.debug.print("{s}: the SPIR-V is refused: {s}\n", .{ label, why });
        tally.failed += 1;
        return;
    }
    tally.accepted += 1;
}

/// Programs the accept cases do not reach: the layouts, handles, constants and IO the emitter writes, each of which naga must take.
const samples = [_]struct { name: []const u8, text: []const u8 }{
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
};

test "naga accepts the SPIR-V of programs that exercise layouts, handles, constants and IO" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var failed: usize = 0;
    for (samples) |sample| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const result = try wgsl.compile(arena.allocator(), .{ .path = sample.name, .text = sample.text });
        const module = result.module orelse {
            std.debug.print("{s}: does not compile\n", .{sample.name});
            failed += 1;
            continue;
        };
        const out = try spirv.emit(arena.allocator(), &module, .{});
        if (rig.check(out.words)) |why| {
            std.debug.print("{s}: the SPIR-V is refused: {s}\n", .{ sample.name, why });
            failed += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "naga refuses the zero initializer of a workgroup variable" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // Vulkan needs the OpConstantNull initializer (shaderZeroInitializeWorkgroupMemory) for WGSL's zero-initialized workgroup memory;
    // naga's IR has no initializer on that address space, so a module with a workgroup variable cannot take the naga route.
    const text = "var<workgroup> w: array<u32, 4>;\n@compute @workgroup_size(1) fn main() { w[1] = 5u; }";
    const result = try wgsl.compile(arena.allocator(), .{ .path = "w.wgsl", .text = text });
    const why = rig.check((try spirv.emit(arena.allocator(), &result.module.?, .{})).words).?;
    try std.testing.expect(std.mem.indexOf(u8, why, "Initializer can't be used with address space WorkGroup") != null);
}

test "naga refuses the SampleMask array, input and output" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const input = try wgsl.compile(arena.allocator(), .{ .path = "i.wgsl", .text = "@fragment fn fs(@builtin(sample_mask) m: u32) {}" });
    const why_input = rig.check((try spirv.emit(arena.allocator(), &input.module.?, .{})).words).?;
    try std.testing.expect(std.mem.indexOf(u8, why_input, "Built-in type for SampleMask is invalid") != null);
    const output = try wgsl.compile(arena.allocator(), .{ .path = "o.wgsl", .text = "@fragment fn fs() -> @builtin(sample_mask) u32 { return 1u; }" });
    const why_output = rig.check((try spirv.emit(arena.allocator(), &output.module.?, .{})).words).?;
    try std.testing.expect(std.mem.indexOf(u8, why_output, naga_refuses[0].message) != null);
}

test "naga refuses words that are not a module, with its message" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const why = rig.check(&.{ 0x07230203, 0x00010300, 0, 1, 0, 0xdeadbeef }).?;
    try std.testing.expect(why.len > 0);
    // A valid empty module passes.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var result = try wgsl.compile(arena.allocator(), .{ .path = "e.wgsl", .text = "@compute @workgroup_size(1) fn main() {}" });
    const out = try spirv.emit(arena.allocator(), &result.module.?, .{});
    try std.testing.expect(rig.check(out.words) == null);
}
