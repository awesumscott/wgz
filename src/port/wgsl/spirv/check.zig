//! A structural check of the types of a module's instructions: every `OpAccessChain` result type is a pointer, in its base's
//! storage class, to the type its indexes select; every `OpLoad` result type is the pointee of its pointer; every `OpStore`
//! object has the pointee's type; every `OpCompositeExtract` result type is the part its indexes select; every
//! `OpCompositeConstruct` constituent is the member, element or column its position calls for (for a vector, components of its
//! component type adding up to its size); and the operands of the componentwise instructions (arithmetic, bitwise and logical
//! operators, `OpSelect`'s objects, the `GLSL.std.450` functions but `Length`) have the result type. Comparisons take operands
//! of one type and give bools of their width; conversions keep the component count; a shuffle's result has its vectors'
//! component type and one component per index; a dot product gives their component type; and the matrix products' operands and
//! results have the shapes the products call for. `OpSampledImage` combines an image and a sampler into that image's sampled
//! image type, and the sample, fetch, read, write and size query instructions agree with their image type (`Module.image`).
//! Types are compared by id, as SPIR-V requires. Function bodies are made of blocks: each ends in one terminator, a merge
//! instruction comes right before its branch, branches and merges name labels of their function, a conditional branch tests a
//! bool, and returns fit the function's result type.
//!
//! naga's SPIR-V front end rebuilds types from the operands and so accepts a result type that disagrees with them; this check
//! runs over every module the emitter's unit tests, the goldens and the naga runner emit. spirv-val checks the same rules in
//! `spirv_val_tests.zig`; this check keeps them in the wgz test module, which never links SPIRV-Tools.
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

    const Vec = struct { comp: u32, n: u32 };
    const Mat = struct { col: u32, cols: u32 };

    /// The type of value `id`, 0 when it has none.
    fn typeOf(m: *const Module, id: u32) u32 {
        return m.types.get(id) orelse 0;
    }

    /// The component type and count of `ty`: a vector's, or a scalar as one component.
    fn vecOf(m: *const Module, ty: u32) Vec {
        const d = m.defs.get(ty) orelse return .{ .comp = ty, .n = 1 };
        return if (d.op == .TypeVector) .{ .comp = d.operands[1], .n = d.operands[2] } else .{ .comp = ty, .n = 1 };
    }

    /// The column type and count of matrix type `ty`; null when it is not one.
    fn matOf(m: *const Module, ty: u32) ?Mat {
        const d = m.defs.get(ty) orelse return null;
        return if (d.op == .TypeMatrix) .{ .col = d.operands[1], .cols = d.operands[2] } else null;
    }

    fn isBool(m: *const Module, ty: u32) bool {
        const d = m.defs.get(ty) orelse return false;
        return d.op == .TypeBool;
    }

    /// `Op<name> %<result>: ` and the formatted rest.
    /// For an instruction without a result (`OpImageWrite`), its first operand stands in for the result.
    fn say(gpa: Allocator, i: Inst, comptime fmt: []const u8, args: anytype) Allocator.Error![]const u8 {
        const at: usize = if (dis.resultType(i) == null) 0 else 1;
        const head = try std.fmt.allocPrint(gpa, "Op{s} %{d}: ", .{ @tagName(i.op), i.operands[at] });
        return std.mem.concat(gpa, u8, &.{ head, try std.fmt.allocPrint(gpa, fmt, args) });
    }

    /// Whether `ty` is a type defined by `def`.
    fn isA(m: *const Module, ty: u32, def: spec.Op) bool {
        const d = m.defs.get(ty) orelse return false;
        return d.op == def;
    }

    /// Checks `OpSampledImage` `i`: an image and a sampler, combined into the sampled image type of that image.
    fn sampledImage(m: *const Module, gpa: Allocator, i: Inst) Allocator.Error!?[]const u8 {
        const img = m.typeOf(i.operands[2]);
        if (!m.isA(img, .TypeImage)) return try say(gpa, i, "operand %{d} is not an image", .{i.operands[2]});
        if (!m.isA(m.typeOf(i.operands[3]), .TypeSampler)) return try say(gpa, i, "operand %{d} is not a sampler", .{i.operands[3]});
        const r = m.defs.get(i.operands[0]);
        if (r == null or r.?.op != .TypeSampledImage or r.?.operands[1] != img) return try say(gpa, i, "the result type %{d} is not the sampled image of %{d}", .{ i.operands[0], img });
        return null;
    }

    /// Checks image instruction `i` (a sample, fetch, read, write or size query) against its image type: the image's `Sampled`
    /// (1 for a sample, fetch or `OpImageQuerySizeLod`, 2 for a read, write or `OpImageQuerySize`), a coordinate of two floats
    /// (sample) or integers, a result or texel of four components of the image's sampled type, a size of two integers, and the
    /// image operands: `Lod` a float (sample) or integer scalar, `ConstOffset` two integers.
    fn image(m: *const Module, gpa: Allocator, i: Inst) Allocator.Error!?[]const u8 {
        const write = i.op == .ImageWrite;
        const ops = if (write) i.operands else i.operands[2..];
        const sample = i.op == .ImageSampleImplicitLod or i.op == .ImageSampleExplicitLod;
        var ty = m.typeOf(ops[0]);
        if (sample) {
            if (!m.isA(ty, .TypeSampledImage)) return try say(gpa, i, "operand %{d} is not a sampled image", .{ops[0]});
            ty = m.defs.get(ty).?.operands[1];
        }
        if (!m.isA(ty, .TypeImage)) return try say(gpa, i, "operand %{d} is not an image", .{ops[0]});
        const img = m.defs.get(ty).?;
        const want: u32 = switch (i.op) {
            .ImageRead, .ImageWrite, .ImageQuerySize => 2,
            else => 1,
        };
        if (img.operands[6] != want) return try say(gpa, i, "the image %{d} has Sampled {d}, not {d}", .{ ty, img.operands[6], want });
        if (i.op == .ImageQuerySizeLod or i.op == .ImageQuerySize) {
            const r = m.vecOf(i.operands[0]);
            if (!m.isA(r.comp, .TypeInt) or r.n != 2) return try say(gpa, i, "the result type %{d} is not 2 integers", .{i.operands[0]});
            if (i.op == .ImageQuerySizeLod and !m.isA(m.typeOf(ops[1]), .TypeInt)) return try say(gpa, i, "the level %{d} is not an integer", .{ops[1]});
            return null;
        }
        const coord_comp: spec.Op = if (sample) .TypeFloat else .TypeInt;
        const coord = m.vecOf(m.typeOf(ops[1]));
        if (!m.isA(coord.comp, coord_comp) or coord.n != 2) return try say(gpa, i, "the coordinate %{d} is not 2 components of Op{s}", .{ ops[1], @tagName(coord_comp) });
        const texel = if (write) m.typeOf(ops[2]) else i.operands[0];
        const t = m.vecOf(texel);
        if (t.comp != img.operands[1] or t.n != 4) return try say(gpa, i, "the {s} %{d} is not 4 components of %{d}", .{ if (write) "texel type" else "result type", texel, img.operands[1] });
        const at: usize = if (write) 3 else 2;
        if (ops.len <= at) return null;
        const mask = ops[at];
        var next = at + 1;
        if (mask & @backingInt(spec.ImageOperands.Lod) != 0) {
            const lod_comp: spec.Op = if (sample) .TypeFloat else .TypeInt;
            if (!m.isA(m.typeOf(ops[next]), lod_comp)) return try say(gpa, i, "the Lod %{d} is not an Op{s} scalar", .{ ops[next], @tagName(lod_comp) });
            next += 1;
        }
        if (mask & @backingInt(spec.ImageOperands.ConstOffset) != 0) {
            const o = m.vecOf(m.typeOf(ops[next]));
            if (!m.isA(o.comp, .TypeInt) or o.n != 2) return try say(gpa, i, "the ConstOffset %{d} is not 2 integers", .{ops[next]});
        }
        return null;
    }

    const MatOrWhy = union(enum) { mat: Mat, why: []const u8 };

    /// The matrix type of operand `id` of `i`, or why it has none.
    fn matrix(m: *const Module, gpa: Allocator, i: Inst, id: u32) Allocator.Error!MatOrWhy {
        if (m.matOf(m.typeOf(id))) |mt| return .{ .mat = mt };
        return .{ .why = try say(gpa, i, "operand %{d} is not a matrix", .{id}) };
    }

    /// Checks the shapes of a comparison, conversion, shuffle, dot product or matrix product `i`.
    fn shapes(m: *const Module, gpa: Allocator, i: Inst) Allocator.Error!?[]const u8 {
        const result = i.operands[0];
        const ops = i.operands[2..];
        switch (i.op) {
            .ConvertFToU, .ConvertFToS, .ConvertSToF, .ConvertUToF, .FConvert, .UConvert, .SConvert, .Bitcast => {
                const r = m.vecOf(result).n;
                const o = m.vecOf(m.typeOf(ops[0])).n;
                if (r != o) return try say(gpa, i, "the result type %{d} has {d} components, the operand {d}", .{ result, r, o });
            },
            .VectorShuffle => {
                const a = m.vecOf(m.typeOf(ops[0]));
                const b = m.vecOf(m.typeOf(ops[1]));
                if (b.comp != a.comp) return try say(gpa, i, "operand %{d} has components of %{d}, not %{d}", .{ ops[1], b.comp, a.comp });
                const r = m.vecOf(result);
                if (r.comp != a.comp or r.n != ops.len - 2) return try say(gpa, i, "the result type %{d} is not {d} components of %{d}", .{ result, ops.len - 2, a.comp });
            },
            .Dot => {
                const t = m.typeOf(ops[0]);
                if (try m.same(gpa, i, ops[1..2], t)) |why| return why;
                if (result != m.vecOf(t).comp) return try say(gpa, i, "the result type %{d} is not %{d}", .{ result, m.vecOf(t).comp });
            },
            .MatrixTimesScalar => {
                if (try m.same(gpa, i, ops[0..1], result)) |why| return why;
                const a = switch (try m.matrix(gpa, i, ops[0])) {
                    .mat => |mt| mt,
                    .why => |why| return why,
                };
                if (try m.same(gpa, i, ops[1..2], m.vecOf(a.col).comp)) |why| return why;
            },
            .MatrixTimesVector => {
                const a = switch (try m.matrix(gpa, i, ops[0])) {
                    .mat => |mt| mt,
                    .why => |why| return why,
                };
                const c = m.vecOf(a.col).comp;
                const v = m.vecOf(m.typeOf(ops[1]));
                if (v.comp != c or v.n != a.cols) return try say(gpa, i, "operand %{d} has type %{d}, not {d} components of %{d}", .{ ops[1], m.typeOf(ops[1]), a.cols, c });
                if (result != a.col) return try say(gpa, i, "the result type %{d} is not %{d}", .{ result, a.col });
            },
            .VectorTimesMatrix => {
                const b = switch (try m.matrix(gpa, i, ops[1])) {
                    .mat => |mt| mt,
                    .why => |why| return why,
                };
                if (try m.same(gpa, i, ops[0..1], b.col)) |why| return why;
                const c = m.vecOf(b.col).comp;
                const r = m.vecOf(result);
                if (r.comp != c or r.n != b.cols) return try say(gpa, i, "the result type %{d} is not {d} components of %{d}", .{ result, b.cols, c });
            },
            .MatrixTimesMatrix => {
                const a = switch (try m.matrix(gpa, i, ops[0])) {
                    .mat => |mt| mt,
                    .why => |why| return why,
                };
                const b = switch (try m.matrix(gpa, i, ops[1])) {
                    .mat => |mt| mt,
                    .why => |why| return why,
                };
                const c = m.vecOf(a.col).comp;
                const bv = m.vecOf(b.col);
                if (bv.comp != c or bv.n != a.cols) return try say(gpa, i, "operand %{d} has columns of %{d}, not {d} components of %{d}", .{ ops[1], b.col, a.cols, c });
                const r = m.matOf(result) orelse Mat{ .col = 0, .cols = 0 };
                if (r.col != a.col or r.cols != b.cols) return try say(gpa, i, "the result type %{d} is not {d} columns of %{d}", .{ result, b.cols, a.col });
            },
            // The comparisons: operands of one type, the result bool of their width.
            else => {
                const t = m.typeOf(ops[0]);
                if (try m.same(gpa, i, ops[1..2], t)) |why| return why;
                const r = m.vecOf(result);
                const n = m.vecOf(t).n;
                if (!m.isBool(r.comp) or r.n != n) return try say(gpa, i, "the result type %{d} is not bool of {d} components", .{ result, n });
            },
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
            .SampledImage => if (try m.sampledImage(gpa, i)) |why| return why,
            .ImageSampleImplicitLod, .ImageSampleExplicitLod, .ImageFetch, .ImageRead, .ImageWrite, .ImageQuerySizeLod, .ImageQuerySize => {
                if (try m.image(gpa, i)) |why| return why;
            },
            .SNegate, .FNegate, .IAdd, .FAdd, .ISub, .FSub, .IMul, .FMul, .UDiv, .SDiv, .FDiv, .UMod, .SRem, .FRem, .LogicalOr, .LogicalAnd, .LogicalNot, .BitwiseOr, .BitwiseXor, .BitwiseAnd, .Not => {
                if (try m.same(gpa, i, i.operands[2..], i.operands[0])) |why| return why;
            },
            .ShiftRightLogical, .ShiftRightArithmetic, .ShiftLeftLogical => if (try m.same(gpa, i, i.operands[2..3], i.operands[0])) |why| return why,
            .Select => if (try m.same(gpa, i, i.operands[3..], i.operands[0])) |why| return why,
            .ExtInst => if (i.operands[3] != @backingInt(spec.Glsl.Length)) {
                if (try m.same(gpa, i, i.operands[4..], i.operands[0])) |why| return why;
            },
            .ConvertFToU, .ConvertFToS, .ConvertSToF, .ConvertUToF, .FConvert, .UConvert, .SConvert, .Bitcast, .VectorShuffle, .Dot, .MatrixTimesScalar, .MatrixTimesVector, .VectorTimesMatrix, .MatrixTimesMatrix, .IEqual, .INotEqual, .UGreaterThan, .SGreaterThan, .UGreaterThanEqual, .SGreaterThanEqual, .ULessThan, .SLessThan, .ULessThanEqual, .SLessThanEqual, .FOrdEqual, .FUnordNotEqual, .FOrdLessThan, .FOrdGreaterThan, .FOrdLessThanEqual, .FOrdGreaterThanEqual, .LogicalEqual, .LogicalNotEqual => {
                if (try m.shapes(gpa, i)) |why| return why;
            },
            else => {},
        }
    }
    return blocks(&m, gpa, insts);
}

