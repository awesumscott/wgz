//! A structural check of the types of a module's instructions: every `OpAccessChain` result type is a pointer, in its base's
//! storage class, to the type its indexes select; every `OpLoad` result type is the pointee of its pointer; every `OpStore`
//! object has the pointee's type; every `OpCompositeExtract` result type is the part its indexes select; every
//! `OpCompositeConstruct` constituent is the member, element or column its position calls for (for a vector, components of its
//! component type adding up to its size); and the operands of the componentwise instructions (arithmetic, bitwise and logical
//! operators, `OpSelect`'s objects, the `GLSL.std.450` functions but `Length`) have the result type. Types are compared by id,
//! as SPIR-V requires.
//!
//! naga's SPIR-V front end rebuilds types from the operands and so accepts a result type that disagrees with them; this check
//! runs over every module the emitter's unit tests, the goldens and the naga runner emit until spirv-val joins them (slice 1).
const std = @import("std");
const spec = @import("spec.zig");
const reader = @import("reader.zig");
const dis = @import("dis.zig");

const Allocator = std.mem.Allocator;
const Inst = reader.Inst;

const Ids = std.AutoHashMapUnmanaged(u32, Inst);
const Pointer = struct { sc: u32, pointee: u32 };

const Module = struct {
    /// Type and `OpConstant` instructions by result id.
    defs: Ids = .empty,
    /// The type of every value that has one.
    types: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    /// The pointer type of value `id`; null when it has no type or its type is not a pointer.
    fn pointer(m: *const Module, id: u32) ?Pointer {
        return m.pointerType(m.types.get(id) orelse return null);
    }

    fn pointerType(m: *const Module, ty: u32) ?Pointer {
        const d = m.defs.get(ty) orelse return null;
        if (d.op != .TypePointer) return null;
        return .{ .sc = d.operands[1], .pointee = d.operands[2] };
    }

    /// The type of the part of `ty` that `index` (an id) selects; null when it selects none.
    fn part(m: *const Module, ty: u32, index: u32) ?u32 {
        const d = m.defs.get(ty) orelse return null;
        if (d.op != .TypeStruct) return m.partAt(ty, 0);
        const k = m.defs.get(index) orelse return null;
        if (k.op != .Constant) return null;
        return m.partAt(ty, k.operands[2]);
    }

    /// The type of part `k` (a literal) of `ty`; null when it has none.
    fn partAt(m: *const Module, ty: u32, k: u32) ?u32 {
        const d = m.defs.get(ty) orelse return null;
        switch (d.op) {
            .TypeArray, .TypeRuntimeArray, .TypeVector, .TypeMatrix => return d.operands[1],
            .TypeStruct => return if (k + 1 < d.operands.len) d.operands[1 + k] else null,
            else => return null,
        }
    }

    /// The first operand of `ops` whose type is not `ty`, described; null when all are.
    fn same(m: *const Module, gpa: Allocator, i: Inst, ops: []const u32, ty: u32) Allocator.Error!?[]const u8 {
        for (ops) |o| {
            const t = m.types.get(o) orelse return try std.fmt.allocPrint(gpa, "Op{s} %{d}: operand %{d} has no type", .{ @tagName(i.op), i.operands[1], o });
            if (t != ty) return try std.fmt.allocPrint(gpa, "Op{s} %{d}: operand %{d} has type %{d}, not %{d}", .{ @tagName(i.op), i.operands[1], o, t, ty });
        }
        return null;
    }

    /// Checks `OpCompositeConstruct` `i`.
    fn construct(m: *const Module, gpa: Allocator, i: Inst) Allocator.Error!?[]const u8 {
        const r = i.operands[1];
        const d = m.defs.get(i.operands[0]) orelse return try std.fmt.allocPrint(gpa, "OpCompositeConstruct %{d}: %{d} is not a composite type", .{ r, i.operands[0] });
        const parts = i.operands[2..];
        switch (d.op) {
            .TypeVector => {
                var n: u32 = 0;
                for (parts) |p| {
                    const t = m.types.get(p) orelse 0;
                    const pd = m.defs.get(t);
                    if (t == d.operands[1]) {
                        n += 1;
                    } else if (pd != null and pd.?.op == .TypeVector and pd.?.operands[1] == d.operands[1]) {
                        n += pd.?.operands[2];
                    } else return try std.fmt.allocPrint(gpa, "OpCompositeConstruct %{d}: constituent %{d} has type %{d}, not a part of %{d}", .{ r, p, t, i.operands[0] });
                }
                if (n != d.operands[2]) return try std.fmt.allocPrint(gpa, "OpCompositeConstruct %{d}: {d} components for %{d}", .{ r, n, i.operands[0] });
            },
            .TypeMatrix, .TypeArray, .TypeStruct => {
                if (d.op == .TypeStruct and parts.len + 1 != d.operands.len) return try std.fmt.allocPrint(gpa, "OpCompositeConstruct %{d}: {d} constituents for %{d}", .{ r, parts.len, i.operands[0] });
                for (parts, 0..) |p, k| {
                    const want = m.partAt(i.operands[0], @intCast(k)).?;
                    const t = m.types.get(p) orelse 0;
                    if (t != want) return try std.fmt.allocPrint(gpa, "OpCompositeConstruct %{d}: constituent %{d} has type %{d}, not %{d}", .{ r, p, t, want });
                }
            },
            else => return try std.fmt.allocPrint(gpa, "OpCompositeConstruct %{d}: %{d} is not a composite type", .{ r, i.operands[0] }),
        }
        return null;
    }
};

