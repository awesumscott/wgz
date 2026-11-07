//! Parser tests: round trips over synthetic files that cover every grammar production, and tree shapes.
const std = @import("std");
const parser = @import("parser.zig");
const source = @import("source.zig");
const diag = @import("diag.zig");
const harness = @import("harness_tests.zig");

/// See `harness_tests.zig`.
pub const expectRoundTrip = harness.expectRoundTrip;

fn roundTrip(text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    _ = try expectRoundTrip(arena.allocator(), text);
}

fn expectDump(text: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try parser.parse(arena.allocator(), text);
    try std.testing.expect(r.diagnostic == null);
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try r.ast.dump(&out.writer);
    try std.testing.expectEqualStrings(want, out.written());
}

/// `text` holds one `¶` marking the offset the error must be reported at.
fn expectError(marked: []const u8, message: []const u8) !void {
    const mark = "¶";
    const at = std.mem.indexOf(u8, marked, mark).?;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = try std.mem.concat(arena.allocator(), u8, &.{ marked[0..at], marked[at + mark.len ..] });
    const r = try parser.parse(arena.allocator(), text);
    const d = r.diagnostic orelse {
        std.debug.print("no error for: {s}\n", .{text});
        return error.TestUnexpectedResult;
    };
    errdefer std.debug.print("in: {s}\nwanted offset {d}, got {d}: {s}\n", .{ text, at, d.span.start, d.message });
    try std.testing.expectEqualStrings(message, d.message);
    try std.testing.expectEqual(@as(u32, @intCast(at)), d.span.start);
}

test "smallest modules" {
    try roundTrip("");
    try roundTrip(";;");
    try roundTrip("fn f() {}");
}

test "an allocation failure at any point is returned, never a bad tree" {
    const texts = [_][]const u8{
        "@group(0) @binding(0) var<uniform> u: S; fn f(a: f32) -> f32 { for (var i = 0; i < 2; i++) { loop { break; continuing { break if true; } } } switch a { case 1, 2: {} default {} } return a; }",
        "fn f() { let x = 1 + ; }",
        "fn f() { let x = 1e; }",
    };
    for (texts) |text| {
        var fail_at: usize = 0;
        while (true) : (fail_at += 1) {
            var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer arena.deinit();
            var failing: std.testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = fail_at });
            _ = parser.parse(failing.allocator(), text) catch |e| {
                try std.testing.expectEqual(error.OutOfMemory, e);
                continue;
            };
            break;
        }
        try std.testing.expect(fail_at > 0);
    }
}

test "directives and module-scope declarations" {
    try roundTrip(
        \\diagnostic(off, derivative_uniformity);
        \\diagnostic(warning, chromium.unreachable_code,);
        \\enable f16, dual_source_blending,;
        \\enable f16;
        \\requires readonly_and_readwrite_storage_textures;
        \\requires a, b;
        \\alias Idx = u32;
        \\alias V = vec3<f32>;
        \\const PI = 3.14159;
        \\const N: u32 = 4u;
        \\override gain: f32 = 1.5;
        \\override scale: f32;
        \\override flag = true;
        \\override bare;
        \\@id(7) override tagged: i32 = 2i;
        \\const_assert N > 0u;
        \\const_assert(N < 100u);
        \\;
        \\struct S {
        \\    a: f32,
        \\    @align(16) @size(32) b: vec3<f32>,
        \\    @location(0) @interpolate(flat) c: u32,
        \\    @builtin(position) @invariant d: vec4f
        \\}
        \\struct T { x: array<f32, 4>, y: array<S, N>, z: ptr<function, f32>, }
        \\@group(0) @binding(0) var<uniform> u: S;
        \\@group(0) @binding(1) var<storage, read_write> buf: array<vec4<f32>>;
        \\@group(1) @binding(0) var tex: texture_2d<f32>;
        \\@group(1) @binding(1) var smp: sampler;
        \\@group(1) @binding(2) var out: texture_storage_2d<rgba8unorm, write>;
        \\var<private> counter: u32 = 0u;
        \\var<workgroup> tile: array<f32, 64>;
        \\var<private> p2: vec2f;
        \\var<private,> p3: f32;
        \\var untyped = 1;
        \\var plain: f32;
        \\
    );
}

