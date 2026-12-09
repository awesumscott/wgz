//! Indirect draws and dispatches (native-features.md, N6) through the exported `wgpu*` functions against `fake_vk.zig`: what the
//! encoder checks of the buffer and the pass, the indirect read in the pass's scope (the fake's hazard model), the plain draw the
//! driver reads from the caller's buffer, and the pre-pass every other call goes through: the copy into the device's scratch, the
//! port's own compute pipeline with the job in its immediates, and the call reading the scratch. The fake runs no shader, so what
//! the pre-pass computes is checked on real devices (`gpu_tests.zig`, `d3d12/compute_tests.zig`, `d3d12/render_tests.zig`).
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const ct = @import("compute_tests.zig");
const rt = @import("render_tests.zig");
const tt = @import("texture_tests.zig");
const adapter_mod = @import("../adapter.zig");
const indirect = @import("../indirect.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

const first_instance = [_]c.WGPUFeatureName{@backingInt(adapter_mod.Feature.indirect_first_instance)};
const indirect_usage = c.WGPUBufferUsage_Indirect | c.WGPUBufferUsage_CopyDst;
const whole = ct.whole;

/// A vertex stage reading `vec2<f32>` at location 0 and a fragment stage writing location 0: no groups.
const position_in = [_]abi.WgzIo{rt.io(0, .f32, 2, .perspective)};
const varying = [_]abi.WgzIo{rt.io(0, .f32, 4, .perspective)};
const draw_entries = [_]abi.WgzEntryPoint{
    rt.stage("vs", c.WGPUShaderStage_Vertex, &.{}, &position_in, &varying),
    rt.stage("fs", c.WGPUShaderStage_Fragment, &.{}, &varying, &varying),
};

/// A pipeline of `draw_entries`, one vertex buffer and an 8 by 4 target, and the pass that draws into it.
const Scene = struct {
    rig: *Rig,
    mod: c.WGPUShaderModule,
    pipe: c.WGPURenderPipeline,
    vertices: c.WGPUBuffer,
    indices: c.WGPUBuffer,
    tex: c.WGPUTexture,
    view: c.WGPUTextureView,

    fn init(rig: *Rig) Scene {
        const mod = rt.moduleOf(rig, &draw_entries);
        var d: rt.Desc = undefined;
        d.init(mod, null);
        const tex = tt.simple(rig, 8, 4, tt.rgba8, tt.attachment);
        return .{
            .rig = rig,
            .mod = mod,
            .pipe = rt.pipelineOf(rig, &d),
            .vertices = rig.buffer(c.WGPUBufferUsage_Vertex, 64),
            .indices = rig.buffer(c.WGPUBufferUsage_Index, 64),
            .tex = tex,
            .view = tt.viewOf(tex),
        };
    }

    fn deinit(self: Scene) void {
        port.wgpuTextureViewRelease(self.view);
        port.wgpuTextureRelease(self.tex);
        port.wgpuBufferRelease(self.indices);
        port.wgpuBufferRelease(self.vertices);
        port.wgpuRenderPipelineRelease(self.pipe);
        port.wgpuShaderModuleRelease(self.mod);
    }

    /// A pass over the target with the pipeline and the vertex buffer set (and the index buffer, with `indexed`).
    fn begin(self: Scene, enc: c.WGPUCommandEncoder, indexed: bool) c.WGPURenderPassEncoder {
        const att: c.WGPURenderPassColorAttachment = .{ .view = self.view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
        const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att });
        port.wgpuRenderPassEncoderSetPipeline(pass, self.pipe);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, self.vertices, 0, whole);
        if (indexed) port.wgpuRenderPassEncoderSetIndexBuffer(pass, self.indices, c.WGPUIndexFormat_Uint16, 0, 12);
        return pass;
    }
};

fn endPass(pass: c.WGPURenderPassEncoder) void {
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
}

/// A buffer of `usage` holding `words`, written through the queue.
fn argsBuffer(rig: *Rig, usage: u64, words: []const u32) c.WGPUBuffer {
    const b = rig.buffer(usage, @max(words.len * 4, 4));
    rig.write(b, 0, std.mem.sliceAsBytes(words));
    return b;
}

fn expectContains(got: []const u8, text: []const u8) !void {
    if (std.mem.indexOf(u8, got, text) == null) {
        std.debug.print("wanted an error with \"{s}\", got \"{s}\"\n", .{ text, got });
        return error.TestExpectedError;
    }
}

