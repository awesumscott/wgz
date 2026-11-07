//! Usage tracking and barrier computation, pure (`docs/design/vulkan-backend.md`, "Synchronization"). A buffer is tracked whole:
//! the last write (stage, access) and the stages that have read it since. `BufferState.use` says which barrier a new use needs
//! and records it; the translator folds the answers of one command into a `vkCmdPipelineBarrier2`.
const std = @import("std");
const vk = @import("vk.zig");

const vc = vk.c;

/// A pipeline stage mask and the accesses made in it (`VkPipelineStageFlags2`, `VkAccessFlags2`).
pub const Access = struct {
    stage: u64 = 0,
    access: u64 = 0,
};

/// A global memory barrier: `src` writes (and reads, for an execution dependency) before `dst` uses.
pub const Barrier = struct {
    src_stage: u64,
    src_access: u64,
    dst_stage: u64,
    dst_access: u64,
};

/// Ways a command uses a buffer.
pub const Usage = enum {
    copy_src,
    copy_dst,
    vertex,
    index,
    indirect,
    uniform_vertex,
    uniform_fragment,
    uniform_compute,
    storage_read_vertex,
    storage_read_fragment,
    storage_read_compute,
    storage_write_fragment,
    storage_write_compute,

    /// The stage and access of the use.
    pub fn access(self: Usage) Access {
        const s = vc.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT;
        const f = vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
        const k = vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
        const uniform = vc.VK_ACCESS_2_UNIFORM_READ_BIT;
        const read = vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT;
        const rw = read | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT;
        return switch (self) {
            .copy_src => .{ .stage = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .access = vc.VK_ACCESS_2_TRANSFER_READ_BIT },
            .copy_dst => .{ .stage = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT },
            .vertex => .{ .stage = vc.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT, .access = vc.VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT },
            .index => .{ .stage = vc.VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT, .access = vc.VK_ACCESS_2_INDEX_READ_BIT },
            .indirect => .{ .stage = vc.VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT, .access = vc.VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT },
            .uniform_vertex => .{ .stage = s, .access = uniform },
            .uniform_fragment => .{ .stage = f, .access = uniform },
            .uniform_compute => .{ .stage = k, .access = uniform },
            .storage_read_vertex => .{ .stage = s, .access = read },
            .storage_read_fragment => .{ .stage = f, .access = read },
            .storage_read_compute => .{ .stage = k, .access = read },
            .storage_write_fragment => .{ .stage = f, .access = rw },
            .storage_write_compute => .{ .stage = k, .access = rw },
        };
    }

    /// Whether the use writes the buffer.
    pub fn writes(self: Usage) bool {
        return self.access().access & (vc.VK_ACCESS_2_TRANSFER_WRITE_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT) != 0;
    }
};

/// What happened to a buffer so far, as far as barriers care.
pub const BufferState = struct {
    /// Whether anything used the buffer yet; the first use needs no barrier.
    used: bool = false,
    /// The last write, `access == 0` when there is none.
    write: Access = .{},
    /// The uses that read the buffer after the last write and are made visible to it already. Per use, not per stage and access:
    /// a barrier to (vertex, uniform) and one to (fragment, storage read) do not cover (fragment, uniform).
    visible: std.EnumSet(Usage) = .empty,
    /// The stages that read since the last write, whether or not they needed a barrier (they must finish before the next write).
    read_stages: u64 = 0,

    /// Records a use of the buffer and returns the barrier it needs before it, if any.
    /// - Read after write: wait for the write, unless a barrier to this stage and access already did.
    /// - Write after anything: wait for the last write and the reads since.
    /// - Read after read: nothing.
    pub fn use(self: *BufferState, usage: Usage) ?Barrier {
        const next = usage.access();
        defer self.used = true;
        if (usage.writes()) {
            const barrier: ?Barrier = if (self.used) .{
                .src_stage = self.write.stage | self.read_stages,
                .src_access = self.write.access,
                .dst_stage = next.stage,
                .dst_access = next.access,
            } else null;
            self.write = next;
            self.visible = .empty;
            self.read_stages = 0;
            return barrier;
        }
        self.read_stages |= next.stage;
        if (self.write.access == 0) return null;
        if (self.visible.contains(usage)) return null;
        self.visible.insert(usage);
        return .{ .src_stage = self.write.stage, .src_access = self.write.access, .dst_stage = next.stage, .dst_access = next.access };
    }
};

/// Up to `capacity` barriers gathered for one command, folded into the arrays Vulkan wants.
pub fn Batch(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        items: [capacity]vc.VkMemoryBarrier2 = undefined,
        len: u32 = 0,

        /// Adds `b` unless it is null.
        pub fn add(self: *Self, b: ?Barrier) void {
            const barrier = b orelse return;
            self.items[self.len] = .{
                .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2,
                .srcStageMask = barrier.src_stage,
                .srcAccessMask = barrier.src_access,
                .dstStageMask = barrier.dst_stage,
                .dstAccessMask = barrier.dst_access,
            };
            self.len += 1;
        }
    };
}

// ---------------------------------------------------------------- tests

