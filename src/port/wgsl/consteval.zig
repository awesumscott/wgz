//! Constant evaluation: literals, conversions, the operators, the constructors and the built-in functions over `Value`s, with Tint's errors.
//!
//! Exactness follows the spec. `abstract-int` is an `i64` and every operation that leaves it is an error; `i32` and `u32`
//! wrap, except division and remainder of the minimum by -1 and the shifts that lose bits or change the sign.
//! `abstract-float` is an `f64`; `f32` and `f16` are computed in `f64` and rounded once to their type (which is correct
//! rounding for `+ - * /`, and `%` is exact); a result that is not finite is an error, as is a value that does not fit the
//! `f32` or `f16` it converts to (Tint's rule: beyond the largest finite value, even where rounding would reach it).
//!
//! An error sets `Ctx.message` (Tint's first line) and returns `error.ConstEval`; the caller attaches the position.
//! Operands are already converted to the types `builtins` resolved, so the two sides of a scalar operation have one kind.
const std = @import("std");
const builtins = @import("builtins.zig");
const lexer = @import("lexer.zig");
const types = @import("types.zig");
const value = @import("value.zig");

const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const Pool = types.Pool;
const Value = value.Value;

/// Why an evaluation stopped.
pub const Error = error{ OutOfMemory, ConstEval };

/// Where the message of a failed evaluation goes, and the allocator for values and messages (an arena).
pub const Ctx = struct {
    gpa: Allocator,
    /// Set when an evaluation fails: the first line of Tint's message.
    message: []const u8 = "",
    /// Set by `construct` to the argument being converted when a conversion fails.
    arg: u32 = 0,

    fn fail(ctx: *Ctx, comptime fmt: []const u8, args: anytype) Error {
        ctx.message = std.fmt.allocPrint(ctx.gpa, fmt, args) catch return error.OutOfMemory;
        return error.ConstEval;
    }
};

const f32_max: f64 = std.math.floatMax(f32);
const f16_max: f64 = std.math.floatMax(f16);

// ---- literals ----

/// What a literal's text means.
pub const Literal = union(enum) {
    ok: Value,
    /// The value does not fit the literal's type, named as in "value cannot be represented as 'i32'".
    overflow: []const u8,
};

/// The value of the integer literal `text` (with its `i`, `u`, `li` or `lu` suffix, if any).
pub fn parseInt(text: []const u8) Literal {
    const suffix = lexer.literalSuffix(.int_literal, text);
    const digits = switch (suffix) {
        .none => text,
        .li, .lu => text[0 .. text.len - 2],
        else => text[0 .. text.len - 1],
    };
    const v = std.fmt.parseInt(u64, digits, 0) catch return .{ .overflow = intTypeName(suffix) };
    return switch (suffix) {
        .i => if (v <= std.math.maxInt(i32)) .{ .ok = .{ .i32 = @intCast(v) } } else .{ .overflow = "i32" },
        .u => if (v <= std.math.maxInt(u32)) .{ .ok = .{ .u32 = @intCast(v) } } else .{ .overflow = "u32" },
        .li => if (v <= std.math.maxInt(i64)) .{ .ok = .{ .i64 = @intCast(v) } } else .{ .overflow = "i64" },
        .lu => .{ .ok = .{ .u64 = v } },
        else => if (v <= std.math.maxInt(i64)) .{ .ok = .{ .abstract_int = @intCast(v) } } else .{ .overflow = "abstract-int" },
    };
}

fn intTypeName(suffix: lexer.Suffix) []const u8 {
    return switch (suffix) {
        .i => "i32",
        .u => "u32",
        .li => "i64",
        .lu => "u64",
        else => "abstract-int",
    };
}

/// The value of the float literal `text` (with its `f`/`h` suffix, if any).
pub fn parseFloat(text: []const u8) Literal {
    const suffix = lexer.literalSuffix(.float_literal, text);
    const digits = if (suffix == .none) text else text[0 .. text.len - 1];
    const wide = std.fmt.parseFloat(f64, digits) catch unreachable; // the lexer accepted the form
    if (suffix == .f) {
        if (!(@abs(wide) <= f32_max)) return .{ .overflow = "f32" };
        return .{ .ok = .{ .f32 = std.fmt.parseFloat(f32, digits) catch unreachable } };
    }
    if (suffix == .h) {
        if (!(@abs(wide) <= f16_max)) return .{ .overflow = "f16" };
        return .{ .ok = .{ .f16 = std.fmt.parseFloat(f16, digits) catch unreachable } };
    }
    if (!std.math.isFinite(wide)) return .{ .overflow = "abstract-float" };
    return .{ .ok = .{ .abstract_float = wide } };
}

// ---- conversions ----

fn scalarText(ctx: *Ctx, v: Value) Allocator.Error![]const u8 {
    return v.scalarText(ctx.gpa);
}

fn notRepresentable(ctx: *Ctx, v: Value, to: []const u8) Error {
    return ctx.fail("value {s} cannot be represented as '{s}'", .{ try scalarText(ctx, v), to });
}

/// Converts the constant `v` to the type `to`, which it must convert to automatically (`Pool.conversionRank` is not null).
/// A scalar that does not fit is an error ("value 3000000000 cannot be represented as 'i32'").
pub fn convert(ctx: *Ctx, pool: *const Pool, v: Value, to: TypeId) Error!Value {
    if (v == .composite or v == .splat) {
        const inner = switch (pool.get(to)) {
            .vec => |t| t.elem,
            .mat => |t| t.elem,
            .array => |t| t.elem,
            else => if (pool.isScalar(to)) to else return v, // a struct converts only to itself
        };
        return mapType(ctx, pool, v, inner);
    }
    switch (pool.get(to)) {
        .abstract_float => return switch (v) {
            .abstract_int => |x| .{ .abstract_float = @floatFromInt(x) },
            else => v,
        },
        .i32 => return switch (v) {
            .abstract_int => |x| if (x >= std.math.minInt(i32) and x <= std.math.maxInt(i32)) .{ .i32 = @intCast(x) } else notRepresentable(ctx, v, "i32"),
            else => v,
        },
        .u32 => return switch (v) {
            .abstract_int => |x| if (x >= 0 and x <= std.math.maxInt(u32)) .{ .u32 = @intCast(x) } else notRepresentable(ctx, v, "u32"),
            else => v,
        },
        .i64 => return switch (v) {
            .abstract_int => |x| .{ .i64 = x },
            else => v,
        },
        .u64 => return switch (v) {
            .abstract_int => |x| if (x >= 0) .{ .u64 = @intCast(x) } else notRepresentable(ctx, v, "u64"),
            else => v,
        },
        .f32 => return switch (v) {
            .abstract_int => |x| .{ .f32 = @floatFromInt(x) },
            .abstract_float => |x| if (@abs(x) <= f32_max) .{ .f32 = @floatCast(x) } else notRepresentable(ctx, v, "f32"),
            else => v,
        },
        .f16 => return switch (v) {
            .abstract_int => |x| if (@abs(x) <= f16_max) .{ .f16 = @floatFromInt(x) } else notRepresentable(ctx, v, "f16"),
            .abstract_float => |x| if (@abs(x) <= f16_max) .{ .f16 = @floatCast(x) } else notRepresentable(ctx, v, "f16"),
            else => v,
        },
        else => return v,
    }
}

/// Converts every element of the composite `v` with `convert` to `elem`.
fn mapType(ctx: *Ctx, pool: *const Pool, v: Value, elem: TypeId) Error!Value {
    switch (v) {
        .splat => |s| {
            const one = try ctx.gpa.create(Value);
            one.* = try convert(ctx, pool, s.elem.*, elem);
            return .{ .splat = .{ .elem = one, .count = s.count } };
        },
        else => {
            const items = v.composite;
            const out = try ctx.gpa.alloc(Value, items.len);
            for (items, out) |item, *o| o.* = try convert(ctx, pool, item, elem);
            return .{ .composite = out };
        },
    }
}

fn saturate(comptime T: type, x: f64) T {
    if (x != x) return 0;
    const t = @trunc(x);
    // The first float beyond each end (`maxInt(T)` itself is not a float for the 64-bit types).
    if (t >= @as(f64, @floatFromInt(@as(i128, std.math.maxInt(T)) + 1))) return std.math.maxInt(T);
    if (t <= @as(f64, @floatFromInt(@as(i128, std.math.minInt(T))))) return std.math.minInt(T);
    return @intFromFloat(t);
}

/// An explicit conversion (`i32(x)`, `f32(x)`, `f16(x)`, `bool(x)`, `u32(x)`) of the scalar or of every component of `v` to
/// the scalar type `to`. Floats become integers by truncation with saturation; `abstract-int` and `abstract-float` that do
/// not fit the target are errors, as in `convert`, and so is any value beyond `f16`'s range converted to it (Tint).
pub fn cast(ctx: *Ctx, v: Value, to: TypeId) Error!Value {
    switch (v) {
        .splat => |s| {
            const one = try ctx.gpa.create(Value);
            one.* = try cast(ctx, s.elem.*, to);
            return .{ .splat = .{ .elem = one, .count = s.count } };
        },
        .composite => |items| {
            const out = try ctx.gpa.alloc(Value, items.len);
            for (items, out) |item, *o| o.* = try cast(ctx, item, to);
            return .{ .composite = out };
        },
        else => {},
    }
    const wide: f64 = switch (v) {
        .abstract_float => |x| x,
        .f32 => |x| x,
        .f16 => |x| x,
        else => 0,
    };
    return switch (to) {
        .bool => .{ .bool = switch (v) {
            .bool => |x| x,
            .abstract_int => |x| x != 0,
            .i32 => |x| x != 0,
            .u32 => |x| x != 0,
            .i64 => |x| x != 0,
            .u64 => |x| x != 0,
            else => wide != 0,
        } },
        .i32 => switch (v) {
            .bool => |x| .{ .i32 = @intFromBool(x) },
            .abstract_int => |x| if (x >= std.math.minInt(i32) and x <= std.math.maxInt(i32)) Value{ .i32 = @intCast(x) } else notRepresentable(ctx, v, "i32"),
            .i32 => v,
            .u32 => |x| .{ .i32 = @bitCast(x) },
            .i64 => |x| .{ .i32 = @truncate(x) },
            .u64 => |x| .{ .i32 = @truncate(@as(i64, @bitCast(x))) },
            else => .{ .i32 = saturate(i32, wide) },
        },
        .u32 => switch (v) {
            .bool => |x| .{ .u32 = @intFromBool(x) },
            .abstract_int => |x| if (x >= 0 and x <= std.math.maxInt(u32)) Value{ .u32 = @intCast(x) } else notRepresentable(ctx, v, "u32"),
            .i32 => |x| .{ .u32 = @bitCast(x) },
            .u32 => v,
            .i64 => |x| .{ .u32 = @truncate(@as(u64, @bitCast(x))) },
            .u64 => |x| .{ .u32 = @truncate(x) },
            else => .{ .u32 = saturate(u32, wide) },
        },
        .i64 => switch (v) {
            .bool => |x| .{ .i64 = @intFromBool(x) },
            .abstract_int => |x| .{ .i64 = x },
            .i32 => |x| .{ .i64 = x },
            .u32 => |x| .{ .i64 = x },
            .i64 => v,
            .u64 => |x| .{ .i64 = @bitCast(x) },
            else => .{ .i64 = saturate(i64, wide) },
        },
        .u64 => switch (v) {
            .bool => |x| .{ .u64 = @intFromBool(x) },
            .abstract_int => |x| if (x >= 0) Value{ .u64 = @intCast(x) } else notRepresentable(ctx, v, "u64"),
            .i32 => |x| .{ .u64 = @bitCast(@as(i64, x)) },
            .u32 => |x| .{ .u64 = x },
            .i64 => |x| .{ .u64 = @bitCast(x) },
            .u64 => v,
            else => .{ .u64 = saturate(u64, wide) },
        },
        .f16 => {
            const x: f64 = switch (v) {
                .bool => |b| @floatFromInt(@intFromBool(b)),
                .abstract_int => |i| @floatFromInt(i),
                .i32 => |i| @floatFromInt(i),
                .u32 => |i| @floatFromInt(i),
                .i64 => |i| @floatFromInt(i),
                .u64 => |i| @floatFromInt(i),
                else => wide,
            };
            return if (@abs(x) <= f16_max) .{ .f16 = @floatCast(x) } else notRepresentable(ctx, v, "f16");
        },
        else => switch (v) { // f32: the other targets of `resolveScalar` and the element types of vectors and matrices
            .bool => |x| .{ .f32 = @floatFromInt(@intFromBool(x)) },
            .abstract_int => |x| .{ .f32 = @floatFromInt(x) },
            .i32 => |x| .{ .f32 = @floatFromInt(x) },
            .u32 => |x| .{ .f32 = @floatFromInt(x) },
            .i64 => |x| .{ .f32 = @floatFromInt(x) },
            .u64 => |x| .{ .f32 = @floatFromInt(x) },
            .f32 => v,
            else => if (@abs(wide) <= f32_max) Value{ .f32 = @floatCast(wide) } else notRepresentable(ctx, v, "f32"),
        },
    };
}

