//! Entry-point signatures (docs/design/d3d12-backend.md, "Shaders"): the `ISG1` and `OSG1` parts and the `PSV0` part's runtime
//! info, string and semantic index tables, signature elements and input-to-output dependency table, laid out as DXC v1.10.2611
//! writes them (`DxilContainerAssembler.cpp`, `DxilPipelineStateValidation.h`). DXC's validator rebuilds `PSV0` from the module
//! and compares the bytes, so the layout is DXC's to the byte: names are not deduplicated in `PSV0`'s string table (they are in
//! the signature parts), semantic index lists are.
const std = @import("std");
const resources = @import("resources.zig");

const Allocator = std.mem.Allocator;

/// DXIL's semantic kinds (`DXIL::SemanticKind`; `PSV0` uses the same numbers).
pub const SemanticKind = enum(u8) {
    arbitrary = 0,
    vertex_id = 1,
    instance_id = 2,
    position = 3,
    clip_distance = 6,
    sample_index = 12,
    is_front_face = 13,
    coverage = 14,
    target = 16,
    depth = 17,

    /// The `D3D_NAME` the signature parts record.
    fn systemValue(k: SemanticKind) u32 {
        return switch (k) {
            .arbitrary => 0,
            .position => 1,
            .clip_distance => 2,
            .vertex_id => 6,
            .instance_id => 8,
            .is_front_face => 9,
            .sample_index => 10,
            .target => 64,
            .depth => 65,
            .coverage => 66,
        };
    }
};

/// DXIL's component types (`DXIL::ComponentType`), of which signatures use these.
pub const CompType = enum(u8) {
    i32 = 4,
    u32 = 5,
    /// A 16-bit float: a native 16-bit element (shader model 6.2).
    f16 = 8,
    f32 = 9,

    /// The signature parts' `DxilProgramSigCompType`.
    fn program(c: CompType) u8 {
        return switch (c) {
            .u32 => 1,
            .i32 => 2,
            .f32 => 3,
            .f16 => 6,
        };
    }
};

/// DXIL's interpolation modes (`DXIL::InterpolationMode`).
pub const Interp = enum(u8) {
    undefined = 0,
    constant = 1,
    linear = 2,
    linear_centroid = 3,
    linear_noperspective = 4,
    linear_noperspective_centroid = 5,
    linear_sample = 6,
    linear_noperspective_sample = 7,
};

/// One signature element: a single row of `cols` components. `row` is null for a system value outside the register file
/// (`SV_Depth`, `SV_Coverage` out, `SV_SampleIndex`). `used` is the mask of components the shader reads (input) or writes
/// (output), relative to `col`.
pub const Element = struct {
    name: []const u8,
    index: u32 = 0,
    kind: SemanticKind = .arbitrary,
    comp: CompType,
    interp: Interp = .undefined,
    cols: u8,
    row: ?u32,
    col: u8 = 0,
    used: u8,

    /// The register components the element covers.
    pub fn mask(e: Element) u8 {
        return @as(u8, @intCast((@as(u16, 1) << @intCast(e.cols)) - 1)) << @intCast(e.col);
    }
};

/// The pipeline stage, numbered as DXIL's shader kinds.
pub const Stage = enum(u8) { pixel = 0, vertex = 1, compute = 5 };

