//! D3D12's half of the instance (`docs/design/d3d12-backend.md`, "Device, adapters and surfaces"): `d3d12.dll` and `dxgi.dll`
//! loaded at runtime, the debug layer when asked for, the DXGI 1.6 factory, and the enumeration of the adapters: the hardware ones
//! in high-performance order (`EnumAdapterByGpuPreference`), then WARP (`EnumWarpAdapter`), which alone answers a fallback
//! request. A bring-up that fails says why instead of failing, so the core's instance answers every D3D12 request with it.
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const d3d_adapter = @import("adapter.zig");
const d3d_surface = @import("surface.zig");
const object = @import("../object.zig");

const Allocator = std.mem.Allocator;
const dc = d3d.c;

/// Where the D3D12 entry points come from.
pub const Source = union(enum) {
    /// The system's `d3d12.dll` and `dxgi.dll`, loaded at runtime.
    system,
    /// A test double.
    fake: *const d3d.Entry,
};

/// A window's surface in D3D12: its HWND and the window's swapchain (`d3d12/surface.zig`).
pub const Target = *d3d_surface.Surface;

/// What a bring-up gives: a running instance, or why there is none.
pub const Started = hal.Started(Instance);

fn unavailable(comptime fmt: []const u8, args: anytype) Started {
    return .{ .unavailable = .print(fmt, args) };
}

/// Loads what `source` names and creates the factory, with the debug layer if `want_debug` (D3D12 is unavailable when it is
/// not installed). A failure leaves nothing behind.
fn bringUpFrom(gpa: Allocator, source: Source, want_debug: bool) Started {
    const entry = switch (source) {
        .system => d3d.acquireSystem() catch |e| return unavailable("{s}", .{d3d.loadFailure(e)}),
        .fake => |f| f,
    };
    const holds = source == .system;
    const started = start(gpa, entry, holds, want_debug);
    if (comptime d3d.is_windows) if (holds and started == .unavailable) d3d.releaseSystem();
    return started;
}

fn start(gpa: Allocator, entry: *const d3d.Entry, holds_system: bool, want_debug: bool) Started {
    // The debug layer must be on before the first device is made, the ones enumeration makes included. Asked for and missing,
    // D3D12 is unavailable rather than quietly unvalidated: a run that asks for it (the test legs) relies on its silence.
    const debug = want_debug and enableDebugLayer(entry);
    if (want_debug and !debug) return unavailable("the D3D12 debug layer was asked for (WGZ_D3D12_DEBUG=1) and is not installed (the Graphics Tools optional feature)", .{});
    var raw: ?*anyopaque = null;
    // With the debug layer, DXGI's own too where it is installed (it reports swapchain misuse D3D12's does not see).
    var dxgi_debug = debug;
    var r = entry.createFactory(if (debug) dc.DXGI_CREATE_FACTORY_DEBUG else 0, &d3d.iid.IDXGIFactory6, &raw);
    if (debug and r == d3d.DXGI_ERROR_SDK_COMPONENT_MISSING) {
        dxgi_debug = false;
        r = entry.createFactory(0, &d3d.iid.IDXGIFactory6, &raw);
    }
    if (r == d3d.E_NOINTERFACE) return unavailable("DXGI 1.6 (Windows 10 1803) is needed", .{});
    d3d.check(r) catch |e| return unavailable("CreateDXGIFactory2 failed: {t}", .{e});
    const factory: *dc.IDXGIFactory6 = @ptrCast(@alignCast(raw.?));
    const dxgi_info = if (dxgi_debug) dxgiInfoQueue(entry) else null;
    // Tearing (an immediate present) needs DXGI 1.5 and a display stack that allows it; asked once.
    var tearing: dc.WINBOOL = 0;
    if (d3d.invoke(factory, "CheckFeatureSupport", .{ dc.DXGI_FEATURE_PRESENT_ALLOW_TEARING, @as(?*anyopaque, &tearing), @as(dc.UINT, @sizeOf(dc.WINBOOL)) }) < 0) tearing = 0;
    return .{ .live = .{ .gpa = gpa, .entry = entry, .factory = factory, .holds_system = holds_system, .debug = debug, .dxgi_info = dxgi_info, .tearing = tearing != 0 } };
}

/// DXGI's info queue, or null when `DXGIGetDebugInterface1` gives none.
fn dxgiInfoQueue(entry: *const d3d.Entry) ?*dc.IDXGIInfoQueue {
    const get = entry.getDxgiDebugInterface orelse return null;
    var raw: ?*anyopaque = null;
    if (get(0, &d3d.iid.IDXGIInfoQueue, &raw) < 0) return null;
    return @ptrCast(@alignCast(raw.?));
}

/// Guards DXGI's info queue, which is the process's, as devices drain it.
var dxgi_drain: object.Mutex = .{};

/// Turns the debug layer on; false when it is not installed (it ships with the Graphics Tools optional feature).
fn enableDebugLayer(entry: *const d3d.Entry) bool {
    var raw: ?*anyopaque = null;
    if (entry.getDebugInterface(&d3d.iid.ID3D12Debug, &raw) < 0) return false;
    const debug: *dc.ID3D12Debug = @ptrCast(@alignCast(raw.?));
    d3d.invoke(debug, "EnableDebugLayer", .{});
    d3d.release(debug);
    return true;
}