// ---- operators ----

fn overflow(ctx: *Ctx, op: builtins.BinaryOp, a: Value, b: Value) Error {
    const name = switch (a) {
        .abstract_int => "abstract-int",
        .abstract_float => "abstract-float",
        else => @tagName(a), // i32, u32, f32
    };
    return ctx.fail("'{s} {s} {s}' cannot be represented as '{s}'", .{ try scalarText(ctx, a), op.symbol(), try scalarText(ctx, b), name });
}

/// Whether an integer component of `v` is zero (the divisor test of `/` and `%`).
pub fn hasIntegerZero(v: Value) bool {
    return switch (v) {
        .abstract_int => |x| x == 0,
        .i32 => |x| x == 0,
        .u32 => |x| x == 0,
        .i64 => |x| x == 0,
        .u64 => |x| x == 0,
        .composite, .splat => blk: {
            for (0..v.count()) |i| if (hasIntegerZero(v.at(@intCast(i)))) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

/// Applies the prefix operator `op` to the scalar or to every component of `v`.
pub fn unary(ctx: *Ctx, op: builtins.UnaryOp, v: Value) Allocator.Error!Value {
    switch (v) {
        .splat => |s| {
            const one = try ctx.gpa.create(Value);
            one.* = try unary(ctx, op, s.elem.*);
            return .{ .splat = .{ .elem = one, .count = s.count } };
        },
        .composite => |items| {
            const out = try ctx.gpa.alloc(Value, items.len);
            for (items, out) |item, *o| o.* = try unary(ctx, op, item);
            return .{ .composite = out };
        },
        .bool => |x| return .{ .bool = !x },
        .abstract_int => |x| return .{ .abstract_int = if (op == .neg) 0 -% x else ~x },
        .i32 => |x| return .{ .i32 = if (op == .neg) 0 -% x else ~x },
        .u32 => |x| return .{ .u32 = ~x },
        .i64 => |x| return .{ .i64 = if (op == .neg) 0 -% x else ~x },
        .u64 => |x| return .{ .u64 = ~x },
        .abstract_float => |x| return .{ .abstract_float = -x },
        .f32 => |x| return .{ .f32 = -x },
        .f16 => |x| return .{ .f16 = -x },
    }
}

fn floatOp(ctx: *Ctx, op: builtins.BinaryOp, a: Value, b: Value, x: f64, y: f64) Error!Value {
    const r: f64 = switch (op) {
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => x / y,
        .rem => if (y == 0) std.math.nan(f64) else @rem(x, y),
        else => unreachable,
    };
    return rounded(a, r) orelse overflow(ctx, op, a, b);
}

fn cmp(op: builtins.BinaryOp, order: std.math.Order) bool {
    return switch (op) {
        .eq => order == .eq,
        .ne => order != .eq,
        .lt => order == .lt,
        .le => order != .gt,
        .gt => order == .gt,
        else => order != .lt, // ge
    };
}

/// The number of leading bits equal to the sign (the sign bit included) of `x`.
fn signBits(x: i64) u32 {
    return @clz(@as(u64, @bitCast(if (x < 0) ~x else x)));
}

/// Tint's message for a shift (`op`) by `bits` or more, `bits` being the width of what is shifted.
pub fn shiftMessage(op: builtins.BinaryOp, bits: u32) []const u8 {
    return switch (bits) {
        64 => if (op == .shl) "shift left value must be less than the bit width of the lhs, which is 64" else "shift right value must be less than the bit width of the lhs, which is 64",
        else => if (op == .shl) "shift left value must be less than the bit width of the lhs, which is 32" else "shift right value must be less than the bit width of the lhs, which is 32",
    };
}

fn shiftError(ctx: *Ctx, op: builtins.BinaryOp, bits: u32) Error {
    return ctx.fail("{s}", .{shiftMessage(op, bits)});
}

fn shift(ctx: *Ctx, op: builtins.BinaryOp, a: Value, count: u32) Error!Value {
    const left = op == .shl;
    switch (a) {
        .abstract_int => |x| {
            if (!left) return .{ .abstract_int = if (count >= 64) (if (x < 0) -1 else 0) else x >> @intCast(count) };
            if (count >= 64) return overflow(ctx, op, a, .{ .u32 = count });
            if (signBits(x) <= count) return ctx.fail("shift left operation results in sign change", .{});
            return .{ .abstract_int = x << @intCast(count) };
        },
        .i32 => |x| {
            if (count >= 32) return shiftError(ctx, op, 32);
            if (!left) return .{ .i32 = x >> @intCast(count) };
            if (signBits(x) - 32 <= count) return ctx.fail("shift left operation results in sign change", .{});
            return .{ .i32 = x << @intCast(count) };
        },
        .i64 => |x| {
            if (count >= 64) return shiftError(ctx, op, 64);
            if (!left) return .{ .i64 = x >> @intCast(count) };
            if (signBits(x) <= count) return ctx.fail("shift left operation results in sign change", .{});
            return .{ .i64 = x << @intCast(count) };
        },
        .u64 => |x| {
            if (count >= 64) return shiftError(ctx, op, 64);
            if (!left) return .{ .u64 = x >> @intCast(count) };
            if (count > 0 and x >> @intCast(64 - count) != 0) return overflow(ctx, op, a, .{ .u32 = count });
            return .{ .u64 = x << @intCast(count) };
        },
        else => {
            const x = a.u32;
            if (count >= 32) return shiftError(ctx, op, 32);
            if (!left) return .{ .u32 = x >> @intCast(count) };
            const wide = @as(u64, x) << @intCast(count);
            if (wide > std.math.maxInt(u32)) return overflow(ctx, op, a, .{ .u32 = count });
            return .{ .u32 = @intCast(wide) };
        },
    }
}

/// `a op b` on two scalars of one kind (shifts: `b` is a `u32`).
fn scalarBinary(ctx: *Ctx, op: builtins.BinaryOp, a: Value, b: Value) Error!Value {
    if (op == .shl or op == .shr) return shift(ctx, op, a, b.u32);
    switch (a) {
        .bool => |x| {
            const y = b.bool;
            return .{
                .bool = switch (op) {
                    .bit_and, .log_and => x and y,
                    .bit_or, .log_or => x or y,
                    .eq => x == y,
                    else => x != y, // ne
                },
            };
        },
        .abstract_int => |x| {
            const y = b.abstract_int;
            switch (op) {
                .add => return .{ .abstract_int = std.math.add(i64, x, y) catch return overflow(ctx, op, a, b) },
                .sub => return .{ .abstract_int = std.math.sub(i64, x, y) catch return overflow(ctx, op, a, b) },
                .mul => return .{ .abstract_int = std.math.mul(i64, x, y) catch return overflow(ctx, op, a, b) },
                .div => return .{ .abstract_int = std.math.divTrunc(i64, x, y) catch return overflow(ctx, op, a, b) },
                .rem => return if (x == std.math.minInt(i64) and y == -1) overflow(ctx, op, a, b) else .{ .abstract_int = @rem(x, y) },
                .bit_and => return .{ .abstract_int = x & y },
                .bit_or => return .{ .abstract_int = x | y },
                .bit_xor => return .{ .abstract_int = x ^ y },
                else => return .{ .bool = cmp(op, std.math.order(x, y)) },
            }
        },
        .i32 => |x| {
            const y = b.i32;
            switch (op) {
                .add => return .{ .i32 = x +% y },
                .sub => return .{ .i32 = x -% y },
                .mul => return .{ .i32 = x *% y },
                .div => return .{ .i32 = std.math.divTrunc(i32, x, y) catch return overflow(ctx, op, a, b) },
                .rem => return .{ .i32 = if (x == std.math.minInt(i32) and y == -1) return overflow(ctx, op, a, b) else @rem(x, y) },
                .bit_and => return .{ .i32 = x & y },
                .bit_or => return .{ .i32 = x | y },
                .bit_xor => return .{ .i32 = x ^ y },
                else => return .{ .bool = cmp(op, std.math.order(x, y)) },
            }
        },
        .u32 => |x| {
            const y = b.u32;
            switch (op) {
                .add => return .{ .u32 = x +% y },
                .sub => return .{ .u32 = x -% y },
                .mul => return .{ .u32 = x *% y },
                .div => return .{ .u32 = x / y },
                .rem => return .{ .u32 = x % y },
                .bit_and => return .{ .u32 = x & y },
                .bit_or => return .{ .u32 = x | y },
                .bit_xor => return .{ .u32 = x ^ y },
                else => return .{ .bool = cmp(op, std.math.order(x, y)) },
            }
        },
        .i64 => |x| {
            const y = b.i64;
            switch (op) {
                .add => return .{ .i64 = x +% y },
                .sub => return .{ .i64 = x -% y },
                .mul => return .{ .i64 = x *% y },
                .div => return .{ .i64 = std.math.divTrunc(i64, x, y) catch return overflow(ctx, op, a, b) },
                .rem => return .{ .i64 = if (x == std.math.minInt(i64) and y == -1) return overflow(ctx, op, a, b) else @rem(x, y) },
                .bit_and => return .{ .i64 = x & y },
                .bit_or => return .{ .i64 = x | y },
                .bit_xor => return .{ .i64 = x ^ y },
                else => return .{ .bool = cmp(op, std.math.order(x, y)) },
            }
        },
        .u64 => |x| {
            const y = b.u64;
            switch (op) {
                .add => return .{ .u64 = x +% y },
                .sub => return .{ .u64 = x -% y },
                .mul => return .{ .u64 = x *% y },
                .div => return .{ .u64 = x / y },
                .rem => return .{ .u64 = x % y },
                .bit_and => return .{ .u64 = x & y },
                .bit_or => return .{ .u64 = x | y },
                .bit_xor => return .{ .u64 = x ^ y },
                else => return .{ .bool = cmp(op, std.math.order(x, y)) },
            }
        },
        .abstract_float => |x| {
            const y = b.abstract_float;
            return switch (op) {
                .add, .sub, .mul, .div, .rem => floatOp(ctx, op, a, b, x, y),
                else => .{ .bool = cmp(op, std.math.order(x, y)) },
            };
        },
        else => { // f32 and f16
            const x = floatOf(a);
            const y = floatOf(b);
            return switch (op) {
                .add, .sub, .mul, .div, .rem => floatOp(ctx, op, a, b, x, y),
                else => .{ .bool = cmp(op, std.math.order(x, y)) },
            };
        },
    }
}

/// `a op b` applied through composites: `b` is broadcast over `a` (or the reverse) when one side is a scalar.
fn lift(ctx: *Ctx, op: builtins.BinaryOp, a: Value, b: Value) Error!Value {
    const a_composite = a == .composite or a == .splat;
    const b_composite = b == .composite or b == .splat;
    if (!a_composite and !b_composite) return scalarBinary(ctx, op, a, b);
    const n = if (a_composite) a.count() else b.count();
    const out = try ctx.gpa.alloc(Value, n);
    for (out, 0..) |*o, i| o.* = try lift(ctx, op, if (a_composite) a.at(@intCast(i)) else a, if (b_composite) b.at(@intCast(i)) else b);
    return .{ .composite = out };
}

/// The dot product of the column `i` of the matrix `m` rows with vector `v`: sum over `k` of `m[k][row] * v[k]`.
fn dot(ctx: *Ctx, count: u32, lhs: anytype, rhs: anytype) Error!Value {
    var sum = try scalarBinary(ctx, .mul, lhs.get(0), rhs.get(0));
    for (1..count) |k| {
        const term = try scalarBinary(ctx, .mul, lhs.get(@intCast(k)), rhs.get(@intCast(k)));
        sum = try scalarBinary(ctx, .add, sum, term);
    }
    return sum;
}

const RowOf = struct {
    m: Value,
    row: u32,
    fn get(s: RowOf, k: u32) Value {
        return s.m.at(k).at(s.row);
    }
};
const ColOf = struct {
    v: Value,
    fn get(s: ColOf, k: u32) Value {
        return s.v.at(k);
    }
};

/// Evaluates `a op b` for the overload `shape` that `builtins.resolveBinary` chose. The operands have the converted types.
pub fn binary(ctx: *Ctx, op: builtins.BinaryOp, shape: builtins.Shape, a: Value, b: Value) Error!Value {
    switch (shape) {
        .elementwise, .vec_scalar, .scalar_vec, .mat_scalar, .scalar_mat => return lift(ctx, op, a, b),
        .mat_vec => {
            const rows = a.at(0).count();
            const out = try ctx.gpa.alloc(Value, rows);
            for (out, 0..) |*o, r| o.* = try dot(ctx, a.count(), RowOf{ .m = a, .row = @intCast(r) }, ColOf{ .v = b });
            return .{ .composite = out };
        },
        .vec_mat => {
            const out = try ctx.gpa.alloc(Value, b.count());
            for (out, 0..) |*o, c| o.* = try dot(ctx, a.count(), ColOf{ .v = a }, ColOf{ .v = b.at(@intCast(c)) });
            return .{ .composite = out };
        },
        .mat_mat => {
            const rows = a.at(0).count();
            const cols = try ctx.gpa.alloc(Value, b.count());
            for (cols, 0..) |*col, c| {
                const out = try ctx.gpa.alloc(Value, rows);
                for (out, 0..) |*o, r| o.* = try dot(ctx, a.count(), RowOf{ .m = a, .row = @intCast(r) }, ColOf{ .v = b.at(@intCast(c)) });
                col.* = .{ .composite = out };
            }
            return .{ .composite = cols };
        },
    }
}

// ---- construction ----

/// The zero value of type `ty`.
pub fn zero(ctx: *Ctx, pool: *const Pool, ty: TypeId) Allocator.Error!Value {
    switch (pool.get(ty)) {
        .abstract_int => return .{ .abstract_int = 0 },
        .abstract_float => return .{ .abstract_float = 0 },
        .bool => return .{ .bool = false },
        .i32 => return .{ .i32 = 0 },
        .u32 => return .{ .u32 = 0 },
        .i64 => return .{ .i64 = 0 },
        .u64 => return .{ .u64 = 0 },
        .f32 => return .{ .f32 = 0 },
        .f16 => return .{ .f16 = 0 },
        .vec => |v| return splatOf(ctx, try zero(ctx, pool, v.elem), v.n),
        .mat => |m| return splatOf(ctx, try splatOf(ctx, try zero(ctx, pool, m.elem), m.rows), m.cols),
        .array => |a| return splatOf(ctx, try zero(ctx, pool, a.elem), a.count.?),
        else => { // a struct: only constructible types have zero values
            const members = pool.structInfo(ty).members;
            const out = try ctx.gpa.alloc(Value, members.len);
            for (members, out) |m, *o| o.* = try zero(ctx, pool, m.type);
            return .{ .composite = out };
        },
    }
}

fn splatOf(ctx: *Ctx, elem: Value, count: u32) Allocator.Error!Value {
    const one = try ctx.gpa.create(Value);
    one.* = elem;
    return .{ .splat = .{ .elem = one, .count = count } };
}

fn flatten(ctx: *Ctx, out: *std.ArrayList(Value), v: Value) Allocator.Error!void {
    switch (v) {
        .composite, .splat => for (0..v.count()) |i| try out.append(ctx.gpa, v.at(@intCast(i))),
        else => try out.append(ctx.gpa, v),
    }
}

/// Builds the value of a constructor call that `builtins.resolveConstructor` accepted as `ok`. `args` are the argument
/// values (constants). On a failing conversion `ctx.arg` is the index of the argument.
pub fn construct(ctx: *Ctx, pool: *const Pool, ok: builtins.Ok, args: []const Value) Error!Value {
    switch (ok.kind) {
        .zero => return zero(ctx, pool, ok.result),
        .convert => return cast(ctx, args[0], ok.element),
        .splat => {
            const n = pool.get(ok.result).vec.n;
            return splatOf(ctx, try convert(ctx, pool, args[0], ok.element), n);
        },
        .compose => {
            var comps: std.ArrayList(Value) = .empty;
            for (args, 0..) |a, i| {
                ctx.arg = @intCast(i);
                try flatten(ctx, &comps, try convert(ctx, pool, a, ok.element));
            }
            switch (pool.get(ok.result)) {
                .vec => return .{ .composite = comps.items },
                else => { // a matrix, from its columns
                    const m = pool.get(ok.result).mat;
                    const cols = try ctx.gpa.alloc(Value, m.cols);
                    for (cols, 0..) |*c, i| c.* = .{ .composite = comps.items[i * m.rows ..][0..m.rows] };
                    return .{ .composite = cols };
                },
            }
        },
        .elements => {
            const out = try ctx.gpa.alloc(Value, args.len);
            for (args, out, 0..) |a, *o, i| {
                ctx.arg = @intCast(i);
                o.* = try convert(ctx, pool, a, ok.element);
            }
            return .{ .composite = out };
        },
        .members => {
            const members = pool.structInfo(ok.result).members;
            const out = try ctx.gpa.alloc(Value, args.len);
            for (args, members, out, 0..) |a, m, *o, i| {
                ctx.arg = @intCast(i);
                o.* = try convert(ctx, pool, a, m.type);
            }
            return .{ .composite = out };
        },
    }
}

// ---- built-in functions ----

fn isComposite(v: Value) bool {
    return v == .composite or v == .splat;
}

/// The float in `v` (`abstract-float`, `f32` or `f16`).
fn floatOf(v: Value) f64 {
    return switch (v) {
        .f32 => |x| x,
        .f16 => |x| x,
        else => v.abstract_float, // the overloads of the float functions only take floats
    };
}

fn floatTypeName(like: Value) []const u8 {
    return switch (like) {
        .f32 => "f32",
        .f16 => "f16",
        else => "abstract-float",
    };
}

fn nonFiniteText(x: f64) []const u8 {
    if (std.math.isNan(x)) return "nan";
    return if (x < 0) "-inf" else "inf";
}

/// A float of the kind of `like` holding `r`, rounded once for `f32` and `f16`; null when the result is not finite.
fn rounded(like: Value, r: f64) ?Value {
    const v = floatLike(like, r);
    return if (std.math.isFinite(floatOf(v))) v else null;
}

/// `rounded`, or Tint's "value inf cannot be represented as 'f32'".
fn finite(ctx: *Ctx, like: Value, r: f64) Error!Value {
    return rounded(like, r) orelse
        ctx.fail("value {s} cannot be represented as '{s}'", .{ nonFiniteText(floatOf(floatLike(like, r))), floatTypeName(like) });
}

/// A float of the kind of `like` holding `x`, rounded to it.
fn floatLike(like: Value, x: f64) Value {
    return switch (like) {
        .f32 => .{ .f32 = @floatCast(x) },
        .f16 => .{ .f16 = @floatCast(x) },
        else => .{ .abstract_float = x },
    };
}

fn compare(a: Value, b: Value) std.math.Order {
    return switch (a) {
        .abstract_int => |x| std.math.order(x, b.abstract_int),
        .i32 => |x| std.math.order(x, b.i32),
        .u32 => |x| std.math.order(x, b.u32),
        .i64 => |x| std.math.order(x, b.i64),
        .u64 => |x| std.math.order(x, b.u64),
        .abstract_float => |x| std.math.order(x, b.abstract_float),
        .f16 => |x| std.math.order(x, b.f16),
        else => std.math.order(a.f32, b.f32), // only numeric scalars are ordered
    };
}

fn roundHalfEven(x: f64) f64 {
    if (@abs(x - @trunc(x)) == 0.5) return 2.0 * @round(x / 2.0);
    return @round(x);
}

fn arith(ctx: *Ctx, op: builtins.BinaryOp, a: Value, b: Value) Error!Value {
    return scalarBinary(ctx, op, a, b);
}

/// The value 1 of the numeric kind of `like`.
fn oneLike(like: Value) Value {
    return switch (like) {
        .abstract_float => .{ .abstract_float = 1 },
        .f32 => .{ .f32 = 1 },
        .f16 => .{ .f16 = 1 },
        .abstract_int => .{ .abstract_int = 1 },
        .i32 => .{ .i32 = 1 },
        else => .{ .u32 = 1 },
    };
}

fn domainError(ctx: *Ctx, name: []const u8, relation: []const u8) Error {
    return ctx.fail("{s} must be called with a value {s}", .{ name, relation });
}

/// A function of one float.
fn unaryFloat(ctx: *Ctx, f: builtins.Fn, a: Value) Error!Value {
    const x = floatOf(a);
    const r: f64 = switch (f) {
        .cos => @cos(x),
        .sin => @sin(x),
        .cosh => std.math.cosh(x),
        .floor => @floor(x),
        .fract => x - @floor(x),
        .round => roundHalfEven(x),
        .sqrt => if (x < 0) return domainError(ctx, "sqrt", ">= 0") else @sqrt(x),
        .inverseSqrt => if (x <= 0) return domainError(ctx, "inverseSqrt", "> 0") else 1.0 / @sqrt(x),
        .log => if (x <= 0) return domainError(ctx, "log", "> 0") else @log(x),
        .exp => blk: {
            const e = @exp(x);
            if (rounded(a, e) == null) return ctx.fail("e^{s} cannot be represented as '{s}'", .{ try scalarText(ctx, a), floatTypeName(a) });
            break :blk e;
        },
        else => unreachable,
    };
    return finite(ctx, a, r);
}

fn powScalar(ctx: *Ctx, a: Value, b: Value) Error!Value {
    const x = floatOf(a);
    const y = floatOf(b);
    const bad = x < 0 or (x == 0 and y <= 0);
    const r = std.math.pow(f64, x, y);
    if (!bad) if (rounded(a, r)) |v| return v;
    return ctx.fail("'{s} ^ {s}' cannot be represented as '{s}'", .{ try scalarText(ctx, a), try scalarText(ctx, b), floatTypeName(a) });
}

fn clampScalar(ctx: *Ctx, e: Value, low: Value, high: Value) Error!Value {
    if (compare(low, high) == .gt) {
        return ctx.fail("clamp called with 'low' ({s}) greater than 'high' ({s})", .{ try scalarText(ctx, low), try scalarText(ctx, high) });
    }
    const upper = if (compare(e, low) == .lt) low else e;
    return if (compare(upper, high) == .gt) high else upper;
}

fn smoothstepScalar(ctx: *Ctx, low: Value, high: Value, x: Value) Error!Value {
    if (compare(low, high) == .eq) {
        return ctx.fail("smoothstep called with 'low' ({s}) equal to 'high' ({s})", .{ try scalarText(ctx, low), try scalarText(ctx, high) });
    }
    const zero_v = floatLike(x, 0);
    const ratio = try arith(ctx, .div, try arith(ctx, .sub, x, low), try arith(ctx, .sub, high, low));
    const t = try clampScalar(ctx, ratio, zero_v, oneLike(x));
    const three = floatLike(x, 3);
    const two = floatLike(x, 2);
    const inner = try arith(ctx, .sub, three, try arith(ctx, .mul, two, t));
    return arith(ctx, .mul, try arith(ctx, .mul, t, t), inner);
}

fn absScalar(v: Value) Value {
    return switch (v) {
        .abstract_int => |x| .{ .abstract_int = if (x < 0) 0 -% x else x },
        .i32 => |x| .{ .i32 = if (x < 0) 0 -% x else x },
        .i64 => |x| .{ .i64 = if (x < 0) 0 -% x else x },
        .abstract_float => |x| .{ .abstract_float = @abs(x) },
        .f32 => |x| .{ .f32 = @abs(x) },
        .f16 => |x| .{ .f16 = @abs(x) },
        else => v, // u32, u64
    };
}

/// A function applied to one component of each argument (`args` all scalars).
fn scalarCall(ctx: *Ctx, f: builtins.Fn, args: []const Value) Error!Value {
    switch (f) {
        .abs => return absScalar(args[0]),
        .max => return if (compare(args[0], args[1]) == .lt) args[1] else args[0],
        .min => return if (compare(args[1], args[0]) == .lt) args[1] else args[0],
        .clamp => return clampScalar(ctx, args[0], args[1], args[2]),
        .atan2 => return finite(ctx, args[0], std.math.atan2(floatOf(args[0]), floatOf(args[1]))),
        .pow => return powScalar(ctx, args[0], args[1]),
        .step => return floatLike(args[0], if (compare(args[1], args[0]) == .lt) 0 else 1),
        .smoothstep => return smoothstepScalar(ctx, args[0], args[1], args[2]),
        .mix => {
            const e3 = args[2];
            const left = try arith(ctx, .mul, args[0], try arith(ctx, .sub, oneLike(e3), e3));
            return arith(ctx, .add, left, try arith(ctx, .mul, args[1], e3));
        },
        else => return unaryFloat(ctx, f, args[0]),
    }
}

/// `scalarCall` over the components of the composite arguments, scalar arguments applying to every component.
fn componentwise(ctx: *Ctx, f: builtins.Fn, args: []const Value) Error!Value {
    var n: u32 = 0;
    var any = false;
    for (args) |a| if (isComposite(a)) {
        n = a.count();
        any = true;
        break;
    };
    if (!any) return scalarCall(ctx, f, args);
    const out = try ctx.gpa.alloc(Value, n);
    var buf: [3]Value = undefined;
    for (out, 0..) |*o, i| {
        for (args, buf[0..args.len]) |a, *b| b.* = if (isComposite(a)) a.at(@intCast(i)) else a;
        o.* = try scalarCall(ctx, f, buf[0..args.len]);
    }
    return .{ .composite = out };
}

fn dotOf(ctx: *Ctx, a: Value, b: Value) Error!Value {
    return dot(ctx, a.count(), ColOf{ .v = a }, ColOf{ .v = b });
}

fn lengthOf(ctx: *Ctx, e: Value) Error!Value {
    if (!isComposite(e)) return absScalar(e);
    const sum = try dotOf(ctx, e, e);
    return finite(ctx, sum, @sqrt(floatOf(sum)));
}

fn crossOf(ctx: *Ctx, a: Value, b: Value) Error!Value {
    const out = try ctx.gpa.alloc(Value, 3);
    for (out, 0..) |*o, i| {
        const j: u32 = @intCast((i + 1) % 3);
        const k: u32 = @intCast((i + 2) % 3);
        const left = try arith(ctx, .mul, a.at(j), b.at(k));
        const right = try arith(ctx, .mul, a.at(k), b.at(j));
        o.* = try arith(ctx, .sub, left, right);
    }
    return .{ .composite = out };
}

fn selectOf(ctx: *Ctx, f: Value, t: Value, cond: Value) Error!Value {
    if (!isComposite(cond)) return if (cond.bool) t else f;
    const out = try ctx.gpa.alloc(Value, cond.count());
    for (out, 0..) |*o, i| o.* = if (cond.at(@intCast(i)).bool) t.at(@intCast(i)) else f.at(@intCast(i));
    return .{ .composite = out };
}

/// Evaluates the call of the built-in function `f` (a `@const` one, see `builtins.Fn.isConst`) whose arguments `args`
/// are constants of the parameter types `builtins.resolveCall` chose. Reports Tint's domain and overflow errors.
pub fn call(ctx: *Ctx, f: builtins.Fn, args: []const Value) Error!Value {
    switch (f) {
        .dot => return dotOf(ctx, args[0], args[1]),
        .length => return lengthOf(ctx, args[0]),
        .normalize => {
            const len = try lengthOf(ctx, args[0]);
            if (floatOf(len) == 0) return ctx.fail("zero length vector can not be normalized", .{});
            return lift(ctx, .div, args[0], len);
        },
        .cross => return crossOf(ctx, args[0], args[1]),
        .reflect => {
            const d = try dotOf(ctx, args[1], args[0]);
            const k = try arith(ctx, .mul, floatLike(d, 2), d);
            return lift(ctx, .sub, args[0], try lift(ctx, .mul, args[1], k));
        },
        .select => return selectOf(ctx, args[0], args[1], args[2]),
        else => return componentwise(ctx, f, args),
    }
}

const testing = std.testing;

fn testCtx(arena: *std.heap.ArenaAllocator) Ctx {
    return .{ .gpa = arena.allocator() };
}

fn expectFails(ctx: *Ctx, message: []const u8, result: Error!Value) !void {
    try testing.expectError(error.ConstEval, result);
    try testing.expectEqualStrings(message, ctx.message);
}

fn ai(x: i64) Value {
    return .{ .abstract_int = x };
}

test "integer literals and their ranges" {
    try testing.expect(parseInt("0").ok.eql(ai(0)));
    try testing.expect(parseInt("9223372036854775807").ok.eql(ai(std.math.maxInt(i64))));
    try testing.expectEqualStrings("abstract-int", parseInt("9223372036854775808").overflow);
    try testing.expectEqualStrings("abstract-int", parseInt("0xffffffffffffffff").overflow);
    try testing.expectEqualStrings("abstract-int", parseInt("0x1ffffffffffffffff").overflow);
    try testing.expect(parseInt("0x7fffffffffffffff").ok.eql(ai(std.math.maxInt(i64))));
    try testing.expect(parseInt("2147483647i").ok.eql(.{ .i32 = 2147483647 }));
    try testing.expectEqualStrings("i32", parseInt("2147483648i").overflow);
    try testing.expectEqualStrings("i32", parseInt("0x80000000i").overflow);
    try testing.expect(parseInt("4294967295u").ok.eql(.{ .u32 = 4294967295 }));
    try testing.expect(parseInt("0xFFFFFFFFu").ok.eql(.{ .u32 = 4294967295 }));
    try testing.expectEqualStrings("u32", parseInt("4294967296u").overflow);
}

test "float literals and their ranges" {
    try testing.expect(parseFloat("1.5").ok.eql(.{ .abstract_float = 1.5 }));
    try testing.expect(parseFloat("1.").ok.eql(.{ .abstract_float = 1 }));
    try testing.expect(parseFloat(".5").ok.eql(.{ .abstract_float = 0.5 }));
    try testing.expect(parseFloat("1e3").ok.eql(.{ .abstract_float = 1000 }));
    try testing.expect(parseFloat("1f").ok.eql(.{ .f32 = 1 }));
    try testing.expect(parseFloat("0.1f").ok.eql(.{ .f32 = 0.1 }));
    try testing.expect(parseFloat("0x1p3").ok.eql(.{ .abstract_float = 8 }));
    try testing.expect(parseFloat("0x1.8p1f").ok.eql(.{ .f32 = 3 }));
    try testing.expect(parseFloat("0x1.8p+1").ok.eql(.{ .abstract_float = 3 }));
    try testing.expect(parseFloat("1e-310").ok.eql(.{ .abstract_float = 1e-310 }));
    try testing.expect(parseFloat("1e-46f").ok.eql(.{ .f32 = 0 }));
    try testing.expect(parseFloat("3.4028234e38f").ok.eql(.{ .f32 = std.math.floatMax(f32) }));
    try testing.expectEqualStrings("f32", parseFloat("3.4028235e38f").overflow);
    try testing.expectEqualStrings("f32", parseFloat("1e39f").overflow);
    try testing.expectEqualStrings("abstract-float", parseFloat("1e309").overflow);
    try testing.expect(parseFloat("1.5h").ok.eql(.{ .f16 = 1.5 }));
    try testing.expect(parseFloat("1h").ok.eql(.{ .f16 = 1 }));
    try testing.expect(parseFloat("0x1p-2h").ok.eql(.{ .f16 = 0.25 }));
    try testing.expect(parseFloat("0.1h").ok.eql(.{ .f16 = 0.1 }));
    try testing.expect(parseFloat("65504h").ok.eql(.{ .f16 = 65504 }));
    try testing.expect(parseFloat("1e-8h").ok.eql(.{ .f16 = 0 }));
    try testing.expectEqualStrings("f16", parseFloat("65505h").overflow);
    try testing.expectEqualStrings("f16", parseFloat("1e5h").overflow);
}

test "implicit conversions check ranges" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    var pool = try Pool.init(arena.allocator());
    try testing.expect((try convert(&ctx, &pool, ai(-2147483648), .i32)).eql(.{ .i32 = -2147483648 }));
    try expectFails(&ctx, "value 2147483648 cannot be represented as 'i32'", convert(&ctx, &pool, ai(2147483648), .i32));
    try expectFails(&ctx, "value -2147483649 cannot be represented as 'i32'", convert(&ctx, &pool, ai(-2147483649), .i32));
    try testing.expect((try convert(&ctx, &pool, ai(4294967295), .u32)).eql(.{ .u32 = 4294967295 }));
    try expectFails(&ctx, "value -1 cannot be represented as 'u32'", convert(&ctx, &pool, ai(-1), .u32));
    try expectFails(&ctx, "value 4294967296 cannot be represented as 'u32'", convert(&ctx, &pool, ai(4294967296), .u32));
    try testing.expect((try convert(&ctx, &pool, ai(16777217), .f32)).eql(.{ .f32 = 16777216 }));
    try testing.expect((try convert(&ctx, &pool, ai(3), .abstract_float)).eql(.{ .abstract_float = 3 }));
    try testing.expect((try convert(&ctx, &pool, .{ .abstract_float = 0.1 }, .f32)).eql(.{ .f32 = 0.1 }));
    try testing.expect((try convert(&ctx, &pool, .{ .abstract_float = 3.4028234663852886e38 }, .f32)).eql(.{ .f32 = std.math.floatMax(f32) }));
    try expectFails(&ctx, "value 340282349999999991754788743781432688640.0 cannot be represented as 'f32'", convert(&ctx, &pool, .{ .abstract_float = 3.4028235e38 }, .f32));
    try expectFails(&ctx, "value 1.0000000000000001e+50 cannot be represented as 'f32'", convert(&ctx, &pool, .{ .abstract_float = 1e50 }, .f32));
    try testing.expect((try convert(&ctx, &pool, .{ .abstract_float = -1e-50 }, .f32)).eql(.{ .f32 = -0.0 }));
    // Composites convert elementwise, matrices through their columns, splats stay splats.
    const col: Value = .{ .composite = &.{ ai(1), ai(2) } };
    const m: Value = .{ .composite = &.{ col, col } };
    const mt = try pool.mat(2, 2, .f32);
    const got = try convert(&ctx, &pool, m, mt);
    try testing.expect(got.at(1).at(1).eql(.{ .f32 = 2 }));
    const one = ai(7);
    const splat: Value = .{ .splat = .{ .elem = &one, .count = 3 } };
    const sv = try convert(&ctx, &pool, splat, try pool.vec(3, .u32));
    try testing.expect(sv == .splat and sv.at(2).eql(.{ .u32 = 7 }));
    const neg = ai(-7);
    try expectFails(&ctx, "value -7 cannot be represented as 'u32'", convert(&ctx, &pool, .{ .splat = .{ .elem = &neg, .count = 2 } }, try pool.vec(2, .u32)));
}

test "explicit conversions saturate floats and wrap integers" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    try testing.expect((try cast(&ctx, .{ .f32 = 1e10 }, .i32)).eql(.{ .i32 = std.math.maxInt(i32) }));
    try testing.expect((try cast(&ctx, .{ .f32 = -1e10 }, .i32)).eql(.{ .i32 = std.math.minInt(i32) }));
    try testing.expect((try cast(&ctx, .{ .f32 = -1.5 }, .i32)).eql(.{ .i32 = -1 }));
    try testing.expect((try cast(&ctx, .{ .abstract_float = 2.9 }, .u32)).eql(.{ .u32 = 2 }));
    try testing.expect((try cast(&ctx, .{ .f32 = -0.5 }, .u32)).eql(.{ .u32 = 0 }));
    try testing.expect((try cast(&ctx, .{ .abstract_float = 1e10 }, .u32)).eql(.{ .u32 = std.math.maxInt(u32) }));
    try testing.expect((try cast(&ctx, .{ .f32 = std.math.nan(f32) }, .i32)).eql(.{ .i32 = 0 }));
    try testing.expect((try cast(&ctx, .{ .u32 = 3000000000 }, .i32)).eql(.{ .i32 = -1294967296 }));
    try testing.expect((try cast(&ctx, .{ .i32 = -1 }, .u32)).eql(.{ .u32 = 4294967295 }));
    try testing.expect((try cast(&ctx, .{ .bool = true }, .f32)).eql(.{ .f32 = 1 }));
    try testing.expect((try cast(&ctx, .{ .bool = true }, .i32)).eql(.{ .i32 = 1 }));
    try testing.expect((try cast(&ctx, .{ .bool = false }, .u32)).eql(.{ .u32 = 0 }));
    try testing.expect((try cast(&ctx, .{ .f32 = 0.5 }, .bool)).eql(.{ .bool = true }));
    try testing.expect((try cast(&ctx, .{ .f32 = 0.0 }, .bool)).eql(.{ .bool = false }));
    try testing.expect((try cast(&ctx, .{ .u32 = 0 }, .bool)).eql(.{ .bool = false }));
    try testing.expect((try cast(&ctx, .{ .i32 = 4 }, .bool)).eql(.{ .bool = true }));
    try testing.expect((try cast(&ctx, ai(4), .bool)).eql(.{ .bool = true }));
    try testing.expect((try cast(&ctx, .{ .bool = true }, .bool)).eql(.{ .bool = true }));
    try testing.expect((try cast(&ctx, .{ .u32 = 16777217 }, .f32)).eql(.{ .f32 = 16777216 }));
    try testing.expect((try cast(&ctx, .{ .i32 = -3 }, .f32)).eql(.{ .f32 = -3 }));
    try testing.expect((try cast(&ctx, ai(3), .f32)).eql(.{ .f32 = 3 }));
    try testing.expect((try cast(&ctx, .{ .f32 = 2 }, .f32)).eql(.{ .f32 = 2 }));
    try testing.expect((try cast(&ctx, .{ .i32 = 2 }, .i32)).eql(.{ .i32 = 2 }));
    try testing.expect((try cast(&ctx, .{ .u32 = 2 }, .u32)).eql(.{ .u32 = 2 }));
    try expectFails(&ctx, "value -1 cannot be represented as 'u32'", cast(&ctx, ai(-1), .u32));
    try expectFails(&ctx, "value 3000000000 cannot be represented as 'i32'", cast(&ctx, ai(3000000000), .i32));
    try expectFails(&ctx, "value 10000000000000000303786028427003666890752.0 cannot be represented as 'f32'", cast(&ctx, .{ .abstract_float = 1e40 }, .f32));
    const one: Value = .{ .abstract_float = 1.5 };
    const v = try cast(&ctx, .{ .composite = &.{ .{ .f32 = 1.5 }, .{ .f32 = -2.5 } } }, .i32);
    try testing.expect(v.at(0).eql(.{ .i32 = 1 }) and v.at(1).eql(.{ .i32 = -2 }));
    const s = try cast(&ctx, .{ .splat = .{ .elem = &one, .count = 3 } }, .i32);
    try testing.expect(s == .splat and s.at(0).eql(.{ .i32 = 1 }));
}

fn bin(ctx: *Ctx, op: builtins.BinaryOp, a: Value, b: Value) Error!Value {
    return binary(ctx, op, .elementwise, a, b);
}

test "abstract-int is checked, i32 and u32 wrap" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    const max = std.math.maxInt(i64);
    const min = std.math.minInt(i64);
    try expectFails(&ctx, "'9223372036854775807 + 1' cannot be represented as 'abstract-int'", bin(&ctx, .add, ai(max), ai(1)));
    try expectFails(&ctx, "'-9223372036854775808 - 1' cannot be represented as 'abstract-int'", bin(&ctx, .sub, ai(min), ai(1)));
    try expectFails(&ctx, "'3000000000 * 4000000000' cannot be represented as 'abstract-int'", bin(&ctx, .mul, ai(3000000000), ai(4000000000)));
    try expectFails(&ctx, "'-9223372036854775808 / -1' cannot be represented as 'abstract-int'", bin(&ctx, .div, ai(min), ai(-1)));
    try expectFails(&ctx, "'-9223372036854775808 % -1' cannot be represented as 'abstract-int'", bin(&ctx, .rem, ai(min), ai(-1)));
    try testing.expect((try bin(&ctx, .div, ai(-5), ai(2))).eql(ai(-2)));
    try testing.expect((try bin(&ctx, .rem, ai(-5), ai(3))).eql(ai(-2)));
    try testing.expect((try bin(&ctx, .sub, ai(min), ai(-1))).eql(ai(min + 1)));
    try testing.expect((try bin(&ctx, .bit_xor, ai(5), ai(3))).eql(ai(6)));
    try testing.expect((try bin(&ctx, .bit_and, ai(6), ai(3))).eql(ai(2)));
    try testing.expect((try bin(&ctx, .bit_or, ai(6), ai(3))).eql(ai(7)));
    try testing.expect((try unary(&ctx, .neg, ai(min))).eql(ai(min)));
    try testing.expect((try unary(&ctx, .complement, ai(5))).eql(ai(-6)));

    const imin: Value = .{ .i32 = std.math.minInt(i32) };
    const imax: Value = .{ .i32 = std.math.maxInt(i32) };
    try testing.expect((try bin(&ctx, .add, imax, .{ .i32 = 1 })).eql(imin));
    try testing.expect((try bin(&ctx, .sub, imin, .{ .i32 = 1 })).eql(imax));
    try testing.expect((try bin(&ctx, .mul, imax, .{ .i32 = 2 })).eql(.{ .i32 = -2 }));
    try expectFails(&ctx, "'-2147483648 / -1' cannot be represented as 'i32'", bin(&ctx, .div, imin, .{ .i32 = -1 }));
    try expectFails(&ctx, "'-2147483648 % -1' cannot be represented as 'i32'", bin(&ctx, .rem, imin, .{ .i32 = -1 }));
    try testing.expect((try bin(&ctx, .rem, .{ .i32 = -5 }, .{ .i32 = 3 })).eql(.{ .i32 = -2 }));
    try testing.expect((try bin(&ctx, .div, .{ .i32 = -7 }, .{ .i32 = 2 })).eql(.{ .i32 = -3 }));
    try testing.expect((try unary(&ctx, .neg, imin)).eql(imin));
    try testing.expect((try unary(&ctx, .complement, .{ .i32 = 0 })).eql(.{ .i32 = -1 }));
    try testing.expect((try bin(&ctx, .bit_xor, .{ .i32 = 5 }, .{ .i32 = 1 })).eql(.{ .i32 = 4 }));
    try testing.expect((try bin(&ctx, .bit_or, .{ .i32 = 4 }, .{ .i32 = 1 })).eql(.{ .i32 = 5 }));
    try testing.expect((try bin(&ctx, .bit_and, .{ .i32 = 7 }, .{ .i32 = 1 })).eql(.{ .i32 = 1 }));

    const umax: Value = .{ .u32 = std.math.maxInt(u32) };
    try testing.expect((try bin(&ctx, .add, umax, .{ .u32 = 1 })).eql(.{ .u32 = 0 }));
    try testing.expect((try bin(&ctx, .sub, .{ .u32 = 0 }, .{ .u32 = 1 })).eql(umax));
    try testing.expect((try bin(&ctx, .mul, umax, .{ .u32 = 2 })).eql(.{ .u32 = 4294967294 }));
    try testing.expect((try bin(&ctx, .div, .{ .u32 = 7 }, .{ .u32 = 2 })).eql(.{ .u32 = 3 }));
    try testing.expect((try bin(&ctx, .rem, .{ .u32 = 7 }, .{ .u32 = 4 })).eql(.{ .u32 = 3 }));
    try testing.expect((try unary(&ctx, .complement, .{ .u32 = 0 })).eql(umax));
    try testing.expect((try bin(&ctx, .bit_xor, .{ .u32 = 5 }, .{ .u32 = 1 })).eql(.{ .u32 = 4 }));
    try testing.expect((try bin(&ctx, .bit_or, .{ .u32 = 4 }, .{ .u32 = 1 })).eql(.{ .u32 = 5 }));
    try testing.expect((try bin(&ctx, .bit_and, .{ .u32 = 7 }, .{ .u32 = 1 })).eql(.{ .u32 = 1 }));
    try testing.expect((try bin(&ctx, .lt, .{ .u32 = 1 }, .{ .u32 = 2 })).eql(.{ .bool = true }));
    try testing.expect((try bin(&ctx, .ge, .{ .i32 = 1 }, .{ .i32 = 2 })).eql(.{ .bool = false }));
    try testing.expect((try bin(&ctx, .le, ai(2), ai(2))).eql(.{ .bool = true }));
    try testing.expect((try bin(&ctx, .gt, ai(2), ai(2))).eql(.{ .bool = false }));
    try testing.expect((try bin(&ctx, .eq, ai(2), ai(2))).eql(.{ .bool = true }));
    try testing.expect((try bin(&ctx, .ne, ai(2), ai(2))).eql(.{ .bool = false }));
}

