//! Name resolution: binds every identifier of a parsed module to its declaration, checks that each name is used in a
//! position its kind allows, rejects dependency cycles, and says which constructs the front end does not support.
//!
//! Scoping follows the spec. Module scope is order independent; a function's scope is lexical, and a local is visible
//! only after its declaration ends (`let x = x;` reads the outer `x`). Parameters and the outermost block of a body share
//! one scope, so a `let` cannot redeclare a parameter. User declarations shadow the predeclared types, functions and
//! enumerants (address spaces, access modes, texel formats), which are looked up last.
//!
//! The first error stops the phase. Its order is Tint's, measured with Chromium 153 (see `cases/resolve/`):
//!
//! 1. attribute names that are not scoped (`@builtin(position)`, `@interpolate(flat, center)`) must be valid names;
//! 2. module-scope declarations in source order: unsupported ones, then redeclarations;
//! 3. a walk of every declaration reports local redeclarations and records what each identifier refers to;
//! 4. a dependency cycle between module-scope declarations (functions, types, variables and constants alike);
//! 5. per declaration, dependencies first and ties in source order, the identifiers in source order: unresolved ones,
//!    ones of the wrong kind for their position, and uses of predeclared names outside the supported scope.
//!
//! So an unresolved name in an early function is reported after a cycle in a later declaration, and a local redeclaration
//! before it. Out-of-scope declarations are the ones the design's inventory excludes (`alias`, `override`, `const_assert`,
//! `diagnostic`); out-of-scope predeclared types and functions are reported where they are used, after the check that the
//! extension a gated one needs (`f16`, `subgroups`) is enabled.
const std = @import("std");
const ast = @import("ast.zig");
const diag = @import("diag.zig");
const directives = @import("directives.zig");
const lexer = @import("lexer.zig");
const source = @import("source.zig");

const Index = ast.Index;
const Allocator = std.mem.Allocator;

/// What a predeclared name is.
pub const Kind = enum { type, function, address_space, access, texel_format };

/// How a predeclared type (or function) takes template arguments, which decides how the resolver reads them.
pub const TemplateArgs = enum {
    /// Not templated, or the arguments are not resolved specially (they are read as values or types).
    none,
    /// Every argument is a type: `vec3<f32>`, `mat2x2<f32>`, `texture_2d<f32>`, `atomic<u32>`.
    type,
    /// `array<type, count>`.
    array,
    /// `ptr<address_space, type, access>`.
    ptr,
    /// `texture_storage_2d<texel_format, access>`.
    storage_texture,
};

/// One predeclared name of the language.
pub const Entry = struct {
    name: []const u8,
    kind: Kind,
    /// How Tint prints a type: `vec3<f32>` for `vec3f`. The name itself for everything else.
    print: []const u8,
    /// Whether the front end handles it (the design's inventory); using one that is not is an `unsupported` error.
    supported: bool,
    template_args: TemplateArgs = .none,
};

/// An index into `table`: a predeclared name.
pub const Predeclared = enum(u16) {
    _,

    /// The table entry.
    pub fn entry(self: Predeclared) Entry {
        return table[@backingInt(self)];
    }
};

/// What an identifier node refers to.
pub const Ref = union(enum) {
    /// The declaring node: `fn_decl`, `struct_decl`, `var_decl`, `const_decl` or `let_decl` (local or module), or `fn_param`.
    decl: Index,
    /// A predeclared type, built-in function or enumerant.
    predeclared: Predeclared,
};

/// The outcome of resolving a module.
pub const Resolution = struct {
    /// Indexed by node: what each `ident` node refers to. Null for every other node, for the names that are not looked up
    /// (`@builtin` and `@interpolate` arguments), and for all nodes when there is a diagnostic.
    refs: []const ?Ref,
    /// The module-scope `fn_decl`, `var_decl`, `const_decl` and `struct_decl` nodes, every declaration after the ones it depends on.
    order: []const Index,
    /// The first error, if any.
    diagnostic: ?diag.Diagnostic,
    /// The extensions the module's `enable` directives turn on.
    enabled: directives.Extensions = .empty,
    /// The device features its directives need.
    requires: directives.Needs = .empty,
};

const supported_builtin_functions = [_][]const u8{
    "abs",                    "atan2",                     "clamp",                "cos",                  "cosh",                 "cross",                "dot",
    "exp",                    "floor",                     "fract",                "fwidth",               "inverseSqrt",          "length",               "log",
    "max",                    "min",                       "mix",                  "normalize",            "pow",                  "reflect",              "round",
    "select",                 "sin",                       "smoothstep",           "sqrt",                 "step",                 "arrayLength",          "textureSample",
    "textureLoad",            "textureStore",              "textureDimensions",    "textureSampleLevel",   "storageBarrier",       "textureBarrier",       "workgroupBarrier",
    "workgroupUniformLoad",   "subgroupAdd",               "subgroupAll",          "subgroupAnd",          "subgroupAny",          "subgroupBallot",       "subgroupBroadcast",
    "subgroupBroadcastFirst", "subgroupElect",             "subgroupExclusiveAdd", "subgroupExclusiveMul", "subgroupInclusiveAdd", "subgroupInclusiveMul", "subgroupMax",
    "subgroupMin",            "subgroupMul",               "subgroupOr",           "subgroupShuffle",      "subgroupShuffleDown",  "subgroupShuffleUp",    "subgroupShuffleXor",
    "subgroupXor",            "quadBroadcast",             "quadSwapDiagonal",     "quadSwapX",            "quadSwapY",            "atomicLoad",           "atomicStore",
    "atomicAdd",              "atomicSub",                 "atomicMax",            "atomicMin",            "atomicAnd",            "atomicOr",             "atomicXor",
    "atomicExchange",         "atomicCompareExchangeWeak",
};

const unsupported_builtin_functions = [_][]const u8{
    "acos",                 "acosh",                     "all",                  "any",                          "asin",             "asinh",              "atan",
    "atanh",                "bitcast",                   "ceil",                 "countLeadingZeros",            "countOneBits",     "countTrailingZeros", "degrees",
    "determinant",          "distance",                  "dot4I8Packed",         "dot4U8Packed",                 "dpdx",             "dpdxCoarse",         "dpdxFine",
    "dpdy",                 "dpdyCoarse",                "dpdyFine",             "exp2",                         "extractBits",      "faceForward",        "firstLeadingBit",
    "firstTrailingBit",     "fma",                       "frexp",                "fwidthCoarse",                 "fwidthFine",       "insertBits",         "ldexp",
    "log2",                 "modf",                      "pack2x16float",        "pack2x16snorm",                "pack2x16unorm",    "pack4x8snorm",       "pack4x8unorm",
    "pack4xI8",             "pack4xI8Clamp",             "pack4xU8",             "pack4xU8Clamp",                "quantizeToF16",    "radians",            "refract",
    "reverseBits",          "saturate",                  "sign",                 "sinh",                         "tan",              "tanh",               "transpose",
    "trunc",                "unpack2x16float",           "unpack2x16snorm",      "unpack2x16unorm",              "unpack4x8snorm",   "unpack4x8unorm",     "unpack4xI8",
    "unpack4xU8",           "textureGather",             "textureGatherCompare", "textureNumLayers",             "textureNumLevels", "textureNumSamples",  "textureSampleBias",
    "textureSampleCompare", "textureSampleCompareLevel", "textureSampleGrad",    "textureSampleBaseClampToEdge",
};

