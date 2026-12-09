//! The LLVM 3.7 module DXIL is made of, in memory (docs/design/d3d12-backend.md, "Shaders"): the subset of types, constants,
//! globals, functions, instructions and metadata the emitter writes, `write`, which encodes it as LLVM 3.7's `BitcodeWriter` does
//! with relative value ids, and the module `decode.zig` reads back.
//!
//! Value ids: global variables first, then functions, then constants (all at module level), then each function's instructions
//! that produce a value, in block order. Operands are written relative to the id the instruction would get (`InstNum - ValID`),
//! with the operand's type after it when it refers forward; phi operands are signed. Everything is allocated in the arena given
//! to the methods, which the module never frees.
const std = @import("std");
const bitcode = @import("bitcode.zig");

const Allocator = std.mem.Allocator;

/// An index into `Module.types`.
pub const TypeId = u32;

/// A type. Interning makes two equal types one id.
pub const Type = union(enum) {
    void,
    metadata,
    /// `iN`: 1, 8, 32 or 64 bits.
    int: u8,
    /// `float`, 32 bits.
    float,
    /// `half`, 16 bits.
    half,
    pointer: struct { pointee: TypeId, space: u8 },
    array: struct { len: u32, elem: TypeId },
    /// `<len x elem>`: only in resource types' first member, as DXC writes them.
    vector: struct { len: u32, elem: TypeId },
    /// A named struct (not packed); two with one name are one type.
    @"struct": struct { name: []const u8, elems: []const TypeId },
    function: struct { ret: TypeId, params: []const TypeId },

    fn eql(a: Type, b: Type) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .void, .metadata, .float, .half => true,
            .int => |w| w == b.int,
            .pointer => |p| p.pointee == b.pointer.pointee and p.space == b.pointer.space,
            .array => |r| r.len == b.array.len and r.elem == b.array.elem,
            .vector => |r| r.len == b.vector.len and r.elem == b.vector.elem,
            .@"struct" => |s| std.mem.eql(u8, s.name, b.@"struct".name),
            .function => |f| f.ret == b.function.ret and std.mem.eql(TypeId, f.params, b.function.params),
        };
    }
};

/// A value an operand names.
pub const Value = struct {
    kind: Kind,
    index: u32,

    /// Which table `index` is into.
    pub const Kind = enum { global, function, constant, inst };

    /// Constant `i`.
    pub fn constant(i: u32) Value {
        return .{ .kind = .constant, .index = i };
    }

    /// The value of instruction `i` of the function.
    pub fn inst(i: u32) Value {
        return .{ .kind = .inst, .index = i };
    }

    /// Whether two operands name the same value.
    pub fn eql(a: Value, b: Value) bool {
        return a.kind == b.kind and a.index == b.index;
    }
};

/// A module-scope constant.
pub const Constant = struct {
    type: TypeId,
    value: union(enum) {
        /// The bits of an integer, truncated to its width.
        int: u64,
        /// The bits of a `float` or a `half`.
        float: u32,
        undef,
        /// Constant ids of the elements.
        aggregate: []const u32,
    },
};

/// A global variable. `type` is the value type; `ptr_type` is the pointer to it in `space` (3 is group-shared memory). With no
/// `init` it is an external declaration, as DXC writes group-shared variables.
pub const Global = struct {
    name: []const u8,
    type: TypeId,
    ptr_type: TypeId,
    space: u8,
    init: ?u32 = null,
    alignment: u32 = 4,
};

/// The binary operators (`BinaryOperators` codes); the integer and float forms share a code and differ by type.
pub const BinOp = enum(u8) { add = 0, sub = 1, mul = 2, udiv = 3, sdiv = 4, urem = 5, srem = 6, shl = 7, lshr = 8, ashr = 9, @"and" = 10, @"or" = 11, xor = 12 };

/// The name of the struct type an `i32` `cmpxchg` has as its result type, `{ i32, i1 }` in LLVM.
pub const cmpxchg_struct_name = "cmpxchg.i32";

/// The same for an `i64` `cmpxchg`, `{ i64, i1 }`.
pub const cmpxchg_struct_name_i64 = "cmpxchg.i64";

/// The operations of `atomicrmw` (`RMWOperations` codes); the others of LLVM are not used.
pub const RmwOp = enum(u8) { xchg = 0, add = 1, sub = 2, @"and" = 3, @"or" = 5, xor = 6, max = 7, min = 8, umax = 9, umin = 10 };

/// The casts (`CastOpcodes` codes).
pub const CastOp = enum(u8) { trunc = 0, zext = 1, sext = 2, fptoui = 3, fptosi = 4, uitofp = 5, sitofp = 6, fptrunc = 7, fpext = 8 };

/// The comparison predicates (`CmpInst::Predicate`).
pub const Pred = enum(u8) {
    fcmp_oeq = 1,
    fcmp_ogt = 2,
    fcmp_oge = 3,
    fcmp_olt = 4,
    fcmp_ole = 5,
    fcmp_une = 14,
    icmp_eq = 32,
    icmp_ne = 33,
    icmp_ugt = 34,
    icmp_uge = 35,
    icmp_ult = 36,
    icmp_ule = 37,
    icmp_sgt = 38,
    icmp_sge = 39,
    icmp_slt = 40,
    icmp_sle = 41,
};