test "floats are exact and finite" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    const f = struct {
        fn a(x: f64) Value {
            return .{ .abstract_float = x };
        }
        fn s(x: f32) Value {
            return .{ .f32 = x };
        }
    };
    try testing.expect((try bin(&ctx, .add, f.a(0.1), f.a(0.2))).eql(f.a(0.30000000000000004)));
    try testing.expect((try bin(&ctx, .add, f.s(0.1), f.s(0.2))).eql(f.s(0.3)));
    try testing.expect((try bin(&ctx, .div, f.s(1), f.s(3))).eql(f.s(1.0 / 3.0)));
    try testing.expect((try bin(&ctx, .rem, f.a(5.5), f.a(2))).eql(f.a(1.5)));
    try testing.expect((try bin(&ctx, .rem, f.a(-5.5), f.a(2))).eql(f.a(-1.5)));
    try testing.expect((try bin(&ctx, .mul, f.s(3e38), f.s(0.5))).eql(f.s(1.5e38)));
    try testing.expect((try bin(&ctx, .sub, f.s(1e-45), f.s(1e-45))).eql(f.s(0)));
    try testing.expect((try bin(&ctx, .lt, f.a(1), f.a(2))).eql(.{ .bool = true }));
    try testing.expect((try bin(&ctx, .eq, f.s(1), f.s(1))).eql(.{ .bool = true }));
    try testing.expect((try unary(&ctx, .neg, f.a(1.5))).eql(f.a(-1.5)));
    try testing.expect((try unary(&ctx, .neg, f.s(1.5))).eql(f.s(-1.5)));
    try expectFails(&ctx, "'1.0 / 0.0' cannot be represented as 'abstract-float'", bin(&ctx, .div, f.a(1), f.a(0)));
    try expectFails(&ctx, "'0.0 / 0.0' cannot be represented as 'f32'", bin(&ctx, .div, f.s(0), f.s(0)));
    try expectFails(&ctx, "'1.0 % 0.0' cannot be represented as 'abstract-float'", bin(&ctx, .rem, f.a(1), f.a(0)));
    try expectFails(&ctx, "'1e+308 + 1e+308' cannot be represented as 'abstract-float'", bin(&ctx, .add, f.a(1e308), f.a(1e308)));
    try expectFails(&ctx, "'300000000549775575777803994281145270272.0 * 2.0' cannot be represented as 'f32'", bin(&ctx, .mul, f.s(3e38), f.s(2)));
}

