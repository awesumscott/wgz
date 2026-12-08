//! wgz build. Exposes the `wgz` module (target-dependent) to path-dependents. When wgz is the
//! root package it also offers `test` (host), `test-windows` (cross-compiled, run through WSL
//! interop) and `wasm` (compile check) steps; dependents never trigger those targets' downloads.
//!
//! Native targets implement webgpu.h with the Zig port under `src/port/` (Vulkan, and D3D12 on Windows, both loaded at runtime:
//! `docs/design/d3d12-backend.md`) or with the pinned wgpu-native release, whose static library is fetched per target through lazy
//! `build.zig.zon` dependencies only when a build picks it. The port and wasm32 take their headers from source packages (wasm32's
//! calls become extern imports for the JS shim). The C headers are translated by the `translate_c` package.
//!
//! Option `-Dgpu-impl=port|wgpu_native` picks what implements webgpu.h on native targets (see `GpuImpl`). Unset, each target takes
//! its default (`GpuImpl.default`): the port on Windows, Linux and Android (from Android 12; older devices need `wgpu_native`);
//! any other OS is a configure error. wgpu-native stays opt-in as wgz's oracle (the acid references, the naga tool, `native-test`,
//! `spirv-native-test`, the coverage legs, `test-windows` on D3D12) and for machines the port does not serve yet, on the targets a
//! release is pinned for (`hasWgpuNative`); elsewhere `test` runs without the oracle legs. Web builds ignore it: the browser
//! implements it (`Impl`).
//!
//! Option `-Dport-validation=true|false` (port builds; default: on in Debug and ReleaseSafe, off otherwise) keeps or drops the port's
//! runtime validation that wgz's own suites already prove (see `docs/design/vulkan-backend.md`, "Validation and errors").
//!
//! Option `-Dgpu-backends=vulkan|d3d12|vulkan,d3d12` (port builds; default `vulkan,d3d12` on Windows, `vulkan` elsewhere) names
//! the port's backends compiled in (`GpuBackends`); a build without one holds none of its code or shader payloads. `d3d12` needs
//! a Windows target: on any other native target it is a configure error.
//!
//! Option `-Dshader-format=auto|wgsl|spirv` (default auto) picks what a shader module is made from (see `ShaderFormat`): `auto` is
//! the payloads of the port's backends (SPIR-V for Vulkan, DXIL for D3D12), WGSL elsewhere. Consumers build their shaders with
//! `shaderModule`, which reads the format back from the `wgz` module they link.
//!
//! Option `-Dinput_only=true` (default false) publishes only the `wgz_input` module and configures nothing else, so a dependent that
//! wants wgz's input without the GPU (fetched by URL, where the `src/input` package is not reachable by path) fetches none of wgz's
//! dependencies; they are all lazy for that reason. A program takes `wgz_input` from the one wgz dependency it also takes `wgz` from.
//!
//! Option `-Dandroid-ndk=<NDK root>` (default: the pinned r27c under `C:\tools`) names the NDK for Android
//! targets. It is a build option rather than an environment read so the configure cache keys on it.
//!
//! `-Dgpu-impl`, `-Dgpu-backends`, `-Dport-validation`, `-Dshader-format` and `-Dandroid-ndk` are declared in one place, `options` (`Options`). A
//! dependent passes `depArgs(b, target, optimize)` to every wgz dependency, which declares them on its own builder and forwards
//! them all, so it names none of them and an option added here reaches it unedited.
//!
//! `test-android` runs the suite on the attached Android device or emulator over adb (`tools/android_test.zig`); options
//! `-Dandroid-platform-tools=<dir>` (where adb is) and `-Dandroid-abi=x86_64|arm64` (build one exe, not both).
//!
//! `androidApk` packages Android libraries into a signed debug APK with the SDK's build-tools (`-Dandroid-sdk`, `-Dandroid-jdk`);
//! `android-demo` builds wgz's demo APK into `zig-out/android/`, and `test-android-apk` installs it on the device and waits for
//! its log line.
const std = @import("std");

pub fn build(b: *std.Build) !void {
    // The module wgz imports, published so a dependent of wgz can take it as `wgz_dep.module("wgz_input")`.
    b.modules.put(b.allocator, b.graph.dupeString("wgz_input"), inputModule(b)) catch @panic("OOM");
    if (b.option(bool, "input_only", "Publish only the wgz_input module and fetch none of wgz's dependencies") orelse false) return;

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const opts = options(b);
    const ndk = opts.@"android-ndk";
    const android_sdk = androidSdkOption(b);
    const android_jdk = androidJdkOption(b);
    const impl = opts.@"gpu-impl";
    const validation = opts.@"port-validation";
    const shader_choice = opts.@"shader-format";
    const backends = opts.@"gpu-backends";
    const m = try createWgz(b, target, optimize, ndk, impl, backends, validation, shader_choice);
    b.modules.put(b.allocator, b.graph.dupeString("wgz"), m) catch @panic("OOM");
    const abi = m.import_table.get("shader_abi").?;
    const resolved: Impl = .resolve(impl, target.result);
    const format = resolveShaderFormat(shader_choice, resolved, .resolve(backends, target.result, resolved));
    shader_configs.put(b.allocator, b, .{ .format = format, .abi = abi, .debug_names = optimize == .debug or optimize == .safe }) catch @panic("OOM");

    // Dev-only steps: skip when consumed as a dependency.
    if (b.pkg_hash.len != 0) return;

    // The main run: the suite on the bare module, whichever implementation that is. Each other leg builds its implementation
    // explicitly, or reuses the main run when it is already that leg.
    const main_exe = testExe(b, m, resolved);
    const run_tests = b.addRunArtifact(main_exe);
    const test_step = b.step("test", "Run unit and headless GPU tests on the build target (the main run, the port-test leg and, where wgz pins wgpu-native for the target, the native-test and spirv-native-test legs)");
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&b.addRunArtifact(inputTests(b, target, optimize)).step);
    addInputConsumerTests(b, test_step, optimize);
    const check_enums = try addTools(b, test_step);
    addShaderStepTests(b, test_step, optimize, impl, shader_choice);
    // The oracle legs build wgpu-native for the target, so they exist only where wgz pins a package for it (`hasWgpuNative`);
    // elsewhere `test` runs without them and each of their steps fails naming the missing package.
    const oracle = hasWgpuNative(target.result);
    const no_oracle: *std.Build.Step = &b.addFail(b.fmt("{s}: the wgpu-native legs (native-test, spirv-native-test, wgsl-naga, wgsl-oracle, coverage, acid-baseline) cannot build for this target", .{noWgpuNative(b, target.result)})).step;
    // The whole suite on wgpu-native with its shaders as WGSL (naga compiles them).
    const native_test = b.step("native-test", "Run the unit and headless GPU tests on wgpu-native with WGSL shaders");
    // The whole suite with every shader as our SPIR-V, on wgpu-native (docs/design/spirv-emitter.md, "Execution testing").
    const spirv_native = b.step("spirv-native-test", "Run the unit and headless GPU tests with every shader as the emitter's SPIR-V, on wgpu-native");
    for ([_]*std.Build.Step{ native_test, spirv_native }, [_]ShaderFormat{ .wgsl, .spirv }, [_]ShaderFormatChoice{ .wgsl, .spirv }) |leg, leg_format, leg_choice| {
        if (!oracle) {
            leg.dependOn(no_oracle);
            continue;
        }
        if (resolved == .wgpu_native and format == leg_format) {
            leg.dependOn(&run_tests.step);
        } else {
            leg.dependOn(&b.addRunArtifact(testExe(b, try createWgz(b, target, optimize, ndk, .wgpu_native, null, validation, leg_choice), .wgpu_native)).step);
        }
        test_step.dependOn(leg);
    }
    // naga is wgpu-native's compiler, so its oracle tool links wgpu-native whatever `-Dgpu-impl` says.
    const naga_wgz = if (!oracle) null else if (resolved == .wgpu_native) m else try createWgz(b, target, optimize, ndk, .wgpu_native, null, validation, shader_choice);
    try addWgsl(b, test_step, target, naga_wgz, no_oracle);
    // spirv-val over the emitter's output, in a module of its own so the wgz module never links C++.
    const spirv_val = try spirvValTests(b);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = spirv_val })).step);
    // DXC's validator over the DXIL emitter's containers, on the hosts DXC ships a Linux build for.
    const dxil_val = b.step("dxil-val", "Run DXC's validator over the DXIL containers (x86_64 Linux hosts; part of test there)");
    const dxil_val_mod: ?*std.Build.Module = if (b.graph.host.result.cpu.arch == .x86_64 and b.graph.host.result.os.tag == .linux) try dxilValTests(b) else null;
    if (dxil_val_mod) |mod| {
        dxil_val.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);
        test_step.dependOn(dxil_val);
    } else dxil_val.dependOn(&b.addFail("dxil-val needs an x86_64 Linux host: DXC's release has no other Linux build").step);

    // The port's own tests (export types against the header, the Vulkan-free cores) run on every `zig build test`, whatever -Dgpu-impl is.
    const port_unit = b.step("port-unit", "Run the port's own unit tests (Vulkan-free cores, the fake driver and, if present, the system loader)");
    // Under the port's runner (a child per test, so `panics "...": ` tests can die), without the wgz suite's skip list.
    const port_unit_exe = b.addTest(.{ .root_module = try createStandalonePort(b, target, optimize, ndk, validation), .test_runner = portRunner(b) });
    const run_port_unit = b.addRunArtifact(port_unit_exe);
    run_port_unit.addArg("--no-skips");
    port_unit.dependOn(&run_port_unit.step);
    test_step.dependOn(port_unit);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = hostTool(b, "src/port/skips.zig", &.{}) })).step);
    // This file's own tests (the per-target defaults).
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = hostTool(b, "build.zig", &.{}) })).step);

    addCoverageStep(b, if (oracle) .{
        .wgz = try createWgz(b, target, .debug, ndk, .wgpu_native, null, validation, .wgsl),
        .wgz_spirv = try createWgz(b, target, .debug, ndk, .wgpu_native, null, validation, .spirv),
        .port_wgz = try createWgz(b, target, .debug, ndk, .port, null, validation, .auto),
        .port_unit = try createStandalonePort(b, target, .debug, ndk, validation),
        .skips = hostTool(b, "src/port/skips.zig", &.{}),
        .spirv_val = spirv_val,
        .dxil_val = dxil_val_mod,
        .input = inputTests(b, target, .debug).root_module,
    } else null, no_oracle);

    const acid_baseline = b.step("acid-baseline", "Rewrite src/acid/ref/*.png from wgpu-native on lavapipe (review by eye, then commit)");
    if (oracle) {
        // Rewrites the acid references from wgpu-native on lavapipe. Explicit and separate: no test run ever writes them. Its own
        // wgpu-native module with WGSL shaders, whatever `-Dgpu-impl` and `-Dshader-format` say.
        const baseline = b.addExecutable(.{
            .name = "acid_baseline",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/acid_baseline.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "wgz", .module = try createWgz(b, target, optimize, ndk, .wgpu_native, null, validation, .wgsl) }},
            }),
        });
        const run_baseline = b.addRunArtifact(baseline);
        run_baseline.addArg("src/acid/ref");
        run_baseline.setCwd(b.path("."));
        run_baseline.has_side_effects = true;
        acid_baseline.dependOn(&run_baseline.step);
    } else {
        acid_baseline.dependOn(no_oracle);
    }

    // x86_64-windows-gnu test binaries, run directly from WSL through Windows interop so the tests exercise the real GPU. A port
    // build runs the suite once per leg (`windowsLegs`): Vulkan on the GPU, D3D12 on the GPU, D3D12 on WARP, and the differential
    // leg, which compares the two backends on the GPU; `-Dgpu-impl=wgpu_native` runs it once, on wgpu-native's D3D12.
    const win_target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    {
        const wm = try createWgz(b, win_target, optimize, ndk, impl, backends, validation, shader_choice);
        const win_impl: Impl = .resolve(impl, win_target.result);
        const test_windows = b.step("test-windows", "Cross-compile the tests for x86_64-windows and run them via WSL interop (on the port, once per backend leg: test-windows-<leg>)");
        if (win_impl == .port) {
            const exe = testExe(b, wm, win_impl);
            for (windowsLegs(.resolve(backends, win_target.result, win_impl))) |leg| {
                const run = b.addRunArtifact(if (leg.differential) b.addTest(.{ .root_module = wm, .test_runner = portRunner(b), .filters = &.{"differential: "} }) else exe);
                windowsEnv(b, run, &.{ .{ "WGZ_TEST_ADAPTER", leg.name }, .{ "WGZ_D3D12_DEBUG", "1" } });
                const step = b.step(b.fmt("test-windows-{s}", .{leg.name}), leg.description);
                step.dependOn(&run.step);
                test_windows.dependOn(step);
            }
            // Injected touch goes through the desktop's real input stack (the test window must be uncovered and the machine idle),
            // so it is a step of its own, not part of `test-windows`: run it when Win32 input code changes and at an arc's gate.
            const input_leg = windowsLegs(.resolve(backends, win_target.result, win_impl))[0];
            const run_input = b.addRunArtifact(b.addTest(.{ .root_module = wm, .test_runner = portRunner(b), .filters = &.{"injected touch: "} }));
            windowsEnv(b, run_input, &.{ .{ "WGZ_TEST_ADAPTER", input_leg.name }, .{ "WGZ_INPUT_TESTS", "1" } });
            b.step("test-windows-input", "Run the injected-touch tests on the real desktop (x86_64-windows via WSL interop; the test window must be uncovered and the machine left alone); not part of test-windows").dependOn(&run_input.step);
        } else test_windows.dependOn(&b.addRunArtifact(testExe(b, wm, win_impl)).step);
        test_windows.dependOn(&b.addRunArtifact(inputTests(b, win_target, optimize)).step);
        // The port's own tests on Windows, both backends compiled in: the fake suites as on Linux, and the tests that need the
        // system's D3D12 (WARP and the GPU, the struct layouts) with the debug layer on, so an error it reports fails the test.
        const run_port_unit_win = b.addRunArtifact(b.addTest(.{ .root_module = try createStandalonePort(b, win_target, optimize, ndk, validation), .test_runner = portRunner(b) }));
        run_port_unit_win.addArg("--no-skips");
        windowsEnv(b, run_port_unit_win, &.{.{ "WGZ_D3D12_DEBUG", "1" }});
        addBackendConsumerTests(b, test_windows, optimize);
        const port_unit_windows = b.step("port-unit-windows", "Cross-compile the port's unit tests for x86_64-windows and run them via WSL interop (the D3D12 backend on WARP and the GPU, debug layer on); part of test-windows");
        port_unit_windows.dependOn(&run_port_unit_win.step);
        test_windows.dependOn(port_unit_windows);

        // Interactive Win32 demo: `zig build demo-win32 -- [seconds] [--inject] [--vulkan|--d3d12] [--warp]`. Without a backend
        // flag the port chooses per machine. `WGZ_D3D12_DEBUG` and `WGZ_VK_VALIDATION`, when set, reach it.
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
        var forwarded: [2][2][]const u8 = undefined;
        var n_forwarded: usize = 0;
        for ([_][]const u8{ "WGZ_D3D12_DEBUG", "WGZ_VK_VALIDATION" }) |name| if (b.graph.environ_map.get(name)) |v| {
            forwarded[n_forwarded] = .{ name, v };
            n_forwarded += 1;
        };
        windowsEnv(b, run_demo, forwarded[0..n_forwarded]);
        run_demo.addPassthruArgs();
        b.step("demo-win32", "Run the Win32 window demo (x86_64-windows via WSL interop)").dependOn(&run_demo.step);
    }

    // Interactive Linux demo: `zig build demo-linux -- [seconds] [--inject]` (needs `DISPLAY`; Linux hosts only).
    if (target.result.os.tag == .linux and !target.result.abi.isAndroid()) {
        const demo = b.addExecutable(.{
            .name = "wgz_demo_linux",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/demo_linux.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "wgz", .module = m }},
            }),
        });
        const run_demo = b.addRunArtifact(demo);
        run_demo.addPassthruArgs();
        b.step("demo-linux", "Run the X11 window demo on DISPLAY (Xvfb, a desktop or WSLg)").dependOn(&run_demo.step);
    }

    // The test exe built against the Zig port. Host: run (`port-test`, and part of `test`, so the skip list stays true and a
    // missing or mistyped export fails the fast loop; the exe is the one `port-link` linked before, so the run is all it adds).
    // In a port build `port-test` names the main run. Windows: only linked here; running it is `test-windows` in a port build.
    const port_test = b.step("port-test", "Run the tests against the Zig webgpu.h port on the host; tests it cannot run yet are skipped by name (src/port/skips.zig)");
    const port_link = b.step("port-link", "Link the test exe against the Zig webgpu.h port for the host (also run, see port-test) and x86_64-windows");
    const port_exe = if (resolved == .port) main_exe else testExe(b, try createWgz(b, target, optimize, ndk, .port, null, validation, .auto), .port);
    const run_port = if (resolved == .port) run_tests else b.addRunArtifact(port_exe); // the main run when it is already the port
    port_test.dependOn(&run_port.step);
    // The port's suite and its unit tests again with every Vulkan device on the 1.1 path (`WGZ_VK_FORCE_1_1`, test builds only;
    // docs/design/android.md, "Vulkan 1.1 path"): lavapipe and the fake, as a Vulkan 1.1 device would run them. Each runs after
    // its 1.3 run, so the two never share the X server or the GPU.
    const port_1_1 = b.step("port-test-1-1", "Run the port tests and the port's unit tests with every Vulkan device on the 1.1 path (WGZ_VK_FORCE_1_1=1)");
    for ([_]*std.Build.Step.Compile{ port_exe, port_unit_exe }, [_]*std.Build.Step.Run{ run_port, run_port_unit }) |exe, after| {
        const run = b.addRunArtifact(exe);
        if (exe == port_unit_exe) run.addArg("--no-skips");
        run.setEnvironmentVariable("WGZ_VK_FORCE_1_1", "1");
        run.step.dependOn(&after.step);
        port_1_1.dependOn(&run.step);
    }
    test_step.dependOn(port_1_1);
    port_link.dependOn(port_test);
    // Runs the skipped tests too, to find entries that can come off the list (it reports the ones that pass).
    const try_skipped = b.addRunArtifact(testExe(b, try createWgz(b, target, optimize, ndk, .port, null, validation, .auto), .port));
    try_skipped.addArg("--try-skipped");
    b.step("port-try-skipped", "Run the port tests including the skipped ones; those that pass are reported as removable from src/port/skips.zig").dependOn(&try_skipped.step);
    port_link.dependOn(&testExe(b, try createWgz(b, win_target, optimize, ndk, .port, null, validation, .auto), .port).step);
    // Compile-only port builds for targets the host cannot run, so a cast that is fine on x86_64 but not on aarch64 (alignment) or
    // a missing platform branch fails here: Android arm64 (the NDK is a build option) and Linux and Windows arm64, which have no
    // wgpu-native package at all.
    for ([_]std.Target.Query{
        .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .android, .android_api_level = 29 },
        .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .gnu },
        .{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu },
    }) |q| {
        port_link.dependOn(&testExe(b, try createWgz(b, b.resolveTargetQuery(q), optimize, ndk, .port, null, validation, .auto), .port).step);
    }
    test_step.dependOn(port_link);
    test_step.dependOn(try androidImportsCheck(b, optimize, ndk, validation));
    addConfigureChecks(b, test_step);

    // The suite on an Android device or emulator over adb (docs/design/android.md, "Tests"): the test exe for each ABI asked for,
    // run by `tools/android_test.zig` on the first ABI of the device's own list that there is an exe for.
    {
        const run_android = b.addRunArtifact(b.addExecutable(.{ .name = "android_test", .root_module = hostTool(b, "tools/android_test.zig", &.{}) }));
        const platform_tools = b.option([]const u8, "android-platform-tools", "Directory holding adb (default: the pinned SDK's platform-tools under C:\\tools, else PATH)");
        if (platform_tools) |dir| run_android.addArgs(&.{ "--platform-tools", dir });
        const only = b.option(AndroidAbi, "android-abi", "The ABI test-android builds for (default: both; the device picks)");
        for ([_]AndroidAbi{ .x86_64, .arm64 }) |android_abi| {
            if (only != null and only.? != android_abi) continue;
            const at = b.resolveTargetQuery(android_abi.query());
            const exe = testExe(b, try createWgz(b, at, optimize, ndk, impl, null, validation, shader_choice), .resolve(impl, at.result));
            exe.setLibCFile(androidLibcFile(b, ndk, at));
            run_android.addArgs(&.{ "--exe", @tagName(android_abi) });
            run_android.addFileArg(exe.getEmittedBin());
        }
        run_android.has_side_effects = true; // the device is not an input the cache can see
        b.step("test-android", "Run the tests on the attached Android device or emulator over adb (-Dandroid-abi, -Dandroid-platform-tools)").dependOn(&run_android.step);

        // The packaging demo (`src/demo_android.zig`): one library per ABI in a debug APK.
        var demo_libs: [2]*std.Build.Step.Compile = undefined;
        for ([_]AndroidAbi{ .x86_64, .arm64 }, &demo_libs) |android_abi, *lib| {
            const at = b.resolveTargetQuery(android_abi.apkQuery(.resolve(impl, b.resolveTargetQuery(android_abi.query()).result)));
            lib.* = b.addLibrary(.{ .name = "wgz_demo", .linkage = .dynamic, .root_module = b.createModule(.{
                .root_source_file = b.path("src/demo_android.zig"),
                .target = at,
                .optimize = optimize,
                .imports = &.{.{ .name = "wgz", .module = try createWgz(b, at, optimize, ndk, impl, null, validation, shader_choice) }},
            }) });
            lib.*.setLibCFile(androidLibcFile(b, ndk, at));
        }
        // The demo with text input, and the same libraries packaged without it (`dev.wgz.demo.plain`), which holds no dex.
        const demo_apk = apkFor(b, b, .{ .name = "wgz_demo", .package = "dev.wgz.demo", .libs = &demo_libs, .sdk = android_sdk, .jdk = android_jdk, .text_input = true });
        const plain_apk = apkFor(b, b, .{ .name = "wgz_demo", .package = "dev.wgz.demo.plain", .libs = &demo_libs, .sdk = android_sdk, .jdk = android_jdk });
        b.step("android-demo", "Build the Android demo APK into zig-out/android (-Dandroid-sdk, -Dandroid-jdk)").dependOn(&b.addInstallFile(demo_apk, "android/wgz_demo.apk").step);
        const run_apk = b.addRunArtifact(b.addExecutable(.{ .name = "android_test", .root_module = hostTool(b, "tools/android_test.zig", &.{}) }));
        if (platform_tools) |dir| run_apk.addArgs(&.{ "--platform-tools", dir });
        run_apk.addArg("--apk");
        run_apk.addFileArg(plain_apk);
        run_apk.addArgs(&.{ "dev.wgz.demo.plain", "wgz_demo", "native side up" });
        run_apk.addArg("--dex");
        run_apk.addFileArg(plain_apk);
        run_apk.addArgs(&.{ "no", "--dex" });
        run_apk.addFileArg(demo_apk);
        run_apk.addArg("yes");
        run_apk.has_side_effects = true;
        b.step("test-android-apk", "Check the demo APKs' dex (none without text input), install the one without and wait for its log line").dependOn(&run_apk.step);
        const run_window = b.addRunArtifact(b.addExecutable(.{ .name = "android_test", .root_module = hostTool(b, "tools/android_test.zig", &.{}) }));
        if (platform_tools) |dir| run_window.addArgs(&.{ "--platform-tools", dir });
        run_window.addArg("--window");
        run_window.addFileArg(demo_apk);
        run_window.addArgs(&.{ "dev.wgz.demo", "wgz_demo", "--ime" });
        run_window.addFileArg(testImeApk(b, android_sdk, android_jdk));
        run_window.has_side_effects = true;
        b.step("test-android-window", "Drive the Android demo through HOME and back, wm size, a rotation, pointer, key and IME input, checking its log and screenshots").dependOn(&run_window.step);
    }

    // Zig side for wasm32-freestanding: compiles only, no wgpu-native.
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    {
        const wm = try createWgz(b, wasm_target, optimize, ndk, null, null, validation, shader_choice);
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

        port_link.dependOn(addWebSteps(b, wasm_target, optimize, wm, check_enums));
    }
}

