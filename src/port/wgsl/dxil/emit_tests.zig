//! Tests of the DXIL emitter: facts about its output for each lowering, read back through `decode.zig` and checked with
//! `check.zig`. DXC's validator judges the same output in `dxil_val_tests.zig`; the goldens show it whole.
const std = @import("std");
const cases = @import("wgsl_cases");
const texts = @import("wgz_shader_texts");
const wgsl = @import("../wgsl.zig");
const emit = @import("emit.zig");
const container = @import("container.zig");
const decode = @import("decode.zig");
const check = @import("check.zig");
const text = @import("text.zig");
const llvm = @import("llvm.zig");
const resources = @import("resources.zig");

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

test "a large workgroup array is zeroed by a loop each invocation runs, not a store per element" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(), "var<workgroup> big: array<f32, 4096>;\n@compute @workgroup_size(64) fn main() { big[1] = 1.0; }");
    try std.testing.expect(e.bytes.len < 4096);
    // The loop's zero store and the shader's own.
    try std.testing.expectEqual(@as(usize, 2), occurrences(e.listing, "store float "));
    try expectLines(e.listing, &.{ "call void @dx.op.barrier(i32 80, i32 9)", "add i32 %", ", 64" });
}

test "the synchronization built-ins sync the group with a group-shared or a global UAV fence, and workgroupUniformLoad loads between two" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\var<workgroup> w: u32;
        \\@group(0) @binding(0) var<storage, read_write> out: u32;
        \\@compute @workgroup_size(4) fn main() {
        \\  workgroupBarrier();
        \\  storageBarrier();
        \\  textureBarrier();
        \\  out = workgroupUniformLoad(&w);
        \\}
    );
    // SyncThreadGroup (1) with the group-shared fence (8), GroupMemoryBarrierWithGroupSync, or the global UAV fence (2),
    // DeviceMemoryBarrierWithGroupSync. The first barrier ends the workgroup zeroing.
    const sync_group = "call void @dx.op.barrier(i32 80, i32 9)";
    const sync_device = "call void @dx.op.barrier(i32 80, i32 3)";
    try std.testing.expectEqual(@as(usize, 4), occurrences(e.listing, sync_group));
    try std.testing.expectEqual(@as(usize, 2), occurrences(e.listing, sync_device));
    const last_device = std.mem.lastIndexOf(u8, e.listing, sync_device).?;
    const load = std.mem.indexOfPos(u8, e.listing, last_device, "load i32, i32 addrspace(3)* @w").?;
    const before = std.mem.lastIndexOf(u8, e.listing[0..load], sync_group).?;
    const after = std.mem.indexOfPos(u8, e.listing, load, sync_group).?;
    try std.testing.expect(last_device < before and after > load);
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

/// One element of an `ISG1` or `OSG1` part: its name, semantic index and register (null outside the register file).
const SigElement = struct { name: []const u8, index: u32, register: ?u32 };

/// The elements of signature part `code`.
fn sigElements(a: Allocator, e: Emitted, code: *const [4]u8) ![]SigElement {
    const p = e.parts.part(code).?;
    const n = std.mem.readInt(u32, p[0..4], .little);
    const at = std.mem.readInt(u32, p[4..8], .little);
    const out = try a.alloc(SigElement, n);
    for (out, 0..) |*o, i| {
        const el = p[at + 32 * i ..][0..32];
        const name_at = std.mem.readInt(u32, el[4..8], .little);
        const register = std.mem.readInt(u32, el[20..24], .little);
        o.* = .{
            .name = std.mem.sliceTo(p[name_at..], 0),
            .index = std.mem.readInt(u32, el[8..12], .little),
            .register = if (register == 0xffff_ffff) null else register,
        };
    }
    return out;
}

test "a vertex output and the fragment input of the same location or SV_Position share a register, whatever either stage declares" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        // The fragment shader reads a later location only, without position.
        \\struct V { @builtin(position) p: vec4f, @location(0) a: vec4f, @location(1) b: vec2f }
        \\@vertex fn vs() -> V { return V(vec4f(1.0), vec4f(2.0), vec2f(3.0)); }
        \\@fragment fn fs(@location(1) b: vec2f) -> @location(0) vec4f { return vec4f(b, 0.0, 1.0); }
        ,
        // Position after the locations in the vertex shader, between them in the fragment shader.
        \\struct V { @location(0) a: vec4f, @location(1) b: vec2f, @builtin(position) p: vec4f }
        \\@vertex fn vs() -> V { return V(vec4f(2.0), vec2f(3.0), vec4f(1.0)); }
        \\@fragment fn fs(@location(1) b: vec2f, @builtin(position) p: vec4f, @location(0) a: vec4f) -> @location(0) vec4f { return a + p + vec4f(b, 0.0, 1.0); }
        ,
        // front_facing before a location, locations out of order and with a gap.
        \\struct V { @builtin(position) p: vec4f, @location(3) c: f32, @location(0) a: vec4f, @location(1) @interpolate(flat) k: u32 }
        \\@vertex fn vs() -> V { return V(vec4f(1.0), 4.0, vec4f(2.0), 5u); }
        \\@fragment fn fs(@builtin(front_facing) f: bool, @location(3) c: f32, @location(1) @interpolate(flat) k: u32) -> @location(0) vec4f { return vec4f(select(c, f32(k), f)); }
        ,
        // The fragment shader reads every location, in another order, and position last.
        \\struct V { @location(1) b: vec2f, @builtin(position) p: vec4f, @location(0) a: vec4f }
        \\@vertex fn vs() -> V { return V(vec2f(3.0), vec4f(1.0), vec4f(2.0)); }
        \\@fragment fn fs(@location(0) a: vec4f, @location(1) b: vec2f, @builtin(position) p: vec4f) -> @location(0) vec4f { return a + p + vec4f(b, 0.0, 1.0); }
    }) |src| {
        const list = try emitAll(a, src);
        const outs = try sigElements(a, list[0], "OSG1");
        const ins = try sigElements(a, list[1], "ISG1");
        var last_output: u32 = 0;
        for (outs) |o| last_output = @max(last_output, o.register.?);
        for (ins) |in| {
            if (std.mem.eql(u8, in.name, "SV_IsFrontFace")) {
                // A value the rasterizer makes comes after every register the vertex shader writes.
                try std.testing.expect(in.register.? > last_output);
                continue;
            }
            const out = for (outs) |o| {
                if (std.mem.eql(u8, o.name, in.name) and o.index == in.index) break o;
            } else return error.TestUnexpectedResult;
            std.testing.expectEqual(out.register, in.register) catch |err| {
                std.debug.print("{s}\n{s}{d}: vertex register {?d}, fragment register {?d}\n", .{ src, in.name, in.index, out.register, in.register });
                return err;
            };
        }
    }
}

test "an interstage location beyond D3D12's sixteen is refused" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "struct V { @builtin(position) p: vec4f, @location(16) x: f32 }\n@vertex fn vs() -> V { return V(vec4f(1.0), 2.0); }",
        "@fragment fn fs(@location(16) x: vec4f) -> @location(0) vec4f { return x; }",
    }) |src| {
        const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = src });
        try std.testing.expectError(error.LocationTooLarge, emit.emit(a, &result.module.?, .{}));
    }
    // A vertex input is matched by its name, not its register, so it may be any location.
    const input = try wgsl.compile(a, .{ .path = "t.wgsl", .text = "@vertex fn vs(@location(20) p: vec4f) -> @builtin(position) vec4f { return p; }" });
    _ = try emit.emit(a, &input.module.?, .{});
    const highest = try emitAll(a, "struct V { @location(15) x: f32, @builtin(position) p: vec4f }\n@vertex fn vs() -> V { return V(2.0, vec4f(1.0)); }");
    const elems = try sigElements(a, highest[0], "OSG1");
    try std.testing.expectEqual(@as(?u32, 16), for (elems) |el| {
        if (std.mem.eql(u8, el.name, "LOC")) break el.register;
    } else null);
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

