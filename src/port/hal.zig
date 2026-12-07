//! What the port's core and its backends share (`docs/design/d3d12-backend.md`, "Core and backends"): the error set every backend
//! call maps its failures into, and the backend objects the core holds. Each object is a union over the backends compiled in, and
//! every call dispatches with `switch (x) { inline else => |*b| b.f(...) }`: with one backend the union has one field and the
//! switch folds, so there is no vtable. What exists once per backend at the same time (`Instances`, a window's `Surface`) is a
//! struct with an optional field per backend instead, and an adapter points at the instance it came from. The core validates, counts references, keeps serials and state, and calls these; nothing
//! here takes a lock or reports an error to the user.
const std = @import("std");
const c = @import("c");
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

const Allocator = std.mem.Allocator;

/// Every way a backend call the port makes can fail: Vulkan's `VkResult` errors (`vk.check`), and D3D12's `HRESULT`s mapped into
/// the same names. `PoolFull` is a descriptor pool or heap with no room left for a request.
pub const Error = error{ OutOfHostMemory, OutOfDeviceMemory, DeviceLost, SurfaceLost, OutOfDate, Timeout, NotReady, PoolFull, Unknown };

/// The backends compiled in.
pub const Backend = enum { vulkan };

const backends = std.enums.values(Backend);

/// The backend `requestAdapter`'s `backendType` names, or null when the port was not built with it.
pub fn backendOf(backend: c.WGPUBackendType) ?Backend {
    return if (backend == c.WGPUBackendType_Vulkan) .vulkan else null;
}

/// Whether a backend the port was built with is `backend` (`requestAdapter`'s `backendType`).
pub fn offers(backend: c.WGPUBackendType) bool {
    return backendOf(backend) != null;
}

/// The name of `backend` in messages.
pub fn backendName(backend: Backend) []const u8 {
    return switch (backend) {
        .vulkan => "Vulkan",
    };
}

/// The backends compiled in, named for messages ("Vulkan and D3D12").
pub const built_with: []const u8 = blk: {
    var names: []const u8 = "";
    for (backends, 0..) |b, i| names = names ++ (if (i == 0) "" else " and ") ++ backendName(b);
    break :blk names;
};

/// Where each backend's entry points come from; a backend whose source is null is not brought up.
pub const Source = struct {
    /// The system's Vulkan loader (opened at runtime), or a test double (`vulkan/fake_vk.zig`).
    vulkan: ?vk_instance.Source = null,

    /// Every backend from the system.
    pub const system: Source = .{ .vulkan = .system };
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
    vulkan: ?Started(vk_instance.Instance) = null,

    fn LiveOf(comptime b: Backend) type {
        return @FieldType(@typeInfo(@FieldType(Instances, @tagName(b))).optional.child, "live");
    }

    /// Brings up each backend `source` names, with its validation (Vulkan: the validation layer) if `want_validation` and it is
    /// there. Allocates only temporarily, from `gpa`.
    pub fn bringUp(gpa: Allocator, source: Source, want_validation: bool) Instances {
        var self: Instances = .{};
        inline for (backends) |b| {
            if (@field(source, @tagName(b))) |s| @field(self, @tagName(b)) = LiveOf(b).bringUp(gpa, s, want_validation);
        }
        return self;
    }

    /// Ends every running instance. Every adapter's device is gone.
    pub fn destroy(self: *Instances) void {
        inline for (backends) |b| {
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
            inline else => |b| self.live(b) != null,
        };
    }

    /// Whether any backend is running.
    pub fn anyLive(self: *const Instances) bool {
        inline for (backends) |b| if (self.live(b) != null) return true;
        return false;
    }

    /// Why `backend` (null: the first backend) is not running: its bring-up's reason, or that it was not brought up.
    pub fn whyNot(self: *const Instances, backend: ?Backend) events.Message {
        const want = backend orelse backends[0];
        inline for (backends) |b| {
            if (b == want) if (@field(self, @tagName(b))) |s| switch (s) {
                .unavailable => |m| return m,
                .live => {},
            };
        }
        return .print("the {s} backend was not brought up", .{backendName(want)});
    }

    /// The adapters of every running backend, in `Backend` order, allocated from `gpa` (the caller frees the slice). On an error,
    /// `failed` is the backend whose enumeration failed.
    pub fn enumerate(self: *const Instances, gpa: Allocator, failed: *Backend) (Error || Allocator.Error)![]Adapter {
        var list: std.ArrayList(Adapter) = .empty;
        errdefer list.deinit(gpa);
        inline for (backends) |b| if (self.live(b)) |l| {
            failed.* = b;
            try l.enumerate(gpa, Adapter, &list);
        };
        return list.toOwnedSlice(gpa);
    }

    /// The surface of the window `desc`'s chain names in each running backend that can make one, or null when none can.
    pub fn createSurface(self: *const Instances, desc: ?*const c.WGPUSurfaceDescriptor) ?Surface {
        var made: Surface = .{};
        var any = false;
        inline for (backends) |b| if (self.live(b)) |l| {
            @field(made, @tagName(b)) = l.createSurface(desc);
            any = any or @field(made, @tagName(b)) != null;
        };
        return if (any) made else null;
    }

    /// Destroys a surface no swapchain is left on.
    pub fn destroySurface(self: *const Instances, s: Surface) void {
        inline for (backends) |b| if (@field(s, @tagName(b))) |target| self.live(b).?.destroySurface(target);
    }
};

