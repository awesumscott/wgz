//! D3D12's formats (`docs/design/d3d12-backend.md`, "Formats"): per WebGPU format the DXGI format its views read it as (`native`:
//! the depth-stencil view's for a depth format), the format its resource is made in (typeless for a depth format, whose shader
//! views read it as a colour format), its planes and the format a copy of each names, and what a device offers of it, read with
//! `CheckFeatureSupport(FORMAT_SUPPORT)`. `depth24plus` is `D32_FLOAT`; `depth24plus-stencil8` and `stencil8` are
//! `D24_UNORM_S8_UINT`, whose stencil is plane 1. Pure but for `formatsOf`'s query.
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const format = @import("../format.zig");

const dc = d3d.c;

/// A DXGI format as the port computes with them.
pub const Dxgi = dc.DXGI_FORMAT;

/// How a WebGPU format is made on D3D12.
const Row = struct { wgpu: c.WGPUTextureFormat, view: Dxgi };

fn row(wgpu: c.WGPUTextureFormat, v: c_int) Row {
    return .{ .wgpu = wgpu, .view = @intCast(v) };
}

/// The DXGI format of each WebGPU format the port names.
const rows = [_]Row{
    row(c.WGPUTextureFormat_R8Unorm, dc.DXGI_FORMAT_R8_UNORM),
    row(c.WGPUTextureFormat_R8Snorm, dc.DXGI_FORMAT_R8_SNORM),
    row(c.WGPUTextureFormat_R8Uint, dc.DXGI_FORMAT_R8_UINT),
    row(c.WGPUTextureFormat_R8Sint, dc.DXGI_FORMAT_R8_SINT),
    row(c.WGPUTextureFormat_R16Unorm, dc.DXGI_FORMAT_R16_UNORM),
    row(c.WGPUTextureFormat_R16Snorm, dc.DXGI_FORMAT_R16_SNORM),
    row(c.WGPUTextureFormat_R16Uint, dc.DXGI_FORMAT_R16_UINT),
    row(c.WGPUTextureFormat_R16Sint, dc.DXGI_FORMAT_R16_SINT),
    row(c.WGPUTextureFormat_R16Float, dc.DXGI_FORMAT_R16_FLOAT),
    row(c.WGPUTextureFormat_RG8Unorm, dc.DXGI_FORMAT_R8G8_UNORM),
    row(c.WGPUTextureFormat_RG8Snorm, dc.DXGI_FORMAT_R8G8_SNORM),
    row(c.WGPUTextureFormat_RG8Uint, dc.DXGI_FORMAT_R8G8_UINT),
    row(c.WGPUTextureFormat_RG8Sint, dc.DXGI_FORMAT_R8G8_SINT),
    row(c.WGPUTextureFormat_R32Float, dc.DXGI_FORMAT_R32_FLOAT),
    row(c.WGPUTextureFormat_R32Uint, dc.DXGI_FORMAT_R32_UINT),
    row(c.WGPUTextureFormat_R32Sint, dc.DXGI_FORMAT_R32_SINT),
    row(c.WGPUTextureFormat_RG16Unorm, dc.DXGI_FORMAT_R16G16_UNORM),
    row(c.WGPUTextureFormat_RG16Snorm, dc.DXGI_FORMAT_R16G16_SNORM),
    row(c.WGPUTextureFormat_RG16Uint, dc.DXGI_FORMAT_R16G16_UINT),
    row(c.WGPUTextureFormat_RG16Sint, dc.DXGI_FORMAT_R16G16_SINT),
    row(c.WGPUTextureFormat_RG16Float, dc.DXGI_FORMAT_R16G16_FLOAT),
    row(c.WGPUTextureFormat_RGBA8Unorm, dc.DXGI_FORMAT_R8G8B8A8_UNORM),
    row(c.WGPUTextureFormat_RGBA8UnormSrgb, dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB),
    row(c.WGPUTextureFormat_RGBA8Snorm, dc.DXGI_FORMAT_R8G8B8A8_SNORM),
    row(c.WGPUTextureFormat_RGBA8Uint, dc.DXGI_FORMAT_R8G8B8A8_UINT),
    row(c.WGPUTextureFormat_RGBA8Sint, dc.DXGI_FORMAT_R8G8B8A8_SINT),
    row(c.WGPUTextureFormat_BGRA8Unorm, dc.DXGI_FORMAT_B8G8R8A8_UNORM),
    row(c.WGPUTextureFormat_BGRA8UnormSrgb, dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB),
    row(c.WGPUTextureFormat_RGB10A2Uint, dc.DXGI_FORMAT_R10G10B10A2_UINT),
    row(c.WGPUTextureFormat_RGB10A2Unorm, dc.DXGI_FORMAT_R10G10B10A2_UNORM),
    row(c.WGPUTextureFormat_RG11B10Ufloat, dc.DXGI_FORMAT_R11G11B10_FLOAT),
    row(c.WGPUTextureFormat_RG32Float, dc.DXGI_FORMAT_R32G32_FLOAT),
    row(c.WGPUTextureFormat_RGBA16Unorm, dc.DXGI_FORMAT_R16G16B16A16_UNORM),
    row(c.WGPUTextureFormat_RGBA16Snorm, dc.DXGI_FORMAT_R16G16B16A16_SNORM),
    row(c.WGPUTextureFormat_RGBA16Uint, dc.DXGI_FORMAT_R16G16B16A16_UINT),
    row(c.WGPUTextureFormat_RGBA16Sint, dc.DXGI_FORMAT_R16G16B16A16_SINT),
    row(c.WGPUTextureFormat_RGBA16Float, dc.DXGI_FORMAT_R16G16B16A16_FLOAT),
    row(c.WGPUTextureFormat_RGBA32Uint, dc.DXGI_FORMAT_R32G32B32A32_UINT),
    row(c.WGPUTextureFormat_RGBA32Sint, dc.DXGI_FORMAT_R32G32B32A32_SINT),
    row(c.WGPUTextureFormat_RGBA32Float, dc.DXGI_FORMAT_R32G32B32A32_FLOAT),
    row(c.WGPUTextureFormat_Depth16Unorm, dc.DXGI_FORMAT_D16_UNORM),
    row(c.WGPUTextureFormat_Stencil8, dc.DXGI_FORMAT_D24_UNORM_S8_UINT),
    row(c.WGPUTextureFormat_Depth24Plus, dc.DXGI_FORMAT_D32_FLOAT),
    row(c.WGPUTextureFormat_Depth24PlusStencil8, dc.DXGI_FORMAT_D24_UNORM_S8_UINT),
    row(c.WGPUTextureFormat_Depth32Float, dc.DXGI_FORMAT_D32_FLOAT),
    row(c.WGPUTextureFormat_Depth32FloatStencil8, dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT),
};