/// Whether `op` ends a block.
fn isTerminator(o: spec.Op) bool {
    return switch (o) {
        .Branch, .BranchConditional, .Return, .ReturnValue, .Unreachable, .Kill => true,
        else => false,
    };
}

/// The first block-structure fault of `insts`, described; null when none. Every block ends in exactly one terminator, the
/// instruction before the next `OpLabel` or `OpFunctionEnd`; a merge instruction comes right before its block's branch (an
/// `OpBranchConditional` for a selection, either branch for a loop); branch and merge targets are labels of the same function;
/// a conditional branch tests a bool; and a function returns a value of its result type, or nothing when that is void.
fn blocks(m: *const Module, gpa: Allocator, insts: []const Inst) Allocator.Error!?[]const u8 {
    var labels: std.AutoHashMapUnmanaged(u32, void) = .empty;
    var func: u32 = 0;
    var result: u32 = 0;
    var open = false;
    for (insts, 0..) |i, at| {
        switch (i.op) {
            .Function => {
                func = i.operands[1];
                result = i.operands[0];
                labels.clearRetainingCapacity();
                for (insts[at..]) |j| {
                    if (j.op == .FunctionEnd) break;
                    if (j.op == .Label) try labels.put(gpa, j.operands[0], {});
                }
                continue;
            },
            .Label => {
                if (open) return try std.fmt.allocPrint(gpa, "OpLabel %{d}: the block before it has no terminator", .{i.operands[0]});
                open = true;
                continue;
            },
            .FunctionEnd => {
                if (open) return try std.fmt.allocPrint(gpa, "the last block of %{d} has no terminator", .{func});
                continue;
            },
            else => {},
        }
        if (!isTerminator(i.op)) {
            if (!open and func != 0 and i.op != .FunctionParameter) return try std.fmt.allocPrint(gpa, "Op{s} follows its block's terminator", .{@tagName(i.op)});
        } else if (!open) return try std.fmt.allocPrint(gpa, "Op{s} outside a block", .{@tagName(i.op)}) else open = false;
        const targets: []const u32 = switch (i.op) {
            .Branch => i.operands[0..1],
            .BranchConditional => i.operands[1..3],
            .SelectionMerge => i.operands[0..1],
            .LoopMerge => i.operands[0..2],
            else => &.{},
        };
        for (targets) |t| {
            if (!labels.contains(t)) return try std.fmt.allocPrint(gpa, "Op{s}: %{d} is not a label of %{d}", .{ @tagName(i.op), t, func });
        }
        const next: ?spec.Op = if (at + 1 < insts.len) insts[at + 1].op else null;
        switch (i.op) {
            .SelectionMerge => if (next != .BranchConditional) return try gpa.dupe(u8, "OpSelectionMerge: not followed by OpBranchConditional"),
            .LoopMerge => if (next != .Branch and next != .BranchConditional) return try gpa.dupe(u8, "OpLoopMerge: not followed by a branch"),
            .BranchConditional => {
                const t = m.typeOf(i.operands[0]);
                if (!m.isBool(t)) return try std.fmt.allocPrint(gpa, "OpBranchConditional: the condition %{d} has type %{d}, not a bool", .{ i.operands[0], t });
            },
            .ReturnValue => {
                const t = m.typeOf(i.operands[0]);
                if (t != result) return try std.fmt.allocPrint(gpa, "OpReturnValue: %{d} has type %{d}, not %{d}'s result type %{d}", .{ i.operands[0], t, func, result });
            },
            .Return => {
                const d = m.defs.get(result);
                if (d == null or d.?.op != .TypeVoid) return try std.fmt.allocPrint(gpa, "OpReturn in %{d}, whose result type is %{d}", .{ func, result });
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
        const why = (try verdict(a, &(good ++ .{c.last}))) orelse return error.TestUnexpectedResult;
        try testing.expect(std.mem.indexOf(u8, why, c.says) != null);
    }
    // Length's result is the scalar of its vector operand, so its operands are not compared with it.
    try testing.expectEqual(@as(?[]const u8, null), try verdict(a, &(good ++ .{&.{ op(.ExtInst), 1, 30, 99, @backingInt(spec.Glsl.Length), 23 }})));
}

/// The verdict on a module of just `body`, written as given.
fn bare(arena: Allocator, body: []const []const u32) !?[]const u8 {
    const builder = @import("builder.zig");
    var b = builder.Builder.init(arena);
    b.next_id = 100;
    for (body) |words| try b.put(&b.functions, @fromBackingInt(@intCast(words[0])), words[1..]);
    return typesOf(arena, try b.finish());
}

test "blocks end in one terminator, branches name labels of their function, conditions are bools, returns fit the function" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // %1 void, %2 bool, %3 u32, %4 void(), %5 u32(), %6 true, %7 1u.
    const decls = [_][]const u32{
        &.{ op(.TypeVoid), 1 },
        &.{ op(.TypeBool), 2 },
        &.{ op(.TypeInt), 3, 32, 0 },
        &.{ op(.TypeFunction), 4, 1 },
        &.{ op(.TypeFunction), 5, 3 },
        &.{ op(.ConstantTrue), 2, 6 },
        &.{ op(.Constant), 3, 7, 1 },
    };
    // A selection in a void function, a loop in a value function.
    const selection = [_][]const u32{
        &.{ op(.Function), 1, 10, 0, 4 },
        &.{ op(.Label), 11 },
        &.{ op(.SelectionMerge), 13, 0 },
        &.{ op(.BranchConditional), 6, 12, 13 },
        &.{ op(.Label), 12 },
        &.{ op(.Branch), 13 },
        &.{ op(.Label), 13 },
        &.{op(.Return)},
        &.{op(.FunctionEnd)},
    };
    const loop = [_][]const u32{
        &.{ op(.Function), 3, 20, 0, 5 },
        &.{ op(.Label), 21 },
        &.{ op(.Branch), 25 },
        &.{ op(.Label), 25 },
        &.{ op(.LoopMerge), 23, 24, 0 },
        &.{ op(.Branch), 22 },
        &.{ op(.Label), 22 },
        &.{ op(.Branch), 24 },
        &.{ op(.Label), 24 },
        &.{ op(.Branch), 25 },
        &.{ op(.Label), 23 },
        &.{ op(.ReturnValue), 7 },
        &.{op(.FunctionEnd)},
    };
    const good = try std.mem.concat(a, []const u32, &.{ &decls, &selection, &loop });
    try testing.expectEqual(@as(?[]const u8, null), try bare(a, good));
    const cases = [_]struct { body: []const []const u32, says: []const u8 }{
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{ op(.Label), 12 }, &.{op(.Return)}, &.{op(.FunctionEnd)} }, .says = "OpLabel %12: the block before it has no terminator" },
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{op(.FunctionEnd)} }, .says = "the last block of %10 has no terminator" },
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{op(.Return)}, &.{ op(.IAdd), 3, 12, 7, 7 }, &.{op(.Return)}, &.{op(.FunctionEnd)} }, .says = "OpIAdd follows its block's terminator" },
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{ op(.Branch), 7 }, &.{op(.FunctionEnd)} }, .says = "OpBranch: %7 is not a label of %10" },
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{ op(.SelectionMerge), 11, 0 }, &.{ op(.BranchConditional), 7, 11, 11 }, &.{op(.FunctionEnd)} }, .says = "OpBranchConditional: the condition %7 has type %3, not a bool" },
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{ op(.SelectionMerge), 11, 0 }, &.{op(.Return)}, &.{op(.FunctionEnd)} }, .says = "OpSelectionMerge: not followed by OpBranchConditional" },
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{ op(.LoopMerge), 11, 11, 0 }, &.{op(.Return)}, &.{op(.FunctionEnd)} }, .says = "OpLoopMerge: not followed by a branch" },
        .{ .body = &.{ &.{ op(.Function), 1, 10, 0, 4 }, &.{ op(.Label), 11 }, &.{ op(.LoopMerge), 12, 11, 0 }, &.{ op(.Branch), 11 }, &.{op(.FunctionEnd)} }, .says = "OpLoopMerge: %12 is not a label of %10" },
        .{ .body = &.{ &.{ op(.Function), 3, 20, 0, 5 }, &.{ op(.Label), 21 }, &.{ op(.ReturnValue), 6 }, &.{op(.FunctionEnd)} }, .says = "OpReturnValue: %6 has type %2, not %20's result type %3" },
        .{ .body = &.{ &.{ op(.Function), 3, 20, 0, 5 }, &.{ op(.Label), 21 }, &.{op(.Return)}, &.{op(.FunctionEnd)} }, .says = "OpReturn in %20, whose result type is %3" },
        .{ .body = &.{&.{op(.Return)}}, .says = "OpReturn outside a block" },
    };
    for (cases) |c| {
        const why = (try bare(a, try std.mem.concat(a, []const u32, &.{ &decls, c.body }))) orelse return error.TestUnexpectedResult;
        try testing.expect(std.mem.indexOf(u8, why, c.says) != null);
    }
}

