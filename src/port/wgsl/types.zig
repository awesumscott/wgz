//! WGSL types: an interned pool (`TypeId` is an index; equal types have equal ids), the conversion rank and
//! concretization of the abstract numeric types, and `name`, which prints types the way Tint does in messages
//! (`vec3<f32>`, `mat2x3<f32>`, `abstract-float`, `array<f32, 4>`, `ref<function, i32, read_write>`).
//!
//! Layout (`alignOf`, `sizeOf`, `stride`) follows the spec's "Memory Layout": host-shareable types only, `@align` and `@size`
//! already applied to struct members (the interface checks set them, `setStructLayout`). Sizes are `u64` so that a huge
//! array reports its size instead of overflowing.
const std = @import("std");
const resolve = @import("resolve.zig");

const Allocator = std.mem.Allocator;

/// An interned type. Two types are the same type exactly when their ids are equal.
pub const TypeId = enum(u32) {
    abstract_int,
    abstract_float,
    bool,
    i32,
    u32,
    f32,
    sampler,
    /// `f16` (`enable f16;`). After `sampler`, so that the ids before it keep their values.
    f16,
    /// `i64` and `u64` (`enable wgz_shader_int64;`), after `f16` for the same reason.
    i64,
    u64,
    /// No type: the entry of a node that is not an expression or declaration.
    invalid = std.math.maxInt(u32),
    _,
};

/// Where a variable lives.
pub const AddressSpace = enum { function, private, workgroup, uniform, storage, immediate, handle };

/// How a reference or pointer may be used.
pub const Access = enum { read, write, read_write };

/// A struct member. `offset`, `align` and `size` are its place in a host-shareable layout (see `Pool.setStructLayout`).
pub const Member = struct { name: []const u8, type: TypeId, offset: u32 = 0, align_: u32 = 0, size: u32 = 0 };

/// A user-declared struct. Identity is the declaring node. `align_` and `size` are the layout of the whole struct.
pub const StructInfo = struct { node: u32, name: []const u8, members: []Member, align_: u32 = 0, size: u64 = 0 };

/// A type as stored in the pool. Scalars and `sampler` are the fixed ids of `TypeId`.
pub const Type = union(enum) {
    abstract_int,
    abstract_float,
    bool,
    i32,
    u32,
    f32,
    sampler,
    f16,
    i64,
    u64,
    vec: struct { n: u8, elem: TypeId },
    /// `cols` columns of `vec<rows>`.
    mat: struct { cols: u8, rows: u8, elem: TypeId },
    /// `count` null is a runtime-sized array.
    array: struct { elem: TypeId, count: ?u32 },
    /// An index into `Pool.structs`.
    @"struct": u32,
    /// `texture_2d<sample>`.
    texture_sampled: TypeId,
    /// `texture_storage_2d<format, access>`.
    texture_storage: struct { format: resolve.Predeclared, access: Access },
    /// `binding_array<elem, count>`: `count` sampled textures or samplers (`elem`) bound as one variable.
    binding_array: struct { elem: TypeId, count: u32 },
    /// `atomic<elem>`, `elem` an `i32`, `u32`, `i64` or `u64`: laid out as `elem`, never a value (no load, no copy), only reached through a
    /// pointer by the atomic built-in functions.
    atomic: TypeId,
    ptr: Indirection,
    ref: Indirection,
};

/// The `StructInfo.node` of the structs `Pool.compareExchangeResult` makes: no declaration.
const compare_exchange_node: u32 = std.math.maxInt(u32);

/// The store type, address space and access of a pointer or reference.
pub const Indirection = struct { space: AddressSpace, store: TypeId, access: Access };

