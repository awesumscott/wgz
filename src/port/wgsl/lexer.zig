//! WGSL lexer: source text to a token array, stopping at the first lexical error.
//! Skips blankspace, `//` comments and nested `/* */` comments. Every literal form of the spec grammar is one
//! `int_literal` or `float_literal` token; the suffix is read back with `literalSuffix`.
//! Identifiers are ASCII; a run containing any non-ASCII byte is a `non_ascii_ident` token, which the parser reports as
//! unsupported. Reserved words are errors wherever they appear (the grammar has no position that allows one).
const std = @import("std");
const source = @import("source.zig");
const diag = @import("diag.zig");

/// What a token is. `lt`/`gt` are retagged `template_args_start`/`template_args_end` by `templates.discover`.
pub const Tag = enum {
    eof,
    ident,
    non_ascii_ident,
    underscore,
    int_literal,
    float_literal,

    kw_alias,
    kw_break,
    kw_case,
    kw_const,
    kw_const_assert,
    kw_continue,
    kw_continuing,
    kw_default,
    kw_diagnostic,
    kw_discard,
    kw_else,
    kw_enable,
    kw_false,
    kw_fn,
    kw_for,
    kw_if,
    kw_let,
    kw_loop,
    kw_override,
    kw_requires,
    kw_return,
    kw_struct,
    kw_switch,
    kw_true,
    kw_var,
    kw_while,

    /// `&`
    amp,
    /// `&&`
    amp_amp,
    /// `&=`
    amp_eq,
    /// `->`
    arrow,
    /// `@`
    at,
    /// `/`
    slash,
    /// `/=`
    slash_eq,
    /// `!`
    bang,
    /// `!=`
    bang_eq,
    l_bracket,
    r_bracket,
    l_brace,
    r_brace,
    l_paren,
    r_paren,
    colon,
    comma,
    /// `=`
    eq,
    /// `==`
    eq_eq,
    /// `>`
    gt,
    /// `>=`
    gt_eq,
    /// `>>`
    gt_gt,
    /// `>>=`
    gt_gt_eq,
    /// `<`
    lt,
    /// `<=`
    lt_eq,
    /// `<<`
    lt_lt,
    /// `<<=`
    lt_lt_eq,
    /// `%`
    percent,
    /// `%=`
    percent_eq,
    /// `-`
    minus,
    /// `--`
    minus_minus,
    /// `-=`
    minus_eq,
    period,
    /// `+`
    plus,
    /// `++`
    plus_plus,
    /// `+=`
    plus_eq,
    /// `|`
    pipe,
    /// `||`
    pipe_pipe,
    /// `|=`
    pipe_eq,
    semicolon,
    /// `*`
    star,
    /// `*=`
    star_eq,
    tilde,
    /// `^`
    caret,
    /// `^=`
    caret_eq,
    /// `<` that opens a template list (set by `templates.discover`).
    template_args_start,
    /// `>` that closes a template list (set by `templates.discover`).
    template_args_end,
};

/// A token: its tag and byte range.
pub const Token = struct {
    tag: Tag,
    start: u32,
    len: u32,

    /// The token's range as a span.
    pub fn span(self: Token) source.Span {
        return .{ .start = self.start, .len = self.len };
    }

    /// The token's text.
    pub fn text(self: Token, src: []const u8) []const u8 {
        return src[self.start..][0..self.len];
    }
};

/// The result of lexing: tokens (always ending with `eof`) and the first lexical error, if any.
/// After an error the tokens are those before it, then `eof`.
pub const Result = struct { tokens: []const Token, diagnostic: ?diag.Diagnostic };

/// The suffix of a numeric literal.
pub const Suffix = enum { none, i, u, f, h, li, lu };

const keywords = std.StaticStringMap(Tag).initComptime(.{
    .{ "alias", .kw_alias },
    .{ "break", .kw_break },
    .{ "case", .kw_case },
    .{ "const", .kw_const },
    .{ "const_assert", .kw_const_assert },
    .{ "continue", .kw_continue },
    .{ "continuing", .kw_continuing },
    .{ "default", .kw_default },
    .{ "diagnostic", .kw_diagnostic },
    .{ "discard", .kw_discard },
    .{ "else", .kw_else },
    .{ "enable", .kw_enable },
    .{ "false", .kw_false },
    .{ "fn", .kw_fn },
    .{ "for", .kw_for },
    .{ "if", .kw_if },
    .{ "let", .kw_let },
    .{ "loop", .kw_loop },
    .{ "override", .kw_override },
    .{ "requires", .kw_requires },
    .{ "return", .kw_return },
    .{ "struct", .kw_struct },
    .{ "switch", .kw_switch },
    .{ "true", .kw_true },
    .{ "var", .kw_var },
    .{ "while", .kw_while },
});

