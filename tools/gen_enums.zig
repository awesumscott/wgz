//! Generates `web/wgz_enums.js` from the enums of the translated `webgpu.h` (the build's `c` module, built from the
//! header alone, as the wasm build sees it).
//!
//! usage: gen_enums                 (print the file to stdout)
//!        gen_enums --check <file>  (exit 1 unless <file> is byte-identical to the generated text)
//!
//! `zig build gen-enums` rewrites the checked-in file; `zig build check-enums` (part of `test`, `web-test`, `web-demo`)
//! fails when it is stale. Regenerate when the wgpu-native pin (and with it webgpu.h) changes.
//!
//! Output: `names[Enum][value]` = the WebGPU (JS API) string for string-valued enums (null for the header's
//! Undefined / BindingNotUsed), `ids[Enum][Name]` = numeric value for every enum, and `pointerPhase[name]` = the
//! `input.PointerPhase` value the shim passes to `wgz_web_pointer`.
const std = @import("std");
const c = @import("c");
const input = @import("input");

/// One member of a header enum.
pub const Member = struct { name: []const u8, value: u64 };
/// One header enum with its members (`Force32` sentinels excluded) in declaration order.
pub const Enum = struct { name: []const u8, members: []const Member };

/// Enums that map to WebGPU API strings.
const string_enums = [_][]const u8{
    "AddressMode",        "BlendFactor",        "BlendOperation",   "BufferBindingType",    "CompareFunction",
    "CompositeAlphaMode", "CullMode",           "FeatureName",      "FilterMode",           "FrontFace",
    "IndexFormat",        "LoadOp",             "MipmapFilterMode", "PowerPreference",      "PredefinedColorSpace",
    "PrimitiveTopology",  "SamplerBindingType", "StencilOperation", "StorageTextureAccess", "StoreOp",
    "TextureAspect",      "TextureDimension",   "TextureFormat",    "TextureSampleType",    "TextureViewDimension",
    "VertexFormat",       "VertexStepMode",     "ToneMappingMode",
};

const feature_overrides = [_][2][]const u8{
    .{ "Depth32FloatStencil8", "depth32float-stencil8" },
    .{ "TextureCompressionBCSliced3D", "texture-compression-bc-sliced-3d" },
    .{ "TextureCompressionASTCSliced3D", "texture-compression-astc-sliced-3d" },
    .{ "RG11B10UfloatRenderable", "rg11b10ufloat-renderable" },
    .{ "BGRA8UnormStorage", "bgra8unorm-storage" },
};

/// Why a member could not be converted or an enum is missing.
pub const GenError = error{ UnknownColorSpace, MissingEnum } || std.mem.Allocator.Error || std.Io.Writer.Error;

fn lower(arena: std.mem.Allocator, s: []const u8) ![]u8 {
    return std.ascii.allocLowerString(arena, s);
}

/// `2DArray` -> `2d-array`, `OneMinusSrc` -> `one-minus-src`: digit+`D` lowers, `_` becomes `-`, a dash goes between a
/// lower-case letter or digit and a following capital, then everything lowers.
fn kebab(arena: std.mem.Allocator, name: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var prev: u8 = 0;
    for (name, 0..) |ch0, i| {
        var ch = ch0;
        if (ch == 'D' and i > 0 and std.ascii.isDigit(name[i - 1])) ch = 'd';
        if (ch == '_') ch = '-';
        if (std.ascii.isUpper(ch) and (std.ascii.isLower(prev) or std.ascii.isDigit(prev))) try out.append(arena, '-');
        try out.append(arena, std.ascii.toLower(ch));
        prev = ch; // the dash rule sees the name after the digit-D and underscore substitutions
    }
    return out.items;
}

fn eatOne(s: *[]const u8, options: []const []const u8) ?[]const u8 {
    for (options) |o| if (std.mem.startsWith(u8, s.*, o)) {
        s.* = s.*[o.len..];
        return o;
    };
    return null;
}

