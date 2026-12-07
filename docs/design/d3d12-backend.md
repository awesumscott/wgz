# D3D12 backend

Ruled 2026-12-06: the port gets a D3D12 backend, reversing "not built" (01M6SABMJ). Vulkan stays the first backend. The reasons weighed: WARP on GPU-less VMs, RDP and CI; Windows on ARM driver maturity; GPUs without Vulkan 1.3; DXGI flip-model presentation (HDR, VRR, MPO); XAML `SwapChainPanel`, which takes only a DXGI composition swapchain; Xbox (GDK).

It is a second backend under one validation layer, so the first work is splitting `src/port` into a backend-neutral core and backends. The Android Vulkan 1.1 path (`android.md`, G2 to G4) is a second encoding inside the Vulkan backend and builds on the same split.

## Facts

Measured here (2026-12-06):

- Vulkan-touching lines per file of `src/port` (`vk.`, `Vk…`, `VK_`): none in `encoder`, `object`, `errors`, `events`, `shader_abi`; 2 to 9 in `port`, `query`, `queue`, `shader`, `pipeline`, `alloc`; 27 to 62 in `layout`, `bind_group`, `buffer`, `sampler`, `texture`; 75 to 166 in `state`, `translate`, `surface`, `adapter`, `format`, `device`, `render_pipeline`. `state.zig`'s are its usage table and the `VkImageLayout` field; `alloc.zig`'s are its error set.
- The IR is structured (`if_`, `loop`, `break_`, function-wide locals read through `load`/`store`), so its control flow is reducible by construction.
- Zig 0.17.1 bundles mingw-w64's `d3d12.h` (through `ID3D12GraphicsCommandList7`, with the enhanced-barrier types and shader models to 6.7), `dxgi1_6.h`, `d3d12sdklayers.h` and `dcomp.h`. It has no `ISwapChainPanelNative`. `_mingw.h` defines `__LONG32` as `int` under `__LP64__`.
- The owner's Windows is 10.0.26300; `System32` has `D3D12.dll`, `D3D12Core.dll`, `d3d12SDKLayers.dll` (the debug layer), `d3d10warp.dll`, `dxilconv.dll`, `dcomp.dll`, and no `dxil.dll` or `dxcompiler.dll`.
- wgpu-native's Windows archive names both `d3dcompiler_47` and `dxcompiler.dll`, and `CreateSwapChainForComposition`; `wgpu.h` has `WGPUSurfaceSourceSwapChainPanel`.
- No consumer calls `fault.failVk`, now `fault.failDriver` (guitar-tutor and A2 checked).

Looked up:

- DXIL is LLVM 3.7 bitcode, in SSA form, with a reducible CFG; pointers may come from `alloca`; `rawBufferLoad`/`Store` arrive with DXIL 1.2, so shader model 6.0 uses `bufferLoad`/`bufferStore`; vertex, pixel and compute shaders start at 6.0, mesh shaders at 6.5 (DXC `docs/DXIL.rst`).
- The validator hash is a modified MD5 with no key. Microsoft published it (DXC 1.8.2505, PR 6846; HLSL spec INF-0004), and from that release DXC hashes with its built-in validator and needs no `dxil.dll`. The runtime checks only that the digest matches.
- A sentinel digest (`01` × 16, "BYPASS") skips the check, from Agility SDK 1.615. An older runtime does not know it.
- Microsoft announced (2024-09-19) that D3D12 will accept SPIR-V from shader model 7, "over several years".
- Enhanced barriers need Windows 11 22H2 or an Agility SDK, and a driver that reports `EnhancedBarriersSupported`.
- `CreateSwapChainForComposition` takes the command queue, requires `FLIP_SEQUENTIAL` and `SCALING_STRETCH`; `ISwapChainPanelNative::SetSwapChain` must run on the panel's UI thread.
- DXC's Linux release package holds the validator too; X1 measured its contents (below).

Measured by X1 (2026-12-07):

- The hash covers the container from offset 20 (`offsetof(DxilContainerHeader, Version)`, right after the digest at 4) to `ContainerSizeInBytes`: `HashAndUpdate` in `tools/clang/tools/dxcvalidator/dxcvalidator.cpp` at v1.10.2611, calling `ComputeHashRetail` (`lib/DxilHash/DxilHash.cpp`). For a pre-release shader model it writes the BYPASS digest instead.
- The validator hashes every container-like input, valid or not, and returns the hashed copy; it never checks the digest it was given.
- `dxc_linux_x86_64` is v1.10.2611's `linux_dxc_2026_11_25.x86_x64.tar.gz` (13,397,882 bytes, sha256 `71ee050836a94a9086dd8dfae37c7aa82e7bec55743f4601c3c38d6fb648f005`): `bin/dxc`, `bin/dxv` and `bin/dxv-3.7` (the same 323,560-byte file), `lib/libdxcompiler.so` (31,977,312 B), `lib/libdxil.so` (2,581,464 B, the standalone validator, exporting `DxcCreateInstance`), `include/dxc/` (`dxcapi.h`, `WinAdapter.h`, `dxcerrors.h`, `dxcisense.h`, `dxcpix.h`, `Support/ErrorCodes.h`), `include/hlsl/` (HLSL headers), the two licences and `ReleaseNotes.md`. Both libraries need only glibc, `libstdc++`, `libgcc_s`, `libm` and `libz`. `dxc --version`: `libdxcompiler.so: 1.10(5607-b6a4228f)(1.10.2611.19)`.
- The smallest container the validator accepts for a compute shader has `SFI0`, `ISG1`, `OSG1`, `PSV0` and `DXIL`; without the first three or `PSV0` it reports "Missing part … required by module". `STAT`, `HASH` and `llvm.ident` are optional.

Measured by D1 (2026-12-07; the owner's "Arc" is the integrated Arc 140T, Windows 10.0.26300):

- translate-c (the `translate_c` package, Zig 0.17.1) digests mingw's `d3d12.h`, `dxgi1_6.h` and `d3d12sdklayers.h` for x86_64-windows-gnu: 100,514 lines in about 46 s, once per cache. Every interface, struct and constant the backend calls translates. What it does not give: the IIDs, which the headers declare `extern` for dxguid (`d3d12.zig` defines them from the headers' `DEFINE_GUID`s); `REFIID`, a C++ reference; and 1,977 macros, 127 C expressions and the bodies of 4,442 inline functions, none of which the backend uses. `winuser.h`'s `#define GetMessage GetMessageA` renames `ID3D12InfoQueue::GetMessage` to `GetMessageA` in the vtable. Methods that return a struct take mingw's `__ret` out pointer, which is the Windows ABI. The headers name shader models up to 6.7 (`D3D_HIGHEST_SHADER_MODEL`), so 6.7 is the most the port can ask about. No hand-declared vtable was needed.
- The struct layout test (sizes and offsets of fifteen structs and fourteen vtable methods, against clang's for the same headers) passes on Windows.
- `requestAdapter(.d3d12)` gives the Arc, `force_fallback_adapter` gives WARP; each makes a device that submits and polls with the debug layer on and silent.

| | Arc 140T | WARP |
|---|---|---|
| vendor:device | `8086:7d51` | `1414:008c` |
| driver (UMD) | 32.0.101.8974 | 10.0.26100.9818 |
| feature level | 12_2 | 12_1 |
| shader model | 6.7 or later | 6.7 or later |
| resource binding, heap tier | 3, 2 | 3, 2 |
| UMA (so `integrated`, `cpu` for WARP) | yes, 128 MiB dedicated | yes |
| timestamp frequency | 19.2 MHz | 10 MHz |
| typed UAV loads of the additional formats, ROVs, Int64 | yes | yes |
| wave ops, lanes | yes, 8 to 32 | yes, 4 |

Format support (`CheckFeatureSupport(FORMAT_SUPPORT)`), the same on both but where noted: `R8G8B8A8_UNORM`, `B8G8R8A8_UNORM`, `R10G10B10A2_UNORM`, `R16G16B16A16_FLOAT`, `R32G32B32A32_FLOAT` and `R11G11B10_FLOAT` sample with filtering, render, blend, multisample (render, load, resolve) and take typed UAV loads and stores (`Support2` `0x2c0`); `R32_FLOAT` also takes the UAV atomic exchange; the Arc adds video-processor bits to the 8- and 10-bit formats. `D24_UNORM_S8_UINT`, `D32_FLOAT` and `D32_FLOAT_S8X24_UINT` are depth-stencil and multisample targets with no shader load or sample (their typeless siblings are read through a view, as "Formats" plans). So `float32_filterable`, `float32_blendable`, `bgra8unorm_storage` and the typed-UAV half of the texture tiers are there on both when their slices land.

Unverified, each measured by the slice named:

- Which GPUs have a D3D12 driver without shader model 6.0, and the Windows build that first accepts DXIL (recalled: 1703).
- A composition swapchain on WARP (D9), and whether the in-box runtime's debug layer validates bytecode as INF-0004 describes, which needs a pipeline (D6; D1 makes none).
- Qualcomm's Vulkan and D3D12 drivers on Windows on ARM: no device here.
- Xbox: whether the GDK accepts a container DXC did not produce. Nothing in this design is Xbox-specific; a GDK target is a design of its own.

## Core and backends

`src/port/` keeps the core; `src/port/vulkan/` and `src/port/d3d12/` hold the backends; `src/port/fake/` the shared parts of the fake drivers. A file outside the two backend directories imports neither `vk.zig` nor `d3d12.zig`, nor any file of those directories but from `hal.zig` and `port.zig`'s test block (which runs the backends' tests), which `check-style` enforces; the port tests on its `not_yet_split` list are exempt until their suites run once per backend.

