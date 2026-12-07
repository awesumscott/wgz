//! Vulkan's half of window surfaces and presentation (`docs/design/d3d12-backend.md`, "Core and backends"): `VkSurfaceKHR` for a
//! Win32, Android or X11 (xcb) window, what it offers an adapter in the core's terms (`surface.Caps`), and `VkSwapchainKHR` with
//! its images and semaphores: an acquire semaphore per slot of the core's ring and a render-finished one per image, which the
//! present submission signals and `vkQueuePresentKHR` waits on. The core keeps the configuration, the ring's state and every lock.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const surface = @import("../surface.zig");
const vk_instance = @import("instance.zig");
const vk_adapter = @import("adapter.zig");
const vk_device = @import("device.zig");
const vk_texture = @import("texture.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const log = std.log.scoped(.wgz_port);
const Device = vk_device.Device;

/// The value of `currentExtent` that says the swapchain decides the size.
const extent_undefined: u32 = 0xFFFF_FFFF;

const FormatPair = struct { wgpu: c.WGPUTextureFormat, vk: vc.VkFormat };
const ModePair = struct { wgpu: c.WGPUPresentMode, vk: vc.VkPresentModeKHR };
const AlphaPair = struct { wgpu: c.WGPUCompositeAlphaMode, vk: vc.VkCompositeAlphaFlagBitsKHR };

/// The surface formats the port reports, with the `SRGB_NONLINEAR` colour space.
pub const surface_formats = [_]FormatPair{
    .{ .wgpu = c.WGPUTextureFormat_BGRA8Unorm, .vk = vc.VK_FORMAT_B8G8R8A8_UNORM },
    .{ .wgpu = c.WGPUTextureFormat_BGRA8UnormSrgb, .vk = vc.VK_FORMAT_B8G8R8A8_SRGB },
    .{ .wgpu = c.WGPUTextureFormat_RGBA8Unorm, .vk = vc.VK_FORMAT_R8G8B8A8_UNORM },
    .{ .wgpu = c.WGPUTextureFormat_RGBA8UnormSrgb, .vk = vc.VK_FORMAT_R8G8B8A8_SRGB },
    .{ .wgpu = c.WGPUTextureFormat_RGBA16Float, .vk = vc.VK_FORMAT_R16G16B16A16_SFLOAT },
    .{ .wgpu = c.WGPUTextureFormat_RGB10A2Unorm, .vk = vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32 },
};

const present_modes = [_]ModePair{
    .{ .wgpu = c.WGPUPresentMode_Fifo, .vk = vc.VK_PRESENT_MODE_FIFO_KHR },
    .{ .wgpu = c.WGPUPresentMode_FifoRelaxed, .vk = vc.VK_PRESENT_MODE_FIFO_RELAXED_KHR },
    .{ .wgpu = c.WGPUPresentMode_Immediate, .vk = vc.VK_PRESENT_MODE_IMMEDIATE_KHR },
    .{ .wgpu = c.WGPUPresentMode_Mailbox, .vk = vc.VK_PRESENT_MODE_MAILBOX_KHR },
};

/// In the order `webgpu.h` wants them: `Auto` is the first one the surface supports, so opaque comes first.
const alpha_modes = [_]AlphaPair{
    .{ .wgpu = c.WGPUCompositeAlphaMode_Opaque, .vk = vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR },
    .{ .wgpu = c.WGPUCompositeAlphaMode_Premultiplied, .vk = vc.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR },
    .{ .wgpu = c.WGPUCompositeAlphaMode_Unpremultiplied, .vk = vc.VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR },
    .{ .wgpu = c.WGPUCompositeAlphaMode_Inherit, .vk = vc.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR },
};

/// What the surface reported that configuring needs: its image counts, extents, transforms and image usages.
pub const Caps = struct {
    raw: vc.VkSurfaceCapabilitiesKHR,

    /// The swapchain size for a surface configured `width` by `height` (`chooseExtent`).
    pub fn extent(self: *const Caps, width: u32, height: u32) surface.Extent {
        return chooseExtent(&self.raw, width, height);
    }
};

/// A `VkSurfaceKHR`.
pub const Target = struct {
    handle: vc.VkSurfaceKHR,
};

/// What the driver reported, as the core has it. Formats keep the driver's order, minus those `webgpu.h` has no name for and
/// colour spaces other than `SRGB_NONLINEAR`; usages are the `webgpu.h` ones the image usage flags allow.
pub fn capsOf(caps: *const vc.VkSurfaceCapabilitiesKHR, formats: []const vc.VkSurfaceFormatKHR, modes: []const vc.VkPresentModeKHR) surface.Caps {
    var out: surface.Caps = .{ .hal = .{ .vulkan = .{ .raw = caps.* } } };
    const flags = caps.supportedUsageFlags;
    if (flags & vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT != 0) out.usages |= c.WGPUTextureUsage_RenderAttachment;
    if (flags & vc.VK_IMAGE_USAGE_SAMPLED_BIT != 0) out.usages |= c.WGPUTextureUsage_TextureBinding;
    if (flags & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT != 0) out.usages |= c.WGPUTextureUsage_CopyDst;
    if (flags & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT != 0 and flags & vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT != 0) out.usages |= c.WGPUTextureUsage_CopySrc;
    for (formats) |f| {
        if (f.colorSpace != vc.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) continue;
        const pair = for (surface_formats) |p| {
            if (p.vk == f.format) break p;
        } else continue;
        if (out.findFormat(pair.wgpu) == null) {
            out.formats[out.format_count] = .{ .wgpu = pair.wgpu, .native = pair.vk };
            out.format_count += 1;
        }
    }
    for (present_modes) |p| {
        if (std.mem.indexOfScalar(vc.VkPresentModeKHR, modes, p.vk) == null) continue;
        out.modes[out.mode_count] = .{ .wgpu = p.wgpu, .native = p.vk };
        out.mode_count += 1;
    }
    for (alpha_modes) |p| {
        if (caps.supportedCompositeAlpha & p.vk == 0) continue;
        out.alphas[out.alpha_count] = .{ .wgpu = p.wgpu, .native = p.vk };
        out.alpha_count += 1;
    }
    return out;
}

/// How many images a swapchain asks for: two for FIFO (the frame loop renders on demand and presents at most one frame per wake, so a
/// third would add one vsync of latency and no throughput), three for mailbox, never fewer than the surface's minimum nor more than
/// its maximum (0 means none).
pub fn imageCount(min: u32, max: u32, mode: vc.VkPresentModeKHR) u32 {
    const want: u32 = if (mode == vc.VK_PRESENT_MODE_MAILBOX_KHR) 3 else 2;
    const n = @max(min, want);
    return if (max != 0) @min(n, max) else n;
}

/// The swapchain size for a surface configured `width` by `height`: that size clamped to the surface's minimum and maximum image
/// extent (which on Windows both equal the window's client size).
pub fn chooseExtent(caps: *const vc.VkSurfaceCapabilitiesKHR, width: u32, height: u32) surface.Extent {
    return .{
        .width = std.math.clamp(width, caps.minImageExtent.width, @max(caps.minImageExtent.width, caps.maxImageExtent.width)),
        .height = std.math.clamp(height, caps.minImageExtent.height, @max(caps.minImageExtent.height, caps.maxImageExtent.height)),
    };
}

/// The pre-transform of a swapchain: identity when the surface allows it, so the compositor rotates the images and a rotated
/// device shows an upright frame drawn in the window's own orientation (`currentExtent` has width and height swapped already);
/// else the surface's current transform. wgz exposes no rotation for an app to draw in the panel's orientation itself
/// (`docs/design/android.md`, "Window, input and lifecycle").
pub fn chooseTransform(caps: *const vc.VkSurfaceCapabilitiesKHR) vc.VkSurfaceTransformFlagBitsKHR {
    return if (caps.supportedTransforms & vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR != 0) vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR else caps.currentTransform;
}

/// The Vulkan image usage of a swapchain for texture usage `usage` of `r`, limited to what the surface supports (the image flags
/// of every texture include `TRANSFER_DST` for zero-fills; a surface without it cannot be cleared, and offers no copies).
pub fn imageUsage(usage: u64, r: format.Resolved, supported: vc.VkImageUsageFlags) vc.VkImageUsageFlags {
    return vk_texture.vkUsage(usage, r) & supported;
}

/// Classifies the result of `vk.callCode` on `vkAcquireNextImageKHR` or `vkQueuePresentKHR`.
pub fn verdictOf(result: vk.Error!vc.VkResult) surface.Verdict {
    const code = result catch |e| return switch (e) {
        error.Timeout, error.NotReady => .timeout,
        error.OutOfDate => .out_of_date,
        error.SurfaceLost => .surface_lost,
        error.DeviceLost => .device_lost,
        error.OutOfHostMemory, error.OutOfDeviceMemory => .out_of_memory,
        error.PoolFull, error.Unknown => .unknown, // acquire and present answer no pool error
    };
    return if (code == vc.VK_SUBOPTIMAL_KHR) .suboptimal else .success;
}

// ---------------------------------------------------------------- surfaces

/// The surface of the window the chain of `desc` names (`WGPUSurfaceSourceWindowsHWND`, `WGPUSurfaceSourceAndroidNativeWindow` or
/// `WGPUSurfaceSourceXCBWindow`); null when there is no such source, the platform's surface extension is missing or Vulkan refuses.
pub fn createTarget(live: *const vk_instance.Instance, desc: ?*const c.WGPUSurfaceDescriptor) ?Target {
    if (!live.surfaces.base) return null;
    var handle: vc.VkSurfaceKHR = null;
    var node = (desc orelse return null).nextInChain;
    const made: vk.Error!void = while (node != null) : (node = node.*.next) {
        switch (node.*.sType) {
            c.WGPUSType_SurfaceSourceWindowsHWND => {
                if (!live.surfaces.win32) return null;
                const src: *const c.WGPUSurfaceSourceWindowsHWND = @ptrCast(@alignCast(node));
                const info: vk.Win32SurfaceCreateInfo = .{ .hinstance = src.hinstance, .hwnd = src.hwnd };
                break vk.call(live.fns.vkCreateWin32SurfaceKHR, .{ live.handle, &info, null, &handle });
            },
            c.WGPUSType_SurfaceSourceAndroidNativeWindow => {
                if (!live.surfaces.android) return null;
                const src: *const c.WGPUSurfaceSourceAndroidNativeWindow = @ptrCast(@alignCast(node));
                const info: vk.AndroidSurfaceCreateInfo = .{ .window = src.window };
                break vk.call(live.fns.vkCreateAndroidSurfaceKHR, .{ live.handle, &info, null, &handle });
            },
            c.WGPUSType_SurfaceSourceXCBWindow => {
                if (!live.surfaces.xcb) return null;
                const src: *const c.WGPUSurfaceSourceXCBWindow = @ptrCast(@alignCast(node));
                const info: vk.XcbSurfaceCreateInfo = .{ .connection = src.connection, .window = src.window };
                break vk.call(live.fns.vkCreateXcbSurfaceKHR, .{ live.handle, &info, null, &handle });
            },
            else => {},
        }
    } else return null;
    made catch |e| {
        log.warn("cannot create the Vulkan surface: {t}", .{e});
        return null;
    };
    return .{ .handle = handle };
}

/// Destroys a surface; no swapchain is left on it.
pub fn destroyTarget(live: *const vk_instance.Instance, target: Target) void {
    live.fns.vkDestroySurfaceKHR.?(live.handle, target.handle, null);
}

/// What `target` offers `adapter`; null when the adapter's queue cannot present to it or a call fails.
pub fn query(live: *const vk_instance.Instance, adapter: *const vk_adapter.Adapter, target: Target) ?surface.Caps {
    var supported: vc.VkBool32 = 0;
    vk.call(live.fns.vkGetPhysicalDeviceSurfaceSupportKHR, .{ adapter.physical, adapter.desc.queue_family.?, target.handle, &supported }) catch return null;
    if (supported == 0) return null;
    var caps: vc.VkSurfaceCapabilitiesKHR = undefined;
    vk.call(live.fns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR, .{ adapter.physical, target.handle, &caps }) catch return null;
    var formats: [64]vc.VkSurfaceFormatKHR = undefined;
    var format_count: u32 = formats.len;
    vk.call(live.fns.vkGetPhysicalDeviceSurfaceFormatsKHR, .{ adapter.physical, target.handle, &format_count, &formats }) catch return null;
    var modes: [16]vc.VkPresentModeKHR = undefined;
    var mode_count: u32 = modes.len;
    vk.call(live.fns.vkGetPhysicalDeviceSurfacePresentModesKHR, .{ adapter.physical, target.handle, &mode_count, &modes }) catch return null;
    return capsOf(&caps, formats[0..format_count], modes[0..mode_count]);
}

/// The window's size now: null when the swapchain decides it, or the verdict of a failed query.
pub fn currentExtent(live: *const vk_instance.Instance, adapter: *const vk_adapter.Adapter, target: Target) surface.Now {
    var now: vc.VkSurfaceCapabilitiesKHR = undefined;
    vk.call(live.fns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR, .{ adapter.physical, target.handle, &now }) catch |e| return .{ .failed = verdictOf(e) };
    if (now.currentExtent.width == extent_undefined) return .{ .extent = null };
    return .{ .extent = .{ .width = now.currentExtent.width, .height = now.currentExtent.height } };
}

// ---------------------------------------------------------------- swapchains

/// A `VkSwapchainKHR`, its images and its render-finished semaphores (the acquire ones are the slots').
pub const Swapchain = struct {
    handle: vc.VkSwapchainKHR,
    /// The driver's images (at least as many as were asked for).
    images: []vc.VkImage,
    /// Per image: signalled by the present submission, waited on by `vkQueuePresentKHR`.
    render_done: []vc.VkSemaphore,
    /// Whether the images can be cleared (`TRANSFER_DST`).
    can_clear: bool,
    /// Made with another pre-transform than the surface's current one: Android 10 and later then call every acquire and present
    /// suboptimal, which is what the swapchain was made for and is reported as success (a size change is still found by the
    /// acquire's extent check).
    rotated: bool = false,

    /// Whether the images can be cleared.
    pub fn canClear(self: *const Swapchain) bool {
        return self.can_clear;
    }

    /// The image `index`, as a texture's image the device does not own.
    pub fn image(self: *const Swapchain, index: u32) vk_texture.Texture {
        return .{ .image = self.images[index] };
    }

    /// The render-finished semaphore of image `index`.
    pub fn renderDone(self: *const Swapchain, index: u32) vc.VkSemaphore {
        return self.render_done[index];
    }

    /// `verdict`, with the suboptimal of a `rotated` swapchain as success.
    fn unrotated(self: *const Swapchain, verdict: surface.Verdict) surface.Verdict {
        return if (self.rotated and verdict == .suboptimal) .success else verdict;
    }
};

fn makeSemaphore(dev: *Device) vk.Error!vc.VkSemaphore {
    const info: vc.VkSemaphoreCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
    var semaphore: vc.VkSemaphore = null;
    try vk.call(dev.fns.vkCreateSemaphore, .{ dev.handle, &info, null, &semaphore });
    return semaphore;
}

fn destroySemaphores(dev: *Device, slots: []const surface.Slot, render_done: []const vc.VkSemaphore) void {
    for (slots) |s| if (s.semaphore.vulkan != null) dev.fns.vkDestroySemaphore.?(dev.handle, s.semaphore.vulkan, null);
    for (render_done) |s| if (s != null) dev.fns.vkDestroySemaphore.?(dev.handle, s, null);
}

/// A swapchain on `target` of `p`, retiring `old`, with the core's ring of `slots` (one more than there are images, allocated here
/// from the device's allocator and given to the caller, each with its acquire semaphore).
pub fn createSwapchain(dev: *Device, target: Target, p: surface.Params, old: ?*const Swapchain, slots_out: *[]surface.Slot) (vk.Error || Allocator.Error)!Swapchain {
    const gpa = dev.gpa;
    const caps = &p.caps.hal.vulkan.raw;
    const usage = imageUsage(p.usage, p.resolved, caps.supportedUsageFlags);
    const info: vc.VkSwapchainCreateInfoKHR = .{
        .sType = vc.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
        .surface = target.handle,
        .minImageCount = imageCount(caps.minImageCount, caps.maxImageCount, @intCast(p.chosen.mode.native)),
        .imageFormat = @intCast(p.chosen.format.native),
        .imageColorSpace = vc.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
        .imageExtent = .{ .width = p.extent.width, .height = p.extent.height },
        .imageArrayLayers = 1,
        .imageUsage = usage,
        .imageSharingMode = vc.VK_SHARING_MODE_EXCLUSIVE,
        .preTransform = chooseTransform(caps),
        .compositeAlpha = @intCast(p.chosen.alpha.native),
        .presentMode = @intCast(p.chosen.mode.native),
        .clipped = vc.VK_TRUE,
        .oldSwapchain = if (old) |o| o.handle else null,
    };
    var handle: vc.VkSwapchainKHR = null;
    try vk.call(dev.fns.vkCreateSwapchainKHR, .{ dev.handle, &info, null, &handle });
    errdefer dev.fns.vkDestroySwapchainKHR.?(dev.handle, handle, null);

    var count: u32 = 0;
    try vk.call(dev.fns.vkGetSwapchainImagesKHR, .{ dev.handle, handle, &count, null });
    const images = try gpa.alloc(vc.VkImage, count);
    errdefer gpa.free(images);
    try vk.call(dev.fns.vkGetSwapchainImagesKHR, .{ dev.handle, handle, &count, images.ptr });
    const slots = try gpa.alloc(surface.Slot, count + 1);
    errdefer gpa.free(slots);
    const render_done = try gpa.alloc(vc.VkSemaphore, count);
    errdefer gpa.free(render_done);
    for (slots) |*s| s.* = .{ .semaphore = .{ .vulkan = null } };
    for (render_done) |*s| s.* = null;
    errdefer destroySemaphores(dev, slots, render_done);
    for (slots) |*s| s.semaphore = .{ .vulkan = try makeSemaphore(dev) };
    for (render_done) |*s| s.* = try makeSemaphore(dev);
    slots_out.* = slots;
    return .{ .handle = handle, .images = images, .render_done = render_done, .can_clear = usage & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT != 0, .rotated = info.preTransform != caps.currentTransform };
}

/// Destroys the semaphores of `slots` and of `sc`, then the swapchain (and with it the images); the queue is idle. The caller frees
/// `slots`.
pub fn destroySwapchain(dev: *Device, sc: Swapchain, slots: []const surface.Slot) void {
    destroySemaphores(dev, slots, sc.render_done);
    dev.fns.vkDestroySwapchainKHR.?(dev.handle, sc.handle, null);
    dev.gpa.free(sc.images);
    dev.gpa.free(sc.render_done);
}

/// Acquires an image of `sc`, waiting at most `timeout_ns`; `semaphore` is signalled when the presentation engine is done with it.
pub fn acquire(dev: *Device, sc: *const Swapchain, timeout_ns: u64, semaphore: hal.Semaphore) surface.Acquire {
    var index: u32 = 0;
    const verdict = verdictOf(vk.callCode(dev.fns.vkAcquireNextImageKHR, .{ dev.handle, sc.handle, timeout_ns, semaphore.vulkan, null, &index }));
    return .{ .verdict = sc.unrotated(verdict), .index = index };
}

/// Presents image `index` of `sc` once its render-finished semaphore is signalled. The caller holds the queue.
pub fn present(dev: *Device, sc: *const Swapchain, index: u32) surface.Verdict {
    const present_info: vc.VkPresentInfoKHR = .{
        .sType = vc.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
        .waitSemaphoreCount = 1,
        .pWaitSemaphores = &sc.render_done[index],
        .swapchainCount = 1,
        .pSwapchains = &sc.handle,
        .pImageIndices = &index,
    };
    return sc.unrotated(verdictOf(vk.callCode(dev.fns.vkQueuePresentKHR, .{ dev.queue, &present_info })));
}