const t = std.testing;

fn expectBarrier(expected: ?Barrier, actual: ?Barrier) !void {
    try t.expectEqual(expected, actual);
}

test "the first use of a buffer needs no barrier, read or write" {
    var a: BufferState = .{};
    try expectBarrier(null, a.use(.copy_dst));
    var b: BufferState = .{};
    try expectBarrier(null, b.use(.copy_src));
}

test "a read after a write waits for the write" {
    var s: BufferState = .{};
    _ = s.use(.copy_dst);
    const b = s.use(.copy_src).?;
    try t.expectEqual(Usage.copy_dst.access().stage, b.src_stage);
    try t.expectEqual(Usage.copy_dst.access().access, b.src_access);
    try t.expectEqual(Usage.copy_src.access().stage, b.dst_stage);
    try t.expectEqual(Usage.copy_src.access().access, b.dst_access);
}

test "reads after reads need nothing, and a read already made visible is not barriered again" {
    var s: BufferState = .{};
    _ = s.use(.copy_dst);
    try t.expect(s.use(.copy_src) != null);
    try expectBarrier(null, s.use(.copy_src));
    // a different stage still needs its own barrier from the write
    const b = s.use(.vertex).?;
    try t.expectEqual(Usage.copy_dst.access().stage, b.src_stage);
    try t.expectEqual(Usage.vertex.access().stage, b.dst_stage);
    try expectBarrier(null, s.use(.vertex));
    try expectBarrier(null, s.use(.copy_src));
}

test "visibility is per usage: a barrier to one stage and access does not cover another combination" {
    var s: BufferState = .{};
    _ = s.use(.copy_dst);
    try t.expect(s.use(.uniform_vertex) != null);
    try t.expect(s.use(.storage_read_fragment) != null);
    // (fragment, uniform) was never made visible, though vertex-uniform and fragment-storage each were
    const b = s.use(.uniform_fragment).?;
    try t.expectEqual(Usage.uniform_fragment.access().stage, b.dst_stage);
    try expectBarrier(null, s.use(.uniform_fragment));
    try expectBarrier(null, s.use(.uniform_vertex));
}

test "reads of a never-written buffer need no barrier" {
    var s: BufferState = .{};
    try expectBarrier(null, s.use(.uniform_vertex));
    try expectBarrier(null, s.use(.vertex));
    try expectBarrier(null, s.use(.index));
}

test "a write after reads waits for the reads and the write before them" {
    var s: BufferState = .{};
    _ = s.use(.storage_write_compute);
    _ = s.use(.copy_src);
    _ = s.use(.vertex);
    const b = s.use(.storage_write_compute).?;
    const w = Usage.storage_write_compute.access();
    try t.expectEqual(w.stage | Usage.copy_src.access().stage | Usage.vertex.access().stage, b.src_stage);
    try t.expectEqual(w.access, b.src_access);
    try t.expectEqual(w.stage, b.dst_stage);
    try t.expectEqual(w.access, b.dst_access);
    // the reads were consumed: a read now waits for the new write only
    const r = s.use(.copy_src).?;
    try t.expectEqual(w.stage, r.src_stage);
}

test "a write after a write waits for it" {
    var s: BufferState = .{};
    _ = s.use(.copy_dst);
    const b = s.use(.copy_dst).?;
    try t.expectEqual(Usage.copy_dst.access().stage, b.src_stage);
    try t.expectEqual(Usage.copy_dst.access().access, b.src_access);
}

test "a write after reads only is an execution dependency" {
    var s: BufferState = .{};
    _ = s.use(.copy_src);
    const b = s.use(.copy_dst).?;
    try t.expectEqual(Usage.copy_src.access().stage, b.src_stage);
    try t.expectEqual(@as(u64, 0), b.src_access);
    try t.expectEqual(Usage.copy_dst.access().access, b.dst_access);
}

test "the usage table: which uses write, and a stage and access for every one" {
    for (std.enums.values(Usage)) |u| {
        const a = u.access();
        try t.expect(a.stage != 0 and a.access != 0);
        const expect_write = u == .copy_dst or u == .storage_write_fragment or u == .storage_write_compute;
        try t.expectEqual(expect_write, u.writes());
    }
    try t.expectEqual(vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT, Usage.storage_read_compute.access().stage);
    try t.expectEqual(vc.VK_ACCESS_2_UNIFORM_READ_BIT, Usage.uniform_fragment.access().access);
}

test "a batch keeps the barriers it is given and skips nulls" {
    var batch: Batch(2) = .{};
    batch.add(null);
    try t.expectEqual(@as(u32, 0), batch.len);
    batch.add(.{ .src_stage = 1, .src_access = 2, .dst_stage = 3, .dst_access = 4 });
    batch.add(.{ .src_stage = 5, .src_access = 6, .dst_stage = 7, .dst_access = 8 });
    try t.expectEqual(@as(u32, 2), batch.len);
    try t.expectEqual(@as(u64, 7), batch.items[1].dstStageMask);
    try t.expectEqual(@as(u64, 2), batch.items[0].srcAccessMask);
}
