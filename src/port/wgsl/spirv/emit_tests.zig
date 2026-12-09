//! Unit tests of the emitter's output, asserted through `reader.zig` (docs/design/spirv-emitter.md, "Slices", slices 2 and 3).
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
    try spirv.check.expectTypes(arena, "t.wgsl", insts);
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

test "an immediate variable is a PushConstant block with the storage layout, without a binding; a plain type is wrapped" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\requires immediate_address_space;
        \\struct In { x: f32 }
        \\struct P { a: f32, b: In, c: vec2f }
        \\var<immediate> p: P;
        \\var<immediate> q: vec4f;
        \\@fragment fn fs() -> @location(0) vec4f { return vec4f(p.a, p.b.x, p.c); }
        \\@compute @workgroup_size(1) fn cs() { var v = q; }
    );
    const p = reader.idNamed(e.insts, "p").?;
    const q = reader.idNamed(e.insts, "q").?;
    const push: u32 = @backingInt(spec.StorageClass.PushConstant);
    try std.testing.expectEqual(push, e.instOf(.Variable, 1, p).operands[2]);
    try std.testing.expectEqual(push, e.instOf(.Variable, 1, q).operands[2]);
    try std.testing.expect(!e.decorated(p, .DescriptorSet, null) and !e.decorated(p, .Binding, null));
    var block: ?u32 = null;
    for (e.insts) |i| {
        if (i.op != .TypeStruct) continue;
        const name = reader.nameOf(e.insts, i.operands[0]) orelse continue;
        if (std.mem.eql(u8, name, "P") and e.decorated(i.operands[0], .Block, null)) block = i.operands[0];
    }
    // Not the uniform layout: `b`, a struct, is at 4 and `c` at 8.
    try std.testing.expect(e.memberDecorated(block.?, 1, .Offset, 4));
    try std.testing.expect(e.memberDecorated(block.?, 2, .Offset, 8));
    // q's vec4f is wrapped in a block of one member.
    const q_ptr = e.instOf(.Variable, 1, q).operands[0];
    const wrapper = e.instOf(.TypePointer, 0, q_ptr).operands[2];
    try std.testing.expect(e.decorated(wrapper, .Block, null) and e.memberDecorated(wrapper, 0, .Offset, 0));
}

test "storage texture formats add exactly their capabilities" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const template =
        \\requires texture_formats_tier1;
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
        .{ .fmt = "r16unorm", .image = .R16, .extended = true, .no_format = false },
        .{ .fmt = "rgba16snorm", .image = .Rgba16Snorm, .extended = true, .no_format = false },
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

/// The image operands mask of image instruction `i` (0 when it has none), at operand `at`.
fn imageOperands(i: Inst, at: usize) u32 {
    return if (i.operands.len > at) i.operands[at] else 0;
}

test "textureSample is an OpSampledImage and an implicit-lod sample; a level is Lod, an offset ConstOffset of a vec2<i32> constant" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@group(0) @binding(0) var t: texture_2d<f32>;
        \\@group(0) @binding(1) var s: sampler;
        \\@fragment fn fs(@location(0) uv: vec2f) -> @location(0) vec4f {
        \\    return textureSample(t, s, uv) + textureSample(t, s, uv, vec2i(1, -2)) + textureSampleLevel(t, s, uv, 2.0)
        \\        + textureSampleLevel(t, s, uv, 0.0, vec2i(3, 4));
        \\}
    );
    try std.testing.expectEqual(@as(usize, 4), reader.count(e.insts, .SampledImage));
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .ImageSampleImplicitLod));
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .ImageSampleExplicitLod));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .TypeSampledImage));
    const lod = @backingInt(spec.ImageOperands.Lod);
    const offset = @backingInt(spec.ImageOperands.ConstOffset);
    var masks: std.ArrayList(u32) = .empty;
    for (e.insts) |i| {
        if (i.op != .ImageSampleImplicitLod and i.op != .ImageSampleExplicitLod) continue;
        const mask = imageOperands(i, 4);
        try masks.append(arena.allocator(), mask);
        if (mask & offset == 0) continue;
        // The offset is the last operand: an interned constant of a vec2 of signed 32-bit integers.
        const k = e.instOf(.ConstantComposite, 1, i.operands[i.operands.len - 1]);
        const vec = e.instOf(.TypeVector, 0, k.operands[0]);
        try std.testing.expectEqual(@as(u32, 2), vec.operands[2]);
        try std.testing.expectEqualSlices(u32, &.{ 32, 1 }, e.instOf(.TypeInt, 0, vec.operands[1]).operands[1..]);
    }
    try std.testing.expectEqualSlices(u32, &.{ 0, offset, lod, lod | offset }, masks.items);
    // Each sampled image is made right where it is used, as SPIR-V requires (same block).
    for (e.insts, 0..) |i, n| {
        if (i.op == .SampledImage) try std.testing.expectEqual(i.operands[1], e.insts[n + 1].operands[2]);
    }
    try std.testing.expect(!e.capability(.ImageQuery));
}

test "textureLoad is OpImageFetch with Lod on a sampled texture and OpImageRead on a storage one; textureStore is OpImageWrite" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@group(0) @binding(0) var t: texture_2d<i32>;
        \\@group(0) @binding(1) var r: texture_storage_2d<rgba32uint, read>;
        \\@group(0) @binding(2) var w: texture_storage_2d<r32float, write>;
        \\@compute @workgroup_size(1) fn main(@builtin(global_invocation_id) id: vec3u) {
        \\    let a = textureLoad(t, vec2i(id.xy), 1);
        \\    let b = textureLoad(r, id.xy);
        \\    textureStore(w, id.xy, vec4f(f32(a.x) + f32(b.y)));
        \\}
    );
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ImageFetch));
    for (e.insts) |i| {
        if (i.op != .ImageFetch) continue;
        try std.testing.expectEqual(@as(usize, 6), i.operands.len);
        try std.testing.expectEqual(@backingInt(spec.ImageOperands.Lod), i.operands[4]);
    }
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ImageRead));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ImageWrite));
    try std.testing.expectEqual(@as(usize, 0), reader.count(e.insts, .SampledImage));
    try std.testing.expect(!e.capability(.ImageQuery));
}

test "textureDimensions queries the size at a level (0 when none is given) on a sampled texture, and needs ImageQuery" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@group(0) @binding(0) var t: texture_2d<f32>;
        \\@group(0) @binding(1) var w: texture_storage_2d<bgra8unorm, write>;
        \\@group(0) @binding(2) var<storage, read_write> out: array<vec2u, 3>;
        \\@compute @workgroup_size(1) fn main() {
        \\    out[0] = textureDimensions(t);
        \\    out[1] = textureDimensions(t, 2u);
        \\    out[2] = textureDimensions(w);
        \\}
    );
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .ImageQuerySizeLod));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ImageQuerySize));
    try std.testing.expect(e.capability(.ImageQuery));
    // Without a level, the level operand is the constant 0.
    var zero_level = false;
    for (e.insts) |i| {
        if (i.op != .ImageQuerySizeLod) continue;
        if (reader.findWith(e.insts, .Constant, 1, i.operands[3])) |k| zero_level = zero_level or k.operands[2] == 0;
    }
    try std.testing.expect(zero_level);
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
        if (std.mem.startsWith(u8, x.name, "spills")) break x;
    } else return error.TestUnexpectedResult;
    const e = try emitText(arena.allocator(), sample.text);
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

// ---- slice 3: expressions ----

/// `text` emitted with every function, so that functions no entry point reaches show their code.
fn emitFns(arena: std.mem.Allocator, text: []const u8) !Emitted {
    return emitWith(arena, text, .{ .every_function = true });
}

/// Whether `e` has an `OpExtInst` of `GLSL.std.450` instruction `g`.
fn hasGlsl(e: Emitted, g: spec.Glsl) bool {
    for (e.insts) |i| {
        if (i.op == .ExtInst and i.operands[3] == @backingInt(g)) return true;
    }
    return false;
}

/// How many `OpExtInst` instructions `e` has.
fn extInsts(e: Emitted) usize {
    return reader.count(e.insts, .ExtInst);
}

test "swizzle, splat and compose" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sw = try emitFns(a, "fn f(v: vec4f) -> vec3f { return v.zyx; }");
    const shuffle = sw.insts[std.mem.indexOfScalar(spec.Op, opsOf(a, sw), .VectorShuffle).?];
    // %r = OpVectorShuffle %vec3 %v %v 2 1 0
    try std.testing.expectEqual(shuffle.operands[2], shuffle.operands[3]);
    try std.testing.expectEqualSlices(u32, &.{ 2, 1, 0 }, shuffle.operands[4..]);
    const sp = try emitFns(a, "fn f(s: f32) -> vec3f { return vec3f(s); }");
    const splat = sp.insts[std.mem.indexOfScalar(spec.Op, opsOf(a, sp), .CompositeConstruct).?];
    try std.testing.expectEqual(@as(usize, 5), splat.operands.len);
    try std.testing.expect(splat.operands[2] == splat.operands[3] and splat.operands[3] == splat.operands[4]);
    const co = try emitFns(a,
        \\struct S { a: array<f32, 2>, m: mat2x2f, v: vec3f }
        \\fn f(x: f32, p: vec2f) -> S { return S(array<f32, 2>(x, x), mat2x2f(p, p), vec3f(p, x)); }
    );
    // The array, the matrix of two columns, the vector of a vector and a scalar, and the struct.
    try std.testing.expectEqual(@as(usize, 4), reader.count(co.insts, .CompositeConstruct));
    for (co.insts) |i| {
        if (i.op == .CompositeConstruct) try std.testing.expect(i.operands.len == 4 or i.operands.len == 5);
    }
}

/// The opcodes of `e`'s instructions, in order.
fn opsOf(arena: std.mem.Allocator, e: Emitted) []const spec.Op {
    const ops = arena.alloc(spec.Op, e.insts.len) catch @panic("out of memory");
    for (e.insts, ops) |i, *o| o.* = i.op;
    return ops;
}

