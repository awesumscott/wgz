//! Vulkan access for the port: the translated `vulkan_core.h`, the platform structs it leaves out, the runtime loader, the
//! dispatch tables and the `VkResult` to error mapping. Nothing here links against Vulkan: the loader library is opened at runtime,
//! so a machine without one still starts and `requestAdapter` answers `Unavailable`.
const std = @import("std");
const builtin = @import("builtin");
const object = @import("object.zig");
const fault = @import("fault");

/// The translated `vulkan_core.h` (no prototypes).
pub const c = @import("vk_c");

/// A Vulkan 1.x.y version number (`VK_MAKE_API_VERSION(0, major, minor, patch)`, a function-like macro translate-c skips).
pub fn makeVersion(major: u32, minor: u32, patch: u32) u32 {
    return (major << 22) | (minor << 12) | patch;
}

/// The Vulkan version of the port's main path (dynamic rendering, `synchronization2`, the timeline semaphore), and the one its
/// instance asks for. A device below it takes the Vulkan 1.1 path (`vulkan/adapter.zig`, `takesFallback`).
pub const required_version = makeVersion(1, 3, 0);

/// The oldest Vulkan the port runs on, of loader and device.
pub const min_version = makeVersion(1, 1, 0);

/// Major.minor of a packed version, for messages.
pub fn versionMajor(v: u32) u32 {
    return v >> 22;
}

/// Minor of a packed version.
pub fn versionMinor(v: u32) u32 {
    return (v >> 12) & 0x3ff;
}

// ---------------------------------------------------------------- platform structs

/// `VkWin32SurfaceCreateInfoKHR`, declared here so translate-c needs no `windows.h`.
pub const Win32SurfaceCreateInfo = extern struct {
    sType: c.VkStructureType = 1000009000,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    hinstance: ?*anyopaque = null,
    hwnd: ?*anyopaque = null,
};

/// `VkAndroidSurfaceCreateInfoKHR`, declared here so translate-c needs no NDK headers.
pub const AndroidSurfaceCreateInfo = extern struct {
    sType: c.VkStructureType = 1000008000,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    window: ?*anyopaque = null,
};

/// `VkXcbSurfaceCreateInfoKHR`, declared here so translate-c needs no xcb headers. `connection` is an `xcb_connection_t *`.
pub const XcbSurfaceCreateInfo = extern struct {
    sType: c.VkStructureType = 1000005000,
    pNext: ?*const anyopaque = null,
    flags: u32 = 0,
    connection: ?*anyopaque = null,
    window: u32 = 0,
};

/// `PFN_vkCreateWin32SurfaceKHR`.
pub const PFN_vkCreateWin32SurfaceKHR = ?*const fn (c.VkInstance, *const Win32SurfaceCreateInfo, ?*const c.VkAllocationCallbacks, *c.VkSurfaceKHR) callconv(.c) c.VkResult;

/// `PFN_vkCreateAndroidSurfaceKHR`.
pub const PFN_vkCreateAndroidSurfaceKHR = ?*const fn (c.VkInstance, *const AndroidSurfaceCreateInfo, ?*const c.VkAllocationCallbacks, *c.VkSurfaceKHR) callconv(.c) c.VkResult;

/// `PFN_vkCreateXcbSurfaceKHR`.
pub const PFN_vkCreateXcbSurfaceKHR = ?*const fn (c.VkInstance, *const XcbSurfaceCreateInfo, ?*const c.VkAllocationCallbacks, *c.VkSurfaceKHR) callconv(.c) c.VkResult;

// ---------------------------------------------------------------- results

/// Every way a Vulkan call the port makes can fail: the backends' shared set.
pub const Error = @import("hal.zig").Error;

