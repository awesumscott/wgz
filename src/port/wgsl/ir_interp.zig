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

/// A runtime value. A vector is an `agg` of scalars, a matrix an `agg` of columns.
pub const V = union(enum) {
    b: bool,
    i: i32,
    u: u32,
    f: f32,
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

    fn tp(mc: *Machine) *types_mod.Pool {
        return @constCast(&mc.m.types);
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
            .f32 => return .{ .f = 0 },
            .vec => |t| return mc.repeat(t.elem, t.n),
            .mat => |t| {
                const col = try pool.vec(t.rows, t.elem);
                return mc.repeat(col, t.cols);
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
            .f32 => |x| return .{ .f = x },
            .abstract_int, .abstract_float => return .{ .b = false },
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
            .access => |a| return try mc.index(frame, vals[a.base], try mc.indexOf(vals[a.index])),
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
            .builtin => |b| {
                if (b.fn_ == .arrayLength) return .{ .u = @intCast(mc.deref(frame, vals[b.args[0]].ptr).agg.len) };
                return try builtinOf(mc, b.fn_, b.args, vals);
            },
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
            .sample, .load_texel, .store_texel, .dimensions => return trap("textures are not interpreted", .{}),
            .if_, .loop, .break_, .continue_, .return_ => unreachable, // handled by `block`
        }
    }

    fn indexOf(_: *Machine, v: V) Error!u32 {
        return switch (v) {
            .i => |x| if (x < 0) trap("negative index {d}", .{x}) else @intCast(x),
            else => v.u,
        };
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
            .f => |x| x,
            else => unreachable,
        };
        switch (to) {
            .f32 => return .{ .f = as_f },
            .bool => return .{ .b = switch (v) {
                .b => |x| x,
                .i => |x| x != 0,
                .u => |x| x != 0,
                else => v.f != 0,
            } },
            .i32 => switch (v) {
                .f => |x| {
                    if (std.math.isNan(x) or @as(f64, x) <= -2147483649.0 or x >= 2147483648.0) return trap("f32 {d} to i32 out of range", .{x});
                    return .{ .i = @intFromFloat(x) };
                },
                .u => |x| return .{ .i = @bitCast(x) },
                else => return .{ .i = @intFromFloat(as_f) },
            },
            else => switch (v) { // u32
                .f => |x| {
                    if (std.math.isNan(x) or x <= -1.0 or x >= 4294967296.0) return trap("f32 {d} to u32 out of range", .{x});
                    return .{ .u = @intFromFloat(x) };
                },
                .i => |x| return .{ .u = @bitCast(x) },
                else => return .{ .u = @intFromFloat(as_f) },
            },
        }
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
                else => .{ .f = -v.f },
            },
            .not => .{ .b = !v.b },
            .complement => switch (v) {
                .i => |x| .{ .i = ~x },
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

    /// The matrix products of SPIR-V; scalars and vectors take the other path.
    fn product(mc: *Machine, a: V, b: V) Error!V {
        const dot = struct {
            fn f(x: []const V, y: []const V) f32 {
                var s: f32 = 0;
                for (x, y) |p, q| s += p.f * q.f;
                return s;
            }
        }.f;
        if (a == .agg and b == .agg and isMat(a) and !isMat(b)) { // mat * vec: sum of columns scaled
            const rows = a.agg[0].agg.len;
            const out = try mc.gpa.alloc(V, rows);
            for (out, 0..) |*o, r| {
                var s: f32 = 0;
                for (a.agg, b.agg) |col, x| s += col.agg[r].f * x.f;
                o.* = .{ .f = s };
            }
            return .{ .agg = out };
        }
        if (isMat(b) and a == .agg and !isMat(a)) { // vec * mat: dot with each column
            const out = try mc.gpa.alloc(V, b.agg.len);
            for (out, b.agg) |*o, col| o.* = .{ .f = dot(a.agg, col.agg) };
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
            for (inner, col.agg) |*p, x| p.* = .{ .f = x.f * s.f };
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

fn scalarBinary(op: ir.BinaryOp, a: V, b: V) Error!V {
    switch (a) {
        .b => |x| {
            const y = b.b;
            return .{ .b = switch (op) {
                .bit_and => x and y,
                .bit_or => x or y,
                .eq => x == y,
                .ne => x != y,
                else => return trap("bool operator {s}", .{@tagName(op)}),
            } };
        },
        .i => |x| {
            if (op == .shl or op == .shr) {
                if (b.u >= 32) return trap("shift by {d}", .{b.u});
                const s: u5 = @intCast(b.u);
                return .{ .i = if (op == .shl) x << s else x >> s };
            }
            const y = b.i;
            switch (op) {
                .add => return .{ .i = x +% y },
                .sub => return .{ .i = x -% y },
                .mul => return .{ .i = x *% y },
                .div, .rem => {
                    if (y == 0 or (x == std.math.minInt(i32) and y == -1)) return trap("i32 {s} {d} by {d}", .{ @tagName(op), x, y });
                    return .{ .i = if (op == .div) @divTrunc(x, y) else @rem(x, y) };
                },
                .bit_and => return .{ .i = x & y },
                .bit_or => return .{ .i = x | y },
                .bit_xor => return .{ .i = x ^ y },
                .eq => return .{ .b = x == y },
                .ne => return .{ .b = x != y },
                .lt => return .{ .b = x < y },
                .le => return .{ .b = x <= y },
                .gt => return .{ .b = x > y },
                .ge => return .{ .b = x >= y },
                .shl, .shr => unreachable,
            }
        },
        .u => |x| {
            if (op == .shl or op == .shr) {
                if (b.u >= 32) return trap("shift by {d}", .{b.u});
                const s: u5 = @intCast(b.u);
                return .{ .u = if (op == .shl) x << s else x >> s };
            }
            const y = b.u;
            switch (op) {
                .add => return .{ .u = x +% y },
                .sub => return .{ .u = x -% y },
                .mul => return .{ .u = x *% y },
                .div, .rem => {
                    if (y == 0) return trap("u32 {s} {d} by 0", .{ @tagName(op), x });
                    return .{ .u = if (op == .div) x / y else x % y };
                },
                .bit_and => return .{ .u = x & y },
                .bit_or => return .{ .u = x | y },
                .bit_xor => return .{ .u = x ^ y },
                .eq => return .{ .b = x == y },
                .ne => return .{ .b = x != y },
                .lt => return .{ .b = x < y },
                .le => return .{ .b = x <= y },
                .gt => return .{ .b = x > y },
                .ge => return .{ .b = x >= y },
                .shl, .shr => unreachable,
            }
        },
        .f => |x| {
            const y = b.f;
            switch (op) {
                .add => return .{ .f = x + y },
                .sub => return .{ .f = x - y },
                .mul => return .{ .f = x * y },
                .div => return .{ .f = x / y },
                .rem => return .{ .f = @rem(x, y) },
                .eq => return .{ .b = x == y },
                .ne => return .{ .b = x != y },
                .lt => return .{ .b = x < y },
                .le => return .{ .b = x <= y },
                .gt => return .{ .b = x > y },
                .ge => return .{ .b = x >= y },
                else => return trap("float operator {s}", .{@tagName(op)}),
            }
        },
        else => return trap("operator on a non-scalar", .{}),
    }
}

// ---- built-in functions ----

fn scalarOrd(a: V, b: V) std.math.Order {
    return switch (a) {
        .i => std.math.order(a.i, b.i),
        .u => std.math.order(a.u, b.u),
        else => std.math.order(a.f, b.f),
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

fn fl(v: V) f32 {
    return v.f;
}

fn applyFloat(comptime kind: ir.BuiltinFn) fn ([]const V) V {
    return struct {
        fn f(a: []const V) V {
            const x = fl(a[0]);
            return .{ .f = switch (kind) {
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
            } };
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
    return .{ .f = a[0].f * (1 - a[2].f) + a[1].f * a[2].f };
}

fn smoothF(a: []const V) V {
    const t = std.math.clamp((a[2].f - a[0].f) / (a[1].f - a[0].f), 0, 1);
    return .{ .f = t * t * (3 - 2 * t) };
}

fn absF(a: []const V) V {
    return switch (a[0]) {
        .i => |x| .{ .i = if (x < 0) 0 -% x else x },
        .u => a[0],
        else => .{ .f = @abs(a[0].f) },
    };
}

fn dotV(x: V, y: V) f32 {
    var s: f32 = 0;
    for (x.agg, y.agg) |p, q| s += p.f * q.f;
    return s;
}

fn builtinOf(mc: *Machine, f: ir.BuiltinFn, args: []const ir.InstId, vals: []V) Error!V {
    const a = try mc.gpa.alloc(V, args.len);
    for (args, a) |id, *o| o.* = vals[id];
    switch (f) {
        .cos, .cosh, .sin, .exp, .log, .floor, .fract, .round, .sqrt, .inverseSqrt, .pow, .atan2, .step, .fwidth => switch (f) {
            inline .cos, .cosh, .sin, .exp, .log, .floor, .fract, .round, .sqrt, .inverseSqrt, .pow, .atan2, .step, .fwidth => |k| return zipN(mc, a, applyFloat(k)),
            else => unreachable,
        },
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
                else => .{ .f = 0 },
            };
            for (a[0].agg, a[1].agg) |p, q| sum = try scalarBinary(.add, sum, try scalarBinary(.mul, p, q));
            return sum;
        },
        .length => return .{ .f = if (a[0] == .agg) @sqrt(dotV(a[0], a[0])) else @abs(a[0].f) },
        .normalize => {
            const len = @sqrt(dotV(a[0], a[0]));
            const out = try mc.gpa.alloc(V, a[0].agg.len);
            for (out, a[0].agg) |*o, x| o.* = .{ .f = x.f / len };
            return .{ .agg = out };
        },
        .reflect => {
            const d = 2 * dotV(a[0], a[1]);
            const out = try mc.gpa.alloc(V, a[0].agg.len);
            for (out, a[0].agg, a[1].agg) |*o, x, n| o.* = .{ .f = x.f - d * n.f };
            return .{ .agg = out };
        },
        .cross => {
            const x = a[0].agg;
            const y = a[1].agg;
            const out = try mc.gpa.alloc(V, 3);
            out[0] = .{ .f = x[1].f * y[2].f - x[2].f * y[1].f };
            out[1] = .{ .f = x[2].f * y[0].f - x[0].f * y[2].f };
            out[2] = .{ .f = x[0].f * y[1].f - x[1].f * y[0].f };
            return .{ .agg = out };
        },
        .arrayLength => return trap("arrayLength needs the frame", .{}),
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
    pool: *types_mod.Pool,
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
            .f32 => {
                const t = p.token();
                const suffixed = std.mem.endsWith(u8, t, "f") and !std.mem.endsWith(u8, t, "inf");
                return .{ .f = try std.fmt.parseFloat(f32, if (suffixed) t[0 .. t.len - 1] else t) };
            },
            else => {
                if (!p.eat('(')) return error.BadHeader;
                var items: std.ArrayList(V) = .empty;
                var k: u32 = 0;
                while (!p.eat(')')) : (k += 1) {
                    if (k > 0 and !p.eat(',')) return error.BadHeader;
                    try items.append(p.gpa, try p.value(try partType(p.pool, ty, k)));
                }
                return .{ .agg = items.items };
            },
        }
    }

    fn global(p: *Parser, m: *const ir.Module) HeaderError!GlobalValue {
        const gi = try globalIndex(m, p.token());
        if (!p.eat('=')) return error.BadHeader;
        return .{ .global = gi, .value = try p.value(m.globals[gi].type) };
    }
};

fn partType(pool: *types_mod.Pool, ty: ir.TypeId, k: u32) Allocator.Error!ir.TypeId {
    return switch (pool.get(ty)) {
        .vec => |t| t.elem,
        .mat => |t| try pool.vec(t.rows, t.elem),
        .array => |t| t.elem,
        else => pool.structInfo(ty).members[k].type,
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
/// to be an arena. Composite values may add vector types to `m`'s pool.
pub fn parseHeader(gpa: Allocator, m: *const ir.Module, text: []const u8) HeaderError!Header {
    const pool: *types_mod.Pool = @constCast(&m.types);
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

/// The relative tolerance of a run line's floats.
pub const run_tolerance: f32 = 1e-5;

/// Whether `a` and `b` agree: integers and bools exactly, floats within `tolerance` relative to `a` (absolute below 1), NaN
/// with NaN.
pub fn approxEqual(a: V, b: V, tolerance: f32) bool {
    return switch (a) {
        .b => b == .b and a.b == b.b,
        .i => b == .i and a.i == b.i,
        .u => b == .u and a.u == b.u,
        .f => b == .f and (a.f == b.f or @abs(a.f - b.f) <= tolerance * @max(1.0, @abs(a.f)) or (std.math.isNan(a.f) and std.math.isNan(b.f))),
        .agg => |items| b == .agg and items.len == b.agg.len and for (items, b.agg) |x, y| {
            if (!approxEqual(x, y, tolerance)) break false;
        } else true,
        .ptr => false,
    };
}
