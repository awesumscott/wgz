//! The payloads of a set built for `-Dgpu-backends`, without the `wgz` module: SPIR-V with Vulkan, DXIL with D3D12, and no other.
//! It runs where the `wgz` module does not build yet (D3D12 alone, `wgz_build.d3d12_alone_builds`).
const std = @import("std");
const shaders = @import("shaders");
const expect = @import("expect");

const Code = @TypeOf(shaders.hello);

test "a set built for -Dgpu-backends holds the payload of each backend and no other" {
    const want = expect.gpu_backends orelse return error.SkipZigTest;
    const vulkan = std.mem.find(u8, want, "vulkan") != null;
    const d3d12 = std.mem.find(u8, want, "d3d12") != null;
    try std.testing.expectEqual(vulkan, @hasField(Code, "spirv"));
    try std.testing.expectEqual(d3d12, @hasField(Code, "dxil"));
    try std.testing.expect(!@hasField(Code, "wgsl"));
    if (comptime @hasField(Code, "spirv")) try std.testing.expectEqual(@as(u32, 0x07230203), shaders.hello.spirv[0]);
    if (comptime @hasField(Code, "dxil")) {
        try std.testing.expectEqual(@as(usize, 1), shaders.hello.dxil.len);
        try std.testing.expectEqualStrings("DXBC", shaders.hello.dxil[0].bytes()[0..4]);
    }
}
