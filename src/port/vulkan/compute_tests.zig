//! Shader modules, bind group layouts, pipeline layouts, bind groups, compute pipelines and compute passes, through the exported
//! `wgpu*` functions against `fake_vk.zig`: what Vulkan is asked for, what the fake GPU runs, one test per descriptor rule, and the
//! failure sweeps.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const fault = @import("fault");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const instance_mod = @import("../instance.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const layout_mod = @import("../layout.zig");
const bind_group_mod = @import("../bind_group.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const process = c.WGPUCallbackMode_AllowProcessEvents;

pub const storage_usage = c.WGPUBufferUsage_Storage | c.WGPUBufferUsage_CopyDst | c.WGPUBufferUsage_CopySrc;
pub const uniform_usage = c.WGPUBufferUsage_Uniform | c.WGPUBufferUsage_CopyDst;
pub const compute: u64 = c.WGPUShaderStage_Compute;
pub const whole: u64 = std.math.maxInt(u64);

// ---------------------------------------------------------------- fixtures

/// SPIR-V words that pass for a module: the header and `OpCapability Shader`.
pub const plain_words = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0, (2 << 16) | 17, 1 };
/// The same with `OpCapability StorageImageExtendedFormats`.
const extended_words = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0, (2 << 16) | 17, 1, (2 << 16) | 17, 49 };

pub const no_io = [_]abi.WgzIo{};
pub const no_pairs = [_]abi.WgzSamplePair{};

pub fn res(group: u32, binding: u32, kind: abi.ResourceKind, min_size: u64) abi.WgzResource {
    return .{ .group = group, .binding = binding, .kind = kind, .min_binding_size = min_size, .sample_type = 0, .view_dimension = 0, .multisampled = 0, .storage_format = 0, .storage_access = 0 };
}

pub fn entry(name: []const u8, stage: u64, size: [3]u32, resources: []const abi.WgzResource) abi.WgzEntryPoint {
    return .{
        .name = .{ .data = name.ptr, .length = name.len },
        .stage = stage,
        .workgroup_size = size,
        .resource_count = @intCast(resources.len),
        .resources = resources.ptr,
        .input_count = 0,
        .inputs = &no_io,
        .output_count = 0,
        .outputs = &no_io,
        .pair_count = 0,
        .pairs = &no_pairs,
    };
}

/// A shader module descriptor with its chain, kept in one place so that it can be changed between creations.
pub const Source = struct {
    reflection: abi.WgzShaderReflection,
    spirv: c.WGPUShaderSourceSPIRV,
    desc: c.WGPUShaderModuleDescriptor,
    /// `words` and then the decorations of the entries' resources, which the fake driver reads to know what a shader may write.
    buf: [256]u32,

    /// A module of `words` that declares the resources of `entries`: each gets `DescriptorSet` and `Binding` decorations, and a
    /// read-only one `NonWritable` (what the WGSL emitter writes).
    pub fn init(self: *Source, words: []const u32, entries: []const abi.WgzEntryPoint) void {
        var n = words.len;
        @memcpy(self.buf[0..n], words);
        var id: u32 = if (n > 3) words[3] else 0;
        for (entries) |e| {
            for (e.resources[0..e.resource_count]) |r| {
                const read_only = r.kind == .read_only_storage_buffer or (r.kind == .storage_texture and r.storage_access == c.WGPUStorageTextureAccess_ReadOnly);
                const decorations = [_][3]u32{ .{ (4 << 16) | 71, 34, r.group }, .{ (4 << 16) | 71, 33, r.binding } };
                for (decorations) |d| {
                    self.buf[n..][0..4].* = .{ d[0], id, d[1], d[2] };
                    n += 4;
                }
                if (read_only) {
                    self.buf[n..][0..3].* = .{ (3 << 16) | 71, id, 24 };
                    n += 3;
                }
                id += 1;
            }
        }
        if (n > 3) self.buf[3] = id;
        self.reflection = .{ .chain = .{ .next = null, .sType = abi.s_type_reflection }, .version = abi.abi_version, .entry_point_count = @intCast(entries.len), .entry_points = entries.ptr };
        self.spirv = .{ .chain = .{ .next = &self.reflection.chain, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = @intCast(n), .code = &self.buf };
        self.desc = .{ .nextInChain = &self.spirv.chain };
    }
};

pub fn module(rig: *Rig, src: *const Source) c.WGPUShaderModule {
    return port.wgpuDeviceCreateShaderModule(rig.dev, &src.desc);
}

/// The compute entry point `main` over one read-write storage buffer at group 0, binding 0 (`data[i] = data[i] * 2 + 1`).
const round_trip_resources = [_]abi.WgzResource{res(0, 0, .storage_buffer, 4)};
const round_trip_entries = [_]abi.WgzEntryPoint{entry("main", compute, .{ 8, 1, 1 }, &round_trip_resources)};

fn roundTripModule(rig: *Rig) c.WGPUShaderModule {
    var src: Source = undefined;
    src.init(&plain_words, &round_trip_entries);
    return module(rig, &src);
}

pub fn pipelineOf(rig: *Rig, mod: c.WGPUShaderModule, layout: c.WGPUPipelineLayout, name: []const u8) c.WGPUComputePipeline {
    const d: c.WGPUComputePipelineDescriptor = .{ .layout = layout, .compute = .{ .module = mod, .entryPoint = .{ .data = name.ptr, .length = name.len } } };
    return port.wgpuDeviceCreateComputePipeline(rig.dev, &d);
}

pub fn bglEntry(binding: u32, vis: u64, buffer_type: c.WGPUBufferBindingType) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = vis, .buffer = .{ .type = buffer_type } };
}

pub fn bglOf(rig: *Rig, entries: []const c.WGPUBindGroupLayoutEntry) c.WGPUBindGroupLayout {
    const d: c.WGPUBindGroupLayoutDescriptor = .{ .entryCount = entries.len, .entries = entries.ptr };
    return port.wgpuDeviceCreateBindGroupLayout(rig.dev, &d);
}

pub fn plOf(rig: *Rig, layouts: []const c.WGPUBindGroupLayout) c.WGPUPipelineLayout {
    const d: c.WGPUPipelineLayoutDescriptor = .{ .bindGroupLayoutCount = layouts.len, .bindGroupLayouts = layouts.ptr };
    return port.wgpuDeviceCreatePipelineLayout(rig.dev, &d);
}

pub fn bufEntry(binding: u32, buf: c.WGPUBuffer, offset: u64, size: u64) c.WGPUBindGroupEntry {
    return .{ .binding = binding, .buffer = buf, .offset = offset, .size = size };
}

pub fn groupOf(rig: *Rig, layout: c.WGPUBindGroupLayout, entries: []const c.WGPUBindGroupEntry) c.WGPUBindGroup {
    const d: c.WGPUBindGroupDescriptor = .{ .layout = layout, .entryCount = entries.len, .entries = entries.ptr };
    return port.wgpuDeviceCreateBindGroup(rig.dev, &d);
}

/// Everything a dispatch of the round-trip shader needs.
const Round = struct {
    mod: c.WGPUShaderModule,
    pipe: c.WGPUComputePipeline,
    bgl: c.WGPUBindGroupLayout,
    buf: c.WGPUBuffer,
    group: c.WGPUBindGroup,

    fn init(rig: *Rig) Round {
        const mod = roundTripModule(rig);
        const pipe = pipelineOf(rig, mod, null, "main");
        const bgl = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
        const buf = rig.buffer(storage_usage, 128);
        const group = groupOf(rig, bgl, &.{bufEntry(0, buf, 0, whole)});
        return .{ .mod = mod, .pipe = pipe, .bgl = bgl, .buf = buf, .group = group };
    }

    fn deinit(self: Round) void {
        port.wgpuBindGroupRelease(self.group);
        port.wgpuBufferRelease(self.buf);
        port.wgpuBindGroupLayoutRelease(self.bgl);
        port.wgpuComputePipelineRelease(self.pipe);
        port.wgpuShaderModuleRelease(self.mod);
    }
};

/// A second device on the rig's adapter, and a rig-shaped view of it for the helpers that make objects (its errors go to `result`).
pub const Second = struct {
    result: dt.DeviceResult = .{},
    view: Rig = undefined,

    pub fn init(self: *Second, rig: *Rig) *Rig {
        const desc = self.result.descriptor(null);
        _ = port.wgpuAdapterRequestDevice(rig.adapter, &desc, self.result.info(process));
        rig.pump();
        self.view = rig.*;
        self.view.dev = self.result.device;
        self.view.device = self.result.devicePtr();
        return &self.view;
    }

    pub fn deinit(self: *Second) void {
        self.result.devicePtr().releasePublic();
    }
};

