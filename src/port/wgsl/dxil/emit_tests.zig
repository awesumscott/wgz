//! Tests of the DXIL emitter: facts about its output for each lowering, read back through `decode.zig` and checked with
//! `check.zig`. DXC's validator judges the same output in `dxil_val_tests.zig`; the goldens show it whole.
const std = @import("std");
const cases = @import("wgsl_cases");
const wgsl = @import("../wgsl.zig");
const emit = @import("emit.zig");
const container = @import("container.zig");
const decode = @import("decode.zig");
const check = @import("check.zig");
const text = @import("text.zig");
const llvm = @import("llvm.zig");

const Allocator = std.mem.Allocator;

/// An emitted entry point: its container's parts and its module, decoded and checked.
const Emitted = struct {
    bytes: []const u8,
    parts: container.Container,
    module: llvm.Module,
    listing: []const u8,
};

/// Emits `src` (every function, for a module without entry points) and decodes and checks each container.
fn emitAll(a: Allocator, src: []const u8) ![]Emitted {
    const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = src });
    const module = result.module orelse {
        std.debug.print("{s}\n", .{result.diagnostics[0].message});
        return error.TestUnexpectedResult;
    };
    const out = try emit.emit(a, &module, .{ .every_function = true });
    const list = try a.alloc(Emitted, out.entries.len);
    for (out.entries, list) |entry, *e| {
        const c = try container.parse(a, entry.bytes);
        const m = try decode.decode(a, (try container.parseProgram(c.part("DXIL").?)).bitcode);
        try check.expectValid(a, entry.name, &m);
        e.* = .{ .bytes = entry.bytes, .parts = c, .module = m, .listing = try text.listing(a, &m) };
    }
    return list;
}

/// The one entry point of `src`.
fn emitOne(a: Allocator, src: []const u8) !Emitted {
    const list = try emitAll(a, src);
    try std.testing.expectEqual(@as(usize, 1), list.len);
    return list[0];
}

/// Fails unless every line is in `listing`, printing the listing.
fn expectLines(listing: []const u8, lines: []const []const u8) !void {
    for (lines) |line| if (std.mem.indexOf(u8, listing, line) == null) {
        std.debug.print("{s}\nhas no line {s}\n", .{ listing, line });
        return error.TestUnexpectedResult;
    };
}

/// Fails if any of `lines` is in `listing`.
fn expectNoLines(listing: []const u8, lines: []const []const u8) !void {
    for (lines) |line| if (std.mem.indexOf(u8, listing, line) != null) {
        std.debug.print("{s}\nhas the line {s}\n", .{ listing, line });
        return error.TestUnexpectedResult;
    };
}

fn occurrences(listing: []const u8, needle: []const u8) usize {
    return std.mem.count(u8, listing, needle);
}

test "an empty compute shader is the hand-built sample's container in all but its DXIL part" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(), "@compute @workgroup_size(1) fn main() {}");
    const sample = try container.parse(arena.allocator(), container.dxc_fixtures[0].bytes);
    for ([_]*const [4]u8{ "SFI0", "ISG1", "OSG1", "PSV0" }) |code| try std.testing.expectEqualSlices(u8, sample.part(code).?, e.parts.part(code).?);
    try std.testing.expectEqualSlices(u8, &container.digest(e.bytes), &e.parts.digest);
    try expectLines(e.listing, &.{ "define void @main() {\nbb0:\n  ret void\n}", "!dx.entryPoints = !{!13}", "!9 = !{!0, !0, !0}", "!13 = !{!11, !12, null, null, !10}" });
}

/// The signature elements of `PSV0`, 16 bytes each, inputs first: after the runtime info, the resource count (no resources), the
/// string table and the semantic index table.
fn psvElements(e: Emitted) []const u8 {
    const p = e.parts.part("PSV0").?;
    var at: usize = 4 + 60 + 4;
    at += 4 + std.mem.readInt(u32, p[at..][0..4], .little);
    at += 4 + 4 * @as(usize, std.mem.readInt(u32, p[at..][0..4], .little));
    return p[at + 4 ..];
}

/// The bytes of the `PSV0` runtime info from field offset `at`.
fn psvInfo(e: Emitted, at: usize) []const u8 {
    return e.parts.part("PSV0").?[4 + at ..];
}

