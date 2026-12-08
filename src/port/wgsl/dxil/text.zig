//! A text listing of an `llvm.Module` in the style of LLVM's assembly, for the goldens and for reading test failures: globals,
//! the defined functions with their blocks (`bbN`) and values (`%N`, numbered per function), the declarations with their
//! attribute sets, the named metadata, and every metadata node by id (strings and constants included, so ids match the records).
const std = @import("std");
const llvm = @import("llvm.zig");

const Writer = std.Io.Writer;
const Value = llvm.Value;

fn typeName(w: *Writer, m: *const llvm.Module, t: llvm.TypeId) Writer.Error!void {
    switch (m.types.items[t]) {
        .void, .metadata, .float, .half => try w.writeAll(@tagName(m.types.items[t])),
        .int => |bits| try w.print("i{d}", .{bits}),
        .pointer => |p| {
            try typeName(w, m, p.pointee);
            if (p.space != 0) try w.print(" addrspace({d})", .{p.space});
            try w.writeAll("*");
        },
        .array => |r| {
            try w.print("[{d} x ", .{r.len});
            try typeName(w, m, r.elem);
            try w.writeAll("]");
        },
        .vector => |r| {
            try w.print("<{d} x ", .{r.len});
            try typeName(w, m, r.elem);
            try w.writeAll(">");
        },
        .@"struct" => |st| try structName(w, st.name),
        .function => |f| {
            try typeName(w, m, f.ret);
            try w.writeAll(" (");
            for (f.params, 0..) |p, i| {
                if (i != 0) try w.writeAll(", ");
                try typeName(w, m, p);
            }
            try w.writeAll(")");
        },
    }
}

/// `%name`, quoted when it has characters LLVM's assembly would not leave bare.
fn structName(w: *Writer, name: []const u8) Writer.Error!void {
    const bare = for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '_') break false;
    } else true;
    if (bare) try w.print("%{s}", .{name}) else try w.print("%\"{s}\"", .{name});
}

