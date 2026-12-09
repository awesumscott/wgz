//! Overload resolution of the operators, the type constructors and the built-in functions. Resolution works on types only
//! and says which type each operand or argument converts to and what the result is; the check applies the conversions
//! and `consteval` evaluates.
//!
//! Operand and argument types are the loaded types (the load rule has been applied). Abstract types convert to the
//! type the other operand needs: the operands of a binary operator unify on a common scalar type (`abstract-int` with
//! `abstract-float` is `abstract-float`, with a concrete type that type, `abstract-float` with `f32` is `f32`, with `f16`
//! `f16`; `f32` and `f16` have none).
const std = @import("std");
const resolve = @import("resolve.zig");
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
    return s == .abstract_int or s == .i32 or s == .i64 or pool.isFloat(s);
}

/// What the operand type `t` is made of: a scalar, a vector or a matrix of one scalar type.
const Form = union(enum) {
    scalar: TypeId,
    vec: struct { n: u8, elem: TypeId },
    mat: struct { cols: u8, rows: u8, elem: TypeId },
};

fn form(pool: *const Pool, t: TypeId) ?Form {
    return switch (pool.get(t)) {
        .abstract_int, .abstract_float, .bool, .i32, .u32, .f32, .f16, .i64, .u64 => .{ .scalar = t },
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

/// A built-in function of the supported inventory (the names `resolve.zig` does not reject as unsupported).
pub const Fn = enum {
    abs,
    atan2,
    clamp,
    cos,
    cosh,
    cross,
    dot,
    exp,
    floor,
    fract,
    fwidth,
    inverseSqrt,
    length,
    log,
    max,
    min,
    mix,
    normalize,
    pow,
    reflect,
    round,
    select,
    sin,
    smoothstep,
    sqrt,
    step,
    arrayLength,
    textureSample,
    textureSampleLevel,
    textureLoad,
    textureStore,
    textureDimensions,
    storageBarrier,
    textureBarrier,
    workgroupBarrier,
    workgroupUniformLoad,
    atomicLoad,
    atomicStore,
    atomicAdd,
    atomicSub,
    atomicMax,
    atomicMin,
    atomicAnd,
    atomicOr,
    atomicXor,
    atomicExchange,
    atomicCompareExchangeWeak,
    subgroupAdd,
    subgroupAll,
    subgroupAnd,
    subgroupAny,
    subgroupBallot,
    subgroupBroadcast,
    subgroupBroadcastFirst,
    subgroupElect,
    subgroupExclusiveAdd,
    subgroupExclusiveMul,
    subgroupInclusiveAdd,
    subgroupInclusiveMul,
    subgroupMax,
    subgroupMin,
    subgroupMul,
    subgroupOr,
    subgroupShuffle,
    subgroupShuffleDown,
    subgroupShuffleUp,
    subgroupShuffleXor,
    subgroupXor,
    quadBroadcast,
    quadSwapDiagonal,
    quadSwapX,
    quadSwapY,

    /// The function called `name`, if it is one of the supported ones.
    pub fn byName(name: []const u8) ?Fn {
        return std.meta.stringToEnum(Fn, name);
    }

    /// The function's name as written.
    pub fn text(f: Fn) []const u8 {
        return @tagName(f);
    }

    /// Whether the call's value must be used (`@must_use`): every function with a result.
    pub fn mustUse(f: Fn) bool {
        return f != .textureStore and !f.isBarrier() and f != .atomicStore and !f.isAtomicRmw();
    }

    /// Whether the function is an atomic one that gives the old value and may be called as a statement (`atomicAdd` and the like,
    /// `atomicExchange`, `atomicCompareExchangeWeak`).
    pub fn isAtomicRmw(f: Fn) bool {
        return switch (f) {
            .atomicAdd, .atomicSub, .atomicMax, .atomicMin, .atomicAnd, .atomicOr, .atomicXor, .atomicExchange, .atomicCompareExchangeWeak => true,
            else => false,
        };
    }

    /// Whether the function is one of the atomic functions.
    pub fn isAtomic(f: Fn) bool {
        return f == .atomicLoad or f == .atomicStore or f.isAtomicRmw();
    }

    /// Whether the function is one of the barriers `workgroupBarrier`, `storageBarrier` and `textureBarrier`.
    pub fn isBarrier(f: Fn) bool {
        return f == .workgroupBarrier or f == .storageBarrier or f == .textureBarrier;
    }

    /// Whether only a compute shader may call the function (the synchronization functions), which it must do in uniform control
    /// flow.
    pub fn computeOnly(f: Fn) bool {
        return f.isBarrier() or f == .workgroupUniformLoad;
    }

    /// Whether the function is a subgroup or quad function (`enable subgroups;`), which only a compute or fragment shader may call,
    /// in subgroup-uniform control flow.
    pub fn isSubgroup(f: Fn) bool {
        return @backingInt(f) >= @backingInt(Fn.subgroupAdd);
    }

    /// Whether the function takes a lane index, delta or mask as its second argument (the shuffles and the two broadcasts).
    pub fn hasLane(f: Fn) bool {
        return switch (f) {
            .subgroupBroadcast, .subgroupShuffle, .subgroupShuffleDown, .subgroupShuffleUp, .subgroupShuffleXor, .quadBroadcast => true,
            else => false,
        };
    }

    /// Whether a call with constant arguments is itself a constant (the functions marked `@const`).
    pub fn isConst(f: Fn) bool {
        return switch (f) {
            .subgroupAdd, .subgroupAll, .subgroupAnd, .subgroupAny, .subgroupBallot, .subgroupBroadcast, .subgroupBroadcastFirst, .subgroupElect => false,
            .subgroupExclusiveAdd, .subgroupExclusiveMul, .subgroupInclusiveAdd, .subgroupInclusiveMul, .subgroupMax, .subgroupMin, .subgroupMul => false,
            .subgroupOr, .subgroupShuffle, .subgroupShuffleDown, .subgroupShuffleUp, .subgroupShuffleXor, .subgroupXor => false,
            .quadBroadcast, .quadSwapDiagonal, .quadSwapX, .quadSwapY => false,
            .fwidth, .arrayLength, .textureSample, .textureSampleLevel, .textureLoad, .textureStore, .textureDimensions => false,
            .storageBarrier, .textureBarrier, .workgroupBarrier, .workgroupUniformLoad => false,
            .atomicLoad, .atomicStore, .atomicAdd, .atomicSub, .atomicMax, .atomicMin, .atomicAnd, .atomicOr, .atomicXor, .atomicExchange, .atomicCompareExchangeWeak => false,
            else => true,
        };
    }

    /// Whether only a fragment shader may call the function (the derivative and implicit-level sampling functions).
    pub fn fragmentOnly(f: Fn) bool {
        return f == .fwidth or f == .textureSample;
    }

    /// Whether naga cannot evaluate a call with constant arguments as a constant expression (it reports "Not implemented
    /// as constant expression"), which the front end treats as an error where a constant is required.
    pub fn nagaCannotFold(f: Fn) bool {
        return f == .mix or f == .reflect or f == .smoothstep;
    }
};

/// The most parameters of any function (`textureSampleLevel` with an offset).
pub const max_params = 5;

/// A matching overload: the type each argument converts to and the result type (null for no result).
pub const Call = struct {
    result: ?TypeId,
    params: [max_params]TypeId = undefined,
    len: u8,

    /// The parameter types, one per argument.
    pub fn paramTypes(call: *const Call) []const TypeId {
        return call.params[0..call.len];
    }
};

/// Which scalar types the type parameter `T` of an overload may be.
const Domain = enum {
    /// `abstract-int`, `abstract-float`, `i32`, `u32`, `f32`, `f16`, `i64`, `u64`.
    numeric,
    /// `i32`, `u32`, `f32`, `f16`: an abstract argument becomes the concrete type it defaults to.
    concrete_numeric,
    /// `i32`, `u32`.
    concrete_integer,
    /// `abstract-float`, `f32`, `f16`.
    float,
    /// `f32` (the derivatives).
    f32_only,
    /// The numeric types and `bool`.
    any,

    fn allows(d: Domain, t: TypeId) bool {
        return switch (d) {
            .numeric => t != .bool,
            .concrete_numeric => t == .i32 or t == .u32 or t == .f32 or t == .f16,
            .concrete_integer => t == .i32 or t == .u32,
            .float => t == .abstract_float or t == .f32 or t == .f16,
            .f32_only => t == .f32,
            .any => true,
        };
    }
};

/// What the arguments tied to `T` may be: a scalar or vector, vectors only, or `vec3`.
const Layout = enum { any, vec, vec3 };

const candidates = [_]TypeId{ .abstract_int, .abstract_float, .i32, .u32, .f32, .f16, .i64, .u64, .bool };

/// The scalar type `T` that every element in `elems` converts to, the one with the smallest total conversion rank among
/// those `domain` allows; null when there is none.
fn pickElem(pool: *const Pool, elems: []const TypeId, domain: Domain) ?TypeId {
    var best: ?TypeId = null;
    var best_rank: u32 = std.math.maxInt(u32);
    next: for (candidates) |t| {
        if (!domain.allows(t)) continue;
        var total: u32 = 0;
        for (elems) |e| total += pool.conversionRank(e, t) orelse continue :next;
        if (total < best_rank) {
            best = t;
            best_rank = total;
        }
    }
    return best;
}

/// The component count of `t` (1 for a scalar), null for anything that is not a scalar or vector.
fn width(pool: *const Pool, t: TypeId) ?u8 {
    return switch (pool.get(t)) {
        .abstract_int, .abstract_float, .bool, .i32, .u32, .f32, .f16, .i64, .u64 => 1,
        .vec => |v| v.n,
        else => null,
    };
}

const Unified = struct { elem: TypeId, n: u8 };

/// The `T` (and shape) shared by `args`, which must all be scalars or all be vectors of one size.
fn unify(pool: *const Pool, args: []const TypeId, domain: Domain, layout: Layout) ?Unified {
    var n: u8 = 0;
    var buf: [max_params]TypeId = undefined;
    for (args, 0..) |a, i| {
        const w = width(pool, a) orelse return null;
        if (i == 0) n = w else if (n != w) return null;
        buf[i] = pool.scalarOf(a).?;
    }
    switch (layout) {
        .any => {},
        .vec => if (n < 2) return null,
        .vec3 => if (n != 3) return null,
    }
    const elem = pickElem(pool, buf[0..args.len], domain) orelse return null;
    return .{ .elem = elem, .n = n };
}

fn shaped(pool: *Pool, u: Unified) Allocator.Error!TypeId {
    return if (u.n == 1) u.elem else pool.vec(u.n, u.elem);
}

/// A call whose `count` parameters all have the type `t`.
fn uniform(count: u8, t: TypeId, result: ?TypeId) Call {
    var call: Call = .{ .result = result, .len = count };
    @memset(call.params[0..count], t);
    return call;
}

const Math = struct { arity: u8, domain: Domain, layout: Layout };

fn mathSignature(f: Fn) ?Math {
    return switch (f) {
        .abs => .{ .arity = 1, .domain = .numeric, .layout = .any },
        .max, .min => .{ .arity = 2, .domain = .numeric, .layout = .any },
        .clamp => .{ .arity = 3, .domain = .numeric, .layout = .any },
        .cos, .cosh, .exp, .floor, .fract, .inverseSqrt, .log, .round, .sin, .sqrt => .{ .arity = 1, .domain = .float, .layout = .any },
        .atan2, .pow, .step => .{ .arity = 2, .domain = .float, .layout = .any },
        .smoothstep => .{ .arity = 3, .domain = .float, .layout = .any },
        .fwidth => .{ .arity = 1, .domain = .f32_only, .layout = .any },
        .normalize => .{ .arity = 1, .domain = .float, .layout = .vec },
        .reflect => .{ .arity = 2, .domain = .float, .layout = .vec },
        else => null,
    };
}

/// Resolves a call of the built-in function `f` with arguments of types `args` (the loaded types): the overload's
/// parameter and result types. Null when no overload matches.
pub fn resolveCall(pool: *Pool, f: Fn, args: []const TypeId) Allocator.Error!?Call {
    if (mathSignature(f)) |sig| {
        if (args.len != sig.arity) return null;
        // naga does not convert an abstract integer to the `f32` that a derivative needs.
        if (f == .fwidth and pool.scalarOf(args[0]) == TypeId.abstract_int) return null;
        const u = unify(pool, args, sig.domain, sig.layout) orelse return null;
        const t = try shaped(pool, u);
        return uniform(sig.arity, t, t);
    }
    switch (f) {
        .mix => return resolveMix(pool, args),
        .cross => {
            if (args.len != 2) return null;
            const u = unify(pool, args, .float, .vec3) orelse return null;
            const t = try shaped(pool, u);
            return uniform(2, t, t);
        },
        .dot => {
            if (args.len != 2) return null;
            const u = unify(pool, args, .numeric, .vec) orelse return null;
            return uniform(2, try shaped(pool, u), u.elem);
        },
        .length => {
            if (args.len != 1) return null;
            const u = unify(pool, args, .float, .any) orelse return null;
            return uniform(1, try shaped(pool, u), u.elem);
        },
        .select => return resolveSelect(pool, args),
        .arrayLength => return resolveArrayLength(pool, args),
        .storageBarrier, .textureBarrier, .workgroupBarrier => return if (args.len == 0) .{ .result = null, .len = 0 } else null,
        .workgroupUniformLoad => return resolveWorkgroupUniformLoad(pool, args),
        .atomicLoad, .atomicStore, .atomicAdd, .atomicSub, .atomicMax, .atomicMin, .atomicAnd, .atomicOr, .atomicXor, .atomicExchange, .atomicCompareExchangeWeak => return resolveAtomic(pool, f, args),
        else => if (f.isSubgroup()) return resolveSubgroup(pool, f, args) else return resolveTexture(pool, f, args),
    }
}

/// The lane index of `subgroupShuffle`, `subgroupBroadcast` or `quadBroadcast`: an `i32` or `u32` (an abstract integer becomes `i32`).
fn laneIndex(t: TypeId) ?TypeId {
    return integerIndex(t);
}

/// The delta of `subgroupShuffleUp` and `subgroupShuffleDown` and the mask of `subgroupShuffleXor`: a `u32` only (an abstract
/// integer becomes `u32`, so a negative literal is a conversion error).
fn laneDelta(t: TypeId) ?TypeId {
    return switch (t) {
        .abstract_int, .u32 => .u32,
        else => null,
    };
}

/// The subgroup and quad functions: `T` is a concrete numeric scalar or vector (an integer one for the bitwise reductions), the
/// lane index of a shuffle or broadcast an `i32` or `u32` (the delta and mask of the other shuffles a `u32`).
fn resolveSubgroup(pool: *Pool, f: Fn, args: []const TypeId) Allocator.Error!?Call {
    switch (f) {
        .subgroupElect => return if (args.len == 0) .{ .result = .bool, .len = 0 } else null,
        .subgroupAll, .subgroupAny => return if (args.len == 1 and args[0] == .bool) uniform(1, .bool, .bool) else null,
        .subgroupBallot => return if (args.len == 1 and args[0] == .bool) uniform(1, .bool, try pool.vec(4, .u32)) else null,
        .subgroupBroadcast, .subgroupShuffle, .subgroupShuffleDown, .subgroupShuffleUp, .subgroupShuffleXor, .quadBroadcast => {
            if (args.len != 2) return null;
            const u = unify(pool, args[0..1], .concrete_numeric, .any) orelse return null;
            const t = try shaped(pool, u);
            var call: Call = .{ .result = t, .len = 2 };
            call.params[0] = t;
            call.params[1] = (switch (f) {
                .subgroupShuffleDown, .subgroupShuffleUp, .subgroupShuffleXor => laneDelta(args[1]),
                else => laneIndex(args[1]),
            }) orelse return null;
            return call;
        },
        else => {
            if (args.len != 1) return null;
            const domain: Domain = switch (f) {
                .subgroupAnd, .subgroupOr, .subgroupXor => .concrete_integer,
                else => .concrete_numeric,
            };
            const u = unify(pool, args, domain, .any) orelse return null;
            const t = try shaped(pool, u);
            return uniform(1, t, t);
        },
    }
}

fn resolveMix(pool: *Pool, args: []const TypeId) Allocator.Error!?Call {
    if (args.len != 3) return null;
    if (unify(pool, args, .float, .any)) |u| {
        const t = try shaped(pool, u);
        return uniform(3, t, t);
    }
    // `mix(vecN<T>, vecN<T>, T)`: `T` serves all three arguments.
    const n = width(pool, args[0]) orelse return null;
    if (n < 2 or width(pool, args[1]) != n or width(pool, args[2]) != 1) return null;
    const elems = [_]TypeId{ pool.scalarOf(args[0]).?, pool.scalarOf(args[1]).?, args[2] };
    const t = pickElem(pool, &elems, .float) orelse return null;
    const vec = try pool.vec(n, t);
    var call: Call = .{ .result = vec, .len = 3 };
    call.params[0] = vec;
    call.params[1] = vec;
    call.params[2] = t;
    return call;
}

fn resolveSelect(pool: *Pool, args: []const TypeId) Allocator.Error!?Call {
    if (args.len != 3) return null;
    const u = unify(pool, args[0..2], .any, .any) orelse return null;
    const t = try shaped(pool, u);
    const cond = args[2];
    const ok = cond == .bool or (u.n > 1 and pool.get(cond) == .vec and pool.get(cond).vec.elem == .bool and pool.get(cond).vec.n == u.n);
    if (!ok) return null;
    var call: Call = .{ .result = t, .len = 3 };
    call.params[0] = t;
    call.params[1] = t;
    call.params[2] = cond;
    return call;
}

fn resolveArrayLength(pool: *const Pool, args: []const TypeId) ?Call {
    if (args.len != 1) return null;
    const p = switch (pool.get(args[0])) {
        .ptr => |p| p,
        else => return null,
    };
    if (p.space != .storage or p.access == .write) return null;
    switch (pool.get(p.store)) {
        .array => |a| if (a.count != null) return null,
        else => return null,
    }
    return uniform(1, args[0], .u32);
}

/// `workgroupUniformLoad(p: ptr<workgroup, T>) -> T`, `T` concrete and constructible, or `ptr<workgroup, atomic<T>>` giving `T`. A
/// `workgroup` variable's type is always concrete and never runtime-sized, so every other pointer into `workgroup` matches.
fn resolveWorkgroupUniformLoad(pool: *const Pool, args: []const TypeId) ?Call {
    if (args.len != 1) return null;
    const p = switch (pool.get(args[0])) {
        .ptr => |p| p,
        else => return null,
    };
    if (p.space != .workgroup) return null;
    if (pool.holdsAtomic(p.store)) return switch (pool.get(p.store)) {
        .atomic => |elem| uniform(1, args[0], elem),
        else => null,
    };
    return uniform(1, args[0], p.store);
}

/// The atomic functions: the first argument is a pointer to an `atomic<T>` in `workgroup` or `storage` memory, and `T` is `i32`,
/// `u32`, `i64` or `u64`; the others convert to `T`. `atomicStore` has no result, `atomicCompareExchangeWeak` the struct of the old value and
/// whether the exchange happened, the rest `T`.
fn resolveAtomic(pool: *Pool, f: Fn, args: []const TypeId) Allocator.Error!?Call {
    const wants: usize = switch (f) {
        .atomicLoad => 1,
        .atomicCompareExchangeWeak => 3,
        else => 2,
    };
    if (args.len != wants) return null;
    const p = switch (pool.get(args[0])) {
        .ptr => |p| p,
        else => return null,
    };
    if ((p.space != .workgroup and p.space != .storage) or p.access != .read_write) return null;
    const elem = switch (pool.get(p.store)) {
        .atomic => |e| e,
        else => return null,
    };
    for (args[1..]) |a| if (pool.conversionRank(a, elem) == null) return null;
    var call: Call = .{ .result = elem, .len = @intCast(wants) };
    call.params[0] = args[0];
    for (call.params[1..wants]) |*param| param.* = elem;
    switch (f) {
        .atomicStore => call.result = null,
        .atomicCompareExchangeWeak => call.result = try pool.compareExchangeResult(elem),
        else => {},
    }
    return call;
}

/// The type a texel coordinate, array index or mip level of type `t` converts to: `i32` or `u32` (an abstract integer
/// becomes `i32`). Null for anything else.
fn integerIndex(t: TypeId) ?TypeId {
    return switch (t) {
        .abstract_int, .i32 => .i32,
        .u32 => .u32,
        else => null,
    };
}

/// `vec2<C>` for coordinates of type `t`, with `C` as `integerIndex` says.
fn coords2(pool: *Pool, t: TypeId) Allocator.Error!?TypeId {
    const v = switch (pool.get(t)) {
        .vec => |v| v,
        else => return null,
    };
    if (v.n != 2) return null;
    const elem = integerIndex(v.elem) orelse return null;
    return try pool.vec(2, elem);
}

/// The channel type of a storage texture's texel format (`vec4<CF>`): `u32` for `*uint`, `i32` for `*sint`, else `f32`.
fn channelType(format: resolve.Predeclared) TypeId {
    const name = format.entry().name;
    if (std.mem.endsWith(u8, name, "uint")) return .u32;
    if (std.mem.endsWith(u8, name, "sint")) return .i32;
    return .f32;
}

fn texelOf(pool: *Pool, channel: TypeId) Allocator.Error!TypeId {
    return pool.vec(4, channel);
}

fn resolveTexture(pool: *Pool, f: Fn, args: []const TypeId) Allocator.Error!?Call {
    if (args.len == 0) return null;
    const tex = pool.get(args[0]);
    switch (f) {
        .textureDimensions => {
            if (args.len > 2) return null;
            const v2u = try pool.vec(2, .u32);
            var call: Call = .{ .result = v2u, .len = @intCast(args.len) };
            call.params[0] = args[0];
            switch (tex) {
                .texture_sampled => {},
                .texture_storage => if (args.len != 1) return null,
                else => return null,
            }
            if (args.len == 2) call.params[1] = integerIndex(args[1]) orelse return null;
            return call;
        },
        .textureLoad => {
            switch (tex) {
                .texture_sampled => |sample| {
                    if (args.len != 3) return null;
                    const lvl = integerIndex(args[2]) orelse return null;
                    var call: Call = .{ .result = try texelOf(pool, sample), .len = 3 };
                    call.params = .{ args[0], try coords2(pool, args[1]) orelse return null, lvl, undefined, undefined };
                    return call;
                },
                .texture_storage => |s| {
                    if (args.len != 2 or s.access == .write) return null;
                    var call: Call = .{ .result = try texelOf(pool, channelType(s.format)), .len = 2 };
                    call.params = .{ args[0], try coords2(pool, args[1]) orelse return null, undefined, undefined, undefined };
                    return call;
                },
                else => return null,
            }
        },
        .textureStore => {
            const s = switch (tex) {
                .texture_storage => |s| s,
                else => return null,
            };
            if (args.len != 3 or s.access == .read) return null;
            const texel = try texelOf(pool, channelType(s.format));
            if (pool.conversionRank(args[2], texel) == null) return null;
            var call: Call = .{ .result = null, .len = 3 };
            call.params = .{ args[0], try coords2(pool, args[1]) orelse return null, texel, undefined, undefined };
            return call;
        },
        else => { // `textureSample` and `textureSampleLevel`: `resolveCall` sends nothing else here
            const level = f == .textureSampleLevel;
            const base: usize = if (level) 4 else 3;
            if (args.len != base and args.len != base + 1) return null;
            if (tex != .texture_sampled or tex.texture_sampled != .f32) return null;
            if (args[1] != .sampler) return null;
            const v2f = try pool.vec(2, .f32);
            if (pool.conversionRank(args[2], v2f) == null) return null;
            var call: Call = .{ .result = try pool.vec(4, .f32), .len = @intCast(args.len) };
            call.params[0] = args[0];
            call.params[1] = .sampler;
            call.params[2] = v2f;
            if (level) {
                if (pool.conversionRank(args[3], .f32) == null) return null;
                call.params[3] = .f32;
            }
            if (args.len == base + 1) {
                const v2i = try pool.vec(2, .i32);
                if (pool.conversionRank(args[base], v2i) == null) return null;
                call.params[base] = v2i;
            }
            return call;
        },
    }
}

/// What a constructor expression names.
pub const Target = union(enum) {
    /// `bool(..)`, `i32(..)`, `u32(..)`, `f32(..)`, `f16(..)`, `i64(..)`, `u64(..)`.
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
        .abstract_int, .abstract_float, .bool, .i32, .u32, .f32, .f16, .i64, .u64 => try out.append(gpa, a),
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

fn callTypes(pool: *Pool, f: Fn, args: []const TypeId) !?Call {
    return resolveCall(pool, f, args);
}

fn expectCall(pool: *Pool, f: Fn, args: []const TypeId, result: ?TypeId, params: []const TypeId) !void {
    const call = (try callTypes(pool, f, args)) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(result, call.result);
    try testing.expectEqualSlices(TypeId, params, call.paramTypes());
}

fn expectNoCall(pool: *Pool, f: Fn, args: []const TypeId) !void {
    try testing.expectEqual(@as(?Call, null), try callTypes(pool, f, args));
}

test "the function names are the supported predeclared functions" {
    for (std.enums.values(Fn)) |f| {
        try testing.expect(resolve.predeclared(f.text()).?.entry().supported);
        try testing.expectEqual(@as(?Fn, f), Fn.byName(f.text()));
    }
    var count: usize = 0;
    for (resolve.table) |e| {
        if (e.kind == .function and e.supported) {
            try testing.expect(Fn.byName(e.name) != null);
            count += 1;
        }
    }
    try testing.expectEqual(std.enums.values(Fn).len, count);
    try testing.expectEqual(@as(?Fn, null), Fn.byName("sinh"));
    try testing.expect(!Fn.textureStore.mustUse() and Fn.max.mustUse());
    try testing.expect(Fn.sqrt.isConst() and !Fn.fwidth.isConst() and !Fn.textureLoad.isConst() and !Fn.arrayLength.isConst());
    try testing.expect(Fn.mix.nagaCannotFold() and Fn.reflect.nagaCannotFold() and Fn.smoothstep.nagaCannotFold() and !Fn.clamp.nagaCannotFold());
}

test "numeric functions pick the type every argument converts to" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v2f = try p.vec(2, .f32);
    const v2ai = try p.vec(2, .abstract_int);
    const v2af = try p.vec(2, .abstract_float);
    try expectCall(&p, .max, &.{ .abstract_int, .abstract_int }, .abstract_int, &.{ .abstract_int, .abstract_int });
    try expectCall(&p, .max, &.{ .abstract_int, .u32 }, .u32, &.{ .u32, .u32 });
    try expectCall(&p, .max, &.{ .abstract_int, .abstract_float }, .abstract_float, &.{ .abstract_float, .abstract_float });
    try expectCall(&p, .max, &.{ .f32, .abstract_float }, .f32, &.{ .f32, .f32 });
    try expectCall(&p, .max, &.{ v2ai, v2f }, v2f, &.{ v2f, v2f });
    try expectCall(&p, .clamp, &.{ .u32, .abstract_int, .abstract_int }, .u32, &.{ .u32, .u32, .u32 });
    try expectCall(&p, .abs, &.{v2af}, v2af, &.{v2af});
    try expectCall(&p, .abs, &.{.i32}, .i32, &.{.i32});
    try expectNoCall(&p, .max, &.{ .abstract_float, .u32 });
    try expectNoCall(&p, .max, &.{ .i32, .u32 });
    try expectNoCall(&p, .max, &.{ v2f, .f32 });
    try expectNoCall(&p, .max, &.{ v2f, try p.vec(3, .f32) });
    try expectNoCall(&p, .max, &.{.bool});
    try expectNoCall(&p, .max, &.{ .f32, .f32, .f32 });
    try expectNoCall(&p, .abs, &.{try p.mat(2, 2, .f32)});
    try expectNoCall(&p, .abs, &.{.sampler});
    try expectNoCall(&p, .abs, &.{ .f32, .f32 });
}

test "float functions take floats, and integers only as abstract ones" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v3f = try p.vec(3, .f32);
    try expectCall(&p, .sin, &.{.abstract_int}, .abstract_float, &.{.abstract_float});
    try expectCall(&p, .sin, &.{v3f}, v3f, &.{v3f});
    try expectCall(&p, .pow, &.{ .abstract_int, .f32 }, .f32, &.{ .f32, .f32 });
    try expectNoCall(&p, .sin, &.{.i32});
    try expectNoCall(&p, .sin, &.{.u32});
    try expectNoCall(&p, .atan2, &.{ .i32, .i32 });
    try expectCall(&p, .fwidth, &.{.abstract_float}, .f32, &.{.f32});
    try expectCall(&p, .fwidth, &.{v3f}, v3f, &.{v3f});
    try expectNoCall(&p, .fwidth, &.{.abstract_int});
    try expectNoCall(&p, .fwidth, &.{try p.vec(2, .abstract_int)});
    try expectNoCall(&p, .fwidth, &.{.i32});
}

test "vector functions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v2f = try p.vec(2, .f32);
    const v3f = try p.vec(3, .f32);
    const v3ai = try p.vec(3, .abstract_int);
    const v2i = try p.vec(2, .i32);
    try expectCall(&p, .dot, &.{ v2f, v2f }, .f32, &.{ v2f, v2f });
    try expectCall(&p, .dot, &.{ v2i, try p.vec(2, .abstract_int) }, .i32, &.{ v2i, v2i });
    try expectNoCall(&p, .dot, &.{ .f32, .f32 });
    try expectNoCall(&p, .dot, &.{ v2f, v3f });
    try expectNoCall(&p, .dot, &.{ try p.vec(2, .bool), try p.vec(2, .bool) });
    try expectCall(&p, .cross, &.{ v3f, v3f }, v3f, &.{ v3f, v3f });
    try expectCall(&p, .cross, &.{ v3ai, v3ai }, try p.vec(3, .abstract_float), &.{ try p.vec(3, .abstract_float), try p.vec(3, .abstract_float) });
    try expectNoCall(&p, .cross, &.{ v2f, v2f });
    try expectNoCall(&p, .cross, &.{ v3f, v2f });
    try expectCall(&p, .length, &.{v3f}, .f32, &.{v3f});
    try expectCall(&p, .length, &.{.f32}, .f32, &.{.f32});
    try expectNoCall(&p, .length, &.{v2i});
    try expectCall(&p, .normalize, &.{v3f}, v3f, &.{v3f});
    try expectNoCall(&p, .normalize, &.{.f32});
    try expectCall(&p, .reflect, &.{ v2f, v2f }, v2f, &.{ v2f, v2f });
    try expectNoCall(&p, .reflect, &.{ .f32, .f32 });
}

