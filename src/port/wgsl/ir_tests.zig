//! Tests of the IR: the verifier on every accepted case (and on deliberately broken modules, one violation per rule), and
//! properties of lowering that the golden dumps do not state. The goldens themselves are in `golden_tests.zig`.
const std = @import("std");
const cases = @import("wgsl_cases");
const wgsl = @import("wgsl.zig");
const ir = wgsl.ir;
const verify = wgsl.ir_verify.verify;

const Allocator = std.mem.Allocator;

/// The text of the synthetic lowering case `name`.
fn lowerCase(name: []const u8) []const u8 {
    for (cases.all) |c| {
        if (std.mem.eql(u8, c.phase, "lower") and std.mem.eql(u8, c.name, name)) return c.text;
    }
    std.debug.panic("no lowering case {s}", .{name});
}

fn lowered(gpa: Allocator, text: []const u8) !wgsl.Result {
    var result = try wgsl.compile(gpa, .{ .path = "t.wgsl", .text = text });
    errdefer result.deinit();
    if (result.diagnostics.len != 0) {
        std.debug.print("unexpected diagnostic: {s}\n", .{result.diagnostics[0].message});
        return error.TestUnexpectedResult;
    }
    return result;
}

test "every accept case of every phase lowers to a module the verifier accepts" {
    var checked: usize = 0;
    for (cases.all) |c| {
        const h = try wgsl.case.parseHeader(c.text);
        if (h.expect != .accept) continue;
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        var result = try wgsl.compile(arena.allocator(), .{ .path = c.name, .text = c.text });
        if (result.module == null) {
            // A parse or name resolution case may use a construct the later phases do not support; nothing past those may.
            const early = std.mem.eql(u8, c.phase, "parse") or std.mem.eql(u8, c.phase, "resolve");
            if (!early) {
                std.debug.print("{s}/{s}: not accepted by the whole pipeline: {s}\n", .{ c.phase, c.name, result.diagnostics[0].message });
                return error.TestUnexpectedResult;
            }
            continue;
        }
        if (try verify(arena.allocator(), &result.module.?)) |v| {
            std.debug.print("{s}/{s}: {f}\n", .{ c.phase, c.name, v });
            return error.TestUnexpectedResult;
        }
        // So does the workgroup-zeroing pass's output.
        const zeroed = try wgsl.workgroup_init.zeroWorkgroup(arena.allocator(), result.module.?);
        if (try verify(arena.allocator(), &zeroed)) |v| {
            std.debug.print("{s}/{s} after zeroWorkgroup: {f}\n", .{ c.phase, c.name, v });
            return error.TestUnexpectedResult;
        }
        checked += 1;
    }
    try std.testing.expect(checked > 100);
}

test "the corpus lowers to modules the verifier accepts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (cases.corpus) |c| {
        var result = try lowered(arena.allocator(), c.text);
        try std.testing.expect((try verify(arena.allocator(), &result.module.?)) == null);
    }
}

test "a module exists exactly when there is no diagnostic" {
    var ok = try lowered(std.testing.allocator, "fn f() {}");
    defer ok.deinit();
    try std.testing.expect(ok.module != null);
    var bad = try wgsl.compile(std.testing.allocator, .{ .path = "t.wgsl", .text = "fn f() { let x: f32 = 1u; }" });
    defer bad.deinit();
    try std.testing.expect(bad.diagnostics.len == 1 and bad.module == null);
    // A phase before lowering stops there.
    var typed = try wgsl.compileThrough(std.testing.allocator, .{ .path = "t.wgsl", .text = "fn f() {}" }, .interface);
    defer typed.deinit();
    try std.testing.expect(typed.diagnostics.len == 0 and typed.module == null);
}

test "every instruction's span lies in the source" {
    for (cases.all) |c| {
        if (!std.mem.eql(u8, c.phase, "lower")) continue;
        var result = try lowered(std.testing.allocator, c.text);
        defer result.deinit();
        const m = result.module.?;
        for (m.globals) |g| try std.testing.expect(g.span.end() <= c.text.len);
        for (m.functions) |f| {
            try std.testing.expect(f.span.end() <= c.text.len);
            for (f.insts) |i| try std.testing.expect(i.span.end() <= c.text.len);
        }
    }
}

test "functions are in dependency order and entry points keep their source order" {
    var result = try lowered(std.testing.allocator,
        \\@vertex fn vs() -> @builtin(position) vec4f { return vec4f(g(1.0)); }
        \\fn g(x: f32) -> f32 { return h(x) + 1.0; }
        \\fn h(x: f32) -> f32 { return x; }
        \\@compute @workgroup_size(1) fn cs() { let a = h(2.0); }
    );
    defer result.deinit();
    const m = result.module.?;
    try std.testing.expectEqualStrings("h", m.functions[0].name);
    try std.testing.expectEqualStrings("g", m.functions[1].name);
    try std.testing.expectEqual(@as(usize, 2), m.entry_points.len);
    try std.testing.expectEqualStrings("vs", m.entry_points[0].name);
    try std.testing.expectEqualStrings("cs", m.entry_points[1].name);
    try std.testing.expectEqual(@as(ir.FuncId, 2), m.entry_points[0].function);
}

