//! A structural check of a decoded DXIL module (`decode.zig`): the invariants the emitter keeps, in the wgz test module on any
//! host, where DXC's validator (`dxil_val_tests.zig`) runs only on x86_64 Linux. It mirrors `spirv/check.zig`.
//!
//! - The module defines one function, the entry point, `void ()`, which `dx.entryPoints` names; every other function is a `dx.op`
//!   declaration, called with a constant `i32` opcode first.
//! - Every block ends in its one terminator; a phi comes before the block's other instructions, and names each predecessor once;
//!   every block but the first has a predecessor; allocas are in the first block.
//! - Every operand is defined before its use on every path: in an earlier position of its block or in a block that dominates it
//!   (for a phi operand, one that dominates the incoming block's end).
//! - Types agree: a binary operator's operands and result share a type, and the float operators take floats and the bitwise
//!   ones integers; a comparison's operands share a type (`fcmp` floats, `icmp` integers) and it gives `i1`; a select's condition
//!   is `i1` and its arms have its type; casts go between the types their opcode names; a load gives its pointer's pointee, a
//!   store writes it, a `getelementptr` indexes its pointer's pointee with `i32`s; a call's arguments have its parameters' types;
//!   an extractvalue takes a member of a struct and has its type; a conditional branch tests an `i1`.
const std = @import("std");
const llvm = @import("llvm.zig");
const text = @import("text.zig");

const Allocator = std.mem.Allocator;
const Value = llvm.Value;

/// What is wrong with a module; null when it is well formed. The message is allocated in `gpa`, meant to be an arena.
pub fn check(gpa: Allocator, m: *const llvm.Module) Allocator.Error!?[]const u8 {
    var c: Checker = .{ .gpa = gpa, .m = m };
    c.run() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return c.message,
    };
    return null;
}

/// Fails (printing the problem and the module's listing) unless `m` passes `check`. `gpa` is meant to be an arena, as for `check`.
pub fn expectValid(gpa: Allocator, name: []const u8, m: *const llvm.Module) !void {
    const problem = if (try check(gpa, m)) |msg| try std.fmt.allocPrint(gpa, "{s}: {s}\n{s}", .{ name, msg, try text.listing(gpa, m) }) else "";
    try std.testing.expectEqualStrings("", problem);
}

