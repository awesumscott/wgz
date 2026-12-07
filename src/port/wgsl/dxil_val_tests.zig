//! DXC's validator over hand-built and DXC-built containers, and the shim's own tests (docs/design/d3d12-backend.md, "Shaders").
//! The root of its own host test module, built by `zig build dxil-val` with `dxc_validator.cpp` and the pinned DXC Linux package,
//! so the wgz module never links C++.
const std = @import("std");
const wgsl = @import("wgsl");
const options = @import("dxc_options");
const dxc = @import("dxc.zig");
const dxil = wgsl.dxil;
const container = dxil.container;

const gpa = std.testing.allocator;

/// Loads the package's validator; every test calls it first, since a failed `open` leaves the shim without one.
fn ready() !void {
    const path = try gpa.dupeSentinel(u8, options.libdxil, 0);
    defer gpa.free(path);
    try dxc.open(gpa, path, null);
}

/// Validates `bytes`, printing the validator's messages when it rejects them.
fn expectValid(name: []const u8, bytes: []const u8) !dxc.Verdict {
    const v = try dxc.validate(gpa, bytes, 0);
    if (!v.ok()) {
        defer v.deinit(gpa);
        std.debug.print("{s}: status 0x{x}\n{s}\n", .{ name, @as(u32, @bitCast(v.status)), v.text });
        return error.TestUnexpectedResult;
    }
    return v;
}

test "the hand-built empty compute shader passes DXC's validator, which hashes it to the digest it carries" {
    try ready();
    const bytes = try dxil.samples.emptyCompute(gpa);
    defer gpa.free(bytes);
    const v = try expectValid("empty compute", bytes);
    defer v.deinit(gpa);
    try std.testing.expectEqualSlices(u8, bytes[container.digest_offset..][0..16], &v.digest);
}

test "every DXC-built container passes, and the validator's digest is the one DXC wrote and ours" {
    try ready();
    for (container.dxc_fixtures) |f| {
        const v = try expectValid(f.name, f.bytes);
        defer v.deinit(gpa);
        try std.testing.expectEqualSlices(u8, f.bytes[container.digest_offset..][0..16], &v.digest);
        try std.testing.expectEqualSlices(u8, &container.digest(f.bytes), &v.digest);
    }
}

test "our hash is the validator's for every hashed length from 12 to 160 bytes" {
    try ready();
    // A header with no parts, then filler: DXC hashes whatever ContainerSizeInBytes covers, valid or not.
    var buf: [180]u8 = undefined;
    for (&buf, 0..) |*b, i| b.* = @truncate(i *% 37 +% 11);
    var len: usize = container.header_size;
    while (len <= container.hashed_from + 160) : (len += 1) {
        const bytes = buf[0..len];
        @memcpy(bytes[0..4], &container.magic);
        std.mem.writeInt(u16, bytes[20..22], 1, .little);
        std.mem.writeInt(u16, bytes[22..24], 0, .little);
        std.mem.writeInt(u32, bytes[24..28], @intCast(len), .little);
        std.mem.writeInt(u32, bytes[28..32], 0, .little);
        const v = try dxc.validate(gpa, bytes, 0);
        defer v.deinit(gpa);
        try std.testing.expectEqualSlices(u8, &container.digest(bytes), &v.digest);
    }
}

test "a container whose PSV0 disagrees with its module fails with the validator's message" {
    try ready();
    var psv = dxil.samples.empty_compute_psv0;
    std.mem.writeInt(u32, psv[40..44], 2, .little); // 2x1x1 threads where the module says 1x1x1
    const good = try dxil.samples.emptyCompute(gpa);
    defer gpa.free(good);
    const parsed = try container.parse(gpa, good);
    defer gpa.free(parsed.parts);
    var parts: [5]container.Part = parsed.parts[0..5].*;
    parts[3].data = &psv;
    const bad = try container.write(gpa, &parts);
    defer gpa.free(bad);
    const v = try dxc.validate(gpa, bad, 0);
    defer v.deinit(gpa);
    try std.testing.expect(!v.ok());
    try std.testing.expect(std.mem.indexOf(u8, v.text, "Pipeline State Validation") != null);
}

test "open fails on a missing library and on one without DxcCreateInstance; a bad flag fails the call" {
    var message: []u8 = undefined;
    try std.testing.expectError(error.LoadFailed, dxc.open(gpa, "/nonexistent/libdxil.so", &message));
    try std.testing.expect(std.mem.indexOf(u8, message, "/nonexistent/libdxil.so") != null);
    gpa.free(message);
    try std.testing.expectError(error.LoadFailed, dxc.open(gpa, "libc.so.6", &message));
    try std.testing.expectEqualStrings("no DxcCreateInstance", message);
    gpa.free(message);
    try std.testing.expectError(error.LoadFailed, dxc.open(gpa, "libc.so.6", null));
    try ready();
    // DxcValidatorFlags_ValidMask is 0x1f.
    try std.testing.expectError(error.CallFailed, dxc.validate(gpa, dxil.container.dxc_fixtures[0].bytes, 0x100));
}
