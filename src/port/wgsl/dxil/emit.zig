//! The DXIL emitter (docs/design/d3d12-backend.md, "Shaders"): one container per entry point, shader model 6.0, from the verified
//! IR after `workgroup_init.zeroWorkgroup`.
//!
//! - Everything is scalar: an IR value is the flat list of its scalars (vectors by component, matrices column by column, arrays
//!   by element, structs by member), each one LLVM value; a `bool` is `i1`.
//! - Every call is inlined into the entry function, which DXIL requires of shader models below 6.3 (no user function survives).
//! - Locals and private variables become SSA values while the walk writes the blocks (Braun et al.'s construction: a block is
//!   sealed once its predecessors are known, which structured control flow makes immediate), unless their type holds an array:
//!   such a variable is memory, one `alloca` per leaf (a scalar position path through the structs, with every array, vector and
//!   matrix level folded into one index), and so is every workgroup variable (one group-shared global per leaf).
//! - Structured control flow becomes blocks: an `if` branches to its arms and a merge block, a loop has a header (its body's first
//!   block), a continue block and a merge block; `break`, `continue` and `return` branch to the innermost of those. Code no
//!   branch reaches is not written.
//! - Inputs and outputs are loaded and stored through `dx.op.loadInput` and `dx.op.storeOutput` with one signature element per
//!   IO, a row each; compute built-ins and `sample_index` and `sample_mask` inputs are `dx.op` calls of their own.
//! - Resources, textures, `arrayLength` and `num_workgroups` (which needs a root constant) are DXIL X3's; reaching one fails
//!   with `error.Unsupported`.
const std = @import("std");
const ir = @import("../ir.zig");
const interface = @import("../interface.zig");
const types = @import("../types.zig");
const value = @import("../value.zig");
const workgroup_init = @import("../workgroup_init.zig");
const llvm = @import("llvm.zig");
const container = @import("container.zig");
const signature = @import("signature.zig");

const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const InstId = ir.InstId;
const Value = llvm.Value;
const Element = signature.Element;

/// Emission options.
pub const Options = struct {
    /// A module without entry points is emitted as one container whose entry point `main` inlines every function no other
    /// function calls, with zero arguments: a pixel shader when one of them discards or takes derivatives, else a 1x1x1 compute
    /// shader. That is how the lowering cases without an entry point reach the validator.
    every_function: bool = false,
};

/// One entry point's container.
pub const Entry = struct {
    name: []const u8,
    stage: ir.Stage,
    /// The signed DXBC container.
    bytes: []const u8,
};

/// The containers of a module, one per entry point in the module's order.
pub const Output = struct { entries: []const Entry };

/// What `emit` can fail with.
pub const Error = error{
    OutOfMemory,
    /// The module reaches a resource, a texture, `arrayLength` or `num_workgroups` (DXIL X3).
    Unsupported,
    /// A compute entry point's workgroup size is beyond D3D12's limits (`max_workgroup`), which no D3D12 device lifts. WebGPU's
    /// own limits are lower, so such a pipeline fails its creation on every device anyway.
    WorkgroupTooLarge,
};

/// D3D12's workgroup limits: X, Y and Z (`D3D12_CS_THREAD_GROUP_MAX_X`, `_Y`, `_Z`), and their product
/// (`D3D12_CS_THREAD_GROUP_MAX_THREADS_PER_GROUP`).
pub const max_workgroup = struct {
    pub const size = [3]u32{ 1024, 1024, 64 };
    pub const invocations = 1024;
};

/// The DXIL versions the emitter writes: shader model 6.0, DXIL 1.0, and the validator version DXC 1.10.2611 declares, which
/// fixes `PSV0`'s layout.
const shader_model: container.Version = .{ .major = 6, .minor = 0 };
const valver: container.Version = .{ .major = 1, .minor = 10 };

/// Emits every entry point of `module`, which must pass `ir_verify`. Everything is allocated in `arena`.
pub fn emit(arena: Allocator, module: *const ir.Module, opts: Options) Error!Output {
    const m = try workgroup_init.zeroWorkgroup(arena, module.*);
    var entries: std.ArrayList(Entry) = .empty;
    for (m.entry_points) |ep| {
        if (ep.workgroup_size) |size| {
            for (size, max_workgroup.size) |n, max| if (n > max) return error.WorkgroupTooLarge;
            if (@as(u64, size[0]) * size[1] * size[2] > max_workgroup.invocations) return error.WorkgroupTooLarge;
        }
        var e: Emitter = try .init(arena, &m);
        try entries.append(arena, .{ .name = ep.name, .stage = ep.stage, .bytes = try e.entryPoint(.{ .real = ep }) });
    }
    if (m.entry_points.len == 0 and opts.every_function and m.functions.len != 0) {
        var e: Emitter = try .init(arena, &m);
        const stage: ir.Stage = if (fragmentOnly(&m)) .fragment else .compute;
        try entries.append(arena, .{ .name = "main", .stage = stage, .bytes = try e.entryPoint(.{ .every = stage }) });
    }
    return .{ .entries = entries.items };
}

/// Whether a function of `m` discards or takes a derivative.
fn fragmentOnly(m: *const ir.Module) bool {
    for (m.functions) |f| for (f.insts) |in| switch (in.op) {
        .discard => return true,
        .builtin => |b| if (b.fn_ == .fwidth) return true,
        else => {},
    };
    return false;
}

/// What an IR instruction stands for during the walk.
const Rep = union(enum) {
    none,
    /// The value's scalars.
    vals: []const Value,
    ptr: Ptr,
};

/// A pointer: a variable and the steps from it to the pointee, of IR type `type`.
const Ptr = struct {
    root: *const Root,
    type: TypeId,
    steps: []const Step,
};

/// A member or element, at a constant or a dynamic `u32` index, and the IR type it reaches.
const Step = struct {
    index: union(enum) { konst: u32, dyn: Value },
    type: TypeId,
};

/// A variable: SSA values (one variable per scalar, from `first`), or memory (a pointer per leaf).
const Root = struct {
    type: TypeId,
    kind: union(enum) {
        ssa: u32,
        memory: []const Value,
    },
};

/// Where a type's scalars are: for each flat position its scalar type, its leaf and its element in the leaf; for each leaf its
/// element count and scalar type. A leaf is one scalar position of the struct tree, with every array, vector and matrix level
/// folded into its elements.
const Layout = struct {
    scalars: []const TypeId,
    leaf_of: []const u32,
    elem_of: []const u32,
    leaf_count: []const u32,
    leaf_scalar: []const TypeId,
};

/// The SSA construction's per-block state.
const Blk = struct {
    preds: std.ArrayList(u32) = .empty,
    sealed: bool = false,
    /// Phis made before the block was sealed, completed when it is.
    incomplete: std.ArrayList(struct { v: u32, phi: u32 }) = .empty,
    /// Its index among the function's blocks once placed.
    placed: ?u32 = null,
};

const Loop = struct { cont: u32, merge: u32 };

/// One inlined call.
const Frame = struct {
    func: *const ir.Function,
    vals: []Rep,
    args: []const Rep,
    locals: []const *const Root,
    /// The SSA variables of the result's scalars.
    ret: ?u32,
    exit: u32,
    loops: std.ArrayList(Loop) = .empty,
};

/// What `entryPoint` emits.
const Target = union(enum) {
    real: ir.EntryPoint,
    /// `Options.every_function`'s entry point.
    every: ir.Stage,
};