/// The first instruction of `insts` whose types disagree, described; null when none does. Allocated from `gpa`, meant to
/// be an arena.
pub fn types(gpa: Allocator, insts: []const Inst) Allocator.Error!?[]const u8 {
    var m: Module = .{};
    for (insts) |i| {
        if (dis.resultType(i)) |ty| {
            try m.types.put(gpa, i.operands[1], ty);
            if (i.op == .Constant) try m.defs.put(gpa, i.operands[1], i);
        } else if (std.mem.startsWith(u8, @tagName(i.op), "Type")) try m.defs.put(gpa, i.operands[0], i);
    }
    for (insts) |i| {
        switch (i.op) {
            .AccessChain => {
                const r = i.operands[1];
                const base = m.pointer(i.operands[2]) orelse return try std.fmt.allocPrint(gpa, "OpAccessChain %{d}: the base %{d} is not a pointer", .{ r, i.operands[2] });
                var ty = base.pointee;
                for (i.operands[3..]) |index| {
                    ty = m.part(ty, index) orelse return try std.fmt.allocPrint(gpa, "OpAccessChain %{d}: index %{d} selects no part of %{d}", .{ r, index, ty });
                }
                const result = m.pointerType(i.operands[0]);
                if (result == null or result.?.sc != base.sc or result.?.pointee != ty) {
                    return try std.fmt.allocPrint(gpa, "OpAccessChain %{d}: the result type %{d} is not a pointer to %{d} in storage class {d}", .{ r, i.operands[0], ty, base.sc });
                }
            },
            .Load => {
                const p = m.pointer(i.operands[2]) orelse return try std.fmt.allocPrint(gpa, "OpLoad %{d}: %{d} is not a pointer", .{ i.operands[1], i.operands[2] });
                if (p.pointee != i.operands[0]) return try std.fmt.allocPrint(gpa, "OpLoad %{d}: the result type %{d} is not the pointee %{d}", .{ i.operands[1], i.operands[0], p.pointee });
            },
            .Store => {
                const p = m.pointer(i.operands[0]) orelse return try std.fmt.allocPrint(gpa, "OpStore: %{d} is not a pointer", .{i.operands[0]});
                const ty = m.types.get(i.operands[1]) orelse return try std.fmt.allocPrint(gpa, "OpStore to %{d}: the object %{d} has no type", .{ i.operands[0], i.operands[1] });
                if (ty != p.pointee) return try std.fmt.allocPrint(gpa, "OpStore to %{d}: the object %{d} has type %{d}, not the pointee %{d}", .{ i.operands[0], i.operands[1], ty, p.pointee });
            },
            .CompositeExtract => {
                const r = i.operands[1];
                var ty = m.types.get(i.operands[2]) orelse return try std.fmt.allocPrint(gpa, "OpCompositeExtract %{d}: %{d} has no type", .{ r, i.operands[2] });
                for (i.operands[3..]) |k| {
                    ty = m.partAt(ty, k) orelse return try std.fmt.allocPrint(gpa, "OpCompositeExtract %{d}: index {d} selects no part of %{d}", .{ r, k, ty });
                }
                if (ty != i.operands[0]) return try std.fmt.allocPrint(gpa, "OpCompositeExtract %{d}: the result type %{d} is not %{d}", .{ r, i.operands[0], ty });
            },
            .CompositeConstruct => if (try m.construct(gpa, i)) |why| return why,
            .SNegate, .FNegate, .IAdd, .FAdd, .ISub, .FSub, .IMul, .FMul, .UDiv, .SDiv, .FDiv, .UMod, .SRem, .FRem, .LogicalOr, .LogicalAnd, .LogicalNot, .BitwiseOr, .BitwiseXor, .BitwiseAnd, .Not => {
                if (try m.same(gpa, i, i.operands[2..], i.operands[0])) |why| return why;
            },
            .ShiftRightLogical, .ShiftRightArithmetic, .ShiftLeftLogical => if (try m.same(gpa, i, i.operands[2..3], i.operands[0])) |why| return why,
            .Select => if (try m.same(gpa, i, i.operands[3..], i.operands[0])) |why| return why,
            .ExtInst => if (i.operands[3] != @backingInt(spec.Glsl.Length)) {
                if (try m.same(gpa, i, i.operands[4..], i.operands[0])) |why| return why;
            },
            else => {},
        }
    }
    return null;
}