fn d(comptime v: c_int) Dxgi {
    return @intCast(v);
}

/// The DXGI format views of `wgpu` read it as: a render-target or shader view's for a colour format, the depth-stencil view's for a
/// depth format. Null for a format the port does not know.
pub fn view(wgpu: c.WGPUTextureFormat) ?Dxgi {
    for (rows) |r| if (r.wgpu == wgpu) return r.view;
    return null;
}

/// The format a texture whose views read it as `v` (`view`) is made in: the typeless one of a depth format, which its depth-stencil
/// and shader views read differently; a colour format as it is.
pub fn resource(v: Dxgi) Dxgi {
    return switch (v) {
        d(dc.DXGI_FORMAT_D16_UNORM) => d(dc.DXGI_FORMAT_R16_TYPELESS),
        d(dc.DXGI_FORMAT_D32_FLOAT) => d(dc.DXGI_FORMAT_R32_TYPELESS),
        d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT) => d(dc.DXGI_FORMAT_R24G8_TYPELESS),
        d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT) => d(dc.DXGI_FORMAT_R32G8X24_TYPELESS),
        else => v,
    };
}

/// Whether `v` is a depth-stencil view's format.
pub fn isDepth(v: Dxgi) bool {
    return resource(v) != v;
}

/// How many planes a texture viewed as `v` has: two for depth and stencil together, else one.
pub fn planes(v: Dxgi) u32 {
    return switch (v) {
        d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT), d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT) => 2,
        else => 1,
    };
}

