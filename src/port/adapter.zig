//! Adapters: how the enumerated adapters rank and which one a `requestAdapter` gets, what an adapter reports (info, features,
//! limits) and the `requestDevice` rules. The backend half (`hal.Adapter`) reads the device and answers in the neutral terms
//! here (`Candidate`, `Identity`, the features, limits and formats), so selection, info and the limits rules need no GPU.
const std = @import("std");
const c = @import("c");
const object = @import("object.zig");
const events = @import("events.zig");
const format = @import("format.zig");
const hal = @import("hal.zig");
const shader_abi = @import("shader_abi");
const Instance = @import("instance.zig").Instance;
const Device = @import("device.zig").Device;

const Allocator = std.mem.Allocator;

// ---------------------------------------------------------------- selection

/// The kind of device an adapter is, as ranking sees it.
pub const DeviceType = enum { discrete, integrated, virtual, cpu, other };

/// What adapter selection weighs of an enumerated adapter.
pub const Candidate = struct {
    /// The device name, for messages.
    name: []const u8,
    device_type: DeviceType,
    /// The backend that enumerated it.
    backend: c.WGPUBackendType,
    /// Whether the port can run on it, its limits aside (for Vulkan: no `vulkan/adapter.zig` `refusal`).
    meets_requirements: bool,
    /// The first limit below WebGPU's default (`shortfall`), or null.
    unmet_limit: ?[]const u8,
    /// Why it does not meet the requirements, as a clause after its name ("it lacks independentBlend"), when the backend says.
    refusal: ?[]const u8 = null,

    /// Whether the port takes it as an adapter: it meets the requirements and at least WebGPU's default limits.
    pub fn accepted(self: Candidate) bool {
        return self.meets_requirements and self.unmet_limit == null;
    }

    /// Itself, so that `select` takes a slice of candidates as it takes the backends' adapters.
    pub fn candidate(self: *const Candidate) Candidate {
        return self.*;
    }
};

/// The first adapter of `items` (each with a `candidate()`) that is acceptable but for its limits, with the limit it falls short
/// on; the reason to give when nothing is accepted.
pub fn limitRejection(items: anytype) ?struct { index: usize, limit: []const u8 } {
    for (items, 0..) |*item, i| {
        const cand = item.candidate();
        if (cand.meets_requirements) if (cand.unmet_limit) |l| return .{ .index = i, .limit = l };
    }
    return null;
}

/// The first adapter of `items` (each with a `candidate()`) that the backend refused with a reason, and the reason: what to say
/// when nothing is accepted and no adapter fell short only on its limits.
pub fn requirementRejection(items: anytype) ?struct { index: usize, reason: []const u8 } {
    for (items, 0..) |*item, i| {
        const cand = item.candidate();
        if (!cand.meets_requirements) if (cand.refusal) |r| return .{ .index = i, .reason = r };
    }
    return null;
}

/// Why no adapter was chosen.
pub const SelectError = error{
    /// `backendType` named a backend the port was not built with.
    BackendUnavailable,
    /// No accepted device fits the request.
    NoAdapter,
};

/// What a `requestAdapter` asks for.
pub const Request = struct {
    low_power: bool = false,
    force_fallback: bool = false,
    backend: c.WGPUBackendType = c.WGPUBackendType_Undefined,
    /// With a `compatibleSurface`: which adapters can present to it.
    presents: ?Presents = null,

    /// Whether the adapter at an index can present to the request's surface: `can(ctx, index)`.
    pub const Presents = struct { ctx: *const anyopaque, can: *const fn (ctx: *const anyopaque, index: usize) bool };
};

/// How `select` orders accepted adapters, lower first: any device that is not a CPU before a CPU device, then the backends in
/// `hal.Backend` order (Vulkan before D3D12), then `rank`.
fn preference(cand: Candidate, low_power: bool) u16 {
    const software: u16 = @intFromBool(cand.device_type == .cpu);
    const backend: u16 = if (hal.backendOf(cand.backend)) |b| @backingInt(b) else std.enums.values(hal.Backend).len;
    return software << 12 | backend << 8 | rank(cand.device_type, low_power);
}

