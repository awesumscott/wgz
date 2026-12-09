//! Zero-initializes workgroup memory in the IR (docs/design/d3d12-backend.md, "Shaders"). WGSL requires `var<workgroup>` to start
//! at zero; D3D12 leaves group-shared memory undefined, and so does Vulkan without `shaderZeroInitializeWorkgroupMemory`. Both
//! backends run this pass instead (the DXIL emitter always, Vulkan G5 on devices without the feature).
//!
//! Each compute entry point whose call tree uses a workgroup variable gets, after its `param` instructions, the zeroing of the
//! workgroup variables it uses, in global order, then a barrier. The invocations share the work. Each variable is cut into
//! parts holding no array: a path of struct members and array elements, every array on the way an index. A part under no
//! array is stored by invocation 0; the `n` elements of a part under arrays (the product of their counts) are stored by the
//! invocations in turn, element `i` by invocation `i % workgroup_size`:
//!
//! ```
//! if (local_invocation_index == 0u) { s.v = zero; ... }
//! if (local_invocation_index < n) { w[i / 3u][i % 3u].v = zero; }                    // n at most the workgroup size
//! for (var i = local_invocation_index; i < n; i += workgroup_size) { w[i / 3u][i % 3u].v = zero; }    // n larger
//! workgroupBarrier();
//! ```
//!
//! Each index is clamped by `min(index, count - 1)`, as the IR wants of every dynamic index outside buffers. The index is the
//! entry point's own `local_invocation_index` input when it has one (a parameter, or a member of a struct parameter); otherwise
//! the pass adds a `u32` parameter bound to it. The loops count in a `u32` local the pass adds.
const std = @import("std");
const ir = @import("ir.zig");
const types = @import("types.zig");
const value = @import("value.zig");

const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const Value = value.Value;

