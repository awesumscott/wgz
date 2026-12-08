//! `wgsl_compile`: the compiling half of the shader build step (docs/design/spirv-emitter.md, "Build helper"). It reads what
//! `src/build/shader_dump.zig` wrote (a `manifest` and one `<name>.wgsl` per shader), compiles each shader with the WGSL front end and
//! writes `shaders.zig`: each shader as a `shader_abi.ShaderCode`. In the `spirv` format that holds its words and its reflection as
//! constants; in the `wgsl` format the front end only checks, and the text passes through untouched, so a shader the browser would
//! refuse fails a web build as it fails a port build (docs/design/native-features.md, "Shaders").
//!
//! A shader whose directives need device features carries them in `requires`, and is generated behind `abi.allPossible`: where the
//! build can never have one of them it is `ShaderCode.unavailable`, and its text or words are never analysed into the binary.
//!
//! With SPIR-V, a shader whose words for a Vulkan 1.1 device (`spirv.Options.vulkan_1_1`) differ from the others also carries those:
//! as `spirv_1_1` behind `abi.spirv_1_1`, which only a port build that can meet such a device (Android, and wgz's own test builds, which force
//! the port's 1.1 path) analyses into the binary, and as `spirv` itself behind `abi.spirv_is_1_1` (wgpu-native, whose naga takes
//! only those).
//!
//! usage: wgsl_compile --format <wgsl|spirv|dxil|spirv_dxil> --dump <dir> --out <dir> --set <label> [--no-debug-names]
//!
//! On any error it prints every failing shader's diagnostics, each under `shader '<name>' of <label>:`, with positions in the dumped
//! text (the composed text a browser would see), and exits 1 without writing anything. A shader the DXIL emitter refuses (a
//! workgroup or location beyond D3D12's limits) is such an error in the `dxil` format; in `spirv_dxil` it keeps its SPIR-V and
//! each entry point's container is `WgzDxilEntry.unavailable`, so only D3D12 refuses the module.
const std = @import("std");
const wgsl = @import("wgsl");

const spirv = wgsl.spirv;
const reflect = spirv.reflect;
const Needs = wgsl.directives.Needs;

/// What the generated module holds (the names of `shader_abi.Format`).
const Format = enum {
    wgsl,
    spirv,
    dxil,
    spirv_dxil,

    fn hasSpirv(f: Format) bool {
        return f == .spirv or f == .spirv_dxil;
    }

    fn hasDxil(f: Format) bool {
        return f == .dxil or f == .spirv_dxil;
    }
};

/// What the command line asks for.
const Args = struct {
    format: Format,
    dump: []const u8,
    out: []const u8,
    set: []const u8,
    debug_names: bool = true,
};

/// The arguments after the program name; null when they are not `--format`, `--dump`, `--out` and `--set` with a value each, and
/// optionally `--no-debug-names`.
fn parseArgs(argv: []const []const u8) ?Args {
    var format: ?[]const u8 = null;
    var dump: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var set: ?[]const u8 = null;
    var debug_names = true;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const a = argv[i];
        if (std.mem.eql(u8, a, "--no-debug-names")) {
            debug_names = false;
            continue;
        }
        const slot = if (std.mem.eql(u8, a, "--format")) &format else if (std.mem.eql(u8, a, "--dump")) &dump else if (std.mem.eql(u8, a, "--out")) &out else if (std.mem.eql(u8, a, "--set")) &set else return null;
        i += 1;
        if (i == argv.len) return null;
        slot.* = argv[i];
    }
    return .{
        .format = std.meta.stringToEnum(Format, format orelse return null) orelse return null,
        .dump = dump orelse return null,
        .out = out orelse return null,
        .set = set orelse return null,
        .debug_names = debug_names,
    };
}

/// Writes `needs` as a list of `shader_abi.Feature` tags: `&.{ .shader_f16, .immediates }`.
fn writeFeatureList(w: *std.Io.Writer, needs: Needs) std.Io.Writer.Error!void {
    try w.writeAll("&.{");
    var it = needs.iterator();
    var first = true;
    while (it.next()) |n| : (first = false) try w.print("{s} .{t}", .{ if (first) "" else ",", n });
    try w.writeAll(" }");
}

/// Writes `pub const <name>: abi.ShaderCode` with `payload` (the fields that hold the shader). With requirements, the shader is
/// chosen at comptime against `.unavailable`, so a build that cannot have them never analyses the payload.
fn writeDecl(w: *std.Io.Writer, name: []const u8, needs: Needs, payload: []const u8) std.Io.Writer.Error!void {
    if (needs.count() == 0) return w.print("pub const {f}: abi.ShaderCode = .{{ {s} }};\n", .{ std.zig.fmtId(name), payload });
    try w.print("pub const {f}: abi.ShaderCode = if (abi.allPossible(", .{std.zig.fmtId(name)});
    try writeFeatureList(w, needs);
    try w.print(")) .{{ {s}, .requires = .initMany(", .{payload});
    try writeFeatureList(w, needs);
    try w.writeAll(") } else .unavailable;\n");
}

