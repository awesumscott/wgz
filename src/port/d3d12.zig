//! D3D12 access for the port: the translated headers (`d3d12_c`: Zig's bundled mingw-w64 `d3d12.h`, `dxgi1_6.h` and
//! `d3d12sdklayers.h`), the IIDs they leave to an import library, COM calls through `lpVtbl` (`invoke`), the `HRESULT` to error
//! mapping with the fault hook (`call`), and the runtime loading of `d3d12.dll` and `dxgi.dll` (`acquireSystem`). Nothing links
//! against D3D12 or uses the Agility SDK: the in-box runtime is the target, so a machine without it (any OS but Windows) still
//! starts and `requestAdapter(.d3d12)` answers Unavailable. On another OS the headers are still translated for Windows and the
//! backend runs against its fake (`d3d12/fake_d3d12.zig`); the layouts there differ from Windows' and agree with each other.
const std = @import("std");
const builtin = @import("builtin");
const fault = @import("fault");
const object = @import("object.zig");

/// The translated headers, C style: an interface is `extern struct { lpVtbl }`, its methods the vtable's fields.
pub const c = @import("d3d12_c");

/// Every way a D3D12 call the port makes can fail: the backends' shared set.
pub const Error = @import("hal.zig").Error;

/// `HRESULT`: negative is a failure. A `LONG`, so 64 bits wide where the headers are compiled for another OS.
pub const HRESULT = c.HRESULT;

fn hr(comptime bits: u32) HRESULT {
    return @as(i32, @bitCast(bits));
}

pub const S_OK: HRESULT = 0;
pub const S_FALSE: HRESULT = 1;
pub const E_NOINTERFACE = hr(0x80004002);
pub const E_FAIL = hr(0x80004005);
pub const E_OUTOFMEMORY = hr(0x8007000E);
pub const E_INVALIDARG = hr(0x80070057);
pub const E_ACCESSDENIED = hr(0x80070005);
pub const DXGI_STATUS_OCCLUDED: HRESULT = 0x087A0001;
pub const DXGI_ERROR_NOT_FOUND = hr(0x887A0002);
pub const DXGI_ERROR_UNSUPPORTED = hr(0x887A0004);
pub const DXGI_ERROR_DEVICE_REMOVED = hr(0x887A0005);
pub const DXGI_ERROR_DEVICE_HUNG = hr(0x887A0006);
pub const DXGI_ERROR_DEVICE_RESET = hr(0x887A0007);
pub const DXGI_ERROR_DRIVER_INTERNAL_ERROR = hr(0x887A0020);
/// What `CreateDXGIFactory2(DXGI_CREATE_FACTORY_DEBUG)` answers when DXGI's debug layer is not installed.
pub const DXGI_ERROR_SDK_COMPONENT_MISSING = hr(0x887A002D);
pub const DXGI_ERROR_INVALID_CALL = hr(0x887A0001);
/// What `CreatePipelineLibrary` answers for a library another driver serialised.
pub const D3D12_ERROR_DRIVER_VERSION_MISMATCH = hr(0x887E0002);

/// `WaitForSingleObject`'s answers.
pub const WAIT_OBJECT_0: u32 = 0;
pub const WAIT_TIMEOUT: u32 = 0x102;
/// `INFINITE`.
pub const infinite: u32 = 0xFFFF_FFFF;

/// What a fence reads once its device is removed.
pub const removed_fence_value: u64 = std.math.maxInt(u64);

/// Maps an `HRESULT` to success (`S_OK`, `S_FALSE` and every other non-negative code) or an `Error`: a device that is removed,
/// reset, hung or whose driver failed is lost; `E_OUTOFMEMORY` is out of (device) memory.
pub fn check(r: HRESULT) Error!void {
    if (r >= 0) return;
    return switch (r) {
        E_OUTOFMEMORY => error.OutOfDeviceMemory,
        DXGI_ERROR_DEVICE_REMOVED, DXGI_ERROR_DEVICE_HUNG, DXGI_ERROR_DEVICE_RESET, DXGI_ERROR_DRIVER_INTERNAL_ERROR => error.DeviceLost,
        else => error.Unknown,
    };
}

/// The name of a device-removal `HRESULT` (what `GetDeviceRemovedReason` answers), or the code in hex: a `std.fmt` value.
pub fn resultName(r: HRESULT) ResultName {
    return .{ .r = r };
}

