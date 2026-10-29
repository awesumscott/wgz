//! wgz web demo: animated clear colour, a pointer-steerable triangle, pointer event logging, and a
//! keyboard, text and focus event logging (Enter toggles text input; with it on, typed characters and IME text are
//! logged as `text`, with it off only `key` events arrive), and a few GPU self-tests (compute, buffer mapping both ways, texture upload/readback) whose results
//! are logged to the console / page log as `selftest ... OK` or `FAILED`.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;
const web = wgz.web;

pub const std_options = web.std_options;
pub const panic = web.panic;

comptime {
    web.exportApp(@This());
}

const shader =
    \\struct U { offset: vec2f, aspect: f32, angle: f32 };
    \\@group(0) @binding(0) var<uniform> u: U;
    \\struct VOut { @builtin(position) pos: vec4f, @location(0) color: vec3f };
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> VOut {
    \\  var p = array<vec2f, 3>(vec2f(0.0, 0.6), vec2f(-0.6, -0.5), vec2f(0.6, -0.5));
    \\  var c = array<vec3f, 3>(vec3f(1.0, 0.2, 0.2), vec3f(0.2, 1.0, 0.2), vec3f(0.3, 0.4, 1.0));
    \\  let s = sin(u.angle);
    \\  let k = cos(u.angle);
    \\  let q = vec2f(p[i].x * k - p[i].y * s, p[i].x * s + p[i].y * k) * 0.5;
    \\  var o: VOut;
    \\  o.pos = vec4f(q.x / u.aspect + u.offset.x, q.y + u.offset.y, 0.0, 1.0);
    \\  o.color = c[i];
    \\  return o;
    \\}
    \\@fragment fn fs(v: VOut) -> @location(0) vec4f { return vec4f(v.color, 1.0); }
;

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

/// Called once by the shim after the adapter, device and canvas are ready.
pub fn init(host: web.Host) !void {
    const info = host.adapter.info();
    std.log.info("wgz web demo: adapter \"{s}\", {d}x{d} px, dpr {d:.2}", .{ info.name(), host.metrics.width, host.metrics.height, host.metrics.scale });

    const format = host.surface.preferredFormat(host.adapter);
    host.surface.configure(host.device, format, host.metrics.width, host.metrics.height);

    const module = try host.device.createShaderModule(.{ .wgsl = shader, .label = "demo" });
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
    try selfTest(host.device);
}

/// Frames drawn before the idle-gated page (`?idle=1`) starts answering `.idle`; by then the async selftests have been submitted.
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
            if (k.key == .enter and k.phase == .down and !k.repeat) {
                state.text_input = !state.text_input;
                // Caret box in physical pixels; here a 2x18 px bar near the lower left, where an IME popup would show.
                web.setTextInput(state.text_input, .{ .x = 40, .y = @as(f32, @floatFromInt(state.height)) - 80, .width = 2, .height = 18 });
                std.log.info("toggle: text input {s}", .{if (state.text_input) "on, type to see text events" else "off, only key events"});
            }
        },
        .text => |cp| std.log.info("text U+{X:0>4}", .{cp}),
        .focus => |f| std.log.info("focus {s}", .{if (f) "gained" else "lost"}),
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

// ---------------------------------------------------------------- self tests

const compute_shader =
    \\@group(0) @binding(0) var<storage, read_write> data: array<u32>;
    \\@compute @workgroup_size(16) fn main(@builtin(global_invocation_id) id: vec3u) { data[id.x] = data[id.x] * 2u; }
;

var readback: gpu.Buffer = undefined;
var tex_readback: gpu.Buffer = undefined;

