//! A software Vulkan for the port's unit tests: the entry points the port calls, answering from a `Config`. The whole instance,
//! adapter, device, memory, buffer and queue stack runs against it with no driver, so refcount teardown, selection over several
//! devices, rejection paths, device loss, copies, mapping, window surfaces and swapchains are tested without a GPU. Memory is real (heap bytes, poisoned when a
//! buffer is bound to it so a missing zero-init shows), a submission's recorded copies and fills execute when the timeline counter reaches its serial
//! (at once unless `auto_complete` is off, which leaves the counter to the test), and destroying, freeing or resetting what an
//! unfinished submission uses is counted as a violation. Global state, reset by every test; tests run one at a time.
const std = @import("std");
const vk = @import("vk.zig");
const adapter = @import("vulkan/adapter.zig");

const vc = vk.c;

/// One fake physical device.
pub const Device = struct {
    desc: adapter.Description,
    /// Whether it has a queue family with graphics and compute.
    graphics: bool = true,
};

/// What the fake driver answers.
pub const Config = struct {
    instance_version: u32 = vk.makeVersion(1, 4, 305),
    devices: []const Device = &.{},
    create_instance: vc.VkResult = vc.VK_SUCCESS,
    create_device: vc.VkResult = vc.VK_SUCCESS,
    /// Whether the loader offers `VK_LAYER_KHRONOS_validation`.
    validation_layer: bool = false,
    /// Entry points the loader does not know.
    hidden: []const []const u8 = &.{},
    wait_result: vc.VkResult = vc.VK_SUCCESS,
    counter_result: vc.VkResult = vc.VK_SUCCESS,
    /// Called from inside `vkWaitSemaphores` and `vkGetSemaphoreCounterValue`, to check what the port holds while it is there.
    on_wait: ?*const fn () void = null,
    on_counter: ?*const fn () void = null,
    /// What `vkGetSemaphoreCounterValue` reports.
    counter_value: u64 = 0,
    /// Whether `vkQueueSubmit2` raises the timeline to the serial it signals at once (the GPU is infinitely fast). Off, the test
    /// moves `counter_value` itself.
    auto_complete: bool = true,
    /// `VkMemoryRequirements.memoryTypeBits` and `alignment` of every buffer, and whether the driver prefers dedicated memory.
    type_bits: u32 = 0xFFFF_FFFF,
    buffer_alignment: u64 = 16,
    /// The same for images.
    image_alignment: u64 = 64,
    prefer_dedicated: bool = false,
    /// Fail the call after this many (of the memory, buffer, command and submit calls that return a result), with `fail_result`.
    fail_at: ?u32 = null,
    fail_result: vc.VkResult = vc.VK_ERROR_OUT_OF_DEVICE_MEMORY,
    /// Whether the loader offers `VK_KHR_win32_surface`, `VK_KHR_android_surface` and `VK_KHR_xcb_surface` (besides `VK_KHR_surface`, which it always does).
    platform_surfaces: bool = false,
    /// The window surface and what presenting to it does.
    surface: SurfaceConfig = .{},
    /// What `vkCreateWin32SurfaceKHR`, `vkCreateAndroidSurfaceKHR`, `vkCreateXcbSurfaceKHR` and `vkCreateSwapchainKHR` answer.
    create_surface: vc.VkResult = vc.VK_SUCCESS,
    create_swapchain: vc.VkResult = vc.VK_SUCCESS,
    /// What `vkAcquireNextImageKHR` and `vkQueuePresentKHR` answer, for as long as it is not `SUCCESS`: an error code fails the call;
    /// `SUBOPTIMAL_KHR` lets the call work and then says so. Tests change it between frames.
    acquire_result: vc.VkResult = vc.VK_SUCCESS,
    present_result: vc.VkResult = vc.VK_SUCCESS,
    /// Called from inside `vkAcquireNextImageKHR` and `vkQueuePresentKHR`, to check what the port holds while it is there.
    on_acquire: ?*const fn () void = null,
    on_present: ?*const fn () void = null,
    /// How many images the driver makes beyond the count a swapchain asks for.
    extra_images: u32 = 0,
    /// What `vkQueueWaitIdle` answers (after the queue drained).
    queue_idle_result: vc.VkResult = vc.VK_SUCCESS,
    /// Fails the creation of the binary semaphore with this index (counted from the last `reset`; the timeline is not binary).
    fail_binary_semaphore_at: ?u32 = null,
    /// Called when a dispatch executes, to stand in for the shader: it may read and write what the bound descriptors name
    /// (`descriptorBytes`).
    on_dispatch: ?*const fn (info: *const Dispatch) void = null,
    /// Called when a draw executes, to stand in for the rasteriser (the fake draws nothing): it sees the state the draw ran with.
    on_draw: ?*const fn (info: *const Draw) void = null,
    /// How many ticks the fake's clock advances for each timestamp written (the first one reads this value).
    timestamp_step: u64 = 1000,
    /// Answers the `vkAllocateDescriptorSets` calls with these indices (counted from the last `reset`) with `FRAGMENTED_POOL`,
    /// which a driver may give for a pool created with `FREE_DESCRIPTOR_SET` whatever room it has left.
    fragment_set_allocs: []const u32 = &.{},
};

/// A draw as the fake GPU runs it, with everything that is bound when it does.
pub const Draw = struct {
    indexed: bool,
    /// The vertex count, or the index count of an indexed draw.
    count: u32,
    instances: u32,
    /// The first vertex, or the first index of an indexed draw.
    first: u32,
    base_vertex: i32,
    first_instance: u32,
    /// The pipeline (slot) and the sets bound to each group of its layout (slots).
    pipeline: usize,
    sets: [8]?usize,
    viewport: vc.VkViewport,
    scissor: vc.VkRect2D,
    stencil_reference: u32,
    /// The vertex buffer (slot) and offset bound to each binding, and the index buffer.
    vertex: [16]?struct { buffer: usize, offset: u64 },
    index: ?struct { buffer: usize, offset: u64, index_type: vc.VkIndexType },
};

/// A timestamp the fake GPU wrote: the pool (slot), the query and the stage.
pub const TimestampRecord = struct { pool: usize, query: u32, stage: u64 };

/// The create info of a graphics pipeline, as the fake keeps it for tests to read.
pub const GraphicsRecord = struct {
    stage_count: u32 = 0,
    fragment: bool = false,
    topology: vc.VkPrimitiveTopology = 0,
    restart: bool = false,
    cull_mode: vc.VkCullModeFlags = 0,
    front_face: vc.VkFrontFace = 0,
    sample_mask: u32 = 0,
    color_count: u32 = 0,
    color_formats: [8]vc.VkFormat = @splat(0),
    blend: [8]vc.VkPipelineColorBlendAttachmentState = @splat(.{}),
    binding_count: u32 = 0,
    bindings: [8]vc.VkVertexInputBindingDescription = @splat(.{}),
    attribute_count: u32 = 0,
    attributes: [16]vc.VkVertexInputAttributeDescription = @splat(.{}),
    /// The dynamic states, as a bit per `VkDynamicState` below 32.
    dynamic: u32 = 0,
    /// The rasterisation samples and alpha to coverage.
    samples: u32 = 1,
    alpha_to_coverage: bool = false,
    /// The dynamic rendering formats of the depth and stencil attachments (`VK_FORMAT_UNDEFINED`, 0, for none).
    depth_format: vc.VkFormat = 0,
    stencil_format: vc.VkFormat = 0,
    /// Whether the pipeline has a depth-stencil state, and what it says.
    has_depth_state: bool = false,
    depth_test: bool = false,
    depth_write: bool = false,
    depth_compare: vc.VkCompareOp = 0,
    stencil_test: bool = false,
    front: vc.VkStencilOpState = .{},
    back: vc.VkStencilOpState = .{},
    /// The depth bias: whether it is on, and its constant factor, clamp and slope factor.
    bias_enable: bool = false,
    bias_constant: f32 = 0,
    bias_clamp: f32 = 0,
    bias_slope: f32 = 0,
};

/// What the first render passes that executed were begun with, for tests to read (`Seen.pass_log`).
pub const PassRecord = struct {
    colors: u32 = 0,
    /// The sample count the attachments share.
    samples: u32 = 1,
    /// How many color attachments resolve, and the mode of the first.
    resolves: u32 = 0,
    resolve_mode: vc.VkResolveModeFlagBits = 0,
    /// Whether the pass has a depth and a stencil attachment, and what each was begun with.
    depth: bool = false,
    depth_layout: vc.VkImageLayout = 0,
    depth_load: vc.VkAttachmentLoadOp = 0,
    depth_store: vc.VkAttachmentStoreOp = 0,
    depth_clear: f32 = 0,
    stencil: bool = false,
    stencil_layout: vc.VkImageLayout = 0,
    stencil_load: vc.VkAttachmentLoadOp = 0,
    stencil_store: vc.VkAttachmentStoreOp = 0,
    stencil_clear: u32 = 0,
};

/// A dispatch as the fake GPU runs it.
pub const Dispatch = struct {
    /// The workgroup counts.
    count: [3]u32,
    /// The pipeline (slot) and the sets bound to each group of its layout (slots).
    pipeline: usize,
    sets: [8]?usize,
};

/// What a dispatch did and what came before it: the memory barrier (the first of the last barrier command) recorded since the
/// previous dispatch, if any.
pub const DispatchRecord = struct {
    count: [3]u32 = .{ 0, 0, 0 },
    barrier: bool = false,
    src_stage: u64 = 0,
    src_access: u64 = 0,
    dst_stage: u64 = 0,
    dst_access: u64 = 0,
};

/// A window surface. The defaults are a Win32 window: its client area is the only extent a swapchain may have, and a swapchain of
/// another size is out of date.
pub const SurfaceConfig = struct {
    /// What `vkGetPhysicalDeviceSurfaceSupportKHR` says of every queue family.
    supported: bool = true,
    /// The window's client size (`currentExtent`). Tests change it to resize the window.
    extent: [2]u32 = .{ 640, 480 },
    /// Whether the extent is the one a swapchain must have (Win32), or the swapchain decides it (`currentExtent` undefined, as on
    /// Wayland), clamped to `min_extent` and `max_extent`.
    extent_fixed: bool = true,
    min_extent: [2]u32 = .{ 1, 1 },
    max_extent: [2]u32 = .{ 4096, 4096 },
    min_images: u32 = 2,
    /// 0: no limit.
    max_images: u32 = 0,
    usage: vc.VkImageUsageFlags = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_SAMPLED_BIT,
    alpha: vc.VkCompositeAlphaFlagsKHR = vc.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR | vc.VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR,
    transforms: vc.VkSurfaceTransformFlagsKHR = vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
    current_transform: vc.VkSurfaceTransformFlagBitsKHR = vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
    formats: []const vc.VkSurfaceFormatKHR = &.{
        .{ .format = vc.VK_FORMAT_B8G8R8A8_UNORM, .colorSpace = vc.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR },
        .{ .format = vc.VK_FORMAT_R8G8B8A8_UNORM, .colorSpace = vc.VK_COLOR_SPACE_SRGB_NONLINEAR_KHR },
    },
    modes: []const vc.VkPresentModeKHR = &.{ vc.VK_PRESENT_MODE_FIFO_KHR, vc.VK_PRESENT_MODE_MAILBOX_KHR, vc.VK_PRESENT_MODE_IMMEDIATE_KHR },
    /// The window is hidden or covered: no image ever becomes available, so an acquire times out.
    occluded: bool = false,
    /// The window is gone.
    lost: bool = false,
    /// Whether a swapchain of another size than the window's is out of date (Win32). Off, the driver accepts it and calls it
    /// suboptimal (the compositor scales).
    resize_out_of_date: bool = true,
};

/// What the fake driver saw.
pub const Seen = struct {
    live_instances: i32 = 0,
    live_devices: i32 = 0,
    live_semaphores: i32 = 0,
    live_messengers: i32 = 0,
    enabled_layer_count: u32 = 0,
    enabled_instance_extensions: [8][64]u8 = undefined,
    enabled_instance_extension_count: usize = 0,
    device_extension_count: u32 = 0,
    device_queue_family: u32 = 0,
    timeline_semaphore_enabled: bool = false,
    dynamic_rendering_enabled: bool = false,
    synchronization2_enabled: bool = false,
    maintenance4_enabled: bool = false,
    uniform_standard_layout_enabled: bool = false,
    robust_image_access_enabled: bool = false,
    demote_enabled: bool = false,
    zero_init_workgroup_enabled: bool = false,
    /// The core features the device was created with (`VkPhysicalDeviceFeatures` of the chain's features2).
    core_features: vc.VkPhysicalDeviceFeatures = .{},
    timeline_semaphore_created: bool = false,
    wait_calls: u32 = 0,
    wait_timeout_ns: u64 = 0,
    wait_value: u64 = 0,
    idle_waits: u32 = 0,
    live_memories: i32 = 0,
    live_buffers: i32 = 0,
    live_pools: i32 = 0,
    memory_allocs: u32 = 0,
    dedicated_allocs: u32 = 0,
    last_memory_size: u64 = 0,
    last_memory_type: u32 = 0,
    mapped_memories: i32 = 0,
    buffer_creates: u32 = 0,
    last_buffer_size: u64 = 0,
    last_buffer_usage: u32 = 0,
    cmd_allocs: u32 = 0,
    submits: u32 = 0,
    /// The command buffers of the last submit and the serial it signalled; `submit_cmds` is how many each submit carried.
    last_submit_cmds: u32 = 0,
    last_signal: u64 = 0,
    submit_cmds: [32]u32 = @splat(0),
    barrier_calls: u32 = 0,
    memory_barriers: u32 = 0,
    host_barriers: u32 = 0,
    /// The first memory barrier of the last `vkCmdPipelineBarrier2` that executed.
    last_barrier_src_stage: u64 = 0,
    last_barrier_dst_stage: u64 = 0,
    last_barrier_src_access: u64 = 0,
    last_barrier_dst_access: u64 = 0,
    copies: u32 = 0,
    fills: u32 = 0,
    flushes: u32 = 0,
    invalidates: u32 = 0,
    last_flush_offset: u64 = 0,
    last_flush_size: u64 = 0,
    last_bind_offset: u64 = 0,
    live_images: i32 = 0,
    live_views: i32 = 0,
    image_creates: u32 = 0,
    view_creates: u32 = 0,
    /// The create info of the last image: format, size, mips, layers, samples, usage.
    last_image_format: u32 = 0,
    last_image_extent: [3]u32 = .{ 0, 0, 0 },
    last_image_mips: u32 = 0,
    last_image_layers: u32 = 0,
    last_image_samples: u32 = 0,
    last_image_usage: u32 = 0,
    last_image_flags: u32 = 0,
    last_image_type: u32 = 0,
    /// The last view: type and aspect mask.
    last_view_type: u32 = 0,
    last_view_aspect: u32 = 0,
    image_barriers: u32 = 0,
    /// Buffer-image and image-image copies, and clears, executed.
    image_copies: u32 = 0,
    clears: u32 = 0,
    /// Render passes executed and their clears (a CLEAR load op), and attachments stored with DONT_CARE.
    passes: u32 = 0,
    pass_clears: u32 = 0,
    discards: u32 = 0,
    /// The render passes executed (the first sixteen with what they were begun with), and the multisampled attachments resolved.
    pass_log: [16]PassRecord = @splat(.{}),
    resolves: u32 = 0,
    /// The last buffer-image copy region recorded: row length, image height, aspect mask and buffer offset.
    last_copy_row_length: u32 = 0,
    last_copy_image_height: u32 = 0,
    last_copy_aspect: u32 = 0,
    last_copy_offset: u64 = 0,
    live_surfaces: i32 = 0,
    live_swapchains: i32 = 0,
    binary_semaphores: u32 = 0,
    win32_surfaces: u32 = 0,
    android_surfaces: u32 = 0,
    xcb_surfaces: u32 = 0,
    /// The `xcb_connection_t *` of the last xcb surface (its window is `last_window`).
    last_xcb_connection: usize = 0,
    /// The window handle of the last surface made (the HWND or the ANativeWindow), and the Win32 module handle.
    last_window: usize = 0,
    last_hinstance: usize = 0,
    swapchain_creates: u32 = 0,
    /// The create info of the last swapchain.
    last_swapchain_images: u32 = 0,
    last_swapchain_extent: [2]u32 = .{ 0, 0 },
    last_swapchain_format: u32 = 0,
    last_swapchain_usage: u32 = 0,
    last_swapchain_mode: u32 = 0,
    last_swapchain_alpha: u32 = 0,
    last_swapchain_transform: u32 = 0,
    last_swapchain_had_old: bool = false,
    acquires: u32 = 0,
    acquire_timeouts: u32 = 0,
    /// The timeout of the last acquire, and the image it returned.
    acquire_timeout_ns: u64 = 0,
    last_acquired_image: u32 = 0,
    presents: u32 = 0,
    /// Presents that reached the screen (their work had executed).
    presents_shown: u32 = 0,
    /// The image index of the last present, and the first bytes of that image when it was shown.
    last_present_image: u32 = 0,
    shown_pixels: [16]u8 = @splat(0),
    queue_idle_waits: u32 = 0,
    /// Wait infos of every submit so far, those of the last one, and the binary semaphores signalled.
    submit_waits: u32 = 0,
    last_submit_waits: u32 = 0,
    binary_signals: u32 = 0,
    live_shaders: i32 = 0,
    live_set_layouts: i32 = 0,
    live_pipeline_layouts: i32 = 0,
    live_descriptor_pools: i32 = 0,
    live_sets: i32 = 0,
    live_pipelines: i32 = 0,
    live_samplers: i32 = 0,
    sampler_creates: u32 = 0,
    /// The create info of the last sampler.
    last_sampler: vc.VkSamplerCreateInfo = .{},
    shader_creates: u32 = 0,
    pipeline_creates: u32 = 0,
    descriptor_pool_creates: u32 = 0,
    set_allocs: u32 = 0,
    /// Calls of `vkAllocateDescriptorSets`, failed ones included.
    set_alloc_calls: u32 = 0,
    set_frees: u32 = 0,
    descriptor_writes: u32 = 0,
    /// Of those, the ones that wrote a sampled or storage image, and how many image descriptors draws and dispatches read.
    image_descriptor_writes: u32 = 0,
    image_descriptor_reads: u32 = 0,
    /// The size in words of the last shader module, and the entry point name of the last compute pipeline.
    last_shader_words: u32 = 0,
    last_entry_name: [32]u8 = @splat(0),
    /// The sizes the last descriptor pool was made with, by descriptor type (`VK_DESCRIPTOR_TYPE_*`), and its set count.
    last_pool_sizes: [16]u32 = @splat(0),
    last_pool_sets: u32 = 0,
    /// The descriptor sets and pipelines bound, and the dispatches executed, with a record of the first sixteen.
    pipeline_binds: u32 = 0,
    set_binds: u32 = 0,
    dispatches: u32 = 0,
    dispatch_log: [16]DispatchRecord = @splat(.{}),
    /// Graphics pipelines made, the last one's create info, draws executed (the first sixteen with what was bound), and debug
    /// labels opened and closed.
    graphics_pipeline_creates: u32 = 0,
    last_graphics: GraphicsRecord = .{},
    draws: u32 = 0,
    draw_log: [16]?Draw = @splat(null),
    labels_begun: u32 = 0,
    labels_ended: u32 = 0,
    /// Query pools: live now, made, the create info of the last (type and count), and what executed: queries reset, timestamps
    /// written (the first sixteen with pool slot, query and stage) and result copies.
    live_query_pools: i32 = 0,
    query_pool_creates: u32 = 0,
    last_query_pool_type: vc.VkQueryType = 0,
    last_query_pool_count: u32 = 0,
    query_resets: u32 = 0,
    timestamp_writes: u32 = 0,
    timestamp_log: [16]?TimestampRecord = @splat(null),
    query_copies: u32 = 0,
    /// The last result copy: the stride and flags it was made with, the destination offset and how many queries it covered.
    last_copy_stride: u64 = 0,
    last_copy_flags: u32 = 0,
    last_copy_dst_offset: u64 = 0,
    last_copy_queries: u32 = 0,
    /// The last label's text.
    last_label: [32]u8 = @splat(0),
    /// Things the port did that Vulkan forbids (copies out of range, missing usage, an unended command buffer submitted).
    violations: u32 = 0,
    /// The line of `fake_vk.zig` whose check tripped last.
    last_violation_line: u32 = 0,
    /// Calls that count for `Config.fail_at`, and whether one was failed.
    counted_calls: u32 = 0,
    failed_a_call: bool = false,

    /// Whether the instance was created with the extension `name`.
    pub fn hasInstanceExtension(self: *const Seen, name: []const u8) bool {
        for (self.enabled_instance_extensions[0..self.enabled_instance_extension_count]) |*e| {
            if (std.mem.eql(u8, std.mem.sliceTo(e, 0), name)) return true;
        }
        return false;
    }
};

pub var config: Config = .{};
pub var seen: Seen = .{};

/// When set, every render pass begun and ended, draw, dispatch and barrier command the fake GPU executes appends one line to it
/// (allocated from `page_allocator`), with the state a draw or dispatch runs with: the sequence a refactor of the port must leave
/// as it was (`trace_tests.zig`). `reset` leaves it alone; whoever sets it frees it.
pub var trace: ?*std.ArrayList(u8) = null;

fn traceLine(comptime fmt: []const u8, args: anytype) void {
    const out = trace orelse return;
    out.print(std.heap.page_allocator, fmt ++ "\n", args) catch @panic("fake: out of memory");
}

fn traceAttachment(comptime what: []const u8, a: Attachment) void {
    traceLine("  " ++ what ++ " view={d} layout={d} load={d} store={d} color={any} ds={d}/{d} resolve={?d} mode={d} resolve_layout={d}", .{
        a.view, a.layout, a.load, a.store, a.color.uint32, a.ds.depth, a.ds.stencil, a.resolve, a.resolve_mode, a.resolve_layout,
    });
}

/// Appends the trace lines of `op` (nothing for the commands the trace leaves out), with `run` the state it runs with.
fn traceOp(op: Op, run: *const Run) void {
    if (trace == null) return;
    switch (op) {
        .begin_rendering => |br| {
            traceLine("begin {d}x{d} colors={d}", .{ br.width, br.height, br.count });
            for (br.att[0..br.count]) |a| traceAttachment("color", a);
            if (br.depth) |a| traceAttachment("depth", a);
            if (br.stencil) |a| traceAttachment("stencil", a);
        },
        .end_rendering => traceLine("end", .{}),
        .draw => |d| {
            traceLine("draw indexed={} count={d} instances={d} first={d} base_vertex={d} first_instance={d} pipeline={?d} sets={any} stencil={d}", .{
                d.indexed, d.count, d.instances, d.first, d.base_vertex, d.first_instance, run.pipeline, run.sets, run.stencil_reference,
            });
            traceLine("  viewport={any} scissor={any} index={any}", .{ run.viewport, run.scissor, run.index });
            for (run.vertex, 0..) |v, i| if (v) |x| traceLine("  vertex {d}: buffer={d} offset={d}", .{ i, x.buffer, x.offset });
        },
        .dispatch => |count| traceLine("dispatch {any} pipeline={?d} sets={any}", .{ count, run.pipeline, run.sets }),
        .barrier => |b| {
            traceLine("barrier memory={d} buffers={d} images={d}", .{ b.count, b.buf_count, b.image_count });
            for (b.mems[0..b.count]) |m| traceLine("  memory {any}", .{m});
            for (b.bufs[0..b.buf_count]) |x| traceLine("  buffer {any}", .{x});
            for (b.images[0..b.image_count]) |x| traceLine("  image {any}", .{x});
        },
        else => {},
    }
}

test "the trace logs every attachment, barrier, bound vertex buffer and workgroup count, and nothing of the other commands" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.heap.page_allocator);
    const saved = trace;
    defer trace = saved;
    trace = &out;
    var run: Run = .{ .pipeline = 1 };
    run.vertex[2] = .{ .buffer = 4, .offset = 16 };
    const plain: Attachment = .{ .view = 3, .layout = 2, .load = 1, .store = 0, .color = .{ .uint32 = .{ 1, 2, 3, 4 } } };
    var begin: Op = .{ .begin_rendering = .{ .count = 1, .width = 8, .height = 4, .depth = plain, .stencil = plain } };
    begin.begin_rendering.att[0] = plain;
    traceOp(begin, &run);
    var barrier: Op = .{ .barrier = .{ .count = 1, .first = .{}, .buf_count = 1, .image_count = 1 } };
    barrier.barrier.mems[0] = .{ .src_stage = 1, .src_access = 2, .dst_stage = 3, .dst_access = 4 };
    barrier.barrier.bufs[0] = .{ .buf = 5, .offset = 0, .size = 64, .scope = barrier.barrier.mems[0] };
    barrier.barrier.images[0] = .{ .img = 6, .old = 0, .new = 7, .aspect = 1, .src_stage = 0, .dst_stage = 1, .src_access = 0, .dst_access = 2, .whole = true, .base_mip = 0, .levels = 1, .base_layer = 0, .layers = 1 };
    traceOp(barrier, &run);
    traceOp(.{ .draw = .{ .indexed = false, .count = 3, .instances = 1, .first = 0, .base_vertex = 0, .first_instance = 0 } }, &run);
    traceOp(.{ .dispatch = .{ 2, 1, 1 } }, &run);
    traceOp(.end_rendering, &run);
    traceOp(.label_begin, &run);
    const text = out.items;
    for ([_][]const u8{ "begin 8x4 colors=1\n", "  color view=3", "  depth view=3", "  stencil view=3", "barrier memory=1 buffers=1 images=1\n", "  memory ", "  buffer ", "  image ", "draw indexed=false count=3", "  vertex 2: buffer=4 offset=16\n", "dispatch { 2, 1, 1 } pipeline=1", "end\n" }) |want| {
        try std.testing.expect(std.mem.indexOf(u8, text, want) != null);
    }
    try std.testing.expectEqual(@as(usize, 13), std.mem.count(u8, text, "\n")); // the label added nothing
}

/// Records the fields of a buffer-image copy region that tests look at.
fn noteCopy(r: vc.VkBufferImageCopy) void {
    seen.last_copy_row_length = r.bufferRowLength;
    seen.last_copy_image_height = r.bufferImageHeight;
    seen.last_copy_aspect = r.imageSubresource.aspectMask;
    seen.last_copy_offset = r.bufferOffset;
}

/// Counts something the port did that Vulkan forbids. `where` is the call site, kept so a debugger breakpoint here shows which
/// check of the fake tripped.
fn violate(where: std.builtin.SourceLocation) void {
    seen.last_violation_line = where.line;
    seen.violations += 1;
}

/// Counts a violation when `broken` and returns it, so a check is one line.
fn bad(broken: bool, where: std.builtin.SourceLocation) bool {
    if (broken) violate(where);
    return broken;
}

/// The format capabilities the first device reports, copied when a test starts (`Config.devices` is the test's own memory, which
/// can be gone when a later command reads this).
var format_props: @FieldType(adapter.Description, "format_props") = .{};

/// Starts a test with `c` and clears what was seen.
pub fn reset(c: Config) void {
    config = c;
    format_props = if (c.devices.len != 0) c.devices[0].desc.format_props else .{};
    seen = .{};
    queued_len = 0;
    executed_through = 0;
    dead = false;
    for (&cmds) |*cmd| {
        cmd.ops.deinit(std.heap.page_allocator);
        cmd.refs.deinit(std.heap.page_allocator);
        cmd.* = .{};
    }
    for (&bufs) |*b| b.segs.deinit(std.heap.page_allocator);
    for (&imgs) |*im| freeHazards(im);
    gens = @splat(@splat(0));
    for (&mems) |*m| {
        if (m.used) std.heap.page_allocator.free(m.data);
        m.* = .{};
    }
    bufs = @splat(.{});
    imgs = @splat(.{});
    views = @splat(.{});
    pass_count = 0;
    pass_active = false;
    pass_depth = null;
    pass_stencil = null;
    pass_samples = 0;
    pool_count = 0;
    sems = @splat(.{});
    surfs = @splat(.{});
    swaps = @splat(.{});
    pending_presents = @splat(null);
    shaders = @splat(.{});
    set_layouts = @splat(.{});
    pipe_layouts = @splat(.{});
    desc_pools = @splat(.{});
    sets = @splat(.{});
    pipelines = @splat(.{});
    samplers = @splat(.{});
    query_pools = @splat(.{});
    ts_clock = 0;
}

/// The fake loader.
pub fn getter() vk.InstanceGetter {
    return .{ .gipa = impl.vkGetInstanceProcAddr };
}

fn lookup(name: []const u8) vc.PFN_vkVoidFunction {
    for (config.hidden) |h| if (std.mem.eql(u8, h, name)) return null;
    inline for (@typeInfo(impl).@"struct".decl_names) |d| {
        if (std.mem.eql(u8, name, d)) return @ptrCast(&@field(impl, d));
    }
    return null;
}

test "the fake loader returns null for a name it does not implement or hides" {
    reset(.{});
    try std.testing.expect(lookup("vkNoSuchFunction") == null);
    try std.testing.expect(lookup("vkCreateInstance") != null);
    reset(.{ .hidden = &.{"vkCreateInstance"} });
    defer reset(.{});
    try std.testing.expect(lookup("vkCreateInstance") == null);
}

fn handle(comptime T: type, tag: usize) T {
    return @ptrFromInt(tag);
}

fn twoCall(comptime T: type, items: []const T, count: [*c]u32, out: [*c]T) vc.VkResult {
    if (out == null) {
        count.* = @intCast(items.len);
        return vc.VK_SUCCESS;
    }
    const n = @min(count.*, items.len);
    for (items[0..n], 0..) |it, i| out[i] = it;
    count.* = @intCast(n);
    return if (n < items.len) vc.VK_INCOMPLETE else vc.VK_SUCCESS;
}

fn extension(name: []const u8) vc.VkExtensionProperties {
    var e: vc.VkExtensionProperties = .{};
    @memcpy(e.extensionName[0..name.len], name);
    return e;
}

fn deviceIndex(physical: vc.VkPhysicalDevice) usize {
    return @intFromPtr(physical) - 0x2000;
}

