//! WGSL parser: recursive descent over the spec's recursive-descent grammar (section "Grammar for Recursive Descent
//! Parsing"), on the template-discovered token stream. It covers the whole language; whether a construct is in the
//! front end's supported scope is a later phase's question, except non-ASCII identifiers, which the parser reports
//! as unsupported where it would have to read one as a name.
//!
//! The first error stops parsing (Tint reports the first parse error, and so does the rest of the pipeline).
//! Messages follow Tint's: `expected 'X' for USE`, `unable to parse right side of OP expression`, and so on.
const std = @import("std");
const lexer = @import("lexer.zig");
const templates = @import("templates.zig");
const diag = @import("diag.zig");
const ast = @import("ast.zig");

const Tag = lexer.Tag;
const Index = ast.Index;
const Range = ast.Range;

/// A parse: the tree and the first error, if any. After an error the tree is incomplete and must not be used.
pub const Result = struct { ast: ast.Ast, diagnostic: ?diag.Diagnostic };

/// Nesting limit of expressions and statements (Tint's is 128 as well); deeper input is an error, not a stack overflow.
const max_depth = 128;

const Error = error{ OutOfMemory, ParseFailed };

const unsupported_ident = "'non-ASCII identifier' is not supported by the wgz WGSL front end";

/// Lexes, discovers templates and parses `text`. All allocations come from `gpa`, which is meant to be an arena;
/// the tree borrows `text`. A lexical error is reported when the parse reaches it (a parse error before it wins).
pub fn parse(gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!Result {
    const lexed = try lexer.lex(gpa, text);
    const toks = try templates.discover(gpa, lexed.tokens);
    const r = try parseTokens(gpa, text, toks);
    if (lexed.diagnostic) |ld| {
        if (r.result.diagnostic == null or r.at_eof) return .{ .ast = r.result.ast, .diagnostic = ld };
    }
    return r.result;
}

const Parsed = struct { result: Result, at_eof: bool };

fn parseTokens(gpa: std.mem.Allocator, text: []const u8, toks: []const lexer.Token) error{OutOfMemory}!Parsed {
    var p: Parser = .{ .gpa = gpa, .text = text, .toks = toks };
    try p.nodes.append(gpa, .{ .tag = .root, .main_token = 0, .data = .{ .lhs = 0, .rhs = 0 } });
    p.parseRoot() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseFailed => {},
    };
    return .{
        .result = .{
            .ast = .{ .text = text, .tokens = toks, .nodes = p.nodes.slice(), .extra = p.extra.items },
            .diagnostic = p.failure,
        },
        .at_eof = p.failure != null and toks[p.fail_tok].tag == .eof,
    };
}

fn punct(comptime tag: Tag) []const u8 {
    return switch (tag) {
        .semicolon => ";",
        .l_paren => "(",
        .r_paren => ")",
        .l_brace => "{",
        .r_brace => "}",
        .r_bracket => "]",
        .colon => ":",
        .comma => ",",
        .eq => "=",
        .template_args_end => ">",
        else => @compileError("no spelling for " ++ @tagName(tag)),
    };
}

