//! The SPIR-V execution harness (docs/design/spirv-emitter.md, "Execution testing"). Every `// run` line of the `lower` and
//! `exec` cases whose function takes and returns host-shareable values (bools travel as `u32`) runs three ways:
//! - the case's WGSL, with a compute entry point `wgz_exec` appended that calls the function, through naga's WGSL front end;
//! - the same text compiled by the port's front end and emitted as SPIR-V (`wgz_exec` its only entry point), checked by
//!   `spirv.check.types`, through naga's SPIR-V front end;
//! - the IR interpreter (`wgsl.ir_interp`).
//! One dispatch per function runs all its lines, one invocation each, reading the arguments from `wgz_in` and writing results to
//! `wgz_out`, both packed with the layouts of the port's type pool. Integers and bools must agree exactly; floats within 2 ULP
//! between the two GPU paths and within the run line's tolerance against the interpreter and the expected value. Where naga, or the platform compiler behind it, departs from WGSL, the line or function is listed with why (`naga_results`,
//! `naga_refuses`), and the check that it still does goes red when it stops.
//!
//! Lines the GPU cannot run are counted by reason: the case sets module-scope variables (`// global`), the function is an entry
//! point, has no result, takes or returns a value that is not host-shareable, or reaches a bound or workgroup variable.
//!
//! Textures are checked by execution once (slice 5): wgz's `storage_r32float` shader writes a storage texture through the
//! emitted SPIR-V and through its WGSL, and the texels must be identical (in a port build, only what the shader means). The other texture instructions rest on spirv-val,
//! naga's SPIR-V front end, `check.types` and the unit tests.
//!
//! It lives beside `spirv_naga_tests.zig`, not under `src/port/wgsl/`, for the same reason. A port build has no WGSL leg: its SPIR-V
//! leg runs on the port's Vulkan device (lavapipe, or the Arc on Windows), with the reflection the emitter wrote converted to the
//! shader ABI, and the lines are held to the interpreter alone. `naga_refuses` is about naga and does not apply to it, and the
//! entries of `naga_results` marked `port` are the departures of the port's Vulkan drivers, which the others are not.
//!
//! On the port's D3D12 device (the `d3d12` and `warp` legs of `test-windows`) the lines run a fourth way instead: the DXIL
//! emitter's container for `wgz_exec`, held to the interpreter (`docs/design/d3d12-backend.md`, "Shaders"). Its departures are the
//! `naga_results` entries of the `dxil` leg. The differential leg runs each line through the SPIR-V on Vulkan and the DXIL on
//! D3D12 on one GPU and holds them to each other too, the listed lines aside.
const std = @import("std");
const cases = @import("wgsl_cases");
const wgsl = @import("port/wgsl/wgsl.zig");
const abi = @import("shader_abi");
const gpu = @import("gpu.zig");
const Headless = @import("headless.zig");
const texts = @import("wgz_shader_texts");

const c = gpu.c;
const ir = wgsl.ir;
const interp = wgsl.ir_interp;
const types = wgsl.types;
const Allocator = std.mem.Allocator;
const TypeId = types.TypeId;
const V = interp.V;

/// Why a run line does not take the GPU route.
const Skip = enum {
    /// The case sets the initial values of module-scope variables, which the appended entry point cannot.
    globals,
    entry_point,
    no_result,
    not_host_shareable,
    /// It reaches a variable with a binding or in workgroup memory.
    resources,
    /// The case uses f16 and a device of the run lacks `shader_f16` (the port's lavapipe, which has no `storageInputOutput16`).
    f16,
    /// The case uses 64-bit integers and a device of the run lacks `shader_int64` (a wgpu-native build, which reports no native
    /// feature).
    int64,
};

/// A leg of the harness that runs on the GPU.
const Leg = enum { wgsl, spirv, dxil };

/// Which legs a run takes.
const Legs = std.EnumSet(Leg);

/// Whether naga's refusals apply: they describe naga, wgpu-native's compiler, and not the port's Vulkan driver.
const naga_lists_apply = gpu.impl != .port;

const saturation = "naga's float-to-integer conversion clamps to the largest float below the limit (2147483520, 4294967040) where WGSL saturates to the limit (as Tint does), and takes NaN to the low end (WGSL leaves NaN's result indeterminate; the lowering's 0 is not guaranteed either)";
const unordered = "naga's SPIR-V back end writes a float != as OpFOrdNotEqual, which is false for NaN; WGSL's != is true";
const half_saturation = "naga's f16-to-integer conversion clamps the f16 into the integer's range as far as f16 holds it (65504), so infinity converts to 65504 and NaN to -65504, where WGSL saturates to the integer's limit (as Tint does) and leaves NaN's result indeterminate";
const nan_folded = "DXC folds the lowering's NaN test x == x to true (HLSL assumes no NaN, as a Vulkan driver may without SignedZeroInfNanPreserve), so the NaN reaches naga's clamp of the conversion; WGSL leaves the result indeterminate, so this is no defect";

/// Run lines whose result on a leg differs from WGSL's (or from the port's choice where WGSL leaves it open) because of naga or
/// the platform compiler behind it, on `backend` (every backend when null) and adapter `vendor` (every one when null), with why. The entries
/// marked `port` are for a port build, the others for wgpu-native's. Never worked around in the emitter or the cases: the leg is
/// left out of that line's comparison, and the check that it still differs goes red when that changes.
/// PCI vendor id of Intel.
const intel: u32 = 0x8086;
/// Vendor id of Mesa's drivers (`VK_VENDOR_ID_MESA`), lavapipe's.
const mesa: u32 = 0x10005;