/// `PSV0`'s resource bindings of `e`.
fn bindings(a: Allocator, e: Emitted) ![]resources.Binding {
    return resources.readPsv(a, e.parts.part("PSV0").?);
}

/// The shader flags of `e`'s entry point (0 when its properties name none) and its `SFI0` features.
fn flags(e: Emitted) !struct { shader: u64, features: u64 } {
    const features = std.mem.readInt(u64, e.parts.part("SFI0").?[0..8], .little);
    const m = &e.module;
    const named = m.named.items[m.named.items.len - 1];
    const props = m.metadata.items[named.nodes[0]].node[4] orelse return .{ .shader = 0, .features = features };
    const list = m.metadata.items[props].node;
    const tag = m.constants.items[m.metadata.items[list[0].?].value.index].value.int;
    if (tag != 0) return .{ .shader = 0, .features = features };
    return .{ .shader = m.constants.items[m.metadata.items[list[1].?].value.index].value.int, .features = features };
}

test "a uniform buffer is a CBV read a row at a time, its scalars taken from the rows' columns" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try emitOne(a,
        \\struct U { scale: f32, n: u32, offset: vec2f, rows: array<vec4f, 3> }
        \\@group(2) @binding(5) var<uniform> u: U;
        \\@fragment fn fs(@location(0) @interpolate(flat) i: u32) -> @location(0) vec4f {
        \\    return vec4f(u.offset * u.scale, f32(u.n), 0.0) + u.rows[i];
        \\}
    );
    try expectLines(e.listing, &.{
        "%cbuffer.u = type { [4 x <4 x i32>] }",
        // Class CBV (2), range 0, register 5.
        "@dx.op.createHandle(i32 57, i8 2, i32 0, i32 5, i1 false)",
        // Row 0 as floats (scale, offset) and as integers (n).
        "@dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)",
        "@dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)",
        // rows[i]: 16 bytes per element from byte 16, so whole rows: (i * 16) / 16 + 1.
        "mul i32 %1, 16",
        "lshr i32 %",
        // 64 bytes.
        "= i32 64\n",
    });
    try expectNoLines(e.listing, &.{"and i32"});
    try std.testing.expectEqualSlices(resources.Binding, &.{.{ .class = .cbv, .kind = .cbuffer, .space = 2, .register = 5 }}, try bindings(a, e));
    try std.testing.expectEqual(@as(u64, 0), (try flags(e)).shader);
}

test "a uniform offset that is not a multiple of a row picks the column at run time" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\@group(0) @binding(0) var<uniform> m: mat4x2f;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) { let c = m[i]; }
    );
    // Column i of a mat4x2 is at byte 8 * i: its row is the byte >> 4, its column (byte >> 2) & 3.
    try expectLines(e.listing, &.{ "mul i32 %", ", 8", "lshr i32 %", ", 4", ", 2", "and i32 %", ", 3", "select i1 %" });
}

test "a storage buffer is a raw view: a load or store per run of up to four scalars of one kind, at WGSL's byte offsets" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try emitOne(a,
        \\struct S { a: vec3f, n: u32, m: mat2x3f, tail: array<vec2i> }
        \\@group(1) @binding(3) var<storage, read_write> s: S;
        \\@group(0) @binding(1) var<storage, read> r: array<f32, 8>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
        \\    s.m = mat2x3f(s.a, vec3f(r[i]));
        \\    s.tail[i] = vec2i(i32(s.n), i32(arrayLength(&s.tail)));
        \\}
    );
    try expectLines(e.listing, &.{
        // r is an SRV (class 0) at t1, s a UAV (class 1) at u3, space 1.
        "@dx.op.createHandle(i32 57, i8 0, i32 0, i32 1, i1 false)",
        "@dx.op.createHandle(i32 57, i8 1, i32 0, i32 3, i1 false)",
        // a: three floats at byte 0 in one load; n: an integer at byte 12.
        "@dx.op.bufferLoad.f32(i32 68, %dx.types.Handle %1, i32 0, i32 undef)",
        "@dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %1, i32 12, i32 undef)",
        // m's columns at bytes 16 and 32, three floats each.
        "i32 16, i32 undef, float %",
        "i32 32, i32 undef, float %",
        ", float undef, i8 7)",
        // tail at byte 48, eight bytes an element: (size - 48) / 8 elements.
        "sub i32 %",
        "udiv i32 %",
        ", i8 3)",
    });
    try std.testing.expectEqualSlices(resources.Binding, &.{
        .{ .class = .srv, .kind = .raw_buffer, .space = 0, .register = 1 },
        .{ .class = .uav, .kind = .raw_buffer, .space = 1, .register = 3 },
    }, try bindings(a, e));
    // EnableRawAndStructuredBuffers.
    try std.testing.expectEqual(@as(u64, 0x10), (try flags(e)).shader);
}

test "textures and samplers are handles: sampled, loaded, stored and measured" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try emitOne(a,
        \\@group(0) @binding(0) var t: texture_2d<i32>;
        \\@group(0) @binding(1) var f: texture_2d<f32>;
        \\@group(0) @binding(2) var s: sampler;
        \\@group(1) @binding(0) var w: texture_storage_2d<rg32float, write>;
        \\fn pick(x: texture_2d<f32>, y: sampler, uv: vec2f) -> vec4f { return textureSampleLevel(x, y, uv, 1.5); }
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_id) id: vec3u) {
        \\    let v = textureLoad(t, id.xy, 2);
        \\    textureStore(w, id.xy, vec4f(f32(v.y)) + pick(f, s, vec2f(0.5)) + vec4f(vec2f(textureDimensions(w)), 0.0, 0.0));
        \\}
    );
    try expectLines(e.listing, &.{
        "%\"class.Texture2D<vector<int, 4> >\" = type { <4 x i32> }",
        "%\"class.RWTexture2D<vector<float, 2> >\" = type { <2 x float> }",
        "@dx.op.textureLoad.i32(i32 66, %dx.types.Handle %",
        "@dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %",
        "float 0.5, float 0.5, float undef, float undef, i32 0, i32 0, i32 undef, float 1.5)",
        "@dx.op.getDimensions(i32 72, %dx.types.Handle %",
        "@dx.op.textureStore.f32(i32 67, %dx.types.Handle %",
        ", i8 15)",
        // The texture elements: f32 (9) for f and w, i32 (4) for t.
        "= !{!1, !",
    });
    try std.testing.expectEqualSlices(resources.Binding, &.{
        .{ .class = .sampler, .kind = .sampler, .space = 0, .register = 2 },
        .{ .class = .srv, .kind = .texture2d, .space = 0, .register = 0 },
        .{ .class = .srv, .kind = .texture2d, .space = 0, .register = 1 },
        .{ .class = .uav, .kind = .texture2d, .space = 1, .register = 0 },
    }, try bindings(a, e));
    try std.testing.expectEqual(@as(u64, 0), (try flags(e)).shader);
}

test "a storage texture load reads the format's channels and fills in the rest; more than one needs a device feature" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try emitOne(a,
        \\@group(0) @binding(0) var r: texture_storage_2d<r32uint, read_write>;
        \\@compute @workgroup_size(1) fn main() { let v = textureLoad(r, vec2i(0)); textureStore(r, vec2i(1), v + vec4u(v.w)); }
    );
    try expectLines(one.listing, &.{ "%\"class.RWTexture2D<unsigned int>\" = type { i32 }", "extractvalue %dx.types.ResRet.i32 %", "i32 1, i32 1, i32 undef, i32 %" });
    try std.testing.expectEqual(@as(usize, 1), occurrences(one.listing, "extractvalue %dx.types.ResRet.i32"));
    try std.testing.expectEqual(@as(u64, 0), (try flags(one)).shader);
    const four = try emitOne(a,
        \\@group(0) @binding(0) var r: texture_storage_2d<rgba8unorm, read_write>;
        \\@group(0) @binding(1) var<storage, read_write> o: vec4f;
        \\@compute @workgroup_size(1) fn main() { o = textureLoad(r, vec2i(0)); textureStore(r, vec2i(1), o); }
    );
    // TypedUAVLoadAdditionalFormats, in the flags (with raw buffers) and in `SFI0`.
    const f = try flags(four);
    try std.testing.expectEqual(@as(u64, 0x2010), f.shader);
    try std.testing.expectEqual(@as(u64, 0x800), f.features);
}

