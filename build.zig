//! wgz build. Exposes the `wgz` module (target-dependent) to path-dependents. When wgz is the
//! root package it also offers `test` (host), `test-windows` (cross-compiled, run through WSL
//! interop) and `wasm` (compile check) steps; dependents never trigger those targets' downloads.
//!
//! The wgpu-native release is fetched per target through lazy `build.zig.zon` dependencies:
//! native targets link its static library; wasm32 only borrows its `webgpu.h` (calls become
//! extern imports for the JS shim).
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const m = createWgz(b, target, optimize) orelse return;
    b.modules.put(b.allocator, b.dupe("wgz"), m) catch @panic("OOM");

    // Dev-only steps: skip when consumed as a dependency.
    if (b.pkg_hash.len != 0) return;

    const run_tests = b.addRunArtifact(b.addTest(.{ .root_module = m }));
    b.step("test", "Run unit and headless GPU tests on the build target").dependOn(&run_tests.step);

    addCoverageStep(b, "wgz", createWgz(b, target, .Debug) orelse return, null);

    // x86_64-windows-gnu test binary, run directly from WSL through Windows interop so the
    // tests exercise D3D12 / the real GPU.
    const win_target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    if (createWgz(b, win_target, optimize)) |wm| {
        const run_win = b.addRunArtifact(b.addTest(.{ .root_module = wm }));
        b.step("test-windows", "Cross-compile the tests for x86_64-windows and run them via WSL interop").dependOn(&run_win.step);

        // Interactive Win32 demo: `zig build demo-win32 -- [seconds] [--inject]`.
        const demo = b.addExecutable(.{
            .name = "wgz_demo_win32",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/demo_win32.zig"),
                .target = win_target,
                .optimize = optimize,
                .imports = &.{.{ .name = "wgz", .module = wm }},
            }),
        });
        const run_demo = b.addRunArtifact(demo);
        if (b.args) |args| run_demo.addArgs(args);
        b.step("demo-win32", "Run the Win32 window demo (x86_64-windows via WSL interop)").dependOn(&run_demo.step);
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
        b.step("wasm", "Compile the wasm32-freestanding build").dependOn(&b.addInstallArtifact(wasm, .{}).step);

        addWebSteps(b, wasm_target, optimize, wm);
    }
}

/// Builds the `wgz` module for `target`. Returns null while a lazy dependency is still being fetched.
pub fn createWgz(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) ?*std.Build.Module {
    const t = target.result;
    const is_wasm = t.cpu.arch == .wasm32;
    const dep_name: []const u8 = blk: {
        if (is_wasm) break :blk "wgpu_linux_x86_64"; // header only
        if (t.abi.isAndroid()) switch (t.cpu.arch) {
            .aarch64 => break :blk "wgpu_android_aarch64",
            .x86_64 => break :blk "wgpu_android_x86_64",
            else => {},
        };
        if (t.cpu.arch == .x86_64 and !t.abi.isAndroid()) switch (t.os.tag) {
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
        // Android has no bundled libc; the headers need only compiler builtins, and the real sysroot
        // reaches the final link through the consumer's `--libc` file (see native/a2map/build.zig).
        .link_libc = !is_wasm and !t.abi.isAndroid(),
    });
    tc.addIncludePath(dep.path("include"));
    if (t.abi.isAndroid()) {
        // translate-c has no `--libc` file, so it gets the NDK bionic headers directly. Same NDK lookup
        // as native/a2map/build.zig (`$A2MAP_ANDROID_NDK`, else the pinned default).
        const sysroot = androidSysroot(b);
        tc.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sysroot, "usr", "include" }) });
        tc.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sysroot, "usr", "include", androidTriple(t.cpu.arch) }) });
    }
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
        if (t.abi.isAndroid()) {
            // Bionic system libraries (logcat, ANativeWindow, dlopen for libvulkan, libm). Zig's library
            // search ignores the `--libc` crt_dir, so link the NDK's per-API stubs by path.
            const lib_dir = b.pathJoin(&.{ androidSysroot(b), "usr", "lib", androidTriple(t.cpu.arch), b.fmt("{d}", .{t.os.version_range.linux.android}) });
            for ([_][]const u8{ "liblog.so", "libandroid.so", "libdl.so", "libm.so" }) |lib| {
                m.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ lib_dir, lib }) });
            }
        }
        if (t.os.tag == .windows) {
            for ([_][]const u8{ "d3dcompiler_47", "ws2_32", "userenv", "bcrypt", "ntdll", "opengl32", "gdi32", "user32", "kernel32", "advapi32", "ole32", "oleaut32", "propsys", "shell32" }) |lib| m.linkSystemLibrary(lib, .{});
        }
    }
    return m;
}

