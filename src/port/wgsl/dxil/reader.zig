//! A reader of LLVM bitstreams (`bitcode.zig`): the tree of blocks, abbreviation definitions and records a stream holds, with the
//! abbreviation each record was written with, so `bitcode.write` of the tree gives back the same bytes. `BLOCKINFO` blocks stay in
//! the tree, and their abbreviations apply to the blocks read after them. The emitter's tests read their output with it.
const std = @import("std");
const bitcode = @import("bitcode.zig");

const Allocator = std.mem.Allocator;
const AbbrevOp = bitcode.AbbrevOp;
const Abbrev = bitcode.Abbrev;
const Item = bitcode.Item;

/// What can be wrong with a stream.
pub const Error = error{
    /// It does not start with `bitcode.magic`.
    BadMagic,
    /// It ends inside a field, a block or a blob.
    Truncated,
    /// Something no writer produces: an unknown abbreviation id or encoding, an abbreviation of the wrong shape, a block whose
    /// length does not match its contents, an `END_BLOCK` at the top level, an abbreviation in `BLOCKINFO` before any `SETBID`.
    Malformed,
} || Allocator.Error;

const Reader = struct {
    arena: Allocator,
    bytes: []const u8,
    /// The position in bits.
    pos: usize = 0,
    blockinfo: std.AutoHashMapUnmanaged(u32, std.ArrayList(Abbrev)) = .empty,

    fn read(r: *Reader, bits: u7) Error!u64 {
        if (r.pos + bits > r.bytes.len * 8) return error.Truncated;
        var v: u64 = 0;
        var i: u7 = 0;
        while (i < bits) : (i += 1) {
            const at = r.pos + i;
            const bit: u64 = (r.bytes[at / 8] >> @intCast(at % 8)) & 1;
            v |= bit << @intCast(i);
        }
        r.pos += bits;
        return v;
    }

    fn readVbr(r: *Reader, bits: u7) Error!u64 {
        const high = @as(u64, 1) << @intCast(bits - 1);
        var v: u64 = 0;
        var shift: u32 = 0;
        while (true) : (shift += bits - 1) {
            const chunk = try r.read(bits);
            if (shift >= 64) return error.Malformed;
            v |= (chunk & (high - 1)) << @intCast(shift);
            if (chunk & high == 0) return v;
        }
    }

    fn alignWord(r: *Reader) Error!void {
        const pad = (32 - r.pos % 32) % 32;
        _ = try r.read(@intCast(pad));
    }

    fn readAbbrev(r: *Reader) Error!Abbrev {
        const n = try r.readVbr(5);
        if (n == 0) return error.Malformed;
        const ops = try r.arena.alloc(AbbrevOp, n);
        for (ops) |*op| {
            if (try r.read(1) == 1) {
                op.* = .{ .literal = try r.readVbr(8) };
                continue;
            }
            op.* = switch (try r.read(3)) {
                1 => .{ .fixed = try r.width(64) },
                2 => .{ .vbr = try r.width(32) },
                3 => .array,
                4 => .char6,
                5 => .blob,
                else => return error.Malformed,
            };
        }
        for (ops, 0..) |op, i| {
            const scalar = switch (op) {
                .array => i + 2 == ops.len and i > 0 and ops[i + 1] != .array and ops[i + 1] != .blob,
                .blob => i + 1 == ops.len and i > 0,
                .vbr => |bits| bits != 1,
                else => true,
            };
            if (!scalar) return error.Malformed;
        }
        return .{ .ops = ops };
    }

    fn width(r: *Reader, max: u7) Error!u7 {
        const bits = try r.readVbr(5);
        if (bits > max) return error.Malformed;
        return @intCast(bits);
    }

    fn readScalar(r: *Reader, op: AbbrevOp) Error!u64 {
        return switch (op) {
            .literal => |v| v,
            .fixed => |bits| r.read(bits),
            .vbr => |bits| if (bits == 0) 0 else r.readVbr(bits),
            // `char6`; `readAbbrev` lets no array or blob get here.
            else => bitcode.fromChar6(@intCast(try r.read(6))),
        };
    }

    fn readAbbreviated(r: *Reader, id: u32, abbrev: Abbrev) Error!bitcode.Record {
        var values: std.ArrayList(u64) = .empty;
        var blob: ?[]const u8 = null;
        for (abbrev.ops, 0..) |op, i| switch (op) {
            .array => {
                const n = try r.readVbr(6);
                for (0..n) |_| try values.append(r.arena, try r.readScalar(abbrev.ops[i + 1]));
                break;
            },
            .blob => {
                const n = try r.readVbr(6);
                try r.alignWord();
                if (r.pos + n * 8 > r.bytes.len * 8) return error.Truncated;
                blob = r.bytes[r.pos / 8 ..][0..n];
                r.pos += n * 8;
                try r.alignWord();
                break;
            },
            else => try values.append(r.arena, try r.readScalar(op)),
        };
        return .{ .abbrev = id, .code = @intCast(values.items[0]), .ops = values.items[1..], .blob = blob };
    }

    /// The items up to the `END_BLOCK` of block `id` (null: the top level, up to the end of the stream).
    fn readItems(r: *Reader, id: ?u32, abbrev_width: u32, inherited: []const Abbrev) Error![]const Item {
        var items: std.ArrayList(Item) = .empty;
        var abbrevs: std.ArrayList(Abbrev) = .empty;
        try abbrevs.appendSlice(r.arena, inherited);
        var info_bid: ?u32 = null;
        while (id != null or r.pos < r.bytes.len * 8) {
            const abbrev_id: u32 = @intCast(try r.read(@intCast(abbrev_width)));
            switch (abbrev_id) {
                bitcode.end_block => {
                    if (id == null) return error.Malformed;
                    try r.alignWord();
                    return items.items;
                },
                bitcode.enter_subblock => try items.append(r.arena, .{ .block = try r.readBlock() }),
                bitcode.define_abbrev => {
                    const a = try r.readAbbrev();
                    try items.append(r.arena, .{ .abbrev = a });
                    const list = if (id == bitcode.blockinfo_id) blk: {
                        const entry = try r.blockinfo.getOrPutValue(r.arena, info_bid orelse return error.Malformed, .empty);
                        break :blk entry.value_ptr;
                    } else &abbrevs;
                    try list.append(r.arena, a);
                },
                else => {
                    const rec: bitcode.Record = if (abbrev_id == bitcode.unabbreviated) blk: {
                        const code: u32 = @intCast(try r.readVbr(6));
                        const ops = try r.arena.alloc(u64, try r.readVbr(6));
                        for (ops) |*v| v.* = try r.readVbr(6);
                        break :blk .{ .code = code, .ops = ops };
                    } else blk: {
                        if (abbrev_id - bitcode.first_abbrev >= abbrevs.items.len) return error.Malformed;
                        break :blk try r.readAbbreviated(abbrev_id, abbrevs.items[abbrev_id - bitcode.first_abbrev]);
                    };
                    if (id == bitcode.blockinfo_id and rec.code == bitcode.setbid) {
                        if (rec.ops.len == 0) return error.Malformed;
                        info_bid = @intCast(rec.ops[0]);
                    }
                    try items.append(r.arena, .{ .record = rec });
                },
            }
        }
        return items.items;
    }

    fn readBlock(r: *Reader) Error!bitcode.Block {
        const id: u32 = @intCast(try r.readVbr(8));
        const abbrev_width: u32 = @intCast(try r.readVbr(4));
        if (abbrev_width < 2 or abbrev_width > 32) return error.Malformed;
        try r.alignWord();
        const words = try r.read(32);
        const end = r.pos + words * 32;
        if (end > r.bytes.len * 8) return error.Truncated;
        const inherited = if (r.blockinfo.get(id)) |l| l.items else &.{};
        const items = try r.readItems(id, abbrev_width, inherited);
        if (r.pos != end) return error.Malformed;
        return .{ .id = id, .abbrev_width = abbrev_width, .items = items };
    }
};