/// The interned types of one compilation.
pub const Pool = struct {
    gpa: Allocator,
    list: std.ArrayList(Type) = .empty,
    map: std.AutoHashMapUnmanaged(Type, TypeId) = .empty,
    structs: std.ArrayList(StructInfo) = .empty,

    /// A pool holding the fixed types. `gpa` is meant to be an arena: nothing is freed.
    pub fn init(gpa: Allocator) Allocator.Error!Pool {
        var p: Pool = .{ .gpa = gpa };
        inline for (.{ .abstract_int, .abstract_float, .bool, .i32, .u32, .f32, .sampler, .f16, .i64, .u64 }) |tag| {
            const t: Type = tag;
            _ = try p.intern(t);
        }
        return p;
    }

    fn intern(p: *Pool, t: Type) Allocator.Error!TypeId {
        const slot = try p.map.getOrPut(p.gpa, t);
        if (!slot.found_existing) {
            slot.value_ptr.* = @fromBackingInt(@intCast(p.list.items.len));
            try p.list.append(p.gpa, t);
        }
        return slot.value_ptr.*;
    }

    /// A copy of the pool with the same ids, interning into `gpa` (meant to be an arena) without touching `p`'s storage: how a
    /// pass adds types to a module that shares `p` with others.
    pub fn clone(p: *const Pool, gpa: Allocator) Allocator.Error!Pool {
        return .{ .gpa = gpa, .list = try p.list.clone(gpa), .map = try p.map.clone(gpa), .structs = try p.structs.clone(gpa) };
    }

    /// The type with id `id`.
    pub fn get(p: *const Pool, id: TypeId) Type {
        return p.list.items[@backingInt(id)];
    }

    /// `vec<n><elem>`.
    pub fn vec(p: *Pool, n: u8, elem: TypeId) Allocator.Error!TypeId {
        return p.intern(.{ .vec = .{ .n = n, .elem = elem } });
    }

    /// `mat<cols>x<rows><elem>`.
    pub fn mat(p: *Pool, cols: u8, rows: u8, elem: TypeId) Allocator.Error!TypeId {
        return p.intern(.{ .mat = .{ .cols = cols, .rows = rows, .elem = elem } });
    }

    /// `array<elem, count>`; a null `count` is a runtime-sized array.
    pub fn array(p: *Pool, elem: TypeId, count: ?u32) Allocator.Error!TypeId {
        return p.intern(.{ .array = .{ .elem = elem, .count = count } });
    }

    /// `atomic<elem>`.
    pub fn atomic(p: *Pool, elem: TypeId) Allocator.Error!TypeId {
        return p.intern(.{ .atomic = elem });
    }

    /// The struct `atomicCompareExchangeWeak` gives for atomics of `elem`: `old_value: elem` and `exchanged: bool`, named
    /// `__atomic_compare_exchange_result_<elem>` as Tint prints it. One per `elem`.
    pub fn compareExchangeResult(p: *Pool, elem: TypeId) Allocator.Error!TypeId {
        const result_name = try std.fmt.allocPrint(p.gpa, "__atomic_compare_exchange_result_{s}", .{@tagName(p.get(elem))});
        for (p.structs.items, 0..) |s, i| {
            if (s.node == compare_exchange_node and std.mem.eql(u8, s.name, result_name)) return p.intern(.{ .@"struct" = @intCast(i) });
        }
        return p.addStruct(compare_exchange_node, result_name, &.{ .{ .name = "old_value", .type = elem }, .{ .name = "exchanged", .type = .bool } });
    }

    /// `texture_2d<sample>`.
    pub fn textureSampled(p: *Pool, sample: TypeId) Allocator.Error!TypeId {
        return p.intern(.{ .texture_sampled = sample });
    }

    /// `texture_storage_2d<format, access>`.
    pub fn textureStorage(p: *Pool, texel: resolve.Predeclared, access: Access) Allocator.Error!TypeId {
        return p.intern(.{ .texture_storage = .{ .format = texel, .access = access } });
    }

    /// `binding_array<elem, count>`.
    pub fn bindingArray(p: *Pool, elem: TypeId, count: u32) Allocator.Error!TypeId {
        return p.intern(.{ .binding_array = .{ .elem = elem, .count = count } });
    }

    /// `ptr<space, store, access>`.
    pub fn ptr(p: *Pool, space: AddressSpace, store: TypeId, access: Access) Allocator.Error!TypeId {
        return p.intern(.{ .ptr = .{ .space = space, .store = store, .access = access } });
    }

    /// `ref<space, store, access>`: the type of a variable's name, which the load rule turns into `store`.
    pub fn ref(p: *Pool, space: AddressSpace, store: TypeId, access: Access) Allocator.Error!TypeId {
        return p.intern(.{ .ref = .{ .space = space, .store = store, .access = access } });
    }

    /// A new struct type for the declaration `node`. The members are copied.
    pub fn addStruct(p: *Pool, node: u32, struct_name: []const u8, members: []const Member) Allocator.Error!TypeId {
        const index: u32 = @intCast(p.structs.items.len);
        try p.structs.append(p.gpa, .{ .node = node, .name = struct_name, .members = try p.gpa.dupe(Member, members) });
        return p.intern(.{ .@"struct" = index });
    }

    /// Records the layout of the struct type `id`: one `{ offset, align_, size }` per member (in member order), and the
    /// struct's own alignment and size.
    pub fn setStructLayout(p: *Pool, id: TypeId, members: []const Member, align_: u32, size: u64) void {
        const info = &p.structs.items[p.get(id).@"struct"];
        for (info.members, members) |*dst, src| {
            dst.offset = src.offset;
            dst.align_ = src.align_;
            dst.size = src.size;
        }
        info.align_ = align_;
        info.size = size;
    }

    /// The struct behind a struct type.
    pub fn structInfo(p: *const Pool, id: TypeId) StructInfo {
        return p.structs.items[p.get(id).@"struct"];
    }

    /// `ref<S, A, M>` and `ptr<S, A, M>` are what a reference is; anything else is itself. The load rule's result.
    pub fn loaded(p: *const Pool, id: TypeId) TypeId {
        return switch (p.get(id)) {
            .ref => |r| r.store,
            else => id,
        };
    }

    /// Whether `id` is a reference type.
    pub fn isRef(p: *const Pool, id: TypeId) bool {
        return p.get(id) == .ref;
    }

    /// The scalar type of a scalar or the element of a vector; null for anything else.
    pub fn scalarOf(p: *const Pool, id: TypeId) ?TypeId {
        return switch (p.get(id)) {
            .abstract_int, .abstract_float, .bool, .i32, .u32, .f32, .f16, .i64, .u64 => id,
            .vec => |v| v.elem,
            else => null,
        };
    }

    /// Whether `id` is one of the nine scalar types.
    pub fn isScalar(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .abstract_int, .abstract_float, .bool, .i32, .u32, .f32, .f16, .i64, .u64 => true,
            else => false,
        };
    }

    /// Whether `id` is an abstract numeric type or a vector, matrix or array of one.
    pub fn isAbstract(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .abstract_int, .abstract_float => true,
            .vec => |v| p.isAbstract(v.elem),
            .mat => |m| p.isAbstract(m.elem),
            .array => |a| p.isAbstract(a.elem),
            else => false,
        };
    }

    /// Whether the scalar type `id` is an integer (abstract included).
    pub fn isInteger(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .abstract_int, .i32, .u32, .i64, .u64 => true,
            else => false,
        };
    }

    /// Whether the scalar type `id` is a float (abstract included).
    pub fn isFloat(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .abstract_float, .f32, .f16 => true,
            else => false,
        };
    }

    /// The type an abstract type becomes when it has to be concrete: `abstract-int` is `i32`, `abstract-float` is `f32`,
    /// and vectors, matrices and arrays of them likewise. Concrete types are themselves.
    pub fn concretize(p: *Pool, id: TypeId) Allocator.Error!TypeId {
        return switch (p.get(id)) {
            .abstract_int => .i32,
            .abstract_float => .f32,
            .vec => |v| try p.vec(v.n, try p.concretize(v.elem)),
            .mat => |m| try p.mat(m.cols, m.rows, try p.concretize(m.elem)),
            .array => |a| try p.array(try p.concretize(a.elem), a.count),
            else => id,
        };
    }

    /// The rank of the automatic conversion of `from` to `to` (spec, "Conversion Rank"): 0 for the same type, null when
    /// there is no such conversion. A smaller rank is preferred in overload resolution. Vectors, matrices and arrays of the
    /// same shape convert elementwise with the rank of their elements.
    pub fn conversionRank(p: *const Pool, from: TypeId, to: TypeId) ?u8 {
        if (from == to) return 0;
        return switch (p.get(from)) {
            .abstract_int => switch (p.get(to)) {
                .i32 => 3,
                .u32 => 4,
                .abstract_float => 5,
                .f32 => 6,
                .f16 => 7,
                .i64 => 8,
                .u64 => 9,
                else => null,
            },
            .abstract_float => switch (p.get(to)) {
                .f32 => 1,
                .f16 => 2,
                else => null,
            },
            .vec => |a| switch (p.get(to)) {
                .vec => |b| if (a.n == b.n) p.conversionRank(a.elem, b.elem) else null,
                else => null,
            },
            .mat => |a| switch (p.get(to)) {
                .mat => |b| if (a.cols == b.cols and a.rows == b.rows) p.conversionRank(a.elem, b.elem) else null,
                else => null,
            },
            .array => |a| switch (p.get(to)) {
                .array => |b| if (a.count == b.count) p.conversionRank(a.elem, b.elem) else null,
                else => null,
            },
            else => null,
        };
    }

    /// Whether values of `id` may be stored in a `uniform` or `storage` buffer: no `bool`, texture or sampler anywhere inside.
    pub fn hostShareable(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .abstract_int, .abstract_float, .i32, .u32, .f32, .f16, .i64, .u64 => true,
            .bool, .sampler, .texture_sampled, .texture_storage, .binding_array, .ptr, .ref => false,
            .atomic => true,
            .vec => |v| p.hostShareable(v.elem),
            .mat => |m| p.hostShareable(m.elem),
            .array => |a| p.hostShareable(a.elem),
            .@"struct" => |i| for (p.structs.items[i].members) |m| {
                if (!p.hostShareable(m.type)) break false;
            } else true,
        };
    }

    /// Whether `id` is an atomic or holds one: an array of atomics, or a struct with such a member.
    pub fn holdsAtomic(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .atomic => true,
            .array => |a| p.holdsAtomic(a.elem),
            .@"struct" => |i| for (p.structs.items[i].members) |m| {
                if (p.holdsAtomic(m.type)) break true;
            } else false,
            else => false,
        };
    }

    /// Whether `id` is `f16` or holds one: a vector, matrix or array of it, or a struct with such a member.
    pub fn holdsF16(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .f16 => true,
            .vec => |v| v.elem == .f16,
            .mat => |m| m.elem == .f16,
            .array => |a| p.holdsF16(a.elem),
            .@"struct" => |i| for (p.structs.items[i].members) |m| {
                if (p.holdsF16(m.type)) break true;
            } else false,
            else => false,
        };
    }

    /// Whether `id` is `i64` or `u64` or holds one: a vector, array or atomic of it, or a struct with such a member.
    pub fn holdsInt64(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .i64, .u64 => true,
            .vec => |v| v.elem == .i64 or v.elem == .u64,
            .atomic => |e| e == .i64 or e == .u64,
            .array => |a| p.holdsInt64(a.elem),
            .@"struct" => |i| for (p.structs.items[i].members) |m| {
                if (p.holdsInt64(m.type)) break true;
            } else false,
            else => false,
        };
    }

    /// Whether `id` is an atomic of a 64-bit integer or holds one: an array of them, or a struct with such a member.
    pub fn holdsInt64Atomic(p: *const Pool, id: TypeId) bool {
        return switch (p.get(id)) {
            .atomic => |e| e == .i64 or e == .u64,
            .array => |a| p.holdsInt64Atomic(a.elem),
            .@"struct" => |i| for (p.structs.items[i].members) |m| {
                if (p.holdsInt64Atomic(m.type)) break true;
            } else false,
            else => false,
        };
    }

    /// AlignOf(`id`) in bytes (the spec's table); for a struct, the alignment `setStructLayout` recorded. An `f16` component
    /// is 2 bytes where the others are 4 and a 64-bit integer 8, so their vectors and matrices align to half as much and
    /// twice as much.
    pub fn alignOf(p: *const Pool, id: TypeId) u32 {
        return switch (p.get(id)) {
            .f16 => 2,
            .i64, .u64 => 8,
            .atomic => |e| p.alignOf(e),
            .vec => |v| (if (v.n == 2) @as(u32, 2) else 4) * p.alignOf(v.elem),
            .mat => |m| (if (m.rows == 2) @as(u32, 2) else 4) * p.alignOf(m.elem),
            .array => |a| p.alignOf(a.elem),
            .@"struct" => |i| p.structs.items[i].align_,
            else => 4,
        };
    }

    /// SizeOf(`id`) in bytes. A runtime-sized array counts one element, which is what a buffer binding needs at least.
    pub fn sizeOf(p: *const Pool, id: TypeId) u64 {
        return switch (p.get(id)) {
            .f16 => 2,
            .i64, .u64 => 8,
            .atomic => |e| p.sizeOf(e),
            .vec => |v| v.n * p.sizeOf(v.elem),
            .mat => |m| m.cols * (if (m.rows == 2) @as(u64, 2) else 4) * p.sizeOf(m.elem),
            .array => |a| @as(u64, a.count orelse 1) *| p.stride(a.elem),
            .@"struct" => |i| p.structs.items[i].size,
            else => 4,
        };
    }

    /// The distance between the elements of an array of `elem`: roundUp(AlignOf(elem), SizeOf(elem)).
    pub fn stride(p: *const Pool, elem: TypeId) u64 {
        return roundUp(p.alignOf(elem), p.sizeOf(elem));
    }

    /// Writes the type's name as Tint prints it.
    pub fn format(p: *const Pool, w: *std.Io.Writer, id: TypeId) std.Io.Writer.Error!void {
        switch (p.get(id)) {
            .abstract_int => try w.writeAll("abstract-int"),
            .abstract_float => try w.writeAll("abstract-float"),
            .bool => try w.writeAll("bool"),
            .i32 => try w.writeAll("i32"),
            .u32 => try w.writeAll("u32"),
            .f32 => try w.writeAll("f32"),
            .f16 => try w.writeAll("f16"),
            .i64 => try w.writeAll("i64"),
            .u64 => try w.writeAll("u64"),
            .sampler => try w.writeAll("sampler"),
            .atomic => |e| {
                try w.writeAll("atomic<");
                try p.format(w, e);
                try w.writeByte('>');
            },
            .vec => |v| {
                try w.print("vec{d}<", .{v.n});
                try p.format(w, v.elem);
                try w.writeByte('>');
            },
            .mat => |m| {
                try w.print("mat{d}x{d}<", .{ m.cols, m.rows });
                try p.format(w, m.elem);
                try w.writeByte('>');
            },
            .array => |a| {
                try w.writeAll("array<");
                try p.format(w, a.elem);
                if (a.count) |n| try w.print(", {d}", .{n});
                try w.writeByte('>');
            },
            .@"struct" => |i| try w.writeAll(p.structs.items[i].name),
            .texture_sampled => |s| {
                try w.writeAll("texture_2d<");
                try p.format(w, s);
                try w.writeByte('>');
            },
            .texture_storage => |t| try w.print("texture_storage_2d<{s}, {s}>", .{ t.format.entry().name, @tagName(t.access) }),
            .binding_array => |a| {
                try w.writeAll("binding_array<");
                try p.format(w, a.elem);
                try w.print(", {d}>", .{a.count});
            },
            .ptr => |i| try formatIndirection(p, w, "ptr", i),
            .ref => |i| try formatIndirection(p, w, "ref", i),
        }
    }

    /// The type's name, allocated from `gpa`.
    pub fn name(p: *const Pool, gpa: Allocator, id: TypeId) Allocator.Error![]const u8 {
        var out: std.Io.Writer.Allocating = .init(gpa);
        p.format(&out.writer, id) catch return error.OutOfMemory;
        return out.written();
    }
};

