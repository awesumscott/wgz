//! Unit tests of the emitter's output, asserted through `reader.zig` (docs/design/spirv-emitter.md, "Slices", slice 2).
const std = @import("std");
const wgsl = @import("../wgsl.zig");
const spirv = @import("spirv.zig");
const spec = spirv.spec;
const reader = spirv.reader;

const Inst = reader.Inst;

/// A module compiled from `text` and emitted; everything lives in the test's arena.
const Emitted = struct {
    words: []const u32,
    insts: []const Inst,

    fn has(e: Emitted, op: spec.Op) bool {
        return reader.count(e.insts, op) > 0;
    }

    /// Whether `id` carries decoration `d` (with `operand` when given).
    fn decorated(e: Emitted, id: u32, d: spec.Decoration, operand: ?u32) bool {
        for (e.insts) |i| {
            if (i.op != .Decorate or i.operands[0] != id or i.operands[1] != @backingInt(d)) continue;
            if (operand == null or (i.operands.len > 2 and i.operands[2] == operand.?)) return true;
        }
        return false;
    }

    /// Whether member `m` of struct `id` carries decoration `d` (with `operand` when given).
    fn memberDecorated(e: Emitted, id: u32, m: u32, d: spec.Decoration, operand: ?u32) bool {
        for (e.insts) |i| {
            if (i.op != .MemberDecorate or i.operands[0] != id or i.operands[1] != m or i.operands[2] != @backingInt(d)) continue;
            if (operand == null or (i.operands.len > 3 and i.operands[3] == operand.?)) return true;
        }
        return false;
    }

    fn capability(e: Emitted, c: spec.Capability) bool {
        return reader.findWith(e.insts, .Capability, 0, @backingInt(c)) != null;
    }

    /// The `Input` or `Output` variables of the module that carry `BuiltIn b`.
    fn builtinVar(e: Emitted, b: spec.BuiltIn) ?u32 {
        for (e.insts) |i| {
            if (i.op == .Decorate and i.operands[1] == @backingInt(spec.Decoration.BuiltIn) and i.operands[2] == @backingInt(b)) return i.operands[0];
        }
        return null;
    }

    /// The variable carrying `Location n` in storage class `sc`.
    fn locationVar(e: Emitted, n: u32, sc: spec.StorageClass) ?u32 {
        for (e.insts) |i| {
            if (i.op != .Decorate or i.operands[1] != @backingInt(spec.Decoration.Location) or i.operands[2] != n) continue;
            const v = reader.findWith(e.insts, .Variable, 1, i.operands[0]) orelse continue;
            if (v.operands[2] == @backingInt(sc)) return i.operands[0];
        }
        return null;
    }

    fn instOf(e: Emitted, op: spec.Op, at: usize, id: u32) Inst {
        return reader.findWith(e.insts, op, at, id).?;
    }
};

fn emitWith(arena: std.mem.Allocator, text: []const u8, opts: spirv.Options) !Emitted {
    const result = try wgsl.compile(arena, .{ .path = "t.wgsl", .text = text });
    const module = result.module orelse {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        result.render(&w, .{ .path = "t.wgsl", .text = text }) catch {};
        std.debug.print("{s}\n", .{w.buffered()});
        return error.TestUnexpectedResult;
    };
    try std.testing.expect((try wgsl.ir_verify.verify(arena, &module)) == null);
    const out = try spirv.emit(arena, &module, opts);
    const insts = try reader.decode(arena, out.words);
    try expectMemoryTyped(arena, insts);
    return .{ .words = out.words, .insts = insts };
}

/// Fails, naming the instruction, unless `check.memory` passes `insts`.
fn expectMemoryTyped(arena: std.mem.Allocator, insts: []const Inst) !void {
    if (try spirv.check.memory(arena, insts)) |why| {
        std.debug.print("{s}\n", .{why});
        return error.TestUnexpectedResult;
    }
}

/// `text` compiled, verified, put through `samples.unclamp` and emitted.
fn emitUnclamped(arena: std.mem.Allocator, text: []const u8) !Emitted {
    const result = try wgsl.compile(arena, .{ .path = "t.wgsl", .text = text });
    var module = result.module.?;
    try std.testing.expect((try wgsl.ir_verify.verify(arena, &module)) == null);
    spirv.samples.unclamp(&module);
    const out = try spirv.emit(arena, &module, .{});
    const insts = try reader.decode(arena, out.words);
    try expectMemoryTyped(arena, insts);
    return .{ .words = out.words, .insts = insts };
}