/// A window's surface in each backend that could make one.
pub const Surface = struct {
    vulkan: ?vk_surface.Target = null,
};

/// An enumerated adapter: a physical device and what the backend read from it.
pub const Adapter = union(Backend) {
    vulkan: vk_adapter.Adapter,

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
            inline else => |*b, tag| b.surfaceCaps(@field(s.*, @tagName(tag)) orelse return null),
        };
    }

    /// The size of the window of `s` now; `surfaceCaps` found a surface in the adapter's backend.
    pub fn currentExtent(self: *const Adapter, s: *const Surface) surface.Now {
        return switch (self.*) {
            inline else => |*b, tag| b.currentExtent(@field(s.*, @tagName(tag)).?),
        };
    }
};

/// A buffer and its memory.
pub const Buffer = union(Backend) {
    vulkan: vk_buffer.Buffer,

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
    vulkan: vk_texture.Texture,

    /// Whether the device made it (and frees it), as opposed to a swapchain image it only names.
    pub fn owned(self: *const Texture) bool {
        return switch (self.*) {
            inline else => |*b| b.owned(),
        };
    }
};

/// A texture view.
pub const TextureView = union(Backend) { vulkan: vk_texture.TextureView };

/// A sampler.
pub const Sampler = union(Backend) { vulkan: vk_sampler.Sampler };

/// A shader module.
pub const ShaderModule = union(Backend) { vulkan: vk_device.ShaderModule };

/// A query set's queries.
pub const QuerySet = union(Backend) { vulkan: vk_device.QuerySet };

/// A command buffer: recording, or handed to the queue.
pub const Commands = union(Backend) { vulkan: vk_device.Commands };

/// Something a submission waits on or signals for the presentation engine (Vulkan: a binary semaphore).
pub const Semaphore = union(Backend) { vulkan: vk_device.Semaphore };

/// A bind group layout.
pub const BindGroupLayout = union(Backend) { vulkan: vk_layout.BindGroupLayout };

/// A pipeline layout.
pub const PipelineLayout = union(Backend) { vulkan: vk_layout.PipelineLayout };

/// A bind group's descriptors.
pub const BindGroup = union(Backend) { vulkan: vk_bind_group.BindGroup };

/// What writing a bind group needs that is allocated before the device mutex is taken.
pub const BindGroupScratch = union(Backend) { vulkan: vk_bind_group.Scratch };