/// Lower ranks are preferred: discrete, then integrated, virtual and CPU; `low_power` puts integrated first.
pub fn rank(device_type: DeviceType, low_power: bool) u8 {
    return switch (device_type) {
        .discrete => if (low_power) 1 else 0,
        .integrated => if (low_power) 0 else 1,
        .virtual => 2,
        .cpu => 3,
        .other => 4,
    };
}

/// The index in `items` (each with a `candidate()`) of the adapter `req` gets: accepted ones only, of the backend it names if it
/// names one, only CPU devices when a fallback is forced, only those that can present to its surface if it has one, by
/// `preference` and the enumeration order among equals. A request that names no backend so chooses per machine
/// (`docs/design/d3d12-backend.md`, "Selection"): a Vulkan device where there is one, else D3D12 on hardware, else a CPU device
/// (WARP on Windows, lavapipe on Linux).
pub fn select(items: anytype, req: Request) SelectError!usize {
    if (req.backend != c.WGPUBackendType_Undefined and !hal.offers(req.backend)) return error.BackendUnavailable;
    var best: ?usize = null;
    var best_rank: u16 = 0;
    for (items, 0..) |*item, i| {
        const cand = item.candidate();
        if (!cand.accepted()) continue;
        if (req.backend != c.WGPUBackendType_Undefined and cand.backend != req.backend) continue;
        if (req.force_fallback and cand.device_type != .cpu) continue;
        if (req.presents) |p| if (!p.can(p.ctx, i)) continue;
        const r = preference(cand, req.low_power);
        if (best == null or r < best_rank) {
            best = i;
            best_rank = r;
        }
    }
    return best orelse error.NoAdapter;
}

// ---------------------------------------------------------------- info

/// Who an adapter is, as `wgpuAdapterGetInfo` reports it.
pub const Identity = struct {
    /// The device name.
    name: []const u8,
    /// The driver's name and its version information.
    driver: []const u8,
    driver_info: []const u8,
    backend: c.WGPUBackendType,
    device_type: DeviceType,
    vendor_id: u32,
    device_id: u32,
    /// What else a pipeline cache's data depends on, as bytes the backend names (Vulkan's `driverVersion` and
    /// `pipelineCacheUUID`); empty where the driver text says it all.
    cache_key: []const u8 = "",
    /// The smallest and the largest subgroup the device runs, which `WGPUAdapterInfo` carries when the adapter has `subgroups`
    /// (WebGPU: at least 4 then); 0 without.
    subgroup_min_size: u32 = 0,
    subgroup_max_size: u32 = 0,
};

/// The `WGPUAdapterType` of a device type.
pub fn adapterType(device_type: DeviceType) c.WGPUAdapterType {
    return switch (device_type) {
        .discrete => c.WGPUAdapterType_DiscreteGPU,
        .integrated => c.WGPUAdapterType_IntegratedGPU,
        .cpu => c.WGPUAdapterType_CPU,
        .virtual, .other => c.WGPUAdapterType_Unknown,
    };
}

fn ownedView(gpa: Allocator, text: []const u8) Allocator.Error!c.WGPUStringView {
    if (text.len == 0) return .{ .data = null, .length = 0 };
    return .{ .data = (try gpa.dupe(u8, text)).ptr, .length = text.len };
}

fn freeView(gpa: Allocator, v: c.WGPUStringView) void {
    if (v.length != 0) gpa.free(v.data[0..v.length]);
}

