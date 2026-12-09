//! The WGSL front end's IR (docs/design/wgsl-front-end.md, "IR"): what `lower.zig` produces from the typed tree and what the
//! SPIR-V emitter walks. Every type is concrete, every name is resolved, every conversion and load is an instruction, and
//! evaluation order is the order of instructions in a block.
//!
//! Instructions are stored per function (`Function.insts`) and named by their index there (`InstId`); a `Block` lists the
//! instructions it runs, in order. An instruction is in exactly one block. A value is usable by the instructions after it in
//! the same block and in the blocks nested under those (an `if` arm, a loop body), never after its block ends.
//!
//! Everything lives in the arena `compile` created; indices are `u32`. `ir_verify.zig` states and checks the invariants the
//! emitter relies on, `ir_print.zig` dumps a module as text.
const std = @import("std");
const builtins = @import("builtins.zig");
const directives = @import("directives.zig");
const interface = @import("interface.zig");
const source = @import("source.zig");
const types = @import("types.zig");
const value = @import("value.zig");

/// An index into `Function.insts`.
pub const InstId = u32;
/// An index into `Module.constants`.
pub const ConstId = u32;
/// An index into `Module.globals`.
pub const GlobalId = u32;
/// An index into `Module.functions`.
pub const FuncId = u32;
/// An index into `Function.locals`.
pub const LocalId = u32;
/// The instructions a block runs, in order.
pub const Block = []const InstId;

/// The type id of the module's pool.
pub const TypeId = types.TypeId;
/// A constant value (see `value.zig`); the type is kept beside it in `Const`.
pub const Value = value.Value;
/// A byte range of the source.
pub const Span = source.Span;
/// A pipeline stage.
pub const Stage = interface.Stage;
/// An entry point input or output: a parameter (or the result, `param == null`) or one member of a struct one, bound to a
/// built-in value or a location.
pub const Io = interface.Io;
/// A `@group`/`@binding` pair.
pub const Binding = interface.Binding;

/// A constant: `value` is of type `type` (concrete: bool, i32, u32, f32, f16, i64, u64, or a vector, matrix, array or struct of them). An
/// `f16` scalar is a `Value.f16`.
/// A matrix is a composite of column vectors, a struct a composite of its members; a `splat` stands for equal elements.
pub const Const = struct { type: TypeId, value: Value };

/// A module-scope `var`. `type` is the store type; `binding` is set exactly for resources (uniform, storage, handle).
/// `init` is set for `private` variables (a constant, the zero value when the source gives none) and never for the others.
/// A `workgroup` variable has none, and the emitter always zero-initializes it (an OpConstantNull initializer, which needs
/// `shaderZeroInitializeWorkgroupMemory`).
pub const Global = struct {
    name: []const u8,
    space: types.AddressSpace,
    access: types.Access,
    type: TypeId,
    binding: ?Binding,
    init: ?ConstId,
    span: Span,
};

/// A function parameter, available to the body as `param`.
pub const Param = struct { name: []const u8, type: TypeId, span: Span };

/// A function-scope variable. All of a function's variables are listed here whatever block declares them; the declaration
/// point is the `store` that initializes it.
pub const Local = struct { name: []const u8, type: TypeId, span: Span };

/// A function. `result` is null for none.
pub const Function = struct {
    name: []const u8,
    params: []const Param,
    result: ?TypeId,
    locals: []const Local,
    insts: []const Inst,
    body: Block,
    span: Span,
};

/// An entry point: the function keeps its WGSL parameters and result, the emitter writes the wrapper that loads the input
/// variables, calls it and stores the output variables. `workgroup_size` is set exactly for compute. `resources` are the
/// bound globals the function statically uses, transitively through calls (also in branches never taken): the reflection.
pub const EntryPoint = struct {
    name: []const u8,
    stage: Stage,
    function: FuncId,
    workgroup_size: ?[3]u32,
    inputs: []const Io,
    outputs: []const Io,
    resources: []const GlobalId,
    /// The `immediate` global the entry point uses, if any.
    immediate: ?GlobalId = null,
};

