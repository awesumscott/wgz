//! The DXBC container that carries DXIL (docs/design/d3d12-backend.md, "Shaders"): a header, a table of part offsets and the
//! parts, each a four-character code, a size and its bytes; the `DXIL` part's program header; and the validator hash in the
//! header, which every D3D12 runtime checks before it accepts a shader.
//!
//! Layout, from DXC's `include/dxc/DxilContainer/DxilContainer.h` (v1.10.2611), all fields little-endian:
//! - header (32 bytes): `DXBC`, the 16-byte digest, version 1.0 (two u16), the container's size in bytes, the part count;
//! - the u32 offset of each part from the start of the container;
//! - each part: its four-character code, its size in bytes (u32), its bytes.
//!
//! The digest is `hash` of the container from byte 20 (the version field: `offsetof(DxilContainerHeader, Version)`) to its
//! end, as DXC's validator computes it (`tools/clang/tools/dxcvalidator/dxcvalidator.cpp`, `HashAndUpdate`). The validator writes
//! the BYPASS sentinel instead for a pre-release shader model only, which the emitter never targets.
const std = @import("std");

const Allocator = std.mem.Allocator;

/// The container's first four bytes.
pub const magic = "DXBC".*;
/// Where the digest is.
pub const digest_offset = 4;
/// Where the bytes the digest covers start: the version, right after the digest.
pub const hashed_from = 20;
/// The header's size; the part offsets follow it.
pub const header_size = 32;

/// A part: its four-character code (`DXIL`, `ISG1`, `OSG1`, `PSV0`, `SFI0`, `HASH`, ...) and its bytes.
pub const Part = struct {
    code: [4]u8,
    data: []const u8,
};

/// The program kinds of a `DXIL` part's program version (DXC's `DXIL::ShaderKind`).
pub const ShaderKind = enum(u16) {
    pixel = 0,
    vertex = 1,
    geometry = 2,
    hull = 3,
    domain = 4,
    compute = 5,
    library = 6,
    mesh = 13,
    amplification = 14,
    _,
};

/// A `DXIL` part's program header and bitcode.
pub const Program = struct {
    kind: ShaderKind,
    /// The shader model, e.g. 6.0.
    model: Version,
    /// The DXIL version, e.g. 1.0.
    dxil: Version,
    bitcode: []const u8,
};

/// A major and minor version.
pub const Version = struct { major: u8, minor: u8 };

/// The magic of a program header's bitcode header.
const dxil_magic = "DXIL".*;

/// DXC's `ComputeHashRetail` (`lib/DxilHash/DxilHash.cpp`, v1.10.2611; published with PR 6846 and the HLSL spec's INF-0004):
/// MD5's rounds, constants and initial state with a different final block. Where MD5 ends the message with 0x80, zeros and the
/// 64-bit bit count, this puts the 32-bit bit count in the final block's first word, the remaining message bytes and the 0x80
/// and zero padding after it, and `byte count * 2 | 1` in its last word. When fewer than 8 bytes of the last 64-byte block are
/// free (more than 55 used), the message and the 0x80 padding fill that block and the counts go in one more. There is no key.
pub fn hash(data: []const u8) [16]u8 {
    const len: u32 = @intCast(data.len);
    var state = [4]u32{ 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476 };
    var at: usize = 0;
    while (data.len - at >= 64) : (at += 64) round(&state, data[at..][0..64]);
    const rest = data[at..];
    var block: [64]u8 = @splat(0);
    if (rest.len < 56) {
        @memcpy(block[4..][0..rest.len], rest);
        block[4 + rest.len] = 0x80;
    } else {
        @memcpy(block[0..rest.len], rest);
        block[rest.len] = 0x80;
        round(&state, &block);
        block = @splat(0);
    }
    std.mem.writeInt(u32, block[0..4], len << 3, .little);
    std.mem.writeInt(u32, block[60..64], len << 1 | 1, .little);
    round(&state, &block);
    var out: [16]u8 = undefined;
    for (state, 0..) |s, i| std.mem.writeInt(u32, out[i * 4 ..][0..4], s, .little);
    return out;
}

