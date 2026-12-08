//! Immediates (native-features.md, N5) through the exported `wgpu*` functions against `fake_vk.zig`: a pipeline layout's immediate
//! size and its push constant range, the pipeline's check of its entry points against it, `setImmediates` and its range, the slots
//! a draw or dispatch needs set, and the `vkCmdPushConstants` the port records for them.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const bt = @import("../buffer_tests.zig");
const ct = @import("../compute_tests.zig");
const rt = @import("../render_tests.zig");
const tt = @import("../texture_tests.zig");
const vk_layout = @import("layout.zig");
const adapter_mod = @import("../adapter.zig");
const port = @import("../port.zig");
const errors_mod = @import("../errors.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

const immediates = [_]c.WGPUFeatureName{@backingInt(adapter_mod.Feature.immediates)};

/// A rig whose device has the `immediates` feature.
fn rigWith(rig: *Rig) !void {
    try rig.initWith(.{}, std.heap.page_allocator, true, &immediates);
}

/// The compute entry point `main`, reading `size` bytes of immediates whose slots are `slots`.
fn computeEntry(size: u32, slots: u32) [1]abi.WgzEntryPoint {
    var e = ct.entry("main", ct.compute, .{ 1, 1, 1 }, &.{});
    e.immediate_size = size;
    e.immediate_slots = slots;
    return .{e};
}

fn moduleWith(rig: *Rig, entries: []const abi.WgzEntryPoint) c.WGPUShaderModule {
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, entries);
    return ct.module(rig, &src);
}

fn layoutWith(rig: *Rig, size: u32) c.WGPUPipelineLayout {
    const d: c.WGPUPipelineLayoutDescriptor = .{ .immediateSize = size };
    return port.wgpuDeviceCreatePipelineLayout(rig.dev, &d);
}

/// The push constant range of the Vulkan layout of pipeline layout `l`.
fn pushRangeOf(l: c.WGPUPipelineLayout) @TypeOf(fake.pushRange(null)) {
    const pl = @import("../object.zig").cast(@import("../layout.zig").PipelineLayout, l, "test");
    return fake.pushRange(pl.hal.?.vulkan.handle);
}

fn expectLastError(rig: *const Rig, text: []const u8) !void {
    if (std.mem.indexOf(u8, rig.lastError(), text) == null) {
        std.debug.print("wanted an error with \"{s}\", got \"{s}\"\n", .{ text, rig.lastError() });
        return error.TestExpectedError;
    }
}

test "a pipeline layout's immediate size needs the feature, a multiple of 4 and at most 64 bytes, and is a push constant range" {
    var plain: Rig = undefined;
    try plain.init(.{});
    const without = layoutWith(&plain, 16);
    try expectLastError(&plain, "an immediate size of 16 needs the feature immediates");
    port.wgpuPipelineLayoutRelease(without);
    try plain.deinit();

    var rig: Rig = undefined;
    try rigWith(&rig);
    for ([_]u32{ 68, 6 }) |bad| {
        const before = rig.errorCount();
        port.wgpuPipelineLayoutRelease(layoutWith(&rig, bad));
        try t.expectEqual(before + 1, rig.errorCount());
        try expectLastError(&rig, "is not a multiple of 4 up to 64");
    }
    const before = rig.errorCount();
    const l = layoutWith(&rig, 64);
    const none = layoutWith(&rig, 0);
    try t.expectEqual(before, rig.errorCount());
    const range = pushRangeOf(l);
    try t.expectEqual(@as(u32, 64), range.size);
    try t.expectEqual(vk_layout.immediate_stages, range.stages);
    try t.expectEqual(@as(u32, 0), pushRangeOf(none).size);
    port.wgpuPipelineLayoutRelease(none);
    port.wgpuPipelineLayoutRelease(l);
    try rig.deinit();
}

