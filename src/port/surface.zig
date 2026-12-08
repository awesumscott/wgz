//! Window surfaces and presentation: each running backend's surface for a Win32, Android or X11 (xcb) window (`hal.Surface`; a
//! `VkSurfaceKHR` on Vulkan), its capabilities as `webgpu.h` reports them, `configure` (a swapchain), `getCurrentTexture` (acquire)
//! and `present` (docs/design/vulkan-backend.md, "Surfaces and present").
//!
//! Objects. A `Surface` is the public handle. It owns a `Native` (the backend's surface, which holds the instance) and, while
//! configured, a device reference and a `Swapchain`. A swapchain holds the device and the `Native`; each surface texture holds its
//! swapchain, so the swapchain (and with it the images, their semaphores and the window) lives until the last texture, view and
//! submission using it is gone. The swapchain waits for the queue to idle before it destroys anything.
//!
//! Locking. `Surface.mutex` serialises configure, unconfigure, acquire and present (a swapchain's functions need external
//! synchronisation). It is the outermost lock: the order is surface, then queue, then device (acquire and present take the device
//! and queue mutexes while holding it, and nothing the device does takes it). The acquire (bounded at 100 ms) runs with no device
//! lock held, and so does the present call, which holds only the queue mutex: the device mutex is never held while waiting for
//! the queue, so a present that blocks in the driver stalls the threads that want the queue and no others. References are
//! dropped, errors reported and loss callbacks fired after the surface mutex is released (`Pending.settle`).
//!
//! One texture at a time. `getCurrentTexture` returns the surface's current texture, acquiring an image only when there is none; the
//! texture stays current, and keeps being returned, until `present` (or a reconfigure) expires it. A caller that dropped it without
//! presenting (a failed view, say) gets the same image again instead of leaking one of the few the swapchain has.
//!
//! Synchronisation. The acquire semaphore of a texture is a wait of the first submission that uses it (`Texture.useSurfaceLocked`).
//! Its slot in the swapchain's ring is free again once the serial of that submission has completed. The present is a submission of
//! its own: it zero-fills a frame nothing drew into, moves the image to its present state, and signals the image's render-finished
//! semaphore, which the present waits on.
const std = @import("std");
const c = @import("c");
const hal = @import("hal.zig");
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
const Instance = instance_mod.Instance;
const Device = device_mod.Device;
const Texture = texture_mod.Texture;

/// How long one acquire waits for an image before it reports `Timeout`. It keeps `FrameLoop.stop` well under its tested 500 ms, and
/// an occluded or hidden window (which gives no image) becomes a `Timeout` that `frame_loop` retries with backoff.
pub const acquire_timeout_ns: u64 = 100 * std.time.ns_per_ms;

// ---------------------------------------------------------------- capabilities (pure)

/// A surface format as `webgpu.h` and the backend name it.
pub const FormatPair = struct { wgpu: c.WGPUTextureFormat, native: u32 };
/// A present mode as `webgpu.h` and the backend name it.
pub const ModePair = struct { wgpu: c.WGPUPresentMode, native: u32 };
/// An alpha mode as `webgpu.h` and the backend name it.
pub const AlphaPair = struct { wgpu: c.WGPUCompositeAlphaMode, native: u32 };