/// The address spaces a program can name. `handle` is the space of textures and samplers; the language gives it no name.
const address_spaces = [_][]const u8{ "function", "private", "workgroup", "uniform", "storage", "immediate" };
const access_modes = [_][]const u8{ "read", "write", "read_write" };
const texel_formats = [_][]const u8{
    "bgra8unorm",   "r16float",    "r16sint",    "r16snorm",    "r16uint",       "r16unorm",    "r32float",    "r32sint",    "r32uint",
    "r8sint",       "r8snorm",     "r8uint",     "r8unorm",     "rg11b10ufloat", "rg16float",   "rg16sint",    "rg16snorm",  "rg16uint",
    "rg16unorm",    "rg32float",   "rg32sint",   "rg32uint",    "rg8sint",       "rg8snorm",    "rg8uint",     "rg8unorm",   "rgb10a2uint",
    "rgb10a2unorm", "rgba16float", "rgba16sint", "rgba16snorm", "rgba16uint",    "rgba16unorm", "rgba32float", "rgba32sint", "rgba32uint",
    "rgba8sint",    "rgba8snorm",  "rgba8uint",  "rgba8unorm",
};
const builtin_values = [_][]const u8{
    "clip_distances",      "frag_depth",             "front_facing",  "global_invocation_id",   "global_invocation_index", "instance_index",
    "local_invocation_id", "local_invocation_index", "num_subgroups", "num_workgroups",         "position",                "primitive_index",
    "sample_index",        "sample_mask",            "subgroup_id",   "subgroup_invocation_id", "subgroup_size",           "vertex_index",
    "workgroup_id",        "workgroup_index",
};
const interpolation_types = [_][]const u8{ "perspective", "linear", "flat" };
const interpolation_samplings = [_][]const u8{ "center", "centroid", "sample", "first", "either" };

/// Every predeclared name: the types (and their `vec3f`-style aliases), the built-in functions, and the enumerants.
pub const table: [table_len]Entry = buildTable();

const table_len = countTable();

fn countTable() usize {
    @setEvalBranchQuota(100_000);
    var n: usize = 0;
    var sink: [1024]Entry = undefined;
    fill(&sink, &n);
    return n;
}

fn buildTable() [table_len]Entry {
    @setEvalBranchQuota(100_000);
    var n: usize = 0;
    var sink: [1024]Entry = undefined;
    fill(&sink, &n);
    return sink[0..table_len].*;
}

fn add(sink: []Entry, n: *usize, name: []const u8, kind: Kind, print: []const u8, supported: bool, template_args: TemplateArgs) void {
    sink[n.*] = .{ .name = name, .kind = kind, .print = print, .supported = supported, .template_args = template_args };
    n.* += 1;
}

fn fill(sink: []Entry, n: *usize) void {
    for ([_][]const u8{ "bool", "i32", "u32", "f32", "f16", "i64", "u64" }) |t| add(sink, n, t, .type, t, true, .none);
    add(sink, n, "array", .type, "array", true, .array);
    add(sink, n, "binding_array", .type, "binding_array", true, .array);
    add(sink, n, "atomic", .type, "atomic", true, .type);
    add(sink, n, "ptr", .type, "ptr", false, .ptr);
    add(sink, n, "sampler", .type, "sampler", true, .none);
    add(sink, n, "sampler_comparison", .type, "sampler_comparison", false, .none);
    add(sink, n, "texture_2d", .type, "texture_2d", true, .type);
    add(sink, n, "texture_storage_2d", .type, "texture_storage_2d", true, .storage_texture);
    for ([_][]const u8{ "texture_1d", "texture_2d_array", "texture_3d", "texture_cube", "texture_cube_array", "texture_multisampled_2d" }) |t| add(sink, n, t, .type, t, false, .type);
    for ([_][]const u8{ "texture_depth_2d", "texture_depth_2d_array", "texture_depth_cube", "texture_depth_cube_array", "texture_depth_multisampled_2d", "texture_external" }) |t| add(sink, n, t, .type, t, false, .none);
    for ([_][]const u8{ "texture_storage_1d", "texture_storage_2d_array", "texture_storage_3d" }) |t| add(sink, n, t, .type, t, false, .storage_texture);
    for ([_][]const u8{ "2", "3", "4" }) |d| {
        add(sink, n, "vec" ++ d, .type, "vec" ++ d, true, .type);
        for ([_]struct { []const u8, []const u8 }{ .{ "f", "f32" }, .{ "i", "i32" }, .{ "u", "u32" }, .{ "h", "f16" } }) |s| {
            add(sink, n, "vec" ++ d ++ s[0], .type, "vec" ++ d ++ "<" ++ s[1] ++ ">", true, .none);
        }
    }
    for ([_][]const u8{ "2", "3", "4" }) |c| for ([_][]const u8{ "2", "3", "4" }) |r| {
        const base = "mat" ++ c ++ "x" ++ r;
        add(sink, n, base, .type, base, true, .type);
        add(sink, n, base ++ "f", .type, base ++ "<f32>", true, .none);
        add(sink, n, base ++ "h", .type, base ++ "<f16>", true, .none);
    };
    for (supported_builtin_functions) |f| add(sink, n, f, .function, f, true, .none);
    for (unsupported_builtin_functions) |f| add(sink, n, f, .function, f, false, if (std.mem.eql(u8, f, "bitcast")) .type else .none);
    for (address_spaces) |e| add(sink, n, e, .address_space, e, true, .none);
    for (access_modes) |e| add(sink, n, e, .access, e, true, .none);
    for (texel_formats) |e| add(sink, n, e, .texel_format, e, true, .none);
}

const predeclared_map = blk: {
    @setEvalBranchQuota(100_000);
    var kvs: [table_len]struct { []const u8, Predeclared } = undefined;
    for (table, 0..) |e, i| kvs[i] = .{ e.name, @fromBackingInt(@intCast(i)) };
    break :blk std.StaticStringMap(Predeclared).initComptime(kvs);
};

/// The predeclared name `name`, if there is one.
pub fn predeclared(name: []const u8) ?Predeclared {
    return predeclared_map.get(name);
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |e| if (std.mem.eql(u8, e, name)) return true;
    return false;
}

/// Where in the grammar an identifier is used, which decides what it may refer to.
const Position = enum { value, type, call, address_space, access, texel_format, either };

fn positionWord(p: Position) []const u8 {
    return switch (p) {
        .value, .either => "value",
        .type => "type",
        .call => "call target",
        .address_space => "address space",
        .access => "access",
        .texel_format => "texel format",
    };
}

/// One identifier use (or unsupported construct) to judge in the last step.
const Event = struct {
    node: Index,
    position: Position,
    /// Outside any function body: module-scope variables and user functions cannot be used there.
    module_scope: bool,
    /// Set for a construct to refuse rather than an identifier to judge.
    unsupported: ?[]const u8 = null,
};

const Dep = struct { target: u32, ref_node: Index };

const Local = struct { name: []const u8, node: Index };

const Error = error{ OutOfMemory, Failed };

const no_global = std.math.maxInt(u32);

