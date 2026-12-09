//! The emitted SPIR-V of every accept case, checked by naga's SPIR-V front end (docs/design/spirv-emitter.md, "Execution testing").
//!
//! wgpu-native's `wgpuDeviceCreateShaderModule` takes a chained `WGPUShaderSourceSPIRV`, parses the words with naga's SPIR-V front
//! end (strict capabilities), and runs naga's validator over the result, so a module naga accepts is well formed by an independent
//! reading of the spec. spirv-val's verdict on the same accept cases and samples is `src/port/wgsl/spirv_val_tests.zig`, a module
//! of its own because SPIRV-Tools is C++ and this file is part of the wgz test module; it also confirms that spirv-val accepts the
//! modules naga refuses below.
//!
//! Every accept case (and corpus file) is compiled and emitted, then:
//! - a module with a `discard` must be refused for the `DemoteToHelperInvocation` capability of
//!   `SPV_EXT_demote_to_helper_invocation`, which naga's SPIR-V front end lacks (the string is absent from `libwgpu_native.a`); the
//!   check goes red when a wgpu-native bump adds it;
//! - a module without an entry point (nothing in it is reachable) is counted in the summary;
//! - any other module must be accepted.
//! The whole file is skipped for the Zig port, which has no SPIR-V front end of its own to ask.
const std = @import("std");
const cases = @import("wgsl_cases");
const wgsl = @import("port/wgsl/wgsl.zig");
const gpu = @import("gpu.zig");
const spirv = wgsl.spirv;

const c = gpu.c;

/// Every uncaptured device error since the last reset, one per line.
const Errors = struct {
    text: std.ArrayList(u8) = .empty,
    /// What `Rig.check` allocates, freed with the rig.
    scratch: std.heap.ArenaAllocator = .init(std.testing.allocator),

    fn onError(kind: gpu.ErrorType, message: []const u8, ctx: ?*anyopaque) void {
        _ = kind;
        const self: *Errors = @ptrCast(@alignCast(ctx.?));
        if (self.text.items.len != 0) self.text.append(std.testing.allocator, '\n') catch return;
        self.text.appendSlice(std.testing.allocator, message) catch return;
    }
};

/// wgpu-native's `WGPUNativeFeature_ShaderInt64`, `_ShaderInt64AtomicMinMax` and `_ShaderInt64AtomicAllOps`.
const native_int64: c.WGPUFeatureName = 0x0003_0026;
const native_int64_min_max: c.WGPUFeatureName = 0x0003_002C;
const native_int64_atomics: c.WGPUFeatureName = 0x0003_002D;

fn errorThunk(_: [*c]const c.WGPUDevice, kind: c.WGPUErrorType, message: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    const text = if (message.data) |d| d[0..message.length] else "";
    Errors.onError(@fromBackingInt(kind), text, ud1);
}

