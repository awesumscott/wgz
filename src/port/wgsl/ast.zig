//! The WGSL syntax tree, stored like `std.zig.Ast`: a `MultiArrayList` of nodes `{ tag, main_token, data: { lhs, rhs } }`
//! plus one `extra` array of `u32`, with nodes referred to by `u32` index. Index 0 is the root and is never a child, so a
//! child field of 0 means "absent" (`none`). Tokens are those of the template-discovered stream (`templates.discover`),
//! so a token index addresses an entry of `Ast.tokens`, not of the lexer's output.
//!
//! Every list (attributes, parameters, statements, arguments, ...) is a contiguous run of `extra`. A `Range` stored in
//! `extra` is the two words `start, end` of such a run; "inline" lists keep `start, end` in the node's `lhs, rhs`.
//! Nodes with more fields keep a struct of `u32` in `extra` and point `lhs` at it; see the per-tag comments on `Tag`.
//!
//! Optional punctuation is not in the tree (trailing commas, the colon after `case`, a `;` that ends a declaration),
//! parentheses are (`paren`), so `render` of a tree reparses to an identical tree.
const std = @import("std");
const lexer = @import("lexer.zig");
const source = @import("source.zig");
const render_impl = @import("ast_render.zig");

/// A node index. `none` (0, the root) stands for "no node" in child positions.
pub const Index = u32;
/// The absent child.
pub const none: Index = 0;
/// An absent token index.
pub const no_token: u32 = std.math.maxInt(u32);

/// What a node is. Operands are given as `lhs`/`rhs` unless said otherwise; "X range" is a run of `extra`.
/// `main_token` is the token that names the node (the keyword, operator or name).
pub const Tag = enum(u8) {
    /// Node 0. `lhs..rhs` is the range of top-level nodes (directives, then declarations) in source order.
    root,
    /// `enable a, b;`. `lhs..rhs` is a range of name tokens. `main_token` is the keyword.
    enable_directive,
    /// `requires a, b;`. As `enable_directive`.
    requires_directive,
    /// `diagnostic(severity, rule);`. `lhs` is the severity token, `rhs` an `extra` index of `{ rule_first, rule_second }` tokens (`no_token` when the rule is a single name).
    diagnostic_directive,
    /// A function. `lhs` is an `extra` index of `FnDecl`.
    fn_decl,
    /// A function parameter. `main_token` is the name, `lhs` the type, `rhs` an `extra` index of the attribute `Range`.
    fn_param,
    /// `var` at module or function scope. `lhs` is an `extra` index of `VarDecl`.
    var_decl,
    /// `const`. `lhs` is an `extra` index of `ValueDecl`.
    const_decl,
    /// `let`. As `const_decl`.
    let_decl,
    /// `override`. As `const_decl`; `init` may be `none`.
    override_decl,
    /// `alias name = type;`. `lhs` is the name token, `rhs` the type.
    alias_decl,
    /// `struct`. `lhs` is the name token, `rhs` an `extra` index of the `Range` of `struct_member`.
    struct_decl,
    /// A struct member. `main_token` is the name, `lhs` the type, `rhs` an `extra` index of the attribute `Range`.
    struct_member,
    /// `const_assert expr;` at module scope or in a function. `lhs` is the condition.
    const_assert,
    /// A lone `;`, at module scope or in a function.
    empty,

    /// `@name` without parentheses. `main_token` is the name.
    attr,
    /// `@name(args)`. `lhs..rhs` is the range of argument nodes (expressions; bare names for `builtin` and `interpolate`).
    attr_args,
    /// `@diagnostic(severity, rule)`. Fields as `diagnostic_directive`.
    attr_diagnostic,

    /// A name, with the template arguments it carries (a type, a value, a function). `lhs..rhs` is the range of template argument expressions (equal when there is no list).
    ident,
    /// `callee(args)`. `main_token` is `(`, `lhs` the callee (an `ident`), `rhs` an `extra` index of the argument `Range`.
    call,
    /// An integer literal; the token holds the text.
    int_literal,
    /// A float literal.
    float_literal,
    /// `true` or `false` (the token tells which).
    bool_literal,
    /// `( lhs )`. `main_token` is `(`.
    paren,
    /// A prefix operator on `lhs`: `- ! ~ & *`. `main_token` is the operator.
    unary,
    /// `lhs op rhs`. `main_token` is the operator.
    binary,
    /// `lhs.name`. `main_token` is the name (members and swizzles alike).
    member,
    /// `lhs[rhs]`. `main_token` is `[`.
    index,

    /// A compound statement. `lhs` is an `extra` index of `Block`.
    block,
    /// `return lhs;` (`lhs` may be `none`).
    return_stmt,
    /// `if`. `lhs` is an `extra` index of `If`.
    if_stmt,
    /// `for`. `lhs` is an `extra` index of `For`.
    for_stmt,
    /// `while`. `lhs` is an `extra` index of `While`.
    while_stmt,
    /// `loop`. `lhs` is an `extra` index of `Loop`.
    loop_stmt,
    /// The `continuing` block of a `loop`. `lhs` is an `extra` index of `Continuing`.
    continuing,
    /// `switch`. `lhs` is an `extra` index of `Switch`.
    switch_stmt,
    /// `case selectors: block`. `lhs` is an `extra` index of the selector `Range` (expressions or `default_selector`), `rhs` the block.
    case_clause,
    /// `default: block`. `rhs` is the block.
    default_clause,
    /// `default` as a case selector.
    default_selector,
    /// `break;`.
    break_stmt,
    /// `continue;`.
    continue_stmt,
    /// `discard;`.
    discard_stmt,
    /// `lhs op rhs;` where `main_token` is `=` or a compound operator.
    assign,
    /// `lhs++;`.
    increment,
    /// `lhs--;`.
    decrement,
    /// `_ = lhs;`.
    phony_assign,
    /// A function call used as a statement. `lhs` is the `call`.
    call_stmt,
};