const Parser = struct {
    gpa: std.mem.Allocator,
    text: []const u8,
    toks: []const lexer.Token,
    pos: u32 = 0,
    depth: u32 = 0,
    nodes: std.MultiArrayList(ast.Node) = .empty,
    extra: std.ArrayList(u32) = .empty,
    /// Lists under construction; a nested list is committed (and popped) before its parent continues.
    scratch: std.ArrayList(u32) = .empty,
    failure: ?diag.Diagnostic = null,
    fail_tok: u32 = 0,

    // ---- tokens ----

    fn tag(p: *const Parser) Tag {
        return p.toks[p.pos].tag;
    }

    fn peekTag(p: *const Parser, n: u32) Tag {
        return p.toks[@min(p.pos + n, @as(u32, @intCast(p.toks.len - 1)))].tag;
    }

    fn tokText(p: *const Parser, t: u32) []const u8 {
        return p.toks[t].text(p.text);
    }

    /// Consumes the current token (never moving past `eof`) and returns its index.
    fn next(p: *Parser) u32 {
        const t = p.pos;
        if (p.toks[t].tag != .eof) p.pos += 1;
        return t;
    }

    fn eatIf(p: *Parser, t: Tag) ?u32 {
        return if (p.tag() == t) p.next() else null;
    }

    fn failStatic(p: *Parser, tok: u32, msg: []const u8) Error {
        p.failure = .{ .span = p.toks[tok].span(), .message = msg };
        p.fail_tok = tok;
        return error.ParseFailed;
    }

    fn failFmt(p: *Parser, tok: u32, comptime fmt: []const u8, args: anytype) Error {
        const msg = std.fmt.allocPrint(p.gpa, fmt, args) catch return error.OutOfMemory;
        return p.failStatic(tok, msg);
    }

    fn expect(p: *Parser, comptime t: Tag, comptime use: []const u8) Error!u32 {
        if (p.tag() == t) return p.next();
        return p.failStatic(p.pos, "expected '" ++ comptime punct(t) ++ "' for " ++ use);
    }

    /// An identifier token; a non-ASCII one is unsupported, anything else is `expected identifier for USE`.
    fn expectIdent(p: *Parser, comptime use: []const u8) Error!u32 {
        switch (p.tag()) {
            .ident => return p.next(),
            .non_ascii_ident => return p.failStatic(p.pos, unsupported_ident),
            else => return p.failStatic(p.pos, "expected identifier for " ++ use),
        }
    }

    // ---- nodes and lists ----

    fn addNode(p: *Parser, t: ast.Tag, main: u32, lhs: u32, rhs: u32) Error!Index {
        const i: Index = @intCast(p.nodes.len);
        try p.nodes.append(p.gpa, .{ .tag = t, .main_token = main, .data = .{ .lhs = lhs, .rhs = rhs } });
        return i;
    }

    fn addExtra(p: *Parser, v: anytype) Error!u32 {
        const at: u32 = @intCast(p.extra.items.len);
        inline for (@typeInfo(@TypeOf(v)).@"struct".field_names) |name| try p.extra.append(p.gpa, @field(v, name));
        return at;
    }

    fn push(p: *Parser, v: u32) Error!void {
        try p.scratch.append(p.gpa, v);
    }

    /// Moves `scratch[top..]` into `extra` as one run.
    fn commit(p: *Parser, top: usize) Error!Range {
        const start: u32 = @intCast(p.extra.items.len);
        try p.extra.appendSlice(p.gpa, p.scratch.items[top..]);
        p.scratch.shrinkRetainingCapacity(top);
        return .{ .start = start, .end = @intCast(p.extra.items.len) };
    }

    fn commitAt(p: *Parser, top: usize) Error!u32 {
        return p.addExtra(try p.commit(top));
    }

    // ---- module ----

    fn parseRoot(p: *Parser) Error!void {
        const top = p.scratch.items.len;
        while (true) {
            const n = switch (p.tag()) {
                .kw_enable => try p.parseNameDirective(.enable_directive),
                .kw_requires => try p.parseNameDirective(.requires_directive),
                .kw_diagnostic => try p.parseDiagnosticDirective(),
                else => break,
            };
            try p.push(n);
        }
        while (p.tag() != .eof) try p.push(try p.parseGlobal());
        const r = try p.commit(top);
        p.nodes.set(0, .{ .tag = .root, .main_token = 0, .data = .{ .lhs = r.start, .rhs = r.end } });
    }

    fn parseNameDirective(p: *Parser, comptime t: ast.Tag) Error!Index {
        const kw = p.next();
        const use = comptime if (t == .enable_directive) "enable directive" else "requires directive";
        const top = p.scratch.items.len;
        try p.push(try p.expectIdent(use));
        while (p.eatIf(.comma) != null and p.tag() == .ident) try p.push(p.next());
        _ = try p.expect(.semicolon, use);
        const r = try p.commit(top);
        return p.addNode(t, kw, r.start, r.end);
    }

    /// `( severity , rule [,] )` with the rule `name` or `name.name`; returns the severity token and the `extra` index of the rule tokens.
    fn parseDiagnosticControl(p: *Parser) Error!struct { severity: u32, rule: u32 } {
        _ = try p.expect(.l_paren, "diagnostic attribute");
        const sev = try p.expectIdent("diagnostic severity");
        _ = try p.expect(.comma, "diagnostic attribute");
        const first = try p.expectIdent("diagnostic rule");
        var second: u32 = ast.no_token;
        if (p.eatIf(.period) != null) second = try p.expectIdent("diagnostic rule");
        _ = p.eatIf(.comma);
        _ = try p.expect(.r_paren, "diagnostic attribute");
        return .{ .severity = sev, .rule = try p.addExtra(.{ first, second }) };
    }

    fn parseDiagnosticDirective(p: *Parser) Error!Index {
        const kw = p.next();
        const c = try p.parseDiagnosticControl();
        _ = try p.expect(.semicolon, "diagnostic directive");
        return p.addNode(.diagnostic_directive, kw, c.severity, c.rule);
    }

    fn parseGlobal(p: *Parser) Error!Index {
        switch (p.tag()) {
            .semicolon => return p.addNode(.empty, p.next(), 0, 0),
            .kw_const_assert => return p.parseConstAssert(),
            .kw_struct => return p.parseStruct(),
            .kw_alias => {
                const kw = p.next();
                const name = try p.expectIdent("alias declaration");
                _ = try p.expect(.eq, "alias declaration");
                const ty = try p.parseTypeSpecifier("alias declaration");
                _ = try p.expect(.semicolon, "alias declaration");
                return p.addNode(.alias_decl, kw, name, ty);
            },
            .kw_const => {
                const n = try p.parseValueDecl(.const_decl, "'const' declaration", .{ .start = 0, .end = 0 });
                _ = try p.expect(.semicolon, "'const' declaration");
                return n;
            },
            .kw_fn, .kw_var, .kw_override => return p.parseAttributed(.{ .start = 0, .end = 0 }),
            .at => return p.parseAttributed(try p.parseAttrs()),
            .kw_enable => return p.failStatic(p.pos, "'enable' directives must come before all declarations"),
            .kw_requires => return p.failStatic(p.pos, "'requires' directives must come before all declarations"),
            .kw_diagnostic => return p.failStatic(p.pos, "'diagnostic' directives must come before all declarations"),
            .kw_let, .kw_if, .kw_for, .kw_while, .kw_loop, .kw_switch, .kw_return, .kw_break, .kw_continue, .kw_discard, .ident, .l_brace => {
                return p.failStatic(p.pos, "statement found outside of function body");
            },
            else => return p.failStatic(p.pos, "unexpected token"),
        }
    }

    /// A declaration that may carry attributes: `fn`, `var` or `override`.
    fn parseAttributed(p: *Parser, attrs: Range) Error!Index {
        switch (p.tag()) {
            .kw_fn => return p.parseFn(attrs),
            .kw_var => {
                const n = try p.parseVar(attrs);
                _ = try p.expect(.semicolon, "variable declaration");
                return n;
            },
            .kw_override => {
                const n = try p.parseValueDecl(.override_decl, "'override' declaration", attrs);
                _ = try p.expect(.semicolon, "'override' declaration");
                return n;
            },
            else => return p.failStatic(p.pos, "expected declaration after attributes"),
        }
    }

    fn parseConstAssert(p: *Parser) Error!Index {
        const kw = p.next();
        const cond = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse condition expression");
        _ = try p.expect(.semicolon, "const assertion");
        return p.addNode(.const_assert, kw, cond, 0);
    }

    fn parseStruct(p: *Parser) Error!Index {
        const kw = p.next();
        const name = try p.expectIdent("struct declaration");
        _ = try p.expect(.l_brace, "struct declaration");
        const top = p.scratch.items.len;
        while (true) {
            if (p.tag() != .at and p.tag() != .ident and p.tag() != .non_ascii_ident) break;
            const attrs = try p.parseAttrs();
            const member = try p.expectIdent("struct member");
            _ = try p.expect(.colon, "struct member");
            const ty = try p.parseTypeSpecifier("struct member");
            try p.push(try p.addNode(.struct_member, member, ty, try p.addExtra(attrs)));
            if (p.eatIf(.comma) == null) break;
        }
        if (p.scratch.items.len == top and p.tag() == .r_brace) {
            return p.failStatic(p.pos, "structures must have at least one member");
        }
        _ = try p.expect(.r_brace, "struct declaration");
        return p.addNode(.struct_decl, kw, name, try p.commitAt(top));
    }

    fn parseFn(p: *Parser, attrs: Range) Error!Index {
        const kw = p.next();
        const name = try p.expectIdent("function declaration");
        _ = try p.expect(.l_paren, "function declaration");
        const top = p.scratch.items.len;
        while (p.tag() != .r_paren) {
            const pattrs = try p.parseAttrs();
            const pname = try p.expectIdent("parameter");
            _ = try p.expect(.colon, "parameter");
            const ty = try p.parseTypeSpecifier("function parameter");
            try p.push(try p.addNode(.fn_param, pname, ty, try p.addExtra(pattrs)));
            if (p.eatIf(.comma) == null) break;
        }
        const params = try p.commit(top);
        _ = try p.expect(.r_paren, "function declaration");
        var ret_attrs: Range = .{ .start = 0, .end = 0 };
        var ret_type: Index = ast.none;
        if (p.eatIf(.arrow) != null) {
            ret_attrs = try p.parseAttrs();
            ret_type = try p.parseTypeSpecifier("function return type");
        }
        const body = try p.parseCompound("function body");
        const extra = try p.addExtra(ast.FnDecl{
            .attrs_start = attrs.start,
            .attrs_end = attrs.end,
            .name_token = name,
            .params_start = params.start,
            .params_end = params.end,
            .ret_attrs_start = ret_attrs.start,
            .ret_attrs_end = ret_attrs.end,
            .ret_type = ret_type,
            .body = body,
        });
        return p.addNode(.fn_decl, kw, extra, 0);
    }

    fn parseVar(p: *Parser, attrs: Range) Error!Index {
        const kw = p.next();
        var tmpl: Range = .{ .start = 0, .end = 0 };
        if (p.tag() == .template_args_start) tmpl = try p.parseTemplateArgs();
        const name = try p.expectIdent("variable declaration");
        var ty: Index = ast.none;
        if (p.eatIf(.colon) != null) ty = try p.parseTypeSpecifier("variable declaration");
        var init: Index = ast.none;
        if (p.eatIf(.eq) != null) {
            init = (try p.parseExpression()) orelse return p.failStatic(p.pos, "missing initializer for variable declaration");
        }
        const extra = try p.addExtra(ast.VarDecl{
            .attrs_start = attrs.start,
            .attrs_end = attrs.end,
            .tmpl_start = tmpl.start,
            .tmpl_end = tmpl.end,
            .name_token = name,
            .type = ty,
            .init = init,
        });
        return p.addNode(.var_decl, kw, extra, 0);
    }

    /// `const`, `let` or `override`: name, optional type, then `= init` (optional only for `override`).
    fn parseValueDecl(p: *Parser, comptime t: ast.Tag, comptime use: []const u8, attrs: Range) Error!Index {
        const kw = p.next();
        const name = try p.expectIdent(use);
        var ty: Index = ast.none;
        if (p.eatIf(.colon) != null) ty = try p.parseTypeSpecifier(use);
        var init: Index = ast.none;
        if (t != .override_decl or p.tag() == .eq) {
            _ = try p.expect(.eq, use);
            init = (try p.parseExpression()) orelse return p.failStatic(p.pos, "missing initializer for " ++ use);
        }
        const extra = try p.addExtra(ast.ValueDecl{
            .attrs_start = attrs.start,
            .attrs_end = attrs.end,
            .name_token = name,
            .type = ty,
            .init = init,
        });
        return p.addNode(t, kw, extra, 0);
    }

    // ---- attributes ----

    fn parseAttrs(p: *Parser) Error!Range {
        const top = p.scratch.items.len;
        while (p.tag() == .at) try p.push(try p.parseAttr());
        return p.commit(top);
    }

    const ArgKind = enum { none, one, workgroup, names, interpolate, any };

    fn attrKind(name: []const u8) ArgKind {
        const kinds = std.StaticStringMap(ArgKind).initComptime(.{
            .{ "compute", .none },
            .{ "fragment", .none },
            .{ "vertex", .none },
            .{ "invariant", .none },
            .{ "must_use", .none },
            .{ "const", .none },
            .{ "align", .one },
            .{ "binding", .one },
            .{ "blend_src", .one },
            .{ "group", .one },
            .{ "id", .one },
            .{ "location", .one },
            .{ "size", .one },
            .{ "subgroup_size", .one },
            .{ "workgroup_size", .workgroup },
            .{ "builtin", .names },
            .{ "interpolate", .interpolate },
        });
        return kinds.get(name) orelse .any;
    }

    fn parseAttr(p: *Parser) Error!Index {
        _ = p.next(); // '@'
        switch (p.tag()) {
            .ident, .kw_const => {},
            .kw_diagnostic => {
                const kw = p.next();
                const c = try p.parseDiagnosticControl();
                return p.addNode(.attr_diagnostic, kw, c.severity, c.rule);
            },
            .non_ascii_ident => return p.failStatic(p.pos, unsupported_ident),
            else => return p.failStatic(p.pos, "expected attribute name after '@'"),
        }
        const name_tok = p.next();
        const name = p.tokText(name_tok);
        const kind = attrKind(name);
        if (kind == .none) return p.addNode(.attr, name_tok, 0, 0);
        if (p.tag() != .l_paren) {
            if (kind == .any) return p.addNode(.attr, name_tok, 0, 0);
            return p.failFmt(p.pos, "expected '(' for {s} attribute", .{name});
        }
        _ = p.next();
        const top = p.scratch.items.len;
        const max: usize = switch (kind) {
            .one, .names => 1,
            .interpolate => 2,
            .workgroup => 3,
            .any, .none => std.math.maxInt(usize),
        };
        const named = kind == .names or kind == .interpolate;
        while (p.scratch.items.len - top < max and p.tag() != .r_paren) {
            if (named) {
                if (p.tag() != .ident) return p.failFmt(p.pos, "expected identifier for {s} attribute", .{name});
                try p.push(try p.parseIdentNoTemplate());
            } else {
                const e = (try p.parseExpression()) orelse return p.failFmt(p.pos, "expected expression for {s} attribute", .{name});
                try p.push(e);
            }
            if (p.eatIf(.comma) == null) break;
        }
        if (p.scratch.items.len == top and kind != .any) return p.failFmt(p.pos, "expected {s} for {s} attribute", .{ if (named) "identifier" else "expression", name });
        const args = try p.commit(top);
        if (p.tag() != .r_paren) return p.failFmt(p.pos, "expected ')' for {s} attribute", .{name});
        _ = p.next();
        return p.addNode(.attr_args, name_tok, args.start, args.end);
    }

    // ---- types and expressions ----

    fn parseTypeSpecifier(p: *Parser, comptime use: []const u8) Error!Index {
        switch (p.tag()) {
            .ident => return p.parseIdentWithTemplate(),
            .non_ascii_ident => return p.failStatic(p.pos, unsupported_ident),
            else => return p.failStatic(p.pos, "invalid type for " ++ use),
        }
    }

    fn parseIdentNoTemplate(p: *Parser) Error!Index {
        return p.addNode(.ident, p.next(), 0, 0);
    }

    fn parseIdentWithTemplate(p: *Parser) Error!Index {
        const t = p.next();
        var r: Range = .{ .start = 0, .end = 0 };
        if (p.tag() == .template_args_start) r = try p.parseTemplateArgs();
        return p.addNode(.ident, t, r.start, r.end);
    }

    /// At `template_args_start`: `< expr {, expr} [,] >`.
    fn parseTemplateArgs(p: *Parser) Error!Range {
        _ = p.next();
        const top = p.scratch.items.len;
        while (true) {
            const e = (try p.parseExpression()) orelse return p.failStatic(p.pos, "expected expression for template argument list");
            try p.push(e);
            if (p.eatIf(.comma) == null or p.tag() == .template_args_end) break;
        }
        _ = try p.expect(.template_args_end, "template argument list");
        return p.commit(top);
    }

    fn parseExpression(p: *Parser) Error!?Index {
        const first = (try p.parseUnary()) orelse return null;
        switch (p.tag()) {
            .amp, .caret, .pipe => |op| {
                var lhs = first;
                while (p.tag() == op) {
                    const t = p.next();
                    lhs = try p.addNode(.binary, t, lhs, try p.parseOperand(t));
                }
                return lhs;
            },
            else => {},
        }
        var lhs = try p.parseRelational(first);
        switch (p.tag()) {
            .amp_amp, .pipe_pipe => |op| while (p.tag() == op) {
                const t = p.next();
                const rhs = try p.parseRelational(try p.parseOperand(t));
                lhs = try p.addNode(.binary, t, lhs, rhs);
            },
            else => {},
        }
        return lhs;
    }

    /// The unary expression after operator token `op`, or the error for a missing right-hand side.
    fn parseOperand(p: *Parser, op: u32) Error!Index {
        return (try p.parseUnary()) orelse p.failFmt(p.pos, "unable to parse right side of {s} expression", .{p.tokText(op)});
    }

    fn parseRelational(p: *Parser, first: Index) Error!Index {
        const lhs = try p.parseShift(first);
        switch (p.tag()) {
            .lt, .lt_eq, .gt, .gt_eq, .eq_eq, .bang_eq => {
                const t = p.next();
                const rhs = try p.parseShift(try p.parseOperand(t));
                return p.addNode(.binary, t, lhs, rhs);
            },
            else => return lhs,
        }
    }

    fn parseShift(p: *Parser, first: Index) Error!Index {
        switch (p.tag()) {
            .lt_lt, .gt_gt => {
                const t = p.next();
                return p.addNode(.binary, t, first, try p.parseOperand(t));
            },
            else => {},
        }
        var lhs = try p.parseMultiplicative(first);
        while (p.tag() == .plus or p.tag() == .minus) {
            const t = p.next();
            const rhs = try p.parseMultiplicative(try p.parseOperand(t));
            lhs = try p.addNode(.binary, t, lhs, rhs);
        }
        return lhs;
    }

    fn parseMultiplicative(p: *Parser, first: Index) Error!Index {
        var lhs = first;
        while (p.tag() == .star or p.tag() == .slash or p.tag() == .percent) {
            const t = p.next();
            lhs = try p.addNode(.binary, t, lhs, try p.parseOperand(t));
        }
        return lhs;
    }

    fn parseUnary(p: *Parser) Error!?Index {
        p.depth += 1;
        defer p.depth -= 1;
        if (p.depth > max_depth) return p.failStatic(p.pos, "maximum parser recursion depth reached");
        switch (p.tag()) {
            .bang, .amp, .star, .minus, .tilde => {
                const t = p.next();
                return try p.addNode(.unary, t, try p.parseOperand(t), 0);
            },
            else => return p.parsePostfix(),
        }
    }

    fn parsePostfix(p: *Parser) Error!?Index {
        var node: Index = switch (p.tag()) {
            .ident => try p.parseIdentOrCall(),
            .non_ascii_ident => return p.failStatic(p.pos, unsupported_ident),
            .int_literal => try p.addNode(.int_literal, p.next(), 0, 0),
            .float_literal => try p.addNode(.float_literal, p.next(), 0, 0),
            .kw_true, .kw_false => try p.addNode(.bool_literal, p.next(), 0, 0),
            .l_paren => blk: {
                const open = p.next();
                const inner = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse expression inside ()");
                _ = try p.expect(.r_paren, "expression");
                break :blk try p.addNode(.paren, open, inner, 0);
            },
            else => return null,
        };
        while (true) {
            switch (p.tag()) {
                .period => {
                    _ = p.next();
                    const name = try p.expectIdent("member accessor");
                    node = try p.addNode(.member, name, node, 0);
                },
                .l_bracket => {
                    const open = p.next();
                    const idx = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse expression inside []");
                    if (p.tag() != .r_bracket) return p.failStatic(p.pos, "expected ']' for array accessor");
                    _ = p.next();
                    node = try p.addNode(.index, open, node, idx);
                },
                else => return node,
            }
        }
    }

    fn parseIdentOrCall(p: *Parser) Error!Index {
        const callee = try p.parseIdentWithTemplate();
        if (p.tag() != .l_paren) return callee;
        const open = p.next();
        const top = p.scratch.items.len;
        while (p.tag() != .r_paren) {
            const e = (try p.parseExpression()) orelse break;
            try p.push(e);
            if (p.eatIf(.comma) == null) break;
        }
        const args = try p.commitAt(top);
        _ = try p.expect(.r_paren, "function call");
        return p.addNode(.call, open, callee, args);
    }

    // ---- statements ----

    /// A `{ ... }` with its attributes parsed here. `use` names the construct in `expected '{'`/`'}'` errors.
    fn parseCompound(p: *Parser, comptime use: []const u8) Error!Index {
        return p.parseBlockAfter(try p.parseAttrs(), use);
    }

    fn parseBlockAfter(p: *Parser, attrs: Range, comptime use: []const u8) Error!Index {
        const open = try p.expect(.l_brace, use);
        const stmts = try p.parseStatements(use);
        const extra = try p.addExtra(ast.Block{ .attrs_start = attrs.start, .attrs_end = attrs.end, .stmts_start = stmts.start, .stmts_end = stmts.end });
        return p.addNode(.block, open, extra, 0);
    }

    /// Statements up to and including the closing `}`.
    fn parseStatements(p: *Parser, comptime use: []const u8) Error!Range {
        const top = p.scratch.items.len;
        while (try p.parseStatement()) |s| try p.push(s);
        _ = try p.expect(.r_brace, use);
        return p.commit(top);
    }

    fn isSimpleStart(t: Tag) bool {
        return switch (t) {
            .underscore, .ident, .non_ascii_ident, .l_paren, .star, .amp => true,
            else => false,
        };
    }

    /// One statement, or null when the next token cannot start one.
    fn parseStatement(p: *Parser) Error!?Index {
        p.depth += 1;
        defer p.depth -= 1;
        if (p.depth > max_depth) return p.failStatic(p.pos, "maximum parser recursion depth reached");
        switch (p.tag()) {
            .semicolon => return try p.addNode(.empty, p.next(), 0, 0),
            .at => {
                const attrs = try p.parseAttrs();
                return try p.parseCompoundStatement(attrs);
            },
            .kw_if, .kw_for, .kw_while, .kw_loop, .kw_switch, .l_brace => return try p.parseCompoundStatement(.{ .start = 0, .end = 0 }),
            .kw_return => {
                const kw = p.next();
                var value: Index = ast.none;
                if (p.tag() != .semicolon) value = (try p.parseExpression()) orelse ast.none;
                _ = try p.expect(.semicolon, "return statement");
                return try p.addNode(.return_stmt, kw, value, 0);
            },
            .kw_break => return try p.parseKeywordStatement(.break_stmt, "break statement"),
            .kw_continue => return try p.parseKeywordStatement(.continue_stmt, "continue statement"),
            .kw_discard => return try p.parseKeywordStatement(.discard_stmt, "discard statement"),
            .kw_const_assert => return try p.parseConstAssert(),
            .kw_var, .kw_let, .kw_const => {
                const n = try p.parseLocalDecl();
                _ = try p.expect(.semicolon, "variable declaration");
                return n;
            },
            else => |t| {
                if (!isSimpleStart(t)) return null;
                const n = try p.parseSimple();
                if (p.tag() != .semicolon) {
                    return p.failStatic(p.pos, if (p.nodes.items(.tag)[n] == .call_stmt) "expected ';' for function call" else "expected ';' for assignment statement");
                }
                _ = p.next();
                return n;
            },
        }
    }

    fn parseKeywordStatement(p: *Parser, comptime t: ast.Tag, comptime use: []const u8) Error!Index {
        const kw = p.next();
        _ = try p.expect(.semicolon, use);
        return p.addNode(t, kw, 0, 0);
    }

    fn parseLocalDecl(p: *Parser) Error!Index {
        const none_attrs: Range = .{ .start = 0, .end = 0 };
        return switch (p.tag()) {
            .kw_var => p.parseVar(none_attrs),
            .kw_let => p.parseValueDecl(.let_decl, "'let' declaration", none_attrs),
            else => p.parseValueDecl(.const_decl, "'const' declaration", none_attrs),
        };
    }

    fn parseCompoundStatement(p: *Parser, attrs: Range) Error!Index {
        switch (p.tag()) {
            .l_brace => return p.parseBlockAfter(attrs, "block statement"),
            .kw_if => return p.parseIf(attrs),
            .kw_for => return p.parseFor(attrs),
            .kw_while => {
                const kw = p.next();
                const cond = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse condition expression");
                const body = try p.parseCompound("block statement");
                return p.addNode(.while_stmt, kw, try p.addExtra(ast.While{ .attrs_start = attrs.start, .attrs_end = attrs.end, .cond = cond, .body = body }), 0);
            },
            .kw_loop => return p.parseLoop(attrs),
            .kw_switch => return p.parseSwitch(attrs),
            else => return p.failStatic(p.pos, "expected 'if', 'for', 'while', 'loop', 'switch' or '{' after attributes"),
        }
    }

    fn parseIf(p: *Parser, attrs: Range) Error!Index {
        const kw = p.next();
        const cond = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse condition expression");
        const then = try p.parseCompound("block statement");
        var otherwise: Index = ast.none;
        if (p.eatIf(.kw_else) != null) {
            otherwise = if (p.tag() == .kw_if) try p.parseIf(.{ .start = 0, .end = 0 }) else try p.parseCompound("block statement");
        }
        const extra = try p.addExtra(ast.If{ .attrs_start = attrs.start, .attrs_end = attrs.end, .cond = cond, .then = then, .otherwise = otherwise });
        return p.addNode(.if_stmt, kw, extra, 0);
    }

    fn parseFor(p: *Parser, attrs: Range) Error!Index {
        const kw = p.next();
        _ = try p.expect(.l_paren, "for loop");
        var init: Index = ast.none;
        if (p.tag() != .semicolon) {
            init = switch (p.tag()) {
                .kw_var, .kw_let, .kw_const => try p.parseLocalDecl(),
                else => |t| if (isSimpleStart(t)) try p.parseSimple() else return p.failStatic(p.pos, "expected ';' for initializer in for loop"),
            };
        }
        _ = try p.expect(.semicolon, "initializer in for loop");
        var cond: Index = ast.none;
        if (p.tag() != .semicolon and p.tag() != .r_paren) {
            cond = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse condition expression");
        }
        _ = try p.expect(.semicolon, "condition in for loop");
        var update: Index = ast.none;
        if (p.tag() != .r_paren) {
            if (!isSimpleStart(p.tag())) return p.failStatic(p.pos, "expected ')' for for loop");
            update = try p.parseSimple();
        }
        _ = try p.expect(.r_paren, "for loop");
        const body = try p.parseCompound("block statement");
        const extra = try p.addExtra(ast.For{ .attrs_start = attrs.start, .attrs_end = attrs.end, .init = init, .cond = cond, .update = update, .body = body });
        return p.addNode(.for_stmt, kw, extra, 0);
    }

    fn parseLoop(p: *Parser, attrs: Range) Error!Index {
        const kw = p.next();
        const body_attrs = try p.parseAttrs();
        _ = try p.expect(.l_brace, "loop");
        const top = p.scratch.items.len;
        while (try p.parseStatement()) |s| try p.push(s);
        const stmts = try p.commit(top);
        var continuing: Index = ast.none;
        if (p.tag() == .kw_continuing) continuing = try p.parseContinuing();
        _ = try p.expect(.r_brace, "loop");
        const extra = try p.addExtra(ast.Loop{
            .attrs_start = attrs.start,
            .attrs_end = attrs.end,
            .body_attrs_start = body_attrs.start,
            .body_attrs_end = body_attrs.end,
            .stmts_start = stmts.start,
            .stmts_end = stmts.end,
            .continuing = continuing,
        });
        return p.addNode(.loop_stmt, kw, extra, 0);
    }

    fn parseContinuing(p: *Parser) Error!Index {
        const kw = p.next();
        const attrs = try p.parseAttrs();
        _ = try p.expect(.l_brace, "continuing block");
        const top = p.scratch.items.len;
        while (!(p.tag() == .kw_break and p.peekTag(1) == .kw_if)) {
            try p.push((try p.parseStatement()) orelse break);
        }
        const stmts = try p.commit(top);
        var break_if: Index = ast.none;
        if (p.tag() == .kw_break and p.peekTag(1) == .kw_if) {
            _ = p.next();
            _ = p.next();
            break_if = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse condition expression");
            _ = try p.expect(.semicolon, "break-if statement");
        }
        _ = try p.expect(.r_brace, "continuing block");
        const extra = try p.addExtra(ast.Continuing{ .attrs_start = attrs.start, .attrs_end = attrs.end, .stmts_start = stmts.start, .stmts_end = stmts.end, .break_if = break_if });
        return p.addNode(.continuing, kw, extra, 0);
    }

    fn parseSwitch(p: *Parser, attrs: Range) Error!Index {
        const kw = p.next();
        const selector = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse selector expression");
        const body_attrs = try p.parseAttrs();
        _ = try p.expect(.l_brace, "switch statement");
        const top = p.scratch.items.len;
        while (true) {
            switch (p.tag()) {
                .kw_case => try p.push(try p.parseCase()),
                .kw_default => {
                    const d = p.next();
                    _ = p.eatIf(.colon);
                    try p.push(try p.addNode(.default_clause, d, 0, try p.parseCompound("block statement")));
                },
                else => break,
            }
        }
        const clauses = try p.commit(top);
        _ = try p.expect(.r_brace, "switch statement");
        const extra = try p.addExtra(ast.Switch{
            .attrs_start = attrs.start,
            .attrs_end = attrs.end,
            .selector = selector,
            .body_attrs_start = body_attrs.start,
            .body_attrs_end = body_attrs.end,
            .clauses_start = clauses.start,
            .clauses_end = clauses.end,
        });
        return p.addNode(.switch_stmt, kw, extra, 0);
    }

    fn parseCase(p: *Parser) Error!Index {
        const kw = p.next();
        const top = p.scratch.items.len;
        while (true) {
            if (p.tag() == .kw_default) {
                try p.push(try p.addNode(.default_selector, p.next(), 0, 0));
            } else {
                const e = (try p.parseExpression()) orelse return p.failStatic(p.pos, "expected case selector");
                try p.push(e);
            }
            if (p.eatIf(.comma) == null or p.tag() == .colon or p.tag() == .l_brace or p.tag() == .at) break;
        }
        const selectors = try p.commitAt(top);
        _ = p.eatIf(.colon);
        return p.addNode(.case_clause, kw, selectors, try p.parseCompound("block statement"));
    }

    /// An assignment, increment, decrement, phony assignment or call statement, without its `;`.
    fn parseSimple(p: *Parser) Error!Index {
        if (p.tag() == .underscore) {
            const u = p.next();
            _ = try p.expect(.eq, "assignment statement");
            const rhs = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse right side of assignment");
            return p.addNode(.phony_assign, u, rhs, 0);
        }
        const lhs = (try p.parseUnary()).?;
        switch (p.tag()) {
            .eq, .plus_eq, .minus_eq, .star_eq, .slash_eq, .percent_eq, .amp_eq, .pipe_eq, .caret_eq, .lt_lt_eq, .gt_gt_eq => {
                if (!p.validLhs(lhs)) return p.failStatic(p.pos, "invalid left side of assignment");
                const t = p.next();
                const rhs = (try p.parseExpression()) orelse return p.failStatic(p.pos, "unable to parse right side of assignment");
                return p.addNode(.assign, t, lhs, rhs);
            },
            .plus_plus, .minus_minus => |op| {
                if (!p.validLhs(lhs)) return p.failStatic(p.pos, "invalid left side of assignment");
                return p.addNode(if (op == .plus_plus) .increment else .decrement, p.next(), lhs, 0);
            },
            else => {
                if (p.nodes.items(.tag)[lhs] == .call) return p.addNode(.call_stmt, p.nodes.items(.main_token)[lhs], lhs, 0);
                return p.failStatic(p.pos, "expected '=' for assignment");
            },
        }
    }

    /// The spec's `lhs_expression` shape: a name or call, member and index accesses, parentheses, `&` and `*`.
    fn validLhs(p: *Parser, i: Index) bool {
        const d = p.nodes.items(.data)[i];
        return switch (p.nodes.items(.tag)[i]) {
            .ident => d.lhs == d.rhs,
            .call => true,
            .member, .index, .paren => p.validLhs(d.lhs),
            .unary => (p.toks[p.nodes.items(.main_token)[i]].tag == .amp or p.toks[p.nodes.items(.main_token)[i]].tag == .star) and p.validLhs(d.lhs),
            else => false,
        };
    }
};