/// The `WGPUShaderStage` constant of `stage`.
fn stageName(stage: wgsl.interface.Stage) []const u8 {
    return switch (stage) {
        .vertex => "c.WGPUShaderStage_Vertex",
        .fragment => "c.WGPUShaderStage_Fragment",
        .compute => "c.WGPUShaderStage_Compute",
    };
}

fn writeResources(w: *std.Io.Writer, name: []const u8, ep: usize, list: []const reflect.Resource) std.Io.Writer.Error!void {
    try w.print("const @\"{s}.ep{d}.resources\" = [_]abi.WgzResource{{\n", .{ name, ep });
    for (list) |r| {
        try w.print("    .{{ .group = {d}, .binding = {d}, .kind = .{t}, .min_binding_size = {d}, .sample_type = ", .{ r.group, r.binding, r.kind, r.min_binding_size });
        switch (r.sample_type) {
            .none => try w.writeAll("0"),
            .float => try w.writeAll("c.WGPUTextureSampleType_Float"),
            .unfilterable_float => try w.writeAll("c.WGPUTextureSampleType_UnfilterableFloat"),
            .sint => try w.writeAll("c.WGPUTextureSampleType_Sint"),
            .uint => try w.writeAll("c.WGPUTextureSampleType_Uint"),
        }
        try w.writeAll(", .view_dimension = ");
        switch (r.view_dimension) {
            .none => try w.writeAll("0"),
            .@"2d" => try w.writeAll("c.WGPUTextureViewDimension_2D"),
        }
        try w.print(", .multisampled = {d}, .storage_format = ", .{@intFromBool(r.multisampled)});
        if (r.storage_format) |f| try w.print("c.WGPUTextureFormat_{s}", .{reflect.webgpuTextureFormat(f).?}) else try w.writeAll("0");
        try w.writeAll(", .storage_access = ");
        switch (r.storage_access) {
            .none => try w.writeAll("0"),
            .write_only => try w.writeAll("c.WGPUStorageTextureAccess_WriteOnly"),
            .read_only => try w.writeAll("c.WGPUStorageTextureAccess_ReadOnly"),
            .read_write => try w.writeAll("c.WGPUStorageTextureAccess_ReadWrite"),
        }
        try w.print(", .count = {d} }},\n", .{r.count});
    }
    try w.writeAll("};\n");
}

fn writePairs(w: *std.Io.Writer, name: []const u8, ep: usize, list: []const reflect.SamplePair) std.Io.Writer.Error!void {
    try w.print("const @\"{s}.ep{d}.pairs\" = [_]abi.WgzSamplePair{{\n", .{ name, ep });
    for (list) |p| {
        try w.print("    .{{ .texture_group = {d}, .texture_binding = {d}, .sampler_group = {d}, .sampler_binding = {d} }},\n", .{ p.texture_group, p.texture_binding, p.sampler_group, p.sampler_binding });
    }
    try w.writeAll("};\n");
}

fn writeIo(w: *std.Io.Writer, name: []const u8, ep: usize, dir: []const u8, list: []const reflect.Io) std.Io.Writer.Error!void {
    try w.print("const @\"{s}.ep{d}.{s}\" = [_]abi.WgzIo{{\n", .{ name, ep, dir });
    for (list) |io| {
        try w.print("    .{{ .location = {d}, .scalar = .{t}, .components = {d}, .interpolation = .{t}, .sampling = .{t} }},\n", .{ io.location, io.scalar, io.components, io.interpolation, io.sampling });
    }
    try w.writeAll("};\n");
}

/// The file beside `shaders.zig` that holds DXIL container `i` of shader `name`.
fn dxilFile(buf: []u8, name: []const u8, i: usize) []const u8 {
    return std.fmt.bufPrint(buf, "{s}.{d}.dxil", .{ name, i }) catch unreachable;
}

/// Writes `const @"<name>.<suffix>" = [_]u32{ ... };`.
fn writeWords(w: *std.Io.Writer, name: []const u8, suffix: []const u8, words: []const u32) std.Io.Writer.Error!void {
    try w.print("const @\"{s}.{s}\" = [_]u32{{", .{ name, suffix });
    for (words, 0..) |word, i| {
        if (i % 8 == 0) try w.writeAll("\n   ");
        try w.print(" 0x{x:0>8},", .{word});
    }
    try w.writeAll("\n};\n");
}