/// Decodes `words` and checks them with `types`.
pub fn typesOf(gpa: Allocator, words: []const u32) (reader.Error || Allocator.Error)!?[]const u8 {
    return types(gpa, try reader.decode(gpa, words));
}

/// Fails with `error.BadModule`, printing `name` and why, unless `types` passes `insts`.
pub fn expectTypes(gpa: Allocator, name: []const u8, insts: []const Inst) (Allocator.Error || error{BadModule})!void {
    const why = (try types(gpa, insts)) orelse return;
    std.debug.print("{s}: {s}\n", .{ name, why });
    return error.BadModule;
}

const testing = std.testing;

/// The types and values the tests' modules share: %1 u32, %2 struct { u32, %3 }, %3 runtime array of u32, %4 vec2 u32,
/// %5 mat2 of %4, %6 array of %5, %7 Private pointer to %2, %8 Private pointer to u32, %9 Function pointer to u32,
/// %10 constant 1, %11 constant 7, %12 a Private %7 variable, %13 a Private pointer to %3, %14 an unknown id, %15 a Private pointer
/// to it, %16 a %15 variable.
fn shared(b: anytype) !void {
    const private = @backingInt(spec.StorageClass.Private);
    try b.put(&b.globals, .TypeInt, &.{ 1, 32, 0 });
    try b.put(&b.globals, .TypeRuntimeArray, &.{ 3, 1 });
    try b.put(&b.globals, .TypeStruct, &.{ 2, 1, 3 });
    try b.put(&b.globals, .TypeVector, &.{ 4, 1, 2 });
    try b.put(&b.globals, .TypeMatrix, &.{ 5, 4, 2 });
    try b.put(&b.globals, .TypeArray, &.{ 6, 5, 10 });
    try b.put(&b.globals, .TypePointer, &.{ 7, private, 2 });
    try b.put(&b.globals, .TypePointer, &.{ 8, private, 1 });
    try b.put(&b.globals, .TypePointer, &.{ 9, @backingInt(spec.StorageClass.Function), 1 });
    try b.put(&b.globals, .Constant, &.{ 1, 10, 1 });
    try b.put(&b.globals, .Constant, &.{ 1, 11, 7 });
    try b.put(&b.globals, .Variable, &.{ 7, 12, private });
    try b.put(&b.globals, .TypePointer, &.{ 13, private, 3 });
    try b.put(&b.globals, .TypePointer, &.{ 15, private, 14 });
    try b.put(&b.globals, .Variable, &.{ 15, 16, private });
}