const impl = struct {
    pub fn vkGetInstanceProcAddr(_: vc.VkInstance, name: [*c]const u8) callconv(.c) vc.PFN_vkVoidFunction {
        return lookup(std.mem.span(name));
    }

    pub fn vkGetDeviceProcAddr(_: vc.VkDevice, name: [*c]const u8) callconv(.c) vc.PFN_vkVoidFunction {
        return lookup(std.mem.span(name));
    }

    pub fn vkEnumerateInstanceVersion(out: [*c]u32) callconv(.c) vc.VkResult {
        out.* = config.instance_version;
        return vc.VK_SUCCESS;
    }

    pub fn vkEnumerateInstanceExtensionProperties(_: [*c]const u8, count: [*c]u32, out: [*c]vc.VkExtensionProperties) callconv(.c) vc.VkResult {
        const list = [_]vc.VkExtensionProperties{ extension("VK_KHR_surface"), extension("VK_EXT_debug_utils"), extension("VK_KHR_win32_surface"), extension("VK_KHR_android_surface"), extension("VK_KHR_xcb_surface") };
        return twoCall(vc.VkExtensionProperties, list[0..if (config.platform_surfaces) 5 else 2], count, out);
    }

    pub fn vkEnumerateInstanceLayerProperties(count: [*c]u32, out: [*c]vc.VkLayerProperties) callconv(.c) vc.VkResult {
        var layer: vc.VkLayerProperties = .{};
        const name = "VK_LAYER_KHRONOS_validation";
        @memcpy(layer.layerName[0..name.len], name);
        return twoCall(vc.VkLayerProperties, if (config.validation_layer) &.{layer} else &.{}, count, out);
    }

    pub fn vkCreateDebugUtilsMessengerEXT(_: vc.VkInstance, _: [*c]const vc.VkDebugUtilsMessengerCreateInfoEXT, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDebugUtilsMessengerEXT) callconv(.c) vc.VkResult {
        out.* = handle(vc.VkDebugUtilsMessengerEXT, 0x6000);
        seen.live_messengers += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyDebugUtilsMessengerEXT(_: vc.VkInstance, _: vc.VkDebugUtilsMessengerEXT, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_messengers -= 1;
    }

    pub fn vkCreateInstance(info: [*c]const vc.VkInstanceCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkInstance) callconv(.c) vc.VkResult {
        if (config.create_instance != vc.VK_SUCCESS) return config.create_instance;
        seen.enabled_instance_extension_count = info.*.enabledExtensionCount;
        seen.enabled_layer_count = info.*.enabledLayerCount;
        for (0..info.*.enabledExtensionCount) |i| {
            const name = std.mem.span(info.*.ppEnabledExtensionNames[i]);
            seen.enabled_instance_extensions[i] = @splat(0);
            @memcpy(seen.enabled_instance_extensions[i][0..name.len], name);
        }
        out.* = handle(vc.VkInstance, 0x1000);
        seen.live_instances += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyInstance(_: vc.VkInstance, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_instances -= 1;
    }

    pub fn vkEnumeratePhysicalDevices(_: vc.VkInstance, count: [*c]u32, out: [*c]vc.VkPhysicalDevice) callconv(.c) vc.VkResult {
        var all: [8]vc.VkPhysicalDevice = undefined;
        for (config.devices, 0..) |_, i| all[i] = handle(vc.VkPhysicalDevice, 0x2000 + i);
        return twoCall(vc.VkPhysicalDevice, all[0..config.devices.len], count, out);
    }

    pub fn vkGetPhysicalDeviceProperties2(physical: vc.VkPhysicalDevice, props: [*c]vc.VkPhysicalDeviceProperties2) callconv(.c) void {
        const d = &config.devices[deviceIndex(physical)].desc;
        props.*.properties.apiVersion = d.api_version;
        props.*.properties.deviceType = d.device_type;
        props.*.properties.vendorID = d.vendor_id;
        props.*.properties.deviceID = d.device_id;
        props.*.properties.deviceName = d.device_name;
        props.*.properties.limits = d.limits;
        props.*.properties.limits.framebufferColorSampleCounts = d.sample_counts.color;
        props.*.properties.limits.framebufferDepthSampleCounts = d.sample_counts.depth;
        props.*.properties.limits.framebufferStencilSampleCounts = d.sample_counts.stencil;
        props.*.properties.limits.sampledImageColorSampleCounts = d.sample_counts.sampled_color;
        props.*.properties.limits.sampledImageIntegerSampleCounts = d.sample_counts.sampled_integer;
        props.*.properties.limits.sampledImageDepthSampleCounts = d.sample_counts.sampled_depth;
        props.*.properties.limits.sampledImageStencilSampleCounts = d.sample_counts.sampled_stencil;
        var node: [*c]vc.VkBaseOutStructure = @ptrCast(@alignCast(props.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            switch (node.*.sType) {
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES => {
                    const drv: [*c]vc.VkPhysicalDeviceDriverProperties = @ptrCast(@alignCast(node));
                    drv.*.driverName = d.driver_name;
                    drv.*.driverInfo = d.driver_info;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES => {
                    const v12: [*c]vc.VkPhysicalDeviceVulkan12Properties = @ptrCast(@alignCast(node));
                    v12.*.framebufferIntegerColorSampleCounts = d.sample_counts.integer_color;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES => {
                    const m4: [*c]vc.VkPhysicalDeviceMaintenance4Properties = @ptrCast(@alignCast(node));
                    m4.*.maxBufferSize = d.max_buffer_size;
                },
                else => {},
            }
        }
    }

    pub fn vkGetPhysicalDeviceFeatures2(physical: vc.VkPhysicalDevice, feats: [*c]vc.VkPhysicalDeviceFeatures2) callconv(.c) void {
        const f = config.devices[deviceIndex(physical)].desc.features;
        feats.*.features.independentBlend = @intFromBool(f.independent_blend);
        feats.*.features.fragmentStoresAndAtomics = @intFromBool(f.fragment_stores_and_atomics);
        feats.*.features.fullDrawIndexUint32 = @intFromBool(f.full_draw_index_uint32);
        feats.*.features.depthBiasClamp = @intFromBool(f.depth_bias_clamp);
        feats.*.features.robustBufferAccess = @intFromBool(f.robust_buffer_access);
        feats.*.features.samplerAnisotropy = @intFromBool(f.sampler_anisotropy);
        feats.*.features.shaderStorageImageExtendedFormats = @intFromBool(f.shader_storage_image_extended_formats);
        feats.*.features.shaderStorageImageWriteWithoutFormat = @intFromBool(f.shader_storage_image_write_without_format);
        feats.*.features.sampleRateShading = @intFromBool(f.sample_rate_shading);
        var node: [*c]const vc.VkBaseInStructure = @ptrCast(@alignCast(feats.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            if (node.*.sType != vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES) continue;
            const v12: [*c]vc.VkPhysicalDeviceVulkan12Features = @ptrCast(@alignCast(@constCast(node)));
            v12.*.uniformBufferStandardLayout = @intFromBool(f.uniform_buffer_standard_layout);
        }
    }

    pub fn vkGetPhysicalDeviceQueueFamilyProperties(physical: vc.VkPhysicalDevice, count: [*c]u32, out: [*c]vc.VkQueueFamilyProperties) callconv(.c) void {
        const dev = config.devices[deviceIndex(physical)];
        // Families before the graphics one carry transfer only; a device without graphics has just that.
        const graphics_at = if (dev.graphics) dev.desc.queue_family orelse 0 else 0;
        var families: [8]vc.VkQueueFamilyProperties = undefined;
        const n: usize = if (dev.graphics) graphics_at + 1 else 1;
        for (families[0..n], 0..) |*f, i| {
            f.* = .{ .queueFlags = if (dev.graphics and i == graphics_at) vc.VK_QUEUE_GRAPHICS_BIT | vc.VK_QUEUE_COMPUTE_BIT | vc.VK_QUEUE_TRANSFER_BIT else vc.VK_QUEUE_TRANSFER_BIT, .queueCount = 1, .timestampValidBits = if (dev.graphics and i == graphics_at) dev.desc.timestamp_valid_bits else 0 };
        }
        _ = twoCall(vc.VkQueueFamilyProperties, families[0..n], count, out);
    }

    pub fn vkEnumerateDeviceExtensionProperties(physical: vc.VkPhysicalDevice, _: [*c]const u8, count: [*c]u32, out: [*c]vc.VkExtensionProperties) callconv(.c) vc.VkResult {
        const list = [_]vc.VkExtensionProperties{ extension("VK_KHR_maintenance1"), extension("VK_KHR_swapchain") };
        const n: usize = if (config.devices[deviceIndex(physical)].desc.has_swapchain) 2 else 1;
        return twoCall(vc.VkExtensionProperties, list[0..n], count, out);
    }

    pub fn vkCreateDevice(_: vc.VkPhysicalDevice, info: [*c]const vc.VkDeviceCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDevice) callconv(.c) vc.VkResult {
        if (config.create_device != vc.VK_SUCCESS) return config.create_device;
        seen.device_extension_count = info.*.enabledExtensionCount;
        seen.device_queue_family = info.*.pQueueCreateInfos[0].queueFamilyIndex;
        var node: [*c]const vc.VkBaseInStructure = @ptrCast(@alignCast(info.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            switch (node.*.sType) {
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 => {
                    const f: [*c]const vc.VkPhysicalDeviceFeatures2 = @ptrCast(@alignCast(node));
                    seen.core_features = f.*.features;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES => {
                    const f: [*c]const vc.VkPhysicalDeviceVulkan12Features = @ptrCast(@alignCast(node));
                    seen.timeline_semaphore_enabled = f.*.timelineSemaphore != 0;
                    seen.uniform_standard_layout_enabled = f.*.uniformBufferStandardLayout != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES => {
                    const f: [*c]const vc.VkPhysicalDeviceVulkan13Features = @ptrCast(@alignCast(node));
                    seen.dynamic_rendering_enabled = f.*.dynamicRendering != 0;
                    seen.synchronization2_enabled = f.*.synchronization2 != 0;
                    seen.maintenance4_enabled = f.*.maintenance4 != 0;
                    seen.robust_image_access_enabled = f.*.robustImageAccess != 0;
                    seen.demote_enabled = f.*.shaderDemoteToHelperInvocation != 0;
                    seen.zero_init_workgroup_enabled = f.*.shaderZeroInitializeWorkgroupMemory != 0;
                },
                else => {},
            }
        }
        out.* = handle(vc.VkDevice, 0x3000);
        seen.live_devices += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyDevice(_: vc.VkDevice, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_devices -= 1;
    }

    pub fn vkGetDeviceQueue(_: vc.VkDevice, _: u32, _: u32, out: [*c]vc.VkQueue) callconv(.c) void {
        out.* = handle(vc.VkQueue, 0x4000);
    }

    pub fn vkCreateSemaphore(_: vc.VkDevice, info: [*c]const vc.VkSemaphoreCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkSemaphore) callconv(.c) vc.VkResult {
        const type_info: [*c]const vc.VkSemaphoreTypeCreateInfo = @ptrCast(@alignCast(info.*.pNext));
        const timeline = type_info != null and type_info.*.sType == vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO and
            type_info.*.semaphoreType == vc.VK_SEMAPHORE_TYPE_TIMELINE and type_info.*.initialValue == 0;
        if (timeline) seen.timeline_semaphore_created = true;
        if (!timeline) {
            const n = seen.binary_semaphores;
            seen.binary_semaphores += 1;
            if (config.fail_binary_semaphore_at == n) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        }
        const i = for (&sems, 0..) |*sm, i| {
            if (!sm.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        sems[i] = .{ .used = true, .timeline = timeline };
        out.* = handle(vc.VkSemaphore, sem_tag + i * 8);
        seen.live_semaphores += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroySemaphore(_: vc.VkDevice, semaphore: vc.VkSemaphore, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const sm = &sems[semIndex(semaphore)];
        std.debug.assert(sm.used);
        // Work that waits on it or signals it has to have run.
        if (!dead and (sm.wait_serial > executed_through or sm.signal_serial > executed_through)) violate(@src());
        sm.* = .{};
        seen.live_semaphores -= 1;
    }

    pub fn vkGetSemaphoreCounterValue(_: vc.VkDevice, _: vc.VkSemaphore, out: [*c]u64) callconv(.c) vc.VkResult {
        if (config.on_counter) |f| f();
        if (config.counter_result == vc.VK_ERROR_DEVICE_LOST) dead = true;
        syncExecute();
        out.* = config.counter_value;
        return config.counter_result;
    }

    pub fn vkWaitSemaphores(_: vc.VkDevice, info: [*c]const vc.VkSemaphoreWaitInfo, timeout: u64) callconv(.c) vc.VkResult {
        if (config.on_wait) |f| f();
        seen.wait_calls += 1;
        seen.wait_timeout_ns = timeout;
        seen.wait_value = info.*.pValues[0];
        // No submission signals the largest value, so waiting for it can only time out.
        if (info.*.pValues[0] == std.math.maxInt(u64)) {
            syncExecute();
            return vc.VK_TIMEOUT;
        }
        // A wait that succeeds means the GPU got there.
        if (config.wait_result == vc.VK_SUCCESS) config.counter_value = @max(config.counter_value, info.*.pValues[0]);
        if (config.wait_result == vc.VK_ERROR_DEVICE_LOST) dead = true;
        syncExecute();
        return config.wait_result;
    }

    pub fn vkDeviceWaitIdle(_: vc.VkDevice) callconv(.c) vc.VkResult {
        seen.idle_waits += 1;
        drainQueue();
        return vc.VK_SUCCESS;
    }

    pub fn vkQueueWaitIdle(_: vc.VkQueue) callconv(.c) vc.VkResult {
        if (config.on_wait) |f| f();
        seen.queue_idle_waits += 1;
        drainQueue();
        return config.queue_idle_result;
    }

    pub fn vkGetPhysicalDeviceMemoryProperties(physical: vc.VkPhysicalDevice, out: [*c]vc.VkPhysicalDeviceMemoryProperties) callconv(.c) void {
        out.* = config.devices[deviceIndex(physical)].desc.memory;
    }

    pub fn vkAllocateMemory(_: vc.VkDevice, info: [*c]const vc.VkMemoryAllocateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDeviceMemory) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = for (&mems, 0..) |*m, i| {
            if (!m.used) break i;
        } else return vc.VK_ERROR_OUT_OF_DEVICE_MEMORY;
        const size: usize = @intCast(info.*.allocationSize);
        mems[i] = .{ .used = true, .data = std.heap.page_allocator.alloc(u8, size) catch return vc.VK_ERROR_OUT_OF_HOST_MEMORY };
        var node: [*c]const vc.VkBaseInStructure = @ptrCast(@alignCast(info.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO) seen.dedicated_allocs += 1;
        }
        out.* = handle(vc.VkDeviceMemory, memory_tag + i * 8);
        seen.live_memories += 1;
        seen.memory_allocs += 1;
        seen.last_memory_size = size;
        seen.last_memory_type = info.*.memoryTypeIndex;
        return vc.VK_SUCCESS;
    }

    pub fn vkFreeMemory(_: vc.VkDevice, memory: vc.VkDeviceMemory, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const m = &mems[memoryIndex(memory)];
        std.debug.assert(m.used);
        for (bufs) |b| {
            if (b.used and b.bound and b.mem == memoryIndex(memory) and busy(b)) violate(@src());
        }
        for (imgs) |im| {
            if (im.used and im.bound and im.mem == memoryIndex(memory) and imageBusy(im)) violate(@src());
        }
        if (m.mapped) seen.mapped_memories -= 1;
        std.heap.page_allocator.free(m.data);
        m.* = .{};
        seen.live_memories -= 1;
    }

    pub fn vkMapMemory(_: vc.VkDevice, memory: vc.VkDeviceMemory, _: vc.VkDeviceSize, _: vc.VkDeviceSize, _: vc.VkMemoryMapFlags, out: [*c]?*anyopaque) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const m = &mems[memoryIndex(memory)];
        m.mapped = true;
        seen.mapped_memories += 1;
        out.* = m.data.ptr;
        return vc.VK_SUCCESS;
    }

    pub fn vkFlushMappedMemoryRanges(_: vc.VkDevice, count: u32, ranges: [*c]const vc.VkMappedMemoryRange) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (ranges[0..count]) |r| checkRange(r);
        seen.flushes += 1;
        seen.last_flush_offset = ranges[0].offset;
        seen.last_flush_size = ranges[0].size;
        return vc.VK_SUCCESS;
    }

    pub fn vkInvalidateMappedMemoryRanges(_: vc.VkDevice, count: u32, ranges: [*c]const vc.VkMappedMemoryRange) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (ranges[0..count]) |r| checkRange(r);
        seen.invalidates += 1;
        seen.last_flush_offset = ranges[0].offset;
        seen.last_flush_size = ranges[0].size;
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateBuffer(_: vc.VkDevice, info: [*c]const vc.VkBufferCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkBuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = for (&bufs, 0..) |*b, i| {
            if (!b.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        if (info.*.size == 0) violate(@src());
        bufs[i] = .{ .used = true, .size = info.*.size, .usage = info.*.usage };
        out.* = mkHandle(vc.VkBuffer, .buffer, buffer_tag, i);
        seen.live_buffers += 1;
        seen.buffer_creates += 1;
        seen.last_buffer_size = info.*.size;
        seen.last_buffer_usage = info.*.usage;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyBuffer(_: vc.VkDevice, buffer: vc.VkBuffer, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const b = &bufs[bufferIndex(buffer)];
        std.debug.assert(b.used);
        if (busy(b.*)) violate(@src());
        b.segs.deinit(std.heap.page_allocator);
        b.* = .{};
        retire(.buffer, bufferIndex(buffer));
        seen.live_buffers -= 1;
    }

    pub fn vkGetBufferMemoryRequirements2(_: vc.VkDevice, info: [*c]const vc.VkBufferMemoryRequirementsInfo2, out: [*c]vc.VkMemoryRequirements2) callconv(.c) void {
        const b = bufs[bufferIndex(info.*.buffer)];
        out.*.memoryRequirements = .{
            .size = std.mem.alignForward(u64, b.size, config.buffer_alignment),
            .alignment = config.buffer_alignment,
            .memoryTypeBits = config.type_bits,
        };
        var node: [*c]vc.VkBaseOutStructure = @ptrCast(@alignCast(out.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS) {
                const d: [*c]vc.VkMemoryDedicatedRequirements = @ptrCast(@alignCast(node));
                d.*.prefersDedicatedAllocation = @intFromBool(config.prefer_dedicated);
            }
        }
    }

    pub fn vkBindBufferMemory2(_: vc.VkDevice, count: u32, infos: [*c]const vc.VkBindBufferMemoryInfo) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (infos[0..count]) |info| {
            const b = &bufs[bufferIndex(info.buffer)];
            const m = &mems[memoryIndex(info.memory)];
            if (bad(info.memoryOffset + b.size > m.data.len or b.bound, @src())) continue;
            b.bound = true;
            b.mem = memoryIndex(info.memory);
            b.offset = info.memoryOffset;
            seen.last_bind_offset = info.memoryOffset;
            @memset(m.data[@intCast(b.offset)..][0..@intCast(b.size)], 0xAA);
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateCommandPool(_: vc.VkDevice, _: [*c]const vc.VkCommandPoolCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkCommandPool) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        out.* = handle(vc.VkCommandPool, 0x8000 + pool_count * 8);
        pool_count += 1;
        seen.live_pools += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyCommandPool(_: vc.VkDevice, pool: vc.VkCommandPool, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_pools -= 1;
        // Only the pool's own command buffers go with it (a second device keeps its own).
        const index = (@intFromPtr(pool) - 0x8000) / 8;
        for (&cmds) |*cmd| {
            if (cmd.used and cmd.pool != index) continue;
            cmd.ops.deinit(std.heap.page_allocator);
            cmd.refs.deinit(std.heap.page_allocator);
            cmd.* = .{};
        }
    }

    pub fn vkAllocateCommandBuffers(_: vc.VkDevice, info: [*c]const vc.VkCommandBufferAllocateInfo, out: [*c]vc.VkCommandBuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (0..info.*.commandBufferCount) |n| {
            const i = for (&cmds, 0..) |*cmd, i| {
                if (!cmd.used) break i;
            } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            cmds[i] = .{ .used = true, .pool = (@intFromPtr(info.*.commandPool) - 0x8000) / 8 };
            out[n] = handle(vc.VkCommandBuffer, cmd_tag + i * 8);
            seen.cmd_allocs += 1;
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkResetCommandBuffer(cmd: vc.VkCommandBuffer, _: vc.VkCommandBufferResetFlags) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.inflight and !dead) violate(@src());
        slot.ops.clearRetainingCapacity();
        slot.refs.clearRetainingCapacity();
        slot.state = .initial;
        slot.rendering = false;
        return vc.VK_SUCCESS;
    }

    pub fn vkBeginCommandBuffer(cmd: vc.VkCommandBuffer, _: [*c]const vc.VkCommandBufferBeginInfo) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .initial) violate(@src());
        slot.state = .recording;
        return vc.VK_SUCCESS;
    }

    pub fn vkEndCommandBuffer(cmd: vc.VkCommandBuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        slot.state = .executable;
        return vc.VK_SUCCESS;
    }

    pub fn vkCmdCopyBuffer(cmd: vc.VkCommandBuffer, src: vc.VkBuffer, dst: vc.VkBuffer, count: u32, regions: [*c]const vc.VkBufferCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .copy = .{ .src = slot.buf(src), .dst = slot.buf(dst), .src_offset = r.srcOffset, .dst_offset = r.dstOffset, .size = r.size } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdFillBuffer(cmd: vc.VkCommandBuffer, dst: vc.VkBuffer, offset: vc.VkDeviceSize, size: vc.VkDeviceSize, value: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .fill = .{ .dst = slot.buf(dst), .offset = offset, .size = size, .value = value } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdPipelineBarrier2(cmd: vc.VkCommandBuffer, info: [*c]const vc.VkDependencyInfo) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        var op: Op = .{ .barrier = .{ .count = info.*.memoryBarrierCount, .first = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2 } } };
        if (info.*.memoryBarrierCount != 0) {
            op.barrier.first = info.*.pMemoryBarriers[0];
            if (info.*.memoryBarrierCount > op.barrier.mems.len) @panic("fake: too many memory barriers in one call");
            for (info.*.pMemoryBarriers[0..info.*.memoryBarrierCount], op.barrier.mems[0..info.*.memoryBarrierCount]) |mb, *out| out.* = .{ .src_stage = mb.srcStageMask, .src_access = mb.srcAccessMask, .dst_stage = mb.dstStageMask, .dst_access = mb.dstAccessMask };
        }
        if (info.*.bufferMemoryBarrierCount != 0) {
            for (info.*.pBufferMemoryBarriers[0..info.*.bufferMemoryBarrierCount]) |bb| {
                if (op.barrier.buf_count == op.barrier.bufs.len) @panic("fake: too many buffer barriers in one call");
                op.barrier.bufs[op.barrier.buf_count] = .{ .buf = slot.buf(bb.buffer), .offset = bb.offset, .size = bb.size, .scope = .{ .src_stage = bb.srcStageMask, .src_access = bb.srcAccessMask, .dst_stage = bb.dstStageMask, .dst_access = bb.dstAccessMask } };
                op.barrier.buf_count += 1;
            }
        }
        if (info.*.imageMemoryBarrierCount != 0) {
            for (info.*.pImageMemoryBarriers[0..info.*.imageMemoryBarrierCount]) |ib| {
                if (op.barrier.image_count == op.barrier.images.len) @panic("fake: too many image barriers in one call");
                op.barrier.images[op.barrier.image_count] = .{ .img = slot.img(ib.image), .old = ib.oldLayout, .new = ib.newLayout, .aspect = ib.subresourceRange.aspectMask, .src_stage = ib.srcStageMask, .dst_stage = ib.dstStageMask, .src_access = ib.srcAccessMask, .dst_access = ib.dstAccessMask, .whole = ib.subresourceRange.levelCount == vc.VK_REMAINING_MIP_LEVELS and ib.subresourceRange.layerCount == vc.VK_REMAINING_ARRAY_LAYERS and ib.subresourceRange.baseMipLevel == 0 and ib.subresourceRange.baseArrayLayer == 0, .base_mip = ib.subresourceRange.baseMipLevel, .levels = ib.subresourceRange.levelCount, .base_layer = ib.subresourceRange.baseArrayLayer, .layers = ib.subresourceRange.layerCount };
                op.barrier.image_count += 1;
            }
        }
        slot.ops.append(std.heap.page_allocator, op) catch @panic("fake: out of memory");
    }

    pub fn vkGetPhysicalDeviceFormatProperties(physical: vc.VkPhysicalDevice, f: vc.VkFormat, out: [*c]vc.VkFormatProperties) callconv(.c) void {
        out.* = .{ .optimalTilingFeatures = config.devices[deviceIndex(physical)].desc.format_props.get(f) };
    }

    pub fn vkCreateImage(_: vc.VkDevice, info: [*c]const vc.VkImageCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkImage) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = for (&imgs, 0..) |*im, i| {
            if (!im.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const ci = info.*;
        const three_d = ci.imageType == vc.VK_IMAGE_TYPE_3D;
        var im: Img = .{
            .used = true,
            .format = ci.format,
            .width = ci.extent.width,
            .height = ci.extent.height,
            .depth = if (three_d) ci.extent.depth else 1,
            .mips = ci.mipLevels,
            .layers = ci.arrayLayers,
            .samples = ci.samples,
            .usage = ci.usage,
            .three_d = three_d,
        };
        if (ci.extent.width == 0 or ci.extent.height == 0 or ci.extent.depth == 0 or ci.mipLevels == 0 or ci.arrayLayers == 0) violate(@src());
        // The fake models one multisampled count, and Vulkan allows a multisampled image one 2D level and layer, no storage and no cube.
        if (ci.samples != vc.VK_SAMPLE_COUNT_1_BIT) {
            _ = bad(ci.samples != vc.VK_SAMPLE_COUNT_4_BIT or three_d or ci.mipLevels != 1 or ci.arrayLayers != 1, @src());
            _ = bad(ci.usage & vc.VK_IMAGE_USAGE_STORAGE_BIT != 0 or ci.flags & vc.VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT != 0 or ci.imageType != vc.VK_IMAGE_TYPE_2D, @src());
            _ = bad(ci.usage & (vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) == 0, @src()); // it is only ever an attachment
        }
        if (ci.initialLayout != vc.VK_IMAGE_LAYOUT_UNDEFINED or ci.tiling != vc.VK_IMAGE_TILING_OPTIMAL) violate(@src());
        if (three_d and ci.arrayLayers != 1) violate(@src());
        im.bytes = imageBytesTotal(im);
        allocHazards(&im);
        imgs[i] = im;
        out.* = mkHandle(vc.VkImage, .image, image_tag, i);
        seen.live_images += 1;
        seen.image_creates += 1;
        seen.last_image_format = ci.format;
        seen.last_image_extent = .{ ci.extent.width, ci.extent.height, ci.extent.depth };
        seen.last_image_mips = ci.mipLevels;
        seen.last_image_layers = ci.arrayLayers;
        seen.last_image_samples = ci.samples;
        seen.last_image_usage = ci.usage;
        seen.last_image_flags = ci.flags;
        seen.last_image_type = ci.imageType;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyImage(_: vc.VkDevice, image: vc.VkImage, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const im = &imgs[imageIndex(image)];
        std.debug.assert(im.used);
        if (imageBusy(im.*) or im.swap) violate(@src()); // a swapchain's images go with the swapchain
        freeHazards(im);
        im.* = .{};
        retire(.image, imageIndex(image));
        seen.live_images -= 1;
    }

    pub fn vkGetImageMemoryRequirements2(_: vc.VkDevice, info: [*c]const vc.VkImageMemoryRequirementsInfo2, out: [*c]vc.VkMemoryRequirements2) callconv(.c) void {
        const im = imgs[imageIndex(info.*.image)];
        out.*.memoryRequirements = .{
            .size = std.mem.alignForward(u64, im.bytes, config.image_alignment),
            .alignment = config.image_alignment,
            .memoryTypeBits = config.type_bits,
        };
        var node: [*c]vc.VkBaseOutStructure = @ptrCast(@alignCast(out.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS) {
                const d: [*c]vc.VkMemoryDedicatedRequirements = @ptrCast(@alignCast(node));
                d.*.prefersDedicatedAllocation = @intFromBool(config.prefer_dedicated);
            }
        }
    }

    pub fn vkBindImageMemory2(_: vc.VkDevice, count: u32, infos: [*c]const vc.VkBindImageMemoryInfo) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (infos[0..count]) |info| {
            const im = &imgs[imageIndex(info.image)];
            const m = &mems[memoryIndex(info.memory)];
            if (bad(info.memoryOffset + im.bytes > m.data.len or im.bound, @src())) continue;
            im.bound = true;
            im.mem = memoryIndex(info.memory);
            im.offset = info.memoryOffset;
            seen.last_bind_offset = info.memoryOffset;
            @memset(m.data[@intCast(im.offset)..][0..@intCast(im.bytes)], 0xAA);
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateImageView(_: vc.VkDevice, info: [*c]const vc.VkImageViewCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkImageView) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = for (&views, 0..) |*v, i| {
            if (!v.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const ci = info.*;
        const image = imageIndex(ci.image);
        const im = imgs[image];
        const r = ci.subresourceRange;
        const mips = if (r.levelCount == vc.VK_REMAINING_MIP_LEVELS) im.mips - r.baseMipLevel else r.levelCount;
        const layers = if (r.layerCount == vc.VK_REMAINING_ARRAY_LAYERS) im.layers - r.baseArrayLayer else r.layerCount;
        if (!im.used or r.baseMipLevel + mips > im.mips or r.baseArrayLayer + layers > im.layers or mips == 0 or layers == 0) violate(@src());
        if (ci.format != im.format) violate(@src());
        // A view shows aspects the image has, and a multisampled image only has 2D views.
        _ = bad(r.aspectMask == 0 or r.aspectMask & ~formatAspects(im.format) != 0, @src());
        _ = bad(im.samples != 1 and ci.viewType != vc.VK_IMAGE_VIEW_TYPE_2D, @src());
        views[i] = .{ .used = true, .image = image, .format = ci.format, .base_mip = r.baseMipLevel, .mips = mips, .base_layer = r.baseArrayLayer, .layers = layers, .aspect = r.aspectMask };
        out.* = mkHandle(vc.VkImageView, .view, view_tag, i);
        seen.live_views += 1;
        seen.view_creates += 1;
        seen.last_view_type = ci.viewType;
        seen.last_view_aspect = r.aspectMask;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyImageView(_: vc.VkDevice, view: vc.VkImageView, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const v = &views[viewIndex(view)];
        std.debug.assert(v.used);
        if (v.inflight > executed_through and !dead) violate(@src());
        v.* = .{};
        retire(.view, viewIndex(view));
        seen.live_views -= 1;
    }

    pub fn vkCmdCopyBufferToImage(cmd: vc.VkCommandBuffer, src: vc.VkBuffer, dst: vc.VkImage, layout: vc.VkImageLayout, count: u32, regions: [*c]const vc.VkBufferImageCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        for (regions[0..count]) |r| noteCopy(r);
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .buffer_image = .{ .to_image = true, .buf = slot.buf(src), .img = slot.img(dst), .layout = layout, .region = r } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdCopyImageToBuffer(cmd: vc.VkCommandBuffer, src: vc.VkImage, layout: vc.VkImageLayout, dst: vc.VkBuffer, count: u32, regions: [*c]const vc.VkBufferImageCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        for (regions[0..count]) |r| noteCopy(r);
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .buffer_image = .{ .to_image = false, .buf = slot.buf(dst), .img = slot.img(src), .layout = layout, .region = r } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdCopyImage(cmd: vc.VkCommandBuffer, src: vc.VkImage, src_layout: vc.VkImageLayout, dst: vc.VkImage, dst_layout: vc.VkImageLayout, count: u32, regions: [*c]const vc.VkImageCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .image_image = .{ .src = slot.img(src), .dst = slot.img(dst), .src_layout = src_layout, .dst_layout = dst_layout, .region = r } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdClearColorImage(cmd: vc.VkCommandBuffer, image: vc.VkImage, layout: vc.VkImageLayout, color: [*c]const vc.VkClearColorValue, count: u32, ranges: [*c]const vc.VkImageSubresourceRange) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        for (ranges[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .clear_image = .{ .img = slot.img(image), .layout = layout, .range = r, .color = color.*, .depth_stencil = false, .ds = .{} } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdClearDepthStencilImage(cmd: vc.VkCommandBuffer, image: vc.VkImage, layout: vc.VkImageLayout, value: [*c]const vc.VkClearDepthStencilValue, count: u32, ranges: [*c]const vc.VkImageSubresourceRange) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        for (ranges[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .clear_image = .{ .img = slot.img(image), .layout = layout, .range = r, .color = .{ .uint32 = .{ 0, 0, 0, 0 } }, .depth_stencil = true, .ds = value.* } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdBeginRendering(cmd: vc.VkCommandBuffer, info: [*c]const vc.VkRenderingInfo) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording or slot.rendering) violate(@src());
        slot.rendering = true;
        var op: Op = .{ .begin_rendering = .{ .count = @intCast(info.*.colorAttachmentCount), .width = info.*.renderArea.extent.width, .height = info.*.renderArea.extent.height } };
        if (info.*.layerCount != 1 or info.*.colorAttachmentCount > op.begin_rendering.att.len) violate(@src());
        const n = @min(info.*.colorAttachmentCount, op.begin_rendering.att.len);
        op.begin_rendering.count = @intCast(n);
        for (0..n) |k| {
            const a = info.*.pColorAttachments[k];
            const out = &op.begin_rendering.att[k];
            out.* = .{ .view = slot.view(a.imageView), .layout = a.imageLayout, .load = a.loadOp, .store = a.storeOp, .color = a.clearValue.color };
            // A resolve names a view and a mode together; the port only averages.
            _ = bad((a.resolveImageView == null) != (a.resolveMode == vc.VK_RESOLVE_MODE_NONE), @src());
            if (a.resolveImageView != null) {
                out.resolve = slot.view(a.resolveImageView);
                out.resolve_mode = a.resolveMode;
                out.resolve_layout = a.resolveImageLayout;
                _ = bad(a.resolveMode != vc.VK_RESOLVE_MODE_AVERAGE_BIT, @src());
            }
        }
        // Depth and stencil: WebGPU never resolves them or leaves a load undefined, a read-only layout is never cleared or stored into,
        // and a combined format is one view for both.
        const ds_infos = [_]struct { info: [*c]const vc.VkRenderingAttachmentInfo, out: *?Attachment }{
            .{ .info = info.*.pDepthAttachment, .out = &op.begin_rendering.depth },
            .{ .info = info.*.pStencilAttachment, .out = &op.begin_rendering.stencil },
        };
        for (ds_infos) |d| {
            const a = (d.info orelse continue).*;
            d.out.* = .{ .view = slot.view(a.imageView), .layout = a.imageLayout, .load = a.loadOp, .store = a.storeOp, .color = .{ .uint32 = .{ 0, 0, 0, 0 } }, .ds = a.clearValue.depthStencil };
            const read_only = a.imageLayout == vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
            _ = bad(a.resolveMode != vc.VK_RESOLVE_MODE_NONE or a.resolveImageView != null or a.loadOp == vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE, @src());
            _ = bad(a.imageLayout != vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL and !read_only, @src());
            _ = bad(read_only and (a.loadOp == vc.VK_ATTACHMENT_LOAD_OP_CLEAR or a.storeOp != vc.VK_ATTACHMENT_STORE_OP_NONE), @src());
        }
        if (info.*.pDepthAttachment != null and info.*.pStencilAttachment != null) {
            const dp = info.*.pDepthAttachment.*;
            const sp = info.*.pStencilAttachment.*;
            _ = bad(dp.imageView != sp.imageView or dp.imageLayout != sp.imageLayout, @src());
        }
        slot.ops.append(std.heap.page_allocator, op) catch @panic("fake: out of memory");
    }

    pub fn vkCmdEndRendering(cmd: vc.VkCommandBuffer) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording or !slot.rendering) violate(@src());
        slot.rendering = false;
        slot.ops.append(std.heap.page_allocator, .end_rendering) catch @panic("fake: out of memory");
    }

    pub fn vkQueueSubmit2(_: vc.VkQueue, count: u32, submits: [*c]const vc.VkSubmitInfo2, _: vc.VkFence) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (submits[0..count]) |sub| {
            if (seen.submits < seen.submit_cmds.len) seen.submit_cmds[seen.submits] = sub.commandBufferInfoCount;
            seen.submits += 1;
            seen.last_submit_cmds = sub.commandBufferInfoCount;
            const signal = sub.pSignalSemaphoreInfos[0].value;
            seen.last_signal = signal;
            var entry: Queued = .{ .serial = signal };
            seen.submit_waits += sub.waitSemaphoreInfoCount;
            seen.last_submit_waits = sub.waitSemaphoreInfoCount;
            if (sub.signalSemaphoreInfoCount > 1) seen.binary_signals += sub.signalSemaphoreInfoCount - 1;
            if (sub.waitSemaphoreInfoCount != 0) for (sub.pWaitSemaphoreInfos[0..sub.waitSemaphoreInfoCount]) |w| waitBinary(w.semaphore, signal, w.stageMask);
            if (sub.signalSemaphoreInfoCount > 1) for (sub.pSignalSemaphoreInfos[1..sub.signalSemaphoreInfoCount]) |sg| signalBinary(sg.semaphore, signal);
            for (sub.pCommandBufferInfos[0..sub.commandBufferInfoCount]) |ci| {
                const idx = cmdIndex(ci.commandBuffer);
                entry.cmds[entry.n] = idx;
                entry.n += 1;
                cmds[idx].inflight = true;
                for (cmds[idx].ops.items) |op| switch (op) {
                    .copy => |cp| {
                        bufs[cp.src].inflight = signal;
                        bufs[cp.dst].inflight = signal;
                    },
                    .fill => |f| bufs[f.dst].inflight = signal,
                    .barrier => |b| for (b.images[0..b.image_count]) |ib| {
                        imgs[ib.img].inflight = signal;
                    },
                    .buffer_image => |bi| {
                        bufs[bi.buf].inflight = signal;
                        imgs[bi.img].inflight = signal;
                    },
                    .image_image => |ii| {
                        imgs[ii.src].inflight = signal;
                        imgs[ii.dst].inflight = signal;
                    },
                    .clear_image => |cl| imgs[cl.img].inflight = signal,
                    .begin_rendering => |br| {
                        for (br.att[0..br.count]) |a| {
                            markViewInflight(a.view, signal);
                            if (a.resolve) |r| markViewInflight(r, signal);
                        }
                        if (br.depth) |a| markViewInflight(a.view, signal);
                        if (br.stencil) |a| markViewInflight(a.view, signal);
                    },
                    .reset_queries => |q| query_pools[q.pool].inflight = signal,
                    .write_timestamp => |q| query_pools[q.pool].inflight = signal,
                    .copy_queries => |q| {
                        query_pools[q.pool].inflight = signal;
                        bufs[q.dst].inflight = signal;
                    },
                    .end_rendering, .dispatch, .set_viewport, .set_scissor, .set_stencil_reference, .draw, .label_begin, .label_end => {},
                    .bind_vertex => |bv| bufs[bv.buffer].inflight = signal,
                    .bind_index => |bi| bufs[bi.buffer].inflight = signal,
                    .bind_pipeline => |bp| pipelines[bp.pipeline].inflight = signal,
                    .bind_sets => |bs| for (bs.sets[0..bs.count]) |si| {
                        sets[si].inflight = signal;
                        for (sets[si].written) |w| {
                            const d = w orelse continue;
                            switch (d) {
                                .buffer => |x| bufs[x.buffer].inflight = signal,
                                .image => |x| {
                                    views[x.view].inflight = signal;
                                    imgs[views[x.view].image].inflight = signal;
                                },
                                .sampler => |x| samplers[x.slot].inflight = signal,
                            }
                        }
                    },
                };
            }
            queued[queued_len] = entry;
            queued_len += 1;
            if (config.auto_complete) config.counter_value = @max(config.counter_value, signal);
        }
        syncExecute();
        return vc.VK_SUCCESS;
    }

    // ------------------------------------------------------------ shaders, descriptors, compute pipelines

    pub fn vkCreateShaderModule(_: vc.VkDevice, info: [*c]const vc.VkShaderModuleCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkShaderModule) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&shaders) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        // SPIR-V is whole words that start with the magic number.
        _ = bad(info.*.codeSize == 0 or info.*.codeSize % 4 != 0 or info.*.pCode[0] != 0x07230203, @src());
        shaders[i] = .{ .used = true, .bindings = scanBindings(info.*.pCode[0 .. info.*.codeSize / 4]) };
        out.* = handle(vc.VkShaderModule, shader_tag + i * 8);
        seen.live_shaders += 1;
        seen.shader_creates += 1;
        seen.last_shader_words = @intCast(info.*.codeSize / 4);
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyShaderModule(_: vc.VkDevice, module: vc.VkShaderModule, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = (@intFromPtr(module) - shader_tag) / 8;
        std.debug.assert(shaders[i].used);
        shaders[i] = .{};
        seen.live_shaders -= 1;
    }

    pub fn vkCreateDescriptorSetLayout(_: vc.VkDevice, info: [*c]const vc.VkDescriptorSetLayoutCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDescriptorSetLayout) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&set_layouts) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        var l: SetLayout = .{ .used = true };
        if (bad(info.*.bindingCount > l.bindings.len, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        l.count = @intCast(info.*.bindingCount);
        for (info.*.pBindings[0..info.*.bindingCount], l.bindings[0..l.count], 0..) |b, *out_b, n| {
            // Bindings are unique, and a binding has one descriptor of a type the port makes.
            for (l.bindings[0..n]) |earlier| _ = bad(earlier.binding == b.binding, @src());
            _ = bad(b.descriptorCount != 1 or b.stageFlags == 0, @src());
            out_b.* = .{ .binding = b.binding, .descriptor_type = b.descriptorType, .stages = b.stageFlags };
        }
        set_layouts[i] = l;
        out.* = handle(vc.VkDescriptorSetLayout, set_layout_tag + i * 8);
        seen.live_set_layouts += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyDescriptorSetLayout(_: vc.VkDevice, layout: vc.VkDescriptorSetLayout, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = (@intFromPtr(layout) - set_layout_tag) / 8;
        std.debug.assert(set_layouts[i].used);
        set_layouts[i] = .{};
        seen.live_set_layouts -= 1;
    }

    pub fn vkCreatePipelineLayout(_: vc.VkDevice, info: [*c]const vc.VkPipelineLayoutCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkPipelineLayout) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&pipe_layouts) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        var l: PipeLayout = .{ .used = true };
        if (bad(info.*.setLayoutCount > l.sets.len or info.*.pushConstantRangeCount != 0, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        l.count = @intCast(info.*.setLayoutCount);
        for (0..l.count) |k| {
            const o = &l.sets[k];
            o.* = (@intFromPtr(info.*.pSetLayouts[k]) - set_layout_tag) / 8;
            _ = bad(!set_layouts[o.*].used, @src());
        }
        pipe_layouts[i] = l;
        out.* = handle(vc.VkPipelineLayout, pipe_layout_tag + i * 8);
        seen.live_pipeline_layouts += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyPipelineLayout(_: vc.VkDevice, layout: vc.VkPipelineLayout, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = (@intFromPtr(layout) - pipe_layout_tag) / 8;
        std.debug.assert(pipe_layouts[i].used);
        pipe_layouts[i] = .{};
        seen.live_pipeline_layouts -= 1;
    }

    pub fn vkCreateDescriptorPool(_: vc.VkDevice, info: [*c]const vc.VkDescriptorPoolCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDescriptorPool) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&desc_pools) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        var p: DescPool = .{ .used = true, .max_sets = info.*.maxSets, .frees = info.*.flags & vc.VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT != 0 };
        _ = bad(info.*.maxSets == 0 or info.*.poolSizeCount == 0, @src());
        seen.last_pool_sizes = @splat(0);
        for (info.*.pPoolSizes[0..info.*.poolSizeCount]) |ps| {
            _ = bad(ps.descriptorCount == 0 or ps.type >= p.sizes.len, @src());
            if (ps.type < p.sizes.len) {
                p.sizes[ps.type] += ps.descriptorCount;
                seen.last_pool_sizes[ps.type] += ps.descriptorCount;
            }
        }
        desc_pools[i] = p;
        out.* = handle(vc.VkDescriptorPool, desc_pool_tag + i * 8);
        seen.live_descriptor_pools += 1;
        seen.descriptor_pool_creates += 1;
        seen.last_pool_sets = info.*.maxSets;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyDescriptorPool(_: vc.VkDevice, pool: vc.VkDescriptorPool, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = (@intFromPtr(pool) - desc_pool_tag) / 8;
        std.debug.assert(desc_pools[i].used);
        // The port frees every set before its pool goes.
        for (&sets) |*set| _ = bad(set.used and set.pool == i, @src());
        desc_pools[i] = .{};
        seen.live_descriptor_pools -= 1;
    }

    pub fn vkAllocateDescriptorSets(_: vc.VkDevice, info: [*c]const vc.VkDescriptorSetAllocateInfo, out: [*c]vc.VkDescriptorSet) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        if (bad(info.*.descriptorSetCount != 1, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const call_index = seen.set_alloc_calls;
        seen.set_alloc_calls += 1;
        if (std.mem.indexOfScalar(u32, config.fragment_set_allocs, call_index) != null) return vc.VK_ERROR_FRAGMENTED_POOL;
        const pi = (@intFromPtr(info.*.descriptorPool) - desc_pool_tag) / 8;
        const pool = &desc_pools[pi];
        const li = (@intFromPtr(info.*.pSetLayouts[0]) - set_layout_tag) / 8;
        _ = bad(!pool.used or !set_layouts[li].used, @src());
        const i = freeSlot(&sets) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        // The port counts its pools' room itself, so asking for more than a pool has is its bug.
        var need: [16]u32 = @splat(0);
        for (set_layouts[li].bindings[0..set_layouts[li].count]) |b| need[b.descriptor_type] += 1;
        var over = pool.live_sets >= pool.max_sets;
        for (need, pool.used_sizes, pool.sizes) |n, have, cap| over = over or have + n > cap;
        if (bad(over, @src())) return vc.VK_ERROR_OUT_OF_POOL_MEMORY;
        pool.live_sets += 1;
        for (&pool.used_sizes, need) |*u, n| u.* += n;
        sets[i] = .{ .used = true, .pool = pi, .layout = li };
        out[0] = mkHandle(vc.VkDescriptorSet, .set, set_tag, i);
        seen.live_sets += 1;
        seen.set_allocs += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkFreeDescriptorSets(_: vc.VkDevice, pool: vc.VkDescriptorPool, count: u32, list: [*c]const vc.VkDescriptorSet) callconv(.c) vc.VkResult {
        const pi = (@intFromPtr(pool) - desc_pool_tag) / 8;
        _ = bad(!desc_pools[pi].frees, @src());
        for (list[0..count]) |h| {
            const i = slotOf(h, set_tag);
            const set = &sets[i];
            if (bad(!set.used or set.pool != pi or (set.inflight > executed_through and !dead), @src())) continue;
            const p = &desc_pools[pi];
            p.live_sets -= 1;
            var need: [16]u32 = @splat(0);
            for (set_layouts[set.layout].bindings[0..set_layouts[set.layout].count]) |b| need[b.descriptor_type] += 1;
            for (&p.used_sizes, need) |*u, n| u.* -= n;
            set.* = .{};
            retire(.set, i);
            seen.live_sets -= 1;
            seen.set_frees += 1;
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkUpdateDescriptorSets(_: vc.VkDevice, write_count: u32, writes: [*c]const vc.VkWriteDescriptorSet, copy_count: u32, _: [*c]const vc.VkCopyDescriptorSet) callconv(.c) void {
        _ = bad(copy_count != 0, @src());
        for (writes[0..write_count]) |w| {
            const i = slotOf(w.dstSet, set_tag);
            if (bad(!sets[i].used or w.descriptorCount != 1, @src())) continue;
            const l = set_layouts[sets[i].layout];
            const slot = for (l.bindings[0..l.count], 0..) |b, n| {
                if (b.binding == w.dstBinding) break n;
            } else l.count;
            if (bad(slot == l.count, @src())) continue; // a binding the layout does not have
            _ = bad(l.bindings[slot].descriptor_type != w.descriptorType, @src());
            const is_buffer = w.descriptorType == vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER or w.descriptorType == vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
            // Exactly the info struct the descriptor type reads.
            if (bad(is_buffer != (w.pBufferInfo != null) or is_buffer == (w.pImageInfo != null), @src())) continue;
            if (is_buffer) {
                const bi = w.pBufferInfo[0];
                const bx = bufferIndex(bi.buffer);
                const buf = bufs[bx];
                const want: u32 = if (w.descriptorType == vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER) vc.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT else vc.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
                // The range lies inside the buffer and the buffer has the usage the descriptor type needs.
                _ = bad(!buf.used or bi.offset + bi.range > buf.size or bi.range == 0 or buf.usage & want == 0, @src());
                sets[i].written[slot] = .{ .buffer = .{ .buffer = bx, .gen = genOf(bi.buffer, buffer_tag), .offset = bi.offset, .range = bi.range } };
            } else if (w.descriptorType == vc.VK_DESCRIPTOR_TYPE_SAMPLER) {
                const ii = w.pImageInfo[0];
                // A sampler descriptor names a live sampler and no view.
                if (bad(ii.sampler == null or ii.imageView != null, @src())) continue;
                const si = slotOf(ii.sampler, sampler_tag);
                if (bad(!samplers[si].used, @src())) continue;
                sets[i].written[slot] = .{ .sampler = .{ .slot = si, .gen = genOf(ii.sampler, sampler_tag) } };
            } else {
                writeImageDescriptor(&sets[i], slot, w);
            }
            seen.descriptor_writes += 1;
        }
    }

    fn writeImageDescriptor(set: *DescSet, slot: usize, w: vc.VkWriteDescriptorSet) void {
        const ii = w.pImageInfo[0];
        const storage = w.descriptorType == vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
        if (bad(!storage and w.descriptorType != vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, @src())) return;
        // An image descriptor names a live view and, with no combined sampler, no sampler.
        if (bad(ii.imageView == null or ii.sampler != null, @src())) return;
        const vi = viewIndex(ii.imageView);
        const v = views[vi];
        if (bad(!v.used or !imgs[v.image].used, @src())) return;
        const im = imgs[v.image];
        const props = format_props.get(im.format);
        // The image has the usage and its format the feature the descriptor type needs.
        const usage_bit: u32 = if (storage) vc.VK_IMAGE_USAGE_STORAGE_BIT else vc.VK_IMAGE_USAGE_SAMPLED_BIT;
        const feature_bit: u32 = if (storage) vc.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT else vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT;
        _ = bad(im.usage & usage_bit == 0 or props & feature_bit == 0, @src());
        // A storage image is read and written in GENERAL; a sampled one in a layout a shader reads from.
        const layout_ok = if (storage) ii.imageLayout == vc.VK_IMAGE_LAYOUT_GENERAL else (ii.imageLayout == vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL or ii.imageLayout == vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL or ii.imageLayout == vc.VK_IMAGE_LAYOUT_GENERAL);
        _ = bad(!layout_ok, @src());
        // A view of a depth-stencil image shows one aspect when a descriptor reads it (VUID-VkDescriptorImageInfo-imageView-01976).
        const both = vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT;
        _ = bad(v.aspect & both == both, @src());
        set.written[slot] = .{ .image = .{ .view = vi, .gen = genOf(ii.imageView, view_tag), .layout = ii.imageLayout, .descriptor_type = w.descriptorType } };
        seen.image_descriptor_writes += 1;
    }

    pub fn vkCreateComputePipelines(_: vc.VkDevice, _: vc.VkPipelineCache, count: u32, infos: [*c]const vc.VkComputePipelineCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkPipeline) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        if (bad(count != 1, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const info = infos[0];
        const i = freeSlot(&pipelines) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const li = (@intFromPtr(info.layout) - pipe_layout_tag) / 8;
        const mi = (@intFromPtr(info.stage.module) - shader_tag) / 8;
        _ = bad(!pipe_layouts[li].used or !shaders[mi].used or info.stage.stage != vc.VK_SHADER_STAGE_COMPUTE_BIT or info.stage.pName == null, @src());
        pipelines[i] = .{ .used = true, .layout = li, .shader_bindings = shaders[mi].bindings };
        seen.last_entry_name = @splat(0);
        const name = std.mem.span(info.stage.pName);
        @memcpy(seen.last_entry_name[0..@min(name.len, 31)], name[0..@min(name.len, 31)]);
        out[0] = mkHandle(vc.VkPipeline, .pipeline, pipeline_tag, i);
        seen.live_pipelines += 1;
        seen.pipeline_creates += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyPipeline(_: vc.VkDevice, pipeline: vc.VkPipeline, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = slotOf(pipeline, pipeline_tag);
        std.debug.assert(pipelines[i].used);
        if (pipelines[i].inflight > executed_through and !dead) violate(@src());
        pipelines[i] = .{};
        retire(.pipeline, i);
        seen.live_pipelines -= 1;
    }

    pub fn vkCmdBindPipeline(cmd: vc.VkCommandBuffer, point: vc.VkPipelineBindPoint, pipeline: vc.VkPipeline) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording or (point != vc.VK_PIPELINE_BIND_POINT_COMPUTE and point != vc.VK_PIPELINE_BIND_POINT_GRAPHICS)) violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .bind_pipeline = .{ .pipeline = slot.pipeline(pipeline), .point = point } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdBindDescriptorSets(cmd: vc.VkCommandBuffer, point: vc.VkPipelineBindPoint, layout: vc.VkPipelineLayout, first: u32, count: u32, list: [*c]const vc.VkDescriptorSet, dynamic_count: u32, _: [*c]const u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (bad(slot.state != .recording or (point != vc.VK_PIPELINE_BIND_POINT_COMPUTE and point != vc.VK_PIPELINE_BIND_POINT_GRAPHICS) or dynamic_count != 0 or count > 8, @src())) return;
        const li = (@intFromPtr(layout) - pipe_layout_tag) / 8;
        _ = bad(!pipe_layouts[li].used or first + count > pipe_layouts[li].count, @src());
        var op: @FieldType(Op, "bind_sets") = .{ .first = first, .count = @intCast(count), .sets = undefined };
        for (list[0..count], op.sets[0..count]) |h, *o| o.* = slot.set(h);
        slot.ops.append(std.heap.page_allocator, .{ .bind_sets = op }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdDispatch(cmd: vc.VkCommandBuffer, x: u32, y: u32, z: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .dispatch = .{ x, y, z } }) catch @panic("fake: out of memory");
    }

    // ------------------------------------------------------------ graphics pipelines and draws

    pub fn vkCreateGraphicsPipelines(_: vc.VkDevice, _: vc.VkPipelineCache, count: u32, infos: [*c]const vc.VkGraphicsPipelineCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkPipeline) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        if (bad(count != 1, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const info = infos[0];
        const i = freeSlot(&pipelines) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const li = (@intFromPtr(info.layout) - pipe_layout_tag) / 8;
        _ = bad(!pipe_layouts[li].used or info.renderPass != null, @src());
        var g: GraphicsRecord = .{ .stage_count = info.stageCount };

        // Stages: a vertex shader, then maybe a fragment shader, each from a live module with an entry point.
        if (bad(info.stageCount < 1 or info.stageCount > 2, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        var stage_bindings: BindingBits = .{};
        for (info.pStages[0..info.stageCount], 0..) |st, n| {
            const want: u32 = if (n == 0) vc.VK_SHADER_STAGE_VERTEX_BIT else vc.VK_SHADER_STAGE_FRAGMENT_BIT;
            const mi = (@intFromPtr(st.module) - shader_tag) / 8;
            stage_bindings.declared.setUnion(shaders[mi].bindings.declared);
            stage_bindings.writable.setUnion(shaders[mi].bindings.writable);
            _ = bad(st.stage != want or !shaders[mi].used or st.pName == null, @src());
            if (n == 0 and st.pName != null) {
                seen.last_entry_name = @splat(0);
                const name = std.mem.span(st.pName);
                @memcpy(seen.last_entry_name[0..@min(name.len, 31)], name[0..@min(name.len, 31)]);
            }
        }
        g.fragment = info.stageCount == 2;

        // The formats the pass will have, from the dynamic rendering info.
        var rendering: ?*const vc.VkPipelineRenderingCreateInfo = null;
        var node: ?*const vc.VkBaseInStructure = @ptrCast(@alignCast(info.pNext));
        while (node) |n| : (node = n.pNext) {
            if (n.sType == vc.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO) rendering = @ptrCast(@alignCast(n));
        }
        if (bad(rendering == null, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const r = rendering.?;
        if (bad(r.colorAttachmentCount > 8, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        // A depth or stencil format is one the fake has that plane of, and a combined format is named for both aspects.
        g.depth_format = r.depthAttachmentFormat;
        g.stencil_format = r.stencilAttachmentFormat;
        if (bad((r.depthAttachmentFormat != 0 and plane(r.depthAttachmentFormat, vc.VK_IMAGE_ASPECT_DEPTH_BIT) == null) or (r.stencilAttachmentFormat != 0 and plane(r.stencilAttachmentFormat, vc.VK_IMAGE_ASPECT_STENCIL_BIT) == null), @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        _ = bad(r.depthAttachmentFormat != 0 and r.stencilAttachmentFormat != 0 and r.depthAttachmentFormat != r.stencilAttachmentFormat, @src());
        g.color_count = r.colorAttachmentCount;
        for (r.pColorAttachmentFormats[0..r.colorAttachmentCount], g.color_formats[0..r.colorAttachmentCount]) |f, *o| o.* = f;

        // Fixed-function state: what the port always gives.
        if (bad(info.pVertexInputState == null or info.pInputAssemblyState == null or info.pViewportState == null or info.pRasterizationState == null or info.pMultisampleState == null or info.pDynamicState == null, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const vi = info.pVertexInputState.*;
        _ = bad(vi.vertexBindingDescriptionCount > g.bindings.len or vi.vertexAttributeDescriptionCount > g.attributes.len, @src());
        g.binding_count = @min(vi.vertexBindingDescriptionCount, g.bindings.len);
        g.attribute_count = @min(vi.vertexAttributeDescriptionCount, g.attributes.len);
        var fake_pipeline: FakePipeline = .{ .used = true, .layout = li, .graphics = true, .color_count = @intCast(r.colorAttachmentCount), .color_formats = g.color_formats, .depth_format = r.depthAttachmentFormat, .stencil_format = r.stencilAttachmentFormat, .shader_bindings = stage_bindings };
        for (vi.pVertexBindingDescriptions[0..g.binding_count], g.bindings[0..g.binding_count]) |b, *o| {
            _ = bad(b.binding >= 16 or fake_pipeline.bindings[b.binding & 15].described or b.stride > 2048, @src());
            fake_pipeline.bindings[b.binding & 15].described = true;
            o.* = b;
        }
        for (vi.pVertexAttributeDescriptions[0..g.attribute_count], g.attributes[0..g.attribute_count], 0..) |a, *o, n| {
            _ = bad(a.binding >= 16 or !fake_pipeline.bindings[a.binding & 15].described or a.format == 0, @src());
            for (g.attributes[0..n]) |earlier| _ = bad(earlier.location == a.location, @src());
            fake_pipeline.bindings[a.binding & 15].attributes += 1;
            o.* = a;
        }
        const ia = info.pInputAssemblyState.*;
        g.topology = ia.topology;
        g.restart = ia.primitiveRestartEnable != 0;
        const vp = info.pViewportState.*;
        _ = bad(vp.viewportCount != 1 or vp.scissorCount != 1, @src());
        const rs = info.pRasterizationState.*;
        _ = bad(rs.polygonMode != vc.VK_POLYGON_MODE_FILL or rs.lineWidth != 1 or rs.depthClampEnable != 0 or rs.rasterizerDiscardEnable != 0, @src());
        g.cull_mode = rs.cullMode;
        g.front_face = rs.frontFace;
        g.bias_enable = rs.depthBiasEnable != 0;
        g.bias_constant = rs.depthBiasConstantFactor;
        g.bias_clamp = rs.depthBiasClamp;
        g.bias_slope = rs.depthBiasSlopeFactor;
        _ = bad(rs.depthBiasClamp != 0 and seen.core_features.depthBiasClamp == 0, @src()); // a clamp needs the feature
        const ms = info.pMultisampleState.*;
        _ = bad((ms.rasterizationSamples != vc.VK_SAMPLE_COUNT_1_BIT and ms.rasterizationSamples != vc.VK_SAMPLE_COUNT_4_BIT) or ms.sampleShadingEnable != 0 or (ms.alphaToCoverageEnable != 0 and ms.rasterizationSamples == vc.VK_SAMPLE_COUNT_1_BIT), @src());
        g.samples = ms.rasterizationSamples;
        g.alpha_to_coverage = ms.alphaToCoverageEnable != 0;
        fake_pipeline.samples = @intCast(ms.rasterizationSamples);
        g.sample_mask = if (ms.pSampleMask) |m| m[0] else 0xFFFF_FFFF;
        // The depth-stencil state is given when the pass has a depth or stencil attachment, and then only tests aspects it has.
        const has_ds_format = r.depthAttachmentFormat != 0 or r.stencilAttachmentFormat != 0;
        _ = bad(has_ds_format != (info.pDepthStencilState != null), @src());
        if (info.pDepthStencilState) |dsp| {
            const d = dsp.*;
            g.has_depth_state = true;
            g.depth_test = d.depthTestEnable != 0;
            g.depth_write = d.depthWriteEnable != 0;
            g.depth_compare = d.depthCompareOp;
            g.stencil_test = d.stencilTestEnable != 0;
            g.front = d.front;
            g.back = d.back;
            _ = bad((g.depth_test and r.depthAttachmentFormat == 0) or (g.depth_write and !g.depth_test) or (g.stencil_test and r.stencilAttachmentFormat == 0) or d.depthBoundsTestEnable != 0, @src());
            fake_pipeline.depth_write = g.depth_write;
            // Stencil is written when a test is on and a face has a mask and an operation that changes the value.
            for ([_]vc.VkStencilOpState{ d.front, d.back }) |f| {
                if (g.stencil_test and f.writeMask != 0 and (f.failOp != vc.VK_STENCIL_OP_KEEP or f.passOp != vc.VK_STENCIL_OP_KEEP or f.depthFailOp != vc.VK_STENCIL_OP_KEEP)) fake_pipeline.stencil_write = true;
            }
        }
        const dyn = info.pDynamicState.*;
        for (dyn.pDynamicStates[0..dyn.dynamicStateCount]) |d| {
            if (bad(d >= 32, @src())) continue;
            g.dynamic |= @as(u32, 1) << @intCast(d);
        }
        _ = bad(g.dynamic & (1 << vc.VK_DYNAMIC_STATE_VIEWPORT) == 0 or g.dynamic & (1 << vc.VK_DYNAMIC_STATE_SCISSOR) == 0, @src());
        _ = bad(g.stencil_test and g.dynamic & (1 << vc.VK_DYNAMIC_STATE_STENCIL_REFERENCE) == 0, @src()); // the port sets the reference while recording
        if (g.fragment) {
            if (bad(info.pColorBlendState == null, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            const cb = info.pColorBlendState.*;
            _ = bad(cb.attachmentCount != r.colorAttachmentCount, @src());
            const n = @min(cb.attachmentCount, g.blend.len);
            for (cb.pAttachments[0..n], g.blend[0..n]) |a, *o| o.* = a;
        }

        pipelines[i] = fake_pipeline;
        seen.last_graphics = g;
        out[0] = mkHandle(vc.VkPipeline, .pipeline, pipeline_tag, i);
        seen.live_pipelines += 1;
        seen.pipeline_creates += 1;
        seen.graphics_pipeline_creates += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateSampler(_: vc.VkDevice, info: [*c]const vc.VkSamplerCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkSampler) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&samplers) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const s = info.*;
        // Anisotropy only with the feature, a range of lods that is not empty, and a compare op only when comparing.
        _ = bad((s.anisotropyEnable != 0 and seen.core_features.samplerAnisotropy == 0) or s.minLod > s.maxLod or (s.anisotropyEnable != 0 and s.maxAnisotropy < 1), @src());
        samplers[i] = .{ .used = true };
        seen.last_sampler = s;
        seen.sampler_creates += 1;
        seen.live_samplers += 1;
        out.* = mkHandle(vc.VkSampler, .sampler, sampler_tag, i);
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroySampler(_: vc.VkDevice, sampler: vc.VkSampler, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = slotOf(sampler, sampler_tag);
        std.debug.assert(samplers[i].used);
        if (samplers[i].inflight > executed_through and !dead) violate(@src()); // destroyed while a submission still uses it
        samplers[i] = .{};
        retire(.sampler, i);
        seen.live_samplers -= 1;
    }

    pub fn vkCmdBindVertexBuffers(cmd: vc.VkCommandBuffer, first: u32, count: u32, buffers: [*c]const vc.VkBuffer, offsets: [*c]const vc.VkDeviceSize) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (bad(slot.state != .recording or first + count > 16, @src())) return;
        for (buffers[0..count], offsets[0..count], first..) |b, off, binding| {
            _ = bad(!bufs[bufferIndex(b)].used, @src());
            slot.ops.append(std.heap.page_allocator, .{ .bind_vertex = .{ .binding = @intCast(binding), .buffer = slot.buf(b), .offset = off } }) catch @panic("fake: out of memory");
        }
    }

    pub fn vkCmdBindIndexBuffer(cmd: vc.VkCommandBuffer, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, index_type: vc.VkIndexType) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        const size: u64 = if (index_type == vc.VK_INDEX_TYPE_UINT16) 2 else 4;
        _ = bad(offset % size != 0 or (index_type != vc.VK_INDEX_TYPE_UINT16 and index_type != vc.VK_INDEX_TYPE_UINT32), @src());
        slot.ops.append(std.heap.page_allocator, .{ .bind_index = .{ .buffer = slot.buf(buffer), .offset = offset, .index_type = index_type } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdSetViewport(cmd: vc.VkCommandBuffer, first: u32, count: u32, viewports: [*c]const vc.VkViewport) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (bad(slot.state != .recording or first != 0 or count != 1, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .set_viewport = viewports[0] }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdSetScissor(cmd: vc.VkCommandBuffer, first: u32, count: u32, rects: [*c]const vc.VkRect2D) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (bad(slot.state != .recording or first != 0 or count != 1, @src())) return;
        // Scissor offsets may not be negative here (the port checks the rectangle against the attachments).
        _ = bad(rects[0].offset.x < 0 or rects[0].offset.y < 0, @src());
        slot.ops.append(std.heap.page_allocator, .{ .set_scissor = rects[0] }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdSetStencilReference(cmd: vc.VkCommandBuffer, faces: vc.VkStencilFaceFlags, reference: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (bad(slot.state != .recording or faces != vc.VK_STENCIL_FACE_FRONT_AND_BACK, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .set_stencil_reference = reference }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdDraw(cmd: vc.VkCommandBuffer, vertices: u32, instances: u32, first_vertex: u32, first_instance: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .draw = .{ .indexed = false, .count = vertices, .instances = instances, .first = first_vertex, .base_vertex = 0, .first_instance = first_instance } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdDrawIndexed(cmd: vc.VkCommandBuffer, indices: u32, instances: u32, first_index: u32, base_vertex: i32, first_instance: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .draw = .{ .indexed = true, .count = indices, .instances = instances, .first = first_index, .base_vertex = base_vertex, .first_instance = first_instance } }) catch @panic("fake: out of memory");
    }

    // ------------------------------------------------------------ query pools

    pub fn vkCreateQueryPool(_: vc.VkDevice, info: [*c]const vc.VkQueryPoolCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkQueryPool) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&query_pools) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const q = info.*;
        // Only timestamp pools exist, they have queries, and the device must be able to write timestamps.
        _ = bad(q.queryType != vc.VK_QUERY_TYPE_TIMESTAMP or q.queryCount == 0 or q.queryCount > max_queries or q.pipelineStatistics != 0 or !timestampsSupported(), @src());
        query_pools[i] = .{ .used = true, .count = @min(q.queryCount, max_queries) };
        seen.query_pool_creates += 1;
        seen.live_query_pools += 1;
        seen.last_query_pool_type = q.queryType;
        seen.last_query_pool_count = q.queryCount;
        out.* = mkHandle(vc.VkQueryPool, .query_pool, query_pool_tag, i);
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyQueryPool(_: vc.VkDevice, pool: vc.VkQueryPool, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = queryPoolIndex(pool);
        std.debug.assert(query_pools[i].used);
        _ = bad(query_pools[i].inflight > executed_through and !dead, @src()); // destroyed while a submission still uses it
        query_pools[i] = .{};
        retire(.query_pool, i);
        seen.live_query_pools -= 1;
    }

    pub fn vkCmdResetQueryPool(cmd: vc.VkCommandBuffer, pool: vc.VkQueryPool, first: u32, count: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const i = slot.queryPool(pool);
        // Vulkan allows no query reset inside a render pass instance.
        if (bad(slot.state != .recording or slot.rendering or !query_pools[i].used or count == 0 or first + count > query_pools[i].count, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .reset_queries = .{ .pool = i, .first = first, .count = count } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdWriteTimestamp2(cmd: vc.VkCommandBuffer, stage: vc.VkPipelineStageFlags2, pool: vc.VkQueryPool, query: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const i = slot.queryPool(pool);
        if (bad(slot.state != .recording or !query_pools[i].used or query >= query_pools[i].count or @popCount(stage) != 1 or !timestampsSupported(), @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .write_timestamp = .{ .pool = i, .query = query, .stage = stage } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdCopyQueryPoolResults(cmd: vc.VkCommandBuffer, pool: vc.VkQueryPool, first: u32, count: u32, dst: vc.VkBuffer, dst_offset: vc.VkDeviceSize, stride: vc.VkDeviceSize, flags: vc.VkQueryResultFlags) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const i = slot.queryPool(pool);
        if (bad(slot.state != .recording or !query_pools[i].used or count == 0 or first + count > query_pools[i].count, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .copy_queries = .{ .pool = i, .first = first, .count = count, .dst = slot.buf(dst), .dst_offset = dst_offset, .stride = stride, .flags = flags } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdBeginDebugUtilsLabelEXT(cmd: vc.VkCommandBuffer, label: [*c]const vc.VkDebugUtilsLabelEXT) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (bad(slot.state != .recording or label.*.pLabelName == null, @src())) return;
        seen.last_label = @splat(0);
        const name = std.mem.span(label.*.pLabelName);
        @memcpy(seen.last_label[0..@min(name.len, 31)], name[0..@min(name.len, 31)]);
        seen.labels_begun += 1;
        slot.ops.append(std.heap.page_allocator, .label_begin) catch @panic("fake: out of memory");
    }

    pub fn vkCmdEndDebugUtilsLabelEXT(cmd: vc.VkCommandBuffer) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) violate(@src());
        seen.labels_ended += 1;
        slot.ops.append(std.heap.page_allocator, .label_end) catch @panic("fake: out of memory");
    }

    // ------------------------------------------------------------ surfaces and swapchains

    pub fn vkCreateWin32SurfaceKHR(_: vc.VkInstance, info: *const vk.Win32SurfaceCreateInfo, _: ?*const vc.VkAllocationCallbacks, out: *vc.VkSurfaceKHR) callconv(.c) vc.VkResult {
        if (config.create_surface != vc.VK_SUCCESS) return config.create_surface;
        if (failNow()) return config.fail_result;
        out.* = makeSurface(@intFromPtr(info.hwnd)) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        seen.win32_surfaces += 1;
        seen.last_hinstance = @intFromPtr(info.hinstance);
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateAndroidSurfaceKHR(_: vc.VkInstance, info: *const vk.AndroidSurfaceCreateInfo, _: ?*const vc.VkAllocationCallbacks, out: *vc.VkSurfaceKHR) callconv(.c) vc.VkResult {
        if (config.create_surface != vc.VK_SUCCESS) return config.create_surface;
        if (failNow()) return config.fail_result;
        out.* = makeSurface(@intFromPtr(info.window)) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        seen.android_surfaces += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateXcbSurfaceKHR(_: vc.VkInstance, info: *const vk.XcbSurfaceCreateInfo, _: ?*const vc.VkAllocationCallbacks, out: *vc.VkSurfaceKHR) callconv(.c) vc.VkResult {
        if (config.create_surface != vc.VK_SUCCESS) return config.create_surface;
        if (failNow()) return config.fail_result;
        out.* = makeSurface(info.window) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        seen.xcb_surfaces += 1;
        seen.last_xcb_connection = @intFromPtr(info.connection);
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroySurfaceKHR(_: vc.VkInstance, surface: vc.VkSurfaceKHR, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const sf = &surfs[surfIndex(surface)];
        std.debug.assert(sf.used);
        if (sf.swapchains != 0) violate(@src()); // every swapchain made from it has to be gone
        sf.* = .{};
        seen.live_surfaces -= 1;
    }

    pub fn vkGetPhysicalDeviceSurfaceSupportKHR(_: vc.VkPhysicalDevice, _: u32, surface: vc.VkSurfaceKHR, out: [*c]vc.VkBool32) callconv(.c) vc.VkResult {
        if (!surfs[surfIndex(surface)].used) violate(@src());
        out.* = @intFromBool(config.surface.supported);
        return vc.VK_SUCCESS;
    }

    pub fn vkGetPhysicalDeviceSurfaceCapabilitiesKHR(_: vc.VkPhysicalDevice, surface: vc.VkSurfaceKHR, out: [*c]vc.VkSurfaceCapabilitiesKHR) callconv(.c) vc.VkResult {
        if (!surfs[surfIndex(surface)].used) violate(@src());
        const sf = config.surface;
        if (sf.lost) return vc.VK_ERROR_SURFACE_LOST_KHR;
        const current: vc.VkExtent2D = .{ .width = sf.extent[0], .height = sf.extent[1] };
        out.* = .{
            .minImageCount = sf.min_images,
            .maxImageCount = sf.max_images,
            .currentExtent = if (sf.extent_fixed) current else .{ .width = 0xFFFF_FFFF, .height = 0xFFFF_FFFF },
            .minImageExtent = if (sf.extent_fixed) current else .{ .width = sf.min_extent[0], .height = sf.min_extent[1] },
            .maxImageExtent = if (sf.extent_fixed) current else .{ .width = sf.max_extent[0], .height = sf.max_extent[1] },
            .maxImageArrayLayers = 1,
            .supportedTransforms = sf.transforms,
            .currentTransform = sf.current_transform,
            .supportedCompositeAlpha = sf.alpha,
            .supportedUsageFlags = sf.usage,
        };
        return vc.VK_SUCCESS;
    }

    pub fn vkGetPhysicalDeviceSurfaceFormatsKHR(_: vc.VkPhysicalDevice, _: vc.VkSurfaceKHR, count: [*c]u32, out: [*c]vc.VkSurfaceFormatKHR) callconv(.c) vc.VkResult {
        return twoCall(vc.VkSurfaceFormatKHR, config.surface.formats, count, out);
    }

    pub fn vkGetPhysicalDeviceSurfacePresentModesKHR(_: vc.VkPhysicalDevice, _: vc.VkSurfaceKHR, count: [*c]u32, out: [*c]vc.VkPresentModeKHR) callconv(.c) vc.VkResult {
        return twoCall(vc.VkPresentModeKHR, config.surface.modes, count, out);
    }

    pub fn vkCreateSwapchainKHR(_: vc.VkDevice, info: [*c]const vc.VkSwapchainCreateInfoKHR, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkSwapchainKHR) callconv(.c) vc.VkResult {
        if (config.create_swapchain != vc.VK_SUCCESS) return config.create_swapchain;
        if (failNow()) return config.fail_result;
        const ci = info.*;
        const sf_index = surfIndex(ci.surface);
        const sf = &surfs[sf_index];
        const cfg = config.surface;
        // What Vulkan requires of a swapchain's description.
        const format_ok = for (cfg.formats) |f| {
            if (f.format == ci.imageFormat and f.colorSpace == ci.imageColorSpace) break true;
        } else false;
        const mode_ok = std.mem.indexOfScalar(vc.VkPresentModeKHR, cfg.modes, ci.presentMode) != null;
        const width_ok = if (cfg.extent_fixed) ci.imageExtent.width == cfg.extent[0] else ci.imageExtent.width >= cfg.min_extent[0] and ci.imageExtent.width <= cfg.max_extent[0];
        const height_ok = if (cfg.extent_fixed) ci.imageExtent.height == cfg.extent[1] else ci.imageExtent.height >= cfg.min_extent[1] and ci.imageExtent.height <= cfg.max_extent[1];
        const broken = !sf.used or !format_ok or !mode_ok or !width_ok or !height_ok or ci.imageExtent.width == 0 or ci.imageExtent.height == 0 or
            ci.minImageCount < cfg.min_images or (cfg.max_images != 0 and ci.minImageCount > cfg.max_images) or
            ci.imageUsage & ~cfg.usage != 0 or ci.imageUsage == 0 or @popCount(ci.compositeAlpha) != 1 or ci.compositeAlpha & cfg.alpha == 0 or
            @popCount(ci.preTransform) != 1 or ci.preTransform & cfg.transforms == 0 or ci.imageArrayLayers != 1 or ci.imageSharingMode != vc.VK_SHARING_MODE_EXCLUSIVE;
        if (bad(broken, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        const old: ?usize = if (ci.oldSwapchain != null) swapIndex(ci.oldSwapchain) else null;
        // A window belongs to one live, unretired swapchain.
        if (sf.current) |cur| {
            if (old == null or old.? != cur) return vc.VK_ERROR_NATIVE_WINDOW_IN_USE_KHR;
        }
        const i = for (&swaps, 0..) |*sw, i| {
            if (!sw.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const n: u32 = @min(ci.minImageCount + config.extra_images, max_swap_images);
        var sw: Swap = .{ .used = true, .surface = sf_index, .n = n, .extent = .{ ci.imageExtent.width, ci.imageExtent.height } };
        for (sw.img[0..n]) |*img_slot| {
            const slot = firstFree(&imgs) orelse @panic("fake: out of image slots");
            const mem_slot = firstFree(&mems) orelse @panic("fake: out of memory slots");
            var im: Img = .{
                .used = true,
                .bound = true,
                .swap = true,
                .format = ci.imageFormat,
                .width = ci.imageExtent.width,
                .height = ci.imageExtent.height,
                .usage = ci.imageUsage,
            };
            im.bytes = imageBytesTotal(im);
            allocHazards(&im);
            mems[mem_slot] = .{ .used = true, .data = std.heap.page_allocator.alloc(u8, @intCast(im.bytes)) catch @panic("fake: out of memory") };
            @memset(mems[mem_slot].data, 0xAA);
            im.mem = mem_slot;
            imgs[slot] = im;
            img_slot.* = slot;
            seen.live_images += 1;
        }
        swaps[i] = sw;
        if (old) |o| swaps[o].retired = true;
        sf.current = i;
        sf.swapchains += 1;
        out.* = handle(vc.VkSwapchainKHR, swap_tag + i * 8);
        seen.live_swapchains += 1;
        seen.swapchain_creates += 1;
        seen.last_swapchain_images = ci.minImageCount;
        seen.last_swapchain_extent = .{ ci.imageExtent.width, ci.imageExtent.height };
        seen.last_swapchain_format = ci.imageFormat;
        seen.last_swapchain_usage = ci.imageUsage;
        seen.last_swapchain_mode = ci.presentMode;
        seen.last_swapchain_alpha = ci.compositeAlpha;
        seen.last_swapchain_transform = ci.preTransform;
        seen.last_swapchain_had_old = old != null;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroySwapchainKHR(_: vc.VkDevice, swapchain: vc.VkSwapchainKHR, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = swapIndex(swapchain);
        const sw = &swaps[i];
        std.debug.assert(sw.used);
        // Presentation may still be using the images unless the queue was waited on, and so may work that was submitted.
        if (sw.dirty_since_idle and !dead) violate(@src());
        for (sw.img[0..sw.n]) |slot| {
            if (imageBusy(imgs[slot])) violate(@src());
            for (views) |v| if (v.used and v.image == slot) violate(@src()); // views have to go first
            freeSwapImage(slot);
        }
        const sf = &surfs[sw.surface];
        if (sf.current == i) sf.current = null;
        sf.swapchains -= 1;
        sw.* = .{};
        seen.live_swapchains -= 1;
    }

    pub fn vkGetSwapchainImagesKHR(_: vc.VkDevice, swapchain: vc.VkSwapchainKHR, count: [*c]u32, out: [*c]vc.VkImage) callconv(.c) vc.VkResult {
        const sw = swaps[swapIndex(swapchain)];
        var list: [max_swap_images]vc.VkImage = undefined;
        for (sw.img[0..sw.n], list[0..sw.n]) |slot, *h| h.* = mkHandle(vc.VkImage, .image, image_tag, slot);
        return twoCall(vc.VkImage, list[0..sw.n], count, out);
    }

    pub fn vkAcquireNextImageKHR(_: vc.VkDevice, swapchain: vc.VkSwapchainKHR, timeout: u64, semaphore: vc.VkSemaphore, fence: vc.VkFence, index: [*c]u32) callconv(.c) vc.VkResult {
        if (config.on_acquire) |f| f();
        seen.acquires += 1;
        seen.acquire_timeout_ns = timeout;
        if (failNow()) return config.fail_result;
        const sw = &swaps[swapIndex(swapchain)];
        if (bad(!sw.used or fence != null or semaphore == null, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        const cfg = config.surface;
        if (config.acquire_result != vc.VK_SUCCESS and config.acquire_result != vc.VK_SUBOPTIMAL_KHR) return config.acquire_result;
        if (sw.retired) return vc.VK_ERROR_OUT_OF_DATE_KHR;
        if (cfg.lost) return vc.VK_ERROR_SURFACE_LOST_KHR;
        if (cfg.extent_fixed and cfg.resize_out_of_date and (sw.extent[0] != cfg.extent[0] or sw.extent[1] != cfg.extent[1])) return vc.VK_ERROR_OUT_OF_DATE_KHR;
        // A hidden or covered window never frees an image; neither does a full set of images in flight.
        const free_image: ?usize = if (cfg.occluded) null else for (sw.state[0..sw.n], 0..) |st, k| {
            if (st == .free) break k;
        } else null;
        const chosen = free_image orelse {
            seen.acquire_timeouts += 1;
            return if (timeout == 0) vc.VK_NOT_READY else vc.VK_TIMEOUT;
        };
        const sm = &sems[semIndex(semaphore)];
        // The semaphore has to be unsignalled and not waited on by work that has not run.
        if (bad(sm.timeline or sm.signaled or (!dead and sm.wait_serial > executed_through), @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        sm.signaled = true;
        sm.signal_serial = 0;
        sm.acquire_image = sw.img[chosen];
        sw.state[chosen] = .acquired;
        // An acquired image has undefined contents.
        const im = imgs[sw.img[chosen]];
        @memset(mems[im.mem].data, 0xAA);
        @memset(im.hz, .{});
        index.* = @intCast(chosen);
        seen.last_acquired_image = @intCast(chosen);
        return config.acquire_result;
    }

    pub fn vkQueuePresentKHR(_: vc.VkQueue, info: [*c]const vc.VkPresentInfoKHR) callconv(.c) vc.VkResult {
        if (config.on_present) |f| f();
        seen.presents += 1;
        if (failNow()) return config.fail_result;
        const pi = info.*;
        if (bad(pi.swapchainCount != 1 or pi.waitSemaphoreCount != 1, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        const sw_index = swapIndex(pi.pSwapchains[0]);
        const sw = &swaps[sw_index];
        const image = pi.pImageIndices[0];
        seen.last_present_image = image;
        const sm = &sems[semIndex(pi.pWaitSemaphores[0])];
        if (bad(sm.timeline or !sm.signaled, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        sm.signaled = false;
        if (bad(!sw.used or image >= sw.n or sw.state[image] != .acquired, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        const cfg = config.surface;
        const failed = (config.present_result != vc.VK_SUCCESS and config.present_result != vc.VK_SUBOPTIMAL_KHR);
        if (failed or cfg.lost or (cfg.extent_fixed and cfg.resize_out_of_date and (sw.extent[0] != cfg.extent[0] or sw.extent[1] != cfg.extent[1]))) {
            // Nothing is shown; the image goes back to the swapchain.
            sw.state[image] = .free;
            if (failed) return config.present_result;
            return if (cfg.lost) vc.VK_ERROR_SURFACE_LOST_KHR else vc.VK_ERROR_OUT_OF_DATE_KHR;
        }
        sw.dirty_since_idle = true;
        sw.state[image] = .queued;
        const pp: PendingPresent = .{ .swap = sw_index, .image = image, .serial = sm.signal_serial };
        if (pp.serial <= executed_through) {
            completePresent(pp);
        } else {
            const slot = for (&pending_presents) |*slot| {
                if (slot.* == null) break slot;
            } else @panic("fake: too many presents waiting for the GPU");
            slot.* = pp;
        }
        return config.present_result;
    }
};

// ---------------------------------------------------------------- semaphores, surfaces and swapchains

const sem_tag = 0x60_0000;
const surface_tag = 0x70_0000;
const swap_tag = 0x80_0000;
const max_swap_images = 8;

/// A semaphore. The timeline is the one the port numbers its submissions with. A binary one is signalled by an acquire or a
/// submission and consumed by one wait (a submission's or a present's); signalling it twice or waiting on it unsignalled is a
/// violation, and so is destroying it, or acquiring with it again, while work that uses it has not run.
const Sem = struct {
    used: bool = false,
    timeline: bool = false,
    signaled: bool = false,
    /// The serial of the submission that waits for it, or signals it (0: an acquire signalled it).
    wait_serial: u64 = 0,
    signal_serial: u64 = 0,
    /// The image an acquire signalled it for, until a submission waits on it.
    acquire_image: ?usize = null,
};

var sems: [64]Sem = @splat(.{});

fn semIndex(h: vc.VkSemaphore) usize {
    return (@intFromPtr(h) - sem_tag) / 8;
}

/// A submission with serial `serial` waits for the binary semaphore `h`.
fn waitBinary(h: vc.VkSemaphore, serial: u64, stage_mask: u64) void {
    const sm = &sems[semIndex(h)];
    if (sm.timeline or !sm.signaled) violate(@src());
    sm.signaled = false;
    sm.wait_serial = serial;
    // The image the wait releases stays the presentation engine's until a barrier chains to the wait's stages.
    if (sm.acquire_image) |image| imgs[image].wait_mask = stage_mask;
    sm.acquire_image = null;
}

/// Whether a barrier whose first scope is `src` is ordered after a semaphore wait at `mask`.
fn covers(src: u64, mask: u64) bool {
    return src & vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT != 0 or src & mask == mask;
}

/// A submission with serial `serial` signals the binary semaphore `h`.
fn signalBinary(h: vc.VkSemaphore, serial: u64) void {
    const sm = &sems[semIndex(h)];
    if (sm.timeline or sm.signaled or (!dead and sm.wait_serial > executed_through)) violate(@src());
    sm.signaled = true;
    sm.signal_serial = serial;
}

const Surf = struct {
    used: bool = false,
    window: usize = 0,
    /// The swapchain that is not retired, if any.
    current: ?usize = null,
    /// Swapchains made from it and not destroyed yet.
    swapchains: u32 = 0,
};

var surfs: [8]Surf = @splat(.{});

fn surfIndex(h: vc.VkSurfaceKHR) usize {
    return (@intFromPtr(h) - surface_tag) / 8;
}

fn makeSurface(window: usize) ?vc.VkSurfaceKHR {
    const i = for (&surfs, 0..) |*sf, i| {
        if (!sf.used) break i;
    } else return null;
    surfs[i] = .{ .used = true, .window = window };
    seen.live_surfaces += 1;
    seen.last_window = window;
    return handle(vc.VkSurfaceKHR, surface_tag + i * 8);
}

/// Where a swapchain image is: with the application, waiting for its picture to be shown, or being shown.
const SwapImage = enum { free, acquired, queued, displayed };

const Swap = struct {
    used: bool = false,
    surface: usize = 0,
    retired: bool = false,
    n: u32 = 0,
    extent: [2]u32 = .{ 0, 0 },
    img: [max_swap_images]usize = @splat(0),
    state: [max_swap_images]SwapImage = @splat(.free),
    /// A present has happened since the queue was last waited on: destroying the swapchain now could pull the images from under it.
    dirty_since_idle: bool = false,
};

var swaps: [4]Swap = @splat(.{});

fn swapIndex(h: vc.VkSwapchainKHR) usize {
    return (@intFromPtr(h) - swap_tag) / 8;
}

const PendingPresent = struct { swap: usize, image: u32, serial: u64 };

/// Presents whose work (the transition to PRESENT_SRC) has not executed yet.
var pending_presents: [8]?PendingPresent = @splat(null);

/// The index of the first unused entry of `list`.
fn firstFree(list: anytype) ?usize {
    return for (list, 0..) |*e, k| {
        if (!e.used) break k;
    } else null;
}

fn freeSwapImage(slot: usize) void {
    const im = &imgs[slot];
    std.heap.page_allocator.free(mems[im.mem].data);
    mems[im.mem] = .{};
    freeHazards(im);
    im.* = .{};
    retire(.image, slot);
    seen.live_images -= 1;
}

/// The picture of a present reaches the screen: the image has to be in PRESENT_SRC by then. The image shown before goes back to the
/// swapchain.
fn completePresent(pp: PendingPresent) void {
    const sw = &swaps[pp.swap];
    if (!sw.used) return;
    const slot = sw.img[pp.image];
    if (imgs[slot].layout != vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR) violate(@src());
    seen.presents_shown += 1;
    const data = mems[imgs[slot].mem].data;
    @memcpy(&seen.shown_pixels, data[0..seen.shown_pixels.len]);
    for (sw.state[0..sw.n]) |*st| {
        if (st.* == .displayed) st.* = .free;
    }
    sw.state[pp.image] = .displayed;
}

/// The slot of the fake image behind image `image` of the swapchain in slot `swapchain`, for `imageContents` and the like.
pub fn swapchainImage(swapchain: usize, image: usize) usize {
    return swaps[swapchain].img[image];
}

/// How many images the swapchain in slot `swapchain` has, and the state of image `image`: free, acquired, queued or displayed.
pub fn swapchainImageCount(swapchain: usize) usize {
    return swaps[swapchain].n;
}

/// The name of the state of a swapchain image (`free`, `acquired`, `queued` or `displayed`).
pub fn swapchainImageState(swapchain: usize, image: usize) []const u8 {
    return @tagName(swaps[swapchain].state[image]);
}

/// Whether the swapchain in slot `swapchain` is retired (replaced by a newer one but not destroyed yet).
pub fn swapchainRetired(swapchain: usize) bool {
    return swaps[swapchain].retired;
}

// ---------------------------------------------------------------- memory, buffers and commands

const memory_tag = 0x10_0000;
const buffer_tag = 0x20_0000;
const cmd_tag = 0x30_0000;

const Mem = struct {
    used: bool = false,
    mapped: bool = false,
    data: []u8 = &.{},
};

const Queued = struct { serial: u64, cmds: [2]usize = .{ 0, 0 }, n: u8 = 0 };

var queued: [64]Queued = undefined;
var queued_len: usize = 0;
/// The highest serial whose work has executed.
var executed_through: u64 = 0;
/// Set once the fake has reported `VK_ERROR_DEVICE_LOST`: the GPU is gone, so nothing is still using what the port frees.
var dead: bool = false;

/// Runs the submissions whose serial the timeline has reached, in order.
fn syncExecute() void {
    var i: usize = 0;
    while (i < queued_len) {
        if (queued[i].serial > config.counter_value) {
            i += 1;
            continue;
        }
        for (queued[i].cmds[0..queued[i].n]) |idx| {
            execute(&cmds[idx]);
            cmds[idx].inflight = false;
        }
        executed_through = @max(executed_through, queued[i].serial);
        queued_len -= 1;
        std.mem.copyForwards(Queued, queued[i..queued_len], queued[i + 1 .. queued_len + 1]);
    }
    for (&pending_presents) |*slot| {
        const pp = slot.* orelse continue;
        if (pp.serial > executed_through) continue;
        slot.* = null;
        completePresent(pp);
    }
}

/// The GPU finishes everything that was submitted, as `vkQueueWaitIdle` and `vkDeviceWaitIdle` wait for, presentation included.
fn drainQueue() void {
    for (queued[0..queued_len]) |q| config.counter_value = @max(config.counter_value, q.serial);
    syncExecute();
    for (&swaps) |*sw| sw.dirty_since_idle = false;
}

/// Whether a submission that has not executed yet uses the buffer (destroying it then is a violation, unless the GPU is gone).
fn busy(b: Buf) bool {
    return b.inflight > executed_through and !dead;
}

const Buf = struct {
    /// The serial of the last submission that uses it.
    inflight: u64 = 0,
    used: bool = false,
    bound: bool = false,
    size: u64 = 0,
    usage: u32 = 0,
    mem: usize = 0,
    offset: u64 = 0,
    /// The hazard records of the byte ranges used so far, see `touchBuffer`.
    segs: std.ArrayList(Seg) = .empty,
};

const ImgBar = struct { img: usize, old: vc.VkImageLayout, new: vc.VkImageLayout, aspect: u32, src_stage: u64, dst_stage: u64, src_access: u64, dst_access: u64, whole: bool, base_mip: u32, levels: u32, base_layer: u32, layers: u32 };
const MemBar = struct { src_stage: u64, src_access: u64, dst_stage: u64, dst_access: u64 };
const BufBar = struct { buf: usize, offset: u64, size: u64, scope: MemBar };

const Attachment = struct {
    view: usize,
    layout: vc.VkImageLayout,
    load: vc.VkAttachmentLoadOp,
    store: vc.VkAttachmentStoreOp,
    color: vc.VkClearColorValue,
    /// A depth or stencil attachment's clear value.
    ds: vc.VkClearDepthStencilValue = .{},
    /// Where a color attachment resolves to, how, and in which layout.
    resolve: ?usize = null,
    resolve_mode: vc.VkResolveModeFlagBits = 0,
    resolve_layout: vc.VkImageLayout = 0,
};

const Op = union(enum) {
    copy: struct { src: usize, dst: usize, src_offset: u64, dst_offset: u64, size: u64 },
    fill: struct { dst: usize, offset: u64, size: u64, value: u32 },
    barrier: struct { count: u32, first: vc.VkMemoryBarrier2, mems: [8]MemBar = undefined, images: [8]ImgBar = undefined, image_count: u8 = 0, bufs: [8]BufBar = undefined, buf_count: u8 = 0 },
    buffer_image: struct { to_image: bool, buf: usize, img: usize, layout: vc.VkImageLayout, region: vc.VkBufferImageCopy },
    image_image: struct { src: usize, dst: usize, src_layout: vc.VkImageLayout, dst_layout: vc.VkImageLayout, region: vc.VkImageCopy },
    clear_image: struct { img: usize, layout: vc.VkImageLayout, range: vc.VkImageSubresourceRange, color: vc.VkClearColorValue, depth_stencil: bool, ds: vc.VkClearDepthStencilValue },
    begin_rendering: struct { att: [8]Attachment = undefined, count: u8 = 0, width: u32, height: u32, depth: ?Attachment = null, stencil: ?Attachment = null },
    end_rendering,
    bind_pipeline: struct { pipeline: usize, point: vc.VkPipelineBindPoint },
    set_viewport: vc.VkViewport,
    set_scissor: vc.VkRect2D,
    set_stencil_reference: u32,
    bind_vertex: struct { binding: u32, buffer: usize, offset: u64 },
    bind_index: struct { buffer: usize, offset: u64, index_type: vc.VkIndexType },
    draw: struct { indexed: bool, count: u32, instances: u32, first: u32, base_vertex: i32, first_instance: u32 },
    label_begin,
    label_end,
    bind_sets: struct { first: u32, count: u8, sets: [8]usize },
    dispatch: [3]u32,
    reset_queries: struct { pool: usize, first: u32, count: u32 },
    write_timestamp: struct { pool: usize, query: u32, stage: u64 },
    copy_queries: struct { pool: usize, first: u32, count: u32, dst: usize, dst_offset: u64, stride: u64, flags: u32 },
};

const image_tag = 0x40_0000;
const shader_tag = 0x90_0000;
const set_layout_tag = 0xA0_0000;
const pipe_layout_tag = 0xB0_0000;
const desc_pool_tag = 0xC0_0000;
const set_tag = 0xD0_0000;
const pipeline_tag = 0xE0_0000;
const sampler_tag = 0xF0_0000;

/// A shader's bindings, one bit per (set, binding) below 8 and 16: which the module declares, and which of those it may write
/// (a storage binding without the `NonWritable` decoration).
const BindingBits = struct {
    declared: std.bit_set.IntegerBitSet(128) = .empty,
    writable: std.bit_set.IntegerBitSet(128) = .empty,

    /// Whether a shader with these bits may write the storage binding `binding` of group `set`: unless it says otherwise, it may.
    fn mayWrite(self: BindingBits, set: usize, binding: u32) bool {
        if (set >= 8 or binding >= 16) return true;
        const bit = set * 16 + binding;
        return !self.declared.isSet(bit) or self.writable.isSet(bit);
    }
};

const Shader = struct { used: bool = false, bindings: BindingBits = .{} };

/// Reads which bindings the SPIR-V in `words` declares and whether they are `NonWritable` (decorations only: ids that carry both a
/// `DescriptorSet` and a `Binding`). Anything that does not parse as SPIR-V gives no bindings.
fn scanBindings(words: []const u32) BindingBits {
    const Dec = struct { id: u32, set: ?u32 = null, binding: ?u32 = null, read_only: bool = false };
    var found: [128]Dec = undefined;
    var n: usize = 0;
    var out: BindingBits = .{};
    if (words.len < 5 or words[0] != 0x07230203) return out;
    var at: usize = 5;
    while (at < words.len) {
        const op = words[at] & 0xFFFF;
        const len = words[at] >> 16;
        if (len == 0 or at + len > words.len) break;
        defer at += len;
        if (op != 71 or len < 3) continue; // OpDecorate
        const target = words[at + 1];
        const d = for (found[0..n]) |*f| {
            if (f.id == target) break f;
        } else if (n < found.len) blk: {
            found[n] = .{ .id = target };
            n += 1;
            break :blk &found[n - 1];
        } else continue;
        switch (words[at + 2]) {
            33 => d.binding = if (len >= 4) words[at + 3] else null,
            34 => d.set = if (len >= 4) words[at + 3] else null,
            24 => d.read_only = true, // NonWritable
            else => {},
        }
    }
    for (found[0..n]) |d| {
        const set = d.set orelse continue;
        const binding = d.binding orelse continue;
        if (set >= 8 or binding >= 16) continue;
        out.declared.set(set * 16 + binding);
        if (!d.read_only) out.writable.set(set * 16 + binding);
    }
    return out;
}
const SetBinding = struct { binding: u32 = 0, descriptor_type: vc.VkDescriptorType = 0, stages: u32 = 0 };
const SetLayout = struct { used: bool = false, count: u8 = 0, bindings: [16]SetBinding = @splat(.{}) };
const PipeLayout = struct { used: bool = false, count: u8 = 0, sets: [8]usize = @splat(0) };
const DescPool = struct {
    used: bool = false,
    frees: bool = false,
    max_sets: u32 = 0,
    live_sets: u32 = 0,
    sizes: [16]u32 = @splat(0),
    used_sizes: [16]u32 = @splat(0),
};
/// What a descriptor of a set holds once written.
const Written = union(enum) {
    buffer: struct { buffer: usize, gen: u32, offset: u64, range: u64 },
    /// A sampled or storage image: the view (a slot of `views`), the layout the descriptor says it is in, and the descriptor type.
    image: struct { view: usize, gen: u32, layout: vc.VkImageLayout, descriptor_type: vc.VkDescriptorType },
    sampler: struct { slot: usize, gen: u32 },
};
const DescSet = struct { used: bool = false, pool: usize = 0, layout: usize = 0, inflight: u64 = 0, written: [16]?Written = @splat(null) };
const VertexBinding = struct { described: bool = false, attributes: u32 = 0 };
const FakePipeline = struct {
    used: bool = false,
    layout: usize = 0,
    inflight: u64 = 0,
    graphics: bool = false,
    color_count: u8 = 0,
    color_formats: [8]vc.VkFormat = @splat(0),
    bindings: [16]VertexBinding = @splat(.{}),
    /// The depth and stencil formats of its rendering info, its sample count, and whether it writes either aspect.
    depth_format: vc.VkFormat = 0,
    stencil_format: vc.VkFormat = 0,
    samples: u8 = 1,
    depth_write: bool = false,
    stencil_write: bool = false,
    /// The bindings of its shaders.
    shader_bindings: BindingBits = .{},
};

var shaders: [64]Shader = @splat(.{});
var set_layouts: [64]SetLayout = @splat(.{});
var pipe_layouts: [64]PipeLayout = @splat(.{});
var desc_pools: [16]DescPool = @splat(.{});
var sets: [256]DescSet = @splat(.{});
var pipelines: [64]FakePipeline = @splat(.{});
const FakeSampler = struct { used: bool = false, inflight: u64 = 0 };
var samplers: [64]FakeSampler = @splat(.{});

/// The first unused slot of `list`.
fn freeSlot(list: anytype) ?usize {
    for (list, 0..) |*item, i| {
        if (!item.used) return i;
    }
    return null;
}

/// The slot of the descriptor set `h`, which the descriptor accessors take.
pub fn setSlot(h: vc.VkDescriptorSet) usize {
    return slotOf(h, set_tag);
}

/// A sampled or storage image descriptor of a set: the slot of the view it names, the slot of the image behind it, the layout the
/// descriptor says it is in and its descriptor type.
pub const ImageDescriptor = struct { view: usize, image: usize, layout: vc.VkImageLayout, descriptor_type: vc.VkDescriptorType };

/// The image descriptor at `binding` of descriptor set slot `set`, or null when it holds none.
pub fn descriptorImage(set: usize, binding: u32) ?ImageDescriptor {
    const l = set_layouts[sets[set].layout];
    for (l.bindings[0..l.count], 0..) |b, n| {
        if (b.binding != binding) continue;
        const w = sets[set].written[n] orelse return null;
        if (w != .image) return null;
        return .{ .view = w.image.view, .image = views[w.image.view].image, .layout = w.image.layout, .descriptor_type = w.image.descriptor_type };
    }
    return null;
}

/// The slot of the sampler at `binding` of descriptor set slot `set`, or null when it holds none.
pub fn descriptorSampler(set: usize, binding: u32) ?usize {
    const l = set_layouts[sets[set].layout];
    for (l.bindings[0..l.count], 0..) |b, n| {
        if (b.binding != binding) continue;
        const w = sets[set].written[n] orelse return null;
        return if (w == .sampler) w.sampler.slot else null;
    }
    return null;
}

/// The bytes the buffer bound at `binding` of descriptor set slot `set` covers, or null.
pub fn descriptorBytes(set: usize, binding: u32) ?[]u8 {
    const l = set_layouts[sets[set].layout];
    for (l.bindings[0..l.count], 0..) |b, n| {
        if (b.binding != binding) continue;
        const w = sets[set].written[n] orelse return null;
        if (w != .buffer) return null;
        return bufferBytes(w.buffer.buffer, w.buffer.offset, w.buffer.range);
    }
    return null;
}

const max_queries = 4096;
const query_pool_tag = 0x60_0000;

const QueryState = enum(u8) { undefined, reset, available };
const QueryPool = struct {
    used: bool = false,
    count: u32 = 0,
    /// The serial of the last submission that uses it.
    inflight: u64 = 0,
    state: [max_queries]QueryState = @splat(.undefined),
    value: [max_queries]u64 = @splat(0),
};

var query_pools: [8]QueryPool = @splat(.{});
/// The fake GPU's clock: advances by `Config.timestamp_step` for each timestamp written.
var ts_clock: u64 = 0;

fn queryPoolIndex(p: vc.VkQueryPool) usize {
    return slotOf(p, query_pool_tag);
}

/// Whether the device the fake plays can write timestamps: the limit says so and its queue family has valid bits.
fn timestampsSupported() bool {
    const d = config.devices[0].desc;
    return d.limits.timestampComputeAndGraphics != 0 and d.timestamp_valid_bits != 0;
}

fn execResetQueries(q: anytype) void {
    const pool = &query_pools[q.pool];
    for (pool.state[q.first..][0..q.count]) |*st| st.* = .reset;
    seen.query_resets += 1;
}

fn execWriteTimestamp(q: anytype) void {
    const pool = &query_pools[q.pool];
    // A query is written once after a reset: an unreset or already written one is undefined in Vulkan.
    if (bad(pool.state[q.query] != .reset, @src())) return;
    ts_clock += config.timestamp_step;
    const bits = config.devices[0].desc.timestamp_valid_bits;
    pool.value[q.query] = if (bits >= 64) ts_clock else ts_clock & ((@as(u64, 1) << @intCast(bits)) - 1);
    pool.state[q.query] = .available;
    if (seen.timestamp_writes < seen.timestamp_log.len) seen.timestamp_log[seen.timestamp_writes] = .{ .pool = q.pool, .query = q.query, .stage = q.stage };
    seen.timestamp_writes += 1;
}

fn execCopyQueries(q: anytype) void {
    const want = vc.VK_QUERY_RESULT_64_BIT | vc.VK_QUERY_RESULT_WAIT_BIT;
    const pool = &query_pools[q.pool];
    // Results are 64-bit and the copy waits (the port never reads availability); everything is 8-byte aligned; the buffer takes
    // transfer writes; a query that was never written would make a waiting copy hang, so it is a violation here.
    const broken = q.flags != want or q.stride % 8 != 0 or q.stride < 8 or q.dst_offset % 8 != 0 or
        bufs[q.dst].usage & vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT == 0;
    if (bad(broken, @src())) return;
    const dst = bufferBytes(q.dst, q.dst_offset, (@as(u64, q.count) - 1) * q.stride + 8) orelse return violate(@src());
    touchBuffer(q.dst, q.dst_offset, q.dst_offset + (@as(u64, q.count) - 1) * q.stride + 8, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    for (0..q.count) |n| {
        if (bad(pool.state[q.first + n] != .available, @src())) return;
        std.mem.writeInt(u64, dst[n * @as(usize, @intCast(q.stride)) ..][0..8], pool.value[q.first + n], .little);
    }
    seen.query_copies += 1;
    seen.last_copy_stride = q.stride;
    seen.last_copy_flags = q.flags;
    seen.last_copy_dst_offset = q.dst_offset;
    seen.last_copy_queries = q.count;
}

/// The value the fake's pool in `slot` holds for `query`, or null while that query has not been written.
pub fn queryValue(slot: usize, query: u32) ?u64 {
    const pool = query_pools[slot];
    return if (pool.used and query < pool.count and pool.state[query] == .available) pool.value[query] else null;
}

const view_tag = 0x50_0000;

const Img = struct {
    used: bool = false,
    bound: bool = false,
    mem: usize = 0,
    offset: u64 = 0,
    format: vc.VkFormat = 0,
    width: u32 = 0,
    height: u32 = 0,
    depth: u32 = 1,
    mips: u32 = 1,
    layers: u32 = 1,
    samples: u32 = 1,
    usage: u32 = 0,
    three_d: bool = false,
    /// Owned by a swapchain: no memory of its own to bind, and it goes back to UNDEFINED contents each time it is acquired.
    swap: bool = false,
    /// After a submission waited on this swapchain image's acquire semaphore: the stages of the wait. Until a barrier whose first
    /// scope covers them, any use of the image may overlap the presentation engine's.
    wait_mask: u64 = 0,
    bytes: u64 = 0,
    /// The layout after the work that has executed.
    layout: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED,
    inflight: u64 = 0,
    /// The hazard record of each subresource (mip, layer, depth-or-stencil plane), see `touch`.
    hz: []Hz = &.{},
    /// The generation of the slot, see `gens`.
    gen: u32 = 0,
};

// ---------------------------------------------------------------- the hazard model
//
// Every image subresource and every byte range of a buffer has a `Hz`: its last write, the barriers' second scopes that made that
// write available and visible, and the reads since, with the stages they are ordered before. A use is a (stage, access) pair:
// - A read, or a write, after a write needs a barrier whose first scope covers the write's stage and access (or one chained to
//   such a barrier through its stages) and whose second scope covers the use's stage and access (read-after-write, write-after-write).
// - A write after reads needs an execution dependency only: a barrier whose first scope covers each read's stage and whose second
//   scope covers the write's stage (write-after-read). An access mask does not matter for it.
// - A layout transition is a write in the barrier's own second scope; it needs the same dependencies on what came before, and
//   what follows it must be inside that scope.
// A barrier names the resources it covers: a memory barrier all of them, an image barrier the subresources of its range, a buffer
// barrier its byte range. Barriers of one call do not chain with each other. Queue submission order gives no dependency of its own.

/// A synchronisation scope: pipeline stages (`VkPipelineStageFlags2`) and the accesses made in them (`VkAccessFlags2`).
const Scope = struct { stage: u64 = 0, access: u64 = 0 };

/// A barrier's two scopes, expanded: the first with the stages logically before it, the second with the stages logically after.
const BarScope = struct { src_stage: u64, src_access: u64, dst_stage: u64, dst_access: u64 };

/// A read since the last write, and the stages that a barrier has since ordered after it (directly or through a chain).
const ReadRec = struct { stage: u64, ordered: u64 = 0 };

/// How many scopes may make one write visible, and how many distinct stages may read it, before the fake merges them.
const max_vis = 4;
const max_reads = 12;

/// The hazard record of one subresource or byte range.
const Hz = struct {
    /// The last write, `access == 0` when there is none.
    w: Scope = .{},
    /// The second scopes of the barriers that made `w` available. A use of the resource is visible when one covers it.
    vis: [max_vis]Scope = @splat(.{}),
    vis_n: u8 = 0,
    /// The reads since `w`, one per stage.
    reads: [max_reads]ReadRec = undefined,
    read_n: u8 = 0,
};

const all_stages: u64 = ~@as(u64, 0);

const stg = struct {
    const draw_indirect = vc.VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT;
    const index_input = vc.VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT;
    const vertex_input = vc.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT;
    const vertex_shader = vc.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT | vc.VK_PIPELINE_STAGE_2_PRE_RASTERIZATION_SHADERS_BIT;
    const early_tests = vc.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT;
    const fragment_shader = vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
    const late_tests = vc.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT;
    const color_output = vc.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT;
    const compute_shader = vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
    const copy = vc.VK_PIPELINE_STAGE_2_COPY_BIT;
    const clear = vc.VK_PIPELINE_STAGE_2_CLEAR_BIT;
    const resolve = vc.VK_PIPELINE_STAGE_2_RESOLVE_BIT;
    const blit = vc.VK_PIPELINE_STAGE_2_BLIT_BIT;
    const all_transfer = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT;
};

/// The graphics pipeline's stages in the order Vulkan runs them.
const graphics_order = [_]u64{ stg.draw_indirect, stg.index_input, stg.vertex_input, stg.vertex_shader, stg.early_tests, stg.fragment_shader, stg.late_tests, stg.color_output };

/// The stages a mask names, with the groups it stands for expanded (all commands, all graphics, all transfer).
fn expandGroups(mask: u64) u64 {
    var m = mask;
    if (m & vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT != 0) return all_stages;
    if (m & vc.VK_PIPELINE_STAGE_2_ALL_GRAPHICS_BIT != 0) for (graphics_order) |g| {
        m |= g;
    };
    if (m & stg.all_transfer != 0) m |= stg.copy | stg.clear | stg.resolve | stg.blit;
    if (m & vc.VK_PIPELINE_STAGE_2_PRE_RASTERIZATION_SHADERS_BIT != 0) m |= stg.vertex_shader;
    return m;
}

/// The stages of a first scope: the ones named and those logically earlier in their pipeline.
fn stagesBefore(mask: u64) u64 {
    const m = expandGroups(mask);
    if (m == all_stages) return m;
    var out = m;
    for (graphics_order, 0..) |g, k| {
        if (m & g == 0) continue;
        for (graphics_order[0..k]) |earlier| out |= earlier;
    }
    if (m & stg.compute_shader != 0) out |= stg.draw_indirect;
    return out;
}

/// The stages of a second scope: the ones named and those logically later in their pipeline.
fn stagesAfter(mask: u64) u64 {
    const m = expandGroups(mask);
    if (m == all_stages) return m;
    var out = m;
    for (graphics_order, 0..) |g, k| {
        if (m & g == 0) continue;
        for (graphics_order[k + 1 ..]) |later| out |= later;
    }
    if (m & stg.draw_indirect != 0) out |= stg.compute_shader;
    return out;
}

/// The accesses that write memory, and the ones that read it.
const write_accesses: u64 = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT | vc.VK_ACCESS_2_SHADER_WRITE_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT |
    vc.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT | vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT | vc.VK_ACCESS_2_HOST_WRITE_BIT | vc.VK_ACCESS_2_MEMORY_WRITE_BIT;
const read_accesses: u64 = vc.VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT | vc.VK_ACCESS_2_INDEX_READ_BIT | vc.VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT |
    vc.VK_ACCESS_2_UNIFORM_READ_BIT | vc.VK_ACCESS_2_INPUT_ATTACHMENT_READ_BIT | vc.VK_ACCESS_2_SHADER_READ_BIT | vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT |
    vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT | vc.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT | vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT |
    vc.VK_ACCESS_2_TRANSFER_READ_BIT | vc.VK_ACCESS_2_HOST_READ_BIT | vc.VK_ACCESS_2_MEMORY_READ_BIT;

/// The accesses a mask names, with the groups it stands for expanded (memory read and write, shader read and write).
fn expandAccess(mask: u64) u64 {
    var m = mask;
    if (m & vc.VK_ACCESS_2_MEMORY_WRITE_BIT != 0) m |= write_accesses;
    if (m & vc.VK_ACCESS_2_MEMORY_READ_BIT != 0) m |= read_accesses;
    if (m & vc.VK_ACCESS_2_SHADER_READ_BIT != 0) m |= vc.VK_ACCESS_2_UNIFORM_READ_BIT | vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT;
    if (m & vc.VK_ACCESS_2_SHADER_WRITE_BIT != 0) m |= vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT;
    return m;
}

/// The two scopes of a barrier, expanded.
fn barScope(src_stage: u64, src_access: u64, dst_stage: u64, dst_access: u64) BarScope {
    return .{ .src_stage = stagesBefore(src_stage), .src_access = expandAccess(src_access), .dst_stage = stagesAfter(dst_stage), .dst_access = expandAccess(dst_access) };
}

/// Whether the barrier's first scope covers the last write of `hz`, directly or through the second scope of an earlier barrier that
/// made it available (a chain: an execution dependency from that barrier's stages is all it takes).
fn coversWrite(hz: *const Hz, b: BarScope) bool {
    if (hz.w.access == 0) return true;
    if (hz.w.stage & ~b.src_stage == 0 and hz.w.access & ~b.src_access == 0) return true;
    for (hz.vis[0..hz.vis_n]) |v| if (v.stage & b.src_stage != 0) return true;
    return false;
}

/// Adds a scope to what made the write visible, dropping the ones it covers; past `max_vis` it widens the last one.
fn addVisible(hz: *Hz, s: Scope) void {
    var k: usize = 0;
    for (hz.vis[0..hz.vis_n]) |v| {
        if (s.stage & ~v.stage == 0 and s.access & ~v.access == 0) return; // already there
        if (v.stage & ~s.stage == 0 and v.access & ~s.access == 0) continue; // the new one covers it
        hz.vis[k] = v;
        k += 1;
    }
    hz.vis_n = @intCast(k);
    if (hz.vis_n == max_vis) {
        hz.vis[max_vis - 1].stage |= s.stage;
        hz.vis[max_vis - 1].access |= s.access;
        return;
    }
    hz.vis[hz.vis_n] = s;
    hz.vis_n += 1;
}

/// Applies the barrier `b` to `hz`, judged against `before` (the state at the start of the barrier call).
fn applyBarrier(hz: *Hz, before: *const Hz, b: BarScope) void {
    if (before.w.access != 0 and coversWrite(before, b)) addVisible(hz, .{ .stage = b.dst_stage, .access = b.dst_access });
    for (before.reads[0..before.read_n], hz.reads[0..before.read_n]) |r, *out| {
        if (b.src_stage & (r.stage | r.ordered) != 0) out.ordered |= b.dst_stage;
    }
}

/// Applies the barriers of one call that cover `hz`.
fn applyBarriers(hz: *Hz, list: []const BarScope) void {
    const before = hz.*;
    for (list) |b| applyBarrier(hz, &before, b);
}

/// Records a use `u` of `hz` and says whether it is a hazard: a use that no barrier made the last write visible to, or a write that
/// some earlier read is not ordered before.
fn useHz(hz: *Hz, u: Scope) bool {
    var hazard = false;
    if (hz.w.access != 0) {
        hazard = true;
        for (hz.vis[0..hz.vis_n]) |v| {
            if (u.stage & ~v.stage == 0 and u.access & ~v.access == 0) hazard = false;
        }
    }
    if (u.access & write_accesses != 0) {
        for (hz.reads[0..hz.read_n]) |r| {
            if (u.stage & ~r.ordered != 0) hazard = true;
        }
        // Only the write accesses are made available by a barrier; a storage use that also reads does not ask for more.
        hz.* = .{ .w = .{ .stage = u.stage, .access = u.access & write_accesses } };
        return hazard;
    }
    // A read: one record a stage; a later read in the same stage starts unordered again.
    var found = false;
    for (hz.reads[0..hz.read_n]) |*r| {
        if (r.stage == u.stage) {
            r.ordered = 0;
            found = true;
        }
    }
    if (!found) {
        if (hz.read_n == max_reads) @panic("fake: a resource read from more stages than the hazard model holds");
        hz.reads[hz.read_n] = .{ .stage = u.stage };
        hz.read_n += 1;
    }
    return hazard;
}

/// Applies a layout transition by the barrier `b` to `hz`. The transition is a write that has to wait for what came before (unless
/// the old layout is UNDEFINED, which discards it): a hazard when `b` does not cover the last write or a read. What follows it has
/// to be inside the second scope.
fn transitionHz(hz: *Hz, b: BarScope, dst_stage: u64, from_undefined: bool) bool {
    var hazard = false;
    if (!from_undefined) {
        hazard = !coversWrite(hz, b);
        for (hz.reads[0..hz.read_n]) |r| {
            if (b.src_stage & (r.stage | r.ordered) == 0) hazard = true;
        }
    }
    hz.* = .{ .w = .{ .stage = dst_stage, .access = vc.VK_ACCESS_2_MEMORY_WRITE_BIT } };
    addVisible(hz, .{ .stage = b.dst_stage, .access = b.dst_access });
    return hazard;
}

/// A byte range of a buffer and its hazard record.
const Seg = struct { lo: u64, hi: u64, hz: Hz = .{} };

/// Splits the segments of `list` so that none crosses `at`.
fn splitAt(list: *std.ArrayList(Seg), at: u64) void {
    for (list.items) |*s| {
        if (s.lo < at and at < s.hi) {
            const tail: Seg = .{ .lo = at, .hi = s.hi, .hz = s.hz };
            s.hi = at;
            list.append(std.heap.page_allocator, tail) catch @panic("fake: out of memory");
            return;
        }
    }
}

/// Makes `list` cover `[lo, hi)` with segments that stay inside it.
fn coverRange(list: *std.ArrayList(Seg), lo: u64, hi: u64) void {
    splitAt(list, lo);
    splitAt(list, hi);
    var pos = lo;
    while (pos < hi) {
        var next = hi;
        var inside = false;
        for (list.items) |s| {
            if (s.lo <= pos and pos < s.hi) {
                pos = s.hi;
                inside = true;
                break;
            }
            if (s.lo > pos) next = @min(next, s.lo);
        }
        if (inside) continue;
        list.append(std.heap.page_allocator, .{ .lo = pos, .hi = next }) catch @panic("fake: out of memory");
        pos = next;
    }
}

/// A use of bytes `[lo, hi)` of buffer `i`: a hazard if the last write to any of them is not yet visible to it.
fn touchBuffer(i: usize, lo: u64, hi: u64, u: Scope) void {
    if (hi <= lo) return;
    const list = &bufs[i].segs;
    coverRange(list, lo, hi);
    var hazard = false;
    for (list.items) |*s| {
        if (s.lo >= lo and s.hi <= hi) hazard = useHz(&s.hz, u) or hazard;
    }
    if (hazard) violate(@src());
}

/// What an image barrier of the last test did, for tests to read: `seen.image_barrier_log[i % log_len]` for the `i`th.
pub const BarrierRecord = struct { image: usize, old: vc.VkImageLayout, new: vc.VkImageLayout, src_stage: u64, src_access: u64, dst_stage: u64, dst_access: u64 };

/// How many image barriers the log keeps.
pub const log_len = 64;

var barrier_log: [log_len]BarrierRecord = undefined;

fn logBarrier(ib: ImgBar) void {
    barrier_log[seen.image_barriers % log_len] = .{ .image = ib.img, .old = ib.old, .new = ib.new, .src_stage = ib.src_stage, .src_access = ib.src_access, .dst_stage = ib.dst_stage, .dst_access = ib.dst_access };
}

/// The `i`th image barrier executed since `reset` (the last `log_len` are kept).
pub fn imageBarrier(i: usize) BarrierRecord {
    return barrier_log[i % log_len];
}

/// The Vulkan aspects of a format: its planes if it has any, else color.
fn formatAspects(f: vc.VkFormat) u32 {
    var mask: u32 = 0;
    for (planes) |p| mask |= if (p.f == f) p.aspect else 0;
    return if (mask == 0) vc.VK_IMAGE_ASPECT_COLOR_BIT else mask;
}

/// Checks and records a use `u` of the subresources `mips` levels from `mip` and `layers` layers from `layer`, in the aspects of
/// `aspect_mask`, of image `i`: a hazard if the last write to one of them is not yet visible to it, or `u` is a write that earlier
/// reads are not ordered before. Disjoint subresources never conflict (clearing two layers back to back needs no barrier between).
fn touch(i: usize, mip: u32, mips: u32, layer: u32, layers: u32, aspect_mask: u32, u: Scope) void {
    const im = &imgs[i];
    if (im.wait_mask != 0) violate(@src()); // used before a barrier chained to the acquire wait
    if (mip + mips > im.mips or layer + layers > im.layers) return; // out of range: the caller counts that
    var hazard = false;
    const planes_hit = [2]bool{ aspect_mask & ~@as(u32, vc.VK_IMAGE_ASPECT_STENCIL_BIT) != 0, aspect_mask & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0 };
    var m = mip;
    while (m < mip + mips) : (m += 1) {
        var l = layer;
        while (l < layer + layers) : (l += 1) {
            for (planes_hit, 0..) |hit, p| {
                if (hit) hazard = useHz(&im.hz[subresourceBit(im.*, m, l, p)], u) or hazard;
            }
        }
    }
    if (hazard) violate(@src());
}

/// The index of plane `p` (0: color or depth, 1: stencil) of mip `m`, layer `l` in `Img.hz`.
fn subresourceBit(im: Img, m: u32, l: u32, p: usize) usize {
    return (@as(usize, m) * im.layers + l) * 2 + p;
}

/// Gives a new image its hazard records.
fn allocHazards(im: *Img) void {
    im.hz = std.heap.page_allocator.alloc(Hz, @as(usize, im.mips) * im.layers * 2) catch @panic("fake: out of memory");
    @memset(im.hz, .{});
}

/// Frees the hazard records of an image.
fn freeHazards(im: *Img) void {
    std.heap.page_allocator.free(im.hz);
    im.hz = &.{};
}

const View = struct {
    used: bool = false,
    image: usize = 0,
    format: vc.VkFormat = 0,
    base_mip: u32 = 0,
    mips: u32 = 0,
    base_layer: u32 = 0,
    layers: u32 = 0,
    aspect: u32 = 0,
    inflight: u64 = 0,
};

var imgs: [64]Img = @splat(.{});
var views: [64]View = @splat(.{});

const TexelSize = struct { f: vc.VkFormat, bytes: u32 };

const texel_sizes = [_]TexelSize{
    .{ .f = vc.VK_FORMAT_R8_UNORM, .bytes = 1 },
    .{ .f = vc.VK_FORMAT_R8_SNORM, .bytes = 1 },
    .{ .f = vc.VK_FORMAT_R8_UINT, .bytes = 1 },
    .{ .f = vc.VK_FORMAT_R8_SINT, .bytes = 1 },
    .{ .f = vc.VK_FORMAT_S8_UINT, .bytes = 1 },
    .{ .f = vc.VK_FORMAT_R16_UINT, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R16_SFLOAT, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R8G8_UNORM, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_D16_UNORM, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R32_SFLOAT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R32_UINT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R32_SINT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R16G16_SFLOAT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R8G8B8A8_UNORM, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R8G8B8A8_SRGB, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R8G8B8A8_UINT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_B8G8R8A8_UNORM, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_B8G8R8A8_SRGB, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_X8_D24_UNORM_PACK32, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_D32_SFLOAT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_D24_UNORM_S8_UINT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R32G32_SFLOAT, .bytes = 8 },
    .{ .f = vc.VK_FORMAT_R16G16B16A16_SFLOAT, .bytes = 8 },
    .{ .f = vc.VK_FORMAT_D32_SFLOAT_S8_UINT, .bytes = 8 },
    .{ .f = vc.VK_FORMAT_R32G32B32A32_SFLOAT, .bytes = 16 },
    // the formats texture-formats-tier1 and tier2 add
    .{ .f = vc.VK_FORMAT_R16_UNORM, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R16_SNORM, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R16_SINT, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R8G8_SNORM, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R8G8_UINT, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R8G8_SINT, .bytes = 2 },
    .{ .f = vc.VK_FORMAT_R16G16_UNORM, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R16G16_SNORM, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R16G16_UINT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R16G16_SINT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R8G8B8A8_SNORM, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R8G8B8A8_SINT, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_A2B10G10R10_UINT_PACK32, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_B10G11R11_UFLOAT_PACK32, .bytes = 4 },
    .{ .f = vc.VK_FORMAT_R16G16B16A16_UNORM, .bytes = 8 },
    .{ .f = vc.VK_FORMAT_R16G16B16A16_SNORM, .bytes = 8 },
    .{ .f = vc.VK_FORMAT_R16G16B16A16_UINT, .bytes = 8 },
    .{ .f = vc.VK_FORMAT_R16G16B16A16_SINT, .bytes = 8 },
    .{ .f = vc.VK_FORMAT_R32G32B32A32_UINT, .bytes = 16 },
    .{ .f = vc.VK_FORMAT_R32G32B32A32_SINT, .bytes = 16 },
};

/// Bytes per texel of the fake's image storage. A depth-stencil texel holds its planes side by side (see `plane`). A format the
/// fake does not model counts as a violation and gets four bytes.
fn texelBytes(f: vc.VkFormat) u32 {
    var found: ?u32 = null;
    for (texel_sizes) |e| found = if (e.f == f) e.bytes else found;
    return found orelse blk: {
        violate(@src());
        break :blk 4;
    };
}

const Plane = struct { f: vc.VkFormat, aspect: u32, off: u32, size: u32 };
const PlaneRange = struct { off: u32, size: u32 };

/// The depth and stencil planes of the depth-stencil formats.
const planes = [_]Plane{
    .{ .f = vc.VK_FORMAT_D16_UNORM, .aspect = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .off = 0, .size = 2 },
    .{ .f = vc.VK_FORMAT_X8_D24_UNORM_PACK32, .aspect = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .off = 0, .size = 4 },
    .{ .f = vc.VK_FORMAT_D32_SFLOAT, .aspect = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .off = 0, .size = 4 },
    .{ .f = vc.VK_FORMAT_S8_UINT, .aspect = vc.VK_IMAGE_ASPECT_STENCIL_BIT, .off = 0, .size = 1 },
    .{ .f = vc.VK_FORMAT_D24_UNORM_S8_UINT, .aspect = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .off = 0, .size = 3 },
    .{ .f = vc.VK_FORMAT_D24_UNORM_S8_UINT, .aspect = vc.VK_IMAGE_ASPECT_STENCIL_BIT, .off = 3, .size = 1 },
    .{ .f = vc.VK_FORMAT_D32_SFLOAT_S8_UINT, .aspect = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .off = 0, .size = 4 },
    .{ .f = vc.VK_FORMAT_D32_SFLOAT_S8_UINT, .aspect = vc.VK_IMAGE_ASPECT_STENCIL_BIT, .off = 4, .size = 1 },
};

/// Where the bytes of `aspect` (one Vulkan aspect bit) live in a texel of format `f`, and how many; null if the format lacks it.
fn plane(f: vc.VkFormat, aspect: u32) ?PlaneRange {
    var found: ?PlaneRange = if (aspect == vc.VK_IMAGE_ASPECT_COLOR_BIT) .{ .off = 0, .size = texelBytes(f) } else null;
    for (planes) |p| found = if (p.f == f and p.aspect == aspect) .{ .off = p.off, .size = p.size } else found;
    return found;
}

fn mipDim(v: u32, mip: u32) u32 {
    return @max(1, v >> @intCast(mip));
}

fn subresourceBytes(im: Img, mip: u32) u64 {
    return @as(u64, mipDim(im.width, mip)) * mipDim(im.height, mip) * (if (im.three_d) mipDim(im.depth, mip) else 1) * im.samples * texelBytes(im.format);
}

fn imageBytesTotal(im: Img) u64 {
    var total: u64 = 0;
    for (0..im.mips) |m| total += subresourceBytes(im, @intCast(m)) * im.layers;
    return total;
}

fn subresourceOffset(im: Img, mip: u32, layer: u32) u64 {
    var off: u64 = 0;
    for (0..mip) |m| off += subresourceBytes(im, @intCast(m)) * im.layers;
    return off + subresourceBytes(im, mip) * layer;
}

fn imageIndex(i: vc.VkImage) usize {
    return slotOf(i, image_tag);
}

fn viewIndex(v: vc.VkImageView) usize {
    return slotOf(v, view_tag);
}

fn imageBusy(im: Img) bool {
    return im.inflight > executed_through and !dead;
}

/// The bytes of mip `mip`, array layer `layer` of image `i` (all depth slices of a 3D mip), or null if the image is not bound.
fn subresourceBytesOf(i: usize, mip: u32, layer: u32) ?[]u8 {
    const im = imgs[i];
    if (!im.used or !im.bound or mip >= im.mips or layer >= im.layers) return null;
    return mems[im.mem].data[@intCast(im.offset + subresourceOffset(im, mip, layer))..][0..@intCast(subresourceBytes(im, mip))];
}

/// The whole contents of the image in slot `index` as the GPU would see them (mip-major, then layer), or null if the slot is free
/// or unbound.
pub fn imageContents(index: usize) ?[]u8 {
    const im = imgs[index];
    if (!im.used or !im.bound) return null;
    return mems[im.mem].data[@intCast(im.offset)..][0..@intCast(im.bytes)];
}

/// The bytes of one mip of one array layer of the image in slot `index`.
pub fn imageSubresource(index: usize, mip: u32, layer: u32) ?[]u8 {
    return subresourceBytesOf(index, mip, layer);
}

/// The layout the image in slot `index` has after the work executed so far.
pub fn imageLayout(index: usize) vc.VkImageLayout {
    return imgs[index].layout;
}

/// Whether the slot holds a live image.
pub fn imageLive(index: usize) bool {
    return imgs[index].used;
}

/// Width, height and depth of the image in slot `index`.
pub fn imageSize(index: usize) [3]u32 {
    const im = imgs[index];
    return .{ im.width, im.height, im.depth };
}

/// The attachments of the render pass being executed.
var pass_open: [8]Attachment = undefined;
var pass_count: u8 = 0;
/// Whether a pass is open (a depth-only pass has no color attachments), its depth and stencil attachments and its sample count.
var pass_active = false;
var pass_depth: ?Attachment = null;
var pass_stencil: ?Attachment = null;
var pass_samples: u32 = 0;

/// Command pools created so far (the pool handle is its index), reset with the fake.
var pool_count: usize = 0;

/// The kinds of object a command names by handle. A handle carries the generation its slot had when the object was made, and
/// destroying the object bumps the slot's generation (`gens`), so a recorded command that names an object that is gone, whose slot
/// something else may have taken, is caught when it executes (`Cmd.refs`).
const Kind = enum { buffer, image, view, set, pipeline, sampler, query_pool };

/// The current generation of every slot of each kind, kept across a destroy and cleared by `reset`.
var gens: [std.enums.values(Kind).len][256]u32 = @splat(@splat(0));

/// The handle of slot `i` of `kind`: `tag` and the slot's index, and its generation above bit 32.
fn mkHandle(comptime T: type, kind: Kind, tag: usize, i: usize) T {
    return handle(T, tag + i * 8 + (@as(usize, gens[@backingInt(kind)][i]) << 32));
}

/// The slot a handle of `tag` names.
fn slotOf(h: anytype, tag: usize) usize {
    return ((@intFromPtr(h) - tag) & 0xFFFF_FFFF) / 8;
}

/// The generation a handle of `tag` carries.
fn genOf(h: anytype, tag: usize) u32 {
    return @intCast((@intFromPtr(h) - tag) >> 32);
}

/// Retires slot `i` of `kind`: handles made before this are stale.
fn retire(kind: Kind, i: usize) void {
    gens[@backingInt(kind)][i] +%= 1;
}

/// An object a recorded command names, and the generation of its handle.
const Ref = struct { kind: Kind, slot: u32, gen: u32 };

const Cmd = struct {
    inflight: bool = false,
    used: bool = false,
    pool: usize = 0,
    state: enum { initial, recording, executable } = .initial,
    /// Whether recording is inside a render pass instance (between `vkCmdBeginRendering` and `vkCmdEndRendering`).
    rendering: bool = false,
    ops: std.ArrayList(Op) = .empty,
    /// Every object the recorded commands name by handle.
    refs: std.ArrayList(Ref) = .empty,

    /// Notes that this command buffer names the object `h` of `kind` and returns its slot.
    fn ref(self: *Cmd, kind: Kind, tag: usize, h: anytype) usize {
        const i = slotOf(h, tag);
        self.refs.append(std.heap.page_allocator, .{ .kind = kind, .slot = @intCast(i), .gen = genOf(h, tag) }) catch @panic("fake: out of memory");
        return i;
    }

    fn buf(self: *Cmd, h: vc.VkBuffer) usize {
        return self.ref(.buffer, buffer_tag, h);
    }

    fn img(self: *Cmd, h: vc.VkImage) usize {
        return self.ref(.image, image_tag, h);
    }

    fn view(self: *Cmd, h: vc.VkImageView) usize {
        return self.ref(.view, view_tag, h);
    }

    fn set(self: *Cmd, h: vc.VkDescriptorSet) usize {
        return self.ref(.set, set_tag, h);
    }

    fn pipeline(self: *Cmd, h: vc.VkPipeline) usize {
        return self.ref(.pipeline, pipeline_tag, h);
    }

    fn queryPool(self: *Cmd, h: vc.VkQueryPool) usize {
        return self.ref(.query_pool, query_pool_tag, h);
    }

    /// Whether an object this command names has been destroyed since it was recorded.
    fn stale(self: *const Cmd) bool {
        for (self.refs.items) |r| if (gens[@backingInt(r.kind)][r.slot] != r.gen) return true;
        return false;
    }
};

var mems: [64]Mem = @splat(.{});
var bufs: [256]Buf = @splat(.{});
var cmds: [64]Cmd = @splat(.{});

fn memoryIndex(m: vc.VkDeviceMemory) usize {
    return (@intFromPtr(m) - memory_tag) / 8;
}

fn bufferIndex(b: vc.VkBuffer) usize {
    return slotOf(b, buffer_tag);
}

fn cmdIndex(cmd: vc.VkCommandBuffer) usize {
    return (@intFromPtr(cmd) - cmd_tag) / 8;
}

/// Counts a fallible call and says whether to fail it.
fn failNow() bool {
    const n = seen.counted_calls;
    seen.counted_calls += 1;
    if (config.fail_at) |k| {
        if (k == n) {
            seen.failed_a_call = true;
            if (config.fail_result == vc.VK_ERROR_DEVICE_LOST) dead = true;
            return true;
        }
    }
    return false;
}

fn checkRange(r: vc.VkMappedMemoryRange) void {
    const m = mems[memoryIndex(r.memory)];
    const size = if (r.size == vc.VK_WHOLE_SIZE) 0 else r.size;
    if (!m.mapped or r.offset + size > m.data.len) violate(@src());
}

fn bufferBytes(i: usize, offset: u64, size: u64) ?[]u8 {
    const b = bufs[i];
    if (!b.used or !b.bound or offset + size > b.size) return null;
    return mems[b.mem].data[@intCast(b.offset + offset)..][0..@intCast(size)];
}

/// What a command buffer has bound so far as it executes.
const Run = struct {
    pipeline: ?usize = null,
    /// The bind point the pipeline was bound at.
    point: vc.VkPipelineBindPoint = 0,
    sets: [8]?usize = @splat(null),
    viewport: ?vc.VkViewport = null,
    scissor: ?vc.VkRect2D = null,
    stencil_reference: u32 = 0,
    vertex: [16]?struct { buffer: usize, offset: u64 } = @splat(null),
    index: ?struct { buffer: usize, offset: u64, index_type: vc.VkIndexType } = null,
    /// Debug labels open.
    labels: u32 = 0,
    /// The first memory barrier recorded since the last dispatch.
    barrier: ?vc.VkMemoryBarrier2 = null,
};

/// The pipeline stages (one mask) that shader stages `stages` (`VkShaderStageFlags`) run in.
fn pipelineStages(stages: u32) u64 {
    var m: u64 = 0;
    if (stages & vc.VK_SHADER_STAGE_VERTEX_BIT != 0) m |= vc.VK_PIPELINE_STAGE_2_VERTEX_SHADER_BIT;
    if (stages & vc.VK_SHADER_STAGE_FRAGMENT_BIT != 0) m |= vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
    if (stages & vc.VK_SHADER_STAGE_COMPUTE_BIT != 0) m |= vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
    return m;
}

/// Whether every group of `layout` has a bound set of an identical layout, all of whose bindings were written, and the objects they
/// name are the ones that were written. Counts a violation and says no otherwise. The bindings visible to `shader_stages` are
/// then used as the shader of pipeline `p` uses them: a uniform buffer is read, a storage buffer or image is read and, unless the
/// shader says it is `NonWritable`, written, a sampled image is sampled.
fn setsBound(run: *const Run, layout: PipeLayout, p: *const FakePipeline, shader_stages: u32) bool {
    for (layout.sets[0..layout.count], 0..) |want, i| {
        if (bad(run.sets[i] == null, @src())) return false;
        const si = run.sets[i].?;
        const have = set_layouts[sets[si].layout];
        const need = set_layouts[want];
        if (bad(have.count != need.count, @src())) return false;
        for (have.bindings[0..have.count], need.bindings[0..need.count]) |a, b| {
            if (bad(a.binding != b.binding or a.descriptor_type != b.descriptor_type or a.stages != b.stages, @src())) return false;
        }
        for (sets[si].written[0..have.count], have.bindings[0..have.count]) |w, bind| {
            if (bad(w == null, @src())) return false; // a binding the shader may read was never written
            const stages = pipelineStages(bind.stages & shader_stages);
            const writes = bind.descriptor_type != vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER and bind.descriptor_type != vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE and p.shader_bindings.mayWrite(i, bind.binding);
            switch (w.?) {
                .buffer => |d| {
                    if (bad(gens[@backingInt(Kind.buffer)][d.buffer] != d.gen or !bufs[d.buffer].used or !bufs[d.buffer].bound, @src())) return false;
                    if (stages == 0) continue;
                    const access: u64 = if (bind.descriptor_type == vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER) vc.VK_ACCESS_2_UNIFORM_READ_BIT else vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT |
                        (if (writes) vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT else 0);
                    touchBuffer(d.buffer, d.offset, d.offset + d.range, .{ .stage = stages, .access = access });
                },
                .sampler => |sm| if (bad(gens[@backingInt(Kind.sampler)][sm.slot] != sm.gen or !samplers[sm.slot].used, @src())) return false,
                .image => |d| {
                    const v = views[d.view];
                    if (bad(gens[@backingInt(Kind.view)][d.view] != d.gen or !v.used or !imgs[v.image].used or !imgs[v.image].bound, @src())) return false;
                    // The descriptor was written with the layout the image is to be in when the shader reads it.
                    if (bad(imgs[v.image].layout != d.layout, @src())) return false;
                    seen.image_descriptor_reads += 1;
                    if (stages == 0) continue;
                    const access: u64 = if (bind.descriptor_type == vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE) vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT else vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT |
                        (if (writes) vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT else 0);
                    touch(v.image, v.base_mip, v.mips, v.base_layer, v.layers, v.aspect, .{ .stage = stages, .access = access });
                },
            }
        }
    }
    return true;
}

fn execDispatch(run: *Run, count: [3]u32) void {
    defer run.barrier = null;
    if (bad(pass_active, @src())) return; // a dispatch is outside a render pass
    const pl = run.pipeline orelse return violate(@src());
    if (bad(pipelines[pl].graphics, @src())) return;
    if (!setsBound(run, pipe_layouts[pipelines[pl].layout], &pipelines[pl], vc.VK_SHADER_STAGE_COMPUTE_BIT)) return;
    if (seen.dispatches < seen.dispatch_log.len) {
        const b = run.barrier;
        seen.dispatch_log[seen.dispatches] = .{
            .count = count,
            .barrier = b != null,
            .src_stage = if (b) |x| x.srcStageMask else 0,
            .src_access = if (b) |x| x.srcAccessMask else 0,
            .dst_stage = if (b) |x| x.dstStageMask else 0,
            .dst_access = if (b) |x| x.dstAccessMask else 0,
        };
    }
    seen.dispatches += 1;
    if (config.on_dispatch) |hook| hook(&.{ .count = count, .pipeline = pl, .sets = run.sets });
}

/// Runs a draw: it needs an open pass whose attachments are the formats the pipeline was made for, the pipeline's sets, a buffer
/// at every vertex binding it reads, the dynamic state set, and for an indexed draw an index buffer.
fn execDraw(run: *Run, d: @FieldType(Op, "draw")) void {
    if (bad(!pass_active, @src())) return; // outside a render pass
    const pl = run.pipeline orelse return violate(@src());
    const p = pipelines[pl];
    if (bad(!p.graphics or run.point != vc.VK_PIPELINE_BIND_POINT_GRAPHICS, @src())) return;
    if (bad(p.color_count != pass_count, @src())) return;
    for (pass_open[0..pass_count], p.color_formats[0..pass_count]) |a, f| {
        if (bad(imgs[views[a.view].image].format != f, @src())) return;
    }
    // The depth and stencil formats and the sample count are the pass's, and a pass that holds an aspect read-only (its store op
    // is NONE) is not written to.
    const pass_depth_format = if (pass_depth) |a| imgs[views[a.view].image].format else 0;
    const pass_stencil_format = if (pass_stencil) |a| imgs[views[a.view].image].format else 0;
    if (bad(p.depth_format != pass_depth_format or p.stencil_format != pass_stencil_format or p.samples != pass_samples, @src())) return;
    if (bad((pass_depth != null and pass_depth.?.store == vc.VK_ATTACHMENT_STORE_OP_NONE and p.depth_write) or (pass_stencil != null and pass_stencil.?.store == vc.VK_ATTACHMENT_STORE_OP_NONE and p.stencil_write), @src())) return;
    if (!setsBound(run, pipe_layouts[p.layout], &p, vc.VK_SHADER_STAGE_VERTEX_BIT | vc.VK_SHADER_STAGE_FRAGMENT_BIT)) return;
    const viewport = run.viewport orelse return violate(@src());
    const scissor = run.scissor orelse return violate(@src());
    for (p.bindings, 0..) |binding, i| {
        if (!binding.described or binding.attributes == 0) continue;
        const v = run.vertex[i] orelse return violate(@src());
        if (bad(!bufs[v.buffer].used or !bufs[v.buffer].bound or bufs[v.buffer].usage & vc.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT == 0, @src())) return;
        touchBuffer(v.buffer, v.offset, bufs[v.buffer].size, .{ .stage = stg.vertex_input, .access = vc.VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT });
    }
    if (d.indexed) {
        const ix = run.index orelse return violate(@src());
        if (bad(!bufs[ix.buffer].used or !bufs[ix.buffer].bound or bufs[ix.buffer].usage & vc.VK_BUFFER_USAGE_INDEX_BUFFER_BIT == 0, @src())) return;
        touchBuffer(ix.buffer, ix.offset, bufs[ix.buffer].size, .{ .stage = stg.index_input, .access = vc.VK_ACCESS_2_INDEX_READ_BIT });
    }
    var info: Draw = .{
        .indexed = d.indexed,
        .count = d.count,
        .instances = d.instances,
        .first = d.first,
        .base_vertex = d.base_vertex,
        .first_instance = d.first_instance,
        .pipeline = pl,
        .sets = run.sets,
        .viewport = viewport,
        .scissor = scissor,
        .stencil_reference = run.stencil_reference,
        .vertex = @splat(null),
        .index = if (run.index) |ix| .{ .buffer = ix.buffer, .offset = ix.offset, .index_type = ix.index_type } else null,
    };
    for (run.vertex, &info.vertex) |v, *out| out.* = if (v) |x| .{ .buffer = x.buffer, .offset = x.offset } else null;
    if (seen.draws < seen.draw_log.len) seen.draw_log[seen.draws] = info;
    seen.draws += 1;
    if (config.on_draw) |hook| hook(&info);
}

/// Executes one `vkCmdPipelineBarrier2`: every barrier is judged against the state before the call, covers the resources it names
/// (a memory barrier all of them), and an image barrier also moves the image's layout.
fn execBarrier(b: anytype) void {
    var global: [8]BarScope = undefined;
    for (b.mems[0..b.count], global[0..b.count]) |m, *out| out.* = barScope(m.src_stage, m.src_access, m.dst_stage, m.dst_access);
    const globals = global[0..b.count];
    // What the image barriers say about each image: its first scope has to cover a swapchain acquire's wait, its aspects are all
    // the image has, and the layout it leaves is the one the image is in.
    for (b.images[0..b.image_count]) |ib| {
        logBarrier(ib);
        seen.image_barriers += 1;
        const im = &imgs[ib.img];
        if (im.wait_mask != 0) {
            if (!covers(ib.src_stage, im.wait_mask)) violate(@src());
            im.wait_mask = 0;
        }
        // The barrier names every aspect the image has: a depth-stencil image needs both in one barrier.
        if (bad(ib.aspect != formatAspects(im.format), @src())) continue;
        // The old layout must be what the image is in (UNDEFINED discards the contents, which is allowed but the port
        // never does it for an image that has any).
        if (ib.old != im.layout and ib.old != vc.VK_IMAGE_LAYOUT_UNDEFINED) violate(@src());
        if (ib.old == vc.VK_IMAGE_LAYOUT_UNDEFINED and im.layout != vc.VK_IMAGE_LAYOUT_UNDEFINED and !im.swap) violate(@src());
        if (!ib.whole) violate(@src()); // the fake tracks one layout per image
        im.layout = ib.new;
    }
    // Images: each subresource takes the memory barriers and the image barriers of its image whose range holds it. A layout
    // transition replaces what the subresource held (see `transitionHz`).
    for (&imgs, 0..) |*im, k| {
        if (!im.used) continue;
        const mips_n: u32 = im.mips;
        const aspects = formatAspects(im.format);
        var hazard = false; // one violation for an image, however many subresources of it are in the wrong
        var m: u32 = 0;
        while (m < mips_n) : (m += 1) {
            var l: u32 = 0;
            while (l < im.layers) : (l += 1) {
                for (0..2) |p| {
                    // Plane 0 is the color or depth aspect, plane 1 the stencil one.
                    if (aspects & (if (p == 0) ~@as(u32, vc.VK_IMAGE_ASPECT_STENCIL_BIT) else vc.VK_IMAGE_ASPECT_STENCIL_BIT) == 0) continue;
                    var scopes: [16]BarScope = undefined;
                    var n: usize = 0;
                    for (globals) |g| {
                        scopes[n] = g;
                        n += 1;
                    }
                    var transition: ?BarScope = null;
                    var transition_stage: u64 = 0;
                    var from_undefined = false;
                    for (b.images[0..b.image_count]) |ib| {
                        if (ib.img != k or ib.aspect != formatAspects(im.format)) continue;
                        const lvl = if (ib.levels == vc.VK_REMAINING_MIP_LEVELS) im.mips - ib.base_mip else ib.levels;
                        const lay = if (ib.layers == vc.VK_REMAINING_ARRAY_LAYERS) im.layers - ib.base_layer else ib.layers;
                        if (m < ib.base_mip or m >= ib.base_mip + lvl or l < ib.base_layer or l >= ib.base_layer + lay) continue;
                        const sc = barScope(ib.src_stage, ib.src_access, ib.dst_stage, ib.dst_access);
                        if (ib.old != ib.new) {
                            transition = sc;
                            transition_stage = ib.dst_stage;
                            from_undefined = ib.old == vc.VK_IMAGE_LAYOUT_UNDEFINED;
                        } else {
                            scopes[n] = sc;
                            n += 1;
                        }
                    }
                    const hz = &im.hz[subresourceBit(im.*, m, l, p)];
                    if (transition) |t| {
                        hazard = transitionHz(hz, t, transition_stage, from_undefined) or hazard;
                    } else applyBarriers(hz, scopes[0..n]);
                }
            }
        }
        if (hazard) violate(@src());
    }
    // Buffers: the memory barriers, and the buffer barriers that name them.
    for (&bufs, 0..) |*buf, k| {
        if (!buf.used) continue;
        for (b.bufs[0..b.buf_count]) |bb| {
            if (bb.buf != k) continue;
            const hi = if (bb.size == vc.VK_WHOLE_SIZE) buf.size else bb.offset + bb.size;
            splitAt(&buf.segs, bb.offset);
            splitAt(&buf.segs, hi);
        }
        for (buf.segs.items) |*seg| {
            var scopes: [16]BarScope = undefined;
            var n: usize = 0;
            for (globals) |g| {
                scopes[n] = g;
                n += 1;
            }
            for (b.bufs[0..b.buf_count]) |bb| {
                if (bb.buf != k) continue;
                const hi = if (bb.size == vc.VK_WHOLE_SIZE) buf.size else bb.offset + bb.size;
                if (seg.lo < bb.offset or seg.hi > hi) continue;
                scopes[n] = barScope(bb.scope.src_stage, bb.scope.src_access, bb.scope.dst_stage, bb.scope.dst_access);
                n += 1;
            }
            applyBarriers(&seg.hz, scopes[0..n]);
        }
    }
}

/// The ops that are not allowed inside a render pass: transfers, clears, barriers, dispatches and query copies and resets.
fn outsideOnly(op: Op) bool {
    return switch (op) {
        .copy, .fill, .barrier, .buffer_image, .image_image, .clear_image, .dispatch, .reset_queries, .copy_queries => true,
        else => false,
    };
}

fn execute(cmd: *Cmd) void {
    if (cmd.state != .executable) violate(@src());
    // A command that names something destroyed since it was recorded is invalid as a whole.
    if (bad(cmd.stale(), @src())) return;
    var run: Run = .{};
    for (cmd.ops.items) |op| {
        traceOp(op, &run);
        if (outsideOnly(op) and bad(pass_active, @src())) continue;
        switch (op) {
            .copy => |cp| {
                const src = bufferBytes(cp.src, cp.src_offset, cp.size);
                const dst = bufferBytes(cp.dst, cp.dst_offset, cp.size);
                const broken = src == null or dst == null or cp.size == 0 or cp.src == cp.dst or
                    bufs[cp.src].usage & vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT == 0 or bufs[cp.dst].usage & vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT == 0;
                if (bad(broken, @src())) continue;
                touchBuffer(cp.src, cp.src_offset, cp.src_offset + cp.size, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_READ_BIT });
                touchBuffer(cp.dst, cp.dst_offset, cp.dst_offset + cp.size, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
                @memcpy(dst.?, src.?);
                seen.copies += 1;
            },
            .fill => |f| {
                const dst = bufferBytes(f.dst, f.offset, f.size) orelse return violate(@src());
                if (f.size % 4 != 0 or f.offset % 4 != 0) violate(@src());
                touchBuffer(f.dst, f.offset, f.offset + f.size, .{ .stage = vc.VK_PIPELINE_STAGE_2_CLEAR_BIT, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
                for (dst) |*byte| byte.* = @truncate(f.value);
                seen.fills += 1;
            },
            .barrier => |b| {
                if (b.count != 0 and run.barrier == null) run.barrier = b.first;
                seen.barrier_calls += 1;
                seen.memory_barriers += b.count;
                seen.last_barrier_src_stage = b.first.srcStageMask;
                seen.last_barrier_dst_stage = b.first.dstStageMask;
                seen.last_barrier_src_access = b.first.srcAccessMask;
                seen.last_barrier_dst_access = b.first.dstAccessMask;
                if (b.first.dstStageMask == vc.VK_PIPELINE_STAGE_2_HOST_BIT) seen.host_barriers += 1;
                execBarrier(b);
            },
            .bind_pipeline => |bp| {
                if (bad(!pipelines[bp.pipeline].used or pipelines[bp.pipeline].graphics != (bp.point == vc.VK_PIPELINE_BIND_POINT_GRAPHICS), @src())) continue;
                run.pipeline = bp.pipeline;
                run.point = bp.point;
                seen.pipeline_binds += 1;
            },
            .set_viewport => |v| run.viewport = v,
            .set_scissor => |r| run.scissor = r,
            .set_stencil_reference => |ref| run.stencil_reference = ref,
            .bind_vertex => |bv| run.vertex[bv.binding] = .{ .buffer = bv.buffer, .offset = bv.offset },
            .bind_index => |bi| run.index = .{ .buffer = bi.buffer, .offset = bi.offset, .index_type = bi.index_type },
            .draw => |d| execDraw(&run, d),
            .label_begin => run.labels += 1,
            .label_end => {
                if (bad(run.labels == 0, @src())) continue;
                run.labels -= 1;
            },
            .bind_sets => |bs| {
                for (bs.sets[0..bs.count], bs.first..) |si, at| {
                    if (bad(!sets[si].used, @src())) continue;
                    run.sets[at] = si;
                    seen.set_binds += 1;
                }
            },
            .dispatch => |count| execDispatch(&run, count),
            .buffer_image => |bi| execBufferImage(bi),
            .image_image => |ii| execImageImage(ii),
            .clear_image => |ci| execClear(ci),
            .begin_rendering => |br| execBegin(br),
            .end_rendering => execEnd(),
            .reset_queries => |q| execResetQueries(q),
            .write_timestamp => |q| execWriteTimestamp(q),
            .copy_queries => |q| execCopyQueries(q),
        }
    }
    if (run.labels != 0) violate(@src()); // a label left open at the end of the command buffer
    if (bad(pass_active, @src())) execEnd(); // a render pass left open at the end of the command buffer
}

/// Marks a view and its image as used by the submission that signals `signal`.
fn markViewInflight(view: usize, signal: u64) void {
    views[view].inflight = signal;
    imgs[views[view].image].inflight = signal;
}

fn layoutIs(actual: vc.VkImageLayout, wanted: vc.VkImageLayout) bool {
    return actual == wanted or actual == vc.VK_IMAGE_LAYOUT_GENERAL;
}

/// Executes a buffer-image copy region texel by texel, checking what Vulkan requires of it (usage, layout, aspect, bounds, offset
/// alignment); a miss is a violation and the copy does not happen.
fn execBufferImage(bi: anytype) void {
    const r = bi.region;
    const im = imgs[bi.img];
    const buf = bufs[bi.buf];
    seen.image_copies += 1;
    touch(bi.img, bi.region.imageSubresource.mipLevel, 1, bi.region.imageSubresource.baseArrayLayer, bi.region.imageSubresource.layerCount, bi.region.imageSubresource.aspectMask, .{ .stage = stg.copy, .access = if (bi.to_image) vc.VK_ACCESS_2_TRANSFER_WRITE_BIT else vc.VK_ACCESS_2_TRANSFER_READ_BIT });
    const sub = r.imageSubresource;
    const want_usage: u32 = if (bi.to_image) vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT else vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    const buf_usage: u32 = if (bi.to_image) vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT else vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    const want_layout: vc.VkImageLayout = if (bi.to_image) vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL else vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    if (bad(!im.used or !buf.used or im.usage & want_usage == 0 or buf.usage & buf_usage == 0 or !layoutIs(im.layout, want_layout) or bi.layout != im.layout, @src())) return;
    const pl = plane(im.format, sub.aspectMask) orelse return violate(@src());
    if (bad(im.samples != 1 or sub.mipLevel >= im.mips or sub.baseArrayLayer + sub.layerCount > im.layers, @src())) return;
    const mw = mipDim(im.width, sub.mipLevel);
    const mh = mipDim(im.height, sub.mipLevel);
    const md = if (im.three_d) mipDim(im.depth, sub.mipLevel) else 1;
    const e = r.imageExtent;
    const o = r.imageOffset;
    if (bad(o.x < 0 or o.y < 0 or o.z < 0 or @as(i64, o.x) + e.width > mw or @as(i64, o.y) + e.height > mh or @as(i64, o.z) + e.depth > md or (!im.three_d and (o.z != 0 or e.depth != 1)), @src())) return;
    const row_texels: u64 = if (r.bufferRowLength == 0) e.width else r.bufferRowLength;
    const rows: u64 = if (r.bufferImageHeight == 0) e.height else r.bufferImageHeight;
    if (row_texels < e.width or rows < e.height) violate(@src());
    const texel = pl.size;
    // Vulkan wants the offset to be a multiple of the texel size (and of 4 for a depth-stencil image).
    const align_to: u64 = if (sub.aspectMask == vc.VK_IMAGE_ASPECT_COLOR_BIT) texel else 4;
    if (r.bufferOffset % align_to != 0) violate(@src());
    // The buffer bytes the region reaches: whole rows but the last, which stops with the image's width.
    const slices = @as(u64, sub.layerCount) * e.depth;
    if (slices != 0 and e.height != 0 and e.width != 0) {
        const last_row = (slices - 1) * rows + (e.height - 1);
        const end = r.bufferOffset + last_row * row_texels * texel + @as(u64, e.width) * texel;
        touchBuffer(bi.buf, r.bufferOffset, end, .{ .stage = stg.copy, .access = if (bi.to_image) vc.VK_ACCESS_2_TRANSFER_READ_BIT else vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    }
    var layer: u32 = 0;
    while (layer < sub.layerCount) : (layer += 1) {
        const data = subresourceBytesOf(bi.img, sub.mipLevel, sub.baseArrayLayer + layer) orelse return violate(@src());
        var z: u32 = 0;
        while (z < e.depth) : (z += 1) {
            var y: u32 = 0;
            while (y < e.height) : (y += 1) {
                const slice_index = @as(u64, layer) * e.depth + z;
                const buf_off = r.bufferOffset + (slice_index * rows + y) * row_texels * texel;
                const row_len = @as(u64, e.width) * texel;
                const bytes = bufferBytes(bi.buf, buf_off, row_len) orelse return violate(@src());
                var x: u32 = 0;
                while (x < e.width) : (x += 1) {
                    const img_texel = ((@as(u64, @intCast(o.z)) + z) * mh + (@as(u64, @intCast(o.y)) + y)) * mw + @as(u64, @intCast(o.x)) + x;
                    const img_off = img_texel * texelBytes(im.format) + pl.off;
                    const b = bytes[x * texel ..][0..texel];
                    const d = data[@intCast(img_off)..][0..texel];
                    if (bi.to_image) @memcpy(d, b) else @memcpy(b, d);
                }
            }
        }
    }
}

fn execImageImage(ii: anytype) void {
    const r = ii.region;
    const src = imgs[ii.src];
    const dst = imgs[ii.dst];
    seen.image_copies += 1;
    const broken = !src.used or !dst.used or src.usage & vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT == 0 or dst.usage & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT == 0 or
        !layoutIs(src.layout, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL) or !layoutIs(dst.layout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL) or
        ii.src_layout != src.layout or ii.dst_layout != dst.layout or texelBytes(src.format) != texelBytes(dst.format) or src.samples != 1 or dst.samples != 1;
    if (bad(broken, @src())) return;
    if (ii.src == ii.dst and (r.srcSubresource.mipLevel == r.dstSubresource.mipLevel)) {
        const a0 = r.srcSubresource.baseArrayLayer;
        const b0 = r.dstSubresource.baseArrayLayer;
        if (src.three_d or (a0 < b0 + r.dstSubresource.layerCount and b0 < a0 + r.srcSubresource.layerCount)) violate(@src()); // a 3D subresource is the whole mip
    }
    const sub_s = r.srcSubresource;
    const sub_d = r.dstSubresource;
    const e = r.extent;
    const broken_range = sub_s.layerCount != sub_d.layerCount or sub_s.aspectMask != sub_d.aspectMask or sub_s.mipLevel >= src.mips or sub_d.mipLevel >= dst.mips or
        sub_s.baseArrayLayer + sub_s.layerCount > src.layers or sub_d.baseArrayLayer + sub_d.layerCount > dst.layers;
    if (bad(broken_range, @src())) return;
    touch(ii.src, sub_s.mipLevel, 1, sub_s.baseArrayLayer, sub_s.layerCount, sub_s.aspectMask, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_READ_BIT });
    touch(ii.dst, sub_d.mipLevel, 1, sub_d.baseArrayLayer, sub_d.layerCount, sub_d.aspectMask, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    const pl = plane(src.format, sub_s.aspectMask) orelse return violate(@src());
    const sw = mipDim(src.width, sub_s.mipLevel);
    const sh = mipDim(src.height, sub_s.mipLevel);
    const sd = if (src.three_d) mipDim(src.depth, sub_s.mipLevel) else 1;
    const dw = mipDim(dst.width, sub_d.mipLevel);
    const dh = mipDim(dst.height, sub_d.mipLevel);
    const dd = if (dst.three_d) mipDim(dst.depth, sub_d.mipLevel) else 1;
    const so = r.srcOffset;
    const d_o = r.dstOffset;
    const broken_box = so.x < 0 or so.y < 0 or so.z < 0 or d_o.x < 0 or d_o.y < 0 or d_o.z < 0 or
        @as(i64, so.x) + e.width > sw or @as(i64, so.y) + e.height > sh or @as(i64, so.z) + e.depth > sd or
        @as(i64, d_o.x) + e.width > dw or @as(i64, d_o.y) + e.height > dh or @as(i64, d_o.z) + e.depth > dd;
    if (bad(broken_box, @src())) return;
    const tb = texelBytes(src.format);
    var layer: u32 = 0;
    while (layer < sub_s.layerCount) : (layer += 1) {
        const sdata = subresourceBytesOf(ii.src, sub_s.mipLevel, sub_s.baseArrayLayer + layer).?;
        const ddata = subresourceBytesOf(ii.dst, sub_d.mipLevel, sub_d.baseArrayLayer + layer).?;
        var z: u32 = 0;
        while (z < e.depth) : (z += 1) {
            var y: u32 = 0;
            while (y < e.height) : (y += 1) {
                var x: u32 = 0;
                while (x < e.width) : (x += 1) {
                    const s_off = (((@as(u64, @intCast(so.z)) + z) * sh + @as(u64, @intCast(so.y)) + y) * sw + @as(u64, @intCast(so.x)) + x) * tb + pl.off;
                    const d_off = (((@as(u64, @intCast(d_o.z)) + z) * dh + @as(u64, @intCast(d_o.y)) + y) * dw + @as(u64, @intCast(d_o.x)) + x) * tb + pl.off;
                    // The source may be the destination: copy through a small buffer so overlapping texels behave.
                    var tmp: [16]u8 = undefined;
                    @memcpy(tmp[0..pl.size], sdata[@intCast(s_off)..][0..pl.size]);
                    @memcpy(ddata[@intCast(d_off)..][0..pl.size], tmp[0..pl.size]);
                }
            }
        }
    }
}

/// The bytes a clear value gives one texel of format `f`. Zero is zero in every format; other values are modelled for the formats the
/// tests clear to.
fn clearTexel(f: vc.VkFormat, color: vc.VkClearColorValue, out: *[16]u8) usize {
    const n = texelBytes(f);
    const v = color.float32;
    const zero = color.uint32[0] == 0 and color.uint32[1] == 0 and color.uint32[2] == 0 and color.uint32[3] == 0;
    @memset(out[0..n], 0);
    if (zero) return n;
    const unorm8 = struct {
        fn of(x: f32) u8 {
            return @intFromFloat(@round(std.math.clamp(x, 0, 1) * 255));
        }
    }.of;
    switch (f) {
        vc.VK_FORMAT_R8_UNORM => out[0] = unorm8(v[0]),
        vc.VK_FORMAT_R8G8_UNORM => out[0..2].* = .{ unorm8(v[0]), unorm8(v[1]) },
        vc.VK_FORMAT_R8G8B8A8_UNORM => out[0..4].* = .{ unorm8(v[0]), unorm8(v[1]), unorm8(v[2]), unorm8(v[3]) },
        vc.VK_FORMAT_B8G8R8A8_UNORM => out[0..4].* = .{ unorm8(v[2]), unorm8(v[1]), unorm8(v[0]), unorm8(v[3]) },
        vc.VK_FORMAT_R32_SFLOAT => out[0..4].* = @bitCast(v[0]),
        vc.VK_FORMAT_R32G32B32A32_SFLOAT => out[0..16].* = @bitCast(v),
        vc.VK_FORMAT_R32_UINT, vc.VK_FORMAT_R8G8B8A8_UINT => {
            const u = color.uint32;
            if (f == vc.VK_FORMAT_R32_UINT) out[0..4].* = @bitCast(u[0]) else out[0..4].* = .{ @truncate(u[0]), @truncate(u[1]), @truncate(u[2]), @truncate(u[3]) };
        },
        vc.VK_FORMAT_R32_SINT => out[0..4].* = @bitCast(color.int32[0]),
        else => violate(@src()),
    }
    return n;
}

fn fillSubresource(im_index: usize, mip: u32, layer: u32, aspect: u32, texel: []const u8, plane_filter: bool) void {
    const im = imgs[im_index];
    const data = subresourceBytesOf(im_index, mip, layer) orelse return violate(@src());
    const tb = texelBytes(im.format);
    const pl = if (plane_filter) plane(im.format, aspect) else null;
    var i: usize = 0;
    while (i < data.len) : (i += tb) {
        if (pl) |p| {
            @memcpy(data[i + p.off ..][0..p.size], texel[0..p.size]);
        } else @memcpy(data[i..][0..tb], texel[0..tb]);
    }
}

fn execClear(ci: anytype) void {
    const im = imgs[ci.img];
    seen.clears += 1;
    if (bad(!im.used or im.usage & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT == 0 or !layoutIs(im.layout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL) or ci.layout != im.layout, @src())) return;
    const r = ci.range;
    const mips = if (r.levelCount == vc.VK_REMAINING_MIP_LEVELS) im.mips - r.baseMipLevel else r.levelCount;
    const layers = if (r.layerCount == vc.VK_REMAINING_ARRAY_LAYERS) im.layers - r.baseArrayLayer else r.layerCount;
    if (bad(r.baseMipLevel + mips > im.mips or r.baseArrayLayer + layers > im.layers, @src())) return;
    touch(ci.img, r.baseMipLevel, mips, r.baseArrayLayer, layers, r.aspectMask, .{ .stage = stg.clear, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    var texel: [16]u8 = undefined;
    const has = formatAspects(im.format);
    if (ci.depth_stencil) {
        // Only the zero clear is modelled for depth-stencil: every plane gets zero bytes.
        if (ci.ds.depth != 0 or ci.ds.stencil != 0) @panic("fake: depth-stencil clear value other than zero");
        @memset(&texel, 0);
        // The aspects cleared must be depth or stencil ones the image has.
        if (bad(r.aspectMask == 0 or r.aspectMask & ~has != 0 or has == vc.VK_IMAGE_ASPECT_COLOR_BIT, @src())) return;
    } else {
        if (bad(r.aspectMask != vc.VK_IMAGE_ASPECT_COLOR_BIT or has != vc.VK_IMAGE_ASPECT_COLOR_BIT, @src())) return;
        _ = clearTexel(im.format, ci.color, &texel);
    }
    var m = r.baseMipLevel;
    while (m < r.baseMipLevel + mips) : (m += 1) {
        var l = r.baseArrayLayer;
        while (l < r.baseArrayLayer + layers) : (l += 1) fillSubresource(ci.img, m, l, r.aspectMask, &texel, ci.depth_stencil);
    }
}

/// The bytes `depth` makes in the depth plane of format `f` (as many as the plane has).
fn depthTexel(f: vc.VkFormat, depth: f32, out: *[4]u8) void {
    const d = std.math.clamp(depth, 0, 1);
    out.* = .{ 0, 0, 0, 0 };
    switch (f) {
        vc.VK_FORMAT_D16_UNORM => out[0..2].* = @bitCast(@as(u16, @intFromFloat(@round(d * 65535)))),
        vc.VK_FORMAT_X8_D24_UNORM_PACK32, vc.VK_FORMAT_D24_UNORM_S8_UINT => {
            const v: u32 = @intFromFloat(@round(@as(f64, d) * 16777215));
            out[0..3].* = .{ @truncate(v), @truncate(v >> 8), @truncate(v >> 16) };
        },
        vc.VK_FORMAT_D32_SFLOAT, vc.VK_FORMAT_D32_SFLOAT_S8_UINT => out.* = @bitCast(d),
        else => violate(@src()),
    }
}

/// Begins one aspect (`aspect`, a Vulkan aspect bit) of the depth-stencil attachment `a`: the view shows it, the image can be a
/// depth-stencil attachment in the layout it is in, and the load op clears it or keeps it.
fn beginDepthAspect(a: Attachment, aspect: u32, br: anytype) void {
    const v = views[a.view];
    const im = imgs[v.image];
    const broken = !v.used or !im.used or im.usage & vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT == 0 or v.aspect & aspect == 0 or plane(im.format, aspect) == null or
        !layoutIs(im.layout, a.layout) or a.layout != im.layout or v.mips != 1 or v.layers != 1 or mipDim(im.width, v.base_mip) < br.width or mipDim(im.height, v.base_mip) < br.height;
    if (bad(broken, @src())) return;
    notePassSamples(im.samples);
    const read_only = a.store == vc.VK_ATTACHMENT_STORE_OP_NONE;
    const tests = stg.early_tests | stg.late_tests;
    touch(v.image, v.base_mip, 1, v.base_layer, 1, aspect, .{ .stage = tests, .access = if (read_only) vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT else vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT |
        (if (a.load == vc.VK_ATTACHMENT_LOAD_OP_LOAD) vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT else 0) });
    if (a.load != vc.VK_ATTACHMENT_LOAD_OP_CLEAR) return;
    seen.pass_clears += 1;
    var texel: [4]u8 = undefined;
    if (aspect == vc.VK_IMAGE_ASPECT_DEPTH_BIT) {
        if (bad(!(a.ds.depth >= 0 and a.ds.depth <= 1), @src())) return;
        depthTexel(im.format, a.ds.depth, &texel);
    } else texel = .{ @truncate(a.ds.stencil), 0, 0, 0 };
    fillSubresource(v.image, v.base_mip, v.base_layer, aspect, &texel, true);
}

/// The attachments of a pass all have the same sample count.
fn notePassSamples(samples: u32) void {
    if (pass_samples == 0) pass_samples = samples else _ = bad(pass_samples != samples, @src());
}

/// What an end-of-pass resolve of a multisampled subresource gives one texel: the average of its samples for 8-bit unorm channels,
/// else the first sample when all agree (the fake models no other averaging, and counts a differing set as a violation).
fn resolveTexel(f: vc.VkFormat, samples: []const u8, out: []u8) void {
    const tb = out.len;
    const count = samples.len / tb;
    const averages = switch (f) {
        vc.VK_FORMAT_R8_UNORM, vc.VK_FORMAT_R8G8_UNORM, vc.VK_FORMAT_R8G8B8A8_UNORM, vc.VK_FORMAT_B8G8R8A8_UNORM => true,
        else => false,
    };
    if (averages) {
        for (out, 0..) |*byte, k| {
            var sum: u32 = 0;
            for (0..count) |s| sum += samples[s * tb + k];
            byte.* = @intCast((sum + count / 2) / count);
        }
        return;
    }
    for (1..count) |s| _ = bad(!std.mem.eql(u8, samples[0..tb], samples[s * tb ..][0..tb]), @src());
    @memcpy(out, samples[0..tb]);
}

/// How a pass uses a color attachment it opens with load op `load`: it writes it, and reads it when it keeps what is there.
fn colorUse(load: vc.VkAttachmentLoadOp) Scope {
    return .{ .stage = stg.color_output, .access = vc.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT | (if (load == vc.VK_ATTACHMENT_LOAD_OP_LOAD) vc.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT else 0) };
}

fn execBegin(br: anytype) void {
    var rec: PassRecord = .{ .colors = br.count, .depth = br.depth != null, .stencil = br.stencil != null };
    if (br.depth) |a| {
        rec.depth_layout = a.layout;
        rec.depth_load = a.load;
        rec.depth_store = a.store;
        rec.depth_clear = a.ds.depth;
    }
    if (br.stencil) |a| {
        rec.stencil_layout = a.layout;
        rec.stencil_load = a.load;
        rec.stencil_store = a.store;
        rec.stencil_clear = a.ds.stencil;
    }
    if (bad(pass_active, @src())) return; // no nesting
    pass_active = true;
    pass_samples = 0;
    pass_depth = br.depth;
    pass_stencil = br.stencil;
    pass_count = br.count;
    for (br.att[0..br.count], 0..) |a, i| {
        pass_open[i] = a;
        const v = views[a.view];
        const im = imgs[v.image];
        const broken = !v.used or !im.used or im.usage & vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT == 0 or !layoutIs(im.layout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL) or a.layout != im.layout or
            v.mips != 1 or v.layers != 1 or mipDim(im.width, v.base_mip) < br.width or mipDim(im.height, v.base_mip) < br.height;
        if (bad(broken, @src())) continue;
        notePassSamples(im.samples);
        touch(v.image, v.base_mip, 1, v.base_layer, 1, vc.VK_IMAGE_ASPECT_COLOR_BIT, colorUse(a.load));
        if (a.resolve) |rv| {
            // A resolve target is a single-sampled attachment of the same format and size, and the source is multisampled.
            const rview = views[rv];
            const rim = imgs[rview.image];
            const rbroken = !rview.used or !rim.used or im.samples == 1 or rim.samples != 1 or rim.format != im.format or rim.usage & vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT == 0 or
                !layoutIs(rim.layout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL) or a.resolve_layout != rim.layout or rview.mips != 1 or rview.layers != 1 or
                mipDim(rim.width, rview.base_mip) < br.width or mipDim(rim.height, rview.base_mip) < br.height;
            if (bad(rbroken, @src())) continue;
            touch(rview.image, rview.base_mip, 1, rview.base_layer, 1, vc.VK_IMAGE_ASPECT_COLOR_BIT, colorUse(vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE));
            rec.resolves += 1;
            if (rec.resolve_mode == 0) rec.resolve_mode = a.resolve_mode;
        }
        if (a.load == vc.VK_ATTACHMENT_LOAD_OP_CLEAR) {
            seen.pass_clears += 1;
            var texel: [16]u8 = undefined;
            _ = clearTexel(im.format, a.color, &texel);
            fillSubresource(v.image, v.base_mip, v.base_layer, vc.VK_IMAGE_ASPECT_COLOR_BIT, &texel, false);
        } else if (a.load == vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE) {
            violate(@src()); // WebGPU has no such load op
        }
    }
    if (br.depth) |a| beginDepthAspect(a, vc.VK_IMAGE_ASPECT_DEPTH_BIT, br);
    if (br.stencil) |a| beginDepthAspect(a, vc.VK_IMAGE_ASPECT_STENCIL_BIT, br);
    rec.samples = pass_samples;
    if (seen.passes < seen.pass_log.len) seen.pass_log[seen.passes] = rec;
    seen.passes += 1;
}

/// Resolves the multisampled color attachment `a` into its target, subresource by subresource.
fn execResolve(a: Attachment) void {
    const v = views[a.view];
    const rv = views[a.resolve.?];
    if (bad(!v.used or !rv.used, @src())) return;
    const src = subresourceBytesOf(v.image, v.base_mip, v.base_layer) orelse return violate(@src());
    const dst = subresourceBytesOf(rv.image, rv.base_mip, rv.base_layer) orelse return violate(@src());
    const im = imgs[v.image];
    const tb = texelBytes(im.format);
    const n = im.samples;
    if (bad(src.len != dst.len * n, @src())) return;
    var texel: usize = 0;
    while (texel * tb < dst.len) : (texel += 1) resolveTexel(im.format, src[texel * n * tb ..][0 .. n * tb], dst[texel * tb ..][0..tb]);
    seen.resolves += 1;
}

/// Poisons the aspect of a depth-stencil attachment a pass discarded.
fn poisonAspect(a: Attachment, aspect: u32) void {
    if (a.store != vc.VK_ATTACHMENT_STORE_OP_DONT_CARE) return;
    seen.discards += 1;
    const v = views[a.view];
    if (!v.used) return;
    const poison: [16]u8 = @splat(0xDD);
    fillSubresource(v.image, v.base_mip, v.base_layer, aspect, &poison, true);
}

fn execEnd() void {
    for (pass_open[0..pass_count]) |a| if (a.resolve != null) execResolve(a);
    for (pass_open[0..pass_count]) |a| {
        if (a.store != vc.VK_ATTACHMENT_STORE_OP_DONT_CARE) continue;
        seen.discards += 1;
        const v = views[a.view];
        if (!v.used) continue;
        const poison: [16]u8 = @splat(0xDD);
        fillSubresource(v.image, v.base_mip, v.base_layer, vc.VK_IMAGE_ASPECT_COLOR_BIT, &poison, false);
    }
    if (pass_depth) |a| poisonAspect(a, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    if (pass_stencil) |a| poisonAspect(a, vc.VK_IMAGE_ASPECT_STENCIL_BIT);
    pass_active = false;
    pass_count = 0;
    pass_depth = null;
    pass_stencil = null;
}

/// The bytes the GPU would see in the Vulkan buffer in slot `index` (slots are handed out lowest first), or null if the slot is
/// free or unbound.
pub fn bufferContents(index: usize) ?[]u8 {
    return bufferBytes(index, 0, bufs[index].size);
}

test "the fake answers out of host memory when it has no free slot for another descriptor pool" {
    reset(.{});
    defer reset(.{});
    const dev: vc.VkDevice = null;
    var sizes = [_]vc.VkDescriptorPoolSize{.{ .type = vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = 1 }};
    const info: vc.VkDescriptorPoolCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = 1,
        .poolSizeCount = 1,
        .pPoolSizes = &sizes,
    };
    var made: [desc_pools.len]vc.VkDescriptorPool = undefined;
    for (&made) |*p| try vk.check(impl.vkCreateDescriptorPool(dev, &info, null, p));
    var extra: vc.VkDescriptorPool = null;
    try std.testing.expectEqual(vc.VK_ERROR_OUT_OF_HOST_MEMORY, impl.vkCreateDescriptorPool(dev, &info, null, &extra));
    for (made) |p| impl.vkDestroyDescriptorPool(dev, p, null);
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
}

test "the fake counts a format or a clear value it does not model as a violation instead of guessing" {
    reset(.{});
    defer reset(.{});
    const dev: vc.VkDevice = null;
    var odd: vc.VkImageCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = vc.VK_IMAGE_TYPE_2D,
        .format = vc.VK_FORMAT_R8G8B8_UNORM, // no row of the port uses it
        .extent = .{ .width = 1, .height = 1, .depth = 1 },
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = vc.VK_SAMPLE_COUNT_1_BIT,
        .tiling = vc.VK_IMAGE_TILING_OPTIMAL,
        .usage = vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT,
    };
    var image: vc.VkImage = null;
    try vk.check(impl.vkCreateImage(dev, &odd, null, &image));
    try std.testing.expectEqual(@as(u32, 1), seen.violations); // texelBytes
    impl.vkDestroyImage(dev, image, null);

    // A format the fake stores but cannot convert a clear value for: the clear is the violation.
    seen.violations = 0;
    odd.format = vc.VK_FORMAT_R16_UINT;
    try vk.check(impl.vkCreateImage(dev, &odd, null, &image));
    const mem_info: vc.VkMemoryAllocateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = 64 };
    var memory: vc.VkDeviceMemory = null;
    try vk.check(impl.vkAllocateMemory(dev, &mem_info, null, &memory));
    try vk.check(impl.vkBindImageMemory2(dev, 1, &[_]vc.VkBindImageMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO, .image = image, .memory = memory }}));
    var pool: vc.VkCommandPool = null;
    try vk.check(impl.vkCreateCommandPool(dev, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO }, null, &pool));
    var cmd: vc.VkCommandBuffer = null;
    try vk.check(impl.vkAllocateCommandBuffers(dev, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool, .commandBufferCount = 1 }, &cmd));
    try vk.check(impl.vkBeginCommandBuffer(cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO }));
    const move: vc.VkImageMemoryBarrier2 = .{
        .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
        .dstStageMask = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT,
        .dstAccessMask = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT,
        .oldLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED,
        .newLayout = vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .image = image,
        .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = vc.VK_REMAINING_MIP_LEVELS, .layerCount = vc.VK_REMAINING_ARRAY_LAYERS },
    };
    impl.vkCmdPipelineBarrier2(cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO, .imageMemoryBarrierCount = 1, .pImageMemoryBarriers = &move });
    const color: vc.VkClearColorValue = .{ .uint32 = .{ 5, 0, 0, 0 } };
    const range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 };
    impl.vkCmdClearColorImage(cmd, image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &color, 1, &range);
    try vk.check(impl.vkEndCommandBuffer(cmd));
    const submit_cmd: vc.VkCommandBufferSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = cmd };
    const signal: vc.VkSemaphoreSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .value = 1 };
    const submit: vc.VkSubmitInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO_2, .commandBufferInfoCount = 1, .pCommandBufferInfos = &submit_cmd, .signalSemaphoreInfoCount = 1, .pSignalSemaphoreInfos = &signal };
    try vk.check(impl.vkQueueSubmit2(null, 1, &submit, null));
    try std.testing.expectEqual(@as(u32, 1), seen.violations);
    impl.vkDestroyCommandPool(dev, pool, null);
    impl.vkDestroyImage(dev, image, null);
    impl.vkFreeMemory(dev, memory, null);
}

/// A bound image of `format`, `layers` layers and `depth` slices (3D when `depth` is above 1), and a command buffer recording.
const Harness = struct {
    image: vc.VkImage = null,
    memory: vc.VkDeviceMemory = null,
    pool: vc.VkCommandPool = null,
    cmd: vc.VkCommandBuffer = null,

    fn init(format: vc.VkFormat, depth: u32) !Harness {
        var h: Harness = .{};
        const info: vc.VkImageCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = if (depth > 1) vc.VK_IMAGE_TYPE_3D else vc.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = 4, .height = 4, .depth = depth },
            .mipLevels = 2,
            .arrayLayers = 1,
            .samples = vc.VK_SAMPLE_COUNT_1_BIT,
            .tiling = vc.VK_IMAGE_TILING_OPTIMAL,
            .usage = vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        };
        try vk.check(impl.vkCreateImage(null, &info, null, &h.image));
        try vk.check(impl.vkAllocateMemory(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = 4096 }, null, &h.memory));
        try vk.check(impl.vkBindImageMemory2(null, 1, &[_]vc.VkBindImageMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO, .image = h.image, .memory = h.memory }}));
        try vk.check(impl.vkCreateCommandPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO }, null, &h.pool));
        try vk.check(impl.vkAllocateCommandBuffers(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = h.pool, .commandBufferCount = 1 }, &h.cmd));
        try vk.check(impl.vkBeginCommandBuffer(h.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO }));
        return h;
    }

    /// An image barrier from `old` to `new` with the given first-scope access and aspect.
    fn transition(h: Harness, old: vc.VkImageLayout, new: vc.VkImageLayout, src_access: u64, aspect: u32) void {
        const move: vc.VkImageMemoryBarrier2 = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
            .srcStageMask = if (src_access != 0) vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT else 0,
            .srcAccessMask = src_access,
            .dstStageMask = layoutScope(new).stage,
            .dstAccessMask = layoutScope(new).access,
            .oldLayout = old,
            .newLayout = new,
            .image = h.image,
            .subresourceRange = .{ .aspectMask = aspect, .levelCount = vc.VK_REMAINING_MIP_LEVELS, .layerCount = vc.VK_REMAINING_ARRAY_LAYERS },
        };
        impl.vkCmdPipelineBarrier2(h.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO, .imageMemoryBarrierCount = 1, .pImageMemoryBarriers = &move });
    }

    fn clearColor(h: Harness) void {
        const zero: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
        const range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 };
        impl.vkCmdClearColorImage(h.cmd, h.image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &zero, 1, &range);
    }

    /// Ends, submits (so the work executes) and cleans up.
    fn finish(h: Harness) !void {
        try vk.check(impl.vkEndCommandBuffer(h.cmd));
        const submit_cmd: vc.VkCommandBufferSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = h.cmd };
        const signal: vc.VkSemaphoreSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .value = 1 };
        const submit: vc.VkSubmitInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO_2, .commandBufferInfoCount = 1, .pCommandBufferInfos = &submit_cmd, .signalSemaphoreInfoCount = 1, .pSignalSemaphoreInfos = &signal };
        try vk.check(impl.vkQueueSubmit2(null, 1, &submit, null));
        impl.vkDestroyCommandPool(null, h.pool, null);
        impl.vkDestroyImage(null, h.image, null);
        impl.vkFreeMemory(null, h.memory, null);
    }
};

const write_bit: u64 = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT;

/// The second scope a test's barrier into `layout` names: what a use in that layout does (a barrier that leaves it out is the
/// bug the hazard tests make on purpose).
fn layoutScope(layout: vc.VkImageLayout) Scope {
    return switch (layout) {
        vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL => .{ .stage = stg.color_output, .access = vc.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT | vc.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT },
        vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL => .{ .stage = stg.early_tests | stg.late_tests, .access = vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT | vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT },
        vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL => .{ .stage = stg.all_transfer, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT },
        vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL => .{ .stage = stg.all_transfer, .access = vc.VK_ACCESS_2_TRANSFER_READ_BIT },
        vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL => .{ .stage = stg.fragment_shader | stg.compute_shader, .access = vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT },
        else => .{ .stage = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, .access = vc.VK_ACCESS_2_MEMORY_READ_BIT | vc.VK_ACCESS_2_MEMORY_WRITE_BIT },
    };
}

test "the fake counts a use of an image whose last write no barrier made visible" {
    reset(.{});
    defer reset(.{});
    // A write after a write with nothing between is a hazard.
    var h = try Harness.init(vc.VK_FORMAT_R8G8B8A8_UNORM, 1);
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    h.clearColor();
    h.clearColor();
    try h.finish();
    try std.testing.expectEqual(@as(u32, 1), seen.violations);

    // A layout transition that waits for the write fixes it, and so does a global memory barrier.
    seen.violations = 0;
    h = try Harness.init(vc.VK_FORMAT_R8G8B8A8_UNORM, 1);
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    h.clearColor();
    h.transition(vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, write_bit, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    h.clearColor();
    const barrier: vc.VkMemoryBarrier2 = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2, .srcStageMask = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .srcAccessMask = write_bit, .dstStageMask = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .dstAccessMask = write_bit };
    impl.vkCmdPipelineBarrier2(h.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO, .memoryBarrierCount = 1, .pMemoryBarriers = &barrier });
    h.clearColor();
    try h.finish();
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
    try std.testing.expectEqual(@as(u32, 3), seen.image_barriers); // one from the first half, two here
    // the barriers' contents are kept for tests to read
    try std.testing.expectEqual(write_bit, imageBarrier(2).src_access);
    try std.testing.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL), imageBarrier(1).new);
}

test "the fake checks the aspects a barrier or a depth-stencil clear names against the image's format" {
    reset(.{});
    defer reset(.{});
    var h = try Harness.init(vc.VK_FORMAT_D24_UNORM_S8_UINT, 1);
    // a combined format needs both aspects in one barrier
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    try std.testing.expectEqual(@as(u32, 0), seen.violations); // recorded; judged when it executes
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT);
    const value: vc.VkClearDepthStencilValue = .{};
    // a color aspect on a depth-stencil image, then a depth clear of a color image
    const bad_range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 };
    impl.vkCmdClearDepthStencilImage(h.cmd, h.image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &value, 1, &bad_range);
    try h.finish();
    try std.testing.expectEqual(@as(u32, 2), seen.violations); // the first barrier, the color-aspect clear

    seen.violations = 0;
    h = try Harness.init(vc.VK_FORMAT_R8G8B8A8_UNORM, 1);
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const depth_range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .levelCount = 1, .layerCount = 1 };
    impl.vkCmdClearDepthStencilImage(h.cmd, h.image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &value, 1, &depth_range);
    try h.finish();
    try std.testing.expectEqual(@as(u32, 1), seen.violations);
}

test "the fake counts a copy between two regions of one 3D mip as overlapping, however far apart in depth" {
    reset(.{});
    defer reset(.{});
    var h = try Harness.init(vc.VK_FORMAT_R8G8B8A8_UNORM, 4);
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_GENERAL, 0, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const sub: vc.VkImageSubresourceLayers = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .mipLevel = 0, .baseArrayLayer = 0, .layerCount = 1 };
    const region: vc.VkImageCopy = .{ .srcSubresource = sub, .srcOffset = .{ .x = 0, .y = 0, .z = 0 }, .dstSubresource = sub, .dstOffset = .{ .x = 0, .y = 0, .z = 3 }, .extent = .{ .width = 1, .height = 1, .depth = 1 } };
    impl.vkCmdCopyImage(h.cmd, h.image, vc.VK_IMAGE_LAYOUT_GENERAL, h.image, vc.VK_IMAGE_LAYOUT_GENERAL, 1, &region);
    try h.finish();
    try std.testing.expect(seen.violations >= 1);
}

// ---------------------------------------------------------------- depth, stencil and multisampling (slice c3)

/// Raw Vulkan calls for the render-pass tests below: memory for a few small images, one command buffer, and helpers that make an
/// image, a view and a layout transition.
const Gfx = struct {
    memory: vc.VkDeviceMemory = null,
    pool: vc.VkCommandPool = null,
    cmd: vc.VkCommandBuffer = null,
    next_offset: u64 = 0,

    fn init() !Gfx {
        var g: Gfx = .{};
        try vk.check(impl.vkAllocateMemory(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = 1 << 16 }, null, &g.memory));
        try vk.check(impl.vkCreateCommandPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO }, null, &g.pool));
        try vk.check(impl.vkAllocateCommandBuffers(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = g.pool, .commandBufferCount = 1 }, &g.cmd));
        try vk.check(impl.vkBeginCommandBuffer(g.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO }));
        return g;
    }

    /// A 4x4 image with `samples` samples, bound to the next kilobyte of the memory.
    fn image(g: *Gfx, format: vc.VkFormat, samples: u32, usage: u32) !vc.VkImage {
        var im: vc.VkImage = null;
        const info: vc.VkImageCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = vc.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = 4, .height = 4, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = samples,
            .tiling = vc.VK_IMAGE_TILING_OPTIMAL,
            .usage = usage,
        };
        try vk.check(impl.vkCreateImage(null, &info, null, &im));
        try vk.check(impl.vkBindImageMemory2(null, 1, &[_]vc.VkBindImageMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO, .image = im, .memory = g.memory, .memoryOffset = g.next_offset }}));
        g.next_offset += 1024;
        return im;
    }

    fn view(_: *Gfx, im: vc.VkImage, format: vc.VkFormat, aspect: u32) !vc.VkImageView {
        var v: vc.VkImageView = null;
        const info: vc.VkImageViewCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = im,
            .viewType = vc.VK_IMAGE_VIEW_TYPE_2D,
            .format = format,
            .subresourceRange = .{ .aspectMask = aspect, .levelCount = 1, .layerCount = 1 },
        };
        try vk.check(impl.vkCreateImageView(null, &info, null, &v));
        return v;
    }

    /// Moves the whole image (`aspect` is every aspect it has) from UNDEFINED to `layout`.
    fn transition(g: *Gfx, im: vc.VkImage, aspect: u32, layout: vc.VkImageLayout) void {
        const move: vc.VkImageMemoryBarrier2 = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
            .dstStageMask = layoutScope(layout).stage,
            .dstAccessMask = layoutScope(layout).access,
            .oldLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout = layout,
            .image = im,
            .subresourceRange = .{ .aspectMask = aspect, .levelCount = vc.VK_REMAINING_MIP_LEVELS, .layerCount = vc.VK_REMAINING_ARRAY_LAYERS },
        };
        impl.vkCmdPipelineBarrier2(g.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO, .imageMemoryBarrierCount = 1, .pImageMemoryBarriers = &move });
    }

    fn finish(g: Gfx) !void {
        try vk.check(impl.vkEndCommandBuffer(g.cmd));
        const submit_cmd: vc.VkCommandBufferSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = g.cmd };
        const signal: vc.VkSemaphoreSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .value = 1 };
        const submit: vc.VkSubmitInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO_2, .commandBufferInfoCount = 1, .pCommandBufferInfos = &submit_cmd, .signalSemaphoreInfoCount = 1, .pSignalSemaphoreInfos = &signal };
        try vk.check(impl.vkQueueSubmit2(null, 1, &submit, null));
    }
};

fn attachmentInfo(v: vc.VkImageView, layout: vc.VkImageLayout, load: vc.VkAttachmentLoadOp, store: vc.VkAttachmentStoreOp) vc.VkRenderingAttachmentInfo {
    return .{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO, .imageView = v, .imageLayout = layout, .loadOp = load, .storeOp = store, .clearValue = .{ .depthStencil = .{ .depth = 1, .stencil = 0 } } };
}

/// What a render pass of the tests below is made of; the defaults are a valid one (four-sample color resolving into a
/// single-sampled image, and four-sample depth), and each field breaks one thing.
const PassOpts = struct {
    color_format: vc.VkFormat = vc.VK_FORMAT_R8G8B8A8_UNORM,
    color_samples: u32 = 4,
    resolve_mode: vc.VkResolveModeFlagBits = vc.VK_RESOLVE_MODE_AVERAGE_BIT,
    resolve_view: bool = true,
    resolve_samples: u32 = 1,
    depth_samples: u32 = 4,
    depth_usage: u32 = vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT,
    depth_aspect: u32 = vc.VK_IMAGE_ASPECT_DEPTH_BIT,
    /// The layout the depth image is in, and the one the attachment info names.
    depth_image_layout: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
    depth_layout: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
    depth_load: vc.VkAttachmentLoadOp = vc.VK_ATTACHMENT_LOAD_OP_CLEAR,
    depth_store: vc.VkAttachmentStoreOp = vc.VK_ATTACHMENT_STORE_OP_STORE,
    depth_clear: f32 = 1,
    depth_resolve_mode: vc.VkResolveModeFlagBits = vc.VK_RESOLVE_MODE_NONE,
    /// A stencil attachment of another view than the depth one.
    stencil_apart: bool = false,
};

/// Runs a render pass of `o` through raw calls and returns the violations.
fn passViolations(o: PassOpts) !u32 {
    reset(.{});
    defer reset(.{});
    var g = try Gfx.init();
    const color_usage = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    const color = try g.image(o.color_format, o.color_samples, color_usage);
    const resolved = try g.image(o.color_format, o.resolve_samples, color_usage);
    const depth = try g.image(vc.VK_FORMAT_D32_SFLOAT, o.depth_samples, o.depth_usage);
    const color_view = try g.view(color, o.color_format, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const resolved_view = try g.view(resolved, o.color_format, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const depth_view = try g.view(depth, vc.VK_FORMAT_D32_SFLOAT, o.depth_aspect);
    g.transition(color, vc.VK_IMAGE_ASPECT_COLOR_BIT, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    g.transition(resolved, vc.VK_IMAGE_ASPECT_COLOR_BIT, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    g.transition(depth, vc.VK_IMAGE_ASPECT_DEPTH_BIT, o.depth_image_layout);

    var color_att = attachmentInfo(color_view, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, vc.VK_ATTACHMENT_LOAD_OP_CLEAR, vc.VK_ATTACHMENT_STORE_OP_DONT_CARE);
    color_att.clearValue = .{ .color = .{ .float32 = .{ 0, 0, 0, 1 } } };
    if (o.resolve_view) {
        color_att.resolveImageView = resolved_view;
        color_att.resolveImageLayout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    }
    color_att.resolveMode = o.resolve_mode;
    var depth_att = attachmentInfo(depth_view, o.depth_layout, o.depth_load, o.depth_store);
    depth_att.clearValue = .{ .depthStencil = .{ .depth = o.depth_clear, .stencil = 0 } };
    depth_att.resolveMode = o.depth_resolve_mode;
    var stencil_att = depth_att;
    if (o.stencil_apart) stencil_att.imageView = color_view;
    const info: vc.VkRenderingInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO,
        .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } },
        .layerCount = 1,
        .colorAttachmentCount = 1,
        .pColorAttachments = &color_att,
        .pDepthAttachment = &depth_att,
        .pStencilAttachment = if (o.stencil_apart) &stencil_att else null,
    };
    impl.vkCmdBeginRendering(g.cmd, &info);
    impl.vkCmdEndRendering(g.cmd);
    try g.finish();
    return seen.violations;
}

test "the fake accepts a multisampled color attachment that resolves, with a depth attachment, and records what it began with" {
    try std.testing.expectEqual(@as(u32, 0), try passViolations(.{}));
    reset(.{});
    defer reset(.{});
    var g = try Gfx.init();
    const depth = try g.image(vc.VK_FORMAT_D32_SFLOAT, 1, vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    const v = try g.view(depth, vc.VK_FORMAT_D32_SFLOAT, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    g.transition(depth, vc.VK_IMAGE_ASPECT_DEPTH_BIT, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL);
    var att = attachmentInfo(v, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, vc.VK_ATTACHMENT_LOAD_OP_CLEAR, vc.VK_ATTACHMENT_STORE_OP_STORE);
    att.clearValue = .{ .depthStencil = .{ .depth = 0.5, .stencil = 0 } };
    impl.vkCmdBeginRendering(g.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO, .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } }, .layerCount = 1, .pDepthAttachment = &att });
    impl.vkCmdEndRendering(g.cmd);
    try g.finish();
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
    const rec = seen.pass_log[0];
    try std.testing.expect(rec.depth and !rec.stencil and rec.colors == 0);
    try std.testing.expectEqual(@as(f32, 0.5), rec.depth_clear);
    // the depth plane holds the clear value
    try std.testing.expectEqual(@as(f32, 0.5), @as(f32, @bitCast(imageSubresource(0, 0, 0).?[0..4].*)));
}

test "the fake counts a render pass the port could never make: attachments, layouts, aspects, resolves and samples" {
    const read_only = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
    const Case = struct { name: []const u8, opts: PassOpts };
    const cases = [_]Case{
        .{ .name = "a depth attachment of an image without the depth-stencil usage", .opts = .{ .depth_usage = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT } },
        .{ .name = "a depth attachment layout that is not the image's", .opts = .{ .depth_layout = read_only, .depth_store = vc.VK_ATTACHMENT_STORE_OP_NONE, .depth_load = vc.VK_ATTACHMENT_LOAD_OP_LOAD } },
        .{ .name = "a layout that is neither depth-stencil layout", .opts = .{ .depth_layout = vc.VK_IMAGE_LAYOUT_GENERAL, .depth_image_layout = vc.VK_IMAGE_LAYOUT_GENERAL } },
        .{ .name = "a depth attachment through a stencil-only view", .opts = .{ .depth_aspect = vc.VK_IMAGE_ASPECT_STENCIL_BIT } },
        .{ .name = "clearing a read-only layout", .opts = .{ .depth_layout = read_only, .depth_image_layout = read_only, .depth_store = vc.VK_ATTACHMENT_STORE_OP_NONE } },
        .{ .name = "storing into a read-only layout", .opts = .{ .depth_layout = read_only, .depth_image_layout = read_only, .depth_load = vc.VK_ATTACHMENT_LOAD_OP_LOAD } },
        .{ .name = "a depth load of DONT_CARE", .opts = .{ .depth_load = vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE } },
        .{ .name = "a depth clear value above one", .opts = .{ .depth_clear = 2 } },
        .{ .name = "a depth clear value that is NaN", .opts = .{ .depth_clear = std.math.nan(f32) } },
        .{ .name = "resolving the depth attachment", .opts = .{ .depth_resolve_mode = vc.VK_RESOLVE_MODE_AVERAGE_BIT } },
        .{ .name = "a resolve view with no resolve mode", .opts = .{ .resolve_mode = vc.VK_RESOLVE_MODE_NONE } },
        .{ .name = "a resolve mode with no resolve view", .opts = .{ .resolve_view = false } },
        .{ .name = "a resolve by anything but averaging", .opts = .{ .resolve_mode = vc.VK_RESOLVE_MODE_SAMPLE_ZERO_BIT } },
        .{ .name = "resolving a single-sampled attachment", .opts = .{ .color_samples = 1, .depth_samples = 1 } },
        .{ .name = "resolving into a multisampled image", .opts = .{ .resolve_samples = 4 } },
        .{ .name = "attachments of different sample counts", .opts = .{ .depth_samples = 1 } },
        .{ .name = "a stencil attachment of another view than the depth one", .opts = .{ .stencil_apart = true } },
    };
    for (cases) |case| {
        const violations = try passViolations(case.opts);
        try expectViolated(std.debug.print, case.name, violations);
    }
}

/// What a pipeline and the pass it draws in are made of; the defaults are a valid pair.
const DrawOpts = struct {
    pipe_samples: u32 = 4,
    pipe_depth_format: vc.VkFormat = vc.VK_FORMAT_D32_SFLOAT,
    pipe_stencil_format: vc.VkFormat = 0,
    depth_write: bool = true,
    stencil_write: bool = false,
    pass_samples: u32 = 4,
    /// A pass that holds depth read-only (and stencil, when it has any).
    read_only: bool = false,
    /// What a pipeline breaks: a depth bias clamp on a device without the feature, alpha to coverage, no depth-stencil state for a
    /// depth format, a depth test of a format the pipeline does not name, no dynamic stencil reference.
    bias_clamp_without_feature: bool = false,
    alpha_to_coverage: bool = false,
    omit_depth_state: bool = false,
    test_without_format: bool = false,
    static_stencil_reference: bool = false,
};

/// Makes a graphics pipeline of `o`, runs a pass of `o` that draws once with it, and returns the violations.
fn drawViolations(o: DrawOpts) !u32 {
    reset(.{});
    defer reset(.{});
    seen.core_features.depthBiasClamp = @intFromBool(!o.bias_clamp_without_feature);
    var g = try Gfx.init();
    const words = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0 };
    var module: vc.VkShaderModule = null;
    try vk.check(impl.vkCreateShaderModule(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = words.len * 4, .pCode = &words }, null, &module));
    var layout: vc.VkPipelineLayout = null;
    try vk.check(impl.vkCreatePipelineLayout(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO }, null, &layout));
    const stage: vc.VkPipelineShaderStageCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = vc.VK_SHADER_STAGE_VERTEX_BIT, .module = module, .pName = "vs" };
    const color_format = [_]vc.VkFormat{vc.VK_FORMAT_R8G8B8A8_UNORM};
    const rendering: vc.VkPipelineRenderingCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
        .colorAttachmentCount = 1,
        .pColorAttachmentFormats = &color_format,
        .depthAttachmentFormat = o.pipe_depth_format,
        .stencilAttachmentFormat = o.pipe_stencil_format,
    };
    const face: vc.VkStencilOpState = .{ .failOp = vc.VK_STENCIL_OP_KEEP, .passOp = if (o.stencil_write) vc.VK_STENCIL_OP_REPLACE else vc.VK_STENCIL_OP_KEEP, .depthFailOp = vc.VK_STENCIL_OP_KEEP, .compareOp = vc.VK_COMPARE_OP_ALWAYS, .compareMask = 0xFF, .writeMask = 0xFF };
    const depth_state: vc.VkPipelineDepthStencilStateCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        .depthTestEnable = @intFromBool(o.pipe_depth_format != 0 or o.test_without_format),
        .depthWriteEnable = @intFromBool(o.pipe_depth_format != 0 and o.depth_write),
        .depthCompareOp = vc.VK_COMPARE_OP_LESS,
        .stencilTestEnable = @intFromBool(o.pipe_stencil_format != 0),
        .front = face,
        .back = face,
    };
    const no_binding = [_]vc.VkVertexInputBindingDescription{.{}};
    const no_attribute = [_]vc.VkVertexInputAttributeDescription{.{}};
    const vertex_input: vc.VkPipelineVertexInputStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO, .pVertexBindingDescriptions = &no_binding, .pVertexAttributeDescriptions = &no_attribute };
    const assembly: vc.VkPipelineInputAssemblyStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, .topology = vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST };
    const viewport: vc.VkPipelineViewportStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO, .viewportCount = 1, .scissorCount = 1 };
    const raster: vc.VkPipelineRasterizationStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO, .polygonMode = vc.VK_POLYGON_MODE_FILL, .lineWidth = 1, .depthBiasEnable = @intFromBool(o.bias_clamp_without_feature), .depthBiasClamp = if (o.bias_clamp_without_feature) 0.5 else 0 };
    const multisample: vc.VkPipelineMultisampleStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO, .rasterizationSamples = o.pipe_samples, .alphaToCoverageEnable = @intFromBool(o.alpha_to_coverage) };
    const blend_attachment: vc.VkPipelineColorBlendAttachmentState = .{ .colorWriteMask = 0xF };
    const blend: vc.VkPipelineColorBlendStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO, .attachmentCount = 1, .pAttachments = &blend_attachment };
    const dynamic = [_]vc.VkDynamicState{ vc.VK_DYNAMIC_STATE_VIEWPORT, vc.VK_DYNAMIC_STATE_SCISSOR, vc.VK_DYNAMIC_STATE_STENCIL_REFERENCE };
    const dynamic_state: vc.VkPipelineDynamicStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO, .dynamicStateCount = if (o.static_stencil_reference) 2 else dynamic.len, .pDynamicStates = &dynamic };
    const has_depth_state = (o.pipe_depth_format != 0 or o.pipe_stencil_format != 0 or o.test_without_format) and !o.omit_depth_state;
    const create: vc.VkGraphicsPipelineCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .pNext = &rendering,
        .stageCount = 1,
        .pStages = &stage,
        .pVertexInputState = &vertex_input,
        .pInputAssemblyState = &assembly,
        .pViewportState = &viewport,
        .pRasterizationState = &raster,
        .pMultisampleState = &multisample,
        .pDepthStencilState = if (has_depth_state) &depth_state else null,
        .pColorBlendState = &blend,
        .pDynamicState = &dynamic_state,
        .layout = layout,
        .basePipelineIndex = -1,
    };
    var pipeline: vc.VkPipeline = null;
    if (impl.vkCreateGraphicsPipelines(null, null, 1, &create, null, &pipeline) != vc.VK_SUCCESS) return seen.violations;
    if (seen.violations != 0) return seen.violations;

    const color = try g.image(vc.VK_FORMAT_R8G8B8A8_UNORM, o.pass_samples, vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT);
    const depth = try g.image(vc.VK_FORMAT_D32_SFLOAT_S8_UINT, o.pass_samples, vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    const color_view = try g.view(color, vc.VK_FORMAT_R8G8B8A8_UNORM, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const depth_view = try g.view(depth, vc.VK_FORMAT_D32_SFLOAT_S8_UINT, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT);
    const ds_layout: vc.VkImageLayout = if (o.read_only) vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL else vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
    g.transition(color, vc.VK_IMAGE_ASPECT_COLOR_BIT, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    g.transition(depth, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT, ds_layout);
    var color_att = attachmentInfo(color_view, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, vc.VK_ATTACHMENT_LOAD_OP_CLEAR, vc.VK_ATTACHMENT_STORE_OP_STORE);
    color_att.clearValue = .{ .color = .{ .float32 = .{ 0, 0, 0, 1 } } };
    const load: vc.VkAttachmentLoadOp = if (o.read_only) vc.VK_ATTACHMENT_LOAD_OP_LOAD else vc.VK_ATTACHMENT_LOAD_OP_CLEAR;
    const store: vc.VkAttachmentStoreOp = if (o.read_only) vc.VK_ATTACHMENT_STORE_OP_NONE else vc.VK_ATTACHMENT_STORE_OP_STORE;
    const depth_att = attachmentInfo(depth_view, ds_layout, load, store);
    const info: vc.VkRenderingInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO,
        .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } },
        .layerCount = 1,
        .colorAttachmentCount = 1,
        .pColorAttachments = &color_att,
        .pDepthAttachment = &depth_att,
        .pStencilAttachment = &depth_att,
    };
    impl.vkCmdBeginRendering(g.cmd, &info);
    impl.vkCmdBindPipeline(g.cmd, vc.VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
    impl.vkCmdSetViewport(g.cmd, 0, 1, &[_]vc.VkViewport{.{ .x = 0, .y = 0, .width = 4, .height = 4, .minDepth = 0, .maxDepth = 1 }});
    impl.vkCmdSetScissor(g.cmd, 0, 1, &[_]vc.VkRect2D{.{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } }});
    impl.vkCmdDraw(g.cmd, 3, 1, 0, 0);
    impl.vkCmdEndRendering(g.cmd);
    try g.finish();
    return seen.violations;
}

test "the fake checks a draw's pipeline against the samples, depth and stencil formats of the pass and what the pass holds read-only" {
    // the pipelines below are made for the combined D32_SFLOAT_S8_UINT format of the pass: both aspects, one format
    const both = vc.VK_FORMAT_D32_SFLOAT_S8_UINT;
    try std.testing.expectEqual(@as(u32, 0), try drawViolations(.{ .pipe_depth_format = both, .pipe_stencil_format = both }));
    try std.testing.expectEqual(@as(u32, 0), try drawViolations(.{ .pipe_depth_format = both, .pipe_stencil_format = both, .depth_write = false, .read_only = true }));
    const misuses = [_]struct { name: []const u8, opts: DrawOpts }{
        .{ .name = "a pipeline of one sample in a pass of four", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .pipe_samples = 1 } },
        .{ .name = "a pipeline of four samples in a pass of one", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .pass_samples = 1 } },
        .{ .name = "a pipeline with no depth format in a pass with depth", .opts = .{ .pipe_depth_format = 0 } },
        .{ .name = "a pipeline with no stencil format in a pass with stencil", .opts = .{ .pipe_depth_format = both } },
        .{ .name = "a pipeline of another depth format", .opts = .{ .pipe_depth_format = vc.VK_FORMAT_D32_SFLOAT, .pipe_stencil_format = both } },
        .{ .name = "a pipeline that writes depth in a pass that holds it read-only", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .read_only = true } },
        .{ .name = "a pipeline that writes stencil in a pass that holds it read-only", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .depth_write = false, .stencil_write = true, .read_only = true } },
    };
    for (misuses) |case| {
        try expectViolated(std.debug.print, case.name, try drawViolations(case.opts));
    }
}

test "the fake counts the image and view creations the port never makes" {
    reset(.{});
    defer reset(.{});
    var g = try Gfx.init();
    const usage = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    // multisampled images: four samples, one 2D level and layer, no storage, no cube, always an attachment
    const Make = struct { samples: u32 = 4, mips: u32 = 1, layers: u32 = 1, usage: u32 = usage, flags: u32 = 0 };
    const cases = [_]Make{
        .{ .samples = 2 },
        .{ .mips = 2 },
        .{ .layers = 2 },
        .{ .usage = usage | vc.VK_IMAGE_USAGE_STORAGE_BIT },
        .{ .flags = vc.VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT },
        .{ .usage = vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT },
    };
    for (cases) |m| {
        seen.violations = 0;
        var im: vc.VkImage = null;
        const info: vc.VkImageCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .flags = m.flags, .imageType = vc.VK_IMAGE_TYPE_2D, .format = vc.VK_FORMAT_R8G8B8A8_UNORM, .extent = .{ .width = 4, .height = 4, .depth = 1 }, .mipLevels = m.mips, .arrayLayers = m.layers, .samples = m.samples, .tiling = vc.VK_IMAGE_TILING_OPTIMAL, .usage = m.usage };
        _ = impl.vkCreateImage(null, &info, null, &im);
        try std.testing.expect(seen.violations > 0);
    }
    // a view of aspects the image lacks, and of a multisampled image as an array
    seen.violations = 0;
    const depth = try g.image(vc.VK_FORMAT_D32_SFLOAT, 4, vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    _ = try g.view(depth, vc.VK_FORMAT_D32_SFLOAT, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
    var stencil_view: vc.VkImageView = null;
    _ = impl.vkCreateImageView(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = depth, .viewType = vc.VK_IMAGE_VIEW_TYPE_2D, .format = vc.VK_FORMAT_D32_SFLOAT, .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_STENCIL_BIT, .levelCount = 1, .layerCount = 1 } }, null, &stencil_view);
    try std.testing.expect(seen.violations > 0);
    seen.violations = 0;
    var array_view: vc.VkImageView = null;
    _ = impl.vkCreateImageView(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = depth, .viewType = vc.VK_IMAGE_VIEW_TYPE_2D_ARRAY, .format = vc.VK_FORMAT_D32_SFLOAT, .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .levelCount = 1, .layerCount = 1 } }, null, &array_view);
    try std.testing.expect(seen.violations > 0);
}

