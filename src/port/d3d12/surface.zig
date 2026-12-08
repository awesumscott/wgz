//! D3D12's half of window surfaces and presentation (`docs/design/d3d12-backend.md`, "Surfaces"): a flip-model DXGI swapchain on
//! an HWND, made on the device's queue by the first configure and resized by the next ones (DXGI allows one swapchain per window
//! for its life), with its frame-latency waitable at a latency of 1, which an acquire waits on for at most the core's bound.
//!
//! A window's `Surface` (the target) holds the DXGI swapchain and its back buffers. Each `Swapchain` the core makes is one
//! configuration of it: it holds the render-target views of that configuration's buffers, and the DXGI swapchain lives while any
//! configuration does. A new configuration on the same device releases the buffers and calls `ResizeBuffers`, once the core has
//! waited for the queue to idle (`Device.swapchain_needs_idle`) and expired the textures of the old one.
//!
//! The waitable gives a frame per present. An acquire that took one and was never presented (its texture expired by a configure,
//! or dropped) still owes it, so the next acquire takes the image without waiting again.
//!
//! A composition surface (`WgzSurfaceSourceComposition`) has no window: its swapchain is made by `CreateSwapChainForComposition`
//! (flip-sequential, stretched, no tearing), sized only by configure, and handed to the host (`compositionChain`), which attaches it
//! to its visual tree on its own UI thread. The host's DPI scale (`setScale`) becomes the swapchain's inverse transform on the
//! render thread: when the swapchain is made or resized, and by the first acquire after a change.
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const surface = @import("../surface.zig");
const d3d_texture = @import("texture.zig");
const d3d_device = @import("device.zig");
const abi = @import("shader_abi");
const object = @import("../object.zig");

const Allocator = std.mem.Allocator;
const dc = d3d.c;
const Device = d3d_device.Device;

/// The most back buffers a swapchain has (three, for mailbox).
pub const max_buffers = 3;

/// A surface format: what `webgpu.h` names, the swapchain's buffer format, and the format its texels are viewed as (an sRGB
/// surface format is a linear buffer with an sRGB render-target view).
pub const Format = struct { wgpu: c.WGPUTextureFormat, buffer: dc.DXGI_FORMAT, view: dc.DXGI_FORMAT };

/// The formats a flip-model swapchain offers, in the order `webgpu.h` lists a surface's (its first is the preferred one).
pub const surface_formats = [_]Format{
    .{ .wgpu = c.WGPUTextureFormat_BGRA8Unorm, .buffer = dc.DXGI_FORMAT_B8G8R8A8_UNORM, .view = dc.DXGI_FORMAT_B8G8R8A8_UNORM },
    .{ .wgpu = c.WGPUTextureFormat_BGRA8UnormSrgb, .buffer = dc.DXGI_FORMAT_B8G8R8A8_UNORM, .view = dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB },
    .{ .wgpu = c.WGPUTextureFormat_RGBA8Unorm, .buffer = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .view = dc.DXGI_FORMAT_R8G8B8A8_UNORM },
    .{ .wgpu = c.WGPUTextureFormat_RGBA8UnormSrgb, .buffer = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .view = dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB },
    .{ .wgpu = c.WGPUTextureFormat_RGBA16Float, .buffer = dc.DXGI_FORMAT_R16G16B16A16_FLOAT, .view = dc.DXGI_FORMAT_R16G16B16A16_FLOAT },
    .{ .wgpu = c.WGPUTextureFormat_RGB10A2Unorm, .buffer = dc.DXGI_FORMAT_R10G10B10A2_UNORM, .view = dc.DXGI_FORMAT_R10G10B10A2_UNORM },
};

