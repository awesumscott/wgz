//! Golden disassemblies (`spirv/golden/*.spvasm`): the text the emitter's output for the synthetic lowering cases, wgz's own
//! shaders and the samples (`samples.zig`) must disassemble to. Only `zig build spirv-golden` (`tools/spirv_golden.zig`) writes
//! them; `golden_tests.zig` compares.
//!
//! A dump emits every function (`Options.every_function`), so a lowering case without an entry point shows its code. A shader the
//! emitter cannot write yet dumps as `; not yet emitted`, so each slice that widens the subset shows up as a golden diff to
//! review. Every dumped module passes `check.memory`. The disassembler is `dis.zig` (the fallback of
//! docs/design/spirv-emitter.md until spirv-val and spirv-dis are built from source).
const std = @import("std");
const wgsl = @import("../wgsl.zig");
const dis = @import("dis.zig");
const emit = @import("emit.zig");
const check = @import("check.zig");
const reader = @import("reader.zig");
const samples = @import("samples.zig");

const Allocator = std.mem.Allocator;

/// The dump of one shader: its disassembly, `; not yet emitted`, or its first diagnostic when it does not compile.
/// `error.BadModule` (after printing why) when the emitted module fails `check.memory`.
pub fn dump(gpa: Allocator, w: *std.Io.Writer, name: []const u8, text: []const u8) !void {
    return dumpWith(gpa, w, name, text, false);
}

/// `dump`, putting the module through `samples.unclamp` first when `unclamp` is set.
fn dumpWith(gpa: Allocator, w: *std.Io.Writer, name: []const u8, text: []const u8, unclamp: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const result = try wgsl.compile(arena.allocator(), .{ .path = name, .text = text });
    var module = result.module orelse return result.render(w, .{ .path = name, .text = text });
    if (unclamp) samples.unclamp(&module);
    const out = emit.emit(arena.allocator(), &module, .{ .every_function = true }) catch |e| return if (e == error.NotYetEmitted) w.writeAll("; not yet emitted\n") else e;
    try check.expectMemory(arena.allocator(), name, try reader.decode(arena.allocator(), out.words));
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

/// The dump of every shader of a shader set, each under a `=== shader <name> ===` line: the text of `golden/shaders.spvasm`.
pub fn dumpNamed(gpa: Allocator, shaders: []const wgsl.golden.Named) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (shaders) |s| {
        try out.writer.print("=== shader {s} ===\n", .{s.name});
        try dump(gpa, &out.writer, s.name, s.text);
    }
    return out.toOwnedSlice();
}

/// The dump of every sample, each under a `=== <name> ===` line: the text of `golden/samples.spvasm`.
pub fn dumpSamples(gpa: Allocator) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (samples.all) |s| {
        try out.writer.print("=== {s} ===\n", .{s.name});
        try dumpWith(gpa, &out.writer, s.name, s.text, s.unclamp);
    }
    return out.toOwnedSlice();
}