/// The finish error of one pass of `s` making one indirect draw (`indexed` or not) from `buf` at `offset`.
fn drawError(s: Scene, buf: c.WGPUBuffer, offset: u64, indexed: bool, with_index: bool) []const u8 {
    const enc = s.rig.encoder();
    const pass = s.begin(enc, with_index);
    if (indexed) port.wgpuRenderPassEncoderDrawIndexedIndirect(pass, buf, offset) else port.wgpuRenderPassEncoderDrawIndirect(pass, buf, offset);
    endPass(pass);
    return rt.finishError(s.rig, enc);
}

/// The last `Params` the pre-pass pushed.
fn lastJob() indirect.Params {
    return std.mem.bytesToValue(indirect.Params, fake.seen.last_push.bytes[0..@sizeOf(indirect.Params)]);
}

// ---------------------------------------------------------------- the encoder's checks

test "an indirect draw's buffer needs the INDIRECT usage, an offset on 4 bytes and its record inside it, and to be alive" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 0, 0 });
    const no_usage = rig.buffer(c.WGPUBufferUsage_CopyDst | c.WGPUBufferUsage_Storage, 32);
    try t.expectEqualStrings("", drawError(s, args, 8, false, false));
    try expectContains(drawError(s, args, 2, false, false), "wgpuRenderPassEncoderDrawIndirect: the indirect offset 2 is not a multiple of 4");
    try expectContains(drawError(s, args, 12, false, false), "the 16 bytes of arguments at offset 12 run past the indirect buffer's 24 bytes");
    try expectContains(drawError(s, args, 8, true, true), "wgpuRenderPassEncoderDrawIndexedIndirect: the 20 bytes of arguments at offset 8 run past");
    // The usage is validation's; the state, alignment and bounds are kept in every build.
    if (errors_mod.validation) try expectContains(drawError(s, no_usage, 0, false, false), "the indirect buffer lacks the INDIRECT usage");
    port.wgpuBufferDestroy(no_usage);
    try expectContains(drawError(s, no_usage, 0, false, false), "the indirect buffer: the buffer was destroyed");
    port.wgpuBufferRelease(no_usage);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "an indirect draw needs what a draw needs: a pipeline, the vertex buffers it reads, and for an indexed one an index buffer" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 0 });
    try expectContains(drawError(s, args, 0, true, false), "wgpuRenderPassEncoderDrawIndexedIndirect: no index buffer is set");
    const enc = rig.encoder();
    const att: c.WGPURenderPassColorAttachment = .{ .view = s.view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    var pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att });
    port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
    endPass(pass);
    try expectContains(rt.finishError(&rig, enc), "wgpuRenderPassEncoderDrawIndirect: no pipeline is set");
    const enc2 = rig.encoder();
    pass = port.wgpuCommandEncoderBeginRenderPass(enc2, &.{ .colorAttachmentCount = 1, .colorAttachments = &att });
    port.wgpuRenderPassEncoderSetPipeline(pass, s.pipe);
    port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
    endPass(pass);
    try expectContains(rt.finishError(&rig, enc2), "wgpuRenderPassEncoderDrawIndirect: vertex buffer 0 is not set");
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

/// A compute pipeline over one read-write storage buffer at group 0, binding 0.
fn storagePipeline(rig: *Rig) struct { mod: c.WGPUShaderModule, pipe: c.WGPUComputePipeline } {
    const resources = [_]abi.WgzResource{ct.res(0, 0, .storage_buffer, 4)};
    const entries = [_]abi.WgzEntryPoint{ct.entry("main", ct.compute, .{ 1, 1, 1 }, &resources)};
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, &entries);
    const mod = ct.module(rig, &src);
    return .{ .mod = mod, .pipe = ct.pipelineOf(rig, mod, null, "main") };
}

test "an indirect dispatch's buffer is checked as a draw's, and a group that writes it conflicts with its read" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const p = storagePipeline(&rig);
    const args = argsBuffer(&rig, indirect_usage | c.WGPUBufferUsage_Storage, &.{ 1, 1, 1, 0 });
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(p.pipe, 0);
    const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, args, 0, whole)});
    const other = rig.buffer(c.WGPUBufferUsage_Storage, 16);
    const other_group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, other, 0, whole)});
    const cases = [_]struct { group: c.WGPUBindGroup, offset: u64, err: []const u8, validation: bool = false }{
        .{ .group = other_group, .offset = 4, .err = "" },
        .{ .group = other_group, .offset = 6, .err = "wgpuComputePassEncoderDispatchWorkgroupsIndirect: the indirect offset 6 is not a multiple of 4" },
        .{ .group = other_group, .offset = 8, .err = "the 12 bytes of arguments at offset 8 run past the indirect buffer's 16 bytes" },
        .{ .group = group, .offset = 0, .err = "binding 0 of group 0 writes the indirect buffer, which the call reads", .validation = true },
    };
    for (cases) |k| {
        if (k.validation and !errors_mod.validation) continue;
        const enc = rig.encoder();
        const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
        port.wgpuComputePassEncoderSetPipeline(pass, p.pipe);
        port.wgpuComputePassEncoderSetBindGroup(pass, 0, k.group, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroupsIndirect(pass, args, k.offset);
        port.wgpuComputePassEncoderEnd(pass);
        port.wgpuComputePassEncoderRelease(pass);
        const got = rt.finishError(&rig, enc);
        if (k.err.len == 0) try t.expectEqualStrings("", got) else try expectContains(got, k.err);
    }
    port.wgpuBindGroupRelease(other_group);
    port.wgpuBufferRelease(other);
    port.wgpuBindGroupRelease(group);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuBufferRelease(args);
    port.wgpuComputePipelineRelease(p.pipe);
    port.wgpuShaderModuleRelease(p.mod);
    try rig.deinit();
}