test "comparisons, conversions, shuffles, dot products and matrix products have the shapes of their operands" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // %40 bool, %41 bvec2, %42 f32, %43 vec2, %44 mat2, %45 vec3, %46 mat2x3 (two vec3 columns), %47 mat3x2, %48 mat3x3, and a
    // value of each: %50 f32, %51 vec2, %52 mat2, %53 vec3, %54 mat2x3, %55 mat3x2, %56 a u32 vec2 (%4).
    const good = [_][]const u32{
        &.{ op(.TypeBool), 40 },
        &.{ op(.TypeVector), 41, 40, 2 },
        &.{ op(.TypeFloat), 42, 32 },
        &.{ op(.TypeVector), 43, 42, 2 },
        &.{ op(.TypeMatrix), 44, 43, 2 },
        &.{ op(.TypeVector), 45, 42, 3 },
        &.{ op(.TypeMatrix), 46, 45, 2 },
        &.{ op(.TypeMatrix), 47, 43, 3 },
        &.{ op(.TypeMatrix), 48, 45, 3 },
        &.{ op(.FunctionParameter), 42, 50 },
        &.{ op(.FunctionParameter), 43, 51 },
        &.{ op(.FunctionParameter), 44, 52 },
        &.{ op(.FunctionParameter), 45, 53 },
        &.{ op(.FunctionParameter), 46, 54 },
        &.{ op(.FunctionParameter), 47, 55 },
        &.{ op(.FunctionParameter), 4, 56 },
        &.{ op(.IEqual), 41, 60, 56, 56 },
        &.{ op(.ULessThan), 40, 61, 10, 11 },
        &.{ op(.FOrdLessThan), 41, 62, 51, 51 },
        &.{ op(.ConvertUToF), 43, 63, 56 },
        &.{ op(.Bitcast), 1, 64, 50 },
        &.{ op(.VectorShuffle), 45, 65, 51, 51, 0, 1, 0 },
        &.{ op(.Dot), 42, 66, 51, 51 },
        &.{ op(.MatrixTimesScalar), 46, 67, 54, 50 },
        &.{ op(.MatrixTimesVector), 45, 68, 54, 51 },
        &.{ op(.VectorTimesMatrix), 43, 69, 53, 54 },
        &.{ op(.MatrixTimesMatrix), 48, 70, 54, 55 },
    };
    try testing.expectEqual(@as(?[]const u8, null), try verdict(a, &good));
    const cases = [_]struct { last: []const u32, says: []const u8 }{
        .{ .last = &.{ op(.IEqual), 40, 80, 56, 56 }, .says = "OpIEqual %80: the result type %40 is not bool of 2 components" },
        .{ .last = &.{ op(.FOrdEqual), 40, 80, 50, 10 }, .says = "OpFOrdEqual %80: operand %10 has type %1, not %42" },
        .{ .last = &.{ op(.ConvertUToF), 42, 80, 56 }, .says = "OpConvertUToF %80: the result type %42 has 1 components, the operand 2" },
        .{ .last = &.{ op(.VectorShuffle), 43, 80, 51, 51, 0, 1, 0 }, .says = "OpVectorShuffle %80: the result type %43 is not 3 components of %42" },
        .{ .last = &.{ op(.VectorShuffle), 45, 80, 51, 56, 0, 1, 0 }, .says = "OpVectorShuffle %80: operand %56 has components of %1, not %42" },
        .{ .last = &.{ op(.Dot), 1, 80, 51, 51 }, .says = "OpDot %80: the result type %1 is not %42" },
        .{ .last = &.{ op(.Dot), 42, 80, 51, 53 }, .says = "OpDot %80: operand %53 has type %45, not %43" },
        .{ .last = &.{ op(.MatrixTimesScalar), 46, 80, 54, 10 }, .says = "OpMatrixTimesScalar %80: operand %10 has type %1, not %42" },
        .{ .last = &.{ op(.MatrixTimesScalar), 44, 80, 54, 50 }, .says = "OpMatrixTimesScalar %80: operand %54 has type %46, not %44" },
        .{ .last = &.{ op(.MatrixTimesVector), 43, 80, 54, 51 }, .says = "OpMatrixTimesVector %80: the result type %43 is not %45" },
        .{ .last = &.{ op(.MatrixTimesVector), 45, 80, 54, 53 }, .says = "OpMatrixTimesVector %80: operand %53 has type %45, not 2 components of %42" },
        .{ .last = &.{ op(.VectorTimesMatrix), 43, 80, 51, 54 }, .says = "OpVectorTimesMatrix %80: operand %51 has type %43, not %45" },
        .{ .last = &.{ op(.VectorTimesMatrix), 45, 80, 53, 54 }, .says = "OpVectorTimesMatrix %80: the result type %45 is not 2 components of %42" },
        .{ .last = &.{ op(.MatrixTimesMatrix), 44, 80, 54, 55 }, .says = "OpMatrixTimesMatrix %80: the result type %44 is not 3 columns of %45" },
        .{ .last = &.{ op(.MatrixTimesMatrix), 48, 80, 54, 54 }, .says = "OpMatrixTimesMatrix %80: operand %54 has columns of %45, not 2 components of %42" },
        .{ .last = &.{ op(.MatrixTimesVector), 45, 80, 51, 51 }, .says = "OpMatrixTimesVector %80: operand %51 is not a matrix" },
        .{ .last = &.{ op(.MatrixTimesScalar), 42, 80, 50, 50 }, .says = "OpMatrixTimesScalar %80: operand %50 is not a matrix" },
        .{ .last = &.{ op(.VectorTimesMatrix), 43, 80, 51, 51 }, .says = "OpVectorTimesMatrix %80: operand %51 is not a matrix" },
        .{ .last = &.{ op(.MatrixTimesMatrix), 48, 80, 51, 54 }, .says = "OpMatrixTimesMatrix %80: operand %51 is not a matrix" },
        .{ .last = &.{ op(.MatrixTimesMatrix), 48, 80, 54, 51 }, .says = "OpMatrixTimesMatrix %80: operand %51 is not a matrix" },
    };
    for (cases) |c| {
        const why = (try verdict(a, &(good ++ .{c.last}))) orelse return error.TestUnexpectedResult;
        try testing.expect(std.mem.indexOf(u8, why, c.says) != null);
    }
}