test "functions and attributes" {
    try roundTrip(
        \\fn none() {}
        \\fn args(a: f32, b: vec3<f32>,) -> f32 { return a; }
        \\@must_use fn pure(@location(0) a: f32, @builtin(position) @invariant b: vec4f) -> f32 { return a; }
        \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) @invariant vec4f { return vec4f(); }
        \\@fragment fn fs(@location(0) @interpolate(perspective, centroid) uv: vec2f) -> @location(0) @blend_src(0) vec4f { return vec4f(); }
        \\@fragment fn fs2(@location(1) @interpolate(flat,) f: u32, @location(2,) @interpolate(linear) g: f32) {}
        \\@compute @workgroup_size(8, 8, 1) fn c1() {}
        \\@compute @workgroup_size(64,) fn c2() {}
        \\@compute @workgroup_size(1, 2) fn c3() {}
        \\@compute @workgroup_size(N * 2) fn c4() {}
        \\@diagnostic(off, derivative_uniformity) fn d1() {}
        \\@diagnostic(error, a.b) fn d2() {}
        \\@id(1) @size(a + b) @align(vec2f(0.0)) fn c5() {}
        \\@subgroup_size(8) fn sg() {}
        \\fn body_attrs() @diagnostic(off, x) { }
        \\fn ret_attrs() -> @location(0) f32 @diagnostic(off, x) { return 1.0; }
        \\@fragment fn depth() -> @builtin(frag_depth, greater) f32 { return 0.0; }
        \\@fragment fn depth2() -> @builtin(frag_depth, less) f32 { return 0.0; }
        \\
    );
}

test "statements" {
    try roundTrip(
        \\fn body(a: f32, v: vec3f, n: u32) -> f32 {
        \\    var x: f32 = 1.0;
        \\    var y = 2.0;
        \\    var z: i32;
        \\    var<function> w: u32 = 3u;
        \\    let l = x + y;
        \\    let m: f32 = l;
        \\    const c1 = 4;
        \\    const c2: u32 = 5u;
        \\    x = 1.0; x += 1.0; x -= 1.0; x *= 2.0; x /= 2.0;
        \\    z %= 3; z &= 1; z |= 2; z ^= 3; z <<= 1u; z >>= 1u;
        \\    v.x = 1.0; v[1] = 2.0; v.xy = vec2f(1.0);
        \\    *p = 1; (*p).x = 1; (v).y = 3.0; *(p) = 2; (*(p)).z = 1; f(1).x = 2; p.q[2].r = 1;
        \\    _ = x;
        \\    z++; z--; (z)++; v.x++; v[0]--;
        \\    foo(1, 2,);
        \\    bar();
        \\    let t = bar<f32>(1);
        \\    ;
        \\    { x = 1.0; }
        \\    @diagnostic(off, derivative_uniformity) { }
        \\    if (x > 0.0) { return 1.0; } else if x < 0.0 { return 2.0; } else { return 3.0; }
        \\    if x == 1.0 {}
        \\    @diagnostic(warning, foo) if x == 1.0 { } else @size(2) { }
        \\    if (a) @size(3) { }
        \\    for (var i = 0u; i < n; i++) { continue; }
        \\    for (;;) { break; }
        \\    for (var j = 0; j < 3; j = j + 1) {}
        \\    for (i = 0; ; foo()) {}
        \\    for (let k = 1; k < 2; k += 1) {}
        \\    for (const q = 1; ; ) {}
        \\    for (foo(); ; ) {}
        \\    @id(1) for (_ = 0; ; z--) {}
        \\    while x < 10.0 { x += 1.0; }
        \\    while (true) { break; }
        \\    @id(1) while true @size(4) { }
        \\    loop { x += 1.0; if x > 5.0 { break; } continuing { x -= 0.5; break if x < 0.0; } }
        \\    loop { continuing { } }
        \\    loop { continuing { break if true; } }
        \\    loop { }
        \\    @binding(1) loop @group(2) { continuing @align(3) { x++; } }
        \\    switch z { case 1, 2: { } case 3 { } case 4, default: { } default { } }
        \\    switch (z) @id(1) { default: {} case 5, { } case 6: @size(5) { } }
        \\    switch z { default: { break; } }
        \\    discard;
        \\    const_assert true;
        \\    return;
        \\}
        \\fn ret() -> i32 { return 1; }
        \\
    );
}

