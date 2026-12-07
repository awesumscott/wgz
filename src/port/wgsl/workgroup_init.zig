//! Zero-initializes workgroup memory in the IR (docs/design/d3d12-backend.md, "Shaders"). WGSL requires `var<workgroup>` to start
//! at zero; D3D12 leaves group-shared memory undefined, and so does Vulkan without `shaderZeroInitializeWorkgroupMemory`. Both
//! backends run this pass instead (the DXIL emitter always, Vulkan G5 on devices without the feature).
//!
//! Each compute entry point whose call tree uses a workgroup variable gets, after its `param` instructions:
//!
//! ```
//! if (local_invocation_index == 0u) { w0 = zero; w1 = zero; ... }
//! workgroupBarrier();
//! ```
//!
//! for the workgroup variables it uses, in global order. The index is the entry point's own `local_invocation_index` input when it
//! has one (a parameter, or a member of a struct parameter); otherwise the pass adds a `u32` parameter bound to it.
const std = @import("std");
const ir = @import("ir.zig");
const types = @import("types.zig");
const value = @import("value.zig");

const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const Value = value.Value;

/// `m` with workgroup memory zeroed at the start of every compute entry point that uses any, allocated in `arena` and sharing
/// what it does not change with `m`. The result passes `ir_verify` when `m` does.
pub fn zeroWorkgroup(arena: Allocator, m: ir.Module) Allocator.Error!ir.Module {
    var out = m;
    var functions: ?[]ir.Function = null;
    var entry_points: ?[]ir.EntryPoint = null;
    var constants: std.ArrayList(ir.Const) = .empty;
    try constants.appendSlice(arena, m.constants);
    // The pointer type of each workgroup variable, from a `global_ptr` of it: the pass adds no type to the pool.
    const ptr_types = try arena.alloc(?TypeId, m.globals.len);
    const used = try arena.alloc(bool, m.globals.len);
    const reach = try arena.alloc(bool, m.functions.len);
    for (m.entry_points, 0..) |ep, k| {
        if (ep.stage != .compute) continue;
        // The workgroup variables the call tree refers to; callees have smaller ids.
        @memset(used, false);
        @memset(reach, false);
        reach[ep.function] = true;
        var fi: usize = ep.function + 1;
        while (fi > 0) {
            fi -= 1;
            if (!reach[fi]) continue;
            for (m.functions[fi].insts) |in| switch (in.op) {
                .call => |c| reach[c.func] = true,
                .global_ptr => |g| if (m.globals[g].space == .workgroup) {
                    used[g] = true;
                    ptr_types[g] = in.type;
                },
                else => {},
            };
        }
        if (std.mem.indexOfScalar(bool, used, true) == null) continue;
        const fs = functions orelse blk: {
            const copy = try arena.dupe(ir.Function, m.functions);
            functions = copy;
            break :blk copy;
        };
        const eps = entry_points orelse blk: {
            const copy = try arena.dupe(ir.EntryPoint, m.entry_points);
            entry_points = copy;
            break :blk copy;
        };
        var b: Builder = .{ .arena = arena, .constants = &constants, .f = fs[ep.function] };
        try b.insts.appendSlice(arena, b.f.insts);
        const params = for (b.f.body, 0..) |id, i| {
            if (b.f.insts[id].op != .param) break i;
        } else b.f.body.len;
        var body: std.ArrayList(ir.InstId) = .empty;
        try body.appendSlice(arena, b.f.body[0..params]);

        // The local invocation index: the entry point's own input, or a new parameter bound to it.
        const index = for (ep.inputs) |io| {
            if (io.kind == .builtin and io.kind.builtin == .local_invocation_index) {
                const param = b.f.body[io.param.?];
                if (io.member) |member| break try b.add(&body, .{ .access_const = .{ .base = param, .index = member } }, .u32);
                break param;
            }
        } else blk: {
            const n: u32 = @intCast(b.f.params.len);
            b.f.params = try std.mem.concat(arena, ir.Param, &.{ b.f.params, &.{.{ .name = "local_invocation_index", .type = .u32, .span = b.f.span }} });
            eps[k].inputs = try std.mem.concat(arena, ir.Io, &.{ ep.inputs, &.{.{ .param = n, .member = null, .type = .u32, .kind = .{ .builtin = .local_invocation_index }, .invariant = false }} });
            break :blk try b.add(&body, .{ .param = n }, .u32);
        };
        const zero_u32 = try b.add(&body, .{ .constant = try b.constant(.u32, .{ .u32 = 0 }) }, .u32);
        const first = try b.add(&body, .{ .binary = .{ .op = .eq, .lhs = index, .rhs = zero_u32 } }, .bool);
        var then: std.ArrayList(ir.InstId) = .empty;
        for (m.globals, used, 0..) |g, u, gi| if (u) {
            const ptr = try b.add(&then, .{ .global_ptr = @intCast(gi) }, ptr_types[gi].?);
            const zero = try b.add(&then, .{ .constant = try b.constant(g.type, try zeroOf(arena, &m.types, g.type)) }, g.type);
            _ = try b.add(&then, .{ .store = .{ .ptr = ptr, .value = zero } }, null);
        };
        _ = try b.add(&body, .{ .if_ = .{ .cond = first, .then = then.items, .else_ = &.{} } }, null);
        _ = try b.add(&body, .workgroup_barrier, null);
        try body.appendSlice(arena, b.f.body[params..]);
        b.f.insts = b.insts.items;
        b.f.body = body.items;
        fs[ep.function] = b.f;
    }
    if (functions) |fs| out.functions = fs;
    if (entry_points) |eps| out.entry_points = eps;
    out.constants = constants.items;
    return out;
}

