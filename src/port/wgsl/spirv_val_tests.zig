//! spirv-val over the emitter's output, and the SPIRV-Tools wrapper's own tests (docs/design/spirv-emitter.md, "Validating the
//! output"). The root of its own host test module, linked with SPIRV-Tools (C++), so the wgz module never links C++.
//!
//! Every accept case, corpus file, sample and entry of wgz's shader set is emitted and validated twice: in the Vulkan 1.3
//! environment with `uniformBufferStandardLayout`, and as the port's 1.1 path takes it (`vulkan_1_1`) in the Vulkan 1.1
//! environment, whose uniform buffers have the extended layout. A module spirv-val rejects is an emitter bug: it is fixed in the
//! emitter, never listed here.
const std = @import("std");
const cases = @import("wgsl_cases");
const texts = @import("wgz_shader_texts");
const wgsl = @import("wgsl");
const spirv_tools = @import("spirv_tools.zig");
const spirv = wgsl.spirv;

const gpa = std.testing.allocator;

/// Assembles a fixture, failing with the assembler's message when it does not assemble.
fn assembleFixture(text: []const u8) ![]u32 {
    var diag: spirv_tools.Diagnostic = undefined;
    return spirv_tools.assemble(gpa, text, &diag) catch |e| {
        if (e == error.Invalid) {
            defer diag.deinit(gpa);
            std.debug.print("the fixture does not assemble: {s}\n", .{diag.text});
        }
        return e;
    };
}

test "a minimal compute shader assembles and validates clean" {
    const words = try assembleFixture(@embedFile("spirv/fixtures/compute_minimal.spvasm"));
    defer gpa.free(words);
    try std.testing.expectEqual(@as(u32, 0x07230203), words[0]);
    // SPIR-V 1.3, the version the emitter writes.
    try std.testing.expectEqual(@as(u32, 0x00010300), words[1]);
    try std.testing.expect(try spirv_tools.validate(gpa, words, .{}) == null);
}

test "a storage buffer struct without Block fails with spirv-val's message" {
    const words = try assembleFixture(@embedFile("spirv/fixtures/storage_missing_block.spvasm"));
    defer gpa.free(words);
    var diag = (try spirv_tools.validate(gpa, words, .{})).?;
    defer diag.deinit(gpa);
    try std.testing.expect(std.mem.indexOf(u8, diag.text, "Block") != null);
    try std.testing.expect(std.mem.indexOf(u8, diag.text, "StorageBuffer") != null);
}

test "MatrixStride 8 on a mat2x2 uniform member fails without the standard layout option and passes with it" {
    const words = try assembleFixture(@embedFile("spirv/fixtures/uniform_mat2x2_stride8.spvasm"));
    defer gpa.free(words);
    var diag = (try spirv_tools.validate(gpa, words, .{ .uniform_buffer_standard_layout = false })).?;
    defer diag.deinit(gpa);
    try std.testing.expect(std.mem.indexOf(u8, diag.text, "Matrix with a stride 8 not satisfying alignment to 16") != null);
    try std.testing.expect(std.mem.indexOf(u8, diag.text, "uniformBufferStandardLayout") != null);
    try std.testing.expect(try spirv_tools.validate(gpa, words, .{}) == null);
}

test "disassembly prints numeric ids and no header, and assembles back to the same words" {
    const words = try assembleFixture(@embedFile("spirv/fixtures/compute_minimal.spvasm"));
    defer gpa.free(words);
    const text = try spirv_tools.disassemble(gpa, words, null);
    defer gpa.free(text);
    try std.testing.expect(std.mem.startsWith(u8, text, "OpCapability Shader\n"));
    try std.testing.expect(std.mem.indexOf(u8, text, "OpEntryPoint GLCompute %") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "%main") == null);
    const again = try assembleFixture(text);
    defer gpa.free(again);
    try std.testing.expectEqualSlices(u32, words, again);
}

