//! Barrier encoding for Vulkan's `synchronization2` (`docs/design/d3d12-backend.md`, "State tracking and barrier encoding"): the
//! stage, access and layout of each `state.zig` usage, and the `VkMemoryBarrier2` and `VkImageMemoryBarrier2` a `Change` needs.
//! Pure. A buffer waits for its last write (and, before a write, the reads since); a texture's layout is a function of its scope's
//! usages, and a move to another layout waits like a write. A first use of a buffer, a read of a never-written one and a read
//! already made visible emit nothing. The Vulkan 1.1 path encodes the same barriers in the first synchronization API (`toSync1`).
const std = @import("std");
const vk = @import("../vk.zig");
const state = @import("../state.zig");

const vc = vk.c;
const Usage = state.Usage;
const TextureUsage = state.TextureUsage;
const TextureUsages = state.TextureUsages;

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

/// What a texture needs before a use: a layout transition (or, in one layout, only a memory dependency).
pub const ImageBarrier = struct {
    barrier: Barrier,
    old_layout: vc.VkImageLayout,
    new_layout: vc.VkImageLayout,
};

/// The stage and access of a buffer use.
pub fn bufferAccess(u: Usage) Access {
    const s = vc.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT;
    const f = vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
    const k = vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
    const uniform = vc.VK_ACCESS_2_UNIFORM_READ_BIT;
    const read = vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT;
    const rw = read | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT;
    return switch (u) {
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

/// The stage and access of a texture use. `present` has neither: the presentation engine does its own synchronisation.
pub fn textureAccess(u: TextureUsage) Access {
    const f = vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
    const k = vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
    const sampled = vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT;
    const read = vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT;
    const rw = read | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT;
    const tests = vc.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT | vc.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT;
    return switch (u) {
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

/// The layout a texture use wants (a scope may want `GENERAL` instead, see `scopeLayout`).
pub fn textureLayout(u: TextureUsage) vc.VkImageLayout {
    return switch (u) {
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

/// The layout a scope using a texture as `usages` needs, for a texture whose sampled uses want `sampled` (`GENERAL` for one that
/// can also be an attachment or a storage binding, so that its descriptors agree with a scope that mixes those): the layout they
/// share, or `GENERAL` when they want different ones (the scope's parts are on different subresources, and the texture is tracked
/// whole). `UNDEFINED` for no usage.
pub fn scopeLayout(usages: TextureUsages, sampled: vc.VkImageLayout) vc.VkImageLayout {
    var layout: ?vc.VkImageLayout = null;
    var it = usages.iterator();
    while (it.next()) |u| {
        const want = if (u.isSampled()) sampled else textureLayout(u);
        if (layout) |l| {
            if (l != want) return vc.VK_IMAGE_LAYOUT_GENERAL;
        } else layout = want;
    }
    return layout orelse vc.VK_IMAGE_LAYOUT_UNDEFINED;
}

/// The barrier a buffer change needs: a write waits for the last write and the reads since (nothing before a first use), a read
/// waits for the last write (nothing when there is none).
pub fn bufferBarrier(change: ?state.BufferChange) ?Barrier {
    const ch = change orelse return null;
    const next = bufferAccess(ch.after);
    const write: Access = if (ch.before.write) |w| bufferAccess(w) else .{};
    if (ch.after.writes()) {
        if (!ch.before.used()) return null;
        return .{ .src_stage = write.stage | readStages(ch.before.reads), .src_access = write.access, .dst_stage = next.stage, .dst_access = next.access };
    }
    if (ch.before.write == null) return null;
    return .{ .src_stage = write.stage, .src_access = write.access, .dst_stage = next.stage, .dst_access = next.access };
}

fn readStages(reads: state.Usages) u64 {
    var stages: u64 = 0;
    var it = reads.iterator();
    while (it.next()) |u| stages |= bufferAccess(u).stage;
    return stages;
}

/// What a texture's later uses wait for as its write: the last write, the reads that moved it to another layout since (the
/// transitions are ordered before them), and the acquire, which `ALL_COMMANDS` is where its semaphore is waited on.
fn chainOf(before: state.TextureState) Access {
    var a: Access = if (before.write) |w| textureAccess(w) else .{};
    var it = before.chained.iterator();
    while (it.next()) |u| a.stage |= textureAccess(u).stage;
    if (before.acquired) a.stage |= vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT;
    return a;
}

/// The barrier one usage of a scope needs against the state before the scope, in the scope's layout `layout`.
fn usageBarrier(before: state.TextureState, u: TextureUsage, layout: vc.VkImageLayout) ?ImageBarrier {
    const next = textureAccess(u);
    const chain = chainOf(before);
    if (u.writes() or !before.used or before.native != layout) {
        var reads: u64 = 0;
        var it = before.reads.iterator();
        while (it.next()) |r| reads |= textureAccess(r).stage;
        return .{
            .barrier = .{
                .src_stage = if (before.used) chain.stage | reads else 0,
                .src_access = if (before.used) chain.access else 0,
                .dst_stage = next.stage,
                .dst_access = next.access,
            },
            .old_layout = before.native,
            .new_layout = layout,
        };
    }
    if (chain.stage == 0 or before.reads.contains(u)) return null;
    return .{
        .barrier = .{ .src_stage = chain.stage, .src_access = chain.access, .dst_stage = next.stage, .dst_access = next.access },
        .old_layout = layout,
        .new_layout = layout,
    };
}

/// The one barrier that covers a texture change, its layout being `change.native`:
/// - a move to another layout (or the first use): wait for the write chain and the reads since, and transition;
/// - a write: wait for the write chain and the reads since;
/// - a read in the same layout: wait for the write chain, unless the read was made visible already.
/// Each usage of the scope is judged against the state before it, and their barriers are merged.
pub fn imageBarrier(change: ?state.TextureChange) ?ImageBarrier {
    const ch = change orelse return null;
    var merged: ?ImageBarrier = null;
    var it = ch.after.iterator();
    while (it.next()) |u| {
        const b = usageBarrier(ch.before, u, ch.native) orelse continue;
        if (merged) |*m| {
            m.barrier = mergeBarrier(m.barrier, b.barrier);
        } else merged = b;
    }
    return merged;
}

/// The barrier that does what both `a` and `b` do.
pub fn mergeBarrier(a: ?Barrier, b: Barrier) Barrier {
    const x = a orelse return b;
    return .{
        .src_stage = x.src_stage | b.src_stage,
        .src_access = x.src_access | b.src_access,
        .dst_stage = x.dst_stage | b.dst_stage,
        .dst_access = x.dst_access | b.dst_access,
    };
}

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

// ---------------------------------------------------------------- the first synchronization API

/// Each `synchronization2` stage the functions above give, and its Vulkan 1.0 stage (`VkPipelineStageFlags`), for the 1.1 path's
/// `vkCmdPipelineBarrier` (`docs/design/android.md`, G4). The index and vertex attribute inputs are one stage there.
const stage_table = [_]struct { u64, vc.VkPipelineStageFlags }{
    .{ vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, vc.VK_PIPELINE_STAGE_TRANSFER_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT, vc.VK_PIPELINE_STAGE_VERTEX_INPUT_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT, vc.VK_PIPELINE_STAGE_VERTEX_INPUT_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT, vc.VK_PIPELINE_STAGE_DRAW_INDIRECT_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT, vc.VK_PIPELINE_STAGE_VERTEX_SHADER_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT, vc.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT, vc.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT, vc.VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT, vc.VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT, vc.VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, vc.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT },
    .{ vc.VK_PIPELINE_STAGE_2_HOST_BIT, vc.VK_PIPELINE_STAGE_HOST_BIT },
};

/// Each `synchronization2` access the functions above give, and its Vulkan 1.0 access (`VkAccessFlags`): sampled and storage
/// reads are shader reads there, storage writes shader writes.
const access_table = [_]struct { u64, vc.VkAccessFlags }{
    .{ vc.VK_ACCESS_2_TRANSFER_READ_BIT, vc.VK_ACCESS_TRANSFER_READ_BIT },
    .{ vc.VK_ACCESS_2_TRANSFER_WRITE_BIT, vc.VK_ACCESS_TRANSFER_WRITE_BIT },
    .{ vc.VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT, vc.VK_ACCESS_VERTEX_ATTRIBUTE_READ_BIT },
    .{ vc.VK_ACCESS_2_INDEX_READ_BIT, vc.VK_ACCESS_INDEX_READ_BIT },
    .{ vc.VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT, vc.VK_ACCESS_INDIRECT_COMMAND_READ_BIT },
    .{ vc.VK_ACCESS_2_UNIFORM_READ_BIT, vc.VK_ACCESS_UNIFORM_READ_BIT },
    .{ vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT, vc.VK_ACCESS_SHADER_READ_BIT },
    .{ vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT, vc.VK_ACCESS_SHADER_READ_BIT },
    .{ vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT, vc.VK_ACCESS_SHADER_WRITE_BIT },
    .{ vc.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT, vc.VK_ACCESS_COLOR_ATTACHMENT_READ_BIT },
    .{ vc.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT, vc.VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT },
    .{ vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT, vc.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT },
    .{ vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT, vc.VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT },
    .{ vc.VK_ACCESS_2_HOST_READ_BIT, vc.VK_ACCESS_HOST_READ_BIT },
    .{ vc.VK_ACCESS_2_MEMORY_READ_BIT, vc.VK_ACCESS_MEMORY_READ_BIT },
    .{ vc.VK_ACCESS_2_MEMORY_WRITE_BIT, vc.VK_ACCESS_MEMORY_WRITE_BIT },
};

fn translate(comptime T: type, table: anytype, mask: u64) T {
    var out: T = 0;
    for (table) |e| {
        if (mask & e[0] != 0) out |= e[1];
    }
    return out;
}

/// The Vulkan 1.0 stages of the `synchronization2` stages `mask`.
pub fn stages1(mask: u64) vc.VkPipelineStageFlags {
    return translate(vc.VkPipelineStageFlags, stage_table, mask);
}

/// The Vulkan 1.0 accesses of the `synchronization2` accesses `mask`.
pub fn accesses1(mask: u64) vc.VkAccessFlags {
    return translate(vc.VkAccessFlags, access_table, mask);
}

/// A batch as one `vkCmdPipelineBarrier` takes it: the barriers with their accesses, and one pair of stage masks for all of them,
/// each the union of theirs (a dependency at least as wide as each barrier's). An empty first scope is `TOP_OF_PIPE` and an empty
/// second `BOTTOM_OF_PIPE`, which wait for and hold back nothing.
pub fn Sync1(comptime capacity: usize) type {
    return struct {
        memory: [capacity]vc.VkMemoryBarrier = undefined,
        images: [capacity]vc.VkImageMemoryBarrier = undefined,
        src_stage: vc.VkPipelineStageFlags = 0,
        dst_stage: vc.VkPipelineStageFlags = 0,
    };
}

/// The Vulkan 1.0 form of `batch` (a `Batch(capacity)`), whose `len` and `image_len` barriers it has.
pub fn toSync1(comptime capacity: usize, batch: *const Batch(capacity)) Sync1(capacity) {
    var out: Sync1(capacity) = .{};
    var src: u64 = 0;
    var dst: u64 = 0;
    for (batch.items[0..batch.len], out.memory[0..batch.len]) |b, *o| {
        o.* = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = accesses1(b.srcAccessMask), .dstAccessMask = accesses1(b.dstAccessMask) };
        src |= b.srcStageMask;
        dst |= b.dstStageMask;
    }
    for (batch.images[0..batch.image_len], out.images[0..batch.image_len]) |b, *o| {
        o.* = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .srcAccessMask = accesses1(b.srcAccessMask),
            .dstAccessMask = accesses1(b.dstAccessMask),
            .oldLayout = b.oldLayout,
            .newLayout = b.newLayout,
            .srcQueueFamilyIndex = b.srcQueueFamilyIndex,
            .dstQueueFamilyIndex = b.dstQueueFamilyIndex,
            .image = b.image,
            .subresourceRange = b.subresourceRange,
        };
        src |= b.srcStageMask;
        dst |= b.dstStageMask;
    }
    out.src_stage = if (src == 0) vc.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT else stages1(src);
    out.dst_stage = if (dst == 0) vc.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT else stages1(dst);
    return out;
}

test "every stage and access the usage tables give has a Vulkan 1.0 one, and they keep their meaning" {
    var stages: u64 = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT | vc.VK_PIPELINE_STAGE_2_HOST_BIT;
    var accesses: u64 = vc.VK_ACCESS_2_MEMORY_WRITE_BIT | vc.VK_ACCESS_2_HOST_READ_BIT | vc.VK_ACCESS_2_MEMORY_READ_BIT;
    for (std.enums.values(Usage)) |u| {
        stages |= bufferAccess(u).stage;
        accesses |= bufferAccess(u).access;
    }
    for (std.enums.values(TextureUsage)) |u| {
        stages |= textureAccess(u).stage;
        accesses |= textureAccess(u).access;
    }
    // Each bit maps to something, so no barrier loses a stage or access.
    var bit: u64 = 1;
    while (bit != 0) : (bit <<= 1) {
        if (stages & bit != 0) try t.expect(stages1(bit) != 0);
        if (accesses & bit != 0) try t.expect(accesses1(bit) != 0);
    }
    try t.expectEqual(@as(vc.VkPipelineStageFlags, vc.VK_PIPELINE_STAGE_VERTEX_INPUT_BIT), stages1(vc.VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT | vc.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT));
    try t.expectEqual(@as(vc.VkAccessFlags, vc.VK_ACCESS_SHADER_READ_BIT | vc.VK_ACCESS_SHADER_WRITE_BIT), accesses1(textureAccess(.storage_write_compute).access));
    try t.expectEqual(@as(vc.VkAccessFlags, vc.VK_ACCESS_SHADER_READ_BIT), accesses1(textureAccess(.sampled_fragment).access));
    try t.expectEqual(@as(vc.VkPipelineStageFlags, 0), stages1(0));
}

test "a batch in the first synchronization API: its barriers' accesses, one stage mask pair that covers them all, and empty scopes at the pipe's ends" {
    var b: Batch(4) = .{};
    b.add(bufferBarrier(.{ .before = .{ .write = .copy_dst }, .after = .vertex }));
    b.addImage(.{ .barrier = .{ .src_stage = 0, .src_access = 0, .dst_stage = textureAccess(.sampled_fragment).stage, .dst_access = textureAccess(.sampled_fragment).access }, .old_layout = vc.VK_IMAGE_LAYOUT_UNDEFINED, .new_layout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL }, @ptrFromInt(0x40), vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const s = toSync1(4, &b);
    try t.expectEqual(@as(vc.VkPipelineStageFlags, vc.VK_PIPELINE_STAGE_TRANSFER_BIT), s.src_stage);
    try t.expectEqual(@as(vc.VkPipelineStageFlags, vc.VK_PIPELINE_STAGE_VERTEX_INPUT_BIT | vc.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT), s.dst_stage);
    try t.expectEqual(@as(vc.VkAccessFlags, vc.VK_ACCESS_TRANSFER_WRITE_BIT), s.memory[0].srcAccessMask);
    try t.expectEqual(@as(vc.VkAccessFlags, vc.VK_ACCESS_VERTEX_ATTRIBUTE_READ_BIT), s.memory[0].dstAccessMask);
    try t.expectEqual(@as(vc.VkAccessFlags, vc.VK_ACCESS_SHADER_READ_BIT), s.images[0].dstAccessMask);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL), s.images[0].newLayout);
    try t.expectEqual(b.images[0].subresourceRange, s.images[0].subresourceRange);
    try t.expectEqual(@as(vc.VkStructureType, vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER), s.images[0].sType);

    // A first use waits for nothing; a move to the presentation layout holds nothing back.
    var first: Batch(1) = .{};
    first.addImage(.{ .barrier = .{ .src_stage = 0, .src_access = 0, .dst_stage = 0, .dst_access = 0 }, .old_layout = vc.VK_IMAGE_LAYOUT_UNDEFINED, .new_layout = vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR }, @ptrFromInt(0x40), vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const f = toSync1(1, &first);
    try t.expectEqual(@as(vc.VkPipelineStageFlags, vc.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT), f.src_stage);
    try t.expectEqual(@as(vc.VkPipelineStageFlags, vc.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT), f.dst_stage);
}

// ---------------------------------------------------------------- tests

const t = std.testing;

fn buf(s: *state.BufferState, u: Usage) ?Barrier {
    return bufferBarrier(s.use(u));
}

test "the first use of a buffer needs no barrier, read or write" {
    var a: state.BufferState = .{};
    try t.expectEqual(@as(?Barrier, null), buf(&a, .copy_dst));
    var b: state.BufferState = .{};
    try t.expectEqual(@as(?Barrier, null), buf(&b, .copy_src));
    try t.expectEqual(@as(?Barrier, null), bufferBarrier(null));
}

test "a read after a write waits for the write" {
    var s: state.BufferState = .{};
    _ = buf(&s, .copy_dst);
    const b = buf(&s, .copy_src).?;
    try t.expectEqual(bufferAccess(.copy_dst).stage, b.src_stage);
    try t.expectEqual(bufferAccess(.copy_dst).access, b.src_access);
    try t.expectEqual(bufferAccess(.copy_src).stage, b.dst_stage);
    try t.expectEqual(bufferAccess(.copy_src).access, b.dst_access);
}

test "reads after reads need nothing, and a read already made visible is not barriered again" {
    var s: state.BufferState = .{};
    _ = buf(&s, .copy_dst);
    try t.expect(buf(&s, .copy_src) != null);
    try t.expectEqual(@as(?Barrier, null), buf(&s, .copy_src));
    const b = buf(&s, .vertex).?;
    try t.expectEqual(bufferAccess(.copy_dst).stage, b.src_stage);
    try t.expectEqual(bufferAccess(.vertex).stage, b.dst_stage);
    try t.expectEqual(@as(?Barrier, null), buf(&s, .vertex));
    try t.expectEqual(@as(?Barrier, null), buf(&s, .copy_src));
}

test "visibility is per usage: a barrier to one stage and access does not cover another combination" {
    var s: state.BufferState = .{};
    _ = buf(&s, .copy_dst);
    try t.expect(buf(&s, .uniform_vertex) != null);
    try t.expect(buf(&s, .storage_read_fragment) != null);
    const b = buf(&s, .uniform_fragment).?;
    try t.expectEqual(bufferAccess(.uniform_fragment).stage, b.dst_stage);
    try t.expectEqual(@as(?Barrier, null), buf(&s, .uniform_fragment));
    try t.expectEqual(@as(?Barrier, null), buf(&s, .uniform_vertex));
}

test "reads of a never-written buffer need no barrier" {
    var s: state.BufferState = .{};
    try t.expectEqual(@as(?Barrier, null), buf(&s, .uniform_vertex));
    try t.expectEqual(@as(?Barrier, null), buf(&s, .vertex));
    try t.expectEqual(@as(?Barrier, null), buf(&s, .index));
}

test "a write after reads waits for the reads and the write before them" {
    var s: state.BufferState = .{};
    _ = buf(&s, .storage_write_compute);
    _ = buf(&s, .copy_src);
    _ = buf(&s, .vertex);
    const b = buf(&s, .storage_write_compute).?;
    const w = bufferAccess(.storage_write_compute);
    try t.expectEqual(w.stage | bufferAccess(.copy_src).stage | bufferAccess(.vertex).stage, b.src_stage);
    try t.expectEqual(w.access, b.src_access);
    try t.expectEqual(w.stage, b.dst_stage);
    try t.expectEqual(w.access, b.dst_access);
    const r = buf(&s, .copy_src).?;
    try t.expectEqual(w.stage, r.src_stage);
}

test "a write after a write waits for it" {
    var s: state.BufferState = .{};
    _ = buf(&s, .copy_dst);
    const b = buf(&s, .copy_dst).?;
    try t.expectEqual(bufferAccess(.copy_dst).stage, b.src_stage);
    try t.expectEqual(bufferAccess(.copy_dst).access, b.src_access);
}

test "a write after reads only is an execution dependency" {
    var s: state.BufferState = .{};
    _ = buf(&s, .copy_src);
    const b = buf(&s, .copy_dst).?;
    try t.expectEqual(bufferAccess(.copy_src).stage, b.src_stage);
    try t.expectEqual(@as(u64, 0), b.src_access);
    try t.expectEqual(bufferAccess(.copy_dst).access, b.dst_access);
}

test "the buffer usage table: a stage and access for every use, a write access exactly for the writes" {
    const write_bits = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT;
    for (std.enums.values(Usage)) |u| {
        const a = bufferAccess(u);
        try t.expect(a.stage != 0 and a.access != 0);
        try t.expectEqual(u.writes(), a.access & write_bits != 0);
    }
    try t.expectEqual(vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT, bufferAccess(.storage_read_compute).stage);
    try t.expectEqual(vc.VK_ACCESS_2_UNIFORM_READ_BIT, bufferAccess(.uniform_fragment).access);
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

test "merging barriers ors each mask, and merging into nothing is the barrier" {
    const a: Barrier = .{ .src_stage = 1, .src_access = 2, .dst_stage = 4, .dst_access = 8 };
    const b: Barrier = .{ .src_stage = 16, .src_access = 32, .dst_stage = 64, .dst_access = 128 };
    try t.expectEqual(a, mergeBarrier(null, a));
    try t.expectEqual(Barrier{ .src_stage = 17, .src_access = 34, .dst_stage = 68, .dst_access = 136 }, mergeBarrier(a, b));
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

/// `usages` on `s` in `layout`, as the translator records a scope.
fn scopeIn(s: *state.TextureState, usages: []const TextureUsage, layout: vc.VkImageLayout) ?ImageBarrier {
    return imageBarrier(s.useScope(TextureUsages.initMany(usages), layout));
}

/// One usage on `s` in the layout it wants.
fn tex(s: *state.TextureState, u: TextureUsage) ?ImageBarrier {
    return scopeIn(s, &.{u}, textureLayout(u));
}

test "the first use of a texture transitions it from UNDEFINED with nothing to wait for" {
    var s: state.TextureState = .{};
    const b = tex(&s, .copy_dst).?;
    try t.expectEqual(L.undefined_, b.old_layout);
    try t.expectEqual(L.dst, b.new_layout);
    try t.expectEqual(@as(u64, 0), b.barrier.src_stage);
    try t.expectEqual(@as(u64, 0), b.barrier.src_access);
    try t.expectEqual(textureAccess(.copy_dst).access, b.barrier.dst_access);
    try t.expectEqual(L.dst, s.native);
    try t.expectEqual(@as(?ImageBarrier, null), imageBarrier(null));
}

test "a read after a write in another layout waits for the write and transitions" {
    var s: state.TextureState = .{};
    _ = tex(&s, .copy_dst);
    const b = tex(&s, .copy_src).?;
    try t.expectEqual(L.dst, b.old_layout);
    try t.expectEqual(L.src, b.new_layout);
    try t.expectEqual(textureAccess(.copy_dst).stage, b.barrier.src_stage);
    try t.expectEqual(textureAccess(.copy_dst).access, b.barrier.src_access);
    try t.expectEqual(textureAccess(.copy_src).stage, b.barrier.dst_stage);
}

test "reads in one layout need nothing once made visible, and each usage needs its own barrier" {
    var s: state.TextureState = .{};
    _ = tex(&s, .copy_dst);
    try t.expect(tex(&s, .copy_src) != null); // transition
    try t.expect(tex(&s, .copy_src) == null);
    // A second read usage in the same layout still waits for the write (and the transition) before it.
    const b = scopeIn(&s, &.{.sampled_fragment}, L.src).?;
    try t.expectEqual(L.src, b.old_layout);
    try t.expectEqual(L.src, b.new_layout);
    try t.expectEqual(textureAccess(.copy_dst).access, b.barrier.src_access);
    try t.expect(scopeIn(&s, &.{.sampled_fragment}, L.src) == null);
    try t.expect(tex(&s, .copy_src) == null);
}

test "a write in the same layout waits for the last write and the reads since" {
    var s: state.TextureState = .{};
    _ = tex(&s, .color_attachment);
    const ww = tex(&s, .color_attachment).?; // write after write
    try t.expectEqual(textureAccess(.color_attachment).access, ww.barrier.src_access);
    _ = scopeIn(&s, &.{.sampled_fragment}, L.color);
    const b = scopeIn(&s, &.{.color_attachment}, L.color).?;
    try t.expectEqual(L.color, b.old_layout);
    try t.expectEqual(L.color, b.new_layout);
    try t.expectEqual(textureAccess(.color_attachment).stage | textureAccess(.sampled_fragment).stage, b.barrier.src_stage);
    try t.expectEqual(textureAccess(.color_attachment).access, b.barrier.src_access);
    // the reads were consumed
    const r = scopeIn(&s, &.{.sampled_fragment}, L.color).?;
    try t.expectEqual(textureAccess(.color_attachment).stage, r.barrier.src_stage);
}

test "a layout change after reads waits for them and drops what was visible" {
    var s: state.TextureState = .{};
    _ = tex(&s, .copy_dst);
    _ = tex(&s, .copy_src);
    const b = tex(&s, .color_attachment).?;
    try t.expectEqual(L.src, b.old_layout);
    try t.expectEqual(L.color, b.new_layout);
    try t.expectEqual(textureAccess(.copy_dst).stage | textureAccess(.copy_src).stage, b.barrier.src_stage);
    // reading it as a copy source again is a transition back, with the write before it to wait for
    const back = tex(&s, .copy_src).?;
    try t.expectEqual(L.color, back.old_layout);
    try t.expectEqual(textureAccess(.color_attachment).access, back.barrier.src_access);
}

test "a read-only first use and a read after a read in a new layout are transitions" {
    var s: state.TextureState = .{};
    const b = tex(&s, .sampled_compute).?;
    try t.expectEqual(L.undefined_, b.old_layout);
    try t.expectEqual(L.sampled, b.new_layout);
    // another stage reading in the same layout chains on the transition
    const second = scopeIn(&s, &.{.sampled_fragment}, L.sampled).?;
    try t.expectEqual(textureAccess(.sampled_compute).stage, second.barrier.src_stage);
    try t.expectEqual(textureAccess(.sampled_fragment).stage, second.barrier.dst_stage);
    // and a different layout waits for both readers
    const c2 = tex(&s, .copy_src).?;
    try t.expectEqual(L.sampled, c2.old_layout);
    try t.expect(c2.barrier.src_stage & textureAccess(.sampled_compute).stage != 0);
    try t.expect(c2.barrier.src_stage & textureAccess(.sampled_fragment).stage != 0);
}

test "an acquired texture's first transition waits for ALL_COMMANDS, where the acquire semaphore is waited on" {
    var s: state.TextureState = state.TextureState.acquired_from_present;
    const first = tex(&s, .color_attachment).?;
    try t.expectEqual(L.undefined_, first.old_layout);
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT), first.barrier.src_stage);
    try t.expectEqual(@as(u64, 0), first.barrier.src_access);
    // a frame nobody drew into goes straight to PRESENT_SRC, still after the acquire
    var idle: state.TextureState = state.TextureState.acquired_from_present;
    const p = tex(&idle, .present).?;
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR), p.new_layout);
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT), p.barrier.src_stage);
    try t.expectEqual(@as(u64, 0), p.barrier.dst_stage);
}