test "a submission that names a destroyed indirect buffer is refused" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0 });
    const enc = rig.encoder();
    const pass = s.begin(enc, false);
    port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
    endPass(pass);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuBufferDestroy(args);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
    try expectContains(rig.lastError(), "a command uses a buffer, but the buffer was destroyed");
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

// ---------------------------------------------------------------- what reaches the driver

test "with indirect_first_instance a plain indirect draw is vkCmdDrawIndirect on the caller's buffer, after the write that filled it" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &first_instance);
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 0, 3, 2, 1, 4 });
    const enc = rig.encoder();
    const pass = s.begin(enc, false);
    port.wgpuRenderPassEncoderDrawIndirect(pass, args, 4);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    tt.poll(&rig);
    try t.expectEqual(@as(vc.VkBool32, 1), fake.seen.core_features.drawIndirectFirstInstance);
    try t.expectEqual(@as(u32, 1), fake.seen.indirect_draws);
    // No pre-pass: no dispatch, no push.
    try t.expectEqual(@as(usize, 0), gpu.log.dispatches);
    try t.expectEqual(@as(u32, 0), fake.seen.pushes);
    const d = gpu.log.draw_log[gpu.log.draws - 1].?;
    try t.expectEqual(@as(u32, 3), d.count);
    try t.expectEqual(@as(u32, 2), d.instances);
    try t.expectEqual(@as(u32, 1), d.first);
    try t.expectEqual(@as(u32, 4), d.first_instance);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "arguments a dispatch wrote earlier in the encoder are read by the indirect draw after a barrier (the fake's hazard model)" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &first_instance);
    const s: Scene = .init(&rig);
    const p = storagePipeline(&rig);
    const args = rig.buffer(indirect_usage | c.WGPUBufferUsage_Storage, 16);
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(p.pipe, 0);
    const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, args, 0, whole)});
    const enc = rig.encoder();
    const cp = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(cp, p.pipe);
    port.wgpuComputePassEncoderSetBindGroup(cp, 0, group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(cp, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(cp);
    port.wgpuComputePassEncoderRelease(cp);
    const pass = s.begin(enc, false);
    port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    tt.poll(&rig);
    try t.expectEqual(@as(u32, 1), fake.seen.indirect_draws);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBindGroupRelease(group);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuBufferRelease(args);
    port.wgpuComputePipelineRelease(p.pipe);
    port.wgpuShaderModuleRelease(p.mod);
    s.deinit();
    try rig.deinit();
}

test "without indirect_first_instance a draw goes through the pre-pass, which may refuse its first instance, and is drawn from the scratch" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 0, 0, 3, 2, 1, 4 });
    const enc = rig.encoder();
    const pass = s.begin(enc, false);
    port.wgpuRenderPassEncoderDrawIndirect(pass, args, 8);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    tt.poll(&rig);
    // The device does not enable the Vulkan feature it was not asked for.
    try t.expectEqual(@as(vc.VkBool32, 0), fake.seen.core_features.drawIndirectFirstInstance);
    try t.expectEqual(@as(usize, 1), gpu.log.dispatches);
    try t.expectEqual(@as(u32, 1), fake.seen.pushes);
    const job = lastJob();
    try t.expectEqual(indirect.Params{ .src = 0, .dst = 4, .count = 1, .stride = 4, .kind = 0, .first_instance = 0, .limit = 0, .constants = 0 }, job);
    // The fake runs no shader: the record the pre-pass writes is not known, and runs nothing.
    try t.expectEqual(@as(u32, 1), fake.seen.indirect_draws);
    try t.expectEqual(@as(usize, 0), gpu.log.draws);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "an indexed indirect draw always goes through the pre-pass, which knows the indices bound" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &first_instance);
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 0 });
    const enc = rig.encoder();
    const pass = s.begin(enc, true);
    port.wgpuRenderPassEncoderDrawIndexedIndirect(pass, args, 0);
    port.wgpuRenderPassEncoderDrawIndexedIndirect(pass, args, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    tt.poll(&rig);
    // Two jobs of one pass, each its 5 words read and 5 written: the second starts at word 10. 12 bytes of 16-bit indices are 6.
    try t.expectEqual(@as(usize, 2), gpu.log.dispatches);
    try t.expectEqual(indirect.Params{ .src = 10, .dst = 15, .count = 1, .stride = 5, .kind = 1, .first_instance = 1, .limit = 6, .constants = 0 }, lastJob());
    try t.expectEqual(@as(u32, 2), fake.seen.indirect_draws);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "an indirect dispatch goes through the pre-pass with the workgroup limit, and the pass's pipeline and group are bound again after" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const p = storagePipeline(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 2, 1, 1 });
    const out = rig.buffer(c.WGPUBufferUsage_Storage, 16);
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(p.pipe, 0);
    const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, out, 0, whole)});
    const enc = rig.encoder();
    const cp = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(cp, p.pipe);
    port.wgpuComputePassEncoderSetBindGroup(cp, 0, group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(cp, 1, 1, 1);
    port.wgpuComputePassEncoderDispatchWorkgroupsIndirect(cp, args, 0);
    port.wgpuComputePassEncoderDispatchWorkgroups(cp, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(cp);
    port.wgpuComputePassEncoderRelease(cp);
    try t.expect(tt.submit(&rig, enc));
    tt.poll(&rig);
    // The direct dispatch, the pre-pass and the direct one again, each with its own pipeline and sets bound (the fake checks
    // them); the indirect dispatch reads what the pre-pass wrote, which the fake does not know, and runs nothing.
    try t.expectEqual(@as(usize, 3), gpu.log.dispatches);
    try t.expectEqual(@as(u32, 1), fake.seen.indirect_dispatches);
    try t.expectEqual(indirect.Params{ .src = 0, .dst = 3, .count = 1, .stride = 3, .kind = 2, .first_instance = 0, .limit = 65535, .constants = 0 }, lastJob());
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBindGroupRelease(group);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuBufferRelease(out);
    port.wgpuBufferRelease(args);
    port.wgpuComputePipelineRelease(p.pipe);
    port.wgpuShaderModuleRelease(p.mod);
    try rig.deinit();
}

test "a Vulkan failure at any call of the pre-pass's first use ends cleanly and leaks nothing, and leaves no half-made pipeline or scratch" {
    var k: u32 = 0;
    while (true) : (k += 1) {
        var rig: Rig = undefined;
        try rig.init(.{});
        const p = storagePipeline(&rig);
        const args = argsBuffer(&rig, indirect_usage, &.{ 2, 1, 1 });
        const out = rig.buffer(c.WGPUBufferUsage_Storage, 16);
        const bgl = port.wgpuComputePipelineGetBindGroupLayout(p.pipe, 0);
        const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, out, 0, whole)});
        tt.poll(&rig);
        fake.config.fail_at = fake.seen.counted_calls + k; // the k-th fallible call from the pass on
        const enc = rig.encoder();
        const cp = port.wgpuCommandEncoderBeginComputePass(enc, null);
        port.wgpuComputePassEncoderSetPipeline(cp, p.pipe);
        port.wgpuComputePassEncoderSetBindGroup(cp, 0, group, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroupsIndirect(cp, args, 0);
        port.wgpuComputePassEncoderEnd(cp);
        port.wgpuComputePassEncoderRelease(cp);
        if (port.wgpuCommandEncoderFinish(enc, null)) |cb| {
            port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
            port.wgpuCommandBufferRelease(cb);
        }
        port.wgpuCommandEncoderRelease(enc);
        tt.poll(&rig);
        fake.config.fail_at = null;
        const failed = fake.seen.failed_a_call;
        const pre = &rig.device.prepass;
        if (!failed) try t.expect(pre.pipeline != null and pre.scratch != null);
        port.wgpuBindGroupRelease(group);
        port.wgpuBindGroupLayoutRelease(bgl);
        port.wgpuBufferRelease(out);
        port.wgpuBufferRelease(args);
        port.wgpuComputePipelineRelease(p.pipe);
        port.wgpuShaderModuleRelease(p.mod);
        try rig.deinit();
        if (!failed) break;
        try t.expect(k < 100);
    }
    try t.expect(k > 8);
}