test "mix has a scalar-factor form" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v2f = try p.vec(2, .f32);
    try expectCall(&p, .mix, &.{ v2f, v2f, v2f }, v2f, &.{ v2f, v2f, v2f });
    try expectCall(&p, .mix, &.{ v2f, v2f, .f32 }, v2f, &.{ v2f, v2f, .f32 });
    try expectCall(&p, .mix, &.{ v2f, v2f, .abstract_int }, v2f, &.{ v2f, v2f, .f32 });
    try expectCall(&p, .mix, &.{ try p.vec(2, .abstract_float), try p.vec(2, .abstract_int), .abstract_float }, try p.vec(2, .abstract_float), &.{ try p.vec(2, .abstract_float), try p.vec(2, .abstract_float), .abstract_float });
    try expectCall(&p, .mix, &.{ .abstract_int, .abstract_int, .abstract_int }, .abstract_float, &.{ .abstract_float, .abstract_float, .abstract_float });
    try expectNoCall(&p, .mix, &.{ v2f, v2f, .u32 });
    try expectNoCall(&p, .mix, &.{ v2f, try p.vec(3, .f32), .f32 });
    try expectNoCall(&p, .mix, &.{ .f32, .f32, v2f });
    try expectNoCall(&p, .mix, &.{ .u32, .u32, .u32 });
    try expectNoCall(&p, .mix, &.{ v2f, v2f });
}