/// The `WGPUAdapterInfo` of `id`: `device` is the device name and `description` the driver name and info (either alone when the
/// other is empty: D3D12 has no driver name); `vendor` and
/// `architecture` are empty. The strings are allocated from `gpa` and released by `freeInfo`.
pub fn fillInfo(gpa: Allocator, id: Identity) Allocator.Error!c.WGPUAdapterInfo {
    const device = try ownedView(gpa, id.name);
    errdefer freeView(gpa, device);
    var buf: [520]u8 = undefined;
    const text = if (id.driver_info.len == 0) id.driver else if (id.driver.len == 0) id.driver_info else std.fmt.bufPrint(&buf, "{s} {s}", .{ id.driver, id.driver_info }) catch id.driver;
    return .{
        .device = device,
        .description = try ownedView(gpa, text),
        .backendType = id.backend,
        .adapterType = adapterType(id.device_type),
        .vendorID = id.vendor_id,
        .deviceID = id.device_id,
        .subgroupMinSize = id.subgroup_min_size,
        .subgroupMaxSize = id.subgroup_max_size,
    };
}

/// Releases the strings `fillInfo` allocated.
pub fn freeInfo(gpa: Allocator, info: c.WGPUAdapterInfo) void {
    freeView(gpa, info.vendor);
    freeView(gpa, info.architecture);
    freeView(gpa, info.device);
    freeView(gpa, info.description);
}

// ---------------------------------------------------------------- features

/// A device feature: webgpu.h's and wgz's own (`shader_abi.Feature`, docs/design/native-features.md). The port reports the ones
/// the backend lists (`hal.Adapter.features`).
pub const Feature = shader_abi.Feature;

/// A set of features.
pub const FeatureSet = shader_abi.FeatureSet;

/// The feature behind a `WGPUFeatureName` or a wgz feature value, or null for a value that names none.
pub fn featureFromName(n: c.WGPUFeatureName) ?Feature {
    return Feature.fromValue(n);
}

/// Adds to `set` the features its features imply (WebGPU's "Feature Dependencies": a device created with one has the other):
/// `texture_formats_tier2` implies `texture_formats_tier1`, which implies `rg11b10_ufloat_renderable`; wgz's
/// `multi_draw_indirect_count` implies `multi_draw_indirect` (a multi-draw whose count is read), `shader_int64_atomics` implies
/// `shader_int64` (an atomic of a 64-bit integer needs the type), `timestamp_query_inside_passes` implies `timestamp_query` (the
/// sets it writes into; Dawn and wgpu tie them so). A backend reports none without
/// what it implies, so the adapter has them all.
pub fn withImplied(set: *FeatureSet) void {
    if (set.contains(.multi_draw_indirect_count)) set.insert(.multi_draw_indirect);
    if (set.contains(.timestamp_query_inside_passes)) set.insert(.timestamp_query);
    if (set.contains(.shader_int64_atomics)) set.insert(.shader_int64);
    if (set.contains(.texture_formats_tier2)) set.insert(.texture_formats_tier1);
    if (set.contains(.texture_formats_tier1)) set.insert(.rg11b10_ufloat_renderable);
}

// ---------------------------------------------------------------- limits

/// The limits struct of `webgpu.h`.
pub const Limits = c.WGPULimits;

/// The limits of wgz's native features that a feature bit does not fix (docs/design/native-features.md, "Query and degrade"),
/// each 0 on a device without its feature.
pub const NativeLimits = struct {
    /// The most draws one multi-draw makes (`multi_draw_indirect`): at least 65535 with the feature, the floor Vulkan guarantees
    /// with `multiDrawIndirect`, and at most `max_multi_draw_count`.
    max_multi_draw_count: u32 = 0,
};

/// The port's own bound on `NativeLimits.max_multi_draw_count`: what one multi-draw's pre-pass job writes into the scratch stays
/// at most 48 MiB, inside every device's storage binding (`indirect.zig`).
pub const max_multi_draw_count: u32 = 1 << 20;

const undefined_u32: u32 = std.math.maxInt(u32);
const undefined_u64: u64 = std.math.maxInt(u64);