/// A run of the test suite on Windows on the port (`test-windows-<name>`).
const WindowsLeg = struct {
    /// `WGZ_TEST_ADAPTER`'s value, which `src/headless.zig`'s `choice` reads, and the step's suffix.
    name: []const u8,
    description: []const u8,
    /// Only the tests that compare two backends (`differential: `), built into an exe of their own.
    differential: bool = false,
};

/// The legs of `test-windows` for a port with the backends `set`: each backend on the GPU, D3D12 on WARP, and, with both, the
/// differential leg (`docs/design/d3d12-backend.md`, "Testing").
fn windowsLegs(set: Backends) []const WindowsLeg {
    const vk: WindowsLeg = .{ .name = "vulkan", .description = "Run the tests on the port's Vulkan on the GPU (x86_64-windows via WSL interop)" };
    const dx: WindowsLeg = .{ .name = "d3d12", .description = "Run the tests on the port's D3D12 on the GPU, debug layer on (x86_64-windows via WSL interop)" };
    const warp: WindowsLeg = .{ .name = "warp", .description = "Run the tests on the port's D3D12 on WARP, debug layer on (x86_64-windows via WSL interop)" };
    const diff: WindowsLeg = .{ .name = "differential", .description = "Render every acid scene and run every exec case through Vulkan and through D3D12 on the GPU, and compare (x86_64-windows via WSL interop)", .differential = true };
    if (set.vulkan and set.d3d12) return &.{ vk, dx, warp, diff };
    return if (set.d3d12) &.{ dx, warp } else &.{vk};
}

test "windowsLegs: a leg per backend on the GPU, WARP with D3D12, the differential leg with both" {
    const names = struct {
        fn of(legs: []const WindowsLeg, buf: []u8) []const u8 {
            var w: std.Io.Writer = .fixed(buf);
            for (legs) |l| w.print("{s} ", .{l.name}) catch unreachable;
            return w.buffered();
        }
    };
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("vulkan d3d12 warp differential ", names.of(windowsLegs(.both), &buf));
    try std.testing.expectEqualStrings("d3d12 warp ", names.of(windowsLegs(.{ .vulkan = false, .d3d12 = true }), &buf));
    try std.testing.expectEqualStrings("vulkan ", names.of(windowsLegs(.{ .vulkan = true, .d3d12 = false }), &buf));
    try std.testing.expect(windowsLegs(.both)[3].differential);
}

/// Sets each `{ name, value }` of `vars` on `run`, a Windows exe started through WSL interop, and names them in `WSLENV`, without
/// which WSL passes none of them to a Windows process.
fn windowsEnv(b: *std.Build, run: *std.Build.Step.Run, vars: []const [2][]const u8) void {
    var wslenv: []const u8 = std.mem.trimEnd(u8, b.graph.environ_map.get("WSLENV") orelse "", ":");
    for (vars) |v| {
        run.setEnvironmentVariable(v[0], v[1]);
        wslenv = if (wslenv.len == 0) v[0] else b.fmt("{s}:{s}", .{ wslenv, v[0] });
    }
    if (vars.len != 0) run.setEnvironmentVariable("WSLENV", wslenv);
}

/// The `wgz_input` module (`src/input/`, a package of its own with no dependencies). wgz imports it rather than compiling its files
/// into the wgz module, so a program that takes both gets one instance of each type.
fn inputModule(b: *std.Build) *std.Build.Module {
    return b.dependency("wgz_input", .{}).module("wgz_input");
}

/// The test exe of `src/input/input.zig` for `target`. Its tests are not in wgz's test exe, which runs only its root module's tests.
fn inputTests(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) *std.Build.Step.Compile {
    return b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.dependency("wgz_input", .{}).path("input.zig"),
        .target = target,
        .optimize = optimize,
    }) });
}

/// The fixture packages that take `wgz_input` without wgz, each built by a nested `zig build test` that, like the shader consumer's,
/// reads files the cache cannot see and so always runs:
/// - `tests/input_consumer` names only `src/input` in its manifest; its test runs natively and compiles for x86_64-windows-gnu.
/// - `tests/input_url_consumer` names the wgz root (by path, the offline stand-in for a URL) and takes `wgz_input` with
///   `-Dinput_only`. Nothing may be fetched: its package directory is a path under a file, so unpacking any package (a GPU
///   dependency, `translate_c`) fails the build, and its global cache is one of its own, since Zig unpacks a lazy package whose
///   tarball the global cache already holds whether or not the build asks for it.
fn addInputConsumerTests(b: *std.Build, test_step: *std.Build.Step, optimize: std.lang.Optimize) void {
    for ([_][]const u8{ "input_consumer", "input_url_consumer" }) |name| {
        const nested = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test" });
        nested.addArg("--cache-dir");
        nested.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, name));
        nested.addArg(b.fmt("-Doptimize={t}", .{optimize}));
        if (std.mem.eql(u8, name, "input_url_consumer")) {
            // Both relative to the fixture, the nested build's cwd. The global cache is under its gitignored `.zig-cache`: this
            // build's own cache has no configure-time path, and an environment variable takes no LazyPath.
            nested.addArgs(&.{ "--pkg-dir", "build.zig/no-fetch" });
            nested.setEnvironmentVariable("ZIG_GLOBAL_CACHE_DIR", ".zig-cache/global");
        }
        nested.setCwd(b.path(b.fmt("tests/{s}", .{name})));
        nested.has_side_effects = true;
        test_step.dependOn(&nested.step);
    }
}

/// `src/port/test_runner.zig` as a test runner.
fn portRunner(b: *std.Build) std.Build.Step.Compile.TestRunner {
    return .{ .path = b.path("src/port/test_runner.zig"), .mode = .simple };
}

/// The test exe for `m`. A port build gets `src/port/test_runner.zig`, which skips the tests `src/port/skips.zig` lists and
/// names any other test that reaches an unimplemented port function, instead of letting the first one panic the whole run.
fn testExe(b: *std.Build, m: *std.Build.Module, impl: Impl) *std.Build.Step.Compile {
    return b.addTest(.{
        .root_module = m,
        .test_runner = if (impl == .port) portRunner(b) else null,
    });
}

/// What implements webgpu.h for native targets.
pub const GpuImpl = enum {
    /// wgpu-native's prebuilt static library.
    wgpu_native,
    /// The Zig implementation under `src/port/`.
    port,

    /// What an unset `-Dgpu-impl` builds for the native target `t`: the port on Windows, Linux and Android (any arch; on Android
    /// it runs from Android 12, so an app for older devices asks for `wgpu_native`: docs/design/zig-webgpu-port.md, "Becoming the
    /// default"); null for any other OS, which has no supported implementation yet (macOS waits for Metal).
    pub fn default(t: std.Target) ?GpuImpl {
        return switch (t.os.tag) {
            .linux, .windows => .port,
            else => null,
        };
    }
};

/// The values of `-Dgpu-backends`: the port's backends compiled in (`docs/design/d3d12-backend.md`, "Selection").
pub const GpuBackends = enum {
    vulkan,
    d3d12,
    @"vulkan,d3d12",
};

/// Whether a port with D3D12 as its only backend builds: true since the D3D12 backend makes every object (B7,
/// `docs/design/d3d12-backend.md`); before, its unions in `src/port/hal.zig` had no value in such a build, and `-Dgpu-backends=d3d12`
/// built its shaders and a `wgz` module whose compilation failed saying so. A port-unit test fails when this disagrees with what
/// D3D12 makes.
const d3d12_alone_builds = true;

/// The compile error of a `wgz` module with D3D12 alone while `d3d12_alone_builds` is false.
const d3d12_alone_message = "-Dgpu-backends=d3d12: the D3D12 backend does not make every object yet, so it cannot be the port's only backend; use -Dgpu-backends=vulkan,d3d12";

/// The port's backends a build compiles in: each one's code, its translated headers and its shader payload are in the build only
/// when it is.
pub const Backends = struct {
    vulkan: bool,
    d3d12: bool,

    /// Both backends: the port's own test builds (`createStandalonePort`), which run the D3D12 backend on its fake on any OS.
    pub const both: Backends = .{ .vulkan = true, .d3d12 = true };

    /// The backends of `choice` (`-Dgpu-backends`, null when unset) for a build on `impl` for `target`: unset is `vulkan,d3d12` on
    /// Windows (the owner's ruling of 2026-12-06, `docs/design/d3d12-backend.md`, "Selection") and `vulkan` elsewhere; a build
    /// that is not the port has none. D3D12 on a native target that is not Windows is a configure error naming it.
    pub fn resolve(choice: ?GpuBackends, target: std.Target, impl: Impl) Backends {
        return resolveChecked(choice, target, impl) catch std.process.fatal(
            "wgz: -Dgpu-backends={t} for {t}-{t}: the D3D12 backend needs a Windows target",
            .{ choice.?, target.cpu.arch, target.os.tag },
        );
    }

    /// `resolve`, with the configure error as an error.
    fn resolveChecked(choice: ?GpuBackends, target: std.Target, impl: Impl) error{D3d12NeedsWindows}!Backends {
        const c: GpuBackends = choice orelse if (target.os.tag == .windows) .@"vulkan,d3d12" else .vulkan;
        const set: Backends = .{ .vulkan = c != .d3d12, .d3d12 = c != .vulkan };
        if (impl == .browser) return .{ .vulkan = false, .d3d12 = false };
        if (set.d3d12 and target.os.tag != .windows) return error.D3d12NeedsWindows;
        return if (impl == .port) set else .{ .vulkan = false, .d3d12 = false };
    }
};