/// Maps a `VkResult` to success (`SUCCESS` and the other non-error codes, such as `INCOMPLETE` and `SUBOPTIMAL_KHR`) or an `Error`.
pub fn check(r: c.VkResult) Error!void {
    return switch (r) {
        c.VK_TIMEOUT => error.Timeout,
        c.VK_NOT_READY => error.NotReady,
        c.VK_ERROR_OUT_OF_HOST_MEMORY => error.OutOfHostMemory,
        c.VK_ERROR_OUT_OF_DEVICE_MEMORY => error.OutOfDeviceMemory,
        c.VK_ERROR_DEVICE_LOST => error.DeviceLost,
        c.VK_ERROR_SURFACE_LOST_KHR => error.SurfaceLost,
        c.VK_ERROR_OUT_OF_DATE_KHR => error.OutOfDate,
        // A descriptor pool that cannot give a set (it may say so whatever room it has left when it frees sets).
        c.VK_ERROR_FRAGMENTED_POOL, c.VK_ERROR_OUT_OF_POOL_MEMORY => error.PoolFull,
        else => if (r < 0) error.Unknown else {},
    };
}

/// Calls the Vulkan function `f` (a dispatch table field, or the function pointer inside one) and maps its `VkResult`. In test
/// builds the call is where `fault.failDriver` strikes (see `faultOp`).
pub fn call(f: anytype, args: anytype) Error!void {
    _ = try callCode(f, args);
}

/// As `call`, but returns the success code too, for the calls whose success has shades (`SUBOPTIMAL_KHR` of acquire and present).
pub fn callCode(f: anytype, args: anytype) Error!c.VkResult {
    const fp = if (@typeInfo(@TypeOf(f)) == .optional) f.? else f;
    if (comptime faultOp(@TypeOf(f))) |op| if (fault.driverHit(op)) |hit| {
        const r = injected(hit, fp, args);
        try check(r);
        return r;
    };
    const r = @call(.auto, fp, args);
    try check(r);
    return r;
}

/// The Vulkan functions `fault.failDriver` can fail, by name, and the op each belongs to.
const fault_ops = .{
    .{ "vkAllocateMemory", fault.DriverOp.allocate_memory },
    .{ "vkCreateBuffer", fault.DriverOp.create_object },
    .{ "vkCreateImage", fault.DriverOp.create_object },
    .{ "vkCreateImageView", fault.DriverOp.create_object },
    .{ "vkCreateSampler", fault.DriverOp.create_object },
    .{ "vkCreateShaderModule", fault.DriverOp.create_object },
    .{ "vkCreateDescriptorSetLayout", fault.DriverOp.create_object },
    .{ "vkCreatePipelineLayout", fault.DriverOp.create_object },
    .{ "vkCreateGraphicsPipelines", fault.DriverOp.create_object },
    .{ "vkCreateComputePipelines", fault.DriverOp.create_object },
    .{ "vkCreateDescriptorPool", fault.DriverOp.create_object },
    .{ "vkAllocateDescriptorSets", fault.DriverOp.create_object },
    .{ "vkCreateQueryPool", fault.DriverOp.create_object },
    .{ "vkCreateSwapchainKHR", fault.DriverOp.create_object },
    .{ "vkQueueSubmit2", fault.DriverOp.queue_submit },
    .{ "vkQueueSubmit", fault.DriverOp.queue_submit },
    .{ "vkAcquireNextImageKHR", fault.DriverOp.acquire },
    .{ "vkQueuePresentKHR", fault.DriverOp.present },
};

/// The `fault.DriverOp` a Vulkan function of type `F` (a `PFN_vk*`, or the pointer inside one) belongs to, or null. Each function in
/// `fault_ops` has a signature of its own (its create-info or handle types differ), so the type names the function.
fn faultOp(comptime F: type) ?fault.DriverOp {
    const Fn = if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
    inline for (fault_ops) |entry| {
        if (@typeInfo(@field(c, "PFN_" ++ entry[0])).optional.child == Fn) return entry[1];
    }
    return null;
}

/// The result an injected fault gives in place of the call `fp(args)`. A present is still made (a present the engine rejects as
/// out of date still consumes its wait semaphore), so only its answer changes.
fn injected(hit: fault.DriverFault, fp: anytype, args: anytype) c.VkResult {
    return switch (hit) {
        .allocate_memory => c.VK_ERROR_OUT_OF_DEVICE_MEMORY,
        .create_object => c.VK_ERROR_OUT_OF_HOST_MEMORY,
        .queue_submit => c.VK_ERROR_DEVICE_LOST,
        .acquire => |a| switch (a) {
            .out_of_date => c.VK_ERROR_OUT_OF_DATE_KHR,
            .surface_lost => c.VK_ERROR_SURFACE_LOST_KHR,
        },
        .present => {
            const r = @call(.auto, fp, args);
            return if (r < 0) r else c.VK_ERROR_OUT_OF_DATE_KHR;
        },
    };
}