const Fn = struct {
    m: *const llvm.Module,
    body: ?*const llvm.Body,
    /// The `%N` of each instruction that produces a value.
    numbers: []const u32,

    fn constant(f: Fn, w: *Writer, c: llvm.Constant) Writer.Error!void {
        switch (c.value) {
            .int => |bits| if (f.m.isInt(c.type, 1)) try w.writeAll(if (bits != 0) "true" else "false") else {
                const width = f.m.types.items[c.type].int;
                const shift: u6 = @intCast(64 - @as(u32, width));
                try w.print("{d}", .{@as(i64, @bitCast(bits << shift)) >> shift});
            },
            .float => |bits| if (f.m.types.items[c.type] == .half)
                try w.print("{d}", .{@as(f16, @bitCast(@as(u16, @intCast(bits))))})
            else
                try w.print("{d}", .{@as(f32, @bitCast(bits))}),
            .undef => try w.writeAll("undef"),
            .aggregate => |elems| {
                try w.writeAll("[");
                for (elems, 0..) |e, i| {
                    if (i != 0) try w.writeAll(", ");
                    try f.typed(w, Value.constant(e));
                }
                try w.writeAll("]");
            },
        }
    }

    fn value(f: Fn, w: *Writer, v: Value) Writer.Error!void {
        switch (v.kind) {
            .global => try w.print("@{s}", .{f.m.globals.items[v.index].name}),
            .function => try w.print("@{s}", .{f.m.functions.items[v.index].name}),
            .constant => try f.constant(w, f.m.constants.items[v.index]),
            .inst => try w.print("%{d}", .{f.numbers[v.index]}),
        }
    }

    fn typed(f: Fn, w: *Writer, v: Value) Writer.Error!void {
        try typeName(w, f.m, f.m.typeOf(f.body, v));
        try w.writeByte(' ');
        try f.value(w, v);
    }

    fn inst(f: Fn, w: *Writer, i: u32) Writer.Error!void {
        const in = f.body.?.insts.items[i];
        try w.writeAll("  ");
        if (!f.m.isVoid(in.type)) try w.print("%{d} = ", .{f.numbers[i]});
        switch (in.op) {
            .binop => |x| {
                const float = f.m.types.items[in.type] == .float or f.m.types.items[in.type] == .half;
                const name = switch (x.code) {
                    .add => if (float) "fadd" else "add",
                    .sub => if (float) "fsub" else "sub",
                    .mul => if (float) "fmul" else "mul",
                    .udiv => "udiv",
                    .sdiv => if (float) "fdiv" else "sdiv",
                    .urem => "urem",
                    .srem => if (float) "frem" else "srem",
                    else => @tagName(x.code),
                };
                try w.print("{s} ", .{name});
                try f.typed(w, x.lhs);
                try w.writeAll(", ");
                try f.value(w, x.rhs);
            },
            .cast => |x| {
                try w.print("{s} ", .{@tagName(x.code)});
                try f.typed(w, x.value);
                try w.writeAll(" to ");
                try typeName(w, f.m, in.type);
            },
            .cmp => |x| {
                const name = @tagName(x.pred);
                try w.print("{s} {s} ", .{ name[0..4], name[5..] });
                try f.typed(w, x.lhs);
                try w.writeAll(", ");
                try f.value(w, x.rhs);
            },
            .select => |x| {
                try w.writeAll("select ");
                try f.typed(w, x.cond);
                try w.writeAll(", ");
                try f.typed(w, x.if_true);
                try w.writeAll(", ");
                try f.typed(w, x.if_false);
            },
            .phi => |incoming| {
                try w.writeAll("phi ");
                try typeName(w, f.m, in.type);
                for (incoming, 0..) |e, k| {
                    try w.writeAll(if (k == 0) " [ " else ", [ ");
                    try f.value(w, e.value);
                    try w.print(", bb{d} ]", .{e.block});
                }
            },
            .alloca => |x| {
                try w.writeAll("alloca ");
                try typeName(w, f.m, x.elem);
                try w.print(", align {d}", .{llvm.alignOf(f.m, x.elem)});
            },
            .load => |p| {
                try w.writeAll("load ");
                try typeName(w, f.m, in.type);
                try w.writeAll(", ");
                try f.typed(w, p);
                try w.print(", align {d}", .{llvm.alignOf(f.m, in.type)});
            },
            .store => |x| {
                try w.writeAll("store ");
                try f.typed(w, x.value);
                try w.writeAll(", ");
                try f.typed(w, x.ptr);
                try w.print(", align {d}", .{llvm.alignOf(f.m, f.m.typeOf(f.body, x.value))});
            },
            .atomicrmw => |x| {
                try w.print("atomicrmw {s} ", .{@tagName(x.code)});
                try f.typed(w, x.ptr);
                try w.writeAll(", ");
                try f.typed(w, x.value);
                try w.writeAll(" seq_cst");
            },
            .cmpxchg => |x| {
                try w.writeAll("cmpxchg ");
                try f.typed(w, x.ptr);
                try w.writeAll(", ");
                try f.typed(w, x.cmp);
                try w.writeAll(", ");
                try f.typed(w, x.new);
                try w.writeAll(" seq_cst seq_cst");
            },
            .gep => |x| {
                try w.writeAll("getelementptr ");
                try typeName(w, f.m, x.base);
                try w.writeAll(", ");
                try f.typed(w, x.ptr);
                for (x.indices) |idx| {
                    try w.writeAll(", ");
                    try f.typed(w, idx);
                }
            },
            .extractvalue => |x| {
                try w.writeAll("extractvalue ");
                try f.typed(w, x.agg);
                try w.print(", {d}", .{x.index});
            },
            .call => |x| {
                const callee = f.m.functions.items[x.callee];
                try w.writeAll("call ");
                try typeName(w, f.m, in.type);
                try w.print(" @{s}(", .{callee.name});
                for (x.args, 0..) |a, k| {
                    if (k != 0) try w.writeAll(", ");
                    try f.typed(w, a);
                }
                try w.writeAll(")");
            },
            .br => |target| try w.print("br label bb{d}", .{target}),
            .cond_br => |x| {
                try w.writeAll("br ");
                try f.typed(w, x.cond);
                try w.print(", label bb{d}, label bb{d}", .{ x.then, x.@"else" });
            },
            .ret => |r| if (r) |v| {
                try w.writeAll("ret ");
                try f.typed(w, v);
            } else try w.writeAll("ret void"),
            .@"unreachable" => try w.writeAll("unreachable"),
        }
        try w.writeByte('\n');
    }
};

fn attrSet(w: *Writer, set: []const llvm.Attr) Writer.Error!void {
    for (set, 0..) |at, i| {
        if (i != 0) try w.writeByte(' ');
        try w.writeAll(@tagName(at));
    }
}

fn header(w: *Writer, m: *const llvm.Module, f: llvm.Function, word: []const u8) Writer.Error!void {
    const t = m.types.items[f.type].function;
    try w.print("{s} ", .{word});
    try typeName(w, m, t.ret);
    try w.print(" @{s}(", .{f.name});
    for (t.params, 0..) |p, i| {
        if (i != 0) try w.writeAll(", ");
        try typeName(w, m, p);
    }
    try w.writeAll(")");
    if (f.attrs != 0) try w.print(" #{d}", .{f.attrs - 1});
}