fn emitText(arena: std.mem.Allocator, text: []const u8) !Emitted {
    return emitWith(arena, text, .{});
}

test "a struct that is a uniform root and a function value gives a block struct and a plain one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct S { a: vec4f, b: f32 }
        \\@group(1) @binding(2) var<uniform> u: S;
        \\fn id(s: S) -> S { return s; }
        \\@compute @workgroup_size(1) fn main() { var l = id(u); }
    );
    var block: ?u32 = null;
    var plain: ?u32 = null;
    for (e.insts) |i| {
        if (i.op != .TypeStruct) continue;
        const name = reader.nameOf(e.insts, i.operands[0]) orelse continue;
        if (!std.mem.eql(u8, name, "S")) continue;
        if (e.decorated(i.operands[0], .Block, null)) block = i.operands[0] else plain = i.operands[0];
    }
    try std.testing.expect(block != null and plain != null);
    try std.testing.expect(!e.memberDecorated(plain.?, 0, .Offset, null));
    try std.testing.expect(e.memberDecorated(block.?, 0, .Offset, 0));
    try std.testing.expect(e.memberDecorated(block.?, 1, .Offset, 16));
    const u = reader.idNamed(e.insts, "u").?;
    try std.testing.expect(e.decorated(u, .DescriptorSet, 1));
    try std.testing.expect(e.decorated(u, .Binding, 2));
    // The uniform's value meets a plain parameter: the block struct is taken apart and rebuilt.
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .CompositeConstruct));
}

test "offsets, and matrix stride 8 for a two-row matrix member" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct U { v: f32, m: mat2x2f, n: mat3x3f, a: array<mat2x2f, 2> }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@compute @workgroup_size(1) fn main() { var x = u; }
    );
    var block: u32 = 0;
    for (e.insts) |i| {
        if (i.op == .TypeStruct and e.decorated(i.operands[0], .Block, null)) block = i.operands[0];
    }
    try std.testing.expect(block != 0);
    try std.testing.expect(!e.memberDecorated(block, 0, .MatrixStride, null));
    try std.testing.expect(e.memberDecorated(block, 1, .Offset, 8));
    try std.testing.expect(e.memberDecorated(block, 1, .ColMajor, null));
    try std.testing.expect(e.memberDecorated(block, 1, .MatrixStride, 8));
    try std.testing.expect(e.memberDecorated(block, 2, .Offset, 32));
    try std.testing.expect(e.memberDecorated(block, 2, .MatrixStride, 16));
    try std.testing.expect(e.memberDecorated(block, 3, .MatrixStride, 8));
    // An array of matrices stands for its elements in the member's decoration, and has its own stride.
    try std.testing.expect(e.has(.TypeArray));
    var strides: usize = 0;
    for (e.insts) |i| {
        if (i.op == .Decorate and i.operands[1] == @backingInt(spec.Decoration.ArrayStride)) {
            try std.testing.expectEqual(@as(u32, 16), i.operands[2]);
            strides += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 1), strides);
}

test "a buffer that is not a struct is wrapped in a block struct, reached by an access chain" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@group(0) @binding(0) var<storage, read_write> buf: array<u32>;
        \\@compute @workgroup_size(1) fn main() { buf[1] = 7u; }
    );
    // One runtime array, the explicit one: the access chains point at the wrapper's member, not at a plain copy.
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .TypeRuntimeArray));
    const runtime = e.insts[
        blk: {
            for (e.insts, 0..) |i, k| if (i.op == .TypeRuntimeArray) break :blk k;
            return error.TestUnexpectedResult;
        }
    ];
    try std.testing.expect(e.decorated(runtime.operands[0], .ArrayStride, 4));
    const wrapper = e.instOf(.TypeStruct, 1, runtime.operands[0]);
    try std.testing.expect(e.decorated(wrapper.operands[0], .Block, null));
    try std.testing.expect(e.memberDecorated(wrapper.operands[0], 0, .Offset, 0));
    const buf = reader.idNamed(e.insts, "buf").?;
    try std.testing.expect(!e.decorated(buf, .NonWritable, null));
    // &buf is the access chain to member 0, and buf[1] one more.
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .AccessChain));
    const first = e.instOf(.AccessChain, 2, buf);
    try std.testing.expectEqual(@as(usize, 4), first.operands.len);
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .Store));
}

