//! Lowering: the typed tree to the IR (`ir.zig`). It runs after the checker accepted the module, so it cannot fail: it reads the
//! checker's side tables (`node_types`, `values`, `adjusted`, `interface`) and builds instructions.
//!
//! The rules (docs/design/wgsl-front-end.md, "IR"):
//! - A constant expression becomes one `constant`; `adjusted` says what a consumer sees (the load rule, abstract operands made concrete).
//! - `let` names its initializer's instruction and emits nothing; `const` is inlined; a `var` is a local (or a global) whose
//!   declaration is a `store`, of the zero value when it has no initializer.
//! - `for` becomes `loop { if (!cond) { break } body } continuing { update }`; `a && b` stores `a` in a bool local and runs
//!   `if (a) { store b }`, `||` the same with `!a`.
//! - `x op= y` and `x++` evaluate the left side's pointer once; a single-component store goes through `access_const` on the
//!   vector's pointer; a scalar meeting a vector is `splat`.
//! - Statements after a terminator are dropped, and a function without a result gets a final `return`.
const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const check = @import("check.zig");
const consteval = @import("consteval.zig");
const diag = @import("diag.zig");
const ir = @import("ir.zig");
const resolve = @import("resolve.zig");
const source = @import("source.zig");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Index = ast.Index;
const InstId = ir.InstId;
const TypeId = types.TypeId;
const Value = ir.Value;

/// What lowering produced: the module, or the diagnostic for a statement the front end does not support, which the checker
/// would have refused (so `compile` never sees one).
pub const Outcome = struct { module: ?ir.Module = null, diagnostic: ?diag.Diagnostic = null };

/// Lowers a module that `check.check` accepted (no diagnostic); the checker's tables are consumed (the type pool grows).
/// Everything is allocated from `gpa`, an arena.
pub fn lower(gpa: Allocator, tree: ast.Ast, res: resolve.Resolution, checked: check.Checked) Allocator.Error!Outcome {
    var l: Lowerer = .{ .gpa = gpa, .tree = tree, .res = res, .checked = checked, .pool = checked.pool };
    const m = l.module() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unsupported => return .{ .diagnostic = l.refused },
    };
    return .{ .module = m };
}

/// A scalar constant by type and bits, for sharing equal ones.
const ScalarKey = struct { type: TypeId, bits: u64 };

/// The integer `n` as a value of the integer scalar type `scalar` (`-1` only for a signed one).
fn intOf(scalar: TypeId, n: i64) Value {
    return switch (scalar) {
        .i32 => .{ .i32 = @intCast(n) },
        .u32 => .{ .u32 = @intCast(n) },
        .i64 => .{ .i64 = n },
        else => .{ .u64 = @intCast(n) },
    };
}

/// Whether the integer value `v` is `n`.
fn isIntegerValue(v: Value, n: i64) bool {
    return switch (v) {
        .i32 => |x| x == n,
        .u32 => |x| x == n,
        .i64 => |x| x == n,
        .u64 => |x| n >= 0 and x == n,
        else => false,
    };
}

