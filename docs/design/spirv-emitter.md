# SPIR-V emitter and shader build step

The back half of the port's build-time shader path (`zig-webgpu-port.md`, "Shaders: compiled at build time"; task 01M6SAAWM). It turns the front end's IR (`wgsl-front-end.md`, "IR") into SPIR-V 1.3 plus reflection, and gives consumers one build call that embeds SPIR-V in port builds and passes WGSL through everywhere else. The SPIR-V contract it meets is `vulkan-backend.md`, "Shaders".

## Measured facts (2026-11-07)

- wgpu-native v29.0.1.1 consumes SPIR-V through `createShaderModule` with a chained `WGPUShaderSourceSPIRV`. Its `Cargo.toml` default features include `spirv = ["naga/spv-in", …]`; `src/conv.rs` `map_shader_module` parses the words with naga's SPIR-V front end (`strict_capabilities: true`, `adjust_coordinate_space: false`), and naga's validator and back ends then run as for WGSL (HLSL on D3D12). The release `libwgpu_native.a` contains naga spv-in's `unsupported capability` and `unsupported extension` messages.
- That route lacks `SPV_EXT_demote_to_helper_invocation`: the string is absent from `libwgpu_native.a`, while `SPV_KHR_storage_buffer_storage_class` is present. A module that uses `discard` cannot go through it.
- `follow_chain!` (`src/utils.rs`) skips unknown `sType`s, so a `WgzShaderReflection` chained after the SPIR-V source is ignored by wgpu-native.
- The passthrough entry `wgpuDeviceCreateShaderModuleSpirV` needs `WGPUNativeFeature_PassthroughShaders`, which `wgpu.h` v29 has commented out, so it cannot be enabled.
- Every shader text wgz and A2 create is known at comptime. The only runtime formatting (`gpu_tests.zig` `storageTextureRun`) takes comptime-known string literals at both call sites. wgz's own shaders contain no `discard`; A2's and guitar-tutor's do.
- A2's shader texts are file-private constants in modules that import `wgz` (`layers/*.zig`, `terrain/elevation.zig`), and spliced fragments come from such modules too (`tiles/mesh.zig` `wgsl_inputs`, `layers/pin.zig` `teardrop_head_ratio`).
- In Zig 0.17, `@import("wgz")` in a dependent's `build.zig` is the same struct the build runner calls `build` on (`std.Build.pkgHashFromBuildZig` compares `pkg.build_zig == build_zig`), so module-level state in wgz's `build.zig` is shared between them. `@typeInfo(T).@"struct"` lists declarations as `decl_names`.
- Host tools: `python3` 3.13.5 and `cmake` are installed; `spirv-val`, `spirv-dis` and `glslangValidator` are not.
- SPIRV-Tools' `source/CMakeLists.txt` (main) generates its tables with Python: `utils/ggt.py` (`core_tables_body.inc` and `core_tables_header.inc`, from SPIRV-Headers' `spirv.core.grammar.json` and the extended-instruction grammars), `utils/generate_registry_tables.py` (`generators.inc`, from `spir-v.xml`), `utils/update_build_version.py` (`build-version.inc`, from `CHANGES`) and `utils/generate_language_headers.py` (`DebugInfo.h`, `OpenCLDebugInfo100.h`). The validator is the core library (`SPIRV_SOURCES`: about 25 files) plus `source/val/` (about 55). The `opt` library is not needed.

## Emitter

`src/port/wgsl/spirv/`, exported as `wgsl.spirv`. It lives under the `wgsl` module's root because Zig modules cannot import above their root directory, and the host tool, the wgz tests and the validation tests all reach it through `wgsl.zig`.

- `spec.zig`: the subset of the SPIR-V grammar the emitter uses, written by hand: `Op`, `Capability`, `AddressingModel`, `MemoryModel`, `StorageClass`, `Decoration`, `BuiltIn`, `ExecutionModel`, `ExecutionMode`, `Dim`, `ImageFormat`, `ImageOperands` and the `GLSL.std.450` instruction numbers. Field names are the grammar's own spelling (an `Op` without its `Op` prefix; `Dim.@"2D"`; a name with aliases takes the primary one, `DemoteToHelperInvocation`). A test checks every name and value against SPIRV-Headers' `spirv.core.grammar.json` and `extinst.glsl.std.450.grammar.json`, read as data from the `spirv_grammar` module that wgz's own build generates from the lazy `spirv_headers` dependency (the commit SPIRV-Tools' pinned tag names, see slice 1's notes). Consumer builds never fetch SPIRV-Headers.
- `builder.zig`: sections, ids and instruction encoding.
- `emit.zig`: the IR walk.
- `reflect.zig`: reflection from the IR (below), as host data; `src/build/wgsl_compile.zig` writes it as Zig source.
- `reader.zig`: an instruction iterator over words, used by the unit tests to assert facts about the output.
- `dis.zig`, `golden.zig`: a disassembler for the subset (opcode and enumerant names, `%N` ids) and the golden dumps built on it, `spirv/golden/*.spvasm` (one per lowering case, `lower_<name>`, `shaders.spvasm` with a named section per shader of wgz's set, one per wasm-only shader file, and `samples.spvasm`). `zig build spirv-golden` is their only writer. They stayed on `dis.zig` when spirv-dis arrived (slice 1's notes).

```zig
pub const Options = struct { debug_names: bool = true };
pub const Output = struct { words: []const u32, reflection: reflect.Reflection };
/// `module` must pass `ir_verify`. Everything is allocated in `arena`.
pub fn emit(arena: std.mem.Allocator, module: *const ir.Module, opts: Options) error{OutOfMemory}!Output;
// As built: `emit` fails only with `error.OutOfMemory` (since slices 4 and 5 merged), `Output.reflection` is `reflect.Reflection` (slice 7), and `Options` also has `every_function`.
```

The emitter trusts the verifier's invariants and has no error path for bad IR. Its switches over IR and pool types are exhaustive, so a new IR construct is a compile error here.

### Module layout and ids

- Each logical-layout section of the SPIR-V spec (2.4) gets its own `ArrayList(u32)`:
  - capabilities, extensions, extended-instruction imports;
  - the memory model (`Logical GLSL450`), entry points, execution modes;
  - debug names (`OpName`, `OpMemberName`, only with `debug_names`);
  - annotations;
  - types, constants and global variables (one section, in creation order);
  - functions.
- `finish` writes the header and concatenates the sections. Header: magic, version `0x00010300`, generator `0`, bound = next id, schema `0`.
- Ids come from one counter starting at 1 and are allocated when something is first needed. Interning creates a composite's parts before the composite, so the types, constants and globals section is in definition order by construction.
- Lazy: types, constants, globals, the `GLSL.std.450` import, capabilities and extensions are created on first use. The emitter never iterates `Module.types` or `Module.globals`.
- Only reachable functions are emitted: those reached by the call graph from the entry points. Their ids are allocated before any body is written (`OpFunctionCall` may refer forward), and bodies are emitted in IR order.
- `debug_names` names functions, parameters, locals, globals, IO variables (after the parameter or member), structs and their members. The build step turns it off for ReleaseSmall and ReleaseFast consumers.

### Types and layout

SPIR-V arrays and structs carry their layout in decorations, and Vulkan forbids explicit layout on types used in `Function`, `Private` and `Workgroup` storage. So a type is interned by `(ir.TypeId, Layout)`, with `Layout = enum { plain, explicit, block }`:

- Scalars, vectors, matrices, samplers and images ignore the layout: one id each, since none of them carries a layout decoration.
- `explicit` arrays get `ArrayStride` = `pool.stride(elem)`. Runtime-sized arrays exist only in this layout (`OpTypeRuntimeArray`).
- `explicit` structs get `OpMemberDecorate Offset` from `Member.offset`, with `ColMajor` and `MatrixStride` (the column vector's alignment: 8 for two-row `f32` matrices, else 16; 4 and 8 for `f16`) on every member whose type is a matrix or an array (at any depth) of matrices.
- `f16` is `OpTypeFloat 16`; its constants are one word, the 16 bits low and the high half zero. A conversion between `f32` and `f16` is `OpFConvert` (an `f16` reaches an integer through `f32`, as lowering writes it), and the built-in functions are the `GLSL.std.450` instructions of `f32` on the 16-bit type (N12).
- `i64` and `u64` are `OpTypeInt 64 1` and `OpTypeInt 64 0`; a constant is two words, the low one first. A width change is `OpSConvert` (for a signed operand, whatever the result's signedness, and the result may be unsigned) or, for an unsigned operand, `OpUConvert`, which wants an unsigned result, followed by `OpBitcast` when the result is signed; the same width is `OpBitcast`. A conversion with a float is the usual `OpConvert*`, and a shift's amount stays the `u32` it is (lowering masks it with 63). An atomic of a 64-bit integer is the same `OpAtomic*` instruction on the 64-bit type (N14b).
- `block` is `explicit` plus `Block`. It exists because a struct can be a buffer's root and also be nested inside another buffer, and `Block` must not be nested.
- `plain` types carry no layout decorations. Every value outside a buffer uses them: locals, privates, workgroup variables, parameters, results, constants and IO.
- Storage classes: `uniform` uses `Uniform`, `storage` uses `StorageBuffer` (core in 1.3), handle uses `UniformConstant`.
  - A struct store type is the root itself, in `block` layout.
  - Any other store type is wrapped in a `block` struct `{ T }` at offset 0. That struct's member gets `ColMajor`/`MatrixStride` when `T` holds matrices.
  - `global_ptr` of a wrapped global is `OpAccessChain %var %uint_0`, so the IR never sees the wrapper.
- Pointer types are interned by `(storage class, type id)`, and function types by `(result, params)`.
- Values carry the layout of their source. A load from a buffer yields `explicit`/`block` aggregates; everything else is `plain`.
  - Where a value meets a different layout (a `store` through a pointer of another layout, a `call` argument, `return`, a `compose` part, a spilled `access` base), the emitter converts it at the use. It rebuilds the value recursively with `OpCompositeExtract` and `OpCompositeConstruct`, because SPIR-V 1.3 has no `OpCopyLogical`.
  - Only arrays and structs ever convert. Constants are interned directly in the layout a use asks for, so they never need a conversion.

### Constants and globals

- Constants are interned by `(type id, value)`:
  - `OpConstantTrue`/`OpConstantFalse` for bools;
  - `OpConstant` for scalars (f32 as its bits, i32 as two's complement);
  - `OpConstantComposite` for composites, with a `splat` expanded to repeated element ids.
- An IR `constant` instruction emits nothing; its value id is the interned constant.
- Global variables, in their storage class:
  - `private`: the plain type, initialized with the interned `init` constant.
  - `workgroup`: the plain type, initialized with `OpConstantNull`, which needs `shaderZeroInitializeWorkgroupMemory` (none in the Vulkan 1.1 module, below).
  - `uniform` and `storage`: the `block` root, with `DescriptorSet` = `@group` and `Binding` = `@binding`. Storage `read` adds `NonWritable` on the variable.
  - Handles: the image or sampler type, with set and binding. A storage texture adds `NonReadable` for `write` and `NonWritable` for `read`; `read_write` gets neither.

### Entry points

One wrapper per entry point: `void()`, named in `OpEntryPoint` by the WGSL name and listing its own Input and Output variables (SPIR-V 1.3 lists only those). Each entry point gets its own IO variables.

- The wrapper loads every Input variable, builds each struct parameter with `OpCompositeConstruct` from its members in member order (`Io.member`), calls the WGSL function, takes the result apart with `OpCompositeExtract`, and stores each Output variable.
- A location variable gets `Location n`. Vertex outputs and fragment inputs also get their interpolation decorations: `linear` is `NoPerspective`, `flat` is `Flat`, `centroid` sampling is `Centroid` and `sample` sampling is `Sample`, while `perspective` and `center` add nothing. Vertex inputs and fragment outputs get none, as Vulkan requires (VUID 06201/06202).
- `@invariant` is `Invariant` on a vertex output, and is dropped on a fragment input.
- Integer fragment inputs get `Flat`. The front end guarantees `flat` for locations; the emitter adds it to the integer builtins `sample_index` and `sample_mask`, as Tint does. spirv-val requires it on `sample_index` (VUID-StandaloneSpirv-Flat-04744, which covers integer scalars and vectors) and allows it on `sample_mask`, an array.

| WGSL builtin | Stage, direction | SPIR-V | Notes |
|---|---|---|---|
| `position` | vertex out | `Position` | |
| `position` | fragment in | `FragCoord` | |
| `vertex_index`, `instance_index` | vertex in | `VertexIndex`, `InstanceIndex` | |
| `front_facing` | fragment in | `FrontFacing` (bool) | |
| `frag_depth` | fragment out | `FragDepth` | execution mode `DepthReplacing` |
| `sample_index` | fragment in | `SampleId` | capability `SampleRateShading` |
| `sample_mask` | fragment in/out | `SampleMask`, type `array<u32, 1>` | the wrapper loads or stores element 0 through `OpAccessChain` |
| `local_invocation_id`, `local_invocation_index`, `global_invocation_id`, `workgroup_id`, `num_workgroups` | compute in | same names | |
| `clip_distances` | vertex out | `ClipDistance`, type `array<f32, N>` | capability `ClipDistance` (N11) |

Execution modes: `OriginUpperLeft` on every fragment entry point (plus `DepthReplacing` as above), and `LocalSize x y z` on compute. No y flip and no depth remap: the port sets negative-height viewports, and both APIs use z in [0, 1].

### Functions and instructions

- Each reachable IR function becomes `OpFunction` with `OpFunctionParameter`s of plain types. Function control is `None`.
- Its body is written to a scratch buffer while the emitter collects the function's `Function`-storage variables: the IR locals plus one spill variable per spilled `access`. Then come the label, every `OpVariable`, and the body, because variables must open the first block.
- IR locals have no initializer; their first `store` initializes them. Each IR instruction maps to at most a few SPIR-V instructions, and an `InstId → id` table per function resolves operands.

| IR | SPIR-V |
|---|---|
| `param n` | the n-th `OpFunctionParameter` |
| `global_ptr`, `local_ptr` | the variable (wrapped buffers: `OpAccessChain` to member 0) |
| `load`, `store` | `OpLoad`, `OpStore` (value converted to the pointee's layout) |
| `access` on a pointer / `access_const` on a pointer | `OpAccessChain` (struct indices as `u32` constants) |
| `access` on a vector value | `OpVectorExtractDynamic` |
| `access` with `spill` | store the (plain) base to its spill variable, `OpAccessChain`, `OpLoad` |
| `access_const` on a value | `OpCompositeExtract` |
| `swizzle` | `OpVectorShuffle base base comps` |
| `splat`, `compose` | `OpCompositeConstruct` (vector parts may be vectors) |
| `convert` | f32←i32 `OpConvertSToF`, ←u32 `OpConvertUToF`; i32←f32 `OpConvertFToS`, u32←f32 `OpConvertFToU`; i32↔u32 `OpBitcast`; bool←int `OpINotEqual` 0; bool←f32 `OpFUnordNotEqual` 0.0 (NaN is true); int/f32←bool `OpSelect` of 1 and 0 (splat constants for vectors) |
| `unary` | `-` `OpSNegate`/`OpFNegate`, `!` `OpLogicalNot`, `~` `OpNot` |
| `select` | `OpSelect cond if_true if_false` |
| `call` | `OpFunctionCall` (aggregate arguments converted to plain) |
| `return` | `OpReturn`/`OpReturnValue` (value converted to plain) |
| `discard` | `OpDemoteToHelperInvocationEXT`; execution continues (the Vulkan 1.1 module, below, sets a flag instead) |
| `barrier` | `OpControlBarrier` with execution and memory scope `Workgroup` and semantics `AcquireRelease` plus `WorkgroupMemory` (`workgroupBarrier`, and the ones `workgroupUniformLoad` and `workgroup_init.zeroWorkgroup` add), `UniformMemory` (`storageBarrier`) or `ImageMemory` (`textureBarrier`) |
| `atomic` | `OpAtomic*` (`Load`, `Store`, `Exchange`, `CompareExchange`, `IAdd`, `ISub`, `S`/`UMin`, `S`/`UMax`, `And`, `Or`, `Xor`), Relaxed, at scope `Workgroup` for workgroup memory and `Device` for a buffer; the 1.1 path guards a buffer write with the discard flag (below) |
| `subgroup` | `OpGroupNonUniform*` at scope `Subgroup`, with its capability (`d3d12-backend.md` and `native-features.md`, N13) |

`binary`, by operand type (`S` signed, `U` unsigned, `F` float):

| op | int | float | bool |
|---|---|---|---|
| `add` `sub` | `OpIAdd` `OpISub` | `OpFAdd` `OpFSub`; matrices column by column (`OpCompositeExtract`, op, `OpCompositeConstruct`) | |
| `mul` | `OpIMul` | `OpFMul`; `mat*vec` `OpMatrixTimesVector`, `vec*mat` `OpVectorTimesMatrix`, `mat*mat` `OpMatrixTimesMatrix`, `mat*scalar` and `scalar*mat` `OpMatrixTimesScalar` (matrix operand first) | |
| `div` | `OpSDiv` `OpUDiv` | `OpFDiv` | |
| `rem` | `OpSRem` `OpUMod` | `OpFRem` (truncated, as WGSL's `%`) | |
| `bit_and` `bit_or` `bit_xor` | `OpBitwiseAnd` `Or` `Xor` | | `OpLogicalAnd` `OpLogicalOr` |
| `shl` `shr` | `OpShiftLeftLogical`; `shr` `OpShiftRightArithmetic` (S) `OpShiftRightLogical` (U) | | |
| `eq` `ne` | `OpIEqual` `OpINotEqual` | `OpFOrdEqual` `OpFUnordNotEqual` | `OpLogicalEqual` `OpLogicalNotEqual` |
| `lt` `le` `gt` `ge` | `OpSLessThan`… / `OpULessThan`… | `OpFOrdLessThan`… | |

Lowering has already made division, remainder, shifts, float-to-int conversions and non-buffer dynamic indexes defined (`ir.zig`), so every row is the plain instruction. Buffer and texture bounds rely on `robustBufferAccess` and `robustImageAccess` (the Vulkan 1.1 module bounds texel access itself).

`builtin` (`G.` is `OpExtInst` on `GLSL.std.450`; `F`/`S`/`U` by component type):

| IR | SPIR-V |
|---|---|
| `abs` | `G.FAbs`, `G.SAbs`; on u32 the operand itself |
| `atan2` `cos` `cosh` `sin` `exp` `log` `pow` `sqrt` `inverseSqrt` `floor` `fract` | `G.Atan2` `G.Cos` `G.Cosh` `G.Sin` `G.Exp` `G.Log` `G.Pow` `G.Sqrt` `G.InverseSqrt` `G.Floor` `G.Fract` |
| `round` | `G.RoundEven` |
| `min` `max` | `G.FMin`/`G.SMin`/`G.UMin`, `G.FMax`/`G.SMax`/`G.UMax` |
| `clamp(e, lo, hi)` | `min(max(e, lo), hi)` with the two rows above (WGSL's definition; `G.FClamp` is undefined for `lo > hi`) |
| `mix` `smoothstep` `step` | `G.FMix` `G.SmoothStep` `G.Step` |
| `cross` `length` `normalize` `reflect` | `G.Cross` `G.Length` `G.Normalize` `G.Reflect` |
| `dot` | float: `OpDot`; integer: `OpIMul`, then `OpIAdd` over the extracted components |
| `fwidth` | `OpFwidth` |
| `arrayLength` | `OpArrayLength %u32 %var m`. The operand is matched in the IR, not the emitted ids: `global_ptr` of a wrapped runtime array gives `(var, 0)`, `access_const(global_ptr(struct), last)` gives `(var, last)` |

### Control flow

Structured as Tint and naga emit it. No liveness analysis is needed.

- `if`: `OpSelectionMerge %merge None`, `OpBranchConditional %cond %then %else`. Both arms always get a block, and an arm whose last instruction is not a terminator ends with `OpBranch %merge`. Code after the `if` goes in `%merge`.
- `loop`:
  - The current block does `OpBranch %header`.
  - `%header` holds only `OpLoopMerge %merge %continue None` and `OpBranch %body`.
  - The body falls through with `OpBranch %continue`.
  - `%continue` holds the `continuing` block and `OpBranch %header`.
  - `break` is `OpBranch` to the innermost loop's merge, `continue` to its continue target.
  - A `for`'s exit test is an `if` holding a `break`, which is a valid break from a selection nested in a loop.
- A block left open at the end of a function ends with `OpUnreachable`. Lowering ends every void function with a return, so only a function with a result gets there: the front end proved its behavior is {Return}, so the open block is the dead merge after an `if` whose arms both leave. (A loop left only by returning cannot end one: the front end, like naga, wants a return after it.)
- Values never cross into blocks they do not dominate: an IR value is used only later in its own block or in nested ones, and locals are variables. So no `OpPhi` is ever needed.

### Textures

- `texture_2d<T>`: `OpTypeImage T 2D depth=0 arrayed=0 ms=0 sampled=1 Unknown`.
- `texture_storage_2d<F, A>`: `OpTypeImage S 2D 0 0 0 sampled=2 fmt`, where `S` is the format's channel type (f32 for unorm, snorm and float formats, u32 for uint, i32 for sint).
- `sampler`: `OpTypeSampler`.

| IR | SPIR-V |
|---|---|
| `sample`, level `auto` | `OpSampledImage`, `OpImageSampleImplicitLod` |
| `sample`, level `lod` | `OpSampledImage`, `OpImageSampleExplicitLod … Lod %l` |
| `sample` offset | adds `ConstOffset %c` (an interned `vec2<i32>` constant) to the image operands |
| `load_texel`, sampled | `OpImageFetch … Lod %level` |
| `load_texel`, storage | `OpImageRead` |
| `store_texel` | `OpImageWrite` |
| `dimensions`, sampled | `OpImageQuerySizeLod` (level, or constant 0); capability `ImageQuery` |
| `dimensions`, storage | `OpImageQuerySize`; capability `ImageQuery` |

Texel formats map to `ImageFormat` through an exhaustive switch over the front end's texel-format enumerants:

- `rgba8unorm` `Rgba8`, `rgba8snorm` `Rgba8Snorm`, `rgba8uint` `Rgba8ui`, `rgba8sint` `Rgba8i`
- `rgba16uint` `Rgba16ui`, `rgba16sint` `Rgba16i`, `rgba16float` `Rgba16f`
- `r32uint` `R32ui`, `r32sint` `R32i`, `r32float` `R32f`
- `rgba32uint` `Rgba32ui`, `rgba32sint` `Rgba32i`, `rgba32float` `Rgba32f`
- These add `StorageImageExtendedFormats`:
  - `rg32*`: `Rg32ui` `Rg32i` `Rg32f`
  - `r8*`: `R8` `R8Snorm` `R8ui` `R8i`
  - `rg8*`: `Rg8` `Rg8Snorm` `Rg8ui` `Rg8i`
  - `r16*`: `R16ui` `R16i` `R16f`
  - `rg16*`: `Rg16ui` `Rg16i` `Rg16f`
  - `rgb10a2uint` `Rgb10a2ui`, `rgb10a2unorm` `Rgb10A2`, `rg11b10ufloat` `R11fG11fB10f`
- `r16unorm` `R16`, `r16snorm` `R16Snorm`, `rg16unorm` `Rg16`, `rg16snorm` `Rg16Snorm`, `rgba16unorm` `Rgba16`, `rgba16snorm` `Rgba16Snorm` add `StorageImageExtendedFormats` too (the front end accepts them behind the tier1 feature; slice 2 added them so the switch is exhaustive over its formats, and a test pins that).
- `bgra8unorm` (write-only) is `Unknown` plus `StorageImageWriteWithoutFormat`.

The image and `sampler` types and the handle globals are slice 2's (they are globals); slice 5 adds the instructions.

### Capabilities and extensions

- Always: `Shader`.
- Added on first use:
  - `ImageQuery`: `dimensions`.
  - `SampleRateShading`: `sample_index`, or `sample` interpolation.
  - `StorageImageExtendedFormats` and `StorageImageWriteWithoutFormat`: the formats above.
  - `DemoteToHelperInvocationEXT` with `OpExtension "SPV_EXT_demote_to_helper_invocation"`: `discard`.
  - `ClipDistance`: `clip_distances` (N11).
  - `Int64`: any `i64` or `u64` type; `Int64Atomics`: an `atomic<i64>` or `atomic<u64>` (N14b; no extension, the feature is the device's).
  - `Float16`: any `f16` type. `StorageBuffer16BitAccess`: a storage buffer holding `f16`; `UniformAndStorageBuffer16BitAccess`: a uniform buffer holding it; An `f16` location needs no capability: it is an f32 `Input` or `Output`, converted by the wrapper with `OpFConvert`, which keeps `shader_f16` off `storageInputOutput16`, lavapipe's gap. All core in SPIR-V 1.3, so on both paths with no `OpExtension` (N12).
- A fragment output with `@blend_src(i)` is decorated `Index i` beside its `Location 0` (N11).
- Nothing else.

### What the port's device must enable (for `vulkan-backend.md` slice b)

The SPIR-V above is only valid with these device features:

- Required for adapter acceptance and enabled: `robustBufferAccess` and `uniformBufferStandardLayout` (the latter lets `mat2x2` in a uniform use column stride 8; the Vulkan 1.1 module, below, does without it).
- Enabled; all three are mandatory in Vulkan 1.3: `robustImageAccess`, `shaderDemoteToHelperInvocation`, `shaderZeroInitializeWorkgroupMemory`.
- Enabled when the device has them; a pipeline whose module needs a missing one is a validation error at pipeline creation: `shaderStorageImageExtendedFormats`, `shaderStorageImageWriteWithoutFormat`, `sampleRateShading`.
- Enabled only on a device asked for `shader_f16`, which a module with `f16` requires: `shaderFloat16`, `storageBuffer16BitAccess`, `uniformAndStorageBuffer16BitAccess` (`VkPhysicalDeviceVulkan11Features` and `VkPhysicalDeviceVulkan12Features` on the 1.3 path; `VkPhysicalDevice16BitStorageFeatures` and, with `VK_KHR_shader_float16_int8` below Vulkan 1.2, `VkPhysicalDeviceShaderFloat16Int8Features` on the 1.1 path).
- Enabled only on a device asked for `shader_int64`, which a module with `i64` or `u64` requires: `shaderInt64`; and for `shader_int64_atomics`: `shaderBufferInt64Atomics` and `shaderSharedInt64Atomics` (`VkPhysicalDeviceVulkan12Features` on the 1.3 path; `VkPhysicalDeviceShaderAtomicInt64Features` with `VK_KHR_shader_atomic_int64` below Vulkan 1.2 on the 1.1 path).

### The Vulkan 1.1 module

The port's Vulkan 1.1 path (`android.md`, G5) has none of the three Vulkan 1.3 features above and enables no extension, so `Options.vulkan_1_1` writes a module that needs none of them. A module it changes nothing in is the other one word for word.

- `discard` sets a `Private` bool, `wgz_discarded`, as Tint does without demote. A store to a `storage` buffer, a buffer atomic that writes (its result joined with a null by `OpPhi` when it does not run) and a texel write run in a selection on its negation; the fragment entry point's wrapper, after the call, ends with `OpKill` when it is set, before writing the outputs. The invocation computes on as a helper would, so derivatives after a `discard` are WGSL's: the acid tile `core/discard_derivatives` matches the reference bitwise on both paths. `OpKill` at the `discard`, which the plan named, leaves the rest of the quad's derivatives undefined on hardware that ends the lane, so it is not used.
- Workgroup memory: `workgroup_init.zeroWorkgroup` runs before the walk, and workgroup variables have no initializer.
- Texel bounds. `VK_EXT_image_robustness` is an extension, and refusing devices without it would refuse the path, so the module bounds texel access itself, as Tint's robustness transform does: `textureLoad` clamps the level below `OpImageQueryLevels` and the coordinates below the size at that level (`UMin`; a negative `i32` coordinate, bit-cast to `u32`, clamps to the last texel, which WGSL allows), and `textureStore` writes only when every coordinate is below the size (`OpULessThan`, `OpAll`).
- Uniform layout. Vulkan 1.1 has no `uniformBufferStandardLayout`, and its extended uniform layout puts a matrix's columns 16 bytes apart, where WGSL puts a two-row matrix's (`matCx2`) 8 apart and an `f16` matrix's 4 or 8. A uniform buffer holding one is laid out in `Layout.uniform` (and `uniform_block`): such a matrix is its column vectors, members of the struct that holds it at WGSL's offsets, or of a struct of their own (`columnsType`) as an array element; any other type there is `explicit` as before, so the buffer's bytes are WGSL's. A pointer that reaches such a matrix has no SPIR-V pointer, so it is read there, column by column (`Val.loaded`; a uniform buffer does not change while the shader runs), and accesses through it take parts of the value, a column at a dynamic index chosen with `OpSelect` among the columns. A load of a larger value is read in the extended layout and rebuilt plain (`fromUniform`).
- The reflection is the source module's, shared by both.
- The shader build step writes it where it differs: as `ShaderCode.spirv_1_1` behind `abi.spirv_1_1` (a port build on Android, or a test build), and as `ShaderCode.spirv` itself behind `abi.spirv_is_1_1` (wgpu-native, whose naga has no demote and refuses the workgroup initializer, as the Measured facts and "Execution testing" record). So wgz's own set may hold `discard` and workgroup memory, and a wgpu-native SPIR-V build runs them.

## Reflection and ABI

`src/port/shader_abi.zig` is a module of its own (`shader_abi`, importing `c` and `wgz_options`), imported by wgz, the port and every generated shader module. It cannot sit in the wgz or port module tree: a file may belong to only one module of a compilation, and three different modules need it. It supersedes the version-1 sketch in `vulkan-backend.md`, "Shaders" only in splitting `WgzIo.interpolation` into two fields.

```zig
pub const c = @import("c");
pub const Format = enum { wgsl, spirv };
pub const format: Format = @import("wgz_options").shader_format;
/// What a shader module is made from. Generated by the shader build step; in a SPIR-V build there is no way to write one by hand.
pub const ShaderCode = switch (format) {
    .wgsl => struct { wgsl: []const u8 },
    .spirv => struct { spirv: []const u32, reflection: *const WgzShaderReflection },
};
pub const s_type_reflection: c.WGPUSType = 0x7A47_0001;
pub const WgzShaderReflection = extern struct { chain: c.WGPUChainedStruct, version: u32, entry_point_count: u32, entry_points: [*]const WgzEntryPoint };
pub const WgzEntryPoint = extern struct {
    name: c.WGPUStringView, stage: c.WGPUShaderStage, workgroup_size: [3]u32,
    resource_count: u32, resources: [*]const WgzResource,
    input_count: u32, inputs: [*]const WgzIo,
    output_count: u32, outputs: [*]const WgzIo,
    pair_count: u32, pairs: [*]const WgzSamplePair,
};
/// A texture and a sampler the entry point passes to one sampling builtin, each by group and binding.
pub const WgzSamplePair = extern struct { texture_group: u32, texture_binding: u32, sampler_group: u32, sampler_binding: u32 };
pub const ResourceKind = enum(u32) { uniform_buffer, storage_buffer, read_only_storage_buffer, filtering_sampler, comparison_sampler, sampled_texture, storage_texture };
pub const WgzResource = extern struct {
    group: u32, binding: u32, kind: ResourceKind, min_binding_size: u64,
    sample_type: c.WGPUTextureSampleType, view_dimension: c.WGPUTextureViewDimension, multisampled: u32,
    storage_format: c.WGPUTextureFormat, storage_access: c.WGPUStorageTextureAccess,
};
pub const Scalar = enum(u32) { f32, i32, u32 };
pub const Interpolation = enum(u32) { perspective, linear, flat };
pub const Sampling = enum(u32) { center, centroid, sample, first, either };
pub const WgzIo = extern struct { location: u32, scalar: Scalar, components: u32, interpolation: Interpolation, sampling: Sampling };
```

- `version` is 2, and the port rejects any other value with a validation error. Version 2 (Vulkan slice c4) added `pairs`, which the pipeline-time check of a filtering sampler against an `unfilterable-float` texture needs.
- Empty lists are non-null pointers to empty arrays, and unused fields are zero (`Undefined`).
- `workgroup_size` is all zeros except for compute.
- `reflect.zig` builds these values from the IR as host Zig data, and the build tool writes them out as Zig source:
  - `resources` is `EntryPoint.resources` in global order.
  - Kinds: `uniform` is `uniform_buffer`. `storage` is `read_only_storage_buffer` when `read` and `storage_buffer` when `read_write`. A `sampler` is `filtering_sampler`; the front end has no comparison samplers.
  - A `texture_2d<f32|i32|u32>` is `sampled_texture` with sample type `Float`, `Sint` or `Uint`, view dimension `2D` and `multisampled` 0. An `f32` texture the entry point never passes to a sampling builtin (directly or through calls and parameters) is `UnfilterableFloat`, as WebGPU's default layout and wgpu derive it.
  - A storage texture gets its format and access, and view dimension `2D`.
  - `pairs` lists each texture and sampler the entry point passes to one sampling builtin (`textureSample*`), through calls and parameters, once each in order of first use. A pair whose texture or sampler is a function value that is no global's load is left out.
  - `min_binding_size` is `pool.sizeOf(store type)`; a runtime array counts one element.
  - `count` (version 6) is a binding array's element count, 1 for any other resource; a binding array is otherwise reflected as its element.
  - `inputs` and `outputs` are the location IO only, in IO order.
  - `inter_stage_builtins` (version 5) is a bit set (`InterStageBuiltin`) of the WebGPU Inter-Stage Builtins among the inputs (`front_facing`, `sample_index`, `sample_mask`, `subgroup_invocation_id`, `subgroup_size`; `primitive_index` has a bit for its slice). Pipeline creation counts each against `maxInterStageShaderVariables` with the fragment inputs, as "validating inter-stage interfaces" does.
- A test pins the extern layouts (`@sizeOf`, `@offsetOf`) against hand-computed values (`WgzEntryPoint` is 96 bytes, `WgzSamplePair` 16).

### gpu.zig

```zig
pub const ShaderCode = shader_abi.ShaderCode;
pub const ShaderModuleDescriptor = struct { label: ?[]const u8 = null, code: ShaderCode };
```

- `createShaderModule` chains `WGPUShaderSourceWGSL` in a `wgsl` build.
- In a `spirv` build it chains `WGPUShaderSourceSPIRV { codeSize = words, code }` with `chain.next = &code.reflection.chain`. That works for both the port and wgpu-native.
- In a `spirv` build `ShaderCode` has no `wgsl` field, so passing shader text is a compile error (`no field named 'wgsl'`), and the doc comment says why. That is the rule "runtime WGSL is a build error in a port build", enforced by the type.
- wasm builds are always `wgsl`, and the JS shim is unchanged.

`wgz_options` gains `shader_format`, set by `-Dshader-format=auto|wgsl|spirv` (default `auto`):

- `auto` is `spirv` for a port build and `wgsl` otherwise.
- `wgsl` with `-Dgpu-impl=port` is a configure error.
- wasm forces `wgsl`.
- `spirv` with wgpu-native is the differential configuration under "Execution testing".

## Build helper

The front end cannot run at comptime: Zig 0.17 has no comptime allocator, and the front end is arena-based. So the composed text has to leave the consumer's compilation, and the Zig that composes it is kept as it is. A consumer puts its shaders in a **shader set**: one Zig file whose `pub` declarations of byte-string type (anything coercing to `[]const u8`) are the shaders, composed with `++`, `comptimePrint` and `@embedFile` exactly as today. Its import closure must build for the host: `std`, std-only files it imports, and modules passed in `imports`, but not `wgz`. Non-string `pub` declarations (constants the Zig side shares) are ignored, and fragments that are not shaders are not `pub`.

```zig
// consumer build.zig
const wgz_build = @import("wgz");
const shaders = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = b.path("src/shaders.zig") });
mod.addImport("shaders", shaders);
// consumer code
const module = try device.createShaderModule(.{ .label = "line layer", .code = shaders.line });
```

```zig
pub const ShaderSet = struct { root: std.Build.LazyPath, imports: []const std.Build.Module.Import = &.{} };
/// The generated module for `set`, in the shader format of the wgz dependency `dep_name` built with `args` (pass the same
/// args as for the `wgz` module). Propagates `error.LazyDependencyNeeded` like `dependencyModule`.
pub fn shaderModule(b: *std.Build, dep_name: []const u8, args: anytype, set: ShaderSet) !*std.Build.Module;
```

- Configuration: wgz's `build` records `{ format, abi: *Module, debug_names }` for the exported `wgz` module in a module-level map keyed by its `*std.Build`. `shaderModule` resolves the dependency (`dependencyLazy`, propagating `LazyDependencyNeeded`) and looks up `dep.builder`, so the format always matches the wgz module the consumer links. If the lookup misses, it panics naming wgz's `build`.
- Dump: a host executable, Debug. Its root is wgz's `src/build/shader_dump.zig`, with the consumer's set as import `shader_set` plus `set.imports`. It iterates `@typeInfo(shader_set).@"struct".decl_names`. Run with `<format> <out dir>`, it writes:
  - `<name>.wgsl` for each shader, and `manifest` (names in declaration order);
  - `texts.zig` (name, `@embedFile` text pairs; wgz's own tests use it);
  - in `wgsl` format, also `shaders.zig`: `pub const <name>: abi.ShaderCode = .{ .wgsl = @embedFile("<name>.wgsl") };` per shader.

  A `wgsl` build therefore never builds the front end.
- Compile (`spirv` format): a host executable, ReleaseSafe, from `src/build/wgsl_compile.zig` (grown from `wgsl_check.zig`; imports `wgsl`). Run with `--dump <dir> --out <dir> [--no-debug-names]`.
  - It compiles every manifest entry with `Source.path` set to the dumped file's absolute path, emits SPIR-V, and writes `shaders.zig`. That file holds each module's words as a `[_]u32{…}` literal (target endianness for free) and its reflection as `abi.WgzShaderReflection` constants, using `abi.c.WGPU…` names for the enum values.
  - On any error it renders every failing shader's diagnostics, each prefixed with `shader '<name>' of <set root>:`, and exits 1. The positions are in the dumped text, which is the composed text the browser would see.
- The module is `b.createModule(.{ .root_source_file = <dir>/shaders.zig, .imports = &.{.{ .name = "shader_abi", .module = cfg.abi }} })`. Unreferenced declarations are never analysed, so unused shaders cost the binary nothing.
- Caching: a change to the set or its imports changes the dump executable, which reruns the dump, whose output directory feeds the compile run.
- wgz itself: `createWgz` gives the `wgz` module `shader_abi` and `wgz_shaders` (wgz's own set, `src/shaders.zig`) through the same internal function. When wgz is the root package, the test modules also get `wgz_shader_texts` (the dump's `texts.zig`).

### Consumer migrations

wgz (part of slice 6):

- `src/shaders.zig` holds every native-run shader:
  - `gpu_tests.zig`'s triangle, uniform, compute round trip, MSAA, reversed-Z and stencil shaders;
  - `fault_tests.zig`'s `tiny_wgsl`;
  - all of `acid.zig`'s, including `prelude`, `replaceAll` and `depthShader` (private), with `pub const depth_near = depthShader("0.3", "0.7")` and `depth_far = depthShader("0.7", "0.3")`.
- The runtime-formatted test becomes comptime: `pub const storage_r32float = storageWrite("r32float", "vec4f(f32(id.x) + f32(id.y) * 100.0, 0.0, 0.0, 0.0)")` and `storage_r8unorm` likewise, where `storageWrite` is a private comptime `comptimePrint` of today's template. `storageTextureRun` then takes a `gpu.ShaderCode`. No route is needed for runtime text: all of it was comptime-known.
- Call sites use `.code = wgz_shaders.x`. `acid.Recorder.shader` and `drawSampled` take `gpu.ShaderCode`.
- `wasm_check.zig` and `web/demo/main.zig` are wasm-only and write `.code = .{ .wgsl = … }` directly.
- `golden.zig` takes its texts from `wgz_shader_texts` instead of scanning `acid.zig`, which fixes today's `unresolved value 'NEAR_Z'` golden.

A2, to do in A2's repository after `run/sync-vendored.sh wgz`:

- Add `mapper/src/shaders.zig`. Private: `prelude = @embedFile("proj/morph.wgsl")`, `hillshade_math` (from `terrain/hillshade.zig` `wgsl_math`) and `mesh_inputs` (from `tiles/mesh.zig` `wgsl_inputs`). `pub`:
  - every shader now in `layers/{line,label,pin,sprite,extrude}.zig`, `terrain/elevation.zig`, `tiles/{imagery,mipgen}.zig` and `analysis/viewshed_gpu.zig` (`compute_wgsl`, `overlay_wgsl`);
  - the test shaders of `map_tests.zig` and `proj/proj_gpu_tests.zig`;
  - `teardrop_head_ratio: f32 = 2.2`, which `pin.zig` re-exports (`pub const teardrop_head_ratio = @import("../shaders.zig").teardrop_head_ratio;`), so the Zig geometry and `TEAR_K` keep one source.
- Delete the moved constants (`proj.shader_prelude`, `hillshade.wgsl_math`, `mesh.wgsl_inputs`) from their modules. `hillshade.zig`'s comment that the WGSL mirrors `shadeBaked` moves with it.
- `mapper/build.zig` `createMapper`: `mod.addImport("mapper_shaders", try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = b.path("src/shaders.zig") }))` with the args it already passes to `dependencyModule`, and the same for the test and determinism modules that create shaders.
- Call sites: `.wgsl = shader_src` becomes `.code = mapper_shaders.<name>`.

guitar-tutor (by path, breaks at the same change): an `engine/src/shaders.zig` with `pub const renderer = @embedFile("renderer.wgsl"); pub const scene = @embedFile("scene.wgsl");`, one `shaderModule` call, and `.code =` at its call sites.

## Validating the output

SPIRV-Tools is built from source as a pinned lazy dependency, for wgz's dev steps only.

- Why not a Zig-side structural validator:
  - spirv-val's value is the Vulkan environment rules (built-in VUIDs, interface and layout rules with `--uniform-buffer-standard-layout`, structured control flow, capability and extension checks), about 55 files of upstream rules. A Zig reimplementation would encode the emitter authors' reading of the same specs, so it would miss exactly the misunderstandings a validator exists to catch.
  - The encoding-level mistakes a structural check would find are already caught by `reader.zig`'s decoding in the unit tests and by naga's parser on the wgpu-native route.
- Consumers never fetch or build it.

The slice (1):

- `build.zig.zon` gets lazy source dependencies `spirv_tools` (the release tag current when the slice lands, tarball pinned by hash) and `spirv_headers` (the commit that tag's `DEPS` names).
- Generated files come from upstream's own scripts, run as `addSystemCommand("python3", …)` steps with the arguments from the pinned `source/CMakeLists.txt` (`ggt.py`, `generate_registry_tables.py`, `update_build_version.py`, `generate_language_headers.py`) into a `WriteFiles` directory. Upstream's generators are authoritative for their own table formats, which change between releases, so they are run rather than ported. A missing `python3` fails the step, naming it.
- A host static library, ReleaseFast, C++17, libc++, built from `SPIRV_SOURCES` and the `val/` list, copied from that CMakeLists into a `build.zig` table. Include paths: `include/`, the source root, the generated directory and SPIRV-Headers' `include/`. Platform defines follow the top-level CMakeLists (`SPIRV_LINUX`).
- `include/spirv-tools/libspirv.h` is translated with the existing `Translator` as `spirv_tools_c`. `src/port/wgsl/spirv_tools.zig` wraps it:
  - `validate(words) !?Diagnostic`: `SPV_ENV_VULKAN_1_3` with `spvValidatorOptionsSetUniformBufferStandardLayout`;
  - `disassemble(words) ![]u8`: `spvBinaryToText`, no friendly names, no header;
  - `assemble(text) ![]u32`: for fixtures.
- `src/port/wgsl/spirv_val_tests.zig` is the root of its own host test module, so the wgz module never links C++. It is linked with the library, imports `wgsl_cases` and `wgz_shader_texts`, joins `test` and the coverage run, and runs:
  - the grammar check of `spec.zig`;
  - every accept case and corpus file and every `wgz_shaders` entry: compile, emit, `validate`;
  - goldens: `spirv/golden/<name>.spvasm` (disassembly) for `cases/lower` and `wgz_shaders`, rewritten only by `zig build spirv-golden`.
- `zig build spirv -- file.wgsl…` prints the disassembly and the spirv-val verdict, the emitter's counterpart of `wgsl-check`.

Fallback, if the library cannot be built with Zig 0.17's clang on the Linux host, or the generators need more than the Python standard library:

- Validation rests on naga: the `spirv_naga_tests` check below covers every accept case, and the differential suite runs every wgz shader through it.
- From slice b on, the Vulkan driver itself (lavapipe and the Arc) also consumes every module.
- Goldens use a Zig disassembler (`spirv/dis.zig`) printing opcode and enum names from `spec.zig`.
- The emitter slices proceed. The task records the gap, and spirv-val returns when the build problem is solved.

## Execution testing

wgz's default build can consume emitted SPIR-V today (see the measured facts), which gives three oracles before Vulkan slice b exists.

- `src/spirv_naga_tests.zig` (not under `src/port/wgsl/`: a file there that imports `gpu.zig` breaks the host `wgsl` module, whose root is `wgsl.zig`, because the compiler resolves a file import's module path before analysis), in the wgz test module from slice 2 on, checks naga's acceptance:
  - Every accept case is compiled, emitted and passed through `c.wgpuDeviceCreateShaderModule` with a `WGPUShaderSourceSPIRV` on the headless device. A captured error fails the test.
  - Modules containing `discard` are expected to fail with naga's `unsupported capability DemoteToHelperInvocation` (it checks the capability before the extension). That assertion turns red when a wgpu-native bump adds it.
  - Any other naga rejection of a module spirv-val accepts is listed in the test with the reason, never worked around in the emitter. The test also asserts that naga still refuses it. Slice 2 found one: `SampleMask`, in either direction (naga's validator wants its own `u32` built-in type for an input; its SPIR-V front end keeps the array's zero initializer on an output it retyped), so `interface/accept_all_builtins` is listed and a shader that uses `sample_mask` cannot take the naga route.
  - A second finding: naga refuses the `OpConstantNull` initializer of a `Workgroup` variable ("Initializer can't be used with address space WorkGroup"), which Vulkan needs for WGSL's zero-initialized workgroup memory. The emitter keeps it, since the port is the product, so a module that reaches a workgroup variable cannot take the naga route either; `interface/accept_workgroup_memory_in_compute` and `lower/workgroup_variables` reach one since slice 3 and are listed, and a test pins the refusal. The differential suite (slice 6/7) and the execution harness therefore cannot run `sample_mask` or workgroup-memory shaders through our SPIR-V on wgpu-native; wgz's own shaders use neither, and slice 7 decides whether a `Options` switch that omits the initializer (naga leaves such memory uninitialized) is worth having for A2's.
  - `Rig.check` returns `check.types`' verdict and naga's: spirv-val's runs over the same cases and samples in `spirv_val_tests.zig`, since the wgz module never links C++.
  - It skips itself when `gpu.impl == .port`.
- The execution harness, `src/spirv_exec_tests.zig` (slice 3; beside the naga runner for the same reason):
  - The IR interpreter moves from `ir_interp_tests.zig` to `ir_interp.zig`, so the harness can call it.
  - For every `// run` line of the `cases/lower` and `cases/exec` files whose function takes and returns host-shareable values (bools travel as `u32`, converted in the wrapper), the harness appends a compute entry point:
    - `var<storage, read> wgz_in: array<In>`, where `In` is a struct of the parameters;
    - `var<storage, read_write> wgz_out: array<R>`;
    - `@compute @workgroup_size(1) fn wgz_exec(@builtin(global_invocation_id) id: vec3u) { wgz_out[id.x] = f(wgz_in[id.x].a, …); }`, dispatched once per run line.
  - Inputs and outputs are packed with the layouts from the IR's pool.
  - Each batch runs three ways: WGSL through naga, the emitted SPIR-V through naga's spv-in, and the interpreter. Integers and bools must agree exactly. Floats must agree within 2 ULP between the two GPU paths and within the run line's tolerance (1e-5) against the interpreter and the expected value.
  - In a port build the WGSL leg is skipped, and the harness's tests sit in `skips.zig` under slice b until the port creates shader modules.
  - `cases/exec/` is a new live case phase of accept cases with run lines only. It covers every `BinaryOp` over each type variant, every `BuiltinFn` overload, conversions at the saturation and NaN edges, the lowered division and shift guards, matrix products and `mat ± mat`, the int `dot`, and dynamic indexes with spills. They pass `wgsl-oracle` like every case.
- The differential suite (slice 6): `zig build test -Dshader-format=spirv` runs all of wgz's tests and acid scenes on wgpu-native with every shader as our SPIR-V. They are compared against the same expected values and acid references as the WGSL run, on lavapipe and, with `test-windows -Dshader-format=spirv`, on D3D12 through naga's HLSL back end. `zig build test` includes the host run as step `spirv-native-test`. Texture sampling, render pipelines, MSAA and depth/stencil are all exercised there before the port has them.

## Slices

Each slice lands with its tests written first, and with `zig build test`, `test -Dgpu-impl=port`, `check-style` and `tools/coverage.sh --check` passing. `error.NotYetEmitted` covered IR operations no landed slice emitted until slices 4 and 5 merged, which deleted it and its counting.

1. **SPIRV-Tools from source.** Everything under "Validating the output" except the emitter-dependent tests.
   - Acceptance:
     - A hand-written `.spvasm` fixture of a minimal compute shader assembles and validates clean.
     - A fixture missing `Block` on a storage buffer struct fails with spirv-val's message.
     - A `mat2x2<f32>` uniform member with `MatrixStride 8` fails without the standard-layout option and passes with it.
     - `zig build spirv` disassembles a fixture.
   - Depends on nothing. Runs in parallel with everything else.
   - On failure, take the fallback and say so on the task.
2. **Builder and module skeleton.** `spec.zig` with its grammar test, `builder.zig`, `reader.zig`, and in `emit.zig`:
   - types, layouts and decorations, constants, globals of every address space;
   - reachable functions with parameters, locals and spill variables;
   - `param`, `global_ptr`, `local_ptr`, `load`, `store`, `access`/`access_const` on pointers, `call`, `return`;
   - entry-point wrappers with all builtins, interpolation, `Invariant`, `sample_mask` and struct flattening; execution modes; the capabilities these need.
   - Also `spirv_naga_tests.zig`.
   - As built: the handle globals and their image types (slice 5 has only the instructions left), `dis.zig` and the goldens (the fallback above), and `NotYetEmitted` for every operation outside the list. Of the accept cases, 131 modules emit and pass naga, 41 stop at `NotYetEmitted`, 5 are excluded for `discard` and 1 is a listed naga refusal (the numbers are printed by the test).
     - Spills are emitted, but every verified spill takes a `min` clamp (slice 3), so no case reaches them yet. Their unit test and the spill sample (`spirv/samples.zig`, which also feeds the naga runner and `golden/samples.spvasm`) drop the clamp with `samples.unclamp` before emitting.
     - `check.zig` checks every `OpAccessChain`, `OpLoad` and `OpStore` type against its operands, over every module the unit tests, the goldens and the naga runner emit: naga rebuilds types from the operands and accepted pointers to the wrong layout of a type.
     - `Flat` on the `SampleId` and `SampleMask` inputs, as Tint writes it: slice 1 found spirv-val requires it on `SampleId` (stripped, VUID-StandaloneSpirv-Flat-04744) and allows it on `SampleMask` (stripped, still valid); a test strips each alone. naga accepts it on `SampleId` (its `SampleMask` refusal is the listed one).
   - Unit tests (via `reader.zig`):
     - a struct used both as a uniform root and as a function value yields a `block` and a `plain` struct;
     - `Offset` and `MatrixStride 8` on a `mat2x2` member;
     - a wrapper struct for `array<u32>`;
     - `NonWritable` on `storage, read`;
     - `Flat` on integer fragment inputs;
     - vertex inputs undecorated;
     - `DepthReplacing` with `frag_depth`;
     - unreachable functions absent;
     - `debug_names` off emits no `OpName`.
   - Validation and goldens for the cases this covers.
   - Depends on 1 (or its fallback) and front-end slice 10 with the review's IR changes.
3. **Expressions and the execution harness.** `swizzle`, `splat`, `compose`, `convert`, `unary`, `binary`, `select`, `builtin`, value `access`/`access_const`, spills and layout conversions. Also `ir_interp.zig`, `spirv_exec_tests.zig` and `cases/exec`.
   - Acceptance: every run line agrees across the three oracles on lavapipe and on D3D12 (`test-windows`); validation clean on every case without control flow or textures.
   - Depends on 2.
   - As built: the naga runner no longer counts a module without an entry point (an empty header) as accepted, and prints them apart (124 of them, every `cases/exec` file among them). Of the modules with one, slice 2 accepted 19 with 41 `NotYetEmitted`; slice 3 accepts 25 with 33, the other two being listed workgroup refusals. The exec modules are judged by the harness, which runs `check.types` on every module it emits, and by goldens (`golden/exec_<name>.spvasm`, every function emitted, as for `cases/lower`). The harness runs 289 lines three ways on both lavapipe and D3D12, and through WGSL and the interpreter only 15 that need control flow and 5 whose SPIR-V naga refuses (below). Validation clean is unchecked until spirv-val lands (slice 1).
     - Spills run on the real IR, with its `min` clamp; `samples.unclamp` is gone.
     - `check.zig` (its entry points renamed `types`, `typesOf`, `expectTypes`) also checks `OpCompositeExtract` result types, `OpCompositeConstruct` constituents, that the operands of the componentwise instructions (arithmetic, bitwise and logical operators, `OpSelect`'s objects, `GLSL.std.450` but `Length`) have the result type, and the shapes of comparisons (bools of the operands' width), conversions (component count), `OpVectorShuffle`, `OpDot` and the matrix products.
     - What the SPIR-V leg cannot see: naga's front end maps `Round` and `RoundEven`, `OpFOrdNotEqual` and `OpFUnordNotEqual`, `FMin` and `NMin` to one operation each, and its back ends may add division and index guards of their own, which would hide a guard the lowering dropped. Those choices rest on the unit tests, `check.zig` and the goldens; the division and shift guards are covered by the interpreter's traps, not by the SPIR-V leg.
     - The harness skips, and counts, lines of cases with `// global` lines, of entry points, of functions without a result, with a value no buffer holds (a bool inside an aggregate), or reaching a bound or workgroup variable; `cases/exec/interpreter_only.wgsl` exercises the last two. Its bindings take the first group the case leaves free. `arrayLength` runs in the interpreter only and `fwidth` (fragment only) not at all; the unit tests pin their instructions.
     - A run line may end its result with `~ TOL`: `atan2` takes WGSL's 4096 ULP, since D3D12 gives 0.7854096 for `atan2(1, 1)`.
     - The interpreter rounded halfway away from zero and took integer `dot` as float; it now rounds to even and wraps, as SPIR-V does.
     - naga's departures, listed in the harness with why and checked to still happen (never worked around): its float-to-integer conversion clamps to 2147483520 and 4294967040 instead of saturating (WGSL leg); its Vulkan back end writes `!=` as `OpFOrdNotEqual`, false for NaN; DXC folds the lowering's `x == x` NaN test on D3D12, so `i32(NaN)` is not 0 on our SPIR-V leg there (a Vulkan driver may fold it too without `SignedZeroInfNanPreserve`; WGSL leaves the result indeterminate, so 0 is only what the interpreter and lavapipe give); and its SPIR-V front end refuses `OpLogicalAnd`/`OpLogicalOr` on bool vectors, which every vector integer division or remainder guard uses, so those functions run without the SPIR-V leg.
     - `Headless` keeps 2048 bytes of an error, since naga names the cause after the first 256.
4. **Control flow.** `if`, `loop`, `break`, `continue`, `return` in any position, the closing `OpUnreachable`, and `discard` as demote with its capability and extension.
   - `cases/exec` gains loops with `break`/`continue`, early returns from loops, and a `discard` case that only the interpreter and validation check.
   - Unit tests: the merge and continue blocks of nested `if`/`loop`, `OpUnreachable` after an `if` whose arms both return, a value function ending in a loop that only returns.
   - Depends on 2 (3 for the harness).
   - As built:
     - Every arm of an `if` gets a block, as above; a terminator in an arm or body leaves its block without the branch to the merge or continue target. `continuing` never leaves (no `break`, `continue` or `return` of its loop reaches it), so its block always branches back.
     - A value function cannot end in a loop: `statements/missing_return_after_loop_that_only_returns` is a reject case, as in naga. Its unit test is instead a loop left only by returning, whose dead merge holds the final return.
     - `check.zig` also checks blocks: one terminator each, as the last instruction before the next label; a merge instruction right before its branch; branch and merge targets that are labels of their function; bool conditions; `OpReturnValue` of the function's result type and `OpReturn` only in a void function.
     - The naga runner's discard exclusion became the assertion that naga refuses the capability. 3 modules are refused so (the other discard modules use textures).
     - `cases/exec/control_flow.wgsl` (25 lines: selections, `&&`/`||` in conditions, `break`, `continue`, a selection in `continuing`, returns from nested loops, a loop with a dead merge) and `cases/exec/discard.wgsl` (entry-point lines, so interpreter and spirv-val only). Both pass `wgsl-oracle` with naga and Tint.
     - The harness has no not-emitted leg any more: a function it runs on the GPU reaches no texture. It runs 329 lines three ways on lavapipe; its floor is 300.
     - spirv-val: 33 case modules valid in Vulkan 1.3, 120 with `Linkage`, 39 not emitted (textures), 2 without IR; 13 `wgz_shaders` entries valid, 6 not emitted (textures). It found no emitter bug.
5. **Textures.** Image and sampler types, the format table, `sample`, `load_texel`, `store_texel`, `dimensions`, and their capabilities.
   - Acceptance:
     - once 3–5 are all in: validation clean on every accept case and corpus file, guitar-tutor's and A2's included;
     - an exec test writes an `r32float` storage texture through the SPIR-V path and compares it with the WGSL path;
     - `bgra8unorm` and an extended format add exactly their capabilities.
   - Depends on 2 (3 for the harness).
6. **Shader sets, the API and the migration, in `wgsl` format.**
   - `shader_abi.zig` (the `ShaderCode` part and `Format`), `wgz_options.shader_format` and `-Dshader-format` (`wgsl` only for now), `gpu.ShaderModuleDescriptor.code`.
   - `src/build/shader_dump.zig`, `shaderModule`, the configuration map.
   - wgz's migration (`src/shaders.zig`, `wgz_shader_texts`, golden via texts).
   - A fixture consumer package under `tests/shader_consumer/` (a `build.zig.zon` with a `.path` dependency on the checkout, a set that `@embedFile`s a file and splices a `comptimePrint` constant) built by a `zig build test` step, proving the one-call path from outside.
   - Behaviour is unchanged: every suite passes as before.
   - Depends on nothing in the emitter. Runs in parallel with 2–5.
7. **SPIR-V format.** `reflect.zig`, the rest of `shader_abi.zig` (extern structs and their layout test), `src/build/wgsl_compile.zig`, the `spirv` branch of `createShaderModule`, `-Dshader-format=spirv` and `auto` resolving to it for port builds, and `spirv-native-test` in `zig build test`.
   - Acceptance:
     - `zig build test -Dshader-format=spirv` and `test-windows -Dshader-format=spirv` pass the whole suite, acid scenes included;
     - the reflection of every `wgz_shaders` entry matches a hand-written expectation for a uniform, read-only storage, sampled texture, sampler and storage texture case;
     - a set with a WGSL error fails the build with the rendered diagnostic;
     - the fixture consumer builds with `-Dgpu-impl=port` and its generated module holds words and reflection.
   - Depends on 5 and 6.
   - Unblocks Vulkan slice b's `compute: storage buffer round trip` and its Windows Vulkan variant (b still implements `CreateShaderModule` in the port).
   - Is the emitter half of every other `skips.zig` entry that creates a shader: c2's two render tests and the fault test, c3's five, c5's GPU-timer three.
   - Removes c4's dependency on a runtime-text route; c4's storage-texture and acid entries also need slice 5.

Vulkan slice b made the two edits `vulkan-backend.md` needed: the device features under "What the port's device must enable" ("Adapter reporting"), and `WgzIo`'s two interpolation fields ("Shaders").

## Slice 1 as built

- Pins: `spirv_tools` is release v2026.4; `spirv_headers` moved from `vulkan-sdk-1.4.335.0` to `496543121ce6`, the commit v2026.4's `DEPS` names, and the grammar test of `spec.zig` passes on it unchanged.
- `build.zig` `spirvTools`. The library builds with Zig 0.17's clang unpatched:
  - the 80 `.cpp` files of `SPIRV_SOURCES`, without `util/timer.cpp`, which CMake adds only for the optimizer's timers;
  - flags `-std=c++17 -fno-exceptions -fno-rtti -ftemplate-depth=1024`;
  - no platform define, since at this tag Linux sets none (there is no `SPIRV_LINUX`).
- `python3` is found by `findProgramLazy`, so a host without it fails the step `find program python3`, and only the steps that need the tables. The scripts run with `-B -E -s`, which keeps `__pycache__` out of the package. `update_build_version.py` gets `FORCED_BUILD_VERSION_DESCRIPTION`: the package sits inside wgz's git tree, so its `git describe` would describe wgz.
- `spirv_tools.zig`:
  - `validate(gpa, words, opts)` takes `uniform_buffer_standard_layout` (default on), so the acceptance test can turn it off.
  - `assemble` and `disassemble` fail with `error.Invalid` and fill an optional `*Diagnostic`.
  - `assemble` targets SPIR-V 1.3, the emitter's version, and keeps numeric ids.
- `spirv_val_tests.zig` imports the front end as the module `wgsl`: importing `wgsl.zig` by path would pull the front end's own tests into it. The grammar check of `spec.zig` stays in the wgz test module, where slice 2 put it; it needs no C++.
- Modules without an entry point are valid WGSL, but SPIR-V without `Linkage` (which Vulkan forbids) must have one. Emitted normally they hold only the header, so the port must not hand one to `vkCreateShaderModule` (Vulkan slice b). The runner emits them with `every_function`, which declares `Linkage`, and validates them in the universal SPIR-V 1.3 environment (`spirv_tools.Env`), so their function bodies get the CFG, type and dominance checks; the Vulkan rules apply only to modules with an entry point.
- Of the accept cases and the corpus file, 20 modules validate in Vulkan 1.3, 49 without an entry point validate with `Linkage`, 109 stop at `NotYetEmitted` (every function is emitted for the latter, so more reach unwritten operations) and 2 have no IR. Every sample validates, and so does the one `wgz_shaders` entry the emitter writes (18 stop at `NotYetEmitted`). spirv-val also accepts the modules naga refuses (`SampleMask` both ways, the workgroup initializer). It found no emitter bug. With slice 3 merged: 28 valid in Vulkan 1.3, 106 with `Linkage`, 56 at `NotYetEmitted`, 2 without IR, and 7 `wgz_shaders` entries valid (12 not emitted yet); slice 3's "validation clean" acceptance holds, `cases/exec` included.
- The goldens stay on `dis.zig`. They are a review aid, and the authority on validity is spirv-val, so spirv-dis would add nothing a reviewer reads. `dis.zig`'s names come from `spec.zig`, which the grammar test pins to SPIRV-Headers, and it keeps the goldens, `zig build spirv-golden` and `check.zig` in the C++-free wgz module and in the fast loop.
- `zig build spirv` takes `.wgsl` (compiled and emitted), `.spvasm` (assembled) and `.spv` (words) files, and prints SPIRV-Tools' message for words that do not parse. Its tests join `test`, and the coverage run includes `spirv_val_tests`.

## Slice 6 as built

- `gpu.ShaderModuleDescriptor.wgsl` is gone and `.code: gpu.ShaderCode` replaces it, with no deprecation alias. In a `spirv` build the old field cannot exist, so a shim would only defer the break to the first SPIR-V build, and consumers already have to add a shader set.
- `build.zig` gains `ShaderFormat`, `ShaderFormatChoice`, `shaderFormatOption` (consumers forward it as `.@"shader-format"`, like `.@"gpu-impl"`), `ShaderSet` and `shaderModule`. `createWgz` takes the choice as a last parameter and resolves it with the target, so a port build can later resolve `auto` to `spirv` in one place.
- Until slice 7, `auto` is `wgsl`, `spirv` is a configure error, and `shader_abi` holds only `Format`, `format` and `ShaderCode` (its `spirv` arm is a compile error). It imports `wgz_options` only; `c` and the extern structs arrive with `reflect.zig`.
- The dump runs once per (builder, set root, imports, format). wgz's own set, the `wgz_shader_texts` module and the golden tool share one run. The set root is identified by the file it resolves to (package build root and sub path; a generated root by its generated file and sub path), not by its display name, which drops the owner.
- Shader names are limited to letters, digits and `_`, since each becomes `<name>.wgsl`; anything else is a compile error in the dump.
- The generated module takes its target and optimize mode from the `shader_abi` module it imports, so it always matches the `wgz` module it is used with.
- Goldens: `golden/shaders.ir` has one section per entry of wgz's set, named. `acid.ir`, `gpu_tests.ir` and `fault_tests.ir` and the `\\`-block extractor (`golden.blocks`) are gone. `wasm_check.ir` and `demo.ir` stay, since both shaders are wasm-only and sit outside the set. The SPIR-V goldens follow the same split (`shaders.spvasm`, `wasm_check.spvasm`, `demo.spvasm`). The corpus round trips read the same texts.
- `tools/wgsl_naga.zig` calls `wgpuDeviceCreateShaderModule` with a chained `WGPUShaderSourceWGSL` instead of `gpu.createShaderModule`: it judges runtime WGSL text, which a `spirv` build of wgz has no field for.
- The fixture `tests/shader_consumer` is built by a nested `zig build test` (step in `zig build test`, always run, with this build's `-Dgpu-impl` and `-Dshader-format`). Its cache is under wgz's local cache, and its first run fetches wgz's lazy packages into the fixture's own `zig-pkg/` (gitignored).

## Slice 5 as built

- The image and sampler types, the format table and its capabilities were slice 2's (its test "storage texture formats add exactly their capabilities" covers `bgra8unorm` and the extended formats). Slice 5 added the four instructions; `ImageQuery` comes only with `dimensions`.
- `OpSampledImage` is written right before each sample, which must consume it in the same block. The IR's texture and sampler operands are loads of the globals (or parameters), so nothing is hoisted or cached.
- A plain implicit-level sample, `OpImageRead` and `OpImageWrite` carry no image operands at all.
- `dis.zig` printed the ids after the image operands mask of `OpImageSampleImplicitLod`, `OpImageRead` and `OpImageWrite` as literals; their shapes now take ids.
- `check.zig` also checks `OpSampledImage` (an image and a sampler, the result that image's sampled image type) and every image instruction against its image type: `Sampled`, coordinate, result or texel, size, `Lod` and `ConstOffset`.
- Execution: `spirv_exec_tests.zig` runs `wgz_shaders.storage_r32float` from its emitted SPIR-V and from its WGSL and requires identical texels (on lavapipe and D3D12). In a port build it sits in `skips.zig` under c4.
- With slice 4 merged, `NotYetEmitted` and its counting are gone (`emit.Error` is `OutOfMemory`; the goldens, `zig build spirv`, and the validation and naga runners emit everything). spirv-val: 67 case modules valid in Vulkan 1.3, 125 with `Linkage`, 2 without IR, and every `wgz_shaders` entry valid (asserted). naga accepts 58, refuses 3 as listed and 6 with `discard` as expected. guitar-tutor's `renderer.wgsl` and `scene.wgsl` validate (`zig build spirv`); A2's shaders live in Zig sources, so they are checked once A2 has a shader set.

## Slice 7 as built

- `reflect.zig` holds host data (`Reflection`, `EntryPoint`, `Resource`, `Io`) with enums named like the ABI's, plus the one table from WGSL texel format names to `WGPUTextureFormat_` suffixes. `shader_abi_tests.zig` (in the wgz module, which has `c`) pins that every suffix exists in the translated header and every front-end format has an entry, the extern layouts, and, in a `spirv` build, that the generated constants of every `wgz_shaders` entry equal the host reflection field by field.
- `shader_abi` imports `c` (the abi module is given wgz's translated header) and adds `abi_version`. Unused fields are literal `0`, which for `WGPUTextureSampleType` is `BindingNotUsed`.
- `src/build/wgsl_compile.zig` takes `--dump <dir> --out <dir> --set <label> [--no-debug-names]`. `<label>` is the set file's display name, so a failure reads `shader 'x' of src/shaders.zig:` followed by the diagnostic. The generated `shaders.zig` names its private constants `"<shader>.words"`, `"<shader>.reflection"` and so on, which no shader name can collide with (names are identifiers).
- `build.zig`: the compile run sits behind `shaderSetModule` (keyed by dump and debug names). Since N2 of `native-features.md` a `wgsl` build runs it too (`--format wgsl`), which checks and passes the text through. The compile executable is ReleaseSafe on the host. `resolveShaderFormat`: `auto` is `spirv` for port builds, `wgsl` with the port is a configure error, `spirv` anywhere native is allowed. The dev steps that always build the port (`port-test`, `port-link`, `port-try-skipped`, coverage) pass `auto`, so `-Dshader-format=wgsl` still runs the fast loop.
- `spirv-native-test` builds wgz for wgpu-native with `spirv` and runs the whole suite; it is part of `test`, and when the build is already that configuration it is the same run.
- `gpu.createShaderModule` chains `WGPUShaderSourceSPIRV` and then the reflection, as the design says. wgpu-native accepts the chain (the reflection's `sType` is skipped).
- The fixture consumer asserts words and reflection when its build is `spirv` (port builds, `-Dshader-format=spirv`) and the text otherwise.
- Port builds: shader-creating tests stayed in `skips.zig` with reasons naming slice b's `CreateShaderModule`; slice b cleared those it owned.
