//! What the port's core and its backends share (`docs/design/d3d12-backend.md`, "Core and backends"): the error set every backend
//! call maps its failures into, and the backend objects the core holds. Each object is a union over the backends compiled in, and
//! every call dispatches with `switch (x) { inline else => |*b| b.f(...) }`: with one backend the union has one field and the
//! switch folds, so there is no vtable. What exists once per backend at the same time (`Instances`, a window's `Surface`) is a
//! struct with an optional field per backend instead, and an adapter points at the instance it came from. The core validates, counts references, keeps serials and state, and calls these; nothing
//! here takes a lock or reports an error to the user.
//!
//! `Backend` names every backend; a backend that is not compiled in (`compiled`) has `noreturn` in each union, so no prong of
//! it is analysed. A Vulkan half is written `if (has_vulkan) T else noreturn`, so a build without Vulkan never evaluates `T`
//! (several are aliases of `vk_c` types, which such a build does not have). D3D12 is built slice by slice (`docs/design/d3d12-backend.md`, "Slices"): an object it does not make yet is
//! `noreturn` in its union too (`makes`). A call about an object therefore dispatches on that object, and a device call that only
//! such an object can lead to is left out of that backend's prong.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const build_backends = @import("port_backends");
const events = @import("events.zig");
const format = @import("format.zig");
const shader = @import("shader.zig");
const texture = @import("texture.zig");
const adapter_mod = @import("adapter.zig");
const state = @import("state.zig");
const layout = @import("layout.zig");
const bind_group = @import("bind_group.zig");
const render_pipeline = @import("render_pipeline.zig");
const surface = @import("surface.zig");
const vk_instance = @import("vulkan/instance.zig");
const vk_adapter = @import("vulkan/adapter.zig");
const vk_device = @import("vulkan/device.zig");
const vk_buffer = @import("vulkan/buffer.zig");
const vk_texture = @import("vulkan/texture.zig");
const vk_sampler = @import("vulkan/sampler.zig");
const vk_layout = @import("vulkan/layout.zig");
const vk_bind_group = @import("vulkan/bind_group.zig");
const vk_pipeline = @import("vulkan/pipeline.zig");
const vk_surface = @import("vulkan/surface.zig");
const vk_commands = @import("vulkan/commands.zig");
const d3d_instance = @import("d3d12/instance.zig");
const d3d_adapter = @import("d3d12/adapter.zig");
const d3d_device = @import("d3d12/device.zig");
const d3d_surface = @import("d3d12/surface.zig");

const Allocator = std.mem.Allocator;

/// Every way a backend call the port makes can fail: Vulkan's `VkResult` errors (`vk.check`), and D3D12's `HRESULT`s mapped into
/// the same names (`d3d12.check`). `PoolFull` is a descriptor pool or heap with no room left for a request.
pub const Error = error{ OutOfHostMemory, OutOfDeviceMemory, DeviceLost, SurfaceLost, OutOfDate, Timeout, NotReady, PoolFull, Unknown };

/// The port's backends, compiled in or not (`compiled`).
pub const Backend = enum { vulkan, d3d12 };

/// Why each backend's enumeration failed (`Instances.enumerate`), null for one that enumerated or is not running.
pub const EnumerationFailures = std.EnumArray(Backend, ?anyerror);

/// Whether the Vulkan backend is compiled in (`-Dgpu-backends`; the port's own test legs always build it).
pub const has_vulkan = build_backends.vulkan;

/// Whether the D3D12 backend is compiled in (`-Dgpu-backends`; the port's own test legs always build it).
pub const has_d3d12 = build_backends.d3d12;

comptime {
    if (!has_vulkan and !has_d3d12) @compileError("the port needs a backend");
}

/// The backends compiled in, in `Backend` order.
pub const compiled: []const Backend = if (has_vulkan and has_d3d12) &.{ .vulkan, .d3d12 } else if (has_d3d12) &.{.d3d12} else &.{.vulkan};

/// Whether `backend` is compiled in.
fn isCompiled(comptime backend: Backend) bool {
    return std.mem.indexOfScalar(Backend, compiled, backend) != null;
}

/// `T`, the type of a D3D12 half, when the D3D12 backend is compiled in; `noreturn` otherwise.
fn D3d(comptime T: type) type {
    return if (has_d3d12) T else noreturn;
}

/// Whether `backend` makes objects of `Kind`, one of the unions below: false for a backend not compiled in, and for an object
/// whose D3D12 slice has not landed.
fn makes(comptime Kind: type, comptime backend: Backend) bool {
    return @FieldType(Kind, @tagName(backend)) != noreturn;
}

/// Whether `backend`'s device has the call `name`: a D3D12 call whose slice has not landed is not declared, and the dispatchers of
/// calls an object the backend does make can lead to leave it out (`syncBuffer` on D3D12, say).
fn builds(comptime backend: Backend, comptime name: []const u8) bool {
    return @hasDecl(@FieldType(Device, @tagName(backend)), name);
}

/// The objects D3D12 makes slice by slice (`docs/design/d3d12-backend.md`, "Slices"); `noreturn` in its half until its slice lands.
const d3d12_objects = [_]type{ Buffer, Texture, TextureView, Sampler, ShaderModule, QuerySet, Semaphore, BindGroupLayout, PipelineLayout, BindGroup, BindGroupScratch, ComputePipeline, RenderPipeline, SurfaceCaps, Swapchain, BufferScope };

test "build.zig lets D3D12 be the only backend exactly when it makes every object" {
    // Before, those unions have no backend that makes them in such a build, so they hold no value and the core's code over them
    // does not compile (Zig 0.17.1 crashes on `.?` of an optional of such a type); `build.zig` builds no port then.
    if (!has_d3d12) return error.SkipZigTest;
    var all = true;
    inline for (d3d12_objects) |T| all = all and makes(T, .d3d12);
    try std.testing.expectEqual(all, build_backends.d3d12_alone);
}

/// The backend `requestAdapter`'s `backendType` names, or null when the port was not built with it.
pub fn backendOf(backend: c.WGPUBackendType) ?Backend {
    if (has_vulkan and backend == c.WGPUBackendType_Vulkan) return .vulkan;
    if (has_d3d12 and backend == c.WGPUBackendType_D3D12) return .d3d12;
    return null;
}

/// Whether a backend the port was built with is `backend` (`requestAdapter`'s `backendType`).
pub fn offers(backend: c.WGPUBackendType) bool {
    return backendOf(backend) != null;
}

/// The name of `backend` in messages.
pub fn backendName(backend: Backend) []const u8 {
    return switch (backend) {
        .vulkan => "Vulkan",
        .d3d12 => "D3D12",
    };
}

/// The backends compiled in, named for messages ("Vulkan and D3D12").
pub const built_with: []const u8 = blk: {
    var names: []const u8 = "";
    for (compiled, 0..) |b, i| names = names ++ (if (i == 0) "" else " and ") ++ backendName(b);
    break :blk names;
};

/// Where each backend's entry points come from; a backend whose source is null is not brought up.
pub const Source = struct {
    /// The system's Vulkan loader (opened at runtime), or a test double (`vulkan/fake_vk.zig`).
    vulkan: ?(if (has_vulkan) vk_instance.Source else noreturn) = null,
    /// The system's `d3d12.dll` and `dxgi.dll` (loaded at runtime), or a test double (`d3d12/fake_d3d12.zig`).
    d3d12: ?D3d(d3d_instance.Source) = null,

    /// Every backend compiled in, from the system.
    pub const system: Source = .{ .vulkan = if (has_vulkan) .system else null, .d3d12 = if (has_d3d12) .system else null };

    /// Test builds only: the Vulkan fake started with one device that has every feature the backend reports
    /// (`fake_vk.startEveryFeature`), for the suites outside the port (`port.testing`).
    pub fn everyFeature() Source {
        if (comptime !@import("builtin").is_test) @compileError("hal.Source.everyFeature is for test builds");
        return @import("vulkan/fake_vk.zig").startEveryFeature();
    }
};

