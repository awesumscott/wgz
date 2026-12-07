//! Root of the wasm32-freestanding compile check. Exports force wgz's GPU API to be analyzed
//! (its calls stay unresolved externs, i.e. wasm imports for the JS shim).
const gpu = @import("wgz").gpu;

comptime {
    // The browser implements webgpu.h here, whatever `-Dgpu-impl` says.
    if (gpu.impl != .browser) @compileError("a wasm build reports gpu.impl == .browser");
}

export fn wgz_smoke() u32 {
    const inst = gpu.Instance.init() catch return 0;
    defer inst.deinit();
    return 1;
}

/// Exercises the resource/encoding surface so it is compiled for wasm too.
export fn wgz_smoke_device(handle: ?*anyopaque) u32 {
    const dev: gpu.Device = .{ .handle = @ptrCast(handle.?) };
    const q = dev.queue();
    defer q.deinit();
    const buf = dev.createBuffer(.{ .size = 64, .usage = .{ .storage = true, .copy_dst = true } }) catch return 0;
    defer buf.deinit();
    const tex = dev.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .r32_float, .usage = .{ .storage_binding = true, .copy_src = true } }) catch return 0;
    defer tex.deinit();
    const module = dev.createShaderModule(.{ .code = .{ .wgsl = "@compute @workgroup_size(1) fn main() {}" } }) catch return 0;
    defer module.deinit();
    const pipe = dev.createComputePipeline(.{ .module = module, .entry_point = "main" }) catch return 0;
    defer pipe.deinit();
    const enc = dev.createCommandEncoder(null) catch return 0;
    defer enc.deinit();
    const pass = enc.beginComputePass(null) catch return 0;
    pass.setPipeline(pipe);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    const cb = enc.finish() catch return 0;
    defer cb.deinit();
    q.submit(&.{cb});
    return 1;
}

/// A branch on a native feature is not analysed in a web build: `hasFeature` is comptime false there, so the shader variant the
/// branch names need not exist (a web build's `ShaderCode` has no `spirv`; never called).
export fn wgz_smoke_native_branch(handle: ?*anyopaque) u32 {
    const dev: gpu.Device = .{ .handle = @ptrCast(handle.?) };
    if (dev.hasFeature(.binding_arrays)) {
        const variant: gpu.ShaderCode = .{ .spirv = native_variants.binding_array_tiles };
        const module = dev.createShaderModule(.{ .code = variant }) catch return 0;
        module.deinit();
    }
    return @intFromBool(dev.features().count() < gpu.FeatureSet.len);
}

/// A shader set with no native variant, as a web build's is.
const native_variants = struct {};

/// Compiles the cross-thread queue on the single-threaded wasm path (regression guard: it once failed to build there; never called).
export fn wgz_smoke_queue() u32 {
    const sync = @import("wgz").sync;
    var waker: sync.Waker = .{};
    var q: sync.BoundedQueue(u32, 2) = .{ .waker = &waker };
    if (!q.push(1) or !q.push(2) or q.push(3)) return 0;
    if (q.dropped() != 1 or q.len() != 2 or !waker.waitMs(0)) return 0;
    var out: [2]u32 = undefined;
    if (q.pop() != 1 or q.drain(&out) != 1 or out[0] != 2) return 0;
    return 1;
}
