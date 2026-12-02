//! `spirv-golden`: rewrites the SPIR-V goldens (`zig build spirv-golden`, run from the repository root). The golden test compares
//! against them and never writes; this explicit step is the only writer. Review the diff before committing it.
//!
//! It writes `src/port/wgsl/spirv/golden/shaders.spvasm` for wgz's shader set (the composed texts of the shader build step,
//! `wgz_shader_texts`), `<name>.spvasm` for each of the wasm-only shader files (`wgsl.golden.sources`),
//! `<phase>_<name>.spvasm` for each case of `cases/lower` and `cases/exec`, and `samples.spvasm` for the samples
//! (`wgsl.spirv.samples`).
const std = @import("std");
const wgsl = @import("wgsl");
const texts = @import("wgz_shader_texts");

const golden_dir = "src/port/wgsl/spirv/golden";
const cases_dir = "src/port/wgsl/cases";
/// The case phases with goldens: their files emitted with every function.
const phases = [_][]const u8{ "lower", "exec" };

fn writeAll(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, golden_dir);
    {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var named: [texts.all.len]wgsl.golden.Named = undefined;
        for (texts.all, &named) |t, *n| n.* = .{ .name = t.name, .text = t.text };
        const path = golden_dir ++ "/shaders.spvasm";
        try cwd.writeFile(io, .{ .sub_path = path, .data = try wgsl.spirv.golden.dumpNamed(arena.allocator(), &named) });
        try w.print("{s}: {d} shaders\n", .{ path, named.len });
    }
    for (wgsl.golden.sources) |s| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const text = try cwd.readFileAlloc(io, s.path, a, .unlimited);
        const shaders = try wgsl.golden.shadersOf(a, s.kind, text);
        const dump = try wgsl.spirv.golden.dumpAll(a, shaders);
        const path = try std.fmt.allocPrint(a, "{s}/{s}.spvasm", .{ golden_dir, s.name });
        try cwd.writeFile(io, .{ .sub_path = path, .data = dump });
        try w.print("{s}: {d} shaders\n", .{ path, shaders.len });
    }
    {
        const dump = try wgsl.spirv.golden.dumpSamples(gpa);
        defer gpa.free(dump);
        try cwd.writeFile(io, .{ .sub_path = golden_dir ++ "/samples.spvasm", .data = dump });
        try w.print("{s}/samples.spvasm: {d} samples\n", .{ golden_dir, wgsl.spirv.samples.all.len });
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
            try wgsl.spirv.golden.dump(a, &out.writer, stem, text);
            const path = try std.fmt.allocPrint(a, "{s}/{s}_{s}.spvasm", .{ golden_dir, phase, stem });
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