/// Finishes `enc` and submits it; false if the submit reported an error. The finish error, if any, is the caller's to read.
fn finishSubmit(rig: *Rig, enc: c.WGPUCommandEncoder) bool {
    return tt.submit(rig, enc);
}

/// Records one dispatch of `r` over `x` groups and submits it.
fn dispatchOnce(rig: *Rig, r: Round, x: u32) void {
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, r.pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, r.group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, x, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    _ = finishSubmit(rig, enc);
}

fn doubleHook(info: *const gpu.Dispatch) void {
    std.debug.assert(fake.descriptorBytes(info.sets[0].?, 9) == null); // the set has no binding 9
    const bytes = fake.descriptorBytes(info.sets[0].?, 0).?;
    for (std.mem.bytesAsSlice(u32, bytes)) |*v| v.* = v.* *% 2 +% 1;
}

// ---------------------------------------------------------------- shader modules

test "a shader module is made from the SPIR-V words and keeps a copy of the reflection" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var name_buf = "main".*;
    var entries = [_]abi.WgzEntryPoint{entry(&name_buf, compute, .{ 8, 1, 1 }, &round_trip_resources)};
    var src: Source = undefined;
    src.init(&plain_words, &entries);
    const m = module(&rig, &src);
    try t.expectEqual(@as(u32, 1), fake.seen.shader_creates);
    try t.expectEqual(@as(u32, @intCast(src.spirv.codeSize)), fake.seen.last_shader_words);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // the descriptor's memory is the caller's again
    name_buf = "XXXX".*;
    entries[0].resources = undefined;
    const pipe = pipelineOf(&rig, m, null, "main");
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), fake.seen.pipeline_creates);
    try t.expectEqualStrings("main", std.mem.sliceTo(&fake.seen.last_entry_name, 0));
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(m);
    try t.expectEqual(@as(i32, 0), fake.seen.live_shaders);
    try rig.deinit();
}

test "a module with no entry point is valid, makes no Vulkan module, and no pipeline can use it" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var src: Source = undefined;
    src.init(&plain_words, &.{});
    const m = module(&rig, &src);
    try t.expectEqual(@as(u32, 0), fake.seen.shader_creates);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const pipe = pipelineOf(&rig, m, null, "main");
    try t.expectEqualStrings("In wgpuDeviceCreateComputePipeline: the module has no entry point main", rig.lastError());
    try t.expectEqual(object.State.invalid, object.cast(@import("../pipeline.zig").ComputePipeline, pipe, "test").object.state());
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(m);
    try rig.deinit();
}

test "a descriptor with WGSL, no SPIR-V, no reflection, another reflection version or bad words makes an invalid module" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var src: Source = undefined;
    const wgsl: c.WGPUShaderSourceWGSL = .{ .chain = .{ .next = null, .sType = c.WGPUSType_ShaderSourceWGSL }, .code = .{ .data = "@compute @workgroup_size(1) fn main() {}", .length = 39 } };
    var wgsl_desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = @constCast(&wgsl.chain) };
    var m = port.wgpuDeviceCreateShaderModule(rig.dev, &wgsl_desc);
    try t.expectEqualStrings("In wgpuDeviceCreateShaderModule: WGSL is not accepted by the port; shaders are compiled at build time", rig.lastError());
    try t.expectEqual(object.State.invalid, object.cast(@import("../shader.zig").ShaderModule, m, "test").object.state());
    port.wgpuShaderModuleRelease(m);

    src.init(&plain_words, &round_trip_entries);
    src.spirv.chain.next = null;
    m = module(&rig, &src);
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "no reflection") != null);
    port.wgpuShaderModuleRelease(m);

    src.init(&plain_words, &round_trip_entries);
    src.reflection.version = 99;
    m = module(&rig, &src);
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "reflection has version 99") != null);
    port.wgpuShaderModuleRelease(m);

    var no_source: c.WGPUShaderModuleDescriptor = .{};
    m = port.wgpuDeviceCreateShaderModule(rig.dev, &no_source);
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "no SPIR-V or DXIL source") != null);
    port.wgpuShaderModuleRelease(m);

    var bad_words = plain_words;
    bad_words[0] = 0;
    src.init(&bad_words, &round_trip_entries);
    m = module(&rig, &src);
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "not SPIR-V") != null);
    port.wgpuShaderModuleRelease(m);

    // DXIL alone: the Vulkan backend takes SPIR-V
    src.init(&plain_words, &round_trip_entries);
    const containers = [_]abi.WgzDxilEntry{.{ .container = "DXBC", .size = 4, .system = .none }};
    var dxil: abi.WgzShaderSourceDXIL = .{ .chain = .{ .next = &src.reflection.chain, .sType = abi.s_type_dxil }, .entry_count = round_trip_entries.len, .entries = &containers };
    var dxil_desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &dxil.chain };
    m = port.wgpuDeviceCreateShaderModule(rig.dev, &dxil_desc);
    try t.expectEqualStrings("In wgpuDeviceCreateShaderModule: the module has no SPIR-V, which the Vulkan backend takes", rig.lastError());
    port.wgpuShaderModuleRelease(m);
    try t.expectEqual(@as(usize, 6), rig.errorCount());
    try t.expectEqual(@as(u32, 0), fake.seen.shader_creates);
    try rig.deinit();
}

// ---------------------------------------------------------------- layouts

test "a bind group layout is a Vulkan descriptor set layout of its entries in binding order" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const l = bglOf(&rig, &.{ bglEntry(3, compute, c.WGPUBufferBindingType_Uniform), bglEntry(1, compute | c.WGPUShaderStage_Fragment, c.WGPUBufferBindingType_ReadOnlyStorage) });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(i32, 1), fake.seen.live_set_layouts);
    const layout = object.cast(layout_mod.BindGroupLayout, l, "test");
    try t.expectEqual(@as(u32, 1), layout.entries[0].binding);
    try t.expectEqual(@as(u32, 3), layout.entries[1].binding);
    port.wgpuBindGroupLayoutRelease(l);
    // an empty layout is valid too
    const empty = bglOf(&rig, &.{});
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuBindGroupLayoutRelease(empty);
    try rig.deinit();
}

test "bind group layout rules: one member per entry, unique bindings, vertex writes, dynamic offsets, limits" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var two = bglEntry(0, compute, c.WGPUBufferBindingType_Uniform);
    two.sampler.type = c.WGPUSamplerBindingType_Filtering;
    const Case = struct { entries: []const c.WGPUBindGroupLayoutEntry, text: []const u8, validation_only: bool = false };
    var dynamic = bglEntry(0, compute, c.WGPUBufferBindingType_Uniform);
    dynamic.buffer.hasDynamicOffset = 1;
    var many: [13]c.WGPUBindGroupLayoutEntry = undefined;
    for (&many, 0..) |*e, i| e.* = bglEntry(@intCast(i), compute, c.WGPUBufferBindingType_Uniform);
    const cases = [_]Case{
        .{ .entries = &.{two}, .text = "must have exactly one of" },
        .{ .entries = &.{ bglEntry(2, compute, c.WGPUBufferBindingType_Uniform), bglEntry(2, compute, c.WGPUBufferBindingType_Storage) }, .text = "binding 2 appears twice" },
        .{ .entries = &.{dynamic}, .text = "dynamic offset" },
        .{ .entries = &many, .text = "13 uniform buffers", .validation_only = true }, // the per-stage limits are WebGPU rules, not Vulkan's
    };
    var n: usize = 0;
    for (cases) |case| {
        if (case.validation_only and !@import("../errors.zig").validation) continue;
        n += 1;
        const l = bglOf(&rig, case.entries);
        try t.expectEqual(n, rig.errorCount());
        try t.expect(std.mem.indexOf(u8, rig.lastError(), case.text) != null);
        try t.expectEqual(object.State.invalid, object.cast(layout_mod.BindGroupLayout, l, "test").object.state());
        port.wgpuBindGroupLayoutRelease(l);
    }
    if (@import("../errors.zig").validation) {
        const l = bglOf(&rig, &.{bglEntry(0, c.WGPUShaderStage_Vertex, c.WGPUBufferBindingType_Storage)});
        try t.expect(std.mem.indexOf(u8, rig.lastError(), "vertex stage") != null);
        port.wgpuBindGroupLayoutRelease(l);
    }
    try t.expectEqual(@as(i32, 0), fake.seen.live_set_layouts);
    try rig.deinit();
}