/// Writes the Zig declarations of one shader in a compiled format: `pub const <name>: abi.ShaderCode`, and the private constants it
/// points at (named with a `.`, which no shader name can contain). `words` are its SPIR-V when the format has SPIR-V, and `words_1_1`
/// its words for a Vulkan 1.1 device where they differ (null where they do not); `dxil` its containers when it has DXIL, which the
/// caller wrote beside `shaders.zig` as `dxilFile`s and the module embeds, or null when the DXIL emitter refused the shader: then
/// each entry point's container is `unavailable`.
fn writeShader(w: *std.Io.Writer, name: []const u8, format: Format, words: []const u32, words_1_1: ?[]const u32, dxil: ?[]const wgsl.dxil.Entry, r: reflect.Reflection) std.Io.Writer.Error!void {
    if (format.hasSpirv()) try writeWords(w, name, "words", words);
    if (words_1_1) |list| try writeWords(w, name, "words_1_1", list);
    if (format.hasDxil()) {
        try w.print("const @\"{s}.dxil\" = [_]abi.WgzDxilEntry{{\n", .{name});
        if (dxil) |list| {
            for (list, 0..) |e, i| {
                var buf: [256]u8 = undefined;
                try w.print("    .{{ .container = @embedFile(\"{f}\"), .size = {d}, .system = .{t} }},\n", .{ std.zig.fmtString(dxilFile(&buf, name, i)), e.bytes.len, e.system });
            }
        } else for (r.entry_points) |_| try w.writeAll("    .unavailable,\n");
        try w.writeAll("};\n");
    }
    for (r.entry_points, 0..) |ep, i| {
        try writeResources(w, name, i, ep.resources);
        try writeIo(w, name, i, "inputs", ep.inputs);
        try writeIo(w, name, i, "outputs", ep.outputs);
        try writePairs(w, name, i, ep.pairs);
    }
    try w.print("const @\"{s}.entry_points\" = [_]abi.WgzEntryPoint{{\n", .{name});
    for (r.entry_points, 0..) |ep, i| {
        try w.print(
            "    .{{ .name = .{{ .data = \"{s}\", .length = {d} }}, .stage = {s}, .workgroup_size = .{{ {d}, {d}, {d} }}, " ++
                ".resource_count = {d}, .resources = &@\"{s}.ep{d}.resources\", " ++
                ".input_count = {d}, .inputs = &@\"{s}.ep{d}.inputs\", " ++
                ".output_count = {d}, .outputs = &@\"{s}.ep{d}.outputs\", " ++
                ".pair_count = {d}, .pairs = &@\"{s}.ep{d}.pairs\", .immediate_size = {d}, .immediate_slots = 0x{x}, .inter_stage_builtins = 0x{x}, " ++
                ".clip_distances = {d}, .dual_source_blending = {d} }},\n",
            .{
                ep.name,              ep.name.len,                           stageName(ep.stage),
                ep.workgroup_size[0], ep.workgroup_size[1],                  ep.workgroup_size[2],
                ep.resources.len,     name,                                  i,
                ep.inputs.len,        name,                                  i,
                ep.outputs.len,       name,                                  i,
                ep.pairs.len,         name,                                  i,
                ep.immediate_size,    ep.immediate_slots,                    ep.inter_stage_builtins,
                ep.clip_distances,    @intFromBool(ep.dual_source_blending),
            },
        );
    }
    try w.writeAll("};\n");
    try w.print("const @\"{s}.requires\" = [_]c.WGPUFeatureName{{", .{name});
    var it = r.requires.iterator();
    while (it.next()) |n| try w.print(" @backingInt(abi.Feature.{t}),", .{n});
    try w.writeAll(" };\n");
    try w.print(
        "const @\"{s}.reflection\": abi.WgzShaderReflection = .{{ .chain = .{{ .next = null, .sType = abi.s_type_reflection }}, " ++
            ".version = abi.abi_version, .entry_point_count = {d}, .entry_points = &@\"{s}.entry_points\", " ++
            ".requires_count = {d}, .requires = &@\"{s}.requires\" }};\n",
        .{ name, r.entry_points.len, name, r.requires.count(), name },
    );
    var payload_buf: [1024]u8 = undefined;
    var payload: std.Io.Writer = .fixed(&payload_buf);
    if (words_1_1 != null) {
        try payload.print(".spirv = if (abi.spirv_is_1_1) &@\"{s}.words_1_1\" else &@\"{s}.words\", ", .{ name, name });
        try payload.print(".spirv_1_1 = if (abi.spirv_1_1) &@\"{s}.words_1_1\" else &.{{}}, ", .{name});
    } else if (format.hasSpirv()) try payload.print(".spirv = &@\"{s}.words\", ", .{name});
    if (format.hasDxil()) try payload.print(".dxil = &@\"{s}.dxil\", ", .{name});
    try payload.print(".reflection = &@\"{s}.reflection\"", .{name});
    try writeDecl(w, name, r.requires, payload.buffered());
}

