//! Window surfaces and presentation on the D3D12 backend, through the exported `wgpu*` functions: against `fake_d3d12.zig`, which
//! models the window (its client size, whether it exists), the flip-model swapchain (its buffers, `ResizeBuffers`, the waitable,
//! what the window shows), the RTV heap and the states a command needs, and on Windows against the system's D3D12 on the GPU and
//! on WARP with a real window, the debug layer on. The tests check what the window shows, the swapchain DXGI was asked for, the
//! states and waits, and that nothing in use was released or resized.
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const d3d = @import("../d3d12.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const texture_mod = @import("../texture.zig");
const dt = @import("../vulkan/driver_tests.zig");
const fake = @import("fake_d3d12.zig");
const d3d_surface = @import("surface.zig");
const hal = @import("../hal.zig");
const abi = @import("shader_abi");
const ext = port.ext;

const t = std.testing;
const dc = d3d.c;
const eq = dt.eq;
const spontaneous = c.WGPUCallbackMode_AllowSpontaneous;

const optimal = c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal;
const suboptimal = c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal;
const timeout = c.WGPUSurfaceGetCurrentTextureStatus_Timeout;
const outdated = c.WGPUSurfaceGetCurrentTextureStatus_Outdated;
const lost = c.WGPUSurfaceGetCurrentTextureStatus_Lost;
const status_error = c.WGPUSurfaceGetCurrentTextureStatus_Error;

/// The colour `clearPass` clears to, and its BGRA8 texel.
const clear_color: c.WGPUColor = .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 };
const cleared_bgra = [4]u8{ 153, 102, 51, 204 };

const d3d12_only: c.WGPURequestAdapterOptions = .{ .backendType = c.WGPUBackendType_D3D12 };

/// An instance, a D3D12 device and its queue, and a surface for one window.
const Rig = struct {
    inst: *instance_mod.Instance,
    adapter: c.WGPUAdapter,
    result: dt.DeviceResult,
    dev: c.WGPUDevice,
    queue: c.WGPUQueue,
    surface: c.WGPUSurface,

    /// What a rig's surface is made from: a window, or nothing (a composition surface).
    const Source = union(enum) { hwnd: dc.HWND, composition };

    /// On the fake, configured with `cfg`, for `window`.
    fn init(self: *Rig, cfg: fake.Config, window: *fake.Window) !void {
        try self.initFake(cfg, .{ .hwnd = fake.hwnd(window) });
    }

    /// On the fake, configured with `cfg`, with a composition surface.
    fn initComposition(self: *Rig, cfg: fake.Config) !void {
        try self.initFake(cfg, .composition);
    }

    fn initFake(self: *Rig, cfg: fake.Config, source: Source) !void {
        var conf = cfg;
        if (conf.adapters.len == 0) conf.adapters = &.{.{ .name = "Arc" }};
        fake.reset(conf);
        try self.initOn(try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{}), d3d12_only, source);
    }

    /// On `inst` (whose reference it takes), the adapter `options` selects, for a surface made from `source`.
    fn initOn(self: *Rig, inst: *instance_mod.Instance, options: c.WGPURequestAdapterOptions, source: Source) !void {
        self.inst = inst;
        errdefer inst.releasePublic();
        var ar: dt.AdapterResult = .{};
        _ = inst.requestAdapter(&options, ar.info(spontaneous));
        try eq(c.WGPURequestAdapterStatus_Success, ar.status);
        self.adapter = ar.adapter;
        errdefer port.wgpuAdapterRelease(self.adapter);
        self.result = .{};
        const desc = self.result.descriptor(spontaneous);
        _ = ar.adapterPtr().requestDevice(&desc, self.result.info(spontaneous));
        try eq(c.WGPURequestDeviceStatus_Success, self.result.status);
        self.dev = self.result.device;
        self.queue = port.wgpuDeviceGetQueue(self.dev);
        self.surface = switch (source) {
            .hwnd => |h| makeSurface(inst, h),
            .composition => makeCompositionSurface(inst),
        } orelse return error.NoSurface;
    }

    /// Releases everything in the usual order.
    fn deinit(self: *Rig) void {
        port.wgpuSurfaceRelease(self.surface);
        port.wgpuQueueRelease(self.queue);
        port.wgpuDeviceRelease(self.dev);
        port.wgpuAdapterRelease(self.adapter);
        self.inst.releasePublic();
    }

    fn config(self: *const Rig, w: u32, h: u32, mode: c.WGPUPresentMode) c.WGPUSurfaceConfiguration {
        return .{
            .device = self.dev,
            .format = c.WGPUTextureFormat_BGRA8Unorm,
            .usage = c.WGPUTextureUsage_RenderAttachment,
            .width = w,
            .height = h,
            .alphaMode = c.WGPUCompositeAlphaMode_Auto,
            .presentMode = mode,
        };
    }

    fn configure(self: *Rig, w: u32, h: u32) void {
        const cfg = self.config(w, h, c.WGPUPresentMode_Fifo);
        port.wgpuSurfaceConfigure(self.surface, &cfg);
    }

    fn acquire(self: *Rig) c.WGPUSurfaceTexture {
        var st: c.WGPUSurfaceTexture = .{};
        port.wgpuSurfaceGetCurrentTexture(self.surface, &st);
        return st;
    }

    /// An acquire as a frame loop makes it: one that times out (the window has not shown the last frame yet) is tried again,
    /// with the window's messages pumped meanwhile (a system window's, which this thread owns).
    fn acquireFrame(self: *Rig) c.WGPUSurfaceTexture {
        var st = self.acquire();
        var tries: u32 = 0;
        while (st.status == timeout and tries < 50) : (tries += 1) {
            if (comptime d3d.is_windows) SystemWindow.pump();
            st = self.acquire();
        }
        return st;
    }

    fn present(self: *Rig) c_uint {
        return port.wgpuSurfacePresent(self.surface);
    }

    /// Clears `tex` (to `clear_color`, or loading it) in a pass of its own and submits it; false when that reported an error.
    fn draw(self: *Rig, tex: c.WGPUTexture, load: c.WGPULoadOp, store: c.WGPUStoreOp) bool {
        const view = port.wgpuTextureCreateView(tex, null);
        defer port.wgpuTextureViewRelease(view);
        return self.drawView(view, load, store);
    }

    fn drawView(self: *Rig, view: c.WGPUTextureView, load: c.WGPULoadOp, store: c.WGPUStoreOp) bool {
        const enc = port.wgpuDeviceCreateCommandEncoder(self.dev, null);
        const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = texture_mod.undefined_u32, .loadOp = load, .storeOp = store, .clearValue = clear_color };
        const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
        const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
        port.wgpuRenderPassEncoderEnd(pass);
        port.wgpuRenderPassEncoderRelease(pass);
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuCommandEncoderRelease(enc);
        const before = self.result.errors;
        port.wgpuQueueSubmit(self.queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
        return self.result.errors == before;
    }

    /// Acquire, clear, present.
    fn frame(self: *Rig) !void {
        const st = self.acquireFrame();
        try t.expect(st.status == optimal or st.status == suboptimal);
        defer port.wgpuTextureRelease(st.texture);
        try t.expect(self.draw(st.texture, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
        try eq(c.WGPUStatus_Success, self.present());
        _ = port.wgpuDevicePoll(self.dev, 0, null);
    }

    fn lastError(self: *const Rig) []const u8 {
        return self.result.error_text[0..self.result.error_len];
    }
};

/// A surface on `inst` for the window `hwnd`.
fn makeSurface(inst: *instance_mod.Instance, hwnd: dc.HWND) c.WGPUSurface {
    var src: c.WGPUSurfaceSourceWindowsHWND = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceWindowsHWND }, .hwnd = hwnd };
    const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &src.chain };
    return port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, inst), &desc);
}