test "conversions follow the operand and result component types" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]struct { from: []const u8, to: []const u8, op: spec.Op }{
        .{ .from = "i32", .to = "f32", .op = .ConvertSToF },
        .{ .from = "u32", .to = "f32", .op = .ConvertUToF },
        .{ .from = "f32", .to = "i32", .op = .ConvertFToS },
        .{ .from = "f32", .to = "u32", .op = .ConvertFToU },
        .{ .from = "i32", .to = "u32", .op = .Bitcast },
        .{ .from = "u32", .to = "i32", .op = .Bitcast },
        .{ .from = "vec2<i32>", .to = "vec2<bool>", .op = .INotEqual },
        .{ .from = "u32", .to = "bool", .op = .INotEqual },
        .{ .from = "f32", .to = "bool", .op = .FUnordNotEqual },
        .{ .from = "vec3<bool>", .to = "vec3f", .op = .Select },
        .{ .from = "bool", .to = "u32", .op = .Select },
        .{ .from = "bool", .to = "i32", .op = .Select },
    };
    for (rows) |r| {
        const text = try std.fmt.allocPrint(a, "fn f(x: {s}) -> {s} {{ return {s}(x); }}", .{ r.from, r.to, r.to });
        const e = try emitFns(a, text);
        if (!e.has(r.op)) {
            std.debug.print("{s}: no {s}\n", .{ text, @tagName(r.op) });
            return error.TestUnexpectedResult;
        }
    }
    // bool to f32: OpSelect between the constants 1.0 and 0.0, splat for a vector.
    const v = try emitFns(a, "fn f(x: vec2<bool>) -> vec2f { return vec2f(x); }");
    try std.testing.expectEqual(@as(usize, 2), reader.count(v.insts, .ConstantComposite));
}

test "unary operators" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(),
        \\fn a(x: i32) -> i32 { return -x; }
        \\fn b(x: vec2f) -> vec2f { return -x; }
        \\fn c(x: bool) -> bool { return !x; }
        \\fn d(x: vec3<u32>) -> vec3<u32> { return ~x; }
    );
    for ([_]spec.Op{ .SNegate, .FNegate, .LogicalNot, .Not }) |op| try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, op));
}

test "binary operators map by operand type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Row = struct { t: []const u8, expr: []const u8, r: []const u8 = "", op: spec.Op };
    const rows = [_]Row{
        .{ .t = "i32", .expr = "a + b", .op = .IAdd },
        .{ .t = "vec2<u32>", .expr = "a - b", .op = .ISub },
        .{ .t = "f32", .expr = "a + b", .op = .FAdd },
        .{ .t = "vec4f", .expr = "a - b", .op = .FSub },
        .{ .t = "i32", .expr = "a * b", .op = .IMul },
        .{ .t = "f32", .expr = "a * b", .op = .FMul },
        .{ .t = "i32", .expr = "a / b", .op = .SDiv },
        .{ .t = "u32", .expr = "a / b", .op = .UDiv },
        .{ .t = "f32", .expr = "a / b", .op = .FDiv },
        .{ .t = "i32", .expr = "a % b", .op = .SRem },
        .{ .t = "u32", .expr = "a % b", .op = .UMod },
        .{ .t = "vec2f", .expr = "a % b", .op = .FRem },
        .{ .t = "i32", .expr = "a & b", .op = .BitwiseAnd },
        .{ .t = "u32", .expr = "a | b", .op = .BitwiseOr },
        .{ .t = "vec2<i32>", .expr = "a ^ b", .op = .BitwiseXor },
        .{ .t = "bool", .expr = "a & b", .op = .LogicalAnd },
        .{ .t = "vec2<bool>", .expr = "a | b", .r = "vec2<bool>", .op = .LogicalOr },
        .{ .t = "i32", .expr = "a << s", .op = .ShiftLeftLogical },
        .{ .t = "i32", .expr = "a >> s", .op = .ShiftRightArithmetic },
        .{ .t = "u32", .expr = "a >> s", .op = .ShiftRightLogical },
        .{ .t = "i32", .expr = "a == b", .r = "bool", .op = .IEqual },
        .{ .t = "u32", .expr = "a != b", .r = "bool", .op = .INotEqual },
        .{ .t = "f32", .expr = "a == b", .r = "bool", .op = .FOrdEqual },
        .{ .t = "f32", .expr = "a != b", .r = "bool", .op = .FUnordNotEqual },
        .{ .t = "bool", .expr = "a == b", .r = "bool", .op = .LogicalEqual },
        .{ .t = "bool", .expr = "a != b", .r = "bool", .op = .LogicalNotEqual },
        .{ .t = "i32", .expr = "a < b", .r = "bool", .op = .SLessThan },
        .{ .t = "i32", .expr = "a <= b", .r = "bool", .op = .SLessThanEqual },
        .{ .t = "i32", .expr = "a > b", .r = "bool", .op = .SGreaterThan },
        .{ .t = "i32", .expr = "a >= b", .r = "bool", .op = .SGreaterThanEqual },
        .{ .t = "u32", .expr = "a < b", .r = "bool", .op = .ULessThan },
        .{ .t = "u32", .expr = "a <= b", .r = "bool", .op = .ULessThanEqual },
        .{ .t = "u32", .expr = "a > b", .r = "bool", .op = .UGreaterThan },
        .{ .t = "u32", .expr = "a >= b", .r = "bool", .op = .UGreaterThanEqual },
        .{ .t = "vec3f", .expr = "a < b", .r = "vec3<bool>", .op = .FOrdLessThan },
        .{ .t = "f32", .expr = "a <= b", .r = "bool", .op = .FOrdLessThanEqual },
        .{ .t = "f32", .expr = "a > b", .r = "bool", .op = .FOrdGreaterThan },
        .{ .t = "f32", .expr = "a >= b", .r = "bool", .op = .FOrdGreaterThanEqual },
    };
    for (rows) |r| {
        const text = try std.fmt.allocPrint(a, "fn f(a: {s}, b: {s}, s: u32) -> {s} {{ return {s}; }}", .{ r.t, r.t, if (r.r.len == 0) r.t else r.r, r.expr });
        const e = try emitFns(a, text);
        if (!e.has(r.op)) {
            std.debug.print("{s}: no {s}\n", .{ text, @tagName(r.op) });
            return error.TestUnexpectedResult;
        }
    }
}

test "matrix sums go column by column, and each product has its instruction, matrix first" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sum = try emitFns(a, "fn f(a: mat2x3f, b: mat2x3f) -> mat2x3f { return a - b; }");
    try std.testing.expectEqual(@as(usize, 2), reader.count(sum.insts, .FSub));
    try std.testing.expectEqual(@as(usize, 4), reader.count(sum.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 1), reader.count(sum.insts, .CompositeConstruct));
    const products = try emitFns(a,
        \\fn mv(m: mat2x3f, v: vec2f) -> vec3f { return m * v; }
        \\fn vm(v: vec3f, m: mat2x3f) -> vec2f { return v * m; }
        \\fn mm(a: mat2x3f, b: mat3x2f) -> mat3x3f { return a * b; }
        \\fn ms(m: mat2x3f, s: f32) -> mat2x3f { return m * s; }
        \\fn sm(s: f32, m: mat2x3f) -> mat2x3f { return s * m; }
    );
    try std.testing.expectEqual(@as(usize, 1), reader.count(products.insts, .MatrixTimesVector));
    try std.testing.expectEqual(@as(usize, 1), reader.count(products.insts, .VectorTimesMatrix));
    try std.testing.expectEqual(@as(usize, 1), reader.count(products.insts, .MatrixTimesMatrix));
    try std.testing.expectEqual(@as(usize, 2), reader.count(products.insts, .MatrixTimesScalar));
    // In both scalar products the matrix (a parameter of matrix type) is the first operand.
    for (products.insts) |i| {
        if (i.op != .MatrixTimesScalar) continue;
        const param = reader.findWith(products.insts, .FunctionParameter, 1, i.operands[2]).?;
        try std.testing.expect(reader.findWith(products.insts, .TypeMatrix, 0, param.operands[0]) != null);
    }
}

test "select is OpSelect, with a scalar or a vector condition" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(),
        \\fn a(x: f32, y: f32, c: bool) -> f32 { return select(x, y, c); }
        \\fn b(x: vec2f, y: vec2f, c: vec2<bool>) -> vec2f { return select(x, y, c); }
    );
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .Select));
    // WGSL's select(f, t, c) is c ? t : f: OpSelect takes the condition, then the true value (y), then the false one (x).
    for (e.insts) |i| {
        if (i.op != .Select) continue;
        const y = reader.findWith(e.insts, .FunctionParameter, 1, i.operands[3]).?;
        try std.testing.expectEqualStrings("y", reader.nameOf(e.insts, y.operands[1]).?);
    }
}