/// `n` rounded up to a multiple of `to` (`to` > 0). Saturates instead of overflowing.
pub fn roundUp(to: u64, n: u64) u64 {
    if (to == 0) return n;
    return (n +| (to - 1)) / to * to;
}

fn formatIndirection(p: *const Pool, w: *std.Io.Writer, word: []const u8, i: Indirection) std.Io.Writer.Error!void {
    try w.print("{s}<{s}, ", .{ word, @tagName(i.space) });
    try p.format(w, i.store);
    try w.print(", {s}>", .{@tagName(i.access)});
}

test "the fixed ids and interning" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    try std.testing.expectEqual(Type.abstract_int, p.get(.abstract_int));
    try std.testing.expectEqual(Type.f32, p.get(.f32));
    try std.testing.expectEqual(Type.sampler, p.get(.sampler));
    const a = try p.vec(3, .f32);
    try std.testing.expectEqual(a, try p.vec(3, .f32));
    try std.testing.expect(a != try p.vec(3, .i32));
    try std.testing.expect(a != try p.vec(4, .f32));
    const m = try p.mat(2, 3, .f32);
    try std.testing.expect(m != try p.mat(3, 2, .f32));
    try std.testing.expectEqual(try p.array(.u32, 4), try p.array(.u32, 4));
    try std.testing.expect(try p.array(.u32, 4) != try p.array(.u32, null));
    try std.testing.expect(try p.ref(.function, .i32, .read_write) != try p.ptr(.function, .i32, .read_write));
    try std.testing.expectEqual(try p.textureSampled(.f32), try p.textureSampled(.f32));
    const s1 = try p.addStruct(10, "S", &.{.{ .name = "a", .type = .f32 }});
    const s2 = try p.addStruct(11, "S", &.{.{ .name = "a", .type = .f32 }});
    try std.testing.expect(s1 != s2);
    try std.testing.expectEqualStrings("a", p.structInfo(s1).members[0].name);
    // A clone keeps the ids and interns apart from its original.
    var c = try p.clone(arena.allocator());
    try std.testing.expectEqual(a, try c.vec(3, .f32));
    const n = p.list.items.len;
    const added = try c.vec(2, .bool);
    try std.testing.expectEqual(n, p.list.items.len);
    try std.testing.expectEqual(added, try p.vec(2, .bool));
    try std.testing.expectEqualStrings("a", c.structInfo(s2).members[0].name);
}

