# Native feature tiers

Ruled 2026-12-06: wgz may expose GPU features beyond WebGPU, per target. This is how `gpu.Feature` carries them, how a consumer queries and degrades, how one shader set serves the browser and the port, and how the port lowers each feature to Vulkan 1.3. The port is the only implementation of the native tier (`zig-webgpu-port.md`).

## Tiers

| Tier | What | Browser | Port | wgpu-native build |
|---|---|---|---|---|
| core | WebGPU without features | always | always | always |
| web | a WebGPU optional feature (`WGPUFeatureName`), or a WGSL language feature with its API | when the browser reports it | when the device has it and its slice has landed | when wgpu-native reports the same name |
| native | no WebGPU counterpart | never | when the device has it and its slice has landed | never |

- `gpu.Feature` keeps `webgpu.h`'s values for the features that have a `WGPUFeatureName`. Everything else is numbered from `0x7A47_1000` (the range `WgzShaderReflection`'s `sType` already uses), and the whole enum is `shader_abi.Feature` (`src/port/shader_abi.zig`), so the build tools, the port and `gpu.zig` share one list. wgpu.h's `WGPUNativeFeature` numbers are not used: the semantics are wgz's, and wgpu-native never receives one.
- `Feature.tier()` is `.web` or `.native`. `Feature.possible()` is comptime: false for a native feature unless `gpu.impl == .port`, and for every wgz-range feature on wgpu-native.
- A wgz-range value is answered by whatever implements `webgpu.h` in the build: the port, or the JS shim for a web-tier one (a table from the value to a test such as `navigator.gpu.wgslLanguageFeatures.has(…)`). `gpu.zig` answers false for it on wgpu-native without calling in, and `requestDevice` fails on one required there.
- A feature moves from native to web when WebGPU ships it. Its value and its API stay, so consumers do not change.

## Query and degrade

- A consumer lists what it can use in `DeviceOptions.optional_features` and branches on `Device.hasFeature` where it builds its pipelines. `required_features` is for a consumer with no fallback, which then has no web build.
- `hasFeature` is `inline` and returns comptime false when `!f.possible()`, so in a wasm or wgpu-native build the native branch, and the shader variant it names, are never analysed.
- Every method that needs a feature compiles on every target. Called without the feature on the device it is a validation error where the build validates, and in every build it stops before the driver: the feature check joins object state and bounds as validation that `-Dport-validation=false` keeps, since Vulkan with a disabled feature is undefined behaviour.
- `Adapter.features()` and `Device.features()` return a `gpu.FeatureSet` (a bit set over the named features) for logs and diagnostics.
- Sizes are fixed where they can be, so a feature bit is the whole answer: 64 bytes of immediates, the WebGPU default for `maxImmediateSize`. Where they cannot (binding array length, draws per multi-draw), `Device.nativeLimits()` returns them, each with a documented floor the feature guarantees.

## Shaders

One shader set per consumer, as now. The browser must accept every module a web build can reach, and the build proves it.

- Variants are separate `pub` declarations of the shader set, composed at comptime from shared fragments. Zig is the preprocessor; WGSL gets no conditional syntax.
- A module states what it needs in WGSL directives, which the front end learns to read (it has none today):
  - `enable <extension>;` for the spec's extensions (`f16`, `dual_source_blending`, `clip_distances`, `subgroups`, `primitive_index`);
  - `requires <language_feature>;` for the spec's language features (`immediate_address_space`);
  - `enable wgz_<name>;` for a native-tier construct.
  A gated construct without its directive is an error at the construct, as in Tint. A native construct is spelled as the WGSL spec or a WebGPU proposal spells it where one exists, else as naga does (naga stays the oracle tool; the oracle drops the `wgz_` directive before asking it).