/// NDK sysroot for Android builds: `$A2MAP_ANDROID_NDK` (the NDK root), else the pinned r27c under `C:\tools`. Public so consumers
/// (native/a2map) share the one lookup through `@import("wgz")`.
pub fn androidSysroot(b: *std.Build) []const u8 {
    const default_ndk = if (@import("builtin").os.tag == .windows) "C:\\tools\\android-ndk-r27c" else "/mnt/c/tools/android-ndk-r27c";
    const ndk = b.graph.environ_map.get("A2MAP_ANDROID_NDK") orelse default_ndk;
    return b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt", "windows-x86_64", "sysroot" });
}

fn androidTriple(arch: std.Target.Cpu.Arch) []const u8 {
    return switch (arch) {
        .aarch64 => "aarch64-linux-android",
        .x86_64 => "x86_64-linux-android",
        else => unreachable,
    };
}

/// Wasm executables shared by the web steps: the shim needs the function table (callbacks) and
/// every `export fn` (rdynamic).
fn webExe(b: *std.Build, name: []const u8, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, wgz_mod: *std.Build.Module) *std.Build.Step.Compile {
    const exe = b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(root),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "wgz", .module = wgz_mod }},
        }),
    });
    exe.entry = .disabled;
    exe.rdynamic = true;
    exe.export_table = true;
    return exe;
}

/// `web-demo`: installs demo.wasm, wgz.js, wgz_enums.js and index.html into `zig-out/web-demo/`.
/// `web-coverage`: builds a wasm importing every wgpu* function wgz can call and runs
/// `web/check_imports.py` over it against `web/wgz.js` (needs python3).
fn addWebSteps(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, wgz_mod: *std.Build.Module) void {
    const demo = webExe(b, "demo", "web/demo/main.zig", target, optimize, wgz_mod);
    const web_demo = b.step("web-demo", "Build the browser demo into zig-out/web-demo (serve it with python3 -m http.server)");
    const dir: std.Build.InstallDir = .{ .custom = "web-demo" };
    web_demo.dependOn(&b.addInstallFileWithDir(demo.getEmittedBin(), dir, "demo.wasm").step);
    for ([_][]const u8{ "web/wgz.js", "web/wgz_enums.js", "web/demo/index.html" }) |f| {
        web_demo.dependOn(&b.addInstallFileWithDir(b.path(f), dir, std.fs.path.basename(f)).step);
    }

    const cov = webExe(b, "wgz_coverage", "src/web/api_coverage.zig", target, optimize, wgz_mod);
    const check = b.addSystemCommand(&.{ "python3", "web/check_imports.py" });
    check.addFileArg(cov.getEmittedBin());
    check.addFileArg(b.path("web/wgz.js"));
    const web_cov = b.step("web-coverage", "Verify the JS shim defines every wgpu* import wgz can use");
    web_cov.dependOn(&check.step);
    web_demo.dependOn(&check.step);
}

/// `coverage` step: builds the Debug test exe and runs it under kcov (line coverage from DWARF),
/// restricted to this package's `src`. Output goes to `-Dcoverage-out` (default
/// `$HOME/.cache/a2-coverage/<lib>`), never into the repo. Driven by `run/native-coverage.sh`.
fn addCoverageStep(b: *std.Build, lib: []const u8, m: *std.Build.Module, cwd: ?std.Build.LazyPath) void {
    const out_opt = b.option([]const u8, "coverage-out", "Directory kcov writes the `coverage` step output to");
    const out = out_opt orelse b.fmt("{s}/.cache/a2-coverage/{s}", .{ b.graph.environ_map.get("HOME") orelse ".", lib });
    const exe = b.addTest(.{ .root_module = m, .use_llvm = true });
    const kcov = b.addSystemCommand(&.{"kcov"});
    kcov.addPrefixedDirectoryArg("--include-path=", b.path("src"));
    kcov.addArg("--exclude-pattern=_tests.zig");
    kcov.addArg(out);
    kcov.addArtifactArg(exe);
    if (cwd) |c| kcov.setCwd(c);
    b.step("coverage", "Run the Debug tests under kcov (line coverage of src)").dependOn(&kcov.step);
}