/// A lowered module. `types` is the pool of the checker, which still holds the abstract types and the pointer and reference
/// types the checker used; no global, local, parameter, constant or instruction refers to one of those.
pub const Module = struct {
    types: types.Pool,
    constants: []const Const,
    globals: []const Global,
    /// In dependency order: a function only calls functions with a smaller id.
    functions: []const Function,
    entry_points: []const EntryPoint,
    /// The device features the module's directives need (`enable`, `requires`).
    requires: directives.Needs = .empty,

    /// Whether a function of the module runs a subgroup or quad operation, or an entry point takes a subgroup built-in.
    pub fn usesSubgroups(m: *const Module) bool {
        for (m.functions) |f| for (f.insts) |in| if (in.op == .subgroup) return true;
        for (m.entry_points) |ep| for (ep.inputs) |io| {
            if (io.kind == .builtin and (io.kind.builtin == .subgroup_invocation_id or io.kind.builtin == .subgroup_size)) return true;
        };
        return false;
    }

    /// Whether a type of the module holds an `i64` or `u64`, like `usesF16`: a module whose 64-bit values all folded into
    /// constants of other types has none.
    pub fn usesInt64(m: *const Module) bool {
        for (m.constants) |c| if (m.types.holdsInt64(c.type)) return true;
        for (m.globals) |g| if (m.types.holdsInt64(g.type)) return true;
        for (m.functions) |f| {
            if (f.result) |r| if (m.types.holdsInt64(r)) return true;
            for (f.params) |p| if (m.types.holdsInt64(p.type)) return true;
            for (f.locals) |l| if (m.types.holdsInt64(l.type)) return true;
            for (f.insts) |in| if (in.type) |t| if (m.types.holdsInt64(t)) return true;
        }
        return false;
    }

    /// Whether a global of the module is or holds an `atomic<i64>` or `atomic<u64>`.
    pub fn usesInt64Atomics(m: *const Module) bool {
        for (m.globals) |g| if (m.types.holdsInt64Atomic(g.type)) return true;
        return false;
    }

    /// Whether a type of the module holds an `f16`: a constant's, a global's, a function's result, parameter or local, or an
    /// instruction's. A module whose `f16` values were all folded into constants of other types has none.
    pub fn usesF16(m: *const Module) bool {
        for (m.constants) |c| if (m.types.holdsF16(c.type)) return true;
        for (m.globals) |g| if (m.types.holdsF16(g.type)) return true;
        for (m.functions) |f| {
            if (f.result) |r| if (m.types.holdsF16(r)) return true;
            for (f.params) |p| if (m.types.holdsF16(p.type)) return true;
            for (f.locals) |l| if (m.types.holdsF16(l.type)) return true;
            for (f.insts) |in| if (in.type) |t| if (m.types.holdsF16(t)) return true;
        }
        return false;
    }
};

/// A prefix operator: `-` (signed integers and floats), `!` (bool), `~` (integers); on vectors componentwise.
pub const UnaryOp = builtins.UnaryOp;

/// A binary operator. There is no `&&` or `||` (lowering turns them into control flow).
pub const BinaryOp = enum {
    add,
    sub,
    mul,
    div,
    rem,
    /// `&` and `|` also take bools (logical and, or).
    bit_and,
    bit_or,
    bit_xor,
    shl,
    shr,
    eq,
    ne,
    lt,
    le,
    gt,
    ge,

    /// The IR operator for a WGSL one; null for `&&` and `||`.
    pub fn fromWgsl(op: builtins.BinaryOp) ?BinaryOp {
        return switch (op) {
            .log_and, .log_or => null,
            inline else => |tag| @field(BinaryOp, @tagName(tag)),
        };
    }

    /// Whether the result is a bool (or a vector of bools).
    pub fn isComparison(op: BinaryOp) bool {
        return switch (op) {
            .eq, .ne, .lt, .le, .gt, .ge => true,
            else => false,
        };
    }
};

/// A built-in function that stays a call in the IR: the math functions, `dot`/`cross`/`length`, and `arrayLength`. `select` and
/// the texture functions have instructions of their own.
pub const BuiltinFn = enum {
    abs,
    atan2,
    clamp,
    cos,
    cosh,
    cross,
    dot,
    exp,
    floor,
    fract,
    fwidth,
    inverseSqrt,
    length,
    log,
    max,
    min,
    mix,
    normalize,
    pow,
    reflect,
    round,
    sin,
    smoothstep,
    sqrt,
    step,
    arrayLength,

    /// The IR function for a WGSL one; null for `select` and the texture functions.
    pub fn fromWgsl(f: builtins.Fn) ?BuiltinFn {
        return std.meta.stringToEnum(BuiltinFn, @tagName(f));
    }
};