const Resolver = struct {
    gpa: Allocator,
    tree: ast.Ast,
    refs: []?Ref,
    /// The extensions the module enables, which the gated predeclared names need.
    enabled: directives.Extensions = .empty,
    /// Module-scope names to their declaring node.
    names: std.StringHashMapUnmanaged(Index) = .empty,
    /// The module-scope declarations in source order, and a node-indexed map back to the position in that list.
    globals: std.ArrayList(Index) = .empty,
    global_of: []u32,
    deps: std.ArrayList(Dep) = .empty,
    /// `dep_start[g]..dep_start[g + 1]` are the dependencies of global `g`, in order of first reference.
    dep_start: std.ArrayList(u32) = .empty,
    /// Which global last recorded a dependency on each global, plus one (to deduplicate).
    seen: std.ArrayList(u32) = .empty,
    events: std.ArrayList(Event) = .empty,
    event_start: std.ArrayList(u32) = .empty,
    locals: std.ArrayList(Local) = .empty,
    marks: std.ArrayList(u32) = .empty,
    work: std.ArrayList(Item) = .empty,
    current: u32 = 0,
    in_body: bool = false,
    failure: ?diag.Diagnostic = null,

    const Item = struct { node: Index, position: Position };

    // ---- helpers ----

    fn fail(r: *Resolver, span: source.Span, message: []const u8, notes: []const diag.Note) Error {
        r.failure = .{ .span = span, .message = message, .notes = notes };
        return error.Failed;
    }

    fn failFmt(r: *Resolver, span: source.Span, notes: []const diag.Note, comptime fmt: []const u8, args: anytype) Error {
        const message = std.fmt.allocPrint(r.gpa, fmt, args) catch return error.OutOfMemory;
        return r.fail(span, message, notes);
    }

    fn failUnsupported(r: *Resolver, span: source.Span, construct: []const u8) Error {
        const message = diag.unsupportedMessage(r.gpa, construct) catch return error.OutOfMemory;
        return r.fail(span, message, &.{});
    }

    fn text(r: *const Resolver, token: u32) []const u8 {
        return r.tree.tokenText(token);
    }

    fn tokenSpan(r: *const Resolver, token: u32) source.Span {
        return r.tree.tokens[token].span();
    }

    fn nameToken(r: *const Resolver, node: Index) u32 {
        const d = r.tree.data(node);
        return switch (r.tree.tag(node)) {
            .fn_decl => r.tree.extraData(ast.FnDecl, d.lhs).name_token,
            .var_decl => r.tree.extraData(ast.VarDecl, d.lhs).name_token,
            .const_decl, .let_decl, .override_decl => r.tree.extraData(ast.ValueDecl, d.lhs).name_token,
            .struct_decl => d.lhs,
            else => r.tree.mainToken(node), // fn_param
        };
    }

    /// Where Tint points for a declaration: the keyword at module scope and for a local `var`, the name for the rest.
    fn declSpan(r: *const Resolver, node: Index, local: bool) source.Span {
        const named = switch (r.tree.tag(node)) {
            .let_decl, .const_decl => local,
            .fn_param => true,
            else => false,
        };
        return r.tokenSpan(if (named) r.nameToken(node) else r.tree.mainToken(node));
    }

    /// How a declaration is named in "cannot use ... as ..." (`note` false) and in "... declared here" (`note` true).
    fn declLabel(r: *Resolver, node: Index, note: bool) Allocator.Error![]const u8 {
        const name = r.text(r.nameToken(node));
        return switch (r.tree.tag(node)) {
            .struct_decl => if (note) std.fmt.allocPrint(r.gpa, "'struct {s}'", .{name}) else std.fmt.allocPrint(r.gpa, "type '{s}'", .{name}),
            .fn_decl => std.fmt.allocPrint(r.gpa, "function '{s}'", .{name}),
            .fn_param => std.fmt.allocPrint(r.gpa, "parameter '{s}'", .{name}),
            .var_decl => std.fmt.allocPrint(r.gpa, "'var {s}'", .{name}),
            .const_decl => std.fmt.allocPrint(r.gpa, "'const {s}'", .{name}),
            else => std.fmt.allocPrint(r.gpa, "'let {s}'", .{name}), // let_decl
        };
    }

    fn refLabel(r: *Resolver, ref: Ref) Allocator.Error![]const u8 {
        switch (ref) {
            .decl => |d| return r.declLabel(d, false),
            .predeclared => |p| {
                const e = p.entry();
                return switch (e.kind) {
                    .type => std.fmt.allocPrint(r.gpa, "type '{s}'", .{e.print}),
                    .function => std.fmt.allocPrint(r.gpa, "builtin function '{s}'", .{e.name}),
                    .address_space => std.fmt.allocPrint(r.gpa, "address space '{s}'", .{e.name}),
                    .access => std.fmt.allocPrint(r.gpa, "access enumerant '{s}'", .{e.name}),
                    .texel_format => std.fmt.allocPrint(r.gpa, "texel format '{s}'", .{e.name}),
                };
            },
        }
    }

    fn declaredHere(r: *Resolver, node: Index) Allocator.Error!diag.Note {
        return .{ .span = r.declSpan(node, r.global_of[node] == no_global), .message = try std.fmt.allocPrint(r.gpa, "{s} declared here", .{try r.declLabel(node, true)}) };
    }

    fn notes1(r: *Resolver, note: diag.Note) Allocator.Error![]const diag.Note {
        return r.gpa.dupe(diag.Note, &.{note});
    }

    // ---- attribute names ----

    /// `@builtin(name)` and `@interpolate(type, sampling)` take literal enumerant names, which no declaration can shadow.
    fn checkAttributeNames(r: *Resolver) Error!void {
        const tags = r.tree.nodes.items(.tag);
        for (tags, 0..) |t, i| {
            if (t != .attr_args) continue;
            const node: Index = @intCast(i);
            const args = r.tree.list(r.tree.data(node).lhs, r.tree.data(node).rhs);
            const name = r.text(r.tree.mainToken(node));
            if (std.mem.eql(u8, name, "builtin")) {
                try r.checkName(args[0], &builtin_values, "expected builtin value name");
            } else if (std.mem.eql(u8, name, "interpolate")) {
                try r.checkName(args[0], &interpolation_types, "expected interpolation type name");
                if (args.len > 1) try r.checkName(args[1], &interpolation_samplings, "expected interpolation sampling name");
            }
        }
    }

    fn checkName(r: *Resolver, arg: Index, valid: []const []const u8, message: []const u8) Error!void {
        const token = r.tree.mainToken(arg);
        if (!contains(valid, r.text(token))) return r.fail(r.tokenSpan(token), message, &.{});
    }

    // ---- module scope ----

    fn declareGlobals(r: *Resolver) Error!void {
        const root = r.tree.data(0);
        for (r.tree.list(root.lhs, root.rhs)) |n| {
            const t = r.tree.tag(n);
            const construct: []const u8 = switch (t) {
                .diagnostic_directive => "diagnostic",
                .alias_decl => "alias",
                .override_decl => "override",
                .const_assert => "const_assert",
                else => "",
            };
            if (construct.len != 0) return r.failUnsupported(r.tokenSpan(r.tree.mainToken(n)), construct);
            switch (t) {
                .fn_decl, .var_decl, .const_decl, .struct_decl => {},
                else => continue, // a lone `;`
            }
            const name = r.text(r.nameToken(n));
            const slot = try r.names.getOrPut(r.gpa, name);
            if (slot.found_existing) {
                const note: diag.Note = .{ .span = r.declSpan(slot.value_ptr.*, false), .message = try std.fmt.allocPrint(r.gpa, "'{s}' previously declared here", .{name}) };
                return r.failFmt(r.declSpan(n, false), try r.notes1(note), "redeclaration of '{s}'", .{name});
            }
            slot.value_ptr.* = n;
            r.global_of[n] = @intCast(r.globals.items.len);
            try r.globals.append(r.gpa, n);
        }
    }

    // ---- scopes ----

    fn openScope(r: *Resolver) Allocator.Error!void {
        try r.marks.append(r.gpa, @intCast(r.locals.items.len));
    }

    fn closeScope(r: *Resolver) void {
        r.locals.shrinkRetainingCapacity(r.marks.pop().?);
    }

    fn declareLocal(r: *Resolver, node: Index) Error!void {
        const name = r.text(r.nameToken(node));
        var i = r.locals.items.len;
        const floor = r.marks.items[r.marks.items.len - 1];
        while (i > floor) {
            i -= 1;
            const prev = r.locals.items[i];
            if (std.mem.eql(u8, prev.name, name)) {
                const note: diag.Note = .{ .span = r.declSpan(prev.node, true), .message = try std.fmt.allocPrint(r.gpa, "'{s}' previously declared here", .{name}) };
                return r.failFmt(r.declSpan(node, true), try r.notes1(note), "redeclaration of '{s}'", .{name});
            }
        }
        try r.locals.append(r.gpa, .{ .name = name, .node = node });
    }

    fn lookup(r: *const Resolver, name: []const u8) ?Ref {
        var i = r.locals.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, r.locals.items[i].name, name)) return .{ .decl = r.locals.items[i].node };
        }
        if (r.names.get(name)) |d| return .{ .decl = d };
        if (predeclared(name)) |p| return .{ .predeclared = p };
        return null;
    }

    // ---- walking declarations ----

    fn walkGlobal(r: *Resolver, node: Index) Error!void {
        const d = r.tree.data(node);
        switch (r.tree.tag(node)) {
            .fn_decl => {
                const f = r.tree.extraData(ast.FnDecl, d.lhs);
                try r.attributes(f.attrs_start, f.attrs_end);
                const params = r.tree.list(f.params_start, f.params_end);
                for (params) |p| {
                    const pd = r.tree.data(p);
                    const pa = r.tree.extraData(ast.Range, pd.rhs);
                    try r.attributes(pa.start, pa.end);
                    try r.expr(pd.lhs, .type);
                }
                try r.attributes(f.ret_attrs_start, f.ret_attrs_end);
                if (f.ret_type != ast.none) try r.expr(f.ret_type, .type);
                r.in_body = true;
                try r.openScope();
                for (params) |p| try r.declareLocal(p);
                try r.block(f.body, false);
                r.closeScope();
                r.in_body = false;
            },
            .var_decl => try r.variable(node),
            .const_decl => try r.value(node),
            .struct_decl => {
                for (r.tree.rangeAt(d.rhs)) |m| {
                    const md = r.tree.data(m);
                    const ma = r.tree.extraData(ast.Range, md.rhs);
                    try r.attributes(ma.start, ma.end);
                    try r.expr(md.lhs, .type);
                }
            },
            else => unreachable,
        }
    }

    fn variable(r: *Resolver, node: Index) Error!void {
        const v = r.tree.extraData(ast.VarDecl, r.tree.data(node).lhs);
        try r.attributes(v.attrs_start, v.attrs_end);
        for (r.tree.list(v.tmpl_start, v.tmpl_end), 0..) |a, k| try r.expr(a, if (k == 0) .address_space else .access);
        if (v.type != ast.none) try r.expr(v.type, .type);
        if (v.init != ast.none) try r.expr(v.init, .value);
    }

    fn value(r: *Resolver, node: Index) Error!void {
        const v = r.tree.extraData(ast.ValueDecl, r.tree.data(node).lhs);
        try r.attributes(v.attrs_start, v.attrs_end);
        if (v.type != ast.none) try r.expr(v.type, .type);
        if (v.init != ast.none) try r.expr(v.init, .value);
    }

    fn attributes(r: *Resolver, start: u32, end: u32) Error!void {
        for (r.tree.list(start, end)) |a| {
            const d = r.tree.data(a);
            switch (r.tree.tag(a)) {
                .attr_diagnostic => try r.unsupportedEvent(a, "diagnostic"),
                .attr_args => {
                    const name = r.text(r.tree.mainToken(a));
                    if (std.mem.eql(u8, name, "builtin") or std.mem.eql(u8, name, "interpolate")) continue;
                    for (r.tree.list(d.lhs, d.rhs)) |arg| try r.expr(arg, .value);
                },
                else => {},
            }
        }
    }

    fn unsupportedEvent(r: *Resolver, node: Index, construct: []const u8) Allocator.Error!void {
        try r.events.append(r.gpa, .{ .node = node, .position = .value, .module_scope = !r.in_body, .unsupported = construct });
    }

    // ---- statements ----

    fn block(r: *Resolver, node: Index, scope: bool) Error!void {
        const b = r.tree.extraData(ast.Block, r.tree.data(node).lhs);
        try r.attributes(b.attrs_start, b.attrs_end);
        if (scope) try r.openScope();
        try r.statements(b.stmts_start, b.stmts_end);
        if (scope) r.closeScope();
    }

    fn statements(r: *Resolver, start: u32, end: u32) Error!void {
        for (r.tree.list(start, end)) |s| try r.statement(s);
    }

    fn statement(r: *Resolver, node: Index) Error!void {
        const d = r.tree.data(node);
        switch (r.tree.tag(node)) {
            .block => try r.block(node, true),
            .var_decl => {
                try r.variable(node);
                try r.declareLocal(node);
            },
            .let_decl, .const_decl => {
                try r.value(node);
                try r.declareLocal(node);
            },
            .return_stmt => if (d.lhs != ast.none) try r.expr(d.lhs, .value),
            .if_stmt => {
                const s = r.tree.extraData(ast.If, d.lhs);
                try r.attributes(s.attrs_start, s.attrs_end);
                try r.expr(s.cond, .value);
                try r.block(s.then, true);
                if (s.otherwise != ast.none) try r.statement(s.otherwise);
            },
            .for_stmt => {
                const s = r.tree.extraData(ast.For, d.lhs);
                try r.attributes(s.attrs_start, s.attrs_end);
                try r.openScope();
                if (s.init != ast.none) try r.statement(s.init);
                if (s.cond != ast.none) try r.expr(s.cond, .value);
                if (s.update != ast.none) try r.statement(s.update);
                try r.block(s.body, true);
                r.closeScope();
            },
            .while_stmt => {
                const s = r.tree.extraData(ast.While, d.lhs);
                try r.attributes(s.attrs_start, s.attrs_end);
                try r.expr(s.cond, .value);
                try r.block(s.body, true);
            },
            .loop_stmt => {
                const s = r.tree.extraData(ast.Loop, d.lhs);
                try r.attributes(s.attrs_start, s.attrs_end);
                try r.attributes(s.body_attrs_start, s.body_attrs_end);
                try r.openScope();
                try r.statements(s.stmts_start, s.stmts_end);
                if (s.continuing != ast.none) {
                    const c = r.tree.extraData(ast.Continuing, r.tree.data(s.continuing).lhs);
                    try r.attributes(c.attrs_start, c.attrs_end);
                    try r.openScope();
                    try r.statements(c.stmts_start, c.stmts_end);
                    if (c.break_if != ast.none) try r.expr(c.break_if, .value);
                    r.closeScope();
                }
                r.closeScope();
            },
            .switch_stmt => {
                const s = r.tree.extraData(ast.Switch, d.lhs);
                try r.attributes(s.attrs_start, s.attrs_end);
                try r.expr(s.selector, .value);
                try r.attributes(s.body_attrs_start, s.body_attrs_end);
                for (r.tree.list(s.clauses_start, s.clauses_end)) |c| {
                    const cd = r.tree.data(c);
                    if (r.tree.tag(c) == .case_clause) {
                        for (r.tree.rangeAt(cd.lhs)) |sel| {
                            if (r.tree.tag(sel) != .default_selector) try r.expr(sel, .value);
                        }
                    }
                    try r.block(cd.rhs, true);
                }
            },
            .assign => {
                try r.expr(d.lhs, .value);
                try r.expr(d.rhs, .value);
            },
            .phony_assign, .increment, .decrement, .call_stmt => try r.expr(d.lhs, .value),
            .const_assert => try r.unsupportedEvent(node, "const_assert"),
            else => {}, // break, continue, discard, empty
        }
    }

    // ---- expressions ----

    /// Walks the expression or type `root` in source order with an explicit stack (a chain of `a + b + c ...` is as deep as it is long).
    fn expr(r: *Resolver, root: Index, position: Position) Error!void {
        r.work.clearRetainingCapacity();
        try r.work.append(r.gpa, .{ .node = root, .position = position });
        while (r.work.pop()) |item| {
            const n = item.node;
            const d = r.tree.data(n);
            switch (r.tree.tag(n)) {
                .ident => try r.identifier(n, item.position),
                .call => {
                    const args = r.tree.rangeAt(d.rhs);
                    var i = args.len;
                    while (i > 0) : (i -= 1) try r.work.append(r.gpa, .{ .node = args[i - 1], .position = .value });
                    try r.work.append(r.gpa, .{ .node = d.lhs, .position = .call });
                },
                // Parentheses around a type argument leave it a type: `array<(f32), 2>`.
                .paren => try r.work.append(r.gpa, .{ .node = d.lhs, .position = if (item.position == .type) .type else .value }),
                .unary, .member => try r.work.append(r.gpa, .{ .node = d.lhs, .position = .value }),
                .binary, .index => {
                    try r.work.append(r.gpa, .{ .node = d.rhs, .position = .value });
                    try r.work.append(r.gpa, .{ .node = d.lhs, .position = .value });
                },
                else => {}, // literals
            }
        }
    }

    fn identifier(r: *Resolver, node: Index, position: Position) Error!void {
        const ref = r.lookup(r.text(r.tree.mainToken(node)));
        r.refs[node] = ref;
        try r.events.append(r.gpa, .{ .node = node, .position = position, .module_scope = !r.in_body });
        if (ref != null and ref.? == .decl and r.global_of[ref.?.decl] != no_global) {
            const target = r.global_of[ref.?.decl];
            if (r.seen.items[target] != r.current + 1) {
                r.seen.items[target] = r.current + 1;
                try r.deps.append(r.gpa, .{ .target = target, .ref_node = node });
            }
        }
        const d = r.tree.data(node);
        const args = r.tree.list(d.lhs, d.rhs);
        var i = args.len;
        while (i > 0) : (i -= 1) try r.work.append(r.gpa, .{ .node = args[i - 1], .position = templateArgPosition(ref, i - 1) });
    }

    // ---- cycles ----

    fn kindWord(r: *const Resolver, node: Index) []const u8 {
        return switch (r.tree.tag(node)) {
            .fn_decl => "function",
            .struct_decl => "struct",
            .var_decl => "var",
            else => "const",
        };
    }

    /// Depth-first over the dependencies in declaration order, as Tint does: the first dependency found on the stack closes the
    /// cycle, which is reported from there. Fills `order` with the declarations, dependencies first.
    fn sortOrFindCycle(r: *Resolver, order: *std.ArrayList(Index)) Error!void {
        const n = r.globals.items.len;
        const state = try r.gpa.alloc(u8, n);
        @memset(state, 0);
        const Frame = struct { g: u32, next: u32 };
        var stack: std.ArrayList(Frame) = .empty;
        for (0..n) |root| {
            if (state[root] != 0) continue;
            state[root] = 1;
            try stack.append(r.gpa, .{ .g = @intCast(root), .next = r.dep_start.items[root] });
            while (stack.items.len > 0) {
                const top = &stack.items[stack.items.len - 1];
                if (top.next == r.dep_start.items[top.g + 1]) {
                    state[top.g] = 2;
                    try order.append(r.gpa, r.globals.items[top.g]);
                    _ = stack.pop();
                    continue;
                }
                const dep = r.deps.items[top.next];
                top.next += 1;
                switch (state[dep.target]) {
                    0 => {
                        state[dep.target] = 1;
                        try stack.append(r.gpa, .{ .g = dep.target, .next = r.dep_start.items[dep.target] });
                    },
                    1 => return r.reportCycle(stack.items, dep.target),
                    else => {},
                }
            }
        }
    }

    fn reportCycle(r: *Resolver, stack: anytype, target: u32) Error!void {
        var first: usize = 0;
        while (stack[first].g != target) first += 1;
        var path: std.ArrayList(u8) = .empty;
        var notes: std.ArrayList(diag.Note) = .empty;
        for (stack[first..], 0..) |frame, i| {
            const from = r.globals.items[frame.g];
            const to = r.globals.items[if (first + i + 1 < stack.len) stack[first + i + 1].g else target];
            try path.print(r.gpa, "'{s}' -> ", .{r.text(r.nameToken(from))});
            try notes.append(r.gpa, .{
                .span = r.tokenSpan(r.tree.mainToken(r.deps.items[frame.next - 1].ref_node)),
                .message = try std.fmt.allocPrint(r.gpa, "{s} '{s}' references {s} '{s}' here", .{ r.kindWord(from), r.text(r.nameToken(from)), r.kindWord(to), r.text(r.nameToken(to)) }),
            });
        }
        const decl = r.globals.items[target];
        return r.failFmt(r.declSpan(decl, false), notes.items, "cyclic dependency found: {s}'{s}'", .{ path.items, r.text(r.nameToken(decl)) });
    }

    // ---- judging identifiers ----

    fn judge(r: *Resolver, ev: Event) Error!void {
        if (ev.unsupported) |construct| return r.failUnsupported(r.tokenSpan(r.tree.mainToken(ev.node)), construct);
        const token = r.tree.mainToken(ev.node);
        const span = r.tokenSpan(token);
        const name = r.text(token);
        const ref = r.refs[ev.node] orelse return r.failFmt(span, &.{}, "unresolved {s} '{s}'", .{ positionWord(ev.position), name });
        if (ref == .decl and ev.module_scope) {
            const decl = ref.decl;
            switch (r.tree.tag(decl)) {
                .var_decl => return r.failFmt(span, try r.notes1(try r.declaredHere(decl)), "'var {s}' cannot be referenced at module-scope", .{name}),
                .fn_decl => if (ev.position == .call) return r.fail(span, "user-declared functions cannot be called at module-scope", &.{}),
                else => {},
            }
        }
        if (!fits(r.tree, ref, ev.position)) {
            var notes: std.ArrayList(diag.Note) = .empty;
            if (ref == .decl) try notes.append(r.gpa, try r.declaredHere(ref.decl));
            if (ev.position == .value and missesParens(r.tree, ref)) {
                try notes.append(r.gpa, .{ .span = .{ .start = span.end(), .len = 0 }, .message = "are you missing '()'?" });
            }
            return r.failFmt(span, notes.items, "cannot use {s} as {s}", .{ try r.refLabel(ref), positionWord(ev.position) });
        }
        if (ref == .predeclared) {
            if (directives.gate(name)) |ext| if (!r.enabled.contains(ext)) return switch (ext) {
                .f16 => r.fail(span, "'f16' type used without 'f16' extension enabled", &.{}),
                .wgz_binding_arrays => r.fail(span, "'binding_array' type used without 'wgz_binding_arrays' extension enabled", &.{}),
                .wgz_shader_int64 => r.failFmt(span, &.{}, "'{s}' type used without 'wgz_shader_int64' extension enabled", .{name}),
                else => r.failFmt(span, &.{}, "cannot call built-in function '{s}' without extension '{t}'", .{ name, ext }),
            };
            if (!ref.predeclared.entry().supported) return r.failUnsupported(span, name);
        }
    }

    fn run(r: *Resolver) Error![]const Index {
        try r.checkAttributeNames();
        try r.declareGlobals();
        const n = r.globals.items.len;
        try r.seen.appendNTimes(r.gpa, 0, n);
        for (r.globals.items, 0..) |g, i| {
            r.current = @intCast(i);
            try r.dep_start.append(r.gpa, @intCast(r.deps.items.len));
            try r.event_start.append(r.gpa, @intCast(r.events.items.len));
            try r.walkGlobal(g);
        }
        try r.dep_start.append(r.gpa, @intCast(r.deps.items.len));
        try r.event_start.append(r.gpa, @intCast(r.events.items.len));
        var order: std.ArrayList(Index) = .empty;
        try r.sortOrFindCycle(&order);
        for (order.items) |g| {
            const i = r.global_of[g];
            for (r.events.items[r.event_start.items[i]..r.event_start.items[i + 1]]) |ev| try r.judge(ev);
        }
        return order.items;
    }
};