test "a read-only storage texture is a typed SRV read at level 0, needing no device feature, in any stage" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const four = try emitOne(a,
        \\@group(0) @binding(0) var r: texture_storage_2d<rgba8unorm, read>;
        \\@group(0) @binding(1) var<storage, read_write> o: vec4f;
        \\@compute @workgroup_size(1) fn main() { o = textureLoad(r, vec2i(0)); }
    );
    try expectLines(four.listing, &.{ "%\"class.Texture2D<vector<float, 4> >\" = type { <4 x float> }", "i32 66, %dx.types.Handle %", ", i32 0, i32 0, i32 0, i32 undef" });
    try std.testing.expectEqual(resources.Class.srv, (try bindings(a, four))[0].class);
    try std.testing.expectEqual(@as(u64, 0x10), (try flags(four)).shader); // raw buffers alone
    const vertex = try emitOne(a,
        \\@group(0) @binding(0) var r: texture_storage_2d<r32float, read>;
        \\@vertex fn vs() -> @builtin(position) vec4f { return textureLoad(r, vec2i(0)); }
    );
    try expectLines(vertex.listing, &.{"%\"class.Texture2D<float>\" = type { float }"});
    const f = try flags(vertex);
    try std.testing.expectEqual(@as(u64, 0), f.shader);
    try std.testing.expectEqual(@as(u64, 0), f.features);
}

test "an immediate variable is a CBV at b1, space8, beside the system constants, read in rows" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try emitAll(a,
        \\requires immediate_address_space;
        \\struct P { tint: vec4f, scale: f32 }
        \\var<immediate> p: P;
        \\@vertex fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4f { return vec4f(f32(v)) * p.scale; }
        \\@fragment fn fs() -> @location(0) vec4f { return p.tint; }
    );
    const system: resources.Binding = .{ .class = .cbv, .kind = .cbuffer, .space = resources.system_space, .register = resources.system_register };
    const immediates: resources.Binding = .{ .class = .cbv, .kind = .cbuffer, .space = resources.system_space, .register = resources.immediates_register };
    try std.testing.expectEqualSlices(resources.Binding, &.{ system, immediates }, try bindings(a, out[0]));
    try std.testing.expectEqualSlices(resources.Binding, &.{immediates}, try bindings(a, out[1]));
    // Two rows of 16 bytes (`scale` is in the second), read as floats.
    try expectLines(out[0].listing, &.{ "%cbuffer.p = type { [2 x <4 x i32>] }", "@dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %", "i32 1)", "= i32 32\n" });
}

test "vertex_index and instance_index add the draw constants, num_workgroups reads the dispatch's, from b0, space8" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const system: resources.Binding = .{ .class = .cbv, .kind = .cbuffer, .space = resources.system_space, .register = resources.system_register };
    const out = try emitAll(a,
        \\@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) n: u32) -> @builtin(position) vec4f { return vec4f(f32(v), f32(n), 0.0, 1.0); }
        \\@vertex fn plain(@location(0) p: vec4f) -> @builtin(position) vec4f { return p; }
        \\@compute @workgroup_size(1) fn cs(@builtin(num_workgroups) n: vec3u) { let x = n.x + n.y + n.z; }
    );
    const draw = out[0];
    try expectLines(draw.listing, &.{
        "%wgz.system = type { [2 x i32] }",
        // One row read, the first vertex added to SV_VertexID and the first instance to SV_InstanceID.
        "@dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)",
        "extractvalue %dx.types.CBufRet.i32 %",
        "add i32 %1, %",
        // 8 bytes.
        "= i32 8\n",
    });
    try std.testing.expectEqual(@as(usize, 1), occurrences(draw.listing, "cbufferLoadLegacy.i32(i32 59"));
    try std.testing.expectEqualSlices(resources.Binding, &.{system}, try bindings(a, draw));
    try std.testing.expectEqual(@as(usize, 0), (try bindings(a, out[1])).len);
    try expectNoLines(out[1].listing, &.{"dx.resources"});
    try expectLines(out[2].listing, &.{ "%wgz.system = type { [3 x i32] }", "extractvalue %dx.types.CBufRet.i32 %1, 2", "= i32 12\n" });
    try std.testing.expectEqualSlices(resources.Binding, &.{system}, try bindings(a, out[2]));

    const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text =
        \\@vertex fn vs(@builtin(instance_index) n: u32) -> @builtin(position) vec4f { return vec4f(f32(n)); }
        \\@vertex fn plain() -> @builtin(position) vec4f { return vec4f(); }
        \\@compute @workgroup_size(1) fn cs(@builtin(num_workgroups) n: vec3u) {}
    });
    const entries = (try emit.emit(a, &result.module.?, .{})).entries;
    try std.testing.expectEqual(emit.System.draw, entries[0].system);
    try std.testing.expectEqual(emit.System.none, entries[1].system);
    try std.testing.expectEqual(emit.System.dispatch, entries[2].system);
}

test "clamping buffer indices bounds each dynamic index by its array, vector or matrix, a runtime array by arrayLength" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src =
        \\struct S { m: mat3x4f, tail: array<vec4u> }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\@group(0) @binding(1) var<uniform> u: array<vec4f, 2>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) { s.tail[i].x = u32(s.m[i][i] + u[i].y); }
    ;
    const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = src });
    const plain = (try emitOne(a, src)).listing;
    try expectNoLines(plain, &.{"@dx.op.binary.i32(i32 40"});
    const out = try emit.emit(a, &result.module.?, .{ .clamp_buffer_indices = true });
    const c = try container.parse(a, out.entries[0].bytes);
    const m = try decode.decode(a, (try container.parseProgram(c.part("DXIL").?)).bitcode);
    try check.expectValid(a, "clamped", &m);
    const listing = try text.listing(a, &m);
    // Columns and components below 3 and 4, uniform elements below 2, tail elements below its length less one.
    try expectLines(listing, &.{
        "%2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)",
        "@dx.op.binary.i32(i32 40, i32 %2, i32 2)",
        "@dx.op.binary.i32(i32 40, i32 %2, i32 3)",
        "@dx.op.binary.i32(i32 40, i32 %2, i32 1)",
        // tail: (size - 48) / 16 - 1.
        "udiv i32 %25, 16",
        "%27 = sub i32 %26, 1",
        "@dx.op.binary.i32(i32 40, i32 %2, i32 %27)",
    });
}

test "a module without entry points has no handle to give a texture or sampler parameter" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "fn f(x: texture_2d<f32>) -> vec4f { return textureLoad(x, vec2i(0), 0); }",
        "fn f(s: sampler) {}",
    }) |src| {
        const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = src });
        try std.testing.expectError(error.Unsupported, emit.emit(a, &result.module.?, .{ .every_function = true }));
    }
}

