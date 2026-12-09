//! Values of constant expressions: a scalar of any WGSL scalar type (abstract-int as `i64`, abstract-float as `f64`, `f32`
//! and `f16` kept as a Zig `f32` and `f16`) or a composite. A composite is a vector, matrix (of column vectors), array or struct value; `splat`
//! is the compact form of a composite whose elements are all equal (zero values of large arrays). The value does not say
//! which composite type it is; the type is kept beside it.
//!
//! Also the number formatting of Tint's messages (`1.0`, `0.10000000000000000555`, `1e+100`).
const std = @import("std");

const Allocator = std.mem.Allocator;

/// A constant value.
pub const Value = union(enum) {
    bool: bool,
    abstract_int: i64,
    abstract_float: f64,
    i32: i32,
    u32: u32,
    /// `i64` and `u64` (`enable wgz_shader_int64;`).
    i64: i64,
    u64: u64,
    f32: f32,
    f16: f16,
    composite: []const Value,
    splat: Splat,

    /// `count` copies of `elem`.
    pub const Splat = struct { elem: *const Value, count: u32 };

    /// The number of elements of a composite.
    pub fn count(v: Value) u32 {
        return switch (v) {
            .composite => |c| @intCast(c.len),
            .splat => |s| s.count,
            else => 0,
        };
    }

    /// Element `i` of a composite.
    pub fn at(v: Value, i: u32) Value {
        return switch (v) {
            .composite => |c| c[i],
            .splat => |s| s.elem.*,
            else => v,
        };
    }

    /// Structural equality (floats compare by bits, so `-0.0` differs from `0.0`).
    pub fn eql(a: Value, b: Value) bool {
        switch (a) {
            .composite, .splat => {
                if (b != .composite and b != .splat) return false;
                if (a.count() != b.count()) return false;
                for (0..a.count()) |i| if (!a.at(@intCast(i)).eql(b.at(@intCast(i)))) return false;
                return true;
            },
            .bool => |x| return b == .bool and b.bool == x,
            .abstract_int => |x| return b == .abstract_int and b.abstract_int == x,
            .i32 => |x| return b == .i32 and b.i32 == x,
            .u32 => |x| return b == .u32 and b.u32 == x,
            .i64 => |x| return b == .i64 and b.i64 == x,
            .u64 => |x| return b == .u64 and b.u64 == x,
            .abstract_float => |x| return b == .abstract_float and @as(u64, @bitCast(b.abstract_float)) == @as(u64, @bitCast(x)),
            .f32 => |x| return b == .f32 and @as(u32, @bitCast(b.f32)) == @as(u32, @bitCast(x)),
            .f16 => |x| return b == .f16 and @as(u16, @bitCast(b.f16)) == @as(u16, @bitCast(x)),
        }
    }

    /// Writes a scalar the way Tint prints operands in messages. Composites are not printed. Tint keeps an `f16` in a
    /// `float`, so it prints as that `f32` would.
    pub fn formatScalar(v: Value, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (v) {
            .bool => |x| try w.writeAll(if (x) "true" else "false"),
            .abstract_int => |x| try w.print("{d}", .{x}),
            .i32 => |x| try w.print("{d}", .{x}),
            .u32 => |x| try w.print("{d}", .{x}),
            .i64 => |x| try w.print("{d}", .{x}),
            .u64 => |x| try w.print("{d}", .{x}),
            .abstract_float => |x| try formatFloat(w, x, false),
            .f16 => |x| try formatFloat(w, x, true),
            else => try formatFloat(w, v.f32, true), // f32; composites are not printed
        }
    }

    /// The scalar as text, allocated from `gpa`.
    pub fn scalarText(v: Value, gpa: Allocator) Allocator.Error![]const u8 {
        var out: std.Io.Writer.Allocating = .init(gpa);
        v.formatScalar(&out.writer) catch return error.OutOfMemory;
        return out.written();
    }
};

