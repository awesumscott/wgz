//! D3D12's half of the instance (`docs/design/d3d12-backend.md`, "Device, adapters and surfaces"): `d3d12.dll` and `dxgi.dll`
//! loaded at runtime, the debug layer when asked for, the DXGI 1.6 factory, and the enumeration of the adapters: the hardware ones
//! in high-performance order (`EnumAdapterByGpuPreference`), then WARP (`EnumWarpAdapter`), which alone answers a fallback
//! request. A bring-up that fails says why instead of failing, so the core's instance answers every D3D12 request with it.
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const d3d_adapter = @import("adapter.zig");

const Allocator = std.mem.Allocator;
const dc = d3d.c;

/// Where the D3D12 entry points come from.
pub const Source = union(enum) {
    /// The system's `d3d12.dll` and `dxgi.dll`, loaded at runtime.
    system,
    /// A test double.
    fake: *const d3d.Entry,
};

/// A window's surface in D3D12: none until swapchains land (D2), so no surface has a D3D12 target.
pub const Target = noreturn;

/// What a bring-up gives: a running instance, or why there is none.
pub const Started = hal.Started(Instance);

fn unavailable(comptime fmt: []const u8, args: anytype) Started {
    return .{ .unavailable = .print(fmt, args) };
}

/// Loads what `source` names and creates the factory, with the debug layer if `want_debug` and it is installed. A failure leaves
/// nothing behind.
fn bringUpFrom(_: Allocator, source: Source, want_debug: bool) Started {
    const entry = switch (source) {
        .system => d3d.acquireSystem() catch |e| return unavailable("{s}", .{d3d.loadFailure(e)}),
        .fake => |f| f,
    };
    const holds = source == .system;
    const started = start(entry, holds, want_debug);
    if (comptime d3d.is_windows) if (holds and started == .unavailable) d3d.releaseSystem();
    return started;
}

fn start(entry: *const d3d.Entry, holds_system: bool, want_debug: bool) Started {
    // The debug layer must be on before the first device is made, the ones enumeration makes included.
    const debug = want_debug and enableDebugLayer(entry);
    var raw: ?*anyopaque = null;
    const r = entry.createFactory(0, &d3d.iid.IDXGIFactory6, &raw);
    if (r == d3d.E_NOINTERFACE) return unavailable("DXGI 1.6 (Windows 10 1803) is needed", .{});
    d3d.check(r) catch |e| return unavailable("CreateDXGIFactory2 failed: {t}", .{e});
    return .{ .live = .{ .entry = entry, .factory = @ptrCast(@alignCast(raw.?)), .holds_system = holds_system, .debug = debug } };
}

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
    entry: *const d3d.Entry,
    factory: *dc.IDXGIFactory6,
    /// Whether `Source.system` took a reference on the system's libraries.
    holds_system: bool,
    /// Whether the debug layer is on, so devices route its messages to the log.
    debug: bool,

    /// `bringUpFrom`, as the instance type's.
    pub const bringUp = bringUpFrom;

    /// Releases the factory and drops the libraries' reference.
    pub fn destroy(self: *Instance) void {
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

    /// No surface before swapchains land (D2).
    pub fn createSurface(_: *const Instance, _: ?*const c.WGPUSurfaceDescriptor) ?Target {
        return null;
    }
};

test {
    _ = d3d; // the bindings' own tests
}
