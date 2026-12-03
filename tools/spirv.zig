//! `spirv`: the emitter's counterpart of `wgsl-check` (`zig build spirv -- file...`). For each file it prints the SPIR-V's
//! disassembly (spirv-dis, numeric ids) and spirv-val's verdict in the Vulkan 1.3 environment with `uniformBufferStandardLayout`.
//!
//! usage: spirv <file.wgsl|file.spvasm|file.spv>...    a `.spvasm` file is assembled (SPIR-V 1.3), a `.spv` file is read as
//!        native-endian words, anything else is compiled as WGSL and emitted; exit 1 when any file does not compile, assemble,
//!        parse or validate, or cannot be read.
const std = @import("std");
const wgsl = @import("wgsl");
const spirv_tools = @import("spirv_tools");

/// The words of `text` (assembled, read or compiled, by `path`'s extension) in `arena`, or null after writing why there are none
/// to `w`.
fn wordsOf(arena: std.mem.Allocator, w: *std.Io.Writer, path: []const u8, text: []const u8) !?[]const u32 {
    if (std.mem.endsWith(u8, path, ".spv")) {
        if (text.len % 4 != 0) {
            try w.print("{s}: error: {d} bytes is not a whole number of words\n", .{ path, text.len });
            return null;
        }
        const words = try arena.alloc(u32, text.len / 4);
        @memcpy(std.mem.sliceAsBytes(words), text);
        return words;
    }
    if (std.mem.endsWith(u8, path, ".spvasm")) {
        var diag: spirv_tools.Diagnostic = undefined;
        return spirv_tools.assemble(arena, text, &diag) catch |e| {
            if (e != error.Invalid) return e;
            try w.print("{s}:{d}:{d}: error: {s}\n", .{ path, diag.line + 1, diag.column + 1, diag.text });
            return null;
        };
    }
    const src: wgsl.Source = .{ .path = path, .text = text };
    const result = try wgsl.compile(arena, src);
    const module = result.module orelse {
        try result.render(w, src);
        return null;
    };
    const out = wgsl.spirv.emit(arena, &module, .{}) catch |e| {
        if (e != error.NotYetEmitted) return e;
        try w.print("{s}: not yet emitted\n", .{path});
        return null;
    };
    return out.words;
}

/// Writes the disassembly of `path` and spirv-val's verdict to `w`. Returns whether the file gave a valid module.
fn report(gpa: std.mem.Allocator, w: *std.Io.Writer, path: []const u8, text: []const u8) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const words = try wordsOf(a, w, path, text) orelse return false;
    var diag: spirv_tools.Diagnostic = undefined;
    const listing = spirv_tools.disassemble(a, words, &diag) catch |e| {
        if (e != error.Invalid) return e;
        try w.print("{s}: error: {s} (word {d})\n", .{ path, diag.text, diag.index });
        return false;
    };
    try w.print("; {s}\n{s}", .{ path, listing });
    const verdict = try spirv_tools.validate(a, words, .{});
    try w.print("{s}: spirv-val: {s}\n", .{ path, if (verdict) |d| d.text else "valid" });
    return verdict == null;
}

fn run(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, files: []const [:0]const u8) !bool {
    if (files.len == 0) {
        try w.writeAll("usage: spirv <file.wgsl|file.spvasm|file.spv>...\n");
        return false;
    }
    var all_valid = true;
    for (files) |path| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited) catch |e| {
            try w.print("{s}: cannot read: {s}\n", .{ path, @errorName(e) });
            all_valid = false;
            continue;
        };
        defer gpa.free(text);
        if (!try report(gpa, w, path, text)) all_valid = false;
    }
    return all_valid;
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    const ok = try run(init.gpa, init.io, &out.writer, argv[1..]);
    try std.Io.File.stdout().writeStreamingAll(init.io, out.written());
    if (!ok) std.process.exit(1);
}

