//! The module interface: what a shader exposes to the pipeline. Address space rules for module-scope variables, memory
//! layout of structs (`@align`, `@size`) with the uniform constraints, attribute validity and duplicates, entry points
//! (stage, `@workgroup_size`, IO types, builtins, locations, interpolation, struct IO flattening) and resource bindings.
//!
//! The checks are hooks that `check.zig` calls as it reaches each module-scope declaration, so errors come in Tint's order:
//! a struct (its layout) and a variable are judged when typed, a function after its body, and what spans several functions
//! (resource bindings per entry point, storage access in the vertex stage) after the last one.
//!
//! Tint's messages and positions are used wherever Tint rejects. Where only naga rejects the message is ours, in Tint's
//! style: array strides and struct members in `uniform` (naga is stricter than the spec's relaxed layout Tint ships),
//! workgroup sizes above 16384, `@builtin` depth modes, `workgroup_index`, and the 16-bit norm texel formats without `requires
//! texture_formats_tier1` (in the style of Tint's language-feature messages). Where only Tint
//! rejects (integral IO without `flat`, `read_write` storage in the vertex stage, `@location` in compute) its message is used.
//!
//! The result is `Interface`: every module-scope `var` with its address space, access, type and binding, and every entry point
//! with its flattened inputs and outputs and the resources it statically uses. Lowering and the port runtime's reflection read it.
const std = @import("std");
const ast = @import("ast.zig");
const check = @import("check.zig");
const diag = @import("diag.zig");
const directives = @import("directives.zig");
const source = @import("source.zig");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Checker = check.Checker;
const Error = check.Error;
const Index = ast.Index;
const TypeId = types.TypeId;

/// A pipeline stage, as an entry point attribute names it.
pub const Stage = enum { vertex, fragment, compute };

/// The biggest size in bytes of an array or a struct that Tint accepts.
pub const max_size: u64 = 0xffffffff;

/// The biggest size in bytes of an array or a struct that naga accepts (the stricter verdict wins).
pub const max_naga_size: u64 = 0x40000000;

/// The size in bytes of the `immediate` address space: WebGPU's default `maxImmediateSize`, which wgz fixes
/// (docs/design/native-features.md, "Query and degrade"). Tint leaves the limit to the API; the front end holds a type to it.
pub const max_immediate_size: u64 = 64;

/// The biggest `@workgroup_size` component naga accepts (Tint has no such limit; the stricter verdict wins).
pub const max_workgroup_size: u64 = 16384;

/// The built-in values the front end supports as entry point IO (`@builtin(name)`).
pub const Builtin = enum {
    vertex_index,
    instance_index,
    position,
    front_facing,
    frag_depth,
    sample_index,
    sample_mask,
    local_invocation_id,
    local_invocation_index,
    global_invocation_id,
    workgroup_id,
    num_workgroups,
    /// A vertex output of type `array<f32, N>`, 1 <= N <= 8 (`enable clip_distances;`).
    clip_distances,
    /// A compute or fragment input `u32` (`enable subgroups;`): the invocation's lane in its subgroup.
    subgroup_invocation_id,
    /// A compute or fragment input `u32` (`enable subgroups;`): the subgroup's size.
    subgroup_size,
};

/// The most clip distances a vertex shader may write: WebGPU's `maxClipDistances`, which wgz takes as fixed.
pub const max_clip_distances = 8;

/// The interpolation type of a user-defined IO location.
pub const InterpolationType = enum { perspective, linear, flat };

/// The interpolation sampling of a user-defined IO location.
pub const Sampling = enum { center, centroid, sample, first, either };

/// How a location is interpolated: what `@interpolate` says, else the default (`perspective, center` for floating-point
/// types, `flat, first` for integers). It only matters for vertex outputs and fragment inputs.
pub const Interpolation = struct { type: InterpolationType, sampling: Sampling };

/// What an entry point input or output is bound to. `blend_src` is the `@blend_src` of a fragment output (`enable
/// dual_source_blending;`), which then is at location 0.
pub const IoKind = union(enum) {
    builtin: Builtin,
    location: struct { n: u32, interpolation: Interpolation, blend_src: ?u1 = null },
};

/// One entry point input (a parameter, or a member of a struct parameter) or output (the result, or a member of a struct
/// result). `param` is the index of the parameter, null for the result; `member` is the member index when the parameter or
/// result is a struct.
pub const Io = struct {
    param: ?u32,
    member: ?u32,
    type: TypeId,
    kind: IoKind,
    invariant: bool,
};

/// A resource binding.
pub const Binding = struct { group: u32, binding: u32 };

/// A module-scope `var`. `type` is the store type; `binding` is set exactly for resources (uniform, storage, handle).
pub const Global = struct {
    node: Index,
    space: types.AddressSpace,
    access: types.Access,
    type: TypeId,
    binding: ?Binding,
};

/// An entry point. `function` is the `fn_decl` node. `workgroup_size` is set for compute. `inputs` and `outputs` are in
/// parameter order, struct members in member order. `used` holds the `var_decl` nodes of every module-scope variable the
/// function or the functions it calls refer to, in declaration order; `resources` is the subset that has a binding.
pub const EntryPoint = struct {
    function: Index,
    stage: Stage,
    workgroup_size: ?[3]u32,
    inputs: []const Io,
    outputs: []const Io,
    used: []const Index,
    resources: []const Index,
    /// The `var_decl` of the `immediate` variable it uses, if any (at most one).
    immediate: ?Index = null,
};

/// The interface of a module that checked clean. Both lists are in source order.
pub const Interface = struct {
    globals: []const Global,
    entry_points: []const EntryPoint,
};

/// A use, in a function body, of a module-scope variable or of another function.
pub const FnRef = struct {
    /// The function whose body it is in.
    function: Index,
    /// The `var_decl` or the `fn_decl`.
    target: Index,
    /// The identifier (for a variable) or the call (for a function).
    node: Index,
    kind: enum { global, call },
};

/// What the hooks collect while the checker runs.
pub const State = struct {
    refs: std.ArrayList(FnRef) = .empty,
    globals: std.ArrayList(Global) = .empty,
    entries: std.ArrayList(EntryPoint) = .empty,

    /// The collected interface.
    pub fn result(s: State) Interface {
        return .{ .globals = s.globals.items, .entry_points = s.entries.items };
    }
};

// ---- texel formats ----

/// Whether storage texture format `name` needs the `texture_formats_tier1` feature (naga: `STORAGE_TEXTURE_16BIT_NORM_FORMATS`).
pub fn needsTier1(name: []const u8) bool {
    const formats = [_][]const u8{ "r16unorm", "r16snorm", "rg16unorm", "rg16snorm", "rgba16unorm", "rgba16snorm" };
    for (formats) |f| if (std.mem.eql(u8, f, name)) return true;
    return false;
}

