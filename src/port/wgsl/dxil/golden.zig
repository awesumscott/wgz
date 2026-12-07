//! Golden listings (`dxil/golden/*.ll`): the text the emitter's containers for the synthetic lowering and execution cases, wgz's
//! own shaders, the wasm-only shaders and the SPIR-V samples must list as. Only `zig build dxil-golden` (`tools/dxil_golden.zig`)
//! writes them; `golden_tests.zig` compares.
//!
//! A dump emits with `Options.every_function`, so a case without an entry point shows its code. Each container's `DXIL` part is
//! decoded (`decode.zig`), must pass `check.zig`, and is listed (`text.zig`) after a line naming its entry point and stage. A
//! module DXIL X3 has yet to emit says so. DXC's validator judges the same containers in `dxil_val_tests.zig`.
const std = @import("std");
const wgsl = @import("../wgsl.zig");
const emit = @import("emit.zig");
const container = @import("container.zig");
const decode = @import("decode.zig");
const check = @import("check.zig");
const text = @import("text.zig");
const spirv_samples = @import("../spirv/samples.zig");

const Allocator = std.mem.Allocator;

/// The dump of one shader: each container's listing, or what stopped it: the front end's first diagnostic or the emitter's
/// error. `error.TestUnexpectedResult` (after printing why) when a container fails `check`.
pub fn dump(gpa: Allocator, w: *std.Io.Writer, name: []const u8, src: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try wgsl.compile(a, .{ .path = name, .text = src });
    const module = result.module orelse return result.render(w, .{ .path = name, .text = src });
    const out = emit.emit(a, &module, .{ .every_function = true }) catch |e| switch (e) {
        error.Unsupported => return w.writeAll("; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)\n"),
        error.WorkgroupTooLarge => return w.writeAll("; not emitted: its workgroup is larger than D3D12 allows\n"),
        error.OutOfMemory => return error.OutOfMemory,
    };
    for (out.entries) |entry| {
        try w.print("; entry {s} ({s})\n", .{ entry.name, @tagName(entry.stage) });
        const c = try container.parse(a, entry.bytes);
        const m = try decode.decode(a, (try container.parseProgram(c.part("DXIL").?)).bitcode);
        try check.expectValid(a, name, &m);
        try text.print(a, w, &m);
    }
}

/// The dump of every shader, each under a `=== shader N ===` line.
pub fn dumpAll(gpa: Allocator, shaders: []const []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (shaders, 0..) |src, i| {
        try out.writer.print("=== shader {d} ===\n", .{i});
        try dump(gpa, &out.writer, "shader", src);
    }
    return out.toOwnedSlice();
}

/// The dump of every shader of a shader set, each under a `=== shader <name> ===` line: the text of `golden/shaders.ll`.
pub fn dumpNamed(gpa: Allocator, shaders: []const wgsl.golden.Named) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (shaders) |s| {
        try out.writer.print("=== shader {s} ===\n", .{s.name});
        try dump(gpa, &out.writer, s.name, s.text);
    }
    return out.toOwnedSlice();
}

/// The dump of every SPIR-V sample (programs the cases do not reach), each under a `=== <name> ===` line: `golden/samples.ll`.
pub fn dumpSamples(gpa: Allocator) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    for (spirv_samples.all) |s| {
        try out.writer.print("=== {s} ===\n", .{s.name});
        try dump(gpa, &out.writer, s.name, s.text);
    }
    return out.toOwnedSlice();
}