/// What a surface can do with one adapter, in `webgpu.h` terms (with the backend's values), plus what the backend needs to
/// configure it (`hal.SurfaceCaps`).
pub const Caps = struct {
    usages: u64 = 0,
    formats: [8]FormatPair = undefined,
    format_count: usize = 0,
    modes: [4]ModePair = undefined,
    mode_count: usize = 0,
    alphas: [4]AlphaPair = undefined,
    alpha_count: usize = 0,
    hal: hal.SurfaceCaps,

    /// The format `wgpu` among the surface's, or null.
    pub fn findFormat(self: *const Caps, wgpu: c.WGPUTextureFormat) ?FormatPair {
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

/// The values a valid request resolves to.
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

/// A size in pixels.
pub const Extent = struct { width: u32, height: u32 };

/// The window's size as an acquire finds it: the extent (null when the swapchain decides it), or the verdict of a failed query.
pub const Now = union(enum) { extent: ?Extent, failed: Verdict };

/// What a swapchain is made with: the capabilities, what the request resolved to, its size, its texture usage and format.
pub const Params = struct {
    caps: *const Caps,
    chosen: Chosen,
    extent: Extent,
    usage: u64,
    resolved: format.Resolved,
};

/// What an acquire said, and the image it acquired.
pub const Acquire = struct { verdict: Verdict, index: u32 };

/// What an acquire or present said.
pub const Verdict = enum { success, suboptimal, timeout, out_of_date, surface_lost, device_lost, out_of_memory, unknown };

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
    /// The acquire semaphore, the backend's.
    semaphore: hal.Semaphore = undefined,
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

    /// The semaphore the submission that uses the acquired image waits on.
    pub fn waitSemaphore(self: *const Slot) hal.Semaphore {
        return self.semaphore;
    }

    /// Records that the submission `serial` waits on the semaphore.
    pub fn consume(self: *Slot, serial: u64) void {
        self.state = .consumed;
        self.serial = serial;
    }
};

// ---------------------------------------------------------------- native surface

/// The backend's surface. Swapchains hold it, so it outlives them (a surface may not be destroyed before the swapchains made from it).
const Native = struct {
    object: object.Object,
    instance: *Instance,
    hal: hal.Surface,

    pub const kind: object.Kind = .window_surface;

    /// Destroys the surface once the last swapchain and the surface object are gone, and drops the instance.
    pub fn destroy(self: *Native) void {
        const inst = self.instance;
        inst.backends.destroySurface(self.hal);
        self.object.poison();
        inst.allocator().destroy(self);
        object.release(inst);
    }
};

// ---------------------------------------------------------------- swapchain

/// The backend's swapchain, with its images and the semaphores of its frames.
pub const Swapchain = struct {
    object: object.Object,
    device: *Device,
    native: *Native,
    hal: hal.Swapchain,
    extent: Extent,
    /// Acquire semaphores: one more than there are images, so that one can be in use by an acquire while every image is in flight.
    slots: []Slot,
    /// Whether the images can be cleared, which lets a frame that drew nothing be zero-filled before it is shown.
    can_clear: bool,

    pub const kind: object.Kind = .swapchain;

    fn create(dev: *Device, native: *Native, p: Params, old: ?*Swapchain) (hal.Error || Allocator.Error)!*Swapchain {
        const gpa = dev.gpa();
        const self = try gpa.create(Swapchain);
        errdefer gpa.destroy(self);
        var slots: []Slot = &.{};
        // A backend that resizes the window's swapchain in place needs the work that may use its images done (presents included),
        // whether or not the surface still knows the swapchain before (one forgotten for another device's may still be the window's).
        if (dev.hal.swapchainNeedsIdle()) dev.waitQueueIdle();
        const made = try dev.hal.createSwapchain(&native.hal, p, if (old) |o| &o.hal else null, &slots);
        self.* = .{
            .object = .init(.swapchain),
            .device = dev,
            .native = native,
            .hal = made,
            .extent = p.extent,
            .slots = slots,
            .can_clear = made.canClear(),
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
        dev.hal.destroySwapchain(self.hal, self.slots);
        const gpa = dev.gpa();
        gpa.free(self.slots);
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

    /// Loses the device because the backend call behind `call` failed with `e`.
    fn lose(self: *Pending, dev: *Device, call: hal.Call, e: anyerror) void {
        var entry: ?events.Entry = null;
        dev.mutex.lock();
        dev.loseOnError(dev.hal.callName(call), e, &entry);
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
        const target = inst.backends.createSurface(desc) orelse return null;
        const gpa = inst.allocator();
        const native = gpa.create(Native) catch {
            inst.backends.destroySurface(target);
            return null;
        };
        native.* = .{ .object = .init(.window_surface), .instance = inst, .hal = target };
        const self = gpa.create(Surface) catch {
            inst.backends.destroySurface(target);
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
        if (adapter.hal.presentLack() != null) return c.WGPUStatus_Error;
        const caps = adapter.hal.surfaceCaps(&self.native.hal) orelse return c.WGPUStatus_Error;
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
        if (adapter.hal.presentLack()) |lack| {
            p.fail(dev, .validation, .print("the device was created without {s}", .{lack}));
            return false;
        }
        const caps = adapter.hal.surfaceCaps(&native.hal) orelse {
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

        const extent = caps.hal.extent(cfg.width, cfg.height);
        var made: ?*Swapchain = null;
        if (extent.width != 0 and extent.height != 0) {
            made = Swapchain.create(dev, native, .{
                .caps = &caps,
                .chosen = chosen,
                .extent = extent,
                .usage = cfg.usage,
                .resolved = resolved,
            }, old) catch |e| {
                self.retired = old;
                switch (e) {
                    error.DeviceLost => p.lose(dev, if (native.hal.composition()) .create_composition_swapchain else .create_swapchain, e),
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
        const now = switch (dev.adapter.hal.currentExtent(&self.native.hal)) {
            .failed => |v| return self.acquireFailed(p, dev, v),
            .extent => |e| e,
        };
        if (now) |e| if (e.width == 0 and e.height == 0) return .{ .status = acquireStatus(.out_of_date) };
        const resized = if (now) |e| e.width != sc.extent.width or e.height != sc.extent.height else false;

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
        const got = dev.hal.acquireImage(&sc.hal, acquire_timeout_ns, slot.semaphore);
        const verdict = got.verdict;
        const index = got.index;
        if (verdict != .success and verdict != .suboptimal) {
            sc.freeSlot(slot);
            p.spare = tex;
            return self.acquireFailed(p, dev, verdict);
        }
        tex.hal = sc.hal.image(index);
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
            .device_lost => p.lose(dev, .acquire, error.DeviceLost),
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
        const result: ?Verdict = if (submitted) |_| dev.hal.present(&sc.hal, index) else |_| null;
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
        switch (result.?) {
            .success => {},
            .suboptimal => self.suboptimal = true,
            .out_of_date => self.outdated = true,
            .surface_lost => self.lost = true,
            .device_lost => {
                p.lose(dev, .present, error.DeviceLost);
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
    try dev.submitSignallingLocked(node, cmd, leftover, chain.hal.renderDone(tex.swap.?.index));
}

/// Frees the arrays `Surface.capabilities` allocated from `gpa`.
pub fn freeCapabilities(gpa: Allocator, caps: c.WGPUSurfaceCapabilities) void {
    const total = caps.formatCount + caps.presentModeCount + caps.alphaModeCount;
    if (total == 0) return;
    const first: [*]const c_uint = caps.formats;
    gpa.free(@constCast(first[0..total]));
}
