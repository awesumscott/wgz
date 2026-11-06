//! Static completeness check for the JS shim.
//!
//! Parses a wasm binary's import section and verifies that every imported function is defined by `web/wgz.js` (a
//! method-style entry `name(args) {` inside the `wgpu`/`env` import tables) and that the declared parameter count
//! matches the function's arity in the wasm signature.
//!
//! usage: check_imports <file.wasm> <wgz.js> [app_import ...]    (exit 1 on any missing import or arity mismatch)
//!        Names after wgz.js are imports the app supplies itself (start's `imports` option); they are accepted without a shim definition.
//!        check_imports <file.wasm> --list                       (print imports with signatures)
//!        check_imports <file.wasm> --port <port.zig>            (the same check of the `wgpu*` imports against the Zig port's
//!        `pub export fn wgpuName(...)` declarations, so the shim and the port are measured against one list)
const std = @import("std");

/// One imported wasm function.
pub const Import = struct {
    module: []const u8,
    name: []const u8,
    /// Value-type bytes of the parameters (0x7F i32, 0x7E i64, 0x7D f32, 0x7C f64).
    params: []const u8,
    results: []const u8,
};

/// Why a wasm binary could not be read.
pub const ParseError = error{ NotWasm, Truncated, NonFunctionImport } || std.mem.Allocator.Error;

const Reader = struct {
    d: []const u8,
    i: usize = 0,

    fn byte(r: *Reader) ParseError!u8 {
        if (r.i >= r.d.len) return error.Truncated;
        defer r.i += 1;
        return r.d[r.i];
    }

    fn leb(r: *Reader) ParseError!usize {
        var v: usize = 0;
        var shift: u6 = 0;
        while (true) {
            const b = try r.byte();
            v |= @as(usize, b & 0x7F) << shift;
            if (b & 0x80 == 0) return v;
            shift += 7;
            if (shift >= 63) return error.Truncated;
        }
    }

    fn bytes(r: *Reader, n: usize) ParseError![]const u8 {
        if (n > r.d.len - r.i) return error.Truncated;
        defer r.i += n;
        return r.d[r.i..][0..n];
    }
};

/// Imports of the wasm binary `d`, in declaration order. Slices point into `d` or `arena`. Only function imports are supported.
pub fn parseImports(arena: std.mem.Allocator, d: []const u8) ParseError![]Import {
    if (d.len < 8 or !std.mem.eql(u8, d[0..4], "\x00asm")) return error.NotWasm;
    var r: Reader = .{ .d = d, .i = 8 };
    var types: std.ArrayList([2][]const u8) = .empty;
    var out: std.ArrayList(Import) = .empty;
    while (r.i < d.len) {
        const sid = try r.byte();
        const size = try r.leb();
        if (size > d.len - r.i) return error.Truncated;
        const end = r.i + size;
        switch (sid) {
            1 => for (0..try r.leb()) |_| {
                _ = try r.byte(); // 0x60
                const params = try r.bytes(try r.leb());
                const results = try r.bytes(try r.leb());
                try types.append(arena, .{ params, results });
            },
            2 => for (0..try r.leb()) |_| {
                const module = try r.bytes(try r.leb());
                const name = try r.bytes(try r.leb());
                if (try r.byte() != 0) return error.NonFunctionImport;
                const t = try r.leb();
                if (t >= types.items.len) return error.Truncated;
                try out.append(arena, .{ .module = module, .name = name, .params = types.items[t][0], .results = types.items[t][1] });
            },
            else => {},
        }
        r.i = end;
    }
    return out.items;
}