/// One MD5 compression of `chunk` into `state` (RFC 1321, 3.4).
fn round(state: *[4]u32, chunk: *const [64]u8) void {
    const shifts = [64]u5{
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9,  14, 20, 5, 9,  14, 20, 5, 9,  14, 20, 5, 9,  14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    };
    const k = comptime blk: {
        var t: [64]u32 = undefined;
        @setEvalBranchQuota(10000);
        for (&t, 0..) |*v, i| v.* = @intFromFloat(@floor(@abs(@sin(@as(f64, @floatFromInt(i + 1)))) * 4294967296.0));
        break :blk t;
    };
    var x: [16]u32 = undefined;
    for (&x, 0..) |*w, i| w.* = std.mem.readInt(u32, chunk[i * 4 ..][0..4], .little);
    var a = state[0];
    var b = state[1];
    var c = state[2];
    var d = state[3];
    for (0..64) |i| {
        const f, const g = switch (i / 16) {
            0 => .{ (b & c) | (~b & d), i },
            1 => .{ (b & d) | (c & ~d), (5 * i + 1) % 16 },
            2 => .{ b ^ c ^ d, (3 * i + 5) % 16 },
            else => .{ c ^ (b | ~d), (7 * i) % 16 },
        };
        const sum = a +% f +% k[i] +% x[g];
        a = d;
        d = c;
        c = b;
        b = b +% std.math.rotl(u32, sum, shifts[i]);
    }
    state[0] +%= a;
    state[1] +%= b;
    state[2] +%= c;
    state[3] +%= d;
}

/// The digest `container` should carry: `hash` of its bytes from `hashed_from` to the size its header gives.
pub fn digest(container: []const u8) [16]u8 {
    const size = std.mem.readInt(u32, container[24..28], .little);
    return hash(container[hashed_from..size]);
}

/// A container of `parts` in order, its digest filled in, owned by the caller. Every part's size must be a multiple of 4, as
/// DXC's are, so every part starts aligned.
pub fn write(gpa: Allocator, parts: []const Part) Allocator.Error![]u8 {
    var size: usize = header_size + 4 * parts.len;
    for (parts) |p| {
        std.debug.assert(p.data.len % 4 == 0);
        size += 8 + p.data.len;
    }
    const out = try gpa.alloc(u8, size);
    @memcpy(out[0..4], &magic);
    @memset(out[4..20], 0);
    std.mem.writeInt(u16, out[20..22], 1, .little);
    std.mem.writeInt(u16, out[22..24], 0, .little);
    std.mem.writeInt(u32, out[24..28], @intCast(size), .little);
    std.mem.writeInt(u32, out[28..32], @intCast(parts.len), .little);
    var at: usize = header_size + 4 * parts.len;
    for (parts, 0..) |p, i| {
        std.mem.writeInt(u32, out[header_size + 4 * i ..][0..4], @intCast(at), .little);
        @memcpy(out[at..][0..4], &p.code);
        std.mem.writeInt(u32, out[at + 4 ..][0..4], @intCast(p.data.len), .little);
        @memcpy(out[at + 8 ..][0..p.data.len], p.data);
        at += 8 + p.data.len;
    }
    out[digest_offset..][0..16].* = digest(out);
    return out;
}

/// What can be wrong with a container or a program part.
pub const Error = error{
    /// It does not start with `DXBC` (a program part: its bitcode header with `DXIL`).
    BadMagic,
    /// A size or offset points past the end.
    Truncated,
};

/// A container read by `parse`.
pub const Container = struct {
    digest: [16]u8,
    /// The parts, in table order; their bytes point into the container.
    parts: []const Part,

    /// The first part with `code`; null when none.
    pub fn part(c: Container, code: *const [4]u8) ?[]const u8 {
        for (c.parts) |p| if (std.mem.eql(u8, &p.code, code)) return p.data;
        return null;
    }
};

/// The digest and parts of `bytes`, the part table allocated in `gpa`.
pub fn parse(gpa: Allocator, bytes: []const u8) (Error || Allocator.Error)!Container {
    if (bytes.len < header_size) return error.Truncated;
    if (!std.mem.eql(u8, bytes[0..4], &magic)) return error.BadMagic;
    const size = std.mem.readInt(u32, bytes[24..28], .little);
    const count = std.mem.readInt(u32, bytes[28..32], .little);
    if (size > bytes.len or header_size + @as(u64, count) * 4 > size) return error.Truncated;
    const c = bytes[0..size];
    const parts = try gpa.alloc(Part, count);
    errdefer gpa.free(parts);
    for (parts, 0..) |*p, i| {
        const at = std.mem.readInt(u32, c[header_size + 4 * i ..][0..4], .little);
        if (@as(u64, at) + 8 > size) return error.Truncated;
        const len = std.mem.readInt(u32, c[at + 4 ..][0..4], .little);
        if (@as(u64, at) + 8 + len > size) return error.Truncated;
        p.* = .{ .code = c[at..][0..4].*, .data = c[at + 8 ..][0..len] };
    }
    return .{ .digest = c[digest_offset..][0..16].*, .parts = parts };
}