test "storage read is NonWritable, and a struct root needs no wrapper" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct S { x: array<vec4f>, }
        \\@group(0) @binding(0) var<storage, read> a: S;
        \\@group(0) @binding(1) var<storage, read_write> b: S;
        \\@compute @workgroup_size(1) fn main() { var l = a.x[0]; b.x[0] = l; }
    );
    try std.testing.expect(e.decorated(reader.idNamed(e.insts, "a").?, .NonWritable, null));
    try std.testing.expect(!e.decorated(reader.idNamed(e.insts, "b").?, .NonWritable, null));
    var blocks: usize = 0;
    for (e.insts) |i| {
        if (i.op == .Decorate and i.operands[1] == @backingInt(spec.Decoration.Block)) blocks += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), blocks);
    try std.testing.expect(e.has(.TypeRuntimeArray));
    try std.testing.expect(!e.capability(.ImageQuery));
}

test "integer fragment inputs are Flat; vertex inputs carry only their location" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const f = try emitText(arena.allocator(),
        \\@fragment fn fs(@location(0) @interpolate(flat) id: u32, @location(1) c: vec4f, @builtin(sample_index) si: u32, @builtin(front_facing) ff: bool) {}
    );
    try std.testing.expect(f.decorated(f.locationVar(0, .Input).?, .Flat, null));
    try std.testing.expect(!f.decorated(f.locationVar(1, .Input).?, .Flat, null));
    try std.testing.expect(f.decorated(f.builtinVar(.SampleId).?, .Flat, null));
    try std.testing.expect(!f.decorated(f.builtinVar(.FrontFacing).?, .Flat, null));
    try std.testing.expect(f.capability(.SampleRateShading));
    const v = try emitText(arena.allocator(),
        \\@vertex fn vs(@location(0) i: u32, @location(1) @interpolate(flat) j: vec2i, @builtin(vertex_index) vi: u32) -> @builtin(position) vec4f { return vec4f(); }
    );
    for ([_]u32{ 0, 1 }) |n| {
        const id = v.locationVar(n, .Input).?;
        for ([_]spec.Decoration{ .Flat, .NoPerspective, .Centroid, .Sample }) |d| try std.testing.expect(!v.decorated(id, d, null));
    }
    try std.testing.expect(!v.decorated(v.builtinVar(.VertexIndex).?, .Flat, null));
    try std.testing.expect(!v.capability(.SampleRateShading));
}

test "vertex outputs and fragment inputs get their interpolation, builtins map per stage" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct V {
        \\  @builtin(position) @invariant p: vec4f,
        \\  @location(0) @interpolate(linear, centroid) a: f32,
        \\  @location(1) @interpolate(perspective, sample) b: f32,
        \\  @location(2) @interpolate(flat) c: u32,
        \\  @location(3) d: vec2f,
        \\}
        \\@vertex fn vs() -> V { var o: V; return o; }
        \\@fragment fn fs(v: V) {}
    );
    const out_a = e.locationVar(0, .Output).?;
    try std.testing.expect(e.decorated(out_a, .NoPerspective, null) and e.decorated(out_a, .Centroid, null));
    const out_b = e.locationVar(1, .Output).?;
    try std.testing.expect(e.decorated(out_b, .Sample, null) and !e.decorated(out_b, .NoPerspective, null));
    try std.testing.expect(e.decorated(e.locationVar(2, .Output).?, .Flat, null));
    const out_d = e.locationVar(3, .Output).?;
    for ([_]spec.Decoration{ .Flat, .NoPerspective, .Centroid, .Sample }) |d| try std.testing.expect(!e.decorated(out_d, d, null));
    const in_a = e.locationVar(0, .Input).?;
    try std.testing.expect(e.decorated(in_a, .NoPerspective, null) and e.decorated(in_a, .Centroid, null));
    try std.testing.expect(e.decorated(e.locationVar(2, .Input).?, .Flat, null));
    // position: Position on the vertex output (Invariant), FragCoord on the fragment input (no Invariant).
    const position = e.builtinVar(.Position).?;
    try std.testing.expect(e.decorated(position, .Invariant, null));
    const frag_coord = e.builtinVar(.FragCoord).?;
    try std.testing.expect(!e.decorated(frag_coord, .Invariant, null));
    try std.testing.expect(e.capability(.SampleRateShading));
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .EntryPoint));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ExecutionMode));
    // Each entry point lists exactly its own Input and Output variables.
    for (e.insts) |i| {
        if (i.op != .EntryPoint) continue;
        const name = i.string(2);
        const interface = i.operands[name.next..];
        if (std.mem.eql(u8, name.text, "vs")) try std.testing.expectEqual(@as(usize, 5), interface.len);
        if (std.mem.eql(u8, name.text, "fs")) try std.testing.expectEqual(@as(usize, 5), interface.len);
    }
}