/// WGSL's reserved words (spec section 16.2).
const reserved = std.StaticStringMap(void).initComptime(.{
    .{"NULL"},          .{"Self"},         .{"abstract"},         .{"active"},          .{"alignas"},       .{"alignof"},          .{"as"},
    .{"asm"},           .{"asm_fragment"}, .{"async"},            .{"attribute"},       .{"auto"},          .{"await"},            .{"become"},
    .{"non_coherent"},  .{"noncoherent"},  .{"cast"},             .{"catch"},           .{"class"},         .{"co_await"},         .{"co_return"},
    .{"co_yield"},      .{"coherent"},     .{"column_major"},     .{"common"},          .{"compile"},       .{"compile_fragment"}, .{"concept"},
    .{"const_cast"},    .{"consteval"},    .{"constexpr"},        .{"constinit"},       .{"crate"},         .{"debugger"},         .{"decltype"},
    .{"delete"},        .{"demote"},       .{"demote_to_helper"}, .{"do"},              .{"dynamic_cast"},  .{"enum"},             .{"explicit"},
    .{"export"},        .{"extends"},      .{"extern"},           .{"external"},        .{"fallthrough"},   .{"filter"},           .{"final"},
    .{"finally"},       .{"friend"},       .{"from"},             .{"fxgroup"},         .{"get"},           .{"goto"},             .{"groupshared"},
    .{"highp"},         .{"impl"},         .{"implements"},       .{"import"},          .{"inline"},        .{"instanceof"},       .{"interface"},
    .{"layout"},        .{"lowp"},         .{"macro"},            .{"macro_rules"},     .{"match"},         .{"mediump"},          .{"meta"},
    .{"mod"},           .{"module"},       .{"move"},             .{"mut"},             .{"mutable"},       .{"namespace"},        .{"new"},
    .{"nil"},           .{"noexcept"},     .{"noinline"},         .{"nointerpolation"}, .{"noperspective"}, .{"null"},             .{"nullptr"},
    .{"of"},            .{"operator"},     .{"package"},          .{"packoffset"},      .{"partition"},     .{"pass"},             .{"patch"},
    .{"pixelfragment"}, .{"precise"},      .{"precision"},        .{"premerge"},        .{"priv"},          .{"protected"},        .{"pub"},
    .{"public"},        .{"readonly"},     .{"ref"},              .{"regardless"},      .{"register"},      .{"reinterpret_cast"}, .{"require"},
    .{"resource"},      .{"restrict"},     .{"self"},             .{"set"},             .{"shared"},        .{"sizeof"},           .{"smooth"},
    .{"snorm"},         .{"static"},       .{"static_assert"},    .{"static_cast"},     .{"std"},           .{"subroutine"},       .{"super"},
    .{"target"},        .{"template"},     .{"this"},             .{"thread_local"},    .{"throw"},         .{"trait"},            .{"try"},
    .{"type"},          .{"typedef"},      .{"typeid"},           .{"typename"},        .{"typeof"},        .{"union"},            .{"unless"},
    .{"unorm"},         .{"unsafe"},       .{"unsized"},          .{"use"},             .{"using"},         .{"varying"},          .{"virtual"},
    .{"volatile"},      .{"wgsl"},         .{"where"},            .{"with"},            .{"writeonly"},     .{"yield"},
});

/// Whether `word` is a WGSL reserved word.
pub fn isReserved(word: []const u8) bool {
    return reserved.has(word);
}

