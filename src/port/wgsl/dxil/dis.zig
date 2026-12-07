//! A dump of a bitstream's tree (`reader.zig`), in the spirit of `llvm-bcanalyzer -dump`, for goldens and for reading test
//! failures: one line per block, abbreviation and record, indented by depth, with LLVM 3.7's names for the blocks and record
//! codes DXIL uses (`include/llvm/Bitcode/LLVMBitCodes.h` at DXC's fork). Records whose operands are text print it quoted, and
//! a record written with an abbreviation shows its id. It names what it knows and prints numbers for the rest, so it never fails
//! on a well-formed stream.
const std = @import("std");
const bitcode = @import("bitcode.zig");
const reader = @import("reader.zig");

const Allocator = std.mem.Allocator;

/// LLVM 3.7's block names.
const block_names = [_]struct { id: u32, name: []const u8 }{
    .{ .id = 0, .name = "BLOCKINFO" },
    .{ .id = 8, .name = "MODULE_BLOCK" },
    .{ .id = 9, .name = "PARAMATTR_BLOCK" },
    .{ .id = 10, .name = "PARAMATTR_GROUP_BLOCK" },
    .{ .id = 11, .name = "CONSTANTS_BLOCK" },
    .{ .id = 12, .name = "FUNCTION_BLOCK" },
    .{ .id = 14, .name = "VALUE_SYMTAB" },
    .{ .id = 15, .name = "METADATA_BLOCK" },
    .{ .id = 16, .name = "METADATA_ATTACHMENT" },
    .{ .id = 17, .name = "TYPE_BLOCK" },
    .{ .id = 18, .name = "USELIST_BLOCK" },
};

/// LLVM 3.7's name of block `id`; null when unknown.
pub fn blockName(id: u32) ?[]const u8 {
    for (block_names) |b| if (b.id == id) return b.name;
    return null;
}

/// A record's block, code and name, and from which operand on its operands are text (null: none are).
const RecordInfo = struct { block: u32, code: u32, name: []const u8, text_from: ?usize = null };