/// `resultName`'s value.
pub const ResultName = struct {
    r: HRESULT,

    pub fn format(self: ResultName, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const name: ?[]const u8 = switch (self.r) {
            DXGI_ERROR_DEVICE_REMOVED => "DXGI_ERROR_DEVICE_REMOVED",
            DXGI_ERROR_DEVICE_HUNG => "DXGI_ERROR_DEVICE_HUNG",
            DXGI_ERROR_DEVICE_RESET => "DXGI_ERROR_DEVICE_RESET",
            DXGI_ERROR_DRIVER_INTERNAL_ERROR => "DXGI_ERROR_DRIVER_INTERNAL_ERROR",
            DXGI_ERROR_INVALID_CALL => "DXGI_ERROR_INVALID_CALL",
            else => null,
        };
        if (name) |n| return w.writeAll(n);
        try w.print("0x{X:0>8}", .{@as(u32, @bitCast(@as(i32, @intCast(self.r))))});
    }
};

test "resultName names the removal codes and writes any other in hex" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("DXGI_ERROR_DEVICE_HUNG", try std.fmt.bufPrint(&buf, "{f}", .{resultName(DXGI_ERROR_DEVICE_HUNG)}));
    try t.expectEqualStrings("DXGI_ERROR_DEVICE_REMOVED", try std.fmt.bufPrint(&buf, "{f}", .{resultName(DXGI_ERROR_DEVICE_REMOVED)}));
    try t.expectEqualStrings("DXGI_ERROR_DEVICE_RESET", try std.fmt.bufPrint(&buf, "{f}", .{resultName(DXGI_ERROR_DEVICE_RESET)}));
    try t.expectEqualStrings("DXGI_ERROR_DRIVER_INTERNAL_ERROR", try std.fmt.bufPrint(&buf, "{f}", .{resultName(DXGI_ERROR_DRIVER_INTERNAL_ERROR)}));
    try t.expectEqualStrings("DXGI_ERROR_INVALID_CALL", try std.fmt.bufPrint(&buf, "{f}", .{resultName(DXGI_ERROR_INVALID_CALL)}));
    try t.expectEqualStrings("0x80004005", try std.fmt.bufPrint(&buf, "{f}", .{resultName(E_FAIL)}));
}

// ---------------------------------------------------------------- COM calls

/// The vtable struct of the interface `obj` (a pointer to one) points at.
fn Vtbl(comptime Obj: type) type {
    const I = @typeInfo(Obj).pointer.child;
    return @typeInfo(@FieldType(I, "lpVtbl")).pointer.child;
}

/// What method `name` of the interface `obj` points at returns.
fn Ret(comptime Obj: type, comptime name: []const u8) type {
    const F = @typeInfo(@typeInfo(@FieldType(Vtbl(Obj), name)).optional.child).pointer.child;
    return @typeInfo(F).@"fn".return_type.?;
}

/// Calls method `name` of the COM object `obj` with `args` (after the object itself) and returns what it returns.
pub fn invoke(obj: anytype, comptime name: []const u8, args: anytype) Ret(@TypeOf(obj), name) {
    const f = @field(obj.*.lpVtbl.*, name).?;
    return @call(.auto, f, .{obj} ++ args);
}

/// Releases one reference to `obj`.
pub fn release(obj: anytype) void {
    _ = invoke(obj, "Release", .{});
}

/// Calls method `name` of `obj` and maps its `HRESULT` (`check`). In test builds the call is where `fault.failDriver` strikes,
/// keyed by the method's name (`fault_ops`): an armed fault answers its code without making the call. A method of a fault op that
/// returns nothing (`ExecuteCommandLists`) goes through here so that the fault can fail it.
pub fn call(obj: anytype, comptime name: []const u8, args: anytype) Error!void {
    if (comptime faultOp(name)) |entry| if (fault.driverHit(entry.op) != null) return check(entry.result);
    const r = invoke(obj, name, args);
    if (@TypeOf(r) == HRESULT) try check(r);
}

/// A method `fault.failDriver` can fail, the op it belongs to and what it answers then. Each slice adds the calls it makes
/// (`docs/design/d3d12-backend.md`, "Device, adapters and surfaces", Loss).
const FaultOp = struct { name: []const u8, op: fault.DriverOp, result: HRESULT };

