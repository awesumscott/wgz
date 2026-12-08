//! Helpers shared by the front end's test files and by `case_tests.zig`: the parse/render round trip,
//! the no-crash exercise of every phase so far (lexing through name resolution), and the byte-level mutator behind the no-crash loops.
const std = @import("std");
const lexer = @import("lexer.zig");
const templates = @import("templates.zig");
const parser = @import("parser.zig");
const resolve = @import("resolve.zig");
const check = @import("check.zig");
const interface = @import("interface.zig");
const uniformity = @import("uniformity.zig");
const types = @import("types.zig");
const ast = @import("ast.zig");
const source = @import("source.zig");
const diag = @import("diag.zig");
const lower = @import("lower.zig");
const ir_verify = @import("ir_verify.zig");

/// Parses `text` (which must parse), renders it, parses the output and checks the trees are identical and that
/// rendering is a fixed point. Returns the canonical text, allocated from `gpa` (an arena).
pub fn expectRoundTrip(gpa: std.mem.Allocator, text: []const u8) ![]const u8 {
    const first = try parser.parse(gpa, text);
    if (first.diagnostic) |d| {
        const lc = source.lineCol(text, d.span.start);
        std.debug.print("unexpected error {d}:{d} '{s}'\n", .{ lc.line, lc.col, d.message });
        return error.TestUnexpectedResult;
    }
    var out: std.Io.Writer.Allocating = .init(gpa);
    try first.ast.render(&out.writer);
    const canonical = out.written();
    const second = try parser.parse(gpa, canonical);
    if (second.diagnostic) |d| {
        const lc = source.lineCol(canonical, d.span.start);
        std.debug.print("rendered text does not parse: {d}:{d} '{s}'\n{s}\n", .{ lc.line, lc.col, d.message, canonical });
        return error.TestUnexpectedResult;
    }
    var d1: std.Io.Writer.Allocating = .init(gpa);
    var d2: std.Io.Writer.Allocating = .init(gpa);
    try first.ast.dump(&d1.writer);
    try second.ast.dump(&d2.writer);
    try std.testing.expectEqualStrings(d1.written(), d2.written());
    var again: std.Io.Writer.Allocating = .init(gpa);
    try second.ast.render(&again.writer);
    try std.testing.expectEqualStrings(canonical, again.written());
    return canonical;
}