/// The top-level items of the stream `bytes` (in DXIL, the module block), allocated in `arena`. Blobs point into `bytes`.
pub fn read(arena: Allocator, bytes: []const u8) Error![]const Item {
    if (bytes.len < 4 or !std.mem.eql(u8, bytes[0..4], &bitcode.magic)) return error.BadMagic;
    var r: Reader = .{ .arena = arena, .bytes = bytes, .pos = 32 };
    return r.readItems(null, bitcode.top_width, &.{});
}

/// The first record of `block` with `code`; null when none.
pub fn findRecord(block: bitcode.Block, code: u32) ?bitcode.Record {
    for (block.items) |i| switch (i) {
        .record => |rec| if (rec.code == code) return rec,
        else => {},
    };
    return null;
}

/// The first block directly in `block` with block id `id`; null when none.
pub fn findBlock(block: bitcode.Block, id: u32) ?bitcode.Block {
    for (block.items) |i| switch (i) {
        .block => |b| if (b.id == id) return b,
        else => {},
    };
    return null;
}

const testing = std.testing;

/// Every kind of item: `BLOCKINFO` abbreviations, local ones of every encoding, nested blocks, records with and without
/// abbreviations, a blob and an empty array.
const sample = [_]Item{.{ .block = .{ .id = 8, .abbrev_width = 3, .items = &.{
    .{ .record = .{ .code = 1, .ops = &.{1} } },
    .{ .block = .{ .id = bitcode.blockinfo_id, .abbrev_width = 2, .items = &.{
        .{ .record = .{ .code = bitcode.setbid, .ops = &.{14} } },
        .{ .abbrev = .{ .ops = &.{ .{ .fixed = 3 }, .{ .vbr = 8 }, .array, .char6 } } },
        .{ .abbrev = .{ .ops = &.{ .{ .literal = 2 }, .{ .vbr = 8 }, .array, .{ .fixed = 7 } } } },
    } } },
    .{ .abbrev = .{ .ops = &.{ .{ .literal = 3 }, .array, .{ .fixed = 8 } } } },
    .{ .abbrev = .{ .ops = &.{ .{ .literal = 5 }, .{ .fixed = 0 }, .{ .vbr = 0 }, .{ .fixed = 64 }, .blob } } },
    .{ .record = .{ .abbrev = 4, .code = 3, .ops = &.{ 'd', 'x', 'i', 'l', 0xff } } },
    .{ .record = .{ .abbrev = 4, .code = 3 } },
    .{ .record = .{ .abbrev = 5, .code = 5, .ops = &.{ 0, 0, 0xfedc_ba98_7654_3210 }, .blob = "three" } },
    .{ .block = .{ .id = 14, .abbrev_width = 4, .items = &.{
        .{ .record = .{ .abbrev = 4, .code = 1, .ops = &.{ 7, 'm', 'a', 'i', 'n', '_', '0' } } },
        .{ .record = .{ .abbrev = 5, .code = 2, .ops = &.{ 1000, 'e', 'n', 't', 'r', 'y', '!' } } },
        .{ .abbrev = .{ .ops = &.{ .{ .fixed = 4 }, .{ .vbr = 32 } } } },
        .{ .record = .{ .abbrev = 6, .code = 9, .ops = &.{0xffff_ffff_ffff} } },
        .{ .record = .{ .code = 4, .ops = &.{ 1 << 40, 0 } } },
    } } },
    .{ .block = .{ .id = 12, .abbrev_width = 5, .items = &.{} } },
} } }};