const fault_ops = [_]FaultOp{
    // The submission is not made; the device is removed, as the `Signal` after it would say.
    .{ .name = "ExecuteCommandLists", .op = .queue_submit, .result = DXGI_ERROR_DEVICE_REMOVED },
    // Memory, and the objects made in it or of their own, the system has no room for.
    .{ .name = "CreateHeap", .op = .allocate_memory, .result = E_OUTOFMEMORY },
    .{ .name = "CreatePlacedResource", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateCommittedResource", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateSwapChainForHwnd", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateSwapChainForComposition", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateRootSignature", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateComputePipelineState", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateGraphicsPipelineState", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateCommandSignature", .op = .create_object, .result = E_OUTOFMEMORY },
    .{ .name = "CreateQueryHeap", .op = .create_object, .result = E_OUTOFMEMORY },
};

/// The fault entry of method `name`, or null.
fn faultOp(comptime name: []const u8) ?FaultOp {
    for (fault_ops) |e| if (std.mem.eql(u8, e.name, name)) return e;
    return null;
}

// ---------------------------------------------------------------- IIDs

/// The headers declare the IIDs extern (dxguid); these are their values, from the same headers' `DEFINE_GUID`s.
pub const iid = struct {
    pub const IDXGIFactory6 = guid(0xc1b6694f, 0xff09, 0x44a9, .{ 0xb0, 0x3c, 0x77, 0x90, 0x0a, 0x0a, 0x1d, 0x17 });
    pub const IDXGIAdapter1 = guid(0x29038f61, 0x3839, 0x4626, .{ 0x91, 0xfd, 0x08, 0x68, 0x79, 0x01, 0x1a, 0x05 });
    pub const IDXGIDevice = guid(0x54ec77fa, 0x1377, 0x44e6, .{ 0x8c, 0x32, 0x88, 0xfd, 0x5f, 0x44, 0xc8, 0x4c });
    pub const ID3D12Device1 = guid(0x77acce80, 0x638e, 0x4e65, .{ 0x88, 0x95, 0xc1, 0xf2, 0x33, 0x86, 0x86, 0x3e });
    pub const ID3D12PipelineLibrary = guid(0xc64226a8, 0x9201, 0x46af, .{ 0xb4, 0xcc, 0x53, 0xfb, 0x9f, 0xf7, 0x41, 0x4f });
    pub const ID3D12Device = guid(0x189819f1, 0x1db6, 0x4b57, .{ 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7 });
    pub const ID3D12CommandQueue = guid(0x0ec870a6, 0x5d7e, 0x4c22, .{ 0x8c, 0xfc, 0x5b, 0xaa, 0xe0, 0x76, 0x16, 0xed });
    pub const ID3D12Fence = guid(0x0a753dcf, 0xc4d8, 0x4b91, .{ 0xad, 0xf6, 0xbe, 0x5a, 0x60, 0xd9, 0x5a, 0x76 });
    pub const ID3D12CommandAllocator = guid(0x6102dee4, 0xaf59, 0x4b09, .{ 0xb9, 0x99, 0xb4, 0x4d, 0x73, 0xf0, 0x9b, 0x24 });
    pub const ID3D12GraphicsCommandList = guid(0x5b160d0f, 0xac1b, 0x4185, .{ 0x8b, 0xa8, 0xb3, 0xae, 0x42, 0xa5, 0xa4, 0x55 });
    pub const ID3D12Debug = guid(0x344488b7, 0x6846, 0x474b, .{ 0xb9, 0x89, 0xf0, 0x27, 0x44, 0x82, 0x45, 0xe0 });
    pub const ID3D12InfoQueue = guid(0x0742a90b, 0xc387, 0x483f, .{ 0xb9, 0x46, 0x30, 0xa7, 0xe4, 0xe6, 0x14, 0x58 });
    pub const IDXGISwapChain3 = guid(0x94d99bdb, 0xf1f8, 0x4ab0, .{ 0xb2, 0x36, 0x7d, 0xa0, 0x17, 0x0e, 0xda, 0xb1 });
    pub const ID3D12DescriptorHeap = guid(0x8efb471d, 0x616c, 0x4f49, .{ 0x90, 0xf7, 0x12, 0x7b, 0xb7, 0x63, 0xfa, 0x51 });
    pub const ID3D12Resource = guid(0x696442be, 0xa72e, 0x4059, .{ 0xbc, 0x79, 0x5b, 0x5c, 0x98, 0x04, 0x0f, 0xad });
    pub const ID3D12Heap = guid(0x6b3b2502, 0x6e51, 0x45b3, .{ 0x90, 0xee, 0x98, 0x84, 0x26, 0x5e, 0x8d, 0xf3 });
    pub const ID3D12RootSignature = guid(0xc54a6b66, 0x72df, 0x4ee8, .{ 0x8b, 0xe5, 0xa9, 0x46, 0xa1, 0x42, 0x92, 0x14 });
    pub const ID3D12PipelineState = guid(0x765a30f3, 0xf624, 0x4c6f, .{ 0xa8, 0x28, 0xac, 0xe9, 0x48, 0x62, 0x24, 0x45 });
    pub const ID3D12QueryHeap = guid(0x0d9658ae, 0xed45, 0x469e, .{ 0xa6, 0x1d, 0x97, 0x0e, 0xc5, 0x83, 0xca, 0xb4 });
    pub const ID3D12CommandSignature = guid(0xc36a797c, 0xec80, 0x4f0a, .{ 0x89, 0x85, 0xa7, 0xb2, 0x47, 0x50, 0x82, 0xd1 });
    pub const IDXGIInfoQueue = guid(0xd67441c7, 0x672a, 0x476f, .{ 0x9e, 0x82, 0xcd, 0x55, 0xb4, 0x49, 0x49, 0xce });
};

/// `DXGI_DEBUG_DXGI`: the producer id of DXGI's own messages in its info queue.
pub const dxgi_debug_dxgi = guid(0x25cddaa4, 0xb1c6, 0x47e1, .{ 0xac, 0x3e, 0x98, 0x87, 0x5b, 0x5a, 0x2e, 0x2a });

fn guid(d1: u32, d2: u16, d3: u16, d4: [8]u8) c.GUID {
    return .{ .Data1 = d1, .Data2 = d2, .Data3 = d3, .Data4 = d4 };
}

/// Whether two GUIDs are the same.
pub fn sameGuid(a: *const c.GUID, b: *const c.GUID) bool {
    return a.Data1 == b.Data1 and a.Data2 == b.Data2 and a.Data3 == b.Data3 and std.mem.eql(u8, &a.Data4, &b.Data4);
}

// ---------------------------------------------------------------- entry points

/// The functions the backend calls that are not methods: the two DLLs' exports and the kernel32 event calls the fence waits use.
/// The system's (`acquireSystem`) or a test double's.
pub const Entry = struct {
    /// `CreateDXGIFactory2` (dxgi.dll).
    createFactory: *const fn (flags: c.UINT, riid: [*c]const c.IID, factory: [*c]?*anyopaque) callconv(.c) HRESULT,
    /// `D3D12CreateDevice` (d3d12.dll).
    createDevice: @typeInfo(c.PFN_D3D12_CREATE_DEVICE).optional.child,
    /// `D3D12GetDebugInterface` (d3d12.dll).
    getDebugInterface: @typeInfo(c.PFN_D3D12_GET_DEBUG_INTERFACE).optional.child,
    /// `D3D12SerializeVersionedRootSignature` (d3d12.dll): a root signature's description as the blob `CreateRootSignature` takes.
    serializeRootSignature: @typeInfo(c.PFN_D3D12_SERIALIZE_VERSIONED_ROOT_SIGNATURE).optional.child,
    /// `DXGIGetDebugInterface1` (dxgi.dll): DXGI's info queue, when its debug layer is installed. Null where dxgi.dll lacks it.
    getDxgiDebugInterface: ?*const fn (flags: c.UINT, riid: [*c]const c.IID, debug: [*c]?*anyopaque) callconv(.c) HRESULT = null,
    /// An auto-reset event, unsignalled (`CreateEventW(NULL, FALSE, FALSE, NULL)`), or null.
    createEvent: *const fn () callconv(.c) c.HANDLE,
    /// `WaitForSingleObject(event, ms)`: `WAIT_OBJECT_0` once it is signalled, `WAIT_TIMEOUT` after `ms`.
    waitEvent: *const fn (event: c.HANDLE, ms: u32) callconv(.c) u32,
    /// `CloseHandle(event)`.
    closeEvent: *const fn (event: c.HANDLE) callconv(.c) void,
    /// `GetClientRect(hwnd, rect)` (user32): nonzero on success.
    getClientRect: *const fn (hwnd: c.HWND, rect: *c.RECT) callconv(.c) c_int,
};

/// Whether this is a Windows build, the only one whose `acquireSystem` can succeed.
pub const is_windows = builtin.target.os.tag == .windows;

/// Why the system's entry points are not there.
pub const LoadError = error{
    /// Not Windows: there is no D3D12.
    NotWindows,
    /// `d3d12.dll` or `dxgi.dll` could not be opened, or lacks an export.
    LibraryMissing,
};

const win = struct {
    extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(module: *anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn CreateEventW(attributes: ?*anyopaque, manual_reset: c_int, initial_state: c_int, name: ?[*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn WaitForSingleObject(handle: ?*anyopaque, ms: u32) callconv(.winapi) u32;
    extern "kernel32" fn CloseHandle(handle: ?*anyopaque) callconv(.winapi) c_int;
    extern "user32" fn GetClientRect(hwnd: c.HWND, rect: *c.RECT) callconv(.winapi) c_int;

    fn createEvent() callconv(.c) c.HANDLE {
        return CreateEventW(null, 0, 0, null);
    }

    fn waitEvent(event: c.HANDLE, ms: u32) callconv(.c) u32 {
        return WaitForSingleObject(event, ms);
    }

    fn closeEvent(event: c.HANDLE) callconv(.c) void {
        _ = CloseHandle(event);
    }

    fn getClientRect(hwnd: c.HWND, rect: *c.RECT) callconv(.c) c_int {
        return GetClientRect(hwnd, rect);
    }
};

const System = struct {
    mutex: object.Mutex = .{},
    refs: u32 = 0,
    d3d12: ?*anyopaque = null,
    dxgi: ?*anyopaque = null,
    entry: Entry = undefined,
};

var system: System = .{};

/// Why a bring-up from the system found no D3D12, for its message.
pub fn loadFailure(e: LoadError) []const u8 {
    return switch (e) {
        error.NotWindows => "D3D12 needs Windows",
        error.LibraryMissing => "d3d12.dll and dxgi.dll could not be loaded",
    };
}

/// Opens `d3d12.dll` and `dxgi.dll` on the first call (the in-box runtime, never linked) and counts the reference; every successful
/// call needs a `releaseSystem`.
pub fn acquireSystem() LoadError!*const Entry {
    if (comptime !is_windows) return error.NotWindows;
    system.mutex.lock();
    defer system.mutex.unlock();
    if (system.refs == 0) try openSystem();
    system.refs += 1;
    return &system.entry;
}

fn openSystem() LoadError!void {
    const d3d12 = win.LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("d3d12.dll")) orelse return error.LibraryMissing;
    const dxgi = win.LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("dxgi.dll")) orelse {
        _ = win.FreeLibrary(d3d12);
        return error.LibraryMissing;
    };
    const create_factory = win.GetProcAddress(dxgi, "CreateDXGIFactory2");
    const create_device = win.GetProcAddress(d3d12, "D3D12CreateDevice");
    const get_debug = win.GetProcAddress(d3d12, "D3D12GetDebugInterface");
    const serialize = win.GetProcAddress(d3d12, "D3D12SerializeVersionedRootSignature");
    if (create_factory == null or create_device == null or get_debug == null or serialize == null) {
        _ = win.FreeLibrary(dxgi);
        _ = win.FreeLibrary(d3d12);
        return error.LibraryMissing;
    }
    system.d3d12 = d3d12;
    system.dxgi = dxgi;
    system.entry = .{
        .createFactory = @ptrCast(@alignCast(create_factory)),
        .createDevice = @ptrCast(@alignCast(create_device)),
        .getDebugInterface = @ptrCast(@alignCast(get_debug)),
        .serializeRootSignature = @ptrCast(@alignCast(serialize)),
        .getDxgiDebugInterface = @ptrCast(@alignCast(win.GetProcAddress(dxgi, "DXGIGetDebugInterface1"))),
        .createEvent = win.createEvent,
        .waitEvent = win.waitEvent,
        .closeEvent = win.closeEvent,
        .getClientRect = win.getClientRect,
    };
}

/// Drops a reference taken by `acquireSystem` (on Windows, the only OS where one succeeds); the last one closes the libraries.
pub fn releaseSystem() void {
    system.mutex.lock();
    defer system.mutex.unlock();
    std.debug.assert(system.refs > 0);
    system.refs -= 1;
    if (system.refs == 0) {
        _ = win.FreeLibrary(system.dxgi.?);
        _ = win.FreeLibrary(system.d3d12.?);
        system.d3d12 = null;
        system.dxgi = null;
    }
}

/// References held on the system's libraries.
pub fn systemRefs() u32 {
    system.mutex.lock();
    defer system.mutex.unlock();
    return system.refs;
}

/// `window` (a `webgpu.h` HWND) as the headers' `HWND`. A window handle is not a pointer to anything and need not be aligned as
/// the headers' `struct HWND__` is, so it is reinterpreted rather than cast (a cast checks the alignment).
pub fn hwndOf(window: ?*anyopaque) c.HWND {
    const bits = window;
    return @as(*const c.HWND, @ptrCast(&bits)).*;
}

/// Milliseconds for a wait of `timeout_ns`, rounded up so that a wait is never shorter than asked; `maxInt(u64)` waits forever.
pub fn waitMs(timeout_ns: u64) u32 {
    if (timeout_ns == std.math.maxInt(u64)) return infinite;
    const ms = timeout_ns / std.time.ns_per_ms + @intFromBool(timeout_ns % std.time.ns_per_ms != 0);
    return @intCast(@min(ms, infinite - 1));
}

/// `text` (UTF-16, up to its first zero) as UTF-8 in `out`, cut short where `out` ends; returns the part written.
pub fn utf8Of(out: []u8, text: []const u16) []const u8 {
    const end = std.mem.indexOfScalar(u16, text, 0) orelse text.len;
    var n: usize = 0;
    var it = std.unicode.Utf16LeIterator.init(text[0..end]);
    while (it.nextCodepoint() catch null) |cp| {
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(cp, &buf) catch break;
        if (n + len > out.len) break;
        @memcpy(out[n..][0..len], buf[0..len]);
        n += len;
    }
    return out[0..n];
}

// ---------------------------------------------------------------- tests

const t = std.testing;

test "check passes the success codes and maps the failures" {
    try check(S_OK);
    try check(S_FALSE);
    try t.expectError(error.OutOfDeviceMemory, check(E_OUTOFMEMORY));
    try t.expectError(error.DeviceLost, check(DXGI_ERROR_DEVICE_REMOVED));
    try t.expectError(error.DeviceLost, check(DXGI_ERROR_DEVICE_HUNG));
    try t.expectError(error.DeviceLost, check(DXGI_ERROR_DEVICE_RESET));
    try t.expectError(error.DeviceLost, check(DXGI_ERROR_DRIVER_INTERNAL_ERROR));
    try t.expectError(error.Unknown, check(E_INVALIDARG));
    try t.expectError(error.Unknown, check(E_FAIL));
}

/// A COM object of one method each that returns something, and one that returns nothing, counting calls.
const Probe = struct {
    const Self = extern struct { lpVtbl: *const Table };
    const Table = extern struct {
        Release: ?*const fn (This: [*c]Self) callconv(.c) c.ULONG = null,
        Answer: ?*const fn (This: [*c]Self, value: HRESULT) callconv(.c) HRESULT = null,
        ExecuteCommandLists: ?*const fn (This: [*c]Self, count: c.UINT) callconv(.c) void = null,
    };
    var calls: u32 = 0;
    var released: u32 = 0;
    fn releaseIt(_: [*c]Self) callconv(.c) c.ULONG {
        released += 1;
        return 0;
    }
    fn answer(_: [*c]Self, value: HRESULT) callconv(.c) HRESULT {
        calls += 1;
        return value;
    }
    fn execute(_: [*c]Self, count: c.UINT) callconv(.c) void {
        calls += count;
    }
    const table: Table = .{ .Release = releaseIt, .Answer = answer, .ExecuteCommandLists = execute };
};

test "invoke and call reach a method through the vtable, and call maps the answer" {
    var obj: Probe.Self = .{ .lpVtbl = &Probe.table };
    Probe.calls = 0;
    try t.expectEqual(E_FAIL, invoke(&obj, "Answer", .{E_FAIL}));
    try call(&obj, "Answer", .{S_FALSE});
    try t.expectError(error.DeviceLost, call(&obj, "Answer", .{DXGI_ERROR_DEVICE_HUNG}));
    try call(&obj, "ExecuteCommandLists", .{@as(c.UINT, 2)});
    try t.expectEqual(@as(u32, 5), Probe.calls);
    release(&obj);
    try t.expectEqual(@as(u32, 1), Probe.released);
}

test "an armed queue_submit fault fails ExecuteCommandLists without making it, once" {
    fault.reset();
    defer fault.reset();
    var obj: Probe.Self = .{ .lpVtbl = &Probe.table };
    Probe.calls = 0;
    fault.failDriver(.queue_submit, 0);
    try call(&obj, "Answer", .{S_OK}); // not a fault op: neither counted nor failed
    try t.expectError(error.DeviceLost, call(&obj, "ExecuteCommandLists", .{@as(c.UINT, 1)}));
    try t.expect(fault.driverInjected());
    try t.expectEqual(@as(u32, 1), Probe.calls);
    try call(&obj, "ExecuteCommandLists", .{@as(c.UINT, 1)});
    try t.expectEqual(@as(u32, 2), Probe.calls);
}

test "a window handle that is not aligned as a pointer to a struct becomes an HWND as it is" {
    const odd: ?*anyopaque = @ptrFromInt(0x10_0042);
    try t.expectEqual(@as(usize, 0x10_0042), @intFromPtr(hwndOf(odd)));
    try t.expect(hwndOf(null) == null);
}

test "GUIDs compare by value" {
    const a = iid.ID3D12Device;
    var b = a;
    try t.expect(sameGuid(&a, &b));
    b.Data4[7] +%= 1;
    try t.expect(!sameGuid(&a, &b));
    try t.expect(!sameGuid(&iid.ID3D12Fence, &iid.ID3D12Device));
}

test "each way the system's D3D12 can be missing has its reason" {
    try t.expectEqualStrings("D3D12 needs Windows", loadFailure(error.NotWindows));
    try t.expectEqualStrings("d3d12.dll and dxgi.dll could not be loaded", loadFailure(error.LibraryMissing));
}

test "waits round up to whole milliseconds and the longest is INFINITE" {
    try t.expectEqual(@as(u32, 0), waitMs(0));
    try t.expectEqual(@as(u32, 1), waitMs(1));
    try t.expectEqual(@as(u32, 5), waitMs(5 * std.time.ns_per_ms));
    try t.expectEqual(@as(u32, 6), waitMs(5 * std.time.ns_per_ms + 1));
    try t.expectEqual(infinite, waitMs(std.math.maxInt(u64)));
    try t.expectEqual(infinite - 1, waitMs(std.math.maxInt(u64) - 1));
}

test "UTF-16 names become UTF-8, cut at the first zero or where the buffer ends" {
    var out: [8]u8 = undefined;
    const name = std.unicode.utf8ToUtf16LeStringLiteral("Arc A770\x00junk");
    try t.expectEqualStrings("Arc A770", utf8Of(&out, name));
    try t.expectEqualStrings("Arc", utf8Of(out[0..3], name));
    try t.expectEqualStrings("ÿ", utf8Of(&out, &[_]u16{ 0xFF, 0xD800 })); // an unpaired surrogate ends it
    try t.expectEqualStrings("", utf8Of(out[0..1], &[_]u16{0xFF})); // a character that does not fit is left out
}

test "the translated layouts are Windows' C layouts (on Windows; elsewhere they need only agree with the fake)" {
    if (comptime !is_windows or @sizeOf(usize) != 8) return error.SkipZigTest;
    // Each value is what clang gives for the same headers for x86_64-windows-gnu (a C program printing sizeof and offsetof).
    const sizes = .{
        .{ c.GUID, 16 },                               .{ c.LUID, 8 },                              .{ HRESULT, 4 },
        .{ c.DXGI_ADAPTER_DESC1, 312 },                .{ c.D3D12_COMMAND_QUEUE_DESC, 16 },         .{ c.D3D12_FEATURE_DATA_FEATURE_LEVELS, 24 },
        .{ c.D3D12_FEATURE_DATA_D3D12_OPTIONS, 60 },   .{ c.D3D12_FEATURE_DATA_ARCHITECTURE1, 20 }, .{ c.D3D12_MESSAGE, 32 },
        .{ c.D3D12_RESOURCE_DESC, 56 },                .{ c.D3D12_HEAP_PROPERTIES, 20 },            .{ c.D3D12_RESOURCE_BARRIER, 32 },
        .{ c.D3D12_PLACED_SUBRESOURCE_FOOTPRINT, 32 }, .{ c.D3D12_TEXTURE_COPY_LOCATION, 48 },      .{ c.DXGI_SWAP_CHAIN_DESC1, 48 },
    };
    inline for (sizes) |s| try t.expectEqual(@as(usize, s[1]), @sizeOf(s[0]));
    const offsets = .{
        .{ c.DXGI_ADAPTER_DESC1, "DedicatedVideoMemory", 272 },                 .{ c.DXGI_ADAPTER_DESC1, "AdapterLuid", 296 },
        .{ c.DXGI_ADAPTER_DESC1, "Flags", 304 },                                .{ c.D3D12_COMMAND_QUEUE_DESC, "NodeMask", 12 },
        .{ c.D3D12_FEATURE_DATA_FEATURE_LEVELS, "pFeatureLevelsRequested", 8 }, .{ c.D3D12_FEATURE_DATA_FEATURE_LEVELS, "MaxSupportedFeatureLevel", 16 },
        .{ c.D3D12_FEATURE_DATA_D3D12_OPTIONS, "ResourceBindingTier", 16 },     .{ c.D3D12_FEATURE_DATA_D3D12_OPTIONS, "ResourceHeapTier", 56 },
        .{ c.D3D12_MESSAGE, "pDescription", 16 },                               .{ c.D3D12_MESSAGE, "DescriptionByteLength", 24 },
        .{ c.D3D12_RESOURCE_DESC, "Width", 16 },                                .{ c.D3D12_RESOURCE_DESC, "Format", 32 },
        .{ c.D3D12_RESOURCE_DESC, "SampleDesc", 36 },                           .{ c.D3D12_RESOURCE_DESC, "Layout", 44 },
        .{ c.D3D12_RESOURCE_DESC, "Flags", 48 },                                .{ c.D3D12_RESOURCE_BARRIER, "unnamed_0", 8 },
        .{ c.D3D12_PLACED_SUBRESOURCE_FOOTPRINT, "Footprint", 8 },              .{ c.D3D12_TEXTURE_COPY_LOCATION, "Type", 8 },
        .{ c.D3D12_TEXTURE_COPY_LOCATION, "unnamed_0", 16 },
        // The vtables: a method's place is its index times 8.
                           .{ c.ID3D12DeviceVtbl, "CheckFeatureSupport", 104 },
        .{ c.ID3D12DeviceVtbl, "CreateFence", 288 },                            .{ c.ID3D12DeviceVtbl, "GetDeviceRemovedReason", 296 },
        .{ c.ID3D12CommandQueueVtbl, "ExecuteCommandLists", 80 },               .{ c.ID3D12CommandQueueVtbl, "Signal", 112 },
        .{ c.ID3D12CommandQueueVtbl, "GetTimestampFrequency", 128 },            .{ c.ID3D12GraphicsCommandListVtbl, "Close", 72 },
        .{ c.ID3D12GraphicsCommandListVtbl, "Reset", 80 },                      .{ c.ID3D12GraphicsCommandListVtbl, "ResourceBarrier", 208 },
        .{ c.ID3D12GraphicsCommandListVtbl, "BeginEvent", 456 },                .{ c.IDXGIFactory6Vtbl, "EnumAdapterByLuid", 208 },
        .{ c.IDXGIFactory6Vtbl, "EnumWarpAdapter", 216 },                       .{ c.IDXGIFactory6Vtbl, "EnumAdapterByGpuPreference", 232 },
        .{ c.ID3D12InfoQueueVtbl, "GetMessageA", 40 },                          .{ c.ID3D12InfoQueueVtbl, "GetNumStoredMessages", 64 },
    };
    inline for (offsets) |o| t.expectEqual(@as(usize, o[2]), @offsetOf(o[0], o[1])) catch |e| {
        std.debug.print("{s}.{s}\n", .{ @typeName(o[0]), o[1] });
        return e;
    };
}

test "the system's D3D12 is there on Windows and only there" {
    if (comptime !is_windows) return t.expectError(error.NotWindows, acquireSystem());
    const first = try acquireSystem();
    const second = try acquireSystem();
    try t.expect(first == second);
    try t.expectEqual(@as(u32, 2), systemRefs());
    const event = first.createEvent();
    try t.expect(event != null);
    try t.expectEqual(WAIT_TIMEOUT, first.waitEvent(event, 0));
    first.closeEvent(event);
    releaseSystem();
    releaseSystem();
    try t.expectEqual(@as(u32, 0), systemRefs());
}