const Class = enum {
    /// Larger is better.
    maximum,
    /// Smaller is better.
    alignment,
};

const Row = struct { name: []const u8, class: Class, default: u64 };

/// WebGPU's default for every limit it defines.
const rows = [_]Row{
    .{ .name = "maxTextureDimension1D", .class = .maximum, .default = 8192 },
    .{ .name = "maxTextureDimension2D", .class = .maximum, .default = 8192 },
    .{ .name = "maxTextureDimension3D", .class = .maximum, .default = 2048 },
    .{ .name = "maxTextureArrayLayers", .class = .maximum, .default = 256 },
    .{ .name = "maxBindGroups", .class = .maximum, .default = 4 },
    .{ .name = "maxBindGroupsPlusVertexBuffers", .class = .maximum, .default = 24 },
    .{ .name = "maxBindingsPerBindGroup", .class = .maximum, .default = 1000 },
    .{ .name = "maxDynamicUniformBuffersPerPipelineLayout", .class = .maximum, .default = 8 },
    .{ .name = "maxDynamicStorageBuffersPerPipelineLayout", .class = .maximum, .default = 4 },
    .{ .name = "maxSampledTexturesPerShaderStage", .class = .maximum, .default = 16 },
    .{ .name = "maxSamplersPerShaderStage", .class = .maximum, .default = 16 },
    .{ .name = "maxStorageBuffersPerShaderStage", .class = .maximum, .default = 8 },
    .{ .name = "maxStorageTexturesPerShaderStage", .class = .maximum, .default = 4 },
    .{ .name = "maxUniformBuffersPerShaderStage", .class = .maximum, .default = 12 },
    .{ .name = "maxUniformBufferBindingSize", .class = .maximum, .default = 65536 },
    .{ .name = "maxStorageBufferBindingSize", .class = .maximum, .default = 134217728 },
    .{ .name = "minUniformBufferOffsetAlignment", .class = .alignment, .default = 256 },
    .{ .name = "minStorageBufferOffsetAlignment", .class = .alignment, .default = 256 },
    .{ .name = "maxVertexBuffers", .class = .maximum, .default = 8 },
    .{ .name = "maxBufferSize", .class = .maximum, .default = 268435456 },
    .{ .name = "maxVertexAttributes", .class = .maximum, .default = 16 },
    .{ .name = "maxVertexBufferArrayStride", .class = .maximum, .default = 2048 },
    .{ .name = "maxInterStageShaderVariables", .class = .maximum, .default = 16 },
    .{ .name = "maxColorAttachments", .class = .maximum, .default = 8 },
    .{ .name = "maxColorAttachmentBytesPerSample", .class = .maximum, .default = 32 },
    .{ .name = "maxComputeWorkgroupStorageSize", .class = .maximum, .default = 16384 },
    .{ .name = "maxComputeInvocationsPerWorkgroup", .class = .maximum, .default = 256 },
    .{ .name = "maxComputeWorkgroupSizeX", .class = .maximum, .default = 256 },
    .{ .name = "maxComputeWorkgroupSizeY", .class = .maximum, .default = 256 },
    .{ .name = "maxComputeWorkgroupSizeZ", .class = .maximum, .default = 64 },
    .{ .name = "maxComputeWorkgroupsPerDimension", .class = .maximum, .default = 65535 },
    .{ .name = "maxImmediateSize", .class = .maximum, .default = 0 },
};

fn FieldType(comptime name: []const u8) type {
    return @TypeOf(@field(@as(Limits, .{}), name));
}

fn clampTo(comptime name: []const u8, v: u64) FieldType(name) {
    return std.math.lossyCast(FieldType(name), v);
}

/// WebGPU's default limits.
pub fn defaultLimits() Limits {
    var l: Limits = .{};
    inline for (rows) |r| @field(l, r.name) = clampTo(r.name, r.default);
    return l;
}

