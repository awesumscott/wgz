//! The DXIL emitter (docs/design/d3d12-backend.md, "Shaders"): one container per entry point, shader model 6.0 (6.2 for one
//! that uses `f16`), from the verified IR after `workgroup_init.zeroWorkgroup`.
//!
//! - Everything is scalar: an IR value is the flat list of its scalars (vectors by component, matrices column by column, arrays
//!   by element, structs by member), each one LLVM value; a `bool` is `i1`.
//! - Every call is inlined into the entry function, which DXIL requires of shader models below 6.3 (no user function survives).
//! - Locals and private variables become SSA values while the walk writes the blocks (Braun et al.'s construction: a block is
//!   sealed once its predecessors are known, which structured control flow makes immediate), unless their type holds an array:
//!   such a variable is memory, one `alloca` per leaf (a scalar position path through the structs, with every array, vector and
//!   matrix level folded into one index), and so is every workgroup variable (one group-shared global per leaf).
//! - Structured control flow becomes blocks: an `if` branches to its arms and a merge block, a loop has a header (its body's first
//!   block), a continue block and a merge block; `break`, `continue` and `return` branch to the innermost of those. Code no
//!   branch reaches is not written.
//! - Inputs and outputs are loaded and stored through `dx.op.loadInput` and `dx.op.storeOutput` with one signature element per
//!   IO, a row each; compute built-ins and `sample_index` and `sample_mask` inputs are `dx.op` calls of their own. Between the
//!   vertex and fragment stages each value has a fixed row (`interstage`), since D3D12 links them by register.
//! - Resources (`resources.zig` maps the bindings) get their handles at the start of the entry point. Uniform buffers are
//!   CBVs read a 16-byte row at a time (`cbufferLoadLegacy`), storage buffers raw SRVs or UAVs read and written at byte offsets
//!   the WGSL layout gives (`bufferLoad`, `bufferStore`; `rawBufferLoad`, `rawBufferStore` for `f16`), and `arrayLength` divides
//!   the view's byte size (`getDimensions`).
//!   Textures and samplers are handles, passed around like values.
//! - `vertex_index`, `instance_index` and `num_workgroups` add or read the system constants (`resources.system_register`).
//! - `f16` is `half`, a native 16-bit type: an entry point whose code has a `half` is shader model 6.2 and DXIL 1.2, with the
//!   16-bit data layout, the low precision shader flags and `SFI0`'s native low precision feature; the others stay 6.0.
const std = @import("std");
const ir = @import("../ir.zig");
const interface = @import("../interface.zig");
const types = @import("../types.zig");
const value = @import("../value.zig");
const workgroup_init = @import("../workgroup_init.zig");
const llvm = @import("llvm.zig");
const container = @import("container.zig");
const signature = @import("signature.zig");
const resources = @import("resources.zig");
const front = @import("../resolve.zig");

const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const InstId = ir.InstId;
const Value = llvm.Value;
const Element = signature.Element;

/// Emission options.
pub const Options = struct {
    /// A module without entry points is emitted as one container whose entry point `main` inlines every function no other
    /// function calls, with zero arguments: a pixel shader when one of them discards or takes derivatives, else a 1x1x1 compute
    /// shader. That is how the lowering cases without an entry point reach the validator.
    every_function: bool = false,
    /// Clamps every dynamic index into a uniform or storage buffer into its array, vector or matrix (a runtime-sized array:
    /// below `arrayLength`), as the IR does every other index. Off, the views' bounds are relied on: D3D12 reads zero and drops
    /// writes outside a view, which D5 tests on WARP and the Arc; a device where that fails turns this on.
    clamp_buffer_indices: bool = false,
};

/// The system constants an entry point reads at `b0, space8` (`resources.system_register`), which the backend sets as root
/// constants.
pub const System = enum {
    none,
    /// A vertex shader reading `vertex_index` or `instance_index`: the first vertex (the base vertex of an indexed draw) and
    /// the first instance, two words.
    draw,
    /// A compute shader reading `num_workgroups`: the dispatch's x, y and z, three words.
    dispatch,
};

/// One entry point's container.
pub const Entry = struct {
    name: []const u8,
    stage: ir.Stage,
    /// The signed DXBC container.
    bytes: []const u8,
    /// The system constants it reads.
    system: System,
};

/// The containers of a module, one per entry point in the module's order.
pub const Output = struct { entries: []const Entry };

/// What `emit` can fail with.
pub const Error = error{
    OutOfMemory,
    /// `Options.every_function` met what has no entry point to give it meaning: a texture or sampler parameter, or workgroup
    /// variables in a pixel shader.
    Unsupported,
    /// A compute entry point's workgroup size is beyond D3D12's limits (`max_workgroup`), which no D3D12 device lifts. WebGPU's
    /// own limits are lower, so such a pipeline fails its creation on every device anyway.
    WorkgroupTooLarge,
    /// A vertex output or fragment input location is `interstage.locations` or more, beyond the 16 inter-stage variables the
    /// D3D12 backend reports, so no D3D12 pipeline could use it.
    LocationTooLarge,
};

/// The registers of the inter-stage signature: the vertex shader's outputs and the fragment shader's inputs. D3D12 links the two
/// stages by register, so each value has a register of its own whatever else either stage declares: `SV_Position` the first,
/// location `n` the one after it, and the values the rasterizer makes (`SV_IsFrontFace`) after every location, then the clip
/// distances.
pub const interstage = struct {
    /// The locations there are registers for: D3D12's `maxInterStageShaderVariables` (WebGPU's default).
    pub const locations = 16;
    /// `SV_Position`'s register.
    pub const position = 0;
    /// `SV_IsFrontFace`'s register.
    pub const front_facing = locations + 1;
    /// The first of `SV_ClipDistance`'s two registers, a vertex output the fragment shader does not read.
    pub const clip_distances = front_facing + 1;

    /// Location `n`'s register.
    pub fn location(n: u32) Error!u32 {
        if (n >= locations) return error.LocationTooLarge;
        return n + 1;
    }
};

/// D3D12's workgroup limits: X, Y and Z (`D3D12_CS_THREAD_GROUP_MAX_X`, `_Y`, `_Z`), and their product
/// (`D3D12_CS_THREAD_GROUP_MAX_THREADS_PER_GROUP`).
pub const max_workgroup = struct {
    pub const size = [3]u32{ 1024, 1024, 64 };
    pub const invocations = 1024;
};

/// The DXIL versions the emitter writes: shader model 6.0 and DXIL 1.0, or 6.2 and 1.2 (native 16-bit types) for an entry point
/// with a `half`, and the validator version DXC 1.10.2611 declares, which fixes `PSV0`'s layout.
const shader_model: container.Version = .{ .major = 6, .minor = 0 };
const shader_model_16bit: container.Version = .{ .major = 6, .minor = 2 };
/// The shader model that has 64-bit atomics (`atomicBinOp.i64`, `atomicrmw` on an `i64`).
const shader_model_int64_atomics: container.Version = .{ .major = 6, .minor = 6 };
const valver: container.Version = .{ .major = 1, .minor = 10 };

/// Emits every entry point of `module`, which must pass `ir_verify`. Everything is allocated in `arena`.
pub fn emit(arena: Allocator, module: *const ir.Module, opts: Options) Error!Output {
    const m = try workgroup_init.zeroWorkgroup(arena, module.*);
    var entries: std.ArrayList(Entry) = .empty;
    for (m.entry_points) |ep| {
        if (ep.workgroup_size) |size| {
            for (size, max_workgroup.size) |n, max| if (n > max) return error.WorkgroupTooLarge;
            if (@as(u64, size[0]) * size[1] * size[2] > max_workgroup.invocations) return error.WorkgroupTooLarge;
        }
        var e: Emitter = try .init(arena, &m, opts);
        const bytes = try e.entryPoint(.{ .real = ep });
        try entries.append(arena, .{ .name = ep.name, .stage = ep.stage, .bytes = bytes, .system = e.system });
    }
    if (m.entry_points.len == 0 and opts.every_function and m.functions.len != 0) {
        var e: Emitter = try .init(arena, &m, opts);
        const stage: ir.Stage = if (fragmentOnly(&m)) .fragment else .compute;
        const bytes = try e.entryPoint(.{ .every = stage });
        try entries.append(arena, .{ .name = "main", .stage = stage, .bytes = bytes, .system = e.system });
    }
    return .{ .entries = entries.items };
}

/// Whether a function of `m` discards or takes a derivative (`fwidth`, or a sample at an implicit level).
fn fragmentOnly(m: *const ir.Module) bool {
    for (m.functions) |f| for (f.insts) |in| switch (in.op) {
        .discard => return true,
        .builtin => |b| if (b.fn_ == .fwidth) return true,
        .sample => |x| if (x.level == .auto) return true,
        else => {},
    };
    return false;
}

/// What an IR instruction stands for during the walk.
const Rep = union(enum) {
    none,
    /// The value's scalars.
    vals: []const Value,
    ptr: Ptr,
};

/// A pointer: a variable and the steps from it to the pointee, of IR type `type`.
const Ptr = struct {
    root: *const Root,
    type: TypeId,
    steps: []const Step,
};

/// A member or element, at a constant or a dynamic `u32` index, and the IR type it reaches.
const Step = struct {
    index: union(enum) { konst: u32, dyn: Value },
    type: TypeId,
};

/// A variable: SSA values (one variable per scalar, from `first`), memory (a pointer per leaf), a buffer, or a texture or
/// sampler.
const Root = struct {
    type: TypeId,
    kind: union(enum) {
        ssa: u32,
        memory: []const Value,
        /// A uniform or storage buffer: its handle, and whether it is a CBV or a raw SRV or UAV.
        buffer: struct { handle: Value, class: resources.Class },
        /// A texture or sampler: its handle is its value.
        handle: Value,
        /// A binding array: each element's handle is made where it is loaded.
        handles: *Handles,
    },
};

/// A binding array's registers: an element's handle is `createHandle` of its class and range at `register` plus its index.
const Handles = struct {
    class: resources.Class,
    register: u32,
    /// What `newHandle` annotates an element's handle with at shader model 6.6.
    binding: resources.Binding,
    elem: ?Texel,
    /// Set by `createHandles`.
    range_id: u32 = 0,
};

/// A resource an entry point binds: a bound variable, or the system constants.
const Res = struct {
    binding: resources.Binding,
    name: []const u8,
    /// The type of `dx.resources`'s symbol for it: the named struct DXC would declare.
    symbol: llvm.TypeId,
    /// A texture's element: its component type and count.
    elem: ?Texel = null,
    /// A CBV's size in bytes.
    size: u32 = 0,
    /// Where `createHandles` puts the handle: in the variable's root, or `Emitter.system_handle`. A binding array has none.
    slot: ?*Value,
    /// A binding array's registers, whose range id `createHandles` sets.
    handles: ?*Handles = null,
};

/// The elements of a texture: a sampled one's four of its sample type, a storage one's channels of its format.
const Texel = struct { comp: signature.CompType, n: u8 };

/// A byte offset into a buffer: a constant part, and a dynamic one known to be a multiple of `dyn_align`.
const Offset = struct { konst: u32 = 0, dyn: ?Value = null, dyn_align: u32 = 1 << 16 };

/// How a buffer's scalar is read and written: as a 32-bit float, a 32-bit integer (`i32`, `u32`) or a 16-bit float.
const Kind = enum {
    f32,
    i32,
    f16,

    fn of(s: TypeId) Kind {
        return switch (s) {
            .f32 => .f32,
            .f16 => .f16,
            else => .i32,
        };
    }

    /// The bytes of one scalar.
    fn size(k: Kind) u32 {
        return if (k == .f16) 2 else 4;
    }
};

/// Where a type's scalars are: for each flat position its scalar type, its leaf and its element in the leaf; for each leaf its
/// element count and scalar type. A leaf is one scalar position of the struct tree, with every array, vector and matrix level
/// folded into its elements.
const Layout = struct {
    scalars: []const TypeId,
    leaf_of: []const u32,
    elem_of: []const u32,
    leaf_count: []const u32,
    leaf_scalar: []const TypeId,
};

/// The SSA construction's per-block state.
const Blk = struct {
    preds: std.ArrayList(u32) = .empty,
    sealed: bool = false,
    /// Phis made before the block was sealed, completed when it is.
    incomplete: std.ArrayList(struct { v: u32, phi: u32 }) = .empty,
    /// Its index among the function's blocks once placed.
    placed: ?u32 = null,
};

const Loop = struct { cont: u32, merge: u32 };

/// One inlined call.
const Frame = struct {
    func: *const ir.Function,
    vals: []Rep,
    args: []const Rep,
    locals: []const *const Root,
    /// The SSA variables of the result's scalars.
    ret: ?u32,
    exit: u32,
    loops: std.ArrayList(Loop) = .empty,
};

/// What `entryPoint` emits.
const Target = union(enum) {
    real: ir.EntryPoint,
    /// `Options.every_function`'s entry point.
    every: ir.Stage,
};

