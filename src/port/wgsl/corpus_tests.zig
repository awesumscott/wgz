//! Round trips over wgz's own shaders. They are not copied: the texts come from the shader build step (`wgz_shader_texts`, the
//! composed text of each entry of `src/shaders.zig`), plus the one-line string in `wasm_check.zig`, so a shader that changes is
//! tested as it changes. The web demo's shader is `web/demo/demo.wgsl`, outside this module's package path; `case_tests.zig` reads
//! it through the build's `cases` module.
const std = @import("std");
const texts = @import("wgz_shader_texts");
const wgz_shaders = @import("wgz_shaders");
const abi = @import("shader_abi");
const tests = @import("parser_tests.zig");
const golden = @import("golden.zig");

test "the shader set's shaders round trip" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // The set holds the 10 acid shaders and the 9 of the native tests.
    try std.testing.expect(texts.all.len >= 19);
    for (texts.all) |s| _ = try tests.expectRoundTrip(arena.allocator(), s.text);
}

test "the shader set's names are unique, and wgz_shaders holds each text" {
    const decls = @typeInfo(wgz_shaders).@"struct".decl_names;
    for (texts.all, 0..) |s, i| {
        try std.testing.expect(s.text.len > 0);
        for (texts.all[i + 1 ..]) |other| try std.testing.expect(!std.mem.eql(u8, s.name, other.name));
        // `wgz_shaders` is built from the same dump, so what the tests create modules from is the text checked here (in a `spirv` build,
        // the compiled module, whose words `shader_abi_tests.zig` checks).
        inline for (decls) |n| {
            // A shader whose requirements the build cannot have (`ShaderCode.unavailable`: immediates on wgpu-native) holds nothing.
            if (std.mem.eql(u8, n, s.name) and @field(wgz_shaders, n).available) switch (abi.format) {
                .wgsl => try std.testing.expectEqualStrings(s.text, @field(wgz_shaders, n).wgsl),
                .spirv, .spirv_dxil => try std.testing.expect(@field(wgz_shaders, n).spirv.len > 5),
                .dxil => try std.testing.expectEqual(@as(usize, @field(wgz_shaders, n).reflection.entry_point_count), @field(wgz_shaders, n).dxil.len),
            };
        }
    }
    try std.testing.expectEqual(texts.all.len, decls.len);
}

test "wasm_check.zig shader round trips" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = try golden.oneLineShaders(arena.allocator(), @embedFile("../../wasm_check.zig"));
    try std.testing.expectEqual(@as(usize, 1), found.len);
    for (found) |s| _ = try tests.expectRoundTrip(arena.allocator(), s);
}
