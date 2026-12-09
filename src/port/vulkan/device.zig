//! Vulkan's half of the device and its queue (`docs/design/d3d12-backend.md`, "Core and backends"): `VkDevice` with the features
//! the port enables, its one queue, the timeline semaphore whose value is the last serial the GPU finished (on the Vulkan 1.1 path a
//! fence per submission instead, `vulkan/fences.zig`), the command pool and
//! its recycled command buffers, the memory sub-allocator's Vulkan side, the descriptor pools, and the creation and destruction
//! of buffers, images, views, samplers, shader modules and query pools. The other objects and the commands are in the files
//! named after them, and are methods here too. The core keeps the serials, the submissions, retirement, the deferred frees,
//! the hang timeout and every lock: each call here is made under the locks the core documents, and none takes one but the fences'
//! own.
const std = @import("std");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const alloc = @import("../alloc.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const texture = @import("../texture.zig");
const vk_instance = @import("instance.zig");
const vk_adapter = @import("adapter.zig");
const vk_buffer = @import("buffer.zig");
const vk_texture = @import("texture.zig");
const vk_sampler = @import("sampler.zig");
const vk_layout = @import("layout.zig");
const vk_bind_group = @import("bind_group.zig");
const vk_pipeline = @import("pipeline.zig");
const vk_surface = @import("surface.zig");
const vk_commands = @import("commands.zig");
const vk_fences = @import("fences.zig");
const vk_render_pass = @import("render_pass.zig");
const c = @import("c");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const FeatureSet = @import("../adapter.zig").FeatureSet;

/// A command buffer: recording, or handed to the queue.
pub const Commands = vc.VkCommandBuffer;

/// A binary semaphore a submission waits on or signals (a swapchain image's acquire and render-finished semaphores).
pub const Semaphore = vc.VkSemaphore;

/// A Vulkan shader module.
pub const ShaderModule = struct {
    handle: vc.VkShaderModule,
};

/// A pool of timestamp queries.
pub const QuerySet = struct {
    pool: vc.VkQueryPool,
};

/// Vulkan's memory categories (`alloc.Category`): buffers, and optimal-tiling images, kept apart so that
/// `bufferImageGranularity` never applies.
pub const memory_linear: alloc.Category = 0;
/// The optimal-tiling images' category.
pub const memory_optimal: alloc.Category = 1;

/// What can fail while opening a device.
pub const OpenError = vk.Error || error{MissingFunction};

/// wgz's own test builds (`abi.own_test_build`): whether devices of Vulkan 1.3 take the Vulkan 1.1 path, so the path runs on lavapipe
/// and the fake. Null: as `WGZ_VK_FORCE_1_1=1` says. Other builds, a dependent's tests among them, have no switch.
pub var force_fallback: if (abi.own_test_build) ?bool else void = if (abi.own_test_build) null else {};

/// Whether a device on `adapter` takes the Vulkan 1.1 path: it is below 1.3, or (wgz's own test builds) it is forced to.
pub fn takesFallback(adapter: *const vk_adapter.Adapter) bool {
    if (vk_adapter.takesFallback(&adapter.desc)) return true;
    if (!abi.own_test_build) return false;
    if (force_fallback) |f| return f;
    const v = std.c.getenv("WGZ_VK_FORCE_1_1") orelse return false;
    return std.mem.eql(u8, std.mem.span(v), "1");
}

/// A logical device and its queue.
pub const Device = struct {
    /// The physical device it was made on, and the instance; the core's adapter and instance outlive the device.
    adapter: *const vk_adapter.Adapter,
    instance: *const vk_instance.Instance,
    /// Allocates the lists below.
    gpa: Allocator,
    handle: vc.VkDevice,
    fns: vk.DeviceFns,
    queue: vc.VkQueue,
    /// Whether it takes the Vulkan 1.1 path (`docs/design/android.md`, "Vulkan 1.1 path"): render pass objects, a fence per submission,
    /// the first synchronization API, the shaders' 1.1 words, and no Vulkan 1.2 or 1.3 feature.
    fallback: bool,
    /// Counts submissions: each signals its serial. Null on the 1.1 path.
    timeline: vc.VkSemaphore,
    /// The 1.1 path's fence per submission.
    fences: vk_fences.Fences = .{},
    cmd_pool: vc.VkCommandPool,
    /// Command buffers made from the pool, and the ones free for reuse (its capacity is kept at `cmd_total`).
    cmd_total: usize = 0,
    free_cmds: std.ArrayList(vc.VkCommandBuffer) = .empty,
    memory: alloc.Allocator = undefined,
    /// The wait infos of the semaphores the next submission waits on (`noteWait`); on the 1.1 path the semaphores and their
    /// stages, as `vkQueueSubmit` takes them.
    wait_infos: std.ArrayList(vc.VkSemaphoreSubmitInfo) = .empty,
    wait_semaphores: std.ArrayList(vc.VkSemaphore) = .empty,
    wait_stages: std.ArrayList(vc.VkPipelineStageFlags) = .empty,
    /// The descriptor pools bind groups take their sets from.
    pools: vk_bind_group.Pools = .{},
    /// The 1.1 path's render passes and framebuffers.
    passes: vk_render_pass.Cache = .{},
    /// A failure while recording (a render pass or framebuffer the 1.1 path could not make), which the next `submit` answers
    /// with instead of submitting: the core loses the device, as for any failure at submission.
    record_failure: ?hal.Error = null,
    /// Whether the render pass being recorded could not begin, so its draws are left out (`beginPass`).
    pass_skipped: bool = false,
    /// The sampler an unbound element of a sampler binding array holds (`nullSampler`), once one was needed.
    null_sampler: vc.VkSampler = null,
    /// The pipeline cache every pipeline is made with (`openPipelineCache`), or null.
    pipeline_cache: vc.VkPipelineCache = null,

    /// Creates the device on `adapter` with its queue, timeline and command pool, enabling the Vulkan features of the WebGPU
    /// `features` it was asked for. The memory sub-allocator is started by `initMemory` once the device is where it stays. A
    /// failure leaves nothing behind.
    pub fn open(gpa: Allocator, adapter: *const vk_adapter.Adapter, features: FeatureSet) OpenError!Device {
        const instance = adapter.instance;
        const fallback = takesFallback(adapter);
        const handle = try createVkDevice(instance, adapter, fallback, features);
        const getter: vk.DeviceGetter = .{ .gdpa = instance.fns.vkGetDeviceProcAddr.? };
        var missing: []const u8 = "";
        const fns = vk.DeviceDispatch.load(handle, getter, &missing) catch |e| {
            if (getter.get(handle, "vkDestroyDevice")) |f| {
                const destroy_device: vc.PFN_vkDestroyDevice = @ptrCast(f);
                destroy_device.?(handle, null);
            }
            return e;
        };
        errdefer fns.vkDestroyDevice.?(handle, null);

        var queue: vc.VkQueue = null;
        fns.vkGetDeviceQueue.?(handle, adapter.desc.queue_family.?, 0, &queue);
        const timeline = if (fallback) null else try createTimeline(&fns, handle);
        errdefer if (timeline != null) fns.vkDestroySemaphore.?(handle, timeline, null);
        const pool_info: vc.VkCommandPoolCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            .flags = vc.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            .queueFamilyIndex = adapter.desc.queue_family.?,
        };
        var cmd_pool: vc.VkCommandPool = null;
        try vk.call(fns.vkCreateCommandPool, .{ handle, &pool_info, null, &cmd_pool });
        return .{ .adapter = adapter, .instance = instance, .gpa = gpa, .handle = handle, .fns = fns, .queue = queue, .fallback = fallback, .timeline = timeline, .cmd_pool = cmd_pool };
    }

    /// Starts the memory sub-allocator, whose callbacks point at this device: call it where the device stays.
    pub fn initMemory(self: *Device) Allocator.Error!void {
        const mem = &self.adapter.desc.memory;
        var heap_sizes: [vc.VK_MAX_MEMORY_TYPES]u64 = undefined;
        for (mem.memoryTypes[0..mem.memoryTypeCount], heap_sizes[0..mem.memoryTypeCount]) |ty, *size| size.* = mem.memoryHeaps[ty.heapIndex].size;
        self.memory = try alloc.Allocator.init(self.gpa, .{ .ctx = self, .allocate = backendAllocate, .free = backendFree }, heap_sizes[0..mem.memoryTypeCount]);
    }

    /// Destroys what `open` made, without the memory sub-allocator: a device whose `initMemory` failed.
    pub fn closeUnstarted(self: *Device) void {
        self.fns.vkDestroyCommandPool.?(self.handle, self.cmd_pool, null);
        self.fences.deinit(self.gpa, &self.fns, self.handle);
        if (self.timeline != null) self.fns.vkDestroySemaphore.?(self.handle, self.timeline, null);
        self.fns.vkDestroyDevice.?(self.handle, null);
    }

    /// Destroys the descriptor pools, frees the memory and destroys the command pool, the timeline or fences and the device.
    /// Everything made from it is gone already.
    pub fn close(self: *Device) void {
        self.wait_infos.deinit(self.gpa);
        self.wait_semaphores.deinit(self.gpa);
        self.wait_stages.deinit(self.gpa);
        self.free_cmds.deinit(self.gpa);
        self.pools.deinit(self);
        if (self.null_sampler != null) self.fns.vkDestroySampler.?(self.handle, self.null_sampler, null);
        if (self.pipeline_cache != null) self.fns.vkDestroyPipelineCache.?(self.handle, self.pipeline_cache, null);
        self.passes.deinit(self.gpa, &self.fns, self.handle);
        self.memory.deinit();
        self.closeUnstarted();
    }

    /// Makes the pipeline cache every pipeline is made with from then on, seeded with `seed` (data `pipelineCacheData` gave on a
    /// device of the same identity, or none). A failure leaves the device without one, which makes pipelines as before.
    pub fn openPipelineCache(self: *Device, seed: []const u8) void {
        const info: vc.VkPipelineCacheCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO,
            .initialDataSize = seed.len,
            .pInitialData = if (seed.len != 0) seed.ptr else null,
        };
        var cache: vc.VkPipelineCache = null;
        vk.call(self.fns.vkCreatePipelineCache, .{ self.handle, &info, null, &cache }) catch return;
        self.pipeline_cache = cache;
    }

    /// The pipeline cache's data, allocated from `gpa`; empty without a cache or when the driver gives none.
    pub fn pipelineCacheData(self: *Device, gpa: Allocator) Allocator.Error![]u8 {
        if (self.pipeline_cache == null) return &.{};
        var size: usize = 0;
        _ = self.fns.vkGetPipelineCacheData.?(self.handle, self.pipeline_cache, &size, null);
        const buf = try gpa.alloc(u8, size);
        defer gpa.free(buf);
        // `INCOMPLETE` (pipelines made in between grew the cache) still writes valid data, as much as fits.
        const r = self.fns.vkGetPipelineCacheData.?(self.handle, self.pipeline_cache, &size, buf.ptr);
        return gpa.dupe(u8, buf[0..if (r < 0) 0 else size]);
    }

    /// Waits for the device to finish everything (at once on a lost device). A failure is ignored: the device is going.
    pub fn waitIdle(self: *Device) void {
        vk.call(self.fns.vkDeviceWaitIdle, .{self.handle}) catch {};
    }

    // ------------------------------------------------------------ the other files' objects and commands

    /// `vk_layout.createBindGroupLayout`, as a method.
    pub const createBindGroupLayout = vk_layout.createBindGroupLayout;
    /// `vk_layout.destroyBindGroupLayout`, as a method.
    pub const destroyBindGroupLayout = vk_layout.destroyBindGroupLayout;
    /// `vk_layout.createPipelineLayout`, as a method.
    pub const createPipelineLayout = vk_layout.createPipelineLayout;
    /// `vk_layout.destroyPipelineLayout`, as a method.
    pub const destroyPipelineLayout = vk_layout.destroyPipelineLayout;
    /// `vk_bind_group.scratch`, as a method.
    pub const bindGroupScratch = vk_bind_group.scratch;
    /// `vk_bind_group.freeScratch`, as a method.
    pub const freeBindGroupScratch = vk_bind_group.freeScratch;
    /// `vk_bind_group.createBindGroup`, as a method.
    pub const createBindGroup = vk_bind_group.createBindGroup;
    /// `vk_bind_group.destroyBindGroup`, as a method.
    pub const destroyBindGroup = vk_bind_group.destroyBindGroup;
    /// `vk_pipeline.createComputePipeline`, as a method.
    pub const createComputePipeline = vk_pipeline.createComputePipeline;
    /// `vk_pipeline.createRenderPipeline`, as a method.
    pub const createRenderPipeline = vk_pipeline.createRenderPipeline;
    /// `vk_pipeline.destroyPipeline`, as a method.
    pub const destroyPipeline = vk_pipeline.destroyPipeline;
    /// A new swapchain retires the old one (`oldSwapchain`), which may still be in use: the queue need not idle first.
    pub const swapchain_needs_idle = false;
    /// `vk_surface.createSwapchain`, as a method.
    pub const createSwapchain = vk_surface.createSwapchain;
    /// `vk_surface.destroySwapchain`, as a method.
    pub const destroySwapchain = vk_surface.destroySwapchain;
    /// `vk_surface.acquire`, as a method.
    pub const acquireImage = vk_surface.acquire;
    /// `vk_surface.present`, as a method.
    pub const present = vk_surface.present;
    /// `vk_commands.scopeState`, as a method.
    pub const scopeState = vk_commands.scopeState;
    /// `vk_commands.clearUsage`, as a method.
    pub const clearUsage = vk_commands.clearUsage;
    /// `vk_commands.emitBarriers`, as a method.
    pub const emitBarriers = vk_commands.emitBarriers;
    /// `vk_commands.hostVisible`, as a method.
    pub const hostVisible = vk_commands.hostVisible;
    /// `vk_commands.copyBuffer`, as a method.
    pub const copyBuffer = vk_commands.copyBuffer;
    /// `vk_commands.clearTexture`, as a method.
    pub const clearTexture = vk_commands.clearTexture;
    /// `vk_commands.copyBufferToTexture`, as a method.
    pub const copyBufferToTexture = vk_commands.copyBufferToTexture;
    /// `vk_commands.copyTextureToBuffer`, as a method.
    pub const copyTextureToBuffer = vk_commands.copyTextureToBuffer;
    /// `vk_commands.copyTexture`, as a method.
    pub const copyTexture = vk_commands.copyTexture;
    /// `vk_commands.beginPass`, as a method.
    pub const beginPass = vk_commands.beginPass;
    /// `vk_commands.endPass`, as a method.
    pub const endPass = vk_commands.endPass;
    /// `vk_commands.setViewport`, as a method.
    pub const setViewport = vk_commands.setViewport;
    /// `vk_commands.setScissor`, as a method.
    pub const setScissor = vk_commands.setScissor;
    /// `vk_commands.setStencilReference`, as a method.
    pub const setStencilReference = vk_commands.setStencilReference;
    /// `vk_commands.bindComputePipeline`, as a method.
    pub const bindComputePipeline = vk_commands.bindComputePipeline;
    /// `vk_commands.bindRenderPipeline`, as a method.
    pub const bindRenderPipeline = vk_commands.bindRenderPipeline;
    /// `vk_commands.bindGroup`, as a method.
    pub const bindGroup = vk_commands.bindGroup;
    /// `vk_commands.setImmediates`, as a method.
    pub const setImmediates = vk_commands.setImmediates;
    /// `vk_commands.bindVertexBuffer`, as a method.
    pub const bindVertexBuffer = vk_commands.bindVertexBuffer;
    /// `vk_commands.bindIndexBuffer`, as a method.
    pub const bindIndexBuffer = vk_commands.bindIndexBuffer;
    /// `vk_commands.draw`, as a method.
    pub const draw = vk_commands.draw;
    /// `vk_commands.drawIndexed`, as a method.
    pub const drawIndexed = vk_commands.drawIndexed;
    /// `vk_commands.dispatch`, as a method.
    pub const dispatch = vk_commands.dispatch;
    /// `vk_commands.drawIndirect`, as a method.
    pub const drawIndirect = vk_commands.drawIndirect;
    /// `vk_commands.dispatchIndirect`, as a method.
    pub const dispatchIndirect = vk_commands.dispatchIndirect;
    /// `vk_commands.writeTimestamp`, as a method.
    pub const writeTimestamp = vk_commands.writeTimestamp;
    /// `vk_commands.beginOcclusionQuery`, as a method.
    pub const beginOcclusionQuery = vk_commands.beginOcclusionQuery;
    /// `vk_commands.endOcclusionQuery`, as a method.
    pub const endOcclusionQuery = vk_commands.endOcclusionQuery;
    /// `vk_commands.resetQueries`, as a method.
    pub const resetQueries = vk_commands.resetQueries;
    /// `vk_commands.copyQueryResults`, as a method.
    pub const copyQueryResults = vk_commands.copyQueryResults;
    /// `vk_commands.beginLabel`, as a method.
    pub const beginLabel = vk_commands.beginLabel;
    /// `vk_commands.endLabel`, as a method.
    pub const endLabel = vk_commands.endLabel;

    // ------------------------------------------------------------ memory

    fn backendAllocate(ctx: *anyopaque, memory_type: u32, size: u64, dedicated_for: u64, category: alloc.Category) hal.Error!alloc.Memory {
        const self: *Device = @ptrCast(@alignCast(ctx));
        const dedicated: vc.VkMemoryDedicatedAllocateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
            .buffer = if (category == memory_linear) vk.handleFrom(vc.VkBuffer, dedicated_for) else null,
            .image = if (category == memory_optimal) vk.handleFrom(vc.VkImage, dedicated_for) else null,
        };
        const info: vc.VkMemoryAllocateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .pNext = if (dedicated_for != 0) &dedicated else null,
            .allocationSize = size,
            .memoryTypeIndex = memory_type,
        };
        var memory: vc.VkDeviceMemory = null;
        try vk.call(self.fns.vkAllocateMemory, .{ self.handle, &info, null, &memory });
        const flags = self.adapter.desc.memory.memoryTypes[memory_type].propertyFlags;
        if (flags & vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT == 0) return .{ .handle = vk.handleBits(memory) };
        var mapped: ?*anyopaque = null;
        vk.call(self.fns.vkMapMemory, .{ self.handle, memory, 0, vc.VK_WHOLE_SIZE, 0, &mapped }) catch |e| {
            self.fns.vkFreeMemory.?(self.handle, memory, null);
            return e;
        };
        return .{ .handle = vk.handleBits(memory), .mapped = @ptrCast(mapped) };
    }

    fn backendFree(ctx: *anyopaque, memory: alloc.Memory) void {
        const self: *Device = @ptrCast(@alignCast(ctx));
        self.fns.vkFreeMemory.?(self.handle, vk.handleFrom(vc.VkDeviceMemory, memory.handle), null);
    }

    // ------------------------------------------------------------ buffers

    /// A buffer of `size` bytes for the WebGPU `usage`, in memory of `class`.
    pub fn createBuffer(self: *Device, size: u64, usage: u64, class: hal.MemoryClass) hal.Error!vk_buffer.Buffer {
        return self.makeBuffer(size, vk_buffer.vkUsage(usage), class);
    }

    /// A staging buffer of `size` bytes the CPU writes and copies read from.
    pub fn createStagingBuffer(self: *Device, size: u64) hal.Error!vk_buffer.Buffer {
        return self.makeBuffer(size, vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, .upload);
    }

    fn makeBuffer(self: *Device, size: u64, usage: vc.VkBufferUsageFlags, class: hal.MemoryClass) hal.Error!vk_buffer.Buffer {
        const info: vc.VkBufferCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .size = size,
            .usage = usage,
            .sharingMode = vc.VK_SHARING_MODE_EXCLUSIVE,
        };
        var buf: vc.VkBuffer = null;
        try vk.call(self.fns.vkCreateBuffer, .{ self.handle, &info, null, &buf });
        errdefer self.fns.vkDestroyBuffer.?(self.handle, buf, null);

        var dedicated: vc.VkMemoryDedicatedRequirements = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS };
        var req: vc.VkMemoryRequirements2 = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2, .pNext = &dedicated };
        const req_info: vc.VkBufferMemoryRequirementsInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_MEMORY_REQUIREMENTS_INFO_2, .buffer = buf };
        self.fns.vkGetBufferMemoryRequirements2.?(self.handle, &req_info, &req);
        const props = &self.adapter.desc.memory;
        const required, const preferred = vk_buffer.classFlags(class);
        const memory_type = vk_buffer.chooseMemoryType(props, req.memoryRequirements.memoryTypeBits, required, preferred) orelse return error.OutOfDeviceMemory;
        const flags = props.memoryTypes[memory_type].propertyFlags;
        var need = req.memoryRequirements.size;
        var alignment = req.memoryRequirements.alignment;
        if (flags & vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT != 0 and flags & vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT == 0) {
            // Flushes and invalidates cover whole atoms; this buffer's atoms must be its own.
            const atom = self.atomSize();
            alignment = @max(alignment, atom);
            need = std.mem.alignForward(u64, need, atom);
        }
        const allocation = try self.memory.alloc(.{
            .size = need,
            .alignment = alignment,
            .memory_type = memory_type,
            .category = memory_linear,
            .prefers_dedicated = dedicated.prefersDedicatedAllocation != 0 or dedicated.requiresDedicatedAllocation != 0,
            .resource = vk.handleBits(buf),
        });
        errdefer self.memory.free(allocation);
        const bind: vc.VkBindBufferMemoryInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_BIND_BUFFER_MEMORY_INFO,
            .buffer = buf,
            .memory = vk.handleFrom(vc.VkDeviceMemory, allocation.memory),
            .memoryOffset = allocation.offset,
        };
        try vk.call(self.fns.vkBindBufferMemory2, .{ self.handle, 1, &bind });
        return .{ .buffer = buf, .allocation = allocation, .host_coherent = flags & vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT != 0 };
    }

    fn atomSize(self: *const Device) u64 {
        return @max(self.adapter.desc.limits.nonCoherentAtomSize, 1);
    }

    /// Destroys a buffer and frees its memory; the GPU no longer uses it.
    pub fn destroyBuffer(self: *Device, b: vk_buffer.Buffer) void {
        self.fns.vkDestroyBuffer.?(self.handle, b.buffer, null);
        self.memory.free(b.allocation);
    }

    /// Flushes or invalidates `[offset, offset + size)` of a buffer in non-coherent memory, rounded out to `nonCoherentAtomSize` (the
    /// allocation owns whole atoms, see `makeBuffer`, so the range never reaches a neighbour).
    pub fn syncBuffer(self: *Device, b: *const vk_buffer.Buffer, offset: u64, size: u64, how: hal.HostSync) hal.Error!void {
        const a = b.allocation;
        const atom = self.atomSize();
        const begin = std.mem.alignBackward(u64, a.offset + offset, atom);
        const end = @min(std.mem.alignForward(u64, a.offset + offset + size, atom), a.block_size);
        const range: vc.VkMappedMemoryRange = .{
            .sType = vc.VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,
            .memory = vk.handleFrom(vc.VkDeviceMemory, a.memory),
            .offset = begin,
            .size = end - begin,
        };
        switch (how) {
            .flush => try vk.call(self.fns.vkFlushMappedMemoryRanges, .{ self.handle, 1, &range }),
            .invalidate => try vk.call(self.fns.vkInvalidateMappedMemoryRanges, .{ self.handle, 1, &range }),
        }
    }

    // ------------------------------------------------------------ textures

    /// An image for a texture of `info` made of `r`, bound to device-local memory.
    pub fn createTexture(self: *Device, info: texture.Info, r: format.Resolved) hal.Error!vk_texture.Texture {
        const image_info = vk_texture.imageInfo(info, r);
        var image: vc.VkImage = null;
        try vk.call(self.fns.vkCreateImage, .{ self.handle, &image_info, null, &image });
        errdefer self.fns.vkDestroyImage.?(self.handle, image, null);

        var dedicated: vc.VkMemoryDedicatedRequirements = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS };
        var req: vc.VkMemoryRequirements2 = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2, .pNext = &dedicated };
        const req_info: vc.VkImageMemoryRequirementsInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_REQUIREMENTS_INFO_2, .image = image };
        self.fns.vkGetImageMemoryRequirements2.?(self.handle, &req_info, &req);
        const required, const preferred = vk_buffer.classFlags(.device_local);
        const memory_type = vk_buffer.chooseMemoryType(&self.adapter.desc.memory, req.memoryRequirements.memoryTypeBits, required, preferred) orelse return error.OutOfDeviceMemory;
        const allocation = try self.memory.alloc(.{
            .size = req.memoryRequirements.size,
            .alignment = req.memoryRequirements.alignment,
            .memory_type = memory_type,
            .category = memory_optimal,
            .prefers_dedicated = dedicated.prefersDedicatedAllocation != 0 or dedicated.requiresDedicatedAllocation != 0,
            .resource = vk.handleBits(image),
        });
        errdefer self.memory.free(allocation);
        const bind: vc.VkBindImageMemoryInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO,
            .image = image,
            .memory = vk.handleFrom(vc.VkDeviceMemory, allocation.memory),
            .memoryOffset = allocation.offset,
        };
        try vk.call(self.fns.vkBindImageMemory2, .{ self.handle, 1, &bind });
        return .{ .image = image, .allocation = allocation };
    }

    /// Destroys an image the device made and frees its memory; the GPU no longer uses it.
    pub fn destroyTexture(self: *Device, tex: vk_texture.Texture) void {
        self.fns.vkDestroyImage.?(self.handle, tex.image, null);
        if (tex.allocation) |a| self.memory.free(a);
    }

    /// A view of `info` on `tex`, an image of `r`.
    pub fn createView(self: *Device, tex: *const vk_texture.Texture, info: texture.ViewInfo, r: format.Resolved) hal.Error!vk_texture.TextureView {
        const view_info = vk_texture.viewInfo(tex.image, info, r);
        var view: vc.VkImageView = null;
        try vk.call(self.fns.vkCreateImageView, .{ self.handle, &view_info, null, &view });
        return .{ .handle = view };
    }

    /// Destroys a view; nothing uses it any more.
    pub fn destroyView(self: *Device, view: vk_texture.TextureView) void {
        if (self.fallback) self.passes.forgetView(&self.fns, self.handle, view.handle);
        self.fns.vkDestroyImageView.?(self.handle, view.handle, null);
    }

    // ------------------------------------------------------------ samplers, shader modules, query sets

    /// The sampler of `d`, a descriptor the core validated.
    pub fn createSampler(self: *Device, d: *const c.WGPUSamplerDescriptor) hal.Error!vk_sampler.Sampler {
        const desc = &self.adapter.desc;
        const info = vk_sampler.createInfo(d, desc.features.sampler_anisotropy, desc.limits.maxSamplerAnisotropy);
        var handle: vc.VkSampler = null;
        try vk.call(self.fns.vkCreateSampler, .{ self.handle, &info, null, &handle });
        return .{ .handle = handle };
    }

    /// The sampler of WebGPU's default descriptor, made on first use and kept until the device closes: what an unbound element of
    /// a sampler binding array holds, since Vulkan has no null sampler. Called under the device mutex.
    pub fn nullSampler(self: *Device) hal.Error!vc.VkSampler {
        if (self.null_sampler == null) self.null_sampler = (try self.createSampler(&.{ .lodMaxClamp = 32, .maxAnisotropy = 1 })).handle;
        return self.null_sampler;
    }

    /// Destroys a sampler; nothing uses it any more.
    pub fn destroySampler(self: *Device, s: vk_sampler.Sampler) void {
        self.fns.vkDestroySampler.?(self.handle, s.handle, null);
    }

    /// The words of `src` this device takes: on the Vulkan 1.1 path its 1.1 words, unless it has none because they are the same.
    pub fn spirvOf(self: *const Device, src: hal.ShaderSource) []const u32 {
        return if (self.fallback and src.words_1_1.len != 0) src.words_1_1 else src.words;
    }

    /// The shader module of the SPIR-V of `src` this device takes (`spirvOf`).
    pub fn createShaderModule(self: *Device, src: hal.ShaderSource) hal.Error!ShaderModule {
        const words = self.spirvOf(src);
        const info: vc.VkShaderModuleCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
            .codeSize = words.len * 4,
            .pCode = words.ptr,
        };
        var handle: vc.VkShaderModule = null;
        try vk.call(self.fns.vkCreateShaderModule, .{ self.handle, &info, null, &handle });
        return .{ .handle = handle };
    }

    /// Destroys a shader module.
    pub fn destroyShaderModule(self: *Device, m: ShaderModule) void {
        self.fns.vkDestroyShaderModule.?(self.handle, m.handle, null);
    }

    /// A pool of `count` queries of `kind`.
    pub fn createQuerySet(self: *Device, kind: hal.QueryType, count: u32) hal.Error!QuerySet {
        const info: vc.VkQueryPoolCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = if (kind == .occlusion) vc.VK_QUERY_TYPE_OCCLUSION else vc.VK_QUERY_TYPE_TIMESTAMP,
            .queryCount = count,
        };
        var pool: vc.VkQueryPool = null;
        try vk.call(self.fns.vkCreateQueryPool, .{ self.handle, &info, null, &pool });
        return .{ .pool = pool };
    }

    /// Destroys a query pool; the GPU no longer uses it.
    pub fn destroyQuerySet(self: *Device, q: QuerySet) void {
        self.fns.vkDestroyQueryPool.?(self.handle, q.pool, null);
    }

    // ------------------------------------------------------------ commands and the queue

    /// A command buffer in the recording state: a recycled one or a new one.
    pub fn beginCommands(self: *Device) hal.Error!Commands {
        var cmd: vc.VkCommandBuffer = null;
        const recycled = self.free_cmds.pop();
        if (recycled) |old| {
            cmd = old;
        } else {
            self.free_cmds.ensureTotalCapacity(self.gpa, self.cmd_total + 1) catch return error.OutOfHostMemory;
            const info: vc.VkCommandBufferAllocateInfo = .{
                .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                .commandPool = self.cmd_pool,
                .level = vc.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                .commandBufferCount = 1,
            };
            try vk.call(self.fns.vkAllocateCommandBuffers, .{ self.handle, &info, &cmd });
            self.cmd_total += 1;
        }
        errdefer self.free_cmds.appendAssumeCapacity(cmd);
        if (recycled != null) try vk.call(self.fns.vkResetCommandBuffer, .{ cmd, 0 });
        const begin: vc.VkCommandBufferBeginInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = vc.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        try vk.call(self.fns.vkBeginCommandBuffer, .{ cmd, &begin });
        return cmd;
    }

    /// Takes back a command buffer whose submission completed, or that was never submitted. Cannot fail: `beginCommands` kept room.
    pub fn recycleCommands(self: *Device, cmd: Commands) void {
        self.free_cmds.appendAssumeCapacity(cmd);
    }

    /// Makes `semaphore` a wait of the next submission, at every stage.
    pub fn noteWait(self: *Device, semaphore: Semaphore) error{OutOfMemory}!void {
        if (self.fallback) {
            try self.wait_semaphores.ensureUnusedCapacity(self.gpa, 1);
            try self.wait_stages.append(self.gpa, vc.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT);
            self.wait_semaphores.appendAssumeCapacity(semaphore);
            return;
        }
        try self.wait_infos.append(self.gpa, .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = semaphore,
            .stageMask = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        });
    }

    /// Forgets the waits noted since the last submission.
    pub fn clearWaits(self: *Device) void {
        self.wait_infos.clearRetainingCapacity();
        self.wait_semaphores.clearRetainingCapacity();
        self.wait_stages.clearRetainingCapacity();
    }

    /// Ends `cmds` and hands them to the queue as one submission that waits on the noted semaphores and signals `serial` on the
    /// timeline, and `signal` if given. The caller holds the queue. On `DeviceLost` the queue is drained first: whatever it still
    /// runs must finish before the loss frees what it uses (a lost GPU is idle at once; an injected loss, `fault.failDriver`,
    /// leaves the real one running earlier work).
    pub fn submit(self: *Device, cmds: []const Commands, serial: u64, signal: ?Semaphore) hal.Error!void {
        if (self.record_failure) |e| {
            self.record_failure = null;
            return e;
        }
        if (self.fallback) return self.submitFenced(cmds, serial, signal);
        var infos: [2]vc.VkCommandBufferSubmitInfo = undefined;
        for (cmds, infos[0..cmds.len]) |cmd, *info| {
            try vk.call(self.fns.vkEndCommandBuffer, .{cmd});
            info.* = .{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = cmd };
        }
        var signals: [2]vc.VkSemaphoreSubmitInfo = .{ .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = self.timeline,
            .value = serial,
            .stageMask = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        }, .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = signal orelse null,
            .stageMask = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        } };
        const info: vc.VkSubmitInfo2 = .{
            .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
            .waitSemaphoreInfoCount = @intCast(self.wait_infos.items.len),
            .pWaitSemaphoreInfos = self.wait_infos.items.ptr,
            .commandBufferInfoCount = @intCast(cmds.len),
            .pCommandBufferInfos = &infos,
            .signalSemaphoreInfoCount = if (signal != null) 2 else 1,
            .pSignalSemaphoreInfos = &signals,
        };
        vk.call(self.fns.vkQueueSubmit2, .{ self.queue, 1, &info, null }) catch |e| {
            if (e == error.DeviceLost) _ = self.fns.vkQueueWaitIdle.?(self.queue);
            return e;
        };
    }

    /// `submit` on the 1.1 path: `vkQueueSubmit` with a fence that signals when the GPU finishes `serial`.
    fn submitFenced(self: *Device, cmds: []const Commands, serial: u64, signal: ?Semaphore) hal.Error!void {
        for (cmds) |cmd| try vk.call(self.fns.vkEndCommandBuffer, .{cmd});
        const fence = try self.fences.take(self.gpa, &self.fns, self.handle);
        const signals = [1]vc.VkSemaphore{signal orelse null};
        const info: vc.VkSubmitInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .waitSemaphoreCount = @intCast(self.wait_semaphores.items.len),
            .pWaitSemaphores = self.wait_semaphores.items.ptr,
            .pWaitDstStageMask = self.wait_stages.items.ptr,
            .commandBufferCount = @intCast(cmds.len),
            .pCommandBuffers = cmds.ptr,
            .signalSemaphoreCount = @intFromBool(signal != null),
            .pSignalSemaphores = &signals,
        };
        vk.call(self.fns.vkQueueSubmit, .{ self.queue, 1, &info, fence }) catch |e| {
            self.fences.unused(fence);
            if (e == error.DeviceLost) _ = self.fns.vkQueueWaitIdle.?(self.queue);
            return e;
        };
        self.fences.submitted(serial, fence);
    }

    /// The last serial the GPU finished (the timeline's value, or on the 1.1 path the newest signalled fence's).
    pub fn completed(self: *Device) hal.Error!u64 {
        if (self.fallback) return self.fences.completed(&self.fns, self.handle);
        var value: u64 = 0;
        try vk.call(self.fns.vkGetSemaphoreCounterValue, .{ self.handle, self.timeline, &value });
        return value;
    }

    /// Waits until the GPU finishes serial `serial`, for at most `timeout_ns`: `error.Timeout` if it does not (a serial not
    /// submitted yet is one the timeline has not reached). `vkWaitSemaphores` reads no bookkeeping of the device, so it needs no
    /// lock; the 1.1 path's fences take their own (`Fences.wait`).
    pub fn wait(self: *Device, serial: u64, timeout_ns: u64) hal.Error!void {
        if (self.fallback) return self.fences.wait(&self.fns, self.handle, serial, timeout_ns);
        var value = serial;
        const info: vc.VkSemaphoreWaitInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO,
            .semaphoreCount = 1,
            .pSemaphores = &self.timeline,
            .pValues = &value,
        };
        try vk.call(self.fns.vkWaitSemaphores, .{ self.handle, &info, timeout_ns });
    }

    /// The Vulkan command behind `call`.
    pub fn callName(self: *const Device, call: hal.Call) []const u8 {
        return switch (call) {
            .submit => if (self.fallback) "vkQueueSubmit" else "vkQueueSubmit2",
            .completed => if (self.fallback) "vkGetFenceStatus" else "vkGetSemaphoreCounterValue",
            .wait => if (self.fallback) "vkWaitForFences" else "vkWaitSemaphores",
            .wait_queue => "vkQueueWaitIdle",
            // Vulkan has no composition surface.
            .create_swapchain, .create_composition_swapchain => "vkCreateSwapchainKHR",
            .acquire => "vkAcquireNextImageKHR",
            .present => "vkQueuePresentKHR",
        };
    }

    /// Waits until the queue has finished everything it was given, presentation included. The caller holds the queue.
    pub fn waitQueue(self: *Device) hal.Error!void {
        try vk.call(self.fns.vkQueueWaitIdle, .{self.queue});
    }

    /// Records a zero fill of `[offset, offset + size)` of `b` (both multiples of 4).
    pub fn clearBuffer(self: *Device, cmd: Commands, b: *const vk_buffer.Buffer, offset: u64, size: u64) void {
        self.fns.vkCmdFillBuffer.?(cmd, b.buffer, offset, size, 0);
    }
};