fn textureFormat(arena: std.mem.Allocator, name: []const u8) ![]u8 {
    var s = name;
    if (std.mem.startsWith(u8, s, "BC") and s.len > 2 and std.ascii.isDigit(s[2])) bc: {
        const digit = s[2];
        s = s[3..];
        const h = eatOne(&s, &.{"H"}) orelse "";
        const chan = eatOne(&s, &.{ "RGBA", "RGB", "RG", "R" }) orelse break :bc;
        const ty = eatOne(&s, &.{ "Unorm", "Snorm", "Ufloat", "Float" }) orelse break :bc;
        const srgb = eatOne(&s, &.{"Srgb"});
        if (s.len != 0) break :bc;
        return std.fmt.allocPrint(arena, "bc{c}{s}-{s}-{s}{s}", .{ digit, try lower(arena, h), try lower(arena, chan), try lower(arena, ty), if (srgb != null) "-srgb" else "" });
    }
    s = name;
    if (std.mem.startsWith(u8, s, "ETC2")) etc: {
        s = s["ETC2".len..];
        const fmt = eatOne(&s, &.{ "RGB8A1", "RGB8", "RGBA8" }) orelse break :etc;
        if (eatOne(&s, &.{"Unorm"}) == null) break :etc;
        const srgb = eatOne(&s, &.{"Srgb"});
        if (s.len != 0) break :etc;
        return std.fmt.allocPrint(arena, "etc2-{s}unorm{s}", .{ try lower(arena, fmt), if (srgb != null) "-srgb" else "" });
    }
    s = name;
    if (std.mem.startsWith(u8, s, "EAC")) eac: {
        s = s["EAC".len..];
        const fmt = eatOne(&s, &.{ "R11", "RG11" }) orelse break :eac;
        const ty = eatOne(&s, &.{ "Unorm", "Snorm" }) orelse break :eac;
        if (s.len != 0) break :eac;
        return std.fmt.allocPrint(arena, "eac-{s}{s}", .{ try lower(arena, fmt), try lower(arena, ty) });
    }
    s = name;
    if (std.mem.startsWith(u8, s, "ASTC")) astc: {
        s = s["ASTC".len..];
        const x = std.mem.indexOfScalar(u8, s, 'x') orelse break :astc;
        var e = x + 1;
        while (e < s.len and std.ascii.isDigit(s[e])) e += 1;
        const dims = s[0..e];
        if (x == 0 or e == x + 1) break :astc;
        for (dims[0..x]) |d| if (!std.ascii.isDigit(d)) break :astc;
        s = s[e..];
        if (eatOne(&s, &.{"Unorm"}) == null) break :astc;
        const srgb = eatOne(&s, &.{"Srgb"});
        if (s.len != 0) break :astc;
        return std.fmt.allocPrint(arena, "astc-{s}-unorm{s}", .{ dims, if (srgb != null) "-srgb" else "" });
    }
    var low = try lower(arena, name);
    if (std.mem.startsWith(u8, low, "depth") and !std.mem.eql(u8, low, "depth16unorm")) {
        if (std.mem.indexOf(u8, low, "stencil8")) |at| {
            low = try std.mem.concat(arena, u8, &.{ low[0..at], "-", low[at..] });
        }
    }
    if (std.mem.endsWith(u8, low, "srgb")) low = try std.mem.concat(arena, u8, &.{ low[0 .. low.len - 4], "-srgb" });
    return low;
}

/// WebGPU API string for member `member` of enum `enum_name`, or null for `Undefined` / `BindingNotUsed`.
pub fn convert(arena: std.mem.Allocator, enum_name: []const u8, member: []const u8) GenError!?[]const u8 {
    if (std.mem.eql(u8, member, "Undefined") or std.mem.eql(u8, member, "BindingNotUsed")) return null;
    if (std.mem.eql(u8, enum_name, "TextureFormat")) return try textureFormat(arena, member);
    if (std.mem.eql(u8, enum_name, "FeatureName")) {
        for (feature_overrides) |o| if (std.mem.eql(u8, o[0], member)) return o[1];
        return try kebab(arena, member);
    }
    if (std.mem.eql(u8, enum_name, "PredefinedColorSpace")) {
        if (std.mem.eql(u8, member, "SRGB")) return "srgb";
        if (std.mem.eql(u8, member, "DisplayP3")) return "display-p3";
        return error.UnknownColorSpace;
    }
    if (std.mem.eql(u8, enum_name, "ToneMappingMode")) return try lower(arena, member);
    return try kebab(arena, member);
}