test "locals and private variables without arrays are SSA values: phis where control flow joins, no memory" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\var<private> seed: u32 = 7u;
        \\fn next() -> u32 { seed = seed * 3u + 1u; return seed; }
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
        \\    var total = vec2u(0u, seed);
        \\    for (var k = 0u; k < i; k++) { total.x += next(); }
        \\}
    );
    try expectNoLines(e.listing, &.{ "alloca", "load ", "store " });
    try expectLines(e.listing, &.{ "phi i32 [ 0, bb0 ]", "phi i32 [ 7, bb0 ]", "mul i32 ", "icmp ult i32 " });
}

test "every call is inlined: the module defines the entry point only, and early returns join at the call's end" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\fn pick(c: bool, a: f32) -> f32 { if (c) { return a; } return -a; }
        \\@fragment fn fs(@location(0) x: f32) -> @location(0) vec4f { return vec4f(pick(x > 0.0, x), pick(x < 1.0, 2.0), 0.0, 1.0); }
    );
    var defined: usize = 0;
    for (e.module.functions.items) |f| defined += @intFromBool(f.body != null);
    try std.testing.expectEqual(@as(usize, 1), defined);
    try expectLines(e.listing, &.{ "fsub float -0, %0", "phi float [ %0, bb1 ], [ %", "phi float [ 2, bb" });
}

test "an array local is memory: an alloca per leaf, element strides per leaf, bools as i32" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\struct S { a: f32, b: vec3f, c: bool }
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
        \\    var xs: array<S, 4>;
        \\    xs[i % 4u].b.y = 2.0;
        \\    xs[1].c = true;
        \\    let v = xs[i % 4u];
        \\}
    );
    try expectLines(e.listing, &.{
        "alloca [4 x float], align 4",
        "alloca [12 x float], align 4",
        "alloca [4 x i32], align 4",
        // Element i % 4 of leaf `b`, three floats per element, then component y.
        "mul i32 %",
        "getelementptr [12 x float], [12 x float]* %1, i32 0, i32 %",
        // A bool is stored as 1 or 0 and read back with a comparison.
        "store i32 1, i32* %",
        "icmp ne i32 %",
    });
}

test "a dynamic index into an SSA vector or matrix selects among the components" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\@fragment fn fs(@location(0) @interpolate(flat) i: u32) -> @location(0) vec4f {
        \\    var v = vec4f(1.0, 2.0, 3.0, 4.0);
        \\    v[i % 4u] = 9.0;
        \\    var m = mat2x2f(1.0, 2.0, 3.0, 4.0);
        \\    m[i % 2u][(i + 1u) % 2u] = 5.0;
        \\    return vec4f(v[(i + 2u) % 4u], m[1].y, m[0][i % 2u], 0.0);
        \\}
    );
    try expectNoLines(e.listing, &.{"alloca"});
    try expectLines(e.listing, &.{ "select i1 %", "icmp eq i32 %", ", float 9, float 1", ", float 9, float 4" });
}

test "workgroup variables are group-shared globals, zeroed by the first invocation before a barrier, and counted in PSV0" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\struct P { v: vec2f, n: array<u32, 3> }
        \\var<workgroup> w: array<P, 2>;
        \\var<workgroup> flag: bool;
        \\@compute @workgroup_size(8, 2, 1) fn main(@builtin(local_invocation_id) l: vec3u) { w[l.x % 2u].n[l.y % 3u] = 1u; flag = true; }
    );
    try expectLines(e.listing, &.{
        "@w.0 = external addrspace(3) global [4 x float], align 4",
        "@w.1 = external addrspace(3) global [6 x i32], align 4",
        "@flag = external addrspace(3) global i32, align 4",
        "call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)",
        "call void @dx.op.barrier(i32 80, i32 9)",
        "call i32 @dx.op.threadIdInGroup.i32(i32 95, i32 1)",
        "store i32 1, i32 addrspace(3)* @flag",
        "declare void @dx.op.barrier(i32, i32) #1",
        "attributes #1 = { noduplicate nounwind }",
    });
    // (4 + 6 + 1) words of group-shared memory, and the workgroup size.
    try std.testing.expectEqual(@as(u32, 44), std.mem.readInt(u32, psvInfo(e, 52)[0..4], .little));
    try std.testing.expectEqual(@as(u32, 8), std.mem.readInt(u32, psvInfo(e, 36)[0..4], .little));
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, psvInfo(e, 40)[0..4], .little));
}

