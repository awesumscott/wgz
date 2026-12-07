//! The Vulkan 1.1 path's render passes (`docs/design/android.md`, "Vulkan 1.1 path", G2): `VkRenderPass` and `VkFramebuffer`
//! objects in place of dynamic rendering. A pass is one subpass with no dependencies (the port's barriers come before the pass, and
//! an attachment keeps its layout through it), cached by its `Key`: the attachment formats, the sample count, the load and store
//! ops and the layouts. A framebuffer is cached by its `FramebufferKey`, the views it binds, and destroyed with the first of them
//! (`Cache.forgetView`): a framebuffer is only used by submissions that use all its views, so none is in flight by then. Render
//! passes live as long as the device; their keys are the passes an app records, a short list.
//!
//! A framebuffer and a render pipeline need only a compatible pass: one subpass makes resolve attachments irrelevant to that, so a
//! pipeline is made against `compatibleKey` (its formats and samples, the ops and layouts any), and a framebuffer against whichever
//! pass first needs it.
//!
//! Vulkan 1.1 has no `STORE_OP_NONE`: an aspect a pass holds read-only is stored (`STORE`), which in a read-only layout writes
//! nothing.
//!
//! The cache is reached from recording (under the core's device lock), from pipeline creation and from a view's destruction
//! (under none), so it has a lock of its own.
const std = @import("std");
const vk = @import("../vk.zig");
const hal = @import("../hal.zig");
const object = @import("../object.zig");
const vk_format = @import("format.zig");
const vk_commands = @import("commands.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;

/// The most color attachments a pass has.
pub const max_colors = 8;

/// A color attachment of a render pass: its format, ops and layout, and the layout of its resolve target (0, `UNDEFINED`, for
/// none).
pub const Color = struct {
    format: vc.VkFormat = 0,
    resolve_format: vc.VkFormat = 0,
    load: vc.VkAttachmentLoadOp = 0,
    store: vc.VkAttachmentStoreOp = 0,
    layout: vc.VkImageLayout = 0,
    resolve_layout: vc.VkImageLayout = 0,
};

/// The depth-stencil attachment of a render pass (`format` 0 for none): the ops of each aspect, `DONT_CARE` for an aspect the
/// format does not have.
pub const Depth = struct {
    format: vc.VkFormat = 0,
    layout: vc.VkImageLayout = 0,
    depth_load: vc.VkAttachmentLoadOp = 0,
    depth_store: vc.VkAttachmentStoreOp = 0,
    stencil_load: vc.VkAttachmentLoadOp = 0,
    stencil_store: vc.VkAttachmentStoreOp = 0,
};

/// What identifies a render pass. Unused colors stay zero, so equal passes have equal keys.
pub const Key = struct {
    samples: vc.VkSampleCountFlagBits,
    color_count: u32,
    colors: [max_colors]Color = @splat(.{}),
    depth: Depth = .{},
};

/// What identifies a framebuffer: its size and its views (`vk.handleBits`), each in a fixed place: the colors, their resolve
/// targets at the same index, the depth-stencil attachment. 0 is no view.
pub const FramebufferKey = struct {
    width: u32,
    height: u32,
    colors: [max_colors]u64 = @splat(0),
    resolves: [max_colors]u64 = @splat(0),
    depth: u64 = 0,

    /// Whether `view` is one of the views.
    pub fn names(self: *const FramebufferKey, view: u64) bool {
        return std.mem.indexOfScalar(u64, &self.colors, view) != null or std.mem.indexOfScalar(u64, &self.resolves, view) != null or self.depth == view;
    }
};

/// The most attachments a pass has: every color, a resolve target each, and the depth-stencil attachment.
pub const max_attachments = 2 * max_colors + 1;

fn loadOp(load: hal.PassDesc.Load) vc.VkAttachmentLoadOp {
    return if (load == .clear) vc.VK_ATTACHMENT_LOAD_OP_CLEAR else vc.VK_ATTACHMENT_LOAD_OP_LOAD;
}

/// The store op of `store` in a Vulkan 1.1 render pass, which has no `NONE`: a read-only aspect is stored.
fn storeOp(store: hal.PassDesc.Store) vc.VkAttachmentStoreOp {
    return if (store == .discard) vc.VK_ATTACHMENT_STORE_OP_DONT_CARE else vc.VK_ATTACHMENT_STORE_OP_STORE;
}

/// The sample count bit of `samples` (1 or 4, what WebGPU has).
pub fn sampleBit(samples: u32) vc.VkSampleCountFlagBits {
    return if (samples == 4) vc.VK_SAMPLE_COUNT_4_BIT else vc.VK_SAMPLE_COUNT_1_BIT;
}

/// The render pass `pass` is begun with.
pub fn keyOf(pass: *const hal.PassDesc) Key {
    var key: Key = .{ .samples = sampleBit(pass.samples), .color_count = @intCast(pass.colors.len) };
    for (pass.colors, key.colors[0..pass.colors.len]) |att, *k| {
        k.* = .{ .format = vk_format.vkFormat(att.resolved), .load = loadOp(att.load), .store = storeOp(att.store), .layout = att.state };
        if (att.resolve) |r| {
            k.resolve_format = vk_format.vkFormat(r.resolved);
            k.resolve_layout = r.state;
        }
    }
    if (pass.depth) |d| {
        const none_load = vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE;
        const none_store = vc.VK_ATTACHMENT_STORE_OP_DONT_CARE;
        key.depth = .{
            .format = vk_format.vkFormat(d.resolved),
            .layout = d.state,
            .depth_load = if (d.has_depth) loadOp(d.depth_load) else none_load,
            .depth_store = if (d.has_depth) storeOp(d.depth_store) else none_store,
            .stencil_load = if (d.has_stencil) loadOp(d.stencil_load) else none_load,
            .stencil_store = if (d.has_stencil) storeOp(d.stencil_store) else none_store,
        };
    }
    return key;
}

/// A render pass compatible with every pass whose attachments have `color_formats`, `depth_format` (0 for none) and `samples`: the
/// one a render pipeline is made against.
pub fn compatibleKey(color_formats: []const vc.VkFormat, depth_format: vc.VkFormat, samples: u32) Key {
    var key: Key = .{ .samples = sampleBit(samples), .color_count = @intCast(color_formats.len) };
    const load = vc.VK_ATTACHMENT_LOAD_OP_LOAD;
    const store = vc.VK_ATTACHMENT_STORE_OP_STORE;
    for (color_formats, key.colors[0..color_formats.len]) |f, *k| k.* = .{ .format = f, .load = load, .store = store, .layout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL };
    if (depth_format != 0) key.depth = .{
        .format = depth_format,
        .layout = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
        .depth_load = load,
        .depth_store = store,
        .stencil_load = load,
        .stencil_store = store,
    };
    return key;
}

/// The framebuffer `pass` binds.
pub fn framebufferKeyOf(pass: *const hal.PassDesc) FramebufferKey {
    var key: FramebufferKey = .{ .width = pass.width, .height = pass.height };
    for (pass.colors, 0..) |att, i| {
        key.colors[i] = vk.handleBits(att.view.vulkan.handle);
        if (att.resolve) |r| key.resolves[i] = vk.handleBits(r.view.vulkan.handle);
    }
    if (pass.depth) |d| key.depth = vk.handleBits(d.view.vulkan.handle);
    return key;
}

/// The clear values of `pass`, one per attachment in the order `createInfo` gives them (a resolve target's is unused): the
/// attachment count.
pub fn clearValues(pass: *const hal.PassDesc, out: *[max_attachments]vc.VkClearValue) u32 {
    var n: u32 = 0;
    for (pass.colors) |att| {
        out[n] = .{ .color = vk_commands.clearColor(att.resolved, att.clear) };
        n += 1;
    }
    for (pass.colors) |att| if (att.resolve != null) {
        out[n] = .{ .color = .{ .uint32 = .{ 0, 0, 0, 0 } } };
        n += 1;
    };
    if (pass.depth) |d| {
        out[n] = .{ .depthStencil = .{ .depth = d.depth_clear, .stencil = d.stencil_clear } };
        n += 1;
    }
    return n;
}

/// What a `VkRenderPassCreateInfo` points at.
pub const Storage = struct {
    attachments: [max_attachments]vc.VkAttachmentDescription = undefined,
    colors: [max_colors]vc.VkAttachmentReference = undefined,
    resolves: [max_colors]vc.VkAttachmentReference = undefined,
    depth: vc.VkAttachmentReference = undefined,
    subpass: vc.VkSubpassDescription = undefined,
};

/// The create info of the render pass of `key`, pointing into `s`: the colors, then the resolve targets of those that have one,
/// then the depth-stencil attachment, each in one layout throughout.
pub fn createInfo(key: *const Key, s: *Storage) vc.VkRenderPassCreateInfo {
    var n: u32 = 0;
    const dont_load = vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE;
    const dont_store = vc.VK_ATTACHMENT_STORE_OP_DONT_CARE;
    for (key.colors[0..key.color_count], s.colors[0..key.color_count]) |k, *ref| {
        s.attachments[n] = .{ .format = k.format, .samples = key.samples, .loadOp = k.load, .storeOp = k.store, .stencilLoadOp = dont_load, .stencilStoreOp = dont_store, .initialLayout = k.layout, .finalLayout = k.layout };
        ref.* = .{ .attachment = n, .layout = k.layout };
        n += 1;
    }
    var resolving = false;
    for (key.colors[0..key.color_count], s.resolves[0..key.color_count]) |k, *ref| {
        if (k.resolve_layout == 0) {
            ref.* = .{ .attachment = vc.VK_ATTACHMENT_UNUSED, .layout = vc.VK_IMAGE_LAYOUT_UNDEFINED };
            continue;
        }
        resolving = true;
        s.attachments[n] = .{ .format = k.resolve_format, .samples = vc.VK_SAMPLE_COUNT_1_BIT, .loadOp = dont_load, .storeOp = vc.VK_ATTACHMENT_STORE_OP_STORE, .stencilLoadOp = dont_load, .stencilStoreOp = dont_store, .initialLayout = k.resolve_layout, .finalLayout = k.resolve_layout };
        ref.* = .{ .attachment = n, .layout = k.resolve_layout };
        n += 1;
    }
    const d = key.depth;
    if (d.format != 0) {
        s.attachments[n] = .{ .format = d.format, .samples = key.samples, .loadOp = d.depth_load, .storeOp = d.depth_store, .stencilLoadOp = d.stencil_load, .stencilStoreOp = d.stencil_store, .initialLayout = d.layout, .finalLayout = d.layout };
        s.depth = .{ .attachment = n, .layout = d.layout };
        n += 1;
    }
    s.subpass = .{
        .pipelineBindPoint = vc.VK_PIPELINE_BIND_POINT_GRAPHICS,
        .colorAttachmentCount = key.color_count,
        .pColorAttachments = &s.colors,
        .pResolveAttachments = if (resolving) &s.resolves else null,
        .pDepthStencilAttachment = if (d.format != 0) &s.depth else null,
    };
    return .{ .sType = vc.VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO, .attachmentCount = n, .pAttachments = &s.attachments, .subpassCount = 1, .pSubpasses = &s.subpass };
}

/// The views of the framebuffer of `key`, in the order `createInfo` gives the attachments: the count.
pub fn framebufferViews(key: *const FramebufferKey, out: *[max_attachments]vc.VkImageView) u32 {
    var n: u32 = 0;
    for ([_][]const u64{ &key.colors, &key.resolves, (&key.depth)[0..1] }) |list| for (list) |v| if (v != 0) {
        out[n] = vk.handleFrom(vc.VkImageView, v);
        n += 1;
    };
    return n;
}

/// A device's render passes and framebuffers.
pub const Cache = struct {
    mutex: object.Mutex = .{},
    passes: std.AutoHashMapUnmanaged(Key, vc.VkRenderPass) = .empty,
    framebuffers: std.AutoHashMapUnmanaged(FramebufferKey, vc.VkFramebuffer) = .empty,

    /// The render pass of `key`: the cached one, or a new one.
    pub fn renderPass(self: *Cache, gpa: Allocator, fns: *const vk.DeviceFns, device: vc.VkDevice, key: *const Key) hal.Error!vc.VkRenderPass {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.renderPassLocked(gpa, fns, device, key);
    }

    fn renderPassLocked(self: *Cache, gpa: Allocator, fns: *const vk.DeviceFns, device: vc.VkDevice, key: *const Key) hal.Error!vc.VkRenderPass {
        if (self.passes.get(key.*)) |p| return p;
        self.passes.ensureUnusedCapacity(gpa, 1) catch return error.OutOfHostMemory;
        var storage: Storage = .{};
        const info = createInfo(key, &storage);
        var pass: vc.VkRenderPass = null;
        try vk.call(fns.vkCreateRenderPass, .{ device, &info, null, &pass });
        self.passes.putAssumeCapacity(key.*, pass);
        return pass;
    }

    /// The render pass of `key` and the framebuffer of `fb` (made against that pass if it is new).
    pub fn begin(self: *Cache, gpa: Allocator, fns: *const vk.DeviceFns, device: vc.VkDevice, key: *const Key, fb: *const FramebufferKey) hal.Error!struct { vc.VkRenderPass, vc.VkFramebuffer } {
        self.mutex.lock();
        defer self.mutex.unlock();
        const pass = try self.renderPassLocked(gpa, fns, device, key);
        if (self.framebuffers.get(fb.*)) |f| return .{ pass, f };
        self.framebuffers.ensureUnusedCapacity(gpa, 1) catch return error.OutOfHostMemory;
        var views: [max_attachments]vc.VkImageView = undefined;
        const info: vc.VkFramebufferCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
            .renderPass = pass,
            .attachmentCount = framebufferViews(fb, &views),
            .pAttachments = &views,
            .width = fb.width,
            .height = fb.height,
            .layers = 1,
        };
        var framebuffer: vc.VkFramebuffer = null;
        try vk.call(fns.vkCreateFramebuffer, .{ device, &info, null, &framebuffer });
        self.framebuffers.putAssumeCapacity(fb.*, framebuffer);
        return .{ pass, framebuffer };
    }

    /// Destroys the framebuffers that bind `view`, which is about to be destroyed.
    pub fn forgetView(self: *Cache, fns: *const vk.DeviceFns, device: vc.VkDevice, view: vc.VkImageView) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const bits = vk.handleBits(view);
        var it = self.framebuffers.iterator();
        while (it.next()) |e| {
            if (!e.key_ptr.names(bits)) continue;
            fns.vkDestroyFramebuffer.?(device, e.value_ptr.*, null);
            self.framebuffers.removeByPtr(e.key_ptr); // leaves a tombstone: the iteration goes on
        }
    }

    /// Destroys the render passes (every view, so every framebuffer, is gone already) and frees the cache.
    pub fn deinit(self: *Cache, gpa: Allocator, fns: *const vk.DeviceFns, device: vc.VkDevice) void {
        std.debug.assert(self.framebuffers.count() == 0);
        var it = self.passes.valueIterator();
        while (it.next()) |p| fns.vkDestroyRenderPass.?(device, p.*, null);
        self.passes.deinit(gpa);
        self.framebuffers.deinit(gpa);
    }
};

