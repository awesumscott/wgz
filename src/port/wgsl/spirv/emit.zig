//! The IR walk: turns a lowered `ir.Module` into SPIR-V 1.3 (docs/design/spirv-emitter.md). The emitter trusts `ir_verify`'s
//! invariants and has no error path for bad IR; its switches over IR operations are exhaustive, so a new construct is a compile
//! error here.
const std = @import("std");
const ir = @import("../ir.zig");
const types = @import("../types.zig");
const interface = @import("../interface.zig");
const resolve = @import("../resolve.zig");
const value_mod = @import("../value.zig");
const spec = @import("spec.zig");
const builder_mod = @import("builder.zig");
const reflect = @import("reflect.zig");
const workgroup_init = @import("../workgroup_init.zig");

const Allocator = std.mem.Allocator;
const Builder = builder_mod.Builder;
const Id = builder_mod.Id;
const Words = builder_mod.Words;
const TypeId = types.TypeId;
const Value = value_mod.Value;

/// Emission options.
pub const Options = struct {
    /// Write `OpName` and `OpMemberName` for functions, parameters, locals, globals, IO variables, structs and their members.
    debug_names: bool = true,
    /// Emit every function, not only those an entry point reaches, and declare `Linkage` when the module has no entry point, so
    /// that it stays valid. For the golden dumps, which show the code of modules without entry points.
    every_function: bool = false,
    /// Emit for a Vulkan 1.1 device, which the port's 1.1 path runs on (`docs/design/android.md`, G5) and which lacks Vulkan
    /// 1.3's `shaderDemoteToHelperInvocation`, `shaderZeroInitializeWorkgroupMemory` and `robustImageAccess`. `discard` sets a
    /// private flag instead of demoting: the invocation runs on, a write to a buffer or texture waits on the flag, and the
    /// fragment entry point's wrapper ends with `OpKill` when it is set, so derivatives after a `discard` are those of WGSL.
    /// Workgroup variables are zeroed by code (`workgroup_init.zeroWorkgroup`). `textureLoad` clamps its level and coordinates
    /// into the texture, and `textureStore` writes nothing outside it. Vulkan 1.1 has no `uniformBufferStandardLayout`, so a
    /// uniform buffer holding a matrix whose columns are less than 16 bytes apart (two rows of `f32`, or `f16`) is in the extended layout (`Layout.uniform`). A
    /// module with none of these is the same either way.
    vulkan_1_1: bool = false,
};

/// A finished module.
pub const Output = struct {
    /// The SPIR-V words, header first.
    words: []const u32,
    /// What a pipeline needs to know about the entry points.
    reflection: reflect.Reflection,
};

/// Whether a workgroup variable of `module` is or holds an atomic.
fn holdsWorkgroupAtomic(module: *const ir.Module) bool {
    for (module.globals) |g| if (g.space == .workgroup and module.types.holdsAtomic(g.type)) return true;
    return false;
}

/// What `emit` can fail with: only running out of memory, since it emits every IR operation.
pub const Error = Allocator.Error;

/// Emits `module`, which must pass `ir_verify`. Everything is allocated in `arena`.
pub fn emit(arena: Allocator, module: *const ir.Module, opts: Options) Error!Output {
    // Workgroup memory is zeroed by code on the 1.1 path, and where it holds an atomic on every path: lavapipe (Mesa 25.0.7) leaves a
    // workgroup atomic its initializer's zero out, which the shader then sees as garbage.
    const zeroed_by_code = opts.vulkan_1_1 or holdsWorkgroupAtomic(module);
    const m = if (zeroed_by_code) try workgroup_init.zeroWorkgroup(arena, module.*) else module.*;
    var e: Emitter = .{
        .arena = arena,
        .m = &m,
        .pool = &m.types,
        .opts = opts,
        .zeroed_by_code = zeroed_by_code,
        .b = Builder.init(arena),
        .global_infos = try arena.alloc(?GlobalInfo, module.globals.len),
        .func_ids = try arena.alloc(Id, module.functions.len),
    };
    @memset(e.global_infos, null);
    try e.run();
    // The reflection is the source module's, which the zeroing adds nothing to that it shows: both variants share it.
    return .{ .words = try e.b.finish(), .reflection = try reflect.reflect(arena, module) };
}

/// How a type is laid out. Arrays and structs carry their layout in decorations, and Vulkan forbids explicit layout on the types
/// of `Function`, `Private` and `Workgroup` variables, so such a type exists once per layout: `plain` carries none, `explicit`
/// has `ArrayStride` and `Offset`s, and `block` (a struct only) is `explicit` plus `Block`. `uniform` and `uniform_block` are
/// `explicit` and `block` in Vulkan 1.1's extended uniform layout (`Options.vulkan_1_1`), whose matrix columns are 16 bytes apart:
/// a matrix whose columns are closer (`isNarrow`: two rows of `f32`, any `f16` one) is its column vectors, members of the struct
/// that holds it, or of a struct of their own (`columnsType`) as an array element. Only a type that holds one has them; any other is `explicit` or `block` there.
const Layout = enum { plain, explicit, block, uniform, uniform_block };

/// The SPIR-V value of an IR instruction. A pointer's layout is its pointee's. `konst` is set for a `constant` instruction, which
/// is interned afresh in whatever layout a use asks for. `loaded` marks a pointer into a `uniform`-layout buffer that reached a
/// narrow matrix, which has no SPIR-V pointer there: `id` is the plain value it points at, read once (a uniform buffer does not
/// change while a shader runs), and loads and accesses through it take parts of that value.
/// `nonuniform` marks a texture or sampler, or a pointer to one, that may differ between invocations: an element of a binding
/// array at a dynamic index, or a parameter in a module with binding arrays. Its uses that reach a descriptor are `NonUniform`.
const Val = struct { id: Id, layout: Layout = .plain, konst: ?ir.ConstId = null, loaded: bool = false, nonuniform: bool = false };

const TypeKey = struct { t: TypeId, l: Layout };

const WordCtx = struct {
    pub fn hash(_: WordCtx, k: []const u32) u64 {
        return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(k));
    }
    pub fn eql(_: WordCtx, a: []const u32, b: []const u32) bool {
        return std.mem.eql(u32, a, b);
    }
};

/// Instructions keyed by their words (opcode, then operands without the result id).
const WordMap = std.HashMapUnmanaged([]const u32, Id, WordCtx, std.hash_map.default_max_load_percentage);

const GlobalInfo = struct {
    /// The variable.
    id: Id,
    /// Set for a buffer whose store type is not a struct: the variable is a block struct holding it as member 0.
    wrapped: bool,
    /// The layout of what the variable points at.
    layout: Layout,
};

const FnCtx = struct {
    f: *const ir.Function,
    vals: []Val,
    locals: []Id,
    /// The spill variable of each spilled `access`, by instruction.
    spills: []Id,
    params: []Id,
    body: Words = .empty,
    /// The label of the block being written (a phi names the blocks its values come from).
    block: Id = 0,
    /// The enclosing loops, innermost last: where `break` and `continue` branch.
    loops: std.ArrayList(LoopTargets) = .empty,
};

const LoopTargets = struct { merge: Id, continue_target: Id };

/// The texel formats of `texture_storage_2d`: SPIR-V's format, and whether it needs `StorageImageExtendedFormats`. `bgra8unorm`
/// is `Unknown` and needs `StorageImageWriteWithoutFormat` instead.
const Format = struct { image: spec.ImageFormat, extended: bool = true };

const formats = std.StaticStringMap(Format).initComptime(.{
    .{ "rgba8unorm", Format{ .image = .Rgba8, .extended = false } },
    .{ "rgba8snorm", Format{ .image = .Rgba8Snorm, .extended = false } },
    .{ "rgba8uint", Format{ .image = .Rgba8ui, .extended = false } },
    .{ "rgba8sint", Format{ .image = .Rgba8i, .extended = false } },
    .{ "rgba16uint", Format{ .image = .Rgba16ui, .extended = false } },
    .{ "rgba16sint", Format{ .image = .Rgba16i, .extended = false } },
    .{ "rgba16float", Format{ .image = .Rgba16f, .extended = false } },
    .{ "r32uint", Format{ .image = .R32ui, .extended = false } },
    .{ "r32sint", Format{ .image = .R32i, .extended = false } },
    .{ "r32float", Format{ .image = .R32f, .extended = false } },
    .{ "rgba32uint", Format{ .image = .Rgba32ui, .extended = false } },
    .{ "rgba32sint", Format{ .image = .Rgba32i, .extended = false } },
    .{ "rgba32float", Format{ .image = .Rgba32f, .extended = false } },
    .{ "bgra8unorm", Format{ .image = .Unknown, .extended = false } },
    .{ "rg32uint", Format{ .image = .Rg32ui } },
    .{ "rg32sint", Format{ .image = .Rg32i } },
    .{ "rg32float", Format{ .image = .Rg32f } },
    .{ "r8unorm", Format{ .image = .R8 } },
    .{ "r8snorm", Format{ .image = .R8Snorm } },
    .{ "r8uint", Format{ .image = .R8ui } },
    .{ "r8sint", Format{ .image = .R8i } },
    .{ "rg8unorm", Format{ .image = .Rg8 } },
    .{ "rg8snorm", Format{ .image = .Rg8Snorm } },
    .{ "rg8uint", Format{ .image = .Rg8ui } },
    .{ "rg8sint", Format{ .image = .Rg8i } },
    .{ "r16uint", Format{ .image = .R16ui } },
    .{ "r16sint", Format{ .image = .R16i } },
    .{ "r16float", Format{ .image = .R16f } },
    .{ "r16unorm", Format{ .image = .R16 } },
    .{ "r16snorm", Format{ .image = .R16Snorm } },
    .{ "rg16uint", Format{ .image = .Rg16ui } },
    .{ "rg16sint", Format{ .image = .Rg16i } },
    .{ "rg16float", Format{ .image = .Rg16f } },
    .{ "rg16unorm", Format{ .image = .Rg16 } },
    .{ "rg16snorm", Format{ .image = .Rg16Snorm } },
    .{ "rgba16unorm", Format{ .image = .Rgba16 } },
    .{ "rgba16snorm", Format{ .image = .Rgba16Snorm } },
    .{ "rgb10a2uint", Format{ .image = .Rgb10a2ui } },
    .{ "rgb10a2unorm", Format{ .image = .Rgb10A2 } },
    .{ "rg11b10ufloat", Format{ .image = .R11fG11fB10f } },
});

fn storageClass(space: types.AddressSpace) spec.StorageClass {
    return switch (space) {
        .function => .Function,
        .private => .Private,
        .workgroup => .Workgroup,
        .uniform => .Uniform,
        .storage => .StorageBuffer,
        .immediate => .PushConstant,
        .handle => .UniformConstant,
    };
}

/// The layout of an element or member of something laid out as `l`.
fn childLayout(l: Layout) Layout {
    return switch (l) {
        .plain => .plain,
        .explicit, .block => .explicit,
        .uniform, .uniform_block => .uniform,
    };
}

/// Whether `l` is one of the extended uniform layouts.
fn isUniform(l: Layout) bool {
    return l == .uniform or l == .uniform_block;
}

/// The component kind of a type: signed or unsigned integer, float, bool. Indexes the operator tables.
const Kind = enum(u2) { s, u, f, b };

/// The SPIR-V instruction of each binary operator by its operands' component kind (`Kind` order); null where WGSL has no such
/// operator. Matrix products are chosen by shape instead.
const binary_ops = std.EnumArray(ir.BinaryOp, [4]?spec.Op).init(.{
    .add = .{ .IAdd, .IAdd, .FAdd, null },
    .sub = .{ .ISub, .ISub, .FSub, null },
    .mul = .{ .IMul, .IMul, .FMul, null },
    .div = .{ .SDiv, .UDiv, .FDiv, null },
    // WGSL's `%` truncates, as OpSRem and OpFRem do (the result takes the dividend's sign).
    .rem = .{ .SRem, .UMod, .FRem, null },
    .bit_and = .{ .BitwiseAnd, .BitwiseAnd, null, .LogicalAnd },
    .bit_or = .{ .BitwiseOr, .BitwiseOr, null, .LogicalOr },
    .bit_xor = .{ .BitwiseXor, .BitwiseXor, null, null },
    .shl = .{ .ShiftLeftLogical, .ShiftLeftLogical, null, null },
    .shr = .{ .ShiftRightArithmetic, .ShiftRightLogical, null, null },
    .eq = .{ .IEqual, .IEqual, .FOrdEqual, .LogicalEqual },
    // Unordered: NaN != x is true, as in WGSL.
    .ne = .{ .INotEqual, .INotEqual, .FUnordNotEqual, .LogicalNotEqual },
    .lt = .{ .SLessThan, .ULessThan, .FOrdLessThan, null },
    .le = .{ .SLessThanEqual, .ULessThanEqual, .FOrdLessThanEqual, null },
    .gt = .{ .SGreaterThan, .UGreaterThan, .FOrdGreaterThan, null },
    .ge = .{ .SGreaterThanEqual, .UGreaterThanEqual, .FOrdGreaterThanEqual, null },
});

