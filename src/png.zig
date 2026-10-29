//! Minimal PNG writer and reader for 8-bit RGBA images: any viewer opens what `encode` writes (stored, i.e. uncompressed,
//! deflate blocks, filter 0), and `decode` reads exactly that form back. It is not a general PNG decoder. Allocation-free to
//! read, so wasm builds can decode an embedded reference with a fixed buffer.
const std = @import("std");

const signature = [8]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };
const max_stored = 65535;

/// Errors from `decode`.
pub const Error = error{
    /// Not a PNG, truncated, or a checksum or length does not match.
    BadPng,
    /// Valid PNG of a kind `decode` does not read (not 8-bit RGBA, compressed, filtered, several IDAT chunks).
    Unsupported,
    /// The output buffer is smaller than `width * height * 4`.
    BufferTooSmall,
};

/// Dimensions of a decoded image.
pub const Info = struct { width: u32, height: u32 };

fn putChunk(list: *std.ArrayList(u8), alloc: std.mem.Allocator, kind: *const [4]u8, data: []const u8) !void {
    var word: [4]u8 = undefined;
    std.mem.writeInt(u32, &word, @intCast(data.len), .big);
    try list.appendSlice(alloc, &word);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    try list.appendSlice(alloc, kind);
    try list.appendSlice(alloc, data);
    std.mem.writeInt(u32, &word, crc.final(), .big);
    try list.appendSlice(alloc, &word);
}

/// Encodes tightly packed RGBA8 rows as a PNG. `rgba` holds `width * height * 4` bytes. Caller frees the result.
pub fn encode(alloc: std.mem.Allocator, width: u32, height: u32, rgba: []const u8) std.mem.Allocator.Error![]u8 {
    std.debug.assert(rgba.len == @as(usize, width) * height * 4);
    const row = @as(usize, width) * 4;
    const raw_len = (row + 1) * height;

    var zdata: std.ArrayList(u8) = .empty;
    defer zdata.deinit(alloc);
    try zdata.appendSlice(alloc, &.{ 0x78, 0x01 });
    var adler: std.hash.Adler32 = .{};
    var block: [max_stored + 5]u8 = undefined;
    var pos: usize = 0; // offset into the filtered stream
    var y: usize = 0;
    var col: usize = 0; // bytes of the current row already consumed (0 = filter byte next)
    while (true) {
        const n: usize = @min(max_stored, raw_len - pos);
        var filled: usize = 0;
        while (filled < n) {
            if (col == 0) {
                block[5 + filled] = 0;
                filled += 1;
                col = 1;
                continue;
            }
            const take = @min(n - filled, row - (col - 1));
            @memcpy(block[5 + filled ..][0..take], rgba[y * row + (col - 1) ..][0..take]);
            filled += take;
            col += take;
            if (col - 1 == row) {
                col = 0;
                y += 1;
            }
        }
        const last = pos + n == raw_len;
        block[0] = @intFromBool(last);
        std.mem.writeInt(u16, block[1..3], @intCast(n), .little);
        std.mem.writeInt(u16, block[3..5], @intCast(~@as(u16, @intCast(n))), .little);
        adler.update(block[5..][0..n]);
        try zdata.appendSlice(alloc, block[0 .. 5 + n]);
        pos += n;
        if (last) break;
    }
    var word: [4]u8 = undefined;
    std.mem.writeInt(u32, &word, adler.adler, .big);
    try zdata.appendSlice(alloc, &word);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, &signature);
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8..13].* = .{ 8, 6, 0, 0, 0 };
    try putChunk(&out, alloc, "IHDR", &ihdr);
    try putChunk(&out, alloc, "IDAT", zdata.items);
    try putChunk(&out, alloc, "IEND", "");
    return out.toOwnedSlice(alloc);
}

fn chunk(png: []const u8, at: *usize, kind: *const [4]u8) Error![]const u8 {
    if (png.len < at.* + 12) return error.BadPng;
    const len = std.mem.readInt(u32, png[at.*..][0..4], .big);
    if (png.len - at.* - 12 < len) return error.BadPng;
    if (!std.mem.eql(u8, png[at.* + 4 ..][0..4], kind)) return error.BadPng;
    const data = png[at.* + 8 ..][0..len];
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    if (crc.final() != std.mem.readInt(u32, png[at.* + 8 + len ..][0..4], .big)) return error.BadPng;
    at.* += 12 + len;
    return data;
}