/// Parameter counts of the method-style entries (`name(a, b) {`, at 4+ spaces or 2+ tabs of indentation, optionally
/// `async`) in the shim source `src`, keyed by name. A later entry of the same name replaces an earlier one.
pub fn parseShimArities(arena: std.mem.Allocator, src: []const u8) std.mem.Allocator.Error!std.StringHashMapUnmanaged(usize) {
    var defs: std.StringHashMapUnmanaged(usize) = .empty;
    var lines = std.mem.splitScalar(u8, src, '\n');
    var pos: usize = 0;
    while (lines.next()) |ln| : (pos += ln.len + 1) {
        const indent = indentOf(ln);
        if (indent == 0) continue;
        var rest = ln[indent..];
        if (std.mem.startsWith(u8, rest, "async ")) rest = rest["async ".len..];
        var n: usize = 0;
        while (n < rest.len and (std.ascii.isAlphanumeric(rest[n]) or rest[n] == '_')) n += 1;
        if (n == 0 or n >= rest.len or rest[n] != '(') continue;
        const after = src[pos + (ln.len - rest.len) + n + 1 ..];
        const close = std.mem.indexOfScalar(u8, after, ')') orelse continue;
        const tail = std.mem.trimStart(u8, after[close + 1 ..], &std.ascii.whitespace);
        if (tail.len == 0 or tail[0] != '{') continue;
        var arity: usize = 0;
        var parts = std.mem.splitScalar(u8, after[0..close], ',');
        while (parts.next()) |p| {
            if (std.mem.trim(u8, p, &std.ascii.whitespace).len != 0) arity += 1;
        }
        try defs.put(arena, rest[0..n], arity);
    }
    return defs;
}

/// Parameter counts of the `pub export fn wgpu...(` declarations (at column 0) in the Zig port source `src`, keyed by name.
/// The parameter list may span lines; its end is the parenthesis matching the opening one.
pub fn parsePortArities(arena: std.mem.Allocator, src: []const u8) std.mem.Allocator.Error!std.StringHashMapUnmanaged(usize) {
    const prefix = "pub export fn ";
    var defs: std.StringHashMapUnmanaged(usize) = .empty;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, src, at, prefix)) |start| {
        at = start + prefix.len;
        if (start != 0 and src[start - 1] != '\n') continue;
        const open = std.mem.indexOfScalarPos(u8, src, at, '(') orelse break;
        const name = src[at..open];
        if (!std.mem.startsWith(u8, name, "wgpu")) continue;
        var depth: usize = 1;
        var arity: usize = 0;
        var seen = false; // a token since the last top-level comma
        var k = open + 1;
        while (k < src.len and depth > 0) : (k += 1) {
            switch (src[k]) {
                '(', '[' => {
                    depth += 1;
                    seen = true;
                },
                ')', ']' => depth -= 1,
                ',' => if (depth == 1) {
                    if (seen) arity += 1;
                    seen = false;
                },
                ' ', '\t', '\r', '\n' => {},
                else => seen = true,
            }
        }
        if (seen) arity += 1;
        try defs.put(arena, name, arity);
    }
    return defs;
}

/// Length of the leading indentation of `ln` if it is 4+ spaces or 2+ tabs, else 0.
fn indentOf(ln: []const u8) usize {
    var n: usize = 0;
    while (n < ln.len and ln[n] == ' ') n += 1;
    if (n >= 4) return n;
    n = 0;
    while (n < ln.len and ln[n] == '\t') n += 1;
    return if (n >= 2) n else 0;
}

/// Compares `imports` with the definitions `defs` (of the shim, or of the port when `who` is "port"), writing a `MISSING` / `ARITY`
/// line per problem and a summary line. Names in `app` are accepted without a definition. Returns whether everything matched.
pub fn report(w: *std.Io.Writer, imports: []const Import, defs: std.StringHashMapUnmanaged(usize), app: []const []const u8, who: []const u8) !bool {
    var missing: usize = 0;
    var bad: usize = 0;
    for (imports) |im| {
        if (isApp(app, im.name)) continue;
        if (!defs.contains(im.name)) {
            try w.print("MISSING {s}.{s}\n", .{ im.module, im.name });
            missing += 1;
        }
    }
    for (imports) |im| {
        if (isApp(app, im.name)) continue;
        const have = defs.get(im.name) orelse continue;
        if (have != im.params.len) {
            try w.print("ARITY {s}.{s}: wasm has {d} params, {s} declares {d}\n", .{ im.module, im.name, im.params.len, who, have });
            bad += 1;
        }
    }
    try w.print("{d} imports, {d} missing, {d} arity mismatches\n", .{ imports.len, missing, bad });
    return missing == 0 and bad == 0;
}

fn isApp(app: []const []const u8, name: []const u8) bool {
    for (app) |a| if (std.mem.eql(u8, a, name)) return true;
    return false;
}

fn typeName(b: u8) []const u8 {
    return switch (b) {
        0x7F => "i32",
        0x7E => "i64",
        0x7D => "f32",
        0x7C => "f64",
        else => "?",
    };
}