// ---------------------------------------------------------------- tests

const t = std.testing;
const c = @import("c");
const format = @import("../format.zig");

fn viewOf(bits: usize) hal.TextureView {
    return .{ .vulkan = .{ .handle = vk.handleFrom(vc.VkImageView, bits) } };
}

/// A pass of two colors, the second multisampled one resolving, and a combined depth-stencil attachment whose depth is read-only.
const Sample = struct {
    views: [4]hal.TextureView = .{ viewOf(0x10), viewOf(0x20), viewOf(0x30), viewOf(0x40) },
    colors: [2]hal.PassDesc.Color = undefined,
    desc: hal.PassDesc = undefined,

    fn init(self: *Sample) void {
        const formats = vk_format.formatsOf(&.{}, .{});
        const rgba = format.resolve(c.WGPUTextureFormat_RGBA8Unorm, &formats).?;
        const uint = format.resolve(c.WGPUTextureFormat_RGBA8Uint, &formats).?;
        const ds = format.resolve(c.WGPUTextureFormat_Depth24PlusStencil8, &formats).?;
        const color_layout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        self.colors = .{
            .{ .view = &self.views[0], .state = color_layout, .load = .clear, .store = .store, .clear = .{ 7, 0, 0, 1 }, .resolved = uint },
            .{ .view = &self.views[1], .state = vc.VK_IMAGE_LAYOUT_GENERAL, .load = .load, .store = .discard, .clear = .{ 0, 0, 0, 0 }, .resolved = rgba, .resolve = .{ .view = &self.views[2], .state = color_layout, .resolved = rgba } },
        };
        self.desc = .{
            .width = 8,
            .height = 4,
            .samples = 4,
            .colors = &self.colors,
            .depth = .{
                .view = &self.views[3],
                .state = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
                .resolved = ds,
                .has_depth = true,
                .has_stencil = true,
                .depth_load = .load,
                .depth_store = .none,
                .depth_clear = 0,
                .stencil_load = .clear,
                .stencil_store = .store,
                .stencil_clear = 3,
            },
        };
    }
};

