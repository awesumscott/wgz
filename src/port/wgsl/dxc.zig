//! DXC's validator (`IDxcValidator` in the pinned DXC Linux package's `libdxil.so`), through the C shim `dxc_validator.cpp`, for
//! wgz's own dev steps (docs/design/d3d12-backend.md, "Shaders"). Only the module built with that shim imports this file; the wgz
//! module never does.
const std = @import("std");

const Allocator = std.mem.Allocator;

extern fn wgz_dxc_open(path: [*:0]const u8, err: *?[*:0]u8) c_int;
extern fn wgz_dxc_validate(data: [*]const u8, size: usize, flags: u32, status: *i32, digest: *[16]u8, text: *?[*]u8, text_len: *usize) c_int;
extern fn wgz_dxc_free(p: ?*anyopaque) void;
extern fn wgz_dxc_view_check() c_int;

/// Whether the shim's container view answers `QueryInterface` and counts references as COM requires (the validator release
/// never queries it, so this is the only call that does).
pub fn viewKeepsContract() bool {
    return wgz_dxc_view_check() == 1;
}

/// Why the validator could not be used.
pub const Error = error{
    /// `libdxil.so` did not load, or has no `DxcCreateInstance`.
    LoadFailed,
    /// A COM call failed: the validator could not run, which is not the same as a container it rejects.
    CallFailed,
} || Allocator.Error;

/// Loads the validator library at `path` for the calls after it. On `error.LoadFailed`, `message` (if given) gets dlerror's text,
/// allocated in `gpa`.
pub fn open(gpa: Allocator, path: [:0]const u8, message: ?*[]u8) Error!void {
    var err: ?[*:0]u8 = null;
    if (wgz_dxc_open(path.ptr, &err) == 0) return;
    defer wgz_dxc_free(err);
    if (message) |m| m.* = try gpa.dupe(u8, std.mem.span(err.?));
    return error.LoadFailed;
}

/// What the validator said about a container.
pub const Verdict = struct {
    /// The validation's HRESULT: 0 when the container is valid.
    status: i32,
    /// The digest of the copy the validator hashed, which it hashes whether or not the container is valid.
    digest: [16]u8,
    /// Its messages, owned by the allocator given to `validate`; empty when it has none.
    text: []u8,

    /// Whether the container is valid.
    pub fn ok(v: Verdict) bool {
        return v.status == 0;
    }

    /// Frees `text`.
    pub fn deinit(v: Verdict, gpa: Allocator) void {
        gpa.free(v.text);
    }
};

/// Validates the container `bytes` with `DxcValidatorFlags` `flags` (0 for a whole container), which must not include
/// `DxcValidatorFlags_InPlaceEdit` (1): the validator hashes a copy, never `bytes`. `open` must have succeeded.
pub fn validate(gpa: Allocator, bytes: []const u8, flags: u32) Error!Verdict {
    std.debug.assert(flags & 1 == 0);
    var status: i32 = 0;
    var digest: [16]u8 = undefined;
    var text: ?[*]u8 = null;
    var len: usize = 0;
    if (wgz_dxc_validate(bytes.ptr, bytes.len, flags, &status, &digest, &text, &len) != 0) return error.CallFailed;
    defer wgz_dxc_free(text);
    return .{ .status = status, .digest = digest, .text = try gpa.dupe(u8, if (text) |t| t[0..len] else "") };
}