test "a read after only a present in its layout has nothing to wait for" {
    var s: state.TextureState = .{};
    _ = tex(&s, .present);
    try t.expectEqual(@as(?ImageBarrier, null), scopeIn(&s, &.{.sampled_fragment}, vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR));
}

test "the texture usage table: a stage, access and layout for every use but present's" {
    for (std.enums.values(TextureUsage)) |u| {
        const a = textureAccess(u);
        if (u == .present) {
            try t.expectEqual(@as(u64, 0), a.stage);
            try t.expectEqual(@as(u64, 0), a.access);
        } else try t.expect(a.stage != 0 and a.access != 0);
        try t.expect(textureLayout(u) != vc.VK_IMAGE_LAYOUT_UNDEFINED);
    }
    try t.expectEqual(L.general, textureLayout(.storage_write_compute));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL), textureLayout(.depth_stencil_read));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR), textureLayout(.present));
}

test "a scope that wants two layouts uses GENERAL, one that wants one keeps it" {
    try t.expectEqual(L.src, scopeLayout(TextureUsages.initMany(&.{.copy_src}), L.sampled));
    try t.expectEqual(L.sampled, scopeLayout(TextureUsages.initMany(&.{ .sampled_vertex, .sampled_compute }), L.sampled));
    try t.expectEqual(L.general, scopeLayout(TextureUsages.initMany(&.{ .copy_src, .copy_dst }), L.sampled));
    try t.expectEqual(L.general, scopeLayout(TextureUsages.initMany(&.{ .storage_read_compute, .storage_write_compute }), L.sampled));
    try t.expectEqual(L.undefined_, scopeLayout(.empty, L.sampled));
}