/// Which backends bring up their validation: Vulkan's validation layer (`WGZ_VK_VALIDATION=1`), D3D12's debug layer
/// (`WGZ_D3D12_DEBUG=1`). Vulkan's comes on only where it is installed; D3D12 asked for its debug layer where it is not
/// installed is unavailable, saying so.
pub const Validation = struct {
    vulkan: bool = false,
    d3d12: bool = false,
};

/// A copy between a buffer and a texture: `extent` at `region` of the texture, the buffer's data at `offset` in rows of
/// `row_texels` texels and images of `image_rows` rows (zero meaning tightly packed).
pub const BufferTextureCopy = struct {
    region: texture.TexelRegion,
    extent: texture.Triple,
    offset: u64,
    row_texels: u32,
    image_rows: u32,
};

/// A shader module's payloads, of which the backend takes its own: Vulkan the SPIR-V `words` (on its 1.1 path `words_1_1`, unless
/// empty), D3D12 the `dxil` containers (one per entry point, in the reflection's order).
pub const ShaderSource = struct {
    words: []const u32,
    words_1_1: []const u32 = &.{},
    dxil: ?[]const abi.WgzDxilEntry,
};

/// An entry point of a shader module: its name, and its place in the reflection's order.
pub const EntryRef = struct {
    name: [:0]const u8,
    index: usize,
};

/// Where a buffer's memory should live.
pub const MemoryClass = enum {
    device_local,
    /// `MAP_READ`: the CPU reads what the GPU wrote.
    readback,
    /// `MAP_WRITE` and staging: the CPU writes, the GPU reads.
    upload,
};

/// Which way a host-visible range that is not coherent is brought up to date: the CPU's writes out to the GPU, or the GPU's in.
pub const HostSync = enum { flush, invalidate };

/// What a backend's bring-up gives: its running instance, or why there is none.
pub fn Started(comptime Live: type) type {
    return union(enum) {
        live: Live,
        unavailable: events.Message,
    };
}

/// The instance of each backend compiled in: running, unavailable with the reason, or null when its source was null. Each
/// adapter points at its backend's instance, so the value stays where `bringUp` put it until `destroy`.
pub const Instances = struct {
    vulkan: ?(if (has_vulkan) Started(vk_instance.Instance) else noreturn) = null,
    d3d12: ?D3d(Started(d3d_instance.Instance)) = null,

    fn LiveOf(comptime b: Backend) type {
        return @FieldType(@typeInfo(@FieldType(Instances, @tagName(b))).optional.child, "live");
    }

    /// Brings up each backend `source` names, with its validation if `validation` asks for it and it is there. Allocates only
    /// temporarily, from `gpa`.
    pub fn bringUp(gpa: Allocator, source: Source, validation: Validation) Instances {
        var self: Instances = .{};
        inline for (compiled) |b| {
            if (@field(source, @tagName(b))) |s| @field(self, @tagName(b)) = LiveOf(b).bringUp(gpa, s, @field(validation, @tagName(b)));
        }
        return self;
    }

    /// Ends every running instance. Every adapter's device is gone.
    pub fn destroy(self: *Instances) void {
        inline for (compiled) |b| {
            if (@field(self, @tagName(b))) |*s| switch (s.*) {
                .live => |*l| l.destroy(),
                .unavailable => {},
            };
        }
    }

    /// The running instance of `b`, or null.
    fn live(self: *const Instances, comptime b: Backend) ?*const LiveOf(b) {
        if (@field(self, @tagName(b))) |*s| return switch (s.*) {
            .live => |*l| l,
            .unavailable => null,
        };
        return null;
    }

    /// Whether `backend` is running.
    pub fn isLive(self: *const Instances, backend: Backend) bool {
        return switch (backend) {
            inline else => |b| if (comptime isCompiled(b)) self.live(b) != null else false,
        };
    }

    /// Whether any backend is running.
    pub fn anyLive(self: *const Instances) bool {
        inline for (compiled) |b| if (self.live(b) != null) return true;
        return false;
    }

    /// Why `backend` (null: the first backend) is not running: its bring-up's reason, or that it was not brought up.
    pub fn whyNot(self: *const Instances, backend: ?Backend) events.Message {
        const want = backend orelse compiled[0];
        inline for (compiled) |b| {
            if (b == want) if (@field(self, @tagName(b))) |s| switch (s) {
                .unavailable => |m| return m,
                .live => {},
            };
        }
        return .print("the {s} backend was not brought up", .{backendName(want)});
    }

    /// The adapters of every running backend, in `Backend` order, allocated from `gpa` (the caller frees the slice). A backend
    /// whose enumeration fails gives none and its error is in `failed`, so it takes no other backend's adapters with it; only
    /// running out of host memory fails the whole list.
    pub fn enumerate(self: *const Instances, gpa: Allocator, failed: *EnumerationFailures) Allocator.Error![]Adapter {
        var list: std.ArrayList(Adapter) = .empty;
        errdefer list.deinit(gpa);
        failed.* = .initFill(null);
        inline for (compiled) |b| if (self.live(b)) |l| {
            const kept = list.items.len;
            l.enumerate(gpa, Adapter, &list) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                list.shrinkRetainingCapacity(kept);
                failed.set(b, e);
            };
        };
        return list.toOwnedSlice(gpa);
    }

    /// The surface of the window `desc`'s chain names in each running backend that can make one, or null when none can.
    pub fn createSurface(self: *const Instances, desc: ?*const c.WGPUSurfaceDescriptor) ?Surface {
        var made: Surface = .{};
        var any = false;
        inline for (compiled) |b| if (self.live(b)) |l| {
            @field(made, @tagName(b)) = l.createSurface(desc);
            any = any or @field(made, @tagName(b)) != null;
        };
        return if (any) made else null;
    }

    /// Destroys a surface no swapchain is left on.
    pub fn destroySurface(self: *const Instances, s: Surface) void {
        inline for (compiled) |b| if (@field(s, @tagName(b))) |target| self.live(b).?.destroySurface(target);
    }
};

/// A window's surface in each backend that could make one.
pub const Surface = struct {
    vulkan: ?(if (has_vulkan) vk_surface.Target else noreturn) = null,
    d3d12: ?D3d(d3d_instance.Target) = null,

    /// A new reference to the DXGI composition swapchain of a composition surface (D3D12's), or null: before a configure made it,
    /// and for a window's surface.
    pub fn compositionSwapChain(self: *const Surface) ?*anyopaque {
        if (comptime !has_d3d12) return null;
        return d3d_surface.compositionChain(self.d3d12 orelse return null);
    }

    /// Whether it is a composition surface (D3D12's, with no window).
    pub fn composition(self: *const Surface) bool {
        // One line: a build without D3D12 answers false on the line the D3D12 builds cover, not on one of its own.
        return has_d3d12 and (self.d3d12 orelse return false).composition();
    }

    /// Sets a composition surface's scale, which its swapchain takes by the next acquire; nothing for a window's surface.
    pub fn setCompositionScale(self: *const Surface, x: f32, y: f32) void {
        if (comptime !has_d3d12) return;
        d3d_surface.setScale(self.d3d12 orelse return, x, y);
    }
};