/// The bits of a Vulkan handle (a pointer on 64-bit targets, an integer on 32-bit ones), 0 for null. Lets code that does not care
/// about the handle's type (the sub-allocator) store it.
pub fn handleBits(h: anytype) u64 {
    return switch (@typeInfo(@TypeOf(h))) {
        .int => h,
        .optional => if (h) |p| @intFromPtr(p) else 0,
        else => @compileError("not a Vulkan handle: " ++ @typeName(@TypeOf(h))),
    };
}

/// The handle of type `T` (a nullable pointer or an integer) with the given bits (see `handleBits`).
pub fn handleFrom(comptime T: type, bits: u64) T {
    return switch (@typeInfo(T)) {
        .int => bits,
        .optional => if (bits == 0) null else @ptrFromInt(@as(usize, @intCast(bits))),
        else => @compileError("not a Vulkan handle: " ++ @typeName(T)),
    };
}

// ---------------------------------------------------------------- dispatch tables

/// The `PFN_<name>` type of an entry point: the translated header's, or the one declared above for the platform surface calls.
fn pfnType(comptime name: []const u8) type {
    return if (@hasDecl(c, "PFN_" ++ name)) @field(c, "PFN_" ++ name) else @field(@This(), "PFN_" ++ name);
}

/// A table of Vulkan entry points: one field per name, typed `PFN_<name>`, null until loaded.
/// `required` names must all resolve for `load` to succeed; `optional` ones may stay null.
fn Dispatch(comptime required: []const []const u8, comptime optional: []const []const u8) type {
    const names = required ++ optional;
    const types = blk: {
        var list: [names.len]type = undefined;
        for (names, 0..) |n, i| list[i] = pfnType(n);
        break :blk list;
    };
    const attrs = blk: {
        var list: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
        for (types, 0..) |T, i| list[i] = .{ .default_value_ptr = @ptrCast(&@as(T, null)) };
        break :blk list;
    };
    return struct {
        /// The entry points, `table.vkCreateDevice.?(...)`.
        pub const Table = @Struct(.auto, null, names, &types, &attrs);

        /// Resolves every name through `getter.get(handle, name)`; the first missing required name is reported in `missing`.
        pub fn load(handle: anytype, getter: anytype, missing: *[]const u8) error{MissingFunction}!Table {
            var t: Table = .{};
            inline for (names, 0..) |n, i| {
                const raw = getter.get(handle, n ++ "\x00");
                if (raw) |f| {
                    @field(t, n) = @ptrCast(f);
                } else if (i < required.len) {
                    missing.* = n;
                    return error.MissingFunction;
                }
            }
            return t;
        }
    };
}

/// Entry points reached through `vkGetInstanceProcAddr(null, ...)`.
pub const BaseDispatch = Dispatch(&.{
    "vkCreateInstance",
    "vkEnumerateInstanceExtensionProperties",
    "vkEnumerateInstanceLayerProperties",
}, &.{
    // Absent on a Vulkan 1.0 loader, which the port rejects.
    "vkEnumerateInstanceVersion",
});