/// The exact decimal expansion of a finite positive double: `0.DIGITS * 10^exp10`, `digits` without trailing zeros.
const Decimal = struct { digits: []const u8, exp10: i32 };

fn exactDecimal(gpa: Allocator, x: f64) Allocator.Error!Decimal {
    const bits: u64 = @bitCast(x);
    const biased: u32 = @intCast((bits >> 52) & 0x7ff);
    const frac = bits & ((@as(u64, 1) << 52) - 1);
    const m: u64 = if (biased == 0) frac else frac | (@as(u64, 1) << 52);
    const ex: i32 = if (biased == 0) -1074 else @as(i32, @intCast(biased)) - 1075;
    // value = m * 2^ex. Little-endian decimal digits of m * (ex >= 0 ? 2^ex : 5^-ex), then the decimal point shift.
    var digits: std.ArrayList(u8) = .empty;
    var rest = m;
    while (rest != 0) : (rest /= 10) try digits.append(gpa, @intCast(rest % 10));
    const factor: u32 = if (ex >= 0) 2 else 5;
    var left: u32 = @abs(ex);
    while (left > 0) : (left -= 1) {
        var carry: u32 = 0;
        for (digits.items) |*d| {
            const v = @as(u32, d.*) * factor + carry;
            d.* = @intCast(v % 10);
            carry = v / 10;
        }
        while (carry != 0) : (carry /= 10) try digits.append(gpa, @intCast(carry % 10));
    }
    const len: i32 = @intCast(digits.items.len);
    std.mem.reverse(u8, digits.items);
    for (digits.items) |*d| d.* += '0';
    const trimmed = std.mem.trimEnd(u8, digits.items, "0");
    return .{ .digits = trimmed, .exp10 = len - (if (ex < 0) -ex else 0) };
}

const Rounded = struct { digits: []const u8, carried: bool };

/// Rounds the digit string `d` to its first `keep` digits, half to even on the exact remainder. A carry out of the first
/// digit ("999" to "1000") is reported by `carried` and the result has `keep + 1` digits then.
fn roundDigits(gpa: Allocator, d: []const u8, keep: usize) Allocator.Error!Rounded {
    var out = try gpa.alloc(u8, keep + 1);
    @memset(out, '0');
    const n = @min(keep, d.len);
    @memcpy(out[1..][0..n], d[0..n]);
    if (d.len > keep) {
        const next = d[keep];
        const tail_nonzero = std.mem.trimEnd(u8, d[keep + 1 ..], "0").len != 0;
        const odd = (out[keep] - '0') % 2 == 1;
        if (next > '5' or (next == '5' and (tail_nonzero or odd))) {
            var i = keep;
            while (true) : (i -= 1) {
                if (out[i] == '9') {
                    out[i] = '0';
                } else {
                    out[i] += 1;
                    break;
                }
            }
        }
    }
    const carried = out[0] != '0';
    return .{ .digits = if (carried) out else out[1..], .carried = carried };
}