test "compute built-ins are dx.op calls and the shader has no signature" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(), "@compute @workgroup_size(1) fn main(@builtin(global_invocation_id) g: vec3u, @builtin(workgroup_id) w: vec3u, @builtin(local_invocation_index) i: u32) { let x = g.z + w.x + i; }");
    try expectLines(e.listing, &.{ "@dx.op.threadId.i32(i32 93, i32 2)", "@dx.op.groupId.i32(i32 94, i32 0)", "@dx.op.flattenedThreadIdInGroup.i32(i32 96)" });
    for ([_]*const [4]u8{ "ISG1", "OSG1" }) |code| try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 8, 0, 0, 0 }, e.parts.part(code).?);
}

test "vertex IO: LOC elements a row each, SV_VertexID and SV_InstanceID, SV_Position out, interpolation on the outputs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\struct O { @builtin(position) p: vec4f, @location(1) @interpolate(flat) k: i32, @location(0) @interpolate(linear, sample) w: f32 }
        \\@vertex fn vs(@location(3) a: vec2f, @builtin(vertex_index) v: u32, @builtin(instance_index) n: u32) -> O {
        \\    return O(vec4f(a, f32(v), f32(n)), i32(v), 1.0);
        \\}
    );
    try expectLines(e.listing, &.{
        "@dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)",
        "@dx.op.loadInput.i32(i32 4, i32 2, i32 0, i8 0, i32 undef)",
        "@dx.op.storeOutput.i32(i32 5, i32 1, i32 0, i8 0, i32 %",
        "!\"SV_VertexID\"",
        "!\"SV_InstanceID\"",
        "!\"SV_Position\"",
        // LOC1's interpolation: constant; LOC0's: linear (no perspective) at sample rate.
        "i8 7",
    });
    // Three inputs and three outputs; OutputPositionPresent; three input rows.
    try std.testing.expectEqual(@as(u8, 3), e.parts.part("ISG1").?[0]);
    try std.testing.expectEqual(@as(u8, 3), e.parts.part("OSG1").?[0]);
    try std.testing.expectEqual(@as(u8, 1), psvInfo(e, 0)[0]);
    try std.testing.expectEqual(@as(u8, 3), psvInfo(e, 31)[0]);
}

test "fragment IO: front_facing, sample_index and sample_mask in, SV_Target, SV_Depth and SV_Coverage out, sample rate" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\struct O { @location(2) c: vec4f, @builtin(frag_depth) d: f32, @builtin(sample_mask) m: u32 }
        \\@fragment fn fs(@builtin(position) p: vec4f, @builtin(front_facing) f: bool, @builtin(sample_index) s: u32, @builtin(sample_mask) m: u32,
        \\    @location(0) @interpolate(perspective, centroid) a: f32) -> O {
        \\    if (!f) { discard; }
        \\    return O(p + a, select(0.0, 1.0, f), m >> (s & 31u));
        \\}
    );
    try expectLines(e.listing, &.{
        "icmp ne i32 %",
        "call i32 @dx.op.sampleIndex.i32(i32 90)",
        "call i32 @dx.op.coverage.i32(i32 91)",
        "call void @dx.op.discard(i32 82, i1 true)",
        "!\"SV_IsFrontFace\"",
        "!\"SV_SampleIndex\"",
        "!\"SV_Target\"",
        "!\"SV_Depth\"",
        "!\"SV_Coverage\"",
        "i32 -1",
    });
    // Code after the discard still runs: the outputs are stored after the join.
    try std.testing.expect(std.mem.indexOf(u8, e.listing, "dx.op.discard(").? < std.mem.lastIndexOf(u8, e.listing, "dx.op.storeOutput").?);
    // DepthOutput and SampleFrequency.
    try std.testing.expectEqualSlices(u8, &.{ 1, 1 }, psvInfo(e, 0)[0..2]);
}

test "a fragment shader runs per sample for an input interpolated at sample rate" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const per_sample = try emitOne(arena.allocator(), "@fragment fn fs(@location(0) @interpolate(perspective, sample) a: f32) -> @location(0) vec4f { return vec4f(a); }");
    try std.testing.expectEqual(@as(u8, 1), psvInfo(per_sample, 1)[0]);
    const flat = try emitOne(arena.allocator(), "@fragment fn fs(@location(0) @interpolate(flat) a: u32, @location(1) @interpolate(linear) b: f32, @location(2) @interpolate(linear, centroid) c: f32, @location(3) d: f32) -> @location(0) vec4u { return vec4u(a); }");
    try std.testing.expectEqual(@as(u8, 0), psvInfo(flat, 1)[0]);
    // The interpolation modes of PSV0's input elements (byte 13 of each 16): constant, noperspective, noperspective centroid, linear.
    const elems = psvElements(flat);
    for ([_]u8{ 1, 4, 5, 2 }, 0..) |mode, k| try std.testing.expectEqual(mode, elems[16 * k + 13]);
    try expectLines(flat.listing, &.{"@dx.op.storeOutput.i32(i32 5, i32 0, i32 0, i8 3, i32 %0)"});
}