test "a deep chain of operators lowers without recursion" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena.allocator(), "fn f(x: f32, b: bool) -> bool { let a = x");
    for (0..3000) |_| try text.appendSlice(arena.allocator(), " + x");
    try text.appendSlice(arena.allocator(), "; return b");
    for (0..300) |_| try text.appendSlice(arena.allocator(), " && b");
    try text.appendSlice(arena.allocator(), " && a > 0.0; }");
    var result = try lowered(arena.allocator(), text.items);
    try std.testing.expect((try verify(arena.allocator(), &result.module.?)) == null);
}

test "an allocation failure in lowering is reported and nothing leaks" {
    for ([_][]const u8{ "struct_io_flatten", "textures", "constructors", "logical_and_or" }) |name| {
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const parsed = try wgsl.parser.parse(a, lowerCase(name));
        const lits = try wgsl.check.scanLiterals(a, parsed.ast);
        const res = try wgsl.resolve.resolve(a, parsed.ast);
        var fail_at: usize = 0;
        while (true) : (fail_at += 1) {
            // Lowering consumes the checker's tables (it grows their type pool), so each attempt checks afresh.
            const checked = try wgsl.check.check(a, parsed.ast, res, lits);
            var inner: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer inner.deinit();
            var failing: std.testing.FailingAllocator = .init(inner.allocator(), .{ .fail_index = fail_at });
            _ = lowerWith(failing.allocator(), parsed.ast, res, checked) catch |e| {
                try std.testing.expectEqual(error.OutOfMemory, e);
                continue;
            };
            break;
        }
        try std.testing.expect(fail_at > 10);
    }
}

fn lowerWith(gpa: Allocator, tree: wgsl.ast.Ast, res: wgsl.resolve.Resolution, checked: wgsl.check.Checked) !ir.Module {
    return (try wgsl.lower.lower(gpa, tree, res, checked)).module.?;
}

// ---- the verifier rejects what the emitter cannot take ----

const Op = std.meta.Tag(ir.Op);

/// The first instruction of `m` (any function) with operation `tag`.
fn find(m: *ir.Module, tag: Op) *ir.Inst {
    for (m.functions) |f| for (@constCast(f.insts)) |*i| if (i.op == tag) return i;
    std.debug.panic("no {s}", .{@tagName(tag)});
}

/// Lowers the case `name`, checks it verifies, applies `edit` to its first instruction of `tag` (and to the module), and expects
/// the verifier to report a violation containing `contains`.
fn broken(name: []const u8, tag: Op, contains: []const u8, comptime edit: fn (m: *ir.Module, i: *ir.Inst) void) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var result = try lowered(arena.allocator(), lowerCase(name));
    const m = &result.module.?;
    try std.testing.expect((try verify(arena.allocator(), m)) == null);
    edit(m, find(m, tag));
    const found = (try verify(arena.allocator(), m)) orelse {
        std.debug.print("{s}: expected a violation containing '{s}'\n", .{ name, contains });
        return error.TestUnexpectedResult;
    };
    if (std.mem.indexOf(u8, found.message, contains) == null) {
        std.debug.print("{s}: violation '{s}' lacks '{s}'\n", .{ name, found.message, contains });
        return error.TestUnexpectedResult;
    }
}

fn noop(_: *ir.Module, _: *ir.Inst) void {}

test "violations: types" {
    try broken("for_loop", .load, "abstract type", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.type = .abstract_float;
        }
    }.e);
    try broken("for_loop", .load, "reference type", struct {
        fn e(m: *ir.Module, i: *ir.Inst) void {
            i.type = m.types.ref(.function, .u32, .read_write) catch unreachable;
        }
    }.e);
    try broken("for_loop", .load, "not a type", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.type = .invalid;
        }
    }.e);
    try broken("transitive_resources", .load, "pointer type", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.globals)[0].type = m.types.ptr(.function, .u32, .read) catch unreachable;
        }
    }.e);
    try broken("zero_init", .store, "not constructible", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.functions[0].locals)[0].type = .sampler;
        }
    }.e);
    try broken("zero_init", .store, "abstract type", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.constants)[0].type = m.types.array(.abstract_int, 2) catch unreachable;
        }
    }.e);
}

