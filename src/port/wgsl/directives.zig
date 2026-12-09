//! Directives: the extensions `enable` turns on, the language features `requires` names, and the device features a module needs
//! because of them (docs/design/native-features.md, "Shaders"). Read once the module parses, before any other check, as Tint does.
const std = @import("std");
const ast = @import("ast.zig");
const diag = @import("diag.zig");

/// An extension `enable` may name: the spec's, then wgz's own for native-tier constructs (`wgz_<feature>`).
pub const Extension = enum {
    f16,
    clip_distances,
    dual_source_blending,
    subgroups,
    primitive_index,
    wgz_binding_arrays,
    wgz_shader_int64,
    wgz_shader_int64_atomics,
};

/// The spec's language features, which `requires` may name.
pub const LanguageFeature = enum {
    readonly_and_readwrite_storage_textures,
    packed_4x8_integer_dot_product,
    unrestricted_pointer_parameters,
    pointer_composite_access,
    uniform_buffer_standard_layout,
    subgroup_id,
    subgroup_uniformity,
    texture_and_sampler_let,
    texture_formats_tier1,
    linear_indexing,
    immediate_address_space,
};

/// A device feature a module needs. Each name is a tag of `shader_abi.Feature`, which the front end does not import (it builds
/// as a host tool without webgpu.h); `shader_abi_tests.zig` checks the names.
pub const Need = enum {
    shader_f16,
    clip_distances,
    dual_source_blending,
    subgroups,
    primitive_index,
    binding_arrays,
    shader_int64,
    shader_int64_atomics,
    immediates,
    texture_formats_tier1,
};

/// The extensions a module enables.
pub const Extensions = std.EnumSet(Extension);

/// The device features a module needs.
pub const Needs = std.EnumSet(Need);

/// The device feature `e` needs.
pub fn extensionNeed(e: Extension) Need {
    return switch (e) {
        .f16 => .shader_f16,
        .clip_distances => .clip_distances,
        .dual_source_blending => .dual_source_blending,
        .subgroups => .subgroups,
        .primitive_index => .primitive_index,
        .wgz_binding_arrays => .binding_arrays,
        .wgz_shader_int64 => .shader_int64,
        .wgz_shader_int64_atomics => .shader_int64_atomics,
    };
}

/// The device feature `f` needs, if any: `immediate_address_space` needs `immediates`, and `texture_formats_tier1` (which lets
/// storage textures name the 16-bit normalised formats) the device feature of that name, without which no such texture exists.
/// The others need nothing of the device.
pub fn languageNeed(f: LanguageFeature) ?Need {
    return switch (f) {
        .immediate_address_space => .immediates,
        .texture_formats_tier1 => .texture_formats_tier1,
        else => null,
    };
}

/// What a module's directives say.
pub const Directives = struct {
    enabled: Extensions = .empty,
    requires: Needs = .empty,
    /// The first unknown extension or language feature, if any.
    diagnostic: ?diag.Diagnostic = null,
};

/// Reads the `enable` and `requires` directives of `tree`, which parsed. An unknown name is an error at the name (Tint's
/// messages, allocated with `gpa`); `diagnostic` directives are left to the resolver.
pub fn read(gpa: std.mem.Allocator, tree: ast.Ast) std.mem.Allocator.Error!Directives {
    var out: Directives = .{};
    const root = tree.data(0);
    for (tree.list(root.lhs, root.rhs)) |n| {
        const tag = tree.tag(n);
        if (tag != .enable_directive and tag != .requires_directive) continue;
        const d = tree.data(n);
        for (tree.list(d.lhs, d.rhs)) |token| {
            const name = tree.tokenText(token);
            if (tag == .enable_directive) {
                const e = std.meta.stringToEnum(Extension, name) orelse return fail(out, tree, token, "expected extension");
                out.enabled.insert(e);
                out.requires.insert(extensionNeed(e));
            } else {
                const f = std.meta.stringToEnum(LanguageFeature, name) orelse return fail(out, tree, token, try std.fmt.allocPrint(gpa, "feature '{s}' is not supported", .{name}));
                if (languageNeed(f)) |need| out.requires.insert(need);
            }
        }
    }
    return out;
}

