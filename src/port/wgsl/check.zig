//! Typing of expressions and declarations: the `types` phase. For every expression it computes a type (a side table indexed
//! by node), evaluates the constant ones, applies the conversions that abstract operands need and the load rule, and reports
//! Tint's errors in Tint's order (module-scope declarations in dependency order, each walked in source order).
//!
//! What is checked here: type expressions (alias and template spellings, template arguments, array counts), struct
//! declarations, `const`/`let`/`var` declarations and their initializers, and every expression: literals, names,
//! operators, constructors and conversions, member access and swizzles, indexing, `&` and `*`. Statements are walked so
//! that the expressions in them are typed; their own rules (assignment, conditions, `return`, ...) belong to the statements
//! slice. A call to a built-in function is resolved against `builtins.resolveCall`, its arguments converted and, when they
//! are all constant, evaluated; a call to a user function is checked against the callee's parameters and has its result type.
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
const directives = @import("directives.zig");
const interface = @import("interface.zig");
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
    /// The module's global variables and entry points as `interface.zig` validated them. Empty when there is a diagnostic.
    interface: interface.Interface,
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
    const enabled = (try directives.read(gpa, tree)).enabled;
    const f16_enabled = enabled.contains(.f16);
    const int64_enabled = enabled.contains(.wgz_shader_int64);
    for (tree.nodes.items(.tag), 0..) |tag, i| {
        if (tag != .int_literal and tag != .float_literal) continue;
        const node: Index = @intCast(i);
        const token = tree.mainToken(node);
        const lit = if (tag == .int_literal) consteval.parseInt(tree.tokenText(token)) else consteval.parseFloat(tree.tokenText(token));
        const message: []const u8 = switch (lit) {
            .ok => |v| if (v == .f16 and !f16_enabled)
                "'f16' type used without 'f16' extension enabled"
            else if ((v == .i64 or v == .u64) and !int64_enabled)
                (if (v == .i64) "'i64' type used without 'wgz_shader_int64' extension enabled" else "'u64' type used without 'wgz_shader_int64' extension enabled")
            else if (v == .f16 and std.ascii.startsWithIgnoreCase(tree.tokenText(token), "0x"))
                // naga refuses every hexadecimal float literal with the `h` suffix ("not representable by target type").
                try diag.unsupportedMessage(gpa, "hexadecimal f16 literal")
            else {
                try result.values.put(gpa, node, v);
                continue;
            },
            .overflow => |name| try std.fmt.allocPrint(gpa, "value cannot be represented as '{s}'", .{name}),
        };
        const span = tree.tokens[token].span();
        if (result.diagnostic == null or span.start < result.diagnostic.?.span.start) result.diagnostic = .{ .span = span, .message = message };
    }
    return result;
}

/// The error set of the checker's functions: `Failed` means `Checker.failure` holds the diagnostic.
pub const Error = error{ OutOfMemory, Failed };

/// An expression's type and, when it is a constant, its value.
pub const Info = struct { ty: TypeId, value: ?Value = null };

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
    mat_alias: struct { cols: u8, rows: u8, elem: TypeId },
    array,
    binding_array,
    atomic,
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
    if (eq(u8, name, "f16")) return .{ .scalar = .f16 };
    if (eq(u8, name, "i64")) return .{ .scalar = .i64 };
    if (eq(u8, name, "u64")) return .{ .scalar = .u64 };
    if (eq(u8, name, "array")) return .array;
    if (eq(u8, name, "binding_array")) return .binding_array;
    if (eq(u8, name, "atomic")) return .atomic;
    if (eq(u8, name, "sampler")) return .sampler;
    if (eq(u8, name, "texture_2d")) return .texture_2d;
    if (eq(u8, name, "texture_storage_2d")) return .texture_storage_2d;
    if (std.mem.startsWith(u8, name, "vec")) {
        const n = name[3] - '0';
        if (name.len == 4) return .{ .vec_template = n };
        return .{ .vec_alias = .{ .n = n, .elem = switch (name[4]) {
            'f' => .f32,
            'h' => .f16,
            'i' => .i32,
            else => .u32,
        } } };
    }
    const cols = name[3] - '0';
    const rows = name[5] - '0';
    if (name.len == 6) return .{ .mat_template = .{ .cols = cols, .rows = rows } };
    return .{ .mat_alias = .{ .cols = cols, .rows = rows, .elem = if (name[6] == 'h') .f16 else .f32 } };
}

const Stage = interface.Stage;

/// A `discard`, or a call of a fragment-only or compute-only built-in, in a function. `node` is what the error points at: the
/// statement, the call, or the callee's name for a call statement (Tint's span of such a call).
const Use = struct { function: Index, node: Index, kind: enum { discard, fragment_builtin, compute_builtin, subgroup_builtin } };

/// A call from one user function to another.
const CallEdge = struct { caller: Index, callee: Index };

