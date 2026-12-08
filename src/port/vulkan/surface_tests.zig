//! Window surfaces, swapchains and presentation, through the exported `wgpu*` functions against `fake_vk.zig`, which models the
//! surface (its size, an occluded window), the swapchain's images (acquire, present, the images' undefined contents, out of date and
//! suboptimal), binary semaphores and the queue. The tests check what the screen would show, the layouts and waits the GPU saw,
//! and that nothing in use was destroyed; the pure parts (capability mapping, image count and extent, the result table, the
//! semaphore ring) have tests of their own at the top.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const format = @import("../format.zig");
const vk_format = @import("format.zig");
const adapter_mod = @import("../adapter.zig");
const instance_mod = @import("../instance.zig");
const device_mod = @import("../device.zig");
const texture_mod = @import("../texture.zig");
const surface_mod = @import("../surface.zig");
const vk_surface = @import("surface.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const Surface = surface_mod.Surface;
const process = c.WGPUCallbackMode_AllowProcessEvents;

// ---------------------------------------------------------------- capability mapping

test "the surface formats are the VkFormats the format table makes of the same WebGPU formats" {
    const vk_all = vk_format.formatsOf(&.{}, .{});
    for (vk_surface.surface_formats) |p| {
        const spec = format.spec(p.wgpu).?;
        try t.expectEqual(p.vk, vk_format.vkFormat(format.resolve(p.wgpu, &vk_all).?));
        try t.expect(spec.render and !spec.isDepthStencil());
    }
}

const sc_nonlinear = vc.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR;

fn fmt(f: vc.VkFormat, space: vc.VkColorSpaceKHR) vc.VkSurfaceFormatKHR {
    return .{ .format = f, .colorSpace = space };
}

fn vulkanCaps(usage: vc.VkImageUsageFlags, alpha: vc.VkCompositeAlphaFlagsKHR) vc.VkSurfaceCapabilitiesKHR {
    var caps = std.mem.zeroes(vc.VkSurfaceCapabilitiesKHR);
    caps.supportedUsageFlags = usage;
    caps.supportedCompositeAlpha = alpha;
    return caps;
}

test "capabilities keep the driver's format order and drop what webgpu.h cannot name, other colour spaces and repeats" {
    const caps = vulkanCaps(vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR);
    const formats = [_]vc.VkSurfaceFormatKHR{
        fmt(vc.VK_FORMAT_R8G8B8A8_SRGB, sc_nonlinear),
        fmt(vc.VK_FORMAT_B8G8R8A8_UNORM, vc.VK_COLOR_SPACE_HDR10_ST2084_EXT), // not SRGB_NONLINEAR
        fmt(vc.VK_FORMAT_R5G6B5_UNORM_PACK16, sc_nonlinear), // no WebGPU name
        fmt(vc.VK_FORMAT_B8G8R8A8_UNORM, sc_nonlinear),
        fmt(vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32, sc_nonlinear),
        fmt(vc.VK_FORMAT_R8G8B8A8_SRGB, sc_nonlinear), // again
        fmt(vc.VK_FORMAT_R16G16B16A16_SFLOAT, sc_nonlinear),
    };
    const out = vk_surface.capsOf(&caps, &formats, &.{vc.VK_PRESENT_MODE_FIFO_KHR});
    try t.expectEqual(@as(usize, 4), out.format_count);
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_RGBA8UnormSrgb), out.formats[0].wgpu);
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_BGRA8Unorm), out.formats[1].wgpu);
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_RGB10A2Unorm), out.formats[2].wgpu);
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_RGBA16Float), out.formats[3].wgpu);
}

test "capabilities list the present modes in webgpu.h's order and only the supported ones" {
    const caps = vulkanCaps(vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR);
    const out = vk_surface.capsOf(&caps, &.{}, &.{ vc.VK_PRESENT_MODE_MAILBOX_KHR, vc.VK_PRESENT_MODE_FIFO_KHR, vc.VK_PRESENT_MODE_SHARED_DEMAND_REFRESH_KHR });
    try t.expectEqual(@as(usize, 2), out.mode_count);
    try t.expectEqual(@as(c.WGPUPresentMode, c.WGPUPresentMode_Fifo), out.modes[0].wgpu);
    try t.expectEqual(@as(c.WGPUPresentMode, c.WGPUPresentMode_Mailbox), out.modes[1].wgpu);
    try t.expectEqual(@as(usize, 0), vk_surface.capsOf(&caps, &.{}, &.{}).mode_count);
}

test "capabilities list the alpha modes with opaque first, so that Auto is the first one the surface has" {
    const all = vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR | vc.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR | vc.VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR | vc.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR;
    var out = vk_surface.capsOf(&vulkanCaps(vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, all), &.{}, &.{});
    try t.expectEqual(@as(usize, 4), out.alpha_count);
    try t.expectEqual(@as(c.WGPUCompositeAlphaMode, c.WGPUCompositeAlphaMode_Opaque), out.alphas[0].wgpu);
    try t.expectEqual(@as(c.WGPUCompositeAlphaMode, c.WGPUCompositeAlphaMode_Inherit), out.alphas[3].wgpu);
    out = vk_surface.capsOf(&vulkanCaps(vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT, vc.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR | vc.VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR), &.{}, &.{});
    try t.expectEqual(@as(c.WGPUCompositeAlphaMode, c.WGPUCompositeAlphaMode_Premultiplied), out.alphas[0].wgpu);
}

test "capability usages follow the image usage flags; copies need TRANSFER_DST, which every texture is cleared with" {
    const color = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    const usageOf = struct {
        fn f(flags: vc.VkImageUsageFlags) u64 {
            return vk_surface.capsOf(&vulkanCaps(flags, 0), &.{}, &.{}).usages;
        }
    }.f;
    try t.expectEqual(@as(u64, c.WGPUTextureUsage_RenderAttachment), usageOf(color));
    try t.expectEqual(@as(u64, c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_TextureBinding), usageOf(color | vc.VK_IMAGE_USAGE_SAMPLED_BIT));
    try t.expectEqual(@as(u64, c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_CopyDst), usageOf(color | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT));
    // a source alone cannot be cleared first, so it is not offered
    try t.expectEqual(@as(u64, c.WGPUTextureUsage_RenderAttachment), usageOf(color | vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT));
    try t.expectEqual(@as(u64, c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_CopyDst | c.WGPUTextureUsage_CopySrc), usageOf(color | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT));
    try t.expectEqual(@as(u64, 0), usageOf(vc.VK_IMAGE_USAGE_STORAGE_BIT));
}

fn sampleCaps() surface_mod.Caps {
    return vk_surface.capsOf(
        &vulkanCaps(vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT, vc.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR | vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR),
        &.{ fmt(vc.VK_FORMAT_B8G8R8A8_UNORM, sc_nonlinear), fmt(vc.VK_FORMAT_R8G8B8A8_UNORM, sc_nonlinear) },
        &.{ vc.VK_PRESENT_MODE_FIFO_KHR, vc.VK_PRESENT_MODE_MAILBOX_KHR },
    );
}

fn request() surface_mod.Request {
    return .{
        .format = c.WGPUTextureFormat_BGRA8Unorm,
        .usage = c.WGPUTextureUsage_RenderAttachment,
        .width = 64,
        .height = 32,
        .mode = c.WGPUPresentMode_Fifo,
        .alpha = c.WGPUCompositeAlphaMode_Auto,
        .view_format_count = 0,
    };
}

fn checkProblem(r: surface_mod.Request) []const u8 {
    const Static = struct {
        var buf: [256]u8 = undefined;
    };
    const caps = sampleCaps();
    return switch (surface_mod.check(&Static.buf, &caps, r)) {
        .ok => "ok",
        .problem => |m| m,
    };
}

test "a configuration request resolves Undefined to FIFO and Auto to the first alpha mode, and rejects what the surface lacks" {
    const caps = sampleCaps();
    var buf: [256]u8 = undefined;
    const ok = surface_mod.check(&buf, &caps, request()).ok;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_B8G8R8A8_UNORM), ok.format.native);
    try t.expectEqual(@as(vc.VkPresentModeKHR, vc.VK_PRESENT_MODE_FIFO_KHR), ok.mode.native);
    try t.expectEqual(@as(vc.VkCompositeAlphaFlagBitsKHR, vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR), ok.alpha.native);
    var r = request();
    r.mode = c.WGPUPresentMode_Undefined;
    try t.expectEqual(@as(vc.VkPresentModeKHR, vc.VK_PRESENT_MODE_FIFO_KHR), surface_mod.check(&buf, &caps, r).ok.mode.native);
    r.mode = c.WGPUPresentMode_Mailbox;
    r.alpha = c.WGPUCompositeAlphaMode_Inherit;
    r.usage = c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_CopyDst;
    const second = surface_mod.check(&buf, &caps, r).ok;
    try t.expectEqual(@as(vc.VkPresentModeKHR, vc.VK_PRESENT_MODE_MAILBOX_KHR), second.mode.native);
    try t.expectEqual(@as(vc.VkCompositeAlphaFlagBitsKHR, vc.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR), second.alpha.native);

    r = request();
    r.width = 0;
    try t.expectEqualStrings("the size 0x32 has a zero dimension", checkProblem(r));
    r = request();
    r.height = 0;
    try t.expectEqualStrings("the size 64x0 has a zero dimension", checkProblem(r));
    r = request();
    r.view_format_count = 1;
    try t.expectEqualStrings("view formats are not supported by the port", checkProblem(r));
    r = request();
    r.format = c.WGPUTextureFormat_RGBA16Float;
    try t.expectEqualStrings(std.fmt.comptimePrint("the surface does not support the format {d}", .{c.WGPUTextureFormat_RGBA16Float}), checkProblem(r));
    r = request();
    r.usage = 0;
    try t.expectEqualStrings("the usage is empty", checkProblem(r));
    r.usage = c.WGPUTextureUsage_StorageBinding;
    try t.expectEqualStrings("the usage 0x8 has bits the surface does not support (0x12 does)", checkProblem(r));
    r = request();
    r.mode = c.WGPUPresentMode_Immediate;
    try t.expectEqualStrings("the surface does not support the present mode 3", checkProblem(r));
    r = request();
    r.alpha = c.WGPUCompositeAlphaMode_Premultiplied;
    try t.expectEqualStrings("the surface does not support the alpha mode 2", checkProblem(r));
    var none = caps;
    none.alpha_count = 0;
    try t.expectEqualStrings("the surface supports no alpha mode", switch (surface_mod.check(&buf, &none, request())) {
        .problem => |m| m,
        .ok => "ok",
    });
}

// ---------------------------------------------------------------- image count, extent, transform

