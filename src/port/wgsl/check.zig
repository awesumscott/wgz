//! Typing of expressions and declarations: the `types` phase. For every expression it computes a type (a side table indexed
//! by node), evaluates the constant ones, applies the conversions that abstract operands need and the load rule, and reports
//! Tint's errors in Tint's order (module-scope declarations in dependency order, each walked in source order).
//!
//! What is checked here: type expressions (alias and template spellings, template arguments, array counts), struct
//! declarations, `const`/`let`/`var` declarations and their initializers, and every expression: literals, names,
//! operators, constructors and conversions, member access and swizzles, indexing, `&` and `*`. Statements are walked so
//! that the expressions in them are typed; their own rules (assignment, conditions, `return`, ...) belong to the statements
//! slice. A call to a built-in function is resolved against `builtins.resolveCall`, its arguments converted and, when they
//! are all constant, evaluated; a call to a user function has type `unknown` (see `types.zig`) until that slice lands.
//!
//! The side tables in `Checked`:
//! - `node_types[n]`: the type of expression node `n` as written: a name that refers to a `var` has a `ref` type, an
//!   abstract constant keeps its abstract type. For a declaration node (`var_decl`, `const_decl`, `let_decl`, `fn_param`,
//!   `struct_decl`, `struct_member`) it is the declared type (a `ref` for `var`), for a type-expression node the type it names,
//!   for a `fn_decl` its result type (`invalid` for none). `invalid` marks every other node.
//! - `values`: the value of every constant expression node and of every `const` declaration, in the type `node_types` says.
//! - `adjusted[n]`: what the consumer of node `n` sees when that differs from `node_types[n]`: the load rule made a `ref`
//!   its store type; an abstract operand was converted to the type the operator, constructor or declaration needs (with the
//!   converted value). Lowering uses it to emit loads and concrete constants.
const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const consteval = @import("consteval.zig");
const diag = @import("diag.zig");
const lexer = @import("lexer.zig");
const resolve = @import("resolve.zig");
const source = @import("source.zig");
const types = @import("types.zig");
const value = @import("value.zig");

const Allocator = std.mem.Allocator;
const Index = ast.Index;
const TypeId = types.TypeId;
const Value = value.Value;

/// What a consumer of an expression sees: its type after the load rule or a conversion, and the converted constant.
pub const Adjusted = struct { ty: TypeId, value: ?Value };

/// The outcome of typing a module. Everything lives in the allocator given to `check`.
pub const Checked = struct {
    pool: types.Pool,
    node_types: []const TypeId,
    values: std.AutoHashMapUnmanaged(Index, Value),
    adjusted: std.AutoHashMapUnmanaged(Index, Adjusted),
    /// The first error, if any.
    diagnostic: ?diag.Diagnostic,
};

/// The values of the numeric literals, and the first literal that does not fit its type. Tint reports that while parsing,
/// before name resolution, which is why `scanLiterals` is a pass of its own.
pub const Literals = struct {
    values: std.AutoHashMapUnmanaged(Index, Value),
    diagnostic: ?diag.Diagnostic,
};

/// The deepest expression (or type expression) nesting the checker follows.
pub const max_depth = 512;

/// Reads every numeric literal of `tree`. The error, if any, is the first in source order.
pub fn scanLiterals(gpa: Allocator, tree: ast.Ast) Allocator.Error!Literals {
    var result: Literals = .{ .values = .empty, .diagnostic = null };
    for (tree.nodes.items(.tag), 0..) |tag, i| {
        if (tag != .int_literal and tag != .float_literal) continue;
        const node: Index = @intCast(i);
        const token = tree.mainToken(node);
        const lit = if (tag == .int_literal) consteval.parseInt(tree.tokenText(token)) else consteval.parseFloat(tree.tokenText(token));
        const message: []const u8 = switch (lit) {
            .ok => |v| {
                try result.values.put(gpa, node, v);
                continue;
            },
            .overflow => |name| try std.fmt.allocPrint(gpa, "value cannot be represented as '{s}'", .{name}),
            .f16 => try diag.unsupportedMessage(gpa, "f16 literal"),
        };
        const span = tree.tokens[token].span();
        if (result.diagnostic == null or span.start < result.diagnostic.?.span.start) result.diagnostic = .{ .span = span, .message = message };
    }
    return result;
}

const Error = error{ OutOfMemory, Failed };

/// An expression's type and, when it is a constant, its value.
const Info = struct { ty: TypeId, value: ?Value = null };

const unknown: Info = .{ .ty = .unknown };

/// What a type name denotes before its template arguments are all known.
const Spec = struct {
    form: Form,
    /// The name without arguments, as it is written (`vec3`, `array`), for messages.
    base_name: []const u8,

    const Form = union(enum) {
        scalar: TypeId,
        vec: struct { n: u8, elem: ?TypeId },
        mat: struct { cols: u8, rows: u8, elem: ?TypeId },
        array: struct { elem: ?TypeId, count: ?u32, runtime: bool },
        /// A struct, sampler or texture: always complete.
        other: TypeId,
        /// A name that needs template arguments and has none (`texture_2d`).
        missing,
    };
};

const Class = union(enum) {
    scalar: TypeId,
    vec_template: u8,
    vec_alias: struct { n: u8, elem: TypeId },
    mat_template: struct { cols: u8, rows: u8 },
    mat_alias: struct { cols: u8, rows: u8 },
    array,
    sampler,
    texture_2d,
    texture_storage_2d,
};

fn classify(name: []const u8) Class {
    const eq = std.mem.eql;
    if (eq(u8, name, "bool")) return .{ .scalar = .bool };
    if (eq(u8, name, "i32")) return .{ .scalar = .i32 };
    if (eq(u8, name, "u32")) return .{ .scalar = .u32 };
    if (eq(u8, name, "f32")) return .{ .scalar = .f32 };
    if (eq(u8, name, "array")) return .array;
    if (eq(u8, name, "sampler")) return .sampler;
    if (eq(u8, name, "texture_2d")) return .texture_2d;
    if (eq(u8, name, "texture_storage_2d")) return .texture_storage_2d;
    if (std.mem.startsWith(u8, name, "vec")) {
        const n = name[3] - '0';
        if (name.len == 4) return .{ .vec_template = n };
        return .{ .vec_alias = .{ .n = n, .elem = switch (name[4]) {
            'f' => .f32,
            'i' => .i32,
            else => .u32,
        } } };
    }
    const cols = name[3] - '0';
    const rows = name[5] - '0';
    if (name.len == 6) return .{ .mat_template = .{ .cols = cols, .rows = rows } };
    return .{ .mat_alias = .{ .cols = cols, .rows = rows } };
}