/// A phi operand: the value coming from predecessor `block`.
pub const Incoming = struct { value: Value, block: u32 };

/// An instruction. `type` is its result type, `void` for one that produces no value.
pub const Inst = struct {
    op: Op,
    type: TypeId,
};

/// What an instruction does.
pub const Op = union(enum) {
    binop: struct { code: BinOp, lhs: Value, rhs: Value },
    cast: struct { code: CastOp, value: Value },
    cmp: struct { pred: Pred, lhs: Value, rhs: Value },
    select: struct { cond: Value, if_true: Value, if_false: Value },
    phi: []const Incoming,
    /// One `elem`; the count is the constant 1.
    alloca: struct { elem: TypeId, count: Value },
    load: Value,
    store: struct { ptr: Value, value: Value },
    /// `atomicrmw` on a group-shared `i32`, sequentially consistent: the value the memory held before.
    atomicrmw: struct { code: RmwOp, ptr: Value, value: Value },
    /// `cmpxchg` on a group-shared `i32`, sequentially consistent both ways: the struct of the value held before and whether it
    /// equalled `cmp` (the instruction's type is a struct of `i32` and `i1`).
    cmpxchg: struct { ptr: Value, cmp: Value, new: Value },
    /// `getelementptr` of `ptr`, whose pointee is `base`.
    gep: struct { base: TypeId, ptr: Value, indices: []const Value },
    /// Member `index` of the struct value `agg`.
    extractvalue: struct { agg: Value, index: u32 },
    /// A call of function `callee`.
    call: struct { callee: u32, args: []const Value },
    br: u32,
    cond_br: struct { cond: Value, then: u32, @"else": u32 },
    ret: ?Value,
    @"unreachable",
};

/// A basic block: instruction indices in order, the last a terminator.
pub const Block = struct { insts: std.ArrayList(u32) = .empty };

/// A function body: its blocks in layout order and its instructions.
pub const Body = struct {
    blocks: std.ArrayList(Block) = .empty,
    insts: std.ArrayList(Inst) = .empty,
};

/// A function: a definition with a body, or a declaration (the `dx.op` functions). `attrs` is 0 or an attribute set's index
/// plus one.
pub const Function = struct {
    name: []const u8,
    type: TypeId,
    ptr_type: TypeId,
    attrs: u32 = 0,
    body: ?*Body = null,
};

/// The function attributes DXIL uses (`ATTR_KIND_*` codes).
pub const Attr = enum(u8) { noduplicate = 12, nounwind = 18, readnone = 20, readonly = 21 };

/// A metadata node: a string, a constant or function (`VALUE`), or a tuple whose operands are metadata ids or null.
pub const Metadata = union(enum) {
    string: []const u8,
    value: Value,
    node: []const ?u32,
};

/// A named metadata node and the metadata ids it lists.
pub const Named = struct { name: []const u8, nodes: []const u32 };

/// DXIL's target triple.
pub const triple = "dxil-ms-dx";
/// DXIL's data layout.
pub const datalayout = "e-m:e-p:32:32-i1:32-i8:32-i16:32-i32:32-i64:64-f16:32-f32:32-f64:64-n8:16:32:64";
/// DXIL's data layout with native 16-bit types (`UseNativeLowPrecision`), where `i8`, `i16` and `half` keep their own sizes.
pub const datalayout_16bit = "e-m:e-p:32:32-i1:32-i8:8-i16:16-i32:32-i64:64-f16:16-f32:32-f64:64-n8:16:32:64";

/// The data layout of `m`: the 16-bit one when it uses native 16-bit types.
pub fn dataLayoutOf(m: *const Module) []const u8 {
    return if (m.native_16bit) datalayout_16bit else datalayout;
}

/// The alignment in bytes of a value of type `t` in memory (a scalar, or an array of them): 2 for `half`, 8 for `i64`, else 4.
pub fn alignOf(m: *const Module, t: TypeId) u32 {
    return switch (m.types.items[t]) {
        .half => 2,
        .int => |bits| if (bits == 64) 8 else 4,
        .array => |r| alignOf(m, r.elem),
        else => 4,
    };
}

const ConstKey = struct { type: TypeId, tag: u8, bits: u64 };