test "a module without entry points is one container: a pixel shader when it discards or takes derivatives, else compute" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const compute = try emitAll(a, "fn f(x: i32) -> i32 { return x * 2; }\nfn g() -> i32 { return f(3); }");
    try std.testing.expectEqual(@as(usize, 1), compute.len);
    try expectLines(compute[0].listing, &.{ "!\"cs\"", "mul i32 3, 2" });
    const pixel = try emitAll(a, "fn f(x: f32) -> f32 { return fwidth(x); }");
    try expectLines(pixel[0].listing, &.{ "!\"ps\"", "@dx.op.unary.f32(i32 83, float 0)", "@dx.op.unary.f32(i32 84, float 0)" });
    // A pixel shader has no group-shared memory, so workgroup variables and derivatives together have no stage.
    const both = try wgsl.compile(a, .{ .path = "t.wgsl", .text = "var<workgroup> w: f32;\nfn f(x: f32) -> f32 { return fwidth(x) + w; }" });
    try std.testing.expectError(error.Unsupported, emit.emit(a, &both.module.?, .{ .every_function = true }));
    // Without the option, or without functions, there is nothing to emit.
    const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = "fn f() {}" });
    try std.testing.expectEqual(@as(usize, 0), (try emit.emit(a, &result.module.?, .{})).entries.len);
    const empty = try wgsl.compile(a, .{ .path = "t.wgsl", .text = "const c = 1;" });
    try std.testing.expectEqual(@as(usize, 0), (try emit.emit(a, &empty.module.?, .{ .every_function = true })).entries.len);
}

test "operators: integer division and shifts by signedness, float comparisons ordered except !=, conversions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\@fragment fn fs(@location(0) @interpolate(flat) i: i32, @location(1) @interpolate(flat) u: u32, @location(2) x: f32) -> @location(0) vec4f {
        \\    let a = (i / 3) % 5 + (i >> 2u) + (i << 1u) + (~i & 7) - (i | 1) + (i ^ 2);
        \\    let b = (u / 3u) % 5u + (u >> 2u) + u32(-i);
        \\    let c = (x / 2.0) % 1.5 - x * x;
        \\    let t = x != c && x >= c && x <= 1.0 && x > 0.0 && i <= 2 && u >= 1u && i > -1 && u < 4u && bool(i) && bool(x);
        \\    return vec4f(f32(a), f32(b), c + f32(i32(t)), f32(i32(x)) + f32(u32(x)) + f32(bool(u)));
        \\}
    );
    try expectLines(e.listing, &.{
        "sdiv i32 %",         "srem i32 %",       "ashr i32 %",       "shl i32 %",        "xor i32 %",      "and i32 %",      "or i32 %",
        "udiv i32 %",         "urem i32 %",       "lshr i32 %",       "sub i32 0, %",     "fdiv float %",   "frem float %",   "fmul float %",
        "fcmp une float %",   "fcmp oge float %", "fcmp ole float %", "fcmp ogt float %", "icmp sle i32 %", "icmp uge i32 %", "icmp sgt i32 %",
        "icmp ult i32 %",     "icmp ne i32 %",    "sitofp i32 %",     "uitofp i32 %",     "fptosi float %", "fptoui float %", "zext i1 %",
        ", float 1, float 0",
    });
}

test "matrix products are sums of scalar products" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const mv = try emitOne(a, "@fragment fn fs(@location(0) v: vec2f) -> @location(0) vec4f { let m = mat2x2f(v, v.yx); return vec4f(m * v, v * m); }");
    // Two products of two terms each, both ways round: 8 multiplications and 4 additions.
    try std.testing.expectEqual(@as(usize, 8), occurrences(mv.listing, "fmul float"));
    try std.testing.expectEqual(@as(usize, 4), occurrences(mv.listing, "fadd float"));
    const mm = try emitOne(a, "@fragment fn fs(@location(0) v: vec3f) -> @location(0) vec4f { let m = mat2x3f(v, v); let n = mat3x2f(v.xy, v.yz, v.zx); let q = mat2x2f(v.xy, v.yz) * 2.0; let p = n * m + q - 3.0 * q; return vec4f(p[0], p[1]); }");
    // n * m is 2 x 2 with three terms each (12 multiplications), then 4 and 4 for the two matrix-scalar products; the sums go
    // by component.
    try std.testing.expectEqual(@as(usize, 12 + 4 + 4), occurrences(mm.listing, "fmul float"));
    try std.testing.expectEqual(@as(usize, 8 + 4), occurrences(mm.listing, "fadd float"));
    try std.testing.expectEqual(@as(usize, 4), occurrences(mm.listing, "fsub float"));
}

