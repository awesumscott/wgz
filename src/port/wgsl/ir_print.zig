//! A deterministic text dump of an IR module, for the golden tests (`golden.zig`) and for reading. Instruction ids are the
//! function-local ones (`%3`), globals `@1`, locals `$0`, functions `fn#2`; types are printed as Tint names them.
//! Spans are not printed, so an edit that only moves code does not change a dump.
const std = @import("std");
const ir = @import("ir.zig");
const types = @import("types.zig");

const Writer = std.Io.Writer;
const Error = Writer.Error;

/// Writes `m` as text: the structs with their layout, the globals, the constants used by name, every function and the entry points.
pub fn print(w: *Writer, m: *const ir.Module) Error!void {
    var p: Printer = .{ .w = w, .m = m };
    try p.module();
}

const Printer = struct {
    w: *Writer,
    m: *const ir.Module,
    f: *const ir.Function = undefined,

    fn ty(p: *Printer, t: types.TypeId) Error!void {
        try p.m.types.format(p.w, t);
    }

    fn module(p: *Printer) Error!void {
        const w = p.w;
        for (p.m.types.structs.items) |s| {
            try w.print("struct {s} size {d} align {d} {{", .{ s.name, s.size, s.align_ });
            for (s.members) |member| {
                try w.print(" {s}: ", .{member.name});
                try p.ty(member.type);
                try w.print(" @{d},", .{member.offset});
            }
            try w.writeAll(" }\n");
        }
        for (p.m.globals, 0..) |g, i| {
            try w.print("global @{d} \"{s}\" {s} {s}", .{ i, g.name, @tagName(g.space), @tagName(g.access) });
            if (g.binding) |b| try w.print(" group({d}) binding({d})", .{ b.group, b.binding });
            try w.writeAll(" : ");
            try p.ty(g.type);
            if (g.init) |c| {
                try w.writeAll(" = ");
                try p.constant(c);
            }
            try w.writeByte('\n');
        }
        for (p.m.functions, 0..) |*f, i| {
            p.f = f;
            try p.function(@intCast(i));
        }
        for (p.m.entry_points) |ep| try p.entryPoint(ep);
    }

    /// `x` with WGSL's `suffix` (`f`, `h`), and a `.0` when it would read as an integer.
    fn float(w: *std.Io.Writer, x: anytype, suffix: u8) Error!void {
        var buf: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}", .{x}) catch unreachable; // an f32 prints in well under 64 bytes
        try w.writeAll(text);
        if (std.mem.indexOfAny(u8, text, ".e") == null) try w.writeAll(".0");
        try w.writeByte(suffix);
    }

    fn constant(p: *Printer, c: ir.ConstId) Error!void {
        try p.value(p.m.constants[c].value);
    }

    fn value(p: *Printer, v: ir.Value) Error!void {
        const w = p.w;
        switch (v) {
            .bool => |x| try w.writeAll(if (x) "true" else "false"),
            .i32 => |x| try w.print("{d}i", .{x}),
            .u32 => |x| try w.print("{d}u", .{x}),
            .i64 => |x| try w.print("{d}li", .{x}),
            .u64 => |x| try w.print("{d}lu", .{x}),
            .f32 => |x| try float(w, x, 'f'),
            .f16 => |x| try float(w, x, 'h'),
            // Never in a verified module; printed so that a module the verifier rejects can still be read.
            .abstract_int => |x| try w.print("{d}ia", .{x}),
            .abstract_float => |x| try w.print("{d}fa", .{x}),
            .splat => |s| {
                try w.writeAll("splat(");
                try p.value(s.elem.*);
                try w.print(" x {d})", .{s.count});
            },
            .composite => |items| {
                try w.writeByte('(');
                for (items, 0..) |item, i| {
                    if (i > 0) try w.writeAll(", ");
                    try p.value(item);
                }
                try w.writeByte(')');
            },
        }
    }

    fn function(p: *Printer, id: u32) Error!void {
        const w = p.w;
        const f = p.f;
        try w.print("fn#{d} \"{s}\"(", .{ id, f.name });
        for (f.params, 0..) |param, i| {
            if (i > 0) try w.writeAll(", ");
            try w.print("{s}: ", .{param.name});
            try p.ty(param.type);
        }
        try w.writeByte(')');
        if (f.result) |r| {
            try w.writeAll(" -> ");
            try p.ty(r);
        }
        try w.writeAll(" {\n");
        for (f.locals, 0..) |l, i| {
            try w.print("  local ${d} \"{s}\" : ", .{ i, l.name });
            try p.ty(l.type);
            try w.writeByte('\n');
        }
        try p.block(f.body, 1);
        try w.writeAll("}\n");
    }

    fn indent(p: *Printer, depth: u32) Error!void {
        for (0..depth) |_| try p.w.writeAll("  ");
    }

    fn block(p: *Printer, b: ir.Block, depth: u32) Error!void {
        for (b) |id| try p.inst(id, depth);
    }

    fn ids(p: *Printer, list: []const ir.InstId) Error!void {
        for (list) |id| try p.w.print(" %{d}", .{id});
    }

    fn inst(p: *Printer, id: ir.InstId, depth: u32) Error!void {
        const w = p.w;
        const in = p.f.insts[id];
        try p.indent(depth);
        if (in.type != null) try w.print("%{d} = ", .{id});
        switch (in.op) {
            .constant => |c| {
                try w.writeAll("const ");
                try p.constant(c);
            },
            .param => |n| try w.print("param {d}", .{n}),
            .global_ptr => |g| try w.print("global_ptr @{d} \"{s}\"", .{ g, p.m.globals[g].name }),
            .local_ptr => |l| try w.print("local_ptr ${d} \"{s}\"", .{ l, p.f.locals[l].name }),
            .load => |a| try w.print("load %{d}", .{a}),
            .access => |a| try w.print("access %{d} %{d}{s}", .{ a.base, a.index, if (a.spill) " spill" else "" }),
            .access_const => |a| try w.print("access_const %{d} [{d}]", .{ a.base, a.index }),
            .swizzle => |s| {
                try w.print("swizzle %{d} .", .{s.base});
                for (s.comps[0..s.n]) |c| try w.writeByte("xyzw"[c]);
            },
            .splat => |a| try w.print("splat %{d}", .{a}),
            .compose => |parts| {
                try w.writeAll("compose");
                try p.ids(parts);
            },
            .convert => |a| try w.print("convert %{d}", .{a}),
            .unary => |u| try w.print("{s} %{d}", .{ @tagName(u.op), u.arg }),
            .binary => |b| try w.print("{s} %{d} %{d}", .{ @tagName(b.op), b.lhs, b.rhs }),
            .select => |s| try w.print("select %{d} ? %{d} : %{d}", .{ s.cond, s.if_true, s.if_false }),
            .builtin => |b| {
                try w.print("{s}", .{@tagName(b.fn_)});
                try p.ids(b.args);
            },
            .sample => |s| {
                try w.print("sample %{d} %{d} %{d}", .{ s.texture, s.sampler, s.coords });
                switch (s.level) {
                    .auto => {},
                    .lod => |l| try w.print(" lod %{d}", .{l}),
                }
                if (s.offset) |o| {
                    try w.writeAll(" offset ");
                    try p.constant(o);
                }
            },
            .load_texel => |t| {
                try w.print("load_texel %{d} %{d}", .{ t.texture, t.coords });
                if (t.level) |l| try w.print(" level %{d}", .{l});
            },
            .store_texel => |t| try w.print("store_texel %{d} %{d} %{d}", .{ t.texture, t.coords, t.value }),
            .dimensions => |d| {
                try w.print("dimensions %{d}", .{d.texture});
                if (d.level) |l| try w.print(" level %{d}", .{l});
            },
            .call => |c| {
                try w.print("call fn#{d} \"{s}\"", .{ c.func, p.m.functions[c.func].name });
                try p.ids(c.args);
            },
            .store => |s| try w.print("store %{d} %{d}", .{ s.ptr, s.value }),
            .if_ => |i| {
                try w.print("if %{d} {{\n", .{i.cond});
                try p.block(i.then, depth + 1);
                try p.indent(depth);
                try w.writeAll("} else {\n");
                try p.block(i.else_, depth + 1);
                try p.indent(depth);
                try w.writeByte('}');
            },
            .loop => |l| {
                try w.writeAll("loop {\n");
                try p.block(l.body, depth + 1);
                try p.indent(depth);
                try w.writeAll("} continuing {\n");
                try p.block(l.continuing, depth + 1);
                try p.indent(depth);
                try w.writeByte('}');
            },
            .break_ => try w.writeAll("break"),
            .continue_ => try w.writeAll("continue"),
            .return_ => |r| {
                try w.writeAll("return");
                if (r) |v| try w.print(" %{d}", .{v});
            },
            .discard => try w.writeAll("discard"),
            .barrier => |b| try w.print("{t}_barrier", .{b}),
            .atomic => |a| {
                try w.print("atomic_{t} %{d}", .{ a.op, a.ptr });
                try p.ids(a.args);
            },
            .subgroup => |g| {
                try w.print("subgroup_{t}", .{g.op});
                try p.ids(g.args);
            },
        }
        if (in.type) |t| {
            try w.writeAll(" : ");
            try p.ty(t);
        }
        try w.writeByte('\n');
    }

    fn entryPoint(p: *Printer, ep: ir.EntryPoint) Error!void {
        const w = p.w;
        try w.print("entry {s} \"{s}\" fn#{d}", .{ @tagName(ep.stage), ep.name, ep.function });
        if (ep.workgroup_size) |s| try w.print(" workgroup_size({d}, {d}, {d})", .{ s[0], s[1], s[2] });
        try w.writeByte('\n');
        for ([_][]const ir.Io{ ep.inputs, ep.outputs }, [_][]const u8{ "in", "out" }) |list, direction| {
            for (list) |io| {
                try w.print("  {s}", .{direction});
                if (io.param) |param| try w.print(" param {d}", .{param}) else try w.writeAll(" result");
                if (io.member) |member| try w.print(" member {d}", .{member});
                switch (io.kind) {
                    .builtin => |b| try w.print(" builtin({s})", .{@tagName(b)}),
                    .location => |loc| {
                        try w.print(" location({d}) {s},{s}", .{ loc.n, @tagName(loc.interpolation.type), @tagName(loc.interpolation.sampling) });
                        if (loc.blend_src) |b| try w.print(" blend_src({d})", .{b});
                    },
                }
                if (io.invariant) try w.writeAll(" invariant");
                try w.writeAll(" : ");
                try p.ty(io.type);
                try w.writeByte('\n');
            }
        }
        if (ep.resources.len > 0) {
            try w.writeAll("  resources");
            for (ep.resources) |g| try w.print(" @{d}", .{g});
            try w.writeByte('\n');
        }
    }
};