/// The module-scope state of one checking run.
const Checker = struct {
    gpa: Allocator,
    tree: ast.Ast,
    res: resolve.Resolution,
    literals: Literals,
    pool: types.Pool,
    node_types: []TypeId,
    values: std.AutoHashMapUnmanaged(Index, Value) = .empty,
    adjusted: std.AutoHashMapUnmanaged(Index, Adjusted) = .empty,
    failure: ?diag.Diagnostic = null,
    depth: u32 = 0,
    /// Whether the declaration being checked is at module scope (naga cannot fold some constants there).
    module_scope: bool = false,
    /// The first call, since the enclosing constant-expression context began, that naga cannot evaluate as a constant
    /// (`builtins.Fn.nagaCannotFold`) though all its arguments are constants.
    naga_gap: ?Index = null,
    /// The call node that is a whole statement (its value, if any, is discarded).
    stmt_call: Index = ast.none,

    // ---- diagnostics and spans ----

    fn failSpan(c: *Checker, span: source.Span, message: []const u8) Error {
        c.failure = .{ .span = span, .message = message };
        return error.Failed;
    }

    fn failAt(c: *Checker, node: Index, comptime fmt: []const u8, args: anytype) Error {
        const message = try std.fmt.allocPrint(c.gpa, fmt, args);
        return c.failSpan(c.nodeSpan(node), message);
    }

    fn failToken(c: *Checker, token: u32, comptime fmt: []const u8, args: anytype) Error {
        const message = try std.fmt.allocPrint(c.gpa, fmt, args);
        return c.failSpan(c.tree.tokens[token].span(), message);
    }

    fn typeName(c: *Checker, ty: TypeId) Allocator.Error![]const u8 {
        return c.pool.name(c.gpa, ty);
    }

    /// The leftmost token of the expression or type `node`.
    fn startToken(c: *const Checker, node: Index) u32 {
        var n = node;
        while (true) switch (c.tree.tag(n)) {
            .binary, .index, .member, .call => n = c.tree.data(n).lhs,
            else => return c.tree.mainToken(n),
        };
    }

    /// The token that closes the bracket opened at `open`.
    fn closer(c: *const Checker, open: u32, open_tag: lexer.Tag, close_tag: lexer.Tag) u32 {
        var depth: u32 = 0;
        var t = open;
        while (true) : (t += 1) { // the parser only builds brackets that close
            const tag = c.tree.tokenTag(t);
            if (tag == open_tag) depth += 1;
            if (tag == close_tag) {
                depth -= 1;
                if (depth == 0) return t;
            }
        }
    }

    fn endToken(c: *const Checker, node: Index) u32 {
        var n = node;
        while (true) {
            const d = c.tree.data(n);
            switch (c.tree.tag(n)) {
                .unary => n = d.lhs,
                .binary => n = d.rhs,
                .paren, .call => return c.closer(c.tree.mainToken(n), .l_paren, .r_paren),
                .index => return c.closer(c.tree.mainToken(n), .l_bracket, .r_bracket),
                .ident => {
                    const t = c.tree.mainToken(n);
                    if (d.lhs == d.rhs) return t;
                    return c.closer(t + 1, .template_args_start, .template_args_end);
                },
                else => return c.tree.mainToken(n),
            }
        }
    }

    /// The source of `node`. A parenthesized expression is its inner expression (as in Tint), but an operator expression
    /// that starts with one starts at its parenthesis.
    fn nodeSpan(c: *const Checker, node: Index) source.Span {
        var n = node;
        while (c.tree.tag(n) == .paren) n = c.tree.data(n).lhs;
        const first = c.tree.tokens[c.startToken(n)];
        const last = c.tree.tokens[c.endToken(n)];
        return .{ .start = first.start, .len = last.start + last.len - first.start };
    }

    fn record(c: *Checker, node: Index, info: Info) Allocator.Error!void {
        c.node_types[node] = info.ty;
        if (info.value) |v| try c.values.put(c.gpa, node, v);
    }

    // ---- conversions ----

    /// Applies the load rule: a reference is read as its store type.
    fn load(c: *Checker, node: Index, info: Info) Allocator.Error!Info {
        if (!c.pool.isRef(info.ty)) return info;
        const ty = c.pool.loaded(info.ty);
        try c.adjusted.put(c.gpa, node, .{ .ty = ty, .value = null });
        return .{ .ty = ty };
    }

    /// Converts the expression `node` (value `info`, loaded) to `target`, to which its type converts automatically. A
    /// constant that does not fit is an error at `node`.
    fn convertTo(c: *Checker, node: Index, info: Info, target: TypeId) Error!Info {
        if (info.ty == target or info.ty == .unknown or target == .unknown) return info;
        var out: Info = .{ .ty = target };
        if (info.value) |v| {
            var ctx: consteval.Ctx = .{ .gpa = c.gpa };
            out.value = consteval.convert(&ctx, &c.pool, v, target) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ConstEval => return c.failSpan(c.nodeSpan(node), ctx.message),
            };
        }
        try c.adjusted.put(c.gpa, node, .{ .ty = target, .value = out.value });
        return out;
    }

    /// `convertTo` the type an abstract expression becomes by default (`i32`, `f32`).
    fn concretize(c: *Checker, node: Index, info: Info) Error!Info {
        return c.convertTo(node, info, try c.pool.concretize(info.ty));
    }

    // ---- type expressions ----

    fn enter(c: *Checker, node: Index) Error!void {
        c.depth += 1;
        if (c.depth > max_depth) return c.failAt(node, "reached the maximum expression nesting depth of {d}", .{max_depth});
    }

    /// The type named by the type expression `node`, which must be complete (`vec3` alone is an error).
    fn typeExpr(c: *Checker, node: Index) Error!TypeId {
        try c.enter(node);
        defer c.depth -= 1;
        if (c.tree.tag(node) != .ident) {
            // A template argument that is a value, not a type: `vec3<1>`.
            const info = try c.expr(node);
            if (info.ty == .unknown) return c.failAt(node, "cannot use value as type", .{});
            return c.failAt(node, "cannot use value of type '{s}' as type", .{try c.typeName(c.pool.loaded(info.ty))});
        }
        const spec = try c.specOf(node);
        const ty = try c.complete(spec) orelse {
            const after = c.endToken(node) + 1;
            return c.failToken(after, "expected '<' for '{s}'", .{spec.base_name});
        };
        c.node_types[node] = ty;
        return ty;
    }

    fn complete(c: *Checker, spec: Spec) Allocator.Error!?TypeId {
        return switch (spec.form) {
            .scalar => |t| t,
            .other => |t| t,
            .missing => null,
            .vec => |v| if (v.elem) |e| try c.pool.vec(v.n, e) else null,
            .mat => |m| if (m.elem) |e| try c.pool.mat(m.cols, m.rows, e) else null,
            .array => |a| if (a.elem) |e| (if (a.count != null or a.runtime) try c.pool.array(e, a.count) else null) else null,
        };
    }

    fn templateArgs(c: *Checker, node: Index) []const u32 {
        const d = c.tree.data(node);
        return c.tree.list(d.lhs, d.rhs);
    }

    /// The type name `node` with its template arguments validated. The result may lack arguments that a constructor infers.
    fn specOf(c: *Checker, node: Index) Error!Spec {
        const name_token = c.tree.mainToken(node);
        const name = c.tree.tokenText(name_token);
        const args = c.templateArgs(node);
        const ref = c.res.refs[node].?;
        const entry_name: []const u8 = switch (ref) {
            .decl => {
                if (args.len != 0) return c.failAt(node, "type '{s}' does not take template arguments", .{name});
                return .{ .form = .{ .other = c.node_types[ref.decl] }, .base_name = name };
            },
            .predeclared => |p| p.entry().name,
        };
        switch (classify(entry_name)) {
            .scalar => |t| {
                if (args.len != 0) return c.failAt(node, "type '{s}' does not take template arguments", .{name});
                return .{ .form = .{ .scalar = t }, .base_name = name };
            },
            .sampler => {
                if (args.len != 0) return c.failAt(node, "type '{s}' does not take template arguments", .{name});
                return .{ .form = .{ .other = .sampler }, .base_name = name };
            },
            .vec_alias => |v| {
                if (args.len != 0) return c.failAt(node, "type '{s}' does not take template arguments", .{name});
                return .{ .form = .{ .vec = .{ .n = v.n, .elem = v.elem } }, .base_name = name };
            },
            .mat_alias => |m| {
                if (args.len != 0) return c.failAt(node, "type '{s}' does not take template arguments", .{name});
                return .{ .form = .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = .f32 } }, .base_name = name };
            },
            .vec_template => |n| {
                if (args.len == 0) return .{ .form = .{ .vec = .{ .n = n, .elem = null } }, .base_name = name };
                if (args.len > 1) return c.failAt(node, "'{s}' requires 1 template arguments", .{name});
                const elem = try c.typeExpr(args[0]);
                if (!c.pool.isScalar(elem)) return c.failAt(node, "vector element type must be 'bool', 'f32', 'f16', 'i32' or 'u32'", .{});
                return .{ .form = .{ .vec = .{ .n = n, .elem = elem } }, .base_name = name };
            },
            .mat_template => |m| {
                if (args.len == 0) return .{ .form = .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = null } }, .base_name = name };
                if (args.len > 1) return c.failAt(node, "'{s}' requires 1 template arguments", .{name});
                const elem = try c.typeExpr(args[0]);
                if (elem != .f32) return c.failAt(node, "matrix element type must be 'f32' or 'f16'", .{});
                return .{ .form = .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = elem } }, .base_name = name };
            },
            .array => {
                if (args.len == 0) return .{ .form = .{ .array = .{ .elem = null, .count = null, .runtime = false } }, .base_name = name };
                if (args.len > 2) return c.failAt(node, "'array' requires at most 2 template arguments", .{});
                const elem = try c.typeExpr(args[0]);
                try c.checkArrayElement(args[0], elem);
                const count: ?u32 = if (args.len == 2) try c.arrayCount(args[1]) else null;
                return .{ .form = .{ .array = .{ .elem = elem, .count = count, .runtime = args.len == 1 } }, .base_name = name };
            },
            .texture_2d => {
                if (args.len == 0) return .{ .form = .missing, .base_name = name };
                if (args.len > 1) return c.failAt(node, "'texture_2d' requires 1 template arguments", .{});
                const sample = try c.typeExpr(args[0]);
                if (sample != .f32 and sample != .i32 and sample != .u32) return c.failAt(node, "texture_2d<type>: type must be f32, i32 or u32", .{});
                return .{ .form = .{ .other = try c.pool.textureSampled(sample) }, .base_name = name };
            },
            .texture_storage_2d => {
                if (args.len != 2) return c.failAt(node, "'texture_storage_2d' requires 2 template arguments", .{});
                const format = c.res.refs[args[0]].?.predeclared;
                const access = accessOf(c.res.refs[args[1]].?.predeclared.entry().name);
                return .{ .form = .{ .other = try c.pool.textureStorage(format, access) }, .base_name = name };
            },
        }
    }

    /// `array<T, ...>`: what `T` may not be.
    fn checkArrayElement(c: *Checker, elem_node: Index, elem: TypeId) Error!void {
        switch (c.pool.get(elem)) {
            .array => |a| if (a.count == null) return c.failAt(elem_node, "an array element type cannot contain a runtime-sized array", .{}),
            .sampler, .texture_sampled, .texture_storage => return c.failAt(elem_node, "{s} cannot be used as an element type of an array", .{try c.typeName(elem)}),
            else => {},
        }
    }

    /// The count of `array<T, count>`: a constant `i32` or `u32` expression greater than zero.
    fn arrayCount(c: *Checker, node: Index) Error!u32 {
        var info = try c.constExpr(node);
        if (info.ty == .unknown) return c.failSpan(c.nodeSpan(node), try diag.unsupportedMessage(c.gpa, "user function call in an array count"));
        info = try c.concretize(node, info);
        if (info.ty != .i32 and info.ty != .u32) {
            return c.failAt(node, "array count must evaluate to an integer expression, but is type '{s}'", .{try c.typeName(info.ty)});
        }
        const v = info.value orelse return c.failAt(node, "array count must evaluate to a constant integer expression or override variable", .{});
        const n: i64 = switch (v) {
            .i32 => |x| x,
            else => v.u32,
        };
        if (n <= 0) return c.failAt(node, "array count ({d}) must be greater than 0", .{n});
        return @intCast(n);
    }

    // ---- expressions ----

    /// Types the expression `node` and records the result. The type may be a `ref` and an abstract numeric type.
    fn expr(c: *Checker, node: Index) Error!Info {
        try c.enter(node);
        defer c.depth -= 1;
        const info = try c.exprInner(node);
        try c.record(node, info);
        return info;
    }

    /// `expr` for an expression that must be a constant: a call naga cannot fold inside it is an error.
    fn constExpr(c: *Checker, node: Index) Error!Info {
        const outer = c.naga_gap;
        c.naga_gap = null;
        const info = try c.expr(node);
        if (c.naga_gap) |gap| return c.nagaGapError(gap);
        c.naga_gap = outer;
        return info;
    }

    fn nagaGapError(c: *Checker, call_node: Index) Error {
        const name = c.tree.tokenText(c.tree.mainToken(c.tree.data(call_node).lhs));
        return c.failAt(call_node, "built-in function '{s}' is not supported in a const-expression", .{name});
    }

    fn exprInner(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        switch (c.tree.tag(node)) {
            .int_literal, .float_literal => {
                const v = c.literals.values.get(node).?;
                return .{ .ty = switch (v) {
                    .abstract_int => .abstract_int,
                    .abstract_float => .abstract_float,
                    .i32 => .i32,
                    .u32 => .u32,
                    else => .f32,
                }, .value = v };
            },
            .bool_literal => return .{ .ty = .bool, .value = .{ .bool = c.tree.tokenTag(c.tree.mainToken(node)) == .kw_true } },
            .ident => return c.identifier(node),
            .paren => return c.expr(d.lhs),
            .unary => return c.unaryExpr(node),
            .binary => return c.binaryChain(node),
            .member => return c.memberExpr(node),
            .index => return c.indexExpr(node),
            else => return c.callExpr(node), // the parser puts only expressions where `expr` is called
        }
    }

    fn identifier(c: *Checker, node: Index) Error!Info {
        const decl = c.res.refs[node].?.decl;
        if (c.templateArgs(node).len != 0) return c.failAt(node, "variable '{s}' does not take template arguments", .{c.tree.tokenText(c.tree.mainToken(node))});
        const ty = c.node_types[decl];
        if (ty == .invalid) return unknown;
        return .{ .ty = ty, .value = c.values.get(decl) };
    }

    fn unaryExpr(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        const op_token = c.tree.mainToken(node);
        switch (c.tree.tokenTag(op_token)) {
            .amp => return c.addressOf(node),
            .star => {
                const operand = try c.expr(d.lhs);
                if (operand.ty == .unknown) return unknown;
                if (c.pool.get(operand.ty) != .ptr) {
                    return c.failAt(d.lhs, "cannot dereference expression of type '{s}'", .{try c.typeName(c.pool.loaded(operand.ty))});
                }
                const p = c.pool.get(operand.ty).ptr;
                return .{ .ty = try c.pool.ref(p.space, p.store, p.access) };
            },
            else => {},
        }
        const op: builtins.UnaryOp = switch (c.tree.tokenTag(op_token)) {
            .minus => .neg,
            .bang => .not,
            else => .complement,
        };
        const operand = try c.load(d.lhs, try c.expr(d.lhs));
        if (operand.ty == .unknown) return unknown;
        const resolution = builtins.resolveUnary(&c.pool, op, operand.ty) orelse
            return c.failAt(node, "no matching overload for 'operator {s} ({s})'", .{ op.symbol(), try c.typeName(operand.ty) });
        var out: Info = .{ .ty = resolution.result };
        if (operand.value) |v| {
            var ctx: consteval.Ctx = .{ .gpa = c.gpa };
            out.value = try consteval.unary(&ctx, op, v);
        }
        return out;
    }

    fn addressOf(c: *Checker, node: Index) Error!Info {
        const operand_node = c.tree.data(node).lhs;
        const operand = try c.expr(operand_node);
        if (operand.ty == .unknown) return unknown;
        if (c.pool.get(operand.ty) != .ref) {
            var inner = operand_node;
            while (c.tree.tag(inner) == .paren) inner = c.tree.data(inner).lhs;
            if (c.tree.tag(inner) == .ident) switch (c.res.refs[inner].?) {
                .decl => |dn| if (c.tree.tag(dn) == .let_decl or c.tree.tag(dn) == .const_decl) {
                    const word = if (c.tree.tag(dn) == .let_decl) "let" else "const";
                    return c.failAt(operand_node, "cannot take the address of '{s} {s}'", .{ word, c.tree.tokenText(c.nameToken(dn)) });
                },
                .predeclared => {},
            };
            return c.failAt(operand_node, "cannot take the address of value of type '{s}'", .{try c.typeName(operand.ty)});
        }
        var inner = operand_node;
        while (c.tree.tag(inner) == .paren) inner = c.tree.data(inner).lhs;
        const t = c.tree.tag(inner);
        if (t == .member or t == .index) {
            const base_ty = c.pool.loaded(c.node_types[c.tree.data(inner).lhs]);
            const base_store = if (c.pool.get(base_ty) == .ptr) c.pool.get(base_ty).ptr.store else base_ty;
            if (c.pool.get(base_store) == .vec) return c.failAt(operand_node, "cannot take the address of a vector component", .{});
        }
        const r = c.pool.get(operand.ty).ref;
        return .{ .ty = try c.pool.ptr(r.space, r.store, r.access) };
    }

    /// The name token of a `const` or `let` declaration.
    fn nameToken(c: *const Checker, decl: Index) u32 {
        return c.tree.extraData(ast.ValueDecl, c.tree.data(decl).lhs).name_token;
    }

    /// A left-leaning chain `a + b + c ...` is walked with a loop, so its length does not use stack.
    fn binaryChain(c: *Checker, top: Index) Error!Info {
        var spine: std.ArrayList(Index) = .empty;
        defer spine.deinit(c.gpa);
        var n = top;
        while (c.tree.tag(n) == .binary) {
            try spine.append(c.gpa, n);
            n = c.tree.data(n).lhs;
        }
        var lhs = try c.expr(n);
        var i = spine.items.len;
        while (i > 0) {
            i -= 1;
            const node = spine.items[i];
            lhs = try c.binaryStep(node, lhs);
            if (i > 0) try c.record(node, lhs);
        }
        return lhs;
    }

    fn binaryOp(c: *const Checker, node: Index) builtins.BinaryOp {
        return switch (c.tree.tokenTag(c.tree.mainToken(node))) {
            .plus => .add,
            .minus => .sub,
            .star => .mul,
            .slash => .div,
            .percent => .rem,
            .amp => .bit_and,
            .pipe => .bit_or,
            .caret => .bit_xor,
            .lt_lt => .shl,
            .gt_gt => .shr,
            .eq_eq => .eq,
            .bang_eq => .ne,
            .lt => .lt,
            .lt_eq => .le,
            .gt => .gt,
            .gt_eq => .ge,
            .amp_amp => .log_and,
            else => .log_or, // pipe_pipe
        };
    }

    fn binaryStep(c: *Checker, node: Index, lhs_info: Info) Error!Info {
        const d = c.tree.data(node);
        const op = c.binaryOp(node);
        const l = try c.load(d.lhs, lhs_info);
        const r = try c.load(d.rhs, try c.expr(d.rhs));
        if (l.ty == .unknown or r.ty == .unknown) return unknown;
        const resolution = (try builtins.resolveBinary(&c.pool, op, l.ty, r.ty)) orelse
            return c.failAt(node, "no matching overload for 'operator {s} ({s}, {s})'", .{ op.symbol(), try c.typeName(l.ty), try c.typeName(r.ty) });
        if ((op == .div or op == .rem) and r.value != null and consteval.hasIntegerZero(r.value.?)) {
            return c.failAt(node, "integer division by zero is invalid", .{});
        }
        const l2 = try c.convertTo(d.lhs, l, resolution.lhs);
        const r2 = try c.convertTo(d.rhs, r, resolution.rhs);
        var out: Info = .{ .ty = resolution.result };
        if (l2.value != null and r2.value != null) {
            if (c.module_scope and (op == .bit_and or op == .bit_or) and c.pool.scalarOf(resolution.lhs).? == .bool) {
                return c.failAt(node, "operator {s} is not supported on bool constants at module scope", .{op.symbol()});
            }
            var ctx: consteval.Ctx = .{ .gpa = c.gpa };
            out.value = consteval.binary(&ctx, op, resolution.shape, l2.value.?, r2.value.?) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ConstEval => return c.failAt(node, "{s}", .{ctx.message}),
            };
        }
        return out;
    }

    fn memberExpr(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        const base = try c.expr(d.lhs);
        if (base.ty == .unknown) return unknown;
        const ind = c.indirection(base.ty);
        const store = ind.store;
        const name_token = c.tree.mainToken(node);
        const name = c.tree.tokenText(name_token);
        switch (c.pool.get(store)) {
            .@"struct" => {
                const members = c.pool.structInfo(store).members;
                for (members, 0..) |m, i| {
                    if (!std.mem.eql(u8, m.name, name)) continue;
                    return .{ .ty = try c.derived(ind, m.type), .value = if (base.value) |v| v.at(@intCast(i)) else null };
                }
                return c.failAt(node, "struct member {s} not found", .{name});
            },
            .vec => |v| return c.swizzle(node, base, ind, v.n, v.elem),
            else => return c.failAt(node, "cannot index into expression of type '{s}'", .{try c.typeName(store)}),
        }
    }

    /// The store type of `ty` seen through a reference or pointer, and the reference's space and access if it has them.
    const Indirect = struct { store: TypeId, via: ?types.Indirection };

    fn indirection(c: *const Checker, ty: TypeId) Indirect {
        return switch (c.pool.get(ty)) {
            .ref => |r| .{ .store = r.store, .via = r },
            .ptr => |p| .{ .store = p.store, .via = p },
            else => .{ .store = ty, .via = null },
        };
    }

    /// The type of a part of a value of type `via.store`: a reference with the same space and access if the whole was reached
    /// through one, else the part's type.
    fn derived(c: *Checker, ind: Indirect, part: TypeId) Allocator.Error!TypeId {
        if (ind.via) |v| return c.pool.ref(v.space, part, v.access);
        return part;
    }

    fn swizzle(c: *Checker, node: Index, base: Info, ind: Indirect, n: u8, elem: TypeId) Error!Info {
        const name_token = c.tree.mainToken(node);
        const name = c.tree.tokenText(name_token);
        const token = c.tree.tokens[name_token];
        var picks: [4]u8 = undefined;
        var used_xyzw = false;
        var used_rgba = false;
        for (name, 0..) |ch, i| {
            const pick: u8 = switch (ch) {
                'x', 'r' => 0,
                'y', 'g' => 1,
                'z', 'b' => 2,
                'w', 'a' => 3,
                else => return c.failSpan(.{ .start = token.start + @as(u32, @intCast(i)), .len = 1 }, "invalid vector swizzle character"),
            };
            if (pick >= n) return c.failSpan(token.span(), "invalid vector swizzle member");
            if (i < picks.len) picks[i] = pick;
            if (ch == 'x' or ch == 'y' or ch == 'z' or ch == 'w') used_xyzw = true else used_rgba = true;
        }
        if (name.len > 4) return c.failSpan(token.span(), "invalid vector swizzle size");
        if (used_xyzw and used_rgba) return c.failSpan(token.span(), "invalid mixing of vector swizzle characters rgba with xyzw");
        const len: u8 = @intCast(name.len);
        const whole = if (len == 1) elem else try c.pool.vec(len, elem);
        var out: Info = .{ .ty = if (len == 1) try c.derived(ind, elem) else whole };
        if (base.value) |v| {
            if (len == 1) {
                out.value = v.at(picks[0]);
            } else {
                const items = try c.gpa.alloc(Value, len);
                for (items, picks[0..len]) |*it, p| it.* = v.at(p);
                out.value = .{ .composite = items };
            }
        }
        return out;
    }

    fn indexExpr(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        const base = try c.expr(d.lhs);
        const index_info = try c.expr(d.rhs);
        if (base.ty == .unknown or index_info.ty == .unknown) return unknown;
        const ind = c.indirection(base.ty);
        var element: TypeId = undefined;
        var count: ?u32 = null;
        switch (c.pool.get(ind.store)) {
            .array => |a| {
                element = a.elem;
                count = a.count;
            },
            .vec => |v| {
                element = v.elem;
                count = v.n;
            },
            .mat => |m| {
                element = try c.pool.vec(m.rows, m.elem);
                count = m.cols;
            },
            else => return c.failAt(node, "cannot index type '{s}'", .{try c.typeName(ind.store)}),
        }
        var idx = try c.load(d.rhs, index_info);
        idx = try c.concretize(d.rhs, idx);
        if (idx.ty != .i32 and idx.ty != .u32) {
            return c.failAt(d.rhs, "index must be of type 'i32' or 'u32', found: '{s}'", .{try c.typeName(idx.ty)});
        }
        var position: ?u32 = null;
        if (idx.value) |v| {
            const at: i64 = switch (v) {
                .i32 => |x| x,
                else => v.u32,
            };
            if (count) |n| {
                if (at < 0 or at >= n) return c.failAt(d.rhs, "index {d} out of bounds [0..{d}]", .{ at, n - 1 });
            }
            position = @intCast(at);
        }
        var out: Info = .{ .ty = try c.derived(ind, element) };
        if (base.value != null and position != null) out.value = base.value.?.at(position.?);
        return out;
    }

    // ---- calls ----

    fn callExpr(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        const callee = d.lhs;
        const arg_nodes = c.tree.rangeAt(d.rhs);
        if (c.res.refs[callee].? == .decl and c.tree.tag(c.res.refs[callee].?.decl) == .fn_decl and c.templateArgs(callee).len != 0) {
            return c.failAt(callee, "function '{s}' does not take template arguments", .{c.tree.tokenText(c.tree.mainToken(callee))});
        }
        const args = try c.gpa.alloc(Info, arg_nodes.len);
        const gaps = try c.gpa.alloc(?Index, arg_nodes.len);
        var any_unknown = false;
        for (arg_nodes, args, gaps) |a, *out, *gap| {
            const outer = c.naga_gap;
            c.naga_gap = null;
            out.* = try c.load(a, try c.expr(a));
            gap.* = c.naga_gap;
            c.naga_gap = outer orelse gap.*;
            if (out.ty == .unknown) any_unknown = true;
        }
        switch (c.res.refs[callee].?) {
            .predeclared => |p| if (p.entry().kind == .function) {
                if (any_unknown) return unknown;
                const f = builtins.Fn.byName(p.entry().name).?;
                if (c.templateArgs(callee).len != 0) {
                    const written = c.tree.tokens[c.startToken(callee)];
                    const close = c.tree.tokens[c.endToken(callee)];
                    return c.failAt(node, "no matching call to '{s}({s})'", .{ c.tree.text[written.start .. close.start + close.len], try c.argList(args) });
                }
                return c.builtinCall(node, f, arg_nodes, args, gaps);
            },
            .decl => {},
        }
        const is_type = switch (c.res.refs[callee].?) {
            .decl => |dn| c.tree.tag(dn) == .struct_decl,
            .predeclared => |p| p.entry().kind == .type,
        };
        if (!is_type) return unknown;
        const spec = try c.specOf(callee);
        const target: builtins.Target = switch (spec.form) {
            .scalar => |t| .{ .scalar = t },
            .vec => |v| .{ .vec = .{ .n = v.n, .elem = v.elem } },
            .mat => |m| .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = m.elem } },
            .array => |a| .{ .array = .{ .elem = a.elem, .count = a.count, .runtime = a.runtime } },
            .other => |t| if (c.pool.get(t) == .@"struct") .{ .@"struct" = t } else return c.failAt(node, "type is not constructible", .{}),
            .missing => return c.failToken(c.endToken(callee) + 1, "expected '<' for '{s}'", .{spec.base_name}),
        };
        if (any_unknown) return .{ .ty = try c.complete(spec) orelse .unknown };
        const arg_types = try c.gpa.alloc(TypeId, args.len);
        for (args, arg_types) |a, *t| t.* = a.ty;
        const resolved = try builtins.resolveConstructor(&c.pool, target, arg_types);
        const ok = switch (resolved) {
            .ok => |o| o,
            .fail => |f| return c.constructorFailure(node, spec, f, arg_nodes, args),
        };
        // Arguments convert to the element, member or component type (an explicit conversion does it itself).
        const values = try c.gpa.alloc(Value, args.len);
        var all_const = true;
        for (arg_nodes, args, values, 0..) |a, info, *out, i| {
            var converted = info;
            if (ok.kind != .convert and ok.kind != .zero) {
                const want = switch (ok.kind) {
                    .members => c.pool.structInfo(ok.result).members[i].type,
                    .elements => ok.element,
                    else => if (c.pool.get(info.ty) == .vec) try c.pool.vec(c.pool.get(info.ty).vec.n, ok.element) else ok.element,
                };
                converted = try c.convertTo(a, info, want);
            }
            if (converted.value) |v| out.* = v else all_const = false;
        }
        var out: Info = .{ .ty = ok.result };
        if (all_const) {
            var ctx: consteval.Ctx = .{ .gpa = c.gpa };
            out.value = consteval.construct(&ctx, &c.pool, ok, values) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ConstEval => return c.failSpan(c.nodeSpan(if (ok.kind == .convert) node else arg_nodes[ctx.arg]), ctx.message),
            };
        }
        return out;
    }

    /// A call of a built-in function: resolves the overload, converts the arguments, checks the texture offset and
    /// evaluates the call when all its arguments are constants. `gaps` holds, per argument, a call inside it that naga
    /// cannot fold.
    fn builtinCall(c: *Checker, node: Index, f: builtins.Fn, arg_nodes: []const u32, args: []const Info, gaps: []const ?Index) Error!Info {
        const arg_types = try c.gpa.alloc(TypeId, args.len);
        for (args, arg_types) |a, *t| t.* = a.ty;
        var resolved = try builtins.resolveCall(&c.pool, f, arg_types) orelse
            return c.failAt(node, "no matching call to '{s}({s})'", .{ f.text(), try c.argList(args) });
        if (f == .select and args[2].value == null and c.pool.isAbstract(resolved.result.?)) {
            // The selected values are only constants if the condition is: otherwise they become concrete.
            const concrete = try c.pool.concretize(resolved.result.?);
            resolved.result = concrete;
            resolved.params[0] = concrete;
            resolved.params[1] = concrete;
        }
        const is_stmt = c.stmt_call == node;
        if (resolved.result == null and !is_stmt) return c.failAt(node, "builtin function '{s}' does not return a value", .{f.text()});
        if (resolved.result != null and f.mustUse() and is_stmt) return c.failAt(node, "ignoring return value of builtin '{s}'", .{f.text()});
        const params = resolved.paramTypes();
        const converted = try c.gpa.alloc(Info, args.len);
        for (arg_nodes, args, params, converted) |a, info, want, *out| out.* = try c.convertTo(a, info, want);
        if (f == .textureSample or f == .textureSampleLevel) {
            const offset_at: usize = if (f == .textureSample) 3 else 4;
            if (args.len > offset_at) try c.checkOffset(f, arg_nodes[offset_at], converted[offset_at], gaps[offset_at]);
        }
        var out: Info = .{ .ty = resolved.result orelse .invalid };
        if (!f.isConst()) return out;
        const values = try c.gpa.alloc(Value, args.len);
        for (converted, values) |info, *v| v.* = info.value orelse return out;
        var ctx: consteval.Ctx = .{ .gpa = c.gpa };
        out.value = consteval.call(&ctx, f, values) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ConstEval => return c.failSpan(c.nodeSpan(node), ctx.message),
        };
        if (f.nagaCannotFold()) {
            // naga cannot concretize the abstract result of `mix` and `smoothstep` at runtime, but it can that of `reflect`.
            if (f != .reflect and c.pool.isAbstract(out.ty)) return c.nagaGapError(node);
            if (c.naga_gap == null) c.naga_gap = node;
        }
        return out;
    }

    /// The `offset` argument of a texture sample: a constant `vec2<i32>` with every component in [-8, 7].
    fn checkOffset(c: *Checker, f: builtins.Fn, node: Index, offset: Info, gap: ?Index) Error!void {
        const v = offset.value orelse
            return c.failAt(node, "the 'offset' argument of '{s}' must be a const-expression", .{f.text()});
        if (gap) |g| return c.nagaGapError(g);
        for (0..v.count()) |i| {
            const x = v.at(@intCast(i)).i32;
            if (x < -8 or x > 7) {
                return c.failAt(node, "each component of the offset argument must be at least -8 and at most 7. offset component {d} is {d}", .{ i, x });
            }
        }
    }

    fn argList(c: *Checker, args: []const Info) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (args, 0..) |a, i| {
            if (i != 0) try out.appendSlice(c.gpa, ", ");
            try out.appendSlice(c.gpa, try c.typeName(a.ty));
        }
        return out.items;
    }

    fn noConstructor(c: *Checker, node: Index, spec: Spec, args: []const Info) Error {
        const name = if (try c.complete(spec)) |t| try c.typeName(t) else spec.base_name;
        return c.failAt(node, "no matching constructor for '{s}({s})'", .{ name, try c.argList(args) });
    }

    fn constructorFailure(c: *Checker, node: Index, spec: Spec, f: builtins.Failure, arg_nodes: []const u32, args: []const Info) Error {
        const target = (try c.complete(spec)) orelse .invalid;
        switch (f) {
            .no_match => return c.noConstructor(node, spec, args),
            .array_too_few => |found| return c.failAt(node, "array constructor has too few elements: expected {d}, found {d}", .{ c.pool.get(target).array.count.?, found }),
            .array_too_many => |found| return c.failAt(node, "array constructor has too many elements: expected {d}, found {d}", .{ c.pool.get(target).array.count.?, found }),
            .array_element => |i| return c.failAt(arg_nodes[i], "'{s}' cannot be used to construct an array of '{s}'", .{ try c.typeName(args[i].ty), try c.typeName(c.pool.get(target).array.elem) }),
            .array_infer => return c.failAt(node, "cannot infer common array element type from constructor arguments", .{}),
            .array_runtime => return c.failAt(node, "cannot construct a runtime-sized array", .{}),
            .struct_too_few => |found| return c.failAt(node, "structure constructor has too few inputs: expected {d}, found {d}", .{ c.pool.structInfo(target).members.len, found }),
            .struct_too_many => |found| return c.failAt(node, "structure constructor has too many inputs: expected {d}, found {d}", .{ c.pool.structInfo(target).members.len, found }),
            .struct_convert => |i| return c.failAt(arg_nodes[i], "cannot convert value of type '{s}' to type '{s}'", .{ try c.typeName(args[i].ty), try c.typeName(c.pool.structInfo(target).members[i].type) }),
            .struct_mismatch => |i| return c.failAt(arg_nodes[i], "type in structure constructor does not match struct member type: expected '{s}', found '{s}'", .{ try c.typeName(c.pool.structInfo(target).members[i].type), try c.typeName(args[i].ty) }),
        }
    }

    // ---- declarations ----

    /// Where Tint points for a declaration: the keyword at module scope and for a local `var`, the name for a local `let` or `const`.
    fn declSpan(c: *const Checker, node: Index) source.Span {
        const named = !c.module_scope and (c.tree.tag(node) == .let_decl or c.tree.tag(node) == .const_decl);
        return c.tree.tokens[if (named) c.nameToken(node) else c.tree.mainToken(node)].span();
    }

    /// The first expression, children before parents and left to right, that is not a constant: where Tint reports a
    /// non-constant `const` initializer.
    fn firstRuntime(c: *Checker, root: Index) Allocator.Error!Index {
        const Item = struct { node: Index, visited: bool };
        var stack: std.ArrayList(Item) = .empty;
        try stack.append(c.gpa, .{ .node = root, .visited = false });
        // The root is the last node visited, and it has no value, so the loop returns before the stack runs out.
        while (true) {
            const item = stack.pop().?;
            if (item.visited) {
                if (!c.values.contains(item.node)) return item.node;
                continue;
            }
            try stack.append(c.gpa, .{ .node = item.node, .visited = true });
            const d = c.tree.data(item.node);
            switch (c.tree.tag(item.node)) {
                .binary, .index => {
                    try stack.append(c.gpa, .{ .node = d.rhs, .visited = false });
                    try stack.append(c.gpa, .{ .node = d.lhs, .visited = false });
                },
                .unary, .paren, .member => try stack.append(c.gpa, .{ .node = d.lhs, .visited = false }),
                .call => {
                    const args = c.tree.rangeAt(d.rhs);
                    var i = args.len;
                    while (i > 0) : (i -= 1) try stack.append(c.gpa, .{ .node = args[i - 1], .visited = false });
                },
                else => {}, // a literal or a name
            }
        }
    }

    /// Converts the initializer of a declaration to the declared type, or to its own (concretized, for `let` and `var`).
    fn initialize(c: *Checker, decl: Index, word: []const u8, declared: ?TypeId, init_node: Index) Error!Info {
        const const_required = std.mem.eql(u8, word, "const") or (c.module_scope and std.mem.eql(u8, word, "var"));
        const init = try c.load(init_node, if (const_required) try c.constExpr(init_node) else try c.expr(init_node));
        if (std.mem.eql(u8, word, "const") and init.value == null and init.ty != .unknown) {
            return c.failAt(try c.firstRuntime(init_node), "const initializer requires a const-expression, but expression is a runtime-expression", .{});
        }
        const target = declared orelse if (std.mem.eql(u8, word, "const")) init.ty else try c.pool.concretize(init.ty);
        if (init.ty == .unknown or target == .unknown) return .{ .ty = if (declared != null) target else .unknown };
        if (c.pool.conversionRank(init.ty, target) == null) {
            if (c.pool.isAbstract(init.ty)) {
                return c.failAt(init_node, "cannot convert value of type '{s}' to type '{s}'", .{ try c.typeName(init.ty), try c.typeName(target) });
            }
            const message = try std.fmt.allocPrint(c.gpa, "cannot initialize '{s}' of type '{s}' with value of type '{s}'", .{ word, try c.typeName(target), try c.typeName(init.ty) });
            return c.failSpan(c.declSpan(decl), message);
        }
        return c.convertTo(init_node, init, target);
    }

    fn valueDecl(c: *Checker, node: Index, word: []const u8) Error!void {
        const v = c.tree.extraData(ast.ValueDecl, c.tree.data(node).lhs);
        try c.attributes(v.attrs_start, v.attrs_end);
        const declared: ?TypeId = if (v.type != ast.none) try c.typeExpr(v.type) else null;
        const result = try c.initialize(node, word, declared, v.init);
        c.node_types[node] = result.ty;
        if (result.value) |val| if (std.mem.eql(u8, word, "const")) try c.values.put(c.gpa, node, val);
    }

    fn variable(c: *Checker, node: Index) Error!void {
        const v = c.tree.extraData(ast.VarDecl, c.tree.data(node).lhs);
        try c.attributes(v.attrs_start, v.attrs_end);
        const tmpl = c.tree.list(v.tmpl_start, v.tmpl_end);
        const declared: ?TypeId = if (v.type != ast.none) try c.typeExpr(v.type) else null;
        var ty: TypeId = declared orelse .unknown;
        if (v.init != ast.none) ty = (try c.initialize(node, "var", declared, v.init)).ty;
        var space: types.AddressSpace = if (c.module_scope) .private else .function;
        if (tmpl.len > 0) space = spaceOf(c.res.refs[tmpl[0]].?.predeclared.entry().name);
        switch (c.pool.get(ty)) {
            .sampler, .texture_sampled, .texture_storage => space = .handle,
            else => {},
        }
        var access: types.Access = switch (space) {
            .storage, .uniform, .handle => .read,
            else => .read_write,
        };
        if (tmpl.len > 1) access = accessOf(c.res.refs[tmpl[1]].?.predeclared.entry().name);
        if (c.pool.get(ty) == .texture_storage) access = c.pool.get(ty).texture_storage.access;
        c.node_types[node] = if (ty == .unknown) ty else try c.pool.ref(space, ty, access);
    }

    fn attributes(c: *Checker, start: u32, end: u32) Error!void {
        for (c.tree.list(start, end)) |a| {
            if (c.tree.tag(a) != .attr_args) continue;
            const name = c.tree.tokenText(c.tree.mainToken(a));
            if (std.mem.eql(u8, name, "builtin") or std.mem.eql(u8, name, "interpolate")) continue;
            const d = c.tree.data(a);
            for (c.tree.list(d.lhs, d.rhs)) |arg| _ = try c.constExpr(arg);
        }
    }

    fn structDecl(c: *Checker, node: Index) Error!void {
        const d = c.tree.data(node);
        const name = c.tree.tokenText(d.lhs);
        const nodes = c.tree.rangeAt(d.rhs);
        var members: std.ArrayList(types.Member) = .empty;
        for (nodes, 0..) |m, i| {
            const md = c.tree.data(m);
            const ma = c.tree.extraData(ast.Range, md.rhs);
            try c.attributes(ma.start, ma.end);
            const member_name = c.tree.tokenText(c.tree.mainToken(m));
            for (members.items) |prev| {
                if (std.mem.eql(u8, prev.name, member_name)) return c.failToken(c.tree.mainToken(m), "redefinition of '{s}'", .{member_name});
            }
            const ty = try c.typeExpr(md.lhs);
            switch (c.pool.get(ty)) {
                .array => |a| if (a.count == null and i + 1 != nodes.len) {
                    return c.failToken(c.tree.mainToken(m), "runtime arrays may only appear as the last member of a struct", .{});
                },
                .sampler, .texture_sampled, .texture_storage => return c.failToken(c.tree.mainToken(m), "{s} cannot be used as the type of a structure member", .{try c.typeName(ty)}),
                else => {},
            }
            c.node_types[m] = ty;
            try members.append(c.gpa, .{ .name = member_name, .type = ty });
        }
        if (members.items.len == 0) return c.failToken(d.lhs, "structures must have at least one member", .{});
        c.node_types[node] = try c.pool.addStruct(node, name, members.items);
    }

    fn function(c: *Checker, node: Index) Error!void {
        const f = c.tree.extraData(ast.FnDecl, c.tree.data(node).lhs);
        try c.attributes(f.attrs_start, f.attrs_end);
        for (c.tree.list(f.params_start, f.params_end)) |p| {
            const pd = c.tree.data(p);
            const pa = c.tree.extraData(ast.Range, pd.rhs);
            try c.attributes(pa.start, pa.end);
            c.node_types[p] = try c.typeExpr(pd.lhs);
        }
        try c.attributes(f.ret_attrs_start, f.ret_attrs_end);
        if (f.ret_type != ast.none) c.node_types[node] = try c.typeExpr(f.ret_type);
        try c.block(f.body);
    }

    // ---- statements ----

    fn block(c: *Checker, node: Index) Error!void {
        const b = c.tree.extraData(ast.Block, c.tree.data(node).lhs);
        try c.attributes(b.attrs_start, b.attrs_end);
        try c.statements(b.stmts_start, b.stmts_end);
    }

    fn statements(c: *Checker, start: u32, end: u32) Error!void {
        for (c.tree.list(start, end)) |s| try c.statement(s);
    }

    /// Types the expressions of a statement. The statement's own rules are not checked here.
    fn statement(c: *Checker, node: Index) Error!void {
        const d = c.tree.data(node);
        switch (c.tree.tag(node)) {
            .block => try c.block(node),
            .var_decl => try c.variable(node),
            .let_decl => try c.valueDecl(node, "let"),
            .const_decl => try c.valueDecl(node, "const"),
            .return_stmt => if (d.lhs != ast.none) {
                _ = try c.expr(d.lhs);
            },
            .if_stmt => {
                const s = c.tree.extraData(ast.If, d.lhs);
                try c.attributes(s.attrs_start, s.attrs_end);
                _ = try c.expr(s.cond);
                try c.block(s.then);
                if (s.otherwise != ast.none) try c.statement(s.otherwise);
            },
            .for_stmt => {
                const s = c.tree.extraData(ast.For, d.lhs);
                try c.attributes(s.attrs_start, s.attrs_end);
                if (s.init != ast.none) try c.statement(s.init);
                if (s.cond != ast.none) _ = try c.expr(s.cond);
                if (s.update != ast.none) try c.statement(s.update);
                try c.block(s.body);
            },
            .while_stmt => {
                const s = c.tree.extraData(ast.While, d.lhs);
                try c.attributes(s.attrs_start, s.attrs_end);
                _ = try c.expr(s.cond);
                try c.block(s.body);
            },
            .loop_stmt => {
                const s = c.tree.extraData(ast.Loop, d.lhs);
                try c.attributes(s.attrs_start, s.attrs_end);
                try c.attributes(s.body_attrs_start, s.body_attrs_end);
                try c.statements(s.stmts_start, s.stmts_end);
                if (s.continuing != ast.none) {
                    const cont = c.tree.extraData(ast.Continuing, c.tree.data(s.continuing).lhs);
                    try c.attributes(cont.attrs_start, cont.attrs_end);
                    try c.statements(cont.stmts_start, cont.stmts_end);
                    if (cont.break_if != ast.none) _ = try c.expr(cont.break_if);
                }
            },
            .switch_stmt => {
                const s = c.tree.extraData(ast.Switch, d.lhs);
                try c.attributes(s.attrs_start, s.attrs_end);
                _ = try c.expr(s.selector);
                try c.attributes(s.body_attrs_start, s.body_attrs_end);
                for (c.tree.list(s.clauses_start, s.clauses_end)) |clause| {
                    const cd = c.tree.data(clause);
                    if (c.tree.tag(clause) == .case_clause) {
                        for (c.tree.rangeAt(cd.lhs)) |sel| {
                            if (c.tree.tag(sel) != .default_selector) _ = try c.expr(sel);
                        }
                    }
                    try c.block(cd.rhs);
                }
            },
            .assign => {
                _ = try c.expr(d.lhs);
                _ = try c.expr(d.rhs);
            },
            .call_stmt => {
                c.stmt_call = d.lhs;
                _ = try c.expr(d.lhs);
            },
            .phony_assign, .increment, .decrement => _ = try c.expr(d.lhs),
            else => {}, // break, continue, discard, empty
        }
    }

    fn run(c: *Checker) Error!void {
        for (c.res.order) |node| {
            c.module_scope = true;
            switch (c.tree.tag(node)) {
                .struct_decl => try c.structDecl(node),
                .var_decl => try c.variable(node),
                .const_decl => try c.valueDecl(node, "const"),
                else => {
                    c.module_scope = false;
                    try c.function(node);
                },
            }
        }
    }
};