test "a pipeline layout holds its bind group layouts in order and refuses invalid ones, other devices' and too many" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Storage)});
    const b = bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Uniform)});
    const l = plOf(&rig, &.{ a, b });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const layout = object.cast(layout_mod.PipelineLayout, l, "test");
    try t.expectEqual(@as(usize, 2), layout.groups.len);
    try t.expect(layout.groups[0] == object.cast(layout_mod.BindGroupLayout, a, "test"));
    port.wgpuBindGroupLayoutRelease(a); // the layout keeps its own reference
    port.wgpuBindGroupLayoutRelease(b);
    port.wgpuPipelineLayoutRelease(l);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipeline_layouts);
    try t.expectEqual(@as(i32, 0), fake.seen.live_set_layouts);

    // an invalid layout
    const invalid = bglOf(&rig, &.{ bglEntry(0, compute, c.WGPUBufferBindingType_Uniform), bglEntry(0, compute, c.WGPUBufferBindingType_Uniform) });
    const errors_before = rig.errorCount();
    const bad = plOf(&rig, &.{invalid});
    try t.expectEqual(errors_before + 1, rig.errorCount());
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "bind group layout 0: the bind group layout is invalid") != null);
    port.wgpuPipelineLayoutRelease(bad);
    port.wgpuBindGroupLayoutRelease(invalid);

    // five groups are above maxBindGroups 4
    const five = bglOf(&rig, &.{});
    const too_many = plOf(&rig, &.{ five, five, five, five, five });
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "5 bind group layouts are above maxBindGroups 4") != null);
    port.wgpuPipelineLayoutRelease(too_many);
    const nine = plOf(&rig, &.{ five, five, five, five, five, five, five, five, five }); // more than the most any layout has
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "9 bind group layouts are above maxBindGroups 4") != null);
    port.wgpuPipelineLayoutRelease(nine);
    port.wgpuBindGroupLayoutRelease(five);

    // a layout of another device
    var second: Second = .{};
    const foreign = bglOf(second.init(&rig), &.{});
    const mixed = plOf(&rig, &.{foreign});
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "belongs to another device") != null);
    port.wgpuPipelineLayoutRelease(mixed);
    port.wgpuBindGroupLayoutRelease(foreign);
    second.deinit();
    try rig.deinit();
}

// ---------------------------------------------------------------- compute pipelines

test "a compute pipeline with an explicit layout is checked against what its entry point uses" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = roundTripModule(&rig);
    const good_bgl = bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Storage)});
    const good = plOf(&rig, &.{good_bgl});
    const p = pipelineOf(&rig, mod, good, "main");
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(i32, 1), fake.seen.live_pipelines);
    port.wgpuComputePipelineRelease(p);

    if (@import("../errors.zig").validation) {
        const Case = struct { entry: c.WGPUBindGroupLayoutEntry, text: []const u8 };
        const cases = [_]Case{
            .{ .entry = bglEntry(0, compute, c.WGPUBufferBindingType_Uniform), .text = "does not match" },
            .{ .entry = bglEntry(0, compute, c.WGPUBufferBindingType_ReadOnlyStorage), .text = "does not match" },
            .{ .entry = bglEntry(0, c.WGPUShaderStage_Fragment, c.WGPUBufferBindingType_Storage), .text = "not visible" },
            .{ .entry = bglEntry(1, compute, c.WGPUBufferBindingType_Storage), .text = "does not have" },
        };
        for (cases) |case| {
            const bgl = bglOf(&rig, &.{case.entry});
            const pl = plOf(&rig, &.{bgl});
            const before = rig.errorCount();
            const bad = pipelineOf(&rig, mod, pl, "main");
            try t.expectEqual(before + 1, rig.errorCount());
            try t.expect(std.mem.indexOf(u8, rig.lastError(), case.text) != null);
            port.wgpuComputePipelineRelease(bad);
            port.wgpuPipelineLayoutRelease(pl);
            port.wgpuBindGroupLayoutRelease(bgl);
        }
        // no group at all
        const none = plOf(&rig, &.{});
        const bad = pipelineOf(&rig, mod, none, "main");
        try t.expect(std.mem.indexOf(u8, rig.lastError(), "has 0 bind group layouts") != null);
        port.wgpuComputePipelineRelease(bad);
        port.wgpuPipelineLayoutRelease(none);
    }
    port.wgpuPipelineLayoutRelease(good);
    port.wgpuBindGroupLayoutRelease(good_bgl);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a pipeline names an entry point that exists, of the compute stage, or the only one when it names none" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const entries = [_]abi.WgzEntryPoint{
        entry("vs", c.WGPUShaderStage_Vertex, .{ 0, 0, 0 }, &.{}),
        entry("main", compute, .{ 1, 1, 1 }, &.{}),
    };
    var src: Source = undefined;
    src.init(&plain_words, &entries);
    const mod = module(&rig, &src);
    const unnamed = pipelineOf(&rig, mod, null, "");
    try t.expectEqual(@as(usize, 0), rig.errorCount()); // the only compute entry point
    port.wgpuComputePipelineRelease(unnamed);
    const wrong_stage = pipelineOf(&rig, mod, null, "vs");
    try t.expectEqualStrings("In wgpuDeviceCreateComputePipeline: the entry point vs is not of the stage the pipeline needs", rig.lastError());
    port.wgpuComputePipelineRelease(wrong_stage);
    const missing = pipelineOf(&rig, mod, null, "nope");
    try t.expectEqualStrings("In wgpuDeviceCreateComputePipeline: the module has no entry point nope", rig.lastError());
    port.wgpuComputePipelineRelease(missing);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a pipeline refuses an invalid module, a constant, a workgroup above the limits and a module needing a feature the device lacks" {
    var d = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.features.shader_storage_image_extended_formats = false;
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{d} });
    // an invalid module
    var src: Source = undefined;
    src.init(&plain_words, &round_trip_entries);
    src.reflection.version = 9;
    const invalid = module(&rig, &src);
    var bad = pipelineOf(&rig, invalid, null, "main");
    try t.expectEqualStrings("In wgpuDeviceCreateComputePipeline: the shader module is invalid", rig.lastError());
    port.wgpuComputePipelineRelease(bad);
    port.wgpuShaderModuleRelease(invalid);

    // a constant
    const mod = roundTripModule(&rig);
    var withc: c.WGPUComputePipelineDescriptor = .{ .compute = .{ .module = mod, .entryPoint = .{ .data = "main", .length = 4 }, .constantCount = 1 } };
    bad = port.wgpuDeviceCreateComputePipeline(rig.dev, &withc);
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "constants are not supported") != null);
    port.wgpuComputePipelineRelease(bad);
    port.wgpuShaderModuleRelease(mod);

    // a workgroup above the limits
    if (@import("../errors.zig").validation) {
        for ([_][3]u32{ .{ 257, 1, 1 }, .{ 1, 257, 1 }, .{ 1, 1, 65 }, .{ 128, 128, 1 } }) |size| {
            const big = [_]abi.WgzEntryPoint{entry("main", compute, size, &.{})};
            src.init(&plain_words, &big);
            const m = module(&rig, &src);
            bad = pipelineOf(&rig, m, null, "main");
            try t.expect(std.mem.indexOf(u8, rig.lastError(), "workgroup") != null);
            port.wgpuComputePipelineRelease(bad);
            port.wgpuShaderModuleRelease(m);
        }
    }

    // a capability the device lacks
    src.init(&extended_words, &round_trip_entries);
    const needy = module(&rig, &src);
    bad = pipelineOf(&rig, needy, null, "main");
    try t.expectEqualStrings("In wgpuDeviceCreateComputePipeline: the module needs the device feature shaderStorageImageExtendedFormats, which this device lacks", rig.lastError());
    port.wgpuComputePipelineRelease(bad);
    port.wgpuShaderModuleRelease(needy);
    try rig.deinit();
}

test "a module's reflection carries its required features, which a pipeline checks against the device's" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var src: Source = undefined;
    src.init(&plain_words, &round_trip_entries);
    const wanted = [_]c.WGPUFeatureName{@backingInt(abi.Feature.binding_arrays)};
    src.reflection.requires_count = wanted.len;
    src.reflection.requires = &wanted;
    const m = module(&rig, &src);
    const sm = object.cast(@import("../shader.zig").ShaderModule, m, "test");
    try t.expectEqual(object.State.valid, sm.object.state());
    try t.expect(sm.requires.contains(.binding_arrays) and sm.requires.count() == 1);
    const bad = pipelineOf(&rig, m, null, "main");
    try t.expectEqualStrings("In wgpuDeviceCreateComputePipeline: the module requires the feature binding_arrays, which the device was not created with", rig.lastError());
    port.wgpuComputePipelineRelease(bad);
    const errors_before = rig.errorCount();
    object.cast(@import("../device.zig").Device, rig.dev, "test").features.insert(.binding_arrays);
    const good = pipelineOf(&rig, m, null, "main");
    try t.expectEqual(errors_before, rig.errorCount());
    port.wgpuComputePipelineRelease(good);
    port.wgpuShaderModuleRelease(m);

    // A value that names no feature makes the module invalid.
    const unknown = [_]c.WGPUFeatureName{0xbeef};
    src.reflection.requires = &unknown;
    const odd = module(&rig, &src);
    try t.expectEqualStrings("In wgpuDeviceCreateShaderModule: the reflection requires the feature 48879, which names none", rig.lastError());
    port.wgpuShaderModuleRelease(odd);
    try rig.deinit();
}