test "names are Tint's" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var p = try Pool.init(gpa);
    const v3 = try p.vec(3, .f32);
    const cases = [_]struct { TypeId, []const u8 }{
        .{ .abstract_int, "abstract-int" },
        .{ .abstract_float, "abstract-float" },
        .{ .bool, "bool" },
        .{ .u32, "u32" },
        .{ .sampler, "sampler" },
        .{ v3, "vec3<f32>" },
        .{ try p.vec(2, .bool), "vec2<bool>" },
        .{ try p.mat(2, 3, .f32), "mat2x3<f32>" },
        .{ try p.array(v3, 4), "array<vec3<f32>, 4>" },
        .{ try p.array(.f32, null), "array<f32>" },
        .{ try p.ref(.function, .i32, .read_write), "ref<function, i32, read_write>" },
        .{ try p.ptr(.storage, try p.array(.f32, null), .read), "ptr<storage, array<f32>, read>" },
        .{ try p.textureSampled(.f32), "texture_2d<f32>" },
        .{ try p.textureStorage(resolve.predeclared("r32float").?, .write), "texture_storage_2d<r32float, write>" },
        .{ try p.bindingArray(try p.textureSampled(.f32), 4), "binding_array<texture_2d<f32>, 4>" },
        .{ try p.addStruct(1, "Light", &.{}), "Light" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try p.name(gpa, c[0]));
}