test "select takes a bool or a bool vector of the same size" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v2f = try p.vec(2, .f32);
    const v2b = try p.vec(2, .bool);
    try expectCall(&p, .select, &.{ .abstract_int, .u32, .bool }, .u32, &.{ .u32, .u32, .bool });
    try expectCall(&p, .select, &.{ .bool, .bool, .bool }, .bool, &.{ .bool, .bool, .bool });
    try expectCall(&p, .select, &.{ .abstract_int, .abstract_int, .bool }, .abstract_int, &.{ .abstract_int, .abstract_int, .bool });
    try expectCall(&p, .select, &.{ v2f, v2f, .bool }, v2f, &.{ v2f, v2f, .bool });
    try expectCall(&p, .select, &.{ v2f, v2f, v2b }, v2f, &.{ v2f, v2f, v2b });
    try expectNoCall(&p, .select, &.{ .f32, .f32, v2b });
    try expectNoCall(&p, .select, &.{ v2f, v2f, try p.vec(3, .bool) });
    try expectNoCall(&p, .select, &.{ v2f, v2f, try p.vec(2, .u32) });
    try expectNoCall(&p, .select, &.{ .f32, .u32, .bool });
    try expectNoCall(&p, .select, &.{ .f32, .f32, .i32 });
    try expectNoCall(&p, .select, &.{ .f32, .f32 });
}