test "shifts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    const sh = struct {
        fn run(c: *Ctx, op: builtins.BinaryOp, a: Value, n: u32) Error!Value {
            return binary(c, op, .elementwise, a, .{ .u32 = n });
        }
    }.run;
    try testing.expect((try sh(&ctx, .shl, ai(1), 62)).eql(ai(1 << 62)));
    try testing.expect((try sh(&ctx, .shl, ai(-1), 63)).eql(ai(std.math.minInt(i64))));
    try testing.expect((try sh(&ctx, .shl, ai(0), 63)).eql(ai(0)));
    try expectFails(&ctx, "shift left operation results in sign change", sh(&ctx, .shl, ai(1), 63));
    try expectFails(&ctx, "shift left operation results in sign change", sh(&ctx, .shl, ai(3), 62));
    try expectFails(&ctx, "shift left operation results in sign change", sh(&ctx, .shl, ai(-3), 63));
    try expectFails(&ctx, "'1 << 64' cannot be represented as 'abstract-int'", sh(&ctx, .shl, ai(1), 64));
    try testing.expect((try sh(&ctx, .shr, ai(-8), 1)).eql(ai(-4)));
    try testing.expect((try sh(&ctx, .shr, ai(-8), 70)).eql(ai(-1)));
    try testing.expect((try sh(&ctx, .shr, ai(8), 70)).eql(ai(0)));
    try testing.expect((try sh(&ctx, .shl, .{ .i32 = 1 }, 30)).eql(.{ .i32 = 1 << 30 }));
    try testing.expect((try sh(&ctx, .shl, .{ .i32 = -1 }, 31)).eql(.{ .i32 = std.math.minInt(i32) }));
    try expectFails(&ctx, "shift left operation results in sign change", sh(&ctx, .shl, .{ .i32 = 1 }, 31));
    try expectFails(&ctx, "shift left operation results in sign change", sh(&ctx, .shl, .{ .i32 = std.math.maxInt(i32) }, 1));
    try expectFails(&ctx, "shift left value must be less than the bit width of the lhs, which is 32", sh(&ctx, .shl, .{ .i32 = 1 }, 32));
    try expectFails(&ctx, "shift right value must be less than the bit width of the lhs, which is 32", sh(&ctx, .shr, .{ .i32 = 1 }, 32));
    try testing.expect((try sh(&ctx, .shr, .{ .i32 = -8 }, 1)).eql(.{ .i32 = -4 }));
    try testing.expect((try sh(&ctx, .shl, .{ .u32 = 1 }, 31)).eql(.{ .u32 = 0x80000000 }));
    try testing.expect((try sh(&ctx, .shr, .{ .u32 = 0x80000000 }, 31)).eql(.{ .u32 = 1 }));
    try expectFails(&ctx, "'4294967295 << 1' cannot be represented as 'u32'", sh(&ctx, .shl, .{ .u32 = 0xffffffff }, 1));
    try expectFails(&ctx, "shift left value must be less than the bit width of the lhs, which is 32", sh(&ctx, .shl, .{ .u32 = 1 }, 32));
}