test "concretization and loading" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    try std.testing.expectEqual(TypeId.i32, try p.concretize(.abstract_int));
    try std.testing.expectEqual(TypeId.f32, try p.concretize(.abstract_float));
    try std.testing.expectEqual(TypeId.u32, try p.concretize(.u32));
    try std.testing.expectEqual(try p.vec(3, .f32), try p.concretize(try p.vec(3, .abstract_float)));
    try std.testing.expectEqual(try p.mat(2, 2, .f32), try p.concretize(try p.mat(2, 2, .abstract_float)));
    try std.testing.expectEqual(try p.array(try p.vec(2, .i32), 3), try p.concretize(try p.array(try p.vec(2, .abstract_int), 3)));
    try std.testing.expect(p.isAbstract(try p.array(try p.vec(2, .abstract_int), 3)));
    try std.testing.expect(!p.isAbstract(try p.vec(2, .i32)));
    try std.testing.expect(!p.isAbstract(.sampler));
    const r = try p.ref(.private, .u32, .read_write);
    try std.testing.expectEqual(TypeId.u32, p.loaded(r));
    try std.testing.expectEqual(TypeId.u32, p.loaded(.u32));
    try std.testing.expect(p.isRef(r));
    try std.testing.expect(!p.isRef(try p.ptr(.private, .u32, .read_write)));
}

