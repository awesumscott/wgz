//! A reference interpreter for the IR (no textures). It gives each instruction the meaning it has in SPIR-V, and traps where
//! SPIR-V is undefined (integer division by zero, a shift of 32 or more, a float outside the integer range, an index out of
//! range, NaN to integer), so a missing guard in lowering is a trap. `ir_interp_tests.zig` runs the run lines of the cases
//! through it; the SPIR-V execution harness (`src/spirv_exec_tests.zig`) uses it as its third oracle.
//!
//! A case header may hold lines (in the leading `//` run), read by `parseHeader`:
//!   // global NAME = VALUE                 the initial value of a module-scope variable
//!   // run FN(ARG, ...) = RESULT           call FN and compare its result
//!   // run FN(ARG, ...) = RESULT ; NAME = VALUE ; ...   and the named globals afterwards (`=` and no RESULT for a function without one)
//!   // run FN(ARG, ...) = RESULT ~ TOL     floats within TOL (relative, absolute below 1) instead of `run_tolerance`
//!   // trap FN(ARG, ...)                   the call must trap
//! A value is a scalar (`1`, `-2`, `3u`, `1.5`, `nan`, `inf`, `true`) or a parenthesized list of values (a vector, matrix as its
//! columns, array or struct). Stores to module-scope variables after a `discard` have no effect (helper invocations).
const std = @import("std");
const ir = @import("ir.zig");
const types_mod = @import("types.zig");

const Allocator = std.mem.Allocator;

/// A pointer: a variable and the path of indices into it.
pub const Ptr = struct {
    root: union(enum) { local: u32, global: u32 },
    path: []const u32,
};

/// A runtime value. A vector is an `agg` of scalars, a matrix an `agg` of columns. An `f16` operation is computed in `f32` and
/// rounded to `f16` once, which for `+ - * /` and `sqrt` is the correctly rounded `f16` result (`f32` has more than twice the bits).
pub const V = union(enum) {
    b: bool,
    i: i32,
    u: u32,
    /// An `i64` and a `u64`.
    il: i64,
    ul: u64,
    f: f32,
    h: f16,
    agg: []V,
    ptr: Ptr,
};

/// What running can fail with: `Trap` where SPIR-V is undefined (the reason is printed).
pub const Error = error{ Trap, OutOfMemory };

fn trap(comptime fmt: []const u8, args: anytype) Error {
    std.debug.print("trap: " ++ fmt ++ "\n", args);
    return error.Trap;
}

const Frame = struct {
    f: *const ir.Function,
    vals: []V,
    locals: []V,
    args: []const V,
    ret: ?V = null,
};

const Signal = enum { next, brk, cont, ret };

