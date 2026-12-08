//! Presentable GPU surface over `webgpu.h` (native only). Platform backends (`surface_win32`)
//! create one from a native window handle; configuration, acquire and present are shared.
const std = @import("std");
const gpu = @import("gpu.zig");
const c = gpu.c;

comptime {
    if (gpu.is_wasm) @compileError("surface is native-only");
}

/// The port, for its composition entry points (`src/port/ext.zig`); only a port build has it.
const wgz_port = if (gpu.impl == .port) @import("wgz_port") else struct {};
const shader_abi = @import("shader_abi");

/// Whether this build can make a composition surface (`Surface.forComposition`): the port with its D3D12 backend.
pub const composition_supported = gpu.impl == .port and std.mem.indexOfScalar(gpu.BackendType, gpu.backends, .d3d12) != null;

/// Presentation timing.
pub const PresentMode = enum(u32) {
    /// Vsync; always available.
    fifo = c.WGPUPresentMode_Fifo,
    fifo_relaxed = c.WGPUPresentMode_FifoRelaxed,
    immediate = c.WGPUPresentMode_Immediate,
    mailbox = c.WGPUPresentMode_Mailbox,
};

/// How a surface is configured.
pub const Config = struct {
    device: gpu.Device,
    format: gpu.TextureFormat,
    width: u32,
    height: u32,
    usage: gpu.TextureUsage = .{ .render_attachment = true },
    present_mode: PresentMode = .fifo,
};

/// Result class of `Surface.acquire`.
pub const AcquireStatus = enum {
    /// Texture is usable.
    ok,
    /// Texture is usable but the surface no longer matches the window ideally; reconfigure soon.
    suboptimal,
    /// No frame yet (GPU busy or window occluded); skip this frame.
    timeout,
    /// Window size or properties changed; reconfigure and retry.
    outdated,
    /// Surface was lost; reconfigure (recreate if that keeps failing).
    lost,
    /// Unrecoverable for this frame (e.g. not configured, out of memory).
    failed,
};

/// A texture acquired from the surface. Release with `Frame.deinit` after `Surface.present`.
pub const Frame = struct {
    status: AcquireStatus,
    texture: ?gpu.Texture,

    /// Drops the texture reference (no-op if none was returned).
    pub fn deinit(self: Frame) void {
        if (self.texture) |t| t.deinit();
    }
};