test "an auto layout has the groups the shader uses, empty ones below, and GetBindGroupLayout returns them" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const resources = [_]abi.WgzResource{ res(2, 0, .read_only_storage_buffer, 8), res(2, 1, .storage_buffer, 4), res(2, 2, .uniform_buffer, 16) };
    const entries = [_]abi.WgzEntryPoint{entry("main", compute, .{ 1, 1, 1 }, &resources)};
    var src: Source = undefined;
    src.init(&plain_words, &entries);
    const mod = module(&rig, &src);
    const p = pipelineOf(&rig, mod, null, "main");
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(i32, 3), fake.seen.live_set_layouts);
    const first = port.wgpuComputePipelineGetBindGroupLayout(p, 0);
    const third = port.wgpuComputePipelineGetBindGroupLayout(p, 2);
    const again = port.wgpuComputePipelineGetBindGroupLayout(p, 2);
    try t.expect(third == again); // the same layout, one more reference
    const l0 = object.cast(layout_mod.BindGroupLayout, first, "test");
    const l2 = object.cast(layout_mod.BindGroupLayout, third, "test");
    try t.expectEqual(@as(usize, 0), l0.entries.len);
    try t.expectEqual(@as(usize, 3), l2.entries.len);
    try t.expectEqual(layout_mod.BufferKind.read_only_storage, l2.entries[0].kind.buffer.kind);
    try t.expectEqual(@as(u64, 8), l2.entries[0].kind.buffer.min_size);
    try t.expectEqual(compute, l2.entries[1].visibility);
    // an index past the layout is a validation error that gives an invalid layout
    const past = port.wgpuComputePipelineGetBindGroupLayout(p, 3);
    try t.expectEqualStrings("In wgpuComputePipelineGetBindGroupLayout: the group index 3 is not below the pipeline layout's 3 groups", rig.lastError());
    try t.expectEqual(object.State.invalid, object.cast(layout_mod.BindGroupLayout, past, "test").object.state());
    for ([_]c.WGPUBindGroupLayout{ first, third, again, past }) |l| port.wgpuBindGroupLayoutRelease(l);
    port.wgpuComputePipelineRelease(p);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "GetBindGroupLayout of an invalid pipeline is an error and an invalid layout" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var src: Source = undefined;
    src.init(&plain_words, &.{});
    const mod = module(&rig, &src);
    const p = pipelineOf(&rig, mod, null, "main");
    const l = port.wgpuComputePipelineGetBindGroupLayout(p, 0);
    try t.expectEqualStrings("In wgpuComputePipelineGetBindGroupLayout: the compute pipeline is invalid", rig.lastError());
    try t.expectEqual(object.State.invalid, object.cast(layout_mod.BindGroupLayout, l, "test").object.state());
    port.wgpuBindGroupLayoutRelease(l);
    port.wgpuComputePipelineRelease(p);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "an auto layout over more bindings of a stage than the limit allows, or a group beyond maxBindGroups, is an error" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var many: [13]abi.WgzResource = undefined;
    for (&many, 0..) |*r, i| r.* = res(0, @intCast(i), .uniform_buffer, 4);
    var entries = [_]abi.WgzEntryPoint{entry("main", compute, .{ 1, 1, 1 }, &many)};
    var src: Source = undefined;
    src.init(&plain_words, &entries);
    var mod = module(&rig, &src);
    var p = pipelineOf(&rig, mod, null, "main");
    if (@import("../errors.zig").validation) try t.expect(std.mem.indexOf(u8, rig.lastError(), "13 uniform buffers") != null);
    port.wgpuComputePipelineRelease(p);
    port.wgpuShaderModuleRelease(mod);

    const far = [_]abi.WgzResource{res(4, 0, .uniform_buffer, 4)};
    entries[0] = entry("main", compute, .{ 1, 1, 1 }, &far);
    src.init(&plain_words, &entries);
    mod = module(&rig, &src);
    p = pipelineOf(&rig, mod, null, "main");
    try t.expectEqualStrings("In wgpuDeviceCreateComputePipeline: group 4 is not below maxBindGroups 4", rig.lastError());
    port.wgpuComputePipelineRelease(p);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

// ---------------------------------------------------------------- bind groups

test "a bind group is a descriptor set written with its buffer ranges" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const bgl = bglOf(&rig, &.{ bglEntry(0, compute, c.WGPUBufferBindingType_Storage), bglEntry(1, compute, c.WGPUBufferBindingType_Uniform) });
    const a = rig.buffer(storage_usage, 256);
    const b = rig.buffer(uniform_usage, 512);
    // the entries may come in any order, and a whole-size binding runs to the end of the buffer
    const g = groupOf(&rig, bgl, &.{ bufEntry(1, b, 256, whole), bufEntry(0, a, 0, 64) });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), fake.seen.set_allocs);
    try t.expectEqual(@as(u32, 2), fake.seen.descriptor_writes);
    try t.expectEqual(@as(u32, 1), fake.seen.descriptor_pool_creates);
    const group = object.cast(@import("../bind_group.zig").BindGroup, g, "test");
    try t.expectEqual(@as(u64, 64), group.bound[0].res.buffer.size);
    try t.expectEqual(@as(u64, 256), group.bound[1].res.buffer.size);
    port.wgpuBindGroupRelease(g);
    try t.expectEqual(@as(u32, 1), fake.seen.set_frees);
    try t.expectEqual(@as(i32, 0), fake.seen.live_sets);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    port.wgpuBindGroupLayoutRelease(bgl);
    try rig.deinit();
}