/// A module being built, or read by `decode.zig`.
pub const Module = struct {
    types: std.ArrayList(Type) = .empty,
    globals: std.ArrayList(Global) = .empty,
    functions: std.ArrayList(Function) = .empty,
    constants: std.ArrayList(Constant) = .empty,
    metadata: std.ArrayList(Metadata) = .empty,
    named: std.ArrayList(Named) = .empty,
    attr_sets: std.ArrayList([]const Attr) = .empty,
    const_map: std.AutoHashMapUnmanaged(ConstKey, u32) = .empty,
    /// Whether the module uses native 16-bit types (`UseNativeLowPrecision`), which `dataLayoutOf` follows; `usesHalf` says
    /// whether it should.
    native_16bit: bool = false,

    /// The id of `t`, added when new.
    pub fn intern(m: *Module, a: Allocator, t: Type) Allocator.Error!TypeId {
        for (m.types.items, 0..) |have, i| if (have.eql(t)) return @intCast(i);
        var copy = t;
        switch (t) {
            .function => |f| copy.function.params = try a.dupe(TypeId, f.params),
            .@"struct" => |st| copy.@"struct" = .{ .name = try a.dupe(u8, st.name), .elems = try a.dupe(TypeId, st.elems) },
            else => {},
        }
        try m.types.append(a, copy);
        return @intCast(m.types.items.len - 1);
    }

    /// `iN`.
    pub fn int(m: *Module, a: Allocator, bits: u8) Allocator.Error!TypeId {
        return m.intern(a, .{ .int = bits });
    }

    /// Whether `t` is `iN`.
    pub fn isInt(m: *const Module, t: TypeId, bits: u8) bool {
        return m.types.items[t] == .int and m.types.items[t].int == bits;
    }

    fn internConst(m: *Module, a: Allocator, key: ConstKey, c: Constant) Allocator.Error!Value {
        const slot = try m.const_map.getOrPut(a, key);
        if (!slot.found_existing) {
            slot.value_ptr.* = @intCast(m.constants.items.len);
            try m.constants.append(a, c);
        }
        return Value.constant(slot.value_ptr.*);
    }

    /// The integer constant of type `t` (an `iN`) with the low bits of `v`.
    pub fn constInt(m: *Module, a: Allocator, t: TypeId, v: u64) Allocator.Error!Value {
        const bits = m.types.items[t].int;
        const masked = if (bits == 64) v else v & ((@as(u64, 1) << @intCast(bits)) - 1);
        return m.internConst(a, .{ .type = t, .tag = 0, .bits = masked }, .{ .type = t, .value = .{ .int = masked } });
    }

    /// The `float` constant with bits `bits`.
    pub fn constFloat(m: *Module, a: Allocator, bits: u32) Allocator.Error!Value {
        const t = try m.intern(a, .float);
        return m.internConst(a, .{ .type = t, .tag = 1, .bits = bits }, .{ .type = t, .value = .{ .float = bits } });
    }

    /// The `half` constant with bits `bits`.
    pub fn constHalf(m: *Module, a: Allocator, bits: u16) Allocator.Error!Value {
        const t = try m.intern(a, .half);
        return m.internConst(a, .{ .type = t, .tag = 1, .bits = bits }, .{ .type = t, .value = .{ .float = bits } });
    }

    /// `undef` of type `t`.
    pub fn undef(m: *Module, a: Allocator, t: TypeId) Allocator.Error!Value {
        return m.internConst(a, .{ .type = t, .tag = 2, .bits = 0 }, .{ .type = t, .value = .undef });
    }

    /// An array constant of type `t` from constant ids `elems`; never interned.
    pub fn constAggregate(m: *Module, a: Allocator, t: TypeId, elems: []const u32) Allocator.Error!Value {
        try m.constants.append(a, .{ .type = t, .value = .{ .aggregate = try a.dupe(u32, elems) } });
        return Value.constant(@intCast(m.constants.items.len - 1));
    }

    /// The id of metadata `node`, added (its operands copied) when new: like LLVM, a module holds each string, constant and
    /// tuple once.
    pub fn md(m: *Module, a: Allocator, node: Metadata) Allocator.Error!u32 {
        for (m.metadata.items, 0..) |have, i| {
            if (std.meta.activeTag(have) != std.meta.activeTag(node)) continue;
            const same = switch (node) {
                .string => |s| std.mem.eql(u8, s, have.string),
                .value => |v| v.eql(have.value),
                .node => |elems| std.mem.eql(?u32, elems, have.node),
            };
            if (same) return @intCast(i);
        }
        try m.metadata.append(a, switch (node) {
            .node => |elems| .{ .node = try a.dupe(?u32, elems) },
            else => node,
        });
        return @intCast(m.metadata.items.len - 1);
    }

    /// Adds a named node listing metadata ids `nodes` (copied).
    pub fn namedNode(m: *Module, a: Allocator, name: []const u8, nodes: []const u32) Allocator.Error!void {
        try m.named.append(a, .{ .name = name, .nodes = try a.dupe(u32, nodes) });
    }

    /// The type of value `v` of function `f` (null outside a function body).
    pub fn typeOf(m: *const Module, body: ?*const Body, v: Value) TypeId {
        return switch (v.kind) {
            .global => m.globals.items[v.index].ptr_type,
            .function => m.functions.items[v.index].ptr_type,
            .constant => m.constants.items[v.index].type,
            .inst => body.?.insts.items[v.index].type,
        };
    }

    /// Whether an instruction of a function body makes or takes a `half`, as DXC's validator counts low precision: its result,
    /// a store's value, a comparison's or cast's operand, or a callee's parameters or result hold one. A `half` constant no
    /// instruction uses does not count.
    pub fn usesHalf(m: *const Module) bool {
        for (m.functions.items) |f| {
            const body = f.body orelse continue;
            for (body.blocks.items) |b| for (b.insts.items) |i| {
                const in = body.insts.items[i];
                const operand: ?TypeId = switch (in.op) {
                    .store => |x| m.typeOf(body, x.value),
                    .cmp => |x| m.typeOf(body, x.lhs),
                    .cast => |x| m.typeOf(body, x.value),
                    .call => |x| m.functions.items[x.callee].type,
                    else => null,
                };
                if (m.holdsHalf(in.type) or (operand != null and m.holdsHalf(operand.?))) return true;
            };
        }
        return false;
    }

    /// Whether an instruction of a function body makes or takes an `i64`, as DXC's validator counts 64-bit integer operations: its
    /// result, a store's value, a comparison's or cast's operand, or a callee's parameters or result hold one. An `i64` constant
    /// no instruction uses does not count.
    pub fn usesInt64(m: *const Module) bool {
        for (m.functions.items) |f| {
            const body = f.body orelse continue;
            for (body.blocks.items) |b| for (b.insts.items) |i| {
                const in = body.insts.items[i];
                const operand: ?TypeId = switch (in.op) {
                    .store => |x| m.typeOf(body, x.value),
                    .cmp => |x| m.typeOf(body, x.lhs),
                    .cast => |x| m.typeOf(body, x.value),
                    .call => |x| m.functions.items[x.callee].type,
                    else => null,
                };
                if (m.holdsInt64(in.type) or (operand != null and m.holdsInt64(operand.?))) return true;
            };
        }
        return false;
    }

    /// Whether type `t` is `i64` or is made of one: an array, vector, pointer, struct or function type with one inside.
    fn holdsInt64(m: *const Module, t: TypeId) bool {
        return switch (m.types.items[t]) {
            .int => |bits| bits == 64,
            .array => |r| m.holdsInt64(r.elem),
            .vector => |r| m.holdsInt64(r.elem),
            .pointer => |p| m.holdsInt64(p.pointee),
            .@"struct" => |st| for (st.elems) |e| {
                if (m.holdsInt64(e)) break true;
            } else false,
            .function => |f| blk: {
                if (m.holdsInt64(f.ret)) break :blk true;
                for (f.params) |q| if (m.holdsInt64(q)) break :blk true;
                break :blk false;
            },
            else => false,
        };
    }

    /// Whether type `t` is `half` or is made of one: an array, vector, pointer, struct or function type with one inside.
    fn holdsHalf(m: *const Module, t: TypeId) bool {
        return switch (m.types.items[t]) {
            .half => true,
            .array => |r| m.holdsHalf(r.elem),
            .vector => |r| m.holdsHalf(r.elem),
            .pointer => |p| m.holdsHalf(p.pointee),
            .@"struct" => |st| for (st.elems) |e| {
                if (m.holdsHalf(e)) break true;
            } else false,
            .function => |f| m.holdsHalf(f.ret) or for (f.params) |p| {
                if (m.holdsHalf(p)) break true;
            } else false,
            .void, .metadata, .int, .float => false,
        };
    }

    /// Whether `t` is `void`.
    pub fn isVoid(m: *const Module, t: TypeId) bool {
        return m.types.items[t] == .void;
    }
};

