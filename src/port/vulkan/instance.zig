//! Vulkan's half of the instance (`docs/design/d3d12-backend.md`, "Core and backends"): the loader, `VkInstance` with the
//! extensions and validation layer it enables, the validation layer's message sink, and the enumeration of the physical devices.
//! A bring-up that fails says why instead of failing, so the core's instance answers every `requestAdapter` with it.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const events = @import("../events.zig");
const vk_adapter = @import("adapter.zig");
const vk_surface = @import("surface.zig");
const hal = @import("../hal.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const log = std.log.scoped(.vulkan);

/// Instance extensions the port enables when the loader offers them: the surfaces of each platform and debug groups.
const wanted_extensions = [_][:0]const u8{ "VK_KHR_surface", "VK_KHR_win32_surface", "VK_KHR_android_surface", "VK_KHR_xcb_surface", "VK_EXT_debug_utils" };
const validation_layer: [:0]const u8 = "VK_LAYER_KHRONOS_validation";
const debug_utils: []const u8 = "VK_EXT_debug_utils";

/// Where the Vulkan entry points come from.
pub const Source = union(enum) {
    /// The system's loader, opened at runtime.
    system,
    /// A test double.
    fake: vk.InstanceGetter,
};

/// Which surface extensions an instance was created with.
pub const SurfaceExtensions = struct {
    /// `VK_KHR_surface`: capabilities and presentation queries.
    base: bool = false,
    /// `VK_KHR_win32_surface`.
    win32: bool = false,
    /// `VK_KHR_android_surface`.
    android: bool = false,
    /// `VK_KHR_xcb_surface`.
    xcb: bool = false,
};

fn surfaceExtensions(enabled: []const [*:0]const u8) SurfaceExtensions {
    var out: SurfaceExtensions = .{};
    for (enabled) |e| {
        const name = std.mem.span(e);
        if (std.mem.eql(u8, name, "VK_KHR_surface")) out.base = true;
        if (std.mem.eql(u8, name, "VK_KHR_win32_surface")) out.win32 = true;
        if (std.mem.eql(u8, name, "VK_KHR_android_surface")) out.android = true;
        if (std.mem.eql(u8, name, "VK_KHR_xcb_surface")) out.xcb = true;
    }
    return out;
}

/// Writes the extensions of `wanted` that `offered` lists into `out` and returns them.
pub fn pickExtensions(offered: []const vc.VkExtensionProperties, comptime wanted: []const [:0]const u8, out: *[wanted.len][*:0]const u8) []const [*:0]const u8 {
    var n: usize = 0;
    inline for (wanted) |w| {
        if (vk_adapter.hasExtension(offered, w)) {
            out[n] = w.ptr;
            n += 1;
        }
    }
    return out[0..n];
}

fn hasLayer(list: []const vc.VkLayerProperties, name: []const u8) bool {
    for (list) |*l| if (std.mem.eql(u8, std.mem.sliceTo(&l.layerName, 0), name)) return true;
    return false;
}

/// Where the validation layer's messages go; tests swap it to see them.
pub var message_sink: *const fn (level: std.log.Level, msg: []const u8) void = logMessage;

fn logMessage(level: std.log.Level, msg: []const u8) void {
    switch (level) {
        // What `log.<level>` does, in one line so every level shares it.
        inline else => |l| if (comptime std.log.logEnabled(l, .vulkan)) std.options.logFn(l, .vulkan, "{s}", .{msg}),
    }
}

test {
    _ = vk; // the bindings' own tests
}

test "an extension is found among the enabled ones by name" {
    const enabled = [_][*:0]const u8{ "VK_KHR_surface", "VK_EXT_debug_utils" };
    try std.testing.expect(hasExtension(&enabled, "VK_EXT_debug_utils"));
    try std.testing.expect(!hasExtension(&enabled, "VK_KHR_win32_surface"));
    try std.testing.expect(!hasExtension(&.{}, "VK_EXT_debug_utils"));
}

test "the default message sink logs at the layer's severity" {
    // Not .err (the test runner fails a test that logs one) nor .warn (it prints); the line is the same for every level.
    logMessage(.info, "layer says hi");
    logMessage(.debug, "layer says hi");
}

/// The log level of a `VkDebugUtilsMessageSeverityFlagBitsEXT`.
pub fn messageLevel(severity: vc.VkDebugUtilsMessageSeverityFlagBitsEXT) std.log.Level {
    if (severity & vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT != 0) return .err;
    if (severity & vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT != 0) return .warn;
    if (severity & vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_INFO_BIT_EXT != 0) return .info;
    return .debug;
}

/// The validation layer's callback: passes the message to `message_sink` at its severity and never aborts the call that triggered it.
pub fn debugMessage(severity: vc.VkDebugUtilsMessageSeverityFlagBitsEXT, _: vc.VkDebugUtilsMessageTypeFlagsEXT, data: [*c]const vc.VkDebugUtilsMessengerCallbackDataEXT, _: ?*anyopaque) callconv(.c) vc.VkBool32 {
    const msg: []const u8 = if (data != null and data.*.pMessage != null) std.mem.span(data.*.pMessage) else "";
    message_sink(messageLevel(severity), msg);
    return 0;
}

/// What a bring-up gives: a running instance, or why there is none.
pub const Started = hal.Started(Instance);

fn unavailable(comptime fmt: []const u8, args: anytype) Started {
    return .{ .unavailable = .print(fmt, args) };
}

/// Opens the loader `source` names and creates the instance, with the validation layer if `want_validation` and the loader has
/// it. Allocates only temporarily, from `gpa`. A failure leaves nothing half made.
fn bringUpFrom(gpa: Allocator, source: Source, want_validation: bool) Started {
    const getter = switch (source) {
        .system => vk.acquireLoader() catch return unavailable("the Vulkan loader {s} could not be opened", .{vk.library_name}),
        .fake => |g| g,
    };
    const holds = source == .system;
    var missing: []const u8 = "";
    const state = start(gpa, getter, holds, want_validation, &missing);
    if (std.meta.activeTag(state) == .unavailable and holds) vk.releaseLoader();
    return state;
}

fn start(gpa: Allocator, getter: vk.InstanceGetter, holds_loader: bool, want_validation: bool, missing: *[]const u8) Started {
    const base = vk.BaseDispatch.load(@as(vc.VkInstance, null), getter, missing) catch return unavailable("the Vulkan loader lacks {s}", .{missing.*});
    if (base.vkEnumerateInstanceVersion == null) return unavailable("the Vulkan loader is version 1.0, 1.3 is needed", .{});
    var version: u32 = 0;
    vk.call(base.vkEnumerateInstanceVersion, .{&version}) catch |e| return unavailable("vkEnumerateInstanceVersion failed: {t}", .{e});
    if (version < vk.required_version) return unavailable("the Vulkan loader is version {d}.{d}, 1.3 is needed", .{ vk.versionMajor(version), vk.versionMinor(version) });

    var ext_count: u32 = 0;
    vk.call(base.vkEnumerateInstanceExtensionProperties, .{ null, &ext_count, null }) catch |e| return unavailable("vkEnumerateInstanceExtensionProperties failed: {t}", .{e});
    const offered = gpa.alloc(vc.VkExtensionProperties, ext_count) catch return unavailable("out of memory", .{});
    defer gpa.free(offered);
    vk.call(base.vkEnumerateInstanceExtensionProperties, .{ null, &ext_count, offered.ptr }) catch |e| return unavailable("vkEnumerateInstanceExtensionProperties failed: {t}", .{e});

    var chosen: [wanted_extensions.len][*:0]const u8 = undefined;
    const extensions = pickExtensions(offered[0..ext_count], &wanted_extensions, &chosen);

    var layers: [1][*:0]const u8 = undefined;
    var layer_count: usize = 0;
    if (want_validation) {
        var n: u32 = 0;
        vk.call(base.vkEnumerateInstanceLayerProperties, .{ &n, null }) catch {};
        if (gpa.alloc(vc.VkLayerProperties, n)) |props| {
            defer gpa.free(props);
            if (vk.call(base.vkEnumerateInstanceLayerProperties, .{ &n, props.ptr })) {
                if (hasLayer(props[0..n], validation_layer)) {
                    layers[0] = validation_layer.ptr;
                    layer_count = 1;
                }
            } else |_| {}
        } else |_| {}
    }

    const app: vc.VkApplicationInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "wgz",
        .pEngineName = "wgz",
        .apiVersion = vk.required_version,
    };
    const info: vc.VkInstanceCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
        .enabledLayerCount = @intCast(layer_count),
        .ppEnabledLayerNames = @ptrCast(&layers),
        .enabledExtensionCount = @intCast(extensions.len),
        .ppEnabledExtensionNames = @ptrCast(extensions.ptr),
    };
    var handle: vc.VkInstance = null;
    vk.call(base.vkCreateInstance, .{ &info, null, &handle }) catch |e| return unavailable("vkCreateInstance failed: {t}", .{e});

    const fns = vk.InstanceDispatch.load(handle, getter, missing) catch {
        // The destroy entry point may be the one that is missing; ask for it directly.
        if (getter.get(handle, "vkDestroyInstance")) |f| {
            const destroy: vc.PFN_vkDestroyInstance = @ptrCast(f);
            destroy.?(handle, null);
        }
        return unavailable("the Vulkan instance lacks {s}", .{missing.*});
    };
    var live: Instance = .{ .getter = getter, .handle = handle, .fns = fns, .holds_loader = holds_loader, .surfaces = surfaceExtensions(extensions), .debug_utils = hasExtension(extensions, debug_utils) };
    if (layer_count != 0) createMessenger(&live, extensions);
    return .{ .live = live };
}