/// The plane an aspect of a texture of WebGPU format `s` is: the stencil of a two-plane format is plane 1 (`stencil8`'s only
/// aspect included), everything else plane 0.
pub fn planeOf(s: *const format.Spec, aspect: format.Aspect) u32 {
    const v = view(s.format).?;
    if (planes(v) == 1) return 0;
    return switch (aspect) {
        .stencil => 1,
        .depth => 0,
        .all => if (s.aspects.depth) 0 else 1,
    };
}

/// The format a copy of plane `plane` of a texture viewed as `v` names in a buffer's footprint: the resource's own for a colour
/// format, the plane's for a depth one (its depth's 16 or 32 bits, its stencil's 8).
pub fn copyFormat(v: Dxgi, plane: u32) Dxgi {
    if (plane == 1) return d(dc.DXGI_FORMAT_R8_TYPELESS);
    return switch (v) {
        d(dc.DXGI_FORMAT_D16_UNORM) => d(dc.DXGI_FORMAT_R16_TYPELESS),
        d(dc.DXGI_FORMAT_D32_FLOAT), d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT), d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT) => d(dc.DXGI_FORMAT_R32_TYPELESS),
        else => v,
    };
}

/// The format a shader view of `aspect` of a texture viewed as `v` reads: the colour format of a depth plane, the stencil plane's
/// integer format, a colour format as it is.
pub fn shaderFormat(v: Dxgi, aspect: format.Aspect) Dxgi {
    const stencil = aspect == .stencil;
    return switch (v) {
        d(dc.DXGI_FORMAT_D16_UNORM) => d(dc.DXGI_FORMAT_R16_UNORM),
        d(dc.DXGI_FORMAT_D32_FLOAT) => d(dc.DXGI_FORMAT_R32_FLOAT),
        d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT) => if (stencil) d(dc.DXGI_FORMAT_X24_TYPELESS_G8_UINT) else d(dc.DXGI_FORMAT_R24_UNORM_X8_TYPELESS),
        d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT) => if (stencil) d(dc.DXGI_FORMAT_X32_TYPELESS_G8X24_UINT) else d(dc.DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS),
        else => v,
    };
}

// ---------------------------------------------------------------- what a device offers

/// What `CheckFeatureSupport(FORMAT_SUPPORT)` answers for one format.
pub const Support = struct { s1: u32 = 0, s2: u32 = 0 };

fn has(bits: u32, comptime flag: c_int) bool {
    return bits & @as(u32, @intCast(flag)) != 0;
}

/// The capabilities of WebGPU format `s`, from what the device supports of its view format (`main`, the depth-stencil view's for a
/// depth format) and of the format its shaders read (`shader`, the same for a colour format).
pub fn capsOf(s: *const format.Spec, main: Support, shader: Support) format.Caps {
    var caps: format.Caps = .empty;
    if (has(shader.s1, dc.D3D12_FORMAT_SUPPORT1_SHADER_LOAD)) caps.insert(.sampled);
    if (has(shader.s1, dc.D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE)) caps.insert(.filter_linear);
    if (has(shader.s1, dc.D3D12_FORMAT_SUPPORT1_MULTISAMPLE_LOAD)) caps.insert(.four_samples_sampled);
    if (s.isDepthStencil()) {
        if (has(main.s1, dc.D3D12_FORMAT_SUPPORT1_DEPTH_STENCIL)) caps.insert(.depth_stencil_attachment);
    } else {
        if (has(main.s1, dc.D3D12_FORMAT_SUPPORT1_RENDER_TARGET)) caps.insert(.color_attachment);
        if (has(main.s1, dc.D3D12_FORMAT_SUPPORT1_BLENDABLE)) caps.insert(.blend);
        if (has(main.s1, dc.D3D12_FORMAT_SUPPORT1_MULTISAMPLE_RESOLVE) and format.resolvable(s)) caps.insert(.resolve);
        const uav = has(main.s1, dc.D3D12_FORMAT_SUPPORT1_TYPED_UNORDERED_ACCESS_VIEW) and has(main.s2, dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_STORE);
        if (uav) caps.insert(.storage_write);
        if (uav and has(main.s2, dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_LOAD)) caps.insert(.storage_read_write);
    }
    if (has(main.s1, dc.D3D12_FORMAT_SUPPORT1_MULTISAMPLE_RENDERTARGET)) caps.insert(.four_samples);
    return caps;
}

