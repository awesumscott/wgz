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

// ---------------------------------------------------------------- textures

/// Ways a command uses a texture.
pub const TextureUsage = enum {
    copy_src,
    copy_dst,
    sampled_vertex,
    sampled_fragment,
    sampled_compute,
    storage_read_vertex,
    storage_read_fragment,
    storage_read_compute,
    storage_write_fragment,
    storage_write_compute,
    color_attachment,
    depth_stencil_write,
    depth_stencil_read,
    present,

    /// The stage and access of the use. `present` has neither: the presentation engine does its own synchronisation.
    pub fn access(self: TextureUsage) Access {
        const f = vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
        const k = vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
        const sampled = vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT;
        const read = vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT;
        const rw = read | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT;
        const tests = vc.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT | vc.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT;
        return switch (self) {
            .copy_src => .{ .stage = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .access = vc.VK_ACCESS_2_TRANSFER_READ_BIT },
            .copy_dst => .{ .stage = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT },
            .sampled_vertex => .{ .stage = vc.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT, .access = sampled },
            .sampled_fragment => .{ .stage = f, .access = sampled },
            .sampled_compute => .{ .stage = k, .access = sampled },
            .storage_read_vertex => .{ .stage = vc.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT, .access = read },
            .storage_read_fragment => .{ .stage = f, .access = read },
            .storage_read_compute => .{ .stage = k, .access = read },
            .storage_write_fragment => .{ .stage = f, .access = rw },
            .storage_write_compute => .{ .stage = k, .access = rw },
            .color_attachment => .{ .stage = vc.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT, .access = vc.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT | vc.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT },
            .depth_stencil_write => .{ .stage = tests, .access = vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT | vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT },
            .depth_stencil_read => .{ .stage = tests, .access = vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT },
            .present => .{},
        };
    }

    /// The layout the use wants (unless a scope forces `GENERAL`, see `TextureState.useScope`).
    pub fn layout(self: TextureUsage) vc.VkImageLayout {
        return switch (self) {
            .copy_src => vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .copy_dst => vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .sampled_vertex, .sampled_fragment, .sampled_compute => vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            .storage_read_vertex, .storage_read_fragment, .storage_read_compute, .storage_write_fragment, .storage_write_compute => vc.VK_IMAGE_LAYOUT_GENERAL,
            .color_attachment => vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .depth_stencil_write => vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
            .depth_stencil_read => vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL,
            .present => vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
        };
    }

    /// Whether the use is a sampled binding.
    pub fn isSampled(self: TextureUsage) bool {
        return switch (self) {
            .sampled_vertex, .sampled_fragment, .sampled_compute => true,
            else => false,
        };
    }

    /// Whether the use writes the texture.
    pub fn writes(self: TextureUsage) bool {
        return switch (self) {
            .copy_dst, .storage_write_fragment, .storage_write_compute, .color_attachment, .depth_stencil_write => true,
            else => false,
        };
    }
};

/// What a texture needs before a use: a layout transition (or, in one layout, only a memory dependency).
pub const ImageBarrier = struct {
    barrier: Barrier,
    old_layout: vc.VkImageLayout,
    new_layout: vc.VkImageLayout,
};

/// A set of texture usages, as one scope (a copy, a render pass) gathers them.
pub const TextureUsages = std.EnumSet(TextureUsage);

