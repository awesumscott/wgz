//! The port's skip list and the pure checks around it (run by `test_runner.zig`).
//!
//! In a `-Dgpu-impl=port` build every test that reaches a GPU call the port does not implement yet is listed in `entries`
//! with the reason; the runner reports it as skipped without running it. As backend slices land, entries come off the list,
//! so `entries.len` is the progress measure. The list is checked in both directions: a name that is no test fails the run
//! (typo or renamed test), and a test that is not listed but reaches a stub fails naming itself (see `reachedPort`).
const std = @import("std");

/// One skipped test.
pub const Entry = struct {
    /// The exact name the test runner reports (`std.builtin.TestFn.name`).
    name: []const u8,
    /// Why the port cannot run it yet: the first missing capability.
    reason: []const u8,
    /// Set for a test that exists on one OS only; the entry is then ignored (and not checked against the tests) elsewhere.
    only_on: ?std.Target.Os.Tag = null,
};

/// A defect in a skip list.
pub const Problem = union(enum) {
    /// `entries[index]` names no test.
    unknown_test: usize,
    /// `entries[index]` has an empty reason.
    no_reason: usize,
    /// `entries[index]` repeats an earlier name.
    duplicate: usize,
};

/// The entries that apply on `os`, copied into `out` (at least `list.len` long); returns the filled prefix.
pub fn forOs(list: []const Entry, os: std.Target.Os.Tag, out: []Entry) []const Entry {
    var n: usize = 0;
    for (list) |e| {
        if (e.only_on) |o| if (o != os) continue;
        out[n] = e;
        n += 1;
    }
    return out[0..n];
}

/// The entry for `name`, or null when the test is not skipped.
pub fn find(list: []const Entry, name: []const u8) ?Entry {
    for (list) |e| if (std.mem.eql(u8, e.name, name)) return e;
    return null;
}

/// The first defect of `list` against the tests that exist (`test_names`), or null when it is sound.
pub fn validate(list: []const Entry, test_names: []const []const u8) ?Problem {
    for (list, 0..) |e, i| {
        if (e.reason.len == 0) return .{ .no_reason = i };
        for (list[0..i]) |earlier| if (std.mem.eql(u8, earlier.name, e.name)) return .{ .duplicate = i };
        for (test_names) |t| {
            if (std.mem.eql(u8, t, e.name)) break;
        } else return .{ .unknown_test = i };
    }
    return null;
}

const stub_prefix = "wgz port: ";

/// The stub a failed test's stderr says it reached (the function name, e.g. `wgpuCreateInstance`), or null when the failure is
/// something else. Matches the panic message of `port.notImplementedMessage`.
pub fn reachedPort(stderr: []const u8) ?[]const u8 {
    const at = std.mem.find(u8, stderr, stub_prefix) orelse return null;
    const rest = stderr[at + stub_prefix.len ..];
    const end = std.mem.find(u8, rest, " not implemented") orelse return null;
    const name = rest[0..end];
    if (name.len == 0 or std.mem.findAny(u8, name, " \n\r\t") != null) return null;
    return name;
}

/// Every test the port cannot run yet.
pub const entries: []const Entry = &.{
    .{ .name = "gpu_tests.test.wgpu-native links and creates an instance", .reason = device },
    .{ .name = "gpu_tests.test.headless: device without a surface and adapter info", .reason = device },
    .{ .name = "gpu_tests.test.render a triangle to a texture and read pixels back", .reason = render },
    .{ .name = "gpu_tests.test.work counters count draws, instances and uploaded bytes per thread", .reason = render },
    .{ .name = "gpu_tests.test.render with a vertex buffer, uniform buffer and explicit layouts", .reason = render },
    .{ .name = "gpu_tests.test.compute: storage buffer round trip", .reason = buffers },
    .{ .name = "gpu_tests.test.compute: write an r32float storage texture", .reason = render },
    .{ .name = "gpu_tests.test.compute: write an r8unorm storage texture (needs texture-formats-tier1)", .reason = render },
    .{ .name = "gpu_tests.test.uncaptured validation errors reach the error callback", .reason = buffers },
    .{ .name = "gpu_tests.test.gpu timer: absent timestamp-query feature reports unsupported and times nothing", .reason = render },
    .{ .name = "gpu_tests.test.gpu timer: per-pass intervals arrive nonzero and plausible a frame or two late", .reason = render },
    .{ .name = "gpu_tests.test.gpu timer: a busy ring skips timing instead of stalling, and slots recycle", .reason = render },
    .{ .name = "gpu_tests.test.requestDevice: an optional feature the adapter has is enabled, one it lacks is dropped", .reason = device },
    .{ .name = "gpu_tests.test.gpu timer: a frame that records no interval frees its slot and stays untimed", .reason = render },
    .{ .name = "gpu_tests.test.msaa: 4x color and depth resolve into a 1x texture with the depth test applied and blended edges", .reason = render },
    .{ .name = "gpu_tests.test.msaa: a 1x pipeline against 4x attachments is a captured validation error at finish", .reason = render },
    .{ .name = "gpu_tests.test.depth: reversed Z (clear 0, compare greater) keeps the nearer triangle drawn first", .reason = render },
    .{ .name = "gpu_tests.test.stencil: a replace draw with reference 1 marks a region and an equal-1 draw colours only inside it", .reason = render },
    .{ .name = "gpu_tests.test.depth-only attachment with stencil ops left at their defaults validates cleanly", .reason = render },
    .{ .name = "acid_tests.test.acid: a creation failure at any point fails render cleanly and leaks nothing", .reason = render },
    .{ .name = "acid_tests.test.acid scenes match the references on this target", .reason = render },
    .{ .name = "fault_tests.test.fault: disarmed it only counts creations and fails nothing", .reason = device },
    .{ .name = "fault_tests.test.fault: failAfter(k) fails exactly the creation after k others, once, and reset disarms it", .reason = buffers },
    .{ .name = "fault_tests.test.fault: every wrapper reports CreateFailed when its creation is the one that fails, and the next run succeeds", .reason = render },
    .{ .name = "fault_tests.test.fault: a Headless.init that loses its instance, adapter or device returns the error and releases what it made", .reason = device },
    .{ .name = "fault_tests.test.fault: Headless readback helpers fail cleanly at each creation and still read afterwards", .reason = render },
    .{ .name = "fault_tests.test.fault: GpuTimer.init fails at every creation without keeping anything, and then succeeds", .reason = render },
    .{ .name = "fault_tests.test.fault: a blocking adapter or device request whose callback never fires times out", .reason = device },
    .{ .name = "fault_tests.test.fault: a blocking map whose callback never fires times out and the buffer maps once it fires", .reason = buffers },
    .{ .name = "fault_tests.test.fault: a timed-out blocking map does not write into the dead frame when it completes or aborts later", .reason = buffers },
    .{ .name = "fault_tests.test.fault: a timed-out adapter or device request does not write into the dead frame when it completes later", .reason = device },
    .{ .name = "gpu_tests.test.compute: storage buffer round trip on Vulkan (Windows only; the default there is D3D12)", .reason = buffers },
    .{ .name = "acid_tests.test.acid scenes match the references on Vulkan (Windows only; the default there is D3D12)", .reason = render },
    // Windows-only tests: a window surface needs the surfaces slice.
    .{ .name = "surface_win32_tests.test.hidden parent + child: window metrics and surface configure/acquire/present", .reason = surfaces, .only_on = .windows },
    .{ .name = "frame_loop_win32_tests.test.frame loop: renders on its own thread, follows resizes, runs posted closures, stops cleanly", .reason = surfaces, .only_on = .windows },
    .{ .name = "frame_loop_win32_tests.test.frame loop with on_tick: idle renders nothing, a wake or post ticks at once, render resumes frames, stop wakes the sleeper", .reason = surfaces, .only_on = .windows },
    .{ .name = "frame_loop_win32_tests.test.frame loop: a frame the tick asked for is retried until presented after a failed acquire or view, without a second wake", .reason = surfaces, .only_on = .windows },
};