/// A running D3D12 instance: the entry points and the DXGI factory.
pub const Instance = struct {
    /// The instance's allocator, for the surfaces.
    gpa: Allocator,
    entry: *const d3d.Entry,
    factory: *dc.IDXGIFactory6,
    /// Whether `Source.system` took a reference on the system's libraries.
    holds_system: bool,
    /// Whether the debug layer is on, so devices route its messages to the log.
    debug: bool,
    /// DXGI's info queue when its debug layer is on too, whose messages devices route to the log as well (`drainDxgi`).
    dxgi_info: ?*dc.IDXGIInfoQueue = null,
    /// Whether a present may tear (`DXGI_FEATURE_PRESENT_ALLOW_TEARING`), which the immediate present mode needs.
    tearing: bool,

    /// `bringUpFrom`, as the instance type's.
    pub const bringUp = bringUpFrom;

    /// Gives `sink` each message DXGI's debug layer stored (its own producer's, at D3D12's severities, which DXGI's number alike)
    /// and clears them; nothing without DXGI's debug layer.
    pub fn drainDxgi(self: *const Instance, gpa: Allocator, sink: *const fn (dc.D3D12_MESSAGE_SEVERITY, []const u8) void) void {
        const q = self.dxgi_info orelse return;
        dxgi_drain.lock();
        defer dxgi_drain.unlock();
        const producer = d3d.dxgi_debug_dxgi;
        const count = d3d.invoke(q, "GetNumStoredMessages", .{producer});
        var i: u64 = 0;
        while (i < count) : (i += 1) {
            var size: dc.SIZE_T = 0;
            _ = d3d.invoke(q, "GetMessageA", .{ producer, i, null, &size });
            const bytes = gpa.alignedAlloc(u8, .of(dc.DXGI_INFO_QUEUE_MESSAGE), @max(size, @sizeOf(dc.DXGI_INFO_QUEUE_MESSAGE))) catch continue;
            defer gpa.free(bytes);
            const msg: *dc.DXGI_INFO_QUEUE_MESSAGE = @ptrCast(bytes.ptr);
            if (d3d.invoke(q, "GetMessageA", .{ producer, i, msg, &size }) >= 0) sink(@intCast(msg.Severity), std.mem.sliceTo(msg.pDescription[0..msg.DescriptionByteLength], 0));
        }
        d3d.invoke(q, "ClearStoredMessages", .{producer});
    }

    /// Releases the factory and drops the libraries' reference.
    pub fn destroy(self: *Instance) void {
        if (self.dxgi_info) |q| d3d.release(q);
        d3d.release(self.factory);
        if (comptime d3d.is_windows) if (self.holds_system) d3d.releaseSystem();
    }

    /// The adapters, each read into an adapter that points at this instance and appended to `list` as the `d3d12` field of an
    /// `Item` (`hal.Adapter`), growing it from `gpa`: the hardware adapters by preference for performance, then WARP. Each DXGI
    /// adapter is released once read.
    pub fn enumerate(self: *const Instance, gpa: Allocator, comptime Item: type, list: *std.ArrayList(Item)) (d3d.Error || Allocator.Error)!void {
        var i: u32 = 0;
        while (true) : (i += 1) {
            var raw: ?*anyopaque = null;
            const r = d3d.invoke(self.factory, "EnumAdapterByGpuPreference", .{ i, dc.DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, &d3d.iid.IDXGIAdapter1, &raw });
            if (r == d3d.DXGI_ERROR_NOT_FOUND) break;
            try d3d.check(r);
            const desc = try self.read(raw);
            // The software adapter in the list is WARP, which comes last on its own.
            if (!desc.software) try list.append(gpa, .{ .d3d12 = .{ .instance = self, .desc = desc } });
        }
        var raw: ?*anyopaque = null;
        try d3d.check(d3d.invoke(self.factory, "EnumWarpAdapter", .{ &d3d.iid.IDXGIAdapter1, &raw }));
        try list.append(gpa, .{ .d3d12 = .{ .instance = self, .desc = try self.read(raw) } });
    }

    /// Describes the DXGI adapter `raw` and releases it.
    fn read(self: *const Instance, raw: ?*anyopaque) d3d.Error!d3d_adapter.Description {
        const a: *dc.IDXGIAdapter1 = @ptrCast(@alignCast(raw.?));
        defer d3d.release(a);
        return d3d_adapter.describe(self.entry, a);
    }

    /// The DXGI adapter `desc` was read from (`release` it): WARP, or the one with its LUID.
    pub fn findAdapter(self: *const Instance, desc: *const d3d_adapter.Description) d3d.Error!*dc.IDXGIAdapter1 {
        var raw: ?*anyopaque = null;
        if (desc.software) {
            try d3d.check(d3d.invoke(self.factory, "EnumWarpAdapter", .{ &d3d.iid.IDXGIAdapter1, &raw }));
        } else {
            try d3d.check(d3d.invoke(self.factory, "EnumAdapterByLuid", .{ desc.luid, &d3d.iid.IDXGIAdapter1, &raw }));
        }
        return @ptrCast(@alignCast(raw.?));
    }

    /// The surface of the HWND the chain of `desc` names, or null when it names none.
    pub fn createSurface(self: *const Instance, desc: ?*const c.WGPUSurfaceDescriptor) ?Target {
        return d3d_surface.createTarget(self.gpa, desc);
    }

    /// Frees a surface no swapchain is left on.
    pub fn destroySurface(_: *const Instance, target: Target) void {
        d3d_surface.destroyTarget(target);
    }
};

test {
    _ = d3d; // the bindings' own tests
}