test "the built-in functions are GLSL.std.450 instructions by component type, imported once" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]struct { params: []const u8, r: []const u8, call: []const u8, g: spec.Glsl }{
        .{ .params = "x: f32", .r = "f32", .call = "abs(x)", .g = .FAbs },
        .{ .params = "x: vec2<i32>", .r = "vec2<i32>", .call = "abs(x)", .g = .SAbs },
        .{ .params = "x: f32, y: f32", .r = "f32", .call = "atan2(x, y)", .g = .Atan2 },
        .{ .params = "x: f32", .r = "f32", .call = "cos(x)", .g = .Cos },
        .{ .params = "x: f32", .r = "f32", .call = "cosh(x)", .g = .Cosh },
        .{ .params = "x: f32", .r = "f32", .call = "sin(x)", .g = .Sin },
        .{ .params = "x: f32", .r = "f32", .call = "exp(x)", .g = .Exp },
        .{ .params = "x: f32", .r = "f32", .call = "log(x)", .g = .Log },
        .{ .params = "x: f32, y: f32", .r = "f32", .call = "pow(x, y)", .g = .Pow },
        .{ .params = "x: f32", .r = "f32", .call = "sqrt(x)", .g = .Sqrt },
        .{ .params = "x: f32", .r = "f32", .call = "inverseSqrt(x)", .g = .InverseSqrt },
        .{ .params = "x: f32", .r = "f32", .call = "floor(x)", .g = .Floor },
        .{ .params = "x: f32", .r = "f32", .call = "fract(x)", .g = .Fract },
        .{ .params = "x: f32", .r = "f32", .call = "round(x)", .g = .RoundEven },
        .{ .params = "x: f32, y: f32", .r = "f32", .call = "min(x, y)", .g = .FMin },
        .{ .params = "x: i32, y: i32", .r = "i32", .call = "min(x, y)", .g = .SMin },
        .{ .params = "x: u32, y: u32", .r = "u32", .call = "min(x, y)", .g = .UMin },
        .{ .params = "x: vec2f, y: vec2f", .r = "vec2f", .call = "max(x, y)", .g = .FMax },
        .{ .params = "x: i32, y: i32", .r = "i32", .call = "max(x, y)", .g = .SMax },
        .{ .params = "x: u32, y: u32", .r = "u32", .call = "max(x, y)", .g = .UMax },
        .{ .params = "x: f32, y: f32, t: f32", .r = "f32", .call = "mix(x, y, t)", .g = .FMix },
        .{ .params = "x: f32, y: f32, t: f32", .r = "f32", .call = "smoothstep(x, y, t)", .g = .SmoothStep },
        .{ .params = "x: f32, y: f32", .r = "f32", .call = "step(x, y)", .g = .Step },
        .{ .params = "x: vec3f, y: vec3f", .r = "vec3f", .call = "cross(x, y)", .g = .Cross },
        .{ .params = "x: vec3f", .r = "f32", .call = "length(x)", .g = .Length },
        .{ .params = "x: vec3f", .r = "vec3f", .call = "normalize(x)", .g = .Normalize },
        .{ .params = "x: vec3f, y: vec3f", .r = "vec3f", .call = "reflect(x, y)", .g = .Reflect },
    };
    for (rows) |r| {
        const text = try std.fmt.allocPrint(a, "fn f({s}) -> {s} {{ return {s}; }} fn g({s}) -> {s} {{ return {s}; }}", .{ r.params, r.r, r.call, r.params, r.r, r.call });
        const e = try emitFns(a, text);
        if (!hasGlsl(e, r.g)) {
            std.debug.print("{s}: no {s}\n", .{ text, @tagName(r.g) });
            return error.TestUnexpectedResult;
        }
        try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ExtInstImport));
        const set = for (e.insts) |i| {
            if (i.op == .ExtInstImport) break i;
        } else unreachable;
        try std.testing.expectEqualStrings("GLSL.std.450", set.string(1).text);
    }
}

test "abs of u32 is its operand; clamp is min of max, never FClamp" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const u = try emitFns(a, "fn f(x: u32) -> u32 { return abs(x); }");
    try std.testing.expectEqual(@as(usize, 0), extInsts(u));
    try std.testing.expectEqual(@as(usize, 0), reader.count(u.insts, .ExtInstImport));
    const param = for (u.insts) |i| {
        if (i.op == .FunctionParameter) break i;
    } else unreachable;
    _ = u.instOf(.ReturnValue, 0, param.operands[1]);
    const c = try emitFns(a,
        \\fn f(x: f32, lo: f32, hi: f32) -> f32 { return clamp(x, lo, hi); }
        \\fn g(x: vec2<i32>, lo: vec2<i32>, hi: vec2<i32>) -> vec2<i32> { return clamp(x, lo, hi); }
        \\fn h(x: u32, lo: u32, hi: u32) -> u32 { return clamp(x, lo, hi); }
    );
    try std.testing.expect(!hasGlsl(c, .FClamp));
    for ([_]spec.Glsl{ .FMax, .FMin, .SMax, .SMin, .UMax, .UMin }) |g| try std.testing.expect(hasGlsl(c, g));
    // min(max(x, lo), hi): the max's result is the min's first operand.
    for (c.insts) |i| {
        if (i.op != .ExtInst or i.operands[3] != @backingInt(spec.Glsl.FMin)) continue;
        const inner = reader.findWith(c.insts, .ExtInst, 1, i.operands[4]).?;
        try std.testing.expectEqual(@as(u32, @backingInt(spec.Glsl.FMax)), inner.operands[3]);
    }
}

test "dot is OpDot on floats and a sum of products on integers; fwidth is OpFwidth" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try emitFns(a, "fn f(x: vec3f, y: vec3f) -> f32 { return dot(x, y); }");
    try std.testing.expectEqual(@as(usize, 1), reader.count(f.insts, .Dot));
    const i = try emitFns(a, "fn f(x: vec3<i32>, y: vec3<i32>) -> i32 { return dot(x, y); }");
    try std.testing.expectEqual(@as(usize, 0), reader.count(i.insts, .Dot));
    try std.testing.expectEqual(@as(usize, 1), reader.count(i.insts, .IMul));
    try std.testing.expectEqual(@as(usize, 3), reader.count(i.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 2), reader.count(i.insts, .IAdd));
    const w = try emitFns(a, "fn f(x: vec2f) -> vec2f { return fwidth(x); }");
    try std.testing.expectEqual(@as(usize, 1), reader.count(w.insts, .Fwidth));
}

test "arrayLength names the variable and the member of the runtime array" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\struct S { n: u32, rt: array<f32> }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\@group(0) @binding(1) var<storage, read_write> w: array<u32>;
        \\@compute @workgroup_size(1) fn main() { w[0] = arrayLength(&s.rt) + arrayLength(&w); }
    );
    const s = reader.idNamed(e.insts, "s").?;
    const w = reader.idNamed(e.insts, "w").?;
    try std.testing.expectEqual(@as(u32, 1), e.instOf(.ArrayLength, 2, s).operands[3]);
    try std.testing.expectEqual(@as(u32, 0), e.instOf(.ArrayLength, 2, w).operands[3]);
}

test "a value is indexed in place: a vector dynamically, any composite by a constant, keeping a buffer's layout" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try emitFns(a, "fn f(v: vec4f, i: u32) -> f32 { return v[i]; }");
    try std.testing.expectEqual(@as(usize, 1), reader.count(v.insts, .VectorExtractDynamic));
    try std.testing.expectEqual(@as(usize, 0), reader.count(v.insts, .Variable));
    // The member of a struct loaded from a buffer is an explicit array; returning it converts it to the plain one (two elements
    // taken apart, one rebuilt), so three extracts in all.
    const s = try emitText(a,
        \\struct S { a: array<f32, 2>, b: f32 }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\fn f() -> array<f32, 2> { let v = s; return v.a; }
        \\@compute @workgroup_size(1) fn main() { var x = f(); }
    );
    try std.testing.expectEqual(@as(usize, 3), reader.count(s.insts, .CompositeExtract));
    try std.testing.expectEqual(@as(usize, 1), reader.count(s.insts, .CompositeConstruct));
}

/// The instructions of the function named `name`, from its `OpFunction` to its `OpFunctionEnd`.
fn bodyOf(e: Emitted, name: []const u8) []const Inst {
    const id = reader.idNamed(e.insts, name).?;
    const start = for (e.insts, 0..) |i, k| {
        if (i.op == .Function and i.operands[1] == id) break k;
    } else unreachable;
    const end = for (e.insts[start..], start..) |i, k| {
        if (i.op == .FunctionEnd) break k;
    } else unreachable;
    return e.insts[start .. end + 1];
}

/// The position in `insts` of the `OpLabel` of `label`.
fn labelAt(insts: []const Inst, label: u32) usize {
    for (insts, 0..) |i, k| {
        if (i.op == .Label and i.operands[0] == label) return k;
    }
    unreachable;
}

/// The position in `insts` of the first `op`.
fn firstAt(insts: []const Inst, op: spec.Op) usize {
    for (insts, 0..) |i, k| {
        if (i.op == op) return k;
    }
    unreachable;
}

/// How many instructions of `insts` are `op` with operand `at` equal to `operand`.
fn countWith(insts: []const Inst, op: spec.Op, at: usize, operand: u32) usize {
    var n: usize = 0;
    for (insts) |i| {
        if (i.op == op and i.operands.len > at and i.operands[at] == operand) n += 1;
    }
    return n;
}

test "an if is a selection: a merge, a block for each arm, each arm branching to the merge, code after it in the merge" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(),
        \\fn f(a: i32) -> i32 {
        \\    var r = 0;
        \\    if (a > 0) { r = 1; }
        \\    return r;
        \\}
    );
    const f = bodyOf(e, "f");
    try std.testing.expectEqual(@as(usize, 1), reader.count(f, .SelectionMerge));
    const sel = firstAt(f, .SelectionMerge);
    const merge = f[sel].operands[0];
    try std.testing.expectEqual(@as(u32, 0), f[sel].operands[1]); // None
    const branch = f[sel + 1];
    try std.testing.expectEqual(spec.Op.BranchConditional, branch.op);
    // The empty else arm still gets a block of its own: both arms branch to the merge.
    const then = branch.operands[1];
    const otherwise = branch.operands[2];
    try std.testing.expect(then != merge and otherwise != merge and then != otherwise);
    try std.testing.expectEqual(spec.Op.Branch, f[labelAt(f, otherwise) + 1].op);
    try std.testing.expectEqual(@as(usize, 2), countWith(f, .Branch, 0, merge));
    // The return follows the merge label.
    const after = labelAt(f, merge);
    try std.testing.expect(labelAt(f, then) < after and labelAt(f, otherwise) < after);
    try std.testing.expectEqual(@as(usize, 1), reader.count(f[after..], .ReturnValue));
    try std.testing.expectEqual(@as(usize, 0), reader.count(f, .Unreachable));
}

test "a loop: a header holding only its merge, a body falling through to the continue target, which branches back" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(),
        \\fn f(n: u32) -> u32 {
        \\    var t = 0u;
        \\    for (var i = 0u; i < n; i++) {
        \\        if (i == 2u) { continue; }
        \\        if (i == 5u) { break; }
        \\        t += i;
        \\    }
        \\    return t;
        \\}
    );
    const f = bodyOf(e, "f");
    try std.testing.expectEqual(@as(usize, 1), reader.count(f, .LoopMerge));
    // The for's exit test and the two ifs.
    try std.testing.expectEqual(@as(usize, 3), reader.count(f, .SelectionMerge));
    const lm = firstAt(f, .LoopMerge);
    const merge = f[lm].operands[0];
    const cont = f[lm].operands[1];
    try std.testing.expectEqual(@as(u32, 0), f[lm].operands[2]); // None
    const header = lm - 1;
    try std.testing.expectEqual(spec.Op.Label, f[header].op);
    const into_body = f[lm + 1];
    try std.testing.expectEqual(spec.Op.Branch, into_body.op);
    try std.testing.expectEqual(spec.Op.Label, f[lm + 2].op);
    try std.testing.expectEqual(into_body.operands[0], f[lm + 2].operands[0]);
    // The entry block branches to the header, and so does the continue target, the block before the merge.
    try std.testing.expectEqual(@as(usize, 2), countWith(f, .Branch, 0, f[header].operands[0]));
    const back = labelAt(f, cont);
    try std.testing.expect(back > header);
    try std.testing.expectEqual(spec.Op.Branch, f[labelAt(f, merge) - 1].op);
    try std.testing.expectEqual(f[header].operands[0], f[labelAt(f, merge) - 1].operands[0]);
    // break: the exit test and the second if; continue: the first if and the body's end.
    try std.testing.expectEqual(@as(usize, 2), countWith(f, .Branch, 0, merge));
    try std.testing.expectEqual(@as(usize, 2), countWith(f, .Branch, 0, cont));
    // The continue target holds the update (i++) before branching back.
    try std.testing.expectEqual(@as(usize, 1), reader.count(f[back..labelAt(f, merge)], .IAdd));
}