test "the fake counts a pipeline state the port never builds: formats, depth-stencil state, bias clamp, samples, alpha to coverage" {
    const both = vc.VK_FORMAT_D32_SFLOAT_S8_UINT;
    // the pipeline is refused at creation, so these runs end before the pass
    const misuses = [_]struct { name: []const u8, opts: DrawOpts }{
        .{ .name = "two samples", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .pipe_samples = 2 } },
        .{ .name = "a color format as the depth format", .opts = .{ .pipe_depth_format = vc.VK_FORMAT_R8G8B8A8_UNORM } },
        .{ .name = "a stencil format that is not the depth format", .opts = .{ .pipe_depth_format = vc.VK_FORMAT_D32_SFLOAT, .pipe_stencil_format = both } },
        .{ .name = "a stencil format with no stencil plane", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = vc.VK_FORMAT_D32_SFLOAT } },
        .{ .name = "a depth format and no depth-stencil state", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .omit_depth_state = true } },
        .{ .name = "a depth test with no depth format", .opts = .{ .test_without_format = true } },
        .{ .name = "a bias clamp on a device without the feature", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .bias_clamp_without_feature = true } },
        .{ .name = "alpha to coverage of one sample", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .pipe_samples = 1, .alpha_to_coverage = true, .pass_samples = 1 } },
        .{ .name = "a stencil test with a static reference", .opts = .{ .pipe_depth_format = both, .pipe_stencil_format = both, .static_stencil_reference = true } },
    };
    for (misuses) |case| {
        try expectViolated(std.debug.print, case.name, try drawViolations(case.opts));
    }
    // and alpha to coverage of four samples is fine
    try std.testing.expectEqual(@as(u32, 0), try drawViolations(.{ .pipe_depth_format = both, .pipe_stencil_format = both, .alpha_to_coverage = true }));
}