/// The address space `name` (the resolver only lets address space names through).
fn spaceOf(name: []const u8) types.AddressSpace {
    return std.meta.stringToEnum(types.AddressSpace, name).?;
}

/// The access mode `name` (the resolver only lets access mode names through).
fn accessOf(name: []const u8) types.Access {
    return std.meta.stringToEnum(types.Access, name).?;
}

/// Types the module `tree`, whose names `res` resolved without error and whose literals `literals` read. Stops at the first error.
pub fn check(gpa: Allocator, tree: ast.Ast, res: resolve.Resolution, literals: Literals) Allocator.Error!Checked {
    const node_types = try gpa.alloc(TypeId, tree.nodes.len);
    @memset(node_types, .invalid);
    var c: Checker = .{ .gpa = gpa, .tree = tree, .res = res, .literals = literals, .pool = try types.Pool.init(gpa), .node_types = node_types };
    c.run() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Failed => {},
    };
    return .{ .pool = c.pool, .node_types = node_types, .values = c.values, .adjusted = c.adjusted, .diagnostic = c.failure };
}

const parser = @import("parser.zig");

/// Types `text` (which must parse and resolve) with `gpa`.
fn checkWith(gpa: Allocator, parse_arena: Allocator, text: []const u8) !Checked {
    const parsed = try parser.parse(parse_arena, text);
    try std.testing.expect(parsed.diagnostic == null);
    const lits = try scanLiterals(parse_arena, parsed.ast);
    try std.testing.expect(lits.diagnostic == null);
    const res = try resolve.resolve(parse_arena, parsed.ast);
    try std.testing.expect(res.diagnostic == null);
    return check(gpa, parsed.ast, res, lits);
}