test "nested loops: break and continue target the innermost loop" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(),
        \\fn f(n: u32) -> u32 {
        \\    var t = 0u;
        \\    for (var i = 0u; i < n; i++) {
        \\        for (var j = 0u; j < n; j++) {
        \\            if (j == i) { break; }
        \\            if (j == 1u) { continue; }
        \\            t += 1u;
        \\        }
        \\    }
        \\    return t;
        \\}
    );
    const f = bodyOf(e, "f");
    try std.testing.expectEqual(@as(usize, 2), reader.count(f, .LoopMerge));
    const outer = f[firstAt(f, .LoopMerge)];
    const inner = f[firstAt(f, .LoopMerge) + 1 ..][firstAt(f[firstAt(f, .LoopMerge) + 1 ..], .LoopMerge)];
    // The inner loop lies in the outer body, before the outer continue target.
    try std.testing.expect(labelAt(f, inner.operands[0]) < labelAt(f, outer.operands[1]));
    // Outer: its exit test breaks, its body (ending in the inner loop's merge) falls through.
    try std.testing.expectEqual(@as(usize, 1), countWith(f, .Branch, 0, outer.operands[0]));
    try std.testing.expectEqual(@as(usize, 1), countWith(f, .Branch, 0, outer.operands[1]));
    // Inner: its exit test and `j == i` break, `j == 1u` and the body's end continue.
    try std.testing.expectEqual(@as(usize, 2), countWith(f, .Branch, 0, inner.operands[0]));
    try std.testing.expectEqual(@as(usize, 2), countWith(f, .Branch, 0, inner.operands[1]));
}

test "a value function whose last if returns from both arms ends with OpUnreachable in the dead merge" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(), "fn f(a: i32) -> i32 { if (a > 0) { return 1; } else { return 2; } }");
    const f = bodyOf(e, "f");
    const merge = f[firstAt(f, .SelectionMerge)].operands[0];
    try std.testing.expectEqual(@as(usize, 2), reader.count(f, .ReturnValue));
    try std.testing.expectEqual(@as(usize, 0), countWith(f, .Branch, 0, merge));
    const at = labelAt(f, merge);
    try std.testing.expectEqual(spec.Op.Unreachable, f[at + 1].op);
    try std.testing.expectEqual(spec.Op.FunctionEnd, f[at + 2].op);
}

test "a loop left only by returning has a dead merge, which holds the code after it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // The front end wants the final return (as naga does, statements/missing_return_after_loop_that_only_returns), so a loop
    // never ends a value function: OpUnreachable closes only an if's dead merge.
    const e = try emitFns(arena.allocator(), "fn f(n: u32) -> u32 { for (var i = 0u; ; i++) { if (i >= n) { return i; } } return 0u; }");
    const f = bodyOf(e, "f");
    const merge = f[firstAt(f, .LoopMerge)].operands[0];
    try std.testing.expectEqual(@as(usize, 0), countWith(f, .Branch, 0, merge));
    const at = labelAt(f, merge);
    try std.testing.expectEqual(spec.Op.ReturnValue, f[at + 1].op);
    try std.testing.expectEqual(spec.Op.FunctionEnd, f[at + 2].op);
    try std.testing.expectEqual(@as(usize, 0), reader.count(f, .Unreachable));
    // A void function's body already ends with a return.
    const v = try emitFns(arena.allocator(), "fn g(a: i32) { if (a > 3) { return; } }");
    try std.testing.expectEqual(@as(usize, 0), reader.count(v.insts, .Unreachable));
    try std.testing.expectEqual(@as(usize, 2), reader.count(v.insts, .Return));
}

test "discard demotes to a helper invocation and execution continues, with its capability and extension" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@fragment fn fs(@location(0) v: f32) -> @location(0) vec4f {
        \\    if (v < 0.0) { discard; }
        \\    return vec4f(v);
        \\}
    );
    try std.testing.expect(e.capability(.DemoteToHelperInvocation));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .Extension));
    try std.testing.expectEqualStrings("SPV_EXT_demote_to_helper_invocation", e.insts[firstAt(e.insts, .Extension)].string(0).text);
    const f = bodyOf(e, "fs");
    try std.testing.expectEqual(@as(usize, 1), reader.count(f, .DemoteToHelperInvocation));
    // Not a terminator: the arm still branches to the merge.
    try std.testing.expectEqual(spec.Op.Branch, f[firstAt(f, .DemoteToHelperInvocation) + 1].op);
    // Without a discard, neither is declared.
    const plain = try emitText(arena.allocator(), "@fragment fn fs() -> @location(0) vec4f { return vec4f(1.0); }");
    try std.testing.expect(!plain.capability(.DemoteToHelperInvocation));
    try std.testing.expectEqual(@as(usize, 0), reader.count(plain.insts, .Extension));
}

/// What a Vulkan 1.1 device gets (the port's 1.1 path, `docs/design/android.md`, G5).
const v11: spirv.Options = .{ .vulkan_1_1 = true };

/// The instructions of the function `id`, from its `OpFunction` to its `OpFunctionEnd`.
fn bodyOfId(e: Emitted, id: u32) []const Inst {
    const start = for (e.insts, 0..) |i, k| {
        if (i.op == .Function and i.operands[1] == id) break k;
    } else unreachable;
    const end = for (e.insts[start..], start..) |i, k| {
        if (i.op == .FunctionEnd) break k;
    } else unreachable;
    return e.insts[start .. end + 1];
}

test "for Vulkan 1.1, discard sets a private flag, memory writes wait on it, and the fragment wrapper kills an invocation that set it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitWith(arena.allocator(),
        \\@group(0) @binding(0) var<storage, read_write> b: array<u32>;
        \\@group(0) @binding(1) var t: texture_storage_2d<r32uint, write>;
        \\var<private> p: u32;
        \\fn note(x: f32) { if (x < 0.0) { discard; } }
        \\@fragment fn fs(@location(0) v: f32) -> @location(0) vec4f {
        \\    note(v);
        \\    b[0] = 1u;
        \\    p = 2u;
        \\    textureStore(t, vec2u(0u), vec4u(1u));
        \\    return vec4f(fwidth(v));
        \\}
    , v11);
    try std.testing.expect(!e.capability(.DemoteToHelperInvocation));
    try std.testing.expectEqual(@as(usize, 0), reader.count(e.insts, .Extension));
    try std.testing.expectEqual(@as(usize, 0), reader.count(e.insts, .DemoteToHelperInvocation));
    // The flag: a private bool that starts false, and `discard` sets it.
    const flag = reader.idNamed(e.insts, "wgz_discarded").?;
    const v = e.instOf(.Variable, 1, flag);
    try std.testing.expectEqual(@as(u32, @backingInt(spec.StorageClass.Private)), v.operands[2]);
    try std.testing.expect(reader.findWith(e.insts, .ConstantFalse, 1, v.operands[3]) != null);
    const note = bodyOf(e, "note");
    const set = reader.findWith(note, .Store, 0, flag).?;
    try std.testing.expect(reader.findWith(e.insts, .ConstantTrue, 1, set.operands[1]) != null);
    // The buffer store and the image write each wait on the flag in a selection of their own; the private store does not.
    const fs = bodyOf(e, "fs");
    try std.testing.expectEqual(@as(usize, 2), reader.count(fs, .SelectionMerge));
    try std.testing.expectEqual(@as(usize, 2), countWith(fs, .Load, 2, flag));
    try std.testing.expectEqual(spec.Op.Label, fs[firstAt(fs, .ImageWrite) - 1].op);
    // The wrapper calls `fs`, then kills the invocation if it discarded, before writing the outputs.
    const wrapper = bodyOfId(e, e.insts[firstAt(e.insts, .EntryPoint)].operands[1]);
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .Kill));
    try std.testing.expectEqual(@as(usize, 1), reader.count(wrapper, .Kill));
    const kill = firstAt(wrapper, .Kill);
    try std.testing.expectEqual(spec.Op.Label, wrapper[kill - 1].op);
    try std.testing.expect(firstAt(wrapper, .FunctionCall) < kill);
    try std.testing.expect(kill < firstAt(wrapper, .Return));
    try std.testing.expectEqual(@as(usize, 1), countWith(wrapper, .Load, 2, flag));
}

