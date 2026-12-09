//! Reads the module `llvm.write` wrote back into an `llvm.Module`, resolving relative value ids, so the emitter's tests, `check.zig`
//! and the goldens look at the bytes and not at the emitter's own data. It knows exactly the records `llvm.write` writes and
//! refuses anything else.
const std = @import("std");
const bitcode = @import("bitcode.zig");
const reader = @import("reader.zig");
const llvm = @import("llvm.zig");

const Allocator = std.mem.Allocator;
const ids = llvm.ids;
const Value = llvm.Value;
const TypeId = llvm.TypeId;

/// What can be wrong with a stream.
pub const Error = error{
    /// A record or block `llvm.write` never writes, or one whose operands do not fit.
    Unsupported,
} || reader.Error;

/// The module of the bitcode `bytes`, allocated in `arena`.
pub fn decode(arena: Allocator, bytes: []const u8) Error!llvm.Module {
    const items = try reader.read(arena, bytes);
    if (items.len != 1 or items[0] != .block or items[0].block.id != ids.module_block) return error.Unsupported;
    var d: Decoder = .{ .a = arena };
    try d.module(items[0].block.items);
    return d.m;
}

const Decoder = struct {
    a: Allocator,
    m: llvm.Module = .{},
    /// Which function each definition's block belongs to, in order.
    defined: std.ArrayList(u32) = .empty,
    next_body: usize = 0,

    fn first_constant(d: *const Decoder) u32 {
        return @intCast(d.m.globals.items.len + d.m.functions.items.len);
    }

    fn first_inst(d: *const Decoder) u32 {
        return d.first_constant() + @as(u32, @intCast(d.m.constants.items.len));
    }

    /// The module-level value with absolute id `id`.
    fn global(d: *const Decoder, id: u64) Error!Value {
        const n_g = d.m.globals.items.len;
        const n_f = d.m.functions.items.len;
        if (id < n_g) return .{ .kind = .global, .index = @intCast(id) };
        if (id < n_g + n_f) return .{ .kind = .function, .index = @intCast(id - n_g) };
        if (id < n_g + n_f + d.m.constants.items.len) return Value.constant(@intCast(id - n_g - n_f));
        return error.Unsupported;
    }

    fn typeId(d: *const Decoder, v: u64) Error!TypeId {
        if (v >= d.m.types.items.len) return error.Unsupported;
        return @intCast(v);
    }

    fn text(d: *Decoder, ops: []const u64) Error![]const u8 {
        const out = try d.a.alloc(u8, ops.len);
        for (ops, out) |v, *c| c.* = std.math.cast(u8, v) orelse return error.Unsupported;
        return out;
    }

    /// The pointer type to `t`, which `llvm.write`'s modules always hold.
    fn pointerTo(d: *Decoder, t: TypeId, space: u8) Error!TypeId {
        return d.m.intern(d.a, .{ .pointer = .{ .pointee = t, .space = space } });
    }

    fn module(d: *Decoder, items: []const bitcode.Item) Error!void {
        for (items) |item| switch (item) {
            .abbrev => return error.Unsupported,
            .record => |r| switch (r.code) {
                ids.module_version => if (r.ops.len != 1 or r.ops[0] != 1) return error.Unsupported,
                ids.module_triple => if (!std.mem.eql(u8, try d.text(r.ops), llvm.triple)) return error.Unsupported,
                ids.module_datalayout => {
                    const layout = try d.text(r.ops);
                    d.m.native_16bit = std.mem.eql(u8, layout, llvm.datalayout_16bit);
                    if (!d.m.native_16bit and !std.mem.eql(u8, layout, llvm.datalayout)) return error.Unsupported;
                },
                ids.module_globalvar => {
                    if (r.ops.len != 6) return error.Unsupported;
                    const t = try d.typeId(r.ops[0]);
                    const space: u8 = @intCast(r.ops[1] >> 2);
                    try d.m.globals.append(d.a, .{
                        .name = "",
                        .type = t,
                        .ptr_type = try d.pointerTo(t, space),
                        .space = space,
                        .init = if (r.ops[2] == 0) null else @intCast(r.ops[2] - 1),
                        .alignment = if (r.ops[4] == 0) 0 else @as(u32, 1) << @intCast(r.ops[4] - 1),
                    });
                },
                ids.module_function => {
                    if (r.ops.len != 15) return error.Unsupported;
                    const t = try d.typeId(r.ops[0]);
                    if (r.ops[2] == 0) try d.defined.append(d.a, @intCast(d.m.functions.items.len));
                    try d.m.functions.append(d.a, .{ .name = "", .type = t, .ptr_type = try d.pointerTo(t, 0), .attrs = @intCast(r.ops[4]) });
                },
                else => return error.Unsupported,
            },
            .block => |b| switch (b.id) {
                ids.paramattr_group_block => for (b.items) |i| {
                    if (i != .record or i.record.code != ids.paramattr_grp_entry or i.record.ops.len < 2 or i.record.ops.len % 2 != 0) return error.Unsupported;
                    const ops = i.record.ops;
                    if (ops[0] != d.m.attr_sets.items.len + 1) return error.Unsupported;
                    const set = try d.a.alloc(llvm.Attr, (ops.len - 2) / 2);
                    for (set, 0..) |*at, k| {
                        if (ops[2 + 2 * k] != 0) return error.Unsupported;
                        at.* = std.enums.fromInt(llvm.Attr, ops[3 + 2 * k]) orelse return error.Unsupported;
                    }
                    try d.m.attr_sets.append(d.a, set);
                },
                ids.paramattr_block => {},
                ids.type_block => try d.types(b.items),
                ids.constants_block => try d.constants(b.items),
                ids.metadata_block => try d.metadata(b.items),
                ids.value_symtab_block => for (b.items) |i| {
                    if (i != .record or i.record.code != ids.vst_entry or i.record.ops.len == 0) return error.Unsupported;
                    const name = try d.text(i.record.ops[1..]);
                    const v = try d.global(i.record.ops[0]);
                    switch (v.kind) {
                        .global => d.m.globals.items[v.index].name = name,
                        .function => d.m.functions.items[v.index].name = name,
                        else => return error.Unsupported,
                    }
                },
                ids.function_block => try d.function(b.items),
                else => return error.Unsupported,
            },
        };
        // An initializer was read as an absolute id, before the functions were counted.
        for (d.m.globals.items) |*g| if (g.init) |*c| {
            c.* = std.math.sub(u32, c.*, d.first_constant()) catch return error.Unsupported;
        };
    }

    fn types(d: *Decoder, items: []const bitcode.Item) Error!void {
        // The name a `STRUCT_NAME` record gives the struct after it.
        var name: ?[]const u8 = null;
        for (items) |item| {
            if (item != .record) return error.Unsupported;
            const r = item.record;
            const t: llvm.Type = switch (r.code) {
                ids.type_numentry => continue,
                ids.type_struct_name => {
                    name = try d.text(r.ops);
                    continue;
                },
                ids.type_struct_named => blk: {
                    if (r.ops.len < 1 or r.ops[0] != 0) return error.Unsupported;
                    const elems = try d.a.alloc(TypeId, r.ops.len - 1);
                    for (elems, r.ops[1..]) |*e, v| e.* = try d.typeId(v);
                    defer name = null;
                    break :blk .{ .@"struct" = .{ .name = name orelse return error.Unsupported, .elems = elems } };
                },
                ids.type_vector => .{ .vector = .{ .len = @intCast(r.ops[0]), .elem = try d.typeId(r.ops[1]) } },
                ids.type_void => .void,
                ids.type_metadata => .metadata,
                ids.type_float => .float,
                ids.type_half => .half,
                ids.type_integer => .{ .int = std.math.cast(u8, r.ops[0]) orelse return error.Unsupported },
                ids.type_pointer => .{ .pointer = .{ .pointee = try d.typeId(r.ops[0]), .space = @intCast(r.ops[1]) } },
                ids.type_array => .{ .array = .{ .len = @intCast(r.ops[0]), .elem = try d.typeId(r.ops[1]) } },
                ids.type_function => blk: {
                    if (r.ops.len < 2 or r.ops[0] != 0) return error.Unsupported;
                    const params = try d.a.alloc(TypeId, r.ops.len - 2);
                    for (params, r.ops[2..]) |*p, v| p.* = try d.typeId(v);
                    break :blk .{ .function = .{ .ret = try d.typeId(r.ops[1]), .params = params } };
                },
                else => return error.Unsupported,
            };
            try d.m.types.append(d.a, t);
        }
    }

    fn constants(d: *Decoder, items: []const bitcode.Item) Error!void {
        var cur: ?TypeId = null;
        const first = d.first_constant();
        for (items) |item| {
            if (item != .record) return error.Unsupported;
            const r = item.record;
            if (r.code == ids.cst_settype) {
                cur = try d.typeId(r.ops[0]);
                continue;
            }
            const t = cur orelse return error.Unsupported;
            const c: llvm.Constant = .{ .type = t, .value = switch (r.code) {
                ids.cst_integer => blk: {
                    const bits = d.m.types.items[t].int;
                    const v: u64 = @bitCast(llvm.unsignedVbr(r.ops[0]));
                    break :blk .{ .int = if (bits == 64) v else v & ((@as(u64, 1) << @intCast(bits)) - 1) };
                },
                ids.cst_float => .{ .float = @intCast(r.ops[0]) },
                ids.cst_undef => .undef,
                ids.cst_aggregate => blk: {
                    const elems = try d.a.alloc(u32, r.ops.len);
                    for (elems, r.ops) |*e, v| e.* = @intCast(v - first);
                    break :blk .{ .aggregate = elems };
                },
                else => return error.Unsupported,
            } };
            try d.m.constants.append(d.a, c);
        }
    }

    fn metadata(d: *Decoder, items: []const bitcode.Item) Error!void {
        var name: ?[]const u8 = null;
        for (items) |item| {
            if (item != .record) return error.Unsupported;
            const r = item.record;
            switch (r.code) {
                ids.md_string => try d.m.metadata.append(d.a, .{ .string = try d.text(r.ops) }),
                ids.md_value => try d.m.metadata.append(d.a, .{ .value = try d.global(r.ops[1]) }),
                ids.md_node => {
                    const elems = try d.a.alloc(?u32, r.ops.len);
                    for (elems, r.ops) |*e, v| e.* = if (v == 0) null else @intCast(v - 1);
                    try d.m.metadata.append(d.a, .{ .node = elems });
                },
                ids.md_name => name = try d.text(r.ops),
                ids.md_named_node => {
                    const nodes = try d.a.alloc(u32, r.ops.len);
                    for (nodes, r.ops) |*n, v| n.* = @intCast(v);
                    try d.m.named.append(d.a, .{ .name = name orelse return error.Unsupported, .nodes = nodes });
                    name = null;
                },
                else => return error.Unsupported,
            }
        }
    }

    fn function(d: *Decoder, items: []const bitcode.Item) Error!void {
        if (d.next_body >= d.defined.items.len) return error.Unsupported;
        const fi = d.defined.items[d.next_body];
        d.next_body += 1;
        const body = try d.a.create(llvm.Body);
        body.* = .{};
        const first = d.first_inst();
        // The type of every value id from `first` on, and its instruction.
        var id_types: std.ArrayList(TypeId) = .empty;
        var id_insts: std.ArrayList(u32) = .empty;
        var f: FnDecoder = .{ .d = d, .body = body, .first = first, .id_types = &id_types };
        var open = false;
        for (items) |item| {
            if (item != .record) return error.Unsupported;
            const r = item.record;
            if (r.code == ids.inst_declareblocks) {
                for (0..r.ops[0]) |_| try body.blocks.append(d.a, .{});
                f.block = 0;
                continue;
            }
            if (f.block >= body.blocks.items.len) return error.Unsupported;
            const in = try f.inst(r);
            const index: u32 = @intCast(body.insts.items.len);
            try body.insts.append(d.a, in);
            try body.blocks.items[f.block].insts.append(d.a, index);
            open = true;
            if (!d.m.isVoid(in.type)) {
                try id_types.append(d.a, in.type);
                try id_insts.append(d.a, index);
            }
            switch (in.op) {
                .br, .cond_br, .ret, .@"unreachable" => {
                    f.block += 1;
                    open = false;
                },
                else => {},
            }
        }
        if (open or f.block != body.blocks.items.len) return error.Unsupported;
        // Operands named instructions by absolute id; make them instruction indices.
        for (body.insts.items) |*in| try remap(d.a, &in.op, first, id_insts.items);
        d.m.functions.items[fi].body = body;
    }
};