test "bind group rules: entries against the layout and each buffer binding against its buffer" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const bgl = bglOf(&rig, &.{ bglEntry(0, compute, c.WGPUBufferBindingType_Storage), bglEntry(1, compute, c.WGPUBufferBindingType_Uniform) });
    const s = rig.buffer(storage_usage, 512);
    const u = rig.buffer(uniform_usage, 512);
    const destroyed = rig.buffer(storage_usage, 64);
    port.wgpuBufferDestroy(destroyed);
    var texture_entry = bufEntry(0, null, 0, 0);
    texture_entry.textureView = @ptrFromInt(0x1000); // never read: the entry already fails for having two resources
    texture_entry.buffer = s;
    const Case = struct { entries: []const c.WGPUBindGroupEntry, text: []const u8, validation_only: bool = false };
    const cases = [_]Case{
        .{ .entries = &.{bufEntry(0, s, 0, whole)}, .text = "the layout has 2 bindings and 1 entries" },
        .{ .entries = &.{ bufEntry(0, s, 0, whole), bufEntry(5, u, 0, whole) }, .text = "binding 5, which the layout does not have" },
        .{ .entries = &.{ bufEntry(0, s, 0, whole), bufEntry(0, s, 0, whole) }, .text = "binding 0 is given twice" },
        .{ .entries = &.{ bufEntry(0, null, 0, 0), bufEntry(1, u, 0, whole) }, .text = "exactly one of buffer, sampler and textureView" },
        .{ .entries = &.{ texture_entry, bufEntry(1, u, 0, whole) }, .text = "exactly one of buffer, sampler and textureView" },
        .{ .entries = &.{ bufEntry(0, destroyed, 0, whole), bufEntry(1, u, 0, whole) }, .text = "the buffer was destroyed" },
        .{ .entries = &.{ bufEntry(0, s, 1024, whole), bufEntry(1, u, 0, whole) }, .text = "the offset 1024 is past the buffer's 512 bytes" },
        .{ .entries = &.{ bufEntry(0, s, 256, 512), bufEntry(1, u, 0, whole) }, .text = "runs past the buffer's 512 bytes" },
        .{ .entries = &.{ bufEntry(0, s, 512, whole), bufEntry(1, u, 0, whole) }, .text = "the range is empty" },
        .{ .entries = &.{ bufEntry(0, u, 0, whole), bufEntry(1, u, 0, whole) }, .text = "lacks the STORAGE usage", .validation_only = true },
        .{ .entries = &.{ bufEntry(0, s, 0, whole), bufEntry(1, s, 0, whole) }, .text = "lacks the UNIFORM usage", .validation_only = true },
        .{ .entries = &.{ bufEntry(0, s, 4, whole), bufEntry(1, u, 0, whole) }, .text = "not a multiple of", .validation_only = true },
    };
    for (cases) |case| {
        if (case.validation_only and !@import("../errors.zig").validation) continue;
        const before = rig.errorCount();
        const g = groupOf(&rig, bgl, case.entries);
        try t.expectEqual(before + 1, rig.errorCount());
        try t.expect(std.mem.indexOf(u8, rig.lastError(), case.text) != null);
        try t.expectEqual(object.State.invalid, object.cast(@import("../bind_group.zig").BindGroup, g, "test").object.state());
        port.wgpuBindGroupRelease(g);
    }
    try t.expectEqual(@as(u32, 0), fake.seen.set_allocs);

    // a buffer where the layout has a sampler or a texture
    const smp_bgl = bglOf(&rig, &.{.{ .binding = 0, .visibility = compute, .sampler = .{ .type = c.WGPUSamplerBindingType_Filtering } }});
    var smp: c.WGPUBindGroupEntry = bufEntry(0, u, 0, whole);
    var g = groupOf(&rig, smp_bgl, &.{smp});
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "binding 0 is a sampler binding but no sampler was given") != null);
    port.wgpuBindGroupRelease(g);
    const tex_bgl = bglOf(&rig, &.{.{ .binding = 0, .visibility = compute, .texture = .{ .sampleType = c.WGPUTextureSampleType_Float, .viewDimension = c.WGPUTextureViewDimension_2D } }});
    smp = bufEntry(0, u, 0, whole);
    g = groupOf(&rig, tex_bgl, &.{smp});
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "binding 0 is a texture binding but no texture view was given") != null);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(smp_bgl);
    port.wgpuBindGroupLayoutRelease(tex_bgl);

    // the layout of another device, and an invalid layout
    var second: Second = .{};
    const foreign = bglOf(second.init(&rig), &.{});
    g = groupOf(&rig, foreign, &.{});
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "another device") != null);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(foreign);
    second.deinit();
    const invalid = bglOf(&rig, &.{ bglEntry(0, compute, c.WGPUBufferBindingType_Uniform), bglEntry(0, compute, c.WGPUBufferBindingType_Uniform) });
    g = groupOf(&rig, invalid, &.{});
    try t.expectEqualStrings("In wgpuDeviceCreateBindGroup: the bind group layout is invalid", rig.lastError());
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(invalid);

    port.wgpuBufferRelease(destroyed);
    port.wgpuBufferRelease(s);
    port.wgpuBufferRelease(u);
    port.wgpuBindGroupLayoutRelease(bgl);
    try rig.deinit();
}

test "a minimum binding size in the layout is held to by the range" {
    if (!@import("../errors.zig").validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    var e = bglEntry(0, compute, c.WGPUBufferBindingType_Storage);
    e.buffer.minBindingSize = 64;
    const bgl = bglOf(&rig, &.{e});
    const buf = rig.buffer(storage_usage, 256);
    const small = groupOf(&rig, bgl, &.{bufEntry(0, buf, 0, 32)});
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "below the layout's minimum binding size 64") != null);
    port.wgpuBindGroupRelease(small);
    const ok = groupOf(&rig, bgl, &.{bufEntry(0, buf, 0, 64)});
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    port.wgpuBindGroupRelease(ok);
    port.wgpuBufferRelease(buf);
    port.wgpuBindGroupLayoutRelease(bgl);
    try rig.deinit();
}

test "descriptor pools grow when full, sets go back to the pool they came from, and pools go with the device" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const bgl = bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Storage)});
    const buf = rig.buffer(storage_usage, 64);
    var groups: [100]c.WGPUBindGroup = undefined;
    for (&groups) |*g| g.* = groupOf(&rig, bgl, &.{bufEntry(0, buf, 0, whole)});
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // 32 sets, then 64 (the second pool is twice the first), then a third for the last four
    try t.expectEqual(@as(u32, 3), fake.seen.descriptor_pool_creates);
    try t.expectEqual(@as(u32, 100), fake.seen.set_allocs);
    // a freed set is reused (the newest pool with room takes it) before a new pool is made
    for (groups[0..40]) |g| port.wgpuBindGroupRelease(g);
    try t.expectEqual(@as(u32, 40), fake.seen.set_frees);
    const again = groupOf(&rig, bgl, &.{bufEntry(0, buf, 0, whole)});
    try t.expectEqual(@as(u32, 3), fake.seen.descriptor_pool_creates);
    port.wgpuBindGroupRelease(again);
    for (groups[40..]) |g| port.wgpuBindGroupRelease(g);
    try t.expectEqual(@as(i32, 0), fake.seen.live_sets);
    try t.expectEqual(@as(i32, 3), fake.seen.live_descriptor_pools); // empty pools stay until the device goes
    port.wgpuBufferRelease(buf);
    port.wgpuBindGroupLayoutRelease(bgl);
    try rig.deinit(); // expectNothingLive: no pool is left
}

test "a pool that answers FRAGMENTED_POOL despite its room is passed over for a new one, and the group is made" {
    var rig: Rig = undefined;
    try rig.init(.{ .fragment_set_allocs = &.{ 1, 3 } });
    const bgl = bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Storage)});
    const buf = rig.buffer(storage_usage, 64);
    var groups: [3]c.WGPUBindGroup = undefined;
    for (&groups) |*g| g.* = groupOf(&rig, bgl, &.{bufEntry(0, buf, 0, whole)});
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 3), fake.seen.set_allocs);
    try t.expectEqual(@as(u32, 5), fake.seen.set_alloc_calls);
    // each refusal adds a pool, and a pool that refused is not asked again while it holds what it holds
    try t.expectEqual(@as(u32, 3), fake.seen.descriptor_pool_creates);
    for (groups) |g| port.wgpuBindGroupRelease(g);
    // once its sets are back it takes sets again
    const again = groupOf(&rig, bgl, &.{bufEntry(0, buf, 0, whole)});
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 3), fake.seen.descriptor_pool_creates);
    port.wgpuBindGroupRelease(again);
    port.wgpuBufferRelease(buf);
    port.wgpuBindGroupLayoutRelease(bgl);
    try rig.deinit();
}

test "a layout with many descriptors is one set written once per binding, and the empty layout takes a set too" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var entries: [12]c.WGPUBindGroupLayoutEntry = undefined;
    var given: [12]c.WGPUBindGroupEntry = undefined;
    const buf = rig.buffer(storage_usage | c.WGPUBufferUsage_Uniform, 256);
    for (&entries, &given, 0..) |*e, *g, i| {
        e.* = bglEntry(@intCast(i), compute, c.WGPUBufferBindingType_Uniform);
        g.* = bufEntry(@intCast(i), buf, 0, 16);
    }
    const bgl = bglOf(&rig, &entries);
    const g = groupOf(&rig, bgl, &given);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 128), fake.seen.last_pool_sizes[vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER]); // four a set, 32 sets
    try t.expectEqual(@as(u32, 12), fake.seen.descriptor_writes);
    port.wgpuBindGroupRelease(g);
    const empty = bglOf(&rig, &.{});
    const eg = groupOf(&rig, empty, &.{});
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuBindGroupRelease(eg);
    port.wgpuBindGroupLayoutRelease(empty);
    port.wgpuBufferRelease(buf);
    port.wgpuBindGroupLayoutRelease(bgl);
    try rig.deinit();
}

test "a null array with a count of 0 is empty: a bind group layout, a bind group and a pipeline layout" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const bgl = port.wgpuDeviceCreateBindGroupLayout(rig.dev, &.{ .entryCount = 0, .entries = null });
    const g = port.wgpuDeviceCreateBindGroup(rig.dev, &.{ .layout = bgl, .entryCount = 0, .entries = null });
    const pl = port.wgpuDeviceCreatePipelineLayout(rig.dev, &.{ .bindGroupLayoutCount = 0, .bindGroupLayouts = null });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(bgl);
    try rig.deinit();
}

// ---------------------------------------------------------------- compute passes

