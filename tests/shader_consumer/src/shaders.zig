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

/// A zero-initialized workgroup variable: its words for a Vulkan 1.1 device differ (they zero it themselves).
pub const zeroed = "var<workgroup> cell: u32;\n@compute @workgroup_size(1) fn main() { cell = 1u; }\n";

fn notAShader() void {}