/// A configurable, presentable window surface.
pub const Surface = struct {
    handle: @typeInfo(c.WGPUSurface).optional.child,

    /// Wraps a Win32 window. `hinstance` is the module that owns the window class.
    pub fn fromHwnd(instance: gpu.Instance, hinstance: ?*anyopaque, hwnd: *anyopaque) gpu.Error!Surface {
        var src: c.WGPUSurfaceSourceWindowsHWND = .{
            .chain = .{ .next = null, .sType = c.WGPUSType_SurfaceSourceWindowsHWND },
            .hinstance = hinstance,
            .hwnd = hwnd,
        };
        const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &src.chain, .label = .{ .data = null, .length = std.math.maxInt(usize) } };
        return .{ .handle = c.wgpuInstanceCreateSurface(instance.handle, &desc) orelse return error.CreateFailed };
    }

    /// Wraps an Android `ANativeWindow*` (Vulkan). The caller keeps its own window reference and must
    /// keep the window alive until `deinit`.
    pub fn fromAndroidNativeWindow(instance: gpu.Instance, window: *anyopaque) gpu.Error!Surface {
        var src: c.WGPUSurfaceSourceAndroidNativeWindow = .{
            .chain = .{ .next = null, .sType = c.WGPUSType_SurfaceSourceAndroidNativeWindow },
            .window = window,
        };
        const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &src.chain, .label = .{ .data = null, .length = std.math.maxInt(usize) } };
        return .{ .handle = c.wgpuInstanceCreateSurface(instance.handle, &desc) orelse return error.CreateFailed };
    }

    /// Wraps an X11 window through an xcb connection (Vulkan on Linux). `connection` is an `xcb_connection_t*` the caller opened for
    /// the driver's use and keeps open until after `deinit`; `window` must already exist on the server.
    pub fn fromXcbWindow(instance: gpu.Instance, connection: *anyopaque, window: u32) gpu.Error!Surface {
        var src: c.WGPUSurfaceSourceXCBWindow = .{
            .chain = .{ .next = null, .sType = c.WGPUSType_SurfaceSourceXCBWindow },
            .connection = connection,
            .window = window,
        };
        const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &src.chain, .label = .{ .data = null, .length = std.math.maxInt(usize) } };
        return .{ .handle = c.wgpuInstanceCreateSurface(instance.handle, &desc) orelse return error.CreateFailed };
    }

    /// A surface with no window, whose swapchain the host puts into its own composition tree (a XAML `SwapChainPanel` through
    /// `ISwapChainPanelNative::SetSwapChain`, or `IDCompositionVisual::SetContent`): the first `configure` makes a DXGI
    /// composition swapchain, which `compositionSwapChain` hands to the host. Only a D3D12 adapter presents to it, so request
    /// the adapter with it as `compatible_surface`. `error.CreateFailed` in a build without the port's D3D12 backend
    /// (`composition_supported`).
    pub fn forComposition(instance: gpu.Instance) gpu.Error!Surface {
        if (comptime !composition_supported) return error.CreateFailed;
        var src: shader_abi.WgzSurfaceSourceComposition = .{ .chain = .{ .next = null, .sType = shader_abi.s_type_surface_composition } };
        const desc: c.WGPUSurfaceDescriptor = .{ .nextInChain = &src.chain, .label = .{ .data = null, .length = std.math.maxInt(usize) } };
        return .{ .handle = c.wgpuInstanceCreateSurface(instance.handle, &desc) orelse return error.CreateFailed };
    }

    /// The composition surface's DXGI swapchain (an `IDXGISwapChain1*`) as a new reference, which the caller releases
    /// (`IUnknown::Release`) once it has handed it to its panel or visual on the UI thread. It is the same swapchain from one
    /// configure to the next on the same device (a configure resizes it), across an `unconfigure` too while a texture of the old
    /// configuration is alive (which keeps it); once `unconfigure` has released it, or after a configure on another device, it is
    /// a new one to attach again, so a host compares it after each configure with the one it attached. Null before the first
    /// configure, and for a window's surface. Callable from any thread.
    pub fn compositionSwapChain(self: Surface) ?*anyopaque {
        if (comptime !composition_supported) return null;
        return wgz_port.ext.surfaceCompositionSwapChain(self.handle);
    }

    /// Tells a composition surface the scale its host shows it at (a `SwapChainPanel`'s `CompositionScaleX` and `Y`), so that
    /// its swapchain, sized in pixels, is shown one texel per pixel; the swapchain takes it by the next `acquire`. A scale that is
    /// not positive and finite is ignored, and so is a window's surface. Callable from any thread.
    pub fn setCompositionScale(self: Surface, x: f32, y: f32) void {
        if (comptime !composition_supported) return;
        wgz_port.ext.surfaceSetCompositionScale(self.handle, x, y);
    }

    /// Drops this reference.
    pub fn deinit(self: Surface) void {
        c.wgpuSurfaceRelease(self.handle);
    }

    /// A format the surface supports: bgra8_unorm or rgba8_unorm if offered, else the first listed.
    pub fn preferredFormat(self: Surface, adapter: gpu.Adapter) ?gpu.TextureFormat {
        var caps: c.WGPUSurfaceCapabilities = .{};
        if (c.wgpuSurfaceGetCapabilities(self.handle, adapter.handle, &caps) != c.WGPUStatus_Success) return null;
        defer c.wgpuSurfaceCapabilitiesFreeMembers(caps);
        if (caps.formatCount == 0) return null;
        return pickFormat(caps.formats[0..caps.formatCount]);
    }

    /// bgra8_unorm or rgba8_unorm if `fmts` has one (in that order), else the first; null for none.
    fn pickFormat(fmts: []const c.WGPUTextureFormat) ?gpu.TextureFormat {
        if (fmts.len == 0) return null;
        for ([_]gpu.TextureFormat{ .bgra8_unorm, .rgba8_unorm }) |want| {
            for (fmts) |f| if (f == @backingInt(want)) return want;
        }
        return @fromBackingInt(fmts[0]);
    }

    /// Whether `mode` is supported with `adapter`.
    pub fn supportsPresentMode(self: Surface, adapter: gpu.Adapter, mode: PresentMode) bool {
        var caps: c.WGPUSurfaceCapabilities = .{};
        if (c.wgpuSurfaceGetCapabilities(self.handle, adapter.handle, &caps) != c.WGPUStatus_Success) return false;
        defer c.wgpuSurfaceCapabilitiesFreeMembers(caps);
        for (caps.presentModes[0..caps.presentModeCount]) |m| if (m == @backingInt(mode)) return true;
        return false;
    }

    /// (Re)configures the surface. Sizes must be non-zero.
    pub fn configure(self: Surface, cfg: Config) void {
        const cc: c.WGPUSurfaceConfiguration = .{
            .device = cfg.device.handle,
            .format = @backingInt(cfg.format),
            .usage = @bitCast(cfg.usage),
            .width = cfg.width,
            .height = cfg.height,
            .alphaMode = c.WGPUCompositeAlphaMode_Auto,
            .presentMode = @backingInt(cfg.present_mode),
        };
        c.wgpuSurfaceConfigure(self.handle, &cc);
    }

    /// Drops the swapchain (e.g. while the window is zero-sized).
    pub fn unconfigure(self: Surface) void {
        c.wgpuSurfaceUnconfigure(self.handle);
    }

    /// Acquires the next texture to render to.
    pub fn acquire(self: Surface) Frame {
        // Test seam: the armed acquire reports a timeout (no texture), as an occluded window or a busy GPU does.
        if (gpu.fault.hit(.surface_acquire)) return .{ .status = .timeout, .texture = null };
        var st: c.WGPUSurfaceTexture = .{};
        c.wgpuSurfaceGetCurrentTexture(self.handle, &st);
        const status: AcquireStatus = switch (st.status) {
            c.WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal => .ok,
            c.WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal => .suboptimal,
            c.WGPUSurfaceGetCurrentTextureStatus_Timeout => .timeout,
            c.WGPUSurfaceGetCurrentTextureStatus_Outdated => .outdated,
            c.WGPUSurfaceGetCurrentTextureStatus_Lost => .lost,
            else => .failed,
        };
        const tex: ?gpu.Texture = if (st.texture) |t| .{ .handle = t } else null;
        return .{ .status = status, .texture = tex };
    }

    /// Presents the texture last returned by `acquire`.
    pub fn present(self: Surface) void {
        _ = c.wgpuSurfacePresent(self.handle);
    }
};