// ---- attributes ----

const AttrKind = enum {
    vertex,
    fragment,
    compute,
    workgroup_size,
    must_use,
    subgroup_size,
    location,
    builtin,
    interpolate,
    invariant,
    blend_src,
    @"align",
    size,
    group,
    binding,
    id,
    input_attachment_index,
};

/// Where an attribute list sits.
const Context = enum { function, param, ret, member, global_var };

fn isIo(kind: AttrKind) bool {
    return switch (kind) {
        .location, .builtin, .interpolate, .invariant => true,
        else => false,
    };
}

fn validIn(ctx: Context, kind: AttrKind, entry: bool) bool {
    return switch (ctx) {
        .function => switch (kind) {
            .vertex, .fragment, .compute, .workgroup_size, .must_use, .subgroup_size => true,
            else => false,
        },
        .param, .ret => entry and isIo(kind),
        .member => isIo(kind) or kind == .@"align" or kind == .size or kind == .blend_src,
        .global_var => kind == .group or kind == .binding,
    };
}

fn kindOf(c: *const Checker, attr: Index) AttrKind {
    // The parser builds attribute nodes only for names it knows.
    return std.meta.stringToEnum(AttrKind, c.tree.tokenText(c.tree.mainToken(attr))).?;
}

fn attrName(c: *const Checker, attr: Index) []const u8 {
    return c.tree.tokenText(c.tree.mainToken(attr));
}

fn attrArgs(c: *const Checker, attr: Index) []const u32 {
    const d = c.tree.data(attr);
    return c.tree.list(d.lhs, d.rhs);
}

/// Validity and duplicates of one attribute list: each attribute must be one the position allows (`entry` says whether the
/// function the parameter or result belongs to is an entry point), may appear once, and a stage attribute counts against
/// the other stage attributes.
fn attrs(c: *Checker, list: []const u32, ctx: Context, entry: bool) Error!void {
    var seen: u32 = 0;
    for (list) |a| {
        const kind = kindOf(c, a);
        const name = attrName(c, a);
        if (!validIn(ctx, kind, entry)) {
            const where: []const u8 = switch (ctx) {
                .function => "functions",
                .param => if (isIo(kind)) "non-entry point function parameters" else "function parameters",
                .ret => if (entry) "entry point return types" else "non-entry point function return types",
                .member => "'struct' members",
                .global_var => "module-scope 'var'",
            };
            return c.failToken(c.tree.mainToken(a), "'@{s}' is not valid for {s}", .{ name, where });
        }
        if (kind == .blend_src and !c.res.enabled.contains(.dual_source_blending)) {
            return c.failToken(c.tree.mainToken(a), "use of '@blend_src' requires enabling extension 'dual_source_blending'", .{});
        }
        if (kind == .must_use or kind == .subgroup_size) {
            const construct = try std.fmt.allocPrint(c.gpa, "@{s}", .{name});
            return c.failToken(c.tree.mainToken(a), "{s}", .{try diag.unsupportedMessage(c.gpa, construct)});
        }
        const slot: u5 = switch (kind) {
            .vertex, .fragment, .compute => @backingInt(AttrKind.vertex),
            else => @backingInt(kind),
        };
        const bit = @as(u32, 1) << slot;
        if (seen & bit != 0) return c.failToken(c.tree.mainToken(a), "duplicate {s} attribute", .{name});
        seen |= bit;
    }
}

/// The value of the integer constant `arg` as `@group`, `@location` and the like take it: `i32` or `u32`, an abstract integer
/// being converted to `i32`. Null for any other type.
fn intValue(c: *Checker, arg: Index) Error!?i64 {
    const ty = c.node_types[arg];
    const v = c.values.get(arg).?; // attribute arguments are constant expressions, which name resolution has vetted
    return switch (ty) {
        .abstract_int => (try c.convertTo(arg, .{ .ty = ty, .value = v }, .i32)).value.?.i32,
        .i32 => v.i32,
        .u32 => v.u32,
        else => null,
    };
}

/// The value of `@blend_src` attribute `attr` of a member with attributes `list`: 0 or 1, on a member at `@location(0)`.
fn blendSrcArg(c: *Checker, attr: Index, list: []const u32) Error!u1 {
    const at = c.tree.mainToken(attr);
    const v = (try intValue(c, attrArgs(c, attr)[0])) orelse return c.failToken(at, "'@blend_src' must be an 'i32' or 'u32' value", .{});
    if (v != 0 and v != 1) return c.failToken(at, "'@blend_src' value must be zero or one", .{});
    for (list) |l| {
        if (kindOf(c, l) == .location and try indexArg(c, l) == 0) return @intCast(v);
    }
    return c.failToken(at, "'@blend_src' can only be used with '@location(0)'", .{});
}

/// `@group`, `@binding` and `@location`: a non-negative `i32` or `u32` constant.
fn indexArg(c: *Checker, attr: Index) Error!u32 {
    const name = attrName(c, attr);
    const v = (try intValue(c, attrArgs(c, attr)[0])) orelse
        return c.failToken(c.tree.mainToken(attr), "'@{s}' must be an 'i32' or 'u32' value", .{name});
    if (v < 0) return c.failToken(c.tree.mainToken(attr), "'@{s}' value must be non-negative", .{name});
    return @intCast(v);
}

// ---- structs ----

