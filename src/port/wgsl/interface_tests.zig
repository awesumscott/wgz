//! Tests of the module interface (`interface.zig`) that look at what it records: struct layouts in the type pool, the
//! flattened entry point IO, the resources an entry point uses, and the notes of the errors that span functions. The
//! per-rule errors and their positions are the cases in `cases/interface/`.
const std = @import("std");
const ast = @import("ast.zig");
const check = @import("check.zig");
const interface = @import("interface.zig");
const parser = @import("parser.zig");
const resolve = @import("resolve.zig");
const types = @import("types.zig");

const Allocator = std.mem.Allocator;
const Index = ast.Index;
const TypeId = types.TypeId;

const Checked = struct { tree: ast.Ast, checked: check.Checked };

/// Parses, resolves and checks `text`, which must get that far.
fn checkText(arena: Allocator, text: []const u8) !Checked {
    const parsed = try parser.parse(arena, text);
    try std.testing.expect(parsed.diagnostic == null);
    const lits = try check.scanLiterals(arena, parsed.ast);
    const res = try resolve.resolve(arena, parsed.ast);
    try std.testing.expect(res.diagnostic == null);
    return .{ .tree = parsed.ast, .checked = try check.check(arena, parsed.ast, res, lits) };
}

/// The `n`-th module-scope declaration of kind `tag`.
fn declNamed(tree: ast.Ast, tag: ast.Tag, n: usize) Index {
    var seen: usize = 0;
    const top = tree.data(0);
    for (tree.list(top.lhs, top.rhs)) |d| {
        if (tree.tag(d) != tag) continue;
        if (seen == n) return d;
        seen += 1;
    }
    unreachable;
}

test "struct layout follows the spec, with @align and @size" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkText(arena.allocator(),
        \\struct A { a: f32, b: vec3f, c: f32, d: vec2f, e: mat3x3f, f: array<vec3f, 2>, g: array<f32> }
        \\struct B { @align(16) a: f32, @size(8) b: f32, c: A }
    );
    try std.testing.expect(p.checked.diagnostic == null);
    const pool = p.checked.pool;
    const a = pool.structInfo(p.checked.node_types[declNamed(p.tree, .struct_decl, 0)]);
    const offsets = [_]u32{ 0, 16, 28, 32, 48, 96, 128 };
    const aligns = [_]u32{ 4, 16, 4, 8, 16, 16, 4 };
    const sizes = [_]u32{ 4, 12, 4, 8, 48, 32, 4 };
    for (a.members, offsets, aligns, sizes) |m, off, al, sz| {
        try std.testing.expectEqual(off, m.offset);
        try std.testing.expectEqual(al, m.align_);
        try std.testing.expectEqual(sz, m.size);
    }
    try std.testing.expectEqual(@as(u32, 16), a.align_);
    try std.testing.expectEqual(@as(u64, 144), a.size);
    const b = pool.structInfo(p.checked.node_types[declNamed(p.tree, .struct_decl, 1)]);
    try std.testing.expectEqual(@as(u32, 0), b.members[0].offset);
    try std.testing.expectEqual(@as(u32, 16), b.members[0].align_);
    try std.testing.expectEqual(@as(u32, 4), b.members[1].offset);
    try std.testing.expectEqual(@as(u32, 8), b.members[1].size);
    try std.testing.expectEqual(@as(u32, 16), b.members[2].offset);
    try std.testing.expectEqual(@as(u64, 160), b.size);
}