test "Backends.resolve: unset is Vulkan and D3D12 on Windows, Vulkan elsewhere; D3D12 needs a Windows target; only the port has backends" {
    const linux = try std.zig.system.resolveTargetQuery(std.testing.io, .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu });
    const windows = try std.zig.system.resolveTargetQuery(std.testing.io, .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    const android = try std.zig.system.resolveTargetQuery(std.testing.io, .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .android });
    const wasm = try std.zig.system.resolveTargetQuery(std.testing.io, .{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const none: Backends = .{ .vulkan = false, .d3d12 = false };
    const vk: Backends = .{ .vulkan = true, .d3d12 = false };
    try std.testing.expectEqual(Backends.both, try Backends.resolveChecked(null, windows, .port));
    try std.testing.expectEqual(vk, try Backends.resolveChecked(null, linux, .port));
    try std.testing.expectEqual(vk, try Backends.resolveChecked(null, android, .port));
    try std.testing.expectEqual(none, try Backends.resolveChecked(null, windows, .wgpu_native));
    try std.testing.expectEqual(vk, try Backends.resolveChecked(.vulkan, windows, .port));
    try std.testing.expectEqual(Backends{ .vulkan = true, .d3d12 = false }, try Backends.resolveChecked(.vulkan, linux, .port));
    try std.testing.expectEqual(Backends{ .vulkan = false, .d3d12 = true }, try Backends.resolveChecked(.d3d12, windows, .port));
    try std.testing.expectEqual(Backends.both, try Backends.resolveChecked(.@"vulkan,d3d12", windows, .port));
    try std.testing.expectError(error.D3d12NeedsWindows, Backends.resolveChecked(.d3d12, linux, .port));
    try std.testing.expectError(error.D3d12NeedsWindows, Backends.resolveChecked(.@"vulkan,d3d12", linux, .wgpu_native));
    try std.testing.expectEqual(none, try Backends.resolveChecked(.d3d12, windows, .wgpu_native));
    try std.testing.expectEqual(none, try Backends.resolveChecked(.d3d12, wasm, .browser));
}

test "GpuImpl.default: the port on Windows, Linux and Android (any arch), nothing elsewhere" {
    const cases = [_]struct { std.Target.Query, ?GpuImpl }{
        .{ .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu }, .port },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .gnu }, .port },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }, .port },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu }, .port },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .android, .android_api_level = 31 }, .port },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .android, .android_api_level = 26 }, .port },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .macos }, null },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .macos }, null },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .freebsd }, null },
    };
    for (cases) |c| {
        const t = try std.zig.system.resolveTargetQuery(std.testing.io, c[0]);
        try std.testing.expectEqual(c[1], GpuImpl.default(t));
    }
}

test "hasWgpuNative: the pinned packages only" {
    const cases = [_]struct { std.Target.Query, bool }{
        .{ .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu }, true },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl }, true },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu }, true },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .android, .android_api_level = 26 }, true },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .android, .android_api_level = 26 }, true },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .gnu }, false },
        .{ .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .msvc }, false },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .windows, .abi = .gnu }, false },
        .{ .{ .cpu_arch = .aarch64, .os_tag = .macos }, false },
    };
    for (cases) |c| {
        const t = try std.zig.system.resolveTargetQuery(std.testing.io, c[0]);
        try std.testing.expectEqual(c[1], hasWgpuNative(t));
    }
}

test "Impl.resolve: wasm32 is the browser whatever is asked; elsewhere the choice, else the target's default" {
    const wasm = try std.zig.system.resolveTargetQuery(std.testing.io, .{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    try std.testing.expectEqual(Impl.browser, Impl.resolve(.wgpu_native, wasm));
    try std.testing.expectEqual(Impl.browser, Impl.resolve(null, wasm));
    const linux = try std.zig.system.resolveTargetQuery(std.testing.io, .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu });
    try std.testing.expectEqual(Impl.port, Impl.resolve(null, linux));
    try std.testing.expectEqual(Impl.wgpu_native, Impl.resolve(.wgpu_native, linux));
}

/// An ABI `test-android` builds the test exe for.
const AndroidAbi = enum {
    x86_64,
    arm64,

    /// The Android target of the ABI, at the API level the port's compile check uses.
    fn query(a: AndroidAbi) std.Target.Query {
        return .{ .cpu_arch = if (a == .x86_64) .x86_64 else .aarch64, .os_tag = .linux, .abi = .android, .android_api_level = 29 };
    }

    /// The target of a library an APK packages on `impl`. The APK's `minSdkVersion` is its libraries' lowest API level, so on the
    /// port it is `port_android_api`: an APK that installed below it would fail at `requestAdapter`.
    fn apkQuery(a: AndroidAbi, impl: Impl) std.Target.Query {
        var q = a.query();
        if (impl == .port) q.android_api_level = port_android_api;
        return q;
    }
};

/// The lowest Android API level the port's adapter accepts a GPU on (Android 12; `src/port/vulkan/adapter.zig`, `androidFloor`).
const port_android_api = 31;

test "AndroidAbi.apkQuery: an APK on the port starts at the port's API floor, one on wgpu-native at the compile check's" {
    for ([_]AndroidAbi{ .x86_64, .arm64 }) |a| {
        try std.testing.expectEqual(@as(?u32, port_android_api), a.apkQuery(.port).android_api_level);
        try std.testing.expectEqual(a.query().android_api_level, a.apkQuery(.wgpu_native).android_api_level);
    }
}

/// wgz's build options, which a dependent declares on its own builder (`options`) and passes on to every wgz dependency
/// (`depArgs`), so an option wgz adds reaches every dependent with no edit there. The field names are the option names.
pub const Options = struct {
    /// `-Dgpu-impl`: what implements webgpu.h on native targets; null when unset, which `createWgz` resolves per target
    /// (`GpuImpl.default`).
    @"gpu-impl": ?GpuImpl,
    /// `-Dgpu-backends`: the port's backends compiled in; null when unset, which is `vulkan` (`Backends.resolve`).
    @"gpu-backends": ?GpuBackends,
    /// `-Dport-validation`: the port's runtime validation on or off; null means the build mode's default (on in Debug and
    /// ReleaseSafe).
    @"port-validation": ?bool,
    /// `-Dshader-format`: what shader modules are made from (`ShaderFormatChoice`).
    @"shader-format": ShaderFormatChoice,
    /// `-Dandroid-ndk`: the NDK root for Android targets (default: the pinned r27c under `C:\tools`, reached as `/mnt/c/tools` from
    /// WSL). A build option rather than an environment read, so the configure cache keys on it.
    @"android-ndk": []const u8,
};

/// `options` per builder: a builder may declare an option once, and wgz's `build`, a dependent's `build` and its helpers may all ask.
var declared_options: std.AutoArrayHashMapUnmanaged(*std.Build, Options) = .empty;

/// Declares wgz's options (`Options`) on `b` the first time it is asked for `b`, and returns their values; later calls return the
/// same values. A dependent's own code reads them here too (`.@"android-ndk"` for its Android libc file, say).
pub fn options(b: *std.Build) Options {
    if (declared_options.get(b)) |o| return o;
    const default_ndk = if (b.graph.host.result.os.tag == .windows) "C:\\tools\\android-ndk-r27c" else "/mnt/c/tools/android-ndk-r27c";
    const o: Options = .{
        .@"gpu-impl" = b.option(GpuImpl, "gpu-impl", "webgpu.h implementation on native targets: the Zig port or wgpu_native (default: port on Windows, Linux and Android)"),
        .@"gpu-backends" = b.option(GpuBackends, "gpu-backends", "The port's backends: vulkan, d3d12 or vulkan,d3d12 (default: vulkan,d3d12 on Windows, vulkan elsewhere; d3d12 on Windows targets only)"),
        .@"port-validation" = b.option(bool, "port-validation", "Port runtime validation on/off (default: on in Debug and ReleaseSafe, off in ReleaseFast and ReleaseSmall)"),
        .@"shader-format" = b.option(ShaderFormatChoice, "shader-format", "What shader modules are made from: auto (default), wgsl or spirv") orelse .auto,
        .@"android-ndk" = b.option([]const u8, "android-ndk", "Android NDK root (default: the pinned r27c under C:\\tools)") orelse default_ndk,
    };
    declared_options.put(b.allocator, b, o) catch @panic("OOM");
    return o;
}

/// The arguments of a wgz dependency (`b.dependency`, `dependencyModule`, `shaderModule`, `androidApk`): the target, the build
/// mode and every field of `Options`.
pub const DepArgs = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    @"gpu-impl": ?GpuImpl,
    @"gpu-backends": ?GpuBackends,
    @"port-validation": ?bool,
    @"shader-format": ShaderFormatChoice,
    @"android-ndk": []const u8,
};

/// The arguments of a wgz dependency built for `target` and `optimize` with `b`'s wgz options (`options`). Equal arguments give
/// the same dependency instance, so two packages that both pass `depArgs` for a target (a dependent and a package it depends on
/// that depends on wgz too) share one wgz module.
pub fn depArgs(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) DepArgs {
    var args: DepArgs = undefined;
    args.target = target;
    args.optimize = optimize;
    const o = options(b);
    inline for (comptime std.meta.fieldNames(Options)) |name| @field(args, name) = @field(o, name);
    return args;
}

test "DepArgs is the target, the build mode and every option" {
    try std.testing.expectEqual(std.meta.fieldNames(Options).len + 2, std.meta.fieldNames(DepArgs).len);
    inline for (comptime std.meta.fieldNames(Options)) |name| {
        try std.testing.expect(@FieldType(DepArgs, name) == @FieldType(Options, name));
    }
}

/// What the port module imports.
pub const PortImports = struct {
    /// The translated webgpu.h (and wgpu.h), the same module wgz uses.
    c: *std.Build.Module,
    /// `src/fault.zig`, shared with wgz so the fault globals are one set.
    fault: *std.Build.Module,
    /// `wgz_options`.
    options: *std.Build.Module,
    /// `src/port/shader_abi.zig`, the module wgz and the generated shader modules share, whose reflection structs the port reads.
    abi: *std.Build.Module,
    /// The backends compiled in; `createPort` translates the headers of each (`translateVulkan`, `translateD3d12`) and no other's.
    backends: Backends,
    /// Whether this is the port's own test build (`createStandalonePort`), which runs the D3D12 suites (`port_backends.unit_tests`).
    unit_tests: bool = false,
};

/// The Zig webgpu.h port for `target`. Its exports replace libwgpu_native; wgz imports it as `wgz_port` (see `createWgz`). The
/// generated `port_backends` tells `src/port/hal.zig` which backends `imports.backends` compiles in.
pub fn createPort(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, imports: PortImports) !*std.Build.Module {
    const backends = b.addOptions();
    backends.addOption(bool, "vulkan", imports.backends.vulkan);
    backends.addOption(bool, "d3d12", imports.backends.d3d12);
    backends.addOption(bool, "d3d12_alone", d3d12_alone_builds);
    backends.addOption(bool, "unit_tests", imports.unit_tests);
    const m = b.createModule(.{
        .root_source_file = b.path("src/port/port.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "c", .module = imports.c },
            .{ .name = "fault", .module = imports.fault },
            .{ .name = "wgz_options", .module = imports.options },
            .{ .name = "shader_abi", .module = imports.abi },
            .{ .name = "port_backends", .module = backends.createModule() },
        },
    });
    if (imports.backends.vulkan) m.addImport("vk_c", try translateVulkan(b, target, optimize));
    if (imports.backends.d3d12) m.addImport("d3d12_c", try translateD3d12(b, target, optimize));
    // The port's own shaders (the indirect pre-pass), compiled for its backends as a consumer's set is.
    const own: ShaderConfig = .{ .format = .ofBackends(imports.backends), .abi = imports.abi, .debug_names = false };
    m.addImport("port_shaders", shaderSetModule(b, b, own, .{ .root = b.path("src/port/internal_shaders.zig") }));
    return m;
}

/// The port with freshly built inputs and both backends whatever the target, for its own test steps (which run whatever
/// `-Dgpu-impl` is): off Windows the D3D12 backend runs on its fake. Its tests also import `d3d12_test_shaders`.
fn createStandalonePort(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, ndk: []const u8, validation: ?bool) !*std.Build.Module {
    const c_mod = try translateWebgpu(b, target, optimize, ndk);
    const format = resolveShaderFormat(.auto, .port, .both);
    const options_mod = optionsModule(b, .port, format, validation, optimize);
    const abi = b.createModule(.{
        .root_source_file = b.path("src/port/shader_abi.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "wgz_options", .module = options_mod }, .{ .name = "c", .module = c_mod } },
    });
    const m = try createPort(b, target, optimize, .{ .c = c_mod, .fault = faultModule(b, target, optimize), .options = options_mod, .abi = abi, .backends = .both, .unit_tests = true });
    // The D3D12 fake reads DXIL containers with the emitter's code, as a module of its own: a `wgz` test build has those files in its
    // root module, and a file belongs to one module.
    m.addImport("wgsl", b.createModule(.{ .root_source_file = b.path("src/port/wgsl/wgsl.zig"), .target = target, .optimize = optimize }));
    // The compute shaders of the D3D12 backend's tests, compiled as a consumer's set is (SPIR-V and DXIL).
    m.addImport("d3d12_test_shaders", shaderSetModule(b, b, .{ .format = format, .abi = abi, .debug_names = true }, .{ .root = b.path("src/port/d3d12/fixtures/shaders.zig") }));
    return m;
}

/// `src/fault.zig` as a module: wgz and the port import the same one, so the globals and `builtin.is_test` are shared.
fn faultModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path("src/fault.zig"), .target = target, .optimize = optimize });
}

/// What implements webgpu.h in a built `wgz` module, which it reports as `gpu.impl`: the native choice (`GpuImpl`), or the browser.
pub const Impl = enum {
    /// wgpu-native's prebuilt static library.
    wgpu_native,
    /// The Zig implementation under `src/port/`.
    port,
    /// The browser's WebGPU, through `web/wgz.js` (every wasm32 build).
    browser,

    /// What a build of `impl` (`-Dgpu-impl`, null when unset) for `target` runs on: the browser on wasm32, `impl` or the target's
    /// default elsewhere. A target with neither (`GpuImpl.default` is null) is a configure error naming it.
    pub fn resolve(impl: ?GpuImpl, target: std.Target) Impl {
        if (target.cpu.arch == .wasm32) return .browser;
        const native = impl orelse GpuImpl.default(target) orelse std.process.fatal(
            "wgz: {t}-{t} has no supported webgpu.h implementation yet (the port runs on Windows, Linux and Android)",
            .{ target.cpu.arch, target.os.tag },
        );
        return switch (native) {
            .wgpu_native => .wgpu_native,
            .port => .port,
        };
    }
};

/// `wgz_options`: `gpu_impl`, `shader_format`, `port_validation` (`validation`, or on in Debug and ReleaseSafe) and `own_tests`,
/// true only in wgz's own build (not as a dependency), whose test executables force the Vulkan 1.1 path (`abi.own_test_build`).
fn optionsModule(b: *std.Build, impl: Impl, shader_format: ShaderFormat, validation: ?bool, optimize: std.lang.Optimize) *std.Build.Module {
    const opts = b.addOptions();
    opts.addOption(bool, "own_tests", b.pkg_hash.len == 0);
    opts.addOption(Impl, "gpu_impl", impl);
    opts.addOption(ShaderFormat, "shader_format", shader_format);
    opts.addOption(bool, "port_validation", validation orelse (optimize == .debug or optimize == .safe));
    return opts.createModule();
}