test "conversion ranks follow the spec table" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    try std.testing.expectEqual(@as(?u8, 0), p.conversionRank(.u32, .u32));
    try std.testing.expectEqual(@as(?u8, 1), p.conversionRank(.abstract_float, .f32));
    try std.testing.expectEqual(@as(?u8, 5), p.conversionRank(.abstract_int, .abstract_float));
    try std.testing.expectEqual(@as(?u8, 4), p.conversionRank(.abstract_int, .u32));
    try std.testing.expectEqual(@as(?u8, 3), p.conversionRank(.abstract_int, .i32));
    try std.testing.expectEqual(@as(?u8, 6), p.conversionRank(.abstract_int, .f32));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.abstract_float, .i32));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.f32, .abstract_float));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.i32, .u32));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.abstract_int, .bool));
    const v2ai = try p.vec(2, .abstract_int);
    try std.testing.expectEqual(@as(?u8, 6), p.conversionRank(v2ai, try p.vec(2, .f32)));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(v2ai, try p.vec(3, .f32)));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(v2ai, .f32));
    const m = try p.mat(2, 3, .abstract_float);
    try std.testing.expectEqual(@as(?u8, 1), p.conversionRank(m, try p.mat(2, 3, .f32)));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(m, try p.mat(3, 2, .f32)));
    const a = try p.array(.abstract_int, 2);
    try std.testing.expectEqual(@as(?u8, 3), p.conversionRank(a, try p.array(.i32, 2)));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(a, try p.array(.i32, 3)));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(a, v2ai));
}

test "scalar classification" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v = try p.vec(3, .u32);
    try std.testing.expectEqual(@as(?TypeId, .u32), p.scalarOf(v));
    try std.testing.expectEqual(@as(?TypeId, .bool), p.scalarOf(.bool));
    try std.testing.expectEqual(@as(?TypeId, null), p.scalarOf(try p.mat(2, 2, .f32)));
    try std.testing.expect(p.isScalar(.f32));
    try std.testing.expect(!p.isScalar(v));
    try std.testing.expect(p.isInteger(.abstract_int) and p.isInteger(.u32) and !p.isInteger(.f32) and !p.isInteger(.bool));
    try std.testing.expect(p.isFloat(.abstract_float) and p.isFloat(.f32) and !p.isFloat(.i32));
}

test "alignment, size and stride of host-shareable types" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const v2 = try p.vec(2, .f32);
    const v3 = try p.vec(3, .f32);
    const v4 = try p.vec(4, .u32);
    try std.testing.expectEqual(@as(u32, 4), p.alignOf(.i32));
    try std.testing.expectEqual(@as(u64, 4), p.sizeOf(.f32));
    try std.testing.expectEqual(@as(u32, 8), p.alignOf(v2));
    try std.testing.expectEqual(@as(u64, 8), p.sizeOf(v2));
    try std.testing.expectEqual(@as(u32, 16), p.alignOf(v3));
    try std.testing.expectEqual(@as(u64, 12), p.sizeOf(v3));
    try std.testing.expectEqual(@as(u64, 16), p.sizeOf(v4));
    const m32 = try p.mat(3, 2, .f32);
    try std.testing.expectEqual(@as(u32, 8), p.alignOf(m32));
    try std.testing.expectEqual(@as(u64, 24), p.sizeOf(m32));
    const m43 = try p.mat(4, 3, .f32);
    try std.testing.expectEqual(@as(u32, 16), p.alignOf(m43));
    try std.testing.expectEqual(@as(u64, 64), p.sizeOf(m43));
    const a3 = try p.array(v3, 2);
    try std.testing.expectEqual(@as(u64, 16), p.stride(v3));
    try std.testing.expectEqual(@as(u32, 16), p.alignOf(a3));
    try std.testing.expectEqual(@as(u64, 32), p.sizeOf(a3));
    try std.testing.expectEqual(@as(u64, 12), p.sizeOf(try p.array(.f32, 3)));
    // A runtime-sized array counts one element, and a huge one does not overflow.
    try std.testing.expectEqual(@as(u64, 4), p.sizeOf(try p.array(.f32, null)));
    try std.testing.expectEqual(@as(u64, 0xffffffff) * 16, p.sizeOf(try p.array(v4, 0xffffffff)));
    try std.testing.expectEqual(@as(u64, 32), roundUp(16, 17));
    try std.testing.expectEqual(@as(u64, 5), roundUp(0, 5));
    try std.testing.expectEqual(std.math.maxInt(u64) / 16 * 16, roundUp(16, std.math.maxInt(u64)));
}