test "image count: two for FIFO, three for mailbox, within the surface's limits" {
    const fifo = vc.VK_PRESENT_MODE_FIFO_KHR;
    const mailbox = vc.VK_PRESENT_MODE_MAILBOX_KHR;
    try t.expectEqual(@as(u32, 2), vk_surface.imageCount(1, 0, fifo));
    try t.expectEqual(@as(u32, 2), vk_surface.imageCount(2, 8, fifo));
    try t.expectEqual(@as(u32, 3), vk_surface.imageCount(3, 0, fifo)); // the surface wants more
    try t.expectEqual(@as(u32, 3), vk_surface.imageCount(2, 0, mailbox));
    try t.expectEqual(@as(u32, 2), vk_surface.imageCount(2, 2, mailbox)); // and cannot have more
    try t.expectEqual(@as(u32, 4), vk_surface.imageCount(4, 0, mailbox));
    try t.expectEqual(@as(u32, 2), vk_surface.imageCount(1, 0, vc.VK_PRESENT_MODE_IMMEDIATE_KHR));
}

test "the swapchain extent is the configured size clamped to the surface's extents" {
    var caps = std.mem.zeroes(vc.VkSurfaceCapabilitiesKHR);
    caps.minImageExtent = .{ .width = 16, .height = 8 };
    caps.maxImageExtent = .{ .width = 1024, .height = 512 };
    try t.expectEqual(surface_mod.Extent{ .width = 640, .height = 480 }, vk_surface.chooseExtent(&caps, 640, 480));
    try t.expectEqual(surface_mod.Extent{ .width = 16, .height = 8 }, vk_surface.chooseExtent(&caps, 1, 1));
    try t.expectEqual(surface_mod.Extent{ .width = 1024, .height = 512 }, vk_surface.chooseExtent(&caps, 5000, 5000));
    // a window's fixed size: min and max are the size
    caps.minImageExtent = .{ .width = 300, .height = 200 };
    caps.maxImageExtent = .{ .width = 300, .height = 200 };
    try t.expectEqual(surface_mod.Extent{ .width = 300, .height = 200 }, vk_surface.chooseExtent(&caps, 640, 480));
    // a minimised window has none
    caps.minImageExtent = .{ .width = 0, .height = 0 };
    caps.maxImageExtent = .{ .width = 0, .height = 0 };
    try t.expectEqual(surface_mod.Extent{ .width = 0, .height = 0 }, vk_surface.chooseExtent(&caps, 640, 480));
}

test "the pre-transform is identity when the surface allows it (the compositor rotates, so a rotated device shows an upright frame), else the surface's own" {
    var caps = std.mem.zeroes(vc.VkSurfaceCapabilitiesKHR);
    caps.supportedTransforms = vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR | vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR;
    caps.currentTransform = vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR;
    try t.expectEqual(@as(vc.VkSurfaceTransformFlagBitsKHR, vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR), vk_surface.chooseTransform(&caps));
    caps.currentTransform = vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
    try t.expectEqual(@as(vc.VkSurfaceTransformFlagBitsKHR, vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR), vk_surface.chooseTransform(&caps));
    caps.currentTransform = vc.VK_SURFACE_TRANSFORM_ROTATE_180_BIT_KHR;
    try t.expectEqual(@as(vc.VkSurfaceTransformFlagBitsKHR, vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR), vk_surface.chooseTransform(&caps));
    // a surface without identity: its own transform
    caps.supportedTransforms = vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR;
    caps.currentTransform = vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR;
    try t.expectEqual(@as(vc.VkSurfaceTransformFlagBitsKHR, vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR), vk_surface.chooseTransform(&caps));
}

test "a rotated surface takes an identity swapchain, and Android's suboptimal for its transform is not reported (a resize still is)" {
    var s: SRig = undefined;
    const rotated: fake.SurfaceConfig = .{ .transforms = vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR | vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR, .current_transform = vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR, .transform_suboptimal = true, .resize_out_of_date = false };
    try s.init(.{ .surface = rotated });
    s.configure(64, 64);
    try t.expectEqual(@as(u32, vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR), fake.seen.last_swapchain_transform);
    for (0..3) |_| {
        const st = s.acquire();
        try expectStatus(optimal, st);
        try t.expect(s.draw(st.texture, load_clear));
        try dt.eq(c.WGPUStatus_Success, s.present());
        port.wgpuTextureRelease(st.texture);
    }
    try t.expectEqual(@as(u32, 3), fake.seen.presents_shown);
    fake.config.surface.extent = .{ 32, 32 }; // the window changes size: that is still suboptimal
    const resized = s.acquire();
    try expectStatus(suboptimal, resized);
    port.wgpuTextureRelease(resized.texture);
    try s.deinit();

    // A swapchain made in the surface's own orientation, which then rotates: suboptimal once, until configured again.
    try s.init(.{ .surface = .{ .transforms = rotated.transforms, .transform_suboptimal = true } });
    s.configure(64, 64);
    fake.config.surface.current_transform = vc.VK_SURFACE_TRANSFORM_ROTATE_180_BIT_KHR;
    const st = s.acquire();
    try expectStatus(suboptimal, st);
    port.wgpuTextureRelease(st.texture);
    s.configure(64, 64);
    const after = s.acquire();
    try expectStatus(optimal, after);
    port.wgpuTextureRelease(after.texture);
    try s.deinit();
}

test "the image usage keeps what the surface supports, TRANSFER_DST included only when it does" {
    const r = format.resolve(c.WGPUTextureFormat_BGRA8Unorm, &format.Formats.all).?;
    const all = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_SAMPLED_BIT;
    try t.expectEqual(@as(vc.VkImageUsageFlags, vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT), vk_surface.imageUsage(c.WGPUTextureUsage_RenderAttachment, r, all));
    try t.expectEqual(@as(vc.VkImageUsageFlags, vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT), vk_surface.imageUsage(c.WGPUTextureUsage_RenderAttachment, r, vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT));
}

// ---------------------------------------------------------------- the result table

test "acquire and present results map to a verdict and a getCurrentTexture status" {
    const V = surface_mod.Verdict;
    const Case = struct { result: vk.Error!vc.VkResult, verdict: V, status: c.WGPUSurfaceGetCurrentTextureStatus };
    const cases = [_]Case{
        .{ .result = vc.VK_SUCCESS, .verdict = .success, .status = c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal },
        .{ .result = vc.VK_SUBOPTIMAL_KHR, .verdict = .suboptimal, .status = c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal },
        .{ .result = error.Timeout, .verdict = .timeout, .status = c.WGPUSurfaceGetCurrentTextureStatus_Timeout },
        .{ .result = error.NotReady, .verdict = .timeout, .status = c.WGPUSurfaceGetCurrentTextureStatus_Timeout },
        .{ .result = error.OutOfDate, .verdict = .out_of_date, .status = c.WGPUSurfaceGetCurrentTextureStatus_Outdated },
        .{ .result = error.SurfaceLost, .verdict = .surface_lost, .status = c.WGPUSurfaceGetCurrentTextureStatus_Lost },
        .{ .result = error.DeviceLost, .verdict = .device_lost, .status = c.WGPUSurfaceGetCurrentTextureStatus_Error },
        .{ .result = error.OutOfHostMemory, .verdict = .out_of_memory, .status = c.WGPUSurfaceGetCurrentTextureStatus_Error },
        .{ .result = error.OutOfDeviceMemory, .verdict = .out_of_memory, .status = c.WGPUSurfaceGetCurrentTextureStatus_Error },
        .{ .result = error.Unknown, .verdict = .unknown, .status = c.WGPUSurfaceGetCurrentTextureStatus_Error },
    };
    for (cases) |cs| {
        try t.expectEqual(cs.verdict, vk_surface.verdictOf(cs.result));
        try t.expectEqual(cs.status, surface_mod.acquireStatus(cs.verdict));
    }
}

// ---------------------------------------------------------------- the semaphore ring

test "a semaphore slot is free until taken, and after a submission used it only once that serial is done" {
    var slot: surface_mod.Slot = .{};
    try t.expect(slot.isFree(0));
    slot.state = .taken;
    try t.expect(!slot.isFree(std.math.maxInt(u64))); // an acquire, or an unsubmitted image, holds it however far the GPU is
    slot.consume(7);
    try t.expect(!slot.isFree(0));
    try t.expect(!slot.isFree(6));
    try t.expect(slot.isFree(7));
    try t.expect(slot.isFree(8));
}

// ---------------------------------------------------------------- a rig with a window

fn swapDevice() fake.Device {
    var d = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.has_swapchain = true;
    return d;
}

const hwnd_value: usize = 0x1234_0000;
const hinstance_value: usize = 0x40_0000;

var swap_storage: [1]fake.Device = undefined;

/// A device that can present, a Win32 surface on it, and helpers for a frame.
const SRig = struct {
    rig: Rig,
    surface: c.WGPUSurface,

    fn init(self: *SRig, cfg: fake.Config) !void {
        var conf = cfg;
        if (conf.devices.len == 0) {
            swap_storage[0] = swapDevice(); // the fake keeps the slice: it has to outlive this call
            conf.devices = &swap_storage;
        }
        conf.platform_surfaces = true;
        try self.rig.init(conf);
        self.surface = self.makeWin32() orelse return error.NoSurface;
    }

    fn makeWin32(self: *SRig) c.WGPUSurface {
        var src: c.WGPUSurfaceSourceWindowsHWND = .{
            .chain = .{ .sType = c.WGPUSType_SurfaceSourceWindowsHWND },
            .hinstance = @ptrFromInt(hinstance_value),
            .hwnd = @ptrFromInt(hwnd_value),
        };
        const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &src.chain };
        return port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, self.rig.inst), &desc);
    }

    fn deinit(self: *SRig) !void {
        port.wgpuSurfaceRelease(self.surface);
        try self.rig.deinit();
    }

    fn internal(self: *SRig) *Surface {
        return object.cast(Surface, self.surface, "test");
    }

    fn configureWith(self: *SRig, cfg: c.WGPUSurfaceConfiguration) void {
        port.wgpuSurfaceConfigure(self.surface, &cfg);
    }

    fn config(self: *SRig, w: u32, h: u32, mode: c.WGPUPresentMode) c.WGPUSurfaceConfiguration {
        return .{
            .device = self.rig.dev,
            .format = c.WGPUTextureFormat_BGRA8Unorm,
            .usage = c.WGPUTextureUsage_RenderAttachment,
            .width = w,
            .height = h,
            .alphaMode = c.WGPUCompositeAlphaMode_Auto,
            .presentMode = mode,
        };
    }

    fn configure(self: *SRig, w: u32, h: u32) void {
        self.configureWith(self.config(w, h, c.WGPUPresentMode_Fifo));
    }

    fn acquire(self: *SRig) c.WGPUSurfaceTexture {
        var st: c.WGPUSurfaceTexture = .{};
        port.wgpuSurfaceGetCurrentTexture(self.surface, &st);
        return st;
    }

    fn present(self: *SRig) c_uint {
        return port.wgpuSurfacePresent(self.surface);
    }

    /// Draws one render pass over `tex` and submits it; false when the submit reported an error.
    fn draw(self: *SRig, tex: c.WGPUTexture, load: c.WGPULoadOp) bool {
        const view = port.wgpuTextureCreateView(tex, null);
        defer port.wgpuTextureViewRelease(view);
        const enc = self.rig.encoder();
        tt.clearPass(&self.rig, enc, view, load, c.WGPUStoreOp_Store);
        return tt.submit(&self.rig, enc);
    }

    /// Acquire, draw, present.
    fn frame(self: *SRig, load: c.WGPULoadOp) !void {
        const st = self.acquire();
        try t.expect(st.status == c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal or st.status == c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal);
        defer port.wgpuTextureRelease(st.texture);
        try t.expect(self.draw(st.texture, load));
        try dt.eq(c.WGPUStatus_Success, self.present());
        _ = port.wgpuDevicePoll(self.rig.dev, 0, null); // as the frame loop does after every frame: recycles the command buffers
    }

    fn errorCount(self: *SRig) usize {
        return self.rig.errorCount();
    }
};