/// Judges the struct `node` (just typed): the member attributes, and the layout, which is recorded in the type pool:
/// member offsets, alignments and sizes, and the struct's. Errors are Tint's.
pub fn structDecl(c: *Checker, node: Index) Error!void {
    const ty = c.node_types[node];
    const info = c.pool.structInfo(ty);
    const nodes = c.tree.rangeAt(c.tree.data(node).rhs);
    const layout = try c.gpa.alloc(types.Member, nodes.len);
    var offset: u64 = 0;
    var struct_align: u32 = 1;
    for (nodes, info.members, layout) |m, member, *out| {
        const range = c.tree.extraData(ast.Range, c.tree.data(m).rhs);
        const list = c.tree.list(range.start, range.end);
        try attrs(c, list, .member, false);
        var align_ = c.pool.alignOf(member.type);
        var size = c.pool.sizeOf(member.type);
        for (list) |a| switch (kindOf(c, a)) {
            .@"align" => {
                const arg = attrArgs(c, a)[0];
                const v = (try intValue(c, arg)) orelse return c.failToken(c.tree.mainToken(a), "'@align' value must be an 'i32' or 'u32'", .{});
                if (v < 1 or v & (v - 1) != 0) return c.failToken(c.tree.mainToken(a), "'@align' value must be a positive, power-of-two integer", .{});
                if (@as(u64, @intCast(v)) % align_ != 0) return c.failAt(arg, "alignment must be a multiple of '{d}' bytes", .{align_});
                align_ = @intCast(v);
            },
            .size => {
                const arg = attrArgs(c, a)[0];
                const v = (try intValue(c, arg)) orelse return c.failToken(c.tree.mainToken(a), "'@size' value must be an 'i32' or 'u32'", .{});
                if (c.runtimeSized(member.type)) {
                    return c.failToken(c.tree.mainToken(a), "'@size' can only be applied to members where the member's type size can be fully determined at shader creation time", .{});
                }
                if (v < 1) return c.failToken(c.tree.mainToken(a), "'@size' value must be a positive integer", .{});
                if (@as(u64, @intCast(v)) < size) return c.failToken(c.tree.mainToken(a), "'@size' must be at least as big as the type's size ({d})", .{size});
                size = @intCast(v);
            },
            .blend_src => _ = try blendSrcArg(c, a, list),
            else => {},
        };
        offset = types.roundUp(align_, offset);
        out.* = .{ .name = member.name, .type = member.type, .offset = @truncate(offset), .align_ = align_, .size = @truncate(size) };
        offset +|= size;
        struct_align = @max(struct_align, align_);
    }
    const total = types.roundUp(struct_align, offset);
    if (total > max_size) return c.failToken(c.tree.mainToken(node), "struct size (0x{x}) must not exceed 0xffffffff bytes", .{total});
    if (total > max_naga_size) return c.failToken(c.tree.mainToken(node), "struct size (0x{x}) must not exceed 0x40000000 bytes", .{total});
    c.pool.setStructLayout(ty, layout, struct_align, total);
}

// ---- module-scope variables ----

fn varSpan(c: *const Checker, node: Index) source.Span {
    return c.tree.tokens[c.tree.mainToken(node)].span();
}

/// The declaration from `var` to the end of its type (or name), which is what Tint's binding notes underline.
fn varDeclSpan(c: *const Checker, node: Index) source.Span {
    return c.varDeclSpan(node);
}

/// Where Tint blames the first array in `ty`, a variable's type in the `immediate` address space: the type as written for an
/// array, the member's type for a member of a struct.
fn immediateArray(c: *const Checker, ty: TypeId, at: source.Span) ?source.Span {
    switch (c.pool.get(ty)) {
        .array => return at,
        .@"struct" => {
            const info = c.pool.structInfo(ty);
            const nodes = c.tree.rangeAt(c.tree.data(info.node).rhs);
            for (nodes, info.members) |m, member| {
                if (immediateArray(c, member.type, c.nodeSpan(c.tree.data(m).lhs))) |found| return found;
            }
            return null;
        },
        else => return null,
    }
}

/// The first part of `ty` that cannot be in a buffer, and where Tint blames it: the type as written for a plain or array type,
/// the member's type for a member of a struct.
fn nonShareable(c: *const Checker, ty: TypeId, at: source.Span) ?struct { type: TypeId, span: source.Span } {
    switch (c.pool.get(ty)) {
        .array => |a| return nonShareable(c, a.elem, at),
        .@"struct" => {
            const info = c.pool.structInfo(ty);
            const nodes = c.tree.rangeAt(c.tree.data(info.node).rhs);
            for (nodes, info.members) |m, member| {
                if (nonShareable(c, member.type, c.nodeSpan(c.tree.data(m).lhs))) |bad| return bad;
            }
            return null;
        },
        else => return if (c.pool.hostShareable(ty)) null else .{ .type = ty, .span = at },
    }
}