test "image instructions agree with their image types" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lod = @backingInt(spec.ImageOperands.Lod);
    const offset = @backingInt(spec.ImageOperands.ConstOffset);
    // %40 f32, %41 vec2, %42 vec4, %43 a sampled f32 image, %44 its sampled image, %45 sampler, %46 a storage f32 image, %47 i32,
    // %48 ivec2, and a value of each: %50 image, %51 sampler, %52 vec2, %53 f32, %54 ivec2, %55 i32, %56 storage image, %57 vec4.
    const good = [_][]const u32{
        &.{ op(.TypeFloat), 40, 32 },
        &.{ op(.TypeVector), 41, 40, 2 },
        &.{ op(.TypeVector), 42, 40, 4 },
        &.{ op(.TypeImage), 43, 40, 1, 0, 0, 0, 1, 0 },
        &.{ op(.TypeSampledImage), 44, 43 },
        &.{ op(.TypeSampler), 45 },
        &.{ op(.TypeImage), 46, 40, 1, 0, 0, 0, 2, @backingInt(spec.ImageFormat.R32f) },
        &.{ op(.TypeInt), 47, 32, 1 },
        &.{ op(.TypeVector), 48, 47, 2 },
        &.{ op(.FunctionParameter), 43, 50 },
        &.{ op(.FunctionParameter), 45, 51 },
        &.{ op(.FunctionParameter), 41, 52 },
        &.{ op(.FunctionParameter), 40, 53 },
        &.{ op(.FunctionParameter), 48, 54 },
        &.{ op(.FunctionParameter), 47, 55 },
        &.{ op(.FunctionParameter), 46, 56 },
        &.{ op(.FunctionParameter), 42, 57 },
        &.{ op(.SampledImage), 44, 60, 50, 51 },
        &.{ op(.ImageSampleImplicitLod), 42, 61, 60, 52 },
        &.{ op(.ImageSampleExplicitLod), 42, 62, 60, 52, lod | offset, 53, 54 },
        &.{ op(.ImageSampleImplicitLod), 42, 63, 60, 52, offset, 54 },
        &.{ op(.ImageFetch), 42, 64, 50, 54, lod, 55 },
        &.{ op(.ImageRead), 42, 65, 56, 54 },
        &.{ op(.ImageWrite), 56, 54, 57 },
        &.{ op(.ImageQuerySizeLod), 4, 66, 50, 55 },
        &.{ op(.ImageQuerySize), 4, 67, 56 },
    };
    try testing.expectEqual(@as(?[]const u8, null), try verdict(a, &good));
    const cases = [_]struct { last: []const u32, says: []const u8 }{
        .{ .last = &.{ op(.SampledImage), 44, 80, 51, 51 }, .says = "OpSampledImage %80: operand %51 is not an image" },
        .{ .last = &.{ op(.SampledImage), 44, 80, 50, 50 }, .says = "OpSampledImage %80: operand %50 is not a sampler" },
        .{ .last = &.{ op(.SampledImage), 42, 80, 50, 51 }, .says = "OpSampledImage %80: the result type %42 is not the sampled image of %43" },
        .{ .last = &.{ op(.ImageSampleImplicitLod), 42, 80, 50, 52 }, .says = "OpImageSampleImplicitLod %80: operand %50 is not a sampled image" },
        .{ .last = &.{ op(.ImageFetch), 42, 80, 51, 54, lod, 55 }, .says = "OpImageFetch %80: operand %51 is not an image" },
        .{ .last = &.{ op(.ImageFetch), 42, 80, 56, 54, lod, 55 }, .says = "OpImageFetch %80: the image %46 has Sampled 2, not 1" },
        .{ .last = &.{ op(.ImageQuerySize), 42, 80, 56 }, .says = "OpImageQuerySize %80: the result type %42 is not 2 integers" },
        .{ .last = &.{ op(.ImageQuerySizeLod), 4, 80, 50, 53 }, .says = "OpImageQuerySizeLod %80: the level %53 is not an integer" },
        .{ .last = &.{ op(.ImageFetch), 42, 80, 50, 52, lod, 55 }, .says = "OpImageFetch %80: the coordinate %52 is not 2 components of OpTypeInt" },
        .{ .last = &.{ op(.ImageSampleImplicitLod), 42, 80, 60, 54 }, .says = "OpImageSampleImplicitLod %80: the coordinate %54 is not 2 components of OpTypeFloat" },
        .{ .last = &.{ op(.ImageRead), 41, 80, 56, 54 }, .says = "OpImageRead %80: the result type %41 is not 4 components of %40" },
        .{ .last = &.{ op(.ImageWrite), 56, 54, 52 }, .says = "OpImageWrite %56: the texel type %41 is not 4 components of %40" },
        .{ .last = &.{ op(.ImageSampleExplicitLod), 42, 80, 60, 52, lod, 55 }, .says = "OpImageSampleExplicitLod %80: the Lod %55 is not an OpTypeFloat scalar" },
        .{ .last = &.{ op(.ImageFetch), 42, 80, 50, 54, lod, 53 }, .says = "OpImageFetch %80: the Lod %53 is not an OpTypeInt scalar" },
        .{ .last = &.{ op(.ImageSampleImplicitLod), 42, 80, 60, 52, offset, 52 }, .says = "OpImageSampleImplicitLod %80: the ConstOffset %52 is not 2 integers" },
    };
    for (cases) |c| {
        const why = (try verdict(a, &(good ++ .{c.last}))) orelse return error.TestUnexpectedResult;
        try testing.expect(std.mem.indexOf(u8, why, c.says) != null);
    }
}