/// The SPIR-V instruction of each prefix operator by its operand's component kind.
const unary_ops = std.EnumArray(ir.UnaryOp, [4]?spec.Op).init(.{
    .neg = .{ .SNegate, null, .FNegate, null },
    .not = .{ null, null, null, .LogicalNot },
    .complement = .{ .Not, .Not, null, null },
});

/// The conversion between numeric component kinds, by result kind, then operand kind.
const convert_ops = [3][3]?spec.Op{
    .{ null, .Bitcast, .ConvertFToS },
    .{ .Bitcast, null, .ConvertFToU },
    .{ .ConvertSToF, .ConvertUToF, null },
};

/// The `GLSL.std.450` instruction of each built-in function by its first argument's component kind; null where there is none
/// (the functions `builtin` writes otherwise, and `abs` of `u32`, which is its operand).
const glsl_ops = std.EnumArray(ir.BuiltinFn, [3]?spec.Glsl).initDefault(.{ null, null, null }, .{
    .abs = .{ .SAbs, null, .FAbs },
    .atan2 = .{ null, null, .Atan2 },
    .cos = .{ null, null, .Cos },
    .cosh = .{ null, null, .Cosh },
    .sin = .{ null, null, .Sin },
    .exp = .{ null, null, .Exp },
    .log = .{ null, null, .Log },
    .pow = .{ null, null, .Pow },
    .sqrt = .{ null, null, .Sqrt },
    .inverseSqrt = .{ null, null, .InverseSqrt },
    .floor = .{ null, null, .Floor },
    .fract = .{ null, null, .Fract },
    // WGSL rounds halfway cases to even.
    .round = .{ null, null, .RoundEven },
    .min = .{ .SMin, .UMin, .FMin },
    .max = .{ .SMax, .UMax, .FMax },
    .mix = .{ null, null, .FMix },
    .smoothstep = .{ null, null, .SmoothStep },
    .step = .{ null, null, .Step },
    .cross = .{ null, null, .Cross },
    .length = .{ null, null, .Length },
    .normalize = .{ null, null, .Normalize },
    .reflect = .{ null, null, .Reflect },
});