/// What happened to a texture so far, as far as barriers care. Textures are tracked whole: one layout, the last write, and the
/// reads since, made visible per usage within the current layout (a layout change makes none visible to later reads).
pub const TextureState = struct {
    used: bool = false,
    layout: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED,
    /// The last write, `access == 0` when there is none.
    write: Access = .{},
    /// The reads, in the current layout, that are already made visible to the last write.
    visible: TextureUsages = .empty,
    /// The stages that read since the last write or layout change.
    read_stages: u64 = 0,
    /// The layout sampled bindings of this texture are written with and its sampled uses want. `GENERAL` for a texture that can also
    /// be an attachment or a storage binding: the texture is tracked whole, so a scope that samples one mip while rendering to
    /// another is `GENERAL` for both, and a descriptor written with another layout would then be wrong.
    sampled_layout: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,

    /// Records a use of the texture in `layout` and returns the barrier it needs before it, if any.
    /// - A different layout (or the first use): wait for the last write and the reads since, and transition.
    /// - A write: wait for the last write and the reads since.
    /// - A read in the same layout: wait for the write, unless a barrier to this very usage already did.
    pub fn use(self: *TextureState, usage: TextureUsage, layout: vc.VkImageLayout) ?ImageBarrier {
        const next = usage.access();
        const changes = !self.used or self.layout != layout;
        const was_used = self.used;
        const old_layout = self.layout;
        self.used = true;
        self.layout = layout;
        if (usage.writes() or changes) {
            const b: ImageBarrier = .{
                .barrier = .{
                    .src_stage = if (was_used) self.write.stage | self.read_stages else 0,
                    .src_access = if (was_used) self.write.access else 0,
                    .dst_stage = next.stage,
                    .dst_access = next.access,
                },
                .old_layout = old_layout,
                .new_layout = layout,
            };
            if (usage.writes()) {
                self.write = next;
                self.visible = .empty;
                self.read_stages = 0;
            } else {
                // The earlier write is still the one later reads wait for; only this usage is covered by the barrier, and the
                // transition itself is ordered before this stage, which later reads in other stages chain on.
                self.write.stage |= next.stage;
                self.visible = .empty;
                self.visible.insert(usage);
                self.read_stages = next.stage;
            }
            return b;
        }
        self.read_stages |= next.stage;
        if (self.write.stage == 0 or self.visible.contains(usage)) return null;
        self.visible.insert(usage);
        return .{
            .barrier = .{ .src_stage = self.write.stage, .src_access = self.write.access, .dst_stage = next.stage, .dst_access = next.access },
            .old_layout = layout,
            .new_layout = layout,
        };
    }

    /// The layout a scope using the texture in `usages` needs: the layout they share, or `GENERAL` when they want different ones
    /// (the scope touches different subresources in conflicting ways, and the texture is tracked whole).
    pub fn scopeLayout(usages: TextureUsages) vc.VkImageLayout {
        return scopeLayoutWith(usages, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL);
    }

    /// `scopeLayout` for a texture whose sampled uses want `sampled` (see `sampled_layout`).
    pub fn scopeLayoutWith(usages: TextureUsages, sampled: vc.VkImageLayout) vc.VkImageLayout {
        var layout: ?vc.VkImageLayout = null;
        var it = usages.iterator();
        while (it.next()) |u| {
            const want = if (u.isSampled()) sampled else u.layout();
            if (layout) |l| {
                if (l != want) return vc.VK_IMAGE_LAYOUT_GENERAL;
            } else layout = want;
        }
        return layout orelse vc.VK_IMAGE_LAYOUT_UNDEFINED;
    }

    /// The layout a scope using this texture as `usages` needs.
    pub fn layoutOf(self: *const TextureState, usages: TextureUsages) vc.VkImageLayout {
        return scopeLayoutWith(usages, self.sampled_layout);
    }

    /// Records a scope that uses the texture as `usages` at once and returns the one barrier that covers it. The barrier is
    /// computed against the state before the scope, so the usages of one scope do not wait for each other.
    pub fn useScope(self: *TextureState, usages: TextureUsages) ?ImageBarrier {
        if (usages.count() == 0) return null;
        const layout = self.layoutOf(usages);
        const before = self.*;
        var merged: ?ImageBarrier = null;
        var it = usages.iterator();
        while (it.next()) |u| {
            var probe = before;
            if (probe.use(u, layout)) |b| {
                if (merged) |*m| {
                    m.barrier.src_stage |= b.barrier.src_stage;
                    m.barrier.src_access |= b.barrier.src_access;
                    m.barrier.dst_stage |= b.barrier.dst_stage;
                    m.barrier.dst_access |= b.barrier.dst_access;
                } else merged = b;
            }
            _ = self.use(u, layout);
        }
        return merged;
    }
};

// ---------------------------------------------------------------- barrier batches

