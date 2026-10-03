//! wgz build. Exposes the `wgz` module (target-dependent) to path-dependents, a `test` step
//! (host), and a `wasm` step that compiles the Zig side for wasm32-freestanding.
//!
//! The wgpu-native release is fetched per target through lazy `build.zig.zon` dependencies:
//! native targets link its static library; wasm32 only borrows its `webgpu.h` (calls become
//! extern imports for the JS shim).
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    if (createWgz(b, target, optimize)) |m| {
        b.modules.put(b.allocator, b.dupe("wgz"), m) catch @panic("OOM");

        const tests = b.addTest(.{ .root_module = m });
        const run_tests = b.addRunArtifact(tests);
        const test_step = b.step("test", "Run unit and headless GPU tests on the build target");
        test_step.dependOn(&run_tests.step);
    }

    // Zig side for wasm32-freestanding: compiles only, no wgpu-native.
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    if (createWgz(b, wasm_target, optimize)) |wm| {
        const wasm = b.addExecutable(.{
            .name = "wgz_check",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/wasm_check.zig"),
                .target = wasm_target,
                .optimize = optimize,
                .imports = &.{.{ .name = "wgz", .module = wm }},
            }),
        });
        wasm.entry = .disabled;
        wasm.rdynamic = true;
        const wasm_step = b.step("wasm", "Compile the wasm32-freestanding build");
        wasm_step.dependOn(&b.addInstallArtifact(wasm, .{}).step);
    }
}

/// Builds the `wgz` module for `target`. Returns null while a lazy dependency is still being fetched.
pub fn createWgz(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) ?*std.Build.Module {
    const t = target.result;
    const is_wasm = t.cpu.arch == .wasm32;
    const dep_name: []const u8 = blk: {
        if (is_wasm) break :blk "wgpu_linux_x86_64"; // header only
        if (t.cpu.arch == .x86_64) switch (t.os.tag) {
            .linux => break :blk "wgpu_linux_x86_64",
            .windows => if (t.abi == .gnu) break :blk "wgpu_windows_x86_64_gnu",
            else => {},
        };
        std.debug.panic("wgz: no pinned wgpu-native build for {s}-{s}-{s}", .{ @tagName(t.cpu.arch), @tagName(t.os.tag), @tagName(t.abi) });
    };
    const dep = b.lazyDependency(dep_name, .{}) orelse return null;

    const tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c/wgz_c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = !is_wasm,
    });
    tc.addIncludePath(dep.path("include"));
    if (is_wasm) tc.addSystemIncludePath(b.path("src/c/wasm_include")) else tc.defineCMacro("WGZ_NATIVE", "1");

    const m = b.createModule(.{
        .root_source_file = b.path("src/wgz.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = if (is_wasm) null else true,
        .imports = &.{.{ .name = "c", .module = tc.createModule() }},
    });
    if (!is_wasm) {
        m.addObjectFile(dep.path("lib/libwgpu_native.a"));
        if (t.os.tag == .linux or t.os.tag == .windows) {
            // The Rust static lib references the unwinder; Zig bundles LLVM libunwind.
            m.linkSystemLibrary("unwind", .{});
        }
        if (t.os.tag == .windows) {
            for ([_][]const u8{ "d3dcompiler_47", "ws2_32", "userenv", "bcrypt", "ntdll", "opengl32", "gdi32", "user32", "kernel32", "advapi32", "ole32", "oleaut32", "propsys", "shell32" }) |lib| m.linkSystemLibrary(lib, .{});
        }
    }
    return m;
}
