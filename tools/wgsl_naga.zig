//! `wgsl-naga`: naga's verdict on WGSL files, through wgpu-native (`zig build wgsl-naga -- file.wgsl...`).
//!
//! One JSON object per line on stdout: `{"file":"<path>","accept":true}`, or `"accept":false` with `"message"`, the whole
//! uncaptured-error text (naga reports synchronously inside `createShaderModule`). It runs on wgz's own wgpu-native build and
//! owns its device with an `on_error` of its own: `Headless.last_error` keeps 256 bytes, which cuts naga's messages short.
//! Exit 2 when no device could be made or a file cannot be read.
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
    const device = try adapter.requestDevice(instance, .{ .label = "wgsl-naga", .on_error = Errors.onError, .on_error_ctx = &errors });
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