test "entry points are flattened into inputs and outputs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkText(arena.allocator(),
        \\struct VOut { @builtin(position) @invariant pos: vec4f, @location(0) @interpolate(flat) id: u32, @location(1) uv: vec2f }
        \\struct FIn { @builtin(front_facing) ff: bool, @location(2) @interpolate(linear, centroid) c: vec3f }
        \\@vertex fn vs(@builtin(vertex_index) vi: u32, @location(0) p: vec2f) -> VOut { return VOut(); }
        \\@fragment fn fs(v: VOut, f: FIn) -> @location(0) vec4f { return vec4f(); }
        \\@compute @workgroup_size(8, 4u) fn cs(@builtin(global_invocation_id) id: vec3u) {}
        \\fn helper() {}
    );
    try std.testing.expect(p.checked.diagnostic == null);
    const eps = p.checked.interface.entry_points;
    try std.testing.expectEqual(@as(usize, 3), eps.len);
    try std.testing.expectEqual(declNamed(p.tree, .fn_decl, 0), eps[0].function);
    try std.testing.expectEqual(interface.Stage.vertex, eps[0].stage);
    try std.testing.expect(eps[0].workgroup_size == null);

    const vs = eps[0];
    try std.testing.expectEqual(@as(usize, 2), vs.inputs.len);
    try std.testing.expectEqual(interface.Builtin.vertex_index, vs.inputs[0].kind.builtin);
    try std.testing.expectEqual(@as(?u32, 0), vs.inputs[0].param);
    try std.testing.expectEqual(@as(?u32, null), vs.inputs[0].member);
    try std.testing.expectEqual(@as(u32, 0), vs.inputs[1].kind.location.n);
    try std.testing.expectEqual(@as(?u32, 1), vs.inputs[1].param);
    try std.testing.expectEqual(@as(usize, 3), vs.outputs.len);
    try std.testing.expectEqual(@as(?u32, null), vs.outputs[0].param);
    try std.testing.expectEqual(@as(?u32, 0), vs.outputs[0].member);
    try std.testing.expectEqual(interface.Builtin.position, vs.outputs[0].kind.builtin);
    try std.testing.expect(vs.outputs[0].invariant and !vs.outputs[1].invariant);
    const flat = vs.outputs[1].kind.location.interpolation;
    try std.testing.expectEqual(interface.InterpolationType.flat, flat.type);
    try std.testing.expectEqual(interface.Sampling.first, flat.sampling);
    try std.testing.expectEqual(TypeId.u32, vs.outputs[1].type);
    const plain = vs.outputs[2].kind.location.interpolation;
    try std.testing.expectEqual(interface.InterpolationType.perspective, plain.type);
    try std.testing.expectEqual(interface.Sampling.center, plain.sampling);

    const fs = eps[1];
    try std.testing.expectEqual(@as(usize, 5), fs.inputs.len);
    try std.testing.expectEqual(@as(?u32, 1), fs.inputs[3].param);
    try std.testing.expectEqual(@as(?u32, 1), fs.inputs[4].member);
    const linear = fs.inputs[4].kind.location.interpolation;
    try std.testing.expectEqual(interface.InterpolationType.linear, linear.type);
    try std.testing.expectEqual(interface.Sampling.centroid, linear.sampling);
    try std.testing.expectEqual(@as(usize, 1), fs.outputs.len);

    const cs = eps[2];
    try std.testing.expectEqual(@as([3]u32, .{ 8, 4, 1 }), cs.workgroup_size.?);
    try std.testing.expectEqual(@as(usize, 0), cs.outputs.len);
}

test "an entry point's variables are those it uses itself and through calls, in declaration order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkText(arena.allocator(),
        \\@group(0) @binding(1) var<uniform> u: vec4f;
        \\@group(0) @binding(0) var<storage> s: array<f32>;
        \\var<private> p: f32;
        \\var<private> unused: f32;
        \\fn leaf() -> f32 { return p + s[0]; }
        \\fn empty() {}
        \\fn helper() -> f32 { empty(); empty(); return leaf() + leaf(); }
        \\@fragment fn fs() -> @location(0) vec4f { return u * helper(); }
        \\@compute @workgroup_size(1) fn cs() { let x = p; empty(); }
        \\@fragment fn nothing() {}
    );
    try std.testing.expect(p.checked.diagnostic == null);
    const globals = p.checked.interface.globals;
    try std.testing.expectEqual(@as(usize, 4), globals.len);
    try std.testing.expectEqual(types.AddressSpace.uniform, globals[0].space);
    try std.testing.expectEqual(interface.Binding{ .group = 0, .binding = 1 }, globals[0].binding.?);
    try std.testing.expectEqual(types.Access.read, globals[1].access);
    try std.testing.expect(globals[2].binding == null);
    try std.testing.expectEqual(types.AddressSpace.private, globals[2].space);
    const eps = p.checked.interface.entry_points;
    try std.testing.expectEqual(@as(usize, 3), eps.len);
    try std.testing.expectEqual(@as(usize, 3), eps[0].used.len);
    try std.testing.expectEqual(globals[0].node, eps[0].used[0]);
    try std.testing.expectEqual(globals[1].node, eps[0].used[1]);
    try std.testing.expectEqual(globals[2].node, eps[0].used[2]);
    try std.testing.expectEqual(@as(usize, 2), eps[0].resources.len);
    try std.testing.expectEqual(globals[1].node, eps[0].resources[1]);
    try std.testing.expectEqual(@as(usize, 1), eps[1].used.len);
    try std.testing.expectEqual(@as(usize, 0), eps[1].resources.len);
    try std.testing.expectEqual(@as(usize, 0), eps[2].used.len);
}

