//! The fixture's shader set: a shader that embeds a file and splices a constant, and one made from an imported module.
//! Only `pub` byte strings are shaders.
const std = @import("std");
const fragments = @import("fragments");

/// Shared with the Zig side, so it is not a shader.
pub const tile_size: u32 = 64;

const body = @embedFile("body.wgsl");

/// Embeds a file and splices `tile_size` with `comptimePrint`.
pub const hello = std.fmt.comptimePrint("const tile = {d}u;\n", .{tile_size}) ++ body;

/// Made from a fragment of an imported module.
pub const imported = fragments.noop_compute;

fn notAShader() void {}