/// Writes the declaration of one shader in the `wgsl` format: its text, untouched, as a string literal.
fn writeText(gpa: std.mem.Allocator, w: *std.Io.Writer, name: []const u8, text: []const u8, needs: Needs) !void {
    const payload = try std.fmt.allocPrint(gpa, ".wgsl = \"{f}\"", .{std.zig.fmtString(text)});
    defer gpa.free(payload);
    try writeDecl(w, name, needs, payload);
}

fn writeHeader(w: *std.Io.Writer, format: Format) std.Io.Writer.Error!void {
    try w.print("//! Generated by the shader build step (src/build/wgsl_compile.zig): the shaders of the set in the {t} format{s}.\n", .{ format, if (format == .wgsl) ", checked" else "" });
    try w.writeAll("const abi = @import(\"shader_abi\");\n");
    if (format != .wgsl) try w.writeAll("const c = abi.c;\n");
}

/// Compiles every shader of `manifest` (names, one per line) read from `dump` into `format`. Writes the generated source to `out`,
/// and each DXIL container to `blobs` (the directory `shaders.zig` goes into, whose files it embeds), and returns true when every
/// shader compiled; otherwise writes the diagnostics to `err` and returns false, leaving `out` with whatever was written before the
/// failure (the caller discards it).
fn compileAll(
    gpa: std.mem.Allocator,
    io: std.Io,
    dump: std.Io.Dir,
    set_label: []const u8,
    format: Format,
    debug_names: bool,
    blobs: std.Io.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
) !bool {
    const manifest = try dump.readFileAlloc(io, "manifest", gpa, .unlimited);
    defer gpa.free(manifest);
    try writeHeader(out, format);
    var ok = true;
    var names = std.mem.tokenizeScalar(u8, manifest, '\n');
    while (names.next()) |name| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const file = try std.fmt.allocPrint(a, "{s}.wgsl", .{name});
        const text = try dump.readFileAlloc(io, file, a, .unlimited);
        const src: wgsl.Source = .{ .path = try dump.realPathFileAlloc(io, file, a), .text = text };
        const result = try wgsl.compile(a, src);
        const module = result.module orelse {
            ok = false;
            try err.print("shader '{s}' of {s}:\n", .{ name, set_label });
            try result.render(err, src);
            continue;
        };
        if (format == .wgsl) {
            try writeText(a, out, name, text, module.requires);
            continue;
        }
        if (try wgsl.ir_verify.verify(a, &module)) |violation| {
            ok = false;
            try err.print("shader '{s}' of {s}:\n{s}: IR violation: {f}\n", .{ name, set_label, src.path, violation });
            continue;
        }
        // The reflection comes with the SPIR-V, which a DXIL-only build emits for it alone.
        const emitted = spirv.emit(a, &module, .{ .debug_names = debug_names }) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.F16Unsupported => {
                ok = false;
                try err.print("shader '{s}' of {s}:\n{s}: f16 is not emitted yet\n", .{ name, set_label, src.path });
                continue;
            },
        };
        // The 1.1 path's words, kept where they differ.
        var words_1_1: ?[]const u32 = null;
        if (format.hasSpirv()) {
            const v11 = try spirv.emit(a, &module, .{ .debug_names = debug_names, .vulkan_1_1 = true });
            if (!std.mem.eql(u32, v11.words, emitted.words)) words_1_1 = v11.words;
        }
        var dxil: ?[]const wgsl.dxil.Entry = &.{};
        if (format.hasDxil()) {
            if (wgsl.dxil.emit(a, &module, .{})) |output| {
                dxil = output.entries;
                for (output.entries, 0..) |entry, i| {
                    var buf: [256]u8 = undefined;
                    try blobs.writeFile(io, .{ .sub_path = dxilFile(&buf, name, i), .data = entry.bytes });
                }
            } else |e| switch (e) {
                error.OutOfMemory => return e,
                // With SPIR-V the shader still works on Vulkan, and D3D12 refuses it at run time.
                error.WorkgroupTooLarge, error.LocationTooLarge, error.Unsupported, error.F16Unsupported => if (format.hasSpirv()) {
                    dxil = null;
                } else {
                    ok = false;
                    try err.print("shader '{s}' of {s}:\n{s}: DXIL: {t}\n", .{ name, set_label, src.path, e });
                    continue;
                },
            }
        }
        try writeShader(out, name, format, emitted.words, words_1_1, dxil, emitted.reflection);
    }
    return ok;
}