/// The bindings an entry point of `m` must list: every bound variable its functions use (`ir.EntryPoint.resources`), or with no
/// entry point every one any function uses, and the system constants when it reads them, in `PSV0`'s order.
fn expectedBindings(a: Allocator, m: *const wgsl.ir.Module, ep: ?wgsl.ir.EntryPoint, system: emit.System) ![]resources.Binding {
    var used: std.ArrayList(wgsl.ir.GlobalId) = .empty;
    if (ep) |p| try used.appendSlice(a, p.resources) else for (m.functions) |f| for (f.insts) |in| switch (in.op) {
        .global_ptr => |g| if (m.globals[g].binding != null and std.mem.indexOfScalar(wgsl.ir.GlobalId, used.items, g) == null) try used.append(a, g),
        else => {},
    };
    var out: std.ArrayList(resources.Binding) = .empty;
    if (system != .none) try out.append(a, .{ .class = .cbv, .kind = .cbuffer, .space = resources.system_space, .register = resources.system_register });
    if (ep) |p| if (p.immediate != null) try out.append(a, .{ .class = .cbv, .kind = .cbuffer, .space = resources.system_space, .register = resources.immediates_register });
    for (used.items) |g| {
        const gl = m.globals[g];
        const b = gl.binding.?;
        // A binding array takes its element's class and kind, and a register per element.
        const one, const count: u32 = switch (m.types.get(gl.type)) {
            .binding_array => |x| .{ x.elem, x.count },
            else => .{ gl.type, 1 },
        };
        const class: resources.Class, const kind: resources.Kind = switch (gl.space) {
            .uniform => .{ .cbv, .cbuffer },
            .storage => .{ if (gl.access == .read) .srv else .uav, .raw_buffer },
            else => switch (m.types.get(one)) {
                .sampler => .{ .sampler, .sampler },
                .texture_sampled => .{ .srv, .texture2d },
                // A storage texture: an SRV read-only, else a UAV.
                else => |st| .{ if (st.texture_storage.access == .read) .srv else .uav, .texture2d },
            },
        };
        // A storage buffer that holds a 64-bit atomic is touched by one (`PSV0`'s `UsedByAtomic64`).
        try out.append(a, .{ .class = class, .kind = kind, .space = b.group, .register = b.binding, .count = count, .atomic64 = gl.space == .storage and m.types.holdsInt64Atomic(gl.type) });
    }
    std.mem.sort(resources.Binding, out.items, {}, struct {
        fn lessThan(_: void, x: resources.Binding, y: resources.Binding) bool {
            const cx = std.mem.indexOfScalar(resources.Class, &resources.psv_order, x.class).?;
            const cy = std.mem.indexOfScalar(resources.Class, &resources.psv_order, y.class).?;
            if (cx != cy) return cx < cy;
            return x.space < y.space or (x.space == y.space and x.register < y.register);
        }
    }.lessThan);
    return out.items;
}

/// Emits `src` and checks that each container's `PSV0` lists its bindings at the register and space WGSL gave them; returns
/// the number of bindings read back.
fn readBack(name: []const u8, src: []const u8) !usize {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try wgsl.compile(a, .{ .path = name, .text = src });
    const module = result.module orelse return 0;
    const out = emit.emit(a, &module, .{ .every_function = true }) catch |err| switch (err) {
        error.WorkgroupTooLarge => return 0,
        else => return err,
    };
    var n: usize = 0;
    for (out.entries, 0..) |entry, i| {
        const c = try container.parse(a, entry.bytes);
        const got = try resources.readPsv(a, c.part("PSV0").?);
        const want = try expectedBindings(a, &module, if (module.entry_points.len == 0) null else module.entry_points[i], entry.system);
        std.testing.expectEqualSlices(resources.Binding, want, got) catch |err| {
            std.debug.print("{s} ({s}): the bindings read back differ\n", .{ name, entry.name });
            return err;
        };
        n += got.len;
    }
    return n;
}

test "every binding of wgz's shaders and the accept cases reads back from PSV0 at its register and space" {
    var n: usize = 0;
    for (texts.all) |t| n += try readBack(t.name, t.text);
    for (cases.all) |c| {
        const h = try wgsl.case.parseHeader(c.text);
        if (c.live and h.expect == .accept) n += try readBack(c.name, c.text);
    }
    try std.testing.expect(n > 50);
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
    /// The module to break.
    src: []const u8 = breakable,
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

/// A module with an `extractvalue`, to break.
const with_resources =
    \\@group(0) @binding(0) var<uniform> u: vec4f;
    \\@fragment fn fs() -> @location(0) vec4f { return u; }
;

const mutations = [_]Mutation{
    .{ .message = "an extractvalue of a non-struct", .src = with_resources, .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .extractvalue)].op.extractvalue.agg = firstInt(m, 32);
        }
    }.f },
    .{ .message = "an extractvalue past the struct's end", .src = with_resources, .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .extractvalue)].op.extractvalue.index = 4;
        }
    }.f },
    .{ .message = "extractvalue: types", .src = with_resources, .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            b.insts.items[find(b, .extractvalue)].type = m.typeOf(null, firstInt(m, 32));
        }
    }.f },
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
    .{ .message = "fptrunc between the wrong types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const i = find(b, .binop);
            b.insts.items[i] = .{ .op = .{ .cast = .{ .code = .fptrunc, .value = firstInt(m, 32) } }, .type = m.typeOf(null, firstInt(m, 32)) };
        }
    }.f },
    .{ .message = "fpext between the wrong types", .apply = struct {
        fn f(_: Allocator, m: *llvm.Module) !void {
            const b = mainBody(m);
            const i = find(b, .binop);
            b.insts.items[i] = .{ .op = .{ .cast = .{ .code = .fpext, .value = firstInt(m, 32) } }, .type = m.typeOf(null, firstInt(m, 32)) };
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
        var m = (try emitOne(a, mu.src)).module;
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

test "the check answers out of memory at every allocation it makes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = (try emitOne(a, "@compute @workgroup_size(1) fn main() { var x = 1; if (x > 0) { x = 2; } }")).module;
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing: std.testing.FailingAllocator = .init(a, .{ .fail_index = fail_index });
        const got = check.check(failing.allocator(), &m);
        if (!failing.has_induced_failure) {
            try std.testing.expectEqual(@as(?[]const u8, null), try got);
            break;
        }
        try std.testing.expectError(error.OutOfMemory, got);
    }
    try std.testing.expect(fail_index > 0);
}

test "a module of functions alone that discards is a pixel shader" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text = "fn f() { discard; }" });
    const out = try emit.emit(a, &result.module.?, .{ .every_function = true });
    try std.testing.expectEqual(@as(usize, 1), out.entries.len);
    try std.testing.expect(out.entries[0].stage == .fragment);
}

test "every accept case emits containers that decode, write back to the same bytes and pass the check, or its workgroup is refused" {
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
            error.WorkgroupTooLarge => {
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

/// The `DXIL` part's program header of `e`: its shader model and DXIL version.
fn program(e: Emitted) !container.Program {
    return container.parseProgram(e.parts.part("DXIL").?);
}

test "an entry point that uses f16 is shader model 6.2 and DXIL 1.2 with native 16-bit types; the others stay 6.0" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const list = try emitAll(arena.allocator(),
        \\enable f16;
        \\var<private> p: f16 = 1.5h;
        \\const folded = 2.5h;
        \\@compute @workgroup_size(1) fn half_math(@builtin(local_invocation_index) i: u32) { p = p * 2h + f16(i); }
        \\@compute @workgroup_size(1) fn plain(@builtin(local_invocation_index) i: u32) { let x = f32(i) * f32(folded); }
    );
    try std.testing.expectEqual(@as(usize, 2), list.len);
    const h = try program(list[0]);
    try std.testing.expectEqual(container.Version{ .major = 6, .minor = 2 }, h.model);
    try std.testing.expectEqual(container.Version{ .major = 1, .minor = 2 }, h.dxil);
    try expectLines(list[0].listing, &.{ "fmul half 1.5, 2\n", "uitofp i32 %", " to half", "fadd half %" });
    // LowPrecisionPresent and UseNativeLowPrecision; SFI0's UseNativeLowPrecision.
    try std.testing.expectEqual(@as(u64, 0x80_0020), (try flags(list[0])).shader);
    try std.testing.expectEqual(@as(u64, 0x4_0000), (try flags(list[0])).features);
    try std.testing.expectEqualStrings(llvm.datalayout_16bit, llvm.dataLayoutOf(&list[0].module));
    // The f16 constant folded into an f32 one, so this entry point has no half.
    const p = try program(list[1]);
    try std.testing.expectEqual(container.Version{ .major = 6, .minor = 0 }, p.model);
    try std.testing.expectEqual(container.Version{ .major = 1, .minor = 0 }, p.dxil);
    try expectNoLines(list[1].listing, &.{"half"});
    try std.testing.expectEqual(@as(u64, 0), (try flags(list[1])).shader);
    try std.testing.expectEqual(@as(u64, 0), (try flags(list[1])).features);
    try std.testing.expectEqualStrings(llvm.datalayout, llvm.dataLayoutOf(&list[1].module));
}

test "f16 conversions: fptrunc and fpext with f32, int to half directly, half to int through float, bools by select and compare" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable f16;
        \\@fragment fn fs(@location(0) x: f32, @location(1) @interpolate(flat) i: i32, @location(2) @interpolate(flat) u: u32) -> @location(0) vec4f {
        \\    let h = f16(x);
        \\    let a = f16(i) + f16(u) + f16(x > 0.0) + h;
        \\    return vec4f(f32(a), f32(i32(a)), f32(u32(h)), f32(bool(h)));
        \\}
    );
    try expectLines(e.listing, &.{
        "fptrunc float %", " to half",  "sitofp i32 %",   "uitofp i32 %",   "half 1, half 0",
        "fpext half %",    " to float", "fptosi float %", "fptoui float %", "fcmp une half %",
    });
    try expectNoLines(e.listing, &.{ "fptosi half", "fptoui half" });
}

