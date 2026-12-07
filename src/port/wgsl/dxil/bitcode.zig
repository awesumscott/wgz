//! The LLVM bitstream that DXIL's bitcode is written in (LLVM 3.7; docs/design/d3d12-backend.md, "Shaders"): a writer of blocks,
//! abbreviation definitions and records, and the tree of those items that `reader.zig` reads back and `Writer.writeItem` writes.
//!
//! The encoding is LLVM's `docs/BitCodeFormat.rst`: fields are packed least significant bit first into little-endian 32-bit words;
//! every block starts with its abbreviation id width and a word holding its length in words, and blocks and blobs end word-aligned.
//! The writer encodes exactly as LLVM 3.7's `BitstreamWriter` does (minimal VBR chunks, zero padding), so rewriting the tree a
//! reader made of DXC's bitcode gives back DXC's bytes.
const std = @import("std");

const Allocator = std.mem.Allocator;

/// The four bytes every bitcode stream starts with: 'B', 'C', then 0x0, 0xC, 0xE, 0xD as 4-bit fields.
pub const magic = [4]u8{ 'B', 'C', 0xC0, 0xDE };

/// The abbreviation ids every block has; a block's own abbreviations start at `first_abbrev`.
pub const end_block = 0;
/// See `end_block`.
pub const enter_subblock = 1;
/// See `end_block`.
pub const define_abbrev = 2;
/// The id of a record written without an abbreviation: code and operands as 6-bit VBRs.
pub const unabbreviated = 3;
/// The id of a block's first abbreviation: those from `BLOCKINFO` for its block id, then its own, in definition order.
pub const first_abbrev = 4;

/// The block id of `BLOCKINFO`, whose abbreviations apply to every later block of the id its last `SETBID` record names.
pub const blockinfo_id = 0;
/// `BLOCKINFO`'s record that selects the block id the following abbreviations apply to.
pub const setbid = 1;

/// The abbreviation id width of the top level, outside every block.
pub const top_width = 2;

/// One operand of an abbreviation. `array` takes the operand after it as its element encoding and must be second to last;
/// `blob` must be last. A `fixed` or `vbr` width of 0 encodes the value 0 in no bits.
pub const AbbrevOp = union(Encoding) {
    /// The value is the given constant and takes no bits.
    literal: u64,
    /// The value in this many bits (0 to 64).
    fixed: u7,
    /// The value in chunks of this many bits (0, or 2 to 32), the top bit of each chunk saying another follows.
    vbr: u7,
    /// A 6-bit VBR count, then that many elements in the next operand's encoding.
    array,
    /// One of `[a-zA-Z0-9._]` in 6 bits.
    char6,
    /// A 6-bit VBR byte count, padding to a word, the bytes, and padding to a word.
    blob,

    /// The kinds of operand, numbered as the stream's 3-bit encoding ids (a literal has none and is flagged by a bit instead).
    pub const Encoding = enum(u3) { literal = 0, fixed = 1, vbr = 2, array = 3, char6 = 4, blob = 5 };
};

/// An abbreviation: how one record's code and operands are encoded.
pub const Abbrev = struct {
    ops: []const AbbrevOp,
};

/// A record: a code and operands, written with abbreviation `abbrev` (`unabbreviated`, or the id of one of the block's
/// abbreviations, whose first operand encodes `code`). `blob` is the bytes of a `blob` operand.
pub const Record = struct {
    abbrev: u32 = unabbreviated,
    code: u32,
    ops: []const u64 = &.{},
    blob: ?[]const u8 = null,
};

/// A block: its id, the width of its abbreviation ids, and what it holds in order.
pub const Block = struct {
    id: u32,
    abbrev_width: u32,
    items: []const Item,
};

/// What a block holds: a nested block, an abbreviation definition or a record.
pub const Item = union(enum) {
    block: Block,
    abbrev: Abbrev,
    record: Record,
};

/// The characters a `char6` operand holds, in the order of their codes.
const char6_alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._";

/// The 6-bit code of `c`, which must be one of `[a-zA-Z0-9._]`.
pub fn char6(c: u8) u6 {
    return @intCast(std.mem.indexOfScalar(u8, char6_alphabet, c).?);
}