/// Entry point.
pub fn main(init: std.process.Init) !void {
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    const args = parseArgs(@ptrCast(argv[1..])) orelse {
        std.debug.print("usage: wgsl_compile --format <wgsl|spirv|dxil|spirv_dxil> --dump <dir> --out <dir> --set <label> [--no-debug-names]\n", .{});
        std.process.exit(2);
    };
    var dump = try std.Io.Dir.cwd().openDir(init.io, args.dump, .{});
    defer dump.close(init.io);
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(init.gpa);
    defer err.deinit();
    var out_dir = try std.Io.Dir.cwd().openDir(init.io, args.out, .{});
    defer out_dir.close(init.io);
    if (!try compileAll(init.gpa, init.io, dump, args.set, args.format, args.debug_names, out_dir, &out.writer, &err.writer)) {
        try std.Io.File.stderr().writeStreamingAll(init.io, err.written());
        std.process.exit(1);
    }
    try out_dir.writeFile(init.io, .{ .sub_path = "shaders.zig", .data = out.written() });
}

test "the arguments need --format, --dump, --out and --set, and take --no-debug-names" {
    const a = parseArgs(&.{ "--format", "spirv", "--dump", "d", "--out", "o", "--set", "s" }).?;
    try std.testing.expectEqual(Format.spirv, a.format);
    try std.testing.expectEqualStrings("d", a.dump);
    try std.testing.expectEqualStrings("o", a.out);
    try std.testing.expectEqualStrings("s", a.set);
    try std.testing.expect(a.debug_names);
    try std.testing.expect(!parseArgs(&.{ "--no-debug-names", "--set", "s", "--out", "o", "--format", "wgsl", "--dump", "d" }).?.debug_names);
    try std.testing.expect(parseArgs(&.{ "--dump", "d", "--out", "o", "--set", "s" }) == null);
    try std.testing.expect(parseArgs(&.{ "--format", "glsl", "--dump", "d", "--out", "o", "--set", "s" }) == null);
    try std.testing.expect(parseArgs(&.{ "--format", "wgsl", "--dump", "d", "--out", "o" }) == null);
    try std.testing.expect(parseArgs(&.{ "--dump", "d", "--out" }) == null);
    try std.testing.expect(parseArgs(&.{"--bogus"}) == null);
}

const fixture_compute =
    \\struct U { k: vec4f }
    \\@group(0) @binding(0) var<uniform> u: U;
    \\@group(0) @binding(1) var<storage, read> src: array<u32>;
    \\@group(1) @binding(0) var t: texture_2d<f32>;
    \\@group(1) @binding(1) var s: sampler;
    \\@group(2) @binding(0) var w: texture_storage_2d<rgba8unorm, write>;
    \\@compute @workgroup_size(8, 4) fn main(@builtin(global_invocation_id) id: vec3u) {
    \\  textureStore(w, vec2i(id.xy), textureSampleLevel(t, s, vec2f(0.5), 0.0) * u.k * f32(src[id.x]));
    \\}
;

const fixture_render =
    \\struct VO { @builtin(position) pos: vec4f, @location(0) uv: vec2f, @location(1) @interpolate(flat) id: u32 }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @location(0) p: vec2f) -> VO { return VO(vec4f(p, 0.0, 1.0), p, i); }
    \\@fragment fn fs(v: VO, @builtin(front_facing) f: bool) -> @location(0) vec4f { return vec4f(v.uv, f32(v.id), select(0.0, 1.0, f)); }
;

fn writeFixture(tmp: std.Io.Dir, names: []const []const u8, texts: []const []const u8) !void {
    var manifest: std.ArrayList(u8) = .empty;
    defer manifest.deinit(std.testing.allocator);
    for (names, texts) |n, t| {
        try manifest.print(std.testing.allocator, "{s}\n", .{n});
        const file = try std.fmt.allocPrint(std.testing.allocator, "{s}.wgsl", .{n});
        defer std.testing.allocator.free(file);
        try tmp.writeFile(std.testing.io, .{ .sub_path = file, .data = t });
    }
    try tmp.writeFile(std.testing.io, .{ .sub_path = "manifest", .data = manifest.items });
}

