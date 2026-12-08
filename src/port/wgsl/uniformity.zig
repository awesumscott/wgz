//! Uniformity analysis (WGSL spec, "Uniformity"): proves that every call that needs uniform control flow (the derivative
//! `fwidth`, the implicit-level `textureSample` and the synchronization functions) executes in it, and that the pointer given to
//! `workgroupUniformLoad` is uniform. It runs on the typed AST because the spec's rules are
//! written against syntax (`&&`, `||`, `for`) and because the error's notes must point at source. Its result feeds
//! diagnostics only.
//!
//! Each function is analysed, callees first, in two phases as the spec says. The first walks the body and builds a directed
//! graph: the special nodes `RequiredToBeUniform.error` (`rtu`), `MayBeNonUniform` (`may`) and `CF_start`, one node per
//! parameter and for the return value, and an interior node per control-flow point and per value. An edge `A -> B` reads
//! "if A must be uniform, so must B"; `rtu -> X` says X must be uniform, `X -> may` says X cannot be proven uniform. The
//! second phase explores what `rtu` reaches: reaching `may` is a uniformity failure; otherwise a reached `CF_start` makes the
//! function's call-site tag `CallSiteRequiredToBeUniform` and a reached parameter makes its parameter tag
//! `ParameterRequiredToBeUniform`. What `Value_return` reaches decides the function tag and the parameter return tags.
//!
//! Function-scope variables are tracked as the spec's value analysis says: `env` holds, per variable, the node of the value
//! that reaches the current point, joined at the end of `if`s and loops. A pointer-typed `let` is desugared (its
//! initializer's view is remembered and its index values are captured where the `let` is). Parameters of pointer type, with
//! their `param_i_contents` nodes and pointer parameter tags, do not exist here: `ptr<...>` in a type position is
//! unsupported (see the inventory in the design document), so a function never takes or returns a pointer. The one pointer
//! parameter is a built-in's, `workgroupUniformLoad`'s, whose value (the variable and the index values, never what it points at)
//! must be uniform.
//!
//! Tint's error is reproduced: the failure is reported at the built-in's call, with the notes `called by 'g' from 'f'`
//! (the requirement came from a callee), the control-flow construct nearest the source of non-uniformity, and that source.
//! The graph is explored depth first with the most recently added edge first, which is the order that makes Tint's choice of
//! path (and so of the reported call, when a function has several faults) come out.
const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const check = @import("check.zig");
const diag = @import("diag.zig");
const interface = @import("interface.zig");
const resolve = @import("resolve.zig");
const source = @import("source.zig");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Index = ast.Index;
const Beh = check.Checker;

/// A node of a function's uniformity graph.
const Id = u32;
const none_id: Id = std.math.maxInt(Id);
const rtu: Id = 0;
const may: Id = 1;
const cf_start: Id = 2;
const first_param: Id = 3;

/// Why a function must be called from uniform control flow, or be passed a uniform argument: the built-in at the bottom of
/// the chain of calls, how many calls lie between, and (for a parameter) the notes that explain the chain up to the parameter.
/// `arg` is set when the built-in's requirement is a uniform argument (that argument's index), not uniform control flow; `span`
/// is then that argument's.
const Origin = struct {
    name: []const u8,
    span: source.Span,
    depth: u32,
    notes: []const diag.Note,
    arg: ?u32 = null,
    /// The built-in is a subgroup function, which asks for subgroup-uniform control flow.
    subgroup: bool = false,
};

/// A requirement `rtu -> site -> target`, and what it comes from.
const Site = union(enum) {
    /// A call of a built-in that needs uniform control flow.
    builtin: struct { name: []const u8, span: source.Span, subgroup: bool = false },
    /// An argument of a built-in call that must be a uniform value (`workgroupUniformLoad`'s pointer), the `index`th.
    builtin_arg: struct { name: []const u8, arg: Index, index: u32 },
    /// A call of a user function whose call-site tag requires uniform control flow.
    call: struct { call: Index, callee: Index, origin: Origin },
    /// An argument of a call, for a parameter whose tag requires a uniform value.
    arg: struct { arg: Index, origin: Origin },
};

const Vertex = struct {
    edges: std.ArrayList(Id) = .empty,
    /// The construct (`if`, `for`, `&&`, `||`) whose body or right operand depends on this node's value.
    control: ?source.Span = null,
    /// Where this node's non-uniformity comes from (a built-in input, a read of mutable memory, a call result).
    reason: ?diag.Note = null,
    site: ?Site = null,
};

/// A function's tags (the spec's call site, parameter, parameter return and function tags). Severities other than `error`
/// and the potential-trigger-sets are not needed: `diagnostic` filters are unsupported, and the triggering rules are
/// `derivative_uniformity` and the synchronization functions' unnamed one, both errors.
const Tags = struct {
    call_site: ?Origin,
    params: []const ?Origin,
    param_return: []const bool,
    return_may_be_non_uniform: bool,
};

/// Where a view (a reference, or the pointer a `&` makes) is rooted.
const Root = union(enum) {
    /// A function-scope `var`.
    local: Index,
    /// A module-scope `var`, as named at `span`; `through` is the pointer `let` it was reached by, if any.
    module: struct { decl: Index, span: source.Span, through: ?[]const u8 },
};

/// A memory view as the analysis sees it: its root variable, the nodes of the index values on the way, and whether it covers
/// the whole variable (a full reference) or part of it.
const View = struct { root: Root, indices: []const Id, full: bool };

/// The values of function-scope variables at a point: one node per variable, in the order they were declared.
const Env = []const Id;