/// `webgpu.h` from webgpu-headers and, `with_wgpu`, `wgpu.h` from the wgpu-native tag, both source packages (byte-identical to the
/// release zip's copies), laid out as `webgpu/webgpu.h` and `webgpu/wgpu.h` for `src/c/wgz_c.h`. wasm and the enum generator, which
/// see the standard header alone, take only `webgpu.h`.
fn sourceHeaders(b: *std.Build, with_wgpu: bool) !std.Build.LazyPath {
    const webgpu = try b.dependencyLazy("webgpu_headers", .{});
    const files = b.addWriteFiles();
    _ = files.addCopyFile(webgpu.path("webgpu.h"), "webgpu/webgpu.h");
    if (with_wgpu) _ = files.addCopyFile((try b.dependencyLazy("wgpu_native_src", .{})).path("ffi/wgpu.h"), "webgpu/wgpu.h");
    return files.getDirectory();
}

/// The `spirv_grammar` module: `core` and `glsl` are the text of SPIRV-Headers' `spirv.core.grammar.json` and
/// `extinst.glsl.std.450.grammar.json` (pinned lazy dependency `spirv_headers`, read as data only), for the grammar test of
/// `src/port/wgsl/spirv/spec.zig`.
fn spirvGrammar(b: *std.Build) !*std.Build.Module {
    if (spirv_grammar_cache) |m| return m;
    const headers = try b.dependencyLazy("spirv_headers", .{});
    const files = b.addWriteFiles();
    _ = files.addCopyFile(headers.path("include/spirv/unified1/spirv.core.grammar.json"), "core.json");
    _ = files.addCopyFile(headers.path("include/spirv/unified1/extinst.glsl.std.450.grammar.json"), "glsl.json");
    const root = files.add("grammar.zig", "pub const core = @embedFile(\"core.json\");\npub const glsl = @embedFile(\"glsl.json\");\n");
    const m = b.createModule(.{ .root_source_file = root });
    spirv_grammar_cache = m;
    return m;
}

/// Set by the first `spirvGrammar` call, like `wgsl_cases_cache`.
var spirv_grammar_cache: ?*std.Build.Module = null;

/// The `.cpp` files of `SPIRV_SOURCES` in SPIRV-Tools' `source/CMakeLists.txt` at the pinned tag, relative to `source/`: the core
/// library (assembler, disassembler, grammar tables) and the validator. `util/timer.cpp` is left out: CMake adds it only with
/// `SPIRV_TIMER_ENABLED`, which serves the optimizer's profiling.
const spirv_tools_sources = [_][]const u8{
    "util/bit_vector.cpp",                    "util/parse_number.cpp",            "util/string_utils.cpp",
    "assembly_grammar.cpp",                   "binary.cpp",                       "diagnostic.cpp",
    "disassemble.cpp",                        "ext_inst.cpp",                     "extensions.cpp",
    "libspirv.cpp",                           "name_mapper.cpp",                  "opcode.cpp",
    "operand.cpp",                            "parsed_operand.cpp",               "print.cpp",
    "software_version.cpp",                   "spirv_endian.cpp",                 "spirv_fuzzer_options.cpp",
    "spirv_optimizer_options.cpp",            "spirv_reducer_options.cpp",        "spirv_target_env.cpp",
    "spirv_validator_options.cpp",            "table.cpp",                        "table2.cpp",
    "text.cpp",                               "text_handler.cpp",                 "to_string.cpp",
    "val/validate.cpp",                       "val/validate_adjacency.cpp",       "val/validate_annotation.cpp",
    "val/validate_arithmetics.cpp",           "val/validate_atomics.cpp",         "val/validate_barriers.cpp",
    "val/validate_bitwise.cpp",               "val/validate_builtins.cpp",        "val/validate_capability.cpp",
    "val/validate_cfg.cpp",                   "val/validate_composites.cpp",      "val/validate_constants.cpp",
    "val/validate_conversion.cpp",            "val/validate_debug.cpp",           "val/validate_decorations.cpp",
    "val/validate_derivatives.cpp",           "val/validate_dot_product.cpp",     "val/validate_extensions.cpp",
    "val/validate_execution_limitations.cpp", "val/validate_explicit_layout.cpp", "val/validate_function.cpp",
    "val/validate_graph.cpp",                 "val/validate_group.cpp",           "val/validate_id.cpp",
    "val/validate_image.cpp",                 "val/validate_interfaces.cpp",      "val/validate_instruction.cpp",
    "val/validate_layout.cpp",                "val/validate_literals.cpp",        "val/validate_logicals.cpp",
    "val/validate_logical_pointers.cpp",      "val/validate_memory.cpp",          "val/validate_memory_semantics.cpp",
    "val/validate_mesh_shading.cpp",          "val/validate_misc.cpp",            "val/validate_mode_setting.cpp",
    "val/validate_non_uniform.cpp",           "val/validate_pipe.cpp",            "val/validate_primitives.cpp",
    "val/validate_ray_query.cpp",             "val/validate_ray_tracing.cpp",     "val/validate_ray_tracing_reorder.cpp",
    "val/validate_scopes.cpp",                "val/validate_small_type_uses.cpp", "val/validate_tensor_layout.cpp",
    "val/validate_tensor.cpp",                "val/validate_type.cpp",            "val/validate_invalid_type.cpp",
    "val/basic_block.cpp",                    "val/construct.cpp",                "val/function.cpp",
    "val/instruction.cpp",                    "val/validation_state.cpp",
};

/// The `--extinst=<prefix>,<grammar>` arguments `source/CMakeLists.txt` passes `utils/ggt.py`, in its order; the grammars are
/// SPIRV-Headers' `include/spirv/unified1/extinst.<name>.grammar.json`.
const spirv_tools_extinsts = [_]struct { prefix: []const u8, name: []const u8 }{
    .{ .prefix = "", .name = "glsl.std.450" },
    .{ .prefix = "", .name = "opencl.std.100" },
    .{ .prefix = "CLDEBUG100_", .name = "opencl.debuginfo.100" },
    .{ .prefix = "SHDEBUG100_", .name = "nonsemantic.shader.debuginfo" },
    .{ .prefix = "", .name = "spv-amd-shader-explicit-vertex-parameter" },
    .{ .prefix = "", .name = "spv-amd-shader-trinary-minmax" },
    .{ .prefix = "", .name = "spv-amd-gcn-shader" },
    .{ .prefix = "", .name = "spv-amd-shader-ballot" },
    .{ .prefix = "", .name = "debuginfo" },
    .{ .prefix = "", .name = "nonsemantic.clspvreflection" },
    .{ .prefix = "", .name = "nonsemantic.vkspreflection" },
    .{ .prefix = "TOSA_", .name = "tosa.001000.1" },
    .{ .prefix = "", .name = "arm.motion-engine.100" },
    .{ .prefix = "", .name = "nonsemantic.graph.debuginfo" },
    .{ .prefix = "", .name = "arm.experimental-ml-operations" },
    .{ .prefix = "", .name = "nonsemantic.debugprintf" },
};

/// SPIRV-Tools built from source for wgz's own dev steps (docs/design/spirv-emitter.md, "Validating the output"): `lib`, a host
/// static library (C++17, libc++) of the core and the validator, and `c`, its `libspirv.h` translated. Consumers never reach this.
const SpirvTools = struct { lib: *std.Build.Step.Compile, c: *std.Build.Module };

/// Set by the first `spirvTools` call, like `wgsl_cases_cache`.
var spirv_tools_cache: ?SpirvTools = null;

/// Builds `SpirvTools` from the lazy `spirv_tools` and `spirv_headers` packages. The generated tables come from upstream's own
/// Python scripts with the arguments of the pinned `source/CMakeLists.txt`; without `python3` on the PATH the step that looks for
/// it fails, naming it.
fn spirvTools(b: *std.Build) !SpirvTools {
    if (spirv_tools_cache) |s| return s;
    const tools = try b.dependencyLazy("spirv_tools", .{});
    const headers = try b.dependencyLazy("spirv_headers", .{});
    const python = b.findProgramLazy(.{ .names = &.{"python3"} });
    const grammars = headers.path("include/spirv/unified1");
    const gen = b.addWriteFiles();

    const ggt = spirvToolsGenerator(b, python, tools, "ggt.py");
    _ = gen.addCopyFile(ggt.addPrefixedOutputFileArg("--core-tables-body-output=", "core_tables_body.inc"), "core_tables_body.inc");
    _ = gen.addCopyFile(ggt.addPrefixedOutputFileArg("--core-tables-header-output=", "core_tables_header.inc"), "core_tables_header.inc");
    ggt.addPrefixedFileArg("--spirv-core-grammar=", grammars.path(b, "spirv.core.grammar.json"));
    for (spirv_tools_extinsts) |e| {
        ggt.addPrefixedFileArg(b.fmt("--extinst={s},", .{e.prefix}), grammars.path(b, b.fmt("extinst.{s}.grammar.json", .{e.name})));
    }

    const registry = spirvToolsGenerator(b, python, tools, "generate_registry_tables.py");
    registry.addPrefixedFileArg("--xml=", headers.path("include/spirv/spir-v.xml"));
    _ = gen.addCopyFile(registry.addPrefixedOutputFileArg("--generator-output=", "generators.inc"), "generators.inc");

    const version = spirvToolsGenerator(b, python, tools, "update_build_version.py");
    version.addFileArg(tools.path("CHANGES"));
    _ = gen.addCopyFile(version.addOutputFileArg("build-version.inc"), "build-version.inc");
    // The package sits inside this repository's tree, so the script's `git describe` would describe wgz; pin the text instead.
    version.setEnvironmentVariable("FORCED_BUILD_VERSION_DESCRIPTION", "built by wgz from the pinned release tarball");

    for ([_][2][]const u8{ .{ "DebugInfo", "debuginfo" }, .{ "OpenCLDebugInfo100", "opencl.debuginfo.100" } }) |h| {
        const lang = spirvToolsGenerator(b, python, tools, "generate_language_headers.py");
        lang.addPrefixedFileArg("--extinst-grammar=", grammars.path(b, b.fmt("extinst.{s}.grammar.json", .{h[1]})));
        const name = b.fmt("{s}.h", .{h[0]});
        _ = gen.addCopyFile(lang.addPrefixedOutputFileArg("--extinst-output-path=", name), name);
    }

    const mod = b.createModule(.{ .target = b.graph.host, .optimize = .fast, .link_libcpp = true });
    // spvtools_default_compile_options of the top-level CMakeLists, for clang. Linux needs no platform define at this tag.
    mod.addCSourceFiles(.{ .root = tools.path("source"), .files = &spirv_tools_sources, .flags = &.{ "-std=c++17", "-fno-exceptions", "-fno-rtti", "-ftemplate-depth=1024" } });
    for ([_]std.Build.LazyPath{ tools.path(""), tools.path("include"), gen.getDirectory(), headers.path("include") }) |p| mod.addIncludePath(p);
    const lib = b.addLibrary(.{ .name = "spirv_tools", .linkage = .static, .root_module = mod });

    // Lazy, so an `input_only` build never fetches it; null (and marked needed) until the build system has.
    const translate_c = b.lazyImport(@This(), "translate_c") orelse return error.LazyDependencyNeeded;
    const tc: translate_c.Translator = .init(b.dependency("translate_c", .{}), .{
        .c_source_file = tools.path("include/spirv-tools/libspirv.h"),
        .target = b.graph.host,
        .optimize = .debug,
        .link_libc = true,
    });
    const s: SpirvTools = .{ .lib = lib, .c = tc.mod };
    spirv_tools_cache = s;
    return s;
}

/// A run of SPIRV-Tools' `utils/<script>` under `python`. `-B` keeps it from writing `__pycache__` into the package, and `-E -s`
/// from reading the environment's Python settings and the user's site packages.
fn spirvToolsGenerator(b: *std.Build, python: std.Build.LazyPath, tools: *std.Build.Dependency, script: []const u8) *std.Build.Step.Run {
    const run = std.Build.Step.Run.create(b, b.fmt("SPIRV-Tools {s}", .{script}));
    run.addFileArg(python);
    run.addArgs(&.{ "-B", "-E", "-s" });
    run.addFileArg(tools.path(b.fmt("utils/{s}", .{script})));
    return run;
}

/// webgpu.h plus wgpu.h translated from the source header packages (a native target), for the port.
fn translateWebgpu(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, ndk: []const u8) !*std.Build.Module {
    // Lazy, so an `input_only` build never fetches it; null (and marked needed) until the build system has.
    const translate_c = b.lazyImport(@This(), "translate_c") orelse return error.LazyDependencyNeeded;
    const tc = webgpuTranslator(translate_c, b, target, optimize, ndk);
    tc.addIncludePath(try sourceHeaders(b, true));
    tc.defineCMacro("WGZ_NATIVE", "1");
    return tc.mod;
}

/// The translation of `src/c/wgz_c.h`; the caller adds the include path of whichever header packages it uses.
fn webgpuTranslator(comptime translate_c: type, b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, ndk: []const u8) translate_c.Translator {
    const t = target.result;
    const is_wasm = t.cpu.arch == .wasm32;
    // Android has no bundled libc: translate-c reads the same NDK libc file the final link uses.
    return .init(b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/c/wgz_c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = !is_wasm,
        .libc_file = if (t.abi.isAndroid()) androidLibcFile(b, ndk, target) else null,
        // Zero-default every C struct field (the package's default is none, unlike 0.16's built-in translate-c):
        // gpu.zig builds descriptors as `.{ .label = … }` and relies on nextInChain/timestampWrites/… defaulting to null/0.
        .default_init = true,
    });
}

/// `vulkan_core.h` of the pinned Vulkan-Headers without prototypes (the loader is opened at runtime).
fn translateVulkan(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) !*std.Build.Module {
    const headers = try b.dependencyLazy("vulkan_headers", .{});
    // Lazy, so an `input_only` build never fetches it; null (and marked needed) until the build system has.
    const translate_c = b.lazyImport(@This(), "translate_c") orelse return error.LazyDependencyNeeded;
    const tc: translate_c.Translator = .init(b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/c/vk_c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = false,
        .default_init = true,
    });
    tc.addIncludePath(headers.path("include"));
    return tc.mod;
}

/// Zig's bundled mingw-w64 `d3d12.h`, `dxgi1_6.h` and `d3d12sdklayers.h` (`src/c/d3d12_c.h`), translated for x86_64 Windows (or
/// `target` itself when it is Windows) and compiled for `target`: on another OS the backend and its fake meet in the same module,
/// whose layouts differ from Windows' and agree with each other (`docs/design/d3d12-backend.md`, "Device, adapters and surfaces").
/// Nothing links against D3D12: the port loads `d3d12.dll` and `dxgi.dll` at runtime.
fn translateD3d12(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) !*std.Build.Module {
    // Lazy, so an `input_only` build never fetches it; null (and marked needed) until the build system has.
    const translate_c = b.lazyImport(@This(), "translate_c") orelse return error.LazyDependencyNeeded;
    const windows = if (target.result.os.tag == .windows) target else b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    const dep = b.dependency("translate_c", .{});
    const tc: translate_c.Translator = .init(dep, .{
        .c_source_file = b.path("src/c/d3d12_c.h"),
        .target = windows,
        .optimize = .debug,
        .link_libc = true,
        .default_init = true,
    });
    return b.createModule(.{
        .root_source_file = tc.output_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "c_builtins", .module = dep.module("c_builtins") }, .{ .name = "helpers", .module = dep.module("helpers") } },
    });
}

/// What a shader module is made from in a build (docs/design/spirv-emitter.md).
pub const ShaderFormat = enum {
    /// WGSL text, handed to wgpu-native or the browser as is.
    wgsl,
    /// SPIR-V compiled at build time (the port's Vulkan backend, or wgpu-native with `-Dshader-format=spirv`).
    spirv,
    /// DXIL containers compiled at build time (the port's D3D12 backend alone).
    dxil,
    /// Both payloads (a port with both backends), with one reflection.
    spirv_dxil,

    /// The compiled payloads a port with `backends` takes: SPIR-V for Vulkan, DXIL for D3D12.
    fn ofBackends(backends: Backends) ShaderFormat {
        if (backends.vulkan and backends.d3d12) return .spirv_dxil;
        return if (backends.d3d12) .dxil else .spirv;
    }
};

/// The values of `-Dshader-format`.
pub const ShaderFormatChoice = enum {
    /// `spirv` for a port build and `wgsl` otherwise.
    auto,
    wgsl,
    spirv,
};

/// The format a build with `choice` on `impl` with the port's `backends` produces: `auto` is the payloads of the port's backends
/// (`ShaderFormat.ofBackends`) and `wgsl` otherwise; a port build cannot be `wgsl` (the port takes no shader text), and `spirv`
/// names a port's Vulkan payload, so a port without Vulkan cannot be `spirv`. Browser (wasm) builds are always `wgsl`.
fn resolveShaderFormat(choice: ShaderFormatChoice, impl: Impl, backends: Backends) ShaderFormat {
    if (impl == .browser) return .wgsl;
    return switch (choice) {
        .auto => if (impl == .port) .ofBackends(backends) else .wgsl,
        .wgsl => if (impl == .port) std.process.fatal("-Dshader-format=wgsl in a port build: the port takes SPIR-V built from the shader sets, not WGSL text", .{}) else .wgsl,
        .spirv => if (impl != .port) .spirv else if (backends.vulkan) .ofBackends(backends) else std.process.fatal("-Dshader-format=spirv in a port build without Vulkan: the D3D12 backend takes DXIL", .{}),
    };
}