/// Sets the limit `name` of `l` to `v`, clamped to the field's type: how a backend fills in what its device offers.
pub fn setLimit(l: *Limits, comptime name: []const u8, v: u64) void {
    @field(l, name) = clampTo(name, v);
}

/// Every limit unset (`WGPU_LIMIT_U32_UNDEFINED`, `WGPU_LIMIT_U64_UNDEFINED`): what a request that asks for none has.
pub fn unsetLimits() Limits {
    var l: Limits = .{};
    inline for (rows) |r| @field(l, r.name) = if (FieldType(r.name) == u64) undefined_u64 else undefined_u32;
    return l;
}

/// The first limit of `l` (what a device offers) that falls short of WebGPU's default (a maximum below it, an alignment above
/// it), or null. A device with one is not a WebGPU adapter: the spec requires every adapter to offer at least the defaults, and
/// the port reports and enforces what the device gives rather than claiming more.
pub fn shortfall(l: *const Limits) ?[]const u8 {
    inline for (rows) |r| {
        const have: u64 = @field(l, r.name);
        switch (r.class) {
            .maximum => if (have < r.default) return r.name,
            .alignment => if (have > r.default) return r.name,
        }
    }
    return null;
}

/// The limits a device gets when it asks for `requested` (null: all defaults) on an adapter reporting `supported`.
/// An unset limit takes the default; a maximum below the default is lifted to it, an alignment above it is lowered to it.
/// A limit better than the adapter's fails, and the error names it in `failed`.
pub fn resolveLimits(supported: *const Limits, requested: ?*const Limits, failed: *[]const u8) error{LimitUnsupported}!Limits {
    var out = defaultLimits();
    const req = requested orelse return out;
    inline for (rows) |r| {
        const want: u64 = @field(req.*, r.name);
        const unset = want == undefined_u64 or (FieldType(r.name) == u32 and want == undefined_u32);
        if (!unset) {
            const have: u64 = @field(supported.*, r.name);
            switch (r.class) {
                .maximum => {
                    if (want > have) {
                        failed.* = r.name;
                        return error.LimitUnsupported;
                    }
                    @field(out, r.name) = clampTo(r.name, @max(want, r.default));
                },
                .alignment => {
                    if (want < have) {
                        failed.* = r.name;
                        return error.LimitUnsupported;
                    }
                    @field(out, r.name) = clampTo(r.name, @min(want, r.default));
                },
            }
        }
    }
    return out;
}

// ---------------------------------------------------------------- the object