/// Writes the listing of `m`.
pub fn print(gpa: std.mem.Allocator, w: *Writer, m: *const llvm.Module) (Writer.Error || std.mem.Allocator.Error)!void {
    const none: Fn = .{ .m = m, .body = null, .numbers = &.{} };
    var structs = false;
    for (m.types.items) |t| if (t == .@"struct") {
        try structName(w, t.@"struct".name);
        try w.writeAll(" = type { ");
        for (t.@"struct".elems, 0..) |e, i| {
            if (i != 0) try w.writeAll(", ");
            try typeName(w, m, e);
        }
        try w.writeAll(" }\n");
        structs = true;
    };
    if (structs) try w.writeByte('\n');
    for (m.globals.items) |g| {
        try w.print("@{s} = ", .{g.name});
        if (g.init == null) try w.writeAll("external ");
        if (g.space != 0) try w.print("addrspace({d}) ", .{g.space});
        try w.writeAll("global ");
        try typeName(w, m, g.type);
        if (g.init) |c| {
            try w.writeByte(' ');
            try none.value(w, Value.constant(c));
        }
        try w.print(", align {d}\n", .{g.alignment});
    }
    if (m.globals.items.len != 0) try w.writeByte('\n');
    for (m.functions.items) |f| {
        const body = f.body orelse continue;
        const numbers = try gpa.alloc(u32, body.insts.items.len);
        defer gpa.free(numbers);
        var next: u32 = 0;
        for (body.blocks.items) |b| for (b.insts.items) |i| {
            if (m.isVoid(body.insts.items[i].type)) continue;
            numbers[i] = next;
            next += 1;
        };
        try header(w, m, f, "define");
        try w.writeAll(" {\n");
        const ctx: Fn = .{ .m = m, .body = body, .numbers = numbers };
        for (body.blocks.items, 0..) |b, k| {
            try w.print("bb{d}:\n", .{k});
            for (b.insts.items) |i| try ctx.inst(w, i);
        }
        try w.writeAll("}\n\n");
    }
    for (m.functions.items) |f| {
        if (f.body != null) continue;
        try header(w, m, f, "declare");
        try w.writeByte('\n');
    }
    for (m.attr_sets.items, 0..) |set, i| {
        if (i == 0) try w.writeByte('\n');
        try w.print("attributes #{d} = {{ ", .{i});
        try attrSet(w, set);
        try w.writeAll(" }\n");
    }
    if (m.named.items.len != 0) try w.writeByte('\n');
    for (m.named.items) |n| {
        try w.print("!{s} = !{{", .{n.name});
        for (n.nodes, 0..) |id, i| try w.print("{s}!{d}", .{ if (i == 0) "" else ", ", id });
        try w.writeAll("}\n");
    }
    for (m.metadata.items, 0..) |node, id| {
        try w.print("!{d} = ", .{id});
        switch (node) {
            .string => |s| try w.print("!\"{s}\"", .{s}),
            .value => |v| try none.typed(w, v),
            .node => |elems| {
                try w.writeAll("!{");
                for (elems, 0..) |e, i| {
                    if (i != 0) try w.writeAll(", ");
                    if (e) |x| try w.print("!{d}", .{x}) else try w.writeAll("null");
                }
                try w.writeAll("}");
            },
        }
        try w.writeByte('\n');
    }
}

/// The listing of `m`, owned by the caller.
pub fn listing(gpa: std.mem.Allocator, m: *const llvm.Module) std.mem.Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    print(gpa, &out.writer, m) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

test "a function of parameters that returns a value lists its type, its return and a metadata value naming it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: llvm.Module = .{};
    const void_t = try m.intern(a, .void);
    const i32_t = try m.int(a, 32);
    const f_t = try m.intern(a, .{ .function = .{ .ret = i32_t, .params = &.{ i32_t, i32_t } } });
    const f_ptr = try m.intern(a, .{ .pointer = .{ .pointee = f_t, .space = 0 } });
    const zero = try m.constInt(a, i32_t, 0);
    const body = try a.create(llvm.Body);
    body.* = .{};
    try body.blocks.append(a, .{});
    try body.insts.append(a, .{ .op = .{ .ret = zero }, .type = void_t });
    try body.blocks.items[0].insts.append(a, 0);
    try m.functions.append(a, .{ .name = "f", .type = f_t, .ptr_type = f_ptr, .body = body });
    _ = try m.md(a, .{ .value = .{ .kind = .function, .index = 0 } });
    try std.testing.expectEqualStrings(
        \\define i32 @f(i32, i32) {
        \\bb0:
        \\  ret i32 0
        \\}
        \\
        \\!0 = i32 (i32, i32)* @f
        \\
    , try listing(a, &m));
}
