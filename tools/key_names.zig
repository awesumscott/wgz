//! Prints the `input.Key` tag names, one per line in ordinal order. `zig build web-test` runs it and the Node test
//! compares the list with the shim's DOM-code table in `web/wgz.js`, so the two cannot drift apart.
const std = @import("std");
const input = @import("input");

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (std.enums.values(input.Key)) |k| try w.print("{s}\n", .{@tagName(k)});
    try std.Io.File.stdout().writeStreamingAll(init.io, w.buffered());
}