/// Whether a use of `ref` in `position` is valid. A function or type used as a value gets a hint about the missing call.
fn fits(tree: ast.Ast, ref: Ref, position: Position) bool {
    return switch (ref) {
        .decl => |d| switch (tree.tag(d)) {
            .struct_decl => position == .type or position == .call or position == .either,
            .fn_decl => position == .call,
            else => position == .value or position == .either, // var, const, let, parameter
        },
        .predeclared => |p| switch (p.entry().kind) {
            .type => position == .type or position == .call or position == .either,
            .function => position == .call,
            .address_space => position == .address_space,
            .access => position == .access,
            .texel_format => position == .texel_format,
        },
    };
}

fn missesParens(tree: ast.Ast, ref: Ref) bool {
    return switch (ref) {
        .decl => |d| tree.tag(d) == .fn_decl or tree.tag(d) == .struct_decl,
        .predeclared => |p| p.entry().kind == .function or p.entry().kind == .type,
    };
}

/// What the `k`-th template argument of an identifier that resolved to `ref` is.
fn templateArgPosition(ref: ?Ref, k: usize) Position {
    const p = switch (ref orelse return .either) {
        .predeclared => |p| p.entry(),
        .decl => return .either,
    };
    return switch (p.template_args) {
        .none => .either,
        .type => .type,
        .array => if (k == 0) .type else .value,
        .ptr => switch (k) {
            0 => .address_space,
            1 => .type,
            2 => .access,
            else => .value,
        },
        .storage_texture => if (k == 0) .texel_format else .access,
    };
}

