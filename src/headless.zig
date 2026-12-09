//! Surface-less device for tests and offline rendering (native targets only).
//!
//! `Headless` owns an instance, adapter, device and queue, records uncaptured device errors, and
//! offers blocking readback helpers. On desktop Linux it asks for the fallback (software) adapter by
//! default so tests run deterministically on lavapipe; elsewhere (Android included) it takes the best real GPU.
const std = @import("std");
const builtin = @import("builtin");
const gpu = @import("gpu.zig");

comptime {
    if (gpu.is_wasm) @compileError("headless is native-only");
}

/// Whether a test asks for the software adapter by default: on desktop Linux (lavapipe), not on Android, which has none.
pub const software_default = builtin.target.os.tag == .linux and !builtin.target.abi.isAndroid();

/// The adapter a run asks for where its caller names none.
pub const Choice = struct {
    backend: gpu.BackendType = gpu.default_backend,
    software: bool = software_default,
    /// The run is the differential leg: the tests that compare two backends run, and only they (`differentialRun`).
    differential: bool = false,
    /// A leg named the backend and the kind of adapter: the run takes that adapter or fails, never another (`want`).
    leg: bool = false,

    /// What an adapter of this run must be: a leg's backend and kind, nothing by default.
    pub fn want(self: Choice) Want {
        return if (self.leg) .{ .backend = self.backend, .software = self.software } else .{};
    }
};

/// What an adapter must be, where a test leg or a caller pins it: its backend, and whether it is a software adapter.
pub const Want = struct {
    backend: ?gpu.BackendType = null,
    software: ?bool = null,
};

/// Why `info` is not the adapter `want` pins, written into `buf`; null when it is.
pub fn wrongAdapter(want: Want, info: gpu.AdapterInfo, buf: []u8) ?[]const u8 {
    if (want.backend) |b| if (b != .default and info.backend != b) return std.fmt.bufPrint(buf, "a {t} adapter, not {t}", .{ info.backend, b }) catch buf;
    if (want.software) |s| if (s != (info.adapter_type == .cpu)) return if (s) "a GPU, not a software adapter" else "a software adapter, not a GPU";
    return null;
}

/// Ends the run when `info` is not the adapter `want` pins: a leg that ran on another adapter would pass for the wrong reason.
fn expectAdapter(want: Want, info: *const gpu.AdapterInfo) void {
    var buf: [64]u8 = undefined;
    if (wrongAdapter(want, info.*, &buf)) |why| std.debug.panic("the adapter asked for is not what was given: {s} ({s})", .{ why, info.name() });
}

/// The `Choice` that `WGZ_TEST_ADAPTER`'s value names: a leg of `test-windows` (`vulkan`; `d3d12`; `warp`, D3D12's software
/// adapter; `differential`, which compares Vulkan and D3D12 on the GPU and takes the default otherwise). Unset or empty is the
/// default; anything else is null.
pub fn parseChoice(value: ?[]const u8) ?Choice {
    const v = value orelse return .{};
    if (v.len == 0) return .{};
    if (std.mem.eql(u8, v, "vulkan")) return .{ .backend = .vulkan, .software = false, .leg = true };
    if (std.mem.eql(u8, v, "d3d12")) return .{ .backend = .d3d12, .software = false, .leg = true };
    if (std.mem.eql(u8, v, "warp")) return .{ .backend = .d3d12, .software = true, .leg = true };
    if (std.mem.eql(u8, v, "differential")) return .{ .differential = true };
    return null;
}

test "parseChoice names the test-windows legs and refuses anything else" {
    try std.testing.expectEqual(Choice{}, parseChoice(null).?);
    try std.testing.expectEqual(Choice{}, parseChoice("").?);
    try std.testing.expectEqual(Choice{ .backend = .vulkan, .software = false, .leg = true }, parseChoice("vulkan").?);
    try std.testing.expectEqual(Choice{ .backend = .d3d12, .software = false, .leg = true }, parseChoice("d3d12").?);
    try std.testing.expectEqual(Choice{ .backend = .d3d12, .software = true, .leg = true }, parseChoice("warp").?);
    try std.testing.expect(parseChoice("differential").?.differential);
    try std.testing.expectEqual(@as(?Choice, null), parseChoice("lavapipe"));
}