/// The `ISG1` or `OSG1` part of `elems`, owned by the caller. The part lists them by register and column, those outside the
/// register file last, as DXC does; its name table keeps the elements' own order, as do the module and `PSV0`.
pub fn writeSignature(gpa: Allocator, elems: []const Element, output: bool) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(gpa);
    // Each distinct name once, in order of first use, after the elements.
    const offsets = try gpa.alloc(u32, elems.len);
    defer gpa.free(offsets);
    const table_at: u32 = @intCast(8 + 32 * elems.len);
    for (elems, offsets, 0..) |e, *o, i| {
        o.* = for (elems[0..i], offsets[0..i]) |prev, at| {
            if (std.mem.eql(u8, prev.name, e.name)) break at;
        } else blk: {
            const at = table_at + @as(u32, @intCast(names.items.len));
            try names.appendSlice(gpa, e.name);
            try names.append(gpa, 0);
            break :blk at;
        };
    }
    const order = try gpa.alloc(u32, elems.len);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, elems, struct {
        fn lessThan(es: []const Element, i: u32, j: u32) bool {
            const ri = es[i].row orelse std.math.maxInt(u32);
            const rj = es[j].row orelse std.math.maxInt(u32);
            return ri < rj or (ri == rj and es[i].col < es[j].col);
        }
    }.lessThan);
    try put32(gpa, &out, @intCast(elems.len));
    try put32(gpa, &out, 8);
    for (order) |i| {
        const e = elems[i];
        const name = offsets[i];
        const m = e.mask();
        const used = e.used << @intCast(e.col);
        try put32(gpa, &out, 0); // stream
        try put32(gpa, &out, name);
        try put32(gpa, &out, e.index);
        try put32(gpa, &out, e.kind.systemValue());
        try put32(gpa, &out, e.comp.program());
        try put32(gpa, &out, e.row orelse 0xffff_ffff);
        try out.append(gpa, m);
        // Inputs record the components always read, outputs those never written.
        try out.append(gpa, if (output) ~used & 0xf else used);
        try out.appendNTimes(gpa, 0, 2);
        try put32(gpa, &out, 0); // minimum precision
    }
    try out.appendSlice(gpa, names.items);
    try out.appendNTimes(gpa, 0, (4 - out.items.len % 4) % 4);
    return out.toOwnedSlice(gpa);
}

fn put32(gpa: Allocator, out: *std.ArrayList(u8), v: u32) Allocator.Error!void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try out.appendSlice(gpa, &b);
}

/// What `PSV0` says about an entry point.
pub const Psv = struct {
    stage: Stage,
    entry: []const u8,
    inputs: []const Element = &.{},
    outputs: []const Element = &.{},
    /// Compute: the workgroup size.
    num_threads: [3]u32 = .{ 0, 0, 0 },
    /// Compute: the bytes of group-shared memory.
    shared_bytes: u32 = 0,
    /// Pixel: whether the shader runs per sample (an input interpolated at sample rate, or `SV_SampleIndex`).
    sample_frequency: bool = false,
    /// For each input component (row * 4 + column), the output components it flows into, as a bitmask of
    /// `outputVectors() * 4` bits; empty when there are no input or no output vectors.
    dependencies: []const u32 = &.{},
    /// The resource bindings, in `resources.psv_order`.
    resources: []const resources.Binding = &.{},
};

/// The rows a list of elements occupies in the register file.
pub fn vectors(elems: []const Element) u32 {
    var n: u32 = 0;
    for (elems) |e| if (e.row) |r| {
        n = @max(n, r + 1);
    };
    return n;
}

/// The 32-bit words a dependency mask of `outputs` output vectors takes.
pub fn maskWords(outputs: u32) u32 {
    return (outputs + 7) / 8;
}

/// The size of `PSV0`'s runtime info for validator version 1.10 (`PSVRuntimeInfo3` and the group-shared bytes after it).
pub const runtime_info_size = 60;