/// A compute pipeline.
pub const ComputePipeline = union(Backend) { vulkan: vk_pipeline.Pipeline };

/// A render pipeline.
pub const RenderPipeline = union(Backend) { vulkan: vk_pipeline.Pipeline };

/// What a surface reported that configuring it needs.
pub const SurfaceCaps = union(Backend) {
    vulkan: vk_surface.Caps,

    /// The swapchain size for a surface configured `width` by `height` (none for a window with no area).
    pub fn extent(self: *const SurfaceCaps, width: u32, height: u32) surface.Extent {
        return switch (self.*) {
            inline else => |*b| b.extent(width, height),
        };
    }
};

/// A swapchain and its images.
pub const Swapchain = union(Backend) {
    vulkan: vk_surface.Swapchain,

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

/// Up to `capacity` barriers gathered for one command, emitted together (`Device.emitBarriers`).
pub fn Barriers(comptime capacity: usize) type {
    return union(Backend) {
        vulkan: vk_commands.Barriers(capacity),

        const Self = @This();

        /// An empty set for `dev`'s backend.
        pub fn init(dev: *const Device) Self {
            return switch (dev.*) {
                inline else => |_, tag| @unionInit(Self, @tagName(tag), .{}),
            };
        }

        /// Adds what a change of `buf` needs, if anything.
        pub fn addBuffer(self: *Self, change: ?state.BufferChange, buf: *const Buffer) void {
            switch (self.*) {
                inline else => |*b, tag| b.addBuffer(change, &@field(buf.*, @tagName(tag))),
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
    vulkan: vk_commands.BufferScope,

    /// An empty scope for `dev`'s backend.
    pub fn init(dev: *const Device) BufferScope {
        return switch (dev.*) {
            inline else => |_, tag| @unionInit(BufferScope, @tagName(tag), .{}),
        };
    }

    /// Adds what a change of `buf` needs, if anything.
    pub fn add(self: *BufferScope, change: ?state.BufferChange, buf: *const Buffer) void {
        switch (self.*) {
            inline else => |*b, tag| b.add(change, &@field(buf.*, @tagName(tag))),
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
    create_swapchain,
    acquire,
    present,
};

/// A logical device and its queue.
pub const Device = union(Backend) {
    vulkan: vk_device.Device,

    /// What can fail while opening a device.
    pub const OpenError = vk_device.OpenError;

    /// Opens a device on `adapter` (under the instance it was enumerated from). Its memory starts with `initMemory`, where the
    /// device stays. A failure leaves nothing behind.
    pub fn open(gpa: Allocator, adapter: *const Adapter) OpenError!Device {
        return switch (adapter.*) {
            inline else => |*a, tag| @unionInit(Device, @tagName(tag), try @FieldType(Device, @tagName(tag)).open(gpa, a)),
        };
    }

    /// The backend call behind `call`, which the core names when its failure loses the device.
    pub fn callName(self: *const Device, call: Call) []const u8 {
        return switch (self.*) {
            inline else => |*b| b.callName(call),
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
        switch (self.*) {
            inline else => |*b, tag| b.destroyBuffer(@field(buf, @tagName(tag))),
        }
    }

    /// Brings `[offset, offset + size)` of a host-visible buffer that is not coherent up to date one way.
    pub fn syncBuffer(self: *Device, buf: *const Buffer, offset: u64, size: u64, how: HostSync) Error!void {
        return switch (self.*) {
            inline else => |*b, tag| b.syncBuffer(&@field(buf, @tagName(tag)), offset, size, how),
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
        switch (self.*) {
            inline else => |*b, tag| b.destroyTexture(@field(tex, @tagName(tag))),
        }
    }

    /// A view of `info` on `tex`, an image of `r`.
    pub fn createView(self: *Device, tex: *const Texture, info: texture.ViewInfo, r: format.Resolved) Error!TextureView {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(TextureView, @tagName(tag), try b.createView(&@field(tex, @tagName(tag)), info, r)),
        };
    }

    /// Destroys a view; nothing uses it any more.
    pub fn destroyView(self: *Device, view: TextureView) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroyView(@field(view, @tagName(tag))),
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
        switch (self.*) {
            inline else => |*b, tag| b.destroySampler(@field(s, @tagName(tag))),
        }
    }

    /// The shader module of the SPIR-V `words`.
    pub fn createShaderModule(self: *Device, words: []const u32) Error!ShaderModule {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(ShaderModule, @tagName(tag), try b.createShaderModule(words)),
        };
    }

    /// Destroys a shader module.
    pub fn destroyShaderModule(self: *Device, m: ShaderModule) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroyShaderModule(@field(m, @tagName(tag))),
        }
    }

    /// A set of `count` timestamp queries.
    pub fn createQuerySet(self: *Device, count: u32) Error!QuerySet {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(QuerySet, @tagName(tag), try b.createQuerySet(count)),
        };
    }

    /// Destroys a query set; the GPU no longer uses it.
    pub fn destroyQuerySet(self: *Device, q: QuerySet) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroyQuerySet(@field(q, @tagName(tag))),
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
        switch (self.*) {
            inline else => |*b, tag| b.recycleCommands(@field(cmd, @tagName(tag))),
        }
    }

    /// Makes `s` a wait of the next submission.
    pub fn noteWait(self: *Device, s: Semaphore) error{OutOfMemory}!void {
        return switch (self.*) {
            inline else => |*b, tag| b.noteWait(@field(s, @tagName(tag))),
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

    /// Records a zero fill of `[offset, offset + size)` of `buf` (both multiples of 4).
    pub fn clearBuffer(self: *Device, cmd: Commands, buf: *const Buffer, offset: u64, size: u64) void {
        switch (self.*) {
            inline else => |*b, tag| b.clearBuffer(@field(cmd, @tagName(tag)), &@field(buf, @tagName(tag)), offset, size),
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
        switch (self.*) {
            inline else => |*b, tag| b.destroyBindGroupLayout(@field(l, @tagName(tag))),
        }
    }

    /// The pipeline layout of `groups` (valid), in group order.
    pub fn createPipelineLayout(self: *Device, groups: []const *layout.BindGroupLayout) (Error || error{OutOfMemory})!PipelineLayout {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(PipelineLayout, @tagName(tag), try b.createPipelineLayout(groups)),
        };
    }

    /// Destroys a pipeline layout.
    pub fn destroyPipelineLayout(self: *Device, l: PipelineLayout) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroyPipelineLayout(@field(l, @tagName(tag))),
        }
    }

    /// What writing a group of `count` bindings needs, allocated before the device mutex is taken.
    pub fn bindGroupScratch(self: *Device, count: usize) Allocator.Error!BindGroupScratch {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(BindGroupScratch, @tagName(tag), try b.bindGroupScratch(count)),
        };
    }

    /// Frees what `bindGroupScratch` allocated.
    pub fn freeBindGroupScratch(self: *Device, s: BindGroupScratch) void {
        switch (self.*) {
            inline else => |*b, tag| b.freeBindGroupScratch(@field(s, @tagName(tag))),
        }
    }

    /// The descriptors of a group of `l` binding `list` (one per entry of `l`, every resource alive), written with `s`. Caller
    /// holds the device mutex.
    pub fn createBindGroup(self: *Device, s: *const BindGroupScratch, l: *const layout.BindGroupLayout, list: []const bind_group.Bound) Error!BindGroup {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(BindGroup, @tagName(tag), try b.createBindGroup(&@field(s.*, @tagName(tag)), l, list)),
        };
    }

    /// Gives back a group's descriptors (`need` of each type); nothing uses them any more. Caller holds the device mutex.
    pub fn destroyBindGroup(self: *Device, g: BindGroup, need: layout.Counts) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroyBindGroup(@field(g, @tagName(tag)), need),
        }
    }

    /// The compute pipeline of entry point `entry` of `module` over `l`.
    pub fn createComputePipeline(self: *Device, module: *const ShaderModule, entry: [:0]const u8, l: *const PipelineLayout) Error!ComputePipeline {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(ComputePipeline, @tagName(tag), try b.createComputePipeline(module, entry, l)),
        };
    }

    /// Destroys a compute pipeline.
    pub fn destroyComputePipeline(self: *Device, p: ComputePipeline) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroyPipeline(@field(p, @tagName(tag))),
        }
    }

    /// The render pipeline of `src` (valid).
    pub fn createRenderPipeline(self: *Device, src: *const render_pipeline.Source) (Error || error{OutOfMemory})!RenderPipeline {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(RenderPipeline, @tagName(tag), try b.createRenderPipeline(src)),
        };
    }

    /// Destroys a render pipeline.
    pub fn destroyRenderPipeline(self: *Device, p: RenderPipeline) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroyPipeline(@field(p, @tagName(tag))),
        }
    }

    // ------------------------------------------------------------ swapchains

    /// A swapchain of `p` on `s` (which has a surface in the device's backend: its caps were read), retiring `old`; `slots` gets
    /// the core's ring of acquire slots (one more than the images, allocated from the device's allocator, each with its
    /// semaphore), which the caller frees after `destroySwapchain`.
    pub fn createSwapchain(self: *Device, s: *const Surface, p: surface.Params, old: ?*const Swapchain, slots: *[]surface.Slot) (Error || Allocator.Error)!Swapchain {
        return switch (self.*) {
            inline else => |*b, tag| @unionInit(Swapchain, @tagName(tag), try b.createSwapchain(@field(s.*, @tagName(tag)).?, p, if (old) |o| &@field(o.*, @tagName(tag)) else null, slots)),
        };
    }

    /// Destroys a swapchain with the semaphores of its `slots`; the queue is idle.
    pub fn destroySwapchain(self: *Device, sc: Swapchain, slots: []const surface.Slot) void {
        switch (self.*) {
            inline else => |*b, tag| b.destroySwapchain(@field(sc, @tagName(tag)), slots),
        }
    }

    /// Acquires an image of `sc`, waiting at most `timeout_ns`; `semaphore` is signalled when the image is free to use.
    pub fn acquireImage(self: *Device, sc: *const Swapchain, timeout_ns: u64, semaphore: Semaphore) surface.Acquire {
        return switch (self.*) {
            inline else => |*b, tag| b.acquireImage(&@field(sc.*, @tagName(tag)), timeout_ns, semaphore),
        };
    }

    /// Presents image `index` of `sc` once its present submission is done. The caller holds the queue.
    pub fn present(self: *Device, sc: *const Swapchain, index: u32) surface.Verdict {
        return switch (self.*) {
            inline else => |*b, tag| b.present(&@field(sc.*, @tagName(tag)), index),
        };
    }

    // ------------------------------------------------------------ commands

    /// The state (Vulkan: the layout) a scope that uses a texture of WebGPU usage `usage` as `usages` has it in, which the tracker
    /// compares and the texture commands are given.
    pub fn scopeState(self: *const Device, usages: state.TextureUsages, usage: u64) u32 {
        return switch (self.*) {
            inline else => |*b| b.scopeState(usages, usage),
        };
    }

    /// Records the barriers of `b` (a `Barriers`), if there are any.
    pub fn emitBarriers(self: *Device, cmd: Commands, b: anytype) void {
        switch (self.*) {
            inline else => |*d, tag| d.emitBarriers(@field(cmd, @tagName(tag)), &@field(b.*, @tagName(tag))),
        }
    }

    /// Records what makes the writes so far visible to the host (Vulkan's `HOST` barrier).
    pub fn hostVisible(self: *Device, cmd: Commands) void {
        switch (self.*) {
            inline else => |*b, tag| b.hostVisible(@field(cmd, @tagName(tag))),
        }
    }

    /// Records a copy of `size` bytes from `src` at `src_offset` to `dst` at `dst_offset`.
    pub fn copyBuffer(self: *Device, cmd: Commands, src: *const Buffer, src_offset: u64, dst: *const Buffer, dst_offset: u64, size: u64) void {
        switch (self.*) {
            inline else => |*b, tag| b.copyBuffer(@field(cmd, @tagName(tag)), src, src_offset, dst, dst_offset, size),
        }
    }

    /// The usage the zero-fill of `tex` (`clearTexture`) has it in: Vulkan clears every texture as a copy destination, D3D12 one
    /// created renderable as an attachment.
    pub fn clearUsage(self: *const Device, tex: *const texture.Texture) state.TextureUsage {
        return switch (self.*) {
            inline else => |*b| b.clearUsage(tex),
        };
    }

    /// Records the zero-fill of a run of `tex`'s subresources, `tex` being in state `st` (the scope state of `clearUsage`).
    pub fn clearTexture(self: *Device, cmd: Commands, tex: *const texture.Texture, st: u32, run: texture.Texture.Run) void {
        switch (self.*) {
            inline else => |*b, tag| b.clearTexture(@field(cmd, @tagName(tag)), tex, st, run),
        }
    }

    /// Records a copy from `buf` into `tex` (in state `st`).
    pub fn copyBufferToTexture(self: *Device, cmd: Commands, buf: *const Buffer, tex: *const texture.Texture, st: u32, copy: BufferTextureCopy) void {
        switch (self.*) {
            inline else => |*b, tag| b.copyBufferToTexture(@field(cmd, @tagName(tag)), buf, tex, st, copy),
        }
    }

    /// Records a copy from `tex` (in state `st`) into `buf`.
    pub fn copyTextureToBuffer(self: *Device, cmd: Commands, tex: *const texture.Texture, st: u32, buf: *const Buffer, copy: BufferTextureCopy) void {
        switch (self.*) {
            inline else => |*b, tag| b.copyTextureToBuffer(@field(cmd, @tagName(tag)), tex, st, buf, copy),
        }
    }

    /// Records a copy of `extent` from `src_region` of `src` (in `src_state`) to `dst_region` of `dst` (in `dst_state`).
    pub fn copyTexture(self: *Device, cmd: Commands, src: *const texture.Texture, src_state: u32, src_region: texture.TexelRegion, dst: *const texture.Texture, dst_state: u32, dst_region: texture.TexelRegion, extent: texture.Triple) void {
        switch (self.*) {
            inline else => |*b, tag| b.copyTexture(@field(cmd, @tagName(tag)), src, src_state, src_region, dst, dst_state, dst_region, extent),
        }
    }

    /// Begins the render pass `pass`.
    pub fn beginPass(self: *Device, cmd: Commands, pass: *const PassDesc) void {
        switch (self.*) {
            inline else => |*b, tag| b.beginPass(@field(cmd, @tagName(tag)), pass),
        }
    }

    /// Ends the render pass `pass`, the one `beginPass` was given.
    pub fn endPass(self: *Device, cmd: Commands, pass: *const PassDesc) void {
        switch (self.*) {
            inline else => |*b, tag| b.endPass(@field(cmd, @tagName(tag)), pass),
        }
    }

    /// Sets the viewport, in WebGPU's terms.
    pub fn setViewport(self: *Device, cmd: Commands, x: f32, y: f32, w: f32, h: f32, min_depth: f32, max_depth: f32) void {
        switch (self.*) {
            inline else => |*b, tag| b.setViewport(@field(cmd, @tagName(tag)), x, y, w, h, min_depth, max_depth),
        }
    }

    /// Sets the scissor rectangle.
    pub fn setScissor(self: *Device, cmd: Commands, x: u32, y: u32, w: u32, h: u32) void {
        switch (self.*) {
            inline else => |*b, tag| b.setScissor(@field(cmd, @tagName(tag)), x, y, w, h),
        }
    }

    /// Sets the stencil reference.
    pub fn setStencilReference(self: *Device, cmd: Commands, reference: u32) void {
        switch (self.*) {
            inline else => |*b, tag| b.setStencilReference(@field(cmd, @tagName(tag)), reference),
        }
    }

    /// Binds a compute pipeline.
    pub fn bindComputePipeline(self: *Device, cmd: Commands, p: *const ComputePipeline) void {
        switch (self.*) {
            inline else => |*b, tag| b.bindComputePipeline(@field(cmd, @tagName(tag)), p),
        }
    }

    /// Binds a render pipeline.
    pub fn bindRenderPipeline(self: *Device, cmd: Commands, p: *const RenderPipeline) void {
        switch (self.*) {
            inline else => |*b, tag| b.bindRenderPipeline(@field(cmd, @tagName(tag)), p),
        }
    }

    /// Binds `group` as group `index` of `l`, for dispatches (`compute`) or draws.
    pub fn bindGroup(self: *Device, cmd: Commands, compute: bool, l: *const PipelineLayout, index: u32, group: *const BindGroup) void {
        switch (self.*) {
            inline else => |*b, tag| b.bindGroup(@field(cmd, @tagName(tag)), compute, l, index, group),
        }
    }

    /// Binds `buf` at `offset` as vertex buffer `slot`.
    pub fn bindVertexBuffer(self: *Device, cmd: Commands, slot: u32, buf: *const Buffer, offset: u64) void {
        switch (self.*) {
            inline else => |*b, tag| b.bindVertexBuffer(@field(cmd, @tagName(tag)), slot, buf, offset),
        }
    }

    /// Binds `buf` at `offset` as the index buffer, of format `f`.
    pub fn bindIndexBuffer(self: *Device, cmd: Commands, buf: *const Buffer, offset: u64, f: render_pipeline.IndexFormat) void {
        switch (self.*) {
            inline else => |*b, tag| b.bindIndexBuffer(@field(cmd, @tagName(tag)), buf, offset, f),
        }
    }

    /// Records a draw.
    pub fn draw(self: *Device, cmd: Commands, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) void {
        switch (self.*) {
            inline else => |*b, tag| b.draw(@field(cmd, @tagName(tag)), vertex_count, instance_count, first_vertex, first_instance),
        }
    }

    /// Records an indexed draw.
    pub fn drawIndexed(self: *Device, cmd: Commands, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void {
        switch (self.*) {
            inline else => |*b, tag| b.drawIndexed(@field(cmd, @tagName(tag)), index_count, instance_count, first_index, base_vertex, first_instance),
        }
    }

    /// Records a dispatch.
    pub fn dispatch(self: *Device, cmd: Commands, x: u32, y: u32, z: u32) void {
        switch (self.*) {
            inline else => |*b, tag| b.dispatch(@field(cmd, @tagName(tag)), x, y, z),
        }
    }

    /// Records the write of timestamp query `index` of `set`, once everything recorded before it is done.
    pub fn writeTimestamp(self: *Device, cmd: Commands, set: *const QuerySet, index: u32) void {
        switch (self.*) {
            inline else => |*b, tag| b.writeTimestamp(@field(cmd, @tagName(tag)), set, index),
        }
    }

    /// Records the reset of `count` queries of `set` from `first`, which a write needs first (outside any render pass).
    pub fn resetQueries(self: *Device, cmd: Commands, set: *const QuerySet, first: u32, count: u32) void {
        switch (self.*) {
            inline else => |*b, tag| b.resetQueries(@field(cmd, @tagName(tag)), set, first, count),
        }
    }

    /// Records the copy of `count` written queries of `set` from `first` to `dst` at `offset`, as 64-bit values.
    pub fn copyQueryResults(self: *Device, cmd: Commands, set: *const QuerySet, first: u32, count: u32, dst: *const Buffer, offset: u64) void {
        switch (self.*) {
            inline else => |*b, tag| b.copyQueryResults(@field(cmd, @tagName(tag)), set, first, count, dst, offset),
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