fn remapValue(v: *Value, first: u32, insts: []const u32) Error!void {
    if (v.kind != .inst) return;
    const k = v.index - first;
    if (k >= insts.len) return error.Unsupported;
    v.index = insts[k];
}

/// Turns the absolute ids of `op`'s instruction operands into instruction indices.
fn remap(a: Allocator, op: *llvm.Op, first: u32, insts: []const u32) Error!void {
    switch (op.*) {
        .binop => |*x| {
            try remapValue(&x.lhs, first, insts);
            try remapValue(&x.rhs, first, insts);
        },
        .cast => |*x| try remapValue(&x.value, first, insts),
        .cmp => |*x| {
            try remapValue(&x.lhs, first, insts);
            try remapValue(&x.rhs, first, insts);
        },
        .select => |*x| {
            try remapValue(&x.cond, first, insts);
            try remapValue(&x.if_true, first, insts);
            try remapValue(&x.if_false, first, insts);
        },
        .phi => |incoming| {
            const copy = try a.dupe(llvm.Incoming, incoming);
            for (copy) |*e| try remapValue(&e.value, first, insts);
            op.* = .{ .phi = copy };
        },
        .alloca => |*x| try remapValue(&x.count, first, insts),
        .load => |*p| try remapValue(p, first, insts),
        .store => |*x| {
            try remapValue(&x.ptr, first, insts);
            try remapValue(&x.value, first, insts);
        },
        .atomicrmw => |*x| {
            try remapValue(&x.ptr, first, insts);
            try remapValue(&x.value, first, insts);
        },
        .cmpxchg => |*x| {
            try remapValue(&x.ptr, first, insts);
            try remapValue(&x.cmp, first, insts);
            try remapValue(&x.new, first, insts);
        },
        .gep => |*x| {
            try remapValue(&x.ptr, first, insts);
            const copy = try a.dupe(Value, x.indices);
            for (copy) |*v| try remapValue(v, first, insts);
            x.indices = copy;
        },
        .call => |*x| {
            const copy = try a.dupe(Value, x.args);
            for (copy) |*v| try remapValue(v, first, insts);
            x.args = copy;
        },
        .extractvalue => |*x| try remapValue(&x.agg, first, insts),
        .cond_br => |*x| try remapValue(&x.cond, first, insts),
        .ret => |*r| if (r.*) |*v| try remapValue(v, first, insts),
        .br, .@"unreachable" => {},
    }
}

