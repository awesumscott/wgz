# Ray queries (N16)

The native-tier feature `ray_query`: acceleration structures built on the GPU and traced inline from any shader stage, on the port's Vulkan and D3D12 backends (`native-features.md`). No ray tracing pipelines. No consumer uses it ("Consumers", below); the slices wait for one, and nothing else in the tier depends on them.

## Facts

Measured 2026-12-08:

| | lavapipe (Mesa 25.0.7) | Arc 140T, Vulkan (101.8974) | Arc 140T, D3D12 (32.0.101.8974) | WARP (10.0.26100.9818) |
|---|---|---|---|---|
| presence | `VK_KHR_acceleration_structure` 13, `VK_KHR_ray_query` 1, `VK_KHR_deferred_host_operations` 4; `accelerationStructure`, `rayQuery`, `bufferDeviceAddress` | the same | `RaytracingTier` 1.1, shader model 6.8, `ID3D12Device5` | the same |
| geometries, instances, primitives | 2²⁴−1 each | 2²⁴−1, 2²⁴−1, 2²⁹−1 | 2²⁴, 2²⁴, 2²⁹ (fixed) | the same |
| acceleration structures per stage, per set | 1,000,000 | 16, 16 | no limit | no limit |
| scratch alignment | 8 | 128 | | |
| `accelerationStructureHostCommands` | no | no | | |
| a one-triangle BLAS: result, scratch | not asked | not asked | 384 B, 320 B | 100 B, 120 B |

Vulkan's rows are a probe of `vkGetPhysicalDeviceFeatures2` and `Properties2` on lavapipe and `vulkaninfo` on the Arc; D3D12's are `CheckFeatureSupport` (`OPTIONS5`, `SHADER_MODEL`) and `GetRaytracingAccelerationStructurePrebuildInfo` on both adapters. Lavapipe's 2²⁴−1 primitives are below Vulkan's required 2²⁹−1.

Looked up:

- WGSL has no ray query syntax, gpuweb has no proposal for one (`proposals/` at 2026-12-08), and neither Tint (`wgsl.def`) nor Dawn (`dawn.json`) has acceleration structures.
- naga at wgpu v29.0.1 has `enable wgpu_ray_query;`: the types `acceleration_structure` and `ray_query`, the predeclared `RayDesc` and `RayIntersection`, the `RAY_FLAG_*` and `RAY_QUERY_INTERSECTION_*` constants, and `rayQueryInitialize`, `rayQueryProceed`, `rayQueryTerminate`, `rayQueryConfirmIntersection`, `rayQueryGenerateIntersection`, `rayQueryGetCommittedIntersection` and `rayQueryGetCandidateIntersection` (`docs/api-specs/ray_tracing.md`). It lowers them to `SPV_KHR_ray_query` and to HLSL's `RayQuery`. v31.0.1 keeps the syntax, defines what an invalid `RayDesc` or an uninitialised query does (the call is discarded), and adds ray tracing pipelines.
- wgpu's API: `create_blas` and `create_tlas` with sizes given at creation, `CommandEncoder::build_acceleration_structures`, a TLAS in a bind group, a `BLAS_INPUT` buffer usage, and the rule that a TLAS is usable once built with every one of its BLASes built in the same or an earlier call.
- wgpu-native v29.0.1.1 has `WGPUNativeFeature_RayQuery` and no function that makes or builds an acceleration structure, so its naga can judge the syntax and it cannot render a ray query.
- Both APIs leave undefined: a ray whose origin, direction or range holds a NaN or whose range is negative or reversed; a vertex with a NaN in a component other than the first (a NaN x makes the triangle inactive); more geometries, primitives or instances than the sizes above (DirectX raytracing spec; Vulkan's valid usage). naga's doc adds proceeding with a query never initialised and reading a committed or candidate hit in the wrong state. Neither spec says what an index past the vertices reads, so the port takes it as undefined.
- Both require a watertight ray-triangle test.
- Both call a triangle front-facing when its vertices appear clockwise from the ray's origin in a left-handed object space, and both take a 64-byte instance record of the same layout: a 3x4 row-major transform, 24 bits of custom data and an 8-bit mask, 24 bits of hit-group offset and 8 of flags, the BLAS's address.
- Vulkan requires 16 acceleration structures per stage and per set, 2²⁴−1 geometries and instances, and a scratch alignment of at most 256. Building reads its inputs by device address, so their memory is allocated with `VK_MEMORY_ALLOCATE_DEVICE_ADDRESS_BIT`.
- D3D12 keeps an acceleration structure in `RAYTRACING_ACCELERATION_STRUCTURE` for its life and orders a build before a use with a UAV barrier; build inputs are in `NON_PIXEL_SHADER_RESOURCE`.

Unverified, measured by the slice named:

- That wgpu-native's device on lavapipe takes `WGPUNativeFeature_RayQuery`, which the oracle needs (N16a).
- That lavapipe and WARP trace correctly enough for a bitwise tile (N16d, N16f).
- What DXC's validator wants of the shader flags and the query's handle (N16e).

## Consumers

- Mapper's viewshed (`src/analysis/viewshed.zig`, `viewshed_gpu.zig`, the shader `viewshed_compute`) is a radial sweep: one thread per bearing walks outward, samples the height mosaic bilinearly and keeps the largest slope seen, so each of `rays × steps` cells costs one sample and one comparison. A ray query would not help it:
  - it answers one sight line, so the same result is `rays × steps` traversals instead of `rays` walks;
  - the terrain is a mosaic of up to 4096² texels rebuilt as the arc or the observer moves, which as triangles is up to 33 million per build, more work than the sweep it would replace;
  - the sweep bends the ground by distance from the observer (curvature and refraction), so the geometry is not one mesh for all observers;
  - the result is checked against a CPU reference (`determinism.zig`), and a driver's ray-triangle test is not bit-reproducible across devices.
- Mapper's line of sight (`los.zig`) is one profile, walked on the CPU.
- guitar-tutor's ray-traced spike (`engine/src/scene.wgsl`) intersects spheres and capsules analytically and marches signed distance fields. Those are not triangles, and as procedural boxes a query would only cull.

## Shader language

`enable wgz_ray_query;` turns on naga's syntax as naga v29.0.1 has it, the rule of `native-features.md` ("Shaders"). It needs the device feature `ray_query`. wgz's syntax is what the pinned oracle's naga accepts, so a pin that changes the syntax changes wgz's with it. The oracle asks naga with the directive rewritten to `wgpu_ray_query` on a device with wgpu-native's `RayQuery`.

- `acceleration_structure` is a handle type: a module-scope `var` with `@group` and `@binding`, in any stage.
- `ray_query` is the type of a function-scope `var` only, reached by `&rq` as a built-in's argument. Not a parameter, a member, a `let` or a module-scope variable.
- `RayDesc`, `RayIntersection` and the constants are predeclared as naga declares them, `sbt_record_offset` included (always 0).
- The built-ins are naga's but `rayQueryGenerateIntersection`.

Narrower than naga, each refused at the construct: procedural (AABB) geometry and its intersection kinds, the `vertex_return` tag, ray tracing pipelines, and `binding_array<acceleration_structure, N>`.

## Front end and IR

- `directives.Extension.wgz_ray_query`, `Need.ray_query`; `gate` covers the two types, the predeclared names and the built-ins.
- Types `acceleration_structure` (a handle, as a texture is) and `ray_query` (constructible nowhere, storable only in a function variable).
- One IR instruction per built-in, with the query's local as operand. `get_intersection(committed)` yields the whole `RayIntersection`.
- `ray_guard.zig`, a pass both emitters run, which makes the undefined cases defined as naga v31 does:
  - each query gets a `u32` tracker local: initialised, proceeded, last proceed's answer;
  - `rayQueryInitialize` runs only for a valid `RayDesc` (finite origin and direction, a nonzero direction, `0 ≤ t_min ≤ t_max`, no flag pair the APIs refuse) and otherwise leaves the query uninitialised;
  - `rayQueryProceed` on an uninitialised or finished query is `false`; `rayQueryConfirmIntersection` and `rayQueryTerminate` there do nothing; a committed or candidate read in the wrong state is a zeroed `RayIntersection` (`kind` none).
  No option turns the pass off.
- Reflection (the next ABI version): `ResourceKind.acceleration_structure`.

## SPIR-V

- `OpCapability RayQueryKHR`, `OpExtension "SPV_KHR_ray_query"`; the module stays SPIR-V 1.3.
- `OpTypeAccelerationStructureKHR` in `UniformConstant`; `OpTypeRayQueryKHR` in `Function`.
- `OpRayQueryInitializeKHR`, `ProceedKHR`, `TerminateKHR`, `ConfirmIntersectionKHR`, and the `OpRayQueryGetIntersection*KHR` family with the committed or candidate operand, one per member of `RayIntersection`. Vulkan's candidate type (triangle 0) is mapped to WGSL's kind (triangle 1).

## DXIL

- Shader model 6.5. The acceleration structure is an SRV of kind `RTAccelerationStructure` in the `t` class, so it shares its group's view table; `SFI0` carries the raytracing tier 1.1 flag.
- `allocateRayQuery` (no constant flags; the ray's flags go to `rayQuery_TraceRayInline`), `rayQuery_Proceed`, `rayQuery_Abort`, `rayQuery_CommitNonOpaqueTriangleHit`, and the state reads for the committed and candidate members. The two matrices are read as scalars from D3D's 3x4 rows into WGSL's `mat4x3`.
- `instance_custom_data` is D3D's instance ID and `instance_index` its instance index, as in naga.
- DXC's validator accepts every case's container (`dxil-val`), and `dxil/check.zig` knows the new ops.

## API

In `gpu.zig`, implemented in `src/port/ext.zig` but for the two chained structs (webgpu.h has none of it). Modelled on wgpu's, without update, compaction or procedural geometry.

- `gpu.Blas` and `gpu.Tlas`, refcounted objects with `destroy` and `release`.
- `Device.createBlas(BlasDescriptor)`: a label, `prefer` (`fast_trace` or `fast_build`), and per geometry its size: `vertex_count`, `index_format: ?IndexFormat`, `index_count`, `opaque`. The storage is allocated here from the backend's size query.
- `Device.createTlas(TlasDescriptor)`: a label, `prefer`, `max_instances`.
- `CommandEncoder.buildAccelerationStructures(blas: []const BlasBuild, tlas: []const TlasBuild)`, outside any pass.
  - A `BlasBuild` names the BLAS and per geometry `vertex_buffer`, `vertex_offset`, `vertex_stride`, `index_buffer`, `index_offset`. A position is three `f32` at the start of each stride.
  - A `TlasBuild` names the TLAS and its instances: `blas`, a 3x4 `transform`, `custom_data: u24`, `mask: u8`, `front_face_ccw`.
- `BufferUsage.blas_input`, a bit webgpu.h does not use, on the vertex and index buffers a build reads.
- `BindGroupLayoutEntry.accelerationStructure(binding, visibility)` and `BindGroupEntry.tlas(binding, tlas)`, carried to the port as structs chained to the webgpu.h entries with private `sType`s (`shader_abi`, after `0x7A47_0005`).
- The creators return `error.MissingFeature` in a build or on a device without the feature, and the build records nothing there.

Rules, kept in every build where the driver's behaviour is undefined otherwise:

- Sizes are fixed at what every device has, so `nativeLimits` gains nothing: at most 2²⁴−1 geometries in a BLAS, primitives in a BLAS and instances in a TLAS, and at most 16 acceleration structure bindings per stage and per bind group.
- A BLAS build's geometries match the sizes it was created with; each buffer has `blas_input`, a 4-byte aligned offset, a stride of at least 12 that is a multiple of 4, and its range inside the buffer (kept).
- A TLAS build has at most `max_instances`, each transform finite (kept), each BLAS of the same device and not destroyed (kept).
- Built state, checked at submit in order, where translation already runs (kept):
  - a TLAS build needs every BLAS it names built in the same call or an earlier one;
  - a draw or dispatch whose bind group holds a TLAS needs it built, and none of the BLASes of its last build rebuilt or destroyed since.
- A TLAS keeps a reference to each BLAS of its last build, a bind group to its TLAS, and a submission to both until it retires. Their storage is freed with the deferred list, by last-use serial.
- Usage scopes: a build is a scope of its own, as a copy is. In it a BLAS or TLAS being built is a write, a BLAS a TLAS build names is a read, and the input buffers are reads; a structure both built and read in one call is ordered by the port (BLASes first), not a conflict. A bound TLAS is a read in its pass's or dispatch's scope.
- Layout: an `acceleration_structure` entry matches only that resource kind; an auto layout takes it from the reflection.

What the GPU reads is made safe on the GPU, as N6's pre-pass does for indirect records: the build's vertex and index data go through a compute pre-pass into the device's scratch, which clamps each index below `vertex_count` and writes a NaN x for a vertex with any non-finite component, so that triangle is inactive. The builds read the scratch. A build therefore holds a second copy of its geometry until its submission retires.

## Core

- `state.zig`: buffer usage `blas_input` (a read), and a state per acceleration structure with the usages `as_build` (a write), `as_instance` (a BLAS read by a TLAS build) and `as_trace` (a TLAS read by shaders).
- `hal.zig`: `blasSizes` and `tlasSizes` (result and scratch bytes), `createAccelerationStructure`, `buildAccelerationStructures`, `accelerationStructureAddress`, and the descriptor write.
- `src/port/accel.zig`: the objects, the build's validation and ordering (pre-pass, BLAS builds, a barrier, TLAS builds), the built-state bookkeeping, and the instance buffer, which the port writes as the shared 64-byte records with each BLAS's address from the backend.
- Scratch: every build of one call gets its own range of a device-owned scratch buffer, aligned to 256, so the builds of a call need no ordering among themselves. It grows by doubling to the largest call, as N6's does.

## Vulkan

- Reported when the device has `VK_KHR_acceleration_structure`, `VK_KHR_ray_query`, `VK_KHR_deferred_host_operations` (a dependency; never used), `accelerationStructure`, `rayQuery` and `bufferDeviceAddress`, never on the 1.1 path. The device enables them only when asked for `ray_query`.
- Memory: `alloc.zig` gets a category whose blocks are allocated with the device-address flag, for `blas_input` buffers, acceleration structure storage and the scratch; such buffers add `SHADER_DEVICE_ADDRESS` and their build usage.
- An acceleration structure is a `VkBuffer` with `ACCELERATION_STRUCTURE_STORAGE` and a `VkAccelerationStructureKHR` over it, sized by `vkGetAccelerationStructureBuildSizesKHR`; one `vkCmdBuildAccelerationStructuresKHR` per phase of a call.
- Descriptors: type `ACCELERATION_STRUCTURE_KHR`, written through `VkWriteDescriptorSetAccelerationStructureKHR`; the pools count it.
- `vulkan/sync.zig`: `as_build` and `as_instance` at `ACCELERATION_STRUCTURE_BUILD` with the acceleration structure write and read accesses, `blas_input` there with `SHADER_READ`, `as_trace` at the binding's shader stages with the read access.
- `fake_vk.zig` models the objects, the build (inputs and scratch from address-capable memory, scratch ranges that do not overlap, sizes within those asked, a TLAS over an unbuilt or freed BLAS) and the descriptor, feeds the builds and traces to the hazard model, and counts each failure as a violation. It runs no shader, so it traces nothing.

## D3D12

- Reported when `RaytracingTier` is at least 1.1, the shader model at least 6.5, and the device and command list answer `ID3D12Device5` and `ID3D12GraphicsCommandList4`.
- An acceleration structure is a default-heap buffer created in `RAYTRACING_ACCELERATION_STRUCTURE` with unordered access allowed, sized by `GetRaytracingAccelerationStructurePrebuildInfo`; `BuildRaytracingAccelerationStructure` per structure.
- `d3d12/sync.zig`: `blas_input` is `NON_PIXEL_SHADER_RESOURCE`; an acceleration structure never transitions, and a `Change` after `as_build` is a UAV barrier on its buffer.
- The binding is an SRV of dimension `RAYTRACING_ACCELERATION_STRUCTURE` at the buffer's address, in the group's view table.
- `fake_d3d12.zig`: the prebuild query, the build with the mirror of the Vulkan fake's checks, the SRV, and the UAV barrier rule.

## Web

The browser has no acceleration structure.

- A module with `enable wgz_ray_query;` has `ray_query` in its `requires`, a native feature, so a wasm or wgpu-native build generates it as `ShaderCode.unavailable` with no payload; the text never reaches a browser, nor wgpu-native's naga outside the oracle.
- The front end still checks the module in a `wgsl` build, so an error in it fails the web build with the port build's diagnostic.
- `hasFeature(.ray_query)` is comptime false off the port, so the branch that makes the structures and names the variant is not analysed. `Blas`, `Tlas` and their calls compile everywhere.
- The fallback is the consumer's own intersection code in a web-tier variant, which is also the tile's reference.

## Testing

The test device is lavapipe, in `zig build test`; `test-windows` runs the same tests on the Arc through Vulkan and through D3D12, and on WARP. The presence table gains `ray_query` on all four rows.

- Tile `native/ray_query`: a fragment shader casts one orthographic ray per pixel centre into a TLAS of two instances of one BLAS of axis-aligned rectangles, at different depths and overlapping, and colours by the committed hit's `instance_custom_data`; against the same rectangles intersected analytically in the shader from a uniform buffer. Tolerance 0/0 on one device: every rectangle edge lies on a pixel boundary, so no ray is within half a pixel of one, and a rectangle's diagonal divides two triangles of one colour, which both APIs trace watertight.
- wgpu-native draws the fallback's reference, as for every tile.
- GPU tests, a compute shader writing each answer to a buffer: a hit's `t`, instance and front face; a miss; the mask; a non-opaque candidate confirmed and one left; `rayQueryTerminate`; a TLAS rebuilt with a moved instance; an invalid `RayDesc` and an uninitialised query answering none; an index past the vertices and a NaN vertex hitting nothing they should not.

## Slices

Each is done under the gate of `vulkan-backend.md` ("Slices"), tests first.

1. **N16a, front end.** The directive, the types, the predeclared names, the built-ins, the IR instructions, `ray_guard.zig`, the reflection kind. Emitting is `unsupported`. Depends on N2.
   - Tests: cases accepted with the directive and refused without, and one per rule of `ray_query`'s placement; IR goldens of the guarded built-ins; the oracle's naga verdict on each case with the rewritten directive, on a device with `RayQuery`, or its absence recorded here; `tests/shader_consumer` gets a ray query variant, a payload in a port build and `unavailable` in the wgpu-native and wasm builds.
2. **N16b, SPIR-V.** Depends on N16a.
   - Tests: goldens spirv-val accepts for a query in a compute, a fragment and a vertex shader, with the candidate loop and without; a module without the directive is byte-identical to before.
3. **N16c, acceleration structures on Vulkan.** The feature, `Blas`, `Tlas`, `blas_input`, the build with its pre-pass, the tracker's usages, the address-capable memory category. Depends on N1.
   - Tests: every rule above on the fake, the kept ones with `-Dport-validation=false` too; the fake's violations reached by a device given the feature its Vulkan device lacks; the hazard model over a build followed by a rebuild and by a TLAS build; a fault at each creation and at the scratch's growth leaves a working device; on lavapipe and the Arc a BLAS and TLAS build submits and retires.
4. **N16d, tracing on Vulkan.** The layout entry, the binding, the descriptor, the built-state check at draws and dispatches. Depends on N16b, N16c.
   - Tests: a layout or group that mismatches the shader is refused; an unbuilt or stale TLAS at a dispatch is refused; the GPU tests and the tile on lavapipe and the Arc; the presence rows.
5. **N16e, DXIL.** Depends on N16a.
   - Tests: goldens DXC's validator accepts for N16b's shapes; the resource record, `PSV0` binding and shader flags read back equal to those of DXC-built fixtures of the same shaders.
6. **N16f, D3D12.** The feature, the structures, the build, the UAV barrier, the SRV. Depends on N16e, N16d.
   - Tests: the fake's suite as Vulkan's; N16d's GPU tests on the Arc and WARP with the debug layer silent; the presence rows; the tile on the D3D12 and WARP legs.

Left out until a consumer asks: procedural geometry, BLAS update and compaction, a transform per geometry, vertex formats other than three floats, arrays of acceleration structures, vertex return, ray tracing pipelines.
