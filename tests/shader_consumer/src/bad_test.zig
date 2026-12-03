const bad = @import("bad");

test "the broken shader is referenced, so its module is built" {
    _ = bad.broken;
}
