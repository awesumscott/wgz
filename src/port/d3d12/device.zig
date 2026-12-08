//! D3D12's half of the device and its queue (`docs/design/d3d12-backend.md`, "Core and backends"): `ID3D12Device` at feature level
//! 11_0, its direct queue, the fence whose value is the last serial the GPU finished, a second fence for waiting the queue idle,
//! the command allocators and lists, recycled, the memory sub-allocator over `ID3D12Heap`s, buffers, textures, views, the binding
//! model, shader modules and compute pipelines, and the debug layer's messages. The core keeps the serials, the submissions,
//! retirement, the hang timeout and every lock: each call here is made under the locks the core documents, and only the fence
//! waits, which run with no core lock, guard bookkeeping of their own.
//!
//! It makes every object the core holds (render pipelines and query sets last, B7). A backend call the core never makes of it
//! (`syncBuffer`: its mapped memory is coherent) is not declared here, and `hal` leaves it out (`hal.builds`).
const std = @import("std");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const layout = @import("../layout.zig");
const texture = @import("../texture.zig");
const object = @import("../object.zig");
const d3d_adapter = @import("adapter.zig");
const d3d_instance = @import("instance.zig");
const d3d_texture = @import("texture.zig");
const d3d_surface = @import("surface.zig");
const d3d_commands = @import("commands.zig");
const d3d_buffer = @import("buffer.zig");
const d3d_copy = @import("copy.zig");
const sync = @import("sync.zig");
const binding = @import("binding.zig");
const d3d_pipeline = @import("pipeline.zig");
const abi = @import("shader_abi");
const bind_group = @import("../bind_group.zig");
const surface = @import("../surface.zig");
const render_pipeline = @import("../render_pipeline.zig");
const alloc = @import("../alloc.zig");
const c = @import("c");

const Allocator = std.mem.Allocator;
const dc = d3d.c;

pub const Buffer = d3d_buffer.Buffer;
pub const Texture = d3d_texture.Texture;
pub const TextureView = d3d_texture.TextureView;
pub const Sampler = binding.Sampler;
pub const ShaderModule = d3d_pipeline.ShaderModule;
/// A query set: a timestamp or an occlusion query heap. D3D12's queries need no reset.
pub const QuerySet = struct { heap: *dc.ID3D12QueryHeap, count: u32, kind: hal.QueryType };
/// What a submission and a present wait on: nothing, the queue keeps their order.
pub const Semaphore = void;
pub const BindGroupLayout = binding.BindGroupLayout;
pub const PipelineLayout = binding.PipelineLayout;
pub const BindGroup = binding.BindGroup;
pub const BindGroupScratch = *binding.Scratch;
pub const ComputePipeline = d3d_pipeline.ComputePipeline;
pub const RenderPipeline = d3d_pipeline.RenderPipeline;
pub const SurfaceCaps = d3d_surface.Caps;
pub const Swapchain = d3d_surface.Swapchain;
pub const Barriers = d3d_commands.Barriers;
pub const BufferScope = d3d_commands.BufferScope;

/// A command allocator and the list recording into it.
pub const CommandList = struct {
    allocator: *dc.ID3D12CommandAllocator,
    list: *dc.ID3D12GraphicsCommandList,
    /// Whether the list is recording (it is made so, and `Reset` makes it so again).
    open: bool = true,
    /// Set anew each time the list starts recording, which is the start of what the buffers' states are kept for
    /// (`d3d12/buffer.zig`): the list is executed alone, and D3D12 returns the buffers to `COMMON` after it.
    epoch: u64 = 0,
    /// The root parameter a dispatch sets `num_workgroups` in: the bound compute pipeline's, when its shader reads it.
    dispatch_constants: ?u8 = null,
    /// The command signature of an indirect dispatch led by those constants: the bound compute pipeline's, when it reads them.
    compute_signature: ?*dc.ID3D12CommandSignature = null,
    /// The compute root signature set, which is set again only when another is wanted (that forgets the tables set under it).
    compute_root: ?*dc.ID3D12RootSignature = null,
    /// Draws' state: the root signature set (as `compute_root`), the render pipeline bound and the state object set, and the
    /// vertex buffers and index format bound. A vertex buffer's view takes its stride from the pipeline, so a slot is set at a draw
    /// when it or the stride changed (`vertex_dirty`).
    graphics_root: ?*dc.ID3D12RootSignature = null,
    pipeline: ?*const d3d_pipeline.RenderPipeline = null,
    pso: ?*dc.ID3D12PipelineState = null,
    vertex: [render_pipeline.max_vertex_buffers]VertexBinding = @splat(.{}),
    vertex_dirty: u32 = 0,
    index_format: render_pipeline.IndexFormat = .uint32,

    /// A vertex buffer bound: where its data starts, and how much of the buffer is left from there.
    pub const VertexBinding = struct { address: u64 = 0, size: u32 = 0 };

    /// Forgets what recording left bound, for a list that starts recording again.
    fn restart(self: *CommandList, epoch: u64) void {
        self.* = .{ .allocator = self.allocator, .list = self.list, .epoch = epoch };
    }
};

/// The size of the device's zeroed upload buffer, which zero-fills take their bytes from.
pub const zero_bytes: u64 = 1 << 20;

/// The heap size the sub-allocator sizes its blocks by (`alloc.block_size` each, since this is at least eight of them).
const heap_size: u64 = 1 << 34;

/// A command list: recording, or handed to the queue.
pub const Commands = *CommandList;

/// What can fail while opening a device.
pub const OpenError = d3d.Error || Allocator.Error;

/// Where the debug layer's messages go; tests swap it to see them.
pub var message_sink: *const fn (level: std.log.Level, msg: []const u8) void = logMessage;

fn logMessage(level: std.log.Level, msg: []const u8) void {
    switch (level) {
        inline else => |l| if (comptime std.log.logEnabled(l, .d3d12)) std.options.logFn(l, .d3d12, "{s}", .{msg}),
    }
}

/// The log level of a debug-layer message's severity: corruption and errors are errors (a test that logs one fails).
pub fn messageLevel(severity: dc.D3D12_MESSAGE_SEVERITY) std.log.Level {
    return switch (severity) {
        dc.D3D12_MESSAGE_SEVERITY_CORRUPTION, dc.D3D12_MESSAGE_SEVERITY_ERROR => .err,
        dc.D3D12_MESSAGE_SEVERITY_WARNING => .warn,
        dc.D3D12_MESSAGE_SEVERITY_INFO => .info,
        else => .debug,
    };
}

/// `message_sink` of a message at `severity`.
fn sinkSeverity(severity: dc.D3D12_MESSAGE_SEVERITY, msg: []const u8) void {
    message_sink(messageLevel(severity), msg);
}

