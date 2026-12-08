//! The arrays of webgpu.h descriptors, which C gives as a pointer and a count.
const std = @import("std");

/// The `count` items at `ptr`, a webgpu.h array: a count of 0 is the empty slice whatever the pointer, since C may give null for
/// it (slicing a null pointer panics even for no items).
pub fn slice(ptr: anytype, count: usize) []const std.meta.Child(@TypeOf(ptr)) {
    return if (count == 0) &.{} else ptr[0..count];
}

test "a null pointer with a count of 0 is empty, and a count takes that many items" {
    const none: [*c]const u32 = null;
    try std.testing.expectEqual(@as(usize, 0), slice(none, 0).len);
    const items = [_]u32{ 1, 2, 3 };
    const some: [*c]const u32 = &items;
    try std.testing.expectEqualSlices(u32, &.{ 1, 2 }, slice(some, 2));
}