const Emitter = struct {
    a: Allocator,
    m: *const ir.Module,
    pool: *const types.Pool,
    out: llvm.Module = .{},
    body: *llvm.Body,
    t_void: llvm.TypeId,
    t_bool: llvm.TypeId,
    t_i8: llvm.TypeId,
    t_i32: llvm.TypeId,
    t_f32: llvm.TypeId,
    layouts: std.AutoHashMapUnmanaged(TypeId, Layout) = .empty,
    /// `dx.op` functions by name.
    ops: std.StringHashMapUnmanaged(u32) = .empty,
    /// Attribute set ids (index plus one) by kind.
    attrs: [3]u32 = .{ 0, 0, 0 },
    blocks: std.ArrayList(Blk) = .empty,
    cur: ?u32 = null,
    /// The value of each SSA variable in each block it was defined or read in, by `var << 32 | block`.
    defs: std.AutoHashMapUnmanaged(u64, Value) = .empty,
    var_types: std.ArrayList(llvm.TypeId) = .empty,
    /// The operands of each phi while the walk runs, by instruction.
    phi_ops: std.AutoHashMapUnmanaged(u32, std.ArrayList(llvm.Incoming)) = .empty,
    /// The `alloca`s, which go at the start of the entry block.
    allocas: std.ArrayList(u32) = .empty,
    /// Private and workgroup variables, made at the start of the entry point.
    globals: []?*const Root,
    shared_bytes: u32 = 0,
    stage: ir.Stage = .compute,
    sample_frequency: bool = false,
    inputs: std.ArrayList(Element) = .empty,
    outputs: std.ArrayList(Element) = .empty,

    fn init(a: Allocator, m: *const ir.Module) Error!Emitter {
        var e: Emitter = .{ .a = a, .m = m, .pool = &m.types, .body = undefined, .t_void = 0, .t_bool = 0, .t_i8 = 0, .t_i32 = 0, .t_f32 = 0, .globals = try a.alloc(?*const Root, m.globals.len) };
        @memset(e.globals, null);
        e.body = try a.create(llvm.Body);
        e.body.* = .{};
        e.t_void = try e.out.intern(a, .void);
        e.t_bool = try e.out.int(a, 1);
        e.t_i8 = try e.out.int(a, 8);
        e.t_i32 = try e.out.int(a, 32);
        e.t_f32 = try e.out.intern(a, .float);
        return e;
    }

    // ---- types and layout ----

    fn layout(e: *Emitter, t: TypeId) Error!Layout {
        if (e.layouts.get(t)) |l| return l;
        var scalars: std.ArrayList(TypeId) = .empty;
        var leaf_of: std.ArrayList(u32) = .empty;
        var elem_of: std.ArrayList(u32) = .empty;
        var leaf_count: std.ArrayList(u32) = .empty;
        var leaf_scalar: std.ArrayList(TypeId) = .empty;
        switch (e.pool.get(t)) {
            .vec, .mat => {
                const elem = e.pool.scalarOf(t) orelse e.pool.get(t).mat.elem;
                const n: u32 = switch (e.pool.get(t)) {
                    .vec => |v| v.n,
                    else => |mt| @as(u32, mt.mat.cols) * mt.mat.rows,
                };
                for (0..n) |k| {
                    try scalars.append(e.a, elem);
                    try leaf_of.append(e.a, 0);
                    try elem_of.append(e.a, @intCast(k));
                }
                try leaf_count.append(e.a, n);
                try leaf_scalar.append(e.a, elem);
            },
            .array => |r| {
                const el = try e.layout(r.elem);
                const n = r.count.?;
                for (0..n) |i| for (el.scalars, el.leaf_of, el.elem_of) |s, lf, x| {
                    try scalars.append(e.a, s);
                    try leaf_of.append(e.a, lf);
                    try elem_of.append(e.a, @as(u32, @intCast(i)) * el.leaf_count[lf] + x);
                };
                for (el.leaf_count) |c| try leaf_count.append(e.a, c * n);
                try leaf_scalar.appendSlice(e.a, el.leaf_scalar);
            },
            .@"struct" => for (e.pool.structInfo(t).members) |mb| {
                const ml = try e.layout(mb.type);
                const base: u32 = @intCast(leaf_count.items.len);
                try scalars.appendSlice(e.a, ml.scalars);
                for (ml.leaf_of) |lf| try leaf_of.append(e.a, base + lf);
                try elem_of.appendSlice(e.a, ml.elem_of);
                try leaf_count.appendSlice(e.a, ml.leaf_count);
                try leaf_scalar.appendSlice(e.a, ml.leaf_scalar);
            },
            // A scalar.
            else => {
                try scalars.append(e.a, t);
                try leaf_of.append(e.a, 0);
                try elem_of.append(e.a, 0);
                try leaf_count.append(e.a, 1);
                try leaf_scalar.append(e.a, t);
            },
        }
        const l: Layout = .{ .scalars = scalars.items, .leaf_of = leaf_of.items, .elem_of = elem_of.items, .leaf_count = leaf_count.items, .leaf_scalar = leaf_scalar.items };
        try e.layouts.put(e.a, t, l);
        return l;
    }

    fn count(e: *Emitter, t: TypeId) Error!u32 {
        return @intCast((try e.layout(t)).scalars.len);
    }

    /// Whether a type holds an array at any depth.
    fn hasArray(e: *Emitter, t: TypeId) bool {
        return switch (e.pool.get(t)) {
            .array => true,
            .@"struct" => for (e.pool.structInfo(t).members) |mb| {
                if (e.hasArray(mb.type)) break true;
            } else false,
            else => false,
        };
    }

    /// The LLVM type of an IR scalar in registers.
    fn reg(e: *Emitter, s: TypeId) llvm.TypeId {
        return switch (s) {
            .bool => e.t_bool,
            .f32 => e.t_f32,
            else => e.t_i32,
        };
    }

    /// The LLVM type of an IR scalar in memory, where a `bool` is an `i32`.
    fn mem(e: *Emitter, s: TypeId) llvm.TypeId {
        return if (s == .f32) e.t_f32 else e.t_i32;
    }

    fn ptrTo(e: *Emitter, t: llvm.TypeId, space: u8) Error!llvm.TypeId {
        return e.out.intern(e.a, .{ .pointer = .{ .pointee = t, .space = space } });
    }

    // ---- constants ----

    fn i32c(e: *Emitter, v: u32) Error!Value {
        return e.out.constInt(e.a, e.t_i32, v);
    }

    fn f32c(e: *Emitter, v: f32) Error!Value {
        return e.out.constFloat(e.a, @bitCast(v));
    }

    fn boolc(e: *Emitter, v: bool) Error!Value {
        return e.out.constInt(e.a, e.t_bool, @intFromBool(v));
    }

    /// The scalars of constant `v` of type `t`.
    fn constant(e: *Emitter, t: TypeId, v: value.Value, out: *std.ArrayList(Value)) Error!void {
        switch (e.pool.get(t)) {
            .bool => try out.append(e.a, try e.boolc(v.bool)),
            .i32 => try out.append(e.a, try e.i32c(@bitCast(v.i32))),
            .u32 => try out.append(e.a, try e.i32c(v.u32)),
            .f32 => try out.append(e.a, try e.f32c(v.f32)),
            .vec => |vt| for (0..vt.n) |i| try e.constant(vt.elem, v.at(@intCast(i)), out),
            .mat => |mt| for (0..mt.cols) |i| {
                const col = v.at(@intCast(i));
                for (0..mt.rows) |r| try e.constant(mt.elem, col.at(@intCast(r)), out);
            },
            .array => |r| for (0..r.count.?) |i| try e.constant(r.elem, v.at(@intCast(i)), out),
            // A struct.
            else => for (e.pool.structInfo(t).members, 0..) |mb, i| try e.constant(mb.type, v.at(@intCast(i)), out),
        }
    }

    fn zeros(e: *Emitter, t: TypeId) Error![]const Value {
        const l = try e.layout(t);
        const out = try e.a.alloc(Value, l.scalars.len);
        for (l.scalars, out) |s, *o| o.* = switch (s) {
            .bool => try e.boolc(false),
            .f32 => try e.f32c(0),
            else => try e.i32c(0),
        };
        return out;
    }

    // ---- instructions ----

    fn add(e: *Emitter, op: llvm.Op, t: llvm.TypeId) Error!Value {
        try e.body.insts.append(e.a, .{ .op = op, .type = t });
        const i: u32 = @intCast(e.body.insts.items.len - 1);
        const b = e.blocks.items[e.cur.?].placed.?;
        try e.body.blocks.items[b].insts.append(e.a, i);
        return Value.inst(i);
    }

    fn binop(e: *Emitter, code: llvm.BinOp, lhs: Value, rhs: Value) Error!Value {
        return e.add(.{ .binop = .{ .code = code, .lhs = lhs, .rhs = rhs } }, e.out.typeOf(e.body, lhs));
    }

    fn cmp(e: *Emitter, pred: llvm.Pred, lhs: Value, rhs: Value) Error!Value {
        return e.add(.{ .cmp = .{ .pred = pred, .lhs = lhs, .rhs = rhs } }, e.t_bool);
    }

    fn select(e: *Emitter, cond: Value, t: Value, f: Value) Error!Value {
        if (t.eql(f)) return t;
        return e.add(.{ .select = .{ .cond = cond, .if_true = t, .if_false = f } }, e.out.typeOf(e.body, t));
    }

    fn cast(e: *Emitter, code: llvm.CastOp, v: Value, to: llvm.TypeId) Error!Value {
        return e.add(.{ .cast = .{ .code = code, .value = v } }, to);
    }

    /// The `dx.op` function `name` of type `ret (params)`, declared on first use with the attributes of its class.
    fn dxop(e: *Emitter, name: []const u8, ret: llvm.TypeId, params: []const llvm.TypeId, class: enum { readnone, write, barrier }) Error!u32 {
        if (e.ops.get(name)) |f| return f;
        const ft = try e.out.intern(e.a, .{ .function = .{ .ret = ret, .params = params } });
        const k = @backingInt(class);
        if (e.attrs[k] == 0) {
            try e.out.attr_sets.append(e.a, switch (class) {
                .readnone => &.{ .nounwind, .readnone },
                .write => &.{.nounwind},
                .barrier => &.{ .noduplicate, .nounwind },
            });
            e.attrs[k] = @intCast(e.out.attr_sets.items.len);
        }
        try e.out.functions.append(e.a, .{ .name = name, .type = ft, .ptr_type = try e.ptrTo(ft, 0), .attrs = e.attrs[k] });
        const f: u32 = @intCast(e.out.functions.items.len - 1);
        try e.ops.put(e.a, name, f);
        return f;
    }

    /// A call of `dx.op` function `f` with opcode `code` and `args`.
    fn call(e: *Emitter, f: u32, code: u32, args: []const Value) Error!Value {
        const all = try e.a.alloc(Value, args.len + 1);
        all[0] = try e.i32c(code);
        @memcpy(all[1..], args);
        const ret = e.out.types.items[e.out.functions.items[f].type].function.ret;
        return e.add(.{ .call = .{ .callee = f, .args = all } }, ret);
    }

    /// A float `dx.op` of class `unary` (FAbs 6, Saturate 7, Cos 12, Sin 13, Atan 17, Hcos 18, Exp 21, Frc 22, Log 23, Sqrt 24,
    /// Rsqrt 25, Round_ne 26, Round_ni 27, DerivCoarseX 83, DerivCoarseY 84).
    fn unaryF(e: *Emitter, code: u32, x: Value) Error!Value {
        return e.call(try e.dxop("dx.op.unary.f32", e.t_f32, &.{ e.t_i32, e.t_f32 }, .readnone), code, &.{x});
    }

    /// A `dx.op` of class `binary`: FMax 35, FMin 36 on floats, IMax 37, IMin 38, UMax 39, UMin 40 on integers.
    fn binaryOp(e: *Emitter, code: u32, x: Value, y: Value) Error!Value {
        const f = if (code <= 36)
            try e.dxop("dx.op.binary.f32", e.t_f32, &.{ e.t_i32, e.t_f32, e.t_f32 }, .readnone)
        else
            try e.dxop("dx.op.binary.i32", e.t_i32, &.{ e.t_i32, e.t_i32, e.t_i32 }, .readnone);
        return e.call(f, code, &.{ x, y });
    }

    // ---- blocks and SSA construction ----

    fn newBlock(e: *Emitter) Error!u32 {
        try e.blocks.append(e.a, .{});
        return @intCast(e.blocks.items.len - 1);
    }

    /// Makes `b` the current block, placing it after the others; a block no branch reaches stays unplaced and leaves no block
    /// current.
    fn start(e: *Emitter, b: u32) Error!void {
        const blk = &e.blocks.items[b];
        if (blk.preds.items.len == 0 and b != 0) {
            e.cur = null;
            return;
        }
        blk.placed = @intCast(e.body.blocks.items.len);
        try e.body.blocks.append(e.a, .{});
        e.cur = b;
    }

    fn br(e: *Emitter, target: u32) Error!void {
        _ = try e.add(.{ .br = target }, e.t_void);
        try e.blocks.items[target].preds.append(e.a, e.cur.?);
        e.cur = null;
    }

    fn condBr(e: *Emitter, cond: Value, then: u32, other: u32) Error!void {
        _ = try e.add(.{ .cond_br = .{ .cond = cond, .then = then, .@"else" = other } }, e.t_void);
        try e.blocks.items[then].preds.append(e.a, e.cur.?);
        try e.blocks.items[other].preds.append(e.a, e.cur.?);
        e.cur = null;
    }

    fn newVars(e: *Emitter, scalars: []const TypeId) Error!u32 {
        const first: u32 = @intCast(e.var_types.items.len);
        for (scalars) |s| try e.var_types.append(e.a, e.reg(s));
        return first;
    }

    fn writeVar(e: *Emitter, v: u32, b: u32, val: Value) Error!void {
        try e.defs.put(e.a, @as(u64, v) << 32 | b, val);
    }

    fn readVar(e: *Emitter, v: u32, b: u32) Error!Value {
        if (e.defs.get(@as(u64, v) << 32 | b)) |val| return val;
        const blk = &e.blocks.items[b];
        const val = if (!blk.sealed) blk: {
            const phi = try e.newPhi(b, e.var_types.items[v]);
            try e.blocks.items[b].incomplete.append(e.a, .{ .v = v, .phi = phi });
            break :blk Value.inst(phi);
        } else switch (blk.preds.items.len) {
            1 => try e.readVar(v, blk.preds.items[0]),
            // Also the first block's: a phi of no operands there, which `finish` makes `undef`.
            else => blk: {
                const phi = try e.newPhi(b, e.var_types.items[v]);
                // Defined before its operands are read, which breaks cycles through loops.
                try e.writeVar(v, b, Value.inst(phi));
                try e.phiOperands(v, phi, b);
                break :blk Value.inst(phi);
            },
        };
        try e.writeVar(v, b, val);
        return val;
    }

    fn newPhi(e: *Emitter, b: u32, t: llvm.TypeId) Error!u32 {
        try e.body.insts.append(e.a, .{ .op = .{ .phi = &.{} }, .type = t });
        const i: u32 = @intCast(e.body.insts.items.len - 1);
        const list = &e.body.blocks.items[e.blocks.items[b].placed.?].insts;
        // After the block's other phis.
        var at: usize = 0;
        while (at < list.items.len and e.body.insts.items[list.items[at]].op == .phi) at += 1;
        try list.insert(e.a, at, i);
        try e.phi_ops.put(e.a, i, .empty);
        return i;
    }

    fn phiOperands(e: *Emitter, v: u32, phi: u32, b: u32) Error!void {
        for (e.blocks.items[b].preds.items) |p| {
            const val = try e.readVar(v, p);
            try e.phi_ops.getPtr(phi).?.append(e.a, .{ .value = val, .block = p });
        }
    }

    fn seal(e: *Emitter, b: u32) Error!void {
        const blk = &e.blocks.items[b];
        blk.sealed = true;
        // A block never placed has no phis: nothing read in it.
        for (blk.incomplete.items) |inc| try e.phiOperands(inc.v, inc.phi, b);
    }

    /// Replaces trivial phis (whose operands are one value besides the phi itself) by that value until none is left, fills in
    /// the others, and turns block ids into the placed blocks' indices.
    fn finish(e: *Emitter) Error!void {
        var replace: std.AutoHashMapUnmanaged(u32, Value) = .empty;
        var changed = true;
        while (changed) {
            changed = false;
            var it = e.phi_ops.iterator();
            while (it.next()) |entry| {
                const phi = entry.key_ptr.*;
                if (replace.contains(phi)) continue;
                var same: ?Value = null;
                const trivial = for (entry.value_ptr.items) |op| {
                    const v = resolve(&replace, op.value);
                    if (v.eql(Value.inst(phi)) or (same != null and same.?.eql(v))) continue;
                    if (same != null) break false;
                    same = v;
                } else true;
                if (trivial) {
                    try replace.put(e.a, phi, same orelse try e.out.undef(e.a, e.body.insts.items[phi].type));
                    changed = true;
                }
            }
        }
        for (e.body.insts.items, 0..) |*in, i| {
            if (in.op == .phi) {
                const ops = e.phi_ops.get(@intCast(i)).?.items;
                const incoming = try e.a.alloc(llvm.Incoming, ops.len);
                for (ops, incoming) |op, *o| o.* = .{ .value = resolve(&replace, op.value), .block = e.blocks.items[op.block].placed.? };
                in.op = .{ .phi = incoming };
            } else mapOperands(&in.op, &replace, e.blocks.items);
        }
        for (e.body.blocks.items) |*b| {
            var k: usize = 0;
            for (b.insts.items) |i| {
                if (replace.contains(i)) continue;
                b.insts.items[k] = i;
                k += 1;
            }
            b.insts.shrinkRetainingCapacity(k);
        }
        // The allocas open the entry block.
        try e.body.blocks.items[0].insts.insertSlice(e.a, 0, e.allocas.items);
    }

    // ---- variables ----

    /// A new variable of IR type `t`: SSA unless the type holds an array or `shared`; memory leaves are allocas, or group-shared
    /// globals named after `name`.
    fn root(e: *Emitter, t: TypeId, shared: ?[]const u8) Error!*const Root {
        const r = try e.a.create(Root);
        const l = try e.layout(t);
        if (shared == null and !e.hasArray(t)) {
            r.* = .{ .type = t, .kind = .{ .ssa = try e.newVars(l.scalars) } };
            return r;
        }
        const ptrs = try e.a.alloc(Value, l.leaf_count.len);
        for (ptrs, l.leaf_count, l.leaf_scalar, 0..) |*p, n, s, k| {
            const st = e.mem(s);
            const lt = if (n == 1) st else try e.out.intern(e.a, .{ .array = .{ .len = n, .elem = st } });
            if (shared) |name| {
                const full = if (l.leaf_count.len == 1) name else try std.fmt.allocPrint(e.a, "{s}.{d}", .{ name, k });
                try e.out.globals.append(e.a, .{ .name = full, .type = lt, .ptr_type = try e.ptrTo(lt, 3), .space = 3 });
                p.* = .{ .kind = .global, .index = @intCast(e.out.globals.items.len - 1) };
                e.shared_bytes += 4 * n;
            } else {
                try e.body.insts.append(e.a, .{ .op = .{ .alloca = .{ .elem = lt, .count = try e.i32c(1) } }, .type = try e.ptrTo(lt, 0) });
                const i: u32 = @intCast(e.body.insts.items.len - 1);
                try e.allocas.append(e.a, i);
                p.* = Value.inst(i);
            }
        }
        r.* = .{ .type = t, .kind = .{ .memory = ptrs } };
        return r;
    }

    /// The first flat position of member `k` of struct `t`.
    fn memberOffset(e: *Emitter, t: TypeId, k: u32) Error!u32 {
        var off: u32 = 0;
        for (e.pool.structInfo(t).members[0..k]) |mb| off += try e.count(mb.type);
        return off;
    }

    /// The first flat position in `t` of the part a constant step reaches (`reached` is its type).
    fn partOffset(e: *Emitter, t: TypeId, k: u32, reached: TypeId) Error!u32 {
        if (e.pool.get(t) == .@"struct") return e.memberOffset(t, k);
        return k * try e.count(reached);
    }

    /// The elements of an array, the columns of a matrix, the components of a vector.
    fn elemCount(e: *Emitter, t: TypeId) u32 {
        return switch (e.pool.get(t)) {
            .array => |r| r.count.?,
            .vec => |v| v.n,
            else => |mt| mt.mat.cols,
        };
    }

    /// The pointee's scalars, through `p`.
    fn load(e: *Emitter, p: Ptr) Error![]const Value {
        const n = try e.count(p.type);
        const out = try e.a.alloc(Value, n);
        switch (p.root.kind) {
            .ssa => |first| try e.ssaAccess(p, first, out, null),
            .memory => |leaves| for (out, 0..) |*o, k| {
                const at = try e.memAt(p, leaves, @intCast(k));
                const s = (try e.layout(p.type)).scalars[k];
                const raw = try e.add(.{ .load = at }, e.mem(s));
                o.* = if (s == .bool) try e.cmp(.icmp_ne, raw, try e.i32c(0)) else raw;
            },
        }
        return out;
    }

    /// Writes `vals` through `p`.
    fn store(e: *Emitter, p: Ptr, vals: []const Value) Error!void {
        switch (p.root.kind) {
            .ssa => |first| try e.ssaAccess(p, first, @constCast(vals), vals),
            .memory => |leaves| for (vals, 0..) |v, k| {
                const at = try e.memAt(p, leaves, @intCast(k));
                const s = (try e.layout(p.type)).scalars[k];
                const stored = if (s != .bool) v else if (v.kind == .constant) try e.i32c(@intCast(e.out.constants.items[v.index].value.int)) else try e.cast(.zext, v, e.t_i32);
                _ = try e.add(.{ .store = .{ .ptr = at, .value = stored } }, e.t_void);
            },
        }
    }

    /// Reads (`write` null, into `out`) or writes the SSA variables `p` names. A dynamic step selects among its candidates: a
    /// read is a chain of selects, a write a select per candidate between the new and the old value.
    fn ssaAccess(e: *Emitter, p: Ptr, first: u32, out: []Value, write: ?[]const Value) Error!void {
        // The first dynamic step, if any, is resolved by trying each index.
        for (p.steps, 0..) |s, i| if (s.index == .dyn) {
            const parent = if (i == 0) p.root.type else p.steps[i - 1].type;
            const n = e.elemCount(parent);
            const fixed = try e.a.dupe(Step, p.steps);
            if (write) |vals| {
                for (0..n) |c| {
                    fixed[i].index = .{ .konst = @intCast(c) };
                    const sub: Ptr = .{ .root = p.root, .type = p.type, .steps = try e.a.dupe(Step, fixed) };
                    const old = try e.a.alloc(Value, vals.len);
                    try e.ssaAccess(sub, first, old, null);
                    const hit = try e.cmp(.icmp_eq, s.index.dyn, try e.i32c(@intCast(c)));
                    const new = try e.a.alloc(Value, vals.len);
                    for (new, vals, old) |*nv, v, o| nv.* = try e.select(hit, v, o);
                    try e.ssaAccess(sub, first, new, new);
                }
            } else {
                const tmp = try e.a.alloc(Value, out.len);
                for (0..n) |c| {
                    const at: u32 = @intCast(n - 1 - c);
                    fixed[i].index = .{ .konst = at };
                    try e.ssaAccess(.{ .root = p.root, .type = p.type, .steps = fixed }, first, tmp, null);
                    if (c == 0) {
                        @memcpy(out, tmp);
                        continue;
                    }
                    const hit = try e.cmp(.icmp_eq, s.index.dyn, try e.i32c(at));
                    for (out, tmp) |*o, v| o.* = try e.select(hit, v, o.*);
                }
            }
            return;
        };
        var t = p.root.type;
        var off: u32 = 0;
        for (p.steps) |s| {
            off += try e.partOffset(t, s.index.konst, s.type);
            t = s.type;
        }
        const b = e.cur.?;
        for (out, 0..) |*o, k| {
            const v = first + off + @as(u32, @intCast(k));
            if (write) |vals| try e.writeVar(v, b, vals[k]) else o.* = try e.readVar(v, b);
        }
    }

    /// A pointer to scalar `k` of `p`'s pointee in memory: its leaf's alloca or global, indexed by the element the steps and `k`
    /// select.
    fn memAt(e: *Emitter, p: Ptr, leaves: []const Value, k: u32) Error!Value {
        // The pointee's first leaf within the root. An element's leaves are its array's (or vector's, or matrix's), so only a
        // member step moves it.
        var t = p.root.type;
        var leaf_base: u32 = 0;
        for (p.steps) |s| {
            if (e.pool.get(t) == .@"struct") leaf_base += (try e.layout(t)).leaf_of[try e.memberOffset(t, s.index.konst)];
            t = s.type;
        }
        const pl = try e.layout(p.type);
        const leaf = leaf_base + pl.leaf_of[k];
        // The element index: each element step times the count of this leaf in the element, then the position within the pointee.
        var konst: u32 = pl.elem_of[k];
        var dyn: ?Value = null;
        t = p.root.type;
        var base: u32 = 0;
        for (p.steps) |s| {
            if (e.pool.get(t) == .@"struct") {
                base += (try e.layout(t)).leaf_of[try e.memberOffset(t, s.index.konst)];
            } else {
                const stride = (try e.layout(s.type)).leaf_count[leaf - base];
                switch (s.index) {
                    .konst => |c| konst += c * stride,
                    .dyn => |d| {
                        const term = if (stride == 1) d else try e.binop(.mul, d, try e.i32c(stride));
                        dyn = if (dyn) |prev| try e.binop(.add, prev, term) else term;
                    },
                }
            }
            t = s.type;
        }
        if ((try e.layout(p.root.type)).leaf_count[leaf] == 1) return leaves[leaf];
        var index = try e.i32c(konst);
        if (dyn) |d| index = if (konst == 0) d else try e.binop(.add, d, index);
        const lt = e.out.types.items[e.out.typeOf(e.body, leaves[leaf])].pointer;
        const elem = e.out.types.items[lt.pointee].array.elem;
        return e.add(.{ .gep = .{ .base = lt.pointee, .ptr = leaves[leaf], .indices = try e.a.dupe(Value, &.{ try e.i32c(0), index }) } }, try e.ptrTo(elem, lt.space));
    }

    // ---- the entry point ----

    fn entryPoint(e: *Emitter, target: Target) Error![]const u8 {
        const a = e.a;
        e.stage = switch (target) {
            .real => |ep| ep.stage,
            .every => |s| s,
        };
        const main_t = try e.out.intern(a, .{ .function = .{ .ret = e.t_void, .params = &.{} } });
        const name = switch (target) {
            .real => |ep| ep.name,
            .every => "main",
        };
        try e.out.functions.append(a, .{ .name = name, .type = main_t, .ptr_type = try e.ptrTo(main_t, 0), .body = e.body });
        _ = try e.newBlock();
        e.blocks.items[0].sealed = true;
        try e.start(0);

        // The call graph's functions, and the variables they use.
        const reach = try a.alloc(bool, e.m.functions.len);
        @memset(reach, false);
        switch (target) {
            .real => |ep| reach[ep.function] = true,
            .every => {
                @memset(reach, true);
            },
        }
        var fi = e.m.functions.len;
        while (fi > 0) {
            fi -= 1;
            if (!reach[fi]) continue;
            for (e.m.functions[fi].insts) |in| switch (in.op) {
                .call => |c| reach[c.func] = true,
                .global_ptr => |g| if (e.globals[g] == null) {
                    const gl = e.m.globals[g];
                    switch (gl.space) {
                        .private => {
                            const r = try e.root(gl.type, null);
                            e.globals[g] = r;
                            var initial: std.ArrayList(Value) = .empty;
                            try e.constant(gl.type, e.m.constants[gl.init.?].value, &initial);
                            try e.store(.{ .root = r, .type = gl.type, .steps = &.{} }, initial.items);
                        },
                        .workgroup => e.globals[g] = try e.root(gl.type, gl.name),
                        else => return error.Unsupported,
                    }
                },
                else => {},
            };
        }
        if (e.stage != .compute and e.shared_bytes != 0) return error.Unsupported;

        switch (target) {
            .real => |ep| {
                const f = &e.m.functions[ep.function];
                const args = try a.alloc(Rep, f.params.len);
                for (f.params, args, 0..) |p, *arg, pi| {
                    const vals = try a.alloc(Value, try e.count(p.type));
                    for (ep.inputs) |io| if (io.param.? == pi) {
                        const off = if (io.member) |mb| try e.memberOffset(p.type, mb) else 0;
                        try e.input(io, vals[off..][0..try e.count(io.type)]);
                    };
                    arg.* = .{ .vals = vals };
                }
                const result = try e.inline_(ep.function, args);
                for (ep.outputs) |io| {
                    const r = e.m.functions[ep.function].result.?;
                    const off = if (io.member) |mb| try e.memberOffset(r, mb) else 0;
                    try e.output(io, result.?[off..][0..try e.count(io.type)]);
                }
            },
            .every => {
                // The functions no other function calls, each with zero arguments.
                @memset(reach, false);
                for (e.m.functions) |f| for (f.insts) |in| switch (in.op) {
                    .call => |c| reach[c.func] = true,
                    else => {},
                };
                for (e.m.functions, 0..) |f, i| if (!reach[i] and e.cur != null) {
                    const args = try a.alloc(Rep, f.params.len);
                    for (f.params, args) |p, *arg| arg.* = .{ .vals = try e.zeros(p.type) };
                    _ = try e.inline_(@intCast(i), args);
                };
            },
        }
        if (e.cur != null) _ = try e.add(.{ .ret = null }, e.t_void);
        try e.finish();
        return e.assemble(target, name);
    }

    /// Loads input `io` into `out`.
    fn input(e: *Emitter, io: ir.Io, out: []Value) Error!void {
        switch (io.kind) {
            .builtin => |b| switch (b) {
                .local_invocation_id, .global_invocation_id, .workgroup_id => {
                    const code: u32, const nm = switch (b) {
                        .global_invocation_id => .{ 93, "dx.op.threadId.i32" },
                        .workgroup_id => .{ 94, "dx.op.groupId.i32" },
                        else => .{ 95, "dx.op.threadIdInGroup.i32" },
                    };
                    const f = try e.dxop(nm, e.t_i32, &.{ e.t_i32, e.t_i32 }, .readnone);
                    for (out, 0..) |*o, c| o.* = try e.call(f, code, &.{try e.i32c(@intCast(c))});
                },
                .local_invocation_index => out[0] = try e.call(try e.dxop("dx.op.flattenedThreadIdInGroup.i32", e.t_i32, &.{e.t_i32}, .readnone), 96, &.{}),
                .num_workgroups => return error.Unsupported,
                .sample_index => {
                    e.sample_frequency = true;
                    try e.inputs.append(e.a, builtinElement(b));
                    out[0] = try e.call(try e.dxop("dx.op.sampleIndex.i32", e.t_i32, &.{e.t_i32}, .readnone), 90, &.{});
                },
                .sample_mask => out[0] = try e.call(try e.dxop("dx.op.coverage.i32", e.t_i32, &.{e.t_i32}, .readnone), 91, &.{}),
                .front_facing => {
                    try e.loadInput(builtinElement(b), out);
                    out[0] = try e.cmp(.icmp_ne, out[0], try e.i32c(0));
                },
                // position, vertex_index, instance_index.
                else => try e.loadInput(builtinElement(b), out),
            },
            .location => |loc| {
                const interp: signature.Interp = if (e.stage == .fragment) interpOf(loc.interpolation) else .undefined;
                if (loc.interpolation.sampling == .sample and e.stage == .fragment and loc.interpolation.type != .flat) e.sample_frequency = true;
                _ = try e.loadInput(.{ .name = "LOC", .index = loc.n, .comp = compOf(e.pool.scalarOf(io.type).?), .interp = interp, .cols = @intCast(out.len), .row = 0, .used = @intCast((@as(u16, 1) << @intCast(out.len)) - 1) }, out);
            },
        }
    }

    /// Adds input element `el` in the next row and loads its components into `out`.
    fn loadInput(e: *Emitter, el: Element, out: []Value) Error!void {
        var elem = el;
        elem.row = signature.vectors(e.inputs.items);
        const id: u32 = @intCast(e.inputs.items.len);
        try e.inputs.append(e.a, elem);
        const float = el.comp == .f32;
        const t = if (float) e.t_f32 else e.t_i32;
        const f = try e.dxop(if (float) "dx.op.loadInput.f32" else "dx.op.loadInput.i32", t, &.{ e.t_i32, e.t_i32, e.t_i32, e.t_i8, e.t_i32 }, .readnone);
        for (out, 0..) |*o, c| o.* = try e.call(f, 4, &.{ try e.i32c(id), try e.i32c(0), try e.out.constInt(e.a, e.t_i8, c), try e.out.undef(e.a, e.t_i32) });
    }

    /// Stores output `io` from `vals`.
    fn output(e: *Emitter, io: ir.Io, vals: []const Value) Error!void {
        const comp = compOf(e.pool.scalarOf(io.type).?);
        const cols: u8 = @intCast(vals.len);
        const used: u8 = @intCast((@as(u16, 1) << @intCast(cols)) - 1);
        var el: Element = switch (io.kind) {
            .builtin => |b| builtinElement(b),
            .location => |loc| if (e.stage == .fragment)
                .{ .name = "SV_Target", .index = loc.n, .kind = .target, .comp = comp, .cols = cols, .row = loc.n, .used = used }
            else
                .{ .name = "LOC", .index = loc.n, .comp = comp, .interp = interpOf(loc.interpolation), .cols = cols, .row = 0, .used = used },
        };
        if (el.row != null and el.kind != .target) el.row = signature.vectors(e.outputs.items);
        const id: u32 = @intCast(e.outputs.items.len);
        try e.outputs.append(e.a, el);
        const float = el.comp == .f32;
        const t = if (float) e.t_f32 else e.t_i32;
        const f = try e.dxop(if (float) "dx.op.storeOutput.f32" else "dx.op.storeOutput.i32", e.t_void, &.{ e.t_i32, e.t_i32, e.t_i32, e.t_i8, t }, .write);
        for (vals, 0..) |v, c| _ = try e.call(f, 5, &.{ try e.i32c(id), try e.i32c(0), try e.out.constInt(e.a, e.t_i8, c), v });
    }

    // ---- inlining ----

    /// Inlines function `fi` with `args`; the result's scalars, or null for none.
    fn inline_(e: *Emitter, fi: ir.FuncId, args: []const Rep) Error!?[]const Value {
        const f = &e.m.functions[fi];
        var frame: Frame = .{
            .func = f,
            .vals = try e.a.alloc(Rep, f.insts.len),
            .args = args,
            .locals = try e.a.alloc(*const Root, f.locals.len),
            .ret = if (f.result) |r| try e.newVars((try e.layout(r)).scalars) else null,
            .exit = try e.newBlock(),
        };
        @memset(frame.vals, .none);
        for (f.locals, @constCast(frame.locals)) |l, *r| r.* = try e.root(l.type, null);
        try e.block(&frame, f.body);
        // The body's last `return` falls through when no other one branched to the exit, so the code after the call goes on in
        // the same block.
        if (e.cur == null or e.blocks.items[frame.exit].preds.items.len != 0) {
            if (e.cur != null) try e.br(frame.exit);
            try e.seal(frame.exit);
            try e.start(frame.exit);
        }
        const r = f.result orelse return null;
        const out = try e.a.alloc(Value, try e.count(r));
        const l = try e.layout(r);
        for (out, l.scalars, 0..) |*o, s, k| o.* = if (e.cur) |b| try e.readVar(frame.ret.? + @as(u32, @intCast(k)), b) else try e.out.undef(e.a, e.reg(s));
        return out;
    }

    fn block(e: *Emitter, frame: *Frame, b: ir.Block) Error!void {
        for (b) |id| {
            if (e.cur == null) return;
            try e.inst(frame, id);
        }
    }

    fn valsOf(frame: *const Frame, id: InstId) []const Value {
        return frame.vals[id].vals;
    }

    fn inst(e: *Emitter, frame: *Frame, id: InstId) Error!void {
        const in = frame.func.insts[id];
        const r: Rep = switch (in.op) {
            .constant => |c| blk: {
                var out: std.ArrayList(Value) = .empty;
                try e.constant(in.type.?, e.m.constants[c].value, &out);
                break :blk .{ .vals = out.items };
            },
            .param => |n| frame.args[n],
            .global_ptr => |g| .{ .ptr = .{ .root = e.globals[g].?, .type = e.m.globals[g].type, .steps = &.{} } },
            .local_ptr => |l| .{ .ptr = .{ .root = frame.locals[l], .type = frame.func.locals[l].type, .steps = &.{} } },
            .load => |p| .{ .vals = try e.load(frame.vals[p].ptr) },
            .store => |s| blk: {
                try e.store(frame.vals[s.ptr].ptr, valsOf(frame, s.value));
                break :blk .none;
            },
            .access => |x| switch (frame.vals[x.base]) {
                .ptr => |p| .{ .ptr = try e.step(p, .{ .index = .{ .dyn = valsOf(frame, x.index)[0] }, .type = e.pool.get(in.type.?).ptr.store }) },
                else => .{ .vals = try e.dynExtract(frame.func.insts[x.base].type.?, valsOf(frame, x.base), valsOf(frame, x.index)[0]) },
            },
            .access_const => |x| switch (frame.vals[x.base]) {
                .ptr => |p| .{ .ptr = try e.step(p, .{ .index = .{ .konst = x.index }, .type = e.pool.get(in.type.?).ptr.store }) },
                else => blk: {
                    const off = try e.partOffset(frame.func.insts[x.base].type.?, x.index, in.type.?);
                    break :blk .{ .vals = valsOf(frame, x.base)[off..][0..try e.count(in.type.?)] };
                },
            },
            .swizzle => |s| blk: {
                const out = try e.a.alloc(Value, s.n);
                for (out, s.comps[0..s.n]) |*o, c| o.* = valsOf(frame, s.base)[c];
                break :blk .{ .vals = out };
            },
            .splat => |x| blk: {
                const out = try e.a.alloc(Value, try e.count(in.type.?));
                @memset(out, valsOf(frame, x)[0]);
                break :blk .{ .vals = out };
            },
            .compose => |parts| blk: {
                var out: std.ArrayList(Value) = .empty;
                for (parts) |p| try out.appendSlice(e.a, valsOf(frame, p));
                break :blk .{ .vals = out.items };
            },
            .convert => |x| .{ .vals = try e.convert(frame.func.insts[x].type.?, in.type.?, valsOf(frame, x)) },
            .unary => |u| .{ .vals = try e.unary(u.op, in.type.?, valsOf(frame, u.arg)) },
            .binary => |b| .{ .vals = try e.binary(b.op, frame.func.insts[b.lhs].type.?, frame.func.insts[b.rhs].type.?, valsOf(frame, b.lhs), valsOf(frame, b.rhs)) },
            .select => |s| blk: {
                const t = valsOf(frame, s.if_true);
                const out = try e.a.alloc(Value, t.len);
                const c = valsOf(frame, s.cond);
                for (out, t, valsOf(frame, s.if_false), 0..) |*o, x, y, k| o.* = try e.select(c[if (c.len == 1) 0 else k], x, y);
                break :blk .{ .vals = out };
            },
            // `arrayLength` takes a storage buffer, refused before the walk.
            .builtin => |b| .{ .vals = try e.builtin(b.fn_, frame.func.insts[b.args[0]].type.?, frame, b.args) },
            .call => |c| blk: {
                const args = try e.a.alloc(Rep, c.args.len);
                for (c.args, args) |x, *o| o.* = frame.vals[x];
                const result = try e.inline_(c.func, args);
                break :blk if (result) |v| .{ .vals = v } else .none;
            },
            .if_ => |x| blk: {
                try e.ifElse(frame, valsOf(frame, x.cond)[0], x.then, x.else_);
                break :blk .none;
            },
            .loop => |l| blk: {
                try e.loop(frame, l.body, l.continuing);
                break :blk .none;
            },
            .break_ => blk: {
                try e.br(frame.loops.getLast().merge);
                break :blk .none;
            },
            .continue_ => blk: {
                try e.br(frame.loops.getLast().cont);
                break :blk .none;
            },
            .return_ => |v| blk: {
                if (v) |x| for (valsOf(frame, x), 0..) |val, k| try e.writeVar(frame.ret.? + @as(u32, @intCast(k)), e.cur.?, val);
                // The last instruction of the body leaves `inline_` to branch, or not.
                if (id != frame.func.body[frame.func.body.len - 1]) try e.br(frame.exit);
                break :blk .none;
            },
            .discard => blk: {
                _ = try e.call(try e.dxop("dx.op.discard", e.t_void, &.{ e.t_i32, e.t_bool }, .write), 82, &.{try e.boolc(true)});
                break :blk .none;
            },
            .workgroup_barrier => blk: {
                // SyncThreadGroup (1) | TGSM fence (8): GroupMemoryBarrierWithGroupSync.
                _ = try e.call(try e.dxop("dx.op.barrier", e.t_void, &.{ e.t_i32, e.t_i32 }, .barrier), 80, &.{try e.i32c(9)});
                break :blk .none;
            },
            .sample, .load_texel, .store_texel, .dimensions => return error.Unsupported,
        };
        frame.vals[id] = r;
    }

    fn step(e: *Emitter, p: Ptr, s: Step) Error!Ptr {
        return .{ .root = p.root, .type = s.type, .steps = try std.mem.concat(e.a, Step, &.{ p.steps, &.{s} }) };
    }

    /// Element `index` of value `base` of type `t`: a chain of selects over the elements.
    fn dynExtract(e: *Emitter, t: TypeId, base: []const Value, index: Value) Error![]const Value {
        const n = e.elemCount(t);
        const size = @divExact(@as(u32, @intCast(base.len)), n);
        const out = try e.a.dupe(Value, base[(n - 1) * size ..][0..size]);
        var c = n - 1;
        while (c > 0) {
            c -= 1;
            const hit = try e.cmp(.icmp_eq, index, try e.i32c(c));
            for (out, base[c * size ..][0..size]) |*o, v| o.* = try e.select(hit, v, o.*);
        }
        return out;
    }

    fn ifElse(e: *Emitter, frame: *Frame, cond: Value, then: ir.Block, other: ir.Block) Error!void {
        const t = try e.newBlock();
        const merge = try e.newBlock();
        const f = if (other.len == 0) merge else try e.newBlock();
        try e.condBr(cond, t, f);
        try e.seal(t);
        try e.start(t);
        try e.block(frame, then);
        if (e.cur != null) try e.br(merge);
        if (other.len != 0) {
            try e.seal(f);
            try e.start(f);
            try e.block(frame, other);
            if (e.cur != null) try e.br(merge);
        }
        try e.seal(merge);
        try e.start(merge);
    }

    fn loop(e: *Emitter, frame: *Frame, body: ir.Block, continuing: ir.Block) Error!void {
        const header = try e.newBlock();
        const cont = try e.newBlock();
        const merge = try e.newBlock();
        try e.br(header);
        try e.start(header);
        try frame.loops.append(e.a, .{ .cont = cont, .merge = merge });
        try e.block(frame, body);
        if (e.cur != null) try e.br(cont);
        _ = frame.loops.pop();
        try e.seal(cont);
        try e.start(cont);
        try e.block(frame, continuing);
        if (e.cur != null) try e.br(header);
        try e.seal(header);
        try e.seal(merge);
        try e.start(merge);
    }

    // ---- operators ----

    fn convert(e: *Emitter, from_t: TypeId, to_t: TypeId, xs: []const Value) Error![]const Value {
        const from = e.pool.scalarOf(from_t).?;
        const to = e.pool.scalarOf(to_t).?;
        const out = try e.a.alloc(Value, xs.len);
        for (out, xs) |*o, x| o.* = switch (to) {
            .f32 => switch (from) {
                .i32 => try e.cast(.sitofp, x, e.t_f32),
                .u32 => try e.cast(.uitofp, x, e.t_f32),
                else => try e.select(x, try e.f32c(1), try e.f32c(0)),
            },
            .bool => if (from == .f32) try e.cmp(.fcmp_une, x, try e.f32c(0)) else try e.cmp(.icmp_ne, x, try e.i32c(0)),
            // i32 or u32.
            else => switch (from) {
                .f32 => try e.cast(if (to == .i32) .fptosi else .fptoui, x, e.t_i32),
                .bool => try e.cast(.zext, x, e.t_i32),
                // The other integer type: the same bits.
                else => x,
            },
        };
        return out;
    }

    fn unary(e: *Emitter, op: ir.UnaryOp, t: TypeId, xs: []const Value) Error![]const Value {
        const s = e.pool.scalarOf(t).?;
        const out = try e.a.alloc(Value, xs.len);
        for (out, xs) |*o, x| o.* = switch (op) {
            .neg => if (s == .f32) try e.binop(.sub, try e.f32c(-0.0), x) else try e.binop(.sub, try e.i32c(0), x),
            .not => try e.binop(.xor, x, try e.boolc(true)),
            .complement => try e.binop(.xor, x, try e.i32c(0xffff_ffff)),
        };
        return out;
    }

    fn binary(e: *Emitter, op: ir.BinaryOp, lt: TypeId, rt: TypeId, xs: []const Value, ys: []const Value) Error![]const Value {
        const lk = e.pool.get(lt);
        const rk = e.pool.get(rt);
        if (op == .mul and (lk == .mat or rk == .mat)) return e.matMul(lt, rt, xs, ys);
        const s = (e.pool.scalarOf(lt) orelse lk.mat.elem);
        const n = @max(xs.len, ys.len);
        const out = try e.a.alloc(Value, n);
        for (out, 0..) |*o, k| {
            const x = xs[if (xs.len == 1) 0 else k];
            const y = ys[if (ys.len == 1) 0 else k];
            o.* = try e.scalarBinary(op, s, x, y);
        }
        return out;
    }

    fn scalarBinary(e: *Emitter, op: ir.BinaryOp, s: TypeId, x: Value, y: Value) Error!Value {
        const signed = s == .i32;
        if (s == .f32) {
            // The float writes of the binary operators share their integer codes; bitwise operators and shifts take no floats.
            const code: ?llvm.BinOp = switch (op) {
                .add => .add,
                .sub => .sub,
                .mul => .mul,
                .div => .sdiv,
                .rem => .srem,
                else => null,
            };
            if (code) |c| return e.binop(c, x, y);
            return e.cmp(switch (op) {
                .eq => .fcmp_oeq,
                .ne => .fcmp_une,
                .lt => .fcmp_olt,
                .le => .fcmp_ole,
                .gt => .fcmp_ogt,
                else => .fcmp_oge,
            }, x, y);
        }
        return switch (op) {
            .add => e.binop(.add, x, y),
            .sub => e.binop(.sub, x, y),
            .mul => e.binop(.mul, x, y),
            .div => e.binop(if (signed) .sdiv else .udiv, x, y),
            .rem => e.binop(if (signed) .srem else .urem, x, y),
            .bit_and => e.binop(.@"and", x, y),
            .bit_or => e.binop(.@"or", x, y),
            .bit_xor => e.binop(.xor, x, y),
            .shl => e.binop(.shl, x, y),
            .shr => e.binop(if (signed) .ashr else .lshr, x, y),
            .eq => e.cmp(.icmp_eq, x, y),
            .ne => e.cmp(.icmp_ne, x, y),
            .lt => e.cmp(if (signed) .icmp_slt else .icmp_ult, x, y),
            .le => e.cmp(if (signed) .icmp_sle else .icmp_ule, x, y),
            .gt => e.cmp(if (signed) .icmp_sgt else .icmp_ugt, x, y),
            .ge => e.cmp(if (signed) .icmp_sge else .icmp_uge, x, y),
        };
    }

    /// `x * y` summed over the pairs `(xs[i], ys[i])`.
    fn sumOfProducts(e: *Emitter, xs: []const Value, ys: []const Value) Error!Value {
        var acc = try e.binop(.mul, xs[0], ys[0]);
        for (xs[1..], ys[1..]) |x, y| acc = try e.binop(.add, acc, try e.binop(.mul, x, y));
        return acc;
    }

    /// The matrix products, on column-major scalars.
    fn matMul(e: *Emitter, lt: TypeId, rt: TypeId, xs: []const Value, ys: []const Value) Error![]const Value {
        const lk = e.pool.get(lt);
        const rk = e.pool.get(rt);
        var col: std.ArrayList(Value) = .empty;
        var row: std.ArrayList(Value) = .empty;
        if (lk == .mat and rk == .mat) {
            // (K x R) * (C x K) is C x R: out[c][r] = sum over k of a[k][r] * b[c][k].
            const r_n = lk.mat.rows;
            const k_n = lk.mat.cols;
            const c_n = rk.mat.cols;
            const out = try e.a.alloc(Value, @as(usize, c_n) * r_n);
            for (0..c_n) |c| for (0..r_n) |r| {
                row.clearRetainingCapacity();
                for (0..k_n) |k| try row.append(e.a, xs[k * r_n + r]);
                out[c * r_n + r] = try e.sumOfProducts(row.items, ys[c * k_n ..][0..k_n]);
            };
            return out;
        }
        if (lk == .mat and rk == .vec) {
            // out[r] = sum over c of m[c][r] * v[c].
            const r_n = lk.mat.rows;
            const out = try e.a.alloc(Value, r_n);
            for (0..r_n) |r| {
                col.clearRetainingCapacity();
                for (0..lk.mat.cols) |c| try col.append(e.a, xs[c * r_n + r]);
                out[r] = try e.sumOfProducts(col.items, ys);
            }
            return out;
        }
        if (rk == .mat and lk == .vec) {
            // out[c] = the dot product of v and column c.
            const r_n = rk.mat.rows;
            const out = try e.a.alloc(Value, rk.mat.cols);
            for (out, 0..) |*o, c| o.* = try e.sumOfProducts(xs, ys[c * r_n ..][0..r_n]);
            return out;
        }
        // A matrix and a scalar, either way round.
        const m = if (lk == .mat) xs else ys;
        const s = if (lk == .mat) ys[0] else xs[0];
        const out = try e.a.alloc(Value, m.len);
        for (out, m) |*o, x| o.* = try e.binop(.mul, x, s);
        return out;
    }

    // ---- built-in functions ----

    fn builtin(e: *Emitter, f: ir.BuiltinFn, t: TypeId, frame: *const Frame, args: []const InstId) Error![]const Value {
        const s = e.pool.scalarOf(t).?;
        const a0 = valsOf(frame, args[0]);
        const arg = struct {
            fn at(fr: *const Frame, ids: []const InstId, i: usize, k: usize) Value {
                const v = valsOf(fr, ids[i]);
                return v[if (v.len == 1) 0 else k];
            }
        }.at;
        switch (f) {
            .dot => {
                const b = valsOf(frame, args[1]);
                if (s != .f32) return e.a.dupe(Value, &.{try e.sumOfProducts(a0, b)});
                return e.a.dupe(Value, &.{try e.dot(a0, b)});
            },
            .length => {
                if (a0.len == 1) return e.a.dupe(Value, &.{try e.unaryF(6, a0[0])});
                return e.a.dupe(Value, &.{try e.unaryF(24, try e.dot(a0, a0))});
            },
            .normalize => {
                const inv = try e.unaryF(25, try e.dot(a0, a0));
                const out = try e.a.alloc(Value, a0.len);
                for (out, a0) |*o, x| o.* = try e.binop(.mul, x, inv);
                return out;
            },
            .cross => {
                const b = valsOf(frame, args[1]);
                const out = try e.a.alloc(Value, 3);
                for (out, 0..) |*o, i| {
                    const j = (i + 1) % 3;
                    const k = (i + 2) % 3;
                    o.* = try e.binop(.sub, try e.binop(.mul, a0[j], b[k]), try e.binop(.mul, a0[k], b[j]));
                }
                return out;
            },
            .reflect => {
                // e1 - 2 * dot(e2, e1) * e2.
                const b = valsOf(frame, args[1]);
                const d = try e.binop(.mul, try e.f32c(2), try e.dot(b, a0));
                const out = try e.a.alloc(Value, a0.len);
                for (out, a0, b) |*o, x, y| o.* = try e.binop(.sub, x, try e.binop(.mul, d, y));
                return out;
            },
            else => {},
        }
        const out = try e.a.alloc(Value, a0.len);
        for (out, 0..) |*o, k| {
            const x = a0[k];
            o.* = switch (f) {
                .abs => switch (s) {
                    .f32 => try e.unaryF(6, x),
                    .i32 => try e.binaryOp(37, x, try e.binop(.sub, try e.i32c(0), x)),
                    else => x,
                },
                .min, .max => try e.minMax(f == .min, s, x, arg(frame, args, 1, k)),
                .clamp => try e.minMax(true, s, try e.minMax(false, s, x, arg(frame, args, 1, k)), arg(frame, args, 2, k)),
                .cos => try e.unaryF(12, x),
                .sin => try e.unaryF(13, x),
                .cosh => try e.unaryF(18, x),
                .sqrt => try e.unaryF(24, x),
                .inverseSqrt => try e.unaryF(25, x),
                .round => try e.unaryF(26, x),
                .floor => try e.unaryF(27, x),
                .fract => try e.unaryF(22, x),
                // DXIL's Exp and Log are base 2.
                .exp => try e.unaryF(21, try e.binop(.mul, x, try e.f32c(std.math.log2e))),
                .log => try e.binop(.mul, try e.unaryF(23, x), try e.f32c(std.math.ln2)),
                .pow => try e.unaryF(21, try e.binop(.mul, arg(frame, args, 1, k), try e.unaryF(23, x))),
                .atan2 => try e.atan2(x, arg(frame, args, 1, k)),
                .fwidth => try e.binop(.add, try e.unaryF(6, try e.unaryF(83, x)), try e.unaryF(6, try e.unaryF(84, x))),
                .mix => blk: {
                    // e1 * (1 - e3) + e2 * e3.
                    const w = arg(frame, args, 2, k);
                    const keep = try e.binop(.mul, x, try e.binop(.sub, try e.f32c(1), w));
                    break :blk try e.binop(.add, keep, try e.binop(.mul, arg(frame, args, 1, k), w));
                },
                .step => try e.select(try e.cmp(.fcmp_ole, x, arg(frame, args, 1, k)), try e.f32c(1), try e.f32c(0)),
                // smoothstep; `arrayLength` never gets here.
                else => blk: {
                    // t = saturate((x - low) / (high - low)); t * t * (3 - 2 * t), with x the third argument.
                    const low = x;
                    const v = arg(frame, args, 2, k);
                    const ratio = try e.binop(.sdiv, try e.binop(.sub, v, low), try e.binop(.sub, arg(frame, args, 1, k), low));
                    const tt = try e.unaryF(7, ratio);
                    const poly = try e.binop(.sub, try e.f32c(3), try e.binop(.mul, try e.f32c(2), tt));
                    break :blk try e.binop(.mul, try e.binop(.mul, tt, tt), poly);
                },
            };
        }
        return out;
    }

    fn minMax(e: *Emitter, min: bool, s: TypeId, x: Value, y: Value) Error!Value {
        const code: u32 = switch (s) {
            .f32 => if (min) 36 else 35,
            .i32 => if (min) 38 else 37,
            else => if (min) 40 else 39,
        };
        return e.binaryOp(code, x, y);
    }

    /// A float dot product: `dx.op.dot2`, `dot3` or `dot4` (54, 55, 56).
    fn dot(e: *Emitter, xs: []const Value, ys: []const Value) Error!Value {
        const n = xs.len;
        const params = [_]llvm.TypeId{ e.t_i32, e.t_f32, e.t_f32, e.t_f32, e.t_f32, e.t_f32, e.t_f32, e.t_f32, e.t_f32 };
        const name = switch (n) {
            2 => "dx.op.dot2.f32",
            3 => "dx.op.dot3.f32",
            else => "dx.op.dot4.f32",
        };
        const f = try e.dxop(name, e.t_f32, params[0 .. 1 + 2 * n], .readnone);
        return e.call(f, @intCast(52 + n), try std.mem.concat(e.a, Value, &.{ xs, ys }));
    }

    /// `atan2(y, x)` as DXC expands it: `atan(y / x)`, moved by pi into the right quadrant, and +-pi/2 on the y axis.
    fn atan2(e: *Emitter, y: Value, x: Value) Error!Value {
        const pi = std.math.pi;
        const zero = try e.f32c(0);
        const at = try e.unaryF(17, try e.binop(.sdiv, y, x));
        const x_lt = try e.cmp(.fcmp_olt, x, zero);
        const x_eq = try e.cmp(.fcmp_oeq, x, zero);
        const y_ge = try e.cmp(.fcmp_oge, y, zero);
        const y_lt = try e.cmp(.fcmp_olt, y, zero);
        var r = try e.select(try e.binop(.@"and", x_lt, y_ge), try e.binop(.add, at, try e.f32c(pi)), at);
        r = try e.select(try e.binop(.@"and", x_lt, y_lt), try e.binop(.sub, at, try e.f32c(pi)), r);
        r = try e.select(try e.binop(.@"and", x_eq, y_lt), try e.f32c(-pi / 2.0), r);
        return e.select(try e.binop(.@"and", x_eq, y_ge), try e.f32c(pi / 2.0), r);
    }

    // ---- the container ----

    fn mdInt(e: *Emitter, t: llvm.TypeId, v: u64) Error!u32 {
        return e.out.md(e.a, .{ .value = try e.out.constInt(e.a, t, v) });
    }

    fn mdNode(e: *Emitter, elems: []const ?u32) Error!u32 {
        return e.out.md(e.a, .{ .node = elems });
    }

    /// The metadata of signature element `el` with id `id`.
    fn mdElement(e: *Emitter, el: Element, id: u32) Error!u32 {
        const used: ?u32 = if (el.used == 0) null else try e.mdNode(&.{ try e.mdInt(e.t_i32, 3), try e.mdInt(e.t_i32, el.used) });
        return e.mdNode(&.{
            try e.mdInt(e.t_i32, id),
            try e.out.md(e.a, .{ .string = el.name }),
            try e.mdInt(e.t_i8, @backingInt(el.comp)),
            try e.mdInt(e.t_i8, @backingInt(el.kind)),
            try e.mdNode(&.{try e.mdInt(e.t_i32, el.index)}),
            try e.mdInt(e.t_i8, @backingInt(el.interp)),
            try e.mdInt(e.t_i32, 1),
            try e.mdInt(e.t_i8, el.cols),
            try e.mdInt(e.t_i32, if (el.row) |r| r else 0xffff_ffff),
            try e.mdInt(e.t_i8, if (el.row != null) el.col else 0xff),
            used,
        });
    }

    fn mdSignature(e: *Emitter, elems: []const Element) Error!?u32 {
        if (elems.len == 0) return null;
        const ids = try e.a.alloc(?u32, elems.len);
        for (elems, ids, 0..) |el, *o, i| o.* = try e.mdElement(el, @intCast(i));
        return try e.mdNode(ids);
    }

    fn assemble(e: *Emitter, target: Target, name: []const u8) Error![]const u8 {
        const a = e.a;
        const kind: signature.Stage = switch (e.stage) {
            .vertex => .vertex,
            .fragment => .pixel,
            .compute => .compute,
        };
        const size: [3]u32 = switch (target) {
            .real => |ep| ep.workgroup_size orelse .{ 0, 0, 0 },
            .every => .{ 1, 1, 1 },
        };
        try e.out.namedNode(a, "dx.version", &.{try e.mdNode(&.{ try e.mdInt(e.t_i32, 1), try e.mdInt(e.t_i32, 0) })});
        try e.out.namedNode(a, "dx.valver", &.{try e.mdNode(&.{ try e.mdInt(e.t_i32, valver.major), try e.mdInt(e.t_i32, valver.minor) })});
        const model = switch (kind) {
            .vertex => "vs",
            .pixel => "ps",
            .compute => "cs",
        };
        try e.out.namedNode(a, "dx.shaderModel", &.{try e.mdNode(&.{ try e.out.md(a, .{ .string = model }), try e.mdInt(e.t_i32, shader_model.major), try e.mdInt(e.t_i32, shader_model.minor) })});
        const ins = try e.mdSignature(e.inputs.items);
        const outs = try e.mdSignature(e.outputs.items);
        const sigs: ?u32 = if (ins == null and outs == null) null else try e.mdNode(&.{ ins, outs, null });
        const props: ?u32 = if (kind == .compute)
            try e.mdNode(&.{ try e.mdInt(e.t_i32, 4), try e.mdNode(&.{ try e.mdInt(e.t_i32, size[0]), try e.mdInt(e.t_i32, size[1]), try e.mdInt(e.t_i32, size[2]) }) })
        else
            null;
        _ = try e.out.intern(a, .metadata);
        const main_md = try e.out.md(a, .{ .value = .{ .kind = .function, .index = 0 } });
        try e.out.namedNode(a, "dx.entryPoints", &.{try e.mdNode(&.{ main_md, try e.out.md(a, .{ .string = name }), sigs, null, props })});

        const code = try llvm.write(a, &e.out);
        const program = try container.writeProgram(a, .{
            .kind = switch (kind) {
                .vertex => .vertex,
                .pixel => .pixel,
                .compute => .compute,
            },
            .model = shader_model,
            .dxil = .{ .major = 1, .minor = 0 },
            .bitcode = code,
        });
        const in_v = signature.vectors(e.inputs.items);
        const out_v = signature.vectors(e.outputs.items);
        const deps = try a.alloc(u32, if (in_v != 0 and out_v != 0) in_v * 4 * signature.maskWords(out_v) else 0);
        @memset(deps, 0);
        const psv = try signature.writePsv(a, .{
            .stage = kind,
            .entry = name,
            .inputs = e.inputs.items,
            .outputs = e.outputs.items,
            .num_threads = size,
            .shared_bytes = e.shared_bytes,
            .sample_frequency = e.sample_frequency,
            .dependencies = deps,
        });
        return container.write(a, &.{
            .{ .code = "SFI0".*, .data = &@as([8]u8, @splat(0)) },
            .{ .code = "ISG1".*, .data = try signature.writeSignature(a, e.inputs.items, false) },
            .{ .code = "OSG1".*, .data = try signature.writeSignature(a, e.outputs.items, true) },
            .{ .code = "PSV0".*, .data = psv },
            .{ .code = "DXIL".*, .data = program },
        });
    }
};