test "a pipeline's entry point reads no more immediates than its explicit layout has; an auto layout has what it reads" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    const entries = computeEntry(16, 0xF);
    const mod = moduleWith(&rig, &entries);
    const small = layoutWith(&rig, 12);
    const fits = layoutWith(&rig, 16);
    var before = rig.errorCount();
    port.wgpuComputePipelineRelease(ct.pipelineOf(&rig, mod, small, "main"));
    try t.expectEqual(before + 1, rig.errorCount());
    try expectLastError(&rig, "the entry point main reads 16 bytes of immediates, above the pipeline layout's immediate size 12");
    before = rig.errorCount();
    port.wgpuComputePipelineRelease(ct.pipelineOf(&rig, mod, fits, "main"));
    const auto = ct.pipelineOf(&rig, mod, null, "main");
    try t.expectEqual(before, rig.errorCount());
    const p = @import("../object.zig").cast(@import("../pipeline.zig").ComputePipeline, auto, "test");
    try t.expectEqual(@as(u32, 16), p.layout.?.immediate_size);
    try t.expectEqual(@as(u32, 0xF), p.immediate_slots);
    port.wgpuComputePipelineRelease(auto);
    port.wgpuPipelineLayoutRelease(fits);
    port.wgpuPipelineLayoutRelease(small);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a reflection whose immediate size is above 64 bytes or not a multiple of 4 makes an invalid module" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    for ([_]u32{ 68, 10 }) |size| {
        const entries = computeEntry(size, 1);
        const before = rig.errorCount();
        port.wgpuShaderModuleRelease(moduleWith(&rig, &entries));
        try t.expectEqual(before + 1, rig.errorCount());
        try expectLastError(&rig, "bytes of immediates, not a multiple of 4 up to 64");
    }
    try rig.deinit();
}

/// Records a compute pass that sets `ranges` of immediates (offset and words) and dispatches `pipe` once; the finish error, or "".
fn dispatchWith(rig: *Rig, pipe: c.WGPUComputePipeline, ranges: []const struct { offset: u32, words: []const u32 }) []const u8 {
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    for (ranges) |r| port.wgpuComputePassEncoderSetImmediates(pass, r.offset, r.words.ptr, r.words.len * 4);
    port.wgpuComputePassEncoderSetPipeline(pass, pipe);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    const before = rig.errorCount();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    if (rig.errorCount() != before) {
        port.wgpuCommandBufferRelease(cb);
        return rig.lastError();
    }
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
    tt.poll(rig);
    return "";
}

test "setImmediates before the pipeline reaches the dispatch as one vkCmdPushConstants of the layout's size, for every stage" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    // Slots 0, 1 and 3: the padding at slot 2 need not be set.
    const entries = computeEntry(16, 0b1011);
    const mod = moduleWith(&rig, &entries);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    try t.expectEqualStrings("", dispatchWith(&rig, pipe, &.{ .{ .offset = 0, .words = &.{ 1, 2 } }, .{ .offset = 12, .words = &.{4} } }));
    try t.expectEqual(@as(u32, 1), fake.seen.pushes);
    const push = fake.seen.last_push;
    try t.expectEqual(vk_layout.immediate_stages, push.stages);
    try t.expectEqual(@as(u32, 0), push.offset);
    try t.expectEqual(@as(u32, 16), push.size);
    try t.expectEqualSlices(u8, std.mem.sliceAsBytes(&[_]u32{ 1, 2, 0, 4 }), push.bytes[0..16]);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a dispatch whose pipeline reads an immediate slot the pass has not set is an error where the build validates (else the slot reads 0), and a pipeline without immediates pushes none" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    const entries = computeEntry(8, 0b11);
    const mod = moduleWith(&rig, &entries);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    const got = dispatchWith(&rig, pipe, &.{.{ .offset = 0, .words = &.{1} }});
    if (errors_mod.validation) {
        try t.expect(std.mem.indexOf(u8, got, "the pipeline reads the bytes of immediates from 4, which setImmediates has not set in this pass") != null);
        try t.expectEqual(@as(u32, 0), fake.seen.pushes);
    } else {
        // Unchecked, the dispatch is made: the slot never set reads the zero a pass's immediates start as.
        try t.expectEqualStrings("", got);
        try t.expectEqual(@as(u32, 1), fake.seen.pushes);
        try t.expectEqualSlices(u8, std.mem.sliceAsBytes(&[_]u32{ 1, 0 }), fake.seen.last_push.bytes[0..8]);
    }
    const pushes = fake.seen.pushes;
    const plain_entries = computeEntry(0, 0);
    const plain_mod = moduleWith(&rig, &plain_entries);
    const plain = ct.pipelineOf(&rig, plain_mod, null, "main");
    try t.expectEqualStrings("", dispatchWith(&rig, plain, &.{.{ .offset = 0, .words = &.{1} }}));
    try t.expectEqual(pushes, fake.seen.pushes);
    port.wgpuComputePipelineRelease(plain);
    port.wgpuShaderModuleRelease(plain_mod);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "setImmediates out of range, unaligned or without the feature stops the encoder" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    const entries = computeEntry(0, 0);
    const mod = moduleWith(&rig, &entries);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    const word = [_]u32{ 7, 7 };
    const cases = [_]struct { offset: u32, words: []const u32 }{ .{ .offset = 64, .words = word[0..1] }, .{ .offset = 60, .words = &word }, .{ .offset = 2, .words = word[0..1] } };
    for (cases) |r| {
        const got = dispatchWith(&rig, pipe, &.{.{ .offset = r.offset, .words = r.words }});
        try t.expect(std.mem.indexOf(u8, got, "wgpuComputePassEncoderSetImmediates: the range of") != null);
    }
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();

    var plain: Rig = undefined;
    try plain.init(.{});
    const plain_mod = moduleWith(&plain, &entries);
    const plain_pipe = ct.pipelineOf(&plain, plain_mod, null, "main");
    const got = dispatchWith(&plain, plain_pipe, &.{.{ .offset = 0, .words = word[0..1] }});
    try t.expect(std.mem.indexOf(u8, got, "wgpuComputePassEncoderSetImmediates: the device was not created with the feature immediates") != null);
    port.wgpuComputePipelineRelease(plain_pipe);
    port.wgpuShaderModuleRelease(plain_mod);
    try plain.deinit();
}