/// Judges the module-scope `var` `node` (just typed): the address space and access mode as written, what its type may be in
/// that space, the initializer, `@group` and `@binding`, and the uniform layout constraints. Errors are Tint's, except the
/// uniform layout ones (naga's).
pub fn globalVar(c: *Checker, node: Index) Error!void {
    const v = c.tree.extraData(ast.VarDecl, c.tree.data(node).lhs);
    const list = c.tree.list(v.attrs_start, v.attrs_end);
    try attrs(c, list, .global_var, false);
    const var_span = varSpan(c, node);
    const tmpl = c.tree.list(v.tmpl_start, v.tmpl_end);
    const ref = c.pool.get(c.node_types[node]).ref;
    const store = ref.store;
    const type_span = if (v.type != ast.none) c.nodeSpan(v.type) else var_span;
    const handle_type = switch (c.pool.get(store)) {
        .sampler, .texture_sampled, .texture_storage, .binding_array => true,
        else => false,
    };
    const written: ?types.AddressSpace = if (tmpl.len > 0) check.spaceOf(c.res.refs[tmpl[0]].?.predeclared.entry().name) else null;
    if (written == .function) return c.failSpan(var_span, "module-scope 'var' must not use address space 'function'");
    if (handle_type) {
        if (written) |w| {
            if (w == .uniform or w == .storage) {
                return c.failSpan(type_span, try std.fmt.allocPrint(c.gpa, "type '{s}' cannot be used in address space '{s}' as it is non-host-shareable", .{ try c.typeName(store), @tagName(w) }));
            }
            return c.failSpan(var_span, try std.fmt.allocPrint(c.gpa, "variables of type '{s}' must not specify an address space", .{try c.typeName(store)}));
        }
    } else {
        if (written == null) return c.failSpan(var_span, "module-scope 'var' declarations that are not of texture or sampler types must provide an address space");
        if (tmpl.len > 1) {
            if (written.? != .storage) return c.failSpan(var_span, "only variables in <storage> address space may specify an access mode");
            if (ref.access == .write) return c.failSpan(var_span, "access mode 'write' is not valid for the 'storage' address space");
        }
    }
    const space = ref.space;
    if (c.pool.holdsAtomic(store)) {
        if (space != .storage and space != .workgroup) return c.failSpan(var_span, "'atomic' variables must have 'storage' or 'workgroup' address space");
        if (space == .storage and ref.access != .read_write) return c.failSpan(var_span, "atomic variables in 'storage' address space must have 'read_write' access mode");
    }
    switch (space) {
        .private => if (c.runtimeSized(store)) {
            const note: diag.Note = .{ .span = var_span, .message = try std.fmt.allocPrint(c.gpa, "while instantiating 'var' {s}", .{c.tree.tokenText(v.name_token)}) };
            return c.badInstantiation(store, .private_var, type_span, note);
        },
        .uniform, .storage => {
            if (nonShareable(c, store, type_span)) |bad| {
                return c.failSpan(bad.span, try std.fmt.allocPrint(c.gpa, "type '{s}' cannot be used in address space '{s}' as it is non-host-shareable", .{ try c.typeName(bad.type), @tagName(space) }));
            }
            if (space == .uniform and c.runtimeSized(store)) return c.failSpan(var_span, "variables in 'uniform' address space must have a fixed footprint");
        },
        .workgroup => if (c.runtimeSized(store)) return c.failSpan(var_span, "variables in 'workgroup' address space must have a fixed footprint"),
        .immediate => {
            if (immediateArray(c, store, type_span)) |at| return c.failSpan(at, "arrays cannot be used in the <immediate> address space");
            if (nonShareable(c, store, type_span)) |bad| {
                return c.failSpan(bad.span, try std.fmt.allocPrint(c.gpa, "type '{s}' cannot be used in address space 'immediate' as it is non-host-shareable", .{try c.typeName(bad.type)}));
            }
        },
        else => {},
    }
    if (space != .storage and space != .handle) try c.varArrayCount(node, store);
    if (v.init != ast.none and space != .private) {
        return c.failSpan(var_span, try std.fmt.allocPrint(c.gpa, "var of address space '{s}' cannot have an initializer. var initializers are only supported for the address spaces 'private' and 'function'", .{@tagName(space)}));
    }
    if (space == .immediate) {
        if (!c.res.requires.contains(.immediates)) {
            return c.failSpan(var_span, "use of variable address space 'immediate' requires the immediate_address_space language feature, which is not allowed in the current environment");
        }
        const size = c.pool.sizeOf(store);
        if (size > max_immediate_size) {
            return c.failSpan(var_span, try std.fmt.allocPrint(c.gpa, "the 'immediate' address space holds at most {d} bytes, but type '{s}' is {d} bytes", .{ max_immediate_size, try c.typeName(store), size }));
        }
        // 16-bit push constants need Vulkan's storagePushConstant16, which `shader_f16` does not ask for.
        if (c.pool.holdsF16(store)) return c.failSpan(type_span, try diag.unsupportedMessage(c.gpa, "f16 in the immediate address space"));
        // The immediate address space is 32-bit words on D3D12 (root constants).
        if (c.pool.holdsInt64(store)) return c.failSpan(type_span, try diag.unsupportedMessage(c.gpa, "64-bit integer in the immediate address space"));
    }
    var group: ?u32 = null;
    var binding: ?u32 = null;
    for (list) |a| switch (kindOf(c, a)) {
        .group => group = try indexArg(c, a),
        .binding => binding = try indexArg(c, a),
        else => {},
    };
    const resource = space == .uniform or space == .storage or space == .handle;
    if (resource) {
        if (group == null or binding == null) return c.failSpan(var_span, "resource variables require '@group' and '@binding' attributes");
    } else if (group != null or binding != null) {
        return c.failSpan(var_span, "non-resource variables must not have '@group' or '@binding' attributes");
    }
    if (space == .uniform) {
        var visited: std.AutoHashMapUnmanaged(TypeId, void) = .empty;
        try uniformLayout(c, store, var_span, &visited);
    }
    try c.iface.globals.append(c.gpa, .{
        .node = node,
        .space = space,
        .access = ref.access,
        .type = store,
        .binding = if (resource) .{ .group = group.?, .binding = binding.? } else null,
    });
}

/// The layout constraints of `uniform` as naga holds them (the spec's address space layout constraints, without the relaxation
/// Tint ships): the stride of an array is a multiple of 16, a member that is a struct or an array starts at a multiple of 16,
/// and the member after a struct member starts at least SizeOf(struct) rounded up to 16 later. Reported at the variable.
fn uniformLayout(c: *Checker, ty: TypeId, at: source.Span, visited: *std.AutoHashMapUnmanaged(TypeId, void)) Error!void {
    switch (c.pool.get(ty)) {
        .array => |a| {
            const stride = c.pool.stride(a.elem);
            if (stride % 16 != 0) {
                const message = try std.fmt.allocPrint(c.gpa, "uniform storage requires that array elements are aligned to 16 bytes, but array element of type '{s}' has a stride of {d} bytes", .{ try c.typeName(a.elem), stride });
                return c.failSpan(at, message);
            }
            try uniformLayout(c, a.elem, at, visited);
        },
        .@"struct" => {
            if ((try visited.getOrPut(c.gpa, ty)).found_existing) return;
            const info = c.pool.structInfo(ty);
            for (info.members, 0..) |m, i| {
                const kind = c.pool.get(m.type);
                const aggregate = kind == .@"struct" or kind == .array;
                if (aggregate and m.offset % 16 != 0) {
                    const message = try std.fmt.allocPrint(c.gpa, "uniform storage requires that the offset of struct member '{s}' of type '{s}' is a multiple of 16 bytes, but '{s}' of '{s}' is currently at offset {d}. Consider setting @align(16) on this member", .{ m.name, try c.typeName(m.type), m.name, info.name, m.offset });
                    return c.failSpan(at, message);
                }
                if (kind == .@"struct" and i + 1 < info.members.len) {
                    const gap = info.members[i + 1].offset - m.offset;
                    const need = types.roundUp(16, c.pool.sizeOf(m.type));
                    if (gap < need) {
                        const message = try std.fmt.allocPrint(c.gpa, "uniform storage requires that struct member '{s}' of type '{s}' is followed by at least {d} bytes, but '{s}' of '{s}' is {d} bytes after it. Consider setting @align(16) on the next member", .{ m.name, try c.typeName(m.type), need, info.members[i + 1].name, info.name, gap });
                        return c.failSpan(at, message);
                    }
                }
                try uniformLayout(c, m.type, at, visited);
            }
        },
        else => {},
    }
}

// ---- functions and entry points ----

const Dir = enum { input, output };

const IoCtx = struct {
    stage: Stage,
    /// The `fn` keyword: where Tint reports what is wrong with the function as a whole.
    fn_span: source.Span,
    in: std.ArrayList(Io) = .empty,
    out: std.ArrayList(Io) = .empty,
    in_builtins: u32 = 0,
    out_builtins: u32 = 0,

    fn list(ctx: *IoCtx, dir: Dir) *std.ArrayList(Io) {
        return if (dir == .input) &ctx.in else &ctx.out;
    }
};

/// Where an IO item is written, which words the missing-attribute error.
const Where = enum { param, member, ret };

