//! What the port's core and its backends share (`docs/design/d3d12-backend.md`, "Core and backends"): the error set every backend
//! call maps its failures into, and the backend objects the core holds. Each object is a union over the backends compiled in, and
//! every call dispatches with `switch (x) { inline else => |*b| b.f(...) }`: with one backend the union has one field and the
//! switch folds, so there is no vtable. The core validates, counts references, keeps serials and state, and calls these; nothing
//! here takes a lock or reports an error to the user.
const std = @import("std");
const c = @import("c");
const events = @import("events.zig");
const format = @import("format.zig");
const shader = @import("shader.zig");
const texture = @import("texture.zig");
const adapter_mod = @import("adapter.zig");
const vk_instance = @import("vulkan/instance.zig");
const vk_adapter = @import("vulkan/adapter.zig");
const vk_device = @import("vulkan/device.zig");
const vk_buffer = @import("vulkan/buffer.zig");
const vk_texture = @import("vulkan/texture.zig");
const vk_sampler = @import("vulkan/sampler.zig");

const Allocator = std.mem.Allocator;

/// Every way a backend call the port makes can fail: Vulkan's `VkResult` errors (`vk.check`), and D3D12's `HRESULT`s mapped into
/// the same names. `PoolFull` is a descriptor pool or heap with no room left for a request.
pub const Error = error{ OutOfHostMemory, OutOfDeviceMemory, DeviceLost, SurfaceLost, OutOfDate, Timeout, NotReady, PoolFull, Unknown };

/// The backends compiled in.
pub const Backend = enum { vulkan };

/// Whether a backend the port was built with is `backend` (`requestAdapter`'s `backendType`).
pub fn offers(backend: c.WGPUBackendType) bool {
    return backend == c.WGPUBackendType_Vulkan;
}

/// Where the backends' entry points come from: the system's (the Vulkan loader, opened at runtime), or a test double of the
/// Vulkan backend (`fake_vk.zig`).
pub const Source = vk_instance.Source;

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

/// What an instance bring-up gives: a running instance, or why there is none (every `requestAdapter` then answers with it).
pub const Started = union(enum) {
    live: Instance,
    unavailable: events.Message,
};

/// A running backend instance.
pub const Instance = union(Backend) {
    vulkan: vk_instance.Instance,

    /// Brings the backend up from `source`, with its validation (the Vulkan validation layer) if `want_validation` and it is
    /// there. Allocates only temporarily, from `gpa`.
    pub fn bringUp(gpa: Allocator, source: Source, want_validation: bool) Started {
        return switch (vk_instance.bringUp(gpa, source, want_validation)) {
            .live => |l| .{ .live = .{ .vulkan = l } },
            .unavailable => |m| .{ .unavailable = m },
        };
    }

    /// Ends the instance. Every adapter's device is gone.
    pub fn destroy(self: *Instance) void {
        switch (self.*) {
            inline else => |*b| b.destroy(),
        }
    }

    /// The adapters, allocated from `gpa` (the caller frees the slice).
    pub fn enumerate(self: *const Instance, gpa: Allocator) (Error || Allocator.Error)![]Adapter {
        return switch (self.*) {
            inline else => |*b| b.enumerate(gpa, Adapter),
        };
    }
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
            inline else => |*b| b.coherent,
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

/// A logical device and its queue.
pub const Device = union(Backend) {
    vulkan: vk_device.Device,

    /// What can fail while opening a device.
    pub const OpenError = vk_device.OpenError;

    /// Opens a device on `adapter` under `instance`. Its memory starts with `initMemory`, where the device stays. A failure leaves
    /// nothing behind.
    pub fn open(gpa: Allocator, instance: *const Instance, adapter: *const Adapter) OpenError!Device {
        return switch (adapter.*) {
            inline else => |*a, tag| @unionInit(Device, @tagName(tag), try @FieldType(Device, @tagName(tag)).open(gpa, &@field(instance, @tagName(tag)), a)),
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

    /// Waits until the GPU finishes `serial`, for at most `timeout_ns`: `error.Timeout` if it does not.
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
};