/// The Vulkan 1.1, 1.2 and 1.3 features a device on the 1.3 path enables, and `VK_EXT_robustness2`'s for `binding_arrays`. One on
/// the 1.1 path enables none of Vulkan 1.2 and 1.3, which a 1.1 device does not know; for `shader_f16` it chains the 16-bit
/// storage features (core in 1.1) and `VK_KHR_shader_float16_int8`'s `shaderFloat16` (core in 1.2), for `shader_int64_atomics`
/// `VK_KHR_shader_atomic_int64`'s (core in 1.2), for `subgroups` with `shader_f16` `VK_KHR_shader_subgroup_extended_types`'s (core in
/// 1.2), and nothing otherwise.
pub const LaterFeatures = struct {
    v11: vc.VkPhysicalDeviceVulkan11Features,
    v12: vc.VkPhysicalDeviceVulkan12Features,
    v13: vc.VkPhysicalDeviceVulkan13Features,
    r2: vc.VkPhysicalDeviceRobustness2FeaturesEXT,
    s16: vc.VkPhysicalDevice16BitStorageFeatures,
    f16: vc.VkPhysicalDeviceShaderFloat16Int8Features,
    a64: vc.VkPhysicalDeviceShaderAtomicInt64Features,
    sext: vc.VkPhysicalDeviceShaderSubgroupExtendedTypesFeatures,

    /// Fills the features and chains them, `v11`, `v12`, `v13`, then `r2` when `wanted` holds `binding_arrays`: the head of the
    /// chain. On the 1.1 path (`fallback`) it is `s16` then `f16` when `wanted` holds `shader_f16`, then `a64` when it holds
    /// `shader_int64_atomics`, then `sext` when it holds `subgroups` and `shader_f16`, else null. Of the optional
    /// ones, `drawIndirectCount` is on when `wanted` holds `multi_draw_indirect_count`, `shaderSampledImageArrayNonUniformIndexing`
    /// and `nullDescriptor` when it holds `binding_arrays`, and `shaderFloat16` and the 16-bit storage features when it holds
    /// `shader_f16`, and `shaderBufferInt64Atomics` and `shaderSharedInt64Atomics` when it holds `shader_int64_atomics`. Call where
    /// `self` stays.
    pub fn init(self: *LaterFeatures, fallback: bool, wanted: FeatureSet) ?*anyopaque {
        const half: vc.VkBool32 = @intFromBool(wanted.contains(.shader_f16));
        const wide = wanted.contains(.shader_int64_atomics);
        // An f16 in a subgroup operation (both features asked) needs `shaderSubgroupExtendedTypes`.
        const sub_half = wanted.contains(.subgroups) and wanted.contains(.shader_f16);
        if (fallback) {
            var head: ?*anyopaque = null;
            if (sub_half) {
                self.sext = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_SUBGROUP_EXTENDED_TYPES_FEATURES, .shaderSubgroupExtendedTypes = vc.VK_TRUE };
                head = &self.sext;
            }
            if (wide) {
                self.a64 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES, .pNext = head, .shaderBufferInt64Atomics = vc.VK_TRUE, .shaderSharedInt64Atomics = vc.VK_TRUE };
                head = &self.a64;
            }
            if (half != 0) {
                self.f16 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES, .pNext = head, .shaderFloat16 = vc.VK_TRUE };
                self.s16 = .{
                    .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES,
                    .pNext = &self.f16,
                    .storageBuffer16BitAccess = vc.VK_TRUE,
                    .uniformAndStorageBuffer16BitAccess = vc.VK_TRUE,
                    .storageInputOutput16 = vc.VK_TRUE,
                };
                head = &self.s16;
            }
            return head;
        }
        const arrays = wanted.contains(.binding_arrays);
        self.r2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT, .nullDescriptor = vc.VK_TRUE };
        self.v13 = .{
            .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            .pNext = if (arrays) &self.r2 else null,
            .synchronization2 = vc.VK_TRUE,
            .dynamicRendering = vc.VK_TRUE,
            // Vulkan 1.3 requires these; the SPIR-V from the WGSL front end relies on them (`spirv-emitter.md`).
            .maintenance4 = vc.VK_TRUE,
            .robustImageAccess = vc.VK_TRUE,
            .shaderDemoteToHelperInvocation = vc.VK_TRUE,
            .shaderZeroInitializeWorkgroupMemory = vc.VK_TRUE,
        };
        self.v12 = .{
            .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
            .pNext = &self.v13,
            .timelineSemaphore = vc.VK_TRUE,
            .uniformBufferStandardLayout = vc.VK_TRUE,
            .drawIndirectCount = @intFromBool(wanted.contains(.multi_draw_indirect_count)),
            .shaderSampledImageArrayNonUniformIndexing = @intFromBool(arrays),
            .shaderFloat16 = half,
            .shaderBufferInt64Atomics = @intFromBool(wide),
            .shaderSharedInt64Atomics = @intFromBool(wide),
            .shaderSubgroupExtendedTypes = @intFromBool(sub_half),
        };
        self.v11 = .{
            .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
            .pNext = &self.v12,
            .storageBuffer16BitAccess = half,
            .uniformAndStorageBuffer16BitAccess = half,
            .storageInputOutput16 = half,
        };
        return &self.v11;
    }
};