/// A device that writes timestamps, and a command buffer recording, a pool of `queries` queries and a buffer of 64 bytes bound to memory.
const QueryHarness = struct {
    pool: vc.VkQueryPool = null,
    cmd_pool: vc.VkCommandPool = null,
    cmd: vc.VkCommandBuffer = null,
    buffer: vc.VkBuffer = null,
    memory: vc.VkDeviceMemory = null,

    fn init(queries: u32) !QueryHarness {
        var h: QueryHarness = .{};
        try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_TIMESTAMP, .queryCount = queries }, null, &h.pool));
        try vk.check(impl.vkCreateBuffer(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = 64, .usage = vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT }, null, &h.buffer));
        try vk.check(impl.vkAllocateMemory(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = 64 }, null, &h.memory));
        try vk.check(impl.vkBindBufferMemory2(null, 1, &[_]vc.VkBindBufferMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_BUFFER_MEMORY_INFO, .buffer = h.buffer, .memory = h.memory }}));
        try vk.check(impl.vkCreateCommandPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO }, null, &h.cmd_pool));
        try vk.check(impl.vkAllocateCommandBuffers(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = h.cmd_pool, .commandBufferCount = 1 }, &h.cmd));
        try vk.check(impl.vkBeginCommandBuffer(h.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO }));
        return h;
    }

    fn write(h: QueryHarness, query: u32) void {
        impl.vkCmdWriteTimestamp2(h.cmd, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, h.pool, query);
    }

    fn copy(h: QueryHarness, first: u32, count: u32, flags: u32) void {
        impl.vkCmdCopyQueryPoolResults(h.cmd, h.pool, first, count, h.buffer, 0, 8, flags);
    }

    /// Ends the buffer and submits it as serial 1 (it executes at once unless `auto_complete` is off).
    fn submit(h: QueryHarness) !void {
        try vk.check(impl.vkEndCommandBuffer(h.cmd));
        const submit_cmd: vc.VkCommandBufferSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = h.cmd };
        const signal: vc.VkSemaphoreSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .value = 1 };
        const info: vc.VkSubmitInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO_2, .commandBufferInfoCount = 1, .pCommandBufferInfos = &submit_cmd, .signalSemaphoreInfoCount = 1, .pSignalSemaphoreInfos = &signal };
        try vk.check(impl.vkQueueSubmit2(null, 1, &info, null));
    }

    fn deinit(h: QueryHarness) void {
        impl.vkDestroyCommandPool(null, h.cmd_pool, null);
        impl.vkDestroyBuffer(null, h.buffer, null);
        impl.vkFreeMemory(null, h.memory, null);
        impl.vkDestroyQueryPool(null, h.pool, null);
    }
};

