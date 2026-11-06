//! `Ast.render` (canonical WGSL text) and `Ast.dump` (a structural S-expression), see `ast.zig`.
//! Both walk the tree by tag; neither looks at the source layout, so they are the same for any two sources that parse
//! to the same tree.
const std = @import("std");
const ast = @import("ast.zig");

const Ast = ast.Ast;
const Index = ast.Index;
const Writer = std.Io.Writer;
const Error = Writer.Error;

/// Writes canonical WGSL for `a`: four-space indentation, one top-level item per line, optional punctuation dropped.
pub fn render(a: Ast, w: *Writer) Error!void {
    var r: Renderer = .{ .a = a, .w = w };
    try r.node(0);
}

const Renderer = struct {
    a: Ast,
    w: *Writer,
    level: u32 = 0,

    fn indent(r: *Renderer) Error!void {
        for (0..r.level) |_| try r.w.writeAll("    ");
    }

    fn tok(r: *Renderer, t: u32) Error!void {
        try r.w.writeAll(r.a.tokenText(t));
    }

    fn attrs(r: *Renderer, start: u32, end: u32) Error!void {
        for (r.a.list(start, end)) |n| {
            try r.node(n);
            try r.w.writeByte(' ');
        }
    }

    fn exprList(r: *Renderer, start: u32, end: u32) Error!void {
        for (r.a.list(start, end), 0..) |n, k| {
            if (k > 0) try r.w.writeAll(", ");
            try r.node(n);
        }
    }

    fn diagnosticControl(r: *Renderer, severity: u32, rule_at: u32) Error!void {
        const rule = r.a.list(rule_at, rule_at + 2);
        try r.w.writeByte('(');
        try r.tok(severity);
        try r.w.writeAll(", ");
        try r.tok(rule[0]);
        if (rule[1] != ast.no_token) {
            try r.w.writeByte('.');
            try r.tok(rule[1]);
        }
        try r.w.writeByte(')');
    }

    /// Whether a node of this kind, as a top-level item or a statement, ends with a `;`.
    fn needsSemi(t: ast.Tag) bool {
        return switch (t) {
            .enable_directive, .requires_directive, .diagnostic_directive, .alias_decl, .var_decl, .const_decl, .let_decl, .override_decl, .const_assert, .return_stmt, .break_stmt, .continue_stmt, .discard_stmt, .assign, .increment, .decrement, .phony_assign, .call_stmt => true,
            else => false,
        };
    }

    /// An item or statement with its closing `;` where it has one.
    fn terminated(r: *Renderer, n: Index) Error!void {
        try r.node(n);
        if (needsSemi(r.a.tag(n))) try r.w.writeByte(';');
    }

    fn stmtLine(r: *Renderer, n: Index) Error!void {
        try r.indent();
        try r.terminated(n);
        try r.w.writeByte('\n');
    }

    fn stmtsInBraces(r: *Renderer, start: u32, end: u32) Error!void {
        try r.w.writeAll("{\n");
        r.level += 1;
        for (r.a.list(start, end)) |s| try r.stmtLine(s);
        r.level -= 1;
        try r.indent();
        try r.w.writeByte('}');
    }

    fn typeAndInit(r: *Renderer, ty: Index, init: Index) Error!void {
        if (ty != ast.none) {
            try r.w.writeAll(": ");
            try r.node(ty);
        }
        if (init != ast.none) {
            try r.w.writeAll(" = ");
            try r.node(init);
        }
    }

    /// Writes any node, without a closing `;` or a newline (the caller supplies them, see `terminated`).
    fn node(r: *Renderer, n: Index) Error!void {
        const a = r.a;
        const d = a.data(n);
        switch (a.tag(n)) {
            .root => for (a.list(d.lhs, d.rhs)) |item| {
                try r.terminated(item);
                try r.w.writeByte('\n');
            },
            .enable_directive, .requires_directive => {
                try r.tok(a.mainToken(n));
                for (a.list(d.lhs, d.rhs), 0..) |t, k| {
                    try r.w.writeAll(if (k == 0) " " else ", ");
                    try r.tok(t);
                }
            },
            .diagnostic_directive => {
                try r.w.writeAll("diagnostic");
                try r.diagnosticControl(d.lhs, d.rhs);
            },
            .fn_decl => {
                const f = a.extraData(ast.FnDecl, d.lhs);
                try r.attrs(f.attrs_start, f.attrs_end);
                try r.w.writeAll("fn ");
                try r.tok(f.name_token);
                try r.w.writeByte('(');
                try r.exprList(f.params_start, f.params_end);
                try r.w.writeByte(')');
                if (f.ret_type != ast.none) {
                    try r.w.writeAll(" -> ");
                    try r.attrs(f.ret_attrs_start, f.ret_attrs_end);
                    try r.node(f.ret_type);
                }
                try r.w.writeByte(' ');
                try r.node(f.body);
            },
            .fn_param, .struct_member => {
                const at = a.extraData(ast.Range, d.rhs);
                try r.attrs(at.start, at.end);
                try r.tok(a.mainToken(n));
                try r.w.writeAll(": ");
                try r.node(d.lhs);
            },
            .struct_decl => {
                try r.w.writeAll("struct ");
                try r.tok(d.lhs);
                try r.w.writeAll(" {\n");
                r.level += 1;
                for (a.rangeAt(d.rhs)) |m| {
                    try r.indent();
                    try r.node(m);
                    try r.w.writeAll(",\n");
                }
                r.level -= 1;
                try r.w.writeByte('}');
            },
            .alias_decl => {
                try r.w.writeAll("alias ");
                try r.tok(d.lhs);
                try r.w.writeAll(" = ");
                try r.node(d.rhs);
            },
            .var_decl => {
                const v = a.extraData(ast.VarDecl, d.lhs);
                try r.attrs(v.attrs_start, v.attrs_end);
                try r.w.writeAll("var");
                if (v.tmpl_end != v.tmpl_start) {
                    try r.w.writeByte('<');
                    try r.exprList(v.tmpl_start, v.tmpl_end);
                    try r.w.writeByte('>');
                }
                try r.w.writeByte(' ');
                try r.tok(v.name_token);
                try r.typeAndInit(v.type, v.init);
            },
            .const_decl, .let_decl, .override_decl => {
                const v = a.extraData(ast.ValueDecl, d.lhs);
                try r.attrs(v.attrs_start, v.attrs_end);
                try r.tok(a.mainToken(n));
                try r.w.writeByte(' ');
                try r.tok(v.name_token);
                try r.typeAndInit(v.type, v.init);
            },
            .const_assert => {
                try r.w.writeAll("const_assert ");
                try r.node(d.lhs);
            },
            .empty => try r.w.writeByte(';'),

            .attr, .attr_args, .attr_diagnostic => {
                try r.w.writeByte('@');
                try r.tok(a.mainToken(n));
                switch (a.tag(n)) {
                    .attr_args => {
                        try r.w.writeByte('(');
                        try r.exprList(d.lhs, d.rhs);
                        try r.w.writeByte(')');
                    },
                    .attr_diagnostic => try r.diagnosticControl(d.lhs, d.rhs),
                    else => {},
                }
            },

            .ident => {
                try r.tok(a.mainToken(n));
                if (d.rhs != d.lhs) {
                    try r.w.writeByte('<');
                    try r.exprList(d.lhs, d.rhs);
                    try r.w.writeByte('>');
                }
            },
            .call => {
                try r.node(d.lhs);
                const args = a.extraData(ast.Range, d.rhs);
                try r.w.writeByte('(');
                try r.exprList(args.start, args.end);
                try r.w.writeByte(')');
            },
            .int_literal, .float_literal, .bool_literal => try r.tok(a.mainToken(n)),
            .paren => {
                try r.w.writeByte('(');
                try r.node(d.lhs);
                try r.w.writeByte(')');
            },
            .unary => {
                try r.tok(a.mainToken(n));
                // `- -x` and `& &x` must not fuse into `--` and `&&`.
                const op = a.tokenTag(a.mainToken(n));
                if (a.tag(d.lhs) == .unary and a.tokenTag(a.mainToken(d.lhs)) == op and (op == .minus or op == .amp)) try r.w.writeByte(' ');
                try r.node(d.lhs);
            },
            .binary, .assign => {
                try r.node(d.lhs);
                try r.w.writeByte(' ');
                try r.tok(a.mainToken(n));
                try r.w.writeByte(' ');
                try r.node(d.rhs);
            },
            .member => {
                try r.node(d.lhs);
                try r.w.writeByte('.');
                try r.tok(a.mainToken(n));
            },
            .index => {
                try r.node(d.lhs);
                try r.w.writeByte('[');
                try r.node(d.rhs);
                try r.w.writeByte(']');
            },

            .block => {
                const b = a.extraData(ast.Block, d.lhs);
                try r.attrs(b.attrs_start, b.attrs_end);
                try r.stmtsInBraces(b.stmts_start, b.stmts_end);
            },
            .return_stmt => {
                try r.w.writeAll("return");
                if (d.lhs != ast.none) {
                    try r.w.writeByte(' ');
                    try r.node(d.lhs);
                }
            },
            .break_stmt => try r.w.writeAll("break"),
            .continue_stmt => try r.w.writeAll("continue"),
            .discard_stmt => try r.w.writeAll("discard"),
            .increment, .decrement => {
                try r.node(d.lhs);
                try r.w.writeAll(if (a.tag(n) == .increment) "++" else "--");
            },
            .phony_assign => {
                try r.w.writeAll("_ = ");
                try r.node(d.lhs);
            },
            .call_stmt => try r.node(d.lhs),
            .if_stmt => {
                const x = a.extraData(ast.If, d.lhs);
                try r.attrs(x.attrs_start, x.attrs_end);
                try r.w.writeAll("if ");
                try r.node(x.cond);
                try r.w.writeByte(' ');
                try r.node(x.then);
                if (x.otherwise != ast.none) {
                    try r.w.writeAll(" else ");
                    try r.node(x.otherwise);
                }
            },
            .for_stmt => {
                const f = a.extraData(ast.For, d.lhs);
                try r.attrs(f.attrs_start, f.attrs_end);
                try r.w.writeAll("for (");
                if (f.init != ast.none) try r.node(f.init);
                try r.w.writeByte(';');
                if (f.cond != ast.none) {
                    try r.w.writeByte(' ');
                    try r.node(f.cond);
                }
                try r.w.writeByte(';');
                if (f.update != ast.none) {
                    try r.w.writeByte(' ');
                    try r.node(f.update);
                }
                try r.w.writeAll(") ");
                try r.node(f.body);
            },
            .while_stmt => {
                const x = a.extraData(ast.While, d.lhs);
                try r.attrs(x.attrs_start, x.attrs_end);
                try r.w.writeAll("while ");
                try r.node(x.cond);
                try r.w.writeByte(' ');
                try r.node(x.body);
            },
            .loop_stmt => {
                const x = a.extraData(ast.Loop, d.lhs);
                try r.attrs(x.attrs_start, x.attrs_end);
                try r.w.writeAll("loop ");
                try r.attrs(x.body_attrs_start, x.body_attrs_end);
                try r.w.writeAll("{\n");
                r.level += 1;
                for (a.list(x.stmts_start, x.stmts_end)) |s| try r.stmtLine(s);
                if (x.continuing != ast.none) {
                    try r.indent();
                    try r.node(x.continuing);
                    try r.w.writeByte('\n');
                }
                r.level -= 1;
                try r.indent();
                try r.w.writeByte('}');
            },
            .continuing => {
                const c = a.extraData(ast.Continuing, d.lhs);
                try r.w.writeAll("continuing ");
                try r.attrs(c.attrs_start, c.attrs_end);
                try r.w.writeAll("{\n");
                r.level += 1;
                for (a.list(c.stmts_start, c.stmts_end)) |s| try r.stmtLine(s);
                if (c.break_if != ast.none) {
                    try r.indent();
                    try r.w.writeAll("break if ");
                    try r.node(c.break_if);
                    try r.w.writeAll(";\n");
                }
                r.level -= 1;
                try r.indent();
                try r.w.writeByte('}');
            },
            .switch_stmt => {
                const x = a.extraData(ast.Switch, d.lhs);
                try r.attrs(x.attrs_start, x.attrs_end);
                try r.w.writeAll("switch ");
                try r.node(x.selector);
                try r.w.writeByte(' ');
                try r.attrs(x.body_attrs_start, x.body_attrs_end);
                try r.w.writeAll("{\n");
                r.level += 1;
                for (a.list(x.clauses_start, x.clauses_end)) |c| {
                    try r.indent();
                    try r.node(c);
                    try r.w.writeByte('\n');
                }
                r.level -= 1;
                try r.indent();
                try r.w.writeByte('}');
            },
            .case_clause => {
                const sel = a.extraData(ast.Range, d.lhs);
                try r.w.writeAll("case ");
                try r.exprList(sel.start, sel.end);
                try r.w.writeAll(": ");
                try r.node(d.rhs);
            },
            .default_clause => {
                try r.w.writeAll("default: ");
                try r.node(d.rhs);
            },
            .default_selector => try r.w.writeAll("default"),
        }
    }
};