const optimal = c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal;
const suboptimal = c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal;
const timeout = c.WGPUSurfaceGetCurrentTextureStatus_Timeout;
const outdated = c.WGPUSurfaceGetCurrentTextureStatus_Outdated;
const lost = c.WGPUSurfaceGetCurrentTextureStatus_Lost;
const status_error = c.WGPUSurfaceGetCurrentTextureStatus_Error;
const load_load = c.WGPULoadOp_Load;
const load_clear = c.WGPULoadOp_Clear;
/// What `tt.clearPass` clears to, as BGRA8 bytes.
const cleared_bgra = [4]u8{ 153, 102, 51, 204 };

fn expectStatus(expected: c.WGPUSurfaceGetCurrentTextureStatus, st: c.WGPUSurfaceTexture) !void {
    try t.expectEqual(expected, st.status);
}

// ---------------------------------------------------------------- creation

test "a Win32 surface is made from the HWND chain, and an Android one from the ANativeWindow chain" {
    var s: SRig = undefined;
    try s.init(.{});
    try t.expectEqual(@as(u32, 1), fake.seen.win32_surfaces);
    try t.expectEqual(hwnd_value, fake.seen.last_window);
    try t.expectEqual(hinstance_value, fake.seen.last_hinstance);
    try t.expectEqual(@as(i32, 1), fake.seen.live_surfaces);

    var android: c.WGPUSurfaceSourceAndroidNativeWindow = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceAndroidNativeWindow }, .window = @ptrFromInt(0x7000) };
    const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &android.chain };
    const second = port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, s.rig.inst), &desc).?;
    try t.expectEqual(@as(u32, 1), fake.seen.android_surfaces);
    try t.expectEqual(@as(usize, 0x7000), fake.seen.last_window);
    try t.expectEqual(@as(i32, 2), fake.seen.live_surfaces);
    port.wgpuSurfaceRelease(second);
    try s.deinit();
}

const xcb_connection_value: usize = 0x5000;
const xcb_window_value: u32 = 0x0060_0007;

/// A surface made from an `WGPUSurfaceSourceXCBWindow` on `inst`.
fn makeXcb(inst: c.WGPUInstance) c.WGPUSurface {
    var src: c.WGPUSurfaceSourceXCBWindow = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceXCBWindow }, .connection = @ptrFromInt(xcb_connection_value), .window = xcb_window_value };
    return port.wgpuInstanceCreateSurface(inst, &.{ .nextInChain = &src.chain });
}

test "an xcb surface is made from the XCB chain: the connection and the window id reach vkCreateXcbSurfaceKHR" {
    var s: SRig = undefined;
    try s.init(.{});
    const x = makeXcb(object.handleOf(c.WGPUInstance, s.rig.inst)) orelse return error.NoSurface;
    try t.expectEqual(@as(u32, 1), fake.seen.xcb_surfaces);
    try t.expectEqual(xcb_connection_value, fake.seen.last_xcb_connection);
    try t.expectEqual(@as(usize, xcb_window_value), fake.seen.last_window);
    try t.expect(fake.seen.hasInstanceExtension("VK_KHR_xcb_surface"));
    try t.expectEqual(@as(i32, 2), fake.seen.live_surfaces);
    port.wgpuSurfaceRelease(x);
    try s.deinit();
}

test "an xcb surface needs the loader to offer VK_KHR_xcb_surface, and the driver to accept the window" {
    var plain: Rig = undefined;
    try plain.init(.{ .devices = &.{swapDevice()} });
    try t.expect(makeXcb(object.handleOf(c.WGPUInstance, plain.inst)) == null);
    try plain.deinit();
    var s: SRig = undefined;
    try s.init(.{});
    fake.config.create_surface = vc.VK_ERROR_NATIVE_WINDOW_IN_USE_KHR;
    try t.expect(makeXcb(object.handleOf(c.WGPUInstance, s.rig.inst)) == null);
    fake.config.create_surface = vc.VK_SUCCESS;
    try s.deinit();
}

test "an X window that is resized keeps its swapchain presenting: the extent follows the window, the old swapchain is suboptimal, a reconfigure fits" {
    // Measured on lavapipe over xcb: `currentExtent` is the window's size, and a swapchain of the old size still acquires and presents.
    var s: SRig = undefined;
    try s.init(.{ .surface = .{ .resize_out_of_date = false, .min_images = 3 } });
    port.wgpuSurfaceRelease(s.surface);
    s.surface = makeXcb(object.handleOf(c.WGPUInstance, s.rig.inst)) orelse return error.NoSurface;
    s.configure(640, 480);
    try s.frame(load_clear);
    fake.config.surface.extent = .{ 800, 600 };
    const st = s.acquire();
    try expectStatus(suboptimal, st);
    try t.expectEqual(@as(u32, 640), port.wgpuTextureGetWidth(st.texture));
    port.wgpuTextureRelease(st.texture);
    s.configure(800, 600);
    try t.expectEqual([2]u32{ 800, 600 }, fake.seen.last_swapchain_extent);
    try s.frame(load_clear);
    try s.deinit();
}

test "a surface descriptor with no usable source, a missing platform extension or a refusing driver makes no surface" {
    var s: SRig = undefined;
    try s.init(.{});
    const inst = object.handleOf(c.WGPUInstance, s.rig.inst);
    // no chain, and a chain that names a window system the port has no extension for
    try t.expect(port.wgpuInstanceCreateSurface(inst, &.{}) == null);
    var metal: c.WGPUSurfaceSourceMetalLayer = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceMetalLayer } };
    try t.expect(port.wgpuInstanceCreateSurface(inst, &.{ .nextInChain = &metal.chain }) == null);
    // the driver says no
    fake.config.create_surface = vc.VK_ERROR_NATIVE_WINDOW_IN_USE_KHR;
    try t.expect(s.makeWin32() == null);
    fake.config.create_surface = vc.VK_SUCCESS;
    try t.expectEqual(@as(i32, 1), fake.seen.live_surfaces);
    try s.deinit();

    // the loader offers no platform surface extensions (the fake's default)
    var plain: Rig = undefined;
    try plain.init(.{ .devices = &.{swapDevice()} });
    var hwnd: c.WGPUSurfaceSourceWindowsHWND = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceWindowsHWND }, .hwnd = @ptrFromInt(hwnd_value) };
    try t.expect(port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, plain.inst), &.{ .nextInChain = &hwnd.chain }) == null);
    var android: c.WGPUSurfaceSourceAndroidNativeWindow = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceAndroidNativeWindow }, .window = @ptrFromInt(0x7000) };
    try t.expect(port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, plain.inst), &.{ .nextInChain = &android.chain }) == null);
    try plain.deinit();
}

test "an instance without a Vulkan loader makes no surface" {
    fake.reset(.{ .hidden = &.{"vkCreateInstance"} });
    const inst = try dt.newInstance();
    var hwnd: c.WGPUSurfaceSourceWindowsHWND = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceWindowsHWND }, .hwnd = @ptrFromInt(hwnd_value) };
    try t.expect(port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, inst), &.{ .nextInChain = &hwnd.chain }) == null);
    inst.releasePublic();
}

// ---------------------------------------------------------------- capabilities

test "GetCapabilities reports the formats, present modes, alpha modes and usages, and FreeMembers returns them" {
    var s: SRig = undefined;
    try s.init(.{});
    var caps: c.WGPUSurfaceCapabilities = .{};
    try dt.eq(c.WGPUStatus_Success, port.wgpuSurfaceGetCapabilities(s.surface, s.rig.adapter, &caps));
    try t.expectEqual(@as(u64, c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_TextureBinding | c.WGPUTextureUsage_CopyDst | c.WGPUTextureUsage_CopySrc), caps.usages);
    try t.expectEqual(@as(usize, 2), caps.formatCount);
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_BGRA8Unorm), caps.formats[0]);
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_RGBA8Unorm), caps.formats[1]);
    try t.expectEqual(@as(usize, 3), caps.presentModeCount);
    try t.expectEqual(@as(c.WGPUPresentMode, c.WGPUPresentMode_Fifo), caps.presentModes[0]);
    try t.expectEqual(@as(c.WGPUPresentMode, c.WGPUPresentMode_Immediate), caps.presentModes[1]);
    try t.expectEqual(@as(c.WGPUPresentMode, c.WGPUPresentMode_Mailbox), caps.presentModes[2]);
    try t.expectEqual(@as(usize, 2), caps.alphaModeCount);
    try t.expectEqual(@as(c.WGPUCompositeAlphaMode, c.WGPUCompositeAlphaMode_Opaque), caps.alphaModes[0]);
    try t.expectEqual(@as(c.WGPUCompositeAlphaMode, c.WGPUCompositeAlphaMode_Inherit), caps.alphaModes[1]);
    port.wgpuSurfaceCapabilitiesFreeMembers(caps);
    try s.deinit();
}

test "GetCapabilities with nothing to report frees cleanly, and an adapter that cannot present is an error with empty capabilities" {
    var s: SRig = undefined;
    try s.init(.{ .surface = .{ .formats = &.{}, .modes = &.{}, .alpha = 0, .usage = 0 } });
    var caps: c.WGPUSurfaceCapabilities = .{};
    try dt.eq(c.WGPUStatus_Success, port.wgpuSurfaceGetCapabilities(s.surface, s.rig.adapter, &caps));
    try t.expectEqual(@as(usize, 0), caps.formatCount + caps.presentModeCount + caps.alphaModeCount);
    port.wgpuSurfaceCapabilitiesFreeMembers(caps);

    fake.config.surface.supported = false; // the queue family cannot present to this window
    var again: c.WGPUSurfaceCapabilities = .{ .usages = 5, .formatCount = 3 };
    try dt.eq(c.WGPUStatus_Error, port.wgpuSurfaceGetCapabilities(s.surface, s.rig.adapter, &again));
    try t.expectEqual(@as(usize, 0), again.formatCount);
    try t.expectEqual(@as(u64, 0), again.usages);
    port.wgpuSurfaceCapabilitiesFreeMembers(again);
    try s.deinit();

    var plain: Rig = undefined; // an adapter without VK_KHR_swapchain
    try plain.init(.{ .platform_surfaces = true });
    var hwnd: c.WGPUSurfaceSourceWindowsHWND = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceWindowsHWND }, .hwnd = @ptrFromInt(hwnd_value) };
    const surface = port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, plain.inst), &.{ .nextInChain = &hwnd.chain }).?;
    var none: c.WGPUSurfaceCapabilities = .{};
    try dt.eq(c.WGPUStatus_Error, port.wgpuSurfaceGetCapabilities(surface, plain.adapter, &none));
    port.wgpuSurfaceRelease(surface);
    try plain.deinit();
}