/// The signature element of a built-in that has one: `position` (vertex output or fragment input), `vertex_index`,
/// `instance_index`, `front_facing`, `sample_index` (loaded with `dx.op.sampleIndex`, so outside the register file), `frag_depth`
/// and `sample_mask` (an output; as an input it is `dx.op.coverage` and has none). The compute built-ins have none either.
fn builtinElement(b: interface.Builtin) Element {
    return switch (b) {
        .position => .{ .name = "SV_Position", .kind = .position, .comp = .f32, .interp = .linear_noperspective, .cols = 4, .row = 0, .used = 0xf },
        .vertex_index => .{ .name = "SV_VertexID", .kind = .vertex_id, .comp = .u32, .cols = 1, .row = 0, .used = 1 },
        .instance_index => .{ .name = "SV_InstanceID", .kind = .instance_id, .comp = .u32, .cols = 1, .row = 0, .used = 1 },
        .front_facing => .{ .name = "SV_IsFrontFace", .kind = .is_front_face, .comp = .u32, .interp = .constant, .cols = 1, .row = 0, .used = 1 },
        .sample_index => .{ .name = "SV_SampleIndex", .kind = .sample_index, .comp = .u32, .interp = .constant, .cols = 1, .row = null, .used = 0 },
        .frag_depth => .{ .name = "SV_Depth", .kind = .depth, .comp = .f32, .cols = 1, .row = null, .used = 1 },
        else => .{ .name = "SV_Coverage", .kind = .coverage, .comp = .u32, .cols = 1, .row = null, .used = 1 },
    };
}

