//! Barrier encoding for D3D12's legacy `ResourceBarrier` (`docs/design/d3d12-backend.md`, "State tracking and barrier encoding"):
//! the `D3D12_RESOURCE_STATES` of each `state.zig` usage, the state a scope puts a texture in, and the transition or UAV barrier a
//! change needs. Pure.
//!
//! Textures keep their state from one command list to the next, so a texture's barrier follows the tracker's `TextureChange`: a
//! scope in another state than the last is a transition from that state, and a scope that stays in `UNORDERED_ACCESS` after a write
//! waits with a UAV barrier. Buffers do not: D3D12 returns a buffer to `COMMON` when an `ExecuteCommandLists` finishes, and promotes
//! it from there on its first use, so a buffer's state is the command list's business (`bufferStep`), from `COMMON` at the start of
//! each list (the backend executes one list per call).
const std = @import("std");
const d3d = @import("../d3d12.zig");
const state = @import("../state.zig");

const dc = d3d.c;

/// `D3D12_RESOURCE_STATES` as the port computes with them.
pub const States = u32;

fn s(comptime v: c_int) States {
    return @intCast(v);
}

pub const common = s(dc.D3D12_RESOURCE_STATE_COMMON);
pub const present = s(dc.D3D12_RESOURCE_STATE_PRESENT);
pub const vertex_and_constant = s(dc.D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
pub const index_buffer = s(dc.D3D12_RESOURCE_STATE_INDEX_BUFFER);
pub const render_target = s(dc.D3D12_RESOURCE_STATE_RENDER_TARGET);
pub const unordered_access = s(dc.D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
pub const depth_write = s(dc.D3D12_RESOURCE_STATE_DEPTH_WRITE);
pub const depth_read = s(dc.D3D12_RESOURCE_STATE_DEPTH_READ);
pub const non_pixel_shader = s(dc.D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
pub const pixel_shader = s(dc.D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE);
pub const indirect_argument = s(dc.D3D12_RESOURCE_STATE_INDIRECT_ARGUMENT);
pub const copy_dest = s(dc.D3D12_RESOURCE_STATE_COPY_DEST);
pub const copy_source = s(dc.D3D12_RESOURCE_STATE_COPY_SOURCE);
pub const generic_read = s(dc.D3D12_RESOURCE_STATE_GENERIC_READ);
/// The states of a resolve's source and destination, which a pass's end takes its attachments to and back (no usage has them).
pub const resolve_source = s(dc.D3D12_RESOURCE_STATE_RESOLVE_SOURCE);
pub const resolve_dest = s(dc.D3D12_RESOURCE_STATE_RESOLVE_DEST);

/// The states a resource can only hold alone: those of a write.
const write_states = render_target | unordered_access | depth_write | copy_dest;

/// Whether `st` is a write state (which a resource holds alone).
pub fn isWrite(st: States) bool {
    return st & write_states != 0;
}

/// The state a buffer use wants. A read-only storage buffer is a raw SRV, a read-write one a UAV.
pub fn bufferState(u: state.Usage) States {
    return switch (u) {
        .copy_src => copy_source,
        .copy_dst => copy_dest,
        .vertex, .uniform_vertex, .uniform_fragment, .uniform_compute => vertex_and_constant,
        .index => index_buffer,
        .indirect => indirect_argument,
        .storage_read_vertex, .storage_read_compute => non_pixel_shader,
        .storage_read_fragment => pixel_shader,
        .storage_write_fragment, .storage_write_compute => unordered_access,
    };
}

/// The state a texture use wants. A writable storage texture is a UAV; a read-only one is an SRV, in the sampled ones' states.
pub fn textureState(u: state.TextureUsage) States {
    return switch (u) {
        .copy_src => copy_source,
        .copy_dst => copy_dest,
        .sampled_vertex, .sampled_compute => non_pixel_shader,
        .sampled_fragment => pixel_shader,
        .storage_read_vertex, .storage_read_compute => non_pixel_shader,
        .storage_read_fragment => pixel_shader,
        .storage_write_fragment, .storage_write_compute => unordered_access,
        .color_attachment => render_target,
        .depth_stencil_write => depth_write,
        .depth_stencil_read => depth_read,
        .present => present,
    };
}

/// The state a scope that uses a texture as `usages` puts it in: its write's, else the union of its reads'. A scope with a write and
/// other usages (its `parts`) has them on other subresources: those of its reads (`TextureChange.reads_on`) take the reads' states (`textureBarriers`).
pub fn scopeState(usages: state.TextureUsages) States {
    var reads: States = 0;
    var it = usages.iterator();
    while (it.next()) |u| {
        const want = textureState(u);
        if (isWrite(want)) return want;
        reads |= want;
    }
    return reads;
}

/// What a resource needs before a use: a transition between two states (of every subresource), or a UAV barrier (the use stays in
/// `UNORDERED_ACCESS` and must wait for the accesses before it).
pub const Barrier = union(enum) {
    transition: struct { before: States, after: States },
    uav,
};

/// The barrier a texture change needs: a transition when the scope's state differs from the last scope's (a texture starts in
/// `COMMON`, which a swapchain's `PRESENT` also is), a UAV barrier when both are `UNORDERED_ACCESS` and the texture was written
/// before, and nothing otherwise (reads that share a state, or a first use in `COMMON`).
pub fn textureBarrier(change: ?state.TextureChange) ?Barrier {
    const ch = change orelse return null;
    const before: States = ch.before.native;
    if (before != ch.native) return .{ .transition = .{ .before = before, .after = ch.native } };
    if (ch.native == unordered_access and ch.before.write != null) return .uav;
    return null;
}

/// How a texture's subresources are numbered: `mip + layer * mips + plane * mips * layers`, a 3D texture having one layer.
pub const Shape = struct {
    mips: u32 = 1,
    layers: u32 = 1,
    planes: u32 = 1,

    /// How many subresources there are.
    pub fn count(self: Shape) u32 {
        return self.mips * self.layers * self.planes;
    }

    /// The index of a subresource.
    pub fn index(self: Shape, mip: u32, layer: u32, plane: u32) u32 {
        return mip + layer * self.mips + plane * self.mips * self.layers;
    }

    /// Whether subresource `sub` is in `r`: of its mips and layers, and of its aspect's plane (depth plane 0, stencil the last;
    /// every plane for `all`).
    pub fn contains(self: Shape, r: state.Range, sub: u32) bool {
        const mip = sub % self.mips;
        const layer = (sub / self.mips) % self.layers;
        const plane = sub / (self.mips * self.layers);
        const in_plane = switch (r.aspect) {
            .all => true,
            .depth => plane == 0,
            .stencil => plane == self.planes - 1,
        };
        return in_plane and mip >= r.mip and mip < r.mip + r.mips and layer >= r.layer and layer < r.layer + r.layers;
    }
};

/// Every subresource, for a barrier on a whole texture.
pub const all_subresources: u32 = dc.D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;

/// The union of the states of the reads among `parts`, with `DEPTH_READ` when the write is a depth-stencil attachment's: then
/// the read is of the aspect the pass holds read-only (or of other subresources, where `DEPTH_READ` is one more read state).
fn readState(parts: state.TextureUsages) States {
    var out: States = if (parts.contains(.depth_stencil_write)) depth_read else 0;
    var it = parts.iterator();
    while (it.next()) |u| if (!u.writes()) {
        out |= textureState(u);
    };
    return out;
}

/// Gives `out.add(sub, barrier)` each barrier a texture change needs (`sub` is a subresource or `all_subresources`). A change with
/// no subresources apart is `textureBarrier`'s, on every subresource. When the scope before it, or the scope itself, had its reads
/// on subresources of their own (`TextureChange.reads_on`), each subresource goes from the state it was left in (the reads' union
/// there, the scope's state elsewhere) to the one the scope wants, one transition per subresource that changes.
pub fn textureBarriers(change: ?state.TextureChange, shape: Shape, out: anytype) void {
    const ch = change orelse return;
    const before_on = if (ch.before.parts.count() != 0) ch.before.reads_on else null;
    if (before_on == null and ch.reads_on == null) {
        if (textureBarrier(ch)) |b| out.add(all_subresources, b);
        return;
    }
    const before_read = readState(ch.before.parts);
    const after_read = readState(ch.parts);
    var sub: u32 = 0;
    while (sub < shape.count()) : (sub += 1) {
        const from: States = if (before_on) |r| (if (shape.contains(r, sub)) before_read else ch.before.native) else ch.before.native;
        const to: States = if (ch.reads_on) |r| (if (shape.contains(r, sub)) after_read else ch.native) else ch.native;
        if (from != to) out.add(sub, .{ .transition = .{ .before = from, .after = to } });
    }
}

/// A buffer's state in the command list being recorded after a use, and the barrier the use needs first.
pub const Step = struct { after: States, barrier: ?Barrier };

/// The step of a buffer in state `current` (in this command list) used as `u`: a write moves it to the write's state (a write in
/// `UNORDERED_ACCESS` again waits with a UAV barrier, any other write in its own state needs nothing); a read joins the read states
/// it holds, or moves it from a write state or `COMMON`.
pub fn bufferStep(current: States, u: state.Usage) Step {
    const want = bufferState(u);
    if (u.writes()) {
        if (current != want) return .{ .after = want, .barrier = .{ .transition = .{ .before = current, .after = want } } };
        return .{ .after = want, .barrier = if (want == unordered_access) .uav else null };
    }
    if (current & want == want and current != common) return .{ .after = current, .barrier = null };
    const after = if (current == common or isWrite(current)) want else current | want;
    return .{ .after = after, .barrier = .{ .transition = .{ .before = current, .after = after } } };
}

// ---------------------------------------------------------------- tests

const t = std.testing;

test "each usage has one state, and only the writes are write states" {
    for (std.enums.values(state.Usage)) |u| try t.expectEqual(u.writes(), isWrite(bufferState(u)));
    for (std.enums.values(state.TextureUsage)) |u| {
        const st = textureState(u);
        try t.expectEqual(u.writes(), isWrite(st));
    }
    try t.expectEqual(present, textureState(.present));
    try t.expectEqual(common, present);
    try t.expectEqual(pixel_shader, bufferState(.storage_read_fragment));
    try t.expectEqual(non_pixel_shader, textureState(.sampled_compute));
}

test "a scope is in its write's state, else in the union of its reads'" {
    try t.expectEqual(render_target, scopeState(.initOne(.color_attachment)));
    try t.expectEqual(pixel_shader | non_pixel_shader | copy_source, scopeState(.initMany(&.{ .sampled_fragment, .sampled_compute, .copy_src })));
    try t.expectEqual(copy_dest, scopeState(.initMany(&.{ .copy_src, .copy_dst })));
    try t.expectEqual(common, scopeState(.empty));
}

fn changeOf(before: state.TextureState, usages: []const state.TextureUsage) state.TextureChange {
    const after = state.TextureUsages.initMany(usages);
    return .{ .before = before, .after = after, .native = scopeState(after), .parts = .empty };
}

test "a texture changes state with a transition, stays in a read state with nothing, and waits in UAV with a UAV barrier" {
    try t.expect(textureBarrier(null) == null);
    const acquired = state.TextureState.acquired_from_present;
    const to_rt = textureBarrier(changeOf(acquired, &.{.color_attachment})).?;
    try t.expectEqual(present, to_rt.transition.before);
    try t.expectEqual(render_target, to_rt.transition.after);
    const rt: state.TextureState = .{ .used = true, .native = render_target, .write = .color_attachment };
    try t.expectEqual(render_target, textureBarrier(changeOf(rt, &.{.present})).?.transition.before);
    // a first use in COMMON (no texture is in another state before its first use) and a second read in a read state need nothing
    try t.expect(textureBarrier(changeOf(.{}, &.{.present})) == null);
    const read: state.TextureState = .{ .used = true, .native = pixel_shader, .reads = .initOne(.sampled_fragment) };
    try t.expect(textureBarrier(changeOf(read, &.{.sampled_fragment})) == null);
    const uav: state.TextureState = .{ .used = true, .native = unordered_access, .write = .storage_write_compute };
    try t.expect(textureBarrier(changeOf(uav, &.{.storage_write_compute})).? == .uav);
    // A read-only storage read after a storage write moves the texture to a shader-resource state, as a sampled read does.
    const after_write = textureBarrier(changeOf(uav, &.{.storage_read_compute})).?;
    try t.expectEqual(unordered_access, after_write.transition.before);
    try t.expectEqual(non_pixel_shader, after_write.transition.after);
    // A read-only storage read and a sampled read share the state.
    try t.expectEqual(non_pixel_shader, scopeState(.initMany(&.{ .storage_read_compute, .sampled_compute })));
}

test "a buffer write moves it to the write's state, and a write in UAV again waits with a UAV barrier" {
    const first = bufferStep(common, .copy_dst);
    try t.expectEqual(copy_dest, first.after);
    try t.expectEqual(common, first.barrier.?.transition.before);
    try t.expect(bufferStep(copy_dest, .copy_dst).barrier == null);
    try t.expect(bufferStep(unordered_access, .storage_write_compute).barrier.? == .uav);
    const from_read = bufferStep(copy_source | vertex_and_constant, .storage_write_compute);
    try t.expectEqual(copy_source | vertex_and_constant, from_read.barrier.?.transition.before);
    try t.expectEqual(unordered_access, from_read.after);
}

test "a buffer read joins the read states it holds, and moves it from a write state or COMMON" {
    const joined = bufferStep(copy_source, .vertex);
    try t.expectEqual(copy_source | vertex_and_constant, joined.after);
    try t.expectEqual(copy_source, joined.barrier.?.transition.before);
    try t.expectEqual(copy_source | vertex_and_constant, joined.barrier.?.transition.after);
    const held = bufferStep(copy_source | vertex_and_constant, .uniform_compute);
    try t.expect(held.barrier == null);
    try t.expectEqual(copy_source | vertex_and_constant, held.after);
    const after_write = bufferStep(copy_dest, .copy_src);
    try t.expectEqual(copy_source, after_write.after);
    try t.expectEqual(copy_dest, after_write.barrier.?.transition.before);
    const from_common = bufferStep(common, .index);
    try t.expectEqual(index_buffer, from_common.after);
    try t.expectEqual(common, from_common.barrier.?.transition.before);
}

/// The barriers `textureBarriers` gave, for the tests.
const Collected = struct {
    subs: [32]u32 = undefined,
    barriers: [32]Barrier = undefined,
    n: usize = 0,

    fn add(self: *Collected, sub: u32, b: Barrier) void {
        self.subs[self.n] = sub;
        self.barriers[self.n] = b;
        self.n += 1;
    }
};

test "subresources are numbered mip first, then layer, then plane, and a range holds every plane of its mips and layers" {
    const shape: Shape = .{ .mips = 3, .layers = 4, .planes = 2 };
    try t.expectEqual(@as(u32, 24), shape.count());
    try t.expectEqual(@as(u32, 1 + 2 * 3 + 1 * 12), shape.index(1, 2, 1));
    const r: state.Range = .{ .mip = 1, .layer = 2, .layers = 2 };
    try t.expect(shape.contains(r, shape.index(1, 2, 0)));
    try t.expect(shape.contains(r, shape.index(1, 3, 1)));
    try t.expect(!shape.contains(r, shape.index(0, 2, 0)));
    try t.expect(!shape.contains(r, shape.index(1, 1, 1)));
}

test "a change with no subresources apart is one barrier on the whole texture" {
    var out: Collected = .{};
    textureBarriers(null, .{}, &out);
    try t.expectEqual(@as(usize, 0), out.n);
    textureBarriers(changeOf(.{}, &.{.copy_dst}), .{ .mips = 2 }, &out);
    try t.expectEqual(@as(usize, 1), out.n);
    try t.expectEqual(all_subresources, out.subs[0]);
    try t.expectEqual(copy_dest, out.barriers[0].transition.after);
}

test "a copy within one texture puts its source's subresources in COPY_SOURCE and the rest in COPY_DEST, and the next scope gathers them" {
    const shape: Shape = .{ .mips = 2, .layers = 2 };
    var ts: state.TextureState = .{};
    const both = state.TextureUsages.initMany(&.{ .copy_src, .copy_dst });
    const src: state.Range = .{ .mip = 0, .layer = 1, .layers = 1 };
    var out: Collected = .{};
    textureBarriers(ts.useScopeOn(both, scopeState(both), src), shape, &out);
    // From COMMON: the source subresource to COPY_SOURCE, the three others to COPY_DEST.
    try t.expectEqual(@as(usize, 4), out.n);
    for (out.subs[0..out.n], out.barriers[0..out.n]) |sub, b| {
        try t.expectEqual(common, b.transition.before);
        try t.expectEqual(if (sub == shape.index(0, 1, 0)) copy_source else copy_dest, b.transition.after);
    }
    // The same scope again: nothing moves.
    out.n = 0;
    textureBarriers(ts.useScopeOn(both, scopeState(both), src), shape, &out);
    try t.expectEqual(@as(usize, 0), out.n);
    // Another source: the old one goes to COPY_DEST, the new one to COPY_SOURCE.
    out.n = 0;
    textureBarriers(ts.useScopeOn(both, scopeState(both), .{ .mip = 1, .layer = 0, .layers = 1 }), shape, &out);
    try t.expectEqual(@as(usize, 2), out.n);
    try t.expectEqual(shape.index(1, 0, 0), out.subs[0]);
    try t.expectEqual(copy_source, out.barriers[0].transition.after);
    try t.expectEqual(shape.index(0, 1, 0), out.subs[1]);
    try t.expectEqual(copy_dest, out.barriers[1].transition.after);
    // A whole-texture read afterwards: every subresource ends in COPY_SOURCE, from where it was.
    out.n = 0;
    textureBarriers(ts.useScope(.initOne(.copy_src), copy_source), shape, &out);
    try t.expectEqual(@as(usize, 3), out.n);
    for (out.barriers[0..out.n]) |b| try t.expectEqual(copy_dest, b.transition.before);
}

test "a pass writing one plane of a depth-stencil subresource while sampling the other keeps each plane in its own state" {
    const shape: Shape = .{ .planes = 2 };
    const scope = state.TextureUsages.initMany(&.{ .depth_stencil_write, .sampled_fragment });
    for ([_]@import("../format.zig").Aspect{ .depth, .stencil }) |sampled| {
        var ts: state.TextureState = .{};
        var out: Collected = .{};
        textureBarriers(ts.useScopeOn(scope, scopeState(scope), .{ .mip = 0, .layer = 0, .layers = 1, .aspect = sampled }), shape, &out);
        try t.expectEqual(@as(usize, 2), out.n);
        for (out.subs[0..out.n], out.barriers[0..out.n]) |sub, b| {
            const read = sub == if (sampled == .depth) @as(u32, 0) else 1;
            try t.expectEqual(if (read) depth_read | pixel_shader else depth_write, b.transition.after);
        }
    }
    // A range of every aspect still holds both planes.
    try t.expect(shape.contains(.{ .mip = 0, .layer = 0, .layers = 1 }, 1));
    try t.expect(!shape.contains(.{ .mip = 0, .layer = 0, .layers = 1, .aspect = .depth }, 1));
}