test "f16 operators and built-in functions are half instructions and the .f16 overloads of the dx.ops" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable f16;
        \\@fragment fn fs(@location(0) v: vec3h) -> @location(0) vec4h {
        \\    let a = abs(v.x) + atan2(v.x, v.y) + cos(v.x) + cosh(v.y) + sin(v.z) + exp(v.x) + log(v.y) + pow(v.x, v.y);
        \\    let b = sqrt(v.x) + inverseSqrt(v.y) + floor(v.z) + fract(v.x) + round(v.y) + v.x % v.y - v.z / v.x;
        \\    let c = min(v.x, v.y) + max(v.x, v.y) + clamp(v.z, 0, 1) + mix(v.x, v.y, 0.5) + step(v.x, v.y) + smoothstep(0, 1, v.z);
        \\    let d = length(v) + length(v.x) + dot(v.xy, v.yz) + dot(v, v) + dot(vec4h(v, 1), vec4h(1)) + normalize(v).x + cross(v, v.zxy).y + reflect(v, v.yzx).z;
        \\    return vec4h(a, b, select(c, -d, v.x < v.y), d);
        \\}
    );
    try expectLines(e.listing, &.{
        "@dx.op.unary.f16(i32 6, ",                                  "@dx.op.unary.f16(i32 17, ",
        "@dx.op.unary.f16(i32 12, ",                                 "@dx.op.unary.f16(i32 18, ",
        "@dx.op.unary.f16(i32 13, ",                                 "@dx.op.unary.f16(i32 21, ",
        "@dx.op.unary.f16(i32 23, ",                                 "@dx.op.unary.f16(i32 24, ",
        "@dx.op.unary.f16(i32 25, ",                                 "@dx.op.unary.f16(i32 27, ",
        "@dx.op.unary.f16(i32 22, ",                                 "@dx.op.unary.f16(i32 26, ",
        "@dx.op.unary.f16(i32 7, ",                                  "@dx.op.binary.f16(i32 36, ",
        "@dx.op.binary.f16(i32 35, ",                                "@dx.op.dot2.f16(i32 54, ",
        "@dx.op.dot3.f16(i32 55, ",                                  "@dx.op.dot4.f16(i32 56, ",
        "frem half %",                                               "fdiv half %",
        "fsub half -0, %",                                           "fcmp olt half %",
        "half -1.57,",                                               "@dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)",
        "@dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %", "fptrunc float %",
        "fpext half %",
    });
    // Only the IO goes through f32: the arithmetic and the 16-bit operations are half.
    try expectNoLines(e.listing, &.{ "fadd float", "fmul float", "fdiv float", "@dx.op.unary.f32", "@dx.op.binary.f32", "@dx.op.loadInput.f16", "@dx.op.storeOutput.f16" });
}

test "f16 IO is 32-bit signature elements, narrowed after the load and widened before the store: F32 in the module, float32 in ISG1, OSG1 and PSV0" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable f16;
        \\struct O { @builtin(position) p: vec4f, @location(0) c: vec2h }
        \\@vertex fn vs(@location(0) a: vec2h) -> O { return O(vec4f(vec2f(a), 0.0, 1.0), a); }
    );
    // ISG1's one element and OSG1's second (LOC0 after SV_Position) record DxilProgramSigCompType Float32 (3), as Tint's do.
    try std.testing.expectEqual(@as(u8, 3), e.parts.part("ISG1").?[8 + 16]);
    try std.testing.expectEqual(@as(u8, 3), e.parts.part("OSG1").?[8 + 16]);
    try std.testing.expectEqual(@as(u8, 3), e.parts.part("OSG1").?[8 + 32 + 16]);
    // PSV0's first element, the input, too.
    try std.testing.expectEqual(@as(u8, 3), psvElements(e)[12]);
    // The module's elements are 32-bit: the input is loaded as f32 and narrowed, the output widened and stored as f32.
    try expectLines(e.listing, &.{ "@dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)", "fptrunc float %", "fpext half %", "@dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %" });
    try expectNoLines(e.listing, &.{ "@dx.op.loadInput.f16", "@dx.op.storeOutput.f16" });
}

test "f16 in a storage buffer is read and written with the 16-bit raw buffer operations, never a 32-bit read-modify-write" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable f16;
        \\struct S { a: f16, b: vec3h, c: f32, d: vec2h, m: mat2x3h }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\@group(0) @binding(1) var<storage> r: array<vec3h>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
        \\    s.a = r[i].y;
        \\    s.b = r[i];
        \\    s.d = vec2h(f16(s.c));
        \\    s.m[1] = s.m[0];
        \\}
    );
    try expectLines(e.listing, &.{
        // r[i].y: the half at i * 8 + 2, one component at alignment 2.
        "mul i32 %",
        ", 8\n",
        "@dx.op.rawBufferLoad.f16(i32 139, %dx.types.Handle %",
        ", i32 undef, i8 1, i32 2)",
        // s.a at byte 0, s.b at byte 8 (vec3h aligns to 8), s.d at byte 20 after the f32 at 16.
        "@dx.op.rawBufferStore.f16(i32 140, %dx.types.Handle %",
        "i32 0, i32 undef, half %",
        ", half undef, half undef, half undef, i8 1, i32 2)",
        "i32 8, i32 undef, half %",
        ", half undef, i8 7, i32 2)",
        "@dx.op.bufferLoad.f32(i32 68, %dx.types.Handle %",
        "i32 16, i32 undef)",
        "i32 20, i32 undef, half %",
        // m at byte 24, its columns eight bytes apart.
        "i32 24, i32 undef, i8 7, i32 2)",
        "i32 32, i32 undef, half %",
        "%dx.types.ResRet.f16 = type { half, half, half, half, i32 }",
    });
    try expectNoLines(e.listing, &.{ "bufferStore", "bufferLoad.i32" });
    // EnableRawAndStructuredBuffers with the low precision flags.
    try std.testing.expectEqual(@as(u64, 0x80_0030), (try flags(e)).shader);
}

test "f16 in a uniform buffer is read as rows of eight halves, a dynamic index picking the half at run time" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable f16;
        \\struct U { a: f16, b: f16, c: vec2h, d: vec4h, m: mat2x2h }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) { var x = u.b + u.d.w + u.d[i] + u.m[1].y; }
    );
    try expectLines(e.listing, &.{
        "%dx.types.CBufRet.f16.8 = type { half, half, half, half, half, half, half, half }",
        "@dx.op.cbufferLoadLegacy.f16(i32 59, %dx.types.Handle %0, i32 0)",
        "@dx.op.cbufferLoadLegacy.f16(i32 59, %dx.types.Handle %0, i32 1)",
        // b is half 1 of row 0, d.w half 7; m[1].y at byte 22, half 3 of row 1.
        "extractvalue %dx.types.CBufRet.f16.8 %",
        ", 1\n",
        ", 7\n",
        ", 3\n",
        // d[i] at byte 8 + 2 * i: its half is (byte >> 1) & 7.
        ", 2\n",
        "and i32 %",
        ", 7\n",
        // 24 bytes, rounded up to two rows.
        "= i32 32\n",
    });
}