// ---------------------------------------------------------------- configure

test "configure makes a two-image FIFO swapchain of the window's size, with the ring's semaphores, and unconfigure destroys it, on both queue paths" {
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        const timeline: i32 = @intFromBool(!fallback); // the 1.1 path has fences instead
        var s: SRig = undefined;
        try s.init(.{});
        s.configure(640, 480);
        try t.expectEqual(@as(usize, 0), s.errorCount());
        try t.expectEqual(@as(u32, 1), fake.seen.swapchain_creates);
        try t.expectEqual(@as(u32, 2), fake.seen.last_swapchain_images);
        try t.expectEqual([2]u32{ 640, 480 }, fake.seen.last_swapchain_extent);
        try t.expectEqual(@as(u32, vc.VK_FORMAT_B8G8R8A8_UNORM), fake.seen.last_swapchain_format);
        try t.expectEqual(@as(u32, vc.VK_PRESENT_MODE_FIFO_KHR), fake.seen.last_swapchain_mode);
        try t.expectEqual(@as(u32, vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR), fake.seen.last_swapchain_alpha);
        try t.expectEqual(@as(u32, vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR), fake.seen.last_swapchain_transform);
        try t.expectEqual(@as(u32, vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT), fake.seen.last_swapchain_usage);
        try t.expect(!fake.seen.last_swapchain_had_old);
        // the timeline (1.3 path), three acquire semaphores (images + 1) and one render-finished semaphore per image
        try t.expectEqual(timeline + 3 + 2, fake.seen.live_semaphores);
        port.wgpuSurfaceUnconfigure(s.surface);
        try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
        try t.expectEqual(timeline, fake.seen.live_semaphores);
        try s.deinit();
    }
}

test "mailbox asks for three images, a driver that makes more is used whole, and a surface limit is respected" {
    var s: SRig = undefined;
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        try s.init(.{ .extra_images = 1, .surface = .{ .max_images = 3 } });
        s.configureWith(s.config(64, 64, c.WGPUPresentMode_Mailbox));
        try t.expectEqual(@as(u32, 3), fake.seen.last_swapchain_images);
        try t.expectEqual(@as(usize, 4), fake.swapchainImageCount(0)); // the driver made one more
        // and the ring follows what it made, beside the 1.3 path's timeline
        try t.expectEqual(@as(i32, @intFromBool(!fallback)) + 5 + 4, fake.seen.live_semaphores);
        try s.deinit();
    }

    try s.init(.{ .surface = .{ .min_images = 4, .max_images = 4 } });
    s.configure(64, 64);
    try t.expectEqual(@as(u32, 4), fake.seen.last_swapchain_images);
    try s.deinit();
}

test "a swapchain that decides its own size gets the configured one clamped, and a surface may ask for another pre-transform" {
    var s: SRig = undefined;
    try s.init(.{ .surface = .{ .extent_fixed = false, .min_extent = .{ 100, 100 }, .max_extent = .{ 800, 600 }, .transforms = vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR, .current_transform = vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR } });
    s.configure(2000, 50);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    try t.expectEqual([2]u32{ 800, 100 }, fake.seen.last_swapchain_extent);
    try t.expectEqual(@as(u32, vc.VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR), fake.seen.last_swapchain_transform);
    const st = s.acquire();
    try expectStatus(optimal, st); // no fixed window size to disagree with
    try t.expectEqual(@as(u32, 800), port.wgpuTextureGetWidth(st.texture));
    try t.expectEqual(@as(u32, 100), port.wgpuTextureGetHeight(st.texture));
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

test "configure rejects what the surface cannot do with an uncaptured validation error and keeps the previous configuration" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    const Case = struct { mutate: *const fn (*c.WGPUSurfaceConfiguration) void, message: []const u8 };
    const cases = [_]Case{
        .{ .mutate = struct {
            fn f(cfg: *c.WGPUSurfaceConfiguration) void {
                cfg.width = 0;
            }
        }.f, .message = "In wgpuSurfaceConfigure: the size 0x480 has a zero dimension" },
        .{ .mutate = struct {
            fn f(cfg: *c.WGPUSurfaceConfiguration) void {
                cfg.format = c.WGPUTextureFormat_RGBA16Float;
            }
        }.f, .message = std.fmt.comptimePrint("In wgpuSurfaceConfigure: the surface does not support the format {d}", .{c.WGPUTextureFormat_RGBA16Float}) },
        .{ .mutate = struct {
            fn f(cfg: *c.WGPUSurfaceConfiguration) void {
                cfg.usage = c.WGPUTextureUsage_StorageBinding;
            }
        }.f, .message = "In wgpuSurfaceConfigure: the usage 0x8 has bits the surface does not support (0x17 does)" },
        .{ .mutate = struct {
            fn f(cfg: *c.WGPUSurfaceConfiguration) void {
                cfg.presentMode = c.WGPUPresentMode_FifoRelaxed;
            }
        }.f, .message = "In wgpuSurfaceConfigure: the surface does not support the present mode 2" },
        .{ .mutate = struct {
            fn f(cfg: *c.WGPUSurfaceConfiguration) void {
                cfg.alphaMode = c.WGPUCompositeAlphaMode_Premultiplied;
            }
        }.f, .message = "In wgpuSurfaceConfigure: the surface does not support the alpha mode 2" },
        .{ .mutate = struct {
            fn f(cfg: *c.WGPUSurfaceConfiguration) void {
                cfg.viewFormatCount = 1;
            }
        }.f, .message = "In wgpuSurfaceConfigure: view formats are not supported by the port" },
    };
    for (cases, 1..) |cs, n| {
        var cfg = s.config(640, 480, c.WGPUPresentMode_Fifo);
        cs.mutate(&cfg);
        s.configureWith(cfg);
        try t.expectEqual(n, s.errorCount());
        try t.expectEqualStrings(cs.message, s.rig.lastError());
    }
    // nothing was touched: still the first swapchain, and frames still work
    try t.expectEqual(@as(u32, 1), fake.seen.swapchain_creates);
    try s.frame(load_clear);
    try s.deinit();
}

test "configure on a device that cannot present, or an adapter whose queue cannot present to the window, is an error" {
    var plain: Rig = undefined; // no VK_KHR_swapchain
    try plain.init(.{ .platform_surfaces = true });
    var hwnd: c.WGPUSurfaceSourceWindowsHWND = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceWindowsHWND }, .hwnd = @ptrFromInt(hwnd_value) };
    const surface = port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, plain.inst), &.{ .nextInChain = &hwnd.chain }).?;
    const cfg: c.WGPUSurfaceConfiguration = .{ .device = plain.dev, .format = c.WGPUTextureFormat_BGRA8Unorm, .usage = c.WGPUTextureUsage_RenderAttachment, .width = 8, .height = 8, .presentMode = c.WGPUPresentMode_Fifo };
    port.wgpuSurfaceConfigure(surface, &cfg);
    try t.expectEqual(@as(usize, 1), plain.errorCount());
    try t.expectEqualStrings("In wgpuSurfaceConfigure: the device was created without VK_KHR_swapchain", plain.lastError());
    port.wgpuSurfaceRelease(surface);
    try plain.deinit();

    var s: SRig = undefined;
    try s.init(.{ .surface = .{ .supported = false } });
    s.configure(8, 8);
    try t.expectEqualStrings("In wgpuSurfaceConfigure: the adapter cannot present to this surface", s.rig.lastError());
    try t.expectEqual(@as(u32, 0), fake.seen.swapchain_creates);
    try s.deinit();
}

test "a device of another instance cannot configure the surface" {
    var s: SRig = undefined;
    try s.init(.{});
    var other: dt.Stack = undefined;
    try other.init(null);
    const handle = object.handleOf(c.WGPUDevice, other.device);
    var cfg = s.config(8, 8, c.WGPUPresentMode_Fifo);
    cfg.device = handle;
    s.configureWith(cfg);
    try t.expectEqual(@as(usize, 1), other.dev_result.errors);
    try t.expectEqualStrings("In wgpuSurfaceConfigure: the device and the surface belong to different instances", other.dev_result.error_text[0..other.dev_result.error_len]);
    object.release(other.device);
    object.release(other.adapter);
    other.inst.releasePublic();
    try s.deinit();
}

test "configure makes the device's format unusable if the device cannot make textures of it" {
    var d = swapDevice();
    d.desc.format_props.set(vc.VK_FORMAT_B8G8R8A8_UNORM, 0);
    var s: SRig = undefined;
    try s.init(.{ .devices = &.{d} });
    s.configure(8, 8);
    try t.expectEqualStrings("In wgpuSurfaceConfigure: the device cannot make textures of the format 27", s.rig.lastError());
    try s.deinit();
}

test "a failed swapchain leaves the surface unconfigured, and says why by the kind of failure" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    fake.config.create_swapchain = vc.VK_ERROR_NATIVE_WINDOW_IN_USE_KHR;
    s.configure(640, 480);
    try t.expectEqualStrings("In wgpuSurfaceConfigure: cannot create the swapchain: Unknown", s.rig.lastError());
    const st = s.acquire();
    try expectStatus(status_error, st); // unconfigured
    try t.expect(st.texture == null);
    fake.config.create_swapchain = vc.VK_ERROR_OUT_OF_DEVICE_MEMORY;
    s.configure(640, 480);
    try t.expectEqualStrings("In wgpuSurfaceConfigure: cannot create the swapchain: OutOfDeviceMemory", s.rig.lastError());
    try t.expectEqual(@as(usize, 2), s.errorCount());
    // the old swapchain was not given up: recovery works and retires it
    fake.config.create_swapchain = vc.VK_SUCCESS;
    s.configure(640, 480);
    try t.expectEqual(@as(usize, 2), s.errorCount());
    try t.expect(fake.seen.last_swapchain_had_old);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try s.frame(load_clear);
    try s.deinit();
}

test "a semaphore that cannot be made fails the swapchain and leaves nothing behind, on both queue paths" {
    var s: SRig = undefined;
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        try s.init(.{});
        for ([_]u32{ 0, 2, 4 }) |at| { // an acquire semaphore, the last one, a render-finished one
            fake.config.fail_binary_semaphore_at = fake.seen.binary_semaphores + at;
            s.configure(64, 64);
            try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
            try t.expectEqual(@as(i32, @intFromBool(!fallback)), fake.seen.live_semaphores); // the 1.3 path's timeline only
        }
        fake.config.fail_binary_semaphore_at = null;
        s.configure(64, 64);
        try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
        try s.deinit();
    }
}