test "an allocation failure at any point is reported and nothing leaks" {
    const text =
        \\struct S { a: f32, b: array<vec2i, 2> }
        \\const K = (1 << 4) | 3;
        \\const V = vec3(1, 2.5, 3) * 2 + vec3f(-1);
        \\const M = mat2x2(1, 2, 3, 4) * vec2(1, 1);
        \\const N = -vec2(1.5) + f32(K) + f32(S(1, array(vec2i(), vec2i(1, 2))).b[1].y) + array<f32, K>()[2];
        \\const B = max(vec3f(1), abs(V)) + cross(V, V) + vec3f(dot(V, V), length(V), sqrt(2.0)) + select(V, V, true) + vec3f(pow(2.0, 3.0));
        \\var<private> g: S;
        \\@group(0) @binding(0) var tex: texture_2d<f32>;
        \\@group(0) @binding(1) var smp: sampler;
        \\@group(0) @binding(2) var<storage> rt: array<u32>;
        \\fn f(i: u32, p: mat3x3f) -> f32 {
        \\  let sample = textureSampleLevel(tex, smp, vec2f(0), 1.0, vec2(1, -1)) + vec4f(f32(arrayLength(&rt)));
        \\  var v = vec4f(V, 1);
        \\  let q = &v;
        \\  v.xy = vec2f(1.0);
        \\  let t = p * (*q).xyz + g.a - f32(i % 3u) + f32(!true) + f32(u32(-1i) >> 2u);
        \\  return t + (*q)[i] + f32(g.b[1].x);
        \\}
    ;
    var parse_arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer parse_arena.deinit();
    var fail_at: usize = 0;
    while (true) : (fail_at += 1) {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        var failing: std.testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = fail_at });
        const checked = checkWith(failing.allocator(), parse_arena.allocator(), text) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try std.testing.expect(checked.diagnostic == null);
        break;
    }
    try std.testing.expect(fail_at > 100);
}