const Emitter = struct {
    a: Allocator,
    m: *const ir.Module,
    pool: *const types.Pool,
    out: llvm.Module = .{},
    body: *llvm.Body,
    t_void: llvm.TypeId,
    t_bool: llvm.TypeId,
    t_i8: llvm.TypeId,
    t_i32: llvm.TypeId,
    t_f32: llvm.TypeId,
    layouts: std.AutoHashMapUnmanaged(TypeId, Layout) = .empty,
    /// `dx.op` functions by name.
    ops: std.StringHashMapUnmanaged(u32) = .empty,
    /// Attribute set ids (index plus one) by kind.
    attrs: [4]u32 = .{ 0, 0, 0, 0 },
    blocks: std.ArrayList(Blk) = .empty,
    cur: ?u32 = null,
    /// The value of each SSA variable in each block it was defined or read in, by `var << 32 | block`.
    defs: std.AutoHashMapUnmanaged(u64, Value) = .empty,
    var_types: std.ArrayList(llvm.TypeId) = .empty,
    /// The operands of each phi while the walk runs, by instruction.
    phi_ops: std.AutoHashMapUnmanaged(u32, std.ArrayList(llvm.Incoming)) = .empty,
    /// The `alloca`s, which go at the start of the entry block.
    allocas: std.ArrayList(u32) = .empty,
    /// Private and workgroup variables, made at the start of the entry point.
    globals: []?*const Root,
    shared_bytes: u32 = 0,
    stage: ir.Stage = .compute,
    sample_frequency: bool = false,
    inputs: std.ArrayList(Element) = .empty,
    outputs: std.ArrayList(Element) = .empty,
    opts: Options,
    /// The resources the entry point binds; in `resources.psv_order` once `createHandles` sorted them.
    res: std.ArrayList(Res) = .empty,
    system: System = .none,
    system_handle: Value = undefined,
    /// Row 0 of the system constants, loaded on first use.
    system_row: ?Value = null,
    /// Shader flags the validator expects: a raw buffer is bound; a UAV texture of more than one channel is loaded.
    raw_buffers: bool = false,
    uav_multi_load: bool = false,
    /// Whether the entry point runs a wave operation or reads a lane built-in (the `WaveOps` shader flag and feature).
    wave_ops: bool = false,
    /// Whether the module has an atomic on a 64-bit integer, which is shader model 6.6's: handles are then made by binding and
    /// annotated (`newHandle`), as `CreateHandle` is not allowed there.
    int64_atomics: bool = false,
    /// Whether the entry point has such an atomic in group-shared memory.
    int64_shared_atomics: bool = false,

    fn init(a: Allocator, m: *const ir.Module, opts: Options) Error!Emitter {
        var e: Emitter = .{ .a = a, .m = m, .pool = &m.types, .opts = opts, .body = undefined, .t_void = 0, .t_bool = 0, .t_i8 = 0, .t_i32 = 0, .t_f32 = 0, .globals = try a.alloc(?*const Root, m.globals.len) };
        @memset(e.globals, null);
        e.body = try a.create(llvm.Body);
        e.body.* = .{};
        e.t_void = try e.out.intern(a, .void);
        e.t_bool = try e.out.int(a, 1);
        e.t_i8 = try e.out.int(a, 8);
        e.t_i32 = try e.out.int(a, 32);
        e.t_f32 = try e.out.intern(a, .float);
        e.int64_atomics = m.usesInt64Atomics();
        return e;
    }

    // ---- types and layout ----

    fn layout(e: *Emitter, t: TypeId) Error!Layout {
        if (e.layouts.get(t)) |l| return l;
        var scalars: std.ArrayList(TypeId) = .empty;
        var leaf_of: std.ArrayList(u32) = .empty;
        var elem_of: std.ArrayList(u32) = .empty;
        var leaf_count: std.ArrayList(u32) = .empty;
        var leaf_scalar: std.ArrayList(TypeId) = .empty;
        switch (e.pool.get(t)) {
            .vec, .mat => {
                const elem = e.pool.scalarOf(t) orelse e.pool.get(t).mat.elem;
                const n: u32 = switch (e.pool.get(t)) {
                    .vec => |v| v.n,
                    else => |mt| @as(u32, mt.mat.cols) * mt.mat.rows,
                };
                for (0..n) |k| {
                    try scalars.append(e.a, elem);
                    try leaf_of.append(e.a, 0);
                    try elem_of.append(e.a, @intCast(k));
                }
                try leaf_count.append(e.a, n);
                try leaf_scalar.append(e.a, elem);
            },
            .array => |r| {
                const el = try e.layout(r.elem);
                const n = r.count.?;
                for (0..n) |i| for (el.scalars, el.leaf_of, el.elem_of) |s, lf, x| {
                    try scalars.append(e.a, s);
                    try leaf_of.append(e.a, lf);
                    try elem_of.append(e.a, @as(u32, @intCast(i)) * el.leaf_count[lf] + x);
                };
                for (el.leaf_count) |c| try leaf_count.append(e.a, c * n);
                try leaf_scalar.appendSlice(e.a, el.leaf_scalar);
            },
            .@"struct" => for (e.pool.structInfo(t).members) |mb| {
                const ml = try e.layout(mb.type);
                const base: u32 = @intCast(leaf_count.items.len);
                try scalars.appendSlice(e.a, ml.scalars);
                for (ml.leaf_of) |lf| try leaf_of.append(e.a, base + lf);
                try elem_of.appendSlice(e.a, ml.elem_of);
                try leaf_count.appendSlice(e.a, ml.leaf_count);
                try leaf_scalar.appendSlice(e.a, ml.leaf_scalar);
            },
            // A scalar; an atomic is its integer.
            else => {
                const s = if (e.pool.get(t) == .atomic) e.pool.get(t).atomic else t;
                try scalars.append(e.a, s);
                try leaf_of.append(e.a, 0);
                try elem_of.append(e.a, 0);
                try leaf_count.append(e.a, 1);
                try leaf_scalar.append(e.a, s);
            },
        }
        const l: Layout = .{ .scalars = scalars.items, .leaf_of = leaf_of.items, .elem_of = elem_of.items, .leaf_count = leaf_count.items, .leaf_scalar = leaf_scalar.items };
        try e.layouts.put(e.a, t, l);
        return l;
    }

    fn count(e: *Emitter, t: TypeId) Error!u32 {
        return @intCast((try e.layout(t)).scalars.len);
    }

    /// Whether a type holds an array at any depth.
    fn hasArray(e: *Emitter, t: TypeId) bool {
        return switch (e.pool.get(t)) {
            .array => true,
            .@"struct" => for (e.pool.structInfo(t).members) |mb| {
                if (e.hasArray(mb.type)) break true;
            } else false,
            else => false,
        };
    }

    /// The LLVM type of an IR scalar in registers.
    fn reg(e: *Emitter, s: TypeId) Error!llvm.TypeId {
        return switch (s) {
            .bool => e.t_bool,
            .f32 => e.t_f32,
            .f16 => e.tHalf(),
            .i64, .u64 => e.tI64(),
            else => e.t_i32,
        };
    }

    /// `i64`, interned on first use.
    fn tI64(e: *Emitter) Error!llvm.TypeId {
        return e.out.int(e.a, 64);
    }

    /// The integer constant of the type of `like` (an `i32` or `i64` value) holding the low bits of `v`.
    fn intLike(e: *Emitter, like: Value, v: u64) Error!Value {
        return e.out.constInt(e.a, e.out.typeOf(e.body, like), v);
    }

    /// The LLVM type of an IR scalar in memory, where a `bool` is an `i32`.
    fn mem(e: *Emitter, s: TypeId) Error!llvm.TypeId {
        return if (s == .bool) e.t_i32 else e.reg(s);
    }

    /// `half`, interned on first use: a module that has it is one with native 16-bit types.
    fn tHalf(e: *Emitter) Error!llvm.TypeId {
        return e.out.intern(e.a, .half);
    }

    fn ptrTo(e: *Emitter, t: llvm.TypeId, space: u8) Error!llvm.TypeId {
        return e.out.intern(e.a, .{ .pointer = .{ .pointee = t, .space = space } });
    }

    // ---- constants ----

    fn i32c(e: *Emitter, v: u32) Error!Value {
        return e.out.constInt(e.a, e.t_i32, v);
    }

    fn f32c(e: *Emitter, v: f32) Error!Value {
        return e.out.constFloat(e.a, @bitCast(v));
    }

    fn f16c(e: *Emitter, v: f16) Error!Value {
        return e.out.constHalf(e.a, @bitCast(v));
    }

    /// The float constant `v` of the type of float value `like` (`float` or `half`).
    fn floatLike(e: *Emitter, like: Value, v: f64) Error!Value {
        if (e.out.types.items[e.out.typeOf(e.body, like)] == .half) return e.f16c(@floatCast(v));
        return e.f32c(@floatCast(v));
    }

    fn boolc(e: *Emitter, v: bool) Error!Value {
        return e.out.constInt(e.a, e.t_bool, @intFromBool(v));
    }

    /// The scalars of constant `v` of type `t`.
    fn constant(e: *Emitter, t: TypeId, v: value.Value, out: *std.ArrayList(Value)) Error!void {
        switch (e.pool.get(t)) {
            .bool => try out.append(e.a, try e.boolc(v.bool)),
            .i32 => try out.append(e.a, try e.i32c(@bitCast(v.i32))),
            .u32 => try out.append(e.a, try e.i32c(v.u32)),
            .i64 => try out.append(e.a, try e.out.constInt(e.a, try e.tI64(), @bitCast(v.i64))),
            .u64 => try out.append(e.a, try e.out.constInt(e.a, try e.tI64(), v.u64)),
            .f32 => try out.append(e.a, try e.f32c(v.f32)),
            .f16 => try out.append(e.a, try e.f16c(v.f16)),
            .vec => |vt| for (0..vt.n) |i| try e.constant(vt.elem, v.at(@intCast(i)), out),
            .mat => |mt| for (0..mt.cols) |i| {
                const col = v.at(@intCast(i));
                for (0..mt.rows) |r| try e.constant(mt.elem, col.at(@intCast(r)), out);
            },
            .array => |r| for (0..r.count.?) |i| try e.constant(r.elem, v.at(@intCast(i)), out),
            // A struct.
            else => for (e.pool.structInfo(t).members, 0..) |mb, i| try e.constant(mb.type, v.at(@intCast(i)), out),
        }
    }

    fn zeros(e: *Emitter, t: TypeId) Error![]const Value {
        const l = try e.layout(t);
        const out = try e.a.alloc(Value, l.scalars.len);
        for (l.scalars, out) |s, *o| o.* = switch (s) {
            .bool => try e.boolc(false),
            .f32 => try e.f32c(0),
            .f16 => try e.f16c(0),
            .i64, .u64 => try e.out.constInt(e.a, try e.tI64(), 0),
            else => try e.i32c(0),
        };
        return out;
    }

    // ---- instructions ----

    fn add(e: *Emitter, op: llvm.Op, t: llvm.TypeId) Error!Value {
        try e.body.insts.append(e.a, .{ .op = op, .type = t });
        const i: u32 = @intCast(e.body.insts.items.len - 1);
        const b = e.blocks.items[e.cur.?].placed.?;
        try e.body.blocks.items[b].insts.append(e.a, i);
        return Value.inst(i);
    }

    fn binop(e: *Emitter, code: llvm.BinOp, lhs: Value, rhs: Value) Error!Value {
        return e.add(.{ .binop = .{ .code = code, .lhs = lhs, .rhs = rhs } }, e.out.typeOf(e.body, lhs));
    }

    fn cmp(e: *Emitter, pred: llvm.Pred, lhs: Value, rhs: Value) Error!Value {
        return e.add(.{ .cmp = .{ .pred = pred, .lhs = lhs, .rhs = rhs } }, e.t_bool);
    }

    fn select(e: *Emitter, cond: Value, t: Value, f: Value) Error!Value {
        if (t.eql(f)) return t;
        return e.add(.{ .select = .{ .cond = cond, .if_true = t, .if_false = f } }, e.out.typeOf(e.body, t));
    }

    fn cast(e: *Emitter, code: llvm.CastOp, v: Value, to: llvm.TypeId) Error!Value {
        return e.add(.{ .cast = .{ .code = code, .value = v } }, to);
    }

    /// The `dx.op` function `name` of type `ret (params)`, declared on first use with the attributes of its class.
    fn dxop(e: *Emitter, name: []const u8, ret: llvm.TypeId, params: []const llvm.TypeId, class: enum { readnone, write, barrier, readonly }) Error!u32 {
        if (e.ops.get(name)) |f| return f;
        const ft = try e.out.intern(e.a, .{ .function = .{ .ret = ret, .params = params } });
        const k = @backingInt(class);
        if (e.attrs[k] == 0) {
            try e.out.attr_sets.append(e.a, switch (class) {
                .readnone => &.{ .nounwind, .readnone },
                .write => &.{.nounwind},
                .barrier => &.{ .noduplicate, .nounwind },
                .readonly => &.{ .nounwind, .readonly },
            });
            e.attrs[k] = @intCast(e.out.attr_sets.items.len);
        }
        try e.out.functions.append(e.a, .{ .name = name, .type = ft, .ptr_type = try e.ptrTo(ft, 0), .attrs = e.attrs[k] });
        const f: u32 = @intCast(e.out.functions.items.len - 1);
        try e.ops.put(e.a, name, f);
        return f;
    }

    /// A call of `dx.op` function `f` with opcode `code` and `args`.
    fn call(e: *Emitter, f: u32, code: u32, args: []const Value) Error!Value {
        const all = try e.a.alloc(Value, args.len + 1);
        all[0] = try e.i32c(code);
        @memcpy(all[1..], args);
        const ret = e.out.types.items[e.out.functions.items[f].type].function.ret;
        return e.add(.{ .call = .{ .callee = f, .args = all } }, ret);
    }

    /// A float `dx.op` of class `unary` (FAbs 6, Saturate 7, Cos 12, Sin 13, Atan 17, Hcos 18, Exp 21, Frc 22, Log 23, Sqrt 24,
    /// Rsqrt 25, Round_ne 26, Round_ni 27, DerivCoarseX 83, DerivCoarseY 84).
    /// The overload is `x`'s type's: `.f16` or `.f32`.
    fn unaryF(e: *Emitter, code: u32, x: Value) Error!Value {
        const t = e.out.typeOf(e.body, x);
        const half = e.out.types.items[t] == .half;
        return e.call(try e.dxop(if (half) "dx.op.unary.f16" else "dx.op.unary.f32", t, &.{ e.t_i32, t }, .readnone), code, &.{x});
    }

    /// A `dx.op` of class `binary`: FMax 35, FMin 36 on floats (the overload of `x`'s type), IMax 37, IMin 38, UMax 39, UMin 40 on
    /// integers.
    fn binaryOp(e: *Emitter, code: u32, x: Value, y: Value) Error!Value {
        const t = e.out.typeOf(e.body, x);
        const name = switch (e.out.types.items[t]) {
            .half => "dx.op.binary.f16",
            .float => "dx.op.binary.f32",
            .int => |bits| if (bits == 64) "dx.op.binary.i64" else "dx.op.binary.i32",
            else => "dx.op.binary.i32",
        };
        return e.call(try e.dxop(name, t, &.{ e.t_i32, t, t }, .readnone), code, &.{ x, y });
    }

    // ---- blocks and SSA construction ----

    fn newBlock(e: *Emitter) Error!u32 {
        try e.blocks.append(e.a, .{});
        return @intCast(e.blocks.items.len - 1);
    }

    /// Makes `b` the current block, placing it after the others; a block no branch reaches stays unplaced and leaves no block
    /// current.
    fn start(e: *Emitter, b: u32) Error!void {
        const blk = &e.blocks.items[b];
        if (blk.preds.items.len == 0 and b != 0) {
            e.cur = null;
            return;
        }
        blk.placed = @intCast(e.body.blocks.items.len);
        try e.body.blocks.append(e.a, .{});
        e.cur = b;
    }

    fn br(e: *Emitter, target: u32) Error!void {
        _ = try e.add(.{ .br = target }, e.t_void);
        try e.blocks.items[target].preds.append(e.a, e.cur.?);
        e.cur = null;
    }

    fn condBr(e: *Emitter, cond: Value, then: u32, other: u32) Error!void {
        _ = try e.add(.{ .cond_br = .{ .cond = cond, .then = then, .@"else" = other } }, e.t_void);
        try e.blocks.items[then].preds.append(e.a, e.cur.?);
        try e.blocks.items[other].preds.append(e.a, e.cur.?);
        e.cur = null;
    }

    fn newVars(e: *Emitter, scalars: []const TypeId) Error!u32 {
        const first: u32 = @intCast(e.var_types.items.len);
        for (scalars) |s| try e.var_types.append(e.a, try e.reg(s));
        return first;
    }

    fn writeVar(e: *Emitter, v: u32, b: u32, val: Value) Error!void {
        try e.defs.put(e.a, @as(u64, v) << 32 | b, val);
    }

    fn readVar(e: *Emitter, v: u32, b: u32) Error!Value {
        if (e.defs.get(@as(u64, v) << 32 | b)) |val| return val;
        const blk = &e.blocks.items[b];
        const val = if (!blk.sealed) blk: {
            const phi = try e.newPhi(b, e.var_types.items[v]);
            try e.blocks.items[b].incomplete.append(e.a, .{ .v = v, .phi = phi });
            break :blk Value.inst(phi);
        } else switch (blk.preds.items.len) {
            1 => try e.readVar(v, blk.preds.items[0]),
            // Also the first block's: a phi of no operands there, which `finish` makes `undef`.
            else => blk: {
                const phi = try e.newPhi(b, e.var_types.items[v]);
                // Defined before its operands are read, which breaks cycles through loops.
                try e.writeVar(v, b, Value.inst(phi));
                try e.phiOperands(v, phi, b);
                break :blk Value.inst(phi);
            },
        };
        try e.writeVar(v, b, val);
        return val;
    }

    fn newPhi(e: *Emitter, b: u32, t: llvm.TypeId) Error!u32 {
        try e.body.insts.append(e.a, .{ .op = .{ .phi = &.{} }, .type = t });
        const i: u32 = @intCast(e.body.insts.items.len - 1);
        const list = &e.body.blocks.items[e.blocks.items[b].placed.?].insts;
        // After the block's other phis.
        var at: usize = 0;
        while (at < list.items.len and e.body.insts.items[list.items[at]].op == .phi) at += 1;
        try list.insert(e.a, at, i);
        try e.phi_ops.put(e.a, i, .empty);
        return i;
    }

    fn phiOperands(e: *Emitter, v: u32, phi: u32, b: u32) Error!void {
        for (e.blocks.items[b].preds.items) |p| {
            const val = try e.readVar(v, p);
            try e.phi_ops.getPtr(phi).?.append(e.a, .{ .value = val, .block = p });
        }
    }

    fn seal(e: *Emitter, b: u32) Error!void {
        const blk = &e.blocks.items[b];
        blk.sealed = true;
        // A block never placed has no phis: nothing read in it.
        for (blk.incomplete.items) |inc| try e.phiOperands(inc.v, inc.phi, b);
    }

    /// Replaces trivial phis (whose operands are one value besides the phi itself) by that value until none is left, fills in
    /// the others, and turns block ids into the placed blocks' indices.
    fn finish(e: *Emitter) Error!void {
        var replace: std.AutoHashMapUnmanaged(u32, Value) = .empty;
        var changed = true;
        while (changed) {
            changed = false;
            var it = e.phi_ops.iterator();
            while (it.next()) |entry| {
                const phi = entry.key_ptr.*;
                if (replace.contains(phi)) continue;
                var same: ?Value = null;
                const trivial = for (entry.value_ptr.items) |op| {
                    const v = resolve(&replace, op.value);
                    if (v.eql(Value.inst(phi)) or (same != null and same.?.eql(v))) continue;
                    if (same != null) break false;
                    same = v;
                } else true;
                if (trivial) {
                    try replace.put(e.a, phi, same orelse try e.out.undef(e.a, e.body.insts.items[phi].type));
                    changed = true;
                }
            }
        }
        for (e.body.insts.items, 0..) |*in, i| {
            if (in.op == .phi) {
                const ops = e.phi_ops.get(@intCast(i)).?.items;
                const incoming = try e.a.alloc(llvm.Incoming, ops.len);
                for (ops, incoming) |op, *o| o.* = .{ .value = resolve(&replace, op.value), .block = e.blocks.items[op.block].placed.? };
                in.op = .{ .phi = incoming };
            } else mapOperands(&in.op, &replace, e.blocks.items);
        }
        for (e.body.blocks.items) |*b| {
            var k: usize = 0;
            for (b.insts.items) |i| {
                if (replace.contains(i)) continue;
                b.insts.items[k] = i;
                k += 1;
            }
            b.insts.shrinkRetainingCapacity(k);
        }
        // The allocas open the entry block.
        try e.body.blocks.items[0].insts.insertSlice(e.a, 0, e.allocas.items);
    }

    // ---- variables ----

    /// A new variable of IR type `t`: SSA unless the type holds an array or `shared`; memory leaves are allocas, or group-shared
    /// globals named after `name`.
    fn root(e: *Emitter, t: TypeId, shared: ?[]const u8) Error!*const Root {
        const r = try e.a.create(Root);
        const l = try e.layout(t);
        if (shared == null and !e.hasArray(t)) {
            r.* = .{ .type = t, .kind = .{ .ssa = try e.newVars(l.scalars) } };
            return r;
        }
        const ptrs = try e.a.alloc(Value, l.leaf_count.len);
        for (ptrs, l.leaf_count, l.leaf_scalar, 0..) |*p, n, s, k| {
            const st = try e.mem(s);
            const lt = if (n == 1) st else try e.out.intern(e.a, .{ .array = .{ .len = n, .elem = st } });
            if (shared) |name| {
                const full = if (l.leaf_count.len == 1) name else try std.fmt.allocPrint(e.a, "{s}.{d}", .{ name, k });
                // A scalar's alignment is its size.
                const size = llvm.alignOf(&e.out, st);
                try e.out.globals.append(e.a, .{ .name = full, .type = lt, .ptr_type = try e.ptrTo(lt, 3), .space = 3, .alignment = size });
                p.* = .{ .kind = .global, .index = @intCast(e.out.globals.items.len - 1) };
                e.shared_bytes += size * n;
            } else {
                try e.body.insts.append(e.a, .{ .op = .{ .alloca = .{ .elem = lt, .count = try e.i32c(1) } }, .type = try e.ptrTo(lt, 0) });
                const i: u32 = @intCast(e.body.insts.items.len - 1);
                try e.allocas.append(e.a, i);
                p.* = Value.inst(i);
            }
        }
        r.* = .{ .type = t, .kind = .{ .memory = ptrs } };
        return r;
    }

    /// The first flat position of member `k` of struct `t`.
    fn memberOffset(e: *Emitter, t: TypeId, k: u32) Error!u32 {
        var off: u32 = 0;
        for (e.pool.structInfo(t).members[0..k]) |mb| off += try e.count(mb.type);
        return off;
    }

    /// The first flat position in `t` of the part a constant step reaches (`reached` is its type).
    fn partOffset(e: *Emitter, t: TypeId, k: u32, reached: TypeId) Error!u32 {
        if (e.pool.get(t) == .@"struct") return e.memberOffset(t, k);
        return k * try e.count(reached);
    }

    /// The elements of an array, the columns of a matrix, the components of a vector.
    fn elemCount(e: *Emitter, t: TypeId) u32 {
        return switch (e.pool.get(t)) {
            .array => |r| r.count.?,
            .vec => |v| v.n,
            else => |mt| mt.mat.cols,
        };
    }

    /// The pointee's scalars, through `p`.
    fn load(e: *Emitter, p: Ptr) Error![]const Value {
        const n = try e.count(p.type);
        const out = try e.a.alloc(Value, n);
        switch (p.root.kind) {
            .ssa => |first| try e.ssaAccess(p, first, out, null),
            .memory => |leaves| for (out, 0..) |*o, k| {
                const at = try e.memAt(p, leaves, @intCast(k));
                const s = (try e.layout(p.type)).scalars[k];
                const raw = try e.add(.{ .load = at }, try e.mem(s));
                o.* = if (s == .bool) try e.cmp(.icmp_ne, raw, try e.i32c(0)) else raw;
            },
            .buffer => |b| if (b.class == .cbv) try e.cbufferLoad(p, b.handle, out) else try e.rawAccess(p, b.handle, out, null),
            .handle => |h| out[0] = h,
            // An element's handle, made here (the front end lets nothing take the whole array): at a dynamic index it may differ
            // between invocations, which the handle says.
            .handles => |h| {
                const at = p.steps[0].index;
                const index = switch (at) {
                    .konst => |k| try e.i32c(h.register + k),
                    .dyn => |d| if (h.register == 0) d else try e.binop(.add, d, try e.i32c(h.register)),
                };
                out[0] = try e.newHandle(h.binding, h.elem, 0, h.range_id, index, try e.boolc(at == .dyn));
            },
        }
        return out;
    }

    /// Writes `vals` through `p`.
    fn store(e: *Emitter, p: Ptr, vals: []const Value) Error!void {
        switch (p.root.kind) {
            .ssa => |first| try e.ssaAccess(p, first, @constCast(vals), vals),
            .memory => |leaves| for (vals, 0..) |v, k| {
                const at = try e.memAt(p, leaves, @intCast(k));
                const s = (try e.layout(p.type)).scalars[k];
                const stored = if (s != .bool) v else if (v.kind == .constant) try e.i32c(@intCast(e.out.constants.items[v.index].value.int)) else try e.cast(.zext, v, e.t_i32);
                _ = try e.add(.{ .store = .{ .ptr = at, .value = stored } }, e.t_void);
            },
            // A storage buffer: WGSL writes through no other pointer to a resource.
            else => try e.rawAccess(p, p.root.kind.buffer.handle, @constCast(vals), vals),
        }
    }

    /// Reads (`write` null, into `out`) or writes the SSA variables `p` names. A dynamic step selects among its candidates: a
    /// read is a chain of selects, a write a select per candidate between the new and the old value.
    fn ssaAccess(e: *Emitter, p: Ptr, first: u32, out: []Value, write: ?[]const Value) Error!void {
        // The first dynamic step, if any, is resolved by trying each index.
        for (p.steps, 0..) |s, i| if (s.index == .dyn) {
            const parent = if (i == 0) p.root.type else p.steps[i - 1].type;
            const n = e.elemCount(parent);
            const fixed = try e.a.dupe(Step, p.steps);
            if (write) |vals| {
                for (0..n) |c| {
                    fixed[i].index = .{ .konst = @intCast(c) };
                    const sub: Ptr = .{ .root = p.root, .type = p.type, .steps = try e.a.dupe(Step, fixed) };
                    const old = try e.a.alloc(Value, vals.len);
                    try e.ssaAccess(sub, first, old, null);
                    const hit = try e.cmp(.icmp_eq, s.index.dyn, try e.i32c(@intCast(c)));
                    const new = try e.a.alloc(Value, vals.len);
                    for (new, vals, old) |*nv, v, o| nv.* = try e.select(hit, v, o);
                    try e.ssaAccess(sub, first, new, new);
                }
            } else {
                const tmp = try e.a.alloc(Value, out.len);
                for (0..n) |c| {
                    const at: u32 = @intCast(n - 1 - c);
                    fixed[i].index = .{ .konst = at };
                    try e.ssaAccess(.{ .root = p.root, .type = p.type, .steps = fixed }, first, tmp, null);
                    if (c == 0) {
                        @memcpy(out, tmp);
                        continue;
                    }
                    const hit = try e.cmp(.icmp_eq, s.index.dyn, try e.i32c(at));
                    for (out, tmp) |*o, v| o.* = try e.select(hit, v, o.*);
                }
            }
            return;
        };
        var t = p.root.type;
        var off: u32 = 0;
        for (p.steps) |s| {
            off += try e.partOffset(t, s.index.konst, s.type);
            t = s.type;
        }
        const b = e.cur.?;
        for (out, 0..) |*o, k| {
            const v = first + off + @as(u32, @intCast(k));
            if (write) |vals| try e.writeVar(v, b, vals[k]) else o.* = try e.readVar(v, b);
        }
    }

    /// A pointer to scalar `k` of `p`'s pointee in memory: its leaf's alloca or global, indexed by the element the steps and `k`
    /// select.
    fn memAt(e: *Emitter, p: Ptr, leaves: []const Value, k: u32) Error!Value {
        // The pointee's first leaf within the root. An element's leaves are its array's (or vector's, or matrix's), so only a
        // member step moves it.
        var t = p.root.type;
        var leaf_base: u32 = 0;
        for (p.steps) |s| {
            if (e.pool.get(t) == .@"struct") leaf_base += (try e.layout(t)).leaf_of[try e.memberOffset(t, s.index.konst)];
            t = s.type;
        }
        const pl = try e.layout(p.type);
        const leaf = leaf_base + pl.leaf_of[k];
        // The element index: each element step times the count of this leaf in the element, then the position within the pointee.
        var konst: u32 = pl.elem_of[k];
        var dyn: ?Value = null;
        t = p.root.type;
        var base: u32 = 0;
        for (p.steps) |s| {
            if (e.pool.get(t) == .@"struct") {
                base += (try e.layout(t)).leaf_of[try e.memberOffset(t, s.index.konst)];
            } else {
                const stride = (try e.layout(s.type)).leaf_count[leaf - base];
                switch (s.index) {
                    .konst => |c| konst += c * stride,
                    .dyn => |d| {
                        const term = if (stride == 1) d else try e.binop(.mul, d, try e.i32c(stride));
                        dyn = if (dyn) |prev| try e.binop(.add, prev, term) else term;
                    },
                }
            }
            t = s.type;
        }
        if ((try e.layout(p.root.type)).leaf_count[leaf] == 1) return leaves[leaf];
        var index = try e.i32c(konst);
        if (dyn) |d| index = if (konst == 0) d else try e.binop(.add, d, index);
        const lt = e.out.types.items[e.out.typeOf(e.body, leaves[leaf])].pointer;
        const elem = e.out.types.items[lt.pointee].array.elem;
        return e.add(.{ .gep = .{ .base = lt.pointee, .ptr = leaves[leaf], .indices = try e.a.dupe(Value, &.{ try e.i32c(0), index }) } }, try e.ptrTo(elem, lt.space));
    }

    // ---- resources ----

    /// The named struct `name` of `elems`.
    fn structType(e: *Emitter, name: []const u8, elems: []const llvm.TypeId) Error!llvm.TypeId {
        return e.out.intern(e.a, .{ .@"struct" = .{ .name = name, .elems = elems } });
    }

    /// `%dx.types.Handle`.
    fn handleType(e: *Emitter) Error!llvm.TypeId {
        return e.structType("dx.types.Handle", &.{try e.ptrTo(e.t_i8, 0)});
    }

    /// The register type of `comp`'s scalars: `float`, or `i32` for both integer types.
    fn compReg(e: *Emitter, comp: signature.CompType) llvm.TypeId {
        return if (comp == .f32) e.t_f32 else e.t_i32;
    }

    /// `%dx.types.ResRet.f32` or `.i32`: four values and a status.
    fn resRet(e: *Emitter, float: bool) Error!llvm.TypeId {
        const t = if (float) e.t_f32 else e.t_i32;
        return e.structType(if (float) "dx.types.ResRet.f32" else "dx.types.ResRet.i32", &.{ t, t, t, t, e.t_i32 });
    }

    /// The `%dx.types.ResRet` of a buffer scalar of `kind`: `.f32`, `.i32` or `.f16`.
    fn resRetOf(e: *Emitter, kind: Kind) Error!llvm.TypeId {
        if (kind != .f16) return e.resRet(kind == .f32);
        const t = try e.tHalf();
        return e.structType("dx.types.ResRet.f16", &.{ t, t, t, t, e.t_i32 });
    }

    /// The HLSL name of an element: `float`, `vector<int, 4>`.
    fn hlslElem(e: *Emitter, t: Texel) Error![]const u8 {
        // A texel is never f16: WGSL has no such texture.
        const scalar = switch (t.comp) {
            .f32 => "float",
            .i32 => "int",
            else => "unsigned int",
        };
        if (t.n == 1) return scalar;
        return std.fmt.allocPrint(e.a, "vector<{s}, {d}>", .{ scalar, t.n });
    }

    /// Records bound variable `g`, or the `immediate` one, as a resource of the entry point; `createHandles` gives it its handle.
    /// The immediates are a CBV at `b1, space8`, which the backend fills with root constants.
    fn addResource(e: *Emitter, g: ir.GlobalId) Error!void {
        const a = e.a;
        const gl = e.m.globals[g];
        const immediates: ir.Binding = .{ .group = resources.system_space, .binding = resources.immediates_register };
        const at = if (gl.space == .immediate) immediates else gl.binding.?;
        const r = try a.create(Root);
        var res: Res = .{ .binding = undefined, .name = gl.name, .symbol = undefined, .slot = undefined };
        switch (gl.space) {
            .uniform, .immediate => {
                // A CBV is read in rows of 16 bytes, so its size is the variable's rounded up to a row.
                res.size = @intCast(types.roundUp(16, e.pool.sizeOf(gl.type)));
                res.binding = .{ .class = .cbv, .kind = .cbuffer, .space = at.group, .register = at.binding };
                const rows = try e.out.intern(a, .{ .array = .{ .len = res.size / 16, .elem = try e.out.intern(a, .{ .vector = .{ .len = 4, .elem = e.t_i32 } }) } });
                res.symbol = try e.structType(try std.fmt.allocPrint(a, "cbuffer.{s}", .{gl.name}), &.{rows});
                r.* = .{ .type = gl.type, .kind = .{ .buffer = .{ .handle = undefined, .class = .cbv } } };
                res.slot = &r.kind.buffer.handle;
            },
            .storage => {
                const class: resources.Class = if (gl.access == .read) .srv else .uav;
                res.binding = .{ .class = class, .kind = .raw_buffer, .space = at.group, .register = at.binding };
                res.symbol = try e.structType(if (class == .srv) "struct.ByteAddressBuffer" else "struct.RWByteAddressBuffer", &.{e.t_i32});
                r.* = .{ .type = gl.type, .kind = .{ .buffer = .{ .handle = undefined, .class = class } } };
                res.slot = &r.kind.buffer.handle;
                e.raw_buffers = true;
            },
            // The handle space: a sampler or a texture, or a binding array of them.
            else => {
                r.* = .{ .type = gl.type, .kind = .{ .handle = undefined } };
                res.slot = &r.kind.handle;
                const one = switch (e.pool.get(gl.type)) {
                    .binding_array => |b| b.elem,
                    else => gl.type,
                };
                switch (e.pool.get(one)) {
                    .sampler => {
                        res.binding = .{ .class = .sampler, .kind = .sampler, .space = at.group, .register = at.binding };
                        res.symbol = try e.structType("struct.SamplerState", &.{e.t_i32});
                    },
                    .texture_sampled => |sampled| {
                        const t: Texel = .{ .comp = compOf(sampled), .n = 4 };
                        res.binding = .{ .class = .srv, .kind = .texture2d, .space = at.group, .register = at.binding };
                        res.elem = t;
                        const name = try std.fmt.allocPrint(a, "class.Texture2D<{s} >", .{try e.hlslElem(t)});
                        res.symbol = try e.structType(name, &.{try e.out.intern(a, .{ .vector = .{ .len = 4, .elem = e.compReg(t.comp) } })});
                    },
                    // A storage texture: a typed UAV, or an SRV when it is read-only (as Dawn's D3D12 backend has it), so that it
                    // shares a shader-resource state with the texture's sampled bindings.
                    else => |st| {
                        const t = texelOf(st.texture_storage.format);
                        const srv = st.texture_storage.access == .read;
                        res.binding = .{ .class = if (srv) .srv else .uav, .kind = .texture2d, .space = at.group, .register = at.binding };
                        res.elem = t;
                        const elem = try e.hlslElem(t);
                        const name = try std.fmt.allocPrint(a, "class.{s}Texture2D<{s}{s}>", .{ if (srv) "" else "RW", elem, if (t.n == 1) "" else " " });
                        const member = if (t.n == 1) e.compReg(t.comp) else try e.out.intern(a, .{ .vector = .{ .len = t.n, .elem = e.compReg(t.comp) } });
                        res.symbol = try e.structType(name, &.{member});
                    },
                }
                if (e.pool.get(gl.type) == .binding_array) {
                    const n = e.pool.get(gl.type).binding_array.count;
                    const h = try a.create(Handles);
                    h.* = .{ .class = res.binding.class, .register = res.binding.register, .binding = res.binding, .elem = res.elem };
                    r.kind = .{ .handles = h };
                    res.slot = null;
                    res.handles = h;
                    res.binding.count = n;
                    h.binding.count = n;
                    res.symbol = try e.out.intern(a, .{ .array = .{ .len = n, .elem = res.symbol } });
                }
            },
        }
        e.globals[g] = r;
        try e.res.append(a, res);
    }

    /// Sorts the resources into `PSV0`'s order (by class, then space and register) and creates each one's handle in the entry
    /// block, where it dominates every use.
    fn createHandles(e: *Emitter) Error!void {
        const rank = struct {
            fn lessThan(_: void, x: Res, y: Res) bool {
                const cx = std.mem.indexOfScalar(resources.Class, &resources.psv_order, x.binding.class).?;
                const cy = std.mem.indexOfScalar(resources.Class, &resources.psv_order, y.binding.class).?;
                if (cx != cy) return cx < cy;
                if (x.binding.space != y.binding.space) return x.binding.space < y.binding.space;
                return x.binding.register < y.binding.register;
            }
        };
        if (e.res.items.len == 0) return;
        std.mem.sort(Res, e.res.items, {}, rank.lessThan);
        // Declared first, as every module has always had it.
        if (!e.int64_atomics) _ = try e.dxop("dx.op.createHandle", try e.handleType(), &.{ e.t_i32, e.t_i8, e.t_i32, e.t_i32, e.t_bool }, .readonly);
        for (e.res.items, 0..) |r, i| {
            if (r.handles) |h| {
                h.range_id = e.rangeId(i);
                continue;
            }
            r.slot.?.* = try e.newHandle(r.binding, r.elem, r.size, e.rangeId(i), try e.i32c(r.binding.register), try e.boolc(false));
        }
    }

    /// A handle to the resource `binding` (a texture's element `elem`, a CBV's `size`): `CreateHandle` of its class and range
    /// `range_id` at `index` (a register), and from shader model 6.6 on `CreateHandleFromBinding` of its register range and
    /// `AnnotateHandle` with its properties.
    fn newHandle(e: *Emitter, binding: resources.Binding, elem: ?Texel, size: u32, range_id: u32, index: Value, non_uniform: Value) Error!Value {
        const handle = try e.handleType();
        if (!e.int64_atomics) {
            const f = try e.dxop("dx.op.createHandle", handle, &.{ e.t_i32, e.t_i8, e.t_i32, e.t_i32, e.t_bool }, .readonly);
            return e.call(f, 57, &.{ try e.out.constInt(e.a, e.t_i8, @backingInt(binding.class)), try e.i32c(range_id), index, non_uniform });
        }
        const bind_t = try e.structType("dx.types.ResBind", &.{ e.t_i32, e.t_i32, e.t_i32, e.t_i8 });
        const lower = try e.i32c(binding.register);
        const upper = try e.i32c(binding.register + binding.count - 1);
        const bind = try e.out.constAggregate(e.a, bind_t, &.{ lower.index, upper.index, (try e.i32c(binding.space)).index, (try e.out.constInt(e.a, e.t_i8, @backingInt(binding.class))).index });
        const f = try e.dxop("dx.op.createHandleFromBinding", handle, &.{ e.t_i32, bind_t, e.t_i32, e.t_bool }, .readnone);
        const bound = try e.call(f, 217, &.{ bind, index, non_uniform });
        // The properties: the kind and whether it is a UAV, then a texture's component type and count or a CBV's size.
        const props_t = try e.structType("dx.types.ResourceProperties", &.{ e.t_i32, e.t_i32 });
        const first: u32 = @as(u32, @backingInt(binding.kind)) | (if (binding.class == .uav) @as(u32, 0x1000) else 0);
        const second: u32 = switch (binding.kind) {
            .cbuffer => size,
            .texture2d => if (elem) |t| @as(u32, @backingInt(t.comp)) | (@as(u32, t.n) << 8) else 0,
            else => 0,
        };
        const props = try e.out.constAggregate(e.a, props_t, &.{ (try e.i32c(first)).index, (try e.i32c(second)).index });
        const annotate = try e.dxop("dx.op.annotateHandle", handle, &.{ e.t_i32, handle, props_t }, .readnone);
        return e.call(annotate, 216, &.{ bound, props });
    }

    /// The range id of sorted resource `i`: its position among its class's.
    fn rangeId(e: *const Emitter, i: usize) u32 {
        var n: u32 = 0;
        for (e.res.items[0..i]) |r| n += @intFromBool(r.binding.class == e.res.items[i].binding.class);
        return n;
    }

    /// System constant `c` (`System`), from row 0 of `b0, space8`.
    fn systemConstant(e: *Emitter, c: u32) Error!Value {
        if (e.system_row == null) e.system_row = try e.cbufferRow(e.system_handle, try e.i32c(0), .i32);
        return e.extract(e.system_row.?, c);
    }

    /// Member `index` of struct value `agg`.
    fn extract(e: *Emitter, agg: Value, index: u32) Error!Value {
        const t = e.out.types.items[e.out.typeOf(e.body, agg)].@"struct".elems[index];
        return e.add(.{ .extractvalue = .{ .agg = agg, .index = index } }, t);
    }

    /// The first `n` members of struct value `agg`.
    fn extractN(e: *Emitter, agg: Value, n: u32) Error![]Value {
        const out = try e.a.alloc(Value, n);
        for (out, 0..) |*o, k| o.* = try e.extract(agg, @intCast(k));
        return out;
    }

    /// `cbufferLoadLegacy`: row `row` of CBV `handle` as `%dx.types.CBufRet.f32` or `.i32` (four values), or `.f16.8` (eight).
    fn cbufferRow(e: *Emitter, handle: Value, row: Value, kind: Kind) Error!Value {
        const t = try e.kindType(kind);
        const ret = switch (kind) {
            .f32 => try e.structType("dx.types.CBufRet.f32", &.{ t, t, t, t }),
            .i32 => try e.structType("dx.types.CBufRet.i32", &.{ t, t, t, t }),
            .f16 => try e.structType("dx.types.CBufRet.f16.8", &.{ t, t, t, t, t, t, t, t }),
        };
        const f = try e.dxop(switch (kind) {
            .f32 => "dx.op.cbufferLoadLegacy.f32",
            .i32 => "dx.op.cbufferLoadLegacy.i32",
            .f16 => "dx.op.cbufferLoadLegacy.f16",
        }, ret, &.{ e.t_i32, try e.handleType(), e.t_i32 }, .readonly);
        return e.call(f, 59, &.{ handle, row });
    }

    /// The register type of a buffer scalar of `kind`.
    fn kindType(e: *Emitter, kind: Kind) Error!llvm.TypeId {
        return switch (kind) {
            .f32 => e.t_f32,
            .i32 => e.t_i32,
            .f16 => e.tHalf(),
        };
    }

    /// The byte offset `p` reaches in its buffer, from the WGSL layout. With `Options.clamp_buffer_indices`, each dynamic index
    /// is first clamped into what it indexes.
    fn bufferOffset(e: *Emitter, p: Ptr) Error!Offset {
        var o: Offset = .{};
        var t = p.root.type;
        for (p.steps, 0..) |s, i| {
            const stride: u32 = switch (e.pool.get(t)) {
                .@"struct" => {
                    o.konst += e.pool.structInfo(t).members[s.index.konst].offset;
                    t = s.type;
                    continue;
                },
                .array => |r| @intCast(e.pool.stride(r.elem)),
                .mat => |m| e.columnStride(m.rows, m.elem),
                // A vector.
                else => @intCast(e.pool.sizeOf(e.pool.scalarOf(t).?)),
            };
            switch (s.index) {
                .konst => |k| o.konst += k * stride,
                .dyn => |d| {
                    const index = if (e.opts.clamp_buffer_indices) try e.clampIndex(p, i, t, d) else d;
                    const term = try e.binop(.mul, index, try e.i32c(stride));
                    o.dyn = if (o.dyn) |prev| try e.binop(.add, prev, term) else term;
                    o.dyn_align = @min(o.dyn_align, stride & (~stride +% 1));
                },
            }
            t = s.type;
        }
        return o;
    }

    /// Dynamic index `d` of step `i` of `p`, into `t`, clamped to its last element (a runtime-sized array's from `arrayLength`).
    fn clampIndex(e: *Emitter, p: Ptr, i: usize, t: TypeId, d: Value) Error!Value {
        const last = switch (e.pool.get(t)) {
            .array => |r| if (r.count) |n| try e.i32c(n - 1) else try e.binop(.sub, try e.arrayLength(.{ .root = p.root, .type = t, .steps = p.steps[0..i] }), try e.i32c(1)),
            else => try e.i32c(e.elemCount(t) - 1),
        };
        return e.binaryOp(40, d, last);
    }

    /// The bytes between a matrix's columns of `rows` `elem`s: AlignOf(vecR<elem>).
    fn columnStride(e: *Emitter, rows: u8, elem: TypeId) u32 {
        return (if (rows == 2) @as(u32, 2) else 4) * @as(u32, @intCast(e.pool.sizeOf(elem)));
    }

    /// What a run of scalars is read and written as: the 32-bit words of memory, a 64-bit scalar being two of them (low first).
    const Words = struct { kinds: []const Kind, at: []const u32, wide: bool };

    fn isWide(s: TypeId) bool {
        return s == .i64 or s == .u64;
    }

    /// `scalars`, at the byte offsets `offs`, as words.
    fn wordsOf(e: *Emitter, scalars: []const TypeId, offs: []const u32) Error!Words {
        var n: usize = 0;
        for (scalars) |s| n += if (isWide(s)) 2 else 1;
        const kinds = try e.a.alloc(Kind, n);
        const at = try e.a.alloc(u32, n);
        var k: usize = 0;
        for (scalars, offs) |s, off| {
            kinds[k] = .of(s);
            at[k] = off;
            k += 1;
            if (isWide(s)) {
                kinds[k] = .i32;
                at[k] = off + 4;
                k += 1;
            }
        }
        return .{ .kinds = kinds, .at = at, .wide = n != scalars.len };
    }

    /// The 64-bit scalars of `scalars` from their `words`, low word first: `lo | hi << 32`.
    fn joinWords(e: *Emitter, scalars: []const TypeId, words: []const Value, out: []Value) Error!void {
        const t = try e.tI64();
        var k: usize = 0;
        for (scalars, out) |s, *o| {
            if (!isWide(s)) {
                o.* = words[k];
                k += 1;
                continue;
            }
            const lo = try e.cast(.zext, words[k], t);
            const hi = try e.cast(.zext, words[k + 1], t);
            o.* = try e.binop(.@"or", lo, try e.binop(.shl, hi, try e.out.constInt(e.a, t, 32)));
            k += 2;
        }
    }

    /// The words of `vals`, the values of `scalars`: a 64-bit one is its low and its high word.
    fn splitWords(e: *Emitter, scalars: []const TypeId, vals: []const Value) Error![]const Value {
        var out: std.ArrayList(Value) = .empty;
        for (scalars, vals) |s, v| {
            if (!isWide(s)) {
                try out.append(e.a, v);
                continue;
            }
            const t = try e.tI64();
            try out.append(e.a, try e.cast(.trunc, v, e.t_i32));
            try out.append(e.a, try e.cast(.trunc, try e.binop(.lshr, v, try e.out.constInt(e.a, t, 32)), e.t_i32));
        }
        return out.items;
    }

    /// The byte offset of each of `t`'s scalars (in `layout`'s order) from `base`.
    fn scalarOffsets(e: *Emitter, t: TypeId, base: u32, out: *std.ArrayList(u32)) Error!void {
        switch (e.pool.get(t)) {
            .vec => |v| for (0..v.n) |k| try out.append(e.a, base + @as(u32, @intCast(e.pool.sizeOf(v.elem) * k))),
            .mat => |m| for (0..m.cols) |c| for (0..m.rows) |r| {
                const size: u32 = @intCast(e.pool.sizeOf(m.elem));
                try out.append(e.a, base + @as(u32, @intCast(c)) * e.columnStride(m.rows, m.elem) + size * @as(u32, @intCast(r)));
            },
            .array => |r| for (0..r.count.?) |k| try e.scalarOffsets(r.elem, base + @as(u32, @intCast(k)) * @as(u32, @intCast(e.pool.stride(r.elem))), out),
            .@"struct" => for (e.pool.structInfo(t).members) |mb| try e.scalarOffsets(mb.type, base + mb.offset, out),
            // A scalar.
            else => try out.append(e.a, base),
        }
    }

    /// `o` plus `c` bytes, as an `i32`.
    fn address(e: *Emitter, o: Offset, c: u32) Error!Value {
        const d = o.dyn orelse return e.i32c(o.konst + c);
        if (o.konst + c == 0) return d;
        return e.binop(.add, d, try e.i32c(o.konst + c));
    }

    /// Loads `p`'s pointee from CBV `handle` into `out`: a `cbufferLoadLegacy` per row (and per float, integer or 16-bit float
    /// reading, the last eight halves a row), each scalar taken from its column. A dynamic offset that is not a multiple of a row
    /// selects the column at run time.
    fn cbufferLoad(e: *Emitter, p: Ptr, handle: Value, out: []Value) Error!void {
        const o = try e.bufferOffset(p);
        var offs: std.ArrayList(u32) = .empty;
        try e.scalarOffsets(p.type, 0, &offs);
        const l = try e.layout(p.type);
        const words = try e.wordsOf(l.scalars, offs.items);
        const loaded = if (words.wide) try e.a.alloc(Value, words.kinds.len) else out;
        const Row = struct { row: u32, kind: Kind, ret: Value };
        var rows: std.ArrayList(Row) = .empty;
        // The dynamic offset's rows, when it moves by whole rows.
        const dyn_rows: ?Value = if (o.dyn) |d| (if (o.dyn_align % 16 == 0) try e.binop(.lshr, d, try e.i32c(4)) else null) else null;
        for (loaded, words.at, words.kinds) |*v, off, kind| {
            const size = kind.size();
            if (o.dyn == null or dyn_rows != null) {
                const at = o.konst + off;
                const ret = for (rows.items) |r| {
                    if (r.row == at / 16 and r.kind == kind) break r.ret;
                } else blk: {
                    const row = if (dyn_rows) |dr| (if (at / 16 == 0) dr else try e.binop(.add, dr, try e.i32c(at / 16))) else try e.i32c(at / 16);
                    const ret = try e.cbufferRow(handle, row, kind);
                    try rows.append(e.a, .{ .row = at / 16, .kind = kind, .ret = ret });
                    break :blk ret;
                };
                v.* = try e.extract(ret, at % 16 / size);
                continue;
            }
            const byte = try e.address(o, off);
            const n = 16 / size;
            const cols = try e.extractN(try e.cbufferRow(handle, try e.binop(.lshr, byte, try e.i32c(4)), kind), n);
            const col = try e.binop(.@"and", try e.binop(.lshr, byte, try e.i32c(std.math.log2_int(u32, size))), try e.i32c(n - 1));
            v.* = cols[n - 1];
            var c: u32 = n - 1;
            while (c > 0) {
                c -= 1;
                v.* = try e.select(try e.cmp(.icmp_eq, col, try e.i32c(c)), cols[c], v.*);
            }
        }
        if (words.wide) try e.joinWords(l.scalars, loaded, out);
    }

    /// Reads (`write` null, into `out`) or writes `p`'s pointee in raw buffer `handle`: an operation per run of up to four
    /// adjacent scalars of one `Kind`, `bufferLoad` or `bufferStore` for 32-bit ones, and for 16-bit floats `rawBufferLoad` or
    /// `rawBufferStore` of the 16-bit overload, which writes just the halves its mask names.
    fn rawAccess(e: *Emitter, p: Ptr, handle: Value, out: []Value, write: ?[]const Value) Error!void {
        const o = try e.bufferOffset(p);
        var offs: std.ArrayList(u32) = .empty;
        try e.scalarOffsets(p.type, 0, &offs);
        const l = try e.layout(p.type);
        const t_handle = try e.handleType();
        // A 64-bit scalar is accessed as two words.
        const words = try e.wordsOf(l.scalars, offs.items);
        const loaded = if (words.wide and write == null) try e.a.alloc(Value, words.kinds.len) else out;
        const stored: ?[]const Value = if (write) |w| (if (words.wide) try e.splitWords(l.scalars, w) else w) else null;
        var k: usize = 0;
        while (k < words.kinds.len) {
            const kind: Kind = words.kinds[k];
            const size = kind.size();
            var n: usize = 1;
            while (k + n < words.kinds.len and n < 4 and words.kinds[k + n] == kind and words.at[k + n] == words.at[k] + size * n) n += 1;
            const t = try e.kindType(kind);
            const at = try e.address(o, words.at[k]);
            const undef = try e.out.undef(e.a, e.t_i32);
            // The components a store writes, or a raw load reads.
            const mask: u8 = (@as(u8, 1) << @intCast(n)) - 1;
            if (stored) |vals| {
                var args: [9]Value = .{ handle, at, undef, undefined, undefined, undefined, undefined, try e.out.constInt(e.a, e.t_i8, mask), undefined };
                for (args[3..7], 0..) |*v, j| v.* = if (j < n) vals[k + j] else try e.out.undef(e.a, t);
                if (kind == .f16) {
                    // The raw operation's last argument is the alignment: a half's.
                    args[8] = try e.i32c(2);
                    const f = try e.dxop("dx.op.rawBufferStore.f16", e.t_void, &.{ e.t_i32, t_handle, e.t_i32, e.t_i32, t, t, t, t, e.t_i8, e.t_i32 }, .write);
                    _ = try e.call(f, 140, &args);
                } else {
                    const f = try e.dxop(if (kind == .f32) "dx.op.bufferStore.f32" else "dx.op.bufferStore.i32", e.t_void, &.{ e.t_i32, t_handle, e.t_i32, e.t_i32, t, t, t, t, e.t_i8 }, .write);
                    _ = try e.call(f, 69, args[0..8]);
                }
            } else {
                const ret = if (kind == .f16) blk: {
                    const f = try e.dxop("dx.op.rawBufferLoad.f16", try e.resRetOf(kind), &.{ e.t_i32, t_handle, e.t_i32, e.t_i32, e.t_i8, e.t_i32 }, .readonly);
                    break :blk try e.call(f, 139, &.{ handle, at, undef, try e.out.constInt(e.a, e.t_i8, mask), try e.i32c(2) });
                } else blk: {
                    const f = try e.dxop(if (kind == .f32) "dx.op.bufferLoad.f32" else "dx.op.bufferLoad.i32", try e.resRetOf(kind), &.{ e.t_i32, t_handle, e.t_i32, e.t_i32 }, .readonly);
                    break :blk try e.call(f, 68, &.{ handle, at, undef });
                };
                for (loaded[k..][0..n], 0..) |*v, j| v.* = try e.extract(ret, @intCast(j));
            }
            k += n;
        }
        if (words.wide and write == null) try e.joinWords(l.scalars, loaded, out);
    }

    /// `getDimensions` of `handle` at mip level `level` (undef for a buffer).
    fn getDimensions(e: *Emitter, handle: Value, level: Value) Error!Value {
        const dims = try e.structType("dx.types.Dimensions", &.{ e.t_i32, e.t_i32, e.t_i32, e.t_i32 });
        return e.call(try e.dxop("dx.op.getDimensions", dims, &.{ e.t_i32, try e.handleType(), e.t_i32 }, .readonly), 72, &.{ handle, level });
    }

    /// `arrayLength(p)`: the elements of the runtime-sized array `p` that fit in the view, its byte size less the array's offset
    /// divided by the stride.
    fn arrayLength(e: *Emitter, p: Ptr) Error!Value {
        const o = try e.bufferOffset(p);
        const size = try e.extract(try e.getDimensions(p.root.kind.buffer.handle, try e.out.undef(e.a, e.t_i32)), 0);
        const bytes = if (o.konst == 0) size else try e.binop(.sub, size, try e.i32c(o.konst));
        return e.binop(.udiv, bytes, try e.i32c(@intCast(e.pool.stride(e.pool.get(p.type).array.elem))));
    }

    /// A texture sample: `sample` at the implicit level, `sampleLevel` at an explicit one, with the constant offset if any.
    fn sample(e: *Emitter, frame: *const Frame, s: ir.Sample) Error![]const Value {
        const uv = valsOf(frame, s.coords);
        var offset: [2]Value = .{ try e.i32c(0), try e.i32c(0) };
        if (s.offset) |k| {
            var parts: std.ArrayList(Value) = .empty;
            try e.constant(e.m.constants[k].type, e.m.constants[k].value, &parts);
            offset = parts.items[0..2].*;
        }
        const fu = try e.out.undef(e.a, e.t_f32);
        const last = switch (s.level) {
            .auto => fu,
            .lod => |x| valsOf(frame, x)[0],
        };
        const params = [_]llvm.TypeId{ e.t_i32, try e.handleType(), try e.handleType(), e.t_f32, e.t_f32, e.t_f32, e.t_f32, e.t_i32, e.t_i32, e.t_i32, e.t_f32 };
        const auto = s.level == .auto;
        const f = try e.dxop(if (auto) "dx.op.sample.f32" else "dx.op.sampleLevel.f32", try e.resRet(true), &params, .readonly);
        const ret = try e.call(f, if (auto) 60 else 62, &.{ valsOf(frame, s.texture)[0], valsOf(frame, s.sampler)[0], uv[0], uv[1], fu, fu, offset[0], offset[1], try e.out.undef(e.a, e.t_i32), last });
        return e.extractN(ret, 4);
    }

    /// The texel format of a storage texture, or the sample type of a sampled one.
    fn texelOfType(e: *Emitter, t: TypeId) Texel {
        return switch (e.pool.get(t)) {
            .texture_sampled => |sample_t| .{ .comp = compOf(sample_t), .n = 4 },
            else => |st| texelOf(st.texture_storage.format),
        };
    }

    /// `textureLoad`: a sampled texture's texel at a level, or a storage texture's, whose missing channels read as WGSL says
    /// (0, 0, 1). A read-only storage texture is an SRV, read at level 0 (its view's one mip); a writable one a UAV, which has
    /// no level.
    fn loadTexel(e: *Emitter, frame: *const Frame, texture: InstId, coords: InstId, level: ?InstId) Error![]const Value {
        const ty = frame.func.insts[texture].type.?;
        const t = e.texelOfType(ty);
        const float = t.comp == .f32;
        const xy = valsOf(frame, coords);
        const iu = try e.out.undef(e.a, e.t_i32);
        const uav = switch (e.pool.get(ty)) {
            .texture_storage => |st| st.access != .read,
            else => false,
        };
        const mip = if (level) |x| valsOf(frame, x)[0] else if (uav) iu else try e.i32c(0);
        const f = try e.dxop(if (float) "dx.op.textureLoad.f32" else "dx.op.textureLoad.i32", try e.resRet(float), &.{ e.t_i32, try e.handleType(), e.t_i32, e.t_i32, e.t_i32, e.t_i32, e.t_i32, e.t_i32, e.t_i32 }, .readonly);
        const ret = try e.call(f, 66, &.{ valsOf(frame, texture)[0], mip, xy[0], xy[1], iu, iu, iu, iu });
        const out = try e.a.alloc(Value, 4);
        @memcpy(out[0..t.n], try e.extractN(ret, t.n));
        for (out[t.n..], t.n..) |*o, k| o.* = if (float) try e.f32c(if (k == 3) 1 else 0) else try e.i32c(if (k == 3) 1 else 0);
        // A typed UAV load of more than one channel needs the device's `TypedUAVLoadAdditionalFormats`.
        if (uav and t.n > 1) e.uav_multi_load = true;
        return out;
    }

    /// `textureStore`: all four components, of which the format keeps its channels.
    fn storeTexel(e: *Emitter, frame: *const Frame, texture: InstId, coords: InstId, value_id: InstId) Error!void {
        const float = e.texelOfType(frame.func.insts[texture].type.?).comp == .f32;
        const t = if (float) e.t_f32 else e.t_i32;
        const xy = valsOf(frame, coords);
        const v = valsOf(frame, value_id);
        const f = try e.dxop(if (float) "dx.op.textureStore.f32" else "dx.op.textureStore.i32", e.t_void, &.{ e.t_i32, try e.handleType(), e.t_i32, e.t_i32, e.t_i32, t, t, t, t, e.t_i8 }, .write);
        _ = try e.call(f, 67, &.{ valsOf(frame, texture)[0], xy[0], xy[1], try e.out.undef(e.a, e.t_i32), v[0], v[1], v[2], v[3], try e.out.constInt(e.a, e.t_i8, 0xf) });
    }

    /// `textureDimensions`: width and height at a level (level 0 without one).
    fn dimensions(e: *Emitter, frame: *const Frame, texture: InstId, level: ?InstId) Error![]const Value {
        const mip = if (level) |x| valsOf(frame, x)[0] else try e.i32c(0);
        return e.extractN(try e.getDimensions(valsOf(frame, texture)[0], mip), 2);
    }

    // ---- the entry point ----

    fn entryPoint(e: *Emitter, target: Target) Error![]const u8 {
        const a = e.a;
        e.stage = switch (target) {
            .real => |ep| ep.stage,
            .every => |s| s,
        };
        const main_t = try e.out.intern(a, .{ .function = .{ .ret = e.t_void, .params = &.{} } });
        const name = switch (target) {
            .real => |ep| ep.name,
            .every => "main",
        };
        try e.out.functions.append(a, .{ .name = name, .type = main_t, .ptr_type = try e.ptrTo(main_t, 0), .body = e.body });
        _ = try e.newBlock();
        e.blocks.items[0].sealed = true;
        try e.start(0);

        // The call graph's functions, and the variables they use.
        const reach = try a.alloc(bool, e.m.functions.len);
        @memset(reach, false);
        switch (target) {
            .real => |ep| reach[ep.function] = true,
            .every => {
                @memset(reach, true);
            },
        }
        var fi = e.m.functions.len;
        while (fi > 0) {
            fi -= 1;
            if (!reach[fi]) continue;
            for (e.m.functions[fi].insts) |in| switch (in.op) {
                .call => |c| reach[c.func] = true,
                .global_ptr => |g| if (e.globals[g] == null) {
                    const gl = e.m.globals[g];
                    switch (gl.space) {
                        .private => {
                            const r = try e.root(gl.type, null);
                            e.globals[g] = r;
                            var initial: std.ArrayList(Value) = .empty;
                            try e.constant(gl.type, e.m.constants[gl.init.?].value, &initial);
                            try e.store(.{ .root = r, .type = gl.type, .steps = &.{} }, initial.items);
                        },
                        .workgroup => e.globals[g] = try e.root(gl.type, gl.name),
                        else => try e.addResource(g),
                    }
                },
                else => {},
            };
        }
        if (e.stage != .compute and e.shared_bytes != 0) return error.Unsupported;
        switch (target) {
            .real => |ep| for (ep.inputs) |io| switch (io.kind) {
                .builtin => |b| switch (b) {
                    .vertex_index, .instance_index => e.system = .draw,
                    .num_workgroups => e.system = .dispatch,
                    else => {},
                },
                .location => {},
            },
            .every => {},
        }
        if (e.system != .none) try e.res.append(a, .{
            .binding = .{ .class = .cbv, .kind = .cbuffer, .space = resources.system_space, .register = resources.system_register },
            .name = "wgz.system",
            .symbol = try e.structType("wgz.system", &.{try e.out.intern(a, .{ .array = .{ .len = if (e.system == .draw) 2 else 3, .elem = e.t_i32 } })}),
            .size = if (e.system == .draw) 8 else 12,
            .slot = &e.system_handle,
        });
        try e.createHandles();

        switch (target) {
            .real => |ep| {
                const f = &e.m.functions[ep.function];
                const args = try a.alloc(Rep, f.params.len);
                for (f.params, args, 0..) |p, *arg, pi| {
                    const vals = try a.alloc(Value, try e.count(p.type));
                    for (ep.inputs) |io| if (io.param.? == pi) {
                        const off = if (io.member) |mb| try e.memberOffset(p.type, mb) else 0;
                        try e.input(io, vals[off..][0..try e.count(io.type)]);
                    };
                    arg.* = .{ .vals = vals };
                }
                const result = try e.inline_(ep.function, args);
                for (ep.outputs) |io| {
                    const r = e.m.functions[ep.function].result.?;
                    const off = if (io.member) |mb| try e.memberOffset(r, mb) else 0;
                    try e.output(io, result.?[off..][0..try e.count(io.type)]);
                }
            },
            .every => {
                // The functions no other function calls, each with zero arguments.
                @memset(reach, false);
                for (e.m.functions) |f| for (f.insts) |in| switch (in.op) {
                    .call => |c| reach[c.func] = true,
                    else => {},
                };
                for (e.m.functions, 0..) |f, i| if (!reach[i] and e.cur != null) {
                    const args = try a.alloc(Rep, f.params.len);
                    for (f.params, args) |p, *arg| {
                        switch (e.pool.get(p.type)) {
                            .sampler, .texture_sampled, .texture_storage => return error.Unsupported,
                            else => {},
                        }
                        arg.* = .{ .vals = try e.zeros(p.type) };
                    }
                    _ = try e.inline_(@intCast(i), args);
                };
            },
        }
        if (e.cur != null) _ = try e.add(.{ .ret = null }, e.t_void);
        try e.finish();
        return e.assemble(target, name);
    }

    /// Loads input `io` into `out`.
    fn input(e: *Emitter, io: ir.Io, out: []Value) Error!void {
        switch (io.kind) {
            .builtin => |b| switch (b) {
                .local_invocation_id, .global_invocation_id, .workgroup_id => {
                    const code: u32, const nm = switch (b) {
                        .global_invocation_id => .{ 93, "dx.op.threadId.i32" },
                        .workgroup_id => .{ 94, "dx.op.groupId.i32" },
                        else => .{ 95, "dx.op.threadIdInGroup.i32" },
                    };
                    const f = try e.dxop(nm, e.t_i32, &.{ e.t_i32, e.t_i32 }, .readnone);
                    for (out, 0..) |*o, c| o.* = try e.call(f, code, &.{try e.i32c(@intCast(c))});
                },
                .subgroup_invocation_id => {
                    e.wave_ops = true;
                    out[0] = try e.call(try e.dxop("dx.op.waveGetLaneIndex", e.t_i32, &.{e.t_i32}, .write), 111, &.{});
                },
                .subgroup_size => {
                    e.wave_ops = true;
                    out[0] = try e.call(try e.dxop("dx.op.waveGetLaneCount", e.t_i32, &.{e.t_i32}, .write), 112, &.{});
                },
                .local_invocation_index => out[0] = try e.call(try e.dxop("dx.op.flattenedThreadIdInGroup.i32", e.t_i32, &.{e.t_i32}, .readnone), 96, &.{}),
                .num_workgroups => for (out, 0..) |*o, c| {
                    o.* = try e.systemConstant(@intCast(c));
                },
                .vertex_index, .instance_index => {
                    try e.loadInput(builtinElement(b), out);
                    out[0] = try e.binop(.add, out[0], try e.systemConstant(if (b == .vertex_index) 0 else 1));
                },
                .sample_index => {
                    e.sample_frequency = true;
                    try e.inputs.append(e.a, builtinElement(b));
                    out[0] = try e.call(try e.dxop("dx.op.sampleIndex.i32", e.t_i32, &.{e.t_i32}, .readnone), 90, &.{});
                },
                .sample_mask => out[0] = try e.call(try e.dxop("dx.op.coverage.i32", e.t_i32, &.{e.t_i32}, .readnone), 91, &.{}),
                .front_facing => {
                    try e.loadInput(builtinElement(b), out);
                    out[0] = try e.cmp(.icmp_ne, out[0], try e.i32c(0));
                },
                // position. A pixel shader's `SV_Position.w` is the clip-space w (measured in D3D12 B7); WGSL's is its reciprocal.
                else => {
                    try e.loadInput(builtinElement(b), out);
                    if (e.stage == .fragment) out[3] = try e.binop(.sdiv, try e.f32c(1.0), out[3]);
                },
            },
            .location => |loc| {
                const fragment = e.stage == .fragment;
                const interp: signature.Interp = if (fragment) interpOf(loc.interpolation) else .undefined;
                if (loc.interpolation.sampling == .sample and fragment and loc.interpolation.type != .flat) e.sample_frequency = true;
                const row = if (fragment) try interstage.location(loc.n) else 0;
                // An f16 location is an f32 element, narrowed here, as Tint and naga do: the input layout and the render target
                // then see the 32-bit element they were built for.
                const half = e.pool.scalarOf(io.type).? == .f16;
                const comp: signature.CompType = if (half) .f32 else compOf(e.pool.scalarOf(io.type).?);
                _ = try e.loadInput(.{ .name = "LOC", .index = loc.n, .comp = comp, .interp = interp, .cols = @intCast(out.len), .row = row, .used = @intCast((@as(u16, 1) << @intCast(out.len)) - 1) }, out);
                if (half) for (out) |*o| {
                    o.* = try e.cast(.fptrunc, o.*, try e.tHalf());
                };
            },
        }
    }

    /// Adds input element `el` and loads its components into `out`. A fragment input keeps its inter-stage register; a vertex
    /// input, which the input layout matches by name, takes the next row.
    fn loadInput(e: *Emitter, el: Element, out: []Value) Error!void {
        var elem = el;
        if (e.stage == .vertex) elem.row = signature.vectors(e.inputs.items);
        const id: u32 = @intCast(e.inputs.items.len);
        try e.inputs.append(e.a, elem);
        const kind = kindOf(el.comp);
        const t = try e.kindType(kind);
        const name = switch (kind) {
            .f32 => "dx.op.loadInput.f32",
            .i32 => "dx.op.loadInput.i32",
            .f16 => "dx.op.loadInput.f16",
        };
        const f = try e.dxop(name, t, &.{ e.t_i32, e.t_i32, e.t_i32, e.t_i8, e.t_i32 }, .readnone);
        for (out, 0..) |*o, c| o.* = try e.call(f, 4, &.{ try e.i32c(id), try e.i32c(0), try e.out.constInt(e.a, e.t_i8, c), try e.out.undef(e.a, e.t_i32) });
    }

    /// Stores output `io` from `vals`.
    fn output(e: *Emitter, io: ir.Io, vals: []const Value) Error!void {
        if (io.kind == .builtin and io.kind.builtin == .clip_distances) {
            // `SV_ClipDistance0` holds the first four, `SV_ClipDistance1` the rest, each a row of its own as Tint declares them.
            var k: usize = 0;
            while (k < vals.len) : (k += 4) {
                const part = vals[k..@min(vals.len, k + 4)];
                const index: u32 = @intCast(k / 4);
                const cols: u8 = @intCast(part.len);
                try e.storeOutput(.{ .name = "SV_ClipDistance", .index = index, .kind = .clip_distance, .comp = .f32, .interp = .linear, .cols = cols, .row = interstage.clip_distances + index, .used = @intCast((@as(u16, 1) << @intCast(cols)) - 1) }, part);
            }
            return;
        }
        // An f16 location is written as an f32 element, widened here (see `input`).
        const half = io.kind == .location and e.pool.scalarOf(io.type).? == .f16;
        const comp: signature.CompType = if (half) .f32 else compOf(e.pool.scalarOf(io.type).?);
        const cols: u8 = @intCast(vals.len);
        const used: u8 = @intCast((@as(u16, 1) << @intCast(cols)) - 1);
        const el: Element = switch (io.kind) {
            .builtin => |b| builtinElement(b),
            // A second blend source is `SV_Target1`, which dual-source blending reads beside `SV_Target0`.
            .location => |loc| if (e.stage == .fragment) blk: {
                const n = if (loc.blend_src) |b| b else loc.n;
                break :blk .{ .name = "SV_Target", .index = n, .kind = .target, .comp = comp, .cols = cols, .row = n, .used = used };
            } else .{ .name = "LOC", .index = loc.n, .comp = comp, .interp = interpOf(loc.interpolation), .cols = cols, .row = try interstage.location(loc.n), .used = used },
        };
        if (!half) return e.storeOutput(el, vals);
        const wide = try e.a.alloc(Value, vals.len);
        for (vals, wide) |v, *w| w.* = try e.cast(.fpext, v, e.t_f32);
        return e.storeOutput(el, wide);
    }

    /// Adds output element `el` and stores its components from `vals`.
    fn storeOutput(e: *Emitter, el: Element, vals: []const Value) Error!void {
        const id: u32 = @intCast(e.outputs.items.len);
        try e.outputs.append(e.a, el);
        const kind = kindOf(el.comp);
        const t = try e.kindType(kind);
        const name = switch (kind) {
            .f32 => "dx.op.storeOutput.f32",
            .i32 => "dx.op.storeOutput.i32",
            .f16 => "dx.op.storeOutput.f16",
        };
        const f = try e.dxop(name, e.t_void, &.{ e.t_i32, e.t_i32, e.t_i32, e.t_i8, t }, .write);
        for (vals, 0..) |v, c| _ = try e.call(f, 5, &.{ try e.i32c(id), try e.i32c(0), try e.out.constInt(e.a, e.t_i8, c), v });
    }

    // ---- inlining ----

    /// Inlines function `fi` with `args`; the result's scalars, or null for none.
    fn inline_(e: *Emitter, fi: ir.FuncId, args: []const Rep) Error!?[]const Value {
        const f = &e.m.functions[fi];
        var frame: Frame = .{
            .func = f,
            .vals = try e.a.alloc(Rep, f.insts.len),
            .args = args,
            .locals = try e.a.alloc(*const Root, f.locals.len),
            .ret = if (f.result) |r| try e.newVars((try e.layout(r)).scalars) else null,
            .exit = try e.newBlock(),
        };
        @memset(frame.vals, .none);
        for (f.locals, @constCast(frame.locals)) |l, *r| r.* = try e.root(l.type, null);
        try e.block(&frame, f.body);
        // The body's last `return` falls through when no other one branched to the exit, so the code after the call goes on in
        // the same block.
        if (e.cur == null or e.blocks.items[frame.exit].preds.items.len != 0) {
            if (e.cur != null) try e.br(frame.exit);
            try e.seal(frame.exit);
            try e.start(frame.exit);
        }
        const r = f.result orelse return null;
        const out = try e.a.alloc(Value, try e.count(r));
        const l = try e.layout(r);
        for (out, l.scalars, 0..) |*o, s, k| o.* = if (e.cur) |b| try e.readVar(frame.ret.? + @as(u32, @intCast(k)), b) else try e.out.undef(e.a, try e.reg(s));
        return out;
    }

    fn block(e: *Emitter, frame: *Frame, b: ir.Block) Error!void {
        for (b) |id| {
            if (e.cur == null) return;
            try e.inst(frame, id);
        }
    }

    fn valsOf(frame: *const Frame, id: InstId) []const Value {
        return frame.vals[id].vals;
    }

    fn inst(e: *Emitter, frame: *Frame, id: InstId) Error!void {
        const in = frame.func.insts[id];
        const r: Rep = switch (in.op) {
            .constant => |c| blk: {
                var out: std.ArrayList(Value) = .empty;
                try e.constant(in.type.?, e.m.constants[c].value, &out);
                break :blk .{ .vals = out.items };
            },
            .param => |n| frame.args[n],
            .global_ptr => |g| .{ .ptr = .{ .root = e.globals[g].?, .type = e.m.globals[g].type, .steps = &.{} } },
            .local_ptr => |l| .{ .ptr = .{ .root = frame.locals[l], .type = frame.func.locals[l].type, .steps = &.{} } },
            .load => |p| .{ .vals = try e.load(frame.vals[p].ptr) },
            .store => |s| blk: {
                try e.store(frame.vals[s.ptr].ptr, valsOf(frame, s.value));
                break :blk .none;
            },
            .access => |x| switch (frame.vals[x.base]) {
                .ptr => |p| .{ .ptr = try e.step(p, .{ .index = .{ .dyn = valsOf(frame, x.index)[0] }, .type = e.pool.get(in.type.?).ptr.store }) },
                else => .{ .vals = try e.dynExtract(frame.func.insts[x.base].type.?, valsOf(frame, x.base), valsOf(frame, x.index)[0]) },
            },
            .access_const => |x| switch (frame.vals[x.base]) {
                .ptr => |p| .{ .ptr = try e.step(p, .{ .index = .{ .konst = x.index }, .type = e.pool.get(in.type.?).ptr.store }) },
                else => blk: {
                    const off = try e.partOffset(frame.func.insts[x.base].type.?, x.index, in.type.?);
                    break :blk .{ .vals = valsOf(frame, x.base)[off..][0..try e.count(in.type.?)] };
                },
            },
            .swizzle => |s| blk: {
                const out = try e.a.alloc(Value, s.n);
                for (out, s.comps[0..s.n]) |*o, c| o.* = valsOf(frame, s.base)[c];
                break :blk .{ .vals = out };
            },
            .splat => |x| blk: {
                const out = try e.a.alloc(Value, try e.count(in.type.?));
                @memset(out, valsOf(frame, x)[0]);
                break :blk .{ .vals = out };
            },
            .compose => |parts| blk: {
                var out: std.ArrayList(Value) = .empty;
                for (parts) |p| try out.appendSlice(e.a, valsOf(frame, p));
                break :blk .{ .vals = out.items };
            },
            .convert => |x| .{ .vals = try e.convert(frame.func.insts[x].type.?, in.type.?, valsOf(frame, x)) },
            .unary => |u| .{ .vals = try e.unary(u.op, in.type.?, valsOf(frame, u.arg)) },
            .binary => |b| .{ .vals = try e.binary(b.op, frame.func.insts[b.lhs].type.?, frame.func.insts[b.rhs].type.?, valsOf(frame, b.lhs), valsOf(frame, b.rhs)) },
            .select => |s| blk: {
                const t = valsOf(frame, s.if_true);
                const out = try e.a.alloc(Value, t.len);
                const c = valsOf(frame, s.cond);
                for (out, t, valsOf(frame, s.if_false), 0..) |*o, x, y, k| o.* = try e.select(c[if (c.len == 1) 0 else k], x, y);
                break :blk .{ .vals = out };
            },
            .builtin => |b| if (b.fn_ == .arrayLength)
                .{ .vals = try e.a.dupe(Value, &.{try e.arrayLength(frame.vals[b.args[0]].ptr)}) }
            else
                .{ .vals = try e.builtin(b.fn_, frame.func.insts[b.args[0]].type.?, frame, b.args) },
            .call => |c| blk: {
                const args = try e.a.alloc(Rep, c.args.len);
                for (c.args, args) |x, *o| o.* = frame.vals[x];
                const result = try e.inline_(c.func, args);
                break :blk if (result) |v| .{ .vals = v } else .none;
            },
            .if_ => |x| blk: {
                try e.ifElse(frame, valsOf(frame, x.cond)[0], x.then, x.else_);
                break :blk .none;
            },
            .loop => |l| blk: {
                try e.loop(frame, l.body, l.continuing);
                break :blk .none;
            },
            .break_ => blk: {
                try e.br(frame.loops.getLast().merge);
                break :blk .none;
            },
            .continue_ => blk: {
                try e.br(frame.loops.getLast().cont);
                break :blk .none;
            },
            .return_ => |v| blk: {
                if (v) |x| for (valsOf(frame, x), 0..) |val, k| try e.writeVar(frame.ret.? + @as(u32, @intCast(k)), e.cur.?, val);
                // The last instruction of the body leaves `inline_` to branch, or not.
                if (id != frame.func.body[frame.func.body.len - 1]) try e.br(frame.exit);
                break :blk .none;
            },
            .discard => blk: {
                _ = try e.call(try e.dxop("dx.op.discard", e.t_void, &.{ e.t_i32, e.t_bool }, .write), 82, &.{try e.boolc(true)});
                break :blk .none;
            },
            .barrier => |b| blk: {
                // SyncThreadGroup (1) with a group-shared memory fence (8), GroupMemoryBarrierWithGroupSync, for workgroup memory;
                // with a global UAV fence (2), DeviceMemoryBarrierWithGroupSync, for storage buffers and textures, as Tint and naga do.
                const flags: u32 = if (b == .workgroup) 1 | 8 else 1 | 2;
                _ = try e.call(try e.dxop("dx.op.barrier", e.t_void, &.{ e.t_i32, e.t_i32 }, .barrier), 80, &.{try e.i32c(flags)});
                break :blk .none;
            },
            .subgroup => |g| .{ .vals = try e.subgroup(g.op, in.type.?, frame, g.args) },
            .atomic => |a| blk: {
                const old = try e.atomic(frame, a.op, frame.vals[a.ptr].ptr, a.args);
                break :blk if (old) |v| .{ .vals = try e.a.dupe(Value, &.{v}) } else .none;
            },
            .sample => |x| .{ .vals = try e.sample(frame, x) },
            .load_texel => |x| .{ .vals = try e.loadTexel(frame, x.texture, x.coords, x.level) },
            .store_texel => |x| blk: {
                try e.storeTexel(frame, x.texture, x.coords, x.value);
                break :blk .none;
            },
            .dimensions => |x| .{ .vals = try e.dimensions(frame, x.texture, x.level) },
        };
        frame.vals[id] = r;
    }

    fn step(e: *Emitter, p: Ptr, s: Step) Error!Ptr {
        return .{ .root = p.root, .type = s.type, .steps = try std.mem.concat(e.a, Step, &.{ p.steps, &.{s} }) };
    }

    /// Element `index` of value `base` of type `t`: a chain of selects over the elements.
    fn dynExtract(e: *Emitter, t: TypeId, base: []const Value, index: Value) Error![]const Value {
        const n = e.elemCount(t);
        const size = @divExact(@as(u32, @intCast(base.len)), n);
        const out = try e.a.dupe(Value, base[(n - 1) * size ..][0..size]);
        var c = n - 1;
        while (c > 0) {
            c -= 1;
            const hit = try e.cmp(.icmp_eq, index, try e.i32c(c));
            for (out, base[c * size ..][0..size]) |*o, v| o.* = try e.select(hit, v, o.*);
        }
        return out;
    }

    fn ifElse(e: *Emitter, frame: *Frame, cond: Value, then: ir.Block, other: ir.Block) Error!void {
        const t = try e.newBlock();
        const merge = try e.newBlock();
        const f = if (other.len == 0) merge else try e.newBlock();
        try e.condBr(cond, t, f);
        try e.seal(t);
        try e.start(t);
        try e.block(frame, then);
        if (e.cur != null) try e.br(merge);
        if (other.len != 0) {
            try e.seal(f);
            try e.start(f);
            try e.block(frame, other);
            if (e.cur != null) try e.br(merge);
        }
        try e.seal(merge);
        try e.start(merge);
    }

    fn loop(e: *Emitter, frame: *Frame, body: ir.Block, continuing: ir.Block) Error!void {
        const header = try e.newBlock();
        const cont = try e.newBlock();
        const merge = try e.newBlock();
        try e.br(header);
        try e.start(header);
        try frame.loops.append(e.a, .{ .cont = cont, .merge = merge });
        try e.block(frame, body);
        if (e.cur != null) try e.br(cont);
        _ = frame.loops.pop();
        try e.seal(cont);
        try e.start(cont);
        try e.block(frame, continuing);
        if (e.cur != null) try e.br(header);
        try e.seal(header);
        try e.seal(merge);
        try e.start(merge);
    }

    // ---- operators ----

    fn convert(e: *Emitter, from_t: TypeId, to_t: TypeId, xs: []const Value) Error![]const Value {
        const from = e.pool.scalarOf(from_t).?;
        const to = e.pool.scalarOf(to_t).?;
        const out = try e.a.alloc(Value, xs.len);
        const signed_from = from == .i32 or from == .i64;
        for (out, xs) |*o, x| o.* = switch (to) {
            .f32 => switch (from) {
                .i32, .i64 => try e.cast(.sitofp, x, e.t_f32),
                .u32, .u64 => try e.cast(.uitofp, x, e.t_f32),
                .f16 => try e.cast(.fpext, x, e.t_f32),
                else => try e.select(x, try e.f32c(1), try e.f32c(0)),
            },
            .f16 => switch (from) {
                .i32, .i64 => try e.cast(.sitofp, x, try e.tHalf()),
                .u32, .u64 => try e.cast(.uitofp, x, try e.tHalf()),
                .f32 => try e.cast(.fptrunc, x, try e.tHalf()),
                else => try e.select(x, try e.f16c(1), try e.f16c(0)),
            },
            .bool => if (e.pool.isFloat(from)) try e.cmp(.fcmp_une, x, try e.floatLike(x, 0)) else try e.cmp(.icmp_ne, x, try e.intLike(x, 0)),
            // i64 or u64: widened from the 32-bit integers by sign for an `i32` and by zeros for the rest, the same bits from the
            // other 64-bit type.
            .i64, .u64 => switch (from) {
                .f32 => try e.cast(if (to == .i64) .fptosi else .fptoui, x, try e.tI64()),
                .bool => try e.cast(.zext, x, try e.tI64()),
                .i32 => try e.cast(.sext, x, try e.tI64()),
                .u32 => try e.cast(.zext, x, try e.tI64()),
                else => x,
            },
            // i32 or u32, from anything but f16, which lowering converts to f32 first.
            else => switch (from) {
                .f32 => try e.cast(if (to == .i32) .fptosi else .fptoui, x, e.t_i32),
                .bool => try e.cast(.zext, x, e.t_i32),
                .i64, .u64 => try e.cast(.trunc, x, e.t_i32),
                // The other integer type: the same bits.
                else => x,
            },
        };
        _ = signed_from;
        return out;
    }

    fn unary(e: *Emitter, op: ir.UnaryOp, t: TypeId, xs: []const Value) Error![]const Value {
        const s = e.pool.scalarOf(t).?;
        const out = try e.a.alloc(Value, xs.len);
        for (out, xs) |*o, x| o.* = switch (op) {
            .neg => if (e.pool.isFloat(s)) try e.binop(.sub, try e.floatLike(x, -0.0), x) else try e.binop(.sub, try e.intLike(x, 0), x),
            .not => try e.binop(.xor, x, try e.boolc(true)),
            .complement => try e.binop(.xor, x, try e.intLike(x, std.math.maxInt(u64))),
        };
        return out;
    }

    fn binary(e: *Emitter, op: ir.BinaryOp, lt: TypeId, rt: TypeId, xs: []const Value, ys: []const Value) Error![]const Value {
        const lk = e.pool.get(lt);
        const rk = e.pool.get(rt);
        if (op == .mul and (lk == .mat or rk == .mat)) return e.matMul(lt, rt, xs, ys);
        const s = (e.pool.scalarOf(lt) orelse lk.mat.elem);
        const n = @max(xs.len, ys.len);
        const out = try e.a.alloc(Value, n);
        for (out, 0..) |*o, k| {
            const x = xs[if (xs.len == 1) 0 else k];
            const y = ys[if (ys.len == 1) 0 else k];
            o.* = try e.scalarBinary(op, s, x, y);
        }
        return out;
    }

    /// The `u32` shift amount `y` as the type of the shifted scalar `s`: widened for a 64-bit one.
    fn shiftAmount(e: *Emitter, s: TypeId, y: Value) Error!Value {
        if (s != .i64 and s != .u64) return y;
        return e.cast(.zext, y, try e.tI64());
    }

    fn scalarBinary(e: *Emitter, op: ir.BinaryOp, s: TypeId, x: Value, y: Value) Error!Value {
        const signed = s == .i32 or s == .i64;
        if (e.pool.isFloat(s)) {
            // The float writes of the binary operators share their integer codes; bitwise operators and shifts take no floats.
            const code: ?llvm.BinOp = switch (op) {
                .add => .add,
                .sub => .sub,
                .mul => .mul,
                .div => .sdiv,
                .rem => .srem,
                else => null,
            };
            if (code) |c| return e.binop(c, x, y);
            return e.cmp(switch (op) {
                .eq => .fcmp_oeq,
                .ne => .fcmp_une,
                .lt => .fcmp_olt,
                .le => .fcmp_ole,
                .gt => .fcmp_ogt,
                else => .fcmp_oge,
            }, x, y);
        }
        return switch (op) {
            .add => e.binop(.add, x, y),
            .sub => e.binop(.sub, x, y),
            .mul => e.binop(.mul, x, y),
            .div => e.binop(if (signed) .sdiv else .udiv, x, y),
            .rem => e.binop(if (signed) .srem else .urem, x, y),
            .bit_and => e.binop(.@"and", x, y),
            .bit_or => e.binop(.@"or", x, y),
            .bit_xor => e.binop(.xor, x, y),
            // A shift amount is a `u32`; LLVM wants the shifted type's width.
            .shl => e.binop(.shl, x, try e.shiftAmount(s, y)),
            .shr => e.binop(if (signed) .ashr else .lshr, x, try e.shiftAmount(s, y)),
            .eq => e.cmp(.icmp_eq, x, y),
            .ne => e.cmp(.icmp_ne, x, y),
            .lt => e.cmp(if (signed) .icmp_slt else .icmp_ult, x, y),
            .le => e.cmp(if (signed) .icmp_sle else .icmp_ule, x, y),
            .gt => e.cmp(if (signed) .icmp_sgt else .icmp_ugt, x, y),
            .ge => e.cmp(if (signed) .icmp_sge else .icmp_uge, x, y),
        };
    }

    /// `x * y` summed over the pairs `(xs[i], ys[i])`.
    fn sumOfProducts(e: *Emitter, xs: []const Value, ys: []const Value) Error!Value {
        var acc = try e.binop(.mul, xs[0], ys[0]);
        for (xs[1..], ys[1..]) |x, y| acc = try e.binop(.add, acc, try e.binop(.mul, x, y));
        return acc;
    }

    /// The matrix products, on column-major scalars.
    fn matMul(e: *Emitter, lt: TypeId, rt: TypeId, xs: []const Value, ys: []const Value) Error![]const Value {
        const lk = e.pool.get(lt);
        const rk = e.pool.get(rt);
        var col: std.ArrayList(Value) = .empty;
        var row: std.ArrayList(Value) = .empty;
        if (lk == .mat and rk == .mat) {
            // (K x R) * (C x K) is C x R: out[c][r] = sum over k of a[k][r] * b[c][k].
            const r_n = lk.mat.rows;
            const k_n = lk.mat.cols;
            const c_n = rk.mat.cols;
            const out = try e.a.alloc(Value, @as(usize, c_n) * r_n);
            for (0..c_n) |c| for (0..r_n) |r| {
                row.clearRetainingCapacity();
                for (0..k_n) |k| try row.append(e.a, xs[k * r_n + r]);
                out[c * r_n + r] = try e.sumOfProducts(row.items, ys[c * k_n ..][0..k_n]);
            };
            return out;
        }
        if (lk == .mat and rk == .vec) {
            // out[r] = sum over c of m[c][r] * v[c].
            const r_n = lk.mat.rows;
            const out = try e.a.alloc(Value, r_n);
            for (0..r_n) |r| {
                col.clearRetainingCapacity();
                for (0..lk.mat.cols) |c| try col.append(e.a, xs[c * r_n + r]);
                out[r] = try e.sumOfProducts(col.items, ys);
            }
            return out;
        }
        if (rk == .mat and lk == .vec) {
            // out[c] = the dot product of v and column c.
            const r_n = rk.mat.rows;
            const out = try e.a.alloc(Value, rk.mat.cols);
            for (out, 0..) |*o, c| o.* = try e.sumOfProducts(xs, ys[c * r_n ..][0..r_n]);
            return out;
        }
        // A matrix and a scalar, either way round.
        const m = if (lk == .mat) xs else ys;
        const s = if (lk == .mat) ys[0] else xs[0];
        const out = try e.a.alloc(Value, m.len);
        for (out, m) |*o, x| o.* = try e.binop(.mul, x, s);
        return out;
    }

    // ---- built-in functions ----

    /// An atomic operation on the atomic `p` points at, the old value (null for a store). In group-shared memory it is `atomicrmw`
    /// and `cmpxchg`, as DXC writes `InterlockedAdd` on a group-shared variable; in a storage buffer `atomicBinOp` (78) and
    /// `atomicCompareExchange` (79) on its handle at the byte offset. A load is an `or` of zero and a store an exchange, as HLSL
    /// (and Tint) have them.
    fn atomic(e: *Emitter, frame: *const Frame, op: ir.AtomicOp, p: Ptr, args: []const InstId) Error!?Value {
        const elem = e.pool.get(p.type).atomic;
        const unsigned = elem == .u32 or elem == .u64;
        const wide = elem == .i64 or elem == .u64;
        const t = if (wide) try e.tI64() else e.t_i32;
        const width: []const u8 = if (wide) "i64" else "i32";
        const zero = try e.out.constInt(e.a, t, 0);
        const first: ?Value = if (args.len > 0) valsOf(frame, args[0])[0] else null;
        switch (p.root.kind) {
            .memory => |leaves| {
                if (wide) e.int64_shared_atomics = true;
                const at = try e.memAt(p, leaves, 0);
                if (op == .compare_exchange) {
                    const pair = try e.structType(if (wide) llvm.cmpxchg_struct_name_i64 else llvm.cmpxchg_struct_name, &.{ t, e.t_bool });
                    const swapped = try e.add(.{ .cmpxchg = .{ .ptr = at, .cmp = first.?, .new = valsOf(frame, args[1])[0] } }, pair);
                    return try e.extract(swapped, 0);
                }
                const code: llvm.RmwOp = switch (op) {
                    .load => .@"or",
                    .store, .exchange => .xchg,
                    .add => .add,
                    .sub => .sub,
                    .max => if (unsigned) .umax else .max,
                    .min => if (unsigned) .umin else .min,
                    .bit_and => .@"and",
                    .bit_or => .@"or",
                    .bit_xor => .xor,
                    .compare_exchange => unreachable, // above
                };
                const old = try e.add(.{ .atomicrmw = .{ .code = code, .ptr = at, .value = first orelse zero } }, t);
                return if (op == .store) null else old;
            },
            else => {
                const handle = p.root.kind.buffer.handle;
                if (wide) for (e.res.items) |*r| {
                    // The resource the handle is of: `PSV0` says an atomic of 64 bits touches it.
                    if (r.slot != null and @intFromPtr(r.slot.?) == @intFromPtr(&p.root.kind.buffer.handle)) r.binding.atomic64 = true;
                };
                const o = try e.bufferOffset(p);
                const at = try e.address(o, 0);
                const undef = try e.out.undef(e.a, e.t_i32);
                const t_handle = try e.handleType();
                if (op == .compare_exchange) {
                    const f = try e.dxop(try std.fmt.allocPrint(e.a, "dx.op.atomicCompareExchange.{s}", .{width}), t, &.{ e.t_i32, t_handle, e.t_i32, e.t_i32, e.t_i32, t, t }, .write);
                    return try e.call(f, 79, &.{ handle, at, undef, undef, first.?, valsOf(frame, args[1])[0] });
                }
                const code: u32 = switch (op) {
                    .add, .sub => 0,
                    .bit_and => 1,
                    .bit_or, .load => 2,
                    .bit_xor => 3,
                    .min => if (unsigned) 6 else 4,
                    .max => if (unsigned) 7 else 5,
                    .store, .exchange => 8,
                    .compare_exchange => unreachable, // above
                };
                const operand = switch (op) {
                    .load => zero,
                    .sub => try e.binop(.sub, zero, first.?),
                    else => first.?,
                };
                const f = try e.dxop(try std.fmt.allocPrint(e.a, "dx.op.atomicBinOp.{s}", .{width}), t, &.{ e.t_i32, t_handle, e.t_i32, e.t_i32, e.t_i32, e.t_i32, t }, .write);
                const old = try e.call(f, 78, &.{ handle, try e.i32c(code), at, undef, undef, operand });
                return if (op == .store) null else old;
            },
        }
    }

    /// The overload suffix of the `dx.op` of a wave operation on values of scalar type `s`: `i32`, `f32` or `f16`.
    fn waveOverload(s: TypeId) []const u8 {
        return switch (s) {
            .f32 => "f32",
            .f16 => "f16",
            else => "i32",
        };
    }

    /// A wave operation `name` (`dx.op.<name>.<overload>`, opcode `code`) on `x`, whose operands after the value are `extra`
    /// (the lane `i32`, or the operation and its sign as `i8`s): the overload is `x`'s own.
    fn waveOp(e: *Emitter, name: []const u8, code: u32, s: TypeId, x: Value, extra: []const Value, extra_types: []const llvm.TypeId) Error!Value {
        const t = try e.reg(s);
        const params = try std.mem.concat(e.a, llvm.TypeId, &.{ &.{ e.t_i32, t }, extra_types });
        const f = try e.dxop(try std.fmt.allocPrint(e.a, "dx.op.{s}.{s}", .{ name, waveOverload(s) }), t, params, .write);
        return e.call(f, code, try std.mem.concat(e.a, Value, &.{ &.{x}, extra }));
    }

    /// The subgroup operation `op` as DXIL's wave operations (shader model 6.0): the shuffles are `WaveReadLaneAt` of a lane index
    /// computed from `WaveGetLaneIndex`, the scans `WavePrefixOp` (exclusive), which an inclusive scan combines with the value.
    fn subgroup(e: *Emitter, op: ir.SubgroupOp, t: TypeId, frame: *const Frame, args: []const InstId) Error![]const Value {
        e.wave_ops = true;
        const arg0: []const Value = if (args.len > 0) valsOf(frame, args[0]) else &.{};
        const single = struct {
            fn of(em: *Emitter, v: Value) Error![]const Value {
                return em.a.dupe(Value, &.{v});
            }
        }.of;
        const s = e.pool.scalarOf(t).?;
        const sign: u32 = if (s == .u32) 1 else 0;
        switch (op) {
            .elect => return single(e, try e.call(try e.dxop("dx.op.waveIsFirstLane", e.t_bool, &.{e.t_i32}, .write), 110, &.{})),
            .all => return single(e, try e.call(try e.dxop("dx.op.waveAllTrue", e.t_bool, &.{ e.t_i32, e.t_bool }, .write), 114, arg0)),
            .any => return single(e, try e.call(try e.dxop("dx.op.waveAnyTrue", e.t_bool, &.{ e.t_i32, e.t_bool }, .write), 113, arg0)),
            .ballot => {
                const four = try e.structType("dx.types.fouri32", &.{ e.t_i32, e.t_i32, e.t_i32, e.t_i32 });
                const ballot = try e.call(try e.dxop("dx.op.waveActiveBallot", four, &.{ e.t_i32, e.t_bool }, .write), 116, arg0);
                return e.extractN(ballot, 4);
            },
            else => {},
        }
        const out = try e.a.alloc(Value, arg0.len);
        const i8_t = e.t_i8;
        const lane_t = [_]llvm.TypeId{e.t_i32};
        const lane_index: ?Value = switch (op) {
            .shuffle_xor, .shuffle_up, .shuffle_down => try e.call(try e.dxop("dx.op.waveGetLaneIndex", e.t_i32, &.{e.t_i32}, .write), 111, &.{}),
            else => null,
        };
        for (out, arg0) |*o, x| {
            o.* = switch (op) {
                .broadcast_first => try e.waveOp("waveReadLaneFirst", 118, s, x, &.{}, &.{}),
                .broadcast, .shuffle, .quad_broadcast => blk: {
                    const lane = valsOf(frame, args[1])[0];
                    break :blk if (op == .quad_broadcast)
                        try e.waveOp("quadReadLaneAt", 122, s, x, &.{lane}, &lane_t)
                    else
                        try e.waveOp("waveReadLaneAt", 117, s, x, &.{lane}, &lane_t);
                },
                .shuffle_xor, .shuffle_up, .shuffle_down => blk: {
                    const other = valsOf(frame, args[1])[0];
                    const code: llvm.BinOp = switch (op) {
                        .shuffle_xor => .xor,
                        .shuffle_up => .sub,
                        else => .add,
                    };
                    break :blk try e.waveOp("waveReadLaneAt", 117, s, x, &.{try e.binop(code, lane_index.?, other)}, &lane_t);
                },
                .quad_swap_x, .quad_swap_y, .quad_swap_diagonal => blk: {
                    const direction: u32 = switch (op) {
                        .quad_swap_x => 0,
                        .quad_swap_y => 1,
                        else => 2,
                    };
                    break :blk try e.waveOp("quadOp", 123, s, x, &.{try e.out.constInt(e.a, i8_t, direction)}, &.{i8_t});
                },
                .add, .mul, .min, .max => blk: {
                    const code: u32 = switch (op) {
                        .add => 0,
                        .mul => 1,
                        .min => 2,
                        else => 3,
                    };
                    break :blk try e.waveOp("waveActiveOp", 119, s, x, &.{ try e.out.constInt(e.a, i8_t, code), try e.out.constInt(e.a, i8_t, sign) }, &.{ i8_t, i8_t });
                },
                .bit_and, .bit_or, .bit_xor => try e.waveOp("waveActiveBit", 120, s, x, &.{try e.out.constInt(e.a, i8_t, @backingInt(op) - @backingInt(ir.SubgroupOp.bit_and))}, &.{i8_t}),
                .exclusive_add, .exclusive_mul, .inclusive_add, .inclusive_mul => blk: {
                    const product = op == .exclusive_mul or op == .inclusive_mul;
                    const prefix = try e.waveOp("wavePrefixOp", 121, s, x, &.{ try e.out.constInt(e.a, i8_t, @intFromBool(product)), try e.out.constInt(e.a, i8_t, sign) }, &.{ i8_t, i8_t });
                    const inclusive = op == .inclusive_add or op == .inclusive_mul;
                    break :blk if (!inclusive) prefix else try e.binop(if (product) .mul else .add, prefix, x);
                },
                .elect, .all, .any, .ballot => unreachable, // returned above
            };
        }
        return out;
    }

    fn builtin(e: *Emitter, f: ir.BuiltinFn, t: TypeId, frame: *const Frame, args: []const InstId) Error![]const Value {
        const s = e.pool.scalarOf(t).?;
        const a0 = valsOf(frame, args[0]);
        const arg = struct {
            fn at(fr: *const Frame, ids: []const InstId, i: usize, k: usize) Value {
                const v = valsOf(fr, ids[i]);
                return v[if (v.len == 1) 0 else k];
            }
        }.at;
        switch (f) {
            .dot => {
                const b = valsOf(frame, args[1]);
                if (!e.pool.isFloat(s)) return e.a.dupe(Value, &.{try e.sumOfProducts(a0, b)});
                return e.a.dupe(Value, &.{try e.dot(a0, b)});
            },
            .length => {
                if (a0.len == 1) return e.a.dupe(Value, &.{try e.unaryF(6, a0[0])});
                return e.a.dupe(Value, &.{try e.unaryF(24, try e.dot(a0, a0))});
            },
            .normalize => {
                const inv = try e.unaryF(25, try e.dot(a0, a0));
                const out = try e.a.alloc(Value, a0.len);
                for (out, a0) |*o, x| o.* = try e.binop(.mul, x, inv);
                return out;
            },
            .cross => {
                const b = valsOf(frame, args[1]);
                const out = try e.a.alloc(Value, 3);
                for (out, 0..) |*o, i| {
                    const j = (i + 1) % 3;
                    const k = (i + 2) % 3;
                    o.* = try e.binop(.sub, try e.binop(.mul, a0[j], b[k]), try e.binop(.mul, a0[k], b[j]));
                }
                return out;
            },
            .reflect => {
                // e1 - 2 * dot(e2, e1) * e2.
                const b = valsOf(frame, args[1]);
                const d = try e.binop(.mul, try e.floatLike(a0[0], 2), try e.dot(b, a0));
                const out = try e.a.alloc(Value, a0.len);
                for (out, a0, b) |*o, x, y| o.* = try e.binop(.sub, x, try e.binop(.mul, d, y));
                return out;
            },
            else => {},
        }
        const out = try e.a.alloc(Value, a0.len);
        for (out, 0..) |*o, k| {
            const x = a0[k];
            o.* = switch (f) {
                .abs => switch (s) {
                    .f32, .f16 => try e.unaryF(6, x),
                    .i32, .i64 => try e.binaryOp(37, x, try e.binop(.sub, try e.intLike(x, 0), x)),
                    else => x,
                },
                .min, .max => try e.minMax(f == .min, s, x, arg(frame, args, 1, k)),
                .clamp => try e.minMax(true, s, try e.minMax(false, s, x, arg(frame, args, 1, k)), arg(frame, args, 2, k)),
                .cos => try e.unaryF(12, x),
                .sin => try e.unaryF(13, x),
                .cosh => try e.unaryF(18, x),
                .sqrt => try e.unaryF(24, x),
                .inverseSqrt => try e.unaryF(25, x),
                .round => try e.unaryF(26, x),
                .floor => try e.unaryF(27, x),
                .fract => try e.unaryF(22, x),
                // DXIL's Exp and Log are base 2.
                .exp => try e.unaryF(21, try e.binop(.mul, x, try e.floatLike(x, std.math.log2e))),
                .log => try e.binop(.mul, try e.unaryF(23, x), try e.floatLike(x, std.math.ln2)),
                .pow => try e.unaryF(21, try e.binop(.mul, arg(frame, args, 1, k), try e.unaryF(23, x))),
                .atan2 => try e.atan2(x, arg(frame, args, 1, k)),
                .fwidth => try e.binop(.add, try e.unaryF(6, try e.unaryF(83, x)), try e.unaryF(6, try e.unaryF(84, x))),
                .mix => blk: {
                    // e1 * (1 - e3) + e2 * e3.
                    const w = arg(frame, args, 2, k);
                    const keep = try e.binop(.mul, x, try e.binop(.sub, try e.floatLike(x, 1), w));
                    break :blk try e.binop(.add, keep, try e.binop(.mul, arg(frame, args, 1, k), w));
                },
                .step => try e.select(try e.cmp(.fcmp_ole, x, arg(frame, args, 1, k)), try e.floatLike(x, 1), try e.floatLike(x, 0)),
                // smoothstep; `arrayLength` is `inst`'s.
                else => blk: {
                    // t = saturate((x - low) / (high - low)); t * t * (3 - 2 * t), with x the third argument.
                    const low = x;
                    const v = arg(frame, args, 2, k);
                    const ratio = try e.binop(.sdiv, try e.binop(.sub, v, low), try e.binop(.sub, arg(frame, args, 1, k), low));
                    const tt = try e.unaryF(7, ratio);
                    const poly = try e.binop(.sub, try e.floatLike(x, 3), try e.binop(.mul, try e.floatLike(x, 2), tt));
                    break :blk try e.binop(.mul, try e.binop(.mul, tt, tt), poly);
                },
            };
        }
        return out;
    }

    fn minMax(e: *Emitter, min: bool, s: TypeId, x: Value, y: Value) Error!Value {
        const code: u32 = switch (s) {
            .f32, .f16 => if (min) 36 else 35,
            .i32, .i64 => if (min) 38 else 37,
            else => if (min) 40 else 39,
        };
        return e.binaryOp(code, x, y);
    }

    /// A float dot product: `dx.op.dot2`, `dot3` or `dot4` (54, 55, 56), of the operands' type.
    fn dot(e: *Emitter, xs: []const Value, ys: []const Value) Error!Value {
        const n = xs.len;
        const t = e.out.typeOf(e.body, xs[0]);
        var params: [9]llvm.TypeId = @splat(t);
        params[0] = e.t_i32;
        const half = e.out.types.items[t] == .half;
        const name = switch (n) {
            2 => if (half) "dx.op.dot2.f16" else "dx.op.dot2.f32",
            3 => if (half) "dx.op.dot3.f16" else "dx.op.dot3.f32",
            else => if (half) "dx.op.dot4.f16" else "dx.op.dot4.f32",
        };
        const f = try e.dxop(name, t, params[0 .. 1 + 2 * n], .readnone);
        return e.call(f, @intCast(52 + n), try std.mem.concat(e.a, Value, &.{ xs, ys }));
    }

    /// `atan2(y, x)` as DXC expands it: `atan(y / x)`, moved by pi into the right quadrant, and +-pi/2 on the y axis.
    fn atan2(e: *Emitter, y: Value, x: Value) Error!Value {
        const pi = std.math.pi;
        const zero = try e.floatLike(x, 0);
        const at = try e.unaryF(17, try e.binop(.sdiv, y, x));
        const x_lt = try e.cmp(.fcmp_olt, x, zero);
        const x_eq = try e.cmp(.fcmp_oeq, x, zero);
        const y_ge = try e.cmp(.fcmp_oge, y, zero);
        const y_lt = try e.cmp(.fcmp_olt, y, zero);
        var r = try e.select(try e.binop(.@"and", x_lt, y_ge), try e.binop(.add, at, try e.floatLike(x, pi)), at);
        r = try e.select(try e.binop(.@"and", x_lt, y_lt), try e.binop(.sub, at, try e.floatLike(x, pi)), r);
        r = try e.select(try e.binop(.@"and", x_eq, y_lt), try e.floatLike(x, -pi / 2.0), r);
        return e.select(try e.binop(.@"and", x_eq, y_ge), try e.floatLike(x, pi / 2.0), r);
    }

    // ---- the container ----

    fn mdInt(e: *Emitter, t: llvm.TypeId, v: u64) Error!u32 {
        return e.out.md(e.a, .{ .value = try e.out.constInt(e.a, t, v) });
    }

    fn mdNode(e: *Emitter, elems: []const ?u32) Error!u32 {
        return e.out.md(e.a, .{ .node = elems });
    }

    /// The metadata of signature element `el` with id `id`.
    fn mdElement(e: *Emitter, el: Element, id: u32) Error!u32 {
        const used: ?u32 = if (el.used == 0) null else try e.mdNode(&.{ try e.mdInt(e.t_i32, 3), try e.mdInt(e.t_i32, el.used) });
        return e.mdNode(&.{
            try e.mdInt(e.t_i32, id),
            try e.out.md(e.a, .{ .string = el.name }),
            try e.mdInt(e.t_i8, @backingInt(el.comp)),
            try e.mdInt(e.t_i8, @backingInt(el.kind)),
            try e.mdNode(&.{try e.mdInt(e.t_i32, el.index)}),
            try e.mdInt(e.t_i8, @backingInt(el.interp)),
            try e.mdInt(e.t_i32, 1),
            try e.mdInt(e.t_i8, el.cols),
            try e.mdInt(e.t_i32, if (el.row) |r| r else 0xffff_ffff),
            try e.mdInt(e.t_i8, if (el.row != null) el.col else 0xff),
            used,
        });
    }

    fn mdSignature(e: *Emitter, elems: []const Element) Error!?u32 {
        if (elems.len == 0) return null;
        const ids = try e.a.alloc(?u32, elems.len);
        for (elems, ids, 0..) |el, *o, i| o.* = try e.mdElement(el, @intCast(i));
        return try e.mdNode(ids);
    }

    /// `dx.resources`: the four lists of resource records (SRVs, UAVs, CBVs, samplers), null when there are none. A record
    /// is its range id, an `undef` of the symbol's pointer type, the name, the space, the register, its range (one, or a binding
    /// array's count), then the
    /// class's fields: a kind and a sample count (SRV); a kind, globally coherent, has a counter and rasterizer ordered (UAV);
    /// the size in bytes (CBV); the sampler kind, 0 for a plain sampler. A texture's last field names its component type.
    fn mdResources(e: *Emitter) Error!?u32 {
        if (e.res.items.len == 0) return null;
        const a = e.a;
        var lists: [4]std.ArrayList(?u32) = @splat(.empty);
        const no = try e.out.md(a, .{ .value = try e.boolc(false) });
        for (e.res.items, 0..) |r, i| {
            var fields: std.ArrayList(?u32) = .empty;
            try fields.appendSlice(a, &.{
                try e.mdInt(e.t_i32, e.rangeId(i)),
                try e.out.md(a, .{ .value = try e.out.undef(a, try e.ptrTo(r.symbol, 0)) }),
                try e.out.md(a, .{ .string = r.name }),
                try e.mdInt(e.t_i32, r.binding.space),
                try e.mdInt(e.t_i32, r.binding.register),
                try e.mdInt(e.t_i32, r.binding.count),
            });
            const extra: ?u32 = if (r.elem) |t| try e.mdNode(&.{ try e.mdInt(e.t_i32, 0), try e.mdInt(e.t_i32, @backingInt(t.comp)) }) else null;
            switch (r.binding.class) {
                .srv => try fields.appendSlice(a, &.{ try e.mdInt(e.t_i32, @backingInt(r.binding.kind)), try e.mdInt(e.t_i32, 0), extra }),
                .uav => try fields.appendSlice(a, &.{ try e.mdInt(e.t_i32, @backingInt(r.binding.kind)), no, no, no, extra }),
                .cbv => try fields.appendSlice(a, &.{ try e.mdInt(e.t_i32, r.size), null }),
                .sampler => try fields.appendSlice(a, &.{ try e.mdInt(e.t_i32, 0), null }),
            }
            try lists[@backingInt(r.binding.class)].append(a, try e.mdNode(fields.items));
        }
        var nodes: [4]?u32 = undefined;
        for (&nodes, lists) |*n, l| n.* = if (l.items.len == 0) null else try e.mdNode(l.items);
        return try e.mdNode(&nodes);
    }

    fn assemble(e: *Emitter, target: Target, name: []const u8) Error![]const u8 {
        const a = e.a;
        const kind: signature.Stage = switch (e.stage) {
            .vertex => .vertex,
            .fragment => .pixel,
            .compute => .compute,
        };
        const size: [3]u32 = switch (target) {
            .real => |ep| ep.workgroup_size orelse .{ 0, 0, 0 },
            .every => .{ 1, 1, 1 },
        };
        // Native 16-bit types need shader model 6.2 and DXIL 1.2. A `half` constant no instruction takes (an f16 value folded into
        // a constant that went unused) is no use of them.
        e.out.native_16bit = e.out.usesHalf();
        const native16 = e.out.native_16bit;
        var sm = if (native16) shader_model_16bit else shader_model;
        // 64-bit atomics are shader model 6.6's.
        if (e.int64_atomics) sm = shader_model_int64_atomics;
        const dxil_version: container.Version = .{ .major = 1, .minor = sm.minor };
        try e.out.namedNode(a, "dx.version", &.{try e.mdNode(&.{ try e.mdInt(e.t_i32, dxil_version.major), try e.mdInt(e.t_i32, dxil_version.minor) })});
        try e.out.namedNode(a, "dx.valver", &.{try e.mdNode(&.{ try e.mdInt(e.t_i32, valver.major), try e.mdInt(e.t_i32, valver.minor) })});
        const model = switch (kind) {
            .vertex => "vs",
            .pixel => "ps",
            .compute => "cs",
        };
        try e.out.namedNode(a, "dx.shaderModel", &.{try e.mdNode(&.{ try e.out.md(a, .{ .string = model }), try e.mdInt(e.t_i32, sm.major), try e.mdInt(e.t_i32, sm.minor) })});
        const res = try e.mdResources();
        if (res) |r| try e.out.namedNode(a, "dx.resources", &.{r});
        const ins = try e.mdSignature(e.inputs.items);
        const outs = try e.mdSignature(e.outputs.items);
        const sigs: ?u32 = if (ins == null and outs == null) null else try e.mdNode(&.{ ins, outs, null });
        // The shader flags (`DXIL::ShaderFlags`) and the `SFI0` features (`ShaderFeatureInfo`) they imply: raw buffers (no
        // feature), typed UAV loads of more than one channel, and native 16-bit types (`LowPrecisionPresent` and
        // `UseNativeLowPrecision`, the feature `UseNativeLowPrecision`). A vertex shader has no UAV: WGSL gives it no writable
        // storage, and a read-only storage texture is an SRV.
        var flags: u64 = 0;
        var features: u64 = 0;
        if (e.raw_buffers) flags |= 0x10;
        if (e.uav_multi_load) {
            flags |= 0x2000;
            features |= 0x800;
        }
        if (native16) {
            flags |= 0x20 | 0x80_0000;
            features |= 0x4_0000;
        }
        if (e.wave_ops) {
            flags |= 0x8_0000;
            features |= 0x4000;
        }
        // `Int64Ops` (the flag is bit 20, the feature `0x8000`), and for atomics on a group-shared 64-bit integer `AtomicInt64OnGroupShared`
        // (bit 28) and its feature.
        if (e.out.usesInt64()) {
            flags |= 0x10_0000;
            features |= 0x8000;
        }
        if (e.int64_shared_atomics) {
            flags |= 0x1000_0000;
            features |= 0x80_0000;
        }
        var props: std.ArrayList(?u32) = .empty;
        if (flags != 0) try props.appendSlice(a, &.{ try e.mdInt(e.t_i32, 0), try e.mdInt(try e.out.int(a, 64), flags) });
        if (kind == .compute) try props.appendSlice(a, &.{ try e.mdInt(e.t_i32, 4), try e.mdNode(&.{ try e.mdInt(e.t_i32, size[0]), try e.mdInt(e.t_i32, size[1]), try e.mdInt(e.t_i32, size[2]) }) });
        const props_md: ?u32 = if (props.items.len == 0) null else try e.mdNode(props.items);
        _ = try e.out.intern(a, .metadata);
        const main_md = try e.out.md(a, .{ .value = .{ .kind = .function, .index = 0 } });
        try e.out.namedNode(a, "dx.entryPoints", &.{try e.mdNode(&.{ main_md, try e.out.md(a, .{ .string = name }), sigs, res, props_md })});

        const code = try llvm.write(a, &e.out);
        const program = try container.writeProgram(a, .{
            .kind = switch (kind) {
                .vertex => .vertex,
                .pixel => .pixel,
                .compute => .compute,
            },
            .model = sm,
            .dxil = dxil_version,
            .bitcode = code,
        });
        const in_v = signature.vectors(e.inputs.items);
        const out_v = signature.vectors(e.outputs.items);
        const deps = try a.alloc(u32, if (in_v != 0 and out_v != 0) in_v * 4 * signature.maskWords(out_v) else 0);
        const bindings = try a.alloc(resources.Binding, e.res.items.len);
        for (bindings, e.res.items) |*b, r| b.* = r.binding;
        @memset(deps, 0);
        const psv = try signature.writePsv(a, .{
            .stage = kind,
            .entry = name,
            .inputs = e.inputs.items,
            .outputs = e.outputs.items,
            .num_threads = size,
            .shared_bytes = e.shared_bytes,
            .sample_frequency = e.sample_frequency,
            .dependencies = deps,
            .resources = bindings,
        });
        var sfi0: [8]u8 = undefined;
        std.mem.writeInt(u64, &sfi0, features, .little);
        return container.write(a, &.{
            .{ .code = "SFI0".*, .data = &sfi0 },
            .{ .code = "ISG1".*, .data = try signature.writeSignature(a, e.inputs.items, false) },
            .{ .code = "OSG1".*, .data = try signature.writeSignature(a, e.outputs.items, true) },
            .{ .code = "PSV0".*, .data = psv },
            .{ .code = "DXIL".*, .data = program },
        });
    }
};