test "for Vulkan 1.1, buffer atomics that change memory wait on the discard flag, and one that does not run yields zero" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\@group(0) @binding(0) var<storage, read_write> b: array<atomic<u32>, 4>;
        \\@fragment fn fs(@location(0) v: f32) -> @location(0) vec4f {
        \\    if (v < 0.0) { discard; }
        \\    let old = atomicAdd(&b[0], 1u);
        \\    atomicStore(&b[1], old);
        \\    let swap = atomicCompareExchangeWeak(&b[2], 0u, 1u);
        \\    return vec4f(f32(atomicLoad(&b[3]) + swap.old_value));
        \\}
    ;
    const e = try emitWith(arena.allocator(), text, v11);
    const fs = bodyOf(e, "fs");
    const flag = reader.idNamed(e.insts, "wgz_discarded").?;
    // The add, the store and the compare-exchange each run in a selection on the flag's negation (the `if` is a fourth); the load
    // does not.
    try std.testing.expectEqual(@as(usize, 4), reader.count(fs, .SelectionMerge));
    try std.testing.expectEqual(@as(usize, 3), countWith(fs, .Load, 2, flag));
    for ([_]spec.Op{ .AtomicIAdd, .AtomicStore, .AtomicCompareExchange }) |o| {
        try std.testing.expectEqual(spec.Op.Label, fs[firstAt(fs, o) - 1].op);
    }
    try std.testing.expect(fs[firstAt(fs, .AtomicLoad) - 1].op != .Label);
    // Each atomic that returns a value joins it with a null of its type from the block that skipped it.
    try std.testing.expectEqual(@as(usize, 2), reader.count(fs, .Phi));
    for (fs) |in| {
        if (in.op != .Phi) continue;
        try std.testing.expectEqual(@as(usize, 6), in.operands.len);
        const skipped = reader.findWith(e.insts, .ConstantNull, 1, in.operands[4]).?;
        try std.testing.expectEqual(in.operands[0], skipped.operands[0]);
        const ran = reader.findWith(fs, .AtomicIAdd, 1, in.operands[2]) orelse reader.findWith(fs, .AtomicCompareExchange, 1, in.operands[2]);
        try std.testing.expect(ran != null);
    }
    // Without the flag (Vulkan 1.3) the atomics stand alone.
    const plain = try emitWith(arena.allocator(), text, .{});
    try std.testing.expectEqual(@as(usize, 0), reader.count(bodyOf(plain, "fs"), .Phi));
}

test "for Vulkan 1.1, a module without discard, workgroup memory or texel access is the 1.3 module" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\@group(0) @binding(0) var<storage, read_write> b: array<u32>;
        \\@compute @workgroup_size(8) fn main(@builtin(global_invocation_id) id: vec3u) { b[id.x] = id.x; }
        \\@fragment fn fs(@location(0) v: f32) -> @location(0) vec4f { return vec4f(fwidth(v)); }
    ;
    const a = try emitWith(arena.allocator(), text, .{});
    const b = try emitWith(arena.allocator(), text, v11);
    try std.testing.expectEqualSlices(u32, a.words, b.words);
    try std.testing.expect(reader.idNamed(b.insts, "wgz_discarded") == null);
}

test "for Vulkan 1.1, workgroup variables have no initializer and the entry point zeroes them before a barrier" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitWith(arena.allocator(), "var<workgroup> w: array<u32, 4>;\n@compute @workgroup_size(4) fn main() { w[1] = 5u; }", v11);
    const w = e.instOf(.Variable, 1, reader.idNamed(e.insts, "w").?);
    try std.testing.expectEqual(@as(u32, @backingInt(spec.StorageClass.Workgroup)), w.operands[2]);
    try std.testing.expectEqual(@as(usize, 3), w.operands.len);
    try std.testing.expectEqual(@as(usize, 0), reader.count(e.insts, .ConstantNull));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ControlBarrier));
    // The zeroing reads the local invocation index, which `main` does not take.
    try std.testing.expect(e.builtinVar(.LocalInvocationIndex) != null);
}

test "for Vulkan 1.1, a two-row matrix in a uniform buffer is its columns, 8 bytes apart, and is read back as a matrix" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\struct U { v: vec2f, m: mat2x2f, n: mat3x3f, a: array<mat4x2f, 2>, k: mat3x2f, f: f32 }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@group(0) @binding(1) var<uniform> lone: mat2x2f;
        \\@group(0) @binding(2) var<uniform> plain: vec4f;
        \\@group(0) @binding(3) var<storage, read_write> out: array<vec4f, 4>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
        \\    let whole = u;
        \\    out[0] = vec4f(whole.m[1], u.k[i]);
        \\    out[1] = vec4f(u.a[i][i], lone[1]);
        \\    out[2] = vec4f(u.n[0], u.f) + plain;
        \\}
    ;
    const e = try emitWith(arena.allocator(), text, v11);
    var block: u32 = 0;
    var wrapper: u32 = 0;
    for (e.insts) |in| {
        if (in.op != .TypeStruct or !e.decorated(in.operands[0], .Block, null)) continue;
        if (in.operands.len == 10) block = in.operands[0];
        if (in.operands.len == 3 and e.memberDecorated(in.operands[0], 1, .Offset, 8)) wrapper = in.operands[0];
    }
    // `U`: v, m's two columns, n, a, k's three columns, f, at WGSL's offsets.
    try std.testing.expect(block != 0);
    for ([_]u32{ 0, 8, 16, 32, 80, 144, 152, 160, 168 }, 0..) |offset, k| try std.testing.expect(e.memberDecorated(block, @intCast(k), .Offset, offset));
    try std.testing.expect(e.memberDecorated(block, 3, .MatrixStride, 16));
    try std.testing.expect(!e.memberDecorated(block, 4, .MatrixStride, null));
    // No matrix stride of 8 anywhere; `a`'s elements are structs of four columns, 32 bytes apart.
    try std.testing.expectEqual(@as(usize, 0), matrixStrides8(e.insts));
    var stride_32 = false;
    for (e.insts) |in| {
        if (in.op == .Decorate and in.operands[1] == @backingInt(spec.Decoration.ArrayStride) and in.operands[2] == 32) stride_32 = true;
    }
    try std.testing.expect(stride_32);
    // `lone`: a block of its two columns. `plain` holds no such matrix and is a wrapped vector as before.
    try std.testing.expect(wrapper != 0);
    // Matrices are rebuilt from their columns, and the dynamic column chosen among them.
    try std.testing.expect(e.has(.Select));
    // Without the option the layout is the standard one, with matrix stride 8.
    const standard = try emitWith(arena.allocator(), text, .{});
    try std.testing.expect(matrixStrides8(standard.insts) > 0);
}

/// How many struct members of `insts` have `MatrixStride 8`.
fn matrixStrides8(insts: []const Inst) usize {
    var n: usize = 0;
    for (insts) |in| {
        if (in.op == .MemberDecorate and in.operands[2] == @backingInt(spec.Decoration.MatrixStride) and in.operands[3] == 8) n += 1;
    }
    return n;
}

test "for Vulkan 1.1, textureLoad clamps its coordinates and level into the texture, and textureStore skips coordinates outside it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitWith(arena.allocator(),
        \\@group(0) @binding(0) var t: texture_2d<i32>;
        \\@group(0) @binding(1) var r: texture_storage_2d<rgba32uint, read>;
        \\@group(0) @binding(2) var w: texture_storage_2d<r32float, write>;
        \\@compute @workgroup_size(1) fn main(@builtin(global_invocation_id) id: vec3u) {
        \\    let a = textureLoad(t, vec2i(id.xy), 1);
        \\    let b = textureLoad(r, id.xy);
        \\    textureStore(w, id.xy, vec4f(f32(a.x) + f32(b.y)));
        \\}
    , v11);
    try std.testing.expect(e.capability(.ImageQuery));
    // The level is clamped below the level count, then the coordinates below the size at that level.
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ImageQueryLevels));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .ImageQuerySizeLod));
    try std.testing.expectEqual(@as(usize, 2), reader.count(e.insts, .ImageQuerySize));
    const umin: u32 = @backingInt(spec.Glsl.UMin);
    try std.testing.expectEqual(@as(usize, 3), countWith(e.insts, .ExtInst, 3, umin));
    const fetch = e.insts[firstAt(e.insts, .ImageFetch)];
    try std.testing.expectEqual(umin, e.instOf(.ExtInst, 1, fetch.operands[3]).operands[3]);
    try std.testing.expectEqual(umin, e.instOf(.ExtInst, 1, fetch.operands[5]).operands[3]);
    const read = e.insts[firstAt(e.insts, .ImageRead)];
    try std.testing.expectEqual(umin, e.instOf(.ExtInst, 1, read.operands[3]).operands[3]);
    // The write is the only instruction of a selection's arm, taken when every coordinate is below the size.
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .SelectionMerge));
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .All));
    const write = firstAt(e.insts, .ImageWrite);
    try std.testing.expectEqual(spec.Op.Label, e.insts[write - 1].op);
    try std.testing.expectEqual(spec.Op.Branch, e.insts[write + 1].op);
}

test "the synchronization built-ins are workgroup-scope control barriers over their memory, and workgroupUniformLoad a load between two" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\var<workgroup> w: u32;
        \\@group(0) @binding(0) var<storage, read_write> out: u32;
        \\@compute @workgroup_size(4) fn main() {
        \\  workgroupBarrier();
        \\  storageBarrier();
        \\  textureBarrier();
        \\  out = workgroupUniformLoad(&w);
        \\}
    );
    // Execution scope, memory scope and semantics: Workgroup (2), and AcquireRelease (0x8) with WorkgroupMemory (0x100),
    // UniformMemory (0x40) or ImageMemory (0x800).
    const want = [_][3]u32{ .{ 2, 2, 0x108 }, .{ 2, 2, 0x48 }, .{ 2, 2, 0x808 }, .{ 2, 2, 0x108 }, .{ 2, 2, 0x108 } };
    var got: std.ArrayList([3]u32) = .empty;
    var between: usize = 0;
    var after: usize = 0;
    for (e.insts) |i| {
        if (i.op == .Load and got.items.len == 4) between += 1;
        if (i.op == .Load and got.items.len == 5) after += 1;
        if (i.op != .ControlBarrier) continue;
        var row: [3]u32 = undefined;
        for (&row, i.operands) |*r, id| r.* = e.instOf(.Constant, 1, id).operands[2];
        try got.append(arena.allocator(), row);
    }
    try std.testing.expectEqualSlices([3]u32, &want, got.items);
    try std.testing.expectEqual(@as(usize, 1), between);
    try std.testing.expectEqual(@as(usize, 0), after);
}

/// The `OpTypeFloat 16` of `e`, of which there is one.
fn halfType(e: Emitted) !u32 {
    try std.testing.expectEqual(@as(usize, 1), countWith(e.insts, .TypeFloat, 1, 16));
    return reader.findWith(e.insts, .TypeFloat, 1, 16).?.operands[0];
}