test "violations: module" {
    try broken("transitive_resources", .call, "a binding exactly for resources", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.globals)[0].binding = null;
        }
    }.e);
    try broken("transitive_resources", .call, "bad initializer", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.globals)[0].init = 0;
        }
    }.e);
    try broken("transitive_resources", .call, "does not have the shape of its type", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.constants)[0].value = .{ .composite = &.{} };
        }
    }.e);
    try broken("transitive_resources", .call, "workgroup_size exactly for compute", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].workgroup_size = null;
        }
    }.e);
    try broken("transitive_resources", .call, "empty workgroup", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].workgroup_size = .{ 1, 0, 1 };
        }
    }.e);
    try broken("transitive_resources", .call, "resources are not exactly", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].resources = &.{ 0, 1, 2 };
        }
    }.e);
    try broken("transitive_resources", .call, "not a bound global", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].resources = &.{5};
        }
    }.e);
    try broken("transitive_resources", .call, "not in increasing order", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].resources = &.{ 1, 0, 2, 3 };
        }
    }.e);
    try broken("transitive_resources", .call, "no such function", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].function = 99;
        }
    }.e);
    try broken("transitive_resources", .call, "is called", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].function = 1;
            @constCast(m.entry_points)[0].stage = .vertex;
            @constCast(m.entry_points)[0].workgroup_size = null;
        }
    }.e);
    try broken("struct_io_flatten", .access_const, "io type differs", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(@constCast(m.entry_points)[0].inputs)[0].type = .f32;
        }
    }.e);
    try broken("struct_io_flatten", .access_const, "names a missing parameter", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(@constCast(m.entry_points)[0].inputs)[0].param = 9;
        }
    }.e);
    try broken("struct_io_flatten", .access_const, "names a missing member", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(@constCast(m.entry_points)[0].inputs)[0].member = 9;
        }
    }.e);
    try broken("transitive_resources", .call, "names a missing result", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const io: ir.Io = .{ .param = null, .member = null, .type = .f32, .kind = .{ .builtin = .frag_depth }, .invariant = false };
            @constCast(m.entry_points)[0].outputs = &.{io};
        }
    }.e);
}

test "violations: blocks" {
    try broken("for_loop", .store, "listed twice", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const body = @constCast(m.functions[0].body);
            body[body.len - 1] = body[0];
        }
    }.e);
    try broken("for_loop", .store, "id out of range", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const body = @constCast(m.functions[0].body);
            body[body.len - 1] = 9999;
        }
    }.e);
    try broken("for_loop", .store, "is in no block", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const f = &@constCast(m.functions)[0];
            f.body = f.body[0 .. f.body.len - 1];
        }
    }.e);
    try broken("for_loop", .store, "instructions after a terminator", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const body = @constCast(m.functions[0].body);
            std.mem.swap(ir.InstId, &body[body.len - 1], &body[body.len - 2]);
        }
    }.e);
    try broken("compound_and_increment", .param, "a function without a result ends with return", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const f = m.functions[0];
            @constCast(f.insts)[f.body[f.body.len - 1]].op = .{ .store = .{ .ptr = 2, .value = 1 } };
        }
    }.e);
    try broken("for_loop", .param, "param instructions", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op = .{ .param = 1 };
        }
    }.e);
    try broken("for_loop", .param, "one param per parameter", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const f = &@constCast(m.functions)[0];
            f.params = &.{ f.params[0], f.params[0] };
        }
    }.e);
    try broken("for_loop", .store, "a statement with a type", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.type = .u32;
        }
    }.e);
    try broken("for_loop", .load, "a value without a type", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.type = null;
        }
    }.e);
    try broken("for_loop", .load, "is not defined here", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op.load = 9999;
        }
    }.e);
    try broken("for_loop", .return_, "is not defined here", struct {
        // %8 was defined inside the loop body: not visible after it.
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op.return_ = 9;
        }
    }.e);
    try broken("for_loop", .return_, "break or continue outside a loop body", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op = .break_;
        }
    }.e);
    try broken("for_loop", .return_, "a value exactly for a function with a result", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op = .{ .return_ = null };
        }
    }.e);
    try broken("for_loop", .return_, "value type differs from the result", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op.return_ = 2; // a pointer
        }
    }.e);
}