test "f16 memory: half allocas and group-shared globals aligned to 2, two bytes a half of group-shared memory" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable f16;
        \\var<workgroup> w: array<vec3h, 4>;
        \\@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) { var a: array<f16, 3>; a[i % 3] = 1h; w[i] = vec3h(a[0]); }
    );
    try expectLines(e.listing, &.{
        "@w = external addrspace(3) global [12 x half], align 2",
        "alloca [3 x half], align 2",
        "store half 1, half* %",
        "load half, half* %",
        "store half %",
    });
    try std.testing.expectEqual(@as(u32, 24), std.mem.readInt(u32, psvInfo(e, 52)[0..4], .little));
}

test "subgroup operations are wave operations, and a module that has them says so in its shader flags and SFI0" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try emitOne(a, "@compute @workgroup_size(1) fn main() { var x = 1u; }");
    const none_flags = try flags(none);
    try std.testing.expectEqual(@as(u64, 0), none_flags.shader & 0x8_0000);
    try std.testing.expectEqual(@as(u64, 0), none_flags.features & 0x4000);
    const e = try emitOne(a,
        \\enable subgroups;
        \\@group(0) @binding(0) var<storage, read_write> o: array<u32>;
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32) {
        \\  let s = i32(i);
        \\  let f = f32(i);
        \\  o[0] = subgroupAdd(i) + subgroupMul(i) + subgroupMin(i) + subgroupMax(i) + subgroupAnd(i) + subgroupOr(i) + subgroupXor(i);
        \\  o[1] = u32(subgroupMin(s)) + u32(subgroupMax(f)) + u32(subgroupAdd(f));
        \\  o[2] = subgroupInclusiveAdd(i) + subgroupExclusiveAdd(i) + subgroupInclusiveMul(i) + subgroupExclusiveMul(i);
        \\  o[3] = u32(subgroupAll(i < 9u)) + u32(subgroupAny(i < 9u)) + u32(subgroupElect()) + subgroupBallot(i < 9u).w;
        \\  o[4] = subgroupBroadcastFirst(i) + subgroupBroadcast(i, 2u) + subgroupShuffle(i, sid) + subgroupShuffleXor(i, 1u) + subgroupShuffleUp(i, 1u) + subgroupShuffleDown(i, 1u);
        \\  o[5] = ss + quadBroadcast(i, 1u) + quadSwapX(i) + quadSwapY(i) + quadSwapDiagonal(i);
        \\}
    );
    try expectLines(e.listing, &.{
        "@dx.op.waveGetLaneIndex(i32 111)",
        "@dx.op.waveGetLaneCount(i32 112)",
        "@dx.op.waveIsFirstLane(i32 110)",
        "@dx.op.waveAllTrue(i32 114,",
        "@dx.op.waveAnyTrue(i32 113,",
        "call %dx.types.fouri32 @dx.op.waveActiveBallot(i32 116,",
        "@dx.op.waveReadLaneFirst.i32(i32 118,",
        "@dx.op.waveReadLaneAt.i32(i32 117,",
        "@dx.op.quadReadLaneAt.i32(i32 122,",
        "@dx.op.quadOp.i32(i32 123,",
        // Sum 0, Product 1, Min 2, Max 3, with the sign: unsigned (1) for a u32, signed (0) for an i32 and a float.
        "@dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 0, i8 1)",
        "@dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 3, i8 1)",
        "@dx.op.waveActiveOp.f32(i32 119, ",
        "@dx.op.waveActiveBit.i32(i32 120, i32 %1, i8 0)",
        "@dx.op.waveActiveBit.i32(i32 120, i32 %1, i8 2)",
        "@dx.op.wavePrefixOp.i32(i32 121, i32 %1, i8 0, i8 1)",
        "@dx.op.wavePrefixOp.i32(i32 121, i32 %1, i8 1, i8 1)",
    });
    const f = try flags(e);
    try std.testing.expect(f.shader & 0x8_0000 != 0);
    try std.testing.expect(f.features & 0x4000 != 0);
    // The lane built-ins and the lane arithmetic of the relative shuffles come from the lane index; a quad swap is `quadOp` in
    // each direction.
    for ([_][]const u8{ "i8 0)", "i8 1)", "i8 2)" }) |direction| try expectLines(e.listing, &.{try std.fmt.allocPrint(a, "@dx.op.quadOp.i32(i32 123, i32 %1, {s}", .{direction})});
    // The module needs no more than shader model 6.0 and DXIL 1.0, and no 16-bit types.
    const p = try program(e);
    try std.testing.expectEqual(container.Version{ .major = 6, .minor = 0 }, p.model);
    try std.testing.expectEqual(container.Version{ .major = 1, .minor = 0 }, p.dxil);
    try std.testing.expectEqual(@as(u64, 0), f.features & 0x4_0000);
}

test "the subgroup built-ins of a fragment shader are wave operations too, and need no signature element" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable subgroups;
        \\@fragment fn fs(@builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32, @builtin(position) p: vec4f) -> @location(0) vec4f {
        \\  return vec4f(f32(sid), f32(ss), quadSwapX(p.x), subgroupMax(p.y));
        \\}
    );
    try expectLines(e.listing, &.{ "@dx.op.waveGetLaneIndex(i32 111)", "@dx.op.waveGetLaneCount(i32 112)", "@dx.op.quadOp.f32(i32 123,", "@dx.op.waveActiveOp.f32(i32 119," });
    const f = try flags(e);
    try std.testing.expect(f.shader & 0x8_0000 != 0 and f.features & 0x4000 != 0);
    // Only the position input (SV_Position) and the colour output (SV_Target) are signature elements.
    const isg = e.parts.part("ISG1").?;
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, isg[0..4], .little));
}

test "atomics in a storage buffer are atomicBinOp and atomicCompareExchange on its handle, at the byte offset" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\struct S { a: u32, b: array<atomic<i32>, 2>, c: atomic<u32> }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\@compute @workgroup_size(1) fn main() {
        \\  atomicStore(&s.c, 1u);
        \\  let a = atomicLoad(&s.c) + atomicAdd(&s.c, 1u) + atomicSub(&s.c, 2u) + atomicMax(&s.c, 3u) + atomicMin(&s.c, 3u);
        \\  let b = atomicAnd(&s.c, 3u) + atomicOr(&s.c, 3u) + atomicXor(&s.c, 3u) + atomicExchange(&s.c, 3u);
        \\  let c = atomicMax(&s.b[1], -1) + atomicMin(&s.b[0], -1);
        \\  let d = atomicCompareExchangeWeak(&s.c, 1u, 2u);
        \\  s.a = a + b + u32(c) + d.old_value;
        \\}
    );
    // atomicBinOp's operation: add 0, and 1, or 2 (a load is an or of zero), xor 3, signed min 4, signed max 5, unsigned min 6,
    // unsigned max 7, exchange 8 (a store); a subtraction adds the negation.
    try expectLines(e.listing, &.{
        "i32 78, %dx.types.Handle %0, i32 8, i32 12, i32 undef, i32 undef, i32 1)",
        "i32 78, %dx.types.Handle %0, i32 2, i32 12, i32 undef, i32 undef, i32 0)",
        "i32 78, %dx.types.Handle %0, i32 0, i32 12, i32 undef, i32 undef, i32 1)",
        "sub i32 0, 2",
        "i32 78, %dx.types.Handle %0, i32 7, i32 12, i32 undef, i32 undef, i32 3)",
        "i32 78, %dx.types.Handle %0, i32 6, i32 12, i32 undef, i32 undef, i32 3)",
        "i32 78, %dx.types.Handle %0, i32 1, i32 12, i32 undef, i32 undef, i32 3)",
        "i32 78, %dx.types.Handle %0, i32 3, i32 12, i32 undef, i32 undef, i32 3)",
        "i32 78, %dx.types.Handle %0, i32 5, i32 8, i32 undef, i32 undef, i32 -1)",
        "i32 78, %dx.types.Handle %0, i32 4, i32 4, i32 undef, i32 undef, i32 -1)",
        "@dx.op.atomicCompareExchange.i32(i32 79, %dx.types.Handle %0, i32 12, i32 undef, i32 undef, i32 1, i32 2)",
    });
}

