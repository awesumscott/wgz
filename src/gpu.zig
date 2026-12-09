//! Thin idiomatic Zig API over `webgpu.h` (WGSL only).
//!
//! Conventions:
//! - Handle types (`Buffer`, `Texture`, ...) are small copyable values wrapping the C handle.
//!   Ownership is explicit: whoever created a handle calls `deinit()` (drops one reference).
//! - Enums and flag sets take their values from the translated header, so they cannot drift from
//!   the pinned wgpu-native revision. Descriptor array elements (`BindGroupLayoutEntry`, ...) are
//!   `extern` structs whose layout is asserted equal to the C ones, so slices pass straight through
//!   with no allocation.
//! - Everything funnels through `c.wgpu*` calls, so the same code runs against the native
//!   library and against the JS shim's imports on wasm32. Functions that need wgpu-native
//!   extensions (`poll`, blocking helpers) exist on native targets only.
const std = @import("std");
const builtin = @import("builtin");
pub const c = @import("c");

/// Test-only creation failure injection (inert outside test builds).
pub const fault = @import("fault");

const options = @import("wgz_options");

const shader_abi = @import("shader_abi");

/// What implements `webgpu.h`: on native targets the build's `-Dgpu-impl` (`port` or `wgpu_native`; unset, the port on Windows and
/// Linux and wgpu-native on Android), on the web `browser`.
pub const Impl = @TypeOf(options.gpu_impl);

/// What implements `webgpu.h` in this build.
pub const impl: Impl = options.gpu_impl;

/// The port, for its entry points beyond webgpu.h (`src/port/ext.zig`); only a port build has it.
const wgz_port = if (impl == .port) @import("wgz_port") else struct {};

/// Whether this build reports validation errors: true on wgpu-native and the web, the build's `-Dport-validation` on the port.
/// Tests that assert a validation error skip when it is false.
pub const validates: bool = impl != .port or options.port_validation;

/// True when compiling for the browser (calls resolve to wasm imports).
pub const is_wasm = builtin.target.cpu.arch == .wasm32;

/// Errors surfaced by the thin API.
pub const Error = error{
    /// No adapter matched the request.
    NoAdapter,
    /// The device request failed.
    NoDevice,
    /// The implementation returned a null object.
    CreateFailed,
    /// Buffer mapping failed.
    MapFailed,
    /// A blocking helper gave up waiting.
    Timeout,
    /// A shader module requires a feature the device was not created with, or one this build cannot have
    /// (`ShaderCode.unavailable`).
    MissingFeature,
};

// Spec-fixed sentinels. Defined here because the header's UINT*_MAX macros do not translate
// on wasm32-freestanding (no libc stdint).
const strlen_marker = std.math.maxInt(usize);
const undefined_u32 = std.math.maxInt(u32);
const query_index_undefined = std.math.maxInt(u32);

/// Unwraps a freshly created handle (null becomes `CreateFailed`) and counts it for `fault.live`.
fn made(h: anytype) Error!@typeInfo(@TypeOf(h)).optional.child {
    const p = h orelse return error.CreateFailed;
    fault.made();
    return p;
}

fn NonNull(comptime T: type) type {
    return @typeInfo(T).optional.child;
}

fn sv(s: ?[]const u8) c.WGPUStringView {
    if (s) |x| return .{ .data = x.ptr, .length = x.len };
    return .{ .data = null, .length = strlen_marker };
}

fn svSlice(v: c.WGPUStringView) []const u8 {
    if (v.data == null) return "";
    if (v.length == strlen_marker) return std.mem.span(@as([*:0]const u8, @ptrCast(v.data)));
    return v.data[0..v.length];
}

fn flag(b: bool) c.WGPUBool {
    return @intFromBool(b);
}

// ---------------------------------------------------------------- enums

/// Texture formats (subset commonly used; non-exhaustive so any `webgpu.h` value round-trips).
pub const TextureFormat = enum(u32) {
    default = c.WGPUTextureFormat_Undefined,
    r8_unorm = c.WGPUTextureFormat_R8Unorm,
    r8_snorm = c.WGPUTextureFormat_R8Snorm,
    r8_uint = c.WGPUTextureFormat_R8Uint,
    r8_sint = c.WGPUTextureFormat_R8Sint,
    r16_unorm = c.WGPUTextureFormat_R16Unorm,
    r16_snorm = c.WGPUTextureFormat_R16Snorm,
    r16_uint = c.WGPUTextureFormat_R16Uint,
    r16_sint = c.WGPUTextureFormat_R16Sint,
    r16_float = c.WGPUTextureFormat_R16Float,
    rg8_unorm = c.WGPUTextureFormat_RG8Unorm,
    rg8_snorm = c.WGPUTextureFormat_RG8Snorm,
    rg8_uint = c.WGPUTextureFormat_RG8Uint,
    rg8_sint = c.WGPUTextureFormat_RG8Sint,
    r32_float = c.WGPUTextureFormat_R32Float,
    r32_uint = c.WGPUTextureFormat_R32Uint,
    r32_sint = c.WGPUTextureFormat_R32Sint,
    rg16_unorm = c.WGPUTextureFormat_RG16Unorm,
    rg16_snorm = c.WGPUTextureFormat_RG16Snorm,
    rg16_uint = c.WGPUTextureFormat_RG16Uint,
    rg16_sint = c.WGPUTextureFormat_RG16Sint,
    rg16_float = c.WGPUTextureFormat_RG16Float,
    rgba8_unorm = c.WGPUTextureFormat_RGBA8Unorm,
    rgba8_unorm_srgb = c.WGPUTextureFormat_RGBA8UnormSrgb,
    rgba8_snorm = c.WGPUTextureFormat_RGBA8Snorm,
    rgba8_uint = c.WGPUTextureFormat_RGBA8Uint,
    rgba8_sint = c.WGPUTextureFormat_RGBA8Sint,
    rgb10_a2_uint = c.WGPUTextureFormat_RGB10A2Uint,
    rgb10_a2_unorm = c.WGPUTextureFormat_RGB10A2Unorm,
    rg11_b10_ufloat = c.WGPUTextureFormat_RG11B10Ufloat,
    bgra8_unorm = c.WGPUTextureFormat_BGRA8Unorm,
    bgra8_unorm_srgb = c.WGPUTextureFormat_BGRA8UnormSrgb,
    rg32_float = c.WGPUTextureFormat_RG32Float,
    rgba16_unorm = c.WGPUTextureFormat_RGBA16Unorm,
    rgba16_snorm = c.WGPUTextureFormat_RGBA16Snorm,
    rgba16_uint = c.WGPUTextureFormat_RGBA16Uint,
    rgba16_sint = c.WGPUTextureFormat_RGBA16Sint,
    rgba16_float = c.WGPUTextureFormat_RGBA16Float,
    rgba32_uint = c.WGPUTextureFormat_RGBA32Uint,
    rgba32_sint = c.WGPUTextureFormat_RGBA32Sint,
    rgba32_float = c.WGPUTextureFormat_RGBA32Float,
    depth16_unorm = c.WGPUTextureFormat_Depth16Unorm,
    stencil8 = c.WGPUTextureFormat_Stencil8,
    depth24_plus = c.WGPUTextureFormat_Depth24Plus,
    depth24_plus_stencil8 = c.WGPUTextureFormat_Depth24PlusStencil8,
    depth32_float = c.WGPUTextureFormat_Depth32Float,
    depth32_float_stencil8 = c.WGPUTextureFormat_Depth32FloatStencil8,
    _,

    /// Bytes per texel for uncompressed color formats wgz knows; null otherwise.
    pub fn texelSize(self: TextureFormat) ?u32 {
        return switch (self) {
            .r8_unorm, .r8_snorm, .r8_uint, .r8_sint => 1,
            .r16_unorm, .r16_snorm, .r16_uint, .r16_sint, .r16_float, .rg8_unorm, .rg8_snorm, .rg8_uint, .rg8_sint => 2,
            .r32_float, .r32_uint, .r32_sint, .rg16_unorm, .rg16_snorm, .rg16_uint, .rg16_sint, .rg16_float => 4,
            .rgba8_unorm, .rgba8_unorm_srgb, .rgba8_snorm, .rgba8_uint, .rgba8_sint, .rgb10_a2_uint, .rgb10_a2_unorm, .rg11_b10_ufloat => 4,
            .bgra8_unorm, .bgra8_unorm_srgb, .depth32_float => 4,
            .rg32_float, .rgba16_unorm, .rgba16_snorm, .rgba16_uint, .rgba16_sint, .rgba16_float => 8,
            .rgba32_uint, .rgba32_sint, .rgba32_float => 16,
            else => null,
        };
    }
};

/// A device feature: webgpu.h's `WGPUFeatureName`s and wgz's own, each with a tier (docs/design/native-features.md). Ask for one in
/// `DeviceOptions` and branch on `Device.hasFeature`; `possible()` says whether this build can ever have it.
pub const Feature = shader_abi.Feature;

/// A set of features, as `Adapter.features` and `Device.features` return.
pub const FeatureSet = shader_abi.FeatureSet;

