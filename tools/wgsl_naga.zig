//! `wgsl-naga`: naga's verdict on WGSL files, through wgpu-native (`zig build wgsl-naga -- file.wgsl...`).
//!
//! One JSON object per line on stdout: `{"file":"<path>","accept":true}`, or `"accept":false` with `"message"`, the whole
//! uncaptured-error text (naga reports synchronously inside `createShaderModule`). It runs on wgz's own wgpu-native build and
//! owns its device with an `on_error` of its own: `Headless.last_error` keeps 256 bytes, which cuts naga's messages short. The
//! device has the WGSL extensions' features and wgpu-native's binding array features where the adapter does (`oracle_features`),
//! so that naga judges `enable f16;`, `clip_distances`, `@blend_src` and a binding array as WGSL rather than refusing the
//! capability. Exit 2 when no device could be made or a file cannot be read.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;

/// Every uncaptured error message since the last reset, one per line.
const Errors = struct {
    gpa: std.mem.Allocator,
    text: std.ArrayList(u8) = .empty,

    fn onError(kind: gpu.ErrorType, message: []const u8, ctx: ?*anyopaque) void {
        _ = kind;
        const self: *Errors = @ptrCast(@alignCast(ctx.?));
        if (self.text.items.len != 0) self.text.append(self.gpa, '\n') catch return;
        self.text.appendSlice(self.gpa, message) catch return;
    }
};

/// The features whose naga capabilities the WGSL cases use: `shader-f16`, `clip-distances` and `dual-source-blending` (the
/// extensions `f16`, `clip_distances` and `dual_source_blending`), and wgpu.h's `WGPUNativeFeature_TextureBindingArray` and
/// `_SampledTextureAndStorageBufferArrayNonUniformIndexing`, for a `binding_array` of textures or samplers and its non-uniform
/// index (wgz's `binding_arrays`), and `_ShaderInt64`, `_ShaderInt64AtomicMinMax` and `_ShaderInt64AtomicAllOps`, for `i64`, `u64` and
/// their atomics (wgz's `shader_int64` and `shader_int64_atomics`).
const oracle_features = [_]gpu.c.WGPUFeatureName{ gpu.c.WGPUFeatureName_ShaderF16, gpu.c.WGPUFeatureName_ClipDistances, gpu.c.WGPUFeatureName_DualSourceBlending, 0x0003_0006, 0x0003_0007, 0x0003_0026, 0x0003_002C, 0x0003_002D };

fn errorThunk(_: [*c]const gpu.c.WGPUDevice, kind: gpu.c.WGPUErrorType, message: gpu.c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const text = if (message.data) |d| d[0..message.length] else "";
    Errors.onError(@fromBackingInt(kind), text, ud1);
}

/// A device of `adapter` with those of `oracle_features` it has, reporting errors to `errors`; null when none was made.
fn nativeDevice(instance: gpu.Instance, adapter: gpu.Adapter, errors: *Errors) ?gpu.Device {
    var feats: [oracle_features.len]gpu.c.WGPUFeatureName = undefined;
    var n: usize = 0;
    for (oracle_features) |f| if (gpu.c.wgpuAdapterHasFeature(adapter.handle, f) != 0) {
        feats[n] = f;
        n += 1;
    };
    const Slot = struct {
        device: gpu.c.WGPUDevice = null,
        done: bool = false,
        fn f(_: gpu.c.WGPURequestDeviceStatus, device: gpu.c.WGPUDevice, _: gpu.c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
            const s: *@This() = @ptrCast(@alignCast(ud1.?));
            s.device = device;
            s.done = true;
        }
    };
    var slot: Slot = .{};
    const desc: gpu.c.WGPUDeviceDescriptor = .{
        .label = .{ .data = "wgsl-naga", .length = 9 },
        .requiredFeatureCount = n,
        .requiredFeatures = &feats,
        .uncapturedErrorCallbackInfo = .{ .callback = errorThunk, .userdata1 = errors },
    };
    _ = gpu.c.wgpuAdapterRequestDevice(adapter.handle, &desc, .{ .mode = gpu.c.WGPUCallbackMode_AllowProcessEvents, .callback = Slot.f, .userdata1 = &slot });
    while (!slot.done) instance.processEvents();
    return .{ .handle = slot.device orelse return null };
}

const Verdict = struct { file: []const u8, accept: bool, message: ?[]const u8 = null };

fn emit(w: *std.Io.Writer, v: Verdict) !void {
    try w.print("{f}\n", .{std.json.fmt(v, .{ .emit_null_optional_fields = false })});
}

