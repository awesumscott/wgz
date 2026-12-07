//! The port's fatal-misuse panics. A test named `panics "<message>": ...` is run in its own child by `test_runner.zig`, which
//! requires the child to die with that message; so these run only under that runner (the port-unit and port-mode exes).
const std = @import("std");
const c = @import("c");
const object = @import("object.zig");
const instance_mod = @import("instance.zig");

/// Any object kind: `cast` looks at the header and the declared kind only.
const Dummy = struct {
    object: object.Object = .init(.adapter),
    pub const kind: object.Kind = .adapter;
};

fn handleOf(d: *Dummy) c.WGPUAdapter {
    return @ptrCast(d);
}

test "panics \"wgz port: probe: handle is null\": a null handle" {
    _ = object.cast(Dummy, @as(c.WGPUAdapter, null), "probe");
}

test "panics \"wgz port: probe: handle was already freed\": a freed object" {
    if (!object.checked) return error.SkipZigTest; // handles carry no magic number outside Debug
    var d: Dummy = .{};
    d.object.poison();
    _ = object.cast(Dummy, handleOf(&d), "probe");
}

test "panics \"wgz port: probe: handle is not a wgz port object\": memory that is no port object" {
    if (!object.checked) return error.SkipZigTest;
    var d: Dummy = .{};
    d.object.magic = 0;
    _ = object.cast(Dummy, handleOf(&d), "probe");
}

test "panics \"wgz port: probe: handle is the wrong kind of object\": a device where an adapter is expected" {
    if (!object.checked) return error.SkipZigTest;
    var d: Dummy = .{};
    d.object.kind = .device;
    _ = object.cast(Dummy, handleOf(&d), "probe");
}

test "panics \"wgz port: only AllowProcessEvents and AllowSpontaneous callbacks can fire\": a callback mode only WaitAny could serve" {
    if (!object.checked) return error.SkipZigTest;
    // No backend is brought up: the callback mode is the core's to refuse, before any backend answers.
    const inst = try instance_mod.Instance.create(std.heap.page_allocator, true, .{}, .{});
    const info: c.WGPURequestAdapterCallbackInfo = .{ .mode = c.WGPUCallbackMode_WaitAnyOnly };
    _ = inst.requestAdapter(null, info);
}