test "a long chain of operators does not use stack" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena.allocator(), "const a = 1");
    for (0..5000) |_| try text.appendSlice(arena.allocator(), " + 1");
    try text.appendSlice(arena.allocator(), ";");
    const checked = try checkWith(arena.allocator(), arena.allocator(), text.items);
    try std.testing.expect(checked.diagnostic == null);
}

test "a chain of member accesses deeper than the limit is an error" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena.allocator(), "const a = vec4f(1)");
    for (0..max_depth + 8) |_| try text.appendSlice(arena.allocator(), ".xxxx");
    try text.appendSlice(arena.allocator(), ";");
    const checked = try checkWith(arena.allocator(), arena.allocator(), text.items);
    try std.testing.expectEqualStrings("reached the maximum expression nesting depth of 512", checked.diagnostic.?.message);
}

test "f16 literals are unsupported and the first literal error in the source wins" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const parsed = try parser.parse(gpa, "const a = 1.5h; const b = 3000000000i;");
    const lits = try scanLiterals(gpa, parsed.ast);
    try std.testing.expectEqualStrings("'f16 literal' is not supported by the wgz WGSL front end", lits.diagnostic.?.message);
    const both = try parser.parse(gpa, "const a = 3000000000i; const b = 1e50f; const c = 1.5h;");
    const first = try scanLiterals(gpa, both.ast);
    try std.testing.expectEqual(@as(u32, 10), first.diagnostic.?.span.start);
}