test "frag_depth sets DepthReplacing; sample_mask is an array of one u32 reached through an access chain" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct O { @builtin(frag_depth) d: f32, @builtin(sample_mask) m: u32, @location(0) c: vec4f }
        \\@fragment fn fs(@builtin(sample_mask) m: u32) -> O { var o: O; o.m = m; return o; }
    );
    const modes = reader.count(e.insts, .ExecutionMode);
    try std.testing.expectEqual(@as(usize, 2), modes);
    try std.testing.expect(reader.findWith(e.insts, .ExecutionMode, 1, @backingInt(spec.ExecutionMode.DepthReplacing)) != null);
    try std.testing.expect(reader.findWith(e.insts, .ExecutionMode, 1, @backingInt(spec.ExecutionMode.OriginUpperLeft)) != null);
    // The input and the output sample mask are one-element arrays whose element 0 the wrapper loads or stores.
    var mask_vars: usize = 0;
    for (e.insts) |i| {
        if (i.op != .Decorate or i.operands[1] != @backingInt(spec.Decoration.BuiltIn) or i.operands[2] != @backingInt(spec.BuiltIn.SampleMask)) continue;
        mask_vars += 1;
        const variable = e.instOf(.Variable, 1, i.operands[0]);
        const pointer = e.instOf(.TypePointer, 0, variable.operands[0]);
        try std.testing.expectEqual(@as(usize, 3), e.instOf(.TypeArray, 0, pointer.operands[2]).operands.len);
        _ = e.instOf(.AccessChain, 2, i.operands[0]);
    }
    try std.testing.expectEqual(@as(usize, 2), mask_vars);
}

test "compute entry points get LocalSize and their builtins" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@compute @workgroup_size(4, 2) fn main(@builtin(local_invocation_id) a: vec3u, @builtin(local_invocation_index) b: u32,
        \\  @builtin(global_invocation_id) c: vec3u, @builtin(workgroup_id) d: vec3u, @builtin(num_workgroups) f: vec3u) {}
    );
    const mode = reader.findWith(e.insts, .ExecutionMode, 1, @backingInt(spec.ExecutionMode.LocalSize)).?;
    try std.testing.expectEqualSlices(u32, &.{ 4, 2, 1 }, mode.operands[2..5]);
    for ([_]spec.BuiltIn{ .LocalInvocationId, .LocalInvocationIndex, .GlobalInvocationId, .WorkgroupId, .NumWorkgroups }) |b| {
        try std.testing.expect(e.builtinVar(b) != null);
    }
    const entry = reader.findWith(e.insts, .EntryPoint, 0, @backingInt(spec.ExecutionModel.GLCompute)).?;
    try std.testing.expectEqualStrings("main", entry.string(2).text);
    try std.testing.expectEqual(@as(usize, 5), entry.operands.len - entry.string(2).next);
}

test "only reachable functions are emitted, and debug names can be left out" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source =
        \\fn unused(x: u32) -> u32 { return x; }
        \\fn helper(x: u32) -> u32 { return x; }
        \\var<private> counter: u32 = 3u;
        \\@compute @workgroup_size(1) fn main() { var l: u32 = helper(counter); }
    ;
    const named = try emitText(arena.allocator(), source);
    try std.testing.expectEqual(@as(usize, 3), reader.count(named.insts, .Function)); // helper, main, main's wrapper
    try std.testing.expect(reader.idNamed(named.insts, "unused") == null);
    try std.testing.expect(reader.idNamed(named.insts, "helper") != null);
    try std.testing.expect(reader.idNamed(named.insts, "counter") != null);
    try std.testing.expect(reader.idNamed(named.insts, "l") != null);
    const bare = try emitWith(arena.allocator(), source, .{ .debug_names = false });
    try std.testing.expectEqual(@as(usize, 0), reader.count(bare.insts, .Name));
    try std.testing.expectEqual(@as(usize, 0), reader.count(bare.insts, .MemberName));
    try std.testing.expectEqual(named.insts.len - reader.count(named.insts, .Name), bare.insts.len);
    // every_function keeps unused, and needs no Linkage while there is an entry point.
    const every = try emitWith(arena.allocator(), source, .{ .every_function = true });
    try std.testing.expectEqual(@as(usize, 4), reader.count(every.insts, .Function));
    try std.testing.expect(reader.idNamed(every.insts, "unused") != null);
    try std.testing.expect(!every.capability(.Linkage));
}