/// Decodes a PNG written by `encode` into `out` (tightly packed RGBA8) and returns its size.
pub fn decode(png: []const u8, out: []u8) Error!Info {
    if (png.len < 8 or !std.mem.eql(u8, png[0..8], &signature)) return error.BadPng;
    var at: usize = 8;
    const ihdr = try chunk(png, &at, "IHDR");
    if (ihdr.len != 13) return error.BadPng;
    if (!std.mem.eql(u8, ihdr[8..13], &.{ 8, 6, 0, 0, 0 })) return error.Unsupported;
    const width = std.mem.readInt(u32, ihdr[0..4], .big);
    const height = std.mem.readInt(u32, ihdr[4..8], .big);
    const row = @as(usize, width) * 4;
    if (out.len < row * height) return error.BufferTooSmall;
    const z = try chunk(png, &at, "IDAT");
    _ = try chunk(png, &at, "IEND");

    if (z.len < 6 or z[0] != 0x78) return error.BadPng;
    var p: usize = 2;
    var adler: std.hash.Adler32 = .{};
    var y: usize = 0;
    var col: usize = 0;
    while (true) {
        if (z.len < p + 5) return error.BadPng;
        const head = z[p];
        if (head & 0b110 != 0) return error.Unsupported;
        const n = std.mem.readInt(u16, z[p + 1 ..][0..2], .little);
        if (std.mem.readInt(u16, z[p + 3 ..][0..2], .little) != ~n) return error.BadPng;
        p += 5;
        if (z.len < p + n + 4) return error.BadPng;
        adler.update(z[p..][0..n]);
        for (z[p..][0..n]) |b| {
            if (y >= height) return error.BadPng;
            if (col == 0) {
                if (b != 0) return error.Unsupported;
            } else out[y * row + col - 1] = b;
            col += 1;
            if (col == row + 1) {
                col = 0;
                y += 1;
            }
        }
        p += n;
        if (head & 1 != 0) break;
    }
    if (y != height or col != 0) return error.BadPng;
    if (p + 4 != z.len or std.mem.readInt(u32, z[p..][0..4], .big) != adler.adler) return error.BadPng;
    return .{ .width = width, .height = height };
}

test "encode writes the PNG signature and a known tiny image" {
    const png = try encode(std.testing.allocator, 1, 1, &.{ 255, 0, 0, 255 });
    defer std.testing.allocator.free(png);
    try std.testing.expectEqualSlices(u8, &signature, png[0..8]);
    // IHDR chunk for 1x1 RGBA8: length 13, CRC 0x1F15C489 (the well-known value for this header).
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 0x1F, 0x15, 0xC4, 0x89 }, png[8..33]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xAE, 0x42, 0x60, 0x82 }, png[png.len - 12 ..]);
}

test "decode round-trips encode, including images spanning several stored blocks" {
    // 200x120 RGBA = 96120 filtered bytes: two stored blocks, one splitting a row.
    const w = 200;
    const h = 120;
    var img: [w * h * 4]u8 = undefined;
    for (&img, 0..) |*b, i| b.* = @truncate(i *% 2654435761 >> 7);
    const png = try encode(std.testing.allocator, w, h, &img);
    defer std.testing.allocator.free(png);
    var out: [w * h * 4]u8 = undefined;
    const info = try decode(png, &out);
    try std.testing.expectEqual(Info{ .width = w, .height = h }, info);
    try std.testing.expectEqualSlices(u8, &img, &out);
}

test "encode frees what it allocated when an allocation fails" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = n });
        if (encode(failing.allocator(), 2, 2, &@as([16]u8, @splat(1)))) |png| {
            std.testing.allocator.free(png);
            break;
        } else |e| try std.testing.expectEqual(error.OutOfMemory, e);
    }
    try std.testing.expect(n > 0);
}

test "decode rejects damage and unsupported forms" {
    const png = try encode(std.testing.allocator, 2, 2, &@as([16]u8, @splat(7)));
    defer std.testing.allocator.free(png);
    var out: [16]u8 = undefined;
    var small: [8]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, decode(png, &small));
    try std.testing.expectError(error.BadPng, decode(png[0..20], &out));
    try std.testing.expectError(error.BadPng, decode("not a png at all", &out));

    const bad = try std.testing.allocator.dupe(u8, png);
    defer std.testing.allocator.free(bad);
    bad[40] ^= 1; // inside IDAT: its CRC no longer matches
    try std.testing.expectError(error.BadPng, decode(bad, &out));

    @memcpy(bad, png);
    bad[25] = 2; // colour type 2 (RGB): the CRC check comes later, so patch it too
    var crc = std.hash.Crc32.init();
    crc.update("IHDR");
    crc.update(bad[16..29]);
    std.mem.writeInt(u32, bad[29..33], crc.final(), .big);
    try std.testing.expectError(error.Unsupported, decode(bad, &out));
}