fn selfTest(device: gpu.Device) !void {
    const q = state.queue;
    const n = 64;

    // Mapped-at-creation upload, compute pass, copy, async map read.
    const data = try device.createBuffer(.{ .size = n * 4, .usage = .{ .storage = true, .copy_src = true }, .mapped_at_creation = true });
    defer data.deinit();
    const dst = data.mappedRangeMut(u32, 0, n) orelse return error.MapFailed;
    for (dst, 0..) |*v, i| v.* = @intCast(i);
    data.unmap();

    const cmod = try device.createShaderModule(.{ .wgsl = compute_shader });
    defer cmod.deinit();
    const cpipe = try device.createComputePipeline(.{ .module = cmod, .entry_point = "main" });
    defer cpipe.deinit();
    const cl = cpipe.bindGroupLayout(0);
    defer cl.deinit();
    const cbg = try device.createBindGroup(.{ .layout = cl, .entries = &.{gpu.BindGroupEntry.bufferEntry(0, data, 0, n * 4)} });
    defer cbg.deinit();
    readback = try device.createBuffer(.{ .size = n * 4, .usage = .{ .map_read = true, .copy_dst = true } });

    // Texture upload and readback (queue.writeTexture, copyTextureToBuffer).
    const tex = try device.createTexture(.{ .size = .{ .width = 2, .height = 2 }, .format = .rgba8_unorm, .usage = .{ .copy_dst = true, .copy_src = true } });
    defer tex.deinit();
    const px = [16]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 };
    q.writeTexture(.{ .texture = tex }, &px, .{ .bytes_per_row = 8, .rows_per_image = 2 }, .{ .width = 2, .height = 2 });
    tex_readback = try device.createBuffer(.{ .size = 512, .usage = .{ .map_read = true, .copy_dst = true } });

    const enc = try device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(null);
    pass.setPipeline(cpipe);
    pass.setBindGroup(0, cbg);
    pass.dispatchWorkgroups(n / 16, 1, 1);
    pass.end();
    pass.deinit();
    enc.copyBufferToBuffer(data, 0, readback, 0, n * 4);
    enc.copyTextureToBuffer(.{ .texture = tex }, tex_readback, .{ .bytes_per_row = 256, .rows_per_image = 2 }, .{ .width = 2, .height = 2 });
    const cb = try enc.finish();
    defer cb.deinit();
    q.submit(&.{cb});

    readback.mapAsync(.{ .read = true }, 0, n * 4, onComputeMapped, null);
    tex_readback.mapAsync(.{ .read = true }, 0, 512, onTexMapped, null);
    try selfTestMsaa(device);
    try selfTestReversedZ(device);
    try selfTestStencil(device);
}

fn onComputeMapped(status: gpu.MapStatus, _: ?*anyopaque) void {
    if (status != .success) {
        std.log.err("selftest compute: map failed ({s})", .{@tagName(status)});
        return;
    }
    const out = readback.mappedRange(u32, 0, 64) orelse {
        std.log.err("selftest compute: no mapped range", .{});
        return;
    };
    for (out, 0..) |v, i| if (v != i * 2) {
        std.log.err("selftest compute+map FAILED at [{d}]: {d}", .{ i, v });
        return;
    };
    readback.unmap();
    std.log.info("selftest compute + mapped-at-creation + mapAsync: OK", .{});
}

fn onTexMapped(status: gpu.MapStatus, _: ?*anyopaque) void {
    if (status != .success) {
        std.log.err("selftest texture: map failed ({s})", .{@tagName(status)});
        return;
    }
    const out = tex_readback.mappedRange(u8, 0, 512) orelse return;
    const ok = std.mem.eql(u8, out[0..8], &.{ 1, 2, 3, 4, 5, 6, 7, 8 }) and std.mem.eql(u8, out[256..264], &.{ 9, 10, 11, 12, 13, 14, 15, 16 });
    tex_readback.unmap();
    if (ok) std.log.info("selftest writeTexture + copyTextureToBuffer: OK", .{}) else std.log.err("selftest texture FAILED", .{});
}

// ---------------------------------------------------------------- MSAA self test

const msaa_shader =
    \\struct VO { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> VO {
    \\  var near = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\  var far = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\  var o: VO;
    \\  if (inst == 0u) { o.pos = vec4f(near[i], 0.3, 1.0); o.color = vec4f(1.0, 0.0, 0.0, 1.0); }
    \\  else { o.pos = vec4f(far[i], 0.7, 1.0); o.color = vec4f(0.0, 0.0, 1.0, 1.0); }
    \\  return o;
    \\}
    \\@fragment fn fs(v: VO) -> @location(0) vec4f { return v.color; }
;

const msaa_size = 16;
var msaa_readback: gpu.Buffer = undefined;

/// Renders a near red and a far blue triangle into 4x MSAA colour + depth32float, resolves into a 1x texture and reads it back.
fn selfTestMsaa(device: gpu.Device) !void {
    const size: gpu.Extent3D = .{ .width = msaa_size, .height = msaa_size };
    const color = try device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true }, .sample_count = 4 });
    defer color.deinit();
    const color_view = try color.createView(.{});
    defer color_view.deinit();
    const depth = try device.createTexture(.{ .size = size, .format = .depth32_float, .usage = .{ .render_attachment = true }, .sample_count = 4 });
    defer depth.deinit();
    const depth_view = try depth.createView(.{});
    defer depth_view.deinit();
    const resolved = try device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer resolved.deinit();
    const resolve_view = try resolved.createView(.{});
    defer resolve_view.deinit();

    const module = try device.createShaderModule(.{ .wgsl = msaa_shader });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .less },
        .sample_count = 4,
    });
    defer pipe.deinit();

    msaa_readback = try device.createBuffer(.{ .size = 256 * msaa_size, .usage = .{ .map_read = true, .copy_dst = true } });
    const enc = try device.createCommandEncoder(null);
    defer enc.deinit();
    var attachment = gpu.RenderPassColorAttachment.clear(color_view, .{ .a = 1 });
    attachment.resolve_target = resolve_view.handle;
    attachment.store_op = .discard;
    const attachments = [_]gpu.RenderPassColorAttachment{attachment};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments, .depth_stencil = .{ .view = depth_view, .depth_store_op = .discard } });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    enc.copyTextureToBuffer(.{ .texture = resolved }, msaa_readback, .{ .bytes_per_row = 256, .rows_per_image = msaa_size }, size);
    const cb = try enc.finish();
    defer cb.deinit();
    state.queue.submit(&.{cb});
    msaa_readback.mapAsync(.{ .read = true }, 0, 256 * msaa_size, onMsaaMapped, null);
}