test "violations: instructions" {
    const E = struct {
        fn constant(_: *ir.Module, i: *ir.Inst) void {
            i.op.constant = 99999;
        }
        fn globalPtr(_: *ir.Module, i: *ir.Inst) void {
            i.op.global_ptr = 99;
        }
        fn globalPtrType(_: *ir.Module, i: *ir.Inst) void {
            i.type = .bool;
        }
        fn localPtr(_: *ir.Module, i: *ir.Inst) void {
            i.op.local_ptr = 99;
        }
        fn load(_: *ir.Module, i: *ir.Inst) void {
            i.op.load = 0; // a parameter
        }
        fn accessSpill(_: *ir.Module, i: *ir.Inst) void {
            i.op.access.spill = !i.op.access.spill;
        }
        fn accessIndex(_: *ir.Module, i: *ir.Inst) void {
            i.op.access.index = i.op.access.base;
        }
        fn accessBase(_: *ir.Module, i: *ir.Inst) void {
            i.op.access.base = i.op.access.index;
        }
        fn accessResult(_: *ir.Module, i: *ir.Inst) void {
            i.type = .bool;
        }
        fn accessConstRange(_: *ir.Module, i: *ir.Inst) void {
            i.op.access_const.index = 9;
        }
        fn swizzleComp(_: *ir.Module, i: *ir.Inst) void {
            i.op.swizzle.comps[0] = 9;
        }
        fn swizzleCount(_: *ir.Module, i: *ir.Inst) void {
            i.op.swizzle.n = 1;
        }
        fn swizzleType(_: *ir.Module, i: *ir.Inst) void {
            i.type = .f32;
        }
        fn splat(_: *ir.Module, i: *ir.Inst) void {
            i.type = .f32;
        }
        fn composeShort(_: *ir.Module, i: *ir.Inst) void {
            i.op.compose = i.op.compose[0..1];
        }
        fn composeType(_: *ir.Module, i: *ir.Inst) void {
            i.type = .f32;
        }
        fn convert(_: *ir.Module, i: *ir.Inst) void {
            i.type = .i32;
        }
        fn convertResult(m: *ir.Module, i: *ir.Inst) void {
            i.type = m.types.ptr(.function, .i32, .read_write) catch unreachable;
        }
        fn unaryOp(_: *ir.Module, i: *ir.Inst) void {
            i.op.unary.op = .neg;
        }
        fn unaryType(_: *ir.Module, i: *ir.Inst) void {
            i.type = .i32;
        }
        fn binaryShift(_: *ir.Module, i: *ir.Inst) void {
            i.op.binary.op = .shl;
        }
        fn binaryCompare(_: *ir.Module, i: *ir.Inst) void {
            i.op.binary.op = .lt;
        }
        fn binaryBits(_: *ir.Module, i: *ir.Inst) void {
            i.op.binary.op = .bit_and;
        }
        fn binaryProduct(_: *ir.Module, i: *ir.Inst) void {
            i.type = .f32;
        }
        fn binaryAdd(_: *ir.Module, i: *ir.Inst) void {
            i.op.binary.op = .add;
            i.op.binary.rhs = 1;
        }
        fn selectCond(_: *ir.Module, i: *ir.Inst) void {
            i.op.select.cond = i.op.select.if_true;
        }
        fn selectValues(_: *ir.Module, i: *ir.Inst) void {
            i.op.select.if_true = i.op.select.cond;
        }
        fn builtinArity(_: *ir.Module, i: *ir.Inst) void {
            i.op.builtin.args = i.op.builtin.args[0..1];
        }
        fn builtinMixed(_: *ir.Module, i: *ir.Inst) void {
            @constCast(i.op.builtin.args)[1] = 1;
        }
        fn builtinResult(_: *ir.Module, i: *ir.Inst) void {
            i.type = .bool;
        }
        fn sampleTexture(_: *ir.Module, i: *ir.Inst) void {
            i.op.sample.texture = i.op.sample.coords;
        }
        fn sampleSampler(_: *ir.Module, i: *ir.Inst) void {
            i.op.sample.sampler = i.op.sample.texture;
        }
        fn sampleCoords(_: *ir.Module, i: *ir.Inst) void {
            i.op.sample.coords = i.op.sample.texture;
        }
        fn sampleLevel(_: *ir.Module, i: *ir.Inst) void {
            i.op.sample.level = .{ .lod = i.op.sample.coords };
        }
        fn sampleOffset(_: *ir.Module, i: *ir.Inst) void {
            i.op.sample.offset = 99999;
        }
        fn sampleResult(_: *ir.Module, i: *ir.Inst) void {
            i.type = .f32;
        }
        fn texelLevel(_: *ir.Module, i: *ir.Inst) void {
            i.op.load_texel.level = null;
        }
        fn texelLevelType(_: *ir.Module, i: *ir.Inst) void {
            i.op.load_texel.level = i.op.load_texel.coords;
        }
        fn texelTexture(_: *ir.Module, i: *ir.Inst) void {
            i.op.load_texel.texture = i.op.load_texel.coords;
        }
        fn texelCoords(_: *ir.Module, i: *ir.Inst) void {
            i.op.load_texel.coords = i.op.load_texel.texture;
        }
        fn texelResult(_: *ir.Module, i: *ir.Inst) void {
            i.type = .f32;
        }
        fn storeTexture(_: *ir.Module, i: *ir.Inst) void {
            i.op.store_texel.texture = i.op.store_texel.coords;
        }
        fn storeValue(_: *ir.Module, i: *ir.Inst) void {
            i.op.store_texel.value = i.op.store_texel.coords;
        }
        fn dimTexture(_: *ir.Module, i: *ir.Inst) void {
            i.op.dimensions.texture = 0;
        }
        fn dimLevel(_: *ir.Module, i: *ir.Inst) void {
            i.op.dimensions.level = i.op.dimensions.texture;
        }
        fn dimResult(_: *ir.Module, i: *ir.Inst) void {
            i.type = .f32;
        }
        fn callArgs(_: *ir.Module, i: *ir.Inst) void {
            i.op.call.args = &.{};
        }
        fn callOrder(_: *ir.Module, i: *ir.Inst) void {
            i.op.call.func = 99;
        }
        fn callArgType(_: *ir.Module, i: *ir.Inst) void {
            const one = struct {
                var args = [_]ir.InstId{0};
            };
            i.op.call.args = &one.args;
        }
        fn callResult(_: *ir.Module, i: *ir.Inst) void {
            i.type = null;
        }
        fn storeValueType(_: *ir.Module, i: *ir.Inst) void {
            i.op.store.value = i.op.store.ptr;
        }
        fn ifCond(_: *ir.Module, i: *ir.Inst) void {
            i.op.if_.cond = 0;
        }
    };
    try broken("for_loop", .constant, "constant: bad id or type", E.constant);
    try broken("transitive_resources", .global_ptr, "no such global", E.globalPtr);
    try broken("transitive_resources", .global_ptr, "not the global's pointer type", E.globalPtrType);
    try broken("for_loop", .local_ptr, "no such local", E.localPtr);
    try broken("for_loop", .local_ptr, "not the local's pointer type", E.globalPtrType);
    try broken("for_loop", .load, "operand is not a pointer to the result type", E.load);
    try broken("dynamic_value_index", .access, "spill must be set", E.accessSpill);
    try broken("dynamic_value_index", .access, "index is not i32 or u32", E.accessIndex);
    try broken("dynamic_value_index", .access, "the base is not a composite", E.accessBase);
    try broken("dynamic_value_index", .access, "wrong result type", E.accessResult);
    try broken("swizzle_store", .access_const, "index out of range", E.accessConstRange);
    try broken("struct_io_flatten", .access_const, "in-range constant member index", E.accessConstRange);
    try broken("swizzle_store", .swizzle, "component out of range", E.swizzleComp);
    try broken("swizzle_store", .swizzle, "two to four components", E.swizzleCount);
    try broken("swizzle_store", .swizzle, "wrong result type", E.swizzleType);
    try broken("vector_scalar_arithmetic", .splat, "needs a scalar and a vector of it", E.splat);
    try broken("constructors", .compose, "a vector needs", E.composeShort);
    try broken("constructors", .compose, "cannot build this type", E.composeType);
    try broken("abstract_operands", .convert, "a different component type", E.convert);
    try broken("abstract_operands", .convert, "result is not a scalar or vector", E.convertResult);
    try broken("for_loop", .unary, "operator does not apply", E.unaryOp);
    try broken("for_loop", .unary, "result type differs", E.unaryType);
    try broken("vector_scalar_arithmetic", .binary, "shift:", E.binaryShift);
    try broken("vector_scalar_arithmetic", .binary, "comparison:", E.binaryCompare);
    try broken("vector_scalar_arithmetic", .binary, "bitwise:", E.binaryBits);
    try broken("vector_scalar_arithmetic", .binary, "product:", E.binaryProduct);
    try broken("vector_scalar_arithmetic", .binary, "must have one type", E.binaryAdd);
    try broken("abstract_operands", .select, "the condition is a bool of the values' shape", E.selectCond);
    try broken("abstract_operands", .select, "values and result must have one type", E.selectValues);
    try broken("abstract_operands", .builtin, "wrong number of arguments", E.builtinArity);
    try broken("vector_scalar_arithmetic", .builtin, "arguments of one type", E.builtinMixed);
    try broken("vector_scalar_arithmetic", .builtin, "wrong result type", E.builtinResult);
    try broken("textures", .sample, "needs a texture_2d<f32>", E.sampleTexture);
    try broken("textures", .sample, "needs a sampler", E.sampleSampler);
    try broken("textures", .sample, "coordinates are vec2<f32>", E.sampleCoords);
    try broken("textures", .sample, "the level is f32", E.sampleLevel);
    try broken("textures", .sample, "the offset is a constant", E.sampleOffset);
    try broken("textures", .sample, "the result is vec4<f32>", E.sampleResult);
    try broken("textures", .load_texel, "a level exactly for sampled", E.texelLevel);
    try broken("textures", .load_texel, "the level is i32 or u32", E.texelLevelType);
    try broken("textures", .load_texel, "needs a texture", E.texelTexture);
    try broken("textures", .load_texel, "texel coordinates", E.texelCoords);
    try broken("textures", .load_texel, "the result is a vec4", E.texelResult);
    try broken("textures", .store_texel, "needs a storage texture", E.storeTexture);
    try broken("textures", .store_texel, "the texel is a vec4", E.storeValue);
    try broken("textures", .dimensions, "needs a texture", E.dimTexture);
    try broken("textures", .dimensions, "the level is i32 or u32", E.dimLevel);
    try broken("textures", .dimensions, "the result is vec2<u32>", E.dimResult);
    try broken("transitive_resources", .call, "wrong number of arguments", E.callArgs);
    try broken("transitive_resources", .call, "smaller function id", E.callOrder);
    try broken("transitive_resources", .call, "argument type differs", E.callArgType);
    try broken("transitive_resources", .call, "differs from the callee's result", E.callResult);
    try broken("for_loop", .store, "needs a writable pointer", E.storeValueType);
    try broken("for_loop", .if_, "the condition is a bool", E.ifCond);
}

