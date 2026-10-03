//! Root of the wasm32-freestanding compile check. Exports force wgz's GPU API to be analyzed
//! (its calls stay unresolved externs, i.e. wasm imports for the JS shim).
const gpu = @import("wgz").gpu;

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
    const module = dev.createShaderModule(.{ .wgsl = "@compute @workgroup_size(1) fn main() {}" }) catch return 0;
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