/// A composition surface on `inst`.
fn makeCompositionSurface(inst: *instance_mod.Instance) c.WGPUSurface {
    var src: abi.WgzSurfaceSourceComposition = .{ .chain = .{ .sType = abi.s_type_surface_composition } };
    const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &src.chain };
    return port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, inst), &desc);
}

/// Drops the reference `compositionSwapChain` gave.
fn releaseChain(chain: *anyopaque) void {
    d3d.release(@as(*dc.IDXGISwapChain1, @ptrCast(@alignCast(chain))));
}

/// Whether every texel of `bytes` is `texel`.
fn allTexels(bytes: []const u8, texel: []const u8) bool {
    var i: usize = 0;
    while (i < bytes.len) : (i += texel.len) if (!std.mem.eql(u8, bytes[i..][0..texel.len], texel)) return false;
    return bytes.len != 0;
}

// ---------------------------------------------------------------- capabilities

test "an HWND surface offers the flip-model formats, fifo and mailbox (immediate where DXGI tears), an opaque window and render targets" {
    for ([_]bool{ true, false }) |tearing| {
        var window: fake.Window = .{};
        var rig: Rig = undefined;
        try rig.init(.{ .tearing = tearing }, &window);
        var caps: c.WGPUSurfaceCapabilities = .{};
        try eq(c.WGPUStatus_Success, port.wgpuSurfaceGetCapabilities(rig.surface, rig.adapter, &caps));
        try t.expectEqual(@as(u64, c.WGPUTextureUsage_RenderAttachment), caps.usages);
        try t.expectEqual(@as(usize, 6), caps.formatCount);
        try eq(c.WGPUTextureFormat_BGRA8Unorm, caps.formats[0]);
        try eq(c.WGPUTextureFormat_RGB10A2Unorm, caps.formats[5]);
        try t.expectEqual(@as(usize, if (tearing) 3 else 2), caps.presentModeCount);
        try eq(c.WGPUPresentMode_Fifo, caps.presentModes[0]);
        try eq(c.WGPUPresentMode_Mailbox, caps.presentModes[1]);
        if (tearing) try eq(c.WGPUPresentMode_Immediate, caps.presentModes[2]);
        try t.expectEqual(@as(usize, 1), caps.alphaModeCount);
        try eq(c.WGPUCompositeAlphaMode_Opaque, caps.alphaModes[0]);
        port.wgpuSurfaceCapabilitiesFreeMembers(caps);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "a surface is made only from an HWND, and a surface format's view is the texture format's" {
    fake.reset(.{ .adapters = &.{.{ .name = "Arc" }} });
    const inst = try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{});
    defer inst.releasePublic();
    var xcb: c.WGPUSurfaceSourceXCBWindow = .{ .chain = .{ .sType = c.WGPUSType_SurfaceSourceXCBWindow }, .window = 7 };
    const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &xcb.chain };
    try t.expect(port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, inst), &desc) == null);
    try t.expect(port.wgpuInstanceCreateSurface(object.handleOf(c.WGPUInstance, inst), &.{}) == null);
    for (d3d_surface.surface_formats) |f| try t.expectEqual(f.view, @import("format.zig").view(f.wgpu).?);
}

// ---------------------------------------------------------------- frames