test "violations: pointers" {
    // A store through a read-only pointer: the global is read-only and so is its pointer type.
    try broken("transitive_resources", .store, "needs a writable pointer", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            const f = m.functions[2];
            for (@constCast(f.insts)) |*i| {
                if (i.op != .store) continue;
                const target = &@constCast(f.insts)[i.op.store.ptr];
                @constCast(m.globals)[target.op.global_ptr].access = .read;
                target.type = m.types.ptr(.private, .f32, .read) catch unreachable;
                return;
            }
        }
    }.e);
    try broken("transitive_resources", .builtin, "arrayLength:", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.type = .i32;
        }
    }.e);
}

test "violations print where they are, and a non-value constant type has no shape" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var result = try lowered(arena.allocator(), lowerCase("for_loop"));
    const m = &result.module.?;
    find(m, .load).type = null;
    const found = (try verify(arena.allocator(), m)).?;
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try found.format(&w);
    try std.testing.expectEqualStrings("fn#0 %9 a value without a type", w.buffered());
    var other = try lowered(arena.allocator(), lowerCase("transitive_resources"));
    @constCast(other.module.?.constants)[0].type = .sampler;
    try expectMessage(arena.allocator(), &other.module.?, "shape of its type");
}

fn expectMessage(gpa: Allocator, m: *const ir.Module, contains: []const u8) !void {
    const found = (try verify(gpa, m)).?;
    try std.testing.expect(std.mem.indexOf(u8, found.message, contains) != null);
}