test "expressions" {
    try roundTrip(
        \\fn ex() {
        \\    let r1 = a + b * c - d / e % f;
        \\    let r2 = a << 2u;
        \\    let r3 = a >> 2u;
        \\    let r4 = a < b;
        \\    let r5 = a > b;
        \\    let r6 = a <= b;
        \\    let r7 = a >= b;
        \\    let r8 = a == b;
        \\    let r9 = a != b;
        \\    let b1 = a & b & c;
        \\    let b2 = a | b | c;
        \\    let b3 = a ^ b ^ c;
        \\    let l1 = a && b && c;
        \\    let l2 = a || b || c;
        \\    let l3 = a < b && c > d && e == f;
        \\    let l4 = a < b || c > d || e != f;
        \\    let m1 = a + b < c * d;
        \\    let m2 = a - b >= c % d;
        \\    let u1 = -a;
        \\    let u2 = !b;
        \\    let u3 = ~c;
        \\    let u4 = *p;
        \\    let u5 = &v;
        \\    let u6 = - -a;
        \\    let u7 = -(-a);
        \\    let u8 = !!b;
        \\    let u9 = ~~c;
        \\    let u10 = & &v;
        \\    let u11 = * *pp;
        \\    let u12 = -a.x;
        \\    let u13 = -f(x)[1];
        \\    let p1 = f(a)[1].x;
        \\    let p2 = v.xyz.zy;
        \\    let p3 = m[0][1];
        \\    let p4 = (a).b;
        \\    let p5 = (a + b).x;
        \\    let p6 = 1.0.x;
        \\    let t1 = vec3<f32>(1.0);
        \\    let t2 = array<vec2<f32>, 2>(vec2f(), vec2f());
        \\    let t3 = array<f32, 4>();
        \\    let t4 = a<b>(c);
        \\    let t5 = x < y || z > w;
        \\    let t6 = array<f32, N + 1>();
        \\    let t7 = array<array<f32, 2>, 2>();
        \\    let t8 = vec2<array<f32, 2>>();
        \\    let t9 = f(a<b, c>(d));
        \\    let t10 = array<f32, (a > b)>();
        \\    let t11 = array<f32, 1 << 2>();
        \\    let t12 = array<f32,>();
        \\    let t13 = ptr<function, vec3<f32>>();
        \\    let g1 = (a);
        \\    let g2 = ((a));
        \\    let g3 = (a + b) * (c - d);
        \\    let i1 = 0; let i2 = 0u; let i3 = 1i; let i4 = 123; let i5 = 0x1F; let i6 = 0xAu; let i7 = 0Xdeadi;
        \\    let f1 = 1.0; let f2 = 1.; let f3 = .5; let f4 = 1e3; let f5 = 1.5e-3f; let f6 = 2f; let f7 = 3h; let f8 = 0x1p3; let f9 = 0x1.8p1f; let f10 = 1h;
        \\    let bl = true; let bf = false;
        \\    let c1 = select(1, 2, a > b);
        \\}
        \\
    );
}

test "canonical rendering" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = try expectRoundTrip(arena.allocator(),
        \\@group(0)@binding(1) var<storage,read_write> g:array<u32>;
        \\struct S{a:f32,b:vec2<f32>,};;
        \\@compute @workgroup_size(8,) fn   main(@builtin(global_invocation_id) id:vec3u,) {
        \\ for(var i=0u;i<4u;i++){ g[i]=-(-g[i]); } if(id.x>1u){discard;}else if(id.y==2u){ return; }
        \\ switch(id.x){case 1,2,:{} default{}}
        \\ loop{continuing{break if true;}}
        \\}
    );
    try std.testing.expectEqualStrings(
        \\@group(0) @binding(1) var<storage, read_write> g: array<u32>;
        \\struct S {
        \\    a: f32,
        \\    b: vec2<f32>,
        \\}
        \\;
        \\;
        \\@compute @workgroup_size(8) fn main(@builtin(global_invocation_id) id: vec3u) {
        \\    for (var i = 0u; i < 4u; i++) {
        \\        g[i] = -(-g[i]);
        \\    }
        \\    if (id.x > 1u) {
        \\        discard;
        \\    } else if (id.y == 2u) {
        \\        return;
        \\    }
        \\    switch (id.x) {
        \\        case 1, 2: {
        \\        }
        \\        default: {
        \\        }
        \\    }
        \\    loop {
        \\        continuing {
        \\            break if true;
        \\        }
        \\    }
        \\}
        \\
    , out);
}