test "a binding shared by two variables of one entry point names the first use" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\@group(0) @binding(0) var<uniform> u: vec4f;
        \\@group(1) @binding(0) var<uniform> v: vec4f;
        \\@group(0) @binding(0) var<uniform> w: vec4f;
        \\fn g() -> vec4f { return w + v; }
        \\@fragment fn fs() -> @location(0) vec4f { return u + g(); }
    ;
    const p = try checkText(arena.allocator(), text);
    const d = p.checked.diagnostic.?;
    try std.testing.expectEqualStrings("entry point 'fs' references multiple variables that use the same resource binding '@group(0)', '@binding(0)'", d.message);
    try std.testing.expectEqualStrings("var<uniform> w: vec4f", text[d.span.start..][0..d.span.len]);
    try std.testing.expectEqual(@as(usize, 1), d.notes.len);
    try std.testing.expectEqualStrings("first resource binding usage declared here", d.notes[0].message);
    try std.testing.expectEqualStrings("var<uniform> u: vec4f", text[d.notes[0].span.start..][0..d.notes[0].span.len]);
    try std.testing.expectEqual(@as(usize, 0), p.checked.interface.entry_points.len);
}

test "a stage's restriction on a variable names the declaration and the calls" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\@group(0) @binding(0) var<storage, read_write> x: array<f32>;
        \\fn g() { x[0] = 1.0; }
        \\fn h() { g(); }
        \\@vertex fn vs() -> @builtin(position) vec4f { h(); return vec4f(); }
    ;
    const d = (try checkText(arena.allocator(), text)).checked.diagnostic.?;
    try std.testing.expectEqualStrings("var with 'storage' address space and 'read_write' access mode cannot be used by vertex pipeline stage", d.message);
    try std.testing.expectEqualStrings("x", text[d.span.start..][0..d.span.len]);
    try std.testing.expectEqual(@as(usize, 4), d.notes.len);
    try std.testing.expectEqualStrings("variable is declared here", d.notes[0].message);
    try std.testing.expectEqualStrings("called by function 'g'", d.notes[1].message);
    try std.testing.expectEqualStrings("called by function 'h'", d.notes[2].message);
    try std.testing.expectEqualStrings("called by entry point 'vs'", d.notes[3].message);
    const direct = (try checkText(arena.allocator(), "var<workgroup> w: f32;\n@fragment fn fs() { let a = w; }")).checked.diagnostic.?;
    try std.testing.expectEqualStrings("var with 'workgroup' address space cannot be used by fragment pipeline stage", direct.message);
    try std.testing.expectEqual(@as(usize, 1), direct.notes.len);
}

test "an interface that does not check is empty" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const p = try checkText(arena.allocator(), "@vertex fn vs() {}");
    try std.testing.expect(p.checked.diagnostic != null);
    try std.testing.expectEqual(@as(usize, 0), p.checked.interface.entry_points.len);
    try std.testing.expectEqual(@as(usize, 0), p.checked.interface.globals.len);
}

test "texel formats that need the tier 1 feature" {
    try std.testing.expect(interface.needsTier1("r16unorm") and interface.needsTier1("rgba16snorm"));
    try std.testing.expect(!interface.needsTier1("rgba8unorm") and !interface.needsTier1("r16float"));
}