/// The `PSV0` part, owned by the caller.
pub fn writePsv(gpa: Allocator, p: Psv) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    // The string table: an empty string, each element's name unless it is a system value, then the entry point's name.
    var strings: std.ArrayList(u8) = .empty;
    defer strings.deinit(gpa);
    try strings.append(gpa, 0);
    var indices: std.ArrayList(u32) = .empty;
    defer indices.deinit(gpa);
    const all = try std.mem.concat(gpa, Element, &.{ p.inputs, p.outputs });
    defer gpa.free(all);
    const name_at = try gpa.alloc(u32, all.len);
    defer gpa.free(name_at);
    const index_at = try gpa.alloc(u32, all.len);
    defer gpa.free(index_at);
    for (all, name_at, index_at) |e, *n, *ix| {
        n.* = 0;
        if (e.kind == .arbitrary) {
            n.* = @intCast(strings.items.len);
            try strings.appendSlice(gpa, e.name);
            try strings.append(gpa, 0);
        }
        // An element's one semantic index, found in the table or added to it.
        ix.* = @intCast(std.mem.indexOfScalar(u32, indices.items, e.index) orelse blk: {
            try indices.append(gpa, e.index);
            break :blk indices.items.len - 1;
        });
    }
    const entry_at: u32 = @intCast(strings.items.len);
    try strings.appendSlice(gpa, p.entry);
    try strings.append(gpa, 0);
    try strings.appendNTimes(gpa, 0, (4 - strings.items.len % 4) % 4);

    const in_vectors = vectors(p.inputs);
    const out_vectors = vectors(p.outputs);
    var info: [runtime_info_size]u8 = @splat(0);
    switch (p.stage) {
        .vertex => info[0] = @intFromBool(for (p.outputs) |e| {
            if (e.kind == .position) break true;
        } else false),
        .pixel => {
            info[0] = @intFromBool(for (p.outputs) |e| {
                if (e.kind == .depth) break true;
            } else false);
            info[1] = @intFromBool(p.sample_frequency);
        },
        .compute => {},
    }
    std.mem.writeInt(u32, info[20..24], 0xffff_ffff, .little);
    info[24] = @backingInt(p.stage);
    info[28] = @intCast(p.inputs.len);
    info[29] = @intCast(p.outputs.len);
    info[31] = @intCast(in_vectors);
    info[32] = @intCast(out_vectors);
    for (p.num_threads, 0..) |n, i| std.mem.writeInt(u32, info[36 + 4 * i ..][0..4], n, .little);
    std.mem.writeInt(u32, info[48..52], entry_at, .little);
    std.mem.writeInt(u32, info[52..56], p.shared_bytes, .little);

    try put32(gpa, &out, info.len);
    try out.appendSlice(gpa, &info);
    try resources.writePsv(gpa, &out, p.resources);
    try put32(gpa, &out, @intCast(strings.items.len));
    try out.appendSlice(gpa, strings.items);
    try put32(gpa, &out, @intCast(indices.items.len));
    for (indices.items) |v| try put32(gpa, &out, v);
    if (all.len != 0) {
        try put32(gpa, &out, 16);
        for (all, name_at, index_at) |e, n, ix| {
            try put32(gpa, &out, n);
            try put32(gpa, &out, ix);
            try out.append(gpa, 1); // rows
            try out.append(gpa, if (e.row) |r| @intCast(r) else 0);
            try out.append(gpa, if (e.row != null) e.cols | e.col << 4 | 0x40 else e.cols);
            try out.append(gpa, @backingInt(e.kind));
            try out.append(gpa, e.comp.program());
            try out.append(gpa, @backingInt(e.interp));
            try out.appendNTimes(gpa, 0, 2); // dynamic index mask and stream, reserved
        }
    }
    if (in_vectors != 0 and out_vectors != 0) {
        std.debug.assert(p.dependencies.len == in_vectors * 4 * maskWords(out_vectors));
        for (p.dependencies) |v| try put32(gpa, &out, v);
    }
    return out.toOwnedSlice(gpa);
}

const testing = std.testing;
const container = @import("container.zig");

/// The `vertex_io` fixture's elements as DXC laid them out.
const vertex_io_inputs = [_]Element{
    .{ .name = "LOC", .comp = .f32, .cols = 3, .row = 0, .used = 7 },
    .{ .name = "LOC", .index = 1, .comp = .f32, .cols = 2, .row = 1, .used = 3 },
    .{ .name = "SV_VertexID", .kind = .vertex_id, .comp = .u32, .cols = 1, .row = 2, .used = 1 },
    .{ .name = "SV_InstanceID", .kind = .instance_id, .comp = .u32, .cols = 1, .row = 3, .used = 1 },
    .{ .name = "LOC", .index = 2, .comp = .f32, .cols = 4, .row = 4, .used = 0xf },
};
const vertex_io_outputs = [_]Element{
    .{ .name = "SV_Position", .kind = .position, .comp = .f32, .interp = .linear_noperspective, .cols = 4, .row = 0, .used = 0xf },
    .{ .name = "LOC", .comp = .f32, .interp = .linear, .cols = 2, .row = 1, .used = 3 },
    .{ .name = "LOC", .index = 1, .comp = .u32, .interp = .constant, .cols = 1, .row = 2, .used = 1 },
    .{ .name = "LOC", .index = 2, .comp = .f32, .interp = .linear_noperspective_centroid, .cols = 1, .row = 3, .used = 1 },
};