test "operators lift over vectors and matrices" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    const v = struct {
        var ring: [64][2]Value = undefined;
        var next: usize = 0;
        fn f(a: f32, b: f32) Value {
            next = (next + 1) % ring.len;
            ring[next] = .{ .{ .f32 = a }, .{ .f32 = b } };
            return .{ .composite = &ring[next] };
        }
    }.f;
    const two: Value = .{ .f32 = 2 };
    try testing.expect((try binary(&ctx, .mul, .vec_scalar, v(1, 2), two)).eql(v(2, 4)));
    try testing.expect((try binary(&ctx, .sub, .scalar_vec, two, v(1, 2))).eql(v(1, 0)));
    try testing.expect((try binary(&ctx, .add, .elementwise, v(1, 2), v(3, 4))).eql(v(4, 6)));
    const cmpv = try binary(&ctx, .lt, .elementwise, v(1, 5), v(3, 4));
    try testing.expect(cmpv.at(0).eql(.{ .bool = true }) and cmpv.at(1).eql(.{ .bool = false }));
    const neg = try unary(&ctx, .neg, v(1, -2));
    try testing.expect(neg.eql(v(-1, 2)));
    const not = try unary(&ctx, .not, .{ .composite = &.{ .{ .bool = true }, .{ .bool = false } } });
    try testing.expect(not.at(0).eql(.{ .bool = false }));
    // m = [[1, 2], [3, 4]] by columns: m * (1, 1) = (1 + 3, 2 + 4), (1, 1) * m = (1 + 2, 3 + 4).
    const m: Value = .{ .composite = &.{ v(1, 2), v(3, 4) } };
    try testing.expect((try binary(&ctx, .mul, .mat_vec, m, v(1, 1))).eql(v(4, 6)));
    try testing.expect((try binary(&ctx, .mul, .vec_mat, v(1, 1), m)).eql(v(3, 7)));
    const id: Value = .{ .composite = &.{ v(1, 0), v(0, 1) } };
    try testing.expect((try binary(&ctx, .mul, .mat_mat, m, id)).eql(m));
    const sq = try binary(&ctx, .mul, .mat_mat, m, m); // columns (1,2)*m = (1+6, 2+8), (3,4)*m
    try testing.expect(sq.at(0).eql(v(7, 10)) and sq.at(1).eql(v(15, 22)));
    const ms = try binary(&ctx, .mul, .mat_scalar, m, two);
    try testing.expect(ms.at(1).eql(v(6, 8)));
    const sm = try binary(&ctx, .mul, .scalar_mat, two, m);
    try testing.expect(sm.at(0).eql(v(2, 4)));
    const madd = try binary(&ctx, .add, .elementwise, m, m);
    try testing.expect(madd.at(1).eql(v(6, 8)));
    try expectFails(&ctx, "'300000000549775575777803994281145270272.0 * 300000000549775575777803994281145270272.0' cannot be represented as 'f32'", binary(&ctx, .mul, .mat_vec, .{ .composite = &.{v(3e38, 0)} }, .{ .composite = &.{.{ .f32 = 3e38 }} }));
}