/// Up to `capacity` barriers gathered for one command, folded into the arrays Vulkan wants: memory barriers for buffers and for
/// textures that only need a dependency in their current layout, image barriers for layout changes.
pub fn Batch(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        items: [capacity]vc.VkMemoryBarrier2 = undefined,
        len: u32 = 0,
        images: [capacity]vc.VkImageMemoryBarrier2 = undefined,
        image_len: u32 = 0,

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

        /// Adds a texture's barrier unless it is null: an image barrier for the whole of `image` (`aspect_mask`, every mip and
        /// layer) when the layout changes, else a memory barrier.
        pub fn addImage(self: *Self, b: ?ImageBarrier, image: vc.VkImage, aspect_mask: vc.VkImageAspectFlags) void {
            const ib = b orelse return;
            if (ib.old_layout == ib.new_layout) return self.add(ib.barrier);
            self.images[self.image_len] = .{
                .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
                .srcStageMask = ib.barrier.src_stage,
                .srcAccessMask = ib.barrier.src_access,
                .dstStageMask = ib.barrier.dst_stage,
                .dstAccessMask = ib.barrier.dst_access,
                .oldLayout = ib.old_layout,
                .newLayout = ib.new_layout,
                .srcQueueFamilyIndex = vc.VK_QUEUE_FAMILY_IGNORED,
                .dstQueueFamilyIndex = vc.VK_QUEUE_FAMILY_IGNORED,
                .image = image,
                .subresourceRange = .{ .aspectMask = aspect_mask, .baseMipLevel = 0, .levelCount = vc.VK_REMAINING_MIP_LEVELS, .baseArrayLayer = 0, .layerCount = vc.VK_REMAINING_ARRAY_LAYERS },
            };
            self.image_len += 1;
        }

        /// Whether there is nothing to emit.
        pub fn empty(self: *const Self) bool {
            return self.len == 0 and self.image_len == 0;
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

// ---------------------------------------------------------------- texture tests

const L = struct {
    const undefined_: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED;
    const src: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    const dst: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    const general: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_GENERAL;
    const color: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    const sampled: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
};

fn tex(s: *TextureState, u: TextureUsage) ?ImageBarrier {
    return s.use(u, u.layout());
}

test "the first use of a texture transitions it from UNDEFINED with nothing to wait for" {
    var s: TextureState = .{};
    const b = tex(&s, .copy_dst).?;
    try t.expectEqual(L.undefined_, b.old_layout);
    try t.expectEqual(L.dst, b.new_layout);
    try t.expectEqual(@as(u64, 0), b.barrier.src_stage);
    try t.expectEqual(@as(u64, 0), b.barrier.src_access);
    try t.expectEqual(TextureUsage.copy_dst.access().access, b.barrier.dst_access);
    try t.expectEqual(L.dst, s.layout);
}

test "a read after a write in another layout waits for the write and transitions" {
    var s: TextureState = .{};
    _ = tex(&s, .copy_dst);
    const b = tex(&s, .copy_src).?;
    try t.expectEqual(L.dst, b.old_layout);
    try t.expectEqual(L.src, b.new_layout);
    try t.expectEqual(TextureUsage.copy_dst.access().stage, b.barrier.src_stage);
    try t.expectEqual(TextureUsage.copy_dst.access().access, b.barrier.src_access);
    try t.expectEqual(TextureUsage.copy_src.access().stage, b.barrier.dst_stage);
}

test "reads in one layout need nothing once made visible, and each usage needs its own barrier" {
    var s: TextureState = .{};
    _ = tex(&s, .copy_dst);
    try t.expect(tex(&s, .copy_src) != null); // transition
    try t.expect(tex(&s, .copy_src) == null);
    // A second read usage in the same layout still waits for the write (and the transition) before it.
    const b = s.use(.sampled_fragment, L.src).?;
    try t.expectEqual(L.src, b.old_layout);
    try t.expectEqual(L.src, b.new_layout);
    try t.expectEqual(TextureUsage.copy_dst.access().access, b.barrier.src_access);
    try t.expect(s.use(.sampled_fragment, L.src) == null);
    try t.expect(tex(&s, .copy_src) == null);
}

test "a write in the same layout waits for the last write and the reads since" {
    var s: TextureState = .{};
    _ = tex(&s, .color_attachment);
    const ww = tex(&s, .color_attachment).?; // write after write
    try t.expectEqual(TextureUsage.color_attachment.access().access, ww.barrier.src_access);
    _ = s.use(.sampled_fragment, L.color);
    const b = s.use(.color_attachment, L.color).?;
    try t.expectEqual(L.color, b.old_layout);
    try t.expectEqual(L.color, b.new_layout);
    try t.expectEqual(TextureUsage.color_attachment.access().stage | TextureUsage.sampled_fragment.access().stage, b.barrier.src_stage);
    try t.expectEqual(TextureUsage.color_attachment.access().access, b.barrier.src_access);
    // the reads were consumed
    const r = s.use(.sampled_fragment, L.color).?;
    try t.expectEqual(TextureUsage.color_attachment.access().stage, r.barrier.src_stage);
}

test "a layout change after reads waits for them and drops what was visible" {
    var s: TextureState = .{};
    _ = tex(&s, .copy_dst);
    _ = tex(&s, .copy_src);
    const b = tex(&s, .color_attachment).?;
    try t.expectEqual(L.src, b.old_layout);
    try t.expectEqual(L.color, b.new_layout);
    try t.expectEqual(TextureUsage.copy_dst.access().stage | TextureUsage.copy_src.access().stage, b.barrier.src_stage);
    // reading it as a copy source again is a transition back, with the write before it to wait for
    const back = tex(&s, .copy_src).?;
    try t.expectEqual(L.color, back.old_layout);
    try t.expectEqual(TextureUsage.color_attachment.access().access, back.barrier.src_access);
}

test "a read-only first use and a read after a read in a new layout are transitions" {
    var s: TextureState = .{};
    const b = tex(&s, .sampled_compute).?;
    try t.expectEqual(L.undefined_, b.old_layout);
    try t.expectEqual(L.sampled, b.new_layout);
    // another stage reading in the same layout chains on the transition
    const second = s.use(.sampled_fragment, L.sampled).?;
    try t.expectEqual(TextureUsage.sampled_compute.access().stage, second.barrier.src_stage);
    try t.expectEqual(TextureUsage.sampled_fragment.access().stage, second.barrier.dst_stage);
    // and a different layout waits for both readers
    const c2 = tex(&s, .copy_src).?;
    try t.expectEqual(L.sampled, c2.old_layout);
    try t.expect(c2.barrier.src_stage & TextureUsage.sampled_compute.access().stage != 0);
    try t.expect(c2.barrier.src_stage & TextureUsage.sampled_fragment.access().stage != 0);
}

test "the usage table: a stage, access and layout for every use, and which ones write" {
    for (std.enums.values(TextureUsage)) |u| {
        const a = u.access();
        if (u == .present) {
            try t.expectEqual(@as(u64, 0), a.stage);
            try t.expectEqual(@as(u64, 0), a.access);
        } else try t.expect(a.stage != 0 and a.access != 0);
        const expect_write = u == .copy_dst or u == .storage_write_fragment or u == .storage_write_compute or u == .color_attachment or u == .depth_stencil_write;
        try t.expectEqual(expect_write, u.writes());
        try t.expect(u.layout() != vc.VK_IMAGE_LAYOUT_UNDEFINED);
    }
    try t.expectEqual(L.general, TextureUsage.storage_write_compute.layout());
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL), TextureUsage.depth_stencil_read.layout());
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR), TextureUsage.present.layout());
}

