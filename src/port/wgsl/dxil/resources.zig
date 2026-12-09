//! The resources of a DXIL entry point (docs/design/d3d12-backend.md, "Binding model"): how a WGSL binding becomes a D3D12
//! register, and `PSV0`'s resource bindings, written and read back. DXC's validator checks that `PSV0` lists what the module's
//! `dx.resources` declares, and the runtime reads `PSV0` to match the shader against its root signature.
//!
//! `@group` is the register space and `@binding` the register, per class: `b` uniform buffers, `t` sampled textures and
//! read-only storage buffers, `u` read-write storage buffers and storage textures, `s` samplers. Space 8 is wgz's own: `b0,
//! space8` holds the system constants a shader reads (`system_register`), which the backend sets as root constants.
const std = @import("std");

const Allocator = std.mem.Allocator;

/// wgz's own register space; no bind group reaches it (WebGPU allows 8 groups at most, 0 to 7).
pub const system_space = 8;

/// The register of the system constants in `system_space`: a vertex shader's draw constants (`first_vertex`, `first_instance`;
/// WGSL's `vertex_index` and `instance_index` include them, D3D's `SV_VertexID` and `SV_InstanceID` do not), or a compute shader's
/// `num_workgroups` (x, y, z), which D3D has no system value for.
pub const system_register = 0;

/// The register of the immediates (16 root constants) in `system_space`: the CBV a shader reads its `immediate` variable from.
pub const immediates_register = 1;

/// DXIL's resource classes (`DXIL::ResourceClass`), in `dx.resources`'s order: SRVs, UAVs, CBVs, samplers. `PSV0` and the
/// handles' range ids go CBVs, samplers, SRVs, UAVs (`psv_order`).
pub const Class = enum(u8) { srv = 0, uav = 1, cbv = 2, sampler = 3 };

/// The order `PSV0` lists the classes in, as DXC's container writer does.
pub const psv_order = [_]Class{ .cbv, .sampler, .srv, .uav };

/// DXIL's resource kinds (`DXIL::ResourceKind`) the emitter uses.
pub const Kind = enum(u8) { texture2d = 2, raw_buffer = 11, cbuffer = 13, sampler = 14 };

/// A binding: its class and kind, and the register and space it is bound at. A binding array takes `count` registers from
/// `register` on.
pub const Binding = struct {
    class: Class,
    kind: Kind,
    space: u32,
    register: u32,
    count: u32 = 1,
    /// A UAV an atomic of a 64-bit integer touches, `PSV0`'s `UsedByAtomic64` flag.
    atomic64: bool = false,

    /// `PSV0`'s resource type (`PSVResourceType`): sampler 1, CBV 2, typed SRV 3, raw SRV 4, typed UAV 6, raw UAV 7.
    pub fn psvType(b: Binding) u32 {
        const raw = b.kind == .raw_buffer;
        return switch (b.class) {
            .sampler => 1,
            .cbv => 2,
            .srv => if (raw) 4 else 3,
            .uav => if (raw) 7 else 6,
        };
    }

    /// The register's HLSL name: `b3`, `t0, space1`.
    pub fn format(b: Binding, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const letter: u8 = switch (b.class) {
            .srv => 't',
            .uav => 'u',
            .cbv => 'b',
            .sampler => 's',
        };
        try w.print("{c}{d}", .{ letter, b.register });
        if (b.space != 0) try w.print(", space{d}", .{b.space});
    }
};

/// The size of one `PSV0` resource binding for validator 1.10 (`PSVResourceBindInfo1`).
pub const psv_entry_size = 24;

/// Appends `PSV0`'s resource count and, when there are any, the entry size and each binding (`PSVResourceBindInfo1`: type,
/// space, lower and upper bound, kind, flags).
pub fn writePsv(gpa: Allocator, out: *std.ArrayList(u8), bindings: []const Binding) Allocator.Error!void {
    try put32(gpa, out, @intCast(bindings.len));
    if (bindings.len == 0) return;
    try put32(gpa, out, psv_entry_size);
    for (bindings) |b| for ([_]u32{ b.psvType(), b.space, b.register, b.register + b.count - 1, @backingInt(b.kind), @intFromBool(b.atomic64) }) |v| try put32(gpa, out, v);
}

fn put32(gpa: Allocator, out: *std.ArrayList(u8), v: u32) Allocator.Error!void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .little);
    try out.appendSlice(gpa, &b);
}

/// What reading `PSV0` back can find wrong.
pub const ReadError = error{
    /// The part is not laid out as `writePsv` writes it.
    Malformed,
} || Allocator.Error;

