//! Compute pipelines (`docs/design/vulkan-backend.md`, "Shaders"): the entry point is found in the module's reflection, a pipeline
//! with `layout: auto` gets the layout derived from the entry point's resources, and an explicit layout is checked against them.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const hal = @import("hal.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const layout_mod = @import("layout.zig");
const shader_mod = @import("shader.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;
const ShaderModule = shader_mod.ShaderModule;
const PipelineLayout = layout_mod.PipelineLayout;
const BindGroupLayout = layout_mod.BindGroupLayout;

/// Why a compute entry point's workgroup size is more than `limits` allow, or null.
pub fn workgroupProblem(size: [3]u32, limits: *const c.WGPULimits) ?events.Message {
    const max = [3]u32{ limits.maxComputeWorkgroupSizeX, limits.maxComputeWorkgroupSizeY, limits.maxComputeWorkgroupSizeZ };
    const axes = "XYZ";
    for (size, max, axes) |n, m, axis| {
        if (n > m) return .print("the workgroup size {d} on {c} is above maxComputeWorkgroupSize{c} {d}", .{ n, axis, axis, m });
    }
    const invocations = @as(u64, size[0]) * size[1] * size[2];
    if (invocations > limits.maxComputeInvocationsPerWorkgroup) return .print("the workgroup has {d} invocations, above maxComputeInvocationsPerWorkgroup {d}", .{ invocations, limits.maxComputeInvocationsPerWorkgroup });
    return null;
}

/// A stage of a pipeline and its entry point.
pub const StageEntry = struct {
    /// One `WGPUShaderStage` bit.
    stage: u64,
    entry: *const shader_mod.EntryPoint,
};

/// The layout `handle` names, checked against what the entry points of `stages` use, for the creation `op`. One new reference.
pub fn explicitLayout(dev: *Device, comptime op: []const u8, handle: c.WGPUPipelineLayout, stages: []const StageEntry) error{Invalid}!*PipelineLayout {
    const l = object.cast(PipelineLayout, handle, op);
    if (l.device != dev) return invalid(dev, op, "the pipeline layout belongs to another device", .{});
    if (l.stateProblem()) |m| return invalid(dev, op, "{s}", .{m});
    // Kept in every build: a shader reading past the layout's push constants or root constants is undefined.
    for (stages) |s| if (s.entry.immediate_size > l.immediate_size) {
        return invalid(dev, op, "the entry point {s} reads {d} bytes of immediates, above the pipeline layout's immediate size {d}", .{ s.entry.name, s.entry.immediate_size, l.immediate_size });
    };
    var all: [layout_mod.max_groups][]const layout_mod.Entry = undefined;
    const groups = l.entriesInto(&all);
    // Kept in every build too: a shader indexing a binding array past the layout's elements reaches no descriptor.
    for (stages) |s| for (s.entry.resources) |*r| {
        if (layout_mod.countProblem(groups, r)) |m| return invalid(dev, op, "{s}", .{m.text()});
    };
    if (errors.validation) {
        for (stages) |s| for (s.entry.resources) |*r| {
            if (layout_mod.resourceProblem(groups, s.stage, r)) |m| return invalid(dev, op, "{s}", .{m.text()});
        };
        for (stages) |s| for (s.entry.pairs) |p| {
            if (layout_mod.pairProblem(groups, p)) |m| return invalid(dev, op, "{s}", .{m.text()});
        };
    }
    object.retain(l);
    return l;
}

/// The layout derived from the resources of `stages`, with new bind group layouts and pipeline layout, for the creation `op`. One
/// reference. `error.Failed` means a creation under it failed and has reported itself.
pub fn autoLayout(dev: *Device, comptime op: []const u8, stages: []const StageEntry) !*PipelineLayout {
    const gpa = dev.gpa();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const uses = try arena.allocator().alloc(layout_mod.StageUse, stages.len);
    for (stages, uses) |s, *u| u.* = .{ .stage = s.stage, .resources = s.entry.resources };
    const groups = switch (try layout_mod.deriveAuto(arena.allocator(), uses, @min(dev.limits.maxBindGroups, layout_mod.max_groups))) {
        .groups => |g| g,
        .bad => |m| return invalid(dev, op, "{s}", .{m.text()}),
    };
    if (layout_mod.pipelineLayoutProblem(groups, &dev.limits)) |m| return invalid(dev, op, "{s}", .{m.text()});
    for (groups) |g| if (layout_mod.storageFormatProblem(g, dev.features)) |m| return invalid(dev, op, "{s}", .{m.text()});
    var made: [layout_mod.max_groups]*BindGroupLayout = undefined;
    var count: usize = 0;
    defer for (made[0..count]) |l| object.release(l);
    for (groups) |g| {
        const l = try BindGroupLayout.createFrom(dev, try gpa.dupe(layout_mod.Entry, g), op);
        made[count] = l;
        count += 1;
        if (l.object.state() != .valid) return error.Failed; // reported by its creation
    }
    var immediate_size: u32 = 0;
    for (stages) |s| immediate_size = @max(immediate_size, s.entry.immediate_size);
    const result = try PipelineLayout.createFrom(dev, made[0..count], immediate_size, op);
    if (result.object.state() != .valid) {
        object.release(result);
        return error.Failed;
    }
    return result;
}

fn invalid(dev: *Device, comptime op: []const u8, comptime fmt: []const u8, args: anytype) error{Invalid} {
    dev.fail(.validation, op, fmt, args);
    return error.Invalid;
}

/// The 4-byte slots of immediates the entry points of `stages` read, which a draw or dispatch needs set (`immediate_slots`).
pub fn immediateSlots(stages: []const StageEntry) u32 {
    var slots: u32 = 0;
    for (stages) |s| slots |= s.entry.immediate_slots;
    return slots;
}

/// A compute pipeline.
pub const ComputePipeline = struct {
    object: object.Object,
    device: *Device,
    /// The 4-byte slots of immediates its entry point reads.
    immediate_slots: u32 = 0,
    /// A reference is held on each (null for an invalid pipeline).
    layout: ?*PipelineLayout = null,
    module: ?*ShaderModule = null,
    /// The backend's pipeline (null for an invalid one).
    hal: ?hal.ComputePipeline = null,

    pub const kind: object.Kind = .compute_pipeline;

    /// A pipeline for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUComputePipelineDescriptor) Allocator.Error!*ComputePipeline {
        const self = try dev.gpa().create(ComputePipeline);
        self.* = .{ .object = .init(.compute_pipeline), .device = dev };
        object.retain(dev);
        self.build(desc) catch |e| {
            self.object.setState(.invalid);
            if (e == error.OutOfMemory) dev.fail(.out_of_memory, "wgpuDeviceCreateComputePipeline", "out of memory", .{});
        };
        return self;
    }

    fn fail(self: *ComputePipeline, comptime fmt: []const u8, args: anytype) error{Invalid} {
        self.device.fail(.validation, "wgpuDeviceCreateComputePipeline", fmt, args);
        return error.Invalid;
    }

    fn build(self: *ComputePipeline, desc: *const c.WGPUComputePipelineDescriptor) !void {
        const dev = self.device;
        if (dev.isLost()) return error.Lost;
        const module = object.cast(ShaderModule, desc.compute.module, "wgpuDeviceCreateComputePipeline");
        if (module.device != dev) return self.fail("the shader module belongs to another device", .{});
        if (module.stateProblem()) |m| return self.fail("{s}", .{m});
        if (desc.compute.constantCount != 0) return self.fail("pipeline constants are not supported by the port", .{});
        const entry = switch (module.lookup(shader_mod.viewText(desc.compute.entryPoint), c.WGPUShaderStage_Compute)) {
            .ok => |e| e,
            .bad => |m| return self.fail("{s}", .{m.text()}),
        };
        if (dev.adapter.hal.shaderLacks(module.needs)) |feature| return self.fail("the module needs the device feature {s}, which this device lacks", .{feature});
        if (module.missingFeature(dev.features)) |lack| return self.fail("the module requires the feature {t}, which the device was not created with", .{lack});
        if (errors.validation) if (workgroupProblem(entry.workgroup_size, &dev.limits)) |m| return self.fail("{s}", .{m.text()});

        const op = "wgpuDeviceCreateComputePipeline";
        const stages = [1]StageEntry{.{ .stage = c.WGPUShaderStage_Compute, .entry = entry }};
        const pipeline_layout = if (desc.layout != null) try explicitLayout(dev, op, desc.layout, &stages) else try autoLayout(dev, op, &stages);
        errdefer object.release(pipeline_layout);

        const made = dev.hal.createComputePipeline(&module.hal.?, .{ .name = entry.name, .index = (@intFromPtr(entry) - @intFromPtr(module.entries.ptr)) / @sizeOf(shader_mod.EntryPoint) }, &pipeline_layout.hal.?) catch |e| {
            dev.failCreation("wgpuDeviceCreateComputePipeline", "compute pipeline", e);
            return e;
        };
        object.retain(module);
        self.module = module;
        self.layout = pipeline_layout;
        self.hal = made;
        self.immediate_slots = immediateSlots(&stages);
    }

    /// Frees the pipeline and drops its references.
    pub fn destroy(self: *ComputePipeline) void {
        const dev = self.device;
        if (self.hal) |p| dev.hal.destroyComputePipeline(p);
        if (self.module) |m| object.release(m);
        if (self.layout) |l| object.release(l);
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// Why a call cannot use this pipeline because of its state, or null.
    pub fn stateProblem(self: *const ComputePipeline) ?[]const u8 {
        return if (self.object.state() == .valid) null else "the compute pipeline is invalid";
    }

    /// `wgpuComputePipelineGetBindGroupLayout`: a new reference to the layout of group `index`; an index out of range (or an invalid
    /// pipeline) is a validation error that gives an invalid layout.
    pub fn bindGroupLayout(self: *ComputePipeline, index: u32) Allocator.Error!*BindGroupLayout {
        const dev = self.device;
        const op = "wgpuComputePipelineGetBindGroupLayout";
        if (self.layout) |l| {
            if (index < l.groups.len) {
                const g = l.groups[index];
                object.retain(g);
                return g;
            }
            dev.fail(.validation, op, "the group index {d} is not below the pipeline layout's {d} groups", .{ index, l.groups.len });
        } else dev.fail(.validation, op, "the compute pipeline is invalid", .{});
        return BindGroupLayout.createInvalid(dev);
    }
};
