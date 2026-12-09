//! The IR verifier: states and checks what the SPIR-V emitter relies on. `lower` output must pass it, and the tests run it after
//! every lowering.
//!
//! Module:
//! - Every type a global, constant, parameter, result, local or instruction names is concrete: no abstract type anywhere inside it,
//!   no reference type, no `invalid`; a pointer type only as an instruction's type (a parameter is never a pointer: the front end
//!   does not support `ptr` parameters).
//! - A constant's value has the shape of its type (scalar tags, composite lengths, matrix columns).
//! - A global has a binding exactly when its space is uniform, storage or handle; only a `private` one has an initializer, of its type.
//! - Functions are in dependency order (a call goes to a smaller id). An entry point's function is not called, `workgroup_size`
//!   is set exactly for compute with no zero component, `inputs` and `outputs` name existing parameters or members with their
//!   types, and `resources` are exactly the bound globals the instructions of its call tree refer to, in increasing order. Only a
//!   fragment entry point reaches a `discard`, an implicit-level `sample` or `fwidth`, and only a compute one a `barrier`.
//!
//! Functions:
//! - Every instruction is listed in exactly one block, and uses only instructions defined earlier in its own block or an
//!   enclosing one. A terminator (`break`, `continue`, `return`) is the last instruction of its block (`discard` is not one). `break` and
//!   `continue` are inside a loop's body (not its `continuing` block, unless a loop of its own encloses them).
//! - The body starts with one `param` instruction per parameter, in order, and has no other `param`. A function without a result
//!   ends with `return`.
//! - An instruction has a type exactly when it produces a value (a call of a function without a result produces none), and its
//!   operands have the types its `ir.Op` documents; `access` marks `spill` exactly for a dynamic index into an array or matrix value.
//! - WGSL's run-time guarantees are in the instructions: a dynamic `access` into a fixed-size array, vector or matrix is clamped
//!   (`min(index, count - 1)`) unless it goes through a pointer to `uniform` or `storage` memory; an integer `/` or `%` has a
//!   divisor that is a nonzero constant (not -1 for `i32`) or a `select`; a shift amount is a constant below 32 or `& 31`; a
//!   float to integer `convert` takes a `clamp` result; `arrayLength` takes a global or a member of a global.
//! - A `store` writes through a pointer that is not read-only, with a value of the pointee's type; `return` carries the result.
const std = @import("std");
const ir = @import("ir.zig");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const InstId = ir.InstId;

/// What is wrong with a module: where, and why.
pub const Violation = struct {
    func: ?ir.FuncId = null,
    inst: ?InstId = null,
    message: []const u8,

    /// Writes `fn#3 %7: message`-style text.
    pub fn format(v: Violation, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (v.func) |f| try w.print("fn#{d} ", .{f});
        if (v.inst) |i| try w.print("%{d} ", .{i});
        try w.writeAll(v.message);
    }
};

const Error = error{ OutOfMemory, Invalid };

/// Checks `m`; null when it is well formed. `gpa` is meant to be an arena: the scratch tables and the violation's message are not freed.
pub fn verify(gpa: Allocator, m: *const ir.Module) Allocator.Error!?Violation {
    var v: Verifier = .{ .gpa = gpa, .m = m, .pool = &m.types };
    v.run() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return v.violation,
    };
    return null;
}

const Context = struct { in_loop: bool };