test "every_function emits a module without an entry point, declaring Linkage" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const source = "fn f(x: u32) -> u32 { return x; }\nfn g() -> u32 { return f(1u); }";
    const lone = try emitWith(arena.allocator(), source, .{ .every_function = true });
    try std.testing.expectEqual(@as(usize, 2), reader.count(lone.insts, .Function));
    try std.testing.expectEqual(@as(usize, 0), reader.count(lone.insts, .EntryPoint));
    try std.testing.expect(lone.capability(.Linkage));
    // By default such a module holds no function at all.
    const none = try emitText(arena.allocator(), source);
    try std.testing.expectEqual(@as(usize, 0), reader.count(none.insts, .Function));
    try std.testing.expect(!none.capability(.Linkage));
}

test "globals of every address space, with their initializers and decorations" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\var<private> p: vec2f = vec2f(1.0, 2.0);
        \\var<workgroup> w: array<u32, 4>;
        \\@group(0) @binding(0) var s: sampler;
        \\@group(0) @binding(1) var t: texture_2d<f32>;
        \\@group(0) @binding(2) var st: texture_storage_2d<r32float, write>;
        \\@group(0) @binding(3) var<uniform> u: vec4f;
        \\fn take(a: sampler, b: texture_2d<f32>, c: texture_storage_2d<r32float, write>) {}
        \\@compute @workgroup_size(1) fn main() {
        \\  take(s, t, st);
        \\  w[2] = 5u;
        \\  p = vec2f(0.0);
        \\  var x = u;
        \\}
    );
    const p = e.instOf(.Variable, 1, reader.idNamed(e.insts, "p").?);
    try std.testing.expectEqual(@as(u32, @backingInt(spec.StorageClass.Private)), p.operands[2]);
    try std.testing.expectEqual(@as(usize, 4), p.operands.len); // an initializer
    const w = e.instOf(.Variable, 1, reader.idNamed(e.insts, "w").?);
    try std.testing.expectEqual(@as(u32, @backingInt(spec.StorageClass.Workgroup)), w.operands[2]);
    try std.testing.expect(e.instOf(.ConstantNull, 1, w.operands[3]).operands.len == 2);
    const s = reader.idNamed(e.insts, "s").?;
    const t = reader.idNamed(e.insts, "t").?;
    const st = reader.idNamed(e.insts, "st").?;
    try std.testing.expect(e.decorated(s, .Binding, 0) and e.decorated(t, .Binding, 1) and e.decorated(st, .Binding, 2));
    try std.testing.expect(e.decorated(st, .NonReadable, null) and !e.decorated(st, .NonWritable, null));
    try std.testing.expect(!e.decorated(t, .NonReadable, null));
    try std.testing.expectEqual(@as(u32, @backingInt(spec.StorageClass.UniformConstant)), e.instOf(.Variable, 1, s).operands[2]);
    try std.testing.expect(e.has(.TypeSampler));
    // texture_2d<f32>: sampled = 1; storage r32float write: sampled = 2, R32f.
    var images: usize = 0;
    for (e.insts) |i| {
        if (i.op != .TypeImage) continue;
        images += 1;
        try std.testing.expectEqual(@as(u32, @backingInt(spec.Dim.@"2D")), i.operands[2]);
        const sampled = i.operands[6];
        try std.testing.expect(sampled == 1 or sampled == 2);
        if (sampled == 2) try std.testing.expectEqual(@as(u32, @backingInt(spec.ImageFormat.R32f)), i.operands[7]);
    }
    try std.testing.expectEqual(@as(usize, 2), images);
    try std.testing.expect(!e.capability(.StorageImageExtendedFormats));
    const u = reader.idNamed(e.insts, "u").?;
    try std.testing.expectEqual(@as(u32, @backingInt(spec.StorageClass.Uniform)), e.instOf(.Variable, 1, u).operands[2]);
}