/// Resolves the names of `tree`, allocating from `gpa` (an arena; nothing is freed). Stops at the first error.
pub fn resolve(gpa: Allocator, tree: ast.Ast) Allocator.Error!Resolution {
    const refs = try gpa.alloc(?Ref, tree.nodes.len);
    @memset(refs, null);
    const global_of = try gpa.alloc(u32, tree.nodes.len);
    @memset(global_of, no_global);
    // `compileThrough` reports an unknown directive name before resolving; here only the known ones count.
    const dirs = try directives.read(gpa, tree);
    var r: Resolver = .{ .gpa = gpa, .tree = tree, .refs = refs, .global_of = global_of, .enabled = dirs.enabled };
    const order = r.run() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Failed => return .{ .refs = refs, .order = &.{}, .diagnostic = r.failure },
    };
    return .{ .refs = refs, .order = order, .diagnostic = null, .enabled = dirs.enabled, .requires = dirs.requires };
}

const parser = @import("parser.zig");

fn resolveText(arena: Allocator, text: []const u8) !struct { tree: ast.Ast, res: Resolution } {
    const parsed = try parser.parse(arena, text);
    try std.testing.expect(parsed.diagnostic == null);
    return .{ .tree = parsed.ast, .res = try resolve(arena, parsed.ast) };
}