test "a pass's key has each attachment's format, ops and layout, a read-only aspect stored, and DONT_CARE for an aspect the format lacks" {
    var s: Sample = .{};
    s.init();
    const key = keyOf(&s.desc);
    try t.expectEqual(@as(vc.VkSampleCountFlagBits, vc.VK_SAMPLE_COUNT_4_BIT), key.samples);
    try t.expectEqual(@as(u32, 2), key.color_count);
    try t.expectEqual(Color{ .format = vc.VK_FORMAT_R8G8B8A8_UINT, .load = vc.VK_ATTACHMENT_LOAD_OP_CLEAR, .store = vc.VK_ATTACHMENT_STORE_OP_STORE, .layout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL }, key.colors[0]);
    try t.expectEqual(Color{ .format = vc.VK_FORMAT_R8G8B8A8_UNORM, .resolve_format = vc.VK_FORMAT_R8G8B8A8_UNORM, .load = vc.VK_ATTACHMENT_LOAD_OP_LOAD, .store = vc.VK_ATTACHMENT_STORE_OP_DONT_CARE, .layout = vc.VK_IMAGE_LAYOUT_GENERAL, .resolve_layout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL }, key.colors[1]);
    try t.expectEqual(Color{}, key.colors[2]);
    try t.expectEqual(Depth{ .format = vc.VK_FORMAT_D24_UNORM_S8_UINT, .layout = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, .depth_load = vc.VK_ATTACHMENT_LOAD_OP_LOAD, .depth_store = vc.VK_ATTACHMENT_STORE_OP_STORE, .stencil_load = vc.VK_ATTACHMENT_LOAD_OP_CLEAR, .stencil_store = vc.VK_ATTACHMENT_STORE_OP_STORE }, key.depth);

    s.desc.depth.?.has_stencil = false;
    const no_stencil = keyOf(&s.desc);
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE), no_stencil.depth.stencil_load);
    try t.expectEqual(@as(vc.VkAttachmentStoreOp, vc.VK_ATTACHMENT_STORE_OP_DONT_CARE), no_stencil.depth.stencil_store);
    s.desc.depth.?.has_depth = false;
    s.desc.depth.?.has_stencil = true;
    const no_depth = keyOf(&s.desc);
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE), no_depth.depth.depth_load);
    try t.expectEqual(@as(vc.VkAttachmentStoreOp, vc.VK_ATTACHMENT_STORE_OP_DONT_CARE), no_depth.depth.depth_store);
    s.desc.depth = null;
    s.desc.samples = 1;
    const plain = keyOf(&s.desc);
    try t.expectEqual(Depth{}, plain.depth);
    try t.expectEqual(@as(vc.VkSampleCountFlagBits, vc.VK_SAMPLE_COUNT_1_BIT), plain.samples);
}