/// The suffix of the literal token `tok` whose text is `lit`. A hex float without an exponent has none
/// (its trailing `f` is a digit).
pub fn literalSuffix(tag: Tag, lit: []const u8) Suffix {
    if (lit.len == 0) return .none;
    const last = lit[lit.len - 1];
    switch (tag) {
        .int_literal => {
            const wide = lit.len > 2 and lit[lit.len - 2] == 'l';
            return switch (last) {
                'i' => if (wide) .li else .i,
                'u' => if (wide) .lu else .u,
                else => .none,
            };
        },
        .float_literal => {
            const hex = lit.len > 1 and lit[0] == '0' and (lit[1] == 'x' or lit[1] == 'X');
            if (hex and std.mem.indexOfAny(u8, lit, "pP") == null) return .none;
            return switch (last) {
                'f' => .f,
                'h' => .h,
                else => .none,
            };
        },
        else => return .none,
    }
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isIdentStart(c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_';
}

fn isIdentContinue(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Length of the blankspace code point at `text[i]` (space, tab, line breaks, U+200E, U+200F), or 0.
fn blankLen(text: []const u8, i: usize) usize {
    switch (text[i]) {
        ' ', '\t' => return 1,
        else => {},
    }
    const n = source.lineBreakLen(text, i);
    if (n != 0) return n;
    if (i + 2 < text.len and text[i] == 0xE2 and text[i + 1] == 0x80 and (text[i + 2] == 0x8E or text[i + 2] == 0x8F)) return 3;
    return 0;
}

const Lexer = struct {
    gpa: std.mem.Allocator,
    text: []const u8,
    pos: usize = 0,
    tokens: std.ArrayList(Token) = .empty,
    failure: ?diag.Diagnostic = null,

    fn fail(self: *Lexer, start: usize, len: usize, comptime fmt: []const u8, args: anytype) error{OutOfMemory}!void {
        self.failure = .{
            .span = .{ .start = @intCast(start), .len = @intCast(@max(len, 1)) },
            .message = try std.fmt.allocPrint(self.gpa, fmt, args),
        };
    }

    fn push(self: *Lexer, tag: Tag, start: usize, end: usize) error{OutOfMemory}!void {
        try self.tokens.append(self.gpa, .{ .tag = tag, .start = @intCast(start), .len = @intCast(end - start) });
        self.pos = end;
    }

    fn peek(self: *const Lexer, at: usize) u8 {
        return if (at < self.text.len) self.text[at] else 0;
    }

    /// Skips blankspace and comments; sets `failure` for an unterminated block comment.
    fn skipTrivia(self: *Lexer) error{OutOfMemory}!void {
        const t = self.text;
        while (self.pos < t.len) {
            const n = blankLen(t, self.pos);
            if (n != 0) {
                self.pos += n;
            } else if (t[self.pos] == '/' and self.peek(self.pos + 1) == '/') {
                while (self.pos < t.len and source.lineBreakLen(t, self.pos) == 0) self.pos += 1;
            } else if (t[self.pos] == '/' and self.peek(self.pos + 1) == '*') {
                const open = self.pos;
                var depth: usize = 0;
                while (true) {
                    if (self.pos + 1 >= t.len) {
                        try self.fail(open, 2, "unterminated block comment", .{});
                        return;
                    }
                    if (t[self.pos] == '/' and t[self.pos + 1] == '*') {
                        depth += 1;
                        self.pos += 2;
                    } else if (t[self.pos] == '*' and t[self.pos + 1] == '/') {
                        depth -= 1;
                        self.pos += 2;
                        if (depth == 0) break;
                    } else self.pos += 1;
                }
            } else return;
        }
    }

    fn word(self: *Lexer) error{OutOfMemory}!void {
        const t = self.text;
        const start = self.pos;
        var i = start;
        var ascii = true;
        while (i < t.len and (isIdentContinue(t[i]) or t[i] >= 0x80)) {
            if (t[i] >= 0x80) {
                if (blankLen(t, i) != 0) break;
                ascii = false;
                const n = std.unicode.utf8ByteSequenceLength(t[i]) catch 0;
                if (n == 0 or i + n > t.len or !std.unicode.utf8ValidateSlice(t[i..][0..n])) {
                    try self.fail(i, 1, "invalid UTF-8", .{});
                    return;
                }
                i += n;
            } else i += 1;
        }
        const w = t[start..i];
        if (!ascii) return self.push(.non_ascii_ident, start, i);
        if (std.mem.eql(u8, w, "_")) return self.push(.underscore, start, i);
        if (w.len >= 2 and w[0] == '_' and w[1] == '_') {
            return self.fail(start, w.len, "identifiers must not start with two or more underscores", .{});
        }
        if (keywords.get(w)) |tag| return self.push(tag, start, i);
        if (reserved.has(w)) return self.fail(start, w.len, "'{s}' is a reserved keyword", .{w});
        try self.push(.ident, start, i);
    }

    fn digitsFrom(self: *const Lexer, at: usize, hex: bool) usize {
        var i = at;
        while (i < self.text.len and (if (hex) std.ascii.isHex(self.text[i]) else isDigit(self.text[i]))) i += 1;
        return i;
    }

    /// Scans `[eE][+-]?digits+` (or with `pP`) at `at` when present: returns its end, `at` when absent, error.Malformed when malformed.
    fn exponent(self: *const Lexer, at: usize, hex: bool) error{Malformed}!usize {
        const c = self.peek(at);
        if (!(if (hex) (c == 'p' or c == 'P') else (c == 'e' or c == 'E'))) return at;
        var i = at + 1;
        if (self.peek(i) == '+' or self.peek(i) == '-') i += 1;
        const end = self.digitsFrom(i, false);
        if (end == i) return error.Malformed;
        return end;
    }

    fn number(self: *Lexer) error{OutOfMemory}!void {
        const t = self.text;
        const start = self.pos;
        const hex = t[start] == '0' and (self.peek(start + 1) == 'x' or self.peek(start + 1) == 'X');
        var i = start;
        var is_float = false;
        var has_exp = false;
        var bad: ?[]const u8 = null;
        var int_digits: usize = 0;
        // The end of the literal text a message quotes (the incomplete exponent's), else 0.
        var bad_text_end: usize = 0;
        if (hex) {
            i += 2;
            const d1 = self.digitsFrom(i, true);
            int_digits = d1 - i;
            i = d1;
            var frac: usize = 0;
            if (self.peek(i) == '.') {
                is_float = true;
                const d2 = self.digitsFrom(i + 1, true);
                frac = d2 - (i + 1);
                i = d2;
            }
            if (int_digits + frac == 0) bad = "integer or float hex literal has no significant digits";
            if (bad == null) {
                if (self.exponent(i, true)) |e| {
                    has_exp = e != i;
                    i = e;
                } else |_| bad = "expected an exponent value for hex float";
            }
            if (bad == null and has_exp) is_float = true;
        } else {
            const d1 = self.digitsFrom(i, false);
            int_digits = d1 - i;
            i = d1;
            if (self.peek(i) == '.') {
                is_float = true;
                i = self.digitsFrom(i + 1, false);
            }
            if (self.exponent(i, false)) |e| {
                if (e != i) {
                    has_exp = true;
                    is_float = true;
                }
                i = e;
            } else |_| {
                bad = "incomplete exponent for floating point literal: ";
                bad_text_end = i + 1 + @as(usize, if (self.peek(i + 1) == '+' or self.peek(i + 1) == '-') 1 else 0);
            }
        }
        if (bad == null) {
            const c = self.peek(i);
            if (hex) {
                if (is_float) {
                    if (has_exp and (c == 'f' or c == 'h')) i += 1;
                } else if (c == 'i' or c == 'u') {
                    i += 1;
                } else if (c == 'l' and (self.peek(i + 1) == 'i' or self.peek(i + 1) == 'u')) i += 2;
            } else if (is_float) {
                if (c == 'f' or c == 'h') i += 1;
            } else if (c == 'i' or c == 'u' or c == 'f' or c == 'h') {
                is_float = c == 'f' or c == 'h';
                i += 1;
            } else if (c == 'l' and (self.peek(i + 1) == 'i' or self.peek(i + 1) == 'u')) i += 2;
            // A suffix that does not fit ends the literal: `1x` is the integer `1` and the name `x`, as in Tint.
            if (!hex and !is_float and int_digits > 1 and t[start] == '0') bad = "integer literal cannot have leading 0s";
        }
        if (bad) |msg| {
            var end = i;
            while (end < t.len and isIdentContinue(t[end])) end += 1;
            if (end < t.len and (t[end] == '+' or t[end] == '-') and std.mem.indexOfScalar(u8, "eEpP", t[end - 1]) != null) {
                end = self.digitsFrom(end + 1, false);
            }
            return self.fail(start, end - start, "{s}{s}", .{ msg, if (bad_text_end != 0) t[start..bad_text_end] else "" });
        }
        try self.push(if (is_float) .float_literal else .int_literal, start, i);
    }

    fn punct(self: *Lexer) error{OutOfMemory}!void {
        const t = self.text;
        const p = self.pos;
        const c = t[p];
        const c1 = self.peek(p + 1);
        const c2 = self.peek(p + 2);
        const Pick = struct { tag: Tag, len: usize };
        const pick: ?Pick = switch (c) {
            '&' => if (c1 == '&') .{ .tag = .amp_amp, .len = 2 } else if (c1 == '=') .{ .tag = .amp_eq, .len = 2 } else .{ .tag = .amp, .len = 1 },
            '-' => if (c1 == '>') .{ .tag = .arrow, .len = 2 } else if (c1 == '-') .{ .tag = .minus_minus, .len = 2 } else if (c1 == '=') .{ .tag = .minus_eq, .len = 2 } else .{ .tag = .minus, .len = 1 },
            '@' => .{ .tag = .at, .len = 1 },
            '/' => if (c1 == '=') .{ .tag = .slash_eq, .len = 2 } else .{ .tag = .slash, .len = 1 },
            '!' => if (c1 == '=') .{ .tag = .bang_eq, .len = 2 } else .{ .tag = .bang, .len = 1 },
            '[' => .{ .tag = .l_bracket, .len = 1 },
            ']' => .{ .tag = .r_bracket, .len = 1 },
            '{' => .{ .tag = .l_brace, .len = 1 },
            '}' => .{ .tag = .r_brace, .len = 1 },
            '(' => .{ .tag = .l_paren, .len = 1 },
            ')' => .{ .tag = .r_paren, .len = 1 },
            ':' => .{ .tag = .colon, .len = 1 },
            ',' => .{ .tag = .comma, .len = 1 },
            '=' => if (c1 == '=') .{ .tag = .eq_eq, .len = 2 } else .{ .tag = .eq, .len = 1 },
            '>' => if (c1 == '>' and c2 == '=') .{ .tag = .gt_gt_eq, .len = 3 } else if (c1 == '>') .{ .tag = .gt_gt, .len = 2 } else if (c1 == '=') .{ .tag = .gt_eq, .len = 2 } else .{ .tag = .gt, .len = 1 },
            '<' => if (c1 == '<' and c2 == '=') .{ .tag = .lt_lt_eq, .len = 3 } else if (c1 == '<') .{ .tag = .lt_lt, .len = 2 } else if (c1 == '=') .{ .tag = .lt_eq, .len = 2 } else .{ .tag = .lt, .len = 1 },
            '%' => if (c1 == '=') .{ .tag = .percent_eq, .len = 2 } else .{ .tag = .percent, .len = 1 },
            '.' => .{ .tag = .period, .len = 1 },
            '+' => if (c1 == '+') .{ .tag = .plus_plus, .len = 2 } else if (c1 == '=') .{ .tag = .plus_eq, .len = 2 } else .{ .tag = .plus, .len = 1 },
            '|' => if (c1 == '|') .{ .tag = .pipe_pipe, .len = 2 } else if (c1 == '=') .{ .tag = .pipe_eq, .len = 2 } else .{ .tag = .pipe, .len = 1 },
            ';' => .{ .tag = .semicolon, .len = 1 },
            '*' => if (c1 == '=') .{ .tag = .star_eq, .len = 2 } else .{ .tag = .star, .len = 1 },
            '~' => .{ .tag = .tilde, .len = 1 },
            '^' => if (c1 == '=') .{ .tag = .caret_eq, .len = 2 } else .{ .tag = .caret, .len = 1 },
            else => null,
        };
        if (pick) |k| return self.push(k.tag, p, p + k.len);
        try self.fail(p, 1, "invalid character found", .{});
    }

    fn run(self: *Lexer) error{OutOfMemory}!void {
        const t = self.text;
        while (true) {
            try self.skipTrivia();
            if (self.failure != null or self.pos >= t.len) return;
            const c = t[self.pos];
            if (isDigit(c) or (c == '.' and isDigit(self.peek(self.pos + 1)))) {
                try self.number();
            } else if (isIdentStart(c) or c >= 0x80) {
                try self.word();
            } else try self.punct();
            if (self.failure != null) return;
        }
    }
};

/// Lexes `text`. All allocations (tokens, the error message) come from `gpa`, which is meant to be an arena.
/// Text of 4 GiB or more is reported as an error, since spans are 32-bit.
pub fn lex(gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!Result {
    return lexLimited(gpa, text, std.math.maxInt(u32));
}

fn lexLimited(gpa: std.mem.Allocator, text: []const u8, limit: usize) error{OutOfMemory}!Result {
    var lx: Lexer = .{ .gpa = gpa, .text = text };
    if (text.len >= limit) {
        return .{ .tokens = &.{.{ .tag = .eof, .start = 0, .len = 0 }}, .diagnostic = .{ .span = .{ .start = 0, .len = 0 }, .message = "source is too large (4 GiB or more)" } };
    }
    try lx.run();
    try lx.tokens.append(gpa, .{ .tag = .eof, .start = @intCast(text.len), .len = 0 });
    return .{ .tokens = lx.tokens.items, .diagnostic = lx.failure };
}

fn lexOk(arena: std.mem.Allocator, text: []const u8) ![]const Token {
    const r = try lex(arena, text);
    try std.testing.expectEqual(@as(?diag.Diagnostic, null), r.diagnostic);
    return r.tokens;
}

fn expectOneLiteral(text: []const u8, tag: Tag, suffix: Suffix) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const toks = try lexOk(arena.allocator(), text);
    try std.testing.expectEqual(@as(usize, 2), toks.len);
    try std.testing.expectEqual(tag, toks[0].tag);
    try std.testing.expectEqual(@as(u32, @intCast(text.len)), toks[0].len);
    try std.testing.expectEqual(suffix, literalSuffix(toks[0].tag, toks[0].text(text)));
}

fn expectLexError(text: []const u8, start: u32, len: u32, message: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try lex(arena.allocator(), text);
    const d = r.diagnostic.?;
    try std.testing.expectEqualStrings(message, d.message);
    try std.testing.expectEqual(source.Span{ .start = start, .len = len }, d.span);
    try std.testing.expectEqual(Tag.eof, r.tokens[r.tokens.len - 1].tag);
}

fn expectTags(text: []const u8, tags: []const Tag) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const toks = try lexOk(arena.allocator(), text);
    try std.testing.expectEqual(tags.len + 1, toks.len);
    for (tags, toks[0..tags.len]) |want, got| try std.testing.expectEqual(want, got.tag);
}

test "decimal integer literals and suffixes" {
    for ([_][]const u8{ "0", "7", "1234567890" }) |s| try expectOneLiteral(s, .int_literal, .none);
    try expectOneLiteral("0i", .int_literal, .i);
    try expectOneLiteral("0u", .int_literal, .u);
    try expectOneLiteral("42i", .int_literal, .i);
    try expectOneLiteral("42u", .int_literal, .u);
}

test "hex integer literals and suffixes" {
    try expectOneLiteral("0x0", .int_literal, .none);
    try expectOneLiteral("0XdeadBEEF", .int_literal, .none);
    try expectOneLiteral("0x1f", .int_literal, .none);
    try expectOneLiteral("0x1fu", .int_literal, .u);
    try expectOneLiteral("0xAi", .int_literal, .i);
}

test "64-bit integer literal suffixes" {
    try expectOneLiteral("0li", .int_literal, .li);
    try expectOneLiteral("0lu", .int_literal, .lu);
    try expectOneLiteral("42li", .int_literal, .li);
    try expectOneLiteral("42lu", .int_literal, .lu);
    try expectOneLiteral("0x1fli", .int_literal, .li);
    try expectOneLiteral("0xFFlu", .int_literal, .lu);
    // `l` alone, or before another letter, is not a suffix: it starts a name.
    try expectTags("1l", &.{ .int_literal, .ident });
    try expectTags("1lx", &.{ .int_literal, .ident });
    try expectTags("1luu", &.{ .int_literal, .ident });
    try expectTags("1.5li", &.{ .float_literal, .ident });
}

test "decimal float literals and suffixes" {
    for ([_][]const u8{ "1.5", "1.", ".5", "0.0", "00.5", "1e3", "1E+3", "1e-3", "01e3", "1.e3", ".5e2", "1.5E-2" }) |s| try expectOneLiteral(s, .float_literal, .none);
    try expectOneLiteral("0f", .float_literal, .f);
    try expectOneLiteral("0h", .float_literal, .h);
    try expectOneLiteral("12f", .float_literal, .f);
    try expectOneLiteral("12h", .float_literal, .h);
    try expectOneLiteral("1.5f", .float_literal, .f);
    try expectOneLiteral("1.h", .float_literal, .h);
    try expectOneLiteral(".5f", .float_literal, .f);
    try expectOneLiteral("1e3f", .float_literal, .f);
    try expectOneLiteral("1e3h", .float_literal, .h);
}

test "hex float literals and suffixes" {
    for ([_][]const u8{ "0x.8", "0x1.", "0x1.8", "0xA.Fp0", "0x1p3", "0x1P-3", "0x.fp+2", "0x1.f" }) |s| try expectOneLiteral(s, .float_literal, .none);
    try expectOneLiteral("0x1p3f", .float_literal, .f);
    try expectOneLiteral("0x1.8p-1h", .float_literal, .h);
    try expectOneLiteral("0x1.8f", .float_literal, .none); // f is a digit here
}

test "malformed literals are rejected, in Tint's words" {
    try expectLexError("0x", 0, 2, "integer or float hex literal has no significant digits");
    try expectLexError("0x.", 0, 3, "integer or float hex literal has no significant digits");
    try expectLexError("0xg", 0, 3, "integer or float hex literal has no significant digits");
    try expectLexError("0x1p", 0, 4, "expected an exponent value for hex float");
    try expectLexError("0x1p+", 0, 5, "expected an exponent value for hex float");
    try expectLexError("1e", 0, 2, "incomplete exponent for floating point literal: 1e");
    try expectLexError("1.5e+", 0, 5, "incomplete exponent for floating point literal: 1.5e+");
    try expectLexError(".5e-;", 0, 4, "incomplete exponent for floating point literal: .5e-");
    try expectLexError("1e+h", 0, 3, "incomplete exponent for floating point literal: 1e+");
    try expectLexError("01", 0, 2, "integer literal cannot have leading 0s");
    try expectLexError("007u", 0, 4, "integer literal cannot have leading 0s");
    try expectLexError("00", 0, 2, "integer literal cannot have leading 0s");
}

test "a suffix that does not fit ends the literal and starts a name" {
    // Tint lexes `1x` as the integer `1` and the identifier `x`; the parser then finds the missing `;`.
    try expectTags("1.5u", &.{ .float_literal, .ident });
    try expectTags("1.5ff", &.{ .float_literal, .ident });
    try expectTags("1e3u", &.{ .float_literal, .ident });
    try expectTags("1x", &.{ .int_literal, .ident });
    try expectTags("1uu", &.{ .int_literal, .ident });
    try expectTags("0x1.8h", &.{ .float_literal, .ident });
    try expectTags("0x1.8u", &.{ .float_literal, .ident });
    try expectTags("0x1fh", &.{ .int_literal, .ident });
    try expectTags("1_000", &.{ .int_literal, .ident });
    try expectTags("12abc", &.{ .int_literal, .ident });
    try expectTags("1i2", &.{ .int_literal, .int_literal });
    try expectTags("01f", &.{.float_literal});
}

test "a period not followed by a digit is a token and member access is not a literal" {
    try expectTags("a.b", &.{ .ident, .period, .ident });
    try expectTags("a.x1", &.{ .ident, .period, .ident });
    try expectTags("1.0.x", &.{ .float_literal, .period, .ident });
    try expectTags("v[1].x", &.{ .ident, .l_bracket, .int_literal, .r_bracket, .period, .ident });
}

test "comments, nested comments and blankspace" {
    try expectTags("a // line\nb", &.{ .ident, .ident });
    try expectTags("a // no newline at end", &.{.ident});
    try expectTags("a /* x */ b", &.{ .ident, .ident });
    try expectTags("a /* x /* y */ z */ b", &.{ .ident, .ident });
    try expectTags("a /* /* */ /* */ */ b", &.{ .ident, .ident });
    try expectTags("a /* // \n */ b // /* \n c", &.{ .ident, .ident, .ident });
    try expectTags("a/**/b", &.{ .ident, .ident });
    try expectTags("a /*/ b */ c", &.{ .ident, .ident });
    try expectTags("a/b", &.{ .ident, .slash, .ident });
    try expectTags("a /= b", &.{ .ident, .slash_eq, .ident });
    // Every blankspace form separates tokens; a line break ends a line comment.
    try expectTags("a \t\n\r\x0B\x0C\u{85}\u{200E}\u{200F}\u{2028}\u{2029}b", &.{ .ident, .ident });
    for ([_][]const u8{ "\n", "\r\n", "\r", "\x0B", "\x0C", "\u{85}", "\u{2028}", "\u{2029}" }) |br| {
        var buf: [32]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "a // c{s}b", .{br});
        try expectTags(text, &.{ .ident, .ident });
    }
}