test "a set compiles to a module of words and reflection that is valid Zig" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFixture(tmp.dir, &.{ "blur", "draw" }, &.{ fixture_compute, fixture_render });
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer err.deinit();
    try std.testing.expect(try compileAll(std.testing.allocator, std.testing.io, tmp.dir, "fixture", .spirv, true, tmp.dir, &out.writer, &err.writer));
    try std.testing.expectEqualStrings("", err.written());
    const text = out.written();
    for ([_][]const u8{
        "pub const blur: abi.ShaderCode = .{ .spirv = if (abi.spirv_is_1_1) &@\"blur.words_1_1\" else &@\"blur.words\", .spirv_1_1 = if (abi.spirv_1_1) &@\"blur.words_1_1\" else &.{}, .reflection = &@\"blur.reflection\" };",
        "pub const draw: abi.ShaderCode",
        "0x07230203,",
        ".kind = .uniform_buffer, .min_binding_size = 16, .sample_type = 0, .view_dimension = 0, .multisampled = 0, .storage_format = 0, .storage_access = 0, .count = 1 }",
        ".kind = .read_only_storage_buffer, .min_binding_size = 4,",
        ".kind = .sampled_texture, .min_binding_size = 0, .sample_type = c.WGPUTextureSampleType_Float, .view_dimension = c.WGPUTextureViewDimension_2D,",
        ".kind = .filtering_sampler,",
        ".kind = .storage_texture, .min_binding_size = 0, .sample_type = 0, .view_dimension = c.WGPUTextureViewDimension_2D, .multisampled = 0, .storage_format = c.WGPUTextureFormat_RGBA8Unorm, .storage_access = c.WGPUStorageTextureAccess_WriteOnly, .count = 1 }",
        ".name = .{ .data = \"main\", .length = 4 }, .stage = c.WGPUShaderStage_Compute, .workgroup_size = .{ 8, 4, 1 },",
        ".stage = c.WGPUShaderStage_Vertex, .workgroup_size = .{ 0, 0, 0 }, .resource_count = 0,",
        ".location = 1, .scalar = .u32, .components = 1, .interpolation = .flat, .sampling = .first",
        ".pair_count = 1, .pairs = &@\"blur.ep0.pairs\", .immediate_size = 0, .immediate_slots = 0x0, .inter_stage_builtins = 0x0, .clip_distances = 0, .dual_source_blending = 0 }",
        ".pairs = &@\"draw.ep1.pairs\", .immediate_size = 0, .immediate_slots = 0x0, .inter_stage_builtins = 0x1, .clip_distances = 0, .dual_source_blending = 0 }",
        ".texture_group = 1, .texture_binding = 0, .sampler_group = 1, .sampler_binding = 1 }",
        ".version = abi.abi_version, .entry_point_count = 2,",
        ".requires_count = 0, .requires = &@\"blur.requires\" };",
    }) |needle| {
        if (std.mem.find(u8, text, needle) == null) {
            std.debug.print("missing {s}\nin\n{s}\n", .{ needle, text });
            return error.TestUnexpectedResult;
        }
    }
    const z = try std.testing.allocator.dupeSentinel(u8, text, 0);
    defer std.testing.allocator.free(z);
    var tree = try std.zig.Ast.parse(std.testing.allocator, z, .{});
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), tree.errors.len);
}

test "a shader whose Vulkan 1.1 words differ carries them, chosen at comptime by abi.spirv_1_1 and abi.spirv_is_1_1; one whose words do not, none" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const cut = "@fragment fn fs(@location(0) v: f32) -> @location(0) vec4f { if (v < 0.0) { discard; } return vec4f(v); }\n";
    for ([_]Format{ .spirv, .spirv_dxil }) |format| {
        const text = try generated(tmp.dir, &.{ "cut", "draw" }, &.{ cut, fixture_render }, format);
        defer std.testing.allocator.free(text);
        try expectHas(text, "const @\"cut.words_1_1\" = [_]u32{\n    0x07230203,");
        try expectHas(text, "pub const cut: abi.ShaderCode = .{ .spirv = if (abi.spirv_is_1_1) &@\"cut.words_1_1\" else &@\"cut.words\", .spirv_1_1 = if (abi.spirv_1_1) &@\"cut.words_1_1\" else &.{}, ");
        try std.testing.expect(std.mem.find(u8, text, "draw.words_1_1") == null);
    }
    const dxil_text = try generated(tmp.dir, &.{"cut"}, &.{cut}, .dxil);
    defer std.testing.allocator.free(dxil_text);
    try std.testing.expect(std.mem.find(u8, dxil_text, "words_1_1") == null);
}

test "debug names are in the words unless turned off" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFixture(tmp.dir, &.{"draw"}, &.{fixture_render});
    var sizes: [2]usize = undefined;
    for ([_]bool{ true, false }, &sizes) |names, *size| {
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        var err: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer err.deinit();
        try std.testing.expect(try compileAll(std.testing.allocator, std.testing.io, tmp.dir, "fixture", .spirv, names, tmp.dir, &out.writer, &err.writer));
        size.* = out.written().len;
    }
    try std.testing.expect(sizes[0] > sizes[1]);
}