test "a texture constructor without its template is reported after the name" {
    // Tint prints 0:0 for this; no case file can state that position, so the position is checked here.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const checked = try checkWith(arena.allocator(), arena.allocator(), "fn f() { let a = texture_2d(); }");
    const d = checked.diagnostic.?;
    try std.testing.expectEqualStrings("expected '<' for 'texture_2d'", d.message);
    try std.testing.expectEqual(@as(u32, 27), d.span.start);
}

const Parsed = struct { tree: ast.Ast, checked: Checked };

/// Parses, resolves and types `text` with one arena; the tests look nodes up in the tree.
fn checkTree(arena: Allocator, text: []const u8) !Parsed {
    const parsed = try parser.parse(arena, text);
    try std.testing.expect(parsed.diagnostic == null);
    const lits = try scanLiterals(arena, parsed.ast);
    const res = try resolve.resolve(arena, parsed.ast);
    try std.testing.expect(res.diagnostic == null);
    const checked = try check(arena, parsed.ast, res, lits);
    try std.testing.expect(checked.diagnostic == null);
    return .{ .tree = parsed.ast, .checked = checked };
}

/// The `n`-th call node (in node order) whose callee is `name`.
fn callNamed(tree: ast.Ast, name: []const u8, n: usize) Index {
    var seen: usize = 0;
    const found: ?Index = for (tree.nodes.items(.tag), 0..) |tag, i| {
        if (tag != .call) continue;
        const callee: Index = tree.data(@intCast(i)).lhs;
        if (!std.mem.eql(u8, tree.tokenText(tree.mainToken(callee)), name)) continue;
        if (seen == n) break @intCast(i);
        seen += 1;
    } else null;
    return found.?;
}