/// A device on the software adapter with the WGSL extensions' features it has, so that naga's capabilities cover the cases that
/// enable them, with an error sink.
const Rig = struct {
    errors: Errors = .{},
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    /// Whether the device has wgpu-native's `ShaderInt64` and `ShaderInt64AtomicAllOps` (the naga capabilities of `i64` and `u64` and
    /// of their atomics): wgz's `shader_int64` features are not wgpu-native's to answer, so the device is made through its C API.
    int64: bool = false,
    int64_atomics: bool = false,

    fn init(rig: *Rig) !void {
        rig.errors = .{};
        rig.instance = try gpu.Instance.init();
        rig.adapter = rig.instance.requestAdapter(.{ .force_fallback_adapter = true }) catch try rig.instance.requestAdapter(.{});
        rig.int64 = c.wgpuAdapterHasFeature(rig.adapter.handle, native_int64) != 0;
        rig.int64_atomics = rig.int64 and c.wgpuAdapterHasFeature(rig.adapter.handle, native_int64_atomics) != 0 and c.wgpuAdapterHasFeature(rig.adapter.handle, native_int64_min_max) != 0;
        rig.device = try rig.nativeDevice();
    }

    /// A device with the features of the rig's other tests and, where the adapter has them, those of naga's 64-bit integers.
    fn nativeDevice(rig: *Rig) !gpu.Device {
        var feats: [8]c.WGPUFeatureName = undefined;
        var n: usize = 0;
        for ([_]c.WGPUFeatureName{ c.WGPUFeatureName_ClipDistances, c.WGPUFeatureName_DualSourceBlending, c.WGPUFeatureName_ShaderF16, c.WGPUFeatureName_Subgroups }) |f| {
            if (c.wgpuAdapterHasFeature(rig.adapter.handle, f) != 0) {
                feats[n] = f;
                n += 1;
            }
        }
        const wide = [_]c.WGPUFeatureName{ native_int64, native_int64_min_max, native_int64_atomics };
        if (rig.int64) for (wide[0..if (rig.int64_atomics) 3 else 1]) |f| {
            feats[n] = f;
            n += 1;
        };
        const Slot = struct {
            device: c.WGPUDevice = null,
            done: bool = false,
            fn f(_: c.WGPURequestDeviceStatus, device: c.WGPUDevice, _: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
                const s: *@This() = @ptrCast(@alignCast(ud1.?));
                s.device = device;
                s.done = true;
            }
        };
        var slot: Slot = .{};
        const desc: c.WGPUDeviceDescriptor = .{
            .label = .{ .data = "spirv-naga", .length = 10 },
            .requiredFeatureCount = n,
            .requiredFeatures = &feats,
            .uncapturedErrorCallbackInfo = .{ .callback = errorThunk, .userdata1 = &rig.errors },
        };
        _ = c.wgpuAdapterRequestDevice(rig.adapter.handle, &desc, .{ .mode = c.WGPUCallbackMode_AllowProcessEvents, .callback = Slot.f, .userdata1 = &slot });
        while (!slot.done) rig.instance.processEvents();
        return .{ .handle = slot.device orelse return error.NoDevice };
    }

    fn deinit(rig: *Rig) void {
        rig.device.deinit();
        rig.adapter.deinit();
        rig.instance.deinit();
        rig.errors.text.deinit(std.testing.allocator);
        rig.errors.scratch.deinit();
    }

    /// Creates a shader module from `words`; the text naga reported when it refuses them, null when it accepts.
    fn createModule(rig: *Rig, words: []const u32) ?[]const u8 {
        rig.errors.text.clearRetainingCapacity();
        var source: c.WGPUShaderSourceSPIRV = .{
            .chain = .{ .next = null, .sType = c.WGPUSType_ShaderSourceSPIRV },
            .codeSize = @intCast(words.len),
            .code = words.ptr,
        };
        const desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &source.chain };
        const handle = c.wgpuDeviceCreateShaderModule(rig.device.handle, &desc);
        _ = rig.device.poll(true);
        if (handle != null) c.wgpuShaderModuleRelease(handle);
        if (handle != null and rig.errors.text.items.len == 0) return null;
        return if (rig.errors.text.items.len != 0) rig.errors.text.items else "createShaderModule failed";
    }

    /// The verdicts on `words`: `spirv.check.types` first, because naga rebuilds types from the operands and accepts result types
    /// that disagree with them, then naga's.
    fn check(rig: *Rig, words: []const u32) ?[]const u8 {
        if (spirv.check.typesOf(rig.errors.scratch.allocator(), words) catch |e| @errorName(e)) |why| return why;
        return rig.createModule(words);
    }
};

/// Whether a function of `m` contains a `discard`.
fn hasDiscard(m: *const wgsl.ir.Module) bool {
    for (m.functions) |f| {
        for (f.insts) |in| {
            if (in.op == .discard) return true;
        }
    }
    return false;
}