/// The state of one invocation: the module and its module-scope variables.
pub const Machine = struct {
    gpa: Allocator,
    m: *const ir.Module,
    globals: []V,
    discarded: bool = false,
    steps: usize = 0,

    /// A machine whose globals hold their initializers (zero without one), then the values of `initial`. Allocates from
    /// `gpa`, meant to be an arena.
    pub fn init(gpa: Allocator, m: *const ir.Module, initial: []const GlobalValue) Allocator.Error!Machine {
        var mc: Machine = .{ .gpa = gpa, .m = m, .globals = try gpa.alloc(V, m.globals.len) };
        for (m.globals, mc.globals) |g, *v| {
            v.* = if (g.init) |c| try mc.fromValue(m.constants[c].value) else try mc.zeroOf(g.type);
        }
        for (initial) |g| mc.globals[g.global] = try mc.clone(g.value);
        return mc;
    }

    fn tp(mc: *Machine) *const types_mod.Pool {
        return &mc.m.types;
    }

    fn clone(mc: *Machine, v: V) Allocator.Error!V {
        switch (v) {
            .agg => |items| {
                const out = try mc.gpa.alloc(V, items.len);
                for (items, out) |item, *o| o.* = try mc.clone(item);
                return .{ .agg = out };
            },
            else => return v,
        }
    }

    fn zeroOf(mc: *Machine, ty: ir.TypeId) Allocator.Error!V {
        const pool = mc.tp();
        switch (pool.get(ty)) {
            .bool => return .{ .b = false },
            .i32 => return .{ .i = 0 },
            .u32 => return .{ .u = 0 },
            .i64 => return .{ .il = 0 },
            .u64 => return .{ .ul = 0 },
            .f32 => return .{ .f = 0 },
            .f16 => return .{ .h = 0 },
            .vec => |t| return mc.repeat(t.elem, t.n),
            .mat => |t| {
                // Column by column, so that the module's pool needs no column type it lacks.
                const out = try mc.gpa.alloc(V, t.cols);
                for (out) |*o| o.* = try mc.repeat(t.elem, t.rows);
                return .{ .agg = out };
            },
            .array => |t| return mc.repeat(t.elem, t.count orelse 0),
            .@"struct" => |i| {
                const members = pool.structs.items[i].members;
                const out = try mc.gpa.alloc(V, members.len);
                for (members, out) |member, *o| o.* = try mc.zeroOf(member.type);
                return .{ .agg = out };
            },
            else => return .{ .b = false }, // handles
        }
    }

    fn repeat(mc: *Machine, elem: ir.TypeId, n: u32) Allocator.Error!V {
        const out = try mc.gpa.alloc(V, n);
        for (out) |*o| o.* = try mc.zeroOf(elem);
        return .{ .agg = out };
    }

    fn fromValue(mc: *Machine, v: ir.Value) Allocator.Error!V {
        switch (v) {
            .bool => |x| return .{ .b = x },
            .i32 => |x| return .{ .i = x },
            .u32 => |x| return .{ .u = x },
            .i64 => |x| return .{ .il = x },
            .u64 => |x| return .{ .ul = x },
            .f16 => |x| return .{ .h = x },
            .composite => |items| {
                const out = try mc.gpa.alloc(V, items.len);
                for (items, out) |item, *o| o.* = try mc.fromValue(item);
                return .{ .agg = out };
            },
            .splat => |s| {
                const out = try mc.gpa.alloc(V, s.count);
                for (out) |*o| o.* = try mc.fromValue(s.elem.*);
                return .{ .agg = out };
            },
            // f32: IR constants are concrete.
            else => return .{ .f = v.f32 },
        }
    }

    fn deref(mc: *Machine, frame: *Frame, p: Ptr) *V {
        var cur: *V = switch (p.root) {
            .local => |i| &frame.locals[i],
            .global => |g| &mc.globals[g],
        };
        for (p.path) |i| cur = &cur.agg[i];
        return cur;
    }

    // ---- calls ----

    /// Calls function `fi` with `args`; its result, null for none.
    pub fn call(mc: *Machine, fi: ir.FuncId, args: []const V) Error!?V {
        const f = &mc.m.functions[fi];
        var frame: Frame = .{
            .f = f,
            .vals = try mc.gpa.alloc(V, f.insts.len),
            .locals = try mc.gpa.alloc(V, f.locals.len),
            .args = args,
        };
        for (f.locals, frame.locals) |l, *v| v.* = try mc.zeroOf(l.type);
        _ = try mc.block(&frame, f.body);
        return frame.ret;
    }

    fn block(mc: *Machine, frame: *Frame, b: ir.Block) Error!Signal {
        for (b) |id| {
            mc.steps += 1;
            if (mc.steps > 2_000_000) return trap("step budget", .{});
            const in = frame.f.insts[id];
            switch (in.op) {
                .if_ => |i| {
                    const s = try mc.block(frame, if (frame.vals[i.cond].b) i.then else i.else_);
                    if (s != .next) return s;
                },
                .loop => |l| while (true) {
                    const s = try mc.block(frame, l.body);
                    if (s == .brk) break;
                    if (s == .ret) return s;
                    if (try mc.block(frame, l.continuing) == .ret) return .ret;
                },
                .break_ => return .brk,
                .continue_ => return .cont,
                .return_ => |r| {
                    if (r) |v| frame.ret = try mc.clone(frame.vals[v]);
                    return .ret;
                },
                else => if (try mc.inst(frame, in)) |v| {
                    frame.vals[id] = v;
                },
            }
        }
        return .next;
    }

    fn inst(mc: *Machine, frame: *Frame, in: ir.Inst) Error!?V {
        const vals = frame.vals;
        const pool = mc.tp();
        switch (in.op) {
            .constant => |c| return try mc.fromValue(mc.m.constants[c].value),
            .param => |n| return try mc.clone(frame.args[n]),
            .global_ptr => |g| return .{ .ptr = .{ .root = .{ .global = g }, .path = &.{} } },
            .local_ptr => |l| return .{ .ptr = .{ .root = .{ .local = l }, .path = &.{} } },
            .load => |p| return try mc.clone(mc.deref(frame, vals[p].ptr).*),
            .access => |a| return try mc.index(frame, vals[a.base], vals[a.index].u),
            .access_const => |a| return try mc.index(frame, vals[a.base], a.index),
            .swizzle => |s| {
                const out = try mc.gpa.alloc(V, s.n);
                for (out, s.comps[0..s.n]) |*o, c| o.* = vals[s.base].agg[c];
                return .{ .agg = out };
            },
            .splat => |a| {
                const out = try mc.gpa.alloc(V, pool.get(in.type.?).vec.n);
                @memset(out, vals[a]);
                return .{ .agg = out };
            },
            .compose => |parts| {
                var out: std.ArrayList(V) = .empty;
                const flatten = pool.get(in.type.?) == .vec;
                for (parts) |p| {
                    if (flatten and vals[p] == .agg) {
                        for (vals[p].agg) |c| try out.append(mc.gpa, c);
                    } else try out.append(mc.gpa, try mc.clone(vals[p]));
                }
                return .{ .agg = out.items };
            },
            .convert => |a| return try mc.convert(vals[a], pool.scalarOf(in.type.?).?),
            .unary => |u| return try mc.unary(u.op, vals[u.arg]),
            .binary => |b| return try mc.binary(b.op, vals[b.lhs], vals[b.rhs]),
            .select => |s| return try mc.selectV(vals[s.cond], vals[s.if_true], vals[s.if_false]),
            .builtin => |b| return try builtinOf(mc, frame, b.fn_, b.args, vals),
            .call => |c| {
                const args = try mc.gpa.alloc(V, c.args.len);
                for (c.args, args) |a, *o| o.* = vals[a];
                return try mc.call(c.func, args);
            },
            .store => |s| {
                const p = vals[s.ptr].ptr;
                if (mc.discarded and p.root == .global) return null; // a helper invocation writes nothing
                mc.deref(frame, p).* = try mc.clone(vals[s.value]);
                return null;
            },
            .discard => {
                mc.discarded = true;
                return null;
            },
            // One invocation runs alone, so there is nothing to wait for.
            .barrier => return null,
            // The texture instructions; `block` runs the control flow.
            else => return trap("{s} is not interpreted", .{@tagName(in.op)}),
        }
    }

    /// `base[i]` for a pointer (a pointer to the part) or a value (the part).
    fn index(mc: *Machine, frame: *Frame, base: V, i: u32) Error!V {
        if (base == .ptr) {
            const target = mc.deref(frame, base.ptr);
            if (i >= target.agg.len) return trap("index {d} out of range {d}", .{ i, target.agg.len });
            const path = try mc.gpa.alloc(u32, base.ptr.path.len + 1);
            @memcpy(path[0..base.ptr.path.len], base.ptr.path);
            path[base.ptr.path.len] = i;
            return .{ .ptr = .{ .root = base.ptr.root, .path = path } };
        }
        if (i >= base.agg.len) return trap("index {d} out of range {d}", .{ i, base.agg.len });
        return try mc.clone(base.agg[i]);
    }

    fn convert(mc: *Machine, v: V, to: ir.TypeId) Error!V {
        if (v == .agg) {
            const out = try mc.gpa.alloc(V, v.agg.len);
            for (v.agg, out) |item, *o| o.* = try mc.convert(item, to);
            return .{ .agg = out };
        }
        const as_f: f32 = switch (v) {
            .b => |x| if (x) 1 else 0,
            .i => |x| @floatFromInt(x),
            .u => |x| @floatFromInt(x),
            .il => |x| @floatFromInt(x),
            .ul => |x| @floatFromInt(x),
            .f => |x| x,
            .h => |x| x,
            else => unreachable,
        };
        const whole = intValue(v);
        switch (to) {
            .f32 => return .{ .f = as_f },
            // Rounded once from the exact value (an integer through `f64`, which holds every `i32` and `u32`).
            .f16 => return .{ .h = if (whole) |x| @floatCast(@as(f64, @floatFromInt(x))) else @floatCast(as_f) },
            .bool => return .{ .b = if (whole) |x| x != 0 else as_f != 0 },
            .i32 => {
                if (whole) |x| return .{ .i = @truncate(x) };
                const x = v.f;
                if (std.math.isNan(x) or @as(f64, x) <= -2147483649.0 or x >= 2147483648.0) return trap("f32 {d} to i32 out of range", .{x});
                return .{ .i = @intFromFloat(x) };
            },
            .i64 => {
                if (whole) |x| return .{ .il = @truncate(x) };
                const x = v.f;
                if (std.math.isNan(x) or x < -9223372036854775808.0 or x >= 9223372036854775808.0) return trap("f32 {d} to i64 out of range", .{x});
                return .{ .il = @intFromFloat(x) };
            },
            .u64 => {
                if (whole) |x| return .{ .ul = @truncate(@as(u128, @bitCast(x))) };
                const x = v.f;
                if (std.math.isNan(x) or x <= -1.0 or x >= 18446744073709551616.0) return trap("f32 {d} to u64 out of range", .{x});
                return .{ .ul = @intFromFloat(x) };
            },
            else => { // u32
                if (whole) |x| return .{ .u = @truncate(@as(u128, @bitCast(x))) };
                const x = v.f;
                if (std.math.isNan(x) or x <= -1.0 or x >= 4294967296.0) return trap("f32 {d} to u32 out of range", .{x});
                return .{ .u = @intFromFloat(x) };
            },
        }
    }

    /// The integer in `v` as its value (a bool as 0 or 1), null for a float.
    fn intValue(v: V) ?i128 {
        return switch (v) {
            .i => |x| x,
            .u => |x| x,
            .il => |x| x,
            .ul => |x| x,
            .b => |x| @intFromBool(x),
            else => null,
        };
    }

    fn unary(mc: *Machine, op: ir.UnaryOp, v: V) Error!V {
        if (v == .agg) {
            const out = try mc.gpa.alloc(V, v.agg.len);
            for (v.agg, out) |item, *o| o.* = try mc.unary(op, item);
            return .{ .agg = out };
        }
        return switch (op) {
            .neg => switch (v) {
                .i => |x| .{ .i = 0 -% x },
                .il => |x| .{ .il = 0 -% x },
                else => like(v, -fl(v)),
            },
            .not => .{ .b = !v.b },
            .complement => switch (v) {
                .i => |x| .{ .i = ~x },
                .il => |x| .{ .il = ~x },
                .ul => |x| .{ .ul = ~x },
                else => .{ .u = ~v.u },
            },
        };
    }

    fn isMat(v: V) bool {
        return v == .agg and v.agg.len > 0 and v.agg[0] == .agg;
    }

    fn binary(mc: *Machine, op: ir.BinaryOp, a: V, b: V) Error!V {
        if (op == .mul and (isMat(a) or isMat(b))) return mc.product(a, b);
        if (a == .agg or b == .agg) {
            if (a == .agg and b == .agg) {
                const out = try mc.gpa.alloc(V, a.agg.len);
                for (a.agg, b.agg, out) |x, y, *o| o.* = try mc.binary(op, x, y);
                return .{ .agg = out };
            }
            return trap("mixed shapes in a binary operator", .{});
        }
        return scalarBinary(op, a, b);
    }

    /// The matrix products of SPIR-V; scalars and vectors take the other path. Each multiply and add rounds to the component
    /// type, as the GPU's would.
    fn product(mc: *Machine, a: V, b: V) Error!V {
        if (a == .agg and b == .agg and isMat(a) and !isMat(b)) { // mat * vec: sum of columns scaled
            const rows = a.agg[0].agg.len;
            const out = try mc.gpa.alloc(V, rows);
            for (out, 0..) |*o, r| {
                var s = like(b.agg[0], 0);
                for (a.agg, b.agg) |col, x| s = try scalarBinary(.add, s, try scalarBinary(.mul, col.agg[r], x));
                o.* = s;
            }
            return .{ .agg = out };
        }
        if (isMat(b) and a == .agg and !isMat(a)) { // vec * mat: dot with each column
            const out = try mc.gpa.alloc(V, b.agg.len);
            for (out, b.agg) |*o, col| o.* = dotV(a, col);
            return .{ .agg = out };
        }
        if (isMat(a) and isMat(b)) { // mat * mat: a times each column of b
            const out = try mc.gpa.alloc(V, b.agg.len);
            for (out, b.agg) |*o, col| o.* = try mc.product(a, col);
            return .{ .agg = out };
        }
        // matrix and scalar
        const m = if (isMat(a)) a else b;
        const s = if (isMat(a)) b else a;
        const out = try mc.gpa.alloc(V, m.agg.len);
        for (out, m.agg) |*o, col| {
            const inner = try mc.gpa.alloc(V, col.agg.len);
            for (inner, col.agg) |*p, x| p.* = like(x, fl(x) * fl(s));
            o.* = .{ .agg = inner };
        }
        return .{ .agg = out };
    }

    fn selectV(mc: *Machine, cond: V, yes: V, no: V) Error!V {
        if (cond == .agg) {
            const out = try mc.gpa.alloc(V, cond.agg.len);
            for (cond.agg, yes.agg, no.agg, out) |c, y, n, *o| o.* = if (c.b) y else n;
            return .{ .agg = out };
        }
        return try mc.clone(if (cond.b) yes else no);
    }
};