/// Block ids and record codes (LLVM 3.7 `LLVMBitCodes.h`).
pub const ids = struct {
    pub const module_block = 8;
    pub const paramattr_block = 9;
    pub const paramattr_group_block = 10;
    pub const constants_block = 11;
    pub const function_block = 12;
    pub const value_symtab_block = 14;
    pub const metadata_block = 15;
    pub const type_block = 17;

    pub const module_version = 1;
    pub const module_triple = 2;
    pub const module_datalayout = 3;
    pub const module_globalvar = 7;
    pub const module_function = 8;

    pub const paramattr_grp_entry = 3;
    pub const paramattr_entry = 2;

    pub const type_numentry = 1;
    pub const type_void = 2;
    pub const type_float = 3;
    pub const type_half = 10;
    pub const type_integer = 7;
    pub const type_pointer = 8;
    pub const type_array = 11;
    pub const type_vector = 12;
    pub const type_struct_name = 19;
    pub const type_struct_named = 20;
    pub const type_metadata = 16;
    pub const type_function = 21;

    pub const cst_settype = 1;
    pub const cst_undef = 3;
    pub const cst_integer = 4;
    pub const cst_float = 6;
    pub const cst_aggregate = 7;

    pub const md_string = 1;
    pub const md_value = 2;
    pub const md_node = 3;
    pub const md_name = 4;
    pub const md_named_node = 10;

    pub const vst_entry = 1;

    pub const inst_declareblocks = 1;
    pub const inst_binop = 2;
    pub const inst_cast = 3;
    pub const inst_ret = 10;
    pub const inst_br = 11;
    pub const inst_unreachable = 15;
    pub const inst_phi = 16;
    pub const inst_alloca = 19;
    pub const inst_load = 20;
    pub const inst_cmp2 = 28;
    pub const inst_extractval = 26;
    pub const inst_vselect = 29;
    pub const inst_call = 34;
    pub const inst_gep = 43;
    pub const inst_store = 44;
    pub const inst_atomicrmw = 38;
    pub const inst_cmpxchg = 46;

    /// The ordering `seq_cst` and the scope `crossthread` of an atomic instruction's records.
    pub const ordering_seq_cst = 6;
    pub const scope_cross_thread = 1;

    /// The call record's flags: the explicit function type bit (`CALL_EXPLICIT_TYPE`), C calling convention, no tail call.
    pub const call_explicit_type = 1 << 15;
    /// An alloca's alignment record carries the explicit type bit.
    pub const alloca_explicit_type = 1 << 6;
};

/// `log2(alignment) + 1`, the alignment fields' encoding (0 is none).
pub fn alignCode(alignment: u32) u64 {
    if (alignment == 0) return 0;
    return std.math.log2_int(u32, alignment) + 1;
}