fn argNode(tree: ast.Ast, call: Index, k: usize) Index {
    return tree.rangeAt(tree.data(call).rhs)[k];
}

test "a built-in call is typed from its overload, its arguments are converted and constants are folded" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkTree(arena.allocator(),
        \\const a = max(1, 2u);
        \\const b = clamp(vec2(5.0, -1.0), vec2f(0), vec2(1));
        \\const c = length(vec2f(3, 4));
        \\fn f(x: u32) { let d = max(x, 3); }
    );
    const ty = p.checked.node_types;
    const max0 = callNamed(p.tree, "max", 0);
    try std.testing.expectEqual(TypeId.u32, ty[max0]);
    try std.testing.expect(p.checked.values.get(max0).?.eql(.{ .u32 = 2 }));
    const one = p.checked.adjusted.get(argNode(p.tree, max0, 0)).?;
    try std.testing.expectEqual(TypeId.u32, one.ty);
    try std.testing.expect(one.value.?.eql(.{ .u32 = 1 }));
    // The argument that already has the parameter type is left alone.
    try std.testing.expect(p.checked.adjusted.get(argNode(p.tree, max0, 1)) == null);

    const clamp0 = callNamed(p.tree, "clamp", 0);
    var pool = p.checked.pool;
    try std.testing.expectEqual(try pool.vec(2, .f32), ty[clamp0]);
    const folded = p.checked.values.get(clamp0).?;
    try std.testing.expect(folded.at(0).eql(.{ .f32 = 1 }) and folded.at(1).eql(.{ .f32 = 0 }));
    try std.testing.expect(p.checked.values.get(callNamed(p.tree, "length", 0)).?.eql(.{ .f32 = 5 }));

    // With a runtime argument the call has a type and no value.
    const max1 = callNamed(p.tree, "max", 1);
    try std.testing.expectEqual(TypeId.u32, ty[max1]);
    try std.testing.expect(!p.checked.values.contains(max1));
}