const naga_results = [_]struct { case: []const u8, line: []const u8, leg: Leg, backend: ?gpu.BackendType = null, vendor: ?u32 = null, port: bool = false, reason: []const u8 }{
    .{ .case = "lower/float_to_integer", .line = "run toi(3000000000.0) = 2147483647", .leg = .wgsl, .reason = saturation },
    .{ .case = "lower/float_to_integer", .line = "run toi(nan) = 0", .leg = .wgsl, .reason = saturation },
    .{ .case = "lower/float_to_integer", .line = "run tou(5000000000.0) = 4294967295u", .leg = .wgsl, .reason = saturation },
    .{ .case = "exec/conversions", .line = "run i_from_f(10000000000.0) = 2147483647", .leg = .wgsl, .reason = saturation },
    .{ .case = "exec/conversions", .line = "run i_from_f(nan) = 0", .leg = .wgsl, .reason = saturation },
    .{ .case = "exec/conversions", .line = "run i_from_f(inf) = 2147483647", .leg = .wgsl, .reason = saturation },
    .{ .case = "exec/conversions", .line = "run u_from_f(10000000000.0) = 4294967295u", .leg = .wgsl, .reason = saturation },
    .{ .case = "exec/conversions", .line = "run u_from_f(inf) = 4294967295u", .leg = .wgsl, .reason = saturation },
    .{ .case = "exec/conversions", .line = "run vi_from_f((1.5, -1.5, 3000000000.0)) = (1, -1, 2147483647)", .leg = .wgsl, .reason = saturation },
    .{ .case = "exec/conversions", .line = "run vu_from_f((1.5, -1.5, 5000000000.0, nan)) = (1u, 0u, 4294967295u, 0u)", .leg = .wgsl, .reason = saturation },
    .{ .case = "lower/f16_conversions", .line = "run i_from_h(inf) = 2147483647", .leg = .wgsl, .reason = half_saturation },
    .{ .case = "lower/f16_conversions", .line = "run i_from_h(-inf) = -2147483648", .leg = .wgsl, .reason = half_saturation },
    .{ .case = "lower/f16_conversions", .line = "run i_from_h(nan) = 0", .leg = .wgsl, .reason = half_saturation },
    .{ .case = "lower/f16_conversions", .line = "run u_from_h(inf) = 4294967295u", .leg = .wgsl, .reason = half_saturation },
    // Measured on the Intel Arc 140T (driver 101.8974), on Windows and as the a2-api35 emulator's GPU through gfxstream: its Vulkan
    // compiler folds the test too. lavapipe keeps it.
    .{ .case = "lower/float_to_integer", .line = "run toi(nan) = 0", .leg = .spirv, .vendor = intel, .port = true, .reason = nan_folded },
    .{ .case = "exec/conversions", .line = "run i_from_f(nan) = 0", .leg = .spirv, .vendor = intel, .port = true, .reason = nan_folded },
    // The same test after f16's conversion to f32 (measured 2026-12-08, N12).
    .{ .case = "lower/f16_conversions", .line = "run i_from_h(nan) = 0", .leg = .spirv, .vendor = intel, .port = true, .reason = nan_folded },
    // Measured on the a2-api35 emulator, whose Vulkan is the host's Arc 140T through gfxstream (wgpu-native).
    .{ .case = "lower/float_to_integer", .line = "run toi(nan) = 0", .leg = .spirv, .backend = .vulkan, .vendor = intel, .reason = nan_folded },
    .{ .case = "exec/conversions", .line = "run i_from_f(nan) = 0", .leg = .spirv, .backend = .vulkan, .vendor = intel, .reason = nan_folded },
    .{ .case = "lower/float_to_integer", .line = "run toi(nan) = 0", .leg = .spirv, .backend = .d3d12, .reason = nan_folded },
    .{ .case = "exec/conversions", .line = "run i_from_f(nan) = 0", .leg = .spirv, .backend = .d3d12, .reason = nan_folded },
    // Measured on lavapipe. The Arc's Vulkan compiler (the emulator's) answers true for NaN != NaN whichever comparison it is given.
    .{ .case = "exec/comparisons", .line = "run eq_f(nan, nan) = (false, true)", .leg = .wgsl, .backend = .vulkan, .vendor = mesa, .reason = unordered },
    .{ .case = "exec/comparisons", .line = "run eq_f(nan, nan) = (false, true)", .leg = .spirv, .backend = .vulkan, .vendor = mesa, .reason = unordered },
    .{ .case = "exec/f16_arithmetic", .line = "run equal(nan, nan) = (false, true)", .leg = .wgsl, .backend = .vulkan, .vendor = mesa, .reason = unordered },
    .{ .case = "exec/f16_arithmetic", .line = "run equal(nan, nan) = (false, true)", .leg = .spirv, .backend = .vulkan, .vendor = mesa, .reason = unordered },
    .{ .case = "exec/conversions", .line = "run b_from_f(nan) = true", .leg = .spirv, .backend = .vulkan, .vendor = mesa, .reason = unordered ++ " (our OpFUnordNotEqual is read as != and written back so)" },
    .{ .case = "exec/conversions", .line = "run vb_from_f((nan, 0.0)) = (true, false)", .leg = .spirv, .backend = .vulkan, .vendor = mesa, .reason = unordered ++ " (our OpFUnordNotEqual is read as != and written back so)" },
};

const logical_vector = "OpLogicalAnd and OpLogicalOr take bool vectors in SPIR-V (Tint writes them too); naga's SPIR-V front end reads them as its LogicalAnd and LogicalOr, which take scalars only";

/// Functions whose emitted SPIR-V naga's front end refuses although it follows the spec, with what naga says. Never worked around
/// in the emitter: their lines run through WGSL and the interpreter, and the check that naga still refuses goes red when a
/// wgpu-native bump fixes it.
const naga_refuses = [_]struct { case: []const u8, func: []const u8, message: []const u8, reason: []const u8 }{
    .{ .case = "exec/bitwise_and_shifts", .func = "vand_b", .message = "Incompatible operands: LogicalAnd(vec2<bool>, _)", .reason = logical_vector },
    .{ .case = "exec/bitwise_and_shifts", .func = "vor_b", .message = "Incompatible operands: LogicalOr(vec2<bool>, _)", .reason = logical_vector },
    // The guards of a vector integer division or remainder combine their tests with a vector `&` and `|`.
    .{ .case = "exec/integer_arithmetic", .func = "vdiv_i", .message = "Incompatible operands: LogicalAnd(vec3<bool>, _)", .reason = logical_vector },
    .{ .case = "exec/integer_arithmetic", .func = "vrem", .message = "Incompatible operands: LogicalAnd(vec3<bool>, _)", .reason = logical_vector },
    .{ .case = "lower/integer_guards", .func = "vdiv", .message = "Incompatible operands: LogicalAnd(vec2<bool>, _)", .reason = logical_vector },
};