/// Entry points loaded for one `VkInstance`.
pub const InstanceDispatch = Dispatch(&.{
    "vkDestroyInstance",
    "vkEnumeratePhysicalDevices",
    "vkGetPhysicalDeviceProperties2",
    "vkGetPhysicalDeviceFeatures2",
    "vkGetPhysicalDeviceQueueFamilyProperties",
    "vkEnumerateDeviceExtensionProperties",
    "vkCreateDevice",
    "vkGetDeviceProcAddr",
    "vkGetPhysicalDeviceMemoryProperties",
    "vkGetPhysicalDeviceFormatProperties",
}, &.{
    // Present only when `VK_EXT_debug_utils` was enabled.
    "vkCreateDebugUtilsMessengerEXT",
    "vkDestroyDebugUtilsMessengerEXT",
    "vkCmdBeginDebugUtilsLabelEXT",
    "vkCmdEndDebugUtilsLabelEXT",
    // Present only when the loader offered `VK_KHR_surface`, and (the two creators) the platform's own surface extension.
    "vkDestroySurfaceKHR",
    "vkGetPhysicalDeviceSurfaceSupportKHR",
    "vkGetPhysicalDeviceSurfaceCapabilitiesKHR",
    "vkGetPhysicalDeviceSurfaceFormatsKHR",
    "vkGetPhysicalDeviceSurfacePresentModesKHR",
    "vkCreateWin32SurfaceKHR",
    "vkCreateAndroidSurfaceKHR",
    "vkCreateXcbSurfaceKHR",
});

/// Entry points loaded for one `VkDevice`.
pub const DeviceDispatch = Dispatch(&.{
    "vkDestroyDevice",
    "vkGetDeviceQueue",
    "vkCreateSemaphore",
    "vkDestroySemaphore",
    "vkCreateFence",
    "vkDestroyFence",
    "vkResetFences",
    "vkGetFenceStatus",
    "vkWaitForFences",
    "vkQueueSubmit",
    "vkDeviceWaitIdle",
    "vkAllocateMemory",
    "vkFreeMemory",
    "vkMapMemory",
    "vkFlushMappedMemoryRanges",
    "vkInvalidateMappedMemoryRanges",
    "vkCreateBuffer",
    "vkDestroyBuffer",
    "vkGetBufferMemoryRequirements2",
    "vkBindBufferMemory2",
    "vkCreateImage",
    "vkDestroyImage",
    "vkGetImageMemoryRequirements2",
    "vkBindImageMemory2",
    "vkCreateImageView",
    "vkDestroyImageView",
    "vkCreateCommandPool",
    "vkDestroyCommandPool",
    "vkAllocateCommandBuffers",
    "vkResetCommandBuffer",
    "vkBeginCommandBuffer",
    "vkEndCommandBuffer",
    "vkCmdCopyBuffer",
    "vkCmdFillBuffer",
    "vkCmdCopyBufferToImage",
    "vkCmdCopyImageToBuffer",
    "vkCmdCopyImage",
    "vkCmdClearColorImage",
    "vkCmdClearDepthStencilImage",
    "vkCreateRenderPass",
    "vkDestroyRenderPass",
    "vkCreateFramebuffer",
    "vkDestroyFramebuffer",
    "vkCmdBeginRenderPass",
    "vkCmdEndRenderPass",
    "vkCmdPipelineBarrier",
    "vkQueueWaitIdle",
    "vkCreateShaderModule",
    "vkDestroyShaderModule",
    "vkCreateDescriptorSetLayout",
    "vkDestroyDescriptorSetLayout",
    "vkCreatePipelineLayout",
    "vkDestroyPipelineLayout",
    "vkCreateDescriptorPool",
    "vkDestroyDescriptorPool",
    "vkAllocateDescriptorSets",
    "vkFreeDescriptorSets",
    "vkUpdateDescriptorSets",
    "vkCreateComputePipelines",
    "vkDestroyPipeline",
    "vkCmdBindPipeline",
    "vkCmdBindDescriptorSets",
    "vkCmdPushConstants",
    "vkCmdDispatch",
    "vkCmdDispatchIndirect",
    "vkCreateGraphicsPipelines",
    "vkCreatePipelineCache",
    "vkDestroyPipelineCache",
    "vkGetPipelineCacheData",
    "vkCreateSampler",
    "vkDestroySampler",
    "vkCmdBindVertexBuffers",
    "vkCmdBindIndexBuffer",
    "vkCmdSetViewport",
    "vkCmdSetScissor",
    "vkCmdSetStencilReference",
    "vkCmdDraw",
    "vkCmdDrawIndexed",
    "vkCmdDrawIndirect",
    "vkCmdDrawIndexedIndirect",
    "vkCreateQueryPool",
    "vkDestroyQueryPool",
    "vkCmdResetQueryPool",
    "vkCmdBeginQuery",
    "vkCmdEndQuery",
    "vkCmdWriteTimestamp",
    "vkCmdCopyQueryPoolResults",
}, &.{
    // Vulkan 1.2's, which the timeline semaphore needs, and 1.3's dynamic rendering and synchronization2 (a device on the 1.1
    // path does without them).
    "vkGetSemaphoreCounterValue",
    "vkWaitSemaphores",
    "vkCmdBeginRendering",
    "vkCmdEndRendering",
    "vkCmdPipelineBarrier2",
    "vkQueueSubmit2",
    "vkCmdDrawIndirectCount",
    "vkCmdDrawIndexedIndirectCount",
    "vkCmdWriteTimestamp2",
    // Present only when the device was created with `VK_KHR_swapchain`.
    "vkCreateSwapchainKHR",
    "vkDestroySwapchainKHR",
    "vkGetSwapchainImagesKHR",
    "vkAcquireNextImageKHR",
    "vkQueuePresentKHR",
});