test "resolveShaderFormat: a port build gets the payloads of its backends" {
    const vk: Backends = .{ .vulkan = true, .d3d12 = false };
    const dx: Backends = .{ .vulkan = false, .d3d12 = true };
    try std.testing.expectEqual(ShaderFormat.spirv, resolveShaderFormat(.auto, .port, vk));
    try std.testing.expectEqual(ShaderFormat.dxil, resolveShaderFormat(.auto, .port, dx));
    try std.testing.expectEqual(ShaderFormat.spirv_dxil, resolveShaderFormat(.auto, .port, .both));
    try std.testing.expectEqual(ShaderFormat.spirv_dxil, resolveShaderFormat(.spirv, .port, .both));
    try std.testing.expectEqual(ShaderFormat.wgsl, resolveShaderFormat(.auto, .wgpu_native, .both));
    try std.testing.expectEqual(ShaderFormat.spirv, resolveShaderFormat(.spirv, .wgpu_native, dx));
    try std.testing.expectEqual(ShaderFormat.wgsl, resolveShaderFormat(.spirv, .browser, vk));
}

/// What `build` records about the `wgz` module it exports, for `shaderModule`.
const ShaderConfig = struct {
    format: ShaderFormat,
    /// The `shader_abi` module that wgz and the generated shader modules share.
    abi: *std.Build.Module,
    /// Whether generated SPIR-V keeps debug names (off for ReleaseFast and ReleaseSmall).
    debug_names: bool,
};

/// Module-level state: Zig 0.17 gives a dependent's `@import("wgz")` and the build runner the same `build.zig` struct, so what
/// `build` records here (keyed by its `*std.Build`) is what `shaderModule` finds through `Dependency.builder`.
var shader_configs: std.AutoArrayHashMapUnmanaged(*std.Build, ShaderConfig) = .empty;

/// A consumer's shader set: one Zig file whose `pub` declarations of byte-string type are the shaders. It is composed with `++`,
/// `std.fmt.comptimePrint` and `@embedFile` as in any Zig file; its import closure must build for the host (`std`, std-only files and
/// `imports`, but not `wgz`). Other `pub` declarations are ignored.
pub const ShaderSet = struct {
    /// The set's Zig file.
    root: std.Build.LazyPath,
    /// Modules the set imports, built for the host.
    imports: []const std.Build.Module.Import = &.{},
};

/// The shader dump of one set (see `src/build/shader_dump.zig`): its output directory, and the modules generated from it, one per
/// `shader_abi` module (a compilation holding two modules with the same root file fails).
const ShaderDump = struct {
    out: std.Build.LazyPath,
    /// The directories `wgsl_compile` wrote from `out`, per format, with and without debug names (the checked `wgsl` has none).
    compiled: std.EnumArray(ShaderFormat, [2]?std.Build.LazyPath) = .initFill(.{ null, null }),
    /// The display name of the set's file, which the compiler's diagnostics name.
    set_name: []const u8,
    modules: std.AutoArrayHashMapUnmanaged(*std.Build.Module, *std.Build.Module) = .empty,
};

var shader_dumps: std.StringArrayHashMapUnmanaged(*ShaderDump) = .empty;

/// Writes what identifies the file `root` names: the build root of the package it is in and its path there, so that equal files are
/// equal however they are named, and files that print alike (`LazyPath.format` drops the package) are not.
fn writeRootIdentity(w: *std.Io.Writer, root: std.Build.LazyPath) std.Io.Writer.Error!void {
    switch (root) {
        .src_path => |p| try w.print("src|{f}|{s}", .{ p.owner.root, p.sub_path }),
        .dependency => |d| try w.print("src|{f}|{s}", .{ d.dependency.builder.root, d.sub_path }),
        .generated => |g| try w.print("generated|{d}|{d}|{s}", .{ @backingInt(g.index), g.up, g.sub_path }),
        .cwd_relative => |p| try w.print("cwd|{s}", .{p}),
        .relative => |r| try w.print("{t}|{s}", .{ r.base, r.sub_path }),
    }
}

/// Runs the dump executable for `set`, once per distinct (owner, set file, imports). `owner` is the builder the steps belong to (the
/// consumer's) and `wgz_b` the one holding `src/build/shader_dump.zig`.
fn shaderDump(owner: *std.Build, wgz_b: *std.Build, set: ShaderSet) *ShaderDump {
    var key: std.Io.Writer.Allocating = .init(owner.allocator);
    key.writer.print("{*}|", .{owner}) catch @panic("OOM");
    writeRootIdentity(&key.writer, set.root) catch @panic("OOM");
    for (set.imports) |i| key.writer.print("|{s}={*}", .{ i.name, i.module }) catch @panic("OOM");
    const entry = shader_dumps.getOrPut(owner.allocator, key.written()) catch @panic("OOM");
    if (entry.found_existing) return entry.value_ptr.*;
    const set_mod = owner.createModule(.{ .root_source_file = set.root, .target = owner.graph.host, .imports = set.imports });
    const exe = owner.addExecutable(.{
        .name = "shader_dump",
        .root_module = owner.createModule(.{
            .root_source_file = wgz_b.path("src/build/shader_dump.zig"),
            .target = owner.graph.host,
            .optimize = .debug,
            .imports = &.{.{ .name = "shader_set", .module = set_mod }},
        }),
    });
    const run = owner.addRunArtifact(exe);
    const dump = owner.allocator.create(ShaderDump) catch @panic("OOM");
    dump.* = .{ .out = run.addOutputDirectoryArg("shaders"), .set_name = set.root.getDisplayName() };
    entry.value_ptr.* = dump;
    return dump;
}

/// The `wgsl_compile` executables (ReleaseSafe, host), one per builder that has shader sets.
var compile_exes: std.AutoArrayHashMapUnmanaged(*std.Build, *std.Build.Step.Compile) = .empty;

/// The directory `wgsl_compile` writes `shaders.zig` into from `dump`'s output: in a compiled format, the reflection of every shader
/// of the set with its SPIR-V words, its DXIL containers (files beside `shaders.zig`) or both; in `wgsl`, the checked text. Either
/// way every shader goes through the WGSL front end, so a set with a WGSL error fails this step with the rendered diagnostics, and
/// each shader carries what its directives require.
fn shaderCompile(owner: *std.Build, wgz_b: *std.Build, dump: *ShaderDump, format: ShaderFormat, debug_names: bool) std.Build.LazyPath {
    const slot = &dump.compiled.getPtr(format)[@intFromBool(debug_names and format != .wgsl)];
    if (slot.*) |done| return done;
    const exe = compile_exes.get(owner) orelse blk: {
        const host = owner.graph.host;
        const wgsl_mod = owner.createModule(.{ .root_source_file = wgz_b.path("src/port/wgsl/wgsl.zig"), .target = host, .optimize = .ReleaseSafe });
        const e = owner.addExecutable(.{
            .name = "wgsl_compile",
            .root_module = owner.createModule(.{
                .root_source_file = wgz_b.path("src/build/wgsl_compile.zig"),
                .target = host,
                .optimize = .ReleaseSafe,
                .imports = &.{.{ .name = "wgsl", .module = wgsl_mod }},
            }),
        });
        compile_exes.put(owner.allocator, owner, e) catch @panic("OOM");
        break :blk e;
    };
    const run = owner.addRunArtifact(exe);
    run.addArgs(&.{ "--format", @tagName(format) });
    run.addArg("--dump");
    run.addDirectoryArg(dump.out);
    run.addArg("--set");
    run.addArg(dump.set_name);
    if (format != .wgsl and !debug_names) run.addArg("--no-debug-names");
    run.addArg("--out");
    slot.* = run.addOutputDirectoryArg("compiled");
    return slot.*.?;
}

/// The module of `set`'s shaders in `cfg`'s format: one `pub const <name>: shader_abi.ShaderCode` per shader. Equal requests get
/// the same module.
fn shaderSetModule(owner: *std.Build, wgz_b: *std.Build, cfg: ShaderConfig, set: ShaderSet) *std.Build.Module {
    const dump = shaderDump(owner, wgz_b, set);
    const entry = dump.modules.getOrPut(owner.allocator, cfg.abi) catch @panic("OOM");
    const generated = shaderCompile(owner, wgz_b, dump, cfg.format, cfg.debug_names);
    if (!entry.found_existing) entry.value_ptr.* = owner.createModule(.{
        .root_source_file = generated.path(owner, "shaders.zig"),
        .target = cfg.abi.resolved_target,
        .optimize = cfg.abi.optimize,
        .imports = &.{.{ .name = "shader_abi", .module = cfg.abi }},
    });
    return entry.value_ptr.*;
}

/// The module of `set`'s shaders, in the shader format of the wgz dependency `dep_name` built with `args` (pass the same `args` as for
/// the `wgz` module: `depArgs`). A shader is `module.<name>`, a `wgz.gpu.ShaderCode` for `createShaderModule(.{ .code = … })`.
/// Propagates `error.LazyDependencyNeeded` like `dependencyModule`.
pub fn shaderModule(b: *std.Build, dep_name: []const u8, args: anytype, set: ShaderSet) !*std.Build.Module {
    const dep = try b.dependencyLazy(dep_name, args);
    if (b.graph.needed_lazy_dependencies.count() != 0) return error.LazyDependencyNeeded;
    const cfg = shader_configs.get(dep.builder) orelse @panic("wgz: shaderModule found no shader configuration for the wgz dependency; wgz's `build` records it, so is this build.zig a copy of wgz's?");
    return shaderSetModule(b, dep.builder, cfg, set);
}

/// The lazy dependency holding the pinned wgpu-native build for the native target `t`, or null when wgz pins none for it.
fn wgpuNativeDepName(t: std.Target) ?[]const u8 {
    if (t.abi.isAndroid()) return switch (t.cpu.arch) {
        .aarch64 => "wgpu_android_aarch64",
        .x86_64 => "wgpu_android_x86_64",
        else => null,
    };
    if (t.cpu.arch != .x86_64) return null;
    return switch (t.os.tag) {
        .linux => "wgpu_linux_x86_64",
        .windows => if (t.abi == .gnu) "wgpu_windows_x86_64_gnu" else null,
        else => null,
    };
}

/// Whether wgz pins a wgpu-native build for the native target `t`, so wgpu-native builds (the oracle legs) exist for it.
fn hasWgpuNative(t: std.Target) bool {
    return wgpuNativeDepName(t) != null;
}

/// The message of a wgpu-native build for a target `hasWgpuNative` rejects.
fn noWgpuNative(b: *std.Build, t: std.Target) []const u8 {
    return b.fmt("wgz: no pinned wgpu-native build for {t}-{t}-{t}", .{ t.cpu.arch, t.os.tag, t.abi });
}

/// Builds the `wgz` module for `target`. `ndk` is the NDK root (`Options`), used only for Android targets.
/// `impl` picks the native webgpu.h implementation (null: the target's default, see `GpuImpl.default`; ignored for wasm); `backends`
/// is `-Dgpu-backends` (`Backends.resolve`); `validation` is `-Dport-validation` (`Options`).
/// Fails with `error.LazyDependencyNeeded` until the build system has fetched the lazy packages (wgpu-native, or the header packages).
pub fn createWgz(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, ndk: []const u8, impl: ?GpuImpl, backends: ?GpuBackends, validation: ?bool, shader_choice: ShaderFormatChoice) !*std.Build.Module {
    const t = target.result;
    const is_wasm = t.cpu.arch == .wasm32;
    const resolved: Impl = .resolve(impl, t);
    const port_backends: Backends = .resolve(backends, t, resolved);
    // Only a wgpu-native build downloads a wgpu-native package; the port and the browser take their headers from source packages.
    const dep = if (resolved == .wgpu_native)
        try b.dependencyLazy(wgpuNativeDepName(t) orelse std.process.fatal("{s}", .{noWgpuNative(b, t)}), .{})
    else
        null;

    // Lazy, so an `input_only` build never fetches it; null (and marked needed) until the build system has.
    const translate_c = b.lazyImport(@This(), "translate_c") orelse return error.LazyDependencyNeeded;
    const tc = webgpuTranslator(translate_c, b, target, optimize, ndk);
    if (dep) |d| tc.addIncludePath(d.path("include")) else tc.addIncludePath(try sourceHeaders(b, !is_wasm));
    if (is_wasm) tc.addSystemIncludePath(b.path("src/c/wasm_include")) else tc.defineCMacro("WGZ_NATIVE", "1");

    const fault_mod = faultModule(b, target, optimize);
    const shader_format = resolveShaderFormat(shader_choice, resolved, port_backends);
    const options_mod = optionsModule(b, resolved, shader_format, validation, optimize);
    const abi_mod = b.createModule(.{
        .root_source_file = b.path("src/port/shader_abi.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "wgz_options", .module = options_mod }, .{ .name = "c", .module = tc.mod } },
    });
    const m = b.createModule(.{
        .root_source_file = b.path("src/wgz.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = if (is_wasm) null else true,
        .imports = &.{
            .{ .name = "wgz_input", .module = inputModule(b) },
            .{ .name = "c", .module = tc.mod },
            .{ .name = "fault", .module = fault_mod },
            .{ .name = "wgz_options", .module = options_mod },
            .{ .name = "shader_abi", .module = abi_mod },
        },
    });
    // wgz's own shaders (src/shaders.zig), built by the same step consumers use.
    const own: ShaderConfig = .{ .format = shader_format, .abi = abi_mod, .debug_names = optimize == .debug or optimize == .safe };
    m.addImport("wgz_shaders", shaderSetModule(b, b, own, .{ .root = b.path("src/shaders.zig") }));
    // The front end's case runner (src/port/wgsl/case_tests.zig) is part of this module's tests; dependents have no such tests.
    if (b.pkg_hash.len == 0) {
        m.addImport("wgsl_cases", (try wgslCases(b)).module);
        m.addImport("wgz_shader_texts", shaderTextsModule(b));
        // Likewise the SPIR-V grammar the emitter's `spec.zig` is checked against (SPIRV-Headers, read as data).
        m.addImport("spirv_grammar", try spirvGrammar(b));
    }
    if (resolved == .port) {
        // The port exports every wgpu* symbol wgz calls (a missing one is a link error); wgz.zig imports it, so it is one
        // compilation with the tests and shares the fault module and `builtin.is_test`.
        m.addImport("wgz_port", if (!port_backends.vulkan and !d3d12_alone_builds) b.createModule(.{
            .root_source_file = b.addWriteFiles().add("port_unavailable.zig", "comptime {\n    @compileError(\"" ++ d3d12_alone_message ++ "\");\n}\n"),
        }) else try createPort(b, target, optimize, .{
            .c = tc.mod,
            .fault = fault_mod,
            .options = options_mod,
            .abi = abi_mod,
            .backends = port_backends,
        }));
        if (t.abi.isAndroid()) {
            // dlopen for libvulkan, logcat, ANativeWindow (`android.zig`); the NDK's per-API stubs by path (Zig's library search ignores
            // the `--libc` crt_dir).
            const lib_dir = b.pathJoin(&.{ androidSysroot(b, ndk), "usr", "lib", androidTriple(t.cpu.arch), b.fmt("{d}", .{t.os.version_range.linux.android}) });
            for ([_][]const u8{ "libdl.so", "liblog.so", "libandroid.so" }) |lib| m.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ lib_dir, lib }) });
        }
    } else if (dep) |d| {
        m.addObjectFile(d.path("lib/libwgpu_native.a"));
        if (t.os.tag == .linux or t.os.tag == .windows) {
            // The Rust static lib references the unwinder; Zig bundles LLVM libunwind.
            m.linkSystemLibrary("unwind", .{});
        }
        if (t.abi.isAndroid()) {
            // Bionic system libraries (logcat, ANativeWindow, dlopen for libvulkan, libm). Zig's library
            // search ignores the `--libc` crt_dir, so link the NDK's per-API stubs by path.
            const lib_dir = b.pathJoin(&.{ androidSysroot(b, ndk), "usr", "lib", androidTriple(t.cpu.arch), b.fmt("{d}", .{t.os.version_range.linux.android}) });
            for ([_][]const u8{ "liblog.so", "libandroid.so", "libdl.so", "libm.so" }) |lib| {
                m.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ lib_dir, lib }) });
            }
        }
        if (t.os.tag == .windows) {
            for ([_][]const u8{ "d3dcompiler_47", "ws2_32", "userenv", "bcrypt", "ntdll", "opengl32", "gdi32", "imm32", "user32", "kernel32", "advapi32", "ole32", "oleaut32", "propsys", "shell32" }) |lib| m.linkSystemLibrary(lib, .{});
        }
    }
    return m;
}

