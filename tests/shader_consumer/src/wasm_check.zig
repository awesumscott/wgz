//! Compiled for wasm32-freestanding by `zig build wasm`: what a web build gets from the tiers set, asserted at comptime.
const std = @import("std");
const wgz = @import("wgz");
const tiers = @import("tiers");

comptime {
    std.debug.assert(wgz.gpu.impl == .browser);
    std.debug.assert(tiers.web_variant.available);
    std.debug.assert(tiers.web_variant.requires.contains(.shader_f16));
    std.debug.assert(std.mem.startsWith(u8, tiers.web_variant.wgsl, "enable f16;"));
    std.debug.assert(!tiers.native_variant.available);
    std.debug.assert(tiers.native_variant.wgsl.len == 0);
}

/// Makes the module part of the binary.
export fn tiers_web_len() usize {
    return tiers.web_variant.wgsl.len;
}

/// An import of the JS shim, so `web-check` has one to find in `web/wgz.js`.
export fn create_instance() usize {
    return @intFromPtr(wgz.c.wgpuCreateInstance(null));
}
