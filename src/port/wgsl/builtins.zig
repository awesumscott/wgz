//! Overload resolution of the operators and the type constructors. (The built-in functions follow in a later slice and
//! join them here.) Resolution works on types only and says which type each operand converts to and what the result is;
//! the check applies the conversions and `consteval` evaluates.
//!
//! Operand and argument types are the loaded types (the load rule has been applied). Abstract types convert to the
//! type the other operand needs: the operands of a binary operator unify on a common scalar type (`abstract-int` with
//! `abstract-float` is `abstract-float`, with a concrete type that type, `abstract-float` with `f32` is `f32`).
const std = @import("std");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const Pool = types.Pool;

/// A prefix operator other than `&` and `*`.
pub const UnaryOp = enum {
    /// `-`
    neg,
    /// `!`
    not,
    /// `~`
    complement,

    /// The operator's text.
    pub fn symbol(op: UnaryOp) []const u8 {
        return switch (op) {
            .neg => "-",
            .not => "!",
            .complement => "~",
        };
    }
};

/// A binary operator.
pub const BinaryOp = enum {
    add,
    sub,
    mul,
    div,
    rem,
    bit_and,
    bit_or,
    bit_xor,
    shl,
    shr,
    eq,
    ne,
    lt,
    le,
    gt,
    ge,
    log_and,
    log_or,

    /// The operator's text.
    pub fn symbol(op: BinaryOp) []const u8 {
        return switch (op) {
            .add => "+",
            .sub => "-",
            .mul => "*",
            .div => "/",
            .rem => "%",
            .bit_and => "&",
            .bit_or => "|",
            .bit_xor => "^",
            .shl => "<<",
            .shr => ">>",
            .eq => "==",
            .ne => "!=",
            .lt => "<",
            .le => "<=",
            .gt => ">",
            .ge => ">=",
            .log_and => "&&",
            .log_or => "||",
        };
    }
};

/// How a binary operator combines its operands.
pub const Shape = enum {
    /// Same structure on both sides: scalars, vectors of one size, or (`+` and `-`) matrices of one size. Componentwise.
    elementwise,
    /// A vector and a scalar: the scalar applies to every component.
    vec_scalar,
    scalar_vec,
    /// A matrix and a scalar (`*`): the scalar applies to every component.
    mat_scalar,
    scalar_mat,
    /// `matCxR * vecC`, a vector of `R`.
    mat_vec,
    /// `vecR * matCxR`, a vector of `C`.
    vec_mat,
    /// `matKxR * matCxK`, a `matCxR`.
    mat_mat,
};

/// What `resolveBinary` decided: the types the operands convert to, how they combine, and the result type.
pub const BinaryResolution = struct { shape: Shape, lhs: TypeId, rhs: TypeId, result: TypeId };

/// What `resolveUnary` decided. The operand keeps its type.
pub const UnaryResolution = struct { result: TypeId };

/// The scalar type both `a` and `b` convert to, preferring the one that is not abstract; null when there is none.
pub fn commonScalar(pool: *const Pool, a: TypeId, b: TypeId) ?TypeId {
    if (pool.conversionRank(a, b) != null) return b;
    if (pool.conversionRank(b, a) != null) return a;
    return null;
}

fn isNumeric(pool: *const Pool, s: TypeId) bool {
    return pool.isInteger(s) or pool.isFloat(s);
}

fn signedOrFloat(pool: *const Pool, s: TypeId) bool {
    return s == .abstract_int or s == .i32 or pool.isFloat(s);
}

/// What the operand type `t` is made of: a scalar, a vector or a matrix of one scalar type.
const Form = union(enum) {
    scalar: TypeId,
    vec: struct { n: u8, elem: TypeId },
    mat: struct { cols: u8, rows: u8, elem: TypeId },
};