/// A present mode, as the swapchain's native value: how many buffers it has and how it presents.
pub const Mode = enum(u32) {
    /// `Present(1, 0)`: waits for the vertical blank.
    fifo,
    /// `Present(0, 0)` with three buffers: the newest frame replaces a queued one.
    mailbox,
    /// `Present(0, ALLOW_TEARING)`: shown at once, tearing.
    immediate,

    /// The buffers a swapchain of the mode has.
    pub fn buffers(self: Mode) u32 {
        return if (self == .mailbox) 3 else 2;
    }

    /// `Present`'s sync interval and flags.
    pub fn presentArgs(self: Mode) struct { dc.UINT, dc.UINT } {
        return switch (self) {
            .fifo => .{ 1, 0 },
            .mailbox => .{ 0, 0 },
            .immediate => .{ 0, dc.DXGI_PRESENT_ALLOW_TEARING },
        };
    }
};

/// What configuring needs that the core's capabilities do not say: nothing, DXGI takes any size.
pub const Caps = struct {
    /// The swapchain size for a surface configured `width` by `height`: that size (DXGI scales it to the window).
    pub fn extent(_: *const Caps, width: u32, height: u32) surface.Extent {
        return .{ .width = width, .height = height };
    }
};

/// What a surface offers: the flip-model formats, fifo and mailbox (immediate when the swapchain may tear), an opaque window, and
/// render-target textures.
pub fn capsOf(tearing: bool) surface.Caps {
    var out: surface.Caps = .{ .hal = .{ .d3d12 = .{} }, .usages = c.WGPUTextureUsage_RenderAttachment };
    for (surface_formats) |f| {
        out.formats[out.format_count] = .{ .wgpu = f.wgpu, .native = f.buffer };
        out.format_count += 1;
    }
    out.modes[0] = .{ .wgpu = c.WGPUPresentMode_Fifo, .native = @backingInt(Mode.fifo) };
    out.modes[1] = .{ .wgpu = c.WGPUPresentMode_Mailbox, .native = @backingInt(Mode.mailbox) };
    out.mode_count = 2;
    if (tearing) {
        out.modes[2] = .{ .wgpu = c.WGPUPresentMode_Immediate, .native = @backingInt(Mode.immediate) };
        out.mode_count = 3;
    }
    out.alphas[0] = .{ .wgpu = c.WGPUCompositeAlphaMode_Opaque, .native = dc.DXGI_ALPHA_MODE_IGNORE };
    out.alpha_count = 1;
    return out;
}

// ---------------------------------------------------------------- the window's surface

/// A window's surface, or a composition surface: the HWND (null for composition), and the DXGI swapchain once a configure has
/// made one.
pub const Surface = struct {
    gpa: Allocator,
    hwnd: dc.HWND,
    /// Guards `chain` and the scale, which the host's thread reads and sets (`compositionChain`, `setScale`).
    lock: object.Mutex = .{},
    /// The DXGI swapchain, the device it is on and its waitable; set while any configuration lives.
    chain: ?*dc.IDXGISwapChain3 = null,
    device: ?*Device = null,
    waitable: dc.HANDLE = null,
    /// The swapchain's flags, which every `ResizeBuffers` must repeat.
    flags: dc.UINT = 0,
    /// The current configuration's buffers (one reference each).
    buffers: [max_buffers]?*dc.ID3D12Resource = @splat(null),
    /// Configurations alive.
    users: u32 = 0,
    /// An acquire took a frame from the waitable that no present has given back.
    owed: bool = false,
    /// A composition surface's scale (the host's DPI scale), and whether the swapchain's transform has yet to take it.
    scale: [2]f32 = .{ 1, 1 },
    scale_changed: bool = false,

    /// Whether it is a composition surface, which has no window.
    pub fn composition(self: *const Surface) bool {
        return self.hwnd == null;
    }

    /// Whether its swapchain may tear, given that DXGI allows it: only a window's does.
    pub fn tears(self: *const Surface, allowed: bool) bool {
        return allowed and !self.composition();
    }
};

