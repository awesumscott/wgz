//! The Vulkan 1.1 path's render pass and framebuffer objects (`render_pass.zig`, `docs/design/android.md`, G2) through the
//! exported `wgpu*` functions against `fake_vk.zig`: the cache's hits, a framebuffer going with its view, a view released while its
//! pass runs, pipelines made against a compatible pass, and a pass whose objects cannot be made. Every other pass test runs on this
//! path too under `WGZ_VK_FORCE_1_1=1`; `trace_tests.zig` compares the passes the two paths begin.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("../driver_tests.zig");
const bt = @import("../buffer_tests.zig");
const tt = @import("../texture_tests.zig");
const ct = @import("../compute_tests.zig");
const rt = @import("../render_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

/// A rig on the 1.1 path.
fn initFallback(rig: *Rig, cfg: fake.Config) !void {
    dt.usePath(true);
    try rig.init(cfg);
    try t.expect(rig.device.hal.vulkan.takes(.render_passes));
}

/// Records an empty pass over `view` that loads it with `load` and stores it.
fn record(enc: c.WGPUCommandEncoder, view: c.WGPUTextureView, load: c.WGPULoadOp) void {
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = load, .storeOp = c.WGPUStoreOp_Store };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const p = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(p);
    port.wgpuRenderPassEncoderRelease(p);
}

/// Submits an empty pass over `view`.
fn pass(rig: *Rig, view: c.WGPUTextureView, load: c.WGPULoadOp) !void {
    const enc = rig.encoder();
    record(enc, view, load);
    try t.expect(tt.submit(rig, enc));
}

test "a render pass and a framebuffer are made once for passes that agree, a pipeline is made against a compatible pass, and a framebuffer goes with its view" {
    var rig: Rig = undefined;
    try initFallback(&rig, .{});
    defer dt.usePath(null);
    const a = tt.simple(&rig, 4, 4, tt.rgba8, tt.attachment);
    const b = tt.simple(&rig, 4, 4, tt.rgba8, tt.attachment);
    const av = tt.viewOf(a);
    const bv = tt.viewOf(b);

    try pass(&rig, av, c.WGPULoadOp_Clear);
    try pass(&rig, av, c.WGPULoadOp_Clear); // a hit for both
    try t.expectEqual(@as(u32, 1), fake.seen.render_pass_creates);
    try t.expectEqual(@as(u32, 1), fake.seen.framebuffer_creates);
    try pass(&rig, av, c.WGPULoadOp_Load); // other ops: another pass, the same framebuffer
    try t.expectEqual(@as(u32, 2), fake.seen.render_pass_creates);
    try t.expectEqual(@as(u32, 1), fake.seen.framebuffer_creates);
    try pass(&rig, bv, c.WGPULoadOp_Load); // another view: the same pass, another framebuffer
    try t.expectEqual(@as(u32, 2), fake.seen.render_pass_creates);
    try t.expectEqual(@as(i32, 2), fake.seen.live_framebuffers);
    try t.expectEqual(@as(u32, 4), fake.seen.render_pass_begins);
    try t.expectEqual(@as(u32, 0), fake.seen.rendering_begins);

    // A pipeline of one rgba8 target is made against the pass that loads and stores one, already made.
    const mod = rt.moduleOf(&rig, &rt.tri_entries);
    var d: rt.Desc = undefined;
    d.init(mod, null);
    const pipe = rt.pipelineOf(&rig, &d);
    try t.expect(pipe != null);
    try t.expectEqual(@as(u32, 2), fake.seen.render_pass_creates);
    // Two targets need a pass of their own.
    d.fragment.targetCount = 2;
    const pipe2 = rt.pipelineOf(&rig, &d);
    try t.expect(pipe2 != null);
    try t.expectEqual(@as(u32, 3), fake.seen.render_pass_creates);
    port.wgpuRenderPipelineRelease(pipe2);
    port.wgpuRenderPipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);

    // Releasing a view destroys its framebuffer, once the submissions that used it are retired; the other stays.
    port.wgpuTextureViewRelease(av);
    tt.poll(&rig);
    try t.expectEqual(@as(i32, 1), fake.seen.live_framebuffers);
    try t.expectEqual(@as(i32, 3), fake.seen.live_render_passes);
    port.wgpuTextureViewRelease(bv);
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(b);
    try t.expectEqual(@as(i32, 0), fake.seen.live_framebuffers);
    try rig.deinit(); // the render passes go with the device
}