fn fail(out: Directives, tree: ast.Ast, token: u32, message: []const u8) Directives {
    var r = out;
    r.diagnostic = .{ .span = tree.tokens[token].span(), .message = message };
    return r;
}

/// The extension a predeclared name needs, if any: the `f16` types, the subgroup and quad built-in functions, `binding_array` and
/// the 64-bit integers.
pub fn gate(name: []const u8) ?Extension {
    if (std.mem.eql(u8, name, "f16")) return .f16;
    if (std.mem.eql(u8, name, "i64") or std.mem.eql(u8, name, "u64")) return .wgz_shader_int64;
    if (std.mem.eql(u8, name, "binding_array")) return .wgz_binding_arrays;
    if (name.len >= 4 and name[name.len - 1] == 'h' and (std.mem.startsWith(u8, name, "vec") or std.mem.startsWith(u8, name, "mat"))) return .f16;
    if (std.mem.startsWith(u8, name, "subgroup") or std.mem.startsWith(u8, name, "quad")) return .subgroups;
    return null;
}

const parser = @import("parser.zig");

fn readText(arena: std.mem.Allocator, text: []const u8) !Directives {
    const parsed = try parser.parse(arena, text);
    try std.testing.expect(parsed.diagnostic == null);
    return read(arena, parsed.ast);
}

test "enable turns extensions on and each needs its device feature" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const d = try readText(arena.allocator(), "enable f16, subgroups;\nenable wgz_binding_arrays;\nfn f() {}");
    try std.testing.expect(d.diagnostic == null);
    try std.testing.expect(d.enabled.contains(.f16) and d.enabled.contains(.subgroups) and d.enabled.contains(.wgz_binding_arrays));
    try std.testing.expectEqual(@as(usize, 3), d.requires.count());
    try std.testing.expect(d.requires.contains(.shader_f16) and d.requires.contains(.subgroups) and d.requires.contains(.binding_arrays));
}

test "requires names language features; only immediate_address_space and texture_formats_tier1 need a device feature" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const none = try readText(arena.allocator(), "requires readonly_and_readwrite_storage_textures, pointer_composite_access;");
    try std.testing.expect(none.diagnostic == null and none.requires.count() == 0 and none.enabled.count() == 0);
    const imm = try readText(arena.allocator(), "requires immediate_address_space;");
    try std.testing.expect(imm.requires.contains(.immediates));
    const tier1 = try readText(arena.allocator(), "requires texture_formats_tier1;");
    try std.testing.expect(tier1.requires.contains(.texture_formats_tier1) and tier1.requires.count() == 1);
    const bad = try readText(arena.allocator(), "requires subgroup_id, foo;");
    try std.testing.expectEqualStrings("feature 'foo' is not supported", bad.diagnostic.?.message);
}

test "an unknown name is an error at the name, and stops the reading" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "enable f16, wgz_bogus, subgroups;";
    const d = try readText(arena.allocator(), text);
    try std.testing.expectEqualStrings("expected extension", d.diagnostic.?.message);
    try std.testing.expectEqual(@as(u32, 12), d.diagnostic.?.span.start);
    try std.testing.expect(!d.enabled.contains(.subgroups));
}

test "the gated predeclared names" {
    for ([_][]const u8{ "f16", "vec2h", "vec4h", "mat2x2h", "mat4x3h" }) |n| try std.testing.expectEqual(Extension.f16, gate(n).?);
    for ([_][]const u8{ "subgroupAdd", "subgroupBallot", "quadBroadcast", "quadSwapX" }) |n| try std.testing.expectEqual(Extension.subgroups, gate(n).?);
    for ([_][]const u8{ "i64", "u64" }) |n| try std.testing.expectEqual(Extension.wgz_shader_int64, gate(n).?);
    for ([_][]const u8{ "vec2", "vec2f", "mat2x2f", "f32", "max", "textureSample" }) |n| try std.testing.expectEqual(@as(?Extension, null), gate(n));
}