const FnDecoder = struct {
    d: *Decoder,
    body: *llvm.Body,
    first: u32,
    id_types: *std.ArrayList(TypeId),
    block: usize = 0,
    /// The operand being read.
    at: usize = 0,
    ops: []const u64 = &.{},

    /// The id the next value gets.
    fn next(f: *const FnDecoder) u32 {
        return f.first + @as(u32, @intCast(f.id_types.items.len));
    }

    fn raw(f: *FnDecoder) Error!u64 {
        if (f.at >= f.ops.len) return error.Unsupported;
        f.at += 1;
        return f.ops[f.at - 1];
    }

    /// A value by absolute id; an instruction keeps its id until `remap`.
    fn byId(f: *FnDecoder, abs: u32) Error!Value {
        if (abs >= f.first) return Value.inst(abs);
        return f.d.global(abs);
    }

    fn typeOfId(f: *FnDecoder, abs: u32, explicit: ?TypeId) Error!TypeId {
        if (explicit) |t| return t;
        if (abs >= f.first) {
            const k = abs - f.first;
            if (k >= f.id_types.items.len) return error.Unsupported;
            return f.id_types.items[k];
        }
        return f.d.m.typeOf(null, try f.d.global(abs));
    }

    const Typed = struct { value: Value, type: TypeId };

    fn valueAndType(f: *FnDecoder) Error!Typed {
        const abs = f.next() -% @as(u32, @intCast(try f.raw()));
        const explicit: ?TypeId = if (abs >= f.next()) try f.d.typeId(try f.raw()) else null;
        return .{ .value = try f.byId(abs), .type = try f.typeOfId(abs, explicit) };
    }

    fn value(f: *FnDecoder) Error!Value {
        return f.byId(f.next() -% @as(u32, @intCast(try f.raw())));
    }

    fn boolType(f: *FnDecoder) Error!TypeId {
        return f.d.m.int(f.d.a, 1);
    }

    fn voidType(f: *FnDecoder) Error!TypeId {
        return f.d.m.intern(f.d.a, .void);
    }

    fn inst(f: *FnDecoder, r: bitcode.Record) Error!llvm.Inst {
        f.ops = r.ops;
        f.at = 0;
        const m = &f.d.m;
        const a = f.d.a;
        const in: llvm.Inst = switch (r.code) {
            ids.inst_binop => blk: {
                const lhs = try f.valueAndType();
                const rhs = try f.value();
                const code = std.enums.fromInt(llvm.BinOp, try f.raw()) orelse return error.Unsupported;
                break :blk .{ .op = .{ .binop = .{ .code = code, .lhs = lhs.value, .rhs = rhs } }, .type = lhs.type };
            },
            ids.inst_cast => blk: {
                const v = try f.valueAndType();
                const to = try f.d.typeId(try f.raw());
                const code = std.enums.fromInt(llvm.CastOp, try f.raw()) orelse return error.Unsupported;
                break :blk .{ .op = .{ .cast = .{ .code = code, .value = v.value } }, .type = to };
            },
            ids.inst_cmp2 => blk: {
                const lhs = try f.valueAndType();
                const rhs = try f.value();
                const pred = std.enums.fromInt(llvm.Pred, try f.raw()) orelse return error.Unsupported;
                break :blk .{ .op = .{ .cmp = .{ .pred = pred, .lhs = lhs.value, .rhs = rhs } }, .type = try f.boolType() };
            },
            ids.inst_vselect => blk: {
                const t = try f.valueAndType();
                const e = try f.value();
                const c = try f.valueAndType();
                break :blk .{ .op = .{ .select = .{ .cond = c.value, .if_true = t.value, .if_false = e } }, .type = t.type };
            },
            ids.inst_phi => blk: {
                const t = try f.d.typeId(try f.raw());
                if ((r.ops.len - 1) % 2 != 0) return error.Unsupported;
                const incoming = try a.alloc(llvm.Incoming, (r.ops.len - 1) / 2);
                for (incoming) |*e| {
                    const rel = llvm.unsignedVbr(try f.raw());
                    const abs: u32 = @intCast(@as(i64, f.next()) - rel);
                    e.* = .{ .value = try f.byId(abs), .block = @intCast(try f.raw()) };
                }
                break :blk .{ .op = .{ .phi = incoming }, .type = t };
            },
            ids.inst_alloca => blk: {
                const elem = try f.d.typeId(try f.raw());
                _ = try f.raw();
                const count = try f.d.global(try f.raw());
                if (try f.raw() != llvm.alignCode(llvm.alignOf(m, elem)) | ids.alloca_explicit_type) return error.Unsupported;
                break :blk .{ .op = .{ .alloca = .{ .elem = elem, .count = count } }, .type = try f.d.pointerTo(elem, 0) };
            },
            ids.inst_load => blk: {
                const p = try f.valueAndType();
                const t = try f.d.typeId(try f.raw());
                _ = try f.raw();
                _ = try f.raw();
                break :blk .{ .op = .{ .load = p.value }, .type = t };
            },
            ids.inst_store => blk: {
                const p = try f.valueAndType();
                const v = try f.valueAndType();
                _ = try f.raw();
                _ = try f.raw();
                break :blk .{ .op = .{ .store = .{ .ptr = p.value, .value = v.value } }, .type = try f.voidType() };
            },
            ids.inst_atomicrmw => blk: {
                const p = try f.valueAndType();
                const v = try f.value();
                const code = std.enums.fromInt(llvm.RmwOp, try f.raw()) orelse return error.Unsupported;
                if (try f.raw() != 0 or try f.raw() != ids.ordering_seq_cst or try f.raw() != ids.scope_cross_thread) return error.Unsupported;
                const pointee = switch (m.types.items[p.type]) {
                    .pointer => |pt| pt.pointee,
                    else => return error.Unsupported,
                };
                break :blk .{ .op = .{ .atomicrmw = .{ .code = code, .ptr = p.value, .value = v } }, .type = pointee };
            },
            ids.inst_cmpxchg => blk: {
                const p = try f.valueAndType();
                const cmp = try f.valueAndType();
                const new = try f.value();
                if (try f.raw() != 0 or try f.raw() != ids.ordering_seq_cst or try f.raw() != ids.scope_cross_thread or try f.raw() != ids.ordering_seq_cst or try f.raw() != 0) return error.Unsupported;
                // The struct of the value and whether it matched: the one `cmpxchg` types its result with.
                const i1_t = try f.boolType();
                var result: ?TypeId = null;
                for (m.types.items, 0..) |t, k| {
                    if (t == .@"struct" and t.@"struct".elems.len == 2 and t.@"struct".elems[0] == cmp.type and t.@"struct".elems[1] == i1_t and (std.mem.eql(u8, t.@"struct".name, llvm.cmpxchg_struct_name) or std.mem.eql(u8, t.@"struct".name, llvm.cmpxchg_struct_name_i64))) result = @intCast(k);
                }
                break :blk .{ .op = .{ .cmpxchg = .{ .ptr = p.value, .cmp = cmp.value, .new = new } }, .type = result orelse return error.Unsupported };
            },
            ids.inst_gep => blk: {
                _ = try f.raw();
                const base = try f.d.typeId(try f.raw());
                const p = try f.valueAndType();
                var indices: std.ArrayList(Value) = .empty;
                while (f.at < f.ops.len) try indices.append(a, (try f.valueAndType()).value);
                if (indices.items.len == 0 or m.types.items[p.type] != .pointer) return error.Unsupported;
                // The first index steps over the pointer, the others into arrays.
                var t = base;
                for (indices.items[1..]) |_| {
                    if (m.types.items[t] != .array) return error.Unsupported;
                    t = m.types.items[t].array.elem;
                }
                break :blk .{ .op = .{ .gep = .{ .base = base, .ptr = p.value, .indices = indices.items } }, .type = try f.d.pointerTo(t, m.types.items[p.type].pointer.space) };
            },
            ids.inst_extractval => blk: {
                const agg = try f.valueAndType();
                const index = try f.raw();
                const elems = switch (m.types.items[agg.type]) {
                    .@"struct" => |st| st.elems,
                    else => return error.Unsupported,
                };
                if (index >= elems.len) return error.Unsupported;
                break :blk .{ .op = .{ .extractvalue = .{ .agg = agg.value, .index = @intCast(index) } }, .type = elems[index] };
            },
            ids.inst_call => blk: {
                _ = try f.raw();
                if (try f.raw() != ids.call_explicit_type) return error.Unsupported;
                _ = try f.raw();
                const callee = try f.valueAndType();
                if (callee.value.kind != .function) return error.Unsupported;
                const fty = m.types.items[m.functions.items[callee.value.index].type].function;
                const args = try a.alloc(Value, f.ops.len - f.at);
                if (args.len != fty.params.len) return error.Unsupported;
                for (args) |*v| v.* = try f.value();
                break :blk .{ .op = .{ .call = .{ .callee = callee.value.index, .args = args } }, .type = fty.ret };
            },
            ids.inst_br => blk: {
                const target: u32 = @intCast(try f.raw());
                if (f.ops.len == 1) break :blk .{ .op = .{ .br = target }, .type = try f.voidType() };
                const other: u32 = @intCast(try f.raw());
                break :blk .{ .op = .{ .cond_br = .{ .cond = try f.value(), .then = target, .@"else" = other } }, .type = try f.voidType() };
            },
            ids.inst_ret => .{ .op = .{ .ret = if (f.ops.len == 0) null else (try f.valueAndType()).value }, .type = try f.voidType() },
            ids.inst_unreachable => .{ .op = .@"unreachable", .type = try f.voidType() },
            else => return error.Unsupported,
        };
        if (f.at != f.ops.len) return error.Unsupported;
        return in;
    }
};