/// The surface of the window an `WGPUSurfaceSourceWindowsHWND` in the chain of `desc` names, a composition surface for a
/// `WgzSurfaceSourceComposition`, or null.
pub fn createTarget(gpa: Allocator, desc: ?*const c.WGPUSurfaceDescriptor) ?*Surface {
    var node = (desc orelse return null).nextInChain;
    while (node != null) : (node = node.*.next) {
        const hwnd: dc.HWND = switch (node.*.sType) {
            c.WGPUSType_SurfaceSourceWindowsHWND => d3d.hwndOf(@as(*const c.WGPUSurfaceSourceWindowsHWND, @ptrCast(@alignCast(node))).hwnd),
            abi.s_type_surface_composition => null,
            else => continue,
        };
        const s = gpa.create(Surface) catch return null;
        s.* = .{ .gpa = gpa, .hwnd = hwnd };
        return s;
    }
    return null;
}

/// Frees a surface no configuration is left on.
pub fn destroyTarget(s: *Surface) void {
    std.debug.assert(s.users == 0);
    s.gpa.destroy(s);
}

/// The window's client size now; a window that is gone is a lost surface. A composition surface has no size but its
/// configuration's.
pub fn currentExtent(entry: *const d3d.Entry, s: *const Surface) surface.Now {
    if (s.composition()) return .{ .extent = null };
    var r: dc.RECT = .{};
    if (entry.getClientRect(s.hwnd, &r) == 0) return .{ .failed = .surface_lost };
    return .{ .extent = .{ .width = @intCast(r.right - r.left), .height = @intCast(r.bottom - r.top) } };
}

// ---------------------------------------------------------------- configurations

/// One configuration of a window's swapchain: its images (the back buffers and the views that zero-fill them) and how it presents.
pub const Swapchain = struct {
    surface: *Surface,
    count: u32,
    mode: Mode,
    images: [max_buffers]d3d_texture.Texture,
    views: [max_buffers]d3d_texture.TextureView,

    /// Back buffers are render targets, which can always be cleared.
    pub fn canClear(_: *const Swapchain) bool {
        return true;
    }

    /// The image `index`.
    pub fn image(self: *const Swapchain, index: u32) d3d_texture.Texture {
        return self.images[index];
    }

    /// Nothing: the queue presents in order, so a present needs no semaphore.
    pub fn renderDone(_: *const Swapchain, _: u32) void {}
};

/// The flags of every swapchain the port makes: the waitable, and tearing where DXGI can.
fn chainFlags(tearing: bool) dc.UINT {
    var f: dc.UINT = dc.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
    if (tearing) f |= dc.DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING;
    return f;
}

/// A configuration of `p` on `s`: the window's swapchain made on `dev`'s queue, or resized when it exists (the core has idled the
/// queue and expired the textures of the configuration before), and the core's ring of `slots` (one more than there are buffers,
/// allocated from the device's allocator and given to the caller). A window whose swapchain is on another device cannot have
/// one on this device until that one is gone.
pub fn createSwapchain(dev: *Device, s: *Surface, p: surface.Params, slots_out: *[]surface.Slot) (hal.Error || Allocator.Error)!Swapchain {
    const mode: Mode = @fromBackingInt(@intCast(p.chosen.mode.native));
    const count = mode.buffers();
    const buffer_format: dc.DXGI_FORMAT = @intCast(p.chosen.format.native);
    const slots = try dev.gpa.alloc(surface.Slot, count + 1);
    errdefer dev.gpa.free(slots);
    for (slots) |*slot| slot.* = .{ .semaphore = .{ .d3d12 = {} } };

    if (s.chain) |chain| {
        if (s.device != dev) return error.Unknown;
        releaseBuffers(s);
        try d3d.call(chain, "ResizeBuffers", .{ count, p.extent.width, p.extent.height, buffer_format, s.flags });
        applyScale(s);
    } else try makeChain(dev, s, p, count, buffer_format);
    // From here a failure leaves the window's swapchain as it is, for the configurations alive or the next configure.
    errdefer if (s.users == 0) releaseChain(dev, s);

    var sc: Swapchain = .{ .surface = s, .count = count, .mode = mode, .images = undefined, .views = undefined };
    var made: u32 = 0;
    errdefer for (sc.views[0..made]) |v| dev.rtvs.free(v.slot);
    errdefer releaseBuffers(s);
    for (0..count) |i| {
        var raw: ?*anyopaque = null;
        try d3d.call(s.chain.?, "GetBuffer", .{ @as(dc.UINT, @intCast(i)), &d3d.iid.ID3D12Resource, &raw });
        s.buffers[i] = @ptrCast(@alignCast(raw.?));
    }
    for (0..count) |i| {
        sc.views[i] = try dev.rtvs.make(dev.device, s.buffers[i].?, d3d_texture.viewFormat(p.resolved), 0);
        made += 1;
        sc.images[i] = .{ .resource = s.buffers[i].?, .view_format = d3d_texture.viewFormat(p.resolved) };
    }
    s.users += 1;
    slots_out.* = slots;
    return sc;
}