test "a fixture is disassembled and judged valid" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expect(try run(std.testing.allocator, std.testing.io, &out.writer, &.{"src/port/wgsl/spirv/fixtures/compute_minimal.spvasm"}));
    try std.testing.expect(std.mem.startsWith(u8, out.written(), "; src/port/wgsl/spirv/fixtures/compute_minimal.spvasm\nOpCapability Shader\n"));
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "OpEntryPoint GLCompute %") != null);
    try std.testing.expect(std.mem.endsWith(u8, out.written(), "src/port/wgsl/spirv/fixtures/compute_minimal.spvasm: spirv-val: valid\n"));
}

test "an invalid fixture prints spirv-val's message" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expect(!try run(std.testing.allocator, std.testing.io, &out.writer, &.{"src/port/wgsl/spirv/fixtures/storage_missing_block.spvasm"}));
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "storage_missing_block.spvasm: spirv-val: ") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "Block") != null);
}

test "WGSL is compiled and emitted; front-end errors, unwritten modules and bad assembly are reported" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const gpa = std.testing.allocator;
    try std.testing.expect(try report(gpa, &out.writer, "a.wgsl", "@compute @workgroup_size(1) fn main() {}"));
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "OpExecutionMode %") != null);
    try std.testing.expect(std.mem.endsWith(u8, out.written(), "a.wgsl: spirv-val: valid\n"));
    out.clearRetainingCapacity();
    try std.testing.expect(!try report(gpa, &out.writer, "b.wgsl", "fn f() { let x = 1 +; }"));
    try std.testing.expect(std.mem.startsWith(u8, out.written(), "b.wgsl:1:21: error: "));
    out.clearRetainingCapacity();
    // A texture load is outside what the landed slices emit (slice 5).
    try std.testing.expect(!try report(gpa, &out.writer, "c.wgsl", "@group(0) @binding(0) var t: texture_2d<f32>;\n@fragment fn fs() -> @location(0) vec4f { return textureLoad(t, vec2i(0), 0); }"));
    try std.testing.expectEqualStrings("c.wgsl: not yet emitted\n", out.written());
    out.clearRetainingCapacity();
    try std.testing.expect(!try report(gpa, &out.writer, "d.spvasm", "OpCapability Shader\n%1 = OpNoSuchThing\n"));
    try std.testing.expect(std.mem.startsWith(u8, out.written(), "d.spvasm:2:"));
}

test "a binary .spv is read as words; words that do not parse print SPIRV-Tools' message instead of failing the tool" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const gpa = std.testing.allocator;
    const not_a_module = [_]u32{ 0x07230203, 0x00010300, 0, 1, 0, 0xdeadbeef };
    try std.testing.expect(!try report(gpa, &out.writer, "e.spv", std.mem.sliceAsBytes(&not_a_module)));
    try std.testing.expect(std.mem.startsWith(u8, out.written(), "e.spv: error: "));
    try std.testing.expect(out.written().len > "e.spv: error: \n".len);
    out.clearRetainingCapacity();
    try std.testing.expect(!try report(gpa, &out.writer, "f.spv", "abc"));
    try std.testing.expectEqualStrings("f.spv: error: 3 bytes is not a whole number of words\n", out.written());
    out.clearRetainingCapacity();
    const words = try @import("spirv_tools").assemble(gpa, "OpCapability Shader\nOpMemoryModel Logical GLSL450\n", null);
    defer gpa.free(words);
    try std.testing.expect(!try report(gpa, &out.writer, "g.spv", std.mem.sliceAsBytes(words)));
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "OpMemoryModel Logical GLSL450\ng.spv: spirv-val: ") != null);
}

test "no files is a usage error and a missing file is reported" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expect(!try run(std.testing.allocator, std.testing.io, &out.writer, &.{}));
    try std.testing.expect(!try run(std.testing.allocator, std.testing.io, &out.writer, &.{"/nonexistent/x.wgsl"}));
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "usage: spirv") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "/nonexistent/x.wgsl: cannot read: FileNotFound") != null);
}