/// A node: what it is, its naming token, and up to two operands (see `Tag`).
pub const Node = struct {
    tag: Tag,
    main_token: u32,
    data: Data,
};

/// The operands of a node.
pub const Data = struct { lhs: u32, rhs: u32 };

/// A run of `extra` as `start, end` (end exclusive).
pub const Range = struct { start: u32, end: u32 };

/// Extra data of `fn_decl`. `ret_type` is `none` for a function without a result.
pub const FnDecl = struct {
    attrs_start: u32,
    attrs_end: u32,
    name_token: u32,
    params_start: u32,
    params_end: u32,
    ret_attrs_start: u32,
    ret_attrs_end: u32,
    ret_type: Index,
    body: Index,
};

/// Extra data of `var_decl`. The template list is the address space and access mode; `type` and `init` may be `none`.
pub const VarDecl = struct {
    attrs_start: u32,
    attrs_end: u32,
    tmpl_start: u32,
    tmpl_end: u32,
    name_token: u32,
    type: Index,
    init: Index,
};

/// Extra data of `const_decl`, `let_decl` and `override_decl`.
pub const ValueDecl = struct {
    attrs_start: u32,
    attrs_end: u32,
    name_token: u32,
    type: Index,
    init: Index,
};

/// Extra data of `block`.
pub const Block = struct { attrs_start: u32, attrs_end: u32, stmts_start: u32, stmts_end: u32 };

/// Extra data of `if_stmt`. `otherwise` is `none`, a `block`, or an `if_stmt` (`else if`).
pub const If = struct { attrs_start: u32, attrs_end: u32, cond: Index, then: Index, otherwise: Index };

/// Extra data of `for_stmt`. `init`, `cond` and `update` may each be `none`.
pub const For = struct { attrs_start: u32, attrs_end: u32, init: Index, cond: Index, update: Index, body: Index };

/// Extra data of `while_stmt`.
pub const While = struct { attrs_start: u32, attrs_end: u32, cond: Index, body: Index };

/// Extra data of `loop_stmt`. The attributes are those before `loop` and those before its `{`; `continuing` may be `none`.
pub const Loop = struct { attrs_start: u32, attrs_end: u32, body_attrs_start: u32, body_attrs_end: u32, stmts_start: u32, stmts_end: u32, continuing: Index };

/// Extra data of `continuing`. `break_if` is the condition of a trailing `break if`, or `none`.
pub const Continuing = struct { attrs_start: u32, attrs_end: u32, stmts_start: u32, stmts_end: u32, break_if: Index };

/// Extra data of `switch_stmt`. The attributes are those before `switch` and those before its `{`.
pub const Switch = struct { attrs_start: u32, attrs_end: u32, selector: Index, body_attrs_start: u32, body_attrs_end: u32, clauses_start: u32, clauses_end: u32 };