/// Expects `text` to fail with `message` at `line:col` (a byte column, as in the case headers).
fn expectError(text: []const u8, line: u32, col: u32, message: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try resolveText(arena.allocator(), text);
    const d = r.res.diagnostic orelse return error.TestExpectedError;
    const lc = source.lineCol(text, d.span.start);
    try std.testing.expectEqualStrings(message, d.message);
    try std.testing.expectEqual(line, lc.line);
    try std.testing.expectEqual(col, lc.col);
}

fn expectClean(text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try resolveText(arena.allocator(), text);
    try std.testing.expectEqual(@as(?[]const u8, null), if (r.res.diagnostic) |d| d.message else null);
}

/// What the `n`-th (0-based) `ident` node named `name` refers to; the test fails when there is no such node or it is unresolved.
fn refNamed(r: anytype, name: []const u8, n: usize) !Ref {
    var seen: usize = 0;
    var found: ?Ref = null;
    for (0..r.tree.nodes.len) |i| {
        const node: Index = @intCast(i);
        if (r.tree.tag(node) == .ident and std.mem.eql(u8, r.tree.tokenText(r.tree.mainToken(node)), name)) {
            if (seen == n) found = r.res.refs[node];
            seen += 1;
        }
    }
    return found orelse error.TestUnexpectedResult;
}

test "identifiers resolve to the declaration in scope, user names before predeclared ones" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\struct S { a: f32 }
        \\const k = 1;
        \\fn max(a: S) -> f32 { return a.a; }
        \\fn f(p: i32) -> f32 {
        \\  let q = p + k;
        \\  { let q = max(S(1.0)); let r = q; }
        \\  var v: vec3f;
        \\  return abs(1.0);
        \\}
    ;
    const r = try resolveText(arena.allocator(), text);
    try std.testing.expect(r.res.diagnostic == null);
    try std.testing.expectEqual(ast.Tag.fn_param, r.tree.tag((try refNamed(r, "p", 0)).decl));
    try std.testing.expectEqual(ast.Tag.const_decl, r.tree.tag((try refNamed(r, "k", 0)).decl));
    // `max` is the module's function, not the built-in; `S` the struct, both in a type and as a constructor.
    try std.testing.expectEqual(ast.Tag.fn_decl, r.tree.tag((try refNamed(r, "max", 0)).decl));
    try std.testing.expectEqual(ast.Tag.struct_decl, r.tree.tag((try refNamed(r, "S", 0)).decl));
    try std.testing.expectEqual(ast.Tag.struct_decl, r.tree.tag((try refNamed(r, "S", 1)).decl));
    // The inner `q` hides the outer one.
    try std.testing.expectEqual(ast.Tag.let_decl, r.tree.tag((try refNamed(r, "q", 0)).decl));
    const v3 = (try refNamed(r, "vec3f", 0)).predeclared.entry();
    try std.testing.expectEqualStrings("vec3<f32>", v3.print);
    try std.testing.expect(v3.supported);
    try std.testing.expect((try refNamed(r, "abs", 0)).predeclared.entry().kind == .function);
    try std.testing.expectEqual(@as(?Ref, null), r.res.refs[0]);
    try std.testing.expectError(error.TestUnexpectedResult, refNamed(r, "nothing", 0));
}

test "a local is visible after its declaration and not outside its block" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try resolveText(arena.allocator(), "const x = 1; fn f() { let a = x; let x = a; let b = x; { let c = x; } }");
    try std.testing.expectEqual(ast.Tag.const_decl, r.tree.tag((try refNamed(r, "x", 0)).decl));
    try std.testing.expectEqual(ast.Tag.let_decl, r.tree.tag((try refNamed(r, "x", 1)).decl));
    try std.testing.expectEqual((try refNamed(r, "x", 1)).decl, (try refNamed(r, "x", 2)).decl);
}