/// Whether the `naga_results` entry `d` is one of this build and the adapter `info`.
fn resultApplies(d: anytype, info: gpu.AdapterInfo) bool {
    return resultAppliesOn(d, gpu.impl == .port, info);
}

fn resultAppliesOn(d: anytype, port: bool, info: gpu.AdapterInfo) bool {
    return d.port == port and (d.backend == null or d.backend.? == info.backend) and (d.vendor == null or d.vendor.? == info.vendor_id);
}

test "a naga_results entry keyed to a vendor applies only to that vendor's adapter" {
    const e = for (naga_results) |d| {
        if (d.vendor != null) break d;
    } else return error.SkipZigTest;
    var info: gpu.AdapterInfo = .{ .backend = .vulkan, .vendor_id = intel, .device_id = 0, .name_buf = undefined, .name_len = 0 };
    try std.testing.expect(resultAppliesOn(e, true, info));
    try std.testing.expect(!resultAppliesOn(e, false, info));
    info.vendor_id = 0x10DE;
    try std.testing.expect(!resultAppliesOn(e, true, info));
}

/// What the run lines came to.
const Tally = struct {
    three_way: usize = 0,
    /// Run through WGSL and the interpreter only: naga refuses the function's SPIR-V as listed in `naga_refuses`.
    refused_lines: usize = 0,
    /// The entries of `naga_refuses` seen.
    refused: usize = 0,
    /// The entries of `naga_results` seen.
    deviations: usize = 0,
    skipped: std.EnumArray(Skip, usize) = .initFill(0),
    failed: usize = 0,
};

/// The devices a run's legs dispatch on: every leg on `main`, but DXIL on `dxil` when it is given (the differential run takes
/// SPIR-V through Vulkan and DXIL through D3D12 on one GPU).
const Devices = struct {
    main: *Headless,
    dxil: ?*Headless = null,

    fn of(d: Devices, leg: Leg) *Headless {
        return if (leg == .dxil) d.dxil orelse d.main else d.main;
    }

    /// Whether every device has `shader_int64`, which a case with 64-bit integers needs.
    fn haveInt64(d: Devices) bool {
        return d.main.has(.shader_int64) and (d.dxil == null or d.dxil.?.has(.shader_int64));
    }

    /// Whether every device has `shader_f16`, which an f16 case's legs need.
    fn haveF16(d: Devices) bool {
        return d.main.has(.shader_f16) and (d.dxil == null or d.dxil.?.has(.shader_f16));
    }
};

/// Runs every `lower` and `exec` case's lines on `devs` through `legs`.
fn runAll(devs: Devices, legs: Legs) !Tally {
    var tally: Tally = .{};
    for (cases.all) |case| {
        if (!std.mem.eql(u8, case.phase, "lower") and !std.mem.eql(u8, case.phase, "exec")) continue;
        var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer arena.deinit();
        try runCase(arena.allocator(), devs, &tally, legs, case.phase, case.name, case.text);
    }
    return tally;
}

/// The legs of the main test on a device of `backend`: WGSL through naga and the emitted SPIR-V on wgpu-native; on the port, whose
/// modules are compiled, the payload its backend takes: SPIR-V on Vulkan, DXIL on D3D12.
fn mainLegs(backend: gpu.BackendType) Legs {
    if (gpu.impl != .port) return .initMany(&.{ .wgsl, .spirv });
    return .initOne(if (backend == .d3d12) .dxil else .spirv);
}

test "every run line agrees across the legs this device takes (naga's WGSL, the emitted SPIR-V or DXIL) and the IR interpreter" {
    var h: Headless = undefined;
    try h.init(.{ .optional_features = &.{ .shader_f16, .shader_int64 } });
    defer h.deinit();
    const legs = mainLegs(h.info.backend);
    const tally = try runAll(.{ .main = &h }, legs);
    std.debug.print("exec on {s} ({s}): {d} run lines agree three ways, {d} through WGSL and the interpreter only because naga refuses their SPIR-V as listed, {d} listed naga deviations; not on the GPU:", .{ @tagName(h.info.backend), h.info.name(), tally.three_way, tally.refused_lines, tally.deviations });
    for (std.enums.values(Skip)) |s| std.debug.print(" {d} {s}", .{ tally.skipped.get(s), @tagName(s) });
    std.debug.print("\n", .{});
    try std.testing.expectEqual(@as(usize, 0), tally.failed);
    try std.testing.expectEqual(if (naga_lists_apply) naga_refuses.len else 0, tally.refused);
    try std.testing.expectEqual(deviationsOf(legs, .{ .main = &h }), tally.deviations);
    try std.testing.expect(tally.three_way >= 300);
}

test "differential: every run line agrees between the emitted SPIR-V through Vulkan and the emitted DXIL through D3D12 on the GPU" {
    if (!Headless.differentialRun()) return error.SkipZigTest;
    var vk: Headless = undefined;
    try vk.init(.{ .backend = .vulkan, .software = false, .optional_features = &.{ .shader_f16, .shader_int64 } });
    defer vk.deinit();
    var dx: Headless = undefined;
    try dx.init(.{ .backend = .d3d12, .software = false, .optional_features = &.{ .shader_f16, .shader_int64 } });
    defer dx.deinit();
    const devs: Devices = .{ .main = &vk, .dxil = &dx };
    const legs: Legs = .initMany(&.{ .spirv, .dxil });
    const tally = try runAll(devs, legs);
    std.debug.print("exec, Vulkan against D3D12 on {s}: {d} run lines agree, {d} listed deviations\n", .{ dx.info.name(), tally.three_way, tally.deviations });
    try std.testing.expectEqual(@as(usize, 0), tally.failed);
    try std.testing.expectEqual(deviationsOf(legs, devs), tally.deviations);
    try std.testing.expect(tally.three_way >= 300);
}