test "struct layout is what setStructLayout recorded" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const s = try p.addStruct(1, "S", &.{ .{ .name = "a", .type = .f32 }, .{ .name = "b", .type = .f32 } });
    p.setStructLayout(s, &.{ .{ .name = "a", .type = .f32, .offset = 0, .align_ = 4, .size = 4 }, .{ .name = "b", .type = .f32, .offset = 8, .align_ = 8, .size = 4 } }, 8, 16);
    try std.testing.expectEqual(@as(u32, 8), p.alignOf(s));
    try std.testing.expectEqual(@as(u64, 16), p.sizeOf(s));
    try std.testing.expectEqual(@as(u32, 8), p.structInfo(s).members[1].offset);
    try std.testing.expectEqual(@as(u64, 16), p.stride(s));
}

test "which types a buffer can hold" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    try std.testing.expect(p.hostShareable(.u32) and p.hostShareable(.abstract_int) and p.hostShareable(.abstract_float));
    try std.testing.expect(!p.hostShareable(.bool) and !p.hostShareable(.sampler));
    try std.testing.expect(!p.hostShareable(try p.vec(2, .bool)));
    try std.testing.expect(p.hostShareable(try p.mat(2, 2, .f32)));
    try std.testing.expect(!p.hostShareable(try p.array(.bool, 2)));
    try std.testing.expect(!p.hostShareable(try p.textureSampled(.f32)));
    try std.testing.expect(!p.hostShareable(try p.ptr(.storage, .f32, .read)));
    const ok = try p.addStruct(1, "A", &.{.{ .name = "a", .type = .f32 }});
    const bad = try p.addStruct(2, "B", &.{ .{ .name = "a", .type = .f32 }, .{ .name = "b", .type = try p.vec(3, .bool) } });
    try std.testing.expect(p.hostShareable(ok) and !p.hostShareable(bad));
}

test "f16: a fixed id after sampler, a float scalar, ranked after f32 and never concretized to" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var p = try Pool.init(gpa);
    try std.testing.expectEqual(@as(u32, @backingInt(TypeId.sampler)) + 1, @backingInt(TypeId.f16));
    try std.testing.expectEqual(Type.f16, p.get(.f16));
    try std.testing.expect(p.isScalar(.f16) and p.isFloat(.f16) and !p.isInteger(.f16) and !p.isAbstract(.f16));
    try std.testing.expectEqual(@as(?TypeId, .f16), p.scalarOf(try p.vec(3, .f16)));
    try std.testing.expectEqual(@as(?TypeId, .f16), p.scalarOf(.f16));
    try std.testing.expectEqual(@as(?u8, 2), p.conversionRank(.abstract_float, .f16));
    try std.testing.expectEqual(@as(?u8, 7), p.conversionRank(.abstract_int, .f16));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.f32, .f16));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.f16, .f32));
    try std.testing.expectEqual(@as(?u8, 2), p.conversionRank(try p.vec(2, .abstract_float), try p.vec(2, .f16)));
    try std.testing.expectEqual(TypeId.f16, try p.concretize(.f16));
    try std.testing.expect(p.hostShareable(.f16) and p.hostShareable(try p.mat(2, 3, .f16)));
    try std.testing.expectEqualStrings("f16", try p.name(gpa, .f16));
    try std.testing.expectEqualStrings("vec3<f16>", try p.name(gpa, try p.vec(3, .f16)));
    try std.testing.expectEqualStrings("mat2x4<f16>", try p.name(gpa, try p.mat(2, 4, .f16)));
}

test "f16 layout: two bytes a component" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const cases = [_]struct { TypeId, u32, u64 }{
        .{ .f16, 2, 2 },
        .{ try p.vec(2, .f16), 4, 4 },
        .{ try p.vec(3, .f16), 8, 6 },
        .{ try p.vec(4, .f16), 8, 8 },
        .{ try p.mat(2, 2, .f16), 4, 8 },
        .{ try p.mat(3, 2, .f16), 4, 12 },
        .{ try p.mat(2, 3, .f16), 8, 16 },
        .{ try p.mat(4, 4, .f16), 8, 32 },
        .{ try p.array(try p.vec(3, .f16), 3), 8, 24 },
        .{ try p.array(.f16, 3), 2, 6 },
    };
    for (cases) |c| {
        try std.testing.expectEqual(c[1], p.alignOf(c[0]));
        try std.testing.expectEqual(c[2], p.sizeOf(c[0]));
    }
    try std.testing.expectEqual(@as(u64, 8), p.stride(try p.vec(3, .f16)));
}

test "which types hold an f16" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var p = try Pool.init(arena.allocator());
    const holds = [_]TypeId{ .f16, try p.vec(2, .f16), try p.mat(2, 2, .f16), try p.array(try p.vec(3, .f16), null), try p.addStruct(1, "S", &.{ .{ .name = "a", .type = .f32 }, .{ .name = "b", .type = .f16 } }) };
    for (holds) |t| try std.testing.expect(p.holdsF16(t));
    const lacks = [_]TypeId{ .f32, try p.vec(2, .f32), try p.mat(2, 2, .f32), try p.array(.u32, 2), try p.addStruct(2, "T", &.{.{ .name = "a", .type = .f32 }}), .sampler };
    for (lacks) |t| try std.testing.expect(!p.holdsF16(t));
}