test "unterminated block comments are errors at the outermost opener" {
    try expectLexError("a /* never closed", 2, 2, "unterminated block comment");
    try expectLexError("a /* outer /* inner */ still open", 2, 2, "unterminated block comment");
    try expectLexError("/*", 0, 2, "unterminated block comment");
    try expectLexError("/* *", 0, 2, "unterminated block comment");
    try expectLexError("/*/", 0, 2, "unterminated block comment");
}

test "reserved words are errors, keywords are tags, near misses are identifiers" {
    try expectLexError("let target = 1;", 4, 6, "'target' is a reserved keyword");
    try expectLexError("sizeof", 0, 6, "'sizeof' is a reserved keyword");
    try expectLexError("x.yield", 2, 5, "'yield' is a reserved keyword");
    try expectTags("targets Target _target", &.{ .ident, .ident, .ident });
    try expectTags("read write vec3f array texture_2d align binding", &.{ .ident, .ident, .ident, .ident, .ident, .ident, .ident });
    try std.testing.expect(isReserved("NULL") and isReserved("wgsl") and !isReserved("fn") and !isReserved("null_"));
    for (keywords.keys(), keywords.values()) |k, v| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const toks = try lexOk(arena.allocator(), k);
        try std.testing.expectEqual(v, toks[0].tag);
    }
    for (reserved.keys()) |k| {
        try std.testing.expect(!keywords.has(k));
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const r = try lex(arena.allocator(), k);
        try std.testing.expect(r.diagnostic != null);
    }
}