test "arrayLength takes a pointer to a runtime-sized array in storage" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const rt = try p.array(.f32, null);
    const good = try p.ptr(.storage, rt, .read);
    try expectCall(&p, .arrayLength, &.{good}, .u32, &.{good});
    const rw = try p.ptr(.storage, rt, .read_write);
    try expectCall(&p, .arrayLength, &.{rw}, .u32, &.{rw});
    try expectNoCall(&p, .arrayLength, &.{});
    try expectNoCall(&p, .arrayLength, &.{ good, good });
    try expectNoCall(&p, .arrayLength, &.{rt});
    try expectNoCall(&p, .arrayLength, &.{try p.ptr(.storage, try p.array(.f32, 4), .read)});
    try expectNoCall(&p, .arrayLength, &.{try p.ptr(.storage, .f32, .read)});
    try expectNoCall(&p, .arrayLength, &.{try p.ptr(.uniform, rt, .read)});
    try expectNoCall(&p, .arrayLength, &.{try p.ptr(.storage, rt, .write)});
}

test "texture sampling" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const t = try p.textureSampled(.f32);
    const v2f = try p.vec(2, .f32);
    const v2i = try p.vec(2, .i32);
    const v4f = try p.vec(4, .f32);
    try expectCall(&p, .textureSample, &.{ t, .sampler, v2f }, v4f, &.{ t, .sampler, v2f });
    try expectCall(&p, .textureSample, &.{ t, .sampler, try p.vec(2, .abstract_float), try p.vec(2, .abstract_int) }, v4f, &.{ t, .sampler, v2f, v2i });
    try expectCall(&p, .textureSampleLevel, &.{ t, .sampler, v2f, .abstract_int }, v4f, &.{ t, .sampler, v2f, .f32 });
    try expectCall(&p, .textureSampleLevel, &.{ t, .sampler, v2f, .f32, v2i }, v4f, &.{ t, .sampler, v2f, .f32, v2i });
    try expectNoCall(&p, .textureSample, &.{ t, .sampler });
    try expectNoCall(&p, .textureSample, &.{ t, .sampler, v2i });
    try expectNoCall(&p, .textureSample, &.{ t, .sampler, v2f, v2f });
    try expectNoCall(&p, .textureSample, &.{ t, .sampler, v2f, try p.vec(2, .u32) });
    try expectNoCall(&p, .textureSample, &.{ t, v2f, .sampler });
    try expectNoCall(&p, .textureSample, &.{ try p.textureSampled(.i32), .sampler, v2f });
    try expectNoCall(&p, .textureSample, &.{ .f32, .sampler, v2f });
    try expectNoCall(&p, .textureSampleLevel, &.{ t, .sampler, v2f, .u32 });
    try expectNoCall(&p, .textureSampleLevel, &.{ t, .sampler, v2f });
    try expectNoCall(&p, .textureSampleLevel, &.{ t, .sampler, v2f, .f32, v2i, v2i });
    try expectNoCall(&p, .textureSample, &.{});
}