test "division by zero is found in integer components only" {
    const one: Value = .{ .i32 = 1 };
    const zero_v: Value = .{ .i32 = 0 };
    try testing.expect(hasIntegerZero(zero_v));
    try testing.expect(hasIntegerZero(ai(0)));
    try testing.expect(hasIntegerZero(.{ .u32 = 0 }));
    try testing.expect(!hasIntegerZero(one));
    try testing.expect(hasIntegerZero(.{ .composite = &.{ one, zero_v } }));
    try testing.expect(!hasIntegerZero(.{ .composite = &.{ one, one } }));
    try testing.expect(hasIntegerZero(.{ .splat = .{ .elem = &zero_v, .count = 2 } }));
    try testing.expect(!hasIntegerZero(.{ .f32 = 0 }));
    try testing.expect(!hasIntegerZero(.{ .bool = false }));
}

test "constructors build values" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    var pool = try Pool.init(arena.allocator());
    const v3 = try pool.vec(3, .f32);
    const m22 = try pool.mat(2, 2, .f32);
    // zero
    const z = try construct(&ctx, &pool, .{ .result = m22, .element = .f32, .kind = .zero }, &.{});
    try testing.expect(z.at(1).at(1).eql(.{ .f32 = 0 }));
    const za = try construct(&ctx, &pool, .{ .result = try pool.array(.u32, 4), .element = .u32, .kind = .zero }, &.{});
    try testing.expectEqual(@as(u32, 4), za.count());
    const s = try pool.addStruct(1, "S", &.{ .{ .name = "a", .type = .f32 }, .{ .name = "b", .type = v3 } });
    const zs = try construct(&ctx, &pool, .{ .result = s, .element = s, .kind = .zero }, &.{});
    try testing.expect(zs.at(0).eql(.{ .f32 = 0 }));
    // splat, with conversion of the argument
    const sp = try construct(&ctx, &pool, .{ .result = v3, .element = .f32, .kind = .splat }, &.{ai(2)});
    try testing.expect(sp.at(2).eql(.{ .f32 = 2 }));
    // convert (explicit): vec3<f32>(vec3<i32>)
    const cv = try construct(&ctx, &pool, .{ .result = v3, .element = .f32, .kind = .convert }, &.{.{ .composite = &.{ .{ .i32 = 1 }, .{ .i32 = 2 }, .{ .i32 = 3 } } }});
    try testing.expect(cv.at(1).eql(.{ .f32 = 2 }));
    // compose: vec3f(vec2(1, 2), 3), and a matrix from scalars and from columns
    const vc = try construct(&ctx, &pool, .{ .result = v3, .element = .f32, .kind = .compose }, &.{ .{ .composite = &.{ ai(1), ai(2) } }, ai(3) });
    try testing.expect(vc.at(2).eql(.{ .f32 = 3 }));
    const mc = try construct(&ctx, &pool, .{ .result = m22, .element = .f32, .kind = .compose }, &.{ ai(1), ai(2), ai(3), ai(4) });
    try testing.expect(mc.at(1).at(0).eql(.{ .f32 = 3 }));
    // elements and members
    const el = try construct(&ctx, &pool, .{ .result = try pool.array(.u32, 2), .element = .u32, .kind = .elements }, &.{ ai(1), ai(2) });
    try testing.expect(el.at(1).eql(.{ .u32 = 2 }));
    const mem = try construct(&ctx, &pool, .{ .result = s, .element = s, .kind = .members }, &.{ ai(1), .{ .composite = &.{ ai(1), ai(2), ai(3) } } });
    try testing.expect(mem.at(1).at(2).eql(.{ .f32 = 3 }));
    // scalar conversion through `convert`
    const sc = try construct(&ctx, &pool, .{ .result = .i32, .element = .i32, .kind = .convert }, &.{.{ .f32 = 2.5 }});
    try testing.expect(sc.eql(.{ .i32 = 2 }));
    // a failing conversion names the argument
    try expectFails(&ctx, "value 1.0000000000000001e+50 cannot be represented as 'f32'", construct(&ctx, &pool, .{ .result = try pool.vec(2, .f32), .element = .f32, .kind = .compose }, &.{ ai(1), .{ .abstract_float = 1e50 } }));
    try testing.expectEqual(@as(u32, 1), ctx.arg);
    try expectFails(&ctx, "value 1.0000000000000001e+50 cannot be represented as 'f32'", construct(&ctx, &pool, .{ .result = try pool.array(.f32, 2), .element = .f32, .kind = .elements }, &.{ ai(1), .{ .abstract_float = 1e50 } }));
    try expectFails(&ctx, "value 1.0000000000000001e+50 cannot be represented as 'f32'", construct(&ctx, &pool, .{ .result = s, .element = s, .kind = .members }, &.{ .{ .abstract_float = 1e50 }, undefined }));
    try testing.expectEqual(@as(u32, 0), ctx.arg);
}

test "prefix operators on splats, and zero values of abstract types" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    var pool = try Pool.init(arena.allocator());
    const one: Value = .{ .i32 = 1 };
    const neg = try unary(&ctx, .neg, .{ .splat = .{ .elem = &one, .count = 3 } });
    try testing.expect(neg == .splat and neg.at(2).eql(.{ .i32 = -1 }));
    try testing.expect((try zero(&ctx, &pool, .abstract_float)).eql(.{ .abstract_float = 0 }));
    const m = try zero(&ctx, &pool, try pool.mat(2, 3, .abstract_float));
    try testing.expectEqual(@as(u32, 2), m.count());
    try testing.expectEqual(@as(u32, 3), m.at(1).count());
    try testing.expect(m.at(1).at(2).eql(.{ .abstract_float = 0 }));
}

fn af(x: f64) Value {
    return .{ .abstract_float = x };
}

fn f32v(x: f32) Value {
    return .{ .f32 = x };
}

fn vec(items: []const Value) Value {
    return .{ .composite = items };
}

fn callOk(arena: *std.heap.ArenaAllocator, f: builtins.Fn, args: []const Value) !Value {
    var ctx = testCtx(arena);
    return call(&ctx, f, args);
}

fn expectCall(arena: *std.heap.ArenaAllocator, want: Value, f: builtins.Fn, args: []const Value) !void {
    try testing.expect((try callOk(arena, f, args)).eql(want));
}