/// Whether `name` is among the enabled `extensions`.
fn hasExtension(extensions: []const [*:0]const u8, name: []const u8) bool {
    for (extensions) |e| if (std.mem.eql(u8, std.mem.span(e), name)) return true;
    return false;
}

/// Routes the validation layer's messages to `std.log` (needs `VK_EXT_debug_utils`).
fn createMessenger(live: *Instance, extensions: []const [*:0]const u8) void {
    const create = live.fns.vkCreateDebugUtilsMessengerEXT orelse return;
    if (!hasExtension(extensions, debug_utils)) return;
    const info: vc.VkDebugUtilsMessengerCreateInfoEXT = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
        .messageSeverity = vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
        .messageType = vc.VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT | vc.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT | vc.VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT,
        .pfnUserCallback = debugMessage,
    };
    vk.call(create, .{ live.handle, &info, null, &live.messenger }) catch |e| log.warn("no validation message sink: {t}", .{e});
}

/// A running `VkInstance`.
pub const Instance = struct {
    getter: vk.InstanceGetter,
    handle: vc.VkInstance,
    fns: vk.InstanceFns,
    messenger: vc.VkDebugUtilsMessengerEXT = null,
    /// Whether `VK_EXT_debug_utils` was enabled, so that the label commands of `fns` may be called.
    debug_utils: bool = false,
    /// Whether `Source.system` took a reference on the loader.
    holds_loader: bool,
    /// The surface extensions that were enabled.
    surfaces: SurfaceExtensions = .{},

    /// `bringUpFrom`, as the instance type's.
    pub const bringUp = bringUpFrom;

    /// Destroys the messenger and the instance, and drops the loader reference.
    pub fn destroy(self: *Instance) void {
        if (self.messenger != null) self.fns.vkDestroyDebugUtilsMessengerEXT.?(self.handle, self.messenger, null);
        self.fns.vkDestroyInstance.?(self.handle, null);
        if (self.holds_loader) vk.releaseLoader();
    }

    /// The physical devices, each read into an adapter that points at this instance and appended to `list` as the `vulkan` field
    /// of an `Item` (`hal.Adapter`), growing it from `gpa`.
    pub fn enumerate(self: *const Instance, gpa: Allocator, comptime Item: type, list: *std.ArrayList(Item)) (vk.Error || Allocator.Error)!void {
        var count: u32 = 0;
        try vk.call(self.fns.vkEnumeratePhysicalDevices, .{ self.handle, &count, null });
        const handles = try gpa.alloc(vc.VkPhysicalDevice, count);
        defer gpa.free(handles);
        try vk.call(self.fns.vkEnumeratePhysicalDevices, .{ self.handle, &count, handles.ptr });
        if (count != handles.len) return error.Unknown; // a device appeared or went between the two calls
        try list.ensureUnusedCapacity(gpa, count);
        for (handles) |h| list.appendAssumeCapacity(.{ .vulkan = .{ .instance = self, .physical = h, .desc = try vk_adapter.describe(gpa, &self.fns, h) } });
    }

    /// The surface of the window `desc`'s chain names (`vk_surface.createTarget`).
    pub fn createSurface(self: *const Instance, desc: ?*const c.WGPUSurfaceDescriptor) ?vk_surface.Target {
        return vk_surface.createTarget(self, desc);
    }

    /// Destroys a surface no swapchain is left on.
    pub fn destroySurface(self: *const Instance, target: vk_surface.Target) void {
        vk_surface.destroyTarget(self, target);
    }
};