test "a render pass has the colors, then the resolve targets of those that resolve, then the depth-stencil attachment, each in one layout" {
    var s: Sample = .{};
    s.init();
    const key = keyOf(&s.desc);
    var storage: Storage = .{};
    const info = createInfo(&key, &storage);
    try t.expectEqual(@as(u32, 4), info.attachmentCount);
    try t.expectEqual(@as(u32, 1), info.subpassCount);
    try t.expectEqual(@as(u32, 0), info.dependencyCount);
    const atts = info.pAttachments[0..4];
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_R8G8B8A8_UINT), atts[0].format);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_R8G8B8A8_UNORM), atts[2].format);
    try t.expectEqual(@as(vc.VkSampleCountFlagBits, vc.VK_SAMPLE_COUNT_1_BIT), atts[2].samples);
    try t.expectEqual(@as(vc.VkAttachmentStoreOp, vc.VK_ATTACHMENT_STORE_OP_STORE), atts[2].storeOp);
    try t.expectEqual(@as(vc.VkSampleCountFlagBits, vc.VK_SAMPLE_COUNT_4_BIT), atts[3].samples);
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_CLEAR), atts[3].stencilLoadOp);
    for (atts) |a| try t.expectEqual(a.initialLayout, a.finalLayout);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), atts[1].initialLayout);
    const sub = info.pSubpasses[0];
    try t.expectEqual(@as(u32, 2), sub.colorAttachmentCount);
    try t.expectEqual(vc.VkAttachmentReference{ .attachment = 1, .layout = vc.VK_IMAGE_LAYOUT_GENERAL }, sub.pColorAttachments[1]);
    try t.expectEqual(@as(u32, vc.VK_ATTACHMENT_UNUSED), sub.pResolveAttachments[0].attachment);
    try t.expectEqual(vc.VkAttachmentReference{ .attachment = 2, .layout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL }, sub.pResolveAttachments[1]);
    try t.expectEqual(@as(u32, 3), sub.pDepthStencilAttachment.*.attachment);

    // The framebuffer binds the views in that order, and the clear values follow it.
    const fb = framebufferKeyOf(&s.desc);
    var views: [max_attachments]vc.VkImageView = undefined;
    try t.expectEqual(@as(u32, 4), framebufferViews(&fb, &views));
    for ([_]usize{ 0x10, 0x20, 0x30, 0x40 }, views[0..4]) |want, got| try t.expectEqual(@as(u64, want), vk.handleBits(got));
    try t.expect(fb.names(0x30) and fb.names(0x40) and !fb.names(0x50));
    var clears: [max_attachments]vc.VkClearValue = undefined;
    try t.expectEqual(@as(u32, 4), clearValues(&s.desc, &clears));
    try t.expectEqual(@as(u32, 7), clears[0].color.uint32[0]);
    try t.expectEqual(@as(u32, 3), clears[3].depthStencil.stencil);

    // With no resolve and no depth: no resolve references and no depth reference.
    s.colors[1].resolve = null;
    s.desc.samples = 1;
    s.desc.depth = null;
    const plain = keyOf(&s.desc);
    const plain_info = createInfo(&plain, &storage);
    try t.expectEqual(@as(u32, 2), plain_info.attachmentCount);
    try t.expect(plain_info.pSubpasses[0].pResolveAttachments == null and plain_info.pSubpasses[0].pDepthStencilAttachment == null);
}

test "a pipeline's pass loads and stores each attachment in its attachment layout, whatever passes it draws in do" {
    const key = compatibleKey(&.{ vc.VK_FORMAT_R8G8B8A8_UNORM, vc.VK_FORMAT_R16_SFLOAT }, vc.VK_FORMAT_D32_SFLOAT, 4);
    try t.expectEqual(@as(u32, 2), key.color_count);
    try t.expectEqual(@as(vc.VkSampleCountFlagBits, vc.VK_SAMPLE_COUNT_4_BIT), key.samples);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_R16_SFLOAT), key.colors[1].format);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL), key.colors[1].layout);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL), key.depth.layout);
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_LOAD), key.depth.stencil_load);
    try t.expectEqual(Depth{}, compatibleKey(&.{}, 0, 1).depth);
}