/// `a op b` on scalars. The verifier admits no other operator on each kind, so the last prong of each covers what is left.
fn scalarBinary(op: ir.BinaryOp, a: V, b: V) Error!V {
    switch (a) {
        .b => |x| {
            const y = b.b;
            return .{
                .b = switch (op) {
                    .bit_and => x and y,
                    .bit_or => x or y,
                    .eq => x == y,
                    else => x != y, // ne
                },
            };
        },
        .i => |x| switch (op) {
            .shl, .shr => {
                if (b.u >= 32) return trap("shift by {d}", .{b.u});
                const s: u5 = @intCast(b.u);
                return .{ .i = if (op == .shl) x << s else x >> s };
            },
            .add => return .{ .i = x +% b.i },
            .sub => return .{ .i = x -% b.i },
            .mul => return .{ .i = x *% b.i },
            .div, .rem => {
                const y = b.i;
                if (y == 0 or (x == std.math.minInt(i32) and y == -1)) return trap("i32 {s} {d} by {d}", .{ @tagName(op), x, y });
                return .{ .i = if (op == .div) @divTrunc(x, y) else @rem(x, y) };
            },
            .bit_and => return .{ .i = x & b.i },
            .bit_or => return .{ .i = x | b.i },
            .bit_xor => return .{ .i = x ^ b.i },
            .eq => return .{ .b = x == b.i },
            .ne => return .{ .b = x != b.i },
            .lt => return .{ .b = x < b.i },
            .le => return .{ .b = x <= b.i },
            .gt => return .{ .b = x > b.i },
            .ge => return .{ .b = x >= b.i },
        },
        .u => |x| switch (op) {
            .shl, .shr => {
                if (b.u >= 32) return trap("shift by {d}", .{b.u});
                const s: u5 = @intCast(b.u);
                return .{ .u = if (op == .shl) x << s else x >> s };
            },
            .add => return .{ .u = x +% b.u },
            .sub => return .{ .u = x -% b.u },
            .mul => return .{ .u = x *% b.u },
            .div, .rem => {
                if (b.u == 0) return trap("u32 {s} {d} by 0", .{ @tagName(op), x });
                return .{ .u = if (op == .div) x / b.u else x % b.u };
            },
            .bit_and => return .{ .u = x & b.u },
            .bit_or => return .{ .u = x | b.u },
            .bit_xor => return .{ .u = x ^ b.u },
            .eq => return .{ .b = x == b.u },
            .ne => return .{ .b = x != b.u },
            .lt => return .{ .b = x < b.u },
            .le => return .{ .b = x <= b.u },
            .gt => return .{ .b = x > b.u },
            .ge => return .{ .b = x >= b.u },
        },
        .il => |x| switch (op) {
            .shl, .shr => {
                if (b.u >= 64) return trap("shift by {d}", .{b.u});
                const s: u6 = @intCast(b.u);
                return .{ .il = if (op == .shl) x << s else x >> s };
            },
            .add => return .{ .il = x +% b.il },
            .sub => return .{ .il = x -% b.il },
            .mul => return .{ .il = x *% b.il },
            .div, .rem => {
                const y = b.il;
                if (y == 0 or (x == std.math.minInt(i64) and y == -1)) return trap("i64 {s} {d} by {d}", .{ @tagName(op), x, y });
                return .{ .il = if (op == .div) @divTrunc(x, y) else @rem(x, y) };
            },
            .bit_and => return .{ .il = x & b.il },
            .bit_or => return .{ .il = x | b.il },
            .bit_xor => return .{ .il = x ^ b.il },
            .eq => return .{ .b = x == b.il },
            .ne => return .{ .b = x != b.il },
            .lt => return .{ .b = x < b.il },
            .le => return .{ .b = x <= b.il },
            .gt => return .{ .b = x > b.il },
            .ge => return .{ .b = x >= b.il },
        },
        .ul => |x| switch (op) {
            .shl, .shr => {
                if (b.u >= 64) return trap("shift by {d}", .{b.u});
                const s: u6 = @intCast(b.u);
                return .{ .ul = if (op == .shl) x << s else x >> s };
            },
            .add => return .{ .ul = x +% b.ul },
            .sub => return .{ .ul = x -% b.ul },
            .mul => return .{ .ul = x *% b.ul },
            .div, .rem => {
                if (b.ul == 0) return trap("u64 {s} {d} by 0", .{ @tagName(op), x });
                return .{ .ul = if (op == .div) x / b.ul else x % b.ul };
            },
            .bit_and => return .{ .ul = x & b.ul },
            .bit_or => return .{ .ul = x | b.ul },
            .bit_xor => return .{ .ul = x ^ b.ul },
            .eq => return .{ .b = x == b.ul },
            .ne => return .{ .b = x != b.ul },
            .lt => return .{ .b = x < b.ul },
            .le => return .{ .b = x <= b.ul },
            .gt => return .{ .b = x > b.ul },
            .ge => return .{ .b = x >= b.ul },
        },
        else => {
            const x = fl(a);
            const y = fl(b);
            switch (op) {
                .add => return like(a, x + y),
                .sub => return like(a, x - y),
                .mul => return like(a, x * y),
                .div => return like(a, x / y),
                .rem => return like(a, @rem(x, y)),
                .eq => return .{ .b = x == y },
                .ne => return .{ .b = x != y },
                .lt => return .{ .b = x < y },
                .le => return .{ .b = x <= y },
                .gt => return .{ .b = x > y },
                else => return .{ .b = x >= y }, // ge
            }
        },
    }
}