/// A parsed WGSL file. Everything it points at lives in the allocator that built it; `text` is borrowed.
pub const Ast = struct {
    text: []const u8,
    /// The template-discovered token stream; node token fields index it.
    tokens: []const lexer.Token,
    nodes: std.MultiArrayList(Node).Slice,
    extra: []const u32,

    /// The tag of node `i`.
    pub fn tag(self: Ast, i: Index) Tag {
        return self.nodes.items(.tag)[i];
    }

    /// The main token index of node `i`.
    pub fn mainToken(self: Ast, i: Index) u32 {
        return self.nodes.items(.main_token)[i];
    }

    /// The operands of node `i`.
    pub fn data(self: Ast, i: Index) Data {
        return self.nodes.items(.data)[i];
    }

    /// The text of token `t`.
    pub fn tokenText(self: Ast, t: u32) []const u8 {
        return self.tokens[t].text(self.text);
    }

    /// The tag of token `t`.
    pub fn tokenTag(self: Ast, t: u32) lexer.Tag {
        return self.tokens[t].tag;
    }

    /// The source span of node `i`'s main token.
    pub fn mainSpan(self: Ast, i: Index) source.Span {
        return self.tokens[self.mainToken(i)].span();
    }

    /// Reads the struct `T` (all `u32` fields) stored at `extra[at..]`.
    pub fn extraData(self: Ast, comptime T: type, at: u32) T {
        var result: T = undefined;
        inline for (@typeInfo(T).@"struct".field_names, 0..) |name, k| @field(result, name) = self.extra[at + k];
        return result;
    }

    /// The words `extra[start..end]`.
    pub fn list(self: Ast, start: u32, end: u32) []const u32 {
        return self.extra[start..end];
    }

    /// The words of the `Range` stored at `extra[at..]`.
    pub fn rangeAt(self: Ast, at: u32) []const u32 {
        const r = self.extraData(Range, at);
        return self.extra[r.start..r.end];
    }

    /// The leftmost token of the expression or type `node`.
    pub fn startToken(self: Ast, node: Index) u32 {
        var n = node;
        while (true) switch (self.tag(n)) {
            .binary, .index, .member, .call => n = self.data(n).lhs,
            else => return self.mainToken(n),
        };
    }

    /// The token that closes the bracket opened at `open`.
    pub fn closer(self: Ast, open: u32, open_tag: lexer.Tag, close_tag: lexer.Tag) u32 {
        var depth: u32 = 0;
        var t = open;
        while (true) : (t += 1) { // the parser only builds brackets that close
            const tok = self.tokenTag(t);
            if (tok == open_tag) depth += 1;
            if (tok == close_tag) {
                depth -= 1;
                if (depth == 0) return t;
            }
        }
    }

    /// The rightmost token of the expression or type `node`.
    pub fn endToken(self: Ast, node: Index) u32 {
        var n = node;
        while (true) {
            const d = self.data(n);
            switch (self.tag(n)) {
                .unary => n = d.lhs,
                .binary => n = d.rhs,
                .paren, .call => return self.closer(self.mainToken(n), .l_paren, .r_paren),
                .index => return self.closer(self.mainToken(n), .l_bracket, .r_bracket),
                .ident => {
                    const t = self.mainToken(n);
                    if (d.lhs == d.rhs) return t;
                    return self.closer(t + 1, .template_args_start, .template_args_end);
                },
                else => return self.mainToken(n),
            }
        }
    }

    /// The source of `node`. A parenthesized expression is its inner expression (as in Tint), but an operator expression
    /// that starts with one starts at its parenthesis.
    pub fn nodeSpan(self: Ast, node: Index) source.Span {
        var n = node;
        while (self.tag(n) == .paren) n = self.data(n).lhs;
        const first = self.tokens[self.startToken(n)];
        const last = self.tokens[self.endToken(n)];
        return .{ .start = first.start, .len = last.start + last.len - first.start };
    }

    /// Writes canonical WGSL for the tree. Parsing the output gives an identical tree (see `dump`).
    pub fn render(self: Ast, w: *std.Io.Writer) std.Io.Writer.Error!void {
        return render_impl.render(self, w);
    }

    /// Writes the tree as an S-expression naming every node and token, for structural comparison.
    /// Unlike token indices, it does not change when `render` drops optional punctuation.
    pub fn dump(self: Ast, w: *std.Io.Writer) std.Io.Writer.Error!void {
        return render_impl.dump(self, w);
    }
};
