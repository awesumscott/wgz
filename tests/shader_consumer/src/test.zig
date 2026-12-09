const std = @import("std");
const wgz = @import("wgz");
const wgz_input = @import("wgz_input");
const shaders = @import("shaders");
const expect = @import("expect");

/// Whether the build made SPIR-V (a port build with Vulkan, or `-Dshader-format=spirv`).
const spirv = @hasField(wgz.gpu.ShaderCode, "spirv");
/// Whether the build made DXIL (a port build with D3D12).
const dxil = @hasField(wgz.gpu.ShaderCode, "dxil");
/// Whether the build compiled its shaders (into SPIR-V, DXIL or both) rather than keeping WGSL text.
const compiled = spirv or dxil;

fn hasBackend(b: wgz.gpu.BackendType) bool {
    return std.mem.indexOfScalar(wgz.gpu.BackendType, wgz.gpu.backends, b) != null;
}

test "-Dgpu-backends given to this build reaches wgz, and a port build carries the payload of each of its backends and no other" {
    if (expect.gpu_backends) |want| {
        var names: [2][]const u8 = undefined;
        for (wgz.gpu.backends, 0..) |b, i| names[i] = @tagName(b);
        const got = try std.mem.join(std.testing.allocator, ",", names[0..wgz.gpu.backends.len]);
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings(want, got);
    }
    if (wgz.gpu.impl != .port) {
        try std.testing.expectEqual(@as(usize, 0), wgz.gpu.backends.len);
        return error.SkipZigTest;
    }
    try std.testing.expectEqual(hasBackend(.vulkan), spirv);
    try std.testing.expectEqual(hasBackend(.d3d12), dxil);
    // The port names no backend by default: it chooses per machine among those compiled in.
    try std.testing.expectEqual(wgz.gpu.BackendType.default, wgz.gpu.default_backend);
    if (dxil) {
        // `hello` has one entry point: one signed container, which reads no system constants
        try std.testing.expectEqual(@as(usize, 1), shaders.hello.dxil.len);
        try std.testing.expectEqualStrings("DXBC", shaders.hello.dxil[0].bytes()[0..4]);
        try std.testing.expect(shaders.hello.dxil[0].system == .none);
    }
}

/// Whether `bytes` holds `reversed` read backwards. The name is reversed at run time, so the test's own literal is not a match.
fn holdsReversed(bytes: []const u8, comptime reversed: []const u8) bool {
    var name: [reversed.len]u8 = reversed[0..reversed.len].*;
    std.mem.reverse(u8, &name);
    return std.mem.find(u8, bytes, &name) != null;
}