const copy_flags = vc.VK_QUERY_RESULT_64_BIT | vc.VK_QUERY_RESULT_WAIT_BIT;

fn timestampDevice() Config {
    const S = struct {
        var devices: [1]Device = undefined;
    };
    var d: adapter.Description = .{};
    d.limits.timestampComputeAndGraphics = 1;
    d.limits.timestampPeriod = 1;
    S.devices[0] = .{ .desc = d };
    return .{ .devices = &S.devices };
}

test "the fake runs reset, write and a waiting copy of timestamps, and a clean run has no violation" {
    reset(timestampDevice());
    defer reset(.{});
    const h = try QueryHarness.init(4);
    impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 2);
    h.write(0);
    h.write(1);
    h.copy(0, 2, copy_flags);
    try h.submit();
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
    try std.testing.expectEqual(@as(u32, 1), seen.query_resets);
    try std.testing.expectEqual(@as(u32, 2), seen.timestamp_writes);
    try std.testing.expectEqual(@as(?u64, 1000), queryValue(0, 0));
    try std.testing.expectEqual(@as(?u64, 2000), queryValue(0, 1));
    try std.testing.expectEqual(@as(?u64, null), queryValue(0, 2));
    try std.testing.expectEqual(vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, seen.timestamp_log[1].?.stage);
    try std.testing.expectEqual(@as(u64, 2000), std.mem.readInt(u64, bufferContents(0).?[8..16], .little));
    try std.testing.expectEqual(@as(u32, 1), seen.query_copies);
    try std.testing.expectEqual(@as(u64, 8), seen.last_copy_stride);
    h.deinit();
    try std.testing.expectEqual(@as(i32, 0), seen.live_query_pools);
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
}