/// The memory a `barrier` orders, besides waiting for the whole workgroup (WGSL's synchronization built-ins: each is a control
/// barrier with acquire/release semantics at workgroup scope).
pub const Barrier = enum {
    /// `workgroupBarrier()`: the `workgroup` address space.
    workgroup,
    /// `storageBarrier()`: the `storage` address space.
    storage,
    /// `textureBarrier()`: storage textures (the `handle` address space).
    texture,
};

/// A subgroup or quad operation (`enable subgroups;`). The reductions and scans take one numeric scalar or vector value and give
/// one of its type; `bit_and`, `bit_or` and `bit_xor` take integers only.
pub const SubgroupOp = enum {
    /// No operand; a `bool`: whether the invocation is the subgroup's first active one.
    elect,
    /// One `bool`; a `bool`.
    all,
    any,
    /// One `bool`; a `vec4<u32>`: bit `i` of the 128-bit mask is the operand of the invocation in lane `i`.
    ballot,
    /// A value and a lane: a constant `i32` or `u32`, not negative (a quad's below 4).
    broadcast,
    /// One value: that of the first active invocation.
    broadcast_first,
    /// A value and a lane (`i32` or `u32`, any value) whose value the result is.
    shuffle,
    shuffle_xor,
    shuffle_up,
    shuffle_down,
    add,
    mul,
    min,
    max,
    bit_and,
    bit_or,
    bit_xor,
    /// The scans: the operation over the values of the lanes up to this one (inclusive) or before it (exclusive; the identity in
    /// the first lane).
    inclusive_add,
    inclusive_mul,
    exclusive_add,
    exclusive_mul,
    /// A value and a constant lane of the quad (0 to 3): that lane's value.
    quad_broadcast,
    /// The value of the quad's neighbour across x, across y, or diagonally.
    quad_swap_x,
    quad_swap_y,
    quad_swap_diagonal,

    /// The IR operation for a WGSL subgroup or quad function.
    pub fn fromWgsl(f: builtins.Fn) SubgroupOp {
        return switch (f) {
            .subgroupElect => .elect,
            .subgroupAll => .all,
            .subgroupAny => .any,
            .subgroupBallot => .ballot,
            .subgroupBroadcast => .broadcast,
            .subgroupBroadcastFirst => .broadcast_first,
            .subgroupShuffle => .shuffle,
            .subgroupShuffleXor => .shuffle_xor,
            .subgroupShuffleUp => .shuffle_up,
            .subgroupShuffleDown => .shuffle_down,
            .subgroupAdd => .add,
            .subgroupMul => .mul,
            .subgroupMin => .min,
            .subgroupMax => .max,
            .subgroupAnd => .bit_and,
            .subgroupOr => .bit_or,
            .subgroupXor => .bit_xor,
            .subgroupInclusiveAdd => .inclusive_add,
            .subgroupInclusiveMul => .inclusive_mul,
            .subgroupExclusiveAdd => .exclusive_add,
            .subgroupExclusiveMul => .exclusive_mul,
            .quadBroadcast => .quad_broadcast,
            .quadSwapX => .quad_swap_x,
            .quadSwapY => .quad_swap_y,
            .quadSwapDiagonal => .quad_swap_diagonal,
            else => unreachable, // not a subgroup function
        };
    }
};

/// An atomic operation on an `atomic<T>` (`T` an `i32`, `u32`, `i64` or `u64`) in `workgroup` or `storage` memory.
pub const AtomicOp = enum {
    /// No operand besides the pointer; the value.
    load,
    /// One operand, the value to store. No result.
    store,
    /// One operand; the value the memory held before.
    add,
    sub,
    max,
    min,
    bit_and,
    bit_or,
    bit_xor,
    exchange,
    /// Two operands, the value to compare with and the value to store when it equals the memory's; the value the memory held
    /// before (lowering compares it with the first operand for whether the exchange happened).
    compare_exchange,

    /// The IR operation for a WGSL atomic function.
    pub fn fromWgsl(f: builtins.Fn) AtomicOp {
        return switch (f) {
            .atomicLoad => .load,
            .atomicStore => .store,
            .atomicAdd => .add,
            .atomicSub => .sub,
            .atomicMax => .max,
            .atomicMin => .min,
            .atomicAnd => .bit_and,
            .atomicOr => .bit_or,
            .atomicXor => .bit_xor,
            .atomicExchange => .exchange,
            .atomicCompareExchangeWeak => .compare_exchange,
            else => unreachable, // not an atomic function
        };
    }
};