/// Module `mod_name` of the path dependency `dep_name` built with `args`. A dependency whose own `build` needed a lazy
/// package (wgz's wgpu-native) returns before registering its module and the build system only records the need, so this
/// propagates `error.LazyDependencyNeeded` from the dependent as `dependencyLazy` documents; the build system then fetches
/// and reruns the configuration. Shared so mapper and a2map need no copy.
pub fn dependencyModule(b: *std.Build, dep_name: []const u8, mod_name: []const u8, args: anytype) !*std.Build.Module {
    const dep = try b.dependencyLazy(dep_name, args);
    if (b.graph.needed_lazy_dependencies.count() != 0) return error.LazyDependencyNeeded;
    return dep.module(mod_name);
}

/// Declares and reads `-Dandroid-sdk`, the SDK root holding `build-tools/<version>` and `platforms/android-<n>` for `androidApk`
/// (default: the Visual Studio SDK under `C:\Program Files (x86)\Android`, reached through `/mnt/c` from WSL). `adb` and the
/// emulator may live elsewhere (`-Dandroid-platform-tools`). Called once per package.
pub fn androidSdkOption(b: *std.Build) []const u8 {
    const default_sdk = if (b.graph.host.result.os.tag == .windows) "C:\\Program Files (x86)\\Android\\android-sdk" else "/mnt/c/Program Files (x86)/Android/android-sdk";
    return b.option([]const u8, "android-sdk", "Android SDK root with build-tools and platforms (default: the Visual Studio SDK)") orelse default_sdk;
}

/// Declares and reads `-Dandroid-jdk`, the JDK whose `bin/java` runs `apksigner` and whose `keytool` makes the debug key
/// (default: Visual Studio's OpenJDK 21 under `C:\Program Files\Android`). Called once per package.
pub fn androidJdkOption(b: *std.Build) []const u8 {
    const default_jdk = if (b.graph.host.result.os.tag == .windows) "C:\\Program Files\\Android\\openjdk\\jdk-21.0.8" else "/mnt/c/Program Files/Android/openjdk/jdk-21.0.8";
    return b.option([]const u8, "android-jdk", "JDK for apksigner and keytool (default: Visual Studio's OpenJDK 21)") orelse default_jdk;
}

/// What `androidApk` packages.
pub const AndroidApk = struct {
    /// The libraries' name, `lib<name>.so`, which the manifest's `NativeActivity` loads; also the app's label.
    name: []const u8,
    /// The application id, e.g. `dev.wgz.demo`.
    package: []const u8,
    /// One dynamic library per ABI (x86_64, aarch64), built for Android. The lowest of their API levels is the APK's
    /// `minSdkVersion`. `androidApk` links them with a 16 KB max page size, which Android 15 devices need.
    libs: []const *std.Build.Step.Compile,
    /// A manifest to use instead of the generated one (`src/build/android_apk.zig`, `manifestXml`).
    manifest: ?std.Build.LazyPath = null,
    /// Packages wgz's text input view (`src/android/TextInput.java`, compiled with the JDK's `javac` and the build-tools' D8), which
    /// `android.HostWindow.setTextInput` needs; the generated manifest then says the APK has code. Without it the APK holds no
    /// dex.
    text_input: bool = false,
    /// `androidSdkOption`.
    sdk: []const u8,
    /// `androidJdkOption`.
    jdk: []const u8,
};

/// A signed debug APK of `opts.libs` from the SDK's build-tools, no Gradle: `aapt2 link` of the manifest against the newest
/// platform's `android.jar`, the libraries stored uncompressed, `zipalign -P 16`, `apksigner` with `~/.android/debug.keystore`
/// (made when missing). The step fails naming what is missing: build-tools, a platform, a JDK. `dep_name` and `args` name the
/// wgz dependency, as for `shaderModule`. Propagates `error.LazyDependencyNeeded` like `dependencyModule`.
pub fn androidApk(b: *std.Build, dep_name: []const u8, args: anytype, opts: AndroidApk) !std.Build.LazyPath {
    const dep = try b.dependencyLazy(dep_name, args);
    if (b.graph.needed_lazy_dependencies.count() != 0) return error.LazyDependencyNeeded;
    return apkFor(b, dep.builder, opts);
}

/// `androidApk` with the steps in `owner` and the packaging tool from `wgz_b`.
fn apkFor(owner: *std.Build, wgz_b: *std.Build, opts: AndroidApk) std.Build.LazyPath {
    const tool = owner.addExecutable(.{ .name = "android_apk", .root_module = owner.createModule(.{
        .root_source_file = wgz_b.path("src/build/android_apk.zig"),
        .target = owner.graph.host,
    }) });
    const run = owner.addRunArtifact(tool);
    run.addArgs(&.{ "--sdk", opts.sdk, "--jdk", opts.jdk, "--name", opts.name, "--package", opts.package });
    var min_sdk: u32 = std.math.maxInt(u32);
    for (opts.libs) |lib| {
        const t = lib.rootModuleTarget();
        if (!t.abi.isAndroid() or lib.kind != .lib or lib.linkage != .dynamic) std.debug.panic("androidApk: {s} is not an Android shared library", .{lib.name});
        min_sdk = @min(min_sdk, t.os.version_range.linux.android);
        lib.link_z_max_page_size = 16 * 1024;
        run.addArgs(&.{ "--lib", switch (t.cpu.arch) {
            .x86_64 => "x86_64",
            .aarch64 => "arm64",
            else => std.debug.panic("androidApk: no APK ABI for {t}", .{t.cpu.arch}),
        } });
        run.addFileArg(lib.getEmittedBin());
    }
    run.addArgs(&.{ "--min-sdk", owner.fmt("{d}", .{min_sdk}) });
    if (opts.manifest) |m| {
        run.addArg("--manifest");
        run.addFileArg(m);
    }
    if (opts.text_input) {
        run.addArg("--java");
        run.addFileArg(wgz_b.path("src/android/TextInput.java"));
    }
    run.addArg("--work");
    _ = run.addOutputDirectoryArg("work");
    run.addArg("--out");
    return run.addOutputFileArg(owner.fmt("{s}.apk", .{opts.name}));
}

/// The test IME (`tests/android_ime`): an input method service with no native code that `test-android-window` selects and
/// drives over broadcasts, to compose text into the demo through its `InputConnection`.
fn testImeApk(b: *std.Build, sdk: []const u8, jdk: []const u8) std.Build.LazyPath {
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "android_apk", .root_module = b.createModule(.{
        .root_source_file = b.path("src/build/android_apk.zig"),
        .target = b.graph.host,
    }) }));
    run.addArgs(&.{ "--sdk", sdk, "--jdk", jdk, "--name", "wgz_testime", "--package", "dev.wgz.testime", "--min-sdk", "29", "--manifest" });
    run.addFileArg(b.path("tests/android_ime/AndroidManifest.xml"));
    run.addArg("--res");
    run.addDirectoryArg(b.path("tests/android_ime/res"));
    run.addArg("--java");
    run.addFileArg(b.path("tests/android_ime/TestIme.java"));
    run.addArg("--work");
    _ = run.addOutputDirectoryArg("work");
    run.addArg("--out");
    return run.addOutputFileArg("wgz_testime.apk");
}

/// NDK sysroot (bionic headers and per-API stubs) under the NDK root `ndk`. Public so consumers share the one lookup through `@import("wgz")`.
pub fn androidSysroot(b: *std.Build, ndk: []const u8) []const u8 {
    return b.pathJoin(&.{ ndk, "toolchains", "llvm", "prebuilt", "windows-x86_64", "sysroot" });
}

/// Writes the `--libc` file for an Android `target` against the NDK sysroot (Zig bundles no bionic). Used for the final
/// link by every package that links Android code and for translate-c here, so the two see the same headers. 0.17 format:
/// `cc_dir` must be non-empty on Linux/Android, and `darwin_sdk_dir` is a field of its own.
pub fn androidLibcFile(b: *std.Build, ndk: []const u8, target: std.Build.ResolvedTarget) std.Build.LazyPath {
    const t = target.result;
    const triple = androidTriple(t.cpu.arch);
    return b.addWriteFiles().add(b.fmt("libc-{s}.txt", .{triple}), b.fmt(
        \\include_dir={[s]s}/usr/include
        \\sys_include_dir={[s]s}/usr/include/{[t]s}
        \\crt_dir={[s]s}/usr/lib/{[t]s}/{[l]d}
        \\msvc_lib_dir=
        \\kernel32_lib_dir=
        \\cc_dir={[s]s}/usr/lib/{[t]s}/{[l]d}
        \\darwin_sdk_dir=
        \\
    , .{ .s = androidSysroot(b, ndk), .t = triple, .l = t.os.version_range.linux.android }));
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
fn webExe(b: *std.Build, name: []const u8, root: []const u8, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, wgz_mod: *std.Build.Module) *std.Build.Step.Compile {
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
/// `tools/check_imports.zig` over it against `web/wgz.js`.
/// `web-test`: `node --test web/test/` (needs node).
/// Returns the step that checks the Zig port's exports against the same coverage wasm (also part of `web-coverage`).
fn addWebSteps(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, wgz_mod: *std.Build.Module, check_enums: *std.Build.Step) *std.Build.Step {
    const demo = webExe(b, "demo", "web/demo/main.zig", target, optimize, wgz_mod);
    const web_demo = b.step("web-demo", "Build the browser demo into zig-out/web-demo (serve it with any static file server)");
    web_demo.dependOn(check_enums);
    const dir: std.Build.InstallDir = .{ .custom = "web-demo" };
    web_demo.dependOn(&b.addInstallFileWithDir(demo.getEmittedBin(), dir, "demo.wasm").step);
    for ([_][]const u8{ "web/wgz.js", "web/wgz_enums.js", "web/demo/index.html" }) |f| {
        web_demo.dependOn(&b.addInstallFileWithDir(b.path(f), dir, std.Io.Dir.path.basename(f)).step);
    }

    const cov = webExe(b, "wgz_coverage", "src/web/api_coverage.zig", target, optimize, wgz_mod);
    const check_imports = b.addExecutable(.{ .name = "check_imports", .root_module = hostTool(b, "tools/check_imports.zig", &.{}) });
    const check = b.addRunArtifact(check_imports);
    check.addFileArg2(cov.getEmittedBin(), .{});
    check.addFileArg2(b.path("web/wgz.js"), .{});
    const web_cov = b.step("web-coverage", "Verify the JS shim defines every wgpu* import wgz can use");
    web_cov.dependOn(&check.step);
    web_demo.dependOn(&check.step);

    // The port's `pub export fn wgpu*` set and arities against the very same import list.
    const port_check = b.addRunArtifact(check_imports);
    port_check.addFileArg2(cov.getEmittedBin(), .{});
    port_check.addArg("--port");
    port_check.addFileArg2(b.path("src/port/port.zig"), .{});
    web_cov.dependOn(&port_check.step);

    // The demo supplies `demo_note` and `demo_idle_mode` itself (index.html), so that import is accepted rather than looked up in wgz.js.
    const demo_check = b.addRunArtifact(check_imports);
    demo_check.addFileArg2(demo.getEmittedBin(), .{});
    demo_check.addFileArg2(b.path("web/wgz.js"), .{});
    demo_check.addArg("demo_note");
    demo_check.addArg("demo_idle_mode");
    web_demo.dependOn(&demo_check.step);

    // The key table in wgz.js must match `input.Key`: the test compares it with the names this tool prints.
    const key_names = b.addExecutable(.{
        .name = "key_names",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/key_names.zig"),
            .target = b.graph.host,
            .imports = &.{.{ .name = "input", .module = b.createModule(.{ .root_source_file = b.path("src/input/input.zig"), .target = b.graph.host }) }},
        }),
    });
    const run_names = b.addRunArtifact(key_names);
    const names_file = run_names.captureStdOut(.{});

    const web_test = b.step("web-test", "Run the JS shim's Node tests (node --test web/test/)");
    // The runner hands the key names to `node --test web/test/` through WGZ_KEY_NAMES (plain `node --test web/test/` skips that one test).
    const node = b.addSystemCommand(&.{ "node", "web/run_tests.mjs" });
    node.addFileArg2(names_file, .{});
    node.setCwd(b.path("."));
    web_test.dependOn(&node.step);
    web_test.dependOn(check_enums);

    // Skips (exit 0, with a message) when Playwright or Chromium is missing.
    const web_smoke = b.step("web-smoke", "Run the web demo's selftests and keyboard checks in headless Chromium (needs node + playwright-core)");
    const smoke = b.addSystemCommand(&.{ "node", "tools/browser-smoke/smoke.cjs" });
    smoke.setCwd(b.path("."));
    smoke.has_side_effects = true;
    smoke.step.dependOn(web_demo);
    web_smoke.dependOn(&smoke.step);
    return &port_check.step;
}

/// The Debug modules whose tests `coverage` runs under kcov.
const CoverageModules = struct {
    /// wgz on wgpu-native with WGSL: the `native-test` leg.
    wgz: *std.Build.Module,
    /// wgz on wgpu-native with every shader as the emitter's SPIR-V (the `spirv` branch of `createShaderModule`).
    wgz_spirv: *std.Build.Module,
    /// wgz on the Zig port: the same suite on lavapipe under `src/port/test_runner.zig`, one child process per test.
    port_wgz: *std.Build.Module,
    /// The port's own unit tests (fake Vulkan driver, Vulkan-free cores).
    port_unit: *std.Build.Module,
    /// The tests of `src/port/skips.zig`, which `test_runner.zig` imports but `port_unit` does not.
    skips: *std.Build.Module,
    /// spirv-val over the emitter's output and the SPIRV-Tools wrapper (`src/port/wgsl/spirv_val_tests.zig`).
    spirv_val: *std.Build.Module,
    /// DXC's validator over the DXIL emitter's output and the shim's wrapper (`src/port/wgsl/dxil_val_tests.zig`); null on hosts
    /// DXC has no Linux build for.
    dxil_val: ?*std.Build.Module,
    /// The tests of `wgz_input` (`src/input/input.zig`), which are not in the wgz test exes.
    input: *std.Build.Module,
};

/// `coverage` step: builds the Debug test exes (`mods`) and runs each under kcov (line coverage from DWARF), restricted to this
/// package's `src`, then merges the runs into `<out>/merged` (`kcov --merge`: a line counts when any run reached it). kcov does
/// not follow a child that execs, which is how the port-mode exe runs every test, so that exe asks its runner to put the kcov
/// command before each child (`WGZ_TEST_WRAPPER`) and the children accumulate into one output directory. Output goes to the
/// required `-Dcoverage-out=<dir>`, never into the repo (without it the step fails with a message). Driven by
/// `tools/coverage.sh`, which passes it. `mods` is null for a target without wgpu-native, whose step is `no_oracle`.
fn addCoverageStep(b: *std.Build, maybe_mods: ?CoverageModules, no_oracle: *std.Build.Step) void {
    const step = b.step("coverage", "Run the Debug tests (wgpu-native with WGSL and with SPIR-V, port and port unit on both Vulkan paths, skips, spirv-val, dxil-val, input) under kcov and merge (line coverage of src)");
    const out = b.option([]const u8, "coverage-out", "Directory kcov writes the `coverage` step output to (required by the step)") orelse {
        step.dependOn(&b.addFail("coverage needs -Dcoverage-out=<dir> (tools/coverage.sh passes it)").step);
        return;
    };
    const mods = maybe_mods orelse return step.dependOn(no_oracle);
    const merge = b.addSystemCommand(&.{ "kcov", "--merge" });
    merge.has_side_effects = true;
    merge.addArg(b.fmt("{s}/merged", .{out}));
    // `force_1_1`: the run puts every Vulkan device on the 1.1 path (`port-test-1-1`).
    const runs = [_]struct { name: []const u8, mod: ?*std.Build.Module, wrapped: bool, force_1_1: bool = false }{
        .{ .name = "wgz", .mod = mods.wgz, .wrapped = false },
        .{ .name = "wgz-spirv", .mod = mods.wgz_spirv, .wrapped = false },
        .{ .name = "port", .mod = mods.port_wgz, .wrapped = true },
        .{ .name = "port-unit", .mod = mods.port_unit, .wrapped = true },
        .{ .name = "port-1-1", .mod = mods.port_wgz, .wrapped = true, .force_1_1 = true },
        .{ .name = "port-unit-1-1", .mod = mods.port_unit, .wrapped = true, .force_1_1 = true },
        .{ .name = "skips", .mod = mods.skips, .wrapped = false },
        .{ .name = "spirv-val", .mod = mods.spirv_val, .wrapped = false },
        .{ .name = "dxil-val", .mod = mods.dxil_val, .wrapped = false },
        .{ .name = "input", .mod = mods.input, .wrapped = false },
    };
    const include = "--include-path=./src"; // the build root is the run steps' cwd
    // The runner is the harness, not code under test (like the `_tests.zig` files).
    const exclude = "--exclude-pattern=_tests.zig,test_runner.zig";
    for (runs) |r| {
        const exe = b.addTest(.{
            .root_module = r.mod orelse continue,
            .use_llvm = true,
            .test_runner = if (r.wrapped) portRunner(b) else null,
        });
        const dir = b.fmt("{s}/{s}", .{ out, r.name });
        const mkdir = b.addSystemCommand(&.{ "mkdir", "-p", dir }); // kcov does not create its output directory
        mkdir.has_side_effects = true;
        const run = if (r.wrapped) b.addRunArtifact(exe) else b.addSystemCommand(&.{"kcov"});
        run.has_side_effects = true; // the point is the files kcov writes, so never a cache hit
        run.step.dependOn(&mkdir.step);
        if (r.wrapped) {
            if (r.mod == mods.port_unit) run.addArg("--no-skips");
            if (r.force_1_1) run.setEnvironmentVariable("WGZ_VK_FORCE_1_1", "1");
            run.setEnvironmentVariable("WGZ_TEST_WRAPPER", b.fmt("kcov {s} {s} {s}", .{ include, exclude, dir }));
        } else {
            run.addArgs(&.{ include, exclude, dir });
            run.addArtifactArg2(exe, .{});
        }
        merge.step.dependOn(&run.step);
        merge.addArg(dir);
    }
    step.dependOn(&merge.step);
}