/// The `pixel_io` fixture's, where DXC packed `SV_IsFrontFace` beside `LOC1`.
const pixel_io_inputs = [_]Element{
    .{ .name = "SV_Position", .kind = .position, .comp = .f32, .interp = .linear_noperspective, .cols = 4, .row = 0, .used = 0xf },
    .{ .name = "LOC", .comp = .f32, .interp = .linear, .cols = 2, .row = 1, .used = 3 },
    .{ .name = "LOC", .index = 1, .comp = .u32, .interp = .constant, .cols = 1, .row = 2, .used = 1 },
    .{ .name = "SV_IsFrontFace", .kind = .is_front_face, .comp = .u32, .interp = .constant, .cols = 1, .row = 2, .col = 1, .used = 1 },
    .{ .name = "LOC", .index = 2, .comp = .f32, .interp = .linear_noperspective_centroid, .cols = 1, .row = 3, .used = 1 },
    .{ .name = "SV_SampleIndex", .kind = .sample_index, .comp = .u32, .interp = .constant, .cols = 1, .row = null, .used = 0 },
};
const pixel_io_outputs = [_]Element{
    .{ .name = "SV_Target", .kind = .target, .comp = .f32, .cols = 4, .row = 0, .used = 0xf },
    .{ .name = "SV_Depth", .kind = .depth, .comp = .f32, .cols = 1, .row = null, .used = 1 },
    .{ .name = "SV_Coverage", .kind = .coverage, .comp = .u32, .cols = 1, .row = null, .used = 1 },
};

fn fixture(comptime name: []const u8) !container.Container {
    const bytes = comptime for (container.dxc_fixtures) |f| {
        if (std.mem.eql(u8, f.name, name)) break f.bytes;
    } else @compileError("no DXC fixture " ++ name);
    return container.parse(testing.allocator, bytes);
}

test "the signature and PSV0 writers free what they built when an allocation fails" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn f(a: Allocator) !void {
            a.free(try writeSignature(a, &pixel_io_inputs, false));
            a.free(try writePsv(a, .{ .stage = .vertex, .entry = "main", .inputs = &vertex_io_inputs, .outputs = &vertex_io_outputs, .dependencies = &@as([20]u32, @splat(0)), .resources = &.{
                .{ .class = .uav, .kind = .raw_buffer, .space = 1, .register = 0 },
            } }));
        }
    }.f, .{});
}

fn expectPart(c: container.Container, code: *const [4]u8, got: []const u8) !void {
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, c.part(code).?, got);
}

test "the signature parts of DXC's vertex and pixel fixtures are rebuilt byte for byte" {
    const vs = try fixture("vertex_io");
    defer testing.allocator.free(vs.parts);
    try expectPart(vs, "ISG1", try writeSignature(testing.allocator, &vertex_io_inputs, false));
    try expectPart(vs, "OSG1", try writeSignature(testing.allocator, &vertex_io_outputs, true));
    const ps = try fixture("pixel_io");
    defer testing.allocator.free(ps.parts);
    try expectPart(ps, "ISG1", try writeSignature(testing.allocator, &pixel_io_inputs, false));
    try expectPart(ps, "OSG1", try writeSignature(testing.allocator, &pixel_io_outputs, true));
}

