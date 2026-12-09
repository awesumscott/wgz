//! A software Vulkan for the port's unit tests: the entry points the port calls, answering from a `Config`. The whole instance,
//! adapter, device, memory, buffer and queue stack runs against it with no driver, so refcount teardown, selection over several
//! devices, rejection paths, device loss, copies, mapping, window surfaces and swapchains are tested without a GPU. It checks each
//! call against Vulkan's rules (the layouts, usages, formats and aspects), expands the stages and accesses of every use and barrier
//! for the hazard kernel (`fake/hazard.zig`), and runs what executes on the shared software GPU (`fake/gpu.zig`), which keeps the
//! memory, the logs tests read and the violation count. A submission's recorded commands execute when the timeline counter reaches
//! its serial (at once unless `auto_complete` is off, which leaves the counter to the test), and destroying, freeing or resetting
//! what an unfinished submission uses is counted as a violation. A `vkQueueSubmit` (the 1.1 path's, which signals no timeline) takes
//! the serial after the last one submitted, and its fence signals when the counter reaches it. Each device answers as the Vulkan version of its description
//! (`api_version`): a Vulkan 1.2 or 1.3 entry point or structure used on a device below that version, or on one whose
//! `vkCreateDevice` did not enable the feature it belongs to (a device on the 1.1 path enables none), is a violation too. Global
//! state, reset by every test; tests run one at a time.
const std = @import("std");
const vk = @import("../vk.zig");
const adapter = @import("adapter.zig");
const gpu = @import("../fake/gpu.zig");
const hal = @import("../hal.zig");
const hazard = @import("../fake/hazard.zig");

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
    /// What `vkWaitSemaphores` and `vkWaitForFences` answer, and `vkGetSemaphoreCounterValue` and `vkGetFenceStatus` when it is
    /// not `SUCCESS`.
    wait_result: vc.VkResult = vc.VK_SUCCESS,
    counter_result: vc.VkResult = vc.VK_SUCCESS,
    /// Called from inside `vkWaitSemaphores` or `vkWaitForFences`, and `vkGetSemaphoreCounterValue` or `vkGetFenceStatus`, to check
    /// what the port holds while it is there.
    on_wait: ?*const fn () void = null,
    on_counter: ?*const fn () void = null,
    /// What `vkGetSemaphoreCounterValue` reports: the last serial the GPU finished.
    counter_value: u64 = 0,
    /// Whether `vkQueueSubmit2` and `vkQueueSubmit` raise the counter to the serial they submit at once (the GPU is infinitely
    /// fast). Off, the test moves `counter_value` itself.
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
    /// What `vkCreateRenderPass` and `vkCreateFramebuffer` answer.
    create_render_pass: vc.VkResult = vc.VK_SUCCESS,
    create_framebuffer: vc.VkResult = vc.VK_SUCCESS,
    /// What `vkCreatePipelineCache` answers; an error makes no cache.
    create_pipeline_cache: vc.VkResult = vc.VK_SUCCESS,
    /// What `vkAcquireNextImageKHR` and `vkQueuePresentKHR` answer, for as long as it is not `SUCCESS`: an error code fails the call;
    /// `SUBOPTIMAL_KHR` lets the call work and then says so. Tests change it between frames.
    acquire_result: vc.VkResult = vc.VK_SUCCESS,
    present_result: vc.VkResult = vc.VK_SUCCESS,
    /// Called from inside `vkAcquireNextImageKHR` and `vkQueuePresentKHR`, to check what the port holds while it is there.
    on_acquire: ?*const fn () void = null,
    on_present: ?*const fn () void = null,
    /// How many images the driver makes beyond the count a swapchain asks for.
    extra_images: u32 = 0,
    /// What `vkCreateFence` and `vkResetFences` answer.
    fence_result: vc.VkResult = vc.VK_SUCCESS,
    /// What `vkQueueWaitIdle` answers (after the queue drained).
    queue_idle_result: vc.VkResult = vc.VK_SUCCESS,
    /// Fails the creation of the binary semaphore with this index (counted from the last `reset`; the timeline is not binary).
    fail_binary_semaphore_at: ?u32 = null,
    /// Called when a dispatch executes, to stand in for the shader: it may read and write what the bound descriptors name
    /// (`descriptorBytes`).
    on_dispatch: ?*const fn (info: *const gpu.Dispatch) void = null,
    /// Called when a draw executes, to stand in for the rasteriser (the fake draws nothing): it sees the state the draw ran with.
    on_draw: ?*const fn (info: *const gpu.Draw) void = null,
    /// How many ticks the fake's clock advances for each timestamp written (the first one reads this value).
    timestamp_step: u64 = 1000,
    /// Answers the `vkAllocateDescriptorSets` calls with these indices (counted from the last `reset`) with `FRAGMENTED_POOL`,
    /// which a driver may give for a pool created with `FREE_DESCRIPTOR_SET` whatever room it has left.
    fragment_set_allocs: []const u32 = &.{},
};

/// The create info of a graphics pipeline, as the fake keeps it for tests to read.
pub const GraphicsRecord = struct {
    stage_count: u32 = 0,
    /// Whether the rasterizer clamps depth (and so does not clip it), which needs `depthClamp`.
    depth_clamp: bool = false,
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
    /// Android 10 and later: a swapchain whose pre-transform is not the surface's current transform is suboptimal at every
    /// acquire and present (the compositor rotates its images).
    transform_suboptimal: bool = false,
};

/// What the fake driver saw.
pub const Seen = struct {
    /// Calls of `vkCmdPushConstants`, and what the last one set.
    pushes: u32 = 0,
    last_push: struct { stages: vc.VkShaderStageFlags = 0, offset: u32 = 0, size: u32 = 0, bytes: [256]u8 = @splat(0) } = .{},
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
    /// Calls of `vkGetSemaphoreCounterValue` and `vkWaitSemaphores`.
    timeline_calls: u32 = 0,
    /// Fences: live now, made, and the calls of `vkGetFenceStatus`.
    live_fences: i32 = 0,
    fence_creates: u32 = 0,
    fence_reads: u32 = 0,
    /// Waits (`vkWaitSemaphores` or `vkWaitForFences`): how many, and the timeout and serial of the last.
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
    /// The descriptor sets and pipelines bound (the dispatches executed are `gpu.log`'s).
    pipeline_binds: u32 = 0,
    set_binds: u32 = 0,
    /// Graphics pipelines made, the last one's create info, and debug labels opened and closed (the draws executed are
    /// `gpu.log`'s).
    graphics_pipeline_creates: u32 = 0,
    last_graphics: GraphicsRecord = .{},
    labels_begun: u32 = 0,
    labels_ended: u32 = 0,
    /// Query pools: live now, made, the create info of the last (type and count), and what executed: queries reset and result
    /// copies (the timestamps written are `gpu.log`'s).
    live_query_pools: i32 = 0,
    /// Pipeline caches: live now and made; the pipelines a seed carried (`fakeCacheData`) at the last creation, null when it had
    /// none; and the pipelines made with a cache and without one.
    live_pipeline_caches: i32 = 0,
    pipeline_cache_creates: u32 = 0,
    last_cache_seed: ?u32 = null,
    pipelines_cached: u32 = 0,
    pipelines_uncached: u32 = 0,
    query_pool_creates: u32 = 0,
    last_query_pool_type: vc.VkQueryType = 0,
    last_query_pool_count: u32 = 0,
    query_resets: u32 = 0,
    /// Occlusion queries begun when their command buffers executed.
    occlusion_queries: u32 = 0,
    query_copies: u32 = 0,
    /// The last result copy: the stride and flags it was made with, the destination offset and how many queries it covered.
    last_copy_stride: u64 = 0,
    last_copy_flags: u32 = 0,
    last_copy_dst_offset: u64 = 0,
    last_copy_queries: u32 = 0,
    /// The last label's text.
    last_label: [32]u8 = @splat(0),
    /// Render pass and framebuffer objects (the 1.1 path's): live now and made, and the passes begun each way.
    live_render_passes: i32 = 0,
    render_pass_creates: u32 = 0,
    live_framebuffers: i32 = 0,
    framebuffer_creates: u32 = 0,
    render_pass_begins: u32 = 0,
    rendering_begins: u32 = 0,
    /// Draws recorded (the draws executed are `gpu.log`'s).
    draw_calls: u32 = 0,
    /// Whether the device enabled Vulkan 1.2's `drawIndirectCount`.
    draw_indirect_count_enabled: bool = false,
    /// Whether the device enabled Vulkan 1.2's `shaderSampledImageArrayNonUniformIndexing`, and `VK_EXT_robustness2` with its
    /// `nullDescriptor` (a null image view in a descriptor is a violation without it).
    non_uniform_indexing_enabled: bool = false,
    null_descriptor_enabled: bool = false,
    /// Whether the device enabled `shaderFloat16` and the 16-bit storage features (Vulkan 1.1 and 1.2's structures, or below
    /// 1.2 `VkPhysicalDevice16BitStorageFeatures` and `VK_KHR_shader_float16_int8`'s), and that extension. A module declaring
    /// `Float16`, `StorageBuffer16BitAccess`, `UniformAndStorageBuffer16BitAccess` or `StorageInputOutput16` without its feature
    /// is a violation.
    float16_enabled: bool = false,
    storage_buffer_16_enabled: bool = false,
    uniform_buffer_16_enabled: bool = false,
    input_output_16_enabled: bool = false,
    float16_int8_extension_enabled: bool = false,
    /// Whether the device enabled `shaderInt64`, and the buffer and shared 64-bit atomics (Vulkan 1.2's structure, or below 1.2
    /// `VK_KHR_shader_atomic_int64`'s), and that extension. A module declaring `Int64` or `Int64Atomics` without its feature is a
    /// violation.
    int64_enabled: bool = false,
    int64_buffer_atomics_enabled: bool = false,
    int64_shared_atomics_enabled: bool = false,
    atomic_int64_extension_enabled: bool = false,
    /// Whether the device enabled `shaderSubgroupExtendedTypes` (Vulkan 1.2's structure, or below 1.2
    /// `VK_KHR_shader_subgroup_extended_types`'s), and that extension. A module with a subgroup operation on an `f16` without it is
    /// a violation.
    subgroup_extended_types_enabled: bool = false,
    subgroup_extended_types_extension_enabled: bool = false,
    /// The subgroup operations the device being used supports (`VkSubgroupFeatureFlags`): a module declaring a `GroupNonUniform`
    /// capability the device lacks is a violation. Subgroup operations are Vulkan 1.1's and enable nothing.
    subgroup_operations: u32 = 0,
    /// Null image descriptors written.
    null_descriptor_writes: u32 = 0,
    /// Indirect draws (calls, not records) and indirect dispatches executed.
    indirect_draws: u32 = 0,
    indirect_dispatches: u32 = 0,
    /// Calls of `vkCmdPipelineBarrier2`, `vkCmdWriteTimestamp2` and `vkQueueSubmit2`, and of `vkCmdPipelineBarrier`.
    sync2_calls: u32 = 0,
    sync1_barriers: u32 = 0,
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

/// The Vulkan version of the device `vkCreateDevice` made last (the fake has one logical device at a time), and of each physical
/// device as `vkGetPhysicalDeviceProperties2` reported it (`Config.devices` may be gone by the time a device is made).
var device_version: u32 = vk.required_version;
var physical_versions: [8]u32 = @splat(vk.required_version);

/// Whether `vkCreateDevice` made the device since the last reset. Tests of raw calls make none: theirs answers as its version alone.
var device_made = false;

/// Counts a violation unless `version` is Vulkan 1.`minor` or later: a call or structure of that version used on an older device.
/// Whether attachment blend `a` reads the fragment shader's second source.
fn readsSecondSource(a: vc.VkPipelineColorBlendAttachmentState) bool {
    for ([_]vc.VkBlendFactor{ a.srcColorBlendFactor, a.dstColorBlendFactor, a.srcAlphaBlendFactor, a.dstAlphaBlendFactor }) |f| switch (f) {
        vc.VK_BLEND_FACTOR_SRC1_COLOR, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC1_COLOR, vc.VK_BLEND_FACTOR_SRC1_ALPHA, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC1_ALPHA => return true,
        else => {},
    };
    return false;
}

fn needs(version: u32, minor: u32, where: std.builtin.SourceLocation) void {
    if (version < vk.makeVersion(1, minor, 0)) gpu.violate(where);
}

/// Counts one violation unless the device is Vulkan 1.`minor` or later and, when `vkCreateDevice` made it, enabled the feature
/// (`enabled`, a `seen.*_enabled`) the call or structure belongs to: a device on the 1.1 path enables none, whatever its version.
fn needsEnabled(minor: u32, enabled: bool, where: std.builtin.SourceLocation) void {
    if (device_version < vk.makeVersion(1, minor, 0) or (device_made and !enabled)) gpu.violate(where);
}

fn traceAttachment(comptime what: []const u8, a: Attachment) void {
    gpu.traceLine("  " ++ what ++ " view={d} layout={d} load={d} store={d} color={any} ds={d}/{d} resolve={?d} mode={d} resolve_layout={d}", .{
        a.view, a.layout, a.load, a.store, a.color.uint32, a.ds.depth, a.ds.stencil, a.resolve, a.resolve_mode, a.resolve_layout,
    });
}

/// Appends the trace lines of `op` (nothing for the commands the trace leaves out), with `run` the state it runs with.
fn traceOp(op: Op, run: *const Run) void {
    if (gpu.trace == null) return;
    switch (op) {
        .begin_rendering => |br| {
            gpu.traceLine("begin {d}x{d} colors={d}", .{ br.width, br.height, br.count });
            for (br.att[0..br.count]) |a| traceAttachment("color", a);
            if (br.depth) |a| traceAttachment("depth", a);
            if (br.stencil) |a| traceAttachment("stencil", a);
        },
        .end_rendering => gpu.traceLine("end", .{}),
        .draw => |d| {
            gpu.traceLine("draw indexed={} count={d} instances={d} first={d} base_vertex={d} first_instance={d} pipeline={?d} sets={any} stencil={d}", .{
                d.indexed, d.count, d.instances, d.first, d.base_vertex, d.first_instance, run.pipeline, run.sets, run.stencil_reference,
            });
            gpu.traceLine("  viewport={any} scissor={any} index={any}", .{ run.viewport, run.scissor, run.index });
            for (run.vertex, 0..) |v, i| if (v) |x| gpu.traceLine("  vertex {d}: buffer={d} offset={d}", .{ i, x.buffer, x.offset });
        },
        .dispatch => |count| gpu.traceLine("dispatch {any} pipeline={?d} sets={any}", .{ count, run.pipeline, run.sets }),
        .draw_indirect => |d| gpu.traceLine("draw indirect indexed={} buffer={d} offset={d} count={d} stride={d}", .{ d.indexed, d.buffer, d.offset, d.count, d.stride }),
        .dispatch_indirect => |d| gpu.traceLine("dispatch indirect buffer={d} offset={d}", .{ d.buffer, d.offset }),
        .barrier => |b| {
            gpu.traceLine("barrier memory={d} buffers={d} images={d}", .{ b.count, b.buf_count, b.image_count });
            for (b.mems[0..b.count]) |m| gpu.traceLine("  memory {any}", .{m});
            for (b.bufs[0..b.buf_count]) |x| gpu.traceLine("  buffer {any}", .{x});
            for (b.images[0..b.image_count]) |x| gpu.traceLine("  image {any}", .{x});
        },
        .reset_queries => |r| gpu.traceLine("reset queries pool={d} first={d} count={d}", .{ r.pool, r.first, r.count }),
        .write_timestamp => |w| gpu.traceLine("timestamp pool={d} query={d} stage={d}", .{ w.pool, w.query, w.stage }),
        .begin_query => |q| gpu.traceLine("begin query pool={d} query={d}", .{ q.pool, q.query }),
        .end_query => |q| gpu.traceLine("end query pool={d} query={d}", .{ q.pool, q.query }),
        .copy_queries => |q| gpu.traceLine("copy queries pool={d} first={d} count={d} dst={d} offset={d} stride={d} flags={d}", .{ q.pool, q.first, q.count, q.dst, q.dst_offset, q.stride, q.flags }),
        else => {},
    }
}

test "the trace logs every attachment, barrier, bound vertex buffer, workgroup count, indirect command and query command, and nothing else" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.heap.page_allocator);
    const saved = gpu.trace;
    defer gpu.trace = saved;
    gpu.trace = &out;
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
    traceOp(.{ .draw_indirect = .{ .indexed = true, .buffer = 5, .offset = 8, .count = 2, .stride = 20 } }, &run);
    traceOp(.{ .dispatch_indirect = .{ .buffer = 5, .offset = 4 } }, &run);
    traceOp(.end_rendering, &run);
    traceOp(.{ .reset_queries = .{ .pool = 1, .first = 2, .count = 3 } }, &run);
    traceOp(.{ .write_timestamp = .{ .pool = 1, .query = 2, .stage = 65536 } }, &run);
    traceOp(.{ .copy_queries = .{ .pool = 1, .first = 2, .count = 3, .dst = 4, .dst_offset = 8, .stride = 8, .flags = 3 } }, &run);
    traceOp(.label_begin, &run);
    const text = out.items;
    for ([_][]const u8{ "begin 8x4 colors=1\n", "  color view=3", "  depth view=3", "  stencil view=3", "barrier memory=1 buffers=1 images=1\n", "  memory ", "  buffer ", "  image ", "draw indexed=false count=3", "  vertex 2: buffer=4 offset=16\n", "dispatch { 2, 1, 1 } pipeline=1", "draw indirect indexed=true buffer=5 offset=8 count=2 stride=20\n", "dispatch indirect buffer=5 offset=4\n", "end\n", "reset queries pool=1 first=2 count=3\n", "timestamp pool=1 query=2 stage=65536\n", "copy queries pool=1 first=2 count=3 dst=4 offset=8 stride=8 flags=3\n" }) |want| {
        try std.testing.expect(std.mem.indexOf(u8, text, want) != null);
    }
    try std.testing.expectEqual(@as(usize, 18), std.mem.count(u8, text, "\n")); // the label added nothing
}

/// Records the fields of a buffer-image copy region that tests look at.
fn noteCopy(r: vc.VkBufferImageCopy) void {
    seen.last_copy_row_length = r.bufferRowLength;
    seen.last_copy_image_height = r.bufferImageHeight;
    seen.last_copy_aspect = r.imageSubresource.aspectMask;
    seen.last_copy_offset = r.bufferOffset;
}

/// The format capabilities the first device reports, copied when a test starts (`Config.devices` is the test's own memory, which
/// can be gone when a later command reads this).
var format_props: @FieldType(adapter.Description, "format_props") = .{};

/// Starts a test with `c` and clears what was seen.
pub fn reset(c: Config) void {
    config = c;
    format_props = if (c.devices.len != 0) c.devices[0].desc.format_props else .{};
    seen = .{};
    gpu.reset();
    device_version = vk.required_version;
    device_made = false;
    physical_versions = @splat(vk.required_version);
    last_serial = 0;
    fences = @splat(.{});
    queued_len = 0;
    for (&cmds) |*cmd| {
        cmd.ops.deinit(std.heap.page_allocator);
        cmd.refs.deinit(std.heap.page_allocator);
        cmd.* = .{};
    }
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
    render_passes = @splat(.{});
    framebuffers = @splat(.{});
    samplers = @splat(.{});
    query_pools = @splat(.{});
    pipeline_caches = @splat(.{});
    ts_clock = 0;
}

/// The fake loader.
/// The fake as the Vulkan backend's source, and no other backend's.
pub fn source() hal.Source {
    return .{ .vulkan = .{ .fake = getter() } };
}

/// The push constant range of pipeline layout `layout`: its size (0 for none) and stages.
pub fn pushRange(layout: vc.VkPipelineLayout) struct { size: u32, stages: vc.VkShaderStageFlags } {
    const l = pipe_layouts[(@intFromPtr(layout) - pipe_layout_tag) / 8];
    std.debug.assert(l.used);
    return .{ .size = l.push_size, .stages = l.push_stages };
}

/// The one device of `startEveryFeature`.
var every_feature_devices: [1]Device = undefined;

/// Starts the fake with one discrete GPU that gives every feature the Vulkan backend reports (timestamps from graphics and compute,
/// every format capability, the extended storage formats), and returns it as the Vulkan source: for a suite outside the port that
/// runs the port on a device no real test machine has (`port.testing`).
pub fn startEveryFeature() hal.Source {
    var d: adapter.Description = .{ .device_type = vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU };
    d.limits.timestampComputeAndGraphics = 1;
    d.limits.timestampPeriod = 1;
    adapter.setName(&d, "fake gpu");
    every_feature_devices = .{.{ .desc = d }};
    reset(.{ .devices = &every_feature_devices });
    return source();
}

test "startEveryFeature's device has the timestamp and format tier features" {
    _ = startEveryFeature();
    defer reset(.{});
    const set = adapter.featuresFor(&every_feature_devices[0].desc);
    try std.testing.expect(set.contains(.texture_formats_tier2) and set.contains(.timestamp_query));
    try std.testing.expectEqual(!@import("builtin").target.abi.isAndroid(), set.contains(.timestamp_query_inside_passes));
}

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

test "a Vulkan 1.2 or 1.3 call or structure on a 1.1 device is a violation, and on a 1.3 device none" {
    for ([_]u32{ vk.makeVersion(1, 1, 0), vk.required_version }) |version| {
        const dev: Device = .{ .desc = .{ .api_version = version } };
        reset(.{ .devices = (&dev)[0..1] });
        defer reset(.{});
        const physical = handle(vc.VkPhysicalDevice, 0x2000);
        var m4: vc.VkPhysicalDeviceMaintenance4Properties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES };
        var v12p: vc.VkPhysicalDeviceVulkan12Properties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES, .pNext = &m4 };
        var drv: vc.VkPhysicalDeviceDriverProperties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES, .pNext = &v12p };
        var props: vc.VkPhysicalDeviceProperties2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &drv };
        impl.vkGetPhysicalDeviceProperties2(physical, &props); // three
        var v13f: vc.VkPhysicalDeviceVulkan13Features = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
        var v12f: vc.VkPhysicalDeviceVulkan12Features = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &v13f };
        var feats: vc.VkPhysicalDeviceFeatures2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &v12f };
        impl.vkGetPhysicalDeviceFeatures2(physical, &feats); // two
        v12f.timelineSemaphore = vc.VK_TRUE;
        v13f.synchronization2 = vc.VK_TRUE;
        const queue_info: vc.VkDeviceQueueCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1 };
        const info: vc.VkDeviceCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .pNext = &v12f, .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue_info };
        var device: vc.VkDevice = null;
        try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkCreateDevice(physical, &info, null, &device)); // two
        var type_info: vc.VkSemaphoreTypeCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO, .semaphoreType = vc.VK_SEMAPHORE_TYPE_TIMELINE };
        const sem_info: vc.VkSemaphoreCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &type_info };
        var timeline: vc.VkSemaphore = null;
        _ = impl.vkCreateSemaphore(device, &sem_info, null, &timeline); // one
        var value: u64 = 0;
        _ = impl.vkGetSemaphoreCounterValue(device, timeline, &value); // one
        _ = impl.vkQueueSubmit2(null, 0, &.{}, null); // one
        impl.vkDestroySemaphore(device, timeline, null);
        impl.vkDestroyDevice(device, null);
        try std.testing.expectEqual(@as(u32, if (version == vk.required_version) 0 else 10), gpu.log.violations);
    }
}

test "a 1.2 or 1.3 call on a 1.3 device that did not enable its feature is a violation, and a binary semaphore type is none" {
    const dev: Device = .{ .desc = .{} };
    reset(.{ .devices = (&dev)[0..1] });
    defer reset(.{});
    const physical = handle(vc.VkPhysicalDevice, 0x2000);
    var props: vc.VkPhysicalDeviceProperties2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2 };
    impl.vkGetPhysicalDeviceProperties2(physical, &props);
    const queue_info: vc.VkDeviceQueueCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1 };
    const info: vc.VkDeviceCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue_info };
    var device: vc.VkDevice = null;
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkCreateDevice(physical, &info, null, &device));
    var binary_type: vc.VkSemaphoreTypeCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO, .semaphoreType = vc.VK_SEMAPHORE_TYPE_BINARY };
    var binary: vc.VkSemaphore = null;
    _ = impl.vkCreateSemaphore(device, &.{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &binary_type }, null, &binary);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    var timeline_type: vc.VkSemaphoreTypeCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO, .semaphoreType = vc.VK_SEMAPHORE_TYPE_TIMELINE };
    var timeline: vc.VkSemaphore = null;
    _ = impl.vkCreateSemaphore(device, &.{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &timeline_type }, null, &timeline); // one
    var value: u64 = 0;
    _ = impl.vkGetSemaphoreCounterValue(device, timeline, &value); // one
    _ = impl.vkQueueSubmit2(null, 0, &.{}, null); // one
    try std.testing.expectEqual(@as(u32, 3), gpu.log.violations);
    impl.vkDestroySemaphore(device, timeline, null);
    impl.vkDestroySemaphore(device, binary, null);
    impl.vkDestroyDevice(device, null);
}

test "a fence signals when the GPU reaches its submission, and one reset or destroyed while that runs is a violation" {
    const dev: Device = .{ .desc = .{} };
    reset(.{ .devices = (&dev)[0..1], .auto_complete = false });
    defer reset(.{});
    const device = handle(vc.VkDevice, 0x3000);
    var fence: vc.VkFence = null;
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkCreateFence(device, &.{ .sType = vc.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO }, null, &fence));
    try std.testing.expectEqual(vc.VK_TIMEOUT, impl.vkWaitForFences(device, 1, &fence, vc.VK_TRUE, 0)); // nothing signals it
    const empty: vc.VkSubmitInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO };
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkQueueSubmit(null, 1, &empty, null));
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkQueueSubmit(null, 1, &empty, fence)); // serial 2
    try std.testing.expectEqual(@as(u64, 2), seen.last_signal);
    try std.testing.expectEqual(vc.VK_NOT_READY, impl.vkGetFenceStatus(device, fence));
    config.counter_value = 1;
    try std.testing.expectEqual(vc.VK_NOT_READY, impl.vkGetFenceStatus(device, fence));
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    _ = impl.vkResetFences(device, 1, &fence); // its submission has not run
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkQueueSubmit(null, 1, &empty, fence)); // serial 3
    impl.vkDestroyFence(device, fence, null);
    try std.testing.expectEqual(@as(u32, 2), gpu.log.violations);
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkCreateFence(device, &.{ .sType = vc.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO }, null, &fence));
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkQueueSubmit(null, 1, &empty, fence)); // serial 4
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkWaitForFences(device, 1, &fence, vc.VK_TRUE, 1000));
    try std.testing.expectEqual(@as(u64, 4), seen.wait_value);
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkGetFenceStatus(device, fence));
    _ = impl.vkResetFences(device, 1, &fence);
    try std.testing.expectEqual(vc.VK_NOT_READY, impl.vkGetFenceStatus(device, fence));
    _ = impl.vkQueueSubmit(null, 1, &empty, fence);
    _ = impl.vkQueueSubmit(null, 1, &empty, fence); // still pending: a violation
    try std.testing.expectEqual(@as(u32, 3), gpu.log.violations);
    config.counter_value = 99;
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkGetFenceStatus(device, fence)); // the GPU ran it
    impl.vkDestroyFence(device, fence, null);
    try std.testing.expectEqual(@as(u32, 3), gpu.log.violations);
    try std.testing.expectEqual(@as(i32, 0), seen.live_fences);
}

test "the fake loader returns null for a name it does not implement or hides" {
    reset(.{});
    try std.testing.expect(lookup("vkNoSuchFunction") == null);
    try std.testing.expect(lookup("vkCreateInstance") != null);
    reset(.{ .hidden = &.{"vkCreateInstance"} });
    defer reset(.{});
    try std.testing.expect(lookup("vkCreateInstance") == null);
}

