# WGSL front end

The build-time half of the port's shader path (`zig-webgpu-port.md`, "Shaders: compiled at build time"): it parses and validates WGSL and hands a typed, resolved IR to the SPIR-V emitter (task 01M6SAAWM). It is a plain Zig library under `src/port/wgsl/`, built for the host, unit-tested in `zig build test`, and knows nothing about any consumer.

## Acceptance rule

A shader is accepted only if both oracles accept it: Tint (Chrome, the web target) and naga (Firefox, and wgpu-native, which is wgz's default native backend). Where they disagree, the stricter verdict wins, so a shader that builds for the port also loads on every target wgz ships to. Error text follows Tint's wording; for a rejection only naga makes, the message is ours, written in Tint's style.

Disagreements already measured (Chromium 1243 / Chrome 153, wgpu-native v29.0.1.1):

| Program | Tint | naga | Front end |
|---|---|---|---|
| `textureSample` under a branch on `@builtin(position)` | reject (uniformity) | accept | reject |
| A synchronization function (`workgroupBarrier`, …) outside uniform control flow, or `workgroupUniformLoad` of a pointer with a non-uniform index | reject (uniformity) | accept | reject |
| `u32` fragment input without `@interpolate(flat)` | reject | accept | reject |
| `array<f32, 4>` in a `var<uniform>` struct | accept (`uniform_buffer_standard_layout` shipped) | reject | reject, message: `uniform storage requires that array elements are aligned to 16 bytes, but array element of type 'f32' has a stride of 4 bytes` |
| `let x = 1u - 2u;` | accept | accept | accept |
| `pow(-1.0, 2.0)`, `pow(0.0, 0.0)` and the other `pow` results Tint reports as unrepresentable, `inverseSqrt(0.0)` | reject | accept | reject |
| `mix`, `reflect` or `smoothstep` with constant arguments where a constant is required (`const`, module `var` initializer, array count, attribute, texture offset); also `mix`/`smoothstep` with abstract arguments anywhere | accept | reject (not implemented as a constant expression) | reject, message: `built-in function 'mix' is not supported in a const-expression` |
| texture `offset` component outside [-8, 7]; `textureLoad` of a write-only and `textureStore` to a read-only storage texture | reject | accept | reject |
| `fwidth(1)` (abstract integer argument) | accept | reject | reject, `no matching call to 'fwidth(abstract-int)'` |
| `v.xy = …` or `v.xy += …` (assigning to a swizzle of several components, also through a pointer) | accept | reject | reject, `cannot assign to value of type 'vec2<f32>'` |
| `for (;;) { }`, `for (;;) { discard; }` (a `for` with no way out) | reject (`for-loop does not exit`) | accept | reject |
| `fn f() -> i32 { for (;;) { return 1; } }`, and a function whose result relies on such a loop never exiting | accept (its behavior is {Return}) | reject (not all paths return) | reject, `missing return at end of function` |
| `x /= 0` and `x %= 0u` (compound assignment, variable numerator) | reject | accept | reject, `integer division by zero is invalid` |
| In `uniform`, a struct or array member not at a multiple of 16, or a member within 16 bytes (rounded size) after a struct member | accept | reject | reject, `uniform storage requires that the offset of struct member …` (ours) |
| Integral vertex output without `@interpolate(flat)`; `@location` in a compute shader | reject | accept | reject, Tint's messages |
| `var<storage, read_write>`, a writable storage texture, or `var<workgroup>` used by a stage that may not (vertex; vertex; vertex and fragment) | reject | accept | reject, Tint's messages with the call chain as notes |
| `@workgroup_size` with mixed `i32`/`u32` arguments, or on a function that is not an entry point | reject | accept | reject, Tint's messages |
| `@workgroup_size` component above 16384 | accept | reject | reject, `'@workgroup_size' argument must be at most 16384` |
| An array or struct above 1 GiB (Tint's limit is `0xffffffff` bytes) | accept | reject | reject, `array byte size (0x…) must not exceed 0x40000000 bytes` |
| `@builtin(frag_depth, greater)`, `@builtin(workgroup_index)`, 16-bit norm storage texel formats (`r16unorm`, …) | accept | reject | reject, messages ours |
| A constant abstract value that does not fit `i32`/`f32` once it must be concrete at run time: `array(1, 3000000000)[i]`, `3000000000 << c` | reject | accept | reject, `value 3000000000 cannot be represented as 'i32'` |
| An array of 65536 elements or more in a `var` outside `storage`, a `let`, `const` or parameter (also inside a struct) | reject (`array count (N) must be less than 65536`) | accept | reject |

## Inventory (first scope)

Measured 2026-11-06 over every WGSL source: wgz (`src/acid.zig` 10 shaders, `src/gpu_tests.zig` 7, `src/fault_tests.zig` 1, `src/wasm_check.zig` 1, `web/demo/demo.wgsl` 1), guitar-tutor (`engine/src/renderer.wgsl` 947 lines, `scene.wgsl` 339), A2 (`mapper/src/proj/morph.wgsl`, a prelude concatenated in front of 12 shaders in `layers/`, `tiles/`, `terrain/`, `analysis/`, `proj/proj_gpu_tests.zig`, `map_tests.zig`). That is 35 complete shaders, about 1850 lines, and naga and Tint accept all of them.

Some shaders are assembled at comptime with `++` and `comptimePrint` (A2's prelude, `hillshade.wgsl_math`, `mesh.wgsl_inputs` and `TEAR_K`; wgz's acid `NEAR_Z` substitution), and one is formatted at runtime (`gpu_tests.zig` `storageTextureRun`, whose texel format and store expression are `{s}` arguments). The front end takes whole source text, so producing that text is the build helper's problem (01M6SAAWM).

- Scalars: `bool`, `i32`, `u32`, `f32`, plus AbstractInt and AbstractFloat literals (decimal, `u` suffix, `e` exponents, `f` suffix). No hex literals. With `enable f16;` (N12): `f16` and the decimal `h` suffix, whose constant evaluation computes in f64 and rounds once, a value beyond 65504 being Tint's "cannot be represented as 'f16'"; hexadecimal `h` literals are `unsupported` (naga refuses every one). Without the directive `f16` and `h` are errors at the construct. With `enable wgz_shader_int64;` (N14b) `i64` and `u64` and the `li` and `lu` literals, and `enable wgz_shader_int64_atomics;` also `atomic<i64>` and `atomic<u64>` (`native-features.md`, "N14"). With `enable subgroups;` (N13) the subgroup and quad functions and the `subgroup_invocation_id` and `subgroup_size` inputs (`native-features.md`, "N13").
- Vectors: only the alias spellings, `vec2f/3f/4f`, `vec2i`, `vec2u/3u/4u`, and bool vectors as comparison results. Uses splat, component and mixed constructors, swizzles (`.xyz`, `.rgba`), single-component assignment (`clip.z = …`), and vector comparisons feeding `select`. With `f16`, `vecNh` and `vecN<f16>`.
- Matrices: `mat3x3f` and `mat4x4f` as uniform members, multiplied by vectors. With `f16`, `matCxRh` and `matCxR<f16>` (layouts 2/2, 4/4, 6/8 and 8/8 bytes).
- Arrays: fixed `array<T, N>` (private, function and uniform members, element types vec2f/3f/4f, u32 and a struct), indexed at runtime, including value arrays. Runtime-sized `array<u32|f32|vec4f>` in storage.
- Structs: user structs as uniform blocks, vertex inputs, stage outputs and function values. Zero-initialised with `var o: S;` and never built with a constructor. No `@size`/`@align`.
- Resources: `texture_2d<f32>`, `texture_storage_2d<r32float|r8unorm, write>`, `sampler`. No depth, multisampled, cube or array textures, and no comparison samplers.
- Address spaces: function, `private` (with a const initializer), `uniform`, `storage` (`read`, `read_write`) and handle. `f16` is allowed in all of them and in `workgroup` memory, but not in `immediate` (`unsupported`: it would need Vulkan's `storagePushConstant16`, which `shader_f16` does not ask for). A 64-bit integer is allowed in all of them but `immediate` too (`unsupported`: D3D12's root constants are 32-bit words).
- Module scope: `struct`, `const` (typed, e.g. `const PI: f32 = …`), `var` with `@group`/`@binding`, `fn`, and `enable` and `requires` (`native-features.md`, "Shaders"). No `override`, `alias`, `diagnostic` or `const_assert`.
- Attributes: `@vertex`, `@fragment`, `@compute`, `@workgroup_size(x[, y])`, `@location`, `@builtin`, `@interpolate(flat)`, `@group`, `@binding`. An `f16` scalar or vector may be a `@location` input or output.
- Builtins (`@builtin`): `position` (vertex out, fragment in), `vertex_index`, `instance_index`, `global_invocation_id`, `frag_depth` and `sample_mask` (fragment out, guitar-tutor).
- Built-in functions: `abs atan2 clamp cos cosh cross dot exp floor fract fwidth inverseSqrt length log max min mix normalize pow reflect round select sin smoothstep sqrt step`, `arrayLength(&g)` (the only `&` in the corpus), `textureSample`, `textureSampleLevel`, `textureLoad`, `textureStore`, `textureDimensions`, the synchronization functions `workgroupBarrier`, `storageBarrier`, `textureBarrier` and `workgroupUniformLoad` (compute only, in uniform control flow; `workgroupUniformLoad`'s pointer must be uniform), and value conversions `f32()`, `u32()`, `i32()`, `vec2i()`. With `f16`: every float operator, constructor, conversion and the built-ins above on `f16` operands, except `fwidth`, which stays `f32` only; an `f16` converts to an integer through `f32`.
- Operators: arithmetic, `%` and the bitwise `& | ~ << >>` on u32, comparisons, `&& || !`, unary `-`, `+= *= |= &=`, `i++`.
- Statements: `let`, `var` with and without initializer, assignment, `if`/`else if`/`else`, `for (var i …; cond; i++ | j = j + 1u)`, `break`, `continue`, `return`, `discard`. No `switch`, `loop`, `while`, `continuing`, call statements, `_ =` or user pointers; `atomic<i32|u32>` and the atomic functions are in (`native-features.md`, "N14"); `var<workgroup>` is accepted though no consumer uses it.

A construct is in scope together with all of its type variants: if `vec2f + vec2f` is in, `vecN<T> + vecN<T>` is in for every `T` and `N`, and the `vec3<f32>` template spelling comes along with the alias. Anything else is extended on demand. Each extension adds its cases and an inventory line.

The grammar is the exception: the parser covers all of WGSL, so that a construct outside scope fails with `'<construct>' is not supported by the wgz WGSL front end` at its span. That error is not a WGSL error and is never reported as one. Non-ASCII identifiers (allowed by WGSL, and accepted by Tint) are in this unsupported category until needed.

## Pipeline and modules

`lex → templates → parse → resolve → check → uniformity → lower`. Each phase stops the pipeline on its first error, as Tint's resolver does, so no error cascades.

All under `src/port/wgsl/`:

- `wgsl.zig`: the public API (below) and the test root that imports every file.
- `source.zig`: `Span { start: u32, len: u32 }` as byte offsets. Line and column are computed on demand: lines split on WGSL's line breaks (`\n`, `\r\n`, `\r`, `\v`, `\f`, U+0085, U+2028, U+2029), and columns are 1-based UTF-8 **bytes**. Tint's printed `:L:C` counts bytes too (measured: `getCompilationInfo().linePos` counts UTF-16 units and naga counts codepoints).
- `diag.zig`: `Diagnostic { severity: error|warning|note, span, message, notes: []Note }` and the renderer.
- `lexer.zig`: tokens are `{ tag, start, len }` in one array. Covers blankspace, `//` and nested `/* */` comments, every literal form of the spec grammar (hex and hex floats included), keywords, reserved words (using one as a name is an error) and the context-dependent names.
- `templates.zig`: the spec's template-list discovery pass, which retags `<`/`>` tokens as `template_args_start/end` before parsing, so `array<vec2f, 3>` and `a < b || c > d` both parse.
- `ast.zig`, `parser.zig`: recursive descent over the spec's recursive-descent grammar. The storage follows `std.zig.Ast`: `MultiArrayList(Node { tag, main_token, data: { lhs, rhs: u32 } })` plus `extra_data: []u32`, with nodes referred to by `u32` index. `ast.render` prints canonical WGSL for round-trip tests.
- `resolve.zig`: module scope is order-independent, and a cycle is an error. Function scopes are lexical. Shadowing follows the spec (a local `max` hides the builtin; redeclaring in the same scope is an error). Predeclared types, functions and enumerants (address spaces, access modes, texel formats, builtin names, interpolation types) are resolved only in the positions where they are valid. Writes a side table: identifier node → declaration.
- `types.zig`: an interned type pool (`TypeId: u32`) holding scalars (abstract ones too), vector, matrix, array (count or runtime, stride), struct (members with offset, align, size), atomic, ptr/ref (address space, access, store type), sampler, texture (kind, dim, sampled type or texel format, access). Also holds the conversion rank, concretization, `AlignOf`/`SizeOf`/layout per the spec, and the uniform/storage layout constraints. `fmt` names types the way Tint does: `vec3<f32>`, `mat2x2<f32>`, `abstract-float`, `array<f32, 4>`, `ptr<storage, f32, read>`.
- `value.zig`, `consteval.zig`: `Value` is a scalar of any kind (AbstractInt as i64, AbstractFloat as f64) or a composite. Evaluates every const-expression: module and function `const`, array counts, `@workgroup_size`, `@location`/`@binding` arguments, and all-const operator and builtin calls. Reports Tint's errors (division by zero, out-of-range values for the concrete type, domain errors such as `sqrt` of a negative), but only where both oracles reject (see `1u - 2u` above).
- `builtins.zig`: one table of overloads for built-in functions, operators and constructors (`T`, `vecN<T>`, `S` type-parameter patterns), with a const-eval hook per entry and stage restrictions (fragment-only, uniformity-required). Overload resolution follows the spec's, abstract arguments included.
- `check.zig`: types every expression (side table: node → TypeId, plus a Value for const ones) and applies the load rule. Validates statements, declarations, attributes and entry points (rules listed under the slices), and resource bindings, which must be unique per entry point, transitively through calls.
- `uniformity.zig`: the spec's uniformity analysis over the typed AST, implemented to the letter: a per-function graph, the CF/value/param tags, function tags and call-site tagging. It runs on the AST rather than the IR because the spec's rules are written against syntax (`&&`, `for`, `continuing`) and because the notes must point at source. Its result feeds diagnostics only; SPIR-V needs nothing from it.
- `ir.zig`, `lower.zig`, `ir_print.zig`, `ir_verify.zig`: the IR (below), lowering from the typed tree, a deterministic text dump, and a verifier that every lowering test, the case runner and the no-crash loops run after lowering. `golden.zig` holds the dump comparison and the extraction of wgz's own shaders for the golden tests.

Memory: `compile` creates one arena from the caller's allocator. Tokens, AST, side tables, IR and diagnostics all live in it, and `Result.deinit` frees it. Cross-references are `u32` indices, never pointers, so arrays can grow. The source is borrowed and must outlive the `Result` (diagnostics and IR spans index into it).

## API

```zig
pub const Source = struct { path: []const u8, text: []const u8 };
pub const Options = struct { features: FeatureSet = .{} }; // device features that gate WGSL (shader_f16, texture_formats_tier1 texel formats); empty until a case needs one
pub const Result = struct {
    module: ?ir.Module,          // null iff any error (or `compileThrough` stopped before `Phase.lower`)
    diagnostics: []const Diagnostic,
    pub fn deinit(self: *Result) void;
    pub fn render(self: Result, w: *std.Io.Writer, src: Source) !void;
};
pub fn compile(gpa: std.mem.Allocator, src: Source, opts: Options) error{OutOfMemory}!Result;
```

Bad input never makes `compile` return an error or panic.

Rendered format (Tint's layout, prefixed with the path and with a colon after the column so `zig build` and editors pick it up):

```
shaders/a.wgsl:2:7: error: cannot initialize 'let' of type 'f32' with value of type 'u32'
  let x: f32 = 1u;
      ^
shaders/a.wgsl:1:14: note: 'let i' declared here
```

The caret line copies the source line's tabs and underlines `span.len` (clipped to the end of the line). Messages measured from Tint, as wording references:

- `unresolved value 'NAME'`
- `redeclaration of 'x'`, with note `'x' previously declared here`
- `cannot initialize 'let' of type 'A' with value of type 'B'`
- `cannot modify 'let'`, with note `'let i' declared here`
- `no matching call to 'max(abstract-float, u32)'` and `no matching overload for 'operator * (mat2x2<f32>, vec3<f32>)'`: only the first line is compared, and the candidate list is optional
- `struct member b not found`
- `index 2 out of bounds [0..1]`
- `integer division by zero is invalid`
- `sqrt must be called with a value >= 0`
- `missing return at end of function`
- `a compute shader must include '@workgroup_size' in its attributes`
- `integral user-defined fragment inputs must have a '@interpolate(flat)' attribute`
- `entry point 'vs' references multiple variables that use the same resource binding '@group(0)', '@binding(0)'`, with note `first resource binding usage declared here`
- `'textureSample' must only be called from uniform control flow`, with notes `control flow depends on possibly non-uniform value` and `builtin 'p' of 'fs' may be non-uniform`
- `unable to parse right side of + expression`

Not front-end work: pipeline-creation checks (layout against shader, vertex-to-fragment IO matching, overrides). The port runtime does those from the IR's reflection.

## IR

The IR is shaped so that emitting SPIR-V is a linear walk: every type is concrete, every name is resolved, every conversion and load is explicit, and evaluation order is the order of instructions. `ir.zig` has the definitions, each documented; `ir_verify.zig` lists what it checks, which is what the emitter may assume.

- `Module { types, constants: []Const, globals, functions, entry_points }`. `types` is the checker's pool: it still holds abstract, reference and unused types, but nothing in the module refers to one. Struct layout (`offset`, `align_`, `size`) and `Pool.sizeOf` are there for the reflection. `Const { type, value }`, equal scalars shared; a matrix is a composite of columns and `splat` stands for equal elements.
- `Global { name, space, access, type (store type), binding: ?{ group, binding }, init: ?ConstId, span }`. A `private` variable always has `init` (the zero value when the source gives none); `workgroup` ones have none and the emitter zero-initializes them.
- `Function { name, params, result: ?TypeId, locals, insts, body: Block, span }`, in dependency order: a function only calls smaller ids, entry points included in the list and never called. Instructions are per function (`InstId` indexes `insts`); a `Block` is a slice of ids, and every instruction is in exactly one block. Locals are function-wide (`Local { name, type, span }`); a `var` declaration is a `store` at its declaration point, so a declaration inside a loop re-initializes. There is no `Local.init`.
- `EntryPoint { name, stage, function, workgroup_size: ?[3]u32, inputs, outputs, resources: []GlobalId }`, `Io` as `interface.Io` (`param == null` is the result, `member` when the parameter or result is a struct, `kind: builtin | location { n, interpolation }`, `invariant`). `resources` are exactly the bound globals the call tree's `global_ptr`s name, in increasing id (the verifier checks the equality). The function keeps its WGSL parameters and result; the emitter writes the wrapper that loads the input variables, calls the function and stores the output variables.
- Reflection (`WgzShaderReflection`, see `vulkan-backend.md`, "Shaders") needs nothing beyond the module: the resource kind is `Global.space`/`access`/`type` (`uniform` is a uniform buffer; `storage` with `read` or `read_write` a read-only or plain storage buffer; a `sampler` handle; `texture_sampled`/`texture_storage` handles with sample type, format and access in the type), `min_binding_size` is `types.sizeOf(Global.type)`, the IO scalar and component count come from `Io.type`, the interpolation from `Io.kind`.
- Values: `constant`, `param` (one per parameter, first in the body), `global_ptr`, `local_ptr`, `load`, `access` (dynamic index) and `access_const` (constant index, struct member, vector component), `swizzle`, `splat`, `compose`, `convert`, `unary`, `binary`, `select`, `builtin`, `sample`, `load_texel`, `dimensions`, `call`. A pointer-typed instruction is `ptr<space, store, access>`: a variable's address, or the address of a part of one. `access` and `access_const` on a pointer give a pointer (OpAccessChain), on a value a value.
  - `access` on an array or matrix **value** carries `spill = true`: the emitter stores the value to a function variable and indexes that. A vector value is indexed in place (OpVectorExtractDynamic).
  - A scalar meeting a vector is `splat` by lowering (all operators, `select`'s condition, `mix`'s weight), so `binary` operands share one type, except the matrix products (`mat * vec`, `vec * mat`, `mat * mat`, `mat * scalar`, `scalar * mat`), whose operand types decide the instruction, and shifts, whose amount is `u32`.
  - `convert` goes between scalar kinds of one shape; an identity conversion is never emitted. Matrices are `f32`, so a matrix conversion is the identity.
  - `compose` builds a vector from scalars and vectors (components flattened), a matrix from its column vectors (lowering composes scalar arguments into columns first), an array from elements, a struct from members. A constant composite is a `constant`, not a `compose`.
  - `select` takes a bool vector condition when the values are vectors. `builtin` is the math functions, `dot`/`cross`/`length`/`normalize`/`reflect` and `arrayLength`; its arguments all have one type. `arrayLength`'s argument is a pointer to a runtime-sized `storage` array, either a global or a member of a global struct.
  - Texture operations take texture and sampler **values**, a `load` of the handle global. `sample { texture, sampler, coords, level: auto | lod, offset: ?ConstId }`; `load_texel { texture, coords, level }` (`level` null for storage textures); `store_texel`; `dimensions { texture, level }`. Bias and gradient levels are added with their built-ins.
- Control: `store`, `if_ { cond, then, else_ }`, `loop { body, continuing }`, `break_`, `continue_`, `return_`, `discard`, `barrier` (workgroup, storage or texture memory: `workgroupBarrier`, `storageBarrier`, `textureBarrier`, and the workgroup-zeroing pass); `switch` and `break if` are added on demand. `workgroupUniformLoad(p)` lowers to a workgroup `barrier`, a `load` and another `barrier`, as Tint writes it. The loop exit test of a `for` is an `if` at the start of the body, and `continue_` runs `continuing`. A terminator (`break`, `continue`, `return`) is the last instruction of its block; lowering drops the unreachable statements after one. A function without a result ends with `return`; a function with a result may end without a terminator after an `if` whose arms all return, or a loop that never exits, and the emitter closes it with OpUnreachable.
  - `discard` is not a terminator: WGSL demotes the invocation to a helper (execution continues, writes have no effect), which is OpDemoteToHelperInvocationEXT (SPV_EXT_demote_to_helper_invocation; Vulkan 1.3 core `shaderDemoteToHelperInvocation`). Statements after it are lowered. Only fragment entry points reach one, an implicit-level `sample` or `fwidth`.
- Run-time guarantees are in the IR, built from existing instructions, so the emitter adds none and the verifier checks them:
  - A dynamic index into a fixed-size array, vector or matrix is `min(u32(index), count - 1)`, unless the base is a pointer into `uniform` or `storage` memory, where `robustBufferAccess` applies (as it does to runtime-sized arrays and to `textureLoad`, with `robustImageAccess`). A value indexed this way is spilled after the clamp.
  - An integer `/` or `%` divides by `select(divisor == 0 || (lhs == INT_MIN && divisor == -1), 1, divisor)`, so `x / 0` is `x` and `x % 0` is 0; a constant divisor that cannot be 0 or -1 skips the guard.
  - A runtime shift amount is `amount & 31`.
  - A float to integer conversion is `select(x >= limit, MAX, convert(clamp(select(x == x, x, 0), lo, hi)))` with `hi` the largest float below the limit, so out-of-range values saturate. NaN's result is indeterminate in WGSL; the `x == x` test makes it 0 where the driver keeps NaNs, but without `SignedZeroInfNanPreserve` it may fold the test away (DXC does).
- Emitter notes:
  - `mat + mat` and `mat - mat` are not one SPIR-V instruction (OpFAdd/OpFSub need vectors): the emitter does them column by column.
  - `sample_mask` is a `u32` in WGSL and an array of one `u32` in SPIR-V.
  - Every buffer type (`uniform` and `storage` globals of any type, not only a bare runtime array) needs a Block-decorated struct wrapper in SPIR-V, unless it already is a struct.
  - A `workgroup` global is always zero-initialized by the emitter (an OpConstantNull initializer; `shaderZeroInitializeWorkgroupMemory`).
  - Intern SPIR-V types lazily from the types that instructions and globals reach. `Module.types` keeps the checker's pool (abstract, reference and unused types included), so never iterate it.
- Lowering:
  - `let` names an existing instruction and emits nothing. Module and function `const` are inlined as constants, and so is any constant subexpression.
  - `for` becomes `init; loop { if (!cond) { break } body } continuing { update }`.
  - `a && b` stores `a` in a bool local and runs `if (a) { store b }`, then loads the local. `||` is the same with the condition inverted.
  - `x op= y` and `x++` evaluate the left-hand pointer once, then `load`/`binary`/`store`. An assignment evaluates its left side before its right.
  - Single-component assignment is a `store` through `access_const` on the vector pointer.
  - Abstract operands are concretized at their use site (the checker's `adjusted` table), and a constant is always one `constant` instruction of its consumer's type.
  - `var o: S;` is `store(local_ptr, zero constant)`.
  - `EntryPoint.resources` is computed from the instructions of the call tree, so it is exact: a resource named only in code after a `return` is not one.
  - Statements after a terminator are dropped. Nested blocks are flattened (locals are function-wide, a `let` is an instruction).

## Oracle and conformance cases

Cases live in `src/port/wgsl/cases/<phase>/<name>.wgsl`, one fault per reject case, with header comments:

```
// expect: reject 2:7 cannot initialize 'let' of type 'f32' with value of type 'u32'
// naga: accept        (only when an oracle differs from `expect`; says why)
```

`expect` is `accept`, `reject L:C first-line-of-message` or `unsupported <construct>`. Reject cases are single-fault because Tint's first error depends on its pass order; with one fault, the position and message are comparable.

`build.zig` lists the phases that are live (`parse`, `resolve`, `types`, …; each slice adds its own); the other directories hold cases for later slices, which only `wgsl-oracle` runs (the four measured disagreements sit there until their phase lands). At configure time it enumerates every case (and registers the directories with `dependOnDirectoryContents`, so a new file re-runs the configure step), copies them with a `WriteFiles` step and writes a generated `cases.zig` of `@embedFile`s beside the copies, so the build cache tracks every case file. The wgz test modules import it as `wgsl_cases`: the case runner is part of `zig build test` and of the coverage run, so the parser's error paths are covered by the cases, not by a second table of the same messages.

Shipped shaders are listed in `build.zig` (`corpus_files`) and copied in as `corpus/<name>`: a case that the front end must accept and that must round-trip through the renderer, and that both oracles must accept unless the file's header records a measured disagreement (`src/port/indirect_prepass.wgsl`: naga does not know `requires immediate_address_space`; no leg gives naga that text). `web/demo/demo.wgsl` is the web demo's shader; `web/demo/main.zig` `@embedFile`s that very file, so the test input cannot drift from what the demo compiles.

- `zig build test` runs every live case through `compile` and checks the verdict. For a reject it also checks the first error's line, byte column and the first line of its message. `unsupported` expects the unsupported diagnostic at the stated construct.
- `zig build wgsl-check -- files…` (host tool `tools/wgsl_check.zig`) prints rendered diagnostics and exits 1 on error. It is the developer's probe for any file, consumers' shaders included, and the base the build helper's compiler executable grows from.
- `zig build wgsl-oracle [-- files…]`, verified working in a scratch prototype:
  - naga: `tools/wgsl_naga.zig`, a host exe linking wgpu-native through the `wgz` module. For each file it creates a `Device` (`Adapter.requestDevice` with its own `on_error`, since `Headless.last_error` truncates at 256 bytes), calls `createShaderModule`, and records accept, or reject plus the full uncaptured-error text. naga reports synchronously in that call; its location is `┌─ wgsl:L:C` with codepoint columns.
  - Tint: `tools/browser-smoke/wgsl_tint.cjs`, reusing that directory's pinned `playwright-core`, Chromium 1243 and `smoke.cjs`'s launch flags. A `node:http` page on 127.0.0.1 gives a secure context; one device, then per case `pushErrorScope('validation')`, `createShaderModule`, `getCompilationInfo()` and `popErrorScope()`. The verdict is an `error` message present. The comparable position and message come from the scope error's text (`Error while parsing WGSL: :L:C error: …`, byte columns). It skips with a message when Chromium or Playwright is missing, like `web-smoke`.
  - `tools/wgsl_oracle.zig` runs `wgsl_naga` and `wgsl_tint.cjs` over the files (every case, or those after `--`; Tint printing nothing is a skip, reported as such), reads their JSON lines and the case headers through the same header parser the test uses. It fails when an oracle's verdict differs from `expect` without an override line, or when a Tint rejection's position or first line differs from `expect`. Given plain files, it prints the naga, Tint and front-end verdicts side by side.
  - A new or changed case must pass `wgsl-oracle` before it is committed. `zig build test` needs no browser or GPU.

## Slices

Each slice lands with its unit tests and cases, `zig build test`, `check-style` and `tools/coverage.sh --check` passing; the front-end tests are in the coverage run. Every phase also gets a no-crash test: a seeded mutation loop (byte flips, token deletions, splices) over all cases, asserting `compile` returns. Use `std.testing.fuzz` instead if it works on 0.17.

1. **Source, diagnostics, lexer, templates.** `source`, `diag`, `lexer`, `templates`. Tests:
   - every literal form and suffix, and rejection of malformed literals;
   - nested comments and an unterminated `/*`;
   - every line break form, and byte columns over a line with multi-byte text;
   - reserved words;
   - the spec's template-discovery examples, `array<vec2f, 3>(…)`, `a<b>(c)` and `x < y || z > w`;
   - the rendered output of one diagnostic with a note, against golden text.
   Depends on nothing.
2. **Parser and AST, full grammar.** `ast`, `parser`, `ast.render`. Tests:
   - parse → render → parse gives an identical tree for wgz's own shaders and for synthetic files covering every grammar production;
   - Tint-worded parse errors for the common faults (missing `;`, `)`, `}`, a bad right-hand side, an attribute without arguments).
   `wgsl-check` runs and finds no parse error on guitar-tutor's two files. Depends on 1.
3. **Conformance harness and oracles.** The case format, the generated `cases.zig`, the `test` runner, `wgsl-check`, `wgsl-naga`, `wgsl_tint.cjs`, `wgsl-oracle`. The first live directory is `cases/parse`. Seed cases: the four measured disagreements (inactive until their phase is live) and the parse rejects from slice 2. Acceptance: `wgsl-oracle` passes on all cases and reproduces the disagreement table above. Depends on 2.
4. **Name resolution.** `resolve`, `cases/resolve`. Covers:
   - order-independent module scope, and cycle errors;
   - shadowing of builtins, types and module names by locals, and redeclaration;
   - unresolved names, and an enumerant used outside its position;
   - `unsupported` cases for out-of-scope declarations.
   Depends on 3.
5. **Types, expressions, const-eval.** `types`, `value`, `consteval`, the operator and constructor parts of `builtins`, and `check` for expressions. Covers:
   - type expressions in alias and template spellings, with templates validated;
   - abstract numerics, conversion rank and concretization;
   - every inventory operator over its type variants, swizzles, indexing (const out of bounds is an error), member access;
   - constructors and conversions;
   - const-eval of all of the above, with its errors;
   - Tint's type names.
   Cases: `cases/types`. Depends on 4. Decisions later slices rely on:
   - `check` writes `node_types` (per node: expression type, `ref` for a `var` name, abstract types kept; declaration and type-expression nodes hold the declared type), `values` (constants, in `node_types`' type) and `adjusted` (what the consumer sees after the load rule or an abstract conversion, with the converted constant). Lowering reads `adjusted` first.
   - A call to a built-in or user function had type `types.unknown` until slices 6 and 7, which removed it. Statements were only walked for their expressions until slice 7.
   - Literals that do not fit are found by a scan before name resolution (`check.scanLiterals`), because Tint reports them while parsing.
   - Operators and constructors are code in `builtins.zig` (types in, types out), not a table; slice 6 adds the function table beside them. `types.zig` has no layout yet (slice 8).
   - The checker follows postfix chains (`a.b.c...`) recursively and stops at 512 links with an error; binary chains are iterative.
   - naga is stricter than Tint on constant `&`/`|` of bools at module scope (it rejects them), so the front end does too.
6. **Built-in functions.** The rest of `builtins`: the inventory functions over all their overloads, with const-eval and its domain errors, and the texture functions with their exact parameter lists (coords type per dim, level and offset rules). Unknown or out-of-scope builtins are `unsupported`, and calling a non-function is an error. Cases: `cases/builtins`. Depends on 5.
   Decisions later slices rely on:
   - `builtins.Fn` is the supported inventory; `resolveCall(pool, Fn, loaded arg types)` returns the parameter types and the result (null for `textureStore`), as code per function family (a scalar type `T` picked by smallest total conversion rank, a vector/scalar layout), not a data table. `check` converts each argument to its parameter type (so `adjusted` holds the conversions); the call's `Fn` is `Fn.byName` of the callee's predeclared name and its type is `node_types[call]` (`invalid` for `textureStore`).
   - A call with all-constant arguments of a `@const` function is folded by `consteval.call` (`f32` computed in `f64`, rounded once; `round` ties to even). Its errors are Tint's, at the call; texture offset errors at the `offset` argument.
   - `select` with abstract values and a runtime condition makes them `i32`/`f32`; with a constant condition the result stays abstract.
   - A call that is a whole statement discards its value (`stmt_call`): a value-returning built-in there is `ignoring return value of builtin 'max'`, and `textureStore` used as a value is an error. Slice 7 reuses `stmt_call` for user functions.
   - Stage restrictions (`textureSample` is fragment-only, `fwidth`) and uniformity are not in `Fn`; slices 7 and 9 add them.
   - `constExpr` wraps every expression that must be constant. A `const` initializer that is not constant fails at its first non-constant sub-expression (children before parents, left to right), not at the whole initializer.
   - A type position holding a value (`vec3<1>`) and template arguments on a value, a user function or a built-in function are errors (found by the no-crash loop).
7. **Statements and functions.** `check` for function bodies. Covers:
   - `let`, `var` and `const` rules (types, initializer required or optional, `let` immutability);
   - assignment, compound assignment and increment (reference, access, type);
   - `if` and `for` conditions must be `bool`;
   - `break`/`continue` placement and missing return;
   - `return` type, and function calls (arity, types, no recursion);
   - stage-restricted builtins and `discard` reached from the wrong stage, transitively.
   Cases: `cases/statements`. Depends on 6.
   Decisions later slices rely on:
   - `wgsl.Phase.statements` is the whole pipeline so far (`compile`). `types.unknown` is gone: a user call has the callee's result type (`node_types[fn_decl]`, `invalid` for none, which only a call statement may drop), its arguments are converted to the parameter types (`node_types[fn_param]`, `adjusted`), and a call is never a constant. Calls outside function bodies were already refused by name resolution.
   - Statements return a behavior (the spec's {Next, Break, Continue, Return}) for the statements in scope: sequences, blocks, `if`, `for` (desugared as the spec says), `return`, `break`, `continue`. A function with a result must behave exactly {Return} (error at its closing brace), and a `for` whose behavior is empty is `for-loop does not exit`. naga assumes every loop can exit, so the same check runs a second time with that rule and fails alike (table above).
   - `while`, `loop` (with `continuing` and `break if`), `switch` and `_ =` are `unsupported`, flagged when the walk reaches them (not before, so an earlier ordinary error wins).
   - Stage restrictions: `discard` and `Fn.fragmentOnly` (`fwidth`, `textureSample`) are recorded per function with the call edges between user functions. After every function is checked, each non-fragment entry point (the function carries `@vertex` or `@compute`; slice 8 validates attributes) reports the first one it reaches, with Tint's notes `called by function 'g'` up to `called by entry point 'main'`. An entry point cannot be called (error at the callee).
   - The assignment and increment errors, their positions and notes are Tint's: a `let`, `const` or parameter on the left names its declaration in a note; positions are the left side, except type, read-only and constructibility errors, which sit on the operator. A compound assignment is `lhs = lhs op rhs` with the operator's overload for the left side's store type.
   - `Checker.instantiation` classifies a type as constructible, runtime-sized (a runtime array, or a struct ending in one), or a handle (pointer, texture, sampler). A `let` and a parameter reject the first two, a local `var` and a result reject all but constructible. Slice 8 reuses it for module-scope `var` and storage.
   - A parenthesized type is accepted inside template arguments (`array<(f32), 2>`: Tint and naga accept it) and rejected as an annotation (`x: (f32)`: both reject, in the parser). Name resolution keeps parentheses transparent in type position only.
8. **Module interface.** Covers:
   - address space rules (what may live where; access modes, defaults and legality; a runtime array only last in storage; `arrayLength` operand);
   - layout (AlignOf, SizeOf, offsets and strides), and the uniform constraints at naga's strictness (see the acceptance rule);
   - attribute validity and duplicates;
   - entry points: stage attributes, `@workgroup_size` required on compute and in range, IO types, builtin type, direction and stage, locations unique per direction, `flat` required on integers, struct IO flattening;
   - resource bindings unique per entry point.
   Cases: `cases/interface`. Acceptance: `wgsl-check` clean on guitar-tutor's files and on A2's shaders composed by hand (morph.wgsl + the layer text, with `hillshade.wgsl_math`, `mesh.wgsl_inputs` and a `TEAR_K` const spliced in where the Zig `++` puts them). Depends on 7.
   Decisions later slices rely on:
   - `interface.zig` holds the rules; `check.zig` calls its hooks as it reaches each module-scope declaration (struct, `var`, function after its body) and `finish` after the last, so errors come in Tint's order. `Checked.interface` is `{ globals, entry_points }`, both in source order, and empty when there is a diagnostic. `Phase.interface` is the whole pipeline now (`compile` runs it).
   - `Global { node, space, access, type (store type), binding: ?{ group, binding } }` for every module-scope `var`; `binding` is set exactly for uniform, storage and handle variables. `handle` is not a name a program can write (`var<handle>` is an unresolved address space).
   - `EntryPoint { function (the fn_decl node), stage, workgroup_size: ?[3]u32, inputs, outputs, used, resources }`. `used` is every module-scope `var` node the function or its callees refer to (also unused branches, and private and workgroup variables); `resources` is the bound subset; both in declaration order, not Tint's order of first use. `workgroup_size` is set exactly for compute, missing components 1.
   - `Io { param: ?u32, member: ?u32, type, kind: builtin(Builtin) | location{ n, interpolation }, invariant }`: one per parameter or struct member in order, `param == null` is the result, `member` is set when the parameter or result is a struct. `interpolation` is resolved (`perspective, center` for floats, `flat, first` for integers, `flat` alone gives `first`) for every location, and only matters for vertex outputs and fragment inputs. Builtins are the twelve of `interface.Builtin`; the extension-only ones and `workgroup_index` are errors.
   - Struct layout lives in the type pool: `Member { offset, align_, size }`, `StructInfo { align_, size }`, set when the struct is declared with `@align` and `@size` applied; `Pool.alignOf`, `sizeOf` and `stride` give the rest, a runtime-sized array counting one element (the minimum binding size). Sizes are `u64`; arrays and structs are at most 1 GiB.
   - `@group`, `@binding`, `@location`, `@align`, `@size` arguments are read from `Checked.values` (an abstract integer is converted to `i32` first); `@workgroup_size` arguments likewise, and the grid is Tint's: each component at least 1, the product at most `0xffffffff`.
   - `@builtin(frag_depth, greater|less)` parses (the mode is the attribute's second argument) and is refused in the interface, so no mode reaches lowering; every attribute that is valid but unsupported (`@must_use`, `@subgroup_size`) is an `unsupported` error and `blend_src`, `id` and `input_attachment_index` are invalid where they appear.
   - Storage buffers are only held to the Tint layout rules; `uniform` also to naga's (array stride a multiple of 16, a struct or array member at a multiple of 16, 16 bytes of rounded size after a struct member), reported at the `var`.
   - Tint's `array count (N) must be less than 65536` is checked in slice 9 (`Checker.limitArrayCount`), where a type is instantiated.
9. **Uniformity.** `uniformity`. The spec algorithm, with Tint's error and its note chain (the control-flow note, then the source of non-uniformity). Covers derivatives (`fwidth`, implicit-lod `textureSample`), non-uniform parameters, return values and pointer writes through calls, the effect of `discard` (none), and loops with `break`/`continue`. Cases: `cases/uniformity`, each carrying `// naga: accept` where naga is weaker. Depends on 8.
   Decisions later slices rely on:
   - `wgsl.Phase.uniformity` is the whole pipeline now (`compile` runs it). `uniformity.analyze(arena, tree, resolution, &checked)` returns the first failure or null and runs only on a module that checked clean; nothing else reads its graph.
   - The spec's two phases per function, callees first (`resolution.order`), over a graph of `u32` nodes: tags are kept per function (call site, parameter, parameter return, function). Every function is analysed, also one no entry point reaches.
   - Not implemented, because nothing can reach it: pointer parameters and results (`ptr<...>` in a type position is `unsupported`, so there are no `param_i_contents` nodes or pointer parameter tags), barriers, subgroup and quad built-ins, `diagnostic` filters (severities other than `error` and the potential-trigger-sets), `switch`, `while`, `loop`. A pointer-typed `let` is desugared as the spec says: its initializer's view and index values are captured where the `let` is.
   - Only `fwidth` and `textureSample` need uniform control flow and return non-uniform values; `textureLoad` of a `read_write` storage texture returns a non-uniform value; `textureSampleLevel`, `textureDimensions`, the other loads and every other built-in just pass their arguments to their result. `discard` changes nothing. Handle, uniform and read-only storage variables are uniform; private, workgroup and `read_write` storage variables read non-uniform; only `workgroup_id` and `num_workgroups` among entry point inputs are uniform, and a struct parameter is uniform only if all its inputs are.
   - `for` is analysed as its desugaring (`loop { if !cond { break; } body continuing { update } }`) by the spec's rules; the loop's variable heads, `break` and `continue` values are joined as the spec's value-analysis table says, including `Vout(s2)` after a loop whose body breaks.
   - A control-flow construct (`if`, the `for` exit test, `&&`, `||`) gets a node of its own in front of the value it depends on, labelled with the construct's span; that label and the source's label are what the notes show.
   - Tint's error is reproduced (measured over thousands of generated programs, all agreeing in verdict, position and message, and in the whole note chain but for a handful where several paths lead to the source): at the built-in's call; `called by 'g' from 'f'` / `called indirectly by 'h' from 'f'` when the requirement is a callee's; then `control flow depends on possibly non-uniform value` at the control-flow construct nearest the source, then the source (`builtin 'p' of 'fs'`, `user-defined input`, `parameter 'i' of 'fs'` for a struct, `return value of 'g'`, `reading from module-scope private variable 'pv'`, `reading from read_write storage buffer 'rw'`, `reading from 'p'` through a pointer `let`). For a requirement on a parameter the callee's control-flow note and `parameter 'v' of 'g'` (at the declaration) come first, then `possibly non-uniform value passed here` at the argument, then the argument's source (a parameter of the caller shows at its use).
   - Tint's choice among several faults is the last requirement in the function (the graph is explored depth first, most recently added edge first); a call-site requirement of a callee is named by the first requirement in source order that reaches the callee's start; a call adds its parameter requirements before its call-site requirement. The ordering was fitted to Tint on the generated programs and is not in the spec.
   - Unit tests compare whole chains (`uniformity_tests.zig`, each verified against Tint); the cases compare position and first line. The no-crash loop runs the analysis on every module that checks clean.
10. **IR and lowering.** `ir`, `lower`, `ir_print`, `ir_verify`. Tests:
    - golden IR dumps for wgz's own shaders and one synthetic file per lowering rule (for, `&&`/`||`, compound and increment, swizzle store, zero-init, dynamic value-array index, struct IO flattening, transitive `resources`);
    - `ir_verify` (every type concrete, every instruction defined before use, blocks well formed, the emitter's invariants) passes on every accept case of every phase directory and on the consumers' shaders, and the no-crash loops lower and verify every mutant that compiles.
    `compile` now returns a `Module`. Depends on 8 (independent of 9).
    Decisions the emitter relies on (the IR section has the shapes):
    - `wgsl.Phase.lower` is the whole pipeline; `Result.module` is set exactly when `compile` found no error. `lower.lower(gpa, tree, res, checked)` consumes the checker's tables (it adds to the type pool), so it is called once per check.
    - Goldens: `src/port/wgsl/golden/shaders.ir` for wgz's shader set (the composed texts from the shader build step, one `=== shader <name> ===` section per shader), `golden/<name>.ir` for each file of `golden.sources` (the wasm-only shaders outside the set, one `=== shader N ===` section per shader), and `cases/lower/<name>.ir` beside each synthetic lowering case (accept cases, judged by the full pipeline; the generated `cases.zig` carries the golden as `Case.ir`). `golden_tests.zig` compares and never writes; `zig build wgsl-golden` rewrites every golden, like `acid-baseline` for the acid references. Review the diff, then commit.
    - Spans are not in the dump, instruction ids are function-local, and statements take an id without printing it.
    - `wgsl-check` also runs the verifier on files that compile.
    - `ir_interp_tests.zig` is a reference interpreter (no textures) that gives instructions their SPIR-V meaning and traps where SPIR-V is undefined. `// global`, `// run` and `// trap` lines in a `cases/lower` header (grammar in the file) run functions on given inputs and compare results and module-scope variables, which pins semantics the verifier cannot: operand order, matrix fill order, compound operators, short-circuit order, evaluation order, and every guard above.
    - `var<workgroup>` stays supported: no consumer shader uses it, but slice 8 verified its rules against both oracles in nine cases, and lowering it needs only the zero initializer. Barriers and atomics remain out of scope.
    - The checker was tightened where lowering found a hole: a constant abstract value indexed at run time (`array(1, 2)[i]`) and an abstract left operand shifted by a run-time amount (`1 << c`) are concretized there, with the `i32`/`f32` range error, instead of leaving a non-constant abstract expression for lowering to meet.
    - Deviations from the first IR sketch: `Local.init` is gone (a `var` declaration is a `store`, so declarations in loops re-initialize), instructions are per function, `loop` has no `break_if` and `sample` no bias or gradient levels until the checker accepts them, and `Global.init` is set for every `private` variable.

The SPIR-V emitter (01M6SAAWM) can start against slice 10's IR while slice 9 is in progress.