test "underscores and identifier rules" {
    try expectTags("_ _a a_ a1_b _1", &.{ .underscore, .ident, .ident, .ident, .ident });
    try expectLexError("__x", 0, 3, "identifiers must not start with two or more underscores");
    try expectLexError("a __", 2, 2, "identifiers must not start with two or more underscores");
}

test "non-ASCII identifier runs are their own tag and invalid UTF-8 is an error" {
    try expectTags("h\u{e9}llo = 1", &.{ .non_ascii_ident, .eq, .int_literal });
    try expectTags("a\u{1f600}b c", &.{ .non_ascii_ident, .ident });
    try expectLexError("a \xff", 2, 1, "invalid UTF-8");
    try expectLexError("\u{e9}\xC3", 2, 1, "invalid UTF-8");
    try expectLexError("\xE2\x80", 0, 1, "invalid UTF-8");
}

test "invalid characters" {
    try expectLexError("a # b", 2, 1, "invalid character found");
    try expectLexError("a $", 2, 1, "invalid character found");
    try expectLexError("\"s\"", 0, 1, "invalid character found");
    try expectLexError("?", 0, 1, "invalid character found");
    try expectLexError("a\x00", 1, 1, "invalid character found");
    try expectLexError("\x7f", 0, 1, "invalid character found");
}