const testing = std.testing;
const text = @import("text.zig");

/// A module with every type, constant, metadata and instruction kind `llvm.write` writes.
fn everything(a: Allocator) !llvm.Module {
    var m: llvm.Module = .{};
    const void_t = try m.intern(a, .void);
    const bool_t = try m.int(a, 1);
    const i8_t = try m.int(a, 8);
    const i32_t = try m.int(a, 32);
    const f32_t = try m.intern(a, .float);
    const arr = try m.intern(a, .{ .array = .{ .len = 4, .elem = i32_t } });
    const arr_ptr = try m.intern(a, .{ .pointer = .{ .pointee = arr, .space = 3 } });
    const i32_shared = try m.intern(a, .{ .pointer = .{ .pointee = i32_t, .space = 3 } });
    const farr = try m.intern(a, .{ .array = .{ .len = 2, .elem = f32_t } });
    const farr_ptr = try m.intern(a, .{ .pointer = .{ .pointee = farr, .space = 0 } });
    const f_ptr = try m.intern(a, .{ .pointer = .{ .pointee = f32_t, .space = 0 } });
    const main_t = try m.intern(a, .{ .function = .{ .ret = void_t, .params = &.{} } });
    const main_ptr = try m.intern(a, .{ .pointer = .{ .pointee = main_t, .space = 0 } });
    const op_t = try m.intern(a, .{ .function = .{ .ret = f32_t, .params = &.{ i32_t, i32_t, i32_t, i8_t, i32_t } } });
    const op_ptr = try m.intern(a, .{ .pointer = .{ .pointee = op_t, .space = 0 } });
    const i8_ptr = try m.intern(a, .{ .pointer = .{ .pointee = i8_t, .space = 0 } });
    const handle = try m.intern(a, .{ .@"struct" = .{ .name = "dx.types.Handle", .elems = &.{i8_ptr} } });
    const vec4 = try m.intern(a, .{ .vector = .{ .len = 4, .elem = f32_t } });
    const tex = try m.intern(a, .{ .@"struct" = .{ .name = "class.Texture2D<vector<float, 4> >", .elems = &.{vec4} } });
    const tex_ptr = try m.intern(a, .{ .pointer = .{ .pointee = tex, .space = 0 } });
    const ch_t = try m.intern(a, .{ .function = .{ .ret = handle, .params = &.{ i32_t, i8_t, i32_t, i32_t, bool_t } } });
    const ch_ptr = try m.intern(a, .{ .pointer = .{ .pointee = ch_t, .space = 0 } });
    _ = try m.intern(a, .metadata);
    try m.attr_sets.append(a, &.{ .nounwind, .readnone });
    try m.attr_sets.append(a, &.{ .nounwind, .readonly });
    const c4 = try m.constInt(a, i32_t, 4);
    const c0 = try m.constInt(a, i32_t, 0);
    const c1 = try m.constInt(a, i32_t, 1);
    const b0 = try m.constInt(a, i8_t, 0);
    const neg = try m.constInt(a, i32_t, @bitCast(@as(i64, -7)));
    _ = try m.constInt(a, bool_t, 1);
    const half = try m.constFloat(a, @bitCast(@as(f32, 0.5)));
    const u = try m.undef(a, i32_t);
    const agg = try m.constAggregate(a, arr, &.{ c0.index, c1.index, c4.index, neg.index });
    try m.globals.append(a, .{ .name = "w", .type = arr, .ptr_type = arr_ptr, .space = 3 });
    try m.globals.append(a, .{ .name = "k", .type = arr, .ptr_type = arr_ptr, .space = 3, .init = agg.index });
    try m.functions.append(a, .{ .name = "main", .type = main_t, .ptr_type = main_ptr });
    try m.functions.append(a, .{ .name = "dx.op.loadInput.f32", .type = op_t, .ptr_type = op_ptr, .attrs = 1 });
    try m.functions.append(a, .{ .name = "dx.op.createHandle", .type = ch_t, .ptr_type = ch_ptr, .attrs = 2 });
    const no = try m.constInt(a, bool_t, 0);
    const tex_undef = try m.undef(a, tex_ptr);
    const body = try a.create(llvm.Body);
    body.* = .{};
    const I = struct {
        fn add(b: *llvm.Body, al: Allocator, block: u32, in: llvm.Inst) !Value {
            try b.insts.append(al, in);
            const i: u32 = @intCast(b.insts.items.len - 1);
            try b.blocks.items[block].insts.append(al, i);
            return Value.inst(i);
        }
    };
    for (0..3) |_| try body.blocks.append(a, .{});
    const x = try I.add(body, a, 0, .{ .op = .{ .call = .{ .callee = 1, .args = try a.dupe(Value, &.{ c4, c0, c0, b0, u }) } }, .type = f32_t });
    const h = try I.add(body, a, 0, .{ .op = .{ .call = .{ .callee = 2, .args = try a.dupe(Value, &.{ c4, b0, c0, c1, no }) } }, .type = handle });
    _ = try I.add(body, a, 0, .{ .op = .{ .extractvalue = .{ .agg = h, .index = 0 } }, .type = i8_ptr });
    const y = try I.add(body, a, 0, .{ .op = .{ .binop = .{ .code = .add, .lhs = x, .rhs = half } }, .type = f32_t });
    const k = try I.add(body, a, 0, .{ .op = .{ .cast = .{ .code = .fptosi, .value = y } }, .type = i32_t });
    const lt = try I.add(body, a, 0, .{ .op = .{ .cmp = .{ .pred = .icmp_slt, .lhs = k, .rhs = neg } }, .type = bool_t });
    const s = try I.add(body, a, 0, .{ .op = .{ .select = .{ .cond = lt, .if_true = k, .if_false = c1 } }, .type = i32_t });
    const slot = try I.add(body, a, 0, .{ .op = .{ .alloca = .{ .elem = farr, .count = c1 } }, .type = farr_ptr });
    const el = try I.add(body, a, 0, .{ .op = .{ .gep = .{ .base = farr, .ptr = slot, .indices = try a.dupe(Value, &.{ c0, s }) } }, .type = f_ptr });
    _ = try I.add(body, a, 0, .{ .op = .{ .store = .{ .ptr = el, .value = y } }, .type = void_t });
    const sh = try I.add(body, a, 0, .{ .op = .{ .gep = .{ .base = arr, .ptr = .{ .kind = .global, .index = 0 }, .indices = try a.dupe(Value, &.{ c0, s }) } }, .type = i32_shared });
    _ = try I.add(body, a, 0, .{ .op = .{ .cond_br = .{ .cond = lt, .then = 1, .@"else" = 2 } }, .type = void_t });
    _ = try I.add(body, a, 1, .{ .op = .{ .br = 2 }, .type = void_t });
    // A phi whose operand from bb1 refers forward to the load after it.
    const phi_at: u32 = @intCast(body.insts.items.len);
    _ = try I.add(body, a, 2, .{ .op = .{ .phi = &.{} }, .type = i32_t });
    const ld = try I.add(body, a, 2, .{ .op = .{ .load = sh }, .type = i32_t });
    body.insts.items[phi_at].op = .{ .phi = try a.dupe(llvm.Incoming, &.{ .{ .value = c0, .block = 0 }, .{ .value = ld, .block = 1 } }) };
    _ = try I.add(body, a, 2, .{ .op = .{ .binop = .{ .code = .xor, .lhs = Value.inst(phi_at), .rhs = ld } }, .type = i32_t });
    _ = try I.add(body, a, 2, .{ .op = .@"unreachable", .type = void_t });
    m.functions.items[0].body = body;
    const s0 = try m.md(a, .{ .string = "cs" });
    const v0 = try m.md(a, .{ .value = c1 });
    const fv = try m.md(a, .{ .value = .{ .kind = .function, .index = 0 } });
    const n0 = try m.md(a, .{ .node = &.{ fv, s0, try m.md(a, .{ .value = tex_undef }), v0 } });
    try m.namedNode(a, "dx.entryPoints", &.{n0});
    return m;
}

