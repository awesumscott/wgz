const std = @import("std");
const input = @import("wgz_input");

test "the Win32 key decoding a window-less consumer calls" {
    const T = std.testing;
    // Left arrow: scan 0x4B with the extended bit, held down (bit 30), repeat count 1.
    const l: isize = (1 << 24) | (0x4B << 16) | (1 << 30) | 1;
    const scan = input.scanFromLParam(l);
    const extended = input.extendedFromLParam(l);
    try T.expectEqual(@as(u8, 0x4B), scan);
    try T.expect(extended);
    try T.expectEqual(input.Key.arrow_left, input.keyFromScan(scan, extended));
    try T.expectEqual(input.Key.numpad4, input.keyFromScan(scan, false));
    try T.expect(input.isRepeat(.down, l));
    try T.expect(input.isFakeShift(0x2A, true));
    try T.expect(!input.isFakeShift(0x2A, false));
}

test "WM_CHAR units fold through Utf16Assembler" {
    var a: input.Utf16Assembler = .{};
    try std.testing.expectEqual(@as(?u21, null), a.push(0xD83D));
    try std.testing.expectEqual(@as(?u21, 0x1F600), a.push(0xDE00));
    try std.testing.expectEqual(@as(?u21, 'a'), a.push('a'));
}