test "texture loads, stores and dimensions" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const sampled_u = try p.textureSampled(.u32);
    const rgba8: resolve.Predeclared = resolve.predeclared("rgba8unorm").?;
    const r32u: resolve.Predeclared = resolve.predeclared("r32uint").?;
    const r32s: resolve.Predeclared = resolve.predeclared("r32sint").?;
    const wo = try p.textureStorage(rgba8, .write);
    const ro = try p.textureStorage(r32u, .read);
    const rw = try p.textureStorage(r32s, .read_write);
    const v2i = try p.vec(2, .i32);
    const v2u = try p.vec(2, .u32);
    const v4u = try p.vec(4, .u32);
    const v4i = try p.vec(4, .i32);
    const v4f = try p.vec(4, .f32);
    try expectCall(&p, .textureLoad, &.{ sampled_u, try p.vec(2, .abstract_int), .abstract_int }, v4u, &.{ sampled_u, v2i, .i32 });
    try expectCall(&p, .textureLoad, &.{ sampled_u, v2u, .u32 }, v4u, &.{ sampled_u, v2u, .u32 });
    try expectCall(&p, .textureLoad, &.{ ro, v2i }, v4u, &.{ ro, v2i });
    try expectCall(&p, .textureLoad, &.{ rw, v2u }, v4i, &.{ rw, v2u });
    try expectNoCall(&p, .textureLoad, &.{ wo, v2i });
    try expectNoCall(&p, .textureLoad, &.{ ro, v2i, .i32 });
    try expectNoCall(&p, .textureLoad, &.{ sampled_u, v2i });
    try expectNoCall(&p, .textureLoad, &.{ sampled_u, try p.vec(2, .f32), .i32 });
    try expectNoCall(&p, .textureLoad, &.{ sampled_u, try p.vec(3, .i32), .i32 });
    try expectNoCall(&p, .textureLoad, &.{ sampled_u, v2i, .f32 });
    try expectNoCall(&p, .textureLoad, &.{ .sampler, v2i, .i32 });
    try expectCall(&p, .textureStore, &.{ wo, v2i, v4f }, null, &.{ wo, v2i, v4f });
    try expectCall(&p, .textureStore, &.{ wo, try p.vec(2, .abstract_int), try p.vec(4, .abstract_int) }, null, &.{ wo, v2i, v4f });
    try expectCall(&p, .textureStore, &.{ rw, v2u, v4i }, null, &.{ rw, v2u, v4i });
    try expectNoCall(&p, .textureStore, &.{ ro, v2i, v4u });
    try expectNoCall(&p, .textureStore, &.{ wo, v2i, v4u });
    try expectNoCall(&p, .textureStore, &.{ wo, v2i });
    try expectNoCall(&p, .textureStore, &.{ wo, try p.vec(2, .f32), v4f });
    try expectNoCall(&p, .textureStore, &.{ sampled_u, v2i, v4u });
    try expectCall(&p, .textureDimensions, &.{sampled_u}, v2u, &.{sampled_u});
    try expectCall(&p, .textureDimensions, &.{ sampled_u, .abstract_int }, v2u, &.{ sampled_u, .i32 });
    try expectCall(&p, .textureDimensions, &.{ sampled_u, .u32 }, v2u, &.{ sampled_u, .u32 });
    try expectCall(&p, .textureDimensions, &.{wo}, v2u, &.{wo});
    try expectNoCall(&p, .textureDimensions, &.{ wo, .i32 });
    try expectNoCall(&p, .textureDimensions, &.{ sampled_u, .f32 });
    try expectNoCall(&p, .textureDimensions, &.{ sampled_u, .i32, .i32 });
    try expectNoCall(&p, .textureDimensions, &.{.f32});
    try expectNoCall(&p, .textureDimensions, &.{});
}