test "a written module decodes to the same module, forward phi operands and every record kind included" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try everything(a);
    const bytes = try llvm.write(a, &m);
    const back = try decode(a, bytes);
    const want = try text.listing(a, &m);
    try testing.expectEqualStrings(want, try text.listing(a, &back));
    // The listing names what it shows.
    for ([_][]const u8{
        "@w = external addrspace(3) global [4 x i32], align 4",
        "@k = addrspace(3) global [4 x i32] [i32 0, i32 1, i32 4, i32 -7], align 4",
        "%dx.types.Handle = type { i8* }",
        "%\"class.Texture2D<vector<float, 4> >\" = type { <4 x float> }",
        "%0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)",
        "%1 = call %dx.types.Handle @dx.op.createHandle(i32 4, i8 0, i32 0, i32 1, i1 false)",
        "%2 = extractvalue %dx.types.Handle %1, 0",
        "fptosi float %3 to i32",
        "icmp slt i32 %4, -7",
        "phi i32 [ 0, bb0 ], [ %11, bb1 ]",
        "declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #1",
        "attributes #1 = { nounwind readonly }",
        "%\"class.Texture2D<vector<float, 4> >\"* undef",
        "declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0",
        "attributes #0 = { nounwind readnone }",
        "!4 = !{!2, !0, !3, !1}",
        "!dx.entryPoints = !{!4}",
    }) |line| {
        const found = std.mem.indexOf(u8, want, line) != null;
        if (!found) std.debug.print("{s}\nhas no {s}\n", .{ want, line });
        try testing.expect(found);
    }
    // Rewriting the decoded module gives the same bytes.
    try testing.expectEqualSlices(u8, bytes, try llvm.write(a, &back));
}