/// LLVM 3.7's names of the records DXIL uses.
const records = [_]RecordInfo{
    .{ .block = 0, .code = 1, .name = "SETBID" },
    .{ .block = 0, .code = 2, .name = "BLOCKNAME", .text_from = 0 },
    .{ .block = 0, .code = 3, .name = "SETRECORDNAME", .text_from = 1 },
    .{ .block = 8, .code = 1, .name = "VERSION" },
    .{ .block = 8, .code = 2, .name = "TRIPLE", .text_from = 0 },
    .{ .block = 8, .code = 3, .name = "DATALAYOUT", .text_from = 0 },
    .{ .block = 8, .code = 4, .name = "ASM", .text_from = 0 },
    .{ .block = 8, .code = 5, .name = "SECTIONNAME", .text_from = 0 },
    .{ .block = 8, .code = 6, .name = "DEPLIB", .text_from = 0 },
    .{ .block = 8, .code = 7, .name = "GLOBALVAR" },
    .{ .block = 8, .code = 8, .name = "FUNCTION" },
    .{ .block = 8, .code = 11, .name = "GCNAME", .text_from = 0 },
    .{ .block = 8, .code = 12, .name = "COMDAT" },
    .{ .block = 8, .code = 14, .name = "ALIAS" },
    .{ .block = 9, .code = 2, .name = "ENTRY" },
    .{ .block = 10, .code = 3, .name = "GRP_ENTRY" },
    .{ .block = 11, .code = 1, .name = "SETTYPE" },
    .{ .block = 11, .code = 2, .name = "NULL" },
    .{ .block = 11, .code = 3, .name = "UNDEF" },
    .{ .block = 11, .code = 4, .name = "INTEGER" },
    .{ .block = 11, .code = 5, .name = "WIDE_INTEGER" },
    .{ .block = 11, .code = 6, .name = "FLOAT" },
    .{ .block = 11, .code = 7, .name = "AGGREGATE" },
    .{ .block = 11, .code = 8, .name = "STRING", .text_from = 0 },
    .{ .block = 11, .code = 9, .name = "CSTRING", .text_from = 0 },
    .{ .block = 11, .code = 10, .name = "CE_BINOP" },
    .{ .block = 11, .code = 11, .name = "CE_CAST" },
    .{ .block = 11, .code = 12, .name = "CE_GEP" },
    .{ .block = 11, .code = 17, .name = "CE_CMP" },
    .{ .block = 11, .code = 20, .name = "CE_INBOUNDS_GEP" },
    .{ .block = 11, .code = 22, .name = "DATA" },
    .{ .block = 12, .code = 1, .name = "DECLAREBLOCKS" },
    .{ .block = 12, .code = 2, .name = "BINOP" },
    .{ .block = 12, .code = 3, .name = "CAST" },
    .{ .block = 12, .code = 5, .name = "SELECT" },
    .{ .block = 12, .code = 6, .name = "EXTRACTELT" },
    .{ .block = 12, .code = 7, .name = "INSERTELT" },
    .{ .block = 12, .code = 8, .name = "SHUFFLEVEC" },
    .{ .block = 12, .code = 9, .name = "CMP" },
    .{ .block = 12, .code = 10, .name = "RET" },
    .{ .block = 12, .code = 11, .name = "BR" },
    .{ .block = 12, .code = 12, .name = "SWITCH" },
    .{ .block = 12, .code = 15, .name = "UNREACHABLE" },
    .{ .block = 12, .code = 16, .name = "PHI" },
    .{ .block = 12, .code = 19, .name = "ALLOCA" },
    .{ .block = 12, .code = 20, .name = "LOAD" },
    .{ .block = 12, .code = 26, .name = "EXTRACTVAL" },
    .{ .block = 12, .code = 27, .name = "INSERTVAL" },
    .{ .block = 12, .code = 28, .name = "CMP2" },
    .{ .block = 12, .code = 29, .name = "VSELECT" },
    .{ .block = 12, .code = 33, .name = "DEBUG_LOC_AGAIN" },
    .{ .block = 12, .code = 34, .name = "CALL" },
    .{ .block = 12, .code = 35, .name = "DEBUG_LOC" },
    .{ .block = 12, .code = 36, .name = "FENCE" },
    .{ .block = 12, .code = 38, .name = "ATOMICRMW" },
    .{ .block = 12, .code = 41, .name = "LOADATOMIC" },
    .{ .block = 12, .code = 43, .name = "GEP" },
    .{ .block = 12, .code = 44, .name = "STORE" },
    .{ .block = 12, .code = 45, .name = "STOREATOMIC" },
    .{ .block = 12, .code = 46, .name = "CMPXCHG" },
    .{ .block = 14, .code = 1, .name = "ENTRY", .text_from = 1 },
    .{ .block = 14, .code = 2, .name = "BBENTRY", .text_from = 1 },
    .{ .block = 15, .code = 1, .name = "STRING", .text_from = 0 },
    .{ .block = 15, .code = 2, .name = "VALUE" },
    .{ .block = 15, .code = 3, .name = "NODE" },
    .{ .block = 15, .code = 4, .name = "NAME", .text_from = 0 },
    .{ .block = 15, .code = 5, .name = "DISTINCT_NODE" },
    .{ .block = 15, .code = 6, .name = "KIND", .text_from = 1 },
    .{ .block = 15, .code = 7, .name = "LOCATION" },
    .{ .block = 15, .code = 10, .name = "NAMED_NODE" },
    .{ .block = 16, .code = 11, .name = "ATTACHMENT" },
    .{ .block = 17, .code = 1, .name = "NUMENTRY" },
    .{ .block = 17, .code = 2, .name = "VOID" },
    .{ .block = 17, .code = 3, .name = "FLOAT" },
    .{ .block = 17, .code = 4, .name = "DOUBLE" },
    .{ .block = 17, .code = 5, .name = "LABEL" },
    .{ .block = 17, .code = 6, .name = "OPAQUE" },
    .{ .block = 17, .code = 7, .name = "INTEGER" },
    .{ .block = 17, .code = 8, .name = "POINTER" },
    .{ .block = 17, .code = 10, .name = "HALF" },
    .{ .block = 17, .code = 11, .name = "ARRAY" },
    .{ .block = 17, .code = 12, .name = "VECTOR" },
    .{ .block = 17, .code = 16, .name = "METADATA" },
    .{ .block = 17, .code = 18, .name = "STRUCT_ANON" },
    .{ .block = 17, .code = 19, .name = "STRUCT_NAME", .text_from = 0 },
    .{ .block = 17, .code = 20, .name = "STRUCT_NAMED" },
    .{ .block = 17, .code = 21, .name = "FUNCTION" },
    .{ .block = 18, .code = 1, .name = "DEFAULT" },
    .{ .block = 18, .code = 2, .name = "BB" },
};

fn info(block: u32, code: u32) ?RecordInfo {
    for (records) |r| if (r.block == block and r.code == code) return r;
    return null;
}

/// Whether every operand is a printable ASCII byte other than `"` and `\`, so it prints quoted.
fn printable(ops: []const u64) bool {
    for (ops) |v| if (v < 0x20 or v > 0x7e or v == '"' or v == '\\') return false;
    return true;
}

fn indent(w: *std.Io.Writer, depth: usize) std.Io.Writer.Error!void {
    try w.splatByteAll(' ', depth * 2);
}