/// Why naga refuses a binding array's SPIR-V: its SPIR-V front end knows none of the capabilities of SPV_EXT_descriptor_indexing,
/// which a binding array indexed at run time needs (`NonUniform`), though its WGSL front end takes the binding array.
const descriptor_indexing_reason = "naga's SPIR-V front end knows no capability of SPV_EXT_descriptor_indexing";

/// Cases whose SPIR-V naga's front end refuses although it follows the spec, with what naga says. Never worked around in the
/// emitter. The check that naga still refuses them goes red when a wgpu-native bump fixes it.
const naga_refuses = [_]struct { case: []const u8, message: []const u8, reason: []const u8 }{
    .{
        .case = "interface/accept_all_builtins",
        .message = "Initializer doesn't match the variable type",
        .reason = "SampleMask, an array of one u32 in SPIR-V as the spec requires (Tint writes the same): naga's validator wants its own built-in type, u32, for an input, and its SPIR-V front end keeps the array's zero initializer on an output it retyped",
    },
    .{
        .case = "interface/accept_workgroup_memory_in_compute",
        .message = workgroup_refusal,
        .reason = workgroup_reason,
    },
    .{
        .case = "lower/workgroup_variables",
        .message = workgroup_refusal,
        .reason = workgroup_reason,
    },
    .{
        .case = "lower/synchronization",
        .message = workgroup_refusal,
        .reason = workgroup_reason,
    },
    .{
        .case = "interface/f16_workgroup_and_private",
        .message = workgroup_refusal,
        .reason = workgroup_reason,
    },
    .{
        .case = "interface/f16_locations",
        .message = "unsupported capability StorageInputOutput16",
        .reason = "an f16 location needs the StorageInputOutput16 capability (core in SPIR-V 1.3, as Vulkan's storageInputOutput16 feature), which naga's SPIR-V front end does not know",
    },
    .{
        .case = "builtins/accept_synchronization_functions",
        .message = workgroup_refusal,
        .reason = workgroup_reason,
    },
    .{
        .case = "uniformity/barriers_in_uniform_control_flow",
        .message = workgroup_refusal,
        .reason = workgroup_reason,
    },
    .{
        .case = "interface/accept_storage_texture_16_bit_formats_with_requires",
        .message = "Capability Capabilities(STORAGE_TEXTURE_16BIT_NORM_FORMATS) is not supported",
        .reason = "the 16-bit normalised storage formats need the device's texture_formats_tier1, which the rig's lavapipe device lacks, so naga's validator leaves the capability off",
    },
    .{
        .case = "interface/accept_immediates",
        .message = immediates_refusal,
        .reason = immediates_reason,
    },
    .{
        .case = "uniformity/immediate_values_are_uniform",
        .message = immediates_refusal,
        .reason = immediates_reason,
    },
    .{
        .case = "corpus/indirect_prepass.wgsl",
        .message = immediates_refusal,
        .reason = immediates_reason,
    },
    .{
        .case = "lower/binding_arrays",
        .message = "unsupported capability ShaderNonUniform",
        .reason = descriptor_indexing_reason,
    },
    .{
        .case = "types/binding_array_of_samplers",
        .message = "unsupported capability SampledImageArrayNonUniformIndexing",
        .reason = descriptor_indexing_reason,
    },
    .{
        .case = "lower/int64_atomics_resources",
        .message = "unsupported capability SampledImageArrayNonUniformIndexing",
        .reason = descriptor_indexing_reason,
    },
    .{
        .case = "types/binding_array_of_textures",
        .message = "unsupported capability ShaderNonUniform",
        .reason = descriptor_indexing_reason,
    },
};

const immediates_refusal = "Capability Capabilities(IMMEDIATES) is not supported";
const immediates_reason = "a PushConstant variable needs naga's IMMEDIATES capability, which the rig's device (without wgpu's immediates feature) leaves off";