test "an adapter of another backend, or a GPU where software was asked for or the other way round, is the wrong adapter" {
    const info = struct {
        fn of(backend: gpu.BackendType, t: gpu.AdapterType) gpu.AdapterInfo {
            return .{ .backend = backend, .adapter_type = t, .vendor_id = 0, .device_id = 0, .name_buf = undefined, .name_len = 0 };
        }
    }.of;
    var buf: [64]u8 = undefined;
    const warp: Want = .{ .backend = .d3d12, .software = true };
    try std.testing.expect(wrongAdapter(warp, info(.d3d12, .cpu), &buf) == null);
    try std.testing.expectEqualStrings("a vulkan adapter, not d3d12", wrongAdapter(warp, info(.vulkan, .cpu), &buf).?);
    try std.testing.expectEqualStrings("a GPU, not a software adapter", wrongAdapter(warp, info(.d3d12, .integrated_gpu), &buf).?);
    const gpu_leg: Want = .{ .backend = .d3d12, .software = false };
    try std.testing.expectEqualStrings("a software adapter, not a GPU", wrongAdapter(gpu_leg, info(.d3d12, .cpu), &buf).?);
    try std.testing.expect(wrongAdapter(gpu_leg, info(.d3d12, .discrete_gpu), &buf) == null);
    // What was not pinned is not checked.
    try std.testing.expect(wrongAdapter(.{}, info(.vulkan, .cpu), &buf) == null);
    try std.testing.expect(wrongAdapter(.{ .software = true }, info(.metal, .cpu), &buf) == null);
    // parseChoice pins both for a leg and neither by default.
    try std.testing.expectEqual(Want{ .backend = .d3d12, .software = true }, parseChoice("warp").?.want());
    try std.testing.expectEqual(Want{}, parseChoice(null).?.want());
    try std.testing.expectEqual(Want{}, parseChoice("differential").?.want());
}

/// The adapter this run asks for where its caller names none: `parseChoice` of `WGZ_TEST_ADAPTER`, which `test-windows` sets per
/// leg. A value it does not name panics, so a mistyped leg cannot run on the default adapter unnoticed.
pub fn choice() Choice {
    const value: ?[]const u8 = if (std.c.getenv("WGZ_TEST_ADAPTER")) |p| std.mem.span(p) else null;
    return parseChoice(value) orelse std.debug.panic("WGZ_TEST_ADAPTER={s} is not vulkan, d3d12, warp or differential", .{value.?});
}

/// Whether this run is the differential leg (`Choice.differential`).
pub fn differentialRun() bool {
    return choice().differential;
}

/// `requestAdapter`'s options for this run's adapter (`choice`).
pub fn adapterOptions() gpu.RequestAdapterOptions {
    const ch = choice();
    return .{ .backend_type = ch.backend, .force_fallback_adapter = ch.software };
}

/// This run's adapter from `instance` (`adapterOptions`); on a leg, one of another backend or kind ends the run.
pub fn requestAdapter(instance: gpu.Instance) gpu.Error!gpu.Adapter {
    const adapter = try instance.requestAdapter(adapterOptions());
    expectAdapter(choice().want(), &adapter.info());
    return adapter;
}

/// Options for `Headless.init`.
pub const Options = struct {
    /// Request the CPU fallback adapter (lavapipe on Linux, WARP on Windows). Null is this run's `choice`.
    software: ?bool = null,
    /// Backend to request. Null is this run's `choice`: `gpu.default_backend` unless `WGZ_TEST_ADAPTER` names a leg.
    backend: ?gpu.BackendType = null,
    required_features: []const gpu.Feature = &.{},
    /// Features to request only if the adapter has them (query with `has`).
    optional_features: []const gpu.Feature = &.{},
    /// An instance to use instead of a new one; `Headless` takes it over and releases it, also when `init` fails.
    instance: ?gpu.Instance = null,
    /// `DeviceOptions.pipeline_cache`: null keeps no pipeline cache.
    pipeline_cache: ?[]const u8 = null,
};

/// Errors from `Headless.init` beyond the thin API's own.
pub const InitError = gpu.Error;

instance: gpu.Instance,
adapter: gpu.Adapter,
device: gpu.Device,
queue: gpu.Queue,
info: gpu.AdapterInfo,
/// Count of uncaptured device errors since init.
error_count: usize = 0,
/// Message of the most recent uncaptured error, truncated (naga's validation reports run past 256 bytes before naming the cause).
last_error: [2048]u8 = undefined,
last_error_len: usize = 0,
/// Kind of the most recent uncaptured error (`none` if none).
last_error_type: gpu.ErrorType = .none,
/// Times the device was reported lost (at most once), and why.
lost_count: usize = 0,
lost_reason: ?gpu.LostReason = null,
/// Message of the loss, truncated.
lost_message: [256]u8 = undefined,
lost_message_len: usize = 0,
/// The features asked for, each once: no more than there are features.
enabled: [std.enums.values(gpu.Feature).len]gpu.Feature = undefined,
enabled_len: usize = 0,

const Headless = @This();

/// Initializes in place (the error callback holds a pointer to `self`, so it must not move).
pub fn init(self: *Headless, opts: Options) InitError!void {
    const run = choice();
    const software = opts.software orelse run.software;
    const backend = opts.backend orelse run.backend;
    // What the caller or the leg named is what the adapter must be; only an unpinned software default falls back to any adapter.
    const want: Want = .{
        .backend = if (opts.backend) |b| b else run.want().backend,
        .software = if (opts.software) |s| s else run.want().software,
    };
    self.error_count = 0;
    self.last_error_len = 0;
    self.last_error_type = .none;
    self.lost_count = 0;
    self.lost_reason = null;
    self.lost_message_len = 0;
    self.enabled_len = 0;
    self.instance = opts.instance orelse try gpu.Instance.init();
    errdefer self.instance.deinit();
    self.adapter = self.instance.requestAdapter(.{ .force_fallback_adapter = software, .backend_type = backend }) catch |e| switch (e) {
        error.NoAdapter => if (software and want.software == null) try self.instance.requestAdapter(.{}) else return e,
        else => return e,
    };
    errdefer self.adapter.deinit();
    self.info = self.adapter.info();
    expectAdapter(want, &self.info);

    for (opts.required_features) |f| self.addFeature(f);
    for (opts.optional_features) |f| if (self.adapter.hasFeature(f)) self.addFeature(f);

    self.device = try self.adapter.requestDevice(self.instance, .{
        .label = "wgz headless",
        .required_features = self.enabled[0..self.enabled_len],
        .on_error = onError,
        .on_error_ctx = self,
        .on_lost = onLost,
        .on_lost_ctx = self,
        .pipeline_cache = opts.pipeline_cache,
    });
    self.queue = self.device.queue();
}