/// What a device offers of each format, asking `query.support(dxgi)` (null: the device does not know the format). A format is
/// offered when its view format makes 2D textures.
pub fn formatsOf(query: anytype) format.Formats {
    var out: format.Formats = .none;
    for (&format.table, &out.entries) |*s, *e| {
        const v = view(s.format) orelse continue;
        const main = query.support(v) orelse continue;
        if (!has(main.s1, dc.D3D12_FORMAT_SUPPORT1_TEXTURE2D)) continue;
        const shader: Support = if (isDepth(v)) query.support(shaderFormat(v, if (s.aspects.depth) .depth else .stencil)) orelse .{} else main;
        e.* = .{ .native = v, .caps = capsOf(s, main, shader) };
    }
    return out;
}

// ---------------------------------------------------------------- tests

const t = std.testing;

test "every format of the table has a DXGI format, and only depth formats are made typeless" {
    for (format.table) |s| {
        const v = view(s.format).?;
        try t.expectEqual(s.isDepthStencil(), isDepth(v));
        try t.expectEqual(s.aspects.depth and s.aspects.stencil or s.format == c.WGPUTextureFormat_Stencil8, planes(v) == 2);
    }
    try t.expect(view(c.WGPUTextureFormat_Undefined) == null);
    try t.expectEqual(d(dc.DXGI_FORMAT_R32_TYPELESS), resource(view(c.WGPUTextureFormat_Depth24Plus).?));
    try t.expectEqual(d(dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB), resource(view(c.WGPUTextureFormat_RGBA8UnormSrgb).?));
    try t.expectEqual(d(dc.DXGI_FORMAT_R24G8_TYPELESS), resource(d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT)));
    try t.expectEqual(d(dc.DXGI_FORMAT_R32G8X24_TYPELESS), resource(d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT)));
    try t.expectEqual(d(dc.DXGI_FORMAT_R16_TYPELESS), resource(d(dc.DXGI_FORMAT_D16_UNORM)));
}

test "the stencil is plane 1 of a two-plane format, and each plane's copies name its own format" {
    const ds = format.spec(c.WGPUTextureFormat_Depth24PlusStencil8).?;
    try t.expectEqual(@as(u32, 1), planeOf(ds, .stencil));
    try t.expectEqual(@as(u32, 0), planeOf(ds, .depth));
    try t.expectEqual(@as(u32, 0), planeOf(ds, .all));
    try t.expectEqual(@as(u32, 1), planeOf(format.spec(c.WGPUTextureFormat_Stencil8).?, .all));
    try t.expectEqual(@as(u32, 0), planeOf(format.spec(c.WGPUTextureFormat_Depth32Float).?, .all));
    try t.expectEqual(@as(u32, 0), planeOf(format.spec(c.WGPUTextureFormat_RGBA8Unorm).?, .all));
    try t.expectEqual(d(dc.DXGI_FORMAT_R8_TYPELESS), copyFormat(d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT), 1));
    try t.expectEqual(d(dc.DXGI_FORMAT_R32_TYPELESS), copyFormat(d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT), 0));
    try t.expectEqual(d(dc.DXGI_FORMAT_R32_TYPELESS), copyFormat(d(dc.DXGI_FORMAT_D32_FLOAT), 0));
    try t.expectEqual(d(dc.DXGI_FORMAT_R16_TYPELESS), copyFormat(d(dc.DXGI_FORMAT_D16_UNORM), 0));
    try t.expectEqual(d(dc.DXGI_FORMAT_R16G16_FLOAT), copyFormat(d(dc.DXGI_FORMAT_R16G16_FLOAT), 0));
}