test "atomics in group-shared memory are atomicrmw and cmpxchg, sequentially consistent" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\var<workgroup> w: atomic<u32>;
        \\var<workgroup> v: array<atomic<i32>, 4>;
        \\@group(0) @binding(0) var<storage, read_write> out: array<u32, 2>;
        \\@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) {
        \\  atomicStore(&w, 1u);
        \\  let a = atomicLoad(&w) + atomicAdd(&w, 1u) + atomicSub(&w, 1u) + atomicMax(&w, 2u) + atomicMin(&w, 2u);
        \\  let b = atomicAnd(&w, 3u) + atomicOr(&w, 3u) + atomicXor(&w, 3u) + atomicExchange(&w, 3u);
        \\  let c = atomicMax(&v[i], -1) + atomicMin(&v[i], -1);
        \\  let d = atomicCompareExchangeWeak(&w, 1u, 2u);
        \\  out[0] = a + b + u32(c) + d.old_value;
        \\}
    );
    try expectLines(e.listing, &.{
        "atomicrmw xchg i32 addrspace(3)* @w, i32 1 seq_cst",
        "atomicrmw or i32 addrspace(3)* @w, i32 0 seq_cst",
        "atomicrmw add i32 addrspace(3)* @w, i32 1 seq_cst",
        "atomicrmw sub i32 addrspace(3)* @w, i32 1 seq_cst",
        "atomicrmw umax i32 addrspace(3)* @w, i32 2 seq_cst",
        "atomicrmw umin i32 addrspace(3)* @w, i32 2 seq_cst",
        "atomicrmw and i32 addrspace(3)* @w, i32 3 seq_cst",
        "atomicrmw xor i32 addrspace(3)* @w, i32 3 seq_cst",
        "atomicrmw max i32 addrspace(3)*",
        "atomicrmw min i32 addrspace(3)*",
        "cmpxchg i32 addrspace(3)* @w, i32 1, i32 2 seq_cst seq_cst",
        "extractvalue",
    });
}

test "an entry point that uses 64-bit integers has the Int64Ops flag and SFI0 feature; the others stay as they are" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const list = try emitAll(arena.allocator(),
        \\enable wgz_shader_int64;
        \\var<private> p: u64 = 5lu;
        \\const folded = 7lu;
        \\@compute @workgroup_size(1) fn wide(@builtin(local_invocation_index) i: u32) { p = p * 3lu + u64(i); }
        \\@compute @workgroup_size(1) fn plain(@builtin(local_invocation_index) i: u32) { let x = i + u32(folded); }
    );
    try std.testing.expectEqual(@as(usize, 2), list.len);
    // 64-bit integers need no more than shader model 6.0.
    const w = try program(list[0]);
    try std.testing.expectEqual(container.Version{ .major = 6, .minor = 0 }, w.model);
    try expectLines(list[0].listing, &.{ "mul i64 5, 3", "zext i32 %", " to i64", "add i64 %" });
    try std.testing.expectEqual(@as(u64, 0x10_0000), (try flags(list[0])).shader & 0x10_0000);
    try std.testing.expectEqual(@as(u64, 0x8000), (try flags(list[0])).features & 0x8000);
    // The constant folded into a u32, so this entry point has no i64.
    try expectNoLines(list[1].listing, &.{"i64"});
    try std.testing.expectEqual(@as(u64, 0), (try flags(list[1])).shader & 0x10_0000);
    try std.testing.expectEqual(@as(u64, 0), (try flags(list[1])).features & 0x8000);
}

test "64-bit integer conversions: sext and zext widen, trunc narrows, the float ones take the 64-bit type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable wgz_shader_int64;
        \\@fragment fn fs(@location(0) x: f32, @location(1) @interpolate(flat) i: i32, @location(2) @interpolate(flat) u: u32) -> @location(0) vec4f {
        \\    let a = i64(i) + i64(u) + i64(x > 0.0) + i64(x);
        \\    let b = u64(i) + u64(u) + u64(x);
        \\    let c = f32(a) + f32(b);
        \\    let d = i32(a) + i32(b) + i32(u32(a) + u32(b));
        \\    return vec4f(c, f32(d), f32(bool(a)), f32(i64(b) == a));
        \\}
    );
    try expectLines(e.listing, &.{
        "sext i32 %",     " to i64",      "zext i32 %",   "zext i1 %",   "fptosi float %", " to i64",
        "fptoui float %", "sitofp i64 %", "uitofp i64 %", "trunc i64 %", " to i32",        "icmp ne i64 %",
    });
}

test "64-bit integer operators: i64 instructions, shifts by an amount widened to 64 bits" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable wgz_shader_int64;
        \\@group(0) @binding(0) var<storage, read_write> o: array<u32, 2>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) s: u32) {
        \\  var x = i64(s) - 3li;
        \\  var p = u64(s) + 7lu;
        \\  x = x / (x | 1li) % 5li;
        \\  p = p / (p | 1lu) % 5lu;
        \\  x = (x << s) >> s;
        \\  p = (p << s) >> s;
        \\  x = -x ^ (~x & x);
        \\  o[0] = u32(x < 3li) + u32(p >= 4lu) + u32(x != 1li) + u32(p == 2lu) + u32(p > 1lu);
        \\}
    );
    try expectLines(e.listing, &.{
        "sdiv i64 %",   "udiv i64 %", "srem i64 %", "urem i64 %",     "shl i64 %",      "ashr i64 %",    "lshr i64 %",
        "sub i64 0, %", "xor i64 %",  ", -1",       "icmp slt i64 %", "icmp uge i64 %", "icmp ne i64 %", "icmp ugt i64 %",
        "and i32 %",    ", 63",
    });
}

test "64-bit integer built-in functions: the dx.op binary overloads on i64, abs as a maximum with the negation" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable wgz_shader_int64;
        \\@group(0) @binding(0) var<storage, read_write> o: array<u32, 2>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) s: u32) {
        \\  let x = i64(s) - 3li;
        \\  let p = u64(s);
        \\  let a = abs(x) + min(x, 3li) + max(x, 4li) + clamp(x, -1li, 1li);
        \\  let b = min(p, 3lu) + max(p, 4lu) + clamp(p, 1lu, 2lu) + select(p, 8lu, s > 1u);
        \\  o[0] = u32(a) + u32(b) + u32(dot(vec2<u64>(p, p), vec2<u64>(p, 1lu)));
        \\}
    );
    try expectLines(e.listing, &.{
        "@dx.op.binary.i64(i32 37,", "@dx.op.binary.i64(i32 38,", "@dx.op.binary.i64(i32 39,", "@dx.op.binary.i64(i32 40,",
        "select i1 %",               "mul i64 %",
    });
}

test "64-bit integers in a storage buffer are two 32-bit words, low first, joined by shifts and ors" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable wgz_shader_int64;
        \\struct S { a: u32, b: u64, c: vec2<i64> }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\@compute @workgroup_size(1) fn main() {
        \\  s.b = s.b + 1lu;
        \\  s.c = s.c + vec2<i64>(1li, 2li);
        \\}
    );
    // The words of b at 8 and 12, of c at 16 to 31: loaded and stored with the 32-bit operations.
    try expectLines(e.listing, &.{
        "@dx.op.bufferLoad.i32(i32 68,", "i32 8,",      "i32 16,",                        "zext i32 %", "shl i64 %", "or i64 %",
        "lshr i64 %",                    "trunc i64 %", "@dx.op.bufferStore.i32(i32 69,",
    });
    try expectNoLines(e.listing, &.{ "rawBufferLoad.i64", "bufferLoad.i64", "bufferStore.i64" });
}