const workgroup_refusal = "Initializer can't be used with address space WorkGroup";
const workgroup_reason = "the OpConstantNull initializer of a Workgroup variable, which Vulkan needs for WGSL's zero-initialized workgroup memory (shaderZeroInitializeWorkgroupMemory); naga's IR has no initializer in that address space";

/// What the cases came to.
const Tally = struct {
    accepted: usize = 0,
    no_ir: usize = 0,
    no_entry_point: usize = 0,
    failed: usize = 0,
    /// Modules with a `discard`, refused for the demote extension.
    demote: usize = 0,
    /// Of `accepted`, the modules that use f16.
    f16: usize = 0,
    /// Modules that use f16 on a device without `shader_f16`, where naga's validator refuses the type for its FLOAT16 capability.
    f16_unavailable: usize = 0,
    /// Of `f16_unavailable`, the cases `naga_refuses` lists.
    f16_unavailable_listed: usize = 0,
    /// Of `accepted`, the modules that use 64-bit integers, and of those the ones with a 64-bit atomic.
    int64: usize = 0,
    int64_atomics: usize = 0,
    /// Modules that use them on a device without wgpu-native's `ShaderInt64` or its atomics, where naga's validator refuses the type
    /// or the atomic for the capability.
    int64_unavailable: usize = 0,
    /// Of `int64_unavailable`, the cases `naga_refuses` lists.
    int64_unavailable_listed: usize = 0,
    /// Modules naga refuses for CLIP_DISTANCE on a device without `clip_distances`.
    clip_unavailable: usize = 0,
    /// Modules with subgroup operations or built-ins that naga refuses for them.
    subgroups: usize = 0,
    known_refused: std.ArrayList([]const u8) = .empty,

    fn deinit(t: *Tally) void {
        t.known_refused.deinit(std.testing.allocator);
    }
};

/// What naga says of a module that uses `OpDemoteToHelperInvocation`: its front end checks the capability before the extension.
const demote_refusal = "unsupported capability DemoteToHelperInvocation";

/// What naga says of a module that uses subgroup operations or built-ins: the capability its validator leaves off on a device
/// without `subgroups`, or what its SPIR-V front end lacks.
const subgroup_refusals = [_][]const u8{ "Capabilities(SUBGROUP)", "unsupported capability GroupNonUniform", "unsupported instruction GroupNonUniform" };

test "naga accepts the SPIR-V of every accept case the emitter can write" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var tally: Tally = .{};
    defer tally.deinit();
    for (cases.all) |case| {
        const h = try wgsl.case.parseHeader(case.text);
        if (!case.live or h.expect != .accept) continue;
        try one(&rig, &tally, case.phase, case.name, case.text);
    }
    for (cases.corpus) |case| try one(&rig, &tally, "corpus", case.name, case.text);
    std.debug.print("spirv/naga: {d} accepted, {d} without IR, {d} with no entry point, {d} refused by naga as listed, {d} with discard refused as expected (naga lacks SPV_EXT_demote_to_helper_invocation)\n", .{ tally.accepted, tally.no_ir, tally.no_entry_point, tally.known_refused.items.len, tally.demote });
    std.debug.print("spirv/naga: {d} of the accepted use f16\n", .{tally.f16});
    try std.testing.expectEqual(@as(usize, 0), tally.failed);
    try std.testing.expectEqual(naga_refuses.len, tally.known_refused.items.len + tally.f16_unavailable_listed + tally.int64_unavailable_listed);
    try std.testing.expect(tally.accepted > 0);
    try std.testing.expect(tally.demote > 0);
    // wgpu-native grants naga's FLOAT16 capability only on a device with `shader_f16`: Vulkan has it, the D3D12 adapters under wgpu-native
    // (WARP, and the GPU without DXC) do not, so their f16 modules are not judged.
    if (rig.device.hasFeature(.shader_f16)) {
        try std.testing.expect(tally.f16 > 0);
        try std.testing.expectEqual(@as(usize, 0), tally.f16_unavailable);
    } else {
        try std.testing.expect(tally.f16_unavailable > 0);
        try std.testing.expectEqual(@as(usize, 0), tally.f16);
    }
    try std.testing.expect(tally.subgroups > 0 or rig.device.hasFeature(.subgroups));
    std.debug.print("spirv/naga: {d} of the accepted use 64-bit integers, {d} of those 64-bit atomics; {d} not judged without the device features\n", .{ tally.int64, tally.int64_atomics, tally.int64_unavailable });
    // The 64-bit integers are naga's `SHADER_INT64` capability, their atomics `SHADER_INT64_ATOMIC_ALL_OPS` with `_MIN_MAX`.
    if (rig.int64 and rig.int64_atomics) {
        try std.testing.expect(tally.int64 > 0 and tally.int64_atomics > 0);
        try std.testing.expectEqual(@as(usize, 0), tally.int64_unavailable);
    } else {
        try std.testing.expect(tally.int64_unavailable > 0);
    }
}