pub const TextureDimension = enum(u32) { @"1d" = c.WGPUTextureDimension_1D, @"2d" = c.WGPUTextureDimension_2D, @"3d" = c.WGPUTextureDimension_3D };
pub const TextureViewDimension = enum(u32) {
    default = c.WGPUTextureViewDimension_Undefined,
    @"1d" = c.WGPUTextureViewDimension_1D,
    @"2d" = c.WGPUTextureViewDimension_2D,
    @"2d_array" = c.WGPUTextureViewDimension_2DArray,
    cube = c.WGPUTextureViewDimension_Cube,
    cube_array = c.WGPUTextureViewDimension_CubeArray,
    @"3d" = c.WGPUTextureViewDimension_3D,
};
pub const TextureAspect = enum(u32) { default = c.WGPUTextureAspect_Undefined, all = c.WGPUTextureAspect_All, stencil_only = c.WGPUTextureAspect_StencilOnly, depth_only = c.WGPUTextureAspect_DepthOnly };
pub const TextureSampleType = enum(u32) {
    not_used = c.WGPUTextureSampleType_BindingNotUsed,
    default = c.WGPUTextureSampleType_Undefined,
    float = c.WGPUTextureSampleType_Float,
    unfilterable_float = c.WGPUTextureSampleType_UnfilterableFloat,
    depth = c.WGPUTextureSampleType_Depth,
    sint = c.WGPUTextureSampleType_Sint,
    uint = c.WGPUTextureSampleType_Uint,
};
pub const StorageTextureAccess = enum(u32) {
    not_used = c.WGPUStorageTextureAccess_BindingNotUsed,
    default = c.WGPUStorageTextureAccess_Undefined,
    write_only = c.WGPUStorageTextureAccess_WriteOnly,
    read_only = c.WGPUStorageTextureAccess_ReadOnly,
    read_write = c.WGPUStorageTextureAccess_ReadWrite,
};
pub const BufferBindingType = enum(u32) {
    not_used = c.WGPUBufferBindingType_BindingNotUsed,
    default = c.WGPUBufferBindingType_Undefined,
    uniform = c.WGPUBufferBindingType_Uniform,
    storage = c.WGPUBufferBindingType_Storage,
    read_only_storage = c.WGPUBufferBindingType_ReadOnlyStorage,
};
pub const SamplerBindingType = enum(u32) {
    not_used = c.WGPUSamplerBindingType_BindingNotUsed,
    default = c.WGPUSamplerBindingType_Undefined,
    filtering = c.WGPUSamplerBindingType_Filtering,
    non_filtering = c.WGPUSamplerBindingType_NonFiltering,
    comparison = c.WGPUSamplerBindingType_Comparison,
};
pub const VertexFormat = enum(u32) {
    uint8x2 = c.WGPUVertexFormat_Uint8x2,
    uint8x4 = c.WGPUVertexFormat_Uint8x4,
    unorm8x4 = c.WGPUVertexFormat_Unorm8x4,
    uint16x2 = c.WGPUVertexFormat_Uint16x2,
    float16x2 = c.WGPUVertexFormat_Float16x2,
    float32 = c.WGPUVertexFormat_Float32,
    float32x2 = c.WGPUVertexFormat_Float32x2,
    float32x3 = c.WGPUVertexFormat_Float32x3,
    float32x4 = c.WGPUVertexFormat_Float32x4,
    uint32 = c.WGPUVertexFormat_Uint32,
    uint32x2 = c.WGPUVertexFormat_Uint32x2,
    sint32 = c.WGPUVertexFormat_Sint32,
    _,
};
pub const VertexStepMode = enum(u32) { default = c.WGPUVertexStepMode_Undefined, vertex = c.WGPUVertexStepMode_Vertex, instance = c.WGPUVertexStepMode_Instance };
pub const PrimitiveTopology = enum(u32) {
    default = c.WGPUPrimitiveTopology_Undefined,
    point_list = c.WGPUPrimitiveTopology_PointList,
    line_list = c.WGPUPrimitiveTopology_LineList,
    line_strip = c.WGPUPrimitiveTopology_LineStrip,
    triangle_list = c.WGPUPrimitiveTopology_TriangleList,
    triangle_strip = c.WGPUPrimitiveTopology_TriangleStrip,
};
pub const CullMode = enum(u32) { default = c.WGPUCullMode_Undefined, none = c.WGPUCullMode_None, front = c.WGPUCullMode_Front, back = c.WGPUCullMode_Back };
pub const FrontFace = enum(u32) { default = c.WGPUFrontFace_Undefined, ccw = c.WGPUFrontFace_CCW, cw = c.WGPUFrontFace_CW };
pub const IndexFormat = enum(u32) { default = c.WGPUIndexFormat_Undefined, uint16 = c.WGPUIndexFormat_Uint16, uint32 = c.WGPUIndexFormat_Uint32 };
pub const LoadOp = enum(u32) { default = c.WGPULoadOp_Undefined, load = c.WGPULoadOp_Load, clear = c.WGPULoadOp_Clear };
pub const StoreOp = enum(u32) { default = c.WGPUStoreOp_Undefined, store = c.WGPUStoreOp_Store, discard = c.WGPUStoreOp_Discard };
pub const BlendOperation = enum(u32) { default = c.WGPUBlendOperation_Undefined, add = c.WGPUBlendOperation_Add, subtract = c.WGPUBlendOperation_Subtract, reverse_subtract = c.WGPUBlendOperation_ReverseSubtract, min = c.WGPUBlendOperation_Min, max = c.WGPUBlendOperation_Max };
pub const BlendFactor = enum(u32) {
    default = c.WGPUBlendFactor_Undefined,
    zero = c.WGPUBlendFactor_Zero,
    one = c.WGPUBlendFactor_One,
    src = c.WGPUBlendFactor_Src,
    one_minus_src = c.WGPUBlendFactor_OneMinusSrc,
    src_alpha = c.WGPUBlendFactor_SrcAlpha,
    one_minus_src_alpha = c.WGPUBlendFactor_OneMinusSrcAlpha,
    dst = c.WGPUBlendFactor_Dst,
    one_minus_dst = c.WGPUBlendFactor_OneMinusDst,
    dst_alpha = c.WGPUBlendFactor_DstAlpha,
    one_minus_dst_alpha = c.WGPUBlendFactor_OneMinusDstAlpha,
    /// The fragment shader's second source (`@blend_src(1)`), as the `src1` factors below; needs `dual_source_blending`.
    src1 = c.WGPUBlendFactor_Src1,
    one_minus_src1 = c.WGPUBlendFactor_OneMinusSrc1,
    src1_alpha = c.WGPUBlendFactor_Src1Alpha,
    one_minus_src1_alpha = c.WGPUBlendFactor_OneMinusSrc1Alpha,
};
pub const CompareFunction = enum(u32) {
    default = c.WGPUCompareFunction_Undefined,
    never = c.WGPUCompareFunction_Never,
    less = c.WGPUCompareFunction_Less,
    equal = c.WGPUCompareFunction_Equal,
    less_equal = c.WGPUCompareFunction_LessEqual,
    greater = c.WGPUCompareFunction_Greater,
    not_equal = c.WGPUCompareFunction_NotEqual,
    greater_equal = c.WGPUCompareFunction_GreaterEqual,
    always = c.WGPUCompareFunction_Always,
};
pub const StencilOperation = enum(u32) {
    default = c.WGPUStencilOperation_Undefined,
    keep = c.WGPUStencilOperation_Keep,
    zero = c.WGPUStencilOperation_Zero,
    replace = c.WGPUStencilOperation_Replace,
    invert = c.WGPUStencilOperation_Invert,
    increment_clamp = c.WGPUStencilOperation_IncrementClamp,
    decrement_clamp = c.WGPUStencilOperation_DecrementClamp,
    increment_wrap = c.WGPUStencilOperation_IncrementWrap,
    decrement_wrap = c.WGPUStencilOperation_DecrementWrap,
};
pub const AddressMode = enum(u32) { default = c.WGPUAddressMode_Undefined, clamp_to_edge = c.WGPUAddressMode_ClampToEdge, repeat = c.WGPUAddressMode_Repeat, mirror_repeat = c.WGPUAddressMode_MirrorRepeat };
pub const FilterMode = enum(u32) { default = c.WGPUFilterMode_Undefined, nearest = c.WGPUFilterMode_Nearest, linear = c.WGPUFilterMode_Linear };
pub const MipmapFilterMode = enum(u32) { default = c.WGPUMipmapFilterMode_Undefined, nearest = c.WGPUMipmapFilterMode_Nearest, linear = c.WGPUMipmapFilterMode_Linear };
pub const PowerPreference = enum(u32) { default = c.WGPUPowerPreference_Undefined, low_power = c.WGPUPowerPreference_LowPower, high_performance = c.WGPUPowerPreference_HighPerformance };
pub const BackendType = enum(u32) {
    default = c.WGPUBackendType_Undefined,
    null = c.WGPUBackendType_Null,
    webgpu = c.WGPUBackendType_WebGPU,
    d3d11 = c.WGPUBackendType_D3D11,
    d3d12 = c.WGPUBackendType_D3D12,
    metal = c.WGPUBackendType_Metal,
    vulkan = c.WGPUBackendType_Vulkan,
    opengl = c.WGPUBackendType_OpenGL,
    opengles = c.WGPUBackendType_OpenGLES,
    _,
};
/// The kind of device an adapter is (`WGPUAdapterType`).
pub const AdapterType = enum(u32) {
    discrete_gpu = c.WGPUAdapterType_DiscreteGPU,
    integrated_gpu = c.WGPUAdapterType_IntegratedGPU,
    /// A software adapter.
    cpu = c.WGPUAdapterType_CPU,
    unknown = c.WGPUAdapterType_Unknown,
    _,
};
/// The port's backends compiled in (`-Dgpu-backends`), in `BackendType` terms; empty on wgpu-native and in the browser.
pub const backends: []const BackendType = if (impl == .port) blk: {
    var list: [wgz_port.backends.len]BackendType = undefined;
    for (wgz_port.backends, &list) |b, *out| out.* = @fromBackingInt(@intCast(b));
    const done = list;
    break :blk &done;
} else &.{};
/// The backend a request names by default: none on the port, which then chooses per machine among the backends compiled in (a
/// Vulkan device where there is one, else D3D12 on hardware, else a CPU device: `docs/design/d3d12-backend.md`, "Selection"),
/// D3D12 on Windows with wgpu-native (its D3D12 oracle runs), else whatever the adapter offers. `Headless`, the Win32 tests and
/// demo, and consumers' hosts all use this one rule.
pub const default_backend: BackendType = if (impl != .port and builtin.target.os.tag == .windows) .d3d12 else .default;
pub const ErrorType = enum(u32) { none = c.WGPUErrorType_NoError, validation = c.WGPUErrorType_Validation, out_of_memory = c.WGPUErrorType_OutOfMemory, internal = c.WGPUErrorType_Internal, unknown = c.WGPUErrorType_Unknown, _ };
/// Why a device was lost (`DeviceOptions.on_lost`).
pub const LostReason = enum(u32) { unknown = c.WGPUDeviceLostReason_Unknown, destroyed = c.WGPUDeviceLostReason_Destroyed, callback_cancelled = c.WGPUDeviceLostReason_CallbackCancelled, failed_creation = c.WGPUDeviceLostReason_FailedCreation, _ };
pub const MapStatus = enum(u32) { success = c.WGPUMapAsyncStatus_Success, cancelled = c.WGPUMapAsyncStatus_CallbackCancelled, @"error" = c.WGPUMapAsyncStatus_Error, aborted = c.WGPUMapAsyncStatus_Aborted, _ };

// ---------------------------------------------------------------- flags

/// Buffer usage flags (bit positions match `WGPUBufferUsage`).
pub const BufferUsage = packed struct(u64) {
    map_read: bool = false,
    map_write: bool = false,
    copy_src: bool = false,
    copy_dst: bool = false,
    index: bool = false,
    vertex: bool = false,
    uniform: bool = false,
    storage: bool = false,
    indirect: bool = false,
    query_resolve: bool = false,
    _pad: u54 = 0,
};

/// Texture usage flags (bit positions match `WGPUTextureUsage`).
pub const TextureUsage = packed struct(u64) {
    copy_src: bool = false,
    copy_dst: bool = false,
    texture_binding: bool = false,
    storage_binding: bool = false,
    render_attachment: bool = false,
    transient_attachment: bool = false,
    _pad: u58 = 0,
};

/// Shader stage visibility flags (bit positions match `WGPUShaderStage`).
pub const ShaderStage = packed struct(u64) {
    vertex: bool = false,
    fragment: bool = false,
    compute: bool = false,
    _pad: u61 = 0,
};

/// Color write mask (bit positions match `WGPUColorWriteMask`).
pub const ColorWriteMask = packed struct(u64) {
    red: bool = false,
    green: bool = false,
    blue: bool = false,
    alpha: bool = false,
    _pad: u60 = 0,

    /// All four channels.
    pub const all: ColorWriteMask = .{ .red = true, .green = true, .blue = true, .alpha = true };
};

/// Buffer map direction (bit positions match `WGPUMapMode`).
pub const MapMode = packed struct(u64) {
    read: bool = false,
    write: bool = false,
    _pad: u62 = 0,
};

comptime {
    const pairs = .{
        .{ BufferUsage{ .map_read = true }, c.WGPUBufferUsage_MapRead },
        .{ BufferUsage{ .copy_dst = true }, c.WGPUBufferUsage_CopyDst },
        .{ BufferUsage{ .storage = true }, c.WGPUBufferUsage_Storage },
        .{ BufferUsage{ .query_resolve = true }, c.WGPUBufferUsage_QueryResolve },
        .{ TextureUsage{ .copy_src = true }, c.WGPUTextureUsage_CopySrc },
        .{ TextureUsage{ .storage_binding = true }, c.WGPUTextureUsage_StorageBinding },
        .{ TextureUsage{ .render_attachment = true }, c.WGPUTextureUsage_RenderAttachment },
        .{ TextureUsage{ .transient_attachment = true }, c.WGPUTextureUsage_TransientAttachment },
        .{ ShaderStage{ .compute = true }, c.WGPUShaderStage_Compute },
        .{ ColorWriteMask{ .alpha = true }, c.WGPUColorWriteMask_Alpha },
        .{ MapMode{ .write = true }, c.WGPUMapMode_Write },
    };
    for (pairs) |p| std.debug.assert(@as(u64, @bitCast(p[0])) == p[1]);
}

// ---------------------------------------------------------------- plain value types

/// A width/height/depth (or layer count) triple.
pub const Extent3D = extern struct {
    width: u32,
    height: u32 = 1,
    depth_or_array_layers: u32 = 1,
};

/// Reinterprets an `Extent3D` as its C twin (layouts are asserted equal below; extern structs cannot be `@bitCast`).
fn extentToC(e: Extent3D) c.WGPUExtent3D {
    return @as(*align(1) const c.WGPUExtent3D, @ptrCast(&e)).*;
}

/// A texel coordinate.
pub const Origin3D = extern struct { x: u32 = 0, y: u32 = 0, z: u32 = 0 };

/// RGBA color with f64 components.
pub const Color = extern struct { r: f64 = 0, g: f64 = 0, b: f64 = 0, a: f64 = 0 };

