//! Template list discovery (WGSL spec section 3.9), run on the token array before parsing.
//! It retags `<` and `>` tokens that delimit template lists as `template_args_start` / `template_args_end`, so the
//! parser never has to guess between `array<vec2f, 3>` and `a < b || c > d`. Where a closing `>` is the first
//! character of `>>`, `>=` or `>>=`, that token is split in two (the remainder is a token of its own, and may close
//! another list), so the output can be longer than the input.
const std = @import("std");
const lexer = @import("lexer.zig");

const Tag = lexer.Tag;
const Token = lexer.Token;

const Pending = struct { index: usize, depth: u32 };

fn isGtFamily(tag: Tag) bool {
    return tag == .gt or tag == .gt_gt or tag == .gt_eq or tag == .gt_gt_eq;
}

/// The tag left after dropping the leading `>` of `>>`, `>=` or `>>=`.
fn remainder(tag: Tag) Tag {
    return if (tag == .gt_gt) .gt else if (tag == .gt_eq) .eq else .gt_eq;
}

/// Returns `tokens` with template delimiters retagged (and `>`-family tokens split where one closes a list).
/// `tokens` is not modified; the result is allocated from `gpa` (meant to be an arena) and still ends with `eof`.
pub fn discover(gpa: std.mem.Allocator, tokens: []const Token) error{OutOfMemory}![]Token {
    var out: std.ArrayList(Token) = try .initCapacity(gpa, tokens.len);
    var pending: std.ArrayList(Pending) = .empty;
    defer pending.deinit(gpa);
    var depth: u32 = 0;
    for (tokens) |tok| {
        switch (tok.tag) {
            .lt => {
                // A list can only open right after a name, or `var` (`var<private>`).
                const prev_ok = out.items.len > 0 and switch (out.items[out.items.len - 1].tag) {
                    .ident, .kw_var => true,
                    else => false,
                };
                if (prev_ok) try pending.append(gpa, .{ .index = out.items.len, .depth = depth });
                try out.append(gpa, tok);
            },
            .gt, .gt_gt, .gt_eq, .gt_gt_eq => {
                var cur = tok;
                while (true) {
                    if (pending.items.len == 0 or pending.items[pending.items.len - 1].depth != depth) {
                        try out.append(gpa, cur);
                        break;
                    }
                    const open = pending.pop().?;
                    out.items[open.index].tag = .template_args_start;
                    try out.append(gpa, .{ .tag = .template_args_end, .start = cur.start, .len = 1 });
                    if (cur.tag == .gt) break;
                    cur = .{ .tag = remainder(cur.tag), .start = cur.start + 1, .len = cur.len - 1 };
                    if (!isGtFamily(cur.tag)) {
                        try out.append(gpa, cur);
                        break;
                    }
                }
            },
            .l_paren, .l_bracket => {
                depth += 1;
                try out.append(gpa, tok);
            },
            .r_paren, .r_bracket => {
                while (pending.items.len > 0 and pending.items[pending.items.len - 1].depth >= depth) _ = pending.pop();
                depth -|= 1;
                try out.append(gpa, tok);
            },
            .eq, .semicolon, .l_brace, .colon => {
                depth = 0;
                pending.clearRetainingCapacity();
                try out.append(gpa, tok);
            },
            .amp_amp, .pipe_pipe => {
                while (pending.items.len > 0 and pending.items[pending.items.len - 1].depth >= depth) _ = pending.pop();
                try out.append(gpa, tok);
            },
            else => try out.append(gpa, tok),
        }
    }
    return out.items;
}

/// Renders the stream with template delimiters as `{` `}` and every other token as `[text]`.
fn render(gpa: std.mem.Allocator, text: []const u8, toks: []const Token) ![]const u8 {
    var w: std.Io.Writer.Allocating = .init(gpa);
    for (toks) |t| switch (t.tag) {
        .template_args_start => try w.writer.writeAll("{"),
        .template_args_end => try w.writer.writeAll("}"),
        .eof => {},
        else => try w.writer.print("[{s}]", .{t.text(text)}),
    };
    return w.written();
}

fn expectDiscovered(text: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const r = try lexer.lex(gpa, text);
    try std.testing.expect(r.diagnostic == null);
    try std.testing.expectEqualStrings(want, try render(gpa, text, try discover(gpa, r.tokens)));
}