test "every punctuation token, longest match" {
    try expectTags(
        "& && &= -> @ / /= ! != [ ] { } ( ) : , = == > >= >> >>= < <= << <<= % %= - -- -= . + ++ += | || |= ; * *= ~ ^ ^=",
        &.{
            .amp,         .amp_amp,  .amp_eq,   .arrow,   .at,        .slash,   .slash_eq, .bang,      .bang_eq,    .l_bracket,
            .r_bracket,   .l_brace,  .r_brace,  .l_paren, .r_paren,   .colon,   .comma,    .eq,        .eq_eq,      .gt,
            .gt_eq,       .gt_gt,    .gt_gt_eq, .lt,      .lt_eq,     .lt_lt,   .lt_lt_eq, .percent,   .percent_eq, .minus,
            .minus_minus, .minus_eq, .period,   .plus,    .plus_plus, .plus_eq, .pipe,     .pipe_pipe, .pipe_eq,    .semicolon,
            .star,        .star_eq,  .tilde,    .caret,   .caret_eq,
        },
    );
    try expectTags("a>>=b<<=c", &.{ .ident, .gt_gt_eq, .ident, .lt_lt_eq, .ident });
    try expectTags("a-->b", &.{ .ident, .minus_minus, .gt, .ident });
}

test "token positions and the eof token" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn  main()";
    const toks = try lexOk(arena.allocator(), text);
    try std.testing.expectEqual(Token{ .tag = .kw_fn, .start = 0, .len = 2 }, toks[0]);
    try std.testing.expectEqualStrings("main", toks[1].text(text));
    try std.testing.expectEqual(source.Span{ .start = 4, .len = 4 }, toks[1].span());
    try std.testing.expectEqual(Token{ .tag = .eof, .start = 10, .len = 0 }, toks[toks.len - 1]);
    const empty = try lexOk(arena.allocator(), "");
    try std.testing.expectEqual(@as(usize, 1), empty.len);
}

test "an error stops the lexer and keeps the tokens before it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try lex(arena.allocator(), "a b # c d");
    try std.testing.expectEqual(@as(usize, 3), r.tokens.len);
    try std.testing.expect(r.diagnostic != null);
}

test "literalSuffix on non-literals and empty text" {
    try std.testing.expectEqual(Suffix.none, literalSuffix(.ident, "1u"));
    try std.testing.expectEqual(Suffix.none, literalSuffix(.int_literal, ""));
}

test "source of the size limit or more is an error" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try lexLimited(arena.allocator(), "abcd", 4);
    try std.testing.expectEqualStrings("source is too large (4 GiB or more)", r.diagnostic.?.message);
    try std.testing.expectEqual(@as(usize, 1), r.tokens.len);
    try std.testing.expectEqual(@as(?diag.Diagnostic, null), (try lexLimited(arena.allocator(), "abc", 4)).diagnostic);
}
