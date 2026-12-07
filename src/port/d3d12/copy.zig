//! The buffer side of a copy between a buffer and a texture (`docs/design/d3d12-backend.md`, "Device, adapters and surfaces"):
//! D3D12 names it as a placed footprint whose offset is a multiple of 512 bytes and whose row pitch is a multiple of 256, while
//! WebGPU allows any offset that is a multiple of the texel. So each image of a copy (an array layer, or a depth slice) is
//! re-based: its footprint starts at the 512-byte boundary below the data and grows by the rows and texels between, and the copy
//! names the box of it the data is in. When the data's rows straddle the footprint's (a row starts so far into one that it ends in
//! the next), the image takes two footprints: the texels that fit, and the rest from the next row on. Pure.
const std = @import("std");

/// Where a footprint starts.
pub const placement: u64 = 512;
/// What a footprint's row pitch is a multiple of.
pub const pitch_alignment: u32 = 256;

/// One `CopyTextureRegion`'s buffer side: a footprint of `width` by `height` texels at `offset` in rows of `pitch` bytes, the box
/// of it the copy covers (`left`, `top` to `right`, `bottom`, in texels and rows), and how far from the copy's origin, in texels
/// along x, the box goes in the texture.
pub const Piece = struct {
    offset: u64,
    width: u32,
    height: u32,
    pitch: u32,
    left: u32,
    top: u32,
    right: u32,
    bottom: u32,
    x: u32,
};

/// The pieces of one image of `w` by `h` texels of `texel` bytes whose data starts at `offset` in rows of `pitch` bytes. `pitch`
/// is a multiple of 256 and holds a row, `offset` is a multiple of `texel`.
pub fn pieces(offset: u64, pitch: u32, texel: u32, w: u32, h: u32, out: *[2]Piece) []Piece {
    const base = offset - offset % placement;
    const skew: u32 = @intCast(offset - base);
    const skew_rows = skew / pitch;
    const skew_x = (skew % pitch) / texel;
    const fits = (pitch - skew % pitch) / texel;
    if (w <= fits) {
        out[0] = .{ .offset = base, .width = skew_x + w, .height = skew_rows + h, .pitch = pitch, .left = skew_x, .top = skew_rows, .right = skew_x + w, .bottom = skew_rows + h, .x = 0 };
        return out[0..1];
    }
    out[0] = .{ .offset = base, .width = skew_x + fits, .height = skew_rows + h, .pitch = pitch, .left = skew_x, .top = skew_rows, .right = skew_x + fits, .bottom = skew_rows + h, .x = 0 };
    out[1] = .{ .offset = base, .width = w - fits, .height = skew_rows + 1 + h, .pitch = pitch, .left = 0, .top = skew_rows + 1, .right = w - fits, .bottom = skew_rows + 1 + h, .x = fits };
    return out[0..2];
}

/// The row pitch of a buffer's data of rows of `row_texels` texels of `texel` bytes (0: rows of `w` texels, one row only), as a
/// footprint takes it: a lone row rounded up to 256.
pub fn pitchOf(row_texels: u32, w: u32, texel: u32) u32 {
    if (row_texels != 0) return row_texels * texel;
    return std.mem.alignForward(u32, w * texel, pitch_alignment);
}

// ---------------------------------------------------------------- tests

const t = std.testing;

/// The byte of the buffer texel (`x`, `y`) of a piece's box is at; the data's own place of that texel must be the same.
fn byteOf(p: Piece, texel: u32, x: u32, y: u32) u64 {
    return p.offset + @as(u64, y) * p.pitch + @as(u64, x) * texel;
}

/// Checks that the pieces of an image cover each texel once, where the data has it, inside footprints of the alignment D3D12 asks.
fn expectCovers(offset: u64, pitch: u32, texel: u32, w: u32, h: u32) !void {
    var out: [2]Piece = undefined;
    const ps = pieces(offset, pitch, texel, w, h, &out);
    var covered: u32 = 0;
    for (ps) |p| {
        try t.expectEqual(@as(u64, 0), p.offset % placement);
        try t.expectEqual(@as(u32, 0), p.pitch % pitch_alignment);
        try t.expect(p.width * texel <= p.pitch);
        try t.expect(p.right <= p.width and p.bottom <= p.height);
        try t.expectEqual(h, p.bottom - p.top);
        // The footprint ends where the data does, or before: it reads nothing past the copy.
        try t.expect(byteOf(p, texel, p.width - 1, p.height - 1) + texel <= offset + @as(u64, h - 1) * pitch + @as(u64, w) * texel);
        var y: u32 = 0;
        while (y < h) : (y += 1) {
            var x = p.left;
            while (x < p.right) : (x += 1) {
                const tex_x = p.x + (x - p.left);
                try t.expectEqual(offset + @as(u64, y) * pitch + @as(u64, tex_x) * texel, byteOf(p, texel, x, p.top + y));
            }
        }
        covered += p.right - p.left;
    }
    try t.expectEqual(w, covered);
}

test "an aligned image is one footprint of the copy's size" {
    var out: [2]Piece = undefined;
    const ps = pieces(1024, 256, 4, 64, 3, &out);
    try t.expectEqual(@as(usize, 1), ps.len);
    try t.expectEqual(Piece{ .offset = 1024, .width = 64, .height = 3, .pitch = 256, .left = 0, .top = 0, .right = 64, .bottom = 3, .x = 0 }, ps[0]);
}

test "an unaligned image is re-based on the 512 bytes below it, and a straddling row splits it in two" {
    // Within a row, whole rows in, and a row that straddles; texels of every size.
    for ([_]u32{ 1, 2, 4, 8, 16 }) |texel| {
        try expectCovers(texel * 3, 256, texel, 4, 2);
        try expectCovers(256 + texel, 256, texel, 2, 5);
        try expectCovers(512 + 256, 256, texel, 256 / texel, 2);
        try expectCovers(500 - 500 % texel, 256, texel, 256 / texel, 3);
        try expectCovers(4 * texel, 512, texel, 512 / texel, 1);
        try expectCovers(600 - 600 % texel, 768, texel, 700 / texel, 2);
    }
    var out: [2]Piece = undefined;
    // 500 bytes in, rows of 256: one row and 244 bytes in, so 3 of 64 texels fit and 61 go on in the next row.
    const ps = pieces(500, 256, 4, 64, 2, &out);
    try t.expectEqual(@as(usize, 2), ps.len);
    try t.expectEqual(@as(u32, 61), ps[0].left);
    try t.expectEqual(@as(u32, 3), ps[0].right - ps[0].left);
    try t.expectEqual(@as(u32, 3), ps[1].x);
    try t.expectEqual(@as(u32, 2), ps[1].top);
}

test "a lone row's pitch is its bytes rounded up to 256, and given rows keep theirs" {
    try t.expectEqual(@as(u32, 256), pitchOf(0, 5, 4));
    try t.expectEqual(@as(u32, 512), pitchOf(0, 65, 4));
    try t.expectEqual(@as(u32, 512), pitchOf(128, 5, 4));
}