test "the reader gives back every item the writer wrote, and rewriting them gives the same bytes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const bytes = try bitcode.write(arena.allocator(), &sample);
    const items = try read(arena.allocator(), bytes);
    try testing.expectEqualDeep(@as([]const Item, &sample), items);
    try testing.expectEqualSlices(u8, bytes, try bitcode.write(arena.allocator(), items));
}

test "findRecord and findBlock look one level down" {
    const module = sample[0].block;
    try testing.expectEqual(@as(u64, 1), findRecord(module, 1).?.ops[0]);
    try testing.expect(findRecord(module, 99) == null);
    try testing.expectEqual(@as(u32, 4), findBlock(module, 14).?.abbrev_width);
    try testing.expect(findBlock(module, 15) == null);
}

test "a stream without the magic is refused" {
    try testing.expectError(error.BadMagic, read(testing.allocator, "BC"));
    try testing.expectError(error.BadMagic, read(testing.allocator, "BC\xc0\xdf"));
}

test "a stream cut short is truncated" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const bytes = try bitcode.write(arena.allocator(), &sample);
    // Every cut inside the module block: the first in its header, then in its contents.
    var at: usize = 5;
    while (at < bytes.len) : (at += 1) try testing.expectError(error.Truncated, read(arena.allocator(), bytes[0..at]));
}