test "a shader with a WGSL error fails with its rendered diagnostic under the shader's name and set, in either format" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFixture(tmp.dir, &.{ "good", "bad", "worse" }, &.{ fixture_render, "fn f() { let x = 1 +; }", "fn g() { let y: i32 = 1.5; }" });
    for ([_]Format{ .spirv, .wgsl }) |format| {
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        var err: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer err.deinit();
        try std.testing.expect(!try compileAll(std.testing.allocator, std.testing.io, tmp.dir, "src/shaders.zig", format, true, tmp.dir, &out.writer, &err.writer));
        const msg = err.written();
        try std.testing.expect(std.mem.startsWith(u8, msg, "shader 'bad' of src/shaders.zig:\n"));
        try std.testing.expect(std.mem.find(u8, msg, "bad.wgsl:1:21: error: unable to parse right side of + expression\nfn f() { let x = 1 +; }\n") != null);
        try std.testing.expect(std.mem.find(u8, msg, "shader 'worse' of src/shaders.zig:\n") != null);
        try std.testing.expect(std.mem.find(u8, msg, "shader 'good'") == null);
    }
}

test "a shader that uses f16 fails: the emitters do not take it yet" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFixture(tmp.dir, &.{ "good", "half" }, &.{ fixture_render, "enable f16;\n@compute @workgroup_size(1) fn main() { var x = 1.5h; x += 1; }" });
    for ([_]Format{ .spirv, .dxil }) |format| {
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        var err: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer err.deinit();
        try std.testing.expect(!try compileAll(std.testing.allocator, std.testing.io, tmp.dir, "fixture", format, true, tmp.dir, &out.writer, &err.writer));
        try std.testing.expect(std.mem.startsWith(u8, err.written(), "shader 'half' of fixture:\n"));
        try std.testing.expect(std.mem.endsWith(u8, err.written(), "half.wgsl: f16 is not emitted yet\n"));
    }
}

const fixture_native = "enable wgz_binding_arrays;\nrequires immediate_address_space;\n@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;\n@compute @workgroup_size(1) fn main() { let x = textureLoad(t[1], vec2i(0), 0); }\n";

/// Compiles `names`/`texts` in `format` and returns the generated source, which must parse as Zig. Caller frees.
fn generated(tmp: std.Io.Dir, names: []const []const u8, texts: []const []const u8, format: Format) ![]u8 {
    try writeFixture(tmp, names, texts);
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    errdefer out.deinit();
    var err: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer err.deinit();
    try std.testing.expect(try compileAll(std.testing.allocator, std.testing.io, tmp, "fixture", format, true, tmp, &out.writer, &err.writer));
    try std.testing.expectEqualStrings("", err.written());
    const text = try out.toOwnedSlice();
    const z = try std.testing.allocator.dupeSentinel(u8, text, 0);
    defer std.testing.allocator.free(z);
    var tree = try std.zig.Ast.parse(std.testing.allocator, z, .{});
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), tree.errors.len);
    return text;
}

fn expectHas(text: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, text, needle) == null) {
        std.debug.print("missing {s}\nin\n{s}\n", .{ needle, text });
        return error.TestUnexpectedResult;
    }
}

test "a shader whose directives need features carries them and is chosen at comptime against unavailable" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const spirv_text = try generated(tmp.dir, &.{"native"}, &.{fixture_native}, .spirv);
    defer std.testing.allocator.free(spirv_text);
    try expectHas(spirv_text, "const @\"native.requires\" = [_]c.WGPUFeatureName{ @backingInt(abi.Feature.binding_arrays), @backingInt(abi.Feature.immediates), };");
    try expectHas(spirv_text, ".requires_count = 2, .requires = &@\"native.requires\" };");
    // A binding array is its element with its count.
    try expectHas(spirv_text, ".kind = .sampled_texture, .min_binding_size = 0, .sample_type = c.WGPUTextureSampleType_UnfilterableFloat, .view_dimension = c.WGPUTextureViewDimension_2D, .multisampled = 0, .storage_format = 0, .storage_access = 0, .count = 4 }");
    try expectHas(spirv_text, "pub const native: abi.ShaderCode = if (abi.allPossible(&.{ .binding_arrays, .immediates })) .{ .spirv = if (abi.spirv_is_1_1) &@\"native.words_1_1\" else &@\"native.words\", .spirv_1_1 = if (abi.spirv_1_1) &@\"native.words_1_1\" else &.{}, .reflection = &@\"native.reflection\", .requires = .initMany(&.{ .binding_arrays, .immediates }) } else .unavailable;");
}

test "an entry point that uses an immediate carries its size and slots" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const fixture = "requires immediate_address_space;\nvar<immediate> c: vec3f;\n@fragment fn fs() -> @location(0) vec4f { return vec4f(c, 1.0); }\n";
    const text = try generated(tmp.dir, &.{"imm"}, &.{fixture}, .spirv);
    defer std.testing.allocator.free(text);
    try expectHas(text, ".pair_count = 0, .pairs = &@\"imm.ep0.pairs\", .immediate_size = 12, .immediate_slots = 0x7, .inter_stage_builtins = 0x0, .clip_distances = 0, .dual_source_blending = 0 }");
}