/// How a `sample` picks the mip level.
pub const Level = union(enum) {
    /// Implicit (fragment shaders): derivatives of the coordinates.
    auto,
    /// An explicit level, an `f32` value.
    lod: InstId,
};

/// `base[index]` with an index that is not a constant.
pub const Access = struct {
    base: InstId,
    /// A `u32` value in range: lowering clamps it with `min(index, count - 1)` (an `i32` index converted first) wherever WGSL
    /// requires an in-range access. Not clamped, because the Vulkan robustness features cover it: any index into a pointer to
    /// `uniform` or `storage` memory (`robustBufferAccess`), and an index into a runtime-sized array.
    index: InstId,
    /// Set when `base` is a value (not a pointer) of array or matrix type: SPIR-V can only index such a value with a constant,
    /// so the emitter stores it to a function variable and indexes that. Never set otherwise (a vector value is indexed in
    /// place).
    spill: bool,
};

/// A vector built from components of another: `n` indices into `base`'s components (2 to 4; one component is `access_const`).
pub const Swizzle = struct { base: InstId, comps: [4]u8, n: u8 };

/// A texture sample.
pub const Sample = struct {
    /// A `texture_2d<f32>` value (a load of the global).
    texture: InstId,
    /// A `sampler` value.
    sampler: InstId,
    /// `vec2<f32>`.
    coords: InstId,
    level: Level,
    /// A constant `vec2<i32>`.
    offset: ?ConstId,
};