/// Writes the complete `wgz_enums.js` text for `enums`; the `ids` table lists the enums sorted by name, ignoring case.
pub fn generate(arena: std.mem.Allocator, w: *std.Io.Writer, enums: []const Enum) GenError!void {
    try w.writeAll("// Generated by `zig build gen-enums` (tools/gen_enums.zig) from the pinned webgpu.h. Do not edit.\n");
    try w.writeAll("/** names[Enum][value] -> WebGPU API string (null for Undefined / BindingNotUsed). */\n");
    try w.writeAll("export const names = {\n");
    for (string_enums) |se| {
        const e = for (enums) |e| {
            if (std.mem.eql(u8, e.name, se)) break e;
        } else return error.MissingEnum;
        var size: u64 = 0;
        for (e.members) |m| size = @max(size, m.value + 1);
        const arr = try arena.alloc(?[]const u8, size);
        @memset(arr, null);
        for (e.members) |m| arr[m.value] = try convert(arena, e.name, m.name);
        try w.print("  {s}: [", .{se});
        for (arr, 0..) |a, i| {
            if (i != 0) try w.writeAll(", ");
            if (a) |s| try w.print("\"{s}\"", .{s}) else try w.writeAll("null");
        }
        try w.writeAll("],\n");
    }
    try w.writeAll("};\n");
    try w.writeAll("/** ids[Enum][Member] -> numeric value, for every enum in the header. */\n");
    try w.writeAll("export const ids = {\n");
    const sorted = try arena.dupe(Enum, enums);
    std.sort.insertion(Enum, sorted, {}, struct {
        fn lt(_: void, a: Enum, b: Enum) bool {
            return std.ascii.lessThanIgnoreCase(a.name, b.name);
        }
    }.lt);
    for (sorted) |e| {
        try w.print("  {s}: {{ ", .{e.name});
        for (e.members, 0..) |m, i| {
            if (i != 0) try w.writeAll(", ");
            try w.print("\"{s}\": {d}", .{ m.name, m.value });
        }
        try w.writeAll(" },\n");
    }
    try w.writeAll("};\n");
}

/// Appends `export const <js_name> = { member: value, ... }` for the Zig enum `E`, so JS passes the numbers Zig decodes.
pub fn writeZigEnum(w: *std.Io.Writer, comptime js_name: []const u8, comptime E: type) std.Io.Writer.Error!void {
    try w.writeAll("/** " ++ js_name ++ ".<member> -> the value of the wgz Zig enum of that name. */\n");
    try w.writeAll("export const " ++ js_name ++ " = { ");
    inline for (comptime std.enums.values(E), 0..) |v, i| {
        if (i != 0) try w.writeAll(", ");
        try w.print("{s}: {d}", .{ @tagName(v), @backingInt(v) });
    }
    try w.writeAll(" };\n");
}

/// The enums of namespace `ns` (a translate-c module): every `enum_WGPU<Name>` typedef, with the `WGPU<Name>_<Member>`
/// constants in declaration order (the translator does not keep header order, so `generate` sorts the enums). `Force32` sentinels are dropped.
fn collect(comptime ns: type) []const Enum {
    @setEvalBranchQuota(2_000_000);
    const decls = @typeInfo(ns).@"struct".decl_names;
    comptime var list: []const Enum = &.{};
    inline for (decls) |d| {
        if (comptime std.mem.startsWith(u8, d, "enum_WGPU")) {
            const ename = d["enum_WGPU".len..];
            const prefix = "WGPU" ++ ename ++ "_";
            comptime var members: []const Member = &.{};
            inline for (decls) |m| {
                if (comptime std.mem.startsWith(u8, m, prefix) and !std.mem.eql(u8, m[prefix.len..], "Force32")) {
                    members = members ++ [_]Member{.{ .name = m[prefix.len..], .value = @field(ns, m) }};
                }
            }
            list = list ++ [_]Enum{.{ .name = ename, .members = members }};
        }
    }
    return list;
}

