//! The fake drivers' hazard model, with its vocabulary taken out (`docs/design/d3d12-backend.md`, "The fake drivers").
//!
//! Every image subresource and every byte range of a buffer has a `Hz`: its last write, the barriers' second scopes that made that
//! write available and visible, and the reads since, with the stages they are ordered before. A use is a (stage, access) pair:
//! - A read, or a write, after a write needs a barrier whose first scope covers the write's stage and access (or one chained to
//!   such a barrier through its stages) and whose second scope covers the use's stage and access (read-after-write, write-after-write).
//! - A write after reads needs an execution dependency only: a barrier whose first scope covers each read's stage and whose second
//!   scope covers the write's stage (write-after-read). An access mask does not matter for it.
//! - A transition (a layout or state change) is a write in the barrier's own second scope; it needs the same dependencies on what
//!   came before, and what follows it must be inside that scope.
//! A barrier names the resources it covers: a global one all of them, a resource barrier its subresources or byte range. Barriers
//! of one call do not chain with each other. Queue submission order gives no dependency of its own.
//!
//! Stages and accesses are opaque bit masks. The caller expands them first (a barrier's first scope with the stages logically
//! before it, its second with those after; groups such as "all commands" into their members) and says which of a use's accesses
//! write: the kernel only intersects masks.
const std = @import("std");

/// A synchronisation scope: stages and the accesses made in them, as the caller's bit masks.
pub const Scope = struct { stage: u64 = 0, access: u64 = 0 };

/// A barrier's two scopes, expanded by the caller.
pub const BarScope = struct { src_stage: u64, src_access: u64, dst_stage: u64, dst_access: u64 };

/// A read since the last write, and the stages that a barrier has since ordered after it (directly or through a chain).
const ReadRec = struct { stage: u64, ordered: u64 = 0 };

/// How many scopes may make one write visible, and how many distinct stages may read it, before the model merges them.
const max_vis = 4;
const max_reads = 12;

/// The hazard record of one subresource or byte range.
pub const Hz = struct {
    /// The last write, `access == 0` when there is none.
    w: Scope = .{},
    /// The second scopes of the barriers that made `w` available. A use of the resource is visible when one covers it.
    vis: [max_vis]Scope = @splat(.{}),
    vis_n: u8 = 0,
    /// The reads since `w`, one per stage.
    reads: [max_reads]ReadRec = undefined,
    read_n: u8 = 0,
};

/// Whether the barrier's first scope covers the last write of `hz`, directly or through the second scope of an earlier barrier that
/// made it available (a chain: an execution dependency from that barrier's stages is all it takes).
fn coversWrite(hz: *const Hz, b: BarScope) bool {
    if (hz.w.access == 0) return true;
    if (hz.w.stage & ~b.src_stage == 0 and hz.w.access & ~b.src_access == 0) return true;
    for (hz.vis[0..hz.vis_n]) |v| if (v.stage & b.src_stage != 0) return true;
    return false;
}

/// Adds a scope to what made the write visible, dropping the ones it covers; past `max_vis` it widens the last one.
fn addVisible(hz: *Hz, s: Scope) void {
    var k: usize = 0;
    for (hz.vis[0..hz.vis_n]) |v| {
        if (s.stage & ~v.stage == 0 and s.access & ~v.access == 0) return; // already there
        if (v.stage & ~s.stage == 0 and v.access & ~s.access == 0) continue; // the new one covers it
        hz.vis[k] = v;
        k += 1;
    }
    hz.vis_n = @intCast(k);
    if (hz.vis_n == max_vis) {
        hz.vis[max_vis - 1].stage |= s.stage;
        hz.vis[max_vis - 1].access |= s.access;
        return;
    }
    hz.vis[hz.vis_n] = s;
    hz.vis_n += 1;
}

/// Applies the barrier `b` to `hz`, judged against `before` (the state at the start of the barrier call).
fn applyBarrier(hz: *Hz, before: *const Hz, b: BarScope) void {
    if (before.w.access != 0 and coversWrite(before, b)) addVisible(hz, .{ .stage = b.dst_stage, .access = b.dst_access });
    for (before.reads[0..before.read_n], hz.reads[0..before.read_n]) |r, *out| {
        if (b.src_stage & (r.stage | r.ordered) != 0) out.ordered |= b.dst_stage;
    }
}

/// Applies the barriers of one call that cover `hz`. Each is judged against the state before the call, so they do not chain.
pub fn applyBarriers(hz: *Hz, list: []const BarScope) void {
    const before = hz.*;
    for (list) |b| applyBarrier(hz, &before, b);
}