test "an allocation failure in the verifier is reported" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var result = try lowered(arena.allocator(), lowerCase("for_loop"));
    var failing: std.testing.FailingAllocator = .init(arena.allocator(), .{ .fail_index = 0 });
    try std.testing.expectError(error.OutOfMemory, verify(failing.allocator(), &result.module.?));
}

test "the dump shows a module the verifier rejects, abstract constants included" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var result = try lowered(arena.allocator(), "fn f() -> i32 { return 1; }");
    const m = &result.module.?;
    @constCast(m.constants)[0].value = .{ .abstract_int = 7 };
    try std.testing.expect(try verify(arena.allocator(), m) != null);
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try wgsl.ir_print.print(&out.writer, m);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "const 7ia : i32") != null);
    @constCast(m.constants)[0].value = .{ .abstract_float = 1.5 };
    out.clearRetainingCapacity();
    try wgsl.ir_print.print(&out.writer, m);
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "const 1.5fa : i32") != null);
}

fn findBinary(m: *ir.Module, op: ir.BinaryOp) *ir.Inst {
    for (m.functions) |f| for (@constCast(f.insts)) |*i| if (i.op == .binary and i.op.binary.op == op) return i;
    std.debug.panic("no {s}", .{@tagName(op)});
}

test "violations: WGSL's run-time guarantees" {
    try broken("dynamic_index_clamp", .access, "must be clamped", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op.access.index = 0; // the unclamped parameter
        }
    }.e);
    try broken("integer_guards", .param, "the divisor must be", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            findBinary(m, .div).op.binary.rhs = 1;
        }
    }.e);
    try broken("shift_guards", .param, "the amount must be masked", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            findBinary(m, .shl).op.binary.rhs = 1;
        }
    }.e);
    try broken("float_to_integer", .convert, "takes a clamped operand", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.op.convert = 0;
        }
    }.e);
    try broken("f16_conversions", .convert, "an f16 becomes an integer through f32", struct {
        fn e(_: *ir.Module, i: *ir.Inst) void {
            i.type = .i32; // the f16 to f32 conversion of `i32(h)`, now straight to the integer
        }
    }.e);
}