/// How many `naga_results` entries apply to a run of `legs` on `devs`.
fn deviationsOf(legs: Legs, devs: Devices) usize {
    var n: usize = 0;
    for (naga_results) |d| {
        // An f16 case does not run where a device lacks `shader_f16` (Skip.f16), so its deviations are not seen.
        if (std.mem.indexOf(u8, d.case, "f16") != null and !devs.haveF16()) continue;
        if (std.mem.indexOf(u8, d.case, "int64") != null and !devs.haveInt64()) continue;
        if (legs.contains(d.leg) and resultApplies(d, devs.of(d.leg).info)) n += 1;
    }
    return n;
}

/// The DXIL emitter's container for each entry point of `m`, as a shader module takes them.
fn dxilEntries(a: Allocator, m: *const ir.Module) ![]abi.WgzDxilEntry {
    const emitted = try wgsl.dxil.emit(a, m, .{});
    const entries = try a.alloc(abi.WgzDxilEntry, emitted.entries.len);
    for (emitted.entries, entries) |e, *x| x.* = .{ .container = e.bytes.ptr, .size = e.bytes.len, .system = @fromBackingInt(@intCast(@backingInt(e.system))) };
    return entries;
}

/// Runs entry point `main` of `code`, which writes the `r32float` storage texture at group 0, binding 0, over 2x2 workgroups,
/// and returns the texture's 8x8 texels. Null when the device refused the module or the pipeline.
fn storageTextureRun(a: Allocator, h: *Headless, code: Code) !?[]u8 {
    const errors = h.error_count;
    const handle = createModule(h, code);
    defer c.wgpuShaderModuleRelease(handle);
    const pipe = try h.device.createComputePipeline(.{ .module = .{ .handle = handle }, .entry_point = "main" });
    defer pipe.deinit();
    if (h.error_count != errors) return null;
    const tex = try h.device.createTexture(.{ .size = .{ .width = 8, .height = 8 }, .format = .r32_float, .usage = .{ .storage_binding = true, .copy_src = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.view(0, view)} });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(2, 2, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readTexture(a, tex);
    return if (h.error_count != errors) null else bytes;
}

test "an r32float storage texture written by the emitted SPIR-V (DXIL on the port's D3D12) matches the one its WGSL writes" {
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = for (texts.all) |t| {
        if (std.mem.eql(u8, t.name, "storage_r32float")) break t.text;
    } else return error.TestUnexpectedResult;
    const compiled = try wgsl.compile(a, .{ .path = "storage_r32float", .text = text });
    const emitted = try wgsl.spirv.emit(a, &compiled.module.?, .{});
    const words = emitted.words;
    try std.testing.expectEqual(@as(?[]const u8, null), try wgsl.spirv.check.typesOf(a, words));
    // The port takes the 1.1 words on its 1.1 path (`WGZ_VK_FORCE_1_1`): the write there waits on the texel being inside.
    const words_1_1 = if (gpu.impl == .port) (try wgsl.spirv.emit(a, &compiled.module.?, .{ .vulkan_1_1 = true })).words else &.{};
    const reflection = try abiReflection(a, emitted.reflection);
    const code: Code = if (mainLegs(h.info.backend).contains(.dxil)) .{ .dxil = .{ .entries = try dxilEntries(a, &compiled.module.?), .reflection = reflection } } else .{ .spirv = .{ .words = words, .words_1_1 = words_1_1, .reflection = reflection } };
    const via_spirv = (try storageTextureRun(a, &h, code)) orelse {
        std.debug.print("the emitted code does not run: {s}\n", .{h.lastError()});
        return error.TestUnexpectedResult;
    };
    // A port build has no WGSL leg (see the header): there the texels are held to what the shader means.
    if (gpu.impl != .port) {
        const via_wgsl = (try storageTextureRun(a, &h, .{ .wgsl = text })).?;
        try std.testing.expectEqualSlices(u8, via_wgsl, via_spirv);
    }
    // Both are what the shader means: x + 100 y at texel (x, y).
    const vals = std.mem.bytesAsSlice(f32, via_spirv);
    for (0..8) |y| for (0..8) |x| try std.testing.expectEqual(@as(f32, @floatFromInt(x + y * 100)), vals[y * 8 + x]);
}

/// The type a value of type `t` travels as in a buffer: a bool (or vector of them) as `u32`; null when it cannot travel.
fn wire(pool: *types.Pool, t: TypeId) Allocator.Error!?TypeId {
    return switch (pool.get(t)) {
        .bool => .u32,
        .vec => |v| if (v.elem == .bool) try pool.vec(v.n, .u32) else t,
        else => if (pool.hostShareable(t)) t else null,
    };
}

/// Why function `fi` of `m` cannot run on the GPU; null when it can. `pool` is a clone of `m`'s (`Case.pool`).
fn skipOf(gpa: Allocator, m: *const ir.Module, pool: *types.Pool, fi: ir.FuncId) Allocator.Error!?Skip {
    for (m.entry_points) |ep| if (ep.function == fi) return .entry_point;
    const f = &m.functions[fi];
    const result = f.result orelse return .no_result;
    if (try wire(pool, result) == null) return .not_host_shareable;
    for (f.params) |p| if (try wire(pool, p.type) == null) return .not_host_shareable;
    // Callees have smaller ids, so one backward sweep over the call graph finds everything `fi` reaches.
    const reached = try gpa.alloc(bool, m.functions.len);
    @memset(reached, false);
    reached[fi] = true;
    var k = fi + 1;
    while (k > 0) {
        k -= 1;
        if (!reached[k]) continue;
        for (m.functions[k].insts) |in| switch (in.op) {
            .call => |call| reached[call.func] = true,
            .global_ptr => |g| if (m.globals[g].binding != null or m.globals[g].space == .workgroup) return .resources,
            else => {},
        };
    }
    return null;
}

/// Compiles `text`, then runs each of its functions' run lines.
fn runCase(a: Allocator, devs: Devices, tally: *Tally, legs: Legs, phase: []const u8, name: []const u8, text: []const u8) !void {
    const result = try wgsl.compile(a, .{ .path = name, .text = text });
    const m = &result.module.?;
    // The module's pool interns into the compilation's allocator, which is gone: the harness's types go into a clone.
    var pool = try m.types.clone(a);
    const header = try interp.parseHeader(a, m, text);
    var funcs: std.AutoArrayHashMapUnmanaged(ir.FuncId, std.ArrayList(interp.Run)) = .empty;
    for (header.runs) |run| {
        if (run.trap) continue;
        const slot = try funcs.getOrPut(a, run.func);
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try slot.value_ptr.append(a, run);
    }
    for (funcs.keys(), funcs.values()) |fi, runs| {
        const skip: ?Skip = if (m.usesF16() and !devs.haveF16()) .f16 else if (m.usesInt64() and !devs.haveInt64()) .int64 else if (header.globals.len != 0) .globals else try skipOf(a, m, &pool, fi);
        if (skip) |s| {
            tally.skipped.getPtr(s).* += runs.items.len;
            continue;
        }
        try runFunction(a, devs, tally, legs, .{ .phase = phase, .name = name, .text = text, .m = m, .pool = &pool }, fi, runs.items);
    }
}

/// A case: `pool` is a clone of `m`'s types that the harness may intern into.
const Case = struct { phase: []const u8, name: []const u8, text: []const u8, m: *const ir.Module, pool: *types.Pool };

/// The case's text with the `wgz_exec` entry point appended for function `fi`, its bindings in group `group`.
fn harnessText(a: Allocator, case: Case, fi: ir.FuncId, group: u32) ![]const u8 {
    const pool = case.pool;
    const f = &case.m.functions[fi];
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    try w.print("{s}\n", .{case.text});
    if (f.params.len != 0) {
        try w.writeAll("struct wgz_In {");
        for (f.params, 0..) |p, k| try w.print(" p{d}: {s},", .{ k, try pool.name(a, (try wire(pool, p.type)).?) });
        try w.print(" }}\n@group({d}) @binding(0) var<storage, read> wgz_in: array<wgz_In>;\n", .{group});
    }
    const result = f.result.?;
    const out_type = try pool.name(a, (try wire(pool, result)).?);
    try w.print("@group({d}) @binding(1) var<storage, read_write> wgz_out: array<{s}>;\n", .{ group, out_type });
    try w.writeAll("@compute @workgroup_size(1) fn wgz_exec(@builtin(global_invocation_id) wgz_id: vec3u) {\n\twgz_out[wgz_id.x] = ");
    // A bool travels as a u32: converted on the way in and out.
    const bool_result = (try wire(pool, result)).? != result;
    if (bool_result) try w.print("{s}(", .{out_type});
    try w.print("{s}(", .{f.name});
    for (f.params, 0..) |p, k| {
        if (k != 0) try w.writeAll(", ");
        if ((try wire(pool, p.type)).? != p.type) {
            try w.print("{s}(wgz_in[wgz_id.x].p{d})", .{ try pool.name(a, p.type), k });
        } else try w.print("wgz_in[wgz_id.x].p{d}", .{k});
    }
    try w.writeAll(if (bool_result) "));\n}\n" else ");\n}\n");
    return out.written();
}

/// The bytes of `v`, a value of type `t`, at `at` in `bytes`, laid out as in a storage buffer. A bool is written as a `u32`.
fn store(pool: *types.Pool, t: TypeId, v: V, bytes: []u8, at: usize) Allocator.Error!void {
    switch (pool.get(t)) {
        .vec, .mat, .array, .@"struct" => for (v.agg, 0..) |part, k| {
            const pt, const offset = try partOf(pool, t, k);
            try store(pool, pt, part, bytes, at + offset);
        },
        else => {
            // A 64-bit integer takes two words, the low one first.
            switch (v) {
                .il => |x| return std.mem.writeInt(i64, bytes[at..][0..8], x, .little),
                .ul => |x| return std.mem.writeInt(u64, bytes[at..][0..8], x, .little),
                else => {},
            }
            const word: u32 = switch (v) {
                .b => |x| @intFromBool(x),
                .i => |x| @bitCast(x),
                .u => |x| x,
                // An f16 takes two bytes.
                .h => |x| return std.mem.writeInt(u16, bytes[at..][0..2], @bitCast(x), .little),
                else => @bitCast(v.f),
            };
            std.mem.writeInt(u32, bytes[at..][0..4], word, .little);
        },
    }
}

/// The value of type `t` at `at` in `bytes`; a `u32` is a bool when `as` (the value's own type) says so.
fn load(a: Allocator, pool: *types.Pool, t: TypeId, as: TypeId, bytes: []const u8, at: usize) Allocator.Error!V {
    switch (pool.get(t)) {
        .vec, .mat, .array, .@"struct" => {
            const n: usize = switch (pool.get(t)) {
                .vec => |vt| vt.n,
                .mat => |mt| mt.cols,
                .array => |at_| at_.count.?,
                else => pool.structInfo(t).members.len,
            };
            const parts = try a.alloc(V, n);
            for (parts, 0..) |*p, k| {
                const pt, const offset = try partOf(pool, t, k);
                const own, _ = try partOf(pool, as, k);
                p.* = try load(a, pool, pt, own, bytes, at + offset);
            }
            return .{ .agg = parts };
        },
        else => {
            if (as == .f16) return .{ .h = @bitCast(std.mem.readInt(u16, bytes[at..][0..2], .little)) };
            if (as == .i64) return .{ .il = std.mem.readInt(i64, bytes[at..][0..8], .little) };
            if (as == .u64) return .{ .ul = std.mem.readInt(u64, bytes[at..][0..8], .little) };
            const word = std.mem.readInt(u32, bytes[at..][0..4], .little);
            return switch (pool.get(as)) {
                .bool => .{ .b = word != 0 },
                .i32 => .{ .i = @bitCast(word) },
                .u32 => .{ .u = word },
                else => .{ .f = @bitCast(word) },
            };
        },
    }
}

/// The type and offset of part `k` of a vector, matrix (a column), array or struct `t`.
fn partOf(pool: *types.Pool, t: TypeId, k: usize) Allocator.Error!struct { TypeId, usize } {
    return switch (pool.get(t)) {
        .vec => |v| .{ v.elem, pool.sizeOf(v.elem) * k },
        .mat => |mt| blk: {
            const column = try pool.vec(mt.rows, mt.elem);
            break :blk .{ column, k * pool.stride(column) };
        },
        .array => |ar| .{ ar.elem, k * pool.stride(ar.elem) },
        else => .{ pool.structInfo(t).members[k].type, pool.structInfo(t).members[k].offset },
    };
}

/// Shader code for one leg.
const Code = union(enum) {
    wgsl: []const u8,
    /// `words_1_1` are the module's words for the port's Vulkan 1.1 path (`spirv.Options.vulkan_1_1`), which a port build chains.
    spirv: struct { words: []const u32, words_1_1: []const u32 = &.{}, reflection: *const abi.WgzShaderReflection },
    /// One container per entry point, with the reflection the SPIR-V emitter wrote (which serves both payloads).
    dxil: struct { entries: []const abi.WgzDxilEntry, reflection: *const abi.WgzShaderReflection },
};

/// The texel format `name` (a WGSL name such as `r32float`) as a `WGPUTextureFormat`.
fn textureFormat(name: []const u8) c.WGPUTextureFormat {
    inline for (comptime wgsl.spirv.reflect.textureFormatNames()) |n| {
        if (std.mem.eql(u8, n, name)) return @field(c, "WGPUTextureFormat_" ++ wgsl.spirv.reflect.webgpuTextureFormat(n).?);
    }
    unreachable;
}

/// The reflection the emitter wrote as the shader ABI the port reads, allocated in `a`: what the build step writes as constants.
fn abiReflection(a: Allocator, r: wgsl.spirv.reflect.Reflection) Allocator.Error!*const abi.WgzShaderReflection {
    const eps = try a.alloc(abi.WgzEntryPoint, r.entry_points.len);
    for (r.entry_points, eps) |ep, *out| {
        const resources = try a.alloc(abi.WgzResource, ep.resources.len);
        for (ep.resources, resources) |res, *o| o.* = .{
            .group = res.group,
            .binding = res.binding,
            .kind = switch (res.kind) {
                .uniform_buffer => .uniform_buffer,
                .storage_buffer => .storage_buffer,
                .read_only_storage_buffer => .read_only_storage_buffer,
                .filtering_sampler => .filtering_sampler,
                .comparison_sampler => .comparison_sampler,
                .sampled_texture => .sampled_texture,
                .storage_texture => .storage_texture,
            },
            .min_binding_size = res.min_binding_size,
            .sample_type = switch (res.sample_type) {
                .none => c.WGPUTextureSampleType_BindingNotUsed,
                .float => c.WGPUTextureSampleType_Float,
                .unfilterable_float => c.WGPUTextureSampleType_UnfilterableFloat,
                .sint => c.WGPUTextureSampleType_Sint,
                .uint => c.WGPUTextureSampleType_Uint,
            },
            .view_dimension = switch (res.view_dimension) {
                .none => c.WGPUTextureViewDimension_Undefined,
                .@"2d" => c.WGPUTextureViewDimension_2D,
            },
            .multisampled = @intFromBool(res.multisampled),
            .storage_format = if (res.storage_format) |f| textureFormat(f) else c.WGPUTextureFormat_Undefined,
            .storage_access = switch (res.storage_access) {
                .none => c.WGPUStorageTextureAccess_BindingNotUsed,
                .write_only => c.WGPUStorageTextureAccess_WriteOnly,
                .read_only => c.WGPUStorageTextureAccess_ReadOnly,
                .read_write => c.WGPUStorageTextureAccess_ReadWrite,
            },
        };
        out.* = .{
            .name = .{ .data = ep.name.ptr, .length = ep.name.len },
            .stage = switch (ep.stage) {
                .vertex => c.WGPUShaderStage_Vertex,
                .fragment => c.WGPUShaderStage_Fragment,
                .compute => c.WGPUShaderStage_Compute,
            },
            .workgroup_size = ep.workgroup_size,
            .resource_count = @intCast(resources.len),
            .resources = resources.ptr,
            .input_count = @intCast(ep.inputs.len),
            .inputs = (try abiIo(a, ep.inputs)).ptr,
            .output_count = @intCast(ep.outputs.len),
            .outputs = (try abiIo(a, ep.outputs)).ptr,
            .pair_count = @intCast(ep.pairs.len),
            .pairs = (try abiPairs(a, ep.pairs)).ptr,
        };
    }
    const result = try a.create(abi.WgzShaderReflection);
    result.* = .{ .chain = .{ .next = null, .sType = abi.s_type_reflection }, .version = abi.abi_version, .entry_point_count = @intCast(eps.len), .entry_points = eps.ptr };
    return result;
}

fn abiPairs(a: Allocator, list: []const wgsl.spirv.reflect.SamplePair) Allocator.Error![]abi.WgzSamplePair {
    const out = try a.alloc(abi.WgzSamplePair, list.len);
    for (list, out) |p, *o| o.* = .{ .texture_group = p.texture_group, .texture_binding = p.texture_binding, .sampler_group = p.sampler_group, .sampler_binding = p.sampler_binding };
    return out;
}

fn abiIo(a: Allocator, list: []const wgsl.spirv.reflect.Io) Allocator.Error![]abi.WgzIo {
    const out = try a.alloc(abi.WgzIo, list.len);
    for (list, out) |io, *o| o.* = .{
        .location = io.location,
        .scalar = @fromBackingInt(@intCast(@backingInt(io.scalar))),
        .components = io.components,
        .interpolation = @fromBackingInt(@intCast(@backingInt(io.interpolation))),
        .sampling = @fromBackingInt(@intCast(@backingInt(io.sampling))),
    };
    return out;
}

/// What a dispatch came to: the output bytes, or the device's error.
const Outcome = union(enum) { bytes: []u8, refused: []const u8 };

/// The shader module of `code`, created through wgpu-native's raw entry point: `gpu.createShaderModule` takes no SPIR-V in a
/// `wgsl` build. A refusal is a device error, not a null handle.
fn createModule(h: *Headless, code: Code) @FieldType(gpu.ShaderModule, "handle") {
    var wgsl_source: c.WGPUShaderSourceWGSL = undefined;
    var spirv_source: c.WGPUShaderSourceSPIRV = undefined;
    var spirv_1_1: abi.WgzShaderSourceSPIRV11 = undefined;
    var dxil_source: abi.WgzShaderSourceDXIL = undefined;
    const chain: *c.WGPUChainedStruct = switch (code) {
        .wgsl => |text| blk: {
            wgsl_source = .{ .chain = .{ .next = null, .sType = c.WGPUSType_ShaderSourceWGSL }, .code = .{ .data = text.ptr, .length = text.len } };
            break :blk &wgsl_source.chain;
        },
        .spirv => |s| blk: {
            // wgpu-native skips the reflection, which the port reads.
            var next: *c.WGPUChainedStruct = &@constCast(s.reflection).chain;
            if (s.words_1_1.len != 0) {
                spirv_1_1 = .{ .chain = .{ .next = next, .sType = abi.s_type_spirv_1_1 }, .code_size = s.words_1_1.len, .code = s.words_1_1.ptr };
                next = &spirv_1_1.chain;
            }
            spirv_source = .{ .chain = .{ .next = next, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = @intCast(s.words.len), .code = s.words.ptr };
            break :blk &spirv_source.chain;
        },
        .dxil => |d| blk: {
            dxil_source = .{ .chain = .{ .next = &@constCast(d.reflection).chain, .sType = abi.s_type_dxil }, .entry_count = d.entries.len, .entries = d.entries.ptr };
            break :blk @ptrCast(&dxil_source.chain);
        },
    };
    const desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = chain };
    return c.wgpuDeviceCreateShaderModule(h.device.handle, &desc).?;
}

/// Runs `wgz_exec` of `code` over `n` invocations: `input` (null without parameters) is bound at binding 0 of `group`, the
/// `out_size` bytes of output at binding 1.
fn dispatch(a: Allocator, h: *Headless, code: Code, group: u32, input: ?[]const u8, out_size: u64, n: u32) !Outcome {
    const errors = h.error_count;
    const handle = createModule(h, code);
    defer c.wgpuShaderModuleRelease(handle);
    _ = h.device.poll(true);
    if (h.error_count != errors) return .{ .refused = try a.dupe(u8, h.lastError()) };
    const pipe = try h.device.createComputePipeline(.{ .module = .{ .handle = handle }, .entry_point = "wgz_exec" });
    defer pipe.deinit();
    if (h.error_count != errors) return .{ .refused = try a.dupe(u8, h.lastError()) };
    const storage: gpu.BufferUsage = .{ .storage = true, .copy_dst = true, .copy_src = true };
    const out = try h.device.createBuffer(.{ .size = out_size, .usage = storage });
    defer out.deinit();
    var entries: [2]gpu.BindGroupEntry = undefined;
    entries[0] = .bufferEntry(1, out, 0, gpu.whole_size);
    var in_buf: ?gpu.Buffer = null;
    defer if (in_buf) |b| b.deinit();
    if (input) |bytes| {
        in_buf = try h.device.createBuffer(.{ .size = bytes.len, .usage = storage });
        h.queue.writeBuffer(in_buf.?, 0, bytes);
        entries[1] = .bufferEntry(0, in_buf.?, 0, gpu.whole_size);
    }
    const bgl = pipe.bindGroupLayout(group);
    defer bgl.deinit();
    const bind = try h.device.createBindGroup(.{ .layout = bgl, .entries = entries[0..if (input == null) 1 else 2] });
    defer bind.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(group, bind);
    pass.dispatchWorkgroups(n, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(a, out, out_size);
    if (h.error_count != errors) return .{ .refused = try a.dupe(u8, h.lastError()) };
    return .{ .bytes = bytes };
}

/// The distance in units in the last place of `F` (`f32` or `f16`) between `x` and `y` (0 for two NaNs and for -0 and +0).
fn ulps(comptime F: type, x: F, y: F) u64 {
    if (std.math.isNan(x) and std.math.isNan(y)) return 0;
    const Bits = @Int(.signed, @bitSizeOf(F));
    const ordered = struct {
        fn f(v: F) i64 {
            const i: Bits = @bitCast(v);
            return if (i < 0) -@as(i64, i & std.math.maxInt(Bits)) else i;
        }
    }.f;
    return @abs(ordered(x) - ordered(y));
}

/// Whether the two GPU results agree: exactly, floats within 2 ULP.
fn gpuAgree(x: V, y: V) bool {
    return switch (x) {
        .f => y == .f and ulps(f32, x.f, y.f) <= 2,
        .h => y == .h and ulps(f16, x.h, y.h) <= 2,
        .agg => |items| y == .agg and items.len == y.agg.len and for (items, y.agg) |p, q| {
            if (!gpuAgree(p, q)) break false;
        } else true,
        else => interp.approxEqual(x, y, 0),
    };
}

/// Runs the lines `runs` of function `fi` through the GPU's `legs` and the interpreter, and compares.
fn runFunction(a: Allocator, devs: Devices, tally: *Tally, legs: Legs, case: Case, fi: ir.FuncId, runs: []const interp.Run) !void {
    // The harness's bindings take the first group the case does not use.
    var group: u32 = 0;
    for (case.m.globals) |g| if (g.binding) |b| {
        group = @max(group, b.group + 1);
    };
    const text = try harnessText(a, case, fi, group);
    const compiled = try wgsl.compile(a, .{ .path = case.name, .text = text });
    const hm = compiled.module orelse {
        std.debug.print("{s}/{s}: the harness text does not compile:\n", .{ case.phase, case.name });
        var w: std.Io.Writer.Allocating = .init(a);
        try compiled.render(&w.writer, .{ .path = case.name, .text = text });
        std.debug.print("{s}\n", .{w.written()});
        tally.failed += runs.len;
        return;
    };
    var hm_pool = try hm.types.clone(a);
    const pool = &hm_pool;
    const f = &case.m.functions[fi];
    var in_type: ?TypeId = null;
    var out_type: TypeId = undefined;
    for (hm.globals) |g| {
        if (std.mem.eql(u8, g.name, "wgz_in")) in_type = pool.get(g.type).array.elem;
        if (std.mem.eql(u8, g.name, "wgz_out")) out_type = pool.get(g.type).array.elem;
    }
    const n: u32 = @intCast(runs.len);
    var input: ?[]u8 = null;
    if (in_type) |t| {
        const stride = pool.stride(t);
        input = try a.alloc(u8, std.mem.alignForward(u64, stride * n, 4));
        @memset(input.?, 0);
        for (runs, 0..) |run, k| try store(pool, t, .{ .agg = @constCast(run.args) }, input.?, k * stride);
    }
    const out_stride = pool.stride(out_type);
    // A buffer is a whole number of words: with an f16 a line, an odd count leaves the last word half used.
    const out_size = std.mem.alignForward(u64, out_stride * n, 4);
    const label = try std.fmt.allocPrint(a, "{s}/{s}", .{ case.phase, case.name });
    var via: std.EnumArray(Leg, ?[]u8) = .initFill(null);
    if (legs.contains(.wgsl)) switch (try dispatch(a, devs.of(.wgsl), .{ .wgsl = text }, group, input, out_size, n)) {
        .bytes => |bytes| via.set(.wgsl, bytes),
        .refused => |why| {
            std.debug.print("{s}: {s}: the WGSL does not run: {s}\n", .{ label, f.name, why });
            tally.failed += runs.len;
            return;
        },
    };

    // The emitted legs: the harness module with `wgz_exec` as its only entry point. A function the GPU runs reaches no texture,
    // so the emitters write all of it.
    var only = hm;
    for (hm.entry_points) |*ep| if (std.mem.eql(u8, ep.name, "wgz_exec")) {
        only.entry_points = @as(*const [1]ir.EntryPoint, ep);
    };
    const out = try wgsl.spirv.emit(a, &only, .{});
    // naga rebuilds types from the operands, so a wrong result type would pass its leg unseen.
    if (try wgsl.spirv.check.typesOf(a, out.words)) |why| {
        std.debug.print("{s}: {s}: the SPIR-V fails check.types: {s}\n", .{ label, f.name, why });
        tally.failed += runs.len;
        return;
    }
    const reflection = try abiReflection(a, out.reflection);
    const words_1_1 = if (gpu.impl == .port) (try wgsl.spirv.emit(a, &only, .{ .vulkan_1_1 = true })).words else &.{};
    if (legs.contains(.spirv)) switch (try dispatch(a, devs.of(.spirv), .{ .spirv = .{ .words = out.words, .words_1_1 = words_1_1, .reflection = reflection } }, group, input, out_size, n)) {
        .bytes => |bytes| via.set(.spirv, bytes),
        .refused => |why| {
            const known = if (!naga_lists_apply) null else for (naga_refuses) |r| {
                if (std.mem.eql(u8, r.case, label) and std.mem.eql(u8, r.func, f.name)) break r;
            } else null;
            if (known == null or std.mem.indexOf(u8, why, known.?.message) == null) {
                std.debug.print("{s}: {s}: the SPIR-V does not run: {s}\n", .{ label, f.name, why });
                tally.failed += runs.len;
                return;
            }
            tally.refused += 1;
        },
    };
    if (legs.contains(.dxil)) {
        const entries = dxilEntries(a, &only) catch |e| {
            std.debug.print("{s}: {s}: the DXIL emitter refuses it: {t}\n", .{ label, f.name, e });
            tally.failed += runs.len;
            return;
        };
        switch (try dispatch(a, devs.of(.dxil), .{ .dxil = .{ .entries = entries, .reflection = reflection } }, group, input, out_size, n)) {
            .bytes => |bytes| via.set(.dxil, bytes),
            .refused => |why| {
                std.debug.print("{s}: {s}: the DXIL does not run: {s}\n", .{ label, f.name, why });
                tally.failed += runs.len;
                return;
            },
        }
    }

    const own = f.result.?;
    for (runs, 0..) |run, k| {
        var mc: interp.Machine = try .init(a, case.m, &.{});
        const mine = (try mc.call(run.func, run.args)).?;
        var got: std.EnumArray(Leg, ?V) = .initFill(null);
        var listed: std.EnumArray(Leg, bool) = .initFill(false);
        var ok = true;
        var ran = false;
        for (std.enums.values(Leg)) |leg| {
            const bytes = via.get(leg) orelse continue;
            const x = try load(a, pool, out_type, own, bytes, k * out_stride);
            got.set(leg, x);
            ran = true;
            const agrees = interp.approxEqual(mine, x, run.tolerance) and interp.approxEqual(run.result.?, x, run.tolerance);
            const l = for (naga_results) |d| {
                if (d.leg == leg and std.mem.eql(u8, d.case, label) and std.mem.eql(u8, d.line, run.line) and resultApplies(d, devs.of(leg).info)) break true;
            } else false;
            listed.set(leg, l);
            if (!l) {
                ok = ok and agrees;
            } else if (agrees) {
                std.debug.print("{s}: `{s}`: the {s} leg agrees now; drop it from naga_results\n", .{ label, run.line, @tagName(leg) });
                ok = false;
            } else tally.deviations += 1;
        }
        // The legs that ran and are not listed agree with each other: exactly, floats within 2 ULP or, on two
        // backends (the differential run) within the run line's tolerance, which is WGSL's accuracy for the built-in, since each
        // backend's compiler lowers it its own way (measured: `atan2` through DXIL is DXC's expansion of `Atan`, 1.2e-5 from the
        // Arc's Vulkan `Atan2`).
        for (std.enums.values(Leg)) |x| for (std.enums.values(Leg)) |y| {
            if (@backingInt(x) >= @backingInt(y) or listed.get(x) or listed.get(y)) continue;
            const p = got.get(x) orelse continue;
            const q = got.get(y) orelse continue;
            ok = ok and (gpuAgree(p, q) or (devs.of(x) != devs.of(y) and interp.approxEqual(p, q, run.tolerance)));
        };
        if (!ok) {
            std.debug.print("{s}: `{s}`\n  interpreter {any}\n  wgsl {any}\n  spirv {any}\n  dxil {any}\n", .{ label, run.line, mine, got.get(.wgsl), got.get(.spirv), got.get(.dxil) });
            tally.failed += 1;
        } else if (via.get(.spirv) != null or via.get(.dxil) != null) {
            tally.three_way += 1;
        } else if (ran) tally.refused_lines += 1;
    }
}