test "a shader reads a depth plane as a colour format and the stencil plane as an integer one" {
    try t.expectEqual(d(dc.DXGI_FORMAT_R16_UNORM), shaderFormat(d(dc.DXGI_FORMAT_D16_UNORM), .depth));
    try t.expectEqual(d(dc.DXGI_FORMAT_R32_FLOAT), shaderFormat(d(dc.DXGI_FORMAT_D32_FLOAT), .all));
    try t.expectEqual(d(dc.DXGI_FORMAT_R24_UNORM_X8_TYPELESS), shaderFormat(d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT), .depth));
    try t.expectEqual(d(dc.DXGI_FORMAT_X24_TYPELESS_G8_UINT), shaderFormat(d(dc.DXGI_FORMAT_D24_UNORM_S8_UINT), .stencil));
    try t.expectEqual(d(dc.DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS), shaderFormat(d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT), .depth));
    try t.expectEqual(d(dc.DXGI_FORMAT_X32_TYPELESS_G8X24_UINT), shaderFormat(d(dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT), .stencil));
    try t.expectEqual(d(dc.DXGI_FORMAT_R8_UNORM), shaderFormat(d(dc.DXGI_FORMAT_R8_UNORM), .all));
}

/// A device that supports every bit of every format but `missing`, and has no `R16_UNORM`.
const Everything = struct {
    missing: u32 = 0,

    fn support(self: Everything, v: Dxgi) ?Support {
        if (v == d(dc.DXGI_FORMAT_R16_UNORM)) return null;
        return .{ .s1 = ~self.missing, .s2 = ~@as(u32, 0) };
    }
};

test "a format's capabilities are its view format's support, a depth format's sampling its shader format's" {
    const all = formatsOf(Everything{});
    const rgba = format.resolve(c.WGPUTextureFormat_RGBA8Unorm, &all).?;
    try t.expectEqual(d(dc.DXGI_FORMAT_R8G8B8A8_UNORM), rgba.native);
    try t.expect(rgba.caps.supersetOf(.initMany(&.{ .sampled, .filter_linear, .color_attachment, .blend, .four_samples, .four_samples_sampled, .resolve, .storage_write, .storage_read_write })));
    try t.expect(!rgba.caps.contains(.depth_stencil_attachment));
    const depth = format.resolve(c.WGPUTextureFormat_Depth24Plus, &all).?;
    try t.expectEqual(d(dc.DXGI_FORMAT_D32_FLOAT), depth.native);
    try t.expect(depth.caps.contains(.depth_stencil_attachment) and depth.caps.contains(.sampled));
    try t.expect(!depth.caps.contains(.color_attachment) and !depth.caps.contains(.storage_write));
    // R16_UNORM unknown: r16unorm is not offered, and depth16unorm cannot be sampled.
    try t.expect(format.resolve(c.WGPUTextureFormat_R16Unorm, &all) == null);
    const d16 = format.resolve(c.WGPUTextureFormat_Depth16Unorm, &all).?;
    try t.expect(!d16.caps.contains(.sampled));
    // An integer format resolves no samples; one without 2D textures is not offered.
    try t.expect(!format.resolve(c.WGPUTextureFormat_R32Uint, &all).?.caps.contains(.resolve));
    const no_2d = formatsOf(Everything{ .missing = @intCast(dc.D3D12_FORMAT_SUPPORT1_TEXTURE2D) });
    try t.expect(format.resolve(c.WGPUTextureFormat_RGBA8Unorm, &no_2d) == null);
    const no_uav_load = capsOf(format.spec(c.WGPUTextureFormat_R32Float).?, .{ .s1 = @intCast(dc.D3D12_FORMAT_SUPPORT1_TYPED_UNORDERED_ACCESS_VIEW), .s2 = @intCast(dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_STORE) }, .{});
    try t.expect(no_uav_load.contains(.storage_write) and !no_uav_load.contains(.storage_read_write));
}