fn createVkDevice(instance: *const vk_instance.Instance, adapter: *const vk_adapter.Adapter, fallback: bool, wanted: FeatureSet) vk.Error!vc.VkDevice {
    const f = adapter.desc.features;
    var later: LaterFeatures = undefined;
    var features: vc.VkPhysicalDeviceFeatures2 = .{
        .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
        .pNext = later.init(fallback, wanted),
        .features = .{
            .independentBlend = vc.VK_TRUE,
            .fragmentStoresAndAtomics = vc.VK_TRUE,
            .fullDrawIndexUint32 = vc.VK_TRUE,
            .depthBiasClamp = vc.VK_TRUE,
            .robustBufferAccess = vc.VK_TRUE,
            .samplerAnisotropy = @intFromBool(f.sampler_anisotropy),
            .shaderStorageImageExtendedFormats = @intFromBool(f.shader_storage_image_extended_formats),
            .shaderStorageImageWriteWithoutFormat = @intFromBool(f.shader_storage_image_write_without_format),
            .sampleRateShading = @intFromBool(f.sample_rate_shading),
            // A native or optional feature's Vulkan feature is enabled only on a device asked for it, so a call that needs it
            // and reaches the driver without it is the driver's error, not hidden by the feature being on anyway.
            .drawIndirectFirstInstance = @intFromBool(wanted.contains(.indirect_first_instance)),
            .multiDrawIndirect = @intFromBool(wanted.contains(.multi_draw_indirect)),
            .depthClamp = @intFromBool(wanted.contains(.depth_clip_control)),
            .shaderClipDistance = @intFromBool(wanted.contains(.clip_distances)),
            .dualSrcBlend = @intFromBool(wanted.contains(.dual_source_blending)),
            .shaderInt64 = @intFromBool(wanted.contains(.shader_int64)),
        },
    };
    const priority: f32 = 1.0;
    const queue_info: vc.VkDeviceQueueCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = adapter.desc.queue_family.?,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    var extensions: [5][*:0]const u8 = undefined;
    var ext_count: u32 = 0;
    if (adapter.desc.has_swapchain) {
        extensions[ext_count] = "VK_KHR_swapchain";
        ext_count += 1;
    }
    // `binding_arrays` is reported only where the extension is, and never on the 1.1 path.
    if (wanted.contains(.binding_arrays)) {
        extensions[ext_count] = "VK_EXT_robustness2";
        ext_count += 1;
    }
    // Below Vulkan 1.2 `shaderFloat16` is the extension's, which `shader_f16` is reported only with.
    if (fallback and wanted.contains(.shader_f16) and adapter.desc.api_version < vk.makeVersion(1, 2, 0)) {
        extensions[ext_count] = vk_adapter.shader_float16_int8;
        ext_count += 1;
    }
    // Likewise `VK_KHR_shader_atomic_int64`.
    if (fallback and wanted.contains(.shader_int64_atomics) and adapter.desc.api_version < vk.makeVersion(1, 2, 0)) {
        extensions[ext_count] = vk_adapter.shader_atomic_int64;
        ext_count += 1;
    }
    // And `VK_KHR_shader_subgroup_extended_types`, for an f16 in a subgroup operation.
    if (fallback and wanted.contains(.subgroups) and wanted.contains(.shader_f16) and adapter.desc.api_version < vk.makeVersion(1, 2, 0)) {
        extensions[ext_count] = vk_adapter.shader_subgroup_extended_types;
        ext_count += 1;
    }
    const info: vc.VkDeviceCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = &features,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queue_info,
        .enabledExtensionCount = ext_count,
        .ppEnabledExtensionNames = @ptrCast(&extensions),
    };
    var handle: vc.VkDevice = null;
    try vk.call(instance.fns.vkCreateDevice, .{ adapter.physical, &info, null, &handle });
    return handle;
}

