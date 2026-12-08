# Mesh shaders (N15)

The native-tier feature `mesh_shader`: task and mesh stages in place of the vertex stage, on the port's Vulkan and D3D12 backends (`native-features.md`). No consumer uses it: mapper's tile loop is answered by multi-draw and binding arrays (N7, N8), and neither mapper nor guitar-tutor draws geometry dense enough for meshlet culling. The slices wait for a consumer; nothing else in the tier depends on them.

## Facts

Measured 2026-12-08:

| | lavapipe (Mesa 25.0.7) | Arc 140T, Vulkan (101.8974) | Arc 140T, D3D12 (32.0.101.8974) | WARP (10.0.26100.9818) |
|---|---|---|---|---|
| presence | `VK_EXT_mesh_shader` 1; `taskShader`, `meshShader` | the same | `MeshShaderTier` 1, shader model 6.8, `ID3D12Device2` | the same |
| `multiviewMeshShader`, `primitiveFragmentShadingRateMeshShader` | no, no | yes, yes | | |
| output vertices, primitives | 256, 256 | 1024, 1024 | 256, 256 (fixed) | 256, 256 |
| invocations per task and per mesh workgroup | 1024 | 1024 | 128 (fixed) | 128 |
| task payload | 16,384 B | 65,504 B | 16 KiB (fixed) | 16 KiB |
| mesh shared memory; payload and shared | 28,672; 45,056 | 65,536; 65,536 | 28 KiB, the payload counted in it | the same |
| mesh output memory; payload and output | 32,768; 49,152 | 524,288; 589,792 | 32 KiB | 32 KiB |
| workgroups per dimension; in total | 65,536; 2²² | 65,535; 2²² | below 64k; 2²² | the same |
| derivatives in task and mesh shaders | not asked | `meshAndTaskShaderDerivatives` | no | yes |

Vulkan's rows are a probe of `vkGetPhysicalDeviceFeatures2` and `Properties2` on lavapipe and `vulkaninfo` on the Arc; D3D12's presence is `CheckFeatureSupport` (`OPTIONS7`, `OPTIONS9`, `SHADER_MODEL`) on both adapters, and its sizes are the DirectX mesh shader spec's.

Looked up:

- WGSL has no mesh shader syntax, gpuweb has no proposal for one (`proposals/` at 2026-12-08), and Tint has no extension for one (`src/tint/lang/wgsl/wgsl.def`).
- naga at wgpu v29.0.1 has `enable wgpu_mesh_shader;`, unchanged in v31.0.1 (released 2026-12-05) but for the limits' names: `@task`, `@mesh(V)`, `@payload(G)`, `var<task_payload>`, `@per_primitive`, and the built-ins `mesh_task_size`, `vertices`, `primitives`, `vertex_count`, `primitive_count`, `triangle_indices`, `line_indices`, `point_index`, `cull_primitive` (`docs/api-specs/mesh_shading.md` at v29.0.1). It lowers to SPIR-V and HLSL; v31.0.1 adds an MSL writer its doc still lists as planned.
- naga keeps a mesh shader's outputs in a workgroup variable and writes the real outputs after the entry point's body: a barrier, `SetMeshOutputs` with the counts, then a copy loop per output array (`naga/src/back/spv/mesh_shader.rs`, `back/hlsl/mesh_shader.rs`).
- wgpu-native v29.0.1.1, the oracle, cannot enable the feature: `wgpu.h` has `WGPUNativeFeature_MeshShader` commented out ("requires wgpu.h api change"), on trunk too, and has no mesh pipeline or draw.
- `SPV_EXT_mesh_shader` requires SPIR-V 1.4, in which an entry point's interface lists every global variable it uses.
- The Vulkan extension's required minimums are D3D12's fixed sizes: 128 invocations, 256 vertices, 256 primitives, a 16,384-byte payload, 28,672 bytes of mesh shared memory with the payload counted in, 32,768 of task shared memory with the payload, 32,768 of mesh output, 48,128 of payload and output together, 128 output components, 65,535 workgroups per dimension and 2²² in total.
- D3D12 mesh shaders output lines and triangles, not points. A mesh pipeline state is made from a stream description (`ID3D12Device2::CreatePipelineState`): `D3D12_GRAPHICS_PIPELINE_STATE_DESC` has no mesh or amplification shader.

Unverified, measured by the slice named:

- That lavapipe and WARP run task and mesh shaders correctly enough for a bitwise tile (N15c, N15e).
- What naga in wgpu-native v29.0.1.1 says of `enable wgpu_mesh_shader;` on a device without the feature (N15a).
- How DXC's validator wants the payload passed to `dispatchMesh` and read by `getMeshPayload`; DXC-built containers are the fixtures (N15d).