fn form(pool: *const Pool, t: TypeId) ?Form {
    return switch (pool.get(t)) {
        .abstract_int, .abstract_float, .bool, .i32, .u32, .f32 => .{ .scalar = t },
        .vec => |v| .{ .vec = .{ .n = v.n, .elem = v.elem } },
        .mat => |m| .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = m.elem } },
        else => null,
    };
}

fn withElem(pool: *Pool, f: Form, elem: TypeId) Allocator.Error!TypeId {
    return switch (f) {
        .scalar => elem,
        .vec => |v| pool.vec(v.n, elem),
        .mat => |m| pool.mat(m.cols, m.rows, elem),
    };
}

fn elemOf(f: Form) TypeId {
    return switch (f) {
        .scalar => |s| s,
        .vec => |v| v.elem,
        .mat => |m| m.elem,
    };
}

/// Whether the operator accepts the scalar type `s` as the component type of its operands.
fn operandOk(pool: *const Pool, op: BinaryOp, s: TypeId) bool {
    return switch (op) {
        .add, .sub, .mul, .div, .rem, .lt, .le, .gt, .ge => isNumeric(pool, s),
        .eq, .ne => true,
        .log_and, .log_or => s == .bool,
        .bit_and, .bit_or => s == .bool or pool.isInteger(s),
        .bit_xor, .shl, .shr => pool.isInteger(s),
    };
}

/// Resolves `l op r`: the operand types after conversion, how they combine and the result type; null when no overload matches.
pub fn resolveBinary(pool: *Pool, op: BinaryOp, l: TypeId, r: TypeId) Allocator.Error!?BinaryResolution {
    const lf = form(pool, l) orelse return null;
    const rf = form(pool, r) orelse return null;
    if (op == .shl or op == .shr) return resolveShift(pool, l, lf, rf);
    const common = commonScalar(pool, elemOf(lf), elemOf(rf)) orelse return null;
    if (!operandOk(pool, op, common)) return null;
    const lt = try withElem(pool, lf, common);
    const rt = try withElem(pool, rf, common);
    switch (op) {
        .eq, .ne, .lt, .le, .gt, .ge, .log_and, .log_or, .bit_and, .bit_or, .bit_xor => {
            // Scalars with scalars and vectors of one size with each other; matrices have none of these.
            const compares = op != .log_and and op != .log_or and op != .bit_and and op != .bit_or and op != .bit_xor;
            const result: TypeId = switch (lf) {
                .scalar => if (rf == .scalar) (if (compares) .bool else lt) else return null,
                .vec => |a| if (rf == .vec and rf.vec.n == a.n and op != .log_and and op != .log_or)
                    (if (compares) try pool.vec(a.n, .bool) else lt)
                else
                    return null,
                .mat => return null,
            };
            return .{ .shape = .elementwise, .lhs = lt, .rhs = rt, .result = result };
        },
        else => {},
    }
    // Arithmetic.
    switch (lf) {
        .scalar => switch (rf) {
            .scalar => return .{ .shape = .elementwise, .lhs = lt, .rhs = rt, .result = lt },
            .vec => return .{ .shape = .scalar_vec, .lhs = common, .rhs = rt, .result = rt },
            .mat => return if (op == .mul) .{ .shape = .scalar_mat, .lhs = common, .rhs = rt, .result = rt } else null,
        },
        .vec => |a| switch (rf) {
            .scalar => return .{ .shape = .vec_scalar, .lhs = lt, .rhs = common, .result = lt },
            .vec => |b| return if (a.n == b.n) .{ .shape = .elementwise, .lhs = lt, .rhs = rt, .result = lt } else null,
            .mat => |b| return if (op == .mul and a.n == b.rows) .{ .shape = .vec_mat, .lhs = lt, .rhs = rt, .result = try pool.vec(b.cols, common) } else null,
        },
        .mat => |a| switch (rf) {
            .scalar => return if (op == .mul) .{ .shape = .mat_scalar, .lhs = lt, .rhs = common, .result = lt } else null,
            .vec => |b| return if (op == .mul and a.cols == b.n) .{ .shape = .mat_vec, .lhs = lt, .rhs = rt, .result = try pool.vec(a.rows, common) } else null,
            .mat => |b| {
                if (op == .add or op == .sub) {
                    return if (a.cols == b.cols and a.rows == b.rows) .{ .shape = .elementwise, .lhs = lt, .rhs = rt, .result = lt } else null;
                }
                if (op != .mul or a.cols != b.rows) return null;
                return .{ .shape = .mat_mat, .lhs = lt, .rhs = rt, .result = try pool.mat(b.cols, a.rows, common) };
            },
        },
    }
}