test "violations: an f16 matrix scaled by an f32" {
    // Each edit makes a function's scalar parameter f32 where the matrix is of f16.
    const Edit = struct {
        fn scalar(m: *ir.Module, fi: usize, index: u32) void {
            const f = &m.functions[fi];
            @constCast(f.params)[index].type = .f32;
            for (@constCast(f.insts)) |*x| if (x.op == .param and x.op.param == index) {
                x.type = .f32;
            };
        }
        fn right(m: *ir.Module, _: *ir.Inst) void {
            scalar(m, 0, 1);
        }
        fn left(m: *ir.Module, _: *ir.Inst) void {
            scalar(m, 1, 0);
        }
    };
    try broken("f16_matrix_scale", .binary, "product:", Edit.right);
    try broken("f16_matrix_scale", .binary, "product:", Edit.left);
}

test "violations: entry points" {
    try broken("discard_continues", .discard, "only a fragment shader", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].stage = .vertex;
        }
    }.e);
    try broken("transitive_resources", .call, "resources are not exactly", struct {
        fn e(m: *ir.Module, _: *ir.Inst) void {
            @constCast(m.entry_points)[0].resources = &.{ 0, 1, 2, 3, 4 };
        }
    }.e);
}

test "code after a discard is kept, and the function still ends with a return" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const result = try lowered(arena.allocator(), lowerCase("discard_continues"));
    const f = result.module.?.functions[1];
    var after_discard = false;
    var stores: usize = 0;
    for (f.body) |id| {
        if (f.insts[id].op == .if_) after_discard = true;
        if (after_discard and f.insts[id].op == .store) stores += 1;
    }
    try std.testing.expect(stores >= 2); // `n = side()` and `o[0] = n` are still lowered
    try std.testing.expect(f.insts[f.body[f.body.len - 1]].op == .return_);
}

/// The IR dump of `text` after `zeroWorkgroup`, which must verify.
fn zeroedDump(a: Allocator, text: []const u8) ![]const u8 {
    const result = try lowered(a, text);
    const m = try wgsl.workgroup_init.zeroWorkgroup(a, result.module.?);
    if (try verify(a, &m)) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedResult;
    }
    var out: std.Io.Writer.Allocating = .init(a);
    try wgsl.ir_print.print(&out.writer, &m);
    return out.written();
}

fn expectLines(dump: []const u8, lines: []const []const u8) !void {
    for (lines) |line| if (std.mem.indexOf(u8, dump, line) == null) {
        std.debug.print("{s}\nhas no line {s}\n", .{ dump, line });
        return error.TestUnexpectedResult;
    };
}

test "zeroWorkgroup zeroes the workgroup variables a compute shader uses, through a new index parameter when it has none" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const dump = try zeroedDump(arena.allocator(),
        \\var<workgroup> a: array<u32, 4>;
        \\var<workgroup> unused: f32;
        \\struct S { v: vec2f, m: mat2x2f, b: bool, k: i32 }
        \\var<workgroup> s: S;
        \\fn touch() { s.v.x = 1.0; }
        \\@compute @workgroup_size(2) fn main(@builtin(global_invocation_id) g: vec3u) { a[g.x % 4u] = 2u; touch(); }
    );
    try expectLines(dump, &.{
        "\"main\"(g: vec3<u32>, local_invocation_index: u32) {",
        "  if %",
        "global_ptr @0 \"a\" : ptr<workgroup, array<u32, 4>, read_write>",
        "global_ptr @2 \"s\" : ptr<workgroup, S, read_write>",
        "  workgroup_barrier\n",
        "in param 1 builtin(local_invocation_index) : u32",
    });
    try std.testing.expect(std.mem.indexOf(u8, dump, "global_ptr @1") == null);
}

test "zeroWorkgroup reads the index from the entry point's own input, a parameter or a struct member" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const direct = try zeroedDump(arena.allocator(), "var<workgroup> w: u32;\n@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) { w = i; }");
    try expectLines(direct, &.{ "\"main\"(i: u32) {", "  %0 = param 0 : u32\n  %4 = const 0u : u32\n  %5 = eq %0 %4 : bool\n" });
    const member = try zeroedDump(arena.allocator(), "var<workgroup> w: u32;\nstruct In { @builtin(workgroup_id) g: vec3u, @builtin(local_invocation_index) i: u32 }\n@compute @workgroup_size(1) fn main(v: In) { w = v.i; }");
    try expectLines(member, &.{"  %0 = param 0 : In\n  %5 = access_const %0 [1] : u32\n  %6 = const 0u : u32\n  %7 = eq %5 %6 : bool\n"});
}

/// Sets every scalar of `v` to a value other than zero.
fn poison(v: *wgsl.ir_interp.V) void {
    switch (v.*) {
        .agg => |items| for (items) |*item| poison(item),
        .b => v.* = .{ .b = true },
        .i => v.* = .{ .i = -7 },
        .u => v.* = .{ .u = 7 },
        .il => v.* = .{ .il = -7 },
        .ul => v.* = .{ .ul = 7 },
        .f => v.* = .{ .f = 7 },
        .h => v.* = .{ .h = 7 },
        .ptr => unreachable,
    }
}