fn onMsaaMapped(status: gpu.MapStatus, _: ?*anyopaque) void {
    if (status != .success) {
        std.log.err("selftest msaa: map failed ({s})", .{@tagName(status)});
        return;
    }
    const out = msaa_readback.mappedRange(u8, 0, 256 * msaa_size) orelse return;
    const lower_left = out[13 * 256 + 2 * 4 ..][0..4];
    const upper_right = out[2 * 256 + 13 * 4 ..][0..4];
    var blended: usize = 0;
    for (0..msaa_size) |i| {
        const p = out[i * 256 + i * 4 ..][0..4];
        if (p[0] > 0 and p[0] < 255 and p[2] > 0 and p[2] < 255) blended += 1;
    }
    const ok = std.mem.eql(u8, lower_left, &.{ 255, 0, 0, 255 }) and std.mem.eql(u8, upper_right, &.{ 0, 0, 255, 255 }) and blended > 0;
    msaa_readback.unmap();
    if (ok) std.log.info("selftest msaa 4x + depth + resolve: OK", .{}) else std.log.err("selftest msaa FAILED (blended {d})", .{blended});
}

// ---------------------------------------------------------------- reversed-Z self test

// Instance 0: nearer in reversed Z (z 0.7), red, lower-left half. Instance 1: farther (z 0.3), blue, covers everything, drawn later.
const reversed_z_shader =
    \\struct VO { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> VO {
    \\  var half = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\  var all = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\  var o: VO;
    \\  if (inst == 0u) { o.pos = vec4f(half[i], 0.7, 1.0); o.color = vec4f(1.0, 0.0, 0.0, 1.0); }
    \\  else { o.pos = vec4f(all[i], 0.3, 1.0); o.color = vec4f(0.0, 0.0, 1.0, 1.0); }
    \\  return o;
    \\}
    \\@fragment fn fs(v: VO) -> @location(0) vec4f { return v.color; }
;

var reversed_z_readback: gpu.Buffer = undefined;

/// Depth32float cleared to 0 with compare `greater`: the nearer (larger z) triangle must survive the later, farther one.
fn selfTestReversedZ(device: gpu.Device) !void {
    const size: gpu.Extent3D = .{ .width = msaa_size, .height = msaa_size };
    const color = try device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer color.deinit();
    const color_view = try color.createView(.{});
    defer color_view.deinit();
    const depth = try device.createTexture(.{ .size = size, .format = .depth32_float, .usage = .{ .render_attachment = true } });
    defer depth.deinit();
    const depth_view = try depth.createView(.{});
    defer depth_view.deinit();
    const module = try device.createShaderModule(.{ .wgsl = reversed_z_shader });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .greater },
    });
    defer pipe.deinit();

    reversed_z_readback = try device.createBuffer(.{ .size = 256 * msaa_size, .usage = .{ .map_read = true, .copy_dst = true } });
    const enc = try device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(color_view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{
        .color_attachments = &attachments,
        .depth_stencil = .{ .view = depth_view, .depth_clear_value = 0.0, .depth_store_op = .discard },
    });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    enc.copyTextureToBuffer(.{ .texture = color }, reversed_z_readback, .{ .bytes_per_row = 256, .rows_per_image = msaa_size }, size);
    const cb = try enc.finish();
    defer cb.deinit();
    state.queue.submit(&.{cb});
    reversed_z_readback.mapAsync(.{ .read = true }, 0, 256 * msaa_size, onReversedZMapped, null);
}