/// The base entry points.
pub const BaseFns = BaseDispatch.Table;
/// The per-instance entry points.
pub const InstanceFns = InstanceDispatch.Table;
/// The per-device entry points.
pub const DeviceFns = DeviceDispatch.Table;

/// Resolves names through the loader's `vkGetInstanceProcAddr`.
pub const InstanceGetter = struct {
    gipa: *const fn (c.VkInstance, [*c]const u8) callconv(.c) c.PFN_vkVoidFunction,

    /// `vkGetInstanceProcAddr(instance, name)`; a null `instance` asks for the loader's own functions.
    pub fn get(self: InstanceGetter, instance: c.VkInstance, name: [*:0]const u8) c.PFN_vkVoidFunction {
        return self.gipa(instance, name);
    }
};

/// Resolves names through an instance's `vkGetDeviceProcAddr`.
pub const DeviceGetter = struct {
    gdpa: *const fn (c.VkDevice, [*c]const u8) callconv(.c) c.PFN_vkVoidFunction,

    /// `vkGetDeviceProcAddr(device, name)`.
    pub fn get(self: DeviceGetter, device: c.VkDevice, name: [*:0]const u8) c.PFN_vkVoidFunction {
        return self.gdpa(device, name);
    }
};

// ---------------------------------------------------------------- loader

const is_windows = builtin.target.os.tag == .windows;

/// The loader library's file name on this target.
pub const library_name: [:0]const u8 = if (is_windows) "vulkan-1.dll" else if (builtin.target.abi.isAndroid()) "libvulkan.so" else "libvulkan.so.1";

const win = struct {
    extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(module: *anyopaque) callconv(.winapi) c_int;
};

fn openLibrary(comptime name: [:0]const u8) ?*anyopaque {
    if (is_windows) return win.LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral(name));
    return std.c.dlopen(name, .{ .NOW = true });
}

fn symbol(lib: *anyopaque, name: [*:0]const u8) ?*anyopaque {
    if (is_windows) return win.GetProcAddress(lib, name);
    return std.c.dlsym(lib, name);
}

fn closeLibrary(lib: *anyopaque) void {
    if (is_windows) _ = win.FreeLibrary(lib) else _ = std.c.dlclose(lib);
}

/// `vkGetInstanceProcAddr`, the loader's one entry point.
pub const GetInstanceProcAddr = *const fn (c.VkInstance, [*c]const u8) callconv(.c) c.PFN_vkVoidFunction;

const Loader = struct {
    mutex: object.Mutex = .{},
    refs: u32 = 0,
    lib: ?*anyopaque = null,
    gipa: ?GetInstanceProcAddr = null,
};

var loader: Loader = .{};