// ---- built-in functions ----

fn scalarOrd(a: V, b: V) std.math.Order {
    return switch (a) {
        .i => std.math.order(a.i, b.i),
        .u => std.math.order(a.u, b.u),
        .il => std.math.order(a.il, b.il),
        .ul => std.math.order(a.ul, b.ul),
        else => std.math.order(fl(a), fl(b)),
    };
}

fn zipN(mc: *Machine, args: []const V, comptime f: fn ([]const V) V) Allocator.Error!V {
    if (args[0] != .agg) return f(args);
    const out = try mc.gpa.alloc(V, args[0].agg.len);
    const parts = try mc.gpa.alloc(V, args.len);
    for (out, 0..) |*o, i| {
        for (args, parts) |a, *p| p.* = a.agg[i];
        o.* = f(parts);
    }
    return .{ .agg = out };
}

/// The float in `v` (an `f32` or an `f16`) as an `f32`.
fn fl(v: V) f32 {
    return switch (v) {
        .h => |x| x,
        else => v.f,
    };
}

/// The float `x` as a value of the float type of `kind` (`f32` or `f16`), rounded to it.
fn like(kind: V, x: f32) V {
    return switch (kind) {
        .h => .{ .h = @floatCast(x) },
        else => .{ .f = x },
    };
}