test "built-in functions are DXIL operations or their expansions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\@fragment fn fs(@location(0) v: vec3f, @location(1) @interpolate(flat) i: vec2i, @location(2) @interpolate(flat) u: u32) -> @location(0) vec4f {
        \\    let a = abs(v.x) + atan2(v.x, v.y) + cos(v.x) + cosh(v.y) + sin(v.z) + exp(v.x) + log(v.y) + pow(v.x, v.y);
        \\    let b = sqrt(v.x) + inverseSqrt(v.y) + floor(v.z) + fract(v.x) + round(v.y) + fwidth(v.z);
        \\    let c = min(v.x, v.y) + max(v.x, v.y) + clamp(v.z, 0.0, 1.0) + mix(v.x, v.y, 0.5) + step(v.x, v.y) + smoothstep(0.0, 1.0, v.z);
        \\    let d = length(v) + length(v.x) + dot(v.xy, v.yz) + dot(v, v) + dot(vec4f(v, 1.0), vec4f(1.0)) + normalize(v).x + cross(v, v.zxy).y + reflect(v, v.yzx).z;
        \\    let n = abs(i) + min(i, vec2i(2)) + max(i, vec2i(-2)) + clamp(i, vec2i(-1), vec2i(1)) + vec2i(dot(i, i));
        \\    let k = abs(u) + min(u, 3u) + max(u, 1u) + clamp(u, 2u, 9u);
        \\    return vec4f(a + b, c + d, f32(n.x + n.y), f32(k));
        \\}
    );
    try expectLines(e.listing, &.{
        "@dx.op.unary.f32(i32 6, ",   "@dx.op.unary.f32(i32 17, ",  "@dx.op.unary.f32(i32 12, ",  "@dx.op.unary.f32(i32 18, ",
        "@dx.op.unary.f32(i32 13, ",  "@dx.op.unary.f32(i32 21, ",  "@dx.op.unary.f32(i32 23, ",  "@dx.op.unary.f32(i32 24, ",
        "@dx.op.unary.f32(i32 25, ",  "@dx.op.unary.f32(i32 27, ",  "@dx.op.unary.f32(i32 22, ",  "@dx.op.unary.f32(i32 26, ",
        "@dx.op.unary.f32(i32 83, ",  "@dx.op.unary.f32(i32 84, ",  "@dx.op.unary.f32(i32 7, ",   "@dx.op.binary.f32(i32 36, ",
        "@dx.op.binary.f32(i32 35, ", "@dx.op.binary.i32(i32 37, ", "@dx.op.binary.i32(i32 38, ", "@dx.op.binary.i32(i32 39, ",
        "@dx.op.binary.i32(i32 40, ", "@dx.op.dot2.f32(i32 54, ",   "@dx.op.dot3.f32(i32 55, ",   "@dx.op.dot4.f32(i32 56, ",
    });
}

test "resources, textures, arrayLength and num_workgroups are refused until DXIL X3" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "@group(0) @binding(0) var<uniform> u: vec4f;\n@fragment fn fs() -> @location(0) vec4f { return u; }",
        "@group(0) @binding(0) var t: texture_2d<f32>;\nfn f(x: texture_2d<f32>) -> vec4f { return textureLoad(x, vec2i(0), 0); }",
        "@group(0) @binding(0) var<storage, read_write> b: array<u32>;\nfn f(p: u32) -> u32 { return arrayLength(&b); }",
        "@compute @workgroup_size(1) fn main(@builtin(num_workgroups) n: vec3u) {}",
    }) |src| {
        const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = src });
        try std.testing.expectError(error.Unsupported, emit.emit(a, &result.module.?, .{ .every_function = true }));
    }
}

test "a workgroup beyond D3D12's limits is refused, on any axis or in all" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "1025", "1, 1025", "1, 1, 65", "64, 32" }) |size| {
        const src = try std.fmt.allocPrint(a, "@compute @workgroup_size({s}) fn main() {{}}", .{size});
        const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = src });
        try std.testing.expectError(error.WorkgroupTooLarge, emit.emit(a, &result.module.?, .{}));
    }
    const ok = try wgsl.compile(a, .{ .path = "t.wgsl", .text = "@compute @workgroup_size(1024) fn main() {}" });
    _ = try emit.emit(a, &ok.module.?, .{});
}