test "the scratch stays within the device's storage binding, and a pass whose jobs need more is refused as out of memory" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &first_instance);
    rig.device.limits.maxStorageBufferBindingSize = 6000;
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 0 });
    for ([_]u32{ 110, 160 }) |draws| {
        const enc = rig.encoder();
        const pass = s.begin(enc, true);
        for (0..draws) |_| port.wgpuRenderPassEncoderDrawIndexedIndirect(pass, args, 0);
        endPass(pass);
        _ = tt.submit(&rig, enc);
        tt.poll(&rig);
    }
    // 110 jobs of 10 words are 4400 bytes: the scratch would double to 8 KiB, and takes the 6000 bytes the binding allows. 160
    // need 6400.
    try t.expectEqual(@as(u64, 6000), rig.device.prepass.scratch.?.buffer.size);
    try expectContains(rig.lastError(), "out of memory");
    try t.expectEqual(@as(u32, 110), fake.seen.indirect_draws);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "the scratch grows to the largest pass's jobs, and the smaller one goes once its submission is done" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &first_instance);
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 0 });
    for ([_]u32{ 1, 300, 2 }) |draws| {
        const enc = rig.encoder();
        const pass = s.begin(enc, true);
        for (0..draws) |_| port.wgpuRenderPassEncoderDrawIndexedIndirect(pass, args, 0);
        endPass(pass);
        try t.expect(tt.submit(&rig, enc));
        tt.poll(&rig);
    }
    // 300 jobs of 10 words are 12000 bytes: the 4 KiB scratch made for the first became 16 KiB, and stayed.
    try t.expectEqual(@as(u64, 16384), rig.device.prepass.scratch.?.buffer.size);
    try t.expectEqual(@as(u32, 303), fake.seen.indirect_draws);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "the Vulkan adapter reports indirect_first_instance where the device has drawIndirectFirstInstance" {
    var d: vk_adapter.Description = .{};
    try t.expect(vk_adapter.featuresFor(&d).contains(.indirect_first_instance));
    d.features.draw_indirect_first_instance = false;
    try t.expect(!vk_adapter.featuresFor(&d).contains(.indirect_first_instance));
}