test "configure makes a flip-discard swapchain on the queue with its waitable at latency 1, and a frame shows its clear" {
    var window: fake.Window = .{ .width = 64, .height = 32 };
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    const desc = fake.seen.swapchain_desc;
    try t.expectEqual(@as(u32, 64), desc.Width);
    try t.expectEqual(@as(u32, 32), desc.Height);
    try eq(dc.DXGI_FORMAT_B8G8R8A8_UNORM, desc.Format);
    try eq(dc.DXGI_SWAP_EFFECT_FLIP_DISCARD, desc.SwapEffect);
    try t.expectEqual(@as(u32, 2), desc.BufferCount);
    try eq(dc.DXGI_ALPHA_MODE_IGNORE, desc.AlphaMode);
    try eq(dc.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT | dc.DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING, desc.Flags);
    try t.expectEqual(@as(u32, 1), fake.seen.max_latency);
    try eq(dc.DXGI_MWA_NO_ALT_ENTER, fake.seen.window_flags);

    try t.expect(fake.screenOf(&window) == null); // nothing presented yet
    try rig.frame();
    try t.expect(allTexels(fake.screenOf(&window).?, &cleared_bgra));
    try t.expectEqual(@as(u32, 1), fake.seen.presents);
    try t.expectEqual(@as(u32, 1), fake.seen.last_sync_interval);
    try t.expectEqual(@as(u32, 0), fake.seen.last_present_flags);
    try t.expectEqual(@as(u32, 2), fake.seen.transitions); // PRESENT to RENDER_TARGET and back
    try t.expectEqual(@as(u32, 1), fake.seen.render_targets);
    try t.expectEqual(@as(f32, 64), fake.seen.viewport.width);
    try t.expectEqual(@as(f32, 1), fake.seen.viewport.max_depth);
    try t.expectEqual(@as(u32, 32), fake.seen.scissor.height);
    try t.expectEqual(@as(u32, 0), fake.seen.stencil_ref);
    try rig.frame(); // the second back buffer
    try rig.frame(); // the first again
    try t.expectEqual(@as(u32, 3), fake.seen.presents);
    rig.deinit();
    try fake.expectNothingLive();
}