/// Makes the surface's swapchain on `dev`'s queue, with its waitable at a frame latency of 1: the window's, or a composition one
/// with the surface's scale.
fn makeChain(dev: *Device, s: *Surface, p: surface.Params, count: u32, buffer_format: dc.DXGI_FORMAT) hal.Error!void {
    const factory = dev.adapter.instance.factory;
    const flags = chainFlags(s.tears(dev.adapter.instance.tearing));
    const desc: dc.DXGI_SWAP_CHAIN_DESC1 = .{
        .Width = p.extent.width,
        .Height = p.extent.height,
        .Format = buffer_format,
        .SampleDesc = .{ .Count = 1, .Quality = 0 },
        .BufferUsage = dc.DXGI_USAGE_RENDER_TARGET_OUTPUT,
        .BufferCount = count,
        .Scaling = dc.DXGI_SCALING_STRETCH,
        // A composition swapchain takes only the sequential flip model.
        .SwapEffect = if (s.composition()) dc.DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL else dc.DXGI_SWAP_EFFECT_FLIP_DISCARD,
        .AlphaMode = @intCast(p.chosen.alpha.native),
        .Flags = flags,
    };
    var one: [*c]dc.IDXGISwapChain1 = null;
    const queue: [*c]dc.IUnknown = @ptrCast(dev.queue);
    if (s.composition()) {
        try d3d.call(factory, "CreateSwapChainForComposition", .{ queue, &desc, null, &one });
    } else try d3d.call(factory, "CreateSwapChainForHwnd", .{ queue, s.hwnd, &desc, null, null, &one });
    defer d3d.release(one);
    var raw: ?*anyopaque = null;
    try d3d.call(one, "QueryInterface", .{ &d3d.iid.IDXGISwapChain3, &raw });
    const chain: *dc.IDXGISwapChain3 = @ptrCast(@alignCast(raw.?));
    errdefer d3d.release(chain);
    try d3d.call(chain, "SetMaximumFrameLatency", .{@as(dc.UINT, 1)});
    const waitable = d3d.invoke(chain, "GetFrameLatencyWaitableObject", .{}) orelse return error.Unknown;
    // Alt+Enter would make the window exclusive full screen, which the port does not manage.
    if (!s.composition()) _ = d3d.invoke(factory, "MakeWindowAssociation", .{ s.hwnd, @as(dc.UINT, dc.DXGI_MWA_NO_ALT_ENTER) });
    s.lock.lock();
    defer s.lock.unlock();
    s.chain = chain;
    s.device = dev;
    s.waitable = waitable;
    s.flags = flags;
    applyScaleLocked(s);
}

/// Gives a composition surface's swapchain its scale, as the inverse transform (the host scales the swapchain up by it).
fn applyScale(s: *Surface) void {
    s.lock.lock();
    defer s.lock.unlock();
    applyScaleLocked(s);
}

fn applyScaleLocked(s: *Surface) void {
    s.scale_changed = false;
    if (!s.composition()) return;
    const m: dc.DXGI_MATRIX_3X2_F = .{ ._11 = 1 / s.scale[0], ._22 = 1 / s.scale[1] };
    // Cosmetic: a transform DXGI refuses leaves the swapchain unscaled.
    _ = d3d.invoke(s.chain.?, "SetMatrixTransform", .{&m});
}