test "a view released while its pass runs keeps its framebuffer until the GPU is done with it" {
    var rig: Rig = undefined;
    try initFallback(&rig, .{ .auto_complete = false });
    defer dt.usePath(null);
    const tex = tt.simple(&rig, 4, 4, tt.rgba8, tt.attachment);
    const v = tt.viewOf(tex);
    try pass(&rig, v, c.WGPULoadOp_Clear);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try t.expectEqual(@as(i32, 1), fake.seen.live_framebuffers);
    try t.expectEqual(@as(i32, 1), fake.seen.live_views);
    fake.config.counter_value = fake.seen.last_signal;
    tt.poll(&rig);
    try t.expectEqual(@as(i32, 0), fake.seen.live_framebuffers);
    try t.expectEqual(@as(i32, 0), fake.seen.live_views);
    try rig.deinit(); // and the fake saw no destroy of an in-flight framebuffer or view
}

test "a render pass or framebuffer that cannot be made loses the device at the submission, with none of the pass's draws recorded" {
    const results = [_]struct { pass: vc.VkResult = vc.VK_SUCCESS, framebuffer: vc.VkResult = vc.VK_SUCCESS }{
        .{ .framebuffer = vc.VK_ERROR_OUT_OF_HOST_MEMORY },
        .{ .pass = vc.VK_ERROR_OUT_OF_DEVICE_MEMORY },
    };
    for (results) |r| {
        var rig: Rig = undefined;
        try initFallback(&rig, .{});
        defer dt.usePath(null);
        const mod = rt.moduleOf(&rig, &rt.tri_entries);
        var d: rt.Desc = undefined;
        d.init(mod, null);
        const pipe = rt.pipelineOf(&rig, &d);
        const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
        const uniform = rig.buffer(ct.uniform_usage, 64);
        const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, uniform, 0, ct.whole)});
        const vertices = rig.buffer(c.WGPUBufferUsage_Vertex, 64);
        const indices = rig.buffer(c.WGPUBufferUsage_Index, 64);
        const tex = tt.simple(&rig, 4, 4, tt.rgba8, tt.attachment);
        const v = tt.viewOf(tex);

        fake.config.create_framebuffer = r.framebuffer;
        fake.config.create_render_pass = r.pass;
        const passes = fake.seen.render_pass_creates;
        const enc = rig.encoder();
        // The second pass, of other ops, would need a render pass of its own: after the first failure it makes nothing.
        for ([_]c.WGPUStoreOp{ c.WGPUStoreOp_Discard, c.WGPUStoreOp_Store }) |store| {
            const att: c.WGPURenderPassColorAttachment = .{ .view = v, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = store };
            const p = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att });
            port.wgpuRenderPassEncoderSetPipeline(p, pipe);
            port.wgpuRenderPassEncoderSetBindGroup(p, 0, group, 0, null);
            port.wgpuRenderPassEncoderSetVertexBuffer(p, 0, vertices, 0, ct.whole);
            port.wgpuRenderPassEncoderSetIndexBuffer(p, indices, c.WGPUIndexFormat_Uint16, 0, ct.whole);
            port.wgpuRenderPassEncoderDraw(p, 3, 1, 0, 0);
            port.wgpuRenderPassEncoderDrawIndexed(p, 3, 1, 0, 0, 0);
            port.wgpuRenderPassEncoderEnd(p);
            port.wgpuRenderPassEncoderRelease(p);
        }
        try t.expect(tt.submit(&rig, enc));
        try t.expect(rig.device.isLost());
        try t.expectEqual(passes + @intFromBool(r.pass == vc.VK_SUCCESS), fake.seen.render_pass_creates);
        try t.expectEqual(@as(u32, 0), fake.seen.framebuffer_creates);
        try t.expectEqual(@as(u32, 0), fake.seen.draw_calls);
        try t.expectEqual(@as(u32, 0), fake.seen.render_pass_begins);
        try t.expectEqual(@as(u32, 0), gpu.log.draws);
        rig.pump();
        try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
        fake.config.create_framebuffer = vc.VK_SUCCESS;
        fake.config.create_render_pass = vc.VK_SUCCESS;

        port.wgpuTextureViewRelease(v);
        port.wgpuTextureRelease(tex);
        port.wgpuBufferRelease(vertices);
        port.wgpuBufferRelease(indices);
        port.wgpuBindGroupRelease(group);
        port.wgpuBufferRelease(uniform);
        port.wgpuBindGroupLayoutRelease(bgl);
        port.wgpuRenderPipelineRelease(pipe);
        port.wgpuShaderModuleRelease(mod);
        try rig.deinit();
    }
}