test "operator precedence and the shape of the tree" {
    try expectDump("const x = a + b * c;",
        \\(root [ (const_decl [ ] `x` _ (binary `+` (ident `a` [ ]) (binary `*` (ident `b` [ ]) (ident `c` [ ])))) ])
        \\
    );
    try expectDump("const x = a - b - c;",
        \\(root [ (const_decl [ ] `x` _ (binary `-` (binary `-` (ident `a` [ ]) (ident `b` [ ])) (ident `c` [ ]))) ])
        \\
    );
    try expectDump("const x = a + b < c * d;",
        \\(root [ (const_decl [ ] `x` _ (binary `<` (binary `+` (ident `a` [ ]) (ident `b` [ ])) (binary `*` (ident `c` [ ]) (ident `d` [ ])))) ])
        \\
    );
    try expectDump("const x = a < b && c < d;",
        \\(root [ (const_decl [ ] `x` _ (binary `&&` (binary `<` (ident `a` [ ]) (ident `b` [ ])) (binary `<` (ident `c` [ ]) (ident `d` [ ])))) ])
        \\
    );
    try expectDump("const x = -a.b[1];",
        \\(root [ (const_decl [ ] `x` _ (unary `-` (index `[` (member `b` (ident `a` [ ])) (int_literal `1`)))) ])
        \\
    );
    try expectDump("const x = a<b>(c);",
        \\(root [ (const_decl [ ] `x` _ (call (ident `a` [ (ident `b` [ ]) ]) [ (ident `c` [ ]) ])) ])
        \\
    );
    try expectDump("const x = a < b || c > d;",
        \\(root [ (const_decl [ ] `x` _ (binary `||` (binary `<` (ident `a` [ ]) (ident `b` [ ])) (binary `>` (ident `c` [ ]) (ident `d` [ ])))) ])
        \\
    );
}

test "template arguments split a closing >> and >=" {
    try expectDump("var<private> x: array<vec2<f32>>= y;",
        \\(root [ (var_decl [ ] [ (ident `private` [ ]) ] `x` (ident `array` [ (ident `vec2` [ (ident `f32` [ ]) ]) ]) (ident `y` [ ])) ])
        \\
    );
}

test "a later phase's constructs are in the tree, not errors" {
    // Out-of-scope constructs parse; resolve and check report them.
    try roundTrip("enable f16; override o: f16 = 1h; alias A = array<f16, 2>; fn f() { switch 1 { default {} } loop { break; } while true {} }");
}

// The parse errors themselves (each message and position, measured on Tint) are the cases in `cases/parse/`, run by
// `case_tests.zig`: one file per fault, checked against Tint by `zig build wgsl-oracle`.

test "the first error stops the parse" {
    try expectError("fn f() { let x = 1 + ¶; let y = ; }", "unable to parse right side of + expression");
}

test "non-ASCII identifiers are unsupported where a name or expression is read" {
    const msg = "'non-ASCII identifier' is not supported by the wgz WGSL front end";
    try expectError("const ¶é = 1;", msg);
    try expectError("fn f() { let x = ¶é; }", msg);
    try expectError("fn f() { ¶é = 1; }", msg);
    try expectError("fn f(a: ¶é) {}", msg);
    try expectError("fn f() { let x = a.¶é; }", msg);
    try expectError("@¶é fn f() {}", msg);
    try expectError("struct S { ¶é: f32 }", msg);
    try expectError("enable ¶é;", msg);
}

fn rep(comptime n: usize, comptime s: []const u8) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ s;
    return out;
}

test "nesting is limited, not recursed without bound" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const deep_expr = try std.mem.concat(gpa, u8, &.{ "const x = ", rep(200, "("), "1", rep(200, ")"), ";" });
    try std.testing.expectEqualStrings("maximum parser recursive depth reached", (try parser.parse(gpa, deep_expr)).diagnostic.?.message);
    const deep_stmt = try std.mem.concat(gpa, u8, &.{ "fn f() ", rep(200, "{"), rep(200, "}") });
    try std.testing.expectEqualStrings("maximum parser recursive depth reached", (try parser.parse(gpa, deep_stmt)).diagnostic.?.message);
    const ok = try std.mem.concat(gpa, u8, &.{ "const x = ", rep(100, "("), "1", rep(100, ")"), ";" });
    try std.testing.expect((try parser.parse(gpa, ok)).diagnostic == null);
}

test "lexical errors are reported when the parse reaches them" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    // The lexer's error, though the tokens before it are a truncated function.
    const lex_err = (try parser.parse(gpa, "fn f() { let x = 1e; }")).diagnostic.?;
    try std.testing.expectEqualStrings("incomplete exponent for floating point literal: 1e", lex_err.message);
    // A parse error before the lexical one wins.
    try expectError("fn f() { let x = 1 + ¶; let y = 1e; }", "unable to parse right side of + expression");
    // A lexically bad tail after a complete module is still an error.
    const tail = (try parser.parse(gpa, "fn f() {} #")).diagnostic.?;
    try std.testing.expectEqualStrings("invalid character found", tail.message);
}

test "a parse error renders like Tint" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn f() {\n    let x = 1\n}\n";
    const r = try parser.parse(arena.allocator(), text);
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try diag.render(&w, .{ .path = "a.wgsl", .text = text }, r.diagnostic.?);
    try std.testing.expectEqualStrings(
        \\a.wgsl:3:1: error: expected ';' for variable declaration
        \\}
        \\^
        \\
    , w.buffered());
}
