//! Golden disassemblies (`spirv/golden/*.spvasm`): the text the emitter's output for the synthetic lowering cases and wgz's own
//! shaders must disassemble to. Only `zig build spirv-golden` (`tools/spirv_golden.zig`) writes them; `golden_tests.zig` compares.
//!
//! A shader the emitter cannot write yet dumps as `; not yet emitted`, so each slice that widens the subset shows up as a golden
//! diff to review. The disassembler is `dis.zig` (the fallback of docs/design/spirv-emitter.md until spirv-val and spirv-dis are
//! built from source).
const std = @import("std");
const wgsl = @import("../wgsl.zig");
const dis = @import("dis.zig");
const emit = @import("emit.zig");

const Allocator = std.mem.Allocator;

/// The dump of one shader: its disassembly, `; not yet emitted`, or its first diagnostic when it does not compile.
pub fn dump(gpa: Allocator, w: *std.Io.Writer, name: []const u8, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const result = try wgsl.compile(arena.allocator(), .{ .path = name, .text = text });
    const module = result.module orelse return result.render(w, .{ .path = name, .text = text });
    const out = emit.emit(arena.allocator(), &module, .{}) catch |e| return if (e == error.NotYetEmitted) w.writeAll("; not yet emitted\n") else e;
    try dis.print(w, out.words);
}

/// The dump of every shader, each under a `=== shader N ===` line.
pub fn dumpAll(gpa: Allocator, shaders: []const []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (shaders, 0..) |text, i| {
        try out.writer.print("=== shader {d} ===\n", .{i});
        try dump(gpa, &out.writer, "shader", text);
    }
    return out.toOwnedSlice();
}