fn createTimeline(fns: *const vk.DeviceFns, device: vc.VkDevice) vk.Error!vc.VkSemaphore {
    var type_info: vc.VkSemaphoreTypeCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
        .semaphoreType = vc.VK_SEMAPHORE_TYPE_TIMELINE,
        .initialValue = 0,
    };
    const info: vc.VkSemaphoreCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &type_info };
    var semaphore: vc.VkSemaphore = null;
    try vk.call(fns.vkCreateSemaphore, .{ device, &info, null, &semaphore });
    return semaphore;
}

test "a loss names the Vulkan command that failed" {
    var dev: Device = undefined;
    dev.fallback = true;
    try std.testing.expectEqualStrings("vkQueueSubmit", dev.callName(.submit));
    try std.testing.expectEqualStrings("vkWaitForFences", dev.callName(.wait));
    try std.testing.expectEqualStrings("vkGetFenceStatus", dev.callName(.completed));
    dev.fallback = false;
    try std.testing.expectEqualStrings("vkQueueSubmit2", dev.callName(.submit));
    try std.testing.expectEqualStrings("vkWaitSemaphores", dev.callName(.wait));
    try std.testing.expectEqualStrings("vkGetSemaphoreCounterValue", dev.callName(.completed));
    try std.testing.expectEqualStrings("vkQueueWaitIdle", dev.callName(.wait_queue));
    try std.testing.expectEqualStrings("vkCreateSwapchainKHR", dev.callName(.create_swapchain));
    try std.testing.expectEqualStrings("vkAcquireNextImageKHR", dev.callName(.acquire));
    try std.testing.expectEqualStrings("vkQueuePresentKHR", dev.callName(.present));
}

