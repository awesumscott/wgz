//! wgz web demo: animated clear colour, a pointer-steerable triangle, pointer event logging, and a
//! keyboard, text and focus event logging (Enter toggles text input; with it on, typed characters and IME text are
//! logged as `text`, with it off only `key` events arrive), and the acid scenes (`wgz.acid`): rendered once at startup, read back with
//! `mapAsync`, compared with the embedded references and logged per tile as `acid <scene>/<tile>: OK` or `FAILED (...)`; and the
//! timing check (`wgz.timing_check`), logged as `timing compute: OK (...)` or `FAILED (...)`; and the occlusion check
//! (`wgz.occlusion_check`), logged as `occlusion: OK (...)` or `FAILED (...)`.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;
const web = wgz.web;
const acid = wgz.acid;

pub const std_options = web.std_options;
pub const panic = web.panic;

comptime {
    web.exportApp(@This());
}

/// The demo's one shader. A file of its own so the WGSL front end's tests (build.zig `cases`) read the very text the demo compiles;
/// it is wasm-only, so it passes the text as `.code = .{ .wgsl = shader }` instead of going through a shader set.
const shader = @embedFile("demo.wgsl");

const Uniforms = extern struct { offset: [2]f32 = .{ 0, 0 }, aspect: f32 = 1, angle: f32 = 0 };

/// Supplied by the page through `start({ imports })` (see index.html).
extern "env" fn demo_note(ptr: [*]const u8, len: usize) void;
/// Supplied by the page: nonzero for `?idle=1`, which makes `frame` idle-gated.
extern "env" fn demo_idle_mode() u32;

const State = struct {
    host: web.Host,
    queue: gpu.Queue,
    format: gpu.TextureFormat,
    pipeline: gpu.RenderPipeline,
    uniform_buf: gpu.Buffer,
    bind_group: gpu.BindGroup,
    width: u32,
    height: u32,
    uniforms: Uniforms = .{},
    frames: u64 = 0,
    text_input: bool = false,
};
var state: State = undefined;
/// `web.droppedEvents()` as last logged; a change is reported once as `events dropped=...` (the smoke test fails on that line).
var reported_dropped: usize = 0;

/// Called once by the shim after the adapter, device and canvas are ready.
pub fn init(host: web.Host) !void {
    const info = host.adapter.info();
    std.log.info("wgz web demo: adapter \"{s}\", {d}x{d} px, dpr {d:.2}", .{ info.name(), host.metrics.width, host.metrics.height, host.metrics.scale });

    const format = host.surface.preferredFormat(host.adapter);
    host.surface.configure(host.device, format, host.metrics.width, host.metrics.height);

    const module = try host.device.createShaderModule(.{ .code = .{ .wgsl = shader }, .label = "demo" });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = format }};
    const pipeline = try host.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
    });
    const layout = pipeline.bindGroupLayout(0);
    defer layout.deinit();
    const ubuf = try host.device.createBuffer(.{ .size = @sizeOf(Uniforms), .usage = .{ .uniform = true, .copy_dst = true } });
    const entries = [_]gpu.BindGroupEntry{gpu.BindGroupEntry.bufferEntry(0, ubuf, 0, @sizeOf(Uniforms))};
    const bg = try host.device.createBindGroup(.{ .layout = layout, .entries = &entries });

    state = .{
        .host = host,
        .queue = host.device.queue(),
        .format = format,
        .pipeline = pipeline,
        .uniform_buf = ubuf,
        .bind_group = bg,
        .width = host.metrics.width,
        .height = host.metrics.height,
    };
    const note = "hello from wasm";
    demo_note(note.ptr, note.len);
    try startAcid(host.device, state.queue);
    try startTiming(host.device, state.queue);
    try occlusion.start(host.device, state.queue, onOcclusion);
}

/// Frames drawn before the idle-gated page (`?idle=1`) starts answering `.idle`; by then the acid readbacks have been submitted.
const idle_settle_frames = 30;

/// Called on every animation frame with the rAF timestamp. By default the demo renders every frame; with `?idle=1` (the page's
/// `demo_idle_mode` import) it answers `.idle` once settled, so frames then run only after input, a resize or a wake.
pub fn frame(time_ms: f64) web.TickResult {
    draw(time_ms);
    return if (demo_idle_mode() != 0 and state.frames >= idle_settle_frames) .idle else .render;
}