fn expectCallFails(arena: *std.heap.ArenaAllocator, message: []const u8, f: builtins.Fn, args: []const Value) !void {
    var ctx = testCtx(arena);
    try expectFails(&ctx, message, call(&ctx, f, args));
}

test "integer functions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    try expectCall(a, ai(3), .abs, &.{ai(-3)});
    try expectCall(a, .{ .i32 = std.math.minInt(i32) }, .abs, &.{.{ .i32 = std.math.minInt(i32) }});
    try expectCall(a, .{ .u32 = 7 }, .abs, &.{.{ .u32 = 7 }});
    try expectCall(a, ai(5), .max, &.{ ai(5), ai(2) });
    try expectCall(a, ai(2), .min, &.{ ai(5), ai(2) });
    try expectCall(a, .{ .u32 = 3 }, .clamp, &.{ .{ .u32 = 9 }, .{ .u32 = 1 }, .{ .u32 = 3 } });
    try expectCall(a, .{ .i32 = 1 }, .clamp, &.{ .{ .i32 = -9 }, .{ .i32 = 1 }, .{ .i32 = 3 } });
    try expectCall(a, .{ .i32 = 2 }, .clamp, &.{ .{ .i32 = 2 }, .{ .i32 = 1 }, .{ .i32 = 3 } });
    try expectCallFails(a, "clamp called with 'low' (3) greater than 'high' (2)", .clamp, &.{ ai(1), ai(3), ai(2) });
    // Componentwise, a scalar applying to every component; the failing component is the one reported.
    const lows = [_]Value{ ai(0), ai(5) };
    const highs = [_]Value{ ai(2), ai(4) };
    const xs = [_]Value{ ai(1), ai(1) };
    try expectCallFails(a, "clamp called with 'low' (5) greater than 'high' (4)", .clamp, &.{ vec(&xs), vec(&lows), vec(&highs) });
    const mx = try callOk(a, .max, &.{ vec(&xs), vec(&.{ ai(3), ai(0) }) });
    try testing.expect(mx.eql(vec(&.{ ai(3), ai(1) })));
}

test "float functions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    try expectCall(a, af(2), .sqrt, &.{af(4)});
    try expectCall(a, f32v(@floatCast(@sqrt(@as(f64, 2.0)))), .sqrt, &.{f32v(2)});
    try expectCall(a, af(0.5), .inverseSqrt, &.{af(4)});
    try expectCall(a, af(1), .exp, &.{af(0)});
    try expectCall(a, af(0), .log, &.{af(1)});
    try expectCall(a, af(0), .sin, &.{af(0)});
    try expectCall(a, af(1), .cos, &.{af(0)});
    try expectCall(a, af(1), .cosh, &.{af(0)});
    try expectCall(a, af(8), .pow, &.{ af(2), af(3) });
    try expectCall(a, af(0), .pow, &.{ af(0), af(2) });
    try expectCall(a, af(1), .floor, &.{af(1.75)});
    try expectCall(a, af(-2), .floor, &.{af(-1.25)});
    try expectCall(a, af(0.75), .fract, &.{af(-1.25)});
    try expectCall(a, f32v(1), .fract, &.{f32v(-1e-10)}); // rounds up to 1, which the spec allows
    try expectCall(a, af(std.math.pi / 4.0), .atan2, &.{ af(1), af(1) });
    try expectCall(a, af(0), .atan2, &.{ af(0), af(0) });
    try expectCall(a, af(-1.5), .min, &.{ af(-1.5), af(2) });
    try expectCall(a, af(2), .max, &.{ af(-1.5), af(2) });
    try expectCall(a, f32v(2.5), .abs, &.{f32v(-2.5)});
    try expectCall(a, af(0.5), .clamp, &.{ af(-1), af(0.5), af(0.75) });
    try expectCall(a, af(1), .step, &.{ af(0.5), af(0.5) });
    try expectCall(a, af(0), .step, &.{ af(0.5), af(0.25) });
    try expectCall(a, af(0.5), .smoothstep, &.{ af(0), af(1), af(0.5) });
    try expectCall(a, af(1), .smoothstep, &.{ af(0), af(1), af(7) });
    try expectCall(a, af(1), .smoothstep, &.{ af(1), af(0), af(-7) }); // edge0 above edge1 descends
    try expectCall(a, af(2), .mix, &.{ af(1), af(3), af(0.5) });
    try expectCall(a, f32v(2.5), .mix, &.{ f32v(1), f32v(3), f32v(0.75) });
    // Componentwise with a scalar factor.
    const lo = [_]Value{ af(0), af(10) };
    const hi = [_]Value{ af(2), af(20) };
    try expectCall(a, vec(&.{ af(1), af(15) }), .mix, &.{ vec(&lo), vec(&hi), af(0.5) });
}

test "round goes to the even neighbour on a tie" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    const cases = [_][2]f64{ .{ 0.5, 0 }, .{ 1.5, 2 }, .{ 2.5, 2 }, .{ 3.5, 4 }, .{ -0.5, -0.0 }, .{ -2.5, -2 }, .{ 2.4, 2 }, .{ 2.6, 3 }, .{ -2.6, -3 } };
    for (cases) |c| try expectCall(a, af(c[1]), .round, &.{af(c[0])});
}

test "float domain errors and overflow" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    try expectCallFails(a, "sqrt must be called with a value >= 0", .sqrt, &.{af(-1)});
    try expectCall(a, af(0), .sqrt, &.{af(0)});
    try expectCallFails(a, "inverseSqrt must be called with a value > 0", .inverseSqrt, &.{af(0)});
    try expectCallFails(a, "log must be called with a value > 0", .log, &.{af(0)});
    try expectCallFails(a, "e^1000.0 cannot be represented as 'abstract-float'", .exp, &.{af(1000)});
    try expectCallFails(a, "e^100.0 cannot be represented as 'f32'", .exp, &.{f32v(100)});
    try expectCallFails(a, "value inf cannot be represented as 'f32'", .cosh, &.{f32v(100)});
    try expectCallFails(a, "value inf cannot be represented as 'abstract-float'", .cosh, &.{af(1000)});
    try expectCallFails(a, "'-1.0 ^ 2.0' cannot be represented as 'abstract-float'", .pow, &.{ af(-1), af(2) });
    try expectCallFails(a, "'0.0 ^ 0.0' cannot be represented as 'abstract-float'", .pow, &.{ af(0), af(0) });
    try expectCallFails(a, "'10.0 ^ 100.0' cannot be represented as 'f32'", .pow, &.{ f32v(10), f32v(100) });
    try expectCallFails(a, "smoothstep called with 'low' (1.0) equal to 'high' (1.0)", .smoothstep, &.{ af(1), af(1), af(0.5) });
    try expectCallFails(a, "clamp called with 'low' (3.0) greater than 'high' (2.0)", .clamp, &.{ af(1), af(3), af(2) });
}

test "vector functions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    const v34 = [_]Value{ af(3), af(4) };
    const v12 = [_]Value{ af(1), af(2) };
    try expectCall(a, af(11), .dot, &.{ vec(&v34), vec(&v12) });
    try expectCall(a, af(5), .length, &.{vec(&v34)});
    try expectCall(a, af(3), .length, &.{af(-3)});
    try expectCall(a, vec(&.{ af(0.6), af(0.8) }), .normalize, &.{vec(&v34)});
    const x = [_]Value{ af(1), af(0), af(0) };
    const y = [_]Value{ af(0), af(1), af(0) };
    try expectCall(a, vec(&.{ af(0), af(0), af(1) }), .cross, &.{ vec(&x), vec(&y) });
    try expectCall(a, vec(&.{ af(0), af(0), af(-1) }), .cross, &.{ vec(&y), vec(&x) });
    // reflect(e1, e2) = e1 - 2 * dot(e2, e1) * e2
    const incoming = [_]Value{ af(1), af(-1) };
    const normal = [_]Value{ af(0), af(1) };
    try expectCall(a, vec(&.{ af(1), af(1) }), .reflect, &.{ vec(&incoming), vec(&normal) });
    // Integer dot products wrap like the operators.
    const big = [_]Value{ .{ .i32 = std.math.maxInt(i32) }, .{ .i32 = 0 } };
    const two = [_]Value{ .{ .i32 = 2 }, .{ .i32 = 0 } };
    try expectCall(a, .{ .i32 = -2 }, .dot, &.{ vec(&big), vec(&two) });
    const nothing = [_]Value{ af(0), af(0) };
    try expectCallFails(a, "zero length vector can not be normalized", .normalize, &.{vec(&nothing)});
    const huge = [_]Value{ f32v(3e38), f32v(3e38) };
    try expectCallFails(a, "'300000000549775575777803994281145270272.0 * 300000000549775575777803994281145270272.0' cannot be represented as 'f32'", .length, &.{vec(&huge)});
}

test "select picks per component" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    try expectCall(a, ai(2), .select, &.{ ai(1), ai(2), .{ .bool = true } });
    try expectCall(a, ai(1), .select, &.{ ai(1), ai(2), .{ .bool = false } });
    const f = [_]Value{ ai(1), ai(2) };
    const t = [_]Value{ ai(3), ai(4) };
    const cond = [_]Value{ .{ .bool = true }, .{ .bool = false } };
    try expectCall(a, vec(&.{ ai(3), ai(2) }), .select, &.{ vec(&f), vec(&t), vec(&cond) });
    try expectCall(a, vec(&t), .select, &.{ vec(&f), vec(&t), .{ .bool = true } });
}

fn hv(x: f16) Value {
    return .{ .f16 = x };
}

test "f16: conversions check its range" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    var pool = try Pool.init(arena.allocator());
    try testing.expect((try convert(&ctx, &pool, ai(2049), .f16)).eql(hv(2048)));
    try testing.expect((try convert(&ctx, &pool, ai(-65504), .f16)).eql(hv(-65504)));
    try expectFails(&ctx, "value 65505 cannot be represented as 'f16'", convert(&ctx, &pool, ai(65505), .f16));
    try testing.expect((try convert(&ctx, &pool, .{ .abstract_float = 0.1 }, .f16)).eql(hv(0.1)));
    try expectFails(&ctx, "value 65504.5 cannot be represented as 'f16'", convert(&ctx, &pool, .{ .abstract_float = 65504.5 }, .f16));
    try testing.expect((try convert(&ctx, &pool, vec(&.{ ai(1), ai(2) }), try pool.vec(2, .f16))).eql(vec(&.{ hv(1), hv(2) })));
    // Explicit conversions: to f16 an out-of-range value is an error, from f16 integers saturate as from f32.
    try testing.expect((try cast(&ctx, .{ .f32 = 0.1 }, .f16)).eql(hv(0.1)));
    try testing.expect((try cast(&ctx, .{ .i32 = -3 }, .f16)).eql(hv(-3)));
    try testing.expect((try cast(&ctx, .{ .u32 = 4097 }, .f16)).eql(hv(4096)));
    try testing.expect((try cast(&ctx, .{ .bool = true }, .f16)).eql(hv(1)));
    try testing.expect((try cast(&ctx, ai(7), .f16)).eql(hv(7)));
    try testing.expect((try cast(&ctx, .{ .abstract_float = 1.5 }, .f16)).eql(hv(1.5)));
    try testing.expect((try cast(&ctx, hv(2), .f16)).eql(hv(2)));
    try expectFails(&ctx, "value 10000000000.0 cannot be represented as 'f16'", cast(&ctx, .{ .f32 = 1e10 }, .f16));
    try expectFails(&ctx, "value 100000 cannot be represented as 'f16'", cast(&ctx, .{ .i32 = 100000 }, .f16));
    try expectFails(&ctx, "value 70000 cannot be represented as 'f16'", cast(&ctx, .{ .u32 = 70000 }, .f16));
    try expectFails(&ctx, "value 70000 cannot be represented as 'f16'", cast(&ctx, ai(70000), .f16));
    try testing.expect((try cast(&ctx, hv(-2.5), .i32)).eql(.{ .i32 = -2 }));
    try testing.expect((try cast(&ctx, hv(-2.5), .u32)).eql(.{ .u32 = 0 }));
    try testing.expect((try cast(&ctx, hv(0.1), .f32)).eql(.{ .f32 = @as(f16, 0.1) }));
    try testing.expect((try cast(&ctx, hv(-0.0), .bool)).eql(.{ .bool = false }));
    try testing.expect((try cast(&ctx, hv(0.5), .bool)).eql(.{ .bool = true }));
}