test "f16 operands, calls and constructors" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v2h = try p.vec(2, .f16);
    const v3h = try p.vec(3, .f16);
    const m22h = try p.mat(2, 2, .f16);
    var r = (try testBinary(&p, .add, .abstract_float, .f16)).?;
    try testing.expectEqual(TypeId.f16, r.result);
    r = (try testBinary(&p, .mul, v2h, .abstract_int)).?;
    try testing.expectEqual(Shape.vec_scalar, r.shape);
    try testing.expectEqual(TypeId.f16, r.rhs);
    r = (try testBinary(&p, .mul, m22h, v2h)).?;
    try testing.expectEqual(v2h, r.result);
    r = (try testBinary(&p, .lt, v2h, v2h)).?;
    try testing.expectEqual(try p.vec(2, .bool), r.result);
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .add, .f16, .f32));
    try testing.expectEqual(@as(?BinaryResolution, null), try testBinary(&p, .bit_and, .f16, .f16));
    try testing.expectEqual(@as(?UnaryResolution, null), resolveUnary(&p, .complement, .f16));
    try testing.expectEqual(v2h, resolveUnary(&p, .neg, v2h).?.result);
    try expectCall(&p, .sqrt, &.{.f16}, .f16, &.{.f16});
    try expectCall(&p, .max, &.{ .abstract_int, .f16 }, .f16, &.{ .f16, .f16 });
    try expectCall(&p, .pow, &.{ v2h, try p.vec(2, .abstract_float) }, v2h, &.{ v2h, v2h });
    try expectCall(&p, .mix, &.{ v2h, v2h, .abstract_float }, v2h, &.{ v2h, v2h, .f16 });
    try expectCall(&p, .dot, &.{ v3h, v3h }, .f16, &.{ v3h, v3h });
    try expectCall(&p, .cross, &.{ v3h, v3h }, v3h, &.{ v3h, v3h });
    try expectCall(&p, .length, &.{v3h}, .f16, &.{v3h});
    try expectCall(&p, .select, &.{ .f16, .abstract_float, .bool }, .f16, &.{ .f16, .f16, .bool });
    try expectNoCall(&p, .max, &.{ .f16, .f32 });
    try expectNoCall(&p, .fwidth, &.{.f16});
    // Constructors: an explicit element type, or one inferred from an f16 component.
    var o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 3, .elem = .f16 } }, &.{ .abstract_int, .f16, .abstract_float }));
    try testing.expectEqual(v3h, o.result);
    o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 2, .elem = null } }, &.{ .f16, .abstract_int }));
    try testing.expectEqual(v2h, o.result);
    o = try ctorOk(try resolveConstructor(&p, .{ .vec = .{ .n = 2, .elem = .f16 } }, &.{try p.vec(2, .f32)}));
    try testing.expectEqual(Kind.convert, o.kind);
    o = try ctorOk(try resolveConstructor(&p, .{ .mat = .{ .cols = 2, .rows = 2, .elem = null } }, &.{ v2h, v2h }));
    try testing.expectEqual(m22h, o.result);
    o = try ctorOk(try resolveConstructor(&p, .{ .mat = .{ .cols = 2, .rows = 2, .elem = .f16 } }, &.{try p.mat(2, 2, .f32)}));
    try testing.expectEqual(Kind.convert, o.kind);
    o = try ctorOk(try resolveConstructor(&p, .{ .scalar = .f16 }, &.{.u32}));
    try testing.expectEqual(Kind.convert, o.kind);
    try testing.expect((try resolveConstructor(&p, .{ .vec = .{ .n = 2, .elem = null } }, &.{ .f16, .f32 })) == .fail);
}