test "a dispatch runs the shader over the bound buffer: bindings reach the fake GPU as the pass set them" {
    var rig: Rig = undefined;
    try rig.init(.{});
    fake.config.on_dispatch = doubleHook;
    const r = Round.init(&rig);
    var input: [32]u32 = undefined;
    for (&input, 0..) |*v, i| v.* = @intCast(i);
    rig.write(r.buf, 0, std.mem.sliceAsBytes(&input));
    dispatchOnce(&rig, r, 4);
    tt.poll(&rig);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), gpu.log.dispatches);
    try t.expectEqual([3]u32{ 4, 1, 1 }, gpu.log.dispatch_log[0].count);
    try t.expectEqual(@as(u32, 1), fake.seen.pipeline_binds);
    try t.expectEqual(@as(u32, 1), fake.seen.set_binds);
    // the write (a copy from staging) is made visible to the shader
    try t.expect(gpu.log.dispatch_log[0].barrier);
    try t.expect(gpu.log.dispatch_log[0].dst_stage & vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT != 0);
    // read it back: copy to a mappable buffer
    const rb = rig.buffer(c.WGPUBufferUsage_MapRead | c.WGPUBufferUsage_CopyDst, 128);
    rig.copy(r.buf, 0, rb, 0, 128);
    var rec: bt.MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 128, &rec, process);
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), rec.status);
    const out = std.mem.bytesAsSlice(u32, Rig.bytes(rb, 0, 128).?);
    for (out, 0..) |v, i| try t.expectEqual(@as(u32, @intCast(i * 2 + 1)), v);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(rb);
    r.deinit();
    try rig.deinit();
}

test "dispatches are separate usage scopes: a write is made visible to the next dispatch, reads need nothing" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = roundTripModule(&rig);
    var ro_resources = [_]abi.WgzResource{res(0, 0, .read_only_storage_buffer, 4)};
    var ro_entries = [_]abi.WgzEntryPoint{entry("main", compute, .{ 8, 1, 1 }, &ro_resources)};
    var src: Source = undefined;
    src.init(&plain_words, &ro_entries);
    const ro_mod = module(&rig, &src);
    const rw_pipe = pipelineOf(&rig, mod, null, "main");
    const ro_pipe = pipelineOf(&rig, ro_mod, null, "main");
    const rw_bgl = port.wgpuComputePipelineGetBindGroupLayout(rw_pipe, 0);
    const ro_bgl = port.wgpuComputePipelineGetBindGroupLayout(ro_pipe, 0);
    const buf = rig.buffer(storage_usage, 64);
    const rw_group = groupOf(&rig, rw_bgl, &.{bufEntry(0, buf, 0, whole)});
    const ro_group = groupOf(&rig, ro_bgl, &.{bufEntry(0, buf, 0, whole)});
    rig.write(buf, 0, &@as([16]u8, @splat(1)));
    tt.poll(&rig);

    // write, write, read, read in one pass
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, rw_pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, rw_group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 2, 1, 1);
    port.wgpuComputePassEncoderSetPipeline(pass, ro_pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, ro_group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 3, 1, 1);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 4, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expect(finishSubmit(&rig, enc));
    tt.poll(&rig);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 4), gpu.log.dispatches);
    const log = gpu.log.dispatch_log;
    try t.expect(log[0].barrier); // after the host write's copy
    try t.expect(log[1].barrier); // write after write
    try t.expect(log[1].src_access & vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT != 0);
    try t.expect(log[2].barrier); // read after write
    try t.expect(!log[3].barrier); // read after read
    // the pipeline and the sets were bound only when they changed
    try t.expectEqual(@as(u32, 2), fake.seen.pipeline_binds);
    try t.expectEqual(@as(u32, 2), fake.seen.set_binds);

    port.wgpuBindGroupRelease(rw_group);
    port.wgpuBindGroupRelease(ro_group);
    port.wgpuBufferRelease(buf);
    port.wgpuBindGroupLayoutRelease(rw_bgl);
    port.wgpuBindGroupLayoutRelease(ro_bgl);
    port.wgpuComputePipelineRelease(rw_pipe);
    port.wgpuComputePipelineRelease(ro_pipe);
    port.wgpuShaderModuleRelease(mod);
    port.wgpuShaderModuleRelease(ro_mod);
    try rig.deinit();
}

test "a uniform and a storage buffer are used by their own stage and access, and a group is rebound when the pipeline's layout changes" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const resources = [_]abi.WgzResource{ res(0, 0, .uniform_buffer, 16), res(1, 0, .storage_buffer, 4) };
    const entries = [_]abi.WgzEntryPoint{entry("main", compute, .{ 1, 1, 1 }, &resources)};
    var src: Source = undefined;
    src.init(&plain_words, &entries);
    const mod = module(&rig, &src);
    const pipe = pipelineOf(&rig, mod, null, "main");
    const bgl0 = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
    const bgl1 = port.wgpuComputePipelineGetBindGroupLayout(pipe, 1);
    const ub = rig.buffer(uniform_usage, 64);
    const sb = rig.buffer(storage_usage, 64);
    const g0 = groupOf(&rig, bgl0, &.{bufEntry(0, ub, 0, 16)});
    const g1 = groupOf(&rig, bgl1, &.{bufEntry(0, sb, 0, whole)});
    rig.write(ub, 0, &@as([16]u8, @splat(1)));
    rig.write(sb, 0, &@as([16]u8, @splat(2)));
    tt.poll(&rig);
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, g0, 0, null);
    port.wgpuComputePassEncoderSetBindGroup(pass, 1, g1, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expect(finishSubmit(&rig, enc));
    tt.poll(&rig);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 2), fake.seen.set_binds);
    try t.expect(gpu.log.dispatch_log[0].barrier);
    try t.expect(gpu.log.dispatch_log[0].dst_access & vc.VK_ACCESS_2_UNIFORM_READ_BIT != 0);
    // both buffers were written by the host's copies: one barrier does for both
    try t.expect(gpu.log.dispatch_log[0].dst_access & vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT != 0);

    // a second pass starts with nothing bound: the same pipeline and groups are bound again
    const enc2 = rig.encoder();
    const pass2 = port.wgpuCommandEncoderBeginComputePass(enc2, null);
    port.wgpuComputePassEncoderSetPipeline(pass2, pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass2, 0, g0, 0, null);
    port.wgpuComputePassEncoderSetBindGroup(pass2, 1, g1, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass2, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass2);
    port.wgpuComputePassEncoderRelease(pass2);
    try t.expect(finishSubmit(&rig, enc2));
    tt.poll(&rig);
    try t.expectEqual(@as(u32, 4), fake.seen.set_binds);
    try t.expectEqual(@as(u32, 2), fake.seen.pipeline_binds);

    port.wgpuBindGroupRelease(g0);
    port.wgpuBindGroupRelease(g1);
    port.wgpuBufferRelease(ub);
    port.wgpuBufferRelease(sb);
    port.wgpuBindGroupLayoutRelease(bgl0);
    port.wgpuBindGroupLayoutRelease(bgl1);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a dispatch of no workgroups is valid and records nothing, and a bind group may be set before the pipeline" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const r = Round.init(&rig);
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, r.group, 0, null);
    port.wgpuComputePassEncoderSetPipeline(pass, r.pipe);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 0, 1, 1);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 0, 1);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 0);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expect(finishSubmit(&rig, enc));
    tt.poll(&rig);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), gpu.log.dispatches);
    r.deinit();
    try rig.deinit();
}

test "a compute pass locks its encoder, and ending twice, releasing without ending and a timestamp are errors" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(tt.buf_src | tt.buf_dst, 16);
    const b = rig.buffer(tt.buf_src | tt.buf_dst, 16);

    var enc = rig.encoder();
    var pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 16);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuCommandEncoderCopyBufferToBuffer: the encoder is locked by a compute pass that has not ended", finishError(&rig, enc));

    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a compute pass has not ended", finishErrorKeeping(&rig, enc, pass));

    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuComputePassEncoderEnd: the pass has already ended", finishError(&rig, enc));

    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderRelease(pass); // never ended
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a compute pass was released without ending", finishError(&rig, enc));

    enc = rig.encoder();
    var ts: c.WGPUPassTimestampWrites = .{};
    const with_ts: c.WGPUComputePassDescriptor = .{ .timestampWrites = &ts };
    pass = port.wgpuCommandEncoderBeginComputePass(enc, &with_ts);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the timestamp writes name no query set", finishError(&rig, enc));

    // a pass begun on an encoder that already failed, or finished, is dead and swallows its commands
    enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 8, 16); // runs past the destination: the encoder's first error, whatever the validation
    pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expect(std.mem.indexOf(u8, finishError(&rig, enc), "runs past the destination buffer") != null);

    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

fn finishError(rig: *Rig, enc: c.WGPUCommandEncoder) []const u8 {
    const before = rig.errorCount();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    return if (rig.errorCount() == before) "" else rig.lastError();
}

