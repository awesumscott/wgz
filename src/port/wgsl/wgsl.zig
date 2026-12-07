//! WGSL front end (see docs/design/wgsl-front-end.md). Test root for every file of the front end.
const std = @import("std");

/// Source text, spans and line/column computation.
pub const source = @import("source.zig");
/// Diagnostics and their rendering.
pub const diag = @import("diag.zig");
/// Tokens.
pub const lexer = @import("lexer.zig");
/// Template list discovery.
pub const templates = @import("templates.zig");
/// Syntax tree.
pub const ast = @import("ast.zig");
/// Parser.
pub const parser = @import("parser.zig");
/// Name resolution.
pub const resolve = @import("resolve.zig");
/// Typing of expressions.
pub const check = @import("check.zig");
/// Overload resolution of operators, constructors and built-in functions.
pub const builtins = @import("builtins.zig");
/// Constant evaluation.
pub const consteval = @import("consteval.zig");
/// Types.
pub const types = @import("types.zig");
/// Address spaces, layout, attributes, entry points and resource bindings.
pub const interface = @import("interface.zig");
/// `enable` and `requires`: extensions, language features and the device features they need.
pub const directives = @import("directives.zig");
/// Uniformity analysis.
pub const uniformity = @import("uniformity.zig");
/// Constant values.
pub const value = @import("value.zig");
/// The IR the SPIR-V emitter walks.
pub const ir = @import("ir.zig");
/// Lowering from the typed tree to the IR.
pub const lower = @import("lower.zig");
/// Text dump of the IR.
pub const ir_print = @import("ir_print.zig");
/// Golden IR dumps and the extraction of wgz's own shaders.
pub const golden = @import("golden.zig");
/// A reference interpreter for the IR.
pub const ir_interp = @import("ir_interp.zig");
/// The IR's invariants, checked.
pub const ir_verify = @import("ir_verify.zig");
/// The IR pass that zero-initializes workgroup memory.
pub const workgroup_init = @import("workgroup_init.zig");
/// The SPIR-V emitter.
pub const spirv = @import("spirv/spirv.zig");
/// The DXIL emitter's bitstream, container and validator hash.
pub const dxil = @import("dxil/dxil.zig");
/// Conformance case headers and their check.
pub const case = @import("case.zig");
/// A source file: path and text.
pub const Source = source.Source;
/// One diagnostic.
pub const Diagnostic = diag.Diagnostic;

/// What `compile` produced. The diagnostics are allocated in an arena the result owns.
pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    /// Empty when the source is accepted. Each phase stops at its first error and later phases do not run, so there is at most one so far.
    diagnostics: []const Diagnostic,
    /// The lowered module: set exactly when the whole pipeline (`compile`, `Phase.lower`) ran and found no error. Lives in the arena.
    module: ?ir.Module = null,
    /// The device features the module's directives need; set once its directives have been read (an unknown name stops there).
    requires: directives.Needs = .empty,

    /// Frees the diagnostics.
    pub fn deinit(self: *Result) void {
        self.arena.deinit();
    }

    /// Writes every diagnostic as `diag.render` does. `src` is the source `compile` was given.
    pub fn render(self: Result, w: *std.Io.Writer, src: Source) std.Io.Writer.Error!void {
        try diag.renderAll(w, src, self.diagnostics);
    }
};

/// The front end's phases in pipeline order. A conformance case in `cases/<phase>/` is judged by the pipeline up to that phase.
pub const Phase = enum { parse, resolve, types, builtins, statements, interface, uniformity, lower };

