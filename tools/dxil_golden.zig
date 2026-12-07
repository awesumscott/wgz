//! `dxil-golden`: rewrites the DXIL goldens (`zig build dxil-golden`, run from the repository root). The golden test compares
//! against them and never writes; this explicit step is the only writer. Review the diff before committing it.
//!
//! It writes `src/port/wgsl/dxil/golden/shaders.ll` for wgz's shader set (`wgz_shader_texts`), `<name>.ll` for each of the
//! wasm-only shader files (`wgsl.golden.sources`), `<phase>_<name>.ll` for each case of `cases/lower` and `cases/exec`, and
//! `samples.ll` for the SPIR-V samples.
const std = @import("std");
const wgsl = @import("wgsl");
const texts = @import("wgz_shader_texts");

const golden_dir = "src/port/wgsl/dxil/golden";
const cases_dir = "src/port/wgsl/cases";
/// The case phases with goldens.
const phases = [_][]const u8{ "lower", "exec" };

fn writeAll(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, golden_dir);
    {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var named: [texts.all.len]wgsl.golden.Named = undefined;
        for (texts.all, &named) |t, *n| n.* = .{ .name = t.name, .text = t.text };
        const path = golden_dir ++ "/shaders.ll";
        try cwd.writeFile(io, .{ .sub_path = path, .data = try wgsl.dxil.golden.dumpNamed(arena.allocator(), &named) });
        try w.print("{s}: {d} shaders\n", .{ path, named.len });
    }
    for (wgsl.golden.sources) |s| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const text = try cwd.readFileAlloc(io, s.path, a, .unlimited);
        const shaders = try wgsl.golden.shadersOf(a, s.kind, text);
        const path = try std.fmt.allocPrint(a, "{s}/{s}.ll", .{ golden_dir, s.name });
        try cwd.writeFile(io, .{ .sub_path = path, .data = try wgsl.dxil.golden.dumpAll(a, shaders) });
        try w.print("{s}: {d} shaders\n", .{ path, shaders.len });
    }
    {
        const dump = try wgsl.dxil.golden.dumpSamples(gpa);
        defer gpa.free(dump);
        try cwd.writeFile(io, .{ .sub_path = golden_dir ++ "/samples.ll", .data = dump });
        try w.print("{s}/samples.ll: {d} samples\n", .{ golden_dir, wgsl.spirv.samples.all.len });
    }
    inline for (phases) |phase| {
        var dir = try cwd.openDir(io, cases_dir ++ "/" ++ phase, .{ .iterate = true });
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
            try wgsl.dxil.golden.dump(a, &out.writer, stem, text);
            const path = try std.fmt.allocPrint(a, "{s}/{s}_{s}.ll", .{ golden_dir, phase, stem });
            try cwd.writeFile(io, .{ .sub_path = path, .data = out.written() });
            try w.print("{s}\n", .{path});
        }
    }
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    try writeAll(init.gpa, init.io, &out.writer);
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
}