const Verifier = struct {
    gpa: Allocator,
    m: *const ir.Module,
    pool: *const types.Pool,
    violation: Violation = .{ .message = "" },
    fi: ir.FuncId = 0,
    func: ?*const ir.Function = null,
    defined: []bool = &.{},
    listed: []bool = &.{},
    called: []bool = &.{},

    fn fail(v: *Verifier, comptime fmt: []const u8, args: anytype) Error {
        v.violation.message = try std.fmt.allocPrint(v.gpa, fmt, args);
        return error.Invalid;
    }

    fn require(v: *Verifier, ok: bool, comptime fmt: []const u8, args: anytype) Error!void {
        if (!ok) return v.fail(fmt, args);
    }

    fn at(v: *Verifier, id: InstId) void {
        v.violation.func = v.fi;
        v.violation.inst = id;
    }

    // ---- types ----

    /// A type an instruction, constant or global may have: concrete throughout. `ptr` allows pointers at the top.
    fn concrete(v: *Verifier, ty: TypeId, what: []const u8, ptr: bool) Error!void {
        try v.require(ty != .invalid and @backingInt(ty) < v.pool.list.items.len, "{s}: not a type", .{what});
        switch (v.pool.get(ty)) {
            .abstract_int, .abstract_float => return v.fail("{s}: abstract type", .{what}),
            .ref => return v.fail("{s}: reference type", .{what}),
            .ptr => |p| {
                try v.require(ptr, "{s}: pointer type", .{what});
                try v.concrete(p.store, what, false);
            },
            .vec => |t| try v.concrete(t.elem, what, false),
            .mat => |t| try v.concrete(t.elem, what, false),
            .array => |t| try v.concrete(t.elem, what, false),
            .@"struct" => |i| for (v.pool.structs.items[i].members) |member| try v.concrete(member.type, what, false),
            else => {},
        }
    }

    fn isConstructible(v: *Verifier, ty: TypeId) bool {
        return switch (v.pool.get(ty)) {
            .sampler, .texture_sampled, .texture_storage, .binding_array, .ptr, .ref => false,
            .array => |a| a.count != null and v.isConstructible(a.elem),
            .@"struct" => |i| for (v.pool.structs.items[i].members) |member| {
                if (!v.isConstructible(member.type)) break false;
            } else true,
            else => true,
        };
    }

    const Shape = struct { elem: TypeId, n: u8 };

    /// The component type and count of a scalar (1) or vector type.
    fn shapeOf(v: *Verifier, ty: TypeId) ?Shape {
        return switch (v.pool.get(ty)) {
            .bool, .i32, .u32, .f32, .f16, .i64, .u64 => .{ .elem = ty, .n = 1 },
            .vec => |t| .{ .elem = t.elem, .n = t.n },
            else => null,
        };
    }

    fn find(v: *Verifier, t: types.Type) ?TypeId {
        return v.pool.map.get(t);
    }

    fn vecOf(v: *Verifier, n: u8, elem: TypeId) ?TypeId {
        return if (n == 1) elem else v.find(.{ .vec = .{ .n = n, .elem = elem } });
    }

    fn isInt(ty: TypeId) bool {
        return ty == .i32 or ty == .u32 or ty == .i64 or ty == .u64;
    }

    fn isFloat(ty: TypeId) bool {
        return ty == .f32 or ty == .f16;
    }

    // ---- module ----

    fn run(v: *Verifier) Error!void {
        const m = v.m;
        for (m.constants, 0..) |c, i| {
            try v.concrete(c.type, "constant", false);
            try v.require(v.valueFits(c.type, c.value), "constant {d} does not have the shape of its type", .{i});
        }
        for (m.globals, 0..) |g, i| {
            try v.concrete(g.type, "global", false);
            const resource = g.space == .uniform or g.space == .storage or g.space == .handle;
            try v.require(resource == (g.binding != null), "global {d}: a binding exactly for resources", .{i});
            if (g.init) |c| {
                try v.require(g.space == .private and c < m.constants.len and m.constants[c].type == g.type, "global {d}: bad initializer", .{i});
            }
        }
        const called = try v.gpa.alloc(bool, m.functions.len);
        @memset(called, false);
        v.called = called;
        for (m.functions, 0..) |*f, i| {
            v.fi = @intCast(i);
            v.func = f;
            try v.function(f);
        }
        for (m.entry_points) |ep| try v.entryPoint(ep);
    }

    fn valueFits(v: *Verifier, ty: TypeId, val: ir.Value) bool {
        switch (v.pool.get(ty)) {
            .bool => return val == .bool,
            .i32 => return val == .i32,
            .u32 => return val == .u32,
            .i64 => return val == .i64,
            .u64 => return val == .u64,
            .f32 => return val == .f32,
            .f16 => return val == .f16,
            .vec => |t| return v.partsFit(val, t.n, .{ .type = t.elem }),
            .mat => |t| return v.partsFit(val, t.cols, .{ .column = .{ .n = t.rows, .elem = t.elem } }),
            .array => |t| return t.count != null and v.partsFit(val, t.count.?, .{ .type = t.elem }),
            .@"struct" => |i| {
                const members = v.pool.structs.items[i].members;
                if (val != .composite or val.composite.len != members.len) return false;
                for (members, val.composite) |member, part| if (!v.valueFits(member.type, part)) return false;
                return true;
            },
            else => return false,
        }
    }

    /// What the parts of a composite value are: values of a type, or the columns of a matrix (vectors that need not be
    /// types of the pool).
    const Parts = union(enum) { type: TypeId, column: struct { n: u8, elem: TypeId } };

    fn partFits(v: *Verifier, parts: Parts, val: ir.Value) bool {
        return switch (parts) {
            .type => |t| v.valueFits(t, val),
            .column => |c| v.partsFit(val, c.n, .{ .type = c.elem }),
        };
    }

    fn partsFit(v: *Verifier, val: ir.Value, count: u32, parts: Parts) bool {
        if (val != .composite and val != .splat) return false;
        if (val.count() != count) return false;
        return switch (val) {
            .splat => |s| v.partFits(parts, s.elem.*),
            else => for (val.composite) |part| {
                if (!v.partFits(parts, part)) break false;
            } else true,
        };
    }

    fn entryPoint(v: *Verifier, ep: ir.EntryPoint) Error!void {
        const m = v.m;
        try v.require(ep.function < m.functions.len, "entry point {s}: no such function", .{ep.name});
        const f = &m.functions[ep.function];
        try v.require(!v.called[ep.function], "entry point {s} is called", .{ep.name});
        try v.require((ep.stage == .compute) == (ep.workgroup_size != null), "entry point {s}: workgroup_size exactly for compute", .{ep.name});
        if (ep.workgroup_size) |s| try v.require(s[0] > 0 and s[1] > 0 and s[2] > 0, "entry point {s}: empty workgroup", .{ep.name});
        for ([_][]const ir.Io{ ep.inputs, ep.outputs }, 0..) |list, direction| {
            for (list) |io| {
                const whole = if (io.param) |p| blk: {
                    try v.require(direction == 0 and p < f.params.len, "entry point {s}: io names a missing parameter", .{ep.name});
                    break :blk f.params[p].type;
                } else blk: {
                    try v.require(direction == 1 and f.result != null, "entry point {s}: io names a missing result", .{ep.name});
                    break :blk f.result.?;
                };
                var ty = whole;
                if (io.member) |k| {
                    try v.require(v.pool.get(whole) == .@"struct" and k < v.pool.structInfo(whole).members.len, "entry point {s}: io names a missing member", .{ep.name});
                    ty = v.pool.structInfo(whole).members[k].type;
                }
                try v.require(io.type == ty, "entry point {s}: io type differs from the declared one", .{ep.name});
            }
        }
        var prev: ?ir.GlobalId = null;
        for (ep.resources) |g| {
            try v.require(g < m.globals.len and m.globals[g].binding != null, "entry point {s}: resource is not a bound global", .{ep.name});
            try v.require(prev == null or prev.? < g, "entry point {s}: resources not in increasing order", .{ep.name});
            prev = g;
        }
        // The resources are the bound globals the call tree refers to, and a vertex or compute shader reaches no fragment-only operation.
        const reach = try v.gpa.alloc(bool, m.functions.len);
        @memset(reach, false);
        reach[ep.function] = true;
        const used = try v.gpa.alloc(bool, m.globals.len);
        @memset(used, false);
        var fi: usize = ep.function + 1;
        while (fi > 0) {
            fi -= 1;
            if (!reach[fi]) continue;
            for (m.functions[fi].insts) |inst| {
                switch (inst.op) {
                    .call => |c| reach[c.func] = true,
                    .global_ptr => |g| used[g] = true,
                    else => {},
                }
                const fragment_only = switch (inst.op) {
                    .discard => true,
                    .sample => |s| s.level == .auto,
                    .builtin => |b| b.fn_ == .fwidth,
                    else => false,
                };
                try v.require(!fragment_only or ep.stage == .fragment, "entry point {s}: only a fragment shader may discard, sample with an implicit level or take derivatives", .{ep.name});
                try v.require(inst.op != .barrier or ep.stage == .compute, "entry point {s}: only a compute shader may wait at a barrier", .{ep.name});
                try v.require(inst.op != .subgroup or ep.stage != .vertex, "entry point {s}: a vertex shader has no subgroup operations", .{ep.name});
            }
        }
        var expected: std.ArrayList(ir.GlobalId) = .empty;
        for (used, m.globals, 0..) |u, g, i| if (u and g.binding != null) try expected.append(v.gpa, @intCast(i));
        try v.require(std.mem.eql(ir.GlobalId, expected.items, ep.resources), "entry point {s}: resources are not exactly the bound globals its call tree uses", .{ep.name});
    }

    // ---- functions ----

    fn function(v: *Verifier, f: *const ir.Function) Error!void {
        for (f.params) |p| try v.concrete(p.type, "parameter", false);
        if (f.result) |r| try v.concrete(r, "result", false);
        for (f.locals) |l| {
            try v.concrete(l.type, "local", false);
            try v.require(v.isConstructible(l.type), "local {s} is not constructible", .{l.name});
        }
        v.defined = try v.gpa.alloc(bool, f.insts.len);
        v.listed = try v.gpa.alloc(bool, f.insts.len);
        @memset(v.defined, false);
        @memset(v.listed, false);
        try v.block(f.body, .{ .in_loop = false }, true);
        for (v.listed, 0..) |listed, i| {
            v.at(@intCast(i));
            try v.require(listed, "instruction is in no block", .{});
        }
        v.violation.inst = null;
        if (f.result == null) {
            try v.require(f.body.len > 0, "a function without a result ends with return or discard", .{});
            const last = f.insts[f.body[f.body.len - 1]].op;
            try v.require(last == .return_, "a function without a result ends with return", .{});
        }
    }

    fn block(v: *Verifier, b: ir.Block, ctx: Context, top: bool) Error!void {
        const f = v.func.?;
        var params: u32 = 0;
        for (b, 0..) |id, pos| {
            v.at(id);
            try v.require(id < f.insts.len, "instruction id out of range", .{});
            try v.require(!v.listed[id], "instruction listed twice", .{});
            v.listed[id] = true;
            const inst = f.insts[id];
            try v.require(inst.op.isStatement() or inst.op == .call or inst.type != null, "a value without a type", .{});
            try v.require(!inst.op.isStatement() or inst.type == null, "a statement with a type", .{});
            try v.require(!inst.op.isTerminator() or pos + 1 == b.len, "instructions after a terminator", .{});
            if (inst.type) |t| try v.concrete(t, "instruction", true);
            if (inst.op == .param) {
                try v.require(top and params == pos and inst.op.param == params, "param instructions: one per parameter, first in the body, in order", .{});
                params += 1;
            }
            try v.checkInst(inst, ctx);
            v.defined[id] = true;
        }
        if (top) {
            v.violation.inst = null;
            try v.require(params == f.params.len, "the body must start with one param per parameter", .{});
        }
        // What the block defined is not visible after it.
        for (b) |id| v.defined[id] = false;
    }

    /// The type of the value `id`, which must be defined here.
    fn use(v: *Verifier, id: InstId) Error!TypeId {
        try v.require(id < v.func.?.insts.len and v.defined[id], "operand %{d} is not defined here", .{id});
        return v.func.?.insts[id].type orelse v.fail("operand %{d} has no value", .{id});
    }

    fn uses(v: *Verifier, ids: []const InstId) Error!void {
        for (ids) |id| _ = try v.use(id);
    }

    fn checkInst(v: *Verifier, in: ir.Inst, ctx: Context) Error!void {
        const m = v.m;
        const pool = v.pool;
        switch (in.op) {
            .constant => |c| try v.require(c < m.constants.len and m.constants[c].type == in.type.?, "constant: bad id or type", .{}),
            .param => |p| try v.require(p < v.func.?.params.len and v.func.?.params[p].type == in.type.?, "param: bad index or type", .{}),
            .global_ptr => |g| {
                try v.require(g < m.globals.len, "global_ptr: no such global", .{});
                const gl = m.globals[g];
                try v.require(v.find(.{ .ptr = .{ .space = gl.space, .store = gl.type, .access = gl.access } }) == in.type.?, "global_ptr: type is not the global's pointer type", .{});
            },
            .local_ptr => |l| {
                try v.require(l < v.func.?.locals.len, "local_ptr: no such local", .{});
                try v.require(v.find(.{ .ptr = .{ .space = .function, .store = v.func.?.locals[l].type, .access = .read_write } }) == in.type.?, "local_ptr: type is not the local's pointer type", .{});
            },
            .load => |p| {
                const pt = try v.use(p);
                try v.require(pool.get(pt) == .ptr and pool.get(pt).ptr.store == in.type.?, "load: operand is not a pointer to the result type", .{});
            },
            .access => |a| {
                const base = try v.use(a.base);
                try v.require(isInt(try v.use(a.index)), "access: index is not i32 or u32", .{});
                const part = try v.partOf(base, null, in.type.?);
                try v.require(a.spill == (pool.get(base) != .ptr and part.spills), "access: spill must be set exactly for an array or matrix value", .{});
                const through = if (pool.get(base) == .ptr) pool.get(base).ptr.space else .function;
                const buffer = through == .uniform or through == .storage;
                if (part.count != null and !buffer) try v.require(v.isClampTo(a.index, part.count.? - 1), "access: a dynamic index outside buffer memory must be clamped with min(index, count - 1)", .{});
            },
            .access_const => |a| _ = try v.partOf(try v.use(a.base), a.index, in.type.?),
            .swizzle => |s| {
                const base = try v.use(s.base);
                try v.require(pool.get(base) == .vec and s.n >= 2 and s.n <= 4, "swizzle: needs a vector base and two to four components", .{});
                const vt = pool.get(base).vec;
                for (s.comps[0..s.n]) |c| try v.require(c < vt.n, "swizzle: component out of range", .{});
                try v.require(v.vecOf(s.n, vt.elem) == in.type.?, "swizzle: wrong result type", .{});
            },
            .splat => |a| {
                const shape = v.shapeOf(try v.use(a));
                try v.require(shape != null and shape.?.n == 1 and pool.get(in.type.?) == .vec and pool.get(in.type.?).vec.elem == shape.?.elem, "splat: needs a scalar and a vector of it", .{});
            },
            .compose => |parts| try v.compose(parts, in.type.?),
            .convert => |a| {
                const from = v.shapeOf(try v.use(a)) orelse return v.fail("convert: operand is not a scalar or vector", .{});
                const to = v.shapeOf(in.type.?) orelse return v.fail("convert: result is not a scalar or vector", .{});
                try v.require(from.n == to.n and from.elem != to.elem, "convert: needs the same size and a different component type", .{});
                try v.require(from.elem != .f16 or !isInt(to.elem), "convert: an f16 becomes an integer through f32", .{});
                if (from.elem == .f32 and isInt(to.elem)) {
                    const operand = v.func.?.insts[a].op;
                    try v.require(operand == .builtin and operand.builtin.fn_ == .clamp, "convert: a float to integer conversion takes a clamped operand", .{});
                }
            },
            .unary => |u| {
                const t = try v.use(u.arg);
                try v.require(t == in.type.?, "unary: result type differs from the operand's", .{});
                const shape = v.shapeOf(t) orelse return v.fail("unary: operand is not a scalar or vector", .{});
                const ok = switch (u.op) {
                    .neg => shape.elem == .i32 or shape.elem == .i64 or isFloat(shape.elem),
                    .not => shape.elem == .bool,
                    .complement => isInt(shape.elem),
                };
                try v.require(ok, "unary: operator does not apply to the operand type", .{});
            },
            .binary => |b| {
                try v.binary(b.op, try v.use(b.lhs), try v.use(b.rhs), in.type.?);
                try v.guards(b.op, if (v.shapeOf(try v.use(b.lhs))) |shape| shape.elem else .f32, b.rhs);
            },
            .select => |s| {
                const cond = try v.use(s.cond);
                const yes = try v.use(s.if_true);
                const no = try v.use(s.if_false);
                const values = v.shapeOf(yes) orelse return v.fail("select: values are not scalars or vectors", .{});
                try v.require(yes == no and yes == in.type.?, "select: values and result must have one type", .{});
                try v.require(v.vecOf(values.n, .bool) == cond, "select: the condition is a bool of the values' shape", .{});
            },
            .builtin => |b| try v.builtinCall(b.fn_, b.args, in.type.?),
            .sample => |s| {
                const tex = try v.use(s.texture);
                try v.require(pool.get(tex) == .texture_sampled and pool.get(tex).texture_sampled == .f32, "sample: needs a texture_2d<f32>", .{});
                try v.require(try v.use(s.sampler) == .sampler, "sample: needs a sampler", .{});
                try v.require(try v.use(s.coords) == v.find(.{ .vec = .{ .n = 2, .elem = .f32 } }), "sample: coordinates are vec2<f32>", .{});
                switch (s.level) {
                    .auto => {},
                    .lod => |l| try v.require(try v.use(l) == .f32, "sample: the level is f32", .{}),
                }
                if (s.offset) |o| {
                    try v.require(o < m.constants.len and m.constants[o].type == v.find(.{ .vec = .{ .n = 2, .elem = .i32 } }), "sample: the offset is a constant vec2<i32>", .{});
                }
                try v.require(in.type.? == v.find(.{ .vec = .{ .n = 4, .elem = .f32 } }), "sample: the result is vec4<f32>", .{});
            },
            .load_texel => |l| {
                const tex = pool.get(try v.use(l.texture));
                try v.require(tex == .texture_sampled or tex == .texture_storage, "load_texel: needs a texture", .{});
                try v.coords2(l.coords);
                try v.require((tex == .texture_sampled) == (l.level != null), "load_texel: a level exactly for sampled textures", .{});
                if (l.level) |lv| try v.require(isInt(try v.use(lv)), "load_texel: the level is i32 or u32", .{});
                try v.require(pool.get(in.type.?) == .vec and pool.get(in.type.?).vec.n == 4, "load_texel: the result is a vec4", .{});
            },
            .store_texel => |s| {
                try v.require(pool.get(try v.use(s.texture)) == .texture_storage, "store_texel: needs a storage texture", .{});
                try v.coords2(s.coords);
                const texel = pool.get(try v.use(s.value));
                try v.require(texel == .vec and texel.vec.n == 4, "store_texel: the texel is a vec4", .{});
            },
            .dimensions => |d| {
                const tex = pool.get(try v.use(d.texture));
                try v.require(tex == .texture_sampled or tex == .texture_storage, "dimensions: needs a texture", .{});
                try v.require(tex == .texture_sampled or d.level == null, "dimensions: a level only for sampled textures", .{});
                if (d.level) |lv| try v.require(isInt(try v.use(lv)), "dimensions: the level is i32 or u32", .{});
                try v.require(in.type.? == v.find(.{ .vec = .{ .n = 2, .elem = .u32 } }), "dimensions: the result is vec2<u32>", .{});
            },
            .call => |c| {
                try v.require(c.func < v.fi, "call: the callee must have a smaller function id", .{});
                v.called[c.func] = true;
                const callee = m.functions[c.func];
                try v.require(c.args.len == callee.params.len, "call: wrong number of arguments", .{});
                for (c.args, callee.params) |a, p| try v.require(try v.use(a) == p.type, "call: argument type differs from the parameter's", .{});
                try v.require(in.type == callee.result, "call: type differs from the callee's result", .{});
            },
            .store => |s| {
                const pt = pool.get(try v.use(s.ptr));
                try v.require(pt == .ptr and pt.ptr.access != .read and try v.use(s.value) == pt.ptr.store, "store: needs a writable pointer and a value of its pointee type", .{});
            },
            .if_ => |i| {
                try v.require(try v.use(i.cond) == .bool, "if: the condition is a bool", .{});
                try v.block(i.then, ctx, false);
                try v.block(i.else_, ctx, false);
            },
            .loop => |l| {
                try v.block(l.body, .{ .in_loop = true }, false);
                try v.block(l.continuing, .{ .in_loop = false }, false);
            },
            .break_, .continue_ => try v.require(ctx.in_loop, "break or continue outside a loop body", .{}),
            .return_ => |r| {
                const want = v.func.?.result;
                try v.require((r == null) == (want == null), "return: a value exactly for a function with a result", .{});
                if (r) |value| try v.require(try v.use(value) == want.?, "return: value type differs from the result", .{});
            },
            .discard, .barrier => {},
            .subgroup => |s| try v.subgroupCall(s.op, s.args, in.type.?),
            .atomic => |a| {
                const pt = pool.get(try v.use(a.ptr));
                try v.require(pt == .ptr and pt.ptr.access == .read_write and (pt.ptr.space == .workgroup or pt.ptr.space == .storage) and pool.get(pt.ptr.store) == .atomic, "atomic: needs a pointer to an atomic in workgroup or storage memory", .{});
                const elem = pool.get(pt.ptr.store).atomic;
                const wants: usize = switch (a.op) {
                    .load => 0,
                    .compare_exchange => 2,
                    else => 1,
                };
                try v.require(a.args.len == wants, "atomic: wrong number of operands", .{});
                for (a.args) |x| try v.require(try v.use(x) == elem, "atomic: an operand has the atomic's type", .{});
                try v.require((in.type == null) == (a.op == .store) and (a.op == .store or in.type.? == elem), "atomic: the result is the atomic's type, none for a store", .{});
            },
        }
    }

    /// The operands and result of a subgroup or quad operation, as `ir.SubgroupOp` documents them.
    fn subgroupCall(v: *Verifier, op: ir.SubgroupOp, args: []const InstId, result: TypeId) Error!void {
        const wants: usize = switch (op) {
            .elect => 0,
            .broadcast, .shuffle, .shuffle_xor, .shuffle_up, .shuffle_down, .quad_broadcast => 2,
            else => 1,
        };
        try v.require(args.len == wants, "subgroup: wrong number of operands", .{});
        switch (op) {
            .elect => try v.require(result == .bool, "subgroup: elect gives a bool", .{}),
            .all, .any => try v.require(try v.use(args[0]) == .bool and result == .bool, "subgroup: all and any take and give a bool", .{}),
            .ballot => try v.require(try v.use(args[0]) == .bool and result == v.find(.{ .vec = .{ .n = 4, .elem = .u32 } }), "subgroup: ballot takes a bool and gives a vec4<u32>", .{}),
            else => {
                const t = try v.use(args[0]);
                const shape = v.shapeOf(t) orelse return v.fail("subgroup: the value is a scalar or vector", .{});
                try v.require(t == result and shape.elem != .bool, "subgroup: the result has the value's numeric type", .{});
                const bitwise = op == .bit_and or op == .bit_or or op == .bit_xor;
                try v.require(!bitwise or isInt(shape.elem), "subgroup: a bitwise reduction takes integers", .{});
                if (wants == 2) {
                    try v.require(isInt(try v.use(args[1])), "subgroup: the lane is an i32 or u32", .{});
                    const constant_lane = op == .broadcast or op == .quad_broadcast;
                    try v.require(!constant_lane or v.func.?.insts[args[1]].op == .constant, "subgroup: a broadcast's lane is a constant", .{});
                }
            },
        }
    }

    fn coords2(v: *Verifier, id: InstId) Error!void {
        const t = v.pool.get(try v.use(id));
        try v.require(t == .vec and t.vec.n == 2 and isInt(t.vec.elem), "texel coordinates are a vec2 of i32 or u32", .{});
    }

    const Part = struct { spills: bool, count: ?u32 };

    /// Checks the type `result` of indexing a pointer or value of type `base` (`index` null: a dynamic index; else a constant).
    fn partOf(v: *Verifier, base: TypeId, index: ?u32, result: TypeId) Error!Part {
        const pool = v.pool;
        const through = if (pool.get(base) == .ptr) pool.get(base).ptr else null;
        const store = if (through) |p| p.store else base;
        var count: ?u32 = null;
        var elem: TypeId = undefined;
        var spills = false;
        switch (pool.get(store)) {
            .array => |a| {
                count = a.count;
                elem = a.elem;
                spills = true;
            },
            .binding_array => |a| {
                count = a.count;
                elem = a.elem;
                spills = true;
            },
            .vec => |a| {
                count = a.n;
                elem = a.elem;
            },
            .mat => |a| {
                count = a.cols;
                elem = v.find(.{ .vec = .{ .n = a.rows, .elem = a.elem } }) orelse return v.fail("access: a matrix without its column type", .{});
                spills = true;
            },
            .@"struct" => {
                const members = pool.structInfo(store).members;
                try v.require(index != null and index.? < members.len, "access: a struct needs an in-range constant member index", .{});
                elem = members[index.?].type;
            },
            else => return v.fail("access: the base is not a composite", .{}),
        }
        if (index != null and count != null) try v.require(index.? < count.?, "access_const: index out of range", .{});
        const want = if (through) |p| v.find(.{ .ptr = .{ .space = p.space, .store = elem, .access = p.access } }) else elem;
        try v.require(want == result, "access: wrong result type", .{});
        return .{ .spills = spills, .count = count };
    }

    fn compose(v: *Verifier, parts: []const InstId, ty: TypeId) Error!void {
        const pool = v.pool;
        switch (pool.get(ty)) {
            .vec => |t| {
                var n: u32 = 0;
                for (parts) |p| {
                    const s = v.shapeOf(try v.use(p)) orelse return v.fail("compose: a vector part is not a scalar or vector", .{});
                    try v.require(s.elem == t.elem, "compose: a vector part has another component type", .{});
                    n += s.n;
                }
                try v.require(n == t.n and parts.len > 1, "compose: a vector needs {d} components from at least two parts", .{t.n});
            },
            .mat => |t| {
                try v.require(parts.len == t.cols, "compose: a matrix needs its columns", .{});
                for (parts) |p| try v.require(try v.use(p) == v.find(.{ .vec = .{ .n = t.rows, .elem = t.elem } }), "compose: a matrix part is not a column", .{});
            },
            .array => |t| {
                try v.require(t.count != null and parts.len == t.count.?, "compose: an array needs all its elements", .{});
                for (parts) |p| try v.require(try v.use(p) == t.elem, "compose: an element of the wrong type", .{});
            },
            .@"struct" => {
                const members = pool.structInfo(ty).members;
                try v.require(parts.len == members.len, "compose: a struct needs all its members", .{});
                for (parts, members) |p, member| try v.require(try v.use(p) == member.type, "compose: a member of the wrong type", .{});
            },
            else => return v.fail("compose: cannot build this type", .{}),
        }
    }

    fn binary(v: *Verifier, op: ir.BinaryOp, l: TypeId, r: TypeId, result: TypeId) Error!void {
        const pool = v.pool;
        const ls = v.shapeOf(l);
        const rs = v.shapeOf(r);
        switch (op) {
            .shl, .shr => {
                try v.require(ls != null and rs != null and isInt(ls.?.elem) and rs.?.elem == .u32 and ls.?.n == rs.?.n and result == l, "shift: integer operand, u32 amount of the same size", .{});
                return;
            },
            .eq, .ne, .lt, .le, .gt, .ge => {
                try v.require(l == r and ls != null, "comparison: operands of one scalar or vector type", .{});
                try v.require(ls.?.elem != .bool or op == .eq or op == .ne, "comparison: bools only compare for equality", .{});
                try v.require(result == v.vecOf(ls.?.n, .bool), "comparison: the result is a bool of the operands' shape", .{});
                return;
            },
            .bit_and, .bit_or, .bit_xor => {
                try v.require(l == r and l == result and ls != null and (isInt(ls.?.elem) or (ls.?.elem == .bool and op != .bit_xor)), "bitwise: operands and result of one integer (or bool) type", .{});
                return;
            },
            .add, .sub, .mul, .div, .rem => {},
        }
        if (l == r and l == result) {
            const numeric = if (ls) |s| s.elem != .bool else pool.get(l) == .mat and (op == .add or op == .sub or op == .mul);
            try v.require(numeric, "arithmetic: operands are numbers", .{});
            return;
        }
        // The products that mix shapes.
        try v.require(op == .mul, "arithmetic: operands and result must have one type", .{});
        const lt = pool.get(l);
        const rt = pool.get(r);
        const want: ?TypeId = switch (lt) {
            .mat => |a| switch (rt) {
                .vec => |b| if (a.cols == b.n) v.vecOf(a.rows, a.elem) else null,
                .mat => |b| if (a.cols == b.rows) v.find(.{ .mat = .{ .cols = b.cols, .rows = a.rows, .elem = a.elem } }) else null,
                .f32, .f16 => if (r == a.elem) l else null,
                else => null,
            },
            .vec => |a| switch (rt) {
                .mat => |b| if (a.n == b.rows) v.vecOf(b.cols, a.elem) else null,
                else => null,
            },
            .f32, .f16 => if (rt == .mat and rt.mat.elem == l) r else null,
            else => null,
        };
        try v.require(want != null and want.? == result, "product: not a matrix product of these operands", .{});
    }

    /// The scalar a constant instruction (or a splat of one) holds.
    fn constScalar(v: *Verifier, id: InstId) ?ir.Value {
        var in = v.func.?.insts[id];
        if (in.op == .splat) in = v.func.?.insts[in.op.splat];
        if (in.op != .constant) return null;
        const value = v.m.constants[in.op.constant].value;
        return if (value == .splat) value.splat.elem.* else value;
    }

    /// Whether the instruction is `min(u32 index, count)` with a constant `count`.
    fn isClampTo(v: *Verifier, id: InstId, max: u32) bool {
        const in = v.func.?.insts[id];
        if (in.op != .builtin or in.op.builtin.fn_ != .min or in.op.builtin.args.len != 2) return false;
        const limit = v.constScalar(in.op.builtin.args[1]) orelse return false;
        return limit == .u32 and limit.u32 == max and v.func.?.insts[in.op.builtin.args[0]].type.? == .u32;
    }

    /// What lowering guarantees about the right operand of an integer `/` or `%` and of a shift, whose left operand has the
    /// component type `lhs_elem`: a shift amount is reduced modulo the bit width of that type.
    fn guards(v: *Verifier, op: ir.BinaryOp, lhs_elem: TypeId, rhs: InstId) Error!void {
        const in = v.func.?.insts[rhs];
        switch (op) {
            .div, .rem => {
                const elem = v.shapeOf(in.type.?).?.elem;
                if (isFloat(elem)) return;
                const safe = in.op == .select or if (v.constScalar(rhs)) |c| switch (c) {
                    .i32 => |x| x != 0 and x != -1,
                    .u32 => |x| x != 0,
                    .i64 => |x| x != 0 and x != -1,
                    .u64 => |x| x != 0,
                    else => false,
                } else false;
                try v.require(safe, "{s}: the divisor must be a safe constant or a select", .{@tagName(op)});
            },
            .shl, .shr => {
                const bits: u32 = if (lhs_elem == .i64 or lhs_elem == .u64) 64 else 32;
                const masked = in.op == .binary and in.op.binary.op == .bit_and and if (v.constScalar(in.op.binary.rhs)) |c| c == .u32 and c.u32 == bits - 1 else false;
                const small = if (v.constScalar(rhs)) |c| c == .u32 and c.u32 < bits else false;
                try v.require(masked or small, "{s}: the amount must be masked with {d} or a constant below {d}", .{ @tagName(op), bits - 1, bits });
            },
            else => {},
        }
    }

    fn arity(f: ir.BuiltinFn) usize {
        return switch (f) {
            .abs, .cos, .cosh, .exp, .floor, .fract, .fwidth, .inverseSqrt, .length, .log, .normalize, .round, .sin, .sqrt, .arrayLength => 1,
            .atan2, .cross, .dot, .max, .min, .pow, .reflect, .step => 2,
            .clamp, .mix, .smoothstep => 3,
        };
    }

    fn builtinCall(v: *Verifier, f: ir.BuiltinFn, args: []const InstId, result: TypeId) Error!void {
        const pool = v.pool;
        try v.require(args.len == arity(f), "builtin {s}: wrong number of arguments", .{@tagName(f)});
        const first = try v.use(args[0]);
        if (f == .arrayLength) {
            const p = pool.get(first);
            try v.require(p == .ptr and p.ptr.space == .storage and pool.get(p.ptr.store) == .array and pool.get(p.ptr.store).array.count == null and result == .u32, "arrayLength: a pointer to a runtime-sized storage array, result u32", .{});
            const target = v.func.?.insts[args[0]].op;
            const root = if (target == .access_const) v.func.?.insts[target.access_const.base].op else target;
            try v.require(root == .global_ptr, "arrayLength: the array is a global or a member of a global", .{});
            return;
        }
        for (args[1..]) |a| try v.require(try v.use(a) == first, "builtin {s}: arguments of one type", .{@tagName(f)});
        const shape = v.shapeOf(first) orelse return v.fail("builtin {s}: arguments are scalars or vectors", .{@tagName(f)});
        try v.require(shape.elem != .bool, "builtin {s}: not for bools", .{@tagName(f)});
        const want: ?TypeId = switch (f) {
            .dot, .length => shape.elem,
            .cross => if (shape.n == 3) first else null,
            .normalize, .reflect => if (shape.n >= 2) first else null,
            else => first,
        };
        try v.require(want != null and want.? == result, "builtin {s}: wrong result type", .{@tagName(f)});
    }
};