test "draws push the immediates again after a pipeline of another layout, and only when they changed otherwise" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    var vs = rt.tri_entries[0];
    vs.immediate_size = 16;
    vs.immediate_slots = 0xF;
    const entries = [_]abi.WgzEntryPoint{ vs, rt.stage("fs", c.WGPUShaderStage_Fragment, &.{}, vs.outputs[0..vs.output_count], rt.tri_entries[1].outputs[0..1]) };
    const mod = rt.moduleOf(&rig, &entries);
    var d: rt.Desc = undefined;
    d.init(mod, layoutWith(&rig, 16));
    const a = rt.pipelineOf(&rig, &d);
    port.wgpuPipelineLayoutRelease(d.desc.layout);
    d.desc.layout = layoutWith(&rig, 32);
    const b = rt.pipelineOf(&rig, &d);
    port.wgpuPipelineLayoutRelease(d.desc.layout);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const vertices = rig.buffer(c.WGPUBufferUsage_Vertex, 64);
    const tex = tt.simple(&rig, 4, 4, tt.rgba8, tt.attachment);
    const view = tt.viewOf(tex);
    const enc = rig.encoder();
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const pd: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &pd);
    const words = [_]u32{ 1, 2, 3, 4 };
    port.wgpuRenderPassEncoderSetImmediates(pass, 0, &words, 16);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vertices, 0, ct.whole);
    port.wgpuRenderPassEncoderSetPipeline(pass, a);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0); // pushes
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0); // nothing changed
    port.wgpuRenderPassEncoderSetPipeline(pass, b);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0); // another layout: pushes its 32 bytes
    port.wgpuRenderPassEncoderSetImmediates(pass, 4, &words[3], 4);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0); // changed: pushes
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expect(tt.submit(&rig, enc));
    tt.poll(&rig);
    try t.expectEqual(@as(u32, 3), fake.seen.pushes);
    try t.expectEqual(@as(u32, 32), fake.seen.last_push.size);
    try t.expectEqualSlices(u8, std.mem.sliceAsBytes(&[_]u32{ 1, 4, 3, 4, 0, 0, 0, 0 }), fake.seen.last_push.bytes[0..32]);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(vertices);
    port.wgpuRenderPipelineRelease(b);
    port.wgpuRenderPipelineRelease(a);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "the Vulkan adapter reports immediates where push constants hold 64 bytes" {
    const vk_adapter = @import("adapter.zig");
    var d: vk_adapter.Description = .{};
    try t.expect(vk_adapter.featuresFor(&d).contains(.immediates));
    d.limits.maxPushConstantsSize = 63;
    try t.expect(!vk_adapter.featuresFor(&d).contains(.immediates));
}
