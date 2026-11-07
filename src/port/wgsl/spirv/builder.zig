//! The SPIR-V binary builder: ids, the logical-layout sections of a module (SPIR-V spec 2.4) and instruction encoding. It knows
//! nothing of WGSL or the IR; `emit.zig` drives it. Everything is allocated from the allocator given to `init`, which is meant to
//! be an arena: nothing is freed.
const std = @import("std");
const spec = @import("spec.zig");

const Allocator = std.mem.Allocator;

/// A result id. Ids start at 1; 0 is never valid.
pub const Id = u32;

/// A growing list of instruction words.
pub const Words = std.ArrayList(u32);

/// SPIR-V's magic number, the first word of a module.
pub const magic: u32 = 0x07230203;
/// The version word the emitter writes: SPIR-V 1.3.
pub const version: u32 = 0x00010300;

/// A module under construction. Each logical-layout section has its own list; `finish` concatenates them behind the header.
pub const Builder = struct {
    gpa: Allocator,
    next_id: Id = 1,
    capabilities: Words = .empty,
    extensions: Words = .empty,
    ext_imports: Words = .empty,
    memory_model: Words = .empty,
    entry_points: Words = .empty,
    execution_modes: Words = .empty,
    names: Words = .empty,
    annotations: Words = .empty,
    /// Types, constants and global variables in creation order.
    globals: Words = .empty,
    functions: Words = .empty,
    declared_capabilities: std.ArrayList(spec.Capability) = .empty,
    declared_extensions: std.ArrayList([]const u8) = .empty,

    /// An empty module.
    pub fn init(gpa: Allocator) Builder {
        return .{ .gpa = gpa };
    }

    /// A fresh id.
    pub fn newId(b: *Builder) Id {
        defer b.next_id += 1;
        return b.next_id;
    }

    /// Appends `op` with `operands` (everything after the first word, result type and result id included) to `section`.
    pub fn put(b: *Builder, section: *Words, op: spec.Op, operands: []const u32) Allocator.Error!void {
        try section.ensureUnusedCapacity(b.gpa, operands.len + 1);
        section.appendAssumeCapacity(@as(u32, @intCast(operands.len + 1)) << 16 | @backingInt(op));
        section.appendSliceAssumeCapacity(operands);
    }

    /// Appends `op` whose operands are `before`, the literal string `s`, then `after`.
    pub fn putString(b: *Builder, section: *Words, op: spec.Op, before: []const u32, s: []const u8, after: []const u32) Allocator.Error!void {
        const string_words = stringWordCount(s);
        try section.ensureUnusedCapacity(b.gpa, before.len + string_words + after.len + 1);
        section.appendAssumeCapacity(@as(u32, @intCast(before.len + string_words + after.len + 1)) << 16 | @backingInt(op));
        section.appendSliceAssumeCapacity(before);
        var i: usize = 0;
        while (i < string_words) : (i += 1) {
            var word: u32 = 0;
            for (0..4) |k| {
                const at = i * 4 + k;
                if (at < s.len) word |= @as(u32, s[at]) << @intCast(8 * k);
            }
            section.appendAssumeCapacity(word);
        }
        section.appendSliceAssumeCapacity(after);
    }

    /// Declares `cap` once.
    pub fn capability(b: *Builder, cap: spec.Capability) Allocator.Error!void {
        if (std.mem.indexOfScalar(spec.Capability, b.declared_capabilities.items, cap) != null) return;
        try b.declared_capabilities.append(b.gpa, cap);
        try b.put(&b.capabilities, .Capability, &.{@backingInt(cap)});
    }

    /// Declares the extension `ext` once.
    pub fn extension(b: *Builder, ext: []const u8) Allocator.Error!void {
        for (b.declared_extensions.items) |known| if (std.mem.eql(u8, known, ext)) return;
        try b.declared_extensions.append(b.gpa, ext);
        try b.putString(&b.extensions, .Extension, &.{}, ext, &.{});
    }

    /// Imports the extended instruction set `set`; the id to pass to `OpExtInst`.
    pub fn importSet(b: *Builder, set: []const u8) Allocator.Error!Id {
        const id = b.newId();
        try b.putString(&b.ext_imports, .ExtInstImport, &.{id}, set, &.{});
        return id;
    }

    /// `OpName`.
    pub fn name(b: *Builder, id: Id, text: []const u8) Allocator.Error!void {
        try b.putString(&b.names, .Name, &.{id}, text, &.{});
    }

    /// `OpMemberName`.
    pub fn memberName(b: *Builder, id: Id, member: u32, text: []const u8) Allocator.Error!void {
        try b.putString(&b.names, .MemberName, &.{ id, member }, text, &.{});
    }

    /// `OpDecorate id decoration operands...`.
    pub fn decorate(b: *Builder, id: Id, decoration: spec.Decoration, operands: []const u32) Allocator.Error!void {
        try b.putJoined(&b.annotations, .Decorate, &.{ id, @backingInt(decoration) }, operands);
    }

    /// `OpMemberDecorate struct member decoration operands...`.
    pub fn decorateMember(b: *Builder, struct_id: Id, member: u32, decoration: spec.Decoration, operands: []const u32) Allocator.Error!void {
        try b.putJoined(&b.annotations, .MemberDecorate, &.{ struct_id, member, @backingInt(decoration) }, operands);
    }

    /// Appends `op` whose operands are `first` followed by `second`.
    pub fn putJoined(b: *Builder, section: *Words, op: spec.Op, first: []const u32, second: []const u32) Allocator.Error!void {
        try section.ensureUnusedCapacity(b.gpa, first.len + second.len + 1);
        section.appendAssumeCapacity(@as(u32, @intCast(first.len + second.len + 1)) << 16 | @backingInt(op));
        section.appendSliceAssumeCapacity(first);
        section.appendSliceAssumeCapacity(second);
    }

    /// The finished module: header (magic, version 1.3, generator 0, bound, schema 0), then the sections in logical order.
    pub fn finish(b: *Builder) Allocator.Error![]const u32 {
        var out: Words = .empty;
        const sections = [_]*const Words{ &b.capabilities, &b.extensions, &b.ext_imports, &b.memory_model, &b.entry_points, &b.execution_modes, &b.names, &b.annotations, &b.globals, &b.functions };
        var total: usize = 5;
        for (sections) |s| total += s.items.len;
        try out.ensureTotalCapacityPrecise(b.gpa, total);
        out.appendSliceAssumeCapacity(&.{ magic, version, 0, b.next_id, 0 });
        for (sections) |s| out.appendSliceAssumeCapacity(s.items);
        return out.items;
    }
};