/// Opens the library `name` and finds its `vkGetInstanceProcAddr`; a library without one is closed again.
fn openLoader(comptime name: [:0]const u8) error{LoaderMissing}!struct { lib: *anyopaque, gipa: GetInstanceProcAddr } {
    const lib = openLibrary(name) orelse return error.LoaderMissing;
    const gipa: ?GetInstanceProcAddr = @ptrCast(@alignCast(symbol(lib, "vkGetInstanceProcAddr")));
    return .{ .lib = lib, .gipa = gipa orelse {
        closeLibrary(lib);
        return error.LoaderMissing;
    } };
}

/// Opens the loader on the first call and counts the reference; every successful call needs a `releaseLoader`.
pub fn acquireLoader() error{LoaderMissing}!InstanceGetter {
    loader.mutex.lock();
    defer loader.mutex.unlock();
    if (loader.refs == 0) {
        const opened = try openLoader(library_name);
        loader.gipa = opened.gipa;
        loader.lib = opened.lib;
    }
    loader.refs += 1;
    return .{ .gipa = loader.gipa.? };
}

/// Drops a reference taken by `acquireLoader`; the last one closes the library.
pub fn releaseLoader() void {
    loader.mutex.lock();
    defer loader.mutex.unlock();
    std.debug.assert(loader.refs > 0);
    loader.refs -= 1;
    if (loader.refs == 0) {
        closeLibrary(loader.lib.?);
        loader.lib = null;
        loader.gipa = null;
    }
}

/// References currently held on the loader.
pub fn loaderRefs() u32 {
    loader.mutex.lock();
    defer loader.mutex.unlock();
    return loader.refs;
}

// ---------------------------------------------------------------- tests

test "makeVersion packs and unpacks" {
    const v = makeVersion(1, 3, 280);
    try std.testing.expectEqual(@as(u32, 1), versionMajor(v));
    try std.testing.expectEqual(@as(u32, 3), versionMinor(v));
    try std.testing.expectEqual(@as(u32, 280), v & 0xfff);
}

test "check maps error codes and passes the non-error ones" {
    try check(c.VK_SUCCESS);
    try check(c.VK_INCOMPLETE);
    try check(c.VK_SUBOPTIMAL_KHR);
    try std.testing.expectError(error.Timeout, check(c.VK_TIMEOUT));
    try std.testing.expectError(error.NotReady, check(c.VK_NOT_READY));
    try std.testing.expectError(error.OutOfHostMemory, check(c.VK_ERROR_OUT_OF_HOST_MEMORY));
    try std.testing.expectError(error.OutOfDeviceMemory, check(c.VK_ERROR_OUT_OF_DEVICE_MEMORY));
    try std.testing.expectError(error.DeviceLost, check(c.VK_ERROR_DEVICE_LOST));
    try std.testing.expectError(error.SurfaceLost, check(c.VK_ERROR_SURFACE_LOST_KHR));
    try std.testing.expectError(error.OutOfDate, check(c.VK_ERROR_OUT_OF_DATE_KHR));
    try std.testing.expectError(error.PoolFull, check(c.VK_ERROR_FRAGMENTED_POOL));
    try std.testing.expectError(error.PoolFull, check(c.VK_ERROR_OUT_OF_POOL_MEMORY));
    try std.testing.expectError(error.Unknown, check(c.VK_ERROR_INITIALIZATION_FAILED));
    try std.testing.expectError(error.Unknown, check(c.VK_ERROR_UNKNOWN));
}

test "call unwraps the entry point and maps its result" {
    const S = struct {
        fn ok(_: u32) callconv(.c) c.VkResult {
            return c.VK_SUCCESS;
        }
        fn lost(_: u32) callconv(.c) c.VkResult {
            return c.VK_ERROR_DEVICE_LOST;
        }
    };
    try call(@as(?*const fn (u32) callconv(.c) c.VkResult, &S.ok), .{1});
    try std.testing.expectError(error.DeviceLost, call(@as(?*const fn (u32) callconv(.c) c.VkResult, &S.lost), .{1}));
}