fn onReversedZMapped(status: gpu.MapStatus, _: ?*anyopaque) void {
    if (status != .success) {
        std.log.err("selftest reversed-z: map failed ({s})", .{@tagName(status)});
        return;
    }
    const out = reversed_z_readback.mappedRange(u8, 0, 256 * msaa_size) orelse return;
    const ok = std.mem.eql(u8, out[13 * 256 + 2 * 4 ..][0..4], &.{ 255, 0, 0, 255 }) and std.mem.eql(u8, out[2 * 256 + 13 * 4 ..][0..4], &.{ 0, 0, 255, 255 });
    reversed_z_readback.unmap();
    if (ok) std.log.info("selftest reversed-z depth: OK", .{}) else std.log.err("selftest reversed-z FAILED", .{});
}

// ---------------------------------------------------------------- stencil reference self test

// Instance 0 covers the lower-left half, instance 1 everything; both green.
const stencil_shader =
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> @builtin(position) vec4f {
    \\  var half = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\  var all = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\  if (inst == 0u) { return vec4f(half[i], 0.5, 1.0); }
    \\  return vec4f(all[i], 0.5, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(0.0, 1.0, 0.0, 1.0); }
;

var stencil_readback: gpu.Buffer = undefined;

/// Draw 1 (always, replace, reference 1, no colour) marks the lower-left half; draw 2 (equal 1) colours only inside it.
fn selfTestStencil(device: gpu.Device) !void {
    const size: gpu.Extent3D = .{ .width = msaa_size, .height = msaa_size };
    const color = try device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer color.deinit();
    const color_view = try color.createView(.{});
    defer color_view.deinit();
    const ds = try device.createTexture(.{ .size = size, .format = .depth24_plus_stencil8, .usage = .{ .render_attachment = true } });
    defer ds.deinit();
    const ds_view = try ds.createView(.{});
    defer ds_view.deinit();
    const module = try device.createShaderModule(.{ .wgsl = stencil_shader });
    defer module.deinit();
    const mask_targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm, .write_mask = .{} }};
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const mark: gpu.StencilFaceState = .{ .pass_op = .replace };
    const test_eq: gpu.StencilFaceState = .{ .compare = .equal };
    const mask_pipe = try device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &mask_targets },
        .depth_stencil = .{ .format = .depth24_plus_stencil8, .stencil_front = mark, .stencil_back = mark },
    });
    defer mask_pipe.deinit();
    const read_pipe = try device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth24_plus_stencil8, .stencil_front = test_eq, .stencil_back = test_eq },
    });
    defer read_pipe.deinit();

    stencil_readback = try device.createBuffer(.{ .size = 256 * msaa_size, .usage = .{ .map_read = true, .copy_dst = true } });
    const enc = try device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(color_view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{
        .color_attachments = &attachments,
        .depth_stencil = .{ .view = ds_view, .depth_store_op = .discard, .stencil_load_op = .clear, .stencil_store_op = .discard },
    });
    pass.setStencilReference(1);
    pass.setPipeline(mask_pipe);
    pass.draw(3, 1, 0, 0);
    pass.setPipeline(read_pipe);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    enc.copyTextureToBuffer(.{ .texture = color }, stencil_readback, .{ .bytes_per_row = 256, .rows_per_image = msaa_size }, size);
    const cb = try enc.finish();
    defer cb.deinit();
    state.queue.submit(&.{cb});
    stencil_readback.mapAsync(.{ .read = true }, 0, 256 * msaa_size, onStencilMapped, null);
}

fn onStencilMapped(status: gpu.MapStatus, _: ?*anyopaque) void {
    if (status != .success) {
        std.log.err("selftest stencil reference: map failed ({s})", .{@tagName(status)});
        return;
    }
    const out = stencil_readback.mappedRange(u8, 0, 256 * msaa_size) orelse return;
    const ok = std.mem.eql(u8, out[13 * 256 + 2 * 4 ..][0..4], &.{ 0, 255, 0, 255 }) and std.mem.eql(u8, out[2 * 256 + 13 * 4 ..][0..4], &.{ 0, 0, 0, 255 });
    stencil_readback.unmap();
    if (ok) std.log.info("selftest stencil reference: OK", .{}) else std.log.err("selftest stencil reference FAILED", .{});
}