test "assembly that does not parse and words that are not a module report SPIRV-Tools' diagnostic" {
    var diag: spirv_tools.Diagnostic = undefined;
    try std.testing.expectError(error.Invalid, spirv_tools.assemble(gpa, "OpCapability Shader\n%1 = OpNoSuchThing\n", &diag));
    try std.testing.expectEqual(@as(usize, 1), diag.line);
    try std.testing.expect(diag.text.len > 0);
    diag.deinit(gpa);
    try std.testing.expectError(error.Invalid, spirv_tools.assemble(gpa, "OpBogus\n", null));

    const not_a_module = [_]u32{ 0x07230203, 0x00010300, 0, 1, 0, 0xdeadbeef };
    try std.testing.expectError(error.Invalid, spirv_tools.disassemble(gpa, &not_a_module, &diag));
    try std.testing.expect(diag.text.len > 0);
    diag.deinit(gpa);
    try std.testing.expectError(error.Invalid, spirv_tools.disassemble(gpa, &not_a_module, null));
    var invalid = (try spirv_tools.validate(gpa, &not_a_module, .{})).?;
    defer invalid.deinit(gpa);
    try std.testing.expect(invalid.text.len > 0);
}

test "the wrapper frees what it allocated when an allocation fails" {
    const words = try assembleFixture(@embedFile("spirv/fixtures/storage_missing_block.spvasm"));
    defer gpa.free(words);
    const S = struct {
        fn run(a: std.mem.Allocator, w: []const u32) !void {
            const text = try spirv_tools.disassemble(a, w, null);
            defer a.free(text);
            const back = try spirv_tools.assemble(a, text, null);
            defer a.free(back);
            if (try spirv_tools.validate(a, back, .{})) |d| d.deinit(a);
        }
    };
    try std.testing.checkAllAllocationFailures(gpa, S.run, .{words});
}

/// What the modules came to.
const Tally = struct {
    /// Modules with an entry point, valid in the Vulkan 1.3 environment.
    valid: usize = 0,
    /// Modules without one, emitted with every function and `Linkage` and valid in the universal SPIR-V 1.3 environment. Vulkan
    /// forbids `Linkage` and SPIR-V without it needs an entry point, so this is how their function bodies reach spirv-val.
    linkage: usize = 0,
    no_ir: usize = 0,
    /// Of `valid` and `linkage`, the modules that use f16.
    f16: usize = 0,
    /// Likewise the modules that use `i64` or `u64`, and of those the ones with an atomic of one.
    int64: usize = 0,
    int64_atomics: usize = 0,
    invalid: usize = 0,
};

/// Compiles, emits and validates `text`, counting the outcome in `tally` and printing spirv-val's message for an invalid module.
fn validateText(tally: *Tally, label: []const u8, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const result = try wgsl.compile(arena.allocator(), .{ .path = label, .text = text });
    const module = result.module orelse {
        tally.no_ir += 1;
        return;
    };
    const lone = module.entry_points.len == 0;
    // Each module twice: as the 1.3 path takes it, and as the 1.1 path does (`vulkan_1_1`), in its own environment.
    for ([_]bool{ false, true }) |v11| {
        const out = try spirv.emit(arena.allocator(), &module, .{ .every_function = lone, .vulkan_1_1 = v11 });
        const env: spirv_tools.Env = if (lone) .universal_1_3 else if (v11) .vulkan_1_1 else .vulkan_1_3;
        if (try spirv_tools.validate(arena.allocator(), out.words, .{ .env = env, .uniform_buffer_standard_layout = !v11 })) |diag| {
            std.debug.print("{s} ({t}): spirv-val rejects the SPIR-V: {s}\n", .{ label, env, diag.text });
            tally.invalid += 1;
            return;
        }
    }
    if (lone) tally.linkage += 1 else tally.valid += 1;
    if (module.usesF16()) tally.f16 += 1;
    if (module.usesInt64()) tally.int64 += 1;
    if (module.usesInt64Atomics()) tally.int64_atomics += 1;
}

test "spirv-val accepts the SPIR-V of every accept case and corpus file" {
    var tally: Tally = .{};
    for (cases.all) |case| {
        const h = try wgsl.case.parseHeader(case.text);
        if (!case.live or h.expect != .accept) continue;
        var buf: [256]u8 = undefined;
        try validateText(&tally, try std.fmt.bufPrint(&buf, "{s}/{s}", .{ case.phase, case.name }), case.text);
    }
    for (cases.corpus) |case| try validateText(&tally, case.name, case.text);
    std.debug.print("spirv-val, cases: {d} valid (Vulkan 1.3, and their 1.1 modules in Vulkan 1.1), {d} without an entry point valid with Linkage (universal 1.3), {d} without IR; {d} of the valid ones use f16, {d} use 64-bit integers, {d} of those 64-bit atomics\n", .{ tally.valid, tally.linkage, tally.no_ir, tally.f16, tally.int64, tally.int64_atomics });
    try std.testing.expectEqual(@as(usize, 0), tally.invalid);
    try std.testing.expect(tally.valid > 0);
    try std.testing.expect(tally.linkage > 0);
    try std.testing.expect(tally.f16 > 0);
    try std.testing.expect(tally.int64 > 0);
    try std.testing.expect(tally.int64_atomics > 0);
}