fn draw(time_ms: f64) void {
    while (web.nextEvent()) |ev| switch (ev) {
        .metrics => |r| {
            state.width = r.width;
            state.height = r.height;
            state.host.surface.configure(state.host.device, state.format, r.width, r.height);
            std.log.info("resize {d}x{d} dpr {d:.2}", .{ r.width, r.height, r.scale });
        },
        .key => |k| {
            std.log.info("key {s} {s}{s} mods={d}", .{ @tagName(k.key), @tagName(k.phase), if (k.repeat) " (repeat)" else "", @as(u8, @bitCast(k.mods)) });
            if (k.char != 0) std.log.info("char {s} {s} U+{X:0>4}", .{ @tagName(k.key), @tagName(k.phase), k.char });
            if (k.key == .enter and k.phase == .down and !k.repeat) {
                state.text_input = !state.text_input;
                // Caret box in physical pixels; here a 2x18 px bar near the lower left, where an IME popup would show.
                web.setTextInput(state.text_input, .{ .x = 40, .y = @as(f32, @floatFromInt(state.height)) - 80, .width = 2, .height = 18 });
                std.log.info("toggle: text input {s}", .{if (state.text_input) "on, type to see text events" else "off, only key events"});
            }
            if (k.key == .f2 and k.phase == .down and !k.repeat) {
                web.cancelComposition();
                std.log.info("cancel composition", .{});
            }
        },
        .text => |cp| std.log.info("text U+{X:0>4}", .{cp}),
        .preedit => |p| if (p.cursor) |c| std.log.info("preedit \"{s}\" {d}-{d}", .{ p.text(), c.start, c.end }) else std.log.info("preedit \"{s}\"", .{p.text()}),
        .focus => |f| std.log.info("focus {s}", .{if (f) "gained" else "lost"}),
        .close_request => {}, // the web delivers none: the browser tab owns closing
        .pointer => |p| {
            if (p.phase == .wheel) {
                std.log.info("wheel ({d:.1}, {d:.1}) dx={d:.2} dy={d:.2}", .{ p.x, p.y, p.wheel_x, p.wheel_y });
                continue;
            }
            std.log.info("pointer {s} id={d} {s} ({d:.1}, {d:.1}) button={s} buttons={d} pressure={d:.2}", .{ @tagName(p.phase), p.id, @tagName(p.kind), p.x, p.y, @tagName(p.button), @as(u8, @bitCast(p.buttons)), p.pressure });
            if (p.phase != .cancel and p.buttons.any() or p.phase == .down) {
                state.uniforms.offset = .{
                    p.x / @as(f32, @floatFromInt(state.width)) * 2 - 1,
                    1 - p.y / @as(f32, @floatFromInt(state.height)) * 2,
                };
            }
        },
    };
    if (web.droppedEvents() != reported_dropped) {
        reported_dropped = web.droppedEvents();
        std.log.warn("events dropped={d} lost_transitions={d}", .{ reported_dropped, web.lostTransitions() });
    }

    const t = time_ms / 1000.0;
    state.uniforms.aspect = @as(f32, @floatFromInt(state.width)) / @as(f32, @floatFromInt(@max(state.height, 1)));
    state.uniforms.angle = @floatCast(t);
    state.queue.writeBuffer(state.uniform_buf, 0, std.mem.asBytes(&state.uniforms));

    const tex = state.host.surface.currentTexture() orelse return;
    defer tex.deinit();
    const view = tex.createView(.{}) catch return;
    defer view.deinit();
    const enc = state.host.device.createCommandEncoder("frame") catch return;
    defer enc.deinit();
    const clear: gpu.Color = .{
        .r = 0.15 + 0.15 * @sin(t * 0.9),
        .g = 0.20 + 0.15 * @sin(t * 1.3 + 2.0),
        .b = 0.30 + 0.20 * @sin(t * 0.7 + 4.0),
        .a = 1,
    };
    const atts = [_]gpu.RenderPassColorAttachment{.clear(view, clear)};
    const pass = enc.beginRenderPass(.{ .color_attachments = &atts, .label = "main" }) catch return;
    pass.setPipeline(state.pipeline);
    pass.setBindGroup(0, state.bind_group);
    pass.setViewport(0, 0, @floatFromInt(state.width), @floatFromInt(state.height), 0, 1);
    pass.setScissorRect(0, 0, state.width, state.height);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    const cb = enc.finish() catch return;
    defer cb.deinit();
    state.queue.submit(&.{cb});
    state.host.surface.present();
    state.frames += 1;
}