test "the fake counts timestamp misuse as violations" {
    // Each case is a fresh run that does one thing wrong.
    const Case = enum { write_without_reset, write_twice, two_stages, copy_unwritten, copy_without_wait, copy_unaligned, query_out_of_range, destroy_in_flight, reset_inside_rendering };
    for (std.enums.values(Case)) |case| {
        reset(if (case == .destroy_in_flight) blk: {
            var cfg = timestampDevice();
            cfg.auto_complete = false;
            break :blk cfg;
        } else timestampDevice());
        defer reset(.{});
        const h = try QueryHarness.init(2);
        switch (case) {
            .write_without_reset => h.write(0),
            .write_twice => {
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
                h.write(0);
                h.write(0);
            },
            .two_stages => {
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
                impl.vkCmdWriteTimestamp2(h.cmd, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT | vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, h.pool, 0);
            },
            .copy_unwritten => {
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
                h.copy(0, 1, copy_flags);
            },
            .copy_without_wait => {
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
                h.write(0);
                h.copy(0, 1, vc.VK_QUERY_RESULT_64_BIT);
            },
            .copy_unaligned => {
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
                h.write(0);
                impl.vkCmdCopyQueryPoolResults(h.cmd, h.pool, 0, 1, h.buffer, 4, 8, copy_flags);
            },
            .query_out_of_range => {
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 3);
                h.write(2);
            },
            .destroy_in_flight => {
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
                h.write(0);
            },
            .reset_inside_rendering => {
                const info: vc.VkRenderingInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO, .layerCount = 1 };
                impl.vkCmdBeginRendering(h.cmd, &info);
                impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
                impl.vkCmdEndRendering(h.cmd);
            },
        }
        try h.submit();
        if (case == .destroy_in_flight) {
            impl.vkDestroyQueryPool(null, h.pool, null);
            try std.testing.expectEqual(@as(u32, 1), seen.violations);
            config.counter_value = 1;
            syncExecute();
            impl.vkDestroyCommandPool(null, h.cmd_pool, null);
            impl.vkDestroyBuffer(null, h.buffer, null);
            impl.vkFreeMemory(null, h.memory, null);
            continue;
        }
        try std.testing.expect(seen.violations >= 1);
        h.deinit();
    }
}