test "select with abstract values and a runtime condition produces concrete values" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkTree(arena.allocator(),
        \\const k = select(1.5, 2.5, true);
        \\fn f(x: u32) { let a = select(1, 2, x > 1u); }
    );
    try std.testing.expectEqual(TypeId.abstract_float, p.checked.node_types[callNamed(p.tree, "select", 0)]);
    try std.testing.expect(p.checked.values.get(callNamed(p.tree, "select", 0)).?.eql(.{ .abstract_float = 2.5 }));
    const runtime = callNamed(p.tree, "select", 1);
    try std.testing.expectEqual(TypeId.i32, p.checked.node_types[runtime]);
    try std.testing.expect(!p.checked.values.contains(runtime));
    try std.testing.expectEqual(TypeId.i32, p.checked.adjusted.get(argNode(p.tree, runtime, 0)).?.ty);
}

test "texture calls convert their arguments and have the texel type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkTree(arena.allocator(),
        \\@group(0) @binding(0) var t: texture_2d<f32>;
        \\@group(0) @binding(1) var s: sampler;
        \\@group(0) @binding(2) var w: texture_storage_2d<rgba8unorm, write>;
        \\fn f() {
        \\  let a = textureSampleLevel(t, s, vec2f(0), 1, vec2(1, -1));
        \\  textureStore(w, vec2(1, 2), vec4(1));
        \\}
    );
    var pool = p.checked.pool;
    const sample = callNamed(p.tree, "textureSampleLevel", 0);
    try std.testing.expectEqual(try pool.vec(4, .f32), p.checked.node_types[sample]);
    try std.testing.expectEqual(TypeId.f32, p.checked.adjusted.get(argNode(p.tree, sample, 3)).?.ty);
    const offset = p.checked.adjusted.get(argNode(p.tree, sample, 4)).?;
    try std.testing.expectEqual(try pool.vec(2, .i32), offset.ty);
    try std.testing.expect(offset.value.?.at(1).eql(.{ .i32 = -1 }));
    // The load rule gives the handle variables their texture and sampler types.
    try std.testing.expectEqual(try pool.textureSampled(.f32), p.checked.adjusted.get(argNode(p.tree, sample, 0)).?.ty);
    const store = callNamed(p.tree, "textureStore", 0);
    try std.testing.expectEqual(TypeId.invalid, p.checked.node_types[store]);
    try std.testing.expectEqual(try pool.vec(2, .i32), p.checked.adjusted.get(argNode(p.tree, store, 1)).?.ty);
    try std.testing.expectEqual(try pool.vec(4, .f32), p.checked.adjusted.get(argNode(p.tree, store, 2)).?.ty);
}

test "a user function call keeps the unknown type and stays acceptable to built-ins" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkTree(arena.allocator(),
        \\fn g() -> f32 { return 1; }
        \\fn f() { let a = max(g(), 1.0); let b = sin(g()) + 1; }
    );
    try std.testing.expectEqual(TypeId.unknown, p.checked.node_types[callNamed(p.tree, "max", 0)]);
    try std.testing.expectEqual(TypeId.unknown, p.checked.node_types[callNamed(p.tree, "sin", 0)]);
}

test "a template argument that is a value is not a type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const checked = try checkWith(arena.allocator(), arena.allocator(), "const a = vec3<1 + 2>(); ");
    try std.testing.expectEqualStrings("cannot use value of type 'abstract-int' as type", checked.diagnostic.?.message);
    try std.testing.expectEqual(@as(u32, 15), checked.diagnostic.?.span.start);
    const unknown_arg = try checkWith(arena.allocator(), arena.allocator(), "fn g() -> f32 { return 1; } fn f() { let a = vec3<1 + g()>(); }");
    try std.testing.expectEqualStrings("cannot use value as type", unknown_arg.diagnostic.?.message);
}

test "the first non-constant sub-expression is where a const initializer fails" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn f(x: f32) { const a = max(1.0, sqrt(abs(x))); }";
    const checked = try checkWith(arena.allocator(), arena.allocator(), text);
    try std.testing.expectEqualStrings("const initializer requires a const-expression, but expression is a runtime-expression", checked.diagnostic.?.message);
    try std.testing.expectEqual(@as(u32, @intCast(std.mem.indexOf(u8, text, "x)").?)), checked.diagnostic.?.span.start);
}