test "an indirect buffer can be copied from: the pre-pass copies its records" {
    const vk_buffer = @import("buffer.zig");
    try t.expect(vk_buffer.vkUsage(c.WGPUBufferUsage_Indirect) & vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT != 0);
}

// ---------------------------------------------------------------- N7: multi-draw

const ext = @import("../ext.zig");
const errors_mod = @import("../errors.zig");
const vk_adapter = @import("adapter.zig");

const multi = [_]c.WGPUFeatureName{ @backingInt(adapter_mod.Feature.multi_draw_indirect), @backingInt(adapter_mod.Feature.indirect_first_instance) };
const multi_count = [_]c.WGPUFeatureName{ @backingInt(adapter_mod.Feature.multi_draw_indirect), @backingInt(adapter_mod.Feature.multi_draw_indirect_count), @backingInt(adapter_mod.Feature.indirect_first_instance) };

/// A rig whose device has `features`, on the Vulkan 1.3 path whatever `WGZ_VK_FORCE_1_1` says: `multi_draw_indirect_count` is a
/// Vulkan 1.2 feature, which a device on the 1.1 path does not have.
fn rigOn13(rig: *Rig, features: []const c.WGPUFeatureName) !void {
    const vk_device = @import("device.zig");
    vk_device.force_fallback = false;
    defer vk_device.force_fallback = null;
    try rig.initWith(.{}, std.heap.page_allocator, true, features);
}

/// How one pass of `multiDraw` draws: which call, from `buf` at `offset`, `max` records, and the count buffer of a `Count` form.
const Multi = struct {
    indexed: bool = false,
    buf: c.WGPUBuffer,
    offset: u64 = 0,
    max: u32,
    count: ?struct { buf: c.WGPUBuffer, offset: u64 = 0 } = null,
};