fn resolveShift(pool: *Pool, l: TypeId, lf: Form, rf: Form) Allocator.Error!?BinaryResolution {
    if (!pool.isInteger(elemOf(lf))) return null;
    switch (lf) {
        .vec => |a| if (rf != .vec or rf.vec.n != a.n) return null,
        else => if (rf != .scalar) return null, // a scalar; a matrix has no integer elements
    }
    const re = elemOf(rf);
    if (re != .u32 and re != .abstract_int) return null;
    return .{ .shape = .elementwise, .lhs = l, .rhs = try withElem(pool, rf, .u32), .result = l };
}

/// Resolves the prefix operator `op` applied to an operand of type `t`; null when no overload matches.
pub fn resolveUnary(pool: *const Pool, op: UnaryOp, t: TypeId) ?UnaryResolution {
    const s = pool.scalarOf(t) orelse return null;
    const ok = switch (op) {
        .neg => signedOrFloat(pool, s),
        .not => s == .bool,
        .complement => pool.isInteger(s),
    };
    return if (ok) .{ .result = t } else null;
}

/// What a constructor expression names.
pub const Target = union(enum) {
    /// `bool(..)`, `i32(..)`, `u32(..)`, `f32(..)`.
    scalar: TypeId,
    /// `vec3<f32>(..)`, `vec3f(..)` (`elem` given) or `vec3(..)` (`elem` null: inferred).
    vec: struct { n: u8, elem: ?TypeId },
    mat: struct { cols: u8, rows: u8, elem: ?TypeId },
    /// `array<T, N>(..)`, `array<T>(..)` (`runtime`) or `array(..)` (both null).
    array: struct { elem: ?TypeId, count: ?u32, runtime: bool },
    @"struct": TypeId,
};

/// How a constructor's value is built from its arguments.
pub const Kind = enum {
    /// No arguments: the zero value.
    zero,
    /// One scalar for every component of a vector.
    splat,
    /// One argument of the result's own shape, converted componentwise (explicit conversion).
    convert,
    /// A vector or matrix from scalars and vectors, flattened to components, each converted to the element type.
    compose,
    /// An array from its elements, each converted to the element type.
    elements,
    /// A struct from its members, each converted to the member's type.
    members,
};

/// A matching constructor: the type it makes, what the scalar components or elements convert to, and how it builds.
pub const Ok = struct { result: TypeId, element: TypeId, kind: Kind };

/// Why no constructor matched. The argument indices are those of the failing argument.
pub const Failure = union(enum) {
    no_match,
    array_too_few: u32,
    array_too_many: u32,
    array_element: u32,
    array_infer,
    array_runtime,
    struct_too_few: u32,
    struct_too_many: u32,
    /// The argument cannot convert to the member and is abstract.
    struct_convert: u32,
    /// The argument cannot convert to the member and is concrete.
    struct_mismatch: u32,
};

/// The outcome of `resolveConstructor`.
pub const Constructed = union(enum) { ok: Ok, fail: Failure };

/// Resolves a constructor call: `args` are the loaded argument types.
pub fn resolveConstructor(pool: *Pool, target: Target, args: []const TypeId) Allocator.Error!Constructed {
    return switch (target) {
        .scalar => |s| resolveScalar(pool, s, args),
        .vec => |v| try resolveVec(pool, v.n, v.elem, args),
        .mat => |m| try resolveMat(pool, m.cols, m.rows, m.elem, args),
        .array => |a| try resolveArray(pool, a.elem, a.count, a.runtime, args),
        .@"struct" => |s| resolveStruct(pool, s, args),
    };
}