test "the fake counts a pool the device cannot write timestamps to, or of another type, as a violation, and truncates valid bits" {
    var cfg = timestampDevice();
    reset(cfg);
    defer reset(.{});
    var pool: vc.VkQueryPool = null;
    try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_OCCLUSION, .queryCount = 1 }, null, &pool));
    try std.testing.expectEqual(@as(u32, 1), seen.violations);
    impl.vkDestroyQueryPool(null, pool, null);
    try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_TIMESTAMP, .queryCount = max_queries + 1 }, null, &pool));
    try std.testing.expectEqual(@as(u32, 2), seen.violations);
    impl.vkDestroyQueryPool(null, pool, null);

    var no_ts = timestampDevice();
    const S = struct {
        var devices: [1]Device = undefined;
    };
    S.devices[0] = no_ts.devices[0];
    S.devices[0].desc.limits.timestampComputeAndGraphics = 0;
    no_ts.devices = &S.devices;
    reset(no_ts);
    try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_TIMESTAMP, .queryCount = 1 }, null, &pool));
    try std.testing.expectEqual(@as(u32, 1), seen.violations);
    impl.vkDestroyQueryPool(null, pool, null);

    S.devices[0] = timestampDevice().devices[0];
    S.devices[0].desc.timestamp_valid_bits = 36;
    cfg.devices = &S.devices;
    cfg.timestamp_step = (@as(u64, 1) << 36) + 5;
    reset(cfg);
    const h = try QueryHarness.init(1);
    impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
    h.write(0);
    try h.submit();
    try std.testing.expectEqual(@as(?u64, 5), queryValue(0, 0)); // only the low 36 bits are valid
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
    h.deinit();
}

/// What a test of descriptor writes needs: a pool, a set with one binding of each image-ish descriptor type, a sampled-only image
/// and a storage-capable one with a view each, and a sampler.
const DescriptorHarness = struct {
    set: vc.VkDescriptorSet,
    pool: vc.VkDescriptorPool,
    layout: vc.VkDescriptorSetLayout,
    sampled_image: vc.VkImage,
    storage_image: vc.VkImage,
    sampled_view: vc.VkImageView,
    storage_view: vc.VkImageView,
    sampler: vc.VkSampler,

    fn image(usage: u32, format: vc.VkFormat) !vc.VkImage {
        var im: vc.VkImage = null;
        const info: vc.VkImageCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = vc.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = 4, .height = 4, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = vc.VK_SAMPLE_COUNT_1_BIT,
            .tiling = vc.VK_IMAGE_TILING_OPTIMAL,
            .usage = usage,
        };
        try vk.check(impl.vkCreateImage(null, &info, null, &im));
        return im;
    }

    fn view(im: vc.VkImage, format: vc.VkFormat, aspect: u32) !vc.VkImageView {
        var v: vc.VkImageView = null;
        const info: vc.VkImageViewCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = im,
            .viewType = vc.VK_IMAGE_VIEW_TYPE_2D,
            .format = format,
            .subresourceRange = .{ .aspectMask = aspect, .levelCount = 1, .layerCount = 1 },
        };
        try vk.check(impl.vkCreateImageView(null, &info, null, &v));
        return v;
    }

    fn init() !DescriptorHarness {
        var h: DescriptorHarness = undefined;
        const bindings = [_]vc.VkDescriptorSetLayoutBinding{
            .{ .binding = 0, .descriptorType = vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, .descriptorCount = 1, .stageFlags = vc.VK_SHADER_STAGE_COMPUTE_BIT },
            .{ .binding = 1, .descriptorType = vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .descriptorCount = 1, .stageFlags = vc.VK_SHADER_STAGE_COMPUTE_BIT },
            .{ .binding = 2, .descriptorType = vc.VK_DESCRIPTOR_TYPE_SAMPLER, .descriptorCount = 1, .stageFlags = vc.VK_SHADER_STAGE_COMPUTE_BIT },
        };
        try vk.check(impl.vkCreateDescriptorSetLayout(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, .bindingCount = 3, .pBindings = &bindings }, null, &h.layout));
        const sizes = [_]vc.VkDescriptorPoolSize{
            .{ .type = vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, .descriptorCount = 1 },
            .{ .type = vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .descriptorCount = 1 },
            .{ .type = vc.VK_DESCRIPTOR_TYPE_SAMPLER, .descriptorCount = 1 },
        };
        try vk.check(impl.vkCreateDescriptorPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .flags = vc.VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT, .maxSets = 1, .poolSizeCount = 3, .pPoolSizes = &sizes }, null, &h.pool));
        try vk.check(impl.vkAllocateDescriptorSets(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = h.pool, .descriptorSetCount = 1, .pSetLayouts = &h.layout }, &h.set));
        const rgba = vc.VK_FORMAT_R8G8B8A8_UNORM;
        h.sampled_image = try image(vc.VK_IMAGE_USAGE_SAMPLED_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT, rgba);
        h.storage_image = try image(vc.VK_IMAGE_USAGE_STORAGE_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT, rgba);
        h.sampled_view = try view(h.sampled_image, rgba, vc.VK_IMAGE_ASPECT_COLOR_BIT);
        h.storage_view = try view(h.storage_image, rgba, vc.VK_IMAGE_ASPECT_COLOR_BIT);
        try vk.check(impl.vkCreateSampler(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO, .maxLod = 1 }, null, &h.sampler));
        return h;
    }

    fn deinit(h: DescriptorHarness) void {
        impl.vkDestroySampler(null, h.sampler, null);
        h.deinitRest();
    }

    fn deinitRest(h: DescriptorHarness) void {
        impl.vkDestroyImageView(null, h.sampled_view, null);
        impl.vkDestroyImageView(null, h.storage_view, null);
        impl.vkDestroyImage(null, h.sampled_image, null);
        impl.vkDestroyImage(null, h.storage_image, null);
        _ = impl.vkFreeDescriptorSets(null, h.pool, 1, &h.set);
        impl.vkDestroyDescriptorPool(null, h.pool, null);
        impl.vkDestroyDescriptorSetLayout(null, h.layout, null);
    }

    /// Writes one image or sampler descriptor and returns how many violations it counted.
    fn write(h: DescriptorHarness, binding: u32, kind: vc.VkDescriptorType, info: vc.VkDescriptorImageInfo) u32 {
        const before = seen.violations;
        const w: vc.VkWriteDescriptorSet = .{ .sType = vc.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = h.set, .dstBinding = binding, .descriptorCount = 1, .descriptorType = kind, .pImageInfo = &info };
        impl.vkUpdateDescriptorSets(null, 1, &w, 0, null);
        return seen.violations - before;
    }
};

test "the fake counts an image or sampler descriptor Vulkan forbids and records the good ones" {
    reset(.{});
    defer reset(.{});
    const h = try DescriptorHarness.init();
    defer h.deinit();
    const sampled = vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
    const storage = vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
    const read_only: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    const general: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_GENERAL;

    // Good ones.
    try std.testing.expectEqual(@as(u32, 0), h.write(0, sampled, .{ .imageView = h.sampled_view, .imageLayout = read_only }));
    try std.testing.expectEqual(@as(u32, 0), h.write(1, storage, .{ .imageView = h.storage_view, .imageLayout = general }));
    try std.testing.expectEqual(@as(u32, 0), h.write(2, vc.VK_DESCRIPTOR_TYPE_SAMPLER, .{ .sampler = h.sampler }));
    const slot = setSlot(h.set);
    try std.testing.expectEqual(read_only, descriptorImage(slot, 0).?.layout);
    try std.testing.expectEqual(@as(usize, 1), descriptorImage(slot, 1).?.image);
    try std.testing.expect(descriptorSampler(slot, 2) != null);
    try std.testing.expectEqual(@as(u32, 2), seen.image_descriptor_writes);

    // A sampled image in a layout no shader reads from, a storage image outside GENERAL.
    try std.testing.expectEqual(@as(u32, 1), h.write(0, sampled, .{ .imageView = h.sampled_view, .imageLayout = vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL }));
    try std.testing.expectEqual(@as(u32, 1), h.write(1, storage, .{ .imageView = h.storage_view, .imageLayout = read_only }));
    // An image without the usage the descriptor type needs.
    try std.testing.expectEqual(@as(u32, 1), h.write(0, sampled, .{ .imageView = h.storage_view, .imageLayout = read_only }));
    try std.testing.expectEqual(@as(u32, 1), h.write(1, storage, .{ .imageView = h.sampled_view, .imageLayout = general }));
    // A sampler where an image goes, a view where a sampler goes, and a combined sampler on a sampled image.
    try std.testing.expectEqual(@as(u32, 1), h.write(0, sampled, .{ .imageView = null, .imageLayout = read_only }));
    try std.testing.expectEqual(@as(u32, 1), h.write(0, sampled, .{ .sampler = h.sampler, .imageView = h.sampled_view, .imageLayout = read_only }));
    try std.testing.expectEqual(@as(u32, 1), h.write(2, vc.VK_DESCRIPTOR_TYPE_SAMPLER, .{ .sampler = h.sampler, .imageView = h.sampled_view }));
    try std.testing.expectEqual(@as(u32, 1), h.write(2, vc.VK_DESCRIPTOR_TYPE_SAMPLER, .{ .sampler = null }));
    // A descriptor type that is not the binding's.
    try std.testing.expectEqual(@as(u32, 1), h.write(0, storage, .{ .imageView = h.storage_view, .imageLayout = general }));
}

test "the fake counts a view of both depth and stencil in a descriptor" {
    reset(.{});
    defer reset(.{});
    const h = try DescriptorHarness.init();
    defer h.deinit();
    const both = vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT;
    const ds = try DescriptorHarness.image(vc.VK_IMAGE_USAGE_SAMPLED_BIT | vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, vc.VK_FORMAT_D24_UNORM_S8_UINT);
    defer impl.vkDestroyImage(null, ds, null);
    const all_view = try DescriptorHarness.view(ds, vc.VK_FORMAT_D24_UNORM_S8_UINT, both);
    defer impl.vkDestroyImageView(null, all_view, null);
    const depth_view = try DescriptorHarness.view(ds, vc.VK_FORMAT_D24_UNORM_S8_UINT, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    defer impl.vkDestroyImageView(null, depth_view, null);
    const read_only = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
    try std.testing.expectEqual(@as(u32, 1), h.write(0, vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, .{ .imageView = all_view, .imageLayout = read_only })); // VUID-VkDescriptorImageInfo-imageView-01976
    try std.testing.expectEqual(@as(u32, 0), h.write(0, vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, .{ .imageView = depth_view, .imageLayout = read_only }));
}

test "the fake counts a sampled image descriptor of a format the device cannot sample" {
    var props: @FieldType(adapter.Description, "format_props") = .{};
    props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, vc.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT);
    var d = Device{ .desc = .{} };
    d.desc.format_props = props;
    const S = struct {
        var devices: [1]Device = undefined;
    };
    S.devices[0] = d;
    reset(.{ .devices = &S.devices });
    defer reset(.{});
    const h2 = try DescriptorHarness.init();
    defer h2.deinit();
    try std.testing.expectEqual(@as(u32, 1), h2.write(0, vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, .{ .imageView = h2.sampled_view, .imageLayout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL }));
}

test "the fake counts a read of an image descriptor in another layout than the descriptor says, and one whose view or sampler is gone" {
    reset(.{});
    defer reset(.{});
    const h = try DescriptorHarness.init();
    try std.testing.expectEqual(@as(u32, 0), h.write(0, vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, .{ .imageView = h.sampled_view, .imageLayout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL }));
    try std.testing.expectEqual(@as(u32, 0), h.write(1, vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .{ .imageView = h.storage_view, .imageLayout = vc.VK_IMAGE_LAYOUT_GENERAL }));
    try std.testing.expectEqual(@as(u32, 0), h.write(2, vc.VK_DESCRIPTOR_TYPE_SAMPLER, .{ .sampler = h.sampler }));
    // The images are still UNDEFINED: a read finds neither descriptor's layout.
    const li = (@intFromPtr(h.layout) - set_layout_tag) / 8;
    var layout: PipeLayout = .{ .used = true, .count = 1 };
    layout.sets[0] = li;
    var run: Run = .{};
    // The shader only reads its storage image (binding 1): it declares it `NonWritable`.
    var compute_pipeline: FakePipeline = .{};
    compute_pipeline.shader_bindings.declared.set(1);
    imgs[imageIndex(h.sampled_image)].bound = true; // the descriptors name images that have memory
    imgs[imageIndex(h.storage_image)].bound = true;
    run.sets[0] = setSlot(h.set);
    const before = seen.violations;
    try std.testing.expect(!setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT));
    try std.testing.expect(seen.violations > before);

    // Once both images are where the descriptors say, the read is clean (the sampled one is read, so it is not dirty either).
    imgs[imageIndex(h.sampled_image)].layout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    imgs[imageIndex(h.storage_image)].layout = vc.VK_IMAGE_LAYOUT_GENERAL;
    seen.violations = 0;
    try std.testing.expect(setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT));
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
    try std.testing.expectEqual(@as(u32, 2), seen.image_descriptor_reads);

    // A sampled image written and not yet made visible is a hazard for a read.
    imgs[imageIndex(h.sampled_image)].hz[0].w = .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT };
    seen.violations = 0;
    _ = setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT);
    try std.testing.expectEqual(@as(u32, 1), seen.violations);
    imgs[imageIndex(h.sampled_image)].hz[0] = .{};

    // A sampler destroyed while the set still names it, and a view too.
    seen.violations = 0;
    const sampler = h.sampler;
    impl.vkDestroySampler(null, sampler, null);
    try std.testing.expect(!setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT));
    try std.testing.expect(seen.violations > 0);
    seen.violations = 0;
    h.deinitRest();
}