/// The module-scope state of one checking run. `interface.zig` validates declarations through it.
pub const Checker = struct {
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
    /// The function being checked, its result type (`invalid` for none), and whether its body is being checked (as opposed to its signature).
    cur_fn: Index = ast.none,
    ret_type: TypeId = .invalid,
    in_body: bool = false,
    /// How many loop bodies enclose the statement being checked.
    loop_depth: u32 = 0,
    /// What each function does that only some pipeline stages may, and which functions it calls: checked per entry point at the end.
    uses: std.ArrayList(Use) = .empty,
    calls: std.ArrayList(CallEdge) = .empty,
    /// The first array whose size only naga refuses, found in the declaration being checked: reported after the declaration's
    /// own checks, which are Tint's and come first.
    size_gap: ?struct { node: Index, bytes: u64 } = null,
    /// What `interface.zig` collects: global variables, entry points, and every use of a module-scope variable or call of a function.
    iface: interface.State = .{},

    // ---- diagnostics and spans ----

    /// Records `message` at `span` as the diagnostic and returns `error.Failed`.
    pub fn failSpan(c: *Checker, span: source.Span, message: []const u8) Error {
        c.failure = .{ .span = span, .message = message };
        return error.Failed;
    }

    /// `failSpan` at the source of `node`, with a formatted message.
    pub fn failAt(c: *Checker, node: Index, comptime fmt: []const u8, args: anytype) Error {
        const message = try std.fmt.allocPrint(c.gpa, fmt, args);
        return c.failSpan(c.nodeSpan(node), message);
    }

    /// `failSpan` at token `token`, with a formatted message.
    pub fn failToken(c: *Checker, token: u32, comptime fmt: []const u8, args: anytype) Error {
        const message = try std.fmt.allocPrint(c.gpa, fmt, args);
        return c.failSpan(c.tree.tokens[token].span(), message);
    }

    /// The name of `ty` as Tint prints it.
    pub fn typeName(c: *Checker, ty: TypeId) Allocator.Error![]const u8 {
        return c.pool.name(c.gpa, ty);
    }

    /// The leftmost token of the expression or type `node`.
    pub fn startToken(c: *const Checker, node: Index) u32 {
        return c.tree.startToken(node);
    }

    /// The token that closes the bracket opened at `open`.
    pub fn closer(c: *const Checker, open: u32, open_tag: lexer.Tag, close_tag: lexer.Tag) u32 {
        return c.tree.closer(open, open_tag, close_tag);
    }

    /// The rightmost token of the expression or type `node`.
    pub fn endToken(c: *const Checker, node: Index) u32 {
        return c.tree.endToken(node);
    }

    /// The source of `node`. A parenthesized expression is its inner expression (as in Tint), but an operator expression
    /// that starts with one starts at its parenthesis.
    pub fn nodeSpan(c: *const Checker, node: Index) source.Span {
        return c.tree.nodeSpan(node);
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
    pub fn convertTo(c: *Checker, node: Index, info: Info, target: TypeId) Error!Info {
        if (info.ty == target) return info;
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
        if (c.tree.tag(node) == .paren) {
            // A template argument may be parenthesized: `array<(f32), 2>`.
            const ty = try c.typeExpr(c.tree.data(node).lhs);
            c.node_types[node] = ty;
            return ty;
        }
        if (c.tree.tag(node) != .ident) {
            // A template argument that is a value, not a type: `vec3<1>`.
            const info = try c.expr(node);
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
                return .{ .form = .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = m.elem } }, .base_name = name };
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
                if (elem != .f32 and elem != .f16) return c.failAt(node, "matrix element type must be 'f32' or 'f16'", .{});
                return .{ .form = .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = elem } }, .base_name = name };
            },
            .array => {
                if (args.len == 0) return .{ .form = .{ .array = .{ .elem = null, .count = null, .runtime = false } }, .base_name = name };
                if (args.len > 2) return c.failAt(node, "'array' requires at most 2 template arguments", .{});
                const elem = try c.typeExpr(args[0]);
                try c.checkArrayElement(args[0], elem);
                const count: ?u32 = if (args.len == 2) try c.arrayCount(args[1]) else null;
                if (count) |n| {
                    const bytes = c.pool.stride(elem) *| n;
                    if (bytes > interface.max_size) return c.failAt(args[1], "array byte size (0x{x}) must not exceed 0xffffffff bytes", .{bytes});
                    if (bytes > interface.max_naga_size and c.size_gap == null) c.size_gap = .{ .node = args[1], .bytes = bytes };
                }
                return .{ .form = .{ .array = .{ .elem = elem, .count = count, .runtime = args.len == 1 } }, .base_name = name };
            },
            .binding_array => {
                if (args.len == 0) return .{ .form = .missing, .base_name = name };
                if (args.len != 2) return c.failAt(node, "'binding_array' requires 2 template arguments", .{});
                const elem = try c.typeExpr(args[0]);
                if (c.pool.get(elem) != .texture_sampled and elem != .sampler) return c.failAt(node, "binding_array element type must be a sampled texture type", .{});
                const count = try c.arrayCount(args[1]);
                return .{ .form = .{ .other = try c.pool.bindingArray(elem, count) }, .base_name = name };
            },
            .atomic => {
                if (args.len == 0) return .{ .form = .missing, .base_name = name };
                if (args.len != 1) return c.failAt(node, "'atomic' requires 1 template arguments", .{});
                const elem = try c.typeExpr(args[0]);
                if (elem != .i32 and elem != .u32 and elem != .i64 and elem != .u64) return c.failAt(args[0], "'atomic' only supports 'i32', 'u32' or 'vec2u' types", .{});
                if ((elem == .i64 or elem == .u64) and !c.res.enabled.contains(.wgz_shader_int64_atomics)) {
                    return c.failAt(node, "'atomic<{s}>' used without 'wgz_shader_int64_atomics' extension enabled", .{if (elem == .i64) "i64" else "u64"});
                }
                return .{ .form = .{ .other = try c.pool.atomic(elem) }, .base_name = name };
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
                if (interface.needsTier1(format.entry().name) and !c.res.requires.contains(.texture_formats_tier1)) {
                    return c.failAt(args[0], "texel format '{s}' requires the texture_formats_tier1 language feature, which is not allowed in the current environment", .{format.entry().name});
                }
                const access = accessOf(c.res.refs[args[1]].?.predeclared.entry().name);
                return .{ .form = .{ .other = try c.pool.textureStorage(format, access) }, .base_name = name };
            },
        }
    }

    /// `array<T, ...>`: what `T` may not be.
    fn checkArrayElement(c: *Checker, elem_node: Index, elem: TypeId) Error!void {
        switch (c.pool.get(elem)) {
            .array => |a| if (a.count == null) return c.failAt(elem_node, "an array element type cannot contain a runtime-sized array", .{}),
            .sampler, .texture_sampled, .texture_storage, .binding_array => return c.failAt(elem_node, "{s} cannot be used as an element type of an array", .{try c.typeName(elem)}),
            else => {},
        }
    }

    /// The count of `array<T, count>`: a constant `i32` or `u32` expression greater than zero.
    fn arrayCount(c: *Checker, node: Index) Error!u32 {
        var info = try c.constExpr(node);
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
                    .i64 => .i64,
                    .u64 => .u64,
                    .f16 => .f16,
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
        // A module-scope variable (a local `var` has a `function` reference type) used in a body.
        if (c.in_body and c.tree.tag(decl) == .var_decl and c.pool.get(ty).ref.space != .function) {
            try c.iface.refs.append(c.gpa, .{ .function = c.cur_fn, .target = decl, .node = node, .kind = .global });
        }
        return .{ .ty = ty, .value = c.values.get(decl) };
    }

    fn unaryExpr(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        const op_token = c.tree.mainToken(node);
        switch (c.tree.tokenTag(op_token)) {
            .amp => return c.addressOf(node),
            .star => {
                const operand = try c.expr(d.lhs);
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
    pub fn nameToken(c: *const Checker, decl: Index) u32 {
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
        return binaryOpOf(c.tree.tokenTag(c.tree.mainToken(node)));
    }

    /// The operator a binary operator token stands for.
    pub fn binaryOpOf(tag: lexer.Tag) builtins.BinaryOp {
        return switch (tag) {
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
        const resolution = (try builtins.resolveBinary(&c.pool, op, l.ty, r.ty)) orelse
            return c.failAt(node, "no matching overload for 'operator {s} ({s}, {s})'", .{ op.symbol(), try c.typeName(l.ty), try c.typeName(r.ty) });
        if ((op == .div or op == .rem) and r.value != null and consteval.hasIntegerZero(r.value.?)) {
            return c.failAt(node, "integer division by zero is invalid", .{});
        }
        // `1 << x`: an abstract left operand shifted by a run-time amount has nothing to stay abstract for, so it is concrete.
        var result_ty = resolution.result;
        var lhs_ty = resolution.lhs;
        if ((op == .shl or op == .shr) and r.value == null and c.pool.isAbstract(lhs_ty)) {
            lhs_ty = try c.pool.concretize(lhs_ty);
            result_ty = lhs_ty;
        }
        const l2 = try c.convertTo(d.lhs, l, lhs_ty);
        const r2 = try c.convertTo(d.rhs, r, resolution.rhs);
        var out: Info = .{ .ty = result_ty };
        if ((op == .shl or op == .shr) and l2.value == null and r2.value != null) {
            if (c.shiftTooFar(lhs_ty, r2.value.?)) |bits| return c.failAt(node, "{s}", .{consteval.shiftMessage(op, bits)});
        }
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

    /// The bit width of `shifted` (a scalar or vector of integers) when a component of the constant `amount` reaches it, else
    /// null. Tint rejects that for a left operand that is not a constant (two constants are `consteval`'s).
    fn shiftTooFar(c: *const Checker, shifted: TypeId, amount: Value) ?u32 {
        const bits: u32 = switch (c.pool.scalarOf(shifted).?) {
            .i64, .u64 => 64,
            else => 32,
        };
        for (0..@max(amount.count(), 1)) |k| switch (amount.at(@intCast(k))) {
            .u32 => |x| if (x >= bits) return bits,
            else => {},
        };
        return null;
    }

    fn memberExpr(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        const base = try c.expr(d.lhs);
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

    /// The element type and count of indexing a value of type `store` (a runtime-sized array has no count); null when it cannot be indexed.
    fn elementOf(c: *Checker, store: TypeId) Allocator.Error!?struct { element: TypeId, count: ?u32 } {
        return switch (c.pool.get(store)) {
            .array => |a| .{ .element = a.elem, .count = a.count },
            .binding_array => |a| .{ .element = a.elem, .count = a.count },
            .vec => |v| .{ .element = v.elem, .count = v.n },
            .mat => |m| .{ .element = try c.pool.vec(m.rows, m.elem), .count = m.cols },
            else => null,
        };
    }

    fn indexExpr(c: *Checker, node: Index) Error!Info {
        const d = c.tree.data(node);
        const base = try c.expr(d.lhs);
        const index_info = try c.expr(d.rhs);
        const ind = c.indirection(base.ty);
        const first = try c.elementOf(ind.store) orelse return c.failAt(node, "cannot index type '{s}'", .{try c.typeName(ind.store)});
        var element = first.element;
        const count = first.count;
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
        if (position == null and base.value != null and c.pool.isAbstract(base.ty)) {
            // A constant abstract value indexed at run time has to be concrete (an element that does not fit is an error here).
            const concrete = try c.concretize(d.lhs, base);
            element = (try c.elementOf(concrete.ty)).?.element;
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
        for (arg_nodes, args, gaps) |a, *out, *gap| {
            const outer = c.naga_gap;
            c.naga_gap = null;
            out.* = try c.load(a, try c.expr(a));
            gap.* = c.naga_gap;
            c.naga_gap = outer orelse gap.*;
        }
        switch (c.res.refs[callee].?) {
            .predeclared => |p| if (p.entry().kind == .function) {
                const f = builtins.Fn.byName(p.entry().name).?;
                if (c.templateArgs(callee).len != 0) {
                    const written = c.tree.tokens[c.startToken(callee)];
                    const close = c.tree.tokens[c.endToken(callee)];
                    return c.failAt(node, "no matching call to '{s}({s})'", .{ c.tree.text[written.start .. close.start + close.len], try c.argList(args) });
                }
                return c.builtinCall(node, f, arg_nodes, args, gaps);
            },
            .decl => |dn| if (c.tree.tag(dn) == .fn_decl) return c.userCall(node, dn, arg_nodes, args),
        }
        const spec = try c.specOf(callee);
        const target: builtins.Target = switch (spec.form) {
            .scalar => |t| .{ .scalar = t },
            .vec => |v| .{ .vec = .{ .n = v.n, .elem = v.elem } },
            .mat => |m| .{ .mat = .{ .cols = m.cols, .rows = m.rows, .elem = m.elem } },
            .array => |a| .{ .array = .{ .elem = a.elem, .count = a.count, .runtime = a.runtime } },
            .other => |t| if (c.pool.get(t) == .@"struct") .{ .@"struct" = t } else return c.failAt(node, "type is not constructible", .{}),
            .missing => return c.failToken(c.endToken(callee) + 1, "expected '<' for '{s}'", .{spec.base_name}),
        };
        const arg_types = try c.gpa.alloc(TypeId, args.len);
        for (args, arg_types) |a, *t| t.* = a.ty;
        const resolved = try builtins.resolveConstructor(&c.pool, target, arg_types);
        const ok = switch (resolved) {
            .ok => |o| o,
            .fail => |f| return c.constructorFailure(node, spec, f, arg_nodes, args),
        };
        if (c.stmt_call == node) {
            return c.failAt(node, "value {s} evaluated but not used", .{if (ok.kind == .convert) "conversion" else "constructor"});
        }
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

    /// A call of the user function `fn_node`: the arguments must match the parameters, which they convert to, and the call has the
    /// function's result type (`invalid` for none, which only a call statement may leave unused). Name resolution has already
    /// refused calls outside function bodies.
    fn userCall(c: *Checker, node: Index, fn_node: Index, arg_nodes: []const u32, args: []const Info) Error!Info {
        const callee = c.tree.data(node).lhs;
        const name = c.tree.tokenText(c.tree.mainToken(callee));
        const f = c.tree.extraData(ast.FnDecl, c.tree.data(fn_node).lhs);
        if (c.stageOf(f) != null) return c.failAt(callee, "entry point functions cannot be the target of a function call", .{});
        const params = c.tree.list(f.params_start, f.params_end);
        if (args.len != params.len) {
            return c.failAt(node, "too {s} arguments in call to '{s}', expected {d}, got {d}", .{ if (args.len < params.len) "few" else "many", name, params.len, args.len });
        }
        for (arg_nodes, args, params, 1..) |a, info, param, position| {
            const want = c.node_types[param];
            if (c.pool.conversionRank(info.ty, want) == null) {
                return c.failAt(a, "type mismatch for argument {d} in call to '{s}', expected '{s}', got '{s}'", .{ position, name, try c.typeName(want), try c.typeName(info.ty) });
            }
            _ = try c.convertTo(a, info, want);
        }
        const result = c.node_types[fn_node];
        if (result == .invalid and c.stmt_call != node) return c.failAt(node, "function '{s}' does not return a value", .{name});
        try c.calls.append(c.gpa, .{ .caller = c.cur_fn, .callee = fn_node });
        try c.iface.refs.append(c.gpa, .{ .function = c.cur_fn, .target = fn_node, .node = node, .kind = .call });
        return .{ .ty = result };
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
        if (f.fragmentOnly() and c.in_body) try c.uses.append(c.gpa, .{ .function = c.cur_fn, .node = node, .kind = .fragment_builtin });
        if (f.computeOnly() and c.in_body) {
            const at = if (is_stmt) c.tree.data(node).lhs else node;
            try c.uses.append(c.gpa, .{ .function = c.cur_fn, .node = at, .kind = .compute_builtin });
        }
        if (f.isSubgroup() and c.in_body) try c.uses.append(c.gpa, .{ .function = c.cur_fn, .node = node, .kind = .subgroup_builtin });
        if (f.isSubgroup() and f.hasLane()) try c.checkLane(f, arg_nodes[1], converted[1]);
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

    /// The lane, delta or mask of a subgroup shuffle or broadcast, or the id of `quadBroadcast`: a const-expression for the two
    /// broadcasts, and when constant not negative and below 128 (below 4 for a quad), as Tint checks.
    fn checkLane(c: *Checker, f: builtins.Fn, node: Index, lane: Info) Error!void {
        const name: []const u8 = switch (f) {
            .quadBroadcast => "id",
            .subgroupShuffleUp, .subgroupShuffleDown => "delta",
            .subgroupShuffleXor => "mask",
            else => "sourceLaneIndex",
        };
        const must_be_const = f == .subgroupBroadcast or f == .quadBroadcast;
        const v = lane.value orelse {
            if (must_be_const) return c.failAt(node, "the '{s}' argument of '{s}' must be a const-expression", .{ name, f.text() });
            return;
        };
        const n: i64 = switch (v) {
            .i32 => |x| x,
            .u32 => |x| x,
            else => unreachable, // the parameter is an `i32` or a `u32`
        };
        if (n < 0) return c.failAt(node, "the {s} argument of {s} must be greater than or equal to zero", .{ name, f.text() });
        const limit: i64 = if (f == .quadBroadcast) 4 else 128;
        if (n >= limit) return c.failAt(node, "the {s} argument of {s} must be less than {d}", .{ name, f.text(), limit });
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
        if (std.mem.eql(u8, word, "const") and init.value == null) {
            return c.failAt(try c.firstRuntime(init_node), "const initializer requires a const-expression, but expression is a runtime-expression", .{});
        }
        const target = declared orelse if (std.mem.eql(u8, word, "const")) init.ty else try c.pool.concretize(init.ty);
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
        if (std.mem.eql(u8, word, "let")) {
            if (c.pool.get(result.ty) == .binding_array or c.pool.holdsAtomic(result.ty)) return c.failToken(v.name_token, "{s} cannot be used as the type of a 'let'", .{try c.typeName(result.ty)});
            if (c.runtimeSized(result.ty)) {
                const name_span = c.tree.tokens[v.name_token].span();
                const note: diag.Note = .{ .span = name_span, .message = try std.fmt.allocPrint(c.gpa, "while instantiating 'let {s}'", .{c.tree.tokenText(v.name_token)}) };
                return c.badInstantiation(result.ty, .local_let, name_span, note);
            }
        }
        // A local `let` or `const` is blamed at its name, a module-scope `const` at the whole declaration.
        const name_span = c.tree.tokens[v.name_token].span();
        const first = c.tree.tokens[c.tree.mainToken(node)];
        const last = c.tree.tokens[c.endToken(v.init)];
        const at: source.Span = if (c.module_scope) .{ .start = first.start, .len = last.start + last.len - first.start } else name_span;
        const var_name = c.tree.tokenText(v.name_token);
        const instantiating = if (std.mem.eql(u8, word, "let")) try std.fmt.allocPrint(c.gpa, "'let {s}'", .{var_name}) else try std.fmt.allocPrint(c.gpa, "'const' {s}", .{var_name});
        try c.limitArrayCount(result.ty, at, .{ .span = at, .message = try std.fmt.allocPrint(c.gpa, "while instantiating {s}", .{instantiating}) }, false);
        c.node_types[node] = result.ty;
        if (result.value) |val| if (std.mem.eql(u8, word, "const")) try c.values.put(c.gpa, node, val);
    }

    /// The address space or access mode a `var<...>` template argument names. Name resolution has judged every name there, so
    /// what is left to refuse is an expression that is not a name (`var<1>`).
    fn enumArg(c: *Checker, node: Index, what: []const u8) Error!resolve.Predeclared {
        if (c.tree.tag(node) == .ident) return c.res.refs[node].?.predeclared;
        const info = try c.expr(node);
        return c.failAt(node, "cannot use value of type '{s}' as {s}", .{ try c.typeName(c.pool.loaded(info.ty)), what });
    }

    fn variable(c: *Checker, node: Index) Error!void {
        const v = c.tree.extraData(ast.VarDecl, c.tree.data(node).lhs);
        try c.attributes(v.attrs_start, v.attrs_end);
        const tmpl = c.tree.list(v.tmpl_start, v.tmpl_end);
        const var_token = c.tree.tokens[c.tree.mainToken(node)];
        if (!c.module_scope and tmpl.len > 0 and spaceOf((try c.enumArg(tmpl[0], "address space")).entry().name) != .function) {
            return c.failSpan(var_token.span(), "function-scope 'var' declaration must use 'function' address space");
        }
        if (!c.module_scope and tmpl.len > 1) return c.failSpan(var_token.span(), "only variables in <storage> address space may specify an access mode");
        const declared: ?TypeId = if (v.type != ast.none) try c.typeExpr(v.type) else null;
        if (declared == null and v.init == ast.none) return c.failSpan(var_token.span(), "var declaration requires a type or initializer");
        var ty: TypeId = declared orelse .invalid;
        if (v.init != ast.none) ty = (try c.initialize(node, "var", declared, v.init)).ty;
        if (!c.module_scope) {
            if (c.instantiation(ty) != null) {
                const at = if (declared != null) c.nodeSpan(v.type) else var_token.span();
                const note: diag.Note = .{ .span = var_token.span(), .message = try std.fmt.allocPrint(c.gpa, "while instantiating 'var' {s}", .{c.tree.tokenText(v.name_token)}) };
                return c.badInstantiation(ty, .local_var, at, note);
            }
            try c.varArrayCount(node, ty);
        }
        var space: types.AddressSpace = if (c.module_scope) .private else .function;
        if (tmpl.len > 0) space = spaceOf((try c.enumArg(tmpl[0], "address space")).entry().name);
        switch (c.pool.get(ty)) {
            .sampler, .texture_sampled, .texture_storage, .binding_array => space = .handle,
            else => {},
        }
        var access: types.Access = switch (space) {
            .storage, .uniform, .immediate, .handle => .read,
            else => .read_write,
        };
        if (tmpl.len > 1) access = accessOf((try c.enumArg(tmpl[1], "access")).entry().name);
        if (c.pool.get(ty) == .texture_storage) access = c.pool.get(ty).texture_storage.access;
        c.node_types[node] = try c.pool.ref(space, ty, access);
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
                .sampler, .texture_sampled, .texture_storage, .binding_array => return c.failToken(c.tree.mainToken(m), "{s} cannot be used as the type of a structure member", .{try c.typeName(ty)}),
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
            const ty = try c.typeExpr(pd.lhs);
            c.node_types[p] = ty;
            const name_token = c.tree.mainToken(p);
            const note: diag.Note = .{ .span = c.tree.tokens[name_token].span(), .message = try std.fmt.allocPrint(c.gpa, "while instantiating parameter {s}", .{c.tree.tokenText(name_token)}) };
            if (c.runtimeSized(ty)) return c.badInstantiation(ty, .param, c.nodeSpan(pd.lhs), note);
            if (c.pool.get(ty) == .binding_array) return c.unsupported(pd.lhs, "binding_array parameter");
            if (c.pool.holdsAtomic(ty)) return c.failAt(pd.lhs, "type of function parameter must be constructible", .{});
            try c.limitArrayCount(ty, c.nodeSpan(pd.lhs), note, false);
        }
        try c.attributes(f.ret_attrs_start, f.ret_attrs_end);
        c.ret_type = .invalid;
        if (f.ret_type != ast.none) {
            const ty = try c.typeExpr(f.ret_type);
            c.node_types[node] = ty;
            c.ret_type = ty;
            if (c.instantiation(ty) != null) {
                const note: diag.Note = .{ .span = c.nodeSpan(f.ret_type), .message = try std.fmt.allocPrint(c.gpa, "while instantiating return type for {s}", .{c.tree.tokenText(f.name_token)}) };
                return c.badInstantiation(ty, .ret, c.nodeSpan(f.ret_type), note);
            }
            const ret_note: diag.Note = .{ .span = c.nodeSpan(f.ret_type), .message = try std.fmt.allocPrint(c.gpa, "while instantiating return type for {s}", .{c.tree.tokenText(f.name_token)}) };
            try c.limitArrayCount(ty, c.nodeSpan(f.ret_type), ret_note, true);
        }
        c.cur_fn = node;
        c.in_body = true;
        defer c.in_body = false;
        const body = try c.block(f.body);
        // naga does not see that a loop without a way out never falls off the end, so its analysis has to accept the body too.
        if (f.ret_type != ast.none and (body.spec != behavior_return or body.naga != behavior_return)) {
            const close = c.closer(c.tree.mainToken(f.body), .l_brace, .r_brace);
            return c.failToken(close, "missing return at end of function", .{});
        }
    }

    // ---- types that may be instantiated ----

    /// What keeps a type from being the type of a variable, `let`, parameter or result.
    pub const Bad = union(enum) {
        /// A runtime-sized array.
        runtime_array,
        /// A structure whose last member is a runtime-sized array.
        in_struct: TypeId,
        /// Pointers, textures and samplers: not constructible, but fine for a `let` or a parameter.
        handle,
    };

    /// Whether `ty` is a runtime-sized array or a structure that ends in one (only the last member can be).
    pub fn runtimeSized(c: *const Checker, ty: TypeId) bool {
        switch (c.pool.get(ty)) {
            .array => |a| return a.count == null,
            .@"struct" => {
                const members = c.pool.structInfo(ty).members;
                return c.runtimeSized(members[members.len - 1].type);
            },
            else => return false,
        }
    }

    /// Why `ty` cannot be the type of a variable or a result, or null when it can.
    pub fn instantiation(c: *const Checker, ty: TypeId) ?Bad {
        return switch (c.pool.get(ty)) {
            .array => |a| if (a.count == null) .runtime_array else null,
            .@"struct" => if (c.runtimeSized(ty)) .{ .in_struct = ty } else null,
            .ptr, .sampler, .texture_sampled, .texture_storage, .binding_array, .atomic => .handle,
            else => if (c.pool.holdsAtomic(ty)) .handle else null,
        };
    }

    /// The array counts Tint accepts in a type that is instantiated (a variable, `let`, `const` or parameter) outside a
    /// storage buffer are below this.
    pub const array_count_limit: u32 = 65536;

    /// One structure on the way to an array with too many elements: the structure and the index of its member.
    const StructStep = struct { ty: TypeId, member: usize };

    /// The count of the first array in `ty` (the array before its element, members in order) that has `array_count_limit`
    /// elements or more. `chain` receives the structures and members one goes through to reach it.
    fn bigArray(c: *Checker, ty: TypeId, chain: *std.ArrayList(StructStep)) Allocator.Error!?u32 {
        switch (c.pool.get(ty)) {
            .array => |a| {
                if (a.count) |n| if (n >= array_count_limit) return n;
                return c.bigArray(a.elem, chain);
            },
            .@"struct" => {
                for (c.pool.structInfo(ty).members, 0..) |m, i| {
                    try chain.append(c.gpa, .{ .ty = ty, .member = i });
                    if (try c.bigArray(m.type, chain)) |n| return n;
                    _ = chain.pop();
                }
                return null;
            },
            else => return null,
        }
    }

    /// Reports an array with too many elements in `ty`, which is instantiated where `note` says. A plain type is blamed at `at`
    /// (the type as written, or the declaration when none is); inside a structure the blame is the member's type, with a note
    /// for each structure member on the way. `only_struct` limits the check to a type that is a structure (Tint accepts a
    /// function returning an array, however big, or an array of structures).
    pub fn limitArrayCount(c: *Checker, ty: TypeId, at: source.Span, note: diag.Note, only_struct: bool) Error!void {
        if (only_struct and c.pool.get(ty) != .@"struct") return;
        var chain: std.ArrayList(StructStep) = .empty;
        const n = (try c.bigArray(ty, &chain)) orelse return;
        const message = try std.fmt.allocPrint(c.gpa, "array count ({d}) must be less than {d}", .{ n, array_count_limit });
        var notes: std.ArrayList(diag.Note) = .empty;
        var span = at;
        var i = chain.items.len;
        while (i > 0) {
            i -= 1;
            const info = c.pool.structInfo(chain.items[i].ty);
            const member = c.tree.rangeAt(c.tree.data(info.node).rhs)[chain.items[i].member];
            if (i + 1 == chain.items.len) span = c.nodeSpan(c.tree.data(member).lhs);
            const name_token = c.tree.mainToken(member);
            try notes.append(c.gpa, .{
                .span = c.tree.tokens[name_token].span(),
                .message = try std.fmt.allocPrint(c.gpa, "while analyzing structure member {s}.{s}", .{ info.name, c.tree.tokenText(name_token) }),
            });
        }
        try notes.append(c.gpa, note);
        c.failure = .{ .span = span, .message = message, .notes = notes.items };
        return error.Failed;
    }

    /// The declaration of the `var` `node` from `var` to the end of its type or, without one, its name: what Tint's
    /// "while instantiating" note underlines.
    pub fn varDeclSpan(c: *const Checker, node: Index) source.Span {
        const v = c.tree.extraData(ast.VarDecl, c.tree.data(node).lhs);
        const first = c.tree.tokens[c.tree.mainToken(node)];
        const last = c.tree.tokens[if (v.type != ast.none) c.endToken(v.type) else v.name_token];
        return .{ .start = first.start, .len = last.start + last.len - first.start };
    }

    /// Checks the array counts of the type `ty` of the `var` `node`, which is not in a storage buffer.
    pub fn varArrayCount(c: *Checker, node: Index, ty: TypeId) Error!void {
        const v = c.tree.extraData(ast.VarDecl, c.tree.data(node).lhs);
        const decl = c.varDeclSpan(node);
        const note: diag.Note = .{ .span = decl, .message = try std.fmt.allocPrint(c.gpa, "while instantiating 'var' {s}", .{c.tree.tokenText(v.name_token)}) };
        // Without a declared type Tint blames the declaration, `var` and the name.
        try c.limitArrayCount(ty, if (v.type != ast.none) c.nodeSpan(v.type) else decl, note, false);
    }

    /// Where a type is instantiated, which decides the wording of the error.
    pub const Instance = enum { local_var, private_var, local_let, param, ret };

    /// The error for a type `ty` that has an `instantiation` problem, used in `use`. `at` is where a plain type is blamed;
    /// a structure is blamed at the type of its runtime-sized member, with `note` saying where it was instantiated.
    pub fn badInstantiation(c: *Checker, ty: TypeId, use: Instance, at: source.Span, note: diag.Note) Error {
        const runtime_message = switch (use) {
            .local_var => "runtime-sized arrays cannot be used in the <function> address space",
            .private_var => "runtime-sized arrays cannot be used in the <private> address space",
            else => "runtime-sized arrays must be used with an address space",
        };
        switch (c.instantiation(ty).?) {
            .runtime_array => return c.failSpan(at, if (use == .ret) "function return type must be a constructible type" else runtime_message),
            .in_struct => {
                const info = c.pool.structInfo(ty);
                const members = c.tree.rangeAt(c.tree.data(info.node).rhs);
                const last = members[members.len - 1];
                const member_note: diag.Note = .{
                    .span = c.tree.tokens[c.tree.mainToken(last)].span(),
                    .message = try std.fmt.allocPrint(c.gpa, "while analyzing structure member {s}.{s}", .{ info.name, c.tree.tokenText(c.tree.mainToken(last)) }),
                };
                const notes = try c.gpa.dupe(diag.Note, &.{ member_note, note });
                c.failure = .{ .span = c.nodeSpan(c.tree.data(last).lhs), .message = runtime_message, .notes = notes };
                return error.Failed;
            },
            .handle => return c.failSpan(at, if (use == .ret) "function return type must be a constructible type" else "function-scope 'var' must have a constructible type"),
        }
    }

    // ---- statements ----

    /// The ways execution can leave a statement (the spec's behavior analysis) as a set of the bits below.
    pub const behavior_next: u4 = 1;
    pub const behavior_break: u4 = 2;
    pub const behavior_continue: u4 = 4;
    pub const behavior_return: u4 = 8;

    /// The behavior of a statement by the spec's rules (`spec`), and by naga's, which assumes every loop can exit (`naga`).
    const Behavior = struct {
        spec: u4,
        naga: u4,

        fn of(bits: u4) Behavior {
            return .{ .spec = bits, .naga = bits };
        }
    };

    fn block(c: *Checker, node: Index) Error!Behavior {
        const b = c.tree.extraData(ast.Block, c.tree.data(node).lhs);
        try c.attributes(b.attrs_start, b.attrs_end);
        return c.statements(b.stmts_start, b.stmts_end);
    }

    /// The statements in order. The behavior of a sequence is that of its statements up to the first that cannot fall through.
    fn statements(c: *Checker, start: u32, end: u32) Error!Behavior {
        var acc: Behavior = .of(behavior_next);
        for (c.tree.list(start, end)) |s| {
            const b = try c.statement(s);
            if (acc.spec & behavior_next != 0) acc.spec = (acc.spec & ~behavior_next) | b.spec;
            if (acc.naga & behavior_next != 0) acc.naga = (acc.naga & ~behavior_next) | b.naga;
        }
        return acc;
    }

    /// The condition of an `if` or `for`: a `bool`.
    fn condition(c: *Checker, node: Index, what: []const u8) Error!void {
        const info = try c.load(node, try c.expr(node));
        if (info.ty != .bool) return c.failAt(node, "{s} must be bool, got {s}", .{ what, try c.typeName(info.ty) });
    }

    fn unsupported(c: *Checker, node: Index, construct: []const u8) Error {
        return c.failSpan(c.tree.mainSpan(node), try diag.unsupportedMessage(c.gpa, construct));
    }

    /// Checks a statement and returns its behavior.
    fn statement(c: *Checker, node: Index) Error!Behavior {
        const d = c.tree.data(node);
        const next: Behavior = .of(behavior_next);
        switch (c.tree.tag(node)) {
            .block => return c.block(node),
            .var_decl => try c.variable(node),
            .let_decl => try c.valueDecl(node, "let"),
            .const_decl => try c.valueDecl(node, "const"),
            .return_stmt => {
                try c.returnStatement(node);
                return .of(behavior_return);
            },
            .if_stmt => {
                const s = c.tree.extraData(ast.If, d.lhs);
                try c.attributes(s.attrs_start, s.attrs_end);
                try c.condition(s.cond, "if statement condition");
                const then = try c.block(s.then);
                const otherwise = if (s.otherwise != ast.none) try c.statement(s.otherwise) else next;
                return .{ .spec = then.spec | otherwise.spec, .naga = then.naga | otherwise.naga };
            },
            .for_stmt => return c.forStatement(node),
            .break_stmt => {
                if (c.loop_depth == 0) return c.failSpan(c.tree.mainSpan(node), "break statement must be in a loop or switch case");
                return .of(behavior_break);
            },
            .continue_stmt => {
                if (c.loop_depth == 0) return c.failSpan(c.tree.mainSpan(node), "continue statement must be in a loop");
                return .of(behavior_continue);
            },
            .discard_stmt => try c.uses.append(c.gpa, .{ .function = c.cur_fn, .node = node, .kind = .discard }),
            .assign => try c.assignment(node),
            .increment, .decrement => try c.increment(node),
            .call_stmt => {
                c.stmt_call = d.lhs;
                _ = try c.expr(d.lhs);
            },
            .while_stmt => return c.unsupported(node, "while"),
            .loop_stmt => return c.unsupported(node, "loop"),
            .switch_stmt => return c.unsupported(node, "switch"),
            .phony_assign => return c.unsupported(node, "phony assignment"),
            else => {}, // empty (const_assert is refused by name resolution)
        }
        return next;
    }

    fn returnStatement(c: *Checker, node: Index) Error!void {
        const value_node = c.tree.data(node).lhs;
        const want = c.ret_type;
        var info: Info = .{ .ty = .invalid };
        if (value_node != ast.none) info = try c.load(value_node, try c.expr(value_node));
        if (info.ty == want) return;
        if (info.ty != .invalid and want != .invalid and c.pool.conversionRank(info.ty, want) != null) {
            _ = try c.convertTo(value_node, info, want);
            return;
        }
        const returned_name = if (info.ty == .invalid) "void" else try c.typeName(info.ty);
        const want_name = if (want == .invalid) "void" else try c.typeName(want);
        return c.failToken(c.tree.mainToken(node), "return statement type must match its function return type, returned '{s}', expected '{s}'", .{ returned_name, want_name });
    }

    /// `for (init; cond; update) body`, whose behavior is that of `{ init; loop { if !cond { break; } body continuing { update } } }`.
    fn forStatement(c: *Checker, node: Index) Error!Behavior {
        const s = c.tree.extraData(ast.For, c.tree.data(node).lhs);
        try c.attributes(s.attrs_start, s.attrs_end);
        if (s.init != ast.none) _ = try c.statement(s.init);
        if (s.cond != ast.none) try c.condition(s.cond, "for-loop condition");
        const update: Behavior = if (s.update != ast.none) try c.statement(s.update) else .of(behavior_next);
        c.loop_depth += 1;
        const body = try c.block(s.body);
        c.loop_depth -= 1;
        // The exit test lets the loop break; what follows it is the body.
        const exit: u4 = if (s.cond != ast.none) behavior_break else 0;
        const spec = loopBehavior(exit | body.spec, update.spec);
        if (spec == 0) return c.failSpan(c.tree.mainSpan(node), "for-loop does not exit");
        return .{ .spec = spec, .naga = (exit | body.naga | update.naga | behavior_next) & ~(behavior_break | behavior_continue) };
    }

    /// The behavior of a loop whose body (with its exit test) behaves `before` and whose `continuing` behaves `after`.
    pub fn loopBehavior(before: u4, after: u4) u4 {
        if (before == behavior_return) return behavior_return;
        if ((before | after) & behavior_break == 0) return (before | after) & ~(behavior_continue | behavior_next);
        return (before | after | behavior_next) & ~(behavior_break | behavior_continue);
    }

    /// The operator of a compound assignment token.
    pub fn compoundOp(tag: lexer.Tag) builtins.BinaryOp {
        return switch (tag) {
            .plus_eq => .add,
            .minus_eq => .sub,
            .star_eq => .mul,
            .slash_eq => .div,
            .percent_eq => .rem,
            .amp_eq => .bit_and,
            .pipe_eq => .bit_or,
            .caret_eq => .bit_xor,
            .lt_lt_eq => .shl,
            else => .shr, // gt_gt_eq
        };
    }

    /// The error for an assignment (`verb` "assign to") or increment ("modify") whose left side `lhs_node`, of type `ty`, is not
    /// a reference. Tint names a `let`, `const` or parameter, and points at where it was declared.
    fn notAssignable(c: *Checker, lhs_node: Index, ty: TypeId, verb: []const u8) Error {
        const assign = verb[0] == 'a';
        var root = lhs_node;
        var through_parts = false;
        while (true) switch (c.tree.tag(root)) {
            .paren => root = c.tree.data(root).lhs,
            .member, .index => {
                root = c.tree.data(root).lhs;
                through_parts = true;
            },
            else => break,
        };
        var message: []const u8 = try std.fmt.allocPrint(c.gpa, "cannot {s} value of type '{s}'", .{ verb, try c.typeName(ty) });
        var notes: std.ArrayList(diag.Note) = .empty;
        if (c.tree.tag(root) == .ident) if (c.res.refs[root]) |ref| if (ref == .decl) {
            const decl = ref.decl;
            const root_span = c.nodeSpan(root);
            switch (c.tree.tag(decl)) {
                .let_decl, .const_decl => {
                    const word = if (c.tree.tag(decl) == .let_decl) "let" else "const";
                    const name = c.tree.tokenText(c.nameToken(decl));
                    const declared: diag.Note = .{ .span = c.tree.tokens[c.nameToken(decl)].span(), .message = try std.fmt.allocPrint(c.gpa, "'{s} {s}' declared here", .{ word, name }) };
                    if (assign) {
                        if (!through_parts) message = try std.fmt.allocPrint(c.gpa, "cannot assign to '{s} {s}'", .{ word, name });
                        try notes.append(c.gpa, .{ .span = root_span, .message = try std.fmt.allocPrint(c.gpa, "'{s}' variables are immutable", .{word}) });
                        try notes.append(c.gpa, declared);
                    } else if (c.tree.tag(decl) == .let_decl) {
                        if (!through_parts) message = "cannot modify 'let'";
                        try notes.append(c.gpa, declared);
                    }
                },
                .fn_param => {
                    const name = c.tree.tokenText(c.tree.mainToken(decl));
                    const declared: diag.Note = .{ .span = c.tree.tokens[c.tree.mainToken(decl)].span(), .message = try std.fmt.allocPrint(c.gpa, "parameter '{s}' declared here", .{name}) };
                    if (assign) {
                        if (!through_parts) message = try std.fmt.allocPrint(c.gpa, "cannot assign to parameter '{s}'", .{name});
                        try notes.append(c.gpa, .{ .span = root_span, .message = "parameters are immutable" });
                    } else if (!through_parts) {
                        message = "cannot modify function parameter";
                    }
                    try notes.append(c.gpa, declared);
                },
                else => {},
            }
        };
        c.failure = .{ .span = c.nodeSpan(lhs_node), .message = message, .notes = notes.items };
        return error.Failed;
    }

    fn assignment(c: *Checker, node: Index) Error!void {
        const d = c.tree.data(node);
        const op_token = c.tree.mainToken(node);
        const lhs = try c.expr(d.lhs);
        const rhs = try c.load(d.rhs, try c.expr(d.rhs));
        if (!c.pool.isRef(lhs.ty)) return c.notAssignable(d.lhs, lhs.ty, "assign to");
        const r = c.pool.get(lhs.ty).ref;
        if (c.pool.get(r.store) == .atomic) return c.failToken(op_token, "cannot assign '{s}' to '{s}'", .{ try c.typeName(rhs.ty), try c.typeName(r.store) });
        if (c.instantiation(r.store) != null) return c.failToken(op_token, "storage type of assignment must be constructible", .{});
        if (r.access == .read) return c.failToken(op_token, "cannot store into a read-only type '{s}'", .{try c.typeName(lhs.ty)});
        var assigned = rhs.ty;
        if (c.tree.tokenTag(op_token) != .eq) {
            const op = compoundOp(c.tree.tokenTag(op_token));
            const resolution = (try builtins.resolveBinary(&c.pool, op, r.store, rhs.ty)) orelse
                return c.failToken(op_token, "no matching overload for 'operator {s}= ({s}, {s})'", .{ op.symbol(), try c.typeName(r.store), try c.typeName(rhs.ty) });
            if ((op == .div or op == .rem) and rhs.value != null and consteval.hasIntegerZero(rhs.value.?)) {
                return c.failToken(op_token, "integer division by zero is invalid", .{});
            }
            const amount = try c.convertTo(d.rhs, rhs, resolution.rhs);
            if ((op == .shl or op == .shr) and amount.value != null) {
                if (c.shiftTooFar(r.store, amount.value.?)) |bits| return c.failToken(op_token, "{s}", .{consteval.shiftMessage(op, bits)});
            }
            assigned = resolution.result;
        }
        if (c.pool.conversionRank(assigned, r.store) == null) {
            if (c.pool.isAbstract(assigned)) {
                return c.failAt(d.rhs, "cannot convert value of type '{s}' to type '{s}'", .{ try c.typeName(assigned), try c.typeName(r.store) });
            }
            return c.failToken(op_token, "cannot assign '{s}' to '{s}'", .{ try c.typeName(assigned), try c.typeName(r.store) });
        }
        if (c.tree.tokenTag(op_token) == .eq) _ = try c.convertTo(d.rhs, rhs, r.store);
    }

    fn increment(c: *Checker, node: Index) Error!void {
        const d = c.tree.data(node);
        const word = if (c.tree.tag(node) == .increment) "increment" else "decrement";
        const lhs = try c.expr(d.lhs);
        if (!c.pool.isRef(lhs.ty)) return c.notAssignable(d.lhs, lhs.ty, "modify");
        const r = c.pool.get(lhs.ty).ref;
        if (r.store != .i32 and r.store != .u32 and r.store != .i64 and r.store != .u64) return c.failAt(d.lhs, "{s} statement can only be applied to an integer scalar", .{word});
        if (r.access == .read) return c.failToken(c.tree.mainToken(node), "cannot modify read-only type '{s}'", .{try c.typeName(lhs.ty)});
    }

    /// The pipeline stage of a function that is an entry point.
    pub fn stageOf(c: *const Checker, f: ast.FnDecl) ?Stage {
        for (c.tree.list(f.attrs_start, f.attrs_end)) |a| {
            if (c.tree.tag(a) != .attr) continue;
            if (std.meta.stringToEnum(Stage, c.tree.tokenText(c.tree.mainToken(a)))) |s| return s;
        }
        return null;
    }

    /// The span from a function's `fn` to the end of its name, which is where Tint's call-chain notes point.
    pub fn fnHeadSpan(c: *const Checker, fn_node: Index) source.Span {
        const f = c.tree.extraData(ast.FnDecl, c.tree.data(fn_node).lhs);
        const first = c.tree.tokens[c.tree.mainToken(fn_node)];
        const name = c.tree.tokens[f.name_token];
        return .{ .start = first.start, .len = name.start + name.len - first.start };
    }

    /// Appends Tint's notes `called by function 'g'` ... `called by entry point 'main'` for the calls that lead from the entry
    /// point `entry` to function `from`, which `parent` maps (each function reached to the one that first called it).
    /// Nothing when `from` is the entry point itself.
    pub fn callChain(c: *Checker, notes: *std.ArrayList(diag.Note), parent: std.AutoHashMapUnmanaged(Index, Index), entry: Index, from: Index) Allocator.Error!void {
        var f = from;
        if (f == entry) return;
        while (true) {
            const name = c.tree.tokenText(c.tree.extraData(ast.FnDecl, c.tree.data(f).lhs).name_token);
            const kind = if (f == entry) "entry point" else "function";
            try notes.append(c.gpa, .{ .span = c.fnHeadSpan(f), .message = try std.fmt.allocPrint(c.gpa, "called by {s} '{s}'", .{ kind, name }) });
            if (f == entry) break;
            f = parent.get(f).?;
        }
    }

    /// Reports the first `discard` or fragment-only built-in that an entry point of another stage reaches, directly or
    /// through calls, or compute-only built-in that a vertex or fragment entry point reaches. Tint reports these after every
    /// function is checked, so type errors in later functions come first.
    fn stages(c: *Checker) Error!void {
        const top = c.tree.data(0);
        for (c.tree.list(top.lhs, top.rhs)) |entry| {
            if (c.tree.tag(entry) != .fn_decl) continue;
            const stage = c.stageOf(c.tree.extraData(ast.FnDecl, c.tree.data(entry).lhs)) orelse continue;
            // The functions the entry point reaches, each with the one that first called it.
            var parent: std.AutoHashMapUnmanaged(Index, Index) = .empty;
            try parent.put(c.gpa, entry, entry);
            var queue: std.ArrayList(Index) = .empty;
            try queue.append(c.gpa, entry);
            var head: usize = 0;
            while (head < queue.items.len) : (head += 1) {
                for (c.calls.items) |edge| {
                    if (edge.caller != queue.items[head] or parent.contains(edge.callee)) continue;
                    try parent.put(c.gpa, edge.callee, edge.caller);
                    try queue.append(c.gpa, edge.callee);
                }
            }
            for (c.uses.items) |use| {
                if (!parent.contains(use.function)) continue;
                const allowed = switch (use.kind) {
                    .discard, .fragment_builtin => stage == .fragment,
                    .compute_builtin => stage == .compute,
                    .subgroup_builtin => stage != .vertex,
                };
                if (allowed) continue;
                var notes: std.ArrayList(diag.Note) = .empty;
                try c.callChain(&notes, parent, entry, use.function);
                const message = switch (use.kind) {
                    .discard => try std.fmt.allocPrint(c.gpa, "discard statement cannot be used in {s} pipeline stage", .{@tagName(stage)}),
                    .fragment_builtin, .compute_builtin, .subgroup_builtin => try std.fmt.allocPrint(c.gpa, "built-in cannot be used by {s} pipeline stage", .{@tagName(stage)}),
                };
                const span = if (use.kind == .discard) c.tree.mainSpan(use.node) else c.nodeSpan(use.node);
                c.failure = .{ .span = span, .message = message, .notes = notes.items };
                return error.Failed;
            }
        }
    }

    fn run(c: *Checker) Error!void {
        for (c.res.order) |node| {
            c.module_scope = true;
            switch (c.tree.tag(node)) {
                .struct_decl => {
                    try c.structDecl(node);
                    try interface.structDecl(c, node);
                },
                .var_decl => {
                    try c.variable(node);
                    try interface.globalVar(c, node);
                },
                .const_decl => try c.valueDecl(node, "const"),
                else => {
                    c.module_scope = false;
                    try c.function(node);
                    try interface.function(c, node);
                },
            }
            if (c.size_gap) |gap| return c.failAt(gap.node, "array byte size (0x{x}) must not exceed 0x40000000 bytes", .{gap.bytes});
        }
        // Tint reports a variable an entry point's stage may not use before a statement or built-in it may not.
        try interface.finish(c);
        try c.stages();
    }
};

/// The address space `name` (the resolver only lets address space names through).
pub fn spaceOf(name: []const u8) types.AddressSpace {
    return std.meta.stringToEnum(types.AddressSpace, name).?;
}

/// The access mode `name` (the resolver only lets access mode names through).
pub fn accessOf(name: []const u8) types.Access {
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
    return .{ .pool = c.pool, .node_types = node_types, .values = c.values, .adjusted = c.adjusted, .interface = if (c.failure == null) c.iface.result() else .{ .globals = &.{}, .entry_points = &.{} }, .diagnostic = c.failure };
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
        \\  v.x = 1.0;
        \\  let t = p * (*q).xyz + g.a - f32(i % 3u) + f32(!true) + f32(u32(-1i) >> 2u);
        \\  return t.x + (*q)[i] + f32(g.b[1].x);
        \\}
        \\struct Io { @builtin(position) p: vec4f, @location(0) @interpolate(flat) i: u32, @location(1) c: vec2f }
        \\@group(1) @binding(0) var<uniform> uu: array<vec4f, 2>;
        \\@vertex fn vs(@location(0) a: vec2f, @builtin(vertex_index) vi: u32) -> Io { return Io(vec4f(a, uu[0].x, f(vi, mat3x3f())), vi, a); }
        \\@fragment fn fs(v: Io) -> @location(0) vec4f { return vec4f(v.c, 0.0, f(v.i, mat3x3f())); }
        \\@compute @workgroup_size(2, 1u) fn cs(@builtin(global_invocation_id) id: vec3u) { let r = f(id.x, mat3x3f()); }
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

test "f16 literals need enable f16, are f16 values with it, and the first literal error in the source wins" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const parsed = try parser.parse(gpa, "const a = 1.5h; const b = 3000000000i;");
    const lits = try scanLiterals(gpa, parsed.ast);
    try std.testing.expectEqualStrings("'f16' type used without 'f16' extension enabled", lits.diagnostic.?.message);
    const enabled = try parser.parse(gpa, "enable f16;\nconst a = 1.5h;");
    const enabled_lits = try scanLiterals(gpa, enabled.ast);
    try std.testing.expect(enabled_lits.diagnostic == null);
    var it = enabled_lits.values.valueIterator();
    try std.testing.expect(it.next().?.eql(.{ .f16 = 1.5 }));
    // naga refuses hexadecimal f16 literals, so the front end does too.
    const hex = try parser.parse(gpa, "enable f16;\nconst a = 0x1p-2h;");
    try std.testing.expectEqualStrings("'hexadecimal f16 literal' is not supported by the wgz WGSL front end", (try scanLiterals(gpa, hex.ast)).diagnostic.?.message);
    const big = try parser.parse(gpa, "enable f16;\nconst a = 65536.0h;");
    try std.testing.expectEqualStrings("value cannot be represented as 'f16'", (try scanLiterals(gpa, big.ast)).diagnostic.?.message);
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

test "a binding array without its template is reported after the name" {
    // Tint prints 0:0 for this too.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "enable wgz_binding_arrays;\n@group(0) @binding(0) var t: binding_array;";
    const d = (try checkWith(arena.allocator(), arena.allocator(), text)).diagnostic.?;
    try std.testing.expectEqualStrings("expected '<' for 'binding_array'", d.message);
    try std.testing.expectEqual(@as(u32, text.len - 1), d.span.start);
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

test "a user function call has the callee's result type and converts its arguments to the parameters" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkTree(arena.allocator(),
        \\fn g(a: f32, b: vec2u) -> f32 { return a; }
        \\fn h() { }
        \\fn f(x: u32) { let a = max(g(1, vec2(x)), 1.0); h(); g(2.5, vec2u()); }
    );
    var pool = p.checked.pool;
    const g0 = callNamed(p.tree, "g", 0);
    try std.testing.expectEqual(TypeId.f32, p.checked.node_types[g0]);
    try std.testing.expectEqual(TypeId.f32, p.checked.node_types[callNamed(p.tree, "max", 0)]);
    const one = p.checked.adjusted.get(argNode(p.tree, g0, 0)).?;
    try std.testing.expectEqual(TypeId.f32, one.ty);
    try std.testing.expect(one.value.?.eql(.{ .f32 = 1 }));
    try std.testing.expectEqual(try pool.vec(2, .u32), p.checked.node_types[argNode(p.tree, g0, 1)]);
    // A call has no value: the result of a call is never a constant.
    try std.testing.expect(!p.checked.values.contains(g0));
    // A function without a result has none, which only a call statement may use.
    try std.testing.expectEqual(TypeId.invalid, p.checked.node_types[callNamed(p.tree, "h", 0)]);
}

test "a function is checked after the functions it calls" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const scalar = try checkWith(a, a, "fn f() { let x = g(); } fn g() -> i32 { let y: u32 = 1i; return 1; }");
    try std.testing.expectEqualStrings("cannot initialize 'let' of type 'u32' with value of type 'i32'", scalar.diagnostic.?.message);
    const local = try checkWith(a, a, "fn g() -> u32 { return 1; } fn f() { var a: array<f32, g()>; }");
    try std.testing.expectEqualStrings("array count must evaluate to a constant integer expression or override variable", local.diagnostic.?.message);
}

test "a template argument that is a value is not a type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const checked = try checkWith(arena.allocator(), arena.allocator(), "const a = vec3<1 + 2>(); ");
    try std.testing.expectEqualStrings("cannot use value of type 'abstract-int' as type", checked.diagnostic.?.message);
    try std.testing.expectEqual(@as(u32, 15), checked.diagnostic.?.span.start);
    const call_arg = try checkWith(arena.allocator(), arena.allocator(), "fn g() -> f32 { return 1; } fn f() { let a = vec3<1 + g()>(); }");
    try std.testing.expectEqualStrings("cannot use value of type 'f32' as type", call_arg.diagnostic.?.message);
}

test "the first non-constant sub-expression is where a const initializer fails" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn f(x: f32) { const a = max(1.0, sqrt(abs(x))); }";
    const checked = try checkWith(arena.allocator(), arena.allocator(), text);
    try std.testing.expectEqualStrings("const initializer requires a const-expression, but expression is a runtime-expression", checked.diagnostic.?.message);
    try std.testing.expectEqual(@as(u32, @intCast(std.mem.indexOf(u8, text, "x)").?)), checked.diagnostic.?.span.start);
}

/// The diagnostic of checking `text`, which must be an error.
fn failure(arena: Allocator, text: []const u8) !diag.Diagnostic {
    const checked = try checkWith(arena, arena, text);
    return checked.diagnostic.?;
}

test "assigning to a let, const or parameter names where it was declared" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const let = try failure(a, "fn f() { let i = 1; i = 2; }");
    try std.testing.expectEqualStrings("cannot assign to 'let i'", let.message);
    try std.testing.expectEqual(@as(usize, 2), let.notes.len);
    try std.testing.expectEqualStrings("'let' variables are immutable", let.notes[0].message);
    try std.testing.expectEqualStrings("'let i' declared here", let.notes[1].message);
    try std.testing.expectEqual(@as(u32, 13), let.notes[1].span.start);

    const param = try failure(a, "fn f(p: i32) { p = 1; }");
    try std.testing.expectEqualStrings("cannot assign to parameter 'p'", param.message);
    try std.testing.expectEqualStrings("parameters are immutable", param.notes[0].message);
    try std.testing.expectEqualStrings("parameter 'p' declared here", param.notes[1].message);

    const constant = try failure(a, "fn f() { const c = 1; c = 2; }");
    try std.testing.expectEqualStrings("cannot assign to 'const c'", constant.message);
    try std.testing.expectEqualStrings("'const c' declared here", constant.notes[1].message);

    // Through a member or an index the message is about the value, and the notes still name the declaration.
    const part = try failure(a, "fn f() { let v = vec2f(); v.x = 1.0; }");
    try std.testing.expectEqualStrings("cannot assign to value of type 'f32'", part.message);
    try std.testing.expectEqualStrings("'let v' declared here", part.notes[1].message);
    const param_part = try failure(a, "fn f(v: vec2f) { v[0] = 1.0; }");
    try std.testing.expectEqualStrings("cannot assign to value of type 'f32'", param_part.message);
    try std.testing.expectEqualStrings("parameter 'v' declared here", param_part.notes[1].message);

    const increment = try failure(a, "fn f() { let i = 1; i++; }");
    try std.testing.expectEqualStrings("cannot modify 'let'", increment.message);
    try std.testing.expectEqualStrings("'let i' declared here", increment.notes[0].message);
    const increment_param = try failure(a, "fn f(p: i32) { p++; }");
    try std.testing.expectEqualStrings("cannot modify function parameter", increment_param.message);
    const increment_part = try failure(a, "fn f(v: vec2i) { v.x++; }");
    try std.testing.expectEqualStrings("cannot modify value of type 'i32'", increment_part.message);
    const increment_let_part = try failure(a, "fn f() { let v = vec2i(); v.x++; }");
    try std.testing.expectEqualStrings("cannot modify value of type 'i32'", increment_let_part.message);
    try std.testing.expectEqual(@as(usize, 1), increment_let_part.notes.len);
    const call = try failure(a, "fn g() -> i32 { return 1; } fn f() { g() = 1; }");
    try std.testing.expectEqual(@as(usize, 0), call.notes.len);
}

test "a stage error names the calls that lead from the entry point to it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\fn g() { discard; }
        \\fn h() { g(); }
        \\@compute @workgroup_size(1) fn main() { h(); }
    ;
    const d = try failure(a, text);
    try std.testing.expectEqualStrings("discard statement cannot be used in compute pipeline stage", d.message);
    try std.testing.expectEqual(@as(usize, 3), d.notes.len);
    try std.testing.expectEqualStrings("called by function 'g'", d.notes[0].message);
    try std.testing.expectEqualStrings("called by function 'h'", d.notes[1].message);
    try std.testing.expectEqualStrings("called by entry point 'main'", d.notes[2].message);
    try std.testing.expectEqualStrings("fn g", text[d.notes[0].span.start..][0..d.notes[0].span.len]);
    try std.testing.expectEqualStrings("fn main", text[d.notes[2].span.start..][0..d.notes[2].span.len]);
    // Used directly by the entry point there is no chain; a function no entry point reaches is not judged; fragment is fine.
    const direct = try failure(a, "@vertex fn v() { discard; }");
    try std.testing.expectEqual(@as(usize, 0), direct.notes.len);
    _ = try checkTree(a, "fn k() { discard; } fn m() { k(); } @fragment fn fs() { m(); } @compute @workgroup_size(1) fn cs() { }");
    // Two entry points reach the same function: the first one to be wrong is reported.
    const two = try failure(a, "fn k() { discard; } @fragment fn fs() { k(); } @vertex fn vs() -> @builtin(position) vec4f { k(); return vec4f(); }");
    try std.testing.expectEqualStrings("discard statement cannot be used in vertex pipeline stage", two.message);
}

test "a compute-only built-in in another stage is blamed at its call, after a variable the stage may not use, as Tint does" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "@vertex fn vs() -> @builtin(position) vec4f {\n  storageBarrier();\n  return vec4f();\n}";
    const direct = try failure(a, text);
    try std.testing.expectEqualStrings("built-in cannot be used by vertex pipeline stage", direct.message);
    try std.testing.expectEqualStrings("storageBarrier", text[direct.span.start..][0..direct.span.len]);
    const in_fragment = "var<workgroup> x: u32;\n@fragment fn fs() -> @location(0) vec4f {\n  let a = workgroupUniformLoad(&x);\n  return vec4f();\n}";
    try std.testing.expectEqualStrings("var with 'workgroup' address space cannot be used by fragment pipeline stage", (try failure(a, in_fragment)).message);
    const discard = try failure(a, "var<workgroup> x: u32;\n@vertex fn vs() -> @builtin(position) vec4f {\n  discard;\n  let a = x;\n  return vec4f();\n}");
    try std.testing.expectEqualStrings("var with 'workgroup' address space cannot be used by vertex pipeline stage", discard.message);
    _ = try checkTree(a, "var<workgroup> x: u32;\n@compute @workgroup_size(1) fn cs() { workgroupBarrier(); let a = workgroupUniformLoad(&x); }");
}

test "a type with a runtime-sized array is blamed where the array is, with the use as a note" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "struct S { a: u32, b: array<u32> }\nfn f(p: S) { }";
    const d = try failure(a, text);
    try std.testing.expectEqualStrings("runtime-sized arrays must be used with an address space", d.message);
    try std.testing.expectEqualStrings("array<u32>", text[d.span.start..][0..d.span.len]);
    try std.testing.expectEqualStrings("while analyzing structure member S.b", d.notes[0].message);
    try std.testing.expectEqualStrings("while instantiating parameter p", d.notes[1].message);
    const local = try failure(a, "struct S { b: array<u32> } fn f() { var x: S; }");
    try std.testing.expectEqualStrings("runtime-sized arrays cannot be used in the <function> address space", local.message);
    try std.testing.expectEqualStrings("while instantiating 'var' x", local.notes[1].message);
    const result = try failure(a, "struct S { b: array<u32> } fn f() -> S { }");
    try std.testing.expectEqualStrings("while instantiating return type for f", result.notes[1].message);
    // A runtime-sized array in a storage buffer is what the language is for.
    _ = try checkTree(a, "struct S { n: u32, b: array<u32> } @group(0) @binding(0) var<storage, read_write> s: S; fn f() { s.b[0] = s.n; let p = &s.b; }");
}