/// Judges the function `node` (just checked, body included): attribute validity everywhere, and for an entry point its
/// stage, `@workgroup_size`, parameters and result; records it in the interface.
pub fn function(c: *Checker, node: Index) Error!void {
    const f = c.tree.extraData(ast.FnDecl, c.tree.data(node).lhs);
    const stage = c.stageOf(f);
    const entry = stage != null;
    const fn_attrs = c.tree.list(f.attrs_start, f.attrs_end);
    try attrs(c, fn_attrs, .function, entry);
    const params = c.tree.list(f.params_start, f.params_end);
    for (params) |p| {
        const range = c.tree.extraData(ast.Range, c.tree.data(p).rhs);
        try attrs(c, c.tree.list(range.start, range.end), .param, entry);
    }
    try attrs(c, c.tree.list(f.ret_attrs_start, f.ret_attrs_end), .ret, entry);
    var workgroup: ?Index = null;
    for (fn_attrs) |a| {
        if (kindOf(c, a) == .workgroup_size) workgroup = a;
    }
    if (workgroup) |w| {
        if (stage != .compute) return c.failToken(c.tree.mainToken(w), "'@workgroup_size' is only valid for compute stages", .{});
    }
    const st = stage orelse return;
    const fn_span = c.tree.tokens[c.tree.mainToken(node)].span();
    var size: ?[3]u32 = null;
    if (st == .compute) {
        const w = workgroup orelse return c.failSpan(fn_span, "a compute shader must include '@workgroup_size' in its attributes");
        size = try workgroupSize(c, w);
    }
    var ctx: IoCtx = .{ .stage = st, .fn_span = fn_span };
    for (params, 0..) |p, i| {
        const range = c.tree.extraData(ast.Range, c.tree.data(p).rhs);
        const name_span = c.tree.tokens[c.tree.mainToken(p)].span();
        const index: u32 = @intCast(i);
        try ioItem(c, &ctx, .input, c.tree.list(range.start, range.end), c.node_types[p], name_span, .param, index);
    }
    if (f.ret_type != ast.none) {
        try ioItem(c, &ctx, .output, c.tree.list(f.ret_attrs_start, f.ret_attrs_end), c.node_types[node], fn_span, .ret, null);
    }
    if (st == .vertex and ctx.out_builtins & builtinBit(.position) == 0) {
        return c.failSpan(fn_span, "a vertex shader must include the 'position' builtin in its return type");
    }
    try dualSource(c, ctx.out.items, fn_span);
    try c.iface.entries.append(c.gpa, .{
        .function = node,
        .stage = st,
        .workgroup_size = size,
        .inputs = ctx.in.items,
        .outputs = ctx.out.items,
        .used = &.{},
        .resources = &.{},
    });
}

/// The outputs of a fragment shader that uses `@blend_src`: every location has one (so every location is 0, which `@blend_src`
/// needs), both 0 and 1 are there, and they have the same type.
fn dualSource(c: *Checker, outputs: []const Io, fn_span: source.Span) Error!void {
    var by_src: [2]?TypeId = .{ null, null };
    var plain = false;
    for (outputs) |o| switch (o.kind) {
        .location => |l| if (l.blend_src) |b| {
            by_src[b] = o.type;
        } else {
            plain = true;
        },
        .builtin => {},
    };
    if (by_src[0] == null and by_src[1] == null) return;
    if (plain) return c.failSpan(fn_span, "use of '@blend_src' requires all the output '@location' attributes of the entry point to be paired with a '@blend_src' attribute");
    if (by_src[0] == null or by_src[1] == null) return c.failSpan(fn_span, "use of '@blend_src' requires both '@blend_src(0)' and '@blend_src(1)'");
    if (by_src[0].? != by_src[1].?) return c.failSpan(fn_span, "'@blend_src(0)' and '@blend_src(1)' must have the same type");
}

/// The three components of a `@workgroup_size`, missing ones 1: each an `i32` or `u32` constant (not mixed), at least 1, the
/// grid not above 0xffffffff in total (Tint), and no component above `max_workgroup_size` (naga).
fn workgroupSize(c: *Checker, attr: Index) Error![3]u32 {
    const args = attrArgs(c, attr);
    var concrete: ?TypeId = null;
    for (args) |arg| {
        const ty = c.node_types[arg];
        switch (ty) {
            .abstract_int => {},
            .i32, .u32 => {
                if (concrete != null and concrete.? != ty) {
                    return c.failToken(c.tree.mainToken(attr), "'@workgroup_size' arguments must be of the same type, either 'i32' or 'u32'", .{});
                }
                concrete = ty;
            },
            else => return c.failAt(arg, "'@workgroup_size' argument must be a constant or override-expression of type 'abstract-integer', 'i32' or 'u32'", .{}),
        }
    }
    var size: [3]u32 = .{ 1, 1, 1 };
    var total: u64 = 1;
    for (args, 0..) |arg, i| {
        const converted = try c.convertTo(arg, .{ .ty = c.node_types[arg], .value = c.values.get(arg) }, concrete orelse .i32);
        const v: i64 = switch (converted.value.?) {
            .i32 => |x| x,
            else => |x| x.u32,
        };
        if (v < 1) return c.failAt(arg, "'@workgroup_size' argument must be at least 1", .{});
        total *|= @intCast(v);
        if (total > max_size) return c.failAt(arg, "total workgroup grid size cannot exceed 0xffffffff", .{});
        size[i] = @intCast(v);
    }
    for (args, size[0..args.len]) |arg, v| {
        if (v > max_workgroup_size) return c.failAt(arg, "'@workgroup_size' argument must be at most {d}", .{max_workgroup_size});
    }
    return size;
}

fn builtinBit(b: Builtin) u32 {
    return @as(u32, 1) << @as(u5, @intCast(@backingInt(b)));
}

/// Whether the attribute list has `@location` or `@builtin`, which make an item one IO item whatever its type.
fn hasLocationOrBuiltin(c: *const Checker, list: []const u32) bool {
    for (list) |a| {
        const kind = kindOf(c, a);
        if (kind == .location or kind == .builtin) return true;
    }
    return false;
}