/// Entry point; see the file doc for usage.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    var out: std.Io.Writer.Allocating = .init(arena);
    try generate(arena, &out.writer, comptime collect(c));
    try writeZigEnum(&out.writer, "pointerPhase", input.PointerPhase);
    try writeZigEnum(&out.writer, "wheelUnit", input.WheelUnit);
    if (argv.len == 3 and std.mem.eql(u8, argv[1], "--check")) {
        const have = std.Io.Dir.cwd().readFileAlloc(io, argv[2], arena, .unlimited) catch "";
        if (std.mem.eql(u8, have, out.written())) return;
        const msg = try std.fmt.allocPrint(arena, "{s} is stale: run `zig build gen-enums`\n", .{argv[2]});
        try std.Io.File.stderr().writeStreamingAll(io, msg);
        std.process.exit(1);
    }
    try std.Io.File.stdout().writeStreamingAll(io, out.written());
}

fn expectConvert(enum_name: []const u8, member: []const u8, want: ?[]const u8) !void {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const got = try convert(ar.allocator(), enum_name, member);
    if (want) |w| try std.testing.expectEqualStrings(w, got.?) else try std.testing.expectEqual(@as(?[]const u8, null), got);
}

test "Undefined and BindingNotUsed convert to null" {
    try expectConvert("CullMode", "Undefined", null);
    try expectConvert("BufferBindingType", "BindingNotUsed", null);
    try expectConvert("TextureFormat", "Undefined", null);
}

test "plain enums are kebab-cased, with digit-D lowered" {
    try expectConvert("AddressMode", "ClampToEdge", "clamp-to-edge");
    try expectConvert("BlendFactor", "OneMinusSrc1Alpha", "one-minus-src1-alpha");
    try expectConvert("TextureViewDimension", "2DArray", "2d-array");
    try expectConvert("TextureDimension", "3D", "3d");
    try expectConvert("VertexFormat", "Unorm8x4", "unorm8x4");
    try expectConvert("VertexFormat", "Float32x2", "float32x2");
    try expectConvert("PrimitiveTopology", "TriangleStrip", "triangle-strip");
}

test "feature names use overrides where kebab-casing is wrong" {
    try expectConvert("FeatureName", "DepthClipControl", "depth-clip-control");
    try expectConvert("FeatureName", "Depth32FloatStencil8", "depth32float-stencil8");
    try expectConvert("FeatureName", "TextureCompressionBCSliced3D", "texture-compression-bc-sliced-3d");
    try expectConvert("FeatureName", "TextureCompressionBC", "texture-compression-bc");
    try expectConvert("FeatureName", "RG11B10UfloatRenderable", "rg11b10ufloat-renderable");
}

test "texture formats map to their WebGPU names" {
    try expectConvert("TextureFormat", "RGBA8Unorm", "rgba8unorm");
    try expectConvert("TextureFormat", "BGRA8UnormSrgb", "bgra8unorm-srgb");
    try expectConvert("TextureFormat", "Depth16Unorm", "depth16unorm");
    try expectConvert("TextureFormat", "Depth24PlusStencil8", "depth24plus-stencil8");
    try expectConvert("TextureFormat", "Depth32FloatStencil8", "depth32float-stencil8");
    try expectConvert("TextureFormat", "Stencil8", "stencil8");
    try expectConvert("TextureFormat", "BC1RGBAUnorm", "bc1-rgba-unorm");
    try expectConvert("TextureFormat", "BC1RGBAUnormSrgb", "bc1-rgba-unorm-srgb");
    try expectConvert("TextureFormat", "BC6HRGBUfloat", "bc6h-rgb-ufloat");
    try expectConvert("TextureFormat", "BC4RSnorm", "bc4-r-snorm");
    try expectConvert("TextureFormat", "BC5RGUnorm", "bc5-rg-unorm");
    try expectConvert("TextureFormat", "ETC2RGB8A1UnormSrgb", "etc2-rgb8a1unorm-srgb");
    try expectConvert("TextureFormat", "ETC2RGBA8Unorm", "etc2-rgba8unorm");
    try expectConvert("TextureFormat", "EACR11Snorm", "eac-r11snorm");
    try expectConvert("TextureFormat", "EACRG11Unorm", "eac-rg11unorm");
    try expectConvert("TextureFormat", "ASTC10x8UnormSrgb", "astc-10x8-unorm-srgb");
    try expectConvert("TextureFormat", "ASTC4x4Unorm", "astc-4x4-unorm");
}