fn applyFloat(comptime kind: ir.BuiltinFn) fn ([]const V) V {
    return struct {
        fn f(a: []const V) V {
            const x = fl(a[0]);
            return like(a[0], switch (kind) {
                .cos => @cos(x),
                .cosh => std.math.cosh(x),
                .sin => @sin(x),
                .exp => @exp(x),
                .log => @log(x),
                .floor => @floor(x),
                .fract => x - @floor(x),
                .round => roundEven(x),
                .sqrt => @sqrt(x),
                .inverseSqrt => 1.0 / @sqrt(x),
                .abs => @abs(x),
                .pow => std.math.pow(f32, x, fl(a[1])),
                .atan2 => std.math.atan2(x, fl(a[1])),
                .step => if (fl(a[1]) < x) 0 else 1,
                .fwidth => 0,
                else => unreachable,
            });
        }
    }.f;
}

/// The integer nearest to `x`, halfway cases to the even one (WGSL's `round`, `GLSL.std.450 RoundEven`).
fn roundEven(x: f32) f32 {
    const f = @floor(x);
    const d = x - f;
    if (d != 0.5) return @round(x);
    return if (@mod(f, 2.0) == 0) f else f + 1;
}

fn minmax(comptime is_max: bool) fn ([]const V) V {
    return struct {
        fn f(a: []const V) V {
            const o = scalarOrd(a[0], a[1]);
            return if ((o == .lt) == is_max) a[1] else a[0];
        }
    }.f;
}