const no_match: Constructed = .{ .fail = .no_match };

fn resolveScalar(pool: *const Pool, s: TypeId, args: []const TypeId) Constructed {
    if (args.len == 0) return .{ .ok = .{ .result = s, .element = s, .kind = .zero } };
    if (args.len == 1 and pool.isScalar(args[0])) return .{ .ok = .{ .result = s, .element = s, .kind = .convert } };
    return no_match;
}

/// The scalar components of the arguments of a vector or matrix constructor; null when an argument is not a scalar or vector.
fn components(pool: *const Pool, args: []const TypeId, out: *std.ArrayList(TypeId), gpa: Allocator) Allocator.Error!bool {
    for (args) |a| switch (pool.get(a)) {
        .abstract_int, .abstract_float, .bool, .i32, .u32, .f32 => try out.append(gpa, a),
        .vec => |v| for (0..v.n) |_| try out.append(gpa, v.elem),
        else => return false,
    };
    return true;
}

/// The common scalar type of all of `comps`; null when there is none.
fn commonOf(pool: *const Pool, comps: []const TypeId) ?TypeId {
    var common = comps[0];
    for (comps[1..]) |c| common = commonScalar(pool, common, c) orelse return null;
    return common;
}

fn resolveVec(pool: *Pool, n: u8, elem: ?TypeId, args: []const TypeId) Allocator.Error!Constructed {
    if (args.len == 0) {
        const e = elem orelse .abstract_int;
        return .{ .ok = .{ .result = try pool.vec(n, e), .element = e, .kind = .zero } };
    }
    if (args.len == 1) switch (pool.get(args[0])) {
        .vec => |v| if (v.n == n) {
            const e = elem orelse v.elem;
            return .{ .ok = .{ .result = try pool.vec(n, e), .element = e, .kind = .convert } };
        },
        else => {},
    };
    var buf: [1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    var comps: std.ArrayList(TypeId) = .empty;
    if (!try components(pool, args, &comps, fba.allocator())) return no_match;
    const splat = args.len == 1 and comps.items.len == 1;
    if (!splat and comps.items.len != n) return no_match;
    const e = elem orelse (commonOf(pool, comps.items) orelse return no_match);
    for (comps.items) |c| if (pool.conversionRank(c, e) == null) return no_match;
    return .{ .ok = .{ .result = try pool.vec(n, e), .element = e, .kind = if (splat) .splat else .compose } };
}

fn resolveMat(pool: *Pool, cols: u8, rows: u8, elem: ?TypeId, args: []const TypeId) Allocator.Error!Constructed {
    if (args.len == 0) {
        const e = elem orelse return no_match; // unlike `vec3()`, `mat2x2()` has nothing to infer the element type from
        return .{ .ok = .{ .result = try pool.mat(cols, rows, e), .element = e, .kind = .zero } };
    }
    if (args.len == 1) switch (pool.get(args[0])) {
        .mat => |m| if (m.cols == cols and m.rows == rows) {
            const e = elem orelse m.elem;
            return .{ .ok = .{ .result = try pool.mat(cols, rows, e), .element = e, .kind = .convert } };
        },
        else => {},
    };
    var buf: [1024]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&buf);
    var comps: std.ArrayList(TypeId) = .empty;
    if (!try components(pool, args, &comps, fba.allocator())) return no_match;
    if (comps.items.len != @as(usize, cols) * rows) return no_match;
    // Scalars fill column by column; vectors must be whole columns.
    if (args.len != comps.items.len) {
        if (args.len != cols) return no_match;
        for (args) |a| if (pool.get(a) != .vec or pool.get(a).vec.n != rows) return no_match;
    }
    var e = elem orelse (commonOf(pool, comps.items) orelse return no_match);
    if (elem == null) {
        if (e == .abstract_int) e = .abstract_float;
        if (!pool.isFloat(e)) return no_match;
    }
    for (comps.items) |c| if (pool.conversionRank(c, e) == null) return no_match;
    return .{ .ok = .{ .result = try pool.mat(cols, rows, e), .element = e, .kind = .compose } };
}