/// A logical device and its direct queue.
pub const Device = struct {
    adapter: *const d3d_adapter.Adapter,
    entry: *const d3d.Entry,
    /// Allocates the lists below.
    gpa: Allocator,
    device: *dc.ID3D12Device,
    queue: *dc.ID3D12CommandQueue,
    /// Signalled with each submission's serial.
    fence: *dc.ID3D12Fence,
    /// Signalled by `waitQueue` alone, with `idle_value`, so the serials' fence never runs ahead of the submissions.
    idle_fence: *dc.ID3D12Fence,
    idle_value: u64 = 0,
    /// The debug layer's message queue, when the layer is on.
    info_queue: ?*dc.ID3D12InfoQueue = null,
    /// Render-target views: a swapchain's back buffers' and every view's.
    rtvs: d3d_texture.CpuHeap,
    /// Depth-stencil views: every depth attachment view's.
    dsvs: d3d_texture.CpuHeap,
    /// The slots of `rtvs` and `dsvs` a clear writes its view into: the command list reads it when the clear is recorded.
    scratch_rtv: u32,
    scratch_dsv: u32,
    /// The slot of `dsvs` a pass that holds an aspect read-only writes its read-only depth-stencil view into: `OMSetRenderTargets`
    /// reads it when it is recorded.
    pass_dsv: u32,
    /// The shader-visible heaps of views and samplers, bound in every command list (`d3d12/binding.zig`).
    views: binding.GpuHeap,
    sampler_heap: binding.GpuHeap,
    /// The sampler descriptions samplers have, and the sampler tables groups share.
    sampler_cache: binding.SamplerCache = .{},
    tables: binding.SamplerTables = .{},
    /// The id in `sampler_cache` of the sampler an unbound element of a sampler binding array is (`binding.default_sampler_desc`),
    /// taken on first use and kept with the cache.
    null_sampler: ?u32 = null,
    /// A committed upload buffer of `zero_bytes` zeros.
    zeros: *dc.ID3D12Resource,
    /// The command signatures of indirect draws, indexed draws and dispatches whose records are the arguments alone.
    signatures: [3]*dc.ID3D12CommandSignature,
    /// The sub-allocator, from `initMemory` on.
    memory: alloc.Allocator = undefined,
    /// The epoch the next command list to start recording takes.
    next_epoch: u64 = 1,
    /// Every command list made, and the ones free for reuse (its capacity is kept at `lists.len`).
    lists: std.ArrayList(*CommandList) = .empty,
    free: std.ArrayList(*CommandList) = .empty,
    /// Events a wait gave up on while the fence still names them: closing one could let the fence signal whatever reuses its
    /// handle, so they live until the fences are gone. Guarded by `wait_mutex`, which waits take with no core lock held.
    parked: std.ArrayList(d3d.c.HANDLE) = .empty,
    wait_mutex: object.Mutex = .{},
    /// The pipeline library every pipeline state is looked up in and stored to (`openPipelineCache`), or null; the bytes it was
    /// made from, which it reads for as long as it lives; and the lock its calls take, since pipelines are made on any thread.
    library: ?*dc.ID3D12PipelineLibrary = null,
    library_seed: []u8 = &.{},
    library_mutex: object.Mutex = .{},

    /// Makes the device on `adapter` at feature level 11_0, with its queue, fences and the command signatures of indirect calls.
    /// The features asked for need nothing enabled on D3D12. A failure leaves nothing behind.
    pub fn open(gpa: Allocator, adapter: *const d3d_adapter.Adapter, _: @import("../adapter.zig").FeatureSet) OpenError!Device {
        const instance = adapter.instance;
        const found = try instance.findAdapter(&adapter.desc);
        var raw: ?*anyopaque = null;
        const made = instance.entry.createDevice(@ptrCast(found), dc.D3D_FEATURE_LEVEL_11_0, &d3d.iid.ID3D12Device, &raw);
        d3d.release(found);
        try d3d.check(made);
        const device: *dc.ID3D12Device = @ptrCast(@alignCast(raw.?));
        errdefer d3d.release(device);

        const queue_desc: dc.D3D12_COMMAND_QUEUE_DESC = .{ .Type = dc.D3D12_COMMAND_LIST_TYPE_DIRECT };
        const queue = try create(dc.ID3D12CommandQueue, device, "CreateCommandQueue", .{&queue_desc}, &d3d.iid.ID3D12CommandQueue);
        errdefer d3d.release(queue);
        const fence = try create(dc.ID3D12Fence, device, "CreateFence", .{ @as(u64, 0), dc.D3D12_FENCE_FLAG_NONE }, &d3d.iid.ID3D12Fence);
        errdefer d3d.release(fence);
        const idle_fence = try create(dc.ID3D12Fence, device, "CreateFence", .{ @as(u64, 0), dc.D3D12_FENCE_FLAG_NONE }, &d3d.iid.ID3D12Fence);
        errdefer d3d.release(idle_fence);
        var rtvs = try d3d_texture.CpuHeap.init(gpa, device, dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV, d3d_texture.rtv_capacity);
        errdefer rtvs.deinit();
        var dsvs = try d3d_texture.CpuHeap.init(gpa, device, dc.D3D12_DESCRIPTOR_HEAP_TYPE_DSV, d3d_texture.dsv_capacity);
        errdefer dsvs.deinit();
        const scratch_rtv = try rtvs.take();
        const scratch_dsv = try dsvs.take();
        const pass_dsv = try dsvs.take();
        var views = try binding.GpuHeap.init(gpa, device, dc.D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, binding.view_capacity);
        errdefer views.deinit();
        var sampler_heap = try binding.GpuHeap.init(gpa, device, dc.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER, binding.sampler_capacity);
        errdefer sampler_heap.deinit();
        const zeros = try makeZeros(device);
        errdefer d3d.release(zeros);
        var signatures: [3]*dc.ID3D12CommandSignature = undefined;
        var signed: usize = 0;
        errdefer for (signatures[0..signed]) |sig| d3d.release(sig);
        for ([_]d3d_pipeline.IndirectKind{ .draw, .draw_indexed, .dispatch }) |kind| {
            signatures[signed] = try d3d_pipeline.commandSignature(device, kind, null, null);
            signed += 1;
        }
        var info_queue: ?*dc.ID3D12InfoQueue = null;
        if (instance.debug) {
            var q: ?*anyopaque = null;
            if (d3d.invoke(device, "QueryInterface", .{ &d3d.iid.ID3D12InfoQueue, &q }) >= 0) {
                info_queue = @ptrCast(@alignCast(q.?));
                quietClearValues(info_queue.?);
            }
        }
        return .{ .adapter = adapter, .entry = instance.entry, .gpa = gpa, .device = device, .queue = queue, .fence = fence, .idle_fence = idle_fence, .info_queue = info_queue, .rtvs = rtvs, .dsvs = dsvs, .scratch_rtv = scratch_rtv, .scratch_dsv = scratch_dsv, .pass_dsv = pass_dsv, .views = views, .sampler_heap = sampler_heap, .zeros = zeros, .signatures = signatures };
    }

    /// The debug layer's messages the device keeps out of its log: that a clear's value is not the one its resource was made with
    /// (or that none was given). It is advice about speed, and the port cannot take it: WebGPU names a clear value per pass, not
    /// when the texture is made, and every lazy zero-fill is a clear too.
    /// The pipeline library's misses are no errors either: a state not in it yet, a store another thread made first, and a
    /// library the driver will not read (another driver's), which starts empty instead.
    pub const quiet_messages = [_]dc.D3D12_MESSAGE_ID{
        dc.D3D12_MESSAGE_ID_CLEARRENDERTARGETVIEW_MISMATCHINGCLEARVALUE,
        dc.D3D12_MESSAGE_ID_CLEARDEPTHSTENCILVIEW_MISMATCHINGCLEARVALUE,
        dc.D3D12_MESSAGE_ID_LOADPIPELINE_NAMENOTFOUND,
        dc.D3D12_MESSAGE_ID_STOREPIPELINE_DUPLICATENAME,
        dc.D3D12_MESSAGE_ID_CREATEPIPELINELIBRARY_DRIVERVERSIONMISMATCH,
        dc.D3D12_MESSAGE_ID_CREATEPIPELINELIBRARY_ADAPTERVERSIONMISMATCH,
    };

    /// Keeps `quiet_messages` out of `q`'s storage. A failure leaves them in, which only logs warnings.
    fn quietClearValues(q: *dc.ID3D12InfoQueue) void {
        var ids = quiet_messages;
        var filter: dc.D3D12_INFO_QUEUE_FILTER = .{};
        filter.DenyList.NumIDs = ids.len;
        filter.DenyList.pIDList = &ids;
        _ = d3d.invoke(q, "PushStorageFilter", .{&filter});
    }

    /// The zeroed upload buffer: committed, mapped once to be zeroed (an upload heap's memory is the CPU's to fill).
    fn makeZeros(device: *dc.ID3D12Device) d3d.Error!*dc.ID3D12Resource {
        const props: dc.D3D12_HEAP_PROPERTIES = .{ .Type = dc.D3D12_HEAP_TYPE_UPLOAD };
        const desc = d3d_buffer.description(zero_bytes, 0);
        const zeros = try create(dc.ID3D12Resource, device, "CreateCommittedResource", .{ &props, @as(dc.D3D12_HEAP_FLAGS, dc.D3D12_HEAP_FLAG_NONE), &desc, d3d_buffer.MemoryType.upload.initialState(), null }, &d3d.iid.ID3D12Resource);
        errdefer d3d.release(zeros);
        const none: dc.D3D12_RANGE = .{};
        var p: ?*anyopaque = null;
        try d3d.call(zeros, "Map", .{ @as(dc.UINT, 0), &none, &p });
        @memset(@as([*]u8, @ptrCast(p.?))[0..zero_bytes], 0);
        d3d.invoke(zeros, "Unmap", .{ @as(dc.UINT, 0), null });
        return zeros;
    }

    /// Calls the creating method `name` of `parent` with `args` followed by `riid` and the out pointer, and returns the object.
    fn create(comptime T: type, parent: anytype, comptime name: []const u8, args: anytype, riid: *const dc.IID) d3d.Error!*T {
        var raw: ?*anyopaque = null;
        try d3d.call(parent, name, args ++ .{ riid, &raw });
        return @ptrCast(@alignCast(raw.?));
    }

    /// Starts the sub-allocator, whose blocks are `ID3D12Heap`s; the device is where it stays.
    pub fn initMemory(self: *Device) Allocator.Error!void {
        const sizes: [3]u64 = @splat(heap_size);
        self.memory = try .init(self.gpa, .{ .ctx = self, .allocate = allocateHeap, .free = freeHeap }, &sizes);
    }

    /// A heap of `size` bytes of memory type `memory_type` (`d3d12/buffer.zig`'s heap types) for resources of `category`.
    fn allocateHeap(ctx: *anyopaque, memory_type: u32, size: u64, _: u64, category: alloc.Category) hal.Error!alloc.Memory {
        const self: *Device = @ptrCast(@alignCast(ctx));
        const kind: d3d_buffer.Category = @fromBackingInt(@intCast(category));
        const alignment = kind.alignment();
        const desc: dc.D3D12_HEAP_DESC = .{
            .SizeInBytes = std.mem.alignForward(u64, size, alignment),
            .Properties = .{ .Type = @as(d3d_buffer.MemoryType, @fromBackingInt(@intCast(memory_type))).heapType() },
            .Alignment = alignment,
            .Flags = kind.heapFlags(),
        };
        const heap = try create(dc.ID3D12Heap, self.device, "CreateHeap", .{&desc}, &d3d.iid.ID3D12Heap);
        return .{ .handle = @intFromPtr(heap) };
    }

    fn freeHeap(_: *anyopaque, memory: alloc.Memory) void {
        d3d.release(@as(*dc.ID3D12Heap, @ptrFromInt(memory.handle)));
    }

    /// Releases what `open` made.
    pub fn closeUnstarted(self: *Device) void {
        self.drainMessages();
        if (self.info_queue) |q| d3d.release(q);
        for (self.signatures) |sig| d3d.release(sig);
        d3d.release(self.zeros);
        self.sampler_cache.deinit(self.gpa);
        self.sampler_heap.deinit();
        self.views.deinit();
        self.dsvs.deinit();
        self.rtvs.deinit();
        d3d.release(self.idle_fence);
        d3d.release(self.fence);
        d3d.release(self.queue);
        d3d.release(self.device);
        for (self.parked.items) |e| self.entry.closeEvent(e);
        self.parked.deinit(self.gpa);
    }

    /// Releases the command lists and everything `open` made. Everything made from the device is gone, and the queue is idle.
    pub fn close(self: *Device) void {
        for (self.lists.items) |l| {
            d3d.release(l.list);
            d3d.release(l.allocator);
            self.gpa.destroy(l);
        }
        self.lists.deinit(self.gpa);
        self.free.deinit(self.gpa);
        if (self.library) |lib| d3d.release(lib);
        self.gpa.free(self.library_seed);
        self.memory.deinit();
        self.closeUnstarted();
    }

    /// Makes the pipeline library every pipeline state is looked up in and stored to from then on, from `seed` (a library
    /// `pipelineCacheData` serialised on a device of the same identity, or none). A seed the driver will not read gives an empty
    /// library; a device without `ID3D12Device1`, or a library the driver cannot make, leaves the device without one.
    pub fn openPipelineCache(self: *Device, seed: []const u8) void {
        var raw: ?*anyopaque = null;
        if (d3d.invoke(self.device, "QueryInterface", .{ &d3d.iid.ID3D12Device1, &raw }) < 0) return;
        const device1: *dc.ID3D12Device1 = @ptrCast(@alignCast(raw.?));
        defer d3d.release(device1);
        const copy = self.gpa.dupe(u8, seed) catch return;
        self.library = makeLibrary(device1, copy);
        if (self.library != null) {
            self.library_seed = copy;
            return;
        }
        self.gpa.free(copy);
        if (seed.len != 0) self.library = makeLibrary(device1, &.{});
    }

    fn makeLibrary(device1: *dc.ID3D12Device1, blob: []const u8) ?*dc.ID3D12PipelineLibrary {
        var raw: ?*anyopaque = null;
        d3d.call(device1, "CreatePipelineLibrary", .{ if (blob.len != 0) blob.ptr else null, blob.len, &d3d.iid.ID3D12PipelineLibrary, &raw }) catch return null;
        return @ptrCast(@alignCast(raw.?));
    }

    /// The pipeline library serialised, allocated from `gpa`; empty without a library or when it cannot be serialised.
    pub fn pipelineCacheData(self: *Device, gpa: Allocator) Allocator.Error![]u8 {
        const lib = self.library orelse return &.{};
        self.library_mutex.lock();
        defer self.library_mutex.unlock();
        const out = try gpa.alloc(u8, d3d.invoke(lib, "GetSerializedSize", .{}));
        d3d.call(lib, "Serialize", .{ out.ptr, out.len }) catch {
            gpa.free(out);
            return &.{};
        };
        return out;
    }

    /// The pipeline library and its lock, as pipeline creation takes them.
    fn pipelineLibrary(self: *Device) d3d_pipeline.Library {
        return .{ .library = self.library, .mutex = &self.library_mutex };
    }

    /// Waits for the queue to finish everything (at once on a removed device). A failure is ignored: the device is going.
    pub fn waitIdle(self: *Device) void {
        self.waitQueue() catch {};
    }

    /// The D3D12 call behind `call`.
    pub fn callName(_: *const Device, call: hal.Call) []const u8 {
        return switch (call) {
            .submit => "ID3D12CommandQueue::ExecuteCommandLists",
            .completed => "ID3D12Fence::GetCompletedValue",
            .wait => "ID3D12Fence::SetEventOnCompletion",
            .wait_queue => "ID3D12CommandQueue::Signal",
            .create_swapchain => "IDXGIFactory2::CreateSwapChainForHwnd",
            .create_composition_swapchain => "IDXGIFactory2::CreateSwapChainForComposition",
            .acquire => "WaitForSingleObjectEx",
            .present => "IDXGISwapChain1::Present",
        };
    }

    /// Why D3D12 removed the device, for the loss message: `GetDeviceRemovedReason` named in `buf`, or null while it answers
    /// `S_OK` (the device is not removed).
    pub fn removedReason(self: *const Device, buf: []u8) ?[]const u8 {
        const result = d3d.invoke(self.device, "GetDeviceRemovedReason", .{});
        if (result == d3d.S_OK) return null;
        return std.fmt.bufPrint(buf, "GetDeviceRemovedReason: {f}", .{d3d.resultName(result)}) catch buf;
    }

    // ------------------------------------------------------------ objects

    /// A buffer of `size` bytes for the WebGPU `usage`, placed in a heap of `class`'s type; an upload or readback buffer is mapped
    /// for its life. A failure leaves nothing behind.
    pub fn createBuffer(self: *Device, size: u64, usage: u64, class: hal.MemoryClass) hal.Error!Buffer {
        const kind = d3d_buffer.MemoryType.of(class);
        const bytes = d3d_buffer.width(size);
        const track = self.gpa.create(Buffer.Track) catch return error.OutOfHostMemory;
        errdefer self.gpa.destroy(track);
        track.* = .{};
        const a = try self.memory.alloc(.{
            .size = std.mem.alignForward(u64, bytes, d3d_buffer.placement),
            .alignment = d3d_buffer.placement,
            .memory_type = @backingInt(kind),
            .category = @backingInt(d3d_buffer.Category.buffer),
        });
        errdefer self.memory.free(a);
        const desc = d3d_buffer.description(bytes, usage);
        const heap: *dc.ID3D12Heap = @ptrFromInt(a.memory);
        const resource = try create(dc.ID3D12Resource, self.device, "CreatePlacedResource", .{ heap, a.offset, &desc, kind.initialState(), null }, &d3d.iid.ID3D12Resource);
        errdefer d3d.release(resource);
        var mapped: ?[*]u8 = null;
        if (kind != .default) {
            // The CPU reads none of an upload buffer, and all of a readback one.
            const none: dc.D3D12_RANGE = .{};
            var p: ?*anyopaque = null;
            try d3d.call(resource, "Map", .{ @as(dc.UINT, 0), if (kind == .upload) &none else null, &p });
            mapped = @ptrCast(p.?);
        }
        return .{ .resource = resource, .size = bytes, .allocation = a, .bytes = mapped, .kind = kind, .track = track };
    }

    /// A staging buffer of `size` bytes in an upload heap.
    pub fn createStagingBuffer(self: *Device, size: u64) hal.Error!Buffer {
        return self.createBuffer(size, c.WGPUBufferUsage_CopySrc, .upload);
    }

    /// Releases a buffer and frees its memory; the GPU no longer uses it.
    pub fn destroyBuffer(self: *Device, b: Buffer) void {
        if (b.bytes != null) {
            const none: dc.D3D12_RANGE = .{};
            // What the CPU wrote of an upload buffer is all of it; it wrote none of a readback one.
            d3d.invoke(b.resource, "Unmap", .{ @as(dc.UINT, 0), if (b.kind == .readback) &none else null });
        }
        d3d.release(b.resource);
        self.memory.free(b.allocation);
        self.gpa.destroy(b.track);
    }

    /// `d3d12/commands.zig`.
    pub const copyBuffer = d3d_commands.copyBuffer;
    /// `d3d12/commands.zig`.
    pub const clearBuffer = d3d_commands.clearBuffer;

    /// A texture of `info` made of `r`, placed in a heap of the textures' or the render and depth textures' category at the size and
    /// alignment `GetResourceAllocationInfo` gives. Every subresource starts in `COMMON`. A failure leaves nothing behind.
    pub fn createTexture(self: *Device, info: texture.Info, r: format.Resolved) hal.Error!Texture {
        const desc = d3d_texture.description(info, r);
        var need: dc.D3D12_RESOURCE_ALLOCATION_INFO = undefined;
        _ = d3d.invoke(self.device, "GetResourceAllocationInfo", .{ &need, @as(dc.UINT, 0), @as(dc.UINT, 1), &desc });
        // D3D12 answers `UINT64_MAX` for a texture it will not make.
        if (need.SizeInBytes == std.math.maxInt(u64)) return error.OutOfDeviceMemory;
        const category: d3d_buffer.Category = if (d3d_texture.isTarget(&desc)) .target else .texture;
        const a = try self.memory.alloc(.{
            .size = std.mem.alignForward(u64, need.SizeInBytes, need.Alignment),
            .alignment = need.Alignment,
            .memory_type = @backingInt(d3d_buffer.MemoryType.default),
            .category = @backingInt(category),
        });
        errdefer self.memory.free(a);
        const heap: *dc.ID3D12Heap = @ptrFromInt(a.memory);
        const resource = try create(dc.ID3D12Resource, self.device, "CreatePlacedResource", .{ heap, a.offset, &desc, sync.common, null }, &d3d.iid.ID3D12Resource);
        return d3d_texture.of(resource, a, info, r);
    }

    /// Releases a texture the device made and frees its memory; the GPU no longer uses it.
    pub fn destroyTexture(self: *Device, tex: Texture) void {
        d3d.release(tex.resource);
        self.memory.free(tex.allocation.?);
    }

    /// A view of `tex`, with its render-target or depth-stencil view when it can be an attachment (`d3d12/texture.zig`).
    pub fn createView(self: *Device, tex: *const Texture, info: texture.ViewInfo, _: format.Resolved) hal.Error!TextureView {
        return d3d_texture.createView(&self.rtvs, &self.dsvs, self.device, tex, info);
    }

    /// Frees a view's descriptor.
    pub fn destroyView(self: *Device, view: TextureView) void {
        d3d_texture.destroyView(&self.rtvs, &self.dsvs, view);
    }

    /// The row pitch `writeTexture` stages its rows at: a footprint's 256 bytes.
    pub const staging_row_alignment: u32 = d3d_copy.pitch_alignment;

    /// A sampler: its description, deduplicated (`d3d12/binding.zig`, `SamplerCache`).
    pub fn createSampler(self: *Device, d: *const c.WGPUSamplerDescriptor) hal.Error!Sampler {
        return .{ .id = try self.sampler_cache.take(self.gpa, binding.samplerDesc(d)) };
    }

    /// Lets go of a sampler's description.
    pub fn destroySampler(self: *Device, s: Sampler) void {
        self.sampler_cache.drop(s.id);
    }

    /// A copy of the module's DXIL containers (`d3d12/pipeline.zig`).
    pub fn createShaderModule(self: *Device, dxil: []const abi.WgzDxilEntry) hal.Error!ShaderModule {
        return d3d_pipeline.createShaderModule(self.gpa, dxil);
    }

    /// Frees a module's containers.
    pub fn destroyShaderModule(self: *Device, m: ShaderModule) void {
        d3d_pipeline.destroyShaderModule(self.gpa, m);
    }

    /// The compute pipeline of entry point `index` of `module` over `l` (`d3d12/pipeline.zig`).
    pub fn createComputePipeline(self: *Device, module: *const hal.ShaderModule, index: usize, l: *const hal.PipelineLayout) hal.Error!ComputePipeline {
        return d3d_pipeline.createComputePipeline(self.device, self.pipelineLibrary(), module, index, l);
    }

    /// Releases a compute or a render pipeline (`p` is either).
    pub fn destroyPipeline(_: *Device, p: anytype) void {
        if (@TypeOf(p) == ComputePipeline) d3d_pipeline.destroyComputePipeline(p) else d3d_pipeline.destroyRenderPipeline(p);
    }

    /// The render pipeline of `src` (`d3d12/pipeline.zig`).
    pub fn createRenderPipeline(self: *Device, src: *const render_pipeline.Source) (hal.Error || error{OutOfMemory})!RenderPipeline {
        return d3d_pipeline.createRenderPipeline(self.device, self.pipelineLibrary(), src);
    }

    /// A query set of `count` queries of `kind`: a timestamp or an occlusion query heap.
    pub fn createQuerySet(self: *Device, kind: hal.QueryType, count: u32) hal.Error!QuerySet {
        const desc: dc.D3D12_QUERY_HEAP_DESC = .{ .Type = if (kind == .occlusion) dc.D3D12_QUERY_HEAP_TYPE_OCCLUSION else dc.D3D12_QUERY_HEAP_TYPE_TIMESTAMP, .Count = count };
        return .{ .heap = try create(dc.ID3D12QueryHeap, self.device, "CreateQueryHeap", .{&desc}, &d3d.iid.ID3D12QueryHeap), .count = count, .kind = kind };
    }

    /// Releases a query set's heap; the GPU no longer uses it.
    pub fn destroyQuerySet(_: *Device, q: QuerySet) void {
        d3d.release(q.heap);
    }

    /// The sizes of a group's two tables; D3D12 has no object for it.
    pub fn createBindGroupLayout(_: *Device, entries: []const layout.Entry) (hal.Error || error{OutOfMemory})!BindGroupLayout {
        return .of(entries);
    }

    /// Nothing to destroy.
    pub fn destroyBindGroupLayout(_: *Device, _: BindGroupLayout) void {}

    /// The root signature of `groups` (`d3d12/binding.zig`).
    pub fn createPipelineLayout(self: *Device, groups: []const *layout.BindGroupLayout, immediate_size: u32) (hal.Error || error{OutOfMemory})!PipelineLayout {
        return binding.createPipelineLayout(self.gpa, self.entry, self.device, groups, immediate_size);
    }

    /// Releases a pipeline layout's root signature.
    pub fn destroyPipelineLayout(_: *Device, l: PipelineLayout) void {
        d3d.release(l.root);
    }

    /// Room for a group of `count` bindings, allocated before the device mutex is taken.
    pub fn bindGroupScratch(self: *Device, count: usize) Allocator.Error!BindGroupScratch {
        return binding.scratch(self.gpa, count);
    }

    /// Frees what `bindGroupScratch` allocated but a sampler table it gave.
    pub fn freeBindGroupScratch(self: *Device, s: BindGroupScratch) void {
        binding.freeScratch(self.gpa, s);
    }

    /// A group of `l` binding `list`: its views written into a range of the view heap, its samplers' table found among the
    /// device's or written into the sampler heap from `s`. An element of a binding array `list` leaves out is a null view, or the
    /// sampler of `binding.default_sampler_desc`. Caller holds the device mutex. A failure leaves nothing behind.
    pub fn createBindGroup(self: *Device, s: *const BindGroupScratch, l: *const layout.BindGroupLayout, list: []const bind_group.Bound) hal.Error!BindGroup {
        for (l.entries) |e| {
            if (e.kind == .sampler and e.count > 1 and self.null_sampler == null) self.null_sampler = try self.sampler_cache.take(self.gpa, binding.samplerDesc(&binding.default_sampler_desc));
        }
        const sizes = l.hal.?.d3d12;
        var group: BindGroup = .{ .views = 0, .view_count = sizes.views, .samplers = null };
        if (sizes.views != 0) group.views = try self.views.take(sizes.views);
        errdefer if (sizes.views != 0) self.views.free(group.views, sizes.views);
        const scratch = s.*;
        var v: u32 = 0;
        var n: usize = 0;
        var next: usize = 0;
        for (l.entries) |e| for (0..e.count) |k| {
            if (next == list.len or list[next].binding != e.binding or list[next].element != k) {
                // An unbound element of a binding array, which holds only textures and samplers.
                if (e.kind == .sampler) {
                    scratch.key[n] = self.null_sampler.?;
                    n += 1;
                } else {
                    d3d.invoke(self.device, "CreateShaderResourceView", .{ null, &binding.null_srv_desc, self.views.cpuHandle(group.views + v) });
                    v += 1;
                }
                continue;
            }
            const b = list[next];
            next += 1;
            switch (b.res) {
                .sampler => |x| {
                    scratch.key[n] = x.hal.?.d3d12.id;
                    n += 1;
                },
                .buffer => |x| {
                    const h = self.views.cpuHandle(group.views + v);
                    v += 1;
                    const res = x.buffer.hal.?.d3d12.resource;
                    switch (e.kind.buffer.kind) {
                        .uniform => {
                            const desc = binding.cbvDesc(d3d.invoke(res, "GetGPUVirtualAddress", .{}), x.offset, x.size);
                            d3d.invoke(self.device, "CreateConstantBufferView", .{ &desc, h });
                        },
                        .read_only_storage => d3d.invoke(self.device, "CreateShaderResourceView", .{ res, &binding.rawSrvDesc(x.offset, x.size), h }),
                        .storage => d3d.invoke(self.device, "CreateUnorderedAccessView", .{ res, null, &binding.rawUavDesc(x.offset, x.size), h }),
                    }
                },
                .texture => |x| {
                    const h = self.views.cpuHandle(group.views + v);
                    v += 1;
                    const tex = &x.view.texture.hal.?.d3d12;
                    // A writable storage texture is a UAV; a sampled one, and a read-only storage one, an SRV (`binding.rangeType`).
                    if (binding.rangeType(e.kind) == dc.D3D12_DESCRIPTOR_RANGE_TYPE_UAV) {
                        d3d.invoke(self.device, "CreateUnorderedAccessView", .{ tex.resource, null, &binding.textureUavDesc(tex, x.view.info), h });
                    } else d3d.invoke(self.device, "CreateShaderResourceView", .{ tex.resource, &binding.textureSrvDesc(tex, x.view.info), h });
                },
            }
        };
        if (n == 0) return group;
        const key = scratch.key[0..n];
        if (self.tables.find(key)) |tab| {
            group.samplers = tab;
            return group;
        }
        const start = try self.sampler_heap.take(@intCast(n));
        for (key, 0..) |id, k| d3d.invoke(self.device, "CreateSampler", .{ &self.sampler_cache.desc(id), self.sampler_heap.cpuHandle(start + @as(u32, @intCast(k))) });
        scratch.table.* = .{ .key = key, .storage = scratch.key, .start = start, .refs = 0, .next = null };
        self.tables.add(scratch.table);
        scratch.used = true;
        group.samplers = scratch.table;
        return group;
    }

    /// Frees a group's view range, and its sampler table when no other group shares it; nothing uses them any more. Caller holds
    /// the device mutex.
    pub fn destroyBindGroup(self: *Device, g: BindGroup, _: layout.Counts) void {
        if (g.view_count != 0) self.views.free(g.views, g.view_count);
        const tab = g.samplers orelse return;
        if (!self.tables.drop(tab)) return;
        self.sampler_heap.free(tab.start, @intCast(tab.key.len));
        self.gpa.free(tab.storage);
        self.gpa.destroy(tab);
    }

    /// Sets the first `bytes.len` bytes of the immediates of `l`, its root constants at `b1, space8`, for dispatches (`compute`) or
    /// draws.
    pub fn setImmediates(_: *Device, cmd: Commands, compute: bool, l: *const hal.PipelineLayout, bytes: []const u8) void {
        const param: dc.UINT = l.d3d12.immediates.?;
        const words: dc.UINT = @intCast(bytes.len / 4);
        const data: ?*const anyopaque = bytes.ptr;
        if (compute) {
            d3d.invoke(cmd.list, "SetComputeRoot32BitConstants", .{ param, words, data, @as(dc.UINT, 0) });
        } else {
            d3d.invoke(cmd.list, "SetGraphicsRoot32BitConstants", .{ param, words, data, @as(dc.UINT, 0) });
        }
    }

    /// Binds group `index` of `l` for dispatches (`compute`) or draws: one descriptor table set for its views and one for its
    /// samplers, each where the layout has it.
    pub fn bindGroup(self: *Device, cmd: Commands, compute: bool, l: *const hal.PipelineLayout, index: u32, group: *const hal.BindGroup) void {
        const tables = l.d3d12.groups[index];
        const g = &group.d3d12;
        if (tables.views) |p| setTable(cmd, compute, p, self.views.gpuHandle(g.views));
        if (tables.samplers) |p| setTable(cmd, compute, p, self.sampler_heap.gpuHandle(g.samplers.?.start));
    }

    fn setTable(cmd: Commands, compute: bool, param: u8, handle: dc.D3D12_GPU_DESCRIPTOR_HANDLE) void {
        if (compute) {
            d3d.invoke(cmd.list, "SetComputeRootDescriptorTable", .{ @as(dc.UINT, param), handle });
        } else d3d.invoke(cmd.list, "SetGraphicsRootDescriptorTable", .{ @as(dc.UINT, param), handle });
    }

    /// Binds the shader-visible heaps in `l`, which they stay bound in until it is reset.
    fn bindHeaps(self: *Device, l: *CommandList) void {
        const heaps = [2][*c]dc.ID3D12DescriptorHeap{ self.views.heap, self.sampler_heap.heap };
        d3d.invoke(l.list, "SetDescriptorHeaps", .{ @as(dc.UINT, 2), &heaps });
    }

    // ------------------------------------------------------------ commands and the queue

    /// A command list in the recording state: a free one reset, or a new one with its allocator. A free list's last submission
    /// has completed (the core recycles it only then), so its allocator can be reset; a list whose reset fails is not used again,
    /// and `close` releases it.
    pub fn beginCommands(self: *Device) hal.Error!Commands {
        if (self.free.pop()) |l| {
            try d3d.call(l.allocator, "Reset", .{});
            try d3d.call(l.list, "Reset", .{ l.allocator, null });
            l.restart(self.takeEpoch());
            self.bindHeaps(l);
            return l;
        }
        // Room first, so that a list once made is always tracked and its slot in `free` is there.
        self.lists.ensureUnusedCapacity(self.gpa, 1) catch return error.OutOfHostMemory;
        self.free.ensureTotalCapacity(self.gpa, self.lists.items.len + 1) catch return error.OutOfHostMemory;
        const l = self.gpa.create(CommandList) catch return error.OutOfHostMemory;
        errdefer self.gpa.destroy(l);
        const allocator = try create(dc.ID3D12CommandAllocator, self.device, "CreateCommandAllocator", .{dc.D3D12_COMMAND_LIST_TYPE_DIRECT}, &d3d.iid.ID3D12CommandAllocator);
        errdefer d3d.release(allocator);
        const list = try create(dc.ID3D12GraphicsCommandList, self.device, "CreateCommandList", .{ @as(dc.UINT, 0), dc.D3D12_COMMAND_LIST_TYPE_DIRECT, allocator, null }, &d3d.iid.ID3D12GraphicsCommandList);
        l.* = .{ .allocator = allocator, .list = list, .epoch = self.takeEpoch() };
        self.lists.appendAssumeCapacity(l);
        self.bindHeaps(l);
        return l;
    }

    fn takeEpoch(self: *Device) u64 {
        defer self.next_epoch += 1;
        return self.next_epoch;
    }

    /// Takes back a list whose submission completed, or that was never submitted (closed here, so a reset can reopen it).
    pub fn recycleCommands(self: *Device, cmd: Commands) void {
        if (cmd.open) {
            _ = d3d.invoke(cmd.list, "Close", .{});
            cmd.open = false;
        }
        self.free.appendAssumeCapacity(cmd);
    }

    /// Nothing to note: the queue keeps the order of a present and the work before it.
    pub fn noteWait(_: *Device, _: Semaphore) error{OutOfMemory}!void {}

    /// No waits to forget.
    pub fn clearWaits(_: *Device) void {}

    /// Closes `cmds` and executes them, one `ExecuteCommandLists` each (so each list starts with every buffer in `COMMON`, as
    /// `d3d12/buffer.zig` keeps them), then signals `serial` on the fence. On a loss it first waits for the earlier work to
    /// finish, as the core asks of every backend. `signal` is a semaphore, which D3D12 does not make.
    pub fn submit(self: *Device, cmds: []const Commands, serial: u64, signal: ?Semaphore) hal.Error!void {
        _ = signal;
        for (cmds) |cmd| {
            try d3d.call(cmd.list, "Close", .{});
            cmd.open = false;
        }
        defer self.drainMessages();
        for (cmds) |cmd| {
            const one = [1][*c]dc.ID3D12CommandList{@ptrCast(cmd.list)};
            d3d.call(self.queue, "ExecuteCommandLists", .{ @as(dc.UINT, 1), &one }) catch |e| return self.lostAfter(e, serial);
        }
        d3d.call(self.queue, "Signal", .{ self.fence, serial }) catch |e| return self.lostAfter(e, serial);
    }

    /// `e`, after waiting for the work before `serial` when `e` loses the device.
    fn lostAfter(self: *Device, e: hal.Error, serial: u64) hal.Error {
        if (e == error.DeviceLost) self.waitFence(self.fence, serial - 1, d3d.infinite) catch {};
        return e;
    }

    /// The last serial the GPU finished; a fence that reads `UINT64_MAX` belongs to a removed device.
    pub fn completed(self: *Device) hal.Error!u64 {
        return readFence(self.fence);
    }

    fn readFence(fence: *dc.ID3D12Fence) hal.Error!u64 {
        const v = d3d.invoke(fence, "GetCompletedValue", .{});
        if (v == d3d.removed_fence_value) return error.DeviceLost;
        return v;
    }

    /// Waits until the GPU finishes `serial`, for at most `timeout_ns` (`error.Timeout` otherwise, as for a serial not submitted).
    pub fn wait(self: *Device, serial: u64, timeout_ns: u64) hal.Error!void {
        return self.waitFence(self.fence, serial, d3d.waitMs(timeout_ns));
    }

    /// Waits until `fence` reaches `value`, for at most `ms`, on an event of its own (so that waits on other threads do not share
    /// one). An event given up on stays registered with the fence, so it is parked rather than closed.
    fn waitFence(self: *Device, fence: *dc.ID3D12Fence, value: u64, ms: u32) hal.Error!void {
        if (try readFence(fence) >= value) return;
        const event = self.entry.createEvent() orelse return error.OutOfHostMemory;
        d3d.call(fence, "SetEventOnCompletion", .{ value, event }) catch |e| {
            self.entry.closeEvent(event);
            return e;
        };
        if (self.entry.waitEvent(event, ms) != d3d.WAIT_OBJECT_0) {
            self.wait_mutex.lock();
            defer self.wait_mutex.unlock();
            self.parked.append(self.gpa, event) catch self.entry.closeEvent(event);
            return error.Timeout;
        }
        self.entry.closeEvent(event);
        // A removed device signals every event: its fence reads `UINT64_MAX`.
        _ = try readFence(fence);
    }

    /// Signals the idle fence after everything given to the queue and waits for it. The caller holds the queue.
    pub fn waitQueue(self: *Device) hal.Error!void {
        self.idle_value += 1;
        try d3d.call(self.queue, "Signal", .{ self.idle_fence, self.idle_value });
        try self.waitFence(self.idle_fence, self.idle_value, d3d.infinite);
    }

    /// Nothing: the CPU reads a readback heap once the fence has passed the copy (Vulkan needs a `HOST` barrier).
    pub fn hostVisible(_: *Device, _: Commands) void {}

    /// Opens a PIX event named `name` (an ANSI string, metadata 1, its size with the terminator).
    pub fn beginLabel(_: *Device, cmd: Commands, name: [:0]const u8) void {
        d3d.invoke(cmd.list, "BeginEvent", .{ @as(dc.UINT, 1), @as(?*const anyopaque, name.ptr), @as(dc.UINT, @intCast(name.len + 1)) });
    }

    /// Closes the innermost PIX event.
    pub fn endLabel(_: *Device, cmd: Commands) void {
        d3d.invoke(cmd.list, "EndEvent", .{});
    }

    // ------------------------------------------------------------ swapchains and recording

    /// A new configuration of a window's swapchain resizes the one the window has, which no work may still use.
    pub const swapchain_needs_idle = true;

    /// A configuration of the window's swapchain (`d3d12/surface.zig`); the configuration before needs no retiring, the window's
    /// swapchain is resized in place.
    pub fn createSwapchain(self: *Device, target: d3d_instance.Target, p: surface.Params, _: ?*const Swapchain, slots: *[]surface.Slot) (hal.Error || Allocator.Error)!Swapchain {
        return d3d_surface.createSwapchain(self, target, p, slots);
    }

    /// `d3d12/surface.zig`.
    pub const destroySwapchain = d3d_surface.destroySwapchain;
    /// `d3d12/surface.zig`.
    pub const acquireImage = d3d_surface.acquire;
    /// `d3d12/surface.zig`.
    pub const present = d3d_surface.present;
    /// `d3d12/commands.zig`.
    pub const scopeState = d3d_commands.scopeState;
    /// `d3d12/commands.zig`.
    pub const clearUsage = d3d_commands.clearUsage;
    /// `d3d12/commands.zig`.
    pub const emitBarriers = d3d_commands.emitBarriers;
    /// `d3d12/commands.zig`.
    pub const clearTexture = d3d_commands.clearTexture;
    /// `d3d12/commands.zig`.
    pub const copyBufferToTexture = d3d_commands.copyBufferToTexture;
    /// `d3d12/commands.zig`.
    pub const copyTextureToBuffer = d3d_commands.copyTextureToBuffer;
    /// `d3d12/commands.zig`.
    pub const copyTexture = d3d_commands.copyTexture;
    /// `d3d12/commands.zig`.
    pub const beginPass = d3d_commands.beginPass;
    /// `d3d12/commands.zig`.
    pub const endPass = d3d_commands.endPass;
    /// `d3d12/commands.zig`.
    pub const setViewport = d3d_commands.setViewport;
    /// `d3d12/commands.zig`.
    pub const setScissor = d3d_commands.setScissor;
    /// `d3d12/commands.zig`.
    pub const setStencilReference = d3d_commands.setStencilReference;
    /// `d3d12/commands.zig`.
    pub const bindComputePipeline = d3d_commands.bindComputePipeline;
    /// `d3d12/commands.zig`.
    pub const dispatch = d3d_commands.dispatch;
    /// `d3d12/commands.zig`.
    pub const bindRenderPipeline = d3d_commands.bindRenderPipeline;
    /// `d3d12/commands.zig`.
    pub const bindVertexBuffer = d3d_commands.bindVertexBuffer;
    /// `d3d12/commands.zig`.
    pub const bindIndexBuffer = d3d_commands.bindIndexBuffer;
    /// `d3d12/commands.zig`.
    pub const draw = d3d_commands.draw;
    /// `d3d12/commands.zig`.
    pub const drawIndexed = d3d_commands.drawIndexed;
    /// `d3d12/commands.zig`.
    pub const drawIndirect = d3d_commands.drawIndirect;
    /// `d3d12/commands.zig`.
    pub const dispatchIndirect = d3d_commands.dispatchIndirect;
    /// `d3d12/commands.zig`.
    pub const writeTimestamp = d3d_commands.writeTimestamp;
    /// `d3d12/commands.zig`.
    pub const resetQueries = d3d_commands.resetQueries;
    /// `d3d_commands.beginOcclusionQuery`, as a method.
    pub const beginOcclusionQuery = d3d_commands.beginOcclusionQuery;
    /// `d3d_commands.endOcclusionQuery`, as a method.
    pub const endOcclusionQuery = d3d_commands.endOcclusionQuery;
    /// `d3d12/commands.zig`.
    pub const copyQueryResults = d3d_commands.copyQueryResults;

    // ------------------------------------------------------------ the debug layer

    /// Passes the debug layer's stored messages to `message_sink` at their severity and clears them, DXGI's debug layer's too.
    pub fn drainMessages(self: *Device) void {
        self.adapter.instance.drainDxgi(self.gpa, sinkSeverity);
        const q = self.info_queue orelse return;
        const count = d3d.invoke(q, "GetNumStoredMessages", .{});
        var i: u64 = 0;
        while (i < count) : (i += 1) {
            // The first call gives the size; a message that cannot be had is left out (the debug layer is all there is to tell).
            var size: dc.SIZE_T = 0;
            _ = d3d.invoke(q, "GetMessageA", .{ i, null, &size });
            const bytes = self.gpa.alignedAlloc(u8, .of(dc.D3D12_MESSAGE), @max(size, @sizeOf(dc.D3D12_MESSAGE))) catch continue;
            defer self.gpa.free(bytes);
            const msg: *dc.D3D12_MESSAGE = @ptrCast(bytes.ptr);
            if (d3d.invoke(q, "GetMessageA", .{ i, msg, &size }) >= 0) message_sink(messageLevel(msg.Severity), std.mem.sliceTo(msg.pDescription[0..msg.DescriptionByteLength], 0));
        }
        d3d.invoke(q, "ClearStoredMessages", .{});
    }
};

test "debug-layer severities map to log levels, corruption and errors to errors" {
    try std.testing.expectEqual(std.log.Level.err, messageLevel(dc.D3D12_MESSAGE_SEVERITY_CORRUPTION));
    try std.testing.expectEqual(std.log.Level.err, messageLevel(dc.D3D12_MESSAGE_SEVERITY_ERROR));
    try std.testing.expectEqual(std.log.Level.warn, messageLevel(dc.D3D12_MESSAGE_SEVERITY_WARNING));
    try std.testing.expectEqual(std.log.Level.info, messageLevel(dc.D3D12_MESSAGE_SEVERITY_INFO));
    try std.testing.expectEqual(std.log.Level.debug, messageLevel(dc.D3D12_MESSAGE_SEVERITY_MESSAGE));
}

test "the default message sink logs at the layer's severity" {
    // Not .err (the test runner fails a test that logs one) nor .warn (it prints).
    logMessage(.info, "layer says hi");
    logMessage(.debug, "layer says hi");
}