/// An adapter chosen for a `requestAdapter`. Holds a reference to its instance.
pub const Adapter = struct {
    object: object.Object,
    instance: *Instance,
    /// The backend's half: the device it was enumerated as.
    hal: hal.Adapter,
    features: FeatureSet,
    limits: Limits,
    /// What the device offers of each format.
    formats: format.Formats,

    pub const kind: object.Kind = .adapter;

    /// A new adapter (one reference) for the enumerated `device`; takes a reference to `instance`.
    pub fn create(instance: *Instance, device: *const hal.Adapter) Allocator.Error!*Adapter {
        const self = try instance.allocator().create(Adapter);
        object.retain(instance);
        self.* = .{
            .object = .init(.adapter),
            .instance = instance,
            .hal = device.*,
            .features = device.features(),
            .limits = device.limits(),
            .formats = device.formats(),
        };
        return self;
    }

    /// Frees the adapter and drops its instance reference.
    pub fn destroy(self: *Adapter) void {
        const instance = self.instance;
        self.object.poison();
        instance.allocator().destroy(self);
        object.release(instance);
    }

    /// Whether the adapter reports the WebGPU feature `name`.
    pub fn hasFeature(self: *const Adapter, name: c.WGPUFeatureName) bool {
        return if (featureFromName(name)) |f| self.features.contains(f) else false;
    }

    /// Answers a `requestDevice`: validates the features and limits, creates the device and queues (or fires) the callback.
    pub fn requestDevice(self: *Adapter, desc: ?*const c.WGPUDeviceDescriptor, cb: c.WGPURequestDeviceCallbackInfo) c.WGPUFuture {
        const instance = self.instance;
        const future = instance.futures.make();
        const d: c.WGPUDeviceDescriptor = if (desc) |p| p.* else .{};
        var entry: events.Entry = .{ .payload = .{ .device = .{ .info = cb, .status = c.WGPURequestDeviceStatus_Error, .device = null } } };
        if (self.makeDevice(&d, &entry)) |device| {
            entry.payload.device.status = c.WGPURequestDeviceStatus_Success;
            entry.payload.device.device = object.handleOf(c.WGPUDevice, device);
        }
        instance.deliver(entry, cb.mode);
        return future;
    }

    /// The device for `d`, or null with the reason in `entry.message`.
    fn makeDevice(self: *Adapter, d: *const c.WGPUDeviceDescriptor, entry: *events.Entry) ?*Device {
        var set: FeatureSet = .empty;
        var i: usize = 0;
        while (i < d.requiredFeatureCount) : (i += 1) {
            const name = d.requiredFeatures[i];
            const f = featureFromName(name);
            if (f == null or !self.features.contains(f.?)) {
                entry.message = .print("required feature {d} is not supported by this adapter", .{name});
                return null;
            }
            set.insert(f.?);
        }
        withImplied(&set);
        var failed: []const u8 = "";
        const limits = resolveLimits(&self.limits, d.requiredLimits, &failed) catch {
            entry.message = .print("required limit {s} is better than the adapter supports", .{failed});
            return null;
        };
        return Device.create(self, d, set, limits) catch |e| {
            entry.message = .print("cannot create the device: {t}", .{e});
            return null;
        };
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn testCandidate(name: []const u8, device_type: DeviceType) Candidate {
    return .{ .name = name, .device_type = device_type, .backend = c.WGPUBackendType_Vulkan, .meets_requirements = true, .unmet_limit = null };
}

test "ranking prefers discrete, integrated, virtual, CPU and low_power swaps the first two" {
    const types = [_]DeviceType{ .discrete, .integrated, .virtual, .cpu, .other };
    var prev: u8 = 0;
    for (types, 0..) |ty, i| {
        const r = rank(ty, false);
        if (i > 0) try testing.expect(r > prev);
        prev = r;
    }
    try testing.expect(rank(.integrated, true) < rank(.discrete, true));
    try testing.expect(rank(.discrete, true) < rank(.virtual, true));
}

test "select takes the best accepted device and the first of equals" {
    const cands = [_]Candidate{ testCandidate("cpu", .cpu), testCandidate("igpu", .integrated), testCandidate("dgpu", .discrete), testCandidate("dgpu2", .discrete) };
    try testing.expectEqual(@as(usize, 2), try select(&cands, .{}));
    try testing.expectEqual(@as(usize, 1), try select(&cands, .{ .low_power = true }));
    try testing.expectEqual(@as(usize, 2), try select(&cands, .{ .backend = c.WGPUBackendType_Vulkan }));
}

test "a request with a compatible surface takes only the adapters that can present to it" {
    const cands = [_]Candidate{ testCandidate("dgpu", .discrete), testCandidate("igpu", .integrated), testCandidate("cpu", .cpu) };
    const only = struct {
        fn igpu(ctx: *const anyopaque, i: usize) bool {
            const items: *const [3]Candidate = @ptrCast(@alignCast(ctx));
            return std.mem.eql(u8, items[i].name, "igpu");
        }
        fn none(_: *const anyopaque, _: usize) bool {
            return false;
        }
    };
    try testing.expectEqual(@as(usize, 1), try select(&cands, .{ .presents = .{ .ctx = &cands, .can = only.igpu } }));
    try testing.expectError(error.NoAdapter, select(&cands, .{ .presents = .{ .ctx = &cands, .can = only.none } }));
}

test "a request that names a backend takes only that backend's adapters" {
    var other = testCandidate("dgpu", .discrete);
    other.backend = c.WGPUBackendType_D3D12;
    const cands = [_]Candidate{ other, testCandidate("cpu", .cpu) };
    try testing.expectEqual(@as(usize, 0), try select(&cands, .{}));
    try testing.expectEqual(@as(usize, 1), try select(&cands, .{ .backend = c.WGPUBackendType_Vulkan }));
    try testing.expectError(error.NoAdapter, select(cands[0..1], .{ .backend = c.WGPUBackendType_Vulkan }));
}

test "with no backend named, a GPU comes first, then the backend order (Vulkan, then D3D12), then the rank" {
    var d3d_discrete = testCandidate("d3d dgpu", .discrete);
    d3d_discrete.backend = c.WGPUBackendType_D3D12;
    var warp = testCandidate("warp", .cpu);
    warp.backend = c.WGPUBackendType_D3D12;
    const lavapipe = testCandidate("lavapipe", .cpu);
    // A Vulkan device wins over a better-ranked D3D12 one: the machine's Vulkan, when it has one.
    const cands = [_]Candidate{ warp, d3d_discrete, lavapipe, testCandidate("vk igpu", .integrated) };
    try testing.expectEqual(@as(usize, 3), try select(&cands, .{}));
    // Without one, D3D12 on hardware, before any CPU device.
    try testing.expectEqual(@as(usize, 1), try select(cands[0..3], .{}));
    // With none, the CPU devices in the same backend order.
    try testing.expectEqual(@as(usize, 1), try select(&[_]Candidate{ warp, lavapipe }, .{}));
    try testing.expectEqual(@as(usize, 0), try select(&[_]Candidate{warp}, .{}));
    try testing.expectEqual(@as(usize, 2), try select(&cands, .{ .force_fallback = true }));
    // A named backend ranks only its own adapters.
    if (hal.has_d3d12) try testing.expectEqual(@as(usize, 1), try select(&cands, .{ .backend = c.WGPUBackendType_D3D12 }));
}

test "select skips unaccepted devices" {
    var old = testCandidate("old", .discrete);
    old.meets_requirements = false;
    var weak = testCandidate("weak", .discrete);
    weak.unmet_limit = "maxTextureDimension2D";
    const cands = [_]Candidate{ old, weak, testCandidate("cpu", .cpu) };
    try testing.expectEqual(@as(usize, 2), try select(&cands, .{}));
    try testing.expectError(error.NoAdapter, select(cands[0..2], .{}));
    try testing.expectError(error.NoAdapter, select(@as([]const Candidate, &.{}), .{}));
}

test "a forced fallback takes only a CPU device" {
    const cands = [_]Candidate{ testCandidate("dgpu", .discrete), testCandidate("cpu", .cpu) };
    try testing.expectEqual(@as(usize, 1), try select(&cands, .{ .force_fallback = true }));
    try testing.expectError(error.NoAdapter, select(cands[0..1], .{ .force_fallback = true }));
}

test "any backend the port was not built with is unavailable" {
    const cands = [_]Candidate{testCandidate("dgpu", .discrete)};
    try testing.expectError(error.BackendUnavailable, select(&cands, .{ .backend = c.WGPUBackendType_OpenGL }));
    try testing.expectError(error.BackendUnavailable, select(&cands, .{ .backend = c.WGPUBackendType_Metal }));
}

test "limitRejection finds a device that fails only on limits" {
    var weak = testCandidate("weak", .discrete);
    weak.unmet_limit = "maxTextureDimension2D";
    var old = testCandidate("old", .discrete);
    old.meets_requirements = false;
    old.unmet_limit = "maxTextureDimension2D";
    const r = limitRejection(&[_]Candidate{ old, weak }).?;
    try testing.expectEqual(@as(usize, 1), r.index);
    try testing.expectEqualStrings("maxTextureDimension2D", r.limit);
    try testing.expect(limitRejection(&[_]Candidate{ old, testCandidate("ok", .cpu) }) == null);
}

test "requirementRejection finds the first device refused with a reason" {
    var silent = testCandidate("silent", .discrete);
    silent.meets_requirements = false;
    var old = testCandidate("old", .discrete);
    old.meets_requirements = false;
    old.refusal = "it is Vulkan 1.0; the port needs 1.1";
    const r = requirementRejection(&[_]Candidate{ silent, testCandidate("ok", .cpu), old }).?;
    try testing.expectEqual(@as(usize, 2), r.index);
    try testing.expectEqualStrings("it is Vulkan 1.0; the port needs 1.1", r.reason);
    try testing.expect(requirementRejection(&[_]Candidate{ silent, testCandidate("ok", .cpu) }) == null);
}

fn testIdentity(name: []const u8, driver: []const u8, driver_info: []const u8, device_type: DeviceType) Identity {
    return .{ .name = name, .driver = driver, .driver_info = driver_info, .backend = c.WGPUBackendType_Vulkan, .device_type = device_type, .vendor_id = 0x10005, .device_id = 7 };
}

test "info names the device and joins driver name and info; the strings are owned" {
    const info = try fillInfo(testing.allocator, testIdentity("llvmpipe (LLVM 19.1.7, 256 bits)", "llvmpipe", "Mesa 25.0", .cpu));
    defer freeInfo(testing.allocator, info);
    try testing.expectEqualStrings("llvmpipe (LLVM 19.1.7, 256 bits)", info.device.data[0..info.device.length]);
    try testing.expectEqualStrings("llvmpipe Mesa 25.0", info.description.data[0..info.description.length]);
    try testing.expectEqual(@as(usize, 0), info.vendor.length);
    try testing.expectEqual(@as(usize, 0), info.architecture.length);
    try testing.expectEqual(@as(c.WGPUBackendType, c.WGPUBackendType_Vulkan), info.backendType);
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_CPU), info.adapterType);
    try testing.expectEqual(@as(u32, 0x10005), info.vendorID);
    try testing.expectEqual(@as(u32, 7), info.deviceID);
}