- The front end computes each module's `requires: FeatureSet`. It goes into the reflection (ABI version 3) and into the generated `ShaderCode`.
- The front end runs in every shader format. In `spirv` it emits; in `wgsl` (wasm and wgpu-native) it checks and the text passes through untouched. So a shader the browser would refuse fails the build for the web target too, with the same diagnostic, and a `wgsl` build now compiles the front end as a host tool.
- A module whose `requires` holds a feature the build cannot have is generated as `ShaderCode.unavailable`, with no payload: native variants cost a web binary nothing and their text never reaches a browser.
- `createShaderModule` returns `error.MissingFeature` when `requires` is not within the device's features, before the driver or the browser sees the module. `enable f16;` on a device without `shader_f16` therefore fails the same way on every target.
- Pipeline creation on the port checks the same set again, with the layout and stage rules it already has.

## Entry points

- A feature whose functions are in `webgpu.h` (immediates, compute-pass `timestampWrites`, indirect draws, occlusion queries) uses them: they join the import list, the port and the JS shim implement them, and `web-coverage` checks the shim.
- A native feature's functions are Zig, in `src/port/ext.zig`, called by `gpu.zig` through the `wgz_port` import. wgz and the port are one compilation, so there is no C ABI, header or export to keep.

## Testing

wgpu-native cannot render a native feature, so the second opinion comes from the feature's own fallback.

- Equivalence tiles: an acid scene `native` has one tile per feature. The tile is rendered through the web-tier path, compared to a reference wgpu-native rendered on lavapipe as every acid tile is, and rendered again with the feature; the two renders must be equal at tolerance 0/0 on the same device. A feature whose output cannot be bitwise equal states its tolerance and reason.
- The fake driver models each new Vulkan call. A call that needs a feature the device was not created with is a violation, which is what tests the kept check above.
- spirv-val validates the emitter's output with the new capabilities; goldens cover each new construct; cases in `src/port/wgsl/cases` cover each directive and each gated construct, accepted with and rejected without.
- Presence table: a test names, for lavapipe and for the Arc 140T on Vulkan, and for the Arc and WARP on D3D12, the features each must report, so a tile that skips itself because the feature is missing is a failure there, not a silent pass. The table is `presence` in `src/gpu_tests.zig`; a slice that lands a feature adds it to the rows of the devices below that have it.

### Presence, measured

Measured 2026-12-06 for N1: lavapipe (Mesa 25.0.7, LLVM 19.1.7) and the Arc 140T (driver 101.8974, Vulkan 1.4.356).

The port reports `timestamp_query`, `depth32_float_stencil8`, `float32_filterable`, `float32_blendable` and `bgra8_unorm_storage` on both, `timestamp_query_inside_passes` since N3, `rg11b10_ufloat_renderable` since N4, `immediates` since N5 and `indirect_first_instance` since N6; the Arc also `texture_formats_tier1` and `tier2`. On D3D12 (measured 2026-12-07, B10), the Arc and WARP each report `timestamp_query`, `timestamp_query_inside_passes`, `depth32_float_stencil8`, `rg11b10_ufloat_renderable`, `texture_formats_tier1`, `tier2`, since N5 `immediates` and since N6 `indirect_first_instance`; `float32_filterable`, `float32_blendable` and `bgra8_unorm_storage` are not reported there yet (`d3d12-backend.md`, "B10 as built"). That is the table today.

What each device's Vulkan offers for the features still to land:

| Feature | Vulkan | lavapipe | Arc |
|---|---|---|---|
| `immediates` | `maxPushConstantsSize` ≥ 64 | 256 | 256 |
| `timestamp_query_inside_passes` | `timestampComputeAndGraphics` | yes | yes |
| `multi_draw_indirect` | `multiDrawIndirect`, `maxDrawIndirectCount` | yes, 2³²−1 | yes, 2³²−1 |
| `multi_draw_indirect_count` | `drawIndirectCount` | yes | yes |
| `binding_arrays` | `shaderSampledImageArrayNonUniformIndexing`, `descriptorBindingPartiallyBound`, `runtimeDescriptorArray` | yes | yes |
| `texture_formats_tier1`, `tier2` | `shaderStorageImageExtendedFormats` and the format table; the renderable formats blend | no: no snorm format blends | yes |
| `depth_clip_control` | `depthClamp`, `VK_EXT_depth_clip_enable` | yes | yes |
| `clip_distances` | `shaderClipDistance` | yes | yes |
| `dual_source_blending` | `dualSrcBlend` | yes | yes |
| `shader_f16` | `shaderFloat16`, `storageInputOutput16`, `uniformAndStorageBuffer16BitAccess` | no: `storageInputOutput16` is false | yes |
| `subgroups` | `subgroupSupportedStages` with fragment and compute, the operations WGSL names | size 8; fragment, compute, task, mesh; every operation through quad | size 32; every stage; every operation through quad |
| `shader_int64` | `shaderInt64` | yes | yes |
| `shader_int64_atomics` | `shaderBufferInt64Atomics` | yes | yes |
| mesh shaders | `VK_EXT_mesh_shader` | yes | yes |
| ray queries | `VK_KHR_acceleration_structure`, `VK_KHR_ray_query` | yes | yes |

`shader_f16` and the texture format tiers are lavapipe's gaps.
- A web-tier feature also runs on wgpu-native and in `web-smoke` wherever those report it.

## Features

Consumer pull is what guitar-tutor and A2 do today.

| Feature | Tier | Consumer pull | WGSL | Vulkan |
|---|---|---|---|---|
| compute-pass `timestamp_writes` (under `timestamp_query`) | web | mapper's viewshed compute is untimed | none | `vkCmdWriteTimestamp2` before the first and after the last dispatch |
| `timestamp_query_inside_passes` | native | mapper splits its frame into one render pass per timing slot to time layers, which changes the frame it measures | none | `vkCmdWriteTimestamp2` inside dynamic rendering; the pass's queries are reset before `vkCmdBeginRendering`, which deferred recording already knows |
| `texture_formats_tier1`, `tier2` | web | viewshed writes `array<u32>` and copies to an `r8unorm` texture; wgz's r8 storage test never runs | none new (`texture_storage_2d<r8unorm, write>` exists) | format features of every format in the tier; `shaderStorageImageExtendedFormats` |
| `immediates` | web (language feature `immediate_address_space`) | per-tile and per-layer constants now go through instance buffers or uniform writes | `var<immediate> x: T;`, one per entry point | a 64-byte push-constant range for all stages in the pipeline layout; `vkCmdPushConstants`; SPIR-V `PushConstant` block |
| indirect draws and dispatch, `indirect_first_instance` | core, web | none; multi-draw needs them | none | `vkCmdDrawIndirect`, `vkCmdDrawIndexedIndirect`, `vkCmdDispatchIndirect`; `drawIndirectFirstInstance` |
| `multi_draw_indirect`, `multi_draw_indirect_count` | native | with binding arrays, mapper's tile loop becomes one draw | none | `multiDrawIndirect`; `drawIndirectCount` and `vkCmdDrawIndexedIndirectCount` |
| `binding_arrays` | native | mapper keeps one texture and bind group per tile and rebinds per draw | `binding_array<texture_2d<f32>, N>`, indexed by a non-uniform value | descriptor indexing: `shaderSampledImageArrayNonUniformIndexing`, `descriptorBindingPartiallyBound`, `runtimeDescriptorArray`; SPIR-V `NonUniform` |
| pipeline cache | native, no feature bit | 11 pipelines in mapper and 5 in guitar-tutor are built at start | none | `VkPipelineCache` seeded from and saved to consumer-held bytes |
| occlusion queries | core | none | none | `OCCLUSION` query pool, `vkCmdBeginQuery` with the pass's set |
| `depth_clip_control`, `clip_distances`, `dual_source_blending` | web | none | `enable clip_distances;`, `enable dual_source_blending;` and `@blend_src` | `depthClamp` with `VK_EXT_depth_clip_enable`; `shaderClipDistance`; `dualSrcBlend` |
| `shader_f16` | web | none | `enable f16;`, `f16`, the `h` suffix | `shaderFloat16`, `storageInputOutput16`, `uniformAndStorageBuffer16BitAccess` |
| `subgroups` | web | none | `enable subgroups;` and its built-ins | Vulkan 1.1 subgroup operations and the stages `subgroupSupportedStages` lists |
| `shader_int64`, 64-bit atomics | native | none | `i64`, `u64`, `atomic<i64>`; the front end has no atomics at all yet | `shaderInt64`, `shaderBufferInt64Atomics` |
| mesh shaders | native | none | no WGSL syntax in the spec | `VK_EXT_mesh_shader` |
| ray queries | native | none: viewshed marches a height field, which a BVH does not beat | no WGSL syntax in the spec | `VK_KHR_acceleration_structure`, `VK_KHR_ray_query` |