fn addFeature(self: *Headless, f: gpu.Feature) void {
    if (std.mem.indexOfScalar(gpu.Feature, self.enabled[0..self.enabled_len], f) != null) return;
    self.enabled[self.enabled_len] = f;
    self.enabled_len += 1;
}

/// Releases everything.
pub fn deinit(self: *Headless) void {
    self.queue.deinit();
    self.device.deinit();
    self.adapter.deinit();
    self.instance.deinit();
}

/// Whether the device has `f`: one asked for, or one a feature asked for implies (`multi_draw_indirect_count` has
/// `multi_draw_indirect`).
pub fn has(self: *const Headless, f: gpu.Feature) bool {
    return self.device.hasFeature(f);
}

/// The last uncaptured error message ("" if none).
pub fn lastError(self: *const Headless) []const u8 {
    return self.last_error[0..self.last_error_len];
}

/// The device's loss message ("" if it was not lost).
pub fn lostMessage(self: *const Headless) []const u8 {
    return self.lost_message[0..self.lost_message_len];
}

fn onLost(reason: gpu.LostReason, message: []const u8, ctx: ?*anyopaque) void {
    const self: *Headless = @ptrCast(@alignCast(ctx.?));
    self.lost_count += 1;
    self.lost_reason = reason;
    self.lost_message_len = @min(message.len, self.lost_message.len);
    @memcpy(self.lost_message[0..self.lost_message_len], message[0..self.lost_message_len]);
}

fn onError(kind: gpu.ErrorType, message: []const u8, ctx: ?*anyopaque) void {
    const self: *Headless = @ptrCast(@alignCast(ctx.?));
    self.error_count += 1;
    self.last_error_type = kind;
    self.last_error_len = @min(message.len, self.last_error.len);
    @memcpy(self.last_error[0..self.last_error_len], message[0..self.last_error_len]);
}

/// Submits one encoder's work and waits for the GPU to finish it.
pub fn submitAndWait(self: *Headless, enc: gpu.CommandEncoder) gpu.Error!void {
    const cb = try enc.finish();
    defer cb.deinit();
    self.queue.submit(&.{cb});
    _ = self.device.poll(true);
}

/// Copies `size` bytes of `src` (which needs `copy_src`) to the CPU. Caller frees the result.
pub fn readBuffer(self: *Headless, alloc: std.mem.Allocator, src: gpu.Buffer, size: u64) ![]u8 {
    const staging = try self.device.createBuffer(.{ .size = size, .usage = .{ .map_read = true, .copy_dst = true } });
    defer staging.deinit();
    const enc = try self.device.createCommandEncoder(null);
    defer enc.deinit();
    enc.copyBufferToBuffer(src, 0, staging, 0, size);
    try self.submitAndWait(enc);
    try staging.mapBlocking(self.device, .{ .read = true }, 0, @intCast(size));
    defer staging.unmap();
    const mapped = staging.mappedRange(u8, 0, @intCast(size)) orelse return error.MapFailed;
    return alloc.dupe(u8, mapped);
}

/// Reads mip 0 of a 2D texture (which needs `copy_src`) as tightly packed rows. Caller frees the result.
pub fn readTexture(self: *Headless, alloc: std.mem.Allocator, tex: gpu.Texture) ![]u8 {
    const w = tex.width();
    const h = tex.height();
    const texel = tex.format().texelSize() orelse return error.UnsupportedFormat;
    const row = w * texel;
    const padded = gpu.alignCopyRow(row);
    const staging = try self.device.createBuffer(.{ .size = @as(u64, padded) * h, .usage = .{ .map_read = true, .copy_dst = true } });
    defer staging.deinit();
    const enc = try self.device.createCommandEncoder(null);
    defer enc.deinit();
    enc.copyTextureToBuffer(.{ .texture = tex }, staging, .{ .bytes_per_row = padded, .rows_per_image = h }, .{ .width = w, .height = h });
    try self.submitAndWait(enc);
    try staging.mapBlocking(self.device, .{ .read = true }, 0, padded * h);
    defer staging.unmap();
    const mapped = staging.mappedRange(u8, 0, padded * h) orelse return error.MapFailed;
    const out = try alloc.alloc(u8, @as(usize, row) * h);
    for (0..h) |y| @memcpy(out[y * row ..][0..row], mapped[y * padded ..][0..row]);
    return out;
}