test "info with only a driver name or only driver info uses that alone, and an empty name is an empty view" {
    const info = try fillInfo(testing.allocator, testIdentity("", "Intel", "", .integrated));
    defer freeInfo(testing.allocator, info);
    try testing.expectEqual(@as(usize, 0), info.device.length);
    try testing.expectEqualStrings("Intel", info.description.data[0..info.description.length]);
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_IntegratedGPU), info.adapterType);
    const versioned = try fillInfo(testing.allocator, testIdentity("", "", "31.0.101.5590", .discrete));
    defer freeInfo(testing.allocator, versioned);
    try testing.expectEqualStrings("31.0.101.5590", versioned.description.data[0..versioned.description.length]);
}

test "info frees what it allocated when a later allocation fails" {
    const id = testIdentity("name", "drv", "", .cpu);
    var fail_at: usize = 0;
    while (fail_at < 2) : (fail_at += 1) {
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_at });
        try testing.expectError(error.OutOfMemory, fillInfo(failing.allocator(), id));
    }
}

test "limits start at the WebGPU defaults" {
    const l = defaultLimits();
    try testing.expectEqual(@as(u32, 8192), l.maxTextureDimension2D);
    try testing.expectEqual(@as(u32, 4), l.maxBindGroups);
    try testing.expectEqual(@as(u64, 268435456), l.maxBufferSize);
    try testing.expectEqual(@as(u32, 256), l.minUniformBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 0), l.maxImmediateSize);
}