const Emitter = struct {
    arena: Allocator,
    m: *const ir.Module,
    pool: *const types.Pool,
    opts: Options,
    b: Builder,
    words_map: WordMap = .empty,
    ir_types: std.AutoHashMapUnmanaged(TypeKey, Id) = .empty,
    wrappers: std.AutoHashMapUnmanaged(TypeId, Id) = .empty,
    /// `wrapperType`'s structs in the extended uniform layout.
    uniform_wrappers: std.AutoHashMapUnmanaged(TypeId, Id) = .empty,
    /// The struct of a narrow matrix's columns, by matrix type (`columnsType`).
    columns: std.AutoHashMapUnmanaged(TypeId, Id) = .empty,
    global_infos: []?GlobalInfo,
    func_ids: []Id,
    reachable: []bool = &.{},
    /// The `GLSL.std.450` import, once used.
    glsl_set: ?Id = null,
    /// With `vulkan_1_1`, the private bool a `discard` sets, when a reachable function has one.
    discarded: ?Id = null,
    /// Whether workgroup memory is zeroed by the entry points' code (`workgroup_init`), not by the variables' initializers.
    zeroed_by_code: bool = false,
    /// Whether the module has a binding array, so that a texture or sampler may come from one non-uniformly.
    binding_arrays: bool = false,

    fn run(e: *Emitter) Error!void {
        try e.b.capability(.Shader);
        if (e.opts.every_function and e.m.entry_points.len == 0) try e.b.capability(.Linkage);
        try e.b.put(&e.b.memory_model, .MemoryModel, &.{ @backingInt(spec.AddressingModel.Logical), @backingInt(spec.MemoryModel.GLSL450) });
        try e.markReachable();
        for (e.m.globals) |g| e.binding_arrays = e.binding_arrays or e.pool.get(g.type) == .binding_array;
        if (e.opts.vulkan_1_1 and e.reachesDiscard()) {
            const bool_ty = try e.tyId(.bool, .plain);
            const id = e.b.newId();
            try e.b.put(&e.b.globals, .Variable, &.{ try e.pointerTo(.Private, bool_ty), id, @backingInt(spec.StorageClass.Private), try e.constInst(.ConstantFalse, bool_ty, &.{}) });
            if (e.opts.debug_names) try e.b.name(id, "wgz_discarded");
            e.discarded = id;
        }
        for (e.m.functions, 0..) |_, fi| {
            if (e.reachable[fi]) e.func_ids[fi] = e.b.newId();
        }
        for (e.m.functions, 0..) |*f, fi| {
            if (e.reachable[fi]) try e.function(f, e.func_ids[fi]);
        }
        for (e.m.entry_points) |*ep| try e.entryPoint(ep);
    }

    /// The functions the entry points reach through calls (every function with `every_function`). A callee's id is smaller than
    /// its caller's.
    fn markReachable(e: *Emitter) Allocator.Error!void {
        e.reachable = try e.arena.alloc(bool, e.m.functions.len);
        @memset(e.reachable, e.opts.every_function);
        for (e.m.entry_points) |ep| e.reachable[ep.function] = true;
        var fi = e.m.functions.len;
        while (fi > 0) {
            fi -= 1;
            if (!e.reachable[fi]) continue;
            for (e.m.functions[fi].insts) |in| {
                if (in.op == .call) e.reachable[in.op.call.func] = true;
            }
        }
    }

    /// Whether a function `markReachable` marked holds a `discard`.
    fn reachesDiscard(e: *const Emitter) bool {
        for (e.m.functions, e.reachable) |f, reached| {
            if (!reached) continue;
            for (f.insts) |in| if (in.op == .discard) return true;
        }
        return false;
    }

    // ---- interned instructions ----

    /// A type-section instruction `op %id operands...`, once.
    fn typeInst(e: *Emitter, op: spec.Op, operands: []const u32) Allocator.Error!Id {
        const key = try e.arena.alloc(u32, operands.len + 1);
        key[0] = @backingInt(op);
        @memcpy(key[1..], operands);
        const slot = try e.words_map.getOrPut(e.arena, key);
        if (slot.found_existing) return slot.value_ptr.*;
        const id = e.b.newId();
        slot.value_ptr.* = id;
        try e.b.putJoined(&e.b.globals, op, &.{id}, operands);
        return id;
    }

    /// A constant-section instruction `op %type %id operands...`, once.
    fn constInst(e: *Emitter, op: spec.Op, ty: Id, operands: []const u32) Allocator.Error!Id {
        const key = try e.arena.alloc(u32, operands.len + 2);
        key[0] = @backingInt(op);
        key[1] = ty;
        @memcpy(key[2..], operands);
        const slot = try e.words_map.getOrPut(e.arena, key);
        if (slot.found_existing) return slot.value_ptr.*;
        const id = e.b.newId();
        slot.value_ptr.* = id;
        try e.b.putJoined(&e.b.globals, op, &.{ ty, id }, operands);
        return id;
    }

    fn constU32(e: *Emitter, n: u32) Allocator.Error!Id {
        return e.constInst(.Constant, try e.tyId(.u32, .plain), &.{n});
    }

    fn pointerTo(e: *Emitter, sc: spec.StorageClass, pointee: Id) Allocator.Error!Id {
        return e.typeInst(.TypePointer, &.{ @backingInt(sc), pointee });
    }

    fn voidType(e: *Emitter) Allocator.Error!Id {
        return e.typeInst(.TypeVoid, &.{});
    }

    // ---- types ----

    fn sensitive(e: *const Emitter, t: TypeId) bool {
        return switch (e.pool.get(t)) {
            .array, .@"struct" => true,
            else => false,
        };
    }

    /// The layout a value of type `t` has when asked for `l`: only arrays and structs have one, only a struct is a block, and only
    /// a type holding a narrow matrix has an extended uniform one.
    fn norm(e: *const Emitter, t: TypeId, l: Layout) Layout {
        if (!e.sensitive(t)) return .plain;
        const array = e.pool.get(t) == .array;
        return switch (l) {
            .plain, .explicit => l,
            .block => if (array) .explicit else .block,
            .uniform => if (e.holdsNarrow(t)) .uniform else .explicit,
            .uniform_block => if (!e.holdsNarrow(t)) e.norm(t, .block) else if (array) .uniform else .uniform_block,
        };
    }

    /// Whether `t` is a matrix whose columns are less than 16 bytes apart (`columnStride`): two rows of `f32`, or `f16`. Vulkan
    /// 1.1's uniform layout cannot express it.
    fn isNarrow(e: *const Emitter, t: TypeId) bool {
        return e.pool.get(t) == .mat and columnStride(e.pool.get(t).mat) < 16;
    }

    /// How far apart the columns of a matrix of shape `mt` are: its column vector's alignment (WGSL's layout), 8 or 16 bytes for
    /// `f32` and 4 or 8 for `f16`.
    fn columnStride(mt: @FieldType(types.Type, "mat")) u32 {
        const component: u32 = if (mt.elem == .f16) 2 else 4;
        return component * @as(u32, if (mt.rows == 2) 2 else 4);
    }

    /// Whether `t` is or holds a narrow matrix (`isNarrow`).
    fn holdsNarrow(e: *const Emitter, t: TypeId) bool {
        return switch (e.pool.get(t)) {
            .mat => e.isNarrow(t),
            .array => |a| e.holdsNarrow(a.elem),
            .@"struct" => for (e.pool.structInfo(t).members) |m| {
                if (e.holdsNarrow(m.type)) break true;
            } else false,
            else => false,
        };
    }

    /// The SPIR-V vector type of a column of matrix type `t`.
    fn columnType(e: *Emitter, t: TypeId) Allocator.Error!Id {
        const mt = e.pool.get(t).mat;
        return e.typeInst(.TypeVector, &.{ try e.tyId(mt.elem, .plain), mt.rows });
    }

    /// `struct { column 0, column 1, ... }` with the columns of narrow matrix `t` at their stride: how an array element of `t` is
    /// laid out in the extended uniform layout.
    fn columnsType(e: *Emitter, t: TypeId) Allocator.Error!Id {
        if (e.columns.get(t)) |id| return id;
        const cols = e.pool.get(t).mat.cols;
        const ids = try e.arena.alloc(u32, cols + 1);
        @memset(ids[1..], try e.columnType(t));
        ids[0] = e.b.newId();
        try e.b.put(&e.b.globals, .TypeStruct, ids);
        const stride = columnStride(e.pool.get(t).mat);
        for (0..cols) |k| try e.b.decorateMember(ids[0], @intCast(k), .Offset, &.{@as(u32, @intCast(k)) * stride});
        try e.columns.put(e.arena, t, ids[0]);
        return ids[0];
    }

    /// The index in the extended uniform layout of member `k` of struct `t`: a narrow matrix before it takes one per column.
    fn flatIndex(e: *const Emitter, t: TypeId, k: u32) u32 {
        var n: u32 = 0;
        for (e.pool.structInfo(t).members[0..k]) |m| n += if (e.isNarrow(m.type)) e.pool.get(m.type).mat.cols else 1;
        return n;
    }

    /// The SPIR-V type of IR type `t` in layout `layout`. A pointer type is a pointer to its store type in that layout (the
    /// pointer itself has none, so `layout` is the pointee's).
    fn tyId(e: *Emitter, t: TypeId, layout: Layout) Allocator.Error!Id {
        switch (e.pool.get(t)) {
            .bool => return e.typeInst(.TypeBool, &.{}),
            .i32, .abstract_int => return e.typeInst(.TypeInt, &.{ 32, 1 }),
            .u32 => return e.typeInst(.TypeInt, &.{ 32, 0 }),
            .i64 => {
                try e.b.capability(.Int64);
                return e.typeInst(.TypeInt, &.{ 64, 1 });
            },
            .u64 => {
                try e.b.capability(.Int64);
                return e.typeInst(.TypeInt, &.{ 64, 0 });
            },
            .f32, .abstract_float => return e.typeInst(.TypeFloat, &.{32}),
            .f16 => {
                try e.b.capability(.Float16);
                return e.typeInst(.TypeFloat, &.{16});
            },
            .sampler => return e.typeInst(.TypeSampler, &.{}),
            // An atomic is its integer in memory; what makes it atomic is the instruction, and a 64-bit one needs its capability.
            .atomic => |elem| {
                if (elem == .i64 or elem == .u64) try e.b.capability(.Int64Atomics);
                return e.tyId(elem, .plain);
            },
            .vec => |v| return e.typeInst(.TypeVector, &.{ try e.tyId(v.elem, .plain), v.n }),
            .mat => |mt| {
                const column = try e.typeInst(.TypeVector, &.{ try e.tyId(mt.elem, .plain), mt.rows });
                return e.typeInst(.TypeMatrix, &.{ column, mt.cols });
            },
            .texture_sampled => |sample| {
                const sampled = try e.tyId(sample, .plain);
                return e.typeInst(.TypeImage, &.{ sampled, @backingInt(spec.Dim.@"2D"), 0, 0, 0, 1, @backingInt(spec.ImageFormat.Unknown) });
            },
            .texture_storage => |s| {
                const name = s.format.entry().name;
                const format = formats.get(name).?;
                if (format.extended) try e.b.capability(.StorageImageExtendedFormats);
                if (format.image == .Unknown) try e.b.capability(.StorageImageWriteWithoutFormat);
                const channel: TypeId = if (std.mem.endsWith(u8, name, "uint")) .u32 else if (std.mem.endsWith(u8, name, "sint")) .i32 else .f32;
                return e.typeInst(.TypeImage, &.{ try e.tyId(channel, .plain), @backingInt(spec.Dim.@"2D"), 0, 0, 0, 2, @backingInt(format.image) });
            },
            .ptr, .ref => |p| return e.pointerTo(storageClass(p.space), try e.tyId(p.store, layout)),
            // A handle array has no layout.
            .binding_array => |a| {
                if (e.ir_types.get(.{ .t = t, .l = .plain })) |id| return id;
                const id = e.b.newId();
                try e.b.put(&e.b.globals, .TypeArray, &.{ id, try e.tyId(a.elem, .plain), try e.constU32(a.count) });
                try e.ir_types.put(e.arena, .{ .t = t, .l = .plain }, id);
                return id;
            },
            .array, .@"struct" => {
                const l = e.norm(t, layout);
                if (e.ir_types.get(.{ .t = t, .l = l })) |id| return id;
                const id = if (e.pool.get(t) == .array) try e.arrayType(e.pool.get(t).array.elem, e.pool.get(t).array.count, l) else try e.structType(t, l);
                try e.ir_types.put(e.arena, .{ .t = t, .l = l }, id);
                return id;
            },
        }
    }

    fn arrayType(e: *Emitter, elem_t: TypeId, count: ?u32, l: Layout) Allocator.Error!Id {
        const elem = if (l == .uniform and e.isNarrow(elem_t)) try e.columnsType(elem_t) else try e.tyId(elem_t, childLayout(l));
        const len = if (count) |n| try e.constU32(n) else 0;
        const id = e.b.newId();
        if (count != null) try e.b.put(&e.b.globals, .TypeArray, &.{ id, elem, len }) else try e.b.put(&e.b.globals, .TypeRuntimeArray, &.{ id, elem });
        if (l != .plain) try e.b.decorate(id, .ArrayStride, &.{@intCast(e.pool.stride(elem_t))});
        return id;
    }

    fn structType(e: *Emitter, t: TypeId, l: Layout) Allocator.Error!Id {
        if (isUniform(l)) return e.uniformStruct(t, l);
        const info = e.pool.structInfo(t);
        const ids = try e.arena.alloc(u32, info.members.len + 1);
        for (info.members, 0..) |m, k| ids[k + 1] = try e.tyId(m.type, childLayout(l));
        const id = e.b.newId();
        ids[0] = id;
        try e.b.put(&e.b.globals, .TypeStruct, ids);
        if (e.opts.debug_names) {
            try e.b.name(id, info.name);
            for (info.members, 0..) |m, k| try e.b.memberName(id, @intCast(k), m.name);
        }
        if (l == .plain) return id;
        for (info.members, 0..) |m, k| try e.memberLayout(id, @intCast(k), m.type, m.offset, l);
        if (l == .block) try e.b.decorate(id, .Block, &.{});
        return id;
    }

    /// Struct `t` in an extended uniform layout `l`: a narrow matrix member is its columns, members of their own at its column
    /// stride.
    fn uniformStruct(e: *Emitter, t: TypeId, l: Layout) Allocator.Error!Id {
        const info = e.pool.structInfo(t);
        var ids: std.ArrayList(u32) = .empty;
        try ids.append(e.arena, 0);
        for (info.members) |m| {
            if (!e.isNarrow(m.type)) {
                try ids.append(e.arena, try e.tyId(m.type, .uniform));
                continue;
            }
            try ids.appendNTimes(e.arena, try e.columnType(m.type), e.pool.get(m.type).mat.cols);
        }
        const id = e.b.newId();
        ids.items[0] = id;
        try e.b.put(&e.b.globals, .TypeStruct, ids.items);
        if (e.opts.debug_names) try e.b.name(id, info.name);
        var flat: u32 = 0;
        for (info.members) |m| {
            if (!e.isNarrow(m.type)) {
                if (e.opts.debug_names) try e.b.memberName(id, flat, m.name);
                try e.memberLayout(id, flat, m.type, m.offset, .uniform);
                flat += 1;
                continue;
            }
            for (0..e.pool.get(m.type).mat.cols) |k| {
                if (e.opts.debug_names) try e.b.memberName(id, flat, try std.fmt.allocPrint(e.arena, "{s}.{d}", .{ m.name, k }));
                try e.b.decorateMember(id, flat, .Offset, &.{m.offset + @as(u32, @intCast(k)) * columnStride(e.pool.get(m.type).mat)});
                flat += 1;
            }
        }
        if (l == .uniform_block) try e.b.decorate(id, .Block, &.{});
        return id;
    }

    /// `Offset`, and for a matrix (or an array of them) `ColMajor` and `MatrixStride`, of member `k` of an explicit struct. An
    /// array of narrow matrices in the extended uniform layout holds `columnsType` structs, which need neither.
    fn memberLayout(e: *Emitter, struct_id: Id, k: u32, member: TypeId, offset: u32, l: Layout) Allocator.Error!void {
        try e.b.decorateMember(struct_id, k, .Offset, &.{offset});
        var inner = member;
        while (e.pool.get(inner) == .array) inner = e.pool.get(inner).array.elem;
        if (e.pool.get(inner) != .mat) return;
        if (isUniform(l) and e.isNarrow(inner)) return;
        try e.b.decorateMember(struct_id, k, .ColMajor, &.{});
        try e.b.decorateMember(struct_id, k, .MatrixStride, &.{columnStride(e.pool.get(inner).mat)});
    }

    /// `struct { store }` in block layout: what a buffer whose store type is not a struct is declared as.
    fn wrapperType(e: *Emitter, store: TypeId) Allocator.Error!Id {
        if (e.wrappers.get(store)) |id| return id;
        const member = try e.tyId(store, .explicit);
        const id = e.b.newId();
        try e.b.put(&e.b.globals, .TypeStruct, &.{ id, member });
        try e.memberLayout(id, 0, store, 0, .explicit);
        try e.b.decorate(id, .Block, &.{});
        try e.wrappers.put(e.arena, store, id);
        return id;
    }

    /// `wrapperType` in the extended uniform layout, for a store type that holds a narrow matrix: such a matrix is its columns.
    fn uniformWrapper(e: *Emitter, store: TypeId) Allocator.Error!Id {
        if (e.uniform_wrappers.get(store)) |id| return id;
        const id = e.b.newId();
        if (e.isNarrow(store)) {
            const cols = e.pool.get(store).mat.cols;
            const ids = try e.arena.alloc(u32, cols + 1);
            @memset(ids[1..], try e.columnType(store));
            ids[0] = id;
            try e.b.put(&e.b.globals, .TypeStruct, ids);
            const stride = columnStride(e.pool.get(store).mat);
            for (0..cols) |k| try e.b.decorateMember(id, @intCast(k), .Offset, &.{@as(u32, @intCast(k)) * stride});
        } else {
            const member = try e.tyId(store, .uniform);
            try e.b.put(&e.b.globals, .TypeStruct, &.{ id, member });
            try e.memberLayout(id, 0, store, 0, .uniform);
        }
        try e.b.decorate(id, .Block, &.{});
        try e.uniform_wrappers.put(e.arena, store, id);
        return id;
    }

    // ---- constants ----

    /// The constant `v` of type `t` in layout `layout`.
    fn constId(e: *Emitter, t: TypeId, v: Value, layout: Layout) Allocator.Error!Id {
        const l = e.norm(t, layout);
        const ty = try e.tyId(t, l);
        // The constant's own kind says what it is; a composite then takes its shape from the type, a struct being the one left.
        switch (v) {
            .bool => |x| return e.constInst(if (x) .ConstantTrue else .ConstantFalse, ty, &.{}),
            .i32 => |x| return e.constInst(.Constant, ty, &.{@bitCast(x)}),
            .u32 => |x| return e.constInst(.Constant, ty, &.{x}),
            // A 64-bit constant is two words, the low one first.
            .i64 => |x| return e.constInst(.Constant, ty, &.{ @truncate(@as(u64, @bitCast(x))), @truncate(@as(u64, @bitCast(x)) >> 32) }),
            .u64 => |x| return e.constInst(.Constant, ty, &.{ @truncate(x), @truncate(x >> 32) }),
            .f32 => |x| return e.constInst(.Constant, ty, &.{@bitCast(x)}),
            // A 16-bit float takes the low half of its word, the high half zero.
            .f16 => |x| return e.constInst(.Constant, ty, &.{@as(u16, @bitCast(x))}),
            else => {},
        }
        const info = e.pool.get(t);
        if (info == .vec) return e.composite(ty, info.vec.elem, v, info.vec.n, .plain);
        if (info == .array) return e.composite(ty, info.array.elem, v, info.array.count.?, childLayout(l));
        if (info == .mat) {
            const mt = info.mat;
            const column = try e.typeInst(.TypeVector, &.{ try e.tyId(mt.elem, .plain), mt.rows });
            const parts = try e.arena.alloc(u32, mt.cols);
            for (parts, 0..) |*p, c| p.* = try e.composite(column, mt.elem, v.at(@intCast(c)), mt.rows, .plain);
            return e.constInst(.ConstantComposite, ty, parts);
        }
        const members = e.pool.structInfo(t).members;
        const parts = try e.arena.alloc(u32, members.len);
        for (members, parts, 0..) |m, *p, k| p.* = try e.constId(m.type, v.at(@intCast(k)), childLayout(l));
        return e.constInst(.ConstantComposite, ty, parts);
    }

    /// A composite of `n` elements of type `elem`, whose values are those of `v`; a splat's element is built once.
    fn composite(e: *Emitter, ty: Id, elem: TypeId, v: Value, n: u32, elem_layout: Layout) Allocator.Error!Id {
        const parts = try e.arena.alloc(u32, n);
        if (v == .splat) {
            @memset(parts, try e.constId(elem, v.at(0), elem_layout));
        } else {
            for (parts, 0..) |*p, k| p.* = try e.constId(elem, v.at(@intCast(k)), elem_layout);
        }
        return e.constInst(.ConstantComposite, ty, parts);
    }

    // ---- globals ----

    fn globalInfo(e: *Emitter, gid: ir.GlobalId) Allocator.Error!GlobalInfo {
        if (e.global_infos[gid]) |gi| return gi;
        const g = e.m.globals[gid];
        const sc = storageClass(g.space);
        var wrapped = false;
        var layout: Layout = .plain;
        const extended = e.opts.vulkan_1_1 and g.space == .uniform and e.holdsNarrow(g.type);
        const pointee = switch (g.space) {
            .uniform, .storage, .immediate => if (extended and e.pool.get(g.type) == .@"struct") blk: {
                layout = .uniform_block;
                break :blk try e.tyId(g.type, .uniform_block);
            } else if (extended) blk: {
                wrapped = true;
                layout = .uniform;
                break :blk try e.uniformWrapper(g.type);
            } else if (e.pool.get(g.type) == .@"struct") blk: {
                layout = .block;
                break :blk try e.tyId(g.type, .block);
            } else blk: {
                wrapped = true;
                layout = .explicit;
                break :blk try e.wrapperType(g.type);
            },
            else => try e.tyId(g.type, .plain),
        };
        // f16 in memory the host shares needs its 16-bit access (the immediate address space takes no f16).
        if (e.pool.holdsF16(g.type)) switch (g.space) {
            .storage => try e.b.capability(.StorageBuffer16BitAccess),
            .uniform => try e.b.capability(.UniformAndStorageBuffer16BitAccess),
            else => {},
        };
        const ptr = try e.pointerTo(sc, pointee);
        const id = e.b.newId();
        if (g.init) |k| {
            const init = try e.constId(g.type, e.m.constants[k].value, .plain);
            try e.b.put(&e.b.globals, .Variable, &.{ ptr, id, @backingInt(sc), init });
        } else if (g.space == .workgroup and !e.zeroed_by_code) {
            const zero = try e.constInst(.ConstantNull, pointee, &.{});
            try e.b.put(&e.b.globals, .Variable, &.{ ptr, id, @backingInt(sc), zero });
        } else {
            try e.b.put(&e.b.globals, .Variable, &.{ ptr, id, @backingInt(sc) });
        }
        if (g.binding) |bind| {
            try e.b.decorate(id, .DescriptorSet, &.{bind.group});
            try e.b.decorate(id, .Binding, &.{bind.binding});
        }
        const access = switch (e.pool.get(g.type)) {
            .texture_storage => |s| s.access,
            else => g.access,
        };
        if (g.space == .storage and access == .read) try e.b.decorate(id, .NonWritable, &.{});
        if (e.pool.get(g.type) == .texture_storage) {
            if (access == .write) try e.b.decorate(id, .NonReadable, &.{});
            if (access == .read) try e.b.decorate(id, .NonWritable, &.{});
        }
        if (e.opts.debug_names) try e.b.name(id, g.name);
        const info: GlobalInfo = .{ .id = id, .wrapped = wrapped, .layout = layout };
        e.global_infos[gid] = info;
        return info;
    }

    // ---- functions ----

    fn function(e: *Emitter, f: *const ir.Function, fid: Id) Error!void {
        const result_ty = if (f.result) |r| try e.tyId(r, .plain) else try e.voidType();
        const param_tys = try e.arena.alloc(u32, f.params.len + 1);
        param_tys[0] = result_ty;
        for (f.params, 0..) |p, k| param_tys[k + 1] = try e.tyId(p.type, .plain);
        const fn_ty = try e.typeInst(.TypeFunction, param_tys);

        var c: FnCtx = .{
            .f = f,
            .vals = try e.arena.alloc(Val, f.insts.len),
            .locals = try e.arena.alloc(Id, f.locals.len),
            .spills = try e.arena.alloc(Id, f.insts.len),
            .params = try e.arena.alloc(Id, f.params.len),
        };
        try e.b.put(&e.b.functions, .Function, &.{ result_ty, fid, 0, fn_ty });
        for (f.params, c.params, 0..) |p, *id, k| {
            id.* = e.b.newId();
            try e.b.put(&e.b.functions, .FunctionParameter, &.{ param_tys[k + 1], id.* });
            if (e.handleParam(p.type)) try e.nonUniform(id.*);
            if (e.opts.debug_names) try e.b.name(id.*, p.name);
        }
        const label = e.b.newId();
        c.block = label;
        try e.b.put(&e.b.functions, .Label, &.{label});
        for (f.locals, c.locals) |l, *id| {
            id.* = e.b.newId();
            const ptr = try e.pointerTo(.Function, try e.tyId(l.type, .plain));
            try e.b.put(&e.b.functions, .Variable, &.{ ptr, id.*, @backingInt(spec.StorageClass.Function) });
            if (e.opts.debug_names) try e.b.name(id.*, l.name);
        }
        for (f.insts, c.spills) |in, *id| {
            if (in.op != .access or !in.op.access.spill) continue;
            id.* = e.b.newId();
            const ptr = try e.pointerTo(.Function, try e.tyId(f.insts[in.op.access.base].type.?, .plain));
            try e.b.put(&e.b.functions, .Variable, &.{ ptr, id.*, @backingInt(spec.StorageClass.Function) });
        }
        try e.block(&c, f.body);
        // Lowering ends a void function with a return, so a block still open here ends a function with a result whose behavior
        // the front end proved is {Return}: it is the dead merge of an `if` whose arms both leave (a loop left only by returning
        // needs a return after it, as in naga).
        if (!leaves(f, f.body)) try e.b.put(&c.body, .Unreachable, &.{});
        try e.b.functions.appendSlice(e.arena, c.body.items);
        try e.b.put(&e.b.functions, .FunctionEnd, &.{});
        if (e.opts.debug_names) try e.b.name(fid, f.name);
    }

    fn block(e: *Emitter, c: *FnCtx, insts: ir.Block) Error!void {
        for (insts) |i| try e.inst(c, i);
    }

    /// Whether IR block `insts` of `f` ends its SPIR-V block: its last instruction is a terminator.
    fn leaves(f: *const ir.Function, insts: ir.Block) bool {
        return insts.len > 0 and f.insts[insts[insts.len - 1]].op.isTerminator();
    }

    /// Starts the block labelled `id`.
    fn startBlock(e: *Emitter, c: *FnCtx, id: Id) Allocator.Error!void {
        c.block = id;
        try e.b.put(&c.body, .Label, &.{id});
    }

    /// Writes `insts` as the rest of the current block, and branches to `to` unless they end it.
    fn blockThen(e: *Emitter, c: *FnCtx, insts: ir.Block, to: Id) Error!void {
        try e.block(c, insts);
        if (!leaves(c.f, insts)) try e.b.put(&c.body, .Branch, &.{to});
    }

    /// `if`: a selection whose arms get a block each; what follows goes in the merge block.
    fn ifElse(e: *Emitter, c: *FnCtx, cond: ir.InstId, then: ir.Block, otherwise: ir.Block) Error!void {
        const then_id = e.b.newId();
        const else_id = e.b.newId();
        const merge = e.b.newId();
        try e.b.put(&c.body, .SelectionMerge, &.{ merge, 0 });
        try e.b.put(&c.body, .BranchConditional, &.{ c.vals[cond].id, then_id, else_id });
        try e.startBlock(c, then_id);
        try e.blockThen(c, then, merge);
        try e.startBlock(c, else_id);
        try e.blockThen(c, otherwise, merge);
        try e.startBlock(c, merge);
    }

    /// `loop`: a header holding only the merge instruction, the body falling through to the continue target, which holds
    /// `continuing` and branches back; what follows goes in the merge block.
    fn loop(e: *Emitter, c: *FnCtx, body: ir.Block, continuing: ir.Block) Error!void {
        const header = e.b.newId();
        const body_id = e.b.newId();
        const targets: LoopTargets = .{ .merge = e.b.newId(), .continue_target = e.b.newId() };
        try e.b.put(&c.body, .Branch, &.{header});
        try e.startBlock(c, header);
        try e.b.put(&c.body, .LoopMerge, &.{ targets.merge, targets.continue_target, 0 });
        try e.b.put(&c.body, .Branch, &.{body_id});
        try e.startBlock(c, body_id);
        try c.loops.append(e.arena, targets);
        try e.blockThen(c, body, targets.continue_target);
        _ = c.loops.pop();
        // `continuing` never leaves: it holds no break, continue or return of this loop.
        try e.startBlock(c, targets.continue_target);
        try e.blockThen(c, continuing, header);
        try e.startBlock(c, targets.merge);
    }

    /// The id of instruction `i`'s value in layout `to`: a constant is interned in it, any other aggregate converted.
    fn valueAs(e: *Emitter, c: *FnCtx, i: ir.InstId, to: Layout) Allocator.Error!Id {
        const v = c.vals[i];
        if (v.konst) |k| return e.constId(e.m.constants[k].type, e.m.constants[k].value, to);
        return e.convert(c, v.id, c.f.insts[i].type.?, v.layout, to);
    }

    /// `id`, a value of type `t` in layout `from`, as a value in layout `to`. SPIR-V 1.3 has no `OpCopyLogical`, so an
    /// aggregate is rebuilt from its elements.
    fn convert(e: *Emitter, c: *FnCtx, id: Id, t: TypeId, from: Layout, to: Layout) Allocator.Error!Id {
        const lf = e.norm(t, from);
        const lt = e.norm(t, to);
        if (lf == lt) return id;
        const info = e.pool.get(t);
        const n = if (info == .@"struct") e.pool.structInfo(t).members.len else info.array.count.?;
        const parts = try e.arena.alloc(u32, n + 2);
        parts[0] = try e.tyId(t, lt);
        parts[1] = e.b.newId();
        for (parts[2..], 0..) |*p, k| {
            const elem: TypeId = if (info == .@"struct") e.pool.structInfo(t).members[k].type else info.array.elem;
            const x = e.b.newId();
            try e.b.put(&c.body, .CompositeExtract, &.{ try e.tyId(elem, childLayout(lf)), x, id, @intCast(k) });
            p.* = try e.convert(c, x, elem, childLayout(lf), childLayout(lt));
        }
        try e.b.put(&c.body, .CompositeConstruct, parts);
        return parts[1];
    }

    fn inst(e: *Emitter, c: *FnCtx, i: ir.InstId) Error!void {
        const in = c.f.insts[i];
        switch (in.op) {
            .constant => |k| c.vals[i] = .{ .id = try e.constId(e.m.constants[k].type, e.m.constants[k].value, .plain), .konst = k },
            .param => |n| c.vals[i] = .{ .id = c.params[n], .nonuniform = e.handleParam(c.f.params[n].type) },
            .local_ptr => |l| c.vals[i] = .{ .id = c.locals[l] },
            .global_ptr => |gid| {
                const gi = try e.globalInfo(gid);
                if (!gi.wrapped) {
                    c.vals[i] = .{ .id = gi.id, .layout = gi.layout };
                    return;
                }
                const store = e.m.globals[gid].type;
                if (gi.layout == .uniform and e.isNarrow(store)) {
                    c.vals[i] = .{ .id = try e.columnsOf(c, gi.id, store, 0), .loaded = true };
                    return;
                }
                const id = e.b.newId();
                try e.b.put(&c.body, .AccessChain, &.{ try e.tyId(in.type.?, gi.layout), id, gi.id, try e.constU32(0) });
                c.vals[i] = .{ .id = id, .layout = gi.layout };
            },
            .load => |p| {
                const v = c.vals[p];
                if (v.loaded) {
                    c.vals[i] = .{ .id = v.id };
                    return;
                }
                if (isUniform(v.layout) and e.holdsNarrow(in.type.?)) {
                    // Read in the extended layout, then rebuilt plain, matrices from their columns.
                    const l = e.norm(in.type.?, v.layout);
                    const raw = try e.bodyInst(c, .Load, try e.tyId(in.type.?, l), &.{v.id});
                    c.vals[i] = .{ .id = try e.fromUniform(c, raw, in.type.?, l) };
                    return;
                }
                const id = e.b.newId();
                try e.b.put(&c.body, .Load, &.{ try e.tyId(in.type.?, c.vals[p].layout), id, c.vals[p].id });
                if (v.nonuniform) try e.nonUniform(id);
                c.vals[i] = .{ .id = id, .layout = e.norm(in.type.?, c.vals[p].layout), .nonuniform = v.nonuniform };
            },
            .store => |s| {
                const p = c.vals[s.ptr];
                const v = try e.valueAs(c, s.value, p.layout);
                // Buffer writes wait on the discard flag; a discarded invocation's other memory is its own.
                const guard = if (e.pool.get(c.f.insts[s.ptr].type.?).ptr.space == .storage) try e.writeGuard(c, null) else null;
                const merge = if (guard) |g| try e.openGuard(c, g) else null;
                try e.b.put(&c.body, .Store, &.{ p.id, v });
                if (merge) |m| try e.closeGuard(c, m);
            },
            .access_const => |a| {
                if (c.vals[a.base].loaded) return e.loadedPart(c, i, a.base, a.index, null);
                if (isUniform(c.vals[a.base].layout)) return e.uniformChain(c, i, a.base, a.index, null);
                if (e.pool.get(c.f.insts[a.base].type.?) == .ptr) return e.chain(c, i, a.base, try e.constU32(a.index));
                // A part of a value keeps the value's layout: a member of a struct loaded from a buffer is explicit.
                const base = c.vals[a.base];
                const layout = e.norm(in.type.?, childLayout(base.layout));
                const id = e.b.newId();
                try e.b.put(&c.body, .CompositeExtract, &.{ try e.tyId(in.type.?, layout), id, base.id, a.index });
                c.vals[i] = .{ .id = id, .layout = layout };
            },
            .access => |a| {
                if (a.spill) return e.spill(c, i, a);
                if (c.vals[a.base].loaded) return e.loadedPart(c, i, a.base, null, a.index);
                if (isUniform(c.vals[a.base].layout)) return e.uniformChain(c, i, a.base, null, a.index);
                if (e.pool.get(c.f.insts[a.base].type.?) == .ptr) {
                    try e.chain(c, i, a.base, c.vals[a.index].id);
                    // An element of a binding array at a dynamic index: the descriptor it reaches may differ between invocations.
                    if (e.pool.get(e.pool.get(c.f.insts[a.base].type.?).ptr.store) == .binding_array) {
                        try e.b.capability(.SampledImageArrayNonUniformIndexing);
                        try e.b.extension("SPV_EXT_descriptor_indexing");
                        try e.nonUniform(c.vals[i].id);
                        c.vals[i].nonuniform = true;
                    }
                    return;
                }
                try e.value(c, i, .VectorExtractDynamic, &.{ c.vals[a.base].id, c.vals[a.index].id });
            },
            .swizzle => |s| {
                const base = c.vals[s.base].id;
                const operands = try e.arena.alloc(u32, s.n + 2);
                operands[0] = base;
                operands[1] = base;
                for (operands[2..], s.comps[0..s.n]) |*o, k| o.* = k;
                try e.value(c, i, .VectorShuffle, operands);
            },
            .splat => |x| {
                const parts = try e.arena.alloc(u32, e.pool.get(in.type.?).vec.n);
                @memset(parts, c.vals[x].id);
                try e.value(c, i, .CompositeConstruct, parts);
            },
            .compose => |parts| {
                const ids = try e.arena.alloc(u32, parts.len);
                for (parts, ids) |p, *id| id.* = try e.valueAs(c, p, .plain);
                try e.value(c, i, .CompositeConstruct, ids);
            },
            .convert => |x| try e.conversion(c, i, x),
            .unary => |u| try e.value(c, i, unary_ops.get(u.op)[@backingInt(e.kind(in.type.?))].?, &.{c.vals[u.arg].id}),
            .binary => |bin| try e.binary(c, i, bin.op, bin.lhs, bin.rhs),
            .select => |s| try e.value(c, i, .Select, &.{ c.vals[s.cond].id, c.vals[s.if_true].id, c.vals[s.if_false].id }),
            .builtin => |call| try e.builtin(c, i, call.fn_, call.args),
            .call => |call| {
                const args = try e.arena.alloc(u32, call.args.len + 3);
                args[0] = if (in.type) |t| try e.tyId(t, .plain) else try e.voidType();
                args[1] = e.b.newId();
                args[2] = e.func_ids[call.func];
                for (call.args, args[3..]) |a, *out| out.* = try e.valueAs(c, a, .plain);
                try e.b.put(&c.body, .FunctionCall, args);
                if (in.type != null) c.vals[i] = .{ .id = args[1] };
            },
            .return_ => |r| {
                if (r) |v| try e.b.put(&c.body, .ReturnValue, &.{try e.valueAs(c, v, .plain)}) else try e.b.put(&c.body, .Return, &.{});
            },
            .if_ => |s| try e.ifElse(c, s.cond, s.then, s.else_),
            .loop => |l| try e.loop(c, l.body, l.continuing),
            .break_ => try e.b.put(&c.body, .Branch, &.{c.loops.getLast().merge}),
            .continue_ => try e.b.put(&c.body, .Branch, &.{c.loops.getLast().continue_target}),
            .discard => {
                if (e.discarded) |flag| {
                    const bool_ty = try e.tyId(.bool, .plain);
                    return e.b.put(&c.body, .Store, &.{ flag, try e.constInst(.ConstantTrue, bool_ty, &.{}) });
                }
                try e.b.capability(.DemoteToHelperInvocation);
                try e.b.extension("SPV_EXT_demote_to_helper_invocation");
                try e.b.put(&c.body, .DemoteToHelperInvocation, &.{});
            },
            .barrier => |b| {
                // Execution and memory scope Workgroup (2), as WGSL says; semantics AcquireRelease (0x8) and the memory's class:
                // WorkgroupMemory (0x100), UniformMemory (0x40, storage buffers) or ImageMemory (0x800), as Tint writes them.
                const workgroup = try e.constU32(2);
                const memory: u32 = switch (b) {
                    .workgroup => 0x100,
                    .storage => 0x40,
                    .texture => 0x800,
                };
                try e.b.put(&c.body, .ControlBarrier, &.{ workgroup, workgroup, try e.constU32(0x8 | memory) });
            },
            .subgroup => |g| try e.subgroup(c, i, g.op, g.args),
            .atomic => |a| try e.atomic(c, i, a.op, a.ptr, a.args),
            .sample => |s| try e.texSample(c, i, s),
            .load_texel => |l| {
                if (e.opts.vulkan_1_1) return e.clampedLoad(c, i, l.texture, l.coords, l.level);
                // A sampled texture is fetched at a level; a storage texture is read.
                const operands: []const u32 = if (l.level) |level|
                    &.{ c.vals[l.texture].id, c.vals[l.coords].id, @backingInt(spec.ImageOperands.Lod), c.vals[level].id }
                else
                    &.{ c.vals[l.texture].id, c.vals[l.coords].id };
                try e.value(c, i, if (l.level != null) .ImageFetch else .ImageRead, operands);
            },
            .store_texel => |s| {
                const texture = c.vals[s.texture].id;
                if (!e.opts.vulkan_1_1) return e.b.put(&c.body, .ImageWrite, &.{ texture, c.vals[s.coords].id, c.vals[s.value].id });
                // Written only inside the texture, and only by an invocation that has not discarded.
                const coords = try e.unsignedOf(c, s.coords);
                const below = try e.bodyInst(c, .ULessThan, try e.typeInst(.TypeVector, &.{ try e.tyId(.bool, .plain), 2 }), &.{ coords, try e.texelSize(c, s.texture, null) });
                const inside = try e.bodyInst(c, .All, try e.tyId(.bool, .plain), &.{below});
                const merge = try e.openGuard(c, (try e.writeGuard(c, inside)).?);
                try e.b.put(&c.body, .ImageWrite, &.{ texture, coords, c.vals[s.value].id });
                try e.closeGuard(c, merge);
            },
            .dimensions => |d| {
                try e.b.capability(.ImageQuery);
                const texture = c.vals[d.texture].id;
                if (e.pool.get(c.f.insts[d.texture].type.?) == .texture_storage) return e.value(c, i, .ImageQuerySize, &.{texture});
                const level = if (d.level) |l| c.vals[l].id else try e.constU32(0);
                try e.value(c, i, .ImageQuerySizeLod, &.{ texture, level });
            },
        }
    }

    /// What a memory write waits on: `also` (a bool id, or null for nothing), and with the discard flag, that the invocation has
    /// not discarded. Null when it waits on nothing.
    fn writeGuard(e: *Emitter, c: *FnCtx, also: ?Id) Allocator.Error!?Id {
        const flag = e.discarded orelse return also;
        const bool_ty = try e.tyId(.bool, .plain);
        const live = try e.bodyInst(c, .LogicalNot, bool_ty, &.{try e.bodyInst(c, .Load, bool_ty, &.{flag})});
        return if (also) |a| try e.bodyInst(c, .LogicalAnd, bool_ty, &.{ a, live }) else live;
    }

    /// Opens a selection on `cond` whose one arm holds what is written next, up to `closeGuard`; its merge block.
    fn openGuard(e: *Emitter, c: *FnCtx, cond: Id) Allocator.Error!Id {
        const arm = e.b.newId();
        const merge = e.b.newId();
        try e.b.put(&c.body, .SelectionMerge, &.{ merge, 0 });
        try e.b.put(&c.body, .BranchConditional, &.{ cond, arm, merge });
        try e.startBlock(c, arm);
        return merge;
    }

    /// Closes the arm `openGuard` opened: what follows goes in `merge`.
    fn closeGuard(e: *Emitter, c: *FnCtx, merge: Id) Allocator.Error!void {
        try e.b.put(&c.body, .Branch, &.{merge});
        try e.startBlock(c, merge);
    }

    /// `atomic` (instruction `i`): the `OpAtomic*` instruction of `op` on `ptr`, relaxed as Tint writes it, at Workgroup scope for
    /// workgroup memory and at Device scope for a storage buffer. The operands of a compare-exchange are the new value, then the
    /// comparand.
    fn atomic(e: *Emitter, c: *FnCtx, i: ir.InstId, op: ir.AtomicOp, ptr: ir.InstId, args: []const ir.InstId) Allocator.Error!void {
        const space = e.pool.get(c.f.insts[ptr].type.?).ptr.space;
        const scope = try e.constU32(if (space == .workgroup) 2 else 1);
        const relaxed = try e.constU32(0);
        const p = c.vals[ptr].id;
        const signed = e.kind(e.pool.get(e.pool.get(c.f.insts[ptr].type.?).ptr.store).atomic) == .s;
        // A write to a buffer waits on the discard flag like a store does; what it would have returned is then zero.
        const guard = if (space == .storage and op != .load) try e.writeGuard(c, null) else null;
        const skipped = c.block;
        const merge = if (guard) |g| try e.openGuard(c, g) else null;
        const ran = c.block;
        switch (op) {
            .load => try e.value(c, i, .AtomicLoad, &.{ p, scope, relaxed }),
            .store => try e.b.put(&c.body, .AtomicStore, &.{ p, scope, relaxed, c.vals[args[0]].id }),
            .compare_exchange => try e.value(c, i, .AtomicCompareExchange, &.{ p, scope, relaxed, relaxed, c.vals[args[1]].id, c.vals[args[0]].id }),
            else => {
                const o: spec.Op = switch (op) {
                    .add => .AtomicIAdd,
                    .sub => .AtomicISub,
                    .max => if (signed) .AtomicSMax else .AtomicUMax,
                    .min => if (signed) .AtomicSMin else .AtomicUMin,
                    .bit_and => .AtomicAnd,
                    .bit_or => .AtomicOr,
                    .bit_xor => .AtomicXor,
                    else => .AtomicExchange,
                };
                try e.value(c, i, o, &.{ p, scope, relaxed, c.vals[args[0]].id });
            },
        }
        if (merge) |m| {
            try e.closeGuard(c, m);
            if (op == .store) return;
            const ty = try e.tyId(c.f.insts[i].type.?, .plain);
            const zero = try e.constInst(.ConstantNull, ty, &.{});
            c.vals[i] = .{ .id = try e.bodyInst(c, .Phi, ty, &.{ c.vals[i].id, ran, zero, skipped }) };
        }
    }

    /// The scope `Subgroup` of the group operations.
    const subgroup_scope: u32 = 3;

    /// `subgroup` (instruction `i`): the `OpGroupNonUniform*` instruction of `op` over `args`, with its capability. A lane that is
    /// not a constant is given as a `u32`, the constant one of a broadcast as a `u32` constant.
    fn subgroup(e: *Emitter, c: *FnCtx, i: ir.InstId, op: ir.SubgroupOp, args: []const ir.InstId) Allocator.Error!void {
        const scope = try e.constU32(subgroup_scope);
        const value_kind = if (args.len > 0) e.kind(c.f.insts[args[0]].type.?) else Kind.b;
        const first = if (args.len > 0) c.vals[args[0]].id else 0;
        switch (op) {
            .elect => {
                try e.b.capability(.GroupNonUniform);
                try e.value(c, i, .GroupNonUniformElect, &.{scope});
            },
            .all, .any => {
                try e.b.capability(.GroupNonUniformVote);
                try e.value(c, i, if (op == .all) .GroupNonUniformAll else .GroupNonUniformAny, &.{ scope, first });
            },
            .ballot => {
                try e.b.capability(.GroupNonUniformBallot);
                try e.value(c, i, .GroupNonUniformBallot, &.{ scope, first });
            },
            .broadcast_first => {
                try e.b.capability(.GroupNonUniformBallot);
                try e.value(c, i, .GroupNonUniformBroadcastFirst, &.{ scope, first });
            },
            .broadcast, .quad_broadcast => {
                try e.b.capability(if (op == .broadcast) .GroupNonUniformBallot else .GroupNonUniformQuad);
                const lane = switch (e.m.constants[c.f.insts[args[1]].op.constant].value) {
                    .i32 => |x| @as(u32, @intCast(x)),
                    .u32 => |x| x,
                    else => unreachable, // the lane of a broadcast is an integer constant
                };
                try e.value(c, i, if (op == .broadcast) .GroupNonUniformBroadcast else .GroupNonUniformQuadBroadcast, &.{ scope, first, try e.constU32(lane) });
            },
            .shuffle, .shuffle_xor, .shuffle_up, .shuffle_down => {
                try e.b.capability(if (op == .shuffle or op == .shuffle_xor) .GroupNonUniformShuffle else .GroupNonUniformShuffleRelative);
                const o: spec.Op = switch (op) {
                    .shuffle => .GroupNonUniformShuffle,
                    .shuffle_xor => .GroupNonUniformShuffleXor,
                    .shuffle_up => .GroupNonUniformShuffleUp,
                    else => .GroupNonUniformShuffleDown,
                };
                try e.value(c, i, o, &.{ scope, first, try e.unsignedOf(c, args[1]) });
            },
            .quad_swap_x, .quad_swap_y, .quad_swap_diagonal => {
                try e.b.capability(.GroupNonUniformQuad);
                const direction: u32 = switch (op) {
                    .quad_swap_x => 0,
                    .quad_swap_y => 1,
                    else => 2,
                };
                try e.value(c, i, .GroupNonUniformQuadSwap, &.{ scope, first, try e.constU32(direction) });
            },
            .add, .mul, .min, .max, .bit_and, .bit_or, .bit_xor, .inclusive_add, .inclusive_mul, .exclusive_add, .exclusive_mul => {
                try e.b.capability(.GroupNonUniformArithmetic);
                const integer = value_kind != .f;
                const o: spec.Op = switch (op) {
                    .add, .inclusive_add, .exclusive_add => if (integer) .GroupNonUniformIAdd else .GroupNonUniformFAdd,
                    .mul, .inclusive_mul, .exclusive_mul => if (integer) .GroupNonUniformIMul else .GroupNonUniformFMul,
                    .min => switch (value_kind) {
                        .s => .GroupNonUniformSMin,
                        .u => .GroupNonUniformUMin,
                        else => .GroupNonUniformFMin,
                    },
                    .max => switch (value_kind) {
                        .s => .GroupNonUniformSMax,
                        .u => .GroupNonUniformUMax,
                        else => .GroupNonUniformFMax,
                    },
                    .bit_and => .GroupNonUniformBitwiseAnd,
                    .bit_or => .GroupNonUniformBitwiseOr,
                    else => .GroupNonUniformBitwiseXor,
                };
                const group: spec.GroupOperation = switch (op) {
                    .inclusive_add, .inclusive_mul => .InclusiveScan,
                    .exclusive_add, .exclusive_mul => .ExclusiveScan,
                    else => .Reduce,
                };
                try e.value(c, i, o, &.{ scope, @backingInt(group), first });
            },
        }
    }

    /// The value of instruction `x`, an `i32` or `u32` scalar or `vec2`, as unsigned: a negative `i32` becomes a `u32` beyond any
    /// texture's size or level count.
    fn unsignedOf(e: *Emitter, c: *FnCtx, x: ir.InstId) Allocator.Error!Id {
        const t = c.f.insts[x].type.?;
        if (e.kind(t) == .u) return c.vals[x].id;
        const u32_ty = try e.tyId(.u32, .plain);
        const ty = if (e.pool.get(t) == .vec) try e.typeInst(.TypeVector, &.{ u32_ty, 2 }) else u32_ty;
        return e.bodyInst(c, .Bitcast, ty, &.{c.vals[x].id});
    }

    /// The size, a `vec2<u32>`, of texture `texture` (an instruction): a storage texture's, or a sampled one's at `level`.
    fn texelSize(e: *Emitter, c: *FnCtx, texture: ir.InstId, level: ?Id) Allocator.Error!Id {
        try e.b.capability(.ImageQuery);
        const ty = try e.typeInst(.TypeVector, &.{ try e.tyId(.u32, .plain), 2 });
        if (level) |l| return e.bodyInst(c, .ImageQuerySizeLod, ty, &.{ c.vals[texture].id, l });
        return e.bodyInst(c, .ImageQuerySize, ty, &.{c.vals[texture].id});
    }

    /// `load_texel` (instruction `i`) with `vulkan_1_1`: without `robustImageAccess` a fetch or read outside the texture is
    /// undefined, so the level is clamped below the level count and the coordinates below the size at that level, as Tint does. A
    /// negative coordinate, made unsigned, clamps to the last texel: WGSL lets an out-of-bounds load return any texel's value.
    fn clampedLoad(e: *Emitter, c: *FnCtx, i: ir.InstId, texture: ir.InstId, coords: ir.InstId, level: ?ir.InstId) Allocator.Error!void {
        const u32_ty = try e.tyId(.u32, .plain);
        const uvec2 = try e.typeInst(.TypeVector, &.{ u32_ty, 2 });
        const one = try e.constU32(1);
        const tex = c.vals[texture].id;
        var lod: ?Id = null;
        if (level) |l| {
            try e.b.capability(.ImageQuery);
            const last = try e.bodyInst(c, .ISub, u32_ty, &.{ try e.bodyInst(c, .ImageQueryLevels, u32_ty, &.{tex}), one });
            lod = try e.glsl(c, .UMin, u32_ty, &.{ try e.unsignedOf(c, l), last });
        }
        const max = try e.bodyInst(c, .ISub, uvec2, &.{ try e.texelSize(c, texture, lod), try e.constInst(.ConstantComposite, uvec2, &.{ one, one }) });
        const at = try e.glsl(c, .UMin, uvec2, &.{ try e.unsignedOf(c, coords), max });
        if (lod) |l| return e.value(c, i, .ImageFetch, &.{ tex, at, @backingInt(spec.ImageOperands.Lod), l });
        try e.value(c, i, .ImageRead, &.{ tex, at });
    }

    /// Writes `op %type %id operands...` for instruction `i`, whose value it becomes (plain, of the instruction's type).
    fn value(e: *Emitter, c: *FnCtx, i: ir.InstId, o: spec.Op, operands: []const u32) Allocator.Error!void {
        c.vals[i] = .{ .id = try e.bodyInst(c, o, try e.tyId(c.f.insts[i].type.?, .plain), operands) };
    }

    /// Writes `o %ty %id operands...` to the body; the new id.
    fn bodyInst(e: *Emitter, c: *FnCtx, o: spec.Op, ty: Id, operands: []const u32) Allocator.Error!Id {
        const id = e.b.newId();
        try e.b.putJoined(&c.body, o, &.{ ty, id }, operands);
        return id;
    }

    /// `OpExtInst %ty %id %GLSL.std.450 g args...`, importing the set on first use; the new id.
    fn glsl(e: *Emitter, c: *FnCtx, g: spec.Glsl, ty: Id, args: []const u32) Allocator.Error!Id {
        if (e.glsl_set == null) e.glsl_set = try e.b.importSet("GLSL.std.450");
        const id = e.b.newId();
        try e.b.putJoined(&c.body, .ExtInst, &.{ ty, id, e.glsl_set.?, @backingInt(g) }, args);
        return id;
    }

    /// The component kind of scalar, vector or matrix type `t`.
    fn kind(e: *const Emitter, t: TypeId) Kind {
        const scalar = switch (e.pool.get(t)) {
            .vec => |v| v.elem,
            .mat => |mt| mt.elem,
            else => t,
        };
        return switch (e.pool.get(scalar)) {
            .i32, .abstract_int, .i64 => .s,
            .u32, .u64 => .u,
            .bool => .b,
            else => .f,
        };
    }

    /// The constant of numeric scalar or vector type `t` whose components are all `n`.
    fn constAll(e: *Emitter, t: TypeId, n: u8) Allocator.Error!Id {
        const wide = switch (e.pool.scalarOf(t).?) {
            .i64, .u64 => true,
            else => false,
        };
        const scalar: Value = switch (e.kind(t)) {
            .s => if (wide) .{ .i64 = n } else .{ .i32 = n },
            .u => if (wide) .{ .u64 = n } else .{ .u32 = n },
            else => if (e.pool.scalarOf(t).? == .f16) .{ .f16 = @floatFromInt(n) } else .{ .f32 = @floatFromInt(n) },
        };
        if (e.pool.get(t) != .vec) return e.constId(t, scalar, .plain);
        const elem = try e.arena.create(Value);
        elem.* = scalar;
        return e.constId(t, .{ .splat = .{ .elem = elem, .count = e.pool.get(t).vec.n } }, .plain);
    }

    /// `convert` (instruction `i`) of operand `x`: to and from bool by comparison and selection, between `f32` and `f16` by
    /// `OpFConvert`, the rest by one instruction.
    fn conversion(e: *Emitter, c: *FnCtx, i: ir.InstId, x: ir.InstId) Allocator.Error!void {
        const to = c.f.insts[i].type.?;
        const from = c.f.insts[x].type.?;
        const v = c.vals[x].id;
        const kt = e.kind(to);
        const kf = e.kind(from);
        if (kf == .b) return e.value(c, i, .Select, &.{ v, try e.constAll(to, 1), try e.constAll(to, 0) });
        // NaN converts to true: unordered not-equal.
        if (kt == .b) return e.value(c, i, if (kf == .f) .FUnordNotEqual else .INotEqual, &.{ v, try e.constAll(from, 0) });
        if (kt == .f and kf == .f) return e.value(c, i, .FConvert, &.{v});
        const bits_to = intBits(e.pool.scalarOf(to).?);
        if (kt != .f and kf != .f and bits_to != intBits(e.pool.scalarOf(from).?)) {
            // A width change: OpSConvert for a signed operand, whatever the result's signedness; for an unsigned one OpUConvert, which
            // wants an unsigned result, then a bitcast to a signed result.
            if (kf == .s) return e.value(c, i, .SConvert, &.{v});
            if (kt == .u) return e.value(c, i, .UConvert, &.{v});
            const unsigned = try e.withScalarType(to, if (bits_to == 64) .u64 else .u32);
            const converted = try e.bodyInst(c, .UConvert, unsigned, &.{v});
            return e.value(c, i, .Bitcast, &.{converted});
        }
        try e.value(c, i, convert_ops[@backingInt(kt)][@backingInt(kf)].?, &.{v});
    }

    /// The bit width of the numeric scalar type `s` (32 for a float: only integers are asked).
    fn intBits(s: TypeId) u32 {
        return if (s == .i64 or s == .u64) 64 else 32;
    }

    /// The SPIR-V type with the shape (scalar or vector) of `t` and the component type `scalar`.
    fn withScalarType(e: *Emitter, t: TypeId, scalar: TypeId) Allocator.Error!Id {
        const component = try e.tyId(scalar, .plain);
        return if (e.pool.get(t) == .vec) e.typeInst(.TypeVector, &.{ component, e.pool.get(t).vec.n }) else component;
    }

    fn isMat(e: *const Emitter, t: TypeId) bool {
        return e.pool.get(t) == .mat;
    }

    /// `binary` (instruction `i`).
    fn binary(e: *Emitter, c: *FnCtx, i: ir.InstId, o: ir.BinaryOp, lhs: ir.InstId, rhs: ir.InstId) Allocator.Error!void {
        const lt = c.f.insts[lhs].type.?;
        const rt = c.f.insts[rhs].type.?;
        const l = c.vals[lhs].id;
        const r = c.vals[rhs].id;
        if (o == .mul and (e.isMat(lt) or e.isMat(rt))) {
            if (e.isMat(lt) and e.isMat(rt)) return e.value(c, i, .MatrixTimesMatrix, &.{ l, r });
            if (e.pool.get(rt) == .vec) return e.value(c, i, .MatrixTimesVector, &.{ l, r });
            if (e.pool.get(lt) == .vec) return e.value(c, i, .VectorTimesMatrix, &.{ l, r });
            // A matrix and a scalar: the matrix first.
            return e.value(c, i, .MatrixTimesScalar, if (e.isMat(lt)) &.{ l, r } else &.{ r, l });
        }
        const sop = binary_ops.get(o)[@backingInt(e.kind(lt))].?;
        if (!e.isMat(lt)) return e.value(c, i, sop, &.{ l, r });
        // Matrix + and -: column by column.
        const mt = e.pool.get(lt).mat;
        const column = try e.typeInst(.TypeVector, &.{ try e.tyId(mt.elem, .plain), mt.rows });
        const parts = try e.arena.alloc(u32, mt.cols);
        for (parts, 0..) |*p, k| {
            const x = try e.bodyInst(c, .CompositeExtract, column, &.{ l, @intCast(k) });
            const y = try e.bodyInst(c, .CompositeExtract, column, &.{ r, @intCast(k) });
            p.* = try e.bodyInst(c, sop, column, &.{ x, y });
        }
        try e.value(c, i, .CompositeConstruct, parts);
    }

    /// `builtin` (instruction `i`) of `f` with `args`.
    fn builtin(e: *Emitter, c: *FnCtx, i: ir.InstId, f: ir.BuiltinFn, args: []const ir.InstId) Allocator.Error!void {
        const ty = try e.tyId(c.f.insts[i].type.?, .plain);
        const at = c.f.insts[args[0]].type.?;
        const k = @backingInt(e.kind(at));
        const ids = try e.arena.alloc(u32, args.len);
        for (args, ids) |a, *id| id.* = c.vals[a].id;
        switch (f) {
            .clamp => {
                // WGSL's min(max(e, lo), hi); GLSL's FClamp is undefined for lo > hi.
                const lower = try e.glsl(c, glsl_ops.get(.max)[k].?, ty, ids[0..2]);
                c.vals[i] = .{ .id = try e.glsl(c, glsl_ops.get(.min)[k].?, ty, &.{ lower, ids[2] }) };
            },
            .dot => {
                if (k == @backingInt(Kind.f)) return e.value(c, i, .Dot, ids);
                // Integers: the components of the product, summed.
                const product = try e.bodyInst(c, .IMul, try e.tyId(at, .plain), ids);
                var sum = try e.bodyInst(c, .CompositeExtract, ty, &.{ product, 0 });
                for (1..e.pool.get(at).vec.n) |n| {
                    const part = try e.bodyInst(c, .CompositeExtract, ty, &.{ product, @intCast(n) });
                    sum = try e.bodyInst(c, .IAdd, ty, &.{ sum, part });
                }
                c.vals[i] = .{ .id = sum };
            },
            .fwidth => try e.value(c, i, .Fwidth, ids),
            .arrayLength => {
                // The pointer is the global itself (a wrapped runtime array, member 0) or its struct's last member.
                const p = c.f.insts[args[0]].op;
                const gid: ir.GlobalId, const member: u32 = if (p == .global_ptr) .{ p.global_ptr, 0 } else .{ c.f.insts[p.access_const.base].op.global_ptr, p.access_const.index };
                try e.value(c, i, .ArrayLength, &.{ (try e.globalInfo(gid)).id, member });
            },
            // abs of a u32 is its operand.
            .abs => c.vals[i] = if (k == @backingInt(Kind.u)) c.vals[args[0]] else .{ .id = try e.glsl(c, glsl_ops.get(.abs)[k].?, ty, ids) },
            else => c.vals[i] = .{ .id = try e.glsl(c, glsl_ops.get(f)[k].?, ty, ids) },
        }
    }

    /// `sample` (instruction `i`): the texture and sampler combined by `OpSampledImage` right before the sample, which must use
    /// it in the same block; an explicit level is the `Lod` image operand, an offset `ConstOffset`.
    fn texSample(e: *Emitter, c: *FnCtx, i: ir.InstId, s: ir.Sample) Allocator.Error!void {
        const image_ty = try e.tyId(c.f.insts[s.texture].type.?, .plain);
        const combined = try e.bodyInst(c, .SampledImage, try e.typeInst(.TypeSampledImage, &.{image_ty}), &.{ c.vals[s.texture].id, c.vals[s.sampler].id });
        if (c.vals[s.texture].nonuniform or c.vals[s.sampler].nonuniform) try e.nonUniform(combined);
        var operands: [5]u32 = .{ combined, c.vals[s.coords].id, @backingInt(spec.ImageOperands.None), 0, 0 };
        var n: usize = 3;
        if (s.level == .lod) {
            operands[2] |= @backingInt(spec.ImageOperands.Lod);
            operands[n] = c.vals[s.level.lod].id;
            n += 1;
        }
        if (s.offset) |k| {
            operands[2] |= @backingInt(spec.ImageOperands.ConstOffset);
            operands[n] = try e.constId(e.m.constants[k].type, e.m.constants[k].value, .plain);
            n += 1;
        }
        // Image operands are optional: none at all for a plain implicit-level sample.
        try e.value(c, i, if (s.level == .lod) .ImageSampleExplicitLod else .ImageSampleImplicitLod, operands[0..if (n == 3) 2 else n]);
    }

    /// A spilled `access` (instruction `i`): the base, as a plain value, is stored to its spill variable, and the element is
    /// loaded through an `OpAccessChain` into it.
    fn spill(e: *Emitter, c: *FnCtx, i: ir.InstId, a: ir.Access) Allocator.Error!void {
        const variable = c.spills[i];
        try e.b.put(&c.body, .Store, &.{ variable, try e.valueAs(c, a.base, .plain) });
        const elem = try e.tyId(c.f.insts[i].type.?, .plain);
        const ptr = e.b.newId();
        try e.b.put(&c.body, .AccessChain, &.{ try e.pointerTo(.Function, elem), ptr, variable, c.vals[a.index].id });
        const id = e.b.newId();
        try e.b.put(&c.body, .Load, &.{ elem, id, ptr });
        c.vals[i] = .{ .id = id };
    }

    /// The value of narrow matrix type `t` whose columns are members `first`, `first + 1`, ... of the `Uniform` struct `base`
    /// points at.
    fn columnsOf(e: *Emitter, c: *FnCtx, base: Id, t: TypeId, first: u32) Allocator.Error!Id {
        const column = try e.columnType(t);
        const ptr = try e.pointerTo(.Uniform, column);
        const parts = try e.arena.alloc(u32, e.pool.get(t).mat.cols + 2);
        parts[0] = try e.tyId(t, .plain);
        parts[1] = e.b.newId();
        for (parts[2..], 0..) |*p, k| p.* = try e.bodyInst(c, .Load, column, &.{try e.bodyInst(c, .AccessChain, ptr, &.{ base, try e.constU32(first + @as(u32, @intCast(k))) })});
        try e.b.put(&c.body, .CompositeConstruct, parts);
        return parts[1];
    }

    /// `access_const` (`index`) or `access` (`dynamic`, an instruction) of pointer `base` (instruction), in an extended uniform
    /// layout: a struct member by its index there, an element by its own; a narrow matrix reached so is read (`Val.loaded`).
    fn uniformChain(e: *Emitter, c: *FnCtx, i: ir.InstId, base: ir.InstId, index: ?u32, dynamic: ?ir.InstId) Allocator.Error!void {
        const p = c.vals[base];
        const pointee = e.pool.get(c.f.insts[base].type.?).ptr.store;
        // Only a struct or an array holding a narrow matrix has such a layout.
        if (e.pool.get(pointee) == .@"struct") {
            const member = e.pool.structInfo(pointee).members[index.?].type;
            const flat = e.flatIndex(pointee, index.?);
            if (!e.isNarrow(member)) return e.chain(c, i, base, try e.constU32(flat));
            c.vals[i] = .{ .id = try e.columnsOf(c, p.id, member, flat), .loaded = true };
            return;
        }
        const at = if (dynamic) |d| c.vals[d].id else try e.constU32(index.?);
        const elem = e.pool.get(pointee).array.elem;
        if (!e.isNarrow(elem)) return e.chain(c, i, base, at);
        const element = try e.bodyInst(c, .AccessChain, try e.pointerTo(.Uniform, try e.columnsType(elem)), &.{ p.id, at });
        c.vals[i] = .{ .id = try e.columnsOf(c, element, elem, 0), .loaded = true };
    }

    /// `access_const` (`index`) or `access` (`dynamic`) of a pointer that is its value (`Val.loaded`, a narrow matrix or a part of
    /// one): the part of the value, itself loaded. A column at a dynamic index is chosen among the columns, as SPIR-V indexes a
    /// matrix value only by constants.
    fn loadedPart(e: *Emitter, c: *FnCtx, i: ir.InstId, base: ir.InstId, index: ?u32, dynamic: ?ir.InstId) Allocator.Error!void {
        const v = c.vals[base].id;
        const whole = e.pool.get(c.f.insts[base].type.?).ptr.store;
        const ty = try e.tyId(e.pool.get(c.f.insts[i].type.?).ptr.store, .plain);
        if (index) |k| {
            c.vals[i] = .{ .id = try e.bodyInst(c, .CompositeExtract, ty, &.{ v, k }), .loaded = true };
            return;
        }
        const at = c.vals[dynamic.?].id;
        if (e.pool.get(whole) == .vec) {
            c.vals[i] = .{ .id = try e.bodyInst(c, .VectorExtractDynamic, ty, &.{ v, at }), .loaded = true };
            return;
        }
        const mt = e.pool.get(whole).mat;
        const bool_ty = try e.tyId(.bool, .plain);
        const bvec = try e.typeInst(.TypeVector, &.{ bool_ty, mt.rows });
        const splat = try e.arena.alloc(u32, mt.rows);
        var chosen = try e.bodyInst(c, .CompositeExtract, ty, &.{ v, 0 });
        for (1..mt.cols) |k| {
            const column = try e.bodyInst(c, .CompositeExtract, ty, &.{ v, @intCast(k) });
            const is = try e.bodyInst(c, .IEqual, bool_ty, &.{ at, try e.constU32(@intCast(k)) });
            @memset(splat, is);
            const cond = try e.bodyInst(c, .CompositeConstruct, bvec, splat);
            chosen = try e.bodyInst(c, .Select, ty, &.{ cond, column, chosen });
        }
        c.vals[i] = .{ .id = chosen, .loaded = true };
    }

    /// `id`, a value of type `t` in extended uniform layout `l`, as a plain value: a narrow matrix from its columns.
    fn fromUniform(e: *Emitter, c: *FnCtx, id: Id, t: TypeId, l: Layout) Allocator.Error!Id {
        if (!isUniform(l)) return e.convert(c, id, t, l, .plain);
        const info = e.pool.get(t);
        const n = if (info == .@"struct") e.pool.structInfo(t).members.len else info.array.count.?;
        const parts = try e.arena.alloc(u32, n + 2);
        parts[0] = try e.tyId(t, .plain);
        parts[1] = e.b.newId();
        var flat: u32 = 0;
        for (parts[2..], 0..) |*p, k| {
            const elem: TypeId = if (info == .@"struct") e.pool.structInfo(t).members[k].type else info.array.elem;
            if (!e.isNarrow(elem)) {
                const el = e.norm(elem, .uniform);
                const at: u32 = if (info == .@"struct") flat else @intCast(k);
                p.* = try e.fromUniform(c, try e.bodyInst(c, .CompositeExtract, try e.tyId(elem, el), &.{ id, at }), elem, el);
                flat += 1;
                continue;
            }
            // The columns: members of the struct, or of the element's own struct.
            const cols = e.pool.get(elem).mat.cols;
            const holder = if (info == .@"struct") id else try e.bodyInst(c, .CompositeExtract, try e.columnsType(elem), &.{ id, @intCast(k) });
            const first: u32 = if (info == .@"struct") flat else 0;
            const columns = try e.arena.alloc(u32, cols + 2);
            columns[0] = try e.tyId(elem, .plain);
            columns[1] = e.b.newId();
            for (columns[2..], 0..) |*col, j| col.* = try e.bodyInst(c, .CompositeExtract, try e.columnType(elem), &.{ holder, first + @as(u32, @intCast(j)) });
            try e.b.put(&c.body, .CompositeConstruct, columns);
            p.* = columns[1];
            flat += cols;
        }
        try e.b.put(&c.body, .CompositeConstruct, parts);
        return parts[1];
    }

    /// `OpAccessChain` from pointer `base` by one index; the result is instruction `i`.
    /// Whether a parameter of type `t` is a texture or sampler that may come from a binding array (`Val.nonuniform`).
    fn handleParam(e: *const Emitter, t: TypeId) bool {
        return e.binding_arrays and (e.pool.get(t) == .texture_sampled or t == .sampler);
    }

    /// Decorates `id` `NonUniform` (Vulkan's rule for a descriptor that is not dynamically uniform), and enables binding arrays'
    /// non-uniform indexing, which is what the decoration is for.
    fn nonUniform(e: *Emitter, id: Id) Allocator.Error!void {
        try e.b.capability(.ShaderNonUniform);
        try e.b.capability(.SampledImageArrayNonUniformIndexing);
        try e.b.extension("SPV_EXT_descriptor_indexing");
        try e.b.decorate(id, .NonUniform, &.{});
    }

    fn chain(e: *Emitter, c: *FnCtx, i: ir.InstId, base: ir.InstId, index: Id) Allocator.Error!void {
        const p = c.vals[base];
        const layout = e.norm(e.pool.get(c.f.insts[i].type.?).ptr.store, childLayout(p.layout));
        const id = e.b.newId();
        try e.b.put(&c.body, .AccessChain, &.{ try e.tyId(c.f.insts[i].type.?, layout), id, p.id, index });
        c.vals[i] = .{ .id = id, .layout = layout };
    }

    // ---- entry points ----

    const IoVar = struct { id: Id, io: interface.Io, sample_mask: bool };

    fn entryPoint(e: *Emitter, ep: *const ir.EntryPoint) Error!void {
        const f = &e.m.functions[ep.function];
        var iface: std.ArrayList(u32) = .empty;
        const inputs = try e.arena.alloc(IoVar, ep.inputs.len);
        for (ep.inputs, inputs) |io, *v| v.* = try e.ioVar(ep, f, io, .Input);
        const outputs = try e.arena.alloc(IoVar, ep.outputs.len);
        for (ep.outputs, outputs) |io, *v| v.* = try e.ioVar(ep, f, io, .Output);
        for (inputs) |v| try iface.append(e.arena, v.id);
        for (outputs) |v| try iface.append(e.arena, v.id);

        const void_ty = try e.voidType();
        const fn_ty = try e.typeInst(.TypeFunction, &.{void_ty});
        const wrapper = e.b.newId();
        try e.b.put(&e.b.functions, .Function, &.{ void_ty, wrapper, 0, fn_ty });
        try e.b.put(&e.b.functions, .Label, &.{e.b.newId()});
        var body: Words = .empty;

        // The values of the inputs, then the arguments: a struct parameter is built from its members.
        const loaded = try e.arena.alloc(Id, inputs.len);
        for (inputs, loaded) |v, *out| out.* = try e.ioLoad(&body, v);
        const args = try e.arena.alloc(u32, f.params.len + 3);
        args[0] = if (f.result) |r| try e.tyId(r, .plain) else void_ty;
        args[1] = e.b.newId();
        args[2] = e.func_ids[ep.function];
        for (f.params, 0..) |p, k| {
            var members: std.ArrayList(u32) = .empty;
            var whole: ?Id = null;
            for (inputs, loaded) |v, id| {
                if (v.io.param.? != k) continue;
                if (v.io.member == null) whole = id else try members.append(e.arena, id);
            }
            if (whole) |w| {
                args[3 + k] = w;
                continue;
            }
            const construct = try e.arena.alloc(u32, members.items.len + 2);
            construct[0] = try e.tyId(p.type, .plain);
            construct[1] = e.b.newId();
            @memcpy(construct[2..], members.items);
            try e.b.put(&body, .CompositeConstruct, construct);
            args[3 + k] = construct[1];
        }
        try e.b.put(&body, .FunctionCall, args);
        // An invocation that discarded ends here, writing no output (`Options.vulkan_1_1`).
        if (ep.stage == .fragment and e.discarded != null) {
            const flag = e.discarded.?;
            const discarded = e.b.newId();
            try e.b.put(&body, .Load, &.{ try e.tyId(.bool, .plain), discarded, flag });
            const kill = e.b.newId();
            const merge = e.b.newId();
            try e.b.put(&body, .SelectionMerge, &.{ merge, 0 });
            try e.b.put(&body, .BranchConditional, &.{ discarded, kill, merge });
            try e.b.put(&body, .Label, &.{kill});
            try e.b.put(&body, .Kill, &.{});
            try e.b.put(&body, .Label, &.{merge});
        }

        for (outputs) |v| {
            var id: Id = args[1];
            if (v.io.member) |member| {
                id = e.b.newId();
                try e.b.put(&body, .CompositeExtract, &.{ try e.tyId(v.io.type, .plain), id, args[1], member });
            }
            try e.ioStore(&body, v, id);
        }
        try e.b.put(&body, .Return, &.{});
        try e.b.functions.appendSlice(e.arena, body.items);
        try e.b.put(&e.b.functions, .FunctionEnd, &.{});

        const model: spec.ExecutionModel = switch (ep.stage) {
            .vertex => .Vertex,
            .fragment => .Fragment,
            .compute => .GLCompute,
        };
        try e.b.putString(&e.b.entry_points, .EntryPoint, &.{ @backingInt(model), wrapper }, ep.name, iface.items);
        switch (ep.stage) {
            .fragment => {
                try e.b.put(&e.b.execution_modes, .ExecutionMode, &.{ wrapper, @backingInt(spec.ExecutionMode.OriginUpperLeft) });
                for (outputs) |v| {
                    if (v.io.kind == .builtin and v.io.kind.builtin == .frag_depth) {
                        try e.b.put(&e.b.execution_modes, .ExecutionMode, &.{ wrapper, @backingInt(spec.ExecutionMode.DepthReplacing) });
                    }
                }
            },
            .compute => {
                const size = ep.workgroup_size.?;
                try e.b.put(&e.b.execution_modes, .ExecutionMode, &.{ wrapper, @backingInt(spec.ExecutionMode.LocalSize), size[0], size[1], size[2] });
            },
            .vertex => {},
        }
    }

    /// Whether `io` is an f16 location, which travels as f32.
    fn viaF32(e: *const Emitter, io: interface.Io) bool {
        return io.kind == .location and e.pool.holdsF16(io.type);
    }

    fn isMask(io: interface.Io) bool {
        return io.kind == .builtin and io.kind.builtin == .sample_mask;
    }

    /// An `Input` or `Output` variable for `io`, with its decorations.
    fn ioVar(e: *Emitter, ep: *const ir.EntryPoint, f: *const ir.Function, io: interface.Io, sc: spec.StorageClass) Allocator.Error!IoVar {
        const mask = isMask(io);
        // An f16 location is an f32 one on the wire, converted in the wrapper, as Tint and naga do: so `StorageInputOutput16`,
        // which lavapipe lacks, is not needed, and a 32-bit vertex format or colour target is what the pipeline binds.
        const value_ty = if (e.viaF32(io)) try e.withScalarType(io.type, .f32) else try e.tyId(io.type, .plain);
        const ty = if (mask) try e.typeInst(.TypeArray, &.{ value_ty, try e.constU32(1) }) else value_ty;
        const id = e.b.newId();
        try e.b.put(&e.b.globals, .Variable, &.{ try e.pointerTo(sc, ty), id, @backingInt(sc) });
        const input = sc == .Input;
        switch (io.kind) {
            .builtin => |bi| {
                const target: spec.BuiltIn = switch (bi) {
                    .position => if (input) .FragCoord else .Position,
                    .vertex_index => .VertexIndex,
                    .instance_index => .InstanceIndex,
                    .front_facing => .FrontFacing,
                    .frag_depth => .FragDepth,
                    .sample_index => .SampleId,
                    .sample_mask => .SampleMask,
                    .local_invocation_id => .LocalInvocationId,
                    .local_invocation_index => .LocalInvocationIndex,
                    .global_invocation_id => .GlobalInvocationId,
                    .workgroup_id => .WorkgroupId,
                    .num_workgroups => .NumWorkgroups,
                    .clip_distances => .ClipDistance,
                    .subgroup_invocation_id => .SubgroupLocalInvocationId,
                    .subgroup_size => .SubgroupSize,
                };
                try e.b.decorate(id, .BuiltIn, &.{@backingInt(target)});
                if (bi == .sample_index) try e.b.capability(.SampleRateShading);
                if (bi == .clip_distances) try e.b.capability(.ClipDistance);
                if (bi == .subgroup_invocation_id or bi == .subgroup_size) try e.b.capability(.GroupNonUniform);
                // Vulkan requires Flat on SampleId, an integer fragment input (VUID-StandaloneSpirv-Flat-04744); SampleMask, an
                // array, only allows it and gets it as Tint writes it.
                if (input and (bi == .sample_index or bi == .sample_mask)) try e.b.decorate(id, .Flat, &.{});
                // The subgroup built-ins are integers too: Flat in a fragment shader.
                if (input and ep.stage == .fragment and (bi == .subgroup_invocation_id or bi == .subgroup_size)) try e.b.decorate(id, .Flat, &.{});
                if (io.invariant and !input) try e.b.decorate(id, .Invariant, &.{});
            },
            .location => |loc| {
                try e.b.decorate(id, .Location, &.{loc.n});
                // Dual-source blending: the second source is the output of index 1 at location 0.
                if (loc.blend_src) |b| try e.b.decorate(id, .Index, &.{b});
                // Vertex outputs and fragment inputs are interpolated; vertex inputs and fragment outputs are not (VUID 06201/06202).
                if ((ep.stage == .vertex and !input) or (ep.stage == .fragment and input)) {
                    switch (loc.interpolation.type) {
                        .perspective => {},
                        .linear => try e.b.decorate(id, .NoPerspective, &.{}),
                        .flat => try e.b.decorate(id, .Flat, &.{}),
                    }
                    switch (loc.interpolation.sampling) {
                        .center, .first, .either => {},
                        .centroid => try e.b.decorate(id, .Centroid, &.{}),
                        .sample => {
                            try e.b.decorate(id, .Sample, &.{});
                            try e.b.capability(.SampleRateShading);
                        },
                    }
                }
            },
        }
        if (e.opts.debug_names) {
            const owner = if (io.param) |p| f.params[p] else null;
            const struct_type = if (owner) |o| o.type else f.result.?;
            const name = if (io.member) |m| e.pool.structInfo(struct_type).members[m].name else if (owner) |o| o.name else "result";
            try e.b.name(id, name);
        }
        return .{ .id = id, .io = io, .sample_mask = mask };
    }

    /// The pointer to what the wrapper reads or writes: the variable, or element 0 of the sample mask's array.
    fn ioPointer(e: *Emitter, body: *Words, v: IoVar, sc: spec.StorageClass) Allocator.Error!Id {
        if (!v.sample_mask) return v.id;
        const id = e.b.newId();
        try e.b.put(body, .AccessChain, &.{ try e.pointerTo(sc, try e.tyId(v.io.type, .plain)), id, v.id, try e.constU32(0) });
        return id;
    }

    fn ioLoad(e: *Emitter, body: *Words, v: IoVar) Allocator.Error!Id {
        const ptr = try e.ioPointer(body, v, .Input);
        const id = e.b.newId();
        if (!e.viaF32(v.io)) {
            try e.b.put(body, .Load, &.{ try e.tyId(v.io.type, .plain), id, ptr });
            return id;
        }
        try e.b.put(body, .Load, &.{ try e.withScalarType(v.io.type, .f32), id, ptr });
        const narrow = e.b.newId();
        try e.b.put(body, .FConvert, &.{ try e.tyId(v.io.type, .plain), narrow, id });
        return narrow;
    }

    fn ioStore(e: *Emitter, body: *Words, v: IoVar, id: Id) Allocator.Error!void {
        var stored = id;
        if (e.viaF32(v.io)) {
            stored = e.b.newId();
            try e.b.put(body, .FConvert, &.{ try e.withScalarType(v.io.type, .f32), stored, id });
        }
        try e.b.put(body, .Store, &.{ try e.ioPointer(body, v, .Output), stored });
    }
};

test "every texel format of the front end has an entry in the format table" {
    var n: usize = 0;
    for (resolve.table) |entry| {
        if (entry.kind != .texel_format) continue;
        n += 1;
        try std.testing.expect(formats.get(entry.name) != null);
    }
    try std.testing.expectEqual(formats.kvs.len, n);
}