test "every declaration comes after the ones it depends on" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try resolveText(arena.allocator(), "fn f() { g(); } fn g() -> S { return S(k); } struct S { a: f32 } const k = 1.0; var<private> unrelated: S;");
    try std.testing.expect(r.res.diagnostic == null);
    var names: [8][]const u8 = undefined;
    for (r.res.order, 0..) |d, i| {
        const t = r.tree;
        const name_token = switch (t.tag(d)) {
            .fn_decl => t.extraData(ast.FnDecl, t.data(d).lhs).name_token,
            .var_decl => t.extraData(ast.VarDecl, t.data(d).lhs).name_token,
            .const_decl => t.extraData(ast.ValueDecl, t.data(d).lhs).name_token,
            else => t.data(d).lhs,
        };
        names[i] = t.tokenText(name_token);
    }
    try std.testing.expectEqual(@as(usize, 5), r.res.order.len);
    // Source order breaks ties; a dependency is visited (and finished) when first reached.
    const want = [_][]const u8{ "S", "k", "g", "f", "unrelated" };
    for (want, 0..) |w, i| try std.testing.expectEqualStrings(w, names[i]);
}

test "cycle notes follow the references, from the declaration that closes the cycle" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "const c = a;\nconst a = b;\nconst b = a;";
    const r = try resolveText(arena.allocator(), text);
    const d = r.res.diagnostic.?;
    try std.testing.expectEqualStrings("cyclic dependency found: 'a' -> 'b' -> 'a'", d.message);
    try std.testing.expectEqual(@as(usize, 2), d.notes.len);
    try std.testing.expectEqualStrings("const 'a' references const 'b' here", d.notes[0].message);
    try std.testing.expectEqual(@as(u32, 2), source.lineCol(text, d.notes[0].span.start).line);
    try std.testing.expectEqualStrings("const 'b' references const 'a' here", d.notes[1].message);
    try std.testing.expectEqual(@as(u32, 3), source.lineCol(text, d.notes[1].span.start).line);
}

test "cycle notes name functions and structs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try resolveText(arena.allocator(), "struct S { a: array<S, 2> }");
    try std.testing.expectEqualStrings("struct 'S' references struct 'S' here", r.res.diagnostic.?.notes[0].message);
    const f = try resolveText(arena.allocator(), "fn f() { var<private> x: i32 = 0; }\nfn g() { g(); }");
    try std.testing.expectEqualStrings("function 'g' references function 'g' here", f.res.diagnostic.?.notes[0].message);
    const v = try resolveText(arena.allocator(), "var<private> a: i32 = f(); fn f() -> i32 { return a; }");
    try std.testing.expectEqualStrings("var 'a' references function 'f' here", v.res.diagnostic.?.notes[0].message);
}

test "redeclaration notes point at the first declaration" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn f() {\n  let a = 1;\n  var b = 2;\n  var b = 3;\n}";
    const d = (try resolveText(arena.allocator(), text)).res.diagnostic.?;
    try std.testing.expectEqualStrings("redeclaration of 'b'", d.message);
    try std.testing.expectEqualStrings("'b' previously declared here", d.notes[0].message);
    try std.testing.expectEqual(@as(u32, 3), source.lineCol(text, d.notes[0].span.start).line);
    const m = (try resolveText(arena.allocator(), "const a = 1;\nconst a = 2;")).res.diagnostic.?;
    try std.testing.expectEqual(@as(u32, 1), source.lineCol("const a = 1;\nconst a = 2;", m.notes[0].span.start).line);
}

test "kind errors carry the declaration note and the missing-call hint" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn g() {}\nfn f() { let x = g; }";
    const d = (try resolveText(arena.allocator(), text)).res.diagnostic.?;
    try std.testing.expectEqualStrings("cannot use function 'g' as value", d.message);
    try std.testing.expectEqualStrings("function 'g' declared here", d.notes[0].message);
    try std.testing.expectEqualStrings("are you missing '()'?", d.notes[1].message);
    const p = (try resolveText(arena.allocator(), "fn f(p: i32) { var x: p; }")).res.diagnostic.?;
    try std.testing.expectEqualStrings("parameter 'p' declared here", p.notes[0].message);
    try std.testing.expectEqual(@as(usize, 1), p.notes.len);
    const s = (try resolveText(arena.allocator(), "struct S { a: f32 } fn f() { let x = S; }")).res.diagnostic.?;
    try std.testing.expectEqualStrings("'struct S' declared here", s.notes[0].message);
    const l = (try resolveText(arena.allocator(), "fn f() { let l = 1; var x: l; var y: l; }")).res.diagnostic.?;
    try std.testing.expectEqualStrings("'let l' declared here", l.notes[0].message);
}

test "loop, switch and while bodies are scopes; continuing sees the loop body" {
    try expectClean("fn f() { loop { let a = 1; continuing { let b = a; break if b > 1; } } }");
    try expectError("fn f() { loop { continuing { let b = 1; } } let c = b; }", 1, 53, "unresolved value 'b'");
}

test "scopes of the statements" {
    try expectClean("fn f() { switch 1 { case 1: { let a = 1; } default: { let a = 2; } } while (true) { let a = 1; } }");
    try expectError("fn f() { switch 1 { case 1, default: { let a = 1; } } let b = a; }", 1, 63, "unresolved value 'a'");
    try expectError("fn f() { while (true) { let a = 1; } let b = a; }", 1, 46, "unresolved value 'a'");
    try expectError("fn f() { switch s { default: {} } }", 1, 17, "unresolved value 's'");
    try expectError("fn f() { switch 1 { case c: {} default: {} } }", 1, 26, "unresolved value 'c'");
    try expectError("fn f() { while (w) {} }", 1, 17, "unresolved value 'w'");
    try expectError("fn f() { loop { continuing { break if bi; } } }", 1, 39, "unresolved value 'bi'");
}

test "Tint's order of errors" {
    // A cycle comes before an unresolved name in an earlier function, a local redeclaration before a cycle.
    try expectError("fn f() { let a = nope; }\nconst y = z; const z = y;", 2, 1, "cyclic dependency found: 'y' -> 'z' -> 'y'");
    try expectError("fn f() { let a = 1; let a = 2; }\nconst y = z; const z = y;", 1, 25, "redeclaration of 'a'");
    // A redeclaration at module scope comes before anything else, an attribute name before that.
    try expectError("const a = nope;\nconst b = 1; const b = 2;", 2, 14, "redeclaration of 'b'");
    try expectError("alias A = f32;\n@fragment fn f(@builtin(foo) p: vec4f) {}", 2, 25, "expected builtin value name");
    // Within one function the errors come in source order, whatever their kind.
    try expectError("fn f() { let a = f32; let b = nope; }", 1, 18, "cannot use type 'f32' as value");
    try expectError("fn f() { let b = nope; let a = f32; }", 1, 18, "unresolved value 'nope'");
    // A declaration is judged after the declarations it depends on.
    try expectError("fn f() { let a = k; let b = nope1; }\nconst k = nope2;", 2, 11, "unresolved value 'nope2'");
    try expectError("fn g() { let b = nope2; f(); }\nfn f() { let a = nope1; }", 2, 18, "unresolved value 'nope1'");
    try expectError("fn f() { let a = k; let b = nope1; }\nconst k = 1;\nconst z = nope3;", 1, 29, "unresolved value 'nope1'");
}

test "module-scope contexts" {
    try expectError("var<private> a: i32;\nconst b = a;", 2, 11, "'var a' cannot be referenced at module-scope");
    try expectError("fn f() -> i32 { return 1; }\nconst b = f();", 2, 11, "user-declared functions cannot be called at module-scope");
    // Inside a function body the same names are fine.
    try expectClean("var<private> a: i32;\nfn f() -> i32 { return a + g(); }\nfn g() -> i32 { return 1; }");
}