/// One entry point parameter or result of type `ty` with attributes `list`: either it carries `@location` or `@builtin` and is
/// one IO item, or it is a struct (without them) whose members each are one. `@interpolate` and `@invariant` do not make a
/// struct an IO item.
fn ioItem(c: *Checker, ctx: *IoCtx, dir: Dir, list: []const u32, ty: TypeId, name_span: source.Span, where: Where, param: ?u32) Error!void {
    if (hasLocationOrBuiltin(c, list) or c.pool.get(ty) != .@"struct") return ioDecl(c, ctx, dir, list, ty, name_span, where, param, null);
    for (list) |a| switch (kindOf(c, a)) {
        .interpolate => return c.failToken(c.tree.mainToken(a), "'@interpolate' can only be used with '@location'", .{}),
        .invariant => return c.failToken(c.tree.mainToken(a), "'@invariant' must be applied to a '@builtin(position)'", .{}),
        else => {},
    };
    const info = c.pool.structInfo(ty);
    const nodes = c.tree.rangeAt(c.tree.data(info.node).rhs);
    for (nodes, info.members, 0..) |m, member, j| {
        const range = c.tree.extraData(ast.Range, c.tree.data(m).rhs);
        const member_list = c.tree.list(range.start, range.end);
        const member_name = c.tree.tokens[c.tree.mainToken(m)].span();
        if (c.pool.get(member.type) == .@"struct" and !hasLocationOrBuiltin(c, member_list)) {
            return c.failSpan(member_name, "nested structures cannot be used for entry point IO");
        }
        const index: u32 = @intCast(j);
        try ioDecl(c, ctx, dir, member_list, member.type, member_name, .member, param, index);
    }
}

fn isIntegral(c: *const Checker, ty: TypeId) bool {
    const scalar = c.pool.scalarOf(ty) orelse return false;
    return scalar == .i32 or scalar == .u32;
}

/// The names `@builtin` accepts that need an extension, with the extension, and whether the front end has the built-in: with the
/// extension enabled, one it lacks is unsupported.
const extension_builtins = [_]struct { name: []const u8, extension: directives.Extension, attribute_word: bool, supported: bool = false }{
    .{ .name = "clip_distances", .extension = .clip_distances, .attribute_word = false, .supported = true },
    .{ .name = "primitive_index", .extension = .primitive_index, .attribute_word = false },
    .{ .name = "subgroup_invocation_id", .extension = .subgroups, .attribute_word = true, .supported = true },
    .{ .name = "subgroup_size", .extension = .subgroups, .attribute_word = true, .supported = true },
    .{ .name = "num_subgroups", .extension = .subgroups, .attribute_word = true },
    .{ .name = "subgroup_id", .extension = .subgroups, .attribute_word = true },
};

const vertex_inputs = [_][]const u8{ "vertex_index", "instance_index" };
const vertex_outputs = [_][]const u8{ "position", "clip_distances" };
const fragment_inputs = [_][]const u8{ "position", "front_facing", "sample_index", "sample_mask", "subgroup_invocation_id", "subgroup_size" };
const fragment_outputs = [_][]const u8{ "frag_depth", "sample_mask" };
const compute_inputs = [_][]const u8{ "local_invocation_id", "local_invocation_index", "global_invocation_id", "workgroup_id", "num_workgroups", "global_invocation_index", "workgroup_index", "subgroup_invocation_id", "subgroup_size" };

fn builtinAllowed(stage: Stage, dir: Dir, name: []const u8) bool {
    const allowed: []const []const u8 = switch (stage) {
        .vertex => if (dir == .input) &vertex_inputs else &vertex_outputs,
        .fragment => if (dir == .input) &fragment_inputs else &fragment_outputs,
        .compute => if (dir == .input) &compute_inputs else &.{},
    };
    for (allowed) |b| if (std.mem.eql(u8, b, name)) return true;
    return false;
}

/// N when `ty` is `array<f32, N>` with N at most `max_clip_distances`, the type `@builtin(clip_distances)` must have; else null.
pub fn clipDistanceCount(pool: *const types.Pool, ty: TypeId) ?u32 {
    const a = switch (pool.get(ty)) {
        .array => |a| a,
        else => return null,
    };
    const n = a.count orelse return null;
    if (a.elem != .f32 or n > max_clip_distances) return null;
    return n;
}

/// The type `@builtin(name)` must have; `clip_distances` has a type of its own (`clipDistanceCount`).
fn builtinType(c: *Checker, name: []const u8) Allocator.Error!TypeId {
    if (std.mem.eql(u8, name, "position")) return c.pool.vec(4, .f32);
    if (std.mem.eql(u8, name, "front_facing")) return .bool;
    if (std.mem.eql(u8, name, "frag_depth")) return .f32;
    const vec3 = [_][]const u8{ "local_invocation_id", "global_invocation_id", "workgroup_id", "num_workgroups" };
    for (vec3) |n| if (std.mem.eql(u8, n, name)) return c.pool.vec(3, .u32);
    return .u32;
}

/// One IO item: a parameter, a struct member, or the result. Exactly one of `@location` and `@builtin`, whose rules follow.
fn ioDecl(c: *Checker, ctx: *IoCtx, dir: Dir, list: []const u32, ty: TypeId, name_span: source.Span, where: Where, param: ?u32, member: ?u32) Error!void {
    var location: ?Index = null;
    var builtin: ?Index = null;
    var interpolate: ?Index = null;
    var invariant: ?Index = null;
    var blend_src: ?Index = null;
    for (list) |a| switch (kindOf(c, a)) {
        .location, .builtin => |k| {
            if (location != null or builtin != null) return c.failToken(c.tree.mainToken(a), "multiple entry point IO attributes", .{});
            if (k == .location) location = a else builtin = a;
        },
        .interpolate => interpolate = a,
        .invariant => invariant = a,
        .blend_src => blend_src = a,
        else => {},
    };
    if (blend_src) |b| {
        if (ctx.stage != .fragment or dir != .output) return c.failToken(c.tree.mainToken(b), "'@blend_src' can only be used for fragment shader output", .{});
    }
    var io: Io = .{ .param = param, .member = member, .type = ty, .kind = undefined, .invariant = invariant != null };
    if (builtin) |b| {
        io.kind = .{ .builtin = try builtinDecl(c, ctx, dir, b, ty) };
        if (interpolate) |i| return c.failToken(c.tree.mainToken(i), "'@interpolate' can only be used with '@location'", .{});
    } else if (location) |l| {
        const src: ?u1 = if (blend_src) |b| try blendSrcArg(c, b, list) else null;
        io.kind = try locationDecl(c, ctx, dir, l, interpolate, src, ty, name_span);
    } else {
        const suffix: []const u8 = switch (where) {
            .param => " on parameter",
            .member => "",
            .ret => " on return type",
        };
        return c.failSpan(name_span, try std.fmt.allocPrint(c.gpa, "missing entry point IO attribute{s}", .{suffix}));
    }
    if (invariant) |i| {
        if (io.kind != .builtin or io.kind.builtin != .position) {
            return c.failToken(c.tree.mainToken(i), "'@invariant' must be applied to a '@builtin(position)'", .{});
        }
    }
    try ctx.list(dir).append(c.gpa, io);
}

