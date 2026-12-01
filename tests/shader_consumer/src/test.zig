const std = @import("std");
const wgz = @import("wgz");
const shaders = @import("shaders");

// The generated module's shaders are the very type wgz's `createShaderModule` takes.
comptime {
    std.debug.assert(@TypeOf(shaders.hello) == wgz.gpu.ShaderCode);
}

test "a shader composes an embedded file and a spliced constant" {
    try std.testing.expectEqualStrings(
        "const tile = 64u;\n// from body.wgsl\n" ++
            "@group(0) @binding(0) var<storage, read_write> data: array<u32>;\n" ++
            "@compute @workgroup_size(tile) fn main(@builtin(global_invocation_id) id: vec3u) { data[id.x] = tile; }\n",
        shaders.hello.wgsl,
    );
}

test "a shader may come from an imported module" {
    try std.testing.expectEqualStrings("@compute @workgroup_size(1) fn main() {}", shaders.imported.wgsl);
}

test "only the byte strings are shaders" {
    try std.testing.expect(!@hasDecl(shaders, "tile_size"));
    try std.testing.expect(!@hasDecl(shaders, "notAShader"));
}

test "each distinct set file gets its own module, however its path is named" {
    const sets_shaders = @import("sets_shaders");
    const sets_shaders_dep = @import("sets_shaders_dep");
    const sets_other = @import("sets_other");
    try std.testing.expect(!@hasDecl(sets_shaders, "hello"));
    try std.testing.expectEqualStrings("@compute @workgroup_size(2) fn main() {}", sets_shaders.from_sets.wgsl);
    try std.testing.expectEqualStrings("@compute @workgroup_size(2) fn main() {}", sets_shaders_dep.from_sets.wgsl);
    try std.testing.expect(!@hasDecl(sets_other, "from_sets"));
    try std.testing.expectEqualStrings("@compute @workgroup_size(3) fn main() {}", sets_other.other.wgsl);
}