const Builder = struct {
    arena: Allocator,
    constants: *std.ArrayList(ir.Const),
    f: ir.Function,
    insts: std.ArrayList(ir.Inst) = .empty,

    /// Appends an instruction to the function and to `block`.
    fn add(b: *Builder, block: *std.ArrayList(ir.InstId), op: ir.Op, ty: ?TypeId) Allocator.Error!ir.InstId {
        try b.insts.append(b.arena, .{ .op = op, .span = b.f.span, .type = ty });
        const id: ir.InstId = @intCast(b.insts.items.len - 1);
        try block.append(b.arena, id);
        return id;
    }

    fn constant(b: *Builder, ty: TypeId, v: Value) Allocator.Error!ir.ConstId {
        try b.constants.append(b.arena, .{ .type = ty, .value = v });
        return @intCast(b.constants.items.len - 1);
    }
};

/// The zero value of a concrete constructible type.
fn zeroOf(arena: Allocator, pool: *const types.Pool, ty: TypeId) Allocator.Error!Value {
    switch (pool.get(ty)) {
        .bool => return .{ .bool = false },
        .i32 => return .{ .i32 = 0 },
        .u32 => return .{ .u32 = 0 },
        .f32 => return .{ .f32 = 0 },
        .vec => |v| return splat(arena, try zeroOf(arena, pool, v.elem), v.n),
        .mat => |mt| return splat(arena, try splat(arena, try zeroOf(arena, pool, mt.elem), mt.rows), mt.cols),
        .array => |r| return splat(arena, try zeroOf(arena, pool, r.elem), r.count.?),
        // A struct: a workgroup variable's type is constructible, so it is no abstract, texture, sampler, pointer or reference type.
        else => {
            const members = pool.structInfo(ty).members;
            const out = try arena.alloc(Value, members.len);
            for (members, out) |mb, *o| o.* = try zeroOf(arena, pool, mb.type);
            return .{ .composite = out };
        },
    }
}

fn splat(arena: Allocator, elem: Value, count: u32) Allocator.Error!Value {
    const p = try arena.create(Value);
    p.* = elem;
    return .{ .splat = .{ .elem = p, .count = count } };
}