/// Writes `x` as Tint's messages do. A value with a fixed-notation form of at most 63 characters (20 decimals, exact
/// expansion, trailing zeros dropped but one kept) that reads back as `x` is written that way: `1.0`,
/// `0.10000000000000000555`, `10000000000000000000000.0`. Anything else uses the exponent form with 17 significant
/// digits (9 for `f32`), trailing zeros dropped: `1e+100`, `1.0000000000000001e+300`, `1.40129846e-45`.
pub fn formatFloat(w: *std.Io.Writer, x_in: f64, is_f32: bool) std.Io.Writer.Error!void {
    var scratch: [16384]u8 = undefined;
    var fba: std.heap.FixedBufferAllocator = .init(&scratch);
    const gpa = fba.allocator();
    const x = @abs(x_in);
    if (x_in < 0) try w.writeByte('-');
    if (x == 0) return w.writeAll("0.0");
    const dec = exactDecimal(gpa, x) catch unreachable; // a double has at most about 770 digits
    fixed: {
        if (@max(dec.exp10, 1) + 21 > 63) break :fixed;
        const keep: i32 = dec.exp10 + 20;
        var all: []const u8 = "";
        var carried = false;
        if (keep >= 0) {
            const r = roundDigits(gpa, dec.digits, @intCast(keep)) catch unreachable;
            all = r.digits;
            carried = r.carried;
        }
        const exp10 = dec.exp10 + @intFromBool(carried);
        var text: std.ArrayList(u8) = .empty;
        if (exp10 <= 0) {
            text.append(gpa, '0') catch unreachable;
        } else for (0..@intCast(exp10)) |i| text.append(gpa, if (i < all.len) all[i] else '0') catch unreachable;
        text.append(gpa, '.') catch unreachable;
        for (0..20) |k| {
            const pos: i32 = @as(i32, @intCast(k)) + exp10;
            text.append(gpa, if (pos >= 0 and pos < all.len) all[@intCast(pos)] else '0') catch unreachable;
        }
        if (!readsBack(text.items, x, is_f32)) break :fixed;
        var end = text.items.len;
        while (text.items[end - 1] == '0' and text.items[end - 2] != '.') end -= 1;
        return w.writeAll(text.items[0..end]);
    }
    const r = roundDigits(gpa, dec.digits, if (is_f32) 9 else 17) catch unreachable;
    const mant = std.mem.trimEnd(u8, r.digits, "0");
    const exp = dec.exp10 - 1 + @intFromBool(r.carried);
    try w.writeByte(mant[0]);
    if (mant.len > 1) {
        try w.writeByte('.');
        try w.writeAll(mant[1..]);
    }
    try w.print("e{c}{d:0>2}", .{ @as(u8, if (exp < 0) '-' else '+'), @abs(exp) });
}

fn readsBack(text: []const u8, x: f64, is_f32: bool) bool {
    if (is_f32) return (std.fmt.parseFloat(f32, text) catch return false) == @as(f32, @floatCast(x));
    return (std.fmt.parseFloat(f64, text) catch return false) == x;
}

fn expectFloatText(want: []const u8, x: f64, is_f32: bool) !void {
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try formatFloat(&w, x, is_f32);
    try std.testing.expectEqualStrings(want, w.buffered());
}

test "floats print as Tint prints them" {
    try expectFloatText("1.0", 1.0, false);
    try expectFloatText("-1.5", -1.5, false);
    try expectFloatText("123456789.0", 123456789.0, false);
    try expectFloatText("0.0000125", 1.25e-5, false);
    try expectFloatText("0.10000000000000000555", 0.1, false);
    try expectFloatText("0.33333333333333331483", 0.3333333333333333, false);
    try expectFloatText("10000000000000000000000.0", 1e22, false);
    try expectFloatText("100000000000000000620008645040778319495168.0", 1e41, false);
    try expectFloatText("1e+42", 1e42, false);
    try expectFloatText("1e+100", 1e100, false);
    try expectFloatText("1.0000000000000001e+300", 1e300, false);
    try expectFloatText("9.9999999999999993e+44", 1e45, false);
    try expectFloatText("1.0000000000000001e-30", 1e-30, false);
    try expectFloatText("0.00000000000000000001", 1e-20, false);
    try expectFloatText("1e-300", 1e-300, false);
    try expectFloatText("4.9406564584124654e-324", 5e-324, false);
    try expectFloatText("999999999999999939709166371603178586112.0", 1e39, false);
    try expectFloatText("1000000015047466219876688855040.0", @as(f32, 1e30), true);
    try expectFloatText("99999996802856924650656260769173209088.0", @as(f32, 1e38), true);
    try expectFloatText("0.10000000149011611938", @as(f32, 0.1), true);
    try expectFloatText("1.40129846e-45", @as(f32, 1e-45), true);
    try expectFloatText("0.0", 0.0, false);
}

