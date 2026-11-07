//! `wgsl-golden`: rewrites the WGSL IR goldens (`zig build wgsl-golden`, run from the repository root). The golden test compares
//! against them and never writes; this explicit step is the only writer. Review the diff before committing it.
//!
//! It writes `src/port/wgsl/golden/shaders.ir` for wgz's shader set (the composed texts of the shader build step, `wgz_shader_texts`),
//! `src/port/wgsl/golden/<name>.ir` for each of the wasm-only shader files (`wgsl.golden.sources`) and
//! `src/port/wgsl/cases/lower/<name>.ir` beside each synthetic lowering case.
const std = @import("std");
const wgsl = @import("wgsl");
const texts = @import("wgz_shader_texts");

const golden_dir = "src/port/wgsl/golden";
const lower_dir = "src/port/wgsl/cases/lower";

fn writeAll(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer) !void {
    const cwd = std.Io.Dir.cwd();
    {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var named: [texts.all.len]wgsl.golden.Named = undefined;
        for (texts.all, &named) |t, *n| n.* = .{ .name = t.name, .text = t.text };
        const path = golden_dir ++ "/shaders.ir";
        try cwd.writeFile(io, .{ .sub_path = path, .data = try wgsl.golden.dumpNamed(a, &named) });
        try w.print("{s}: {d} shaders\n", .{ path, named.len });
    }
    for (wgsl.golden.sources) |s| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const text = try cwd.readFileAlloc(io, s.path, a, .unlimited);
        const shaders = try wgsl.golden.shadersOf(a, s.kind, text);
        const dump = try wgsl.golden.dumpAll(a, shaders);
        const path = try std.fmt.allocPrint(a, "{s}/{s}.ir", .{ golden_dir, s.name });
        try cwd.writeFile(io, .{ .sub_path = path, .data = dump });
        try w.print("{s}: {d} shaders\n", .{ path, shaders.len });
    }
    var dir = try cwd.openDir(io, lower_dir, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".wgsl")) continue;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const text = try dir.readFileAlloc(io, entry.name, a, .unlimited);
        var out: std.Io.Writer.Allocating = .init(a);
        const stem = entry.name[0 .. entry.name.len - ".wgsl".len];
        try wgsl.golden.dump(a, &out.writer, stem, text);
        const name = try std.fmt.allocPrint(a, "{s}.ir", .{stem});
        try dir.writeFile(io, .{ .sub_path = name, .data = out.written() });
        try w.print("{s}/{s}\n", .{ lower_dir, name });
    }
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    try writeAll(init.gpa, init.io, &out.writer);
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
}