/// The root module of `src/port/wgsl/spirv_val_tests.zig` (host, Debug), linked with `spirvTools`. It imports the front end as the
/// module `wgsl`, so the front end's own tests stay in the wgz test module.
fn spirvValTests(b: *std.Build) !*std.Build.Module {
    const st = try spirvTools(b);
    const m = b.createModule(.{
        .root_source_file = b.path("src/port/wgsl/spirv_val_tests.zig"),
        .target = b.graph.host,
        .link_libcpp = true,
        .imports = &.{
            .{ .name = "spirv_tools_c", .module = st.c },
            .{ .name = "wgsl", .module = hostTool(b, "src/port/wgsl/wgsl.zig", &.{}) },
            .{ .name = "wgsl_cases", .module = (try wgslCases(b)).module },
            .{ .name = "wgz_shader_texts", .module = shaderTextsModule(b) },
        },
    });
    m.linkLibrary(st.lib);
    return m;
}

/// The root module of `src/port/wgsl/dxil_val_tests.zig` (host, Debug): the C shim over DXC's `IDxcValidator`, compiled against
/// the lazy `dxc_linux_x86_64` package's headers, and `dxc_options.libdxil`, the path of the package's validator library, which
/// the shim loads with dlopen. Nothing else builds the shim or fetches the package.
fn dxilValTests(b: *std.Build) !*std.Build.Module {
    const pkg = try b.dependencyLazy("dxc_linux_x86_64", .{});
    const opts = b.addOptions();
    opts.addOptionPath("libdxil", pkg.path("lib/libdxil.so"));
    const m = b.createModule(.{
        .root_source_file = b.path("src/port/wgsl/dxil_val_tests.zig"),
        .target = b.graph.host,
        .link_libc = true,
        .link_libcpp = true,
        .imports = &.{
            .{ .name = "wgsl", .module = hostTool(b, "src/port/wgsl/wgsl.zig", &.{}) },
            .{ .name = "dxc_options", .module = opts.createModule() },
            .{ .name = "wgsl_cases", .module = (try wgslCases(b)).module },
            .{ .name = "wgz_shader_texts", .module = shaderTextsModule(b) },
        },
    });
    m.addIncludePath(pkg.path("include/dxc"));
    m.addCSourceFile(.{ .file = b.path("src/port/wgsl/dxc_validator.cpp"), .flags = &.{ "-std=c++17", "-fno-exceptions", "-fno-rtti" } });
    return m;
}

/// `wgz_shader_texts`: the composed text of each shader of wgz's own set (`texts.zig` of the shader dump), for the root package's
/// tests. The dump is the same run `wgz_shaders` is built from, so the texts are the very ones the tests create modules from.
fn shaderTextsModule(b: *std.Build) *std.Build.Module {
    const dump = shaderDump(b, b, .{ .root = b.path("src/shaders.zig") });
    return b.createModule(.{ .root_source_file = dump.out.path(b, "texts.zig"), .target = b.graph.host });
}

/// Phases of `src/port/wgsl/cases/` whose cases `zig build test` runs; each front-end slice adds its own. The other phase
/// directories hold cases for later slices: only `wgsl-oracle` looks at them, so the measured oracle verdicts are on record.
/// `exec` holds accept cases with run lines only, judged by the whole pipeline (docs/design/spirv-emitter.md, "Execution testing").
const live_phases = [_][]const u8{ "parse", "resolve", "types", "builtins", "statements", "interface", "uniformity", "lower", "exec" };

/// Files outside the cases directory that both the front end and the oracles must accept: shaders the repo ships, read
/// from their one home instead of copied (a copy can drift). Each is copied into the case set as `corpus/<basename>`.
const corpus_files = [_][]const u8{ "web/demo/demo.wgsl", "src/port/indirect_prepass.wgsl" };

const wgsl_cases_dir = "src/port/wgsl/cases";

/// The WGSL conformance case set as the build sees it: the `wgsl_cases` module (a generated `cases.zig` of `@embedFile`s) and
/// the directory holding the copies, which `wgsl-oracle` walks.
const WgslCases = struct { module: *std.Build.Module, dir: std.Build.LazyPath };

/// Set by the first `wgslCases` call; the build runs once per process, so every module that wants the cases shares one copy step.
var wgsl_cases_cache: ?WgslCases = null;

/// Enumerates `src/port/wgsl/cases/<phase>/*.wgsl` at configure time and copies them, with the corpus files, into one
/// `WriteFiles` directory beside a generated `cases.zig`, so the build cache tracks every case file. The test modules of the
/// root package import it as `wgsl_cases` (`createWgz`); dependents never see it.
fn wgslCases(b: *std.Build) !WgslCases {
    if (wgsl_cases_cache) |c| return c;
    const Entry = struct { phase: []const u8, name: []const u8, ir: bool = false };
    var entries: std.ArrayList(Entry) = .empty;
    // `<phase>/<name>.ir`: golden IR dumps, which belong to the case of that name.
    var irs: std.ArrayList([]const u8) = .empty;
    {
        const io = b.graph.io;
        var root = try b.root.openDir(io, wgsl_cases_dir, .{ .iterate = true });
        defer root.close(io);
        // A case added or removed changes the listing below, which the configure cache cannot otherwise see.
        b.dependOnDirectoryContents(b.path(wgsl_cases_dir));
        var phases = root.iterate();
        while (try phases.next(io)) |p| {
            if (p.kind != .directory) continue;
            b.dependOnDirectoryContents(b.path(b.fmt("{s}/{s}", .{ wgsl_cases_dir, p.name })));
            var dir = try root.openDir(io, p.name, .{ .iterate = true });
            defer dir.close(io);
            var files = dir.iterate();
            while (try files.next(io)) |f| {
                if (f.kind != .file) continue;
                if (std.mem.endsWith(u8, f.name, ".ir")) {
                    try irs.append(b.allocator, b.fmt("{s}/{s}", .{ p.name, f.name }));
                    continue;
                }
                if (!std.mem.endsWith(u8, f.name, ".wgsl")) continue;
                try entries.append(b.allocator, .{ .phase = b.dupe(p.name), .name = b.dupe(f.name[0 .. f.name.len - ".wgsl".len]) });
            }
        }
    }
    std.mem.sort(Entry, entries.items, {}, struct {
        fn less(_: void, x: Entry, y: Entry) bool {
            const o = std.mem.order(u8, x.phase, y.phase);
            return if (o == .eq) std.mem.lessThan(u8, x.name, y.name) else o == .lt;
        }
    }.less);

    const wf = b.addWriteFiles();
    var gen: std.Io.Writer.Allocating = .init(b.allocator);
    const w = &gen.writer;
    try w.writeAll("//! Generated by build.zig: the WGSL conformance cases.\npub const Case = struct { phase: []const u8, name: []const u8, live: bool, text: []const u8, ir: ?[]const u8 = null };\npub const Corpus = struct { name: []const u8, text: []const u8 };\npub const all = [_]Case{\n");
    for (entries.items) |e| {
        const rel = b.fmt("{s}/{s}.wgsl", .{ e.phase, e.name });
        const live = for (live_phases) |lp| {
            if (std.mem.eql(u8, lp, e.phase)) break true;
        } else false;
        try w.print("    .{{ .phase = \"{s}\", .name = \"{s}\", .live = {}, .text = @embedFile(\"{s}\")", .{ e.phase, e.name, live, rel });
        _ = wf.addCopyFile(b.path(b.fmt("{s}/{s}", .{ wgsl_cases_dir, rel })), rel);
        const ir_rel = b.fmt("{s}/{s}.ir", .{ e.phase, e.name });
        for (irs.items) |name| if (std.mem.eql(u8, name, ir_rel)) {
            try w.print(", .ir = @embedFile(\"{s}\")", .{ir_rel});
            _ = wf.addCopyFile(b.path(b.fmt("{s}/{s}", .{ wgsl_cases_dir, ir_rel })), ir_rel);
        };
        try w.writeAll(" },\n");
    }
    try w.writeAll("};\npub const corpus = [_]Corpus{\n");
    for (corpus_files) |f| {
        const base = std.Io.Dir.path.basename(f);
        const rel = b.fmt("corpus/{s}", .{base});
        try w.print("    .{{ .name = \"{s}\", .text = @embedFile(\"{s}\") }},\n", .{ base, rel });
        _ = wf.addCopyFile(b.path(f), rel);
    }
    try w.writeAll("};\n");
    const cases_zig = wf.add("cases.zig", gen.written());
    const c: WgslCases = .{ .module = b.createModule(.{ .root_source_file = cases_zig }), .dir = wf.getDirectory() };
    wgsl_cases_cache = c;
    return c;
}

/// The WGSL front end's tools (docs/design/wgsl-front-end.md, "Oracle and conformance cases"); the cases themselves run
/// inside `test` (`case_tests.zig`, imported by the wgz test modules, so they are in the coverage run too).
/// `wgsl-check -- files...` prints diagnostics. `wgsl-naga` and `wgsl-tint` (`-- files...`) print naga's and Tint's verdicts
/// as JSON lines. `wgsl-oracle [-- files...]` runs both oracles over every case (or the files) and compares them with the
/// case headers. The tools' own tests join `test_step`. naga's tool links `wgz_mod`, wgz on wgpu-native; without one (a target
/// with no wgpu-native package) its tests are left out and `wgsl-naga` and `wgsl-oracle` are `no_oracle`.
fn addWgsl(b: *std.Build, test_step: *std.Build.Step, target: std.Build.ResolvedTarget, wgz_mod: ?*std.Build.Module, no_oracle: *std.Build.Step) !void {
    const cases = try wgslCases(b);
    const wgsl_mod = hostTool(b, "src/port/wgsl/wgsl.zig", &.{});
    const wgsl_import: std.Build.Module.Import = .{ .name = "wgsl", .module = wgsl_mod };
    const check_mod = hostTool(b, "tools/wgsl_check.zig", &.{wgsl_import});
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = hostTool(b, "src/build/wgsl_compile.zig", &.{wgsl_import}) })).step);
    const check_exe = b.addExecutable(.{ .name = "wgsl_check", .root_module = check_mod });
    const oracle_mod = hostTool(b, "tools/wgsl_oracle.zig", &.{wgsl_import});
    const oracle_exe = b.addExecutable(.{ .name = "wgsl_oracle", .root_module = oracle_mod });
    for ([_]*std.Build.Module{ check_mod, oracle_mod }) |tm| {
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = tm })).step);
    }

    // Rewrites the IR goldens. Explicit and separate, like acid-baseline: no test run ever writes them.
    const golden_exe = b.addExecutable(.{ .name = "wgsl_golden", .root_module = hostTool(b, "tools/wgsl_golden.zig", &.{ wgsl_import, .{ .name = "wgz_shader_texts", .module = shaderTextsModule(b) } }) });
    const run_golden = b.addRunArtifact(golden_exe);
    run_golden.setCwd(b.path("."));
    run_golden.has_side_effects = true;
    b.step("wgsl-golden", "Rewrite the WGSL IR goldens (src/port/wgsl/golden/*.ir, cases/lower/*.ir); review the diff, then commit").dependOn(&run_golden.step);

    // The SPIR-V goldens, likewise.
    const spirv_golden_exe = b.addExecutable(.{ .name = "spirv_golden", .root_module = hostTool(b, "tools/spirv_golden.zig", &.{ wgsl_import, .{ .name = "wgz_shader_texts", .module = shaderTextsModule(b) } }) });
    const run_spirv_golden = b.addRunArtifact(spirv_golden_exe);
    run_spirv_golden.setCwd(b.path("."));
    run_spirv_golden.has_side_effects = true;
    b.step("spirv-golden", "Rewrite the SPIR-V goldens (src/port/wgsl/spirv/golden/*.spvasm); review the diff, then commit").dependOn(&run_spirv_golden.step);

    // The DXIL goldens, likewise.
    const dxil_golden_exe = b.addExecutable(.{ .name = "dxil_golden", .root_module = hostTool(b, "tools/dxil_golden.zig", &.{ wgsl_import, .{ .name = "wgz_shader_texts", .module = shaderTextsModule(b) } }) });
    const run_dxil_golden = b.addRunArtifact(dxil_golden_exe);
    run_dxil_golden.setCwd(b.path("."));
    run_dxil_golden.has_side_effects = true;
    b.step("dxil-golden", "Rewrite the DXIL goldens (src/port/wgsl/dxil/golden/*.ll); review the diff, then commit").dependOn(&run_dxil_golden.step);

    // `spirv -- files...`: the disassembly and spirv-val's verdict, through SPIRV-Tools built from source.
    const st = try spirvTools(b);
    const spirv_tools_mod = b.createModule(.{
        .root_source_file = b.path("src/port/wgsl/spirv_tools.zig"),
        .target = b.graph.host,
        .link_libcpp = true,
        .imports = &.{.{ .name = "spirv_tools_c", .module = st.c }},
    });
    spirv_tools_mod.linkLibrary(st.lib);
    const spirv_mod = hostTool(b, "tools/spirv.zig", &.{ wgsl_import, .{ .name = "spirv_tools", .module = spirv_tools_mod } });
    const spirv_tests = b.addRunArtifact(b.addTest(.{ .root_module = spirv_mod }));
    spirv_tests.setCwd(b.path(".")); // the tests read the fixtures under src/
    test_step.dependOn(&spirv_tests.step);
    const run_spirv = b.addRunArtifact(b.addExecutable(.{ .name = "spirv", .root_module = spirv_mod }));
    run_spirv.setCwd(b.path("."));
    run_spirv.addPassthruArgs();
    run_spirv.has_side_effects = true;
    b.step("spirv", "Print the SPIR-V disassembly and spirv-val's verdict for the given files (-- file.wgsl|file.spvasm...); exit 1 unless valid").dependOn(&run_spirv.step);

    const run_check = b.addRunArtifact(check_exe);
    run_check.setCwd(b.path("."));
    run_check.addPassthruArgs();
    run_check.has_side_effects = true;
    b.step("wgsl-check", "Print the WGSL front end's diagnostics for the given files (-- file.wgsl...); exit 1 on an error").dependOn(&run_check.step);

    const tint_script = "tools/browser-smoke/wgsl_tint.cjs";
    const run_tint = b.addSystemCommand(&.{ "node", tint_script });
    run_tint.setCwd(b.path("."));
    run_tint.addPassthruArgs();
    run_tint.has_side_effects = true;
    b.step("wgsl-tint", "Print Tint's verdict (headless Chromium) on the given files as JSON lines (-- file.wgsl...); skips without Playwright or Chromium").dependOn(&run_tint.step);

    const naga_step = b.step("wgsl-naga", "Print naga's verdict (wgpu-native) on the given files as JSON lines (-- file.wgsl...)");
    const oracle_step = b.step("wgsl-oracle", "Compare naga's and Tint's verdicts on every WGSL case (or the files after --) with the case headers");
    const naga_wgz = wgz_mod orelse {
        naga_step.dependOn(no_oracle);
        oracle_step.dependOn(no_oracle);
        return;
    };
    const naga_mod = b.createModule(.{
        .root_source_file = b.path("tools/wgsl_naga.zig"),
        .target = target,
        .imports = &.{.{ .name = "wgz", .module = naga_wgz }},
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = naga_mod })).step);
    const naga_exe = b.addExecutable(.{ .name = "wgsl_naga", .root_module = naga_mod });
    const run_naga = b.addRunArtifact(naga_exe);
    run_naga.setCwd(b.path("."));
    run_naga.addPassthruArgs();
    run_naga.has_side_effects = true;
    naga_step.dependOn(&run_naga.step);

    // wgsl-oracle: the comparator runs naga and Tint itself (it needs their output per file, and the files are the case set
    // unless some follow `--`). Never cached: what it measures (Chromium, wgpu-native, the adapter) is not an input the cache can see.
    const compare = b.addRunArtifact(oracle_exe);
    compare.setCwd(b.path("."));
    compare.has_side_effects = true;
    compare.addArg("--naga");
    compare.addArtifactArg(naga_exe);
    compare.addArgs(&.{ "--tint", tint_script, "--cases" });
    compare.addDirectoryArg(cases.dir);
    compare.addArg("--scratch");
    _ = compare.addOutputDirectoryArg("oracle_text");
    compare.addPassthruArgs();
    compare.stdio = .inherit;
    oracle_step.dependOn(&compare.step);
}

