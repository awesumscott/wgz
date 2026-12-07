//! A package that consumes wgz the way an external dependent does: a path dependency, `shaderModule` calls (its own set and sets in
//! the `sets` package), `wgz_input` from the same dependency as `wgz`, and a test that checks what the generated modules hold. wgz's
//! own `zig build test` runs this build, so the helper cannot rot unseen.
//! wgz's options (`-Dgpu-impl`, `-Dgpu-backends`, `-Dport-validation`, `-Dshader-format`, ...) reach wgz through `wgz_build.depArgs`, as any dependent
//! passes them: this file names none of them.
const std = @import("std");
const wgz_build = @import("wgz");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep_args = wgz_build.depArgs(b, target, optimize);
    // What the test expects of `gpu.validates`: `-Dport-validation`, when given, as wgz declared and read it.
    const expect = b.addOptions();
    expect.addOption(?bool, "port_validation", wgz_build.options(b).@"port-validation");
    // What it expects of `gpu.backends`: `-Dgpu-backends`, when given.
    expect.addOption(?[]const u8, "gpu_backends", if (wgz_build.options(b).@"gpu-backends") |g| @tagName(g) else null);
    const wgz = try wgz_build.dependencyModule(b, "wgz", "wgz", dep_args);
    // From the same wgz instance as `wgz`, as every dependent that takes both must (two instances would compile input.zig twice).
    const wgz_input = try wgz_build.dependencyModule(b, "wgz", "wgz_input", dep_args);
    // A module the shader set imports: std-only, built for the host like the set.
    const fragments = b.createModule(.{ .root_source_file = b.path("src/fragments.zig"), .target = b.graph.host });
    const shaders = try wgz_build.shaderModule(b, "wgz", dep_args, .{
        .root = b.path("src/shaders.zig"),
        .imports = &.{.{ .name = "fragments", .module = fragments }},
    });
    // Sets elsewhere: one at the same sub path in another package (its builder's `src_path`) and two through `dependency` paths, the
    // first of which is the same file as the former. Each distinct file gets its own module.
    const sets = b.dependency("sets", .{});
    const sets_shaders = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = sets.builder.path("src/shaders.zig") });
    const sets_shaders_dep = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = sets.path("src/shaders.zig") });
    const sets_other = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = sets.path("src/other.zig") });
    // A web-tier and a native-tier variant: what each build gets is asserted here, and for wasm by the `wasm` step.
    const tiers = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = b.path("src/tiers.zig") });
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "wgz", .module = wgz },
            .{ .name = "wgz_input", .module = wgz_input },
            .{ .name = "shaders", .module = shaders },
            .{ .name = "sets_shaders", .module = sets_shaders },
            .{ .name = "sets_shaders_dep", .module = sets_shaders_dep },
            .{ .name = "sets_other", .module = sets_other },
            .{ .name = "tiers", .module = tiers },
            .{ .name = "expect", .module = expect.createModule() },
        },
    }) });
    b.step("test", "Check the generated shader module").dependOn(&b.addRunArtifact(tests).step);
    // The payloads alone, without the `wgz` module, which does not build yet with D3D12 alone.
    const payloads = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/payloads.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "shaders", .module = shaders }, .{ .name = "expect", .module = expect.createModule() } },
    }) });
    b.step("payloads", "Check the payloads of -Dgpu-backends without the wgz module").dependOn(&b.addRunArtifact(payloads).step);

    // The same tiers set built for the browser: `src/wasm_check.zig` asserts at comptime what a web build gets.
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_args = wgz_build.depArgs(b, wasm_target, optimize);
    const wasm = b.addExecutable(.{
        .name = "wasm_check",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wasm_check.zig"),
            .target = wasm_target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "wgz", .module = try wgz_build.dependencyModule(b, "wgz", "wgz", wasm_args) },
                .{ .name = "tiers", .module = try wgz_build.shaderModule(b, "wgz", wasm_args, .{ .root = b.path("src/tiers.zig") }) },
            },
        }),
    });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    b.step("wasm", "Compile the tiers set for wasm32-freestanding and assert what it holds").dependOn(&wasm.step);

    // What a web dependent takes from the wgz package besides the module: the shim installed beside its wasm, and
    // `tools/check_imports.zig` checking that the shim defines every import of it.
    const wgz_dep = b.dependency("wgz", wasm_args);
    const web_check = b.step("web-check", "Install wgz's JS shim into zig-out/web and check that it defines every import of the wasm");
    for ([_][]const u8{ "web/wgz.js", "web/wgz_enums.js" }) |f| {
        web_check.dependOn(&b.addInstallFileWithDir(wgz_dep.path(f), .{ .custom = "web" }, std.fs.path.basename(f)).step);
    }
    const check_imports = b.addExecutable(.{ .name = "check_imports", .root_module = b.createModule(.{
        .root_source_file = wgz_dep.path("tools/check_imports.zig"),
        .target = b.graph.host,
    }) });
    const check = b.addRunArtifact(check_imports);
    check.addFileArg(wasm.getEmittedBin());
    check.addFileArg(wgz_dep.path("web/wgz.js"));
    web_check.dependOn(&check.step);

    // A set with WGSL errors. Built only by this step, which every build, SPIR-V or WGSL, native or wasm, is expected to fail with
    // the front end's diagnostics (wgz's own `zig build test` runs it and checks that).
    const bad = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = b.path("src/bad.zig") });
    const bad_test = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/bad_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "bad", .module = bad }},
    }) });
    b.step("bad-set", "Build a set with WGSL errors (fails in every build)").dependOn(&bad_test.step);
}