fn listImports(w: *std.Io.Writer, imports: []const Import) !void {
    for (imports) |im| {
        try w.print("{s}.{s}(", .{ im.module, im.name });
        for (im.params, 0..) |p, k| try w.print("{s}{s}", .{ if (k == 0) "" else ", ", typeName(p) });
        try w.writeAll(") -> ");
        if (im.results.len == 0) try w.writeAll("void");
        for (im.results, 0..) |p, k| try w.print("{s}{s}", .{ if (k == 0) "" else ", ", typeName(p) });
        try w.writeAll("\n");
    }
}

/// Entry point; see the file doc for usage.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    const w = &out.writer;
    const ok = run(arena, io, w, argv[1..]) catch |e| blk: {
        try w.print("check_imports: {s}\n", .{@errorName(e)});
        break :blk false;
    };
    try std.Io.File.stdout().writeStreamingAll(io, out.written());
    if (!ok) std.process.exit(1);
}

fn run(arena: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, args: []const [:0]const u8) !bool {
    if (args.len < 2) {
        try w.writeAll("usage: check_imports <file.wasm> <wgz.js> [app_import ...]\n       check_imports <file.wasm> --list\n");
        return false;
    }
    const wasm = try std.Io.Dir.cwd().readFileAlloc(io, args[0], arena, .unlimited);
    const imports = try parseImports(arena, wasm);
    if (std.mem.eql(u8, args[1], "--list")) {
        try listImports(w, imports);
        return true;
    }
    if (std.mem.eql(u8, args[1], "--port")) {
        if (args.len != 3) return error.Usage;
        const src = try std.Io.Dir.cwd().readFileAlloc(io, args[2], arena, .unlimited);
        var gpu_imports: std.ArrayList(Import) = .empty;
        for (imports) |im| {
            if (std.mem.startsWith(u8, im.name, "wgpu")) try gpu_imports.append(arena, im);
        }
        return report(w, gpu_imports.items, try parsePortArities(arena, src), &.{}, "port");
    }
    const src = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .unlimited);
    const defs = try parseShimArities(arena, src);
    const app: []const []const u8 = @ptrCast(args[2..]);
    return report(w, imports, defs, app, "shim");
}

/// A wasm module importing `env.<name>` functions with the given parameter counts (all i32, no results).
fn testWasm(arena: std.mem.Allocator, specs: []const struct { []const u8, u8 }) ![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(arena, "\x00asm\x01\x00\x00\x00");
    var t: std.ArrayList(u8) = .empty;
    try t.append(arena, @intCast(specs.len));
    for (specs) |s| {
        try t.appendSlice(arena, &.{ 0x60, s[1] });
        for (0..s[1]) |_| try t.append(arena, 0x7F);
        try t.append(arena, 0);
    }
    try b.appendSlice(arena, &.{ 1, @intCast(t.items.len) });
    try b.appendSlice(arena, t.items);
    var im: std.ArrayList(u8) = .empty;
    try im.append(arena, @intCast(specs.len));
    for (specs, 0..) |s, k| {
        try im.appendSlice(arena, &.{ 3, 'e', 'n', 'v', @intCast(s[0].len) });
        try im.appendSlice(arena, s[0]);
        try im.appendSlice(arena, &.{ 0, @intCast(k) });
    }
    try b.appendSlice(arena, &.{ 2, @intCast(im.items.len) });
    try b.appendSlice(arena, im.items);
    return b.items;
}

test "imports are read from the type and import sections" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const wasm = try testWasm(ar.allocator(), &.{ .{ "wgpuA", 2 }, .{ "wgpuB", 0 } });
    const ims = try parseImports(ar.allocator(), wasm);
    try std.testing.expectEqual(@as(usize, 2), ims.len);
    try std.testing.expectEqualStrings("env", ims[0].module);
    try std.testing.expectEqualStrings("wgpuA", ims[0].name);
    try std.testing.expectEqual(@as(usize, 2), ims[0].params.len);
    try std.testing.expectEqual(@as(usize, 0), ims[1].params.len);
}

test "a non-wasm or truncated file is rejected" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    try std.testing.expectError(error.NotWasm, parseImports(ar.allocator(), "hello world"));
    const wasm = try testWasm(ar.allocator(), &.{.{ "wgpuA", 2 }});
    try std.testing.expectError(error.Truncated, parseImports(ar.allocator(), wasm[0 .. wasm.len - 3]));
}