/// The finish error of one pass of `s` making the multi-draw `m` (or "" for none); a pass without one is submitted.
fn multiDraw(s: Scene, m: Multi) []const u8 {
    const enc = s.rig.encoder();
    const pass = s.begin(enc, m.indexed);
    if (m.count) |cnt| {
        if (m.indexed) ext.renderPassMultiDrawIndexedIndirectCount(pass, m.buf, m.offset, cnt.buf, cnt.offset, m.max) else ext.renderPassMultiDrawIndirectCount(pass, m.buf, m.offset, cnt.buf, cnt.offset, m.max);
    } else if (m.indexed) ext.renderPassMultiDrawIndexedIndirect(pass, m.buf, m.offset, m.max) else ext.renderPassMultiDrawIndirect(pass, m.buf, m.offset, m.max);
    endPass(pass);
    const before = s.rig.errorCount();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    if (s.rig.errorCount() != before) {
        port.wgpuCommandBufferRelease(cb);
        return s.rig.lastError();
    }
    port.wgpuQueueSubmit(s.rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
    tt.poll(s.rig);
    return "";
}

test "a multi-draw on a device without its feature stops before the driver, reported where the build validates (also with -Dport-validation=false)" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &first_instance);
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 3, 1, 0, 0 });
    const count = argsBuffer(&rig, indirect_usage, &.{1});
    for ([_]Multi{ .{ .buf = args, .max = 2 }, .{ .buf = args, .max = 2, .count = .{ .buf = count } } }, [_][]const u8{ "the feature multi_draw_indirect", "the feature multi_draw_indirect_count" }) |m, feature| {
        const before = rig.errorCount();
        try t.expectEqualStrings("", multiDraw(s, m));
        if (errors_mod.validation) {
            try t.expectEqual(before + 1, rig.errorCount());
            try expectContains(rig.lastError(), feature);
        } else try t.expectEqual(before, rig.errorCount());
    }
    try t.expectEqual(@as(u32, 0), fake.seen.indirect_draws);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(count);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "the fake counts a multi-draw that reaches the driver on a device without multiDrawIndirect or drawIndirectCount enabled (N1's acceptance)" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &first_instance);
    // Past the port's kept check, as a call would be without it: the core device is given the features its Vulkan device was not
    // made with.
    rig.device.features.insert(.multi_draw_indirect);
    rig.device.features.insert(.multi_draw_indirect_count);
    rig.device.native_limits.max_multi_draw_count = 16;
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 3, 1, 0, 0 });
    const count = argsBuffer(&rig, indirect_usage, &.{2});
    try t.expectEqual(@as(vc.VkBool32, 0), fake.seen.core_features.multiDrawIndirect);
    try t.expect(!fake.seen.draw_indirect_count_enabled);
    try t.expectEqualStrings("", multiDraw(s, .{ .buf = args, .max = 2 }));
    try t.expectEqual(@as(u32, 1), gpu.log.violations);
    try t.expectEqualStrings("", multiDraw(s, .{ .buf = args, .max = 2, .count = .{ .buf = count } }));
    try t.expectEqual(@as(u32, 2), gpu.log.violations);
    gpu.log.violations = 0;
    port.wgpuBufferRelease(count);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "a multi-draw's records and count buffer are checked as an indirect draw's buffer, and its count against nativeLimits" {
    var rig: Rig = undefined;
    try rigOn13(&rig, &multi_count);
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 3, 1, 0, 0, 0 });
    const count = argsBuffer(&rig, indirect_usage, &.{ 2, 2 });
    const no_usage = rig.buffer(c.WGPUBufferUsage_CopyDst, 16);
    const most = ext.deviceNativeLimits(rig.dev).max_multi_draw_count;
    try t.expectEqual(@min(vk_adapter.typicalLimits().maxDrawIndirectCount, adapter_mod.max_multi_draw_count), most);
    const cases = [_]struct { m: Multi, err: []const u8, validation: bool = false }{
        .{ .m = .{ .buf = args, .offset = 4, .max = 2 }, .err = "" },
        .{ .m = .{ .buf = args, .offset = 8, .max = 2 }, .err = "wgzRenderPassMultiDrawIndirect: the 32 bytes of arguments at offset 8 run past the indirect buffer's 36 bytes" },
        .{ .m = .{ .indexed = true, .buf = args, .max = 2 }, .err = "the 40 bytes of arguments at offset 0 run past" },
        .{ .m = .{ .buf = args, .max = most + 1 }, .err = "is above nativeLimits().max_multi_draw_count" },
        .{ .m = .{ .buf = args, .max = 0 }, .err = "" },
        .{ .m = .{ .buf = args, .max = 2, .count = .{ .buf = count, .offset = 4 } }, .err = "" },
        .{ .m = .{ .buf = args, .max = 2, .count = .{ .buf = count, .offset = 6 } }, .err = "wgzRenderPassMultiDrawIndirectCount: the count buffer: the indirect offset 6 is not a multiple of 4" },
        .{ .m = .{ .buf = args, .max = 2, .count = .{ .buf = count, .offset = 8 } }, .err = "the count buffer: the 4 bytes of arguments at offset 8 run past" },
        .{ .m = .{ .buf = args, .max = 2, .count = .{ .buf = no_usage } }, .err = "the count buffer: the indirect buffer lacks the INDIRECT usage", .validation = true },
    };
    for (cases) |k| {
        if (k.validation and !errors_mod.validation) continue;
        const got = multiDraw(s, k.m);
        if (k.err.len == 0) try t.expectEqualStrings("", got) else try expectContains(got, k.err);
    }
    port.wgpuBufferRelease(no_usage);
    port.wgpuBufferRelease(count);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "nativeLimits().max_multi_draw_count is the adapter's with multi_draw_indirect and 0 without" {
    var rig: Rig = undefined;
    try rig.init(.{});
    try t.expectEqual(@as(u32, 0), ext.deviceNativeLimits(rig.dev).max_multi_draw_count);
    try rig.deinit();
    var d: vk_adapter.Description = .{};
    d.limits.maxDrawIndirectCount = 300;
    try t.expectEqual(@as(u32, 300), vk_adapter.multiDrawCountOf(&d));
    d.limits.maxDrawIndirectCount = std.math.maxInt(u32);
    try t.expectEqual(adapter_mod.max_multi_draw_count, vk_adapter.multiDrawCountOf(&d));
}