test "f16: arithmetic rounds once and overflow is an error" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    const tenth: f16 = 0.1;
    const fifth: f16 = 0.2;
    try testing.expect((try bin(&ctx, .add, hv(tenth), hv(fifth))).eql(hv(@floatCast(@as(f64, tenth) + fifth))));
    try testing.expect((try bin(&ctx, .div, hv(1), hv(3))).eql(hv(@floatCast(1.0 / 3.0))));
    try testing.expect((try bin(&ctx, .rem, hv(5.5), hv(2))).eql(hv(1.5)));
    try testing.expect((try bin(&ctx, .lt, hv(1), hv(2))).eql(.{ .bool = true }));
    try testing.expect((try unary(&ctx, .neg, hv(1.5))).eql(hv(-1.5)));
    try expectFails(&ctx, "'65504.0 + 65504.0' cannot be represented as 'f16'", bin(&ctx, .add, hv(65504), hv(65504)));
    try expectFails(&ctx, "'300.0 * 300.0' cannot be represented as 'f16'", bin(&ctx, .mul, hv(300), hv(300)));
    try expectFails(&ctx, "'1.0 / 0.0' cannot be represented as 'f16'", bin(&ctx, .div, hv(1), hv(0)));
    var pool = try Pool.init(arena.allocator());
    try testing.expect((try zero(&ctx, &pool, .f16)).eql(hv(0)));
}

test "f16: the float functions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    try expectCall(a, hv(2), .sqrt, &.{hv(4)});
    try expectCall(a, hv(@floatCast(@sqrt(@as(f64, 2.0)))), .sqrt, &.{hv(2)});
    try expectCall(a, hv(2.5), .abs, &.{hv(-2.5)});
    try expectCall(a, hv(2), .max, &.{ hv(-1.5), hv(2) });
    try expectCall(a, hv(0.5), .clamp, &.{ hv(-1), hv(0.5), hv(0.75) });
    try expectCall(a, hv(0.5), .smoothstep, &.{ hv(0), hv(1), hv(0.5) });
    try expectCall(a, hv(2.5), .mix, &.{ hv(1), hv(3), hv(0.75) });
    try expectCall(a, hv(1), .step, &.{ hv(0.5), hv(0.5) });
    try expectCall(a, hv(5), .length, &.{vec(&.{ hv(3), hv(4) })});
    try expectCall(a, hv(11), .dot, &.{ vec(&.{ hv(3), hv(4) }), vec(&.{ hv(1), hv(2) }) });
    try expectCall(a, vec(&.{ hv(0.6), hv(0.8) }), .normalize, &.{vec(&.{ hv(3), hv(4) })});
    try expectCall(a, vec(&.{ hv(1), hv(-1) }), .reflect, &.{ vec(&.{ hv(1), hv(1) }), vec(&.{ hv(0), hv(1) }) });
    try expectCallFails(a, "e^12.0 cannot be represented as 'f16'", .exp, &.{hv(12)});
    try expectCallFails(a, "value inf cannot be represented as 'f16'", .cosh, &.{hv(12)});
    try expectCallFails(a, "'10.0 ^ 5.0' cannot be represented as 'f16'", .pow, &.{ hv(10), hv(5) });
    try expectCallFails(a, "'300.0 * 300.0' cannot be represented as 'f16'", .length, &.{vec(&.{ hv(300), hv(4) })});
}

fn lv(x: i64) Value {
    return .{ .i64 = x };
}

fn uv(x: u64) Value {
    return .{ .u64 = x };
}

test "64-bit integer literals and their ranges" {
    try testing.expect(parseInt("5li").ok.eql(lv(5)));
    try testing.expect(parseInt("9223372036854775807li").ok.eql(lv(std.math.maxInt(i64))));
    try testing.expect(parseInt("0x7fffffffffffffffli").ok.eql(lv(std.math.maxInt(i64))));
    try testing.expectEqualStrings("i64", parseInt("9223372036854775808li").overflow);
    try testing.expectEqualStrings("i64", parseInt("0xffffffffffffffffffli").overflow);
    try testing.expect(parseInt("18446744073709551615lu").ok.eql(uv(std.math.maxInt(u64))));
    try testing.expect(parseInt("0xfffffffffffffffflu").ok.eql(uv(std.math.maxInt(u64))));
    try testing.expectEqualStrings("u64", parseInt("18446744073709551616lu").overflow);
}

test "64-bit integers: conversions from abstract values and between types" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    var pool = try Pool.init(arena.allocator());
    try testing.expect((try convert(&ctx, &pool, ai(-5), .i64)).eql(lv(-5)));
    try testing.expect((try convert(&ctx, &pool, ai(std.math.maxInt(i64)), .u64)).eql(uv(std.math.maxInt(i64))));
    try expectFails(&ctx, "value -1 cannot be represented as 'u64'", convert(&ctx, &pool, ai(-1), .u64));
    try testing.expect((try convert(&ctx, &pool, vec(&.{ ai(1), ai(2) }), try pool.vec(2, .i64))).eql(vec(&.{ lv(1), lv(2) })));
    // Explicit conversions keep the bits (a signed to an unsigned) or the value (a widening sign- or zero-extends).
    try testing.expect((try cast(&ctx, .{ .i32 = -1 }, .i64)).eql(lv(-1)));
    try testing.expect((try cast(&ctx, .{ .i32 = -1 }, .u64)).eql(uv(std.math.maxInt(u64))));
    try testing.expect((try cast(&ctx, .{ .u32 = 4294967295 }, .i64)).eql(lv(4294967295)));
    try testing.expect((try cast(&ctx, .{ .u32 = 4294967295 }, .u64)).eql(uv(4294967295)));
    try testing.expect((try cast(&ctx, lv(-1), .u64)).eql(uv(std.math.maxInt(u64))));
    try testing.expect((try cast(&ctx, uv(std.math.maxInt(u64)), .i64)).eql(lv(-1)));
    try testing.expect((try cast(&ctx, lv(0x1_0000_0001), .i32)).eql(.{ .i32 = 1 }));
    try testing.expect((try cast(&ctx, uv(0x1_ffff_ffff), .u32)).eql(.{ .u32 = 0xffff_ffff }));
    try testing.expect((try cast(&ctx, uv(0x1_ffff_ffff), .i32)).eql(.{ .i32 = -1 }));
    try testing.expect((try cast(&ctx, lv(-3), .f32)).eql(.{ .f32 = -3 }));
    try testing.expect((try cast(&ctx, uv(1 << 40), .f32)).eql(.{ .f32 = 1099511627776 }));
    try testing.expect((try cast(&ctx, .{ .f32 = -1.5 }, .i64)).eql(lv(-1)));
    try testing.expect((try cast(&ctx, .{ .f32 = -1.5 }, .u64)).eql(uv(0)));
    try testing.expect((try cast(&ctx, .{ .f32 = 1e30 }, .u64)).eql(uv(std.math.maxInt(u64))));
    try testing.expect((try cast(&ctx, .{ .f32 = 1e30 }, .i64)).eql(lv(std.math.maxInt(i64))));
    try testing.expect((try cast(&ctx, lv(0), .bool)).eql(.{ .bool = false }));
    try testing.expect((try cast(&ctx, uv(9), .bool)).eql(.{ .bool = true }));
    try testing.expect((try cast(&ctx, .{ .bool = true }, .u64)).eql(uv(1)));
    try testing.expect((try cast(&ctx, ai(7), .i64)).eql(lv(7)));
    try expectFails(&ctx, "value -1 cannot be represented as 'u64'", cast(&ctx, ai(-1), .u64));
    try testing.expect((try zero(&ctx, &pool, .u64)).eql(uv(0)));
    try testing.expect((try zero(&ctx, &pool, .i64)).eql(lv(0)));
}

test "64-bit integers: operators" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var ctx = testCtx(&arena);
    try testing.expect((try bin(&ctx, .add, lv(std.math.maxInt(i64)), lv(1))).eql(lv(std.math.minInt(i64))));
    try testing.expect((try bin(&ctx, .mul, uv(1 << 63), uv(2))).eql(uv(0)));
    try testing.expect((try bin(&ctx, .sub, uv(0), uv(1))).eql(uv(std.math.maxInt(u64))));
    try testing.expect((try bin(&ctx, .div, lv(-7), lv(2))).eql(lv(-3)));
    try testing.expect((try bin(&ctx, .rem, lv(-7), lv(2))).eql(lv(-1)));
    try testing.expect((try bin(&ctx, .div, uv(std.math.maxInt(u64)), uv(3))).eql(uv(6148914691236517205)));
    try testing.expect((try bin(&ctx, .bit_xor, uv(0xf0f0), uv(0xff00))).eql(uv(0x0ff0)));
    try testing.expect((try bin(&ctx, .bit_and, lv(-1), lv(0xff))).eql(lv(0xff)));
    try testing.expect((try bin(&ctx, .bit_or, lv(1), lv(2))).eql(lv(3)));
    try testing.expect((try bin(&ctx, .lt, lv(-1), lv(0))).eql(.{ .bool = true }));
    try testing.expect((try bin(&ctx, .lt, uv(std.math.maxInt(u64)), uv(0))).eql(.{ .bool = false }));
    try testing.expect((try bin(&ctx, .ge, uv(5), uv(5))).eql(.{ .bool = true }));
    try testing.expect((try bin(&ctx, .shl, uv(1), .{ .u32 = 63 })).eql(uv(1 << 63)));
    try testing.expect((try bin(&ctx, .shr, lv(-16), .{ .u32 = 2 })).eql(lv(-4)));
    try testing.expect((try bin(&ctx, .shr, uv(1 << 63), .{ .u32 = 63 })).eql(uv(1)));
    try expectFails(&ctx, "shift left value must be less than the bit width of the lhs, which is 64", bin(&ctx, .shl, uv(1), .{ .u32 = 64 }));
    try expectFails(&ctx, "shift right value must be less than the bit width of the lhs, which is 64", bin(&ctx, .shr, lv(1), .{ .u32 = 70 }));
    try expectFails(&ctx, "shift left operation results in sign change", bin(&ctx, .shl, lv(1), .{ .u32 = 63 }));
    try expectFails(&ctx, "'18446744073709551615 << 1' cannot be represented as 'u64'", bin(&ctx, .shl, uv(std.math.maxInt(u64)), .{ .u32 = 1 }));
    try expectFails(&ctx, "'-9223372036854775808 / -1' cannot be represented as 'i64'", bin(&ctx, .div, lv(std.math.minInt(i64)), lv(-1)));
    try testing.expect((try unary(&ctx, .neg, lv(5))).eql(lv(-5)));
    try testing.expect((try unary(&ctx, .neg, lv(std.math.minInt(i64)))).eql(lv(std.math.minInt(i64))));
    try testing.expect((try unary(&ctx, .complement, lv(0))).eql(lv(-1)));
    try testing.expect((try unary(&ctx, .complement, uv(0))).eql(uv(std.math.maxInt(u64))));
    try testing.expect(hasIntegerZero(lv(0)) and hasIntegerZero(uv(0)) and !hasIntegerZero(uv(1)));
}

test "64-bit integers: the integer functions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = &arena;
    try expectCall(a, lv(5), .abs, &.{lv(-5)});
    try expectCall(a, lv(std.math.minInt(i64)), .abs, &.{lv(std.math.minInt(i64))});
    try expectCall(a, uv(5), .abs, &.{uv(5)});
    try expectCall(a, lv(-9), .min, &.{ lv(-9), lv(3) });
    try expectCall(a, uv(std.math.maxInt(u64)), .max, &.{ uv(3), uv(std.math.maxInt(u64)) });
    try expectCall(a, lv(4), .clamp, &.{ lv(9), lv(1), lv(4) });
    try expectCall(a, uv(7), .dot, &.{ vec(&.{ uv(1), uv(2) }), vec(&.{ uv(3), uv(2) }) });
    try expectCall(a, uv(2), .select, &.{ uv(1), uv(2), .{ .bool = true } });
}