/// Writes the tree as an S-expression: `(tag `main token` operands...)`, `_` for an absent node, `[...]` for a list.
pub fn dump(a: Ast, w: *Writer) Error!void {
    var d: Dumper = .{ .a = a, .w = w };
    try d.node(0);
    try w.writeByte('\n');
}

const Dumper = struct {
    a: Ast,
    w: *Writer,

    fn tok(d: *Dumper, t: u32) Error!void {
        if (t == ast.no_token) return d.w.writeAll(" -");
        try d.w.print(" `{s}`", .{d.a.tokenText(t)});
    }

    fn toks(d: *Dumper, start: u32, end: u32) Error!void {
        try d.w.writeAll(" [");
        for (d.a.list(start, end)) |t| try d.tok(t);
        try d.w.writeAll(" ]");
    }

    fn nodes(d: *Dumper, start: u32, end: u32) Error!void {
        try d.w.writeAll(" [");
        for (d.a.list(start, end)) |n| {
            try d.w.writeByte(' ');
            try d.node(n);
        }
        try d.w.writeAll(" ]");
    }

    fn child(d: *Dumper, n: Index) Error!void {
        if (n == ast.none) return d.w.writeAll(" _");
        try d.w.writeByte(' ');
        try d.node(n);
    }

    fn rule(d: *Dumper, at: u32) Error!void {
        const r = d.a.list(at, at + 2);
        try d.tok(r[0]);
        try d.tok(r[1]);
    }

    fn node(d: *Dumper, n: Index) Error!void {
        const a = d.a;
        const x = a.data(n);
        const t = a.tag(n);
        try d.w.print("({s}", .{@tagName(t)});
        switch (t) {
            .root => try d.nodes(x.lhs, x.rhs),
            .enable_directive, .requires_directive => try d.toks(x.lhs, x.rhs),
            .diagnostic_directive, .attr_diagnostic => {
                try d.tok(x.lhs);
                try d.rule(x.rhs);
            },
            .fn_decl => {
                const f = a.extraData(ast.FnDecl, x.lhs);
                try d.nodes(f.attrs_start, f.attrs_end);
                try d.tok(f.name_token);
                try d.nodes(f.params_start, f.params_end);
                try d.nodes(f.ret_attrs_start, f.ret_attrs_end);
                try d.child(f.ret_type);
                try d.child(f.body);
            },
            .fn_param, .struct_member => {
                try d.tok(a.mainToken(n));
                const at = a.extraData(ast.Range, x.rhs);
                try d.nodes(at.start, at.end);
                try d.child(x.lhs);
            },
            .var_decl => {
                const v = a.extraData(ast.VarDecl, x.lhs);
                try d.nodes(v.attrs_start, v.attrs_end);
                try d.nodes(v.tmpl_start, v.tmpl_end);
                try d.tok(v.name_token);
                try d.child(v.type);
                try d.child(v.init);
            },
            .const_decl, .let_decl, .override_decl => {
                const v = a.extraData(ast.ValueDecl, x.lhs);
                try d.nodes(v.attrs_start, v.attrs_end);
                try d.tok(v.name_token);
                try d.child(v.type);
                try d.child(v.init);
            },
            .alias_decl => {
                try d.tok(x.lhs);
                try d.child(x.rhs);
            },
            .struct_decl => {
                try d.tok(x.lhs);
                const r = a.extraData(ast.Range, x.rhs);
                try d.nodes(r.start, r.end);
            },
            .const_assert, .return_stmt, .paren, .phony_assign, .call_stmt, .increment, .decrement => {
                try d.tok(a.mainToken(n));
                try d.child(x.lhs);
            },
            .empty, .break_stmt, .continue_stmt, .discard_stmt, .default_selector, .attr => try d.tok(a.mainToken(n)),
            .attr_args, .ident => {
                try d.tok(a.mainToken(n));
                try d.nodes(x.lhs, x.rhs);
            },
            .call => {
                try d.child(x.lhs);
                const r = a.extraData(ast.Range, x.rhs);
                try d.nodes(r.start, r.end);
            },
            .int_literal, .float_literal, .bool_literal => try d.tok(a.mainToken(n)),
            .unary, .member => {
                try d.tok(a.mainToken(n));
                try d.child(x.lhs);
            },
            .binary, .assign, .index => {
                try d.tok(a.mainToken(n));
                try d.child(x.lhs);
                try d.child(x.rhs);
            },
            .block => {
                const b = a.extraData(ast.Block, x.lhs);
                try d.nodes(b.attrs_start, b.attrs_end);
                try d.nodes(b.stmts_start, b.stmts_end);
            },
            .if_stmt => {
                const f = a.extraData(ast.If, x.lhs);
                try d.nodes(f.attrs_start, f.attrs_end);
                try d.child(f.cond);
                try d.child(f.then);
                try d.child(f.otherwise);
            },
            .for_stmt => {
                const f = a.extraData(ast.For, x.lhs);
                try d.nodes(f.attrs_start, f.attrs_end);
                try d.child(f.init);
                try d.child(f.cond);
                try d.child(f.update);
                try d.child(f.body);
            },
            .while_stmt => {
                const f = a.extraData(ast.While, x.lhs);
                try d.nodes(f.attrs_start, f.attrs_end);
                try d.child(f.cond);
                try d.child(f.body);
            },
            .loop_stmt => {
                const f = a.extraData(ast.Loop, x.lhs);
                try d.nodes(f.attrs_start, f.attrs_end);
                try d.nodes(f.body_attrs_start, f.body_attrs_end);
                try d.nodes(f.stmts_start, f.stmts_end);
                try d.child(f.continuing);
            },
            .continuing => {
                const f = a.extraData(ast.Continuing, x.lhs);
                try d.nodes(f.attrs_start, f.attrs_end);
                try d.nodes(f.stmts_start, f.stmts_end);
                try d.child(f.break_if);
            },
            .switch_stmt => {
                const f = a.extraData(ast.Switch, x.lhs);
                try d.nodes(f.attrs_start, f.attrs_end);
                try d.child(f.selector);
                try d.nodes(f.body_attrs_start, f.body_attrs_end);
                try d.nodes(f.clauses_start, f.clauses_end);
            },
            .case_clause => {
                const r = a.extraData(ast.Range, x.lhs);
                try d.nodes(r.start, r.end);
                try d.child(x.rhs);
            },
            .default_clause => try d.child(x.rhs),
        }
        try d.w.writeByte(')');
    }
};
