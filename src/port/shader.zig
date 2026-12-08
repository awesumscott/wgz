//! Shader modules from SPIR-V words and the reflection chained after them (`docs/design/vulkan-backend.md`, "Shaders"; the ABI is
//! `shader_abi.zig`). The port never sees WGSL: shaders are compiled at build time. A module copies the reflection, so the
//! descriptor's memory is the caller's again when the call returns, and reads the capabilities the words declare so that a
//! pipeline can refuse a device that lacks the feature one needs.
//!
//! A module with no entry point is valid, but SPIR-V without an entry point is not valid Vulkan (`Linkage` is forbidden), so
//! such a module has no backend module (`hal.ShaderModule`); any pipeline naming an entry point of it fails because it has none.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const hal = @import("hal.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const adapter_mod = @import("adapter.zig");
const layout_mod = @import("layout.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;

/// The first word of every SPIR-V module.
const spirv_magic: u32 = 0x07230203;
/// Words before the first instruction.
const header_words = 5;
const op_capability: u32 = 17;
const capability_sample_rate_shading: u32 = 35;
const capability_storage_image_extended_formats: u32 = 49;
const capability_storage_image_write_without_format: u32 = 56;

/// What a module's capabilities ask of the device beyond what every device has.
pub const Needs = struct {
    extended_formats: bool = false,
    write_without_format: bool = false,
    sample_rate_shading: bool = false,
};

/// The capabilities `words` (a module that passed `sourceFrom`) declare: its `OpCapability` instructions, which come first.
pub fn needsOf(words: []const u32) Needs {
    var n: Needs = .{};
    var at: usize = header_words;
    while (at < words.len) {
        const op = words[at] & 0xFFFF;
        const len = words[at] >> 16;
        if (op != op_capability or len < 2 or at + len > words.len) break;
        switch (words[at + 1]) {
            capability_sample_rate_shading => n.sample_rate_shading = true,
            capability_storage_image_extended_formats => n.extended_formats = true,
            capability_storage_image_write_without_format => n.write_without_format = true,
            else => {},
        }
        at += len;
    }
    return n;
}

/// What a descriptor's chain holds.
pub const Source = union(enum) {
    ok: struct {
        /// The SPIR-V words (Vulkan's payload); empty when the descriptor has none.
        words: []const u32,
        /// The SPIR-V words for a Vulkan 1.1 device (`abi.WgzShaderSourceSPIRV11`); empty when `words` serve it too.
        words_1_1: []const u32,
        /// One DXIL container per entry point (D3D12's payload); null when the descriptor has none.
        dxil: ?[]const abi.WgzDxilEntry,
        reflection: *const abi.WgzShaderReflection,
    },
    bad: events.Message,
};

/// The payloads (SPIR-V, DXIL or both) and reflection of a descriptor, or why it has none. WGSL is not accepted: the port reports
/// it as such.
pub fn sourceFrom(desc: *const c.WGPUShaderModuleDescriptor) Source {
    var spirv: ?*const c.WGPUShaderSourceSPIRV = null;
    var spirv_1_1: ?*const abi.WgzShaderSourceSPIRV11 = null;
    var dxil: ?*const abi.WgzShaderSourceDXIL = null;
    var reflection: ?*const abi.WgzShaderReflection = null;
    var node: ?*const c.WGPUChainedStruct = desc.nextInChain;
    while (node) |n| : (node = n.next) {
        switch (n.sType) {
            c.WGPUSType_ShaderSourceWGSL => return .{ .bad = .init("WGSL is not accepted by the port; shaders are compiled at build time") },
            c.WGPUSType_ShaderSourceSPIRV => spirv = @ptrCast(@alignCast(n)),
            abi.s_type_dxil => dxil = @ptrCast(@alignCast(n)),
            abi.s_type_spirv_1_1 => spirv_1_1 = @ptrCast(@alignCast(n)),
            abi.s_type_reflection => reflection = @ptrCast(@alignCast(n)),
            else => {},
        }
    }
    if (spirv_1_1 != null and spirv == null) return .{ .bad = .init("the descriptor has SPIR-V for Vulkan 1.1 without its SPIR-V") };
    if (spirv == null and dxil == null) return .{ .bad = .init("the descriptor has no SPIR-V or DXIL source") };
    const refl = reflection orelse return .{ .bad = .init("the source has no reflection chained with it (shaders come from the build's shader step)") };
    if (refl.version != abi.abi_version) return .{ .bad = .print("the reflection has version {d}; the port reads version {d}", .{ refl.version, abi.abi_version }) };
    var words: []const u32 = &.{};
    if (spirv) |src| {
        if (src.codeSize < header_words or src.code == null) return .{ .bad = .init("the SPIR-V source is shorter than a SPIR-V header") };
        words = src.code[0..src.codeSize];
        if (words[0] != spirv_magic) return .{ .bad = .init("the source is not SPIR-V (wrong magic number)") };
    }
    var words_1_1: []const u32 = &.{};
    if (spirv_1_1) |src| {
        if (src.code_size < header_words) return .{ .bad = .init("the SPIR-V for Vulkan 1.1 is shorter than a SPIR-V header") };
        words_1_1 = src.code[0..src.code_size];
        if (words_1_1[0] != spirv_magic) return .{ .bad = .init("the SPIR-V for Vulkan 1.1 is not SPIR-V (wrong magic number)") };
    }
    const entries: ?[]const abi.WgzDxilEntry = if (dxil) |d| d.entries[0..d.entry_count] else null;
    if (entries) |e| if (e.len != refl.entry_point_count) return .{ .bad = .print("the DXIL source has {d} containers for the reflection's {d} entry points", .{ e.len, refl.entry_point_count }) };
    return .{ .ok = .{ .words = words, .words_1_1 = words_1_1, .dxil = entries, .reflection = refl } };
}

/// Why a module with SPIR-V (`spirv`) and DXIL (`dxil`) or not cannot be made on a device of `backend`: Vulkan takes SPIR-V, D3D12
/// takes DXIL. Null when it can.
pub fn payloadLack(backend: hal.Backend, spirv: bool, dxil: bool) ?[]const u8 {
    return switch (backend) {
        .vulkan => if (spirv) null else "the module has no SPIR-V, which the Vulkan backend takes",
        .d3d12 => if (dxil) null else "the module has no DXIL, which the D3D12 backend takes",
    };
}

/// Whether a module's DXIL source (`entries`, null for none) can be made on D3D12: it has one and no container is unavailable
/// (`abi.WgzDxilEntry.unavailable`).
pub fn dxilUsable(entries: ?[]const abi.WgzDxilEntry) bool {
    const list = entries orelse return false;
    for (list) |e| if (e.size == 0) return false;
    return true;
}

/// `WGPU_STRLEN`: a string view of this length is null-terminated.
const string_length = std.math.maxInt(usize);

/// The text of a string view: null data is the empty name, and `WGPU_STRLEN` means null-terminated.
pub fn viewText(v: c.WGPUStringView) []const u8 {
    const data = v.data orelse return "";
    return if (v.length == string_length) std.mem.span(data) else data[0..v.length];
}

/// One entry point of a module, with its reflection copied.
pub const EntryPoint = struct {
    name: [:0]const u8,
    /// One `WGPUShaderStage` bit.
    stage: u64,
    workgroup_size: [3]u32,
    resources: []const abi.WgzResource,
    inputs: []const abi.WgzIo,
    outputs: []const abi.WgzIo,
    /// The textures and samplers the entry point samples together.
    pairs: []const abi.WgzSamplePair,
    /// The bytes of immediates it reads (its variable's size rounded up to 4), and which 4-byte slots of them hold data.
    immediate_size: u32 = 0,
    immediate_slots: u32 = 0,
    /// The inter-stage built-ins it reads (`abi.InterStageBuiltin` bits).
    inter_stage_builtins: u32 = 0,
    /// The size of the `clip_distances` array it writes; 0 without one.
    clip_distances: u32 = 0,
    /// Whether its outputs are the two sources of dual-source blending.
    dual_source_blending: bool = false,
};

/// What looking up an entry point gave.
pub const Lookup = union(enum) { ok: *const EntryPoint, bad: events.Message };

/// A shader module.
pub const ShaderModule = struct {
    object: object.Object,
    device: *Device,
    /// Holds the entry points and everything they point to.
    arena: std.heap.ArenaAllocator,
    entries: []const EntryPoint = &.{},
    needs: Needs = .{},
    /// The device features the module's directives need (the reflection's `requires`).
    requires: adapter_mod.FeatureSet = .empty,
    /// The backend's module; null for a module without entry points.
    hal: ?hal.ShaderModule = null,

    pub const kind: object.Kind = .shader_module;

    /// A module for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUShaderModuleDescriptor) Allocator.Error!*ShaderModule {
        const self = try dev.gpa().create(ShaderModule);
        self.* = .{ .object = .init(.shader_module), .device = dev, .arena = .init(dev.gpa()) };
        object.retain(dev);
        self.build(desc) catch |e| {
            self.object.setState(.invalid);
            if (e == error.OutOfMemory) dev.fail(.out_of_memory, "wgpuDeviceCreateShaderModule", "out of memory", .{});
        };
        return self;
    }

    fn build(self: *ShaderModule, desc: *const c.WGPUShaderModuleDescriptor) !void {
        const dev = self.device;
        if (dev.isLost()) return error.Lost;
        const src = switch (sourceFrom(desc)) {
            .ok => |s| s,
            .bad => |m| {
                dev.fail(.validation, "wgpuDeviceCreateShaderModule", "{s}", .{m.text()});
                return error.Invalid;
            },
        };
        if (payloadLack(std.meta.activeTag(dev.hal), src.words.len != 0, dxilUsable(src.dxil))) |m| {
            dev.fail(.validation, "wgpuDeviceCreateShaderModule", "{s}", .{m});
            return error.Invalid;
        }
        const a = self.arena.allocator();
        const refl = src.reflection;
        for (refl.requires[0..refl.requires_count]) |value| {
            const f = adapter_mod.Feature.fromValue(value) orelse {
                dev.fail(.validation, "wgpuDeviceCreateShaderModule", "the reflection requires the feature {d}, which names none", .{value});
                return error.Invalid;
            };
            self.requires.insert(f);
        }
        const list = try a.alloc(EntryPoint, refl.entry_point_count);
        for (refl.entry_points[0..refl.entry_point_count], list) |*e, *out| {
            out.* = .{
                .name = try a.dupeSentinel(u8, viewText(e.name), 0),
                .stage = e.stage,
                .workgroup_size = e.workgroup_size,
                .resources = try a.dupe(abi.WgzResource, e.resources[0..e.resource_count]),
                .inputs = try a.dupe(abi.WgzIo, e.inputs[0..e.input_count]),
                .outputs = try a.dupe(abi.WgzIo, e.outputs[0..e.output_count]),
                .pairs = try a.dupe(abi.WgzSamplePair, e.pairs[0..e.pair_count]),
                .immediate_size = e.immediate_size,
                .immediate_slots = e.immediate_slots,
                .inter_stage_builtins = e.inter_stage_builtins,
                .clip_distances = e.clip_distances,
                .dual_source_blending = e.dual_source_blending != 0,
            };
            if (e.immediate_size > layout_mod.max_immediate_size or e.immediate_size % 4 != 0) {
                dev.fail(.validation, "wgpuDeviceCreateShaderModule", "the reflection gives the entry point {s} {d} bytes of immediates, not a multiple of 4 up to {d}", .{ out.name, e.immediate_size, layout_mod.max_immediate_size });
                return error.Invalid;
            }
        }
        self.entries = list;
        self.needs = needsOf(src.words);
        if (list.len == 0) return;
        self.hal = dev.hal.createShaderModule(.{ .words = src.words, .words_1_1 = src.words_1_1, .dxil = src.dxil }) catch |e| {
            dev.failCreation("wgpuDeviceCreateShaderModule", "shader module", e);
            return e;
        };
    }

    /// Frees the module.
    pub fn destroy(self: *ShaderModule) void {
        const dev = self.device;
        if (self.hal) |m| dev.hal.destroyShaderModule(m);
        self.arena.deinit();
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// The first feature the module requires that `have` lacks, or null. Pipeline creation stops on one in every build: SPIR-V
    /// using a feature the Vulkan device was not created with is undefined behaviour.
    pub fn missingFeature(self: *const ShaderModule, have: adapter_mod.FeatureSet) ?adapter_mod.Feature {
        var it = self.requires.differenceWith(have).iterator();
        return it.next();
    }

    /// Why a call cannot use this module because of its state, or null.
    pub fn stateProblem(self: *const ShaderModule) ?[]const u8 {
        return if (self.object.state() == .valid) null else "the shader module is invalid";
    }

    /// The entry point `name` of stage `stage`. An empty name picks the only entry point of that stage.
    pub fn lookup(self: *const ShaderModule, name: []const u8, stage: u64) Lookup {
        if (name.len == 0) {
            var found: ?*const EntryPoint = null;
            for (self.entries) |*e| {
                if (e.stage != stage) continue;
                if (found != null) return .{ .bad = .init("no entry point name was given and the module has several of this stage") };
                found = e;
            }
            return if (found) |e| .{ .ok = e } else .{ .bad = .init("the module has no entry point of this stage") };
        }
        for (self.entries) |*e| {
            if (!std.mem.eql(u8, e.name, name)) continue;
            if (e.stage != stage) return .{ .bad = .print("the entry point {s} is not of the stage the pipeline needs", .{name}) };
            return .{ .ok = e };
        }
        return .{ .bad = .print("the module has no entry point {s}", .{name}) };
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn instr(op: u32, len: u32) u32 {
    return (len << 16) | op;
}

test "needsOf reads the capabilities and stops at the first other instruction" {
    const words = [_]u32{ spirv_magic, 0x10300, 0, 10, 0, instr(17, 2), 1, instr(17, 2), 35, instr(17, 2), 49, instr(17, 2), 56, instr(14, 3), 0, 1, instr(17, 2), 5379 };
    const n = needsOf(&words);
    try testing.expect(n.extended_formats and n.write_without_format and n.sample_rate_shading);
    // capabilities after the memory model do not count
    const late = [_]u32{ spirv_magic, 0x10300, 0, 10, 0, instr(17, 2), 1, instr(14, 3), 0, 1, instr(17, 2), 35 };
    try testing.expect(!needsOf(&late).sample_rate_shading);
    // a truncated or empty list is none
    try testing.expectEqual(Needs{}, needsOf(words[0..5]));
    try testing.expectEqual(Needs{}, needsOf(&[_]u32{ spirv_magic, 0, 0, 0, 0, instr(17, 2) }));
    try testing.expectEqual(Needs{}, needsOf(&[_]u32{ spirv_magic, 0, 0, 0, 0, instr(17, 1), 35 }));
}

test "a string view is its length, or null-terminated when it says so, or empty without data" {
    try testing.expectEqualStrings("abc", viewText(.{ .data = "abcdef", .length = 3 }));
    try testing.expectEqualStrings("abc", viewText(.{ .data = "abc", .length = string_length }));
    try testing.expectEqualStrings("", viewText(.{ .data = null, .length = 0 }));
    try testing.expectEqualStrings("", viewText(.{ .data = null, .length = string_length }));
}

const no_entries: [0]abi.WgzEntryPoint = .{};

fn reflectionWith(version: u32) abi.WgzShaderReflection {
    return .{ .chain = .{ .next = null, .sType = abi.s_type_reflection }, .version = version, .entry_point_count = 0, .entry_points = &no_entries };
}

test "a descriptor needs SPIR-V and reflection of this version, and says so when it has WGSL" {
    const words = [_]u32{ spirv_magic, 0, 0, 0, 0 };
    var refl = reflectionWith(abi.abi_version);
    var spirv: c.WGPUShaderSourceSPIRV = .{ .chain = .{ .next = &refl.chain, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = words.len, .code = &words };
    var desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &spirv.chain };
    try testing.expectEqual(@as(usize, 5), sourceFrom(&desc).ok.words.len);
    refl.version = abi.abi_version + 1;
    var text: [64]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&text, "the reflection has version {d}; the port reads version {d}", .{ abi.abi_version + 1, abi.abi_version }), sourceFrom(&desc).bad.text());
    refl.version = abi.abi_version;
    spirv.chain.next = null;
    try testing.expect(std.mem.indexOf(u8, sourceFrom(&desc).bad.text(), "no reflection") != null);
    desc.nextInChain = null;
    try testing.expectEqualStrings("the descriptor has no SPIR-V or DXIL source", sourceFrom(&desc).bad.text());
    var wgsl: c.WGPUShaderSourceWGSL = .{ .chain = .{ .next = null, .sType = c.WGPUSType_ShaderSourceWGSL }, .code = .{ .data = "fn f() {}", .length = 9 } };
    desc.nextInChain = &wgsl.chain;
    try testing.expectEqualStrings("WGSL is not accepted by the port; shaders are compiled at build time", sourceFrom(&desc).bad.text());
    // a chain with an unknown struct first still finds the SPIR-V
    var other: c.WGPUChainedStruct = .{ .next = &spirv.chain, .sType = 0x7777 };
    spirv.chain.next = &refl.chain;
    desc.nextInChain = &other;
    try testing.expect(sourceFrom(&desc) == .ok);
}

test "a descriptor may carry DXIL instead of SPIR-V, or both, with one container per entry point" {
    const words = [_]u32{ spirv_magic, 0, 0, 0, 0 };
    const containers = [_]abi.WgzDxilEntry{.{ .container = "DXBC", .size = 4, .system = .none }};
    var refl = reflectionWith(abi.abi_version);
    refl.entry_point_count = 1;
    // sourceFrom reads only the count
    var dxil: abi.WgzShaderSourceDXIL = .{ .chain = .{ .next = &refl.chain, .sType = abi.s_type_dxil }, .entry_count = 1, .entries = &containers };
    var desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &dxil.chain };
    const only = sourceFrom(&desc).ok;
    try testing.expectEqual(@as(usize, 0), only.words.len);
    try testing.expectEqualStrings("DXBC", only.dxil.?[0].bytes());
    var spirv: c.WGPUShaderSourceSPIRV = .{ .chain = .{ .next = &dxil.chain, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = words.len, .code = &words };
    desc.nextInChain = &spirv.chain;
    const both = sourceFrom(&desc).ok;
    try testing.expect(both.words.len == 5 and both.dxil.?.len == 1);
    dxil.entry_count = 0;
    try testing.expectEqualStrings("the DXIL source has 0 containers for the reflection's 1 entry points", sourceFrom(&desc).bad.text());
}

test "a descriptor may carry SPIR-V for a Vulkan 1.1 device beside its SPIR-V, never alone, and checked as SPIR-V" {
    const words = [_]u32{ spirv_magic, 0, 0, 0, 0 };
    var words_1_1 = [_]u32{ spirv_magic, 0, 0, 0, 0, 0 };
    var refl = reflectionWith(abi.abi_version);
    var v11: abi.WgzShaderSourceSPIRV11 = .{ .chain = .{ .next = &refl.chain, .sType = abi.s_type_spirv_1_1 }, .code_size = words_1_1.len, .code = &words_1_1 };
    var spirv: c.WGPUShaderSourceSPIRV = .{ .chain = .{ .next = &v11.chain, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = words.len, .code = &words };
    var desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &spirv.chain };
    const both = sourceFrom(&desc).ok;
    try testing.expect(both.words.len == 5 and both.words_1_1.len == 6);
    // Without it, the 1.1 words are empty: the module's words serve both paths.
    spirv.chain.next = &refl.chain;
    try testing.expectEqual(@as(usize, 0), sourceFrom(&desc).ok.words_1_1.len);
    desc.nextInChain = &v11.chain;
    try testing.expectEqualStrings("the descriptor has SPIR-V for Vulkan 1.1 without its SPIR-V", sourceFrom(&desc).bad.text());
    spirv.chain.next = &v11.chain;
    desc.nextInChain = &spirv.chain;
    words_1_1[0] = 0x12345678;
    try testing.expectEqualStrings("the SPIR-V for Vulkan 1.1 is not SPIR-V (wrong magic number)", sourceFrom(&desc).bad.text());
    v11.code_size = 4;
    try testing.expectEqualStrings("the SPIR-V for Vulkan 1.1 is shorter than a SPIR-V header", sourceFrom(&desc).bad.text());
}

test "DXIL with an unavailable container is no DXIL to D3D12" {
    const good: abi.WgzDxilEntry = .{ .container = "DXBC", .size = 4, .system = .none };
    const unavailable: abi.WgzDxilEntry = .unavailable;
    try testing.expect(dxilUsable(&.{ good, good }));
    try testing.expect(dxilUsable(&.{}));
    try testing.expect(!dxilUsable(&.{ good, unavailable }));
    try testing.expect(!dxilUsable(null));
}

test "each backend takes its own payload" {
    try testing.expect(payloadLack(.vulkan, true, false) == null);
    try testing.expectEqualStrings("the module has no SPIR-V, which the Vulkan backend takes", payloadLack(.vulkan, false, true).?);
    try testing.expect(payloadLack(.d3d12, false, true) == null);
    try testing.expectEqualStrings("the module has no DXIL, which the D3D12 backend takes", payloadLack(.d3d12, true, false).?);
}

test "SPIR-V that is too short or has the wrong magic is refused" {
    var words = [_]u32{ spirv_magic, 0, 0, 0, 0 };
    const refl = reflectionWith(abi.abi_version);
    var spirv: c.WGPUShaderSourceSPIRV = .{ .chain = .{ .next = @constCast(&refl.chain), .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = 4, .code = &words };
    const desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &spirv.chain };
    try testing.expect(std.mem.indexOf(u8, sourceFrom(&desc).bad.text(), "shorter than") != null);
    spirv.codeSize = 5;
    spirv.code = null;
    try testing.expect(std.mem.indexOf(u8, sourceFrom(&desc).bad.text(), "shorter than") != null);
    spirv.code = &words;
    words[0] = 0x12345678;
    try testing.expect(std.mem.indexOf(u8, sourceFrom(&desc).bad.text(), "wrong magic") != null);
}

fn entryOf(name: [:0]const u8, stage: u64) EntryPoint {
    return .{ .name = name, .stage = stage, .workgroup_size = .{ 0, 0, 0 }, .resources = &.{}, .inputs = &.{}, .outputs = &.{}, .pairs = &.{} };
}

test "an entry point is found by name and stage, or as the only one of its stage when unnamed" {
    var list = [_]EntryPoint{ entryOf("vs", c.WGPUShaderStage_Vertex), entryOf("fs", c.WGPUShaderStage_Fragment), entryOf("main", c.WGPUShaderStage_Compute) };
    var m: ShaderModule = .{ .object = .init(.shader_module), .device = undefined, .arena = undefined, .entries = &list };
    try testing.expectEqualStrings("fs", m.lookup("fs", c.WGPUShaderStage_Fragment).ok.name);
    try testing.expectEqualStrings("main", m.lookup("", c.WGPUShaderStage_Compute).ok.name);
    try testing.expectEqualStrings("the module has no entry point nope", m.lookup("nope", c.WGPUShaderStage_Compute).bad.text());
    try testing.expectEqualStrings("the entry point vs is not of the stage the pipeline needs", m.lookup("vs", c.WGPUShaderStage_Compute).bad.text());
    var two = [_]EntryPoint{ entryOf("a", c.WGPUShaderStage_Compute), entryOf("b", c.WGPUShaderStage_Compute) };
    m.entries = &two;
    try testing.expect(std.mem.indexOf(u8, m.lookup("", c.WGPUShaderStage_Compute).bad.text(), "several") != null);
    try testing.expectEqualStrings("the module has no entry point of this stage", m.lookup("", c.WGPUShaderStage_Vertex).bad.text());
    m.entries = &.{};
    try testing.expect(m.lookup("main", c.WGPUShaderStage_Compute) == .bad);
}