test "atomics: a type of their own, laid out as the integer, which only a pointer reaches" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var p = try Pool.init(gpa);
    const a = try p.atomic(.u32);
    try std.testing.expectEqual(a, try p.atomic(.u32));
    try std.testing.expect(a != try p.atomic(.i32));
    try std.testing.expectEqualStrings("atomic<u32>", try p.name(gpa, a));
    try std.testing.expectEqual(@as(u32, 4), p.alignOf(a));
    try std.testing.expectEqual(@as(u64, 4), p.sizeOf(a));
    try std.testing.expect(p.hostShareable(a) and p.hostShareable(try p.array(a, 4)));
    const holder = try p.addStruct(1, "S", &.{ .{ .name = "x", .type = .f32 }, .{ .name = "a", .type = try p.array(a, 2) } });
    const plain = try p.addStruct(2, "T", &.{.{ .name = "x", .type = .f32 }});
    try std.testing.expect(p.holdsAtomic(a) and p.holdsAtomic(try p.array(a, 2)) and p.holdsAtomic(holder));
    try std.testing.expect(!p.holdsAtomic(.u32) and !p.holdsAtomic(plain) and !p.holdsAtomic(try p.vec(2, .u32)));
}

test "the compare-exchange result struct is made once per integer type, with Tint's name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var p = try Pool.init(gpa);
    const u = try p.compareExchangeResult(.u32);
    const i = try p.compareExchangeResult(.i32);
    try std.testing.expectEqual(u, try p.compareExchangeResult(.u32));
    try std.testing.expect(u != i);
    try std.testing.expectEqualStrings("__atomic_compare_exchange_result_u32", try p.name(gpa, u));
    try std.testing.expectEqualStrings("__atomic_compare_exchange_result_i32", try p.name(gpa, i));
    const members = p.structInfo(i).members;
    try std.testing.expectEqual(@as(usize, 2), members.len);
    try std.testing.expectEqualStrings("old_value", members[0].name);
    try std.testing.expectEqual(TypeId.i32, members[0].type);
    try std.testing.expectEqualStrings("exchanged", members[1].name);
    try std.testing.expectEqual(TypeId.bool, members[1].type);
}

test "64-bit integers: ids, names, layout, ranks and what holds them" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var p = try Pool.init(gpa);
    try std.testing.expectEqual(Type.i64, p.get(.i64));
    try std.testing.expectEqual(Type.u64, p.get(.u64));
    try std.testing.expectEqualStrings("i64", try p.name(gpa, .i64));
    try std.testing.expectEqualStrings("vec3<u64>", try p.name(gpa, try p.vec(3, .u64)));
    try std.testing.expect(p.isScalar(.i64) and p.isInteger(.u64) and !p.isFloat(.i64));
    try std.testing.expectEqual(@as(?TypeId, .u64), p.scalarOf(.u64));
    try std.testing.expectEqual(@as(u32, 8), p.alignOf(.i64));
    try std.testing.expectEqual(@as(u64, 8), p.sizeOf(.u64));
    const v2 = try p.vec(2, .i64);
    const v3 = try p.vec(3, .u64);
    try std.testing.expectEqual(@as(u32, 16), p.alignOf(v2));
    try std.testing.expectEqual(@as(u64, 16), p.sizeOf(v2));
    try std.testing.expectEqual(@as(u32, 32), p.alignOf(v3));
    try std.testing.expectEqual(@as(u64, 24), p.sizeOf(v3));
    try std.testing.expectEqual(@as(u64, 32), p.stride(v3));
    try std.testing.expectEqual(@as(?u8, 8), p.conversionRank(.abstract_int, .i64));
    try std.testing.expectEqual(@as(?u8, 9), p.conversionRank(.abstract_int, .u64));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.abstract_float, .i64));
    try std.testing.expectEqual(@as(?u8, null), p.conversionRank(.i32, .i64));
    try std.testing.expect(p.hostShareable(.u64) and p.hostShareable(v2));
    const a = try p.atomic(.u64);
    const s = try p.addStruct(1, "S", &.{.{ .name = "a", .type = try p.array(a, 2) }});
    try std.testing.expect(p.holdsInt64(.i64) and p.holdsInt64(v3) and p.holdsInt64(a) and p.holdsInt64(s));
    try std.testing.expect(!p.holdsInt64(.i32) and !p.holdsInt64(try p.vec(2, .u32)) and !p.holdsInt64(try p.atomic(.i32)));
    try std.testing.expectEqual(@as(u32, 8), p.alignOf(a));
    try std.testing.expectEqual(@as(u64, 8), p.sizeOf(a));
    try std.testing.expect(p.holdsInt64Atomic(a) and p.holdsInt64Atomic(s) and !p.holdsInt64Atomic(v3) and !p.holdsInt64Atomic(try p.atomic(.u32)));
    try std.testing.expectEqualStrings("__atomic_compare_exchange_result_i64", p.structInfo(try p.compareExchangeResult(.i64)).name);
    try std.testing.expectEqualStrings("__atomic_compare_exchange_result_u32", p.structInfo(try p.compareExchangeResult(.u32)).name);
}