const Lowerer = struct {
    gpa: Allocator,
    tree: ast.Ast,
    res: resolve.Resolution,
    checked: check.Checked,
    pool: types.Pool,
    constants: std.ArrayList(ir.Const) = .empty,
    scalars: std.AutoHashMapUnmanaged(ScalarKey, ir.ConstId) = .empty,
    /// `var_decl` node to global, `fn_decl` node to function.
    global_of: std.AutoHashMapUnmanaged(Index, ir.GlobalId) = .empty,
    func_of: std.AutoHashMapUnmanaged(Index, ir.FuncId) = .empty,
    // The function being lowered.
    insts: std.ArrayList(ir.Inst) = .empty,
    locals: std.ArrayList(ir.Local) = .empty,
    /// The blocks being filled, innermost last.
    blocks: std.ArrayList(std.ArrayList(InstId)) = .empty,
    /// `let` and parameter declaration to the instruction that holds the value; `var` declaration to local.
    value_of: std.AutoHashMapUnmanaged(Index, InstId) = .empty,
    local_of: std.AutoHashMapUnmanaged(Index, ir.LocalId) = .empty,
    /// Set along with `error.Unsupported`.
    refused: ?diag.Diagnostic = null,

    const Error = Allocator.Error || error{Unsupported};

    // ---- module ----

    fn module(l: *Lowerer) Error!ir.Module {
        const iface = l.checked.interface;
        const globals = try l.gpa.alloc(ir.Global, iface.globals.len);
        for (iface.globals, globals, 0..) |g, *out, i| {
            try l.global_of.put(l.gpa, g.node, @intCast(i));
            const v = l.tree.extraData(ast.VarDecl, l.tree.data(g.node).lhs);
            var init: ?ir.ConstId = null;
            if (g.space == .private) {
                // A module-scope initializer is a constant expression; without one the variable starts as zero.
                init = try l.constant(g.type, if (v.init != ast.none) l.constValue(v.init).? else try l.zero(g.type));
            }
            out.* = .{
                .name = l.tree.tokenText(v.name_token),
                .space = g.space,
                .access = g.access,
                .type = g.type,
                .binding = g.binding,
                .init = init,
                .span = l.tree.tokens[v.name_token].span(),
            };
        }
        var fn_nodes: std.ArrayList(Index) = .empty;
        for (l.res.order) |node| if (l.tree.tag(node) == .fn_decl) {
            try l.func_of.put(l.gpa, node, @intCast(fn_nodes.items.len));
            try fn_nodes.append(l.gpa, node);
        };
        const functions = try l.gpa.alloc(ir.Function, fn_nodes.items.len);
        for (fn_nodes.items, functions) |node, *out| out.* = try l.function(node);
        const entries = try l.gpa.alloc(ir.EntryPoint, iface.entry_points.len);
        for (iface.entry_points, entries) |ep, *out| {
            const uses = try l.usesOf(functions, globals, l.func_of.get(ep.function).?);
            const f = l.tree.extraData(ast.FnDecl, l.tree.data(ep.function).lhs);
            out.* = .{
                .name = l.tree.tokenText(f.name_token),
                .stage = ep.stage,
                .function = l.func_of.get(ep.function).?,
                .workgroup_size = ep.workgroup_size,
                .inputs = ep.inputs,
                .outputs = ep.outputs,
                .resources = uses.resources,
                .immediate = uses.immediate,
            };
        }
        return .{ .types = l.pool, .constants = l.constants.items, .globals = globals, .functions = functions, .entry_points = entries, .requires = l.res.requires };
    }

    /// The bound globals that the instructions of function `entry` and of the functions it calls refer to, in increasing order,
    /// and the `immediate` one among the globals they refer to (the checker allows one). (Statements after a `return` were not
    /// lowered, so a global only they name is not used.)
    fn usesOf(l: *Lowerer, functions: []const ir.Function, globals: []const ir.Global, entry: ir.FuncId) Error!struct { resources: []const ir.GlobalId, immediate: ?ir.GlobalId } {
        const reached = try l.gpa.alloc(bool, functions.len);
        @memset(reached, false);
        const used = try l.gpa.alloc(bool, globals.len);
        @memset(used, false);
        reached[entry] = true;
        var f: usize = entry + 1;
        while (f > 0) { // callees have smaller ids, so one pass downwards sees every caller before its callees
            f -= 1;
            if (!reached[f]) continue;
            for (functions[f].insts) |in| switch (in.op) {
                .call => |c| reached[c.func] = true,
                .global_ptr => |g| used[g] = true,
                else => {},
            };
        }
        var out: std.ArrayList(ir.GlobalId) = .empty;
        var immediate: ?ir.GlobalId = null;
        for (used, globals, 0..) |u, g, i| {
            if (u and g.binding != null) try out.append(l.gpa, @intCast(i));
            if (u and g.space == .immediate) immediate = @intCast(i);
        }
        return .{ .resources = out.items, .immediate = immediate };
    }

    /// The constant value of the expression `node` as its consumer sees it; null when it is not a constant.
    fn constValue(l: *const Lowerer, node: Index) ?Value {
        if (l.checked.adjusted.get(node)) |a| if (a.value) |v| return v;
        return l.checked.values.get(node);
    }

    fn zero(l: *Lowerer, ty: TypeId) Error!Value {
        var ctx: consteval.Ctx = .{ .gpa = l.gpa };
        return consteval.zero(&ctx, &l.pool, ty);
    }

    /// The constant `v` of type `ty`; equal scalars share one entry.
    fn constant(l: *Lowerer, ty: TypeId, v: Value) Error!ir.ConstId {
        const bits: ?u64 = switch (v) {
            .bool => |x| @intFromBool(x),
            .i32 => |x| @as(u32, @bitCast(x)),
            .u32 => |x| x,
            .i64 => |x| @bitCast(x),
            .u64 => |x| x,
            .f32 => |x| @as(u32, @bitCast(x)),
            .f16 => |x| @as(u16, @bitCast(x)),
            else => null,
        };
        if (bits) |b| if (l.scalars.get(.{ .type = ty, .bits = b })) |id| return id;
        const id: ir.ConstId = @intCast(l.constants.items.len);
        try l.constants.append(l.gpa, .{ .type = ty, .value = v });
        if (bits) |b| try l.scalars.put(l.gpa, .{ .type = ty, .bits = b }, id);
        return id;
    }

    // ---- functions ----

    fn function(l: *Lowerer, node: Index) Error!ir.Function {
        const f = l.tree.extraData(ast.FnDecl, l.tree.data(node).lhs);
        l.insts = .empty;
        l.locals = .empty;
        l.blocks = .empty;
        l.value_of = .empty;
        l.local_of = .empty;
        const param_nodes = l.tree.list(f.params_start, f.params_end);
        const params = try l.gpa.alloc(ir.Param, param_nodes.len);
        for (param_nodes, params) |p, *out| {
            out.* = .{ .name = l.tree.tokenText(l.tree.mainToken(p)), .type = l.checked.node_types[p], .span = l.tree.mainSpan(p) };
        }
        const declared = l.checked.node_types[node];
        try l.beginBlock();
        for (param_nodes, params, 0..) |p, param, i| {
            try l.value_of.put(l.gpa, p, try l.emit(param.type, l.tree.mainSpan(p), .{ .param = @intCast(i) }));
        }
        try l.block(f.body);
        if (declared == .invalid and !l.terminated()) _ = try l.emit(null, l.tree.mainSpan(f.body), .{ .return_ = null });
        return .{
            .name = l.tree.tokenText(f.name_token),
            .params = params,
            .result = if (declared == .invalid) null else declared,
            .locals = l.locals.items,
            .insts = l.insts.items,
            .body = l.endBlock(),
            .span = l.tree.mainSpan(node),
        };
    }

    // ---- emitting ----

    fn beginBlock(l: *Lowerer) Error!void {
        try l.blocks.append(l.gpa, .empty);
    }

    fn endBlock(l: *Lowerer) ir.Block {
        return l.blocks.pop().?.items;
    }

    fn emit(l: *Lowerer, ty: ?TypeId, span: source.Span, op: ir.Op) Error!InstId {
        const id = try l.reserve(span);
        l.insts.items[id] = .{ .op = op, .span = span, .type = ty };
        return id;
    }

    /// An instruction slot at the end of the current block, to be filled in once its nested blocks are lowered.
    fn reserve(l: *Lowerer, span: source.Span) Error!InstId {
        const id: InstId = @intCast(l.insts.items.len);
        try l.insts.append(l.gpa, .{ .op = .discard, .span = span, .type = null });
        try l.blocks.items[l.blocks.items.len - 1].append(l.gpa, id);
        return id;
    }

    fn typeOf(l: *const Lowerer, id: InstId) TypeId {
        return l.insts.items[id].type.?;
    }

    /// Whether the current block already ends with a terminator, so nothing more can be added to it.
    fn terminated(l: *const Lowerer) bool {
        const b = l.blocks.items[l.blocks.items.len - 1].items;
        return b.len > 0 and l.insts.items[b[b.len - 1]].op.isTerminator();
    }

    fn addLocal(l: *Lowerer, name: []const u8, ty: TypeId, span: source.Span) Error!ir.LocalId {
        try l.locals.append(l.gpa, .{ .name = name, .type = ty, .span = span });
        return @intCast(l.locals.items.len - 1);
    }

    fn localPtr(l: *Lowerer, local: ir.LocalId, span: source.Span) Error!InstId {
        const ty = try l.pool.ptr(.function, l.locals.items[local].type, .read_write);
        return l.emit(ty, span, .{ .local_ptr = local });
    }

    fn constInst(l: *Lowerer, ty: TypeId, v: Value, span: source.Span) Error!InstId {
        return l.emit(ty, span, .{ .constant = try l.constant(ty, v) });
    }

    fn load(l: *Lowerer, ptr: InstId, span: source.Span) Error!InstId {
        return l.emit(l.pool.get(l.typeOf(ptr)).ptr.store, span, .{ .load = ptr });
    }

    fn splat(l: *Lowerer, scalar: InstId, vec_ty: TypeId, span: source.Span) Error!InstId {
        return l.emit(vec_ty, span, .{ .splat = scalar });
    }

    // ---- statements ----

    /// A construct the checker would have refused: lowering stops with its diagnostic.
    fn refuse(l: *Lowerer, node: Index, what: []const u8) Error {
        l.refused = .{ .span = l.tree.mainSpan(node), .message = try diag.unsupportedMessage(l.gpa, what) };
        return error.Unsupported;
    }

    fn block(l: *Lowerer, node: Index) Error!void {
        const b = l.tree.extraData(ast.Block, l.tree.data(node).lhs);
        try l.statements(b.stmts_start, b.stmts_end);
    }

    fn statements(l: *Lowerer, start: u32, end: u32) Error!void {
        for (l.tree.list(start, end)) |s| {
            if (l.terminated()) return;
            try l.statement(s);
        }
    }

    fn statement(l: *Lowerer, node: Index) Error!void {
        const d = l.tree.data(node);
        const span = l.tree.mainSpan(node);
        switch (l.tree.tag(node)) {
            .block => try l.block(node),
            .var_decl => {
                const v = l.tree.extraData(ast.VarDecl, d.lhs);
                const ty = l.pool.get(l.checked.node_types[node]).ref.store;
                const local = try l.addLocal(l.tree.tokenText(v.name_token), ty, span);
                try l.local_of.put(l.gpa, node, local);
                const init = if (v.init != ast.none) try l.value(v.init) else try l.constInst(ty, try l.zero(ty), span);
                _ = try l.emit(null, span, .{ .store = .{ .ptr = try l.localPtr(local, span), .value = init } });
            },
            .let_decl => {
                const v = l.tree.extraData(ast.ValueDecl, d.lhs);
                try l.value_of.put(l.gpa, node, try l.value(v.init));
            },
            .return_stmt => _ = try l.emit(null, span, .{ .return_ = if (d.lhs != ast.none) try l.value(d.lhs) else null }),
            .if_stmt => {
                const s = l.tree.extraData(ast.If, d.lhs);
                const cond = try l.value(s.cond);
                const id = try l.reserve(span);
                try l.beginBlock();
                try l.block(s.then);
                const then = l.endBlock();
                try l.beginBlock();
                if (s.otherwise != ast.none) try l.statement(s.otherwise);
                const otherwise = l.endBlock();
                l.insts.items[id].op = .{ .if_ = .{ .cond = cond, .then = then, .else_ = otherwise } };
            },
            .for_stmt => try l.forLoop(node),
            .break_stmt => _ = try l.emit(null, span, .break_),
            .continue_stmt => _ = try l.emit(null, span, .continue_),
            .discard_stmt => _ = try l.emit(null, span, .discard),
            .assign => try l.assign(node),
            .increment, .decrement => {
                const ptr = try l.natural(d.lhs);
                const cur = try l.load(ptr, span);
                const ty = l.typeOf(cur);
                const one = try l.constInst(ty, intOf(ty, 1), span);
                const op: ir.BinaryOp = if (l.tree.tag(node) == .increment) .add else .sub;
                const next = try l.emit(ty, span, .{ .binary = .{ .op = op, .lhs = cur, .rhs = one } });
                _ = try l.emit(null, span, .{ .store = .{ .ptr = ptr, .value = next } });
            },
            .call_stmt => _ = try l.natural(d.lhs),
            .empty, .const_decl => {}, // `const` is inlined
            .while_stmt => return l.refuse(node, "while"),
            .loop_stmt => return l.refuse(node, "loop"),
            .switch_stmt => return l.refuse(node, "switch"),
            .phony_assign => return l.refuse(node, "phony assignment"),
            // Not statements.
            .root, .enable_directive, .requires_directive, .diagnostic_directive, .fn_decl, .fn_param, .override_decl, .alias_decl, .struct_decl, .struct_member, .const_assert, .attr, .attr_args, .attr_diagnostic, .ident, .call, .int_literal, .float_literal, .bool_literal, .paren, .unary, .binary, .member, .index, .continuing, .case_clause, .default_clause, .default_selector => return l.refuse(node, "statement"),
        }
    }

    /// `for (init; cond; update) body` as `init; loop { if (!cond) { break } body } continuing { update }`.
    fn forLoop(l: *Lowerer, node: Index) Error!void {
        const s = l.tree.extraData(ast.For, l.tree.data(node).lhs);
        const span = l.tree.mainSpan(node);
        if (s.init != ast.none) try l.statement(s.init);
        const id = try l.reserve(span);
        try l.beginBlock();
        if (s.cond != ast.none) {
            const cond = try l.value(s.cond);
            const not = try l.emit(.bool, span, .{ .unary = .{ .op = .not, .arg = cond } });
            const guard = try l.reserve(span);
            try l.beginBlock();
            _ = try l.emit(null, span, .break_);
            const leave = l.endBlock();
            l.insts.items[guard].op = .{ .if_ = .{ .cond = not, .then = leave, .else_ = &.{} } };
        }
        try l.block(s.body);
        const body = l.endBlock();
        try l.beginBlock();
        if (s.update != ast.none) try l.statement(s.update);
        const continuing = l.endBlock();
        l.insts.items[id].op = .{ .loop = .{ .body = body, .continuing = continuing } };
    }

    fn assign(l: *Lowerer, node: Index) Error!void {
        const d = l.tree.data(node);
        const span = l.tree.mainSpan(node);
        const ptr = try l.natural(d.lhs);
        var stored: InstId = undefined;
        if (l.tree.tokenTag(l.tree.mainToken(node)) == .eq) {
            stored = try l.value(d.rhs);
        } else {
            const cur = try l.load(ptr, span);
            stored = try l.binaryOp(check.Checker.compoundOp(l.tree.tokenTag(l.tree.mainToken(node))), cur, try l.value(d.rhs), span);
        }
        _ = try l.emit(null, span, .{ .store = .{ .ptr = ptr, .value = stored } });
    }

    // ---- expressions ----

    /// The value of `node` as its consumer sees it: constants folded, the load rule and conversions applied.
    fn value(l: *Lowerer, node: Index) Error!InstId {
        const span = l.tree.mainSpan(node);
        const adj = l.checked.adjusted.get(node);
        const nat = l.checked.node_types[node];
        if (adj) |a| if (a.value) |v| return l.constInst(a.ty, v, span);
        if (l.checked.values.get(node)) |v| {
            std.debug.assert(!l.pool.isAbstract(nat)); // a consumer that wants a value converted an abstract constant
            return l.constInst(nat, v, span);
        }
        const id = try l.natural(node);
        if (nat != .invalid and l.pool.isRef(nat)) return l.load(id, span);
        return id;
    }

    /// `node` as it is: a pointer for a reference, else its value; constants folded. A constant abstract value was made concrete
    /// by the checker (`adjusted`) wherever it is not used as written.
    fn operand(l: *Lowerer, node: Index) Error!InstId {
        if (l.constValue(node)) |v| {
            const ty = if (l.checked.adjusted.get(node)) |a| a.ty else l.checked.node_types[node];
            std.debug.assert(!l.pool.isAbstract(ty));
            return l.constInst(ty, v, l.tree.mainSpan(node));
        }
        return l.natural(node);
    }

    /// The constant index of an `a[i]`, null when `i` is not a constant.
    fn constIndex(l: *Lowerer, node: Index) ?u32 {
        const v = l.constValue(node) orelse return null;
        // The checker converts an index to `i32` or `u32`.
        return switch (v) {
            .i32 => |x| @intCast(x),
            else => v.u32,
        };
    }

    fn natural(l: *Lowerer, node: Index) Error!InstId {
        const d = l.tree.data(node);
        const span = l.tree.mainSpan(node);
        switch (l.tree.tag(node)) {
            .paren => return l.operand(d.lhs),
            .ident => return l.identifier(node),
            .unary => switch (l.tree.tokenTag(l.tree.mainToken(node))) {
                .amp => return l.operand(d.lhs),
                .star => return l.value(d.lhs),
                else => |t| {
                    const arg = try l.value(d.lhs);
                    const op: ir.UnaryOp = if (t == .minus) .neg else if (t == .bang) .not else .complement;
                    return l.emit(l.typeOf(arg), span, .{ .unary = .{ .op = op, .arg = arg } });
                },
            },
            .binary => return l.binaryChain(node),
            .member => return l.member(node),
            .index => return l.index(node),
            else => return l.callExpr(node), // call
        }
    }

    fn identifier(l: *Lowerer, node: Index) Error!InstId {
        const decl = l.res.refs[node].?.decl;
        const span = l.tree.mainSpan(node);
        if (l.tree.tag(decl) != .var_decl) return l.value_of.get(decl).?;
        if (l.global_of.get(decl)) |g| {
            const global = l.checked.interface.globals[g];
            return l.emit(try l.pool.ptr(global.space, global.type, global.access), span, .{ .global_ptr = g });
        }
        return l.localPtr(l.local_of.get(decl).?, span);
    }

    fn binaryOp(l: *Lowerer, op: builtins.BinaryOp, lhs_in: InstId, rhs_in: InstId, span: source.Span) Error!InstId {
        const resolution = (try builtins.resolveBinary(&l.pool, op, l.typeOf(lhs_in), l.typeOf(rhs_in))).?;
        var lhs = lhs_in;
        var rhs = rhs_in;
        switch (resolution.shape) {
            .vec_scalar => rhs = try l.splat(rhs, l.typeOf(lhs), span),
            .scalar_vec => lhs = try l.splat(lhs, l.typeOf(rhs), span),
            else => {},
        }
        // WGSL defines what SPIR-V leaves undefined: integer division by zero, overflow, and shifts by the bit width or more.
        if ((op == .div or op == .rem) and !l.pool.isFloat(l.pool.scalarOf(l.typeOf(rhs)).?)) rhs = try l.safeDivisor(lhs, rhs, span);
        if (op == .shl or op == .shr) rhs = try l.shiftAmount(l.typeOf(lhs), rhs, span);
        return l.emit(resolution.result, span, .{ .binary = .{ .op = ir.BinaryOp.fromWgsl(op).?, .lhs = lhs, .rhs = rhs } });
    }

    /// The bool type (a vector of it, for a vector) with the shape of `ty`.
    fn boolLike(l: *Lowerer, ty: TypeId) Error!TypeId {
        return switch (l.pool.get(ty)) {
            .vec => |v| l.pool.vec(v.n, .bool),
            else => .bool,
        };
    }

    /// A constant of the scalar or vector type `ty` (a splat for a vector) whose components are all `scalar`.
    fn shaped(l: *Lowerer, ty: TypeId, scalar: Value, span: source.Span) Error!InstId {
        switch (l.pool.get(ty)) {
            .vec => |v| {
                const elem = try l.gpa.create(Value);
                elem.* = scalar;
                return l.constInst(ty, .{ .splat = .{ .elem = elem, .count = v.n } }, span);
            },
            else => return l.constInst(ty, scalar, span),
        }
    }

    /// The scalar a constant instruction holds, or that of a splat of a constant; null for anything else.
    fn constScalar(l: *const Lowerer, id: InstId) ?Value {
        var in = l.insts.items[id];
        if (in.op == .splat) in = l.insts.items[in.op.splat];
        if (in.op != .constant) return null;
        const v = l.constants.items[in.op.constant].value;
        return if (v == .splat) v.splat.elem.* else v;
    }

    /// `rhs`, unless it can be zero (or -1 under `lhs` = the most negative `i32`): then `rhs` with 1 for the offending components,
    /// which makes `lhs / rhs` be `lhs` and `lhs % rhs` be 0, as WGSL says.
    fn safeDivisor(l: *Lowerer, lhs: InstId, rhs: InstId, span: source.Span) Error!InstId {
        const ty = l.typeOf(rhs);
        const scalar = l.pool.scalarOf(ty).?;
        const signed = scalar == .i32 or scalar == .i64;
        if (l.constScalar(rhs)) |c| {
            if (!isIntegerValue(c, 0) and !(signed and isIntegerValue(c, -1))) return rhs;
        }
        const flag = try l.boolLike(ty);
        const one = intOf(scalar, 1);
        const none = intOf(scalar, 0);
        var bad = try l.emit(flag, span, .{ .binary = .{ .op = .eq, .lhs = rhs, .rhs = try l.shaped(ty, none, span) } });
        if (signed) {
            const minus_one = try l.emit(flag, span, .{ .binary = .{ .op = .eq, .lhs = rhs, .rhs = try l.shaped(ty, intOf(scalar, -1), span) } });
            const most_negative = try l.emit(flag, span, .{ .binary = .{ .op = .eq, .lhs = lhs, .rhs = try l.shaped(ty, if (scalar == .i64) .{ .i64 = std.math.minInt(i64) } else .{ .i32 = std.math.minInt(i32) }, span) } });
            const overflow = try l.emit(flag, span, .{ .binary = .{ .op = .bit_and, .lhs = minus_one, .rhs = most_negative } });
            bad = try l.emit(flag, span, .{ .binary = .{ .op = .bit_or, .lhs = bad, .rhs = overflow } });
        }
        return l.emit(ty, span, .{ .select = .{ .cond = bad, .if_true = try l.shaped(ty, one, span), .if_false = rhs } });
    }

    /// A shift amount reduced modulo the bit width (32, or 64 for the 64-bit integers) of the shifted operand's type `operand_ty`,
    /// unless it is a constant below it.
    fn shiftAmount(l: *Lowerer, operand_ty: TypeId, amount: InstId, span: source.Span) Error!InstId {
        const scalar = l.pool.scalarOf(operand_ty).?;
        const bits: u32 = if (scalar == .i64 or scalar == .u64) 64 else 32;
        if (l.constScalar(amount)) |c| if (c == .u32 and c.u32 < bits) return amount;
        const ty = l.typeOf(amount);
        return l.emit(ty, span, .{ .binary = .{ .op = .bit_and, .lhs = amount, .rhs = try l.shaped(ty, .{ .u32 = bits - 1 }, span) } });
    }

    /// `i32(x)`, `u32(x)`, `i64(x)` and `u64(x)` for a float `x`: out-of-range values saturate, as WGSL says (SPIR-V leaves them undefined). NaN, whose
    /// result WGSL leaves indeterminate, is tested with `x == x` and made 0; without `SignedZeroInfNanPreserve` a driver may fold
    /// that test (DXC does), so 0 is what the interpreter and lavapipe give, not a guarantee.
    fn floatToInteger(l: *Lowerer, x: InstId, ty: TypeId, span: source.Span) Error!InstId {
        const float_ty = l.typeOf(x);
        const flag = try l.boolLike(float_ty);
        const target = l.pool.scalarOf(ty).?;
        const signed = target == .i32 or target == .i64;
        const wide = target == .i64 or target == .u64;
        const ordered = try l.emit(flag, span, .{ .binary = .{ .op = .eq, .lhs = x, .rhs = x } });
        const clean = try l.emit(float_ty, span, .{ .select = .{ .cond = ordered, .if_true = x, .if_false = try l.shaped(float_ty, .{ .f32 = 0 }, span) } });
        // The largest float below the integer limit is what the convert may take; the limit itself and above is the maximum.
        const low: f32 = if (signed) (if (wide) -9223372036854775808.0 else -2147483648.0) else 0.0;
        const high: f32 = if (wide) (if (signed) 9223371487098961920.0 else 18446742974197923840.0) else (if (signed) 2147483520.0 else 4294967040.0);
        const limit: f32 = if (wide) (if (signed) 9223372036854775808.0 else 18446744073709551616.0) else (if (signed) 2147483648.0 else 4294967296.0);
        const maximum: Value = switch (target) {
            .i32 => .{ .i32 = std.math.maxInt(i32) },
            .u32 => .{ .u32 = std.math.maxInt(u32) },
            .i64 => .{ .i64 = std.math.maxInt(i64) },
            else => .{ .u64 = std.math.maxInt(u64) },
        };
        const args = try l.gpa.dupe(InstId, &.{ clean, try l.shaped(float_ty, .{ .f32 = low }, span), try l.shaped(float_ty, .{ .f32 = high }, span) });
        const clamped = try l.emit(float_ty, span, .{ .builtin = .{ .fn_ = .clamp, .args = args } });
        const converted = try l.emit(ty, span, .{ .convert = clamped });
        const beyond = try l.emit(flag, span, .{ .binary = .{ .op = .ge, .lhs = clean, .rhs = try l.shaped(float_ty, .{ .f32 = limit }, span) } });
        return l.emit(ty, span, .{ .select = .{ .cond = beyond, .if_true = try l.shaped(ty, maximum, span), .if_false = converted } });
    }

    /// `index` clamped into [0, count - 1], as WGSL requires of an out-of-range dynamic index.
    fn clampIndex(l: *Lowerer, index_in: InstId, count: u32, span: source.Span) Error!InstId {
        const index_u32 = if (l.typeOf(index_in) == .u32) index_in else try l.emit(.u32, span, .{ .convert = index_in });
        const args = try l.gpa.dupe(InstId, &.{ index_u32, try l.constInst(.u32, .{ .u32 = count - 1 }, span) });
        return l.emit(.u32, span, .{ .builtin = .{ .fn_ = .min, .args = args } });
    }

    /// A chain `a + b + c ...` is walked iteratively, so its length does not use the stack.
    fn binaryChain(l: *Lowerer, top: Index) Error!InstId {
        var spine: std.ArrayList(Index) = .empty;
        var n = top;
        while (l.tree.tag(n) == .binary and (n == top or l.constValue(n) == null)) {
            try spine.append(l.gpa, n);
            n = l.tree.data(n).lhs;
        }
        var acc = try l.value(n);
        var i = spine.items.len;
        while (i > 0) {
            i -= 1;
            acc = try l.binaryStep(spine.items[i], acc);
        }
        return acc;
    }

    fn binaryStep(l: *Lowerer, node: Index, lhs: InstId) Error!InstId {
        const span = l.tree.mainSpan(node);
        const rhs_node = l.tree.data(node).rhs;
        const op = check.Checker.binaryOpOf(l.tree.tokenTag(l.tree.mainToken(node)));
        if (op != .log_and and op != .log_or) return l.binaryOp(op, lhs, try l.value(rhs_node), span);
        // `a && b`: a bool local holds the result; `b` is only evaluated when `a` does not decide it.
        const tmp = try l.addLocal(if (op == .log_and) "and" else "or", .bool, span);
        const ptr = try l.localPtr(tmp, span);
        _ = try l.emit(null, span, .{ .store = .{ .ptr = ptr, .value = lhs } });
        const cond = if (op == .log_and) lhs else try l.emit(.bool, span, .{ .unary = .{ .op = .not, .arg = lhs } });
        const id = try l.reserve(span);
        try l.beginBlock();
        const rhs = try l.value(rhs_node);
        _ = try l.emit(null, span, .{ .store = .{ .ptr = try l.localPtr(tmp, span), .value = rhs } });
        const then = l.endBlock();
        l.insts.items[id].op = .{ .if_ = .{ .cond = cond, .then = then, .else_ = &.{} } };
        return l.load(try l.localPtr(tmp, span), span);
    }

    /// The type of `part` of the indexed or selected-from type, as a pointer when `base` is one.
    fn partType(l: *Lowerer, base: InstId, part: TypeId) Error!TypeId {
        const bt = l.pool.get(l.typeOf(base));
        if (bt == .ptr) return l.pool.ptr(bt.ptr.space, part, bt.ptr.access);
        return part;
    }

    fn storeOf(l: *const Lowerer, base: InstId) TypeId {
        const bt = l.typeOf(base);
        return if (l.pool.get(bt) == .ptr) l.pool.get(bt).ptr.store else bt;
    }

    fn member(l: *Lowerer, node: Index) Error!InstId {
        const d = l.tree.data(node);
        const span = l.tree.mainSpan(node);
        const base = try l.operand(d.lhs);
        const name = l.tree.tokenText(l.tree.mainToken(node));
        const store = l.storeOf(base);
        if (l.pool.get(store) == .@"struct") {
            // The checker found the member.
            var at: usize = 0;
            var ty: TypeId = .invalid;
            for (l.pool.structInfo(store).members, 0..) |m, i| {
                if (!std.mem.eql(u8, m.name, name)) continue;
                at = i;
                ty = m.type;
            }
            return l.emit(try l.partType(base, ty), span, .{ .access_const = .{ .base = base, .index = @intCast(at) } });
        }
        const vt = l.pool.get(store).vec;
        var comps: [4]u8 = undefined;
        for (name, comps[0..name.len]) |ch, *c| c.* = switch (ch) {
            'x', 'r' => 0,
            'y', 'g' => 1,
            'z', 'b' => 2,
            else => 3,
        };
        if (name.len == 1) {
            return l.emit(try l.partType(base, vt.elem), span, .{ .access_const = .{ .base = base, .index = comps[0] } });
        }
        const whole = if (l.pool.get(l.typeOf(base)) == .ptr) try l.load(base, span) else base;
        return l.emit(try l.pool.vec(@intCast(name.len), vt.elem), span, .{ .swizzle = .{ .base = whole, .comps = comps, .n = @intCast(name.len) } });
    }

    fn index(l: *Lowerer, node: Index) Error!InstId {
        const d = l.tree.data(node);
        const span = l.tree.mainSpan(node);
        const base = try l.operand(d.lhs);
        const store = l.pool.get(l.storeOf(base));
        const element: TypeId = switch (store) {
            .array => |a| a.elem,
            .binding_array => |a| a.elem,
            .vec => |v| v.elem,
            else => try l.pool.vec(store.mat.rows, store.mat.elem),
        };
        const ty = try l.partType(base, element);
        if (l.constIndex(d.rhs)) |i| return l.emit(ty, span, .{ .access_const = .{ .base = base, .index = i } });
        var idx = try l.value(d.rhs);
        // Buffers rely on robust buffer access; every other dynamic index is clamped here.
        const fixed: ?u32 = switch (store) {
            .array => |a| a.count,
            .binding_array => |a| a.count,
            .vec => |v| v.n,
            else => store.mat.cols,
        };
        const bt = l.pool.get(l.typeOf(base));
        const buffer = bt == .ptr and (bt.ptr.space == .uniform or bt.ptr.space == .storage);
        if (fixed != null and !buffer) idx = try l.clampIndex(idx, fixed.?, span);
        const spill = bt != .ptr and store != .vec;
        return l.emit(ty, span, .{ .access = .{ .base = base, .index = idx, .spill = spill } });
    }

    // ---- calls ----

    fn callExpr(l: *Lowerer, node: Index) Error!InstId {
        const d = l.tree.data(node);
        const callee = d.lhs;
        const args = l.tree.rangeAt(d.rhs);
        switch (l.res.refs[callee].?) {
            .predeclared => |p| if (p.entry().kind == .function) return l.builtinCall(node, builtins.Fn.byName(p.entry().name).?, args),
            .decl => |dn| if (l.tree.tag(dn) == .fn_decl) return l.userCall(node, dn, args),
        }
        return l.construct(node, args);
    }

    fn values(l: *Lowerer, args: []const u32) Error![]InstId {
        const out = try l.gpa.alloc(InstId, args.len);
        for (args, out) |a, *o| o.* = try l.value(a);
        return out;
    }

    fn userCall(l: *Lowerer, node: Index, fn_node: Index, args: []const u32) Error!InstId {
        const declared = l.checked.node_types[fn_node];
        return l.emit(if (declared == .invalid) null else declared, l.tree.mainSpan(node), .{ .call = .{ .func = l.func_of.get(fn_node).?, .args = try l.values(args) } });
    }

    fn builtinCall(l: *Lowerer, node: Index, f: builtins.Fn, args: []const u32) Error!InstId {
        const span = l.tree.mainSpan(node);
        // A texture offset is a constant that the instruction carries, not an operand.
        const offset_at: usize = switch (f) {
            .textureSample => 3,
            .textureSampleLevel => 4,
            else => args.len,
        };
        const vals = try l.values(args[0..@min(args.len, offset_at)]);
        const result = l.checked.node_types[node];
        switch (f) {
            .select => {
                const yes = vals[1];
                var cond = vals[2];
                // SPIR-V 1.3 selects between vectors with a vector condition.
                if (l.pool.get(l.typeOf(yes)) == .vec and l.typeOf(cond) == .bool) {
                    cond = try l.splat(cond, try l.pool.vec(l.pool.get(l.typeOf(yes)).vec.n, .bool), span);
                }
                return l.emit(l.typeOf(yes), span, .{ .select = .{ .cond = cond, .if_true = yes, .if_false = vals[0] } });
            },
            .textureSample, .textureSampleLevel => {
                const level = f == .textureSampleLevel;
                return l.emit(result, span, .{ .sample = .{
                    .texture = vals[0],
                    .sampler = vals[1],
                    .coords = vals[2],
                    .level = if (level) .{ .lod = vals[3] } else .auto,
                    .offset = if (args.len > offset_at) try l.constant(try l.pool.vec(2, .i32), l.constValue(args[offset_at]).?) else null,
                } });
            },
            .textureLoad => return l.emit(result, span, .{ .load_texel = .{ .texture = vals[0], .coords = vals[1], .level = if (vals.len > 2) vals[2] else null } }),
            .textureStore => return l.emit(null, span, .{ .store_texel = .{ .texture = vals[0], .coords = vals[1], .value = vals[2] } }),
            .textureDimensions => return l.emit(result, span, .{ .dimensions = .{ .texture = vals[0], .level = if (vals.len > 1) vals[1] else null } }),
            .workgroupBarrier => return l.emit(null, span, .{ .barrier = .workgroup }),
            .storageBarrier => return l.emit(null, span, .{ .barrier = .storage }),
            .textureBarrier => return l.emit(null, span, .{ .barrier = .texture }),
            .workgroupUniformLoad => {
                // Every invocation loads the value the others wrote before, and none writes it again before all have loaded.
                _ = try l.emit(null, span, .{ .barrier = .workgroup });
                const through = l.pool.get(l.typeOf(vals[0])).ptr.store;
                const loaded = if (l.pool.get(through) == .atomic)
                    try l.emit(result, span, .{ .atomic = .{ .op = .load, .ptr = vals[0], .args = &.{} } })
                else
                    try l.emit(result, span, .{ .load = vals[0] });
                _ = try l.emit(null, span, .{ .barrier = .workgroup });
                return loaded;
            },
            .subgroupAdd, .subgroupAll, .subgroupAnd, .subgroupAny, .subgroupBallot, .subgroupBroadcast, .subgroupBroadcastFirst, .subgroupElect => return l.subgroupCall(f, result, span, vals),
            .subgroupExclusiveAdd, .subgroupExclusiveMul, .subgroupInclusiveAdd, .subgroupInclusiveMul, .subgroupMax, .subgroupMin, .subgroupMul => return l.subgroupCall(f, result, span, vals),
            .subgroupOr, .subgroupShuffle, .subgroupShuffleDown, .subgroupShuffleUp, .subgroupShuffleXor, .subgroupXor => return l.subgroupCall(f, result, span, vals),
            .quadBroadcast, .quadSwapDiagonal, .quadSwapX, .quadSwapY => return l.subgroupCall(f, result, span, vals),
            .atomicLoad, .atomicStore, .atomicAdd, .atomicSub, .atomicMax, .atomicMin, .atomicAnd, .atomicOr, .atomicXor, .atomicExchange, .atomicCompareExchangeWeak => return l.atomicCall(f, result, span, vals),
            else => {
                // `mix(vecN, vecN, T)` has one scalar argument: widen it so that all arguments share a type.
                if (f == .mix and l.typeOf(vals[2]) != l.typeOf(vals[0])) vals[2] = try l.splat(vals[2], l.typeOf(vals[0]), span);
                return l.emit(result, span, .{ .builtin = .{ .fn_ = ir.BuiltinFn.fromWgsl(f).?, .args = vals } });
            },
        }
    }

    /// An atomic function. `atomicCompareExchangeWeak` gives the struct of the old value and whether it equals the comparand.
    fn atomicCall(l: *Lowerer, f: builtins.Fn, result: TypeId, span: source.Span, vals: []const InstId) Error!InstId {
        const op = ir.AtomicOp.fromWgsl(f);
        const elem = l.pool.get(l.pool.get(l.typeOf(vals[0])).ptr.store).atomic;
        const old = try l.emit(if (op == .store) null else elem, span, .{ .atomic = .{ .op = op, .ptr = vals[0], .args = vals[1..] } });
        if (op != .compare_exchange) return old;
        const exchanged = try l.emit(.bool, span, .{ .binary = .{ .op = .eq, .lhs = old, .rhs = vals[1] } });
        return l.emit(result, span, .{ .compose = try l.gpa.dupe(InstId, &.{ old, exchanged }) });
    }

    fn subgroupCall(l: *Lowerer, f: builtins.Fn, result: TypeId, span: source.Span, vals: []const InstId) Error!InstId {
        return l.emit(result, span, .{ .subgroup = .{ .op = ir.SubgroupOp.fromWgsl(f), .args = vals } });
    }

    /// `v` converted to the scalar or vector type `ty`. An `f16` becomes an integer through `f32`, which holds every `f16`
    /// exactly, so that `floatToInteger` has one float type to saturate.
    fn convertTo(l: *Lowerer, v: InstId, ty: TypeId, span: source.Span) Error!InstId {
        if (l.typeOf(v) == ty) return v;
        const target = l.pool.scalarOf(ty).?;
        const source_scalar = l.pool.scalarOf(l.typeOf(v)).?;
        if (l.pool.isFloat(source_scalar) and (target == .i32 or target == .u32 or target == .i64 or target == .u64)) {
            const wide = try l.convertTo(v, try l.withScalar(l.typeOf(v), .f32), span);
            return l.floatToInteger(wide, ty, span);
        }
        return l.emit(ty, span, .{ .convert = v });
    }

    /// The scalar or vector type with the shape of `ty` and the component type `scalar`.
    fn withScalar(l: *Lowerer, ty: TypeId, scalar: TypeId) Error!TypeId {
        return switch (l.pool.get(ty)) {
            .vec => |v| l.pool.vec(v.n, scalar),
            else => scalar,
        };
    }

    /// A type constructor or conversion call; its result type is the call's type.
    fn construct(l: *Lowerer, node: Index, args: []const u32) Error!InstId {
        const span = l.tree.mainSpan(node);
        const ty = l.checked.node_types[node];
        const vals = try l.values(args);
        switch (l.pool.get(ty)) {
            .vec => |vt| {
                if (vals.len == 1) {
                    if (l.typeOf(vals[0]) == vt.elem) return l.splat(vals[0], ty, span);
                    return l.convertTo(vals[0], ty, span);
                }
                return l.emit(ty, span, .{ .compose = vals });
            },
            .mat => |mt| {
                if (vals.len == 1) {
                    // `mat2x2f(m)`: the identity, or (`mat2x2h(m)` of a `mat2x2f`) a conversion column by column.
                    const from = l.typeOf(vals[0]);
                    if (from == ty) return vals[0];
                    const column = try l.pool.vec(mt.rows, l.pool.get(from).mat.elem);
                    const cols = try l.gpa.alloc(InstId, mt.cols);
                    for (cols, 0..) |*c, i| {
                        const part = try l.emit(column, span, .{ .access_const = .{ .base = vals[0], .index = @intCast(i) } });
                        c.* = try l.emit(try l.pool.vec(mt.rows, mt.elem), span, .{ .convert = part });
                    }
                    return l.emit(ty, span, .{ .compose = cols });
                }
                if (vals.len == @as(usize, mt.cols) * mt.rows) {
                    // Scalars fill the matrix column by column.
                    const column = try l.pool.vec(mt.rows, mt.elem);
                    const cols = try l.gpa.alloc(InstId, mt.cols);
                    for (cols, 0..) |*c, i| c.* = try l.emit(column, span, .{ .compose = vals[i * mt.rows ..][0..mt.rows] });
                    return l.emit(ty, span, .{ .compose = cols });
                }
                return l.emit(ty, span, .{ .compose = vals });
            },
            .array, .@"struct" => return l.emit(ty, span, .{ .compose = vals }),
            else => return l.convertTo(vals[0], ty, span), // a scalar conversion
        }
    }
};