## Shader language

`enable wgz_mesh_shader;` turns on naga's syntax as naga v29.0.1 has it, the rule of `native-features.md` ("Shaders"). It needs the device feature `mesh_shader`. wgz's syntax is what the pinned oracle's naga accepts, so a pin that changes the syntax changes wgz's with it.

- A task entry point (`@task`) has `@workgroup_size` and `@payload(G)`, `G` a `var<task_payload>`, and returns `@builtin(mesh_task_size) vec3<u32>`; invocation 0's value sizes the mesh grid.
- A mesh entry point (`@mesh(V)`) has `@workgroup_size`, returns nothing, and has `@payload(G)` exactly when its pipeline has a task shader. `V` is a `var<workgroup>` of a struct with four members, `@builtin(vertices)` (an array of the vertex type), `@builtin(primitives)` (an array of the primitive type), `@builtin(vertex_count)` and `@builtin(primitive_count)`.
- The vertex type follows the rules of a vertex shader's result. The primitive type has one of `@builtin(triangle_indices)` and `@builtin(line_indices)`, optionally `@builtin(cull_primitive)`, and `@location` members marked `@per_primitive`, whose locations the vertex type does not use.
- A fragment input may be `@per_primitive`; its module then needs the directive.
- Task and mesh shaders take the compute stage's built-in inputs and may use what a vertex shader may: no derivative, no writable storage.

Narrower than naga, each refused at the construct:

- `point_index`: D3D12 has no point output.
- `num_workgroups` in a task or mesh shader: D3D12 has no such value, and the port cannot supply the size of a grid a task shader chose.
- `view_index`, `draw_id`, and `primitive_index` as a mesh output: wgz has no multiview or draw index, and `primitive_index` waits for its own slice.

Sizes are fixed at what every device has, so the feature bit is the whole answer and `nativeLimits` gains nothing. The front end refuses:

- a workgroup size above 128 invocations;
- more than 256 vertices or 256 primitives;
- a payload above 16,384 bytes;
- an entry point whose workgroup variables and payload together pass 28,672 bytes (mesh) or 32,768 (task);
- outputs above 32,768 bytes, or 48,128 with the payload, counted as Vulkan counts them at the coarsest granularity it allows (32);
- more than 128 output components.

The output variable is workgroup memory, so naga's spelling bounds a mesh shader's outputs by the 28,672 bytes as well as by the 32,768.

## Front end and IR

- `directives.Extension.wgz_mesh_shader`, `Need.mesh_shader`; `gate` covers `task_payload`, the attributes and the built-ins.
- `interface.Stage` gains `task` and `mesh`; `types.AddressSpace` gains `task_payload` (read-write in a task shader, read-only in a mesh shader, one per entry point, named only by `@payload`); `Builtin` gains the nine values; `Io` gains `per_primitive`.
- `ir.EntryPoint` gains `payload: ?GlobalId` and, for a mesh shader, `mesh: { output: GlobalId, topology, max_vertices, max_primitives }`.
- Three instructions, written only by the pass below: `emit_mesh_tasks(x, y, z)`, `set_mesh_outputs(vertices, primitives)` and `store_mesh_output(member, index, value)`.
- `mesh_outputs.zig`, a pass beside `workgroup_init.zig` that both emitters run. It wraps each task and mesh entry point:
  - task: zero the payload (invocation 0, then a barrier), call the body, then `emit_mesh_tasks` with the result, zeroed when a dimension is above 65,535 or the product above 2²²;
  - mesh: call the body, a barrier, then `set_mesh_outputs` with the counts clamped to the arrays' lengths (and no primitives when there are no vertices), then the copy loops, each index clamped below the vertex count.
  The clamps are what stops an undefined output before the driver, so no option turns them off.
- `ir_verify.zig` checks the three instructions appear only in a wrapper and once on every path.
- Uniformity: a `task_payload` read is non-uniform, as a workgroup read is.
- Reflection (the next ABI version): the two stages; an entry point's payload size and, for a mesh shader, its topology and maxima; `per_primitive` on a `WgzIo`.

## SPIR-V

