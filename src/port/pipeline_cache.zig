//! The bytes of a pipeline cache as a consumer keeps them between runs (docs/design/native-features.md, N9): a header of wgz's
//! own, then the backend's data (Vulkan's `vkGetPipelineCacheData`, D3D12's serialised `ID3D12PipelineLibrary`). The header names
//! the device the data came from and checks the data, so that bytes from another device or driver, cut short or corrupted never
//! reach the driver: such bytes are ignored and the cache starts empty.
//!
//! Layout, little-endian: the 8 bytes of `magic`, the identity's hash, the data's length and the data's hash, each a `u64`; the data.
const std = @import("std");
const adapter_mod = @import("adapter.zig");

const Allocator = std.mem.Allocator;

/// The first bytes of a cache wgz wrote; the last is the layout's version.
pub const magic = "WGZPIPE\x01";

/// The bytes before the backend's data.
pub const header_len = magic.len + 3 * 8;

/// The hash of what a backend's data depends on beyond the bytes themselves: the backend, the device and the driver (its name, its
/// text and the backend's `cache_key`).
pub fn identityHash(id: adapter_mod.Identity) u64 {
    var h: std.hash.Wyhash = .init(0);
    h.update(std.mem.asBytes(&id.backend));
    h.update(std.mem.asBytes(&id.vendor_id));
    h.update(std.mem.asBytes(&id.device_id));
    for ([_][]const u8{ id.name, id.driver, id.driver_info, id.cache_key }) |s| {
        h.update(std.mem.asBytes(&s.len));
        h.update(s);
    }
    return h.final();
}

/// `data`, the backend's, behind the header of a device whose `identityHash` is `identity`, allocated from `gpa`.
pub fn wrap(gpa: Allocator, identity: u64, data: []const u8) Allocator.Error![]u8 {
    const out = try gpa.alloc(u8, header_len + data.len);
    @memcpy(out[0..magic.len], magic);
    std.mem.writeInt(u64, out[8..16], identity, .little);
    std.mem.writeInt(u64, out[16..24], data.len, .little);
    std.mem.writeInt(u64, out[24..32], std.hash.Wyhash.hash(0, data), .little);
    @memcpy(out[header_len..], data);
    return out;
}

/// The backend's data in `bytes`, when they are a whole cache `wrap` made for a device whose `identityHash` is `identity`; null
/// for anything else.
pub fn unwrap(identity: u64, bytes: []const u8) ?[]const u8 {
    if (bytes.len < header_len or !std.mem.eql(u8, bytes[0..magic.len], magic)) return null;
    if (std.mem.readInt(u64, bytes[8..16], .little) != identity) return null;
    if (std.mem.readInt(u64, bytes[16..24], .little) != bytes.len - header_len) return null;
    const data = bytes[header_len..];
    if (std.mem.readInt(u64, bytes[24..32], .little) != std.hash.Wyhash.hash(0, data)) return null;
    return data;
}

const t = std.testing;

const arc: adapter_mod.Identity = .{ .name = "Arc", .driver = "Intel", .driver_info = "101.8974", .backend = 6, .device_type = .integrated, .vendor_id = 0x8086, .device_id = 0x7d51 };

test "a wrapped cache unwraps to its data on the device it came from" {
    const id = identityHash(arc);
    const bytes = try wrap(t.allocator, id, "pipelines");
    defer t.allocator.free(bytes);
    try t.expectEqualStrings(magic, bytes[0..magic.len]);
    try t.expectEqualStrings("pipelines", unwrap(id, bytes).?);
    const empty = try wrap(t.allocator, id, "");
    defer t.allocator.free(empty);
    try t.expectEqualStrings("", unwrap(id, empty).?);
}

test "another device, driver or backend has another identity" {
    const id = identityHash(arc);
    var other = arc;
    other.driver_info = "101.9000";
    try t.expect(identityHash(other) != id);
    other = arc;
    other.device_id += 1;
    try t.expect(identityHash(other) != id);
    other = arc;
    other.backend = 4;
    try t.expect(identityHash(other) != id);
    // A driver update changes the version and the cache UUID the driver names, whatever its text says.
    other = arc;
    other.cache_key = "\x01\x02\x03\x04";
    try t.expect(identityHash(other) != id);
    // The strings are taken with their lengths: moving a byte from one to the next is another identity.
    other = arc;
    other.name = "Ar";
    other.driver = "cIntel";
    try t.expect(identityHash(other) != id);
}

test "bytes of another device, cut short, lengthened or with any byte changed are refused" {
    const id = identityHash(arc);
    const bytes = try wrap(t.allocator, id, "pipelines");
    defer t.allocator.free(bytes);
    try t.expectEqual(@as(?[]const u8, null), unwrap(id +% 1, bytes));
    try t.expectEqual(@as(?[]const u8, null), unwrap(id, bytes[0 .. bytes.len - 1]));
    try t.expectEqual(@as(?[]const u8, null), unwrap(id, bytes[0 .. header_len - 1]));
    try t.expectEqual(@as(?[]const u8, null), unwrap(id, ""));
    const longer = try std.mem.concat(t.allocator, u8, &.{ bytes, "x" });
    defer t.allocator.free(longer);
    try t.expectEqual(@as(?[]const u8, null), unwrap(id, longer));
    for (0..bytes.len) |i| {
        bytes[i] ^= 0x20;
        try t.expectEqual(@as(?[]const u8, null), unwrap(id, bytes));
        bytes[i] ^= 0x20;
    }
    try t.expect(unwrap(id, bytes) != null);
}
