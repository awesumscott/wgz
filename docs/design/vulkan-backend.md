# Vulkan backend

The port's first backend and its default on Windows, Linux and Android (`zig-webgpu-port.md`, "Backends"); D3D12 is the second, on Windows (`d3d12-backend.md`). It implements exactly the functions in `src/port/port.zig`, for Linux, Windows and Android. Shaders arrive as SPIR-V plus reflection produced at build time (`wgsl-front-end.md`; the emitter is task 01M6SAAWM).

## Measured facts (2026-11-06)

Probes: a raw Vulkan program (translate-c'd `vulkan_core.h`, loader opened at runtime) and a wgpu-native v29.0.1.1 program through `wgz`, each run on lavapipe in WSL and on the Intel Arc 140T through `test-windows`-style interop.

- Versions: lavapipe (Mesa, llvmpipe LLVM 19.1.7) reports Vulkan 1.4.305. The Arc 140T Windows driver 101.8974 reports Vulkan 1.4.356, and Windows has `vulkan-1.dll`. Both have `timelineSemaphore`, `dynamicRendering` and `synchronization2`. WSL enumerates only llvmpipe.
- Memory:
  - lavapipe: one memory type (`DEVICE_LOCAL|HOST_VISIBLE|HOST_COHERENT|HOST_CACHED`) and one heap; `maxMemoryAllocationCount` 2^32−1, `bufferImageGranularity` 64, `nonCoherentAtomSize` 64.
  - Arc: types `0x1`, `0x7` and `0xF` on one 36 GB heap; `maxMemoryAllocationCount` 9,493,871, granularity 1.
  - Both are UMA, so every type that matters is host-visible.
- Arc formats and queues: `S8_UINT` is unsupported; `D24_UNORM_S8_UINT` and `X8_D24_UNORM_PACK32` are supported. `timestampPeriod` is 52.083 ns with 36 valid bits. Queue family 0 is graphics, compute and transfer.
- `R8_UNORM` storage: both devices support it, yet wgpu-native reports no `TextureFormatsTier1` (0x13) on either. Standard features wgpu-native reports on Vulkan: 0x2–0x5 (plus 0x6 on Arc), 0x9–0x11 and 0x15, never 0x1.
- wgpu-native v29 behaviour, identical on lavapipe, Arc Vulkan and Arc D3D12:
  - The uncaptured error fires synchronously inside the failing call.
  - A failed creation returns a non-null invalid object, and `GetSize` on it returns the descriptor's size. Using it is a validation error naming it.
  - An encoder error (an unaligned copy) is reported only at `finish`, which still returns non-null.
  - `mapAsync` never fires inside the call. On a buffer with no pending GPU work it fires at the next `processEvents`.
  - `unmap` of a pending map, and releasing a buffer with a pending map, fire `Aborted` synchronously inside that call.
  - `GetQueue` returns a distinct handle per call, each released.
  - `poll(false)` with nothing pending returns true.
  - `GetTimestampPeriod` returns Vulkan's `timestampPeriod`.
  - Releasing a device never fires its device-lost callback: not from `processEvents`, nor when the instance is released (measured 2026-12-03 on lavapipe). The port reports `Destroyed`, as `webgpu.h` says.
- Headers: the release zip's `webgpu.h` and `wgpu.h` are byte-identical to webgpu-headers at `673658bc2bd70ec39fc55ebe6bb0173cf6d0a603` (the submodule commit at wgpu-native `v29.0.1.1`) and to wgpu-native `v29.0.1.1:ffi/wgpu.h`.
- translate-c of Vulkan-Headers `v1.4.335` `vulkan_core.h` (`VK_NO_PROTOTYPES`) works with the pinned `translate_c` package on 0.17. The output is 1.27 MB, compiled lazily, and the probe exe is 138 KB at ReleaseSmall on Linux.
- Import libraries: Zig bundles none for `vulkan-1`. The NDK has `libvulkan.so` stubs.
- No consumer reads adapter limits (wgz, A2 and guitar-tutor checked). Feature queries are `timestamp_query` (GpuTimer, A2's map tests), `texture_formats_tier1` (one test) and the optional-feature test.

## Decisions

### Bindings and loading

- Bindings come from translate-c of `vulkan_core.h` with `VK_NO_PROTOTYPES`, through the `Translator` already used for `webgpu.h`.
  - Vulkan-Headers is a lazy `build.zig.zon` dependency (git tag `v1.4.335`, pinned by hash: a source download), fetched only when `-Dgpu-impl=port`.
  - The Win32 and Android surface create-info structs and their two PFNs are hand-declared in `vk.zig`, so translate-c needs neither `windows.h` nor the NDK's Vulkan headers.
- Against vulkan-zig: it adds a generator and a per-Zig-version branch to bump on every Zig upgrade, beside a translator wgz already pins. Its typed wrappers amount to the dispatch and result layer below, about 150 lines. Its generator was not run here: auto-mode policy refused executing the fetched code. It does have a `zig-0.17-compat` branch.
- Against hand-written bindings: no headers or SDK exist on this machine to check struct layouts against, while translate-c's layouts are exact by construction.
- Loader: opened at runtime, never linked.
  - Names: `libvulkan.so.1` on Linux, `libvulkan.so` on Android (`dlopen`; Android links the NDK's `libdl.so`), `vulkan-1.dll` on Windows (`LoadLibraryW`/`GetProcAddress` declared as kernel32 externs, since `std.DynLib` has no Windows implementation).
  - Linking would need an import library per target, which Zig lacks for Windows (measured).
  - A missing loader becomes `requestAdapter` → `Unavailable` instead of an exe that will not start.
  - Loaded on the first `wgpuCreateInstance`, refcounted across instances.
- Dispatch: `vk.zig` builds `BaseFns`, `InstanceFns` and `DeviceFns` at comptime from name lists. Each field has type `@field(c, "PFN_" ++ name)` and is loaded with `vkGet*ProcAddr`. A missing required entry rejects the adapter.
- Calls and results: every `VkResult`-returning call goes through `vk.call(op, f, args)`, which maps results to a Zig error set (`OutOfHostMemory`, `OutOfDeviceMemory`, `DeviceLost`, `SurfaceLost`, `OutOfDate`, `Timeout`, `NotReady`, `Unknown`) and holds the fault hook.
- Required version: a Vulkan 1.3 instance and device. That makes timeline semaphores, dynamic rendering, `synchronization2` and `maintenance4` core, so the backend has one code path: no render-pass/framebuffer cache, no fence pools, no extension fallbacks. Both test devices are 1.4. A device of Vulkan 1.1 or 1.2 (most of Android) takes the Vulkan 1.1 path instead (`android.md`, "Vulkan 1.1 path").
- Debug layer: with `WGZ_VK_VALIDATION=1` set and `VK_LAYER_KHRONOS_validation` installed, it is enabled and its messages go to `std.log`. It is not installed here, so no test relies on it.

### Headers in port builds

`webgpu.h` comes from webgpu-headers at `673658bc…` and `wgpu.h` from the wgpu-native git tag `v29.0.1.1`; both are lazy source dependencies (measured identical to the zip's copies). The build assembles them into a `WriteFiles` `include/webgpu/` dir for `src/c/wgz_c.h`. With that, a port build downloads no binary.

### Object model

- Handles and casts: every handle points to a Zig struct whose first field is `Object { refs: std.atomic.Value(u32), state: enum { valid, invalid, destroyed } }`. In Debug the struct also carries `magic: u32` and `kind`. `port.zig` converts handles with `obj.cast(T, handle, "wgpuFoo")`, which in Debug panics with the function name on a wrong-kind or freed handle.
- Refcounting: public and internal references share one count, and a release that reaches zero destroys at once. That is safe because every user keeps a reference:
  - device → adapter → instance;
  - each child → device;
  - view → texture;
  - bind group → layout and every bound buffer, view and sampler;
  - pipeline layout → bind group layouts;
  - pipeline → layout, auto layouts and modules;
  - encoder and command buffer → every object their commands reference (a ref list);
  - a submission → its command buffers' ref lists, until it retires.
- The queue is a field of the device: `GetQueue` adds a device reference and `QueueRelease` drops one. `AddRef` is not exported (wgz never calls it).
- Public references (the handle `requestDevice` or `createBuffer` returned, `GetQueue`) are also counted apart, as the instance's are: the last public release of a buffer fires its pending map as `Aborted`, and the last one of a device waits for the GPU and retires, which drops the references its submissions hold (otherwise a device whose handles are all gone but whose work never retires would live on).
- `destroy` (buffer, texture, query set) marks the object `destroyed` immediately. Its Vulkan objects and memory go to the device's deferred-free list keyed by `last_use_serial` and are freed when that serial retires.
- Allocation: each instance owns an allocator, reached from every object below it.
  - Debug: `std.heap.DebugAllocator`, whose leak check runs when the instance is torn down and panics listing the leaks.
  - Other modes: `std.heap.smp_allocator`.
  - Test builds wrap it in the fault allocator.
  - An encoder's command stream lives in an arena that is freed with its command buffer.
- Threads: wgz creates a device on one thread, uses it from the frame-loop render thread, and releases objects from either; the error callback runs on the calling thread.
  - Each device has one `std.Thread.Mutex` around its shared state: submissions, allocators, pending writes, the deferred list, descriptor pools, the state tracker and the semaphore slots of swapchains. Each surface has a mutex of its own (see "Surfaces and present").
  - The instance has one mutex for its adapter list and ready-callback list.
  - Encoders and passes are single-threaded, per `webgpu.h`.
  - Callbacks (uncaptured error, map, request, lost) are collected under the lock and fired after it is released, so they may call back into the API.

### Validation and errors

- Uncaptured errors: `device.fail(kind, "wgpuDeviceCreateBuffer", fmt, args)` formats `In wgpuDeviceCreateBuffer: <message>` into a stack buffer. The uncaptured callback fires synchronously before the call returns, as wgpu-native does. Error scopes are not implemented, since wgz imports none.
- Invalid objects:
  - A creation that fails validation, or hits a Vulkan out-of-memory (reported as `out_of_memory`), returns a non-null object in state `invalid`. It keeps the descriptor fields its getters return (size, width, height, format, count).
  - Only a failure to allocate the object struct itself returns null, which wgz turns into `CreateFailed`.
  - Any call given an invalid or destroyed object is a validation error naming the argument (`buffer is invalid`) and does nothing.
- Encoders: an encoder keeps its first error and ignores later commands. `finish` reports that error and returns an invalid command buffer.
- Submit: a submit containing an invalid, destroyed-resource or already-submitted command buffer is a validation error and submits nothing from that call. It never panics (wgpu-native does; see the session finding of 2026-10-16).
- Device lost: no further errors are reported, creations return invalid objects silently, submits do nothing and maps resolve `Aborted`.
- Rules: each call implements the WebGPU spec's validation steps for the descriptor fields wgz can produce. The slices list the calls they cover, and every rule gets a unit test in that call's `validate` function.
- Build mode: comptime `validation: bool` from `-Dport-validation=true|false`, default true in Debug and ReleaseSafe and false in ReleaseFast and ReleaseSmall.
  - `false` drops: usage-flag checks, alignment, format and descriptor compatibility, layout against shader, render-pass compatibility, encoder state machine and limit checks.
  - Always kept, first: object state (invalid, destroyed, mapped, lost). It comes from runtime events (out-of-memory, device loss, mapping) that build-time shader validation cannot rule out.
  - Always kept, second: bounds checks on everything that indexes host memory or a GPU range (mapped ranges, `writeBuffer`/`writeTexture`, copies, bind ranges, draw and index ranges). A miss there corrupts memory or faults the device instead of reporting an error.
  - What may go is what wgz's Debug suites already prove for its fixed call patterns, on both implementations, with shaders validated at build time.
  - wgz gets `gpu.validates` (comptime bool: true on wgpu-native and web, the option's value on the port). Tests that assert a validation error skip when it is false.

### Events and callbacks

- Callback modes: `AllowProcessEvents` (all wgz uses) and `AllowSpontaneous` (fires inline when ready). `WaitAnyOnly` panics in Debug: the port has no `wgpuInstanceWaitAny`, so such a callback could never fire. Futures carry ids from a counter and nothing reads them.
- Ready list: the instance keeps a list of pending callbacks, each tagged with its device (null for adapter requests). `requestAdapter` and `requestDevice` do their work synchronously and queue the callback.
- Serials: each device has one timeline semaphore and the counters `submitted` and `completed`. A submission record holds its serial, command buffers to recycle, ref lists, staging allocations and maps waiting on it.
- `retire` reads `vkGetSemaphoreCounterValue`, pops completed records (drop refs, free staging, recycle command buffers, run deferred frees), and moves maps whose serial has completed to the ready list.
- `mapAsync`:
  - A validation failure is reported as an error and queues the callback with `Error`.
  - Otherwise the buffer becomes `pending` and waits for `max(last_use_serial, pending_write_serial)`. Pending writes touching it are flushed (submitted) first. If the serial has already completed, the callback is queued at once.
  - It never fires inside the call (measured).
- Cancelled maps: `unmap` of a pending map, and a release that frees a buffer with a pending map, fire `Aborted` synchronously inside the call (measured).
- Pumping:
  - `wgpuInstanceProcessEvents` retires every device of the instance, then fires every ready callback.
  - `wgpuDevicePoll(wait, null)` flushes pending writes, waits if `wait` with `vkWaitSemaphores(submitted, hang_timeout)`, retires, and fires the ready callbacks tagged with this device. It returns `submitted == completed`. wgz always passes a null submission index; a non-null one is a Debug assertion.
- Hang timeout: 10 s by default. On expiry the device is lost with reason `Unknown` and the message names the stuck serial. The fault API lowers it.
- Device lost: the callback fires once through the ready list, on loss or with `Destroyed` when the device is torn down, and only when one was given (wgz's `DeviceOptions.on_lost`).

### Memory

- Sub-allocator (`alloc.zig`, pure, unit-tested without Vulkan):
  - Pools are keyed by `(memory type, linear | optimal)`, so `bufferImageGranularity` never applies.
  - Blocks are 32 MiB, or heap size / 8 when that is smaller. Each block has a first-fit, offset-ordered free list with coalescing.
  - Requests of 8 MiB or more, or with `prefersDedicatedAllocation`, get their own `vkAllocateMemory`.
  - An empty block is freed unless it is the pool's last.
  - The reason is Android drivers that report the minimum `maxMemoryAllocationCount` of 4096; both test devices are effectively unlimited.
- Memory types:
  - Buffers and textures without map usage: `DEVICE_LOCAL`.
  - `MAP_READ`: `HOST_VISIBLE`, preferring `HOST_CACHED`.
  - `MAP_WRITE` and staging: `HOST_VISIBLE|HOST_COHERENT`.
  - Host-visible blocks are mapped once when created and stay mapped. Non-coherent ranges are invalidated when a read map completes and flushed on unmap, rounded to `nonCoherentAtomSize`.
- Mapping: `getMappedRange` returns a slice of the persistent mapping after the state and range checks. `mappedAtCreation` on memory that is not host-visible maps a staging allocation instead, and `unmap` records the copy into pending writes.
- Zero-init (WebGPU requires it):
  - Buffers are `memset` when host-visible, otherwise filled with `vkCmdFillBuffer` in pending writes.
  - Textures are initialised lazily (Dawn-style), never at creation. Each texture has a bit per subresource (mip, layer, and depth or stencil aspect), set when its contents are defined, kept beside the state tracker and touched only where queue order is known: `translate.record` and the pending-writes recorders, both under the device mutex. Every image still gets `TRANSFER_DST` internally.
    - Creation leaves every bit clear and emits no clear.
    - `storeOp` store, or a copy that overwrites whole subresources (all of a mip level for each layer, all slices of a 3D mip), sets the bits. `storeOp` discard stores with `DONT_CARE` and clears them.
    - `loadOp` load on a clear bit is rewritten to `LOAD_OP_CLEAR` with a zero clear value. That rewrite is the only way to zero a transient attachment, and it covers depth and multisampled attachments too (c3).
    - A copy source, a partial copy destination and, from c4, a sampled or storage binding emit `vkCmdClearColorImage`/`vkCmdClearDepthStencilImage` for the clear bits of the subresources they touch, right before that use's barrier (`translate.ensureInit`), and set them. These commands work outside a pass and on multisampled images; only transient attachments cannot be cleared that way. A depth-stencil texture clears each aspect on its own, so reading stencil leaves depth alone.
  - Swapchain images are not cleared; their load op decides.
  - A format with one aspect resolves aspect `All` to it. `stencil8` on `D24_UNORM_S8_UINT` therefore names `STENCIL` in copies, views and sampled bindings (VUID-VkDescriptorImageInfo-imageView-01976), while barriers and clears name every aspect the Vulkan image has. An attachment view of it (c3) names what the render pass needs.
- Pending writes: a device-owned command buffer collecting `writeBuffer`/`writeTexture` copies, zero-inits and mapped-at-creation copies. The next `vkQueueSubmit2` submits it first, in the same batch. `poll` and `mapAsync` flush it when non-empty.
- Staging: each write takes its own allocation from the upload pool, freed when the consuming serial retires. `writeTexture` repacks rows tightly, so the copy's `bufferRowLength` is always the copy width and any source `bytesPerRow` works.

### Synchronization

- Deferred recording:
  - Encoders record into a CPU command stream. `finish` validates it.
  - `submit` translates every command buffer of the call into Vulkan, under the device lock and in submission order, so barriers are computed against the exact global resource state. No submit-time prologue is needed, and render-pass barriers can come before `vkCmdBeginRendering` because the pass's whole usage set is known.
  - Translation uses one primary command buffer per submit call, recycled by serial.
- State tracker (`state.zig`, pure and backend-neutral since S1 of `d3d12-backend.md`; the stages, accesses, layouts and barriers below are `vulkan/sync.zig`'s):
  - Buffers are tracked whole: last write (stage, access) and the read stages since it.
  - Textures are tracked whole: one layout plus last write and reads since, with the reads made visible per usage inside the current layout (a layout change makes none visible).
  - A usage scope that needs two layouts on different subresources of one texture uses `GENERAL` for that scope. A copy inside one texture is such a scope (`useScope` over copy source and destination), and `TextureState.useScope` returns one barrier computed against the state before the scope, so its usages do not wait for each other. This is built in c1.
  - A pass's usage set is gathered from the commands between its `begin_render_pass` and `end_render_pass` entries of the stream. c1's passes hold only their attachments; c2 extends the gathering to the bound resources.
- Usage table (stage, access, layout per usage): copy source and destination, vertex, index, uniform, storage read and read-write per shader stage, sampled, storage texture, color attachment, depth-stencil attachment and depth-stencil read-only, resolve, query-resolve destination, present.
- Barriers: emitted before each copy and dispatch, and before each render pass for its usage set (gathered while the pass records). Read after read in the same layout needs none; any write or layout change gets one.
  - All of them go into one `vkCmdPipelineBarrier2`: one global memory barrier covers the buffers, plus image barriers for layout changes.
  - Dispatches are separate usage scopes, so a storage write in one dispatch is barriered before the next one that touches the resource.
  - Waiting on the timeline does not make GPU writes visible to the host (coherent memory only spares the flush and invalidate), so a command buffer that writes a `MAP_READ` buffer ends with a global barrier to the `HOST` stage.
- One queue, so there are no queue-family ownership transfers.
- The fake driver checks the port's barriers against the Vulkan rules (`vulkan/fake_vk.zig` expands the stages and accesses, `fake/hazard.zig` holds the rules). It runs every submission's commands in order and judges each use, a (stage, access) pair, against a record kept for every image subresource and every byte range of a buffer:
  - Writes: copies, fills, clears, resolves and query copies; render-pass attachments (color, depth and stencil, written when the pass begins); storage-buffer and storage-image descriptors, read and written unless the shader's SPIR-V declares the binding `NonWritable`; layout transitions, which are writes in the barrier's own second scope. Reads: copy sources, sampled and uniform descriptors, vertex and index buffers.
  - A use after a write needs a barrier whose first scope covers the write's stage and access (or that chains to one that did, through its stages) and whose second scope covers the use's stage and access. A write after reads needs an execution dependency only: first scope on each read's stage, second scope on the write's. A layout transition needs the same of what came before, and what follows must lie in its second scope.
  - A barrier covers only what it names: a memory barrier everything, an image barrier its subresource range, a buffer barrier its byte range. The barriers of one call do not chain. Stage groups (`ALL_COMMANDS`, `ALL_GRAPHICS`, `ALL_TRANSFER`) and `MEMORY_*`/`SHADER_*` access groups expand, and a first scope also covers the stages logically before it in its pipeline, a second scope those after. The model is approximate in two ways, both lenient: a write that more than four barriers made visible to different scopes widens the last one, and a descriptor's stages are the layout's visibility, not the stages the shader uses.
  - A copy, fill, clear, barrier, dispatch or query reset or copy inside a render pass is a violation, also in a pass with no color attachment.
  - Handles carry a generation (bits 32 and up) that destroying the object bumps. A command buffer remembers the generation of every handle it was given, and a descriptor the generation of what it names: using one whose object is gone, its slot reused or not, is a violation at execution.
  - Host access is not modelled beyond the `HOST` barrier counter: a mapped read is not a Vulkan call the fake sees.
  - The port's tests give the fake SPIR-V that declares the resources of their reflection (`compute_tests.Source.init` appends the decorations), so a read-only binding is read-only to the fake too.

### Adapter reporting

- Accepted physical devices: `apiVersion` ≥ 1.3, a queue family with `GRAPHICS|COMPUTE`, and the features `independentBlend`, `fragmentStoresAndAtomics`, `fullDrawIndexUint32`, `depthBiasClamp`, `robustBufferAccess` (buffer and texel accesses are the only ones lowering leaves unclamped) and `uniformBufferStandardLayout` (a `mat2x2` in a uniform buffer has a column stride of 8, which std140 cannot express). The device enables, beyond those (`spirv-emitter.md`, "What the port's device must enable"):
  - always, since Vulkan 1.3 requires them: `robustImageAccess`, `shaderDemoteToHelperInvocation` (`discard` continues as a helper invocation), `shaderZeroInitializeWorkgroupMemory` (workgroup variables start as zero);
  - on a device asked for `shader_int64`: `shaderInt64`, and for `shader_int64_atomics` also `shaderBufferInt64Atomics` and `shaderSharedInt64Atomics` (`VK_KHR_shader_atomic_int64` below Vulkan 1.2 on the 1.1 path);
  - when the device has them: `samplerAnisotropy`, `VK_KHR_swapchain`, and the three that only some modules need, `shaderStorageImageExtendedFormats`, `shaderStorageImageWriteWithoutFormat` and `sampleRateShading`. A pipeline whose module needs a missing one is a validation error at pipeline creation.
- `requestAdapter`:
  - Backend: `backendType` must be `Undefined` or `Vulkan`; anything else gets `Unavailable`.
  - Fallback: `forceFallbackAdapter` takes only `PHYSICAL_DEVICE_TYPE_CPU` (lavapipe). With none, the status is `Unavailable`. Windows has no CPU Vulkan device, while wgpu-native picks WARP there, which affects one test (slice a1).
  - Ranking: discrete before integrated before virtual before CPU; `low_power` swaps the first two.
- Info: `device` = `deviceName`, `description` = `driverName driverInfo`, `vendor` and `architecture` empty, `backendType` Vulkan, `adapterType` from `deviceType`, plus `vendorID` and `deviceID`. The strings are allocated and freed by `wgpuAdapterInfoFreeMembers`. Headless's name on lavapipe is then `llvmpipe (LLVM 19.1.7, 256 bits)`, as with wgpu-native.
- Features: the port reports a feature when the Vulkan device supports it and the slice that implements it has landed, never otherwise.

  | Feature | Vulkan condition | Slice |
  |---|---|---|
  | `timestamp_query` | `timestampComputeAndGraphics` and `timestampPeriod` > 0 | c5 |
  | `depth32float_stencil8` | `D32_SFLOAT_S8_UINT` depth-stencil attachment and sampled | c3 |
  | `float32_filterable` | `SAMPLED_IMAGE_FILTER_LINEAR` on R32/RG32/RGBA32 float, each also a usable image | c4 |
  | `float32_blendable` | `COLOR_ATTACHMENT` and `COLOR_ATTACHMENT_BLEND` on the same | c4 |
  | `bgra8_unorm_storage` | `STORAGE_IMAGE` on `B8G8R8A8_UNORM`, also a usable image | c4 |

  Never reported:
  - `texture_formats_tier1`/`tier2`: wgpu-native v29 reports neither on either measured Vulkan adapter, so r8unorm storage stays unavailable exactly as in the default build.
  - `shader_f16`, `subgroups`, clip distances, dual-source blending and primitive index: the front end has none of them.
  - `depth_clip_control` and compression formats: wgz uses none.
  - `CoreFeaturesAndLimits`: wgpu-native does not report it either.
- Limits: each starts at the WebGPU default and is raised to the Vulkan value the port can honour.
  - Texture sizes come from `maxImageDimension*`, and `maxBindGroups` is `min(maxBoundDescriptorSets, 8)`.
  - Per-stage counts come from `maxPerStageDescriptor*`; binding sizes from `maxUniformBufferRange`/`maxStorageBufferRange`; `maxBufferSize` from `maintenance4`; vertex and compute limits from their Vulkan counterparts.
  - Offset alignments are `max(Vulkan, 32)` (wgpu-native reports 32 on lavapipe, where Vulkan says 16).
  - `maxInterStageShaderVariables` is `min(maxVertexOutputComponents, maxFragmentInputComponents) / 4 − 1`, which gives 31, as measured.
  - Nothing reads these, so parity with wgpu-native's numbers is not a goal. The port enforces what it reports.
- `requestDevice`: features outside the adapter's, or limits beyond them, end the request with status `Error` and a message. Unset limits get the defaults. Several devices per adapter are allowed (the optional-feature test makes a second one).
- Format table (`format.zig`): for each WebGPU format wgz can name it holds the texel size, aspects and the spec's capabilities (renderable, blendable, multisample, storage including feature-gated ones, sample types); `vulkan/format.zig` holds the VkFormats and turns `optimalTilingFeatures` and the sample counts into the neutral capabilities the core intersects them with.
  - `depth24plus` uses `X8_D24_UNORM_PACK32` if it is a depth attachment, else `D32_SFLOAT`.
  - `depth24plus-stencil8` uses `D24_UNORM_S8_UINT`, else `D32_SFLOAT_S8_UINT`.
  - `stencil8` uses `S8_UINT`, else either of those two (Arc lacks `S8_UINT`).

### Surfaces and present

- Extensions: the instance enables `VK_KHR_surface`, `VK_KHR_win32_surface` and `VK_KHR_android_surface` when the loader offers them, and `VK_EXT_debug_utils` for debug groups. Without `VK_KHR_swapchain` on the device, `configure` is an error.
- Objects (`surface.zig`):
  - A `Surface` (the handle) owns a `Native` (the `VkSurfaceKHR`, which holds the instance) and, while configured, a device reference and a `Swapchain`.
  - A swapchain holds the device and the `Native`; it owns the images, the acquire-semaphore ring and one render-finished semaphore per image.
  - Each surface texture holds its swapchain, so the swapchain and the window live until the last texture, view and submission using them is gone. Its destruction first waits for the queue to idle (presentation included).
  - `Surface.mutex` serialises configure, unconfigure, acquire and present, which a swapchain's calls need. It is the outermost lock: acquire and present take the queue and device mutexes while holding it, and nothing the device does takes it. References, errors and loss callbacks wait until it is released (`Pending.settle`).
  - The device has a `queue_mutex` for `vk_queue`. The lock order is surface, queue, device: whatever submits (`Queue.submit`, the present, and `poll`, `mapAsync` and the last release when they have pending writes to send, through `Device.lockForFlush`) takes the queue mutex before the device mutex and keeps it across `vkQueueSubmit2`; the present keeps it from its submit to `vkQueuePresentKHR`; a swapchain's idle wait takes it alone. The device mutex is never held while waiting for the queue, so a present that blocks in the driver stalls only the threads that want the queue. The one exception is a `vkQueueSubmit2` that fails with `DEVICE_LOST`: it waits for the queue to idle before the loss frees what earlier submissions use (at once on a lost GPU; an injected loss leaves the real GPU running).
- Creation and capabilities:
  - `wgpuInstanceCreateSurface` reads the HWND or ANativeWindow chain and creates the matching `VkSurfaceKHR`. It returns null, which wgz turns into `CreateFailed`, when there is no such source, the platform extension is missing or Vulkan refuses: creation has no device to report to.
  - `GetCapabilities` maps surface formats to WebGPU formats in driver order: BGRA8 and RGBA8 (UNORM and SRGB), RGBA16F, RGB10A2, with the `SRGB_NONLINEAR` colour space.
    - Present modes come in `webgpu.h` order; alpha modes as opaque, premultiplied, unpremultiplied, inherit, so that `Auto` is the first.
    - Usages follow `supportedUsageFlags`: `render_attachment` (colour attachment), `texture_binding` (sampled), `copy_dst` (transfer destination) and `copy_src` (transfer source and destination, since every texture is cleared before its first read).
    - A device without `VK_KHR_swapchain`, or a queue family that cannot present to the window, gets `Error` and empty capabilities.
    - The arrays come from the allocator `wgpuAdapterGetInfo` uses and `FreeMembers` frees them.
- `configure`:
  - Validates the format, usage, present mode and alpha mode against the capabilities, and refuses view formats. A problem is an uncaptured validation error of the device, as in wgpu-core, and the previous configuration stays.
  - Recreating: the new swapchain is created with `oldSwapchain` and the old one released. It is destroyed with its last user, since a view of an earlier frame can still hold it.
  - `unconfigure` destroys a swapchain nothing else uses at once. One that is still used is kept as `retired`, for the next configure to pass as `oldSwapchain` (a window belongs to one unretired swapchain).
  - A configure that fails after validation leaves the surface unconfigured and reports the failure (device loss as a loss).
  - Extent: the configured size, clamped to the min and max image extent. A zero extent (a minimised window) makes no swapchain: the surface is configured, and acquires report `Outdated` until it is configured again.
  - Image count: `max(minImageCount, 2)`, or `max(minImageCount, 3)` for mailbox, clamped to `maxImageCount`. `frame_loop` renders on demand and presents at most one frame per wake, so a third FIFO image would add one vsync of latency and no throughput. A driver that makes more images than asked for is used whole.
  - `preTransform` is the surface's `currentTransform` when it supports it (Android 10+ calls any other transform suboptimal, so a rotated device would be suboptimal for good), else `IDENTITY`, else `currentTransform`. The images are then in the surface's orientation; wgz exposes no rotation yet, and `currentExtent` already has width and height swapped for a rotated surface. Alpha mode `Auto` is the first supported mode, which is `OPAQUE` when supported.
  - The image usage is the texture usage's Vulkan flags (which always include `TRANSFER_DST`) limited to `supportedUsageFlags`.
- Acquire (`getCurrentTexture`):
  - `vkAcquireNextImageKHR` runs with a 100 ms timeout and no device lock. That bound keeps `FrameLoop.stop` under its tested 500 ms, and an occluded or hidden window becomes `Timeout`, which `frame_loop` already retries with backoff while keeping the owed frame, instead of parking the render thread in the driver.
  - Results: `SUCCESS` → `SuccessOptimal`, `SUBOPTIMAL` → `SuccessSuboptimal`, `TIMEOUT`/`NOT_READY` → `Timeout`, `OUT_OF_DATE` → `Outdated`, `SURFACE_LOST` → `Lost`; `DEVICE_LOST` and out-of-memory → `Error`, with device loss recorded.
  - `Outdated` and `Lost` are remembered until the next configure, so the driver is not asked again.
  - Before acquiring, the surface asks the driver for `currentExtent`. A zero extent (minimised) is `Outdated`; one that is defined and differs from the swapchain's makes the acquire `SuccessSuboptimal` (a driver may call it out of date itself, as Win32 does).
  - Acquire semaphores come from a ring of image count + 1 binary semaphores. A slot is free when no acquire or unsubmitted image holds it and, if a submission waited on it, that serial has completed (the acquire reads the timeline first). This also bounds frames in flight to the image count.
  - The returned texture wraps the image (no memory of its own) and holds the swapchain. Every acquire is a new `Texture` with a fresh tracker (layout `UNDEFINED`) and every subresource uninitialised: the contents of an acquired image are undefined, so a `LOAD` becomes a clear to zero.
  - Design change: a second `getCurrentTexture` before `present` returns the same texture (a new reference, same status) instead of a validation error. `frame_loop` drops the texture without presenting when it cannot make a view and retries; with an error that retry would fail, and a dropped image cannot be handed back to Vulkan. The texture stays current until `present`, a configure or an unconfigure expires it (state `destroyed`).
- Submit and present:
  - The first use of the surface texture in a submission (or in a `writeTexture` that goes out with the next one) takes its acquire semaphore as a wait at `ALL_COMMANDS`: `Texture.useSurfaceLocked` from the one place every texture use passes (`translate.textureScope`), into `Device.waits`, whose room is reserved before recording. The slot is consumed with that submission's serial.
  - `wgpuSurfacePresent` submits a small command buffer with its own serial, holding the texture until it retires. It zero-fills a frame nothing drew into (when the swapchain images can be cleared), transitions the image to `PRESENT_SRC` with the usual usage barrier, waits on the acquire semaphore if no submit consumed it, and signals the image's render-finished semaphore. Then it calls `vkQueuePresentKHR` under the queue mutex only, and expires the texture.
  - A present result of `OUT_OF_DATE` makes the next acquire return `Outdated`, so `frame_loop` reconfigures; `SUBOPTIMAL` makes acquires `SuccessSuboptimal` until the next configure, which keeps `frame_loop`'s one-a-second reconfigure limit in charge; `SURFACE_LOST` makes it `Lost`. The present itself succeeds (an out-of-date one shows nothing). `DEVICE_LOST` loses the device and the present is an error.
  - The first transition of an acquired image chains to the wait on its acquire semaphore: a surface texture's tracker starts as if `ALL_COMMANDS` had written the image, the stage the wait is at. `wgpuTextureDestroy` on a surface texture is a validation error (the texture stays current).
  - A zero-area configure keeps the previous swapchain as `retired`, so the configure after the window comes back can retire it.
  - A present with nothing acquired is a validation error. A present that cannot allocate fails and leaves the texture current, so presenting again is allowed.
  - What a window capture (`PrintWindow` with `PW_RENDERFULLCONTENT`) holds right after `present` returns (01M97BZD6, still open). prism's desktop-verify, presenting every tick on the Arc's Vulkan, saw the frame before the one just presented in 41 of 100 captures, every one right on the next capture; wgpu-native on D3D12 saw none. `surface_win32_tests.zig`'s capture test presents 60 frames and captures after each on every leg. On 2026-12-07 the session's compositor composed one frame a second (`DwmGetCompositionTimingInfo`'s `cFrame`), where every capture took 260 to 390 ms and held the frame just presented on Vulkan, D3D12 and WARP, after clears and after copies, with the window on its own thread or not, and behind 20 large copies of GPU work; so the test skips below 5 frames in 250 ms, and the cause and a fix (VK_KHR_present_wait, which the Arc's Windows driver lacks, or a bounded queue depth) wait for a measurement on an active desktop.
- Android: `SURFACE_LOST` (the app paused) becomes `Lost`, and the app recreates the surface from its new ANativeWindow.

### Fault injection

- Shared state: `src/fault.zig` becomes the `fault` module, imported by both wgz and the port. The port is imported into the wgz module (slice a1 makes this build change) rather than linked as a separate object. Only then do `builtin.is_test` and the fault globals belong to the same compilation as the tests.
- Additions to `fault.zig` (inert outside tests; each has its own counter and flag, counted from when it is armed, and `reset` disarms them all):
  - `failDriver(fault: DriverFault, after: u64)`: the matching Vulkan call fails once. `allocate_memory` → `OUT_OF_DEVICE_MEMORY`; `create_object` (buffer, image, view, sampler, shader module, descriptor set layout, pipeline layout, pipeline, descriptor pool or set, query pool, swapchain) → `OUT_OF_HOST_MEMORY`; `queue_submit` → `DEVICE_LOST`, without submitting; `acquire` → `OUT_OF_DATE` or `SURFACE_LOST` (the `DriverFault.acquire` payload), acquiring nothing; `present` → the present is made, then answers `OUT_OF_DATE` (a rejected present still consumes its wait semaphore, so skipping it would leave the render-finished semaphore signalled). `driverInjected` and `driverCalls` report.
  - `hangAfterSubmit(n)`: the port's reading of the timeline stays below the serial of the (n+1)th submit, and a wait for it waits for a value no submission signals, so `poll(true)` really waits out the hang timeout and the device is lost. The GPU work completes; once the device is lost the timeline is read as it is, so what the work used retires as after a real hang the GPU recovers from.
  - `hangTimeoutMs(ms)` lowers the 10 s hang timeout.
  - `failHostAlloc(after)` fails the instance allocator's (after+1)th allocation (`hostAllocInjected`).
- Where they strike: `vk.callCode` (which `vk.call` uses) recognises the functions by their `PFN_vk*` type, since each has a signature of its own, so no call site names an op. The hang lives in `Device` (submit, `retireLocked`, `waitFor`), and in test builds `Instance.allocator` is a wrapper that asks `fault.hostAllocHit` before each allocation. The faults therefore take the same paths as real failures.
- wgz gets `DeviceOptions.on_lost` (callback and context, passed as `deviceLostCallbackInfo` with `AllowProcessEvents`), and Headless records the count, reason and message of a loss, and the type of the last uncaptured error.

### Shaders

- Descriptor: in a port build, `WGPUShaderModuleDescriptor.nextInChain` is a `WGPUShaderSourceSPIRV` (`codeSize` in 32-bit words). Its `chain.next` is a `WgzShaderReflection` with the private `sType` `0x7A47_0001`, outside every `webgpu.h` range; wgpu-native never receives one, because only port builds produce SPIR-V.
- WGSL in a port build is the emitter's compile error. If a WGSL source reaches the port anyway, the port reports `WGSL is not accepted by the port; shaders are compiled at build time`.
- The ABI is extern structs in `src/port/shader_abi.zig`, imported by the emitter's build step and the port. Version 1 (slice c4 made it version 2 with the `pairs` of `spirv-emitter.md`, "Reflection and ABI"):
  - `WgzShaderReflection { chain, version: u32 = 1, entry_point_count: u32, entry_points: [*]const WgzEntryPoint }`
  - `WgzEntryPoint { name: WGPUStringView, stage: WGPUShaderStage, workgroup_size: [3]u32, resource_count, resources: [*]const WgzResource, input_count, inputs: [*]const WgzIo, output_count, outputs: [*]const WgzIo }`
  - `WgzResource { group, binding: u32, kind: enum(u32) { uniform_buffer, storage_buffer, read_only_storage_buffer, filtering_sampler, comparison_sampler, sampled_texture, storage_texture }, min_binding_size: u64, sample_type: WGPUTextureSampleType, view_dimension: WGPUTextureViewDimension, multisampled: u32, storage_format: WGPUTextureFormat, storage_access: WGPUStorageTextureAccess }`
  - `WgzIo { location: u32, scalar: enum(u32) { f32, i32, u32 }, components: u32, interpolation: enum(u32) { perspective, linear, flat }, sampling: enum(u32) { center, centroid, sample, first, either } }`, for user locations only, builtins excluded.
  - `resources` is the IR's `EntryPoint.resources` (statically used, transitively through calls). `min_binding_size` is the store type's size, or for a runtime-sized array the size with one element.
- SPIR-V contract for the emitter:
  - SPIR-V 1.3. Descriptor set = `@group`, binding = `@binding`. One `OpEntryPoint` per WGSL entry point, under the WGSL name.
  - Clip space is WebGPU's and the emitter must not flip y: the port sets negative-height viewports (core since 1.1), and front face maps straight across, as wgpu-hal does.
  - `vertex_index`/`instance_index` map to `VertexIndex`/`InstanceIndex`, which include the first vertex and instance in both APIs.
  - `frag_depth` needs `DepthReplacing`.
- Auto layout (`layout: auto`): the union of the pipeline's stages' resources, per group. Visibility is the stages that use a binding.
  - Buffers get their type and `min_binding_size`.
  - `f32` textures get `float` when the stage samples them, else `unfilterable-float` (the WebGPU spec's default layout, and wgpu's); textures also get their view dimension and multisampled flag.
  - Storage textures get format, access and dimension; samplers get `filtering` or `comparison`.
  - Stages that share a binding merge as the spec's default layout does: the larger minimum size, `float` from the two float types, `read-write` from write-only and read-write storage access; any other difference is a validation error.
  - Groups below the highest one used get empty layouts.
  - `GetBindGroupLayout(i)` returns a new reference to group `i`'s layout. An out-of-range `i` is a validation error and returns an invalid layout.
- Pipeline validation from reflection: every resource is in the layout with a compatible type and visibility; vertex inputs are covered by buffer attributes with compatible formats; fragment outputs match the targets; fragment inputs are a subset of the vertex outputs by location and type; the workgroup size is within limits.

## Source layout

Everything is under `src/port/`. Each file keeps a Vulkan-free core with its unit tests, run by the existing `createPort` test step on every `zig build test`.

- `port.zig`: the exports, unchanged in form (one `pub export fn wgpuName(` per function; the stubs are replaced in place). Each export casts its handles and calls the module that implements it.
- `vk.zig`: translated module import, hand-declared platform structs, dispatch tables, `call`, the loader.
- `object.zig`: `Object`, `cast`, refcount helpers.
- `events.zig`: the ready list, callback-mode handling, futures.
- `errors.zig`: `fail`, message formatting, `validation` constant.
- `instance.zig`, `adapter.zig` (selection, info, features, limits), `device.zig` (creation, lock, serials, retire, poll, pending writes, deferred frees, loss), `queue.zig` (submit, writeBuffer, writeTexture).
- `alloc.zig` (sub-allocator), `buffer.zig`, `texture.zig` (textures, views), `sampler.zig`, `format.zig`.
- `encoder.zig` (CPU command stream, pass encoders, `finish` validation), `translate.zig` (stream to Vulkan at submit), `state.zig` (usage tracking), `vulkan/sync.zig` (usage table and barrier computation).
- `shader_abi.zig`, `shader.zig`, `layout.zig` (bind group layouts, pipeline layouts, auto layout), `bind_group.zig` (descriptor pools with `FREE_DESCRIPTOR_SET`, sets), `pipeline.zig` (compute pipelines, layout derivation for both kinds), `render_pipeline.zig`, `query.zig`, `surface.zig`.
- Since the port split (`d3d12-backend.md`, "Core and backends"), `hal.zig` is the interface and the Vulkan halves live in `vulkan/`: `instance.zig` (loader, `VkInstance`, enumeration), `adapter.zig` (`Description`, requirements, features, limits), `device.zig` (`VkDevice`, queue, timeline, command buffers, memory, resource creation), `buffer.zig`, `texture.zig`, `sampler.zig`, `format.zig`, `sync.zig`, `layout.zig`, `bind_group.zig` (descriptor pools and sets), `pipeline.zig` (compute and graphics pipelines), `surface.zig` (`VkSurfaceKHR`, swapchains, acquire, present), `commands.zig` (barriers, copies, dynamic rendering, binds, draws, dispatches, queries, labels), `fences.zig` and `render_pass.zig` (the Vulkan 1.1 path's, `android.md`).

## Build changes

- Build options: a `wgz_options` module with `gpu_impl` and `port_validation`, imported by wgz (`gpu.impl`, `gpu.validates`) and by the port.
- With `impl == .port`:
  - The port module is imported by wgz (`comptime { _ = @import("wgz_port"); }` in `wgz.zig`), not linked as an object.
  - The `c` module comes from the source header packages.
  - The Vulkan-Headers translation is the port's `vk_c` import.
  - Android links the NDK's `libdl.so` and `liblog.so`.
- Unchanged: the default build and the web build.

## Slices

Each slice is done when these pass:

- `zig build test` (which includes `port-test` on lavapipe);
- `zig build test -Dgpu-impl=port`;
- `zig build test-windows` and `zig build test-windows -Dgpu-impl=port` (the latter is Vulkan on the Arc);
- `zig build check-style` and `tools/coverage.sh --check`.

Tests are written first: a slice's port-unit tests and its newly unskipped wgz tests fail before it lands. An entry leaves `src/port/skips.zig` only when its test passes on both hosts, or skips itself for its stated reason. Each slice rewrites the reasons of the entries it leaves to name the slice that will clear them. `--try-skipped` finds candidates. The tests that create a shader module have waited for slice b's `CreateShaderModule` (done); they now wait for their own slice.

1. **a1, instance to queue, event and error model** (01M6SC34M, part 1). Depends on nothing.
   - Build changes above: options module, the port imported by wgz, the `fault` module, source headers, Vulkan-Headers.
   - `vk.zig` and the loader; `object`, `events`, `errors`.
   - Instance, `requestAdapter` (selection, fallback, backend filter), adapter info, features (none yet), limits, `hasFeature`; `requestDevice` (feature and limit checks); `GetQueue`/`QueueRelease`; `processEvents`; `poll` with nothing submitted; `GetTimestampPeriod`; every release on those objects.
   - wgz-side changes:
     - `Headless.Options.backend` defaults to `.vulkan` when `gpu.impl == .port`, keeping D3D12 for wgpu-native on Windows.
     - The fault test's adapter request uses `force_fallback_adapter` only on Linux (the port has no fallback adapter on Windows).
     - `gpu.impl` and `gpu.validates`.
   - Unit tests: adapter ranking and filtering over fake physical-device descriptions; info string ownership; the limits mapping from a fake `VkPhysicalDeviceLimits`; `requestDevice` rejection paths; the callback-mode rules; refcount teardown order (releasing instance, adapter or device in any order frees all, and DebugAllocator finds no leak).
   - Clears:
     - `wgpu-native links and creates an instance`
     - `headless: device without a surface and adapter info`
     - `requestDevice: an optional feature the adapter has is enabled, one it lacks is dropped` (runs once c5 reports `timestamp_query`)
     - `gpu timer: absent timestamp-query feature reports unsupported and times nothing`
     - `fault: disarmed it only counts creations and fails nothing`
     - `fault: a Headless.init that loses its instance, adapter or device returns the error and releases what it made`
     - `fault: a blocking adapter or device request whose callback never fires times out`
2. **a2, buffers, mapping, copies, submission** (01M6SC34M, part 2). Depends on a1.
   - Covered: `alloc.zig`; buffers (create with zero-init, `mappedAtCreation`, `GetSize`, `Destroy`, `MapAsync`, `GetMappedRange`, `GetConstMappedRange`, `Unmap`, release with a pending map); `writeBuffer` through staging and pending writes; command encoder, `copyBufferToBuffer`, `finish`, command buffer release; `Submit` with the timeline semaphore, ref lists and retire; `poll(wait)` with the hang timeout; `state.zig` for buffer usages.
   - Validation for those calls:
     - buffer usage: non-empty, `MAP_READ` only with `COPY_DST`, `MAP_WRITE` only with `COPY_SRC`;
     - size: a multiple of 4 when mapped at creation, at most `maxBufferSize`;
     - `writeBuffer`: offset and size multiples of 4, in bounds, `COPY_DST`;
     - map: mode against usage, offset a multiple of 8, size a multiple of 4, in range, state;
     - copies: 4-aligned, in bounds, usages, source ≠ destination;
     - encoder state, and the submit-time checks above.
   - Unit tests: the sub-allocator (fit, coalesce, dedicated threshold, empty-block release, separate linear and optimal pools); memory-type choice over fake memory properties; the buffer barrier rules; one test per validation rule; map state transitions including `Aborted` inside `unmap` and release.
   - Clears:
     - `uncaptured validation errors reach the error callback`
     - `fault: failAfter(k) fails exactly the creation after k others, once, and reset disarms it`
     - `fault: a blocking map whose callback never fires times out and the buffer maps once it fires`
3. **c1, textures, copies, attachment-only passes** (01M6SAB3E, part 1). Depends on a2; not on the emitter.
   - Covered: `format.zig`; textures with zero-init; views; `GetWidth`/`GetHeight`/`GetFormat`; `Destroy`; `writeTexture`; `copyBufferToTexture`, `copyTextureToBuffer`, `copyTextureToTexture`; `beginRenderPass` with color attachments only (load or clear, store or discard), `end`, release; texture state tracking.
   - Validation: texture descriptor (format capabilities, usage, size, mips); view against texture; copy layouts (`bytesPerRow` a multiple of 256 for encoder copies, rows, aspects, bounds, usages); attachment usage and size match.
   - Unit tests: the format table against the spec table; the depth and stencil fallbacks over fake format properties; texture barrier and layout rules, including the `GENERAL` fallback; `writeTexture` repacking.
   - Clears:
     - `work counters count draws, instances and uploaded bytes per thread`
     - `fault: Headless readback helpers fail cleanly at each creation and still read afterwards`
   - Acceptance also: the acid `clear`, `buffer_to_texture` and `write_texture` tiles match their references, run through a temporary port-only test that renders just those tiles with `acid.compareTile`. It is deleted in c4.
   - Built (what later slices start from): 3D attachments (a later slice) are refused with an error message that names the slice. Encoder copies require `bytesPerRow` to be a multiple of 256 when given and `writeTexture` does not. A depth-stencil texture is copied one aspect at a time: `depth24plus` has no copyable depth, and the 32-bit depth aspects can only be copied to a buffer.
4. **d, surfaces and present** (01M6SABBY). Depends on c1; not on the emitter.
   - Covered: everything under "Surfaces and present".
   - wgz-side changes: the Win32 tests' adapter requests use the same default-backend rule as Headless.
   - Unit tests: capability mapping; image-count and extent choice; the result-to-status table; semaphore-ring reuse.
   - Acceptance also: `zig build demo-win32 -Dgpu-impl=port -- 5` runs, and `--inject` delivers its input.
   - Clears (Windows only):
     - `hidden parent + child: window metrics and surface configure/acquire/present`
     - `frame loop: renders on its own thread, follows resizes, runs posted closures, stops cleanly`
     - `frame loop with on_tick: idle renders nothing, a wake or post ticks at once, render resumes frames, stop wakes the sleeper`
     - `frame loop: a frame the tick asked for is retried until presented after a failed acquire or view, without a second wake`
   - The Android surface is built (the `aarch64-linux-android` port build compiles and links) but not run; no Android runner exists.
   - Built (what later slices start from): the fake driver models surfaces (size, occluded, lost), swapchains (images owned by the swapchain, acquire/present with timeouts, out of date and suboptimal, undefined contents after an acquire), binary semaphores and the queue's idle wait, and counts as violations a semaphore signalled twice or waited on unsignalled, a swapchain or semaphore destroyed with work in flight, a swapchain destroyed before the queue idled, views left on its images, and a window with two live unretired swapchains. Slice e's acquire and present faults hook `vk.callCode`, which `surface.zig` calls for both. `Queue.submit`, acquire, present, configure and unconfigure retire what the timeline has already passed (a counter read, no wait), so an app that never polls stays bounded, and a swapchain a frame was still using is released without a poll. Work given to a device after its last public reference is gone (submit, `writeBuffer`, `writeTexture`, present) is refused, since nothing could retire it.
5. **e, driver-level fault injection** (01M6SABC1). Depends on a2; its acquire and present parts depend on d.
   - Covered: everything under "Fault injection", including `on_lost`.
   - New tests in `fault_tests.zig`, which skip unless `gpu.impl == .port`:
     - each `failDriver` op makes the creation an invalid object with an `out_of_memory` error, and the next one succeeds;
     - device lost at submit: the pending map gets `Aborted`, `on_lost` fires once, later calls are silent no-ops, and teardown frees everything (no DebugAllocator leak);
     - a hung submission makes `poll(true)` return within the lowered timeout with the device lost;
     - a host-allocation sweep over `Headless.init` plus `readBuffer` leaks nothing at any failure point;
     - on Windows, acquire and present faults make `frame_loop` retry and present the owed frame.
   - Clears no entries.
   - Built: every fault above, with its port-unit tests against the fake driver (`driver_fault_tests.zig`, `vk.zig`) and the `fault_tests.zig` tests on lavapipe and the Arc. The Windows acquire/present test is in `frame_loop_win32_tests.zig`, beside the other frame-loop tests. Measured: a host-allocation sweep over `Headless.init` plus `readBuffer` found no leak or crash at any point.
   - Left for later slices: `create_object` already names `vkCreateSampler`, `vkCreateShaderModule`, the pipeline calls, the descriptor pool and set calls and `vkCreateQueryPool`, so they fail as soon as b, c2, c4 and c5 call them through `vk.call`; each slice adds a `fault_tests.zig` case for its objects. The wrapper-level sweep test (`every wrapper reports CreateFailed…`) stays listed until c2.
6. **b, shader modules, bind groups, compute** (01M6SAB01). Depends on a2 and on the emitter (01M6SAAWM), which must also emit the reflection above.
   - Covered: `shader_abi.zig`; `CreateShaderModule` from SPIR-V plus reflection; bind group layouts; bind groups with buffers (views and samplers come in c4); pipeline layouts; compute pipelines with explicit and auto layout; `GetBindGroupLayout`; compute pass (`setPipeline`, `setBindGroup` without dynamic offsets, `dispatchWorkgroups`, `end`); storage-buffer barriers between dispatches.
   - Validation: binding uniqueness and types, bind group entries against layout (resource kind, usage, ranges, `minBindingSize`), pipeline against reflection, the dispatch limit.
   - Unit tests: auto-layout derivation from hand-built reflection tables; the pipeline-layout compatibility rules; descriptor pool growth and set freeing.
   - Clears:
     - `compute: storage buffer round trip`
     - `compute: storage buffer round trip on Vulkan (Windows only; wgpu-native's default there is D3D12)`
     - `shader module: a descriptor takes the generated ShaderCode, with or without a label`
     - `every run line agrees across naga's WGSL, naga's reading of the emitted SPIR-V and the IR interpreter` (`spirv_exec_tests.zig`; in a port build its SPIR-V leg runs on the port and is held to the interpreter, since the lists of naga's departures do not describe a Vulkan driver)
   - Built (what later slices start from):
     - Files: `layout.zig` (entries, their rules, auto-layout derivation, resource-against-layout checks, both layout objects), `shader.zig`, `bind_group.zig` (descriptor pools and groups), `pipeline.zig`. The port imports the `shader_abi` module, which `createPort` takes as a new input.
     - A shader module copies its reflection and reads the capabilities its words declare (`OpCapability` comes first), so `createComputePipeline` refuses a device that lacks `shaderStorageImageExtendedFormats`, `shaderStorageImageWriteWithoutFormat` or `sampleRateShading` whatever the build's validation. A module with no entry point has no `VkShaderModule`.
     - Layout entries: `Undefined` types take WebGPU's defaults. Dynamic offsets (in a layout or `setBindGroup`), binding arrays, pipeline constants, samplers and texture bindings in a bind group are refused with a message that names what is missing (the last two arrive in c4).
     - Descriptor pools: the port counts a pool's sets and descriptors by type itself and takes a set only from a pool with room. A pool made with `FREE_DESCRIPTOR_SET` may still answer `FRAGMENTED_POOL` (or `OUT_OF_POOL_MEMORY`) after sets were freed; that pool is passed over until a set comes back to it and the next pool is asked (review 3). Pools double from 32 to 1024 sets with four descriptors a type per set, and are freed only with the device.
     - A compute pass records `begin_compute_pass`, `set_compute_pipeline`, `set_bind_group` and `dispatch`, and no end. Translation binds the pipeline and the sets that changed since the last dispatch, and gives each dispatch one global barrier: the union of what each buffer it binds needs (the buffer state is whole-resource, so a union only over-synchronises). The usage-scope rule (a buffer a dispatch writes is bound once in it) and bind group layouts against the pipeline layout's are checked at the dispatch, in validating builds; a missing group always is.
     - A bind group holds a reference on its layout and buffers, a command buffer on the groups and pipelines it records, and a submission on both until it retires. `submit` refuses a group whose buffer was destroyed or is mapped.
     - Fault injection: `create_object` also covers `vkCreateDescriptorSetLayout` and `vkCreatePipelineLayout`. `Device.failCreation` reports a failed creation (a lost GPU loses the device, anything else is an out-of-memory error) and the object is invalid.
7. **c2, render pipelines and draws** (01M6SAB3E, part 2). Depends on b and c1.
   - Covered:
     - render pipelines: dynamic rendering formats, vertex input, primitive state, color targets, blend, write mask, dynamic viewport/scissor/stencil reference;
     - pass state: `setPipeline`, `setBindGroup`, `setVertexBuffer`, `setIndexBuffer`, `setViewport` (negative height), `setScissorRect`, `draw`, `drawIndexed`, `pushDebugGroup`/`popDebugGroup` through `VK_EXT_debug_utils` (no-ops without it);
     - default viewport and scissor at pass begin;
     - uniform buffers in bind groups.
   - Validation: pipeline against pass attachments, vertex buffer coverage, index format and range, draw ranges, debug-group balance.
   - Clears:
     - `render a triangle to a texture and read pixels back`
     - `render with a vertex buffer, uniform buffer and explicit layouts`
     - `fault: every wrapper reports CreateFailed when its creation is the one that fails, and the next run succeeds`
   - Acceptance also: the blend scene's tiles (the temporary acid test from c1 grows to cover them).
   - Built (what later slices start from):
     - Files: `render_pipeline.zig` (the pure parts with their tests, then `RenderPipeline`), the render half of `encoder.zig` (`RenderPassEncoder` keeps what the pass set and validates each draw against it), `translate.zig`, and `sampler.zig`. `pipeline.zig` now holds `explicitLayout` and `autoLayout`, which compute and render pipelines share (a pipeline's stages are `StageEntry`s).
     - Samplers are here, not in c4, because the creation sweep of `fault_tests.zig` makes one: `sampler.zig` makes the `VkSampler` (address modes, filters, lod clamps, compare, anisotropy clamped to the device's, 1 without `samplerAnisotropy`). Binding one in a bind group is still c4's.
     - Pipeline state: formats come from `VkPipelineRenderingCreateInfo`; viewport, scissor and stencil reference are dynamic; blend constants are fixed at zero (wgz has no `SetBlendConstant`, so the port exports none); a strip topology turns primitive restart on. Refused with a message that names why or the slice: a null color target, unclipped depth, dual-source blend factors, pipeline constants.
     - Pipeline checks, in validating builds unless noted: vertex stride, offsets, location and count limits (counts always); every vertex input has an attribute of the same scalar kind (components may differ, Vulkan fills or drops them); a fragment input is a vertex output of the same location, type and interpolation; a fragment output has a target of the same scalar kind with at least the channels the write mask enables, and a target the shader never writes has a zero write mask; blend needs a blendable format and, for min and max, factors of one.
     - Pass state starts at WebGPU's defaults: translation sets the viewport and scissor to the attachments and the stencil reference to 0 right after `vkCmdBeginRendering`, and forgets the bound pipeline, sets and buffers. The viewport is Vulkan's flipped one (`y + h`, `-h`).
     - Draws bind lazily: the pipeline, the sets that changed, each vertex slot and the index buffer only when they differ. A draw of no vertices or no instances records nothing. A vertex buffer slot with no attributes needs no buffer; a draw reads at most `(count - 1) * stride + last attribute end` of a slot, and a step per instance counts instances. These range checks and the scissor's bounds are always on.
     - Barriers: a pass's buffers are gathered when it begins, by following its commands (the state each draw sees), and join the attachments' barriers in the one `vkCmdPipelineBarrier2` before `vkCmdBeginRendering`. A buffer binding has a usage per stage its layout entry is visible to (`Bound.vertex`, `.fragment`, `.compute`).
     - Debug groups record a label command; translation calls the instance's `vkCmdBegin/EndDebugUtilsLabelEXT` when `Live.debug_utils` says the extension is on.
     - Not done: the WebGPU usage scope of a render pass is the whole pass, and the port checks a buffer written by a fragment shader against the other bindings of one draw only (`scopeConflict(.., .render)`), not across draws; the buffer is still barriered once for the pass. Dynamic offsets, `SetBlendConstant`, indirect draws and occlusion queries are not here.
     - The fake driver models graphics pipelines (stages, formats, vertex input, dynamic state), viewport, scissor, vertex and index binds, draws and debug labels, and counts as violations a draw outside a pass, with attachments of other formats than the pipeline's, with a set, vertex buffer or index buffer missing, or before the viewport and scissor are set, a compute pipeline bound as graphics or the reverse, and a label left open. `Config.on_draw` sees each draw with everything bound.
     - Two entries of later slices came off the skip list, because their tests now pass: `msaa: a 1x pipeline against 4x attachments is a captured validation error at finish` (c3's) and `acid: a creation failure at any point fails render cleanly and leaks nothing` (c4's). Both pass partly for want of the feature: the first only expects some error, and a multisampled texture was refused at creation until c3, so it did not prove the sample-count check at `finish` (c3 does, see its notes); the second runs every scene to its end with the objects of c4 invalid, which only the error callback sees.
     - The temporary acid test now renders the `core` tiles `clear`, `buffer_to_texture`, `write_texture`, `compute` and `scissor`, and the whole `blend` scene.
8. **c3, depth, stencil, MSAA** (01M6SAB3E, part 3). Depends on c2.
   - Covered:
     - depth-stencil formats, attachments (load and store ops, read-only aspects, clear values) and pipeline state;
     - multisampled textures and pipelines, resolve targets (`resolveMode` average);
     - the `depth32float_stencil8` feature.
   - Validation: stencil ops on depth-only formats; sample-count match between pipeline and attachments (the error at `finish`); resolve target format, size and sample count.
   - Clears:
     - `msaa: 4x color and depth resolve into a 1x texture with the depth test applied and blended edges`
     - `msaa: a 1x pipeline against 4x attachments is a captured validation error at finish`
     - `depth: reversed Z (clear 0, compare greater) keeps the nearer triangle drawn first`
     - `stencil: a replace draw with reference 1 marks a region and an equal-1 draw colours only inside it`
     - `depth-only attachment with stencil ops left at their defaults validates cleanly`
   - Built (what later slices start from):
     - Files: `depth_tests.zig` (this slice's port-level tests); depth-stencil state and multisampling in `render_pipeline.zig`; depth-stencil and resolve attachments in `encoder.zig` (`DepthAttachment`, `ColorAttachment.resolve`) and `translate.zig` (`beginPass`).
     - Textures: a four-sample texture is one 2D level and layer, never a storage binding, a render attachment (validating builds), of a multisample-capable format. Four samples need, for each usage, the device's `framebuffer*SampleCounts` and `sampledImage*SampleCounts` of the format's kind (Vulkan's "Supported Sample Counts": the image's counts are their intersection; `format.fourSamples`). Vulkan requires 4x for float, depth and stencil, but `framebufferIntegerColorSampleCounts` and `sampledImageIntegerSampleCounts` only 1x, so a 4x integer texture is refused on a device without it (review 3; it was assumed before). `r32uint` and `r32sint` do not multisample, as in WebGPU's table. Buffer copies and `writeTexture` of a multisampled texture, and texture-to-texture copies, are refused (the last one with a message that names the port).
     - Pipelines: the depth and stencil tests are on when the format has the aspect (`VkPipelineRenderingCreateInfo` names the format for each aspect it has); `Undefined` compare and operations are `Always` and `Keep`; the bias maps directly (`depthBiasClamp` is a required device feature). Unknown enum values are refused always; the format-against-aspect rules (a missing `depthWriteEnabled`, a stencil face on a depth-only format, a depth bias on lines) in validating builds.
     - Passes: the depth and stencil aspects are separate `VkRenderingAttachmentInfo`s of one view. When every aspect the format has is read-only the image is in `DEPTH_STENCIL_READ_ONLY_OPTIMAL`; one read-only aspect beside a writable one keeps the attachment layout, with store op `NONE` for the read-only one. A read-only aspect that holds nothing defined is zero-filled by a clear before the pass, since a read-only layout cannot clear. A resolve target is `COLOR_ATTACHMENT_OPTIMAL`, resolved by `AVERAGE`, marked defined after the pass whatever the multisampled attachment's store op, and must be a single-sampled twin of the attachment (blendable float formats only).
     - Checks: `setPipeline` compares sample count, color formats and depth-stencil format (both having none counts) with the pass, and refuses a pipeline that writes an aspect the pass holds read-only, all in validating builds. A 1x pipeline in a 4x pass reports `wgpuRenderPassEncoderSetPipeline: the pipeline has 1 samples and the pass's attachments 4` at `finish`; `depth_tests.zig` asserts that text with both objects valid on their own, and the `gpu_tests.zig` test asserts the error type.
     - Feature: `depth32float_stencil8` is reported when `D32_SFLOAT_S8_UINT` is a depth-stencil attachment and sampled (`format.depth32Stencil8Supported`).
     - Fake driver: models multisampled images (storage is `samples` times a texel, a resolve averages 8-bit unorm channels and otherwise needs agreeing samples), depth and stencil attachments (clear values, read-only layouts, poison on `DONT_CARE`), resolve attachments, and records each pass in `Seen.pass_log`. Violations: a multisampled image that is not one 2D attachment level, a view of an aspect the image lacks, a depth-stencil layout that is not the image's, clearing or storing into a read-only layout, `DONT_CARE` loads, depth or stencil resolves, mismatched sample counts or views, a resolve of a single-sampled source or into a multisampled image, a pipeline whose depth-stencil formats, sample count or write state does not fit the pass at the draw, and pipeline state that contradicts its formats (`depthBiasClamp` without the feature, alpha to coverage at one sample, a static stencil reference).
     - Not done: texture-to-texture copies of multisampled textures, depth and stencil resolves, `depthClipControl`, and sampling a depth or multisampled texture in a shader (c4).
9. **c4, sampling, storage textures, formats; acid** (01M6SAB3E, part 4). Depends on c3. The emitter's seven slices give `gpu_tests.zig`'s runtime-formatted WGSL its port-build route (comptime shader-set entries), so nothing waited on it.
   - Covered:
     - sampler bindings (the sampler objects exist since c2);
     - sampled and storage texture bindings; mip levels;
     - the c4 features in the feature table.
   - The temporary acid test (`src/port_acid_tests.zig`) is deleted in favour of the real ones.
   - Clears:
     - `compute: write an r32float storage texture`
     - `compute: write an r8unorm storage texture (needs texture-formats-tier1)` (skips itself: tier1 is never reported)
     - `acid scenes match the references on this target`
     - `acid scenes match the references on Vulkan (Windows only; wgpu-native's default there is D3D12)`
     - `acid: a creation failure at any point fails render cleanly and leaks nothing`
     - `an r32float storage texture written by the emitted SPIR-V matches the one its WGSL writes` (spirv_exec_tests; in a port build it has no WGSL leg and holds the texels to what the shader means)
   - Built (what later slices start from):
     - Files: `bind_group.zig` (a binding is a `Resource`: buffer, texture view or sampler; the view and sampler checks are pure functions; texture scope conflicts), `sampling_tests.zig` (the port-level tests against the fake driver), `layout.zig` (`pairProblem`, `storageFormatProblem`), `state.zig` (`storage_read_vertex`, `TextureState.sampled_layout`), `format.zig` (the three feature checks, `storageAllowed`), `sampler.zig` (`comparison` and `filtering`), `translate.zig` (`ScopeTextures`). The temporary acid test and all five skip-list entries are gone: the list is empty.
     - Descriptors: a sampled view is written with `SHADER_READ_ONLY_OPTIMAL`, or `GENERAL` when its texture can also be an attachment or a storage binding (`texture.sampledLayout`); a storage view with `GENERAL`. The reason is the whole-texture tracking: a scope that samples one mip while rendering to or storing into another is `GENERAL` for the whole texture, and descriptors are written when the group is made, so the layout they name must be the layout every scope will have. Cost: a render target sampled in a later pass is read in `GENERAL`. That is legal for every access ("supports all types of device access"), and the spec only warns it "may produce suboptimal performance on some implementations". Review 3 kept it and filed no task for per-subresource layouts: lavapipe advertises `unifiedImageLayouts` (no cost by definition), and Mesa's ANV, the reference for Intel, keeps CCS_E colour compression and fast clears in `GENERAL` on Xe-HPG (`anv_layout_to_aux_state` takes the image's usage, not the layout; HiZ for a sampled depth image is HIZ_CCS_WT whatever the layout). Intel's Windows driver is closed and unmeasured. Revisit on a measured cost, or on an Android driver without `unifiedImageLayouts` once one runs the port.
     - Entry checks. Always: the entry's kind, the usage the descriptor type needs on the texture, one aspect for a view of a depth-stencil format (VUID-VkDescriptorImageInfo-imageView-01976), and live objects. In validating builds, as the spec lists them: view dimension, multisampling, sample type, storage format, one mip level for a storage view, and for a sampler comparison and (for `non-filtering`) nearest filters. Sample types: a float32 format is `float` only on a device made with `float32-filterable`, else `unfilterable-float`; `float` takes only `float`, `unfilterable-float` also takes a depth aspect, and a stencil aspect is `uint`.
     - Sample pairs (reflection ABI version 2, `spirv-emitter.md`): `createRenderPipeline`/`createComputePipeline` with an explicit layout reject a pair of an `unfilterable-float` texture and a `filtering` sampler (WebGPU "validating shader binding", wgpu's `FilteringError::Float`). Auto layouts cannot conflict: reflection says `float` for a sampled f32 texture. A bind group layout, and the layout derived for a pipeline, also reject a storage texture format that cannot be one (`storageFormatProblem`).
     - Zero-init: each pass or dispatch calls `ensureInit` for the range of every bound view before its barrier, so a shader never reads what nothing defined. The depth and stencil aspects clear on their own; multisampled textures clear with `vkCmdClear*Image`, which Vulkan allows on them (the fake now does too).
     - Scopes: `ScopeTextures` collects each texture a pass or dispatch uses with the union of its usages, so a texture bound twice is one barrier, and the attachments' layouts in `vkCmdBeginRendering` are the scope's. A pass tracks at most 256 different bound textures and a draw or dispatch at most 256 (the encoder refuses more, in every build). Usage conflicts, in validating builds, per draw or dispatch: a subresource bound writable and bound again; a subresource bound and also an attachment of the pass, unless both are reads (a read-only depth or stencil aspect sampled). Across the draws of a pass the scope is not checked, as for buffers.
     - Features, from the Vulkan format capabilities (`format.zig`): `float32_filterable` needs `SAMPLED_IMAGE_FILTER_LINEAR` on R32, RG32 and RGBA32 float, `float32_blendable` `COLOR_ATTACHMENT_BLEND` on the same, `bgra8_unorm_storage` `STORAGE_IMAGE` on `B8G8R8A8_UNORM`; each also needs a usable image of the format. `texture-formats-tier1` is never reported, so r8unorm and the other tier1 formats have no storage binding, as with wgpu-native. wgpu-native reports all three on lavapipe (measured 2026-12-05). On the Arc's Vulkan driver both wgpu-native and the port report all three (review 3, a throwaway `test-windows` probe in each build, 2026-12-05); no committed test compares them, since the two implementations are separate builds. The port's derivation is checked against hand-built capabilities.
     - Fake driver: image descriptors (`vkUpdateDescriptorSets` with `pImageInfo`) and sampler descriptors, with `descriptorImage`, `descriptorSampler` and `setSlot` for tests. Violations: a descriptor of another kind than its binding or with the wrong info struct; a sampled image in a layout no shader reads from, a storage image outside `GENERAL`; an image without the usage bit or a format without the feature the type needs; a view of both depth and stencil; a sampler descriptor with a view, a combined sampler on a sampled image; a draw or dispatch that reads a descriptor whose view, image or sampler is gone, or whose layout is not the one the image is in, or that finds an unsynchronised write (the hazard model reads it); a sampler destroyed while a submission uses it. A violation records its line in `seen.last_violation_line`, which `expectNothingLive` prints.
     - Storage access by format (review 3): read-write only on `r32float`, `r32uint` and `r32sint`, `bgra8unorm` write-only, the other core storage formats read-only or write-only (WebGPU's "Plain color formats" table, wgpu's `guaranteed_format_features`), checked by `storageFormatProblem` for explicit and derived layouts. `texture-formats-tier2`, which adds read-write formats, is never reported.
     - Not done: layouts per subresource; cube, array, 1D and 3D views are checked against the layout and bound, but no test samples one (the front end has only `texture_2d`); shaders that sample a depth or multisampled texture exist only as hand-built reflection in tests, since the front end has no `texture_depth_2d` or `texture_multisampled_2d`; dynamic offsets.
10. **c5, query sets and timestamps** (01M6SAB3E, part 5). Depends on c2.
    - Covered:
      - `CreateQuerySet` (timestamp), `GetCount`, `Destroy`;
      - render-pass `timestampWrites`: `vkCmdWriteTimestamp2` at begin and end, with the pool range reset before the pass;
      - `resolveQuerySet` copies only the indices written earlier in the same command buffer, with `64_BIT|WAIT`, and fills the rest with zero, so a never-written query cannot hang the copy;
      - `timestamp_query` in the feature table.
    - Clears:
      - `gpu timer: per-pass intervals arrive nonzero and plausible a frame or two late`
      - `gpu timer: a busy ring skips timing instead of stalling, and slots recycle`
      - `gpu timer: a frame that records no interval frees its slot and stays untimed`
      - `fault: GpuTimer.init fails at every creation without keeping anything, and then succeeds`
    - The optional-feature test now runs instead of skipping.
    - Built:
      - Files: `query.zig` (`QuerySet`, the descriptor rules), the query half of `encoder.zig` and `translate.zig`, `Device.createQueryPoolLocked` and `freeQueryPoolLocked`, and `query_tests.zig` (against the fake driver).
      - A set is a `VkQueryPool` of `TIMESTAMP` queries, 1 to 4096 of them. A timestamp set on a device made without `timestamp_query` is refused with an error that says so; occlusion sets came with N10 (`native-features.md`). A command buffer holds a reference to every set it writes or resolves, so the last release never frees a pool the GPU uses; `Destroy` hands the pool to the deferred frees keyed by the set's `last_use_serial`, and a submit that uses a destroyed set is refused.
      - `timestamp_query` needs `timestampComputeAndGraphics`, `timestampPeriod` > 0 and a graphics-and-compute queue family with `timestampValidBits` > 0 (`Description.timestamp_valid_bits`, read from that family). Both measured devices have it: lavapipe 64 valid bits and period 1 ns, the Arc 36 bits and 52.083 ns. The period is the device's, as is the number of meaningful low bits: a 36-bit counter wraps after about an hour. `GpuTimer` takes an interval whose end is below its beginning modulo 2^w, w being the beginning's bit length, when that is under half of 2^w, and as 0 otherwise (review 3): a straddling interval shorter than half the wrap begins in the counter's top half, so the valid bits need not reach the timer, which no WebGPU API could carry and wgpu-native, which passes raw ticks too, does not report.
      - Render-pass `timestampWrites`: translation resets the pass's queries (one call when the indices are adjacent, else one each) and writes the begin timestamp before `vkCmdBeginRendering`, then writes the end after `vkCmdEndRendering`. Both are `vkCmdWriteTimestamp2` at `ALL_COMMANDS`, outside the render pass, where a reset must be. Either index may be undefined; both undefined, equal or out of range is an error. Timestamp writes on a compute pass stay refused (wgz's pass descriptors have none).
      - `resolveQuerySet` knows at encode time which queries the command buffer's passes wrote (a flag array per set in the encoder, copied into the command), so translation makes one `vkCmdCopyQueryPoolResults` (`64_BIT|WAIT`, stride 8) for each run of written queries and one `vkCmdFillBuffer` of zero for each run of the rest. The destination is barriered as a transfer write. A query written in an earlier command buffer reads as zero here, as the spec above says.
      - The fake driver models query pools (a state per query: undefined, reset, available), a clock that ticks `Config.timestamp_step` per write and truncates to the family's valid bits, and counts as violations: a pool of another type, with no queries or too many, or on a device that cannot write timestamps; a write to a query that was not reset or was already written; a write with more than one stage bit or past the pool; a reset or copy inside a render pass; a copy without `64_BIT|WAIT`, with a misaligned offset or stride, to a buffer that is not a transfer destination, or of a query nothing wrote (a waiting copy would hang); a pool destroyed while a submission uses it.
      - `fault_tests.zig` has a case for the pool creation (`create_object` makes an invalid set and an `out_of_memory` error).

The first milestone (01M6SABBV) is reached when a1–c5 are done: the host skip list is then empty (d's entries are Windows-only). The milestone numbers and the size measurement (01M6SABMC) are in zig-webgpu-port.md (first milestone, Size).