/// Compiles `wgsl` on `device` and reports whether it was accepted. `errors` collects what the device reported meanwhile.
fn verdict(device: gpu.Device, errors: *Errors, file: []const u8, wgsl: []const u8) Verdict {
    errors.text.clearRetainingCapacity();
    // Through the C API, not `gpu.ShaderCode`: the verdict is on runtime WGSL text, which a SPIR-V build of wgz has no field for.
    var src: gpu.c.WGPUShaderSourceWGSL = .{ .chain = .{ .next = null, .sType = gpu.c.WGPUSType_ShaderSourceWGSL }, .code = .{ .data = wgsl.ptr, .length = wgsl.len } };
    const descriptor: gpu.c.WGPUShaderModuleDescriptor = .{ .nextInChain = &src.chain };
    const module = gpu.c.wgpuDeviceCreateShaderModule(device.handle, &descriptor);
    _ = device.poll(true);
    if (module) |m| gpu.c.wgpuShaderModuleRelease(m);
    if (module != null and errors.text.items.len == 0) return .{ .file = file, .accept = true };
    return .{ .file = file, .accept = false, .message = if (errors.text.items.len != 0) errors.text.items else "createShaderModule failed" };
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const code = try run(gpa, init.io, &out.writer, argv[1..]);
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
    if (code != 0) std.process.exit(code);
}

fn run(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, files: []const [:0]const u8) !u8 {
    var errors: Errors = .{ .gpa = gpa };
    defer errors.text.deinit(gpa);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    // The software adapter where there is one, as Headless picks it, so the verdict does not depend on the GPU.
    const adapter = instance.requestAdapter(.{ .force_fallback_adapter = true }) catch try instance.requestAdapter(.{});
    defer adapter.deinit();
    const device = nativeDevice(instance, adapter, &errors) orelse return error.NoDevice;
    defer device.deinit();
    for (files) |path| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited) catch |e| {
            std.debug.print("wgsl_naga: {s}: cannot read: {s}\n", .{ path, @errorName(e) });
            return 2;
        };
        defer gpa.free(text);
        try emit(w, verdict(device, &errors, path, text));
    }
    return 0;
}

test "the oracle's device has the features of its list where the adapter does, so naga takes a binding array" {
    var errors: Errors = .{ .gpa = std.testing.allocator };
    defer errors.text.deinit(std.testing.allocator);
    var h: wgz.headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const dev = nativeDevice(h.instance, h.adapter, &errors).?;
    defer dev.deinit();
    for (oracle_features) |f| try std.testing.expectEqual(gpu.c.wgpuAdapterHasFeature(h.adapter.handle, f), gpu.c.wgpuDeviceHasFeature(dev.handle, f));
    if (gpu.c.wgpuDeviceHasFeature(dev.handle, oracle_features[4]) == 0) return error.SkipZigTest;
    const v = verdict(dev, &errors, "a.wgsl", "@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 2>;\n@group(0) @binding(2) var s: binding_array<sampler, 2>;\n@fragment fn fs(@location(0) @interpolate(flat) i: u32) -> @location(0) vec4f { return textureSample(t[i], s[i], vec2f()); }\n");
    try std.testing.expect(v.accept);
}

test "naga accepts a valid module and rejects an invalid one with its full message" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var errors: Errors = .{ .gpa = std.testing.allocator };
    defer errors.text.deinit(std.testing.allocator);
    var h: wgz.headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const dev = try h.adapter.requestDevice(h.instance, .{ .on_error = Errors.onError, .on_error_ctx = &errors });
    defer dev.deinit();
    try emit(&out.writer, verdict(dev, &errors, "ok.wgsl", "@compute @workgroup_size(1) fn main() {}"));
    try emit(&out.writer, verdict(dev, &errors, "bad.wgsl", "fn f() { let x: f32 = 1u; }"));
    try std.testing.expectStringStartsWith(out.written(), "{\"file\":\"ok.wgsl\",\"accept\":true}\n{\"file\":\"bad.wgsl\",\"accept\":false,\"message\":\"");
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "wgsl:1:") != null);
}

test "the oracle's device takes 64-bit integers and their atomics where the adapter has the features" {
    var errors: Errors = .{ .gpa = std.testing.allocator };
    defer errors.text.deinit(std.testing.allocator);
    var h: wgz.headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const dev = nativeDevice(h.instance, h.adapter, &errors).?;
    defer dev.deinit();
    const int64: gpu.c.WGPUFeatureName = 0x0003_0026;
    const atomics: gpu.c.WGPUFeatureName = 0x0003_002D;
    if (gpu.c.wgpuAdapterHasFeature(h.adapter.handle, int64) == 0) return error.SkipZigTest;
    try std.testing.expect(verdict(dev, &errors, "a.wgsl", "var<private> x: u64 = 1lu;\n@compute @workgroup_size(1) fn main() { x += 2lu; }\n").accept);
    if (gpu.c.wgpuAdapterHasFeature(h.adapter.handle, atomics) == 0) return error.SkipZigTest;
    try std.testing.expect(verdict(dev, &errors, "b.wgsl", "@group(0) @binding(0) var<storage, read_write> a: atomic<u64>;\n@compute @workgroup_size(1) fn main() { atomicAdd(&a, 1lu); }\n").accept);
}