// ---------------------------------------------------------------- the hazard model, driven by raw Vulkan calls

const xfer_write = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT;
const xfer_read = vc.VK_ACCESS_2_TRANSFER_READ_BIT;
const all_commands = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT;
const memory_rw = vc.VK_ACCESS_2_MEMORY_READ_BIT | vc.VK_ACCESS_2_MEMORY_WRITE_BIT;

/// A memory barrier from the scope `src` to the scope `dst`.
fn memBarrier(src: Scope, dst: Scope) vc.VkMemoryBarrier2 {
    return .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2, .srcStageMask = src.stage, .srcAccessMask = src.access, .dstStageMask = dst.stage, .dstAccessMask = dst.access };
}

/// An image barrier from the scope `src` to the scope `dst`, over the whole image, from `old` to `new`.
fn imageBarrier2(im: vc.VkImage, old: vc.VkImageLayout, new: vc.VkImageLayout, src: Scope, dst: Scope) vc.VkImageMemoryBarrier2 {
    return .{
        .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2,
        .srcStageMask = src.stage,
        .srcAccessMask = src.access,
        .dstStageMask = dst.stage,
        .dstAccessMask = dst.access,
        .oldLayout = old,
        .newLayout = new,
        .image = im,
        .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = vc.VK_REMAINING_MIP_LEVELS, .layerCount = vc.VK_REMAINING_ARRAY_LAYERS },
    };
}

/// A buffer barrier from the scope `src` to the scope `dst` over `[offset, offset + size)` of `b`.
fn bufferBarrier(b: vc.VkBuffer, offset: u64, size: u64, src: Scope, dst: Scope) vc.VkBufferMemoryBarrier2 {
    return .{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER_2, .srcStageMask = src.stage, .srcAccessMask = src.access, .dstStageMask = dst.stage, .dstAccessMask = dst.access, .buffer = b, .offset = offset, .size = size };
}

const xfer_w: Scope = .{ .stage = stg.all_transfer, .access = xfer_write };
const xfer_r: Scope = .{ .stage = stg.all_transfer, .access = xfer_read };
const storage_rw: Scope = .{ .stage = stg.compute_shader, .access = vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT };
const storage_w: Scope = .{ .stage = stg.compute_shader, .access = vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT };

/// Raw calls for the hazard tests: memory for a few buffers and images, one recording command buffer, and helpers for the commands
/// a test strings together. Nothing is destroyed (`reset` clears the fake).
const HazardRig = struct {
    memory: vc.VkDeviceMemory = null,
    pool: vc.VkCommandPool = null,
    cmd: vc.VkCommandBuffer = null,
    next: u64 = 0,
    // The compute pipeline of `computeSetup`: one storage buffer at binding 0, one storage image at binding 1.
    set_layout: vc.VkDescriptorSetLayout = null,
    pipe_layout: vc.VkPipelineLayout = null,
    pipeline: vc.VkPipeline = null,
    set: vc.VkDescriptorSet = null,

    fn init() !HazardRig {
        var r: HazardRig = .{};
        try vk.check(impl.vkAllocateMemory(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = 1 << 16 }, null, &r.memory));
        try vk.check(impl.vkCreateCommandPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO }, null, &r.pool));
        try vk.check(impl.vkAllocateCommandBuffers(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = r.pool, .commandBufferCount = 1 }, &r.cmd));
        try vk.check(impl.vkBeginCommandBuffer(r.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO }));
        return r;
    }

    /// A 256-byte buffer for copies, fills and storage.
    fn buffer(r: *HazardRig) !vc.VkBuffer {
        var b: vc.VkBuffer = null;
        const usage = vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT | vc.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
        try vk.check(impl.vkCreateBuffer(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = 256, .usage = usage }, null, &b));
        try vk.check(impl.vkBindBufferMemory2(null, 1, &[_]vc.VkBindBufferMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_BUFFER_MEMORY_INFO, .buffer = b, .memory = r.memory, .memoryOffset = r.next }}));
        r.next += 256;
        return b;
    }

    /// A 4x4 RGBA8 image that copies, clears, storage and attachments can use, bound to the next kilobyte. Its layout is UNDEFINED.
    fn rawImage(r: *HazardRig, format: vc.VkFormat, usage: u32) !vc.VkImage {
        var im: vc.VkImage = null;
        const info: vc.VkImageCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = vc.VK_IMAGE_TYPE_2D,
            .format = format,
            .extent = .{ .width = 4, .height = 4, .depth = 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = vc.VK_SAMPLE_COUNT_1_BIT,
            .tiling = vc.VK_IMAGE_TILING_OPTIMAL,
            .usage = usage,
        };
        try vk.check(impl.vkCreateImage(null, &info, null, &im));
        try vk.check(impl.vkBindImageMemory2(null, 1, &[_]vc.VkBindImageMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO, .image = im, .memory = r.memory, .memoryOffset = r.next }}));
        r.next += 1024;
        return im;
    }

    /// An image in GENERAL, where every later use is inside the transition's second scope.
    fn image(r: *HazardRig) !vc.VkImage {
        const usage = vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_STORAGE_BIT;
        const im = try r.rawImage(vc.VK_FORMAT_R8G8B8A8_UNORM, usage);
        r.barrier(&.{}, &.{}, &.{imageBarrier2(im, vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_GENERAL, .{}, .{ .stage = all_commands, .access = memory_rw })});
        return im;
    }

    fn barrier(r: HazardRig, mem_barriers: []const vc.VkMemoryBarrier2, bufs_: []const vc.VkBufferMemoryBarrier2, images: []const vc.VkImageMemoryBarrier2) void {
        impl.vkCmdPipelineBarrier2(r.cmd, &.{
            .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
            .memoryBarrierCount = @intCast(mem_barriers.len),
            .pMemoryBarriers = if (mem_barriers.len != 0) mem_barriers.ptr else null,
            .bufferMemoryBarrierCount = @intCast(bufs_.len),
            .pBufferMemoryBarriers = if (bufs_.len != 0) bufs_.ptr else null,
            .imageMemoryBarrierCount = @intCast(images.len),
            .pImageMemoryBarriers = if (images.len != 0) images.ptr else null,
        });
    }

    /// A barrier between two scopes (a memory barrier).
    fn between(r: HazardRig, src: Scope, dst: Scope) void {
        r.barrier(&.{memBarrier(src, dst)}, &.{}, &.{});
    }

    fn fill(r: HazardRig, b: vc.VkBuffer, offset: u64, size: u64) void {
        impl.vkCmdFillBuffer(r.cmd, b, offset, size, 7);
    }

    fn copy(r: HazardRig, src: vc.VkBuffer, dst: vc.VkBuffer, src_offset: u64, dst_offset: u64, size: u64) void {
        const region: vc.VkBufferCopy = .{ .srcOffset = src_offset, .dstOffset = dst_offset, .size = size };
        impl.vkCmdCopyBuffer(r.cmd, src, dst, 1, &region);
    }

    fn clear(r: HazardRig, im: vc.VkImage, layout: vc.VkImageLayout) void {
        const zero: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
        const range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 };
        impl.vkCmdClearColorImage(r.cmd, im, layout, &zero, 1, &range);
    }

    /// Reads the whole image into `b`.
    fn readImage(r: HazardRig, im: vc.VkImage, layout: vc.VkImageLayout, b: vc.VkBuffer) void {
        const region: vc.VkBufferImageCopy = .{ .imageSubresource = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .layerCount = 1 }, .imageExtent = .{ .width = 4, .height = 4, .depth = 1 } };
        impl.vkCmdCopyImageToBuffer(r.cmd, im, layout, b, 1, &region);
    }

    /// The compute pipeline over a storage buffer (binding 0) and a storage image (binding 1), whose descriptors name `b` and
    /// `im`. `read_only` has the shader declare both `NonWritable`, as the WGSL emitter does for a `read` binding.
    fn computeSetup(r: *HazardRig, b: vc.VkBuffer, im: vc.VkImage, read_only: bool) !void {
        const decorate = [_]u32{ (4 << 16) | 71, 1, 34, 0, (4 << 16) | 71, 1, 33, 0, (4 << 16) | 71, 2, 34, 0, (4 << 16) | 71, 2, 33, 1 };
        const non_writable = [_]u32{ (3 << 16) | 71, 1, 24, (3 << 16) | 71, 2, 24 };
        var words: [5 + decorate.len + non_writable.len]u32 = undefined;
        words[0..5].* = .{ 0x07230203, 0x00010300, 0, 3, 0 };
        @memcpy(words[5..][0..decorate.len], &decorate);
        const n = 5 + decorate.len + if (read_only) non_writable.len else 0;
        if (read_only) @memcpy(words[5 + decorate.len ..][0..non_writable.len], &non_writable);
        var module: vc.VkShaderModule = null;
        try vk.check(impl.vkCreateShaderModule(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = n * 4, .pCode = &words }, null, &module));
        const bindings = [_]vc.VkDescriptorSetLayoutBinding{
            .{ .binding = 0, .descriptorType = vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = 1, .stageFlags = vc.VK_SHADER_STAGE_COMPUTE_BIT },
            .{ .binding = 1, .descriptorType = vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .descriptorCount = 1, .stageFlags = vc.VK_SHADER_STAGE_COMPUTE_BIT },
        };
        try vk.check(impl.vkCreateDescriptorSetLayout(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, .bindingCount = 2, .pBindings = &bindings }, null, &r.set_layout));
        try vk.check(impl.vkCreatePipelineLayout(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, .setLayoutCount = 1, .pSetLayouts = &r.set_layout }, null, &r.pipe_layout));
        const stage_info: vc.VkPipelineShaderStageCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = vc.VK_SHADER_STAGE_COMPUTE_BIT, .module = module, .pName = "main" };
        try vk.check(impl.vkCreateComputePipelines(null, null, 1, &[_]vc.VkComputePipelineCreateInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .stage = stage_info, .layout = r.pipe_layout }}, null, &r.pipeline));
        const sizes = [_]vc.VkDescriptorPoolSize{ .{ .type = vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = 1 }, .{ .type = vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .descriptorCount = 1 } };
        var dpool: vc.VkDescriptorPool = null;
        try vk.check(impl.vkCreateDescriptorPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1, .poolSizeCount = 2, .pPoolSizes = &sizes }, null, &dpool));
        try vk.check(impl.vkAllocateDescriptorSets(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, .descriptorPool = dpool, .descriptorSetCount = 1, .pSetLayouts = &r.set_layout }, &r.set));
        var view: vc.VkImageView = null;
        try vk.check(impl.vkCreateImageView(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = im, .viewType = vc.VK_IMAGE_VIEW_TYPE_2D, .format = vc.VK_FORMAT_R8G8B8A8_UNORM, .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } }, null, &view));
        const buffer_info: vc.VkDescriptorBufferInfo = .{ .buffer = b, .offset = 0, .range = 256 };
        const image_info: vc.VkDescriptorImageInfo = .{ .imageView = view, .imageLayout = vc.VK_IMAGE_LAYOUT_GENERAL };
        const writes = [_]vc.VkWriteDescriptorSet{
            .{ .sType = vc.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = r.set, .dstBinding = 0, .descriptorCount = 1, .descriptorType = vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .pBufferInfo = &buffer_info },
            .{ .sType = vc.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = r.set, .dstBinding = 1, .descriptorCount = 1, .descriptorType = vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, .pImageInfo = &image_info },
        };
        impl.vkUpdateDescriptorSets(null, 2, &writes, 0, null);
    }

    fn dispatch(r: HazardRig) void {
        impl.vkCmdBindPipeline(r.cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, r.pipeline);
        impl.vkCmdBindDescriptorSets(r.cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, r.pipe_layout, 0, 1, &r.set, 0, null);
        impl.vkCmdDispatch(r.cmd, 1, 1, 1);
    }

    /// Ends the command buffer and submits it (it executes at once); returns the violations counted so far.
    fn submit(r: HazardRig) !u32 {
        try vk.check(impl.vkEndCommandBuffer(r.cmd));
        const submit_cmd: vc.VkCommandBufferSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = r.cmd };
        const signal: vc.VkSemaphoreSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO, .value = 1 };
        const info: vc.VkSubmitInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO_2, .commandBufferInfoCount = 1, .pCommandBufferInfos = &submit_cmd, .signalSemaphoreInfoCount = 1, .pSignalSemaphoreInfos = &signal };
        try vk.check(impl.vkQueueSubmit2(null, 1, &info, null));
        return seen.violations;
    }
};

/// Fills `a`, then reads it with a copy, with `between_barrier` (if any) in between; the violations counted.
fn fillThenCopy(between_barrier: ?vc.VkMemoryBarrier2) !u32 {
    reset(.{});
    defer reset(.{});
    var r = try HazardRig.init();
    const a = try r.buffer();
    const b = try r.buffer();
    r.fill(a, 0, 256);
    if (between_barrier) |mb| r.barrier(&.{mb}, &.{}, &.{});
    r.copy(a, b, 0, 0, 64);
    return r.submit();
}

test "the fake counts a use of a buffer whose last write no barrier made visible, and a barrier that does fixes it" {
    // A fill, a copy, a resolve's query copy or a storage write is a write; the next use needs a barrier.
    try std.testing.expectEqual(@as(u32, 1), try fillThenCopy(null));
    try std.testing.expectEqual(@as(u32, 0), try fillThenCopy(memBarrier(xfer_w, xfer_r)));

    // A write after a write (two copies into one buffer) is a hazard too.
    reset(.{});
    defer reset(.{});
    var r = try HazardRig.init();
    const a = try r.buffer();
    const b = try r.buffer();
    r.copy(a, b, 0, 0, 64);
    r.copy(a, b, 64, 0, 64);
    try std.testing.expectEqual(@as(u32, 1), try r.submit());
}

test "a barrier makes a write visible only to the stages and accesses of its scopes" {
    const Case = struct { name: []const u8, barrier: vc.VkMemoryBarrier2, hazards: u32 };
    const cases = [_]Case{
        .{ .name = "every scope matches", .barrier = memBarrier(xfer_w, xfer_r), .hazards = 0 },
        .{ .name = "all commands and all memory", .barrier = memBarrier(.{ .stage = all_commands, .access = vc.VK_ACCESS_2_MEMORY_WRITE_BIT }, .{ .stage = all_commands, .access = vc.VK_ACCESS_2_MEMORY_READ_BIT }), .hazards = 0 },
        // vkCmdFillBuffer is a CLEAR stage write, a copy is COPY: the groups cover them, COPY alone does not cover the fill
        .{ .name = "the first scope names COPY, the fill is CLEAR", .barrier = memBarrier(.{ .stage = stg.copy, .access = xfer_write }, xfer_r), .hazards = 1 },
        .{ .name = "the first scope names another stage", .barrier = memBarrier(.{ .stage = stg.compute_shader, .access = xfer_write }, xfer_r), .hazards = 1 },
        .{ .name = "the first scope names ALL_GRAPHICS, which holds no transfer stage", .barrier = memBarrier(.{ .stage = vc.VK_PIPELINE_STAGE_2_ALL_GRAPHICS_BIT, .access = xfer_write }, xfer_r), .hazards = 1 },
        .{ .name = "the first scope names another access", .barrier = memBarrier(.{ .stage = stg.all_transfer, .access = xfer_read }, xfer_r), .hazards = 1 },
        .{ .name = "an execution dependency alone (no availability)", .barrier = memBarrier(.{ .stage = stg.all_transfer }, xfer_r), .hazards = 1 },
        .{ .name = "the second scope names another stage", .barrier = memBarrier(xfer_w, .{ .stage = stg.fragment_shader, .access = xfer_read }), .hazards = 1 },
        .{ .name = "the second scope names another access", .barrier = memBarrier(xfer_w, .{ .stage = stg.all_transfer, .access = xfer_write }), .hazards = 1 },
        .{ .name = "the second scope has no access (availability without visibility)", .barrier = memBarrier(xfer_w, .{ .stage = stg.all_transfer }), .hazards = 1 },
    };
    for (cases) |case| {
        const got = try fillThenCopy(case.barrier);
        try expectViolations(std.debug.print, case.name, case.hazards, got);
    }

    // Availability and visibility can come in two barriers, chained by their stages ...
    reset(.{});
    defer reset(.{});
    var r = try HazardRig.init();
    var a = try r.buffer();
    var b = try r.buffer();
    r.fill(a, 0, 256);
    r.between(xfer_w, .{ .stage = stg.compute_shader });
    r.between(.{ .stage = stg.compute_shader }, xfer_r);
    r.copy(a, b, 0, 0, 64);
    try std.testing.expectEqual(@as(u32, 0), try r.submit());

    // ... but a second barrier whose first scope is not the first one's second scope does not continue the chain,
    reset(.{});
    r = try HazardRig.init();
    a = try r.buffer();
    b = try r.buffer();
    r.fill(a, 0, 256);
    r.between(xfer_w, .{ .stage = stg.compute_shader });
    r.between(.{ .stage = stg.fragment_shader }, xfer_r);
    r.copy(a, b, 0, 0, 64);
    try std.testing.expectEqual(@as(u32, 1), try r.submit());

    // and neither do two barriers of one call, which are simultaneous.
    reset(.{});
    r = try HazardRig.init();
    a = try r.buffer();
    b = try r.buffer();
    r.fill(a, 0, 256);
    r.barrier(&.{ memBarrier(xfer_w, .{ .stage = stg.compute_shader }), memBarrier(.{ .stage = stg.compute_shader }, xfer_r) }, &.{}, &.{});
    r.copy(a, b, 0, 0, 64);
    try std.testing.expectEqual(@as(u32, 1), try r.submit());
}

test "a write made visible to more scopes than the model keeps is visible to the last ones' union" {
    // Four scopes that none covers another, then the one a copy reads in: past the room, it widens the fourth instead of being lost.
    reset(.{});
    defer reset(.{});
    var r = try HazardRig.init();
    const a = try r.buffer();
    const b = try r.buffer();
    r.fill(a, 0, 256);
    const others = [_]Scope{
        .{ .stage = stg.fragment_shader, .access = vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT },
        .{ .stage = stg.compute_shader, .access = vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT },
        .{ .stage = stg.vertex_shader, .access = vc.VK_ACCESS_2_UNIFORM_READ_BIT },
        .{ .stage = stg.color_output, .access = vc.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT },
    };
    for (others) |scope| r.between(xfer_w, scope);
    r.between(xfer_w, xfer_r);
    r.copy(a, b, 0, 0, 64);
    try std.testing.expectEqual(@as(u32, 0), try r.submit());
}

test "a barrier covers only the resources it names" {
    // A buffer barrier names its buffer and byte range.
    const Case = struct { name: []const u8, on_b: bool, offset: u64, size: u64, hazards: u32 };
    const cases = [_]Case{
        .{ .name = "the buffer and its range", .on_b = false, .offset = 0, .size = 128, .hazards = 0 },
        .{ .name = "the whole buffer", .on_b = false, .offset = 0, .size = vc.VK_WHOLE_SIZE, .hazards = 0 },
        .{ .name = "another buffer", .on_b = true, .offset = 0, .size = vc.VK_WHOLE_SIZE, .hazards = 1 },
        .{ .name = "other bytes of the buffer", .on_b = false, .offset = 128, .size = 128, .hazards = 1 },
    };
    for (cases) |case| {
        reset(.{});
        var r = try HazardRig.init();
        const a = try r.buffer();
        const b = try r.buffer();
        r.fill(a, 0, 64);
        r.barrier(&.{}, &.{bufferBarrier(if (case.on_b) b else a, case.offset, case.size, xfer_w, xfer_r)}, &.{});
        r.copy(a, b, 0, 128, 64);
        const got = try r.submit();
        try expectViolations(std.debug.print, case.name, case.hazards, got);
    }

    // Bytes that were not written need no barrier.
    reset(.{});
    var r = try HazardRig.init();
    var a = try r.buffer();
    var b = try r.buffer();
    r.fill(a, 0, 64);
    r.copy(a, b, 64, 0, 64);
    try std.testing.expectEqual(@as(u32, 0), try r.submit());

    // An unrelated buffer barrier in the same call as nothing does not hide a missing image dependency: the image is not named.
    const Fix = enum { none, other_buffer, memory, image_barrier, other_image };
    for (std.enums.values(Fix)) |fix| {
        reset(.{});
        r = try HazardRig.init();
        a = try r.buffer();
        b = try r.buffer();
        const im = try r.image();
        const other = try r.image();
        r.clear(im, vc.VK_IMAGE_LAYOUT_GENERAL);
        switch (fix) {
            .none => {},
            .other_buffer => r.barrier(&.{}, &.{bufferBarrier(a, 0, vc.VK_WHOLE_SIZE, xfer_w, xfer_r)}, &.{}),
            .memory => r.between(xfer_w, xfer_r),
            .image_barrier => r.barrier(&.{}, &.{}, &.{imageBarrier2(im, vc.VK_IMAGE_LAYOUT_GENERAL, vc.VK_IMAGE_LAYOUT_GENERAL, xfer_w, xfer_r)}),
            .other_image => r.barrier(&.{}, &.{}, &.{imageBarrier2(other, vc.VK_IMAGE_LAYOUT_GENERAL, vc.VK_IMAGE_LAYOUT_GENERAL, xfer_w, xfer_r)}),
        }
        r.readImage(im, vc.VK_IMAGE_LAYOUT_GENERAL, b);
        const expected: u32 = switch (fix) {
            .memory, .image_barrier => 0,
            else => 1,
        };
        try std.testing.expectEqual(expected, try r.submit());
    }
    reset(.{});
}

test "a write needs an execution dependency on the reads before it, and no memory dependency" {
    const Case = struct { name: []const u8, barrier: ?vc.VkMemoryBarrier2, hazards: u32 };
    const cases = [_]Case{
        .{ .name = "no barrier", .barrier = null, .hazards = 1 },
        .{ .name = "an execution dependency", .barrier = memBarrier(.{ .stage = stg.all_transfer }, .{ .stage = stg.all_transfer }), .hazards = 0 },
        .{ .name = "an execution dependency from the reading stage to the writing stage", .barrier = memBarrier(.{ .stage = stg.copy }, .{ .stage = stg.clear }), .hazards = 0 },
        .{ .name = "from a stage that did not read", .barrier = memBarrier(.{ .stage = stg.compute_shader }, .{ .stage = stg.all_transfer }), .hazards = 1 },
        .{ .name = "to a stage that does not write", .barrier = memBarrier(.{ .stage = stg.all_transfer }, .{ .stage = stg.fragment_shader }), .hazards = 1 },
    };
    for (cases) |case| {
        reset(.{});
        var r = try HazardRig.init();
        const a = try r.buffer();
        const b = try r.buffer();
        r.copy(a, b, 0, 0, 64); // reads a
        if (case.barrier) |mb| r.barrier(&.{mb}, &.{}, &.{});
        r.fill(a, 0, 64); // writes a
        const got = try r.submit();
        try expectViolations(std.debug.print, case.name, case.hazards, got);
    }

    // The same for an image: a copy out of it, then a clear.
    for ([_]bool{ false, true }) |ordered| {
        reset(.{});
        var r = try HazardRig.init();
        const b = try r.buffer();
        const im = try r.image();
        r.readImage(im, vc.VK_IMAGE_LAYOUT_GENERAL, b);
        if (ordered) r.between(.{ .stage = stg.all_transfer }, .{ .stage = stg.all_transfer });
        r.clear(im, vc.VK_IMAGE_LAYOUT_GENERAL);
        try std.testing.expectEqual(@as(u32, if (ordered) 0 else 1), try r.submit());
    }
    reset(.{});
}

test "a layout transition is a write: it waits for what came before and what follows has to be in its second scope" {
    // After a write: the first scope has to cover it.
    const Wait = struct { name: []const u8, src: Scope, hazards: u32 };
    const waits = [_]Wait{
        .{ .name = "the write is in the first scope", .src = xfer_w, .hazards = 0 },
        .{ .name = "no access in the first scope", .src = .{ .stage = stg.all_transfer }, .hazards = 1 },
        .{ .name = "another stage in the first scope", .src = .{ .stage = stg.compute_shader, .access = xfer_write }, .hazards = 1 },
    };
    for (waits) |w| {
        reset(.{});
        var r = try HazardRig.init();
        const b = try r.buffer();
        const im = try r.image();
        r.clear(im, vc.VK_IMAGE_LAYOUT_GENERAL);
        r.barrier(&.{}, &.{}, &.{imageBarrier2(im, vc.VK_IMAGE_LAYOUT_GENERAL, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, w.src, xfer_r)});
        r.readImage(im, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, b);
        const got = try r.submit();
        try expectViolations(std.debug.print, w.name, w.hazards, got);
    }

    // After a read: the first scope has to cover the reading stage.
    for ([_]Scope{ .{ .stage = stg.all_transfer }, .{} }, [_]u32{ 0, 1 }) |src, hazards| {
        reset(.{});
        var r = try HazardRig.init();
        const b = try r.buffer();
        const im = try r.image();
        r.readImage(im, vc.VK_IMAGE_LAYOUT_GENERAL, b);
        r.barrier(&.{}, &.{}, &.{imageBarrier2(im, vc.VK_IMAGE_LAYOUT_GENERAL, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, src, xfer_w)});
        const got = try r.submit();
        if (got != hazards) std.debug.print("after a read, first scope stage {x}: expected {d} found {d} (line {d})\n", .{ src.stage, hazards, got, seen.last_violation_line });
        try std.testing.expectEqual(hazards, got);
    }

    // What follows: inside the second scope, or a hazard.
    for ([_]Scope{ xfer_w, .{ .stage = stg.fragment_shader, .access = vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT } }, [_]u32{ 0, 1 }) |dst, hazards| {
        reset(.{});
        var r = try HazardRig.init();
        const im = try r.image();
        r.barrier(&.{}, &.{}, &.{imageBarrier2(im, vc.VK_IMAGE_LAYOUT_GENERAL, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, .{ .stage = all_commands, .access = memory_rw }, dst)});
        r.clear(im, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
        const got = try r.submit();
        if (got != hazards) std.debug.print("what follows, second scope stage {x}: expected {d} found {d} (line {d})\n", .{ dst.stage, hazards, got, seen.last_violation_line });
        try std.testing.expectEqual(hazards, got);
    }
    reset(.{});
}

test "a storage write marks what it wrote, unless the shader declares the binding NonWritable" {
    const Case = struct { name: []const u8, read_only: bool, second: enum { none, dispatch, read_image }, barrier: ?vc.VkMemoryBarrier2, hazards: u32 };
    const to_storage = memBarrier(storage_w, storage_rw);
    const to_copy = memBarrier(storage_w, xfer_r);
    const cases = [_]Case{
        // a dispatch writes the buffer and the image bound to it; two resources, two violations
        .{ .name = "a read after a storage write", .read_only = false, .second = .read_image, .barrier = null, .hazards = 1 },
        .{ .name = "a read after a storage write, with a barrier", .read_only = false, .second = .read_image, .barrier = to_copy, .hazards = 0 },
        .{ .name = "a dispatch after a storage write", .read_only = false, .second = .dispatch, .barrier = null, .hazards = 2 },
        .{ .name = "a dispatch after a storage write, with a barrier", .read_only = false, .second = .dispatch, .barrier = to_storage, .hazards = 0 },
        .{ .name = "a dispatch after a storage write, with a barrier for another access", .read_only = false, .second = .dispatch, .barrier = memBarrier(storage_w, xfer_r), .hazards = 2 },
        .{ .name = "a read-only shader's reads", .read_only = true, .second = .read_image, .barrier = null, .hazards = 0 },
        .{ .name = "a read-only shader, twice", .read_only = true, .second = .dispatch, .barrier = null, .hazards = 0 },
    };
    for (cases) |case| {
        reset(.{});
        var r = try HazardRig.init();
        const a = try r.buffer();
        const c = try r.buffer();
        const im = try r.image();
        try r.computeSetup(a, im, case.read_only);
        r.dispatch();
        if (case.barrier) |mb| r.barrier(&.{mb}, &.{}, &.{});
        switch (case.second) {
            .none => {},
            .dispatch => r.dispatch(),
            .read_image => r.readImage(im, vc.VK_IMAGE_LAYOUT_GENERAL, c),
        }
        const got = try r.submit();
        try expectViolations(std.debug.print, case.name, case.hazards, got);
    }
    reset(.{});
}

/// A render pass with one color attachment, begun in `r` (the image is set up before it).
fn beginColorPass(r: *HazardRig) !void {
    const usage = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    const im = try r.rawImage(vc.VK_FORMAT_R8G8B8A8_UNORM, usage);
    const into_color = layoutScope(vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    r.barrier(&.{}, &.{}, &.{imageBarrier2(im, vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, .{}, into_color)});
    var v: vc.VkImageView = null;
    try vk.check(impl.vkCreateImageView(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = im, .viewType = vc.VK_IMAGE_VIEW_TYPE_2D, .format = vc.VK_FORMAT_R8G8B8A8_UNORM, .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 } }, null, &v));
    const att = attachmentInfo(v, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, vc.VK_ATTACHMENT_LOAD_OP_CLEAR, vc.VK_ATTACHMENT_STORE_OP_STORE);
    impl.vkCmdBeginRendering(r.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO, .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } }, .layerCount = 1, .colorAttachmentCount = 1, .pColorAttachments = &att });
}

/// A render pass with a depth attachment only (no color), begun in `r`.
fn beginDepthPass(r: *HazardRig) !void {
    const im = try r.rawImage(vc.VK_FORMAT_D32_SFLOAT, vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    const into_depth = layoutScope(vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL);
    var barrier = imageBarrier2(im, vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, .{}, into_depth);
    barrier.subresourceRange.aspectMask = vc.VK_IMAGE_ASPECT_DEPTH_BIT;
    r.barrier(&.{}, &.{}, &.{barrier});
    var v: vc.VkImageView = null;
    try vk.check(impl.vkCreateImageView(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = im, .viewType = vc.VK_IMAGE_VIEW_TYPE_2D, .format = vc.VK_FORMAT_D32_SFLOAT, .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .levelCount = 1, .layerCount = 1 } }, null, &v));
    const att = attachmentInfo(v, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, vc.VK_ATTACHMENT_LOAD_OP_CLEAR, vc.VK_ATTACHMENT_STORE_OP_STORE);
    impl.vkCmdBeginRendering(r.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO, .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } }, .layerCount = 1, .pDepthAttachment = &att });
}

test "a copy, clear, fill, barrier, dispatch or query command inside a render pass is a violation, also in a pass with no color attachment" {
    const Inside = enum { copy, fill, clear, barrier, dispatch, query_reset, query_copy };
    for ([_]bool{ true, false }) |colored| {
        for (std.enums.values(Inside)) |what| {
            reset(timestampDevice());
            var r = try HazardRig.init();
            const a = try r.buffer();
            const b = try r.buffer();
            const im = try r.image();
            try r.computeSetup(a, im, true);
            var queries: vc.VkQueryPool = null;
            try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_TIMESTAMP, .queryCount = 2 }, null, &queries));
            impl.vkCmdResetQueryPool(r.cmd, queries, 0, 2);
            impl.vkCmdWriteTimestamp2(r.cmd, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, queries, 0);
            try std.testing.expectEqual(@as(u32, 0), seen.violations);
            if (colored) try beginColorPass(&r) else try beginDepthPass(&r);
            switch (what) {
                .copy => r.copy(a, b, 0, 0, 64),
                .fill => r.fill(a, 0, 64),
                .clear => r.clear(im, vc.VK_IMAGE_LAYOUT_GENERAL),
                .barrier => r.between(xfer_w, xfer_r),
                .dispatch => r.dispatch(),
                .query_reset => impl.vkCmdResetQueryPool(r.cmd, queries, 0, 2),
                .query_copy => impl.vkCmdCopyQueryPoolResults(r.cmd, queries, 0, 1, a, 0, 8, copy_flags),
            }
            impl.vkCmdEndRendering(r.cmd);
            const got = try r.submit();
            var name_buf: [64]u8 = undefined;
            const name = std.fmt.bufPrint(&name_buf, "{t} in a {s} pass", .{ what, if (colored) "color" else "depth-only" }) catch unreachable;
            try expectViolations(std.debug.print, name, 1, got);
        }
    }
    reset(.{});
}

test "a command that names an object destroyed since it was recorded is a violation, even when its slot was reused" {
    // The handle carries a generation: a new object in the old slot is another handle.
    reset(.{});
    defer reset(.{});
    var r = try HazardRig.init();
    const a = try r.buffer();
    const b = try r.buffer();
    r.fill(a, 0, 64);
    impl.vkDestroyBuffer(null, a, null);
    const again = try r.buffer();
    try std.testing.expectEqual(bufferIndex(a), bufferIndex(again)); // the slot is taken again, first free ...
    try std.testing.expect(a != again); // ... under another handle
    _ = b;
    try std.testing.expectEqual(@as(u32, 1), try r.submit());

    // An image too, through a copy, and a pipeline through a bind.
    reset(.{});
    r = try HazardRig.init();
    const dst = try r.buffer();
    var im = try r.image();
    r.readImage(im, vc.VK_IMAGE_LAYOUT_GENERAL, dst);
    impl.vkDestroyImage(null, im, null);
    im = try r.image();
    try std.testing.expectEqual(@as(u32, 1), try r.submit());

    // A control: nothing destroyed, nothing wrong.
    reset(.{});
    r = try HazardRig.init();
    const x = try r.buffer();
    r.fill(x, 0, 64);
    try std.testing.expectEqual(@as(u32, 0), try r.submit());
}

test "a descriptor that names a buffer destroyed since it was written is a violation when a dispatch uses it" {
    reset(.{});
    defer reset(.{});
    var r = try HazardRig.init();
    const a = try r.buffer();
    const im = try r.image();
    try r.computeSetup(a, im, true);
    impl.vkDestroyBuffer(null, a, null);
    _ = try r.buffer(); // takes the slot
    r.dispatch();
    try std.testing.expectEqual(@as(u32, 1), try r.submit());
}

/// The check of a hazard test that a run found `expected` violations: when it did not, says so through `print` (a `std.debug.print`-style
/// function; the self-test below passes a recorder) and fails.
fn expectViolations(comptime print: anytype, what: []const u8, expected: u32, got: u32) !void {
    if (got == expected) return;
    print("hazard model: {s}: expected {d} violations, found {d}\n", .{ what, expected, got });
    return error.TestExpectedEqual;
}

/// The check of a test that a misuse was counted at least once.
fn expectViolated(comptime print: anytype, what: []const u8, got: u32) !void {
    if (got != 0) return;
    print("the fake did not count: {s}\n", .{what});
    return error.TestExpectedViolation;
}

test "a hazard test that finds another count than it expected fails and says what, one that finds none for a misuse says which" {
    const Sink = struct {
        var line: [128]u8 = undefined;
        var len: usize = 0;
        fn write(comptime fmt: []const u8, args: anytype) void {
            len = (std.fmt.bufPrint(&line, fmt, args) catch unreachable).len;
        }
    };
    try expectViolations(Sink.write, "agreeing", 2, 2);
    try std.testing.expectEqual(@as(usize, 0), Sink.len);
    try std.testing.expectError(error.TestExpectedEqual, expectViolations(Sink.write, "a copy", 1, 3));
    try std.testing.expectEqualStrings("hazard model: a copy: expected 1 violations, found 3\n", Sink.line[0..Sink.len]);
    Sink.len = 0;
    try expectViolated(Sink.write, "counted", 4);
    try std.testing.expectEqual(@as(usize, 0), Sink.len);
    try std.testing.expectError(error.TestExpectedViolation, expectViolated(Sink.write, "a misuse", 0));
    try std.testing.expectEqualStrings("the fake did not count: a misuse\n", Sink.line[0..Sink.len]);
}

test "each layout a test moves an image to has the stage and access it is used in" {
    const transfer_src = layoutScope(vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
    try std.testing.expectEqual(stg.all_transfer, transfer_src.stage);
    try std.testing.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_READ_BIT), transfer_src.access);
    const sampled = layoutScope(vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL);
    try std.testing.expectEqual(stg.fragment_shader | stg.compute_shader, sampled.stage);
    try std.testing.expectEqual(@as(u64, vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT), sampled.access);
}

test "the fake clears the depth plane of a 16-bit depth format" {
    reset(.{});
    defer reset(.{});
    var g = try Gfx.init();
    const depth = try g.image(vc.VK_FORMAT_D16_UNORM, 1, vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    const v = try g.view(depth, vc.VK_FORMAT_D16_UNORM, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    g.transition(depth, vc.VK_IMAGE_ASPECT_DEPTH_BIT, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL);
    var att = attachmentInfo(v, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL, vc.VK_ATTACHMENT_LOAD_OP_CLEAR, vc.VK_ATTACHMENT_STORE_OP_STORE);
    att.clearValue = .{ .depthStencil = .{ .depth = 0.5, .stencil = 0 } };
    impl.vkCmdBeginRendering(g.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO, .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } }, .layerCount = 1, .pDepthAttachment = &att });
    impl.vkCmdEndRendering(g.cmd);
    try g.finish();
    try std.testing.expectEqual(@as(u32, 0), seen.violations);
    try std.testing.expectEqual(@as(u16, 32768), @as(u16, @bitCast(imageSubresource(0, 0, 0).?[0..2].*)));
}

test "the fake resolves a multisampled attachment of a format it does not average to the sample they all agree on" {
    try std.testing.expectEqual(@as(u32, 0), try passViolations(.{ .color_format = vc.VK_FORMAT_R32_SFLOAT }));
}