/// Compiles, emits and checks one case, counting it in `tally`.
fn one(rig: *Rig, tally: *Tally, phase: []const u8, name: []const u8, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const result = try wgsl.compile(arena.allocator(), .{ .path = name, .text = text });
    const module = result.module orelse {
        tally.no_ir += 1;
        return;
    };
    // Without an entry point the module is a header: nothing is reachable, so there is nothing for naga to judge.
    if (module.entry_points.len == 0) {
        tally.no_entry_point += 1;
        return;
    }
    const label = try std.fmt.allocPrint(std.testing.allocator, "{s}/{s}", .{ phase, name });
    defer std.testing.allocator.free(label);
    if (module.usesF16() and !rig.device.hasFeature(.shader_f16)) {
        tally.f16_unavailable += 1;
        for (naga_refuses) |known| {
            if (std.mem.eql(u8, known.case, label)) tally.f16_unavailable_listed += 1;
        }
        return;
    }
    // A module with 64-bit integers or atomics is judged only on a device that has the capability of naga's validator.
    if ((module.usesInt64() and !rig.int64) or (module.usesInt64Atomics() and !rig.int64_atomics)) {
        tally.int64_unavailable += 1;
        for (naga_refuses) |known| {
            if (std.mem.eql(u8, known.case, label)) tally.int64_unavailable_listed += 1;
        }
        return;
    }
    const out = try spirv.emit(arena.allocator(), &module, .{});
    const refusal = rig.check(out.words);
    if (hasDiscard(&module)) {
        if (refusal != null and std.mem.indexOf(u8, refusal.?, demote_refusal) != null) {
            tally.demote += 1;
        } else {
            std.debug.print("{s}: naga was expected to refuse the demote extension and said: {?s}\n", .{ label, refusal });
            tally.failed += 1;
        }
        return;
    }
    if (module.usesSubgroups()) {
        // Without the device feature naga's validator leaves the capability off; with it, naga's SPIR-V front end still lacks
        // `GroupNonUniformQuad` and `OpGroupNonUniformElect`. A module naga takes must be one the device has the feature for.
        if (refusal) |why| {
            const known = for (subgroup_refusals) |marker| {
                if (std.mem.indexOf(u8, why, marker) != null) break true;
            } else false;
            if (known) {
                tally.subgroups += 1;
            } else {
                std.debug.print("{s}: naga was expected to refuse the subgroup capability and said: {s}\n", .{ label, why });
                tally.failed += 1;
            }
            return;
        }
        if (!rig.device.hasFeature(.subgroups)) {
            std.debug.print("{s}: naga took subgroup operations on a device without the feature\n", .{label});
            tally.failed += 1;
            return;
        }
    }
    for (naga_refuses) |known| {
        if (!std.mem.eql(u8, known.case, label)) continue;
        if (refusal != null and std.mem.indexOf(u8, refusal.?, known.message) != null) {
            try tally.known_refused.append(std.testing.allocator, known.case);
        } else std.debug.print("{s}: naga was expected to refuse ({s}) and said: {?s}\n", .{ label, known.reason, refusal });
        return;
    }
    // wgpu-native grants naga's CLIP_DISTANCE capability only on a device with `clip_distances` (D3D12 under wgpu-native has none).
    if (refusal != null and !rig.device.hasFeature(.clip_distances) and std.mem.indexOf(u8, refusal.?, "Capabilities(CLIP_DISTANCE) is not supported") != null) {
        tally.clip_unavailable += 1;
        return;
    }
    if (refusal) |why| {
        std.debug.print("{s}: the SPIR-V is refused: {s}\n", .{ label, why });
        tally.failed += 1;
        return;
    }
    tally.accepted += 1;
    if (module.usesF16()) tally.f16 += 1;
    if (module.usesInt64()) tally.int64 += 1;
    if (module.usesInt64Atomics()) tally.int64_atomics += 1;
}