test "spirv-val accepts every uniform buffer of the accept cases in the 1.1 module's extended layout, which their 1.3 module's two-row matrices break" {
    // An entry point that reads a uniform whole is appended for each, so the module declares them all, reached or not by the case.
    var checked: usize = 0;
    var narrow: usize = 0;
    for (cases.all) |case| {
        const h = try wgsl.case.parseHeader(case.text);
        if (!case.live or h.expect != .accept) continue;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const module = (try wgsl.compile(a, .{ .path = case.name, .text = case.text })).module orelse continue;
        // One entry point per uniform, as two may share a binding.
        var text: std.ArrayList(u8) = .empty;
        try text.print(a, "{s}\n", .{case.text});
        var uniforms: usize = 0;
        for (module.globals) |g| {
            if (g.space != .uniform) continue;
            try text.print(a, "@compute @workgroup_size(1) fn wgz_uniform{d}() {{ var u = {s}; }}\n", .{ uniforms, g.name });
            uniforms += 1;
        }
        if (uniforms == 0) continue;
        const src: wgsl.Source = .{ .path = case.name, .text = text.items };
        const result = try wgsl.compile(a, src);
        const whole = result.module orelse {
            var out: std.Io.Writer.Allocating = .init(a);
            try result.render(&out.writer, src);
            std.debug.print("{s}/{s}: the uniforms read whole do not compile:\n{s}\n", .{ case.phase, case.name, out.written() });
            return error.TestUnexpectedResult;
        };
        const v11 = try spirv.emit(a, &whole, .{ .vulkan_1_1 = true });
        if (try spirv_tools.validate(a, v11.words, .{ .env = .vulkan_1_1, .uniform_buffer_standard_layout = false })) |diag| {
            std.debug.print("{s}/{s}: spirv-val rejects the 1.1 module's uniforms: {s}\n", .{ case.phase, case.name, diag.text });
            return error.TestUnexpectedResult;
        }
        checked += 1;
        const v13 = try spirv.emit(a, &whole, .{});
        if (try spirv_tools.validate(a, v13.words, .{ .env = .vulkan_1_1, .uniform_buffer_standard_layout = false })) |diag| {
            if (std.mem.indexOf(u8, diag.text, "uniformBufferStandardLayout") != null) narrow += 1;
        }
    }
    std.debug.print("spirv-val, uniforms: {d} accept cases with uniform buffers valid in the extended layout, {d} of them with a two-row matrix\n", .{ checked, narrow });
    try std.testing.expect(narrow > 0);
}

test "spirv-val accepts the SPIR-V of every sample" {
    var tally: Tally = .{};
    for (spirv.samples.all) |s| try validateText(&tally, s.name, s.text);
    try std.testing.expectEqual(@as(usize, 0), tally.invalid);
    try std.testing.expectEqual(@as(usize, 0), tally.no_ir);
    try std.testing.expectEqual(spirv.samples.all.len, tally.valid);
}

test "spirv-val accepts the SPIR-V of every shader of wgz's set" {
    var tally: Tally = .{};
    for (texts.all) |t| try validateText(&tally, t.name, t.text);
    try std.testing.expectEqual(@as(usize, 0), tally.invalid);
    try std.testing.expectEqual(@as(usize, 0), tally.no_ir);
    try std.testing.expectEqual(texts.all.len, tally.valid);
}