test "an sRGB surface is a linear buffer viewed as sRGB, and the other formats clear to their own texels" {
    const Case = struct { format: c.WGPUTextureFormat, buffer: dc.DXGI_FORMAT, texel: []const u8 };
    for ([_]Case{
        .{ .format = c.WGPUTextureFormat_BGRA8UnormSrgb, .buffer = dc.DXGI_FORMAT_B8G8R8A8_UNORM, .texel = &.{ 203, 170, 124, 204 } },
        .{ .format = c.WGPUTextureFormat_RGBA8Unorm, .buffer = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .texel = &.{ 51, 102, 153, 204 } },
        .{ .format = c.WGPUTextureFormat_RGBA8UnormSrgb, .buffer = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .texel = &.{ 124, 170, 203, 204 } },
        // 0.2, 0.4, 0.6, 0.8 as halves
        .{ .format = c.WGPUTextureFormat_RGBA16Float, .buffer = dc.DXGI_FORMAT_R16G16B16A16_FLOAT, .texel = &.{ 0x66, 0x32, 0x66, 0x36, 0xcd, 0x38, 0x66, 0x3a } },
        // 205, 409 and 614 of 1023, and 2 of 3
        .{ .format = c.WGPUTextureFormat_RGB10A2Unorm, .buffer = dc.DXGI_FORMAT_R10G10B10A2_UNORM, .texel = &.{ 0xcd, 0x64, 0x66, 0xa6 } },
    }) |cs| {
        var window: fake.Window = .{ .width = 4, .height = 4 };
        var rig: Rig = undefined;
        try rig.init(.{}, &window);
        var cfg = rig.config(4, 4, c.WGPUPresentMode_Fifo);
        cfg.format = cs.format;
        port.wgpuSurfaceConfigure(rig.surface, &cfg);
        try eq(cs.buffer, fake.seen.swapchain_desc.Format);
        try rig.frame();
        try t.expectEqualSlices(u8, cs.texel, fake.screenOf(&window).?[0..cs.texel.len]);
        try t.expect(allTexels(fake.screenOf(&window).?, cs.texel));
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "a frame nothing drew into is shown cleared to zero, and so is one whose pass discarded it" {
    var window: fake.Window = .{ .width = 8, .height = 8 };
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(8, 8);
    var st = rig.acquire();
    try eq(optimal, st.status);
    try eq(c.WGPUStatus_Success, rig.present());
    port.wgpuTextureRelease(st.texture);
    try t.expect(allTexels(fake.screenOf(&window).?, &.{ 0, 0, 0, 0 }));
    try t.expectEqual(@as(u32, 1), fake.seen.clears); // the zero-fill, through the buffer's own view

    st = rig.acquire();
    try t.expect(rig.draw(st.texture, c.WGPULoadOp_Clear, c.WGPUStoreOp_Discard));
    try t.expectEqual(@as(u32, 1), fake.seen.discards);
    try eq(c.WGPUStatus_Success, rig.present());
    port.wgpuTextureRelease(st.texture);
    try t.expect(allTexels(fake.screenOf(&window).?, &.{ 0, 0, 0, 0 }));
    rig.deinit();
    try fake.expectNothingLive();
}

test "a frame that loads what nobody drew clears it to zero first" {
    var window: fake.Window = .{ .width = 8, .height = 8 };
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(8, 8);
    const st = rig.acquire();
    try t.expect(rig.draw(st.texture, c.WGPULoadOp_Load, c.WGPUStoreOp_Store));
    try t.expectEqual([4]f32{ 0, 0, 0, 0 }, fake.seen.last_clear);
    try eq(c.WGPUStatus_Success, rig.present());
    port.wgpuTextureRelease(st.texture);
    try t.expect(allTexels(fake.screenOf(&window).?, &.{ 0, 0, 0, 0 }));
    rig.deinit();
    try fake.expectNothingLive();
}

test "mailbox has three buffers and presents without waiting for the blank; immediate tears" {
    const Case = struct { mode: c.WGPUPresentMode, buffers: u32, sync: u32, flags: u32 };
    for ([_]Case{
        .{ .mode = c.WGPUPresentMode_Mailbox, .buffers = 3, .sync = 0, .flags = 0 },
        .{ .mode = c.WGPUPresentMode_Immediate, .buffers = 2, .sync = 0, .flags = dc.DXGI_PRESENT_ALLOW_TEARING },
        .{ .mode = c.WGPUPresentMode_Undefined, .buffers = 2, .sync = 1, .flags = 0 },
    }) |cs| {
        var window: fake.Window = .{};
        var rig: Rig = undefined;
        try rig.init(.{}, &window);
        const cfg = rig.config(64, 32, cs.mode);
        port.wgpuSurfaceConfigure(rig.surface, &cfg);
        try t.expectEqual(cs.buffers, fake.seen.swapchain_desc.BufferCount);
        try rig.frame();
        try t.expectEqual(cs.sync, fake.seen.last_sync_interval);
        try t.expectEqual(cs.flags, fake.seen.last_present_flags);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "without tearing the swapchain asks for none, and an occluded window presents fine" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{ .tearing = false, .present_result = d3d.DXGI_STATUS_OCCLUDED }, &window);
    rig.configure(64, 32);
    try eq(dc.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT, fake.seen.swapchain_desc.Flags);
    try rig.frame();
    try rig.frame();
    try t.expectEqual(@as(usize, 0), rig.result.errors);
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- acquiring

test "acquiring twice before presenting gives the same texture and waits on the waitable once" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    const waits = fake.seen.waits;
    const a = rig.acquire();
    const b = rig.acquire();
    try t.expect(a.texture == b.texture);
    try t.expectEqual(waits + 1, fake.seen.waits);
    try t.expectEqual(@as(u32, 100), fake.seen.last_wait_ms);
    port.wgpuTextureRelease(a.texture);
    port.wgpuTextureRelease(b.texture);
    try eq(c.WGPUStatus_Success, rig.present());
    rig.deinit();
    try fake.expectNothingLive();
}

test "an acquire with no frame free times out at the bound, and one never presented does not wait again" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{ .present_frees = false }, &window);
    rig.configure(64, 32);
    try rig.frame(); // the frame the waitable had at a latency of 1
    var st = rig.acquire();
    try eq(timeout, st.status);
    try t.expect(st.texture == null);
    try t.expectEqual(@as(u32, 100), fake.seen.last_wait_ms);
    fake.freeFrames(&window, 1); // the window showed it

    st = rig.acquire();
    try eq(optimal, st.status);
    port.wgpuTextureRelease(st.texture);
    // A configure expires the texture unpresented: its frame is still owed, so the next acquire takes the image without waiting.
    rig.configure(64, 32);
    const waits = fake.seen.waits;
    st = rig.acquire();
    try eq(optimal, st.status);
    try t.expectEqual(waits, fake.seen.waits);
    try t.expect(rig.draw(st.texture, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
    try eq(c.WGPUStatus_Success, rig.present());
    port.wgpuTextureRelease(st.texture);
    try t.expect(allTexels(fake.screenOf(&window).?, &cleared_bgra));
    rig.deinit();
    try fake.expectNothingLive();
}

test "a minimised window is Outdated, a resized one SuccessSuboptimal, and a gone one Lost" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    window.width = 0;
    window.height = 0;
    try eq(outdated, rig.acquire().status);
    window.width = 80;
    window.height = 40;
    var st = rig.acquire();
    try eq(suboptimal, st.status);
    port.wgpuTextureRelease(st.texture);
    try eq(c.WGPUStatus_Success, rig.present());
    rig.configure(80, 40);
    st = rig.acquire();
    try eq(optimal, st.status);
    port.wgpuTextureRelease(st.texture);
    try eq(c.WGPUStatus_Success, rig.present());
    window.alive = false;
    try eq(lost, rig.acquire().status);
    window.alive = true;
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- reconfiguring

test "a reconfigure resizes the window's swapchain once the queue idles, with a back-buffer reference outstanding" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false }, &window);
    rig.configure(64, 32);
    const st = rig.acquire();
    const view = port.wgpuTextureCreateView(st.texture, null);
    try t.expect(rig.drawView(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store)); // still running on the fake GPU
    window.width = 96;
    window.height = 48;
    const cfg = rig.config(96, 48, c.WGPUPresentMode_Mailbox);
    port.wgpuSurfaceConfigure(rig.surface, &cfg);
    // The fake counts a resize with the GPU still at work or a back buffer still referenced as a violation.
    try t.expectEqual(@as(u32, 1), fake.seen.resizes);
    try t.expectEqual(@as(u32, 3), fake.seen.last_resize.count);
    try t.expectEqual(@as(u32, 96), fake.seen.last_resize.width);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try t.expectEqual(@as(usize, 0), rig.result.errors);

    fake.config.auto_complete = true; // the GPU runs again (the idle wait drained it)

    // The old texture is destroyed: drawing into it is an error, and nothing reaches the GPU.
    try t.expect(!rig.drawView(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "destroyed") != null);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(st.texture);

    try rig.frame();
    try t.expectEqual(@as(usize, 96 * 48 * 4), fake.screenOf(&window).?.len);
    try t.expect(allTexels(fake.screenOf(&window).?, &cleared_bgra));
    rig.deinit();
    try fake.expectNothingLive();
}

test "unconfigure keeps the swapchain while a texture holds it, and the next configure resizes it" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    const st = rig.acquire();
    port.wgpuSurfaceUnconfigure(rig.surface);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try eq(status_error, rig.acquire().status);
    rig.configure(32, 16);
    try t.expectEqual(@as(u32, 1), fake.seen.resizes);
    port.wgpuTextureRelease(st.texture);
    try rig.frame();
    port.wgpuSurfaceUnconfigure(rig.surface); // nothing holds it now: the window's swapchain goes
    try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
    rig.configure(64, 32);
    try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
    try rig.frame();
    rig.deinit();
    try fake.expectNothingLive();
}

