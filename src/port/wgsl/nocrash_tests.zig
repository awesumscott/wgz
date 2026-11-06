//! No-crash test for the front end's phases so far: a seeded mutation loop (byte flips, deletions, splices) over WGSL
//! samples, asserting lexing, template discovery, parsing, rendering and diagnostic rendering return and keep their
//! invariants (a mutant that parses renders to text that parses to the same tree).
//! `std.testing.fuzz` is not used: a plain seeded loop runs identically in `zig build test` and under coverage.
const std = @import("std");
const wgsl = @import("wgsl.zig");
const parser_tests = @import("parser_tests.zig");

const samples = [_][]const u8{
    "struct S { a: vec3f, @location(0) b: array<vec2f, 3>, }\n",
    "@group(0) @binding(1) var<storage, read_write> g: array<vec4<f32>>;\n",
    "fn f(x: f32) -> f32 { let y = x < 1.5e3 || x > 0x1p-2 ; return select(1.0, 2.0f, x >= 0.); }\n",
    "/* nested /* comment */ still */ const A: u32 = 0xFFu; // tail\n",
    "a<b>(c) x << 2u >>= 1; v[i] += 1i; if (a<b && c>d) { discard; }\r\nlet \u{e9}\u{20ac}\u{1f600} = 1;\u{2028}\u{85}\n",
    "texture_storage_2d<r32float, write> t; 1.e 0x 01 1e+ __x target #",
    "enable f16; diagnostic(off, a.b); @group(0) @binding(0) var<uniform> u: S; @compute @workgroup_size(8, 1) fn main(@builtin(global_invocation_id) id: vec3u) {}\n",
    "fn f(a: f32) -> f32 { var i = 0u; for (var j = 0; j < 3; j++) { i += 1u; } loop { if (a > 1.0) { break; } continuing { i++; break if i > 4u; } } switch i { case 1, 2: { return -a; } default { discard; } } while true { _ = a; } return (a + 1.0) * a[i].x; }\n",
    "const A = 1 << 2 | 3; alias V = array<vec2<f32>, 4>; override o: f32; const_assert A > 0; struct S { @align(16) a: f32, b: ptr<function, u32>, } ;;\n",
};

fn exercise(arena: std.mem.Allocator, text: []const u8) !void {
    const r = try wgsl.lexer.lex(arena, text);
    try std.testing.expect(r.tokens.len > 0);
    try std.testing.expectEqual(wgsl.lexer.Tag.eof, r.tokens[r.tokens.len - 1].tag);
    var prev_end: u32 = 0;
    for (r.tokens) |t| {
        try std.testing.expect(t.start >= prev_end);
        try std.testing.expect(t.start + t.len <= text.len);
        prev_end = t.start + t.len;
    }
    const out = try wgsl.templates.discover(arena, r.tokens);
    try std.testing.expectEqual(wgsl.lexer.Tag.eof, out[out.len - 1].tag);
    prev_end = 0;
    for (out) |t| {
        try std.testing.expect(t.start >= prev_end);
        try std.testing.expect(t.start + t.len <= text.len);
        prev_end = t.start + t.len;
    }
    if (r.diagnostic) |d| {
        try std.testing.expect(d.span.start <= text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try wgsl.diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
    }
    const parsed = try wgsl.parser.parse(arena, text);
    if (parsed.diagnostic) |d| {
        try std.testing.expect(d.span.start <= text.len);
        var w: std.Io.Writer.Discarding = .init(&.{});
        try wgsl.diag.render(&w.writer, .{ .path = "fuzz.wgsl", .text = text }, d);
    } else {
        _ = try parser_tests.expectRoundTrip(arena, text);
    }
}

test "mutated samples never crash the lexer or template discovery" {
    var prng: std.Random.DefaultPrng = .init(0x57475A);
    const rand = prng.random();
    var buf: [1024]u8 = undefined;
    for (samples) |s| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        try exercise(arena.allocator(), s);
    }
    for (0..4000) |_| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const base = samples[rand.uintLessThan(usize, samples.len)];
        @memcpy(buf[0..base.len], base);
        var len = base.len;
        for (0..1 + rand.uintLessThan(usize, 4)) |_| {
            switch (rand.uintLessThan(u8, 3)) {
                0 => if (len > 0) { // byte flip
                    buf[rand.uintLessThan(usize, len)] = rand.int(u8);
                },
                1 => if (len > 0) { // deletion
                    const at = rand.uintLessThan(usize, len);
                    const n = @min(1 + rand.uintLessThan(usize, 8), len - at);
                    std.mem.copyForwards(u8, buf[at..], buf[at + n .. len]);
                    len -= n;
                },
                else => { // splice a slice of another sample in
                    const other = samples[rand.uintLessThan(usize, samples.len)];
                    const from = rand.uintLessThan(usize, other.len);
                    const n = @min(1 + rand.uintLessThan(usize, 16), other.len - from);
                    if (len + n <= buf.len) {
                        const at = rand.uintLessThan(usize, len + 1);
                        std.mem.copyBackwards(u8, buf[at + n .. len + n], buf[at..len]);
                        @memcpy(buf[at..][0..n], other[from..][0..n]);
                        len += n;
                    }
                },
            }
        }
        try exercise(arena.allocator(), buf[0..len]);
    }
}
