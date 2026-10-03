//! Floating-origin upload helpers. Positions stay f64 on the CPU; f32 is produced only at GPU
//! upload, as `position - camera_origin`. The subtraction happens in f64 and the (small) result
//! is rounded to f32, so precision depends on distance from the camera, not from the world origin.
//! Pure math, no GPU dependency, so it compiles everywhere (native and wasm).
const std = @import("std");

/// An f64 position (e.g. ECEF metres).
pub const Vec3 = [3]f64;

/// `p - origin` computed in f64, rounded to f32.
pub fn relative(p: Vec3, origin: Vec3) [3]f32 {
    return .{
        @floatCast(p[0] - origin[0]),
        @floatCast(p[1] - origin[1]),
        @floatCast(p[2] - origin[2]),
    };
}

/// `p - origin` for 2D positions (e.g. projected map coordinates).
pub fn relative2(p: [2]f64, origin: [2]f64) [2]f32 {
    return .{ @floatCast(p[0] - origin[0]), @floatCast(p[1] - origin[1]) };
}

/// Converts `src[i] - origin` into `dst[i]`. Lengths must match.
pub fn relativeInto(dst: [][3]f32, src: []const Vec3, origin: Vec3) void {
    std.debug.assert(dst.len == src.len);
    for (dst, src) |*d, p| d.* = relative(p, origin);
}

/// Like `relativeInto`, writing tightly packed x,y,z floats into a flat slice (e.g. a mapped
/// buffer range from `Buffer.mappedRangeMut(f32, ...)`). `dst.len` must be `3 * src.len`.
pub fn relativeIntoFlat(dst: []f32, src: []const Vec3, origin: Vec3) void {
    std.debug.assert(dst.len == src.len * 3);
    for (src, 0..) |p, i| {
        const r = relative(p, origin);
        dst[i * 3 ..][0..3].* = r;
    }
}

/// Writes `src[i] - origin` as x,y,z f32 triples into a byte slice (a mapped range or a staging
/// array). `dst.len` must be `12 * src.len`. Returns `dst`.
pub fn relativeIntoBytes(dst: []u8, src: []const Vec3, origin: Vec3) []u8 {
    std.debug.assert(dst.len == src.len * 12);
    for (src, 0..) |p, i| {
        const r = relative(p, origin);
        @memcpy(dst[i * 12 ..][0..12], std.mem.asBytes(&r));
    }
    return dst;
}

/// Converts and uploads positions through a caller-provided `scratch` (at least `12 * src.len`
/// bytes), so no allocation happens here. `queue` is anything with
/// `writeBuffer(buf, offset, bytes)` (`gpu.Queue`).
pub fn uploadRelative(queue: anytype, buf: anytype, offset: u64, scratch: []u8, src: []const Vec3, origin: Vec3) void {
    std.debug.assert(scratch.len >= src.len * 12);
    queue.writeBuffer(buf, offset, relativeIntoBytes(scratch[0 .. src.len * 12], src, origin));
}

/// The per-item translation to hand a shader: the item's f64 origin minus the camera origin.
/// Item vertices are stored relative to the item origin (small f32), and the shader adds this.
pub fn itemOffset(item_origin: Vec3, camera_origin: Vec3) [3]f32 {
    return relative(item_origin, camera_origin);
}

const ecef_r = 6378137.0;

test "relative is exact for small offsets" {
    const r = relative(.{ 10, 20, 30 }, .{ 1, 2, 3 });
    try std.testing.expectEqual([3]f32{ 9, 18, 27 }, r);
}