const Checker = struct {
    gpa: Allocator,
    m: *const llvm.Module,
    message: []const u8 = "",
    body: *const llvm.Body = undefined,
    /// For each instruction, its block and position (null when it is in none).
    where: []?struct { block: u32, pos: u32 } = &.{},
    preds: [][]const u32 = &.{},
    /// `dom[b][d]`: block `d` dominates block `b`.
    dom: [][]bool = &.{},

    fn fail(c: *Checker, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, Invalid } {
        c.message = try std.fmt.allocPrint(c.gpa, fmt, args);
        return error.Invalid;
    }

    fn typeOf(c: *const Checker, v: Value) llvm.TypeId {
        return c.m.typeOf(c.body, v);
    }

    fn ty(c: *const Checker, t: llvm.TypeId) llvm.Type {
        return c.m.types.items[t];
    }

    fn run(c: *Checker) error{ OutOfMemory, Invalid }!void {
        const m = c.m;
        var entry: ?u32 = null;
        for (m.functions.items, 0..) |f, i| {
            if (f.body == null) {
                if (!std.mem.startsWith(u8, f.name, "dx.op.")) return c.fail("declaration {s} is not a dx.op function", .{f.name});
                continue;
            }
            if (entry != null) return c.fail("a second defined function, {s}", .{f.name});
            entry = @intCast(i);
            const ft = c.ty(f.type).function;
            if (ft.params.len != 0 or c.ty(ft.ret) != .void) return c.fail("entry point {s} is not void ()", .{f.name});
        }
        const fi = entry orelse return c.fail("no defined function", .{});
        const named = for (m.named.items) |n| {
            if (std.mem.eql(u8, n.name, "dx.entryPoints")) break n;
        } else return c.fail("no dx.entryPoints", .{});
        const ep = m.metadata.items[named.nodes[0]];
        const first = if (ep == .node and ep.node.len == 5) ep.node[0] else null;
        const names_main = if (first) |f| m.metadata.items[f] == .value and m.metadata.items[f].value.kind == .function and m.metadata.items[f].value.index == fi else false;
        if (!names_main) return c.fail("dx.entryPoints does not name the defined function", .{});
        try c.function(m.functions.items[fi].body.?);
    }

    fn function(c: *Checker, body: *const llvm.Body) error{ OutOfMemory, Invalid }!void {
        c.body = body;
        const n = body.blocks.items.len;
        if (n == 0) return c.fail("a function without blocks", .{});
        c.where = try c.gpa.alloc(@typeInfo(@TypeOf(c.where)).pointer.child, body.insts.items.len);
        @memset(c.where, null);
        const preds = try c.gpa.alloc(std.ArrayList(u32), n);
        for (preds) |*p| p.* = .empty;
        for (body.blocks.items, 0..) |b, bi| {
            if (b.insts.items.len == 0) return c.fail("bb{d} is empty", .{bi});
            for (b.insts.items, 0..) |i, pos| {
                if (c.where[i] != null) return c.fail("an instruction in two places", .{});
                c.where[i] = .{ .block = @intCast(bi), .pos = @intCast(pos) };
                const op = body.insts.items[i].op;
                const last = pos + 1 == b.insts.items.len;
                if (isTerminator(op) != last) return c.fail("bb{d}: {s}", .{ bi, if (last) "does not end in a terminator" else "a terminator before the end" });
                switch (op) {
                    .br => |t| try c.edge(preds, @intCast(bi), t),
                    .cond_br => |x| {
                        try c.edge(preds, @intCast(bi), x.then);
                        try c.edge(preds, @intCast(bi), x.@"else");
                    },
                    else => {},
                }
            }
        }
        c.preds = try c.gpa.alloc([]const u32, n);
        for (preds, c.preds, 0..) |p, *o, bi| {
            o.* = p.items;
            if (bi != 0 and p.items.len == 0) return c.fail("bb{d} has no predecessor", .{bi});
        }
        try c.dominators();
        for (body.blocks.items, 0..) |b, bi| {
            var phis = true;
            for (b.insts.items, 0..) |i, pos| {
                const in = body.insts.items[i];
                if (in.op == .phi) {
                    if (!phis) return c.fail("bb{d}: a phi after other instructions", .{bi});
                } else phis = false;
                if (in.op == .alloca and bi != 0) return c.fail("bb{d}: an alloca outside the first block", .{bi});
                try c.inst(in, @intCast(bi), @intCast(pos));
            }
        }
    }

    fn edge(c: *Checker, preds: []std.ArrayList(u32), from: u32, to: u32) error{ OutOfMemory, Invalid }!void {
        if (to >= preds.len) return c.fail("bb{d} branches to bb{d}, which does not exist", .{ from, to });
        try preds[to].append(c.gpa, from);
    }

    fn dominators(c: *Checker) Allocator.Error!void {
        const n = c.preds.len;
        c.dom = try c.gpa.alloc([]bool, n);
        for (c.dom, 0..) |*d, b| {
            d.* = try c.gpa.alloc(bool, n);
            @memset(d.*, b != 0);
            d.*[b] = true;
        }
        var changed = true;
        while (changed) {
            changed = false;
            for (1..n) |b| for (0..n) |d| {
                if (!c.dom[b][d] or d == b) continue;
                // `d` dominates `b` only if it dominates every predecessor.
                for (c.preds[b]) |p| if (!c.dom[p][d]) {
                    c.dom[b][d] = false;
                    changed = true;
                    break;
                };
            };
        }
    }

    /// Fails unless instruction operand `v` is defined before block `b`'s position `pos` on every path.
    fn defined(c: *Checker, v: Value, b: u32, pos: u32) error{ OutOfMemory, Invalid }!void {
        if (v.kind != .inst) return;
        const at = c.where[v.index] orelse return c.fail("bb{d}: an operand that is in no block", .{b});
        if (at.block == b and at.pos < pos) return;
        if (at.block != b and c.dom[b][at.block]) return;
        return c.fail("bb{d}: an operand from bb{d} that does not dominate its use", .{ b, at.block });
    }

    fn same(c: *Checker, what: []const u8, a: llvm.TypeId, b: llvm.TypeId) error{ OutOfMemory, Invalid }!void {
        if (a != b) return c.fail("{s}: types {d} and {d} differ", .{ what, a, b });
    }

    fn isFloat(c: *const Checker, t: llvm.TypeId) bool {
        return c.ty(t) == .float or c.ty(t) == .half;
    }

    fn isInt(c: *const Checker, t: llvm.TypeId) bool {
        return c.ty(t) == .int;
    }

    fn inst(c: *Checker, in: llvm.Inst, b: u32, pos: u32) error{ OutOfMemory, Invalid }!void {
        const t = in.type;
        switch (in.op) {
            .phi => |incoming| {
                if (incoming.len != c.preds[b].len) return c.fail("bb{d}: a phi with {d} operands for {d} predecessors", .{ b, incoming.len, c.preds[b].len });
                for (incoming, 0..) |e, k| for (incoming[0..k]) |prev| if (prev.block == e.block) return c.fail("bb{d}: a phi names bb{d} twice", .{ b, e.block });
                for (incoming) |e| {
                    if (std.mem.indexOfScalar(u32, c.preds[b], e.block) == null) return c.fail("bb{d}: a phi names bb{d}, not a predecessor", .{ b, e.block });
                    try c.same("phi", c.typeOf(e.value), t);
                    // Defined at the end of the incoming block.
                    try c.defined(e.value, e.block, std.math.maxInt(u32));
                }
                return;
            },
            else => {},
        }
        var operands: std.ArrayList(Value) = .empty;
        switch (in.op) {
            .binop => |x| {
                try operands.appendSlice(c.gpa, &.{ x.lhs, x.rhs });
                try c.same("binary operator", c.typeOf(x.lhs), t);
                try c.same("binary operator", c.typeOf(x.rhs), t);
                const float_ok = switch (x.code) {
                    .add, .sub, .mul, .sdiv, .srem => true,
                    else => false,
                };
                if (c.isFloat(t) and !float_ok) return c.fail("bb{d}: {s} on floats", .{ b, @tagName(x.code) });
                if (!c.isFloat(t) and !c.isInt(t)) return c.fail("bb{d}: {s} on a type neither integer nor float", .{ b, @tagName(x.code) });
            },
            .cmp => |x| {
                try operands.appendSlice(c.gpa, &.{ x.lhs, x.rhs });
                try c.same("comparison", c.typeOf(x.lhs), c.typeOf(x.rhs));
                const float_pred = @backingInt(x.pred) < 32;
                if (float_pred != c.isFloat(c.typeOf(x.lhs))) return c.fail("bb{d}: {s} on the wrong kind of type", .{ b, @tagName(x.pred) });
                if (!c.m.isInt(t, 1)) return c.fail("bb{d}: a comparison that is not i1", .{b});
            },
            .select => |x| {
                try operands.appendSlice(c.gpa, &.{ x.cond, x.if_true, x.if_false });
                if (!c.m.isInt(c.typeOf(x.cond), 1)) return c.fail("bb{d}: a select whose condition is not i1", .{b});
                try c.same("select", c.typeOf(x.if_true), t);
                try c.same("select", c.typeOf(x.if_false), t);
            },
            .cast => |x| {
                try operands.append(c.gpa, x.value);
                const from = c.typeOf(x.value);
                const ok = switch (x.code) {
                    .sitofp, .uitofp => c.isInt(from) and c.isFloat(t),
                    .fptosi, .fptoui => c.isFloat(from) and c.isInt(t),
                    .zext, .sext => c.isInt(from) and c.isInt(t) and c.ty(from).int < c.ty(t).int,
                    .trunc => c.isInt(from) and c.isInt(t) and c.ty(from).int > c.ty(t).int,
                    .fptrunc => c.ty(from) == .float and c.ty(t) == .half,
                    .fpext => c.ty(from) == .half and c.ty(t) == .float,
                };
                if (!ok) return c.fail("bb{d}: {s} between the wrong types", .{ b, @tagName(x.code) });
            },
            .alloca => |x| try c.same("alloca", c.pointee(t) orelse return c.fail("bb{d}: an alloca that is not a pointer", .{b}), x.elem),
            .load => |p| {
                try operands.append(c.gpa, p);
                try c.same("load", c.pointee(c.typeOf(p)) orelse return c.fail("bb{d}: a load from a non-pointer", .{b}), t);
            },
            .store => |x| {
                try operands.appendSlice(c.gpa, &.{ x.ptr, x.value });
                try c.same("store", c.pointee(c.typeOf(x.ptr)) orelse return c.fail("bb{d}: a store to a non-pointer", .{b}), c.typeOf(x.value));
            },
            .atomicrmw => |x| {
                try operands.appendSlice(c.gpa, &.{ x.ptr, x.value });
                const pointed = c.pointee(c.typeOf(x.ptr)) orelse return c.fail("bb{d}: an atomicrmw on a non-pointer", .{b});
                try c.same("atomicrmw", pointed, c.typeOf(x.value));
                try c.same("atomicrmw", pointed, t);
                if (!c.m.isInt(pointed, 32) and !c.m.isInt(pointed, 64)) return c.fail("bb{d}: an atomicrmw on something that is not i32 or i64", .{b});
            },
            .cmpxchg => |x| {
                try operands.appendSlice(c.gpa, &.{ x.ptr, x.cmp, x.new });
                const pointed = c.pointee(c.typeOf(x.ptr)) orelse return c.fail("bb{d}: a cmpxchg on a non-pointer", .{b});
                try c.same("cmpxchg", pointed, c.typeOf(x.cmp));
                try c.same("cmpxchg", pointed, c.typeOf(x.new));
                if (!c.m.isInt(pointed, 32) and !c.m.isInt(pointed, 64)) return c.fail("bb{d}: a cmpxchg on something that is not i32 or i64", .{b});
                switch (c.ty(t)) {
                    .@"struct" => |st| if (st.elems.len != 2 or st.elems[0] != pointed or !c.m.isInt(st.elems[1], 1)) return c.fail("bb{d}: a cmpxchg whose result is not {{ iN, i1 }}", .{b}),
                    else => return c.fail("bb{d}: a cmpxchg whose result is not a struct", .{b}),
                }
            },
            .gep => |x| {
                try operands.append(c.gpa, x.ptr);
                try operands.appendSlice(c.gpa, x.indices);
                try c.same("getelementptr", c.pointee(c.typeOf(x.ptr)) orelse return c.fail("bb{d}: a getelementptr of a non-pointer", .{b}), x.base);
                for (x.indices) |i| if (!c.m.isInt(c.typeOf(i), 32)) return c.fail("bb{d}: a getelementptr index that is not i32", .{b});
            },
            .extractvalue => |x| {
                try operands.append(c.gpa, x.agg);
                const elems = switch (c.ty(c.typeOf(x.agg))) {
                    .@"struct" => |st| st.elems,
                    else => return c.fail("bb{d}: an extractvalue of a non-struct", .{b}),
                };
                if (x.index >= elems.len) return c.fail("bb{d}: an extractvalue past the struct's end", .{b});
                try c.same("extractvalue", elems[x.index], t);
            },
            .call => |x| {
                try operands.appendSlice(c.gpa, x.args);
                const f = c.m.functions.items[x.callee];
                if (f.body != null) return c.fail("bb{d}: a call of a defined function", .{b});
                const params = c.ty(f.type).function.params;
                if (params.len != x.args.len) return c.fail("bb{d}: {s} called with {d} arguments", .{ b, f.name, x.args.len });
                for (params, x.args) |p, a| try c.same(f.name, c.typeOf(a), p);
                const opcode = x.args.len != 0 and x.args[0].kind == .constant and c.m.isInt(c.typeOf(x.args[0]), 32);
                if (!opcode) return c.fail("bb{d}: {s} without a constant opcode", .{ b, f.name });
            },
            .cond_br => |x| {
                try operands.append(c.gpa, x.cond);
                if (!c.m.isInt(c.typeOf(x.cond), 1)) return c.fail("bb{d}: a branch on a non-i1", .{b});
            },
            .ret => |v| if (v != null) return c.fail("bb{d}: a value returned from the void entry point", .{b}),
            .br, .@"unreachable", .phi => {},
        }
        for (operands.items) |v| try c.defined(v, b, pos);
    }

    fn pointee(c: *const Checker, t: llvm.TypeId) ?llvm.TypeId {
        return switch (c.ty(t)) {
            .pointer => |p| p.pointee,
            else => null,
        };
    }
};

fn isTerminator(op: llvm.Op) bool {
    return switch (op) {
        .br, .cond_br, .ret, .@"unreachable" => true,
        else => false,
    };
}