test "a device lost while creating the swapchain reports the loss once" {
    var s: SRig = undefined;
    try s.init(.{});
    fake.config.create_swapchain = vc.VK_ERROR_DEVICE_LOST;
    s.configure(64, 64);
    s.rig.pump();
    try t.expectEqual(@as(usize, 1), s.rig.dev_result.lost_calls);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    fake.config.create_swapchain = vc.VK_SUCCESS;
    s.configure(64, 64); // a lost device says nothing more
    try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    try s.deinit();
}

test "reconfiguring retires the old swapchain with oldSwapchain, destroys it once the queue is idle and nothing uses it" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    const idle0 = fake.seen.queue_idle_waits;
    s.configure(640, 480);
    try t.expect(fake.seen.last_swapchain_had_old);
    try t.expectEqual(@as(u32, 2), fake.seen.swapchain_creates);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try t.expect(fake.seen.queue_idle_waits > idle0); // presentation may be in flight: the queue is waited on before the old one goes
    try s.deinit();
}

test "a swapchain that textures still use outlives a reconfigure, retired, and goes with its last view" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    const st = s.acquire();
    const view = port.wgpuTextureCreateView(st.texture, null);
    s.configure(640, 480); // expires the texture; the first swapchain lives on for the view
    try t.expectEqual(@as(i32, 2), fake.seen.live_swapchains);
    try t.expect(fake.swapchainRetired(0));
    try t.expect(!fake.swapchainRetired(1));
    const idle = fake.seen.queue_idle_waits;
    port.wgpuTextureRelease(st.texture);
    try t.expectEqual(@as(i32, 2), fake.seen.live_swapchains); // the view holds the texture
    port.wgpuTextureViewRelease(view);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try t.expect(fake.seen.queue_idle_waits > idle);
    try s.deinit();
}

test "unconfigure expires the texture, keeps a swapchain that is in use for the next configure to retire, and acquire fails until then" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    const st = s.acquire();
    const view = port.wgpuTextureCreateView(st.texture, null);
    port.wgpuSurfaceUnconfigure(s.surface);
    try expectStatus(status_error, s.acquire());
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains); // the view still uses it
    try dt.eq(c.WGPUStatus_Error, s.present());
    // the window is still tied to it: the next swapchain must retire it, and does
    s.configure(640, 480);
    try t.expect(fake.seen.last_swapchain_had_old);
    try t.expectEqual(@as(usize, 0), s.errorCount()); // an unconfigured surface has no device to tell
    try t.expectEqual(@as(i32, 2), fake.seen.live_swapchains);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(st.texture);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    port.wgpuSurfaceUnconfigure(s.surface);
    port.wgpuSurfaceUnconfigure(s.surface); // nothing to do
    try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
    try s.deinit();
}

test "a surface released while its textures are in use leaves the swapchain and the window to the last of them" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    const st = s.acquire();
    const view = port.wgpuTextureCreateView(st.texture, null);
    port.wgpuSurfaceRelease(s.surface);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try t.expectEqual(@as(i32, 1), fake.seen.live_surfaces); // the swapchain keeps the VkSurfaceKHR
    port.wgpuTextureRelease(st.texture);
    port.wgpuTextureViewRelease(view);
    try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
    try t.expectEqual(@as(i32, 0), fake.seen.live_surfaces);
    try s.rig.deinit();
}

test "a configured surface keeps the device alive after every handle to it is released" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    try s.frame(load_clear);
    port.wgpuQueueRelease(s.rig.queue);
    port.wgpuDeviceRelease(s.rig.dev);
    port.wgpuAdapterRelease(s.rig.adapter);
    try t.expectEqual(@as(i32, 1), fake.seen.live_devices);
    port.wgpuSurfaceRelease(s.surface);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, s.rig.inst));
    try bt.expectNothingLive();
}

// ---------------------------------------------------------------- a frame

test "a frame: the first submit waits for the acquire semaphore, the present transitions the image and shows what was drawn, on both queue paths" {
    for (dt.queue_paths) |fallback| {
        dt.usePath(fallback);
        defer dt.usePath(null);
        var s: SRig = undefined;
        try s.init(.{});
        s.configure(640, 480);
        const st = s.acquire();
        try expectStatus(optimal, st);
        try t.expectEqual(@as(u32, 640), port.wgpuTextureGetWidth(st.texture));
        try t.expectEqual(@as(u32, 480), port.wgpuTextureGetHeight(st.texture));
        try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_BGRA8Unorm), port.wgpuTextureGetFormat(st.texture));
        try t.expectEqual(@as(u32, 1), fake.seen.acquires);
        try t.expectEqual(surface_mod.acquire_timeout_ns, fake.seen.acquire_timeout_ns);
        try t.expectEqual(@as(u64, 100_000_000), fake.seen.acquire_timeout_ns);

        try t.expect(s.draw(st.texture, load_clear));
        try t.expectEqual(@as(u32, 1), fake.seen.last_submit_waits); // the draw waits for the image
        const image = fake.swapchainImage(0, fake.seen.last_acquired_image);
        try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL), fake.imageLayout(image));

        try dt.eq(c.WGPUStatus_Success, s.present());
        try t.expectEqual(@as(u32, 0), fake.seen.last_submit_waits); // the present submit has nothing left to wait for
        try t.expectEqual(@as(u32, 1), fake.seen.binary_signals); // and signals the image's render-finished semaphore
        try t.expectEqual(@as(u32, 1), fake.seen.presents);
        try t.expectEqual(@as(u32, 1), fake.seen.presents_shown);
        try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR), fake.imageLayout(image));
        try t.expectEqualSlices(u8, &cleared_bgra, fake.seen.shown_pixels[0..4]);
        try t.expectEqualStrings("displayed", fake.swapchainImageState(0, fake.seen.last_present_image));
        // two image barriers: into the attachment layout from UNDEFINED, and on to PRESENT_SRC after the colour writes
        try t.expectEqual(@as(u32, 2), fake.seen.image_barriers);
        const into = fake.imageBarrier(0);
        try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_UNDEFINED), into.old);
        try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL), into.new);
        // the transition chains to the wait on the acquire semaphore (ALL_COMMANDS): presentation is done with the image first
        try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT), into.src_stage);
        const out = fake.imageBarrier(1);
        try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL), out.old);
        try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR), out.new);
        try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT), out.src_stage);
        try t.expect(out.src_access & vc.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT != 0);
        port.wgpuTextureRelease(st.texture);
        try s.deinit();
    }
}

test "the contents of an acquired image are undefined: a load becomes a clear to zero, every time the image comes round" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    for (0..5) |n| {
        const clears = gpu.log.pass_clears;
        try s.frame(load_load);
        try t.expectEqual(clears + 1, gpu.log.pass_clears); // the LOAD was rewritten to a clear
        try t.expectEqualSlices(u8, &@as([16]u8, @splat(0)), &fake.seen.shown_pixels); // not the 0xAA the image held, nor the last frame
        try t.expectEqual(@as(u32, @intCast(n % 2)), fake.seen.last_present_image); // two images take turns
    }
    try t.expectEqual(@as(u32, 5), fake.seen.presents_shown);
    try s.deinit();
}

test "a frame that draws nothing is shown zero-filled, not as whatever the image held" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const st = s.acquire();
    try dt.eq(c.WGPUStatus_Success, s.present());
    try t.expectEqual(@as(u32, 1), fake.seen.last_submit_waits); // this submit takes the acquire semaphore
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0)), &fake.seen.shown_pixels);
    try t.expectEqual(@as(u32, 2), fake.seen.image_barriers); // UNDEFINED to the clear's layout, then to PRESENT_SRC
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL), fake.imageBarrier(0).new);
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT), fake.imageBarrier(0).src_stage);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL), fake.imageBarrier(1).old);
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

test "a swapchain whose images cannot be cleared presents what the frame drew, and a frame that drew nothing just changes layout" {
    var s: SRig = undefined;
    try s.init(.{ .surface = .{ .usage = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT } });
    s.configure(64, 64);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT), fake.seen.last_swapchain_usage);
    try s.frame(load_clear);
    try t.expectEqualSlices(u8, &cleared_bgra, fake.seen.shown_pixels[0..4]);
    const st = s.acquire();
    try dt.eq(c.WGPUStatus_Success, s.present());
    try t.expectEqual(@as(u32, 0), gpu.log.clears);
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

test "getCurrentTexture returns the same texture until it is presented, even if the caller let it go" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const a = s.acquire();
    const b = s.acquire();
    try t.expect(a.texture == b.texture);
    try expectStatus(optimal, b);
    try t.expectEqual(@as(u32, 1), fake.seen.acquires);
    port.wgpuTextureRelease(a.texture);
    port.wgpuTextureRelease(b.texture);
    // dropped without presenting, as frame_loop does when it cannot make a view: the image is not lost
    const again = s.acquire();
    try t.expect(again.texture == a.texture);
    try t.expectEqual(@as(u32, 1), fake.seen.acquires);
    try t.expect(s.draw(again.texture, load_clear));
    try dt.eq(c.WGPUStatus_Success, s.present());
    try t.expectEqual(@as(u32, 1), fake.seen.presents_shown);
    // and the next frame is a new image
    const next = s.acquire();
    try t.expect(next.texture != a.texture);
    try t.expectEqual(@as(u32, 2), fake.seen.acquires);
    port.wgpuTextureRelease(next.texture);
    port.wgpuTextureRelease(again.texture);
    try s.deinit();
}

test "presenting with nothing acquired, or twice, is a validation error" {
    var s: SRig = undefined;
    try s.init(.{});
    try dt.eq(c.WGPUStatus_Error, s.present()); // not configured: no device to tell
    try t.expectEqual(@as(usize, 0), s.errorCount());
    s.configure(64, 64);
    try dt.eq(c.WGPUStatus_Error, s.present());
    try t.expectEqual(@as(usize, 1), s.errorCount());
    try t.expectEqualStrings("In wgpuSurfacePresent: no texture was acquired from the surface, or it was presented already", s.rig.lastError());
    try s.frame(load_clear);
    try dt.eq(c.WGPUStatus_Error, s.present());
    try t.expectEqual(@as(usize, 2), s.errorCount());
    try s.deinit();
}

test "a presented texture is expired: a command that uses it is a validation error" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const st = s.acquire();
    try t.expect(s.draw(st.texture, load_clear));
    try dt.eq(c.WGPUStatus_Success, s.present());
    const before = s.errorCount();
    try t.expect(!s.draw(st.texture, load_clear));
    try t.expectEqual(before + 1, s.errorCount());
    try t.expect(std.mem.indexOf(u8, s.rig.lastError(), "texture was destroyed") != null);
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

