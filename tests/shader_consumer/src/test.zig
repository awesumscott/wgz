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