/// The operation of an instruction. Operands are earlier instructions of the function. `Inst.type` is the type of the value an
/// instruction produces; it is null exactly for the instructions marked "no value".
pub const Op = union(enum) {
    /// A constant of type `Inst.type`.
    constant: ConstId,
    /// The function's parameter `n`. The only instructions that produce parameters; all at the top of the body.
    param: u32,
    /// The address of a module-scope variable: `ptr<space, store, access>`.
    global_ptr: GlobalId,
    /// The address of a function-scope variable: `ptr<function, store, read_write>`.
    local_ptr: LocalId,
    /// The value a pointer points at.
    load: InstId,
    /// `base[index]` for a dynamic index. A pointer base gives a pointer to the element (OpAccessChain), a value base the
    /// element value; see `Access.spill`.
    access: Access,
    /// A struct member, or an array, vector or matrix element at a constant index (in range). A pointer base gives a pointer
    /// (OpAccessChain), a value base the value (OpCompositeExtract). A matrix element is a column.
    access_const: struct { base: InstId, index: u32 },
    /// `base.xyz`-style reads of two to four components of a vector value.
    swizzle: Swizzle,
    /// A scalar repeated into a vector of `Inst.type`. Also how a scalar operand meets a vector (see `binary`).
    splat: InstId,
    /// A vector, matrix, array or struct of `Inst.type` from its parts, in order: a vector takes scalars and vectors (their
    /// components flattened), a matrix its column vectors, an array its elements, a struct its members.
    compose: []const InstId,
    /// The scalar or vector conversion to `Inst.type` (same shape, a different component type) of the operand: `f32(i)`,
    /// `vec3f(vu)`, `bool(x)`. A float to integer conversion only ever takes an operand lowering has clamped into the target's range
    /// (and `NaN` made 0), so it is the plain truncating instruction; that operand is an `f32`, since lowering converts an `f16`
    /// to `f32` first. Between `f32` and `f16` it is the float conversion (rounding to nearest), in either direction. A matrix
    /// is converted column by column (`access_const`, `convert`, `compose`). Never between equal types.
    convert: InstId,
    unary: struct { op: UnaryOp, arg: InstId },
    /// Both operands have one type, and the result is it (or the bool type of the same shape for a comparison), except:
    /// a shift's right operand is `u32` (or a vector of them), and the products `mat * vec`, `vec * mat`, `mat * mat`,
    /// `mat * scalar` and `scalar * mat`, whose operand types decide the SPIR-V instruction. A scalar meeting a vector has
    /// been `splat` by lowering, so no other mixed shape appears. An integer `/` or `%` has a divisor lowering made safe (never
    /// 0, and never -1 under the most negative `i32`: `x / 0` is `x`, `x % 0` is 0), a shift amount is reduced modulo 32 (or is a
    /// constant below it), so none of these is undefined in SPIR-V. Matrix `+` and `-` are column by column in SPIR-V.
    binary: struct { op: BinaryOp, lhs: InstId, rhs: InstId },
    /// `cond ? if_true : if_false`. A scalar `cond` for scalar values, else a bool vector of the values' size.
    select: struct { cond: InstId, if_true: InstId, if_false: InstId },
    /// A call of a built-in function. All arguments have one type (a scalar meeting a vector in `mix` is `splat`), the result is
    /// that type, except `dot` and `length` (its scalar) and `arrayLength` (one pointer argument, to a runtime-sized array
    /// in `storage`: a global, or a member of a global struct; the result is `u32`).
    builtin: struct { fn_: BuiltinFn, args: []const InstId },
    sample: Sample,
    /// `textureLoad`: `vec2` integer coordinates; `level` for sampled textures, null for storage ones.
    load_texel: struct { texture: InstId, coords: InstId, level: ?InstId },
    /// `textureStore`. No value.
    store_texel: struct { texture: InstId, coords: InstId, value: InstId },
    /// `textureDimensions`: a `vec2<u32>`; `level` (null for level 0) only for sampled textures.
    dimensions: struct { texture: InstId, level: ?InstId },
    /// A call of a user function; `Inst.type` is its result, null for none.
    call: struct { func: FuncId, args: []const InstId },
    /// Writes `value` through `ptr`. No value.
    store: struct { ptr: InstId, value: InstId },
    /// No value. Both arms are blocks (possibly empty); control continues after the instruction when an arm ends without a
    /// terminator.
    if_: struct { cond: InstId, then: Block, else_: Block },
    /// No value. `body` repeats until a `break`; a `continue` (or the body ending without a terminator) runs `continuing`, then
    /// the body again. `break` leaves the loop; a `for` loop's exit test is an `if` at the start of its body.
    loop: struct { body: Block, continuing: Block },
    /// No value. Leaves the innermost loop.
    break_,
    /// No value. Runs the innermost loop's `continuing`.
    continue_,
    /// No value. The result of a function with one, else null.
    return_: ?InstId,
    /// No value. The invocation becomes a helper invocation (OpDemoteToHelperInvocationEXT, SPV_EXT_demote_to_helper_invocation, Vulkan
    /// 1.3's `shaderDemoteToHelperInvocation`): execution continues, but it writes nothing to memory and its outputs are discarded.
    /// Not a terminator. Only fragment entry points reach one.
    discard,
    /// No value. `workgroupBarrier()`, `storageBarrier()` or `textureBarrier()`: every invocation of the workgroup waits here, and
    /// what it wrote before to the memory `Barrier` names is visible to all of them after. Only compute entry points reach one.
    /// `workgroupUniformLoad(p)` is a `load` between two workgroup barriers; `workgroup_init.zig` adds a workgroup barrier too.
    barrier: Barrier,
    /// A subgroup or quad operation. All operands are earlier instructions; `Inst.type` is the result's. Only compute and fragment
    /// entry points reach one (verified), in control flow the front end proved subgroup-uniform.
    subgroup: struct { op: SubgroupOp, args: []const InstId },
    /// An atomic operation on the `atomic<T>` that `ptr` points at (`ptr<workgroup|storage, atomic<T>, read_write>`); `args` are the
    /// operands `AtomicOp` names, all of type `T`, and `Inst.type` is `T`, null exactly for `store`.
    atomic: struct { op: AtomicOp, ptr: InstId, args: []const InstId },

    /// Whether the instruction produces no value.
    pub fn isStatement(op: Op) bool {
        return switch (op) {
            .store, .store_texel, .if_, .loop, .break_, .continue_, .return_, .discard, .barrier => true,
            .atomic => |a| a.op == .store,
            else => false,
        };
    }

    /// Whether the instruction ends its block (nothing follows it there). `discard` does not: the invocation goes on.
    pub fn isTerminator(op: Op) bool {
        return switch (op) {
            .break_, .continue_, .return_ => true,
            else => false,
        };
    }
};

/// An instruction: what it does, the source it comes from, and the type of its value.
pub const Inst = struct {
    op: Op,
    span: Span,
    type: ?TypeId,
};