test "colour spaces and tone mapping modes have fixed spellings" {
    try expectConvert("PredefinedColorSpace", "SRGB", "srgb");
    try expectConvert("PredefinedColorSpace", "DisplayP3", "display-p3");
    try expectConvert("ToneMappingMode", "Extended", "extended");
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    try std.testing.expectError(error.UnknownColorSpace, convert(ar.allocator(), "PredefinedColorSpace", "Weird"));
}

test "generate writes a names row per string enum and an ids row per enum" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    var enums: std.ArrayList(Enum) = .empty;
    for (string_enums) |n| try enums.append(ar.allocator(), .{ .name = n, .members = &.{} });
    enums.items[0] = .{ .name = "AddressMode", .members = &.{
        .{ .name = "Undefined", .value = 0 },
        .{ .name = "ClampToEdge", .value = 1 },
        .{ .name = "MirrorRepeat", .value = 3 },
    } };
    try enums.append(ar.allocator(), .{ .name = "Extra", .members = &.{.{ .name = "A", .value = 7 }} });
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try generate(ar.allocator(), &aw.writer, enums.items);
    const text = aw.written();
    try std.testing.expect(std.mem.startsWith(u8, text, "// Generated by"));
    try std.testing.expect(std.mem.indexOf(u8, text, "  AddressMode: [null, \"clamp-to-edge\", null, \"mirror-repeat\"],\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "  AddressMode: { \"Undefined\": 0, \"ClampToEdge\": 1, \"MirrorRepeat\": 3 },\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "  Extra: { \"A\": 7 },\n") != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "};\n"));
}

test "writeZigEnum lists a Zig enum's members with their values" {
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try writeZigEnum(&aw.writer, "pointerPhase", input.PointerPhase);
    try std.testing.expectEqualStrings(
        "/** pointerPhase.<member> -> the value of the wgz Zig enum of that name. */\n" ++
            "export const pointerPhase = { down: 0, move: 1, up: 2, cancel: 3, enter: 4, leave: 5, wheel: 6 };\n",
        aw.written(),
    );
}

test "ids list the enums sorted by name regardless of the translator's order" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    var enums: std.ArrayList(Enum) = .empty;
    for (string_enums) |n| try enums.append(ar.allocator(), .{ .name = n, .members = &.{} });
    try enums.append(ar.allocator(), .{ .name = "SType", .members = &.{} });
    try enums.append(ar.allocator(), .{ .name = "StoreOp", .members = &.{} });
    try enums.append(ar.allocator(), .{ .name = "Status", .members = &.{} });
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try generate(ar.allocator(), &aw.writer, enums.items);
    const text = aw.written();
    const ids = std.mem.indexOf(u8, text, "export const ids").?;
    const status = std.mem.indexOfPos(u8, text, ids, "  Status:").?;
    const store = std.mem.indexOfPos(u8, text, ids, "  StoreOp:").?;
    const stype = std.mem.indexOfPos(u8, text, ids, "  SType:").?;
    try std.testing.expect(status < store and store < stype);
}

test "generate fails when a string enum is absent from the header" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expectError(error.MissingEnum, generate(ar.allocator(), &aw.writer, &.{}));
}

test "the translated header yields the enums the shim needs" {
    const enums = comptime collect(c);
    var found: usize = 0;
    for (enums) |e| {
        for (string_enums) |se| if (std.mem.eql(u8, e.name, se)) {
            found += 1;
        };
        for (e.members) |m| try std.testing.expect(!std.mem.eql(u8, m.name, "Force32"));
    }
    try std.testing.expectEqual(string_enums.len, found);
}