test "a surface texture can be used in copies: its acquire semaphore goes to the first submission whatever that is" {
    var s: SRig = undefined;
    try s.init(.{ .surface = .{} });
    var cfg = s.config(4, 4, c.WGPUPresentMode_Fifo);
    cfg.usage = c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_CopyDst | c.WGPUTextureUsage_CopySrc;
    s.configureWith(cfg);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    const st = s.acquire();
    // a writeTexture is a pending write: it goes out with the next submission, which waits for the image
    const data = tt.pattern(64);
    tt.writeTex(&s.rig, tt.copyTex(st.texture, 0, 0, 0, 0), &data, tt.layout(0, 16, 4), tt.extent(4, 4, 1));
    // reading it back needs a submission of its own
    const out = s.rig.buffer(tt.buf_dst | tt.map_read, 256 * 4);
    const enc = s.rig.encoder();
    const src = tt.copyTex(st.texture, 0, 0, 0, 0);
    const dst = tt.copyBuf(out, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &tt.extent(4, 4, 1));
    try t.expect(tt.submit(&s.rig, enc));
    try t.expectEqual(@as(u32, 1), fake.seen.submit_waits);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    try dt.eq(c.WGPUStatus_Success, s.present());
    try t.expectEqual(@as(u32, 1), fake.seen.submit_waits); // taken once
    port.wgpuBufferRelease(out);
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

// ---------------------------------------------------------------- hidden, resized, out of date

test "a hidden window gives no image: acquire times out at 100 ms with no texture, leaks no semaphore, and works again when shown" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    fake.config.surface.occluded = true;
    for (0..10) |_| {
        const st = s.acquire();
        try expectStatus(timeout, st);
        try t.expect(st.texture == null);
        try t.expectEqual(@as(u64, 100_000_000), fake.seen.acquire_timeout_ns);
    }
    try t.expectEqual(@as(u32, 10), fake.seen.acquire_timeouts);
    for (s.internal().swapchain.?.slots) |slot| try t.expectEqual(surface_mod.Slot.State.free, slot.state);
    fake.config.surface.occluded = false;
    try s.frame(load_clear); // the owed frame goes out at last
    try t.expectEqual(@as(u32, 1), fake.seen.presents_shown);
    try s.deinit();
}

test "a resized window is out of date until the surface is reconfigured to its size" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    try s.frame(load_clear);
    fake.config.surface.extent = .{ 800, 600 };
    var st = s.acquire();
    try expectStatus(outdated, st);
    try t.expect(st.texture == null);
    const acquires = fake.seen.acquires;
    try expectStatus(outdated, s.acquire());
    try t.expectEqual(acquires, fake.seen.acquires); // remembered: the driver is not asked again
    s.configure(800, 600);
    try t.expectEqual([2]u32{ 800, 600 }, fake.seen.last_swapchain_extent);
    st = s.acquire();
    try expectStatus(optimal, st);
    try t.expectEqual(@as(u32, 800), port.wgpuTextureGetWidth(st.texture));
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

test "a window that is resized but whose driver copes is suboptimal, and the frame still shows" {
    var s: SRig = undefined;
    try s.init(.{ .surface = .{ .resize_out_of_date = false } });
    s.configure(640, 480);
    fake.config.surface.extent = .{ 800, 600 };
    const st = s.acquire();
    try expectStatus(suboptimal, st);
    try t.expectEqual(@as(u32, 640), port.wgpuTextureGetWidth(st.texture));
    const again = s.acquire(); // the same texture, the same verdict
    try expectStatus(suboptimal, again);
    try t.expect(again.texture == st.texture);
    port.wgpuTextureRelease(again.texture);
    try t.expect(s.draw(st.texture, load_clear));
    port.wgpuTextureRelease(st.texture);
    try dt.eq(c.WGPUStatus_Success, s.present());
    try t.expectEqual(@as(u32, 1), fake.seen.presents_shown);
    try s.deinit();
}

test "a suboptimal acquire or present from the driver: the frame is drawn, and the surface stays suboptimal (not outdated) until configured" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    fake.config.acquire_result = vc.VK_SUBOPTIMAL_KHR;
    const st = s.acquire();
    try expectStatus(suboptimal, st);
    try t.expect(st.texture != null);
    fake.config.acquire_result = vc.VK_SUCCESS;
    try t.expect(s.draw(st.texture, load_clear));
    fake.config.present_result = vc.VK_SUBOPTIMAL_KHR;
    try dt.eq(c.WGPUStatus_Success, s.present());
    try t.expectEqual(@as(u32, 1), fake.seen.presents_shown);
    fake.config.present_result = vc.VK_SUCCESS;
    port.wgpuTextureRelease(st.texture);
    // the frame_loop renders suboptimal frames and reconfigures at most once a second: no rebuilding every other frame
    for (0..3) |_| {
        const next = s.acquire();
        try expectStatus(suboptimal, next);
        try t.expect(s.draw(next.texture, load_clear));
        try dt.eq(c.WGPUStatus_Success, s.present());
        port.wgpuTextureRelease(next.texture);
    }
    try t.expectEqual(@as(u32, 1), fake.seen.swapchain_creates);
    s.configure(64, 64);
    const again = s.acquire();
    try expectStatus(optimal, again);
    port.wgpuTextureRelease(again.texture);
    try s.deinit();
}

test "a present that finds the swapchain out of date shows nothing, succeeds, and the next acquire is outdated" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const st = s.acquire();
    try t.expect(s.draw(st.texture, load_clear));
    fake.config.present_result = vc.VK_ERROR_OUT_OF_DATE_KHR;
    try dt.eq(c.WGPUStatus_Success, s.present());
    try t.expectEqual(@as(u32, 0), fake.seen.presents_shown);
    fake.config.present_result = vc.VK_SUCCESS;
    try expectStatus(outdated, s.acquire());
    port.wgpuTextureRelease(st.texture);
    s.configure(64, 64);
    try s.frame(load_clear);
    try s.deinit();
}

test "a lost window is Lost until the surface is configured again" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    fake.config.surface.lost = true;
    try expectStatus(lost, s.acquire());
    const acquires = fake.seen.acquires;
    fake.config.surface.lost = false;
    try expectStatus(lost, s.acquire()); // remembered
    try t.expectEqual(acquires, fake.seen.acquires);
    s.configure(64, 64);
    try s.frame(load_clear);
    // lost at the acquire call itself
    fake.config.acquire_result = vc.VK_ERROR_SURFACE_LOST_KHR;
    try expectStatus(lost, s.acquire());
    fake.config.acquire_result = vc.VK_SUCCESS;
    // lost at present
    s.configure(64, 64);
    const st = s.acquire();
    fake.config.surface.lost = true;
    try dt.eq(c.WGPUStatus_Success, s.present());
    fake.config.surface.lost = false;
    port.wgpuTextureRelease(st.texture);
    try expectStatus(lost, s.acquire());
    try s.deinit();
}

test "a minimised window has no area: configure makes no swapchain, acquire is outdated, and restoring it and configuring recovers" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    fake.config.surface.extent = .{ 0, 0 };
    const acquires = fake.seen.acquires;
    try expectStatus(outdated, s.acquire()); // the window shrank under the swapchain
    try t.expectEqual(acquires, fake.seen.acquires);
    const creates = fake.seen.swapchain_creates;
    s.configure(64, 64);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    try t.expectEqual(creates, fake.seen.swapchain_creates);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains); // the old swapchain is kept, retired, until a new one replaces it
    try expectStatus(outdated, s.acquire());
    fake.config.surface.extent = .{ 640, 480 };
    s.configure(640, 480);
    try s.frame(load_clear);
    try s.deinit();
}

test "unknown failures of acquire and present are reported, not mistaken for out of date" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    fake.config.acquire_result = vc.VK_ERROR_INITIALIZATION_FAILED;
    try expectStatus(status_error, s.acquire());
    try t.expectEqualStrings("In wgpuSurfaceGetCurrentTexture: cannot acquire an image", s.rig.lastError());
    fake.config.acquire_result = vc.VK_ERROR_OUT_OF_HOST_MEMORY;
    try expectStatus(status_error, s.acquire());
    try t.expectEqualStrings("In wgpuSurfaceGetCurrentTexture: cannot acquire an image: out of memory", s.rig.lastError());
    fake.config.acquire_result = vc.VK_SUCCESS;
    const st = s.acquire();
    try expectStatus(optimal, st); // and nothing is stuck
    fake.config.present_result = vc.VK_ERROR_OUT_OF_HOST_MEMORY;
    try dt.eq(c.WGPUStatus_Error, s.present());
    try t.expectEqualStrings("In wgpuSurfacePresent: cannot present: out of memory", s.rig.lastError());
    fake.config.present_result = vc.VK_ERROR_INITIALIZATION_FAILED;
    const second = s.acquire(); // the failed present expired the texture
    try t.expect(second.texture != null);
    try dt.eq(c.WGPUStatus_Error, s.present());
    try t.expectEqualStrings("In wgpuSurfacePresent: cannot present", s.rig.lastError());
    fake.config.present_result = vc.VK_SUCCESS;
    port.wgpuTextureRelease(st.texture);
    port.wgpuTextureRelease(second.texture);
    try s.deinit();
}

// ---------------------------------------------------------------- the device is lost

test "a device lost during acquire or present reports the loss once and then every surface call is a silent no-op" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    fake.config.acquire_result = vc.VK_ERROR_DEVICE_LOST;
    try expectStatus(status_error, s.acquire());
    s.rig.pump();
    try t.expectEqual(@as(usize, 1), s.rig.dev_result.lost_calls);
    fake.config.acquire_result = vc.VK_SUCCESS;
    try expectStatus(status_error, s.acquire());
    try dt.eq(c.WGPUStatus_Error, s.present());
    s.configure(64, 64);
    port.wgpuSurfaceUnconfigure(s.surface);
    s.rig.pump();
    try t.expectEqual(@as(usize, 1), s.rig.dev_result.lost_calls);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    try s.deinit();
}

test "a device lost at present drops the picture and reports the loss, and a lost device gives no texture" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const st = s.acquire();
    fake.config.present_result = vc.VK_ERROR_DEVICE_LOST;
    try dt.eq(c.WGPUStatus_Error, s.present());
    s.rig.pump();
    try t.expectEqual(@as(usize, 1), s.rig.dev_result.lost_calls);
    fake.config.present_result = vc.VK_SUCCESS;
    // the lost device expires what was current
    const again = s.acquire();
    try expectStatus(status_error, again);
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

test "a device lost when the present is submitted ends the frame without presenting" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const st = s.acquire();
    try t.expect(s.draw(st.texture, load_clear));
    fake.config.fail_at = fake.seen.counted_calls; // the present's submit
    fake.config.fail_result = vc.VK_ERROR_DEVICE_LOST;
    try dt.eq(c.WGPUStatus_Error, s.present());
    s.rig.pump();
    try t.expectEqual(@as(usize, 1), s.rig.dev_result.lost_calls);
    try t.expectEqual(@as(u32, 0), fake.seen.presents);
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

// ---------------------------------------------------------------- the semaphore ring in use