/// `m` with workgroup memory zeroed at the start of every compute entry point that uses any, allocated in `arena` and sharing
/// what it does not change with `m`. The pointer types the zeroing needs go into a copy of `m`'s type pool. The result passes
/// `ir_verify` when `m` does.
pub fn zeroWorkgroup(arena: Allocator, m: ir.Module) Allocator.Error!ir.Module {
    var out = m;
    var functions: ?[]ir.Function = null;
    var entry_points: ?[]ir.EntryPoint = null;
    var pool: ?types.Pool = null;
    var constants: std.ArrayList(ir.Const) = .empty;
    try constants.appendSlice(arena, m.constants);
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
        if (pool == null) pool = try m.types.clone(arena);
        var b: Builder = .{ .arena = arena, .constants = &constants, .pool = &pool.?, .m = &m, .f = fs[ep.function] };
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

        const Owned = struct { global: ir.GlobalId, part: Part };
        var parts: std.ArrayList(Owned) = .empty;
        var path: std.ArrayList(Step) = .empty;
        var first_only = false;
        for (used, 0..) |u, gi| if (u) {
            var list: std.ArrayList(Part) = .empty;
            try split(arena, &m.types, m.globals[gi].type, &path, &list);
            for (list.items) |part| {
                try parts.append(arena, .{ .global = @intCast(gi), .part = part });
                if (part.dims == 0) first_only = true;
            }
        };
        // The parts under no array, by invocation 0.
        if (first_only) {
            const zero_u32 = try b.add(&body, .{ .constant = try b.constant(.u32, .{ .u32 = 0 }) }, .u32);
            const first = try b.add(&body, .{ .binary = .{ .op = .eq, .lhs = index, .rhs = zero_u32 } }, .bool);
            var then: std.ArrayList(ir.InstId) = .empty;
            for (parts.items) |p| if (p.part.dims == 0) try b.zeroPart(&then, p.global, p.part, null);
            _ = try b.add(&body, .{ .if_ = .{ .cond = first, .then = then.items, .else_ = &.{} } }, null);
        }
        // The parts under arrays, element by element among the invocations.
        const size = ep.workgroup_size.?;
        const invocations = size[0] * size[1] * size[2];
        var counter: ?ir.InstId = null;
        for (parts.items) |p| if (p.part.dims != 0) {
            const n = try b.u32Const(&body, p.part.count);
            if (p.part.count <= invocations) {
                const some = try b.add(&body, .{ .binary = .{ .op = .lt, .lhs = index, .rhs = n } }, .bool);
                var then: std.ArrayList(ir.InstId) = .empty;
                try b.zeroPart(&then, p.global, p.part, index);
                _ = try b.add(&body, .{ .if_ = .{ .cond = some, .then = then.items, .else_ = &.{} } }, null);
                continue;
            }
            const i = counter orelse blk: {
                const l: ir.LocalId = @intCast(b.f.locals.len);
                b.f.locals = try std.mem.concat(arena, ir.Local, &.{ b.f.locals, &.{.{ .name = "zero_index", .type = .u32, .span = b.f.span }} });
                const ptr = try b.add(&body, .{ .local_ptr = l }, try b.pool.ptr(.function, .u32, .read_write));
                counter = ptr;
                break :blk ptr;
            };
            _ = try b.add(&body, .{ .store = .{ .ptr = i, .value = index } }, null);
            var loop: std.ArrayList(ir.InstId) = .empty;
            const at = try b.add(&loop, .{ .load = i }, .u32);
            const done = try b.add(&loop, .{ .binary = .{ .op = .ge, .lhs = at, .rhs = n } }, .bool);
            var leave: std.ArrayList(ir.InstId) = .empty;
            _ = try b.add(&leave, .break_, null);
            _ = try b.add(&loop, .{ .if_ = .{ .cond = done, .then = leave.items, .else_ = &.{} } }, null);
            try b.zeroPart(&loop, p.global, p.part, at);
            var next: std.ArrayList(ir.InstId) = .empty;
            const was = try b.add(&next, .{ .load = i }, .u32);
            const stride = try b.u32Const(&next, invocations);
            const sum = try b.add(&next, .{ .binary = .{ .op = .add, .lhs = was, .rhs = stride } }, .u32);
            _ = try b.add(&next, .{ .store = .{ .ptr = i, .value = sum } }, null);
            _ = try b.add(&body, .{ .loop = .{ .body = loop.items, .continuing = next.items } }, null);
        };
        _ = try b.add(&body, .{ .barrier = .workgroup }, null);
        try body.appendSlice(arena, b.f.body[params..]);
        b.f.insts = b.insts.items;
        b.f.body = body.items;
        fs[ep.function] = b.f;
    }
    if (functions) |fs| out.functions = fs;
    if (entry_points) |eps| out.entry_points = eps;
    if (pool) |p| out.types = p;
    out.constants = constants.items;
    return out;
}

/// A step from a value to a part of it: a struct member, or an element of an array of `count`.
const Step = union(enum) { member: u32, element: u32 };

/// A part of a workgroup variable that holds no array, under `dims` arrays whose counts multiply to `count`.
const Part = struct { steps: []const Step, dims: u32, count: u32 };

/// Appends the parts of a value of type `ty`, reached by `path`, to `out`.
fn split(arena: Allocator, pool: *const types.Pool, ty: TypeId, path: *std.ArrayList(Step), out: *std.ArrayList(Part)) Allocator.Error!void {
    if (pool.get(ty) == .atomic or !holdsArray(pool, ty)) {
        var dims: u32 = 0;
        var count: u32 = 1;
        for (path.items) |s| if (s == .element) {
            dims += 1;
            count *= s.element;
        };
        return out.append(arena, .{ .steps = try arena.dupe(Step, path.items), .dims = dims, .count = count });
    }
    switch (pool.get(ty)) {
        .array => |r| {
            try path.append(arena, .{ .element = r.count.? });
            try split(arena, pool, r.elem, path, out);
            _ = path.pop();
        },
        // A struct: a constructible type holding an array is an array or a struct.
        else => for (pool.structInfo(ty).members, 0..) |mb, i| {
            try path.append(arena, .{ .member = @intCast(i) });
            try split(arena, pool, mb.type, path, out);
            _ = path.pop();
        },
    }
}