test "a window whose swapchain is on another device cannot have one on this device until that one is gone" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    const held = rig.acquire(); // keeps the first device's swapchain alive

    var other: dt.DeviceResult = .{};
    const desc = other.descriptor(spontaneous);
    _ = object.cast(@import("../adapter.zig").Adapter, rig.adapter, "test").requestDevice(&desc, other.info(spontaneous));
    var cfg = rig.config(64, 32, c.WGPUPresentMode_Fifo);
    cfg.device = other.device;
    port.wgpuSurfaceConfigure(rig.surface, &cfg);
    try t.expectEqual(@as(usize, 1), other.errors);
    try t.expectEqualStrings("In wgpuSurfaceConfigure: cannot create the swapchain: Unknown", other.error_text[0..other.error_len]);

    port.wgpuTextureRelease(held.texture);
    port.wgpuSurfaceConfigure(rig.surface, &cfg); // the first swapchain is gone with its texture
    try t.expectEqual(@as(usize, 1), other.errors);
    var st: c.WGPUSurfaceTexture = .{};
    port.wgpuSurfaceGetCurrentTexture(rig.surface, &st);
    try eq(optimal, st.status);
    port.wgpuTextureRelease(st.texture);
    port.wgpuSurfaceUnconfigure(rig.surface);
    port.wgpuDeviceRelease(other.device);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a configure back on the window's device after another device was refused resizes once the queue idles" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false }, &window);
    rig.configure(64, 32);
    const held = rig.acquire();
    try t.expect(rig.draw(held.texture, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store)); // still running on the fake GPU

    var other: dt.DeviceResult = .{};
    const desc = other.descriptor(spontaneous);
    _ = object.cast(@import("../adapter.zig").Adapter, rig.adapter, "test").requestDevice(&desc, other.info(spontaneous));
    var cfg = rig.config(64, 32, c.WGPUPresentMode_Fifo);
    cfg.device = other.device;
    port.wgpuSurfaceConfigure(rig.surface, &cfg); // refused: the window's swapchain is the first device's
    try t.expectEqual(@as(usize, 1), other.errors);
    port.wgpuDeviceRelease(other.device);

    // The surface forgot the first configuration, which the texture keeps; the window's swapchain is resized for the new one
    // only once the work using the old buffers is done (the fake counts a resize with the queue busy as a violation).
    rig.configure(32, 16);
    try t.expectEqual(@as(u32, 1), fake.seen.resizes);
    fake.config.auto_complete = true;
    port.wgpuTextureRelease(held.texture);
    try rig.frame();
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- failures