/// The signature element of a built-in that has one: `position` (vertex output or fragment input), `vertex_index`,
/// `instance_index`, `front_facing`, `sample_index` (loaded with `dx.op.sampleIndex`, so outside the register file), `frag_depth`
/// and `sample_mask` (an output; as an input it is `dx.op.coverage` and has none). The compute built-ins have none either.
fn builtinElement(b: interface.Builtin) Element {
    return switch (b) {
        .position => .{ .name = "SV_Position", .kind = .position, .comp = .f32, .interp = .linear_noperspective, .cols = 4, .row = interstage.position, .used = 0xf },
        .vertex_index => .{ .name = "SV_VertexID", .kind = .vertex_id, .comp = .u32, .cols = 1, .row = 0, .used = 1 },
        .instance_index => .{ .name = "SV_InstanceID", .kind = .instance_id, .comp = .u32, .cols = 1, .row = 0, .used = 1 },
        .front_facing => .{ .name = "SV_IsFrontFace", .kind = .is_front_face, .comp = .u32, .interp = .constant, .cols = 1, .row = interstage.front_facing, .used = 1 },
        .sample_index => .{ .name = "SV_SampleIndex", .kind = .sample_index, .comp = .u32, .interp = .constant, .cols = 1, .row = null, .used = 0 },
        .frag_depth => .{ .name = "SV_Depth", .kind = .depth, .comp = .f32, .cols = 1, .row = null, .used = 1 },
        else => .{ .name = "SV_Coverage", .kind = .coverage, .comp = .u32, .cols = 1, .row = null, .used = 1 },
    };
}