test "the preferred format is bgra8 or rgba8 when offered, else the first, else none" {
    const t = std.testing;
    const bgra: c.WGPUTextureFormat = @backingInt(gpu.TextureFormat.bgra8_unorm);
    const rgba: c.WGPUTextureFormat = @backingInt(gpu.TextureFormat.rgba8_unorm);
    const rgba16: c.WGPUTextureFormat = @backingInt(gpu.TextureFormat.rgba16_float);
    try t.expectEqual(gpu.TextureFormat.bgra8_unorm, Surface.pickFormat(&.{ rgba16, rgba, bgra }).?);
    try t.expectEqual(gpu.TextureFormat.rgba8_unorm, Surface.pickFormat(&.{ rgba16, rgba }).?);
    try t.expectEqual(gpu.TextureFormat.rgba16_float, Surface.pickFormat(&.{rgba16}).?);
    try t.expect(Surface.pickFormat(&.{}) == null);
}

test "a build without the port's D3D12 backend makes no composition surface" {
    if (comptime composition_supported) return error.SkipZigTest;
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    try std.testing.expectError(error.CreateFailed, Surface.forComposition(instance));
}

test "a composition surface takes a D3D12 adapter, presents unattached, and gives the host its swapchain (Windows, D3D12 port)" {
    if (comptime !composition_supported) return error.SkipZigTest;
    const t = std.testing;
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const s = try Surface.forComposition(instance);
    defer s.deinit();
    const adapter = try instance.requestAdapter(.{ .compatible_surface = s.handle });
    defer adapter.deinit();
    try t.expectEqual(gpu.BackendType.d3d12, adapter.info().backend);
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();
    try t.expect(s.compositionSwapChain() == null);
    s.setCompositionScale(1.5, 1.5);
    s.configure(.{ .device = device, .format = .bgra8_unorm, .width = 64, .height = 32 });
    const chain = s.compositionSwapChain() orelse return error.NoSwapchain;
    // The host's reference, dropped as a host would once its panel holds the swapchain.
    const IUnknown = extern struct { query: *const anyopaque, add_ref: *const anyopaque, release: *const fn (*anyopaque) callconv(.winapi) u32 };
    _ = @as(*const *const IUnknown, @ptrCast(@alignCast(chain))).*.release(chain);
    for (0..3) |_| {
        var frame = s.acquire();
        var tries: u32 = 0;
        while (frame.status == .timeout and tries < 50) : (tries += 1) frame = s.acquire();
        try t.expectEqual(AcquireStatus.ok, frame.status);
        s.present(); // a frame nothing drew into is shown cleared
        frame.deinit();
    }
    s.unconfigure();
}