/// Adapter identification, copied out of the C struct (slices borrow from `Adapter.info`'s storage).
pub const AdapterInfo = struct {
    backend: BackendType,
    /// The kind of device: a discrete or integrated GPU, or a CPU (a software adapter: lavapipe, WARP).
    adapter_type: AdapterType = .unknown,
    vendor_id: u32,
    device_id: u32,
    /// Fixed-size copies so no C allocation outlives the call.
    name_buf: [128]u8,
    name_len: usize,

    /// The device description (e.g. "llvmpipe (LLVM ...)").
    pub fn name(self: *const AdapterInfo) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

// ---------------------------------------------------------------- bind group layout / bind group entries

/// `buffer` member of a layout entry.
pub const BufferBindingLayout = extern struct {
    next_in_chain: ?*anyopaque = null,
    type: BufferBindingType = .not_used,
    has_dynamic_offset: c.WGPUBool = 0,
    min_binding_size: u64 = 0,
};
/// `sampler` member of a layout entry.
pub const SamplerBindingLayout = extern struct { next_in_chain: ?*anyopaque = null, type: SamplerBindingType = .not_used };
/// `texture` member of a layout entry.
pub const TextureBindingLayout = extern struct {
    next_in_chain: ?*anyopaque = null,
    sample_type: TextureSampleType = .not_used,
    view_dimension: TextureViewDimension = .default,
    multisampled: c.WGPUBool = 0,
};
/// `storage_texture` member of a layout entry.
pub const StorageTextureBindingLayout = extern struct {
    next_in_chain: ?*anyopaque = null,
    access: StorageTextureAccess = .not_used,
    format: TextureFormat = .default,
    view_dimension: TextureViewDimension = .default,
};

/// One binding in a bind group layout. Build with the constructors below.
pub const BindGroupLayoutEntry = extern struct {
    next_in_chain: ?*anyopaque = null,
    binding: u32,
    visibility: ShaderStage,
    binding_array_size: u32 = 0,
    buffer: BufferBindingLayout = .{},
    sampler: SamplerBindingLayout = .{},
    texture: TextureBindingLayout = .{},
    storage_texture: StorageTextureBindingLayout = .{},

    /// A uniform buffer binding.
    pub fn uniformBuffer(binding: u32, visibility: ShaderStage) BindGroupLayoutEntry {
        return .{ .binding = binding, .visibility = visibility, .buffer = .{ .type = .uniform } };
    }
    /// A storage buffer binding.
    pub fn storageBuffer(binding: u32, visibility: ShaderStage, read_only: bool) BindGroupLayoutEntry {
        return .{ .binding = binding, .visibility = visibility, .buffer = .{ .type = if (read_only) .read_only_storage else .storage } };
    }
    /// A sampled texture binding.
    pub fn sampledTexture(binding: u32, visibility: ShaderStage, sample_type: TextureSampleType, view_dimension: TextureViewDimension) BindGroupLayoutEntry {
        return .{ .binding = binding, .visibility = visibility, .texture = .{ .sample_type = sample_type, .view_dimension = view_dimension } };
    }
    /// A storage texture binding (e.g. r32float or r8unorm).
    pub fn storageTexture(binding: u32, visibility: ShaderStage, access: StorageTextureAccess, format: TextureFormat, view_dimension: TextureViewDimension) BindGroupLayoutEntry {
        return .{ .binding = binding, .visibility = visibility, .storage_texture = .{ .access = access, .format = format, .view_dimension = view_dimension } };
    }
    /// A sampler binding.
    pub fn samplerBinding(binding: u32, visibility: ShaderStage, sampler_type: SamplerBindingType) BindGroupLayoutEntry {
        return .{ .binding = binding, .visibility = visibility, .sampler = .{ .type = sampler_type } };
    }
    /// A binding array of `count` sampled textures (`binding_arrays`, a shader's `binding_array<texture_2d<T>, count>`). Element
    /// `k` takes binding `binding + k`, which no other entry may have: a group binds it with a `BindGroupEntry` of that binding,
    /// and an element a group leaves out reads zero.
    pub fn sampledTextureArray(binding: u32, visibility: ShaderStage, sample_type: TextureSampleType, view_dimension: TextureViewDimension, count: u32) BindGroupLayoutEntry {
        var e = sampledTexture(binding, visibility, sample_type, view_dimension);
        e.binding_array_size = count;
        return e;
    }
    /// A binding array of `count` samplers that do not compare (`binding_arrays`), whose elements take bindings as
    /// `sampledTextureArray`'s do.
    pub fn samplerArray(binding: u32, visibility: ShaderStage, sampler_type: SamplerBindingType, count: u32) BindGroupLayoutEntry {
        var e = samplerBinding(binding, visibility, sampler_type);
        e.binding_array_size = count;
        return e;
    }
};

/// One resource bound in a bind group. Build with the constructors below.
pub const BindGroupEntry = extern struct {
    next_in_chain: ?*anyopaque = null,
    binding: u32,
    buffer: c.WGPUBuffer = null,
    offset: u64 = 0,
    size: u64 = std.math.maxInt(u64),
    sampler: c.WGPUSampler = null,
    texture_view: c.WGPUTextureView = null,

    /// Binds `buf` (whole buffer when `size` is `whole_size`).
    pub fn bufferEntry(binding: u32, buf: Buffer, offset: u64, size: u64) BindGroupEntry {
        return .{ .binding = binding, .buffer = buf.handle, .offset = offset, .size = size };
    }
    /// Binds a texture view.
    pub fn view(binding: u32, tv: TextureView) BindGroupEntry {
        return .{ .binding = binding, .texture_view = tv.handle };
    }
    /// Binds a sampler.
    pub fn samplerEntry(binding: u32, s: Sampler) BindGroupEntry {
        return .{ .binding = binding, .sampler = s.handle };
    }
};

/// Pass as a buffer binding size to bind everything after the offset.
pub const whole_size: u64 = std.math.maxInt(u64);

// ---------------------------------------------------------------- pipeline pieces

/// One vertex attribute.
pub const VertexAttribute = extern struct {
    next_in_chain: ?*anyopaque = null,
    format: VertexFormat,
    offset: u64,
    shader_location: u32,
};

/// One vertex buffer layout.
pub const VertexBufferLayout = extern struct {
    next_in_chain: ?*anyopaque = null,
    step_mode: VertexStepMode = .vertex,
    array_stride: u64,
    attribute_count: usize,
    attributes: ?[*]const VertexAttribute,

    /// Layout from a slice of attributes (the slice must outlive pipeline creation).
    pub fn init(array_stride: u64, step_mode: VertexStepMode, attrs: []const VertexAttribute) VertexBufferLayout {
        return .{ .step_mode = step_mode, .array_stride = array_stride, .attribute_count = attrs.len, .attributes = attrs.ptr };
    }
};

/// Blend equation for one component.
pub const BlendComponent = extern struct {
    operation: BlendOperation = .add,
    src_factor: BlendFactor = .one,
    dst_factor: BlendFactor = .zero,
};

/// Color and alpha blend state.
pub const BlendState = extern struct {
    color: BlendComponent = .{},
    alpha: BlendComponent = .{},

    /// Standard non-premultiplied alpha blending.
    pub const alpha_blending: BlendState = .{
        .color = .{ .src_factor = .src_alpha, .dst_factor = .one_minus_src_alpha },
        .alpha = .{ .src_factor = .one, .dst_factor = .one_minus_src_alpha },
    };
};

/// One color attachment target of a fragment stage.
pub const ColorTargetState = extern struct {
    next_in_chain: ?*anyopaque = null,
    format: TextureFormat,
    blend: ?*const BlendState = null,
    write_mask: ColorWriteMask = ColorWriteMask.all,
};

/// Vertex stage description.
pub const VertexState = struct {
    module: ShaderModule,
    entry_point: ?[]const u8 = null,
    buffers: []const VertexBufferLayout = &.{},
};

/// Fragment stage description.
pub const FragmentState = struct {
    module: ShaderModule,
    entry_point: ?[]const u8 = null,
    targets: []const ColorTargetState,
};

/// Primitive assembly state.
pub const PrimitiveState = struct {
    topology: PrimitiveTopology = .triangle_list,
    front_face: FrontFace = .ccw,
    cull_mode: CullMode = .none,
    /// Depth is clamped into the viewport's range instead of clipped against the near and far planes; needs `depth_clip_control`.
    unclipped_depth: bool = false,
};

/// Stencil test and update for one face. The defaults (always pass, keep) leave the stencil buffer unused.
pub const StencilFaceState = struct {
    compare: CompareFunction = .always,
    /// Update when the stencil test fails.
    fail_op: StencilOperation = .keep,
    /// Update when the stencil test passes but the depth test fails.
    depth_fail_op: StencilOperation = .keep,
    /// Update when both tests pass.
    pass_op: StencilOperation = .keep,

    /// The C twin.
    pub fn toC(self: StencilFaceState) c.WGPUStencilFaceState {
        return .{
            .compare = @backingInt(self.compare),
            .failOp = @backingInt(self.fail_op),
            .depthFailOp = @backingInt(self.depth_fail_op),
            .passOp = @backingInt(self.pass_op),
        };
    }
};

/// Depth and stencil state of a render pipeline. The defaults make an unused stencil correct (always pass, keep, masks all ones, as in WebGPU).
/// For a stencil-only format (`stencil8`) the depth fields are ignored.
pub const DepthStencilState = struct {
    format: TextureFormat,
    /// Whether passing fragments write their depth.
    depth_write_enabled: bool = false,
    depth_compare: CompareFunction = .always,
    stencil_front: StencilFaceState = .{},
    stencil_back: StencilFaceState = .{},
    stencil_read_mask: u32 = 0xFFFF_FFFF,
    stencil_write_mask: u32 = 0xFFFF_FFFF,
    depth_bias: i32 = 0,
    depth_bias_slope_scale: f32 = 0,
    depth_bias_clamp: f32 = 0,

    /// The C twin (every field set; the translated structs' defaults are not the WebGPU ones).
    pub fn toC(self: DepthStencilState) c.WGPUDepthStencilState {
        return .{
            .nextInChain = null,
            .format = @backingInt(self.format),
            .depthWriteEnabled = if (self.depth_write_enabled) c.WGPUOptionalBool_True else c.WGPUOptionalBool_False,
            .depthCompare = @backingInt(self.depth_compare),
            .stencilFront = self.stencil_front.toC(),
            .stencilBack = self.stencil_back.toC(),
            .stencilReadMask = self.stencil_read_mask,
            .stencilWriteMask = self.stencil_write_mask,
            .depthBias = self.depth_bias,
            .depthBiasSlopeScale = self.depth_bias_slope_scale,
            .depthBiasClamp = self.depth_bias_clamp,
        };
    }
};

/// Render pipeline description.
pub const RenderPipelineDescriptor = struct {
    label: ?[]const u8 = null,
    layout: ?PipelineLayout = null,
    vertex: VertexState,
    primitive: PrimitiveState = .{},
    fragment: ?FragmentState = null,
    /// Depth/stencil state; null = no depth or stencil test.
    depth_stencil: ?DepthStencilState = null,
    sample_count: u32 = 1,
};

/// Compute pipeline description.
pub const ComputePipelineDescriptor = struct {
    label: ?[]const u8 = null,
    layout: ?PipelineLayout = null,
    module: ShaderModule,
    entry_point: ?[]const u8 = null,
};

/// A color attachment of a render pass.
pub const RenderPassColorAttachment = extern struct {
    next_in_chain: ?*anyopaque = null,
    view: c.WGPUTextureView,
    depth_slice: u32 = undefined_u32,
    resolve_target: c.WGPUTextureView = null,
    load_op: LoadOp,
    store_op: StoreOp,
    clear_value: Color = .{},

    /// Attachment that clears to `clear` and stores.
    pub fn clear(v: TextureView, clear_value: Color) RenderPassColorAttachment {
        return .{ .view = v.handle, .load_op = .clear, .store_op = .store, .clear_value = clear_value };
    }
    /// Attachment that loads existing contents and stores.
    pub fn load(v: TextureView) RenderPassColorAttachment {
        return .{ .view = v.handle, .load_op = .load, .store_op = .store };
    }
};

/// Kind of a query set.
pub const QueryType = enum(u32) { occlusion = c.WGPUQueryType_Occlusion, timestamp = c.WGPUQueryType_Timestamp };

/// Query set description. A `timestamp` set needs the `timestamp_query` device feature.
pub const QuerySetDescriptor = struct {
    label: ?[]const u8 = null,
    type: QueryType = .timestamp,
    count: u32,
};

/// Where a pass writes its begin and end timestamps (indices into `query_set`; null skips that end).
pub const PassTimestampWrites = struct {
    query_set: QuerySet,
    beginning: ?u32 = null,
    end: ?u32 = null,

    fn toC(self: PassTimestampWrites) c.WGPUPassTimestampWrites {
        return .{
            .querySet = self.query_set.handle,
            .beginningOfPassWriteIndex = self.beginning orelse query_index_undefined,
            .endOfPassWriteIndex = self.end orelse query_index_undefined,
        };
    }
};

/// The depth/stencil attachment of a render pass.
///
/// A load/store pair left undefined is what WebGPU requires for an aspect the view's format lacks
/// (depth-only formats have no stencil aspect, `stencil8` has no depth aspect) and for a read-only
/// aspect, so `null` ops, and the ops of an aspect marked read-only, are passed as undefined. A
/// depth-only format therefore needs no stencil settings: leave the stencil ops `null`.
pub const RenderPassDepthStencilAttachment = struct {
    view: TextureView,
    /// Ignored (passed undefined) when `depth_read_only`; null for a format without depth.
    depth_load_op: ?LoadOp = .clear,
    /// Ignored (passed undefined) when `depth_read_only`; null for a format without depth.
    depth_store_op: ?StoreOp = .store,
    /// Used when `depth_load_op` is `.clear`.
    depth_clear_value: f32 = 1.0,
    depth_read_only: bool = false,
    /// Null (the default) for a format without a stencil aspect; ignored when `stencil_read_only`.
    stencil_load_op: ?LoadOp = null,
    /// Null (the default) for a format without a stencil aspect; ignored when `stencil_read_only`.
    stencil_store_op: ?StoreOp = null,
    /// Used when `stencil_load_op` is `.clear`.
    stencil_clear_value: u32 = 0,
    stencil_read_only: bool = false,

    /// The C twin (every field set).
    pub fn toC(self: RenderPassDepthStencilAttachment) c.WGPURenderPassDepthStencilAttachment {
        const dw = !self.depth_read_only;
        const sw = !self.stencil_read_only;
        return .{
            .nextInChain = null,
            .view = self.view.handle,
            .depthLoadOp = if (dw) @backingInt(self.depth_load_op orelse .default) else c.WGPULoadOp_Undefined,
            .depthStoreOp = if (dw) @backingInt(self.depth_store_op orelse .default) else c.WGPUStoreOp_Undefined,
            .depthClearValue = self.depth_clear_value,
            .depthReadOnly = flag(self.depth_read_only),
            .stencilLoadOp = if (sw) @backingInt(self.stencil_load_op orelse .default) else c.WGPULoadOp_Undefined,
            .stencilStoreOp = if (sw) @backingInt(self.stencil_store_op orelse .default) else c.WGPUStoreOp_Undefined,
            .stencilClearValue = self.stencil_clear_value,
            .stencilReadOnly = flag(self.stencil_read_only),
        };
    }
};

/// Render pass description.
pub const RenderPassDescriptor = struct {
    label: ?[]const u8 = null,
    color_attachments: []const RenderPassColorAttachment,
    depth_stencil: ?RenderPassDepthStencilAttachment = null,
    /// Timestamps at the pass boundaries; needs the `timestamp_query` feature.
    timestamp_writes: ?PassTimestampWrites = null,
    /// The occlusion query set (`QueryType.occlusion`) the pass's `beginOcclusionQuery` writes; core WebGPU, no feature.
    occlusion_query_set: ?QuerySet = null,
};

/// Compute pass description.
pub const ComputePassDescriptor = struct {
    label: ?[]const u8 = null,
    /// Timestamps at the pass boundaries; needs the `timestamp_query` feature.
    timestamp_writes: ?PassTimestampWrites = null,
};

/// A texture region for copies.
pub const TexelCopyTexture = struct {
    texture: Texture,
    mip_level: u32 = 0,
    origin: Origin3D = .{},
    aspect: TextureAspect = .all,

    fn toC(self: TexelCopyTexture) c.WGPUTexelCopyTextureInfo {
        return .{ .texture = self.texture.handle, .mipLevel = self.mip_level, .origin = @as(*align(1) const c.WGPUOrigin3D, @ptrCast(&self.origin)).*, .aspect = @backingInt(self.aspect) };
    }
};

/// Row layout of linear data used in buffer/texture copies. `bytes_per_row` must be a multiple of 256 for buffer copies.
pub const TexelCopyBufferLayout = struct {
    offset: u64 = 0,
    bytes_per_row: u32,
    rows_per_image: u32,
};

/// Rounds `bytes` up to the 256-byte alignment required for buffer copy rows.
pub fn alignCopyRow(bytes: u32) u32 {
    return std.mem.alignForward(u32, bytes, 256);
}

// ---------------------------------------------------------------- descriptors

/// Buffer description.
pub const BufferDescriptor = struct {
    label: ?[]const u8 = null,
    size: u64,
    usage: BufferUsage,
    mapped_at_creation: bool = false,
};

/// Texture description.
pub const TextureDescriptor = struct {
    label: ?[]const u8 = null,
    usage: TextureUsage,
    dimension: TextureDimension = .@"2d",
    size: Extent3D,
    format: TextureFormat,
    mip_level_count: u32 = 1,
    sample_count: u32 = 1,
};

/// Texture view description; null counts mean "all remaining".
pub const TextureViewDescriptor = struct {
    label: ?[]const u8 = null,
    format: TextureFormat = .default,
    dimension: TextureViewDimension = .default,
    base_mip_level: u32 = 0,
    mip_level_count: ?u32 = null,
    base_array_layer: u32 = 0,
    array_layer_count: ?u32 = null,
    aspect: TextureAspect = .all,
};

/// Sampler description.
pub const SamplerDescriptor = struct {
    label: ?[]const u8 = null,
    address_mode_u: AddressMode = .clamp_to_edge,
    address_mode_v: AddressMode = .clamp_to_edge,
    address_mode_w: AddressMode = .clamp_to_edge,
    mag_filter: FilterMode = .nearest,
    min_filter: FilterMode = .nearest,
    mipmap_filter: MipmapFilterMode = .nearest,
    lod_min_clamp: f32 = 0,
    lod_max_clamp: f32 = 32,
    max_anisotropy: u16 = 1,
};

/// What a shader module is made from: the WGSL text in a `wgsl` build, SPIR-V words with their reflection in a `spirv` build.
/// Shaders come from a shader set compiled by the build (`wgz_build.shaderModule`, docs/design/spirv-emitter.md), each entry of
/// which is a `ShaderCode`; only code that has no build step (the web demo, wasm checks) writes `.{ .wgsl = text }` itself, and in
/// a SPIR-V build that field does not exist, so shader text can never reach `createShaderModule` there.
pub const ShaderCode = shader_abi.ShaderCode;

/// Shader module description.
pub const ShaderModuleDescriptor = struct {
    label: ?[]const u8 = null,
    code: ShaderCode,
};

/// Bind group layout description.
pub const BindGroupLayoutDescriptor = struct {
    label: ?[]const u8 = null,
    entries: []const BindGroupLayoutEntry,
};

/// Bind group description.
pub const BindGroupDescriptor = struct {
    label: ?[]const u8 = null,
    layout: BindGroupLayout,
    entries: []const BindGroupEntry,
};

/// Pipeline layout description.
pub const PipelineLayoutDescriptor = struct {
    label: ?[]const u8 = null,
    bind_group_layouts: []const BindGroupLayout,
    /// Bytes of immediates (`var<immediate>`) the pipelines read: a multiple of 4, at most `max_immediate_size`. Above 0 it needs
    /// the `immediates` feature.
    immediate_size: u32 = 0,
};

/// The bytes of immediates a pipeline layout may have and `setImmediates` may write: WebGPU's default `maxImmediateSize`, which
/// wgz fixes, so the `immediates` feature is the whole answer (docs/design/native-features.md, "Query and degrade").
pub const max_immediate_size: u32 = 64;

/// The limits of the native features that a feature bit does not fix (docs/design/native-features.md, "Query and degrade"), each
/// 0 on a device without its feature (`Device.nativeLimits`).
pub const NativeLimits = struct {
    /// The most draws one multi-draw may make (`multi_draw_indirect`): at least 65535 with the feature.
    max_multi_draw_count: u32 = 0,
};

// ---------------------------------------------------------------- callbacks

/// Receives uncaptured device errors (validation, out-of-memory, ...).
pub const ErrorCallback = *const fn (kind: ErrorType, message: []const u8, ctx: ?*anyopaque) void;

/// An `ErrorCallback` that writes each error through `sink`, a `std.log`-style function (`DeviceOptions.on_error` defaults to
/// `std.log.err`; a test passes a recorder, since the test runners fail a test that logs an error).
pub fn loggingOnError(comptime sink: anytype) ErrorCallback {
    return struct {
        fn report(kind: ErrorType, message: []const u8, ctx: ?*anyopaque) void {
            _ = ctx;
            sink("wgpu {s}: {s}", .{ @tagName(kind), message });
        }
    }.report;
}

const defaultOnError = loggingOnError(std.log.err);

fn uncapturedThunk(_: [*c]const c.WGPUDevice, kind: c.WGPUErrorType, message: c.WGPUStringView, ud1: ?*anyopaque, ud2: ?*anyopaque) callconv(.c) void {
    const cb: ErrorCallback = @ptrCast(@alignCast(ud1.?));
    cb(@fromBackingInt(kind), svSlice(message), ud2);
}

/// Receives a device's loss, once: `unknown` when the GPU or driver failed (hung, removed, out of memory), `destroyed` (the port
/// only: wgpu-native v29 never reports it) when the device was released first. It fires from `Instance.processEvents` or
/// `Device.poll`, or, still queued, when the instance is released, so `ctx` must outlive the instance.
pub const LostCallback = *const fn (reason: LostReason, message: []const u8, ctx: ?*anyopaque) void;

fn lostThunk(_: [*c]const c.WGPUDevice, reason: c.WGPUDeviceLostReason, message: c.WGPUStringView, ud1: ?*anyopaque, ud2: ?*anyopaque) callconv(.c) void {
    const cb: LostCallback = @ptrCast(@alignCast(ud1.?));
    cb(@fromBackingInt(reason), svSlice(message), ud2);
}

/// Receives the result of an asynchronous buffer map.
pub const MapCallback = *const fn (status: MapStatus, ctx: ?*anyopaque) void;

fn mapThunk(status: c.WGPUMapAsyncStatus, _: c.WGPUStringView, ud1: ?*anyopaque, ud2: ?*anyopaque) callconv(.c) void {
    const cb: MapCallback = @ptrCast(@alignCast(ud1.?));
    cb(@fromBackingInt(status), ud2);
}

/// Completion state of a blocking request, shared between the waiting call and the callback.
/// It is heap-allocated because the callback may fire after the waiter has timed out and returned:
/// whichever side finishes second frees it, and a result the waiter abandoned is released by the callback.
fn Pending(comptime T: type) type {
    return struct {
        const Self = @This();
        const waiting = 0;
        const done = 1;
        const abandoned = 2;

        result: ?T = null,
        phase: std.atomic.Value(u8) = .init(waiting),

        fn create() Error!*Self {
            const self = std.heap.c_allocator.create(Self) catch return error.CreateFailed;
            self.* = .{};
            return self;
        }
        /// Callback side: publishes `result` (null on failure). Returns true when the waiter had already given up, in which case the state is freed and the caller must release its copy of `result`.
        fn complete(self: *Self, result: ?T) bool {
            self.result = result;
            if (self.phase.swap(done, .acq_rel) == abandoned) {
                std.heap.c_allocator.destroy(self);
                return true;
            }
            return false;
        }
        fn isDone(self: *Self) bool {
            return self.phase.load(.acquire) == done;
        }
        /// Waiter side after `isDone`: takes the result and frees the state.
        fn take(self: *Self) ?T {
            const r = self.result;
            std.heap.c_allocator.destroy(self);
            return r;
        }
        /// Waiter side on timeout: hands the state to the callback. Returns the result if the callback finished in the meantime (the caller then owns and must release it), else null.
        fn abandon(self: *Self) ?T {
            if (self.phase.swap(abandoned, .acq_rel) == done) return self.take();
            return null;
        }
    };
}

// ---------------------------------------------------------------- Instance / Adapter / Device

/// Options for `Instance.requestAdapter`.
pub const RequestAdapterOptions = struct {
    power_preference: PowerPreference = .default,
    force_fallback_adapter: bool = false,
    backend_type: BackendType = .default,
    /// A surface the adapter must be able to present to (a `surface.Surface`'s `handle`), or null for any adapter.
    compatible_surface: c.WGPUSurface = null,
};

/// Options for `Adapter.requestDevice`.
pub const DeviceOptions = struct {
    label: ?[]const u8 = null,
    required_features: []const Feature = &.{},
    /// Requested only when the adapter has them; check `Device.hasFeature` afterwards.
    optional_features: []const Feature = &.{},
    /// Start from `Adapter.limits()` and lower/raise fields; null requests the spec defaults.
    required_limits: ?c.WGPULimits = null,
    on_error: ErrorCallback = defaultOnError,
    on_error_ctx: ?*anyopaque = null,
    /// Called once when the device is lost (see `LostCallback`); none by default.
    on_lost: ?LostCallback = null,
    on_lost_ctx: ?*anyopaque = null,
    /// A pipeline cache for the device (native tier, docs/design/native-features.md, N9): null keeps none; otherwise the device
    /// makes every pipeline with one, seeded with these bytes, which an earlier device's `pipelineCacheData` returned (empty: it
    /// starts empty). Bytes from another device or driver, or damaged ones, are ignored. Only the port keeps a cache; elsewhere
    /// this is ignored.
    pipeline_cache: ?[]const u8 = null,
};

/// Entry point: creates adapters and surfaces.
pub const Instance = struct {
    handle: NonNull(c.WGPUInstance),

    /// Creates an instance with default options.
    pub fn init() Error!Instance {
        if (fault.hit(.instance)) return error.CreateFailed;
        return .{ .handle = try made(c.wgpuCreateInstance(null)) };
    }
    /// Drops this reference.
    pub fn deinit(self: Instance) void {
        fault.dropped();
        c.wgpuInstanceRelease(self.handle);
    }
    /// Lets pending callbacks run (native: needed to complete async requests).
    pub fn processEvents(self: Instance) void {
        c.wgpuInstanceProcessEvents(self.handle);
    }

    /// Blocking adapter request (native only; on the web use the browser's async flow in the shim).
    pub fn requestAdapter(self: Instance, opts: RequestAdapterOptions) Error!Adapter {
        if (is_wasm) @compileError("blocking requestAdapter is native-only");
        if (fault.hit(.adapter)) return error.NoAdapter;
        const state = try Pending(NonNull(c.WGPUAdapter)).create();
        const ro: c.WGPURequestAdapterOptions = .{
            .powerPreference = @backingInt(opts.power_preference),
            .forceFallbackAdapter = flag(opts.force_fallback_adapter),
            .backendType = @backingInt(opts.backend_type),
            .compatibleSurface = opts.compatible_surface,
        };
        const thunk = struct {
            fn f(status: c.WGPURequestAdapterStatus, adapter: c.WGPUAdapter, _: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
                const s: *Pending(NonNull(c.WGPUAdapter)) = @ptrCast(@alignCast(ud1.?));
                const got = if (status == c.WGPURequestAdapterStatus_Success) adapter else null;
                if (s.complete(got) and got != null) c.wgpuAdapterRelease(got);
            }
        }.f;
        _ = c.wgpuInstanceRequestAdapter(self.handle, &ro, .{ .mode = c.WGPUCallbackMode_AllowProcessEvents, .callback = thunk, .userdata1 = state });
        const stalled = fault.stall();
        var spins: usize = 0;
        while (!state.isDone() or stalled) : (spins += 1) {
            if (spins > fault.spinLimit(10_000_000)) {
                if (state.abandon()) |late| c.wgpuAdapterRelease(late);
                return error.Timeout;
            }
            if (!stalled) self.processEvents();
        }
        const h = state.take() orelse return error.NoAdapter;
        fault.made();
        return .{ .handle = h };
    }
};

/// A physical (or software) GPU.
pub const Adapter = struct {
    handle: NonNull(c.WGPUAdapter),

    /// Drops this reference.
    pub fn deinit(self: Adapter) void {
        fault.dropped();
        c.wgpuAdapterRelease(self.handle);
    }
    /// Identification of the adapter.
    pub fn info(self: Adapter) AdapterInfo {
        var ci: c.WGPUAdapterInfo = .{};
        _ = c.wgpuAdapterGetInfo(self.handle, &ci);
        defer c.wgpuAdapterInfoFreeMembers(ci);
        var out: AdapterInfo = .{ .backend = @fromBackingInt(ci.backendType), .adapter_type = @fromBackingInt(ci.adapterType), .vendor_id = ci.vendorID, .device_id = ci.deviceID, .name_buf = undefined, .name_len = 0 };
        const d = svSlice(if (ci.device.length != 0) ci.device else ci.description);
        out.name_len = @min(d.len, out.name_buf.len);
        @memcpy(out.name_buf[0..out.name_len], d[0..out.name_len]);
        return out;
    }
    /// Supported limits; a good base for `DeviceOptions.required_limits`.
    pub fn limits(self: Adapter) c.WGPULimits {
        var l: c.WGPULimits = .{};
        _ = c.wgpuAdapterGetLimits(self.handle, &l);
        return l;
    }
    /// Whether the adapter supports `f`. Comptime false, with no call, when this build cannot have `f` (`Feature.possible`).
    pub inline fn hasFeature(self: Adapter, f: Feature) bool {
        if (!f.possible()) return false;
        return c.wgpuAdapterHasFeature(self.handle, @backingInt(f)) != 0;
    }
    /// Every feature the adapter supports.
    pub fn features(self: Adapter) FeatureSet {
        var set: FeatureSet = .empty;
        inline for (comptime std.enums.values(Feature)) |f| if (self.hasFeature(f)) set.insert(f);
        return set;
    }

    /// Blocking device request (native only). `instance` is pumped until the request completes.
    pub fn requestDevice(self: Adapter, instance: Instance, opts: DeviceOptions) Error!Device {
        if (is_wasm) @compileError("blocking requestDevice is native-only");
        if (fault.hit(.device)) return error.NoDevice;
        var wanted: FeatureSet = .empty;
        for (opts.required_features) |f| {
            // One this build cannot have fails here: wgpu-native never receives a wgz feature.
            if (!f.possible()) return error.NoDevice;
            wanted.insert(f);
        }
        for (opts.optional_features) |f| if (self.hasFeature(f)) wanted.insert(f);
        var feats: [FeatureSet.len]c.WGPUFeatureName = undefined;
        var nf: usize = 0;
        var it = wanted.iterator();
        while (it.next()) |f| : (nf += 1) feats[nf] = @backingInt(f);
        const state = try Pending(NonNull(c.WGPUDevice)).create();
        var cache: shader_abi.WgzDevicePipelineCache = .{ .chain = .{ .next = null, .sType = shader_abi.s_type_pipeline_cache }, .data = null, .size = 0 };
        if (opts.pipeline_cache) |bytes| {
            cache.data = bytes.ptr;
            cache.size = bytes.len;
        }
        const dd: c.WGPUDeviceDescriptor = .{
            .nextInChain = if (impl == .port and opts.pipeline_cache != null) &cache.chain else null,
            .label = sv(opts.label),
            .requiredFeatureCount = nf,
            .requiredFeatures = &feats,
            .requiredLimits = if (opts.required_limits) |*l| l else null,
            .uncapturedErrorCallbackInfo = .{ .callback = uncapturedThunk, .userdata1 = @ptrCast(@constCast(opts.on_error)), .userdata2 = opts.on_error_ctx },
            .deviceLostCallbackInfo = if (opts.on_lost) |cb| .{ .mode = c.WGPUCallbackMode_AllowProcessEvents, .callback = lostThunk, .userdata1 = @ptrCast(@constCast(cb)), .userdata2 = opts.on_lost_ctx } else .{},
        };
        const thunk = struct {
            fn f(status: c.WGPURequestDeviceStatus, device: c.WGPUDevice, _: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
                const s: *Pending(NonNull(c.WGPUDevice)) = @ptrCast(@alignCast(ud1.?));
                const got = if (status == c.WGPURequestDeviceStatus_Success) device else null;
                if (s.complete(got) and got != null) c.wgpuDeviceRelease(got);
            }
        }.f;
        _ = c.wgpuAdapterRequestDevice(self.handle, &dd, .{ .mode = c.WGPUCallbackMode_AllowProcessEvents, .callback = thunk, .userdata1 = state });
        const stalled = fault.stall();
        var spins: usize = 0;
        while (!state.isDone() or stalled) : (spins += 1) {
            if (spins > fault.spinLimit(10_000_000)) {
                if (state.abandon()) |late| c.wgpuDeviceRelease(late);
                return error.Timeout;
            }
            if (!stalled) instance.processEvents();
        }
        const h = state.take() orelse return error.NoDevice;
        fault.made();
        return .{ .handle = h };
    }
};

/// Logical device: creates every other resource.
pub const Device = struct {
    handle: NonNull(c.WGPUDevice),

    /// Drops this reference.
    pub fn deinit(self: Device) void {
        fault.dropped();
        c.wgpuDeviceRelease(self.handle);
    }
    /// The device's single queue (release it with `Queue.deinit`).
    pub fn queue(self: Device) Queue {
        return .{ .handle = c.wgpuDeviceGetQueue(self.handle).? };
    }
    /// Whether the device was created with `f`. Comptime false, with no call, when this build cannot have `f` (`Feature.possible`),
    /// so a branch on it, and the shader it names, is not analysed there.
    pub inline fn hasFeature(self: Device, f: Feature) bool {
        if (!f.possible()) return false;
        return c.wgpuDeviceHasFeature(self.handle, @backingInt(f)) != 0;
    }
    /// Every feature the device was created with.
    pub fn features(self: Device) FeatureSet {
        var set: FeatureSet = .empty;
        inline for (comptime std.enums.values(Feature)) |f| if (self.hasFeature(f)) set.insert(f);
        return set;
    }
    /// The limits of the native features it was created with; all 0 in a build that can have none of them.
    pub fn nativeLimits(self: Device) NativeLimits {
        if (comptime !Feature.multi_draw_indirect.possible()) return .{};
        return .{ .max_multi_draw_count = wgz_port.ext.deviceNativeLimits(self.handle).max_multi_draw_count };
    }
    /// The device's pipeline cache as bytes to keep for the next run's `DeviceOptions.pipeline_cache`, allocated from `gpa` (the
    /// caller frees them); empty when the device keeps no cache, as everywhere but the port.
    pub fn pipelineCacheData(self: Device, gpa: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        if (impl != .port) return &.{};
        return wgz_port.ext.devicePipelineCacheData(self.handle, gpa);
    }
    /// Pumps GPU work and callbacks (native only). With `wait`, blocks until the queue drains. Returns true when the queue is empty.
    pub fn poll(self: Device, wait: bool) bool {
        if (is_wasm) @compileError("poll is native-only");
        return c.wgpuDevicePoll(self.handle, flag(wait), null) != 0;
    }

    /// Creates a buffer.
    pub fn createBuffer(self: Device, d: BufferDescriptor) Error!Buffer {
        if (fault.hit(.buffer)) return error.CreateFailed;
        const cd: c.WGPUBufferDescriptor = .{ .label = sv(d.label), .usage = @bitCast(d.usage), .size = d.size, .mappedAtCreation = flag(d.mapped_at_creation) };
        return .{ .handle = try made(c.wgpuDeviceCreateBuffer(self.handle, &cd)) };
    }
    /// Creates a texture.
    pub fn createTexture(self: Device, d: TextureDescriptor) Error!Texture {
        if (fault.hit(.texture)) return error.CreateFailed;
        const cd: c.WGPUTextureDescriptor = .{
            .label = sv(d.label),
            .usage = @bitCast(d.usage),
            .dimension = @backingInt(d.dimension),
            .size = extentToC(d.size),
            .format = @backingInt(d.format),
            .mipLevelCount = d.mip_level_count,
            .sampleCount = d.sample_count,
        };
        return .{ .handle = try made(c.wgpuDeviceCreateTexture(self.handle, &cd)) };
    }
    /// Creates a sampler.
    pub fn createSampler(self: Device, d: SamplerDescriptor) Error!Sampler {
        if (fault.hit(.sampler)) return error.CreateFailed;
        const cd: c.WGPUSamplerDescriptor = .{
            .label = sv(d.label),
            .addressModeU = @backingInt(d.address_mode_u),
            .addressModeV = @backingInt(d.address_mode_v),
            .addressModeW = @backingInt(d.address_mode_w),
            .magFilter = @backingInt(d.mag_filter),
            .minFilter = @backingInt(d.min_filter),
            .mipmapFilter = @backingInt(d.mipmap_filter),
            .lodMinClamp = d.lod_min_clamp,
            .lodMaxClamp = d.lod_max_clamp,
            .maxAnisotropy = d.max_anisotropy,
        };
        return .{ .handle = try made(c.wgpuDeviceCreateSampler(self.handle, &cd)) };
    }
    /// Creates a shader module from `d.code`: WGSL source in a `wgsl` build; in a compiled build its SPIR-V, its DXIL or both, with
    /// its reflection.
    /// Fails with `MissingFeature`, before calling in, when `d.code` is `unavailable` or requires a feature the device lacks.
    pub fn createShaderModule(self: Device, d: ShaderModuleDescriptor) Error!ShaderModule {
        if (!d.code.available) return error.MissingFeature;
        var needs = d.code.requires.iterator();
        while (needs.next()) |f| if (!self.hasFeature(f)) return error.MissingFeature;
        if (fault.hit(.shader_module)) return error.CreateFailed;
        switch (shader_abi.format) {
            .wgsl => {
                var src: c.WGPUShaderSourceWGSL = .{ .chain = .{ .next = null, .sType = c.WGPUSType_ShaderSourceWGSL }, .code = sv(d.code.wgsl) };
                const cd: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &src.chain, .label = sv(d.label) };
                return .{ .handle = try made(c.wgpuDeviceCreateShaderModule(self.handle, &cd)) };
            },
            .spirv, .dxil, .spirv_dxil => {
                // The payloads, then the reflection: the port reads them all, wgpu-native skips a struct it does not know.
                var next: *c.WGPUChainedStruct = @ptrCast(@constCast(&d.code.reflection.chain));
                var dxil: shader_abi.WgzShaderSourceDXIL = undefined;
                if (comptime shader_abi.format.hasDxil()) {
                    dxil = .{ .chain = .{ .next = next, .sType = shader_abi.s_type_dxil }, .entry_count = d.code.dxil.len, .entries = d.code.dxil.ptr };
                    next = &dxil.chain;
                }
                var spirv_1_1: shader_abi.WgzShaderSourceSPIRV11 = undefined;
                if (comptime shader_abi.spirv_1_1) {
                    if (d.code.spirv_1_1.len != 0) {
                        spirv_1_1 = .{ .chain = .{ .next = next, .sType = shader_abi.s_type_spirv_1_1 }, .code_size = d.code.spirv_1_1.len, .code = d.code.spirv_1_1.ptr };
                        next = &spirv_1_1.chain;
                    }
                }
                var spirv: c.WGPUShaderSourceSPIRV = undefined;
                if (comptime shader_abi.format.hasSpirv()) {
                    spirv = .{ .chain = .{ .next = next, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = @intCast(d.code.spirv.len), .code = d.code.spirv.ptr };
                    next = &spirv.chain;
                }
                const cd: c.WGPUShaderModuleDescriptor = .{ .nextInChain = next, .label = sv(d.label) };
                return .{ .handle = try made(c.wgpuDeviceCreateShaderModule(self.handle, &cd)) };
            },
        }
    }
    /// Creates a bind group layout.
    pub fn createBindGroupLayout(self: Device, d: BindGroupLayoutDescriptor) Error!BindGroupLayout {
        if (fault.hit(.bind_group_layout)) return error.CreateFailed;
        const cd: c.WGPUBindGroupLayoutDescriptor = .{ .label = sv(d.label), .entryCount = d.entries.len, .entries = @ptrCast(d.entries.ptr) };
        return .{ .handle = try made(c.wgpuDeviceCreateBindGroupLayout(self.handle, &cd)) };
    }
    /// Creates a bind group.
    pub fn createBindGroup(self: Device, d: BindGroupDescriptor) Error!BindGroup {
        if (fault.hit(.bind_group)) return error.CreateFailed;
        const cd: c.WGPUBindGroupDescriptor = .{ .label = sv(d.label), .layout = d.layout.handle, .entryCount = d.entries.len, .entries = @ptrCast(d.entries.ptr) };
        return .{ .handle = try made(c.wgpuDeviceCreateBindGroup(self.handle, &cd)) };
    }
    /// Creates a pipeline layout.
    pub fn createPipelineLayout(self: Device, d: PipelineLayoutDescriptor) Error!PipelineLayout {
        if (fault.hit(.pipeline_layout)) return error.CreateFailed;
        var handles: [16]c.WGPUBindGroupLayout = undefined;
        std.debug.assert(d.bind_group_layouts.len <= handles.len);
        for (d.bind_group_layouts, 0..) |l, i| handles[i] = l.handle;
        const cd: c.WGPUPipelineLayoutDescriptor = .{ .label = sv(d.label), .bindGroupLayoutCount = d.bind_group_layouts.len, .bindGroupLayouts = &handles, .immediateSize = d.immediate_size };
        return .{ .handle = try made(c.wgpuDeviceCreatePipelineLayout(self.handle, &cd)) };
    }
    /// Creates a render pipeline.
    pub fn createRenderPipeline(self: Device, d: RenderPipelineDescriptor) Error!RenderPipeline {
        if (fault.hit(.render_pipeline)) return error.CreateFailed;
        var frag: c.WGPUFragmentState = undefined;
        var ds: c.WGPUDepthStencilState = undefined;
        if (d.depth_stencil) |x| ds = x.toC();
        var cd: c.WGPURenderPipelineDescriptor = .{
            .label = sv(d.label),
            .layout = if (d.layout) |l| l.handle else null,
            .vertex = .{
                .module = d.vertex.module.handle,
                .entryPoint = sv(d.vertex.entry_point),
                .bufferCount = d.vertex.buffers.len,
                .buffers = @ptrCast(d.vertex.buffers.ptr),
            },
            .primitive = .{ .topology = @backingInt(d.primitive.topology), .frontFace = @backingInt(d.primitive.front_face), .cullMode = @backingInt(d.primitive.cull_mode), .unclippedDepth = @intFromBool(d.primitive.unclipped_depth) },
            .depthStencil = if (d.depth_stencil != null) &ds else null,
            .multisample = .{ .count = d.sample_count, .mask = 0xFFFF_FFFF },
        };
        if (d.fragment) |f| {
            frag = .{ .module = f.module.handle, .entryPoint = sv(f.entry_point), .targetCount = f.targets.len, .targets = @ptrCast(f.targets.ptr) };
            cd.fragment = &frag;
        }
        return .{ .handle = try made(c.wgpuDeviceCreateRenderPipeline(self.handle, &cd)) };
    }
    /// Creates a compute pipeline.
    pub fn createComputePipeline(self: Device, d: ComputePipelineDescriptor) Error!ComputePipeline {
        if (fault.hit(.compute_pipeline)) return error.CreateFailed;
        const cd: c.WGPUComputePipelineDescriptor = .{
            .label = sv(d.label),
            .layout = if (d.layout) |l| l.handle else null,
            .compute = .{ .module = d.module.handle, .entryPoint = sv(d.entry_point) },
        };
        return .{ .handle = try made(c.wgpuDeviceCreateComputePipeline(self.handle, &cd)) };
    }
    /// Creates a query set (`timestamp` needs the `timestamp_query` feature).
    pub fn createQuerySet(self: Device, d: QuerySetDescriptor) Error!QuerySet {
        if (fault.hit(.query_set)) return error.CreateFailed;
        const cd: c.WGPUQuerySetDescriptor = .{ .label = sv(d.label), .type = @backingInt(d.type), .count = d.count };
        return .{ .handle = try made(c.wgpuDeviceCreateQuerySet(self.handle, &cd)) };
    }
    /// Starts recording commands.
    pub fn createCommandEncoder(self: Device, label: ?[]const u8) Error!CommandEncoder {
        if (fault.hit(.command_encoder)) return error.CreateFailed;
        const cd: c.WGPUCommandEncoderDescriptor = .{ .label = sv(label) };
        return .{ .handle = try made(c.wgpuDeviceCreateCommandEncoder(self.handle, &cd)) };
    }
};

/// Work recorded on the calling thread since its last `takeWork`: draw calls, instances drawn and bytes uploaded through
/// `Queue.writeBuffer`/`writeTexture`. Plain integer increments (no atomics); a render thread reads and resets them per frame.
pub const Work = struct {
    draws: u64 = 0,
    instances: u64 = 0,
    bytes_uploaded: u64 = 0,
};

threadlocal var work: Work = .{};

/// Returns this thread's recorded work and starts counting from zero.
pub fn takeWork() Work {
    const w = work;
    work = .{};
    return w;
}

/// Submission queue.
pub const Queue = struct {
    handle: NonNull(c.WGPUQueue),

    /// Drops this reference.
    pub fn deinit(self: Queue) void {
        c.wgpuQueueRelease(self.handle);
    }
    /// Submits finished command buffers (they stay valid; `deinit` them afterwards).
    pub fn submit(self: Queue, cmds: []const CommandBuffer) void {
        var handles: [16]c.WGPUCommandBuffer = undefined;
        std.debug.assert(cmds.len <= handles.len);
        for (cmds, 0..) |cb, i| handles[i] = cb.handle;
        c.wgpuQueueSubmit(self.handle, cmds.len, &handles);
    }
    /// Nanoseconds per timestamp tick (native only; the browser reports timestamps in nanoseconds, so 1).
    pub fn timestampPeriod(self: Queue) f32 {
        return if (is_wasm) 1.0 else c.wgpuQueueGetTimestampPeriod(self.handle);
    }
    /// Uploads `data` into `buf` at `offset` (offset and size must be multiples of 4).
    pub fn writeBuffer(self: Queue, buf: Buffer, offset: u64, data: []const u8) void {
        work.bytes_uploaded += data.len;
        c.wgpuQueueWriteBuffer(self.handle, buf.handle, offset, data.ptr, data.len);
    }
    /// Uploads `data` into a texture region.
    pub fn writeTexture(self: Queue, dst: TexelCopyTexture, data: []const u8, layout: TexelCopyBufferLayout, size: Extent3D) void {
        work.bytes_uploaded += data.len;
        const d = dst.toC();
        const l: c.WGPUTexelCopyBufferLayout = .{ .offset = layout.offset, .bytesPerRow = layout.bytes_per_row, .rowsPerImage = layout.rows_per_image };
        const s = extentToC(size);
        c.wgpuQueueWriteTexture(self.handle, &d, data.ptr, data.len, &l, &s);
    }
};

// ---------------------------------------------------------------- resources

/// GPU buffer.
pub const Buffer = struct {
    handle: NonNull(c.WGPUBuffer),

    /// Drops this reference.
    pub fn deinit(self: Buffer) void {
        fault.dropped();
        c.wgpuBufferRelease(self.handle);
    }
    /// Frees GPU memory immediately.
    pub fn destroy(self: Buffer) void {
        c.wgpuBufferDestroy(self.handle);
    }
    /// Size in bytes.
    pub fn size(self: Buffer) u64 {
        return c.wgpuBufferGetSize(self.handle);
    }
    /// Starts mapping; `cb` fires from `Instance.processEvents` / `Device.poll` (native) or the event loop (web).
    pub fn mapAsync(self: Buffer, mode: MapMode, offset: usize, len: usize, cb: MapCallback, ctx: ?*anyopaque) void {
        _ = c.wgpuBufferMapAsync(self.handle, @bitCast(mode), offset, len, .{
            .mode = c.WGPUCallbackMode_AllowProcessEvents,
            .callback = mapThunk,
            .userdata1 = @ptrCast(@constCast(cb)),
            .userdata2 = ctx,
        });
    }
    /// Blocking map (native only): maps then polls `device` until done.
    pub fn mapBlocking(self: Buffer, device: Device, mode: MapMode, offset: usize, len: usize) Error!void {
        if (is_wasm) @compileError("mapBlocking is native-only");
        const state = try Pending(MapStatus).create();
        const cb = struct {
            fn f(status: MapStatus, ctx: ?*anyopaque) void {
                const s: *Pending(MapStatus) = @ptrCast(@alignCast(ctx.?));
                _ = s.complete(status);
            }
        }.f;
        self.mapAsync(mode, offset, len, cb, state);
        const stalled = fault.stall();
        var spins: usize = 0;
        while (!state.isDone() or stalled) : (spins += 1) {
            if (spins > fault.spinLimit(100_000)) {
                _ = state.abandon();
                return error.Timeout;
            }
            if (!stalled) _ = device.poll(true);
        }
        if (state.take().? != .success) return error.MapFailed;
    }
    /// The mapped bytes as `[]const T` (after a successful map).
    pub fn mappedRange(self: Buffer, comptime T: type, offset: usize, count: usize) ?[]const T {
        const p = c.wgpuBufferGetConstMappedRange(self.handle, offset, count * @sizeOf(T)) orelse return null;
        return @as([*]const T, @ptrCast(@alignCast(p)))[0..count];
    }
    /// The writable mapped bytes as `[]T` (map-write or `mapped_at_creation`).
    pub fn mappedRangeMut(self: Buffer, comptime T: type, offset: usize, count: usize) ?[]T {
        const p = c.wgpuBufferGetMappedRange(self.handle, offset, count * @sizeOf(T)) orelse return null;
        return @as([*]T, @ptrCast(@alignCast(p)))[0..count];
    }
    /// Ends a mapping.
    pub fn unmap(self: Buffer) void {
        c.wgpuBufferUnmap(self.handle);
    }
};

/// A set of GPU queries (timestamps).
pub const QuerySet = struct {
    handle: NonNull(c.WGPUQuerySet),

    /// Drops this reference.
    pub fn deinit(self: QuerySet) void {
        fault.dropped();
        c.wgpuQuerySetRelease(self.handle);
    }
    /// Frees GPU memory immediately.
    pub fn destroy(self: QuerySet) void {
        c.wgpuQuerySetDestroy(self.handle);
    }
    /// Number of queries.
    pub fn count(self: QuerySet) u32 {
        return c.wgpuQuerySetGetCount(self.handle);
    }
};

/// GPU texture.
pub const Texture = struct {
    handle: NonNull(c.WGPUTexture),

    /// Drops this reference.
    pub fn deinit(self: Texture) void {
        fault.dropped();
        c.wgpuTextureRelease(self.handle);
    }
    /// Frees GPU memory immediately.
    pub fn destroy(self: Texture) void {
        c.wgpuTextureDestroy(self.handle);
    }
    /// Width in texels.
    pub fn width(self: Texture) u32 {
        return c.wgpuTextureGetWidth(self.handle);
    }
    /// Height in texels.
    pub fn height(self: Texture) u32 {
        return c.wgpuTextureGetHeight(self.handle);
    }
    /// Texel format.
    pub fn format(self: Texture) TextureFormat {
        return @fromBackingInt(c.wgpuTextureGetFormat(self.handle));
    }
    /// Creates a view (default descriptor = whole texture).
    pub fn createView(self: Texture, d: TextureViewDescriptor) Error!TextureView {
        if (fault.hit(.texture_view)) return error.CreateFailed;
        const cd: c.WGPUTextureViewDescriptor = .{
            .label = sv(d.label),
            .format = @backingInt(d.format),
            .dimension = @backingInt(d.dimension),
            .baseMipLevel = d.base_mip_level,
            .mipLevelCount = d.mip_level_count orelse undefined_u32,
            .baseArrayLayer = d.base_array_layer,
            .arrayLayerCount = d.array_layer_count orelse undefined_u32,
            .aspect = @backingInt(d.aspect),
            .usage = 0,
        };
        return .{ .handle = try made(c.wgpuTextureCreateView(self.handle, &cd)) };
    }
};

/// View of a texture.
pub const TextureView = struct {
    handle: NonNull(c.WGPUTextureView),
    /// Drops this reference.
    pub fn deinit(self: TextureView) void {
        fault.dropped();
        c.wgpuTextureViewRelease(self.handle);
    }
};

/// Sampler.
pub const Sampler = struct {
    handle: NonNull(c.WGPUSampler),
    /// Drops this reference.
    pub fn deinit(self: Sampler) void {
        fault.dropped();
        c.wgpuSamplerRelease(self.handle);
    }
};

/// Compiled WGSL module.
pub const ShaderModule = struct {
    handle: NonNull(c.WGPUShaderModule),
    /// Drops this reference.
    pub fn deinit(self: ShaderModule) void {
        fault.dropped();
        c.wgpuShaderModuleRelease(self.handle);
    }
};

/// Bind group layout.
pub const BindGroupLayout = struct {
    handle: NonNull(c.WGPUBindGroupLayout),
    /// Drops this reference.
    pub fn deinit(self: BindGroupLayout) void {
        fault.dropped();
        c.wgpuBindGroupLayoutRelease(self.handle);
    }
};

/// Bind group.
pub const BindGroup = struct {
    handle: NonNull(c.WGPUBindGroup),
    /// Drops this reference.
    pub fn deinit(self: BindGroup) void {
        fault.dropped();
        c.wgpuBindGroupRelease(self.handle);
    }
};

/// Pipeline layout.
pub const PipelineLayout = struct {
    handle: NonNull(c.WGPUPipelineLayout),
    /// Drops this reference.
    pub fn deinit(self: PipelineLayout) void {
        fault.dropped();
        c.wgpuPipelineLayoutRelease(self.handle);
    }
};

/// Render pipeline.
pub const RenderPipeline = struct {
    handle: NonNull(c.WGPURenderPipeline),
    /// Drops this reference.
    pub fn deinit(self: RenderPipeline) void {
        fault.dropped();
        c.wgpuRenderPipelineRelease(self.handle);
    }
    /// The auto-derived layout of group `index` (release with `deinit`).
    pub fn bindGroupLayout(self: RenderPipeline, index: u32) BindGroupLayout {
        fault.made(); // the layout's deinit counts as a drop
        return .{ .handle = c.wgpuRenderPipelineGetBindGroupLayout(self.handle, index).? };
    }
};

/// Compute pipeline.
pub const ComputePipeline = struct {
    handle: NonNull(c.WGPUComputePipeline),
    /// Drops this reference.
    pub fn deinit(self: ComputePipeline) void {
        fault.dropped();
        c.wgpuComputePipelineRelease(self.handle);
    }
    /// The auto-derived layout of group `index` (release with `deinit`).
    pub fn bindGroupLayout(self: ComputePipeline, index: u32) BindGroupLayout {
        fault.made(); // the layout's deinit counts as a drop
        return .{ .handle = c.wgpuComputePipelineGetBindGroupLayout(self.handle, index).? };
    }
};

// ---------------------------------------------------------------- command encoding

/// Finished command list.
pub const CommandBuffer = struct {
    handle: NonNull(c.WGPUCommandBuffer),
    /// Drops this reference.
    pub fn deinit(self: CommandBuffer) void {
        fault.dropped();
        c.wgpuCommandBufferRelease(self.handle);
    }
};

/// Records passes and copies.
pub const CommandEncoder = struct {
    handle: NonNull(c.WGPUCommandEncoder),

    /// Drops this reference.
    pub fn deinit(self: CommandEncoder) void {
        fault.dropped();
        c.wgpuCommandEncoderRelease(self.handle);
    }
    /// Begins a render pass; end it with `RenderPass.end` then `deinit`.
    pub fn beginRenderPass(self: CommandEncoder, d: RenderPassDescriptor) Error!RenderPass {
        if (fault.hit(.render_pass)) return error.CreateFailed;
        var tw: c.WGPUPassTimestampWrites = undefined;
        if (d.timestamp_writes) |w| tw = w.toC();
        var dsa: c.WGPURenderPassDepthStencilAttachment = undefined;
        if (d.depth_stencil) |x| dsa = x.toC();
        const cd: c.WGPURenderPassDescriptor = .{
            .label = sv(d.label),
            .colorAttachmentCount = d.color_attachments.len,
            .colorAttachments = @ptrCast(d.color_attachments.ptr),
            .depthStencilAttachment = if (d.depth_stencil != null) &dsa else null,
            .timestampWrites = if (d.timestamp_writes != null) &tw else null,
            .occlusionQuerySet = if (d.occlusion_query_set) |q| q.handle else null,
        };
        return .{ .handle = try made(c.wgpuCommandEncoderBeginRenderPass(self.handle, &cd)) };
    }
    /// Begins a compute pass; end it with `ComputePass.end` then `deinit`.
    pub fn beginComputePass(self: CommandEncoder, d: ComputePassDescriptor) Error!ComputePass {
        if (fault.hit(.compute_pass)) return error.CreateFailed;
        var tw: c.WGPUPassTimestampWrites = undefined;
        if (d.timestamp_writes) |w| tw = w.toC();
        const cd: c.WGPUComputePassDescriptor = .{ .label = sv(d.label), .timestampWrites = if (d.timestamp_writes != null) &tw else null };
        return .{ .handle = try made(c.wgpuCommandEncoderBeginComputePass(self.handle, &cd)) };
    }
    /// Writes `count` resolved query results (8 bytes each) from `first` into `dst` (needs `query_resolve`) at `dst_offset` (a multiple of 256).
    pub fn resolveQuerySet(self: CommandEncoder, qs: QuerySet, first: u32, count: u32, dst: Buffer, dst_offset: u64) void {
        c.wgpuCommandEncoderResolveQuerySet(self.handle, qs.handle, first, count, dst.handle, dst_offset);
    }
    /// Copies between buffers (offsets and size multiples of 4).
    pub fn copyBufferToBuffer(self: CommandEncoder, src: Buffer, src_offset: u64, dst: Buffer, dst_offset: u64, size: u64) void {
        c.wgpuCommandEncoderCopyBufferToBuffer(self.handle, src.handle, src_offset, dst.handle, dst_offset, size);
    }
    /// Copies a texture region into a buffer (rows aligned to 256 bytes).
    pub fn copyTextureToBuffer(self: CommandEncoder, src: TexelCopyTexture, dst: Buffer, layout: TexelCopyBufferLayout, size: Extent3D) void {
        const s = src.toC();
        const d: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = layout.offset, .bytesPerRow = layout.bytes_per_row, .rowsPerImage = layout.rows_per_image }, .buffer = dst.handle };
        const e = extentToC(size);
        c.wgpuCommandEncoderCopyTextureToBuffer(self.handle, &s, &d, &e);
    }
    /// Copies buffer contents into a texture region (rows aligned to 256 bytes).
    pub fn copyBufferToTexture(self: CommandEncoder, src: Buffer, layout: TexelCopyBufferLayout, dst: TexelCopyTexture, size: Extent3D) void {
        const s: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = layout.offset, .bytesPerRow = layout.bytes_per_row, .rowsPerImage = layout.rows_per_image }, .buffer = src.handle };
        const d = dst.toC();
        const e = extentToC(size);
        c.wgpuCommandEncoderCopyBufferToTexture(self.handle, &s, &d, &e);
    }
    /// Copies between textures.
    pub fn copyTextureToTexture(self: CommandEncoder, src: TexelCopyTexture, dst: TexelCopyTexture, size: Extent3D) void {
        const s = src.toC();
        const d = dst.toC();
        const e = extentToC(size);
        c.wgpuCommandEncoderCopyTextureToTexture(self.handle, &s, &d, &e);
    }
    /// Ends recording.
    pub fn finish(self: CommandEncoder) Error!CommandBuffer {
        if (fault.hit(.command_buffer)) return error.CreateFailed;
        return .{ .handle = try made(c.wgpuCommandEncoderFinish(self.handle, null)) };
    }
};