test "a scope that wants two layouts uses GENERAL, one that wants one keeps it" {
    try t.expectEqual(L.src, TextureState.scopeLayout(TextureUsages.initMany(&.{.copy_src})));
    try t.expectEqual(L.sampled, TextureState.scopeLayout(TextureUsages.initMany(&.{ .sampled_vertex, .sampled_compute })));
    try t.expectEqual(L.general, TextureState.scopeLayout(TextureUsages.initMany(&.{ .copy_src, .copy_dst })));
    try t.expectEqual(L.general, TextureState.scopeLayout(TextureUsages.initMany(&.{ .storage_read_compute, .storage_write_compute })));
    try t.expectEqual(L.undefined_, TextureState.scopeLayout(.empty));
}

test "a texture that is also an attachment or a storage binding samples in GENERAL, so a mixed scope agrees with its descriptors" {
    const general: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_GENERAL;
    const sampled = TextureUsages.initMany(&.{.sampled_fragment});
    try t.expectEqual(L.sampled, (TextureState{}).layoutOf(sampled));
    var s: TextureState = .{ .sampled_layout = general };
    try t.expectEqual(general, s.layoutOf(sampled));
    // Sampling one mip while rendering to another: one layout for both.
    try t.expectEqual(general, s.layoutOf(TextureUsages.initMany(&.{ .sampled_fragment, .color_attachment })));
    try t.expectEqual(L.color, s.layoutOf(TextureUsages.initMany(&.{.color_attachment})));
    // The first sampled use transitions to GENERAL, and a later one in the same layout needs no transition.
    const first = s.useScope(sampled).?;
    try t.expectEqual(general, first.new_layout);
    try t.expectEqual(general, s.layout);
    try t.expectEqual(@as(?ImageBarrier, null), s.useScope(sampled));
    try t.expect(TextureUsage.sampled_compute.isSampled() and !TextureUsage.storage_read_compute.isSampled());
}