test "spirv-val accepts the workgroup-zeroing pass's output: the zero stores and the workgroup barrier" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // Arrays through structs and arrays of arrays zeroed in strided loops (S.n: 15 elements for 4 invocations), a short array
    // under an `if`, a matrix by invocation 0.
    const result = try wgsl.compile(a, .{ .path = "zero.wgsl", .text =
        \\struct S { v: vec2f, n: array<u32, 3> }
        \\var<workgroup> w: array<S, 5>;
        \\var<workgroup> m: array<array<i32, 4>, 3>;
        \\var<workgroup> one: mat2x2f;
        \\var<workgroup> few: array<bool, 2>;
        \\@compute @workgroup_size(4) fn main() { w[1].n[2] = u32(m[2][1]) + u32(one[1].x) + u32(few[1]); }
    });
    const zeroed = try wgsl.workgroup_init.zeroWorkgroup(a, result.module.?);
    const words = (try spirv.emit(a, &zeroed, .{})).words;
    try std.testing.expect(try spirv_tools.validate(a, words, .{}) == null);
    var barriers: usize = 0;
    var loops: usize = 0;
    for (try spirv.reader.decode(a, words)) |in| {
        barriers += @intFromBool(in.op == .ControlBarrier);
        loops += @intFromBool(in.op == .LoopMerge);
    }
    try std.testing.expectEqual(@as(usize, 1), barriers);
    try std.testing.expectEqual(@as(usize, 3), loops);
}

test "spirv-val accepts the modules naga refuses (sample_mask in both directions, a workgroup variable's zero initializer)" {
    for ([_][]const u8{
        "@fragment fn fs(@builtin(sample_mask) m: u32) {}",
        "@fragment fn fs() -> @builtin(sample_mask) u32 { return 1u; }",
        "var<workgroup> w: array<u32, 4>;\n@compute @workgroup_size(1) fn main() { w[1] = 5u; }",
    }) |text| {
        var tally: Tally = .{};
        try validateText(&tally, "naga refuses", text);
        try std.testing.expectEqual(@as(usize, 1), tally.valid);
    }
}

/// `words` without the `OpDecorate <target> Flat` of the variable carrying `BuiltIn b`.
fn withoutFlat(a: std.mem.Allocator, words: []const u32, b: spirv.spec.BuiltIn) ![]const u32 {
    const insts = try spirv.reader.decode(a, words);
    const target = for (insts) |in| {
        if (in.op == .Decorate and in.operands[1] == @backingInt(spirv.spec.Decoration.BuiltIn) and in.operands[2] == @backingInt(b)) break in.operands[0];
    } else return error.TestUnexpectedResult;
    var out: std.ArrayList(u32) = .empty;
    try out.appendSlice(a, words[0..5]);
    var dropped = false;
    var i: usize = 5;
    while (i < words.len) {
        const n = words[i] >> 16;
        if (words[i] & 0xffff == @backingInt(spirv.spec.Op.Decorate) and words[i + 1] == target and words[i + 2] == @backingInt(spirv.spec.Decoration.Flat)) {
            dropped = true;
        } else try out.appendSlice(a, words[i .. i + n]);
        i += n;
    }
    try std.testing.expect(dropped);
    return out.items;
}

test "Flat is required on the SampleId fragment input and allowed on SampleMask; the emitter writes both, as Tint does" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try wgsl.compile(a, .{ .path = "flat.wgsl", .text = "@fragment fn fs(@builtin(sample_index) i: u32, @builtin(sample_mask) m: u32) {}" });
    const words = (try spirv.emit(a, &result.module.?, .{})).words;
    try std.testing.expect(try spirv_tools.validate(a, words, .{}) == null);
    // VUID-StandaloneSpirv-Flat-04744 covers integer scalars and vectors (built-ins included), not SampleMask's `array<u32, 1>`.
    const refused = (try spirv_tools.validate(a, try withoutFlat(a, words, .SampleId), .{})).?;
    try std.testing.expect(std.mem.indexOf(u8, refused.text, "VUID-StandaloneSpirv-Flat-04744") != null);
    try std.testing.expect(try spirv_tools.validate(a, try withoutFlat(a, words, .SampleMask), .{}) == null);
}

test "a module with Linkage and no entry point is valid in the universal environment and refused in Vulkan's" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const result = try wgsl.compile(a, .{ .path = "lone.wgsl", .text = "fn f(x: i32) -> i32 { return x; }" });
    const words = (try spirv.emit(a, &result.module.?, .{ .every_function = true })).words;
    try std.testing.expect(try spirv_tools.validate(a, words, .{ .env = .universal_1_3 }) == null);
    const refused = (try spirv_tools.validate(a, words, .{})).?;
    try std.testing.expect(std.mem.indexOf(u8, refused.text, "Linkage") != null);
}
