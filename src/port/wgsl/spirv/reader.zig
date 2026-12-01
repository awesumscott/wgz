//! A word reader for SPIR-V binaries: an instruction iterator over the words of a module. The emitter's unit tests use it to
//! assert facts about the output; it knows the opcodes of `spec.Op` only and rejects any other.
const std = @import("std");
const builtin = @import("builtin");
const spec = @import("spec.zig");
const builder = @import("builder.zig");

/// One instruction: its opcode and every word after the first.
pub const Inst = struct {
    op: spec.Op,
    operands: []const u32,

    /// The literal string starting at operand `at`, and the index of the operand after it.
    pub fn string(i: Inst, at: usize) struct { text: []const u8, next: usize } {
        const bytes = std.mem.sliceAsBytes(i.operands[at..]);
        const len = std.mem.indexOfScalar(u8, bytes, 0).?;
        return .{ .text = bytes[0..len], .next = at + builder.stringWordCount(bytes[0..len]) };
    }
};

/// What can be wrong with a binary.
pub const Error = error{ BadHeader, Truncated, UnknownOpcode };

/// An iterator over the instructions after the header.
pub const Reader = struct {
    words: []const u32,
    pos: usize = 5,

    /// Checks the header (magic and version 1.3) of `words`.
    pub fn init(words: []const u32) Error!Reader {
        comptime std.debug.assert(builtin.cpu.arch.endian() == .little); // `Inst.string` reads words as bytes
        if (words.len < 5 or words[0] != builder.magic or words[1] != builder.version) return error.BadHeader;
        return .{ .words = words };
    }

    /// The id bound of the header: every id of the module is below it.
    pub fn bound(r: Reader) u32 {
        return r.words[3];
    }

    /// The next instruction, null at the end.
    pub fn next(r: *Reader) Error!?Inst {
        if (r.pos >= r.words.len) return null;
        const first = r.words[r.pos];
        const words: usize = first >> 16;
        if (words == 0 or r.pos + words > r.words.len) return error.Truncated;
        const op = std.enums.fromInt(spec.Op, first & 0xffff) orelse return error.UnknownOpcode;
        defer r.pos += words;
        return .{ .op = op, .operands = r.words[r.pos + 1 .. r.pos + words] };
    }
};

/// Every instruction of the module, allocated from `gpa`.
pub fn decode(gpa: std.mem.Allocator, words: []const u32) (Error || std.mem.Allocator.Error)![]const Inst {
    var r: Reader = try .init(words);
    var list: std.ArrayList(Inst) = .empty;
    while (try r.next()) |i| try list.append(gpa, i);
    return list.items;
}

/// How many instructions of `insts` are `op`.
pub fn count(insts: []const Inst, op: spec.Op) usize {
    var n: usize = 0;
    for (insts) |i| {
        if (i.op == op) n += 1;
    }
    return n;
}

/// The first instruction of `insts` that is `op` and whose operand `at` is `operand`; null when none.
pub fn findWith(insts: []const Inst, op: spec.Op, at: usize, operand: u32) ?Inst {
    for (insts) |i| {
        if (i.op == op and i.operands.len > at and i.operands[at] == operand) return i;
    }
    return null;
}

/// The id an `OpName` gives `text`; null when none does.
pub fn idNamed(insts: []const Inst, text: []const u8) ?u32 {
    for (insts) |i| {
        if (i.op == .Name and std.mem.eql(u8, i.string(1).text, text)) return i.operands[0];
    }
    return null;
}

/// The name an `OpName` gives `id`; null when none does.
pub fn nameOf(insts: []const Inst, id: u32) ?[]const u8 {
    const i = findWith(insts, .Name, 0, id) orelse return null;
    return i.string(1).text;
}

test "the reader decodes what the builder wrote" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b = builder.Builder.init(arena.allocator());
    try b.capability(.Shader);
    const id = b.newId();
    try b.name(id, "hello");
    try b.put(&b.globals, .TypeVoid, &.{id});
    const insts = try decode(arena.allocator(), try b.finish());
    try std.testing.expectEqual(@as(usize, 3), insts.len);
    try std.testing.expectEqual(spec.Op.Capability, insts[0].op);
    try std.testing.expectEqualSlices(u32, &.{@backingInt(spec.Capability.Shader)}, insts[0].operands);
    try std.testing.expectEqual(@as(usize, 1), count(insts, .TypeVoid));
    try std.testing.expectEqualStrings("hello", insts[1].string(1).text);
    try std.testing.expectEqual(@as(usize, 3), insts[1].string(1).next);
    try std.testing.expectEqual(@as(?u32, id), idNamed(insts, "hello"));
    try std.testing.expectEqual(@as(?u32, null), idNamed(insts, "nope"));
    try std.testing.expectEqualStrings("hello", nameOf(insts, id).?);
    try std.testing.expect(nameOf(insts, id + 1) == null);
    try std.testing.expect(findWith(insts, .TypeVoid, 0, id) != null);
    try std.testing.expect(findWith(insts, .TypeVoid, 0, id + 1) == null);
    var r: Reader = try .init(try b.finish());
    try std.testing.expectEqual(@as(u32, 2), r.bound());
    while (try r.next()) |_| {}
}

test "malformed binaries are refused" {
    try std.testing.expectError(error.BadHeader, Reader.init(&.{ 1, 2, 3 }));
    try std.testing.expectError(error.BadHeader, Reader.init(&.{ 0, builder.version, 0, 1, 0 }));
    var r: Reader = try .init(&.{ builder.magic, builder.version, 0, 1, 0, 3 << 16 | 71 });
    try std.testing.expectError(error.Truncated, r.next());
    r = try .init(&.{ builder.magic, builder.version, 0, 1, 0, 0 });
    try std.testing.expectError(error.Truncated, r.next());
    r = try .init(&.{ builder.magic, builder.version, 0, 1, 0, 1 << 16 | 0xfff0 });
    try std.testing.expectError(error.UnknownOpcode, r.next());
}