test "f16 is OpTypeFloat 16 with Float16, and its constants are one word holding the 16 bits" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\enable f16;
        \\var<private> x: f16 = 1.5h;
        \\var<private> v: vec2h = vec2h(-2h, 65504h);
        \\var<workgroup> w: array<vec3h, 4>;
        \\@compute @workgroup_size(1) fn main() { var l = x; v = v * l; w[0] = vec3h(v, l); }
    );
    const half = try halfType(e);
    try std.testing.expect(e.capability(.Float16));
    // Memory a shader alone sees needs no 16-bit access capability.
    try std.testing.expect(!e.capability(.StorageBuffer16BitAccess));
    try std.testing.expect(!e.capability(.UniformAndStorageBuffer16BitAccess));
    try std.testing.expect(!e.capability(.StorageInputOutput16));
    var bits: std.ArrayList(u32) = .empty;
    for (e.insts) |i| {
        if (i.op != .Constant or i.operands[0] != half) continue;
        try std.testing.expectEqual(@as(usize, 3), i.operands.len);
        try bits.append(arena.allocator(), i.operands[2]);
    }
    for ([_]f16{ 1.5, -2, 65504 }) |want| try std.testing.expect(std.mem.indexOfScalar(u32, bits.items, @as(u16, @bitCast(want))) != null);
}

test "a module without f16 declares no Float16" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(), "@compute @workgroup_size(1) fn main() { var x = 1.5; }");
    try std.testing.expect(!e.capability(.Float16));
    try std.testing.expectEqual(@as(usize, 0), countWith(e.insts, .TypeFloat, 1, 16));
}

test "f16 in a storage buffer, a uniform buffer and at a location needs its 16-bit access capability" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const storage = try emitText(a,
        \\enable f16;
        \\@group(0) @binding(0) var<storage, read_write> s: array<f16>;
        \\@compute @workgroup_size(1) fn main() { s[0] = s[1]; }
    );
    try std.testing.expect(storage.capability(.Float16) and storage.capability(.StorageBuffer16BitAccess));
    try std.testing.expect(!storage.capability(.UniformAndStorageBuffer16BitAccess) and !storage.capability(.StorageInputOutput16));
    const uniform = try emitText(a,
        \\enable f16;
        \\struct U { a: f32, b: vec3h }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@group(0) @binding(1) var<storage, read_write> o: f32;
        \\@compute @workgroup_size(1) fn main() { o = f32(u.b.y) + u.a; }
    );
    try std.testing.expect(uniform.capability(.UniformAndStorageBuffer16BitAccess));
    try std.testing.expect(!uniform.capability(.StorageBuffer16BitAccess) and !uniform.capability(.StorageInputOutput16));
    const io = try emitText(a,
        \\enable f16;
        \\struct V { @builtin(position) p: vec4f, @location(0) c: vec2h }
        \\@vertex fn vs(@location(0) c: vec2h) -> V { return V(vec4f(), c); }
        \\@fragment fn fs(@location(0) c: vec2h) -> @location(0) vec4h { return vec4h(c, 0, 1); }
    );
    // An f16 location is an f32 one on the wire, converted in the wrapper (each input and each output, in both entry points), so
    // no module needs `StorageInputOutput16`, and every Input and Output variable is 32-bit.
    try std.testing.expect(io.capability(.Float16));
    try std.testing.expect(!io.capability(.StorageInputOutput16));
    try std.testing.expect(!io.capability(.StorageBuffer16BitAccess) and !io.capability(.UniformAndStorageBuffer16BitAccess));
    try std.testing.expectEqual(@as(usize, 4), reader.count(io.insts, .FConvert));
    var half_types: std.ArrayList(u32) = .empty;
    for (io.insts) |t| {
        if (t.op == .TypeFloat and t.operands[1] == 16) try half_types.append(a, t.operands[0]);
    }
    for (io.insts) |t| {
        if (t.op == .TypeVector and std.mem.indexOfScalar(u32, half_types.items, t.operands[1]) != null) try half_types.append(a, t.operands[0]);
    }
    try std.testing.expect(half_types.items.len > 0);
    for (io.insts) |p| {
        if (p.op != .TypePointer or (p.operands[1] != @backingInt(spec.StorageClass.Input) and p.operands[1] != @backingInt(spec.StorageClass.Output))) continue;
        try std.testing.expect(std.mem.indexOfScalar(u32, half_types.items, p.operands[2]) == null);
    }
}

test "f16 layouts: two-byte offsets and strides, matrix columns as far apart as their vectors' alignment" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\enable f16;
        \\struct S { a: f16, b: f16, c: vec3h, d: mat2x2h, e: mat3x3h, f: mat4x2h, g: array<f16, 3> }
        \\@group(0) @binding(0) var<storage, read_write> s: S;
        \\@group(0) @binding(1) var<storage, read_write> t: array<vec3h>;
        \\@compute @workgroup_size(1) fn main() { s.a = s.b; t[0] = s.c; }
    );
    const block = for (e.insts) |i| {
        if (i.op == .TypeStruct and e.decorated(i.operands[0], .Block, null) and i.operands.len == 8) break i.operands[0];
    } else return error.TestUnexpectedResult;
    for ([_]u32{ 0, 2, 8, 16, 24, 48, 64 }, 0..) |offset, k| try std.testing.expect(e.memberDecorated(block, @intCast(k), .Offset, offset));
    try std.testing.expect(e.memberDecorated(block, 3, .MatrixStride, 4));
    try std.testing.expect(e.memberDecorated(block, 4, .MatrixStride, 8));
    try std.testing.expect(e.memberDecorated(block, 5, .MatrixStride, 4));
    var strides: [2]bool = .{ false, false };
    for (e.insts) |i| {
        if (i.op != .Decorate or i.operands[1] != @backingInt(spec.Decoration.ArrayStride)) continue;
        if (i.operands[2] == 2) strides[0] = true;
        if (i.operands[2] == 8) strides[1] = true;
    }
    try std.testing.expect(strides[0] and strides[1]);
}

test "for Vulkan 1.1, an f16 matrix in a uniform buffer is its columns at their own stride" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\enable f16;
        \\struct U { m: mat3x3h, n: mat4x4f, k: mat2x4h }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@group(0) @binding(1) var<storage, read_write> o: vec4h;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) { let w = u; o = vec4h(w.m[1] + u.m[i], u.k[1].x); }
    ;
    const e = try emitWith(arena.allocator(), text, v11);
    const block = for (e.insts) |i| {
        if (i.op == .TypeStruct and e.decorated(i.operands[0], .Block, null)) break i;
    } else return error.TestUnexpectedResult;
    // m's three columns 8 apart, n, k's two columns 8 apart.
    try std.testing.expectEqual(@as(usize, 7), block.operands.len);
    for ([_]u32{ 0, 8, 16, 32, 96, 104 }, 0..) |offset, k| try std.testing.expect(e.memberDecorated(block.operands[0], @intCast(k), .Offset, offset));
    try std.testing.expect(e.memberDecorated(block.operands[0], 3, .MatrixStride, 16));
    // The dynamic column of the three-row matrix is chosen among its columns by a three-component condition.
    try std.testing.expect(e.has(.Select));
    // Without the option the matrices are members, with their strides.
    const standard = try emitWith(arena.allocator(), text, .{});
    const std_block = for (standard.insts) |i| {
        if (i.op == .TypeStruct and standard.decorated(i.operands[0], .Block, null)) break i;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 4), std_block.operands.len);
    try std.testing.expect(standard.memberDecorated(std_block.operands[0], 0, .MatrixStride, 8));
    try std.testing.expect(standard.memberDecorated(std_block.operands[0], 2, .MatrixStride, 8));
}

test "f16 conversions: OpFConvert between floats, integers by their conversion, bools by 16-bit constants" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]struct { from: []const u8, to: []const u8, op: spec.Op }{
        .{ .from = "f32", .to = "f16", .op = .FConvert },
        .{ .from = "vec3h", .to = "vec3f", .op = .FConvert },
        .{ .from = "i32", .to = "f16", .op = .ConvertSToF },
        .{ .from = "vec2<u32>", .to = "vec2h", .op = .ConvertUToF },
        .{ .from = "f16", .to = "i32", .op = .ConvertFToS },
        .{ .from = "f16", .to = "bool", .op = .FUnordNotEqual },
        .{ .from = "vec2<bool>", .to = "vec2h", .op = .Select },
    };
    for (rows) |r| {
        const text = try std.fmt.allocPrint(a, "enable f16;\nfn f(x: {s}) -> {s} {{ return {s}(x); }}", .{ r.from, r.to, r.to });
        const e = try emitFns(a, text);
        if (!e.has(r.op)) {
            std.debug.print("{s}: no {s}\n", .{ text, @tagName(r.op) });
            return error.TestUnexpectedResult;
        }
    }
    // The constants a bool converts by and an f16 is compared with are f16s.
    for ([_][]const u8{ "fn f(x: bool) -> f16 { return f16(x); }", "fn f(x: f16) -> bool { return bool(x); }" }) |body| {
        const e = try emitFns(a, try std.mem.concat(a, u8, &.{ "enable f16;\n", body }));
        const half = try halfType(e);
        for (e.insts) |i| {
            if (i.op == .Constant and i.operands[2] != 0) try std.testing.expectEqual(half, i.operands[0]);
        }
        try std.testing.expect(countWith(e.insts, .Constant, 0, half) > 0);
    }
}

test "the float built-in functions of f16 are the GLSL.std.450 instructions of f32, on the 16-bit type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(),
        \\enable f16;
        \\fn f(x: vec3h, y: f16) -> vec3h { return normalize(x) * length(x) + vec3h(sqrt(y), clamp(y, 0h, 1h), dot(x, x)); }
    );
    const half = try halfType(e);
    const v3 = reader.findWith(e.insts, .TypeVector, 1, half).?.operands[0];
    for ([_]spec.Glsl{ .Normalize, .Length, .Sqrt, .FMax, .FMin }) |g| try std.testing.expect(hasGlsl(e, g));
    for (e.insts) |i| {
        if (i.op == .ExtInst) try std.testing.expect(i.operands[0] == half or i.operands[0] == v3);
    }
    try std.testing.expect(e.has(.Dot));
}