/// The verdict on the shared module plus `body`.
fn verdict(arena: Allocator, body: []const []const u32) !?[]const u8 {
    const builder = @import("builder.zig");
    var b = builder.Builder.init(arena);
    b.next_id = 100;
    try shared(&b);
    for (body) |words| try b.put(&b.functions, @fromBackingInt(@intCast(words[0])), words[1..]);
    return typesOf(arena, try b.finish());
}

fn op(o: spec.Op) u32 {
    return @backingInt(o);
}

test "well-typed access chains, loads and stores pass" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(?[]const u8, null), try verdict(arena.allocator(), &.{
        &.{ op(.AccessChain), 8, 20, 12, 10, 11 }, // &v.member1[7]: struct member by constant, then a runtime array element
        &.{ op(.Load), 1, 21, 20 },
        &.{ op(.Store), 20, 21 },
        &.{ op(.AccessChain), 13, 22, 12, 10 },
    }));
}

test "each disagreement is named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { body: []const []const u32, says: []const u8 }{
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 14, 10 }}, .says = "the base %14 is not a pointer" },
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 10, 10 }}, .says = "the base %10 is not a pointer" },
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 12, 14 }}, .says = "index %14 selects no part of %2" },
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 16, 10 }}, .says = "index %10 selects no part of %14" },
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 12, 1 }}, .says = "index %1 selects no part of %2" },
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 12, 11 }}, .says = "index %11 selects no part of %2" },
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 12, 10, 10, 10 }}, .says = "index %10 selects no part of %1" },
        .{ .body = &.{&.{ op(.AccessChain), 14, 20, 12, 10 }}, .says = "the result type %14 is not a pointer to %3" },
        .{ .body = &.{&.{ op(.AccessChain), 8, 20, 12, 10 }}, .says = "the result type %8 is not a pointer to %3" },
        .{ .body = &.{&.{ op(.AccessChain), 9, 20, 12, 10, 11 }}, .says = "the result type %9 is not a pointer to %1 in storage class 6" },
        .{ .body = &.{&.{ op(.Load), 1, 21, 10 }}, .says = "OpLoad %21: %10 is not a pointer" },
        .{ .body = &.{&.{ op(.Load), 1, 21, 12 }}, .says = "OpLoad %21: the result type %1 is not the pointee %2" },
        .{ .body = &.{&.{ op(.Store), 10, 11 }}, .says = "OpStore: %10 is not a pointer" },
        .{ .body = &.{&.{ op(.Store), 12, 11 }}, .says = "the object %11 has type %1, not the pointee %2" },
        .{ .body = &.{&.{ op(.Store), 12, 14 }}, .says = "the object %14 has no type" },
    };
    for (cases) |c| {
        const why = (try verdict(a, c.body)) orelse return error.TestUnexpectedResult;
        try testing.expect(std.mem.indexOf(u8, why, c.says) != null);
    }
}

test "the matrix and array parts of a chain" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const builder = @import("builder.zig");
    var b = builder.Builder.init(arena.allocator());
    b.next_id = 100;
    try shared(&b);
    const private = @backingInt(spec.StorageClass.Private);
    try b.put(&b.globals, .TypePointer, &.{ 30, private, 6 });
    try b.put(&b.globals, .Variable, &.{ 30, 31, private });
    try b.put(&b.functions, .AccessChain, &.{ 8, 32, 31, 10, 10, 11 }); // array element, matrix column, vector component
    const insts = try reader.decode(arena.allocator(), try b.finish());
    try expectTypes(arena.allocator(), "matrix", insts);
    try testing.expectError(error.BadHeader, typesOf(arena.allocator(), &.{1}));
    const load_of_constant: Inst = .{ .op = .Load, .operands = &.{ 1, 33, 10 } };
    const bad = try std.mem.concat(arena.allocator(), Inst, &.{ insts, &.{load_of_constant} });
    try testing.expectError(error.BadModule, expectTypes(arena.allocator(), "a load of a constant", bad));
}