/// A stream of one block `id` holding `contents` (whole words after the block's header), with abbreviation width `width`.
fn oneBlock(gpa: Allocator, id: u32, width: u32, contents: []const u32) ![]u8 {
    var w: bitcode.Writer = .init(gpa);
    defer w.deinit();
    try w.emit(bitcode.enter_subblock, bitcode.top_width);
    try w.emitVbr(id, 8);
    try w.emitVbr(width, 4);
    try w.alignWord();
    try w.emit(contents.len, 32);
    for (contents) |c| try w.emit(c, 32);
    return w.finish();
}

test "malformed streams are refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { id: u32 = 8, width: u32 = 3, words: []const u32 }{
        // Abbreviation id 4 in a block without abbreviations.
        .{ .words = &.{4} },
        // Width 1 and 33.
        .{ .width = 1, .words = &.{0} },
        .{ .width = 33, .words = &.{0} },
        // DEFINE_ABBREV with no operands; with encoding 6; with fixed(65); with vbr(1).
        .{ .words = &.{2} },
        .{ .words = &.{2 | 1 << 3 | 6 << 9} },
        .{ .words = &.{2 | 1 << 3 | 1 << 9 | 17 << 12 | 4 << 17} },
        .{ .words = &.{2 | 1 << 3 | 2 << 9 | 1 << 12} },
        // An array first; an array last; a blob before another operand; an array of arrays.
        .{ .words = &.{2 | 2 << 3 | 3 << 9 | 4 << 13} },
        .{ .words = &.{2 | 2 << 3 | 1 << 8 | 3 << 18} },
        .{ .words = &.{2 | 2 << 3 | 5 << 9 | 4 << 13} },
        .{ .words = &.{2 | 3 << 3 | 1 << 8 | 3 << 18 | 3 << 22} },
        // A VBR longer than 64 bits: an unabbreviated record's code whose chunks all continue.
        .{ .words = &.{ 3 | 0xffff_fff8, 0xffff_ffff, 0xffff_ffff } },
        // An END_BLOCK before the block's length is used up.
        .{ .words = &.{ 0, 0 } },
        // In BLOCKINFO: an abbreviation before any SETBID; a SETBID without its operand.
        .{ .id = bitcode.blockinfo_id, .width = 2, .words = &.{2 | 1 << 2 | 1 << 8 | 3 << 11} },
        .{ .id = bitcode.blockinfo_id, .width = 2, .words = &.{3 | 1 << 2} },
    };
    for (cases) |c| try testing.expectError(error.Malformed, read(a, try oneBlock(a, c.id, c.width, c.words)));
    // END_BLOCK at the top level: a zero word after the magic.
    try testing.expectError(error.Malformed, read(a, &(bitcode.magic ++ [_]u8{ 0, 0, 0, 0 })));
}

test "a blob longer than the rest of the stream is truncated" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // DEFINE_ABBREV [literal 1, blob], then a record with it claiming 31 bytes, and the block ends there.
    const words = [_]u32{2 | 2 << 3 | 1 << 8 | 1 << 9 | 5 << 18 | 4 << 21 | 31 << 24};
    try testing.expectError(error.Truncated, read(a, try oneBlock(a, 8, 3, &words)));
}

test "the bitcode of every DXC-built container reads, and rewriting it gives DXC's bytes" {
    const container = @import("container.zig");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (container.dxc_fixtures) |f| {
        const c = try container.parse(a, f.bytes);
        // `STAT` holds the module again, with its metadata.
        for ([_]*const [4]u8{ "DXIL", "STAT" }) |code| {
            const program = try container.parseProgram(c.part(code).?);
            const items = try read(a, program.bitcode);
            try testing.expectEqual(@as(usize, 1), items.len);
            try testing.expectEqual(@as(u32, 8), items[0].block.id);
            try testing.expectEqualSlices(u8, program.bitcode, try bitcode.write(a, items));
        }
    }
}