test "scalars print and compare" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const cases = [_]struct { Value, []const u8 }{
        .{ .{ .abstract_int = -9223372036854775807 }, "-9223372036854775807" },
        .{ .{ .i32 = -2147483648 }, "-2147483648" },
        .{ .{ .u32 = 4294967295 }, "4294967295" },
        .{ .{ .bool = true }, "true" },
        .{ .{ .bool = false }, "false" },
        .{ .{ .abstract_float = 2 }, "2.0" },
        .{ .{ .f32 = 0.5 }, "0.5" },
    };
    for (cases) |c| {
        const t = try c[0].scalarText(gpa);
        try std.testing.expectEqualStrings(c[1], t);
    }
}

test "composites: elements, splats and equality" {
    const one: Value = .{ .f32 = 1 };
    const a: Value = .{ .composite = &.{ one, one, one } };
    const b: Value = .{ .splat = .{ .elem = &one, .count = 3 } };
    try std.testing.expectEqual(@as(u32, 3), a.count());
    try std.testing.expectEqual(@as(u32, 3), b.count());
    try std.testing.expect(a.eql(b) and b.eql(a));
    try std.testing.expect(a.at(2).eql(one) and b.at(1).eql(one));
    try std.testing.expect(!a.eql(.{ .splat = .{ .elem = &one, .count = 2 } }));
    try std.testing.expect(!a.eql(.{ .composite = &.{ one, one, .{ .f32 = 2 } } }));
    try std.testing.expect(!a.eql(one));
    try std.testing.expectEqual(@as(u32, 0), one.count());
    try std.testing.expect(one.at(0).eql(one));
    try std.testing.expect(!(Value{ .f32 = 0.0 }).eql(.{ .f32 = -0.0 }));
    try std.testing.expect((Value{ .abstract_float = 1.5 }).eql(.{ .abstract_float = 1.5 }));
    try std.testing.expect(!(Value{ .abstract_float = 1.5 }).eql(.{ .abstract_int = 1 }));
    try std.testing.expect((Value{ .bool = true }).eql(.{ .bool = true }));
    try std.testing.expect(!(Value{ .bool = true }).eql(.{ .u32 = 1 }));
    try std.testing.expect((Value{ .i32 = 3 }).eql(.{ .i32 = 3 }));
    try std.testing.expect(!(Value{ .u32 = 3 }).eql(.{ .i32 = 3 }));
    try std.testing.expect(!(Value{ .abstract_int = 3 }).eql(.{ .u32 = 3 }));
}

test "digit rounding is half to even and carries out of the first digit" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const cases = [_]struct { []const u8, usize, []const u8, bool }{
        .{ "999", 2, "100", true },
        .{ "995", 2, "100", true },
        .{ "125", 2, "12", false },
        .{ "135", 2, "14", false },
        .{ "1251", 2, "13", false },
        .{ "12", 4, "1200", false },
        .{ "1249", 2, "12", false },
    };
    for (cases) |c| {
        const r = try roundDigits(gpa, c[0], c[1]);
        try std.testing.expectEqualStrings(c[2], r.digits);
        try std.testing.expectEqual(c[3], r.carried);
    }
}

test "f16 values print as Tint's float operands and compare by bits" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    try std.testing.expectEqualStrings("65504.0", try (Value{ .f16 = 65504 }).scalarText(gpa));
    try std.testing.expectEqualStrings("0.0999755859375", try (Value{ .f16 = 0.1 }).scalarText(gpa));
    try std.testing.expectEqualStrings("-1.5", try (Value{ .f16 = -1.5 }).scalarText(gpa));
    try std.testing.expect((Value{ .f16 = 1.5 }).eql(.{ .f16 = 1.5 }));
    try std.testing.expect(!(Value{ .f16 = 0.0 }).eql(.{ .f16 = -0.0 }));
    try std.testing.expect(!(Value{ .f16 = 1.5 }).eql(.{ .f32 = 1.5 }));
}