test "a mixed scope's parts are GENERAL: every scope with parts wants two layouts" {
    for (std.enums.values(TextureUsage)) |a| for (std.enums.values(TextureUsage)) |b| {
        const usages = TextureUsages.initMany(&.{ a, b });
        if (state.partsOf(usages).count() == 0) continue;
        try t.expectEqual(L.general, scopeLayout(usages, L.general));
        try t.expectEqual(L.general, scopeLayout(usages, L.sampled));
    };
}

test "a texture that is also an attachment or a storage binding samples in GENERAL, so a mixed scope agrees with its descriptors" {
    const sampled = TextureUsages.initMany(&.{.sampled_fragment});
    try t.expectEqual(L.sampled, scopeLayout(sampled, L.sampled));
    try t.expectEqual(L.general, scopeLayout(sampled, L.general));
    // Sampling one mip while rendering to another: one layout for both.
    try t.expectEqual(L.general, scopeLayout(TextureUsages.initMany(&.{ .sampled_fragment, .color_attachment }), L.general));
    try t.expectEqual(L.color, scopeLayout(TextureUsages.initMany(&.{.color_attachment}), L.general));
    // The first sampled use transitions to GENERAL, and a later one in the same layout needs no transition.
    var s: state.TextureState = .{};
    const first = imageBarrier(s.useScope(sampled, scopeLayout(sampled, L.general))).?;
    try t.expectEqual(L.general, first.new_layout);
    try t.expectEqual(L.general, s.native);
    try t.expectEqual(@as(?ImageBarrier, null), imageBarrier(s.useScope(sampled, scopeLayout(sampled, L.general))));
}