/// A module to break: a loop with a phi, memory, calls and a conditional branch.
const breakable =
    \\@fragment fn fs(@location(0) x: f32) -> @location(0) vec4f {
    \\    var a: array<f32, 2>;
    \\    a[0] = x;
    \\    var s = 0.0;
    \\    for (var i = 0; i < 4; i++) { s += a[i % 2]; }
    \\    return vec4f(s);
    \\}
;

const Mutation = struct {
    /// What `check` must say.
    message: []const u8,
    apply: *const fn (a: Allocator, m: *llvm.Module) anyerror!void,
};

fn mainBody(m: *llvm.Module) *llvm.Body {
    return m.functions.items[0].body.?;
}

/// The index of the first instruction of `body` (in block order) whose op has tag `tag`.
fn find(body: *llvm.Body, tag: std.meta.Tag(llvm.Op)) u32 {
    for (body.blocks.items) |b| for (b.insts.items) |i| if (body.insts.items[i].op == tag) return i;
    @panic("no such instruction");
}

/// The block and position of instruction `i`.
fn place(body: *llvm.Body, i: u32) struct { block: usize, pos: usize } {
    for (body.blocks.items, 0..) |b, bi| for (b.insts.items, 0..) |x, pos| if (x == i) return .{ .block = bi, .pos = pos };
    @panic("not placed");
}

fn firstInt(m: *const llvm.Module, bits: u8) llvm.Value {
    for (m.constants.items, 0..) |c, i| if (m.isInt(c.type, bits)) return llvm.Value.constant(@intCast(i));
    @panic("no such constant");
}

fn firstFloat(m: *const llvm.Module) llvm.Value {
    for (m.constants.items, 0..) |c, i| if (m.types.items[c.type] == .float) return llvm.Value.constant(@intCast(i));
    @panic("no float constant");
}