- A module that enables the extension is written as SPIR-V 1.4, its entry points listing every global they use; other modules stay 1.3 word for word. `spirv-val` runs with the Vulkan 1.3 environment as now.
- `OpCapability MeshShadingEXT`, `OpExtension "SPV_EXT_mesh_shader"`; execution models `TaskEXT` and `MeshEXT`; modes `LocalSize`, `OutputVertices`, `OutputPrimitivesEXT`, and `OutputTrianglesEXT` or `OutputLinesEXT`.
- The payload is a `TaskPayloadWorkgroupEXT` variable, the operand of `OpEmitMeshTasksEXT`.
- Outputs: one `Output` array per `@location` member, the per-primitive ones `PerPrimitiveEXT`; a block array for `Position`; an array decorated `PrimitiveTriangleIndicesEXT` or `PrimitiveLineIndicesEXT`; a `PerPrimitiveEXT` block for `CullPrimitiveEXT`. `OpSetMeshOutputsEXT` precedes every store.
- A `@per_primitive` fragment input is `PerPrimitiveEXT`, which needs the capability in the fragment module too.
- No y flip: the port's viewport is negative (`vulkan-backend.md`, "Shaders").

## DXIL

- Shader model 6.5, kinds mesh and amplification (WGSL's task); the entry metadata carries the thread counts, the maxima, the topology and the payload size.
- Task: the payload is zeroed by emitted code, as workgroup variables are, and passed to `dispatchMesh`.
- Mesh: `setMeshOutputCounts`, `storeVertexOutput`, `storePrimitiveOutput`, `emitIndices`, `getMeshPayload`.
- Container: `OSG1` holds the vertex signature and `PSG1` the primitive one, `cull_primitive` as `SV_CullPrimitive`; `PSV0` carries the mesh fields. A per-primitive fragment input is an ordinary `ISG1` element matched by semantic.
- DXC's validator accepts every case's container (`dxil-val`), and `dxil/check.zig` knows the new ops.

## API

In `gpu.zig`, implemented in `src/port/ext.zig` (webgpu.h has none of it):

- `ShaderStage` gains `task` and `mesh`, bits webgpu.h does not use; a layout entry naming either needs the feature.
- `Device.createMeshPipeline(MeshPipelineDescriptor)` returns a `RenderPipeline`. The descriptor is `RenderPipelineDescriptor` with `task: ?ProgrammableStage` and `mesh` in place of `vertex`, and a `primitive` state without topology or strip index format, which the mesh shader's output decides. It returns `error.MissingFeature` in a build or on a device without the feature.
- `RenderPass.drawMeshTasks(x, y, z)`, `drawMeshTasksIndirect(buffer, offset)`, and `multiDrawMeshTasksIndirect(buffer, offset, max_count)` with its `Count` form under N7's features. A record is three words.

Rules:

- Kept in every build, since the driver's behaviour is undefined otherwise: `drawMeshTasks` needs a mesh pipeline, and `draw`, `drawIndexed` and their indirect forms a vertex one; each of `x`, `y`, `z` is at most 65,535 and their product at most 2²² (a direct draw above is a validation error; an indirect record above draws nothing, rewritten by N6's pre-pass as a dispatch's is).
- Pipeline creation checks, from the reflection: the task and mesh payloads have the same type size; the fragment inputs are within the mesh shader's vertex and primitive outputs, by location, type and `per_primitive`; the layout's visibility covers each stage's resources.
- A task or mesh stage counts against the per-stage limits as the vertex stage does. An auto layout is the union of the task, mesh and fragment stages.
- A mesh draw ignores vertex and index buffers. Its bind groups, immediates, viewport and occlusion queries are a draw's.
- The tracker gains the buffer usages `uniform_mesh` and `storage_read_mesh` and the texture's sampled use for the two stages, one for both.

## Vulkan

- Reported when the device has `VK_EXT_mesh_shader` with `taskShader` and `meshShader`, never on the 1.1 path. The device enables the extension and those two features only when asked for `mesh_shader`, and never `multiviewMeshShader` or `primitiveFragmentShadingRateMeshShader`, which need features the port does not enable.
- A graphics pipeline with `TASK_BIT_EXT`, `MESH_BIT_EXT` and fragment stages and no vertex input or input assembly state; the push constant range and the descriptor bindings' stage flags gain the two stages.
- `vkCmdDrawMeshTasksEXT`, `vkCmdDrawMeshTasksIndirectEXT` (stride 12) and `vkCmdDrawMeshTasksIndirectCountEXT`.
- `vulkan/sync.zig`: the two usages at `TASK_SHADER | MESH_SHADER`.
- `fake_vk.zig` models the pipeline and the three calls, and counts as violations a mesh draw without the device features or with a vertex pipeline bound, a vertex draw with a mesh pipeline, and a group count above the device's.

## D3D12

- Reported when `MeshShaderTier` is at least 1, the shader model at least 6.5, and the device and command list answer `ID3D12Device2` and `ID3D12GraphicsCommandList6`.
- The pipeline state is a stream description (`CreatePipelineState`) with the amplification, mesh and pixel shaders; its topology type is the shader's. With N9's cache it is loaded and stored through `ID3D12PipelineLibrary1::LoadPipeline`.
- `DispatchMesh`; the indirect forms are `ExecuteIndirect` with a `DISPATCH_MESH` signature the device makes at `open`.
- The root signature is unchanged: its parameters are `SHADER_VISIBILITY_ALL` already (`d3d12/binding.zig`).
- `fake_d3d12.zig`: `CreatePipelineState`, `DispatchMesh` and the signature, with the mirror of the Vulkan fake's violations.

## Web

The browser has neither stage.

- A module with `enable wgz_mesh_shader;` has `mesh_shader` in its `requires`, a native feature, so a wasm or wgpu-native build generates it as `ShaderCode.unavailable` with no payload. That includes a fragment module with a `@per_primitive` input, so the fallback pipeline's fragment shader is a variant of its own, composed from the same fragments.
- The front end still checks the module in a `wgsl` build, so a type error in a mesh shader fails the web build with the port build's diagnostic.
- `hasFeature(.mesh_shader)` is comptime false off the port, so the branch that names the mesh variant and calls `createMeshPipeline` is not analysed. Called anyway, `createMeshPipeline` returns `error.MissingFeature` and the draws record nothing.
- The fallback is the consumer's vertex pipeline over the same geometry, which is also the tile's reference.

## Testing

The test device is lavapipe, in `zig build test`; `test-windows` runs the same tests on the Arc through Vulkan and through D3D12, and on WARP. The presence table gains `mesh_shader` on all four rows.

- Tile `native/mesh_shader`: a grid of quads a mesh shader emits from a storage buffer of positions, some culled with `cull_primitive`, a per-primitive colour, and a task shader that drops alternate meshlets; against the same quads drawn with a vertex shader and a flat colour, at tolerance 0/0 on one device. Positions are read, not computed, so both paths rasterise the same values.
- wgpu-native draws the fallback's reference, as for every tile.
- Oracle: Tint refuses the syntax, and naga does while wgpu-native cannot enable the feature, so the cases carry `tint:` and `naga:` overrides until a wgpu-native release can.

## Slices

Each is done under the gate of `vulkan-backend.md` ("Slices"), tests first.

1. **N15a, front end.** The directive, stages, attributes, address space and built-ins; the fixed sizes; the IR fields and reflection. Emitting is `unsupported`. Depends on N2.
   - Tests: cases accepted with the directive and refused without; one case per rule and per size; a mesh entry point whose pipeline partner's payload differs is refused at pipeline creation on the fake; `tests/shader_consumer` gets a mesh variant, a payload in a port build and `unavailable` in the wgpu-native and wasm builds; a type error in it fails the wasm build; naga's verdict recorded here.
2. **N15b, wrapper pass and SPIR-V.** `mesh_outputs.zig`, the three instructions, SPIR-V 1.4 modules. Depends on N15a.
   - Tests: IR goldens of the wrapped entry points; `ir_verify` refuses a store outside a wrapper; SPIR-V goldens that spirv-val accepts for a mesh shader alone, with a task shader, with lines, and for a fragment shader with a per-primitive input; a module without the directive is byte-identical to before.
3. **N15c, Vulkan.** The feature, `createMeshPipeline`, `drawMeshTasks`. Depends on N15b.
   - Tests: the rules above on the fake, the kept ones with `-Dport-validation=false` too; the fake's violations reached by a device given the feature its Vulkan device lacks; on lavapipe and the Arc a mesh draw equal to the same triangles drawn with a vertex shader, counts and indices above the arrays clamped, a task size above the limit drawing nothing; the presence rows; the tile.
4. **N15d, DXIL.** Depends on N15b.
   - Tests: goldens DXC's validator accepts for N15b's four shapes; the entry metadata and `PSV0` fields read back equal to those of DXC-built fixtures of the same shaders.
5. **N15e, D3D12.** The feature, the stream pipeline state, `DispatchMesh`, the pipeline library path. Depends on N15d, N15c.
   - Tests: the fake's suite as Vulkan's; N15c's GPU tests on the Arc and WARP with the debug layer silent; the presence rows; the tile on the D3D12 and WARP legs; a cached mesh pipeline loads from a seeded library.
6. **N15f, indirect forms.** `drawMeshTasksIndirect` and the multi-draw forms on both backends through N6's pre-pass. Depends on N15e, N7.
   - Tests: bounds and usage as N6's; a record over the limit draws nothing; a multi-draw equal to its draws made one at a time, on all four devices.

Left out until a consumer asks: point output, multiview, pipeline statistics queries, `primitive_index` output.