test "a non-function import is rejected" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const wasm = "\x00asm\x01\x00\x00\x00" ++ "\x02\x06\x01\x01m\x01n\x02";
    try std.testing.expectError(error.NonFunctionImport, parseImports(ar.allocator(), wasm));
}

test "shim arities come from method-style entries at table depth" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const src =
        "const x = {\n" ++
        "\twgpu: {\n" ++
        "\t\twgpuA(a, b) {\n" ++
        "\t\t},\n" ++
        "\t\tasync wgpuB() {\n" ++
        "\t\t},\n" ++
        "\t\twgpuC(a,\n\t\t\tb, c) {\n" ++
        "\t\t\tif (a) {\n" ++
        "\t\t},\n" ++
        "\t},\n" ++
        "    spaces(a) {\n" ++
        "}\n" ++
        "top(a) {\n" ++
        "\tonetab(a) {\n";
    const d = try parseShimArities(ar.allocator(), src);
    try std.testing.expectEqual(@as(usize, 2), d.get("wgpuA").?);
    try std.testing.expectEqual(@as(usize, 0), d.get("wgpuB").?);
    try std.testing.expectEqual(@as(usize, 3), d.get("wgpuC").?);
    try std.testing.expectEqual(@as(usize, 1), d.get("spaces").?);
    try std.testing.expect(!d.contains("top"));
    try std.testing.expect(!d.contains("onetab"));
    try std.testing.expect(!d.contains("wgpu"));
}

test "report flags missing, arity-mismatched and accepts app imports" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const ims = try parseImports(a, try testWasm(a, &.{ .{ "ok", 1 }, .{ "gone", 0 }, .{ "arity", 2 }, .{ "demo_note", 1 } }));
    var defs: std.StringHashMapUnmanaged(usize) = .empty;
    try defs.put(a, "ok", 1);
    try defs.put(a, "arity", 3);
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expect(!try report(&aw.writer, ims, defs, &.{"demo_note"}, "shim"));
    try std.testing.expectEqualStrings(
        "MISSING env.gone\nARITY env.arity: wasm has 2 params, shim declares 3\n4 imports, 1 missing, 1 arity mismatches\n",
        aw.written(),
    );
    aw.clearRetainingCapacity();
    try std.testing.expect(try report(&aw.writer, ims[0..1], defs, &.{}, "shim"));
    try std.testing.expectEqualStrings("1 imports, 0 missing, 0 arity mismatches\n", aw.written());
}

test "list prints signatures" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const ims = try parseImports(a, try testWasm(a, &.{ .{ "f", 2 }, .{ "g", 0 } }));
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try listImports(&aw.writer, ims);
    try std.testing.expectEqualStrings("env.f(i32, i32) -> void\nenv.g() -> void\n", aw.written());
}

test "port arities come from pub export fn declarations, across lines and nested brackets" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const src =
        "/// Stub: panics.\n" ++
        "pub export fn wgpuA(_: ?*c.struct_X, _: [*c]const c.struct_Y) callconv(.c) void {\n    notImplemented(\"wgpuA\");\n}\n" ++
        "pub export fn wgpuB() callconv(.c) void {}\n" ++
        "pub export fn wgpuC(\n    _: u32,\n    _: u32,\n    _: u32,\n) callconv(.c) u32 {}\n" ++
        "    pub export fn wgpuIndented(_: u32) callconv(.c) void {}\n" ++
        "pub export fn other(_: u32) callconv(.c) void {}\n";
    const d = try parsePortArities(ar.allocator(), src);
    try std.testing.expectEqual(@as(usize, 2), d.get("wgpuA").?);
    try std.testing.expectEqual(@as(usize, 0), d.get("wgpuB").?);
    try std.testing.expectEqual(@as(usize, 3), d.get("wgpuC").?);
    try std.testing.expect(!d.contains("wgpuIndented"));
    try std.testing.expect(!d.contains("other"));
}

test "a port report names the port" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const ims = try parseImports(a, try testWasm(a, &.{.{ "wgpuA", 2 }}));
    var defs: std.StringHashMapUnmanaged(usize) = .empty;
    try defs.put(a, "wgpuA", 1);
    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();
    try std.testing.expect(!try report(&aw.writer, ims, defs, &.{}, "port"));
    try std.testing.expectEqualStrings("ARITY env.wgpuA: wasm has 2 params, port declares 1\n1 imports, 0 missing, 1 arity mismatches\n", aw.written());
}