test "spec examples" {
    try expectDiscovered("A<B<<C>", "[A]{[B][<<][C]}");
    try expectDiscovered("A<B<=C>", "[A]{[B][<=][C]}");
    try expectDiscovered("A<(B>=C)>", "[A]{[(][B][>=][C][)]}");
    try expectDiscovered("A<(B!=C)>", "[A]{[(][B][!=][C][)]}");
    try expectDiscovered("A<(B==C)>", "[A]{[(][B][==][C][)]}");
    try expectDiscovered("array<i32,select(2,3,a>b)>", "[array]{[i32][,][select][(][2][,][3][,][a][>][b][)]}");
    try expectDiscovered("a[b<d]>()", "[a][[][b][<][d][]][>][(][)]");
    try expectDiscovered("a<b || c>d", "[a][<][b][||][c][>][d]");
}

test "templates in WGSL declarations and expressions" {
    try expectDiscovered("array<vec2f, 3>(a, b, c)", "[array]{[vec2f][,][3]}[(][a][,][b][,][c][)]");
    try expectDiscovered("a<b>(c)", "[a]{[b]}[(][c][)]");
    try expectDiscovered("x < y || z > w", "[x][<][y][||][z][>][w]");
    try expectDiscovered("var<private> v: vec3<f32>;", "[var]{[private]}[v][:][vec3]{[f32]}[;]");
    try expectDiscovered("var<storage, read_write> g: array<u32>;", "[var]{[storage][,][read_write]}[g][:][array]{[u32]}[;]");
    try expectDiscovered("texture_storage_2d<r32float, write>", "[texture_storage_2d]{[r32float][,][write]}");
    try expectDiscovered("ptr<function, array<f32, 4>>", "[ptr]{[function][,][array]{[f32][,][4]}}");
    try expectDiscovered("let x = a < b;", "[let][x][=][a][<][b][;]");
    try expectDiscovered("if (a < b) { x = c > d; }", "[if][(][a][<][b][)][{][x][=][c][>][d][;][}]");
    try expectDiscovered("a = b < c && d > e;", "[a][=][b][<][c][&&][d][>][e][;]");
    try expectDiscovered("1 < 2", "[1][<][2]");
}

test "a closing angle that starts >>, >= or >>= is split" {
    try expectDiscovered("array<vec2<f32>>", "[array]{[vec2]{[f32]}}");
    try expectDiscovered("array<array<array<f32>>>", "[array]{[array]{[array]{[f32]}}}");
    try expectDiscovered("var<private> x: array<f32>= y;", "[var]{[private]}[x][:][array]{[f32]}[=][y][;]");
    try expectDiscovered("a<b>>=c", "[a]{[b]}[>=][c]");
    try expectDiscovered("a<b<c>>=d", "[a]{[b]{[c]}}[=][d]");
    try expectDiscovered("a >> b", "[a][>>][b]");
    try expectDiscovered("a<b >> c", "[a]{[b]}[>][c]");
}

test "split tokens keep their source ranges" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "a<b<c>>=d";
    const r = try lexer.lex(arena.allocator(), text);
    const out = try discover(arena.allocator(), r.tokens);
    // a < b < c > > = d eof
    try std.testing.expectEqual(@as(usize, 10), out.len);
    try std.testing.expectEqual(Token{ .tag = .template_args_end, .start = 5, .len = 1 }, out[5]);
    try std.testing.expectEqual(Token{ .tag = .template_args_end, .start = 6, .len = 1 }, out[6]);
    try std.testing.expectEqual(Token{ .tag = .eq, .start = 7, .len = 1 }, out[7]);
    try std.testing.expectEqual(Token{ .tag = .eof, .start = 9, .len = 0 }, out[9]);
}

test "unbalanced input is left alone" {
    try expectDiscovered("a<b", "[a][<][b]");
    try expectDiscovered("a>b", "[a][>][b]");
    try expectDiscovered("a)<b>(c", "[a][)][<][b][>][(][c]");
    try expectDiscovered("f(a<b)>", "[f][(][a][<][b][)][>]");
    try expectDiscovered("a<b;>", "[a][<][b][;][>]");
    try expectDiscovered("a<b{>", "[a][<][b][{][>]");
    try expectDiscovered("a<b:c>", "[a][<][b][:][c][>]");
    try expectDiscovered("a<b=c>", "[a][<][b][=][c][>]");
    try expectDiscovered("", "");
}