/// `break` and `continue` statements of a loop being analysed, with the variable values at each.
const Frame = struct {
    breaks: std.ArrayList(Env) = .empty,
    continues: std.ArrayList(Env) = .empty,
};

const Flow = struct { cf: Id, beh: u4 };

const Analyzer = struct {
    gpa: Allocator,
    tree: ast.Ast,
    res: resolve.Resolution,
    checked: *const check.Checked,
    tags: std.AutoHashMapUnmanaged(Index, Tags) = .empty,

    // Per function.
    fn_node: Index = ast.none,
    entry: ?interface.EntryPoint = null,
    g: std.ArrayList(Vertex) = .empty,
    env: std.ArrayList(Id) = .empty,
    var_index: std.AutoHashMapUnmanaged(Index, u32) = .empty,
    lets: std.AutoHashMapUnmanaged(Index, Id) = .empty,
    ptr_lets: std.AutoHashMapUnmanaged(Index, View) = .empty,
    frames: std.ArrayList(Frame) = .empty,
    value_return: Id = none_id,
    /// The call that is a whole statement, while it is analysed: Tint's span of such a call is the callee's name.
    stmt_call: Index = ast.none,

    // ---- graph ----

    fn node(a: *Analyzer) Allocator.Error!Id {
        try a.g.append(a.gpa, .{});
        return @intCast(a.g.items.len - 1);
    }

    fn edge(a: *Analyzer, from: Id, to: Id) Allocator.Error!void {
        if (from == to) return;
        try a.g.items[from].edges.append(a.gpa, to);
    }

    /// A new node with an edge to each of `targets`.
    fn nodeTo(a: *Analyzer, targets: []const Id) Allocator.Error!Id {
        const n = try a.node();
        for (targets) |t| try a.edge(n, t);
        return n;
    }

    /// A node that is non-uniform for `message`, which points at `span`.
    fn nonUniform(a: *Analyzer, cf: Id, at: source.Span, comptime fmt: []const u8, args: anytype) Allocator.Error!Id {
        const n = try a.node();
        try a.edge(n, cf);
        try a.edge(n, may);
        a.g.items[n].reason = .{ .span = at, .message = try std.fmt.allocPrint(a.gpa, fmt, args) };
        return n;
    }

    fn name(a: *const Analyzer, token: u32) []const u8 {
        return a.tree.tokenText(token);
    }

    fn fnName(a: *const Analyzer, fn_node: Index) []const u8 {
        return a.name(a.tree.extraData(ast.FnDecl, a.tree.data(fn_node).lhs).name_token);
    }

    fn span(a: *const Analyzer, n: Index) source.Span {
        return a.tree.nodeSpan(n);
    }

    fn typeOf(a: *const Analyzer, n: Index) types.Type {
        return a.checked.pool.get(a.checked.node_types[n]);
    }

    // ---- expressions ----

    /// `(CF, e) => V`: the value node of `e`, which is evaluated in control flow `cf`.
    fn rhs(a: *Analyzer, cf: Id, e: Index) Allocator.Error!Id {
        const d = a.tree.data(e);
        switch (a.tree.tag(e)) {
            .paren => return a.rhs(cf, d.lhs),
            .binary => return a.binary(cf, e),
            .call => return a.callExpr(cf, e),
            .unary => {
                const star = a.tree.tokenTag(a.tree.mainToken(e)) == .star;
                if (star) return a.view(cf, e, a.checked.adjusted.contains(e));
                if (a.tree.tokenTag(a.tree.mainToken(e)) == .amp) return a.view(cf, d.lhs, false);
                return a.rhs(cf, d.lhs);
            },
            .ident => {
                if (a.checked.pool.isRef(a.checked.node_types[e])) return a.view(cf, e, a.checked.adjusted.contains(e));
                // A pointer `let` is its initializer, `&` of a view.
                if (a.typeOf(e) == .ptr) return a.view(cf, e, false);
                return a.identifier(cf, e);
            },
            .member, .index => {
                if (a.checked.pool.isRef(a.checked.node_types[e])) return a.view(cf, e, a.checked.adjusted.contains(e));
                // A swizzle of several components through a reference or pointer reads (loads) it.
                const base = a.checked.node_types[d.lhs];
                const through = a.checked.pool.isRef(base) or a.checked.pool.get(base) == .ptr;
                if (a.tree.tag(e) == .member) return if (through) a.view(cf, e, true) else a.rhs(cf, d.lhs);
                const v1 = try a.rhs(cf, d.lhs);
                return a.nodeTo(&.{ v1, try a.rhs(cf, d.rhs) });
            },
            // Literals are constants and never get here.
            else => return cf,
        }
    }

    /// A left-leaning chain `a + b + c ...` is walked with a loop, so its length does not use stack.
    fn binary(a: *Analyzer, cf: Id, top: Index) Allocator.Error!Id {
        var spine: std.ArrayList(Index) = .empty;
        var n = top;
        while (a.tree.tag(n) == .binary) {
            try spine.append(a.gpa, n);
            n = a.tree.data(n).lhs;
        }
        var v = try a.rhs(cf, n);
        var i = spine.items.len;
        while (i > 0) {
            i -= 1;
            const step = spine.items[i];
            const right = a.tree.data(step).rhs;
            switch (a.tree.tokenTag(a.tree.mainToken(step))) {
                // `e1 || e2`, `e1 && e2`: (CF, e1) => V1, (V1, e2) => V2, and V2 is the value.
                .pipe_pipe, .amp_amp => {
                    const x = try a.nodeTo(&.{v});
                    a.g.items[x].control = a.span(step);
                    v = try a.rhs(x, right);
                },
                else => {
                    const v2 = try a.rhs(cf, right);
                    v = try a.nodeTo(&.{ v, v2 });
                },
            }
        }
        return v;
    }

    /// An identifier that is not a memory view: a `let`, a `const`, a parameter, or a pointer `let`.
    fn identifier(a: *Analyzer, cf: Id, e: Index) Allocator.Error!Id {
        const decl = a.res.refs[e].?.decl;
        switch (a.tree.tag(decl)) {
            .let_decl => {
                const x = a.lets.get(decl) orelse return cf; // a pointer `let` is its initializer
                return a.nodeTo(&.{ cf, x });
            },
            .fn_param => {
                const entry = a.entry orelse {
                    // The use carries the note that names the parameter, for a caller's error to show.
                    const index = std.mem.indexOfScalar(u32, a.paramList(), decl).?;
                    const use = try a.nodeTo(&.{ cf, first_param + @as(Id, @intCast(index)) });
                    a.g.items[use].reason = .{
                        .span = a.span(e),
                        .message = try std.fmt.allocPrint(a.gpa, "parameter '{s}' of '{s}' may be non-uniform", .{ a.name(a.tree.mainToken(decl)), a.fnName(a.fn_node) }),
                    };
                    return use;
                };
                return a.entryParameter(cf, e, decl, entry);
            },
            else => return cf, // a `const` (also found by `values`)
        }
    }

    fn paramList(a: *const Analyzer) []const u32 {
        const f = a.tree.extraData(ast.FnDecl, a.tree.data(a.fn_node).lhs);
        return a.tree.list(f.params_start, f.params_end);
    }

    /// The use `e` of the parameter `decl` of the entry point `entry`: uniform only when every input it carries is a built-in
    /// that is the same for the whole workgroup (`workgroup_id`, `num_workgroups`) or the whole dispatch (`subgroup_size`).
    fn entryParameter(a: *Analyzer, cf: Id, e: Index, decl: Index, entry: interface.EntryPoint) Allocator.Error!Id {
        const index = std.mem.indexOfScalar(u32, a.paramList(), decl).?;
        var uniform = true;
        var builtin_only = false;
        for (entry.inputs) |io| {
            if (io.param == null or io.param.? != index) continue;
            builtin_only = io.kind == .builtin;
            const is_uniform = io.kind == .builtin and (io.kind.builtin == .workgroup_id or io.kind.builtin == .num_workgroups or io.kind.builtin == .subgroup_size);
            if (!is_uniform) uniform = false;
        }
        if (uniform) return cf;
        const param_name = a.name(a.tree.mainToken(decl));
        const fn_name = a.fnName(a.fn_node);
        const structured = a.checked.pool.get(a.checked.node_types[decl]) == .@"struct";
        if (structured) return a.nonUniform(cf, a.span(e), "parameter '{s}' of '{s}' may be non-uniform", .{ param_name, fn_name });
        if (builtin_only) return a.nonUniform(cf, a.span(e), "builtin '{s}' of '{s}' may be non-uniform", .{ param_name, fn_name });
        return a.nonUniform(cf, a.span(e), "user-defined input '{s}' of '{s}' may be non-uniform", .{ param_name, fn_name });
    }

    // ---- memory views ----

    /// A reference expression, or `&` of one, evaluated as an RHSValue. `loaded` says the load rule is invoked on it.
    fn view(a: *Analyzer, cf: Id, e: Index, loaded: bool) Allocator.Error!Id {
        const v = try a.viewOf(cf, e);
        return a.read(cf, v, loaded);
    }

    /// The root variable and index values of a reference expression.
    fn viewOf(a: *Analyzer, cf: Id, e: Index) Allocator.Error!View {
        const d = a.tree.data(e);
        switch (a.tree.tag(e)) {
            .paren => return a.viewOf(cf, d.lhs),
            .ident => {
                const decl = a.res.refs[e].?.decl;
                if (a.tree.tag(decl) == .let_decl) {
                    var v = a.ptr_lets.get(decl).?;
                    if (v.root == .module) v.root.module = .{ .decl = v.root.module.decl, .span = a.span(e), .through = a.name(a.tree.extraData(ast.ValueDecl, a.tree.data(decl).lhs).name_token) };
                    return v;
                }
                const ref = a.checked.pool.get(a.checked.node_types[decl]).ref;
                if (ref.space == .function) return .{ .root = .{ .local = decl }, .indices = &.{}, .full = true };
                return .{ .root = .{ .module = .{ .decl = decl, .span = a.span(e), .through = null } }, .indices = &.{}, .full = true };
            },
            .member => {
                var v = try a.baseView(cf, d.lhs);
                v.full = false;
                return v;
            },
            .index => {
                var v = try a.baseView(cf, d.lhs);
                const i = try a.rhs(cf, d.rhs);
                v.indices = try std.mem.concat(a.gpa, Id, &.{ v.indices, &.{i} });
                v.full = false;
                return v;
            },
            // `*p`
            else => return a.pointee(cf, d.lhs),
        }
    }

    /// The view that member or index access applies to: a reference, or a pointer (`p.x`, `p[i]` mean `(*p).x`, `(*p)[i]`).
    fn baseView(a: *Analyzer, cf: Id, base: Index) Allocator.Error!View {
        if (a.typeOf(base) == .ptr) return a.pointee(cf, base);
        return a.viewOf(cf, base);
    }

    /// The view a pointer expression points at: a pointer `let`, or `&` of a reference.
    fn pointee(a: *Analyzer, cf: Id, e: Index) Allocator.Error!View {
        const d = a.tree.data(e);
        switch (a.tree.tag(e)) {
            .paren => return a.pointee(cf, d.lhs),
            .ident => return a.viewOf(cf, e),
            else => return a.viewOf(cf, d.lhs), // `&r`
        }
    }

    /// Whether a view of the module-scope variable `decl` can only hold the same value for every invocation.
    fn readOnly(a: *const Analyzer, decl: Index) bool {
        const ref = a.checked.pool.get(a.checked.node_types[decl]).ref;
        return switch (ref.space) {
            .uniform, .immediate, .handle => true,
            .storage => ref.access == .read,
            else => false,
        };
    }

    /// The value of the view `v` as an RHSValue. A function-scope variable gives its current value node; a mutable
    /// module-scope variable is non-uniform when loaded.
    fn read(a: *Analyzer, cf: Id, v: View, loaded: bool) Allocator.Error!Id {
        switch (v.root) {
            .local => |decl| {
                if (!loaded and v.indices.len == 0) return cf;
                const n = try a.nodeTo(&.{cf});
                if (loaded) try a.edge(n, a.env.items[a.var_index.get(decl).?]);
                for (v.indices) |i| try a.edge(n, i);
                return n;
            },
            .module => |m| {
                if (loaded and !a.readOnly(m.decl)) {
                    const ref = a.checked.pool.get(a.checked.node_types[m.decl]).ref;
                    const var_name = a.name(a.tree.extraData(ast.VarDecl, a.tree.data(m.decl).lhs).name_token);
                    if (m.through) |p| return a.nonUniform(cf, m.span, "reading from '{s}' may result in a non-uniform value", .{p});
                    return switch (ref.space) {
                        .private => a.nonUniform(cf, m.span, "reading from module-scope private variable '{s}' may result in a non-uniform value", .{var_name}),
                        .workgroup => a.nonUniform(cf, m.span, "reading from workgroup storage variable '{s}' may result in a non-uniform value", .{var_name}),
                        else => a.nonUniform(cf, m.span, "reading from read_write storage buffer '{s}' may result in a non-uniform value", .{var_name}),
                    };
                }
                const n = try a.nodeTo(&.{cf});
                for (v.indices) |i| try a.edge(n, i);
                return n;
            },
        }
    }

    /// An assignment through `v` of the value `value`: the variable gets a new value node that also depends on the control flow
    /// and the index values, and, for a partial assignment, on the previous value. Writes to module-scope variables do not matter.
    fn write(a: *Analyzer, cf: Id, v: View, value: Id) Allocator.Error!void {
        const decl = switch (v.root) {
            .local => |decl| decl,
            .module => return,
        };
        const slot = a.var_index.get(decl).?;
        const n = try a.nodeTo(&.{ cf, value });
        for (v.indices) |i| try a.edge(n, i);
        if (!v.full) try a.edge(n, a.env.items[slot]);
        a.env.items[slot] = n;
    }

    // ---- calls ----

    fn callExpr(a: *Analyzer, cf: Id, e: Index) Allocator.Error!Id {
        const d = a.tree.data(e);
        const arg_nodes = a.tree.rangeAt(d.rhs);
        const args = try a.gpa.alloc(Id, arg_nodes.len);
        for (arg_nodes, args) |arg, *out| out.* = try a.rhs(cf, arg);
        const result = try a.nodeTo(&.{cf});
        switch (a.res.refs[d.lhs].?) {
            .predeclared => |p| {
                // Built-in functions and constructors: each parameter's value flows to the result.
                for (args) |arg| try a.edge(result, arg);
                if (p.entry().kind == .function) {
                    const f = builtins.Fn.byName(p.entry().name).?;
                    if (f.fragmentOnly()) {
                        // A derivative, or sampling with an implicit level: uniform control flow is required, and the value is not uniform.
                        const site = try a.node();
                        a.g.items[site].site = .{ .builtin = .{ .name = f.text(), .span = a.span(e) } };
                        try a.edge(site, cf);
                        try a.edge(rtu, site);
                        try a.edge(result, try a.nonUniform(cf, a.span(e), "return value of '{s}' may be non-uniform", .{f.text()}));
                    } else if (f == .textureLoad and a.isReadWriteTexture(arg_nodes[0])) {
                        try a.edge(result, try a.nonUniform(cf, a.span(e), "return value of '{s}' may be non-uniform", .{f.text()}));
                    } else if (f.isAtomic()) {
                        // The value is whatever the memory held, which another invocation may have changed.
                        try a.edge(result, try a.nonUniform(cf, a.span(e), "return value of '{s}' may be non-uniform", .{f.text()}));
                    } else if (f.isSubgroup()) {
                        // A subgroup function needs subgroup-uniform control flow, which Tint (and the spec's analysis) decides with the
                        // same graph; its result is not uniform.
                        const site = try a.node();
                        a.g.items[site].site = .{ .builtin = .{ .name = f.text(), .span = a.span(e), .subgroup = true } };
                        try a.edge(site, cf);
                        try a.edge(rtu, site);
                        try a.edge(result, try a.nonUniform(cf, a.span(e), "return value of '{s}' may be non-uniform", .{f.text()}));
                    } else if (f.computeOnly()) {
                        // A synchronization function: its pointer argument must be uniform, and it must be called in uniform
                        // control flow (the requirement added last, so explored first). Its result is uniform.
                        if (f == .workgroupUniformLoad) {
                            const site = try a.node();
                            a.g.items[site].site = .{ .builtin_arg = .{ .name = f.text(), .arg = arg_nodes[0], .index = 0 } };
                            try a.edge(site, args[0]);
                            try a.edge(rtu, site);
                        }
                        const site = try a.node();
                        const at = if (e == a.stmt_call) a.span(d.lhs) else a.span(e);
                        a.g.items[site].site = .{ .builtin = .{ .name = f.text(), .span = at } };
                        try a.edge(site, cf);
                        try a.edge(rtu, site);
                    }
                }
            },
            .decl => |callee| {
                if (a.tree.tag(callee) != .fn_decl) { // a structure constructor
                    for (args) |arg| try a.edge(result, arg);
                    return result;
                }
                const t = a.tags.get(callee).?;
                for (args, arg_nodes, 0..) |arg, arg_node, i| {
                    if (t.params[i]) |origin| {
                        const site = try a.node();
                        a.g.items[site].site = .{ .arg = .{ .arg = arg_node, .origin = origin } };
                        try a.edge(site, arg);
                        try a.edge(rtu, site);
                    }
                    if (t.param_return[i]) try a.edge(result, arg);
                }
                if (t.return_may_be_non_uniform) {
                    try a.edge(result, try a.nonUniform(cf, a.span(e), "return value of '{s}' may be non-uniform", .{a.fnName(callee)}));
                }
                // Tint's order puts the call-site requirement after the parameters', which makes it the path explored first.
                if (t.call_site) |origin| {
                    const site = try a.node();
                    a.g.items[site].site = .{ .call = .{ .call = e, .callee = callee, .origin = origin } };
                    try a.edge(site, cf);
                    try a.edge(rtu, site);
                }
            },
        }
        return result;
    }

    fn isReadWriteTexture(a: *const Analyzer, arg: Index) bool {
        const ty = a.checked.pool.loaded(a.checked.node_types[arg]);
        return switch (a.checked.pool.get(ty)) {
            .texture_storage => |s| s.access == .read_write,
            else => false,
        };
    }

    // ---- statements ----

    /// The behavior of a statement, as `check.zig` computes it (the spec's {Next, Break, Continue, Return}).
    fn behaviorOf(a: *const Analyzer, s: Index) u4 {
        const d = a.tree.data(s);
        switch (a.tree.tag(s)) {
            .block => {
                const b = a.tree.extraData(ast.Block, d.lhs);
                var acc: u4 = Beh.behavior_next;
                for (a.tree.list(b.stmts_start, b.stmts_end)) |st| {
                    if (acc & Beh.behavior_next == 0) break;
                    acc = (acc & ~Beh.behavior_next) | a.behaviorOf(st);
                }
                return acc;
            },
            .return_stmt => return Beh.behavior_return,
            .break_stmt => return Beh.behavior_break,
            .continue_stmt => return Beh.behavior_continue,
            .if_stmt => {
                const i = a.tree.extraData(ast.If, d.lhs);
                const otherwise: u4 = if (i.otherwise != ast.none) a.behaviorOf(i.otherwise) else Beh.behavior_next;
                return a.behaviorOf(i.then) | otherwise;
            },
            .for_stmt => {
                const f = a.tree.extraData(ast.For, d.lhs);
                const exit: u4 = if (f.cond != ast.none) Beh.behavior_break else 0;
                return Beh.loopBehavior(exit | a.behaviorOf(f.body), Beh.behavior_next);
            },
            else => return Beh.behavior_next,
        }
    }

    fn snapshot(a: *Analyzer) Allocator.Error!Env {
        return a.gpa.dupe(Id, a.env.items);
    }

    /// Sets the first `n` variable values to the join of those in `envs`: a new node with an edge to each distinct value, or
    /// the value itself when all agree. Variables declared after `n` go out of scope.
    fn join(a: *Analyzer, n: usize, envs: []const Env) Allocator.Error!void {
        a.env.shrinkRetainingCapacity(n);
        for (0..n) |i| {
            var j: Id = none_id;
            var distinct: std.ArrayList(Id) = .empty;
            for (envs) |env| {
                if (std.mem.indexOfScalar(Id, distinct.items, env[i]) == null) try distinct.append(a.gpa, env[i]);
            }
            if (distinct.items.len == 1) j = distinct.items[0] else j = try a.nodeTo(distinct.items);
            a.env.items[i] = j;
        }
    }

    fn block(a: *Analyzer, cf: Id, s: Index) Allocator.Error!Flow {
        const b = a.tree.extraData(ast.Block, a.tree.data(s).lhs);
        var flow: Flow = .{ .cf = cf, .beh = Beh.behavior_next };
        for (a.tree.list(b.stmts_start, b.stmts_end)) |st| {
            // A statement after one that cannot fall through is unreachable and does not contribute.
            if (flow.beh & Beh.behavior_next == 0) break;
            const next = try a.statement(flow.cf, st);
            flow = .{ .cf = next.cf, .beh = (flow.beh & ~Beh.behavior_next) | next.beh };
        }
        return flow;
    }

    fn statement(a: *Analyzer, cf: Id, s: Index) Allocator.Error!Flow {
        const d = a.tree.data(s);
        const next: Flow = .{ .cf = cf, .beh = Beh.behavior_next };
        switch (a.tree.tag(s)) {
            .block => return a.block(cf, s),
            .var_decl => {
                const v = a.tree.extraData(ast.VarDecl, d.lhs);
                const value = if (v.init != ast.none) try a.rhs(cf, v.init) else cf;
                try a.var_index.put(a.gpa, s, @intCast(a.env.items.len));
                try a.env.append(a.gpa, value);
            },
            .let_decl => {
                const v = a.tree.extraData(ast.ValueDecl, d.lhs);
                if (a.typeOf(s) == .ptr) {
                    try a.ptr_lets.put(a.gpa, s, try a.pointee(cf, v.init));
                } else {
                    try a.lets.put(a.gpa, s, try a.rhs(cf, v.init));
                }
            },
            .return_stmt => {
                if (d.lhs != ast.none) {
                    const v = try a.rhs(cf, d.lhs);
                    try a.edge(a.value_return, v);
                }
                return .{ .cf = cf, .beh = Beh.behavior_return };
            },
            .break_stmt => {
                const frame = &a.frames.items[a.frames.items.len - 1];
                try frame.breaks.append(a.gpa, try a.snapshot());
                return .{ .cf = cf, .beh = Beh.behavior_break };
            },
            .continue_stmt => {
                const frame = &a.frames.items[a.frames.items.len - 1];
                try frame.continues.append(a.gpa, try a.snapshot());
                return .{ .cf = cf, .beh = Beh.behavior_continue };
            },
            .if_stmt => return a.ifStatement(cf, s),
            .for_stmt => return a.forStatement(cf, s),
            .assign => {
                // `e1 = e2`; `e1 op= e2` is `e1 = e1 op e2` with `e1` evaluated once.
                const view_of = try a.viewOf(cf, d.lhs);
                var value = try a.rhs(cf, d.rhs);
                if (a.tree.tokenTag(a.tree.mainToken(s)) != .eq) {
                    value = try a.nodeTo(&.{ try a.read(cf, view_of, true), value });
                }
                try a.write(cf, view_of, value);
            },
            .increment, .decrement => {
                const view_of = try a.viewOf(cf, d.lhs);
                const value = try a.nodeTo(&.{ try a.read(cf, view_of, true), cf });
                try a.write(cf, view_of, value);
            },
            .call_stmt => {
                a.stmt_call = d.lhs;
                defer a.stmt_call = ast.none;
                _ = try a.rhs(cf, d.lhs);
            },
            // `discard` does not change uniformity; `const` and the empty statement do nothing.
            else => {},
        }
        return next;
    }

    /// `if e s1 else s2`: the branches run in a control-flow node that depends on the condition's value. The statement leaves
    /// control flow as it found it when its behavior is {Next} (divergence is assumed to be resolved), else it depends on how
    /// both branches ended.
    fn ifStatement(a: *Analyzer, cf: Id, s: Index) Allocator.Error!Flow {
        const i = a.tree.extraData(ast.If, a.tree.data(s).lhs);
        const v = try a.rhs(cf, i.cond);
        const p = try a.nodeTo(&.{v});
        a.g.items[p].control = a.tree.mainSpan(s);
        const n = a.env.items.len;
        const before = try a.snapshot();
        const then = try a.block(p, i.then);
        const after_then = try a.snapshot();
        a.env.shrinkRetainingCapacity(before.len);
        @memcpy(a.env.items, before);
        const otherwise: Flow = if (i.otherwise != ast.none) try a.statement(p, i.otherwise) else .{ .cf = p, .beh = Beh.behavior_next };
        const after_else = try a.snapshot();
        const through_then = then.beh & Beh.behavior_next != 0;
        const through_else = otherwise.beh & Beh.behavior_next != 0;
        if (through_then and through_else) {
            try a.join(n, &.{ after_then, after_else });
        } else if (through_else) {
            try a.join(n, &.{after_else});
        } else {
            try a.join(n, &.{after_then});
        }
        const beh = then.beh | otherwise.beh;
        if (beh == Beh.behavior_next) return .{ .cf = cf, .beh = beh };
        return .{ .cf = try a.nodeTo(&.{ then.cf, otherwise.cf }), .beh = beh };
    }

    /// `for (init; cond; update) body` is `{ init; loop { if !cond { break; } body continuing { update } } }`, analysed by the
    /// spec's rules for `loop`. The loop's body `s1` is the exit test followed by `body`; `s2` is `update`.
    fn forStatement(a: *Analyzer, cf0: Id, s: Index) Allocator.Error!Flow {
        const f = a.tree.extraData(ast.For, a.tree.data(s).lhs);
        const outer = a.env.items.len;
        var cf = cf0;
        if (f.init != ast.none) cf = (try a.statement(cf, f.init)).cf;
        const n = a.env.items.len;
        const b1 = (if (f.cond != ast.none) Beh.behavior_break else 0) | a.behaviorOf(f.body);
        const only_break = b1 == Beh.behavior_break;
        const loops = b1 & (Beh.behavior_next | Beh.behavior_continue) != 0;
        try a.frames.append(a.gpa, .{});
        defer _ = a.frames.pop();

        // A loop that repeats: each variable's value at the start of an iteration depends on its value when the loop is
        // entered and, below, on its value at the end of the previous iteration.
        var heads: []Id = &.{};
        var entry_cf = cf;
        if (loops) {
            heads = try a.gpa.alloc(Id, n);
            for (heads, 0..) |*h, k| {
                h.* = try a.nodeTo(&.{a.env.items[k]});
                a.env.items[k] = h.*;
            }
            entry_cf = try a.node(); // CF'
        }

        const s1 = try a.loopBody(entry_cf, s, f);
        const frame = a.frames.items[a.frames.items.len - 1];
        var result = cf;
        if (!loops) {
            // The body only breaks or returns, so it runs once and there is no `continuing`.
            if (!only_break) result = s1.cf;
            if (frame.breaks.items.len > 0) try a.join(n, frame.breaks.items);
        } else {
            // `continuing { update }` starts from the end of the body and every `continue`.
            var into: std.ArrayList(Env) = .empty;
            if (b1 & Beh.behavior_next != 0) try into.append(a.gpa, try a.snapshot());
            try into.appendSlice(a.gpa, frame.continues.items);
            try a.join(n, into.items);
            const cf2 = if (f.update != ast.none) (try a.statement(s1.cf, f.update)).cf else s1.cf;
            const end = try a.snapshot();
            // CF' -> {CF2, CF}; the next iteration's values come from the end of this one.
            try a.edge(entry_cf, cf2);
            try a.edge(entry_cf, cf);
            for (heads, 0..) |h, k| try a.edge(h, end[k]);
            if (b1 & Beh.behavior_return != 0) result = entry_cf;
            var out: std.ArrayList(Env) = .empty;
            try out.appendSlice(a.gpa, frame.breaks.items);
            if (b1 & Beh.behavior_break != 0) try out.append(a.gpa, end);
            if (out.items.len > 0) try a.join(n, out.items);
        }
        a.env.shrinkRetainingCapacity(outer);
        const beh = a.behaviorOf(s);
        return .{ .cf = result, .beh = beh };
    }

    /// The loop body `s1` in control flow `cf`: the exit test `if !cond { break; }` (a node labelled by the `for`) and then the body.
    fn loopBody(a: *Analyzer, cf: Id, s: Index, f: ast.For) Allocator.Error!Flow {
        var at = cf;
        if (f.cond != ast.none) {
            const v = try a.rhs(cf, f.cond);
            const p = try a.nodeTo(&.{v});
            a.g.items[p].control = a.tree.mainSpan(s);
            // The `break` leaves with the values as they are; the test then ends with both outcomes in control flow `p`.
            try a.frames.items[a.frames.items.len - 1].breaks.append(a.gpa, try a.snapshot());
            at = try a.nodeTo(&.{p});
        }
        return a.block(at, f.body);
    }

    // ---- functions ----

    fn function(a: *Analyzer, fn_node: Index) Allocator.Error!?diag.Diagnostic {
        const f = a.tree.extraData(ast.FnDecl, a.tree.data(fn_node).lhs);
        a.fn_node = fn_node;
        a.entry = null;
        for (a.checked.interface.entry_points) |ep| {
            if (ep.function == fn_node) a.entry = ep;
        }
        a.g = .empty;
        a.env = .empty;
        a.var_index = .empty;
        a.lets = .empty;
        a.ptr_lets = .empty;
        a.frames = .empty;
        for (0..3) |_| _ = try a.node();
        const params = a.tree.list(f.params_start, f.params_end);
        if (a.entry == null) for (params) |_| {
            _ = try a.node();
        };
        a.value_return = if (f.ret_type != ast.none) try a.node() else none_id;
        _ = try a.block(cf_start, f.body);
        return a.finish(params);
    }

    /// The nodes reachable from `start`, as the node each was first reached from (`none_id` for the rest), depth first with the
    /// most recently added edge first.
    fn reach(a: *Analyzer, start: Id) Allocator.Error![]Id {
        const from = try a.gpa.alloc(Id, a.g.items.len);
        @memset(from, none_id);
        from[start] = start;
        var stack: std.ArrayList(Id) = .empty;
        try stack.append(a.gpa, start);
        while (stack.pop()) |n| {
            for (a.g.items[n].edges.items) |t| {
                if (from[t] != none_id) continue;
                from[t] = n;
                try stack.append(a.gpa, t);
            }
        }
        return from;
    }

    /// The nodes from `rtu` to `target`.
    fn pathTo(a: *Analyzer, from: []const Id, start: Id, target: Id) Allocator.Error![]const Id {
        var path: std.ArrayList(Id) = .empty;
        var n = target;
        while (true) {
            try path.append(a.gpa, n);
            if (n == start) break;
            n = from[n];
        }
        std.mem.reverse(Id, path.items);
        return path.items;
    }

    fn finish(a: *Analyzer, params: []const u32) Allocator.Error!?diag.Diagnostic {
        const from = try a.reach(rtu);
        if (from[may] != none_id) return try a.failure(try a.pathTo(from, rtu, may));
        if (a.entry != null) return null;
        const param_tags = try a.gpa.alloc(?Origin, params.len);
        const param_return = try a.gpa.alloc(bool, params.len);
        @memset(param_tags, null);
        @memset(param_return, false);
        var tags: Tags = .{ .call_site = null, .params = param_tags, .param_return = param_return, .return_may_be_non_uniform = false };
        if (from[cf_start] != none_id) {
            // Tint names the first requirement in source order; every one of them reaches the start of the function. A
            // built-in's uniform argument comes with its call's requirement of uniform control flow, which is the one named.
            const first = for (a.g.items[rtu].edges.items) |site| {
                if (a.g.items[site].site.? != .builtin_arg) break site;
            } else unreachable;
            var origin = a.baseOrigin(a.g.items[first].site.?);
            origin.notes = &.{};
            tags.call_site = origin;
        }
        for (params, param_tags, 0..) |p, *out, i| {
            const id: Id = first_param + @as(Id, @intCast(i));
            if (from[id] == none_id) continue;
            const path = try a.pathTo(from, rtu, id);
            var notes: std.ArrayList(diag.Note) = .empty;
            const base = a.baseOrigin(a.g.items[path[1]].site.?);
            const mid = path[2 .. path.len - 1];
            try notes.appendSlice(a.gpa, base.notes);
            switch (a.g.items[path[1]].site.?) {
                // Where the requirement comes from a call, the parameter is explained as the source of the argument's value.
                .arg => |g| {
                    try notes.append(a.gpa, .{ .span = a.span(g.arg), .message = "possibly non-uniform value passed here" });
                    if (mid.len > 0) if (a.g.items[mid[mid.len - 1]].reason) |r| try notes.append(a.gpa, r);
                },
                // A built-in's argument is explained by the use of the parameter in it.
                .builtin_arg => if (mid.len > 0) if (a.g.items[mid[mid.len - 1]].reason) |r| try notes.append(a.gpa, r),
                else => {
                    try notes.append(a.gpa, a.controlNote(mid));
                    try notes.append(a.gpa, .{
                        .span = a.tree.tokens[a.tree.mainToken(p)].span(),
                        .message = try std.fmt.allocPrint(a.gpa, "parameter '{s}' of '{s}' may be non-uniform", .{ a.name(a.tree.mainToken(p)), a.fnName(a.fn_node) }),
                    });
                },
            }
            var origin = base;
            origin.notes = notes.items;
            out.* = origin;
        }
        if (a.value_return != none_id) {
            const back = try a.reach(a.value_return);
            tags.return_may_be_non_uniform = back[may] != none_id;
            for (param_return, 0..) |*out, i| out.* = back[first_param + @as(Id, @intCast(i))] != none_id;
        }
        try a.tags.put(a.gpa, a.fn_node, tags);
        return null;
    }

    /// What a requirement site says about its origin, as far as a tag needs: the built-in and how many calls away it is.
    fn baseOrigin(a: *Analyzer, site: Site) Origin {
        switch (site) {
            .builtin => |b| return .{ .name = b.name, .span = b.span, .depth = 0, .notes = &.{}, .subgroup = b.subgroup },
            .builtin_arg => |b| return .{ .name = b.name, .span = a.span(b.arg), .depth = 0, .notes = &.{}, .arg = b.index },
            .call => |c| return .{ .name = c.origin.name, .span = c.origin.span, .depth = c.origin.depth + 1, .notes = &.{}, .arg = c.origin.arg, .subgroup = c.origin.subgroup },
            .arg => |g| return .{ .name = g.origin.name, .span = g.origin.span, .depth = g.origin.depth + 1, .notes = g.origin.notes, .arg = g.origin.arg, .subgroup = g.origin.subgroup },
        }
    }

    /// The note for the control-flow construct nearest the source of non-uniformity along `path`.
    /// Control flow can only become non-uniform through such a construct, so there is one on every path that gets here.
    fn controlNote(a: *const Analyzer, path: []const Id) diag.Note {
        var i = path.len;
        while (true) {
            i -= 1;
            if (a.g.items[path[i]].control) |c| return .{ .span = c, .message = "control flow depends on possibly non-uniform value" };
        }
    }

    /// The error for the path `rtu ... may`: at the built-in, with notes that lead from there to the source of non-uniformity.
    fn failure(a: *Analyzer, path: []const Id) Allocator.Error!diag.Diagnostic {
        const site = a.g.items[path[1]].site.?;
        const origin = a.baseOrigin(site);
        var notes: std.ArrayList(diag.Note) = .empty;
        switch (site) {
            .builtin, .builtin_arg => {},
            .call => |c| try notes.append(a.gpa, .{
                .span = a.span(c.call),
                .message = try std.fmt.allocPrint(a.gpa, "called {s}by '{s}' from '{s}'", .{
                    if (c.origin.depth > 0) "indirectly " else "",
                    a.fnName(c.callee),
                    a.fnName(a.fn_node),
                }),
            }),
            .arg => |g| {
                try notes.appendSlice(a.gpa, g.origin.notes);
                try notes.append(a.gpa, .{ .span = a.span(g.arg), .message = "possibly non-uniform value passed here" });
            },
        }
        const mid = path[2 .. path.len - 1];
        // After an argument Tint names only the source of the non-uniform value.
        if (site != .arg and site != .builtin_arg) try notes.append(a.gpa, a.controlNote(mid));
        if (mid.len > 0) if (a.g.items[mid[mid.len - 1]].reason) |r| try notes.append(a.gpa, r);
        const message = if (origin.arg) |i|
            try std.fmt.allocPrint(a.gpa, "'{s}' requires argument {d} to be uniform", .{ origin.name, i })
        else
            try std.fmt.allocPrint(a.gpa, "'{s}' must only be called from {s}uniform control flow", .{ origin.name, if (origin.subgroup) "subgroup " else "" });
        return .{ .span = origin.span, .message = message, .notes = notes.items };
    }
};

/// Analyses every function of the module `tree` (which `checked` typed without error) and returns the first uniformity
/// failure, or null. Everything it allocates comes from `gpa`, an arena.
pub fn analyze(gpa: Allocator, tree: ast.Ast, res: resolve.Resolution, checked: *const check.Checked) Allocator.Error!?diag.Diagnostic {
    var a: Analyzer = .{ .gpa = gpa, .tree = tree, .res = res, .checked = checked };
    for (res.order) |n| {
        if (tree.tag(n) != .fn_decl) continue;
        if (try a.function(n)) |d| return d;
    }
    return null;
}