test "each kind of handle has a range of its own, so a handle of one kind is never taken for another's" {
    const values = @typeInfo(Tag).@"enum".field_values;
    inline for (values, 0..) |a, i| {
        inline for (values[i + 1 ..]) |b| {
            const lo = @min(a, b);
            const hi = @max(a, b);
            try std.testing.expect(hi - lo >= tag_span); // the slots (8 apart) of one kind stay below the next kind's tag
        }
        try std.testing.expect(a + tag_span <= 1 << 32); // below the generation bits (`mkHandle`)
    }
    // The two kinds that once shared a tag.
    _ = startEveryFeature(); // a device that writes timestamps
    defer reset(.{});
    var sem: vc.VkSemaphore = null;
    const sem_info: vc.VkSemaphoreCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkCreateSemaphore(null, &sem_info, null, &sem));
    var pool: vc.VkQueryPool = null;
    const pool_info: vc.VkQueryPoolCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_TIMESTAMP, .queryCount = 2 };
    try std.testing.expectEqual(vc.VK_SUCCESS, impl.vkCreateQueryPool(null, &pool_info, null, &pool));
    try std.testing.expect(@intFromPtr(sem) & 0xFFFF_FFFF != @intFromPtr(pool) & 0xFFFF_FFFF);
    impl.vkDestroyQueryPool(null, pool, null);
    impl.vkDestroySemaphore(null, sem, null);
}

/// How far apart two kinds' tags are at least: room for 128K slots each.
const tag_span = 0x10_0000;

/// Each kind of handle's tag: the base its handles count up from, 8 apart per slot (`handle`, `mkHandle`).
const Tag = enum(usize) {
    memory = 0x10_0000,
    buffer = 0x20_0000,
    cmd = 0x30_0000,
    image = 0x40_0000,
    view = 0x50_0000,
    semaphore = 0x60_0000,
    surface = 0x70_0000,
    swapchain = 0x80_0000,
    shader = 0x90_0000,
    set_layout = 0xA0_0000,
    pipe_layout = 0xB0_0000,
    desc_pool = 0xC0_0000,
    set = 0xD0_0000,
    pipeline = 0xE0_0000,
    sampler = 0xF0_0000,
    fence = 0x100_0000,
    render_pass = 0x110_0000,
    framebuffer = 0x120_0000,
    query_pool = 0x130_0000,
    pipeline_cache = 0x140_0000,
};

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

/// A semaphore a batch waits on, and at which stages.
const SemWait = struct { semaphore: vc.VkSemaphore, stage: u64 };

/// Queues one batch of a submission as serial `signal`: its waits, its command buffers and the binary semaphores it signals.
fn batch(signal: u64, waits: []const SemWait, bufs: []const vc.VkCommandBuffer, binaries: []const vc.VkSemaphore) void {
    if (seen.submits < seen.submit_cmds.len) seen.submit_cmds[seen.submits] = @intCast(bufs.len);
    seen.submits += 1;
    seen.last_submit_cmds = @intCast(bufs.len);
    seen.last_signal = signal;
    last_serial = @max(last_serial, signal);
    var entry: Queued = .{ .serial = signal };
    seen.submit_waits += @intCast(waits.len);
    seen.last_submit_waits = @intCast(waits.len);
    seen.binary_signals += @intCast(binaries.len);
    for (waits) |w| waitBinary(w.semaphore, signal, w.stage);
    for (binaries) |sg| signalBinary(sg, signal);
    for (bufs) |buf| {
        const idx = cmdIndex(buf);
        entry.cmds[entry.n] = idx;
        entry.n += 1;
        cmds[idx].inflight = true;
        for (cmds[idx].ops.items) |op| switch (op) {
            .copy => |cp| {
                gpu.bufs[cp.src].inflight = signal;
                gpu.bufs[cp.dst].inflight = signal;
            },
            .fill => |f| gpu.bufs[f.dst].inflight = signal,
            .barrier => |b| for (b.images[0..b.image_count]) |ib| {
                gpu.imgs[ib.img].inflight = signal;
            },
            .buffer_image => |bi| {
                gpu.bufs[bi.buf].inflight = signal;
                gpu.imgs[bi.img].inflight = signal;
            },
            .image_image => |ii| {
                gpu.imgs[ii.src].inflight = signal;
                gpu.imgs[ii.dst].inflight = signal;
            },
            .clear_image => |cl| gpu.imgs[cl.img].inflight = signal,
            .begin_rendering => |br| {
                for (br.att[0..br.count]) |a| {
                    markViewInflight(a.view, signal);
                    if (a.resolve) |r| markViewInflight(r, signal);
                }
                if (br.depth) |a| markViewInflight(a.view, signal);
                if (br.stencil) |a| markViewInflight(a.view, signal);
                if (br.framebuffer) |f| framebuffers[f].inflight = signal;
            },
            .reset_queries => |q| query_pools[q.pool].inflight = signal,
            .write_timestamp => |q| query_pools[q.pool].inflight = signal,
            .begin_query, .end_query => |q| query_pools[q.pool].inflight = signal,
            .copy_queries => |q| {
                query_pools[q.pool].inflight = signal;
                gpu.bufs[q.dst].inflight = signal;
            },
            .end_rendering, .dispatch, .set_viewport, .set_scissor, .set_stencil_reference, .draw, .label_begin, .label_end => {},
            .draw_indirect => |d| {
                gpu.bufs[d.buffer].inflight = signal;
                if (d.count_buffer) |cb| gpu.bufs[cb].inflight = signal;
            },
            .dispatch_indirect => |d| gpu.bufs[d.buffer].inflight = signal,
            .bind_vertex => |bv| gpu.bufs[bv.buffer].inflight = signal,
            .bind_index => |bi| gpu.bufs[bi.buffer].inflight = signal,
            .bind_pipeline => |bp| pipelines[bp.pipeline].inflight = signal,
            .bind_sets => |bs| for (bs.sets[0..bs.count]) |si| {
                sets[si].inflight = signal;
                for (sets[si].written) |w| {
                    const d = w orelse continue;
                    switch (d) {
                        .buffer => |x| gpu.bufs[x.buffer].inflight = signal,
                        .image => |x| {
                            views[x.view].inflight = signal;
                            gpu.imgs[views[x.view].image].inflight = signal;
                        },
                        .sampler => |x| samplers[x.slot].inflight = signal,
                        .null_image => {},
                    }
                }
            },
        };
    }
    queued[queued_len] = entry;
    queued_len += 1;
    if (config.auto_complete) config.counter_value = @max(config.counter_value, signal);
}

const fence_tag = @backingInt(Tag.fence);

/// A fence: unsignalled until a submission takes it (`serial`), signalled once the GPU finishes that submission.
const Fence = struct {
    used: bool = false,
    /// The serial of the submission that signals it (0: none since it was made or reset).
    serial: u64 = 0,
    /// Made signalled.
    signaled: bool = false,
};

var fences: [64]Fence = @splat(.{});

/// The last serial submitted, which a `vkQueueSubmit` counts on from.
var last_serial: u64 = 0;

fn fenceIndex(h: vc.VkFence) usize {
    return (@intFromPtr(h) - fence_tag) / 8;
}

/// A submission takes `fence`: it signals when serial `serial` completes. A fence still pending or signalled is a violation.
fn submitFence(fence: vc.VkFence, serial: u64) void {
    const f = &fences[fenceIndex(fence)];
    if (f.signaled or f.serial != 0) gpu.violate(@src());
    f.serial = serial;
}

/// Whether `f` is signalled: made so, or its submission completed.
fn fenceSignaled(f: *const Fence) bool {
    return f.signaled or (f.serial != 0 and f.serial <= config.counter_value);
}