test "unsupported constructs are named where they are used" {
    try expectError("fn f() {}\nalias A = f32;", 2, 1, "'alias' is not supported by the wgz WGSL front end");
    try expectError("fn f() {}\n@id(1) override o: f32;", 2, 8, "'override' is not supported by the wgz WGSL front end");
    try expectError("fn f() { const_assert true; }", 1, 10, "'const_assert' is not supported by the wgz WGSL front end");
    try expectError("fn f() { { const_assert true; } }", 1, 12, "'const_assert' is not supported by the wgz WGSL front end");
    try expectError("fn f() -> f32 { return atan(1.0); }", 1, 24, "'atan' is not supported by the wgz WGSL front end");

    // Only a use is refused; a user declaration with the name of an unsupported predeclared one is fine.
    try expectClean("fn atan(x: f32) -> f32 { return x; }\nfn f() -> f32 { let f16 = 1.0; return atan(f16); }");
    // A wrong position is reported before the construct is.
    try expectError("fn f() { let x = atan; }", 1, 18, "cannot use builtin function 'atan' as value");
}

test "a gated predeclared name needs its extension, before it is judged supported" {
    try expectError("var<private> v: vec2h;", 1, 17, "'f16' type used without 'f16' extension enabled");
    try expectError("fn f() { let x: f16 = 1.0; }", 1, 17, "'f16' type used without 'f16' extension enabled");
    try expectError("fn f() { let x = mat2x3h(); }", 1, 18, "'f16' type used without 'f16' extension enabled");
    // With the extension, the f16 types are supported.
    try expectClean("enable f16;\nvar<private> v: vec2h; var<private> w: mat3x3h; var<private> x: f16; var<private> y: vec4<f16>;");
    try expectError("@compute @workgroup_size(1) fn f() { let x = subgroupMax(1u); }", 1, 46, "cannot call built-in function 'subgroupMax' without extension 'subgroups'");
    try expectClean("enable subgroups;\n@compute @workgroup_size(1) fn f() { let x = subgroupMax(1u); }");
    // A user declaration of a gated name is not gated.
    try expectClean("fn subgroupMax(x: u32) -> u32 { return x; }\nfn f() -> u32 { return subgroupMax(1u); }");
}

test "the resolution carries the extensions and the device features the directives need" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try resolveText(arena.allocator(), "enable f16, wgz_binding_arrays;\nrequires immediate_address_space;\nfn f() {}");
    try std.testing.expect(r.res.diagnostic == null);
    try std.testing.expect(r.res.enabled.contains(.f16) and r.res.enabled.contains(.wgz_binding_arrays));
    try std.testing.expectEqual(@as(usize, 3), r.res.requires.count());
    try std.testing.expect(r.res.requires.contains(.shader_f16) and r.res.requires.contains(.binding_arrays) and r.res.requires.contains(.immediates));
}

test "template arguments are read in the position the template gives them" {
    try expectClean("@group(0) @binding(0) var t: texture_storage_2d<r32float, write>;\nvar<private> a: array<vec3<f32>, 4>;\nconst n = 2;\nvar<private> b: array<f32, n>;");
    try expectClean("fn f() { var m: mat2x3<f32>; var t: vec4<u32>; var a = array<i32, 3>(1, 2, 3); let k = 1; var<function> z: array<f32, 4>; }");
    try expectError("var<private> a: array<f32, 4, 5>;\nvar<private> b: nope;", 2, 17, "unresolved type 'nope'");
    try expectError("var<private> a: vec4<read>;", 1, 22, "cannot use access enumerant 'read' as type");
    // A template on something that takes none is left to the type checker; its arguments are still resolved.
    try expectError("struct S { a: f32 }\nvar<private> a: S<nope>;", 2, 19, "unresolved value 'nope'");
    try expectError("fn f() { let x = unknownfn<i32>(1); }", 1, 18, "unresolved call target 'unknownfn'");
}

test "attribute names are literal and checked first" {
    try expectClean("const flat = 1; @fragment fn f(@location(0) @interpolate(flat, first) a: u32, @builtin(front_facing) b: bool) {}");
    try expectError("@fragment fn f(@location(0) @interpolate(perspective, nope) a: f32) {}", 1, 55, "expected interpolation sampling name");
}

test "very long chains do not exhaust the stack" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // An expression of 200000 terms, and 100000 functions each calling the next.
    var sum: std.Io.Writer.Allocating = .init(arena.allocator());
    try sum.writer.writeAll("const a = 1");
    for (0..200_000) |_| try sum.writer.writeAll(" + 1");
    try sum.writer.writeAll(";");
    try std.testing.expect((try resolveText(arena.allocator(), sum.written())).res.diagnostic == null);
    var calls: std.Io.Writer.Allocating = .init(arena.allocator());
    for (0..100_000) |i| try calls.writer.print("fn f{d}() {{ f{d}(); }}\n", .{ i, i + 1 });
    try calls.writer.writeAll("fn f100000() {}\n");
    const r = try resolveText(arena.allocator(), calls.written());
    try std.testing.expect(r.res.diagnostic == null);
    try std.testing.expectEqual(@as(usize, 100_001), r.res.order.len);
    try std.testing.expectEqualStrings("f100000", r.tree.tokenText(r.tree.extraData(ast.FnDecl, r.tree.data(r.res.order[0]).lhs).name_token));
    // And the same chain closed into a cycle reports it.
    var cyc: std.Io.Writer.Allocating = .init(arena.allocator());
    for (0..50_000) |i| try cyc.writer.print("fn f{d}() {{ f{d}(); }}\n", .{ i, (i + 1) % 50_000 });
    const c = (try resolveText(arena.allocator(), cyc.written())).res.diagnostic.?;
    try std.testing.expect(std.mem.startsWith(u8, c.message, "cyclic dependency found: 'f0' -> 'f1' -> "));
    try std.testing.expectEqual(@as(usize, 50_000), c.notes.len);
}

test "the table has no duplicate names and Tint's spellings" {
    try std.testing.expect(predeclared("sin") != null);
    try std.testing.expect(predeclared("Sin") == null);
    try std.testing.expectEqualStrings("mat4x4<f32>", predeclared("mat4x4f").?.entry().print);
    try std.testing.expectEqualStrings("vec2<f16>", predeclared("vec2h").?.entry().print);
    try std.testing.expect(predeclared("vec2h").?.entry().supported and !predeclared("atan").?.entry().supported);
    try std.testing.expect(predeclared("read_write").?.entry().kind == .access);
    try std.testing.expect(predeclared("rgba8unorm").?.entry().kind == .texel_format);
    try std.testing.expect(predeclared("handle") == null);
    try std.testing.expect(predeclared("uniform").?.entry().supported);
    try std.testing.expect(predeclared("workgroup").?.entry().supported);
    for (supported_builtin_functions) |name| try std.testing.expect(predeclared(name).?.entry().supported);
    for (unsupported_builtin_functions) |name| try std.testing.expect(!predeclared(name).?.entry().supported);
}

test "resolve frees what it allocated when an allocation fails" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try parser.parse(arena.allocator(), "struct S { a: f32 } const k = 1; fn f(p: S) -> f32 { let x = p.a + k; return x; }\nfn g() { g(); }");
    var fail_at: usize = 0;
    while (true) : (fail_at += 1) {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_at });
        var inner: std.heap.ArenaAllocator = .init(failing.allocator());
        defer inner.deinit();
        _ = resolve(inner.allocator(), parsed.ast) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            continue;
        };
        break;
    }
    try std.testing.expect(fail_at > 0);
}