const device = "needs wgpuCreateInstance and the adapter/device/queue slice";
const buffers = "needs buffers and compute (a device first)";
const surfaces = "needs window surfaces (and textures and render before them)";
const render = "needs textures and render (a device first)";

test "find returns the entry of a listed name only" {
    const list = [_]Entry{ .{ .name = "a", .reason = "r1" }, .{ .name = "b", .reason = "r2" } };
    try std.testing.expectEqualStrings("r2", find(&list, "b").?.reason);
    try std.testing.expect(find(&list, "c") == null);
    try std.testing.expect(find(&.{}, "a") == null);
}

test "forOs drops entries restricted to another OS" {
    const list = [_]Entry{
        .{ .name = "any", .reason = "r" },
        .{ .name = "win", .reason = "r", .only_on = .windows },
        .{ .name = "lin", .reason = "r", .only_on = .linux },
    };
    var out: [3]Entry = undefined;
    const win = forOs(&list, .windows, &out);
    try std.testing.expectEqual(@as(usize, 2), win.len);
    try std.testing.expectEqualStrings("win", win[1].name);
    try std.testing.expectEqual(@as(usize, 2), forOs(&list, .linux, &out).len);
    try std.testing.expectEqual(@as(usize, 1), forOs(&list, .macos, &out).len);
}

test "validate accepts a list of existing, reasoned, distinct names" {
    const list = [_]Entry{ .{ .name = "a", .reason = "r" }, .{ .name = "b", .reason = "r" } };
    try std.testing.expect(validate(&list, &.{ "a", "b", "c" }) == null);
    try std.testing.expect(validate(&.{}, &.{}) == null);
}

test "validate names a typo or renamed test" {
    const list = [_]Entry{ .{ .name = "a", .reason = "r" }, .{ .name = "b", .reason = "r" } };
    try std.testing.expectEqual(Problem{ .unknown_test = 1 }, validate(&list, &.{"a"}).?);
}

test "validate rejects an empty reason and a repeated name" {
    try std.testing.expectEqual(Problem{ .no_reason = 0 }, validate(&.{.{ .name = "a", .reason = "" }}, &.{"a"}).?);
    const dup = [_]Entry{ .{ .name = "a", .reason = "r" }, .{ .name = "a", .reason = "r" } };
    try std.testing.expectEqual(Problem{ .duplicate = 1 }, validate(&dup, &.{"a"}).?);
}

test "reachedPort reads the stub's function name from a panic" {
    try std.testing.expectEqualStrings("wgpuCreateInstance", reachedPort("thread 1 panic: wgz port: wgpuCreateInstance not implemented\ntrace").?);
    try std.testing.expect(reachedPort("thread 1 panic: reached unreachable code") == null);
    try std.testing.expect(reachedPort("wgz port:  not implemented") == null);
    try std.testing.expect(reachedPort("wgz port: some words not implemented") == null);
    try std.testing.expect(reachedPort("wgz port: wgpuX") == null);
}

test "the checked-in list has reasons and no repeats" {
    for (entries, 0..) |e, i| {
        try std.testing.expect(e.reason.len != 0);
        for (entries[0..i]) |earlier| try std.testing.expect(!std.mem.eql(u8, earlier.name, e.name));
    }
}