/// The DXIL interpolation mode of a WGSL one.
fn interpOf(i: interface.Interpolation) signature.Interp {
    return switch (i.type) {
        .flat => .constant,
        .perspective => switch (i.sampling) {
            .centroid => .linear_centroid,
            .sample => .linear_sample,
            else => .linear,
        },
        .linear => switch (i.sampling) {
            .centroid => .linear_noperspective_centroid,
            .sample => .linear_noperspective_sample,
            else => .linear_noperspective,
        },
    };
}

/// A storage texture format's channels and their scalar type: `r32float` one `f32`, `rg11b10ufloat` three, `rgba8uint` four
/// `u32`s.
fn texelOf(format: front.Predeclared) Texel {
    const name = format.entry().name;
    const has = std.mem.startsWith;
    const n: u8 = if (has(u8, name, "rgba") or has(u8, name, "bgra") or has(u8, name, "rgb10a2")) 4 else if (has(u8, name, "rg11b10")) 3 else if (has(u8, name, "rg")) 2 else 1;
    const comp: signature.CompType = if (std.mem.endsWith(u8, name, "uint")) .u32 else if (std.mem.endsWith(u8, name, "sint")) .i32 else .f32;
    return .{ .comp = comp, .n = n };
}

/// How a signature element of component type `c` is loaded and stored.
fn kindOf(c: signature.CompType) Kind {
    return switch (c) {
        .f32 => .f32,
        .f16 => .f16,
        .i32, .u32 => .i32,
    };
}