/// As `finishError`, with the open `pass` released afterwards (finishing with a pass open is the error under test).
fn finishErrorKeeping(rig: *Rig, enc: c.WGPUCommandEncoder, pass: c.WGPUComputePassEncoder) []const u8 {
    const text = finishError(rig, enc);
    port.wgpuComputePassEncoderRelease(pass);
    return text;
}

test "dispatch rules: a pipeline, every group the layout needs, matching layouts, the dispatch limit and the usage scope" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const r = Round.init(&rig);
    const validation = @import("../errors.zig").validation;

    // no pipeline
    var enc = rig.encoder();
    var pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuComputePassEncoderDispatchWorkgroups: no pipeline is set", finishError(&rig, enc));

    // no group
    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, r.pipe);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuComputePassEncoderDispatchWorkgroups: bind group 0 is not set", finishError(&rig, enc));

    if (validation) {
        // a group of another layout
        const other_bgl = bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Uniform)});
        const ub = rig.buffer(uniform_usage, 16);
        const other = groupOf(&rig, other_bgl, &.{bufEntry(0, ub, 0, whole)});
        enc = rig.encoder();
        pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
        port.wgpuComputePassEncoderSetPipeline(pass, r.pipe);
        port.wgpuComputePassEncoderSetBindGroup(pass, 0, other, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
        port.wgpuComputePassEncoderEnd(pass);
        port.wgpuComputePassEncoderRelease(pass);
        try t.expect(std.mem.indexOf(u8, finishError(&rig, enc), "is not the one the pipeline layout has at that index") != null);
        port.wgpuBindGroupRelease(other);
        port.wgpuBufferRelease(ub);
        port.wgpuBindGroupLayoutRelease(other_bgl);

        // too many workgroups
        enc = rig.encoder();
        pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
        port.wgpuComputePassEncoderSetPipeline(pass, r.pipe);
        port.wgpuComputePassEncoderSetBindGroup(pass, 0, r.group, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroups(pass, 65536, 1, 1);
        port.wgpuComputePassEncoderEnd(pass);
        port.wgpuComputePassEncoderRelease(pass);
        try t.expect(std.mem.indexOf(u8, finishError(&rig, enc), "above maxComputeWorkgroupsPerDimension 65535") != null);

        // one buffer bound twice, once written
        const two_res = [_]abi.WgzResource{ res(0, 0, .storage_buffer, 4), res(0, 1, .read_only_storage_buffer, 4) };
        const two_entries = [_]abi.WgzEntryPoint{entry("main", compute, .{ 1, 1, 1 }, &two_res)};
        var src: Source = undefined;
        src.init(&plain_words, &two_entries);
        const mod = module(&rig, &src);
        const pipe = pipelineOf(&rig, mod, null, "main");
        const bgl = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
        const buf = rig.buffer(storage_usage, 512);
        const both = groupOf(&rig, bgl, &.{ bufEntry(0, buf, 0, 16), bufEntry(1, buf, 256, 16) });
        enc = rig.encoder();
        pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
        port.wgpuComputePassEncoderSetPipeline(pass, pipe);
        port.wgpuComputePassEncoderSetBindGroup(pass, 0, both, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
        port.wgpuComputePassEncoderEnd(pass);
        port.wgpuComputePassEncoderRelease(pass);
        try t.expect(std.mem.indexOf(u8, finishError(&rig, enc), "writes a buffer that binding 1 of group 0 also binds") != null);
        port.wgpuBindGroupRelease(both);
        port.wgpuBufferRelease(buf);
        port.wgpuBindGroupLayoutRelease(bgl);
        port.wgpuComputePipelineRelease(pipe);
        port.wgpuShaderModuleRelease(mod);
    }
    r.deinit();
    try rig.deinit();
}

test "pass command rules: group index, dynamic offsets, invalid and foreign objects, commands after the end" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const r = Round.init(&rig);
    const bad_group = groupOf(&rig, r.bgl, &.{bufEntry(0, r.buf, 4096, whole)});
    var bad_src: Source = undefined;
    bad_src.init(&plain_words, &.{});
    const empty_mod = module(&rig, &bad_src);
    const bad_pipe = pipelineOf(&rig, empty_mod, null, "main");
    var second: Second = .{};
    const foreign = Round.init(second.init(&rig));

    const Case = struct { what: enum { index, offsets, invalid_group, invalid_pipeline, foreign_group, foreign_pipeline }, text: []const u8 };
    const cases = [_]Case{
        .{ .what = .index, .text = "the group index 4 is not below maxBindGroups 4" },
        .{ .what = .offsets, .text = "dynamic offsets are not supported" },
        .{ .what = .invalid_group, .text = "the bind group is invalid" },
        .{ .what = .invalid_pipeline, .text = "the compute pipeline is invalid" },
        .{ .what = .foreign_group, .text = "bind group belongs to another device" },
        .{ .what = .foreign_pipeline, .text = "pipeline belongs to another device" },
    };
    for (cases) |case| {
        const enc = rig.encoder();
        const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
        const offsets = [_]u32{0};
        switch (case.what) {
            .index => port.wgpuComputePassEncoderSetBindGroup(pass, 4, r.group, 0, null),
            .offsets => port.wgpuComputePassEncoderSetBindGroup(pass, 0, r.group, 1, &offsets),
            .invalid_group => port.wgpuComputePassEncoderSetBindGroup(pass, 0, bad_group, 0, null),
            .invalid_pipeline => port.wgpuComputePassEncoderSetPipeline(pass, bad_pipe),
            .foreign_group => port.wgpuComputePassEncoderSetBindGroup(pass, 0, foreign.group, 0, null),
            .foreign_pipeline => port.wgpuComputePassEncoderSetPipeline(pass, foreign.pipe),
        }
        port.wgpuComputePassEncoderEnd(pass);
        port.wgpuComputePassEncoderRelease(pass);
        try t.expect(std.mem.indexOf(u8, finishError(&rig, enc), case.text) != null);
    }

    // commands after the end
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderSetPipeline(pass, r.pipe);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuComputePassEncoderSetPipeline: the pass has already ended", finishError(&rig, enc));

    foreign.deinit();
    port.wgpuComputePipelineRelease(bad_pipe);
    port.wgpuShaderModuleRelease(empty_mod);
    port.wgpuBindGroupRelease(bad_group);
    second.deinit();
    r.deinit();
    try rig.deinit();
}

test "a submit with a bind group whose buffer was destroyed or is mapped is an error that submits nothing" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const r = Round.init(&rig);
    // destroyed
    var enc = rig.encoder();
    var pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, r.pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, r.group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    var cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuBufferDestroy(r.buf);
    // a buffer destroyed after the group's checks but before its set is written (another thread's destroy) fails the group
    const g = object.cast(bind_group_mod.BindGroup, r.group, "test");
    try t.expectError(error.Invalid, g.write(g.layout.?, g.bound));
    var submits = fake.seen.submits;
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expectEqualStrings("In wgpuQueueSubmit: a bind group binds a buffer, but the buffer was destroyed", rig.lastError());
    try t.expectEqual(submits, fake.seen.submits);
    port.wgpuCommandBufferRelease(cb);
    r.deinit();

    // mapped
    const mod = roundTripModule(&rig);
    const pipe = pipelineOf(&rig, mod, null, "main");
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
    const mapped = rig.mappedBuffer(storage_usage, 64);
    const group = groupOf(&rig, bgl, &.{bufEntry(0, mapped, 0, whole)});
    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    submits = fake.seen.submits;
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expectEqualStrings("In wgpuQueueSubmit: a bind group binds a buffer that is mapped or has a map pending", rig.lastError());
    try t.expectEqual(submits, fake.seen.submits);
    port.wgpuBufferUnmap(mapped);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb}); // the same buffer, unmapped, goes
    tt.poll(&rig);
    try t.expectEqual(@as(u32, 1), gpu.log.dispatches);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuBindGroupRelease(group);
    port.wgpuBufferRelease(mapped);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a pipeline, group and buffer released while their dispatch is still running live until it retires" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    fake.config.on_dispatch = doubleHook;
    const r = Round.init(&rig);
    dispatchOnce(&rig, r, 1);
    // the app lets go of everything; the submission holds what it uses
    r.deinit();
    try t.expectEqual(@as(i32, 1), fake.seen.live_pipelines);
    try t.expectEqual(@as(i32, 1), fake.seen.live_sets);
    fake.config.counter_value = 99; // the GPU finishes
    tt.poll(&rig);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipelines);
    try t.expectEqual(@as(i32, 0), fake.seen.live_sets);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try rig.deinit();
}

// ---------------------------------------------------------------- failures