/// Records a use `u` of `hz` and says whether it is a hazard: a use that no barrier made the last write visible to, or a write that
/// some earlier read is not ordered before. `written` is the accesses of `u` that write (0 for a read); only they are made available
/// by a later barrier, so a use that also reads does not ask for more.
pub fn useHz(hz: *Hz, u: Scope, written: u64) bool {
    var hazard = false;
    if (hz.w.access != 0) {
        hazard = true;
        for (hz.vis[0..hz.vis_n]) |v| {
            if (u.stage & ~v.stage == 0 and u.access & ~v.access == 0) hazard = false;
        }
    }
    if (written != 0) {
        for (hz.reads[0..hz.read_n]) |r| {
            if (u.stage & ~r.ordered != 0) hazard = true;
        }
        hz.* = .{ .w = .{ .stage = u.stage, .access = written } };
        return hazard;
    }
    // A read: one record a stage; a later read in the same stage starts unordered again.
    var found = false;
    for (hz.reads[0..hz.read_n]) |*r| {
        if (r.stage == u.stage) {
            r.ordered = 0;
            found = true;
        }
    }
    if (!found) {
        if (hz.read_n == max_reads) @panic("fake: a resource read from more stages than the hazard model holds");
        hz.reads[hz.read_n] = .{ .stage = u.stage };
        hz.read_n += 1;
    }
    return hazard;
}

/// Applies a transition by the barrier `b` to `hz`: a write `write` (the caller's stage and access for it) that has to wait for
/// what came before, unless `from_undefined` (the old contents are discarded). A hazard when `b` does not cover the last write or a
/// read. What follows it has to be inside the second scope.
pub fn transitionHz(hz: *Hz, b: BarScope, write: Scope, from_undefined: bool) bool {
    var hazard = false;
    if (!from_undefined) {
        hazard = !coversWrite(hz, b);
        for (hz.reads[0..hz.read_n]) |r| {
            if (b.src_stage & (r.stage | r.ordered) == 0) hazard = true;
        }
    }
    hz.* = .{ .w = write };
    addVisible(hz, .{ .stage = b.dst_stage, .access = b.dst_access });
    return hazard;
}

/// A transition one barrier of a call makes of a subresource.
pub const Transition = struct { scope: BarScope, write: Scope, from_undefined: bool };

/// Applies one barrier call to a subresource: the barriers that cover it (`scopes`, the global ones and its own), or the transition
/// one of them makes, which replaces what the subresource held and leaves the others nothing to do. Says whether it is a hazard.
pub fn barrierSubresource(hz: *Hz, scopes: []const BarScope, transition: ?Transition) bool {
    if (transition) |tr| return transitionHz(hz, tr.scope, tr.write, tr.from_undefined);
    applyBarriers(hz, scopes);
    return false;
}

/// The index of plane `p` (0: color or depth, 1: stencil) of mip `m`, layer `l` among the hazard records of an image of `layers`
/// layers: two a subresource.
pub fn subresource(layers: u32, m: u32, l: u32, p: usize) usize {
    return (@as(usize, m) * layers + l) * 2 + p;
}

/// Records a use `u` (`written` as for `useHz`) of the planes `planes` of the subresources `mips` levels from `mip` and `count`
/// layers from `layer` of an image of `layers` layers whose records are `hz`, and says whether any is a hazard. Disjoint
/// subresources never conflict.
pub fn useSubresources(hz: []Hz, layers: u32, mip: u32, mips: u32, layer: u32, count: u32, planes: [2]bool, u: Scope, written: u64) bool {
    var hazard = false;
    var m = mip;
    while (m < mip + mips) : (m += 1) {
        var l = layer;
        while (l < layer + count) : (l += 1) {
            for (planes, 0..) |hit, p| {
                if (hit) hazard = useHz(&hz[subresource(layers, m, l, p)], u, written) or hazard;
            }
        }
    }
    return hazard;
}

/// A byte range of a buffer and its hazard record.
pub const Seg = struct { lo: u64, hi: u64, hz: Hz = .{} };

/// The byte ranges of a buffer used so far, allocated from `page_allocator`.
pub const Segments = std.ArrayList(Seg);

/// Splits the segments of `list` so that none crosses `at`.
fn splitAt(list: *Segments, at: u64) void {
    for (list.items) |*s| {
        if (s.lo < at and at < s.hi) {
            const tail: Seg = .{ .lo = at, .hi = s.hi, .hz = s.hz };
            s.hi = at;
            list.append(std.heap.page_allocator, tail) catch @panic("fake: out of memory");
            return;
        }
    }
}

/// Makes `list` cover `[lo, hi)` with segments that stay inside it.
fn coverRange(list: *Segments, lo: u64, hi: u64) void {
    splitAt(list, lo);
    splitAt(list, hi);
    var pos = lo;
    while (pos < hi) {
        var next = hi;
        var inside = false;
        for (list.items) |s| {
            if (s.lo <= pos and pos < s.hi) {
                pos = s.hi;
                inside = true;
                break;
            }
            if (s.lo > pos) next = @min(next, s.lo);
        }
        if (inside) continue;
        list.append(std.heap.page_allocator, .{ .lo = pos, .hi = next }) catch @panic("fake: out of memory");
        pos = next;
    }
}

