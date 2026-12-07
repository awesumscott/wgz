//! Window surfaces and presentation: `VkSurfaceKHR` for a Win32, Android or X11 (xcb) window, its capabilities as `webgpu.h` reports them,
//! `configure` (a swapchain), `getCurrentTexture` (acquire) and `present` (docs/design/vulkan-backend.md, "Surfaces and present").
//!
//! Objects. A `Surface` is the public handle. It owns a `Native` (the `VkSurfaceKHR`, which holds the instance) and, while
//! configured, a device reference and a `Swapchain`. A swapchain holds the device and the `Native`; each surface texture holds its
//! swapchain, so the swapchain (and with it the images, their semaphores and the window) lives until the last texture, view and
//! submission using it is gone. The swapchain waits for the queue to idle before it destroys anything.
//!
//! Locking. `Surface.mutex` serialises configure, unconfigure, acquire and present (a swapchain's functions need external
//! synchronisation). It is the outermost lock: the order is surface, then queue, then device (acquire and present take the device
//! and queue mutexes while holding it, and nothing the device does takes it). The acquire (bounded at 100 ms) runs with no device
//! lock held, and so does `vkQueuePresentKHR`, which holds only the queue mutex: the device mutex is never held while waiting for
//! the queue, so a present that blocks in the driver stalls the threads that want the queue and no others. References are
//! dropped, errors reported and loss callbacks fired after the surface mutex is released (`Pending.settle`).
//!
//! One texture at a time. `getCurrentTexture` returns the surface's current texture, acquiring an image only when there is none; the
//! texture stays current, and keeps being returned, until `present` (or a reconfigure) expires it. A caller that dropped it without
//! presenting (a failed view, say) gets the same image again instead of leaking one of the few the swapchain has.
//!
//! Synchronisation. The acquire semaphore of a texture is a wait of the first submission that uses it (`Texture.useSurfaceLocked`).
//! Its slot in the swapchain's ring is free again once the serial of that submission has completed. The present is a submission of
//! its own: it zero-fills a frame nothing drew into, moves the image to `PRESENT_SRC`, and signals the image's render-finished
//! semaphore, which `vkQueuePresentKHR` waits on.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const hal = @import("hal.zig");
const vk_texture = @import("vulkan/texture.zig");
const vk_instance = @import("vulkan/instance.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const format = @import("format.zig");
const translate = @import("translate.zig");
const adapter_mod = @import("adapter.zig");
const device_mod = @import("device.zig");
const texture_mod = @import("texture.zig");
const instance_mod = @import("instance.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const log = std.log.scoped(.wgz_port);
const Instance = instance_mod.Instance;
const Device = device_mod.Device;
const Texture = texture_mod.Texture;

/// How long one acquire waits for an image before it reports `Timeout`. It keeps `FrameLoop.stop` well under its tested 500 ms, and
/// an occluded or hidden window (which gives no image) becomes a `Timeout` that `frame_loop` retries with backoff.
pub const acquire_timeout_ns: u64 = 100 * std.time.ns_per_ms;

/// The value of `currentExtent` that says the swapchain decides the size.
const extent_undefined: u32 = 0xFFFF_FFFF;

// ---------------------------------------------------------------- capabilities (pure)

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

/// What a surface can do with one adapter, in `webgpu.h` terms, plus the Vulkan numbers `configure` needs.
pub const Caps = struct {
    usages: u64 = 0,
    formats: [surface_formats.len]FormatPair = undefined,
    format_count: usize = 0,
    modes: [present_modes.len]ModePair = undefined,
    mode_count: usize = 0,
    alphas: [alpha_modes.len]AlphaPair = undefined,
    alpha_count: usize = 0,
    vulkan: vc.VkSurfaceCapabilitiesKHR = std.mem.zeroes(vc.VkSurfaceCapabilitiesKHR),

    /// Maps what the driver reported. Formats keep the driver's order, minus those `webgpu.h` has no name for and colour spaces
    /// other than `SRGB_NONLINEAR`; usages are the `webgpu.h` ones the image usage flags allow.
    pub fn of(surface: *const vc.VkSurfaceCapabilitiesKHR, formats: []const vc.VkSurfaceFormatKHR, modes: []const vc.VkPresentModeKHR) Caps {
        var out: Caps = .{ .vulkan = surface.* };
        const flags = surface.supportedUsageFlags;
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
                out.formats[out.format_count] = pair;
                out.format_count += 1;
            }
        }
        for (present_modes) |p| {
            if (std.mem.indexOfScalar(vc.VkPresentModeKHR, modes, p.vk) == null) continue;
            out.modes[out.mode_count] = p;
            out.mode_count += 1;
        }
        for (alpha_modes) |p| {
            if (surface.supportedCompositeAlpha & p.vk == 0) continue;
            out.alphas[out.alpha_count] = p;
            out.alpha_count += 1;
        }
        return out;
    }

    fn findFormat(self: *const Caps, wgpu: c.WGPUTextureFormat) ?FormatPair {
        for (self.formats[0..self.format_count]) |p| if (p.wgpu == wgpu) return p;
        return null;
    }

    fn findMode(self: *const Caps, wgpu: c.WGPUPresentMode) ?ModePair {
        for (self.modes[0..self.mode_count]) |p| if (p.wgpu == wgpu) return p;
        return null;
    }

    fn findAlpha(self: *const Caps, wgpu: c.WGPUCompositeAlphaMode) ?AlphaPair {
        for (self.alphas[0..self.alpha_count]) |p| if (p.wgpu == wgpu) return p;
        return null;
    }
};