/// Everything slice b does, once; every call may fail and nothing may leak or crash.
pub fn scenario(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var config = cfg;
    config.devices = &.{bt.discrete()};
    fake.reset(config);
    const inst = try instance_mod.Instance.create(parent, false, fake.source(), .{});
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    inst.processEvents();
    if (ar.status != c.WGPURequestAdapterStatus_Success) return;
    const adapter = ar.adapterPtr();
    defer object.release(adapter);
    var dr: dt.DeviceResult = .{};
    const desc = dr.descriptor(process);
    _ = adapter.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    if (dr.status != c.WGPURequestDeviceStatus_Success) return;
    const device = dr.devicePtr();
    defer device.releasePublic();
    const dev = object.handleOf(c.WGPUDevice, device);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);

    var src: Source = undefined;
    src.init(&plain_words, &round_trip_entries);
    const mod = port.wgpuDeviceCreateShaderModule(dev, &src.desc) orelse return;
    defer port.wgpuShaderModuleRelease(mod);
    const auto_desc: c.WGPUComputePipelineDescriptor = .{ .compute = .{ .module = mod, .entryPoint = .{ .data = "main", .length = 4 } } };
    const auto_pipe = port.wgpuDeviceCreateComputePipeline(dev, &auto_desc) orelse return;
    defer port.wgpuComputePipelineRelease(auto_pipe);
    const entries = [_]c.WGPUBindGroupLayoutEntry{bglEntry(0, compute, c.WGPUBufferBindingType_Storage)};
    const bgl_desc: c.WGPUBindGroupLayoutDescriptor = .{ .entryCount = 1, .entries = &entries };
    const bgl = port.wgpuDeviceCreateBindGroupLayout(dev, &bgl_desc) orelse return;
    defer port.wgpuBindGroupLayoutRelease(bgl);
    const pl_desc: c.WGPUPipelineLayoutDescriptor = .{ .bindGroupLayoutCount = 1, .bindGroupLayouts = &[_]c.WGPUBindGroupLayout{bgl} };
    const pl = port.wgpuDeviceCreatePipelineLayout(dev, &pl_desc) orelse return;
    defer port.wgpuPipelineLayoutRelease(pl);
    const explicit_desc: c.WGPUComputePipelineDescriptor = .{ .layout = pl, .compute = .{ .module = mod, .entryPoint = .{ .data = "main", .length = 4 } } };
    const explicit = port.wgpuDeviceCreateComputePipeline(dev, &explicit_desc) orelse return;
    defer port.wgpuComputePipelineRelease(explicit);
    const auto_bgl = port.wgpuComputePipelineGetBindGroupLayout(auto_pipe, 0) orelse return;
    defer port.wgpuBindGroupLayoutRelease(auto_bgl);
    const buf_d: c.WGPUBufferDescriptor = .{ .usage = storage_usage, .size = 128 };
    const buf = port.wgpuDeviceCreateBuffer(dev, &buf_d) orelse return;
    defer port.wgpuBufferRelease(buf);
    const group_entries = [_]c.WGPUBindGroupEntry{bufEntry(0, buf, 0, whole)};
    const g_desc: c.WGPUBindGroupDescriptor = .{ .layout = auto_bgl, .entryCount = 1, .entries = &group_entries };
    const group = port.wgpuDeviceCreateBindGroup(dev, &g_desc) orelse return;
    defer port.wgpuBindGroupRelease(group);

    port.wgpuQueueWriteBuffer(queue, buf, 0, "abcdefgh", 8);
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return;
    defer port.wgpuCommandEncoderRelease(enc);
    if (port.wgpuCommandEncoderBeginComputePass(enc, null)) |pass| {
        port.wgpuComputePassEncoderSetPipeline(pass, auto_pipe);
        port.wgpuComputePassEncoderSetBindGroup(pass, 0, group, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroups(pass, 2, 1, 1);
        port.wgpuComputePassEncoderDispatchWorkgroups(pass, 2, 1, 1);
        port.wgpuComputePassEncoderEnd(pass);
        port.wgpuComputePassEncoderRelease(pass);
    }
    if (port.wgpuCommandEncoderFinish(enc, null)) |cb| {
        defer port.wgpuCommandBufferRelease(cb);
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    }
    _ = port.wgpuDevicePoll(dev, 1, null);
    inst.processEvents();
}

test "a Vulkan failure at any call of the compute paths ends cleanly and leaks nothing, whatever the call returns" {
    for ([_]vc.VkResult{ vc.VK_ERROR_OUT_OF_DEVICE_MEMORY, vc.VK_ERROR_DEVICE_LOST }) |result| {
        var k: u32 = 0;
        while (true) : (k += 1) {
            try scenario(std.heap.page_allocator, .{ .fail_at = k, .fail_result = result });
            try bt.expectNothingLive();
            if (!fake.seen.failed_a_call) break;
            try t.expect(k < 300);
        }
        try t.expect(k > 20);
    }
}

test "a host allocation failure at any point of the compute paths ends cleanly and leaks nothing" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: bt.FailOnce = .{ .backing = t.allocator, .fail_at = k };
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 1500);
    }
    try t.expect(k > 40);
}

test "once the host is out of memory for good, the compute paths still end cleanly" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.has_induced_failure) break;
        try t.expect(k < 1500);
    }
    try t.expect(k > 20);
}

test "a failDriver creation fault makes each object of the slice invalid with an out-of-memory error, and the next one works" {
    fault.reset();
    defer fault.reset();
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = roundTripModule(&rig);
    const bgl = bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Storage)});
    const buf = rig.buffer(storage_usage, 64);
    const Made = enum { shader_module, bind_group_layout, pipeline_layout, bind_group, compute_pipeline };
    for (std.enums.values(Made)) |what| {
        for ([_]bool{ true, false }) |armed| {
            const pl = if (what == .compute_pipeline) plOf(&rig, &.{bgl}) else null;
            fault.reset();
            const before = rig.errorCount();
            if (armed) fault.failDriver(.create_object, 0);
            switch (what) {
                .shader_module => port.wgpuShaderModuleRelease(roundTripModule(&rig)),
                .bind_group_layout => port.wgpuBindGroupLayoutRelease(bglOf(&rig, &.{bglEntry(0, compute, c.WGPUBufferBindingType_Uniform)})),
                .pipeline_layout => port.wgpuPipelineLayoutRelease(plOf(&rig, &.{bgl})),
                .bind_group => port.wgpuBindGroupRelease(groupOf(&rig, bgl, &.{bufEntry(0, buf, 0, whole)})),
                .compute_pipeline => port.wgpuComputePipelineRelease(pipelineOf(&rig, mod, pl, "main")),
            }
            try t.expectEqual(armed, fault.driverInjected());
            try t.expectEqual(before + @intFromBool(armed), rig.errorCount());
            if (pl) |l| port.wgpuPipelineLayoutRelease(l);
        }
    }
    // an auto layout makes a bind group layout and a pipeline layout before the pipeline: each of the three may fail
    for (0..3) |n| {
        fault.reset();
        const before = rig.errorCount();
        fault.failDriver(.create_object, n);
        port.wgpuComputePipelineRelease(pipelineOf(&rig, mod, null, "main"));
        try t.expect(fault.driverInjected());
        try t.expectEqual(before + 1, rig.errorCount());
    }
    port.wgpuBufferRelease(buf);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a lost device makes the compute objects invalid without a word, and its submit does nothing" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const r = Round.init(&rig);
    fault.reset();
    defer fault.reset();
    fault.failDriver(.queue_submit, 0);
    dispatchOnce(&rig, r, 1);
    try t.expect(rig.device.isLost());
    const errors = rig.errorCount();
    port.wgpuShaderModuleRelease(roundTripModule(&rig));
    port.wgpuBindGroupLayoutRelease(bglOf(&rig, &.{}));
    port.wgpuPipelineLayoutRelease(plOf(&rig, &.{}));
    port.wgpuBindGroupRelease(groupOf(&rig, r.bgl, &.{bufEntry(0, r.buf, 0, whole)}));
    port.wgpuComputePipelineRelease(pipelineOf(&rig, r.mod, null, "main"));
    try t.expectEqual(errors, rig.errorCount());
    r.deinit();
    try rig.deinit();
}

test "a device lost while a compute object is being made is reported once, and the object is invalid" {
    var rig: Rig = undefined;
    try rig.init(.{});
    fake.config.fail_result = vc.VK_ERROR_DEVICE_LOST;
    fake.config.fail_at = fake.seen.counted_calls;
    const m = roundTripModule(&rig);
    try t.expect(rig.device.isLost());
    try t.expectEqual(object.State.invalid, object.cast(@import("../shader.zig").ShaderModule, m, "test").object.state());
    port.wgpuShaderModuleRelease(m);
    rig.pump();
    try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
    try rig.deinit();
}