fn printItems(w: *std.Io.Writer, block: ?u32, items: []const bitcode.Item, depth: usize) std.Io.Writer.Error!void {
    for (items) |item| switch (item) {
        .block => |b| {
            try indent(w, depth);
            if (blockName(b.id)) |n| try w.writeAll(n) else try w.print("block {d}", .{b.id});
            try w.print(" width={d}\n", .{b.abbrev_width});
            try printItems(w, b.id, b.items, depth + 1);
        },
        .abbrev => |a| {
            try indent(w, depth);
            try w.writeAll("abbrev [");
            for (a.ops, 0..) |op, i| {
                if (i != 0) try w.writeAll(", ");
                switch (op) {
                    .literal => |v| try w.print("{d}", .{v}),
                    .fixed => |bits| try w.print("fixed {d}", .{bits}),
                    .vbr => |bits| try w.print("vbr {d}", .{bits}),
                    else => try w.writeAll(@tagName(op)),
                }
            }
            try w.writeAll("]\n");
        },
        .record => |r| {
            try indent(w, depth);
            const known = if (block) |b| info(b, r.code) else null;
            if (known) |k| try w.writeAll(k.name) else try w.print("code {d}", .{r.code});
            var numbers = r.ops;
            var text: []const u64 = &.{};
            if (known) |k| if (k.text_from) |from| if (from <= r.ops.len and printable(r.ops[from..])) {
                numbers = r.ops[0..from];
                text = r.ops[from..];
            };
            for (numbers) |v| try w.print(" {d}", .{v});
            if (text.len != 0) {
                try w.writeAll(" \"");
                for (text) |c| try w.writeByte(@intCast(c));
                try w.writeByte('"');
            }
            if (r.blob) |bytes| try w.print(" blob[{d}]", .{bytes.len});
            if (r.abbrev != bitcode.unabbreviated) try w.print(" <{d}>", .{r.abbrev});
            try w.writeByte('\n');
        },
    };
}

/// Prints the tree of `items`, a stream's top level.
pub fn print(w: *std.Io.Writer, items: []const bitcode.Item) std.Io.Writer.Error!void {
    try printItems(w, null, items, 0);
}

/// The dump of the stream `bytes`, allocated in `gpa`.
pub fn disassemble(gpa: Allocator, bytes: []const u8) reader.Error![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const items = try reader.read(arena.allocator(), bytes);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    print(&out.writer, items) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

const testing = std.testing;

test "every kind of item prints, text quoted and abbreviations shown" {
    const items = [_]bitcode.Item{.{ .block = .{ .id = 8, .abbrev_width = 3, .items = &.{
        .{ .record = .{ .code = 1, .ops = &.{1} } },
        .{ .abbrev = .{ .ops = &.{ .{ .literal = 2 }, .{ .fixed = 3 }, .{ .vbr = 6 }, .array, .char6 } } },
        .{ .record = .{ .abbrev = 4, .code = 2, .ops = &.{ 'd', 'x', 'i', 'l' } } },
        .{ .record = .{ .code = 3, .ops = &.{ 'a', '"' } } },
        .{ .record = .{ .code = 99, .ops = &.{ 7, 8 } } },
        .{ .block = .{ .id = 14, .abbrev_width = 4, .items = &.{
            .{ .record = .{ .code = 1, .ops = &.{ 0, 'm', 'a', 'i', 'n' } } },
            .{ .abbrev = .{ .ops = &.{ .{ .literal = 3 }, .blob } } },
            .{ .record = .{ .abbrev = 4, .code = 3, .blob = "xyz" } },
        } } },
        .{ .block = .{ .id = 40, .abbrev_width = 2, .items = &.{.{ .record = .{ .code = 1 } }} } },
    } } }};
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try print(&out.writer, &items);
    try testing.expectEqualStrings(
        \\MODULE_BLOCK width=3
        \\  VERSION 1
        \\  abbrev [2, fixed 3, vbr 6, array, char6]
        \\  TRIPLE "dxil" <4>
        \\  DATALAYOUT 97 34
        \\  code 99 7 8
        \\  VALUE_SYMTAB width=4
        \\    ENTRY 0 "main"
        \\    abbrev [3, blob]
        \\    code 3 blob[3] <4>
        \\  block 40 width=2
        \\    code 1
        \\
    , out.written());
}

test "DXC's empty compute shader dumps with its triple, entry point and return" {
    const container = @import("container.zig");
    const c = try container.parse(testing.allocator, container.dxc_fixtures[0].bytes);
    defer testing.allocator.free(c.parts);
    const text = try disassemble(testing.allocator, (try container.parseProgram(c.part("DXIL").?)).bitcode);
    defer testing.allocator.free(text);
    for ([_][]const u8{ "TRIPLE \"dxil-ms-dx\"", "ENTRY 0 \"main\"", "    RET <", "NAME \"dx.entryPoints\"" }) |want| {
        if (std.mem.indexOf(u8, text, want) == null) {
            std.debug.print("{s}\nhas no {s}\n", .{ text, want });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expectError(error.BadMagic, disassemble(testing.allocator, "nope"));
}