/// An enumerated adapter: a physical device and what the backend read from it.
pub const Adapter = union(Backend) {
    vulkan: (if (has_vulkan) vk_adapter.Adapter else noreturn),
    d3d12: D3d(d3d_adapter.Adapter),

    /// What adapter selection weighs.
    pub fn candidate(self: *const Adapter) adapter_mod.Candidate {
        return switch (self.*) {
            inline else => |*b| b.candidate(),
        };
    }

    /// What `wgpuAdapterGetInfo` reports.
    pub fn identity(self: *const Adapter) adapter_mod.Identity {
        return switch (self.*) {
            inline else => |*b| b.identity(),
        };
    }

    /// The features it reports.
    pub fn features(self: *const Adapter) adapter_mod.FeatureSet {
        return switch (self.*) {
            inline else => |*b| b.features(),
        };
    }

    /// The limits it offers.
    pub fn limits(self: *const Adapter) adapter_mod.Limits {
        return switch (self.*) {
            inline else => |*b| b.limits(),
        };
    }

    /// What it offers of each format.
    pub fn formats(self: *const Adapter) format.Formats {
        return switch (self.*) {
            inline else => |*b| b.formats(),
        };
    }

    /// The most draws one multi-draw may make, where it reports `multi_draw_indirect`.
    pub fn maxMultiDrawCount(self: *const Adapter) u32 {
        return switch (self.*) {
            inline else => |*b| b.maxMultiDrawCount(),
        };
    }

    /// Nanoseconds per timestamp tick.
    pub fn timestampPeriod(self: *const Adapter) f32 {
        return switch (self.*) {
            inline else => |*b| b.timestampPeriod(),
        };
    }

    /// The name of the first device feature a shader module that needs `needs` lacks here, or null.
    pub fn shaderLacks(self: *const Adapter, needs: shader.Needs) ?[]const u8 {
        return switch (self.*) {
            inline else => |*b| b.shaderLacks(needs),
        };
    }

    /// What a device of the adapter lacks to present to a surface at all (Vulkan: `VK_KHR_swapchain`), or null when it can.
    pub fn presentLack(self: *const Adapter) ?[]const u8 {
        return switch (self.*) {
            inline else => |*b| b.presentLack(),
        };
    }

    /// What `s` offers this adapter, or null when it cannot present to it (or `s` has no surface in its backend).
    pub fn surfaceCaps(self: *const Adapter, s: *const Surface) ?surface.Caps {
        return switch (self.*) {
            inline else => |*b, tag| {
                const target = @field(s.*, @tagName(tag)) orelse return null;
                return b.surfaceCaps(target);
            },
        };
    }

    /// The size of the window of `s` now; `surfaceCaps` found a surface in the adapter's backend.
    pub fn currentExtent(self: *const Adapter, s: *const Surface) surface.Now {
        return switch (self.*) {
            inline else => |*b, tag| {
                const target = @field(s.*, @tagName(tag)).?;
                return b.currentExtent(target);
            },
        };
    }
};

/// A buffer and its memory.
pub const Buffer = union(Backend) {
    vulkan: (if (has_vulkan) vk_buffer.Buffer else noreturn),
    d3d12: D3d(d3d_device.Buffer),

    /// The CPU's view of the buffer's bytes, or null when its memory is not host-visible.
    pub fn mapped(self: *const Buffer) ?[*]u8 {
        return switch (self.*) {
            inline else => |*b| b.mapped(),
        };
    }

    /// Whether the CPU's and the GPU's views of a host-visible buffer agree without `Device.syncBuffer`.
    pub fn coherent(self: *const Buffer) bool {
        return switch (self.*) {
            inline else => |*b| b.coherent(),
        };
    }
};

/// A texture's image and its memory, or a swapchain's image.
pub const Texture = union(Backend) {
    vulkan: (if (has_vulkan) vk_texture.Texture else noreturn),
    d3d12: D3d(d3d_device.Texture),

    /// Whether the device made it (and frees it), as opposed to a swapchain image it only names.
    pub fn owned(self: *const Texture) bool {
        return switch (self.*) {
            inline else => |*b| b.owned(),
        };
    }
};

/// A texture view.
pub const TextureView = union(Backend) { vulkan: (if (has_vulkan) vk_texture.TextureView else noreturn), d3d12: D3d(d3d_device.TextureView) };

/// A sampler.
pub const Sampler = union(Backend) { vulkan: (if (has_vulkan) vk_sampler.Sampler else noreturn), d3d12: D3d(d3d_device.Sampler) };

/// A shader module.
pub const ShaderModule = union(Backend) { vulkan: (if (has_vulkan) vk_device.ShaderModule else noreturn), d3d12: D3d(d3d_device.ShaderModule) };

/// What a query set's queries count: timestamps, or the samples that pass the depth and stencil tests (occlusion).
pub const QueryType = enum { timestamp, occlusion };

/// A query set's queries.
pub const QuerySet = union(Backend) { vulkan: (if (has_vulkan) vk_device.QuerySet else noreturn), d3d12: D3d(d3d_device.QuerySet) };

/// A command buffer: recording, or handed to the queue.
pub const Commands = union(Backend) { vulkan: (if (has_vulkan) vk_device.Commands else noreturn), d3d12: D3d(d3d_device.Commands) };

/// Something a submission waits on or signals for the presentation engine (Vulkan: a binary semaphore).
pub const Semaphore = union(Backend) { vulkan: (if (has_vulkan) vk_device.Semaphore else noreturn), d3d12: D3d(d3d_device.Semaphore) };

/// A bind group layout.
pub const BindGroupLayout = union(Backend) { vulkan: (if (has_vulkan) vk_layout.BindGroupLayout else noreturn), d3d12: D3d(d3d_device.BindGroupLayout) };

/// A pipeline layout.
pub const PipelineLayout = union(Backend) { vulkan: (if (has_vulkan) vk_layout.PipelineLayout else noreturn), d3d12: D3d(d3d_device.PipelineLayout) };

/// A bind group's descriptors.
pub const BindGroup = union(Backend) { vulkan: (if (has_vulkan) vk_bind_group.BindGroup else noreturn), d3d12: D3d(d3d_device.BindGroup) };

/// What writing a bind group needs that is allocated before the device mutex is taken.
pub const BindGroupScratch = union(Backend) { vulkan: (if (has_vulkan) vk_bind_group.Scratch else noreturn), d3d12: D3d(d3d_device.BindGroupScratch) };

/// A compute pipeline.
pub const ComputePipeline = union(Backend) { vulkan: (if (has_vulkan) vk_pipeline.Pipeline else noreturn), d3d12: D3d(d3d_device.ComputePipeline) };

/// A render pipeline.
pub const RenderPipeline = union(Backend) { vulkan: (if (has_vulkan) vk_pipeline.Pipeline else noreturn), d3d12: D3d(d3d_device.RenderPipeline) };

/// What a surface reported that configuring it needs.
pub const SurfaceCaps = union(Backend) {
    vulkan: (if (has_vulkan) vk_surface.Caps else noreturn),
    d3d12: D3d(d3d_device.SurfaceCaps),

    /// The swapchain size for a surface configured `width` by `height` (none for a window with no area).
    pub fn extent(self: *const SurfaceCaps, width: u32, height: u32) surface.Extent {
        return switch (self.*) {
            inline else => |*b| b.extent(width, height),
        };
    }
};