Storage formats beyond the two tiers get no feature of their own: the tiers are what a browser can match.

Phones need no tier of their own: a device reports what it has (`android.md`, "Mobile and the feature tiers").

## Slices

Each slice is done under the gate of `vulkan-backend.md` ("Slices"), tests first. Order is consumer pull, then what later slices stand on.

1. **N1, tiers and query.** Depends on nothing.
   - `Feature` gains every `WGPUFeatureName` wgz lacks and the wgz range; `tier`, `possible`, `FeatureSet`, `features()`, the inline `hasFeature`; the port and the shim accept wgz-range values; `src/port/ext.zig` exists with the kept feature check.
   - Tests: `hasFeature` of a native feature is false on a wgpu-native build without a C call (fault counter); `wasm_check.zig` compiles a branch guarded by `hasFeature(.binding_arrays)` that names a shader declaration absent from the web build; `requestDevice` drops an optional native feature the adapter lacks and fails on a required one; the fake driver counts a violation for an `ext` call on a device made without its feature, in a build with `-Dport-validation=false` too; the presence table for lavapipe and the Arc, measured and recorded here.
2. **N2, shader requirements.** Depends on N1.
   - `enable` and `requires` directives in the front end, `requires` in the IR and reflection ABI 3, `ShaderCode.unavailable`, `error.MissingFeature`, the front end as a check step in `wgsl` builds.
   - Tests: cases for an unknown extension, a directive after a declaration, a gated construct without its directive; `tests/shader_consumer` gets a set with a web-tier and a native-tier variant, built for the port, for wgpu-native and for wasm, asserting the payload each gets; a `bad-set` shader with a type error fails a wasm build with the port build's diagnostic; `createShaderModule` on an `unavailable` code and on a device missing the feature returns `error.MissingFeature` with no driver call (fault counter).
   - As built: directives are read right after parsing, with Tint's messages for an unknown name (`expected extension`, `feature 'x' is not supported`). The gated constructs are the `f16` types and literals, the subgroup and quad functions, the extension built-ins and `@blend_src`; once enabled each is `unsupported` until its slice. The front end names device features with its own `directives.Need` (it builds without webgpu.h); `shader_abi_tests.zig` pins each name to a `Feature`. Cases with a `wgz_` extension carry `naga:` and `tint:` overrides; dropping the directive before asking the oracles waits for the first native construct (N8).
3. **N3, timestamps where the work is.** Depends on N1.
   - `ComputePassDescriptor.timestamp_writes` (port, shim, wgpu-native); `writeTimestamp(query_set, index)` on render and compute passes under `timestamp_query_inside_passes`; `GpuTimer.scope` times a span inside a pass with it and falls back to pass intervals without.
   - Tests: a compute pass's interval is nonzero and at most the frame's on lavapipe, the Arc and in `web-smoke`; two scopes inside one render pass give two intervals whose sum is at most the pass's; a pass with scopes submits one `vkCmdBeginRendering` (fake `pass_log`); the fake rejects a reset inside the pass; `GpuTimer` on a device without the feature returns the same intervals as today.
   - A2 then drops its per-slot pass split.
   - As built: `beginComputePass` takes a `ComputePassDescriptor` (label, `timestamp_writes`). `writeTimestamp` on a pass calls `ext.zig` on the port and records nothing in a build that cannot have the feature. A pass writes each query once; the port resets every query a pass writes, its own and those inside it, in merged runs before the pass. `timestamp_query_inside_passes` comes with `timestamp_query`, except on Android (`android.md`). `GpuTimer.scope` is null without the feature, and `insidePasses()` tells a consumer to split passes instead. The compute check is `timing_check.zig`, run by the native tests and the web demo, whose `timing compute: OK` web-smoke requires.
