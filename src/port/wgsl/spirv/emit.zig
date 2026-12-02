//! The IR walk: turns a lowered `ir.Module` into SPIR-V 1.3 (docs/design/spirv-emitter.md). The emitter trusts `ir_verify`'s
//! invariants and has no error path for bad IR; its switches over IR operations are exhaustive, so a new construct is a compile
//! error here.
//!
//! Until the slices that cover them have landed, an IR operation outside the supported subset makes `emit` fail with
//! `error.NotYetEmitted` (see `supported`).
const std = @import("std");
const ir = @import("../ir.zig");
const types = @import("../types.zig");
const interface = @import("../interface.zig");
const resolve = @import("../resolve.zig");
const value_mod = @import("../value.zig");
const spec = @import("spec.zig");
const builder_mod = @import("builder.zig");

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
};

/// A finished module.
pub const Output = struct {
    /// The SPIR-V words, header first.
    words: []const u32,
};

/// What `emit` can fail with. `NotYetEmitted`: the module uses an IR operation that no landed slice emits yet.
pub const Error = error{ OutOfMemory, NotYetEmitted };

/// Emits `module`, which must pass `ir_verify`. Everything is allocated in `arena`.
pub fn emit(arena: Allocator, module: *const ir.Module, opts: Options) Error!Output {
    var e: Emitter = .{
        .arena = arena,
        .m = module,
        .pool = &module.types,
        .opts = opts,
        .b = Builder.init(arena),
        .global_infos = try arena.alloc(?GlobalInfo, module.globals.len),
        .func_ids = try arena.alloc(Id, module.functions.len),
    };
    @memset(e.global_infos, null);
    try e.run();
    return .{ .words = try e.b.finish() };
}

/// How a type is laid out. Arrays and structs carry their layout in decorations, and Vulkan forbids explicit layout on the types
/// of `Function`, `Private` and `Workgroup` variables, so such a type exists once per layout: `plain` carries none, `explicit`
/// has `ArrayStride` and `Offset`s, and `block` (a struct only) is `explicit` plus `Block`.
const Layout = enum { plain, explicit, block };

/// The SPIR-V value of an IR instruction. A pointer's layout is its pointee's. `konst` is set for a `constant` instruction, which
/// is interned afresh in whatever layout a use asks for.
const Val = struct { id: Id, layout: Layout = .plain, konst: ?ir.ConstId = null };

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
};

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
        .handle => .UniformConstant,
    };
}

/// The layout of an element or member of something laid out as `l`.
fn childLayout(l: Layout) Layout {
    return if (l == .plain) .plain else .explicit;
}