fn clampF(a: []const V) V {
    const lo = if (scalarOrd(a[0], a[1]) == .lt) a[1] else a[0];
    return if (scalarOrd(lo, a[2]) == .gt) a[2] else lo;
}

fn mixF(a: []const V) V {
    return like(a[0], fl(a[0]) * (1 - fl(a[2])) + fl(a[1]) * fl(a[2]));
}

fn smoothF(a: []const V) V {
    const t = std.math.clamp((fl(a[2]) - fl(a[0])) / (fl(a[1]) - fl(a[0])), 0, 1);
    return like(a[0], t * t * (3 - 2 * t));
}

fn absF(a: []const V) V {
    return switch (a[0]) {
        .i => |x| .{ .i = if (x < 0) 0 -% x else x },
        .il => |x| .{ .il = if (x < 0) 0 -% x else x },
        .u, .ul => a[0],
        else => like(a[0], @abs(fl(a[0]))),
    };
}

/// The dot product of two float vectors, each multiply and add rounded to their component type.
fn dotV(x: V, y: V) V {
    var s = like(x.agg[0], 0);
    for (x.agg, y.agg) |p, q| s = like(p, fl(s) + fl(like(p, fl(p) * fl(q))));
    return s;
}

fn builtinOf(mc: *Machine, frame: *Frame, f: ir.BuiltinFn, args: []const ir.InstId, vals: []V) Error!V {
    const a = try mc.gpa.alloc(V, args.len);
    for (args, a) |id, *o| o.* = vals[id];
    switch (f) {
        inline .cos, .cosh, .sin, .exp, .log, .floor, .fract, .round, .sqrt, .inverseSqrt, .pow, .atan2, .step, .fwidth => |k| return zipN(mc, a, applyFloat(k)),
        .abs => return zipN(mc, a, absF),
        .max => return zipN(mc, a, minmax(true)),
        .min => return zipN(mc, a, minmax(false)),
        .clamp => return zipN(mc, a, clampF),
        .mix => return zipN(mc, a, mixF),
        .smoothstep => return zipN(mc, a, smoothF),
        .dot => {
            // Integer dot products wrap, like the multiplications and additions they are.
            var sum: V = switch (a[0].agg[0]) {
                .i => .{ .i = 0 },
                .u => .{ .u = 0 },
                .il => .{ .il = 0 },
                .ul => .{ .ul = 0 },
                else => |x| like(x, 0),
            };
            for (a[0].agg, a[1].agg) |p, q| sum = try scalarBinary(.add, sum, try scalarBinary(.mul, p, q));
            return sum;
        },
        .length => {
            if (a[0] != .agg) return like(a[0], @abs(fl(a[0])));
            return like(a[0].agg[0], @sqrt(fl(dotV(a[0], a[0]))));
        },
        .normalize => {
            const len = @sqrt(fl(dotV(a[0], a[0])));
            const out = try mc.gpa.alloc(V, a[0].agg.len);
            for (out, a[0].agg) |*o, x| o.* = like(x, fl(x) / len);
            return .{ .agg = out };
        },
        .reflect => {
            const d = 2 * fl(dotV(a[0], a[1]));
            const out = try mc.gpa.alloc(V, a[0].agg.len);
            for (out, a[0].agg, a[1].agg) |*o, x, n| o.* = like(x, fl(x) - d * fl(n));
            return .{ .agg = out };
        },
        .cross => {
            const x = a[0].agg;
            const y = a[1].agg;
            const out = try mc.gpa.alloc(V, 3);
            for (out, 0..) |*o, i| {
                const j = (i + 1) % 3;
                const k = (i + 2) % 3;
                o.* = like(x[0], fl(x[j]) * fl(y[k]) - fl(x[k]) * fl(y[j]));
            }
            return .{ .agg = out };
        },
        .arrayLength => return .{ .u = @intCast(mc.deref(frame, vals[args[0]].ptr).agg.len) },
    }
}