test "the PSV0 parts of DXC's fixtures are rebuilt byte for byte, dependency tables as DXC computed them" {
    const vs = try fixture("vertex_io");
    defer testing.allocator.free(vs.parts);
    // Input component k feeds output components: position.xyz and extra.xyzw add into SV_Position, uv into LOC0, the two ids into LOC1.
    var vs_deps: [20]u32 = @splat(0);
    for (0..3) |k| vs_deps[k] = @as(u32, 1) << @intCast(k);
    vs_deps[4] = 1 << 4;
    vs_deps[5] = 1 << 5;
    vs_deps[8] = 1 << 8;
    vs_deps[12] = 1 << 8;
    for (0..4) |k| vs_deps[16 + k] = @as(u32, 1) << @intCast(k);
    try expectPart(vs, "PSV0", try writePsv(testing.allocator, .{ .stage = .vertex, .entry = "main", .inputs = &vertex_io_inputs, .outputs = &vertex_io_outputs, .dependencies = &vs_deps }));
    const ps = try fixture("pixel_io");
    defer testing.allocator.free(ps.parts);
    var ps_deps: [16]u32 = @splat(0);
    for (0..4) |k| ps_deps[k] = @as(u32, 1) << @intCast(k);
    ps_deps[4] = 1;
    ps_deps[5] = 2;
    ps_deps[8] = 4;
    ps_deps[12] = 9;
    // `PSV0` lists elements in the module's order (their ids), where the signature part sorts them by register.
    const ps_inputs = [_]Element{ pixel_io_inputs[0], pixel_io_inputs[1], pixel_io_inputs[2], pixel_io_inputs[4], pixel_io_inputs[3], pixel_io_inputs[5] };
    try expectPart(ps, "PSV0", try writePsv(testing.allocator, .{ .stage = .pixel, .entry = "main", .inputs = &ps_inputs, .outputs = &pixel_io_outputs, .sample_frequency = true, .dependencies = &ps_deps }));
    const cs = try fixture("compute_shared");
    defer testing.allocator.free(cs.parts);
    try expectPart(cs, "PSV0", try writePsv(testing.allocator, .{ .stage = .compute, .entry = "main", .num_threads = .{ 4, 2, 1 }, .shared_bytes = 20 }));
    try testing.expectEqualSlices(u8, cs.part("ISG1").?, &.{ 0, 0, 0, 0, 8, 0, 0, 0 });
}

test "the PSV0 resource bindings of DXC's fixtures are rebuilt byte for byte" {
    const cb = try fixture("compute_buffer");
    defer testing.allocator.free(cb.parts);
    try expectPart(cb, "PSV0", try writePsv(testing.allocator, .{ .stage = .compute, .entry = "main", .num_threads = .{ 64, 1, 1 }, .resources = &.{
        .{ .class = .uav, .kind = .raw_buffer, .space = 1, .register = 0 },
    } }));
    // Every class and kind, CBVs first, then samplers, SRVs and UAVs: DXC's order.
    const ps = try fixture("pixel_resources");
    defer testing.allocator.free(ps.parts);
    const inputs = [_]Element{.{ .name = "LOC", .comp = .f32, .interp = .linear, .cols = 2, .row = 0, .used = 3 }};
    const outputs = [_]Element{.{ .name = "SV_Target", .kind = .target, .comp = .f32, .cols = 4, .row = 0, .used = 0xf }};
    try expectPart(ps, "PSV0", try writePsv(testing.allocator, .{ .stage = .pixel, .entry = "main", .inputs = &inputs, .outputs = &outputs, .dependencies = &.{ 0xf, 0xf, 0, 0 }, .resources = &.{
        .{ .class = .cbv, .kind = .cbuffer, .space = 0, .register = 0 },
        .{ .class = .cbv, .kind = .cbuffer, .space = 8, .register = 0 },
        .{ .class = .sampler, .kind = .sampler, .space = 1, .register = 1 },
        .{ .class = .srv, .kind = .raw_buffer, .space = 0, .register = 1 },
        .{ .class = .srv, .kind = .texture2d, .space = 1, .register = 0 },
        .{ .class = .srv, .kind = .texture2d, .space = 1, .register = 3 },
        .{ .class = .uav, .kind = .raw_buffer, .space = 0, .register = 2 },
        .{ .class = .uav, .kind = .texture2d, .space = 0, .register = 3 },
        .{ .class = .uav, .kind = .texture2d, .space = 0, .register = 4 },
    } }));
}