test "composites, arithmetic and extended instructions agree with their operands' types" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const umin = @backingInt(spec.Glsl.UMin);
    const good = [_][]const u32{
        &.{ op(.Load), 2, 21, 12 },
        &.{ op(.CompositeExtract), 1, 22, 21, 0 },
        &.{ op(.CompositeConstruct), 4, 23, 10, 11 },
        &.{ op(.CompositeConstruct), 4, 27, 23 },
        &.{ op(.CompositeConstruct), 5, 24, 23, 23 },
        &.{ op(.CompositeExtract), 1, 28, 24, 1, 0 },
        &.{ op(.IAdd), 1, 25, 10, 11 },
        &.{ op(.ExtInst), 1, 26, 99, umin, 10, 11 },
    };
    try testing.expectEqual(@as(?[]const u8, null), try verdict(a, &good));
    const cases = [_]struct { last: []const u32, says: []const u8 }{
        .{ .last = &.{ op(.CompositeExtract), 4, 30, 21, 0 }, .says = "OpCompositeExtract %30: the result type %4 is not %1" },
        .{ .last = &.{ op(.CompositeExtract), 1, 30, 21, 5 }, .says = "OpCompositeExtract %30: index 5 selects no part of %2" },
        .{ .last = &.{ op(.CompositeExtract), 1, 30, 10, 0 }, .says = "OpCompositeExtract %30: index 0 selects no part of %1" },
        .{ .last = &.{ op(.CompositeExtract), 1, 30, 14, 0 }, .says = "OpCompositeExtract %30: %14 has no type" },
        .{ .last = &.{ op(.CompositeConstruct), 4, 30, 10 }, .says = "OpCompositeConstruct %30: 1 components for %4" },
        .{ .last = &.{ op(.CompositeConstruct), 4, 30, 24 }, .says = "OpCompositeConstruct %30: constituent %24 has type %5, not a part of %4" },
        .{ .last = &.{ op(.CompositeConstruct), 5, 30, 10, 10 }, .says = "OpCompositeConstruct %30: constituent %10 has type %1, not %4" },
        .{ .last = &.{ op(.CompositeConstruct), 2, 30, 10, 10 }, .says = "OpCompositeConstruct %30: constituent %10 has type %1, not %3" },
        .{ .last = &.{ op(.CompositeConstruct), 2, 30, 10 }, .says = "OpCompositeConstruct %30: 1 constituents for %2" },
        .{ .last = &.{ op(.CompositeConstruct), 1, 30, 10 }, .says = "OpCompositeConstruct %30: %1 is not a composite type" },
        .{ .last = &.{ op(.IAdd), 4, 30, 10, 11 }, .says = "OpIAdd %30: operand %10 has type %1, not %4" },
        .{ .last = &.{ op(.IAdd), 1, 30, 10, 14 }, .says = "OpIAdd %30: operand %14 has no type" },
        .{ .last = &.{ op(.ExtInst), 4, 30, 99, umin, 10, 11 }, .says = "OpExtInst %30: operand %10 has type %1, not %4" },
    };
    for (cases) |c| {
        const why = (try verdict(a, &(good ++ .{c.last}))) orelse {
            std.debug.print("passed: {s}\n", .{c.says});
            return error.TestUnexpectedResult;
        };
        if (std.mem.indexOf(u8, why, c.says) == null) {
            std.debug.print("said: {s}\nwant: {s}\n", .{ why, c.says });
            return error.TestUnexpectedResult;
        }
    }
    // Length's result is the scalar of its vector operand, so its operands are not compared with it.
    try testing.expectEqual(@as(?[]const u8, null), try verdict(a, &(good ++ .{&.{ op(.ExtInst), 1, 30, 99, @backingInt(spec.Glsl.Length), 23 }})));
}