/// The DXIL interpolation mode of a WGSL one.
fn interpOf(i: interface.Interpolation) signature.Interp {
    return switch (i.type) {
        .flat => .constant,
        .perspective => switch (i.sampling) {
            .centroid => .linear_centroid,
            .sample => .linear_sample,
            else => .linear,
        },
        .linear => switch (i.sampling) {
            .centroid => .linear_noperspective_centroid,
            .sample => .linear_noperspective_sample,
            else => .linear_noperspective,
        },
    };
}

fn compOf(s: TypeId) signature.CompType {
    return switch (s) {
        .f32 => .f32,
        .i32 => .i32,
        else => .u32,
    };
}

fn resolve(replace: *const std.AutoHashMapUnmanaged(u32, Value), v: Value) Value {
    var x = v;
    while (x.kind == .inst) x = replace.get(x.index) orelse break;
    return x;
}

/// Replaces removed phis among `op`'s operands and turns block ids into placed indices.
fn mapOperands(op: *llvm.Op, replace: *const std.AutoHashMapUnmanaged(u32, Value), blocks: []const Blk) void {
    const r = struct {
        fn f(rep: *const std.AutoHashMapUnmanaged(u32, Value), v: *Value) void {
            v.* = resolve(rep, v.*);
        }
    }.f;
    switch (op.*) {
        .binop => |*x| {
            r(replace, &x.lhs);
            r(replace, &x.rhs);
        },
        .cast => |*x| r(replace, &x.value),
        .cmp => |*x| {
            r(replace, &x.lhs);
            r(replace, &x.rhs);
        },
        .select => |*x| {
            r(replace, &x.cond);
            r(replace, &x.if_true);
            r(replace, &x.if_false);
        },
        .load => |*p| r(replace, p),
        .store => |*x| {
            r(replace, &x.ptr);
            r(replace, &x.value);
        },
        .gep => |*x| {
            r(replace, &x.ptr);
            for (@constCast(x.indices)) |*v| r(replace, v);
        },
        .call => |*x| for (@constCast(x.args)) |*v| r(replace, v),
        .br => |*t| t.* = blocks[t.*].placed.?,
        .cond_br => |*x| {
            r(replace, &x.cond);
            x.then = blocks[x.then].placed.?;
            x.@"else" = blocks[x.@"else"].placed.?;
        },
        .ret => |*v| if (v.*) |*x| r(replace, x),
        .alloca, .phi, .@"unreachable" => {},
    }
}