test "the ring hands out a semaphore again only after the submission that waited on it has completed" {
    var s: SRig = undefined;
    try s.init(.{ .auto_complete = false });
    s.configure(64, 64);
    const sc = s.internal().swapchain.?;
    try t.expectEqual(@as(usize, 3), sc.slots.len); // images + 1

    // frame 1: acquire, draw (the submit takes the semaphore, serial 1), present (serial 2). The GPU has done nothing.
    var first = s.acquire();
    try t.expect(first.texture != null);
    try t.expect(object.cast(texture_mod.Texture, first.texture, "test").swap.?.slot == &sc.slots[0]);
    try t.expect(s.draw(first.texture, load_clear));
    try t.expectEqual(surface_mod.Slot.State.consumed, sc.slots[0].state);
    try t.expectEqual(@as(u64, 1), sc.slots[0].serial);
    try dt.eq(c.WGPUStatus_Success, s.present());
    port.wgpuTextureRelease(first.texture);

    // frame 2 must not reuse slot 0: its submission has not completed
    const second = s.acquire();
    try expectStatus(optimal, second);
    try t.expect(object.cast(texture_mod.Texture, second.texture, "test").swap.?.slot == &sc.slots[1]);
    try t.expect(s.draw(second.texture, load_clear));
    try dt.eq(c.WGPUStatus_Success, s.present());
    port.wgpuTextureRelease(second.texture);

    // both images are waiting to be shown: no third frame
    const third = s.acquire();
    try expectStatus(timeout, third);
    try t.expectEqual(surface_mod.Slot.State.free, sc.slots[2].state); // the slot taken for it went back

    // the GPU finishes: the images come back and the first slot is free again
    fake.config.counter_value = 4;
    first = s.acquire();
    try expectStatus(optimal, first);
    try t.expect(object.cast(texture_mod.Texture, first.texture, "test").swap.?.slot == &sc.slots[0]);
    port.wgpuTextureRelease(first.texture);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try s.deinit();
}

test "when every semaphore of the ring is busy, acquire times out without asking the driver" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const sc = s.internal().swapchain.?;
    for (sc.slots) |*slot| slot.state = .taken;
    const acquires = fake.seen.acquires;
    try expectStatus(timeout, s.acquire());
    try t.expectEqual(acquires, fake.seen.acquires);
    for (sc.slots) |*slot| slot.state = .free;
    try s.frame(load_clear);
    try s.deinit();
}

test "a long run of frames never trips the fake's semaphore, image and hazard checks" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    for (0..40) |_| try s.frame(load_clear);
    try t.expectEqual(@as(u32, 40), fake.seen.presents_shown);
    s.configureWith(s.config(64, 64, c.WGPUPresentMode_Mailbox));
    for (0..40) |_| try s.frame(load_load);
    try t.expectEqual(@as(u32, 80), fake.seen.presents_shown);
    try s.deinit();
}

// ---------------------------------------------------------------- locks

var probe_device: *device_mod.Device = undefined;
var probe_surface: *Surface = undefined;
var probe_seen: u32 = 0;
var probe_bad: u32 = 0;

/// What the acquire holds while it is inside the driver: the surface mutex, and not the device's or the queue's.
fn inAcquire() void {
    probe_seen += 1;
    if (probe_surface.mutex.tryLock()) { // it must be held
        probe_surface.mutex.unlock();
        probe_bad += 1;
    }
    if (!probe_device.mutex.tryLock()) probe_bad += 1 else probe_device.mutex.unlock();
    if (!probe_device.queue_mutex.tryLock()) probe_bad += 1 else probe_device.queue_mutex.unlock();
}

/// What the present holds inside the driver: the queue mutex, and not the device mutex.
fn inPresent() void {
    probe_seen += 1;
    if (!probe_device.mutex.tryLock()) probe_bad += 1 else probe_device.mutex.unlock();
    if (probe_device.queue_mutex.tryLock()) { // it must be held
        probe_device.queue_mutex.unlock();
        probe_bad += 1;
    }
}

/// Inside a callback: neither the surface nor the device is locked.
fn inCallback() void {
    probe_seen += 1;
    if (!probe_surface.mutex.tryLock()) probe_bad += 1 else probe_surface.mutex.unlock();
    if (!probe_device.mutex.tryLock()) probe_bad += 1 else probe_device.mutex.unlock();
}

test "acquire and present wait with no device lock held, and callbacks run with no lock held" {
    var s: SRig = undefined;
    try s.init(.{});
    probe_device = s.rig.device;
    probe_surface = s.internal();
    probe_seen = 0;
    probe_bad = 0;
    s.configure(64, 64);
    fake.config.on_acquire = inAcquire;
    fake.config.on_present = inPresent;
    try s.frame(load_clear);
    fake.config.on_acquire = null;
    fake.config.on_present = null;
    try t.expectEqual(@as(u32, 2), probe_seen);
    try t.expectEqual(@as(u32, 0), probe_bad);

    // the error callback of a failed present, and of a failed configure
    dt.callback_probe = inCallback;
    defer dt.callback_probe = null;
    try dt.eq(c.WGPUStatus_Error, s.present());
    var cfg = s.config(64, 64, c.WGPUPresentMode_Fifo);
    cfg.width = 0;
    s.configureWith(cfg);
    try t.expectEqual(@as(u32, 4), probe_seen);
    try t.expectEqual(@as(u32, 0), probe_bad);
    dt.callback_probe = null; // the device's loss callback fires once more as it goes
    try s.deinit();
}

/// Arms a hook that checks, at the first queue lock a swapchain's destruction takes, that the surface and device mutexes are free.
const destroy_probe = struct {
    var armed = true;
    fn hook(m: *const object.Mutex) void {
        if (!armed) return;
        // the first lock the destruction takes is the queue's, to wait for it: it holds nothing else
        if (m == &probe_device.queue_mutex) {
            armed = false;
            if (!probe_surface.mutex.tryLock()) probe_bad += 1 else probe_surface.mutex.unlock();
            if (!probe_device.mutex.tryLock()) probe_bad += 1 else probe_device.mutex.unlock();
        }
    }
};

test "a swapchain is destroyed with no lock held, whether its last user is a view or the surface" {
    var s: SRig = undefined;
    try s.init(.{});
    probe_device = s.rig.device;
    probe_surface = s.internal();
    s.configure(64, 64);
    const st = s.acquire();
    const view = port.wgpuTextureCreateView(st.texture, null);
    s.configure(64, 64); // the surface lets go of the first swapchain; the view keeps it
    try t.expectEqual(@as(i32, 2), fake.seen.live_swapchains);
    port.wgpuTextureRelease(st.texture);
    probe_bad = 0;
    destroy_probe.armed = true;
    object.lock_hook = destroy_probe.hook;
    port.wgpuTextureViewRelease(view);
    object.lock_hook = null;
    try t.expect(!destroy_probe.armed);
    try t.expectEqual(@as(u32, 0), probe_bad);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);

    // the surface is the last user of a swapchain that was unconfigured with a view alive
    const second = s.acquire();
    const view2 = port.wgpuTextureCreateView(second.texture, null);
    port.wgpuSurfaceUnconfigure(s.surface);
    port.wgpuTextureViewRelease(view2);
    port.wgpuTextureRelease(second.texture);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains); // retired, kept by the surface
    destroy_probe.armed = true;
    object.lock_hook = destroy_probe.hook;
    port.wgpuSurfaceRelease(s.surface);
    object.lock_hook = null;
    try t.expect(!destroy_probe.armed);
    try t.expectEqual(@as(u32, 0), probe_bad);
    try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
    try s.rig.deinit();
}

// ---------------------------------------------------------------- failure sweeps

/// A window, a swapchain, three frames, a reconfigure and a teardown, where every Vulkan call and every host allocation may fail.
pub fn scenario(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var config = cfg;
    config.devices = &.{swapDevice()};
    config.platform_surfaces = true;
    fake.reset(config);
    const inst = try instance_mod.Instance.create(parent, false, fake.source(), .{});
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    inst.processEvents();
    if (ar.status != c.WGPURequestAdapterStatus_Success) return;
    const adapter = ar.adapterPtr();
    defer object.release(adapter);
    var dr: dt.DeviceResult = .{};
    const desc = dr.descriptor(process);
    _ = adapter.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    if (dr.status != c.WGPURequestDeviceStatus_Success) return;
    const device = dr.devicePtr();
    defer device.releasePublic();
    const dev = object.handleOf(c.WGPUDevice, device);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);

    var hwnd: c.WGPUSurfaceSourceWindowsHWND = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceWindowsHWND }, .hwnd = @ptrFromInt(hwnd_value) };
    const surface = port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, inst), &.{ .nextInChain = &hwnd.chain }) orelse return;
    defer port.wgpuSurfaceRelease(surface);
    var caps: c.WGPUSurfaceCapabilities = .{};
    if (port.wgpuSurfaceGetCapabilities(surface, object.handleOf(c.WGPUAdapter, adapter), &caps) == c.WGPUStatus_Success) port.wgpuSurfaceCapabilitiesFreeMembers(caps);

    var sc: c.WGPUSurfaceConfiguration = .{ .device = dev, .format = c.WGPUTextureFormat_BGRA8Unorm, .usage = c.WGPUTextureUsage_RenderAttachment, .width = 64, .height = 64, .presentMode = c.WGPUPresentMode_Fifo };
    for (0..3) |frame| {
        port.wgpuSurfaceConfigure(surface, &sc);
        if (frame == 2) {
            sc.presentMode = c.WGPUPresentMode_Mailbox;
            port.wgpuSurfaceConfigure(surface, &sc);
        }
        var st: c.WGPUSurfaceTexture = .{};
        port.wgpuSurfaceGetCurrentTexture(surface, &st);
        const tex = st.texture orelse continue;
        defer port.wgpuTextureRelease(tex);
        const view = port.wgpuTextureCreateView(tex, null) orelse continue;
        defer port.wgpuTextureViewRelease(view);
        if (port.wgpuDeviceCreateCommandEncoder(dev, null)) |enc| {
            defer port.wgpuCommandEncoderRelease(enc);
            const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = if (frame == 1) c.WGPULoadOp_Load else c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store, .clearValue = .{ .r = 1, .g = 0.5, .b = 0.25, .a = 1 } };
            const pd: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
            if (port.wgpuCommandEncoderBeginRenderPass(enc, &pd)) |pass| {
                port.wgpuRenderPassEncoderEnd(pass);
                port.wgpuRenderPassEncoderRelease(pass);
            }
            if (frame != 2) if (port.wgpuCommandEncoderFinish(enc, null)) |cb| {
                defer port.wgpuCommandBufferRelease(cb);
                port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
            };
        }
        _ = port.wgpuSurfacePresent(surface);
    }
    port.wgpuSurfaceUnconfigure(surface);
    _ = port.wgpuDevicePoll(dev, 1, null);
}

test "a Vulkan failure at any call of the surface paths ends cleanly and leaks nothing, whatever the call returns" {
    for ([_]vc.VkResult{ vc.VK_ERROR_OUT_OF_DEVICE_MEMORY, vc.VK_ERROR_DEVICE_LOST }) |result| {
        var k: u32 = 0;
        while (true) : (k += 1) {
            try scenario(std.heap.page_allocator, .{ .fail_at = k, .fail_result = result });
            try bt.expectNothingLive();
            if (!fake.seen.failed_a_call) break;
            try t.expect(k < 400);
        }
        try t.expect(k > 30);
    }
}