/// `@builtin(name)` on an item of type `ty`: the name, its type, and whether the stage may use it in this direction.
fn builtinDecl(c: *Checker, ctx: *IoCtx, dir: Dir, attr: Index, ty: TypeId) Error!Builtin {
    const args = attrArgs(c, attr);
    const name = c.tree.tokenText(c.tree.mainToken(args[0]));
    const at = c.tree.mainToken(attr);
    if (args.len > 1) {
        const mode = c.tree.tokenText(c.tree.mainToken(args[1]));
        if (!std.mem.eql(u8, name, "frag_depth")) {
            return c.failToken(at, "Builtin depth mode '{s}' cannot be used for '@builtin({s})'", .{ mode, name });
        }
        return c.failToken(c.tree.mainToken(args[1]), "builtin depth mode '{s}' is not supported", .{mode});
    }
    for (extension_builtins) |e| {
        if (!std.mem.eql(u8, e.name, name)) continue;
        if (!c.res.enabled.contains(e.extension)) {
            return c.failToken(at, "use of '@builtin({s})'{s} requires enabling extension '{t}'", .{ name, if (e.attribute_word) " attribute" else "", e.extension });
        }
        if (!e.supported) return c.failToken(at, "{s}", .{try diag.unsupportedMessage(c.gpa, try std.fmt.allocPrint(c.gpa, "@builtin({s})", .{name}))});
    }
    if (std.mem.eql(u8, name, "clip_distances")) {
        if (clipDistanceCount(&c.pool, ty) == null) return c.failToken(at, "store type of '@builtin(clip_distances)' must be 'array<f32, N>' (N <= {d})", .{max_clip_distances});
    } else {
        const want = try builtinType(c, name);
        if (ty != want) return c.failToken(at, "store type of '@builtin({s})' must be '{s}'", .{ name, try c.typeName(want) });
    }
    if (!builtinAllowed(ctx.stage, dir, name)) {
        if (std.mem.startsWith(u8, name, "subgroup_")) return c.failToken(at, "'@builtin({s})' is only valid as a compute or fragment shader input", .{name});
        return c.failToken(at, "'@builtin({s})' cannot be used for {s} shader {s}", .{ name, @tagName(ctx.stage), if (dir == .input) "input" else "output" });
    }
    const b = std.meta.stringToEnum(Builtin, name) orelse
        return c.failToken(at, "'@builtin({s})' is not supported by naga", .{name});
    const mask = if (dir == .input) &ctx.in_builtins else &ctx.out_builtins;
    if (mask.* & builtinBit(b) != 0) {
        return c.failSpan(ctx.fn_span, try std.fmt.allocPrint(c.gpa, "'@builtin({s})' appears multiple times as pipeline {s}", .{ name, if (dir == .input) "input" else "output" }));
    }
    mask.* |= builtinBit(b);
    return b;
}

/// `@location(n)` (with the optional `@interpolate`) on an item of type `ty`: a numeric scalar or vector, not in compute, once
/// per direction, and flat when it is integral and crosses the rasterizer.
fn locationDecl(c: *Checker, ctx: *IoCtx, dir: Dir, attr: Index, interpolate: ?Index, blend_src: ?u1, ty: TypeId, name_span: source.Span) Error!IoKind {
    const n = try indexArg(c, attr);
    const at = c.tree.mainToken(attr);
    const numeric = if (c.pool.scalarOf(ty)) |s| s != .bool else false;
    if (!numeric) return c.failSpan(name_span, try std.fmt.allocPrint(c.gpa, "cannot apply '@location' to declaration of type '{s}'", .{try c.typeName(ty)}));
    if (ctx.stage == .compute) return c.failToken(at, "'@location' cannot be used by compute shaders", .{});
    // Vulkan has no 64-bit vertex input and D3D12 no 64-bit signature element.
    if (c.pool.holdsInt64(ty)) return c.failSpan(name_span, try diag.unsupportedMessage(c.gpa, "64-bit integer at a location"));
    for (ctx.list(dir).items) |other| {
        if (other.kind != .location or other.kind.location.n != n) continue;
        const src = blend_src orelse return c.failToken(at, "'@location({d})' appears multiple times", .{n});
        if (other.kind.location.blend_src == src) return c.failToken(at, "'@location({d})' '@blend_src({d})' appears multiple times", .{ n, src });
    }
    const integral = isIntegral(c, ty);
    var interpolation: Interpolation = if (integral) .{ .type = .flat, .sampling = .first } else .{ .type = .perspective, .sampling = .center };
    if (interpolate) |i| {
        const args = attrArgs(c, i);
        // Name resolution has checked that the arguments are interpolation names.
        const t = std.meta.stringToEnum(InterpolationType, c.tree.tokenText(c.tree.mainToken(args[0]))).?;
        const s: ?Sampling = if (args.len > 1) std.meta.stringToEnum(Sampling, c.tree.tokenText(c.tree.mainToken(args[1]))).? else null;
        const at_i = c.tree.mainToken(i);
        if (integral and t != .flat) return c.failToken(at_i, "interpolation type must be 'flat' for integral user-defined IO types", .{});
        const first_or_either = s != null and (s.? == .first or s.? == .either);
        if (t == .flat and s != null and !first_or_either) {
            return c.failToken(at_i, "flat interpolation can only use 'first' and 'either' sampling parameters", .{});
        }
        if (t != .flat and first_or_either) {
            return c.failToken(at_i, "'first' and 'either' sampling parameters can only be used with flat interpolation", .{});
        }
        interpolation = .{ .type = t, .sampling = s orelse if (t == .flat) .first else .center };
    } else if (integral and ((ctx.stage == .fragment and dir == .input) or (ctx.stage == .vertex and dir == .output))) {
        return c.failSpan(name_span, try std.fmt.allocPrint(c.gpa, "integral user-defined {s} {s} must have a '@interpolate(flat)' attribute", .{ @tagName(ctx.stage), if (dir == .input) "inputs" else "outputs" }));
    }
    return .{ .location = .{ .n = n, .interpolation = interpolation, .blend_src = blend_src } };
}

// ---- resources ----

/// A module-scope variable an entry point uses: its `var_decl`, the identifier that uses it first, and the function that
/// identifier is in.
const Use = struct { var_node: Index, node: Index, via: Index };

/// What `finish` needs about one function's body: where its references are in `State.refs`.
const RefRange = struct { start: u32, end: u32 };

fn lessNode(_: void, a: Index, b: Index) bool {
    return a < b;
}

fn lessGlobal(_: void, a: Global, b: Global) bool {
    return a.node < b.node;
}

fn lessEntry(_: void, a: EntryPoint, b: EntryPoint) bool {
    return a.function < b.function;
}