test "the Vulkan adapter reports multi_draw_indirect with multiDrawIndirect, and _count with drawIndirectCount too" {
    var d: vk_adapter.Description = .{};
    try t.expect(vk_adapter.featuresFor(&d).contains(.multi_draw_indirect));
    try t.expect(vk_adapter.featuresFor(&d).contains(.multi_draw_indirect_count));
    d.features.draw_indirect_count = false;
    try t.expect(vk_adapter.featuresFor(&d).contains(.multi_draw_indirect));
    try t.expect(!vk_adapter.featuresFor(&d).contains(.multi_draw_indirect_count));
    d.features.multi_draw_indirect = false;
    d.features.draw_indirect_count = true;
    try t.expect(!vk_adapter.featuresFor(&d).contains(.multi_draw_indirect));
    try t.expect(!vk_adapter.featuresFor(&d).contains(.multi_draw_indirect_count));
}

test "a plain multi-draw is one vkCmdDrawIndirect of its records, and its Count form vkCmdDrawIndirectCount, on a device enabling their features" {
    var rig: Rig = undefined;
    try rigOn13(&rig, &multi_count);
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 6, 2, 3, 1, 9, 1, 2, 2 });
    const count = argsBuffer(&rig, indirect_usage, &.{2});
    try t.expectEqual(@as(vc.VkBool32, 1), fake.seen.core_features.multiDrawIndirect);
    try t.expect(fake.seen.draw_indirect_count_enabled);
    try t.expectEqualStrings("", multiDraw(s, .{ .buf = args, .max = 3 }));
    try t.expectEqual(@as(usize, 3), gpu.log.draws);
    for (gpu.log.draw_log[0..3], [_][2]u32{ .{ 3, 0 }, .{ 6, 1 }, .{ 9, 2 } }) |d, want| {
        try t.expectEqual(want[0], d.?.count);
        try t.expectEqual(want[1], d.?.first_instance);
    }
    // At most 3, of which the count buffer says 2.
    try t.expectEqualStrings("", multiDraw(s, .{ .buf = args, .max = 3, .count = .{ .buf = count } }));
    try t.expectEqual(@as(usize, 5), gpu.log.draws);
    try t.expectEqual(@as(usize, 0), gpu.log.dispatches);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(count);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "an indexed multi-draw goes through the pre-pass with its records and its count, and draws from the scratch" {
    var rig: Rig = undefined;
    try rigOn13(&rig, &multi_count);
    const s: Scene = .init(&rig);
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 0, 3, 1, 3, 0, 0, 3, 1, 0, 0, 1 });
    const count = argsBuffer(&rig, indirect_usage, &.{ 0, 2 });
    try t.expectEqualStrings("", multiDraw(s, .{ .indexed = true, .buf = args, .max = 3, .count = .{ .buf = count, .offset = 4 } }));
    // 3 records of 5 words and the count read from word 0; then 3 written, and the clamped count after them.
    try t.expectEqual(indirect.Params{ .src = 0, .dst = 16, .count = 3, .stride = 5, .kind = 1, .first_instance = 1, .limit = 6, .constants = 0, .count_src = 15, .count_dst = 31 }, lastJob());
    try t.expectEqual(@as(usize, 1), gpu.log.dispatches);
    try t.expectEqual(@as(u32, 1), fake.seen.indirect_draws);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(count);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "an adapter whose device takes the Vulkan 1.1 path does not report multi_draw_indirect_count, a Vulkan 1.2 feature" {
    const vk_device = @import("device.zig");
    for ([_]bool{ true, false }) |fallback| {
        vk_device.force_fallback = fallback;
        defer vk_device.force_fallback = null;
        var rig: Rig = undefined;
        try rig.init(.{});
        const count: c.WGPUFeatureName = @backingInt(adapter_mod.Feature.multi_draw_indirect_count);
        try t.expectEqual(!fallback, port.wgpuAdapterHasFeature(rig.adapter, count) != 0);
        try t.expect(port.wgpuAdapterHasFeature(rig.adapter, @backingInt(adapter_mod.Feature.multi_draw_indirect)) != 0);
        try rig.deinit();
    }
}
test "a pass whose multi-draw jobs need more words than a u32 holds is refused as out of memory, not an overflow" {
    var rig: Rig = undefined;
    try rigOn13(&rig, &multi_count);
    const s: Scene = .init(&rig);
    const most = adapter_mod.max_multi_draw_count;
    const args = argsBuffer(&rig, indirect_usage, &.{ 3, 1, 0, 0, 0 });
    const big = rig.buffer(indirect_usage, @as(u64, most) * 20);
    // Each indexed multi-draw of the most takes 10 words a record, read and written: 410 of them pass 2^32 words.
    const enc = rig.encoder();
    const pass = s.begin(enc, true);
    for (0..410) |_| ext.renderPassMultiDrawIndexedIndirect(pass, big, 0, most);
    endPass(pass);
    try t.expect(!tt.submit(&rig, enc));
    try expectContains(rig.lastError(), "out of memory");
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuBufferRelease(big);
    port.wgpuBufferRelease(args);
    s.deinit();
    try rig.deinit();
}