test "subgroup operations are OpGroupNonUniform instructions at Subgroup scope, each with the capability it needs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try emitText(a, "@compute @workgroup_size(1) fn main() { var x = 1u; }");
    try std.testing.expect(!none.capability(.GroupNonUniform) and !none.capability(.GroupNonUniformVote) and !none.capability(.GroupNonUniformQuad));
    const wrap = "enable subgroups;\n@group(0) @binding(0) var<storage, read_write> o: array<u32>;\n@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(subgroup_invocation_id) sid: u32) {\n";
    const Case = struct { body: []const u8, op: spec.Op, cap: spec.Capability };
    const table = [_]Case{
        .{ .body = "o[0] = u32(subgroupElect());", .op = .GroupNonUniformElect, .cap = .GroupNonUniform },
        .{ .body = "o[0] = u32(subgroupAll(i > 1u)) + u32(subgroupAny(i > 1u));", .op = .GroupNonUniformAll, .cap = .GroupNonUniformVote },
        .{ .body = "o[0] = subgroupBallot(i > 1u).x;", .op = .GroupNonUniformBallot, .cap = .GroupNonUniformBallot },
        .{ .body = "o[0] = subgroupBroadcastFirst(i) + subgroupBroadcast(i, 3u);", .op = .GroupNonUniformBroadcast, .cap = .GroupNonUniformBallot },
        .{ .body = "o[0] = subgroupShuffle(i, sid) + subgroupShuffleXor(i, 1u);", .op = .GroupNonUniformShuffleXor, .cap = .GroupNonUniformShuffle },
        .{ .body = "o[0] = subgroupShuffleUp(i, 1u) + subgroupShuffleDown(i, 1u);", .op = .GroupNonUniformShuffleDown, .cap = .GroupNonUniformShuffleRelative },
        .{ .body = "o[0] = quadSwapX(i) + quadBroadcast(i, 2u);", .op = .GroupNonUniformQuadSwap, .cap = .GroupNonUniformQuad },
        .{ .body = "o[0] = subgroupAdd(i);", .op = .GroupNonUniformIAdd, .cap = .GroupNonUniformArithmetic },
    };
    for (table) |row| {
        const e = try emitText(a, try std.fmt.allocPrint(a, "{s}  {s}\n}}", .{ wrap, row.body }));
        try std.testing.expect(e.has(row.op));
        try std.testing.expect(e.capability(row.cap));
        // Every operation is at Subgroup scope (3), the first operand after the result.
        for (e.insts) |i| {
            if (@backingInt(i.op) < 333 or @backingInt(i.op) > 366) continue;
            try std.testing.expectEqual(@as(u32, 3), e.instOf(.Constant, 1, i.operands[2]).operands[2]);
        }
    }
}

test "the group operation and the instruction follow the reduction or scan and the operand's kind" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\enable subgroups;
        \\@group(0) @binding(0) var<storage, read_write> o: array<f32>;
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
        \\  let s = i32(i);
        \\  let f = f32(i);
        \\  o[0] = f32(subgroupMin(s)) + f32(subgroupMax(i)) + subgroupMin(f) + subgroupMul(f) + subgroupAdd(f);
        \\  o[1] = f32(subgroupInclusiveAdd(i)) + f32(subgroupExclusiveMul(s)) + f32(subgroupXor(i));
        \\}
    );
    // Reduce, InclusiveScan and ExclusiveScan are 0, 1 and 2: the operand after the scope.
    const wants = [_]struct { op: spec.Op, group: u32 }{
        .{ .op = .GroupNonUniformSMin, .group = 0 },
        .{ .op = .GroupNonUniformUMax, .group = 0 },
        .{ .op = .GroupNonUniformFMin, .group = 0 },
        .{ .op = .GroupNonUniformFMul, .group = 0 },
        .{ .op = .GroupNonUniformFAdd, .group = 0 },
        .{ .op = .GroupNonUniformIAdd, .group = 1 },
        .{ .op = .GroupNonUniformIMul, .group = 2 },
        .{ .op = .GroupNonUniformBitwiseXor, .group = 0 },
    };
    for (wants) |w| {
        const at = firstAt(e.insts, w.op);
        try std.testing.expectEqual(w.group, e.insts[at].operands[3]);
    }
}

test "a lane that is not a constant is an unsigned value, a broadcast's lane a u32 constant" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\enable subgroups;
        \\@group(0) @binding(0) var<storage, read_write> o: array<u32>;
        \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32) {
        \\  let lane = i32(i);
        \\  o[0] = subgroupShuffle(i, lane) + subgroupBroadcast(i, 2) + quadBroadcast(i, 3);
        \\}
    );
    // The `i32` lane is bitcast to a `u32`; the constant lanes are `u32` constants whatever their WGSL type.
    const shuffle = e.insts[firstAt(e.insts, .GroupNonUniformShuffle)];
    _ = e.instOf(.Bitcast, 1, shuffle.operands[4]);
    for ([_]spec.Op{ .GroupNonUniformBroadcast, .GroupNonUniformQuadBroadcast }, [_]u32{ 2, 3 }) |op, lane| {
        const inst = e.insts[firstAt(e.insts, op)];
        const k = e.instOf(.Constant, 1, inst.operands[4]);
        try std.testing.expectEqual(lane, k.operands[2]);
        // Signedness 0 of the constant's `OpTypeInt 32`.
        try std.testing.expectEqual(@as(u32, 0), e.instOf(.TypeInt, 0, k.operands[0]).operands[2]);
    }
}

test "the subgroup built-ins are SubgroupLocalInvocationId and SubgroupSize inputs, Flat in a fragment shader only" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\enable subgroups;
        \\@group(0) @binding(0) var<storage, read_write> o: array<u32>;
        \\@compute @workgroup_size(64) fn main(@builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32) { o[0] = sid + ss; }
        \\@fragment fn fs(@builtin(subgroup_invocation_id) sid: u32, @builtin(subgroup_size) ss: u32) -> @location(0) vec4f { return vec4f(f32(sid + ss)); }
    );
    try std.testing.expect(e.capability(.GroupNonUniform));
    var builtins: usize = 0;
    var flats: usize = 0;
    for (e.insts) |i| {
        if (i.op != .Decorate) continue;
        if (i.operands[1] == @backingInt(spec.Decoration.Flat)) flats += 1;
        if (i.operands[1] != @backingInt(spec.Decoration.BuiltIn)) continue;
        if (i.operands[2] == @backingInt(spec.BuiltIn.SubgroupLocalInvocationId) or i.operands[2] == @backingInt(spec.BuiltIn.SubgroupSize)) builtins += 1;
    }
    // Two of each (the compute shader's and the fragment shader's), and the fragment shader's two are Flat.
    try std.testing.expectEqual(@as(usize, 4), builtins);
    try std.testing.expectEqual(@as(usize, 2), flats);
}

test "atomic functions are OpAtomic instructions, relaxed, at Workgroup scope in workgroup memory and Device scope in a buffer" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\@group(0) @binding(0) var<storage, read_write> s: array<atomic<u32>, 2>;
        \\@group(0) @binding(1) var<storage, read_write> t: atomic<i32>;
        \\@group(0) @binding(2) var<storage, read_write> o: array<u32>;
        \\var<workgroup> w: atomic<u32>;
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
        \\  atomicStore(&s[i], 1u);
        \\  let a = atomicLoad(&s[i]) + atomicAdd(&s[1], 2u) + atomicSub(&s[0], 1u) + atomicMax(&s[0], 1u) + atomicMin(&s[0], 1u);
        \\  let b = atomicAnd(&s[0], 1u) + atomicOr(&s[0], 1u) + atomicXor(&s[0], 1u) + atomicExchange(&s[0], 1u) + atomicAdd(&w, 1u);
        \\  let c = atomicMax(&t, 1) + atomicMin(&t, 1);
        \\  let d = atomicCompareExchangeWeak(&s[0], 1u, 2u);
        \\  o[0] = a + b + u32(c) + d.old_value;
        \\}
    );
    for ([_]spec.Op{ .AtomicLoad, .AtomicStore, .AtomicIAdd, .AtomicISub, .AtomicUMax, .AtomicUMin, .AtomicSMax, .AtomicSMin, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompareExchange }) |op| try std.testing.expect(e.has(op));
    // The atomic is the integer itself: a plain 32-bit unsigned result, and no capability beyond `Shader`.
    try std.testing.expectEqual(try intType(e, 32, 0), e.insts[firstAt(e.insts, .AtomicLoad)].operands[0]);
    try std.testing.expectEqual(@as(usize, 1), reader.count(e.insts, .Capability));
    // Scope Device (1) on the buffers and Workgroup (2) on `w`; semantics Relaxed (0) throughout. The scope of the add on `w` is
    // the only 2 among the adds.
    var device: usize = 0;
    var workgroup: usize = 0;
    for (e.insts) |i| {
        if (i.op != .AtomicIAdd and i.op != .AtomicSMax) continue;
        const scope = e.instOf(.Constant, 1, i.operands[3]).operands[2];
        const semantics = e.instOf(.Constant, 1, i.operands[4]).operands[2];
        try std.testing.expectEqual(@as(u32, 0), semantics);
        if (scope == 1) device += 1 else workgroup += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), device);
    try std.testing.expectEqual(@as(usize, 1), workgroup);
    // Compare-exchange gives the old value; its operands end with the new value (2u) before the comparator (1u), whatever order
    // WGSL's call gives them in, and WGSL's `exchanged` compares the old value with that comparator.
    const cx = e.insts[firstAt(e.insts, .AtomicCompareExchange)];
    try std.testing.expectEqual(@as(usize, 8), cx.operands.len);
    try std.testing.expectEqual(@as(u32, 2), e.instOf(.Constant, 1, cx.operands[6]).operands[2]);
    try std.testing.expectEqual(@as(u32, 1), e.instOf(.Constant, 1, cx.operands[7]).operands[2]);
    const exchanged = reader.findWith(e.insts, .IEqual, 2, cx.operands[1]).?;
    try std.testing.expectEqual(cx.operands[7], exchanged.operands[3]);
}

test "a workgroup atomic is zeroed by code, not by an initializer" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const atomic = try emitText(a, "var<workgroup> w: atomic<u32>;\n@compute @workgroup_size(2) fn main() { atomicAdd(&w, 1u); }");
    try std.testing.expect(!atomic.has(.ConstantNull));
    // The first invocation stores zero atomically before the barrier that ends the zeroing.
    try std.testing.expect(atomic.has(.AtomicStore) and atomic.has(.ControlBarrier));
    const plain = try emitText(a, "var<workgroup> w: u32;\n@compute @workgroup_size(2) fn main() { w = 1u; }");
    try std.testing.expect(plain.has(.ConstantNull) and !plain.has(.AtomicStore));
}