fn resolveArray(pool: *Pool, elem: ?TypeId, count: ?u32, runtime: bool, args: []const TypeId) Allocator.Error!Constructed {
    if (runtime) return .{ .fail = .array_runtime };
    const e = elem orelse blk: {
        if (args.len == 0) return .{ .fail = .array_infer };
        var common = args[0];
        for (args[1..]) |a| {
            if (pool.conversionRank(common, a) != null) {
                common = a;
            } else if (pool.conversionRank(a, common) == null) return .{ .fail = .array_infer };
        }
        break :blk common;
    };
    const n: u32 = count orelse @intCast(args.len);
    if (args.len == 0) return .{ .ok = .{ .result = try pool.array(e, n), .element = e, .kind = .zero } };
    if (args.len < n) return .{ .fail = .{ .array_too_few = @intCast(args.len) } };
    if (args.len > n) return .{ .fail = .{ .array_too_many = @intCast(args.len) } };
    for (args, 0..) |a, i| if (pool.conversionRank(a, e) == null) return .{ .fail = .{ .array_element = @intCast(i) } };
    return .{ .ok = .{ .result = try pool.array(e, n), .element = e, .kind = .elements } };
}

fn resolveStruct(pool: *const Pool, s: TypeId, args: []const TypeId) Constructed {
    const members = pool.structInfo(s).members;
    if (args.len == 0) return .{ .ok = .{ .result = s, .element = s, .kind = .zero } };
    if (args.len < members.len) return .{ .fail = .{ .struct_too_few = @intCast(args.len) } };
    if (args.len > members.len) return .{ .fail = .{ .struct_too_many = @intCast(args.len) } };
    for (args, members, 0..) |a, m, i| {
        if (pool.conversionRank(a, m.type) != null) continue;
        return .{ .fail = if (pool.isAbstract(a)) .{ .struct_convert = @intCast(i) } else .{ .struct_mismatch = @intCast(i) } };
    }
    return .{ .ok = .{ .result = s, .element = s, .kind = .members } };
}

const testing = std.testing;

fn testBinary(pool: *Pool, op: BinaryOp, l: TypeId, r: TypeId) !?BinaryResolution {
    return resolveBinary(pool, op, l, r);
}

test "arithmetic unifies abstract operands with the other side" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v3 = try p.vec(3, .f32);
    var r = (try testBinary(&p, .add, .abstract_int, .u32)).?;
    try testing.expectEqual(TypeId.u32, r.result);
    try testing.expectEqual(TypeId.u32, r.lhs);
    r = (try testBinary(&p, .add, .abstract_int, .abstract_float)).?;
    try testing.expectEqual(TypeId.abstract_float, r.result);
    r = (try testBinary(&p, .mul, v3, .abstract_int)).?;
    try testing.expectEqual(Shape.vec_scalar, r.shape);
    try testing.expectEqual(v3, r.result);
    try testing.expectEqual(TypeId.f32, r.rhs);
    r = (try testBinary(&p, .sub, .abstract_float, v3)).?;
    try testing.expectEqual(Shape.scalar_vec, r.shape);
    try testing.expectEqual(TypeId.f32, r.lhs);
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, .u32, .f32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, .abstract_float, .u32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, .bool, .bool));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, v3, try p.vec(2, .f32)));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, .sampler, .f32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .div, try p.mat(2, 2, .f32), .f32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .rem, .f32, try p.mat(2, 2, .f32)));
}