test "a host allocation failure at any point of the surface paths ends cleanly and leaks nothing" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: bt.FailOnce = .{ .backing = t.allocator, .fail_at = k };
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 800);
    }
    try t.expect(k > 40);
}

test "once the host is out of memory for good, the surface paths still end cleanly" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.has_induced_failure) break;
        try t.expect(k < 800);
    }
    try t.expect(k > 40);
}

test "configuring the surface for another device destroys the first device's swapchain first, so the window is free" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    var second: dt.DeviceResult = .{};
    const desc = second.descriptor(process);
    _ = port.wgpuAdapterRequestDevice(s.rig.adapter, &desc, second.info(process));
    s.rig.pump();
    try dt.eq(c.WGPURequestDeviceStatus_Success, second.status);
    var cfg = s.config(64, 64, c.WGPUPresentMode_Fifo);
    cfg.device = second.device;
    s.configureWith(cfg);
    try t.expectEqual(@as(usize, 0), second.errors);
    try t.expectEqual(@as(u32, 2), fake.seen.swapchain_creates);
    try t.expect(!fake.seen.last_swapchain_had_old); // another device's swapchain cannot be retired by this one
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    const st = s.acquire();
    try expectStatus(optimal, st);
    try dt.eq(c.WGPUStatus_Success, s.present());
    port.wgpuTextureRelease(st.texture);
    port.wgpuSurfaceUnconfigure(s.surface);
    port.wgpuDeviceRelease(second.device);
    try s.deinit();
}

test "a queue that fails its idle wait while a swapchain is destroyed loses the device" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    try s.frame(load_clear);
    fake.config.queue_idle_result = vc.VK_ERROR_DEVICE_LOST;
    s.configure(64, 64); // the first swapchain goes, after waiting for the queue
    s.rig.pump();
    try t.expectEqual(@as(usize, 1), s.rig.dev_result.lost_calls);
    fake.config.queue_idle_result = vc.VK_SUCCESS;
    try s.deinit();
}

// ---------------------------------------------------------------- work after the last public release, lock order, retirement

test "work after the last public device release is refused, so nothing is left to retire and everything goes" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    const buf = s.rig.buffer(tt.buf_dst, 16);
    const tex = tt.simple(&s.rig, 4, 4, tt.rgba8, tt.copy_dst);
    try s.frame(load_clear);
    port.wgpuQueueRelease(s.rig.queue);
    port.wgpuDeviceRelease(s.rig.dev);
    port.wgpuAdapterRelease(s.rig.adapter);
    try t.expectEqual(@as(i32, 1), fake.seen.live_devices); // the surface still has its device
    // nothing can retire what the device is given now (nobody holds a handle to poll it), so it is refused: a submit, a
    // buffer write, a texture write and a present
    const before = fake.seen.submits;
    const st = s.acquire();
    try expectStatus(optimal, st);
    try t.expect(s.draw(st.texture, load_clear));
    s.rig.write(buf, 0, &@as([16]u8, @splat(1)));
    const data = tt.pattern(64);
    tt.writeTex(&s.rig, tt.copyTex(tex, 0, 0, 0, 0), &data, tt.layout(0, 16, 4), tt.extent(4, 4, 1));
    try dt.eq(c.WGPUStatus_Error, s.present());
    try t.expectEqual(before, fake.seen.submits);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    port.wgpuTextureRelease(st.texture);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(tex);
    port.wgpuSurfaceRelease(s.surface);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, s.rig.inst));
    try bt.expectNothingLive();
}

var order_device: *device_mod.Device = undefined;
var order_checked: u32 = 0;
var order_bad: u32 = 0;

/// Whenever a thread is about to take the queue mutex it holds no device lock.
fn queueBeforeDevice(m: *const object.Mutex) void {
    if (m != &order_device.queue_mutex) return;
    order_checked += 1;
    if (!order_device.mutex.tryLock()) order_bad += 1 else order_device.mutex.unlock();
}

test "the queue mutex is always taken before the device mutex: submit, present, flushes and the last release never wait for the queue under the device lock" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    order_device = s.rig.device;
    order_checked = 0;
    order_bad = 0;
    object.lock_hook = queueBeforeDevice;
    defer object.lock_hook = null;
    try s.frame(load_clear); // submit, present, poll
    // a poll, a map and a release that each have pending writes to submit
    const buf = s.rig.buffer(tt.buf_dst | tt.map_read, 16);
    s.rig.write(buf, 0, &@as([16]u8, @splat(1)));
    _ = port.wgpuDevicePoll(s.rig.dev, 1, null);
    s.rig.write(buf, 0, &@as([16]u8, @splat(2)));
    var rec: bt.MapRecord = .{};
    _ = port.wgpuBufferMapAsync(buf, c.WGPUMapMode_Read, 0, 16, rec.info(process));
    _ = port.wgpuDevicePoll(s.rig.dev, 1, null);
    port.wgpuBufferUnmap(buf);
    s.rig.write(buf, 0, &@as([16]u8, @splat(3)));
    port.wgpuBufferRelease(buf);
    object.lock_hook = null;
    try t.expect(order_checked >= 4); // the submit, the present, the poll and the map each took it
    try t.expectEqual(@as(u32, 0), order_bad);
    port.wgpuQueueRelease(s.rig.queue); // the last release flushes too
    port.wgpuDeviceRelease(s.rig.dev);
    port.wgpuAdapterRelease(s.rig.adapter);
    port.wgpuSurfaceRelease(s.surface);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, s.rig.inst));
    try bt.expectNothingLive();
}

const blocking = struct {
    var in_present = std.atomic.Value(bool).init(false);
    var release = std.atomic.Value(bool).init(false);
    var waiting = std.atomic.Value(bool).init(false);
    var armed = std.atomic.Value(bool).init(false);

    fn onPresent() void {
        in_present.store(true, .release);
        while (!release.load(.acquire)) std.Thread.yield() catch {};
    }

    fn hook(m: *const object.Mutex) void {
        if (armed.load(.acquire) and m == &order_device.queue_mutex) waiting.store(true, .release);
    }

    fn presentThread(surface: c.WGPUSurface) void {
        _ = port.wgpuSurfacePresent(surface);
    }

    fn submitThread(queue: c.WGPUQueue, cb: c.WGPUCommandBuffer) void {
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    }
};

test "a submit on another thread waits for a blocked present without holding the device lock" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    order_device = s.rig.device;
    const a = s.rig.buffer(tt.buf_src | tt.buf_dst, 16);
    const b = s.rig.buffer(tt.buf_dst, 16);
    const enc = s.rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 16);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);

    const st = s.acquire();
    try t.expect(s.draw(st.texture, load_clear));
    blocking.in_present.store(false, .release);
    blocking.release.store(false, .release);
    blocking.waiting.store(false, .release);
    fake.config.on_present = blocking.onPresent;
    const presenter = try std.Thread.spawn(.{}, blocking.presentThread, .{s.surface});
    while (!blocking.in_present.load(.acquire)) std.Thread.yield() catch {};

    // the present sits in the driver holding the queue
    blocking.armed.store(true, .release);
    object.lock_hook = blocking.hook;
    const submitter = try std.Thread.spawn(.{}, blocking.submitThread, .{ s.rig.queue, cb });
    while (!blocking.waiting.load(.acquire)) std.Thread.yield() catch {};
    std.Io.sleep(std.testing.io, .fromMilliseconds(30), .awake) catch {};
    // the submit is waiting for the queue; the device is free for everyone else
    try t.expect(s.rig.device.mutex.tryLock());
    s.rig.device.mutex.unlock();
    s.rig.write(a, 0, &@as([16]u8, @splat(9))); // takes the device mutex
    object.lock_hook = null;
    blocking.armed.store(false, .release);

    blocking.release.store(true, .release);
    presenter.join();
    submitter.join();
    fake.config.on_present = null;
    port.wgpuCommandBufferRelease(cb);
    port.wgpuTextureRelease(st.texture);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try s.deinit();
}

test "a long run of frames with no poll keeps the submissions and command buffers bounded" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    for (0..60) |_| {
        const st = s.acquire();
        try expectStatus(optimal, st);
        try t.expect(s.draw(st.texture, load_clear));
        try dt.eq(c.WGPUStatus_Success, s.present());
        port.wgpuTextureRelease(st.texture);
    }
    try t.expect(fake.seen.cmd_allocs <= 6);
    var live: usize = 0;
    s.rig.device.mutex.lock();
    var node = s.rig.device.sub_head;
    while (node) |n| : (node = n.next) live += 1;
    s.rig.device.mutex.unlock();
    try t.expect(live <= 4);
    try t.expectEqual(@as(u32, 60), fake.seen.presents_shown);
    try s.deinit();
}

// ---------------------------------------------------------------- review round 2

test "a first transition that does not chain to the acquire wait is a violation the fake catches" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const st = s.acquire();
    // break the seed of the tracker: the transition now has no source stage, so nothing orders it after the wait
    object.cast(texture_mod.Texture, st.texture, "test").tracker.acquired = false;
    try t.expect(s.draw(st.texture, load_clear));
    try t.expectEqual(@as(u32, 1), gpu.log.violations);
    gpu.log.violations = 0;
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}

test "a window minimised with a frame in flight keeps its swapchain to retire, so restoring it works" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(640, 480);
    const st = s.acquire(); // the app still holds the frame's texture (or a view of it) when the window shrinks
    try t.expect(s.draw(st.texture, load_clear));
    try dt.eq(c.WGPUStatus_Success, s.present());
    fake.config.surface.extent = .{ 0, 0 };
    try expectStatus(outdated, s.acquire());
    s.configure(640, 480);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    fake.config.surface.extent = .{ 640, 480 };
    s.configure(640, 480);
    try t.expectEqual(@as(usize, 0), s.errorCount());
    try t.expect(fake.seen.last_swapchain_had_old);
    try s.frame(load_clear);
    port.wgpuTextureRelease(st.texture);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try s.deinit();
}

test "a surface texture cannot be destroyed: it is a validation error and the texture stays current" {
    var s: SRig = undefined;
    try s.init(.{});
    s.configure(64, 64);
    const st = s.acquire();
    port.wgpuTextureDestroy(st.texture);
    try t.expectEqual(@as(usize, 1), s.errorCount());
    try t.expectEqualStrings("In wgpuTextureDestroy: a surface texture cannot be destroyed; present it or reconfigure the surface", s.rig.lastError());
    const again = s.acquire();
    try t.expect(again.texture == st.texture);
    try t.expect(s.draw(again.texture, load_clear));
    try dt.eq(c.WGPUStatus_Success, s.present());
    port.wgpuTextureRelease(again.texture);
    port.wgpuTextureRelease(st.texture);
    try s.deinit();
}