test "storage texture formats add exactly their capabilities" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const template =
        \\@group(0) @binding(0) var t: texture_storage_2d<FMT, write>;
        \\fn take(c: texture_storage_2d<FMT, write>) {}
        \\@compute @workgroup_size(1) fn main() { take(t); }
    ;
    const cases = [_]struct { fmt: []const u8, image: spec.ImageFormat, extended: bool, no_format: bool }{
        .{ .fmt = "rgba8unorm", .image = .Rgba8, .extended = false, .no_format = false },
        .{ .fmt = "rgba32uint", .image = .Rgba32ui, .extended = false, .no_format = false },
        .{ .fmt = "r32sint", .image = .R32i, .extended = false, .no_format = false },
        .{ .fmt = "rg32float", .image = .Rg32f, .extended = true, .no_format = false },
        .{ .fmt = "rg11b10ufloat", .image = .R11fG11fB10f, .extended = true, .no_format = false },
        .{ .fmt = "bgra8unorm", .image = .Unknown, .extended = false, .no_format = true },
    };
    for (cases) |c| {
        const text = try std.mem.replaceOwned(u8, arena.allocator(), template, "FMT", c.fmt);
        const e = try emitText(arena.allocator(), text);
        const image = reader.decode(arena.allocator(), e.words) catch unreachable;
        for (image) |i| {
            if (i.op == .TypeImage) try std.testing.expectEqual(@backingInt(c.image), i.operands[7]);
        }
        try std.testing.expectEqual(c.extended, e.capability(.StorageImageExtendedFormats));
        try std.testing.expectEqual(c.no_format, e.capability(.StorageImageWriteWithoutFormat));
    }
}

test "constants are interned in the layout of their use, so a store to a buffer converts nothing" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct S { a: array<vec3f, 2>, b: f32 }
        \\@group(0) @binding(0) var<storage, read_write> dst: S;
        \\var<private> pv: S = S(array<vec3f, 2>(vec3f(1.0), vec3f(2.0)), 4.0);
        \\@compute @workgroup_size(1) fn main() { dst = S(array<vec3f, 2>(vec3f(1.0), vec3f(2.0)), 4.0); pv.b = 1.0; }
    );
    try std.testing.expectEqual(@as(usize, 0), reader.count(e.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 0), reader.count(e.insts, .CompositeConstruct));
    // The initializer of the private variable is a plain struct constant, the stored value an explicit one: two struct types, two arrays.
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .TypeStruct));
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .TypeArray));
}

test "values change layout where they meet a pointer or a parameter of another one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct S { a: array<f32, 2>, b: f32 }
        \\@group(0) @binding(0) var<storage, read_write> src: S;
        \\@group(0) @binding(1) var<storage, read_write> dst: S;
        \\var<private> pv: S;
        \\fn take(s: S) -> S { return s; }
        \\@compute @workgroup_size(1) fn main() {
        \\  dst = src;
        \\  pv = src;
        \\  src = pv;
        \\  dst = take(src);
        \\}
    );
    // dst = src: same layout, no conversion. pv = src and take(src): block to plain. src = pv and dst = take(..): plain to block.
    // Each conversion of S extracts a (nested) array of two and the member b, and constructs the array and the struct.
    // Four conversions of S, each an array of two floats and a float taken apart and rebuilt (two constructs): the loads of
    // pv = src, take(src) and the stores of src = pv and dst = take(..); dst = src converts nothing.
    try std.testing.expectEqual(@as(usize, 8), reader.count(e.insts, .CompositeConstruct));
    try std.testing.expectEqual(@as(usize, 16), reader.count(e.insts, .CompositeExtract));
}