/// A `DXIL` part: the program header (program version, size in words, then the bitcode header: `DXIL`, the DXIL version, the
/// bitcode's offset from that header, its size) and `program.bitcode`, whose size must be a multiple of 4, as every bitstream's
/// is. Owned by the caller.
pub fn writeProgram(gpa: Allocator, program: Program) Allocator.Error![]u8 {
    std.debug.assert(program.bitcode.len % 4 == 0);
    const out = try gpa.alloc(u8, 24 + program.bitcode.len);
    const version = @as(u32, @backingInt(program.kind)) << 16 | @as(u32, program.model.major) << 4 | program.model.minor;
    std.mem.writeInt(u32, out[0..4], version, .little);
    std.mem.writeInt(u32, out[4..8], @intCast(out.len / 4), .little);
    @memcpy(out[8..12], &dxil_magic);
    std.mem.writeInt(u32, out[12..16], @as(u32, program.dxil.major) << 8 | program.dxil.minor, .little);
    std.mem.writeInt(u32, out[16..20], 16, .little);
    std.mem.writeInt(u32, out[20..24], @intCast(program.bitcode.len), .little);
    @memcpy(out[24..], program.bitcode);
    return out;
}

/// The program header and bitcode of a `DXIL` (or `STAT`) part's bytes; the bitcode points into `data`.
pub fn parseProgram(data: []const u8) Error!Program {
    if (data.len < 24) return error.Truncated;
    if (!std.mem.eql(u8, data[8..12], &dxil_magic)) return error.BadMagic;
    const version = std.mem.readInt(u32, data[0..4], .little);
    const dxil = std.mem.readInt(u32, data[12..16], .little);
    const offset = std.mem.readInt(u32, data[16..20], .little);
    const len = std.mem.readInt(u32, data[20..24], .little);
    if (8 + @as(u64, offset) + len > data.len) return error.Truncated;
    return .{
        .kind = @fromBackingInt(@intCast(version >> 16)),
        .model = .{ .major = @intCast(version >> 4 & 0xf), .minor = @intCast(version & 0xf) },
        .dxil = .{ .major = @intCast(dxil >> 8 & 0xff), .minor = @intCast(dxil & 0xff) },
        .bitcode = data[8 + offset ..][0..len],
    };
}

const testing = std.testing;
const zeros8: [8]u8 = @splat(0);

test "the hash of no bytes is the final block alone: count 0 and 0x80 first, then 1 last" {
    var block: [64]u8 = @splat(0);
    block[4] = 0x80;
    block[60] = 1;
    var state = [4]u32{ 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476 };
    round(&state, &block);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&state), &hash(""));
}

test "the MD5 compression is MD5's: with standard padding it gives RFC 1321's digest of \"abc\"" {
    var block: [64]u8 = @splat(0);
    @memcpy(block[0..3], "abc");
    block[3] = 0x80;
    block[56] = 24;
    var state = [4]u32{ 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476 };
    round(&state, &block);
    var want: [16]u8 = undefined;
    std.crypto.hash.Md5.hash("abc", &want, .{});
    try testing.expectEqualSlices(u8, &want, std.mem.sliceAsBytes(&state));
}

test "a written container reads back, with the digest of its bytes from offset 20" {
    const gpa = testing.allocator;
    const bytes = try write(gpa, &.{ .{ .code = "SFI0".*, .data = &zeros8 }, .{ .code = "ISG1".*, .data = &.{ 0, 0, 0, 0, 8, 0, 0, 0 } } });
    defer gpa.free(bytes);
    try testing.expectEqual(@as(usize, 32 + 8 + 16 + 16), bytes.len);
    try testing.expectEqualSlices(u8, &hash(bytes[20..]), bytes[4..20]);
    const c = try parse(gpa, bytes);
    defer gpa.free(c.parts);
    try testing.expectEqual(@as(usize, 2), c.parts.len);
    try testing.expectEqualSlices(u8, &zeros8, c.part("SFI0").?);
    try testing.expectEqual(@as(u8, 8), c.part("ISG1").?[4]);
    try testing.expect(c.part("DXIL") == null);
    try testing.expectEqualSlices(u8, bytes[4..20], &c.digest);
}