/// Lexes, discovers templates, parses, resolves and types `text`, rendering every diagnostic and round-tripping what parses. A
/// module that resolves has a reference for every identifier and each module-scope declaration once, after the ones it depends
/// on; one that also types has a type for every literal and name.
pub fn exercise(arena: std.mem.Allocator, text: []const u8) !void {
    const r = try lexer.lex(arena, text);
    try std.testing.expect(r.tokens.len > 0);
    try std.testing.expectEqual(lexer.Tag.eof, r.tokens[r.tokens.len - 1].tag);
    var prev_end: u32 = 0;
    for (r.tokens) |t| {
        try std.testing.expect(t.start >= prev_end);
        try std.testing.expect(t.start + t.len <= text.len);
        prev_end = t.start + t.len;
    }
    const out = try templates.discover(arena, r.tokens);
    try std.testing.expectEqual(lexer.Tag.eof, out[out.len - 1].tag);
    prev_end = 0;
    for (out) |t| {
        try std.testing.expect(t.start >= prev_end);
        try std.testing.expect(t.start + t.len <= text.len);
        prev_end = t.start + t.len;
    }
    if (r.diagnostic) |d| {
        try std.testing.expect(d.span.start <= text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
    }
    const parsed = try parser.parse(arena, text);
    if (parsed.diagnostic) |d| {
        try std.testing.expect(d.span.start <= text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
    } else {
        _ = try expectRoundTrip(arena, text);
        try exerciseResolve(arena, text, parsed.ast);
    }
}

fn exerciseResolve(arena: std.mem.Allocator, text: []const u8, tree: ast.Ast) !void {
    const lits = try check.scanLiterals(arena, tree);
    if (lits.diagnostic) |d| {
        try std.testing.expect(d.span.start < text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
    }
    const res = try resolve.resolve(arena, tree);
    try std.testing.expectEqual(tree.nodes.len, res.refs.len);
    if (res.diagnostic) |d| {
        try std.testing.expect(d.span.start <= text.len);
        for (d.notes) |n| try std.testing.expect(n.span.start <= text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
        try std.testing.expectEqual(@as(usize, 0), res.order.len);
        return;
    }
    const root = tree.data(0);
    var globals: usize = 0;
    for (tree.list(root.lhs, root.rhs)) |n| switch (tree.tag(n)) {
        .fn_decl, .var_decl, .const_decl, .struct_decl => globals += 1,
        else => {},
    };
    try std.testing.expectEqual(globals, res.order.len);
    if (lits.diagnostic == null) try exerciseCheck(arena, text, tree, res, lits);
    for (res.refs, 0..) |maybe, i| {
        const ref = maybe orelse continue;
        try std.testing.expectEqual(ast.Tag.ident, tree.tag(@intCast(i)));
        if (ref == .decl) try std.testing.expect(ref.decl < tree.nodes.len);
    }
}

/// Applies one to four random edits (byte flip, deletion, splice from `pool`) to `buf[0..len]` and returns the new length.
/// `buf` must have room for the splices (they are skipped when it does not).
pub fn mutate(rand: std.Random, buf: []u8, len_in: usize, pool: []const []const u8) usize {
    var len = len_in;
    for (0..1 + rand.uintLessThan(usize, 4)) |_| {
        switch (rand.uintLessThan(u8, 3)) {
            0 => if (len > 0) { // byte flip
                buf[rand.uintLessThan(usize, len)] = rand.int(u8);
            },
            1 => if (len > 0) { // deletion
                const at = rand.uintLessThan(usize, len);
                const n = @min(1 + rand.uintLessThan(usize, 8), len - at);
                std.mem.copyForwards(u8, buf[at..], buf[at + n .. len]);
                len -= n;
            },
            else => { // splice a slice of another sample in
                const other = pool[rand.uintLessThan(usize, pool.len)];
                const from = rand.uintLessThan(usize, other.len);
                const n = @min(1 + rand.uintLessThan(usize, 16), other.len - from);
                if (len + n <= buf.len) {
                    const at = rand.uintLessThan(usize, len + 1);
                    std.mem.copyBackwards(u8, buf[at + n .. len + n], buf[at..len]);
                    @memcpy(buf[at..][0..n], other[from..][0..n]);
                    len += n;
                }
            },
        }
    }
    return len;
}

/// Types a module that resolved: a diagnostic is renderable and in range; a clean module has a type for every literal and
/// every name that refers to a declaration, and no constant value of a node that has no type.
fn exerciseCheck(arena: std.mem.Allocator, text: []const u8, tree: ast.Ast, res: resolve.Resolution, lits: check.Literals) !void {
    const checked = try check.check(arena, tree, res, lits);
    try std.testing.expectEqual(tree.nodes.len, checked.node_types.len);
    if (checked.diagnostic) |d| {
        try std.testing.expect(d.span.start <= text.len and d.span.end() <= text.len);
        for (d.notes) |n| try std.testing.expect(n.span.start <= text.len and n.span.end() <= text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
        return;
    }
    for (tree.nodes.items(.tag), 0..) |tag, i| switch (tag) {
        .int_literal, .float_literal, .bool_literal => try std.testing.expect(checked.node_types[i] != types.TypeId.invalid),
        else => {},
    };
    var it = checked.values.keyIterator();
    while (it.next()) |k| try std.testing.expect(checked.node_types[k.*] != types.TypeId.invalid);
    try exerciseInterface(tree, checked);
    if (try uniformity.analyze(arena, tree, res, &checked)) |d| {
        try std.testing.expect(d.span.start <= text.len and d.span.end() <= text.len);
        try std.testing.expect(std.mem.endsWith(u8, d.message, "must only be called from uniform control flow") or std.mem.endsWith(u8, d.message, "to be uniform"));
        for (d.notes) |n| try std.testing.expect(n.span.start <= text.len and n.span.end() <= text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
        return;
    }
    // Whatever the front end accepts lowers to a module that satisfies the IR's invariants.
    const module = (try lower.lower(arena, tree, res, checked)).module.?;
    if (try ir_verify.verify(arena, &module)) |violation| {
        std.debug.print("IR violation: {f}\n{s}\n", .{ violation, text });
        return error.TestUnexpectedResult;
    }
}

/// A module that checked clean has an interface in which every global is a `var` (bound exactly when it is a resource), and
/// every entry point is a function whose used variables are globals in declaration order, whose resources are the bound ones
/// among them, and whose inputs and outputs have a type and unique locations.
fn exerciseInterface(tree: ast.Ast, checked: check.Checked) !void {
    const iface = checked.interface;
    for (iface.globals, 0..) |g, i| {
        try std.testing.expectEqual(ast.Tag.var_decl, tree.tag(g.node));
        if (i > 0) try std.testing.expect(iface.globals[i - 1].node < g.node);
        const resource = g.space == .uniform or g.space == .storage or g.space == .handle;
        try std.testing.expectEqual(resource, g.binding != null);
        try std.testing.expect(checked.pool.sizeOf(g.type) > 0);
    }
    for (iface.entry_points) |ep| {
        try std.testing.expectEqual(ast.Tag.fn_decl, tree.tag(ep.function));
        try std.testing.expectEqual(ep.stage == .compute, ep.workgroup_size != null);
        var last: ast.Index = 0;
        var bound: usize = 0;
        for (ep.used) |v| {
            try std.testing.expect(v > last);
            last = v;
            for (iface.globals) |g| {
                if (g.node == v and g.binding != null) bound += 1;
            }
        }
        try std.testing.expectEqual(bound, ep.resources.len);
        for ([_][]const interface.Io{ ep.inputs, ep.outputs }) |ios| {
            for (ios, 0..) |io, i| {
                try std.testing.expect(io.type != types.TypeId.invalid);
                if (io.kind != .location) continue;
                for (ios[0..i]) |other| {
                    // The two `@blend_src` outputs share location 0.
                    if (other.kind == .location) try std.testing.expect(other.kind.location.n != io.kind.location.n or other.kind.location.blend_src != io.kind.location.blend_src);
                }
            }
        }
    }
}