test "a swapchain that cannot be made, or whose buffers cannot be had, leaves the surface unconfigured and nothing behind" {
    for ([_][]const u8{ "CreateSwapChainForHwnd", "GetBuffer", "GetFrameLatencyWaitableObject" }) |method| {
        var window: fake.Window = .{};
        var rig: Rig = undefined;
        try rig.init(.{ .fail_method = method }, &window);
        rig.configure(64, 32);
        try t.expectEqual(@as(usize, 1), rig.result.errors);
        try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
        try eq(status_error, rig.acquire().status);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "a resize that fails leaves the old configuration's swapchain to the next configure" {
    for ([_][]const u8{ "ResizeBuffers", "GetBuffer" }) |method| {
        var window: fake.Window = .{};
        var rig: Rig = undefined;
        try rig.init(.{ .fail_method = method, .fail_after = if (std.mem.eql(u8, method, "GetBuffer")) 2 else 0 }, &window);
        rig.configure(64, 32);
        const held = rig.acquire();
        rig.configure(32, 16);
        try t.expectEqual(@as(usize, 1), rig.result.errors);
        try t.expectEqual(@as(i32, 1), fake.seen.live_swapchains);
        port.wgpuTextureRelease(held.texture);
        fake.config.fail_method = null;
        rig.configure(32, 16);
        try rig.frame();
        try t.expectEqual(@as(usize, 32 * 16 * 4), fake.screenOf(&window).?.len);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "the create_object fault fails the swapchain with out of memory" {
    fault.reset();
    defer fault.reset();
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    fault.failDriver(.create_object, 0);
    rig.configure(64, 32);
    try t.expect(fault.driverInjected());
    try t.expectEqualStrings("In wgpuSurfaceConfigure: cannot create the swapchain: OutOfDeviceMemory", rig.lastError());
    rig.configure(64, 32);
    try rig.frame();
    rig.deinit();
    try fake.expectNothingLive();
}

test "the acquire fault answers Outdated or Lost, and the present fault loses the device after presenting" {
    fault.reset();
    defer fault.reset();
    for ([_]fault.AcquireFailure{ .out_of_date, .surface_lost }, [_]c.WGPUSurfaceGetCurrentTextureStatus{ outdated, lost }) |f, want| {
        var window: fake.Window = .{};
        var rig: Rig = undefined;
        try rig.init(.{}, &window);
        rig.configure(64, 32);
        fault.failDriver(.{ .acquire = f }, 0);
        try eq(want, rig.acquire().status);
        rig.configure(64, 32);
        try rig.frame();
        rig.deinit();
        try fake.expectNothingLive();
    }
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    const st = rig.acquire();
    fault.failDriver(.present, 0);
    try eq(c.WGPUStatus_Error, rig.present());
    try t.expectEqual(@as(u32, 1), fake.seen.presents);
    try t.expect(rig.result.devicePtr().isLost());
    port.wgpuTextureRelease(st.texture);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a device removed before a present is lost at the present" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    const st = rig.acquire();
    try t.expect(rig.draw(st.texture, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
    fake.remove(d3d.DXGI_ERROR_DEVICE_REMOVED);
    try eq(c.WGPUStatus_Error, rig.present());
    try t.expect(rig.result.devicePtr().isLost());
    port.wgpuTextureRelease(st.texture);
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- lifetimes

test "the surface, device, adapter and instance go in any order, with a texture held to the end" {
    for (0..24) |code| {
        var window: fake.Window = .{};
        var rig: Rig = undefined;
        try rig.init(.{}, &window);
        rig.configure(64, 32);
        try rig.frame();
        const held = rig.acquire();
        port.wgpuQueueRelease(rig.queue);
        var remaining = [_]u8{ 0, 1, 2, 3 };
        var left: usize = 4;
        var rest = code;
        while (left > 0) : (left -= 1) {
            const pick = rest % left;
            rest /= left;
            switch (remaining[pick]) {
                0 => port.wgpuSurfaceRelease(rig.surface),
                1 => port.wgpuDeviceRelease(rig.dev),
                2 => port.wgpuAdapterRelease(rig.adapter),
                else => rig.inst.releasePublic(),
            }
            remaining[pick] = remaining[left - 1];
        }
        port.wgpuTextureRelease(held.texture);
        try fake.expectNothingLive();
    }
}

test "views of a back buffer take render-target view slots and give them back" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    const st = rig.acquire();
    const rtvs = &rig.result.devicePtr().hal.d3d12.rtvs;
    const before = rtvs.freeCount();
    var views: [4]c.WGPUTextureView = undefined;
    for (&views) |*v| v.* = port.wgpuTextureCreateView(st.texture, null);
    try t.expectEqual(before - 4, rtvs.freeCount());
    for (views) |v| port.wgpuTextureViewRelease(v);
    try t.expectEqual(before, rtvs.freeCount());
    port.wgpuTextureRelease(st.texture);
    try eq(c.WGPUStatus_Success, rig.present());
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- composition surfaces

test "a composition surface gets a flip-sequential, stretched swapchain with no window from its first configure, for the host" {
    var rig: Rig = undefined;
    try rig.initComposition(.{});
    var caps: c.WGPUSurfaceCapabilities = .{};
    try eq(c.WGPUStatus_Success, port.wgpuSurfaceGetCapabilities(rig.surface, rig.adapter, &caps));
    try t.expectEqual(@as(usize, 2), caps.presentModeCount); // no tearing: the compositor shows it
    port.wgpuSurfaceCapabilitiesFreeMembers(caps);

    rig.configure(64, 32);
    const desc = fake.seen.swapchain_desc;
    try t.expectEqual(@as(u32, 1), fake.seen.composition_swapchains);
    try t.expectEqual(@as(u32, 64), desc.Width);
    try t.expectEqual(@as(u32, 32), desc.Height);
    try eq(dc.DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL, desc.SwapEffect);
    try eq(dc.DXGI_SCALING_STRETCH, desc.Scaling);
    try t.expectEqual(@as(u32, 2), desc.BufferCount);
    try eq(dc.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT, desc.Flags);
    try t.expectEqual(@as(u32, 1), fake.seen.max_latency);
    try t.expectEqual(@as(u32, 0), fake.seen.window_flags); // no window to associate

    const chain = ext.surfaceCompositionSwapChain(rig.surface).?;
    try t.expectEqual(@as(u32, 2), fake.chainRefs(chain)); // the surface's and the host's
    try rig.frame();
    try t.expect(allTexels(fake.screenOfChain(chain).?, &cleared_bgra));

    // A resize is a configure: the same swapchain, resized. No window can disagree with its size, so no acquire is suboptimal.
    rig.configure(96, 48);
    try t.expectEqual(@as(u32, 1), fake.seen.resizes);
    const again = ext.surfaceCompositionSwapChain(rig.surface).?;
    try t.expect(again == chain);
    releaseChain(again);
    const st = rig.acquire();
    try eq(optimal, st.status);
    try t.expect(rig.draw(st.texture, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
    try eq(c.WGPUStatus_Success, rig.present());
    port.wgpuTextureRelease(st.texture);
    try t.expectEqual(@as(usize, 96 * 48 * 4), fake.screenOfChain(chain).?.len);

    // The host's reference outlives the surface's.
    rig.deinit();
    try t.expectEqual(@as(u32, 1), fake.chainRefs(chain));
    releaseChain(chain);
    try fake.expectNothingLive();
}

test "the composition scale is the swapchain's inverse transform, set when it is made and by the acquire after a change" {
    var rig: Rig = undefined;
    try rig.initComposition(.{});
    ext.surfaceSetCompositionScale(rig.surface, 2, 1.25); // before there is a swapchain
    rig.configure(64, 32);
    try t.expectEqual(@as(u32, 1), fake.seen.matrix_sets);
    const m = fake.seen.matrix;
    try t.expectEqual([6]f32{ 0.5, 0, 0, 0.8, 0, 0 }, [6]f32{ m._11, m._12, m._21, m._22, m._31, m._32 });

    // Set from the host's thread, it reaches the swapchain on the render thread's next acquire.
    ext.surfaceSetCompositionScale(rig.surface, 4, 4);
    try t.expectEqual(@as(u32, 1), fake.seen.matrix_sets);
    try rig.frame();
    try t.expectEqual(@as(u32, 2), fake.seen.matrix_sets);
    try t.expectEqual(@as(f32, 0.25), fake.seen.matrix._11);
    try t.expectEqual(@as(f32, 0.25), fake.seen.matrix._22);
    try rig.frame();
    try t.expectEqual(@as(u32, 2), fake.seen.matrix_sets);

    // A resize sets it again, and a scale that is not a positive number is ignored.
    rig.configure(96, 48);
    try t.expectEqual(@as(u32, 3), fake.seen.matrix_sets);
    ext.surfaceSetCompositionScale(rig.surface, 0, 1);
    ext.surfaceSetCompositionScale(rig.surface, 1, std.math.nan(f32));
    try rig.frame();
    try t.expectEqual(@as(u32, 3), fake.seen.matrix_sets);
    try t.expectEqual(@as(f32, 0.25), fake.seen.matrix._11);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a window's surface has no composition swapchain and ignores a composition scale" {
    var window: fake.Window = .{};
    var rig: Rig = undefined;
    try rig.init(.{}, &window);
    rig.configure(64, 32);
    ext.surfaceSetCompositionScale(rig.surface, 2, 2);
    try rig.frame();
    try t.expectEqual(@as(u32, 0), fake.seen.matrix_sets);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a composition swapchain that cannot be made leaves the surface unconfigured, and the create_object fault is out of memory" {
    var rig: Rig = undefined;
    try rig.initComposition(.{ .fail_method = "CreateSwapChainForComposition" });
    rig.configure(64, 32);
    try t.expectEqual(@as(usize, 1), rig.result.errors);
    try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
    try eq(status_error, rig.acquire().status);
    rig.deinit();
    try fake.expectNothingLive();

    fault.reset();
    defer fault.reset();
    try rig.initComposition(.{});
    fault.failDriver(.create_object, 0);
    rig.configure(64, 32);
    try t.expect(fault.driverInjected());
    try t.expectEqualStrings("In wgpuSurfaceConfigure: cannot create the swapchain: OutOfDeviceMemory", rig.lastError());
    rig.configure(64, 32);
    try rig.frame();
    rig.deinit();
    try fake.expectNothingLive();
}

test "a composition swapchain a texture still holds outlives unconfigure, and the next configure resizes that same chain" {
    var rig: Rig = undefined;
    try rig.initComposition(.{});
    rig.configure(64, 32);
    const before = ext.surfaceCompositionSwapChain(rig.surface).?;
    const st = rig.acquire();
    port.wgpuSurfaceUnconfigure(rig.surface);
    rig.configure(32, 16);
    const after = ext.surfaceCompositionSwapChain(rig.surface).?;
    releaseChain(after);
    releaseChain(before);
    try t.expect(before == after);
    try t.expectEqual(@as(u32, 32), fake.seen.last_resize.width);
    port.wgpuTextureRelease(st.texture);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a device lost making a swapchain is lost at the call the surface's kind makes" {
    for ([_][]const u8{ "CreateSwapChainForHwnd", "CreateSwapChainForComposition" }) |method| {
        var window: fake.Window = .{};
        var rig: Rig = undefined;
        const cfg: fake.Config = .{ .fail_method = method, .swapchain_failure = d3d.DXGI_ERROR_DEVICE_REMOVED };
        if (std.mem.endsWith(u8, method, "Hwnd")) try rig.init(cfg, &window) else try rig.initComposition(cfg);
        rig.configure(64, 32);
        try t.expect(rig.result.devicePtr().isLost());
        const text = rig.result.lost_text[0..rig.result.lost_len];
        if (std.mem.indexOf(u8, text, method) == null) {
            std.debug.print("the loss of {s} says: {s}\n", .{ method, text });
            return error.TestUnexpectedResult;
        }
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "no Vulkan adapter is given for a composition surface, and the default request gives a D3D12 one" {
    if (comptime !hal.has_vulkan) return error.SkipZigTest;
    var source = @import("../vulkan/fake_vk.zig").startEveryFeature();
    fake.reset(.{ .adapters = &.{.{ .name = "Arc" }} });
    source.d3d12 = fake.source().d3d12;
    const inst = try instance_mod.Instance.create(std.heap.page_allocator, true, source, .{});
    const surface = makeCompositionSurface(inst).?;

    var vk: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&.{ .backendType = c.WGPUBackendType_Vulkan, .compatibleSurface = surface }, vk.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Unavailable, vk.status);
    try t.expectEqualStrings("no adapter can present to the compatible surface", vk.message());

    var any: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&.{ .compatibleSurface = surface }, any.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Success, any.status);
    try t.expect(any.adapterPtr().hal == .d3d12);

    // Without the surface the same request gives the Vulkan device, which cannot present to it.
    var plain: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&.{}, plain.info(spontaneous));
    try t.expect(plain.adapterPtr().hal == .vulkan);
    var caps: c.WGPUSurfaceCapabilities = .{};
    try eq(c.WGPUStatus_Error, port.wgpuSurfaceGetCapabilities(surface, plain.adapter, &caps));

    port.wgpuAdapterRelease(plain.adapter);
    port.wgpuAdapterRelease(any.adapter);
    port.wgpuSurfaceRelease(surface);
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "a compatible surface of another instance ends the request with Error" {
    fake.reset(.{ .adapters = &.{.{ .name = "Arc" }} });
    const inst = try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{});
    const other = try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{});
    const surface = makeCompositionSurface(other).?;
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&.{ .compatibleSurface = surface }, ar.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Error, ar.status);
    try t.expectEqualStrings("the compatible surface belongs to another instance", ar.message());
    port.wgpuSurfaceRelease(surface);
    other.releasePublic();
    inst.releasePublic();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- the system's D3D12

/// A real window for the system tests, with its client area `w` by `h`.
const SystemWindow = struct {
    hwnd: dc.HWND,

    const user32 = struct {
        const WNDCLASSEXW = extern struct {
            cbSize: u32 = @sizeOf(WNDCLASSEXW),
            style: u32 = 0,
            lpfnWndProc: *const fn (dc.HWND, u32, usize, isize) callconv(.winapi) isize,
            cbClsExtra: i32 = 0,
            cbWndExtra: i32 = 0,
            hInstance: ?*anyopaque = null,
            hIcon: ?*anyopaque = null,
            hCursor: ?*anyopaque = null,
            hbrBackground: ?*anyopaque = null,
            lpszMenuName: ?[*:0]const u16 = null,
            lpszClassName: [*:0]const u16,
            hIconSm: ?*anyopaque = null,
        };
        extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(.winapi) u16;
        extern "user32" fn CreateWindowExW(u32, [*:0]const u16, [*:0]const u16, u32, i32, i32, i32, i32, ?*anyopaque, ?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.winapi) dc.HWND;
        extern "user32" fn PeekMessageW(*anyopaque, ?*anyopaque, u32, u32, u32) callconv(.winapi) i32;
        extern "user32" fn TranslateMessage(*const anyopaque) callconv(.winapi) i32;
        extern "user32" fn DispatchMessageW(*const anyopaque) callconv(.winapi) isize;
        extern "user32" fn ShowWindow(dc.HWND, i32) callconv(.winapi) i32;
        extern "user32" fn DestroyWindow(dc.HWND) callconv(.winapi) i32;
        extern "user32" fn DefWindowProcW(dc.HWND, u32, usize, isize) callconv(.winapi) isize;
        extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?*anyopaque;
        extern "user32" fn SetWindowPos(dc.HWND, ?*anyopaque, i32, i32, i32, i32, u32) callconv(.winapi) i32;
    };
    const class = std.unicode.utf8ToUtf16LeStringLiteral("wgz_d3d12_surface_test");

    fn proc(hwnd: dc.HWND, msg: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
        return user32.DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    var registered = false;

    fn open(w: i32, h: i32) !SystemWindow {
        if (!registered) {
            const wc: user32.WNDCLASSEXW = .{ .lpfnWndProc = proc, .hInstance = user32.GetModuleHandleW(null), .lpszClassName = class };
            if (user32.RegisterClassExW(&wc) == 0) return error.NoWindow;
            registered = true;
        }
        const popup = 0x8000_0000; // WS_POPUP: the client area is the whole window
        const hwnd = user32.CreateWindowExW(0, class, class, popup, 0, 0, w, h, null, null, user32.GetModuleHandleW(null), null);
        if (hwnd == null) return error.NoWindow;
        // Shown, not activated: DXGI gives a hidden window's swapchain its frames back only once it is composed.
        _ = user32.ShowWindow(hwnd, 4); // SW_SHOWNOACTIVATE
        return .{ .hwnd = hwnd };
    }

    fn pump() void {
        var msg: [64]u8 align(8) = undefined;
        while (user32.PeekMessageW(&msg, null, 0, 0, 1) != 0) {
            _ = user32.TranslateMessage(&msg);
            _ = user32.DispatchMessageW(&msg);
        }
    }

    fn resize(self: SystemWindow, w: i32, h: i32) void {
        const no_move_zorder_activate = 0x2 | 0x4 | 0x10;
        _ = user32.SetWindowPos(self.hwnd, null, 0, 0, w, h, no_move_zorder_activate);
    }

    fn close(self: SystemWindow) void {
        _ = user32.DestroyWindow(self.hwnd);
    }
};

test "the system's D3D12 presents to a window on the GPU and on WARP, through a resize with a texture held (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ d3d12_only, .{ .backendType = c.WGPUBackendType_D3D12, .forceFallbackAdapter = 1 } }) |options| {
        const window = try SystemWindow.open(64, 32);
        defer window.close();
        var rig: Rig = undefined;
        try rig.initOn(try instance_mod.createSystem(), options, .{ .hwnd = window.hwnd });
        defer rig.deinit();
        rig.configure(64, 32);
        for (0..3) |_| try rig.frame();
        window.resize(96, 48);
        const held = rig.acquireFrame();
        try eq(suboptimal, held.status);
        const view = port.wgpuTextureCreateView(held.texture, null);
        try t.expect(rig.drawView(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
        const cfg = rig.config(96, 48, c.WGPUPresentMode_Mailbox);
        port.wgpuSurfaceConfigure(rig.surface, &cfg);
        port.wgpuTextureViewRelease(view);
        port.wgpuTextureRelease(held.texture);
        for (0..3) |_| try rig.frame();
        var srgb = rig.config(96, 48, c.WGPUPresentMode_Fifo);
        srgb.format = c.WGPUTextureFormat_BGRA8UnormSrgb;
        port.wgpuSurfaceConfigure(rig.surface, &srgb);
        for (0..2) |_| try rig.frame();
        // A frame nothing drew into is cleared before it is shown.
        const st = rig.acquireFrame();
        try eq(c.WGPUStatus_Success, rig.present());
        port.wgpuTextureRelease(st.texture);
        port.wgpuSurfaceUnconfigure(rig.surface);
        try t.expectEqual(@as(usize, 0), rig.result.errors);
        try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0);
    }
}

test "the system's D3D12 presents to an unattached composition swapchain on the GPU and on WARP (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ d3d12_only, .{ .backendType = c.WGPUBackendType_D3D12, .forceFallbackAdapter = 1 } }) |options| {
        var rig: Rig = undefined;
        try rig.initOn(try instance_mod.createSystem(), options, .composition);
        defer rig.deinit();
        ext.surfaceSetCompositionScale(rig.surface, 1.5, 1.5);
        rig.configure(64, 32);
        releaseChain(ext.surfaceCompositionSwapChain(rig.surface) orelse return error.NoSwapchain);
        for (0..3) |_| try rig.frame();
        ext.surfaceSetCompositionScale(rig.surface, 2, 2);
        const cfg = rig.config(96, 48, c.WGPUPresentMode_Mailbox);
        port.wgpuSurfaceConfigure(rig.surface, &cfg);
        for (0..3) |_| try rig.frame();
        var srgb = rig.config(96, 48, c.WGPUPresentMode_Fifo);
        srgb.format = c.WGPUTextureFormat_BGRA8UnormSrgb;
        port.wgpuSurfaceConfigure(rig.surface, &srgb);
        for (0..2) |_| try rig.frame();
        port.wgpuSurfaceUnconfigure(rig.surface);
        try t.expectEqual(@as(usize, 0), rig.result.errors);
        try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0);
    }
}