// ---- values in case headers ----

/// A value for a module-scope variable.
pub const GlobalValue = struct { global: ir.GlobalId, value: V };

/// One `// run` or `// trap` line.
pub const Run = struct {
    /// The line after `//`, for messages.
    line: []const u8,
    trap: bool,
    func: ir.FuncId,
    args: []const V,
    /// The expected result; null for a trap or a function without one.
    result: ?V,
    /// The expected values of globals after the call.
    globals: []const GlobalValue,
    /// How close floats must come to `result`: `run_tolerance`, or the `~ TOL` after the result.
    tolerance: f32 = run_tolerance,
};

/// The run lines of a case and the globals they start from.
pub const Header = struct {
    /// The `// global` lines.
    globals: []const GlobalValue,
    runs: []const Run,
};

/// Why a header line could not be read.
pub const HeaderError = error{ BadHeader, Overflow, InvalidCharacter, OutOfMemory };

const Parser = struct {
    gpa: Allocator,
    pool: *const types_mod.Pool,
    text: []const u8,
    at: usize = 0,

    fn skip(p: *Parser) void {
        while (p.at < p.text.len and p.text[p.at] == ' ') p.at += 1;
    }

    fn eat(p: *Parser, c: u8) bool {
        p.skip();
        if (p.at < p.text.len and p.text[p.at] == c) {
            p.at += 1;
            return true;
        }
        return false;
    }

    fn token(p: *Parser) []const u8 {
        p.skip();
        const start = p.at;
        while (p.at < p.text.len and std.mem.indexOfScalar(u8, ",();= ", p.text[p.at]) == null) p.at += 1;
        return p.text[start..p.at];
    }

    fn value(p: *Parser, ty: ir.TypeId) HeaderError!V {
        switch (p.pool.get(ty)) {
            .bool => return .{ .b = std.mem.eql(u8, p.token(), "true") },
            .i32 => return .{ .i = try std.fmt.parseInt(i32, std.mem.trimEnd(u8, p.token(), "i"), 10) },
            .u32 => return .{ .u = try std.fmt.parseInt(u32, std.mem.trimEnd(u8, p.token(), "u"), 10) },
            .i64 => return .{ .il = try std.fmt.parseInt(i64, std.mem.trimEnd(u8, p.token(), "li"), 10) },
            .u64 => return .{ .ul = try std.fmt.parseInt(u64, std.mem.trimEnd(u8, p.token(), "lu"), 10) },
            .f32 => {
                const t = p.token();
                const suffixed = std.mem.endsWith(u8, t, "f") and !std.mem.endsWith(u8, t, "inf");
                return .{ .f = try std.fmt.parseFloat(f32, if (suffixed) t[0 .. t.len - 1] else t) };
            },
            .f16 => return .{ .h = try std.fmt.parseFloat(f16, std.mem.trimEnd(u8, p.token(), "h")) },
            else => return p.list(.{ .type = ty }),
        }
    }

    /// A parenthesized list: the parts of a composite of type `of.type`, or a matrix column of `of.column`s.
    fn list(p: *Parser, of: Part) HeaderError!V {
        if (!p.eat('(')) return error.BadHeader;
        var items: std.ArrayList(V) = .empty;
        var k: u32 = 0;
        while (!p.eat(')')) : (k += 1) {
            if (k > 0 and !p.eat(',')) return error.BadHeader;
            const item = switch (of) {
                .column => |elem| try p.value(elem),
                .type => |ty| switch (partOf(p.pool, ty, k)) {
                    .type => |t| try p.value(t),
                    .column => try p.list(partOf(p.pool, ty, k)),
                },
            };
            try items.append(p.gpa, item);
        }
        return .{ .agg = items.items };
    }

    fn global(p: *Parser, m: *const ir.Module) HeaderError!GlobalValue {
        const gi = try globalIndex(m, p.token());
        if (!p.eat('=')) return error.BadHeader;
        return .{ .global = gi, .value = try p.value(m.globals[gi].type) };
    }
};