/// The words a literal string takes: its bytes, a terminating NUL, padded to a word.
pub fn stringWordCount(s: []const u8) usize {
    return s.len / 4 + 1;
}

test "an instruction is its word count and opcode, then the operands" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b = Builder.init(arena.allocator());
    try b.put(&b.globals, .TypeInt, &.{ 7, 32, 1 });
    try std.testing.expectEqualSlices(u32, &.{ 4 << 16 | 21, 7, 32, 1 }, b.globals.items);
}

test "strings are NUL terminated and padded to words" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b = Builder.init(arena.allocator());
    try b.name(3, "abc");
    try b.name(4, "abcd");
    try b.name(5, "");
    try std.testing.expectEqualSlices(u32, &.{ 3 << 16 | 5, 3, 0x00636261, 4 << 16 | 5, 4, 0x64636261, 0, 3 << 16 | 5, 5, 0 }, b.names.items);
    try std.testing.expectEqual(@as(usize, 2), stringWordCount("abcd"));
}

test "decorations carry their operands in one instruction" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b = Builder.init(arena.allocator());
    try b.decorate(9, .Location, &.{2});
    try b.decorate(9, .Flat, &.{});
    try b.decorateMember(8, 1, .Offset, &.{16});
    try std.testing.expectEqualSlices(u32, &.{
        4 << 16 | 71, 9, 30, 2,
        3 << 16 | 71, 9, 14, 5 << 16 | 72,
        8,            1, 35, 16,
    }, b.annotations.items);
}

test "a capability or extension is declared once" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b = Builder.init(arena.allocator());
    try b.capability(.Shader);
    try b.capability(.Shader);
    try b.capability(.ImageQuery);
    try b.extension("SPV_X");
    try b.extension("SPV_X");
    try std.testing.expectEqual(@as(usize, 4), b.capabilities.items.len);
    try std.testing.expectEqual(@as(usize, 3), b.extensions.items.len);
    const set = try b.importSet("GLSL.std.450");
    try std.testing.expectEqual(@as(Id, 1), set);
    try std.testing.expectEqual(@as(Id, 2), b.newId());
}

test "finish writes the header and the sections in logical order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b = Builder.init(arena.allocator());
    const id = b.newId();
    try b.put(&b.functions, .Return, &.{});
    try b.put(&b.globals, .TypeVoid, &.{id});
    try b.decorate(id, .Block, &.{});
    try b.capability(.Shader);
    const words = try b.finish();
    try std.testing.expectEqualSlices(u32, &.{ magic, 0x00010300, 0, 2, 0, 2 << 16 | 17, 1, 3 << 16 | 71, id, 2, 2 << 16 | 19, id, 1 << 16 | 253 }, words);
}