/// Runs the front end over `src` up to and including `last` (parsing, name resolution, and typing, which `types` through `interface` share;
/// each later phase adds its checks there). Bad input never makes it return an error or panic. `src.text` must outlive the
/// result's use of spans into it.
pub fn compileThrough(gpa: std.mem.Allocator, src: Source, last: Phase) error{OutOfMemory}!Result {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const parsed = try parser.parse(a, src.text);
    var first: ?Diagnostic = parsed.diagnostic;
    var requires: directives.Needs = .empty;
    if (first == null) {
        const dirs = try directives.read(a, parsed.ast);
        first = dirs.diagnostic;
        requires = dirs.requires;
    }
    // Tint reads literals while parsing, so a literal that does not fit comes before any resolver error.
    var literals: ?check.Literals = null;
    if (first == null and @backingInt(last) >= @backingInt(Phase.types)) {
        literals = try check.scanLiterals(a, parsed.ast);
        first = literals.?.diagnostic;
    }
    var resolution: ?resolve.Resolution = null;
    if (first == null and @backingInt(last) >= @backingInt(Phase.resolve)) {
        resolution = try resolve.resolve(a, parsed.ast);
        first = resolution.?.diagnostic;
    }
    var checked_out: ?check.Checked = null;
    if (first == null and @backingInt(last) >= @backingInt(Phase.types)) {
        var checked = try check.check(a, parsed.ast, resolution.?, literals.?);
        first = checked.diagnostic;
        if (first == null and @backingInt(last) >= @backingInt(Phase.uniformity)) {
            first = try uniformity.analyze(a, parsed.ast, resolution.?, &checked);
        }
        checked_out = checked;
    }
    var outcome: lower.Outcome = .{};
    if (first == null and last == .lower) outcome = try lower.lower(a, parsed.ast, resolution.?, checked_out.?);
    if (outcome.diagnostic) |d| first = d;
    const diagnostics: []const Diagnostic = if (first) |d| try a.dupe(Diagnostic, &.{d}) else &.{};
    const module = outcome.module;
    return .{ .arena = arena, .diagnostics = diagnostics, .module = module, .requires = requires };
}

/// Runs the whole front end over `src`; `Result.module` is set when it is accepted. Bad input never makes it return an error or panic. `src.text` must outlive the
/// result's use of spans into it.
pub fn compile(gpa: std.mem.Allocator, src: Source) error{OutOfMemory}!Result {
    return compileThrough(gpa, src, .lower);
}

test "compile accepts a module and reports the first parse error with its rendering" {
    var ok = try compile(std.testing.allocator, .{ .path = "a.wgsl", .text = "fn f() {}" });
    defer ok.deinit();
    try std.testing.expectEqual(@as(usize, 0), ok.diagnostics.len);

    const src: Source = .{ .path = "a.wgsl", .text = "fn f() { let x = 1 +; }" };
    var bad = try compile(std.testing.allocator, src);
    defer bad.deinit();
    try std.testing.expectEqual(@as(usize, 1), bad.diagnostics.len);
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try bad.render(&w, src);
    try std.testing.expectEqualStrings("a.wgsl:1:21: error: unable to parse right side of + expression\nfn f() { let x = 1 +; }\n                    ^\n", w.buffered());
}

test "the device features a module's directives need reach the result, the IR and the reflection" {
    const text = "enable wgz_shader_int64;\nrequires immediate_address_space, pointer_composite_access;\n@compute @workgroup_size(1) fn main() {}";
    var result = try compile(std.testing.allocator, .{ .path = "a.wgsl", .text = text });
    defer result.deinit();
    try std.testing.expectEqual(@as(usize, 0), result.diagnostics.len);
    var want: directives.Needs = .empty;
    want.insert(.shader_int64);
    want.insert(.immediates);
    try std.testing.expect(result.requires.eql(want));
    try std.testing.expect(result.module.?.requires.eql(want));
    try std.testing.expect((try spirv.reflect.reflect(result.arena.allocator(), &result.module.?)).requires.eql(want));

    var bad = try compile(std.testing.allocator, .{ .path = "a.wgsl", .text = "enable f16, nope;\nfn f() {}" });
    defer bad.deinit();
    try std.testing.expectEqualStrings("expected extension", bad.diagnostics[0].message);
    try std.testing.expect(bad.module == null);
}

test "compile frees what it allocated when an allocation fails" {
    var fail_at: usize = 0;
    while (true) : (fail_at += 1) {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_at });
        var result = compile(failing.allocator(), .{ .path = "a.wgsl", .text = "fn f() { let x = 1 +; }" }) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            continue;
        };
        result.deinit();
        break;
    }
    try std.testing.expect(fail_at > 0);
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("parser_tests.zig");
    _ = @import("corpus_tests.zig");
    _ = @import("nocrash_tests.zig");
    _ = @import("case_tests.zig");
    _ = @import("interface_tests.zig");
    _ = @import("golden_tests.zig");
    _ = @import("ir_tests.zig");
    _ = @import("ir_interp_tests.zig");
    _ = @import("uniformity_tests.zig");
}
