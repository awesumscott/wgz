//! The fake GPU's command trace (`gpu.trace`: every render pass begun and ended, draw, dispatch and barrier it executes, with
//! the state each draw and dispatch runs with) over the failure sweeps' scenarios, compared with a recording made before the port
//! split moved the command recording behind `hal.zig` (`docs/design/d3d12-backend.md`, "Slices", S4). A change that alters what
//! the port records shows here as the first line that differs.
//!
//! To record again (only when the change is meant to alter the commands): run the port's unit tests with `WGZ_RECORD_TRACE` set to
//! a file, check its differences, and copy it over `testdata/fake_trace.txt`.
const std = @import("std");
const fake = @import("vulkan/fake_vk.zig");
const gpu = @import("fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const tft = @import("texture_fault_tests.zig");
const ct = @import("compute_tests.zig");
const rt = @import("render_tests.zig");
const st = @import("surface_tests.zig");

const recording = @embedFile("testdata/fake_trace.txt");

const Scenario = struct { name: []const u8, run: *const fn (std.mem.Allocator, fake.Config) anyerror!void };

/// Each slice's whole path once, with nothing failing.
const scenarios = [_]Scenario{
    .{ .name = "buffers", .run = bt.scenario },
    .{ .name = "textures", .run = tft.scenario },
    .{ .name = "compute", .run = ct.scenario },
    .{ .name = "render", .run = rt.scenario },
    .{ .name = "surface", .run = st.scenario },
};

/// The trace of every scenario, each under a header line.
fn traceAll(out: *std.ArrayList(u8)) !void {
    const saved = gpu.trace;
    defer gpu.trace = saved;
    gpu.trace = out;
    for (scenarios) |s| {
        try out.print(std.heap.page_allocator, "== {s}\n", .{s.name});
        try s.run(std.heap.page_allocator, .{});
    }
}

/// The 1-based number of the first line where `a` and `b` differ, or null when they are equal.
fn firstDifference(a: []const u8, b: []const u8) ?usize {
    var line: usize = 1;
    var i: usize = 0;
    while (i < a.len and i < b.len) : (i += 1) {
        if (a[i] != b[i]) return line;
        if (a[i] == '\n') line += 1;
    }
    return if (a.len == b.len) null else line;
}

fn lineAt(text: []const u8, n: usize) []const u8 {
    var it = std.mem.splitScalar(u8, text, '\n');
    var i: usize = 1;
    while (it.next()) |l| : (i += 1) if (i == n) return l;
    return "(past the end)";
}

test "the first line that differs between two traces is found" {
    try std.testing.expect(firstDifference("a\nb\n", "a\nb\n") == null);
    try std.testing.expectEqual(@as(?usize, 2), firstDifference("a\nb\n", "a\nc\n"));
    try std.testing.expectEqual(@as(?usize, 3), firstDifference("a\nb\n", "a\nb\nc\n"));
    try std.testing.expectEqualStrings("b", lineAt("a\nb\n", 2));
    try std.testing.expectEqualStrings("(past the end)", lineAt("a\n", 5));
}

test "the fake's pass, draw, dispatch and barrier trace of the sweep scenarios equals the recording" {
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(std.heap.page_allocator);
    try traceAll(&got);
    if (std.c.getenv("WGZ_RECORD_TRACE")) |path| {
        const f = std.c.fopen(path, "w") orelse return error.CannotRecord;
        _ = std.c.fwrite(got.items.ptr, 1, got.items.len, f);
        _ = std.c.fclose(f);
        return;
    }
    if (firstDifference(recording, got.items)) |n| {
        std.debug.print("the trace differs from testdata/fake_trace.txt at line {d}:\n  recorded: {s}\n  now:      {s}\n", .{ n, lineAt(recording, n), lineAt(got.items, n) });
        return error.TestUnexpectedResult;
    }
}