test "an array of 65536 elements or more is blamed where it is instantiated, with the notes Tint gives" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const struct_text = "struct A { a: array<f32, 70000> }\nstruct B { x: f32, y: A }\nvar<private> v: B;";
    const d = try failure(a, struct_text);
    try std.testing.expectEqualStrings("array count (70000) must be less than 65536", d.message);
    try std.testing.expectEqualStrings("array<f32, 70000>", struct_text[d.span.start..][0..d.span.len]);
    try std.testing.expectEqual(@as(usize, 3), d.notes.len);
    try std.testing.expectEqualStrings("while analyzing structure member A.a", d.notes[0].message);
    try std.testing.expectEqualStrings("while analyzing structure member B.y", d.notes[1].message);
    try std.testing.expectEqualStrings("while instantiating 'var' v", d.notes[2].message);
    try std.testing.expectEqualStrings("var<private> v: B", struct_text[d.notes[2].span.start..][0..d.notes[2].span.len]);
    const plain_text = "fn f() { var a: array<array<f32, 65536>, 2>; }";
    const plain = try failure(a, plain_text);
    try std.testing.expectEqualStrings("array count (65536) must be less than 65536", plain.message);
    try std.testing.expectEqualStrings("array<array<f32, 65536>, 2>", plain_text[plain.span.start..][0..plain.span.len]);
    try std.testing.expectEqualStrings("while instantiating 'var' a", plain.notes[0].message);
    try std.testing.expectEqualStrings("var a: array<array<f32, 65536>, 2>", plain_text[plain.notes[0].span.start..][0..plain.notes[0].span.len]);
    const inferred = try failure(a, "fn f() { var x = array<f32, 65536>(); }");
    try std.testing.expectEqualStrings("var x", "fn f() { var x = array<f32, 65536>(); }"[inferred.span.start..][0..inferred.span.len]);
    const param = try failure(a, "fn f(p: array<f32, 65536>) {}");
    try std.testing.expectEqualStrings("while instantiating parameter p", param.notes[0].message);
    const ret = try failure(a, "struct A { a: array<f32, 65536> } fn f() -> A { return A(); }");
    try std.testing.expectEqualStrings("while instantiating return type for f", ret.notes[1].message);
    const module_const = try failure(a, "const k = array<f32, 65536>();");
    try std.testing.expectEqualStrings("while instantiating 'const' k", module_const.notes[0].message);
    try std.testing.expectEqualStrings("const k = array<f32, 65536>()", "const k = array<f32, 65536>();"[module_const.span.start..][0..module_const.span.len]);
    // Below the limit, in a storage buffer, as a plain result type, or never instantiated, an array is fine.
    _ = try checkTree(a, "struct S { a: array<f32, 70000> } @group(0) @binding(0) var<storage, read_write> s: S; var<private> p: array<f32, 65535>; fn f() -> array<f32, 65536> { return array<f32, 65536>(); } fn g() { let x = array<f32, 65536>()[0]; }");
}