/// A record.
fn rec(code: u32, ops: []const u64) bitcode.Item {
    return .{ .record = .{ .code = code, .ops = ops } };
}

/// A block.
fn blk(id: u32, items: []const bitcode.Item) bitcode.Item {
    return .{ .block = .{ .id = id, .abbrev_width = 4, .items = items } };
}

test "records and blocks the writer never writes are refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const types = blk(ids.type_block, &.{ rec(ids.type_numentry, &.{3}), rec(ids.type_void, &.{}), rec(ids.type_function, &.{ 0, 0 }), rec(ids.type_integer, &.{32}) });
    const main_fn = rec(ids.module_function, &(.{ 1, 0, 0 } ++ @as([12]u64, @splat(0))));
    for ([_][]const bitcode.Item{
        &.{rec(99, &.{})},
        &.{blk(99, &.{})},
        &.{.{ .abbrev = .{ .ops = &.{ .{ .literal = 1 }, .{ .fixed = 8 } } } }},
        &.{blk(ids.type_block, &.{rec(99, &.{})})},
        &.{ types, blk(ids.constants_block, &.{ rec(ids.cst_settype, &.{2}), rec(99, &.{}) }) },
        &.{blk(ids.metadata_block, &.{rec(99, &.{})})},
        // A name for a constant, and for a value that does not exist.
        &.{ types, blk(ids.constants_block, &.{ rec(ids.cst_settype, &.{2}), rec(ids.cst_integer, &.{2}) }), blk(ids.value_symtab_block, &.{rec(ids.vst_entry, &.{ 0, 'x' })}) },
        &.{blk(ids.value_symtab_block, &.{rec(ids.vst_entry, &.{ 5, 'x' })})},
        &.{ types, main_fn, blk(ids.function_block, &.{ rec(ids.inst_declareblocks, &.{1}), rec(99, &.{}) }) },
        // A struct without a name, and a packed one.
        &.{blk(ids.type_block, &.{ rec(ids.type_numentry, &.{2}), rec(ids.type_integer, &.{32}), rec(ids.type_struct_named, &.{ 0, 0 }) })},
        &.{blk(ids.type_block, &.{ rec(ids.type_numentry, &.{2}), rec(ids.type_integer, &.{32}), rec(ids.type_struct_name, &.{'s'}), rec(ids.type_struct_named, &.{ 1, 0 }) })},
        // An extractvalue of an integer, and one past the end of a struct of one member.
        &.{ types, blk(ids.constants_block, &.{ rec(ids.cst_settype, &.{2}), rec(ids.cst_integer, &.{2}) }), main_fn, blk(ids.function_block, &.{ rec(ids.inst_declareblocks, &.{1}), rec(ids.inst_extractval, &.{ 1, 0 }) }) },
        &.{ blk(ids.type_block, &.{ rec(ids.type_numentry, &.{4}), rec(ids.type_void, &.{}), rec(ids.type_function, &.{ 0, 0 }), rec(ids.type_integer, &.{32}), rec(ids.type_struct_name, &.{'s'}), rec(ids.type_struct_named, &.{ 0, 2 }) }), blk(ids.constants_block, &.{ rec(ids.cst_settype, &.{3}), rec(ids.cst_undef, &.{}) }), main_fn, blk(ids.function_block, &.{ rec(ids.inst_declareblocks, &.{1}), rec(ids.inst_extractval, &.{ 1, 1 }) }) },
    }) |items| {
        const bytes = try bitcode.write(a, &.{blk(ids.module_block, items)});
        try testing.expectError(error.Unsupported, decode(a, bytes));
    }
}

test "streams the writer never writes are refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // DXC's own bitcode uses abbreviations.
    const container = @import("container.zig");
    const c = try container.parse(a, container.dxc_fixtures[0].bytes);
    try testing.expectError(error.Unsupported, decode(a, (try container.parseProgram(c.part("DXIL").?)).bitcode));
    try testing.expectError(error.BadMagic, decode(a, "nope"));
    const empty = try bitcode.write(a, &.{});
    try testing.expectError(error.Unsupported, decode(a, empty));
}