/// The module-scope variables `entry` uses, in the order Tint finds them (a callee's variables at its call site), each with
/// its first use; `parent` receives, for every function reached, the function that first called it.
fn collectUses(c: *Checker, ranges: std.AutoHashMapUnmanaged(Index, RefRange), entry: Index, uses: *std.ArrayList(Use), parent: *std.AutoHashMapUnmanaged(Index, Index)) Allocator.Error!void {
    const Frame = struct { function: Index, next: u32, end: u32 };
    var frames: std.ArrayList(Frame) = .empty;
    var seen: std.AutoHashMapUnmanaged(Index, void) = .empty;
    try parent.put(c.gpa, entry, entry);
    const first = ranges.get(entry) orelse return; // a body that refers to nothing has no references
    try frames.append(c.gpa, .{ .function = entry, .next = first.start, .end = first.end });
    while (frames.items.len > 0) {
        const top = &frames.items[frames.items.len - 1];
        if (top.next == top.end) {
            _ = frames.pop();
            continue;
        }
        const ref = c.iface.refs.items[top.next];
        top.next += 1;
        switch (ref.kind) {
            .global => if (!(try seen.getOrPut(c.gpa, ref.target)).found_existing) {
                try uses.append(c.gpa, .{ .var_node = ref.target, .node = ref.node, .via = ref.function });
            },
            .call => if (!parent.contains(ref.target)) {
                try parent.put(c.gpa, ref.target, ref.function);
                const r = ranges.get(ref.target) orelse continue;
                try frames.append(c.gpa, .{ .function = ref.target, .next = r.start, .end = r.end });
            },
        }
    }
}

/// The bindings a resource of type `ty` takes: a binding array's count, else one.
pub fn bindingCount(pool: *const types.Pool, ty: TypeId) u64 {
    return switch (pool.get(ty)) {
        .binding_array => |a| a.count,
        else => 1,
    };
}

/// Finishes the interface once every declaration is judged: orders the lists, finds what each entry point uses, and judges
/// that per entry point: resource bindings are unique (Tint), it uses one `immediate` variable at most (Tint), workgroup variables
/// are only used by compute shaders, and the vertex stage uses no writable storage (Tint).
pub fn finish(c: *Checker) Error!void {
    const st = &c.iface;
    std.mem.sort(Global, st.globals.items, {}, lessGlobal);
    std.mem.sort(EntryPoint, st.entries.items, {}, lessEntry);
    var ranges: std.AutoHashMapUnmanaged(Index, RefRange) = .empty;
    for (st.refs.items, 0..) |ref, i| {
        const slot = try ranges.getOrPut(c.gpa, ref.function);
        if (!slot.found_existing) slot.value_ptr.* = .{ .start = @intCast(i), .end = 0 };
        slot.value_ptr.end = @intCast(i + 1);
    }
    var global_of: std.AutoHashMapUnmanaged(Index, usize) = .empty;
    for (st.globals.items, 0..) |g, i| try global_of.put(c.gpa, g.node, i);
    for (st.entries.items) |*ep| {
        var uses: std.ArrayList(Use) = .empty;
        var parent: std.AutoHashMapUnmanaged(Index, Index) = .empty;
        try collectUses(c, ranges, ep.function, &uses, &parent);
        const entry_name = c.tree.tokenText(c.tree.extraData(ast.FnDecl, c.tree.data(ep.function).lhs).name_token);
        for (uses.items, 0..) |u, i| {
            const g = st.globals.items[global_of.get(u.var_node).?];
            const b = g.binding orelse continue;
            for (uses.items[0..i]) |earlier| {
                const og = st.globals.items[global_of.get(earlier.var_node).?];
                const other = og.binding orelse continue;
                // A binding array takes the bindings of its elements, from its own on.
                const shared = @max(b.binding, other.binding);
                if (other.group != b.group or shared >= b.binding + bindingCount(&c.pool, g.type) or shared >= other.binding + bindingCount(&c.pool, og.type)) continue;
                const note: diag.Note = .{ .span = varDeclSpan(c, earlier.var_node), .message = "first resource binding usage declared here" };
                const message = try std.fmt.allocPrint(c.gpa, "entry point '{s}' references multiple variables that use the same resource binding '@group({d})', '@binding({d})'", .{ entry_name, b.group, shared });
                c.failure = .{ .span = varDeclSpan(c, u.var_node), .message = message, .notes = try c.gpa.dupe(diag.Note, &.{note}) };
                return error.Failed;
            }
        }
        for (uses.items, 0..) |u, i| {
            if (st.globals.items[global_of.get(u.var_node).?].space != .immediate) continue;
            for (uses.items[i + 1 ..]) |later| {
                if (st.globals.items[global_of.get(later.var_node).?].space != .immediate) continue;
                const message = try std.fmt.allocPrint(c.gpa, "entry point '{s}' uses two different 'immediate' variables.", .{entry_name});
                c.failure = .{ .span = c.tree.tokens[c.tree.mainToken(ep.function)].span(), .message = message };
                return error.Failed;
            }
            ep.immediate = u.var_node;
        }
        if (ep.stage != .compute) for (uses.items) |u| {
            const g = st.globals.items[global_of.get(u.var_node).?];
            const message: []const u8 = if (g.space == .workgroup)
                try std.fmt.allocPrint(c.gpa, "var with 'workgroup' address space cannot be used by {s} pipeline stage", .{@tagName(ep.stage)})
            else if (ep.stage == .vertex and g.space == .storage and g.access == .read_write)
                "var with 'storage' address space and 'read_write' access mode cannot be used by vertex pipeline stage"
            else if (ep.stage == .vertex and c.pool.get(g.type) == .texture_storage and g.access != .read)
                try std.fmt.allocPrint(c.gpa, "storage texture with '{s}' access mode cannot be used by vertex pipeline stage", .{@tagName(g.access)})
            else
                continue;
            var notes: std.ArrayList(diag.Note) = .empty;
            try notes.append(c.gpa, .{ .span = varDeclSpan(c, u.var_node), .message = "variable is declared here" });
            try c.callChain(&notes, parent, ep.function, u.via);
            c.failure = .{ .span = c.nodeSpan(u.node), .message = message, .notes = notes.items };
            return error.Failed;
        };
        const used = try c.gpa.alloc(Index, uses.items.len);
        for (used, uses.items) |*dst, u| dst.* = u.var_node;
        std.mem.sort(Index, used, {}, lessNode);
        var resources: std.ArrayList(Index) = .empty;
        for (used) |v| {
            if (st.globals.items[global_of.get(v).?].binding != null) try resources.append(c.gpa, v);
        }
        ep.used = used;
        ep.resources = resources.items;
    }
}