/// Records a use `u` (`written` as for `useHz`) of bytes `[lo, hi)` of a buffer whose ranges are `list`, and says whether it is a
/// hazard for any of them.
pub fn useRange(list: *Segments, lo: u64, hi: u64, u: Scope, written: u64) bool {
    if (hi <= lo) return false;
    coverRange(list, lo, hi);
    var hazard = false;
    for (list.items) |*s| {
        if (s.lo >= lo and s.hi <= hi) hazard = useHz(&s.hz, u, written) or hazard;
    }
    return hazard;
}

/// A barrier of a call that names bytes `[lo, hi)` of the buffer.
pub const RangeBarrier = struct { lo: u64, hi: u64, scope: BarScope };

/// The most barriers of one call that cover one byte range.
const max_call_barriers = 32;

/// Applies one barrier call to the ranges of a buffer: each range takes the global barriers and those of `named` that hold it.
pub fn barrierRanges(list: *Segments, globals: []const BarScope, named: []const RangeBarrier) void {
    for (named) |nb| {
        splitAt(list, nb.lo);
        splitAt(list, nb.hi);
    }
    for (list.items) |*seg| {
        var scopes: [max_call_barriers]BarScope = undefined;
        var n: usize = 0;
        for (globals) |g| {
            scopes[n] = g;
            n += 1;
        }
        for (named) |nb| {
            if (seg.lo < nb.lo or seg.hi > nb.hi) continue;
            scopes[n] = nb.scope;
            n += 1;
        }
        applyBarriers(&seg.hz, scopes[0..n]);
    }
}

// ---------------------------------------------------------------- tests
//
// A toy vocabulary of two bits: stages `sa` and `sb`, accesses `ar` (reads) and `aw` (writes). The rules hold over any masks.

const t = std.testing;

const sa: u64 = 0b01;
const sb: u64 = 0b10;
const ar: u64 = 0b01;
const aw: u64 = 0b10;

fn wr(stage: u64) Scope {
    return .{ .stage = stage, .access = aw };
}

fn rd(stage: u64) Scope {
    return .{ .stage = stage, .access = ar };
}

fn bar(src_stage: u64, src_access: u64, dst_stage: u64, dst_access: u64) BarScope {
    return .{ .src_stage = src_stage, .src_access = src_access, .dst_stage = dst_stage, .dst_access = dst_access };
}

test "a use after a write needs a barrier whose first scope covers the write and whose second covers the use" {
    var hz: Hz = .{};
    try t.expect(!useHz(&hz, wr(sa), aw)); // the first use of a resource
    try t.expect(useHz(&hz, rd(sb), 0)); // no barrier

    hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    applyBarriers(&hz, &.{bar(sa, aw, sb, ar)});
    try t.expect(!useHz(&hz, rd(sb), 0));

    for ([_]BarScope{ bar(sb, aw, sb, ar), bar(sa, ar, sb, ar), bar(sa, aw, sa, ar), bar(sa, aw, sb, aw) }) |miss| {
        hz = .{};
        _ = useHz(&hz, wr(sa), aw);
        applyBarriers(&hz, &.{miss});
        try t.expect(useHz(&hz, rd(sb), 0));
    }

    // A write after a write is the same rule.
    hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    applyBarriers(&hz, &.{bar(sa, aw, sb, aw)});
    try t.expect(!useHz(&hz, wr(sb), aw));
}

test "a second barrier chains to the first through its stages, with no access named" {
    var hz: Hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    applyBarriers(&hz, &.{bar(sa, aw, sb, 0)});
    applyBarriers(&hz, &.{bar(sb, 0, sa, ar)});
    try t.expect(!useHz(&hz, rd(sa), 0));
}

test "the barriers of one call do not chain" {
    var hz: Hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    applyBarriers(&hz, &.{ bar(sb, 0, sa, ar), bar(sa, aw, sb, 0) });
    try t.expect(useHz(&hz, rd(sa), 0));
}

test "a write after reads needs an ordering and no memory dependency" {
    var hz: Hz = .{};
    _ = useHz(&hz, rd(sa), 0);
    try t.expect(useHz(&hz, wr(sb), aw));

    hz = .{};
    _ = useHz(&hz, rd(sa), 0);
    applyBarriers(&hz, &.{bar(sa, 0, sb, 0)});
    try t.expect(!useHz(&hz, wr(sb), aw));

    // A read in the same stage after the barrier starts unordered again.
    hz = .{};
    _ = useHz(&hz, rd(sa), 0);
    applyBarriers(&hz, &.{bar(sa, 0, sb, 0)});
    _ = useHz(&hz, rd(sa), 0);
    try t.expect(useHz(&hz, wr(sb), aw));

    // Reads need no barrier between them.
    hz = .{};
    _ = useHz(&hz, rd(sa), 0);
    try t.expect(!useHz(&hz, rd(sb), 0));
}