/// What `wgpuSurfaceConfigure` asks for.
pub const Request = struct {
    format: c.WGPUTextureFormat,
    usage: u64,
    width: u32,
    height: u32,
    mode: c.WGPUPresentMode,
    alpha: c.WGPUCompositeAlphaMode,
    view_format_count: usize,
};

/// The Vulkan values a valid request resolves to.
pub const Chosen = struct { format: FormatPair, mode: ModePair, alpha: AlphaPair };

/// The result of checking a request against the capabilities: what it resolves to, or why it is invalid (formatted into the buffer
/// given to `check`).
pub const Check = union(enum) { ok: Chosen, problem: []const u8 };

/// Checks `r` against `caps`: a format, present mode and alpha mode the surface offers, usages within its usages, a non-empty
/// size and no view formats. `Undefined` present mode is FIFO and `Auto` alpha is the first supported mode.
pub fn check(buf: []u8, caps: *const Caps, r: Request) Check {
    if (r.width == 0 or r.height == 0) return .{ .problem = std.fmt.bufPrint(buf, "the size {d}x{d} has a zero dimension", .{ r.width, r.height }) catch "the size has a zero dimension" };
    if (r.view_format_count != 0) return .{ .problem = "view formats are not supported by the port" };
    if (caps.alpha_count == 0) return .{ .problem = "the surface supports no alpha mode" };
    const fmt = caps.findFormat(r.format) orelse return .{ .problem = std.fmt.bufPrint(buf, "the surface does not support the format {d}", .{r.format}) catch "the surface does not support the format" };
    if (r.usage == 0) return .{ .problem = "the usage is empty" };
    if (r.usage & ~caps.usages != 0) return .{ .problem = std.fmt.bufPrint(buf, "the usage 0x{x} has bits the surface does not support (0x{x} does)", .{ r.usage, caps.usages }) catch "the surface does not support the usage" };
    const wanted_mode: c.WGPUPresentMode = if (r.mode == c.WGPUPresentMode_Undefined) c.WGPUPresentMode_Fifo else r.mode;
    const mode = caps.findMode(wanted_mode) orelse return .{ .problem = std.fmt.bufPrint(buf, "the surface does not support the present mode {d}", .{r.mode}) catch "the surface does not support the present mode" };
    const alpha = if (r.alpha == c.WGPUCompositeAlphaMode_Auto) caps.alphas[0] else caps.findAlpha(r.alpha) orelse
        return .{ .problem = std.fmt.bufPrint(buf, "the surface does not support the alpha mode {d}", .{r.alpha}) catch "the surface does not support the alpha mode" };
    return .{ .ok = .{ .format = fmt, .mode = mode, .alpha = alpha } };
}

/// How many images a swapchain asks for: two for FIFO (the frame loop renders on demand and presents at most one frame per wake, so a
/// third would add one vsync of latency and no throughput), three for mailbox, never fewer than the surface's minimum nor more than
/// its maximum (0 means none).
pub fn imageCount(min: u32, max: u32, mode: vc.VkPresentModeKHR) u32 {
    const want: u32 = if (mode == vc.VK_PRESENT_MODE_MAILBOX_KHR) 3 else 2;
    const n = @max(min, want);
    return if (max != 0) @min(n, max) else n;
}

/// A size in pixels.
pub const Extent = struct { width: u32, height: u32 };

/// The swapchain size for a surface configured `width` by `height`: that size clamped to the surface's minimum and maximum image
/// extent (which on Windows both equal the window's client size).
pub fn chooseExtent(caps: *const vc.VkSurfaceCapabilitiesKHR, width: u32, height: u32) Extent {
    return .{
        .width = std.math.clamp(width, caps.minImageExtent.width, @max(caps.minImageExtent.width, caps.maxImageExtent.width)),
        .height = std.math.clamp(height, caps.minImageExtent.height, @max(caps.minImageExtent.height, caps.maxImageExtent.height)),
    };
}

/// The pre-transform of a swapchain: the surface's own current transform when it allows it (Android 10+ calls a swapchain with
/// any other transform suboptimal, which a rotated device would be for good), else identity, else the current transform. The
/// images are then in the surface's orientation; wgz does not expose the rotation yet, so a rotating Android host reads it from
/// the window size it passes (the surface's `currentExtent` already has width and height swapped).
pub fn chooseTransform(caps: *const vc.VkSurfaceCapabilitiesKHR) vc.VkSurfaceTransformFlagBitsKHR {
    if (caps.supportedTransforms & caps.currentTransform != 0) return caps.currentTransform;
    return if (caps.supportedTransforms & vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR != 0) vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR else caps.currentTransform;
}

/// The Vulkan image usage of a swapchain for texture usage `usage` of `r`, limited to what the surface supports (the image flags
/// of every texture include `TRANSFER_DST` for zero-fills; a surface without it cannot be cleared, and offers no copies).
pub fn imageUsage(usage: u64, r: format.Resolved, supported: vc.VkImageUsageFlags) vc.VkImageUsageFlags {
    return vk_texture.vkUsage(usage, r) & supported;
}

/// What a Vulkan acquire or present call said.
pub const Verdict = enum { success, suboptimal, timeout, out_of_date, surface_lost, device_lost, out_of_memory, unknown };