test "a buffer a draw of the pass writes is not read as indirect arguments later in the pass, nor the reverse: one usage scope" {
    if (!errors_mod.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const s: Scene = .init(&rig);
    // A pipeline whose fragment stage writes a storage buffer at group 0, binding 0.
    const fragment_resources = [_]abi.WgzResource{ct.res(0, 0, .storage_buffer, 4)};
    const entries = [_]abi.WgzEntryPoint{
        rt.stage("vs", c.WGPUShaderStage_Vertex, &.{}, &position_in, &varying),
        rt.stage("fs", c.WGPUShaderStage_Fragment, &fragment_resources, &varying, &varying),
    };
    const mod = rt.moduleOf(&rig, &entries);
    const bgl = ct.bglOf(&rig, &.{ct.bglEntry(0, c.WGPUShaderStage_Fragment, c.WGPUBufferBindingType_Storage)});
    const pl = ct.plOf(&rig, &.{bgl});
    var d: rt.Desc = undefined;
    d.init(mod, pl);
    const writer = rt.pipelineOf(&rig, &d);
    const args = argsBuffer(&rig, indirect_usage | c.WGPUBufferUsage_Storage, &.{ 3, 1, 0, 0 });
    const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, args, 0, whole)});
    const draws = [_]struct { writes_first: bool, err: []const u8 }{
        // Draw 1 writes the buffer; draw 2, whose groups do not bind it, reads it as arguments.
        .{ .writes_first = true, .err = "an earlier draw of the pass writes the buffer, which the call reads as indirect arguments" },
        // Draw 1 reads it as arguments; draw 2 writes it.
        .{ .writes_first = false, .err = "binding 0 of group 0 writes a buffer that an earlier indirect draw of the pass reads" },
    };
    for (draws) |case| {
        const enc = rig.encoder();
        const pass = s.begin(enc, false);
        if (case.writes_first) {
            port.wgpuRenderPassEncoderSetPipeline(pass, writer);
            port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
            port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
            port.wgpuRenderPassEncoderSetPipeline(pass, s.pipe);
            port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
        } else {
            port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
            port.wgpuRenderPassEncoderSetPipeline(pass, writer);
            port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
            port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
        }
        endPass(pass);
        try expectContains(rt.finishError(&rig, enc), case.err);
    }
    // The same two calls in two passes of one encoder are two scopes.
    for ([_]bool{ true, false }) |writes_first| {
        const enc = rig.encoder();
        for ([_]bool{ writes_first, !writes_first }) |writes| {
            const pass = s.begin(enc, false);
            if (writes) {
                port.wgpuRenderPassEncoderSetPipeline(pass, writer);
                port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
                port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
            } else port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
            endPass(pass);
        }
        try t.expectEqualStrings("", rt.finishError(&rig, enc));
    }
    port.wgpuBindGroupRelease(group);
    port.wgpuBufferRelease(args);
    port.wgpuRenderPipelineRelease(writer);
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuShaderModuleRelease(mod);
    s.deinit();
    try rig.deinit();
}