test "a port build's binary holds the loader of each of its backends and no other's" {
    if (wgz.gpu.impl != .port) return error.SkipZigTest;
    const io = std.testing.io;
    const path = try std.process.executablePathAlloc(io, std.testing.allocator);
    defer std.testing.allocator.free(path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(bytes);
    // the entry points each backend's loader looks up by name: vkGetInstanceProcAddr and D3D12CreateDevice
    try std.testing.expectEqual(hasBackend(.vulkan), holdsReversed(bytes, "rddAcorPecnatsnIteGkv"));
    try std.testing.expectEqual(hasBackend(.d3d12), holdsReversed(bytes, "eciveDetaerC21D3D"));
}

// The generated module's shaders are the very type wgz's `createShaderModule` takes.
comptime {
    std.debug.assert(@TypeOf(shaders.hello) == wgz.gpu.ShaderCode);
}

// The `wgz_input` the wgz dependency publishes is the module wgz imports, not a second copy of the files.
comptime {
    std.debug.assert(wgz.input.Key == wgz_input.Key);
    std.debug.assert(wgz.sync.Waker == wgz_input.sync.Waker);
}

test "a shader composes an embedded file and a spliced constant" {
    if (compiled) return error.SkipZigTest;
    try std.testing.expectEqualStrings(
        "const tile = 64u;\n// from body.wgsl\n" ++
            "@group(0) @binding(0) var<storage, read_write> data: array<u32>;\n" ++
            "@compute @workgroup_size(tile) fn main(@builtin(global_invocation_id) id: vec3u) { data[id.x] = tile; }\n",
        shaders.hello.wgsl,
    );
}

test "in a SPIR-V build a shader holds its words and its reflection" {
    if (!spirv) return error.SkipZigTest;
    const code = shaders.hello;
    try std.testing.expectEqual(@as(u32, 0x07230203), code.spirv[0]);
    const r = code.reflection;
    try std.testing.expectEqual(@as(u32, 8), r.version); // the ABI of this wgz: `shader_abi.abi_version`
    try std.testing.expectEqual(@as(u32, 0), r.entry_points[0].pair_count);
    try std.testing.expectEqual(@as(u32, 1), r.entry_point_count);
    const ep = r.entry_points[0];
    try std.testing.expectEqualStrings("main", ep.name.data[0..ep.name.length]);
    try std.testing.expectEqual([3]u32{ 64, 1, 1 }, ep.workgroup_size);
    try std.testing.expectEqual(@as(u32, 1), ep.resource_count);
    try std.testing.expect(ep.resources[0].kind == .storage_buffer);
    try std.testing.expectEqual(@as(u32, 0), ep.resources[0].group);
    try std.testing.expectEqual(@as(u64, 4), ep.resources[0].min_binding_size);
}

test "a shader may come from an imported module" {
    if (compiled) {
        try std.testing.expectEqual(@as(u32, 1), shaders.imported.reflection.entry_points[0].workgroup_size[0]);
    } else {
        try std.testing.expectEqualStrings("@compute @workgroup_size(1) fn main() {}", shaders.imported.wgsl);
    }
}

test "a dependent's test build carries the Vulkan 1.1 words only on Android: wgz's own tests alone force the 1.1 path" {
    if (!spirv or wgz.gpu.impl != .port) return error.SkipZigTest;
    try std.testing.expectEqual(@import("builtin").target.abi.isAndroid(), shaders.zeroed.spirv_1_1.len != 0);
}

test "only the byte strings are shaders" {
    try std.testing.expect(!@hasDecl(shaders, "tile_size"));
    try std.testing.expect(!@hasDecl(shaders, "notAShader"));
}

test "a web-tier variant reaches every build with its requirement, a native-tier one only the port" {
    const tiers = @import("tiers");
    const web = tiers.web_variant;
    try std.testing.expect(web.available and web.requires.contains(.shader_f16) and web.requires.count() == 1);
    try std.testing.expectEqual(@as(u32, 4), try workgroupX(web));
    if (compiled) try std.testing.expectEqual(@as(u32, 1), web.reflection.requires_count);
    const native = tiers.native_variant;
    if (wgz.gpu.impl == .port) {
        try std.testing.expect(native.available and native.requires.contains(.binding_arrays));
        try std.testing.expectEqual(@as(u32, 5), try workgroupX(native));
        if (compiled) try std.testing.expectEqual(@as(u32, @backingInt(wgz.gpu.Feature.binding_arrays)), native.reflection.requires[0]);
    } else {
        try std.testing.expect(!native.available);
        try std.testing.expectEqual(@as(usize, 0), if (spirv) native.spirv.len else native.wgsl.len);
    }
}

test "the 64-bit integer variants need their features, and reach only the port" {
    const tiers = @import("tiers");
    const wide = tiers.int64_variant;
    const atomics = tiers.int64_atomics_variant;
    if (wgz.gpu.impl == .port) {
        try std.testing.expect(wide.available and wide.requires.contains(.shader_int64) and wide.requires.count() == 1);
        try std.testing.expect(atomics.available and atomics.requires.contains(.shader_int64) and atomics.requires.contains(.shader_int64_atomics) and atomics.requires.count() == 2);
        try std.testing.expectEqual(@as(u32, 6), try workgroupX(wide));
        try std.testing.expectEqual(@as(u32, 7), try workgroupX(atomics));
    } else {
        try std.testing.expect(!wide.available and !atomics.available);
        try std.testing.expectEqual(@as(usize, 0), if (spirv) wide.spirv.len + atomics.spirv.len else wide.wgsl.len + atomics.wgsl.len);
    }
}

/// The workgroup size of `code`'s entry point, which tells the sets' shaders apart in either format.
fn workgroupX(code: wgz.gpu.ShaderCode) !u32 {
    if (compiled) return code.reflection.entry_points[0].workgroup_size[0];
    const key = "@workgroup_size(";
    const at = std.mem.find(u8, code.wgsl, key) orelse return error.TestUnexpectedResult;
    return std.fmt.parseInt(u32, code.wgsl[at + key.len ..][0..1], 10);
}

test "each distinct set file gets its own module, however its path is named" {
    const sets_shaders = @import("sets_shaders");
    const sets_shaders_dep = @import("sets_shaders_dep");
    const sets_other = @import("sets_other");
    try std.testing.expect(!@hasDecl(sets_shaders, "hello"));
    try std.testing.expectEqual(@as(u32, 2), try workgroupX(sets_shaders.from_sets));
    try std.testing.expectEqual(@as(u32, 2), try workgroupX(sets_shaders_dep.from_sets));
    try std.testing.expect(!@hasDecl(sets_other, "from_sets"));
    try std.testing.expectEqual(@as(u32, 3), try workgroupX(sets_other.other));
}

test "-Dport-validation given to this build reaches wgz" {
    const want = expect.port_validation orelse return error.SkipZigTest;
    try std.testing.expectEqual(wgz.gpu.impl != .port or want, wgz.gpu.validates);
}