/// The sign-folded form of `v` (LLVM's `emitSignedInt64ToBitcode`): twice its magnitude, plus one when negative.
pub fn signedVbr(v: i64) u64 {
    return if (v >= 0) @as(u64, @intCast(v)) << 1 else (@as(u64, @bitCast(-%v)) << 1) | 1;
}

/// The value `signedVbr` folded.
pub fn unsignedVbr(v: u64) i64 {
    const mag: i64 = @bitCast(v >> 1);
    if (v == 1) return std.math.minInt(i64);
    return if (v & 1 == 0) mag else -%mag;
}

/// The value of `c` sign-extended from its width, as LLVM writes integer constants.
fn sext(m: *const Module, c: Constant) i64 {
    const bits = m.types.items[c.type].int;
    if (bits == 64) return @bitCast(c.value.int);
    const shift: u6 = @intCast(64 - @as(u32, bits));
    return @as(i64, @bitCast(c.value.int << shift)) >> shift;
}

/// Encodes `m` as a bitcode stream, owned by the caller.
pub fn write(gpa: Allocator, m: *const Module) Allocator.Error![]u8 {
    var w: bitcode.Writer = .init(gpa);
    defer w.deinit();
    var ops: std.ArrayList(u64) = .empty;
    defer ops.deinit(gpa);
    const rec = struct {
        fn put(wr: *bitcode.Writer, code: u32, values: []const u64) Allocator.Error!void {
            try wr.writeRecord(.{ .code = code, .ops = values });
        }
    }.put;

    try w.enterBlock(ids.module_block, 3);
    try rec(&w, ids.module_version, &.{1});

    if (m.attr_sets.items.len != 0) {
        try w.enterBlock(ids.paramattr_group_block, 3);
        for (m.attr_sets.items, 1..) |set, gid| {
            ops.clearRetainingCapacity();
            try ops.appendSlice(gpa, &.{ gid, 0xffff_ffff });
            for (set) |at| try ops.appendSlice(gpa, &.{ 0, @backingInt(at) });
            try rec(&w, ids.paramattr_grp_entry, ops.items);
        }
        try w.endBlock();
        try w.enterBlock(ids.paramattr_block, 3);
        for (1..m.attr_sets.items.len + 1) |gid| try rec(&w, ids.paramattr_entry, &.{gid});
        try w.endBlock();
    }

    try w.enterBlock(ids.type_block, 4);
    try rec(&w, ids.type_numentry, &.{m.types.items.len});
    for (m.types.items) |t| switch (t) {
        .void => try rec(&w, ids.type_void, &.{}),
        .metadata => try rec(&w, ids.type_metadata, &.{}),
        .float => try rec(&w, ids.type_float, &.{}),
        .half => try rec(&w, ids.type_half, &.{}),
        .int => |bits| try rec(&w, ids.type_integer, &.{bits}),
        .pointer => |p| try rec(&w, ids.type_pointer, &.{ p.pointee, p.space }),
        .array => |r| try rec(&w, ids.type_array, &.{ r.len, r.elem }),
        .vector => |r| try rec(&w, ids.type_vector, &.{ r.len, r.elem }),
        .@"struct" => |st| {
            try writeText(gpa, &w, &ops, ids.type_struct_name, &.{}, st.name);
            ops.clearRetainingCapacity();
            try ops.append(gpa, 0);
            for (st.elems) |e| try ops.append(gpa, e);
            try rec(&w, ids.type_struct_named, ops.items);
        },
        .function => |f| {
            ops.clearRetainingCapacity();
            try ops.appendSlice(gpa, &.{ 0, f.ret });
            for (f.params) |p| try ops.append(gpa, p);
            try rec(&w, ids.type_function, ops.items);
        },
    };
    try w.endBlock();

    try writeText(gpa, &w, &ops, ids.module_triple, &.{}, triple);
    try writeText(gpa, &w, &ops, ids.module_datalayout, &.{}, dataLayoutOf(m));

    const n_globals: u32 = @intCast(m.globals.items.len);
    const n_functions: u32 = @intCast(m.functions.items.len);
    const first_constant = n_globals + n_functions;
    for (m.globals.items) |g| {
        const init: u64 = if (g.init) |c| first_constant + c + 1 else 0;
        // Explicit type (bit 1) and the address space from bit 2; external linkage when there is no initializer, else internal.
        try rec(&w, ids.module_globalvar, &.{ g.type, 2 | @as(u64, g.space) << 2, init, if (g.init == null) 0 else 3, alignCode(g.alignment), 0 });
    }
    for (m.functions.items) |f| {
        const proto: u64 = if (f.body == null) 1 else 0;
        try rec(&w, ids.module_function, &.{ f.type, 0, proto, 0, f.attrs, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
    }

    if (m.constants.items.len != 0) {
        try w.enterBlock(ids.constants_block, 4);
        var cur: ?TypeId = null;
        for (m.constants.items) |c| {
            if (cur != c.type) {
                try rec(&w, ids.cst_settype, &.{c.type});
                cur = c.type;
            }
            switch (c.value) {
                .int => try rec(&w, ids.cst_integer, &.{signedVbr(sext(m, c))}),
                .float => |bits| try rec(&w, ids.cst_float, &.{bits}),
                .undef => try rec(&w, ids.cst_undef, &.{}),
                .aggregate => |elems| {
                    ops.clearRetainingCapacity();
                    for (elems) |e| try ops.append(gpa, first_constant + e);
                    try rec(&w, ids.cst_aggregate, ops.items);
                },
            }
        }
        try w.endBlock();
    }

    if (m.metadata.items.len != 0 or m.named.items.len != 0) {
        try w.enterBlock(ids.metadata_block, 3);
        for (m.metadata.items) |node| switch (node) {
            .string => |s| try writeText(gpa, &w, &ops, ids.md_string, &.{}, s),
            .value => |v| try rec(&w, ids.md_value, &.{ m.typeOf(null, v), valueId(m, &.{}, v) }),
            .node => |elems| {
                ops.clearRetainingCapacity();
                for (elems) |e| try ops.append(gpa, if (e) |id| id + 1 else 0);
                try rec(&w, ids.md_node, ops.items);
            },
        };
        for (m.named.items) |n| {
            try writeText(gpa, &w, &ops, ids.md_name, &.{}, n.name);
            ops.clearRetainingCapacity();
            for (n.nodes) |id| try ops.append(gpa, id);
            try rec(&w, ids.md_named_node, ops.items);
        }
        try w.endBlock();
    }

    try w.enterBlock(ids.value_symtab_block, 4);
    for (m.globals.items, 0..) |g, i| try writeText(gpa, &w, &ops, ids.vst_entry, &.{i}, g.name);
    for (m.functions.items, n_globals..) |f, i| try writeText(gpa, &w, &ops, ids.vst_entry, &.{i}, f.name);
    try w.endBlock();

    for (m.functions.items) |f| if (f.body) |body| try writeBody(gpa, &w, &ops, m, body, first_constant + @as(u32, @intCast(m.constants.items.len)));

    try w.endBlock();
    return w.finish();
}

/// A record of `prefix` then the bytes of `text`.
fn writeText(gpa: Allocator, w: *bitcode.Writer, ops: *std.ArrayList(u64), code: u32, prefix: []const u64, text: []const u8) Allocator.Error!void {
    ops.clearRetainingCapacity();
    try ops.appendSlice(gpa, prefix);
    for (text) |c| try ops.append(gpa, c);
    try w.writeRecord(.{ .code = code, .ops = ops.items });
}

/// The absolute id of `v`, an instruction's being its entry in `numbers` (`numberInsts`; empty at module level, where no
/// instruction is in scope).
fn valueId(m: *const Module, numbers: []const u32, v: Value) u32 {
    const n_globals: u32 = @intCast(m.globals.items.len);
    const n_functions: u32 = @intCast(m.functions.items.len);
    return switch (v.kind) {
        .global => v.index,
        .function => n_globals + v.index,
        .constant => n_globals + n_functions + v.index,
        .inst => numbers[v.index],
    };
}

/// The value id of every instruction of `body` that produces a value (its index when it does not), from `first`.
pub fn numberInsts(gpa: Allocator, m: *const Module, body: *const Body, first: u32) Allocator.Error![]u32 {
    const out = try gpa.alloc(u32, body.insts.items.len);
    @memset(out, std.math.maxInt(u32));
    var next = first;
    for (body.blocks.items) |b| for (b.insts.items) |i| {
        if (m.isVoid(body.insts.items[i].type)) continue;
        out[i] = next;
        next += 1;
    };
    return out;
}

fn writeBody(gpa: Allocator, w: *bitcode.Writer, ops: *std.ArrayList(u64), m: *const Module, body: *const Body, first: u32) Allocator.Error!void {
    const numbers = try numberInsts(gpa, m, body, first);
    defer gpa.free(numbers);
    const Ctx = struct {
        m: *const Module,
        body: *const Body,
        numbers: []const u32,
        gpa: Allocator,
        ops: *std.ArrayList(u64),
        next: u32,

        fn id(c: @This(), v: Value) u32 {
            return valueId(c.m, c.numbers, v);
        }
        /// The operand relative to the next id, then its type when it refers forward.
        fn valueAndType(c: @This(), v: Value) Allocator.Error!void {
            const abs = c.id(v);
            try c.ops.append(c.gpa, @as(u32, c.next -% abs));
            if (abs >= c.next) try c.ops.append(c.gpa, c.m.typeOf(c.body, v));
        }
        fn value(c: @This(), v: Value) Allocator.Error!void {
            try c.ops.append(c.gpa, @as(u32, c.next -% c.id(v)));
        }
        fn raw(c: @This(), v: u64) Allocator.Error!void {
            try c.ops.append(c.gpa, v);
        }
    };
    try w.enterBlock(ids.function_block, 4);
    try w.writeRecord(.{ .code = ids.inst_declareblocks, .ops = &.{body.blocks.items.len} });
    var c: Ctx = .{ .m = m, .body = body, .numbers = numbers, .gpa = gpa, .ops = ops, .next = first };
    for (body.blocks.items) |b| for (b.insts.items) |i| {
        const in = body.insts.items[i];
        ops.clearRetainingCapacity();
        const code: u32 = switch (in.op) {
            .binop => |x| blk: {
                try c.valueAndType(x.lhs);
                try c.value(x.rhs);
                try c.raw(@backingInt(x.code));
                break :blk ids.inst_binop;
            },
            .cast => |x| blk: {
                try c.valueAndType(x.value);
                try c.raw(in.type);
                try c.raw(@backingInt(x.code));
                break :blk ids.inst_cast;
            },
            .cmp => |x| blk: {
                try c.valueAndType(x.lhs);
                try c.value(x.rhs);
                try c.raw(@backingInt(x.pred));
                break :blk ids.inst_cmp2;
            },
            .select => |x| blk: {
                try c.valueAndType(x.if_true);
                try c.value(x.if_false);
                try c.valueAndType(x.cond);
                break :blk ids.inst_vselect;
            },
            .phi => |incoming| blk: {
                try c.raw(in.type);
                for (incoming) |e| {
                    try c.raw(signedVbr(@as(i64, c.next) - @as(i64, c.id(e.value))));
                    try c.raw(e.block);
                }
                break :blk ids.inst_phi;
            },
            .alloca => |x| blk: {
                try c.raw(x.elem);
                try c.raw(m.typeOf(body, x.count));
                try c.raw(c.id(x.count));
                try c.raw(alignCode(alignOf(m, x.elem)) | ids.alloca_explicit_type);
                break :blk ids.inst_alloca;
            },
            .load => |p| blk: {
                try c.valueAndType(p);
                try c.raw(in.type);
                try c.raw(alignCode(alignOf(m, in.type)));
                try c.raw(0);
                break :blk ids.inst_load;
            },
            .store => |x| blk: {
                try c.valueAndType(x.ptr);
                try c.valueAndType(x.value);
                try c.raw(alignCode(alignOf(m, m.typeOf(body, x.value))));
                try c.raw(0);
                break :blk ids.inst_store;
            },
            .atomicrmw => |x| blk: {
                try c.valueAndType(x.ptr);
                try c.value(x.value);
                try c.raw(@backingInt(x.code));
                try c.raw(0);
                try c.raw(ids.ordering_seq_cst);
                try c.raw(ids.scope_cross_thread);
                break :blk ids.inst_atomicrmw;
            },
            .cmpxchg => |x| blk: {
                try c.valueAndType(x.ptr);
                try c.valueAndType(x.cmp);
                try c.value(x.new);
                try c.raw(0);
                try c.raw(ids.ordering_seq_cst);
                try c.raw(ids.scope_cross_thread);
                try c.raw(ids.ordering_seq_cst);
                try c.raw(0);
                break :blk ids.inst_cmpxchg;
            },
            .gep => |x| blk: {
                try c.raw(0);
                try c.raw(x.base);
                try c.valueAndType(x.ptr);
                for (x.indices) |idx| try c.valueAndType(idx);
                break :blk ids.inst_gep;
            },
            .extractvalue => |x| blk: {
                try c.valueAndType(x.agg);
                try c.raw(x.index);
                break :blk ids.inst_extractval;
            },
            .call => |x| blk: {
                const f = m.functions.items[x.callee];
                try c.raw(0);
                try c.raw(ids.call_explicit_type);
                try c.raw(f.type);
                try c.valueAndType(.{ .kind = .function, .index = x.callee });
                for (x.args) |a| try c.value(a);
                break :blk ids.inst_call;
            },
            .br => |target| blk: {
                try c.raw(target);
                break :blk ids.inst_br;
            },
            .cond_br => |x| blk: {
                try c.raw(x.then);
                try c.raw(x.@"else");
                try c.value(x.cond);
                break :blk ids.inst_br;
            },
            .ret => |v| blk: {
                if (v) |value| try c.valueAndType(value);
                break :blk ids.inst_ret;
            },
            .@"unreachable" => ids.inst_unreachable,
        };
        try w.writeRecord(.{ .code = code, .ops = ops.items });
        if (!m.isVoid(in.type)) c.next += 1;
    };
    try w.endBlock();
}

const testing = std.testing;

test "types and constants intern, integers keep their width's bits, and value types are their tables'" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Module = .{};
    const i32_t = try m.int(a, 32);
    try testing.expectEqual(i32_t, try m.int(a, 32));
    const f = try m.intern(a, .{ .function = .{ .ret = i32_t, .params = &.{ i32_t, i32_t } } });
    try testing.expectEqual(f, try m.intern(a, .{ .function = .{ .ret = i32_t, .params = &.{ i32_t, i32_t } } }));
    try testing.expect(f != try m.intern(a, .{ .function = .{ .ret = i32_t, .params = &.{i32_t} } }));
    const minus_one = try m.constInt(a, i32_t, std.math.maxInt(u64));
    try testing.expectEqual(@as(u64, 0xffff_ffff), m.constants.items[minus_one.index].value.int);
    try testing.expectEqual(minus_one, try m.constInt(a, i32_t, 0xffff_ffff));
    try testing.expectEqual(@as(i64, -1), sext(&m, m.constants.items[minus_one.index]));
    try testing.expect(!(try m.constFloat(a, 0)).eql(try m.constInt(a, i32_t, 0)));
    try testing.expectEqual(i32_t, m.typeOf(null, minus_one));
    try testing.expect(!m.isInt(i32_t, 1));
}

test "half: its constants intern apart from float's; an instruction that makes or takes one uses native 16-bit types" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Module = .{};
    const one = try m.constFloat(a, @bitCast(@as(f32, 1)));
    const h = try m.constHalf(a, @bitCast(@as(f16, 1)));
    try testing.expect(!h.eql(one));
    try testing.expectEqual(h, try m.constHalf(a, 0x3c00));
    const half_t = m.typeOf(null, h);
    const float_t = m.typeOf(null, one);
    try testing.expect(m.types.items[half_t] == .half);
    try testing.expectEqual(@as(u32, 2), alignOf(&m, try m.intern(a, .{ .array = .{ .len = 3, .elem = half_t } })));
    try testing.expectEqual(@as(u32, 4), alignOf(&m, float_t));
    try testing.expectEqualStrings(datalayout, dataLayoutOf(&m));
    m.native_16bit = true;
    try testing.expectEqualStrings(datalayout_16bit, dataLayoutOf(&m));

    // A body of one instruction, `op` of type `t`: whether the module uses half.
    const void_t = try m.intern(a, .void);
    const i32_t = try m.int(a, 32);
    const Probe = struct {
        fn uses(mod: *Module, al: Allocator, op: Op, t: TypeId) !bool {
            const body = try al.create(Body);
            body.* = .{};
            try body.insts.append(al, .{ .op = op, .type = t });
            try body.blocks.append(al, .{});
            try body.blocks.items[0].insts.append(al, 0);
            mod.functions.items[0].body = body;
            return mod.usesHalf();
        }
    };
    const fn_t = try m.intern(a, .{ .function = .{ .ret = void_t, .params = &.{} } });
    try m.functions.append(a, .{ .name = "main", .type = fn_t, .ptr_type = try m.intern(a, .{ .pointer = .{ .pointee = fn_t, .space = 0 } }) });
    // A half constant alone is no use of it.
    try testing.expect(!m.usesHalf());
    try testing.expect(try Probe.uses(&m, a, .{ .binop = .{ .code = .add, .lhs = h, .rhs = h } }, half_t));
    try testing.expect(!try Probe.uses(&m, a, .{ .binop = .{ .code = .add, .lhs = one, .rhs = one } }, float_t));
    try testing.expect(try Probe.uses(&m, a, .{ .cast = .{ .code = .fpext, .value = h } }, float_t));
    try testing.expect(try Probe.uses(&m, a, .{ .cmp = .{ .pred = .fcmp_oeq, .lhs = h, .rhs = h } }, try m.int(a, 1)));
    const ptr_t = try m.intern(a, .{ .pointer = .{ .pointee = half_t, .space = 0 } });
    try testing.expect(try Probe.uses(&m, a, .{ .store = .{ .ptr = try m.undef(a, ptr_t), .value = h } }, void_t));
    const vec_t = try m.intern(a, .{ .vector = .{ .len = 2, .elem = half_t } });
    try testing.expect(try Probe.uses(&m, a, .{ .alloca = .{ .elem = vec_t, .count = try m.constInt(a, i32_t, 1) } }, try m.intern(a, .{ .pointer = .{ .pointee = vec_t, .space = 0 } })));
    // A call of a function taking a half, which returns nothing.
    const store_t = try m.intern(a, .{ .function = .{ .ret = void_t, .params = &.{ i32_t, half_t } } });
    try m.functions.append(a, .{ .name = "dx.op.store", .type = store_t, .ptr_type = try m.intern(a, .{ .pointer = .{ .pointee = store_t, .space = 0 } }) });
    try testing.expect(try Probe.uses(&m, a, .{ .call = .{ .callee = 1, .args = &.{ try m.constInt(a, i32_t, 0), h } } }, void_t));
    // One returning a struct with a half in it.
    const res_t = try m.intern(a, .{ .@"struct" = .{ .name = "R", .elems = &.{ i32_t, half_t } } });
    const load_t = try m.intern(a, .{ .function = .{ .ret = res_t, .params = &.{i32_t} } });
    try m.functions.append(a, .{ .name = "dx.op.load", .type = load_t, .ptr_type = try m.intern(a, .{ .pointer = .{ .pointee = load_t, .space = 0 } }) });
    try testing.expect(try Probe.uses(&m, a, .{ .call = .{ .callee = 2, .args = &.{try m.constInt(a, i32_t, 0)} } }, res_t));
    const array_t = try m.intern(a, .{ .array = .{ .len = 2, .elem = half_t } });
    try testing.expect(try Probe.uses(&m, a, .{ .load = try m.undef(a, try m.intern(a, .{ .pointer = .{ .pointee = array_t, .space = 0 } })) }, array_t));
    try testing.expect(!try Probe.uses(&m, a, .{ .ret = null }, void_t));
}

test "signed VBR folding is LLVM's both ways" {
    for ([_]i64{ 0, 1, -1, 41, -41, std.math.maxInt(i32), std.math.minInt(i32), std.math.maxInt(i64), std.math.minInt(i64) + 1, std.math.minInt(i64) }) |v| try testing.expectEqual(v, unsignedVbr(signedVbr(v)));
    try testing.expectEqual(@as(u64, 3), signedVbr(-1));
    // The most negative `i64` folds to a 1: its magnitude, twice, wraps to 0.
    try testing.expectEqual(@as(u64, 1), signedVbr(std.math.minInt(i64)));
    try testing.expectEqual(@as(u64, 186), signedVbr(93));
    try testing.expectEqual(@as(u64, 0), alignCode(0));
    try testing.expectEqual(@as(u64, 3), alignCode(4));
}
