const std = @import("std");
const wgz = @import("wgz");
const wgz_input = @import("wgz_input");
const shaders = @import("shaders");
const expect = @import("expect");

/// Whether the build made SPIR-V (a port build, or `-Dshader-format=spirv`) rather than WGSL text.
const spirv = @hasField(wgz.gpu.ShaderCode, "spirv");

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
    if (spirv) return error.SkipZigTest;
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
    try std.testing.expectEqual(@as(u32, 3), r.version); // the ABI of this wgz: `shader_abi.abi_version`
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
    if (spirv) {
        try std.testing.expectEqual(@as(u32, 1), shaders.imported.reflection.entry_points[0].workgroup_size[0]);
    } else {
        try std.testing.expectEqualStrings("@compute @workgroup_size(1) fn main() {}", shaders.imported.wgsl);
    }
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
    if (spirv) try std.testing.expectEqual(@as(u32, 1), web.reflection.requires_count);
    const native = tiers.native_variant;
    if (wgz.gpu.impl == .port) {
        try std.testing.expect(native.available and native.requires.contains(.binding_arrays));
        try std.testing.expectEqual(@as(u32, 5), try workgroupX(native));
        if (spirv) try std.testing.expectEqual(@as(u32, @backingInt(wgz.gpu.Feature.binding_arrays)), native.reflection.requires[0]);
    } else {
        try std.testing.expect(!native.available);
        try std.testing.expectEqual(@as(usize, 0), if (spirv) native.spirv.len else native.wgsl.len);
    }
}

/// The workgroup size of `code`'s entry point, which tells the sets' shaders apart in either format.
fn workgroupX(code: wgz.gpu.ShaderCode) !u32 {
    if (spirv) return code.reflection.entry_points[0].workgroup_size[0];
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
