//! Root of the `web-coverage` wasm: references every non-generic function of every `gpu` handle
//! type (except the native-only blocking helpers) plus the web host, so the resulting wasm
//! imports every `wgpu*` function wgz can call. `tools/check_imports.zig` compares that list with the
//! shim, which proves the shim covers the whole API surface. The module is only ever compiled, never run.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;
const web = wgz.web;

/// gpu.zig logs through std.log, whose default sink does not build for freestanding wasm.
pub const std_options = web.std_options;
pub const panic = web.panic;

const native_only = [_][]const u8{ "poll", "mapBlocking", "requestAdapter", "requestDevice" };

fn skip(name: []const u8) bool {
    for (native_only) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

export fn wgz_coverage() void {
    @setEvalBranchQuota(100_000);
    inline for (@typeInfo(gpu).@"struct".decl_names) |d| {
        if (comptime std.mem.eql(u8, d, "c")) continue; // raw translated header
        const T = @field(gpu, d);
        if (@TypeOf(T) != type) continue;
        if (@typeInfo(T) != .@"struct" or !@hasField(T, "handle")) continue; // handle wrappers only
        inline for (@typeInfo(T).@"struct".decl_names) |m| {
            if (comptime !skip(m)) {
                const f = @field(T, m);
                const F = @TypeOf(f);
                if (@typeInfo(F) == .@"fn" and !@typeInfo(F).@"fn".is_generic) std.mem.doNotOptimizeAway(&f);
            }
        }
    }
    // Input path: the text-input import's arity is checked against the shim.
    web.setTextInput(true, .{});
    // Surface path.
    const s: web.CanvasSurface = .{ .handle = @ptrFromInt(1) };
    const dev: gpu.Device = .{ .handle = @ptrFromInt(1) };
    const ad: gpu.Adapter = .{ .handle = @ptrFromInt(1) };
    std.mem.doNotOptimizeAway(s.preferredFormat(ad));
    s.configure(dev, .bgra8_unorm, 1, 1);
    if (s.currentTexture()) |t| t.deinit();
    s.present();
    s.deinit();
    // Generic functions cannot be referenced by address; instantiate them.
    const buf: gpu.Buffer = .{ .handle = @ptrFromInt(1) };
    std.mem.doNotOptimizeAway(buf.mappedRange(u8, 0, 0));
    std.mem.doNotOptimizeAway(buf.mappedRangeMut(u8, 0, 0));
    // MSAA descriptor fields (sample counts, resolve target) are marshalled by the same imports; keep them compiling.
    const msaa_color = gpu.RenderPassColorAttachment{ .view = null, .resolve_target = null, .load_op = .clear, .store_op = .discard };
    const msaa_tex: gpu.TextureDescriptor = .{ .size = .{ .width = 1, .height = 1 }, .format = .depth32_float, .usage = .{ .render_attachment = true }, .sample_count = 4 };
    const msaa_pipe: gpu.RenderPipelineDescriptor = .{
        .vertex = .{ .module = .{ .handle = @ptrFromInt(1) } },
        .depth_stencil = .{ .format = .depth24_plus_stencil8, .depth_write_enabled = true, .depth_compare = .greater, .stencil_front = .{ .compare = .equal, .pass_op = .increment_clamp } },
        .sample_count = 4,
    };
    const msaa_depth: gpu.RenderPassDescriptor = .{ .color_attachments = &.{}, .depth_stencil = .{ .view = .{ .handle = @ptrFromInt(1) }, .stencil_load_op = .clear, .stencil_store_op = .store } };
    std.mem.doNotOptimizeAway(&msaa_color);
    std.mem.doNotOptimizeAway(&msaa_tex);
    std.mem.doNotOptimizeAway(&msaa_pipe);
    std.mem.doNotOptimizeAway(&msaa_depth);
    // Adapter-level calls that are only reachable through the callback imports in native code.
    std.mem.doNotOptimizeAway(ad.info());
    std.mem.doNotOptimizeAway(ad.limits());
}