/// The scalars of `v` that are not zero.
fn nonZero(v: wgsl.ir_interp.V) usize {
    return switch (v) {
        .agg => |items| blk: {
            var n: usize = 0;
            for (items) |item| n += nonZero(item);
            break :blk n;
        },
        .b => |x| @intFromBool(x),
        .i => |x| @intFromBool(x != 0),
        .u => |x| @intFromBool(x != 0),
        .il => |x| @intFromBool(x != 0),
        .ul => |x| @intFromBool(x != 0),
        .f => |x| @intFromBool(x != 0),
        .h => |x| @intFromBool(x != 0),
        .ptr => unreachable,
    };
}

const workgroup_shapes =
    \\enable f16;
    \\struct S { v: vec2f, n: array<u32, 3> }
    \\var<workgroup> w: array<S, 5>;
    \\var<workgroup> m: array<array<i32, 4>, 3>;
    \\var<workgroup> one: mat2x2f;
    \\var<workgroup> few: array<bool, 2>;
    \\var<workgroup> half: vec3h;
    \\@compute @workgroup_size(4) fn main() {
    \\    let x = w[1].v.x + f32(w[4].n[2]) + f32(m[2][3]) + one[1].y + select(0.0, 1.0, few[1]) + f32(half.y);
    \\}
;

test "zeroWorkgroup splits the zeroing among the invocations: each zeroes every workgroup-size-th element, all of them together" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try lowered(a, workgroup_shapes);
    const m = try wgsl.workgroup_init.zeroWorkgroup(a, result.module.?);
    if (try verify(a, &m)) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedResult;
    }
    var mc: wgsl.ir_interp.Machine = try .init(a, &m, &.{});
    for (mc.globals) |*g| poison(g);
    var left: usize = 0;
    for (mc.globals) |g| left += nonZero(g);
    // 5 * (2 + 3) + 12 + 4 + 2 + 3 scalars.
    try std.testing.expectEqual(@as(usize, 46), left);
    for (0..4) |k| {
        _ = try mc.call(m.entry_points[0].function, &.{.{ .u = @intCast(k) }});
        var now: usize = 0;
        for (mc.globals) |g| now += nonZero(g);
        // Every invocation zeroes a share, none all of it until the last.
        try std.testing.expect(now < left);
        try std.testing.expect(k == 3 or now != 0);
        left = now;
    }
    try std.testing.expectEqual(@as(usize, 0), left);
}

test "zeroWorkgroup zeroes a large array in a loop, not element by element" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const dump = try zeroedDump(arena.allocator(), "var<workgroup> big: array<f32, 4096>;\n@compute @workgroup_size(64) fn main() { big[1] = 1.0; }");
    try expectLines(dump, &.{ "  loop {", "min %", "64u" });
    // The declaration of the array, and no constant of it.
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, dump, " : array<f32, 4096>\n"));
}

test "zeroWorkgroup leaves modules without workgroup use as they are" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const result = try lowered(arena.allocator(), "var<workgroup> w: u32;\nfn f() -> u32 { return w; }\n@compute @workgroup_size(1) fn main() {}\n@fragment fn fs() {}");
    const m = try wgsl.workgroup_init.zeroWorkgroup(arena.allocator(), result.module.?);
    try std.testing.expectEqual(result.module.?.functions.ptr, m.functions.ptr);
    try std.testing.expectEqual(result.module.?.entry_points.ptr, m.entry_points.ptr);
}

test "usesF16 finds an f16 in any of the module's types" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const texts = [_]struct { []const u8, bool }{
        .{ "fn f() -> f32 { return 1.0; }", false },
        .{ "enable f16;\nfn f() -> f32 { return f32(1.5h); }", false }, // folded: no f16 is left
        .{ "enable f16;\nfn f() -> f16 { return 1h; }", true }, // a constant
        .{ "enable f16;\nvar<workgroup> g: vec2h;\n@compute @workgroup_size(1) fn f() { g.x = g.y; }", true }, // a global
        .{ "enable f16;\nfn f(x: f16) -> f16 { return x; }", true }, // a result
        .{ "enable f16;\nfn f(x: vec3h) {}", true }, // a parameter
        .{ "enable f16;\nfn f(x: f32) { var y = f16(x); }", true }, // a local
        .{ "enable f16;\nfn f(x: f32) -> f32 { return f32(f16(x)); }", true }, // an instruction
    };
    for (texts) |t| {
        const result = try lowered(arena.allocator(), t[0]);
        try std.testing.expectEqual(t[1], result.module.?.usesF16());
    }
}