/// The character whose 6-bit code is `v`.
pub fn fromChar6(v: u6) u8 {
    return char6_alphabet[v];
}

/// Whether every byte of `text` has a 6-bit code, so a `char6` array can hold it.
pub fn isChar6(text: []const u8) bool {
    for (text) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_' => {},
        else => return false,
    };
    return true;
}

/// Writes a bitcode stream: the magic, then blocks. Abbreviations defined in a `BLOCKINFO` block apply to the blocks of the id its
/// last `SETBID` named that are entered afterwards. Misuse (a record that does not fit its abbreviation, an unbalanced block, an
/// abbreviation id the block does not have) is a programming error and asserts.
pub const Writer = struct {
    gpa: Allocator,
    /// The abbreviation lists, which live as long as the writer.
    arena: std.heap.ArenaAllocator,
    out: std.ArrayList(u8) = .empty,
    /// Bits not yet in `out`, least significant first; `nbits` of them.
    acc: u64,
    nbits: u7,
    width: u32 = top_width,
    block_id: ?u32 = null,
    abbrevs: std.ArrayList(Abbrev) = .empty,
    /// In a `BLOCKINFO` block: the id its last `SETBID` named.
    info_bid: ?u32 = null,
    scopes: std.ArrayList(Scope) = .empty,
    blockinfo: std.AutoHashMapUnmanaged(u32, std.ArrayList(Abbrev)) = .empty,

    const Scope = struct {
        width: u32,
        block_id: ?u32,
        abbrevs: std.ArrayList(Abbrev),
        info_bid: ?u32,
        /// Where the block's length word is in `out`.
        length_at: usize,
    };

    /// A writer whose stream starts with `magic`.
    pub fn init(gpa: Allocator) Writer {
        return .{ .gpa = gpa, .arena = .init(gpa), .acc = std.mem.readInt(u32, &magic, .little), .nbits = 32 };
    }

    /// Frees everything, the output included unless `finish` took it.
    pub fn deinit(w: *Writer) void {
        w.out.deinit(w.gpa);
        w.arena.deinit();
    }

    /// Ends the stream, which must be outside every block, and returns its bytes (a whole number of words), owned by the caller.
    pub fn finish(w: *Writer) Allocator.Error![]u8 {
        std.debug.assert(w.scopes.items.len == 0);
        try w.alignWord();
        return w.out.toOwnedSlice(w.gpa);
    }

    fn flush(w: *Writer) Allocator.Error!void {
        while (w.nbits >= 32) {
            var word: [4]u8 = undefined;
            std.mem.writeInt(u32, &word, @truncate(w.acc), .little);
            try w.out.appendSlice(w.gpa, &word);
            w.acc >>= 32;
            w.nbits -= 32;
        }
    }

    /// Writes the low `bits` bits of `value`, which must have no higher bit set.
    pub fn emit(w: *Writer, value: u64, bits: u7) Allocator.Error!void {
        if (bits > 32) {
            try w.emit(value & 0xffff_ffff, 32);
            return w.emit(value >> 32, bits - 32);
        }
        if (bits == 0) return;
        std.debug.assert(value >> @intCast(bits) == 0);
        w.acc |= value << @intCast(w.nbits);
        w.nbits += bits;
        try w.flush();
    }

    /// Writes `value` as a VBR of `bits`-bit chunks (2 to 32), as few as hold it.
    pub fn emitVbr(w: *Writer, value: u64, bits: u7) Allocator.Error!void {
        std.debug.assert(bits >= 2 and bits <= 32);
        const shift: u6 = @intCast(bits - 1);
        const high = @as(u64, 1) << shift;
        var v = value;
        while (v >= high) : (v >>= shift) try w.emit((v & (high - 1)) | high, bits);
        try w.emit(v, bits);
    }

    /// Pads with zero bits to the next word boundary.
    pub fn alignWord(w: *Writer) Allocator.Error!void {
        if (w.nbits % 32 != 0) try w.emit(0, 32 - w.nbits % 32);
        try w.flush();
    }

    /// Opens block `id` whose abbreviation ids take `abbrev_width` bits (2 to 32).
    pub fn enterBlock(w: *Writer, id: u32, abbrev_width: u32) Allocator.Error!void {
        std.debug.assert(abbrev_width >= 2 and abbrev_width <= 32);
        try w.emit(enter_subblock, @intCast(w.width));
        try w.emitVbr(id, 8);
        try w.emitVbr(abbrev_width, 4);
        try w.alignWord();
        try w.scopes.append(w.arena.allocator(), .{ .width = w.width, .block_id = w.block_id, .abbrevs = w.abbrevs, .info_bid = w.info_bid, .length_at = w.out.items.len });
        try w.out.appendNTimes(w.gpa, 0, 4);
        w.width = abbrev_width;
        w.block_id = id;
        w.info_bid = null;
        w.abbrevs = .empty;
        if (w.blockinfo.get(id)) |inherited| try w.abbrevs.appendSlice(w.arena.allocator(), inherited.items);
    }

    /// Closes the innermost block and fills in its length.
    pub fn endBlock(w: *Writer) Allocator.Error!void {
        try w.emit(end_block, @intCast(w.width));
        try w.alignWord();
        const s = w.scopes.pop().?;
        const words: u32 = @intCast((w.out.items.len - s.length_at - 4) / 4);
        std.mem.writeInt(u32, w.out.items[s.length_at..][0..4], words, .little);
        w.width = s.width;
        w.block_id = s.block_id;
        w.abbrevs = s.abbrevs;
        w.info_bid = s.info_bid;
    }

    /// Defines an abbreviation (copied) and returns its id: in the current block, or, in `BLOCKINFO`, in every later block of the
    /// id the last `SETBID` named.
    pub fn defineAbbrev(w: *Writer, abbrev: Abbrev) Allocator.Error!u32 {
        std.debug.assert(abbrev.ops.len > 0);
        try w.emit(define_abbrev, @intCast(w.width));
        try w.emitVbr(abbrev.ops.len, 5);
        for (abbrev.ops) |op| switch (op) {
            .literal => |v| {
                try w.emit(1, 1);
                try w.emitVbr(v, 8);
            },
            .fixed, .vbr => |bits| {
                try w.emit(0, 1);
                try w.emit(@backingInt(op), 3);
                try w.emitVbr(bits, 5);
            },
            .array, .char6, .blob => {
                try w.emit(0, 1);
                try w.emit(@backingInt(op), 3);
            },
        };
        const a = w.arena.allocator();
        const copy: Abbrev = .{ .ops = try a.dupe(AbbrevOp, abbrev.ops) };
        const list = if (w.block_id == blockinfo_id) blk: {
            const entry = try w.blockinfo.getOrPutValue(a, w.info_bid.?, .empty);
            break :blk entry.value_ptr;
        } else &w.abbrevs;
        try list.append(a, copy);
        return @intCast(first_abbrev + list.items.len - 1);
    }

    fn emitScalar(w: *Writer, op: AbbrevOp, value: u64) Allocator.Error!void {
        switch (op) {
            .literal => |v| std.debug.assert(v == value),
            .fixed => |bits| try w.emit(value, bits),
            .vbr => |bits| if (bits != 0) try w.emitVbr(value, bits) else std.debug.assert(value == 0),
            // `char6`; an array or blob never gets here.
            else => try w.emit(char6(@intCast(value)), 6),
        }
    }

    /// Writes a record with the abbreviation it names.
    pub fn writeRecord(w: *Writer, r: Record) Allocator.Error!void {
        try w.emit(r.abbrev, @intCast(w.width));
        if (r.abbrev == unabbreviated) {
            std.debug.assert(r.blob == null);
            try w.emitVbr(r.code, 6);
            try w.emitVbr(r.ops.len, 6);
            for (r.ops) |v| try w.emitVbr(v, 6);
        } else {
            const ops = w.abbrevs.items[r.abbrev - first_abbrev].ops;
            // Value 0 is the code, value k the operand k - 1.
            var next: usize = 0;
            for (ops, 0..) |op, i| switch (op) {
                .array => {
                    try w.emitVbr(r.ops.len + 1 - next, 6);
                    while (next <= r.ops.len) : (next += 1) try w.emitScalar(ops[i + 1], r.ops[next - 1]);
                    break;
                },
                .blob => {
                    const bytes = r.blob.?;
                    try w.emitVbr(bytes.len, 6);
                    try w.alignWord();
                    try w.out.appendSlice(w.gpa, bytes);
                    try w.out.appendNTimes(w.gpa, 0, (4 - bytes.len % 4) % 4);
                    break;
                },
                else => {
                    try w.emitScalar(op, if (next == 0) r.code else r.ops[next - 1]);
                    next += 1;
                },
            };
            std.debug.assert(next == r.ops.len + 1);
        }
        if (w.block_id == blockinfo_id and r.code == setbid) w.info_bid = @intCast(r.ops[0]);
    }

    /// Writes an item, a block with everything in it.
    pub fn writeItem(w: *Writer, item: Item) Allocator.Error!void {
        switch (item) {
            .block => |b| {
                try w.enterBlock(b.id, b.abbrev_width);
                for (b.items) |i| try w.writeItem(i);
                try w.endBlock();
            },
            .abbrev => |a| _ = try w.defineAbbrev(a),
            .record => |r| try w.writeRecord(r),
        }
    }
};