test "only the accesses a use writes are made available, so a read-write use asks no more of a later barrier" {
    var hz: Hz = .{};
    _ = useHz(&hz, .{ .stage = sa, .access = ar | aw }, aw);
    applyBarriers(&hz, &.{bar(sa, aw, sb, ar)});
    try t.expect(!useHz(&hz, rd(sb), 0));
}

test "a write made visible to more scopes than the model keeps is visible to the last ones' union" {
    var hz: Hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    // Five scopes none of which covers another.
    const scopes = [_]Scope{ .{ .stage = sa | sb, .access = 0 }, .{ .stage = 0, .access = ar | aw }, rd(sa), rd(sb), wr(sb) };
    for (scopes) |s| applyBarriers(&hz, &.{bar(sa, aw, s.stage, s.access)});
    try t.expectEqual(@as(u8, max_vis), hz.vis_n);
    try t.expect(!useHz(&hz, .{ .stage = sb, .access = ar | aw }, aw));
}

test "a transition waits for what came before unless the old contents are discarded, and what follows is in its second scope" {
    var hz: Hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    try t.expect(transitionHz(&hz, bar(sb, aw, sb, ar), wr(sb), false));

    hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    try t.expect(!transitionHz(&hz, bar(sa, aw, sb, ar), wr(sb), false));
    try t.expect(!useHz(&hz, rd(sb), 0));
    try t.expect(useHz(&hz, rd(sa), 0)); // outside the second scope

    hz = .{};
    _ = useHz(&hz, rd(sa), 0);
    try t.expect(transitionHz(&hz, bar(sb, 0, sb, ar), wr(sb), false));

    hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    try t.expect(!transitionHz(&hz, bar(sb, 0, sb, ar), wr(sb), true));
}

test "a transition in a barrier call replaces the subresource's other barriers" {
    var hz: Hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    try t.expect(!barrierSubresource(&hz, &.{bar(sa, aw, sa, ar)}, .{ .scope = bar(sa, aw, sb, ar), .write = wr(sb), .from_undefined = false }));
    try t.expect(useHz(&hz, rd(sa), 0));

    hz = .{};
    _ = useHz(&hz, wr(sa), aw);
    try t.expect(!barrierSubresource(&hz, &.{bar(sa, aw, sa, ar)}, null));
    try t.expect(!useHz(&hz, rd(sa), 0));
}

test "a barrier covers only the byte ranges it names" {
    var segs: Segments = .empty;
    defer segs.deinit(std.heap.page_allocator);
    try t.expect(!useRange(&segs, 0, 16, wr(sa), aw));
    barrierRanges(&segs, &.{}, &.{.{ .lo = 0, .hi = 8, .scope = bar(sa, aw, sb, ar) }});
    try t.expect(!useRange(&segs, 0, 8, rd(sb), 0));
    try t.expect(useRange(&segs, 8, 16, rd(sb), 0));

    // A global barrier covers every range; a range nothing touched has no hazard, and an empty one is no use.
    segs.clearRetainingCapacity();
    _ = useRange(&segs, 0, 16, wr(sa), aw);
    barrierRanges(&segs, &.{bar(sa, aw, sb, ar)}, &.{});
    try t.expect(!useRange(&segs, 4, 12, rd(sb), 0));
    try t.expect(!useRange(&segs, 16, 32, rd(sa), 0));
    try t.expect(!useRange(&segs, 8, 8, rd(sa), 0));
}

test "disjoint subresources never conflict, and a use reaches only the planes it names" {
    const layers = 2;
    var hz: [2 * layers * 2]Hz = @splat(.{});
    try t.expect(!useSubresources(&hz, layers, 0, 1, 0, 1, .{ true, false }, wr(sa), aw));
    try t.expect(!useSubresources(&hz, layers, 0, 1, 1, 1, .{ true, false }, wr(sa), aw)); // another layer
    try t.expect(!useSubresources(&hz, layers, 1, 1, 0, 2, .{ true, false }, wr(sa), aw)); // another mip
    try t.expect(!useSubresources(&hz, layers, 0, 1, 0, 1, .{ false, true }, rd(sb), 0)); // the other plane
    try t.expect(useSubresources(&hz, layers, 0, 2, 0, 1, .{ true, true }, rd(sb), 0));
    try t.expectEqual(@as(usize, 7), subresource(layers, 1, 1, 1));
}