/// Whether the submission `f` belongs to has not run yet on a GPU that still runs.
fn fenceRunning(f: *const Fence) bool {
    return !gpu.dead and f.serial > gpu.executed_through;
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
        physical_versions[deviceIndex(physical)] = d.api_version;
        props.*.properties.apiVersion = d.api_version;
        props.*.properties.deviceType = d.device_type;
        props.*.properties.vendorID = d.vendor_id;
        props.*.properties.deviceID = d.device_id;
        props.*.properties.deviceName = d.device_name;
        props.*.properties.driverVersion = std.mem.readInt(u32, d.cache_key[0..4], .little);
        props.*.properties.pipelineCacheUUID = d.cache_key[4..].*;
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
                    needs(d.api_version, 2, @src());
                    const drv: [*c]vc.VkPhysicalDeviceDriverProperties = @ptrCast(@alignCast(node));
                    drv.*.driverName = d.driver_name;
                    drv.*.driverInfo = d.driver_info;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES => {
                    needs(d.api_version, 2, @src());
                    const v12: [*c]vc.VkPhysicalDeviceVulkan12Properties = @ptrCast(@alignCast(node));
                    v12.*.framebufferIntegerColorSampleCounts = d.sample_counts.integer_color;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES => {
                    const sg: [*c]vc.VkPhysicalDeviceSubgroupProperties = @ptrCast(@alignCast(node));
                    sg.*.subgroupSize = d.subgroup.size;
                    sg.*.supportedStages = d.subgroup.stages;
                    sg.*.supportedOperations = d.subgroup.operations;
                    sg.*.quadOperationsInAllStages = @intFromBool(d.subgroup.quad_in_all_stages);
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES => {
                    needs(d.api_version, 3, @src());
                    const v13: [*c]vc.VkPhysicalDeviceVulkan13Properties = @ptrCast(@alignCast(node));
                    v13.*.minSubgroupSize = d.subgroup.min_size;
                    v13.*.maxSubgroupSize = d.subgroup.max_size;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES => {
                    needs(d.api_version, 3, @src());
                    const m4: [*c]vc.VkPhysicalDeviceMaintenance4Properties = @ptrCast(@alignCast(node));
                    m4.*.maxBufferSize = d.max_buffer_size;
                },
                else => {},
            }
        }
    }

    pub fn vkGetPhysicalDeviceFeatures2(physical: vc.VkPhysicalDevice, feats: [*c]vc.VkPhysicalDeviceFeatures2) callconv(.c) void {
        const f = config.devices[deviceIndex(physical)].desc.features;
        const version = config.devices[deviceIndex(physical)].desc.api_version;
        feats.*.features.independentBlend = @intFromBool(f.independent_blend);
        feats.*.features.fragmentStoresAndAtomics = @intFromBool(f.fragment_stores_and_atomics);
        feats.*.features.fullDrawIndexUint32 = @intFromBool(f.full_draw_index_uint32);
        feats.*.features.depthBiasClamp = @intFromBool(f.depth_bias_clamp);
        feats.*.features.robustBufferAccess = @intFromBool(f.robust_buffer_access);
        feats.*.features.samplerAnisotropy = @intFromBool(f.sampler_anisotropy);
        feats.*.features.shaderStorageImageExtendedFormats = @intFromBool(f.shader_storage_image_extended_formats);
        feats.*.features.shaderStorageImageWriteWithoutFormat = @intFromBool(f.shader_storage_image_write_without_format);
        feats.*.features.sampleRateShading = @intFromBool(f.sample_rate_shading);
        feats.*.features.drawIndirectFirstInstance = @intFromBool(f.draw_indirect_first_instance);
        feats.*.features.multiDrawIndirect = @intFromBool(f.multi_draw_indirect);
        feats.*.features.depthClamp = @intFromBool(f.depth_clamp);
        feats.*.features.shaderClipDistance = @intFromBool(f.shader_clip_distance);
        feats.*.features.dualSrcBlend = @intFromBool(f.dual_src_blend);
        feats.*.features.shaderInt64 = @intFromBool(f.shader_int64);
        var node: [*c]const vc.VkBaseInStructure = @ptrCast(@alignCast(feats.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES) needs(version, 3, @src());
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES) {
                const s16: [*c]vc.VkPhysicalDevice16BitStorageFeatures = @ptrCast(@alignCast(@constCast(node)));
                s16.*.storageBuffer16BitAccess = @intFromBool(f.storage_buffer_16bit_access);
                s16.*.uniformAndStorageBuffer16BitAccess = @intFromBool(f.uniform_and_storage_buffer_16bit_access);
                s16.*.storageInputOutput16 = @intFromBool(f.storage_input_output_16);
            }
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES) {
                // Asked of a device below 1.2 only where it has the extension (which the fake offers with `shaderFloat16`).
                _ = gpu.bad(version < vk.makeVersion(1, 2, 0) and !f.shader_float16, @src());
                const f16i8: [*c]vc.VkPhysicalDeviceShaderFloat16Int8Features = @ptrCast(@alignCast(@constCast(node)));
                f16i8.*.shaderFloat16 = @intFromBool(f.shader_float16);
            }
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES) {
                // Asked of a device below 1.2 only where it has the extension (which the fake offers with the atomics).
                _ = gpu.bad(version < vk.makeVersion(1, 2, 0) and !(f.shader_buffer_int64_atomics or f.shader_shared_int64_atomics), @src());
                const a64: [*c]vc.VkPhysicalDeviceShaderAtomicInt64Features = @ptrCast(@alignCast(@constCast(node)));
                a64.*.shaderBufferInt64Atomics = @intFromBool(f.shader_buffer_int64_atomics);
                a64.*.shaderSharedInt64Atomics = @intFromBool(f.shader_shared_int64_atomics);
            }
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_SUBGROUP_EXTENDED_TYPES_FEATURES) {
                // Asked of a device below 1.2 only where it has the extension (which the fake offers with the feature).
                _ = gpu.bad(version < vk.makeVersion(1, 2, 0) and !f.shader_subgroup_extended_types, @src());
                const ext_types: [*c]vc.VkPhysicalDeviceShaderSubgroupExtendedTypesFeatures = @ptrCast(@alignCast(@constCast(node)));
                ext_types.*.shaderSubgroupExtendedTypes = @intFromBool(f.shader_subgroup_extended_types);
            }
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT) {
                // Asked only of a device that has the extension.
                _ = gpu.bad(!f.null_descriptor, @src());
                const r2: [*c]vc.VkPhysicalDeviceRobustness2FeaturesEXT = @ptrCast(@alignCast(@constCast(node)));
                r2.*.nullDescriptor = vc.VK_TRUE;
            }
            if (node.*.sType != vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES) continue;
            needs(version, 2, @src());
            const v12: [*c]vc.VkPhysicalDeviceVulkan12Features = @ptrCast(@alignCast(@constCast(node)));
            v12.*.uniformBufferStandardLayout = @intFromBool(f.uniform_buffer_standard_layout);
            v12.*.drawIndirectCount = @intFromBool(f.draw_indirect_count);
            v12.*.shaderSampledImageArrayNonUniformIndexing = @intFromBool(f.sampled_image_array_non_uniform_indexing);
            v12.*.shaderFloat16 = @intFromBool(f.shader_float16);
            v12.*.shaderBufferInt64Atomics = @intFromBool(f.shader_buffer_int64_atomics);
            v12.*.shaderSharedInt64Atomics = @intFromBool(f.shader_shared_int64_atomics);
            v12.*.shaderSubgroupExtendedTypes = @intFromBool(f.shader_subgroup_extended_types);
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
        // `VK_EXT_robustness2` where the device has its null descriptors (`null_descriptor`), and below Vulkan 1.2
        // `VK_KHR_shader_float16_int8` where it has `shaderFloat16`.
        const desc = config.devices[deviceIndex(physical)].desc;
        var list: [6]vc.VkExtensionProperties = .{ extension("VK_KHR_maintenance1"), undefined, undefined, undefined, undefined, undefined };
        var n: usize = 1;
        if (desc.has_swapchain) {
            list[n] = extension("VK_KHR_swapchain");
            n += 1;
        }
        if (desc.features.null_descriptor) {
            list[n] = extension("VK_EXT_robustness2");
            n += 1;
        }
        if (desc.api_version < vk.makeVersion(1, 2, 0) and desc.features.shader_float16) {
            list[n] = extension(adapter.shader_float16_int8);
            n += 1;
        }
        if (desc.api_version < vk.makeVersion(1, 2, 0) and (desc.features.shader_buffer_int64_atomics or desc.features.shader_shared_int64_atomics)) {
            list[n] = extension(adapter.shader_atomic_int64);
            n += 1;
        }
        if (desc.api_version < vk.makeVersion(1, 2, 0) and desc.features.shader_subgroup_extended_types) {
            list[n] = extension(adapter.shader_subgroup_extended_types);
            n += 1;
        }
        return twoCall(vc.VkExtensionProperties, list[0..n], count, out);
    }

    pub fn vkCreateDevice(physical: vc.VkPhysicalDevice, info: [*c]const vc.VkDeviceCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDevice) callconv(.c) vc.VkResult {
        if (config.create_device != vc.VK_SUCCESS) return config.create_device;
        device_version = physical_versions[deviceIndex(physical)];
        device_made = true;
        seen.subgroup_operations = config.devices[deviceIndex(physical)].desc.subgroup.operations;
        seen.device_extension_count = info.*.enabledExtensionCount;
        seen.device_queue_family = info.*.pQueueCreateInfos[0].queueFamilyIndex;
        // What this device enables of Vulkan 1.2 and 1.3: nothing unless its chain says so.
        inline for (.{ "timeline_semaphore_enabled", "uniform_standard_layout_enabled", "dynamic_rendering_enabled", "synchronization2_enabled", "maintenance4_enabled", "robust_image_access_enabled", "demote_enabled", "zero_init_workgroup_enabled", "draw_indirect_count_enabled", "non_uniform_indexing_enabled", "null_descriptor_enabled", "float16_enabled", "storage_buffer_16_enabled", "uniform_buffer_16_enabled", "input_output_16_enabled", "float16_int8_extension_enabled", "int64_enabled", "int64_buffer_atomics_enabled", "int64_shared_atomics_enabled", "atomic_int64_extension_enabled", "subgroup_extended_types_enabled", "subgroup_extended_types_extension_enabled" }) |name| @field(seen, name) = false;
        var robustness2 = false;
        for (0..info.*.enabledExtensionCount) |k| {
            const name = std.mem.span(info.*.ppEnabledExtensionNames[k]);
            robustness2 = robustness2 or std.mem.eql(u8, name, "VK_EXT_robustness2");
            seen.float16_int8_extension_enabled = seen.float16_int8_extension_enabled or std.mem.eql(u8, name, adapter.shader_float16_int8);
            seen.atomic_int64_extension_enabled = seen.atomic_int64_extension_enabled or std.mem.eql(u8, name, adapter.shader_atomic_int64);
            seen.subgroup_extended_types_extension_enabled = seen.subgroup_extended_types_extension_enabled or std.mem.eql(u8, name, adapter.shader_subgroup_extended_types);
        }
        var node: [*c]const vc.VkBaseInStructure = @ptrCast(@alignCast(info.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            switch (node.*.sType) {
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 => {
                    const f: [*c]const vc.VkPhysicalDeviceFeatures2 = @ptrCast(@alignCast(node));
                    seen.core_features = f.*.features;
                    seen.int64_enabled = f.*.features.shaderInt64 != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES => {
                    needs(device_version, 2, @src());
                    const f: [*c]const vc.VkPhysicalDeviceVulkan12Features = @ptrCast(@alignCast(node));
                    seen.timeline_semaphore_enabled = f.*.timelineSemaphore != 0;
                    seen.uniform_standard_layout_enabled = f.*.uniformBufferStandardLayout != 0;
                    seen.draw_indirect_count_enabled = f.*.drawIndirectCount != 0;
                    seen.non_uniform_indexing_enabled = f.*.shaderSampledImageArrayNonUniformIndexing != 0;
                    seen.float16_enabled = f.*.shaderFloat16 != 0;
                    seen.int64_buffer_atomics_enabled = f.*.shaderBufferInt64Atomics != 0;
                    seen.int64_shared_atomics_enabled = f.*.shaderSharedInt64Atomics != 0;
                    seen.subgroup_extended_types_enabled = f.*.shaderSubgroupExtendedTypes != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_SUBGROUP_EXTENDED_TYPES_FEATURES => {
                    // Core in Vulkan 1.2; below it, the structure of an extension the device enables.
                    _ = gpu.bad(device_version < vk.makeVersion(1, 2, 0) and !seen.subgroup_extended_types_extension_enabled, @src());
                    const f: [*c]const vc.VkPhysicalDeviceShaderSubgroupExtendedTypesFeatures = @ptrCast(@alignCast(node));
                    seen.subgroup_extended_types_enabled = f.*.shaderSubgroupExtendedTypes != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES => {
                    // Core in Vulkan 1.2; below it, the structure of an extension the device enables.
                    _ = gpu.bad(device_version < vk.makeVersion(1, 2, 0) and !seen.atomic_int64_extension_enabled, @src());
                    const f: [*c]const vc.VkPhysicalDeviceShaderAtomicInt64Features = @ptrCast(@alignCast(node));
                    seen.int64_buffer_atomics_enabled = f.*.shaderBufferInt64Atomics != 0;
                    seen.int64_shared_atomics_enabled = f.*.shaderSharedInt64Atomics != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES => {
                    needs(device_version, 2, @src());
                    const f: [*c]const vc.VkPhysicalDeviceVulkan11Features = @ptrCast(@alignCast(node));
                    seen.storage_buffer_16_enabled = f.*.storageBuffer16BitAccess != 0;
                    seen.uniform_buffer_16_enabled = f.*.uniformAndStorageBuffer16BitAccess != 0;
                    seen.input_output_16_enabled = f.*.storageInputOutput16 != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES => {
                    const f: [*c]const vc.VkPhysicalDevice16BitStorageFeatures = @ptrCast(@alignCast(node));
                    seen.storage_buffer_16_enabled = f.*.storageBuffer16BitAccess != 0;
                    seen.uniform_buffer_16_enabled = f.*.uniformAndStorageBuffer16BitAccess != 0;
                    seen.input_output_16_enabled = f.*.storageInputOutput16 != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES => {
                    // Core in Vulkan 1.2; below it, the structure of an extension the device enables.
                    _ = gpu.bad(device_version < vk.makeVersion(1, 2, 0) and !seen.float16_int8_extension_enabled, @src());
                    const f: [*c]const vc.VkPhysicalDeviceShaderFloat16Int8Features = @ptrCast(@alignCast(node));
                    seen.float16_enabled = f.*.shaderFloat16 != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT => {
                    // The structure of an extension the device enables, and has.
                    _ = gpu.bad(!robustness2 or !config.devices[deviceIndex(physical)].desc.features.null_descriptor, @src());
                    const f: [*c]const vc.VkPhysicalDeviceRobustness2FeaturesEXT = @ptrCast(@alignCast(node));
                    seen.null_descriptor_enabled = f.*.nullDescriptor != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES => {
                    needs(device_version, 3, @src());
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
        if (type_info != null and type_info.*.sType == vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO) {
            needsEnabled(2, type_info.*.semaphoreType != vc.VK_SEMAPHORE_TYPE_TIMELINE or seen.timeline_semaphore_enabled, @src());
        }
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
        if (!gpu.dead and (sm.wait_serial > gpu.executed_through or sm.signal_serial > gpu.executed_through)) gpu.violate(@src());
        sm.* = .{};
        seen.live_semaphores -= 1;
    }

    pub fn vkGetSemaphoreCounterValue(_: vc.VkDevice, _: vc.VkSemaphore, out: [*c]u64) callconv(.c) vc.VkResult {
        needsEnabled(2, seen.timeline_semaphore_enabled, @src());
        seen.timeline_calls += 1;
        if (config.on_counter) |f| f();
        if (config.counter_result == vc.VK_ERROR_DEVICE_LOST) gpu.dead = true;
        syncExecute();
        out.* = config.counter_value;
        return config.counter_result;
    }

    pub fn vkWaitSemaphores(_: vc.VkDevice, info: [*c]const vc.VkSemaphoreWaitInfo, timeout: u64) callconv(.c) vc.VkResult {
        needsEnabled(2, seen.timeline_semaphore_enabled, @src());
        seen.timeline_calls += 1;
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
        if (config.wait_result == vc.VK_ERROR_DEVICE_LOST) gpu.dead = true;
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
        const i = for (&gpu.mems, 0..) |*m, i| {
            if (!m.used) break i;
        } else return vc.VK_ERROR_OUT_OF_DEVICE_MEMORY;
        const size: usize = @intCast(info.*.allocationSize);
        gpu.mems[i] = .{ .used = true, .data = std.heap.page_allocator.alloc(u8, size) catch return vc.VK_ERROR_OUT_OF_HOST_MEMORY };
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
        const m = &gpu.mems[memoryIndex(memory)];
        std.debug.assert(m.used);
        for (gpu.bufs) |b| {
            if (b.used and b.bound and b.mem == memoryIndex(memory) and gpu.busy(b.inflight)) gpu.violate(@src());
        }
        for (gpu.imgs) |im| {
            if (im.used and im.bound and im.mem == memoryIndex(memory) and gpu.busy(im.inflight)) gpu.violate(@src());
        }
        if (m.mapped) seen.mapped_memories -= 1;
        std.heap.page_allocator.free(m.data);
        m.* = .{};
        seen.live_memories -= 1;
    }

    pub fn vkMapMemory(_: vc.VkDevice, memory: vc.VkDeviceMemory, _: vc.VkDeviceSize, _: vc.VkDeviceSize, _: vc.VkMemoryMapFlags, out: [*c]?*anyopaque) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const m = &gpu.mems[memoryIndex(memory)];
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
        const i = for (&gpu.bufs, 0..) |*b, i| {
            if (!b.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        if (info.*.size == 0) gpu.violate(@src());
        gpu.bufs[i] = .{ .used = true, .size = info.*.size, .usage = info.*.usage };
        out.* = mkHandle(vc.VkBuffer, .buffer, buffer_tag, i);
        seen.live_buffers += 1;
        seen.buffer_creates += 1;
        seen.last_buffer_size = info.*.size;
        seen.last_buffer_usage = info.*.usage;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyBuffer(_: vc.VkDevice, buffer: vc.VkBuffer, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const b = &gpu.bufs[bufferIndex(buffer)];
        std.debug.assert(b.used);
        if (gpu.busy(b.inflight)) gpu.violate(@src());
        b.segs.deinit(std.heap.page_allocator);
        b.* = .{};
        gpu.retire(.buffer, bufferIndex(buffer));
        seen.live_buffers -= 1;
    }

    pub fn vkGetBufferMemoryRequirements2(_: vc.VkDevice, info: [*c]const vc.VkBufferMemoryRequirementsInfo2, out: [*c]vc.VkMemoryRequirements2) callconv(.c) void {
        const b = gpu.bufs[bufferIndex(info.*.buffer)];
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
            const b = &gpu.bufs[bufferIndex(info.buffer)];
            const m = &gpu.mems[memoryIndex(info.memory)];
            if (gpu.bad(info.memoryOffset + b.size > m.data.len or b.bound, @src())) continue;
            gpu.bindBuffer(bufferIndex(info.buffer), memoryIndex(info.memory), info.memoryOffset);
            seen.last_bind_offset = info.memoryOffset;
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
        if (slot.inflight and !gpu.dead) gpu.violate(@src());
        slot.ops.clearRetainingCapacity();
        slot.refs.clearRetainingCapacity();
        slot.state = .initial;
        slot.rendering = false;
        slot.active_query = null;
        return vc.VK_SUCCESS;
    }

    pub fn vkBeginCommandBuffer(cmd: vc.VkCommandBuffer, _: [*c]const vc.VkCommandBufferBeginInfo) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .initial) gpu.violate(@src());
        slot.state = .recording;
        return vc.VK_SUCCESS;
    }

    pub fn vkEndCommandBuffer(cmd: vc.VkCommandBuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        slot.state = .executable;
        return vc.VK_SUCCESS;
    }

    pub fn vkCmdCopyBuffer(cmd: vc.VkCommandBuffer, src: vc.VkBuffer, dst: vc.VkBuffer, count: u32, regions: [*c]const vc.VkBufferCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .copy = .{ .src = slot.buf(src), .dst = slot.buf(dst), .src_offset = r.srcOffset, .dst_offset = r.dstOffset, .size = r.size } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdFillBuffer(cmd: vc.VkCommandBuffer, dst: vc.VkBuffer, offset: vc.VkDeviceSize, size: vc.VkDeviceSize, value: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .fill = .{ .dst = slot.buf(dst), .offset = offset, .size = size, .value = value } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdPipelineBarrier2(cmd: vc.VkCommandBuffer, info: [*c]const vc.VkDependencyInfo) callconv(.c) void {
        needsEnabled(3, seen.synchronization2_enabled, @src());
        seen.sync2_calls += 1;
        recordBarrier(cmd, info);
    }

    /// The 1.1 path's barrier: recorded as the `vkCmdPipelineBarrier2` of the same barriers, each with the call's stage masks,
    /// widened to the kernel's (`widenStages`), so one rule set judges both.
    pub fn vkCmdPipelineBarrier(cmd: vc.VkCommandBuffer, src_stage: vc.VkPipelineStageFlags, dst_stage: vc.VkPipelineStageFlags, _: vc.VkDependencyFlags, memory_count: u32, memory: [*c]const vc.VkMemoryBarrier, buffer_count: u32, buffers: [*c]const vc.VkBufferMemoryBarrier, image_count: u32, images: [*c]const vc.VkImageMemoryBarrier) callconv(.c) void {
        // Without synchronization2 neither scope may be empty.
        _ = gpu.bad(src_stage == 0 or dst_stage == 0, @src());
        seen.sync1_barriers += 1;
        const src = widenStages(src_stage, true);
        const dst = widenStages(dst_stage, false);
        var mems: [8]vc.VkMemoryBarrier2 = undefined;
        if (memory_count > mems.len) @panic("fake: too many memory barriers in one call");
        for (mems[0..memory_count], 0..) |*o, i| o.* = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2, .srcStageMask = src, .srcAccessMask = widenAccesses(memory[i].srcAccessMask), .dstStageMask = dst, .dstAccessMask = widenAccesses(memory[i].dstAccessMask) };
        var bufs: [8]vc.VkBufferMemoryBarrier2 = undefined;
        if (buffer_count > bufs.len) @panic("fake: too many buffer barriers in one call");
        for (bufs[0..buffer_count], 0..) |*o, i| {
            const b = buffers[i];
            o.* = .{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER_2, .srcStageMask = src, .srcAccessMask = widenAccesses(b.srcAccessMask), .dstStageMask = dst, .dstAccessMask = widenAccesses(b.dstAccessMask), .buffer = b.buffer, .offset = b.offset, .size = b.size };
        }
        var ims: [8]vc.VkImageMemoryBarrier2 = undefined;
        if (image_count > ims.len) @panic("fake: too many image barriers in one call");
        for (ims[0..image_count], 0..) |*o, i| {
            const b = images[i];
            o.* = .{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2, .srcStageMask = src, .srcAccessMask = widenAccesses(b.srcAccessMask), .dstStageMask = dst, .dstAccessMask = widenAccesses(b.dstAccessMask), .oldLayout = b.oldLayout, .newLayout = b.newLayout, .image = b.image, .subresourceRange = b.subresourceRange };
        }
        recordBarrier(cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO, .memoryBarrierCount = memory_count, .pMemoryBarriers = &mems, .bufferMemoryBarrierCount = buffer_count, .pBufferMemoryBarriers = &bufs, .imageMemoryBarrierCount = image_count, .pImageMemoryBarriers = &ims });
    }

    pub fn vkCmdWriteTimestamp(cmd: vc.VkCommandBuffer, stage: vc.VkPipelineStageFlagBits, pool: vc.VkQueryPool, query: u32) callconv(.c) void {
        writeTimestamp(cmd, widenStages(stage, false), pool, query);
    }

    pub fn vkGetPhysicalDeviceFormatProperties(physical: vc.VkPhysicalDevice, f: vc.VkFormat, out: [*c]vc.VkFormatProperties) callconv(.c) void {
        out.* = .{ .optimalTilingFeatures = config.devices[deviceIndex(physical)].desc.format_props.get(f) };
    }

    pub fn vkCreateImage(_: vc.VkDevice, info: [*c]const vc.VkImageCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkImage) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = for (&gpu.imgs, 0..) |*im, i| {
            if (!im.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const ci = info.*;
        const three_d = ci.imageType == vc.VK_IMAGE_TYPE_3D;
        const im: gpu.Img = .{
            .format = ci.format,
            .texel = texelBytes(ci.format),
            .width = ci.extent.width,
            .height = ci.extent.height,
            .depth = if (three_d) ci.extent.depth else 1,
            .mips = ci.mipLevels,
            .layers = ci.arrayLayers,
            .samples = ci.samples,
            .usage = ci.usage,
            .three_d = three_d,
        };
        if (ci.extent.width == 0 or ci.extent.height == 0 or ci.extent.depth == 0 or ci.mipLevels == 0 or ci.arrayLayers == 0) gpu.violate(@src());
        // The fake models one multisampled count, and Vulkan allows a multisampled image one 2D level and layer, no storage and no cube.
        if (ci.samples != vc.VK_SAMPLE_COUNT_1_BIT) {
            _ = gpu.bad(ci.samples != vc.VK_SAMPLE_COUNT_4_BIT or three_d or ci.mipLevels != 1 or ci.arrayLayers != 1, @src());
            _ = gpu.bad(ci.usage & vc.VK_IMAGE_USAGE_STORAGE_BIT != 0 or ci.flags & vc.VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT != 0 or ci.imageType != vc.VK_IMAGE_TYPE_2D, @src());
            _ = gpu.bad(ci.usage & (vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) == 0, @src()); // it is only ever an attachment
        }
        if (ci.initialLayout != vc.VK_IMAGE_LAYOUT_UNDEFINED or ci.tiling != vc.VK_IMAGE_TILING_OPTIMAL) gpu.violate(@src());
        if (three_d and ci.arrayLayers != 1) gpu.violate(@src());
        gpu.createImage(i, im);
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
        const im = &gpu.imgs[imageIndex(image)];
        std.debug.assert(im.used);
        if (gpu.busy(im.inflight) or im.swap) gpu.violate(@src()); // a swapchain's images go with the swapchain
        gpu.destroyImage(imageIndex(image));
        gpu.retire(.image, imageIndex(image));
        seen.live_images -= 1;
    }

    pub fn vkGetImageMemoryRequirements2(_: vc.VkDevice, info: [*c]const vc.VkImageMemoryRequirementsInfo2, out: [*c]vc.VkMemoryRequirements2) callconv(.c) void {
        const im = gpu.imgs[imageIndex(info.*.image)];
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
            const im = &gpu.imgs[imageIndex(info.image)];
            const m = &gpu.mems[memoryIndex(info.memory)];
            if (gpu.bad(info.memoryOffset + im.bytes > m.data.len or im.bound, @src())) continue;
            gpu.bindImage(imageIndex(info.image), memoryIndex(info.memory), info.memoryOffset);
            seen.last_bind_offset = info.memoryOffset;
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
        const im = gpu.imgs[image];
        const r = ci.subresourceRange;
        const mips = if (r.levelCount == vc.VK_REMAINING_MIP_LEVELS) im.mips - r.baseMipLevel else r.levelCount;
        const layers = if (r.layerCount == vc.VK_REMAINING_ARRAY_LAYERS) im.layers - r.baseArrayLayer else r.layerCount;
        if (!im.used or r.baseMipLevel + mips > im.mips or r.baseArrayLayer + layers > im.layers or mips == 0 or layers == 0) gpu.violate(@src());
        if (ci.format != im.format) gpu.violate(@src());
        // A view shows aspects the image has, and a multisampled image only has 2D views.
        _ = gpu.bad(r.aspectMask == 0 or r.aspectMask & ~formatAspects(im.format) != 0, @src());
        _ = gpu.bad(im.samples != 1 and ci.viewType != vc.VK_IMAGE_VIEW_TYPE_2D, @src());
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
        if (gpu.busy(v.inflight)) gpu.violate(@src());
        v.* = .{};
        gpu.retire(.view, viewIndex(view));
        seen.live_views -= 1;
    }

    pub fn vkCmdCopyBufferToImage(cmd: vc.VkCommandBuffer, src: vc.VkBuffer, dst: vc.VkImage, layout: vc.VkImageLayout, count: u32, regions: [*c]const vc.VkBufferImageCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        for (regions[0..count]) |r| noteCopy(r);
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .buffer_image = .{ .to_image = true, .buf = slot.buf(src), .img = slot.img(dst), .layout = layout, .region = r } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdCopyImageToBuffer(cmd: vc.VkCommandBuffer, src: vc.VkImage, layout: vc.VkImageLayout, dst: vc.VkBuffer, count: u32, regions: [*c]const vc.VkBufferImageCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        for (regions[0..count]) |r| noteCopy(r);
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .buffer_image = .{ .to_image = false, .buf = slot.buf(dst), .img = slot.img(src), .layout = layout, .region = r } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdCopyImage(cmd: vc.VkCommandBuffer, src: vc.VkImage, src_layout: vc.VkImageLayout, dst: vc.VkImage, dst_layout: vc.VkImageLayout, count: u32, regions: [*c]const vc.VkImageCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .image_image = .{ .src = slot.img(src), .dst = slot.img(dst), .src_layout = src_layout, .dst_layout = dst_layout, .region = r } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdClearColorImage(cmd: vc.VkCommandBuffer, image: vc.VkImage, layout: vc.VkImageLayout, color: [*c]const vc.VkClearColorValue, count: u32, ranges: [*c]const vc.VkImageSubresourceRange) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        for (ranges[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .clear_image = .{ .img = slot.img(image), .layout = layout, .range = r, .color = color.*, .depth_stencil = false, .ds = .{} } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdClearDepthStencilImage(cmd: vc.VkCommandBuffer, image: vc.VkImage, layout: vc.VkImageLayout, value: [*c]const vc.VkClearDepthStencilValue, count: u32, ranges: [*c]const vc.VkImageSubresourceRange) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        for (ranges[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .clear_image = .{ .img = slot.img(image), .layout = layout, .range = r, .color = .{ .uint32 = .{ 0, 0, 0, 0 } }, .depth_stencil = true, .ds = value.* } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdBeginRendering(cmd: vc.VkCommandBuffer, info: [*c]const vc.VkRenderingInfo) callconv(.c) void {
        needsEnabled(3, seen.dynamic_rendering_enabled, @src());
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording or slot.rendering) gpu.violate(@src());
        slot.rendering = true;
        seen.rendering_begins += 1;
        var op: Op = .{ .begin_rendering = .{ .count = @intCast(info.*.colorAttachmentCount), .width = info.*.renderArea.extent.width, .height = info.*.renderArea.extent.height } };
        if (info.*.layerCount != 1 or info.*.colorAttachmentCount > op.begin_rendering.att.len) gpu.violate(@src());
        const n = @min(info.*.colorAttachmentCount, op.begin_rendering.att.len);
        op.begin_rendering.count = @intCast(n);
        for (0..n) |k| {
            const a = info.*.pColorAttachments[k];
            const out = &op.begin_rendering.att[k];
            out.* = .{ .view = slot.view(a.imageView), .layout = a.imageLayout, .load = a.loadOp, .store = a.storeOp, .color = a.clearValue.color };
            // A resolve names a view and a mode together; the port only averages.
            _ = gpu.bad((a.resolveImageView == null) != (a.resolveMode == vc.VK_RESOLVE_MODE_NONE), @src());
            if (a.resolveImageView != null) {
                out.resolve = slot.view(a.resolveImageView);
                out.resolve_mode = a.resolveMode;
                out.resolve_layout = a.resolveImageLayout;
                _ = gpu.bad(a.resolveMode != vc.VK_RESOLVE_MODE_AVERAGE_BIT, @src());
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
            _ = gpu.bad(a.resolveMode != vc.VK_RESOLVE_MODE_NONE or a.resolveImageView != null or a.loadOp == vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE, @src());
            _ = gpu.bad(a.imageLayout != vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL and !read_only, @src());
            _ = gpu.bad(read_only and (a.loadOp == vc.VK_ATTACHMENT_LOAD_OP_CLEAR or a.storeOp != vc.VK_ATTACHMENT_STORE_OP_NONE), @src());
        }
        if (info.*.pDepthAttachment != null and info.*.pStencilAttachment != null) {
            const dp = info.*.pDepthAttachment.*;
            const sp = info.*.pStencilAttachment.*;
            _ = gpu.bad(dp.imageView != sp.imageView or dp.imageLayout != sp.imageLayout, @src());
        }
        slot.ops.append(std.heap.page_allocator, op) catch @panic("fake: out of memory");
    }

    pub fn vkCmdEndRendering(cmd: vc.VkCommandBuffer) callconv(.c) void {
        needsEnabled(3, seen.dynamic_rendering_enabled, @src());
        endPass(cmd);
    }

    pub fn vkCreateRenderPass(_: vc.VkDevice, info: [*c]const vc.VkRenderPassCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkRenderPass) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        if (config.create_render_pass != vc.VK_SUCCESS) return config.create_render_pass;
        const i = freeSlot(&render_passes) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const ci = info.*;
        // One subpass and no dependencies: the port's barriers come before a pass, and each attachment keeps one layout through it.
        if (gpu.bad(ci.subpassCount != 1 or ci.dependencyCount != 0 or ci.attachmentCount > max_rp_attachments, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        var rp: FakeRenderPass = .{ .used = true, .count = ci.attachmentCount };
        for (ci.pAttachments[0..ci.attachmentCount], rp.attachments[0..ci.attachmentCount]) |a, *o| {
            o.* = a;
            if (a.storeOp == vc.VK_ATTACHMENT_STORE_OP_NONE or a.stencilStoreOp == vc.VK_ATTACHMENT_STORE_OP_NONE) needs(device_version, 3, @src());
            _ = gpu.bad(a.initialLayout != a.finalLayout, @src());
            // A read-only layout is loaded, and stored (which writes nothing there) or, from Vulkan 1.3, not stored.
            if (a.initialLayout == vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL) {
                const aspects = formatAspects(a.format);
                const kept = [_]struct { u32, vc.VkAttachmentLoadOp, vc.VkAttachmentStoreOp }{ .{ vc.VK_IMAGE_ASPECT_DEPTH_BIT, a.loadOp, a.storeOp }, .{ vc.VK_IMAGE_ASPECT_STENCIL_BIT, a.stencilLoadOp, a.stencilStoreOp } };
                for (kept) |k| if (aspects & k[0] != 0) {
                    _ = gpu.bad(k[1] != vc.VK_ATTACHMENT_LOAD_OP_LOAD or k[2] == vc.VK_ATTACHMENT_STORE_OP_DONT_CARE, @src());
                };
            }
        }
        const sub = ci.pSubpasses[0];
        // Every reference names an attachment in the layout it has throughout; the colors and the depth attachment share a sample
        // count; a resolve target is single-sampled, of its multisampled color's format.
        if (gpu.bad(sub.colorAttachmentCount > 8 or sub.inputAttachmentCount != 0 or sub.preserveAttachmentCount != 0 or sub.pipelineBindPoint != vc.VK_PIPELINE_BIND_POINT_GRAPHICS, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        rp.color_count = sub.colorAttachmentCount;
        var samples: ?vc.VkSampleCountFlagBits = null;
        const color_refs: []const vc.VkAttachmentReference = if (sub.colorAttachmentCount == 0) &.{} else sub.pColorAttachments[0..sub.colorAttachmentCount];
        for (color_refs, 0..) |ref, k| {
            if (gpu.bad(!rpRef(&rp, ref), @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            rp.colors[k] = ref;
            const s = rp.attachments[ref.attachment].samples;
            _ = gpu.bad(samples != null and samples.? != s, @src());
            samples = s;
        }
        if (sub.pDepthStencilAttachment != null) {
            const ref = sub.pDepthStencilAttachment.*;
            if (gpu.bad(!rpRef(&rp, ref) or formatAspects(rp.attachments[ref.attachment].format) & vc.VK_IMAGE_ASPECT_COLOR_BIT != 0, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            rp.depth = ref;
            _ = gpu.bad(samples != null and samples.? != rp.attachments[ref.attachment].samples, @src());
        }
        if (sub.pResolveAttachments != null) for (sub.pResolveAttachments[0..sub.colorAttachmentCount], 0..) |ref, k| {
            if (ref.attachment == vc.VK_ATTACHMENT_UNUSED) continue;
            if (gpu.bad(!rpRef(&rp, ref), @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            const target = rp.attachments[ref.attachment];
            const src = rp.attachments[rp.colors[k].attachment];
            _ = gpu.bad(target.samples != vc.VK_SAMPLE_COUNT_1_BIT or src.samples == vc.VK_SAMPLE_COUNT_1_BIT or target.format != src.format, @src());
            rp.resolves[k] = ref;
        };
        render_passes[i] = rp;
        out.* = mkHandle(vc.VkRenderPass, .render_pass, render_pass_tag, i);
        seen.live_render_passes += 1;
        seen.render_pass_creates += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyRenderPass(_: vc.VkDevice, pass: vc.VkRenderPass, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = slotOf(pass, render_pass_tag);
        std.debug.assert(render_passes[i].used);
        render_passes[i] = .{};
        gpu.retire(.render_pass, i);
        seen.live_render_passes -= 1;
    }

    pub fn vkCreateFramebuffer(_: vc.VkDevice, info: [*c]const vc.VkFramebufferCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkFramebuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        if (config.create_framebuffer != vc.VK_SUCCESS) return config.create_framebuffer;
        const i = freeSlot(&framebuffers) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const ci = info.*;
        const rp = &render_passes[slotOf(ci.renderPass, render_pass_tag)];
        if (gpu.bad(!rp.used or ci.attachmentCount != rp.count or ci.layers != 1 or ci.width == 0 or ci.height == 0, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        var fb: FakeFramebuffer = .{ .used = true, .count = ci.attachmentCount, .width = ci.width, .height = ci.height };
        // Each view is live, one subresource at least the framebuffer's size, of its attachment's format and sample count.
        for (ci.pAttachments[0..ci.attachmentCount], rp.attachments[0..rp.count], 0..) |h, a, k| {
            fb.views[k] = h;
            fb.formats[k] = a.format;
            fb.samples[k] = a.samples;
            const v = views[viewIndex(h)];
            const im = gpu.imgs[v.image];
            _ = gpu.bad(!v.used or v.format != a.format or im.samples != a.samples or v.mips != 1 or v.layers != 1 or gpu.mipDim(im.width, v.base_mip) < ci.width or gpu.mipDim(im.height, v.base_mip) < ci.height, @src());
        }
        framebuffers[i] = fb;
        out.* = mkHandle(vc.VkFramebuffer, .framebuffer, framebuffer_tag, i);
        seen.live_framebuffers += 1;
        seen.framebuffer_creates += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyFramebuffer(_: vc.VkDevice, framebuffer: vc.VkFramebuffer, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = slotOf(framebuffer, framebuffer_tag);
        std.debug.assert(framebuffers[i].used);
        if (gpu.busy(framebuffers[i].inflight)) gpu.violate(@src());
        framebuffers[i] = .{};
        gpu.retire(.framebuffer, i);
        seen.live_framebuffers -= 1;
    }

    /// Records the same `begin_rendering` op `vkCmdBeginRendering` does: each attachment with the view the framebuffer binds there,
    /// its subpass layout and ops, and its clear value; the depth and stencil aspects of the depth-stencil attachment as the two
    /// attachments dynamic rendering names, each with its own aspect's clear value.
    pub fn vkCmdBeginRenderPass(cmd: vc.VkCommandBuffer, begin: [*c]const vc.VkRenderPassBeginInfo, contents: vc.VkSubpassContents) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording or slot.rendering) gpu.violate(@src());
        slot.rendering = true;
        seen.render_pass_begins += 1;
        const b = begin.*;
        const rp = render_passes[slot.ref(.render_pass, render_pass_tag, b.renderPass)];
        const fbi = slot.ref(.framebuffer, framebuffer_tag, b.framebuffer);
        const fb = framebuffers[fbi];
        // The framebuffer is compatible with the pass and the render area is all of it.
        const area = b.renderArea;
        var broken = !rp.used or !fb.used or contents != vc.VK_SUBPASS_CONTENTS_INLINE or fb.count != rp.count or area.offset.x != 0 or area.offset.y != 0 or area.extent.width != fb.width or area.extent.height != fb.height;
        if (!broken) for (rp.attachments[0..rp.count], 0..) |a, k| {
            broken = broken or a.format != fb.formats[k] or a.samples != fb.samples[k];
        };
        if (gpu.bad(broken, @src())) return;
        const zero: vc.VkClearValue = .{ .color = .{ .uint32 = .{ 0, 0, 0, 0 } } };
        const clears: []const vc.VkClearValue = if (b.clearValueCount == 0) &.{} else b.pClearValues[0..b.clearValueCount];
        var op: Op = .{ .begin_rendering = .{ .count = @intCast(rp.color_count), .width = area.extent.width, .height = area.extent.height, .framebuffer = fbi } };
        for (rp.colors[0..rp.color_count], op.begin_rendering.att[0..rp.color_count], 0..) |ref, *o, k| {
            const a = rp.attachments[ref.attachment];
            _ = gpu.bad(a.loadOp == vc.VK_ATTACHMENT_LOAD_OP_CLEAR and ref.attachment >= clears.len, @src());
            const clear = if (ref.attachment < clears.len) clears[ref.attachment] else zero;
            o.* = .{ .view = slot.view(fb.views[ref.attachment]), .layout = ref.layout, .load = a.loadOp, .store = a.storeOp, .color = clear.color };
            if (rp.resolves[k]) |r| {
                o.resolve = slot.view(fb.views[r.attachment]);
                o.resolve_mode = vc.VK_RESOLVE_MODE_AVERAGE_BIT;
                o.resolve_layout = r.layout;
            }
        }
        if (rp.depth) |ref| {
            const a = rp.attachments[ref.attachment];
            const clear = if (ref.attachment < clears.len) clears[ref.attachment].depthStencil else zero.depthStencil;
            const aspects = formatAspects(a.format);
            const v = slot.view(fb.views[ref.attachment]);
            const no_color: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
            if (aspects & vc.VK_IMAGE_ASPECT_DEPTH_BIT != 0) op.begin_rendering.depth = .{ .view = v, .layout = ref.layout, .load = a.loadOp, .store = a.storeOp, .color = no_color, .ds = .{ .depth = clear.depth, .stencil = 0 } };
            if (aspects & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0) op.begin_rendering.stencil = .{ .view = v, .layout = ref.layout, .load = a.stencilLoadOp, .store = a.stencilStoreOp, .color = no_color, .ds = .{ .depth = 0, .stencil = clear.stencil } };
            _ = gpu.bad((a.loadOp == vc.VK_ATTACHMENT_LOAD_OP_CLEAR or a.stencilLoadOp == vc.VK_ATTACHMENT_LOAD_OP_CLEAR) and ref.attachment >= clears.len, @src());
        }
        slot.ops.append(std.heap.page_allocator, op) catch @panic("fake: out of memory");
    }

    pub fn vkCmdEndRenderPass(cmd: vc.VkCommandBuffer) callconv(.c) void {
        endPass(cmd);
    }

    pub fn vkQueueSubmit2(_: vc.VkQueue, count: u32, submits: [*c]const vc.VkSubmitInfo2, _: vc.VkFence) callconv(.c) vc.VkResult {
        needsEnabled(3, seen.synchronization2_enabled, @src());
        seen.sync2_calls += 1;
        if (failNow()) return config.fail_result;
        for (submits[0..count]) |sub| {
            const signal = sub.pSignalSemaphoreInfos[0].value;
            var bufs: [2]vc.VkCommandBuffer = undefined;
            for (bufs[0..sub.commandBufferInfoCount], 0..) |*b, i| b.* = sub.pCommandBufferInfos[i].commandBuffer;
            var waits: [8]SemWait = undefined;
            for (waits[0..sub.waitSemaphoreInfoCount], 0..) |*x, i| x.* = .{ .semaphore = sub.pWaitSemaphoreInfos[i].semaphore, .stage = sub.pWaitSemaphoreInfos[i].stageMask };
            var binaries: [2]vc.VkSemaphore = undefined;
            const n_binary = sub.signalSemaphoreInfoCount -| 1;
            for (binaries[0..n_binary], 1..) |*x, i| x.* = sub.pSignalSemaphoreInfos[i].semaphore;
            batch(signal, waits[0..sub.waitSemaphoreInfoCount], bufs[0..sub.commandBufferInfoCount], binaries[0..n_binary]);
        }
        syncExecute();
        return vc.VK_SUCCESS;
    }

    pub fn vkQueueSubmit(_: vc.VkQueue, count: u32, submits: [*c]const vc.VkSubmitInfo, fence: vc.VkFence) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (submits[0..count]) |sub| {
            var waits: [8]SemWait = undefined;
            for (waits[0..sub.waitSemaphoreCount], 0..) |*w, i| w.* = .{ .semaphore = sub.pWaitSemaphores[i], .stage = sub.pWaitDstStageMask[i] };
            const bufs: []const vc.VkCommandBuffer = if (sub.commandBufferCount == 0) &.{} else sub.pCommandBuffers[0..sub.commandBufferCount];
            const binaries: []const vc.VkSemaphore = if (sub.signalSemaphoreCount == 0) &.{} else sub.pSignalSemaphores[0..sub.signalSemaphoreCount];
            batch(last_serial + 1, waits[0..sub.waitSemaphoreCount], bufs, binaries);
        }
        if (fence != null) submitFence(fence, last_serial);
        syncExecute();
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateFence(_: vc.VkDevice, info: [*c]const vc.VkFenceCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkFence) callconv(.c) vc.VkResult {
        if (config.fence_result != vc.VK_SUCCESS) return config.fence_result;
        const i = freeSlot(&fences) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        fences[i] = .{ .used = true, .signaled = info.*.flags & vc.VK_FENCE_CREATE_SIGNALED_BIT != 0 };
        out.* = handle(vc.VkFence, fence_tag + i * 8);
        seen.live_fences += 1;
        seen.fence_creates += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyFence(_: vc.VkDevice, fence: vc.VkFence, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const f = &fences[fenceIndex(fence)];
        std.debug.assert(f.used);
        if (fenceRunning(f)) gpu.violate(@src());
        f.* = .{};
        seen.live_fences -= 1;
    }

    pub fn vkResetFences(_: vc.VkDevice, count: u32, list: [*c]const vc.VkFence) callconv(.c) vc.VkResult {
        if (config.fence_result != vc.VK_SUCCESS) return config.fence_result;
        for (list[0..count]) |fence| {
            const f = &fences[fenceIndex(fence)];
            if (fenceRunning(f)) gpu.violate(@src());
            f.serial = 0;
            f.signaled = false;
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkGetFenceStatus(_: vc.VkDevice, fence: vc.VkFence) callconv(.c) vc.VkResult {
        if (config.on_counter) |f| f();
        seen.fence_reads += 1;
        if (config.counter_result == vc.VK_ERROR_DEVICE_LOST) gpu.dead = true;
        syncExecute();
        if (config.counter_result != vc.VK_SUCCESS) return config.counter_result;
        return if (fenceSignaled(&fences[fenceIndex(fence)])) vc.VK_SUCCESS else vc.VK_NOT_READY;
    }

    pub fn vkWaitForFences(_: vc.VkDevice, count: u32, list: [*c]const vc.VkFence, _: vc.VkBool32, timeout: u64) callconv(.c) vc.VkResult {
        if (config.on_wait) |f| f();
        if (gpu.bad(count != 1, @src())) return vc.VK_ERROR_UNKNOWN;
        const f = &fences[fenceIndex(list[0])];
        seen.wait_calls += 1;
        seen.wait_timeout_ns = timeout;
        seen.wait_value = f.serial;
        // A fence no submission signals can only time out.
        if (!f.signaled and f.serial == 0) {
            syncExecute();
            return vc.VK_TIMEOUT;
        }
        // A wait that succeeds means the GPU got there.
        if (config.wait_result == vc.VK_SUCCESS) config.counter_value = @max(config.counter_value, f.serial);
        if (config.wait_result == vc.VK_ERROR_DEVICE_LOST) gpu.dead = true;
        syncExecute();
        return config.wait_result;
    }

    // ------------------------------------------------------------ shaders, descriptors, compute pipelines

    pub fn vkCreateShaderModule(_: vc.VkDevice, info: [*c]const vc.VkShaderModuleCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkShaderModule) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&shaders) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        // SPIR-V is whole words that start with the magic number.
        _ = gpu.bad(info.*.codeSize == 0 or info.*.codeSize % 4 != 0 or info.*.pCode[0] != 0x07230203, @src());
        // A module may declare `DemoteToHelperInvocation` only on a device that enabled it (the 1.1 path's words never do).
        const words = info.*.pCode[0 .. info.*.codeSize / 4];
        _ = gpu.bad(declaresCapability(words, 5379) and !seen.demote_enabled, @src());
        // Float16 and the 16-bit access capabilities need the features the device enabled for `shader_f16`.
        _ = gpu.bad(declaresCapability(words, 9) and !seen.float16_enabled, @src());
        _ = gpu.bad(declaresCapability(words, 4433) and !seen.storage_buffer_16_enabled, @src());
        _ = gpu.bad(declaresCapability(words, 4434) and !seen.uniform_buffer_16_enabled, @src());
        _ = gpu.bad(declaresCapability(words, 4436) and !seen.input_output_16_enabled, @src());
        // ClipDistance needs `shaderClipDistance`, which a device enables only for `clip_distances`.
        _ = gpu.bad(declaresCapability(words, 32) and seen.core_features.shaderClipDistance == 0, @src());
        // Int64 needs `shaderInt64`; Int64Atomics the buffer and shared atomics of `shader_int64_atomics`.
        _ = gpu.bad(declaresCapability(words, 11) and !seen.int64_enabled, @src());
        _ = gpu.bad(declaresCapability(words, 12) and !(seen.int64_buffer_atomics_enabled and seen.int64_shared_atomics_enabled), @src());
        // The GroupNonUniform capabilities need the subgroup operations the device reported: Basic (61), Vote (62), Arithmetic (63),
        // Ballot (64), Shuffle (65), ShuffleRelative (66) and Quad (68).
        const group_capabilities = [_]struct { cap: u32, feature: u32 }{
            .{ .cap = 61, .feature = vc.VK_SUBGROUP_FEATURE_BASIC_BIT },
            .{ .cap = 62, .feature = vc.VK_SUBGROUP_FEATURE_VOTE_BIT },
            .{ .cap = 63, .feature = vc.VK_SUBGROUP_FEATURE_ARITHMETIC_BIT },
            .{ .cap = 64, .feature = vc.VK_SUBGROUP_FEATURE_BALLOT_BIT },
            .{ .cap = 65, .feature = vc.VK_SUBGROUP_FEATURE_SHUFFLE_BIT },
            .{ .cap = 66, .feature = vc.VK_SUBGROUP_FEATURE_SHUFFLE_RELATIVE_BIT },
            .{ .cap = 68, .feature = vc.VK_SUBGROUP_FEATURE_QUAD_BIT },
        };
        for (group_capabilities) |g| _ = gpu.bad(declaresCapability(words, g.cap) and seen.subgroup_operations & g.feature == 0, @src());
        // A subgroup operation on an f16 needs `shaderSubgroupExtendedTypes` (VUID-RuntimeSpirv-None-06275).
        _ = gpu.bad(subgroupOperatesOnHalf(words) and !seen.subgroup_extended_types_enabled, @src());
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
        // Each element of a binding (one, or a binding array's count) is an entry of its own.
        for (info.*.pBindings[0..info.*.bindingCount]) |b| {
            // Bindings are unique, and a binding has descriptors of a type the port makes.
            for (l.bindings[0..l.count]) |earlier| _ = gpu.bad(earlier.binding == b.binding, @src());
            _ = gpu.bad(b.descriptorCount == 0 or b.stageFlags == 0, @src());
            if (gpu.bad(l.count + b.descriptorCount > l.bindings.len, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            for (0..b.descriptorCount) |k| {
                l.bindings[l.count] = .{ .binding = b.binding, .element = @intCast(k), .descriptor_type = b.descriptorType, .stages = b.stageFlags };
                l.count += 1;
            }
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
        if (gpu.bad(info.*.setLayoutCount > l.sets.len or info.*.pushConstantRangeCount > 1, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        if (info.*.pushConstantRangeCount == 1) {
            // A range within the device's push constants, 4-byte aligned, for some stage.
            const r = info.*.pPushConstantRanges[0];
            if (gpu.bad(r.offset != 0 or r.size == 0 or r.size % 4 != 0 or r.size > adapter.typicalLimits().maxPushConstantsSize or r.stageFlags == 0, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            l.push_size = r.size;
            l.push_stages = r.stageFlags;
        }
        l.count = @intCast(info.*.setLayoutCount);
        for (0..l.count) |k| {
            const o = &l.sets[k];
            o.* = (@intFromPtr(info.*.pSetLayouts[k]) - set_layout_tag) / 8;
            _ = gpu.bad(!set_layouts[o.*].used, @src());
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
        _ = gpu.bad(info.*.maxSets == 0 or info.*.poolSizeCount == 0, @src());
        seen.last_pool_sizes = @splat(0);
        for (info.*.pPoolSizes[0..info.*.poolSizeCount]) |ps| {
            _ = gpu.bad(ps.descriptorCount == 0 or ps.type >= p.sizes.len, @src());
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
        for (&sets) |*set| _ = gpu.bad(set.used and set.pool == i, @src());
        desc_pools[i] = .{};
        seen.live_descriptor_pools -= 1;
    }

    pub fn vkAllocateDescriptorSets(_: vc.VkDevice, info: [*c]const vc.VkDescriptorSetAllocateInfo, out: [*c]vc.VkDescriptorSet) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        if (gpu.bad(info.*.descriptorSetCount != 1, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const call_index = seen.set_alloc_calls;
        seen.set_alloc_calls += 1;
        if (std.mem.indexOfScalar(u32, config.fragment_set_allocs, call_index) != null) return vc.VK_ERROR_FRAGMENTED_POOL;
        const pi = (@intFromPtr(info.*.descriptorPool) - desc_pool_tag) / 8;
        const pool = &desc_pools[pi];
        const li = (@intFromPtr(info.*.pSetLayouts[0]) - set_layout_tag) / 8;
        _ = gpu.bad(!pool.used or !set_layouts[li].used, @src());
        const i = freeSlot(&sets) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        // The port counts its pools' room itself, so asking for more than a pool has is its bug.
        var need: [16]u32 = @splat(0);
        for (set_layouts[li].bindings[0..set_layouts[li].count]) |b| need[b.descriptor_type] += 1;
        var over = pool.live_sets >= pool.max_sets;
        for (need, pool.used_sizes, pool.sizes) |n, have, cap| over = over or have + n > cap;
        if (gpu.bad(over, @src())) return vc.VK_ERROR_OUT_OF_POOL_MEMORY;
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
        _ = gpu.bad(!desc_pools[pi].frees, @src());
        for (list[0..count]) |h| {
            const i = slotOf(h, set_tag);
            const set = &sets[i];
            if (gpu.bad(!set.used or set.pool != pi or gpu.busy(set.inflight), @src())) continue;
            const p = &desc_pools[pi];
            p.live_sets -= 1;
            var need: [16]u32 = @splat(0);
            for (set_layouts[set.layout].bindings[0..set_layouts[set.layout].count]) |b| need[b.descriptor_type] += 1;
            for (&p.used_sizes, need) |*u, n| u.* -= n;
            set.* = .{};
            gpu.retire(.set, i);
            seen.live_sets -= 1;
            seen.set_frees += 1;
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkUpdateDescriptorSets(_: vc.VkDevice, write_count: u32, writes: [*c]const vc.VkWriteDescriptorSet, copy_count: u32, _: [*c]const vc.VkCopyDescriptorSet) callconv(.c) void {
        _ = gpu.bad(copy_count != 0, @src());
        for (writes[0..write_count]) |w| {
            const i = slotOf(w.dstSet, set_tag);
            if (gpu.bad(!sets[i].used or w.descriptorCount != 1, @src())) continue;
            const l = set_layouts[sets[i].layout];
            const slot = for (l.bindings[0..l.count], 0..) |b, n| {
                if (b.binding == w.dstBinding and b.element == w.dstArrayElement) break n;
            } else l.count;
            if (gpu.bad(slot == l.count, @src())) continue; // a binding the layout does not have
            _ = gpu.bad(l.bindings[slot].descriptor_type != w.descriptorType, @src());
            const is_buffer = w.descriptorType == vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER or w.descriptorType == vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
            // Exactly the info struct the descriptor type reads.
            if (gpu.bad(is_buffer != (w.pBufferInfo != null) or is_buffer == (w.pImageInfo != null), @src())) continue;
            if (is_buffer) {
                const bi = w.pBufferInfo[0];
                const bx = bufferIndex(bi.buffer);
                const buf = gpu.bufs[bx];
                const want: u32 = if (w.descriptorType == vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER) vc.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT else vc.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
                // The range lies inside the buffer and the buffer has the usage the descriptor type needs.
                _ = gpu.bad(!buf.used or bi.offset + bi.range > buf.size or bi.range == 0 or buf.usage & want == 0, @src());
                sets[i].written[slot] = .{ .buffer = .{ .buffer = bx, .gen = genOf(bi.buffer, buffer_tag), .offset = bi.offset, .range = bi.range } };
            } else if (w.pImageInfo[0].imageView == null and w.descriptorType == vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE) {
                // A null descriptor, which reads zero: only with `nullDescriptor` enabled, and with no sampler.
                if (gpu.bad(!seen.null_descriptor_enabled or w.pImageInfo[0].sampler != null, @src())) continue;
                sets[i].written[slot] = .null_image;
                seen.null_descriptor_writes += 1;
            } else if (w.descriptorType == vc.VK_DESCRIPTOR_TYPE_SAMPLER) {
                const ii = w.pImageInfo[0];
                // A sampler descriptor names a live sampler and no view.
                if (gpu.bad(ii.sampler == null or ii.imageView != null, @src())) continue;
                const si = slotOf(ii.sampler, sampler_tag);
                if (gpu.bad(!samplers[si].used, @src())) continue;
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
        if (gpu.bad(!storage and w.descriptorType != vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, @src())) return;
        // An image descriptor names a live view and, with no combined sampler, no sampler.
        if (gpu.bad(ii.imageView == null or ii.sampler != null, @src())) return;
        const vi = viewIndex(ii.imageView);
        const v = views[vi];
        if (gpu.bad(!v.used or !gpu.imgs[v.image].used, @src())) return;
        const im = gpu.imgs[v.image];
        const props = format_props.get(im.format);
        // The image has the usage and its format the feature the descriptor type needs.
        const usage_bit: u32 = if (storage) vc.VK_IMAGE_USAGE_STORAGE_BIT else vc.VK_IMAGE_USAGE_SAMPLED_BIT;
        const feature_bit: u32 = if (storage) vc.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT else vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT;
        _ = gpu.bad(im.usage & usage_bit == 0 or props & feature_bit == 0, @src());
        // A storage image is read and written in GENERAL; a sampled one in a layout a shader reads from.
        const layout_ok = if (storage) ii.imageLayout == vc.VK_IMAGE_LAYOUT_GENERAL else (ii.imageLayout == vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL or ii.imageLayout == vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL or ii.imageLayout == vc.VK_IMAGE_LAYOUT_GENERAL);
        _ = gpu.bad(!layout_ok, @src());
        // A view of a depth-stencil image shows one aspect when a descriptor reads it (VUID-VkDescriptorImageInfo-imageView-01976).
        const both = vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT;
        _ = gpu.bad(v.aspect & both == both, @src());
        set.written[slot] = .{ .image = .{ .view = vi, .gen = genOf(ii.imageView, view_tag), .layout = ii.imageLayout, .descriptor_type = w.descriptorType } };
        seen.image_descriptor_writes += 1;
    }

    pub fn vkCreateComputePipelines(_: vc.VkDevice, cache: vc.VkPipelineCache, count: u32, infos: [*c]const vc.VkComputePipelineCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkPipeline) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        useCache(cache);
        if (gpu.bad(count != 1, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const info = infos[0];
        const i = freeSlot(&pipelines) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const li = (@intFromPtr(info.layout) - pipe_layout_tag) / 8;
        const mi = (@intFromPtr(info.stage.module) - shader_tag) / 8;
        _ = gpu.bad(!pipe_layouts[li].used or !shaders[mi].used or info.stage.stage != vc.VK_SHADER_STAGE_COMPUTE_BIT or info.stage.pName == null, @src());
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
        if (gpu.busy(pipelines[i].inflight)) gpu.violate(@src());
        pipelines[i] = .{};
        gpu.retire(.pipeline, i);
        seen.live_pipelines -= 1;
    }

    pub fn vkCmdBindPipeline(cmd: vc.VkCommandBuffer, point: vc.VkPipelineBindPoint, pipeline: vc.VkPipeline) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording or (point != vc.VK_PIPELINE_BIND_POINT_COMPUTE and point != vc.VK_PIPELINE_BIND_POINT_GRAPHICS)) gpu.violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .bind_pipeline = .{ .pipeline = slot.pipeline(pipeline), .point = point } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdBindDescriptorSets(cmd: vc.VkCommandBuffer, point: vc.VkPipelineBindPoint, layout: vc.VkPipelineLayout, first: u32, count: u32, list: [*c]const vc.VkDescriptorSet, dynamic_count: u32, _: [*c]const u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (gpu.bad(slot.state != .recording or (point != vc.VK_PIPELINE_BIND_POINT_COMPUTE and point != vc.VK_PIPELINE_BIND_POINT_GRAPHICS) or dynamic_count != 0 or count > 8, @src())) return;
        const li = (@intFromPtr(layout) - pipe_layout_tag) / 8;
        _ = gpu.bad(!pipe_layouts[li].used or first + count > pipe_layouts[li].count, @src());
        var op: @FieldType(Op, "bind_sets") = .{ .first = first, .count = @intCast(count), .sets = undefined };
        for (list[0..count], op.sets[0..count]) |h, *o| o.* = slot.set(h);
        slot.ops.append(std.heap.page_allocator, .{ .bind_sets = op }) catch @panic("fake: out of memory");
    }

    /// Push constants must lie inside the layout's range and name exactly its stages (Vulkan's rules for one range). Each call is
    /// logged (`seen.pushes`, `seen.last_push`).
    pub fn vkCmdPushConstants(cmd: vc.VkCommandBuffer, layout: vc.VkPipelineLayout, stages: vc.VkShaderStageFlags, offset: u32, size: u32, data: ?*const anyopaque) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const li = (@intFromPtr(layout) - pipe_layout_tag) / 8;
        const l = pipe_layouts[li];
        if (gpu.bad(slot.state != .recording or !l.used or data == null, @src())) return;
        if (gpu.bad(size == 0 or offset % 4 != 0 or size % 4 != 0 or offset + size > l.push_size or stages != l.push_stages, @src())) return;
        seen.pushes += 1;
        seen.last_push = .{ .stages = stages, .offset = offset, .size = size };
        @memcpy(seen.last_push.bytes[0..size], @as([*]const u8, @ptrCast(data.?))[0..size]);
    }

    pub fn vkCmdDispatch(cmd: vc.VkCommandBuffer, x: u32, y: u32, z: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .dispatch = .{ x, y, z } }) catch @panic("fake: out of memory");
    }

    // ------------------------------------------------------------ graphics pipelines and draws

    pub fn vkCreateGraphicsPipelines(_: vc.VkDevice, cache: vc.VkPipelineCache, count: u32, infos: [*c]const vc.VkGraphicsPipelineCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkPipeline) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        useCache(cache);
        if (gpu.bad(count != 1, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const info = infos[0];
        const i = freeSlot(&pipelines) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const li = (@intFromPtr(info.layout) - pipe_layout_tag) / 8;
        _ = gpu.bad(!pipe_layouts[li].used, @src());
        var g: GraphicsRecord = .{ .stage_count = info.stageCount };

        // Stages: a vertex shader, then maybe a fragment shader, each from a live module with an entry point.
        if (gpu.bad(info.stageCount < 1 or info.stageCount > 2, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        var stage_bindings: BindingBits = .{};
        for (info.pStages[0..info.stageCount], 0..) |st, n| {
            const want: u32 = if (n == 0) vc.VK_SHADER_STAGE_VERTEX_BIT else vc.VK_SHADER_STAGE_FRAGMENT_BIT;
            const mi = (@intFromPtr(st.module) - shader_tag) / 8;
            stage_bindings.declared.setUnion(shaders[mi].bindings.declared);
            stage_bindings.writable.setUnion(shaders[mi].bindings.writable);
            _ = gpu.bad(st.stage != want or !shaders[mi].used or st.pName == null, @src());
            if (n == 0 and st.pName != null) {
                seen.last_entry_name = @splat(0);
                const name = std.mem.span(st.pName);
                @memcpy(seen.last_entry_name[0..@min(name.len, 31)], name[0..@min(name.len, 31)]);
            }
        }
        g.fragment = info.stageCount == 2;

        // The formats the pass will have, from the dynamic rendering info or, with neither, the render pass's one subpass.
        var rendering: ?*const vc.VkPipelineRenderingCreateInfo = null;
        var node: ?*const vc.VkBaseInStructure = @ptrCast(@alignCast(info.pNext));
        while (node) |n| : (node = n.pNext) {
            if (n.sType == vc.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO) {
                needsEnabled(3, seen.dynamic_rendering_enabled, @src());
                rendering = @ptrCast(@alignCast(n));
            }
        }
        var from_pass: vc.VkPipelineRenderingCreateInfo = undefined;
        var pass_formats: [8]vc.VkFormat = undefined;
        if (info.renderPass != null) {
            const rp = &render_passes[slotOf(info.renderPass, render_pass_tag)];
            if (gpu.bad(rendering != null or !rp.used or info.subpass != 0, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            for (rp.colors[0..rp.color_count], pass_formats[0..rp.color_count]) |ref, *f| f.* = rp.attachments[ref.attachment].format;
            from_pass = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO, .colorAttachmentCount = rp.color_count, .pColorAttachmentFormats = &pass_formats };
            if (rp.depth) |ref| {
                const f = rp.attachments[ref.attachment].format;
                if (formatAspects(f) & vc.VK_IMAGE_ASPECT_DEPTH_BIT != 0) from_pass.depthAttachmentFormat = f;
                if (formatAspects(f) & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0) from_pass.stencilAttachmentFormat = f;
            }
            rendering = &from_pass;
        }
        if (gpu.bad(rendering == null, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const r = rendering.?;
        if (gpu.bad(r.colorAttachmentCount > 8, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        // A depth or stencil format is one the fake has that plane of, and a combined format is named for both aspects.
        g.depth_format = r.depthAttachmentFormat;
        g.stencil_format = r.stencilAttachmentFormat;
        if (gpu.bad((r.depthAttachmentFormat != 0 and plane(r.depthAttachmentFormat, vc.VK_IMAGE_ASPECT_DEPTH_BIT) == null) or (r.stencilAttachmentFormat != 0 and plane(r.stencilAttachmentFormat, vc.VK_IMAGE_ASPECT_STENCIL_BIT) == null), @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        _ = gpu.bad(r.depthAttachmentFormat != 0 and r.stencilAttachmentFormat != 0 and r.depthAttachmentFormat != r.stencilAttachmentFormat, @src());
        g.color_count = r.colorAttachmentCount;
        for (r.pColorAttachmentFormats[0..r.colorAttachmentCount], g.color_formats[0..r.colorAttachmentCount]) |f, *o| o.* = f;

        // Fixed-function state: what the port always gives.
        if (gpu.bad(info.pVertexInputState == null or info.pInputAssemblyState == null or info.pViewportState == null or info.pRasterizationState == null or info.pMultisampleState == null or info.pDynamicState == null, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const vi = info.pVertexInputState.*;
        _ = gpu.bad(vi.vertexBindingDescriptionCount > g.bindings.len or vi.vertexAttributeDescriptionCount > g.attributes.len, @src());
        g.binding_count = @min(vi.vertexBindingDescriptionCount, g.bindings.len);
        g.attribute_count = @min(vi.vertexAttributeDescriptionCount, g.attributes.len);
        var fake_pipeline: FakePipeline = .{ .used = true, .layout = li, .graphics = true, .color_count = @intCast(r.colorAttachmentCount), .color_formats = g.color_formats, .depth_format = r.depthAttachmentFormat, .stencil_format = r.stencilAttachmentFormat, .shader_bindings = stage_bindings };
        for (vi.pVertexBindingDescriptions[0..g.binding_count], g.bindings[0..g.binding_count]) |b, *o| {
            _ = gpu.bad(b.binding >= 16 or fake_pipeline.bindings[b.binding & 15].described or b.stride > 2048, @src());
            fake_pipeline.bindings[b.binding & 15].described = true;
            o.* = b;
        }
        for (vi.pVertexAttributeDescriptions[0..g.attribute_count], g.attributes[0..g.attribute_count], 0..) |a, *o, n| {
            _ = gpu.bad(a.binding >= 16 or !fake_pipeline.bindings[a.binding & 15].described or a.format == 0, @src());
            for (g.attributes[0..n]) |earlier| _ = gpu.bad(earlier.location == a.location, @src());
            fake_pipeline.bindings[a.binding & 15].attributes += 1;
            o.* = a;
        }
        const ia = info.pInputAssemblyState.*;
        g.topology = ia.topology;
        g.restart = ia.primitiveRestartEnable != 0;
        const vp = info.pViewportState.*;
        _ = gpu.bad(vp.viewportCount != 1 or vp.scissorCount != 1, @src());
        const rs = info.pRasterizationState.*;
        _ = gpu.bad(rs.polygonMode != vc.VK_POLYGON_MODE_FILL or rs.lineWidth != 1 or rs.rasterizerDiscardEnable != 0, @src());
        _ = gpu.bad(rs.depthClampEnable != 0 and seen.core_features.depthClamp == 0, @src()); // a clamp needs the feature
        g.depth_clamp = rs.depthClampEnable != 0;
        g.cull_mode = rs.cullMode;
        g.front_face = rs.frontFace;
        g.bias_enable = rs.depthBiasEnable != 0;
        g.bias_constant = rs.depthBiasConstantFactor;
        g.bias_clamp = rs.depthBiasClamp;
        g.bias_slope = rs.depthBiasSlopeFactor;
        _ = gpu.bad(rs.depthBiasClamp != 0 and seen.core_features.depthBiasClamp == 0, @src()); // a clamp needs the feature
        const ms = info.pMultisampleState.*;
        _ = gpu.bad((ms.rasterizationSamples != vc.VK_SAMPLE_COUNT_1_BIT and ms.rasterizationSamples != vc.VK_SAMPLE_COUNT_4_BIT) or ms.sampleShadingEnable != 0 or (ms.alphaToCoverageEnable != 0 and ms.rasterizationSamples == vc.VK_SAMPLE_COUNT_1_BIT), @src());
        g.samples = ms.rasterizationSamples;
        g.alpha_to_coverage = ms.alphaToCoverageEnable != 0;
        fake_pipeline.samples = @intCast(ms.rasterizationSamples);
        g.sample_mask = if (ms.pSampleMask) |m| m[0] else 0xFFFF_FFFF;
        // The depth-stencil state is given when the pass has a depth or stencil attachment, and then only tests aspects it has.
        const has_ds_format = r.depthAttachmentFormat != 0 or r.stencilAttachmentFormat != 0;
        _ = gpu.bad(has_ds_format != (info.pDepthStencilState != null), @src());
        if (info.pDepthStencilState) |dsp| {
            const d = dsp.*;
            g.has_depth_state = true;
            g.depth_test = d.depthTestEnable != 0;
            g.depth_write = d.depthWriteEnable != 0;
            g.depth_compare = d.depthCompareOp;
            g.stencil_test = d.stencilTestEnable != 0;
            g.front = d.front;
            g.back = d.back;
            _ = gpu.bad((g.depth_test and r.depthAttachmentFormat == 0) or (g.depth_write and !g.depth_test) or (g.stencil_test and r.stencilAttachmentFormat == 0) or d.depthBoundsTestEnable != 0, @src());
            fake_pipeline.depth_write = g.depth_write;
            // Stencil is written when a test is on and a face has a mask and an operation that changes the value.
            for ([_]vc.VkStencilOpState{ d.front, d.back }) |f| {
                if (g.stencil_test and f.writeMask != 0 and (f.failOp != vc.VK_STENCIL_OP_KEEP or f.passOp != vc.VK_STENCIL_OP_KEEP or f.depthFailOp != vc.VK_STENCIL_OP_KEEP)) fake_pipeline.stencil_write = true;
            }
        }
        const dyn = info.pDynamicState.*;
        for (dyn.pDynamicStates[0..dyn.dynamicStateCount]) |d| {
            if (gpu.bad(d >= 32, @src())) continue;
            g.dynamic |= @as(u32, 1) << @intCast(d);
        }
        _ = gpu.bad(g.dynamic & (1 << vc.VK_DYNAMIC_STATE_VIEWPORT) == 0 or g.dynamic & (1 << vc.VK_DYNAMIC_STATE_SCISSOR) == 0, @src());
        _ = gpu.bad(g.stencil_test and g.dynamic & (1 << vc.VK_DYNAMIC_STATE_STENCIL_REFERENCE) == 0, @src()); // the port sets the reference while recording
        if (g.fragment) {
            if (gpu.bad(info.pColorBlendState == null, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            const cb = info.pColorBlendState.*;
            _ = gpu.bad(cb.attachmentCount != r.colorAttachmentCount, @src());
            const n = @min(cb.attachmentCount, g.blend.len);
            for (cb.pAttachments[0..n], g.blend[0..n], 0..) |a, *o, k| {
                o.* = a;
                // A factor of the second source needs `dualSrcBlend`, and `maxFragmentDualSrcAttachments` is 1.
                if (a.blendEnable != 0 and readsSecondSource(a)) _ = gpu.bad(seen.core_features.dualSrcBlend == 0 or k != 0 or n != 1, @src());
            }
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
        _ = gpu.bad((s.anisotropyEnable != 0 and seen.core_features.samplerAnisotropy == 0) or s.minLod > s.maxLod or (s.anisotropyEnable != 0 and s.maxAnisotropy < 1), @src());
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
        if (gpu.busy(samplers[i].inflight)) gpu.violate(@src()); // destroyed while a submission still uses it
        samplers[i] = .{};
        gpu.retire(.sampler, i);
        seen.live_samplers -= 1;
    }

    pub fn vkCmdBindVertexBuffers(cmd: vc.VkCommandBuffer, first: u32, count: u32, buffers: [*c]const vc.VkBuffer, offsets: [*c]const vc.VkDeviceSize) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (gpu.bad(slot.state != .recording or first + count > 16, @src())) return;
        for (buffers[0..count], offsets[0..count], first..) |b, off, binding| {
            _ = gpu.bad(!gpu.bufs[bufferIndex(b)].used, @src());
            slot.ops.append(std.heap.page_allocator, .{ .bind_vertex = .{ .binding = @intCast(binding), .buffer = slot.buf(b), .offset = off } }) catch @panic("fake: out of memory");
        }
    }

    pub fn vkCmdBindIndexBuffer(cmd: vc.VkCommandBuffer, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, index_type: vc.VkIndexType) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        const size: u64 = if (index_type == vc.VK_INDEX_TYPE_UINT16) 2 else 4;
        _ = gpu.bad(offset % size != 0 or (index_type != vc.VK_INDEX_TYPE_UINT16 and index_type != vc.VK_INDEX_TYPE_UINT32), @src());
        slot.ops.append(std.heap.page_allocator, .{ .bind_index = .{ .buffer = slot.buf(buffer), .offset = offset, .index_type = index_type } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdSetViewport(cmd: vc.VkCommandBuffer, first: u32, count: u32, viewports: [*c]const vc.VkViewport) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (gpu.bad(slot.state != .recording or first != 0 or count != 1, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .set_viewport = viewports[0] }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdSetScissor(cmd: vc.VkCommandBuffer, first: u32, count: u32, rects: [*c]const vc.VkRect2D) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (gpu.bad(slot.state != .recording or first != 0 or count != 1, @src())) return;
        // Scissor offsets may not be negative here (the port checks the rectangle against the attachments).
        _ = gpu.bad(rects[0].offset.x < 0 or rects[0].offset.y < 0, @src());
        slot.ops.append(std.heap.page_allocator, .{ .set_scissor = rects[0] }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdSetStencilReference(cmd: vc.VkCommandBuffer, faces: vc.VkStencilFaceFlags, reference: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (gpu.bad(slot.state != .recording or faces != vc.VK_STENCIL_FACE_FRONT_AND_BACK, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .set_stencil_reference = reference }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdDraw(cmd: vc.VkCommandBuffer, vertices: u32, instances: u32, first_vertex: u32, first_instance: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        seen.draw_calls += 1;
        slot.ops.append(std.heap.page_allocator, .{ .draw = .{ .indexed = false, .count = vertices, .instances = instances, .first = first_vertex, .base_vertex = 0, .first_instance = first_instance } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdDrawIndirect(cmd: vc.VkCommandBuffer, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, count: u32, stride: u32) callconv(.c) void {
        recordDrawIndirect(cmd, false, buffer, offset, count, stride);
    }

    pub fn vkCmdDrawIndexedIndirect(cmd: vc.VkCommandBuffer, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, count: u32, stride: u32) callconv(.c) void {
        recordDrawIndirect(cmd, true, buffer, offset, count, stride);
    }

    pub fn vkCmdDrawIndirectCount(cmd: vc.VkCommandBuffer, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, count_buffer: vc.VkBuffer, count_offset: vc.VkDeviceSize, max: u32, stride: u32) callconv(.c) void {
        recordDrawIndirectCount(cmd, false, buffer, offset, count_buffer, count_offset, max, stride);
    }

    pub fn vkCmdDrawIndexedIndirectCount(cmd: vc.VkCommandBuffer, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, count_buffer: vc.VkBuffer, count_offset: vc.VkDeviceSize, max: u32, stride: u32) callconv(.c) void {
        recordDrawIndirectCount(cmd, true, buffer, offset, count_buffer, count_offset, max, stride);
    }

    pub fn vkCmdDispatchIndirect(cmd: vc.VkCommandBuffer, buffer: vc.VkBuffer, offset: vc.VkDeviceSize) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        slot.ops.append(std.heap.page_allocator, .{ .dispatch_indirect = .{ .buffer = slot.buf(buffer), .offset = offset } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdDrawIndexed(cmd: vc.VkCommandBuffer, indices: u32, instances: u32, first_index: u32, base_vertex: i32, first_instance: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
        seen.draw_calls += 1;
        slot.ops.append(std.heap.page_allocator, .{ .draw = .{ .indexed = true, .count = indices, .instances = instances, .first = first_index, .base_vertex = base_vertex, .first_instance = first_instance } }) catch @panic("fake: out of memory");
    }

    // ------------------------------------------------------------ query pools

    /// A pipeline cache, seeded with data `vkGetPipelineCacheData` gave (`fakeCacheData`) or none. Data that is not the fake's is
    /// a violation: the port hands the driver only data its own header vouches for.
    pub fn vkCreatePipelineCache(_: vc.VkDevice, info: [*c]const vc.VkPipelineCacheCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkPipelineCache) callconv(.c) vc.VkResult {
        if (config.create_pipeline_cache != vc.VK_SUCCESS) return config.create_pipeline_cache;
        const i = freeSlot(&pipeline_caches) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const in = info.*;
        var seed: ?u32 = null;
        if (in.initialDataSize != 0) {
            const bytes = @as([*]const u8, @ptrCast(in.pInitialData.?))[0..in.initialDataSize];
            if (gpu.bad(bytes.len != fake_cache_len or !std.mem.eql(u8, bytes[0..fake_cache_header.len], &fake_cache_header), @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            seed = std.mem.readInt(u32, bytes[fake_cache_header.len..][0..4], .little);
        }
        pipeline_caches[i] = .{ .used = true, .pipelines = seed orelse 0 };
        seen.last_cache_seed = seed;
        seen.pipeline_cache_creates += 1;
        seen.live_pipeline_caches += 1;
        out.* = handle(vc.VkPipelineCache, pipeline_cache_tag + i * 8);
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyPipelineCache(_: vc.VkDevice, cache: vc.VkPipelineCache, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const i = slotOf(cache, pipeline_cache_tag);
        if (gpu.bad(!pipeline_caches[i].used, @src())) return;
        pipeline_caches[i] = .{};
        seen.live_pipeline_caches -= 1;
    }

    /// The cache's data (`fakeCacheData`): Vulkan's two calls, `INCOMPLETE` with no bytes when the room is short.
    pub fn vkGetPipelineCacheData(_: vc.VkDevice, cache: vc.VkPipelineCache, size: [*c]usize, data: ?*anyopaque) callconv(.c) vc.VkResult {
        const i = slotOf(cache, pipeline_cache_tag);
        if (gpu.bad(!pipeline_caches[i].used, @src())) return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const out = data orelse {
            size.* = fake_cache_len;
            return vc.VK_SUCCESS;
        };
        if (gpu.bad(size.* < fake_cache_len, @src())) return vc.VK_INCOMPLETE;
        const bytes: *[fake_cache_len]u8 = @ptrCast(out);
        bytes.* = fakeCacheData(pipeline_caches[i].pipelines);
        size.* = fake_cache_len;
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateQueryPool(_: vc.VkDevice, info: [*c]const vc.VkQueryPoolCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkQueryPool) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = freeSlot(&query_pools) orelse return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const q = info.*;
        // Timestamp pools, on a device that writes timestamps, and occlusion pools, with queries.
        const occlusion = q.queryType == vc.VK_QUERY_TYPE_OCCLUSION;
        _ = gpu.bad((!occlusion and (q.queryType != vc.VK_QUERY_TYPE_TIMESTAMP or !timestampsSupported())) or q.queryCount == 0 or q.queryCount > max_queries or q.pipelineStatistics != 0, @src());
        query_pools[i] = .{ .used = true, .count = @min(q.queryCount, max_queries), .occlusion = occlusion };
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
        _ = gpu.bad(gpu.busy(query_pools[i].inflight), @src()); // destroyed while a submission still uses it
        query_pools[i] = .{};
        gpu.retire(.query_pool, i);
        seen.live_query_pools -= 1;
    }

    /// An occlusion query begun inside a render pass instance, not precise, while no other is active in the command buffer.
    pub fn vkCmdBeginQuery(cmd: vc.VkCommandBuffer, pool: vc.VkQueryPool, query: u32, flags: vc.VkQueryControlFlags) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const i = slot.queryPool(pool);
        if (gpu.bad(slot.state != .recording or !slot.rendering or !query_pools[i].occlusion or query >= query_pools[i].count or flags != 0 or slot.active_query != null, @src())) return;
        slot.active_query = .{ .pool = i, .query = query };
        slot.ops.append(std.heap.page_allocator, .{ .begin_query = .{ .pool = i, .query = query } }) catch @panic("fake: out of memory");
    }

    /// Ends the active query, which must be this one.
    pub fn vkCmdEndQuery(cmd: vc.VkCommandBuffer, pool: vc.VkQueryPool, query: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const i = slot.queryPool(pool);
        const active = slot.active_query orelse return gpu.violate(@src());
        if (gpu.bad(active.pool != i or active.query != query, @src())) return;
        slot.active_query = null;
        slot.ops.append(std.heap.page_allocator, .{ .end_query = .{ .pool = i, .query = query } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdResetQueryPool(cmd: vc.VkCommandBuffer, pool: vc.VkQueryPool, first: u32, count: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const i = slot.queryPool(pool);
        // Vulkan allows no query reset inside a render pass instance.
        if (gpu.bad(slot.state != .recording or slot.rendering or !query_pools[i].used or count == 0 or first + count > query_pools[i].count, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .reset_queries = .{ .pool = i, .first = first, .count = count } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdWriteTimestamp2(cmd: vc.VkCommandBuffer, stage: vc.VkPipelineStageFlags2, pool: vc.VkQueryPool, query: u32) callconv(.c) void {
        needsEnabled(3, seen.synchronization2_enabled, @src());
        seen.sync2_calls += 1;
        writeTimestamp(cmd, stage, pool, query);
    }

    pub fn vkCmdCopyQueryPoolResults(cmd: vc.VkCommandBuffer, pool: vc.VkQueryPool, first: u32, count: u32, dst: vc.VkBuffer, dst_offset: vc.VkDeviceSize, stride: vc.VkDeviceSize, flags: vc.VkQueryResultFlags) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        const i = slot.queryPool(pool);
        // A copy is no render pass command either: it is a transfer.
        if (gpu.bad(slot.state != .recording or slot.rendering or !query_pools[i].used or count == 0 or first + count > query_pools[i].count, @src())) return;
        slot.ops.append(std.heap.page_allocator, .{ .copy_queries = .{ .pool = i, .first = first, .count = count, .dst = slot.buf(dst), .dst_offset = dst_offset, .stride = stride, .flags = flags } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdBeginDebugUtilsLabelEXT(cmd: vc.VkCommandBuffer, label: [*c]const vc.VkDebugUtilsLabelEXT) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (gpu.bad(slot.state != .recording or label.*.pLabelName == null, @src())) return;
        seen.last_label = @splat(0);
        const name = std.mem.span(label.*.pLabelName);
        @memcpy(seen.last_label[0..@min(name.len, 31)], name[0..@min(name.len, 31)]);
        seen.labels_begun += 1;
        slot.ops.append(std.heap.page_allocator, .label_begin) catch @panic("fake: out of memory");
    }

    pub fn vkCmdEndDebugUtilsLabelEXT(cmd: vc.VkCommandBuffer) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) gpu.violate(@src());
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
        if (sf.swapchains != 0) gpu.violate(@src()); // every swapchain made from it has to be gone
        sf.* = .{};
        seen.live_surfaces -= 1;
    }

    pub fn vkGetPhysicalDeviceSurfaceSupportKHR(_: vc.VkPhysicalDevice, _: u32, surface: vc.VkSurfaceKHR, out: [*c]vc.VkBool32) callconv(.c) vc.VkResult {
        if (!surfs[surfIndex(surface)].used) gpu.violate(@src());
        out.* = @intFromBool(config.surface.supported);
        return vc.VK_SUCCESS;
    }

    pub fn vkGetPhysicalDeviceSurfaceCapabilitiesKHR(_: vc.VkPhysicalDevice, surface: vc.VkSurfaceKHR, out: [*c]vc.VkSurfaceCapabilitiesKHR) callconv(.c) vc.VkResult {
        if (!surfs[surfIndex(surface)].used) gpu.violate(@src());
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
        if (gpu.bad(broken, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        const old: ?usize = if (ci.oldSwapchain != null) swapIndex(ci.oldSwapchain) else null;
        // A window belongs to one live, unretired swapchain.
        if (sf.current) |cur| {
            if (old == null or old.? != cur) return vc.VK_ERROR_NATIVE_WINDOW_IN_USE_KHR;
        }
        const i = for (&swaps, 0..) |*sw, i| {
            if (!sw.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        const n: u32 = @min(ci.minImageCount + config.extra_images, max_swap_images);
        var sw: Swap = .{ .used = true, .surface = sf_index, .n = n, .extent = .{ ci.imageExtent.width, ci.imageExtent.height }, .transform = ci.preTransform };
        for (sw.img[0..n]) |*img_slot| {
            const slot = firstFree(&gpu.imgs) orelse @panic("fake: out of image slots");
            const mem_slot = firstFree(&gpu.mems) orelse @panic("fake: out of memory slots");
            gpu.createImage(slot, .{
                .swap = true,
                .format = ci.imageFormat,
                .texel = texelBytes(ci.imageFormat),
                .width = ci.imageExtent.width,
                .height = ci.imageExtent.height,
                .usage = ci.imageUsage,
            });
            gpu.mems[mem_slot] = .{ .used = true, .data = std.heap.page_allocator.alloc(u8, @intCast(gpu.imgs[slot].bytes)) catch @panic("fake: out of memory") };
            gpu.bindImage(slot, mem_slot, 0);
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
        if (sw.dirty_since_idle and !gpu.dead) gpu.violate(@src());
        for (sw.img[0..sw.n]) |slot| {
            if (gpu.busy(gpu.imgs[slot].inflight)) gpu.violate(@src());
            for (views) |v| if (v.used and v.image == slot) gpu.violate(@src()); // views have to go first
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
        if (gpu.bad(!sw.used or fence != null or semaphore == null, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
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
        if (gpu.bad(sm.timeline or sm.signaled or (!gpu.dead and sm.wait_serial > gpu.executed_through), @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        sm.signaled = true;
        sm.signal_serial = 0;
        sm.acquire_image = sw.img[chosen];
        sw.state[chosen] = .acquired;
        // An acquired image has undefined contents.
        const im = gpu.imgs[sw.img[chosen]];
        @memset(gpu.mems[im.mem].data, gpu.poison_byte);
        @memset(im.hz, .{});
        index.* = @intCast(chosen);
        seen.last_acquired_image = @intCast(chosen);
        return if (transformSuboptimal(sw)) vc.VK_SUBOPTIMAL_KHR else config.acquire_result;
    }

    pub fn vkQueuePresentKHR(_: vc.VkQueue, info: [*c]const vc.VkPresentInfoKHR) callconv(.c) vc.VkResult {
        if (config.on_present) |f| f();
        seen.presents += 1;
        if (failNow()) return config.fail_result;
        const pi = info.*;
        if (gpu.bad(pi.swapchainCount != 1 or pi.waitSemaphoreCount != 1, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        const sw_index = swapIndex(pi.pSwapchains[0]);
        const sw = &swaps[sw_index];
        const image = pi.pImageIndices[0];
        seen.last_present_image = image;
        const sm = &sems[semIndex(pi.pWaitSemaphores[0])];
        if (gpu.bad(sm.timeline or !sm.signaled, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
        sm.signaled = false;
        if (gpu.bad(!sw.used or image >= sw.n or sw.state[image] != .acquired, @src())) return vc.VK_ERROR_INITIALIZATION_FAILED;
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
        if (pp.serial <= gpu.executed_through) {
            completePresent(pp);
        } else {
            const slot = for (&pending_presents) |*slot| {
                if (slot.* == null) break slot;
            } else @panic("fake: too many presents waiting for the GPU");
            slot.* = pp;
        }
        return if (transformSuboptimal(sw)) vc.VK_SUBOPTIMAL_KHR else config.present_result;
    }
};

// ---------------------------------------------------------------- semaphores, surfaces and swapchains

const sem_tag = @backingInt(Tag.semaphore);
const surface_tag = @backingInt(Tag.surface);
const swap_tag = @backingInt(Tag.swapchain);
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
    if (sm.timeline or !sm.signaled) gpu.violate(@src());
    sm.signaled = false;
    sm.wait_serial = serial;
    // The image the wait releases stays the presentation engine's until a barrier chains to the wait's stages.
    if (sm.acquire_image) |image| gpu.imgs[image].wait_mask = stage_mask;
    sm.acquire_image = null;
}

/// Whether a barrier whose first scope is `src` is ordered after a semaphore wait at `mask`.
fn covers(src: u64, mask: u64) bool {
    return src & vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT != 0 or src & mask == mask;
}

/// A submission with serial `serial` signals the binary semaphore `h`.
fn signalBinary(h: vc.VkSemaphore, serial: u64) void {
    const sm = &sems[semIndex(h)];
    if (sm.timeline or sm.signaled or (!gpu.dead and sm.wait_serial > gpu.executed_through)) gpu.violate(@src());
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
    /// Its pre-transform.
    transform: vc.VkSurfaceTransformFlagBitsKHR = vc.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
    img: [max_swap_images]usize = @splat(0),
    state: [max_swap_images]SwapImage = @splat(.free),
    /// A present has happened since the queue was last waited on: destroying the swapchain now could pull the images from under it.
    dirty_since_idle: bool = false,
};

var swaps: [4]Swap = @splat(.{});

/// Whether `sw` is suboptimal for its pre-transform alone (`SurfaceConfig.transform_suboptimal`).
fn transformSuboptimal(sw: *const Swap) bool {
    return config.surface.transform_suboptimal and sw.transform != config.surface.current_transform;
}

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
    const im = &gpu.imgs[slot];
    std.heap.page_allocator.free(gpu.mems[im.mem].data);
    gpu.mems[im.mem] = .{};
    gpu.destroyImage(slot);
    gpu.retire(.image, slot);
    seen.live_images -= 1;
}

/// The picture of a present reaches the screen: the image has to be in PRESENT_SRC by then. The image shown before goes back to the
/// swapchain.
fn completePresent(pp: PendingPresent) void {
    const sw = &swaps[pp.swap];
    if (!sw.used) return;
    const slot = sw.img[pp.image];
    if (gpu.imgs[slot].layout != vc.VK_IMAGE_LAYOUT_PRESENT_SRC_KHR) gpu.violate(@src());
    seen.presents_shown += 1;
    const data = gpu.mems[gpu.imgs[slot].mem].data;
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

const memory_tag = @backingInt(Tag.memory);
const buffer_tag = @backingInt(Tag.buffer);
const cmd_tag = @backingInt(Tag.cmd);

const Queued = struct { serial: u64, cmds: [2]usize = .{ 0, 0 }, n: u8 = 0 };

var queued: [64]Queued = undefined;
var queued_len: usize = 0;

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
        gpu.executed_through = @max(gpu.executed_through, queued[i].serial);
        queued_len -= 1;
        std.mem.copyForwards(Queued, queued[i..queued_len], queued[i + 1 .. queued_len + 1]);
    }
    for (&pending_presents) |*slot| {
        const pp = slot.* orelse continue;
        if (pp.serial > gpu.executed_through) continue;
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

/// A query of a pool, as the query commands name it.
const QueryRef = struct { pool: usize, query: u32 };

const Op = union(enum) {
    copy: struct { src: usize, dst: usize, src_offset: u64, dst_offset: u64, size: u64 },
    fill: struct { dst: usize, offset: u64, size: u64, value: u32 },
    barrier: struct { count: u32, first: vc.VkMemoryBarrier2, mems: [8]MemBar = undefined, images: [8]ImgBar = undefined, image_count: u8 = 0, bufs: [8]BufBar = undefined, buf_count: u8 = 0 },
    buffer_image: struct { to_image: bool, buf: usize, img: usize, layout: vc.VkImageLayout, region: vc.VkBufferImageCopy },
    image_image: struct { src: usize, dst: usize, src_layout: vc.VkImageLayout, dst_layout: vc.VkImageLayout, region: vc.VkImageCopy },
    clear_image: struct { img: usize, layout: vc.VkImageLayout, range: vc.VkImageSubresourceRange, color: vc.VkClearColorValue, depth_stencil: bool, ds: vc.VkClearDepthStencilValue },
    /// A render pass begun, either way: dynamic rendering, or a render pass object and the framebuffer (slot) it binds.
    begin_rendering: struct { att: [8]Attachment = undefined, count: u8 = 0, width: u32, height: u32, depth: ?Attachment = null, stencil: ?Attachment = null, framebuffer: ?usize = null },
    end_rendering,
    bind_pipeline: struct { pipeline: usize, point: vc.VkPipelineBindPoint },
    set_viewport: vc.VkViewport,
    set_scissor: vc.VkRect2D,
    set_stencil_reference: u32,
    bind_vertex: struct { binding: u32, buffer: usize, offset: u64 },
    bind_index: struct { buffer: usize, offset: u64, index_type: vc.VkIndexType },
    draw: struct { indexed: bool, count: u32, instances: u32, first: u32, base_vertex: i32, first_instance: u32 },
    /// `vkCmdDrawIndirect` or `vkCmdDrawIndexedIndirect`: `count` records `stride` apart from `offset` of `buffer`.
    draw_indirect: struct { indexed: bool, buffer: usize, offset: u64, count: u32, stride: u32, count_buffer: ?usize = null, count_offset: u64 = 0 },
    /// `vkCmdDispatchIndirect`: the counts at `offset` of `buffer`.
    dispatch_indirect: struct { buffer: usize, offset: u64 },
    label_begin,
    label_end,
    bind_sets: struct { first: u32, count: u8, sets: [8]usize },
    dispatch: [3]u32,
    reset_queries: struct { pool: usize, first: u32, count: u32 },
    write_timestamp: struct { pool: usize, query: u32, stage: u64 },
    begin_query: QueryRef,
    end_query: QueryRef,
    copy_queries: struct { pool: usize, first: u32, count: u32, dst: usize, dst_offset: u64, stride: u64, flags: u32 },
};

const image_tag = @backingInt(Tag.image);
const shader_tag = @backingInt(Tag.shader);
const set_layout_tag = @backingInt(Tag.set_layout);
const pipe_layout_tag = @backingInt(Tag.pipe_layout);
const desc_pool_tag = @backingInt(Tag.desc_pool);
const set_tag = @backingInt(Tag.set);
const pipeline_tag = @backingInt(Tag.pipeline);
const sampler_tag = @backingInt(Tag.sampler);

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
/// Whether the module `words` declares capability `cap` (its `OpCapability` instructions, two words each, come first).
/// Whether the module has a `GroupNonUniform` instruction (`OpGroupNonUniformElect` 333 to `OpGroupNonUniformQuadSwap` 366) whose
/// result type is a 16-bit float or a vector of them.
fn subgroupOperatesOnHalf(words: []const u32) bool {
    var halves: [64]u32 = undefined;
    var n: usize = 0;
    var at: usize = 5;
    while (at < words.len) {
        const op = words[at] & 0xFFFF;
        const len = words[at] >> 16;
        if (len == 0 or at + len > words.len) break;
        defer at += len;
        if (op == 22 and len == 3 and words[at + 2] == 16 and n < halves.len) {
            halves[n] = words[at + 1];
            n += 1;
        } else if (op == 23 and len == 4 and n < halves.len) {
            if (std.mem.indexOfScalar(u32, halves[0..n], words[at + 2]) != null) {
                halves[n] = words[at + 1];
                n += 1;
            }
        } else if (op >= 333 and op <= 366 and len >= 3 and std.mem.indexOfScalar(u32, halves[0..n], words[at + 1]) != null) return true;
    }
    return false;
}

fn declaresCapability(words: []const u32, cap: u32) bool {
    var at: usize = 5;
    while (at + 1 < words.len and words[at] == (2 << 16) | 17) : (at += 2) {
        if (words[at + 1] == cap) return true;
    }
    return false;
}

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
/// One descriptor of a set layout: a binding, or one element of a binding array.
const SetBinding = struct { binding: u32 = 0, element: u32 = 0, descriptor_type: vc.VkDescriptorType = 0, stages: u32 = 0 };
const SetLayout = struct { used: bool = false, count: u8 = 0, bindings: [max_set_descriptors]SetBinding = @splat(.{}) };
/// The descriptors a set layout of the fake holds: a binding array of 16 with a few more bindings.
const max_set_descriptors = 24;
const PipeLayout = struct {
    used: bool = false,
    count: u8 = 0,
    sets: [8]usize = @splat(0),
    /// Its push constant range from 0 (at most one): its size and stages.
    push_size: u32 = 0,
    push_stages: vc.VkShaderStageFlags = 0,
};
const DescPool = struct {
    used: bool = false,
    frees: bool = false,
    max_sets: u32 = 0,
    live_sets: u32 = 0,
    sizes: [16]u32 = @splat(0),
    used_sizes: [16]u32 = @splat(0),
};
/// What a descriptor of a set holds once written.
pub const Written = union(enum) {
    buffer: struct { buffer: usize, gen: u32, offset: u64, range: u64 },
    /// A sampled or storage image: the view (a slot of `views`), the layout the descriptor says it is in, and the descriptor type.
    image: struct { view: usize, gen: u32, layout: vc.VkImageLayout, descriptor_type: vc.VkDescriptorType },
    sampler: struct { slot: usize, gen: u32 },
    /// A null image view (`nullDescriptor`), which reads zero.
    null_image,
};
const DescSet = struct { used: bool = false, pool: usize = 0, layout: usize = 0, inflight: u64 = 0, written: [max_set_descriptors]?Written = @splat(null) };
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

const render_pass_tag = @backingInt(Tag.render_pass);
const framebuffer_tag = @backingInt(Tag.framebuffer);
/// The most attachments a render pass of the port has: eight colors, a resolve target each, and the depth-stencil attachment.
const max_rp_attachments = 17;

/// A render pass object: its attachments and the references of its one subpass.
const FakeRenderPass = struct {
    used: bool = false,
    count: u32 = 0,
    attachments: [max_rp_attachments]vc.VkAttachmentDescription = undefined,
    color_count: u32 = 0,
    colors: [8]vc.VkAttachmentReference = undefined,
    resolves: [8]?vc.VkAttachmentReference = @splat(null),
    depth: ?vc.VkAttachmentReference = null,
};

/// A framebuffer: its views, and the format and sample count of each attachment of the pass it was made against (what a pass it
/// is begun with has to match).
const FakeFramebuffer = struct {
    used: bool = false,
    inflight: u64 = 0,
    count: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    views: [max_rp_attachments]vc.VkImageView = undefined,
    formats: [max_rp_attachments]vc.VkFormat = undefined,
    samples: [max_rp_attachments]vc.VkSampleCountFlagBits = undefined,
};

var render_passes: [64]FakeRenderPass = @splat(.{});
var framebuffers: [64]FakeFramebuffer = @splat(.{});

/// Records the barriers of `info` (`vkCmdPipelineBarrier2`'s, or `vkCmdPipelineBarrier`'s widened) as one barrier op.
fn recordBarrier(cmd: vc.VkCommandBuffer, info: [*c]const vc.VkDependencyInfo) void {
    const slot = &cmds[cmdIndex(cmd)];
    if (slot.state != .recording) gpu.violate(@src());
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

/// The `synchronization2` stages a Vulkan 1.0 stage mask stands for in a first (`first`) or second scope: the vertex input stage is
/// the index and vertex attribute inputs, `TOP_OF_PIPE` is no stage in a first scope and every stage in a second, `BOTTOM_OF_PIPE`
/// the reverse; every other bit means the same in both APIs.
fn widenStages(mask: vc.VkPipelineStageFlags, first: bool) u64 {
    const top = vc.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT;
    const bottom = vc.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT;
    const vertex_input = vc.VK_PIPELINE_STAGE_VERTEX_INPUT_BIT;
    var m: u64 = mask & ~@as(u32, top | bottom | vertex_input);
    if (mask & vertex_input != 0) m |= vc.VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT | vc.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT;
    if (mask & @as(u32, if (first) bottom else top) != 0) m |= vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT;
    return m;
}

/// The `synchronization2` accesses a Vulkan 1.0 access mask stands for: a shader read is a sampled or storage read, a shader write
/// a storage write; every other bit means the same in both APIs.
fn widenAccesses(mask: vc.VkAccessFlags) u64 {
    const read = vc.VK_ACCESS_SHADER_READ_BIT;
    const write = vc.VK_ACCESS_SHADER_WRITE_BIT;
    var m: u64 = mask & ~@as(u32, read | write);
    if (mask & read != 0) m |= vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT;
    if (mask & write != 0) m |= vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT;
    return m;
}

/// Records a timestamp write of `stage` (one `synchronization2` stage) into query `query` of `pool`.
fn writeTimestamp(cmd: vc.VkCommandBuffer, stage: u64, pool: vc.VkQueryPool, query: u32) void {
    const slot = &cmds[cmdIndex(cmd)];
    const i = slot.queryPool(pool);
    if (gpu.bad(slot.state != .recording or !query_pools[i].used or query >= query_pools[i].count or @popCount(stage) != 1 or !timestampsSupported(), @src())) return;
    slot.ops.append(std.heap.page_allocator, .{ .write_timestamp = .{ .pool = i, .query = query, .stage = stage } }) catch @panic("fake: out of memory");
}

/// Whether `ref` names an attachment of `rp` in the layout that attachment has throughout.
fn rpRef(rp: *const FakeRenderPass, ref: vc.VkAttachmentReference) bool {
    return ref.attachment < rp.count and rp.attachments[ref.attachment].initialLayout == ref.layout;
}

/// Ends the render pass `cmd` is in, begun either way.
fn endPass(cmd: vc.VkCommandBuffer) void {
    const slot = &cmds[cmdIndex(cmd)];
    // A query begun in the pass ends in it.
    if (slot.state != .recording or !slot.rendering or slot.active_query != null) gpu.violate(@src());
    slot.rendering = false;
    slot.ops.append(std.heap.page_allocator, .end_rendering) catch @panic("fake: out of memory");
}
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

/// What element `element` of the binding at `binding` of descriptor set slot `set` holds, or null when it was not written.
pub fn descriptorAt(set: usize, binding: u32, element: u32) ?Written {
    const l = set_layouts[sets[set].layout];
    for (l.bindings[0..l.count], 0..) |b, n| {
        if (b.binding == binding and b.element == element) return sets[set].written[n];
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
        return gpu.bufferBytes(w.buffer.buffer, w.buffer.offset, w.buffer.range);
    }
    return null;
}

const pipeline_cache_tag = @backingInt(Tag.pipeline_cache);

/// A pipeline cache: the pipelines made with it, those of its seed among them.
const PipelineCache = struct { used: bool = false, pipelines: u32 = 0 };
var pipeline_caches: [4]PipelineCache = @splat(.{});

/// The header of the fake's cache data: Vulkan's (32 bytes, version one), the fake's vendor, device and cache UUID.
const fake_cache_header = blk: {
    var h: [32]u8 = @splat(0);
    std.mem.writeInt(u32, h[0..4], 32, .little);
    std.mem.writeInt(u32, h[4..8], vc.VK_PIPELINE_CACHE_HEADER_VERSION_ONE, .little);
    @memcpy(h[16..32], "wgz fake cache!!");
    break :blk h;
};
/// The fake's cache data: the header, then how many pipelines were made with the cache.
const fake_cache_len = fake_cache_header.len + 4;

/// The data of a cache that has made `count` pipelines.
pub fn fakeCacheData(count: u32) [fake_cache_len]u8 {
    var out: [fake_cache_len]u8 = undefined;
    @memcpy(out[0..fake_cache_header.len], &fake_cache_header);
    std.mem.writeInt(u32, out[fake_cache_header.len..][0..4], count, .little);
    return out;
}

/// Counts a pipeline made with `cache` (a live one) or without one.
fn useCache(cache: vc.VkPipelineCache) void {
    if (cache == null) {
        seen.pipelines_uncached += 1;
        return;
    }
    const i = slotOf(cache, pipeline_cache_tag);
    if (gpu.bad(!pipeline_caches[i].used, @src())) return;
    pipeline_caches[i].pipelines += 1;
    seen.pipelines_cached += 1;
}

const max_queries = 4096;
const query_pool_tag = @backingInt(Tag.query_pool);

const QueryState = enum(u8) { undefined, reset, available };
const QueryPool = struct {
    used: bool = false,
    count: u32 = 0,
    /// An occlusion pool; a timestamp pool otherwise.
    occlusion: bool = false,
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
    if (gpu.bad(pool.state[q.query] != .reset, @src())) return;
    ts_clock += config.timestamp_step;
    const bits = config.devices[0].desc.timestamp_valid_bits;
    pool.value[q.query] = if (bits >= 64) ts_clock else ts_clock & ((@as(u64, 1) << @intCast(bits)) - 1);
    pool.state[q.query] = .available;
    if (gpu.log.timestamp_writes < gpu.log.timestamp_log.len) gpu.log.timestamp_log[gpu.log.timestamp_writes] = .{ .pool = q.pool, .query = q.query, .stage = q.stage };
    gpu.log.timestamp_writes += 1;
}

/// Starts occlusion query `q`, which must be reset since its last write (Vulkan's rule for every query).
fn execBeginQuery(run: *Run, q: anytype) void {
    if (gpu.bad(query_pools[q.pool].state[q.query] != .reset, @src())) return;
    run.occlusion = .{ .pool = q.pool, .query = q.query };
    seen.occlusion_queries += 1;
}

/// Ends the running occlusion query: it holds what passed.
fn execEndQuery(run: *Run, q: anytype) void {
    const o = run.occlusion orelse return;
    query_pools[q.pool].value[q.query] = o.passed;
    query_pools[q.pool].state[q.query] = .available;
    run.occlusion = null;
}

fn execCopyQueries(q: anytype) void {
    const want = vc.VK_QUERY_RESULT_64_BIT | vc.VK_QUERY_RESULT_WAIT_BIT;
    const pool = &query_pools[q.pool];
    // Results are 64-bit and the copy waits (the port never reads availability); everything is 8-byte aligned; the buffer takes
    // transfer writes; a query that was never written would make a waiting copy hang, so it is a violation here.
    const broken = q.flags != want or q.stride % 8 != 0 or q.stride < 8 or q.dst_offset % 8 != 0 or
        gpu.bufs[q.dst].usage & vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT == 0;
    if (gpu.bad(broken, @src())) return;
    const dst = gpu.bufferBytes(q.dst, q.dst_offset, (@as(u64, q.count) - 1) * q.stride + 8) orelse return gpu.violate(@src());
    touchBuffer(q.dst, q.dst_offset, q.dst_offset + (@as(u64, q.count) - 1) * q.stride + 8, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    for (0..q.count) |n| {
        if (gpu.bad(pool.state[q.first + n] != .available, @src())) return;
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

const view_tag = @backingInt(Tag.view);

// ---------------------------------------------------------------- stages and accesses
//
// The hazard rules are `fake/hazard.zig`'s, over opaque masks. Here a use is a (`VkPipelineStageFlags2`, `VkAccessFlags2`) pair, and
// a barrier's scopes are expanded before the kernel sees them: the first with the stages logically before it, the second with the
// stages logically after, both with the groups they stand for. A memory barrier covers every resource, an image barrier the
// subresources of its range, a buffer barrier its byte range; a layout transition is the kernel's transition, a write of
// `MEMORY_WRITE` in the barrier's destination stages.

/// A synchronisation scope: pipeline stages (`VkPipelineStageFlags2`) and the accesses made in them (`VkAccessFlags2`).
const Scope = hazard.Scope;

/// A barrier's two scopes, expanded.
const BarScope = hazard.BarScope;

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
/// `aspect_mask`, of image `i` (`gpu.touch`; plane 0 is the color or depth aspect, plane 1 the stencil one).
fn touch(i: usize, mip: u32, mips: u32, layer: u32, layers: u32, aspect_mask: u32, u: Scope) void {
    const planes_hit = [2]bool{ aspect_mask & ~@as(u32, vc.VK_IMAGE_ASPECT_STENCIL_BIT) != 0, aspect_mask & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0 };
    gpu.touch(i, mip, mips, layer, layers, planes_hit, u, u.access & write_accesses);
}

/// A use `u` of bytes `[lo, hi)` of buffer `i` (`gpu.touchBuffer`).
fn touchBuffer(i: usize, lo: u64, hi: u64, u: Scope) void {
    gpu.touchBuffer(i, lo, hi, u, u.access & write_accesses);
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
        gpu.violate(@src());
        break :blk 4;
    };
}

const Plane = struct { f: vc.VkFormat, aspect: u32, off: u32, size: u32 };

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
fn plane(f: vc.VkFormat, aspect: u32) ?gpu.PlaneRange {
    var found: ?gpu.PlaneRange = if (aspect == vc.VK_IMAGE_ASPECT_COLOR_BIT) .{ .off = 0, .size = texelBytes(f) } else null;
    for (planes) |p| found = if (p.f == f and p.aspect == aspect) .{ .off = p.off, .size = p.size } else found;
    return found;
}

fn imageIndex(i: vc.VkImage) usize {
    return slotOf(i, image_tag);
}

fn viewIndex(v: vc.VkImageView) usize {
    return slotOf(v, view_tag);
}

/// The layout the image in slot `index` has after the work executed so far.
pub fn imageLayout(index: usize) vc.VkImageLayout {
    return gpu.imgs[index].layout;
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

/// The handle of slot `i` of `kind`: `tag` and the slot's index, and its generation above bit 32.
fn mkHandle(comptime T: type, kind: gpu.Kind, tag: usize, i: usize) T {
    return handle(T, tag + i * 8 + (@as(usize, gpu.gen(kind, i)) << 32));
}

/// The slot a handle of `tag` names.
fn slotOf(h: anytype, tag: usize) usize {
    return ((@intFromPtr(h) - tag) & 0xFFFF_FFFF) / 8;
}

/// The generation a handle of `tag` carries.
fn genOf(h: anytype, tag: usize) u32 {
    return @intCast((@intFromPtr(h) - tag) >> 32);
}

const Cmd = struct {
    inflight: bool = false,
    used: bool = false,
    pool: usize = 0,
    state: enum { initial, recording, executable } = .initial,
    /// Whether recording is inside a render pass instance (between `vkCmdBeginRendering` and `vkCmdEndRendering`).
    rendering: bool = false,
    /// The query begun and not yet ended.
    active_query: ?struct { pool: usize, query: u32 } = null,
    ops: std.ArrayList(Op) = .empty,
    /// Every object the recorded commands name by handle.
    refs: std.ArrayList(gpu.Ref) = .empty,

    /// Notes that this command buffer names the object `h` of `kind` and returns its slot.
    fn ref(self: *Cmd, kind: gpu.Kind, tag: usize, h: anytype) usize {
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
        return gpu.stale(self.refs.items);
    }
};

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
            if (config.fail_result == vc.VK_ERROR_DEVICE_LOST) gpu.dead = true;
            return true;
        }
    }
    return false;
}

fn checkRange(r: vc.VkMappedMemoryRange) void {
    const m = gpu.mems[memoryIndex(r.memory)];
    const size = if (r.size == vc.VK_WHOLE_SIZE) 0 else r.size;
    if (!m.mapped or r.offset + size > m.data.len) gpu.violate(@src());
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
    /// The occlusion query running, and what passed so far: the fake runs no shader, so each draw counts as one.
    occlusion: ?struct { pool: usize, query: u32, passed: u64 = 0 } = null,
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
        if (gpu.bad(run.sets[i] == null, @src())) return false;
        const si = run.sets[i].?;
        const have = set_layouts[sets[si].layout];
        const need = set_layouts[want];
        if (gpu.bad(have.count != need.count, @src())) return false;
        for (have.bindings[0..have.count], need.bindings[0..need.count]) |a, b| {
            if (gpu.bad(a.binding != b.binding or a.element != b.element or a.descriptor_type != b.descriptor_type or a.stages != b.stages, @src())) return false;
        }
        for (sets[si].written[0..have.count], have.bindings[0..have.count]) |w, bind| {
            if (gpu.bad(w == null, @src())) return false; // a binding the shader may read was never written
            const stages = pipelineStages(bind.stages & shader_stages);
            const writes = bind.descriptor_type != vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER and bind.descriptor_type != vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE and p.shader_bindings.mayWrite(i, bind.binding);
            switch (w.?) {
                .buffer => |d| {
                    if (gpu.bad(gpu.gen(.buffer, d.buffer) != d.gen or !gpu.bufs[d.buffer].used or !gpu.bufs[d.buffer].bound, @src())) return false;
                    if (stages == 0) continue;
                    const access: u64 = if (bind.descriptor_type == vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER) vc.VK_ACCESS_2_UNIFORM_READ_BIT else vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT |
                        (if (writes) vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT else 0);
                    touchBuffer(d.buffer, d.offset, d.offset + d.range, .{ .stage = stages, .access = access });
                    if (writes) gpu.bufs[d.buffer].shader_written = true;
                },
                .sampler => |sm| if (gpu.bad(gpu.gen(.sampler, sm.slot) != sm.gen or !samplers[sm.slot].used, @src())) return false,
                .null_image => {},
                .image => |d| {
                    const v = views[d.view];
                    if (gpu.bad(gpu.gen(.view, d.view) != d.gen or !v.used or !gpu.imgs[v.image].used or !gpu.imgs[v.image].bound, @src())) return false;
                    // The descriptor was written with the layout the image is to be in when the shader reads it.
                    if (gpu.bad(gpu.imgs[v.image].layout != d.layout, @src())) return false;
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

fn recordDrawIndirect(cmd: vc.VkCommandBuffer, indexed: bool, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, count: u32, stride: u32) void {
    const slot = &cmds[cmdIndex(cmd)];
    if (slot.state != .recording) gpu.violate(@src());
    seen.draw_calls += 1;
    slot.ops.append(std.heap.page_allocator, .{ .draw_indirect = .{ .indexed = indexed, .buffer = slot.buf(buffer), .offset = offset, .count = count, .stride = stride } }) catch @panic("fake: out of memory");
}

/// A Vulkan 1.2 call, which needs a device of that version and its `drawIndirectCount` enabled.
fn recordDrawIndirectCount(cmd: vc.VkCommandBuffer, indexed: bool, buffer: vc.VkBuffer, offset: vc.VkDeviceSize, count_buffer: vc.VkBuffer, count_offset: vc.VkDeviceSize, max: u32, stride: u32) void {
    needsEnabled(2, seen.draw_indirect_count_enabled, @src());
    const slot = &cmds[cmdIndex(cmd)];
    if (slot.state != .recording) gpu.violate(@src());
    seen.draw_calls += 1;
    slot.ops.append(std.heap.page_allocator, .{ .draw_indirect = .{ .indexed = indexed, .buffer = slot.buf(buffer), .offset = offset, .count = max, .stride = stride, .count_buffer = slot.buf(count_buffer), .count_offset = count_offset } }) catch @panic("fake: out of memory");
}

/// The bytes of `size` at `offset` of `buffer` for an indirect command: a live buffer with the indirect usage, an offset on 4
/// bytes, and the range inside it. Null (a violation) otherwise. The command reads them, so they are touched as such.
fn indirectBytes(buffer: usize, offset: u64, size: u64) ?[]u8 {
    const b = gpu.bufs[buffer];
    if (gpu.bad(!b.used or !b.bound or b.usage & vc.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT == 0 or offset % 4 != 0 or offset + size > b.size, @src())) return null;
    touchBuffer(buffer, offset, offset + size, .{ .stage = stg.draw_indirect, .access = vc.VK_ACCESS_2_INDIRECT_COMMAND_READ_BIT });
    return gpu.bufferBytes(buffer, offset, size).?;
}

/// Runs an indirect draw: `count` records read from the buffer, each run as `execDraw` runs a draw. Vulkan wants
/// `multiDrawIndirect` for more than one record, a stride on 4 bytes holding a record, and `drawIndirectFirstInstance` for a record
/// whose first instance is not 0 (the records are read as the GPU would, so a record the port let through is caught). Each record
/// is logged as a draw. Records a shader may have written are not known, and run nothing (`gpu.Buf.shader_written`).
fn execDrawIndirect(run: *Run, d: @FieldType(Op, "draw_indirect")) void {
    const size: u64 = if (d.indexed) 20 else 16;
    // A count read from a buffer needs a stride holding a record whatever the most; more than one record needs
    // `multiDrawIndirect` unless the count is read.
    if (gpu.bad((d.count > 1 or d.count_buffer != null) and (d.stride % 4 != 0 or d.stride < size), @src())) return;
    if (gpu.bad(d.count > 1 and d.count_buffer == null and seen.core_features.multiDrawIndirect == 0, @src())) return;
    if (d.count == 0) return;
    var n = d.count;
    var unknown = false;
    if (d.count_buffer) |cb| {
        const word = indirectBytes(cb, d.count_offset, 4) orelse return;
        unknown = gpu.bufs[cb].shader_written;
        n = @min(n, std.mem.readInt(u32, word[0..4], .little));
    }
    const bytes = indirectBytes(d.buffer, d.offset, (d.count - 1) * @as(u64, d.stride) + size) orelse return;
    seen.indirect_draws += 1;
    if (unknown or gpu.bufs[d.buffer].shader_written) return;
    for (0..n) |k| {
        var w: [5]u32 = undefined;
        for (0..size / 4) |j| w[j] = std.mem.readInt(u32, bytes[k * d.stride + j * 4 ..][0..4], .little);
        const first_instance = if (d.indexed) w[4] else w[3];
        if (gpu.bad(first_instance != 0 and seen.core_features.drawIndirectFirstInstance == 0, @src())) continue;
        execDraw(run, if (d.indexed)
            .{ .indexed = true, .count = w[0], .instances = w[1], .first = w[2], .base_vertex = @bitCast(w[3]), .first_instance = w[4] }
        else
            .{ .indexed = false, .count = w[0], .instances = w[1], .first = w[2], .base_vertex = 0, .first_instance = w[3] });
    }
}

/// Runs an indirect dispatch: the counts read from the buffer, each within `maxComputeWorkGroupCount` (beyond is undefined
/// behaviour), then as `execDispatch` runs a dispatch. Counts a shader may have written run nothing, as records do.
fn execDispatchIndirect(run: *Run, d: @FieldType(Op, "dispatch_indirect")) void {
    const bytes = indirectBytes(d.buffer, d.offset, 12) orelse return;
    seen.indirect_dispatches += 1;
    if (gpu.bufs[d.buffer].shader_written) return;
    var count: [3]u32 = undefined;
    for (&count, 0..) |*n, j| n.* = std.mem.readInt(u32, bytes[j * 4 ..][0..4], .little);
    const most = config.devices[0].desc.limits.maxComputeWorkGroupCount;
    if (gpu.bad(count[0] > most[0] or count[1] > most[1] or count[2] > most[2], @src())) return;
    execDispatch(run, count);
}

fn execDispatch(run: *Run, count: [3]u32) void {
    defer run.barrier = null;
    if (gpu.bad(pass_active, @src())) return; // a dispatch is outside a render pass
    const pl = run.pipeline orelse return gpu.violate(@src());
    if (gpu.bad(pipelines[pl].graphics, @src())) return;
    if (!setsBound(run, pipe_layouts[pipelines[pl].layout], &pipelines[pl], vc.VK_SHADER_STAGE_COMPUTE_BIT)) return;
    if (gpu.log.dispatches < gpu.log.dispatch_log.len) {
        const b = run.barrier;
        gpu.log.dispatch_log[gpu.log.dispatches] = .{
            .count = count,
            .barrier = b != null,
            .src_stage = if (b) |x| x.srcStageMask else 0,
            .src_access = if (b) |x| x.srcAccessMask else 0,
            .dst_stage = if (b) |x| x.dstStageMask else 0,
            .dst_access = if (b) |x| x.dstAccessMask else 0,
        };
    }
    gpu.log.dispatches += 1;
    if (config.on_dispatch) |hook| hook(&.{ .count = count, .pipeline = pl, .sets = run.sets });
}

/// Runs a draw: it needs an open pass whose attachments are the formats the pipeline was made for, the pipeline's sets, a buffer
/// at every vertex binding it reads, the dynamic state set, and for an indexed draw an index buffer.
fn execDraw(run: *Run, d: @FieldType(Op, "draw")) void {
    if (gpu.bad(!pass_active, @src())) return; // outside a render pass
    const pl = run.pipeline orelse return gpu.violate(@src());
    const p = pipelines[pl];
    if (gpu.bad(!p.graphics or run.point != vc.VK_PIPELINE_BIND_POINT_GRAPHICS, @src())) return;
    if (gpu.bad(p.color_count != pass_count, @src())) return;
    for (pass_open[0..pass_count], p.color_formats[0..pass_count]) |a, f| {
        if (gpu.bad(gpu.imgs[views[a.view].image].format != f, @src())) return;
    }
    // The depth and stencil formats and the sample count are the pass's, and a pass that holds an aspect read-only (`readOnly`)
    // is not written to.
    const pass_depth_format = if (pass_depth) |a| gpu.imgs[views[a.view].image].format else 0;
    const pass_stencil_format = if (pass_stencil) |a| gpu.imgs[views[a.view].image].format else 0;
    if (gpu.bad(p.depth_format != pass_depth_format or p.stencil_format != pass_stencil_format or p.samples != pass_samples, @src())) return;
    if (gpu.bad((pass_depth != null and readOnly(pass_depth.?) and p.depth_write) or (pass_stencil != null and readOnly(pass_stencil.?) and p.stencil_write), @src())) return;
    if (!setsBound(run, pipe_layouts[p.layout], &p, vc.VK_SHADER_STAGE_VERTEX_BIT | vc.VK_SHADER_STAGE_FRAGMENT_BIT)) return;
    const viewport = run.viewport orelse return gpu.violate(@src());
    const scissor = run.scissor orelse return gpu.violate(@src());
    for (p.bindings, 0..) |binding, i| {
        if (!binding.described or binding.attributes == 0) continue;
        const v = run.vertex[i] orelse return gpu.violate(@src());
        if (gpu.bad(!gpu.bufs[v.buffer].used or !gpu.bufs[v.buffer].bound or gpu.bufs[v.buffer].usage & vc.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT == 0, @src())) return;
        touchBuffer(v.buffer, v.offset, gpu.bufs[v.buffer].size, .{ .stage = stg.vertex_input, .access = vc.VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT });
    }
    if (d.indexed) {
        const ix = run.index orelse return gpu.violate(@src());
        if (gpu.bad(!gpu.bufs[ix.buffer].used or !gpu.bufs[ix.buffer].bound or gpu.bufs[ix.buffer].usage & vc.VK_BUFFER_USAGE_INDEX_BUFFER_BIT == 0, @src())) return;
        touchBuffer(ix.buffer, ix.offset, gpu.bufs[ix.buffer].size, .{ .stage = stg.index_input, .access = vc.VK_ACCESS_2_INDEX_READ_BIT });
    }
    var info: gpu.Draw = .{
        .indexed = d.indexed,
        .count = d.count,
        .instances = d.instances,
        .first = d.first,
        .base_vertex = d.base_vertex,
        .first_instance = d.first_instance,
        .pipeline = pl,
        .sets = run.sets,
        .viewport = .{ .x = viewport.x, .y = viewport.y, .width = viewport.width, .height = viewport.height, .min_depth = viewport.minDepth, .max_depth = viewport.maxDepth },
        .scissor = .{ .x = scissor.offset.x, .y = scissor.offset.y, .width = scissor.extent.width, .height = scissor.extent.height },
        .stencil_reference = run.stencil_reference,
        .vertex = @splat(null),
        .index = if (run.index) |ix| .{ .buffer = ix.buffer, .offset = ix.offset, .index_type = ix.index_type } else null,
    };
    for (run.vertex, &info.vertex) |v, *out| out.* = if (v) |x| .{ .buffer = x.buffer, .offset = x.offset } else null;
    if (gpu.log.draws < gpu.log.draw_log.len) gpu.log.draw_log[gpu.log.draws] = info;
    gpu.log.draws += 1;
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
        const im = &gpu.imgs[ib.img];
        if (im.wait_mask != 0) {
            if (!covers(ib.src_stage, im.wait_mask)) gpu.violate(@src());
            im.wait_mask = 0;
        }
        // The barrier names every aspect the image has: a depth-stencil image needs both in one barrier.
        if (gpu.bad(ib.aspect != formatAspects(im.format), @src())) continue;
        // The old layout must be what the image is in (UNDEFINED discards the contents, which is allowed but the port
        // never does it for an image that has any).
        if (ib.old != im.layout and ib.old != vc.VK_IMAGE_LAYOUT_UNDEFINED) gpu.violate(@src());
        if (ib.old == vc.VK_IMAGE_LAYOUT_UNDEFINED and im.layout != vc.VK_IMAGE_LAYOUT_UNDEFINED and !im.swap) gpu.violate(@src());
        if (!ib.whole) gpu.violate(@src()); // the fake tracks one layout per image
        im.layout = ib.new;
    }
    // Images: each subresource takes the memory barriers and the image barriers of its image whose range holds it. A layout
    // transition replaces what the subresource held (see `hazard.barrierSubresource`).
    for (&gpu.imgs, 0..) |*im, k| {
        if (!im.used) continue;
        const mips_n: u32 = im.mips;
        const aspects = formatAspects(im.format);
        var hazardous = false; // one violation for an image, however many subresources of it are in the wrong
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
                    var transition: ?hazard.Transition = null;
                    for (b.images[0..b.image_count]) |ib| {
                        if (ib.img != k or ib.aspect != formatAspects(im.format)) continue;
                        const lvl = if (ib.levels == vc.VK_REMAINING_MIP_LEVELS) im.mips - ib.base_mip else ib.levels;
                        const lay = if (ib.layers == vc.VK_REMAINING_ARRAY_LAYERS) im.layers - ib.base_layer else ib.layers;
                        if (m < ib.base_mip or m >= ib.base_mip + lvl or l < ib.base_layer or l >= ib.base_layer + lay) continue;
                        const sc = barScope(ib.src_stage, ib.src_access, ib.dst_stage, ib.dst_access);
                        if (ib.old != ib.new) {
                            transition = .{ .scope = sc, .write = .{ .stage = ib.dst_stage, .access = vc.VK_ACCESS_2_MEMORY_WRITE_BIT }, .from_undefined = ib.old == vc.VK_IMAGE_LAYOUT_UNDEFINED };
                        } else {
                            scopes[n] = sc;
                            n += 1;
                        }
                    }
                    const hz = &im.hz[hazard.subresource(im.layers, m, l, p)];
                    hazardous = hazard.barrierSubresource(hz, scopes[0..n], transition) or hazardous;
                }
            }
        }
        if (hazardous) gpu.violate(@src());
    }
    // Buffers: the memory barriers, and the buffer barriers that name them.
    for (&gpu.bufs, 0..) |*buf, k| {
        if (!buf.used) continue;
        var named: [8]hazard.RangeBarrier = undefined;
        var n: usize = 0;
        for (b.bufs[0..b.buf_count]) |bb| {
            if (bb.buf != k) continue;
            const hi = if (bb.size == vc.VK_WHOLE_SIZE) buf.size else bb.offset + bb.size;
            named[n] = .{ .lo = bb.offset, .hi = hi, .scope = barScope(bb.scope.src_stage, bb.scope.src_access, bb.scope.dst_stage, bb.scope.dst_access) };
            n += 1;
        }
        hazard.barrierRanges(&buf.segs, globals, named[0..n]);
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
    if (cmd.state != .executable) gpu.violate(@src());
    // A command that names something destroyed since it was recorded is invalid as a whole.
    if (gpu.bad(cmd.stale(), @src())) return;
    var run: Run = .{};
    for (cmd.ops.items) |op| {
        traceOp(op, &run);
        if (outsideOnly(op) and gpu.bad(pass_active, @src())) continue;
        switch (op) {
            .copy => |cp| {
                const src = gpu.bufferBytes(cp.src, cp.src_offset, cp.size);
                const dst = gpu.bufferBytes(cp.dst, cp.dst_offset, cp.size);
                const broken = src == null or dst == null or cp.size == 0 or cp.src == cp.dst or
                    gpu.bufs[cp.src].usage & vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT == 0 or gpu.bufs[cp.dst].usage & vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT == 0;
                if (gpu.bad(broken, @src())) continue;
                touchBuffer(cp.src, cp.src_offset, cp.src_offset + cp.size, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_READ_BIT });
                touchBuffer(cp.dst, cp.dst_offset, cp.dst_offset + cp.size, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
                gpu.copyBuffer(cp.src, cp.src_offset, cp.dst, cp.dst_offset, cp.size);
            },
            .fill => |f| {
                if (gpu.bufferBytes(f.dst, f.offset, f.size) == null) return gpu.violate(@src());
                if (f.size % 4 != 0 or f.offset % 4 != 0) gpu.violate(@src());
                touchBuffer(f.dst, f.offset, f.offset + f.size, .{ .stage = vc.VK_PIPELINE_STAGE_2_CLEAR_BIT, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
                gpu.fillBuffer(f.dst, f.offset, f.size, f.value);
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
                if (gpu.bad(!pipelines[bp.pipeline].used or pipelines[bp.pipeline].graphics != (bp.point == vc.VK_PIPELINE_BIND_POINT_GRAPHICS), @src())) continue;
                run.pipeline = bp.pipeline;
                run.point = bp.point;
                seen.pipeline_binds += 1;
            },
            .set_viewport => |v| run.viewport = v,
            .set_scissor => |r| run.scissor = r,
            .set_stencil_reference => |ref| run.stencil_reference = ref,
            .bind_vertex => |bv| run.vertex[bv.binding] = .{ .buffer = bv.buffer, .offset = bv.offset },
            .bind_index => |bi| run.index = .{ .buffer = bi.buffer, .offset = bi.offset, .index_type = bi.index_type },
            .draw => |d| {
                execDraw(&run, d);
                if (run.occlusion) |*o| o.passed += 1;
            },
            .label_begin => run.labels += 1,
            .label_end => {
                if (gpu.bad(run.labels == 0, @src())) continue;
                run.labels -= 1;
            },
            .bind_sets => |bs| {
                for (bs.sets[0..bs.count], bs.first..) |si, at| {
                    if (gpu.bad(!sets[si].used, @src())) continue;
                    run.sets[at] = si;
                    seen.set_binds += 1;
                }
            },
            .dispatch => |count| execDispatch(&run, count),
            .draw_indirect => |d| {
                execDrawIndirect(&run, d);
                if (run.occlusion) |*o| o.passed += 1;
            },
            .dispatch_indirect => |d| execDispatchIndirect(&run, d),
            .buffer_image => |bi| execBufferImage(bi),
            .image_image => |ii| execImageImage(ii),
            .clear_image => |ci| execClear(ci),
            .begin_rendering => |br| execBegin(br),
            .end_rendering => execEnd(),
            .reset_queries => |q| execResetQueries(q),
            .write_timestamp => |q| execWriteTimestamp(q),
            .begin_query => |q| execBeginQuery(&run, q),
            .end_query => |q| execEndQuery(&run, q),
            .copy_queries => |q| execCopyQueries(q),
        }
    }
    if (run.labels != 0) gpu.violate(@src()); // a label left open at the end of the command buffer
    if (gpu.bad(pass_active, @src())) execEnd(); // a render pass left open at the end of the command buffer
}

/// Marks a view and its image as used by the submission that signals `signal`.
fn markViewInflight(view: usize, signal: u64) void {
    views[view].inflight = signal;
    gpu.imgs[views[view].image].inflight = signal;
}

fn layoutIs(actual: vc.VkImageLayout, wanted: vc.VkImageLayout) bool {
    return actual == wanted or actual == vc.VK_IMAGE_LAYOUT_GENERAL;
}

/// Executes a buffer-image copy region texel by texel, checking what Vulkan requires of it (usage, layout, aspect, bounds, offset
/// alignment); a miss is a violation and the copy does not happen.
fn execBufferImage(bi: anytype) void {
    const r = bi.region;
    const im = gpu.imgs[bi.img];
    const buf = gpu.bufs[bi.buf];
    gpu.log.image_copies += 1;
    touch(bi.img, bi.region.imageSubresource.mipLevel, 1, bi.region.imageSubresource.baseArrayLayer, bi.region.imageSubresource.layerCount, bi.region.imageSubresource.aspectMask, .{ .stage = stg.copy, .access = if (bi.to_image) vc.VK_ACCESS_2_TRANSFER_WRITE_BIT else vc.VK_ACCESS_2_TRANSFER_READ_BIT });
    const sub = r.imageSubresource;
    const want_usage: u32 = if (bi.to_image) vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT else vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    const buf_usage: u32 = if (bi.to_image) vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT else vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    const want_layout: vc.VkImageLayout = if (bi.to_image) vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL else vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    if (gpu.bad(!im.used or !buf.used or im.usage & want_usage == 0 or buf.usage & buf_usage == 0 or !layoutIs(im.layout, want_layout) or bi.layout != im.layout, @src())) return;
    const pl = plane(im.format, sub.aspectMask) orelse return gpu.violate(@src());
    if (gpu.bad(im.samples != 1 or sub.mipLevel >= im.mips or sub.baseArrayLayer + sub.layerCount > im.layers, @src())) return;
    const mw = gpu.mipDim(im.width, sub.mipLevel);
    const mh = gpu.mipDim(im.height, sub.mipLevel);
    const md = if (im.three_d) gpu.mipDim(im.depth, sub.mipLevel) else 1;
    const e = r.imageExtent;
    const o = r.imageOffset;
    if (gpu.bad(o.x < 0 or o.y < 0 or o.z < 0 or @as(i64, o.x) + e.width > mw or @as(i64, o.y) + e.height > mh or @as(i64, o.z) + e.depth > md or (!im.three_d and (o.z != 0 or e.depth != 1)), @src())) return;
    const row_texels: u64 = if (r.bufferRowLength == 0) e.width else r.bufferRowLength;
    const rows: u64 = if (r.bufferImageHeight == 0) e.height else r.bufferImageHeight;
    if (row_texels < e.width or rows < e.height) gpu.violate(@src());
    const texel = pl.size;
    // Vulkan wants the offset to be a multiple of the texel size (and of 4 for a depth-stencil image).
    const align_to: u64 = if (sub.aspectMask == vc.VK_IMAGE_ASPECT_COLOR_BIT) texel else 4;
    if (r.bufferOffset % align_to != 0) gpu.violate(@src());
    // The buffer bytes the region reaches: whole rows but the last, which stops with the image's width.
    const slices = @as(u64, sub.layerCount) * e.depth;
    if (slices != 0 and e.height != 0 and e.width != 0) {
        const last_row = (slices - 1) * rows + (e.height - 1);
        const end = r.bufferOffset + last_row * row_texels * texel + @as(u64, e.width) * texel;
        touchBuffer(bi.buf, r.bufferOffset, end, .{ .stage = stg.copy, .access = if (bi.to_image) vc.VK_ACCESS_2_TRANSFER_READ_BIT else vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    }
    gpu.copyBufferImage(.{
        .to_image = bi.to_image,
        .buf = bi.buf,
        .img = bi.img,
        .mip = sub.mipLevel,
        .base_layer = sub.baseArrayLayer,
        .layers = sub.layerCount,
        .offset = .{ @intCast(o.x), @intCast(o.y), @intCast(o.z) },
        .extent = .{ e.width, e.height, e.depth },
        .buf_offset = r.bufferOffset,
        .row_texels = row_texels,
        .rows = rows,
        .plane = pl,
    });
}

fn execImageImage(ii: anytype) void {
    const r = ii.region;
    const src = gpu.imgs[ii.src];
    const dst = gpu.imgs[ii.dst];
    gpu.log.image_copies += 1;
    const broken = !src.used or !dst.used or src.usage & vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT == 0 or dst.usage & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT == 0 or
        !layoutIs(src.layout, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL) or !layoutIs(dst.layout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL) or
        ii.src_layout != src.layout or ii.dst_layout != dst.layout or texelBytes(src.format) != texelBytes(dst.format) or src.samples != 1 or dst.samples != 1;
    if (gpu.bad(broken, @src())) return;
    if (ii.src == ii.dst and (r.srcSubresource.mipLevel == r.dstSubresource.mipLevel)) {
        const a0 = r.srcSubresource.baseArrayLayer;
        const b0 = r.dstSubresource.baseArrayLayer;
        if (src.three_d or (a0 < b0 + r.dstSubresource.layerCount and b0 < a0 + r.srcSubresource.layerCount)) gpu.violate(@src()); // a 3D subresource is the whole mip
    }
    const sub_s = r.srcSubresource;
    const sub_d = r.dstSubresource;
    const e = r.extent;
    const broken_range = sub_s.layerCount != sub_d.layerCount or sub_s.aspectMask != sub_d.aspectMask or sub_s.mipLevel >= src.mips or sub_d.mipLevel >= dst.mips or
        sub_s.baseArrayLayer + sub_s.layerCount > src.layers or sub_d.baseArrayLayer + sub_d.layerCount > dst.layers;
    if (gpu.bad(broken_range, @src())) return;
    touch(ii.src, sub_s.mipLevel, 1, sub_s.baseArrayLayer, sub_s.layerCount, sub_s.aspectMask, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_READ_BIT });
    touch(ii.dst, sub_d.mipLevel, 1, sub_d.baseArrayLayer, sub_d.layerCount, sub_d.aspectMask, .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    const pl = plane(src.format, sub_s.aspectMask) orelse return gpu.violate(@src());
    const sw = gpu.mipDim(src.width, sub_s.mipLevel);
    const sh = gpu.mipDim(src.height, sub_s.mipLevel);
    const sd = if (src.three_d) gpu.mipDim(src.depth, sub_s.mipLevel) else 1;
    const dw = gpu.mipDim(dst.width, sub_d.mipLevel);
    const dh = gpu.mipDim(dst.height, sub_d.mipLevel);
    const dd = if (dst.three_d) gpu.mipDim(dst.depth, sub_d.mipLevel) else 1;
    const so = r.srcOffset;
    const d_o = r.dstOffset;
    const broken_box = so.x < 0 or so.y < 0 or so.z < 0 or d_o.x < 0 or d_o.y < 0 or d_o.z < 0 or
        @as(i64, so.x) + e.width > sw or @as(i64, so.y) + e.height > sh or @as(i64, so.z) + e.depth > sd or
        @as(i64, d_o.x) + e.width > dw or @as(i64, d_o.y) + e.height > dh or @as(i64, d_o.z) + e.depth > dd;
    if (gpu.bad(broken_box, @src())) return;
    gpu.copyImageImage(.{
        .src = ii.src,
        .dst = ii.dst,
        .src_mip = sub_s.mipLevel,
        .dst_mip = sub_d.mipLevel,
        .src_layer = sub_s.baseArrayLayer,
        .dst_layer = sub_d.baseArrayLayer,
        .layers = sub_s.layerCount,
        .src_offset = .{ @intCast(so.x), @intCast(so.y), @intCast(so.z) },
        .dst_offset = .{ @intCast(d_o.x), @intCast(d_o.y), @intCast(d_o.z) },
        .extent = .{ e.width, e.height, e.depth },
        .plane = pl,
    });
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
        else => gpu.violate(@src()),
    }
    return n;
}

/// Sets every texel of a subresource to `texel`: the bytes of the aspect `aspect` only when `plane_filter`, else whole texels.
fn fillSubresource(im_index: usize, mip: u32, layer: u32, aspect: u32, texel: []const u8, plane_filter: bool) void {
    gpu.fillSubresource(im_index, mip, layer, if (plane_filter) plane(gpu.imgs[im_index].format, aspect) else null, texel);
}

fn execClear(ci: anytype) void {
    const im = gpu.imgs[ci.img];
    gpu.log.clears += 1;
    if (gpu.bad(!im.used or im.usage & vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT == 0 or !layoutIs(im.layout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL) or ci.layout != im.layout, @src())) return;
    const r = ci.range;
    const mips = if (r.levelCount == vc.VK_REMAINING_MIP_LEVELS) im.mips - r.baseMipLevel else r.levelCount;
    const layers = if (r.layerCount == vc.VK_REMAINING_ARRAY_LAYERS) im.layers - r.baseArrayLayer else r.layerCount;
    if (gpu.bad(r.baseMipLevel + mips > im.mips or r.baseArrayLayer + layers > im.layers, @src())) return;
    touch(ci.img, r.baseMipLevel, mips, r.baseArrayLayer, layers, r.aspectMask, .{ .stage = stg.clear, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT });
    var texel: [16]u8 = undefined;
    const has = formatAspects(im.format);
    if (ci.depth_stencil) {
        // Only the zero clear is modelled for depth-stencil: every plane gets zero bytes.
        if (ci.ds.depth != 0 or ci.ds.stencil != 0) @panic("fake: depth-stencil clear value other than zero");
        @memset(&texel, 0);
        // The aspects cleared must be depth or stencil ones the image has.
        if (gpu.bad(r.aspectMask == 0 or r.aspectMask & ~has != 0 or has == vc.VK_IMAGE_ASPECT_COLOR_BIT, @src())) return;
    } else {
        if (gpu.bad(r.aspectMask != vc.VK_IMAGE_ASPECT_COLOR_BIT or has != vc.VK_IMAGE_ASPECT_COLOR_BIT, @src())) return;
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
        else => gpu.violate(@src()),
    }
}

/// Begins one aspect (`aspect`, a Vulkan aspect bit) of the depth-stencil attachment `a`: the view shows it, the image can be a
/// depth-stencil attachment in the layout it is in, and the load op clears it or keeps it.
fn beginDepthAspect(a: Attachment, aspect: u32, br: anytype) void {
    const v = views[a.view];
    const im = gpu.imgs[v.image];
    const broken = !v.used or !im.used or im.usage & vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT == 0 or v.aspect & aspect == 0 or plane(im.format, aspect) == null or
        !layoutIs(im.layout, a.layout) or a.layout != im.layout or v.mips != 1 or v.layers != 1 or gpu.mipDim(im.width, v.base_mip) < br.width or gpu.mipDim(im.height, v.base_mip) < br.height;
    if (gpu.bad(broken, @src())) return;
    notePassSamples(im.samples);
    const read_only = readOnly(a);
    const tests = stg.early_tests | stg.late_tests;
    touch(v.image, v.base_mip, 1, v.base_layer, 1, aspect, .{ .stage = tests, .access = if (read_only) vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT else vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT |
        (if (a.load == vc.VK_ATTACHMENT_LOAD_OP_LOAD) vc.VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT else 0) });
    if (a.load != vc.VK_ATTACHMENT_LOAD_OP_CLEAR) return;
    gpu.log.pass_clears += 1;
    var texel: [4]u8 = undefined;
    if (aspect == vc.VK_IMAGE_ASPECT_DEPTH_BIT) {
        if (gpu.bad(!(a.ds.depth >= 0 and a.ds.depth <= 1), @src())) return;
        depthTexel(im.format, a.ds.depth, &texel);
    } else texel = .{ @truncate(a.ds.stencil), 0, 0, 0 };
    fillSubresource(v.image, v.base_mip, v.base_layer, aspect, &texel, true);
}

/// Whether a pass holds the depth or stencil aspect `a` read-only: it does not store it (`NONE`, from Vulkan 1.3), or it has it in
/// a read-only layout, where a store (all a Vulkan 1.1 render pass has) writes nothing.
fn readOnly(a: Attachment) bool {
    return a.store == vc.VK_ATTACHMENT_STORE_OP_NONE or a.layout == vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
}

/// The attachments of a pass all have the same sample count.
fn notePassSamples(samples: u32) void {
    if (pass_samples == 0) pass_samples = samples else _ = gpu.bad(pass_samples != samples, @src());
}

/// How a pass uses a color attachment it opens with load op `load`: it writes it, and reads it when it keeps what is there.
fn colorUse(load: vc.VkAttachmentLoadOp) Scope {
    return .{ .stage = stg.color_output, .access = vc.VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT | (if (load == vc.VK_ATTACHMENT_LOAD_OP_LOAD) vc.VK_ACCESS_2_COLOR_ATTACHMENT_READ_BIT else 0) };
}

/// What a depth or stencil attachment begins and ends with, in the terms every fake shares.
fn opsOf(a: Attachment) gpu.PassRecord.Ops {
    return .{
        .load = if (a.load == vc.VK_ATTACHMENT_LOAD_OP_CLEAR) .clear else .load,
        .store = switch (a.store) {
            vc.VK_ATTACHMENT_STORE_OP_DONT_CARE => .discard,
            vc.VK_ATTACHMENT_STORE_OP_NONE => .none,
            else => .store,
        },
    };
}

fn execBegin(br: anytype) void {
    var rec: gpu.PassRecord = .{ .colors = br.count, .depth = br.depth != null, .stencil = br.stencil != null };
    if (br.depth) |a| {
        rec.depth_layout = a.layout;
        rec.depth_load = a.load;
        rec.depth_store = a.store;
        rec.depth_clear = a.ds.depth;
        rec.depth_ops = opsOf(a);
    }
    if (br.stencil) |a| {
        rec.stencil_layout = a.layout;
        rec.stencil_load = a.load;
        rec.stencil_store = a.store;
        rec.stencil_clear = a.ds.stencil;
        rec.stencil_ops = opsOf(a);
    }
    if (gpu.bad(pass_active, @src())) return; // no nesting
    pass_active = true;
    pass_samples = 0;
    pass_depth = br.depth;
    pass_stencil = br.stencil;
    pass_count = br.count;
    for (br.att[0..br.count], 0..) |a, i| {
        pass_open[i] = a;
        const v = views[a.view];
        const im = gpu.imgs[v.image];
        const broken = !v.used or !im.used or im.usage & vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT == 0 or !layoutIs(im.layout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL) or a.layout != im.layout or
            v.mips != 1 or v.layers != 1 or gpu.mipDim(im.width, v.base_mip) < br.width or gpu.mipDim(im.height, v.base_mip) < br.height;
        if (gpu.bad(broken, @src())) continue;
        notePassSamples(im.samples);
        touch(v.image, v.base_mip, 1, v.base_layer, 1, vc.VK_IMAGE_ASPECT_COLOR_BIT, colorUse(a.load));
        if (a.resolve) |rv| {
            // A resolve target is a single-sampled attachment of the same format and size, and the source is multisampled.
            const rview = views[rv];
            const rim = gpu.imgs[rview.image];
            const rbroken = !rview.used or !rim.used or im.samples == 1 or rim.samples != 1 or rim.format != im.format or rim.usage & vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT == 0 or
                !layoutIs(rim.layout, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL) or a.resolve_layout != rim.layout or rview.mips != 1 or rview.layers != 1 or
                gpu.mipDim(rim.width, rview.base_mip) < br.width or gpu.mipDim(rim.height, rview.base_mip) < br.height;
            if (gpu.bad(rbroken, @src())) continue;
            touch(rview.image, rview.base_mip, 1, rview.base_layer, 1, vc.VK_IMAGE_ASPECT_COLOR_BIT, colorUse(vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE));
            rec.resolves += 1;
            if (rec.resolve_mode == 0) rec.resolve_mode = a.resolve_mode;
        }
        if (a.load == vc.VK_ATTACHMENT_LOAD_OP_CLEAR) {
            gpu.log.pass_clears += 1;
            var texel: [16]u8 = undefined;
            _ = clearTexel(im.format, a.color, &texel);
            fillSubresource(v.image, v.base_mip, v.base_layer, vc.VK_IMAGE_ASPECT_COLOR_BIT, &texel, false);
        } else if (a.load == vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE) {
            gpu.violate(@src()); // WebGPU has no such load op
        }
    }
    if (br.depth) |a| beginDepthAspect(a, vc.VK_IMAGE_ASPECT_DEPTH_BIT, br);
    if (br.stencil) |a| beginDepthAspect(a, vc.VK_IMAGE_ASPECT_STENCIL_BIT, br);
    rec.samples = pass_samples;
    if (gpu.log.passes < gpu.log.pass_log.len) gpu.log.pass_log[gpu.log.passes] = rec;
    gpu.log.passes += 1;
}

/// Resolves the multisampled color attachment `a` into its target, subresource by subresource.
fn execResolve(a: Attachment) void {
    const v = views[a.view];
    const rv = views[a.resolve.?];
    if (gpu.bad(!v.used or !rv.used, @src())) return;
    // The fake averages 8-bit unorm channels only.
    const averages = switch (gpu.imgs[v.image].format) {
        vc.VK_FORMAT_R8_UNORM, vc.VK_FORMAT_R8G8_UNORM, vc.VK_FORMAT_R8G8B8A8_UNORM, vc.VK_FORMAT_B8G8R8A8_UNORM => true,
        else => false,
    };
    gpu.resolve(v.image, v.base_mip, v.base_layer, rv.image, rv.base_mip, rv.base_layer, averages);
}

/// Poisons the aspect of a depth-stencil attachment a pass discarded.
fn poisonAspect(a: Attachment, aspect: u32) void {
    if (a.store != vc.VK_ATTACHMENT_STORE_OP_DONT_CARE) return;
    gpu.log.discards += 1;
    const v = views[a.view];
    if (!v.used) return;
    const poison: [16]u8 = @splat(gpu.discard_byte);
    fillSubresource(v.image, v.base_mip, v.base_layer, aspect, &poison, true);
}

fn execEnd() void {
    for (pass_open[0..pass_count]) |a| if (a.resolve != null) execResolve(a);
    for (pass_open[0..pass_count]) |a| {
        if (a.store != vc.VK_ATTACHMENT_STORE_OP_DONT_CARE) continue;
        gpu.log.discards += 1;
        const v = views[a.view];
        if (!v.used) continue;
        const poison: [16]u8 = @splat(gpu.discard_byte);
        fillSubresource(v.image, v.base_mip, v.base_layer, vc.VK_IMAGE_ASPECT_COLOR_BIT, &poison, false);
    }
    if (pass_depth) |a| poisonAspect(a, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    if (pass_stencil) |a| poisonAspect(a, vc.VK_IMAGE_ASPECT_STENCIL_BIT);
    pass_active = false;
    pass_count = 0;
    pass_depth = null;
    pass_stencil = null;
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
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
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
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations); // texelBytes
    impl.vkDestroyImage(dev, image, null);

    // A format the fake stores but cannot convert a clear value for: the clear is the violation.
    gpu.log.violations = 0;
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
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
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
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);

    // A layout transition that waits for the write fixes it, and so does a global memory barrier.
    gpu.log.violations = 0;
    h = try Harness.init(vc.VK_FORMAT_R8G8B8A8_UNORM, 1);
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    h.clearColor();
    h.transition(vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, write_bit, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    h.clearColor();
    const barrier: vc.VkMemoryBarrier2 = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER_2, .srcStageMask = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .srcAccessMask = write_bit, .dstStageMask = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT, .dstAccessMask = write_bit };
    impl.vkCmdPipelineBarrier2(h.cmd, &.{ .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO, .memoryBarrierCount = 1, .pMemoryBarriers = &barrier });
    h.clearColor();
    try h.finish();
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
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
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations); // recorded; judged when it executes
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT);
    const value: vc.VkClearDepthStencilValue = .{};
    // a color aspect on a depth-stencil image, then a depth clear of a color image
    const bad_range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .levelCount = 1, .layerCount = 1 };
    impl.vkCmdClearDepthStencilImage(h.cmd, h.image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &value, 1, &bad_range);
    try h.finish();
    try std.testing.expectEqual(@as(u32, 2), gpu.log.violations); // the first barrier, the color-aspect clear

    gpu.log.violations = 0;
    h = try Harness.init(vc.VK_FORMAT_R8G8B8A8_UNORM, 1);
    h.transition(vc.VK_IMAGE_LAYOUT_UNDEFINED, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    const depth_range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .levelCount = 1, .layerCount = 1 };
    impl.vkCmdClearDepthStencilImage(h.cmd, h.image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &value, 1, &depth_range);
    try h.finish();
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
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
    try std.testing.expect(gpu.log.violations >= 1);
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

    /// A buffer of `usage` holding `bytes`, written by the host, bound to the next kilobyte of the memory.
    fn hostBuffer(g: *Gfx, usage: u32, bytes: []const u8) !vc.VkBuffer {
        var b: vc.VkBuffer = null;
        try vk.check(impl.vkCreateBuffer(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = bytes.len, .usage = usage }, null, &b));
        try vk.check(impl.vkBindBufferMemory2(null, 1, &[_]vc.VkBindBufferMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_BUFFER_MEMORY_INFO, .buffer = b, .memory = g.memory, .memoryOffset = g.next_offset }}));
        g.next_offset += 1024;
        @memcpy(gpu.bufferBytes(bufferIndex(b), 0, bytes.len).?, bytes);
        return b;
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
    return gpu.log.violations;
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
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    const rec = gpu.log.pass_log[0];
    try std.testing.expect(rec.depth and !rec.stencil and rec.colors == 0);
    try std.testing.expectEqual(@as(f32, 0.5), rec.depth_clear);
    // the depth plane holds the clear value
    try std.testing.expectEqual(@as(f32, 0.5), @as(f32, @bitCast(gpu.imageSubresource(0, 0, 0).?[0..4].*)));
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

/// What a render pass object of the tests below is made of, with its framebuffer and begin info; the defaults are a valid one (a
/// four-sample color attachment resolving into a single-sampled one, and a four-sample combined depth-stencil attachment, on a
/// Vulkan 1.1 device), and each field breaks one thing.
const RpOpts = struct {
    version: u32 = vk.makeVersion(1, 1, 0),
    subpasses: u32 = 1,
    dependency: bool = false,
    color_final: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
    color_ref: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
    resolve_samples: u32 = 1,
    /// The layout of the depth image, its attachment and its reference, and the ops of each aspect.
    depth_layout: vc.VkImageLayout = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
    depth_load: vc.VkAttachmentLoadOp = vc.VK_ATTACHMENT_LOAD_OP_CLEAR,
    depth_store: vc.VkAttachmentStoreOp = vc.VK_ATTACHMENT_STORE_OP_STORE,
    stencil_load: vc.VkAttachmentLoadOp = vc.VK_ATTACHMENT_LOAD_OP_CLEAR,
    stencil_store: vc.VkAttachmentStoreOp = vc.VK_ATTACHMENT_STORE_OP_STORE,
    /// The framebuffer: its width, whether it binds the depth view where the resolve target belongs, and how many attachments it
    /// binds.
    fb_width: u32 = 4,
    fb_swapped: bool = false,
    fb_count: u32 = 3,
    /// The begin info: the render area's width, and how many clear values it has.
    area_width: u32 = 4,
    clear_count: u32 = 3,
    /// Destroys the resolve target's view between making the framebuffer and beginning the pass.
    destroy_view: bool = false,
};

/// Makes and begins a render pass object of `o` through raw calls and returns the violations.
fn rpViolations(o: RpOpts) !u32 {
    return rpRun(o, null);
}

/// `rpViolations`, keeping what the fake GPU logged in `log`.
fn rpRun(o: RpOpts, log: ?*gpu.Log) !u32 {
    reset(.{});
    defer reset(.{});
    defer if (log) |l| {
        l.* = gpu.log;
    };
    var g = try Gfx.init();
    const color_usage = vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    const rgba = vc.VK_FORMAT_R8G8B8A8_UNORM;
    const d24s8 = vc.VK_FORMAT_D24_UNORM_S8_UINT;
    const both = vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT;
    const color = try g.image(rgba, 4, color_usage);
    const resolved = try g.image(rgba, o.resolve_samples, color_usage);
    const depth = try g.image(d24s8, 4, vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    const views_made = [_]vc.VkImageView{ try g.view(color, rgba, vc.VK_IMAGE_ASPECT_COLOR_BIT), try g.view(resolved, rgba, vc.VK_IMAGE_ASPECT_COLOR_BIT), try g.view(depth, d24s8, both) };
    g.transition(color, vc.VK_IMAGE_ASPECT_COLOR_BIT, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    g.transition(resolved, vc.VK_IMAGE_ASPECT_COLOR_BIT, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    g.transition(depth, both, o.depth_layout);
    // The harness's barriers and submission are Vulkan 1.3's; the device is `o.version`'s for the pass.
    device_version = o.version;

    const color_layout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    const dont_load = vc.VK_ATTACHMENT_LOAD_OP_DONT_CARE;
    const dont_store = vc.VK_ATTACHMENT_STORE_OP_DONT_CARE;
    const atts = [_]vc.VkAttachmentDescription{
        .{ .format = rgba, .samples = 4, .loadOp = vc.VK_ATTACHMENT_LOAD_OP_CLEAR, .storeOp = dont_store, .stencilLoadOp = dont_load, .stencilStoreOp = dont_store, .initialLayout = color_layout, .finalLayout = o.color_final },
        .{ .format = rgba, .samples = o.resolve_samples, .loadOp = dont_load, .storeOp = vc.VK_ATTACHMENT_STORE_OP_STORE, .stencilLoadOp = dont_load, .stencilStoreOp = dont_store, .initialLayout = color_layout, .finalLayout = color_layout },
        .{ .format = d24s8, .samples = 4, .loadOp = o.depth_load, .storeOp = o.depth_store, .stencilLoadOp = o.stencil_load, .stencilStoreOp = o.stencil_store, .initialLayout = o.depth_layout, .finalLayout = o.depth_layout },
    };
    const color_ref: vc.VkAttachmentReference = .{ .attachment = 0, .layout = o.color_ref };
    const resolve_ref: vc.VkAttachmentReference = .{ .attachment = 1, .layout = color_layout };
    const depth_ref: vc.VkAttachmentReference = .{ .attachment = 2, .layout = o.depth_layout };
    const sub: vc.VkSubpassDescription = .{ .pipelineBindPoint = vc.VK_PIPELINE_BIND_POINT_GRAPHICS, .colorAttachmentCount = 1, .pColorAttachments = &color_ref, .pResolveAttachments = &resolve_ref, .pDepthStencilAttachment = &depth_ref };
    const subs = [2]vc.VkSubpassDescription{ sub, sub };
    const dependency: vc.VkSubpassDependency = .{ .srcSubpass = vc.VK_SUBPASS_EXTERNAL };
    var pass: vc.VkRenderPass = null;
    const pass_info: vc.VkRenderPassCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO,
        .attachmentCount = atts.len,
        .pAttachments = &atts,
        .subpassCount = o.subpasses,
        .pSubpasses = &subs,
        .dependencyCount = @intFromBool(o.dependency),
        .pDependencies = &dependency,
    };
    if (impl.vkCreateRenderPass(null, &pass_info, null, &pass) != vc.VK_SUCCESS) return gpu.log.violations;
    defer impl.vkDestroyRenderPass(null, pass, null);

    var bound = views_made;
    if (o.fb_swapped) std.mem.swap(vc.VkImageView, &bound[1], &bound[2]);
    var framebuffer: vc.VkFramebuffer = null;
    const fb_info: vc.VkFramebufferCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO, .renderPass = pass, .attachmentCount = o.fb_count, .pAttachments = &bound, .width = o.fb_width, .height = 4, .layers = 1 };
    if (impl.vkCreateFramebuffer(null, &fb_info, null, &framebuffer) != vc.VK_SUCCESS) return gpu.log.violations;
    if (o.destroy_view) impl.vkDestroyImageView(null, views_made[1], null);

    const clears = [3]vc.VkClearValue{ .{ .color = .{ .float32 = .{ 0, 0, 0, 1 } } }, .{ .color = .{ .float32 = .{ 0, 0, 0, 0 } } }, .{ .depthStencil = .{ .depth = 0.5, .stencil = 7 } } };
    const begin: vc.VkRenderPassBeginInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
        .renderPass = pass,
        .framebuffer = framebuffer,
        .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = o.area_width, .height = 4 } },
        .clearValueCount = o.clear_count,
        .pClearValues = &clears,
    };
    impl.vkCmdBeginRenderPass(g.cmd, &begin, vc.VK_SUBPASS_CONTENTS_INLINE);
    impl.vkCmdEndRenderPass(g.cmd);
    device_version = vk.required_version;
    try g.finish();
    impl.vkDestroyFramebuffer(null, framebuffer, null); // the submission completed
    return gpu.log.violations;
}

test "the fake begins a render pass object as the dynamic rendering of the same attachments, each aspect with its own clear value" {
    try std.testing.expectEqual(@as(u32, 0), try rpViolations(.{}));
    // A read-only layout is loaded and stored on Vulkan 1.1, and from 1.3 may be not stored.
    const read_only = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
    const load = vc.VK_ATTACHMENT_LOAD_OP_LOAD;
    try std.testing.expectEqual(@as(u32, 0), try rpViolations(.{ .depth_layout = read_only, .depth_load = load, .stencil_load = load }));
    const none = vc.VK_ATTACHMENT_STORE_OP_NONE;
    try std.testing.expectEqual(@as(u32, 0), try rpViolations(.{ .version = vk.required_version, .depth_layout = read_only, .depth_load = load, .stencil_load = load, .depth_store = none, .stencil_store = none }));

    // What the pass log and the trace keep of it.
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.heap.page_allocator);
    const saved = gpu.trace;
    defer gpu.trace = saved;
    gpu.trace = &out;
    var log: gpu.Log = undefined;
    _ = try rpRun(.{}, &log);
    const rec = log.pass_log[0];
    try std.testing.expect(rec.depth and rec.stencil);
    try std.testing.expectEqual(@as(u32, 1), rec.resolves);
    try std.testing.expectEqual(@as(u32, vc.VK_RESOLVE_MODE_AVERAGE_BIT), rec.resolve_mode);
    try std.testing.expectEqual(@as(f32, 0.5), rec.depth_clear);
    try std.testing.expectEqual(@as(u32, 7), rec.stencil_clear);
    // the depth line carries the depth clear only, the stencil line the stencil clear only, as dynamic rendering's two infos do
    try std.testing.expect(std.mem.indexOf(u8, out.items, "ds=0.5/0 ") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.items, "ds=0/7 ") != null);
}

test "the fake counts a render pass object, framebuffer or begin the port could never make" {
    const read_only = vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
    const load = vc.VK_ATTACHMENT_LOAD_OP_LOAD;
    const Case = struct { name: []const u8, opts: RpOpts };
    const cases = [_]Case{
        .{ .name = "two subpasses", .opts = .{ .subpasses = 2 } },
        .{ .name = "a subpass dependency", .opts = .{ .dependency = true } },
        .{ .name = "an attachment that changes layout in the pass", .opts = .{ .color_final = vc.VK_IMAGE_LAYOUT_GENERAL } },
        .{ .name = "a reference in another layout than its attachment", .opts = .{ .color_ref = vc.VK_IMAGE_LAYOUT_GENERAL } },
        .{ .name = "STORE_OP_NONE on a Vulkan 1.1 device", .opts = .{ .depth_layout = read_only, .depth_load = load, .stencil_load = load, .depth_store = vc.VK_ATTACHMENT_STORE_OP_NONE } },
        .{ .name = "clearing a read-only layout", .opts = .{ .depth_layout = read_only, .stencil_load = load } },
        .{ .name = "a read-only layout stored as nothing defined", .opts = .{ .depth_layout = read_only, .depth_load = load, .stencil_load = load, .stencil_store = vc.VK_ATTACHMENT_STORE_OP_DONT_CARE } },
        .{ .name = "resolving into a multisampled image", .opts = .{ .resolve_samples = 4 } },
        .{ .name = "a framebuffer of another attachment count", .opts = .{ .fb_count = 2 } },
        .{ .name = "a framebuffer whose views are not its attachments' formats", .opts = .{ .fb_swapped = true } },
        .{ .name = "a framebuffer larger than its views", .opts = .{ .fb_width = 8, .area_width = 8 } },
        .{ .name = "a render area that is not the whole framebuffer", .opts = .{ .area_width = 2 } },
        .{ .name = "a clear with no clear value", .opts = .{ .clear_count = 0 } },
        .{ .name = "a view destroyed after its framebuffer was made", .opts = .{ .destroy_view = true } },
    };
    for (cases) |case| {
        const violations = try rpViolations(case.opts);
        try expectViolated(std.debug.print, case.name, violations);
    }
}

test "the fake counts a framebuffer destroyed while its pass runs, and a pipeline given both a render pass and dynamic rendering formats" {
    reset(.{ .auto_complete = false });
    defer reset(.{});
    var g = try Gfx.init();
    const rgba = vc.VK_FORMAT_R8G8B8A8_UNORM;
    const im = try g.image(rgba, 1, vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT);
    const v = try g.view(im, rgba, vc.VK_IMAGE_ASPECT_COLOR_BIT);
    g.transition(im, vc.VK_IMAGE_ASPECT_COLOR_BIT, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    const layout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    const att: vc.VkAttachmentDescription = .{ .format = rgba, .samples = 1, .loadOp = vc.VK_ATTACHMENT_LOAD_OP_LOAD, .storeOp = vc.VK_ATTACHMENT_STORE_OP_STORE, .initialLayout = layout, .finalLayout = layout };
    const ref: vc.VkAttachmentReference = .{ .attachment = 0, .layout = layout };
    const sub: vc.VkSubpassDescription = .{ .pipelineBindPoint = vc.VK_PIPELINE_BIND_POINT_GRAPHICS, .colorAttachmentCount = 1, .pColorAttachments = &ref };
    var pass: vc.VkRenderPass = null;
    try vk.check(impl.vkCreateRenderPass(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO, .attachmentCount = 1, .pAttachments = &att, .subpassCount = 1, .pSubpasses = &sub }, null, &pass));
    var framebuffer: vc.VkFramebuffer = null;
    try vk.check(impl.vkCreateFramebuffer(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO, .renderPass = pass, .attachmentCount = 1, .pAttachments = &v, .width = 4, .height = 4, .layers = 1 }, null, &framebuffer));
    const begin: vc.VkRenderPassBeginInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO, .renderPass = pass, .framebuffer = framebuffer, .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = 4, .height = 4 } } };
    impl.vkCmdBeginRenderPass(g.cmd, &begin, vc.VK_SUBPASS_CONTENTS_INLINE);
    impl.vkCmdEndRenderPass(g.cmd);
    try g.finish();
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    impl.vkDestroyFramebuffer(null, framebuffer, null);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);

    const formats = [1]vc.VkFormat{rgba};
    const rendering: vc.VkPipelineRenderingCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO, .colorAttachmentCount = 1, .pColorAttachmentFormats = &formats };
    var layout_handle: vc.VkPipelineLayout = null;
    try vk.check(impl.vkCreatePipelineLayout(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO }, null, &layout_handle));
    var pipeline: vc.VkPipeline = null;
    const info: vc.VkGraphicsPipelineCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO, .pNext = &rendering, .renderPass = pass, .layout = layout_handle };
    try std.testing.expectEqual(vc.VK_ERROR_OUT_OF_HOST_MEMORY, impl.vkCreateGraphicsPipelines(null, null, 1, &info, null, &pipeline));
    try std.testing.expect(gpu.log.violations > 1);
    impl.vkDestroyRenderPass(null, pass, null);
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
    /// Draw through `vkCmdDrawIndexedIndirect`, of a record the host wrote (3 indices, 1 instance), with an index buffer bound.
    indexed_indirect: bool = false,
};

/// Makes a graphics pipeline of `o`, runs a pass of `o` that draws once with it, and returns the violations. An
/// `indexed_indirect` draw also has to have run as its record says.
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
    if (impl.vkCreateGraphicsPipelines(null, null, 1, &create, null, &pipeline) != vc.VK_SUCCESS) return gpu.log.violations;
    if (gpu.log.violations != 0) return gpu.log.violations;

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
    if (o.indexed_indirect) {
        const index = try g.hostBuffer(vc.VK_BUFFER_USAGE_INDEX_BUFFER_BIT, std.mem.sliceAsBytes(&[3]u32{ 0, 1, 2 }));
        const args = try g.hostBuffer(vc.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT, std.mem.sliceAsBytes(&[5]u32{ 3, 1, 0, 0, 0 }));
        impl.vkCmdBindIndexBuffer(g.cmd, index, 0, vc.VK_INDEX_TYPE_UINT32);
        impl.vkCmdDrawIndexedIndirect(g.cmd, args, 0, 1, 20);
    } else impl.vkCmdDraw(g.cmd, 3, 1, 0, 0);
    impl.vkCmdEndRendering(g.cmd);
    try g.finish();
    if (o.indexed_indirect) {
        try std.testing.expectEqual(@as(u32, 1), seen.indirect_draws);
        try std.testing.expectEqual(@as(u32, 1), gpu.log.draws);
        const d = gpu.log.draw_log[0].?;
        try std.testing.expect(d.indexed and d.count == 3 and d.instances == 1);
    }
    return gpu.log.violations;
}

test "the fake checks a draw's pipeline against the samples, depth and stencil formats of the pass and what the pass holds read-only" {
    // the pipelines below are made for the combined D32_SFLOAT_S8_UINT format of the pass: both aspects, one format
    const both = vc.VK_FORMAT_D32_SFLOAT_S8_UINT;
    try std.testing.expectEqual(@as(u32, 0), try drawViolations(.{ .pipe_depth_format = both, .pipe_stencil_format = both }));
    try std.testing.expectEqual(@as(u32, 0), try drawViolations(.{ .pipe_depth_format = both, .pipe_stencil_format = both, .depth_write = false, .read_only = true }));
    try std.testing.expectEqual(@as(u32, 0), try drawViolations(.{ .pipe_depth_format = both, .pipe_stencil_format = both, .indexed_indirect = true }));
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
        gpu.log.violations = 0;
        var im: vc.VkImage = null;
        const info: vc.VkImageCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .flags = m.flags, .imageType = vc.VK_IMAGE_TYPE_2D, .format = vc.VK_FORMAT_R8G8B8A8_UNORM, .extent = .{ .width = 4, .height = 4, .depth = 1 }, .mipLevels = m.mips, .arrayLayers = m.layers, .samples = m.samples, .tiling = vc.VK_IMAGE_TILING_OPTIMAL, .usage = m.usage };
        _ = impl.vkCreateImage(null, &info, null, &im);
        try std.testing.expect(gpu.log.violations > 0);
    }
    // a view of aspects the image lacks, and of a multisampled image as an array
    gpu.log.violations = 0;
    const depth = try g.image(vc.VK_FORMAT_D32_SFLOAT, 4, vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT);
    _ = try g.view(depth, vc.VK_FORMAT_D32_SFLOAT, vc.VK_IMAGE_ASPECT_DEPTH_BIT);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    var stencil_view: vc.VkImageView = null;
    _ = impl.vkCreateImageView(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = depth, .viewType = vc.VK_IMAGE_VIEW_TYPE_2D, .format = vc.VK_FORMAT_D32_SFLOAT, .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_STENCIL_BIT, .levelCount = 1, .layerCount = 1 } }, null, &stencil_view);
    try std.testing.expect(gpu.log.violations > 0);
    gpu.log.violations = 0;
    var array_view: vc.VkImageView = null;
    _ = impl.vkCreateImageView(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = depth, .viewType = vc.VK_IMAGE_VIEW_TYPE_2D_ARRAY, .format = vc.VK_FORMAT_D32_SFLOAT, .subresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_DEPTH_BIT, .levelCount = 1, .layerCount = 1 } }, null, &array_view);
    try std.testing.expect(gpu.log.violations > 0);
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
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    try std.testing.expectEqual(@as(u32, 1), seen.query_resets);
    try std.testing.expectEqual(@as(u32, 2), gpu.log.timestamp_writes);
    try std.testing.expectEqual(@as(?u64, 1000), queryValue(0, 0));
    try std.testing.expectEqual(@as(?u64, 2000), queryValue(0, 1));
    try std.testing.expectEqual(@as(?u64, null), queryValue(0, 2));
    try std.testing.expectEqual(vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, gpu.log.timestamp_log[1].?.stage);
    try std.testing.expectEqual(@as(u64, 2000), std.mem.readInt(u64, gpu.bufferContents(0).?[8..16], .little));
    try std.testing.expectEqual(@as(u32, 1), seen.query_copies);
    try std.testing.expectEqual(@as(u64, 8), seen.last_copy_stride);
    h.deinit();
    try std.testing.expectEqual(@as(i32, 0), seen.live_query_pools);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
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
            try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
            config.counter_value = 1;
            syncExecute();
            impl.vkDestroyCommandPool(null, h.cmd_pool, null);
            impl.vkDestroyBuffer(null, h.buffer, null);
            impl.vkFreeMemory(null, h.memory, null);
            continue;
        }
        try std.testing.expect(gpu.log.violations >= 1);
        h.deinit();
    }
}

test "the fake counts a copy of query results recorded inside a render pass instance as a violation, and one after it as none" {
    reset(timestampDevice());
    defer reset(.{});
    const h = try QueryHarness.init(2);
    impl.vkCmdResetQueryPool(h.cmd, h.pool, 0, 1);
    h.write(0);
    const info: vc.VkRenderingInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO, .layerCount = 1 };
    impl.vkCmdBeginRendering(h.cmd, &info);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    h.copy(0, 1, copy_flags);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    impl.vkCmdEndRendering(h.cmd);
    h.copy(0, 1, copy_flags);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    try h.submit();
    gpu.log.violations = 0;
    h.deinit();
}

test "the fake counts a timestamp pool the device cannot write timestamps to, or a pool of another type, as a violation, and truncates valid bits" {
    var cfg = timestampDevice();
    reset(cfg);
    defer reset(.{});
    var pool: vc.VkQueryPool = null;
    try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_PIPELINE_STATISTICS, .queryCount = 1 }, null, &pool));
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    impl.vkDestroyQueryPool(null, pool, null);
    try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_TIMESTAMP, .queryCount = max_queries + 1 }, null, &pool));
    try std.testing.expectEqual(@as(u32, 2), gpu.log.violations);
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
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    impl.vkDestroyQueryPool(null, pool, null);
    // An occlusion pool needs no timestamps.
    try vk.check(impl.vkCreateQueryPool(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = vc.VK_QUERY_TYPE_OCCLUSION, .queryCount = 1 }, null, &pool));
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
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
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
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
        const before = gpu.log.violations;
        const w: vc.VkWriteDescriptorSet = .{ .sType = vc.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = h.set, .dstBinding = binding, .descriptorCount = 1, .descriptorType = kind, .pImageInfo = &info };
        impl.vkUpdateDescriptorSets(null, 1, &w, 0, null);
        return gpu.log.violations - before;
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
    gpu.imgs[imageIndex(h.sampled_image)].bound = true; // the descriptors name images that have memory
    gpu.imgs[imageIndex(h.storage_image)].bound = true;
    run.sets[0] = setSlot(h.set);
    const before = gpu.log.violations;
    try std.testing.expect(!setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT));
    try std.testing.expect(gpu.log.violations > before);

    // Once both images are where the descriptors say, the read is clean (the sampled one is read, so it is not dirty either).
    gpu.imgs[imageIndex(h.sampled_image)].layout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    gpu.imgs[imageIndex(h.storage_image)].layout = vc.VK_IMAGE_LAYOUT_GENERAL;
    gpu.log.violations = 0;
    try std.testing.expect(setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT));
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    try std.testing.expectEqual(@as(u32, 2), seen.image_descriptor_reads);

    // A sampled image written and not yet made visible is a hazard for a read.
    gpu.imgs[imageIndex(h.sampled_image)].hz[0].w = .{ .stage = stg.copy, .access = vc.VK_ACCESS_2_TRANSFER_WRITE_BIT };
    gpu.log.violations = 0;
    _ = setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    gpu.imgs[imageIndex(h.sampled_image)].hz[0] = .{};

    // A sampler destroyed while the set still names it, and a view too.
    gpu.log.violations = 0;
    const sampler = h.sampler;
    impl.vkDestroySampler(null, sampler, null);
    try std.testing.expect(!setsBound(&run, layout, &compute_pipeline, vc.VK_SHADER_STAGE_COMPUTE_BIT));
    try std.testing.expect(gpu.log.violations > 0);
    gpu.log.violations = 0;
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
        return gpu.log.violations;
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

/// `fillThenCopy` with a `vkCmdPipelineBarrier` of `barriers` (the first synchronization API) between the fill and the copy.
fn fillThenCopy1(src_stage: vc.VkPipelineStageFlags, dst_stage: vc.VkPipelineStageFlags, barriers: []const vc.VkMemoryBarrier) !u32 {
    reset(.{});
    defer reset(.{});
    var r = try HazardRig.init();
    const a = try r.buffer();
    const b = try r.buffer();
    r.fill(a, 0, 256);
    impl.vkCmdPipelineBarrier(r.cmd, src_stage, dst_stage, 0, @intCast(barriers.len), barriers.ptr, 0, null, 0, null);
    r.copy(a, b, 0, 0, 64);
    return r.submit();
}

test "the hazard model judges a barrier of the first synchronization API as the synchronization2 one it widens to" {
    const transfer = vc.VK_PIPELINE_STAGE_TRANSFER_BIT;
    const write: vc.VkMemoryBarrier = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = vc.VK_ACCESS_TRANSFER_WRITE_BIT, .dstAccessMask = vc.VK_ACCESS_TRANSFER_READ_BIT };
    const all_memory: vc.VkMemoryBarrier = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = vc.VK_ACCESS_MEMORY_WRITE_BIT, .dstAccessMask = vc.VK_ACCESS_MEMORY_READ_BIT };
    const available: vc.VkMemoryBarrier = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER, .srcAccessMask = vc.VK_ACCESS_TRANSFER_WRITE_BIT };
    const visible: vc.VkMemoryBarrier = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_BARRIER, .dstAccessMask = vc.VK_ACCESS_TRANSFER_READ_BIT };
    const Case = struct { name: []const u8, src: vc.VkPipelineStageFlags, dst: vc.VkPipelineStageFlags, barriers: []const vc.VkMemoryBarrier, sync2: []const vc.VkMemoryBarrier2, hazards: u32 };
    const cases = [_]Case{
        .{ .name = "transfer to transfer", .src = transfer, .dst = transfer, .barriers = &.{write}, .sync2 = &.{memBarrier(xfer_w, xfer_r)}, .hazards = 0 },
        .{ .name = "all commands and all memory", .src = vc.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, .dst = vc.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, .barriers = &.{all_memory}, .sync2 = &.{memBarrier(.{ .stage = all_commands, .access = vc.VK_ACCESS_2_MEMORY_WRITE_BIT }, .{ .stage = all_commands, .access = vc.VK_ACCESS_2_MEMORY_READ_BIT })}, .hazards = 0 },
        .{ .name = "a first scope of TOP_OF_PIPE, which is no stage", .src = vc.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, .dst = transfer, .barriers = &.{visible}, .sync2 = &.{memBarrier(.{}, xfer_r)}, .hazards = 1 },
        .{ .name = "a first scope of another stage", .src = vc.VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, .dst = transfer, .barriers = &.{write}, .sync2 = &.{memBarrier(.{ .stage = stg.compute_shader, .access = xfer_write }, xfer_r)}, .hazards = 1 },
        .{ .name = "a second scope of another stage", .src = transfer, .dst = vc.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, .barriers = &.{write}, .sync2 = &.{memBarrier(xfer_w, .{ .stage = stg.fragment_shader, .access = xfer_read })}, .hazards = 1 },
        .{ .name = "availability and visibility in two barriers of one call, which do not chain", .src = transfer, .dst = transfer, .barriers = &.{ available, visible }, .sync2 = &.{ memBarrier(xfer_w, .{ .stage = stg.all_transfer }), memBarrier(.{ .stage = stg.all_transfer }, xfer_r) }, .hazards = 1 },
    };
    for (cases) |case| {
        try expectViolations(std.debug.print, case.name, case.hazards, try fillThenCopy1(case.src, case.dst, case.barriers));
        reset(.{});
        var r = try HazardRig.init();
        const a = try r.buffer();
        const b = try r.buffer();
        r.fill(a, 0, 256);
        r.barrier(case.sync2, &.{}, &.{});
        r.copy(a, b, 0, 0, 64);
        try expectViolations(std.debug.print, case.name, case.hazards, try r.submit());
        reset(.{});
    }
    // Without synchronization2 neither scope may be empty.
    try std.testing.expect(try fillThenCopy1(0, transfer, &.{}) > 1);
}

test "the first synchronization API's stages and accesses widen to the ones they stand for" {
    const top = vc.VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT;
    const bottom = vc.VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT;
    try std.testing.expectEqual(@as(u64, 0), widenStages(top, true));
    try std.testing.expectEqual(@as(u64, all_commands), widenStages(top, false));
    try std.testing.expectEqual(@as(u64, all_commands), widenStages(bottom, true));
    try std.testing.expectEqual(@as(u64, 0), widenStages(bottom, false));
    try std.testing.expectEqual(@as(u64, stg.index_input | stg.vertex_input | stg.fragment_shader), widenStages(vc.VK_PIPELINE_STAGE_VERTEX_INPUT_BIT | vc.VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, false));
    try std.testing.expectEqual(@as(u64, stg.all_transfer), widenStages(vc.VK_PIPELINE_STAGE_TRANSFER_BIT, true));
    const shader_rw = vc.VK_ACCESS_SHADER_READ_BIT | vc.VK_ACCESS_SHADER_WRITE_BIT;
    try std.testing.expectEqual(@as(u64, vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT | vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT | vc.VK_ACCESS_2_UNIFORM_READ_BIT), widenAccesses(shader_rw | vc.VK_ACCESS_UNIFORM_READ_BIT));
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

        // The same buffer barrier through the first synchronization API.
        reset(.{});
        var r1 = try HazardRig.init();
        const a1 = try r1.buffer();
        const b1 = try r1.buffer();
        r1.fill(a1, 0, 64);
        const one: vc.VkBufferMemoryBarrier = .{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER, .srcAccessMask = vc.VK_ACCESS_TRANSFER_WRITE_BIT, .dstAccessMask = vc.VK_ACCESS_TRANSFER_READ_BIT, .buffer = if (case.on_b) b1 else a1, .offset = case.offset, .size = case.size };
        impl.vkCmdPipelineBarrier(r1.cmd, vc.VK_PIPELINE_STAGE_TRANSFER_BIT, vc.VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, null, 1, &one, 0, null);
        r1.copy(a1, b1, 0, 128, 64);
        try expectViolations(std.debug.print, case.name, case.hazards, try r1.submit());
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

test "the fake runs an indirect dispatch of counts the host wrote as the dispatch they say, and counts one beyond the device's limit" {
    const S = struct {
        var devices = [1]Device{.{ .desc = .{} }};
    };
    S.devices[0].desc.limits.maxComputeWorkGroupCount = .{ 65535, 65535, 65535 };
    for ([_]u32{ 1, 65536 }) |value| {
        reset(.{ .devices = &S.devices });
        defer reset(.{});
        var r = try HazardRig.init();
        const b = try r.buffer();
        const im = try r.image();
        try r.computeSetup(b, im, false);
        var args: vc.VkBuffer = null;
        try vk.check(impl.vkCreateBuffer(null, &.{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = 12, .usage = vc.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT }, null, &args));
        try vk.check(impl.vkBindBufferMemory2(null, 1, &[_]vc.VkBindBufferMemoryInfo{.{ .sType = vc.VK_STRUCTURE_TYPE_BIND_BUFFER_MEMORY_INFO, .buffer = args, .memory = r.memory, .memoryOffset = r.next }}));
        r.next += 256;
        @memcpy(gpu.bufferBytes(bufferIndex(args), 0, 12).?, std.mem.sliceAsBytes(&[3]u32{ value, 1, 1 }));
        impl.vkCmdBindPipeline(r.cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, r.pipeline);
        impl.vkCmdBindDescriptorSets(r.cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, r.pipe_layout, 0, 1, &r.set, 0, null);
        impl.vkCmdDispatchIndirect(r.cmd, args, 0);
        const violations = try r.submit();
        try std.testing.expectEqual(@as(u32, 1), seen.indirect_dispatches);
        if (value == 1) {
            try std.testing.expectEqual(@as(u32, 0), violations);
            try std.testing.expectEqual(@as(u32, 1), gpu.log.dispatches);
            try std.testing.expectEqual([3]u32{ 1, 1, 1 }, gpu.log.dispatch_log[0].count);
        } else {
            try std.testing.expectEqual(@as(u32, 1), violations);
            try std.testing.expectEqual(@as(u32, 0), gpu.log.dispatches);
        }
    }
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
        if (got != hazards) std.debug.print("after a read, first scope stage {x}: expected {d} found {d} (line {d})\n", .{ src.stage, hazards, got, gpu.log.last_violation_line });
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
        if (got != hazards) std.debug.print("what follows, second scope stage {x}: expected {d} found {d} (line {d})\n", .{ dst.stage, hazards, got, gpu.log.last_violation_line });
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
            try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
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
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    try std.testing.expectEqual(@as(u16, 32768), @as(u16, @bitCast(gpu.imageSubresource(0, 0, 0).?[0..2].*)));
}

test "the fake resolves a multisampled attachment of a format it does not average to the sample they all agree on" {
    try std.testing.expectEqual(@as(u32, 0), try passViolations(.{ .color_format = vc.VK_FORMAT_R32_SFLOAT }));
}