test "64-bit integers in a uniform buffer are two words of a row, joined" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable wgz_shader_int64;
        \\struct U { a: u32, b: u64, c: vec2<u64> }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@group(0) @binding(1) var<storage, read_write> o: array<u32, 2>;
        \\@compute @workgroup_size(1) fn main() { o[0] = u32(u.b + u.c.y); }
    );
    try expectLines(e.listing, &.{ "@dx.op.cbufferLoadLegacy.i32(i32 59,", "zext i32 %", "shl i64 %", "or i64 %" });
}

test "64-bit integers in private and group-shared memory are i64 allocas and globals, aligned to 8" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable wgz_shader_int64;
        \\var<workgroup> w: array<u64, 4>;
        \\@group(0) @binding(0) var<storage, read_write> o: array<u32, 2>;
        \\@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) {
        \\  var l: array<i64, 3>;
        \\  l[i % 3u] = i64(i);
        \\  w[i] = u64(l[2]);
        \\  workgroupBarrier();
        \\  o[0] = u32(w[(i + 1u) % 4u] + u64(l[0]));
        \\}
    );
    try expectLines(e.listing, &.{ "alloca [3 x i64]", "[4 x i64] addrspace(3)*" });
    var m = e.module;
    try std.testing.expectEqual(@as(u32, 8), llvm.alignOf(&m, try m.int(arena.allocator(), 64)));
}

test "atomics on 64-bit integers: atomicBinOp.i64 on a storage buffer, atomicrmw and cmpxchg i64 in group-shared memory, shader model 6.6" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try emitOne(a,
        \\enable wgz_shader_int64, wgz_shader_int64_atomics;
        \\struct S { a: atomic<u64>, b: array<atomic<i64>, 2> }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\var<workgroup> w: atomic<u64>;
        \\var<workgroup> v: array<atomic<i64>, 4>;
        \\@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) {
        \\  atomicStore(&s.a, 1lu);
        \\  let a = atomicLoad(&s.a) + atomicAdd(&s.a, 1lu) + atomicSub(&s.a, 2lu) + atomicMax(&s.a, 3lu) + atomicMin(&s.a, 3lu);
        \\  let b = atomicAnd(&s.a, 3lu) + atomicOr(&s.a, 3lu) + atomicXor(&s.a, 3lu) + atomicExchange(&s.a, 3lu);
        \\  let c = atomicMax(&s.b[1], -1li) + atomicMin(&s.b[0], -1li);
        \\  let d = atomicCompareExchangeWeak(&s.a, 1lu, 2lu);
        \\  atomicStore(&w, 1lu);
        \\  let f = atomicLoad(&w) + atomicAdd(&w, 1lu) + atomicSub(&w, 1lu) + atomicMax(&w, 2lu) + atomicMin(&w, 2lu);
        \\  let g = atomicAnd(&w, 3lu) + atomicOr(&w, 3lu) + atomicXor(&w, 3lu) + atomicExchange(&w, 3lu);
        \\  let h = atomicMax(&v[i], -1li) + atomicMin(&v[i], -1li);
        \\  let j = atomicCompareExchangeWeak(&w, 1lu, 2lu);
        \\  atomicStore(&s.a, a + b + u64(c) + d.old_value + f + g + u64(h) + j.old_value);
        \\}
    );
    try expectLines(e.listing, &.{
        "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 8,",    "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 2,",
        "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 7,",    "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 5,",
        "@dx.op.atomicCompareExchange.i64(i32 79, %dx.types.Handle %1,", "sub i64 0, 2",
        "atomicrmw xchg i64 addrspace(3)* @w, i64 1 seq_cst",            "atomicrmw umax i64 addrspace(3)* @w, i64 2 seq_cst",
        "atomicrmw max i64 addrspace(3)*",                               "cmpxchg i64 addrspace(3)* @w, i64 1, i64 2 seq_cst seq_cst",
        // The rest of the operations of the buffer's overload (add 0, and 1, xor 3, signed min 4, unsigned min 6) and of the
        // group-shared one, whose signed and unsigned minimums and arithmetic are `atomicrmw`s of their own.
        "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 0,",    "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 1,",
        "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 3,",    "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 4,",
        "@dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 6,",    "atomicrmw umin i64 addrspace(3)* @w, i64 2 seq_cst",
        "atomicrmw min i64 addrspace(3)*",                               "atomicrmw add i64 addrspace(3)* @w, i64 1 seq_cst",
        "atomicrmw sub i64 addrspace(3)* @w, i64 1 seq_cst",             "atomicrmw and i64 addrspace(3)* @w, i64 3 seq_cst",
        "atomicrmw or i64 addrspace(3)* @w, i64 3 seq_cst",              "atomicrmw xor i64 addrspace(3)* @w, i64 3 seq_cst",
    });
    const p = try program(e);
    try std.testing.expectEqual(container.Version{ .major = 6, .minor = 6 }, p.model);
    try std.testing.expectEqual(container.Version{ .major = 1, .minor = 6 }, p.dxil);
    // Int64Ops and AtomicInt64OnGroupShared; the group-shared 64-bit atomics' feature in SFI0.
    try std.testing.expectEqual(@as(u64, 0x1010_0000), (try flags(e)).shader & 0x1010_0000);
    try std.testing.expectEqual(@as(u64, 0x80_8000), (try flags(e)).features & 0x80_8000);
}

test "at shader model 6.6 every handle is made by binding and annotated with its properties, never by CreateHandle" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = for (cases.all) |case| {
        if (std.mem.eql(u8, case.phase, "lower") and std.mem.eql(u8, case.name, "int64_atomics_resources")) break case.text;
    } else return error.TestUnexpectedResult;
    const e = try emitOne(a, source);
    const p = try program(e);
    try std.testing.expectEqual(container.Version{ .major = 6, .minor = 6 }, p.model);
    try expectNoLines(e.listing, &.{"@dx.op.createHandle("});
    // Each resource: its register range and class, then its kind (a UAV adds 0x1000), a texture's component type and count (f32 is
    // 9, four channels 1033) or a CBV's size.
    try expectLines(e.listing, &.{
        "@dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 0, i32 0, i32 0, i8 2], i32 0, i1 false)",
        "%dx.types.ResourceProperties [i32 13, i32 16]",
        "%dx.types.ResBind [i32 1, i32 1, i32 0, i8 1], i32 1, i1 false)",
        "%dx.types.ResourceProperties [i32 4107, i32 0]",
        "%dx.types.ResBind [i32 2, i32 2, i32 0, i8 0], i32 2, i1 false)",
        "%dx.types.ResourceProperties [i32 2, i32 1033]",
        "%dx.types.ResBind [i32 3, i32 3, i32 0, i8 3], i32 3, i1 false)",
        "%dx.types.ResourceProperties [i32 14, i32 0]",
        "%dx.types.ResBind [i32 4, i32 4, i32 0, i8 1], i32 4, i1 false)",
        "%dx.types.ResourceProperties [i32 4098, i32 1033]",
        "%dx.types.ResBind [i32 7, i32 7, i32 0, i8 0], i32 7, i1 false)",
        "%dx.types.ResourceProperties [i32 11, i32 0]",
        // The binding array: its registers 5 and 6, the element picked at run time.
        "%dx.types.ResBind [i32 5, i32 6, i32 0, i8 0], i32 %",
        "@dx.op.annotateHandle(i32 216,",
    });
    // The UAV the atomic touches says so in PSV0.
    var atomic_uavs: usize = 0;
    for (try bindings(a, e)) |b| atomic_uavs += @intFromBool(b.atomic64);
    try std.testing.expectEqual(@as(usize, 1), atomic_uavs);
}

test "64-bit integers convert to f16 by sitofp and uitofp, as the 32-bit ones do" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitOne(arena.allocator(),
        \\enable wgz_shader_int64;
        \\enable f16;
        \\fn f(x: i64, y: u64) -> f16 { return f16(x) + f16(y); }
    );
    try expectLines(e.listing, &.{ "sitofp i64 0 to half", "uitofp i64 0 to half" });
}