/// What a part of a composite value is: a value of a type, or a matrix column of a scalar type. A column is no type of its own
/// here, so reading a header never adds a type to the module's pool.
const Part = union(enum) { type: ir.TypeId, column: ir.TypeId };

fn partOf(pool: *const types_mod.Pool, ty: ir.TypeId, k: u32) Part {
    return switch (pool.get(ty)) {
        .vec => |t| .{ .type = t.elem },
        .mat => |t| .{ .column = t.elem },
        .array => |t| .{ .type = t.elem },
        else => .{ .type = pool.structInfo(ty).members[k].type },
    };
}

fn globalIndex(m: *const ir.Module, name: []const u8) HeaderError!u32 {
    for (m.globals, 0..) |g, i| if (std.mem.eql(u8, g.name, name)) return @intCast(i);
    return error.BadHeader;
}

fn funcIndex(m: *const ir.Module, name: []const u8) HeaderError!u32 {
    for (m.functions, 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return @intCast(i);
    return error.BadHeader;
}

/// Reads the `// global`, `// run` and `// trap` lines of `text`, the source `m` was compiled from. Allocates from `gpa`, meant
/// to be an arena. `m` is left as it is: its pool may not take new types, since its allocator does not outlive `compile`.
pub fn parseHeader(gpa: Allocator, m: *const ir.Module, text: []const u8) HeaderError!Header {
    const pool = &m.types;
    var globals: std.ArrayList(GlobalValue) = .empty;
    var runs: std.ArrayList(Run) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "//")) break;
        const body = std.mem.trim(u8, line[2..], " ");
        if (std.mem.startsWith(u8, body, "global ")) {
            var p: Parser = .{ .gpa = gpa, .pool = pool, .text = body["global ".len..] };
            try globals.append(gpa, try p.global(m));
            continue;
        }
        const is_run = std.mem.startsWith(u8, body, "run ");
        if (!is_run and !std.mem.startsWith(u8, body, "trap ")) continue;
        var p: Parser = .{ .gpa = gpa, .pool = pool, .text = body[if (is_run) 4 else 5..] };
        const fi = try funcIndex(m, p.token());
        const f = &m.functions[fi];
        if (!p.eat('(')) return error.BadHeader;
        const args = try gpa.alloc(V, f.params.len);
        for (f.params, args, 0..) |param, *a, k| {
            if (k > 0 and !p.eat(',')) return error.BadHeader;
            a.* = try p.value(param.type);
        }
        if (!p.eat(')')) return error.BadHeader;
        var run: Run = .{ .line = body, .trap = !is_run, .func = fi, .args = args, .result = null, .globals = &.{} };
        if (is_run) {
            if (!p.eat('=')) return error.BadHeader;
            if (f.result) |rt| run.result = try p.value(rt);
            if (p.eat('~')) run.tolerance = try std.fmt.parseFloat(f32, p.token());
            var after: std.ArrayList(GlobalValue) = .empty;
            while (p.eat(';')) try after.append(gpa, try p.global(m));
            run.globals = after.items;
        }
        try runs.append(gpa, run);
    }
    return .{ .globals = globals.items, .runs = runs.items };
}

fn floatsAgree(a: f32, b: f32, tolerance: f32) bool {
    return a == b or @abs(a - b) <= tolerance * @max(1.0, @abs(a)) or (std.math.isNan(a) and std.math.isNan(b));
}

/// The relative tolerance of a run line's floats.
pub const run_tolerance: f32 = 1e-5;

/// Whether `a` and `b` agree: integers and bools exactly, floats within `tolerance` relative to `a` (absolute below 1), NaN
/// with NaN.
pub fn approxEqual(a: V, b: V, tolerance: f32) bool {
    return switch (a) {
        .b => b == .b and a.b == b.b,
        .i => b == .i and a.i == b.i,
        .u => b == .u and a.u == b.u,
        .il => b == .il and a.il == b.il,
        .ul => b == .ul and a.ul == b.ul,
        .f => b == .f and floatsAgree(a.f, b.f, tolerance),
        .h => b == .h and floatsAgree(a.h, b.h, tolerance),
        .agg => |items| b == .agg and items.len == b.agg.len and for (items, b.agg) |x, y| {
            if (!approxEqual(x, y, tolerance)) break false;
        } else true,
        .ptr => false,
    };
}