fn compOf(s: TypeId) signature.CompType {
    return switch (s) {
        .f32 => .f32,
        .f16 => .f16,
        .i32 => .i32,
        else => .u32,
    };
}

fn resolve(replace: *const std.AutoHashMapUnmanaged(u32, Value), v: Value) Value {
    var x = v;
    while (x.kind == .inst) x = replace.get(x.index) orelse break;
    return x;
}

/// Replaces removed phis among `op`'s operands and turns block ids into placed indices.
fn mapOperands(op: *llvm.Op, replace: *const std.AutoHashMapUnmanaged(u32, Value), blocks: []const Blk) void {
    const r = struct {
        fn f(rep: *const std.AutoHashMapUnmanaged(u32, Value), v: *Value) void {
            v.* = resolve(rep, v.*);
        }
    }.f;
    switch (op.*) {
        .binop => |*x| {
            r(replace, &x.lhs);
            r(replace, &x.rhs);
        },
        .cast => |*x| r(replace, &x.value),
        .cmp => |*x| {
            r(replace, &x.lhs);
            r(replace, &x.rhs);
        },
        .select => |*x| {
            r(replace, &x.cond);
            r(replace, &x.if_true);
            r(replace, &x.if_false);
        },
        .load => |*p| r(replace, p),
        .store => |*x| {
            r(replace, &x.ptr);
            r(replace, &x.value);
        },
        .atomicrmw => |*x| {
            r(replace, &x.ptr);
            r(replace, &x.value);
        },
        .cmpxchg => |*x| {
            r(replace, &x.ptr);
            r(replace, &x.cmp);
            r(replace, &x.new);
        },
        .gep => |*x| {
            r(replace, &x.ptr);
            for (@constCast(x.indices)) |*v| r(replace, v);
        },
        .call => |*x| for (@constCast(x.args)) |*v| r(replace, v),
        .extractvalue => |*x| r(replace, &x.agg),
        .br => |*t| t.* = blocks[t.*].placed.?,
        .cond_br => |*x| {
            r(replace, &x.cond);
            x.then = blocks[x.then].placed.?;
            x.@"else" = blocks[x.@"else"].placed.?;
        },
        .ret => |*v| if (v.*) |*x| r(replace, x),
        .alloca, .phi, .@"unreachable" => {},
    }
}