test "matrix products" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const m23 = try p.mat(2, 3, .f32); // two columns of vec3
    const m32 = try p.mat(3, 2, .f32);
    const v2 = try p.vec(2, .f32);
    const v3 = try p.vec(3, .f32);
    var r = (try testBinary(&p, .mul, m23, v2)).?;
    try testing.expectEqual(Shape.mat_vec, r.shape);
    try testing.expectEqual(v3, r.result);
    r = (try testBinary(&p, .mul, v3, m23)).?;
    try testing.expectEqual(Shape.vec_mat, r.shape);
    try testing.expectEqual(v2, r.result);
    r = (try testBinary(&p, .mul, m23, m32)).?;
    try testing.expectEqual(Shape.mat_mat, r.shape);
    try testing.expectEqual(try p.mat(3, 3, .f32), r.result);
    r = (try testBinary(&p, .mul, m32, m23)).?;
    try testing.expectEqual(try p.mat(2, 2, .f32), r.result);
    r = (try testBinary(&p, .mul, m23, .abstract_float)).?;
    try testing.expectEqual(Shape.mat_scalar, r.shape);
    r = (try testBinary(&p, .add, m23, m23)).?;
    try testing.expectEqual(Shape.elementwise, r.shape);
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .mul, m23, m23));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .mul, m23, v3));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .mul, v2, m23));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, m23, m32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, m23, .f32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .eq, m23, m23));
}

test "comparison, logical, bitwise and shift operators" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v3 = try p.vec(3, .f32);
    const v3b = try p.vec(3, .bool);
    const v3u = try p.vec(3, .u32);
    try testing.expectEqual(TypeId.bool, (try testBinary(&p, .lt, .abstract_int, .f32)).?.result);
    try testing.expectEqual(v3b, (try testBinary(&p, .eq, v3, v3)).?.result);
    try testing.expectEqual(v3b, (try testBinary(&p, .eq, v3b, v3b)).?.result);
    try testing.expectEqual(TypeId.bool, (try testBinary(&p, .ne, .bool, .bool)).?.result);
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .lt, .bool, .bool));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .eq, v3, v3u));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .eq, v3, .f32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .eq, .f32, v3));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .eq, v3, try p.vec(2, .f32)));
    try testing.expectEqual(TypeId.bool, (try testBinary(&p, .log_and, .bool, .bool)).?.result);
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .log_or, v3b, v3b));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .log_and, .abstract_int, .abstract_int));
    try testing.expectEqual(v3b, (try testBinary(&p, .bit_and, v3b, v3b)).?.result);
    try testing.expectEqual(TypeId.u32, (try testBinary(&p, .bit_or, .abstract_int, .u32)).?.result);
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .bit_xor, .bool, .bool));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .bit_and, .f32, .f32));
    var r = (try testBinary(&p, .shl, .abstract_int, .abstract_int)).?;
    try testing.expectEqual(TypeId.abstract_int, r.result);
    try testing.expectEqual(TypeId.u32, r.rhs);
    r = (try testBinary(&p, .shr, .i32, .u32)).?;
    try testing.expectEqual(TypeId.i32, r.result);
    r = (try testBinary(&p, .shl, v3u, v3u)).?;
    try testing.expectEqual(v3u, r.result);
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .shl, .u32, .i32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .shl, v3u, .u32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .shl, .u32, v3u));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .shl, .f32, .u32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .shl, try p.mat(2, 2, .f32), .u32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .eq, try p.mat(2, 2, .f32), try p.mat(2, 2, .f32)));
}