/// A swapchain and its images.
pub const Swapchain = union(Backend) {
    vulkan: (if (has_vulkan) vk_surface.Swapchain else noreturn),
    d3d12: D3d(d3d_device.Swapchain),

    /// Whether its images can be cleared, so that a frame nothing drew into is zero-filled before it is shown.
    pub fn canClear(self: *const Swapchain) bool {
        return switch (self.*) {
            inline else => |*b| b.canClear(),
        };
    }

    /// Image `index`, as the image of a surface texture.
    pub fn image(self: *const Swapchain, index: u32) Texture {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Texture, @tagName(tag), b.image(index)),
        };
    }

    /// What the present submission of image `index` signals and the present waits on.
    pub fn renderDone(self: *const Swapchain, index: u32) Semaphore {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Semaphore, @tagName(tag), b.renderDone(index)),
        };
    }
};

/// An indirect draw as a backend records it: `max` records packed from `offset` of `buffer` (`indexed` ones or not), each led by
/// the pipeline's `drawConstantWords` when `constants`, of which a `count` says how many are drawn, at most `max`. `B` is the
/// buffer type: the union's, or a backend's own.
pub fn IndirectDrawOf(comptime B: type) type {
    return struct {
        buffer: *const B,
        offset: u64,
        indexed: bool,
        constants: bool,
        max: u32 = 1,
        count: ?struct { buffer: *const B, offset: u64 } = null,
    };
}

/// An indirect draw of the core's buffers (`Device.drawIndirect`).
pub const IndirectDraw = IndirectDrawOf(Buffer);

/// The words of system constants each argument record of an indirect draw with `p` must lead with: D3D12's first vertex and first
/// instance where the vertex shader reads `vertex_index` or `instance_index` (the indirect pre-pass writes them), else 0.
pub fn drawConstantWords(p: *const RenderPipeline) u32 {
    return switch (p.*) {
        .vulkan => 0,
        inline .d3d12 => |x, tag| if (comptime makes(RenderPipeline, tag)) @as(u32, if (x.draw_constants != null) 2 else 0) else unreachable,
    };
}

/// The words of system constants each argument record of an indirect dispatch with `p` must lead with: D3D12's dispatch size where
/// the shader reads `num_workgroups`, else 0.
pub fn dispatchConstantWords(p: *const ComputePipeline) u32 {
    return switch (p.*) {
        .vulkan => 0,
        inline .d3d12 => |x, tag| if (comptime makes(ComputePipeline, tag)) @as(u32, if (x.dispatch_constants != null) 3 else 0) else unreachable,
    };
}

/// Up to `capacity` barriers gathered for one command, emitted together (`Device.emitBarriers`).
pub fn Barriers(comptime capacity: usize) type {
    return union(Backend) {
        vulkan: (if (has_vulkan) vk_commands.Barriers(capacity) else noreturn),
        d3d12: if (has_d3d12) d3d_device.Barriers(capacity) else noreturn,

        const Self = @This();

        /// An empty set for `dev`'s backend, whose device records commands on textures or buffers.
        pub fn init(dev: *const Device) Self {
            return switch (dev.*) {
                inline else => |_, tag| if (comptime makes(Self, tag)) @unionInit(Self, @tagName(tag), .{}) else unreachable,
            };
        }

        /// Adds what the use `usage` of `buf`, with the tracker's `change` (null: a read the buffer held since its last write), needs,
        /// if anything. D3D12 needs the use as well: a buffer is back in `COMMON` in each command list.
        pub fn addBuffer(self: *Self, usage: state.Usage, change: ?state.BufferChange, buf: *const Buffer) void {
            switch (self.*) {
                inline else => |*b, tag| b.addBuffer(usage, change, &@field(buf.*, @tagName(tag))),
            }
        }

        /// Adds what the buffers of one scope need together.
        pub fn addScope(self: *Self, scope: *const BufferScope) void {
            switch (self.*) {
                inline else => |*b, tag| b.addScope(&@field(scope.*, @tagName(tag))),
            }
        }

        /// Adds what a change of `tex` (a whole texture with an image) needs, if anything.
        pub fn addTexture(self: *Self, change: ?state.TextureChange, tex: *const texture.Texture) void {
            switch (self.*) {
                inline else => |*b| b.addTexture(change, tex),
            }
        }
    };
}

/// The buffers one scope (a pass, a dispatch) uses, whose barriers the backend may join.
pub const BufferScope = union(Backend) {
    vulkan: (if (has_vulkan) vk_commands.BufferScope else noreturn),
    d3d12: D3d(d3d_device.BufferScope),

    /// An empty scope for `dev`'s backend, whose device records commands on buffers, gathered for `cmd`: a backend that names each
    /// buffer in its barriers keeps them in a scope of bounded room, and records what it holds into `cmd` when it is full.
    pub fn init(dev: *const Device, cmd: Commands) BufferScope {
        return switch (dev.*) {
            inline else => |_, tag| if (comptime makes(BufferScope, tag)) blk: {
                const T = @FieldType(BufferScope, @tagName(tag));
                break :blk @unionInit(BufferScope, @tagName(tag), if (@hasDecl(T, "init")) T.init(@field(cmd, @tagName(tag))) else .{});
            } else unreachable,
        };
    }

    /// Adds what the use `usage` of `buf`, with the tracker's `change`, needs, if anything. Only draws and dispatches bind buffers in
    /// a scope, so a backend that makes neither has no `add`.
    pub fn add(self: *BufferScope, usage: state.Usage, change: ?state.BufferChange, buf: *const Buffer) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime @hasDecl(@TypeOf(b.*), "add")) b.add(usage, change, &@field(buf.*, @tagName(tag))) else unreachable,
        }
    }
};

/// A render pass as the core records it, after the zero-init rewrite: what each attachment loads and stores, and the clear values.
/// The core keeps it alive from `Device.beginPass` to `Device.endPass`, which is given it again (D3D12 resolves and discards at
/// the end of a pass).
pub const PassDesc = struct {
    width: u32,
    height: u32,
    /// The sample count of every attachment (a resolve target has one).
    samples: u32,
    colors: []const Color,
    depth: ?Depth,

    /// A view the pass renders into (a pass has at least one attachment), which names the backend.
    pub fn anyView(self: *const PassDesc) *const TextureView {
        return if (self.colors.len != 0) self.colors[0].view else self.depth.?.view;
    }

    /// How an attachment starts.
    pub const Load = enum { load, clear };
    /// What an attachment keeps: its contents, nothing defined, or what it held (a read-only aspect, which is not written).
    pub const Store = enum { store, discard, none };

    /// A color attachment: its view and the state the pass has it in (`Device.scopeState`).
    pub const Color = struct {
        view: *const TextureView,
        state: u32,
        load: Load,
        store: Store,
        /// The clear value, and the format it is taken in.
        clear: [4]f64,
        resolved: format.Resolved,
        /// The single-sample view a multisampled attachment resolves into.
        resolve: ?Resolve = null,
    };

    /// A resolve target: its view, the state the pass has it in, and its texture's format.
    pub const Resolve = struct { view: *const TextureView, state: u32, resolved: format.Resolved };

    /// The depth-stencil attachment: one view, each aspect the format has with its own ops and clear value.
    pub const Depth = struct {
        view: *const TextureView,
        state: u32,
        /// The texture's format.
        resolved: format.Resolved,
        has_depth: bool,
        has_stencil: bool,
        depth_load: Load,
        depth_store: Store,
        depth_clear: f32,
        stencil_load: Load,
        stencil_store: Store,
        stencil_clear: u32,
    };
};