test "a device on the 1.1 path takes a module's 1.1 words, or its words when it has none; the 1.3 path its words" {
    const words = [_]u32{ 1, 2 };
    const words_1_1 = [_]u32{ 3, 4, 5 };
    var dev: Device = undefined;
    dev.fallback = true;
    try std.testing.expectEqualSlices(u32, &words_1_1, dev.spirvOf(.{ .words = &words, .words_1_1 = &words_1_1, .dxil = null }));
    try std.testing.expectEqualSlices(u32, &words, dev.spirvOf(.{ .words = &words, .dxil = null }));
    dev.fallback = false;
    try std.testing.expectEqualSlices(u32, &words, dev.spirvOf(.{ .words = &words, .words_1_1 = &words_1_1, .dxil = null }));
}

/// The `VkPhysicalDeviceVulkan12Features` after the head of a 1.3 path's chain, `VkPhysicalDeviceVulkan11Features`.
fn v12Of(head: ?*anyopaque) *const vc.VkPhysicalDeviceVulkan12Features {
    const v11: *const vc.VkPhysicalDeviceVulkan11Features = @ptrCast(@alignCast(head.?));
    std.debug.assert(v11.sType == vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES);
    return @ptrCast(@alignCast(v11.pNext.?));
}

test "a device on the 1.3 path chains its Vulkan 1.1, 1.2 and 1.3 features, and one on the 1.1 path none" {
    var later: LaterFeatures = undefined;
    const full = v12Of(later.init(false, .initOne(.multi_draw_indirect_count)));
    try std.testing.expect(full.timelineSemaphore != 0 and full.uniformBufferStandardLayout != 0 and full.drawIndirectCount != 0);
    const v13: *const vc.VkPhysicalDeviceVulkan13Features = @ptrCast(@alignCast(full.pNext.?));
    try std.testing.expect(v13.synchronization2 != 0 and v13.dynamicRendering != 0 and v13.shaderDemoteToHelperInvocation != 0);
    try std.testing.expectEqual(@as(?*anyopaque, null), later.init(true, .empty));
    const plain = v12Of(later.init(false, .empty));
    try std.testing.expectEqual(@as(vc.VkBool32, 0), plain.shaderFloat16);
    try std.testing.expectEqual(@as(vc.VkBool32, 0), plain.drawIndirectCount);
    try std.testing.expectEqual(@as(vc.VkBool32, 0), plain.shaderSampledImageArrayNonUniformIndexing);
    try std.testing.expectEqual(@as(?*anyopaque, null), @as(*const vc.VkPhysicalDeviceVulkan13Features, @ptrCast(@alignCast(plain.pNext.?))).pNext);
    // binding_arrays chains robustness2's null descriptors after 1.3, and enables non-uniform indexing.
    const arrays = v12Of(later.init(false, .initOne(.binding_arrays)));
    try std.testing.expectEqual(@as(vc.VkBool32, 1), arrays.shaderSampledImageArrayNonUniformIndexing);
    const r2: *const vc.VkPhysicalDeviceRobustness2FeaturesEXT = @ptrCast(@alignCast(@as(*const vc.VkPhysicalDeviceVulkan13Features, @ptrCast(@alignCast(arrays.pNext.?))).pNext.?));
    try std.testing.expectEqual(@as(vc.VkBool32, 1), r2.nullDescriptor);
}