4. **N4, texture format tiers.** Depends on N1.
   - The port reports `texture_formats_tier1` and `tier2` from the format table; the table gains the tier formats.
   - Tests: wgz's `compute: write an r8unorm storage texture` runs on lavapipe and the Arc instead of skipping; a read-write `rgba8unorm` storage binding is refused without tier2 and accepted with it; an equivalence tile (r8 written by compute against r8 uploaded).
   - As built: the table has every format either tier names (the 16-bit normalised ones exist only with tier1; `r8snorm`, `rg8snorm` and `rgba8snorm` render with it, `rg11b10ufloat` with `rg11b10_ufloat_renderable`). Tier1 needs `shaderStorageImageExtendedFormats`, `rg11b10ufloat` rendering, a storage image of every tier1 storage format, and a blending color attachment of every format the tier makes renderable, as Dawn asks; tier2 needs a storage image of every read-write format. Asking for tier2 gives tier1 and tier1 gives `rg11b10_ufloat_renderable` (WebGPU's feature dependencies). Lavapipe blends no snorm format, so it has neither tier, here or in Dawn: the r8unorm test and the equivalence check run on the Arc and skip on lavapipe, where the tile draws its fallback. The tile is `native/r8_storage`; the acid targets ask for `acid.optional_features`, and `acid: the native scene draws the same pixels with its features and without` renders it both ways on one device. A storage texture may name a 16-bit normalised format only in a module that says `requires texture_formats_tier1;`, which then needs the device feature (Tint takes those formats without the directive; the front end's message is in the style of Tint's language-feature ones); SPIR-V declares them under `StorageImageExtendedFormats`, DXIL as float UAVs. `compute: write an r16unorm storage texture …` runs where the device has the tier.
5. **N5, immediates.** Depends on N2.
   - `var<immediate>` in the front end and emitter; `PipelineLayoutDescriptor.immediate_size`; `setImmediates(offset, bytes)` on render and compute passes; the shim maps it when the browser has the language feature.
   - Tests: cases (two immediates in one entry point, an immediate larger than 64 bytes, a use without `requires`); spirv-val; `setImmediates` out of range or without a layout size is a validation error; the fake checks stage flags and range of each `vkCmdPushConstants`; equivalence tile (a colour per draw from immediates against a uniform buffer per draw).
   - As built: an `immediate` variable needs `requires immediate_address_space;` (Tint's message for the language feature not being allowed), is read-only, host-shareable, holds no array, takes no initializer or binding, and is at most 64 bytes (wgz's message; Tint leaves the size to the API); an entry point uses one at most (Tint's message). It is uniform for the uniformity analysis. SPIR-V: a `PushConstant` block in the storage layout. DXIL: a CBV at `b1, space8`. The reflection (ABI 4) gives each entry point its immediate size (rounded to 4) and the 4-byte slots WGSL's `AccessibleSlots` names. A layout's `immediate_size` needs the feature, a multiple of 4 up to 64; an auto layout takes the largest of its entry points'; a pipeline whose entry point reads more than its layout's is refused (kept in every build). `setImmediates` needs the feature and a 4-byte aligned range inside 64 bytes (kept); a draw or dispatch needs every slot its pipeline reads set in the pass (validation). The port keeps the pass's 64 bytes and sets the layout's first `immediate_size` of them before a draw or dispatch when they changed or the layout did, since WebGPU's immediates outlive `setPipeline` and need not wait for one: on Vulkan one push constant range of the layout's size for vertex, fragment and compute and `vkCmdPushConstants` with the same stages; on D3D12 16 root constants after the system constants, set with `Set*Root32BitConstants`. The port reports `immediates` on Vulkan where `maxPushConstantsSize` is at least 64 and on every D3D12 device. `maxImmediateSize` stays 0 in the limits: the feature is the answer. The shim reports it from `navigator.gpu.wgslLanguageFeatures.has('immediate_address_space')`, maps `immediateSize` and `setImmediates`; wgpu-native never has it, and `setImmediates` compiles to nothing there. The tile is `native/immediates`.
6. **N6, indirect draws.** Depends on N1.
   - `drawIndirect`, `drawIndexedIndirect`, `dispatchWorkgroupsIndirect` in `gpu.zig`, port and shim; `indirect_first_instance`.
   - Tests: the usage and bounds rules of each call; a nonzero first instance without the feature is refused; state tracking treats the indirect buffer as a read in the pass's scope (fake hazard model); equivalence tile against direct draws.
   - On D3D12 (left to this slice by B6, whose core had no indirect dispatch): a shader that reads `num_workgroups` takes the dispatch's size from root constants (`dxil.System.dispatch`, `b0, space8`), which a direct dispatch sets with `SetComputeRoot32BitConstants` (`d3d12/commands.zig`, `dispatch`). An indirect one cannot, so `dispatchWorkgroupsIndirect` is `ExecuteIndirect` with a command signature of two arguments, a `CONSTANT` argument for the system constants' root parameter (the pipeline's `dispatch_constants`; the signature is per root signature) and then `DISPATCH`, each record 12 bytes of constants and 12 of dispatch. The caller's buffer holds only the second, so a compute pre-pass copies each record's three words twice into a buffer of the device's, which the signature reads, as `indirect_first_instance`'s pre-pass does for draws (d3d12-backend.md, "Native features on D3D12"). A pipeline whose shader does not read `num_workgroups` takes the plain dispatch signature on the caller's buffer.
   - As built: the three calls in `gpu.zig`, the port and the shim (`indirect-first-instance` is the browser's own feature). The encoder checks the buffer as WebGPU does: the `INDIRECT` usage and the device are validation's; its state, a 4-byte offset and the record inside the buffer are kept in every build, since the driver reads there. It checks the pass's state as a draw's or a dispatch's, with every vertex buffer the pipeline reads set (the ranges the GPU's to keep to), and a binding of the call that writes the indirect buffer is a usage conflict. What WebGPU says of the arguments is the GPU's to check, which one pre-pass does for both backends (`src/port/indirect.zig`; its shader `src/port/indirect_prepass.wgsl`, built into the port as `port_shaders` and in the WGSL corpus): each call's record is copied into a scratch buffer of the device's and rewritten there by a compute dispatch, the job in its immediates, and the call reads the rewritten record. A draw with a nonzero first instance on a device without `indirect_first_instance` gets no instances, WebGPU's no-op. An indexed draw whose indices run past the bound range gets none either: WebGPU says nothing of it for an indirect draw and Vulkan without `robustBufferAccess2` leaves it undefined, so the port skips it as Dawn does. A dispatch with a count above `maxComputeWorkgroupsPerDimension` dispatches nothing, WebGPU's rule (beyond Vulkan's `maxComputeWorkGroupCount` is undefined). The pre-pass also leads each record with the system constants a D3D12 pipeline reads, so on D3D12 a pipeline that reads none still takes the pre-pass for an indexed draw or a dispatch (the checks), not the plain signature on the caller's buffer as planned above. Only a plain draw on a device with `indirect_first_instance` and a pipeline that wants no constants reads the caller's buffer. A render pass's jobs run before it begins, as one batch from the scratch's start; an indirect dispatch's job runs just before it, after which the pass's pipeline, groups and immediates are set again. Each job's dispatch waits for the one before, all writing the scratch's one binding (a barrier per job; one dispatch for a batch would need its jobs in memory the CPU writes). The scratch grows by doubling from 4 KiB to the largest batch submitted, the smaller one freed once the submissions before are done. The indirect read joins the pass's or the dispatch's scope: the caller's buffer for a plain draw, the scratch otherwise. Vulkan: `vkCmdDrawIndirect`, `vkCmdDrawIndexedIndirect`, `vkCmdDispatchIndirect`; `indirect_first_instance` is reported where `drawIndirectFirstInstance` is, and the device enables that only when asked for the feature (`hal.Device.open` now takes the features asked for), so a call that reached the driver without it would be the driver's error; an indirect buffer is also `TRANSFER_SRC`, for the copy. D3D12: `d3d12-backend.md`, "N6 as built". `fake_vk.zig` reads each record as the GPU would and counts as violations a nonzero first instance without `drawIndirectFirstInstance`, a dispatch beyond `maxComputeWorkGroupCount` and more than one record without `multiDrawIndirect`; its hazard model has the read at `DRAW_INDIRECT`. A fake runs no shader, so a buffer a dispatch may have written is marked unknown and an indirect call reading it runs nothing (`gpu.Buf.shader_written`). Tests: the encoder's rules, the scope's read, the pre-pass's jobs and the scratch's growth on the fake (`vulkan/indirect_tests.zig`); on lavapipe, the Arc and WARP, indirect draws equal to the same direct draws, a refused first instance, indexed records past the indices, arguments a dispatch wrote, and dispatches reading their counts with one over the limit (`gpu_tests.zig`); the D3D12 scenarios below. The tile is `native/indirect`: four quads chosen by instance, drawn with `drawIndirect` and `drawIndexedIndirect` from one buffer (two of the records start at a nonzero instance) under `indirect_first_instance`, and with the same direct draws without.
7. **N7, multi-draw.** Depends on N6.
   - `multiDrawIndirect`, `multiDrawIndexedIndirect` and the `Count` forms, in `ext.zig`.
   - Tests: bounds of `offset + count * stride` and of the count buffer; `nativeLimits().max_multi_draw_count` is enforced; equivalence tile (N draws in one call against N direct draws).
8. **N8, binding arrays.** Depends on N2.
   - `binding_array` of sampled textures and of samplers in the front end, emitter and reflection; `BindGroupLayoutEntry.count`; array entries in a bind group; partially bound arrays; every element in the pass's usage scope and zero-init.
   - Tests: cases and goldens; a layout count the shader's `N` does not match is refused; an index past the bound part reads zero (robustness) rather than faulting, on lavapipe and the Arc; the fake checks each element's layout as it does a single view's; equivalence tile (16 textures in one array and one draw against 16 bind groups).
9. **N9, pipeline cache.** Depends on nothing.
   - First a measurement on the Arc and lavapipe: the time of mapper's and guitar-tutor's pipeline creation, cold and with a warm driver cache. Below 20 ms cold in total, the slice ends there with the numbers recorded.
   - Otherwise `DeviceOptions.pipeline_cache` (bytes in) and `Device.pipelineCacheData` (bytes out), both no-ops off the port.
   - Tests: data from one device seeds another and the fake sees every pipeline created with the cache; corrupt and foreign-device bytes are ignored without an error; a fault at cache creation leaves a working device.
10. **N10, occlusion queries.** Depends on nothing. `beginOcclusionQuery`/`endOcclusionQuery` and `occlusion_query_set` in `gpu.zig`, port and shim. Tests: a covered draw resolves to zero and an uncovered one to nonzero on every target; nesting and a missing set are refused.
11. **N11, small web features.** Depends on N2. `depth_clip_control`, `clip_distances`, `dual_source_blending`, one test tile each against wgpu-native's reference.
12. **N12, `shader_f16`.** Depends on N2.
13. **N13, `subgroups`.** Depends on N2.
14. **N14, WGSL atomics, then `shader_int64` and 64-bit atomics.** Depends on N2.
15. **N15, mesh shaders** and **N16, ray queries.** Each starts as a design of its own (shader syntax, API, test device), written when a consumer wants it.