/// A backend call whose failure loses the device, named in the loss message (`Device.callName`).
pub const Call = enum {
    /// Handing a submission to the queue.
    submit,
    /// Reading the last serial the GPU finished.
    completed,
    /// Waiting for a serial.
    wait,
    /// Waiting for the queue to idle.
    wait_queue,
    /// Making or resizing a window's swapchain.
    create_swapchain,
    /// Making or resizing a composition surface's swapchain (D3D12's, `Surface.composition`).
    create_composition_swapchain,
    acquire,
    present,
};

/// A logical device and its queue. A call about an object (a buffer, a texture, a pipeline…) dispatches on that object.
pub const Device = union(Backend) {
    vulkan: (if (has_vulkan) vk_device.Device else noreturn),
    d3d12: D3d(d3d_device.Device),

    /// What can fail while opening a device.
    pub const OpenError = (if (has_vulkan) vk_device.OpenError else error{}) || (if (has_d3d12) d3d_device.OpenError else error{});

    /// Opens a device on `adapter` (under the instance it was enumerated from) with the WebGPU `features` it was asked for (of
    /// those the adapter reports). Its memory starts with `initMemory`, where the device stays. A failure leaves nothing behind.
    pub fn open(gpa: Allocator, adapter: *const Adapter, features: adapter_mod.FeatureSet) OpenError!Device {
        return switch (adapter.*) {
            inline else => |*a, tag| @unionInit(Device, @tagName(tag), try @FieldType(Device, @tagName(tag)).open(gpa, a, features)),
        };
    }

    /// The backend half of this device of `tag`'s backend, which made the object a call is about.
    fn of(self: *Device, comptime tag: Backend) *@FieldType(Device, @tagName(tag)) {
        return &@field(self.*, @tagName(tag));
    }

    /// The backend call behind `call`, which the core names when its failure loses the device.
    pub fn callName(self: *const Device, call: Call) []const u8 {
        return switch (self.*) {
            inline else => |*b| b.callName(call),
        };
    }

    /// Why the driver says it removed the device, written into `buf`, for a loss message after `error.DeviceLost` (D3D12's
    /// `GetDeviceRemovedReason`); null when it says nothing (Vulkan has no such call).
    pub fn removedReason(self: *const Device, buf: []u8) ?[]const u8 {
        return switch (self.*) {
            inline else => |*b, tag| if (tag == .d3d12) b.removedReason(buf) else null,
        };
    }

    /// Starts the memory sub-allocator.
    pub fn initMemory(self: *Device) Allocator.Error!void {
        return switch (self.*) {
            inline else => |*b| b.initMemory(),
        };
    }

    /// Ends a device whose `initMemory` failed.
    pub fn closeUnstarted(self: *Device) void {
        switch (self.*) {
            inline else => |*b| b.closeUnstarted(),
        }
    }

    /// Ends the device. Everything made from it is gone already.
    pub fn close(self: *Device) void {
        switch (self.*) {
            inline else => |*b| b.close(),
        }
    }

    /// Makes the pipeline cache every pipeline is made with from then on (docs/design/native-features.md, N9), seeded with the
    /// backend's `seed` (`pipeline_cache.unwrap` vouched for it, or none). A failure leaves the device without one.
    pub fn openPipelineCache(self: *Device, seed: []const u8) void {
        switch (self.*) {
            inline else => |*b| b.openPipelineCache(seed),
        }
    }

    /// The pipeline cache's data, allocated from `gpa`: what `openPipelineCache` takes as a seed. Empty without a cache.
    pub fn pipelineCacheData(self: *Device, gpa: Allocator) Allocator.Error![]u8 {
        return switch (self.*) {
            inline else => |*b| b.pipelineCacheData(gpa),
        };
    }

    /// Waits for the device to finish everything; a failure is ignored (the device is going).
    pub fn waitIdle(self: *Device) void {
        switch (self.*) {
            inline else => |*b| b.waitIdle(),
        }
    }

    /// A buffer of `size` bytes for the WebGPU `usage`, in memory of `class`.
    pub fn createBuffer(self: *Device, size: u64, usage: u64, class: MemoryClass) Error!Buffer {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Buffer, @tagName(tag), try b.createBuffer(size, usage, class)),
        };
    }

    /// A staging buffer of `size` bytes the CPU writes and copies read from.
    pub fn createStagingBuffer(self: *Device, size: u64) Error!Buffer {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Buffer, @tagName(tag), try b.createStagingBuffer(size)),
        };
    }

    /// Destroys a buffer and frees its memory; the GPU no longer uses it.
    pub fn destroyBuffer(self: *Device, buf: Buffer) void {
        switch (buf) {
            inline else => |b, tag| self.of(tag).destroyBuffer(b),
        }
    }

    /// Brings `[offset, offset + size)` of a host-visible buffer that is not coherent up to date one way.
    pub fn syncBuffer(self: *Device, buf: *const Buffer, offset: u64, size: u64, how: HostSync) Error!void {
        return switch (buf.*) {
            // D3D12's mapped memory is coherent, so the core never asks it.
            inline else => |*b, tag| if (comptime builds(tag, "syncBuffer")) self.of(tag).syncBuffer(b, offset, size, how) else unreachable,
        };
    }

    /// The image of a texture of `info` made of `r`, in device memory.
    pub fn createTexture(self: *Device, info: texture.Info, r: format.Resolved) Error!Texture {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Texture, @tagName(tag), try b.createTexture(info, r)),
        };
    }

    /// Destroys an image the device made and frees its memory; the GPU no longer uses it.
    pub fn destroyTexture(self: *Device, tex: Texture) void {
        switch (tex) {
            inline else => |t, tag| self.of(tag).destroyTexture(t),
        }
    }

    /// A view of `info` on `tex`, an image of `r`.
    pub fn createView(self: *Device, tex: *const Texture, info: texture.ViewInfo, r: format.Resolved) Error!TextureView {
        return switch (tex.*) {
            inline else => |*t, tag| @unionInit(TextureView, @tagName(tag), try self.of(tag).createView(t, info, r)),
        };
    }

    /// Destroys a view; nothing uses it any more.
    pub fn destroyView(self: *Device, view: TextureView) void {
        switch (view) {
            inline else => |v, tag| self.of(tag).destroyView(v),
        }
    }

    /// The sampler of `d`, a descriptor the core validated.
    pub fn createSampler(self: *Device, d: *const c.WGPUSamplerDescriptor) Error!Sampler {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Sampler, @tagName(tag), try b.createSampler(d)),
        };
    }

    /// Destroys a sampler; nothing uses it any more.
    pub fn destroySampler(self: *Device, s: Sampler) void {
        switch (s) {
            inline else => |x, tag| self.of(tag).destroySampler(x),
        }
    }

    /// The shader module of `src`, whose payload for the device's backend the core checked is there: Vulkan takes the SPIR-V
    /// words, D3D12 the DXIL containers.
    pub fn createShaderModule(self: *Device, src: ShaderSource) Error!ShaderModule {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(ShaderModule, @tagName(tag), try b.createShaderModule(switch (tag) {
                .vulkan => src,
                .d3d12 => src.dxil.?,
            })),
        };
    }

    /// Destroys a shader module.
    pub fn destroyShaderModule(self: *Device, m: ShaderModule) void {
        switch (m) {
            inline else => |x, tag| self.of(tag).destroyShaderModule(x),
        }
    }

    /// A set of `count` queries of `kind`.
    pub fn createQuerySet(self: *Device, kind: QueryType, count: u32) Error!QuerySet {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(QuerySet, @tagName(tag), try b.createQuerySet(kind, count)),
        };
    }

    /// Destroys a query set; the GPU no longer uses it.
    pub fn destroyQuerySet(self: *Device, q: QuerySet) void {
        switch (q) {
            inline else => |x, tag| self.of(tag).destroyQuerySet(x),
        }
    }

    /// A command buffer in the recording state.
    pub fn beginCommands(self: *Device) Error!Commands {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Commands, @tagName(tag), try b.beginCommands()),
        };
    }

    /// Takes back a command buffer whose submission completed, or that was never submitted.
    pub fn recycleCommands(self: *Device, cmd: Commands) void {
        switch (cmd) {
            inline else => |x, tag| self.of(tag).recycleCommands(x),
        }
    }

    /// Makes `s` a wait of the next submission.
    pub fn noteWait(self: *Device, s: Semaphore) error{OutOfMemory}!void {
        return switch (s) {
            inline else => |x, tag| self.of(tag).noteWait(x),
        };
    }

    /// Forgets the waits noted since the last submission.
    pub fn clearWaits(self: *Device) void {
        switch (self.*) {
            inline else => |*b| b.clearWaits(),
        }
    }

    /// Ends `cmds` (at most two) and hands them to the queue as one submission that waits on the noted waits, completes `serial`
    /// (`completed` reaches it) and signals `signal` if given. The caller holds the queue.
    pub fn submit(self: *Device, cmds: []const Commands, serial: u64, signal: ?Semaphore) Error!void {
        switch (self.*) {
            inline else => |*b, tag| {
                const T = @FieldType(Commands, @tagName(tag));
                var native: [2]T = undefined;
                for (cmds, native[0..cmds.len]) |cmd, *n| n.* = @field(cmd, @tagName(tag));
                return b.submit(native[0..cmds.len], serial, if (signal) |s| @field(s, @tagName(tag)) else null);
            },
        }
    }

    /// The last serial the GPU finished.
    pub fn completed(self: *Device) Error!u64 {
        return switch (self.*) {
            inline else => |*b| b.completed(),
        };
    }

    /// Waits until the GPU finishes `serial`, for at most `timeout_ns`: `error.Timeout` if it does not, which is also the answer
    /// for a serial not submitted yet. The core holds no lock while it waits, so other threads keep submitting and retiring; the
    /// backend guards whatever bookkeeping of its own the wait reads.
    pub fn wait(self: *Device, serial: u64, timeout_ns: u64) Error!void {
        return switch (self.*) {
            inline else => |*b| b.wait(serial, timeout_ns),
        };
    }

    /// Waits until the queue has finished everything it was given, presentation included. The caller holds the queue.
    pub fn waitQueue(self: *Device) Error!void {
        return switch (self.*) {
            inline else => |*b| b.waitQueue(),
        };
    }

    /// What the row pitch of the staging `writeTexture` packs its rows into is a multiple of: 1 (tightly packed) unless the backend
    /// copies only from aligned rows (D3D12's 256).
    pub fn stagingRowAlignment(self: *const Device) u32 {
        return switch (self.*) {
            inline else => |_, tag| blk: {
                const T = @FieldType(Device, @tagName(tag));
                break :blk if (@hasDecl(T, "staging_row_alignment")) T.staging_row_alignment else 1;
            },
        };
    }

    /// Records a zero fill of `[offset, offset + size)` of `buf` (both multiples of 4).
    pub fn clearBuffer(self: *Device, cmd: Commands, buf: *const Buffer, offset: u64, size: u64) void {
        switch (buf.*) {
            inline else => |*b, tag| self.of(tag).clearBuffer(@field(cmd, @tagName(tag)), b, offset, size),
        }
    }

    // ------------------------------------------------------------ layouts, bind groups, pipelines

    /// The layout of `entries` (sorted and valid).
    pub fn createBindGroupLayout(self: *Device, entries: []const layout.Entry) (Error || error{OutOfMemory})!BindGroupLayout {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(BindGroupLayout, @tagName(tag), try b.createBindGroupLayout(entries)),
        };
    }

    /// Destroys a bind group layout.
    pub fn destroyBindGroupLayout(self: *Device, l: BindGroupLayout) void {
        switch (l) {
            inline else => |x, tag| self.of(tag).destroyBindGroupLayout(x),
        }
    }

    /// The pipeline layout of `groups` (valid), in group order, with `immediate_size` bytes of immediates (0 for none; at most
    /// `layout.max_immediate_size`, a multiple of 4) for every stage.
    pub fn createPipelineLayout(self: *Device, groups: []const *layout.BindGroupLayout, immediate_size: u32) (Error || error{OutOfMemory})!PipelineLayout {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(PipelineLayout, @tagName(tag), try b.createPipelineLayout(groups, immediate_size)),
        };
    }

    /// Destroys a pipeline layout.
    pub fn destroyPipelineLayout(self: *Device, l: PipelineLayout) void {
        switch (l) {
            inline else => |x, tag| self.of(tag).destroyPipelineLayout(x),
        }
    }

    /// What writing a group of `count` bindings of `l` needs, allocated before the device mutex is taken.
    pub fn bindGroupScratch(self: *Device, l: *const BindGroupLayout, count: usize) Allocator.Error!BindGroupScratch {
        return switch (l.*) {
            inline else => |_, tag| @unionInit(BindGroupScratch, @tagName(tag), try self.of(tag).bindGroupScratch(count)),
        };
    }

    /// Frees what `bindGroupScratch` allocated.
    pub fn freeBindGroupScratch(self: *Device, s: BindGroupScratch) void {
        switch (s) {
            inline else => |x, tag| self.of(tag).freeBindGroupScratch(x),
        }
    }

    /// The descriptors of a group of `l` binding `list` (the entries of `l` in its order, a binding array's elements in theirs, every
    /// resource alive; an element of a binding array not in `list` is unbound and reads zero), written with `s`. Caller holds the
    /// device mutex.
    pub fn createBindGroup(self: *Device, s: *const BindGroupScratch, l: *const layout.BindGroupLayout, list: []const bind_group.Bound) Error!BindGroup {
        return switch (s.*) {
            inline else => |*x, tag| @unionInit(BindGroup, @tagName(tag), try self.of(tag).createBindGroup(x, l, list)),
        };
    }

    /// Gives back a group's descriptors (`need` of each type); nothing uses them any more. Caller holds the device mutex.
    pub fn destroyBindGroup(self: *Device, g: BindGroup, need: layout.Counts) void {
        switch (g) {
            inline else => |x, tag| self.of(tag).destroyBindGroup(x, need),
        }
    }

    /// The compute pipeline of entry point `entry` of `module` over `l`: Vulkan names it, D3D12 takes its container by `entry.index`.
    pub fn createComputePipeline(self: *Device, module: *const ShaderModule, entry: EntryRef, l: *const PipelineLayout) Error!ComputePipeline {
        return switch (module.*) {
            inline else => |_, tag| @unionInit(ComputePipeline, @tagName(tag), try self.of(tag).createComputePipeline(module, switch (tag) {
                .vulkan => entry.name,
                .d3d12 => entry.index,
            }, l)),
        };
    }

    /// Destroys a compute pipeline.
    pub fn destroyComputePipeline(self: *Device, p: ComputePipeline) void {
        switch (p) {
            inline else => |x, tag| self.of(tag).destroyPipeline(x),
        }
    }

    /// The render pipeline of `src` (valid).
    pub fn createRenderPipeline(self: *Device, src: *const render_pipeline.Source) (Error || error{OutOfMemory})!RenderPipeline {
        return switch (src.vs_module.*) {
            inline else => |_, tag| @unionInit(RenderPipeline, @tagName(tag), try self.of(tag).createRenderPipeline(src)),
        };
    }

    /// Destroys a render pipeline.
    pub fn destroyRenderPipeline(self: *Device, p: RenderPipeline) void {
        switch (p) {
            inline else => |x, tag| self.of(tag).destroyPipeline(x),
        }
    }

    // ------------------------------------------------------------ swapchains

    /// A swapchain of `p` on `s` (which has a surface in the device's backend: its caps were read), retiring `old`; `slots` gets
    /// the core's ring of acquire slots (one more than the images, allocated from the device's allocator, each with its
    /// semaphore), which the caller frees after `destroySwapchain`.
    pub fn createSwapchain(self: *Device, s: *const Surface, p: surface.Params, old: ?*const Swapchain, slots: *[]surface.Slot) (Error || Allocator.Error)!Swapchain {
        return switch (self.*) {
            inline else => |*b, tag| {
                const target = @field(s.*, @tagName(tag)).?;
                return @unionInit(Swapchain, @tagName(tag), try b.createSwapchain(target, p, if (old) |o| &@field(o.*, @tagName(tag)) else null, slots));
            },
        };
    }

    /// Whether a new swapchain on a surface that has one needs the queue idle first (D3D12 resizes the window's swapchain in place).
    pub fn swapchainNeedsIdle(self: *const Device) bool {
        return switch (self.*) {
            inline else => |*b| @TypeOf(b.*).swapchain_needs_idle,
        };
    }

    /// Destroys a swapchain with the semaphores of its `slots`; the queue is idle.
    pub fn destroySwapchain(self: *Device, sc: Swapchain, slots: []const surface.Slot) void {
        switch (sc) {
            inline else => |x, tag| self.of(tag).destroySwapchain(x, slots),
        }
    }

    /// Acquires an image of `sc`, waiting at most `timeout_ns`; `semaphore` is signalled when the image is free to use.
    pub fn acquireImage(self: *Device, sc: *const Swapchain, timeout_ns: u64, semaphore: Semaphore) surface.Acquire {
        return switch (sc.*) {
            inline else => |*x, tag| self.of(tag).acquireImage(x, timeout_ns, semaphore),
        };
    }

    /// Presents image `index` of `sc` once its present submission is done. The caller holds the queue.
    pub fn present(self: *Device, sc: *const Swapchain, index: u32) surface.Verdict {
        return switch (sc.*) {
            inline else => |*x, tag| self.of(tag).present(x, index),
        };
    }

    // ------------------------------------------------------------ commands

    /// The state (Vulkan: the layout) a scope that uses `tex` (a texture of WebGPU usage `usage`) as `usages` has it in, which the
    /// tracker compares and the texture commands are given.
    pub fn scopeState(self: *const Device, tex: *const Texture, usages: state.TextureUsages, usage: u64) u32 {
        return switch (tex.*) {
            inline else => |_, tag| @field(self.*, @tagName(tag)).scopeState(usages, usage),
        };
    }

    /// Records the barriers of `b` (a `Barriers`), if there are any.
    pub fn emitBarriers(self: *Device, cmd: Commands, b: anytype) void {
        switch (b.*) {
            inline else => |*x, tag| self.of(tag).emitBarriers(@field(cmd, @tagName(tag)), x),
        }
    }

    /// Records what makes the writes so far visible to the host (Vulkan's `HOST` barrier; nothing on D3D12, whose readback heap
    /// the CPU reads once the fence passes).
    pub fn hostVisible(self: *Device, cmd: Commands) void {
        switch (self.*) {
            inline else => |*b, tag| b.hostVisible(@field(cmd, @tagName(tag))),
        }
    }

    /// Records a copy of `size` bytes from `src` at `src_offset` to `dst` at `dst_offset`.
    pub fn copyBuffer(self: *Device, cmd: Commands, src: *const Buffer, src_offset: u64, dst: *const Buffer, dst_offset: u64, size: u64) void {
        switch (src.*) {
            inline else => |_, tag| self.of(tag).copyBuffer(@field(cmd, @tagName(tag)), src, src_offset, dst, dst_offset, size),
        }
    }

    /// The usage the zero-fill of `tex` (`clearTexture`) has it in: Vulkan clears every texture as a copy destination, D3D12 one
    /// created renderable as an attachment.
    pub fn clearUsage(self: *const Device, tex: *const texture.Texture) state.TextureUsage {
        return switch (tex.hal.?) {
            inline else => |_, tag| @field(self.*, @tagName(tag)).clearUsage(tex),
        };
    }

    /// Records the zero-fill of a run of `tex`'s subresources, `tex` being in state `st` (the scope state of `clearUsage`).
    pub fn clearTexture(self: *Device, cmd: Commands, tex: *const texture.Texture, st: u32, run: texture.Texture.Run) void {
        switch (tex.hal.?) {
            inline else => |_, tag| self.of(tag).clearTexture(@field(cmd, @tagName(tag)), tex, st, run),
        }
    }

    /// Records a copy from `buf` into `tex` (in state `st`).
    pub fn copyBufferToTexture(self: *Device, cmd: Commands, buf: *const Buffer, tex: *const texture.Texture, st: u32, copy: BufferTextureCopy) void {
        switch (buf.*) {
            inline else => |_, tag| self.of(tag).copyBufferToTexture(@field(cmd, @tagName(tag)), buf, tex, st, copy),
        }
    }

    /// Records a copy from `tex` (in state `st`) into `buf`.
    pub fn copyTextureToBuffer(self: *Device, cmd: Commands, tex: *const texture.Texture, st: u32, buf: *const Buffer, copy: BufferTextureCopy) void {
        switch (buf.*) {
            inline else => |_, tag| self.of(tag).copyTextureToBuffer(@field(cmd, @tagName(tag)), tex, st, buf, copy),
        }
    }

    /// Records a copy of `extent` from `src_region` of `src` (in `src_state`) to `dst_region` of `dst` (in `dst_state`).
    pub fn copyTexture(self: *Device, cmd: Commands, src: *const texture.Texture, src_state: u32, src_region: texture.TexelRegion, dst: *const texture.Texture, dst_state: u32, dst_region: texture.TexelRegion, extent: texture.Triple) void {
        switch (src.hal.?) {
            inline else => |_, tag| self.of(tag).copyTexture(@field(cmd, @tagName(tag)), src, src_state, src_region, dst, dst_state, dst_region, extent),
        }
    }

    /// Begins the render pass `pass`.
    pub fn beginPass(self: *Device, cmd: Commands, pass: *const PassDesc) void {
        switch (pass.anyView().*) {
            inline else => |_, tag| self.of(tag).beginPass(@field(cmd, @tagName(tag)), pass),
        }
    }

    /// Ends the render pass `pass`, the one `beginPass` was given.
    pub fn endPass(self: *Device, cmd: Commands, pass: *const PassDesc) void {
        switch (pass.anyView().*) {
            inline else => |_, tag| self.of(tag).endPass(@field(cmd, @tagName(tag)), pass),
        }
    }

    /// Sets the viewport, in WebGPU's terms. Inside a render pass, so only for a backend that makes views.
    pub fn setViewport(self: *Device, cmd: Commands, x: f32, y: f32, w: f32, h: f32, min_depth: f32, max_depth: f32) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(TextureView, tag)) b.setViewport(@field(cmd, @tagName(tag)), x, y, w, h, min_depth, max_depth),
        }
    }

    /// Sets the scissor rectangle. Inside a render pass, so only for a backend that makes views.
    pub fn setScissor(self: *Device, cmd: Commands, x: u32, y: u32, w: u32, h: u32) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(TextureView, tag)) b.setScissor(@field(cmd, @tagName(tag)), x, y, w, h),
        }
    }

    /// Sets the stencil reference. Inside a render pass, so only for a backend that makes views.
    pub fn setStencilReference(self: *Device, cmd: Commands, reference: u32) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(TextureView, tag)) b.setStencilReference(@field(cmd, @tagName(tag)), reference),
        }
    }

    /// Sets the first `bytes.len` bytes of the immediates of `l` (a layout with that many at least), for dispatches (`compute`) or
    /// draws, after the pipeline is bound.
    pub fn setImmediates(self: *Device, cmd: Commands, compute: bool, l: *const PipelineLayout, bytes: []const u8) void {
        switch (l.*) {
            inline else => |_, tag| self.of(tag).setImmediates(@field(cmd, @tagName(tag)), compute, l, bytes),
        }
    }

    /// Binds a compute pipeline.
    pub fn bindComputePipeline(self: *Device, cmd: Commands, p: *const ComputePipeline) void {
        switch (p.*) {
            inline else => |_, tag| self.of(tag).bindComputePipeline(@field(cmd, @tagName(tag)), p),
        }
    }

    /// Binds a render pipeline.
    pub fn bindRenderPipeline(self: *Device, cmd: Commands, p: *const RenderPipeline) void {
        switch (p.*) {
            inline else => |_, tag| self.of(tag).bindRenderPipeline(@field(cmd, @tagName(tag)), p),
        }
    }

    /// Binds `group` as group `index` of `l`, for dispatches (`compute`) or draws.
    pub fn bindGroup(self: *Device, cmd: Commands, compute: bool, l: *const PipelineLayout, index: u32, group: *const BindGroup) void {
        switch (group.*) {
            inline else => |_, tag| self.of(tag).bindGroup(@field(cmd, @tagName(tag)), compute, l, index, group),
        }
    }

    /// Binds `buf` at `offset` as vertex buffer `slot`. At a draw, so only for a backend that makes render pipelines.
    pub fn bindVertexBuffer(self: *Device, cmd: Commands, slot: u32, buf: *const Buffer, offset: u64) void {
        switch (buf.*) {
            inline else => |_, tag| if (comptime makes(RenderPipeline, tag)) self.of(tag).bindVertexBuffer(@field(cmd, @tagName(tag)), slot, buf, offset) else unreachable,
        }
    }

    /// Binds `buf` at `offset` as the index buffer, of format `f`. At a draw, so only for a backend that makes render pipelines.
    pub fn bindIndexBuffer(self: *Device, cmd: Commands, buf: *const Buffer, offset: u64, f: render_pipeline.IndexFormat) void {
        switch (buf.*) {
            inline else => |_, tag| if (comptime makes(RenderPipeline, tag)) self.of(tag).bindIndexBuffer(@field(cmd, @tagName(tag)), buf, offset, f) else unreachable,
        }
    }

    /// Records a draw. With a render pipeline bound, so only for a backend that makes them.
    pub fn draw(self: *Device, cmd: Commands, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(RenderPipeline, tag)) b.draw(@field(cmd, @tagName(tag)), vertex_count, instance_count, first_vertex, first_instance),
        }
    }

    /// Records an indexed draw. With a render pipeline bound, so only for a backend that makes them.
    pub fn drawIndexed(self: *Device, cmd: Commands, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(RenderPipeline, tag)) b.drawIndexed(@field(cmd, @tagName(tag)), index_count, instance_count, first_index, base_vertex, first_instance),
        }
    }

    /// Records a dispatch. With a compute pipeline bound, so only for a backend that makes them.
    pub fn dispatch(self: *Device, cmd: Commands, x: u32, y: u32, z: u32) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(ComputePipeline, tag)) b.dispatch(@field(cmd, @tagName(tag)), x, y, z),
        }
    }

    /// Records an indirect draw `d`. With a render pipeline bound, so only for a backend that makes them.
    pub fn drawIndirect(self: *Device, cmd: Commands, d: IndirectDraw) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(RenderPipeline, tag)) b.drawIndirect(@field(cmd, @tagName(tag)), .{
                .buffer = &@field(d.buffer.*, @tagName(tag)),
                .offset = d.offset,
                .indexed = d.indexed,
                .constants = d.constants,
                .max = d.max,
                .count = if (d.count) |cnt| .{ .buffer = &@field(cnt.buffer.*, @tagName(tag)), .offset = cnt.offset } else null,
            }),
        }
    }

    /// Records an indirect dispatch of the workgroup counts in `buf` at `offset`, led by the pipeline's `dispatchConstantWords` when
    /// `constants`. With a compute pipeline bound, so only for a backend that makes them.
    pub fn dispatchIndirect(self: *Device, cmd: Commands, buf: *const Buffer, offset: u64, constants: bool) void {
        switch (self.*) {
            inline else => |*b, tag| if (comptime makes(ComputePipeline, tag)) b.dispatchIndirect(@field(cmd, @tagName(tag)), &@field(buf.*, @tagName(tag)), offset, constants),
        }
    }

    /// Records the write of timestamp query `index` of `set`, once everything recorded before it is done.
    pub fn writeTimestamp(self: *Device, cmd: Commands, set: *const QuerySet, index: u32) void {
        switch (set.*) {
            inline else => |_, tag| self.of(tag).writeTimestamp(@field(cmd, @tagName(tag)), set, index),
        }
    }

    /// Records the start of occlusion query `index` of `set`, inside a render pass: the samples the draws until its end pass count.
    pub fn beginOcclusionQuery(self: *Device, cmd: Commands, set: *const QuerySet, index: u32) void {
        switch (set.*) {
            inline else => |_, tag| self.of(tag).beginOcclusionQuery(@field(cmd, @tagName(tag)), set, index),
        }
    }

    /// Records the end of occlusion query `index` of `set`, in the render pass that began it.
    pub fn endOcclusionQuery(self: *Device, cmd: Commands, set: *const QuerySet, index: u32) void {
        switch (set.*) {
            inline else => |_, tag| self.of(tag).endOcclusionQuery(@field(cmd, @tagName(tag)), set, index),
        }
    }

    /// Records the reset of `count` queries of `set` from `first`, which a write needs first (outside any render pass).
    pub fn resetQueries(self: *Device, cmd: Commands, set: *const QuerySet, first: u32, count: u32) void {
        switch (set.*) {
            inline else => |_, tag| self.of(tag).resetQueries(@field(cmd, @tagName(tag)), set, first, count),
        }
    }

    /// Records the copy of `count` written queries of `set` from `first` to `dst` at `offset`, as 64-bit values.
    pub fn copyQueryResults(self: *Device, cmd: Commands, set: *const QuerySet, first: u32, count: u32, dst: *const Buffer, offset: u64) void {
        switch (set.*) {
            inline else => |_, tag| self.of(tag).copyQueryResults(@field(cmd, @tagName(tag)), set, first, count, dst, offset),
        }
    }

    /// Opens a debug label (a no-op where the backend has none).
    pub fn beginLabel(self: *Device, cmd: Commands, name: [:0]const u8) void {
        switch (self.*) {
            inline else => |*b, tag| b.beginLabel(@field(cmd, @tagName(tag)), name),
        }
    }

    /// Closes the innermost debug label.
    pub fn endLabel(self: *Device, cmd: Commands) void {
        switch (self.*) {
            inline else => |*b, tag| b.endLabel(@field(cmd, @tagName(tag))),
        }
    }
};