- Core, unchanged in behaviour: `port.zig`, `object`, `errors`, `events`, `encoder`, `shader_abi`, and the validating, refcounting, state-keeping half of `instance`, `adapter`, `device`, `queue`, `buffer`, `texture`, `sampler`, `layout`, `bind_group`, `pipeline`, `render_pipeline`, `query`, `shader`, `surface`; `state.zig`; `format.zig`'s `Spec`; `translate.zig`, which stays the one walker of the command stream.
- A core object holds its backend half as `hal: hal.Buffer` (and so on). `hal.zig` declares each as a union over the backends compiled in, and every call is `switch (x) { inline else => |*b| b.f(…) }`. With one backend the union has one field and the switch folds; there is no vtable.
- The backend interface, sized to what `translate.zig` and the object files call today:
  - instance: `bringUp(source)` (the system's entry points or a test double; a failure is a reason, not an error), `enumerate` (adapters answering, in core terms, a selection `Candidate`, an `Identity` for the info, features, limits, the format capabilities below, and which features a shader module's capabilities need), `Device.open` and `initMemory` (once the device is where it stays, because the allocator calls back into it);
  - device: `createBuffer` (with the WebGPU usage and a `MemoryClass`), `createStagingBuffer`, `syncBuffer` (flush or invalidate a non-coherent range), `createTexture`, `createView`, `createSampler` (from the validated descriptor), `createShaderModule`, `createBindGroupLayout`, `createPipelineLayout`, `createBindGroup`, `createComputePipeline`, `createRenderPipeline`, `createQuerySet`, and a `destroy` for each, which the core calls from its deferred-free list when the last-use serial retires;
  - queue: `beginCommands`, `recycleCommands`, `noteWait(semaphore)`, `submit(commands, serial, signal)`, `completed() u64`, `wait(serial, timeout)`, `waitQueue`. The waits of a submission are noted as the commands that need them are recorded, not passed to `submit`: recording cannot unwind, so the backend's list grows there (a failure fails the submission later, as before) and `submit` allocates nothing. The core keeps serials, retire, the hang timeout and `hangAfterSubmit`. Vulkan 1.3 answers with the timeline semaphore, the 1.1 path with fences (G3), D3D12 with an `ID3D12Fence`, which is the same monotonic counter;
  - commands: `sync(changes)`, the four copies, `clearBuffer`, `clearTexture`, `beginRenderPass(PassDesc)`, `endRenderPass`, `setPipeline`, `setBindGroup(index, group, offsets)`, vertex and index buffers, viewport, scissor, blend constant, stencil reference, `draw`, `drawIndexed`, `dispatch`, `writeTimestamp`, `resolveQueries`, debug labels, `hostVisible` (Vulkan's `HOST` barrier; nothing on D3D12);
  - surface: `create(source)`, `caps`, `configure`, `acquire(timeout)`, `present`, `unconfigure`.
- As built (S4): `sync` is a `hal.Barriers(capacity)` batch per command (`addBuffer`, `addTexture`, and `addScope` for a pass's or a dispatch's buffers gathered in a `hal.BufferScope`, which Vulkan folds into one memory barrier), emitted with `emitBarriers`; each change comes with its buffer or texture, which a D3D12 transition names. `scopeState(usages, usage)` gives the opaque state the tracker compares and the texture commands take. `clearUsage(texture)` is the usage a zero-fill has the texture in: `copy_dst` on Vulkan, an attachment usage on D3D12 for a texture created renderable. Binding a group is `bindGroup(compute, layout, index, group)`, with the pipeline bound by its own call; `resetQueries` and `copyQueryResults` are the query resolve's parts. A bind group's backend arrays are allocated (`bindGroupScratch`) before the device mutex is taken, as before. The surface is `hal.Surface` (made by the instances: one target per running backend that can make one), `hal.SurfaceCaps` (the backend's part of `surface.Caps`), and `hal.Swapchain` with `acquireImage`, `present` and its images and render-finished semaphores; the acquire ring stays the core's, each slot holding its backend semaphore.
- Several backends at once (B8): `hal.Instances` holds an optional instance per backend compiled in, brought up from `hal.Source`, which names a source per backend (null: not brought up; `Source.system` brings up all). The adapter list is every running backend's, concatenated in `Backend` order; each backend adapter points at its own instance, so `Device.open`, `surfaceCaps` and `currentExtent` take no instance. `Candidate.backend` lets `select` honour a named `backendType`, and a request no running backend can serve answers with that backend's bring-up reason.
- Messages: the core names no backend call. A loss names `Device.callName(call)` for `submit`, `completed`, `wait`, `wait_queue`, `create_swapchain`, `acquire` and `present`; an adapter that cannot present says what it lacks (`presentLack`); instance messages name the backend (`hal.backendName`, `hal.built_with`).
- `wait(serial, timeout)` is called with no core lock held, so other threads submit and retire meanwhile; a serial not yet submitted answers `Timeout`, and the backend guards any bookkeeping of its own the wait reads (Vulkan's `vkWaitSemaphores` reads none; the 1.1 path's fences (G3) do, and D3D12's fence events will).
- `PassDesc` is neutral: attachments, resolve targets, load and store ops after the zero-init rewrite, the timestamp writes. Vulkan 1.3 encodes it as dynamic rendering, the 1.1 path as a cached `VkRenderPass` and framebuffer (G2), D3D12 as `OMSetRenderTargets` with clears, `DiscardResource` and `ResolveSubresource`. As built, the timestamp writes stay separate calls around `beginPass` (they are queries, not attachments), and the pass's start state (viewport, scissor, stencil reference) is set by the core with the ordinary commands. The desc carries the sample count and the format of every attachment and resolve target (G2's render pass key), and lives from `beginPass` to `endPass`, which is given it again for D3D12's resolves and discards.
- Errors: `hal.Error` is today's `vk.Error` set under a neutral name; `HRESULT`s map into it (`E_OUTOFMEMORY`, `DXGI_ERROR_DEVICE_REMOVED`/`RESET`/`HUNG` → `DeviceLost`). `fault.failVk` and `VkFault` become `failDriver` and `DriverFault` with the same five ops.

### State tracking and barrier encoding

The tracker ends at a `Change`; encoding begins at `hal.sync`.

- `state.zig` keeps, per buffer and per texture, in `Usage` terms only: the last write, the reads since, and for a texture the reads that moved it to another state since that write, whether it came from the presentation engine, and its last scope's backend state and parts. The backend state is an opaque `u32` the backend computes from the scope's usages (Vulkan: the layout); the tracker only compares it, because when a read needs a transition differs per backend (Vulkan moves between read layouts, D3D12 unions read states). It names no stage, access, layout or resource state.
- `use` and `useScope` return a `Change { before, after }` (the caller has the resource) for every write, every move to another state, a first use included, and every read the resource did not hold since its last write or move. Today's "no barrier needed" answers become the Vulkan encoder's to give.
- Textures stay tracked whole. A scope with a write and another usage (render to one mip while sampling another) reports its usages as `parts`, and the next `Change` carries them as its `before`. The parts name usages, not subresource ranges: D2 adds the ranges, sized to what `d3d12/sync.zig` needs.
- Encoders are pure tables over `Usage`:
  - `vulkan/sync.zig`, sync2: stage, access and layout per usage (today's table, moved); the layout is a function of the usage set, `GENERAL` when `parts` is set; a first use or a read after reads in one layout emits nothing. Output is bit-identical to today's.
  - `vulkan/sync.zig`, sync1 (G4): the same table narrowed to `VkPipelineStageFlags` and `VkAccessFlags`, emitted with `vkCmdPipelineBarrier`.
  - `d3d12/sync.zig`: one `D3D12_RESOURCE_STATES` per usage; a resource's state is its write usage's state or the union of its read usages' states; a `Change` whose two states differ is a transition, per subresource when `parts` is set; a write after a write in `UNORDERED_ACCESS` is a UAV barrier.
- Legacy `ResourceBarrier` only, no enhanced barriers: they need Windows 11 22H2 or the Agility SDK plus driver support, the legacy path is needed anyway wherever those are missing, and nothing wgz does needs what they add.

### Formats

- Core `format.zig` keeps `Spec` (texel size, aspects, the spec's capabilities, copy and aspect rules) and loses its `VkFormat`.
- A backend fills, per WebGPU format, `Resolved { native: u32, caps }` at adapter time (`format.Formats`, the adapter's `formats`). `caps` is a neutral set: sampled, linear filter, colour attachment, blend, depth-stencil attachment, four samples as an attachment and four samples as a sampled texture (Vulkan's counts differ per usage, D3D12's `MULTISAMPLE_RENDERTARGET` and `MULTISAMPLE_LOAD`), resolve, storage write, storage read-write. The feature helpers (`float32FilterableSupported` and the rest) read `caps`.
- Vulkan (`vulkan/format.zig`): its candidate lists, `optimalTilingFeatures` and sample counts, as before; a storage image is both storage capabilities, and resolve is the spec's rule.
- D3D12: `d3d12/format.zig` holds the resource format (typeless for depth and for formats with an sRGB sibling), the view formats, and `CheckFeatureSupport(FORMAT_SUPPORT)`. `depth24plus` is `D32_FLOAT`; `depth24plus-stencil8` and `stencil8` are `D24_UNORM_S8_UINT`; the stencil aspect is plane 1.

### Memory

`alloc.zig` is a library the backends call, not something the core sees.

- Its error set is `hal.Error`, and a pool's category is a backend-defined index (`alloc.Category`). Vulkan passes linear and optimal. D3D12 passes buffer, texture and render-or-depth texture, which is resource heap tier 1's separation, used on every tier so there is one path.
- D3D12 memory types are the heap types: `DEFAULT`, `UPLOAD` (`MAP_WRITE` and staging), `READBACK` (`MAP_READ`). WebGPU already limits `MAP_WRITE` to `COPY_SRC` and `MAP_READ` to `COPY_DST`, which is what those heaps allow. Blocks are `ID3D12Heap`s with placed resources; a dedicated request is a committed resource. A heap cannot be mapped, so the allocation carries no pointer and a mappable buffer maps itself once.
- The same free-list code hands out descriptor ranges (below), in units of one descriptor: `alloc.Ranges`, over one fixed heap, `PoolFull` when it has no room.
- Zero-init stays in the core (the bit per subresource, the load-op rewrite). `clearBuffer` is `vkCmdFillBuffer` or a copy from a zeroed upload chunk. `clearTexture` is `vkCmdClear*Image`, or on D3D12 `ClearRenderTargetView`/`ClearDepthStencilView` for a texture created renderable and a copy from a zeroed upload chunk otherwise. A placed render target is always cleared or fully copied before use, which the load-op rewrite already guarantees.

### The fake drivers

- `fake/gpu.zig`: what is not Vulkan in `fake_vk.zig`: memory with poisoning, buffers and their byte segments, images and texel planes, the software copies, fills, clears and resolves, handle generations, in-flight tracking, the violation counter, and the logs tests read (`PassRecord`, `Draw`, `DispatchRecord`, `TimestampRecord`).
- `fake/hazard.zig`: the hazard model with its vocabulary taken out. `Hz`, `useHz`, `transitionHz`, `applyBarriers`, the segment and subresource bookkeeping and the rules stay as they are: a use after a write needs a barrier whose first scope covers the write and whose second covers the use; a write after reads needs an ordering; a barrier covers only what it names; the barriers of one call do not chain. Scopes are opaque mask pairs that the caller has already expanded, and whether a use writes is an argument.
- `vulkan/fake_vk.zig` keeps the entry points, the stage and access expansion and the layout check. It feeds sync2 barriers, and sync1 barriers widened to the same masks, to the one kernel: G4's "one rule set".
- `d3d12/fake_d3d12.zig` implements the COM vtables the backend calls. A transition is a barrier from everything to the uses its `StateAfter` permits; a UAV barrier is one from UAV to UAV. Its own checks stand where the layout check does: `StateBefore` equals the tracked state, each command finds the state bit it needs, a write state is held alone. It also counts what D3D12 leaves to the application: a final `Release` of anything a running command list uses, an allocator reset in flight, a descriptor table set from a heap that is not bound or a range since freed, `ResizeBuffers` with a back-buffer reference outstanding, a copy footprint off the 512-byte placement or 256-byte pitch alignment.
- The port's unit tests read the logs through `fake/gpu.zig` and run once per backend; tests of one API's calls stay beside that backend.
- `fake_vk.trace` (S4) logs every render pass begun and ended, draw and dispatch with the state it runs with, and barrier the fake executes; `trace_tests.zig` compares that log over the failure sweeps' scenarios with `testdata/fake_trace.txt`, recorded before S4 moved the recording behind `hal.zig`. S5 moves the hook to `fake/gpu.zig`. After the split's review the trace also logs query resets, timestamp writes and result copies, and `trace_tests.zig` adds scenarios of its own (depth-stencil with read-only aspects and an undefined one zero-filled, a multisampled resolve with discards, an integer clear, render and compute timestamps with their resolve, and memory and submit faults), appended to the recording with the earlier lines unchanged.
- As built (S5): `vulkan/fake_vk.zig` keeps views, descriptors, pipelines, query pools and swapchains besides the entry points, and the format tables (bytes per texel, planes, clear encodings, which formats a resolve averages); `fake/gpu.zig` stores an image's bytes per texel and its format and layout as opaque values. The logs keep the driver's own values where the API has them (a pass's layouts and load and store ops, a dispatch's barrier masks, a draw's index type); viewport and scissor are neutral. `useHz` takes the accesses a use writes (0 for a read) rather than a flag, because only those are made available; `barrierSubresource` and `barrierRanges` apply one barrier call. The tests left on `check-style`'s `not_yet_split` drive the fake in Vulkan's values and come off as their suites run once per backend.

### Order

The split lands first and G2, G3 and G4 build on it. Written before it, each would add a second Vulkan encoding to files that mix validation with Vulkan calls, and the split would then move both. After it, each is one file inside `src/port/vulkan/` behind an interface the D3D12 backend also implements, tested by the kernel and logs both share. G1 and G5 do not wait.

## Shaders: an own DXIL emitter

`src/port/wgsl/dxil/`, beside `spirv/`, from the same verified IR. Shader model 6.0 is the floor; a module is marked higher only when a feature it `requires` needs it.

- Rejected, HLSL text plus DXC at build time: DXC is an LLVM fork `zig build` cannot build, released as binaries for Windows and x86_64 Linux only, so every consumer's build would download one and arm64 and macOS hosts could not build a Windows target. It also adds a text emitter whose output a second compiler reinterprets.
- Rejected, DXBC (shader model 5.1 tokens): the format is smaller and structured like the IR, but it stops at 5.1, so `shader_f16`, subgroups, 64-bit integers, mesh shaders and ray queries could never lower; its only description is a token header; and nothing validates it but the runtime.
- Rejected, SPIR-V into D3D12: announced for shader model 7 only.
- Mesa's `nir_to_dxil` is this design's precedent: a DXIL writer with no LLVM.
- Signing is not an obstacle: the emitter computes the validator hash itself, so the container loads on every D3D12 runtime with no `dxil.dll`, no Agility SDK and no developer mode. The BYPASS sentinel is not used, since older runtimes refuse it.
- Parts:
  - `bitcode.zig`: the LLVM 3.7 bitstream (blocks, records, the type, constant, metadata and function blocks);
  - `container.zig`: the DXBC container with `DXIL`, `ISG1`, `OSG1`, `PSV0`, `SFI0` and `HASH` parts, and the hash;
  - `emit.zig`: one container per entry point. Structured control flow becomes basic blocks; locals become SSA values during the walk (Braun's construction, which structured code makes direct), and arrays stay `alloca`;
  - `reader.zig`, `dis.zig`, goldens under `dxil/golden/`, as `spirv/` has.
- Mapping:
  - `@group` is the register space and `@binding` the register, per class: `b` uniform buffers, `t` sampled textures and read-only storage buffers, `u` storage buffers and storage textures, `s` samplers. No layout is needed at build time. Space 8 is wgz's own.
  - Buffers are raw: the emitter computes byte offsets from the WGSL layout, so a `mat2x2` column stride is whatever WGSL says.
  - IO: user locations are semantic `LOC` with the location as index; built-ins map to `SV_Position`, `SV_VertexID`, `SV_InstanceID`, `SV_IsFrontFace`, `SV_Depth`, `SV_Coverage`, `SV_SampleIndex` and the compute thread ids.
  - `vertex_index` and `instance_index` include the first vertex and instance in WGSL and not in D3D. A vertex shader that reads either adds two root constants (`b0, space8`) the backend sets per draw; `num_workgroups`, which D3D has no system value for, is three at the same register, set per dispatch. `dxil.Entry.system` says which a shader reads.
  - Clip space, depth range and framebuffer origin are WebGPU's already: no viewport flip.
  - `discard` is D3D's `discard`, which keeps running as WGSL's does.
  - Workgroup variables are zeroed by emitted code (D3D leaves them undefined). That is the lowering G5 needs without `shaderZeroInitializeWorkgroupMemory`, so it is one IR pass both use.
  - The IR leaves indices into `uniform` and `storage` memory unclamped and relies on the driver. On D3D12 a view in a descriptor table has a size the hardware bounds reads by and a root descriptor has none, which is why "Binding model" uses no root descriptors. The bound holds on WARP and the Arc (measured in B5); a device where it does not would have the emitter clamp those indices too (`Options.clamp_buffer_indices`, built and validated in X3, off).
- Reflection is format-independent and unchanged. `gpu.ShaderCode` gets one payload per format the build's backends need (`spirv`, `dxil`), and `wgz_build.shaderModule` emits each; G5's per-device variants use the same mechanism.
- Validating, where spirv-val stands for SPIR-V:
  - `dxil/check.zig`: the emitter's own invariants, in `zig build test` on any host;
  - DXC's validator over every golden and every shader of wgz's set, in `zig build test` on x86_64 Linux: a pinned DXC release package as a lazy dev-only dependency, as the wgpu-native zips are for the oracle, reached through a C++ shim over `IDxcValidator` that the dev steps build as they build SPIRV-Tools' wrapper. Dependents never fetch it;
  - on Windows, the driver's own compile at pipeline creation on WARP and the Arc, with the debug layer on;
  - execution: the exec cases of `spirv-emitter.md` ("Execution testing") run on D3D12 on WARP, which is deterministic as lavapipe is, and on the Arc. There is no DXIL execution on Linux.

## Binding model

- One root signature (version 1.1, data volatile) per pipeline layout:
  - per bind group, a descriptor table for its buffers and textures and a second for its samplers, each omitted when empty;
  - immediates: 16 root constants at `b1, space8`;
  - the system constants at `b0, space8`: the two draw constants above, or a compute shader's three `num_workgroups`.
  At most 8 × 2 + 16 + 3 = 35 of the 64 words.
- No root descriptors. A root CBV, SRV or UAV has no size and so no bounds, and `arrayLength` has nothing to read.
- The device owns one shader-visible `CBV_SRV_UAV` heap and one sampler heap, bound once per command list; RTV and DSV descriptors live in CPU-only heaps. Ranges come from `alloc.zig`'s free list.
- A bind group is immutable, so it is a fixed range written once at `createBindGroup` (`CreateConstantBufferView`, `CreateShaderResourceView`, `CreateUnorderedAccessView` straight into the heap) and `setBindGroup` is one `SetGraphicsRootDescriptorTable`. The range is freed when the group's last-use serial retires.
- Buffer views carry the bound offset and size: a CBV rounded up to 256 bytes (uniform buffers are allocated to a multiple of 256), a raw `R32_TYPELESS` SRV or UAV in 4-byte elements, which is what `arrayLength` reads through `getDimensions`.
- Dynamic offsets: a group with dynamic bindings gets, at `setBindGroup`, a transient range from a per-submission ring in the same heap: the group's static descriptors copied and the dynamic buffers' views written at their offsets. The ring is freed when the submission retires. Translation already runs at submit, in order and under the device lock.
- Samplers: D3D12 allows 2048 descriptors in the shader-visible sampler heap. Sampler descriptions are deduplicated per device, and a group's sampler table is a range cached by its tuple of samplers, so groups that share samplers share a range. A full heap is an out-of-memory error at `createBindGroup`.
- The heap size is fixed at device creation, at the tier's limit capped at one million descriptors; a full heap is an out-of-memory error.
- Binding arrays (N8) are a range of N in the group's table; an unbound element is a null descriptor, which reads zero.

## Device, adapters and surfaces

- Bindings: translate-c of Zig's bundled mingw `d3d12.h`, `dxgi1_6.h` and `d3d12sdklayers.h`, C style, so calls go through `lpVtbl`. They are translated for a Windows target; the Linux unit run compiles the backend and its fake against the same module, where the layouts differ from Windows' and agree with each other. A layout test of a dozen structs runs on Windows.
- Loading: `d3d12.dll` and `dxgi.dll` with `LoadLibraryW` on the first instance, never linked; a missing one makes D3D12 adapters absent. Every `HRESULT` call goes through `d3d.call`, which maps the result and holds the fault hook, keyed by the method name at comptime.
- No Agility SDK: it is a redistributable `D3D12Core.dll` beside the exe plus exported symbols, a binary the consumer would ship. The in-box runtime is the target and capabilities are asked with `CheckFeatureSupport`.
- Adapters: `IDXGIFactory6::EnumAdapterByGpuPreference` (high performance, or minimum power for `low_power`), then WARP (`DXGI_ADAPTER_FLAG_SOFTWARE`), which alone answers `force_fallback_adapter`. `adapterType` is CPU for WARP, integrated when `ARCHITECTURE1.UMA`, else discrete.
- Accepted: a device at feature level 11_0 whose highest shader model is at least 6.0 and whose resource binding tier is at least 2. An adapter below that is refused, never reported with lower limits, as on Vulkan.
- Limits start at the WebGPU defaults and rise to what D3D12 fixes; `minUniformBufferOffsetAlignment` is 256.
- Features reported as the Vulkan backend does: when the device has it and its slice has landed. `timestamp_query` from the queue's timestamp frequency; `depth32float_stencil8` always; `float32_filterable`, `float32_blendable` and `bgra8unorm_storage` from format support.
- Debug layer: `WGZ_D3D12_DEBUG=1` enables it and sends its messages to `std.log`. `test-windows` sets it, so an error or corruption message fails the test; it is installed on the gate machine, which the Khronos layer is not.
- Copies between buffers and textures: D3D12 wants the footprint offset on 512 bytes and the pitch on 256. `writeTexture` stages rows itself, so only `copyBufferToTexture` and `copyTextureToBuffer` with an unaligned offset need the footprint re-based on an aligned offset with a source box, split in two when a row straddles; the fake checks the alignment.
- Loss: `DXGI_ERROR_DEVICE_REMOVED`, `RESET` or `HUNG` from any call, or a fence that reads `UINT64_MAX`, loses the device through the core's `loseLocked`, with `GetDeviceRemovedReason` in the message. `DriverFault` maps: `allocate_memory` and `create_object` to `E_OUTOFMEMORY` from the creating call; `queue_submit` to the removed code from the `Signal` after `ExecuteCommandLists`, with nothing executed; `acquire` to a waitable that times out or a removed code; `present` to a `Present` that is made and then answers removed.

### Surfaces

- Sources: an HWND (`Surface.fromHwnd`, so `HostWindow` and `ChildWindow` are unchanged), and a composition surface with no window, `Surface.forComposition`, chained with a private `sType` as `WgzShaderReflection` is.
- Swapchain: `CreateSwapChainForHwnd` or `CreateSwapChainForComposition` on the queue, `FLIP_DISCARD` (`FLIP_SEQUENTIAL` for composition), two buffers (three for mailbox), the frame-latency waitable with a maximum latency of 1, and the tearing flag when DXGI has `PRESENT_ALLOW_TEARING`.
- Formats: flip swapchains hold BGRA8, RGBA8, RGBA16F and RGB10A2 only. The sRGB surface formats are those buffers with an sRGB render-target view. The colour space is sRGB for the 8- and 10-bit formats and scRGB for RGBA16F. HDR metadata is not in `gpu.Surface` and is not added here.
- Present modes: fifo is `Present(1, 0)`, mailbox `Present(0, 0)`, immediate `Present(0, ALLOW_TEARING)`.
- Acquire waits on the waitable for 100 ms, the Vulkan backend's bound, and answers `Timeout` after it, so `frame_loop` keeps its owed frame and its 500 ms stop. The texture wraps `GetBuffer(GetCurrentBackBufferIndex())`. A second acquire before present returns the same texture, as on Vulkan.
- DXGI never says "out of date". Before acquiring, an HWND surface compares the client rect with the configured size: zero is `Outdated`, a difference `SuccessSuboptimal`. A composition surface has no window to ask and is resized only by `configure`.
- Resize: one swapchain per surface for its life. `configure` expires the current texture, waits for the queue to idle, releases every back-buffer reference (their `Texture` objects become `destroyed`), then calls `ResizeBuffers`. The retired-swapchain handling stays inside the Vulkan backend.
- Present: the back buffer goes to `PRESENT` through the tracker, a frame nothing drew into is cleared, then `Present`. `DXGI_STATUS_OCCLUDED` is success.
- Composition: the swapchain is created by the first `configure`, on whatever thread calls it. `Surface.compositionSwapChain()` returns the `IDXGISwapChain1*`, and the host attaches it on its UI thread (`ISwapChainPanelNative::SetSwapChain`, or `IDCompositionVisual::SetContent`). wgz calls neither, since `frame_loop` configures on the render thread and `SetSwapChain` refuses any thread but the panel's. `Surface.setCompositionScale` sets `IDXGISwapChain2::SetMatrixTransform` for the panel's DPI scale. A composition surface is D3D12 only: `requestAdapter` with it as `compatible_surface` returns no Vulkan adapter.

## Testing

- Fake: `fake_d3d12.zig` under `port-unit` on every host, so the D3D12 backend's lines are in the kcov report from Linux. Each slice lands with the fake tests that cover its lines; the coverage baseline does not drop, and Windows-only code is the loader behind the same getter seam `vk.zig` has.
- `test-windows` runs the test exe once per leg, chosen by runner flags:
  - port, Vulkan, Arc (today's);
  - port, D3D12, Arc;
  - port, D3D12, WARP;
  - wgpu-native, D3D12 (`-Dgpu-impl=wgpu_native`, the oracle).
  Each D3D12 leg has its own skip list, empty when D8 is done.
- Acid: the port on D3D12 renders every scene on WARP and on the Arc against the existing references, under the tolerances wgpu-native on D3D12 passes today. D8 records the measured difference per tile beside the first milestone's table. A tile outside tolerance is investigated, not re-toleranced.
- Differential: one exe holds both backends, so a `test-windows` leg renders every acid scene and runs every exec case on the Arc through Vulkan and through D3D12 and compares the two directly, at each tile's tolerance and with the exec table's listed NaN lines as the only allowed differences.
- The presence table of `native-features.md` gains WARP and the Arc on D3D12.

## Native features on D3D12

A feature is reported when the device has it and its slice has landed. Until D7 lands D3D12 reports none.

| Feature | D3D12 |
|---|---|
| compute-pass `timestamp_writes` | `EndQuery(TIMESTAMP)` before the first and after the last dispatch, `ResolveQueryData` |
| `timestamp_query_inside_passes` | `EndQuery(TIMESTAMP)` between draws; D3D12 queries need no reset |
| `texture_formats_tier1`, `tier2` | reported when every format of the tier has typed UAV store, and load for read-write (`FORMAT_SUPPORT2`, `TypedUAVLoadAdditionalFormats`) |
| `immediates` | the 16 root constants; `SetGraphicsRoot32BitConstants`, `SetComputeRoot32BitConstants` |
| indirect draws and dispatch | `ExecuteIndirect` with a draw, indexed-draw or dispatch signature, on the caller's buffer |
| `indirect_first_instance` | reported. For a vertex shader that reads `vertex_index` or `instance_index`, a compute pre-pass copies the arguments into a buffer whose records lead with the two draw constants, and the signature loads them |
| `multi_draw_indirect`, `_count` | `ExecuteIndirect` with `MaxCommandCount` and a count buffer; both reported |
| `binding_arrays` | a descriptor range of N; `createHandle` with the non-uniform flag; null descriptors where unbound |
| pipeline cache | `ID3D12PipelineLibrary`, serialised to the consumer's bytes; a device without it ignores the bytes |
| occlusion queries | `BINARY_OCCLUSION` |
| `depth_clip_control` | `DepthClipEnable = FALSE`; always |
| `clip_distances` | `SV_ClipDistance`; always |
| `dual_source_blending` | `SRC1` factors, the second source being the shader's `SV_Target1`; always |
| `shader_f16` | shader model 6.2 and `Native16BitShaderOpsSupported` |
| `subgroups` | wave intrinsics, when `WaveOps` |
| `shader_int64`, 64-bit atomics | `Int64ShaderOps`; atomics need shader model 6.6 |
| mesh shaders | shader model 6.5 and `MeshShaderTier`; with N15's design |
| ray queries | shader model 6.5 and `RaytracingTier` 1.1; with N16's design |

## Selection

- `-Dgpu-impl=port` is unchanged. `-Dgpu-backends=` (port builds; a field of `build.zig`'s `Options`, so dependents passing `depArgs` forward it unedited) names the backends compiled in: `vulkan` on Linux and Android; on Windows `vulkan` until D8, then `vulkan,d3d12` (owner ruling). Any of `vulkan`, `d3d12` or `vulkan,d3d12` may be named on Windows. `d3d12` for a non-Windows target is a configure error.
- `gpu.backends` is the comptime set. `-Dshader-format=auto` gives a port build the payloads of its backends.
- `backend_type`:
  - `.vulkan` or `.d3d12` asks for that backend only, and is `Unavailable` when it is not compiled in or has no accepted adapter;
  - `.default` chooses per machine. On Windows: Vulkan when an accepted device exists (1.3; Windows has no CPU Vulkan device), else D3D12 on hardware, else WARP. Elsewhere Vulkan, as now. `force_fallback_adapter` is lavapipe on Linux and WARP on Windows, which ends the one test that Windows had no software adapter for.
- The choice is per machine because the machines D3D12 is for (no Vulkan 1.3 driver, a session without a GPU) are known only at run time. Vulkan goes first where both work: it is the backend the Arc has passed in full, and one backend on every OS keeps the native tier's lowerings and the goldens in step.
- `gpu.default_backend` is `.default` on the port, and stays `.d3d12` on Windows for wgpu-native.
- guitar-tutor and A2 ask for `gpu.default_backend` in the app, as "Becoming the default" already says; their `.d3d12` requests work again but pin the backend. A test that compares goldens pins the family it compares (`.vulkan` or `.d3d12`), so A2 keeps its `d3d12` set for the port's D3D12 beside the Vulkan-on-Windows set.

## Slices

Each is done under the gate of `vulkan-backend.md` ("Slices"), tests first.

1. **S1, neutral state tracker.** `state.zig` without Vulkan, `Change`, `parts`; `vulkan/sync.zig`. Tests: the tracker's cases in usage terms; a mixed scope reports its parts; the fake's barrier log over the whole unit suite equals a recording made before the change; the `check-style` import rule, for `state.zig`.
2. **S2, formats and allocator.** `Spec` without `VkFormat`, `caps`, `vulkan/format.zig`; `alloc.zig` on `hal.Error` and categories. Tests: the format tests against `caps`; every reported feature and limit on lavapipe and the Arc unchanged; the allocator's suite with three categories.
3. **S3, the interface: device, queue, memory, resources.** `hal.zig`; the Vulkan halves of `instance`, `adapter`, `device`, `queue`, `buffer`, `texture`, `sampler`, `query`, `shader` move to `src/port/vulkan/`; `failDriver`. Depends on S1, S2. Tests: suite counts unchanged on lavapipe and the Arc; the import rule for the moved files; the ReleaseSmall demo within 1% of 798,208 B.
4. **S4, the interface: bindings, pipelines, commands, surfaces.** `layout`, `bind_group`, `pipeline`, `render_pipeline`, `surface`; `translate.zig` calls `hal` commands with `PassDesc`. Depends on S3. Tests: as S3, plus the fake's pass, draw and dispatch logs equal to a recording; the import rule for all of `src/port`.
5. **S5, the fake's shared parts.** `fake/gpu.zig`, `fake/hazard.zig`; unit tests read logs through it. Depends on S4. Tests: the kernel's rules with a two-bit toy vocabulary and no Vulkan import; every existing hazard and violation test unchanged.
6. **X1, DXIL container and bitcode.** `bitcode.zig`, `container.zig`, the hash, `reader.zig`, `dis.zig`, the DXC package and validator shim. Depends on nothing. Tests: the hash over checked-in DXC-built containers equals their digests; a hand-built empty compute shader passes the validator; the reader round-trips what the writer wrote; the package's contents recorded here.
7. **X2, functions.** Types, constants, control flow, SSA construction, operators and built-ins, entry-point signatures, the workgroup-zeroing IR pass. Depends on X1. Tests: every lowering case validates and has a golden; `check.zig`.
8. **X3, resources.** Buffers, textures, samplers, `arrayLength`, resource metadata and `PSV0`. Depends on X2. Tests: every shader of wgz's set validates; goldens; register and space of each binding read back.
9. **X4, build step.** `ShaderCode.dxil`, `shaderModule` per backend, `-Dgpu-backends`. Depends on X3. Tests: `tests/shader_consumer` built for Vulkan only, D3D12 only and both, asserting the payloads each gets.
10. **D1, device.** Bindings, loader, `d3d.call`, `fake_d3d12` skeleton, adapters, device, queue, fence, loss and faults. Depends on S3. Tests: the driver and fault suites on the fake; on WARP and the Arc `requestAdapter(.d3d12)` and a device; the measured capabilities recorded here; the layout test.
11. **D2, clear screen.** Swapchain on an HWND, acquire, present, the RTV heap, `d3d12/sync.zig`, a pass that only clears. Depends on D1, S4, S5. Tests: the surface suite on the fake, with resize under an outstanding reference; `demo-win32` clears and resizes on the Arc and on WARP with the debug layer silent.
12. **D3, buffers.** Heaps through `alloc.zig`, mapping, `writeBuffer`, buffer copies, zero-init. Depends on D1. Tests: the buffer and copy suites on the fake and both real legs.
13. **D4, textures.** Textures, views, `writeTexture`, the four copies with the footprint re-basing, depth and stencil planes, `clearTexture`. Depends on D3, D2. Tests: the texture, copy and texture-fault suites; the copy acid tiles on WARP and the Arc.
14. **D5, binding model.** Descriptor heaps, root signatures, bind groups, samplers, dynamic offsets. Depends on D4. Tests: the layout and bind-group suites; the fake's descriptor violations; out-of-bounds reads through a CBV and a storage view return zero on WARP and the Arc.
15. **D6, compute.** Compute pipelines and dispatch. Depends on D5, X4. Tests: the compute suite; the exec cases on WARP and the Arc.
16. **D7, render.** Render pipelines, passes, draws, MSAA resolve, depth-stencil, timestamps and query resolve. Depends on D6. Tests: the pass, render, depth, sampling and query suites; the fake's pass log equal to Vulkan's for every pass test.
17. **D8, whole suite.** Empty skip lists on both D3D12 legs, acid on both with the table, the differential leg, `.default` per machine, the Windows default set, the size of the two-backend demo recorded in `zig-webgpu-port.md`. Depends on D7.
18. **D9, composition surface.** `forComposition`, `compositionSwapChain`, `setCompositionScale`. Depends on D2. Tests: on the fake; a present to an unattached composition swapchain on the Arc; a Vulkan adapter refused for it.
19. **D10, native features.** The lowerings above for every N slice that landed before D7; later N slices carry their own. Depends on D8.

## X1 as built

- `src/port/wgsl/dxil/`, exported as `wgsl.dxil`, all in the wgz test module:
  - `bitcode.zig`: the item tree (blocks, abbreviation definitions, records with the abbreviation each used) and `Writer`, which encodes as LLVM 3.7's `BitstreamWriter` does;
  - `reader.zig`: the tree of a stream, `BLOCKINFO` included, refusing a bad magic, truncation and malformed abbreviations or block lengths;
  - `dis.zig`: an indented dump with LLVM 3.7's block and record names, text operands quoted;
  - `container.zig`: parts, the `DXIL` program header, `hash` (`ComputeHashRetail`) and `digest`;
  - `samples.zig`: the empty compute shader by hand, DXC's own module less its abbreviations, `llvm.ident`, the metadata kinds, `STAT` and `HASH`.
- The DXC fixtures are `dxil/fixtures/*.hlsl`, built in that directory with the package's `dxc -T <cs|vs|ps>_6_0 -E main <name>.hlsl -Fo <name>.dxil` (the profile is the name's stage). Their hashed lengths leave 56 bytes in the last block for `compute_empty` and fewer for the rest, so both final-block cases are covered. Rewriting the tree read from each `DXIL` and `STAT` part gives DXC's bytes, and so does rebuilding each container from its parts.
- `zig build dxil-val` (part of `test` on x86_64 Linux; elsewhere it fails, saying why) builds `dxil_val_tests.zig` with `dxc_validator.cpp`, a C shim over `IDxcValidator` compiled against the package's headers. The shim loads `libdxil.so` with dlopen, its path from the build's options, so nothing links against it. The tests: the hand-built shader and every fixture validate, and the validator's digest equals ours; ours equals the validator's for a container of every length from 32 to 180 bytes; a `PSV0` that disagrees with the module fails with the validator's message.
- The sample declares `dx.valver` 1.10 and the 60-byte `PSV0` runtime info that version implies, as DXC does. Which validator version the emitter declares, and so which `PSV0` layout it writes, is X3's choice.

## X2 as built

- Files under `dxil/`:
  - `llvm.zig`: the module in memory (types, module-level constants, globals, functions, instructions, metadata, attribute sets) and `write`, LLVM 3.7's record layout with relative value ids. Every constant is module-level. Metadata is interned as LLVM does: each string, constant and tuple once.
  - `decode.zig`: the module back from the bytes, refusing any record `write` does not write. The tests, `check.zig` and the goldens all go through it, and rewriting a decoded module gives the same bytes.
  - `text.zig`: a listing in the style of LLVM assembly, which the goldens are.
  - `signature.zig`: `ISG1`, `OSG1` and `PSV0`. Given the elements DXC chose, they equal DXC's parts byte for byte for the new fixtures `vertex_io`, `pixel_io` and `compute_shared`.
  - `emit.zig`, `check.zig`, `golden.zig`; `emit_tests.zig`, `golden_tests.zig`; goldens `dxil/golden/*.ll`, rewritten only by `zig build dxil-golden` (`tools/dxil_golden.zig`), for the same sets as the SPIR-V goldens.
- `emit` returns one container per entry point (`SFI0`, `ISG1`, `OSG1`, `PSV0`, `DXIL`, signed). It runs `workgroup_init.zeroWorkgroup` first.
- Everything is scalar: an IR value is its flat list of scalars, a `bool` is `i1`. Every call is inlined into the entry function, which DXIL requires below shader model 6.3.
- Locals and private variables:
  - Without an array in their type, they are SSA values, built during the walk by Braun et al.'s construction. A trivial phi is replaced by its one value at the end.
  - With an array, they are memory: one `alloca` per leaf. A leaf is a scalar position in the struct tree, with every array, vector and matrix level folded into its element index. A `bool` is an `i32` there.
  - A dynamic index into an SSA vector or matrix is a chain of selects (a store: one select per candidate). Into memory, it is index arithmetic and a `getelementptr`.
  - A private variable is set to its initializer at the start of the entry point.
- Workgroup variables are external group-shared globals, one per leaf. `PSV0` counts their bytes.
- `zeroWorkgroup` (`src/port/wgsl/workgroup_init.zig`, the pass G5 shares): each compute entry point that uses workgroup variables starts by zeroing them, then `workgroupBarrier()`. The invocations share the work: each variable is cut into parts holding no array (a path of members and elements); invocation 0 stores the parts under no array, and the `n` elements of a part under arrays are stored by the invocations in turn, in `if (index < n)` when the workgroup covers them, else in a loop from the index by the workgroup size. Each array index is `min(i / stride % count, count - 1)`. The index is the entry point's own input when it has one, else a parameter the pass adds; the loops count in a local it adds, and the pointer types go into a copy of the type pool (`types.Pool.clone`). Until the X4 review invocation 0 stored everything, which unrolled into a store per scalar: 4,097 stores and a 93 KB container for `array<f32, 4096>`, now one store in a loop. The barrier is the new IR instruction `workgroup_barrier`: `dx.op.barrier(80, 9)` here, `OpControlBarrier Workgroup Workgroup AcquireRelease|WorkgroupMemory` in SPIR-V. The SPIR-V emitter does not run the pass yet; G5 decides when it does.
- Control flow:
  - An `if` branches to its arm and a merge block, or straight to the merge when the else is empty.
  - A loop's header is its body's first block, and it has a continue block and a merge block.
  - Code no branch reaches is not written, and every block of the output has a predecessor.
  - The last `return` of an inlined function falls through when no other one branched to the call's exit.
- IO: one signature element per input or output, a row each. `SV_Target n` is in row `n`. `SV_Depth`, `SV_Coverage` out and `SV_SampleIndex` are not in the register file.
  - D3D12 links a vertex shader's outputs to a pixel shader's inputs by register, so between the two stages each value has a fixed row whatever else either declares (`emit.interstage`): `SV_Position` row 0, `LOC n` row `n + 1`, `SV_IsFrontFace` row 17, after every location. A location of 16 or more, beyond the backend's 16 inter-stage variables, is `error.LocationTooLarge`. Vertex inputs, matched by name, take a row each in order. Until the X4 review, every stage's rows followed declaration order, so a pixel shader that did not read the vertex shader's leading values in the same order failed linkage or read the wrong rows. `signature.zig`'s DXC fixtures are unaffected: they rebuild DXC's parts from the rows DXC chose.
  - Locations are `LOC` with the location as index. `perspective` is `linear`, `linear` is `noperspective`; `centroid` and `sample` follow, `flat` is `constant`. A sample-rate input or `SV_SampleIndex` sets `PSV0`'s sample frequency.
  - `front_facing` is `SV_IsFrontFace`, loaded as `i32` and compared with 0. `sample_mask` in is `dx.op.coverage`, `sample_index` is `dx.op.sampleIndex`.
  - The compute built-ins are `dx.op.threadId`, `groupId`, `threadIdInGroup` and `flattenedThreadIdInGroup`.
- Operators and built-ins:
  - `exp`, `log` and `pow` go through DXIL's base-2 `Exp` and `Log`. `atan2` is DXC's expansion of `Atan`.
  - Float `dot` is `dot2`, `dot3` or `dot4`. `length` and `normalize` use `Sqrt` and `Rsqrt`. `fwidth` is the sum of the absolute coarse derivatives.
  - `mix`, `step`, `smoothstep`, `clamp`, `cross` and `reflect` follow WGSL's definitions. Matrix products are sums of scalar products.
- `error.Unsupported` covered uniform, storage and handle globals, the texture instructions, `arrayLength` and `num_workgroups`, all X3's; X2 wrote plain `SV_VertexID` and `SV_InstanceID`.
- `error.WorkgroupTooLarge`: a workgroup over D3D12's 1024, 1024 and 64 per axis, or over 1024 invocations. WebGPU's limits are lower, so no device creates such a pipeline. The validator refuses it (case `interface/workgroup_size_from_const`, 16384 x 4).
- `Options.every_function`: a module without entry points becomes one container whose `main` inlines every function no other function calls, with zero arguments. It is a pixel shader when one of them discards or takes a derivative, else a 1x1x1 compute shader. That is how lowering cases without entry points reach the validator, where SPIR-V used `Linkage`.
- `check.zig` runs over every container the tests, goldens and cases emit:
  - one defined `void ()` function, named by `dx.entryPoints`, and only `dx.op` declarations, each called with a constant opcode;
  - blocks with one terminator each, phis first that name each predecessor once, a predecessor for every block but the first, allocas in the first block;
  - dominance of every operand;
  - the types of every instruction's operands.
- Validation (`dxil_val_tests.zig`): of the accept cases and corpus, 140 modules validate, 54 reach a resource (X3), 1 has a workgroup too large, and 2 have no IR. 10 of wgz's 21 shaders validate; 11 use resources. Of the 39 lowering and execution cases with goldens, 31 emit and validate. The 8 that reach resources are X3's to validate: `lower` `discard_continues`, `matrix_operations`, `pointers_and_globals`, `texture_parameters`, `textures`, `transitive_resources`, and `exec` `discard`, `interpreter_only`. The validator found no emitter bug.
- Measured: the validator accepts `PSV0` input-to-output dependency tables of zeros with no `dx.viewIdState` metadata, which is what the emitter writes. DXC computes both. Whether a runtime uses the tables is unverified (D1).
- Unverified, for D6 and D7's execution tests: that `SV_Position.w` in a pixel shader is WGSL's `position.w`. `@invariant` is dropped: DXIL has no invariant output.
- The coverage step includes the `dxil-val` module, so `dxc.zig` is measured.

## D1 as built

- `src/c/d3d12_c.h` is translated by `translateD3d12` (`build.zig`) for x86_64-windows-gnu (a Windows target translates for itself) and compiled for the build's target. `src/port/d3d12.zig` holds the module (`c`), the IIDs (`iid`), `invoke` (a method through `lpVtbl`), `call` (an `HRESULT` method mapped by `check`, and where `fault.failDriver` strikes, keyed by method name: `ExecuteCommandLists` is `queue_submit`, answered with `DXGI_ERROR_DEVICE_REMOVED` and not made), and `Entry`: `CreateDXGIFactory2`, `D3D12CreateDevice`, `D3D12GetDebugInterface` and the kernel32 event calls, from `d3d12.dll` and `dxgi.dll` loaded once and counted (`acquireSystem`) or from the fake. Off Windows the system source is unavailable ("D3D12 needs Windows").
- Build switch: until X4's `-Dgpu-backends`, the backend was compiled only into the port's own test builds; X4 as built replaces it. `hal.Backend` names both backends; one not compiled in is `noreturn` in every union (`hal.compiled` lists the others).
- What a slice has not built yet is `noreturn` in `d3d12/device.zig` (buffers, textures, views, samplers, shader modules, query sets, layouts, bind groups, pipelines, swapchains, semaphores, barriers), so `hal` dispatches a call about an object on that object, and the few device calls only such an object leads to (viewport, scissor, stencil reference, draws, dispatch, the barrier batches) skip a backend that cannot make it (`hal.makes`). The creations the core can reach answer `error.Unknown`, so a D3D12 device makes an invalid object with an out-of-memory error. The adapter reports no feature and no format, and `presentLack` until D2.
- Instance (`d3d12/instance.zig`): the debug layer goes on before any device when `hal.Validation.d3d12` asks (`WGZ_D3D12_DEBUG=1` in `wgpuCreateInstance`, as `WGZ_VK_VALIDATION` for Vulkan) and it is installed; the factory is `IDXGIFactory6` (an older DXGI is Unavailable, "DXGI 1.6 (Windows 10 1803) is needed"). Enumeration lists the hardware adapters by `EnumAdapterByGpuPreference(HIGH_PERFORMANCE)`, skipping the software one, then `EnumWarpAdapter`; low power is the core's choice among them by device type. Each adapter is described (`d3d12/adapter.zig`: `GetDesc1`, the UMD version from `CheckInterfaceSupport(IDXGIDevice)`, and a device at 11_0 for the feature level, the shader model asked from 6.7 down, the binding and heap tiers, UMA and the direct queue's timestamp frequency) and released; a device opens it again by LUID, or as WARP.
- Limits: WebGPU's defaults raised to D3D12's constants for texture sizes and layers, the uniform binding size (65,536), the uniform offset alignment (256), vertex attributes (32), colour attachments and the compute limits (32 KiB, 1,024 invocations, 1,024 × 1,024 × 64, 65,535 groups). The binding counts and buffer sizes stay at the defaults until D3 and D5.
- Device (`d3d12/device.zig`): a device at 11_0, a direct queue, a fence whose value is the last finished serial (`UINT64_MAX` is a removed device, `DeviceLost`), and a second fence `waitQueue` signals, so the serials never run ahead of the submissions. A wait takes an event of its own, `SetEventOnCompletion` and `WaitForSingleObject` with the timeout rounded up to milliseconds; an event given up on stays registered with the fence, so it is parked until the fences are released rather than closed. A submission closes its lists, executes them and signals its serial; a loss there first waits for the earlier serial. Command allocators and lists are made in pairs and reused once their submission retired. Labels are PIX events (ANSI, metadata 1). The debug layer's messages are drained to `std.log` (`d3d12` scope; corruption and errors are errors, which fail a test) after each submission and at close. `callName` names the `ID3D12…::` methods.
- The fake (`d3d12/fake_d3d12.zig`) implements the factory, adapters, device, queue, fences, allocators, lists, debug interface, info queue and events, keeps each queue's signals in order (completing at once, at a wait with no timeout, or when the test moves the fence), and counts as violations on `fake/gpu.zig` what D3D12 leaves to the application: an allocator reset or released, or a list released, while its submission runs; a list closed twice, reset or executed open; unbalanced events; an event closed while a live fence names it.
- Tests: `d3d12/driver_tests.zig` and `d3d12/fault_tests.zig` run the instance, adapter, device and queue suites and the `queue_submit`, hang and host-allocation faults on the fake; the system test (Windows only) makes a device on the GPU and on WARP, and with `WGZ_D3D12_REPORT=1` prints the capabilities recorded above. `port-unit-windows` (part of `test-windows`) runs the whole port unit suite on Windows with `WGZ_D3D12_DEBUG=1`, passed through `WSLENV`.
- The core: a device destroyed while an empty command buffer's submission has not retired frees that submission (it holds no reference, so nothing kept the device alive for it); the adapter info's description is the driver info alone when there is no driver name.

## X3 as built

- Versions, decided: `dx.valver` stays 1.10, so `PSV0` keeps the 60-byte runtime info and its resource bindings are `PSVResourceBindInfo1` (24 bytes: type, space, lower and upper bound, kind, flags). That is what the pinned DXC writes for shader model 6.0 and what its validator rebuilds `PSV0` from and compares; an older version would buy nothing the in-box runtime needs, and every record carries its size, so a runtime that knows a shorter layout reads the prefix it knows (unverified on an old runtime: D1).
- `resources.zig` maps a binding: `@group` is the space and `@binding` the register, `b` uniform buffers (CBV), `t` sampled textures and read-only storage buffers (SRV), `u` read-write storage buffers and every storage texture (UAV), `s` samplers. It writes `PSV0`'s bindings and reads them back (`readPsv`); the tests compare every entry point's with the WGSL bindings its functions use.
- Resources:
  - Each one the entry point's functions reach gets its handle (`createHandle`) in the entry block. They are sorted as DXC's container writer lists them, CBVs, samplers, SRVs, UAVs, each by space and register, which also numbers each class's range ids. `dx.resources` names the WGSL variable and an `undef` of the struct DXC would declare (`%struct.ByteAddressBuffer`, `%"class.Texture2D<vector<float, 4> >"`, `%cbuffer.<name>`), whose first member gives a texture's component count.
  - Uniform buffers are CBVs of the variable's size rounded up to 16 bytes, read with `cbufferLoadLegacy` a row at a time, as floats or integers; each scalar is the column its WGSL offset gives. A dynamic offset that moves by whole rows shifts the row; one that does not (a `mat2x2` column, a vector component) picks the column with selects.
  - Storage buffers are raw views. A load or store covers a run of up to four adjacent scalars that are all floats or all integers (`bufferLoad`, `bufferStore` with a contiguous mask), at the byte offset of the WGSL layout. `arrayLength` is the view's byte size from `getDimensions`, less the array's offset, divided by its stride.
  - Sampled textures are `Texture2D<T4>`: `sample` at the implicit level (a module without entry points that samples so becomes a pixel shader), `sampleLevel`, `textureLoad` at a level, `getDimensions` (level 0 without one); offsets are the immediate operands. Storage textures are `RWTexture2D` of the format's channels: a load reads those and fills the rest with 0, 0, 1; a store writes all four components (mask 15), of which the view's format keeps its own.
  - A texture or sampler value is its handle, so one passed to a function is inlined with it. With no entry point to give it a handle (`Options.every_function`), a texture or sampler parameter is `error.Unsupported`, as are workgroup variables in a pixel shader; no case reaches either.
- Shader flags and `SFI0` features, which the validator recomputes and compares: raw buffers (`0x10`, no feature); a typed UAV load of more than one channel (`0x2000`, `TypedUAVLoadAdditionalFormats`, feature `0x800`, which the device must report: D10's `texture_formats_tier2`); a UAV in a vertex shader (`0x10000`, feature `0x4`, a read-only storage texture there).
- System constants: `b0, space8` is a CBV whose row 0 is read once with `cbufferLoadLegacy.i32`. `vertex_index` is `SV_VertexID` plus word 0, `instance_index` `SV_InstanceID` plus word 1 (8 bytes); `num_workgroups` is words 0 to 2 of a compute shader's (12 bytes). `Entry.system` is `draw`, `dispatch` or `none`. Recalled from wgpu's D3D12 backend, for D7 to confirm on WARP and the Arc: `SV_VertexID` of an indexed draw is the index without `BaseVertexLocation`, so `drawIndexed` sets word 0 to the base vertex. An indirect dispatch needs the three words from the indirect buffer (D6 with D10's `ExecuteIndirect` signature).
- `Options.clamp_buffer_indices` clamps every dynamic index into a uniform or storage buffer with `UMin`: into a fixed array, matrix or vector by its last element, into a runtime-sized array by `arrayLength` less one. It is off: switching it on is the answer to D5 finding a device whose views do not bound reads, and the validator accepts every case both ways.
- `signature.zig` now lists `ISG1` and `OSG1` elements by register and column, those outside the register file last, with the name table in the elements' order, as DXC does. X2 wrote them in the module's order, which differed only when an element outside the register file came first: `interface/accept_all_builtins`' pixel shader (`sample_index` first), which X3 reached once its compute shader stopped being refused.
- `llvm.zig`, `decode.zig`, `text.zig` and `check.zig` gained named structs, vectors, `extractvalue` and the `readonly` attribute.
- The fixture `pixel_resources` (every class and kind, `b0, space8` among them) gives DXC's `PSV0` bindings, which `signature.zig` rebuilds byte for byte.
- Validation (`dxil_val_tests.zig`): 194 of the 197 accept cases and corpus files validate, with buffer indices clamped too (the others: one workgroup D3D12 refuses, two without IR), up from X2's 140; all 21 of wgz's shaders; the 8 cases X2 left to X3 emit, validate and have goldens. The validator found no emitter bug beyond the signature order above.

## B2 as built

- `d3d12/surface.zig`: the target of an HWND surface holds the window's DXGI swapchain (`IDXGISwapChain3`, flip-discard, the waitable, tearing where `CheckFeatureSupport` allows it, Alt+Enter off) and its back buffers. Each `hal.Swapchain` is one configuration: the RTVs of its buffers, its present mode. The DXGI swapchain lives while any configuration does. A configure on the same device releases the buffers and calls `ResizeBuffers` after the core idles the queue (`Device.swapchain_needs_idle`, which `surface.Swapchain.create` asks before every swapchain it makes: one the surface forgot for another device's may still be the window's); one on another device fails until the other device's configurations are gone. `Semaphore` is `void`.
- The waitable is waited on with the acquire's bound. A frame taken from it and never presented (its texture expired by a configure, or dropped) is still owed, so the next acquire does not wait for it again.
- Before textures (B4) the adapter's formats are the six surface formats, as render targets that blend (`native` is the view format, sRGB for the sRGB ones), and a surface offers `RenderAttachment` only. A view is an RTV in a CPU heap of 1,024 (`d3d12/texture.zig`, slots from `alloc.Ranges`).
- `d3d12/sync.zig`: a texture's barrier follows the tracker's change (a transition between the scopes' states, a UAV barrier in `UNORDERED_ACCESS` after a write); a scope with parts takes its write's state, the parts' subresource transitions coming with the ranges (B4, B7). Buffers are B3's ("B3 as built").
- `hal.builds`: a call the backend has not built (copies of a back buffer) is left out of its prong, as `makes` leaves out an object's.
- An HWND need not be aligned as the headers' `struct HWND__` is, so `d3d.hwndOf` reinterprets it rather than casting.
- `fake_d3d12.zig` adds windows, back buffers on `fake/gpu.zig` images, the RTV heap, the swapchain (what the window shows, the waitable's frames), and command lists that record and execute in order, checking each barrier's `StateBefore`, the state each command needs, a write state held alone, `ResizeBuffers` with the queue busy or a buffer referenced, and a released resource still in flight.
- `-Ddemo-d3d12` (dev only, until X4) builds `demo-win32` on the port with D3D12 beside Vulkan, asks for a D3D12 adapter and turns the debug layer on; `-- --warp` asks for WARP.
- Measured (2026-12-07): `demo-win32` clears and resizes on the Arc and on WARP with the debug layer silent; `d3d12/surface_tests.zig`'s system test presents, resizes with a texture held, and goes sRGB and mailbox on both. The waitable came back about 250 ms after each present on both D3D12 paths that day, so the demo drew 12 to 19 frames in 4 to 6 s (Vulkan 57 and wgpu-native's D3D12 38 in 6 s); a test that owns its window pumps its messages between acquires.

## B3 as built

- `d3d12/buffer.zig`: a buffer is a placed resource in an `ID3D12Heap` from `alloc.zig`, whose memory types are `DEFAULT`, `UPLOAD` and `READBACK` and whose categories are buffers, textures and render or depth textures (heap flags `ALLOW_ONLY_*`). Blocks are 32 MiB. A dedicated request (8 MiB or more) is a heap of its own size rather than a committed resource, so every buffer takes one path. A buffer is 256 bytes wide at least and a multiple of 256, a UAV when it has storage. Upload and readback buffers are mapped once for their life; that memory is coherent, so D3D12 has no `syncBuffer`.
- D3D12 returns a buffer of the GPU's own to `COMMON` once an `ExecuteCommandLists` finishes and promotes it from there on its first use, so the tracker's state (which spans submissions, and is null for a read held since the last write) cannot be the buffer's. `submit` executes one list per call, each list has an epoch, and a buffer keeps its state for the list it was last used in (`Buffer.step` over `sync.bufferStep`): a list that has not used it finds it in `COMMON`. `hal.Barriers.addBuffer` and `BufferScope.add` carry the use for that; Vulkan ignores it. Upload and readback buffers take no barrier.
- `clearBuffer` copies from a committed upload buffer of 1 MiB zeros made with the device, and takes `COPY_DEST` itself.
- The core's idle wait before a D3D12 swapchain, which B2 made only when the surface replaced one, is made before every one: a configuration the surface forgot when another device's was refused is still the window's (B3's surface test).
- `failDriver`: `CreateHeap` is `allocate_memory`, `CreatePlacedResource` and `CreateCommittedResource` are `create_object`.
- `fake_d3d12.zig` adds heaps on `fake/gpu.zig` memory (poisoned when a resource is placed), placed and committed buffers, `Map`, `CopyBufferRegion`, promotion from `COMMON` and the decay after each `ExecuteCommandLists`, a released heap with resources in it, and a buffer of another heap type that changes state.
- `copy_tests.zig` is texture copies (`writeTexture`, buffer to texture and back), so it moves to B4 with textures. `d3d12/buffer_tests.zig` moves bytes through mapping, `writeBuffer`, zero-fills, copy chains in one list and across lists, and buffers in shared and dedicated heaps, on the fake, the Arc and WARP with the debug layer silent.

## X4 as built

- `-Dgpu-backends` is a field of `Options` (`GpuBackends`: `vulkan`, `d3d12`, `vulkan,d3d12`), so `depArgs` forwards it. `Backends.resolve` gives `vulkan` when unset (Windows too, until D8 flips it), none for wgpu-native and the browser, and a configure error for D3D12 on a native target that is not Windows. `createPort` takes the set (`PortImports.backends`, replacing `d3d12_c`) and translates the headers of each backend and no other's; `createStandalonePort` (`port-unit`, the coverage leg, `port-unit-windows`) always takes both. `port_backends` has `vulkan` and `d3d12`; a Vulkan half in `hal.zig` is `if (has_vulkan) T else noreturn`, so a build without Vulkan never evaluates `T`.
- Payloads: `ShaderFormat` (and `shader_abi.Format`) is `wgsl`, `spirv`, `dxil` or `spirv_dxil`; `auto` gives a port the payloads of its backends, and `spirv` names Vulkan's (a port without Vulkan cannot be `spirv`). `wgsl_compile` writes each DXIL container beside `shaders.zig` and embeds it; `ShaderCode.dxil` is one `WgzDxilEntry` (container, size, `dxil.System`) per entry point in the reflection's order, and the reflection, from the SPIR-V emitter, serves both. `createShaderModule` chains SPIR-V, then `WgzShaderSourceDXIL` (`s_type_dxil`), then the reflection; the core accepts either payload, checks the DXIL count against the entry points, and refuses a module without its device's backend's payload (`shader.payloadLack`).
- A shader the DXIL emitter refuses (`WorkgroupTooLarge`, `LocationTooLarge`) fails a `dxil` set at build time. In `spirv_dxil` it keeps its SPIR-V and each entry point's container is `WgzDxilEntry.unavailable` (size 0), which the core counts as no DXIL (`shader.dxilUsable`), so only D3D12 refuses the module. The emitter refuses a module as a whole, so one such entry point takes the module's DXIL with it.
- `gpu.backends` is the comptime set; `gpu.default_backend` on the port is its first backend.
- D3D12 alone does not build yet: every object D3D12 does not make is a union with no value when Vulkan is absent, and Zig 0.17.1 crashes compiling `.?` on an optional of such a type, which the core does at some 40 places. So while `build.zig`'s `d3d12_alone_builds` is false, a `wgz` module with D3D12 alone gets a stand-in for the port whose compilation fails naming the reason, and its shader sets build (DXIL alone). A port-unit test (`hal.zig`) fails when the flag disagrees with what D3D12 makes, so the slice that completes D3D12 flips it.
- Tests: `tests/shader_consumer` for x86_64-windows-gnu through WSL interop with each value (`test-windows`): `vulkan` and `vulkan,d3d12` assert the payloads, `gpu.backends`, and that the binary holds the loader entry point of each backend (`vkGetInstanceProcAddr`, `D3D12CreateDevice`) and not the other's; `d3d12` asserts the payloads of a set alone (`payloads`) and the `wgz` module's compile error. `zig build test` checks the Linux configure error.

## B4 as built

- Formats (`d3d12/format.zig`): `native` is the format views read (the depth-stencil view's for a depth format); a depth texture is made typeless (`R16`, `R32`, `R24G8`, `R32G8X24_TYPELESS`), a colour one in its own format. Caps come from `CheckFeatureSupport(FORMAT_SUPPORT)` of the view format, a depth format's sampling from its shader format (`R32_FLOAT`, `R24_UNORM_X8_TYPELESS`, `X24_TYPELESS_G8_UINT`…), asked once when the adapter is described. `depth32float-stencil8` is reported where its format is offered.
- Textures (`d3d12/texture.zig`): placed resources sized by `GetResourceAllocationInfo`, every subresource starting in `COMMON`. A colour texture with `RENDER_ATTACHMENT` is a render target and a depth texture is always a depth target, both in the render-or-depth category, whose heaps are aligned on 4 MiB for multisampled textures; the others are in the textures' category. A view gets a render-target or depth-stencil view (RTV and DSV heaps of 1,024) when it is a 2D view of one mip and layer with `RENDER_ATTACHMENT`; shader views are B5's, written from the view's description.
- Zero-fill (`clearUsage`, `clearTexture`): a depth texture by `ClearDepthStencilView`, a render target by `ClearRenderTargetView`, each through a view written into a scratch slot the device keeps (the list reads it when the clear is recorded); any other by copies from the zeroed upload buffer, as many rows at a time as it holds.
- Copies (`d3d12/copy.zig`): per array layer or depth slice, the buffer's side is a footprint re-based on the 512-byte boundary below the data with a box, and two footprints when a row straddles; footprints name the plane's format (a stencil plane's `R8_TYPELESS`). `writeTexture` stages its rows 256 bytes apart (`hal.Device.stagingRowAlignment`; Vulkan's stays 1, tightly packed). Texture-to-texture copies go per layer and plane; a depth-stencil texture, which the core already copies whole, is copied with no box. Measured on the Arc and WARP with the debug layer on: buffer copies of a depth or stencil plane at an offset off the placement, with a box, are accepted, so they need no staging copy.
- Subresource ranges: the tracker's `Range` (`state.zig`) names the subresources a mixed scope's reads are on (`useScopeOn`, `TextureChange.reads_on`), given by a copy within one texture (its source). `d3d12/sync.zig`'s `textureBarriers` then moves each subresource from the state it was left in to the one wanted, one transition each, and the next scope gathers them the same way; a change with no range stays one barrier on every subresource. A pass that samples one mip and renders another (B7) gives its range the same way.
- `endPass` discards the one subresource an attachment view shows (`D3D12_DISCARD_REGION`).
- `fake_d3d12.zig` adds textures placed in heaps (sizes and the 4 MiB alignment from `GetResourceAllocationInfo`, the category checked), a state per subresource with subresource transitions, RTVs of every dimension, DSVs, `ClearDepthStencilView` per plane, `DiscardResource` of a subresource, `CopyTextureRegion` both ways and between textures (a footprint off the 512-byte placement or 256-byte pitch, past its buffer or with another format than the plane's is refused and counted; a depth or multisampled subresource only whole), and `FORMAT_SUPPORT` (an adapter's `missing_formats` fail).
- `d3d12/texture_tests.zig`: writes, unaligned footprints each way (inside a row, rows in, straddling), copies between textures and within one, zero-fill of every kind, depth and stencil planes, and clear passes on a layer, on the fake, the Arc and WARP with the debug layer silent; on the fake also heap placement, subresource transitions, refused footprints, release in flight, failures and faults, formats, views, and the failure sweeps of `texture_fault_tests.zig`'s kind (driver faults at every creation, host allocation at every point). `zig build acid-d3d12` (dev only, until D8) renders the core scene's copy tiles (`clear`, `buffer_to_texture`, `write_texture`) on D3D12: all three match the references on the Arc and on WARP. The debug layer's only message there is the warning that a render target was made with no optimized clear value.
- The core's `texture_tests.zig`, `copy_tests.zig` and `texture_fault_tests.zig` stay Vulkan's (`not_yet_split`); their D3D12 counterparts are the scenarios above.

## B5 as built

- `d3d12/binding.zig`: a bind group layout is the sizes of its two tables (D3D12 has no object for it). A pipeline layout is a root signature 1.1, serialized with `D3D12SerializeVersionedRootSignature` (a new entry point of `d3d.Entry`) and made with `CreateRootSignature` (`failDriver`'s `create_object`): per group a view table and a sampler table, each left out when empty, one range of one descriptor per binding at its register and the group's space, views data-volatile; then three root constants at `b0, space8`; the input-assembler flag set. The root signature is per layout only, so its visibility is `ALL`.
- Heaps: one shader-visible view heap of 1,000,000 descriptors and one sampler heap of 2,048 per device, bound by `SetDescriptorHeaps` when a list starts recording. A group takes a range of the view heap, written once (`CreateConstantBufferView` rounded up to 256 bytes; raw `R32_TYPELESS` SRVs and UAVs; texture SRVs of every dimension, a depth plane read as its colour format and a stencil plane as `X24_TYPELESS_G8_UINT` or `X32_TYPELESS_G8X24_UINT` with its value moved to the first component; storage-texture UAVs of one mip), and frees it when it is destroyed. A full heap is `PoolFull`, reported as out of memory.
- Samplers: a sampler is an id into the device's `SamplerCache`, which keeps each `D3D12_SAMPLER_DESC` once under a mutex of its own (samplers are made with no core lock); a group's sampler table is a range found by its tuple of ids among the device's `SamplerTables`, shared and counted, written from the cache when new and freed with its last group. The scratch `bindGroupScratch` allocates is a new table and its key, used when no table of the tuple exists.
- `bindGroup` sets each table the layout has with `SetComputeRootDescriptorTable` or `SetGraphicsRootDescriptorTable`; the pipelines that set the root signature are B6's and B7's.
- Not built, because the core refuses what would use them: the dynamic-offset ring (`layout.zig` refuses `hasDynamicOffset`), the 16 root constants of immediates (the core has no immediates yet) and binding arrays (refused too). Each lands with the core slice that accepts them, as the design above has it.
- Out of bounds, measured (`d3d12/binding_tests.zig`, a compute shader from `d3d12/fixtures/oob.hlsl` built with the pinned DXC, which reads with the same `cbufferLoadLegacy` and `bufferLoad` the emitter writes): a read 384 bytes past a 256-byte CBV, and past 64-byte raw SRV and UAV views of buffers whose bytes there are not zero, gives zero on the Arc and on WARP. So the views bound the reads, and `Options.clamp_buffer_indices` stays off for D3D12.
- `fake_d3d12.zig` adds the serializer and its blobs (version 1.1, tables of one heap with ranges, no data flag on samplers, no root descriptors or static samplers, at most 64 words, each register once), root signatures, shader-visible heaps (lazily zeroed descriptors with a write count each), CBV, SRV, UAV and sampler descriptors checked against their resource, `GetGPUVirtualAddress`, and the list's heaps and root signatures. A table set from a heap not bound is refused and counted (`unbound_tables`); a table whose descriptors were written again between being set and executing (a freed range reused) is a violation when it executes (`stale_tables`), as is one naming a released resource.
- `d3d12/binding_tests.zig`: layouts and groups of every kind of binding on the fake, the Arc and WARP with the debug layer silent; on the fake also shared sampler descriptions and tables, ranges given back, a full sampler heap, the descriptor violations, root-signature failures and faults, and host-allocation and driver-fault sweeps over the binding paths.

## Owner ruling (2026-12-06)

A default Windows build carries both backends from D8 on. `-Dgpu-backends` picks the set at build time (`vulkan`, `d3d12` or `vulkan,d3d12`), and `backend_type` pins one at run time.