/// The id of the `OpTypeInt` of `width` bits and signedness `signed`.
fn intType(e: Emitted, width: u32, signed: u32) !u32 {
    for (e.insts) |i| {
        if (i.op == .TypeInt and i.operands[1] == width and i.operands[2] == signed) return i.operands[0];
    }
    return error.TestUnexpectedResult;
}

test "i64 and u64 are OpTypeInt 64 with Int64, and their constants are two words, low first" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\enable wgz_shader_int64;
        \\var<private> x: i64 = -2li;
        \\var<private> y: u64 = 0x123456789lu;
        \\var<private> v: vec2<u64> = vec2<u64>(1lu, 18446744073709551615lu);
        \\@compute @workgroup_size(1) fn main() { var l = x; y = y + u64(l); v = v * y; }
    );
    try std.testing.expect(e.capability(.Int64));
    // A shader that keeps its 64-bit integers to itself needs no more than the capability.
    try std.testing.expect(!e.capability(.Int64Atomics));
    const signed = try intType(e, 64, 1);
    const unsigned = try intType(e, 64, 0);
    var found: usize = 0;
    for (e.insts) |i| {
        if (i.op != .Constant) continue;
        if (i.operands[0] == signed and i.operands[2] == 0xffff_fffe and i.operands[3] == 0xffff_ffff) found += 1;
        if (i.operands[0] == unsigned and i.operands[2] == 0x2345_6789 and i.operands[3] == 1) found += 1;
        if (i.operands[0] == unsigned and i.operands[2] == 0xffff_ffff and i.operands[3] == 0xffff_ffff) found += 1;
        if (i.operands[0] == unsigned and i.operands[2] == 1 and i.operands[3] == 0) found += 1;
    }
    try std.testing.expectEqual(@as(usize, 4), found);
}

test "a module without 64-bit integers declares no Int64" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(), "@compute @workgroup_size(1) fn main() { var x = 5u; var n = 40u; x = x << n; }");
    try std.testing.expect(!e.capability(.Int64) and !e.capability(.Int64Atomics));
    try std.testing.expectEqual(@as(usize, 0), countWith(e.insts, .TypeInt, 1, 64));
}

test "64-bit integer conversions: widths change by OpSConvert or OpUConvert, signedness by OpBitcast" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]struct { from: []const u8, to: []const u8, ops: []const spec.Op }{
        .{ .from = "i32", .to = "i64", .ops = &.{.SConvert} },
        .{ .from = "i32", .to = "u64", .ops = &.{.SConvert} },
        .{ .from = "u32", .to = "u64", .ops = &.{.UConvert} },
        .{ .from = "u32", .to = "i64", .ops = &.{ .UConvert, .Bitcast } },
        .{ .from = "i64", .to = "u64", .ops = &.{.Bitcast} },
        .{ .from = "u64", .to = "i64", .ops = &.{.Bitcast} },
        .{ .from = "i64", .to = "i32", .ops = &.{.SConvert} },
        .{ .from = "i64", .to = "u32", .ops = &.{.SConvert} },
        .{ .from = "u64", .to = "u32", .ops = &.{.UConvert} },
        .{ .from = "u64", .to = "i32", .ops = &.{ .UConvert, .Bitcast } },
        .{ .from = "vec2<u32>", .to = "vec2<i64>", .ops = &.{ .UConvert, .Bitcast } },
        .{ .from = "i64", .to = "f32", .ops = &.{.ConvertSToF} },
        .{ .from = "vec3<u64>", .to = "vec3f", .ops = &.{.ConvertUToF} },
        .{ .from = "i64", .to = "bool", .ops = &.{.INotEqual} },
        .{ .from = "vec2<bool>", .to = "vec2<u64>", .ops = &.{.Select} },
    };
    for (rows) |r| {
        const text = try std.fmt.allocPrint(a, "enable wgz_shader_int64;\nfn f(x: {s}) -> {s} {{ return {s}(x); }}", .{ r.from, r.to, r.to });
        const e = try emitFns(a, text);
        for (r.ops) |op| {
            if (!e.has(op)) {
                std.debug.print("{s}: no {s}\n", .{ text, @tagName(op) });
                return error.TestUnexpectedResult;
            }
        }
        // Only the instructions of the row: the other width conversions are absent.
        if (r.ops.len == 1 and r.ops[0] != .SConvert) try std.testing.expect(!e.has(.SConvert));
        if (r.ops.len == 1 and r.ops[0] != .UConvert) try std.testing.expect(!e.has(.UConvert));
    }
    // A float converts to 64 bits through a clamp, as to 32 (lowering's saturation).
    const e = try emitFns(a, "enable wgz_shader_int64;\nfn f(x: f32) -> u64 { return u64(x); }");
    try std.testing.expect(e.has(.ConvertFToU) and e.has(.FOrdGreaterThanEqual) or e.has(.FOrdGreaterThanEqual));
    try std.testing.expect(e.has(.Select));
}

test "64-bit integer operators are the integer instructions, and a shift amount is masked with 63" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try emitFns(a,
        \\enable wgz_shader_int64;
        \\fn f(x: i64, y: i64, p: u64, q: u64, s: u32) -> bool {
        \\  let r = x + y * x - y;
        \\  let t = p / q % q;
        \\  let u = (x << s) >> s;
        \\  let w = (p << s) >> s;
        \\  return r < x && t >= p && u == y && w != q && (-x) < ~y;
        \\}
    );
    for ([_]spec.Op{ .IAdd, .IMul, .ISub, .UDiv, .UMod, .ShiftLeftLogical, .ShiftRightArithmetic, .ShiftRightLogical, .SLessThan, .UGreaterThanEqual, .IEqual, .INotEqual, .SNegate, .Not }) |op| {
        if (!e.has(op)) {
            std.debug.print("no {s}\n", .{@tagName(op)});
            return error.TestUnexpectedResult;
        }
    }
    // The masks: `s & 63` for the two shifts of each type; the 32-bit constant 63.
    const u32_ty = try intType(e, 32, 0);
    var masks: usize = 0;
    for (e.insts) |i| {
        if (i.op == .Constant and i.operands[0] == u32_ty and i.operands[2] == 63) masks += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), masks);
    try std.testing.expect(e.has(.BitwiseAnd));
}

test "64-bit integer built-in functions: the GLSL.std.450 integer instructions on the 64-bit types" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitFns(arena.allocator(),
        \\enable wgz_shader_int64;
        \\fn f(x: i64, y: vec2<u64>) -> i64 { return abs(x) + min(x, 3) + max(x, 4) + clamp(x, -1, 1) + i64(dot(y, y)) + i64(max(y, y).x) + select(x, 1li, y.x > y.y); }
    );
    for ([_]spec.Glsl{ .SAbs, .SMin, .SMax, .UMax }) |g| try std.testing.expect(hasGlsl(e, g));
}

test "an atomic of a 64-bit integer needs Int64Atomics, and is the same atomic instruction" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try emitText(a,
        \\enable wgz_shader_int64, wgz_shader_int64_atomics;
        \\struct R { a: atomic<i64>, b: atomic<u64> }
        \\@group(0) @binding(0) var<storage, read_write> r: R;
        \\var<workgroup> w: atomic<u64>;
        \\@compute @workgroup_size(2) fn main() {
        \\  atomicAdd(&r.a, 1li);
        \\  atomicMax(&r.a, 2li);
        \\  atomicMin(&r.b, 3lu);
        \\  let l = atomicLoad(&r.b);
        \\  atomicStore(&w, l);
        \\  let x = atomicCompareExchangeWeak(&r.b, 1lu, 2lu);
        \\  atomicExchange(&w, atomicSub(&r.b, 1lu));
        \\}
    );
    try std.testing.expect(e.capability(.Int64) and e.capability(.Int64Atomics));
    for ([_]spec.Op{ .AtomicIAdd, .AtomicSMax, .AtomicUMin, .AtomicLoad, .AtomicStore, .AtomicCompareExchange, .AtomicExchange, .AtomicISub }) |op| try std.testing.expect(e.has(op));
    const signed = try intType(e, 64, 1);
    const unsigned = try intType(e, 64, 0);
    // The operations' result types are the integers themselves.
    for (e.insts) |i| {
        if (i.op == .AtomicIAdd or i.op == .AtomicSMax) try std.testing.expectEqual(signed, i.operands[0]);
        if (i.op == .AtomicUMin or i.op == .AtomicLoad or i.op == .AtomicCompareExchange) try std.testing.expectEqual(unsigned, i.operands[0]);
    }
    // Atomics on 32 bits alone declare neither capability.
    const small = try emitText(a,
        \\@group(0) @binding(0) var<storage, read_write> r: atomic<u32>;
        \\@compute @workgroup_size(1) fn main() { atomicAdd(&r, 1u); }
    );
    try std.testing.expect(!small.capability(.Int64Atomics) and !small.capability(.Int64));
}

test "64-bit integer layouts: eight-byte offsets and strides, a vec3 of them 32 apart" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const e = try emitText(arena.allocator(),
        \\enable wgz_shader_int64;
        \\struct S { a: u32, b: u64, c: vec2<i64>, d: array<u64, 2>, e: vec3<u64>, f: u32 }
        \\@group(0) @binding(0) var<storage, read_write> s: array<S>;
        \\@compute @workgroup_size(1) fn main() { s[0].b = s[1].b + u64(s[1].f); s[0].e = s[1].e; }
    );
    var s_id: ?u32 = null;
    for (e.insts) |i| {
        if (i.op != .TypeStruct) continue;
        const name = reader.nameOf(e.insts, i.operands[0]) orelse continue;
        if (std.mem.eql(u8, name, "S")) s_id = i.operands[0];
    }
    const id = s_id.?;
    for ([_]u32{ 0, 8, 16, 32, 64, 88 }, 0..) |offset, member| try std.testing.expect(e.memberDecorated(id, @intCast(member), .Offset, offset));
    // The array of S: S is 96 bytes (a vec3<u64> is 24 bytes at 64 and f follows at 88, rounded up to its 32-byte alignment).
    var strides: usize = 0;
    for (e.insts) |i| {
        if (i.op == .Decorate and i.operands[1] == @backingInt(spec.Decoration.ArrayStride) and (i.operands[2] == 8 or i.operands[2] == 96)) strides += 1;
    }
    try std.testing.expect(strides >= 2);
}