const FaultFns = struct {
    var calls: u32 = 0;
    fn createBuffer(_: c.VkDevice, _: [*c]const c.VkBufferCreateInfo, _: [*c]const c.VkAllocationCallbacks, _: [*c]c.VkBuffer) callconv(.c) c.VkResult {
        calls += 1;
        return c.VK_SUCCESS;
    }
    fn present(_: c.VkQueue, _: [*c]const c.VkPresentInfoKHR) callconv(.c) c.VkResult {
        calls += 1;
        return c.VK_SUBOPTIMAL_KHR;
    }
    fn acquire(_: c.VkDevice, _: c.VkSwapchainKHR, _: u64, _: c.VkSemaphore, _: c.VkFence, _: [*c]u32) callconv(.c) c.VkResult {
        calls += 1;
        return c.VK_SUCCESS;
    }
};

test "the Vulkan functions fault injection knows are told apart by type" {
    try std.testing.expectEqual(fault.DriverOp.allocate_memory, faultOp(c.PFN_vkAllocateMemory).?);
    try std.testing.expectEqual(fault.DriverOp.create_object, faultOp(c.PFN_vkCreateBuffer).?);
    try std.testing.expectEqual(fault.DriverOp.create_object, faultOp(@typeInfo(c.PFN_vkCreateImageView).optional.child).?);
    try std.testing.expectEqual(fault.DriverOp.queue_submit, faultOp(c.PFN_vkQueueSubmit2).?);
    try std.testing.expectEqual(fault.DriverOp.queue_submit, faultOp(c.PFN_vkQueueSubmit).?);
    try std.testing.expectEqual(fault.DriverOp.acquire, faultOp(c.PFN_vkAcquireNextImageKHR).?);
    try std.testing.expectEqual(fault.DriverOp.present, faultOp(c.PFN_vkQueuePresentKHR).?);
    try std.testing.expect(faultOp(c.PFN_vkCreateSemaphore) == null);
    try std.testing.expect(faultOp(c.PFN_vkFlushMappedMemoryRanges) == null);
    try std.testing.expect(faultOp(*const fn (u32) callconv(.c) c.VkResult) == null);
}

test "an armed failDriver fails the matching call once without making it, and other calls do not count" {
    fault.reset();
    defer fault.reset();
    FaultFns.calls = 0;
    const create: c.PFN_vkCreateBuffer = &FaultFns.createBuffer;
    const acquire: c.PFN_vkAcquireNextImageKHR = &FaultFns.acquire;
    fault.failDriver(.create_object, 1);
    try call(create, .{ null, null, null, null });
    try call(acquire, .{ null, null, 0, null, null, null });
    try std.testing.expect(!fault.driverInjected());
    try std.testing.expectError(error.OutOfHostMemory, call(create, .{ null, null, null, null }));
    try std.testing.expect(fault.driverInjected());
    try std.testing.expectEqual(@as(u32, 2), FaultFns.calls);
    try call(create, .{ null, null, null, null });
    try std.testing.expectEqual(@as(u32, 3), FaultFns.calls);
    try std.testing.expectEqual(@as(u64, 3), fault.driverCalls());

    fault.failDriver(.{ .acquire = .surface_lost }, 0);
    try std.testing.expectError(error.SurfaceLost, callCode(acquire, .{ null, null, 0, null, null, null }));
    fault.failDriver(.{ .acquire = .out_of_date }, 0);
    try std.testing.expectError(error.OutOfDate, callCode(acquire, .{ null, null, 0, null, null, null }));
    try std.testing.expectEqual(@as(u32, 3), FaultFns.calls);
    fault.reset();
    try std.testing.expectEqual(@as(c.VkResult, c.VK_SUCCESS), try callCode(acquire, .{ null, null, 0, null, null, null }));
}

test "an armed present fault presents, then answers out of date" {
    fault.reset();
    defer fault.reset();
    FaultFns.calls = 0;
    const present: c.PFN_vkQueuePresentKHR = &FaultFns.present;
    fault.failDriver(.present, 0);
    try std.testing.expectError(error.OutOfDate, callCode(present, .{ null, null }));
    try std.testing.expectEqual(@as(u32, 1), FaultFns.calls);
    try std.testing.expectEqual(@as(c.VkResult, c.VK_SUBOPTIMAL_KHR), try callCode(present, .{ null, null }));
}