/// A new reference to a composition surface's swapchain (as `IDXGISwapChain1*`), for its host; null before a configure made it
/// and for a window's surface. Any thread.
pub fn compositionChain(s: *Surface) ?*anyopaque {
    if (!s.composition()) return null;
    s.lock.lock();
    defer s.lock.unlock();
    const chain = s.chain orelse return null;
    _ = d3d.invoke(chain, "AddRef", .{});
    return chain;
}

/// Sets a composition surface's scale (`x` by `y`, each positive and finite, else ignored), which the swapchain takes by the next
/// acquire. Nothing for a window's surface. Any thread.
pub fn setScale(s: *Surface, x: f32, y: f32) void {
    const valid = x > 0 and y > 0 and std.math.isFinite(x) and std.math.isFinite(y);
    if (!s.composition() or !valid) return;
    s.lock.lock();
    defer s.lock.unlock();
    s.scale = .{ x, y };
    s.scale_changed = true;
}

/// Releases the surface's references to the buffers.
fn releaseBuffers(s: *Surface) void {
    for (&s.buffers) |*b| if (b.*) |r| {
        d3d.release(r);
        b.* = null;
    };
}

/// Releases the surface's swapchain, its buffers and its waitable: no configuration is left.
fn releaseChain(dev: *Device, s: *Surface) void {
    releaseBuffers(s);
    dev.entry.closeEvent(s.waitable);
    s.lock.lock();
    const chain = s.chain.?;
    s.chain = null;
    s.lock.unlock();
    d3d.release(chain);
    s.device = null;
    s.waitable = null;
    s.flags = 0;
    s.owed = false;
}

/// Ends a configuration, with its views; the last one releases the window's swapchain. The queue is idle.
pub fn destroySwapchain(dev: *Device, sc: Swapchain, _: []const surface.Slot) void {
    for (sc.views[0..sc.count]) |v| dev.rtvs.free(v.slot);
    const s = sc.surface;
    s.users -= 1;
    if (s.users == 0) releaseChain(dev, s);
}

/// Acquires the current back buffer of `sc`: waits on the waitable for a frame, for at most `timeout_ns` (`timeout` without one),
/// unless an acquire that was never presented already took it.
pub fn acquire(dev: *Device, sc: *const Swapchain, timeout_ns: u64, _: hal.Semaphore) surface.Acquire {
    if (fault.driverHit(.acquire)) |f| return .{ .verdict = switch (f.acquire) {
        .out_of_date => .out_of_date,
        .surface_lost => .surface_lost,
    }, .index = 0 };
    const s = sc.surface;
    if (s.composition()) {
        s.lock.lock();
        defer s.lock.unlock();
        if (s.scale_changed) applyScaleLocked(s);
    }
    if (!s.owed) {
        if (dev.entry.waitEvent(s.waitable, d3d.waitMs(timeout_ns)) != d3d.WAIT_OBJECT_0) return .{ .verdict = .timeout, .index = 0 };
        s.owed = true;
    }
    return .{ .verdict = .success, .index = d3d.invoke(s.chain.?, "GetCurrentBackBufferIndex", .{}) };
}

/// Presents the current back buffer of `sc` (`index`, which is in `PRESENT` by now) as its mode says. An occluded window is a
/// success. The fault hook makes the present and waits for the queue to idle before it answers a removed device: the core then
/// takes the GPU for dead and frees what the work used, which on a device only the hook removed must be finished (the debug layer
/// ends the process over an object released in flight). The caller holds the queue, as `waitQueue` needs.
pub fn present(dev: *Device, sc: *const Swapchain, _: u32) surface.Verdict {
    const s = sc.surface;
    const args = sc.mode.presentArgs();
    var r = d3d.invoke(s.chain.?, "Present", .{ args[0], args[1] });
    if (fault.driverHit(.present) != null) {
        dev.waitQueue() catch {};
        r = d3d.DXGI_ERROR_DEVICE_REMOVED;
    }
    d3d.check(r) catch |e| return switch (e) {
        error.DeviceLost => .device_lost,
        error.OutOfDeviceMemory => .out_of_memory,
        else => .unknown,
    };
    s.owed = false;
    return .success;
}