test "a vertex shader carries its clip distances and a fragment shader its dual-source blending" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const fixture = "enable clip_distances;\nenable dual_source_blending;\n" ++
        "struct VO { @builtin(position) p: vec4f, @builtin(clip_distances) d: array<f32, 3> }\n" ++
        "struct FO { @location(0) @blend_src(0) a: vec4f, @location(0) @blend_src(1) b: vec4f }\n" ++
        "@vertex fn vs() -> VO { return VO(); }\n@fragment fn fs() -> FO { return FO(); }\n";
    const text = try generated(tmp.dir, &.{"dual"}, &.{fixture}, .spirv);
    defer std.testing.allocator.free(text);
    try expectHas(text, ".inter_stage_builtins = 0x0, .clip_distances = 3, .dual_source_blending = 0 }");
    try expectHas(text, ".inter_stage_builtins = 0x0, .clip_distances = 0, .dual_source_blending = 1 }");
}

test "in the wgsl format a set is checked and its text passes through untouched, with its requirements" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const text = try generated(tmp.dir, &.{ "draw", "native" }, &.{ fixture_render, fixture_native }, .wgsl);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.find(u8, text, "spirv") == null);
    var draw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer draw.deinit();
    try draw.writer.print("pub const draw: abi.ShaderCode = .{{ .wgsl = \"{f}\" }};", .{std.zig.fmtString(fixture_render)});
    try expectHas(text, draw.written());
    try expectHas(text, "pub const native: abi.ShaderCode = if (abi.allPossible(&.{ .binding_arrays, .immediates })) .{ .wgsl = \"enable wgz_binding_arrays;\\nrequires immediate_address_space;\\n@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;\\n@compute @workgroup_size(1) fn main() { let x = textureLoad(t[1], vec2i(0), 0); }\\n\", .requires = .initMany(&.{ .binding_arrays, .immediates }) } else .unavailable;");
}

test "with DXIL a shader embeds one container per entry point, written beside the module, and has no words unless SPIR-V too" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dxil_text = try generated(tmp.dir, &.{ "blur", "draw" }, &.{ fixture_compute, fixture_render }, .dxil);
    defer std.testing.allocator.free(dxil_text);
    try std.testing.expect(std.mem.find(u8, dxil_text, ".words") == null);
    try expectHas(dxil_text, "pub const blur: abi.ShaderCode = .{ .dxil = &@\"blur.dxil\", .reflection = &@\"blur.reflection\" };");
    try expectHas(dxil_text, ".{ .container = @embedFile(\"blur.0.dxil\"), .size = ");
    try expectHas(dxil_text, "@embedFile(\"draw.1.dxil\")");
    try expectHas(dxil_text, ".system = .draw }"); // `vs` reads vertex_index
    const container = try tmp.dir.readFileAlloc(std.testing.io, "draw.0.dxil", std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(container);
    try std.testing.expectEqualStrings("DXBC", container[0..4]);
    const both = try generated(tmp.dir, &.{"blur"}, &.{fixture_compute}, .spirv_dxil);
    defer std.testing.allocator.free(both);
    try expectHas(both, "pub const blur: abi.ShaderCode = .{ .spirv = if (abi.spirv_is_1_1) &@\"blur.words_1_1\" else &@\"blur.words\", .spirv_1_1 = if (abi.spirv_1_1) &@\"blur.words_1_1\" else &.{}, .dxil = &@\"blur.dxil\", .reflection = &@\"blur.reflection\" };");
}

test "a shader DXIL cannot hold fails the set under its name" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFixture(tmp.dir, &.{"wide"}, &.{"@compute @workgroup_size(2048) fn main() {}"});
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer err.deinit();
    try std.testing.expect(!try compileAll(std.testing.allocator, std.testing.io, tmp.dir, "src/shaders.zig", .dxil, true, tmp.dir, &out.writer, &err.writer));
    try std.testing.expect(std.mem.startsWith(u8, err.written(), "shader 'wide' of src/shaders.zig:\n"));
    try std.testing.expect(std.mem.endsWith(u8, err.written(), ": DXIL: WorkgroupTooLarge\n"));
}

test "with SPIR-V too, a shader DXIL cannot hold keeps its SPIR-V and has an unavailable container per entry point" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const text = try generated(tmp.dir, &.{"wide"}, &.{"@compute @workgroup_size(2048) fn main() {}\n@compute @workgroup_size(1) fn small() {}"}, .spirv_dxil);
    defer std.testing.allocator.free(text);
    try expectHas(text, "const @\"wide.dxil\" = [_]abi.WgzDxilEntry{\n    .unavailable,\n    .unavailable,\n};");
    try expectHas(text, "pub const wide: abi.ShaderCode = .{ .spirv = &@\"wide.words\", .dxil = &@\"wide.dxil\", .reflection = &@\"wide.reflection\" };");
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(std.testing.io, "wide.0.dxil", .{}));
}