test "break and continue are legal in loop bodies only, and loops that cannot exit are errors" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    _ = try checkTree(a, "fn f() { for (var i = 0; i < 2; i++) { if (i == 1) { continue; } { break; } } }");
    const outside = try failure(a, "fn f() { for (var i = 0; i < 2; i++) { } continue; }");
    try std.testing.expectEqualStrings("continue statement must be in a loop", outside.message);
    // The spec's behaviors: a loop with no way out has no behavior at all, which is an error.
    const forever = try failure(a, "fn f() { for (;;) { } }");
    try std.testing.expectEqualStrings("for-loop does not exit", forever.message);
    _ = try checkTree(a, "fn f() { for (;;) { break; } }");
    _ = try checkTree(a, "fn f() -> i32 { for (;;) { break; } return 1; }");
    // By the spec the loop never falls off the end, but naga's analysis cannot see that.
    const naga_only = try failure(a, "fn f() -> i32 { for (;;) { return 1; } }");
    try std.testing.expectEqualStrings("missing return at end of function", naga_only.message);
}

test "a var template argument that is a value, not a name, is refused" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const texts = [_][]const u8{ "var<private, 1> x: i32;", "var<1> x: i32;", "fn f() { var<1 + 1> x: i32; }" };
    const words = [_][]const u8{ "access", "address space", "address space" };
    for (texts, words) |text, word| {
        const d = try failure(arena.allocator(), text);
        const want = try std.fmt.allocPrint(arena.allocator(), "cannot use value of type 'abstract-int' as {s}", .{word});
        try std.testing.expectEqualStrings(want, d.message);
    }
}