test "prefix operators" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v3i = try p.vec(3, .i32);
    try testing.expectEqual(v3i, resolveUnary(&p, .neg, v3i).?.result);
    try testing.expect(resolveUnary(&p, .neg, .abstract_float) != null);
    try testing.expect(resolveUnary(&p, .neg, .u32) == null);
    try testing.expect(resolveUnary(&p, .neg, try p.mat(2, 2, .f32)) == null);
    try testing.expect(resolveUnary(&p, .not, try p.vec(2, .bool)) != null);
    try testing.expect(resolveUnary(&p, .not, .abstract_int) == null);
    try testing.expect(resolveUnary(&p, .complement, .u32) != null);
    try testing.expect(resolveUnary(&p, .complement, .abstract_int) != null);
    try testing.expect(resolveUnary(&p, .complement, .f32) == null);
    try testing.expectEqualStrings("~", UnaryOp.complement.symbol());
    try testing.expectEqualStrings("!", UnaryOp.not.symbol());
    try testing.expectEqualStrings("-", UnaryOp.neg.symbol());
}

fn ctorOk(c: Constructed) !Ok {
    return switch (c) {
        .ok => |o| o,
        .fail => error.TestUnexpectedResult,
    };
}

test "vector constructors" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v3f = try p.vec(3, .f32);
    var o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = null } }, &.{}));
    try testing.expectEqual(try p.vec(3, .abstract_int), o.result);
    try testing.expectEqual(Kind.zero, o.kind);
    o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = .f32 } }, &.{.abstract_int}));
    try testing.expectEqual(Kind.splat, o.kind);
    o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = null } }, &.{ .abstract_int, .abstract_float, .abstract_int }));
    try testing.expectEqual(try p.vec(3, .abstract_float), o.result);
    o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = .f32 } }, &.{ try p.vec(2, .abstract_int), .f32 }));
    try testing.expectEqual(Kind.compose, o.kind);
    o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = .f32 } }, &.{try p.vec(3, .u32)}));
    try testing.expectEqual(Kind.convert, o.kind);
    o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = null } }, &.{v3f}));
    try testing.expectEqual(v3f, o.result);
    const bad = [_][]const TypeId{ &.{.u32}, &.{ .f32, .f32 }, &.{try p.vec(4, .f32)}, &.{try p.mat(2, 2, .f32)}, &.{ v3f, .f32 } };
    for (bad) |args| {
        try testing.expectEqual(Failure.no_match, (try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = .f32 } }, args)).fail);
    }
    try testing.expectEqual(Failure.no_match, (try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = null } }, &.{ .abstract_int, .abstract_float, .u32 })).fail);
}

test "matrix constructors" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v2 = try p.vec(2, .f32);
    var o = try ctorOk(try resolveConstructor(&p, .{ .mat = .{ .cols = 2, .rows = 2, .elem = null } }, &.{ .abstract_int, .abstract_int, .abstract_int, .abstract_int }));
    try testing.expectEqual(try p.mat(2, 2, .abstract_float), o.result);
    o = try ctorOk(try resolveConstructor(&p, .{ .mat = .{ .cols = 2, .rows = 2, .elem = .f32 } }, &.{ v2, v2 }));
    try testing.expectEqual(Kind.compose, o.kind);
    try testing.expectEqual(Failure.no_match, (try resolveConstructor(&p, .{ .mat = .{ .cols = 2, .rows = 2, .elem = null } }, &.{})).fail);
    o = try ctorOk(try resolveConstructor(&p, .{ .mat = .{ .cols = 2, .rows = 2, .elem = .f32 } }, &.{try p.mat(2, 2, .abstract_float)}));
    try testing.expectEqual(Kind.convert, o.kind);
    const bad = [_]struct { ?TypeId, []const TypeId }{
        .{ null, &.{ .u32, .u32, .u32, .u32 } },
        .{ .f32, &.{ .f32, .f32, .f32 } },
        .{ .f32, &.{ try p.vec(3, .f32), try p.vec(3, .f32) } },
        .{ .f32, &.{ v2, .f32, .f32 } },
        .{ .f32, &.{ .f32, .abstract_int, .u32, .f32 } },
        .{ .f32, &.{.sampler} },
        .{ null, &.{ .f32, .abstract_int, .u32, .f32 } },
    };
    for (bad) |b| try testing.expectEqual(Failure.no_match, (try resolveConstructor(&p, .{ .mat = .{ .cols = 2, .rows = 2, .elem = b[0] } }, b[1])).fail);
}