/// `tests/shader_consumer` built for x86_64-windows-gnu with each `-Dgpu-backends` and run through WSL interop (part of
/// `test-windows`): `vulkan` and `vulkan,d3d12` run its `test`, which asserts each payload and that the binary holds the loader of
/// each backend and no other's; `d3d12` runs `payloads` (the set alone: DXIL and no SPIR-V) and, while `d3d12_alone_builds` is
/// false, a `test` that must fail compiling the `wgz` module with `d3d12_alone_message`. The nested builds read files the cache
/// cannot see, so they always run.
fn addBackendConsumerTests(b: *std.Build, step: *std.Build.Step, optimize: std.lang.Optimize) void {
    for (std.enums.values(GpuBackends)) |backends| {
        const alone = backends == .d3d12;
        const steps: []const []const u8 = if (alone and !d3d12_alone_builds) &.{ "payloads", "test" } else &.{ "test", "payloads" };
        for (steps, 0..) |name, i| {
            const nested = b.addSystemCommand(&.{ b.graph.zig_exe, "build", name, "-Dtarget=x86_64-windows-gnu" });
            nested.addArg(b.fmt("-Dgpu-backends={t}", .{backends}));
            nested.addArg(b.fmt("-Doptimize={t}", .{optimize}));
            nested.addArg("--cache-dir");
            nested.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, b.fmt("shader_consumer_{t}", .{backends})));
            nested.setCwd(b.path("tests/shader_consumer"));
            nested.has_side_effects = true;
            if (alone and !d3d12_alone_builds and i == 1) {
                nested.expectExitCode(1);
                nested.expectStdErrMatch(d3d12_alone_message);
            }
            step.dependOn(&nested.step);
        }
    }
}

/// The shader build step's own tests: the dump tool's (on wgz's own set), and the fixture package `tests/shader_consumer`, which
/// nested `zig build`s build exactly as an external dependent would (a path dependency on this checkout, `shaderModule` calls, wgz's
/// options passed on with `depArgs`):
/// - `test` with this build's `-Doptimize` and `-Dshader-format` on the other implementation than this build's host run (wgpu-native
///   when that is the port, the port when it is wgpu-native), so a bare `zig build test` covers the consumer on both;
/// - `wasm`, and `bad-set` (which must fail with the front end's diagnostics) on the port and on wasm;
/// - `test` and `web-check` against a copy of this package holding only the tracked files of its `.paths` (what a fetch or A2's
///   vendoring sees), with no `-Dgpu-impl` (so on the port) and `-Dport-validation=false`, and with a global cache and package
///   directory of its own: it must fetch no wgpu-native release (`zig-webgpu-port.md`, "Becoming the default").
/// The nested builds read files the cache cannot see, so they always run.
fn addShaderStepTests(b: *std.Build, test_step: *std.Build.Step, optimize: std.lang.Optimize, impl: ?GpuImpl, shader_choice: ShaderFormatChoice) void {
    const set_mod = b.createModule(.{ .root_source_file = b.path("src/shaders.zig"), .target = b.graph.host });
    const dump_mod = hostTool(b, "src/build/shader_dump.zig", &.{.{ .name = "shader_set", .module = set_mod }});
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = dump_mod })).step);

    const host = b.graph.host.result;
    const other: GpuImpl = if (Impl.resolve(impl, host) == .port) .wgpu_native else .port;
    if (other == .port or hasWgpuNative(host)) {
        const nested = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test" });
        nested.addArg("--cache-dir");
        nested.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "shader_consumer"));
        nested.addArg(b.fmt("-Doptimize={t}", .{optimize}));
        nested.addArg(b.fmt("-Dgpu-impl={t}", .{other}));
        // The port takes no WGSL text, so the port leg of a `wgsl` run takes the default.
        const nested_format: ShaderFormatChoice = if (other == .port and shader_choice == .wgsl) .auto else shader_choice;
        nested.addArg(b.fmt("-Dshader-format={t}", .{nested_format}));
        nested.setCwd(b.path("tests/shader_consumer"));
        nested.has_side_effects = true;
        test_step.dependOn(&nested.step);
    }

    // The tiers set built for the browser, whose payloads `src/wasm_check.zig` asserts at comptime.
    const wasm = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "wasm" });
    wasm.addArg("--cache-dir");
    wasm.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "shader_consumer"));
    wasm.addArg(b.fmt("-Doptimize={t}", .{optimize}));
    wasm.setCwd(b.path("tests/shader_consumer"));
    wasm.has_side_effects = true;
    test_step.dependOn(&wasm.step);

    // A set with WGSL errors must fail a SPIR-V build, and a wasm build (which only checks), with the same rendered diagnostics,
    // named after the shader and the set.
    for ([_][]const []const u8{
        &.{ "-Dgpu-impl=port", "-Dshader-format=spirv" },
        &.{"-Dtarget=wasm32-freestanding"},
    }, [_][]const u8{ "shader_consumer_bad", "shader_consumer_bad_wasm" }) |args, cache| {
        const bad = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "bad-set" });
        bad.addArgs(args);
        bad.addArg("--cache-dir");
        bad.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, cache));
        bad.setCwd(b.path("tests/shader_consumer"));
        bad.has_side_effects = true;
        bad.expectExitCode(1);
        bad.expectStdErrMatch("shader 'broken' of src/bad.zig:\n");
        bad.expectStdErrMatch("broken.wgsl:1:21: error: unable to parse right side of + expression");
        bad.expectStdErrMatch("shader 'mistyped' of src/bad.zig:\n");
        bad.expectStdErrMatch("mistyped.wgsl:1:23: error: cannot convert value of type 'abstract-float' to type 'i32'");
        test_step.dependOn(&bad.step);
    }

    // The same consumer against a copy of this package holding only the tracked files of its `.paths`, so a file the build needs
    // that `.paths` misses, or that is not committed, fails here.
    const tracked = b.addSystemCommand(&.{ "git", "ls-files", "-z" });
    tracked.setCwd(b.path("."));
    tracked.has_side_effects = true; // reads the index, which the cache cannot see
    const tool = b.addExecutable(.{ .name = "package_copy", .root_module = hostTool(b, "tools/package_copy.zig", &.{}) });
    const copy = b.addRunArtifact(tool);
    copy.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "package_copy"));
    copy.addArg("--tracked");
    copy.addFileArg(tracked.captureStdOut(.{}));
    copy.addDirectoryArg(b.path("."));
    copy.addArg(".");
    copy.addDirectoryArg(b.path("tests/shader_consumer"));
    copy.addArg("tests/shader_consumer");
    copy.has_side_effects = true; // reads every listed file, which the cache cannot see
    const copied = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test", "web-check", "-Dport-validation=false" });
    copied.addArg("--cache-dir");
    copied.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "package_copy_cache"));
    copied.addArg(b.fmt("-Doptimize={t}", .{optimize}));
    // Relative to the copy's consumer, the nested build's cwd: `<cache>/package_copy/global`, beside the copy, which every run
    // rebuilds with an empty `zig-pkg`. Its own, since Zig unpacks a lazy package whose tarball the global cache holds whether or
    // not the build asks for it (see `addInputConsumerTests`).
    copied.setEnvironmentVariable("ZIG_GLOBAL_CACHE_DIR", "../../../global");
    copied.setCwd(std.Build.LazyPath.cache_root.path(b, "package_copy/pkg/tests/shader_consumer"));
    copied.has_side_effects = true;
    copied.step.dependOn(&copy.step);
    // No wgpu-native release among the packages it fetched.
    const absent = b.addRunArtifact(tool);
    absent.addArg("--absent");
    absent.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "package_copy/pkg/tests/shader_consumer/zig-pkg"));
    for (b.available_deps) |dep| {
        if (std.mem.startsWith(u8, dep[0], "wgpu_") and !std.mem.eql(u8, dep[0], "wgpu_native_src")) absent.addArg(dep[1]);
    }
    absent.has_side_effects = true;
    absent.step.dependOn(&copied.step);
    test_step.dependOn(&absent.step);
}

/// This build configured (`zig build -l`) for targets other than the host: those wgz pins no wgpu-native package for configure,
/// their oracle legs failing only when run, and a target with no supported webgpu.h implementation is a configure error naming it
/// (`Impl.resolve`).
fn addConfigureChecks(b: *std.Build, test_step: *std.Build.Step) void {
    for ([_][]const u8{ "aarch64-linux-gnu", "x86_64-windows-msvc", "aarch64-windows-gnu", "aarch64-macos" }) |triple| {
        const cfg = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "-l", b.fmt("-Dtarget={s}", .{triple}) });
        cfg.addArg("--cache-dir");
        cfg.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "configure_checks"));
        cfg.setCwd(b.path("."));
        cfg.has_side_effects = true; // configures this build.zig, which the cache cannot see
        if (std.mem.eql(u8, triple, "aarch64-macos")) {
            cfg.expectExitCode(1);
            cfg.expectStdErrMatch("wgz: aarch64-macos has no supported webgpu.h implementation yet");
        } else {
            cfg.expectExitCode(0);
        }
        test_step.dependOn(&cfg.step);
    }
    // D3D12 on a target that is not Windows.
    const d3d12_linux = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "-l", "-Dtarget=x86_64-linux-gnu", "-Dgpu-backends=d3d12" });
    d3d12_linux.addArg("--cache-dir");
    d3d12_linux.addDirectoryArg(std.Build.LazyPath.cache_root.path(b, "configure_checks"));
    d3d12_linux.setCwd(b.path("."));
    d3d12_linux.has_side_effects = true;
    d3d12_linux.expectExitCode(1);
    d3d12_linux.expectStdErrMatch("wgz: -Dgpu-backends=d3d12 for x86_64-linux: the D3D12 backend needs a Windows target");
    test_step.dependOn(&d3d12_linux.step);
}

/// A tool under `tools/` built for the host, with `imports`.
fn hostTool(b: *std.Build, file: []const u8, imports: []const std.Build.Module.Import) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path(file), .target = b.graph.host, .imports = imports });
}

/// A shared library over wgz's Android helpers on the port (`tests/android_lib`), built for Android arm64 and checked by
/// `tools/elf_imports.zig`: Android refuses at load time a library that imports a symbol none of its `DT_NEEDED` libraries defines,
/// which the link does not catch.
fn androidImportsCheck(b: *std.Build, optimize: std.lang.Optimize, ndk: []const u8, validation: ?bool) !*std.Build.Step {
    const at = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .linux, .abi = .android, .android_api_level = 29 });
    const wgz = try createWgz(b, at, optimize, ndk, .port, null, validation, .auto);
    const lib = b.addLibrary(.{ .name = "wgz_android_lib", .linkage = .dynamic, .root_module = b.createModule(.{
        .root_source_file = b.path("tests/android_lib/lib.zig"),
        .target = at,
        .optimize = optimize,
        .imports = &.{.{ .name = "wgz", .module = wgz }},
    }) });
    lib.setLibCFile(androidLibcFile(b, ndk, at));
    const check = b.addRunArtifact(b.addExecutable(.{ .name = "elf_imports", .root_module = hostTool(b, "tools/elf_imports.zig", &.{}) }));
    check.addFileArg(lib.getEmittedBin());
    check.addArg(b.pathJoin(&.{ androidSysroot(b, ndk), "usr", "lib", androidTriple(.aarch64), "29" }));
    return &check.step;
}

/// Zig tools that replace scripting: each tool's tests join `test_step`.
/// `check-style`: zig fmt and JS indentation over the tracked files. `gen-enums`: rewrites `web/wgz_enums.js` from the
/// translated `webgpu.h`. `gen-keysym`: rewrites `src/linux/keysym_table.zig` from X11's `keysymdef.h`. `check-enums`: fails when the checked-in `web/wgz_enums.js` differs from that output; returned so
/// the steps that ship or load the file can depend on it. `tools/coverage.zig` is run by `tools/coverage.sh`.
fn addTools(b: *std.Build, test_step: *std.Build.Step) !*std.Build.Step {
    // webgpu.h alone (no WGZ_NATIVE, so no wgpu.h), exactly what the wasm build sees; enum values are target independent.
    // Lazy, so an `input_only` build never fetches it; null (and marked needed) until the build system has.
    const translate_c = b.lazyImport(@This(), "translate_c") orelse return error.LazyDependencyNeeded;
    const tc: translate_c.Translator = .init(b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/c/wgz_c.h"),
        .target = b.graph.host,
        .optimize = .Debug,
        .link_libc = true,
    });
    tc.addIncludePath(try sourceHeaders(b, false));
    const input_mod = hostTool(b, "src/input/input.zig", &.{});
    const enums_mod = hostTool(b, "tools/gen_enums.zig", &.{ .{ .name = "c", .module = tc.mod }, .{ .name = "input", .module = input_mod } });

    for ([_][]const u8{ "tools/android_test.zig", "tools/elf_imports.zig", "src/build/android_apk.zig", "tools/check_style.zig", "tools/check_imports.zig", "tools/coverage.zig", "tools/gen_keysym.zig", "tools/package_copy.zig" }) |f| {
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = hostTool(b, f, &.{}) })).step);
    }
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = enums_mod })).step);

    const style = b.addRunArtifact(b.addExecutable(.{ .name = "check_style", .root_module = hostTool(b, "tools/check_style.zig", &.{}) }));
    style.addArg(b.graph.zig_exe);
    style.setCwd(b.path("."));
    style.has_side_effects = true; // reads the working tree, which is not an input the cache can see
    b.step("check-style", "Fail on JS indented with spaces and on Zig that is not zig fmt clean").dependOn(&style.step);

    const gen = b.addExecutable(.{ .name = "gen_enums", .root_module = enums_mod });
    const update = b.addUpdateSourceFiles();
    update.addCopyFileToSource(b.addRunArtifact(gen).captureStdOut(.{}), "web/wgz_enums.js");
    b.step("gen-enums", "Regenerate web/wgz_enums.js from the translated webgpu.h").dependOn(&update.step);

    const keysym_gen = b.addRunArtifact(b.addExecutable(.{ .name = "gen_keysym", .root_module = hostTool(b, "tools/gen_keysym.zig", &.{}) }));
    if (b.option([]const u8, "keysymdef", "keysymdef.h for gen-keysym (default /usr/include/X11/keysymdef.h)")) |p| keysym_gen.addArg(p);
    const keysym_update = b.addUpdateSourceFiles();
    keysym_update.addCopyFileToSource(keysym_gen.captureStdOut(.{}), "src/linux/keysym_table.zig");
    b.step("gen-keysym", "Regenerate src/linux/keysym_table.zig from X11's keysymdef.h").dependOn(&keysym_update.step);

    const check = b.addRunArtifact(gen);
    check.addArg("--check");
    check.addFileArg2(b.path("web/wgz_enums.js"), .{});
    const check_step = b.step("check-enums", "Fail when web/wgz_enums.js is stale against the translated webgpu.h");
    check_step.dependOn(&check.step);
    test_step.dependOn(&check.step);
    return &check.step;
}