// ---------------------------------------------------------------- acid scenes

/// Scenes rendered at startup, waiting for their readback map to complete.
var rendered: [acid.scenes.len]acid.Rendered = undefined;
var want: [acid.max_image_bytes]u8 = undefined;

/// Logs the tile list (`acid tiles: <scene>/<tile> ...`, the list the smoke test requires an OK line for), then renders every
/// scene and maps its readback; `onAcidMapped` compares each tile with the embedded reference and logs
/// `acid <scene>/<tile>: OK` or `... FAILED (<detail>)`.
fn startAcid(device: gpu.Device, queue: gpu.Queue) !void {
    var list: [2048]u8 = undefined;
    var len: usize = 0;
    const prefix = "acid tiles:";
    @memcpy(list[0..prefix.len], prefix);
    len = prefix.len;
    for (&acid.scenes) |*scene| {
        for (scene.tiles) |tile| len += (std.fmt.bufPrint(list[len..], " {s}/{s}", .{ scene.name, tile.name }) catch return error.OutOfMemory).len;
    }
    std.log.info("{s}", .{list[0..len]});

    for (&acid.scenes, 0..) |*scene, i| {
        rendered[i] = try acid.render(device, queue, scene);
        rendered[i].readback.mapAsync(.{ .read = true }, 0, scene.byteSize(), onAcidMapped, @ptrFromInt(i + 1));
    }
}

fn onAcidMapped(status: gpu.MapStatus, ctx: ?*anyopaque) void {
    const i = @intFromPtr(ctx.?) - 1;
    const scene = &acid.scenes[i];
    const r = rendered[i];
    defer r.deinit();
    if (status != .success) {
        std.log.err("acid {s}: map failed ({s})", .{ scene.name, @tagName(status) });
        return;
    }
    defer r.readback.unmap();
    const got = r.readback.mappedRange(u8, 0, scene.byteSize()) orelse {
        std.log.err("acid {s}: no mapped range", .{scene.name});
        return;
    };
    _ = acid.loadReference(scene, &want) catch |e| {
        std.log.err("acid {s}: reference unreadable ({s})", .{ scene.name, @errorName(e) });
        return;
    };
    for (0..scene.tiles.len) |t| {
        var line: [256]u8 = undefined;
        const rep = acid.reportTile(&line, scene, t, got, &want);
        if (rep.ok) std.log.info("{s}", .{rep.text}) else std.log.err("{s}", .{rep.text});
    }
}

// ---------------------------------------------------------------- occlusion check

/// The occlusion check (`wgz.occlusion_check`), run once at startup.
var occlusion: wgz.occlusion_check.OcclusionCheck = undefined;

/// Logs `occlusion: OK (...)`, which the smoke test waits for, or `occlusion: FAILED (...)` as an error.
fn onOcclusion(run: *wgz.occlusion_check.OcclusionCheck) void {
    const v = run.result().?;
    if (v.ok()) {
        std.log.info("occlusion: OK (covered {d}, visible {d})", .{ v.covered, v.visible });
    } else {
        std.log.err("occlusion: FAILED (covered {d}, visible {d})", .{ v.covered, v.visible });
    }
    run.deinit();
}

// ---------------------------------------------------------------- timing check

/// The timing check (`wgz.timing_check`), run once at startup on a device with `timestamp-query`.
var timing: wgz.timing_check.ComputeTiming = undefined;

/// Starts the timing check, or logs `timing compute: SKIPPED` without `timestamp-query`; `onTiming` logs the result.
fn startTiming(device: gpu.Device, queue: gpu.Queue) !void {
    if (!device.hasFeature(.timestamp_query)) {
        std.log.info("timing compute: SKIPPED (no timestamp-query)", .{});
        return;
    }
    try timing.start(device, queue, onTiming);
}

/// Logs `timing compute: OK (...)`, which the smoke test waits for, or `timing compute: FAILED (...)` as an error.
fn onTiming(run: *wgz.timing_check.ComputeTiming) void {
    const v = run.result().?;
    if (v.ok()) {
        std.log.info("timing compute: OK (compute {d} ns, frame {d} ns)", .{ v.compute_ns, v.frame_ns });
    } else {
        std.log.err("timing compute: FAILED (compute {d} ns, frame {d} ns)", .{ v.compute_ns, v.frame_ns });
    }
    run.deinit();
}