test "far from the origin: naive f32 loses metres, floating origin keeps sub-millimetre" {
    // Camera and vertices within ~1 km of it, both at Earth radius in ECEF metres.
    const cam: Vec3 = .{ ecef_r + 123.456789, 4321.987654, -2468.135791 };
    var worst_naive: f64 = 0;
    var worst_rel: f64 = 0;
    for (0..50) |i| {
        const d: f64 = @floatFromInt(i);
        const off: Vec3 = .{ 17.3137 * d + 0.001234, -12.7771 * d + 0.000321, 6.1234 * d + 0.000777 };
        const p: Vec3 = .{ cam[0] + off[0], cam[1] + off[1], cam[2] + off[2] };
        const r = relative(p, cam);
        for (0..3) |k| {
            const naive = @as(f32, @floatCast(p[k])) - @as(f32, @floatCast(cam[k]));
            worst_naive = @max(worst_naive, @abs(@as(f64, naive) - off[k]));
            worst_rel = @max(worst_rel, @abs(@as(f64, r[k]) - off[k]));
        }
    }
    // Naive error is on the order of the f32 ulp at 6.4e6 (0.5 m); floating origin stays below 0.1 mm.
    try std.testing.expect(worst_naive > 0.1);
    try std.testing.expect(worst_rel < 1e-4);
}

test "batch conversion variants agree and are sub-millimetre" {
    const cam: Vec3 = .{ ecef_r, 10.5, 20.25 };
    const src = [_]Vec3{
        .{ ecef_r + 0.0004, 10.5 + 100.0006, 20.25 - 50.0003 },
        .{ ecef_r - 750.12345, 10.5, 20.25 + 999.9999 },
        .{ ecef_r, 10.5, 20.25 },
    };
    var tri: [3][3]f32 = undefined;
    relativeInto(&tri, &src, cam);
    var flat: [9]f32 = undefined;
    relativeIntoFlat(&flat, &src, cam);
    var bytes: [36]u8 align(4) = undefined;
    _ = relativeIntoBytes(&bytes, &src, cam);
    const from_bytes = std.mem.bytesAsSlice(f32, &bytes);
    for (src, 0..) |p, i| for (0..3) |k| {
        const w = p[k] - cam[k];
        try std.testing.expect(@abs(@as(f64, tri[i][k]) - w) < 1e-4);
        try std.testing.expectEqual(tri[i][k], flat[i * 3 + k]);
        try std.testing.expectEqual(tri[i][k], from_bytes[i * 3 + k]);
    };
    try std.testing.expectEqual([3]f32{ 0, 0, 0 }, tri[2]);
}

test "uploadRelative writes converted bytes through the queue" {
    const FakeQueue = struct {
        got: [24]u8 align(4) = undefined,
        got_len: usize = 0,
        off: u64 = 0,
        fn writeBuffer(self: *@This(), buf: u8, offset: u64, data: []const u8) void {
            _ = buf;
            self.off = offset;
            self.got_len = data.len;
            @memcpy(self.got[0..data.len], data);
        }
    };
    var q: FakeQueue = .{};
    var scratch: [24]u8 = undefined;
    const src = [_]Vec3{ .{ ecef_r + 5, 1, 2 }, .{ ecef_r + 6.5, 3, 4 } };
    uploadRelative(&q, @as(u8, 0), 64, &scratch, &src, .{ ecef_r, 0, 0 });
    try std.testing.expectEqual(@as(u64, 64), q.off);
    try std.testing.expectEqual(@as(usize, 24), q.got_len);
    const f = std.mem.bytesAsSlice(f32, q.got[0..24]);
    try std.testing.expectEqual(@as(f32, 5), f[0]);
    try std.testing.expectEqual(@as(f32, 6.5), f[3]);
    try std.testing.expectEqual(@as(f32, 4), f[5]);
}

test "itemOffset: item and camera both at Earth scale" {
    const cam: Vec3 = .{ ecef_r, 0, 0 };
    const item: Vec3 = .{ ecef_r + 0.0123, 0.0456, -0.0789 };
    const o = itemOffset(item, cam);
    try std.testing.expect(@abs(@as(f64, o[0]) - 0.0123) < 1e-6);
    try std.testing.expect(@abs(@as(f64, o[2]) + 0.0789) < 1e-6);
}