test "a scope of source and destination on one texture transitions it once, to GENERAL, without waiting for itself" {
    var s: TextureState = .{};
    _ = tex(&s, .copy_dst); // zero-init
    const b = s.useScope(TextureUsages.initMany(&.{ .copy_src, .copy_dst })).?;
    try t.expectEqual(L.dst, b.old_layout);
    try t.expectEqual(L.general, b.new_layout);
    try t.expectEqual(TextureUsage.copy_dst.access().access, b.barrier.src_access);
    try t.expectEqual(TextureUsage.copy_src.access().access | TextureUsage.copy_dst.access().access, b.barrier.dst_access);
    try t.expectEqual(L.general, s.layout);
    // The next scope in GENERAL waits for the write of the last one.
    const next = s.useScope(TextureUsages.initMany(&.{ .copy_src, .copy_dst })).?;
    try t.expectEqual(L.general, next.old_layout);
    try t.expectEqual(L.general, next.new_layout);
    try t.expect(next.barrier.src_access & TextureUsage.copy_dst.access().access != 0);
    try t.expect(s.useScope(.empty) == null);
}

test "a scope of one usage is that usage's barrier" {
    var a: TextureState = .{};
    var b: TextureState = .{};
    _ = tex(&a, .copy_dst);
    _ = tex(&b, .copy_dst);
    try t.expectEqual(tex(&a, .color_attachment), b.useScope(TextureUsages.initMany(&.{.color_attachment})));
    try t.expectEqual(tex(&a, .color_attachment), b.useScope(TextureUsages.initMany(&.{.color_attachment})));
}

test "image barriers cover the whole image; a dependency in one layout is a memory barrier" {
    var batch: Batch(2) = .{};
    try t.expect(batch.empty());
    batch.addImage(null, null, 0);
    try t.expect(batch.empty());
    var image: u8 = 0;
    const handle: vc.VkImage = @ptrCast(&image);
    const move: ImageBarrier = .{ .barrier = .{ .src_stage = 1, .src_access = 2, .dst_stage = 3, .dst_access = 4 }, .old_layout = L.dst, .new_layout = L.src };
    batch.addImage(move, handle, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    try t.expectEqual(@as(u32, 0), batch.len);
    try t.expectEqual(@as(u32, 1), batch.image_len);
    try t.expect(!batch.empty());
    const ib = batch.images[0];
    try t.expectEqual(L.dst, ib.oldLayout);
    try t.expectEqual(L.src, ib.newLayout);
    try t.expectEqual(@as(u64, 3), ib.dstStageMask);
    try t.expect(ib.image == handle);
    try t.expectEqual(@as(u32, vc.VK_REMAINING_MIP_LEVELS), ib.subresourceRange.levelCount);
    try t.expectEqual(@as(u32, vc.VK_REMAINING_ARRAY_LAYERS), ib.subresourceRange.layerCount);
    try t.expectEqual(@as(u32, vc.VK_QUEUE_FAMILY_IGNORED), ib.srcQueueFamilyIndex);
    var same = move;
    same.new_layout = same.old_layout;
    batch.addImage(same, handle, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    try t.expectEqual(@as(u32, 1), batch.len);
    try t.expectEqual(@as(u32, 1), batch.image_len);
    try t.expectEqual(@as(u64, 4), batch.items[0].dstAccessMask);
}
