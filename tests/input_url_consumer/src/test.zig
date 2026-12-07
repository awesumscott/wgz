const std = @import("std");
const input = @import("wgz_input");

test "wgz_input from the wgz root decodes a Win32 key" {
    const l: isize = (1 << 24) | (0x4B << 16) | 1;
    try std.testing.expectEqual(input.Key.arrow_left, input.keyFromScan(input.scanFromLParam(l), input.extendedFromLParam(l)));
}