test "handle bits round trip through the handle types" {
    var x: u8 = 0;
    const p: c.VkBuffer = @ptrCast(&x);
    try std.testing.expectEqual(@as(u64, @intFromPtr(&x)), handleBits(p));
    try std.testing.expect(handleFrom(c.VkBuffer, handleBits(p)) == p);
    try std.testing.expectEqual(@as(u64, 0), handleBits(@as(c.VkBuffer, null)));
    try std.testing.expect(handleFrom(c.VkBuffer, 0) == null);
    try std.testing.expectEqual(@as(u64, 7), handleBits(@as(u64, 7)));
    try std.testing.expectEqual(@as(u64, 9), handleFrom(u64, 9));
}

test "platform structs match the Vulkan layouts on 64-bit targets" {
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    try std.testing.expectEqual(@as(usize, 40), @sizeOf(Win32SurfaceCreateInfo));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(Win32SurfaceCreateInfo, "hinstance"));
    try std.testing.expectEqual(@as(usize, 32), @offsetOf(Win32SurfaceCreateInfo, "hwnd"));
    try std.testing.expectEqual(@as(usize, 40), @sizeOf(XcbSurfaceCreateInfo));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(XcbSurfaceCreateInfo, "connection"));
    try std.testing.expectEqual(@as(usize, 32), @offsetOf(XcbSurfaceCreateInfo, "window"));
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(AndroidSurfaceCreateInfo));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(AndroidSurfaceCreateInfo, "window"));
}

/// A getter that knows a fixed set of names, for the table tests.
const FakeGetter = struct {
    known: []const []const u8,

    fn dummy() callconv(.c) void {}

    pub fn get(self: FakeGetter, _: ?*anyopaque, name: [*:0]const u8) c.PFN_vkVoidFunction {
        for (self.known) |k| if (std.mem.eql(u8, k, std.mem.span(name))) return &dummy;
        return null;
    }
};

test "a table loads every required name and leaves missing optional ones null" {
    const T = Dispatch(&.{ "vkDestroyInstance", "vkCreateDevice" }, &.{"vkCreateDebugUtilsMessengerEXT"});
    var missing: []const u8 = "";
    const t = try T.load(@as(?*anyopaque, null), FakeGetter{ .known = &.{ "vkDestroyInstance", "vkCreateDevice" } }, &missing);
    try std.testing.expect(t.vkDestroyInstance != null);
    try std.testing.expect(t.vkCreateDevice != null);
    const f: *const fn () callconv(.c) void = @ptrCast(t.vkCreateDevice.?);
    f(); // the fake entry point is callable
    try std.testing.expect(t.vkCreateDebugUtilsMessengerEXT == null);
}

test "a table load names the first missing required entry" {
    const T = Dispatch(&.{ "vkDestroyInstance", "vkCreateDevice" }, &.{});
    var missing: []const u8 = "";
    try std.testing.expectError(error.MissingFunction, T.load(@as(?*anyopaque, null), FakeGetter{ .known = &.{"vkDestroyInstance"} }, &missing));
    try std.testing.expectEqualStrings("vkCreateDevice", missing);
}

test "the loader is shared and refcounted" {
    const first = acquireLoader() catch return error.SkipZigTest; // no Vulkan loader on this machine
    const second = try acquireLoader();
    try std.testing.expect(first.gipa == second.gipa);
    try std.testing.expectEqual(@as(u32, 2), loaderRefs());
    releaseLoader();
    try std.testing.expectEqual(@as(u32, 1), loaderRefs());
    releaseLoader();
    try std.testing.expectEqual(@as(u32, 0), loaderRefs());
    _ = try acquireLoader(); // reopens after the last release
    releaseLoader();
}

test "a library without vkGetInstanceProcAddr is no loader" {
    // The C library is there and has no such entry; where it is not (a libc under another name) the open fails the same way.
    try std.testing.expectError(error.LoaderMissing, openLoader(if (is_windows) "kernel32.dll" else if (builtin.target.abi.isAndroid()) "libc.so" else "libc.so.6"));
    try std.testing.expectError(error.LoaderMissing, openLoader("wgz-no-such-library.so"));
}