const mutations = [_]Mutation{
    .{ .message = "is not a dx.op function", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            m.functions.items[1].name = "helper";
        }
    }.f },
    .{ .message = "a second defined function", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            m.functions.items[1].body = m.functions.items[0].body;
        }
    }.f },
    .{ .message = "is not void ()", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            m.functions.items[0].type = m.functions.items[1].type;
        }
    }.f },
    .{ .message = "no defined function", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            m.functions.items[0].body = null;
            m.functions.items[0].name = "dx.op.gone";
        }
    }.f },
    .{ .message = "no dx.entryPoints", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            m.named.items[m.named.items.len - 1].name = "dx.other";
        }
    }.f },
    .{ .message = "does not name the defined function", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const n = m.named.items[m.named.items.len - 1].nodes[0];
            var elems = try a.dupe(?u32, m.metadata.items[n].node);
            elems[0] = elems[1];
            m.metadata.items[n] = .{ .node = elems };
        }
    }.f },
    .{ .message = "a function without blocks", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            mainBody(m).blocks.clearRetainingCapacity();
        }
    }.f },
    .{ .message = "is empty", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            mainBody(m).blocks.items[1].insts.clearRetainingCapacity();
        }
    }.f },
    .{ .message = "an instruction in two places", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            try b.blocks.items[1].insts.insert(a, 0, b.blocks.items[0].insts.items[0]);
        }
    }.f },
    .{ .message = "does not end in a terminator", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            _ = mainBody(m).blocks.items[0].insts.pop();
        }
    }.f },
    .{ .message = "a terminator before the end", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const list = &b.blocks.items[0].insts;
            try list.insert(a, 0, list.items[list.items.len - 1]);
            _ = list.pop();
            try list.append(a, find(b, .call));
        }
    }.f },
    .{ .message = "has no predecessor", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            try b.insts.append(a, .{ .op = .{ .ret = null }, .type = b.insts.items[find(b, .ret)].type });
            try b.blocks.append(a, .{});
            try b.blocks.items[b.blocks.items.len - 1].insts.append(a, @intCast(b.insts.items.len - 1));
        }
    }.f },
    .{ .message = "which does not exist", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .br)].op.br = 99;
        }
    }.f },
    .{
        .message = "a phi after other instructions",
        .apply = struct {
            fn f(a: Allocator, m: *llvm.Module) !void {
                const b = mainBody(m);
                // An instruction on constants alone, before the phi.
                const c = firstInt(m, 32);
                try b.insts.append(a, .{ .op = .{ .binop = .{ .code = .add, .lhs = c, .rhs = c } }, .type = m.typeOf(null, c) });
                try b.blocks.items[place(b, find(b, .phi)).block].insts.insert(a, 0, @intCast(b.insts.items.len - 1));
            }
        }.f,
    },
    .{
        .message = "an alloca outside the first block",
        .apply = struct {
            fn f(a: Allocator, m: *llvm.Module) !void {
                // A second, unused alloca, in the second block.
                const b = mainBody(m);
                try b.insts.append(a, b.insts.items[find(b, .alloca)]);
                try b.blocks.items[1].insts.insert(a, 0, @intCast(b.insts.items.len - 1));
            }
        }.f,
    },
    .{ .message = "an operand that is in no block", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const i = find(b, .alloca);
            _ = b.blocks.items[0].insts.orderedRemove(place(b, i).pos);
        }
    }.f },
    .{
        .message = "that does not dominate its use",
        .apply = struct {
            fn f(_: Allocator, m: *llvm.Module) !void {
                const b = mainBody(m);
                // The loop's increment, used in the header before it.
                const phi = find(b, .phi);
                const later = b.insts.items[phi].op.phi[1].value;
                b.insts.items[find(b, .cmp)].op.cmp.lhs = later;
            }
        }.f,
    },
    .{ .message = "operands for", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const p = &b.insts.items[find(b, .phi)].op.phi;
            p.* = p.*[0..1];
        }
    }.f },
    .{ .message = "not a predecessor", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const p = &b.insts.items[find(b, .phi)].op.phi;
            const copy = try a.dupe(llvm.Incoming, p.*);
            copy[0].block = @intCast(place(b, find(b, .phi)).block);
            p.* = copy;
        }
    }.f },
    .{ .message = "twice", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const p = &b.insts.items[find(b, .phi)].op.phi;
            const copy = try a.dupe(llvm.Incoming, p.*);
            copy[1].block = copy[0].block;
            p.* = copy;
        }
    }.f },
    .{ .message = "phi: types", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const p = &b.insts.items[find(b, .phi)].op.phi;
            const copy = try a.dupe(llvm.Incoming, p.*);
            copy[0].value = firstFloat(m);
            if (m.types.items[b.insts.items[find(b, .phi)].type] == .float) copy[0].value = firstInt(m, 32);
            p.* = copy;
        }
    }.f },
    .{ .message = "on floats", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            for (b.insts.items) |*in| if (in.op == .binop and m.types.items[in.type] == .float) {
                in.op.binop.code = .xor;
                return;
            };
        }
    }.f },
    .{ .message = "neither integer nor float", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const slot = llvm.Value.inst(find(b, .alloca));
            b.insts.items[find(b, .binop)] = .{ .op = .{ .binop = .{ .code = .add, .lhs = slot, .rhs = slot } }, .type = b.insts.items[find(b, .alloca)].type };
        }
    }.f },
    .{ .message = "binary operator: types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .binop)].op.binop.rhs = firstInt(m, 8);
        }
    }.f },
    .{ .message = "on the wrong kind of type", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .cmp)].op.cmp.pred = .fcmp_olt;
        }
    }.f },
    .{ .message = "comparison: types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .cmp)].op.cmp.rhs = firstInt(m, 8);
        }
    }.f },
    .{ .message = "a comparison that is not i1", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .cmp)].type = m.typeOf(null, firstInt(m, 32));
        }
    }.f },
    .{ .message = "a branch on a non-i1", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .cond_br)].op.cond_br.cond = firstInt(m, 32);
        }
    }.f },
    .{
        .message = "a select whose condition is not i1",
        .apply = struct {
            fn f(a: Allocator, m: *llvm.Module) !void {
                // A new select on a float constant, first in the first block.
                const b = mainBody(m);
                const x = firstFloat(m);
                try b.insts.append(a, .{ .op = .{ .select = .{ .cond = x, .if_true = x, .if_false = x } }, .type = m.typeOf(null, x) });
                try b.blocks.items[0].insts.insert(a, 0, @intCast(b.insts.items.len - 1));
            }
        }.f,
    },
    .{
        .message = "select: types",
        .apply = struct {
            fn f(a: Allocator, m: *llvm.Module) !void {
                // A new select after the comparison, choosing between it and an i8.
                const b = mainBody(m);
                const at = place(b, find(b, .cmp));
                const c = llvm.Value.inst(find(b, .cmp));
                try b.insts.append(a, .{ .op = .{ .select = .{ .cond = c, .if_true = c, .if_false = firstInt(m, 8) } }, .type = b.insts.items[find(b, .cmp)].type });
                try b.blocks.items[at.block].insts.insert(a, at.pos + 1, @intCast(b.insts.items.len - 1));
            }
        }.f,
    },
    .{ .message = "between the wrong types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const i = find(b, .binop);
            b.insts.items[i] = .{ .op = .{ .cast = .{ .code = .fptosi, .value = firstInt(m, 32) } }, .type = m.typeOf(null, firstInt(m, 32)) };
        }
    }.f },
    .{ .message = "an alloca that is not a pointer", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .alloca)].type = m.typeOf(null, firstInt(m, 32));
        }
    }.f },
    .{ .message = "alloca: types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .alloca)].op.alloca.elem = m.typeOf(null, firstInt(m, 32));
        }
    }.f },
    .{ .message = "a load from a non-pointer", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .load)].op.load = firstInt(m, 32);
        }
    }.f },
    .{ .message = "load: types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .load)].type = m.typeOf(null, firstInt(m, 32));
        }
    }.f },
    .{ .message = "a store to a non-pointer", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .store)].op.store.ptr = firstInt(m, 32);
        }
    }.f },
    .{ .message = "store: types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .store)].op.store.value = firstInt(m, 32);
        }
    }.f },
    .{ .message = "a getelementptr of a non-pointer", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .gep)].op.gep.ptr = firstInt(m, 32);
        }
    }.f },
    .{ .message = "getelementptr: types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .gep)].op.gep.base = m.typeOf(null, firstInt(m, 32));
        }
    }.f },
    .{ .message = "a getelementptr index that is not i32", .apply = struct {
        fn f(a: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const g = &b.insts.items[find(b, .gep)].op.gep;
            g.indices = try a.dupe(llvm.Value, &.{ firstInt(m, 8), firstInt(m, 8) });
        }
    }.f },
    .{ .message = "a call of a defined function", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .call)].op.call.callee = 0;
        }
    }.f },
    .{ .message = "arguments", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const c = &b.insts.items[find(b, .call)].op.call;
            c.args = c.args[0..1];
        }
    }.f },
    .{
        .message = "without a constant opcode",
        .apply = struct {
            fn f(a: Allocator, m: *llvm.Module) !void {
                const b = mainBody(m);
                const c = &b.insts.items[find(b, .call)].op.call;
                const args = try a.dupe(llvm.Value, c.args);
                // An i32 the function computes, not a constant.
                for (b.blocks.items) |blk| for (blk.insts.items) |i| if (b.insts.items[i].op == .binop and m.isInt(b.insts.items[i].type, 32)) {
                    args[0] = llvm.Value.inst(i);
                };
                c.args = args;
            }
        }.f,
    },
    .{ .message = "a value returned from the void entry point", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .ret)].op.ret = firstInt(m, 32);
        }
    }.f },
};