test "naga accepts the SPIR-V of the samples (layouts, handles, constants, IO, spills)" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var failed: usize = 0;
    for (spirv.samples.all) |sample| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const result = try wgsl.compile(arena.allocator(), .{ .path = sample.name, .text = sample.text });
        const module = result.module orelse {
            std.debug.print("{s}: does not compile\n", .{sample.name});
            failed += 1;
            continue;
        };
        const out = try spirv.emit(arena.allocator(), &module, .{});
        if (rig.check(out.words)) |why| {
            std.debug.print("{s}: the SPIR-V is refused: {s}\n", .{ sample.name, why });
            failed += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "naga refuses the zero initializer of a workgroup variable" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // Vulkan needs the OpConstantNull initializer (shaderZeroInitializeWorkgroupMemory) for WGSL's zero-initialized workgroup memory;
    // naga's IR has no initializer on that address space, so a module with a workgroup variable cannot take the naga route.
    const text = "var<workgroup> w: array<u32, 4>;\n@compute @workgroup_size(1) fn main() { w[1] = 5u; }";
    const result = try wgsl.compile(arena.allocator(), .{ .path = "w.wgsl", .text = text });
    const why = rig.check((try spirv.emit(arena.allocator(), &result.module.?, .{})).words).?;
    try std.testing.expect(std.mem.indexOf(u8, why, workgroup_refusal) != null);
}

test "naga refuses the SampleMask array, input and output" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const input = try wgsl.compile(arena.allocator(), .{ .path = "i.wgsl", .text = "@fragment fn fs(@builtin(sample_mask) m: u32) {}" });
    const why_input = rig.check((try spirv.emit(arena.allocator(), &input.module.?, .{})).words).?;
    try std.testing.expect(std.mem.indexOf(u8, why_input, "Built-in type for SampleMask is invalid") != null);
    const output = try wgsl.compile(arena.allocator(), .{ .path = "o.wgsl", .text = "@fragment fn fs() -> @builtin(sample_mask) u32 { return 1u; }" });
    const why_output = rig.check((try spirv.emit(arena.allocator(), &output.module.?, .{})).words).?;
    try std.testing.expect(std.mem.indexOf(u8, why_output, naga_refuses[0].message) != null);
}

test "naga refuses words that are not a module, with its message" {
    if (gpu.impl == .port) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const why = rig.check(&.{ 0x07230203, 0x00010300, 0, 1, 0, 0xdeadbeef }).?;
    try std.testing.expect(why.len > 0);
    // A valid empty module passes.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var result = try wgsl.compile(arena.allocator(), .{ .path = "e.wgsl", .text = "@compute @workgroup_size(1) fn main() {}" });
    const out = try spirv.emit(arena.allocator(), &result.module.?, .{});
    try std.testing.expect(rig.check(out.words) == null);
}