const parser = @import("parser.zig");

fn checkedFor(arena: Allocator, text: []const u8) !struct { tree: ast.Ast, res: resolve.Resolution, checked: check.Checked } {
    const parsed = try parser.parse(arena, text);
    const lits = try check.scanLiterals(arena, parsed.ast);
    const res = try resolve.resolve(arena, parsed.ast);
    return .{ .tree = parsed.ast, .res = res, .checked = try check.check(arena, parsed.ast, res, lits) };
}

test "lowering refuses the statements the checker refuses, with the checker's wording" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const texts = [_][]const u8{ "fn f() { while (true) {} }", "fn f() { loop {} }", "fn f() { switch 1 { default {} } }", "fn f() { _ = 1; }" };
    const words = [_][]const u8{ "while", "loop", "switch", "phony assignment" };
    for (texts, words) |text, word| {
        const c = try checkedFor(arena.allocator(), text);
        try std.testing.expect(c.checked.diagnostic != null);
        const outcome = try lower(arena.allocator(), c.tree, c.res, c.checked);
        try std.testing.expect(outcome.module == null);
        const want = try diag.unsupportedMessage(arena.allocator(), word);
        try std.testing.expectEqualStrings(want, outcome.diagnostic.?.message);
    }
}

test "a node that is not a statement is refused" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const c = try checkedFor(arena.allocator(), "fn f() {}");
    var l: Lowerer = .{ .gpa = arena.allocator(), .tree = c.tree, .res = c.res, .checked = c.checked, .pool = c.checked.pool };
    try l.beginBlock();
    try std.testing.expectError(error.Unsupported, l.statement(0));
    try std.testing.expectEqualStrings("'statement' is not supported by the wgz WGSL front end", l.refused.?.message);
}