/// Whether a value of type `ty` holds an array, or an atomic, which is stored on its own by an atomic operation.
fn holdsArray(pool: *const types.Pool, ty: TypeId) bool {
    return switch (pool.get(ty)) {
        .array, .atomic => true,
        .@"struct" => for (pool.structInfo(ty).members) |mb| {
            if (holdsArray(pool, mb.type)) break true;
        } else false,
        else => false,
    };
}

const Builder = struct {
    arena: Allocator,
    constants: *std.ArrayList(ir.Const),
    pool: *types.Pool,
    m: *const ir.Module,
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

    /// The `u32` constant `n`, added to `block`.
    fn u32Const(b: *Builder, block: *std.ArrayList(ir.InstId), n: u32) Allocator.Error!ir.InstId {
        return b.add(block, .{ .constant = try b.constant(.u32, .{ .u32 = n }) }, .u32);
    }

    /// Adds to `block` the store of zero to element `i` of `part` of global `gi` (`i` is null for a part under no array).
    fn zeroPart(b: *Builder, block: *std.ArrayList(ir.InstId), gi: ir.GlobalId, part: Part, i: ?ir.InstId) Allocator.Error!void {
        const g = b.m.globals[gi];
        var ty = g.type;
        var ptr = try b.add(block, .{ .global_ptr = gi }, try b.pool.ptr(g.space, ty, g.access));
        // The elements of the arrays still to index: element `i` of the part is element `i / stride % count` of each.
        var stride = part.count;
        var outermost = true;
        for (part.steps) |s| switch (s) {
            .member => |mi| {
                ty = b.pool.structInfo(ty).members[mi].type;
                ptr = try b.add(block, .{ .access_const = .{ .base = ptr, .index = mi } }, try b.pool.ptr(g.space, ty, g.access));
            },
            .element => |count| {
                stride /= count;
                var at = i.?;
                if (stride != 1) at = try b.add(block, .{ .binary = .{ .op = .div, .lhs = at, .rhs = try b.u32Const(block, stride) } }, .u32);
                if (!outermost) at = try b.add(block, .{ .binary = .{ .op = .rem, .lhs = at, .rhs = try b.u32Const(block, count) } }, .u32);
                outermost = false;
                const args = try b.arena.dupe(ir.InstId, &.{ at, try b.u32Const(block, count - 1) });
                at = try b.add(block, .{ .builtin = .{ .fn_ = .min, .args = args } }, .u32);
                ty = b.pool.get(ty).array.elem;
                ptr = try b.add(block, .{ .access = .{ .base = ptr, .index = at, .spill = false } }, try b.pool.ptr(g.space, ty, g.access));
            },
        };
        if (b.pool.get(ty) == .atomic) {
            const elem = b.pool.get(ty).atomic;
            const zero = try b.add(block, .{ .constant = try b.constant(elem, try zeroOf(b.arena, b.pool, elem)) }, elem);
            _ = try b.add(block, .{ .atomic = .{ .op = .store, .ptr = ptr, .args = try b.arena.dupe(ir.InstId, &.{zero}) } }, null);
            return;
        }
        const zero = try b.add(block, .{ .constant = try b.constant(ty, try zeroOf(b.arena, b.pool, ty)) }, ty);
        _ = try b.add(block, .{ .store = .{ .ptr = ptr, .value = zero } }, null);
    }
};

/// The zero value of a concrete constructible type that holds no array.
fn zeroOf(arena: Allocator, pool: *const types.Pool, ty: TypeId) Allocator.Error!Value {
    switch (pool.get(ty)) {
        .bool => return .{ .bool = false },
        .i32 => return .{ .i32 = 0 },
        .u32 => return .{ .u32 = 0 },
        .i64 => return .{ .i64 = 0 },
        .u64 => return .{ .u64 = 0 },
        .f32 => return .{ .f32 = 0 },
        .f16 => return .{ .f16 = 0 },
        .vec => |v| return splat(arena, try zeroOf(arena, pool, v.elem), v.n),
        .mat => |mt| return splat(arena, try splat(arena, try zeroOf(arena, pool, mt.elem), mt.rows), mt.cols),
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