test "array, struct and scalar constructors" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const arr = struct {
        fn run(pool: *Pool, elem: ?TypeId, count: ?u32, runtime: bool, args: []const TypeId) !Constructed {
            return resolveConstructor(pool, .{ .array = .{ .elem = elem, .count = count, .runtime = runtime } }, args);
        }
    }.run;
    var o = try ctorOk(try arr(&p, null, null, false, &.{ .abstract_int, .abstract_float }));
    try testing.expectEqual(try p.array(.abstract_float, 2), o.result);
    o = try ctorOk(try arr(&p, null, null, false, &.{ .abstract_float, .abstract_int }));
    try testing.expectEqual(try p.array(.abstract_float, 2), o.result);
    o = try ctorOk(try arr(&p, .f32, 3, false, &.{}));
    try testing.expectEqual(Kind.zero, o.kind);
    o = try ctorOk(try arr(&p, .f32, 2, false, &.{ .abstract_int, .f32 }));
    try testing.expectEqual(Kind.elements, o.kind);
    try testing.expectEqual(Failure.array_infer, (try arr(&p, null, null, false, &.{})).fail);
    try testing.expectEqual(Failure.array_infer, (try arr(&p, null, null, false, &.{ .u32, .f32 })).fail);
    try testing.expectEqual(Failure.array_runtime, (try arr(&p, .f32, null, true, &.{.f32})).fail);
    try testing.expectEqual(Failure{ .array_too_few = 1 }, (try arr(&p, .f32, 2, false, &.{.f32})).fail);
    try testing.expectEqual(Failure{ .array_too_many = 3 }, (try arr(&p, .f32, 2, false, &.{ .f32, .f32, .f32 })).fail);
    try testing.expectEqual(Failure{ .array_element = 1 }, (try arr(&p, .f32, 2, false, &.{ .f32, .u32 })).fail);

    const s = try p.addStruct(1, "S", &.{ .{ .name = "a", .type = .f32 }, .{ .name = "b", .type = .i32 } });
    o = try ctorOk(try resolveConstructor(&p, .{ .@"struct" = s }, &.{}));
    try testing.expectEqual(Kind.zero, o.kind);
    o = try ctorOk(try resolveConstructor(&p, .{ .@"struct" = s }, &.{ .abstract_int, .abstract_int }));
    try testing.expectEqual(Kind.members, o.kind);
    try testing.expectEqual(Failure{ .struct_too_few = 1 }, (try resolveConstructor(&p, .{ .@"struct" = s }, &.{.f32})).fail);
    try testing.expectEqual(Failure{ .struct_too_many = 3 }, (try resolveConstructor(&p, .{ .@"struct" = s }, &.{ .f32, .i32, .i32 })).fail);
    try testing.expectEqual(Failure{ .struct_convert = 1 }, (try resolveConstructor(&p, .{ .@"struct" = s }, &.{ .f32, .abstract_float })).fail);
    try testing.expectEqual(Failure{ .struct_mismatch = 0 }, (try resolveConstructor(&p, .{ .@"struct" = s }, &.{ .u32, .i32 })).fail);

    try testing.expectEqual(Kind.zero, (try ctorOk(try resolveConstructor(&p, .{ .scalar = .i32 }, &.{}))).kind);
    try testing.expectEqual(Kind.convert, (try ctorOk(try resolveConstructor(&p, .{ .scalar = .f32 }, &.{.bool}))).kind);
    try testing.expectEqual(Failure.no_match, (try resolveConstructor(&p, .{ .scalar = .f32 }, &.{ .f32, .f32 })).fail);
    try testing.expectEqual(Failure.no_match, (try resolveConstructor(&p, .{ .scalar = .f32 }, &.{try p.vec(2, .f32)})).fail);
}