/// Records draw commands.
/// Not wrapped yet (added with a shim entry when a consumer needs one): setBlendConstant (with `BlendFactor.constant`),
/// insertDebugMarker, executeBundles.
pub const RenderPass = struct {
    handle: NonNull(c.WGPURenderPassEncoder),

    /// Drops this reference (after `end`).
    pub fn deinit(self: RenderPass) void {
        fault.dropped();
        c.wgpuRenderPassEncoderRelease(self.handle);
    }
    /// Ends the pass.
    pub fn end(self: RenderPass) void {
        c.wgpuRenderPassEncoderEnd(self.handle);
    }
    /// Opens a labelled group that frame-capture tools (RenderDoc, PIX) show; close it with `popDebugGroup` before `end`.
    pub fn pushDebugGroup(self: RenderPass, label: []const u8) void {
        c.wgpuRenderPassEncoderPushDebugGroup(self.handle, sv(label));
    }
    /// Closes the innermost debug group.
    pub fn popDebugGroup(self: RenderPass) void {
        c.wgpuRenderPassEncoderPopDebugGroup(self.handle);
    }
    /// Starts query `index` of the pass's `occlusion_query_set`: once resolved it is zero when no sample of the draws until
    /// `endOcclusionQuery` passed the depth and stencil tests, and nonzero otherwise (a count or 1, as the implementation has it).
    /// Queries do not nest, and a pass writes each query once.
    pub fn beginOcclusionQuery(self: RenderPass, index: u32) void {
        c.wgpuRenderPassEncoderBeginOcclusionQuery(self.handle, index);
    }
    /// Ends the open occlusion query.
    pub fn endOcclusionQuery(self: RenderPass) void {
        c.wgpuRenderPassEncoderEndOcclusionQuery(self.handle);
    }
    /// Writes a timestamp into query `index` of `qs` when the GPU reaches this point of the pass; needs the
    /// `timestamp_query_inside_passes` feature (native tier). The pass must write nothing else into that query. On a device without
    /// the feature it is a validation error and records nothing; a build that can never have it (`Feature.possible`) records nothing.
    pub fn writeTimestamp(self: RenderPass, qs: QuerySet, index: u32) void {
        if (comptime !Feature.timestamp_query_inside_passes.possible()) return;
        wgz_port.ext.renderPassWriteTimestamp(self.handle, qs.handle, index);
    }
    /// Writes `bytes` at `offset` of the pass's immediates, which the draws after it read through `var<immediate>`; both multiples
    /// of 4, inside `max_immediate_size`. The bytes stay set for the rest of the pass, across pipelines. Needs the `immediates`
    /// feature: without it this is a validation error and sets nothing; a build that can never have it (`Feature.possible`) sets
    /// nothing.
    pub fn setImmediates(self: RenderPass, offset: u32, bytes: []const u8) void {
        if (comptime !Feature.immediates.possible()) return;
        c.wgpuRenderPassEncoderSetImmediates(self.handle, offset, bytes.ptr, bytes.len);
    }
    /// Selects the pipeline.
    pub fn setPipeline(self: RenderPass, p: RenderPipeline) void {
        c.wgpuRenderPassEncoderSetPipeline(self.handle, p.handle);
    }
    /// Binds a group (no dynamic offsets).
    pub fn setBindGroup(self: RenderPass, index: u32, g: BindGroup) void {
        c.wgpuRenderPassEncoderSetBindGroup(self.handle, index, g.handle, 0, null);
    }
    /// Binds a vertex buffer range.
    pub fn setVertexBuffer(self: RenderPass, slot: u32, b: Buffer, offset: u64, size: u64) void {
        c.wgpuRenderPassEncoderSetVertexBuffer(self.handle, slot, b.handle, offset, size);
    }
    /// Binds an index buffer range.
    pub fn setIndexBuffer(self: RenderPass, b: Buffer, format: IndexFormat, offset: u64, size: u64) void {
        c.wgpuRenderPassEncoderSetIndexBuffer(self.handle, b.handle, @backingInt(format), offset, size);
    }
    /// Sets the viewport.
    pub fn setViewport(self: RenderPass, x: f32, y: f32, w: f32, h: f32, min_depth: f32, max_depth: f32) void {
        c.wgpuRenderPassEncoderSetViewport(self.handle, x, y, w, h, min_depth, max_depth);
    }
    /// Sets the stencil reference value used by the stencil compare and `.replace` operations of later draws (default 0).
    pub fn setStencilReference(self: RenderPass, reference: u32) void {
        c.wgpuRenderPassEncoderSetStencilReference(self.handle, reference);
    }
    /// Sets the scissor rectangle.
    pub fn setScissorRect(self: RenderPass, x: u32, y: u32, w: u32, h: u32) void {
        c.wgpuRenderPassEncoderSetScissorRect(self.handle, x, y, w, h);
    }
    /// Draws non-indexed primitives.
    pub fn draw(self: RenderPass, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) void {
        work.draws += 1;
        work.instances += instance_count;
        c.wgpuRenderPassEncoderDraw(self.handle, vertex_count, instance_count, first_vertex, first_instance);
    }
    /// Draws indexed primitives.
    pub fn drawIndexed(self: RenderPass, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void {
        work.draws += 1;
        work.instances += instance_count;
        c.wgpuRenderPassEncoderDrawIndexed(self.handle, index_count, instance_count, first_index, base_vertex, first_instance);
    }
    /// Draws with the arguments the GPU reads from `b` (usage `indirect`) at `offset`, a multiple of 4: vertex count, instance count,
    /// first vertex and first instance, as `u32`s. A nonzero first instance draws nothing unless the device has
    /// `indirect_first_instance`.
    pub fn drawIndirect(self: RenderPass, b: Buffer, offset: u64) void {
        work.draws += 1;
        c.wgpuRenderPassEncoderDrawIndirect(self.handle, b.handle, offset);
    }
    /// Draws indexed primitives with the arguments the GPU reads from `b` (usage `indirect`) at `offset`, a multiple of 4: index
    /// count, instance count, first index (`u32`), base vertex (`i32`) and first instance (`u32`). A nonzero first instance draws
    /// nothing unless the device has `indirect_first_instance`.
    pub fn drawIndexedIndirect(self: RenderPass, b: Buffer, offset: u64) void {
        work.draws += 1;
        c.wgpuRenderPassEncoderDrawIndexedIndirect(self.handle, b.handle, offset);
    }
    /// `count` draws in one call, each record as `drawIndirect` reads one, packed from `offset` of `b`; `count` at most
    /// `Device.nativeLimits().max_multi_draw_count`. Needs `multi_draw_indirect` (native tier): without it this is a validation error
    /// and draws nothing; a build that can never have it (`Feature.possible`) draws nothing.
    pub fn multiDrawIndirect(self: RenderPass, b: Buffer, offset: u64, count: u32) void {
        if (comptime !Feature.multi_draw_indirect.possible()) return;
        work.draws += 1;
        wgz_port.ext.renderPassMultiDrawIndirect(self.handle, b.handle, offset, count);
    }
    /// As `multiDrawIndirect`, of indexed draws, each record as `drawIndexedIndirect` reads one.
    pub fn multiDrawIndexedIndirect(self: RenderPass, b: Buffer, offset: u64, count: u32) void {
        if (comptime !Feature.multi_draw_indirect.possible()) return;
        work.draws += 1;
        wgz_port.ext.renderPassMultiDrawIndexedIndirect(self.handle, b.handle, offset, count);
    }
    /// As `multiDrawIndirect` of `max_count` records, drawing as many of them as the `u32` at `count_offset` of `count_buffer`
    /// (usage `indirect`) says when the GPU reads it. Needs `multi_draw_indirect_count` (native tier), as `multiDrawIndirect` needs
    /// its feature.
    pub fn multiDrawIndirectCount(self: RenderPass, b: Buffer, offset: u64, count_buffer: Buffer, count_offset: u64, max_count: u32) void {
        if (comptime !Feature.multi_draw_indirect_count.possible()) return;
        work.draws += 1;
        wgz_port.ext.renderPassMultiDrawIndirectCount(self.handle, b.handle, offset, count_buffer.handle, count_offset, max_count);
    }
    /// As `multiDrawIndirectCount`, of indexed draws.
    pub fn multiDrawIndexedIndirectCount(self: RenderPass, b: Buffer, offset: u64, count_buffer: Buffer, count_offset: u64, max_count: u32) void {
        if (comptime !Feature.multi_draw_indirect_count.possible()) return;
        work.draws += 1;
        wgz_port.ext.renderPassMultiDrawIndexedIndirectCount(self.handle, b.handle, offset, count_buffer.handle, count_offset, max_count);
    }
};

/// Records compute dispatches.
pub const ComputePass = struct {
    handle: NonNull(c.WGPUComputePassEncoder),

    /// Drops this reference (after `end`).
    pub fn deinit(self: ComputePass) void {
        fault.dropped();
        c.wgpuComputePassEncoderRelease(self.handle);
    }
    /// Ends the pass.
    pub fn end(self: ComputePass) void {
        c.wgpuComputePassEncoderEnd(self.handle);
    }
    /// Writes a timestamp into query `index` of `qs` when the GPU reaches this point of the pass; needs the
    /// `timestamp_query_inside_passes` feature (native tier). The pass must write nothing else into that query. On a device without
    /// the feature it is a validation error and records nothing; a build that can never have it (`Feature.possible`) records nothing.
    pub fn writeTimestamp(self: ComputePass, qs: QuerySet, index: u32) void {
        if (comptime !Feature.timestamp_query_inside_passes.possible()) return;
        wgz_port.ext.computePassWriteTimestamp(self.handle, qs.handle, index);
    }
    /// Writes `bytes` at `offset` of the pass's immediates, which the dispatches after it read through `var<immediate>`; as
    /// `RenderPass.setImmediates`.
    pub fn setImmediates(self: ComputePass, offset: u32, bytes: []const u8) void {
        if (comptime !Feature.immediates.possible()) return;
        c.wgpuComputePassEncoderSetImmediates(self.handle, offset, bytes.ptr, bytes.len);
    }
    /// Selects the pipeline.
    pub fn setPipeline(self: ComputePass, p: ComputePipeline) void {
        c.wgpuComputePassEncoderSetPipeline(self.handle, p.handle);
    }
    /// Binds a group (no dynamic offsets).
    pub fn setBindGroup(self: ComputePass, index: u32, g: BindGroup) void {
        c.wgpuComputePassEncoderSetBindGroup(self.handle, index, g.handle, 0, null);
    }
    /// Dispatches `x * y * z` workgroups.
    pub fn dispatchWorkgroups(self: ComputePass, x: u32, y: u32, z: u32) void {
        c.wgpuComputePassEncoderDispatchWorkgroups(self.handle, x, y, z);
    }
    /// Dispatches the workgroup counts the GPU reads from `b` (usage `indirect`) at `offset`, a multiple of 4: three `u32`s. A count
    /// above `maxComputeWorkgroupsPerDimension` dispatches nothing.
    pub fn dispatchWorkgroupsIndirect(self: ComputePass, b: Buffer, offset: u64) void {
        c.wgpuComputePassEncoderDispatchWorkgroupsIndirect(self.handle, b.handle, offset);
    }
};

// ---------------------------------------------------------------- layout assertions

comptime {
    const pairs = .{
        .{ BindGroupLayoutEntry, c.WGPUBindGroupLayoutEntry },
        .{ BufferBindingLayout, c.WGPUBufferBindingLayout },
        .{ SamplerBindingLayout, c.WGPUSamplerBindingLayout },
        .{ TextureBindingLayout, c.WGPUTextureBindingLayout },
        .{ StorageTextureBindingLayout, c.WGPUStorageTextureBindingLayout },
        .{ BindGroupEntry, c.WGPUBindGroupEntry },
        .{ VertexAttribute, c.WGPUVertexAttribute },
        .{ VertexBufferLayout, c.WGPUVertexBufferLayout },
        .{ BlendComponent, c.WGPUBlendComponent },
        .{ BlendState, c.WGPUBlendState },
        .{ ColorTargetState, c.WGPUColorTargetState },
        .{ RenderPassColorAttachment, c.WGPURenderPassColorAttachment },
        .{ Extent3D, c.WGPUExtent3D },
        .{ Origin3D, c.WGPUOrigin3D },
        .{ Color, c.WGPUColor },
    };
    for (pairs) |p| {
        if (@sizeOf(p[0]) != @sizeOf(p[1]) or @alignOf(p[0]) != @alignOf(p[1]))
            @compileError("layout mismatch between " ++ @typeName(p[0]) ++ " and " ++ @typeName(p[1]));
        const zf = @typeInfo(p[0]).@"struct".field_names;
        const cf = @typeInfo(p[1]).@"struct".field_names;
        if (zf.len != cf.len) @compileError("field count mismatch: " ++ @typeName(p[0]));
        for (zf, cf) |a, b| {
            if (@offsetOf(p[0], a) != @offsetOf(p[1], b))
                @compileError("offset mismatch in " ++ @typeName(p[0]) ++ "." ++ a);
        }
    }
}