/// A whole stream: the magic and `items`, the top level's blocks. The bytes are owned by the caller.
pub fn write(gpa: Allocator, items: []const Item) Allocator.Error![]u8 {
    var w: Writer = .init(gpa);
    defer w.deinit();
    for (items) |i| try w.writeItem(i);
    return w.finish();
}

const testing = std.testing;

test "an empty stream is the magic alone" {
    const bytes = try write(testing.allocator, &.{});
    defer testing.allocator.free(bytes);
    try testing.expectEqualSlices(u8, &magic, bytes);
}

test "fields pack least significant bit first into little-endian words" {
    var w: Writer = .init(testing.allocator);
    defer w.deinit();
    try w.emit(0b101, 3);
    try w.emit(0x1f, 5);
    try w.emit(0xabcd, 16);
    try w.emit(0x1_2345_6789, 33);
    const bytes = try w.finish();
    defer testing.allocator.free(bytes);
    // 0b101 | 0x1f << 3 = 0xfd, then 0xabcd, then the 33 bits from bit 24 on, the last alone in the second word.
    try testing.expectEqualSlices(u8, &(magic ++ [_]u8{ 0xfd, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23, 0x01 }), bytes);
}

test "VBR chunks hold the value 6 bits less one at a time, as few as needed" {
    var w: Writer = .init(testing.allocator);
    defer w.deinit();
    try w.emitVbr(31, 6); // fits one chunk: 011111
    try w.emitVbr(32, 6); // 100000 000001
    try w.emitVbr(0, 4);
    const bytes = try w.finish();
    defer testing.allocator.free(bytes);
    // bits: 011111 | 100000 << 6 | 000001 << 12 | 0000 << 18
    try testing.expectEqualSlices(u8, &(magic ++ [_]u8{ 0x1f, 0x18, 0, 0 }), bytes);
}

test "a block records its length in words and ends word-aligned" {
    var w: Writer = .init(testing.allocator);
    defer w.deinit();
    try w.enterBlock(8, 3);
    try w.writeRecord(.{ .code = 1, .ops = &.{1} });
    try w.endBlock();
    const bytes = try w.finish();
    defer testing.allocator.free(bytes);
    // enter: id 1 in 2 bits, block 8 as vbr8, width 3 as vbr4, aligned; the length, one word; record: 3 in 3 bits, code 1, one op 1 (vbr6
    // each); end: 0 in 3 bits, aligned, in the same word.
    try testing.expectEqualSlices(u8, &(magic ++ [_]u8{ 0x21, 0x0c, 0, 0, 1, 0, 0, 0, 0x0b, 0x82, 0, 0 }), bytes);
}

test "character codes cover [a-zA-Z0-9._] both ways" {
    for ("azAZ09._", [_]u6{ 0, 25, 26, 51, 52, 61, 62, 63 }) |c, v| {
        try testing.expectEqual(v, char6(c));
        try testing.expectEqual(c, fromChar6(v));
    }
    try testing.expect(isChar6("dx.op_main9"));
    try testing.expect(!isChar6("dx-op"));
}