test "malformed containers are refused" {
    const gpa = testing.allocator;
    const bytes = try write(gpa, &.{.{ .code = "SFI0".*, .data = &zeros8 }});
    try testing.expectEqual(@as(usize, 52), bytes.len);
    defer gpa.free(bytes);
    try testing.expectError(error.Truncated, parse(gpa, bytes[0..31]));
    try testing.expectError(error.Truncated, parse(gpa, bytes[0 .. bytes.len - 1]));
    var bad = bytes[0..52].*;
    bad[0] = 'X';
    try testing.expectError(error.BadMagic, parse(gpa, &bad));
    // A part count whose table runs past the size; a part offset past the end; a part size past the end.
    for ([_]struct { at: usize, value: u32 }{ .{ .at = 28, .value = 100 }, .{ .at = 32, .value = 100 }, .{ .at = 40, .value = 9 } }) |e| {
        bad = bytes[0..52].*;
        std.mem.writeInt(u32, bad[e.at..][0..4], e.value, .little);
        try testing.expectError(error.Truncated, parse(gpa, &bad));
    }
}

test "a program part reads back" {
    const gpa = testing.allocator;
    const program: Program = .{ .kind = .compute, .model = .{ .major = 6, .minor = 0 }, .dxil = .{ .major = 1, .minor = 0 }, .bitcode = "BC\xc0\xde" };
    const data = try writeProgram(gpa, program);
    defer gpa.free(data);
    // cs_6_0 is 0x00050060; 7 words; DXIL 1.0 is 0x100.
    try testing.expectEqualSlices(u8, &.{ 0x60, 0, 5, 0, 7, 0, 0, 0, 'D', 'X', 'I', 'L', 0, 1, 0, 0, 16, 0, 0, 0, 4, 0, 0, 0 }, data[0..24]);
    try testing.expectEqualDeep(program, try parseProgram(data));
    try testing.expectError(error.Truncated, parseProgram(data[0..23]));
    try testing.expectError(error.Truncated, parseProgram(data[0..27]));
    var bad = data[0..28].*;
    bad[8] = 'X';
    try testing.expectError(error.BadMagic, parseProgram(&bad));
}

/// Containers DXC built (`fixtures/*.hlsl`; the command line is in docs/design/d3d12-backend.md, "X1 as built"). Their hashed
/// lengths cover both final-block cases: `compute_empty`'s leaves 56 bytes in the last block, the others fewer.
pub const dxc_fixtures = [_]struct { name: []const u8, bytes: []const u8 }{
    .{ .name = "compute_empty", .bytes = @embedFile("fixtures/compute_empty.dxil") },
    .{ .name = "compute_buffer", .bytes = @embedFile("fixtures/compute_buffer.dxil") },
    .{ .name = "vertex_color", .bytes = @embedFile("fixtures/vertex_color.dxil") },
    .{ .name = "pixel_texture", .bytes = @embedFile("fixtures/pixel_texture.dxil") },
    .{ .name = "vertex_io", .bytes = @embedFile("fixtures/vertex_io.dxil") },
    .{ .name = "pixel_io", .bytes = @embedFile("fixtures/pixel_io.dxil") },
    .{ .name = "compute_shared", .bytes = @embedFile("fixtures/compute_shared.dxil") },
    .{ .name = "pixel_resources", .bytes = @embedFile("fixtures/pixel_resources.dxil") },
};

test "the hash of every DXC-built container from offset 20 is the digest DXC wrote" {
    var long_tail = false;
    var short_tail = false;
    for (dxc_fixtures) |f| {
        const c = try parse(testing.allocator, f.bytes);
        defer testing.allocator.free(c.parts);
        try testing.expectEqualSlices(u8, &c.digest, &digest(f.bytes));
        if ((f.bytes.len - hashed_from) % 64 >= 56) long_tail = true else short_tail = true;
        // Rebuilt from its parts, the container is DXC's byte for byte.
        const again = try write(testing.allocator, c.parts);
        defer testing.allocator.free(again);
        try testing.expectEqualSlices(u8, f.bytes, again);
    }
    try testing.expect(long_tail and short_tail);
}