test "a scope of source and destination on one texture transitions it once, to GENERAL, without waiting for itself" {
    var s: state.TextureState = .{};
    _ = tex(&s, .copy_dst); // zero-init
    const both = TextureUsages.initMany(&.{ .copy_src, .copy_dst });
    const b = imageBarrier(s.useScope(both, scopeLayout(both, L.sampled))).?;
    try t.expectEqual(L.dst, b.old_layout);
    try t.expectEqual(L.general, b.new_layout);
    try t.expectEqual(textureAccess(.copy_dst).access, b.barrier.src_access);
    try t.expectEqual(textureAccess(.copy_src).access | textureAccess(.copy_dst).access, b.barrier.dst_access);
    try t.expectEqual(L.general, s.native);
    // The next scope in GENERAL waits for the write of the last one.
    const next = imageBarrier(s.useScope(both, L.general)).?;
    try t.expectEqual(L.general, next.old_layout);
    try t.expectEqual(L.general, next.new_layout);
    try t.expect(next.barrier.src_access & textureAccess(.copy_dst).access != 0);
}

test "a scope of one usage is that usage's barrier" {
    var a: state.TextureState = .{};
    var b: state.TextureState = .{};
    _ = tex(&a, .copy_dst);
    _ = tex(&b, .copy_dst);
    try t.expectEqual(tex(&a, .color_attachment), scopeIn(&b, &.{.color_attachment}, L.color));
    try t.expectEqual(tex(&a, .color_attachment), scopeIn(&b, &.{.color_attachment}, L.color));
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