const Emitter = struct {
    arena: Allocator,
    m: *const ir.Module,
    pool: *const types.Pool,
    opts: Options,
    b: Builder,
    words_map: WordMap = .empty,
    ir_types: std.AutoHashMapUnmanaged(TypeKey, Id) = .empty,
    wrappers: std.AutoHashMapUnmanaged(TypeId, Id) = .empty,
    global_infos: []?GlobalInfo,
    func_ids: []Id,
    reachable: []bool = &.{},

    fn run(e: *Emitter) Error!void {
        try e.b.capability(.Shader);
        if (e.opts.every_function and e.m.entry_points.len == 0) try e.b.capability(.Linkage);
        try e.b.put(&e.b.memory_model, .MemoryModel, &.{ @backingInt(spec.AddressingModel.Logical), @backingInt(spec.MemoryModel.GLSL450) });
        try e.markReachable();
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

    /// The layout a value of type `t` has when asked for `l`: only arrays and structs have one, and only a struct is a block.
    fn norm(e: *const Emitter, t: TypeId, l: Layout) Layout {
        if (!e.sensitive(t)) return .plain;
        return if (l == .block and e.pool.get(t) == .array) .explicit else l;
    }

    /// The SPIR-V type of IR type `t` in layout `layout`. A pointer type is a pointer to its store type in that layout (the
    /// pointer itself has none, so `layout` is the pointee's).
    fn tyId(e: *Emitter, t: TypeId, layout: Layout) Allocator.Error!Id {
        switch (e.pool.get(t)) {
            .bool => return e.typeInst(.TypeBool, &.{}),
            .i32, .abstract_int => return e.typeInst(.TypeInt, &.{ 32, 1 }),
            .u32 => return e.typeInst(.TypeInt, &.{ 32, 0 }),
            .f32, .abstract_float => return e.typeInst(.TypeFloat, &.{32}),
            .sampler => return e.typeInst(.TypeSampler, &.{}),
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
        const elem = try e.tyId(elem_t, childLayout(l));
        const len = if (count) |n| try e.constU32(n) else 0;
        const id = e.b.newId();
        if (count != null) try e.b.put(&e.b.globals, .TypeArray, &.{ id, elem, len }) else try e.b.put(&e.b.globals, .TypeRuntimeArray, &.{ id, elem });
        if (l != .plain) try e.b.decorate(id, .ArrayStride, &.{@intCast(e.pool.stride(elem_t))});
        return id;
    }

    fn structType(e: *Emitter, t: TypeId, l: Layout) Allocator.Error!Id {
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
        for (info.members, 0..) |m, k| try e.memberLayout(id, @intCast(k), m.type, m.offset);
        if (l == .block) try e.b.decorate(id, .Block, &.{});
        return id;
    }

    /// `Offset`, and for a matrix (or an array of them) `ColMajor` and `MatrixStride`, of member `k` of an explicit struct.
    fn memberLayout(e: *Emitter, struct_id: Id, k: u32, member: TypeId, offset: u32) Allocator.Error!void {
        try e.b.decorateMember(struct_id, k, .Offset, &.{offset});
        var inner = member;
        while (e.pool.get(inner) == .array) inner = e.pool.get(inner).array.elem;
        if (e.pool.get(inner) != .mat) return;
        try e.b.decorateMember(struct_id, k, .ColMajor, &.{});
        try e.b.decorateMember(struct_id, k, .MatrixStride, &.{if (e.pool.get(inner).mat.rows == 2) 8 else 16});
    }

    /// `struct { store }` in block layout: what a buffer whose store type is not a struct is declared as.
    fn wrapperType(e: *Emitter, store: TypeId) Allocator.Error!Id {
        if (e.wrappers.get(store)) |id| return id;
        const member = try e.tyId(store, .explicit);
        const id = e.b.newId();
        try e.b.put(&e.b.globals, .TypeStruct, &.{ id, member });
        try e.memberLayout(id, 0, store, 0);
        try e.b.decorate(id, .Block, &.{});
        try e.wrappers.put(e.arena, store, id);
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
            .f32 => |x| return e.constInst(.Constant, ty, &.{@bitCast(x)}),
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
        const pointee = switch (g.space) {
            .uniform, .storage => if (e.pool.get(g.type) == .@"struct") blk: {
                layout = .block;
                break :blk try e.tyId(g.type, .block);
            } else blk: {
                wrapped = true;
                layout = .explicit;
                break :blk try e.wrapperType(g.type);
            },
            else => try e.tyId(g.type, .plain),
        };
        const ptr = try e.pointerTo(sc, pointee);
        const id = e.b.newId();
        if (g.init) |k| {
            const init = try e.constId(g.type, e.m.constants[k].value, .plain);
            try e.b.put(&e.b.globals, .Variable, &.{ ptr, id, @backingInt(sc), init });
        } else if (g.space == .workgroup) {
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
            if (e.opts.debug_names) try e.b.name(id.*, p.name);
        }
        const label = e.b.newId();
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
        try e.b.functions.appendSlice(e.arena, c.body.items);
        try e.b.put(&e.b.functions, .FunctionEnd, &.{});
        if (e.opts.debug_names) try e.b.name(fid, f.name);
    }

    fn block(e: *Emitter, c: *FnCtx, insts: ir.Block) Error!void {
        for (insts) |i| try e.inst(c, i);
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
            .param => |n| c.vals[i] = .{ .id = c.params[n] },
            .local_ptr => |l| c.vals[i] = .{ .id = c.locals[l] },
            .global_ptr => |gid| {
                const gi = try e.globalInfo(gid);
                if (!gi.wrapped) {
                    c.vals[i] = .{ .id = gi.id, .layout = gi.layout };
                    return;
                }
                const id = e.b.newId();
                try e.b.put(&c.body, .AccessChain, &.{ try e.tyId(in.type.?, .explicit), id, gi.id, try e.constU32(0) });
                c.vals[i] = .{ .id = id, .layout = .explicit };
            },
            .load => |p| {
                const id = e.b.newId();
                try e.b.put(&c.body, .Load, &.{ try e.tyId(in.type.?, c.vals[p].layout), id, c.vals[p].id });
                c.vals[i] = .{ .id = id, .layout = e.norm(in.type.?, c.vals[p].layout) };
            },
            .store => |s| {
                const p = c.vals[s.ptr];
                try e.b.put(&c.body, .Store, &.{ p.id, try e.valueAs(c, s.value, p.layout) });
            },
            .access_const => |a| {
                if (e.pool.get(c.f.insts[a.base].type.?) != .ptr) return error.NotYetEmitted;
                try e.chain(c, i, a.base, try e.constU32(a.index));
            },
            .access => |a| {
                if (a.spill) return e.spill(c, i, a);
                if (e.pool.get(c.f.insts[a.base].type.?) != .ptr) return error.NotYetEmitted;
                try e.chain(c, i, a.base, c.vals[a.index].id);
            },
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
            .swizzle,
            .splat,
            .compose,
            .convert,
            .unary,
            .binary,
            .select,
            .builtin,
            .sample,
            .load_texel,
            .store_texel,
            .dimensions,
            .if_,
            .loop,
            .break_,
            .continue_,
            .discard,
            => return error.NotYetEmitted,
        }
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

    /// `OpAccessChain` from pointer `base` by one index; the result is instruction `i`.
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

    fn isMask(io: interface.Io) bool {
        return io.kind == .builtin and io.kind.builtin == .sample_mask;
    }

    /// An `Input` or `Output` variable for `io`, with its decorations.
    fn ioVar(e: *Emitter, ep: *const ir.EntryPoint, f: *const ir.Function, io: interface.Io, sc: spec.StorageClass) Allocator.Error!IoVar {
        const mask = isMask(io);
        const value_ty = try e.tyId(io.type, .plain);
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
                };
                try e.b.decorate(id, .BuiltIn, &.{@backingInt(target)});
                if (bi == .sample_index) try e.b.capability(.SampleRateShading);
                // Vulkan requires Flat on SampleId, an integer fragment input (VUID-StandaloneSpirv-Flat-04744); SampleMask, an
                // array, only allows it and gets it as Tint writes it.
                if (input and (bi == .sample_index or bi == .sample_mask)) try e.b.decorate(id, .Flat, &.{});
                if (io.invariant and !input) try e.b.decorate(id, .Invariant, &.{});
            },
            .location => |loc| {
                try e.b.decorate(id, .Location, &.{loc.n});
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
        try e.b.put(body, .Load, &.{ try e.tyId(v.io.type, .plain), id, ptr });
        return id;
    }

    fn ioStore(e: *Emitter, body: *Words, v: IoVar, id: Id) Allocator.Error!void {
        try e.b.put(body, .Store, &.{ try e.ioPointer(body, v, .Output), id });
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