/// Classifies the result of `vk.callCode` on `vkAcquireNextImageKHR` or `vkQueuePresentKHR`.
pub fn verdictOf(result: vk.Error!vc.VkResult) Verdict {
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

/// The `getCurrentTexture` status an acquire verdict gives.
pub fn acquireStatus(v: Verdict) c.WGPUSurfaceGetCurrentTextureStatus {
    return switch (v) {
        .success => c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal,
        .suboptimal => c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal,
        .timeout => c.WGPUSurfaceGetCurrentTextureStatus_Timeout,
        .out_of_date => c.WGPUSurfaceGetCurrentTextureStatus_Outdated,
        .surface_lost => c.WGPUSurfaceGetCurrentTextureStatus_Lost,
        .device_lost, .out_of_memory, .unknown => c.WGPUSurfaceGetCurrentTextureStatus_Error,
    };
}

// ---------------------------------------------------------------- the semaphore ring

/// One acquire semaphore of a swapchain's ring. A slot is taken for an acquire, belongs to the first submission that uses the
/// acquired image, and is free again once that submission's serial has completed. Guarded by the device mutex.
pub const Slot = struct {
    semaphore: vc.VkSemaphore = null,
    state: State = .free,
    /// The serial of the submission that waited on the semaphore (`consumed` only).
    serial: u64 = 0,

    /// Where a slot is in its life.
    pub const State = enum(u8) {
        free,
        /// An acquire is using it, or the image it acquired has not been used by a submission yet.
        taken,
        /// A submission waited on it.
        consumed,
    };

    /// Whether the slot can serve a new acquire, given the serial the GPU is known to have finished.
    pub fn isFree(self: *const Slot, done_through: u64) bool {
        return switch (self.state) {
            .free => true,
            .taken => false,
            .consumed => self.serial <= done_through,
        };
    }

    /// The semaphore as the submission that uses the acquired image waits on it.
    pub fn waitSemaphore(self: *const Slot) hal.Semaphore {
        return .{ .vulkan = self.semaphore };
    }

    /// Records that the submission `serial` waits on the semaphore.
    pub fn consume(self: *Slot, serial: u64) void {
        self.state = .consumed;
        self.serial = serial;
    }
};

// ---------------------------------------------------------------- native surface

/// The `VkSurfaceKHR`. Swapchains hold it, so it outlives them (a surface may not be destroyed before the swapchains made from it).
const Native = struct {
    object: object.Object,
    instance: *Instance,
    handle: vc.VkSurfaceKHR,

    pub const kind: object.Kind = .window_surface;

    pub fn destroy(self: *Native) void {
        const inst = self.instance;
        inst.live().vulkan.fns.vkDestroySurfaceKHR.?(inst.live().vulkan.handle, self.handle, null);
        self.object.poison();
        inst.allocator().destroy(self);
        object.release(inst);
    }
};

// ---------------------------------------------------------------- swapchain

/// What a swapchain is made with.
const Params = struct {
    format: FormatPair,
    extent: Extent,
    image_count: u32,
    usage: vc.VkImageUsageFlags,
    transform: vc.VkSurfaceTransformFlagBitsKHR,
    alpha: vc.VkCompositeAlphaFlagBitsKHR,
    mode: vc.VkPresentModeKHR,
};

/// A `VkSwapchainKHR`, its images and the semaphores of its frames.
pub const Swapchain = struct {
    object: object.Object,
    device: *Device,
    native: *Native,
    handle: vc.VkSwapchainKHR,
    extent: Extent,
    /// The driver's images (at least as many as were asked for).
    images: []vc.VkImage,
    /// Acquire semaphores: one more than there are images, so that one can be in use by an acquire while every image is in flight.
    slots: []Slot,
    /// Per image: signalled by the present submission, waited on by `vkQueuePresentKHR`.
    render_done: []vc.VkSemaphore,
    /// Whether the images can be cleared (`TRANSFER_DST`), which lets a frame that drew nothing be zero-filled before it is shown.
    can_clear: bool,

    pub const kind: object.Kind = .swapchain;

    fn create(dev: *Device, native: *Native, p: Params, old: ?*Swapchain) (vk.Error || Allocator.Error)!*Swapchain {
        const gpa = dev.gpa();
        const self = try gpa.create(Swapchain);
        errdefer gpa.destroy(self);
        const info: vc.VkSwapchainCreateInfoKHR = .{
            .sType = vc.VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
            .surface = native.handle,
            .minImageCount = p.image_count,
            .imageFormat = p.format.vk,
            .imageColorSpace = vc.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
            .imageExtent = .{ .width = p.extent.width, .height = p.extent.height },
            .imageArrayLayers = 1,
            .imageUsage = p.usage,
            .imageSharingMode = vc.VK_SHARING_MODE_EXCLUSIVE,
            .preTransform = p.transform,
            .compositeAlpha = p.alpha,
            .presentMode = p.mode,
            .clipped = vc.VK_TRUE,
            .oldSwapchain = if (old) |o| o.handle else null,
        };
        var handle: vc.VkSwapchainKHR = null;
        try vk.call(dev.hal.vulkan.fns.vkCreateSwapchainKHR, .{ dev.hal.vulkan.handle, &info, null, &handle });
        errdefer dev.hal.vulkan.fns.vkDestroySwapchainKHR.?(dev.hal.vulkan.handle, handle, null);

        var count: u32 = 0;
        try vk.call(dev.hal.vulkan.fns.vkGetSwapchainImagesKHR, .{ dev.hal.vulkan.handle, handle, &count, null });
        const images = try gpa.alloc(vc.VkImage, count);
        errdefer gpa.free(images);
        try vk.call(dev.hal.vulkan.fns.vkGetSwapchainImagesKHR, .{ dev.hal.vulkan.handle, handle, &count, images.ptr });
        const slots = try gpa.alloc(Slot, count + 1);
        errdefer gpa.free(slots);
        const render_done = try gpa.alloc(vc.VkSemaphore, count);
        errdefer gpa.free(render_done);
        for (slots) |*s| s.* = .{};
        for (render_done) |*s| s.* = null;
        errdefer destroySemaphores(dev, slots, render_done);
        for (slots) |*s| s.semaphore = try makeSemaphore(dev);
        for (render_done) |*s| s.* = try makeSemaphore(dev);

        self.* = .{
            .object = .init(.swapchain),
            .device = dev,
            .native = native,
            .handle = handle,
            .extent = p.extent,
            .images = images,
            .slots = slots,
            .render_done = render_done,
            .can_clear = p.usage & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT != 0,
        };
        object.retain(dev);
        object.retain(native);
        return self;
    }

    /// Frees the swapchain once the last texture, view and submission using it is gone: waits for the queue to idle (presentation
    /// included), then destroys the semaphores, the swapchain (and with it the images) and drops the device and surface.
    pub fn destroy(self: *Swapchain) void {
        const dev = self.device;
        const native = self.native;
        dev.waitQueueIdle();
        destroySemaphores(dev, self.slots, self.render_done);
        dev.hal.vulkan.fns.vkDestroySwapchainKHR.?(dev.hal.vulkan.handle, self.handle, null);
        const gpa = dev.gpa();
        gpa.free(self.images);
        gpa.free(self.slots);
        gpa.free(self.render_done);
        self.object.poison();
        gpa.destroy(self);
        object.release(native);
        object.release(dev);
    }

    /// Takes a free slot for an acquire, after bringing the device's completed serial up to date; null when every semaphore is
    /// still waiting for its submission to finish. A loss found on the way goes to `p`.
    fn takeSlot(self: *Swapchain, p: *Pending) ?*Slot {
        const dev = self.device;
        dev.mutex.lock();
        defer dev.mutex.unlock();
        if (dev.refreshLocked()) |lost| p.loseLocked(dev, lost);
        const done = dev.doneThrough();
        for (self.slots) |*s| {
            if (!s.isFree(done)) continue;
            s.state = .taken;
            return s;
        }
        return null;
    }

    fn freeSlot(self: *Swapchain, slot: *Slot) void {
        self.device.mutex.lock();
        slot.state = .free;
        self.device.mutex.unlock();
    }
};

fn makeSemaphore(dev: *Device) vk.Error!vc.VkSemaphore {
    const info: vc.VkSemaphoreCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
    var semaphore: vc.VkSemaphore = null;
    try vk.call(dev.hal.vulkan.fns.vkCreateSemaphore, .{ dev.hal.vulkan.handle, &info, null, &semaphore });
    return semaphore;
}

fn destroySemaphores(dev: *Device, slots: []const Slot, render_done: []const vc.VkSemaphore) void {
    for (slots) |s| if (s.semaphore != null) dev.hal.vulkan.fns.vkDestroySemaphore.?(dev.hal.vulkan.handle, s.semaphore, null);
    for (render_done) |s| if (s != null) dev.hal.vulkan.fns.vkDestroySemaphore.?(dev.hal.vulkan.handle, s, null);
}

// ---------------------------------------------------------------- what is settled after the lock

/// An error to report to the device.
const Report = struct { kind: errors.Kind, message: events.Message };

/// What a call leaves for after the surface mutex is released: references to drop, a loss to deliver and an error to report. The
/// device that hears of them is held (one reference) until then.
const Pending = struct {
    current: ?*Texture = null,
    spare: ?*Texture = null,
    old: ?*Swapchain = null,
    retired: ?*Swapchain = null,
    config_device: ?*Device = null,
    lost: ?events.Entry = null,
    report: ?Report = null,
    /// The device `lost` and `report` are for (holds a reference).
    tell: ?*Device = null,

    fn hears(self: *Pending, dev: *Device) void {
        if (self.tell != null) return;
        object.retain(dev);
        self.tell = dev;
    }

    /// Records a loss that happened while the device mutex was held (the report is delivered later).
    fn loseLocked(self: *Pending, dev: *Device, entry: events.Entry) void {
        self.hears(dev);
        self.lost = self.lost orelse entry;
    }

    /// Loses the device because `what` failed with `e`.
    fn lose(self: *Pending, dev: *Device, comptime what: []const u8, e: anyerror) void {
        var entry: ?events.Entry = null;
        dev.mutex.lock();
        dev.loseOnError(what, e, &entry);
        dev.mutex.unlock();
        if (entry) |en| self.loseLocked(dev, en);
    }

    fn fail(self: *Pending, dev: *Device, kind: errors.Kind, message: events.Message) void {
        self.hears(dev);
        self.report = self.report orelse .{ .kind = kind, .message = message };
    }

    /// Delivers the loss, reports the error and drops the references; the surface mutex must be free.
    fn settle(self: *Pending, comptime op: []const u8) void {
        if (self.tell) |dev| {
            if (self.lost) |entry| dev.instance().deliver(entry, dev.lostMode());
            if (self.report) |r| dev.fail(r.kind, op, "{s}", .{r.message.text()});
            object.release(dev);
        }
        if (self.current) |t| object.release(t);
        if (self.spare) |t| object.release(t);
        if (self.old) |s| object.release(s);
        if (self.retired) |s| object.release(s);
        if (self.config_device) |d| object.release(d);
        self.* = .{};
    }
};

// ---------------------------------------------------------------- the surface

/// How a surface is configured.
const Config = struct {
    /// Held while configured.
    device: *Device,
    format: c.WGPUTextureFormat,
    resolved: format.Resolved,
    usage: u64,
    width: u32,
    height: u32,
    mode: ModePair,
};

/// The result of `getCurrentTexture`.
pub const Acquired = struct {
    status: c.WGPUSurfaceGetCurrentTextureStatus,
    /// A new reference for the caller, set for the two `Success` statuses.
    texture: ?*Texture = null,
};

/// A window surface: `webgpu.h`'s `WGPUSurface`.
pub const Surface = struct {
    object: object.Object,
    native: *Native,
    /// See the file comment. Guards everything below.
    mutex: object.Mutex = .{},
    config: ?Config = null,
    /// The swapchain of the current configuration; null while unconfigured or when the window has no area (minimised).
    swapchain: ?*Swapchain = null,
    /// A swapchain `unconfigure` left behind because textures still use it: the next swapchain must retire it (a window can have
    /// only one) and then lets go of it.
    retired: ?*Swapchain = null,
    /// The acquired, unpresented texture, which the surface holds a reference to.
    current: ?*Texture = null,
    current_suboptimal: bool = false,
    /// A present said the swapchain no longer fits (out of date or suboptimal): the next acquire is `Outdated` until a configure.
    outdated: bool = false,
    /// The window is gone (`SURFACE_LOST`): acquires say `Lost` until a configure.
    lost: bool = false,
    /// A present said the swapchain still works but no longer fits (`SUBOPTIMAL`): acquires say `SuccessSuboptimal` until a configure,
    /// and the frame loop reconfigures on its own schedule.
    suboptimal: bool = false,

    pub const kind: object.Kind = .surface;

    /// A surface for the window named by the chain of `desc` (`WGPUSurfaceSourceWindowsHWND` or
    /// `WGPUSurfaceSourceAndroidNativeWindow`, `WGPUSurfaceSourceXCBWindow`). Null when there is no such source, the platform's surface extension is missing or
    /// Vulkan refuses: creation has no device to report to.
    pub fn create(inst: *Instance, desc: ?*const c.WGPUSurfaceDescriptor) ?*Surface {
        const live = switch (inst.state) {
            .live => |*l| &l.vulkan,
            .unavailable => return null,
        };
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
        const gpa = inst.allocator();
        const native = gpa.create(Native) catch {
            live.fns.vkDestroySurfaceKHR.?(live.handle, handle, null);
            return null;
        };
        native.* = .{ .object = .init(.window_surface), .instance = inst, .handle = handle };
        const self = gpa.create(Surface) catch {
            live.fns.vkDestroySurfaceKHR.?(live.handle, handle, null);
            gpa.destroy(native);
            return null;
        };
        object.retain(inst);
        self.* = .{ .object = .init(.surface), .native = native };
        return self;
    }

    /// Frees the surface whose last reference is gone: drops the swapchain and the device, then the window surface.
    pub fn destroy(self: *Surface) void {
        var p: Pending = .{};
        self.unconfigureLocked(&p, true);
        p.settle("wgpuSurfaceRelease");
        const native = self.native;
        self.object.poison();
        native.instance.allocator().destroy(self);
        object.release(native);
    }

    // ------------------------------------------------------------ capabilities

    /// Fills `out` with what the surface offers `adapter` (arrays allocated from `gpa`, freed by `freeCapabilities`). `Error` with
    /// empty capabilities when the adapter cannot present to the surface.
    pub fn capabilities(self: *Surface, adapter: *adapter_mod.Adapter, gpa: Allocator, out: *c.WGPUSurfaceCapabilities) c_uint {
        const next = out.nextInChain;
        out.* = .{ .nextInChain = next };
        const live = &self.native.instance.live().vulkan;
        if (!adapter.hal.vulkan.desc.has_swapchain) return c.WGPUStatus_Error;
        const caps = queryAll(live, adapter, self.native) orelse return c.WGPUStatus_Error;
        const total = caps.format_count + caps.mode_count + caps.alpha_count;
        const block = gpa.alloc(c_uint, total) catch return c.WGPUStatus_Error;
        var at: usize = 0;
        for (caps.formats[0..caps.format_count]) |f| {
            block[at] = f.wgpu;
            at += 1;
        }
        for (caps.modes[0..caps.mode_count]) |m| {
            block[at] = m.wgpu;
            at += 1;
        }
        for (caps.alphas[0..caps.alpha_count]) |a| {
            block[at] = a.wgpu;
            at += 1;
        }
        out.usages = caps.usages;
        out.formatCount = caps.format_count;
        out.formats = block.ptr;
        out.presentModeCount = caps.mode_count;
        out.presentModes = block.ptr + caps.format_count;
        out.alphaModeCount = caps.alpha_count;
        out.alphaModes = block.ptr + caps.format_count + caps.mode_count;
        return c.WGPUStatus_Success;
    }

    // ------------------------------------------------------------ configure

    /// `wgpuSurfaceConfigure`: validates the request against the capabilities and replaces the swapchain. Problems are uncaptured
    /// errors of the device; the previous configuration stays when the request is invalid, and a failed swapchain leaves the
    /// surface unconfigured. A texture acquired before is expired.
    pub fn configure(self: *Surface, cfg: *const c.WGPUSurfaceConfiguration) void {
        const dev = object.cast(Device, cfg.device, "wgpuSurfaceConfigure");
        if (dev.retire()) |entry| dev.instance().deliver(entry, dev.lostMode());
        while (true) {
            var p: Pending = .{};
            self.mutex.lock();
            const again = self.configureLocked(dev, cfg, &p);
            self.mutex.unlock();
            p.settle("wgpuSurfaceConfigure");
            if (!again) return;
        }
    }

    /// One attempt of `configure`; true when the previous swapchain belonged to another device and has been handed to `p` to be
    /// destroyed first, so that the window is free for the new one.
    fn configureLocked(self: *Surface, dev: *Device, cfg: *const c.WGPUSurfaceConfiguration, p: *Pending) bool {
        if (dev.isLost()) return false;
        const native = self.native;
        const adapter = dev.adapter;
        if (dev.instance() != native.instance) {
            p.fail(dev, .validation, .init("the device and the surface belong to different instances"));
            return false;
        }
        if (!adapter.hal.vulkan.desc.has_swapchain) {
            p.fail(dev, .validation, .init("the device was created without VK_KHR_swapchain"));
            return false;
        }
        const caps = queryAll(&native.instance.live().vulkan, adapter, native) orelse {
            p.fail(dev, .validation, .init("the adapter cannot present to this surface"));
            return false;
        };
        var text: [256]u8 = undefined;
        const chosen = switch (check(&text, &caps, .{
            .format = cfg.format,
            .usage = cfg.usage,
            .width = cfg.width,
            .height = cfg.height,
            .mode = cfg.presentMode,
            .alpha = cfg.alphaMode,
            .view_format_count = cfg.viewFormatCount,
        })) {
            .ok => |ch| ch,
            .problem => |m| {
                p.fail(dev, .validation, .init(m));
                return false;
            },
        };
        const resolved = format.resolve(cfg.format, &adapter.formats) orelse {
            p.fail(dev, .validation, .print("the device cannot make textures of the format {d}", .{cfg.format}));
            return false;
        };
        if (self.swapchain orelse self.retired) |old| {
            if (old.device != dev) {
                self.unconfigureLocked(p, true);
                return true;
            }
        }

        // From here the previous configuration is gone, whatever happens.
        const old = self.swapchain orelse self.retired;
        self.takeCurrent(p);
        self.swapchain = null;
        self.retired = null;
        if (self.config) |old_cfg| p.config_device = old_cfg.device;
        self.config = null;
        self.outdated = false;
        self.lost = false;
        self.suboptimal = false;

        const extent = chooseExtent(&caps.vulkan, cfg.width, cfg.height);
        var made: ?*Swapchain = null;
        if (extent.width != 0 and extent.height != 0) {
            made = Swapchain.create(dev, native, .{
                .format = chosen.format,
                .extent = extent,
                .image_count = imageCount(caps.vulkan.minImageCount, caps.vulkan.maxImageCount, chosen.mode.vk),
                .usage = imageUsage(cfg.usage, resolved, caps.vulkan.supportedUsageFlags),
                .transform = chooseTransform(&caps.vulkan),
                .alpha = chosen.alpha.vk,
                .mode = chosen.mode.vk,
            }, old) catch |e| {
                self.retired = old;
                switch (e) {
                    error.DeviceLost => p.lose(dev, "vkCreateSwapchainKHR", e),
                    error.OutOfHostMemory, error.OutOfDeviceMemory, error.OutOfMemory => p.fail(dev, .out_of_memory, .print("cannot create the swapchain: {t}", .{e})),
                    else => p.fail(dev, .validation, .print("cannot create the swapchain: {t}", .{e})),
                }
                return false;
            };
        }
        object.retain(dev);
        self.config = .{ .device = dev, .format = cfg.format, .resolved = resolved, .usage = cfg.usage, .width = cfg.width, .height = cfg.height, .mode = chosen.mode };
        self.swapchain = made;
        // With no swapchain made (a window with no area) the old one is still the window's: the next configure retires it.
        if (made == null) self.retired = old else p.old = old;
        return false;
    }

    /// `wgpuSurfaceUnconfigure`: drops the swapchain and expires the current texture. A swapchain nothing else uses is destroyed at
    /// once; one that textures still use is kept, for the next configure to retire.
    pub fn unconfigure(self: *Surface) void {
        self.retireDevice();
        var p: Pending = .{};
        self.mutex.lock();
        self.unconfigureLocked(&p, false);
        self.mutex.unlock();
        p.settle("wgpuSurfaceUnconfigure");
        // The references that were the current texture's are gone now; whatever is left is somebody else's.
        self.mutex.lock();
        if (self.retired) |r| {
            if (r.object.refs.load(.acquire) == 1) {
                p.old = r;
                self.retired = null;
            }
        }
        self.mutex.unlock();
        p.settle("wgpuSurfaceUnconfigure");
    }

    /// Hands the current texture to `p` and marks it expired.
    fn takeCurrent(self: *Surface, p: *Pending) void {
        const t = self.current orelse return;
        t.object.setState(.destroyed);
        p.current = t;
        self.current = null;
    }

    /// Drops the configuration. The swapchain is kept as `retired` (the window belongs to it until the next one retires it, or it is
    /// destroyed); with `forget` (the surface is going away, or the next swapchain is for another device) it is let go of for good.
    /// A swapchain is destroyed with its last user either way.
    fn unconfigureLocked(self: *Surface, p: *Pending, forget: bool) void {
        self.takeCurrent(p);
        if (self.config) |cfg| p.config_device = cfg.device;
        self.config = null;
        if (forget) {
            p.old = self.swapchain;
            p.retired = self.retired;
            self.swapchain = null;
            self.retired = null;
            return;
        }
        if (self.swapchain) |sc| self.retired = sc; // at most one of the two exists at a time
        self.swapchain = null;
    }

    /// Retires what the device's queue has finished, so that an app that never polls does not pile submissions up (the frame's
    /// work is what the surface adds). A counter read: nothing waits. Runs with no lock held.
    fn retireDevice(self: *Surface) void {
        self.mutex.lock();
        const dev = if (self.config) |cfg| cfg.device else null;
        if (dev) |d| object.retain(d);
        self.mutex.unlock();
        const d = dev orelse return;
        if (d.retire()) |entry| d.instance().deliver(entry, d.lostMode());
        object.release(d);
    }

    // ------------------------------------------------------------ acquire

    /// `wgpuSurfaceGetCurrentTexture`. See the file comment for the statuses; the acquire waits at most `acquire_timeout_ns`.
    pub fn acquire(self: *Surface) Acquired {
        self.retireDevice();
        var p: Pending = .{};
        self.mutex.lock();
        const got = self.acquireLocked(&p);
        self.mutex.unlock();
        p.settle("wgpuSurfaceGetCurrentTexture");
        return got;
    }

    fn acquireLocked(self: *Surface, p: *Pending) Acquired {
        const status_error: Acquired = .{ .status = c.WGPUSurfaceGetCurrentTextureStatus_Error };
        const cfg = self.config orelse return status_error;
        const dev = cfg.device;
        if (dev.isLost()) return status_error;
        if (self.current) |t| {
            object.retain(t);
            return .{ .status = acquireStatus(if (self.current_suboptimal) .suboptimal else .success), .texture = t };
        }
        if (self.lost) return .{ .status = acquireStatus(.surface_lost) };
        const sc = self.swapchain orelse return .{ .status = acquireStatus(.out_of_date) }; // no area: minimised
        if (self.outdated) return .{ .status = acquireStatus(.out_of_date) };

        // The window's size now: gone (minimised) or changed since the swapchain was made.
        var now: vc.VkSurfaceCapabilitiesKHR = undefined;
        const live = &self.native.instance.live().vulkan;
        vk.call(live.fns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR, .{ dev.adapter.hal.vulkan.physical, self.native.handle, &now }) catch |e| return self.acquireFailed(p, dev, verdictOf(e));
        if (now.currentExtent.width == 0 and now.currentExtent.height == 0) return .{ .status = acquireStatus(.out_of_date) };
        const resized = now.currentExtent.width != extent_undefined and (now.currentExtent.width != sc.extent.width or now.currentExtent.height != sc.extent.height);

        const slot = sc.takeSlot(p) orelse return .{ .status = acquireStatus(.timeout) }; // every semaphore still waits for the GPU
        const info: texture_mod.Info = .{
            .dimension = c.WGPUTextureDimension_2D,
            .width = sc.extent.width,
            .height = sc.extent.height,
            .depth_or_layers = 1,
            .mip_levels = 1,
            .sample_count = 1,
            .format = cfg.format,
            .usage = cfg.usage,
        };
        const tex = Texture.createPresentable(dev, info, cfg.resolved) catch {
            sc.freeSlot(slot);
            p.fail(dev, .out_of_memory, .init("cannot make the surface texture: out of memory"));
            return status_error;
        };
        var index: u32 = 0;
        const verdict = verdictOf(vk.callCode(dev.hal.vulkan.fns.vkAcquireNextImageKHR, .{ dev.hal.vulkan.handle, sc.handle, acquire_timeout_ns, slot.semaphore, null, &index }));
        if (verdict != .success and verdict != .suboptimal) {
            sc.freeSlot(slot);
            p.spare = tex;
            return self.acquireFailed(p, dev, verdict);
        }
        tex.hal = .{ .vulkan = .{ .image = sc.images[index] } };
        tex.swap = .{ .chain = sc, .index = index, .slot = slot, .wait_pending = true };
        object.retain(sc);
        self.current = tex;
        self.current_suboptimal = verdict == .suboptimal or resized or self.suboptimal;
        object.retain(tex);
        return .{ .status = acquireStatus(if (self.current_suboptimal) .suboptimal else .success), .texture = tex };
    }

    /// The status of a failed acquire; remembers what the next acquire should answer and reports what needs reporting.
    fn acquireFailed(self: *Surface, p: *Pending, dev: *Device, verdict: Verdict) Acquired {
        switch (verdict) {
            .out_of_date => self.outdated = true,
            .surface_lost => self.lost = true,
            .device_lost => p.lose(dev, "vkAcquireNextImageKHR", error.DeviceLost),
            .out_of_memory => p.fail(dev, .out_of_memory, .init("cannot acquire an image: out of memory")),
            .unknown => p.fail(dev, .internal, .init("cannot acquire an image")),
            .timeout, .success, .suboptimal => {},
        }
        return .{ .status = acquireStatus(verdict) };
    }

    // ------------------------------------------------------------ present

    /// `wgpuSurfacePresent`: shows the current texture. Success even when the presentation engine reports the swapchain out of date
    /// (the picture is dropped and the next acquire is `Outdated`); an error when nothing was acquired.
    pub fn present(self: *Surface) c_uint {
        self.retireDevice();
        var p: Pending = .{};
        self.mutex.lock();
        const status = self.presentLocked(&p);
        self.mutex.unlock();
        p.settle("wgpuSurfacePresent");
        return status;
    }

    fn presentLocked(self: *Surface, p: *Pending) c_uint {
        const cfg = self.config orelse return c.WGPUStatus_Error;
        const dev = cfg.device;
        const tex = self.current orelse {
            p.fail(dev, .validation, .init("no texture was acquired from the surface, or it was presented already"));
            return c.WGPUStatus_Error;
        };
        if (dev.refusesWork()) { // lost, or no handle left to poll it: the picture is dropped
            self.takeCurrent(p);
            return c.WGPUStatus_Error;
        }
        const sc = tex.swap.?.chain;
        const index = tex.swap.?.index;

        var leftover: std.ArrayList(device_mod.Ref) = .empty;
        defer leftover.deinit(dev.gpa());
        // The queue is taken before the device mutex, and kept from the submit to the present, which is then the next thing the queue
        // does. The device mutex is free while the present waits in the driver.
        dev.queue_mutex.lock();
        dev.mutex.lock();
        const submitted = submitPresent(dev, tex, &leftover);
        var lost_entry: ?events.Entry = null;
        if (submitted) |_| {} else |e| switch (e) {
            error.OutOfMemory => {},
            else => dev.loseOnError("presenting", e, &lost_entry),
        }
        dev.mutex.unlock();
        const present_info: vc.VkPresentInfoKHR = .{
            .sType = vc.VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
            .waitSemaphoreCount = 1,
            .pWaitSemaphores = &sc.render_done[index],
            .swapchainCount = 1,
            .pSwapchains = &sc.handle,
            .pImageIndices = &index,
        };
        const result: ?vk.Error!vc.VkResult = if (submitted) |_| vk.callCode(dev.hal.vulkan.fns.vkQueuePresentKHR, .{ dev.hal.vulkan.queue, &present_info }) else |_| null;
        dev.queue_mutex.unlock();
        if (lost_entry) |en| p.loseLocked(dev, en);
        for (leftover.items) |r| r.release();
        leftover.clearRetainingCapacity();
        submitted catch |e| {
            if (e == error.OutOfMemory) {
                p.fail(dev, .out_of_memory, .init("cannot present: out of memory"));
                return c.WGPUStatus_Error; // the texture stays current: presenting again is allowed
            }
            self.takeCurrent(p);
            return c.WGPUStatus_Error;
        };

        self.takeCurrent(p);
        switch (verdictOf(result.?)) {
            .success => {},
            .suboptimal => self.suboptimal = true,
            .out_of_date => self.outdated = true,
            .surface_lost => self.lost = true,
            .device_lost => {
                p.lose(dev, "vkQueuePresentKHR", error.DeviceLost);
                return c.WGPUStatus_Error;
            },
            .out_of_memory => {
                p.fail(dev, .out_of_memory, .init("cannot present: out of memory"));
                return c.WGPUStatus_Error;
            },
            .unknown, .timeout => {
                p.fail(dev, .internal, .init("cannot present"));
                return c.WGPUStatus_Error;
            },
        }
        return c.WGPUStatus_Success;
    }
};

/// Records and submits the present of `tex` (see the file comment). Caller holds the device mutex. The references of a failed
/// submission are left in `leftover`, for the caller to release with no lock held.
fn submitPresent(dev: *Device, tex: *Texture, leftover: *std.ArrayList(device_mod.Ref)) (device_mod.SubmitError || error{OutOfMemory})!void {
    const gpa = dev.gpa();
    const node = try dev.newSubmission();
    var node_ours = true; // `Device.submitSignallingLocked` takes it over, success or not
    errdefer if (node_ours) dev.dropSubmission(node);
    try leftover.ensureTotalCapacity(gpa, 1);
    try dev.pending.refs.ensureUnusedCapacity(gpa, 1);
    const cmd = try dev.beginCommandsLocked();
    const chain = tex.swap.?.chain;
    translate.present(dev, cmd, tex, chain.can_clear, dev.submitted + 1);
    object.retain(tex);
    leftover.appendAssumeCapacity(.{ .texture = tex });
    node_ours = false;
    try dev.submitSignallingLocked(node, cmd, leftover, .{ .vulkan = chain.render_done[tex.swap.?.index] });
}

// ---------------------------------------------------------------- queries

/// Asks the driver what `native` offers `adapter`; null when the adapter's queue cannot present to it or a call fails.
fn queryAll(live: *const vk_instance.Instance, adapter: *const adapter_mod.Adapter, native: *const Native) ?Caps {
    var supported: vc.VkBool32 = 0;
    vk.call(live.fns.vkGetPhysicalDeviceSurfaceSupportKHR, .{ adapter.hal.vulkan.physical, adapter.hal.vulkan.desc.queue_family.?, native.handle, &supported }) catch return null;
    if (supported == 0) return null;
    var surface: vc.VkSurfaceCapabilitiesKHR = undefined;
    vk.call(live.fns.vkGetPhysicalDeviceSurfaceCapabilitiesKHR, .{ adapter.hal.vulkan.physical, native.handle, &surface }) catch return null;
    var formats: [64]vc.VkSurfaceFormatKHR = undefined;
    var format_count: u32 = formats.len;
    vk.call(live.fns.vkGetPhysicalDeviceSurfaceFormatsKHR, .{ adapter.hal.vulkan.physical, native.handle, &format_count, &formats }) catch return null;
    var modes: [16]vc.VkPresentModeKHR = undefined;
    var mode_count: u32 = modes.len;
    vk.call(live.fns.vkGetPhysicalDeviceSurfacePresentModesKHR, .{ adapter.hal.vulkan.physical, native.handle, &mode_count, &modes }) catch return null;
    return Caps.of(&surface, formats[0..format_count], modes[0..mode_count]);
}

/// Frees the arrays `Surface.capabilities` allocated from `gpa`.
pub fn freeCapabilities(gpa: Allocator, caps: c.WGPUSurfaceCapabilities) void {
    const total = caps.formatCount + caps.presentModeCount + caps.alphaModeCount;
    if (total == 0) return;
    const first: [*]const c_uint = caps.formats;
    gpa.free(@constCast(first[0..total]));
}