test "constants of every scalar and composite type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\var<private> t: bool = true;
        \\var<private> f: bool = false;
        \\var<private> i: i32 = -5;
        \\var<private> u: u32 = 7u;
        \\var<private> x: f32 = 1.5;
        \\var<private> v: vec3<u32> = vec3<u32>(1u, 2u, 3u);
        \\var<private> m: mat2x3f = mat2x3f(1, 2, 3, 4, 5, 6);
        \\var<private> a: array<i32, 3> = array<i32, 3>(1, 2, 3);
        \\var<private> z: array<f32, 100>;
        \\@compute @workgroup_size(1) fn main() { t = f; i = i; u = u; x = x; v = v; m = m; a = a; z = z; }
    );
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ConstantTrue));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ConstantFalse));
    var minus_five = false;
    var one_point_five = false;
    for (e.insts) |inst| {
        if (inst.op != .Constant) continue;
        minus_five = minus_five or inst.operands[2] == @as(u32, @bitCast(@as(i32, -5)));
        one_point_five = one_point_five or inst.operands[2] == @as(u32, @bitCast(@as(f32, 1.5)));
    }
    try std.testing.expect(minus_five and one_point_five);
    // The zero array is one composite of 100 equal parts, the matrix a composite of its columns.
    var wide: usize = 0;
    for (e.insts) |inst| {
        if (inst.op == .ConstantComposite and inst.operands.len == 2 + 100) wide += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), wide);
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .TypeMatrix));
}

test "a dynamic index into a runtime array is one access chain" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@group(0) @binding(0) var<storage, read_write> buf: array<vec4f>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) { buf[i].y = 2.0; }
    );
    // &buf, &buf[i], &buf[i].y
    try std.testing.expectEqual(@as(usize, 3), reader.count(e.insts, .AccessChain));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .Store));
}

test "loads and stores through buffer pointers keep the buffer's layout and convert where they meet a plain variable" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const u = try emitText(arena.allocator(),
        \\@group(0) @binding(0) var<uniform> u: array<vec4f, 2>;
        \\@compute @workgroup_size(1) fn main() { var x = u; }
    );
    // The load reads the explicit array through the wrapper's member; the local takes a plain copy built from its two elements.
    try std.testing.expectEqual(@as(usize, 2), reader.count(u.insts, .TypeArray));
    try std.testing.expectEqual(@as(usize, 2), reader.count(u.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 1), reader.count(u.insts, .CompositeConstruct));
    const s = try emitText(arena.allocator(),
        \\struct S { x: array<array<f32, 2>> }
        \\@group(0) @binding(0) var<storage, read_write> b: S;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) { var l = b.x[i]; b.x[1] = l; b.x[0] = b.x[i]; }
    );
    // One runtime array, the explicit one; the nested array exists explicit (in the buffer) and plain (the local).
    try std.testing.expectEqual(@as(usize, 1), reader.count(s.insts, .TypeRuntimeArray));
    try std.testing.expectEqual(@as(usize, 2), reader.count(s.insts, .TypeArray));
    // l = b.x[i] converts explicit to plain, b.x[1] = l plain to explicit; b.x[0] = b.x[i] stays explicit.
    try std.testing.expectEqual(@as(usize, 4), reader.count(s.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 2), reader.count(s.insts, .CompositeConstruct));
}

test "a dynamic index into an array or matrix value spills it to a function variable declared with the locals" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const sample = for (spirv.samples.all) |x| {
        if (x.unclamp) break x;
    } else return error.TestUnexpectedResult;
    const e = try emitUnclamped(arena.allocator(), sample.text);
    const function_class = @backingInt(spec.StorageClass.Function);
    // a, b and c, then one spill variable each in pick, column and fromBuffer.
    var variables: usize = 0;
    for (e.insts, 0..) |i, k| {
        if (i.op != .Variable or i.operands[2] != function_class) continue;
        variables += 1;
        // Variables open the function's first block.
        try std.testing.expect(e.insts[k - 1].op == .Label or e.insts[k - 1].op == .Variable);
    }
    try std.testing.expectEqual(@as(usize, 6), variables);
    // Each spill stores the base, chains to the element in Function storage and loads it.
    var spills: usize = 0;
    for (e.insts) |i| {
        if (i.op != .AccessChain) continue;
        const v = reader.findWith(e.insts, .Variable, 1, i.operands[2]) orelse continue;
        if (v.operands[2] != function_class) continue; // &u, member 0 of its wrapper
        spills += 1;
        _ = e.instOf(.Load, 2, i.operands[1]);
        _ = e.instOf(.Store, 0, i.operands[2]);
    }
    try std.testing.expectEqual(@as(usize, 3), spills);
    // The buffer's explicit array is converted to the plain spill variable's type: two elements taken apart, one rebuilt.
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .CompositeConstruct));
}