test "the check notices each kind of broken module" {
    for (mutations) |mu| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var m = (try emitOne(a, breakable)).module;
        try mu.apply(a, &m);
        const message = (try check.check(a, &m)) orelse {
            std.debug.print("no complaint, expected one with {s}\n", .{mu.message});
            return error.TestUnexpectedResult;
        };
        if (std.mem.indexOf(u8, message, mu.message) == null) {
            std.debug.print("expected {s}, got {s}\n", .{ mu.message, message });
            return error.TestUnexpectedResult;
        }
    }
}

test "every accept case emits containers that decode, write back to the same bytes and pass the check, or is refused" {
    var emitted: usize = 0;
    var refused: usize = 0;
    for (cases.all) |c| {
        const h = try wgsl.case.parseHeader(c.text);
        if (!c.live or h.expect != .accept) continue;
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const result = try wgsl.compile(a, .{ .path = c.name, .text = c.text });
        const module = result.module orelse continue;
        const out = emit.emit(a, &module, .{ .every_function = true }) catch |err| switch (err) {
            error.Unsupported, error.WorkgroupTooLarge => {
                refused += 1;
                continue;
            },
            else => return err,
        };
        for (out.entries) |entry| {
            const parts = try container.parse(a, entry.bytes);
            const code = (try container.parseProgram(parts.part("DXIL").?)).bitcode;
            const m = try decode.decode(a, code);
            try check.expectValid(a, c.name, &m);
            try std.testing.expectEqualSlices(u8, code, try llvm.write(a, &m));
        }
        emitted += 1;
    }
    try std.testing.expect(emitted > 100 and refused > 0);
}