/// The bindings `PSV0` part `psv` lists, in its order.
pub fn readPsv(a: Allocator, psv: []const u8) ReadError![]Binding {
    var at: usize = 0;
    const info = try word(psv, &at);
    at += info;
    const n = try word(psv, &at);
    if (n == 0) return &.{};
    if (try word(psv, &at) != psv_entry_size) return error.Malformed;
    const out = try a.alloc(Binding, n);
    for (out) |*b| {
        const ty = try word(psv, &at);
        const space = try word(psv, &at);
        const lower = try word(psv, &at);
        const upper = try word(psv, &at);
        if (upper < lower) return error.Malformed;
        const kind = std.enums.fromInt(Kind, try word(psv, &at)) orelse return error.Malformed;
        const flags = try word(psv, &at);
        b.* = .{
            .class = switch (ty) {
                1 => .sampler,
                2 => .cbv,
                3, 4 => .srv,
                6, 7 => .uav,
                else => return error.Malformed,
            },
            .kind = kind,
            .space = space,
            .register = lower,
            .count = upper - lower + 1,
            .atomic64 = flags == 1,
        };
        if (flags > 1) return error.Malformed;
        // A CBV and a sampler have their own kinds, which nothing else has.
        if (b.psvType() != ty or (b.class == .cbv) != (kind == .cbuffer) or (b.class == .sampler) != (kind == .sampler)) return error.Malformed;
    }
    return out;
}

fn word(bytes: []const u8, at: *usize) ReadError!u32 {
    if (at.* + 4 > bytes.len) return error.Malformed;
    defer at.* += 4;
    return std.mem.readInt(u32, bytes[at.*..][0..4], .little);
}

const testing = std.testing;

test "PSV0 bindings read back as written, and a part that is not laid out so is refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bindings = [_]Binding{
        .{ .class = .cbv, .kind = .cbuffer, .space = system_space, .register = system_register },
        .{ .class = .sampler, .kind = .sampler, .space = 1, .register = 1 },
        .{ .class = .srv, .kind = .raw_buffer, .space = 0, .register = 1 },
        .{ .class = .srv, .kind = .texture2d, .space = 1, .register = 0 },
        .{ .class = .uav, .kind = .raw_buffer, .space = 0, .register = 2 },
        .{ .class = .uav, .kind = .texture2d, .space = 0, .register = 3 },
        .{ .class = .srv, .kind = .texture2d, .space = 2, .register = 4, .count = 16 },
    };
    var out: std.ArrayList(u8) = .empty;
    try put32(a, &out, 4);
    try put32(a, &out, 0xabcd);
    try writePsv(a, &out, &bindings);
    try testing.expectEqualSlices(Binding, &bindings, try readPsv(a, out.items));
    // Types 2, 1, 4, 3, 7, 6.
    try testing.expectEqual(@as(u8, 4), out.items[16 + 24 * 2]);
    try testing.expectEqual(@as(u8, 6), out.items[16 + 24 * 5]);

    var none: std.ArrayList(u8) = .empty;
    try put32(a, &none, 0);
    try writePsv(a, &none, &.{});
    try testing.expectEqual(@as(usize, 0), (try readPsv(a, none.items)).len);

    const truncated = out.items[0 .. out.items.len - 1];
    try testing.expectError(error.Malformed, readPsv(a, truncated));
    for ([_]struct { at: usize, v: u32 }{
        .{ .at = 12, .v = 16 }, // entry size
        .{ .at = 16, .v = 5 }, // type
        .{ .at = 16 + 24 * 2 + 12, .v = 0 }, // upper bound below the lower
        .{ .at = 16 + 16, .v = 99 }, // kind
        .{ .at = 16 + 16, .v = @backingInt(Kind.raw_buffer) }, // a raw CBV
        .{ .at = 16 + 24 * 2 + 16, .v = @backingInt(Kind.cbuffer) }, // an SRV of the CBV kind
    }) |bad| {
        const copy = try a.dupe(u8, out.items);
        std.mem.writeInt(u32, copy[bad.at..][0..4], bad.v, .little);
        try testing.expectError(error.Malformed, readPsv(a, copy));
    }
}

test "the register names" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("b0, space8", try std.fmt.bufPrint(&buf, "{f}", .{Binding{ .class = .cbv, .kind = .cbuffer, .space = 8, .register = 0 }}));
    try testing.expectEqualStrings("s2", try std.fmt.bufPrint(&buf, "{f}", .{Binding{ .class = .sampler, .kind = .sampler, .space = 0, .register = 2 }}));
    try testing.expectEqualStrings("t1, space3", try std.fmt.bufPrint(&buf, "{f}", .{Binding{ .class = .srv, .kind = .texture2d, .space = 3, .register = 1 }}));
    try testing.expectEqualStrings("u4", try std.fmt.bufPrint(&buf, "{f}", .{Binding{ .class = .uav, .kind = .raw_buffer, .space = 0, .register = 4 }}));
}

test "a UAV an atomic of 64 bits touches has PSV0's UsedByAtomic64 flag, which reads back" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    // The part starts with the size of its runtime info, none here.
    try out.appendNTimes(testing.allocator, 0, 4);
    const bindings = [_]Binding{
        .{ .class = .uav, .kind = .raw_buffer, .space = 0, .register = 0, .atomic64 = true },
        .{ .class = .uav, .kind = .raw_buffer, .space = 0, .register = 1 },
    };
    try writePsv(testing.allocator, &out, &bindings);
    const back = try readPsv(testing.allocator, out.items);
    defer testing.allocator.free(back);
    try testing.expectEqualSlices(Binding, &bindings, back);
    // A flag the validator has no meaning for is not a binding.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    std.mem.writeInt(u32, out.items[out.items.len - 4 ..][0..4], 2, .little);
    try testing.expectError(error.Malformed, readPsv(arena.allocator(), out.items));
}
